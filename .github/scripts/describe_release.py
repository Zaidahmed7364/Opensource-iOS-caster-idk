"""Writes update.json (for AnyCam Updater and the iPhone app), altstore.json and the release notes."""

import argparse
import datetime
import hashlib
import json
import pathlib
import plistlib
import re
import subprocess
import zipfile

WINDOWS = "AnyCam-Windows-x64.zip"
IPHONE = "AnyCam-unsigned.ipa"


def changes_since(tag: str) -> list[str]:
    """First lines of the commits since the last release, newest first."""
    known = re.fullmatch(r"build-\d+", tag) and subprocess.run(
        ["git", "rev-parse", "-q", "--verify", f"refs/tags/{tag}"], stdout=subprocess.DEVNULL).returncode == 0
    span = [f"{tag}..HEAD"] if known else ["-1"]
    log = subprocess.run(["git", "log", "--no-merges", "--format=%s", "-30", *span],
                         check=True, capture_output=True, text=True).stdout
    return log.splitlines()


def app_info(ipa: pathlib.Path) -> tuple[dict, dict[str, str]]:
    """The app's Info.plist, and every permission text of the app and its extensions."""
    with zipfile.ZipFile(ipa) as archive:
        names = [n for n in archive.namelist() if re.fullmatch(r"Payload/[^/]+\.app/(PlugIns/[^/]+\.appex/)?Info\.plist", n)]
        plists = {n: plistlib.loads(archive.read(n)) for n in names}
    app = plists[min(names, key=len)]
    privacy = {k: v for p in plists.values() for k, v in p.items() if re.fullmatch(r"NS\w+UsageDescription", k)}
    return app, privacy


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--build", type=int, required=True)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--since", default="", help="tag of the last release, empty if there is none")
    parser.add_argument("--assets", type=pathlib.Path, required=True)
    parser.add_argument("--notes", type=pathlib.Path, required=True)
    args = parser.parse_args()

    windows, iphone = args.assets / WINDOWS, args.assets / IPHONE
    changes = changes_since(args.since)
    release = f"https://github.com/{args.repository}/releases"

    (args.assets / "update.json").write_text(json.dumps({
        "build": args.build,
        "commit": args.commit,
        "changes": changes,
        "windows": {"size": windows.stat().st_size, "sha256": hashlib.sha256(windows.read_bytes()).hexdigest()},
    }, indent=2))

    app, privacy = app_info(iphone)
    if app["CFBundleVersion"] != str(args.build):
        raise SystemExit(f"The iPhone app says it is build {app['CFBundleVersion']}, not {args.build}.")
    (args.assets / "altstore.json").write_text(json.dumps({
        "name": "AnyCam (open source phone camera)",
        "apps": [{
            "name": "AnyCam",
            "bundleIdentifier": app["CFBundleIdentifier"],
            "developerName": args.repository.split("/")[0],
            "localizedDescription": "Use your iPhone as a webcam on Windows.",
            "iconURL": f"https://raw.githubusercontent.com/{args.repository}/{args.commit}/docs/assets/AppIcon-1024.png",
            "versions": [{
                "version": app["CFBundleShortVersionString"],
                "buildVersion": app["CFBundleVersion"],
                "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                "localizedDescription": "\n".join(changes),
                "downloadURL": f"{release}/download/build-{args.build}/{IPHONE}",
                "size": iphone.stat().st_size,
                "minOSVersion": app["MinimumOSVersion"],
            }],
            "appPermissions": {"entitlements": [], "privacy": privacy},
        }],
    }, indent=2))

    setup = f"https://github.com/{args.repository}/blob/{args.commit}/docs/SETUP.md"
    args.notes.write_text("\n".join([
        f"- **Windows:** `{WINDOWS}`. If you have it already, run **AnyCam Updater** in its folder instead.",
        f"- **iPhone:** `{IPHONE}`, installed with Sideloadly or AltStore.",
        "", f"[How to install and update]({setup})", "", "What's new:", "",
        *[f"- {change}" for change in changes], ""]))


if __name__ == "__main__":
    main()
