#!/usr/bin/python3 -I
"""Prepare local Skydive Talk archives. No remote Git operations or publication."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
APP = "Skydive Talk.app"
BUNDLE = "com.yepher.SkydiveTalk"
# Same immutable input as Packaging/BundleStarter.swift and the runtime SDK.
STARTER_SHA = "f3abd5811585b8c89f1c15e647409311731b4262da4315242c69f88675bced9d"
NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", NS)
PREVIEW = "https://updates.example.invalid/skydive/appcast.xml"
GITHUB_RELEASES = "https://github.com/yepher/skydive-talk/releases"
GITHUB_FEED = GITHUB_RELEASES + "/latest/download/appcast.xml"
# Pin the dedicated public key for this release channel. Preparation never
# needs the Sparkle private key to embed the approved public bytes.
GITHUB_KEY_SHA256 = "171569f407162f8153c24ac87b741cd9491929f6331764a941d7ac8ef70440f4"


class Failure(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Failure(reason)


def run(*args, cwd=ROOT, capture=False, test_starter=None):
    # No inherited SDK overrides, model paths, shell startup hooks or service tokens.
    env = {k: os.environ[k] for k in ("HOME", "TMPDIR", "USER", "LOGNAME") if k in os.environ}
    env.update(PATH="/usr/bin:/bin:/usr/sbin:/sbin", LC_ALL="en_US.UTF-8",
               GIT_NO_LAZY_FETCH="1", GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0")
    # SwiftPM and Foundation get a disposable home in the staged sources.
    # The separate signing command needs the login home to find Developer ID.
    if args[0] in ("Packaging/build-app.sh", "swift"):
        require(cwd != ROOT, "Build and test commands require a staging directory")
        home = cwd / ".build/isolated-home"
        home.mkdir(mode=0o700, parents=True, exist_ok=True)
        env.update(HOME=str(home), CFFIXED_USER_HOME=str(home))
    if test_starter is not None:
        env["SKYDIVE_TEST_STARTER"] = str(test_starter)
    result = subprocess.run(args, cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE if capture else None,
                            stderr=subprocess.STDOUT if args[:2] == ("codesign", "--display") else None)
    require(result.returncode == 0, f"{Path(args[0]).name} failed ({result.returncode})")
    if capture:
        return result.stdout.decode().strip()


def version(value):
    require(re.fullmatch(r"(?:0|[1-9][0-9]{0,3})(?:\.(?:0|[1-9][0-9]{0,3})){2}", value),
            "Expected a numeric major.minor.patch version")
    return tuple(map(int, value.split(".")))


def build_number(value):
    require(re.fullmatch(r"[1-9][0-9]{0,3}", value), "Expected an integer build from 1 to 9999")
    return int(value)


def check_base64(value, size):
    try:
        data = base64.b64decode(value, validate=True)
    except ValueError:
        raise Failure("Invalid base64 signing data") from None
    require(len(data) == size and any(data) and base64.b64encode(data).decode() == value,
            "Invalid key or signature encoding")


def options(argv):
    p = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument("--dry-run", action="store_true",
                      help="Offline preview. GitHub-only checks an existing ordinary app without signing")
    mode.add_argument("--prepare-submission", action="store_true",
                      help="Build, timestamp and sign a stable ZIP for the user to submit")
    mode.add_argument("--finalize", action="store_true",
                      help="After user submission and acceptance, staple a copy and package the release")
    channel = p.add_mutually_exclusive_group()
    channel.add_argument("--github-only", action="store_true",
                         help="Prepare a standalone ZIP and checksum with no Sparkle or appcast")
    channel.add_argument("--github-releases", action="store_true",
                         help="Use Sparkle with the fixed yepher/skydive-talk GitHub Releases feed")
    p.add_argument("--with-starter", action="store_true",
                   help="Bundle the pinned offline Kokoro Heart starter")
    p.add_argument("--version", required=True)
    p.add_argument("--build", required=True)
    p.add_argument("--commit", help="Exact reviewed main SHA")
    p.add_argument("--feed-url")
    p.add_argument("--public-key", help="Expected public Sparkle key (base64)")
    p.add_argument("--account", help="Existing Sparkle Keychain account name")
    p.add_argument("--developer-id", help="Exact Developer ID Application identity including team ID")
    p.add_argument("--notary-result", type=Path, help="User-saved JSON response with Accepted status")
    p.add_argument("--notes", type=Path, help="Markdown release notes embedded in the signed feed")
    p.add_argument("--accepted-sha256", help="Independently recorded hash of the submitted ZIP")
    history = p.add_mutually_exclusive_group()
    history.add_argument("--first-release", action="store_true")
    history.add_argument("--previous-feed", type=Path, help="Local copy of the last signed appcast")
    p.add_argument("--previous-version", help="Last published version (GitHub-only mode)")
    p.add_argument("--previous-build", help="Last published build number (GitHub-only mode)")
    args = p.parse_args(argv)
    if args.finalize:
        require(args.notary_result and re.fullmatch(r"[a-f0-9]{64}", args.accepted_sha256 or ""),
                "Finalization requires --notary-result and --accepted-sha256")
    else:
        require(args.notary_result is None and args.accepted_sha256 is None,
                "Acceptance evidence is only used with --finalize")
    if args.notes:
        require(not args.github_only and not args.prepare_submission, "Notes belong to a preview or final feed")
        require(args.notes.is_file() and args.notes.stat().st_size <= 65536 and args.notes.read_text("utf-8").strip(),
                "Expected a short, nonempty UTF-8 notes file")
    require(not args.with_starter or args.github_only or args.github_releases,
            "Choose --github-only or --github-releases for the bundled starter")
    if args.github_releases:
        require(args.with_starter, "GitHub Releases updates must retain the Heart starter")
        require(args.feed_url is None, "GitHub Releases uses a fixed feed and cannot accept overrides")
    base = plistlib.loads((ROOT / "Packaging/Info.plist").read_bytes())
    require(version(args.version) >= version(base["CFBundleShortVersionString"]) and
            build_number(args.build) >= build_number(base["CFBundleVersion"]),
            "Version or build is below the checked-in minimum")
    apple = (args.commit, args.developer_id)
    sparkle = (args.feed_url, args.public_key, args.account, args.previous_feed)
    previous = (args.previous_version, args.previous_build)
    if args.dry_run:
        require(all(v is None for v in apple + sparkle + previous) and not args.first_release,
                "Dry run cannot take signing, feed or release history settings")
        return args
    require(all(apple), "Missing commit or Developer ID")
    require(re.fullmatch(r"[0-9a-f]{40}", args.commit), "Full reviewed commit required")
    require(re.fullmatch(r"Developer ID Application: [^\r\n]+ \([A-Z0-9]{10}\)", args.developer_id),
            "Full Developer ID Application identity required")
    valid_name = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}")
    if args.github_only:
        require(all(v is None for v in sparkle), "GitHub-only releases cannot take Sparkle settings")
        if args.first_release:
            require(previous == (None, None), "First release cannot specify previous versions")
        else:
            require(all(previous), "Provide --first-release or both previous version and build")
            require(version(args.version) > version(args.previous_version) and
                    build_number(args.build) > build_number(args.previous_build),
                    "Both build and display version must increase")
        return args
    require(previous == (None, None), "Sparkle history requires a signed feed")
    if args.github_releases:
        args.feed_url = GITHUB_FEED
    require(args.feed_url and args.public_key and args.account and
            (args.first_release or args.previous_feed), "Missing Sparkle settings or history")
    require(valid_name.fullmatch(args.account), "Invalid Sparkle account name")
    check_base64(args.public_key, 32)
    if args.github_releases:
        require(args.account == "skydive-talk" and
                hashlib.sha256(base64.b64decode(args.public_key)).hexdigest() == GITHUB_KEY_SHA256,
                "Expected the dedicated skydive-talk account and pinned public key")
        return args
    # Use a dedicated static HTTPS directory. Path names are public metadata.
    host = re.fullmatch(r"https://((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63})"
                        r"(?:/[a-zA-Z0-9_-]+)*/appcast\.xml", args.feed_url)
    require(host and not host[1].endswith((".invalid", ".example", ".test", ".localhost"))
            and host[1] != "github.com" and not host[1].endswith(".github.com"),
            "Use a dedicated, credential-free HTTPS appcast directory")
    return args


def check_main(args):
    def git(*words):
        return run("git", *words, capture=True)
    require(git("branch", "--show-current") == "main", "Distribution requires local main")
    require(git("rev-parse", "HEAD") == args.commit, "HEAD differs from the reviewed commit")
    require(not git("status", "--porcelain", "--untracked-files=all"), "Clean checkout required")


def verify_starter(root, manifest, destination=None):
    # Only stage manifest entries. A working model cache can also contain compiled files.
    data = manifest.read_bytes()
    require(hashlib.sha256(data).hexdigest() == STARTER_SHA, "Unexpected Kokoro manifest")
    require(root.is_dir() and root.resolve() == root, "Expected a local KokoroStarter directory")
    entries = json.loads(data)["files"]
    for entry in entries:
        source = root / entry["path"]
        require(source.resolve() == source and source.is_file() and
                source.stat().st_size == entry["bytes"], "Missing or invalid starter file")
        payload = source.read_bytes()
        require(hashlib.sha256(payload).hexdigest() == entry["sha256"], "Starter checksum mismatch")
        if destination is not None:
            target = destination / entry["path"]
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(payload)
    if destination is None:
        require({p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file()} ==
                {e["path"] for e in entries}, "Unexpected file in packaged starter")


def stage_source(work, args):
    # Copy only tracked build inputs, including local edits during development.
    src = work / "source"
    src.mkdir()
    inputs = ["Package.swift", "Sources", "Vendor", "Tests", "Packaging/Info.plist",
              "Packaging/Icon.swift", "Packaging/build-app.sh"]
    if args.with_starter:
        inputs.append("Packaging/BundleStarter.swift")
    if not args.github_only:
        run("Packaging/sparkle.sh", src, "--stage-cache")
        inputs.append("Packaging/sparkle.sh")
    paths = run("git", "ls-files", "-z", "--", *inputs, capture=True)
    for name in paths.split("\0"):
        if not name:
            continue
        source = ROOT / name
        require(source.resolve() == source and source.is_file(), "Unexpected build input")
        (src / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, src / name)
    if args.with_starter:
        verify_starter(ROOT / ".build/KokoroStarter", src / "Sources/SkydiveTalk/HostedManifest.json",
                       src / ".build/KokoroStarter")
    return src


def check_standalone(app, meta):
    require(not any(k.startswith("SU") for k in meta), "Unexpected updater metadata")
    contents = app / "Contents"
    require(not (contents / "Frameworks").exists(), "Expected a standalone app without frameworks")
    require(not any(p.is_symlink() or p.suffix.lower() in (".app", ".xpc", ".framework", ".dylib")
                    for p in contents.rglob("*")), "Unexpected nested code or symlink")
    linked = run("otool", "-L", contents / "MacOS/SkydiveTalk", capture=True).splitlines()[1:]
    require(linked and not any("sparkle" in line.lower() for line in linked),
            "Expected standalone executable dependencies without Sparkle")


def check_payload(app, with_starter):
    resources = app / "Contents/Resources"
    starter = resources / "KokoroStarter"
    if with_starter:
        require(not any(p.is_symlink() for p in starter.rglob("*")), "Symlink in packaged starter")
        manifest = resources / "SkydiveTalk_SkydiveTalk.bundle/Contents/Resources/HostedManifest.json"
        verify_starter(starter, manifest)
        for notice, source in (("Kokoro.txt", "Vendor/Kokoro/LICENSE"), ("Notices.md", "Vendor/README.md")):
            require((resources / "Licenses" / notice).read_bytes() == (ROOT / source).read_bytes(),
                    "Kokoro license or notices changed")
    else:
        require(not starter.exists(), "Unexpected starter. Use --with-starter to include it")


def build_app(src, info, args):
    require(src != ROOT, "Build requires staged sources")
    (src / "Packaging/Info.plist").write_bytes(plistlib.dumps(info))
    test = ("swift", "test", "--disable-automatic-resolution", "--scratch-path", ".build/checks")
    output = src / ".build"
    flags = ["--offline"]
    if not args.github_only:
        output /= "with-sparkle"
        flags.insert(0, "--with-sparkle")
        frameworks = output / APP / "Contents/Frameworks"
        test += ("-Xswiftc", "-DSKYDIVE_SPARKLE", "-Xswiftc", f"-F{frameworks}",
                 "-Xlinker", f"-F{frameworks}", "-Xlinker", "-rpath", "-Xlinker", frameworks)
    if args.with_starter:
        flags.append("--with-starter")
    run("Packaging/build-app.sh", *flags, cwd=src)
    app = output / APP
    check_payload(app, args.with_starter)
    starter = app / "Contents/Resources/KokoroStarter" if args.with_starter else None
    run(*test, cwd=src, test_starter=starter)
    return app


def package(src, args):
    plist = src / "Packaging/Info.plist"
    info = plistlib.loads(plist.read_bytes())
    info.update(CFBundleShortVersionString=args.version, CFBundleVersion=args.build)
    require(info["CFBundleIdentifier"] == BUNDLE and not any(k.startswith("SU") for k in info),
            "Unexpected bundle identifier or preconfigured update metadata")
    if args.github_only and args.dry_run:
        # The ordinary builder signs ad hoc. A packaging preview must never invoke it.
        app = ROOT / ".build" / APP
        require(app.is_dir() and app.resolve() == app, "Need a trusted ordinary .build/Skydive Talk.app")
        check_payload(app, args.with_starter)
    else:
        app = build_app(src, info, args)
    for binary in ("MacOS/SkydiveTalk", "Helpers/sdtalk"):
        run("lipo", app / "Contents" / binary, "-verify_arch", "arm64")
    run("codesign", "--verify", "--deep", "--strict", app)
    meta = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    for key in ("CFBundleIdentifier", "CFBundleExecutable", "CFBundleVersion", "CFBundleShortVersionString",
                "LSMinimumSystemVersion"):
        require(meta[key] == info[key], "Packaged metadata differs from release input")
    if args.github_only:
        check_standalone(app, meta)
        return app, meta
    for key in ("SUEnableAutomaticChecks", "SUAutomaticallyUpdate", "SUAllowsAutomaticUpdates",
                "SUAllowsPackageUpdates"):
        require(meta.get(key) is False, f"Unsafe or missing {key}")
    for key in ("SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed", "SURequireFeedBundleIdentifier"):
        require(meta.get(key) is True, f"Missing {key}")
    require(type(meta.get("SUSignedFeedFailureExpirationInterval")) is int and
            meta["SUSignedFeedFailureExpirationInterval"] == 0 and
            "SUFeedURL" not in meta and "SUPublicEDKey" not in meta,
            "Unsafe updater defaults")
    return app, meta


def check_history(args, signer, work):
    if args.first_release:
        return
    old = work / "previous.xml"
    require(args.previous_feed.is_file() and args.previous_feed.stat().st_size <= 2_000_000,
            "Expected a local signed appcast")
    shutil.copyfile(args.previous_feed, old)
    run(signer, "--account", args.account, "--verify", old)
    channel = ET.parse(old).find("channel")
    require(channel is not None and channel.findtext(f"{{{NS}}}bundleIdentifier") == BUNDLE,
            "Previous feed belongs to another app")
    items = channel.findall("item")
    require(items, "Previous feed is empty")
    for item in items:
        require(build_number(args.build) > build_number(item.findtext(f"{{{NS}}}version", "")) and
                version(args.version) > version(item.findtext(f"{{{NS}}}shortVersionString", "")),
                "Both build and display version must increase")


def signing_targets(app, args):
    if not args.github_only:
        framework = app / "Contents/Frameworks/Sparkle.framework"
        code = framework / "Versions/B"
        yield from (code / "XPCServices/Installer.xpc", code / "XPCServices/Downloader.xpc",
                    code / "Autoupdate", code / "Updater.app", framework)
    yield app / "Contents/Helpers/sdtalk"
    yield app


def sign_app(app, meta, args):
    if not args.github_only:
        meta.update(SUFeedURL=args.feed_url, SUPublicEDKey=args.public_key)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(meta))
    for target in signing_targets(app, args):
        keep = {"Downloader.xpc": "entitlements", "sdtalk": "identifier"}.get(target.name)
        preserve = [f"--preserve-metadata={keep}"] if keep else []
        run("codesign", "--force", "--sign", args.developer_id, "--options", "runtime",
            "--timestamp", *preserve, target)
    verify_signatures(app, args)


def verify_signatures(app, args):
    run("codesign", "--verify", "--deep", "--strict", app)
    if args.dry_run:
        return
    team = args.developer_id[-11:-1]
    for target in signing_targets(app, args):
        details = run("codesign", "--display", "--verbose=4", target, capture=True)
        lines = details.splitlines()
        require("Authority=" + args.developer_id in lines and "TeamIdentifier=" + team in lines and
                re.search(r"(?m)^Timestamp=.+$", details) and re.search(r"flags=0x[0-9a-f]+\([^)]*runtime", details),
                f"Expected timestamped hardened Developer ID signature on {target.name}")


def staple(app):
    run("xcrun", "stapler", "staple", app)
    run("xcrun", "stapler", "validate", app)
    run("spctl", "--assess", "--type", "execute", app)


def archive(app, path):
    run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, path)


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        while chunk := stream.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def asset_url(args, filename):
    if args.github_releases:
        # Only the appcast follows "latest". Keep every signed enclosure pinned
        # to its own release, even after a newer release becomes latest.
        base = "https://updates.example.invalid/yepher/skydive-talk/releases" if args.dry_run else GITHUB_RELEASES
        return f"{base}/download/v{args.version}/{filename}"
    url = PREVIEW if args.dry_run else args.feed_url
    return url.rsplit("/", 1)[0] + "/" + filename


def write_feed(output, package_file, meta, args, signer):
    feed = output / ("preview.xml" if args.dry_run else "appcast.xml")
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Skydive Talk"
    ET.SubElement(channel, f"{{{NS}}}bundleIdentifier").text = BUNDLE
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"Skydive Talk {args.version}"
    for key, value in (("version", args.build), ("shortVersionString", args.version),
                       ("minimumSystemVersion", meta["LSMinimumSystemVersion"]),
                       ("hardwareRequirements", "arm64")):
        ET.SubElement(item, f"{{{NS}}}{key}").text = value
    if args.notes:
        # Embedded notes are covered by the feed signature.
        ET.SubElement(item, "description", {f"{{{NS}}}format": "markdown"}).text = args.notes.read_text("utf-8")
    enclosure = ET.SubElement(item, "enclosure", url=asset_url(args, package_file.name),
                              type="application/octet-stream", length=str(package_file.stat().st_size))
    if not args.dry_run:
        sig = run(signer, "--account", args.account, "-p", package_file, capture=True)
        check_base64(sig, 64)
        run(signer, "--account", args.account, "--verify", package_file, sig)
        enclosure.set(f"{{{NS}}}edSignature", sig)
    ET.indent(rss)
    ET.ElementTree(rss).write(feed, encoding="utf-8", xml_declaration=True)
    if not args.dry_run:
        unsigned = feed.read_bytes()
        run(signer, "--account", args.account, feed)
        require(feed.read_bytes() != unsigned, "Sparkle did not sign the appcast")
        run(signer, "--account", args.account, "--verify", feed)
    ET.parse(feed)  # Never reserialize a signed appcast.
    return feed


def unpack_checked(path, unpack, meta, args):
    run("ditto", "-x", "-k", path, unpack)
    app = unpack / APP
    require(list(unpack.iterdir()) == [app] and not app.is_symlink(), "Unexpected archive contents")
    verify_signatures(app, args)
    require(plistlib.loads((app / "Contents/Info.plist").read_bytes()) == meta, "Archive metadata changed")
    check_payload(app, args.with_starter)
    if args.github_only:
        check_standalone(app, meta)
    return app


def release_name(args):
    name = f"SkydiveTalk-{args.version}-{args.build}-arm64"
    if args.github_only:
        name += "-github-only"
    if args.with_starter:
        name += "-heart"
    return name


def manifest(args, path, digest, meta):
    return dict(schema=1, commit=args.commit, version=args.version, build=args.build,
                developer_id=args.developer_id, feed=args.feed_url, account=args.account,
                public_key=args.public_key, starter=STARTER_SHA if args.with_starter else None,
                first=args.first_release, previous_feed=checksum(args.previous_feed) if args.previous_feed else None,
                previous_version=args.previous_version, previous_build=args.previous_build,
                archive=path.name, sha256=digest, info=meta)


def restore_submission(folder, filename, args, work):
    # The local receipt is an operator handoff, not proof. Apple must provide
    # a valid staple for the actual code below before any final ZIP is emitted.
    receipt = args.notary_result
    require(receipt.is_file() and not receipt.is_symlink() and receipt.stat().st_size <= 65536,
            "Expected a local notarization response")
    result = json.loads(receipt.read_bytes())
    require(isinstance(result, dict) and result.get("status") == "Accepted" and
            isinstance(result.get("id"), str) and str(uuid.UUID(result["id"])) == result["id"].lower(),
            "Expected an Accepted result with a submission UUID")
    path = folder / filename
    record = folder / "submission.json"
    for item in (path, record, folder / "SHA256SUMS"):
        require(item.resolve() == item and item.is_file(), "Missing or redirected submission artifact")
    require(receipt.stat().st_mtime_ns >= path.stat().st_mtime_ns, "Notarization result predates submission ZIP")
    # Always work on a new copy. Neither the submitted ZIP nor its record is rewritten.
    copy = work / filename
    shutil.copyfile(path, copy)
    digest = checksum(copy)
    require(digest == args.accepted_sha256 and
            (folder / "SHA256SUMS").read_text() == f"{digest}  {filename}\n", "Submission digest mismatch")
    data = json.loads(record.read_bytes())
    require(isinstance(data, dict) and isinstance(data.get("info"), dict), "Invalid submission record")
    meta = data["info"]
    require(data == manifest(args, path, digest, meta) and meta.get("CFBundleIdentifier") == BUNDLE and
            meta.get("CFBundleVersion") == args.build and meta.get("CFBundleShortVersionString") == args.version and
            meta.get("SUFeedURL") == args.feed_url and meta.get("SUPublicEDKey") == args.public_key,
            "Submission belongs to different release inputs")
    return unpack_checked(copy, work / "submitted", meta, args), meta


def prepare(args):
    name = release_name(args)
    if not args.dry_run:
        check_main(args)
    parent = ROOT / (".build/releases" if args.dry_run else "ReleaseArtifacts")
    require(parent.resolve() == parent, "Redirected release directory")
    parent.mkdir(parents=True, exist_ok=True)
    submission = parent / f"submission-{name}"
    final = parent / f"signed-{name}"
    target = parent / f"preview-{name}" if args.dry_run else (final if args.finalize else submission)
    require(not os.path.lexists(target) and (args.dry_run or not os.path.lexists(final)),
            "Output already exists. Preserve it or move it before retrying")
    filename = name + "-submission.zip"
    with tempfile.TemporaryDirectory(dir=parent) as temp:
        work = Path(temp)
        signer = work / "bin/sign_update"
        if args.finalize:
            app, meta = restore_submission(submission, filename, args, work)
        if not args.dry_run and not args.github_only:
            if args.finalize or not args.first_release:
                run("Packaging/sparkle.sh", work, "--release-tools")
            if args.finalize:
                public = run(work / "bin/generate_keys", "--account", args.account, "-p", capture=True)
                require(public == args.public_key, "Existing Sparkle public key does not match")
            check_history(args, signer, work)
        if args.finalize:
            check_main(args)
            staple(app)
        else:
            src = ROOT if args.github_only and args.dry_run else stage_source(work, args)
            app, meta = package(src, args)
            if args.prepare_submission:
                check_main(args)
                sign_app(app, meta, args)
        output = work / "output"
        output.mkdir()
        path = output / (filename if args.prepare_submission else name + ("-preview.zip" if args.dry_run else ".zip"))
        archive(app, path)
        restored = unpack_checked(path, work / "unpacked", meta, args)
        if args.finalize:
            run("xcrun", "stapler", "validate", restored)
            run("spctl", "--assess", "--type", "execute", restored)
        files = [path]
        if args.prepare_submission:
            record = manifest(args, path, checksum(path), meta)
            (output / "submission.json").write_text(json.dumps(record, sort_keys=True, indent=2) + "\n")
        elif not args.github_only:
            files.append(write_feed(output, path, meta, args, signer))
        sums = "".join(f"{checksum(f)}  {f.name}\n" for f in files)
        (output / "SHA256SUMS").write_text(sums)
        if not args.dry_run:
            check_main(args)
        require(not os.path.lexists(target), "Output appeared during preparation")
        output.rename(target)
    return target


if __name__ == "__main__":
    try:
        print("Prepared locally at", prepare(options(sys.argv[1:])))
    except (Failure, OSError, ValueError, KeyError, ET.ParseError, plistlib.InvalidFileException) as error:
        sys.exit(f"Release stopped: {error}")
