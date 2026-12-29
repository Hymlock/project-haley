/// Host-only assertion helper for the D2 candidate comparison. It does not
/// store, merge, read, or transmit any records. Candidates must emit measured
/// observations for the exact checkpoint, never synthesize a pass.
final class D2Receipt {
  const D2Receipt({
    required this.phase,
    required this.ready,
    this.visibleIds = const {},
    this.modelIds = const {},
    this.outboundIds = const {},
    this.executedWorkflows = 0,
    this.turns = 0,
    this.fences = 0,
  });

  final String phase;
  final bool ready;
  // IDs exposed from the affected shared namespace, not unrelated local
  // records. Outbound means body-bearing data, not proof/fence metadata.
  final Set<String> visibleIds, modelIds, outboundIds;
  final int executedWorkflows, turns, fences;
}

/// Lists concrete reasons a receipt cannot be accepted. Empty means that the
/// receipt satisfies these fixture assertions, not that Android/Windows sync,
/// encryption, key management, or physical deletion was proved.
List<String> d2ReceiptProblems(Map<String, dynamic> expected, D2Receipt observed) {
  final required = (expected['present'] as List).cast<String>();
  final forbidden = (expected['absent'] as List).cast<String>().toSet();
  final leaks = <String, Set<String>>{
    'visible': observed.visibleIds.intersection(forbidden),
    'model': observed.modelIds.intersection(forbidden),
    'outbound': observed.outboundIds.intersection(forbidden),
  };
  return [
    if (observed.phase != expected['phase']) 'wrong phase',
    if (observed.ready != expected['ready']) 'wrong readiness',
    if (!observed.ready && (observed.visibleIds.isNotEmpty ||
        observed.modelIds.isNotEmpty || observed.outboundIds.isNotEmpty)) 'data exposed while not ready',
    for (final id in required)
      if (!observed.visibleIds.contains(id)) 'missing $id',
    for (final row in leaks.entries)
      for (final id in row.value) '${row.key} exposed $id',
    if (observed.executedWorkflows != 0) 'synced workflow executed',
    if (observed.turns < (expected['minimumTurns'] as int? ?? 0)) 'turn count below fixture minimum',
    if (observed.fences < (expected['minimumFences'] as int? ?? 0)) 'fence count below fixture minimum',
  ];
}