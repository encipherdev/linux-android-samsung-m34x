#!/bin/bash
set -e
KDIR=/work/kernel-m34x
OUTDIR=$KDIR/out/KERNEL_OBJ
OUT=/out-images

rm -rf /tmp/ird
mkdir -p /tmp/ird
cd /tmp/ird
lz4 -dc "$OUTDIR/initramfs.default" | cpio -idmu 2>/dev/null

python3 - <<'PYEOF'
from pathlib import Path

p = Path("scripts/halium")
txt = p.read_text()

# 1. Add /dev/mapper lookup in mount_android_partitions()
old_lookup = '''\t\t# In case fstab provides /dev/mmcblk0p* lines
\t\tpath="/dev/$label"
\t\tfor dir in by-partlabel by-name by-label by-path by-uuid by-partuuid by-id; do'''

new_lookup = '''\t\t# In case fstab provides /dev/mmcblk0p* lines or dynamic partitions (/dev/mapper)
\t\tpath="/dev/$label"
\t\tif [ -e "/dev/mapper/$label$ab_slot_suffix" ]; then
\t\t\tpath="/dev/mapper/$label$ab_slot_suffix"
\t\telif [ -e "/dev/mapper/$label" ]; then
\t\t\tpath="/dev/mapper/$label"
\t\telse
\t\tfor dir in by-partlabel by-name by-label by-path by-uuid by-partuuid by-id; do'''

assert old_lookup in txt, "Could not find mount_android_partitions lookup block"
txt = txt.replace(old_lookup, new_lookup, 1)

old_done = '''\t\t\telif [ -e "/dev/disk/$dir/$label" ]; then
\t\t\t\tpath="/dev/disk/$dir/$label"
\t\t\t\tbreak
\t\t\tfi
\t\tdone'''

new_done = '''\t\t\telif [ -e "/dev/disk/$dir/$label" ]; then
\t\t\t\tpath="/dev/disk/$dir/$label"
\t\t\t\tbreak
\t\t\tfi
\t\tdone
\t\tfi'''

assert old_done in txt, "Could not find end of disk lookup loop"
txt = txt.replace(old_done, new_done, 1)

# 2. Fix load_kernel_modules() to strip .ko, run depmod -a, and not abort on sibling modules
old_load = '''\t\tcat $module_list | while read line; do
\t\t\tset -- $line
\t\t\t# Skip commented entries
\t\t\t[ "$1" = "#" ] && continue
\t\t\ttell_kmsg "Loading module $1"
\t\t\tmodprobe -a "$1"
\t\tdone'''

new_load = '''\t\tif [ ! -f modules.dep.bin ] && command -v depmod >/dev/null 2>&1; then
\t\t\ttell_kmsg "Generating modules.dep.bin via depmod"
\t\t\tdepmod -a || true
\t\tfi
\t\tcat $module_list | tr -d '\\r' | while read line; do
\t\t\tset -- $line
\t\t\t[ -z "$1" ] && continue
\t\t\t[ "$1" = "#" ] && continue
\t\t\tmodname="${1%.ko}"
\t\t\tmodname="${modname##*/}"
\t\t\tmodprobe -a "$modname" || tell_kmsg "modprobe warning for $1"
\t\tdone'''

assert old_load in txt, "Could not find load_kernel_modules loop"
txt = txt.replace(old_load, new_load, 1)

# 3. Fallback to /fstab.s5e8825 from vendor_boot when generic Halium GSI has no device fstab
old_mount_android = '\t\tmount_android_partitions "${rootmnt}/var/lib/lxc/android/rootfs/fstab*" ${rootmnt}/android ${rootmnt}/userdata'
new_mount_android = '''\t\tif ls ${rootmnt}/var/lib/lxc/android/rootfs/fstab* >/dev/null 2>&1; then
\t\t\tmount_android_partitions "${rootmnt}/var/lib/lxc/android/rootfs/fstab*" ${rootmnt}/android ${rootmnt}/userdata
\t\telif [ -f /fstab.s5e8825 ]; then
\t\t\tmount_android_partitions "/fstab.s5e8825" ${rootmnt}/android ${rootmnt}/userdata
\t\tfi'''
if old_mount_android in txt:
    txt = txt.replace(old_mount_android, new_mount_android, 1)

p.write_text(txt)
print("Patched scripts/halium successfully!")

# 4. Patch /init for Samsung sboot console=ram (dss-1 write-only -> ENODEV on /dev/console)
init_p = Path("init")
itxt = init_p.read_text()
old_validate = '''validate_init() {
\trun-init -n "${rootmnt}" "${1}"
}'''
new_validate = '''# Samsung sboot passes console=ram (dss-1 write-only), which makes open(/dev/console) return ENODEV.
# Bind tty0 to console if /dev/console cannot be opened for read/write.
if ! sh -c "exec <${rootmnt}/dev/console >/dev/null 2>&1" 2>/dev/null; then
\tif [ -e "${rootmnt}/dev/tty0" ]; then
\t\tmount --bind "${rootmnt}/dev/tty0" "${rootmnt}/dev/console" 2>/dev/null || true
\tfi
fi
mkdir -p /dev
if [ -e "${rootmnt}/dev/console" ] && ! sh -c "exec </dev/console >/dev/null 2>&1" 2>/dev/null; then
\t[ -e /dev/console ] || cp -a "${rootmnt}/dev/console" /dev/console 2>/dev/null || true
\tmount --bind "${rootmnt}/dev/console" /dev/console 2>/dev/null || true
fi

validate_init() {
\trun-init -n "${rootmnt}" "${1}"
}'''
assert old_validate in itxt, "Could not find validate_init in /init"
itxt = itxt.replace(old_validate, new_validate, 1)
init_p.write_text(itxt)
print("Patched /init console=ram -> tty0 fallback successfully!")
PYEOF

mkdir -p dev
[ -e dev/console ] || mknod -m 600 dev/console c 5 1
[ -e dev/null ] || mknod -m 666 dev/null c 1 3

find . | cpio --quiet -o -H newc -R root:root | lz4 -9cl > /tmp/initramfs-m34x-droidian.lz4

MKBOOTIMG="$KDIR/kernel_build/mkbootimg/mkbootimg.py"
[ ! -f "$MKBOOTIMG" ] && MKBOOTIMG=$(which mkbootimg)

python3 "$MKBOOTIMG" --header_version 4 \
  --kernel "$OUTDIR/arch/arm64/boot/Image" \
  --ramdisk /tmp/initramfs-m34x-droidian.lz4 \
  --os_version 12.0.0 \
  --os_patch_level "2025-10" \
  --output "$OUT/boot_droidian.img"

ls -lh "$OUT/boot_droidian.img"
