#ifndef RUNNER_UPDATE_INSTALLER_H_
#define RUNNER_UPDATE_INSTALLER_H_

#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateUpdateInstallerChannel(flutter::BinaryMessenger* messenger, HWND owner);

#endif  // RUNNER_UPDATE_INSTALLER_H_
