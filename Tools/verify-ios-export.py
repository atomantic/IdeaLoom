#!/usr/bin/env python3
"""Check the actual distribution signatures, including the widget's shared suite."""

import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path


def verify(bundle, identifier):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != identifier:
        raise SystemExit(f"Unexpected bundle at {bundle}")
    subprocess.run(["codesign", "--verify", "--strict", str(bundle)], check=True)
    entitlements = plistlib.loads(subprocess.check_output(
        ["codesign", "--display", "--entitlements", "-", "--xml", str(bundle)]
    ))
    profile = plistlib.loads(subprocess.check_output(
        ["security", "cms", "-D", "-i", str(bundle / "embedded.mobileprovision")]
    ))
    expected_id = f"{profile['TeamIdentifier'][0]}.{identifier}"
    for source, grants in [("signature", entitlements), ("profile", profile["Entitlements"])]:
        if "group.net.shadowpuppet.ideator" not in grants.get("com.apple.security.application-groups", []):
            raise SystemExit(f"{identifier} {source} is missing the shared App Group")
        if grants.get("get-task-allow") or grants.get("application-identifier") != expected_id:
            raise SystemExit(f"{identifier} has an unexpected {source}")
    plistlib.loads((bundle / "PrivacyInfo.xcprivacy").read_bytes())
    return info["CFBundleShortVersionString"], info["CFBundleVersion"]


def main(ipa):
    with tempfile.TemporaryDirectory() as directory:
        subprocess.run(["ditto", "-x", "-k", ipa, directory], check=True)
        app, = (Path(directory) / "Payload").glob("*.app")
        widget, = (app / "PlugIns").glob("*.appex")
        version, build = verify(app, "net.shadowpuppet.ideator")
        if verify(widget, "net.shadowpuppet.ideator.widget") != (version, build):
            raise SystemExit("App and widget versions differ")
        print(f"Verified app and widget signatures, App Group and privacy manifests for {version} ({build})")


if __name__ == "__main__":
    main(sys.argv[1])
