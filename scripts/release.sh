#!/bin/bash
# Builds a signed, notarized release and drafts it on GitHub.
#
#   scripts/release.sh            # version from MARKETING_VERSION in project.yml
#   scripts/release.sh --no-upload  # build, notarize and package only
#
# One-time setup on the release Mac:
#   - "Developer ID Application" certificate (with its private key) in the login keychain;
#   - notarization credentials saved as a keychain profile:
#       xcrun notarytool store-credentials metrotoken --key AuthKey_XXXX.p8 --key-id XXXX --issuer <issuer-id>
#   - XcodeGen, and the GitHub CLI signed in (for the upload).
#   - Sparkle's EdDSA private key in the login keychain (Sparkle's generate_keys; back it up with `generate_keys -x`).
# Outputs dist/Leftoken-<version>.dmg, .zip and appcast.xml (Sparkle feed for in-app updates); the GitHub release
# is created as a draft to publish by hand. Bump CURRENT_PROJECT_VERSION too: Sparkle compares build numbers.
set -euo pipefail

team_id="${LEFTOKEN_TEAM_ID:-337NH89797}"
identity="Developer ID Application"
# The profile keeps the app's former name (Metrotoken); it is only a keychain label.
profile="${LEFTOKEN_NOTARY_PROFILE:-metrotoken}"
repo="3tonua/leftoken"
upload=1
[[ "${1:-}" == "--no-upload" ]] && upload=0

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

version="$(sed -nE 's/^ *MARKETING_VERSION: *"?([^"]+)"?$/\1/p' project.yml)"
build="$(sed -nE 's/^ *CURRENT_PROJECT_VERSION: *"?([^"]+)"?$/\1/p' project.yml)"
tag="v$version"
[[ -n "$version" && -n "$build" ]] || { echo "Version not found in project.yml" >&2; exit 1; }

if [[ $upload == 1 ]]; then
    # gh may have several accounts signed in; use the repo owner's without switching the active one.
    if [[ -z "${GH_TOKEN:-}" ]] && token="$(gh auth token -u "${repo%%/*}" 2>/dev/null)"; then
        export GH_TOKEN="$token"
    fi
    [[ -z "$(git status --porcelain --untracked-files=no)" ]] || { echo "Commit your changes first." >&2; exit 1; }
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null || gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
        echo "$tag already exists; bump MARKETING_VERSION in project.yml." >&2
        exit 1
    fi
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
dist="$root/dist"
mkdir -p "$dist"
app="$work/export/Leftoken.app"
dmg="$dist/Leftoken-$version.dmg"
zip="$dist/Leftoken-$version.zip"
appcast="$dist/appcast.xml"

echo "==> Building Leftoken $version ($build)"
xcodegen generate --quiet
xcodebuild -project Leftoken.xcodeproj -scheme Leftoken -configuration Release \
    -derivedDataPath "$work/build" -archivePath "$work/Leftoken.xcarchive" -quiet \
    archive \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$team_id" \
    ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS="--timestamp"
mkdir -p "$work/export"
ditto "$work/Leftoken.xcarchive/Products/Applications/Leftoken.app" "$app"

# Xcode re-signs Sparkle.framework but not the helpers inside it; notarization needs them all signed with our
# Developer ID, a secure timestamp and the hardened runtime. Inside out, then the framework and the app again
# (Sparkle's documented recipe).
sparkle="$app/Contents/Frameworks/Sparkle.framework"
sign() { codesign --force --sign "$identity" --timestamp --options runtime "$@"; }
sign "$sparkle/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
sign "$sparkle/Versions/B/Autoupdate"
sign "$sparkle/Versions/B/Updater.app"
sign "$sparkle"
sign --preserve-metadata=entitlements,requirements,flags "$app"

codesign --verify --deep --strict "$app"
# Capture first: `grep -q` closing the pipe early would trip pipefail.
signature="$(codesign -dv "$app" 2>&1)"
[[ "$signature" == *"(runtime)"* ]] || { echo "Hardened runtime is off" >&2; exit 1; }

echo "==> Packaging"
mkdir "$work/dmg"
ditto "$app" "$work/dmg/Leftoken.app"
ln -s /Applications "$work/dmg/Applications"
rm -f "$dmg" "$zip"
hdiutil create -quiet -volname "Leftoken" -srcfolder "$work/dmg" -fs HFS+ -format UDZO "$dmg"
codesign --sign "$identity" --timestamp "$dmg"

echo "==> Notarizing (a few minutes)"
# One submission covers the disk image and the app inside it.
xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
xcrun stapler staple -q "$dmg"
xcrun stapler staple -q "$app"
ditto -c -k --keepParent "$app" "$zip"

spctl --assess --type execute "$app"
spctl --assess --type open --context context:primary-signature "$dmg"
(cd "$dist" && shasum -a 256 "$(basename "$dmg")" "$(basename "$zip")")

echo "==> Writing appcast.xml"
# Sparkle installs from the zip; the feed sits next to it in every release, and the app reads
# releases/latest/download/appcast.xml (SUFeedURL), i.e. the newest published release.
sign_update="$(find "$work/build/SourcePackages/artifacts" -path '*/bin/sign_update' -type f | head -1)"
[[ -x "$sign_update" ]] || { echo "Sparkle's sign_update not found" >&2; exit 1; }
signature="$("$sign_update" "$zip")" # sparkle:edSignature="…" length="…"
min_os="$(sed -nE 's/^ *macOS: *"?([^"]+)"?$/\1/p' project.yml | head -1)"
cat > "$appcast" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Leftoken</title>
    <item>
      <title>Leftoken $version</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$min_os</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/$repo/releases/download/$tag/$(basename "$zip")" type="application/octet-stream" $signature/>
    </item>
  </channel>
</rss>
XML

if [[ $upload == 1 ]]; then
    echo "==> Drafting GitHub release $tag"
    gh release create "$tag" "$dmg" "$zip" "$appcast" --repo "$repo" --draft --target "$(git rev-parse HEAD)" \
        --title "Leftoken $version" --generate-notes
    echo "Draft created. Review and publish it on GitHub."
fi
echo "Done: $dmg"
