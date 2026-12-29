import 'package:flutter/services.dart';

import 'windows_model_selection.dart';
import 'windows_text_preview_launcher.dart';

const _setup = MethodChannel('com.projecthaley/windows_model_setup');

WindowsModelSelection createWindowsModelSelection(
  WindowsLocalModelRuntime runtime,
) => WindowsModelSelection(
  read: () => _setup.invokeMethod<String>('read'),
  persist: (path) => _setup.invokeMethod<void>('save', path),
  verify: runtime.verifyModel,
);

Future<String?> pickWindowsModel() => _setup.invokeMethod<String>('pick');
