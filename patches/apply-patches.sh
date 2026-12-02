#!/bin/bash
# apply-patches.sh <aosp-top>
# Applies the AOSP project patches kept in this device tree (patches/<project path>/*.patch)
# to a stock android-17.0.0_r1 checkout. Idempotent: a patch that is already applied is
# skipped, so it is safe to run on every CI build after "repo sync".
# Fails (exit 1) if a patch neither applies nor is already applied (AOSP base changed).
set -euo pipefail
TOP=$(realpath "${1:?usage: apply-patches.sh <aosp-top>}")
HERE=$(dirname "$(realpath "$0")")
rc=0
while IFS= read -r p; do
  rel=${p#"$HERE"/}; proj=$(dirname "$rel")
  dir=$TOP/$proj
  [ -d "$dir" ] || { echo "apply-patches: missing project $proj"; rc=1; continue; }
  if git -C "$dir" apply --reverse --check "$p" 2>/dev/null; then
    echo "apply-patches: already applied  $rel"
  elif git -C "$dir" apply --check "$p" 2>/dev/null; then
    git -C "$dir" apply "$p"; echo "apply-patches: applied          $rel"
  else
    echo "apply-patches: DOES NOT APPLY   $rel"; rc=1
  fi
done < <(find "$HERE" -mindepth 2 -name '*.patch' | sort)
exit $rc
