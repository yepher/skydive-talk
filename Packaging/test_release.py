"""Synthetic release tests. No signing, network, actual Git operations or Keychain."""
import base64
import contextlib
import copy
import os
import hashlib
import io
import json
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
IDENTITY = "Developer ID Application: Fixture (0000000000)"
APPLE = ["--prepare-submission", *VERSION, "--commit", SHA,
         "--developer-id", IDENTITY]
SETTINGS = [*APPLE, "--feed-url", "https://releases.example.org/test/appcast.xml",
            "--public-key", PUBLIC, "--account", "mock"]
GITHUB = [*APPLE, "--github-only"]
COMBINED = [*APPLE, "--github-releases", "--with-starter", "--account", "skydive-talk", "--public-key", PUBLIC]
FEED = "https://github.com/yepher/skydive-talk/releases/latest/download/appcast.xml"
DRY = ["--dry-run", *VERSION]


class EnvironmentTests(unittest.TestCase):
    def test_build_and_test_home_stays_separate_from_signing(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(r.os.environ, {"HOME": "/fixture/login"}), \
                patch.object(r.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)) as mocked:
            staged = Path(folder)
            for tool in ("Packaging/build-app.sh", "swift"):
                r.run(tool, cwd=staged)
                env = mocked.call_args.kwargs["env"]
                self.assertEqual(env["HOME"], str(staged / ".build/isolated-home"))
                self.assertEqual(env["CFFIXED_USER_HOME"], env["HOME"])
            r.run("codesign", "--verify", "fixture")
            env = mocked.call_args.kwargs["env"]
            self.assertEqual(env["HOME"], "/fixture/login")
            self.assertNotIn("CFFIXED_USER_HOME", env)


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
        self.tracked = ["Packaging/Info.plist"]
        self.branch, self.head, self.dirty = "main", SHA, ""
        self.key, self.signature, self.omit = PUBLIC, SIGNATURE, None
        self.snapshots = {}
        self.linkage = "SkydiveTalk:\n\t/usr/lib/libSystem.B.dylib"
        self.inject_framework = False
        self.signed_plist = None
        self.failure = self.reject_suffix = None
        mocks = patch.multiple(r, ROOT=self.root, run=self.mock_tool,
                               GITHUB_KEY_SHA256=hashlib.sha256(base64.b64decode(PUBLIC)).hexdigest())
        mocks.start()
        self.addCleanup(mocks.stop)

    def mock_tool(self, executable, *args, cwd=None, capture=False, test_starter=None):
        tool = Path(executable).name
        self.commands.append((tool, *map(str, args)))
        if (tool, args[0]) == self.failure:
            raise r.Failure("Simulated rejection")
        if tool == "git":
            return {"branch": self.branch, "rev-parse": self.head, "status": self.dirty,
                    "ls-files": "\0".join(self.tracked) + "\0"}[args[0]]
        if tool == "build-app.sh":
            self.assertIn(args, (("--offline",), ("--offline", "--with-starter"),
                                 ("--with-sparkle", "--offline"), ("--with-sparkle", "--offline", "--with-starter")))
            self.app = cwd / ".build" / r.APP
            info = plistlib.loads((cwd / "Packaging/Info.plist").read_bytes())
            if "--with-sparkle" in args:
                self.app = cwd / ".build/with-sparkle" / r.APP
                info.update(SUEnableAutomaticChecks=False, SUAutomaticallyUpdate=False,
                            SUAllowsAutomaticUpdates=False, SUAllowsPackageUpdates=False,
                            SUVerifyUpdateBeforeExtraction=True, SURequireSignedFeed=True,
                            SURequireFeedBundleIdentifier=True, SUSignedFeedFailureExpirationInterval=0)
            (self.app / "Contents").mkdir(parents=True)
            (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
            if "--with-starter" in args:
                self.add_starter(cwd)
                self.assertFalse((cwd / ".build/KokoroStarter/compiled.tmp").exists())
        elif tool == "swift":
            starter = self.app / "Contents/Resources/KokoroStarter"
            self.assertEqual(test_starter, starter if starter.exists() else None)
            self.assertEqual("-DSKYDIVE_SPARKLE" in args, self.app.parent.name == "with-sparkle")
        elif tool == "codesign" and "--sign" in args and args[-1] == self.app:
            self.signed_plist = plistlib.loads((self.app / "Contents/Info.plist").read_bytes())
        elif tool == "codesign" and args[0] == "--display":
            details = f"Authority={IDENTITY}\nTeamIdentifier=0000000000\nTimestamp=today\nflags=0x10000(runtime)"
            return details.replace(self.omit, "missing") if self.omit else details
        elif tool == "otool":
            self.assertEqual(args[0], "-L")
            return self.linkage
        elif tool == "ditto":
            if args[0] == "-x":
                shutil.copytree(self.snapshots[args[-2].name], args[-1] / r.APP)
                if self.inject_framework:
                    (args[-1] / r.APP / "Contents/Frameworks").mkdir()
            else:
                args[-1].write_bytes(b"mock-zip")
                snap = self.root / "snapshots" / args[-1].name
                if snap.exists():
                    shutil.rmtree(snap)
                self.snapshots[args[-1].name] = shutil.copytree(args[-2], snap)
        elif tool == "generate_keys":
            self.assertIn(args, [("--account", account, "-p") for account in ("mock", "skydive-talk")])
            return self.key
        elif tool == "xcrun":
            self.assertEqual(args[0], "stapler")
        elif tool == "sign_update":
            if "--verify" in args and self.reject_suffix and str(args[3]).endswith(self.reject_suffix):
                raise r.Failure("Simulated signature rejection")
            if "-p" in args:
                return self.signature
            if "--verify" not in args:
                with args[-1].open("a") as xml:
                    xml.write("<!--mock signature-->")
        elif tool not in ("codesign", "spctl", "sparkle.sh", "xcrun", "lipo"):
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
        for argv in ([*DRY, "--account", "unused"], ["--prepare-submission", *VERSION], SETTINGS,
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
            r.options([*DRY, "--prepare-submission"])
        self.assertFalse(self.commands)

    def test_main_sha_and_cleanliness_required(self):
        for self.branch, self.head, self.dirty in (("develop", SHA, ""), ("main", "4"*40, ""),
                                                   ("main", SHA, " M tracked")):
            for settings in (SETTINGS, GITHUB):
                with self.assertRaises(r.Failure):
                    r.prepare(r.options([*settings, "--first-release"]))
        self.assertTrue(all(cmd[0] == "git" for cmd in self.commands))

    def test_github_options_and_history(self):
        previous = ["--previous-version", "0.1.0", "--previous-build", "1"]
        r.options([*GITHUB, *previous])
        for extra in ([], previous[:2], previous[2:], [*previous, "--first-release"],
                      ["--previous-version", "0.2.0", "--previous-build", "1"],
                      ["--previous-version", "0.1.0", "--previous-build", "2"]):
            with self.subTest(extra=extra), self.assertRaises(r.Failure):
                r.options([*GITHUB, *extra])
        for flag, value in (("--feed-url", "https://releases.example.org/test/appcast.xml"),
                            ("--public-key", PUBLIC), ("--account", "mock"), ("--previous-feed", "old.xml"),
                            ("--developer-id", "-"), ("--developer-id", ""), ("--commit", "abc")):
            with self.subTest(flag=flag), self.assertRaises(r.Failure):
                r.options([*GITHUB, *previous, flag, value])
        for argv in ([*SETTINGS, "--first-release", *previous], [*DRY, "--with-starter"],
                     [*DRY, "--github-only", *previous],
                     [*DRY, "--github-only", "--developer-id", IDENTITY]):
            with self.assertRaises(r.Failure):
                r.options(argv)
        self.assertFalse(self.commands)

    def cached_app(self, **changes):
        self.app = self.root / ".build" / r.APP
        info = plistlib.loads(self.plist.read_bytes())
        info.update(CFBundleShortVersionString="0.2.0", CFBundleVersion="2")
        info.update(changes)
        (self.app / "Contents").mkdir(parents=True, exist_ok=True)
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))

    def starter_fixture(self):
        voice = self.root / ".build/KokoroStarter/voices/af_heart.bin"
        voice.parent.mkdir(parents=True)
        voice.write_bytes(b"sample")
        manifest = self.root / "Sources/SkydiveTalk/HostedManifest.json"
        manifest.parent.mkdir(parents=True)
        manifest.write_text(json.dumps({"files": [{"path": "voices/af_heart.bin", "bytes": 6,
                            "sha256": hashlib.sha256(voice.read_bytes()).hexdigest()}]}))
        pin = patch.object(r, "STARTER_SHA", hashlib.sha256(manifest.read_bytes()).hexdigest())
        pin.start()
        self.addCleanup(pin.stop)
        for name in ("Vendor/Kokoro/LICENSE", "Vendor/README.md"):
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            (self.root / name).write_text("mock notice")
        self.tracked.extend(["Sources/SkydiveTalk/HostedManifest.json", "Vendor/Kokoro/LICENSE", "Vendor/README.md"])
        return voice

    def add_starter(self, src):
        resources = self.app / "Contents/Resources"
        shutil.copytree(src / ".build/KokoroStarter", resources / "KokoroStarter")
        dest = resources / "SkydiveTalk_SkydiveTalk.bundle/Contents/Resources"
        dest.mkdir(parents=True)
        shutil.copyfile(src / "Sources/SkydiveTalk/HostedManifest.json", dest / "HostedManifest.json")
        (resources / "Licenses").mkdir()
        shutil.copyfile(src / "Vendor/Kokoro/LICENSE", resources / "Licenses/Kokoro.txt")
        shutil.copyfile(src / "Vendor/README.md", resources / "Licenses/Notices.md")

    def assert_zip_only(self, out, suffix):
        name = "SkydiveTalk-0.2.0-2-arm64-github-only" + suffix
        self.assertEqual({p.name for p in out.iterdir()}, {name, "SHA256SUMS"})
        digest = hashlib.sha256((out / name).read_bytes()).hexdigest()
        self.assertEqual((out / "SHA256SUMS").read_text(), f"{digest}  {name}\n")

    def test_github_preview_never_builds_or_signs(self):
        self.branch = "develop"
        args = r.options([*DRY, "--github-only"])
        with self.assertRaisesRegex(r.Failure, "trusted ordinary"):
            r.prepare(args)
        self.assertFalse(self.commands)
        self.cached_app()
        before = self.plist.read_bytes()
        self.assert_zip_only(r.prepare(args), "-preview.zip")
        self.assertEqual(before, self.plist.read_bytes())
        self.assertEqual([c[0] for c in self.commands],
                         ["lipo", "lipo", "codesign", "otool", "ditto", "ditto", "codesign", "otool"])
        self.assertTrue(all(c[1] == "--verify" for c in self.commands if c[0] == "codesign"))
        with self.assertRaisesRegex(r.Failure, "already exists"):
            r.prepare(args)

    def test_github_rejects_unsafe_or_mismatched_apps(self):
        args = r.options([*DRY, "--github-only"])
        for changes in ({"SUEnableAutomaticChecks": False}, {"SUFeedURL": "unused"},
                        {"CFBundleVersion": "1"}, {"CFBundleIdentifier": "other"}):
            self.cached_app(**changes)
            with self.subTest(changes=changes), self.assertRaises(r.Failure):
                r.prepare(args)
        self.cached_app()
        for name in ("Frameworks", "Resources/KokoroStarter", "PlugIns/Hidden.xpc"):
            nested = self.app / "Contents" / name
            nested.mkdir(parents=True)
            with self.subTest(name=name), self.assertRaises(r.Failure):
                r.prepare(args)
            nested.rmdir()
        self.inject_framework = True
        with self.assertRaisesRegex(r.Failure, "without frameworks"):
            r.prepare(args)
        self.inject_framework = False
        self.linkage += "\n\t@rpath/Sparkle.framework/Versions/B/Sparkle"
        with self.assertRaisesRegex(r.Failure, "dependencies"):
            r.prepare(args)
        self.assertEqual(list((self.root / ".build/releases").iterdir()), [])

    def test_github_distribution_from_fresh_source(self):
        self.cached_app(SUFeedURL="must not use this cached build")
        cached = self.app
        out = self.complete(r.options([*GITHUB, "--first-release"]))
        self.assert_zip_only(out, ".zip")
        self.assertNotEqual(self.app, cached)
        self.assertIn(("build-app.sh", "--offline"), self.commands)
        self.assertIn(("swift", "test", "--disable-automatic-resolution", "--scratch-path",
                       ".build/checks"), self.commands)
        self.assertFalse(any(c[0] in ("sparkle.sh", "generate_keys", "sign_update") for c in self.commands))
        self.assertEqual([c for c in self.commands if "--sign" in c],
                         [("codesign", "--force", "--sign", IDENTITY, "--options", "runtime",
                           "--timestamp", "--preserve-metadata=identifier",
                           str(self.app / "Contents/Helpers/sdtalk")),
                          ("codesign", "--force", "--sign", IDENTITY, "--options", "runtime",
                           "--timestamp", str(self.app))])
        apple = [c for c in self.commands if c[0] in ("xcrun", "spctl")]
        self.assertEqual([c[:3] for c in apple], [
            ("xcrun", "stapler", "staple"), ("xcrun", "stapler", "validate"),
            ("spctl", "--assess", "--type"), ("xcrun", "stapler", "validate"),
            ("spctl", "--assess", "--type")])
        self.assertIn("unpacked", Path(apple[-1][-1]).parts)

    def handoff(self, args):
        folder = r.prepare(args)
        archive = next(folder.glob("*.zip"))
        receipt = self.root / "accepted.json"
        receipt.write_text(json.dumps({"status": "Accepted", "id": "11c59b03-1924-4069-9c05-5429127ead74"}))
        final = copy.copy(args)
        final.prepare_submission = False
        final.finalize = True
        final.notary_result = receipt
        final.accepted_sha256 = r.checksum(archive)
        return folder, archive, final

    def complete(self, args):
        return r.prepare(self.handoff(args)[2])

    def test_explicit_user_only_boundary(self):
        self.starter_fixture()
        args = r.options([*COMBINED, "--first-release"])
        folder, archive, final = self.handoff(args)
        self.assertEqual({p.name for p in folder.iterdir()}, {archive.name, "submission.json", "SHA256SUMS"})
        self.assertEqual((folder / "SHA256SUMS").read_text(), f"{r.checksum(archive)}  {archive.name}\n")
        self.assertEqual(json.loads((folder / "submission.json").read_text())["commit"], SHA)
        self.assertFalse(any(c[0] in ("xcrun", "spctl", "generate_keys", "sign_update") for c in self.commands))
        with self.assertRaisesRegex(r.Failure, "already exists"):
            r.prepare(args)
        self.commands.clear()
        out = r.prepare(final)
        self.assertFalse(any(c[0] in ("swift", "build-app.sh") or "--sign" in c for c in self.commands))
        self.assertTrue((out / "appcast.xml").exists())
        self.assertEqual(r.checksum(archive), final.accepted_sha256)
        with self.assertRaisesRegex(r.Failure, "already exists"):
            r.prepare(final)

    def test_missing_rejected_or_stale_receipt(self):
        args = r.options([*GITHUB, "--first-release"])
        folder, archive, final = self.handoff(args)
        receipt = final.notary_result
        self.commands.clear()
        for value in ("", "Invalid", "In Progress", "Rejected"):
            receipt.write_text(json.dumps({"status": value, "id": "11c59b03-1924-4069-9c05-5429127ead74"}))
            with self.assertRaises(r.Failure):
                r.prepare(final)
        receipt.write_text('{"status":"Accepted","id":"bad"}')
        with self.assertRaises(ValueError):
            r.prepare(final)
        receipt.write_text('{"status":"Accepted","id":"11c59b03-1924-4069-9c05-5429127ead74"}')
        os.utime(receipt, (10, 10))
        with self.assertRaisesRegex(r.Failure, "predates"):
            r.prepare(final)
        receipt.unlink()
        with self.assertRaisesRegex(r.Failure, "local notarization"):
            r.prepare(final)
        self.assertTrue(all(c[0] == "git" for c in self.commands))
        self.assertEqual(list(folder.parent.iterdir()), [folder])

    def test_submission_mismatch_before_stapling(self):
        folder, archive, final = self.handoff(r.options([*GITHUB, "--first-release"]))
        self.commands.clear()
        record = folder / "submission.json"
        content = record.read_text()
        for key, value in (("commit", "4" * 40), ("developer_id", "other"), ("version", "0.5.0"),
                           ("build", "5"), ("starter", "changed"), ("account", "other")):
            record.write_text(json.dumps({**json.loads(content), key: value}))
            with self.subTest(key=key), self.assertRaisesRegex(r.Failure, "different release inputs"):
                r.prepare(final)
        record.write_text(content)
        original = archive.read_bytes()
        archive.write_bytes(b"different ZIP")
        final.notary_result.touch()
        with self.assertRaisesRegex(r.Failure, "digest mismatch"):
            r.prepare(final)
        archive.write_bytes(original)
        final.notary_result.touch()
        (folder / "SHA256SUMS").write_text("bad")
        with self.assertRaisesRegex(r.Failure, "digest mismatch"):
            r.prepare(final)
        archive.symlink_to(archive.rename(self.root / "redirect.zip"))
        with self.assertRaisesRegex(r.Failure, "redirected"):
            r.prepare(final)
        self.assertTrue(all(c[0] == "git" for c in self.commands))

    def test_cli_separation_and_key_pin(self):
        for flags in (["--notary-profile", "fixture"], ["--prepare-with-apple"]):
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                r.options([*COMBINED, "--first-release", *flags])
        for argv in ([*COMBINED, "--first-release", "--account", "other"],
                     [*COMBINED, "--first-release", "--public-key", base64.b64encode(b"x"*32).decode()],
                     [*COMBINED, "--first-release", "--accepted-sha256", "1"*64],
                     ["--finalize", *COMBINED[1:], "--first-release"]):
            with self.assertRaises(r.Failure):
                r.options(argv)
        self.assertTrue(r.options(["--finalize", *COMBINED[1:], "--first-release", "--accepted-sha256",
                                   "1"*64, "--notary-result", "result.json"]).finalize)
        self.assertFalse(self.commands)

    def test_preparation_failure_is_atomic(self):
        args = r.options([*GITHUB, "--first-release"])
        for self.failure in (("swift", "test"), ("codesign", "--force"), ("codesign", "--verify"),
                             ("ditto", "-c"), ("ditto", "-x")):
            with self.subTest(step=self.failure), self.assertRaises(r.Failure):
                r.prepare(args)
        self.failure = None
        for field in ("Timestamp=", "runtime", "Authority=", "TeamIdentifier="):
            self.omit = field
            with self.assertRaisesRegex(r.Failure, "hardened Developer ID"):
                r.prepare(args)
        self.assertEqual(list((self.root / "ReleaseArtifacts").iterdir()), [])

    def test_github_heart_stages_only_verified_files(self):
        voice = self.starter_fixture()
        (voice.parent.parent / "compiled.tmp").write_bytes(b"exclude")
        args = r.options([*GITHUB, "--with-starter", "--first-release"])
        voice.write_bytes(b"broken")
        with self.assertRaisesRegex(r.Failure, "checksum mismatch"):
            r.prepare(args)
        self.assertFalse(any(c[0] == "build-app.sh" for c in self.commands))
        voice.write_bytes(b"sample")
        self.assert_zip_only(self.complete(args), "-heart.zip")
        self.assertIn(("build-app.sh", "--offline", "--with-starter"), self.commands)
        self.assertFalse(any(c[0] in ("sparkle.sh", "generate_keys", "sign_update") for c in self.commands))

    def test_github_heart_rejects_missing_and_redirected_input(self):
        voice = self.starter_fixture()
        args = r.options([*GITHUB, "--with-starter", "--first-release"])
        other = voice.rename(self.root / "same-content.bin")
        with self.assertRaisesRegex(r.Failure, "Missing or invalid starter"):
            r.prepare(args)
        voice.symlink_to(other)
        with self.assertRaisesRegex(r.Failure, "Missing or invalid starter"):
            r.prepare(args)
        self.assertTrue(all(c[0] == "git" for c in self.commands))
        self.assertEqual(list((self.root / "ReleaseArtifacts").iterdir()), [])

    def test_github_heart_preview_checks_payload_and_notices(self):
        self.starter_fixture()
        self.cached_app()
        args = r.options([*DRY, "--github-only", "--with-starter"])
        self.add_starter(self.root)
        resources = self.app / "Contents/Resources"
        extra = resources / "KokoroStarter/compiled.tmp"
        extra.write_bytes(b"exclude")
        with self.assertRaisesRegex(r.Failure, "Unexpected file"):
            r.prepare(args)
        extra.unlink()
        for relative, reason in (("Licenses/Kokoro.txt", "license"),
                                 ("Licenses/Notices.md", "notices"),
                                 ("SkydiveTalk_SkydiveTalk.bundle/Contents/Resources/HostedManifest.json", "manifest"),
                                 ("KokoroStarter/voices/af_heart.bin", "checksum")):
            path = resources / relative
            data = path.read_bytes()
            path.write_bytes(b"x" * len(data))
            with self.subTest(path=relative), self.assertRaisesRegex(r.Failure, reason):
                r.prepare(args)
            path.write_bytes(data)
        self.assert_zip_only(r.prepare(args), "-heart-preview.zip")
        self.assertFalse(any("--sign" in c or c[0] == "build-app.sh" for c in self.commands))

    def test_combined_channel_rejects_overrides_and_missing_settings(self):
        for args in ([*DRY, "--github-releases"], [*COMBINED, "--first-release", "--feed-url", FEED],
                     [*COMBINED, "--first-release", "--feed-url", FEED + "?query"],
                     [*COMBINED, "--first-release", "--previous-version", "0.1.0"],
                     [*APPLE, "--github-releases", "--with-starter", "--first-release"], COMBINED):
            with self.assertRaises(r.Failure):
                r.options(args)
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            r.options([*GITHUB, "--github-releases", "--with-starter"])
        self.assertFalse(self.commands)

    def test_combined_preview_keeps_updater_inert(self):
        self.starter_fixture()
        out = r.prepare(r.options([*DRY, "--github-releases", "--with-starter"]))
        self.assertIn(("build-app.sh", "--with-sparkle", "--offline", "--with-starter"), self.commands)
        xml = (out / "preview.xml").read_text()
        self.assertIn("updates.example.invalid/yepher/skydive-talk/releases/download/v0.2.0/", xml)
        self.assertNotIn("github.com", xml)
        self.assertNotIn("edSignature", xml)
        self.assertFalse(any(c[0] in ("generate_keys", "sign_update", "xcrun", "spctl") or
                             "--sign" in c for c in self.commands))

    def test_notes_are_embedded_only_in_feeds(self):
        self.starter_fixture()
        notes = self.root / "notes.md"
        notes.write_text("- Speak & <listen>\n")
        args = r.options([*COMBINED, "--first-release"])
        final = self.handoff(args)[2]
        final.notes = notes
        description = ET.parse(r.prepare(final) / "appcast.xml").find("channel/item/description")
        self.assertEqual(description.text, "- Speak & <listen>\n")
        self.assertEqual(description.get(f"{{{r.NS}}}format"), "markdown")
        with self.assertRaisesRegex(r.Failure, "preview or final"):
            r.options([*COMBINED, "--first-release", "--notes", str(notes)])
        notes.write_text(" \n")
        with self.assertRaisesRegex(r.Failure, "nonempty"):
            r.options([*DRY, "--notes", str(notes)])

    def test_combined_release_and_versioned_links(self):
        self.starter_fixture()
        out = self.complete(r.options([*COMBINED, "--first-release"]))
        self.assertEqual(self.signed_plist["SUFeedURL"], FEED)
        self.assertEqual(self.signed_plist["SUPublicEDKey"], PUBLIC)
        self.assertFalse(self.signed_plist["SUEnableAutomaticChecks"])
        self.assertFalse(self.signed_plist["SUAllowsAutomaticUpdates"])
        self.assertTrue(self.signed_plist["SURequireSignedFeed"])
        self.assertEqual([Path(c[-1]).name for c in self.commands if "--sign" in c],
                         ["Installer.xpc", "Downloader.xpc", "Autoupdate", "Updater.app",
                          "Sparkle.framework", "sdtalk", r.APP])
        archive = "SkydiveTalk-0.2.0-2-arm64-heart.zip"
        self.assertEqual({p.name for p in out.iterdir()}, {"appcast.xml", archive, "SHA256SUMS"})
        xml = out / "appcast.xml"
        self.assertTrue(xml.read_text().endswith("<!--mock signature-->"))
        channel = ET.parse(xml).find("channel")
        self.assertEqual(channel.findtext(f"{{{r.NS}}}bundleIdentifier"), r.BUNDLE)
        enclosure = channel.find("item/enclosure")
        self.assertEqual(enclosure.get(f"{{{r.NS}}}edSignature"), SIGNATURE)
        self.assertEqual(enclosure.get("length"), str((out / archive).stat().st_size))
        base = "https://github.com/yepher/skydive-talk/releases/download/v0.2.0/"
        self.assertEqual(enclosure.get("url"), base + archive)
        self.assertNotIn("latest", enclosure.get("url"))
        # Simulate an advance of GitHub's latest alias. An older signed feed
        # must still name its own archive. No HTTP client or real redirects.
        new = r.options([*COMBINED, "--version", "0.3.0", "--build", "3", "--previous-feed", str(xml)])
        new_out = self.complete(new)
        self.assertEqual(self.signed_plist["SUFeedURL"], FEED)
        next_zip = ET.parse(new_out / "appcast.xml").find("channel/item/enclosure").get("url")
        self.assertEqual(next_zip, "https://github.com/yepher/skydive-talk/releases/download/"
                         "v0.3.0/SkydiveTalk-0.3.0-3-arm64-heart.zip")
        self.assertEqual(ET.parse(xml).find("channel/item/enclosure").get("url"), base + archive)

    def test_combined_signature_rejection_leaves_no_output(self):
        self.starter_fixture()
        folder, archive, final = self.handoff(r.options([*COMBINED, "--first-release"]))
        for self.reject_suffix in (".zip", "appcast.xml"):
            with self.assertRaisesRegex(r.Failure, "signature rejection"):
                r.prepare(final)
        self.assertEqual(list(folder.parent.iterdir()), [folder])

    def test_mock_distribution_order_and_feed(self):
        out = self.complete(r.options([*SETTINGS, "--first-release"]))
        signed = [Path(cmd[-1]).name for cmd in self.commands if cmd[:2] == ("codesign", "--force")]
        self.assertEqual(signed, ["Installer.xpc", "Downloader.xpc", "Autoupdate", "Updater.app",
                                  "Sparkle.framework", "sdtalk", r.APP])
        sign_steps = [cmd for cmd in self.commands if cmd[0] == "sign_update"]
        self.assertEqual(len(sign_steps), 4)
        self.assertEqual([("--verify" in cmd) for cmd in sign_steps], [False, True, False, True])
        self.assertEqual(sign_steps[1][-1], SIGNATURE)
        self.assertTrue(sign_steps[3][-1].endswith("appcast.xml"))
        order = [(cmd[0], cmd[1]) for cmd in self.commands]
        self.assertLess(order.index(("codesign", "--force")), order.index(("xcrun", "stapler")))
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

    def test_failed_finalization_cannot_damage_handoff(self):
        folder, archive, final = self.handoff(r.options([*SETTINGS, "--first-release"]))
        for self.failure in (("xcrun", "stapler"), ("spctl", "--assess"), ("sign_update", "--account")):
            with self.assertRaises(r.Failure):
                r.prepare(final)
        self.failure = None
        for self.key, self.signature in (("mismatch", SIGNATURE), (PUBLIC, "bad")):
            with self.assertRaises(r.Failure):
                r.prepare(final)
        self.assertEqual(list(folder.parent.iterdir()), [folder])
        self.assertEqual(r.checksum(archive), final.accepted_sha256)


if __name__ == "__main__":
    unittest.main()
