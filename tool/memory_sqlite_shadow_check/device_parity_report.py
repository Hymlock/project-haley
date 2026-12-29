"""Compare same-device S0 and staged S1 fixture runs. Does not use a device."""
import json
import math
import re
import statistics
import sys
from collections import defaultdict
from pathlib import Path

DEVICES = ("RedMagic", "Motorola32")
CASES = ("command", "correction", "date", "unknown")
PHASES = {"cold": 3, "warm": 10}
SURFACES = ("app", "wake")
MEASURES = ("settled_ms", "first_speech_ms", "peak_mib")

def number(value):
    return type(value) in (int, float) and math.isfinite(value) and value >= 0

def p95(xs):
    xs = sorted(xs)
    return xs[math.ceil(.95 * len(xs)) - 1]

def compare(rows):
    groups = defaultdict(dict)
    setups = defaultdict(set)
    builds = defaultdict(set)
    problems = []
    comparisons = []
    for idx, row in enumerate(rows, 1):
        device, version, case, phase = (row.get(k) for k in ("device", "stage", "case", "phase"))
        if device not in DEVICES or version not in ("s0", "s1") or case not in CASES or phase not in PHASES:
            raise ValueError(f"unexpected labels in row {idx}")
        if type(row.get("passed")) is not bool or any(not number(row.get(k)) for k in MEASURES):
            raise ValueError(f"missing measurements in row {idx}")
        if row.get("offline") is not True or row.get("shadow") is not (version == "s1"):
            raise ValueError(f"wrong offline/shadow mode in row {idx}")
        if row.get("evidence") != "device":
            problems.append(f"{device}: includes non-device rows; cannot clear the device gate")
        model, locale, build, profile = [row.get(k) for k in ("model", "locale", "build", "profile")]
        if any(not isinstance(s, str) or not s.strip() for s in (model, locale, build, profile)):
            raise ValueError(f"missing reproducibility metadata in row {idx}")
        if not re.fullmatch(r"[0-9a-f]{7,40}", build) or not re.fullmatch(r"[0-9a-f]{64}", profile):
            raise ValueError(f"invalid build or profile digest in row {idx}")
        surface, trial = row.get("surface"), row.get("trial")
        if surface not in SURFACES or type(trial) is not int or trial < 1:
            raise ValueError(f"invalid surface or trial in row {idx}")
        setups[(device, version)].add((model, locale, profile))
        builds[(device, version)].add(build)
        group = groups[(device, surface, case, phase, version)]
        if trial in group:
            raise ValueError(f"duplicate trial in row {idx}")
        group[trial] = row

    if len({build for device in DEVICES for build in builds[(device, "s1")]}) != 1:
        problems.append("Devices must use the same exact S1 source")
    for device in DEVICES:
        if len(setups[(device, "s0")]) != 1 or setups[(device, "s0")] != setups[(device, "s1")]:
            problems.append(f"{device}: unmatched or missing model/locale/profile")
        if any(len(builds[(device, s)]) != 1 for s in ("s0", "s1")):
            problems.append(f"{device}: missing or mixed build")
        elif builds[(device, "s0")] != {"0664b6a"}:
            problems.append(f"{device}: S0 build is not the exact 0664b6a baseline")
        elif builds[(device, "s0")] == builds[(device, "s1")]:
            problems.append(f"{device}: the same build was entered for both stages")
        for surface in SURFACES:
            for case in CASES:
                for phase, n in PHASES.items():
                    old, new = [groups[(device, surface, case, phase, version)] for version in ("s0", "s1")]
                    label = f"{device}/{surface}/{case}/{phase}"
                    if old.keys() != new.keys() or len(old) < n:
                        problems.append(f"{label}: needs matching trials, at least {n} per stage")
                        continue
                    if not all(row["passed"] for stage in (old, new) for row in stage.values()):
                        problems.append(f"{label}: a baseline or candidate behavior check failed")
                    measured = {}
                    for name in MEASURES:
                        before, after = [[row[name] for row in stage.values()] for stage in (old, new)]
                        old_stats = [statistics.median(before), p95(before)]
                        new_stats = [statistics.median(after), p95(after)]
                        measured[name] = {"s0_p50_p95": old_stats, "s1_p50_p95": new_stats}
                        if any(y > x for x, y in zip(old_stats, new_stats)):
                            problems.append(f"{label}: {name} exceeds the baseline; inspect or repeat")
                    comparisons.append({"case": label, "samples_per_stage": len(old), "measures": measured})

    return {"status": "MEASURED_CASES_PASS" if not problems else "HOLD",
            "problems": sorted(set(problems)), "comparisons": comparisons,
            "scope": "timing and checked behavior only; SQLite durability and approval are separate"}

if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        fixture = []
        for device in DEVICES:
            for surface in SURFACES:
                for case in CASES:
                    for phase, n in PHASES.items():
                        for stage, build in (("s0", "0664b6a"), ("s1", "a123456")):
                            fixture.extend(dict(device=device, surface=surface, trial=i, stage=stage,
                                case=case, phase=phase, passed=True, settled_ms=100, first_speech_ms=45,
                                peak_mib=75, offline=True, shadow=stage == "s1", evidence="fixture",
                                model="synthetic-model", locale="en-US", build=build, profile="f" * 64)
                                for i in range(1, n + 1))
        result = compare(fixture)
        assert result["status"] == "HOLD" and len(result["comparisons"]) == 32
        assert all("non-device" in p for p in result["problems"])
        assert not compare([{**r, "evidence": "device"} for r in fixture])["problems"]
        assert any("matching trials" in p for p in compare(fixture[:-1])["problems"])
        assert any("profile" in p for p in compare(fixture[:-1] + [{**fixture[-1], "profile": "a" * 64}])["problems"])
        assert any("same exact S1" in p for p in compare(fixture[:-1] + [{**fixture[-1], "build": "a654321"}])["problems"])
        assert any("behavior" in p for p in compare([{**fixture[0], "passed": False}] + fixture[1:])["problems"])
        try:
            compare(fixture + [fixture[0]])
        except ValueError as err:
            assert "duplicate trial" in str(err)
        else:
            raise AssertionError("duplicate trials were accepted")
        fixture[-1]["first_speech_ms"] = 900
        assert any("first_speech_ms" in p for p in compare(fixture)["problems"])
        print("Device comparison self-test passed; no phone evidence collected")
    else:
        src = Path(sys.argv[1]).read_text(encoding="utf-8")
        print(json.dumps(compare([json.loads(line) for line in src.splitlines() if line.strip()]), indent=2))
