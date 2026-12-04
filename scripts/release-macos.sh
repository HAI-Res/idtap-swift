#!/bin/bash
# Cut a downloadable macOS release of IDTAP: a Developer ID signed, notarized, stapled
# IDTAP.app, zipped and attached to a DRAFT GitHub release with the update feed (appcast.xml) that
# installed copies read. Nothing is published: a person reviews the draft on GitHub and publishes
# it by hand, and that is also when installed copies are offered the update. See docs/RELEASING.md.
#
#   scripts/release-macos.sh v0.3.0
#   scripts/release-macos.sh --check-build           # no certificate needed: build + zip only
#   scripts/release-macos.sh --check-build --signed  # Developer ID signed, not notarized
#
# Environment:
#   IDTAP_NOTARY_PROFILE  the notarytool keychain profile, made once with `xcrun notarytool
#                         store-credentials` (RELEASING.md). Default `idtap-notary`. The script
#                         never sees a password: notarytool reads the keychain.
#   IDTAP_TEAM_ID         Apple team to sign as. Default 55XHFQJ4X3 (Chaparral Studios LLC,
#                         Jon's choice for now).
#   IDTAP_SIGN_IDENTITY   which "Developer ID Application: ... (TEAM)" identity to use when the
#                         keychain holds more than one: its name, or its SHA-1 hash as shown by
#                         `security find-identity -v -p codesigning`.
#
# --check-build builds the same Release configuration with hardened runtime, but signs it
# ad hoc, zips it to a scratch folder and stops. Its output is marked NOT FOR RELEASE and can't
# be uploaded by this script. It is for checking the build and the bundle without the certificate.
# Add --signed to sign with the Developer ID (and check that signature) the way a release does,
# still without notarizing, uploading or publishing anything.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
team="${IDTAP_TEAM_ID:-55XHFQJ4X3}"
check_only=0
signed_check=0
notary_profile="${IDTAP_NOTARY_PROFILE:-idtap-notary}"
version=""
for arg in "$@"; do
    case "$arg" in
        --check-build) check_only=1 ;;
        --signed) signed_check=1 ;;
        -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
        *)
            if [[ $arg =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then version="$arg"
            else echo "unknown argument: $arg (expected vX.Y.Z or --check-build)" >&2; exit 2; fi ;;
    esac
done

die() { echo "release-macos: $*" >&2; exit 1; }
[ "$signed_check" = 0 ] || [ "$check_only" = 1 ] || die "--signed goes with --check-build"
need() { command -v "$1" >/dev/null || die "needs $1 ($2)"; }

[ "$(uname)" = Darwin ] || die "macOS only"
need xcodegen "brew install xcodegen"
need xcodebuild "Xcode"
need ditto "macOS"

commit="$(git -C "$root" rev-parse HEAD)"
short="$(git -C "$root" rev-parse --short HEAD)"
contract="$(sed -n 's/.*static let contractVersion = "\([0-9.]*\)".*/\1/p' \
    "$root/Tests/IDTAPCoreTests/ContractConformanceTests.swift" | head -1)"
client_header="$(sed -n 's/.*static let clientHeader = "\([^"]*\)".*/\1/p' \
    "$root/Sources/IDTAPAPI/Transport.swift" | head -1)"
client_header="${client_header:-web}"   # before contract 0.3.0 the header was a literal "web"

# Developer ID signing: every release, and a --check-build --signed.
signed=0
if [ "$check_only" = 0 ] || [ "$signed_check" = 1 ]; then signed=1; fi

if [ "$check_only" = 0 ]; then
    [ -n "$version" ] || die "give the version to release, e.g. v0.3.0 (or --check-build)"
    need gh "brew install gh"
    gh auth status >/dev/null 2>&1 || die "gh is not signed in to GitHub (gh auth login); needed for the draft release"
    xcrun --find notarytool >/dev/null 2>&1 || die "needs notarytool (Xcode 13 or later)"
    xcrun --find stapler >/dev/null 2>&1 || die "needs stapler (Xcode)"
fi

if [ "$signed" = 1 ]; then
    # 1. Never ship unsigned: a Developer ID Application identity for the team must exist.
    # Each candidate as "SHA1<TAB>name". Signing goes by the SHA-1, so two certificates with
    # the same name (a renewed one beside an old one) can't be confused.
    candidates="$(security find-identity -v -p codesigning \
        | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "\(.*\)"$/\1	\2/p' | sort -u)"
    devid="$(printf '%s\n' "$candidates" | awk -F'\t' -v t="($team)" \
        'index($2, "Developer ID Application: ") == 1 && substr($2, length($2) - length(t) + 1) == t')"
    if [ -n "${IDTAP_SIGN_IDENTITY:-}" ]; then
        pick="$(printf '%s\n' "$devid" | awk -F'\t' -v w="$IDTAP_SIGN_IDENTITY" '$1 == w || $2 == w')"
        if [ -z "$pick" ]; then
            if printf '%s\n' "$candidates" | awk -F'\t' -v w="$IDTAP_SIGN_IDENTITY" '$1 == w || $2 == w' | grep -q .; then
                die "IDTAP_SIGN_IDENTITY must be a \"Developer ID Application: ... ($team)\" identity, not '$IDTAP_SIGN_IDENTITY'"
            fi
            die "IDTAP_SIGN_IDENTITY '$IDTAP_SIGN_IDENTITY' is not a valid Developer ID Application identity for $team in the keychain"
        fi
    else
        pick="$devid"
    fi
    count="$(printf '%s' "$pick" | grep -c . || true)"
    if [ "$count" = 0 ]; then
        die "no \"Developer ID Application: ... ($team)\" certificate in the keychain.
  Refusing to build a release that is not Developer ID signed. Create the certificate first:
  docs/RELEASING.md, step 1. (Found: $(printf '%s\n' "$candidates" | cut -f2 | paste -sd ';' -))"
    fi
    [ "$count" = 1 ] || die "several matching Developer ID identities for $team; set IDTAP_SIGN_IDENTITY to one SHA-1:
$pick"
    identity_hash="$(printf '%s' "$pick" | cut -f1)"
    identity="$(printf '%s' "$pick" | cut -f2)"
fi

if [ "$check_only" = 0 ]; then
    # 2. The notarization credentials, checked before a five-minute build.
    xcrun notarytool history --keychain-profile "$notary_profile" >/dev/null 2>&1 \
        || die "notarytool profile '$notary_profile' is missing or rejected (set IDTAP_NOTARY_PROFILE, or see docs/RELEASING.md, step 2)"

    # The key that signs the update for installed copies, checked here and not after the build and
    # the notary wait. (Whether it is the key in the app is checked once the app is built.)
    security find-generic-password -s "https://sparkle-project.org" -a "${IDTAP_SPARKLE_ACCOUNT:-idtap}" >/dev/null 2>&1 \
        || die "no Sparkle update key under the account '${IDTAP_SPARKLE_ACCOUNT:-idtap}' in the login keychain (docs/RELEASING.md, Updates)"
    # The build number is the commit count, and installed copies only take a higher one.
    [ "$(git -C "$root" rev-parse --is-shallow-repository)" = false ] \
        || die "this is a shallow clone, so the commit count (the build number) is wrong; release from a full clone"

    # 3. A release is built from a clean commit on main, so the notes name what was shipped.
    git -C "$root" diff --quiet HEAD -- || die "the working tree has uncommitted changes; commit or stash them first"
    [ -z "$(git -C "$root" ls-files --others --exclude-standard)" ] || die "untracked files in the working tree; commit or remove them first"
    # The tag must be new. `gh release create --target` applies only when it creates the tag,
    # so an existing tag on another commit would get this build attached to the wrong code.
    if git -C "$root" rev-parse -q --verify "refs/tags/$version" >/dev/null; then
        die "tag $version already exists locally"
    fi
    if git -C "$root" ls-remote --exit-code --tags origin "refs/tags/$version" >/dev/null 2>&1; then
        die "tag $version already exists on origin"
    fi
    if gh release view "$version" -R HAI-Res/idtap-swift >/dev/null 2>&1; then
        die "a release $version already exists on GitHub"
    fi
    git -C "$root" fetch -q origin main
    git -C "$root" merge-base --is-ancestor "$commit" origin/main \
        || die "commit $short is not on origin/main; release from main (merge and pull first)"
fi

marketing="${version#v}"
marketing="${marketing:-0.0.0}"
build_number="$(git -C "$root" rev-list --count HEAD)"
work="$(mktemp -d "${TMPDIR:-/tmp}/idtap-release.XXXXXX")"
echo "Building IDTAP $marketing ($build_number, $short; contract ${contract:-?}) in $work"

# uv goes inside the app (Resources/bin/uv), so "Set Up Models" needs nothing installed.
"$root/scripts/fetch-uv.sh" || die "could not fetch the pinned uv (scripts/fetch-uv.sh)"

# The vocal voice (HAI-Res/idtap-klatt, Rust) at the commit in KLATT_COMMIT.
"$root/scripts/build-klatt.sh" || die "could not build the Klatt voice (scripts/build-klatt.sh)"

# In-app updates (Sparkle) are on in a release, and in a check build only when asked for
# (IDTAP_UPDATES=YES), so a check build left on a Mac does not replace itself with the release.
# The self-test switch (Updates.swift) is built in only with such a check build, never in a release.
updates="${IDTAP_UPDATES:-NO}"
selftest="$updates"
if [ "$check_only" = 0 ]; then updates=YES; selftest=NO; fi

cd "$root/Apps"
xcodegen generate >/dev/null
sign_settings=(ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)
if [ "$signed" = 0 ]; then
    sign_settings+=(CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=-" DEVELOPMENT_TEAM=)
else
    sign_settings+=(CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$identity_hash" "DEVELOPMENT_TEAM=$team"
                    "OTHER_CODE_SIGN_FLAGS=--timestamp")
fi
log="$work/xcodebuild.log"
if ! xcodebuild -scheme IDTAP-macOS -configuration Release -derivedDataPath "$work/dd" \
        "MARKETING_VERSION=$marketing" "CURRENT_PROJECT_VERSION=$build_number" "IDTAP_UPDATES=$updates" "IDTAP_UPDATE_SELFTEST=$selftest" \
        "${sign_settings[@]}" build >"$log" 2>&1; then
    grep -E "error:" "$log" | sort -u | head -20
    die "build failed; full log: $log"
fi

# The bundle as users see it: IDTAP.app (the target is IDTAP-macOS). Renaming does not touch
# the signature or the notarization ticket, which are keyed on the code, not the folder name.
app="$work/IDTAP.app"
ditto "$work/dd/Build/Products/Release/IDTAP-macOS.app" "$app"

# Sparkle (in-app updates) ships its helpers ad-hoc signed, and Xcode signs only the framework
# around them. A notarized app may hold no code signed by anyone else, so sign the helpers with the
# Developer ID, inside out, then the framework and the app again (their seals cover what changed).
sparkle="$app/Contents/Frameworks/Sparkle.framework"
[ -d "$sparkle" ] || die "the app has no Sparkle.framework"
sparkle_code=("$sparkle/Versions/B/XPCServices/Installer.xpc" "$sparkle/Versions/B/XPCServices/Downloader.xpc"
              "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app")
if [ "$signed" = 1 ]; then
    for code in "${sparkle_code[@]}"; do
        [ -e "$code" ] || die "Sparkle has no ${code##*/} (a new layout? check the pinned version)"
        codesign --force --sign "$identity_hash" --options runtime --timestamp \
            --preserve-metadata=entitlements "$code" || die "could not sign Sparkle's ${code##*/}"
    done
    codesign --force --sign "$identity_hash" --options runtime --timestamp "$sparkle" \
        || die "could not sign Sparkle.framework"
    codesign --force --sign "$identity_hash" --options runtime --timestamp \
        --preserve-metadata=entitlements,requirements "$app" || die "could not sign the app again"
    for code in "${sparkle_code[@]}" "$sparkle"; do
        codesig="$(codesign -dvv "$code" 2>&1)"
        echo "$codesig" | grep -q "Authority=Developer ID Application: .*($team)" || die "Sparkle's ${code##*/} is not signed with the team's Developer ID"
        echo "$codesig" | grep -q "^Timestamp=" || die "Sparkle's ${code##*/} has no secure timestamp"
        echo "$codesig" | grep -q "flags=.*runtime" || die "Sparkle's ${code##*/} is not signed with the hardened runtime"
    done
fi
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Contents/Info.plist" 2>/dev/null || true; }
[ "$(plist IDTAPUpdates)" = "$updates" ] || die "Info.plist IDTAPUpdates is '$(plist IDTAPUpdates)', expected $updates"
[ -n "$(plist SUPublicEDKey)" ] || die "Info.plist has no SUPublicEDKey"
[ "$(plist IDTAPUpdateSelfTest)" = "$selftest" ] || die "Info.plist IDTAPUpdateSelfTest is '$(plist IDTAPUpdateSelfTest)', expected $selftest"
[ "$(plist CFBundleVersion)" = "$build_number" ] || die "the app's build number is $(plist CFBundleVersion), expected $build_number"

verify="$(codesign --verify --deep --strict --verbose=2 "$app" 2>&1)" \
    || { echo "$verify" >&2; die "codesign --verify --deep --strict failed"; }
echo "$verify" | tail -2
uv_in_app="$app/Contents/Resources/bin/uv"
[ -x "$uv_in_app" ] || die "the app has no Resources/bin/uv"
"$uv_in_app" --version >/dev/null || die "the bundled uv does not run"
uvsig="$(codesign -dvv "$uv_in_app" 2>&1)"
echo "$uvsig" | grep -q "flags=.*runtime" || die "the bundled uv is not signed with the hardened runtime"
if [ "$signed" = 1 ]; then
    echo "$uvsig" | grep -q "Authority=Developer ID Application: .*($team)" || die "the bundled uv is not signed with the team's Developer ID"
    echo "$uvsig" | grep -q "^Timestamp=" || die "the bundled uv's signature has no secure timestamp"
fi
sig="$(codesign -dvv "$app" 2>&1)"
echo "$sig" | grep -q "flags=.*runtime" || die "hardened runtime is not on in the signature"
if codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q "get-task-allow"; then
    die "the app carries com.apple.security.get-task-allow (a debug entitlement notarization rejects)"
fi
if [ "$signed" = 1 ]; then
    echo "$sig" | grep -q "Authority=Developer ID Application: .*($team)" || die "not signed with the team's Developer ID"
    echo "$sig" | grep -q "^Timestamp=" || die "the signature has no secure timestamp"
fi

zip="$work/IDTAP-macOS.zip"
if [ "$check_only" = 1 ]; then
    zip="$work/IDTAP-macOS-NOT-FOR-RELEASE.zip"
    ditto -c -k --keepParent "$app" "$zip"
    echo
    if [ "$signed" = 1 ]; then
        echo "Check build OK: Developer ID signed ($identity, $identity_hash), secure timestamp, hardened runtime, no debug entitlement."
        echo "NOT FOR RELEASE: not notarized, so Gatekeeper will still block it on other Macs."
    else
        echo "Check build OK: hardened runtime on, ad-hoc signed, no debug entitlement."
        echo "NOT FOR RELEASE: ad-hoc signed and not notarized; Gatekeeper will block it on other Macs."
    fi
    echo "  app: $app"
    echo "  zip: $zip ($(du -h "$zip" | cut -f1))"
    exit 0
fi

# 4. Notarize (the service needs a zip), wait, staple the ticket to the app, then zip it again.
ditto -c -k --keepParent "$app" "$work/notarize.zip"
echo "Submitting to the Apple notary service (usually a few minutes)..."
result="$(xcrun notarytool submit "$work/notarize.zip" --keychain-profile "$notary_profile" \
    --wait --output-format json)" || true
status="$(printf '%s' "$result" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))' 2>/dev/null || true)"
sub_id="$(printf '%s' "$result" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' 2>/dev/null || true)"
if [ "$status" != "Accepted" ]; then
    where="no log (the submission did not return an id)"
    if [ -n "$sub_id" ]; then
        if xcrun notarytool log "$sub_id" --keychain-profile "$notary_profile" "$work/notary-log.json" >/dev/null 2>&1; then
            where="log: $work/notary-log.json"
        else
            where="the log could not be fetched; try: xcrun notarytool log $sub_id --keychain-profile $notary_profile"
        fi
    fi
    die "notarization status '${status:-unknown}' (submission ${sub_id:-?}); $where"
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl -a -vv -t exec "$app" 2>&1 | tee "$work/spctl.txt"
grep -q "source=Notarized Developer ID" "$work/spctl.txt" || die "Gatekeeper does not accept the app as notarized Developer ID"
ditto -c -k --keepParent "$app" "$zip"
sha="$(shasum -a 256 "$zip" | cut -d' ' -f1)"

# 5. The update feed for copies of the app already installed: one item, this version, with the zip's
# EdDSA signature (the private key is in the login keychain, account "idtap"; RELEASING.md). The app
# reads it from releases/latest/download/appcast.xml, so the update goes out when the draft is published.
sparkle_account="${IDTAP_SPARKLE_ACCOUNT:-idtap}"
sign_update="$work/dd/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
[ -x "$sign_update" ] || die "Sparkle's sign_update is not at $sign_update"
ed_sig="$("$sign_update" --account "$sparkle_account" -p "$zip")" \
    || die "could not sign the zip for updates: no Sparkle key under the account '$sparkle_account' in the keychain (RELEASING.md)"
[ -n "$ed_sig" ] || die "sign_update returned no signature"
"$sign_update" --account "$sparkle_account" --verify "$zip" "$ed_sig" >/dev/null 2>&1 \
    || die "the update signature does not verify"
pub_key="$(plist SUPublicEDKey)"
key_now="$("$(dirname "$sign_update")/generate_keys" --account "$sparkle_account" -p 2>/dev/null || true)"
[ "$key_now" = "$pub_key" ] || die "the keychain's Sparkle key ($key_now) is not the one in the app ($pub_key); installed copies would refuse this update"
min_os="$(plist LSMinimumSystemVersion)"
appcast="$work/appcast.xml"
cat > "$appcast" <<FEED
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>IDTAP for macOS</title>
    <link>https://github.com/HAI-Res/idtap-swift/releases</link>
    <item>
      <title>IDTAP $marketing</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <link>https://github.com/HAI-Res/idtap-swift/releases/tag/$version</link>
      <sparkle:version>$build_number</sparkle:version>
      <sparkle:shortVersionString>$marketing</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${min_os:-15.0}</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/HAI-Res/idtap-swift/releases/download/$version/IDTAP-macOS.zip"
                 length="$(stat -f%z "$zip")" type="application/octet-stream"
                 sparkle:edSignature="$ed_sig"/>
    </item>
  </channel>
</rss>
FEED
xmllint --noout "$appcast" || die "the update feed is not valid XML"

# 6. A DRAFT release. Publishing it is a person's decision, made on GitHub.
notes="$work/notes.md"
cat > "$notes" <<EOF
IDTAP for macOS $marketing (build $build_number).

- Commit: \`$commit\`
- idtap-contract version: ${contract:-unknown}
- Sends \`X-IDTAP-Client: $client_header\` to swara.studio
- Requires macOS 15 or later. Developer ID signed (Chaparral Studios LLC, $team) and notarized by Apple.
- \`IDTAP-macOS.zip\` SHA-256: \`$sha\`

To install: download IDTAP-macOS.zip, open it, and drag IDTAP.app into Applications. From 0.4.0 on,
an installed copy updates itself (IDTAP > Check for Updates…); \`appcast.xml\` is the feed it reads.
EOF
gh release create "$version" "$zip" "$appcast" -R HAI-Res/idtap-swift --draft --target "$commit" \
    --title "IDTAP $marketing for macOS" --notes-file "$notes"
echo "Draft release $version created. Review and publish it on GitHub: https://github.com/HAI-Res/idtap-swift/releases"
