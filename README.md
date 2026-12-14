# PixelOS 17 (`seventeen`) for OnePlus Ace 6 (`ktm` / `PLQ110` / `OP6113L1`)

Local manifest, cloud build bootstrap, Android 17 private signing key generator, PixelOS 17 `net.pixelos.ota` publisher, and post-flash verification toolkit for **OnePlus Ace 6 (`ktm`, SM8750)** running **PixelOS 17 (`seventeen` / Android 17)**.

> **迁移到另一台设备执行私钥生成、AWS Spot 云端编译与 OTA 发布？请直接阅读完整操作手册：[HANDOFF.md](./HANDOFF.md)。**

## Architecture Highlights
- **Pure Upstream PixelOS 17 (`seventeen`)**: Zero forks of `frameworks/base`, `vendor/lineage`, `vendor/custom`, `device/lineage/sepolicy`, or `hardware/oplus` — PixelOS 17 natively tracks `LineageOS 24.0` QCOM-CAF SM8750 HALs and `vendor/codeaurora/telephony` (natively resolving the `org.codeaurora.ims` call crash).
- **Fresh LineageOS 24.0 Device Tree Forks**:
  - `pixelos-ktm/device_oneplus_ktm` (`seventeen`): `custom_ktm.mk`, aligned `BuildSystemFingerprint`, single `OP6113L1` OTA assert, stock ColorOS 16 `odm/bin/hw/ufcsd`, official Ace 6 Aperture multi-camera + 4K60 overlay, native PixelOS 17 `Updater` (`net.pixelos.ota`) overlay.
  - `pixelos-ktm/device_oneplus_sm8750-common` (`seventeen`): `TARGET_PROVIDES_FACE_UNLOCK_HAL := true` (disables conflicting `ParanoidSense`), preserved OPLUS Face Unlock enrollment Settings overlay, OPLUS unified OEM fast-charge detection (`/sys/class/oplus_chg/battery/fast_charge;1` + `vendor_sysfs_usb_supply` SELinux rule), advanced reboot, dropped `OplusDoze`.
- **Standard GKI Inline Kernel (`pixelos-ktm/kernel_oneplus_sm8750` `seventeen-bakasu`)**:
  - Linux `6.6.164-android15-8-g<12-char-sha>` (standard Android 15 GKI KMI release format, zero bare `-4k` / `+` / `-dirty` suffix);
  - Auto-synced from `LineageOS/android_kernel_oneplus_sm8750` + `meanlint/oneplus-ace6-ktm-bakasu-kernel`: BakaSU + SuSFS + Stealth Hardening + Baseband Guard + NoMount + NTSync + Droidspaces + AmneziaWG + zstd 1.5.7.
- **Full Android 17 Private Signing**: Complete `vendor/lineage-priv/keys/` (base keys + ~75 APEX override certs) generated with a custom non-AOSP Subject DN via `scripts/gen_pixelos_keys.sh` and audited post-build by `check_keys.py`.

## Quick Start (Summary)
See **[HANDOFF.md](./HANDOFF.md)** for complete step-by-step instructions.

1. Generate permanent private keys once on your secure machine:
   ```bash
   bash scripts/gen_pixelos_keys.sh "$HOME/.pixelos-ktm-keys"
   ```
2. Launch a 64-vCPU AWS Spot Ubuntu 24.04 instance:
   ```bash
   bash scripts/aws_spot_launch.sh launch ap-southeast-3 c7i.16xlarge
   ```
3. Stage keys to remote RAM (`/dev/shm/pixelos-keys/`) and run the cloud build inside `tmux`:
   ```bash
   curl -fsSL https://raw.githubusercontent.com/pixelos-ktm/pixelos_ktm_manifest/seventeen/scripts/cloud_build_pixelos.sh | bash -s -- user
   ```
