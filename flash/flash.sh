#!/bin/bash
# Flash your AOSP build to an Arduino UNO Q in EDL mode.
#
# Lives in device/qualcomm/unoq/flash/; repo sync copies it to the AOSP root (copyfile in the
# unoq-manifest local manifest). After the build, from the AOSP root, with the board in EDL
# (JCTL jumper shorted, all power removed, then only USB-C to this PC):
#   sudo ./flash.sh
#   sudo ./flash.sh --no-verify          skip the read-back (about half the time)
#
# Makes efi.img + super.img from out/target/product/unoq (make_images.sh), then runs linux_flash.sh:
# firmware, partition table, efi, super; metadata/userdata are wiped. Works whatever is on the board
# (Arduino Debian, Yocto, an older Android, blank) and keeps its calibration data (persist/devinfo).
set -euo pipefail

# The kit (make_images.sh, linux_flash.sh, tools, firmware): next to this script, or, for the copy in
# the AOSP root, in device/qualcomm/unoq/flash.
HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
KIT="$HERE"; [ -f "$KIT/make_images.sh" ] || KIT="$HERE/device/qualcomm/unoq/flash"
[ -f "$KIT/make_images.sh" ] || { echo "ERROR: flash kit not found (expected $KIT)"; exit 1; }
OUT_ARG="" PASS=()
for a in "$@"; do
  case "$a" in
    -*) PASS+=("$a") ;;
    *) OUT_ARG="$a" ;;
  esac
done
# sudo drops $OUT from lunch: default to the out folder under the current directory (the AOSP root).
[ -z "$OUT_ARG" ] && [ -z "${OUT:-}" ] && [ -d out/target/product/unoq ] && OUT_ARG=out/target/product/unoq
[ -z "$OUT_ARG" ] && [ -z "${OUT:-}" ] && [ -d "$HERE/out/target/product/unoq" ] && OUT_ARG="$HERE/out/target/product/unoq"
OUT_DIR="$(cd "${OUT_ARG:-${OUT:?run this from the AOSP root after the build, or give out/target/product/unoq}}" && pwd)"

# Build the images as the real user, so files in out/ don't end up owned by root.
AS=(); [ -n "${SUDO_USER:-}" ] && [ "$(id -u)" = 0 ] && AS=(sudo -u "$SUDO_USER" env "PATH=$PATH")
"${AS[@]}" bash "$KIT/make_images.sh" "$OUT_DIR"

# Package-shaped folder for linux_flash.sh: the new efi/super + this kit's firmware, table and tools.
PKG="$(mktemp -d "${TMPDIR:-/var/tmp}/unoq-flash-pkg.XXXXXX")"
trap 'rm -rf "$PKG"' EXIT
mkdir -p "$PKG/images" "$OUT_DIR/unoq-backups"
ln -s "$OUT_DIR/unoq-images/efi.img" "$OUT_DIR/unoq-images/super.img" "$PKG/images/"
ln -s "$KIT/images/firmware.img" "$KIT/images/gpt.bin" "$PKG/images/"
ln -s "$KIT/tools" "$PKG/tools"
ln -s "$OUT_DIR/unoq-backups" "$PKG/backups"     # calibration copies when a board is converted
cp "$OUT_DIR/unoq-images/BUILD-INFO.txt" "$PKG/" 2>/dev/null || true
cp "$KIT/linux_flash.sh" "$PKG/"
echo
bash "$PKG/linux_flash.sh" "${PASS[@]}"
