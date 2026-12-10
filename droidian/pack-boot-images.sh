#!/bin/bash
set -e
KDIR=/work/kernel-m34x
OUTDIR=$KDIR/out/KERNEL_OBJ
OUT=/out-images
mkdir -p "$OUT" /tmp/vboot_work/ramdisk_dlkm/lib/modules/0.0 /tmp/vboot_work/ramdisk_vendor /tmp/bootpkg /tmp/imgpkg

# 1. Extract bootpkg & imgpkg
dpkg-deb -x /work/packages/linux-bootimage-5.10-samsung-m34x_*.deb /tmp/bootpkg
dpkg-deb -x /work/packages/linux-image-5.10-samsung-m34x_*.deb /tmp/imgpkg

cp -v /tmp/bootpkg/boot/vbmeta.img-5.10-samsung-m34x "$OUT/vbmeta.img"

# 2. mkbootimg / mkdtboimg
MKBOOTIMG="$KDIR/kernel_build/mkbootimg/mkbootimg.py"
MKDTBOIMG="$KDIR/kernel_build/dtb/mkdtboimg.py"
[ ! -f "$MKBOOTIMG" ] && MKBOOTIMG=$(which mkbootimg)

# 3. Build dtb.img (Exynos format)
IN_DTB="$OUTDIR/arch/arm64/boot/dts/exynos/s5e8825.dtb"
python3 "$MKDTBOIMG" create "$OUT/dtb.img" --custom0=0x00000000 --custom1=0xff000000 --version=0 --page_size=2048 "$IN_DTB"

# 4. Build dtbo_m34x.img
DTBO_DIR="$OUTDIR/arch/arm64/boot/dts/exynos/samsung/m34x"
if ls "$DTBO_DIR"/*.dtbo >/dev/null 2>&1; then
  python3 "$MKDTBOIMG" create "$OUT/dtbo_m34x.img" --page_size=2048 \
    "$DTBO_DIR/m34x_eur_open_w00_r00.dtbo" --id=0x0 \
    "$DTBO_DIR/m34x_eur_open_w00_r01.dtbo" --id=0x1
fi

# 5. Build boot_droidian.img (Header v4, clean Image + Droidian halium initramfs lz4)
OUT_KERNEL="$OUTDIR/arch/arm64/boot/Image"
DROIDIAN_INITRAMFS="$OUTDIR/initramfs.default"
python3 "$MKBOOTIMG" --header_version 4 \
  --kernel "$OUT_KERNEL" \
  --ramdisk "$DROIDIAN_INITRAMFS" \
  --os_version 12.0.0 \
  --os_patch_level "2025-10" \
  --output "$OUT/boot_droidian.img"

# 6. Package kernel modules & vendor_boot_droidian.img (matching build-halium-kernel.sh)
DLKM_RAMDISK_DIR=/tmp/vboot_work/ramdisk_dlkm
MODULES_DIR="$DLKM_RAMDISK_DIR/lib/modules"
kmod_dir=$(find /tmp/imgpkg/lib/modules -mindepth 1 -maxdepth 1 -type d | head -n 1)
"$KDIR/kernel_build/scripts/gen_modules_load.sh" "$kmod_dir" /tmp/vboot_work/modules.load "$KDIR"

declare -A MODULE_MAP
while IFS= read -r path; do
  name=$(basename "$path")
  MODULE_MAP["$name"]="$path"
done < <(find /tmp/imgpkg/lib/modules -name "*.ko" -type f)

for module in $(cat /tmp/vboot_work/modules.load); do
  src="${MODULE_MAP[$module]:-}"
  if [ -n "$src" ] && [ -f "$src" ]; then
    cp -f "$src" "$MODULES_DIR/0.0/$module"
  fi
done

depmod 0.0 -b "$DLKM_RAMDISK_DIR"
cp -f /tmp/vboot_work/modules.load "$MODULES_DIR/0.0/modules.load"
mv "$MODULES_DIR/0.0"/* "$MODULES_DIR/"
rm -rf "$MODULES_DIR/0.0"

cd "$DLKM_RAMDISK_DIR"
find . | cpio --quiet -o -H newc -R root:root | lz4 -9cl > /tmp/vboot_work/ramdisk_dlkm.lz4

echo "buildtime_bootconfig=enable" > /tmp/vboot_work/bootconfig
AOSP_RAMDISK_DIR=/tmp/vboot_work/ramdisk_vendor
cp -rf "$KDIR/kernel_build/vboot_platform"/* "$AOSP_RAMDISK_DIR/"
cp -f "$KDIR/kernel_build/vboot_aosp/fstab.s5e8825" "$AOSP_RAMDISK_DIR/fstab.s5e8825"
cd "$AOSP_RAMDISK_DIR"
find . | cpio --quiet -o -H newc -R root:root | lz4 -9cl > /tmp/vboot_work/ramdisk_vendor.lz4

python3 "$MKBOOTIMG" --header_version 4 \
  --pagesize 4096 \
  --base 0x10000000 \
  --kernel_offset 0x00008000 \
  --ramdisk_offset 0x00000000 \
  --tags_offset 0x00000000 \
  --dtb_offset 0x01f00000 \
  --vendor_cmdline "bootconfig loop.max_part=7" \
  --vendor_boot "$OUT/vendor_boot_droidian.img" \
  --vendor_bootconfig /tmp/vboot_work/bootconfig \
  --dtb "$OUT/dtb.img" \
  --vendor_ramdisk /tmp/vboot_work/ramdisk_vendor.lz4 \
  --ramdisk_type dlkm \
  --ramdisk_name dlkm \
  --vendor_ramdisk_fragment /tmp/vboot_work/ramdisk_dlkm.lz4 \
  --os_version 12.0.0 \
  --os_patch_level "2025-10"

ls -lh "$OUT"
