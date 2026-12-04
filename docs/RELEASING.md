# Releasing IDTAP for macOS

A release is a **Developer ID signed, notarized and stapled** `IDTAP.app`, zipped and attached
to a **draft** GitHub release. Releases are cut on Jon's Mac with `scripts/release-macos.sh`.
The script never publishes anything: the draft is reviewed on GitHub and published by hand.

Signing team: **Chaparral Studios LLC, team ID `55XHFQJ4X3`** (Jon's choice, 2026-11-13).
Status (2026-11-13): both one-time steps are done on Jon's Mac. The Developer ID Application
certificate is installed (valid to 2027-12-13), and the `idtap-notary` profile is saved and
validated. No release has been cut yet.

Two one-time steps come first. Both are done by Jon on his own Mac. The script never sees a
password or a private key: the certificate lives in the login keychain, and notarytool keeps
its credentials there too. Nothing secret goes in this repository or in any workflow file.

## One-time setup

### Step 1: the Developer ID Application certificate

The keychain has an *Apple Development* and an *Apple Distribution* certificate. Neither can
sign an app for download outside the App Store. That needs a **Developer ID Application**
certificate. Only the team's Account Holder can create one (Apple also lets an Admin do it if
the Account Holder has allowed that in the developer account).

1. Open **Xcode → Settings…** (⌘,) → **Accounts**.
2. Select the Apple ID that belongs to the Chaparral Studios LLC team. Add it with **+** if it is
   not listed.
3. Select the team **Chaparral Studios LLC** and click **Manage Certificates…**.
4. Click **+** (bottom left) → **Developer ID Application**. Xcode creates the private key in
   your login keychain and installs the certificate.
5. Check it in Terminal:
   ```bash
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```
   You should see one line ending in `(55XHFQJ4X3)`.
6. Back it up. The private key exists only on this Mac, and losing it means revoking and
   reissuing. In **Keychain Access → login → My Certificates**, right-click
   *Developer ID Application: Chaparral Studios LLC (55XHFQJ4X3)* → **Export…** → `.p12`, set a
   password, and store the file and its password in 1Password. Then delete the exported file.

### Step 2: notarization credentials (a notarytool keychain profile)

Pick **one** of the two options. In both, `notarytool store-credentials` saves the credential in
the login keychain under a profile name; the script is given only that name. The script expects
the profile **`idtap-notary`** (override with `IDTAP_NOTARY_PROFILE=<name>`).

**Option A: app-specific password** (simplest)

1. Sign in at <https://account.apple.com> with the same Apple ID as in step 1. Go to
   **Sign-In and Security → App-Specific Passwords**, click **+**, and name it `notarytool`.
   Copy the password it shows.
2. In Terminal (replace the Apple ID; leave the password off the command line so it is not saved
   in your shell history, and paste it when notarytool asks):
   ```bash
   xcrun notarytool store-credentials idtap-notary \
       --apple-id "<your Apple ID email>" --team-id 55XHFQJ4X3
   ```
3. If you want a copy, keep the password in 1Password. It is not needed again: the keychain
   has it.

**Option B: App Store Connect API key** (doesn't depend on a personal Apple ID)

1. In <https://appstoreconnect.apple.com> → **Users and Access → Integrations → App Store Connect
   API → Team Keys**, click **+**, name the key `idtap-notary`, and give it the **Developer**
   role. Note the **Key ID** and the **Issuer ID** shown on that page.
2. Download `AuthKey_<KEYID>.p8`. It can be downloaded only once.
3. In Terminal:
   ```bash
   xcrun notarytool store-credentials idtap-notary \
       --key ~/Downloads/AuthKey_<KEYID>.p8 --key-id <KEYID> --issuer <ISSUER-ID>
   ```
4. Move the `.p8` into 1Password and delete it from Downloads. The keychain profile now holds
   the key.

**Check either option:**
```bash
xcrun notarytool history --keychain-profile idtap-notary
```
An empty history list (not an error) means the profile works.

## Cutting a release

1. Merge what you are releasing to `main`, pull, and make sure the working tree is clean.
2. Optional checks, about a minute each. Neither notarizes, uploads or publishes:
   ```bash
   scripts/release-macos.sh --check-build            # ad-hoc signed; needs no certificate
   scripts/release-macos.sh --check-build --signed   # Developer ID signed, not notarized
   ```
   `--signed` signs exactly as a release does and checks the signature (Developer ID,
   timestamp, hardened runtime). Gatekeeper still rejects the result as "Unnotarized
   Developer ID", which is expected.
3. Release (uses the `idtap-notary` profile unless `IDTAP_NOTARY_PROFILE` says otherwise):
   ```bash
   scripts/release-macos.sh v0.3.0
   ```
   The script:
   - refuses to run without a `Developer ID Application: … (55XHFQJ4X3)` identity, or with a
     notary profile that doesn't work;
   - refuses a dirty tree, a commit that is not on `origin/main`, or a version whose tag
     already exists (locally or on origin) or that already has a GitHub release;
   - builds Release with hardened runtime, the version from the tag, and the commit count as the
     build number;
   - signs Sparkle's helpers with the Developer ID (they ship ad-hoc signed) and verifies the
     signature (Developer ID, hardened runtime, secure timestamp, no `get-task-allow`);
   - notarizes with `notarytool submit --wait` and staples the ticket;
   - checks the result with `stapler validate` and `spctl -a -vv` (it must say
     `source=Notarized Developer ID`);
   - zips with `ditto -c -k --keepParent`, signs the zip for updates and writes `appcast.xml`
     (see Updates below);
   - creates a **draft** release `v0.3.0` with `IDTAP-macOS.zip` and `appcast.xml`, naming the
     commit, the idtap-contract version, the `X-IDTAP-Client` header and the zip's SHA-256.
4. Open <https://github.com/HAI-Res/idtap-swift/releases>, read the draft, and publish it.
   Publishing also offers the update to every installed copy from 0.4.0 on.

**The first release is the contract 0.3.0 build (PR #13).** It goes out only after the server
that accepts `X-IDTAP-Client: swift/0.3.0` is deployed. Today's production server answers
that header with a 403, so an earlier release could not save.

## Updates (from 0.4.0)

An installed copy updates itself through [Sparkle](https://sparkle-project.org). It checks once a
day and on **IDTAP ▸ Check for Updates…**, downloads the new zip, checks its signature, replaces
the app and restarts it. Unsaved changes are asked about first, as on any quit.

- **The feed** is `appcast.xml`, a file on the release. The app reads
  `https://github.com/HAI-Res/idtap-swift/releases/latest/download/appcast.xml`, so **publishing
  the draft is what sends the update out**. A draft is not "latest" and reaches nobody.
- **The signature.** Each zip is signed with an EdDSA key that is separate from the Developer ID.
  The public half is in the app (`SUPublicEDKey` in `Apps/project.yml`). The private half is in
  Jon's login keychain, made on 2026-12-04 with Sparkle's `generate_keys --account idtap`. The
  release script signs with it and refuses to go on if the keychain's key is not the app's.
- **Back the key up.** If it is lost, installed copies can never be updated again: they accept
  only zips signed with it, so everyone would have to install by hand once more. Export it to a
  temporary file (not the Desktop or Documents, which may sync to iCloud), put the file's contents
  in 1Password, and delete the file:
  ```bash
  f="$(mktemp)"
  .build-xcode/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account idtap -x "$f"
  pbcopy < "$f" && rm -P "$f"     # now paste into 1Password, then copy something else
  ```
  (any derived-data folder of the app has the tool; `scripts/install-app.sh` makes that one).
- **Every published release must carry `appcast.xml`.** GitHub's "latest" is the newest published
  release that is not a pre-release. If that release has no `appcast.xml`, installed copies get an
  error when they check. The release script always attaches one; do not publish a release made
  another way without it, and mark anything that is not a Mac release as a pre-release.
- **The feed address is fixed in the app.** A `SUFeedURL` in the app's preferences is ignored.
- **The interface** is the app's own (`Apps/IDTAP/Updates.swift`): alerts and one panel of plain
  text. Sparkle's windows have progress bars and a web view, and this app shows nothing that moves.
- **Build numbers** must go up from one release to the next, because that is what Sparkle
  compares. The build number is the commit count, so release from `main`.
- **Local builds do not update.** Only the release script sets `IDTAP_UPDATES=YES`
  (`IDTAPUpdates` in Info.plist). In any other build, Check for Updates… is greyed out.
- Versions before 0.4.0 have no updater: they are replaced by hand one last time.

### Testing an update end to end

Two check builds from two commits (so two build numbers), a feed on this Mac, and the older build
updating itself. A check build made with `IDTAP_UPDATES=YES` has the self-test switch built in (a
release never does): with `IDTAP_UPDATE_SELFTEST=1` in the environment the app checks at launch and
takes the first button of every update alert, and `IDTAP_UPDATE_FEED` names the feed.

```bash
IDTAP_UPDATES=YES scripts/release-macos.sh --check-build --signed   # at the older commit: the app to update
IDTAP_UPDATES=YES scripts/release-macos.sh --check-build --signed   # at the newer commit: its zip is the update
# in a folder with the newer zip as IDTAP-macOS.zip: sign it (sign_update --account idtap -p), write an
# appcast.xml like the release script's with url http://127.0.0.1:8123/IDTAP-macOS.zip, then
python3 -m http.server 8123 --bind 127.0.0.1 &
IDTAP_UPDATE_SELFTEST=1 IDTAP_UPDATE_FEED=http://127.0.0.1:8123/appcast.xml <copy of the older>/IDTAP.app/Contents/MacOS/IDTAP-macOS
```

The copy's `CFBundleVersion` is the newer build number afterwards, and it is running again.

## Who can download

The repository is public, so anyone can download a published release's `IDTAP-macOS.zip`, and
installed copies can read the feed without signing in.

## Not done (yet)

- **A GitHub Actions release job.** A macOS 27 / Xcode 27.2 runner exists, but only as a public
  preview (`runs-on: xcode-27`). This repository's macOS jobs were also cancelled on
  2026-11-13 because no runner picked them up. Signing in CI would also mean exporting the
  Developer ID private key and the notary credentials into GitHub secrets. Until that is
  decided, releases are cut locally.
- **iOS:** TestFlight later, as a separate piece of work.
