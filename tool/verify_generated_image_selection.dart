import '../lib/services/generated_image_selection.dart';

void check(bool ok) {
  if (!ok) throw StateError('Image selection policy failed.');
}

void main() {
  var time = 0;
  final s = GeneratedImageSelection(() => time);
  GeneratedImageSummary item(
    String id,
    String version, [
    String name = 'Cat',
  ]) => GeneratedImageSummary(id: id, contentVersion: version, label: name);
  final a = item('a', '1'), b = item('b', '1'), c = item('c', '1');
  final current = {'a': a, 'b': b, 'c': c};
  s.listPage([a, b]);
  check(s.proposeTrash([0, 1]) == null);
  check(s.proposeTrash([1, 1]) == null);
  final exact = s.proposeTrash([2])!;
  check(s.consumeApproved(exact, (id) => current[id])!.single.id == 'b');
  check(s.consumeApproved(exact, (id) => current[id]) == null);

  final staleList = s.proposeTrash([1])!;
  s.listPage([c, a, b]);
  check(s.consumeApproved(staleList, (id) => current[id]) == null);
  final changed = s.proposeTrash([2, 3])!;
  current['b'] = item('b', '2');
  check(s.consumeApproved(changed, (id) => current[id]) == null);
  current['b'] = b;

  final revoked = s.proposeTrash([2, 3])!;
  check(
    s.consumeApproved(revoked, (id) => id == 'b' ? null : current[id]) == null,
  );
  final expired = s.proposeTrash([2])!;
  time += GeneratedImageSelection.reviewLifetimeMs;
  check(s.consumeApproved(expired, (id) => current[id]) == null);
  final dismissed = s.proposeTrash([3])!;
  s.close();
  check(s.consumeApproved(dismissed, (id) => current[id]) == null);
  check(s.proposeTrash([1]) == null);
  print(
    'PASS exact image identity, invalid numbering, one-use review, new list, changed bytes, revoked grant, expiry and dismissal',
  );
}
