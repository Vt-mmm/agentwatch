"""Signing tool checks with throwaway keys: python3 -m unittest discover -s scripts/tests"""
import importlib.util
import json
import os
import shutil
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("windows_release", ROOT / "scripts/windows-release.py")
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)


class WindowsRelease(unittest.TestCase):
    def setUp(self):
        self.base = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.base)
        self.root = self.source("source")
        self.key = self.base / "keys/release.pem"
        self.packages = self.base / "packages"
        self.packages.mkdir()
        for name in tool.ASSETS:
            (self.packages / name).write_bytes(name.encode() * 100)

    def source(self, name):
        root = self.base / name
        (root / "windows").mkdir(parents=True)
        shutil.copy(ROOT / "windows/install.ps1", root / "windows")
        (root / "windows/release-public-key.txt").write_text(tool.NOT_SET + "\n")
        tool.pin(tool.NOT_SET, root)
        return root

    def test_an_unset_key_stops_a_release(self):
        with self.assertRaisesRegex(tool.ReleaseError, "not set"):
            tool.pinned_key(self.root)

    def test_keygen_pins_the_same_key_in_the_app_and_the_installer(self):
        before = (self.root / "windows/install.ps1").read_bytes()
        tool.keygen(self.key, None, self.root)
        key = tool.pinned_key(self.root)
        self.assertEqual(key, tool.public_key(self.key))
        if os.name == "posix":
            self.assertEqual(self.key.stat().st_mode & 0o077, 0)
        self.assertEqual((self.root / "windows/install.ps1").read_bytes().replace(key.encode(), tool.NOT_SET.encode()), before)

    def test_a_passphrase_protects_the_private_key(self):
        tool.keygen(self.key, "right passphrase", self.root)
        self.assertIn("ENCRYPTED", self.key.read_text())
        self.addCleanup(setattr, tool, "passphrase", tool.passphrase)
        tool.passphrase = lambda key: "wrong passphrase"
        with self.assertRaisesRegex(tool.ReleaseError, "wrong passphrase"):
            tool.sign_folder(self.packages, "1.2.3", self.key, tool.pinned_key(self.root))
        tool.passphrase = lambda key: "right passphrase"
        tool.sign_folder(self.packages, "1.2.3", self.key, tool.pinned_key(self.root))

    def test_keygen_never_replaces_a_key(self):
        tool.keygen(self.key, None, self.root)
        with self.assertRaisesRegex(tool.ReleaseError, "exists"):
            tool.keygen(self.key, None, self.source("other"))
        with self.assertRaisesRegex(tool.ReleaseError, "already carries"):
            tool.keygen(self.base / "second.pem", None, self.root)

    def test_different_keys_in_the_app_and_the_installer_stop_a_release(self):
        tool.keygen(self.key, None, self.root)
        (self.root / "windows/release-public-key.txt").write_text(tool.NOT_SET + "\n")
        with self.assertRaisesRegex(tool.ReleaseError, "different release keys"):
            tool.pinned_key(self.root)

    def test_signs_the_packages_and_notices_a_change(self):
        tool.keygen(self.key, None, self.root)
        key = tool.pinned_key(self.root)
        tool.sign_folder(self.packages, "1.2.3", self.key, key)
        data = (self.packages / tool.MANIFEST).read_bytes()
        signature = (self.packages / tool.SIGNATURE).read_text()
        manifest = json.loads(data)
        self.assertEqual((manifest["product"], manifest["version"]), (tool.PRODUCT, "1.2.3"))
        self.assertEqual({f["name"]: f["sha256"] for f in manifest["files"]}, {n: tool.sha256(self.packages / n) for n in tool.ASSETS})
        self.assertTrue(tool.verify(data, signature, key))
        self.assertFalse(tool.verify(data.replace(b"1.2.3", b"1.2.4"), signature, key))

    def test_another_private_key_cannot_sign_for_the_pinned_one(self):
        tool.keygen(self.key, None, self.root)
        other = self.base / "other.pem"
        tool.keygen(other, None, self.source("other"))
        with self.assertRaisesRegex(tool.ReleaseError, "does not match"):
            tool.sign_folder(self.packages, "1.2.3", other, tool.pinned_key(self.root))
        self.assertFalse((self.packages / tool.SIGNATURE).exists())

    def test_a_missing_package_is_not_signed(self):
        tool.keygen(self.key, None, self.root)
        (self.packages / tool.ASSETS[0]).unlink()
        with self.assertRaisesRegex(tool.ReleaseError, "Missing packages"):
            tool.sign_folder(self.packages, "1.2.3", self.key, tool.pinned_key(self.root))


if __name__ == "__main__":
    unittest.main()
