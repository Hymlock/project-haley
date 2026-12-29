/// An unavailable on-device vision model, not an unsuccessful inference.
final class HaleyVisionRequirement implements Exception {
  const HaleyVisionRequirement(this.reason);
  final String reason;

  String get words {
    final why = reason.trim().replaceFirst(RegExp(r'[.!?]+$'), '');
    const where = 'Open Model selection and look under Photo and camera understanding.';
    if (why.contains('Model selection')) return '$why.';
    return why.isEmpty ? where : '$why. $where';
  }

  @override
  String toString() => words;
}
