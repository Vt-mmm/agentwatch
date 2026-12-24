"""The feed is signed with Sparkle's own tool and a throwaway key (macOS, after one build)."""
import base64
import importlib.util
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
SIGNER = Path(os.environ.get("SPARKLE_SIGN_UPDATE", ROOT / ".build/upstream-release/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"))
spec = importlib.util.spec_from_file_location("release", ROOT / "scripts/release.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)

PUBLIC_KEY = """import CryptoKit; import Foundation
let seed = Data(base64Encoded: CommandLine.arguments[1])!
print(try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation.base64EncodedString())
"""


@unittest.skipUnless(SIGNER.is_file(), "Sparkle's sign_update is not built")
class SignedAppcast(unittest.TestCase):
    def setUp(self):
        self.folder = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.folder)
        self.feed = self.folder / "appcast.xml"
        shutil.copy(ROOT / "appcast.xml", self.feed)
        self.versions = self.read()
        self.public, self.options = self.key("release")

    def key(self, name):
        seed = base64.b64encode(os.urandom(32)).decode()
        (self.folder / f"{name}.key").write_text(seed)
        (self.folder / "public.swift").write_text(PUBLIC_KEY)
        public = subprocess.check_output(["swift", str(self.folder / "public.swift"), seed], text=True).strip()
        return public, ("--ed-key-file", str(self.folder / f"{name}.key"))

    def read(self):
        return [e.text for e in ET.parse(self.feed).iter(f"{{{release.NS}}}version")]

    def refused(self, public=None):
        return subprocess.run(["swift", str(ROOT / "scripts/verify-update.swift"), public or self.public, str(self.feed)], capture_output=True).returncode != 0

    def test_a_signed_feed_keeps_every_version_and_can_be_signed_again(self):
        release.sign_feed(self.feed, SIGNER, self.public, *self.options)
        self.assertEqual(self.read(), self.versions)
        # The next release inserts its entry above and signs the whole feed again.
        text = self.feed.read_text()
        self.assertEqual(text.count("<language>en</language>\n"), 1)
        self.feed.write_text(text.replace("<language>en</language>\n", "<language>en</language>\n        <item><title>Next</title></item>\n"))
        self.assertTrue(self.refused())
        release.sign_feed(self.feed, SIGNER, self.public, *self.options)
        self.assertEqual(self.feed.read_text().count("sparkle-signatures"), 1)

    def test_an_unsigned_changed_or_foreign_feed_is_refused(self):
        unsigned = self.feed.read_text().split("<!-- sparkle-signatures:")[0]
        self.feed.write_text(unsigned)
        self.assertTrue(self.refused())
        release.sign_feed(self.feed, SIGNER, self.public, *self.options)
        self.assertFalse(self.refused())
        self.assertTrue(self.refused(self.key("other")[0]))
        self.feed.write_text(self.feed.read_text().replace(self.versions[0], "00001", 1))
        self.assertTrue(self.refused())

    def test_a_feed_signed_with_another_key_stops_the_release(self):
        with self.assertRaises(subprocess.CalledProcessError):
            release.sign_feed(self.feed, SIGNER, self.key("other")[0], *self.options)


if __name__ == "__main__":
    unittest.main()
