#!/bin/sh
# Tests of common/twrp-common.sh without a head unit: order of the dm-verity check and of the read-write mounts, and
# the LineageOS boot option kept by flash_image. Shell: TSH (default sh; TWRP uses mksh).
#   TSH=mksh tools/twrp_common_test.sh
R=$(cd "$(dirname "$0")/.." && pwd)
SH=${TSH:-sh}
W=$(mktemp -d) || exit 1
trap 'rm -rf "$W"' EXIT
FAIL=0
ok() { echo "ok: $1"; }
ko() { echo "FAILED: $1"; [ -f "$W/out" ] && sed 's/^/    /' "$W/out"; FAIL=1; }

# --- mount_rw: fake mount / umount / blockdev that only write to a log
mkdir -p "$W/bin" "$W/ven/etc" "$W/sys"
for c in mount umount blockdev; do printf '#!/bin/sh\necho "%s $*" >> "%s/log"\n' $c "$W" > "$W/bin/$c"; chmod +x "$W/bin/$c"; done
vbmeta() { { printf AVB0; dd if=/dev/zero bs=1 count=119 2>/dev/null; printf "\\00$1"; dd if=/dev/zero bs=1 count=132 2>/dev/null; } > "$W/vbmeta"; }
mount_case() { # $1 = fstab flags of vendor, $2 = vbmeta flags
	echo "/dev/block/by-name/vendor /vendor ext4 ro $1" > "$W/ven/etc/fstab.test"
	vbmeta "$2"; : > "$W/log"
	cat > "$W/run.sh" <<S
OUTFD=
UJC_SYSMNT=$W/sys UJC_VENMNT=$W/ven UJC_VBMETA=$W/vbmeta UJC_DT=$W/none
. $R/common/twrp-common.sh
mount_rw
require_no_verity vendor
echo REACHED
S
	PATH="$W/bin:$PATH" $SH "$W/run.sh" > "$W/out" 2>&1
}
mount_case wait,avb 0
if grep -q REACHED "$W/out" || grep -qE "^mount .*-o rw|^blockdev --setrw" "$W/log"; then ko "verity on: nothing mounted read-write"; else ok "verity on: nothing mounted read-write"; fi
mount_case wait,avb 1
if grep -q REACHED "$W/out" && [ "$(grep -cE '^mount .*-o rw' "$W/log")" = 2 ]; then ok "verity off in vbmeta: both mounted read-write"; else ko "verity off in vbmeta"; fi
mount_case wait 0
if grep -q REACHED "$W/out" && [ "$(grep -cE '^mount .*-o rw' "$W/log")" = 2 ]; then ok "partitions not verified: both mounted read-write"; else ko "partitions not verified"; fi

# --- flash_image: command line of the boot image header
STOCK="bootopt=64S3,32N2,64N2 buildvariant=user"
LOS="$STOCK androidboot.selinux=permissive"
image() { # $1 = file, $2 = command line
	{
		printf 'ANDROID!'; dd if=/dev/urandom bs=56 count=1 2>/dev/null
		printf '%s' "$2"; dd if=/dev/zero bs=1 count=$((512 - ${#2})) 2>/dev/null
		dd if=/dev/urandom bs=1024 count=64 2>/dev/null
	} > "$1"
}
cmdline() { dd if="$1" bs=64 skip=1 count=8 2>/dev/null | tr -d '\000'; }
rest() { { dd if="$1" bs=64 count=1; dd if="$1" bs=576 skip=1; } 2>/dev/null | cksum; }
image "$W/new.img" "$STOCK"; image "$W/stock.img" "$STOCK"; image "$W/los.img" "$LOS"
image "$W/long.img" "$(printf '%490s' x | tr ' ' a)"
flash_case() { # $1 = image of the zip, $2 = current boot, $3 = line of build.prop
	rm -rf "$W/z" "$W/tmp" "$W/part"; mkdir -p "$W/z/files" "$W/tmp" "$W/sd"
	cp "$1" "$W/z/files/boot.img"; cp "$2" "$W/part"; echo "$3" > "$W/sys/build.prop"
	(cd "$W/z" && sha256sum files/boot.img > files/boot.img.sha256 && python3 -m zipfile -c z.zip files)
	cat > "$W/run.sh" <<S
UJC_TEST=1 UJC_SYSMNT=$W/sys UJC_VENMNT=$W/ven UJC_SDCARD=$W/sd UJC_TMP=$W/tmp UJC_PART_boot=$W/part
ZIPFILE=$W/z/z.zip
. $R/common/twrp-common.sh
flash_image boot.img boot
echo REACHED
S
	$SH "$W/run.sh" > "$W/out" 2>&1
}
flash_case "$W/new.img" "$W/stock.img" ro.build.version.sdk=28
if grep -q REACHED "$W/out" && cmp -s "$W/new.img" "$W/part"; then ok "stock: image written unchanged"; else ko "stock: image written unchanged"; fi
flash_case "$W/new.img" "$W/los.img" ro.build.version.sdk=28
if grep -q REACHED "$W/out" && [ "$(cmdline "$W/part")" = "$LOS" ] && [ "$(rest "$W/part")" = "$(rest "$W/new.img")" ]; then ok "LineageOS boot: option kept, nothing else changed"; else ko "LineageOS boot: option kept"; fi
flash_case "$W/new.img" "$W/stock.img" ro.lineage.version=16.0
if grep -q REACHED "$W/out" && [ "$(cmdline "$W/part")" = "$LOS" ]; then ok "LineageOS system, boot without the option: option added"; else ko "LineageOS system: option added"; fi
flash_case "$W/los.img" "$W/los.img" ro.lineage.version=16.0
if grep -q REACHED "$W/out" && cmp -s "$W/los.img" "$W/part"; then ok "option already in the image: written unchanged"; else ko "option already in the image"; fi
flash_case "$W/long.img" "$W/los.img" ro.lineage.version=16.0
if ! grep -q REACHED "$W/out" && cmp -s "$W/los.img" "$W/part"; then ok "command line too long: refused, boot untouched"; else ko "command line too long"; fi

# --- flash_image: AVB footer, read by the boot loader at the end of the partition
footer() { tail -c 64 "$1" | cksum; }
{ dd if="$W/new.img" bs=64 count=1000; printf AVBf; dd if=/dev/urandom bs=60 count=1; } > "$W/avb.img" 2>/dev/null
{ cat "$W/stock.img"; dd if=/dev/urandom bs=1024 count=128; printf AVBf; dd if=/dev/urandom bs=60 count=1; } > "$W/big.img" 2>/dev/null
flash_case "$W/avb.img" "$W/big.img" ro.build.version.sdk=28
if grep -q REACHED "$W/out" && [ "$(footer "$W/part")" = "$(footer "$W/avb.img")" ] && [ "$(stat -c %s "$W/part")" = "$(stat -c %s "$W/big.img")" ] \
	&& head -c "$(stat -c %s "$W/avb.img")" "$W/part" | cmp -s - "$W/avb.img"; then ok "larger partition: AVB footer copied to its end"; else ko "larger partition: AVB footer"; fi
flash_case "$W/new.img" "$W/big.img" ro.build.version.sdk=28
if grep -q REACHED "$W/out" && ! grep -q "AVB footer" "$W/out"; then ok "image without a footer: none written"; else ko "image without a footer"; fi

# --- warn_modules: modules of another kernel in /vendor
modules_case() { # $1 = vermagic of the module, empty = no module
	rm -rf "$W/ven/lib"
	[ -z "$1" ] || { mkdir -p "$W/ven/lib/modules"; printf '\000\001vermagic=%s SMP preempt\000' "$1" > "$W/ven/lib/modules/wmt_drv.ko"; }
	printf 'UJC_TEST=1 UJC_VENMNT=%s\n. %s/common/twrp-common.sh\nwarn_modules 4.9.117\necho REACHED\n' "$W/ven" "$R" > "$W/run.sh"
	$SH "$W/run.sh" > "$W/out" 2>&1
}
modules_case 4.9.337; if grep -q WARNING "$W/out" && grep -q REACHED "$W/out"; then ok "modules of another kernel: said"; else ko "modules of another kernel"; fi
modules_case 4.9.117; if ! grep -q WARNING "$W/out" && grep -q REACHED "$W/out"; then ok "modules of this kernel: nothing said"; else ko "modules of this kernel"; fi
modules_case ""; if ! grep -q WARNING "$W/out" && grep -q REACHED "$W/out"; then ok "no module: nothing said"; else ko "no module"; fi

[ $FAIL = 0 ] && echo "all passed" || exit 1
