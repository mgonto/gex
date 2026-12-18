#!/usr/bin/env python3
"""Points the iOS project at your own Apple developer team, so a fork installs on your iPhone.

Hex's bundle identifiers, App Group and team belong to its publisher: Xcode cannot sign them
for anyone else. This rewrites them in place for a personal build:

    scripts/personal-signing.py <TEAM_ID> <bundle prefix, e.g. com.example.hex>
    scripts/personal-signing.py <TEAM_ID> --app-id <the app's own bundle identifier>
    scripts/personal-signing.py <TEAM_ID> --app-id <bundle identifier> --name <your app's name>
    xcodegen generate

- the team (`DEVELOPMENT_TEAM`) and every bundle identifier in `project.yml`
  (`anomaly.hex.mobile…` becomes `<prefix>.mobile…`, or with `--app-id` the identifier
  given: `com.example.app`, `com.example.app.keyboard`, `com.example.app.widgets`, and
  the App Group `group.com.example.app`, for identifiers already registered that way);
- the app the privacy gate of a Release build expects (`HEX_IOS_BUNDLE_ID`, a build setting
  `scripts/audit-ios-privacy.py` reads), so your own app archives as Hex's does;
- the keyboard's bundle identifier the app looks for (`KeyboardSetup.swift`);
- the App Group the app and the keyboard share (both entitlements files, `KeyboardBridge`);
- the URL scheme the keyboard opens the app with, so a copy of Hex from TestFlight on the
  same iPhone is never opened in its place;
- Send feedback, left out of the build (an empty key in the gitignored
  `HEXMobile/Feedback.local.xcconfig`, written only when there is none), so a changed build
  files no reports with Hex's own. Delete that file to have it back;
- with `--name`, the name iOS shows (`CFBundleDisplayName` in `project.yml`): the app and its
  widgets are listed as `<name>`, the keyboard as `<name> Keyboard`. Without it they stay
  "Hex" and "Hex Keyboard". The app's own text says Hex either way.

The result is a separate app with its own settings beside any other Hex. Keep the changes out
of pull requests: `--undo` puts the tracked files back (`git checkout`).
"""

import json
import pathlib
import re
import subprocess
import sys

IOS = pathlib.Path(__file__).resolve().parent.parent
TEAM = "5NZ4Q7NXJ4"
PREFIX = "anomaly.hex"
GROUP = "group.anomaly.hex.mobile"
SCHEME = "hex-dictation"
FEEDBACK = "HEXMobile/Feedback.local.xcconfig"

FILES = [
    "project.yml",
    "HEXMobile/KeyboardSetup.swift",
    "HEXMobile/HEXMobile.entitlements",
    "HEXKeyboard/HEXKeyboard.entitlements",
    "HEXShared/KeyboardBridge.swift",
    "HEXShared/KeyboardParakeetSettings.swift",
]


def fail(message: str) -> None:
    sys.exit(f"personal-signing: {message}")


def replace(text: str, pattern: str, replacement: str, name: str, least: int = 1) -> str:
    out, count = re.subn(pattern, replacement, text)
    if count < least:
        fail(f"{name}: expected {pattern!r}; is the project already changed? Try --undo first.")
    return out


def main() -> None:
    args = sys.argv[1:]
    if args == ["--undo"]:
        subprocess.run(["git", "checkout", "--", *FILES], cwd=IOS, check=True)
        print("Put back: " + ", ".join(FILES))
        return
    usage = "usage: personal-signing.py <TEAM_ID> <bundle prefix> | <TEAM_ID> --app-id <bundle identifier> [--name <app name>] | --undo"
    shown = None
    if "--name" in args:
        at = args.index("--name")
        if at + 1 >= len(args):
            fail(usage)
        shown = args[at + 1]
        del args[at : at + 2]
        if not re.fullmatch(r"\w[\w .&+'-]{0,23}", shown) or shown != shown.strip():
            fail(f"{shown!r} is not a name for the Home Screen (letters, digits, spaces and . & + ' -; at most 24 characters)")
    exact = len(args) == 3 and args[1] == "--app-id"
    if exact:
        args = [args[0], args[2]]
    if len(args) != 2:
        fail(usage)
    team, prefix = args
    # The app's own identifier: `<prefix>.mobile`, or the one `--app-id` names as it is.
    app = prefix if exact else f"{prefix}.mobile"
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        fail(f"{team!r} is not a team identifier (ten letters and digits, from developer.apple.com › Membership)")
    if not re.fullmatch(r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+", prefix):
        fail(f"{prefix!r} is not a bundle {'identifier (like com.example.app)' if exact else 'prefix (like com.example.hex)'}")
    if prefix == PREFIX or app == f"{PREFIX}.mobile":
        fail("that is Hex's own; pick one of yours")
    group = f"group.{app}"
    scheme = SCHEME + "-" + prefix.replace(".", "-").lower()

    texts = {name: (IOS / name).read_text() for name in FILES}
    bundle = re.escape(PREFIX) + r"\.mobile"

    yml = texts["project.yml"]
    # Beside the team, for every target: the app a Release build's privacy gate is to expect.
    yml = replace(yml, rf"( +)(DEVELOPMENT_TEAM: ){TEAM}", rf"\g<1>\g<2>{team}\n\g<1>HEX_IOS_BUNDLE_ID: {app}", "project.yml")
    yml = replace(yml, rf"(bundleIdPrefix: ){re.escape(PREFIX)}\b", rf"\g<1>{prefix}", "project.yml")
    yml = replace(yml, rf"(PRODUCT_BUNDLE_IDENTIFIER: ){bundle}", rf"\g<1>{app}", "project.yml", least=3)
    yml = replace(yml, rf"(- ){SCHEME}\b", rf"\g<1>{scheme}", "project.yml")
    if shown:
        # The app, the keyboard and the widgets; the research targets keep their names.
        yml = replace(
            yml, r"(?m)^( +CFBundleDisplayName: )Hex( Keyboard)?$",
            lambda match: match.group(1) + json.dumps(shown + (match.group(2) or ""), ensure_ascii=False), "project.yml", least=3)
    texts["project.yml"] = yml

    setup = "HEXMobile/KeyboardSetup.swift"
    texts[setup] = replace(texts[setup], rf'(keyboardBundleID = "){bundle}', rf"\g<1>{app}", setup, least=2)

    for name in ("HEXMobile/HEXMobile.entitlements", "HEXKeyboard/HEXKeyboard.entitlements", "HEXShared/KeyboardBridge.swift"):
        texts[name] = replace(texts[name], re.escape(GROUP), group, name)

    bridge = "HEXShared/KeyboardBridge.swift"
    texts[bridge] = replace(texts[bridge], rf'"{SCHEME}"', f'"{scheme}"', bridge, least=2)
    opener = "HEXShared/KeyboardParakeetSettings.swift"
    texts[opener] = replace(texts[opener], rf'"{SCHEME}://', f'"{scheme}://', opener)

    for name, text in texts.items():
        (IOS / name).write_text(text)
    print(f"Team {team}, bundle identifiers {app}…, App Group {group}, URL scheme {scheme}" + (f", listed as {shown}." if shown else "."))
    feedback = IOS / FEEDBACK
    if not feedback.exists():
        feedback.write_text("// A personal build files no feedback with Hex's own.\nBELLHOP_REPORT_KEY =\n")
        print(f"Send feedback is left out of this build ({FEEDBACK}; delete it to have it back).")
    print("Next: xcodegen generate, then open HEXMobile.xcodeproj and run the HEXMobile scheme on your iPhone.")


if __name__ == "__main__":
    main()
