#!/usr/bin/env bash
# Regenerates provider glyphs in the app's asset catalog from Design/provider-icons.
# Requires librsvg: brew install librsvg
#
# - Monochrome glyphs → vector PDF, template rendering (tinted by the app).
# - Color glyphs → vector PDF, except ones using SVG filters (blur), which become PNG @1x/@2x/@3x.
#   CoreSVG (Xcode's built-in SVG support) cannot render those filters, hence librsvg.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/Design/provider-icons"
out="$root/App/Resources/Assets.xcassets/ProviderIcons"
png_points=32 # base size of raster glyphs; drawn at ~11 pt, so @3x stays sharp

command -v rsvg-convert >/dev/null || { echo "rsvg-convert not found: brew install librsvg" >&2; exit 1; }

rm -rf "$out"
mkdir -p "$out"
cat > "$out/Contents.json" <<'JSON'
{ "info" : { "author" : "xcode", "version" : 1 } }
JSON

# imageset <asset name> <template|original> <file>...
write_contents() {
  local dir="$1" intent="$2"; shift 2
  local images="" sep=""
  if [[ $# -eq 1 ]]; then
    images="{ \"filename\" : \"$1\", \"idiom\" : \"universal\" }"
  else
    local scale=1
    for f in "$@"; do
      images+="$sep{ \"filename\" : \"$f\", \"idiom\" : \"universal\", \"scale\" : \"${scale}x\" }"
      sep=", "; scale=$((scale + 1))
    done
  fi
  local props="\"template-rendering-intent\" : \"$intent\""
  [[ $# -eq 1 ]] && props+=", \"preserves-vector-representation\" : true"
  cat > "$dir/Contents.json" <<JSON
{
  "images" : [ $images ],
  "info" : { "author" : "xcode", "version" : 1 },
  "properties" : { $props }
}
JSON
}

vector() { # vector <asset> <svg> <intent>
  local dir="$out/$1.imageset"; mkdir -p "$dir"
  rsvg-convert -f pdf -o "$dir/$1.pdf" "$2"
  write_contents "$dir" "$3" "$1.pdf"
}

raster() { # raster <asset> <svg> <intent>
  local dir="$out/$1.imageset"; mkdir -p "$dir"
  local files=()
  for s in 1 2 3; do
    local name="$1@${s}x.png"
    [[ $s -eq 1 ]] && name="$1.png"
    rsvg-convert -w $((png_points * s)) -h $((png_points * s)) -o "$dir/$name" "$2"
    files+=("$name")
  done
  write_contents "$dir" "$3" "${files[@]}"
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Monochrome (template)
vector claude      "$src/claudecode.svg"   template
vector codex       "$src/codex.svg"        template
vector antigravity "$src/antigravity.svg"  template
vector grok        "$src/grok.svg"         template
# Alternative logos, chosen per tool in Settings.
vector claude-starburst "$src/claude.svg"  template
vector openai      "$src/openai.svg"       template
vector gemini      "$src/gemini.svg"       template

# Color
vector claude-color "$src/claudecode-color.svg" original
# The Codex color mark sits on a white rounded tile; drop the tile so only the glyph remains.
# The glyph spans 3…21 inside the tile, so also crop the viewBox to match the monochrome mark's size.
sed -E -e 's#<path d="M19\.503 0H4\.496[^>]*fill="\#fff"></path>##' \
       -e 's#viewBox="0 0 24 24"#viewBox="3 3 18 18"#' "$src/codex-color.svg" > "$tmp/codex-color.svg"
grep -q 'fill="#fff"' "$tmp/codex-color.svg" && { echo "codex-color: tile not removed" >&2; exit 1; }
vector codex-color "$tmp/codex-color.svg" original
vector claude-starburst-color "$src/claude-color.svg" original
vector gemini-color "$src/gemini-color.svg" original
# OpenAI has no color logo: the app falls back to the monochrome one.
# Uses feGaussianBlur → raster.
raster antigravity-color "$src/antigravity-color.svg" original

echo "Wrote $(find "$out" -name '*.imageset' | wc -l | tr -d ' ') image sets to ${out#$root/}"
