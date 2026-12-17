#!/bin/bash
# Flash Android 17 to an Arduino UNO Q (QRB2210) over EDL from Linux, then read everything back and verify.
# Works whatever is on the board now (Arduino Debian, Yocto, an older Android, or blank).
#
#   images/firmware.img  boot firmware (XBL, TZ, RPM, HYP, UEFI, DSP/modem, ...), everything before 'efi'
#   images/gpt.bin       Android partition table; sized to the board's eMMC when flashing
#   images/efi.img       boot partition: systemd-boot + kernel + initrd with all modules + unoq.dtb
#   images/super.img     Android: system, vendor, product, system_ext, system_dlkm, vendor_dlkm
#
# Steps: read the board's partition table -> save its own calibration data (persist, devinfo) ->
# write firmware, partition table, calibration, efi, super -> wipe metadata/userdata -> read back + compare.
#
#   sudo ./linux_flash.sh              flash + verify
#   sudo ./linux_flash.sh --no-verify  flash only
set -euo pipefail

VERIFY=1
for a in "$@"; do
  case "$a" in
    --no-verify) VERIFY=0 ;;
    *) echo "unknown option $a"; exit 1 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGES_DIR="$SCRIPT_DIR/images"
TOOLS_DIR="$SCRIPT_DIR/tools/linux"
FIREHOSE="$SCRIPT_DIR/tools/edl/prog_firehose_ddr.elf"
EDL_ID="05c6:9008"

export LD_LIBRARY_PATH="$TOOLS_DIR/lib64:${LD_LIBRARY_PATH:-}"
QDL="$TOOLS_DIR/qdl"

for req in "$FIREHOSE" "$QDL" "$IMAGES_DIR/firmware.img" "$IMAGES_DIR/gpt.bin" "$IMAGES_DIR/efi.img" "$IMAGES_DIR/super.img"; do
  [ -e "$req" ] || { echo "ERROR: Missing required file: $req"; exit 1; }
done
command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is required (sudo apt install -y python3)"; exit 1; }
command -v lsusb   >/dev/null 2>&1 || { echo "ERROR: lsusb is required (sudo apt install -y usbutils)"; exit 1; }

lsusb -d "$EDL_ID" >/dev/null 2>&1 || {
  echo "ERROR: Board not detected in EDL mode ($EDL_ID)!"
  echo "1. Remove all power from the board (USB and any other supply)"
  echo "2. Short the JCTL jumper pins"
  echo "3. Connect only the USB-C cable to the PC and run this script again"
  exit 1
}
# Anything that opens the board's EDL port first (ModemManager, a serial terminal on /dev/ttyUSB*)
# swallows its one-time greeting and the flash fails with "failed to read sahara request".
if systemctl is-active --quiet ModemManager 2>/dev/null; then
  echo "ERROR: ModemManager is running and takes over the board's EDL port. Stop it first:"
  echo "       sudo systemctl stop ModemManager"
  exit 1
fi

# Work files: ~7 GB with verify (read-back), ~100 MB without. /var/tmp is on disk; /tmp is often RAM.
WORK_BASE="${TMPDIR:-/var/tmp}"
NEED_MB=$(( VERIFY ? 7300 : 100 ))
FREE_KB=$(df -Pk "$WORK_BASE" | awk 'NR==2 {print $4}')
[ "$FREE_KB" -ge $((NEED_MB * 1024)) ] || { echo "ERROR: need ~$NEED_MB MB free in $WORK_BASE. Use TMPDIR=/other/path ./linux_flash.sh"; exit 1; }
WORKDIR="$(mktemp -d "$WORK_BASE/unoq-flash.XXXXXX")"
trap 'rm -rf "$WORKDIR"' EXIT
cd "$WORKDIR"
cp "$FIREHOSE" prog_firehose_ddr.elf
A='SECTOR_SIZE_IN_BYTES="512" physical_partition_number="0"'

echo "[1/4] Checking images..."
python3 - "$IMAGES_DIR" <<'PY'
import struct, sys
d = open(f"{sys.argv[1]}/gpt.bin", "rb").read()
lba, n, size = struct.unpack_from("<QII", d, 512 + 72); parts = {}
for i in range(n):
    e = d[lba*512 + i*size : lba*512 + (i+1)*size]; first, last = struct.unpack_from("<QQ", e, 32)
    name = e[56:128].decode("utf-16le").rstrip("\0")
    if name: parts[name] = (first, last - first + 1)
for img, want in (("firmware", parts["efi"][0]), ("efi", parts["efi"][1]), ("super", parts["super"][1])):
    magic, _, _, _, _, blk, total, _, _ = struct.unpack("<IHHHHIIII", open(f"{sys.argv[1]}/{img}.img", "rb").read(28))
    if magic != 0xED26FF3A: sys.exit(f"ERROR: {img}.img is not an Android sparse image")
    if blk * total != want * 512: sys.exit(f"ERROR: {img}.img expands to {blk*total} bytes, expected {want*512}")
PY

# ---------- progress bar ----------
# qdl prints one 'flashed/read "x" successfully' line per item. Work out each item's size from the XML
# (sparse images: one item per data/fill chunk, as qdl splits them) and advance one item per line.
cat > progress.py <<'PY'
import re, struct, sys, time
images, progs, reads = sys.argv[1], [], []
for xml in sys.argv[2:]:
    for tag, attrs in re.findall(r"<(program|read) ([^>]*)/>", open(xml).read()):
        a = dict(re.findall(r'(\w+)="([^"]*)"', attrs))
        if tag == "program" and a.get("sparse") == "true":
            f = open(f"{images}/{a['filename']}", "rb")
            _, _, _, fh, ch, blk, _, chunks, _ = struct.unpack("<IHHHHIIII", f.read(28)); f.seek(fh)
            for _ in range(chunks):
                kind, _, nblk, size = struct.unpack("<HHII", f.read(ch)[:12]); f.seek(size - ch, 1)
                if kind in (0xCAC1, 0xCAC2): progs.append(nblk * blk)
        else:
            (progs if tag == "program" else reads).append(int(a["num_partition_sectors"]) * 512)
sizes = progs + reads
total, done, i, start, log = max(1, sum(sizes)), 0, 0, time.time(), []
for line in sys.stdin:
    log.append(line)
    if not re.search(r'(flashed|read) "[^"]*" successfully', line): continue
    done += sizes[i] if i < len(sizes) else 0; i += 1
    p = min(100, done * 100 // total)
    print(f"\r  [{'#' * (p // 4):<25}] {p:3d}%  {done / 2**20:5.0f} / {total / 2**20:.0f} MiB  {time.time() - start:4.0f}s", end="", flush=True)
print()
open("qdl.log", "w").writelines(log)
PY
STDBUF=$(command -v stdbuf >/dev/null && echo "stdbuf -oL" || true)
run_qdl() {
  if ! $STDBUF "$QDL" --storage emmc --include="$IMAGES_DIR" prog_firehose_ddr.elf "$@" 2>&1 | python3 progress.py "$IMAGES_DIR" "$@"; then
    echo "ERROR: qdl failed. Last output:"; tail -n 15 qdl.log
    echo "Nothing after this step was written. Remove all power from the board, keep JCTL shorted,"
    echo "plug USB back in and run again (use 'sudo' for USB permission errors)."
    exit 1
  fi
}
# qdl resets the board after each run; with JCTL shorted it comes straight back in EDL mode.
wait_edl() {
  sleep 5
  for _ in $(seq 1 30); do lsusb -d "$EDL_ID" >/dev/null 2>&1 && return 0; sleep 1; done
  echo "ERROR: board did not come back in EDL mode. Keep the JCTL jumper on, replug USB and run again."; exit 1
}
PIECE=65536   # read back in 32 MiB pieces so the progress bar moves smoothly
read_pieces() {
  local start=$1 len=$2 name=$3 o n i=0
  for ((o = 0; o < len; o += PIECE, i++)); do
    n=$(( len - o < PIECE ? len - o : PIECE ))
    printf ' <read %s filename="%s.%03d" start_sector="%d" num_partition_sectors="%d"/>\n' "$A" "$name" $i $((start + o)) $n
  done
}

# ---------- read the board ----------
echo "[2/4] Reading the board's partition table and calibration data (persist, devinfo)..."
cat > read_gpt.xml <<XML
<?xml version="1.0" ?>
<data>
 <read $A filename="board-gpt.bin" start_sector="0" num_partition_sectors="34"/>
</data>
XML
run_qdl read_gpt.xml
wait_edl

# Plan: size the partition table to this board's eMMC (from its current table), and decide what to do
# with persist/devinfo:
#   same  - board already uses this layout: leave them where they are
#   move  - another layout (e.g. Debian): copy them off, write them back at the Android offsets
#   wipe  - not found (blank board, unknown layout): write zeros so Android starts them clean
python3 - "$IMAGES_DIR/gpt.bin" board-gpt.bin > plan.sh <<'PY'
import struct, sys, zlib
def parse(d):
    if d[512:520] != b"EFI PART": return None, 0
    alt = struct.unpack_from("<Q", d, 512 + 32)[0]
    lba, n, size = struct.unpack_from("<QII", d, 512 + 72); parts = {}
    for i in range(n):
        if lba*512 + (i+1)*size > len(d): break
        e = d[lba*512 + i*size : lba*512 + (i+1)*size]; first, last = struct.unpack_from("<QQ", e, 32)
        name = e[56:128].decode("utf-16le", "ignore").rstrip("\0")
        if name: parts[name] = (first, last - first + 1)
    return parts, alt + 1
def make_gpt(p, total):
    """Primary (34 sectors) and backup (33 sectors) GPT for a disk of `total` sectors; the last partition
    (userdata) is resized to end at the last usable sector."""
    p = bytearray(p[:34*512]); h = p[512:512+92]
    hsz, = struct.unpack_from("<I", h, 12); lba, n, esz = struct.unpack_from("<QII", h, 72)
    ents = bytearray(p[lba*512 : lba*512 + n*esz]); last_usable = total - 34
    _, idx = max((struct.unpack_from("<Q", ents, i*esz + 40)[0], i) for i in range(n) if ents[i*esz:i*esz+16] != bytes(16))
    struct.pack_into("<Q", ents, idx*esz + 40, last_usable); ecrc = zlib.crc32(ents)
    def hdr(my, alt, ent_lba):
        x = bytearray(h); struct.pack_into("<QQ", x, 24, my, alt); struct.pack_into("<Q", x, 48, last_usable)
        struct.pack_into("<Q", x, 72, ent_lba); struct.pack_into("<I", x, 88, ecrc); struct.pack_into("<I", x, 16, 0)
        struct.pack_into("<I", x, 16, zlib.crc32(bytes(x[:hsz]))); return bytes(x) + bytes(512 - 92)
    es = (len(ents) + 511) // 512
    prim = bytes(p[:512]) + hdr(1, total - 1, 2) + bytes(ents) + bytes(34*512 - 1024 - len(ents))
    back = bytes((32 - es)*512) + bytes(ents) + bytes(es*512 - len(ents)) + hdr(total - 1, 1, total - 1 - es)
    return prim, back
pkg = open(sys.argv[1], "rb").read(); new, stock_total = parse(pkg)
old, total = parse(open(sys.argv[2], "rb").read())
if old is None:
    total = stock_total
    print(f"echo '  No valid partition table on the board; assuming the {stock_total*512/1e9:.1f} GB eMMC.' >&2")
elif total < stock_total:
    sys.exit(f"ERROR: this board's eMMC ({total} sectors) is smaller than the package needs ({stock_total})")
prim, back = make_gpt(pkg, total)
open("gpt-primary.bin", "wb").write(prim); open("gpt-backup.bin", "wb").write(back)
new, _ = parse(prim)
P, D = new["persist"], new["devinfo"]
if old and old.get("persist") == P and old.get("devinfo") == D: mode, op, od = "same", 0, 0
elif old and old.get("persist", (0, 0))[1] == P[1] and old.get("devinfo", (0, 0))[1] == D[1]:
    mode, op, od = "move", old["persist"][0], old["devinfo"][0]
else: mode, op, od = "wipe", 0, 0
v = dict(EFI_START=new["efi"][0], EFI_LEN=new["efi"][1], S_START=new["super"][0], S_LEN=new["super"][1],
         M_START=new["metadata"][0], M_LEN=new["metadata"][1], U_START=new["userdata"][0], U_LEN=new["userdata"][1],
         P_START=P[0], P_LEN=P[1], D_START=D[0], D_LEN=D[1], TOTAL=total, BGPT_START=total - 33,
         CAL_MODE=mode, OLD_P=op, OLD_D=od)
print("\n".join(f"{k}={x}" for k, x in v.items()))
PY
. ./plan.sh
echo "  eMMC: $((TOTAL / 2048)) MiB, userdata: $((U_LEN / 2048)) MiB"

case "$CAL_MODE" in
  same) echo "  Board already uses the Android layout; persist/devinfo stay where they are." ;;
  wipe) echo "  persist/devinfo not found on the board; they will be cleared."
        python3 -c "open('cal-persist.bin','wb').truncate($P_LEN*512); open('cal-devinfo.bin','wb').truncate($D_LEN*512)" ;;
  move)
    cat > read_cal.xml <<XML
<?xml version="1.0" ?>
<data>
 <read $A filename="cal-persist.bin" start_sector="$OLD_P" num_partition_sectors="$P_LEN"/>
 <read $A filename="cal-devinfo.bin" start_sector="$OLD_D" num_partition_sectors="$D_LEN"/>
</data>
XML
    run_qdl read_cal.xml
    wait_edl
    BK="$SCRIPT_DIR/backups/$(date +%Y%m%d-%H%M%S)"; mkdir -p "$BK"
    cp cal-persist.bin cal-devinfo.bin board-gpt.bin "$BK/"
    echo "  Saved (copy kept in $BK)" ;;
esac
CAL_XML=""
if [ "$CAL_MODE" != same ]; then
  CAL_XML=" <program $A label=\"persist\" filename=\"cal-persist.bin\" start_sector=\"$P_START\" num_partition_sectors=\"$P_LEN\" file_sector_offset=\"0\" sparse=\"false\"/>
 <program $A label=\"devinfo\" filename=\"cal-devinfo.bin\" start_sector=\"$D_START\" num_partition_sectors=\"$D_LEN\" file_sector_offset=\"0\" sparse=\"false\"/>"
fi

# ---------- flash ----------
python3 -c "open('zero-meta.bin','wb').truncate($M_LEN*512); open('zero-data.bin','wb').truncate(16<<20)"
echo "[3/4] Flashing firmware, partition table, boot (efi), Android (super); wiping metadata/userdata..."
cat > flash_all.xml <<XML
<?xml version="1.0" ?>
<data>
 <program $A label="firmware" filename="firmware.img" start_sector="0" num_partition_sectors="$EFI_START" file_sector_offset="0" sparse="true"/>
 <program $A label="PrimaryGPT" filename="gpt-primary.bin" start_sector="0" num_partition_sectors="34" file_sector_offset="0" sparse="false"/>
 <program $A label="BackupGPT" filename="gpt-backup.bin" start_sector="$BGPT_START" num_partition_sectors="33" file_sector_offset="0" sparse="false"/>
$CAL_XML
 <erase $A label="metadata" start_sector="$M_START" num_partition_sectors="$M_LEN"/>
 <erase $A label="userdata" start_sector="$U_START" num_partition_sectors="$U_LEN"/>
 <erase $A label="super" start_sector="$S_START" num_partition_sectors="$S_LEN"/>
 <program $A label="efi" filename="efi.img" start_sector="$EFI_START" num_partition_sectors="$EFI_LEN" file_sector_offset="0" sparse="true"/>
 <program $A label="super" filename="super.img" start_sector="$S_START" num_partition_sectors="$S_LEN" file_sector_offset="0" sparse="true"/>
 <program $A label="metadata" filename="zero-meta.bin" start_sector="$M_START" num_partition_sectors="$M_LEN" file_sector_offset="0" sparse="false"/>
 <program $A label="userdata" filename="zero-data.bin" start_sector="$U_START" num_partition_sectors="32768" file_sector_offset="0" sparse="false"/>
</data>
XML

if [ "$VERIFY" = 1 ]; then
  cat > verify_all.xml <<XML
<?xml version="1.0" ?>
<data>
$(read_pieces 0 "$EFI_START" rb-firmware)
 <read $A filename="rb-gpt-primary.bin" start_sector="0" num_partition_sectors="34"/>
 <read $A filename="rb-gpt-backup.bin" start_sector="$BGPT_START" num_partition_sectors="33"/>
 <read $A filename="rb-persist.bin" start_sector="$P_START" num_partition_sectors="$P_LEN"/>
 <read $A filename="rb-devinfo.bin" start_sector="$D_START" num_partition_sectors="$D_LEN"/>
$(read_pieces "$EFI_START" "$EFI_LEN" rb-efi)
$(read_pieces "$S_START" "$S_LEN" rb-super)
 <read $A filename="rb-metadata.bin" start_sector="$M_START" num_partition_sectors="2048"/>
 <read $A filename="rb-userdata.bin" start_sector="$U_START" num_partition_sectors="2048"/>
</data>
XML
  run_qdl flash_all.xml verify_all.xml

  echo "[4/4] Verifying read-back..."
  # Sparse images: data and fill chunks are compared; "don't care" areas (the partition table and
  # persist/devinfo inside firmware.img, empty space in super.img) are skipped and checked separately.
  for p in firmware efi super; do
    python3 - "$IMAGES_DIR/$p.img" "rb-$p" <<'PY' || { echo "ERROR: $p verify failed!"; exit 1; }
import glob, struct, sys
class Pieces:
    def __init__(s, prefix): s.names, s.f = sorted(glob.glob(prefix + ".[0-9][0-9][0-9]")), None
    def read(s, m):
        out = b""
        while len(out) < m:
            if s.f is None: s.f = open(s.names.pop(0), "rb")
            b = s.f.read(m - len(out))
            if b: out += b
            else: s.f = None
        return out
    def skip(s, n):
        while n: n -= len(s.read(min(n, 4 << 20)))
f, r, C = open(sys.argv[1], "rb"), Pieces(sys.argv[2]), 4 << 20
_, _, _, fh, ch, blk, _, chunks, _ = struct.unpack("<IHHHHIIII", f.read(28)); f.seek(fh)
for _ in range(chunks):
    kind, _, nblk, total = struct.unpack("<HHII", f.read(ch)[:12]); n = nblk * blk
    if kind == 0xCAC1:
        for i in range(0, n, C): m = min(C, n - i); assert f.read(m) == r.read(m)
    elif kind == 0xCAC2:
        fill = f.read(4) * (C // 4)
        for i in range(0, n, C): m = min(C, n - i); assert r.read(m) == fill[:m]
    elif kind == 0xCAC3: r.skip(n)
    else: f.read(total - ch)
PY
  done
  cmp -s gpt-primary.bin rb-gpt-primary.bin && cmp -s gpt-backup.bin rb-gpt-backup.bin || { echo "ERROR: partition table verify failed!"; exit 1; }
  if [ "$CAL_MODE" != same ]; then
    cmp -s cal-persist.bin rb-persist.bin && cmp -s cal-devinfo.bin rb-devinfo.bin || { echo "ERROR: persist/devinfo verify failed!"; exit 1; }
  fi
  cmp -s -n 1048576 rb-metadata.bin /dev/zero || { echo "ERROR: metadata wipe verify failed!"; exit 1; }
  cmp -s -n 1048576 rb-userdata.bin /dev/zero || { echo "ERROR: userdata wipe verify failed!"; exit 1; }
  RESULT="FLASH & VERIFY COMPLETE!"
else
  run_qdl flash_all.xml
  echo "[4/4] Verify skipped (--no-verify)"
  RESULT="FLASH COMPLETE (not verified)"
fi

echo ""
echo "======================================================"
KVER=$(awk '/^Kernel:/ {print ($2 == "Linux") ? $4 : $2; exit}' "$SCRIPT_DIR/BUILD-INFO.txt" 2>/dev/null || true)
echo "$RESULT (Android 17${KVER:+, kernel $KVER})"
echo "1. Unplug the USB cable and remove the JCTL jumper."
echo "2. Connect the HDMI hub (with power supply) and USB mouse."
echo "3. Wait ~3-4 minutes on first boot to reach the Home Screen."
echo "======================================================"
