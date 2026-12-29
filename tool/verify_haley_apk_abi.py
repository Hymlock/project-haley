"""Fail packaging verification if advertised native features cannot run on a target ABI."""
from collections import Counter
from pathlib import Path
from zipfile import ZipFile
import argparse
import hashlib
import re
import struct

MACHINES = {"armeabi-v7a": 40, "arm64-v8a": 183, "x86": 3, "x86_64": 62}
FEATURES = {
    "chat": "libhaley_chat.so",
    "image": "libhaley_image.so",
    "wake": "libhaley_tokenizer.so",
    "code": "libhaley_code.so",
    "audio": "libhaley_audio.so",
    "office": "libandroidapp.so",
}

OFFICE_LIBRARIES = (
    "liblo-native-code.so", "liboopdf.so", "libpdfium.so", "libc++_shared.so",
    "libfreebl3.so", "libnspr4.so", "libnss3.so", "libnssckbi.so",
    "libnssdbm3.so", "libnssutil3.so", "libplc4.so", "libplds4.so",
    "libsmime3.so", "libsoftokn3.so", "libsqlite3.so", "libssl3.so",
)
EXTRA_LIBRARIES = {"office": OFFICE_LIBRARIES}
CHAT_SHARDS = {
    f"assets/chat/qwen-{i}.bin": size
    for i, size in enumerate((536870912, 536870912, 536870912, 465005664))
}
# No model is packed in the app (owner, Dec 6): weights live in their folders on the phone.
ASSETS = {
    "chat": ("assets/chat/variant-mobile.txt",),
    "image": (),
    "wake": (),
    "audio": (
        "assets/legal/audio/LICENSE.md", "assets/legal/audio/LICENSE_T5.md",
        "assets/legal/audio/NOTICE", "assets/legal/audio/README.md",
    ),
    "office": (
        "assets/dist/cool.html", "assets/program/services.rdb",
        "assets/program/fundamentalrc",
        "assets/license.html", "assets/unpack/program/offapi.rdb",
    ),
}

def verify(apk, abis, features, *, legacy_chat=False):
    errors = []
    if apk.stat().st_size >= 2**32:
        errors.append("APK exceeds the ZIP32 size limit")
    with ZipFile(apk) as bundle:
        entries = {}
        for entry in bundle.infolist():
            entries.setdefault(entry.filename, []).append(entry)
        for feature in features:
            required = ASSETS.get(feature, ())
            if feature == "chat" and legacy_chat:
                required = (*required, *CHAT_SHARDS)
            for member in required:
                matches = entries.get(member, ())
                if len(matches) != 1 or matches[0].file_size == 0:
                    errors.append(f"{feature}: expected one nonempty {member}")
                elif member in CHAT_SHARDS and matches[0].file_size != CHAT_SHARDS[member]:
                    errors.append(f"chat: wrong byte count for {member}")
        for member in entries:
            lower = member.lower()
            shard = lower.startswith("assets/chat/qwen-") and lower.endswith(".bin")
            if shard and not (legacy_chat and "chat" in features and member in CHAT_SHARDS):
                errors.append(f"unexpected chat model shard: {member}")
            if lower.startswith("assets/") and lower.endswith((".gguf", ".onnx", ".onnx.pack", ".gguf.pack", ".safetensors", ".tflite")):
                errors.append(f"model packed in the app: {member}")
        for abi in abis:
            for feature in features:
                for name in (FEATURES[feature], *EXTRA_LIBRARIES.get(feature, ())):
                    member = f"lib/{abi}/{name}"
                    matches = entries.get(member, ())
                    if len(matches) != 1 or matches[0].file_size < 20:
                        errors.append(f"{feature}: expected one nonempty {member}")
                        continue
                    with bundle.open(matches[0]) as binary:
                        header = binary.read(20)
                    elf_class = 2 if abi in {"arm64-v8a", "x86_64"} else 1
                    if (len(header) < 20 or header[:6] != b"\x7fELF" + bytes((elf_class, 1))
                            or struct.unpack_from("<H", header, 18)[0] != MACHINES[abi]):
                        errors.append(f"{feature}: wrong ELF ABI in {member}")
    return errors


_DEX = re.compile(r"classes(?:[0-9]+)?\.dex\Z")
_MODEL_ERROR = "model packed in the app: "


def _sha256(bundle, name):
    digest = hashlib.sha256()
    with bundle.open(name) as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.digest()


def verify_in_place(apk, installed, abis, features, *, legacy_chat=False):
    """In-place development update: check continuity against the exact installed APK.

    The CLI can additionally verify aapt/apksigner identity reports. Preserve
    payload paths, not derived DEX shard numbers or signing envelopes. Existing
    voice/OCR assets may remain byte-identical; new weights still fail the
    normal check and the standalone release check remains strict.
    """
    errors = verify(apk, abis, features, legacy_chat=legacy_chat)
    unchanged_models = []
    with ZipFile(installed) as old, ZipFile(apk) as new:
        entries = {entry.filename for entry in new.infolist() if not entry.is_dir()}
        for entry in old.infolist():
            path = entry.filename
            if entry.is_dir() or path.startswith("META-INF/") or _DEX.fullmatch(path):
                continue
            if path not in entries:
                errors.append(f"missing from the installed baseline: {path}")
            elif path.startswith(("lib/", "assets/")) and entry.file_size and not new.getinfo(path).file_size:
                errors.append(f"empty replacement for an installed payload: {path}")
        for error in errors[:]:
            if error.startswith(_MODEL_ERROR):
                name = error[len(_MODEL_ERROR):]
                if name in old.namelist() and _sha256(old, name) == _sha256(new, name):
                    errors.remove(error)
                    unchanged_models.append(name)
    return errors, unchanged_models


_PLUGIN_CLASS = re.compile(
    r"^\s*new-instance\s+v[0-9]+,\s+L([\w/$]+);\s*$", re.MULTILINE
)


_REGISTRANT = re.compile(
    r"^\.class [^\n]*Lio/flutter/plugins/GeneratedPluginRegistrant;\s*$", re.MULTILINE
)
_REGISTER_WITH = re.compile(
    r"^\.method [^\n]* registerWith\(Lio/flutter/embedding/engine/FlutterEngine;\)V\s*$"
    r"(.*?)^\.end method\s*$", re.MULTILINE | re.DOTALL
)


def _plugin_classes(code):
    method = _REGISTER_WITH.search(code) if _REGISTRANT.search(code) else None
    return Counter(_PLUGIN_CLASS.findall(method.group(1))) if method else Counter()


def verify_plugin_registrant(candidate_code, installed_code):
    """Compare APK Analyzer's generated registerWith disassembly for matching variants."""
    old = _plugin_classes(installed_code)
    new = _plugin_classes(candidate_code)
    if not old or not new:
        return ["missing or unreadable generated Flutter registrant"]
    return [
        *(f"installed Flutter registration missing: {name.replace('/', '.')}"
          for name in sorted((old - new).elements())),
        *(f"unexpected Flutter registration: {name.replace('/', '.')}"
          for name in sorted((new - old).elements())),
    ]


_PACKAGE = re.compile(r"^package: name='([A-Za-z0-9_.]+)' versionCode='([0-9]+)'", re.MULTILINE)
_CERT = re.compile(r"^Signer #([0-9]+) certificate SHA-256 digest:\s*([A-Fa-f0-9]{64})\s*$", re.MULTILINE)
_VERIFIED = re.compile(r"^Verifies\s*$", re.MULTILINE)


def _package_line(report):
    parsed = _PACKAGE.findall(report)
    return (parsed[0][0], int(parsed[0][1])) if len(parsed) == 1 else None


def _verified_signers(report):
    if not _VERIFIED.search(report):
        return None
    rows = _CERT.findall(report)
    headers = re.findall(r"^Signer #[0-9]+ certificate SHA-256 digest:", report, re.MULTILINE)
    if not rows or len(headers) != len(rows) or len({i for i, _ in rows}) != len(rows):
        return None
    return sorted(digest.lower() for _, digest in rows)


def verify_update_identity(candidate_badging, installed_badging, candidate_signing, installed_signing,
                           expected_package):
    """Check reports from successful aapt badging and apksigner verify --verbose --print-certs."""
    candidate = _package_line(candidate_badging)
    baseline = _package_line(installed_badging)
    errors = []
    if baseline is None or baseline[0] != expected_package:
        errors.append("installed baseline package does not match the selected phone profile")
    if candidate is None or candidate[0] != expected_package:
        errors.append("candidate package does not match the selected phone profile")
    if candidate is not None and baseline is not None and candidate[1] < baseline[1]:
        errors.append("candidate version code is lower than the installed version")
    before = _verified_signers(installed_signing)
    after = _verified_signers(candidate_signing)
    if before is None or after is None:
        errors.append("both APKs require complete verified SHA-256 signing reports")
    elif before != after:
        errors.append("candidate signer does not match the installed APK")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("--abi", choices=MACHINES, action="append", required=True)
    parser.add_argument("--feature", choices=FEATURES, action="append", required=True)
    parser.add_argument("--legacy-chat", action="store_true",
                        help="Inspect an old four-shard Qwen package instead of external chat weights")
    parser.add_argument("--against-installed", type=Path,
                        help="Also preserve the exact installed development APK's packaged capabilities")
    parser.add_argument("--registrant-code", type=Path,
                        help="APK Analyzer dex code report for the candidate's generated registerWith")
    parser.add_argument("--installed-registrant-code", type=Path,
                        help="Matching report for the exact installed development APK")
    parser.add_argument("--expected-package",
                        help="Require full in-place identity, signing and plugin continuity for this package")
    parser.add_argument("--candidate-badging", type=Path, help="Candidate aapt dump badging report")
    parser.add_argument("--installed-badging", type=Path, help="Installed aapt dump badging report")
    parser.add_argument("--candidate-signing", type=Path, help="Successful candidate apksigner verify --verbose --print-certs report")
    parser.add_argument("--installed-signing", type=Path, help="Successful installed apksigner verify --verbose --print-certs report")
    args = parser.parse_args()
    if bool(args.registrant_code) != bool(args.installed_registrant_code):
        parser.error("supply both generated registrant reports for identity comparison")
    if args.registrant_code and not args.against_installed:
        parser.error("registrant reports require --against-installed")
    identity = (args.candidate_badging, args.installed_badging,
                args.candidate_signing, args.installed_signing)
    if args.expected_package or any(identity):
        if (not args.expected_package or not all(identity) or not args.against_installed or
                not args.registrant_code or not args.installed_registrant_code):
            parser.error("full identity check needs --expected-package, --against-installed, both registrants, both badging and both signing reports")
        if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+", args.expected_package):
            parser.error("invalid expected package name")
    if args.against_installed is None:
        errors = verify(args.apk, args.abi, args.feature, legacy_chat=args.legacy_chat)
    else:
        errors, unchanged = verify_in_place(args.apk, args.against_installed,
                                            args.abi, args.feature, legacy_chat=args.legacy_chat)
        if unchanged:
            print(f"Preserved {len(unchanged)} byte-identical bundled voice/OCR assets")
    if args.registrant_code:
        try:
            errors.extend(verify_plugin_registrant(
                args.registrant_code.read_text(encoding="utf-8-sig"),
                args.installed_registrant_code.read_text(encoding="utf-8-sig")))
        except (OSError, UnicodeError) as error:
            errors.append(f"could not read generated registrant reports: {error}")
    if args.expected_package:
        try:
            errors.extend(verify_update_identity(
                *(p.read_text(encoding="utf-8-sig") for p in identity), args.expected_package))
        except (OSError, UnicodeError) as error:
            errors.append(f"could not read package or signing reports: {error}")
    if errors:
        parser.exit(1, "\n".join(errors) + "\n")
    if args.expected_package:
        print("Verified package, version, signing certificates and installed plugins against the selected profile")
    elif args.against_installed:
        print("Payload comparison only; full package, signer and plugin continuity was not verified")
    print("Verified bundled assets and native ABI for " + ", ".join(args.feature))

if __name__ == "__main__":
    main()
