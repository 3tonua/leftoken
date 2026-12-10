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
# Outputs dist/Leftoken-<version>.dmg and .zip; the GitHub release is created as a draft to publish by hand.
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

echo "==> Building Leftoken $version ($build)"
xcodegen generate --quiet
xcodebuild -project Leftoken.xcodeproj -scheme Leftoken -configuration Release \
    -derivedDataPath "$work/build" -archivePath "$work/Leftoken.xcarchive" -quiet \
    archive \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$team_id" \
    ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS="--timestamp"
mkdir -p "$work/export"
ditto "$work/Leftoken.xcarchive/Products/Applications/Leftoken.app" "$app"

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

if [[ $upload == 1 ]]; then
    echo "==> Drafting GitHub release $tag"
    gh release create "$tag" "$dmg" "$zip" --repo "$repo" --draft --target "$(git rev-parse HEAD)" \
        --title "Leftoken $version" --generate-notes
    echo "Draft created. Review and publish it on GitHub."
fi
echo "Done: $dmg"
