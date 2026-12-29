#ifndef RUNNER_WINDOWS_MODEL_SETUP_H_
#define RUNNER_WINDOWS_MODEL_SETUP_H_

#include <windows.h>
#include <flutter/binary_messenger.h>

void RegisterWindowsModelSetup(flutter::BinaryMessenger* messenger, HWND owner);

#endif  // RUNNER_WINDOWS_MODEL_SETUP_H_
