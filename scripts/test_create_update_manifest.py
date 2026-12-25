import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from create_update_manifest import create_manifest

class ManifestTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.win = self.root / "NexVPN-Setup-0.2.1.exe"
        self.android = self.root / "NexVPN-0.2.1-android.apk"
        self.win.write_bytes(b"windows")
        self.android.write_bytes(b"android")

    def tearDown(self):
        self.temp.cleanup()

    def test_exact_contract_and_bytes(self):
        raw = create_manifest("0.2.1", 3, self.root)
        manifest = json.loads(raw)
        self.assertEqual(manifest["schema"], 1)
        self.assertEqual(manifest["version"], "0.2.1")
        self.assertEqual(manifest["build"], 3)
        for platform, file in (("windows", self.win), ("android", self.android)):
            self.assertEqual(manifest["assets"][platform], {
                "name": file.name,
                "size": file.stat().st_size,
                "sha256": hashlib.sha256(file.read_bytes()).hexdigest(),
            })
        self.assertEqual(raw, create_manifest("0.2.1", 3, self.root))

    def test_invalid_version_and_build(self):
        for version in ("v0.2.1", "01.2.1", "../0.2.1", "0.2.1-beta"):
            with self.assertRaises(ValueError):
                create_manifest(version, 3, self.root)
        with self.assertRaises(ValueError):
            create_manifest("0.2.1", 0, self.root)

    def test_missing_or_empty_asset(self):
        self.android.write_bytes(b"")
        with self.assertRaises(ValueError):
            create_manifest("0.2.1", 3, self.root)
        self.android.unlink()
        with self.assertRaises(ValueError):
            create_manifest("0.2.1", 3, self.root)

if __name__ == "__main__":
    unittest.main()
