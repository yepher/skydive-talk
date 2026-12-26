"""Synthetic release tests. No signing, network, actual Git operations or Keychain."""
import base64
import contextlib
import io
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release as r

PUBLIC = base64.b64encode(bytes(range(32))).decode()
SIGNATURE = base64.b64encode(bytes(range(64))).decode()
SHA = "3" * 40
VERSION = ["--version", "0.2.0", "--build", "2"]
SETTINGS = ["--prepare-with-apple", *VERSION, "--commit", SHA,
            "--feed-url", "https://releases.example.org/test/appcast.xml",
            "--public-key", PUBLIC, "--account", "mock", "--notary-profile", "fixture",
            "--developer-id", "Developer ID Application: Fixture (0000000000)"]
DRY = ["--dry-run", *VERSION]


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        sandbox = tempfile.TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        self.root = Path(sandbox.name).resolve()
        self.plist = self.root / "Packaging/Info.plist"
        self.plist.parent.mkdir()
        shutil.copyfile(r.ROOT / "Packaging/Info.plist", self.plist)
        self.sdk = r.ROOT / "Packaging/sparkle.sh"
        self.commands = []
        self.branch, self.head, self.dirty = "main", SHA, ""
        self.key, self.signature, self.status = PUBLIC, SIGNATURE, "Accepted"
        self.failure = self.reject_suffix = None
        mocks = patch.multiple(r, ROOT=self.root, run=self.mock_tool)
        mocks.start()
        self.addCleanup(mocks.stop)

    def mock_tool(self, executable, *args, cwd=None, capture=False):
        tool = Path(executable).name
        self.commands.append((tool, *map(str, args)))
        if (tool, args[0]) == self.failure:
            raise r.Failure("Simulated rejection")
        if tool == "git":
            return {"branch": self.branch, "rev-parse": self.head, "status": self.dirty,
                    "ls-files": "Packaging/Info.plist\0"}[args[0]]
        if tool == "build-app.sh":
            self.assertEqual(args, ("--with-sparkle", "--offline"))
            self.app = cwd / ".build/with-sparkle" / r.APP
            info = plistlib.loads((cwd / "Packaging/Info.plist").read_bytes())
            info.update(SUEnableAutomaticChecks=False, SUAutomaticallyUpdate=False,
                        SUAllowsAutomaticUpdates=False, SUAllowsPackageUpdates=False,
                        SUVerifyUpdateBeforeExtraction=True, SURequireSignedFeed=True,
                        SURequireFeedBundleIdentifier=True, SUSignedFeedFailureExpirationInterval=0)
            (self.app / "Contents").mkdir(parents=True)
            (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        elif tool == "ditto":
            if args[0] == "-x":
                shutil.copytree(self.app, args[-1] / r.APP)
            else:
                args[-1].write_bytes(b"mock-zip")
        elif tool == "generate_keys":
            self.assertEqual(args, ("--account", "mock", "-p"))
            return self.key
        elif tool == "xcrun" and args[0] == "notarytool":
            return '{"status":"' + self.status + '"}'
        elif tool == "sign_update":
            if "--verify" in args and self.reject_suffix and str(args[3]).endswith(self.reject_suffix):
                raise r.Failure("Simulated signature rejection")
            if "-p" in args:
                return self.signature
            if "--verify" not in args:
                with args[-1].open("a") as xml:
                    xml.write("<!--mock signature-->")
        elif tool not in ("codesign", "swift", "spctl", "sparkle.sh", "xcrun", "lipo"):
            self.fail("Unexpected command " + tool)

    def test_offline_preview(self):
        self.branch = "develop"
        before = self.plist.read_bytes()
        output = r.prepare(r.options(DRY))
        self.assertEqual(self.plist.read_bytes(), before)
        self.assertEqual({p.suffix for p in output.iterdir()}, {".zip", ".xml", ""})
        xml = (output / "preview.xml").read_text()
        self.assertIn("updates.example.invalid", xml)
        self.assertNotIn("edSignature", xml)
        for tool, first, *args in self.commands:
            self.assertIn(tool, ("git", "sparkle.sh", "build-app.sh", "codesign", "swift", "lipo", "ditto"))
            if tool == "sparkle.sh":
                self.assertEqual(args, ["--stage-cache"])
            if tool == "codesign":
                self.assertEqual(first, "--verify")
        with self.assertRaises(r.Failure):
            r.prepare(r.options(DRY))  # No accidental replacement of an earlier output.

    def test_cache_absent_or_corrupt_cannot_download(self):
        curl = self.root / "curl"
        curl.write_text("#!/bin/sh\nexit 97\n")
        curl.chmod(0o700)
        cache = self.root / ".build/sparkle-2.11.0/Sparkle.zip"
        cache.parent.mkdir(parents=True)
        for contents in (None, b"wrong digest"):
            if contents:
                cache.write_bytes(contents)
            for flag in ("--stage-cache", "--offline", "--release-tools"):
                result = subprocess.run([self.sdk, self.root / "out", flag], cwd=self.root,
                                        env={"PATH": f"{self.root}:/usr/bin:/bin"}, capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotEqual(result.returncode, 97)
                self.assertNotIn(b"Fetching", result.stdout)
                self.assertFalse((self.root / "out").exists())

    def test_rejects_missing_or_unsafe_options_before_any_tool(self):
        for argv in ([*DRY, "--account", "unused"], ["--prepare-with-apple", *VERSION], SETTINGS,
                     [*DRY, "--build", "0"], [*DRY, "--build", "10000"],
                     [*DRY, "--version", "0.1.0-beta"], [*DRY, "--version", "../release"],
                     [*SETTINGS, "--first-release", "--public-key", "invalid"]):
            with self.assertRaises(r.Failure):
                r.options(argv)
        for url in ("http://example.org/appcast.xml", "https://user@example.org/appcast.xml",
                    "https://example.org/appcast.xml?query", "https://example.org/appcast.xml#test",
                    "https://github.com/a/b/appcast.xml", "https://example.org/../appcast.xml"):
            with self.assertRaises(r.Failure):
                r.options([*SETTINGS, "--first-release", "--feed-url", url])
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            r.options([*DRY, "--prepare-with-apple"])
        self.assertFalse(self.commands)

    def test_main_sha_and_cleanliness_required(self):
        for self.branch, self.head, self.dirty in (("develop", SHA, ""), ("main", "4"*40, ""),
                                                   ("main", SHA, " M tracked")):
            with self.assertRaises(r.Failure):
                r.prepare(r.options([*SETTINGS, "--first-release"]))
        self.assertTrue(all(cmd[0] == "git" for cmd in self.commands))

    def test_mock_distribution_order_and_feed(self):
        out = r.prepare(r.options([*SETTINGS, "--first-release"]))
        signed = [Path(cmd[-1]).name for cmd in self.commands if cmd[:2] == ("codesign", "--force")]
        self.assertEqual(signed, ["Installer.xpc", "Downloader.xpc", "Autoupdate", "Updater.app",
                                  "Sparkle.framework", "skydive", r.APP])
        sign_steps = [cmd for cmd in self.commands if cmd[0] == "sign_update"]
        self.assertEqual(len(sign_steps), 4)
        self.assertEqual([("--verify" in cmd) for cmd in sign_steps], [False, True, False, True])
        self.assertEqual(sign_steps[1][-1], SIGNATURE)
        self.assertTrue(sign_steps[3][-1].endswith("appcast.xml"))
        order = [(cmd[0], cmd[1]) for cmd in self.commands]
        self.assertLess(order.index(("xcrun", "notarytool")), order.index(("xcrun", "stapler")))
        self.assertLess(order.index(("spctl", "--assess")), order.index(("sign_update", "--account")))
        xml = out / "appcast.xml"
        self.assertTrue(xml.read_text().endswith("<!--mock signature-->"))
        channel = ET.parse(xml).find("channel")
        self.assertEqual(channel.findtext(f"{{{r.NS}}}bundleIdentifier"), r.BUNDLE)
        enclosure = channel.find("item/enclosure")
        self.assertEqual(enclosure.get(f"{{{r.NS}}}edSignature"), SIGNATURE)
        self.assertEqual(enclosure.get("length"), "8")
        self.assertEqual(enclosure.get("url"), "https://releases.example.org/test/" + next(out.glob("*.zip")).name)

    def test_verify_history_before_building(self):
        path = self.root / "old.xml"
        args = r.options([*SETTINGS, "--previous-feed", str(path)])
        for app, build, version in (("other", "1", "0.1.0"), (r.BUNDLE, "2", "0.1.0"),
                                     (r.BUNDLE, "1", "0.2.0"), (r.BUNDLE, "3", "0.3.0"),
                                     (r.BUNDLE, "1", "0.1.0")):
            path.write_text(f'<rss xmlns:s="{r.NS}"><channel><s:bundleIdentifier>{app}</s:bundleIdentifier>'
                            f'<item><s:version>{build}</s:version><s:shortVersionString>{version}'
                            '</s:shortVersionString></item></channel></rss>')
            if (app, build, version) == (r.BUNDLE, "1", "0.1.0"):
                r.prepare(args)
            else:
                with self.assertRaises(r.Failure):
                    r.prepare(args)
                self.assertFalse(any(c[0] == "build-app.sh" for c in self.commands))
        self.assertTrue(any("--verify" in cmd and cmd[-1].endswith("previous.xml") for cmd in self.commands))

    def test_failures_leave_no_release(self):
        for self.reject_suffix in (".zip", "appcast.xml"):
            with self.assertRaisesRegex(r.Failure, "signature rejection"):
                r.prepare(r.options([*SETTINGS, "--first-release"]))
        self.reject_suffix = None
        for self.failure in (("codesign", "--force"), ("swift", "test"), ("xcrun", "stapler"),
                             ("spctl", "--assess"), ("sign_update", "--account")):
            with self.assertRaises(r.Failure):
                r.prepare(r.options([*SETTINGS, "--first-release"]))
        self.failure = None
        for self.key, self.status, self.signature in (("mismatch", "Accepted", SIGNATURE),
                                                       (PUBLIC, "Invalid", SIGNATURE),
                                                       (PUBLIC, "Accepted", "bad")):
            with self.assertRaises(r.Failure):
                r.prepare(r.options([*SETTINGS, "--first-release"]))
        self.assertEqual(list((self.root / ".build/releases").iterdir()), [])


if __name__ == "__main__":
    unittest.main()
