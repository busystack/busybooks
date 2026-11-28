#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
review_root=$(mktemp -d /tmp/busybooks-format-review-XXXXXX)
trap 'rm -rf "$review_root"' EXIT
g++ -std=c++17 tools/native_engine_probe.cc -o "$review_root/probe" $(pkg-config --cflags --libs gtk+-3.0 webkit2gtk-4.1)
export BUSYBOOKS_COMIC_DECODER="${BUSYBOOKS_COMIC_DECODER:-$PWD/build/linux/x64/release/bundle/busybooks_comic_archive}"
fixtures=(comic-deflated.cbz comic-rar5-solid.cbr epub2-raster-fallback.epub fiction-idless.fb2)
fixture_root="$PWD/test/fixtures/formats"
proof="$PWD/tools/format_review_native_proof.js"
if [[ ${1-} == --regions ]]; then
  shift
  fixtures=(text.pdf image-only.pdf mixed-pages.pdf fixed-layout.epub reflowable.epub formats/fiction-utf8.fb2 formats/fiction.fbz formats/fiction.fb2.zip)
  fixture_root="$PWD/test/fixtures"
  proof="$PWD/tools/region_native_proof.js"
fi
if (($#)); then fixtures=("$@"); fi
for fixture in "${fixtures[@]}"; do
  case_root="$review_root/${fixture//\//-}"
  descriptor="$case_root.json"
  saved="$case_root-saved.json"
  for phase in initial restart; do
    args=("$case_root-profile" "$fixture_root/$fixture")
    if [ "$phase" = restart ]; then args+=("$saved"); fi
    dart run tools/prepare_format_acceptance.dart "${args[@]}" > "$descriptor"
    readarray -t fields < <(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(d["format"]);print(d["cacheDirectory"])' "$descriptor")
    printf 'FORMAT_REVIEW %s %s\n' "$fixture" "$phase"
    probe_args=("$fixture_root/$fixture" "${fields[0]}" "$PWD/assets/reader" "${fields[1]}" "$proof")
    if [ "$phase" = restart ]; then probe_args+=("$saved"); fi
    "$review_root/probe" "${probe_args[@]}" | tee "$case_root-$phase.log"
    dart run tools/validate_native_locations.dart "${fields[0]}" "$case_root-$phase.log"
    if [ "$phase" = initial ]; then
      python3 -c 'import json,sys;rows=[json.loads(line) for line in open(sys.argv[1]) if line.startswith("{\"type\":\"formatSaved\"")];json.dump(rows[-1],open(sys.argv[2],"w"))' "$case_root-$phase.log" "$saved"
    fi
  done
done
