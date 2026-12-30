#!/usr/bin/env bash
# Apply a patch series from this repository to an Open5GS checkout.
#
#   scripts/apply.sh <open5gs-checkout> main|v2.8.0 [patch-number ...]
#
# Checks out the Open5GS commit the series was made for, cherry-picks the
# upstream fix the UPU patches need on v2.8.0, and applies the patches with
# `git am`. Give patch numbers (e.g. 1 or 1 2 3 4) to apply only some of them;
# see README.md for which patches depend on which. The checkout must be clean.
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd)
src=${1:?usage: apply.sh <open5gs-checkout> main|v2.8.0 [patch-number ...]}
series=${2:?usage: apply.sh <open5gs-checkout> main|v2.8.0 [patch-number ...]}
shift 2

case $series in
  main)   base=e89524fd20239847db834310494188647a8dcb6b; pick= ;;
  v2.8.0) base=v2.8.0; pick=67ea2a25ae ;;
  *) echo "unknown series '$series' (main or v2.8.0)" >&2; exit 2 ;;
esac

git -C "$src" diff --quiet && git -C "$src" diff --cached --quiet ||
  { echo "$src has uncommitted changes" >&2; exit 1; }
git -C "$src" cat-file -e "$base^{commit}" 2>/dev/null || git -C "$src" fetch -q --tags origin
git -C "$src" checkout -q --detach "$base"
if [ -n "$pick" ]; then
  git -C "$src" cat-file -e "$pick^{commit}" 2>/dev/null || git -C "$src" fetch -q origin main
  git -C "$src" cherry-pick "$pick" >/dev/null
  echo "cherry-picked upstream $pick"
fi

patches=()
if [ $# -eq 0 ]; then
  patches=("$here/patches/$series"/*.patch)
else
  for n in "$@"; do
    f=$(ls "$here/patches/$series"/"$(printf '%04d' "$n")"-*.patch 2>/dev/null || true)
    [ -n "$f" ] || { echo "no patch $n in patches/$series" >&2; exit 2; }
    patches+=("$f")
  done
fi
git -C "$src" am -q "${patches[@]}"
for p in "${patches[@]}"; do echo "applied $(basename "$p")"; done
echo "now: meson setup build && ninja -C build   (in $src)"
