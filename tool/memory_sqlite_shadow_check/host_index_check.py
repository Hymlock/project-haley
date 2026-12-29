"""Host SQLite capacity/index check only, using generated opaque rows."""
from contextlib import closing
import json
import pathlib
import re
import sqlite3
import sys
import tempfile

src = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
table = re.search(r'private static final String TABLE = "([a-z0-9_]+)";', src)[1]
# The project source splits the DDL around its table name, and across strings.
ddl = re.search(r'db\.execSQL\("CREATE TABLE IF NOT EXISTS " \+ TABLE \+ "(.*?)"\);',
                src, re.S)
if ddl is None:
    raise SystemExit("unrecognized Android schema")
suffix = re.sub(r'"\s*\+\s*"', "", ddl[1])
with tempfile.TemporaryDirectory(prefix="haley-opaque-sqlite-", dir=sys.argv[2]) as work:
    dbfile = pathlib.Path(work) / "check.db"
    db = sqlite3.connect(dbfile)
    assert db.execute("PRAGMA journal_mode=DELETE").fetchone()[0] == "delete"
    db.execute("PRAGMA synchronous=FULL")
    assert db.execute("PRAGMA synchronous").fetchone()[0] == 2
    db.execute(f"CREATE TABLE IF NOT EXISTS {table}{suffix}")
    epoch = "1" * 32
    for n in (200, 500, 2000, 20000):
        cur = db.execute(f"select count(*) from {table}").fetchone()[0]
        db.executemany(f"insert into {table} values(?, ?, ?)",
            ((epoch, f"{i:032x}", bytes(192)) for i in range(cur, n)))
        db.commit()
        lookup = f"select envelope from {table} where epoch=? and op=?"
        args = (epoch, f"{n-1:032x}")
        plan = db.execute("EXPLAIN QUERY PLAN " + lookup, args).fetchone()[3]
        assert "INDEX" in plan.upper(), plan
        assert len(db.execute(lookup, args).fetchone()[0]) == 192
        assert db.execute(f"select count(*) from {table}").fetchone() == (n,)
        print(json.dumps({"rows": n, "indexed_lookup": True, "db_bytes": dbfile.stat().st_size}))
    db.close()
    with closing(sqlite3.connect(dbfile)) as reopened:
        assert reopened.execute(f"select count(*) from {table}").fetchone() == (20000,)
    print(json.dumps({"sqlite": sqlite3.sqlite_version, "reopen_rows": 20000,
        "scope": "Windows host SQLite; opaque dummy bytes; not encryption, Android or recall"}))
