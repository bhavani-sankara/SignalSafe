#!/usr/bin/env bash
# Copies the latest Protomaps world map (OpenStreetMap, one PMTiles file of
# about 120 GB) into your own Cloudflare R2 bucket, so the app has a stable
# URL that isn't someone else's server.
#
# Needs: curl, the pmtiles CLI (github.com/protomaps/go-pmtiles) and rclone
# with an R2 remote set up (`rclone config`, provider "Cloudflare").
#
#   tool/mirror_world_map.sh r2:signalsafe-maps            # whole world
#   tool/mirror_world_map.sh r2:signalsafe-maps 20261130   # a specific build
#
# Then build the app with
#   --dart-define=MAP_TILES_URL=https://<your public R2 domain>/world.pmtiles
# Run it monthly or so; maps don't need to be fresher than that.
set -euo pipefail

dest="${1:?usage: $0 <rclone remote:bucket> [YYYYMMDD]}"
build="${2:-$(date -u -d yesterday +%Y%m%d 2>/dev/null || date -u -v-1d +%Y%m%d)}"
src="https://build.protomaps.com/${build}.pmtiles"
work="${TMPDIR:-/tmp}/signalsafe-world-${build}.pmtiles"

echo "Downloading ${src} (about 120 GB; resumes if interrupted)…"
curl --fail --location --continue-at - --output "$work" "$src"

echo "Checking the file…"
pmtiles verify "$work"
pmtiles show "$work" | head -20

echo "Uploading to ${dest}/world.pmtiles…"
# Upload under a dated name first, then swap, so phones never see half a file.
rclone copyto --progress --s3-chunk-size 256M "$work" "${dest}/world-${build}.pmtiles"
rclone moveto "${dest}/world-${build}.pmtiles" "${dest}/world.pmtiles"

echo "Done. Delete ${work} when you're happy."
