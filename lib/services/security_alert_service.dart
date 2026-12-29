
enum RiskLevel {
  low,
  medium,
  high,
}

class SecurityAssessment {
  final RiskLevel riskLevel;
  final String reason;
  final bool requiresConfirmation;

  const SecurityAssessment({
    required this.riskLevel,
    required this.reason,
    required this.requiresConfirmation,
  });
}

/// Security monitoring & risk assessment engine:
/// - Classifies actions by risk level before execution.
/// - Requires user confirmation before high-risk operations (sending messages, calls, purchases, data deletion).
class SecurityAlertService {
  SecurityAlertService._();
  static final SecurityAlertService instance = SecurityAlertService._();

  /// Evaluates risk for an action before executing on the device.
  SecurityAssessment evaluateActionRisk(String actionGoal) {
    final lower = actionGoal.toLowerCase();

    // High risk: sending messages, phone calls, purchases, deletions, money transfers
    if (RegExp(r'\b(?:send money|transfer|buy|purchase|delete|uninstall|factory reset|send (?:a )?(?:message|text)|call)\b').hasMatch(lower)) {
      return SecurityAssessment(
        riskLevel: RiskLevel.high,
        reason: 'Sensitive operation: modifies external data, sends messages, or initiates calls.',
        requiresConfirmation: true,
      );
    }

    // Medium risk: settings changes, launching third party apps
    if (lower.contains('settings') ||
        lower.contains('permission') ||
        lower.contains('bluetooth') ||
        lower.contains('wifi')) {
      return const SecurityAssessment(
        riskLevel: RiskLevel.medium,
        reason: 'Device configuration adjustment.',
        requiresConfirmation: false,
      );
    }

    // Low risk: reading information, weather, playback, searching
    return const SecurityAssessment(
      riskLevel: RiskLevel.low,
      reason: 'Standard safe operation.',
      requiresConfirmation: false,
    );
  }
}
