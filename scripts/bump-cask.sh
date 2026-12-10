#!/bin/bash
# Points the Homebrew cask (github.com/3tonua/homebrew-tap) at a published release.
#
#   scripts/bump-cask.sh            # version from MARKETING_VERSION in project.yml
#   scripts/bump-cask.sh 0.2.0
#
# Run after publishing the GitHub release: it hashes the public zip, so the cask matches what users download.
set -euo pipefail

owner="3tonua"
tap="$owner/homebrew-tap"
root="$(cd "$(dirname "$0")/.." && pwd)"
version="${1:-$(sed -nE 's/^ *MARKETING_VERSION: *"?([^"]+)"?$/\1/p' "$root/project.yml")}"
url="https://github.com/$owner/metrotoken/releases/download/v$version/Metrotoken-$version.zip"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "==> Hashing $url"
curl -fsSL -o "$work/app.zip" "$url"
sha="$(shasum -a 256 "$work/app.zip" | cut -d' ' -f1)"

# gh may have several accounts signed in; use the tap owner's without switching the active one.
if [[ -z "${GH_TOKEN:-}" ]] && token="$(gh auth token -u "$owner" 2>/dev/null)"; then
    export GH_TOKEN="$token"
fi
gh repo clone "$tap" "$work/tap" -- -q
cask="$work/tap/Casks/metrotoken.rb"
sed -i '' -E "s/^  version \".*\"/  version \"$version\"/; s/^  sha256 \".*\"/  sha256 \"$sha\"/" "$cask"

cd "$work/tap"
if git diff --quiet; then
    echo "Cask is already at $version."
    exit 0
fi
git commit -qam "Update Metrotoken to $version"
git -c credential.helper= -c "credential.helper=!gh auth git-credential" push -q origin main
echo "Cask updated to $version ($sha)."
