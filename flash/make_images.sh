#!/bin/bash
# Make efi.img + super.img for the UNO Q from an AOSP build, into <out>/unoq-images/.
# Used by flash.sh; can also be run by itself:  make_images.sh [out/target/product/unoq]
#
# Takes from the AOSP tree (<root> = 4 levels above the product out dir):
#   <out>/kernel, <out>/ramdisk.img, <out>/super.img (or the partition images to build it)
#   <root>/device/qualcomm/unoq/kernel/*.ko and *.dtb   (copied there from kernel-artifacts)
#   <root>/device/qualcomm/unoq/fstab.unoq
# Takes from this folder: efi/ (systemd-boot, loader.conf, cmdline.txt), initrd/ (module list,
# blocklist, bootconfig), images/gpt.bin (partition sizes).
set -euo pipefail

REPO="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
OUT_DIR="$(cd "${1:-${OUT:?give the product out dir, or run lunch first}}" && pwd)"
ROOT="$(cd "$OUT_DIR/../../../.." && pwd)"
DEV="$ROOT/device/qualcomm/unoq"
KDIR="$DEV/kernel"
HOSTBIN="$ROOT/out/host/linux-x86/bin"
PKG="$OUT_DIR/unoq-images"
IMG="$PKG"
STEPS=3

die() { echo "ERROR: $*" >&2; exit 1; }
for t in python3 mkfs.fat mcopy mmd depmod sha256sum ; do
  command -v "$t" >/dev/null || [ -x "/usr/sbin/$t" ] || die "$t not found (sudo apt install -y python3 dosfstools mtools kmod)"
done
export PATH="$PATH:/usr/sbin"

DTB=$(ls "$KDIR"/unoq.dtb 2>/dev/null || ls "$KDIR"/*.dtb 2>/dev/null | head -1 || true)
for f in "$OUT_DIR/kernel" "$OUT_DIR/ramdisk.img" "$DEV/fstab.unoq" "$REPO/images/gpt.bin"; do
  [ -e "$f" ] || die "missing $f"
done
[ -n "$DTB" ] || die "no .dtb in $KDIR (copy it there: cp ../kernel/kernel-artifacts/*.dtb $KDIR/)"
ls "$KDIR"/*.ko >/dev/null 2>&1 || die "no .ko modules in $KDIR"

WORK="$(mktemp -d "${TMPDIR:-/var/tmp}/unoq-release.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
rm -rf "$PKG"
mkdir -p "$IMG"
KVER=$(python3 -c "import re,sys; m=re.search(rb'Linux version (\S+)', open(sys.argv[1],'rb').read()); print(m.group(1).decode() if m else 'unknown')" "$OUT_DIR/kernel")
echo "Kernel $KVER, DTB $(basename "$DTB"), $(ls "$KDIR"/*.ko | wc -l) modules"

# Partition sizes from the package's partition table
read -r EFI_LEN SUPER_LEN < <(python3 - "$REPO/images/gpt.bin" <<'PY'
import struct, sys
d = open(sys.argv[1], "rb").read(); lba, n, size = struct.unpack_from("<QII", d, 512 + 72); p = {}
for i in range(n):
    e = d[lba*512 + i*size : lba*512 + (i+1)*size]; first, last = struct.unpack_from("<QQ", e, 32)
    name = e[56:128].decode("utf-16le").rstrip("\0")
    if name: p[name] = last - first + 1
print(p["efi"], p["super"])
PY
)

# Raw image -> Android sparse image. Zero runs become FILL(0) chunks (written as zeros, every byte
# verified) or, with --dont-care, DONT_CARE chunks (skipped; for super, which the flash scripts erase first).
cat > "$WORK/img2simg.py" <<'PY'
import struct, sys
src, dst = sys.argv[1], sys.argv[2]; dont_care = "--dont-care" in sys.argv; BLK = 4096
f = open(src, "rb"); f.seek(0, 2); size = f.tell(); f.seek(0)
assert size % BLK == 0, "image size must be a multiple of 4096"
nblk, Z, chunks, cur = size // BLK, bytes(BLK), [], None
for i in range(nblk):
    zero = f.read(BLK) == Z
    if cur and cur[0] == zero and cur[2] < 32768: cur[2] += 1
    else: cur = [zero, i, 1]; chunks.append(cur)
with open(dst, "wb") as o:
    o.write(struct.pack("<IHHHHIIII", 0xED26FF3A, 1, 0, 28, 12, BLK, nblk, len(chunks), 0))
    for zero, s, n in chunks:
        if zero and dont_care: o.write(struct.pack("<HHII", 0xCAC3, 0, n, 12))
        elif zero: o.write(struct.pack("<HHII", 0xCAC2, 0, n, 16)); o.write(bytes(4))
        else:
            o.write(struct.pack("<HHII", 0xCAC1, 0, n, 12 + n*BLK)); f.seek(s*BLK); o.write(f.read(n*BLK))
PY
sparse_size() { python3 -c "import struct,sys; h=open(sys.argv[1],'rb').read(28); m,_,_,_,_,b,t,_,_=struct.unpack('<IHHHHIIII',h); print(b*t if m==0xED26FF3A else -1)" "$1"; }

# ---------- super.img ----------
echo "[1/$STEPS] super.img"
if [ -f "$OUT_DIR/super.img" ]; then
  if [ "$(sparse_size "$OUT_DIR/super.img")" = -1 ]; then
    python3 "$WORK/img2simg.py" "$OUT_DIR/super.img" "$IMG/super.img" --dont-care
  else
    cp "$OUT_DIR/super.img" "$IMG/super.img"
  fi
else
  # no super.img in out/: build it from the partition images, same layout as BoardConfig.mk
  LPMAKE="$HOSTBIN/lpmake"; [ -x "$LPMAKE" ] || die "no $OUT_DIR/super.img and no $LPMAKE: run 'm superimage'"
  ARGS=()
  for p in system vendor system_ext product system_dlkm vendor_dlkm; do
    img="$OUT_DIR/$p.img"; [ -f "$img" ] || die "missing $img (run 'm superimage')"
    if [ "$(sparse_size "$img")" != -1 ]; then "$HOSTBIN/simg2img" "$img" "$WORK/$p.raw"; img="$WORK/$p.raw"; fi
    ARGS+=(--partition "$p:readonly:$(stat -L -c %s "$img"):db_dynamic_partitions" --image "$p=$img")
  done
  "$LPMAKE" --metadata-size 65536 --metadata-slots 2 --device "super:$((SUPER_LEN * 512))" \
    --group "db_dynamic_partitions:$((SUPER_LEN * 512 - 4194304))" "${ARGS[@]}" --sparse --output "$IMG/super.img" >/dev/null
fi
[ "$(sparse_size "$IMG/super.img")" = $((SUPER_LEN * 512)) ] || die "super.img does not match the super partition ($((SUPER_LEN * 512)) bytes)"

# ---------- initrd.img ----------
# Same structure as the initrd the board boots today: one gzip stream holding two cpio archives --
# (1) first-stage fstab + kernel modules, (2) the AOSP ramdisk (first-stage init) -- followed by a
# bootconfig block with the androidboot.* parameters.
echo "[2/$STEPS] initrd.img"
mkdir -p "$WORK/dep/lib/modules/$KVER"
cp "$KDIR"/*.ko "$WORK/dep/lib/modules/$KVER/"
touch "$WORK/dep/lib/modules/$KVER"/modules.{order,builtin,builtin.modinfo}
depmod -b "$WORK/dep" "$KVER"
python3 - "$WORK" "$KDIR" "$DEV/fstab.unoq" "$OUT_DIR/ramdisk.img" "$REPO/initrd" "$HOSTBIN" "$KVER" <<'PY'
import gzip, os, shutil, struct, subprocess, sys
work, kdir, fstab, ramdisk, cfg, hostbin, kver = sys.argv[1:8]
dep = f"{work}/dep/lib/modules/{kver}"
def newc(entries):
    """entries: (name, mode, data) -> cpio newc archive bytes, with TRAILER!!!"""
    out = bytearray()
    for ino, (name, mode, data) in enumerate(entries + [("TRAILER!!!", 0, b"")], 1):
        nb = name.encode() + b"\0"
        out += b"070701" + b"".join(b"%08X" % v for v in (ino if name != "TRAILER!!!" else 0, mode, 0, 0,
               2 if mode & 0o040000 else 1, 0, len(data), 0, 0, 0, 0, len(nb), 0))
        out += nb + bytes((-(110 + len(nb))) % 4) + data + bytes((-len(data)) % 4)
    return bytes(out)
kos = sorted(f for f in os.listdir(kdir) if f.endswith(".ko"))
fix = lambda t: "\n".join(" ".join(("/lib/modules/" + w.rstrip(":") + (":" if w.endswith(":") else "")) if w.endswith((".ko", ".ko:")) else w
                                   for w in line.split()) for line in t.splitlines()) + "\n"
load = [l.strip() for l in open(f"{cfg}/modules.load") if l.strip()]
missing = [m for m in load if m not in kos]
if missing: print(f"  note: {len(missing)} modules in initrd/modules.load are not in the build, skipped: {' '.join(missing[:8])}")
ents = [("first_stage_ramdisk", 0o040755, b""), ("first_stage_ramdisk/fstab.unoq", 0o100644, open(fstab, "rb").read()),
        ("lib", 0o040755, b""), ("lib/modules", 0o040755, b"")]
ents += [(f"lib/modules/{k}", 0o100644, open(f"{kdir}/{k}", "rb").read()) for k in kos]
ents += [("lib/modules/modules.dep", 0o100644, fix(open(f"{dep}/modules.dep").read()).encode()),
         ("lib/modules/modules.alias", 0o100644, open(f"{dep}/modules.alias", "rb").read()),
         ("lib/modules/modules.softdep", 0o100644, open(f"{dep}/modules.softdep", "rb").read()),
         ("lib/modules/modules.load", 0o100644, ("\n".join(m for m in load if m in kos) + "\n").encode()),
         ("lib/modules/modules.blocklist", 0o100644, open(f"{cfg}/modules.blocklist", "rb").read())]
rd = open(ramdisk, "rb").read()
if rd[:2] == b"\x1f\x8b": rd = gzip.decompress(rd)
elif rd[:4] in (b"\x02\x21\x4c\x18", b"\x04\x22\x4d\x18"):
    lz4 = next((p for p in (f"{hostbin}/lz4", shutil.which("lz4") or "") if p and os.path.exists(p)), None)
    if not lz4: sys.exit("ramdisk.img is lz4-compressed and no lz4 tool was found")
    rd = subprocess.run([lz4, "-dc", ramdisk], check=True, capture_output=True).stdout
if not rd.startswith(b"070701") or b"init\0" not in rd:
    sys.exit("ramdisk.img does not look like a cpio ramdisk with /init")
params = open(f"{cfg}/bootconfig.txt", "rb").read()
if not params.endswith(b"\n"): params += b"\n"
trailer = params + struct.pack("<II", len(params), sum(params) & 0xffffffff) + b"#BOOTCONFIG\n"
open(f"{work}/initrd.img", "wb").write(gzip.compress(newc(ents) + rd, compresslevel=9, mtime=0) + trailer)
print(f"  {len(kos)} modules, {sum(1 for m in load if m in kos)} loaded at first stage, ramdisk {len(rd)//1024} KiB")
PY

# ---------- efi.img ----------
echo "[3/$STEPS] efi.img"
E="$WORK/efi.raw"
python3 -c "open('$E','wb').truncate($EFI_LEN*512)"
mkfs.fat -F 32 -s 8 -n UNOQ-EFI "$E" >/dev/null
export MTOOLS_SKIP_CHECK=1
mmd -i "$E" ::/EFI ::/EFI/BOOT ::/EFI/systemd ::/EFI/systemd/drivers ::/loader ::/loader/entries ::/unoq-new
mcopy -i "$E" "$REPO/efi/EFI/BOOT/BOOTAA64.EFI" ::/EFI/BOOT/BOOTAA64.EFI
mcopy -i "$E" "$REPO/efi/EFI/systemd/drivers/rmtfsreserveaa64.efi" ::/EFI/systemd/drivers/rmtfsreserveaa64.efi
mcopy -i "$E" "$REPO/efi/loader/loader.conf" ::/loader/loader.conf
printf 'title   Android 17 (UNO Q) %s\nlinux   /unoq-new/Image\ninitrd  /unoq-new/initrd.img\ndevicetree /unoq-new/unoq.dtb\noptions %s\n' \
  "${KVER%%-*}" "$(tr -d '\n' < "$REPO/efi/cmdline.txt")" > "$WORK/unoq-new.conf"
mcopy -i "$E" "$WORK/unoq-new.conf" ::/loader/entries/unoq-new.conf
mcopy -i "$E" "$OUT_DIR/kernel" ::/unoq-new/Image
mcopy -i "$E" "$WORK/initrd.img" ::/unoq-new/initrd.img
mcopy -i "$E" "$DTB" ::/unoq-new/unoq.dtb
fsck.fat -n "$E" >/dev/null || die "efi.img failed fsck"
python3 "$WORK/img2simg.py" "$E" "$IMG/efi.img"

FP=$(grep -h '^ro.system.build.fingerprint=\|^ro.build.fingerprint=' "$OUT_DIR/system/build.prop" 2>/dev/null | head -1 | cut -d= -f2- || true)
printf 'Built: %s\nFingerprint: %s\nKernel: %s\nDTB: %s\n' "$(date -u +%Y-%m-%dT%H:%MZ)" "${FP:-unknown}" "$KVER" "$(basename "$DTB")" > "$IMG/BUILD-INFO.txt"
(cd "$IMG" && sha256sum efi.img super.img > SHA256SUMS)
echo
echo "Done: $IMG/{efi.img,super.img}"
