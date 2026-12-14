# Samsung Galaxy M34 5G (`m34x` / `SM-M346B2`) — Droidian Bringup & Fixes

All fixes required to run Droidian (`api32` / Halium 12, Phosh) daily on `m34x` (`s5e8825` / Exynos 1280):

## 1. Kernel, Boot & DTBO
- **Kernel:** `5.10.274` Halium kernel (`v1.0-m34x` release assets: `boot_droidian_floppy.img`, `vendor_boot_nobooster.img`, `dtbo_m34x.img`).
- **`initramfs` (`patch-droidian-initrd.sh`):**
  - Exports `/proc/cmdline` module parameters into `/etc/modprobe.d/cmdline.conf` (`mcd-panel.boot_panel_id=...` fix for display panel detection).
  - Populates `/dev/disk/by-partlabel` via `/sys/class/block/*/uevent` and mounts `devtmpfs`, `/dev/mapper`, `/fstab.s5e8825`, and `console=ram -> tty0` bind.
- **`vendor_boot_nobooster.img`:** Strips `input_booster_lkm.ko` from `vendor_boot` `dlkm` ramdisk (paired with `/etc/modprobe.d/blacklist-m34x.conf`).
- **`dtbo_m34x.img`:** Entry `[1]` uses `id=0x0, rev=0x0, c0=0x1, c1=0x20` to satisfy the Samsung Exynos bootloader DTBO check.

## 2. Rootfs & Adaptation (`encipherdev/adaptation-samsung-m34x`)
- **Power Key & Sudden Shutdown Fix:**
  - `/etc/systemd/logind.conf.d/99-droidian-powerkey.conf`: ignores short power key press, maps long press to `poweroff`.
  - `/etc/UPower/UPower.conf`: sets `IgnoreLid=true`, `UsePercentageForPolicy=false`, `PercentageCritical=0`, `PercentageAction=0`, `CriticalPowerAction=Ignore`.
  - Masks `sleep.target`, `suspend.target`, `hibernate.target`, `hybrid-sleep.target`, `mobile-power-saver.service`, `android-cpuset.service`.
- **NetworkManager / LXC Ordering:**
  - `/etc/systemd/system/NetworkManager.service.d/after-android.conf`: `After=lxc@android.service` + `Wants=lxc@android.service` prevents `rtnl_lock` / `firmware_fallback_sysfs` PID 1 freeze.
- **Mobile Data / RIL / oFono:**
  - `m34x-ril-setup.service`: copies `/android/vendor/lib64/libsec-ril.so` to `/etc/systemd/system/m34x-cfg/vendor_lib64/libsec-ril-impl.so` before `lxc@android.service` starts (required by the `libsec-ril.so` SMSC shim).
  - `/usr/lib/adaptation-samsung-m34x/patch-ofonod.py` + `/etc/apt/apt.conf.d/99-m34x-ofono-patch`: fixes the `open_channel_cb` `GSList` use-after-free `SIGSEGV` in `ofono 1.29` (`0xc001c`) when `iccOpenLogicalChannel` returns `MISSING_RESOURCE`.
  - **Mobile Data APN (NetworkManager):** Add your carrier's GSM connection profile if not auto-created by UI:
    ```bash
    nmcli connection add type gsm ifname "*" con-name "Mobile Data" apn "<your-apn>" connection.autoconnect yes
    nmcli connection up "Mobile Data"
    ```
- **Phosh / dconf:** Ensures `/home/droidian/.config/dconf` exists with `32011:32011` ownership.
- **Camera (`qt5-cameraplugin-aal`):** Diverts `/usr/lib/aarch64-linux-gnu/qt5/plugins/mediaservice/libgstcamerabin.so` out of Qt5's `mediaservice/` plugin directory so `droidian-camera` loads `libaalcamera.so` instead of `gstreamercamerabin`.

## 3. Preparing a Fresh Rootfs Image
```bash
./prepare-rootfs-m34x.sh <rootfs.img> <adaptation-dir> <modules.tar.gz>
```
