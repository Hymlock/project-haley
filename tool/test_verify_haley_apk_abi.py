"""Synthetic ZIP fixtures only. No model weights or device required."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from zipfile import ZipFile

from verify_haley_apk_abi import verify, verify_in_place, verify_plugin_registrant, verify_update_identity


class Packaging(unittest.TestCase):
    def inspect(self, *extra, marker=True, legacy=False, machine=183):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "fixture.apk"
            with ZipFile(path, "w") as apk:
                if marker:
                    apk.writestr("assets/chat/variant-mobile.txt", "Q")
                apk.writestr("lib/arm64-v8a/libhaley_chat.so",
                             b"\x7fELF\x02\x01" + bytes(12) + machine.to_bytes(2, "little"))
                for name in extra:
                    apk.writestr(name, b"x")
            return verify(path, ["arm64-v8a"], ["chat"], legacy_chat=legacy)

    def test_external_chat(self):
        self.assertEqual(self.inspect(), [])
        self.assertIn("variant-mobile", self.inspect(marker=False)[0])
        self.assertIn("wrong ELF", self.inspect(machine=40)[0])

    def test_legacy_still_validates_every_shard(self):
        self.assertEqual(len(self.inspect(legacy=True)), 4)
        self.assertIn("wrong byte count", self.inspect("assets/chat/qwen-0.bin", legacy=True)[0])
        self.assertIn("unexpected", self.inspect("assets/chat/qwen-0.bin")[0])

    def test_in_place_preserves_plugins_assets_and_nonempty_contents(self):
        with TemporaryDirectory() as folder:
            old, apk = (Path(folder) / name for name in ("old.apk", "candidate.apk"))
            plugin = "lib/arm64-v8a/libffmpegkit.so"
            asset = "assets/flutter_assets/packages/some_plugin/offline.dat"
            model = "assets/ocr/example.tflite"
            with ZipFile(old, "w") as bundle:
                for name in (plugin, asset, model, "classes23.dex", "META-INF/OLD.SF"):
                    bundle.writestr(name, b"baseline")
            with ZipFile(apk, "w") as bundle:
                bundle.writestr(model, b"baseline")
                bundle.writestr(asset, b"")
                bundle.writestr("classes21.dex", b"repacked")
            errors, unchanged = verify_in_place(apk, old, [], [])
            self.assertEqual(unchanged, [model])
            self.assertEqual(errors, ["missing from the installed baseline: " + plugin,
                                      "empty replacement for an installed payload: " + asset])
            with ZipFile(apk, "w") as bundle:
                for name in (plugin, asset, model):
                    bundle.writestr(name, b"changed")
            errors, unchanged = verify_in_place(apk, old, [], [])
            self.assertEqual(unchanged, [])
            self.assertEqual(errors, ["model packed in the app: " + model])

    def test_registrant_identifies_substitution_even_when_count_matches(self):
        audio = "    new-instance v2, Lcom/example/AudioPlugin;\n"
        video = "    new-instance v2, Lcom/example/VideoPlugin;\n"
        replacement = "    new-instance v10, Lcom/example/OtherPlugin;\n"
        def report(lines):
            return (
                ".class public final Lio/flutter/plugins/GeneratedPluginRegistrant;\n"
                ".method public static registerWith(Lio/flutter/embedding/engine/FlutterEngine;)V\n"
                + lines + ".end method\n"
            )

        self.assertEqual(verify_plugin_registrant(report(audio + video), report(video + audio)), [])
        self.assertEqual(verify_plugin_registrant(report(audio + replacement), report(audio + video)), [
            "installed Flutter registration missing: com.example.VideoPlugin",
            "unexpected Flutter registration: com.example.OtherPlugin",
        ])
        self.assertEqual(len(verify_plugin_registrant(audio + video, report(audio + video))), 1)

    def test_in_place_identity_rejects_other_package_signer_or_version(self):
        def badging(package="com.example.haley", version=10):
            return f"package: name='{package}' versionCode='{version}' versionName='dev'\n"
        def signing(*digests):
            return "Verifies\n" + "".join(
                f"Signer #{i} certificate SHA-256 digest: {value}\n"
                for i, value in enumerate(digests, 1)
            )
        pkg = "com.example.haley"
        a = signing("a" * 64)
        def compare(candidate, certificate, baseline=None, old_certificate=None):
            return verify_update_identity(candidate, baseline or badging(),
                                          certificate, old_certificate or a, pkg)
        self.assertEqual(compare(badging(), a), [])
        self.assertEqual(compare(badging(version=11), a), [])
        self.assertIn("candidate package", compare(badging("com.example.haley.qa"), a)[0])
        self.assertIn("baseline package", compare(badging(), a, baseline=badging("com.example.other"))[0])
        self.assertIn("signer", compare(badging(), signing("b" * 64))[0])
        self.assertIn("signer", compare(badging(), signing("a" * 64, "b" * 64))[0])
        self.assertIn("version", compare(badging(version=9), a)[0])
        self.assertIn("verified", compare(badging(), a.replace("Verifies", "DOES NOT VERIFY"))[0])
        self.assertIn("verified", compare(badging(), signing("not-a-digest"))[0])

    def test_packed_weights_are_not_exempt(self):
        for name in ["model.onnx.pack", "chat.GGUF", "model.ONNX", "x.safetensors", "x.gguf.pack", "model.tflite"]:
            with self.subTest(name=name):
                self.assertIn("model packed", self.inspect("assets/models/" + name)[0])


if __name__ == "__main__":
    unittest.main()
