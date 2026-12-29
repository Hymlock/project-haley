"""Windows SQLite process-exit fixture with synthetic bytes, not on-device power loss."""
import hashlib
import sqlite3
import subprocess
import sys
import tempfile
from contextlib import closing
from pathlib import Path

SCHEMA = ("CREATE TABLE IF NOT EXISTS shadow_op_v1 (epoch TEXT NOT NULL,"
          " op TEXT NOT NULL, envelope BLOB NOT NULL, PRIMARY KEY (epoch, op))")
ERA = "1" * 32
OP = "2" * 32
EXACT = b"opaque synthetic fixture, not an owner's memory"

def stage(path, stop):
    with closing(sqlite3.connect(path)) as db:
        assert db.execute("PRAGMA journal_mode=DELETE").fetchone() == ("delete",)
        db.execute("PRAGMA synchronous=FULL")
        assert db.execute("PRAGMA synchronous").fetchone() == (2,)
        db.execute(SCHEMA)
        db.execute("BEGIN EXCLUSIVE")
        row = db.execute("SELECT envelope FROM shadow_op_v1 WHERE epoch=? AND op=?",
                         (ERA, OP)).fetchone()
        if row is None:
            db.execute("INSERT INTO shadow_op_v1 VALUES (?, ?, ?)", (ERA, OP, EXACT))
        else:
            assert row == (EXACT,)
        if stop == "before":
            __import__("os")._exit(70)
        db.commit()
        if stop == "after":
            __import__("os")._exit(71)

def actual(path):
    with closing(sqlite3.connect(path)) as db:
        db.execute(SCHEMA)
        return db.execute("SELECT epoch,op,envelope FROM shadow_op_v1").fetchall()

def run(root):
    with tempfile.TemporaryDirectory(prefix="haley-shadow-exit-", dir=root) as scratch:
        path = Path(scratch) / "shadow.db"
        # Synthetic authoritative anchor survives transport queue trimming.
        source = {"epoch": ERA, "accepted": {OP: EXACT}, "pending": {OP}}
        for name, expected in (("before", 70), ("after", 71)):
            result = subprocess.run([sys.executable, __file__, str(path), name], check=False)
            assert result.returncode == expected, result.returncode
            assert source["pending"] == {OP}
            assert actual(path) == ([] if name == "before" else [(ERA, OP, EXACT)])
        stage(path, "none")
        rows = actual(path)
        assert len(rows) == 1 and rows[0][:2] == (ERA, OP)
        assert hashlib.sha256(rows[0][2]).digest() == hashlib.sha256(source["accepted"][OP]).digest()
        source["pending"].remove(OP)
        # Model disappearance of a shadow after the source side would have accepted it.
        with closing(sqlite3.connect(path)) as db:
            db.execute("DELETE FROM shadow_op_v1")
            db.commit()
        assert actual(path) == []
        assert source["accepted"][OP] == EXACT
        stage(path, "none")
        assert actual(path) == [(ERA, OP, EXACT)]
        # Forget changes the source era. The old staged row is no longer eligible.
        source["accepted"].pop(OP)
        source["epoch"] = "3" * 32
        assert all(row[0] != source["epoch"] for row in actual(path))
    print("8 scoped host SQLite crash/reopen checks passed; source modeled, Android not executed")

if __name__ == "__main__":
    if len(sys.argv) == 3:
        stage(sys.argv[1], sys.argv[2])
    else:
        run(sys.argv[1])
