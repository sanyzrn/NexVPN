import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from create_update_manifest import create_manifest
from release_version import prepare, PUB, TARGETS


class ReleaseDryRun(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        repo = Path(__file__).resolve().parents[1]
        for name in [PUB, *TARGETS]:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(repo / name, path)

    def test_patch_build_and_signed_contract(self):
        old, build = prepare(self.root, False)
        version, number = prepare(self.root, True)
        self.assertEqual(number, build + 1)
        major, minor, patch = old.split(".")
        self.assertEqual(version, f"{major}.{minor}.{int(patch) + 1}")
        self.assertEqual(prepare(self.root, False), (version, number))
        for name in [f"NexVPN-Setup-{version}.exe", f"NexVPN-{version}-android.apk"]:
            (self.root / name).write_bytes(b"fixture")
        raw = create_manifest(version, number, self.root)
        self.assertEqual(json.loads(raw)["build"], number)
        (self.root / "manifest").write_bytes(raw)
        def openssl(*args):
            subprocess.run(["openssl", *args], cwd=self.root, check=True)
        openssl("genpkey", "-algorithm", "Ed25519", "-out", "ephemeral.pem")
        openssl("pkey", "-in", "ephemeral.pem", "-pubout", "-out", "public.pem")
        openssl("pkeyutl", "-sign", "-rawin", "-inkey", "ephemeral.pem",
                "-in", "manifest", "-out", "sig")
        openssl("pkeyutl", "-verify", "-rawin", "-pubin", "-inkey", "public.pem",
                "-in", "manifest", "-sigfile", "sig")
        self.assertEqual((self.root / "sig").stat().st_size, 64)

    def test_drift_fails_before_writing(self):
        original = (self.root / PUB).read_bytes()
        (self.root / next(iter(TARGETS))).write_text("wrong")
        with self.assertRaises(ValueError):
            prepare(self.root, True)
        self.assertEqual((self.root / PUB).read_bytes(), original)
