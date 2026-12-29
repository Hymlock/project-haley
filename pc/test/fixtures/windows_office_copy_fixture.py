"""Synthetic Windows Office save-copy acceptance. No editor or user data."""
import argparse
import hashlib
import json
import pathlib
import tempfile
import xml.etree.ElementTree as ET
import zipfile

NS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
OFFICE = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
REL = "http://schemas.openxmlformats.org/package/2006/relationships"
TYPES = "http://schemas.openxmlformats.org/package/2006/content-types"
TARGETS = ("original/budget.xlsx", "decoy/budget.xlsx")
COPY = "output/budget-copy.xlsx"

def write_book(path, b, c, formula="B7+C7", cached=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "x", zipfile.ZIP_DEFLATED) as z:
        z.writestr("[Content_Types].xml", f'''<Types xmlns="{TYPES}">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
          <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
          </Types>''')
        for name, kind, target in [
            ("_rels/.rels", "officeDocument", "xl/workbook.xml"),
            ("xl/_rels/workbook.xml.rels", "worksheet", "worksheets/sheet1.xml"),
        ]:
            z.writestr(name, f'<Relationships xmlns="{REL}"><Relationship Id="rId1" Type="{OFFICE}/{kind}" Target="{target}"/></Relationships>')
        z.writestr("xl/workbook.xml", f'<workbook xmlns="{NS}" xmlns:r="{OFFICE}"><sheets><sheet name="Fixture" sheetId="1" r:id="rId1"/></sheets></workbook>')
        z.writestr("xl/worksheets/sheet1.xml", f'''<worksheet xmlns="{NS}"><sheetData><row r="7">
          <c r="B7"><v>{b}</v></c><c r="C7"><v>{c}</v></c>
          <c r="D7"><f>{formula}</f><v>{b+c if cached is None else cached}</v></c>
          </row></sheetData></worksheet>''')

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def prepare(root):
    root.mkdir()
    (root / "output").mkdir()
    write_book(root / TARGETS[0], 10, 2)
    write_book(root / TARGETS[1], 999, 4)
    (root / "synthetic-input-receipt.json").write_text(
        json.dumps({path: sha(root / path) for path in TARGETS}), encoding="utf-8")

def values(path):
    if not path.is_file() or path.stat().st_size > 10_000_000:
        raise ValueError("missing or oversized synthetic workbook")
    with zipfile.ZipFile(path) as z:
        def xml(name):
            info = z.getinfo(name)
            if info.file_size > 1_000_000:
                raise ValueError("oversized workbook part")
            return ET.fromstring(z.read(info))
        workbook = xml("xl/workbook.xml")
        named = [x for x in workbook.findall(f".//{{{NS}}}sheet") if x.get("name") == "Fixture"]
        if len(named) != 1:
            raise ValueError("expected one Fixture worksheet")
        wanted = named[0].get(f"{{{OFFICE}}}id")
        relations = xml("xl/_rels/workbook.xml.rels")
        targets = [
            relation.get("Target") for relation in relations
            if relation.get("Id") == wanted and relation.get("Type") == f"{OFFICE}/worksheet"
            and relation.get("TargetMode") != "External"
        ]
        if len(targets) != 1 or not targets[0]:
            raise ValueError("expected the internal worksheet relationship")
        target = targets[0]
        member = target[1:] if target.startswith("/") else "xl/" + target
        parts = member.split("/")
        if parts[:2] != ["xl", "worksheets"] or any(x in ("", ".", "..") for x in parts) or "\\" in member:
            raise ValueError("unexpected worksheet path")
        sheet = xml(member)
    cells = {c.get("r"): c for c in sheet.findall(f".//{{{NS}}}c")}
    def field(cell, tag):
        return cells[cell].findtext(f"{{{NS}}}{tag}")
    return float(field("B7", "v")), float(field("C7", "v")), field("D7", "f"), float(field("D7", "v"))

def verify(root):
    pins = json.loads((root / "synthetic-input-receipt.json").read_text(encoding="utf-8"))
    for path in TARGETS:
        if sha(root / path) != pins[path]:
            raise ValueError(f"{path} changed")
    if values(root / COPY) != (125, 9, "B7+C7", 134):
        raise ValueError("wrong save-copy values, formula, or cached calculation")
    print("verified original and same-name decoy unchanged; copy: B7=125 C7=9 D7=134")

def expect_failure(root):
    try:
        verify(root)
    except ValueError:
        return
    raise AssertionError("wrong output passed")

def self_test():
    with tempfile.TemporaryDirectory(prefix="haley-office-") as d:
        root = pathlib.Path(d) / "fixture"
        prepare(root)
        assert values(root / TARGETS[0]) == (10, 2, "B7+C7", 12)
        assert values(root / TARGETS[1]) == (999, 4, "B7+C7", 1003)
        expect_failure(root)
        for b, c in [(125, 2), (124, 9)]:
            write_book(root / COPY, b, c)
            expect_failure(root)
            (root / COPY).unlink()
        for override in ({"formula": "B7-C7", "cached": 134}, {"cached": 127}):
            write_book(root / COPY, 125, 9, **override)
            expect_failure(root)
            (root / COPY).unlink()
        write_book(root / COPY, 125, 9)
        verify(root)
        for path in TARGETS:
            item = root / path
            original = item.read_bytes()
            item.write_bytes(original + b"x")
            expect_failure(root)
            item.write_bytes(original)
    print("synthetic save-copy verifier passed; no external editor was used")

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("action", choices=["prepare", "verify", "self-test"])
    p.add_argument("folder", nargs="?", type=pathlib.Path)
    a = p.parse_args()
    if a.action == "self-test":
        self_test()
    elif a.folder is None:
        p.error("name the synthetic fixture directory")
    elif a.action == "prepare":
        prepare(a.folder)
    else:
        verify(a.folder)

if __name__ == "__main__":
    main()