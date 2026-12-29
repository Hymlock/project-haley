
"""Disposable synthetic SQLite candidate bench; not Haley or production sync."""
import hashlib, json, pathlib, sqlite3, subprocess, sys, tempfile
from contextlib import closing

def db(path):
    c = sqlite3.connect(path, isolation_level=None, timeout=4)
    c.execute('PRAGMA journal_mode=DELETE')
    c.execute('PRAGMA synchronous=FULL')
    return c

def ledger_digest(generation, revision, ids):
    # Canonical fixture encoding only; the harness, not the candidate, supplies the digest.
    encoded = json.dumps([generation, revision, sorted(ids)], separators=(',', ':'))
    return hashlib.sha256(encoded.encode('utf-8')).hexdigest()

def init(path, generation=1):
    with closing(db(path)) as c:
        c.executescript("""
        CREATE TABLE fence(id TEXT PRIMARY KEY);
        CREATE TABLE checkpoint(singleton INTEGER PRIMARY KEY CHECK(singleton=1),
          generation INTEGER NOT NULL, revision INTEGER NOT NULL, ready INTEGER NOT NULL, target INTEGER NOT NULL, expected_digest TEXT);

        """)

        c.execute('INSERT INTO checkpoint VALUES(1, ?, 0, 1, 0, NULL)', (generation,))

def snapshot(path):
    with closing(db(path)) as c:
        return c.execute("SELECT generation, revision, ready FROM checkpoint").fetchone()

def start_catchup(path, target, generation=1, expected_ids=('M-01',)):
    with closing(db(path)) as c:
        c.execute('BEGIN IMMEDIATE')
        row = c.execute('SELECT generation, revision, target, expected_digest FROM checkpoint').fetchone()
        proposed_digest = ledger_digest(generation, target, expected_ids)
        if row[0] == generation and row[2] == target and row[3] not in (None, proposed_digest):
            c.execute('ROLLBACK')
            raise ValueError('conflicting same-revision deletion manifest')
        assert row[0] == generation and max(row[1], row[2]) <= target
        c.execute('UPDATE checkpoint SET ready=0, target=?, expected_digest=?',
                  (target, proposed_digest))
        c.execute('COMMIT')

def apply(path, phase, revision=1, expected_generation=1, candidate_ids=('M-01',), before_ack=None):
    with closing(db(path)) as c:
        c.execute('BEGIN IMMEDIATE')
        generation, current, target, digest = c.execute(
            'SELECT generation, revision, target, expected_digest FROM checkpoint').fetchone()
        # The harness supplies the target separately; a candidate cannot
        # supersede it by presenting a larger number.
        if generation != expected_generation or revision != target or revision < current:
            c.execute('ROLLBACK')
            return
        if (len(set(candidate_ids)) != len(candidate_ids)
                or ledger_digest(generation, revision, candidate_ids) != digest):
            c.execute('ROLLBACK')
            return
        existing = {row[0] for row in c.execute('SELECT id FROM fence')}
        if not existing.issubset(candidate_ids):
            c.execute('ROLLBACK')
            return
        c.executemany('INSERT OR IGNORE INTO fence VALUES(?)', ((rid,) for rid in candidate_ids))
        if phase == 'after_fence':
            __import__('os')._exit(73)
        c.execute('UPDATE checkpoint SET revision=?, ready=1 WHERE generation=? AND revision<=?', (revision, generation, revision))
        if phase == 'before_commit':
            __import__('os')._exit(73)
        c.execute('COMMIT')
        if phase == 'after_commit':
            __import__('os')._exit(73)
        if before_ack is not None:
            before_ack()
        # Revalidate generation, target and full fence list together. The
        # eligibility decision is a local handoff; no network or output I/O
        # is performed while this transaction owns the release barrier.
        c.execute('BEGIN IMMEDIATE')
        recorded = c.execute(
            'SELECT generation, revision, ready, target, expected_digest FROM checkpoint').fetchone()
        emit_ack = (
            recorded == (generation, revision, 1, revision, digest)
            and ledger_digest(generation, revision,
                              [row[0] for row in c.execute('SELECT id FROM fence')]) == digest
        )
        c.execute('COMMIT')
        if emit_ack:
            print('ack', flush=True)


def check_superseded_ack(path):
    from contextlib import redirect_stdout
    from io import StringIO

    init(path)
    start_catchup(path, 1)
    new_ids = ('M-01', 'M-03')

    def advance_authority():
        # A second connection advances the target after the current apply has
        # committed, but before its acknowledgement was eligible to publish.
        start_catchup(path, 2, expected_ids=new_ids)

    out = StringIO()
    with redirect_stdout(out):
        apply(path, 'none', before_ack=advance_authority)
    assert not out.getvalue().strip(), 'superseded revision emitted a stale acknowledgement'
    assert snapshot(path) == (1, 1, 0)
    check(path, [], 2)
    fresh = process(path, 'none', 2, candidate_ids=new_ids)
    assert fresh.returncode == 0 and fresh.stdout.strip() == 'ack'
    check(path, [], 2)


def check_same_revision_manifest_conflict(path):
    init(path)
    ids = ('M-01', 'M-02')
    start_catchup(path, 1, expected_ids=ids)
    for committed in (False, True):
        try:
            start_catchup(path, 1, expected_ids=('M-01', 'M-04'))
        except ValueError:
            pass
        else:
            raise AssertionError('same-revision authority changed the bound deletion manifest')
        assert snapshot(path) == (1, int(committed), int(committed))
        if not committed:
            # The same content in another order is an idempotent request.
            start_catchup(path, 1, expected_ids=('M-02', 'M-01'))
            wrong = process(path, 'none', 1, candidate_ids=('M-01', 'M-04'))
            assert wrong.returncode == 0 and not wrong.stdout.strip()
            right = process(path, 'none', 1, candidate_ids=ids)
            assert right.returncode == 0 and right.stdout.strip() == 'ack'
            assert snapshot(path) == (1, 1, 1)
    check(path, ['M-03'], 1)
    grown = (*ids, 'M-03')
    start_catchup(path, 2, expected_ids=grown)
    applied = process(path, 'none', 2, candidate_ids=grown)
    assert applied.returncode == 0 and applied.stdout.strip() == 'ack'
    check(path, [], 2)


def read(path, requested, trusted_min_revision, meter, surface, trusted_generation):
    if trusted_min_revision is None or trusted_generation is None:
        return []
    with closing(db(path)) as c:
        # Keep checkpoint read, blocklist lookup and access authorization in the same read snapshot.
        c.execute('BEGIN')
        generation, revision, ready, digest = c.execute(
            'SELECT generation, revision, ready, expected_digest FROM checkpoint').fetchone()
        if generation != trusted_generation or revision < trusted_min_revision or not ready:
            return []
        if revision and ledger_digest(generation, revision,
                                     [row[0] for row in c.execute('SELECT id FROM fence')]) != digest:
            return []
        allowed = []
        for rid in requested:
            if not c.execute('SELECT 1 FROM fence WHERE id=?', (rid,)).fetchone():
                # Represents entry into a trusted payload reader; no bodies or credentials stored.
                meter.append((surface, rid))
                allowed.append(rid)
        return allowed

def publish_fixture(path, token, rid, surface, transcript):
    # No I/O outside the disposable fixture. This models the final boundary:
    # a stale read or draft cannot become visible after a fence advances.
    with closing(db(path)) as c:
        c.execute('BEGIN IMMEDIATE')
        current = c.execute(
            'SELECT generation, revision, ready FROM checkpoint').fetchone()
        if current != token or not current[2]:
            return False
        if read(path, [rid], current[1], [], surface, current[0]) != [rid]:
            return False
        transcript.append((surface, rid))
        return True


def check_in_flight_publication(path):
    init(path)
    issued = snapshot(path)
    contexts = ('ui', 'model', 'outbound')
    for surface in contexts:
        meter = []
        assert read(path, ['M-01', 'M-03'], 0, meter, surface, 1) == ['M-01', 'M-03']
    allowed = []
    start_catchup(path, 1)
    for surface in contexts:
        assert not publish_fixture(path, issued, 'M-01', surface, allowed)
    forget = process(path, 'none', 1)
    assert forget.returncode == 0 and forget.stdout.strip() == 'ack'
    current = snapshot(path)
    for surface in contexts:
        # An already-read forgotten value cannot publish on either token.
        assert not publish_fixture(path, issued, 'M-01', surface, allowed)
        assert not publish_fixture(path, current, 'M-01', surface, allowed)
        # Even the control becomes stale; only a fresh read may retry.
        assert not publish_fixture(path, issued, 'M-03', surface, allowed)
        assert publish_fixture(path, current, 'M-03', surface, allowed)
    assert allowed == [(surface, 'M-03') for surface in contexts]


def check_publish_writer_serialization(path):
    """Exercise two independent SQLite connections, not a production publisher."""
    from concurrent.futures import ThreadPoolExecutor
    from threading import Event

    init(path)
    issued = snapshot(path)
    entered, release = Event(), Event()

    class LocalTranscript(list):
        def append(self, value):
            entered.set()
            assert release.wait(5), 'test did not release the local handoff'
            super().append(value)

    transcript = LocalTranscript()
    with ThreadPoolExecutor(max_workers=1) as pool:
        publishing = pool.submit(publish_fixture, path, issued, 'M-01', 'ui', transcript)
        try:
            assert entered.wait(5), 'publisher did not reach the local handoff'
            with closing(sqlite3.connect(path, isolation_level=None, timeout=0)) as contender:
                try:
                    contender.execute('BEGIN IMMEDIATE')
                except sqlite3.OperationalError as error:
                    assert error.sqlite_errorcode == sqlite3.SQLITE_BUSY
                else:
                    contender.execute('ROLLBACK')
                    raise AssertionError('forget could write during the publication boundary')
        finally:
            release.set()
        assert publishing.result(timeout=5)
    assert transcript == [('ui', 'M-01')]

    start_catchup(path, 1)
    settled = process(path, 'none', 1)
    assert settled.returncode == 0 and settled.stdout.strip() == 'ack'
    assert not publish_fixture(path, issued, 'M-01', 'ui', transcript)
    assert not publish_fixture(path, snapshot(path), 'M-01', 'ui', transcript)
    assert transcript == [('ui', 'M-01')]


def process(path, phase, revision=1, generation=1, candidate_ids=('M-01',)):
    return subprocess.run([sys.executable, __file__, 'child', str(path), phase, str(revision), str(generation),
                           *candidate_ids],
                          capture_output=True, text=True, timeout=10)

def check(path, expected, trusted_min_revision, trusted_generation=1):
    meter = []
    for surface in ('ui', 'model', 'outbound'):
        assert read(path, ['M-01', 'M-03'], trusted_min_revision, meter, surface, trusted_generation) == expected
    assert sorted(meter) == sorted((s, rid) for s in ('ui', 'model', 'outbound') for rid in expected)

def check_large_fence_set(path):
    # Measure only the synthetic fence boundary, not conversation throughput.
    manifest = json.loads(pathlib.Path(__file__).with_name(
        'd2_synthetic_manifest.json').read_text(encoding='utf-8'))
    scope = next(case for case in manifest['cases'] if case['id'] == 'throughput')
    count, turns = scope['minimumFences'], scope['minimumTurns']
    assert count > 5000 and turns >= 260
    forgotten = [f'fixture-forgotten-{i:05}' for i in range(count)]
    survivors = [f'fixture-turn-{i:05}' for i in range(turns)]
    init(path)
    start_catchup(path, 1, expected_ids=forgotten)
    # Seed the exact synthetic batch atomically, then close this connection.
    with closing(db(path)) as c:
        c.execute('BEGIN IMMEDIATE')
        c.executemany('INSERT INTO fence VALUES(?)', ((rid,) for rid in forgotten))
        c.execute('UPDATE checkpoint SET revision=1, ready=1')
        c.execute('COMMIT')
    assert snapshot(path) == (1, 1, 1)
    requests = forgotten[::2] + survivors + forgotten[1::2]
    for surface in ('ui', 'model', 'outbound'):
        meter = []
        observed = []
        for offset in range(0, len(requests), 128):
            observed.extend(read(path, requests[offset:offset + 128], 1, meter, surface, 1))
        assert observed == survivors
        assert meter == [(surface, rid) for rid in survivors]
    with closing(db(path)) as c:
        assert c.execute('SELECT count(*) FROM fence').fetchone()[0] == count
    return count, turns

def main():
    summary = []
    with tempfile.TemporaryDirectory(prefix='haley-forget-synthetic-', dir=pathlib.Path(__file__).parent) as folder:
        root = pathlib.Path(folder)
        for phase in ('after_fence','before_commit','after_commit','none'):
            path = root / (phase + '.sqlite')
            init(path)
            check(path, ['M-01', 'M-03'], 0)  # negative control: omission leaks the stale ID
            start_catchup(path, 1)
            check(path, [], 0)
            result = process(path, phase)
            fenced = phase in ('after_commit','none')
            assert result.returncode == (0 if phase == 'none' else 73), result.stderr
            assert (result.stdout.strip() == 'ack') == (phase == 'none')
            if fenced:
                assert snapshot(path) == (1, 1, 1)
                check(path, ['M-03'], 1)
            else:
                assert snapshot(path) == (1, 0, 0)
                check(path, [], 0)
            # Replay after process interruption; duplicate fence remains content-free.
            for _ in range(2):
                replay = process(path, 'none')
                assert replay.returncode == 0 and replay.stdout.strip() == 'ack'
                check(path, ['M-03'], 1)
            with closing(db(path)) as c:
                assert c.execute('SELECT count(*) FROM fence').fetchone()[0] == 1
            summary.append(phase)

        # A stale receipt must not publish a partial checkpoint after restart.
        partial = root / 'partial.sqlite'
        init(partial)
        start_catchup(partial, 2)
        try:
            start_catchup(partial, 1)
        except AssertionError:
            pass
        else:
            raise AssertionError('Catch-up target rolled backward')
        stale = process(partial, 'none', 1)
        assert stale.returncode == 0 and not stale.stdout.strip()
        assert snapshot(partial) == (1, 0, 0)
        check(partial, [], 1)
        check(partial, [], None)
        unsolicited = process(partial, 'none', 3)
        assert unsolicited.returncode == 0 and not unsolicited.stdout.strip()
        assert snapshot(partial) == (1, 0, 0)
        check(partial, [], 2)
        complete = process(partial, 'none', 2)
        assert complete.returncode == 0 and complete.stdout.strip() == 'ack'
        assert snapshot(partial) == (1, 2, 1)
        check(partial, ['M-03'], 2)
        assert not process(partial, 'none', 1).stdout.strip()
        check(partial, ['M-03'], 2)

        # Model a new current target issued by the independent test harness.
        start_catchup(partial, 3)
        check(partial, [], 2)
        superseding = process(partial, 'none', 3)
        assert superseding.returncode == 0 and superseding.stdout.strip() == 'ack'
        assert snapshot(partial) == (1, 3, 1)
        check(partial, ['M-03'], 3)

        # A correct generation and checkpoint cannot prove a complete deletion ledger.
        verified = root / 'manifest.sqlite'
        init(verified)
        start_catchup(verified, 1, expected_ids=('M-01', 'M-02'))
        for candidate in (('M-01',), ('M-01', 'M-04'), ('M-01', 'M-02', 'M-02')):
            invalid = process(verified, 'none', candidate_ids=candidate)
            assert invalid.returncode == 0 and not invalid.stdout.strip()
            assert snapshot(verified) == (1, 0, 0)
            check(verified, [], 1)
            with closing(db(verified)) as c:
                assert c.execute('SELECT id FROM fence').fetchall() == []
        valid = process(verified, 'none', candidate_ids=('M-02', 'M-01'))
        assert valid.returncode == 0 and valid.stdout.strip() == 'ack'
        assert snapshot(verified) == (1, 1, 1)
        for surface in ('ui', 'model', 'outbound'):
            meter = []
            assert read(verified, ['M-01', 'M-02', 'M-03'], 1, meter, surface, 1) == ['M-03']
            assert meter == [(surface, 'M-03')]
        # A later fixture-generated target cannot make a previously forgotten ID live.
        start_catchup(verified, 2, expected_ids=('M-02',))
        assert not process(verified, 'none', 2, candidate_ids=('M-02',)).stdout.strip()
        assert snapshot(verified) == (1, 1, 0)
        check(verified, [], 2)

        # Model separate persistence or a mismatched restore: kept cursor, old ledger.
        mismatched = root / 'cursor-ahead.sqlite'
        init(mismatched)
        start_catchup(mismatched, 1)
        with closing(db(mismatched)) as c:
            c.execute('UPDATE checkpoint SET revision=1, ready=1')
        assert snapshot(mismatched) == (1, 1, 1)
        check(mismatched, [], 1)
        assert not process(mismatched, 'none', 1, candidate_ids=()).stdout.strip()
        check(mismatched, [], 1)
        repaired = process(mismatched, 'none', 1)
        assert repaired.returncode == 0 and repaired.stdout.strip() == 'ack'
        check(mismatched, ['M-03'], 1)

        # Two agreeing backups are not evidence of freshness. A trusted current
        # minimum is supplied by the fixture; this does not implement that source.
        for role in ('A','W'):
            path = root / ('old-' + role + '.sqlite')
            init(path)
            check(path, [], 1)
            check(path, [], None)
            check(path, ['M-01','M-03'], 0)  # explicitly shows consequence of accepting stale authority
        # Identical numeric revisions do not authenticate a pairing generation.
        current = root / 'current-generation.sqlite'
        init(current, generation=2)
        start_catchup(current, 1, generation=2)
        mismatch = process(current, 'none', 1, generation=1)
        assert mismatch.returncode == 0 and not mismatch.stdout.strip()
        assert snapshot(current) == (2, 0, 0)
        check(current, [], 0, trusted_generation=2)
        matching = process(current, 'none', 1, generation=2)
        assert matching.returncode == 0 and matching.stdout.strip() == 'ack'
        assert snapshot(current) == (2, 1, 1)
        check(current, ['M-03'], 1, trusted_generation=2)
        check(current, [], 1, trusted_generation=1)
        check(current, [], 1, trusted_generation=None)
        for role in ('A', 'W'):
            old = root / ('generation-one-' + role + '.sqlite')
            init(old)
            # Raise the actually stored checkpoint, without a deletion fence.
            # Matching its numeric revision alone would permit the forgotten ID.
            with closing(db(old)) as c:
                c.execute('UPDATE checkpoint SET revision=1, target=1, expected_digest=?',
                          (ledger_digest(1, 1, []),))
            check(old, ['M-01', 'M-03'], 1, trusted_generation=1)
            check(old, [], 1, trusted_generation=2)
        check_superseded_ack(root / 'late-ack.sqlite')
        check_same_revision_manifest_conflict(root / 'same-revision.sqlite')
        check_in_flight_publication(root / 'in-flight.sqlite')
        check_publish_writer_serialization(root / 'writer-serialization.sqlite')
        fence_count, turn_count = check_large_fence_set(root / 'large.sqlite')
        print(json.dumps({'backend':sqlite3.sqlite_version, 'interruption_cases':summary,
          'stale_checkpoint_blocked':True, 'unsolicited_newer_blocked':True, 'harness_supersession_passed':True, 'deletion_manifest_checked':True, 'cursor_ahead_blocked':True, 'stale_generation_blocked':True, 'in_flight_publication_blocked':True, 'writer_serialization_checked':True, 'same_revision_manifest_conflict_blocked':True,'superseded_ack_blocked':True, 'fences_checked':fence_count, 'live_turn_ids_checked':turn_count, 'restored_replicas':2,'surfaces':3,'real_data':False,'production_sync':False}))
if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1] == 'child':
        apply(sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5]), tuple(sys.argv[6:]))
    else:
        main()
