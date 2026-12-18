# TestFlight builds of the fork

`mgonto/gontex` ships its own iPhone build: Hex for iPhone, signed for the fork's own Apple
Developer team, uploaded to TestFlight and given to one **external** tester group. Two ways
get it there:

- **Xcode Cloud**, Apple's build service, on every push to `dev`. Its workflow lives in App
  Store Connect, not in the repository; the repository's part is `ios/ci_scripts/`.
- **TestFlight external** (`.github/workflows/testflight-external.yml`), by hand, on a
  GitHub-hosted Mac: the way without Xcode Cloud. It never gives a build to an internal group.

Upstream's **Release Hex Mobile** (`release-ios.yml`: Anomaly's Xcode Cloud, Hex Internal) is
guarded to `anomalyco/hex` and does nothing here.

The GitHub workflow made the first build: 9.0.0 (501) went to `External` on 18 December
2026. GitHub often has no macOS runner to give (13 of the workflow's first 17 attempts got
none), which is why Xcode Cloud is meant to be the regular way. Its workflow is still to be
created: [Create the workflow](#create-the-workflow).

## The fork's identity

| | Value | GitHub variable |
| --- | --- | --- |
| Team | `VTRRB2X9S3` | `APPLE_TEAM_ID` |
| App | `com.gonto.gex`: **Gontex Keyboard**, [Apple ID 6846569854](https://appstoreconnect.apple.com/apps/6846569854/testflight/ios) | `IOS_BUNDLE_ID` |
| Keyboard extension | `com.gonto.gex.keyboard` | derived: `<IOS_BUNDLE_ID>.keyboard` |
| Widgets extension | `com.gonto.gex.widgets` | derived: `<IOS_BUNDLE_ID>.widgets` |
| App Group | `group.com.gonto.gex` | derived: `group.<IOS_BUNDLE_ID>` |
| Name iOS shows | **Gontex** for the app and its widgets, **Gontex Keyboard** for the keyboard | `IOS_DISPLAY_NAME` (the keyboard is `<name> Keyboard`) |
| External TestFlight group | `External` | `TESTFLIGHT_EXTERNAL_GROUP` |

The repository keeps Hex's own identity. Each build writes the fork's into its own checkout
with `ios/scripts/personal-signing.py <team> --app-id <bundle id> --name <name>`, and commits
none of it: Xcode Cloud takes the team and the bundle identifier from its workflow and the
name from the workflow's `IOS_DISPLAY_NAME` environment variable, the GitHub workflow from
the variables above (the values in the table are its defaults).
`com.gonto.gex.research` and `com.gonto.gex.research.keyboard` are the research targets'
identifiers. Neither way builds or ships those.

`personal-signing.py --app-id` rewrites: the team and every bundle identifier in
`ios/project.yml`, the app the Release build's privacy gate expects (`HEX_IOS_BUNDLE_ID`, a
build setting beside the team), the keyboard's identifier the app looks for
(`KeyboardSetup`), the App Group in both entitlements files and `KeyboardBridge` (which is
also the Keychain group Remote transcription's key is kept in), and the URL scheme the
keyboard opens the app with (`hex-dictation-com-gonto-gex`). The widgets extension has no
entitlements and reads no App Group. Left as upstream's, and harmless: the widget kind, the
log subsystems, the `.hexwords` file type and two Darwin notification names.

`--name` rewrites the three `CFBundleDisplayName`s in `ios/project.yml`: what the Home
Screen, Settings and the keyboard list call the app and its keyboard. Without it they are
upstream's "Hex" and "Hex Keyboard", which is how build 9.0.0 (501) was installed.

It also puts the name into what the app says about finding itself in iOS Settings, so the
instructions match what Settings lists: the two "Hex Keyboard" rows of setup, "Add New
Keyboard › Hex", "Settings › Apps › Hex › Keyboards", the Paste from Other Apps and Full
Access tips, and the Speech Recognition message. The script holds that list
(`SETTINGS_PATHS`, twelve strings), rewrites each in the Swift sources and renames its key
and translations in `ios/HEXMobile/Localizable.xcstrings`, so a translated iPhone still gets
its translation. Everything else the app says still calls it Hex: "Open Hex", "Hex key",
What's New, the Shortcuts action "Warm Hex Keyboard".

When upstream rewords one of those strings, the build does not fail: the script prints a
warning (an annotation on the GitHub run) naming the string it no longer finds, or a new one
that sends people to "Hex" in Settings, and that one instruction says Hex until
`SETTINGS_PATHS` is brought up to date.

**Send feedback is left out** of the fork's builds: `personal-signing.py` writes an empty
Bellhop key, so testers' reports never land in Hex's own Bellhop workspace.

## Apple account

Both ways need these, once:

- **Apple Developer Program** membership (paid). TestFlight needs it, and it includes 25
  Xcode Cloud compute hours a month.
- **Identifiers** (Certificates, Identifiers & Profiles): the three explicit App IDs above,
  and the App Group `group.com.gonto.gex`, enabled and assigned on the app's and the
  keyboard's App IDs.
- **App Store Connect app record** for `com.gonto.gex` (Gontex Keyboard, 6846569854).
- **TestFlight**: an external group named exactly `External`, and Test Information filled in
  (Beta App Description, Feedback Email, the review contact's name, phone and email, sign-in
  details or "not required"). Apple refuses a Beta App Review submission without it. Export
  compliance needs no answer: `Info.plist` declares `ITSAppUsesNonExemptEncryption = false`.

## Xcode Cloud: every push to dev

### What a build does

1. Xcode Cloud clones the pushed commit and runs `ios/ci_scripts/ci_post_clone.sh`. The
   workflow's team is not Hex's, so the script signs the clone for the fork
   (`personal-signing.py "$CI_TEAM_ID" --app-id "$CI_BUNDLE_ID"`, both from Xcode Cloud,
   and `--name "$IOS_DISPLAY_NAME"` when the workflow sets that variable),
   then prepares the project as upstream's does: XcodeGen, the checked-in package pins,
   package resolution. For Hex's own team, and outside Xcode Cloud, it rewrites nothing.
2. It archives the `HEXMobile` scheme (Release) and signs it itself: no certificate, profile
   or key is kept anywhere. The Release build runs the privacy gate
   (`scripts/audit-ios-privacy.sh`), which expects the app the rewrite named.
3. `ios/ci_scripts/ci_post_xcodebuild.sh` writes **What to Test**: the commit's message
   without its trailers, and the commit (`ios/TestFlight/WhatToTest.en-US.txt`, where Xcode
   Cloud looks for it; the same text the GitHub workflow sets). A build never fails for want
   of notes.
4. It uploads the build to TestFlight, and the workflow's post-action gives it to `External`.
   The first build of a version goes through Beta App Review.

The version is `MARKETING_VERSION` in `ios/project.yml` (9.0.0). The build number is Xcode
Cloud's own count, on the app and both extensions.

### Create the workflow

Once, in Xcode on a Mac: Apple has the first workflow of a project made there. Afterwards it
can be changed in Xcode or in App Store Connect › the app › Xcode Cloud › Manage Workflows.
The names below are Apple's documentation's in December 2026; a newer Xcode may word a
label differently.

Before starting: the scripts above are on `dev`; Xcode › Settings › Accounts has the Apple
Account of team `VTRRB2X9S3` (Account Holder or Admin); you can sign in to GitHub as
`mgonto`, the repository's admin; Homebrew is installed.

1. Make the project, in a fresh clone (its only remote is the fork, so Xcode cannot pick
   upstream's repository). Nothing from this clone is ever committed:

   ```sh
   git clone https://github.com/mgonto/gontex.git ~/gontex-xcode-cloud
   cd ~/gontex-xcode-cloud/ios
   python3 scripts/personal-signing.py VTRRB2X9S3 --app-id com.gonto.gex --name Gontex
   sh ci_scripts/ci_post_clone.sh
   open HEXMobile.xcodeproj
   ```

2. In Xcode, open the Report navigator (⌘9), click **Cloud**, then **Get Started**.
3. **Select a Product**: the app with bundle identifier `com.gonto.gex` (not the Research
   one). If asked for a team, the one with ID `VTRRB2X9S3`. **Next**.
4. **Review Workflow**: click **Edit Workflow** and set:
   - **General**: Name `TestFlight External`. Tick **Restrict Editing** (Apple requires it
     for a build that can go to external testers).
   - **Environment**: Xcode Version **Latest Release** (27.3 in December 2026). The code
     needs Xcode 27's SDK, whatever `xcodeVersion` in `ios/project.yml` says. Tick **Clean**
     (required for external testers). Under **Environment Variables**, add `IOS_DISPLAY_NAME`
     with the value `Gontex`: without it the build is installed as "Hex".
   - **Start Conditions**: keep **Branch Changes** with Source Branch **Custom Branches** ›
     `dev`, and leave Files and Folders as it is. Delete a **Pull Request Changes** condition
     if there is one, or every pull request would reach the testers.
   - **Actions** › **Archive - iOS**: Platform **iOS**, Scheme **HEXMobile**, Deployment
     Preparation **TestFlight and App Store** (not "Internal Testing Only").
   - **Post-Actions** › **+** › **TestFlight External Testing**: Artifact **Archive - iOS**,
     then **+** under Groups › `External`.
   - **Save**.
5. **Next**, then **Grant Access** on "Grant Access to Your Source Code". A browser opens
   App Store Connect and then GitHub: sign in as `mgonto`, install the **Xcode Cloud** app
   on the `mgonto` account with **Only select repositories** › `mgonto/gontex`, and finish
   the steps. Back in Xcode the sheet shows access is granted: **Next**.
6. If a **Confirm Existing App** sheet appears, it must name Gontex Keyboard and
   `com.gonto.gex`: **Next**. Then **Complete**.
7. If TestFlight already lists a build of 9.0.0, first raise Xcode Cloud's count above its
   number ([Build numbers](#build-numbers)). Then choose `dev` and **Start Build**. (Later
   builds by hand: Control-click the workflow under Cloud › **Start Build**.)
8. Follow the build under Report navigator › **Cloud**, or App Store Connect › the app ›
   **Xcode Cloud** › **Builds**. A good one ends with 9.0.0 in TestFlight under `External`,
   "Waiting for Review" the first time.

If step 4 offers no TestFlight External Testing yet, finish the steps without it and add it
after the first build: Report navigator › Cloud › Control-click the app › **Manage
Workflows** › double-click the workflow.

To spend fewer hours, narrow the start condition: Files and Folders › **Custom Conditions** ›
**Start a Build** › **Any File** › the `ios` folder. Then a push that only changes
`scripts/audit-ios-privacy.*` or `.github/testflight/` starts nothing. `[ci skip]` in a
commit message skips that push.

### Build numbers

Xcode Cloud counts builds from 1, and TestFlight refuses a build number it has already seen
for 9.0.0, or one below the highest it has. So when builds were uploaded another way (Xcode's
Organizer, or the GitHub workflow below), set the count above them: App Store Connect › the
app › **Xcode Cloud** › **Settings** › **Build Number** › **Edit** beside Next Build Number.

### When a build fails

| Where | Message | Cause |
| --- | --- | --- |
| Post-clone script | `personal-signing: … expected …` | Upstream moved an identifier the rewrite looks for; `personal-signing.py` needs it. |
| Archive | no profiles for `com.gonto.gex…` | An App ID or the App Group is missing, or the group is not assigned to the app and the keyboard. |
| Archive | `AssertionError: Not the public app` | The workflow's product is not `com.gonto.gex`, so the rewrite named another app. |
| Archive | other `AssertionError` from `audit-ios-privacy.py` | The privacy gate: research code in the public app. |
| Archive | errors only Xcode Cloud has | Another Xcode than the code is written for: Environment › Xcode Version. |
| Upload | the build number is not higher, or is used | [Build numbers](#build-numbers). |
| TestFlight External Testing | the post-action fails, or the build stays out of `External` | Deployment Preparation is not TestFlight and App Store, Clean is off, or Test Information is incomplete. |
| Nothing starts on a push | | The start condition is not `dev`, or the Xcode Cloud app lost its access to the repository on GitHub. |

### Limits

- **25 compute hours a month** come with the membership and do not carry over; more is a
  paid plan (100 hours for $49.99 a month in December 2026). A clean build, which external
  testing requires, takes longer than a cached one.
- **Every push to `dev` builds**, whatever it changes, unless the start condition is narrowed
  as above. With Auto-cancel Builds on (the default), a newer push cancels a build still
  running.
- **The project is generated.** Apple's documentation warns that a project made by a tool may
  fail to set up or build in Xcode Cloud. Upstream's own Xcode Cloud builds this same
  generated project.
- **The notes are in U.S. English** (`WhatToTest.en-US.txt`).

## The GitHub workflow: by hand

For when Xcode Cloud cannot build (no hours left, an outage). **Run workflow** in the Actions
tab, or `gh workflow run testflight-external.yml -R mgonto/gontex --ref dev`; it runs from
`dev` only, one run at a time. A push starts nothing.

**After a run, raise Xcode Cloud's count** above the run's build number
([Build numbers](#build-numbers)), or Xcode Cloud's next upload is refused.

### What a run does

1. Checks the secrets and variables, and fails with the list of what is missing.
2. Selects the newest Xcode 27 on the runner, and downloads its Metal toolchain when the
   image lacks it.
3. Writes the fork's identity into the checkout (`personal-signing.py <team> --app-id
   <bundle id> --name <name>`), then prepares the project with
   `ios/ci_scripts/ci_post_clone.sh`. The Archive step checks the archived app has that name.
4. Asks App Store Connect for the app, checks the group is external, and picks the build number.
5. Archives the `HEXMobile` scheme (Release), signed automatically with the API key. The
   Release build runs the privacy gate; the workflow runs it once more on the archived app.
6. Makes a distribution certificate and App Store profiles for this run, exports the `.ipa`
   signed with them, and uploads it with `altool`.
7. Waits for Apple to process the build (up to 40 minutes), sets **What to Test** to the
   commit message, sends the build to Beta App Review when it needs it, and adds it to the group.
8. Revokes the certificates made on the runner, deletes this run's profiles and the key files.

**Version and build number.** The version is `MARKETING_VERSION` in `ios/project.yml` (9.0.0),
unless the `IOS_MARKETING_VERSION` variable names another. The build number is
`run number × 100 + attempt`, raised past the highest build already on App Store Connect
(Xcode Cloud's included) when that is higher. The app and both extensions get the same number.

**Runner.** `xcode-27`, GitHub's own Xcode 27 image on Apple silicon (macOS 27; Xcode 27.0
to 27.3 in December 2026), not upstream's Blacksmith runners, which a fork cannot use. The
code needs Xcode 27's SDK: `macos-26`, which is also what `macos-latest` means, stops at
Xcode 26.6, and the run of 18 December 2026 failed there at Archive, in
`HEXShared/StreamingAudioResampler.swift`. Standard runners are free for a public
repository, and GitHub may have none to give: a job no runner picks up is cancelled within
half an hour ("The job was not acquired by Runner of type hosted").

### Set up once

- **One registered device** on the team. Xcode signs the archive with a development profile,
  and Apple makes none for a team with no device.
- **API key**: Users and Access › Integrations › App Store Connect API › Team Keys, role
  **Admin** or **App Manager**. Note the Issuer ID (above the list) and the Key ID, and
  download the `.p8` (once only). Xcode makes the development certificate and its profiles
  with the key, and the workflow makes the distribution certificate and the App Store
  profiles with it, then uploads and makes the TestFlight calls. The key needs no access to
  the team's cloud-managed distribution certificate, which Apple gives Admin keys only. An
  Individual key has no issuer and does not work here.
- **Secrets** (Settings › Secrets and variables › Actions):

  | Secret | Value |
  | --- | --- |
  | `APP_STORE_CONNECT_ISSUER_ID` | the Issuer ID (a UUID) |
  | `APP_STORE_CONNECT_KEY_ID` | the Key ID |
  | `APP_STORE_CONNECT_API_KEY_P8` | the whole `.p8` file, `BEGIN`/`END` lines included |

  ```sh
  gh secret set APP_STORE_CONNECT_ISSUER_ID -R mgonto/gontex
  gh secret set APP_STORE_CONNECT_KEY_ID -R mgonto/gontex
  gh secret set APP_STORE_CONNECT_API_KEY_P8 -R mgonto/gontex < AuthKey_<KEY_ID>.p8
  ```

- **Variables**, all optional: `APPLE_TEAM_ID`, `IOS_BUNDLE_ID`, `IOS_DISPLAY_NAME` and
  `TESTFLIGHT_EXTERNAL_GROUP` (defaults above), `IOS_MARKETING_VERSION` (default:
  `ios/project.yml`'s), `IOS_XCODE_VERSION`
  (an exact Xcode on the runner, like `27.2`; default: the newest 27.x).

Xcode Cloud needs none of this; the key and the secrets stay for this workflow. The key is
only ever in the repository's secrets, which GitHub encrypts and shows to no one. The
repository is public, so nothing secret goes into a file, a commit message or a pull
request: git ignores `*.p8` and `.env`, and GitHub's secret scanning with push protection is
on for the fork.

### Signing

Every run makes what it signs with and removes it again. No certificate, provisioning
profile or `match` repository is stored anywhere: the three secrets are all there is to keep,
and revoking the key in App Store Connect cuts the workflow off.

- **Archive**: Xcode signs with the API key (`-allowProvisioningUpdates` and the
  `-authenticationKey…` flags), with a development certificate it creates on the runner.
- **Export**: `asc.py distribution-signing` makes an RSA key on the runner, asks App Store
  Connect for a distribution certificate of it and for one App Store profile per bundle
  identifier in the archive (the app and each extension), and writes export options for
  manual signing that name them. The step puts the certificate in a keychain of its own and
  the profiles where Xcode looks, and `xcodebuild -exportArchive` re-signs with them.
- **The last step**, which always runs, deletes those profiles and revokes that distribution
  certificate (`asc.py remove-distribution-signing`, from the list the Export step kept),
  and revokes the development certificate (matched by serial number, development
  certificates only). The runner is thrown away after the job and the keys with it, so
  otherwise both would pile up in the account, one per run. Builds already uploaded are not
  affected by revoking the certificate that signed them.

Xcode's own way to sign the export is the team's cloud-managed distribution certificate.
It takes an Admin key: the run of 18 December 2026 was refused it ("Cloud signing permission
error"). A team holds only a few distribution certificates at a time, and a run whose runner
dies before the last step leaves one behind, with profiles named `TestFlight workflow <run>
…`: revoke it under Certificates, Identifiers & Profiles.

The job uses no cache and no action but `actions/checkout`, and its helper
(`.github/testflight/asc.py`, tested by `test_asc.py`) needs only Python's standard library
and macOS's `openssl`, so nothing is installed while the key is in reach.

### When a run fails

| Step | Message | Cause |
| --- | --- | --- |
| (none ran) | The job was not acquired by Runner of type hosted | GitHub had no macOS runner. Run it again later. |
| Check the setup | "…is missing" | A secret is not set. |
| App Store Connect key… | refused the API key (401) | Key ID, Issuer ID and `.p8` do not belong together, or the key is revoked. |
| App Store Connect key… | no app with the bundle ID | No app record for `IOS_BUNDLE_ID`, or the key cannot see it. |
| App Store Connect key… | no group named / is an internal group | `TESTFLIGHT_EXTERNAL_GROUP` must be an external group's exact name. |
| Archive | no devices / no profiles for `com.gonto.gex…` | The team has no registered device, or an App ID or the App Group is missing. |
| Archive | Swift errors in code that builds on a Mac (a `@Sendable` closure, an `@escaping` parameter) | An Xcode older than 27: the runner, or `IOS_XCODE_VERSION`. |
| Archive | `cannot execute tool 'metal' due to missing Metal Toolchain` | The selected Xcode has no Metal toolchain: the Install the Metal toolchain step did not download it. |
| Archive | `AssertionError` from `audit-ios-privacy.py` | The privacy gate: research code in the public app, or an identifier it does not expect. |
| Export | did not make a distribution certificate | The key's role may not make certificates (use App Manager or Admin), or the team already holds as many distribution certificates as Apple allows: revoke one nobody uses. |
| Export | did not make an App Store profile for … | Apple's message says why: usually a capability or the App Group missing on that App ID. |
| Export | `0 valid identities found`, then no signing certificate "Apple Distribution" | The new certificate is not trusted on the runner: Apple's intermediate certificate is missing from the image. |
| Upload | `ERROR ITMS-…` | Apple refused the build; the message says why. |
| Give the build… | did not take build … for Beta App Review | Test Information is incomplete. |

A warning, not a failure: "another build of the app is in Beta App Review". Apple reviews one
build at a time, so the build is uploaded and in the group but not submitted. The next run
submits its own.

## Risks and limits

- **Beta App Review.** The first external build of a version is reviewed by Apple, often
  within a day. Later builds of the same version are usually approved at once, which is why
  the version stays 9.0.0. A new version starts a new review.
- **Every build reaches testers**, who are notified of each approved one. An external group
  holds at most 10,000 testers, and a build expires after 90 days.
- **Same app as an Xcode build.** A TestFlight install and a build run from Xcode with these
  identifiers are one app on an iPhone: each replaces the other.
- **The app and the keyboard must share the App Group**, and the app finds its keyboard by
  bundle identifier. Both come from `personal-signing.py`: if upstream adds an identifier that
  script does not know, Xcode Cloud's build fails at signing, and the GitHub workflow stops
  at "Hex's own identity is still in the project".
- **The bundle identifier must not contain "research"**: the privacy gate rejects the word in
  any string of the public app.
- **The GitHub workflow's key can make certificates and upload builds.** Anyone who can push
  a branch with a workflow can read repository secrets. To narrow that, keep the secrets in an environment that admits
  only `dev`.
- **Upstream merges** can conflict in the four upstream files this changes:
  `release-ios.yml` (its `if:`), `scripts/audit-ios-privacy.py` (`HEX_IOS_BUNDLE_ID`, Hex's
  identifiers by default), `ios/scripts/personal-signing.py` (`--app-id`, `--name`, the gate's
  app) and `ios/ci_scripts/ci_post_clone.sh` (the rewrite for another team). After a merge,
  read the next run's warnings for Settings instructions upstream reworded
  (`SETTINGS_PATHS`). Renaming the repository
  needs the GitHub workflow's `github.repository` guard changed, and Xcode Cloud's access
  given again.

## Upstream's other workflows

Upstream's workflows run in the fork as well. None can publish (they need Anomaly's AWS
role, release service, npm identity or Cloudflare account), but some waste runners or hang on
`blacksmith-6vcpu-macos-26`, a runner label no fork has: such a job waits up to 24 hours and
is then cancelled. Until 14 December 2026 none had run here; the first was hex-agent-policy,
on the pull request that added this page.

| Workflow | In the fork |
| --- | --- |
| Release (`release.yml`) | Every code push to `dev`: builds Linux and Windows for nothing, hangs on the Blacksmith macOS job, cannot sign or publish. Runs queue behind each other. |
| Test builds (`test-builds.yml`) | Every push to `dev`: Linux and Windows artifacts are built; the macOS job hangs on Blacksmith until the next push cancels the run. |
| Deploy (`deploy.yml`) | A push changing `site/**`: builds, then fails assuming Anomaly's AWS role. |
| Release TypeScript SDK (`release-typescript.yml`) | A push changing `sdk/**` with a pending changeset: fails opening its release pull request (Actions may not create pull requests here). Publishing to npm cannot work. |
| Compile (`compile.yml`) | Pull requests changing Rust: Linux and Windows compile; the macOS job hangs on Blacksmith. |
| Check macOS (`check-macos.yml`) | By hand only; hangs on Blacksmith. Check Linux and Check Windows work. |
| AUR key check (`aur-check.yml`) | By hand only; fails without Anomaly's AWS role. |
| Release Hex Mobile (`release-ios.yml`) | Skipped: guarded to `anomalyco/hex`. |
| hex-agent-policy, Windows installer | Work (the first passes at once on ordinary pull requests; the second is by hand). |

Disabling a workflow is a repository setting, not a change to its file, so it never conflicts
with upstream:

```sh
for workflow in release.yml test-builds.yml deploy.yml release-typescript.yml compile.yml; do
  gh workflow disable "$workflow" -R mgonto/gontex
done
```
