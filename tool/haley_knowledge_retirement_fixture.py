
"""Verify the Kotlin knowledge-index retirement SQL with purely synthetic input."""
from contextlib import closing
from itertools import product
from pathlib import Path
import re
import sqlite3
import tempfile

SOURCE = (
    Path(__file__).resolve().parents[1]
    / "android/app/src/main/kotlin/com/privateagent/private_agent/HaleyKnowledgeChannel.kt"
)
kotlin = SOURCE.read_text(encoding="utf-8")
method = kotlin.split("fun retireConversationCopies()", 1)[1].split("fun meta(", 1)[0]
legacy = re.search(r'val legacy = "([^"]+)"', method).group(1)
delete_chunks = re.search(r'db.delete\("chunks", "([^"]+)"', method).group(1).replace("$legacy", legacy)
optimize = re.search(r'db.execSQL\("(INSERT INTO chunks.*?\))"\)', method).group(1)
vacuum = re.search(r'db.execSQL\("(VACUUM)"\)', method).group(1)
checkpoint = re.search(r'db.rawQuery\("(PRAGMA wal_checkpoint\(TRUNCATE\))"', method).group(1)
marker = "synthetic retired zzorchidquartzmarker"

with tempfile.TemporaryDirectory(prefix="test-haley-retired-index-") as tmp:
    for module, journal in product(("fts4", "fts5"), ("delete", "wal")):
        file = Path(tmp) / f"{module}-{journal}.db"
        with closing(sqlite3.connect(file)) as db:
            db.executescript(
                f"PRAGMA journal_mode={journal};"
                "CREATE TABLE docs (key TEXT PRIMARY KEY, name TEXT, kind TEXT, size INTEGER);"
                "CREATE TABLE meta(k TEXT PRIMARY KEY,v TEXT);"
                f"CREATE VIRTUAL TABLE chunks USING {module}(body, doc);"
            )
            for key, name, kind, body in (
                ("Talk:legacy", "Synthetic private source", "Conversation", marker + " one"),
                ("opaque-old", "Synthetic private source", " conversation ", marker + " two"),
                ("note:keep", "Note", "note", "Keep fictional document"),
                ("photo:7", "Photo", "photo", "Keep fictional image caption"),
            ):
                db.execute("INSERT INTO docs VALUES(?,?,?,?)", (key, name, kind, 1))
                db.execute("INSERT INTO chunks VALUES(?,?)", (body, key))
            db.execute("INSERT INTO chunks VALUES(?,?)", (marker + " orphan", "talk:orphan"))
            db.commit()
        assert marker.encode() in file.read_bytes()

        with closing(sqlite3.connect(file)) as db:
            db.execute("PRAGMA secure_delete=ON")
            with db:
                db.execute(f"DELETE FROM chunks WHERE {delete_chunks}")
                db.execute(f"DELETE FROM docs WHERE {legacy}")
                db.execute(optimize)
            db.execute(vacuum)
            if journal == "wal":
                assert db.execute(checkpoint).fetchone() == (0, 0, 0)
                assert file.with_name(file.name + "-wal").stat().st_size == 0
            assert db.execute("SELECT doc,body FROM chunks ORDER BY doc").fetchall() == [
                ("note:keep", "Keep fictional document"),
                ("photo:7", "Keep fictional image caption"),
            ]
            assert not db.execute(
                "SELECT doc FROM chunks WHERE chunks MATCH 'zzorchidquartzmarker'"
            ).fetchall()
        assert marker.encode() not in file.read_bytes()
        assert len(list(Path(tmp).glob(f"{module}-{journal}.db*"))) == 1
        print(f"{module}/{journal}: scope, retained payloads and compacted synthetic DB verified")
