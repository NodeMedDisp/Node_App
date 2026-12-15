#!/usr/bin/env python3
"""Configure NODE's iOS Firebase IDs + Google Sign-In for a CI/local build.

Secrets stay in Codemagic; no GoogleService-Info.plist is committed to Git.
Supply IOS_FIREBASE_PLIST_B64, or IOS_FIREBASE_PLIST_PATH for local builds.
"""

import base64
import os
from pathlib import Path
import plistlib
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
BUNDLE_ID = "com.nodemeddisp.node"
PROJECT_ID = "nodeapp2-27252"


def fail(message):
    raise SystemExit(f"NODE iOS setup: {message}")


def load_firebase_plist():
    encoded = os.environ.get("IOS_FIREBASE_PLIST_B64", "").strip()
    if encoded:
        try:
            return plistlib.loads(base64.b64decode(encoded, validate=True))
        except (ValueError, base64.binascii.Error, plistlib.InvalidFileException) as exc:
            fail(f"IOS_FIREBASE_PLIST_B64 is not a valid base64 Apple plist: {exc}")
    source = Path(os.environ.get("IOS_FIREBASE_PLIST_PATH", ROOT / "ios/Runner/GoogleService-Info.plist"))
    if not source.exists():
        fail("provide IOS_FIREBASE_PLIST_B64 in Codemagic's node_ios_secrets "
             "group, or IOS_FIREBASE_PLIST_PATH for a local build")
    return plistlib.loads(source.read_bytes())


def require(data, key):
    value = data.get(key)
    if not isinstance(value, str) or not value:
        fail(f"GoogleService-Info.plist is missing {key}; redownload the iOS "
             "configuration from Firebase after enabling Google Sign-In")
    return value


def update_files(data):
    actual_bundle = require(data, "BUNDLE_ID")
    if actual_bundle != BUNDLE_ID:
        fail(f"Firebase iOS bundle ID is {actual_bundle!r}, expected {BUNDLE_ID!r}. "
             "Register this exact ID in the existing Firebase project and download its plist.")
    actual_project = require(data, "PROJECT_ID")
    if actual_project != PROJECT_ID:
        fail(f"Firebase project is {actual_project!r}, expected {PROJECT_ID!r}; "
             "the app must use the NODE Firebase backend")

    client = require(data, "CLIENT_ID")
    reversed_client = require(data, "REVERSED_CLIENT_ID")
    values = {
        "apiKey": require(data, "API_KEY"),
        "appId": require(data, "GOOGLE_APP_ID"),
        "messagingSenderId": require(data, "GCM_SENDER_ID"),
        "projectId": actual_project,
        "storageBucket": data.get("STORAGE_BUCKET", f"{PROJECT_ID}.firebasestorage.app"),
        "iosClientId": client,
        "iosBundleId": actual_bundle,
    }
    # Generated FirebaseOptions currently contains Android, web, Windows and
    # macOS options. Only replace the iOS literal; leave all other apps alone.
    dart_file = ROOT / "lib/firebase_options.dart"
    source = dart_file.read_text(encoding="utf-8")
    matcher = r"(?ms)^  static const FirebaseOptions ios = FirebaseOptions\(.*?^  \);"
    matching = list(re.finditer(matcher, source))
    if len(matching) != 1:
        fail("could not find exactly one FirebaseOptions ios block in lib/firebase_options.dart")
    lines = ["  static const FirebaseOptions ios = FirebaseOptions("]
    for key, value in values.items():
        if not isinstance(value, str):
            fail(f"invalid non-string Firebase configuration {key}")
        lines.append(f"    {key}: {value!r},")
    lines.append("  );")
    replacement = "\n".join(lines)
    dart_file.write_text(re.sub(matcher, lambda _m: replacement, source, count=1), encoding="utf-8")

    info_path = ROOT / "ios/Runner/Info.plist"
    with info_path.open("rb") as f:
        info = plistlib.load(f)
    info["GIDClientID"] = client
    info["CFBundleURLTypes"] = [{
        "CFBundleTypeRole": "Editor",
        "CFBundleURLSchemes": [reversed_client],
    }]
    with info_path.open("wb") as f:
        plistlib.dump(info, f, fmt=plistlib.FMT_XML, sort_keys=False)
    print(f"NODE iOS setup: configured {actual_bundle} for Firebase {actual_project} "
          "and Google Sign-In (no secret values printed)")


def main():
    update_files(load_firebase_plist())


if __name__ == "__main__":
    main()
