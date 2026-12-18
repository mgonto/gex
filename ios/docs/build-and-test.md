# Build and test

Part of [Hex for iPhone](../README.md).

Prerequisites: Xcode 26+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.46.0+.

```sh
cd ios
xcodegen generate
xcodebuild test -project HEXMobile.xcodeproj -scheme HEXMobile -destination "id=<SIM_UDID>"
```

The emoji index files are generated and committed: after changing
`scripts/emoji-aliases-en.txt` or the sources, run `scripts/build-emoji-data.py`
(it downloads the pinned Unicode and CLDR files, or reads them from `--sources`).

The cleanup tagger's schema-3 Core ML package (`CleanupTaggerV3.mlpackage`, ~28.5 MB)
is downloaded on demand by the host app (`CleanupV3ModelStore`, release
`model-cleanup-tagger-3`) into `Application Support/models/cleanup-v3/`; neither
`HEX.app` nor `HEXKeyboard.appex` bundles its weights.

Labs › Smart context autocorrect's typing model (`HexTypingLM.mlpackage`) is downloaded
on demand by the host app too (`TypingLMModelStore`, release `ios-typing-lm-v1`), compiled
there, and kept in the App Group's `Application Support/models/typing-lm-v1/` for the
keyboard to load; neither target bundles its weights. The simulator and the tests have no
download: `HEX_TYPING_LM_DIR` (a debug build only) names a folder to load from instead,
holding a compiled `HexTypingLM.mlmodelc`, the release's `tokenizer.json` and
`metadata.json`. With it set (`TEST_RUNNER_HEX_TYPING_LM_DIR` for xcodebuild), the opt-in
tests run against the real model: `CleanupV3Tests` checks the tokenizer against the
trainer's on every case of the exporter's `tokenizer-parity.json`,
`KeyboardRuntimeFixesTests` the model's answers against its `reference.json`, and
`RetroactiveRepairTests` the repair corpus with the model answering. `HEX_TYPING_LM_ZIP`
names the release's own zip (`HexTypingLM-38M-v1-fp16.zip`): `CleanupV3Tests` then puts it
through the installer as a download would be (its size and digest must be the pinned ones),
compiles it, loads it and asks it a word boundary and a clause. `scripts/typing-gate.py`'s
replay types with the switch on when `TEST_RUNNER_HEX_TYPING_GATE_SMART_CONTEXT=1` is set
beside `HEX_TYPING_LM_DIR`.

Labs › Remote transcription's tests never reach the network: a transport of their own
answers for the service. Two more are skipped unless a key is passed and then send the
bundled two-second recording to ElevenLabs, once as an upload and once through the
streaming model (`RemoteTranscriptionTests.testTheRealService…`). The key is read from
`ELEVENLABS_API_KEY`, which for a Mac lives in `.env` at the repository's root (ignored by
git, with `.env.*`; never commit a key, and never put one in a scheme or a script):

```sh
set -a; . ../.env; set +a
TEST_RUNNER_ELEVENLABS_API_KEY="$ELEVENLABS_API_KEY" xcodebuild test \
  -project HEXMobile.xcodeproj -scheme HEXMobile -destination "id=<SIM_UDID>" \
  -only-testing:HEXMobileTests/RemoteTranscriptionTests
```

The `.env` never reaches an iPhone: there the key is pasted into Labs › Remote
transcription and kept in the Keychain.

### Measuring keyboard latency

Three tests print what the keyboard's own work costs, in milliseconds. Build them optimised
and run them alone, on one simulator, with nothing else building:

```sh
xcodegen generate
TEST_RUNNER_SWIFT_DETERMINISTIC_HASHING=1 \
  xcodebuild test -project HEXMobile.xcodeproj -scheme HEXMobile \
  -destination "id=<SIM_UDID>" -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=NO SWIFT_OPTIMIZATION_LEVEL=-O \
  -only-testing:HEXMobileTests/AutocorrectBenchmarkTests \
  -only-testing:HEXMobileTests/SwipeBenchmarkTests \
  -only-testing:HEXMobileTests/FullKeyboardEngineTests/testSwipeLatencyWithOneTwoAndThreeLanguages
```

- `HEX-BENCH-TAP` times the space tap that commits a word.
- `HEX-PR2-SWIPE` times one swipe at the English decoder.
- `GONTEX-BENCH-SWIPE` times a swipe at the key plane, the whole gesture and the lift that
  decodes it, with the keys' own language alone and with one and two more beside it (Labs ›
  Swipe in all languages reads the path once per language, so the cost grows with them).

To compare two revisions, run each three times, taking turns, and compare the medians of
the p50s and of the p95s. Look first at what was typed: the top-1, top-3, retype and clean
counts, and `GONTEX-BENCH-SWIPE`'s checksum, must be the same on both, or the timings compare
different work. These are a Mac's simulator's numbers for the software alone; a phone is
slower, and a screen's refresh and a touch's own delay are not in them. The method is
[Jex](https://github.com/joelhooks/jex)'s.

### Replaying real typing

`TypingReplayTests` runs converted swipe or tap recordings through the live key plane,
Swipe typing or Spatial autocorrect, and spacing. Prefix runner variables with
`TEST_RUNNER_` (`HEX_SWIPE_REPLAY`, `HEX_TAP_REPLAY`, optional `HEX_REPLAY_LIMIT` and
`HEX_REPLAY_OUT`):

```sh
TEST_RUNNER_HEX_SWIPE_REPLAY=/path/swipes.json xcodebuild test \
  -project HEXMobile.xcodeproj -scheme HEXMobile -destination "id=<SIM_UDID>" \
  -only-testing:HEXMobileTests/TypingReplayTests
```

See [`benchmark/typing-replay/README.md`](../benchmark/typing-replay/README.md) for the
JSON schemas, scoring metrics, public datasets, and `convert.py` commands.

### A fork on your own iPhone

Hex's team, bundle identifiers and App Group are its publisher's, so Xcode signs them for no
one else. `scripts/personal-signing.py <TEAM_ID> <bundle prefix>` (your team's ten-character
identifier and a prefix of yours, like `com.example.hex`) rewrites them in `project.yml`, the
two entitlements files, `KeyboardSetup`, and `KeyboardBridge`'s App Group, and gives the
keyboard's "open Hex" URL scheme a suffix so it never opens another copy of Hex on the same
iPhone. Add `--name <your app's name>` to have iOS list the app under that name and the
keyboard as `<name> Keyboard`, rather than as Hex; the app's instructions for iOS Settings
("Settings › Apps › Hex › Keyboards") then use that name too. It names your app for the Release build's privacy gate too (`HEX_IOS_BUNDLE_ID` in
`project.yml`), so an archive of it passes as Hex's does. With `--app-id <bundle identifier>` in place of the prefix, the app gets exactly that
identifier (extensions `<id>.keyboard` and `<id>.widgets`, App Group `group.<id>`), for
identifiers already registered that way. It also leaves Send feedback out of the build (an empty `BELLHOP_REPORT_KEY` in the
gitignored `HEXMobile/Feedback.local.xcconfig`, written only when there is none), so a changed
build files no reports with Hex's own. Then `xcodegen generate`, open `HEXMobile.xcodeproj`,
and run the HEXMobile scheme on the iPhone: the result is a separate app with its own settings.
Signed with a free Apple ID it stops opening after seven days until it is run from Xcode again;
a paid developer membership signs it for a year. `scripts/personal-signing.py --undo` puts the
files back, and they stay out of pull requests.
