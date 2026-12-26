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
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
APP = "Skydive Talk.app"
BUNDLE = "com.yepher.SkydiveTalk"
NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", NS)
PREVIEW = "https://updates.example.invalid/skydive/appcast.xml"


class Failure(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Failure(reason)


def run(*args, cwd=ROOT, capture=False):
    # No inherited SDK overrides, model paths, shell startup hooks or service tokens.
    env = {k: os.environ[k] for k in ("HOME", "TMPDIR", "USER", "LOGNAME") if k in os.environ}
    env.update(PATH="/usr/bin:/bin:/usr/sbin:/sbin", LC_ALL="en_US.UTF-8",
               GIT_NO_LAZY_FETCH="1", GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0")
    result = subprocess.run(args, cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE if capture else None)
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
    mode.add_argument("--dry-run", action="store_true", help="Offline, ad-hoc, no Keychain or feed")
    mode.add_argument("--prepare-with-apple", action="store_true",
                      help="Use existing signing accounts and submit to Apple for notarization")
    p.add_argument("--version", required=True)
    p.add_argument("--build", required=True)
    p.add_argument("--commit", help="Exact reviewed main SHA")
    p.add_argument("--feed-url")
    p.add_argument("--public-key", help="Expected public Sparkle key (base64)")
    p.add_argument("--account", help="Existing Sparkle Keychain account name")
    p.add_argument("--developer-id", help="Exact Developer ID Application identity including team ID")
    p.add_argument("--notary-profile", help="Existing notarytool Keychain profile name")
    history = p.add_mutually_exclusive_group()
    history.add_argument("--first-release", action="store_true")
    history.add_argument("--previous-feed", type=Path, help="Local copy of the last signed appcast")
    args = p.parse_args(argv)
    base = plistlib.loads((ROOT / "Packaging/Info.plist").read_bytes())
    require(version(args.version) >= version(base["CFBundleShortVersionString"]) and
            build_number(args.build) >= build_number(base["CFBundleVersion"]),
            "Version or build is below the checked-in minimum")
    fields = (args.commit, args.feed_url, args.public_key, args.account, args.developer_id,
              args.notary_profile)
    if args.dry_run:
        require(all(v is None for v in fields) and not args.first_release and not args.previous_feed,
                "Dry run takes only --version and --build")
        return args
    require(all(fields) and (args.first_release or args.previous_feed),
            "Missing release settings or history. See Packaging/Updates.md")
    require(re.fullmatch(r"[0-9a-f]{40}", args.commit), "Full reviewed commit required")
    require(re.fullmatch(r"Developer ID Application: [^\r\n]+ \([A-Z0-9]{10}\)", args.developer_id),
            "Full Developer ID Application identity required")
    for name in args.account, args.notary_profile:
        require(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}", name), "Invalid account/profile name")
    # Use a dedicated static HTTPS directory. Path names are public metadata.
    host = re.fullmatch(r"https://((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63})"
                        r"(?:/[a-zA-Z0-9_-]+)*/appcast\.xml", args.feed_url)
    require(host and not host[1].endswith((".invalid", ".example", ".test", ".localhost"))
            and host[1] != "github.com" and not host[1].endswith(".github.com"),
            "Use a dedicated, credential-free HTTPS appcast directory")
    check_base64(args.public_key, 32)
    return args


def check_main(args):
    def git(*words):
        return run("git", *words, capture=True)
    require(git("branch", "--show-current") == "main", "Distribution requires local main")
    require(git("rev-parse", "HEAD") == args.commit, "HEAD differs from the reviewed commit")
    require(not git("status", "--porcelain", "--untracked-files=all"), "Clean checkout required")


def stage_source(work):
    # Copy only tracked build inputs, including local edits during development.
    src = work / "source"
    src.mkdir()
    run("Packaging/sparkle.sh", src, "--stage-cache")
    paths = run("git", "ls-files", "-z", "--", "Package.swift", "Sources", "Vendor", "Tests",
                "Packaging/Info.plist", "Packaging/Icon.swift", "Packaging/sparkle.sh",
                "Packaging/build-app.sh", capture=True)
    for name in paths.split("\0"):
        if not name:
            continue
        source = ROOT / name
        require(source.resolve() == source and source.is_file(), "Unexpected build input")
        (src / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, src / name)
    return src


def package(src, args):
    plist = src / "Packaging/Info.plist"
    info = plistlib.loads(plist.read_bytes())
    info.update(CFBundleShortVersionString=args.version, CFBundleVersion=args.build)
    require(info["CFBundleIdentifier"] == BUNDLE and not any(k.startswith("SU") for k in info),
            "Unexpected bundle identifier or preconfigured update metadata")
    plist.write_bytes(plistlib.dumps(info))
    run("Packaging/build-app.sh", "--with-sparkle", "--offline", cwd=src)
    app = src / ".build/with-sparkle" / APP
    frameworks = app / "Contents/Frameworks"
    run("swift", "test", "--disable-automatic-resolution", "--scratch-path", ".build/checks",
        "-Xswiftc", "-DSKYDIVE_SPARKLE", "-Xswiftc", f"-F{frameworks}",
        "-Xlinker", f"-F{frameworks}", "-Xlinker", "-rpath", "-Xlinker", frameworks, cwd=src)
    for binary in ("MacOS/SkydiveTalk", "Helpers/skydive"):
        run("lipo", app / "Contents" / binary, "-verify_arch", "arm64")
    run("codesign", "--verify", "--deep", "--strict", app)
    meta = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    for key in ("CFBundleIdentifier", "CFBundleVersion", "CFBundleShortVersionString",
                "LSMinimumSystemVersion"):
        require(meta[key] == info[key], "Packaged metadata differs from release input")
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


def sign_and_notarize(app, meta, args, work):
    meta.update(SUFeedURL=args.feed_url, SUPublicEDKey=args.public_key)
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(meta))
    framework = app / "Contents/Frameworks/Sparkle.framework"
    code = framework / "Versions/B"
    for target in (code / "XPCServices/Installer.xpc", code / "XPCServices/Downloader.xpc",
                   code / "Autoupdate", code / "Updater.app", framework,
                   app / "Contents/Helpers/skydive", app):
        keep = {"Downloader.xpc": "entitlements", "skydive": "identifier"}.get(target.name)
        preserve = [f"--preserve-metadata={keep}"] if keep else []
        run("codesign", "--force", "--sign", args.developer_id, "--options", "runtime",
            "--timestamp", *preserve, target)
    run("codesign", "--verify", "--deep", "--strict", app)
    submission = work / "notarize.zip"
    archive(app, submission)
    result = run("xcrun", "notarytool", "submit", submission, "--keychain-profile",
                 args.notary_profile, "--wait", "--output-format", "json", capture=True)
    response = json.loads(result)
    require(isinstance(response, dict) and response.get("status") == "Accepted",
            "Apple did not accept the app")
    run("xcrun", "stapler", "staple", app)
    run("xcrun", "stapler", "validate", app)
    run("spctl", "--assess", "--type", "execute", app)


def archive(app, path):
    run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, path)


def write_feed(output, package_file, meta, args, signer):
    url = PREVIEW if args.dry_run else args.feed_url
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
    enclosure = ET.SubElement(item, "enclosure", url=url.rsplit("/", 1)[0] + "/" + package_file.name,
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


def prepare(args):
    if not args.dry_run:
        check_main(args)
    mode = "preview" if args.dry_run else "signed"
    name = f"SkydiveTalk-{args.version}-{args.build}-arm64"
    parent = ROOT / ".build/releases"
    parent.mkdir(parents=True, exist_ok=True)
    target = parent / f"{mode}-{name}"
    require(not target.exists(), "Output already exists. Preserve it or move it before retrying")
    with tempfile.TemporaryDirectory(dir=parent) as temp:
        work = Path(temp)
        src = stage_source(work)
        signer = work / "bin/sign_update"
        if not args.dry_run:
            run("Packaging/sparkle.sh", work, "--release-tools", cwd=src)
            public = run(work / "bin/generate_keys", "--account", args.account, "-p", capture=True)
            require(public == args.public_key, "Existing Sparkle public key does not match")
            check_history(args, signer, work)
        app, meta = package(src, args)
        if not args.dry_run:
            check_main(args)
            sign_and_notarize(app, meta, args, work)
        output = work / "output"
        output.mkdir()
        path = output / (name + ("-preview.zip" if args.dry_run else ".zip"))
        archive(app, path)
        unpack = work / "unpacked"
        run("ditto", "-x", "-k", path, unpack)
        restored = unpack / APP
        run("codesign", "--verify", "--strict", "--deep", restored)
        require(plistlib.loads((restored / "Contents/Info.plist").read_bytes()) == meta,
                "Archive metadata changed")
        if not args.dry_run:
            run("xcrun", "stapler", "validate", restored)
        feed = write_feed(output, path, meta, args, signer)
        sums = "".join(f"{hashlib.sha256(f.read_bytes()).hexdigest()}  {f.name}\n" for f in (path, feed))
        (output / "SHA256SUMS").write_text(sums)
        if not args.dry_run:
            check_main(args)
        output.rename(target)
    return target


if __name__ == "__main__":
    try:
        print("Prepared locally at", prepare(options(sys.argv[1:])))
    except (Failure, OSError, ValueError, KeyError, ET.ParseError, plistlib.InvalidFileException) as error:
        sys.exit(f"Release stopped: {error}")
