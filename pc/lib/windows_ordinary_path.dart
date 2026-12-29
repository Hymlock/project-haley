/// Reject Win32 device aliases even when followed by an extension.
bool isOrdinaryWindowsComponent(String part) {
  if (part.isEmpty || part.endsWith(' ') || part.endsWith('.')) return false;
  final stem = part.split('.').first.trimRight().toUpperCase();
  return !_reservedWindowsStems.contains(stem) &&
      !_reservedWindowsPort.hasMatch(stem);
}

const _reservedWindowsStems = {
  'CON',
  'PRN',
  'AUX',
  'NUL',
  r'CONIN$',
  r'CONOUT$',
};

final _reservedWindowsPort = RegExp(r'^(COM|LPT)[1-9\u00B9\u00B2\u00B3]$');
