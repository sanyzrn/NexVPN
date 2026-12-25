#include "update_installer.h"

#include <bcrypt.h>
#include <shellapi.h>

#include <array>
#include <filesystem>
#include <string>
#include <system_error>
#include <variant>
#include <vector>

namespace {
using Channel = flutter::MethodChannel<flutter::EncodableValue>;
using Result = flutter::MethodResult<flutter::EncodableValue>;

class ReadHandle {
 public:
  explicit ReadHandle(const std::wstring& path)
      : handle_(CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                            nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                            nullptr)) {}
  ~ReadHandle() {
    if (handle_ != INVALID_HANDLE_VALUE) CloseHandle(handle_);
  }
  HANDLE get() const { return handle_; }
 private:
  HANDLE handle_;
};

std::wstring FromUtf8(const std::string& value) {
  if (value.empty() || value.size() > 32767 ||
      value.find('\0') != std::string::npos) {
    return {};
  }
  const int length = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, value.data(),
      static_cast<int>(value.size()), nullptr, 0);
  if (length <= 0) return {};
  std::wstring out(static_cast<size_t>(length), L'\0');
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(),
                          static_cast<int>(value.size()), out.data(), length) !=
      length) return {};
  return out;
}

bool IsVersion(const std::string& value) {
  if (value.empty() || value.size() > 29) return false;
  unsigned groups = 0;
  size_t start = 0;
  while (start < value.size()) {
    size_t end = value.find('.', start);
    if (end == std::string::npos) end = value.size();
    if (end == start || end - start > 9 ||
        (end - start > 1 && value[start] == '0')) return false;
    for (size_t i = start; i < end; ++i) {
      if (value[i] < '0' || value[i] > '9') return false;
    }
    ++groups;
    if (end == value.size()) return groups == 3;
    start = end + 1;
  }
  return false;
}

bool IsDigest(const std::string& digest) {
  if (digest.size() != 64) return false;
  for (const char c : digest) {
    if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
  }
  return true;
}

// Native re-verification protects the handoff from changes after Dart's hash
// check. Keep the handle open without write/delete sharing until ShellExecute
// has accepted the installer; no shell command string is constructed.
bool VerifyHash(HANDLE file, const std::string& expected) {
  LARGE_INTEGER size{};
  if (file == INVALID_HANDLE_VALUE || !GetFileSizeEx(file, &size) ||
      size.QuadPart <= 0 || size.QuadPart > 512LL * 1024 * 1024) return false;
  BCRYPT_ALG_HANDLE algorithm = nullptr;
  BCRYPT_HASH_HANDLE hash = nullptr;
  DWORD object_size = 0;
  DWORD written = 0;
  std::vector<UCHAR> object;
  std::array<UCHAR, 32> digest{};
  std::array<UCHAR, 64 * 1024> buffer{};
  bool success = false;
  do {
    if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM,
                                   nullptr, 0) < 0) break;
    if (BCryptGetProperty(algorithm, BCRYPT_OBJECT_LENGTH,
                          reinterpret_cast<PUCHAR>(&object_size),
                          sizeof(object_size), &written, 0) < 0 ||
        object_size == 0 || object_size > 1024 * 1024) break;
    object.resize(object_size);
    if (BCryptCreateHash(algorithm, &hash, object.data(), object_size,
                        nullptr, 0, 0) < 0) break;
    DWORD count = 0;
    bool read_ok = true;
    for (;;) {
      if (!ReadFile(file, buffer.data(), static_cast<DWORD>(buffer.size()),
                    &count, nullptr)) {
        read_ok = false;
        break;
      }
      if (count == 0) break;
      if (BCryptHashData(hash, buffer.data(), count, 0) < 0) {
        read_ok = false;
        break;
      }
    }
    if (!read_ok || BCryptFinishHash(hash, digest.data(),
                                     static_cast<ULONG>(digest.size()), 0) < 0) {
      break;
    }
    static constexpr char kHex[] = "0123456789abcdef";
    std::string actual;
    actual.reserve(64);
    for (const UCHAR byte : digest) {
      actual.push_back(kHex[byte >> 4]);
      actual.push_back(kHex[byte & 15]);
    }
    success = actual == expected;
  } while (false);
  if (hash) BCryptDestroyHash(hash);
  if (algorithm) BCryptCloseAlgorithmProvider(algorithm, 0);
  return success;
}

const std::string* GetString(const flutter::EncodableMap& args,
                             const char* name) {
  const auto iter = args.find(flutter::EncodableValue(std::string(name)));
  return iter == args.end() ? nullptr : std::get_if<std::string>(&iter->second);
}

void Install(HWND owner, const flutter::EncodableValue* arguments,
             std::unique_ptr<Result> result) {
  const auto* args = std::get_if<flutter::EncodableMap>(arguments);
  if (!args) {
    result->Error("invalid_update", "Missing installer parameters");
    return;
  }
  const auto* path = GetString(*args, "path");
  const auto* version = GetString(*args, "version");
  const auto* digest = GetString(*args, "sha256");
  if (!path || !version || !digest || !IsVersion(*version) ||
      !IsDigest(*digest)) {
    result->Error("invalid_update", "Invalid installer parameters");
    return;
  }
  const auto wide = FromUtf8(*path);
  const std::filesystem::path candidate(wide);
  std::error_code error;
  const auto file = std::filesystem::canonical(candidate, error);
  if (wide.empty() || !candidate.is_absolute() || error ||
      file.filename().wstring() != L"NexVPN-Setup-" + FromUtf8(*version) + L".exe" ||
      file.parent_path().filename().wstring().rfind(L"download-", 0) != 0 ||
      file.parent_path().parent_path().filename().wstring() != L"nexvpn-updates") {
    result->Error("invalid_update", "Invalid installer path");
    return;
  }
  const auto file_name = file.wstring();
  const auto directory = file.parent_path().wstring();
  ReadHandle lock(file_name);
  if (!VerifyHash(lock.get(), *digest)) {
    result->Error("invalid_update", "Installer hash mismatch");
    return;
  }
  SHELLEXECUTEINFOW info{};
  info.cbSize = sizeof(info);
  info.fMask = SEE_MASK_NOCLOSEPROCESS;
  info.hwnd = owner;
  info.lpVerb = L"runas";  // Windows presents its normal UAC prompt.
  info.lpFile = file_name.c_str();
  info.lpDirectory = directory.c_str();
  info.nShow = SW_SHOWNORMAL;
  if (!ShellExecuteExW(&info)) {
    if (GetLastError() == ERROR_CANCELLED) {
      result->Success(flutter::EncodableValue(std::string("cancelled")));
    } else {
      result->Error("install_failed", "Could not open the Windows installer");
    }
    return;
  }
  if (info.hProcess) CloseHandle(info.hProcess);
  result->Success(flutter::EncodableValue(std::string("launched")));
}
}  // namespace

std::unique_ptr<Channel> CreateUpdateInstallerChannel(
    flutter::BinaryMessenger* messenger, HWND owner) {
  auto channel = std::make_unique<Channel>(
      messenger, "com.nexvpn/update", &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [owner](const auto& call, std::unique_ptr<Result> result) {
        if (call.method_name() == "install") {
          Install(owner, call.arguments(), std::move(result));
        } else {
          result->NotImplemented();
        }
      });
  return channel;
}
