#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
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
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
