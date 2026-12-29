"""Check required original Jarvis services in the final binary APK manifest."""
import argparse
import re
import subprocess
import sys
from dataclasses import dataclass, field


@dataclass
class Node:
    kind: str
    attrs: dict[str, str] = field(default_factory=dict)
    kids: list["Node"] = field(default_factory=list)


def parse_tree(dump: str) -> Node:
    root = Node("root")
    stack = [(-1, root)]
    element = re.compile(r"^(\s*)E:\s+([\w.-]+)")
    attribute = re.compile(
        r'^\s*A:\s+(?:http://schemas.android.com/apk/res/android:|android:)'
        r'([\w.-]+)(?:\([^)]*\))?=("([^"]*)"|[^\s]+)'
    )
    for line in dump.splitlines():
        namespace = re.match(r"^(\s*)N:", line)
        if namespace:
            indent = len(namespace[1])
            while stack[-1][0] >= indent:
                stack.pop()
            continue
        if m := element.match(line):
            indent = len(m[1])
            while stack[-1][0] >= indent:
                stack.pop()
            node = Node(m[2])
            stack[-1][1].kids.append(node)
            stack.append((indent, node))
        elif m := attribute.match(line):
            stack[-1][1].attrs[m[1]] = m[3] if m[3] is not None else m[2]
    return root


def contains(kids: list[Node], kind: str, name: str) -> bool:
    return any(x.kind == kind and x.attrs.get("name") == name for x in kids)


def failures(dump: str, require_screen: bool) -> list[str]:
    root = parse_tree(dump)
    services = [
        child for manifest in root.kids if manifest.kind == "manifest"
        for app in manifest.kids if app.kind == "application"
        for child in app.kids if child.kind == "service"
    ]
    expected = [
        ("com.local.haley.agent.HaleyAssistantService", "BIND_VOICE_INTERACTION",
         "android.service.voice.VoiceInteractionService", "android.voice_interaction")
    ]
    if require_screen:
        expected.append((
            "com.privateagent.private_agent.AgentAccessibilityService",
            "BIND_ACCESSIBILITY_SERVICE",
            "android.accessibilityservice.AccessibilityService",
            "android.accessibilityservice",
        ))
    errors = []
    for name, perm, action, meta in expected:
        matches = [s for s in services if s.attrs.get("name") in (name, "." + name.rsplit(".", 1)[-1])]
        if len(matches) != 1:
            errors.append(f"{name}: expected one packaged service, found {len(matches)}")
            continue
        service = matches[0]
        if service.attrs.get("permission") != "android.permission." + perm:
            errors.append(f"{name}: missing Android binding protection")
        if service.attrs.get("enabled") == "false" or service.attrs.get("exported") != "true":
            errors.append(f"{name}: not available for Android to bind")
        if not any(
            x.kind == "intent-filter" and contains(x.kids, "action", action)
            for x in service.kids
        ):
            errors.append(f"{name}: missing required intent action")
        if not any(
            x.kind == "meta-data" and x.attrs.get("name") == meta and x.attrs.get("resource")
            for x in service.kids
        ):
            errors.append(f"{name}: missing configuration resource")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk")
    parser.add_argument("--aapt2", required=True)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--pilot", action="store_true", help="requires original Jarvis screen control")
    mode.add_argument("--voice-only", action="store_true", help="explicit limited test profile")
    args = parser.parse_args()
    result = subprocess.run(
        [args.aapt2, "dump", "xmltree", "--file", "AndroidManifest.xml", args.apk],
        capture_output=True, text=True, encoding="utf-8", errors="replace", check=False,
    )
    if result.returncode:
        print(result.stderr, file=sys.stderr)
        return 2
    errors = failures(result.stdout, args.pilot)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print("Required compiled Android services verified. Runtime opt-in and behavior not tested.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
