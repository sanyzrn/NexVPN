#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {
constexpr wchar_t kSingleInstanceMutex[] = L"Local\\NexVPN-SingleInstance-v1";
constexpr wchar_t kShowWindowMessage[] = L"NexVPN.ShowExistingWindow";
}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Enforce a single desktop instance; reopening focuses or restores the
  // existing window (including when hidden in the System Tray).
  HANDLE single_mutex = ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutex);
  if (single_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"NexVPN");
    if (existing != nullptr) {
      DWORD existing_pid = 0;
      ::GetWindowThreadProcessId(existing, &existing_pid);
      if (existing_pid != 0) {
        ::AllowSetForegroundWindow(existing_pid);
      }
      UINT show_msg = ::RegisterWindowMessageW(kShowWindowMessage);
      if (show_msg != 0) {
        ::PostMessageW(existing, show_msg, 0, 0);
      }
      ::ShowWindow(existing, SW_SHOW);
      ::ShowWindow(existing, SW_RESTORE);
      ::SetForegroundWindow(existing);
    }
    ::CloseHandle(single_mutex);
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  // Center initial compact window inside the primary monitor work area so
  // there is no oversized flash before window_manager configures the frame.
  RECT work_area{};
  SystemParametersInfo(SPI_GETWORKAREA, 0, &work_area, 0);
  const int initial_w = 404;
  const int initial_h = 580;
  int origin_x = work_area.left + ((work_area.right - work_area.left) - initial_w) / 2;
  int origin_y = work_area.top + ((work_area.bottom - work_area.top) - initial_h) / 2;
  if (origin_x < 0) origin_x = 40;
  if (origin_y < 0) origin_y = 40;

  FlutterWindow window(project);
  Win32Window::Point origin(static_cast<unsigned int>(origin_x),
                            static_cast<unsigned int>(origin_y));
  Win32Window::Size size(initial_w, initial_h);
  if (!window.Create(L"NexVPN", origin, size)) {
    if (single_mutex != nullptr) ::CloseHandle(single_mutex);
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(false);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_mutex != nullptr) {
    ::ReleaseMutex(single_mutex);
    ::CloseHandle(single_mutex);
  }
  return EXIT_SUCCESS;
}
