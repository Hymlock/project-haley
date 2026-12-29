import 'package:flutter/material.dart' hide ConnectionState;

import '../../services/haley_connections.dart';

/// How the state of a connection is shown, the same on every page that lists them.
extension HaleyConnectionLook on ConnectionState {
  Color tint(ThemeData t) => working
      ? Colors.green
      : this == ConnectionState.off || this == ConnectionState.notConnected || this == ConnectionState.saved
          ? t.colorScheme.onSurfaceVariant
          : Colors.amber;

  /// The state in words, with a mark of its own so it never rests on colour alone. A row whose button
  /// says "Connect" needs no words for it.
  (IconData, String)? get mark => switch (this) {
        ConnectionState.notConnected => null,
        ConnectionState.off => (Icons.pause_rounded, label),
        ConnectionState.saved => (Icons.key_rounded, label),
        _ => (working ? Icons.check_rounded : Icons.priority_high_rounded, label),
      };
}
