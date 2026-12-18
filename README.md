# Hex

<a href="https://opencode.ai"><picture><source media="(prefers-color-scheme: dark)" srcset="https://opencode.ai/brand/badges/opencode-built-with-g-dark-20.svg"><img alt="Built with OpenCode" src="https://opencode.ai/brand/badges/opencode-built-with-g-light-20.svg" height="20" /></picture></a>

Hex is local voice dictation for Mac, Windows and Linux. Hold a key, speak, and
it pastes.

## This fork (Gontex)

Gontex is a fork of [Hex](https://github.com/anomalyco/hex) that changes the
iPhone keyboard (`ios/`). It follows upstream's `dev` and adds:

- **Swipe in all languages** (Settings › Labs, off by default). With two or
  more keyboard languages that swipe, for example English and Español, one
  keyboard reads a swipe in all of them: "hola", "thanks" and "gracias" swipe
  one after another with no switching. The space bar says "Multi" instead of
  naming a language; a language that cannot join (another script, or no swipe
  model) keeps its own stop on the space bar. French and Polish join once
  Labs › Swipe typing in more languages is on. See
  [`ios/docs/keyboard.md`](ios/docs/keyboard.md#swipe-typing-settings--keyboard--swipe-typing).
- **Spanish with vos** (Settings › Labs, off by default). Español learns the
  Spanish of Argentina and Uruguay beside the tú it already knows: vos's verb
  forms ("tenés", "querés", "mirá", "decime", "fijate", "sentate") and everyday
  words ("pibe", "laburo", "quilombo", "bondi"). "queres" becomes "querés"
  rather than "quieres", "tenes" gets its accent, "decime" and "dejame" stay
  as typed rather than turning into "decirme" and "déjame", "vos sabes"
  becomes "vos sabés", and swipes write them. Tú is untouched. See
  [`ios/docs/keyboard.md`](ios/docs/keyboard.md#spanish-with-vos-settings--labs--spanish-with-vos).
- **Keyboard words in dictation** (Settings › Labs, off by default). The words
  the keyboard learned from you (a name you kept over an autocorrection, a word
  of your own you keep typing) are handed to dictation as words to listen for.
  The keyboard may know thousands and dictation takes 100 hints, so they are
  ranked each time: your Custom vocabulary first, then the keyboard's words no
  dictionary has, the ones you use most and most recently ahead (a word just
  learned starts near the top and stays only if you keep using it), and never
  a token nobody says ("jajaja", "tmb", "holaaa"). See
  [`ios/docs/dictation.md`](ios/docs/dictation.md#keyboard-words-in-dictation-settings--labs--keyboard-words-in-dictation).
- **Pull down to undo autocorrect** (Settings › Labs, off by default). When
  space changes a word you meant, pull down from the suggestion bar and lift:
  what you typed comes back, space included, and you keep typing. It is one
  move instead of delete, tap the undo, space, and it works in every keyboard
  language ("tambien " made "también " comes back as typed). From
  [Jex](https://github.com/joelhooks/jex), another fork of this keyboard. See
  [`ios/docs/keyboard.md`](ios/docs/keyboard.md#pull-down-to-undo-autocorrect-settings--labs--typing-off-by-default).
- **Remote transcription** (Settings › Labs, off by default). Dictation can be
  transcribed by a speech service instead of the model on the iPhone, with an
  API key of your own that stays in the iPhone's Keychain. A menu picks the
  service; today it is ElevenLabs Scribe v3. The service is told to expect
  your dictation language and your other keyboard languages, so English and
  Español can be spoken in one dictation, and it gets the same word hints the
  iPhone's model gets. With Clean up what I say on, it leaves out filler
  words as well. The service writes a word of another language between
  quotation marks (`Te mando el "link" del "meeting"`); those come off on the
  iPhone, and the marks round what someone said, a title, or a word quoted to
  talk about it (`la palabra "che"`) stay. The words shown while the keyboard
  records come from the service's streaming model. Whenever the service can't
  be reached, the iPhone transcribes the recording itself. Until the switch is
  on and a key is saved, no audio leaves the iPhone. See
  [`ios/docs/dictation.md`](ios/docs/dictation.md#remote-transcription-settings--labs--remote-transcription).
- **Swipe space to delete a word** (Settings › Labs, off by default). A quick
  swipe left along the space bar deletes the last word, as SwiftKey's does,
  while the finger still moves. One swipe is one word, with the spaces and
  marks after it. A tap is still a space, and a still hold is still the
  trackpad (or a dictation, with Labs › Hold space to dictate). With two or
  more keyboard languages it takes the place of the swipe to the next
  language; the swipe right still switches. See
  [`ios/docs/keyboard.md`](ios/docs/keyboard.md#spaces-full-keyboard).
- **No opening ¿ and ¡** (Settings › Labs, off by default). Dictation leaves
  out Spanish's opening marks and keeps the closing ones, so it reads as
  people text: "Cómo estás?", "Qué bueno!". It does so in every style,
  Verbatim included, wherever dictation writes (the app, the keyboard, the
  Action Button). Typing on the keys is unchanged. See
  [`ios/docs/dictation.md`](ios/docs/dictation.md#no-opening--and--settings--labs--output).
- **Swipe with touch learning** (Settings › Labs, off by default). Swipe
  typing reads a path against where your thumbs land on each key, the centres
  the keyboard already learned from your taps, instead of the keys as drawn.
  With nothing learned yet a swipe reads as before. See
  [`ios/docs/keyboard.md`](ios/docs/keyboard.md#touch-learning-by-screen-and-in-swipes-settings--labs).
- **Learn folded and unfolded separately** (Settings › Labs, off by default,
  shown on a foldable iPhone only). What the keyboard learns about your taps
  is kept once for the cover screen and once for the inner screen, and each
  screen reads and updates only its own. Nothing learned before is thrown
  away: both screens start from it, and each moves to where its own taps
  land. A half-open iPhone counts as whichever screen is lit, and turning the
  switch off goes back to exactly what was learned before it. An iPhone that
  doesn't fold is unchanged. See
  [`ios/docs/keyboard.md`](ios/docs/keyboard.md#touch-learning-by-screen-and-in-swipes-settings--labs).

Swipe in all languages is also on a branch of its own on top of upstream's
`dev`: `labs-swipe-all-languages`.

The fork has its own TestFlight build for its external tester group. iOS
lists it as Gontex and its keyboard as Gontex Keyboard, the app's
instructions for iOS Settings use that name, and Send feedback is left out so
no reports land with Hex's own. A GitHub workflow run by hand makes a build,
and the repository holds what Xcode Cloud needs to make one on every push to
`dev`. See [`docs/testflight-fork.md`](docs/testflight-fork.md).

To run it on your own iPhone, sign it with your own Apple team:
`ios/scripts/personal-signing.py <TEAM_ID> <bundle prefix>`, then
`xcodegen generate` in `ios/`. Add `--name <your app's name>` to have iOS
list the app under that name and the keyboard as `<name> Keyboard`. See "A
fork on your own iPhone" in
[`ios/docs/build-and-test.md`](ios/docs/build-and-test.md).

## How it works

- hold the shortcut, speak, then let go
- Hex transcribes on your device and pastes into whatever app you're in
- the first run downloads a speech model; after that nothing leaves your machine
- experimental features live in Labs, at the bottom of the sidebar

## What it does

- hold the shortcut to dictate, or set Shortcut mode to Tap to start and stop
  with a press
- the text lands at the cursor in whatever app you're in
- Option-Shift-V pastes the last dictation again (Ctrl-Alt-V on Windows and Linux)
- History keeps your dictations, searchable, for 7 days by default
- Output runs every dictation through steps you choose (word replacements,
  built-in cleanups, your own scripts, an optional OpenCode rewrite), with
  different steps per app or website
- Vocabulary is one list of names Hex should know; Whisper and Qwen3-ASR read
  it while transcribing, Parakeet models read it with Labs › Vocabulary help
  on, and the OpenCode rewrite uses it
- Annotate records the screen while you draw and talk, on macOS, Linux and
  Windows (GNOME Wayland needs Labs › Annotate on GNOME)
- an authenticated local API and the [TypeScript SDK](sdk/typescript/README.md)
  transcribe with the same model, for your own tools
- Meetings records a call and writes the transcript on macOS, Windows and Linux (off by default)

Output and History:

<img src="docs/images/output.png" width="600" alt="Hex output: the steps every dictation runs, a Try box, and different steps per app">

<img src="docs/images/history.png" width="600" alt="Hex history: past dictations, a search field, and one entry's raw transcript, app, processing and model">

## Speech models

Hex downloads one model the first time it runs and transcribes with it on your
machine from then on. On an English system that's Parakeet Unified English: it
writes while you talk, so the text is ready when you let go. Other languages
start with the model recommended for them. That model also serves meetings and
`hex transcribe`.

Settings' picker offers more, among others:

- Parakeet v3: 25 European languages, and it hears which one you speak
- Cohere Transcribe 2: the fewest wrong words, in 14 languages, with auto-detect and word timing
- Whisper large-v3-turbo: almost any language, and it reads your vocabulary
- Qwen3-ASR 0.6B: Chinese and 29 more, and it reads your vocabulary
- Nemotron 3.5 ASR: writes while you talk, in 27 languages
- Granite Speech 5.0: IBM's model, seven languages, with punctuation
- one-language models: ivrit.ai Whisper for Hebrew, GigaAM v3 for Russian,
  NB-Whisper for Norwegian, KB-Whisper for Swedish, QwenCleo-ASR for Egyptian
  Arabic
- more English models: Parakeet v2 and Underdog Bark 3.0

Add a GGUF model of your own with "Add model file…" in the picker.

## Downloads

Stable is the current release. Dev is the newest build of `dev` and updates
itself from the dev channel. The [changelog](https://anoma.ly/hex/changelog)
says what each release changed.

| Platform | Stable | Dev |
| --- | --- | --- |
| macOS (Apple silicon) | [DMG](https://anoma.ly/hex/download/macos-arm64-dmg) | [DMG](https://anoma.ly/hex/download/dev/macos-arm64-dmg) |
| Windows x64 | [Installer](https://anoma.ly/hex/download/windows-x64-setup) | [Installer](https://anoma.ly/hex/download/dev/windows-x64-setup) |
| Windows ARM64 | [Installer](https://anoma.ly/hex/download/windows-arm64-setup) | [Installer](https://anoma.ly/hex/download/dev/windows-arm64-setup) |
| Linux x86_64 | [Executable](https://anoma.ly/hex/download/linux-x64) | [Executable](https://anoma.ly/hex/download/dev/linux-x64) |
| Linux x86_64 (Debian, Ubuntu) | [.deb](https://anoma.ly/hex/download/linux-x64-deb) | [.deb](https://anoma.ly/hex/download/dev/linux-x64-deb) |
| Linux x86_64 (Fedora, openSUSE) | [.rpm](https://anoma.ly/hex/download/linux-x64-rpm) | [.rpm](https://anoma.ly/hex/download/dev/linux-x64-rpm) |
| Linux ARM64 | [Executable](https://anoma.ly/hex/download/linux-arm64) | [Executable](https://anoma.ly/hex/download/dev/linux-arm64) |
| Linux ARM64 (Debian, Ubuntu) | [.deb](https://anoma.ly/hex/download/linux-arm64-deb) | [.deb](https://anoma.ly/hex/download/dev/linux-arm64-deb) |
| Linux ARM64 (Fedora, openSUSE) | [.rpm](https://anoma.ly/hex/download/linux-arm64-rpm) | [.rpm](https://anoma.ly/hex/download/dev/linux-arm64-rpm) |

Or install with:

- Homebrew: `brew install --cask anomalyco/tap/hex`
- AUR: `yay -S hex-bin`
- install script (Linux): `curl -fsSL https://anoma.ly/hex/install-linux.sh | sh`
- Nix (Linux): `nix profile add github:anomalyco/hex`

## Command line

`hex transcribe meeting.m4a` prints a recording's transcript, whether or not
the app is running. It reads WAV, AIFF, CAF, FLAC, MP3, AAC, Ogg, WebM, MKV, and
MP4/M4A/MOV, including a video's soundtrack. The same `hex` controls the
running app (`hex status`, `hex dictation`, `hex settings`); see
[`docs/cli.md`](docs/cli.md).

On macOS the CLI is inside the app. Homebrew links it for you; otherwise link
it somewhere on your `PATH` that you own:

```sh
ln -s /Applications/Hex.app/Contents/MacOS/hex ~/.local/bin/hex
```

Linux and Windows installs put `hex` on your `PATH`.

## MCP server

Hex includes a built-in local Model Context Protocol (MCP) server. `hex mcp`
speaks MCP over stdio and serves the meetings Hex recorded on this machine,
read-only. It runs against Hex's local data without launching the app, needs no
API key, and sends no audio or text anywhere. Its tools are:

- `list_meetings`: recorded meetings, newest first
- `search_transcripts`: stemmed, fuzzy, BM25-ranked search over transcripts and notes
- `get_transcript`: a meeting as You/Them turns, optionally one time range or speaker
- `get_meeting_notes`: the stored title and summary, when there is one
- `get_chapters`: the topics a meeting moved through, when it has chapters

Each meeting is also a `hex-meeting://<meeting_id>` resource holding its
metadata, notes, and transcript as Markdown. Point an MCP client at it:

```json
{
  "mcpServers": {
    "hex": { "command": "hex", "args": ["mcp"] }
  }
}
```

The tools share their queries with `hex meetings`; see
[`docs/transcript-cli.md`](docs/transcript-cli.md) and
[anoma.ly/hex/mcp](https://anoma.ly/hex/mcp).

More docs are in [`docs/`](docs/README.md).

## Contributing

We don't take pull requests. [Open an issue](https://github.com/anomalyco/hex/issues/new/choose)
describing the bug or idea, and our agents usually turn it around fast.
Diagnoses, redacted logs, or diff snippets are welcome in the issue; if your
analysis shapes the fix, we credit you in the pull request that lands it.

MIT licensed.
