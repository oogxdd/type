# Native desktop releases

GPUI uses [Sparkle 2](https://sparkle-project.org/documentation/) on macOS,
with universal or Apple Silicon-only DMGs, Developer ID signing,
notarization, Ed25519 archive signatures and a signed appcast. Requires macOS 12+.
The release path never falls back to shipping an unsigned artifact.

Settings → Updates provides manual checks and a device-local automatic-check
toggle. Automatic checks are enabled in configured release builds; installation
requires confirmation. Sparkle handles download, signature validation, app
replacement and relaunch. Before a check or relaunch, the shell flushes notes;
save conflicts, recordings and unfinished operations postpone relaunch. Resolve
the problem and use Check for updates again to resume. GPUI's normal quit hook
also preserves drafts if termination cannot be cancelled.

Dev bundles and standalone binaries never start Sparkle. A plain
`npm run desktop:release` still creates an unsigned local `.app` without an
updater; use the packaging command or CI for distribution. Nothing is published
by a local build.

## Agent execution path

Use this sequence for a requested release; the dated release reports below are
examples, not a substitute for checking the current machine and repository.

1. Inspect the live feed/latest native tag, `origin/main..HEAD`, working tree and
   existing candidate runs. Establish the exact source being shipped, honoring
   the user's existing scope/publication authorization. Prepare release work in
   a clean persistent worktree under `.worktrees/`; never use a temporary worktree.
2. **Choose build route and architecture before tagging.** CI currently builds
   universal; local packaging supports universal or `--architecture arm64`.
   Match the committed notes to the actual artifact. Finish local preflight
   (including existing API-key recovery below) before choosing CI merely because
   a password profile is missing. Keep one candidate producer: if CI is already
   running, restoring local credentials does not require a competing local build.
3. Check real login-session signing access, notarization and the existing
   production Sparkle key. Use `release_local.py --check` with the selected
   architecture. If credentials appear absent, follow the inventory in
   **Agent preflight** below before requesting new credentials. Never infer
   absence from sandbox-only Keychain results.
4. Check `df -h` and the existing Cargo cache before building. Leave room for
   compiler outputs, app, archive, DMG and a second app copy for smoke testing.
   A warm debug cache does not make a release build warm. Preserve release caches;
   remove only identified disposable generated artifacts if space is needed.
5. Bump `apps/gpui/Cargo.toml` and its Cargo.lock entry, write accurate release
   notes, commit the source to main and complete required checks. The local
   wrapper and CI candidate workflow run GPUI/core/release-script checks
   themselves; there is no implemented skip-checks option. Do not add extra
   repeated checks once those pass without a new change or unresolved failure.
6. Build exactly one signed/notarized candidate. For a local release, finish
   packaging before pushing its tag and follow **Upload to GitHub without a
   duplicate CI build**. For CI, the immutable tag starts the candidate workflow.
   Missing local credentials alone do not justify racing both producers. Do not
   cancel an active job the user explicitly asked to retain.
7. Download and verify the actual candidate, including inner app, rather than
   substituting a previously built local app. Validate provenance/checksum,
   Sparkle signatures, Developer ID, app/DMG staples, Gatekeeper and architecture;
   test Unicode/save/quit/reopen with a fresh synthetic profile. See **Test and
   promote**. Close only the synthetic process and detach its DMG afterward.
8. Promote using `gpui-promote.yml` and verify completion, not just dispatch.
   Verify both the downloaded and public-URL signed live feed, version/enclosure
   and rollout interval. Preserve legacy Tauri Latest. Document the source,
   candidate/promotion run IDs, checks and manual-review limits. Do not restart
   the user's production app just to publish an update.

## Apple Silicon local candidates

For an M-series-only release, pass `--architecture arm64` to
`desktop:release:local` (or `release.py`). The app executable contains only
arm64; the pinned Sparkle framework retains its upstream architecture slices.
Upload `Type-VERSION-arm64.dmg`, `appcast.xml` and `release.json`. Promotion
reads the architecture from provenance and verifies the signed feed requires
`arm64` hardware, using Sparkle's
[hardware requirement](https://sparkle-project.org/documentation/publishing/#minimum-system-version-requirements).
The local preflight requires only the selected Rust targets. The default
remains universal for CI and earlier releases.

## Install the first native version

[Type 0.4.14 universal DMG](https://github.com/oogxdd/type/releases/download/gpui-v0.4.14/Type-0.4.14-universal.dmg)
is published, signed and notarized for Apple Silicon and Intel Macs (macOS 12+). Quit Type normally, open the DMG and drag
`Type.app` to Applications. Launch that installed app. This first installation
is manual when coming from `Type GPUI Dev` or the previous Tauri shell.
The Dev bundle has no updater, and Tauri does not install native GPUI releases.

To keep the old Tauri installation, install the signed native bundle as
`/Applications/Type GPUI.app` instead, leaving `/Applications/Type.app` intact.
Renaming the outer `.app` folder does not alter its signed contents. Launch the
GPUI app by that exact path; its Sparkle updater updates the running host bundle.
This is the maintainer's installation on 2026-10-01. GPUI Dev was closed
normally and retained as a hidden backup; legacy Type 0.8.1 was left unchanged.

After installing the signed native build, use **Settings → Updates → Check for
updates** for subsequent GPUI releases. The production feed is already live;
0.4.15 (2026-11-28) is its current version, Apple Silicon only, with immediate
availability; Intel installations remain on 0.4.14 universal.
An existing native GPUI installation can update through that feed. Automatic
checks are available; installation requires confirmation.

Release execution and verification are recorded in
[GPUI migration status](GPUI_MIGRATION_STATUS.md). The real isolated Sparkle
0.0.1 → 0.0.2 replacement/relaunch test passed with exact Unicode text preserved.
The published 0.4.14 universal app/DMG and live feed passed signature, notarization,
Gatekeeper, checksum and both-architecture inspection. Signed app launch, Unicode
editing/save, normal quit and reopen passed on an Apple Silicon Mac with a
synthetic profile. UI/feel, production updater installation and physical Intel
execution remain for user review. The completed
[0.4.14 handoff](HANDOFF_GPUI_0.4.14.md) records artifacts, checks and CI runs.

## One-time configuration

The public GitHub repository is `oogxdd/type`. The native feed lives at
`https://github.com/oogxdd/type/releases/download/gpui-updates/appcast.xml`,
independent of GitHub's latest release and the old Tauri `latest.json`.
Do not change the feed URL or signing key casually after shipping.

Repository secrets already configured (names checked on 2026-10-01):

| Secret | Purpose |
| --- | --- |
| `APPLE_CERTIFICATE` | Base64 Developer ID Application `.p12` |
| `APPLE_CERTIFICATE_PASSWORD` | Password for the `.p12` |
| `APPLE_SIGNING_IDENTITY` | Full `Developer ID Application: … (TEAMID)` identity |
| `APPLE_ID`, `APPLE_PASSWORD`, `APPLE_TEAM_ID` | Apple ID, app-specific password and team for notarization |

Developer ID signing and Apple notarization succeeded for GPUI 0.4.6 and
the isolated updater fixtures on 2026-10-01.
On 2026-10-01, `SPARKLE_PRIVATE_KEY` and the repository variable
`SPARKLE_PUBLIC_KEY` were configured using a dedicated `type-gpui` key in the
maintainer's macOS Keychain. Environments `gpui-release` and `gpui-production`
restrict deployment sources to `gpui-v*` tags and the `main` branch respectively.
Never reuse the Tauri updater key or put the private key
in this repository, a bundle, release assets or the synced notes root.

Generate the key once on your Mac using the pinned distribution:

```sh
python3 apps/gpui/scripts/sparkle.py /private/tmp/type-sparkle
/private/tmp/type-sparkle/bin/generate_keys --account type-gpui
/private/tmp/type-sparkle/bin/generate_keys --account type-gpui -p
```

The first command verifies the upstream archive's pinned SHA-256. Sparkle's
`generate_keys` stores the private key in macOS Keychain and prints the public
key. Put that public key in the repository variable. Export the private key
with `generate_keys --account type-gpui -x /path/to/private-key-file`, pass the
file directly to `gh secret set SPARKLE_PRIVATE_KEY --repo oogxdd/type < /path/to/private-key-file`,
then remove the exported file. Keep a secure backup of the signing key.

Configure GitHub environments `gpui-release` and `gpui-production` to restrict
who can build and promote releases. If a production reviewer is configured,
GitHub waits for their approval before promotion. Repository secrets are used
by both workflows; no credential values are exposed to app settings.

## Build a candidate

1. Update `apps/gpui/Cargo.toml` and its Cargo.lock package entry to the same
   numeric `major.minor.patch` version. Each native release must increase it.
2. Write `docs/releases/gpui-vVERSION.md`; the draft uses these notes and embeds
   them in the signed feed. Commit changes to `main` through the normal project
   process and let CI pass.
3. Push the immutable `gpui-vVERSION` tag on that commit. The **GPUI release
   candidate** workflow validates ancestry/version, runs functional checks,
   builds both architectures, bundles Sparkle 2.10.0, signs inside out,
   notarizes/staples the app and DMG, signs the feed and creates a **draft**.
   Manual dispatch accepts an existing tag for a build that failed before
   creating a draft. Existing candidate assets are never overwritten.

Artifacts: `Type-VERSION-universal.dmg`, `appcast.xml`, `release.json`.
The manifest records commit, DMG checksum and the previous feed checksum.
The initial `gpui-v0.4.5` tag remains immutable. Its candidate run passed
functional checks but stopped before building due to a macOS Bash empty-array
error; no draft or update was published. Version 0.4.6 contains that packaging
correction and the current-line typing highlight fix.

## Isolated replacement/relaunch test

Before the first production promotion, run **Isolated Sparkle update smoke
fixtures** (`gpui-updater-smoke.yml`) manually from `main`. It builds universal
0.0.1 and 0.0.2 Cocoa fixtures, signs/notarizes/staples both, and publishes a
clearly labelled **TEST ONLY prerelease**, marked `latest=false`, under a unique
`gpui-smoke-RUN_ID` tag. The fixtures use the production updater bridge with
only its bundle-identity guard changed. They have their own disposable signing
key and public HTTPS feed; the production Sparkle key/feed are never used.
The temporary CI Keychain is deleted after the job.

Download `Type-Updater-Smoke-0.0.1.zip`, extract into a private temporary
installation folder and verify the extracted app with `codesign --verify
--deep --strict`, `xcrun stapler validate` and `spctl --assess --type execute`.
Launch that exact fixture, type synthetic Unicode text, then use **Check for
updates** and confirm installation. Verify the relaunched title is 0.0.2,
the typed text survived, and `/private/tmp/type-gpui-updater-smoke-data/launches.txt`
records 0.0.1 then 0.0.2. Inspect its Info.plist version/signature/staple again.
Fixtures access only that fixed synthetic-data directory and do not link
`type-core` or open any Type notes.

This tests Sparkle archive verification, extraction, replacement and relaunch.
Separately install the actual draft candidate with an explicit isolated
`--data-dir`, and check editing, save, quit and manual reopen. Do not test its
automatic relaunch with CLI data-directory overrides: Sparkle may restart it
without those arguments. A production-note launch is not an isolated smoke test.
Intel execution still needs a real Intel Mac; a universal binary alone does
not establish that runtime check.

## Alternative: build locally and upload the artifacts yourself

This uses the same signing, notarization, native feed and promotion checks as
CI. GitHub does not rebuild an uploaded local candidate. A plain
`npm run desktop:release` is not sufficient for distribution.

### One command for the local path

```sh
npm run desktop:release:local -- --check --architecture universal
# One-time interactive setup in the user's Terminal, if credentials are missing:
npm run desktop:release:local -- --setup --apple-id YOUR_APPLE_ID_EMAIL
# After committing the new version and release notes:
npm run desktop:release:local -- VERSION --architecture universal --target-dir /absolute/path/to/existing/cargo/cache
```

The local wrapper detects the Developer ID identity and team, validates an
existing notarization Keychain profile or reads the named Apple credential
items, checks GitHub authentication/the selected Rust targets, and compares the local
Sparkle public key with the production repository variable. It runs functional
checks, retains the current signed feed, exports the dedicated Sparkle key only
to a private temporary directory, and builds the candidate. It publishes nothing;
upload and promotion follow the steps below. `--output` selects a fresh artifact
directory; `CARGO_TARGET_DIR` is also respected.

`--setup` uses Apple's interactive `notarytool store-credentials` prompt; the
password is typed locally, validated by Apple, and stored in Keychain. A saved
profile avoids exporting Apple passwords during later builds. An existing
App Store Connect API key can also be stored in the same profile using
`xcrun notarytool store-credentials type-gpui-notary --key /path/to/AuthKey_KEYID.p8 --key-id KEYID --issuer ISSUER_ID`;
team API keys need their issuer ID. Never copy credential values into a commit
or chat.

On 2026-11-09 the named Apple ID/password items and the saved notarization
profile were absent, but the existing team App Store Connect key documented in
[`apps/mobile/LOCAL_TESTFLIGHT.md`](../apps/mobile/LOCAL_TESTFLIGHT.md) was
available at its documented local path. Its `notarytool history --key …
--key-id … --issuer …` check succeeded for the desktop release team, and
`notarytool store-credentials type-gpui-notary` with the same API-key options
restored the local profile. If the password profile disappears, check this
existing API-key route before asking the maintainer to enter credentials or
falling back to CI. Check key availability without printing the key contents;
validate the restored profile with
`xcrun notarytool history --keychain-profile type-gpui-notary --output-format json`. `APPLE_NOTARIZATION_PROFILE` selects a different existing profile.

On 2026-11-28 the `type-gpui-notary` profile was missing again. The agent was
not permitted to read the API key itself; the maintainer ran the
`notarytool store-credentials type-gpui-notary --key … --key-id … --issuer …`
command above in their own session, and the profile then validated. If this
repeats, hand the maintainer that one command instead of new credentials.

### Prepare the Mac once

- Install Xcode command-line tools and the pinned Rust toolchain from
  `rust-toolchain.toml`; use Python 3.12 or later.
- Import the **Developer ID Application** certificate and its private key into
  macOS Keychain. `security find-identity -v -p codesigning` must show it.
  An Apple Development or Apple Distribution identity is not a substitute.
- Run `gh auth login` for `oogxdd/type` and install both build targets:

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
```

GitHub secrets cannot be downloaded back to this Mac. Local notarization can
be configured once and reused for later releases. Sign in to
[Apple Account](https://account.apple.com/) with the Developer account, open
**Sign-In and Security → App-Specific Passwords**, and generate a password for
Type notarization (or use an existing one you have securely retained). The normal
Apple Account password is not the notarization password. Enter the Apple ID
email and app-specific password into the following local Keychain prompts;
do not send the password in chat or put it in shell history:


```sh
security add-generic-password -U -a "$USER" -s type-apple-id -w
security add-generic-password -U -a "$USER" -s type-apple-app-password -w
```

The dedicated Sparkle private key created during setup is already in this Mac's
Keychain under account `type-gpui`. Do not generate a replacement signing key
for each release. On a new Mac, securely restore the existing key first.

### Agent preflight for a requested local release

Read this section before pushing a `gpui-v*` tag. A tag starts the CI candidate
build; complete local packaging first to avoid duplicate builds. If the user
asks for a local release, check all existing credential routes below before
concluding that setup is needed or choosing CI. If none works, offer the local
interactive setup; explain what is missing and let the user enter credentials
in their Terminal. Do not generate a new Sparkle key or replace an existing release.

Check signing and Keychain access in the actual macOS user session. The Codex
sandbox can report zero signing identities even when the login Keychain has
one; retry through the normal approval mechanism before concluding that the
certificate or credentials are absent. Never dump Keychain contents or print
credential values.

Check notarization credentials in this order:

1. Validate an existing `APPLE_NOTARIZATION_PROFILE` or `type-gpui-notary` with
   `xcrun notarytool history --keychain-profile PROFILE --output-format json`.
   Explicitly select the login Keychain if default-search behavior is uncertain.
2. If the profile is missing/unusable, inspect the documented App Store Connect
   API-key path and nonsecret key/issuer identifiers in
   [mobile local TestFlight instructions](../apps/mobile/LOCAL_TESTFLIGHT.md).
   The release wrapper does **not** auto-discover that key. Check file existence,
   then validate it with the command below. A missing password profile is not
   evidence that all local Apple credentials are absent.
3. If that existing key works, store it as the notarization profile and validate
   history through the profile again. This uses the existing secret; no new
   password, key rotation or private-key output is necessary.
4. Otherwise check existing environment credentials and the named
   `type-apple-id` / `type-apple-app-password` services, reporting availability
   only. Offer interactive Apple ID/app-specific-password setup only after the
   existing profile/API-key routes have been checked.

For an existing **team** API key (use the documented path/identifiers):

```sh
xcrun notarytool history --key /absolute/path/to/AuthKey_KEYID.p8 \
  --key-id KEYID --issuer ISSUER_ID --output-format json
xcrun notarytool store-credentials type-gpui-notary \
  --key /absolute/path/to/AuthKey_KEYID.p8 --key-id KEYID --issuer ISSUER_ID
xcrun notarytool history --keychain-profile type-gpui-notary --output-format json
```

Do not overwrite a working profile unnecessarily. An Individual API Key uses
Apple's documented options without an issuer; the known local Type key is a
team key. The following legacy password/Sparkle inventory reports only
availability; it does not replace the API-key/profile checks above:

```sh
security find-identity -v -p codesigning
python3 apps/gpui/scripts/sparkle.py /private/tmp/type-sparkle
python3 - <<'CHECK'
import os
import subprocess

for variable, service in (
    ("APPLE_ID", "type-apple-id"),
    ("APPLE_PASSWORD", "type-apple-app-password"),
):
    result = subprocess.run(
        ["security", "find-generic-password", "-s", service, "-w"],
        capture_output=True,
    )
    available = bool(os.environ.get(variable)) or (
        result.returncode == 0 and bool(result.stdout.strip())
    )
    print(f"{variable}: {'available' if available else 'missing'}")
result = subprocess.run(
    ["/private/tmp/type-sparkle/bin/generate_keys", "--account", "type-gpui", "-p"],
    capture_output=True,
)
print("Sparkle key: " + (
    "available" if result.returncode == 0 and result.stdout.strip() else "missing"
))
CHECK
```

Also check `gh auth status` and `rustup target list --installed`; universal
needs both macOS targets, while arm64 packaging needs only aarch64. Environment credentials can be used instead of
these named Keychain items. A pre-existing notarytool profile may also be useful,
and `release.py` now accepts `APPLE_NOTARIZATION_PROFILE` directly. Without
that option it still requires `APPLE_ID`, `APPLE_PASSWORD` and `APPLE_TEAM_ID`
and creates its own `type-gpui-notary` profile, preserving the CI path. See [Apple's notarization credential documentation](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

On 2026-10-02 this Mac had the Developer ID identity and the `type-gpui`
Sparkle key, but neither Apple credential in the environment/named Keychain
items nor a usable `type-gpui-notary` profile. GPUI 0.4.8 initially used CI.
This is a dated observation, not a reason to skip preflight on the next release. Later in the same session the
user supplied the app-specific password, Apple validated it, and the existing
`type-gpui-notary` Keychain profile was configured successfully. The new local
wrapper's `--check` then passed for Developer ID, notarization, production Sparkle
key, GitHub and both macOS Rust targets. The local path is now configured for later releases; 0.4.8 was subsequently
completed locally after the CI upload stalled.

Use a clean dedicated worktree so unrelated local changes stay intact. Run
`cargo test --locked -p type-gpui -- --test-threads=1`,
`cargo test --locked -p type-core --lib`, and
`python3 -m unittest discover -s apps/gpui/scripts -p 'test_*.py'` before packaging.
Reuse an existing `CARGO_TARGET_DIR` when available, and keep it consistent
through tests and packaging. Both architecture-specific release caches must be
warm for a fast universal build; a warm debug cache alone is insufficient.

### Build a candidate

Start from a clean, committed checkout of `main`, after its checks pass. Update
the GPUI version and release notes as described above. The committed version
must match `VERSION`; the output directory must be fresh.

```sh
VERSION=0.4.6  # replace with the new committed GPUI version
python3 apps/gpui/scripts/sparkle.py /private/tmp/type-sparkle

export APPLE_SIGNING_IDENTITY='Developer ID Application: Maxim Ignatev (Y377P5XKGJ)'
export APPLE_TEAM_ID=Y377P5XKGJ
export APPLE_ID="$(security find-generic-password -s type-apple-id -w)"
export APPLE_PASSWORD="$(security find-generic-password -s type-apple-app-password -w)"
export SPARKLE_PUBLIC_KEY="$(/private/tmp/type-sparkle/bin/generate_keys --account type-gpui -p)"

# Export only to a private temporary directory; remove it on exit.
(
  set -eu
  key_export_dir="$(mktemp -d /private/tmp/type-sparkle-key.XXXXXX)"
  trap 'rm -rf "$key_export_dir"; unset SPARKLE_PRIVATE_KEY' EXIT
  /private/tmp/type-sparkle/bin/generate_keys --account type-gpui -x "$key_export_dir/key"
  chmod 600 "$key_export_dir/key"
  export SPARKLE_PRIVATE_KEY="$(cat "$key_export_dir/key")"

  set -- --version "$VERSION" --repository oogxdd/type \
    --output "/private/tmp/type-release-$VERSION" \
    --sparkle-dir /private/tmp/type-sparkle \
    --notes "docs/releases/gpui-v$VERSION.md"
  if gh release view gpui-updates --repo oogxdd/type >/dev/null 2>&1; then
    gh release download gpui-updates --repo oogxdd/type --pattern appcast.xml --dir "$key_export_dir"
    set -- "$@" --previous-feed "$key_export_dir/appcast.xml"
  fi

  npm run desktop:release:package -- "$@"
)
unset APPLE_ID APPLE_PASSWORD
```

Use Bash or Zsh for this snippet. Positional arguments also work with the
macOS system Bash when the first release has no previous feed. Do not enable
shell tracing (`set -x`) while working with credentials. The packaging command
builds both architectures, signs and notarizes the app/DMG, staples tickets and
generates the signed feed and provenance. It publishes nothing. Later candidates
must retain the current feed with `--previous-feed`; the snippet downloads it
and packaging verifies its signature before use.

Only these three files are uploaded, from `/private/tmp/type-release-VERSION/`:

| File | Purpose |
| --- | --- |
| `Type-VERSION-universal.dmg` | Signed/notarized installer and update payload |
| `appcast.xml` | Signed candidate feed, including retained prior releases |
| `release.json` | Version, source commit, bundle ID and artifact/baseline hashes |

### Upload to GitHub without a duplicate CI build

Do not push the tag until packaging succeeds. Temporarily disable only the
**GPUI release candidate** workflow so the tag does not start another build.
Ordinary CI and promotion remain enabled:

```sh
gh workflow disable gpui-release.yml --repo oogxdd/type
git tag "gpui-v$VERSION"
git push origin "gpui-v$VERSION"
```

Agents in auto mode may be refused `gh workflow disable`. 0.4.11–0.4.13 instead
pushed the tag and uploaded the draft in the same command: the duplicate
candidate run stops at its guard with "Release already exists; do not replace
candidate assets" and shows as failed. This relies on the draft existing before
that guard runs (about 30 seconds after the push for 0.4.13); a slower upload
would let the duplicate run build until release creation is refused.

In GitHub → Releases → **Draft a new release**, select that existing tag,
use title `Type VERSION`, copy `docs/releases/gpui-vVERSION.md`, and attach
exactly the three files above. **Save draft**, then re-enable the candidate
workflow immediately, including if the upload fails:

```sh
gh workflow enable gpui-release.yml --repo oogxdd/type
```

Alternatively, upload the same draft from the terminal:

```sh
gh release create "gpui-v$VERSION" \
  "/private/tmp/type-release-$VERSION/Type-$VERSION-universal.dmg" \
  "/private/tmp/type-release-$VERSION/appcast.xml" \
  "/private/tmp/type-release-$VERSION/release.json" \
  --repo oogxdd/type --verify-tag --draft --latest=false \
  --title "Type $VERSION" --notes-file "docs/releases/gpui-v$VERSION.md"
```

Do not upload a private key, certificate, credential file or development bundle.
Keep candidate assets immutable. If packaging changes, use a new version.
Test this draft and promote it through **GPUI promote or withdraw**, exactly as
with a CI-built candidate. Do not publish it directly or manually replace the
live `gpui-updates/appcast.xml`: the promotion workflow verifies the signatures,
notarization, DMG hash and unchanged feed baseline before publication.

## Test and promote

Verify the downloaded candidate's `release.json` (version, architecture, source
commit, bundle ID, DMG SHA-256 and previous-feed baseline). Verify DMG signature
and staple, mount it read-only, and verify the app inside with `codesign --verify
--deep --strict`, `stapler validate`, `spctl --assess --type execute`, plist and
`lipo` checks. Avoid a failed/partial app copy when local storage is low.

For manual Sparkle verification, the tool can use the existing Keychain account
without exporting a private key:

```sh
/path/to/sparkle/bin/sign_update --account type-gpui --verify /path/to/appcast.xml
/path/to/sparkle/bin/sign_update --account type-gpui --verify /path/to/Type-VERSION-universal.dmg ENCLOSURE_SIGNATURE
```

Read the archive signature from that version's enclosure in the verified XML.
These commands only verify; retain the normal packaging/promotion signing path.

Download the draft DMG using authenticated GitHub/`gh`. Test on an isolated
profile: installation, launch, Unicode editing/save, restart and any sync used.
For the first release also test the real Sparkle old→new replacement path with
two signed/notarized fixture builds and a separate HTTPS test feed/key. Do not
point a test build at the production feed or start two shells on the same notes
root. Headless tests cover the save barrier but cannot prove Gatekeeper,
installer authorization or a real relaunch.

After the candidate passes, manually run **GPUI promote or withdraw** from
`main`, select `promote` and its version. The workflow checks the signed feed,
DMG checksum/signature/notarization and unchanged baseline feed. A candidate
built before another promotion/withdrawal is rejected; build a new version
against the current feed. It publishes downloads first, then replaces the
signed native feed. A failure after publishing downloads can be retried while
the live feed is still unchanged; assets are not replaced.

Promotion starts the rollout clock at publication, not at build time. Default
interval `86400` delivers one of Sparkle's seven groups per day. Manual checks
offer the update immediately; they bypass phased rollout by Sparkle design.
Set interval `0` for immediate availability to everyone.
See [Sparkle phased rollouts](https://sparkle-project.org/documentation/publishing/#phased-group-rollouts).

`gpui-v*` installers and the `gpui-updates` feed are marked `latest=false` so
legacy Tauri clients keep their existing latest.json endpoint. The first GPUI
installation is manual; native updates only begin after that installation.
The old `desktop-v*` workflow remains explicitly labeled Legacy Tauri.

## Diagnose a stalled release; keep both build paths available

On 2026-10-02, CI candidate run `36945725452` was cancelled at the default
six-hour job limit. Functional checks took 17 minutes; both release architectures
finished by 00:57:45 UTC, and the app passed notarization/Gatekeeper by 00:58:29.
The DMG was created at 00:58:37, then `notarytool submit` produced no result before
06:23:41. Apple's submission history contained the accepted app ZIP but no DMG
submission from that run. This points to stalled submission/upload rather than
hours of compilation; the exact network cause was not established.

The local 0.4.8 candidate used the same immutable source commit `41d680c6`.
Its app and DMG were accepted by Apple, then signed Sparkle artifacts were
uploaded as a draft and promoted through workflow run `37019377691`. Both
architectures, nested app/installer signatures, staples, Gatekeeper, manifest
checksum and published feed/archive signatures were verified. The live feed
now includes 0.4.8, 0.4.7 and 0.4.6; legacy Latest remains `desktop-v0.8.1`.
Installer: https://github.com/oogxdd/type/releases/tag/gpui-v0.4.8.

Keep local packaging and CI on the same `release.py` and promotion checks.
The local Developer ID certificate, dedicated Sparkle key and validated
`type-gpui-notary` profile are available on the maintainer's Mac. Preserve both
Rust release caches (`aarch64-apple-darwin` and `x86_64-apple-darwin`); a debug
cache does not accelerate these builds. Keep the machine awake and the KINGSTON
volume connected while running locally. A codesign Keychain dialog requires
local confirmation; the app-specific Apple password is separate from the Mac
login password. Never launch a test against production notes.

### Monitoring an active GitHub build

Inspect per-step start/end timestamps and conclusions with `gh run view RUN_ID
--json status,conclusion,jobs`. The workflow's `updated_at` can remain at its
original start while later steps advance; it is not a runner heartbeat.

For a running job, REST job logs and direct step-log URLs may return 404;
`gh --log` is available after completion. The web live-log page requires an
authenticated browser. If that access is unavailable, state the limit: an
`in_progress` label and elapsed time alone prove neither progress nor a hang.
Do not repeatedly probe the same unavailable log endpoints.

The restored local notarization profile gives an independent progress signal:

```sh
xcrun notarytool history --keychain-profile type-gpui-notary --output-format json
```

Look for new app ZIP/DMG submissions and their statuses. Once a submission ID
exists, inspect it rather than uploading duplicates. No new Apple submission
only establishes that notarization has not been reached; it does not locate a
problem within compilation/signing.

For scale, 0.4.14's CI functional checks took 16m38s; the combined universal
build/sign/notarize step took about 20 minutes. Its local arm64 release compile
alone took 6m18s. These are measurements, not timeout or health thresholds.

### Required bounds and visible progress

The shared packaging script and CI workflow implement:

- A five-minute limit for uploading each notarization archive, using ordinary
  S3 upload (`--no-s3-acceleration`) rather than transfer acceleration.
- A printed submission ID immediately after upload, status polling every
  30 seconds and a twenty-minute processing deadline. Check Apple's service
  with the ID if processing continues after the client stops.
- A 90-minute candidate job limit and a 65-minute packaging-step limit in CI.
- `desktop:release:local` preflight/setup/build commands and support for an
  existing notarization profile.

These limits apply to both local packaging and future CI candidates. The
published 0.4.8 tag remains immutable and retains its original scripts; rerunning
that old tag does not pick up these safeguards. Seventeen release-script/native-
bridge tests passed locally. Monitor the build log to identify its actual phase;
do not describe an active job as healthy merely because it has not failed.
A missing submission ID is an upload problem to investigate, rather than a
reason to wait for the default six-hour job cancellation.

### Recovery commands

```sh
# GitHub status; live step output is available in the Actions web UI.
gh run view RUN_ID --repo oogxdd/type --json status,conclusion,jobs
# gh --log becomes available after the job finishes:
gh run view RUN_ID --repo oogxdd/type --log

# On the configured Mac, inspect uploads without exposing credentials:
xcrun notarytool history --keychain-profile type-gpui-notary --output-format json
xcrun notarytool info SUBMISSION_ID --keychain-profile type-gpui-notary --output-format json
xcrun notarytool log SUBMISSION_ID --keychain-profile type-gpui-notary /private/tmp/type-notary-log.json
```

If no submission ID is produced within five minutes, inspect history and
network/Apple availability; ordinary S3 upload is a recovery option. If an ID
exists, inspect its status rather than submitting duplicates. An accepted
submission can be stapled; an invalid one needs its log. A timed-out client does
not cancel Apple's processing. For local packaging failure, preserve the signed
bundle/DMG and logs; the warm Cargo cache avoids recompiling on a fresh-output
retry. Never replace published assets for the same version.

A failed CI build with no draft may be recovered by locally packaging the same
immutable tag, uploading exactly the three candidate files and using the normal
promotion workflow. Once one path creates the candidate, do not let another
upload competing assets. Local upload of an already-existing tag does not need
another tag push or a duplicate CI build. If packaging succeeded but only
promotion failed, retry promotion while its live-feed baseline remains valid.

## Faster releases while there is one user (ideas, not implemented)

Measured for 0.4.12 (2026-10-18, warm `target/`, arm64): local candidate
6m23s — functional tests ~2.5 min (1m18s + 29s compile, ~35s run), release
compile 1m13s, signing + app/DMG notarization + staple + feed ~2.5 min.
Promotion run `39160335108` took 28s. Most wall-clock time was the agent running
each step separately and waiting for permission approvals.

1. One command (e.g. `desktop:ship VERSION`): bump version, commit to `main`,
   build, tag, upload draft, promote with interval `0`. Release notes are
   written before. Biggest saving: no manual steps or repeated approvals.
2. Skip the wrapper's repeated functional tests when CI already passed on that
   exact commit (~2.5 min).
3. Skip DMG notarization (~1 min). Sparkle verifies the EdDSA archive
   signature and the app inside stays notarized and stapled; Gatekeeper
   should not need a notarized DMG for a Sparkle update. Unverified on a real
   update; a browser-downloaded first install would lose the clean Gatekeeper
   path.

Release compile and app notarization (~2 min together) stay while updates
are signed. Rejected: unsigned `desktop:release` bundles copied to
Applications (~1.5 min) — no Sparkle updater, and returning to signed
releases needs a manual install.

## Withdraw a problem release

Run **GPUI promote or withdraw**, select `withdraw` and the problematic version.
It verifies the live feed, removes only that item, re-signs and replaces the
feed. Existing installed versions are not downgraded, and a downloaded/queued
update may still complete. Publish a higher fixed version to repair affected
installs. Keep old release assets available for the retained feed items.

## Verification status

Local GPUI and release-script/native-bridge tests use synthetic profiles and
keys. Developer ID signing, notarization, remote promotion and the isolated
signed/notarized old→new replacement test have passed. GPUI 0.4.8 was locally
built and published on 2026-10-02; Intel runtime execution remains untested.

Mobile is unchanged: [mobile distribution](MOBILE_AD_HOC_GITHUB_ACTIONS.md).
Migration journal: [GPUI status](GPUI_MIGRATION_STATUS.md).
