#!/bin/bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ZIP="$DIR/droidian-rootfs.zip"
IMG="$DIR/rootfs_m34x.img"
CFG_DEB=$(ls -1 "$DIR"/adaptation-samsung-m34x-configs_*_arm64.deb | head -n1)
META_DEB=$(ls -1 "$DIR"/adaptation-samsung-m34x_*_arm64.deb | grep -v configs | head -n1)

if [ ! -f "$ZIP" ]; then
    echo "ERROR: Missing $ZIP" >&2
    exit 1
fi
if [ ! -f "$CFG_DEB" ] || [ ! -f "$META_DEB" ]; then
    echo "ERROR: Missing adaptation-samsung-m34x*.deb in $DIR" >&2
    exit 1
fi

if [ "${1:-}" = "--fresh" ] || [ ! -f "$IMG" ]; then
    echo "[1/5] Extracting data/rootfs.img -> $IMG ..."
    unzip -p "$ZIP" data/rootfs.img > "$IMG"
else
    echo "[1/5] Using existing $IMG (pass --fresh to re-extract from zip)"
fi

STAGE="$(mktemp -d "$DIR/.stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
ROOT="$STAGE/root"
mkdir -p "$ROOT"

echo "[2/5] Unpacking adaptation .deb packages into staging ..."
distrobox-host-exec podman run --rm \
    -v "$DIR:/work:Z" \
    docker.io/library/debian:bookworm-slim \
    bash -c "dpkg-deb -x '/work/$(basename "$CFG_DEB")' '/work/$(basename "$STAGE")/root' && dpkg-deb -x '/work/$(basename "$META_DEB")' '/work/$(basename "$STAGE")/root'"

echo "[3/5] Applying adaptation-samsung-m34x-configs postinst changes ..."
mkdir -p "$ROOT/var/lib/lxc/android" "$ROOT/etc/pulse" "$ROOT/usr/local/bin" "$ROOT/root"
mkdir -p "$ROOT/etc/systemd/system/multi-user.target.wants"

# Patch /var/lib/lxc/android/config
LXC_CFG="$ROOT/var/lib/lxc/android/config"
debugfs -R "cat /var/lib/lxc/android/config" "$IMG" > "$LXC_CFG" 2>/dev/null
sed -i 's|lxc.mount.entry = /odm odm bind bind,optional 0 0|lxc.mount.entry = tmpfs odm tmpfs ro,mode=0755 0 0|' "$LXC_CFG"
grep -q 'lxc.cap.drop = sys_boot' "$LXC_CFG" || echo 'lxc.cap.drop = sys_boot' >> "$LXC_CFG"
grep -q 'm34x-disabled-bpfloader.rc' "$LXC_CFG" || {
    echo 'lxc.mount.entry = /etc/systemd/system/m34x-disabled-bpfloader.rc system/etc/init/bpfloader.rc none bind,ro,optional 0 0' >> "$LXC_CFG"
    echo 'lxc.mount.entry = /etc/systemd/system/m34x-vndservicemanager.rc vendor/etc/init/vndservicemanager.rc none bind,ro,optional 0 0' >> "$LXC_CFG"
    echo 'lxc.mount.entry = /etc/systemd/system/m34x-disabled-tee.rc vendor/etc/init/android.hardware.gatekeeper@1.0-service.rc none bind,ro,optional 0 0' >> "$LXC_CFG"
    echo 'lxc.mount.entry = /etc/systemd/system/m34x-disabled-vk.rc vendor/etc/init/vaultkeeper_common.rc none bind,ro,optional 0 0' >> "$LXC_CFG"
}
grep -q 'vendor_lib64' "$LXC_CFG" || echo 'lxc.mount.entry = overlay vendor/lib64 overlay lowerdir=/etc/systemd/system/m34x-cfg/vendor_lib64:/android/vendor/lib64 0 0' >> "$LXC_CFG"
chmod 0644 "$LXC_CFG"

# Install PulseAudio default.pa, phoc wrapper, droidian-camera.conf
cp "$ROOT/usr/share/adaptation-samsung-m34x/default.pa" "$ROOT/etc/pulse/default.pa"
chmod 0644 "$ROOT/etc/pulse/default.pa"

cp "$ROOT/usr/share/adaptation-samsung-m34x/phoc-wrapper" "$ROOT/usr/local/bin/phoc"
chmod 0755 "$ROOT/usr/local/bin/phoc"

cp "$ROOT/usr/share/adaptation-samsung-m34x/droidian-camera.conf" "$ROOT/etc/droidian-camera.conf"
chmod 0644 "$ROOT/etc/droidian-camera.conf"

# Copy .debs into /root/ inside the image for optional on-device dpkg registration
cp "$CFG_DEB" "$META_DEB" "$ROOT/root/"
chmod 0644 "$ROOT/root/"*.deb

# Enable m34x services and mask crash-inducing Exynos power/sleep services
for svc in m34x-abox-mixer.service m34x-android-audio-hal.service m34x-call-audio.service m34x-powerkey.service m34x-gnss-fix.service m34x-ril-setup.service; do
    ln -sf "/etc/systemd/system/$svc" "$ROOT/etc/systemd/system/multi-user.target.wants/$svc"
done
ln -sf /dev/null "$ROOT/etc/systemd/system/mobile-power-saver.service"
ln -sf /dev/null "$ROOT/etc/systemd/system/android-cpuset.service"
for tgt in sleep.target suspend.target hibernate.target hybrid-sleep.target; do
    ln -sf /dev/null "$ROOT/etc/systemd/system/$tgt"
done

# Patch UPower.conf from image to disable critical-battery / lid-switch shutdown
if debugfs -R "cat /etc/UPower/UPower.conf" "$IMG" > "$STAGE/UPower.conf" 2>/dev/null && [ -s "$STAGE/UPower.conf" ]; then
    mkdir -p "$ROOT/etc/UPower"
    sed -e 's/^#\?IgnoreLid=.*/IgnoreLid=true/' \
        -e 's/^#\?UsePercentageForPolicy=.*/UsePercentageForPolicy=false/' \
        -e 's/^#\?PercentageCritical=.*/PercentageCritical=0/' \
        -e 's/^#\?PercentageAction=.*/PercentageAction=0/' \
        -e 's/^#\?CriticalPowerAction=.*/CriticalPowerAction=Ignore/' \
        "$STAGE/UPower.conf" > "$ROOT/etc/UPower/UPower.conf"
fi

# Patch /usr/sbin/ofonod from image (open_channel_cb GSList UAF fix)
if [ -x "$ROOT/usr/lib/adaptation-samsung-m34x/patch-ofonod.py" ]; then
    if debugfs -R "dump /usr/sbin/ofonod $STAGE/ofonod" "$IMG" >/dev/null 2>&1 && [ -s "$STAGE/ofonod" ]; then
        python3 "$ROOT/usr/lib/adaptation-samsung-m34x/patch-ofonod.py" "$STAGE/ofonod" || true
        mkdir -p "$ROOT/usr/sbin"
        mv "$STAGE/ofonod" "$ROOT/usr/sbin/ofonod"
        chmod 0755 "$ROOT/usr/sbin/ofonod"
    fi
fi

echo "[4/5] Injecting staged files into $IMG via debugfs ..."
CMDS="$STAGE/debugfs.cmds"
: > "$CMDS"

# Directories (sorted so parents come first)
find "$ROOT" -mindepth 1 -type d | sort | while read -r d; do
    rel="${d#$ROOT}"
    echo "mkdir $rel" >> "$CMDS"
    echo "set_inode_field $rel uid 0" >> "$CMDS"
    echo "set_inode_field $rel gid 0" >> "$CMDS"
done

# Regular files
find "$ROOT" -mindepth 1 -type f | sort | while read -r f; do
    rel="${f#$ROOT}"
    echo "rm $rel" >> "$CMDS"
    echo "write $f $rel" >> "$CMDS"
    echo "set_inode_field $rel uid 0" >> "$CMDS"
    echo "set_inode_field $rel gid 0" >> "$CMDS"
done

# Symlinks
find "$ROOT" -mindepth 1 -type l | sort | while read -r l; do
    rel="${l#$ROOT}"
    target="$(readlink "$l")"
    echo "rm $rel" >> "$CMDS"
    echo "symlink $rel $target" >> "$CMDS"
done

# Ensure droidian user dconf directory exists with proper ownership
cat >> "$CMDS" << 'DCONF_EOF'
mkdir /home/droidian/.config
set_inode_field /home/droidian/.config uid 32011
set_inode_field /home/droidian/.config gid 32011
mkdir /home/droidian/.config/dconf
set_inode_field /home/droidian/.config/dconf uid 32011
set_inode_field /home/droidian/.config/dconf gid 32011
DCONF_EOF

debugfs -w -f "$CMDS" "$IMG" >/dev/null 2>&1 || true

echo "[5/5] Verifying ext4 filesystem integrity with e2fsck ..."
e2fsck -fy "$IMG"

echo "DONE: $IMG ($(ls -lh "$IMG" | awk '{print $5}'))"
