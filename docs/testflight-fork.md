# TestFlight builds of the fork

`mgonto/gontex` ships its own iPhone build. The **TestFlight external** workflow
(`.github/workflows/testflight-external.yml`) archives Hex for iPhone on a GitHub-hosted Mac,
uploads it to TestFlight on the fork's own Apple Developer team, and gives the build to one
**external** tester group. It never gives a build to an internal group. Upstream's
**Release Hex Mobile** (`release-ios.yml`: Xcode Cloud, Anomaly's team, Hex Internal) is
guarded to `anomalyco/hex` and does nothing here.

Not run yet: nothing in it could be exercised before the secrets existed, so the first run is
its first real test. [When a run fails](#when-a-run-fails) lists where it is most likely to stop.

## What a run does

It starts on a push to `dev` that changes `ios/**` (Markdown aside), `app/AppIcon.icon`,
`scripts/audit-ios-privacy.*`, the test fixtures under `tests/fixtures` that `ios/project.yml`
names, or the workflow and `.github/testflight/`. **Run workflow** in the Actions tab starts one by hand, from `dev` only.
One run at a time: a running one finishes, and of the pushes that land meanwhile only the
newest waits.

1. Checks the secrets and variables, and fails with the list of what is missing.
2. Selects the newest Xcode 26 on the runner.
3. Writes the fork's identity into the checkout (`ios/scripts/personal-signing.py <team>
   --app-id <bundle id>`), then prepares the project as Xcode Cloud does
   (`ios/ci_scripts/ci_post_clone.sh`: XcodeGen, the checked-in package pins, package resolution).
4. Asks App Store Connect for the app, checks the group is external, and picks the build number.
5. Archives the `HEXMobile` scheme (Release), signed automatically with the API key. The
   Release build runs the privacy gate (`scripts/audit-ios-privacy.sh`); the workflow runs it
   once more on the archived app.
6. Exports the `.ipa` for App Store Connect and uploads it with `altool`.
7. Waits for Apple to process the build (up to 40 minutes), sets **What to Test** to the
   commit message, sends the build to Beta App Review when it needs it, and adds it to the group.
8. Revokes the development certificate Xcode made on the runner, and deletes the key file.

**Version and build number.** The version is `MARKETING_VERSION` in `ios/project.yml` (9.0.0),
unless the `IOS_MARKETING_VERSION` variable names another. The build number is
`run number × 100 + attempt`, so a re-run gets a new one, raised past the highest build already
on App Store Connect when that is higher (builds uploaded from Xcode, or a renamed workflow).
The app and both extensions get the same number.

**Runner.** `macos-26`, GitHub's own macOS 26 runner on Apple silicon (in December 2026 also
what `macos-latest` means), not upstream's Blacksmith runners, which a fork cannot use. Its
image has every Xcode 26.x (26.0.1 to 26.6, default 26.6, which `ios/project.yml` is written
for); Xcode 27 is only on the separate `xcode-27` image. Standard runners are free for a
public repository.

## The fork's identity

| | Value | Variable |
| --- | --- | --- |
| Team | `VTRRB2X9S3` | `APPLE_TEAM_ID` |
| App | `com.gonto.gex`: **Gontex Keyboard**, [Apple ID 6846569854](https://appstoreconnect.apple.com/apps/6846569854/testflight/ios) | `IOS_BUNDLE_ID` |
| Keyboard extension | `com.gonto.gex.keyboard` | derived: `<IOS_BUNDLE_ID>.keyboard` |
| Widgets extension | `com.gonto.gex.widgets` | derived: `<IOS_BUNDLE_ID>.widgets` |
| App Group | `group.com.gonto.gex` | derived: `group.<IOS_BUNDLE_ID>` |
| External TestFlight group | `External` | `TESTFLIGHT_EXTERNAL_GROUP` |

The values are the workflow's defaults; a repository variable of that name replaces one.
`com.gonto.gex.research` and `com.gonto.gex.research.keyboard` are the research targets'
identifiers. The workflow never builds or ships those.

`personal-signing.py --app-id` rewrites, in the runner's checkout only: the team and every
bundle identifier in `ios/project.yml`, the keyboard's identifier the app looks for
(`KeyboardSetup`), the App Group in both entitlements files and `KeyboardBridge` (which is
also the Keychain group Remote transcription's key is kept in), and the URL scheme the
keyboard opens the app with (`hex-dictation-com-gonto-gex`). The widgets extension has no
entitlements and reads no App Group. Left as upstream's, and harmless: the widget kind, the
log subsystems, the `.hexwords` file type and two Darwin notification names.

**Send feedback is left out** of the fork's builds: `personal-signing.py` writes an empty
Bellhop key, so testers' reports never land in Hex's own Bellhop workspace.

## Set up once

### Apple

- **Apple Developer Program** membership (paid). TestFlight needs it.
- **Identifiers** (Certificates, Identifiers & Profiles): the three explicit App IDs above,
  and the App Group `group.com.gonto.gex`, enabled and assigned on the app's and the
  keyboard's App IDs. Xcode registers missing App IDs, but do not count on it for the group.
- **One registered device** on the team. Xcode signs the archive with a development profile,
  and Apple makes none for a team with no device.
- **App Store Connect app record** for `com.gonto.gex` (Gontex Keyboard, 6846569854).
- **TestFlight**: an external group named exactly `External`, and Test Information filled in
  (Beta App Description, Feedback Email, the review contact's name, phone and email, sign-in
  details or "not required"). Apple refuses a Beta App Review submission without it; the
  workflow warns when a field is empty. Export compliance needs no answer: `Info.plist`
  declares `ITSAppUsesNonExemptEncryption = false`.
- **API key**: Users and Access › Integrations › App Store Connect API › Team Keys, role
  **Admin**. Note the Issuer ID (above the list) and the Key ID, and download the `.p8`
  (once only). Admin because Xcode makes the development certificate and the profiles with
  it, and signs the upload with the team's cloud-managed distribution certificate, which
  Apple documents for Admin keys. App Manager covers the upload and the TestFlight calls and
  may be enough; that is untested. An Individual key has no issuer and does not work here.

### GitHub (`mgonto/gontex`)

- **Workflows are on** in the fork (Actions enabled, every action allowed, a read-only token
  by default), so nothing needs enabling. A fresh fork may instead show "Workflows aren't
  being run on this forked repository" in the Actions tab, with a button that turns them on.
  Being on, upstream's workflows run here too, and two of them start on every push to `dev`:
  see [Upstream's other workflows](#upstreams-other-workflows) before merging anything.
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

- **Variables**, all optional: `APPLE_TEAM_ID`, `IOS_BUNDLE_ID` and `TESTFLIGHT_EXTERNAL_GROUP`
  (defaults above), `IOS_MARKETING_VERSION` (default: `ios/project.yml`'s), `IOS_XCODE_VERSION`
  (an exact Xcode on the runner, like `26.5`; default: the newest 26.x).

Set the secrets before this lands on `dev`: the merge itself changes the workflow file, so it
starts the first run.

## Signing

Xcode signs everything itself, with the API key (`-allowProvisioningUpdates` and the
`-authenticationKey…` flags on both `xcodebuild archive` and `-exportArchive`). No
certificate, provisioning profile or `match` repository is stored anywhere: the three secrets
are all there is to keep, and revoking the key in App Store Connect cuts the workflow off.
The archive is signed with a development certificate Xcode creates on the runner; the export
re-signs with the team's cloud-managed distribution certificate, whose private key never
leaves Apple. The runner is thrown away after the job, so that development certificate's key
is lost with it: the last step revokes exactly that certificate (matched by serial number,
development certificates only), or they would pile up in the account, one per run.

The job uses no cache and no action but `actions/checkout`, and its helper
(`.github/testflight/asc.py`, tested by `test_asc.py`) needs only Python's standard library
and macOS's `openssl`, so nothing is installed while the key is in reach.

## When a run fails

| Step | Message | Cause |
| --- | --- | --- |
| Check the setup | "…is missing" | A secret is not set. |
| App Store Connect key… | refused the API key (401) | Key ID, Issuer ID and `.p8` do not belong together, or the key is revoked. |
| App Store Connect key… | no app with the bundle ID | No app record for `IOS_BUNDLE_ID`, or the key cannot see it. |
| App Store Connect key… | no group named / is an internal group | `TESTFLIGHT_EXTERNAL_GROUP` must be an external group's exact name. |
| Archive | no devices / no profiles for `com.gonto.gex…` | The team has no registered device, or an App ID or the App Group is missing. |
| Archive | `AssertionError` from `audit-ios-privacy.py` | The privacy gate: research code in the public app, or an identifier it does not expect. |
| Export | cloud signing permission error | The key's role cannot use the cloud-managed distribution certificate: use Admin. |
| Upload | `ERROR ITMS-…` | Apple refused the build; the message says why. |
| Give the build… | did not take build … for Beta App Review | Test Information is incomplete. |

A warning, not a failure: "another build of the app is in Beta App Review". Apple reviews one
build at a time, so the build is uploaded and in the group but not submitted. The next run
submits its own.

## Risks and limits

- **Beta App Review.** The first external build of a version is reviewed by Apple, often
  within a day. Later builds of the same version are usually approved at once, which is why
  the version stays 9.0.0. A new `IOS_MARKETING_VERSION` starts a new review.
- **Every qualifying push reaches testers**, who are notified of each approved build. An
  external group holds at most 10,000 testers, and a build expires after 90 days.
- **Same app as an Xcode build.** A TestFlight install and a build run from Xcode with these
  identifiers are one app on an iPhone: each replaces the other.
- **The app and the keyboard must share the App Group**, and the app finds its keyboard by
  bundle identifier. Both come from `personal-signing.py`: if upstream adds an identifier that
  script does not know, the workflow stops at "Hex's own identity is still in the project".
- **`IOS_BUNDLE_ID` must not contain "research"**: the privacy gate rejects the word in any
  string of the public app.
- **The key is an Admin key.** Anyone who can push a branch with a workflow can read
  repository secrets. To narrow that, keep the secrets in an environment that admits only `dev`.
- **Upstream merges** can conflict in the three upstream files this changes:
  `release-ios.yml` (its `if:`), `scripts/audit-ios-privacy.py` (`HEX_IOS_BUNDLE_ID`, Hex's
  identifiers by default) and `ios/scripts/personal-signing.py` (`--app-id`). Renaming the
  repository needs the workflow's `github.repository` guard changed.
- Scheduled workflows stop on a fork after 60 days without activity. This one is not scheduled.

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
