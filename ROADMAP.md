# PixelOS 17 (`ktm`) Roadmap & Release Checklist

## v1 Preparation (Repository & Upstream Verification — Completed)
- [x] **Upstream Kernel GKI Naming Migration (`meanlint/oneplus-ace6-ktm-bakasu-kernel` `7585de3`)**:
  - Switched compile-time `CONFIG_LOCALVERSION` to standard Android 15 GKI KMI format `-android15-8-g<12-char-sha>` (eliminates non-standard bare `-4k` suffix)
  - Bumped LineageOS kernel baseline to `6.6.164` (`2d6daf0b0524`, Dec 2026 ASB + `android15-6.6-lts`)
  - CI build & formal Release verified green (`6.6.164-android15-8-g2d6daf0b0524`)
- [x] **Independent `pixelos-ktm` Organization Setup (Zero `yaap-ktm` Dependency)**:
  - `pixelos-ktm/device_oneplus_sm8750-common` (`seventeen`): forked fresh from `LineageOS` `lineage-24.0`; opted out of `ParanoidSense` (`TARGET_PROVIDES_FACE_UNLOCK_HAL := true`), kept OPLUS Face Unlock Settings overlay, dropped `OplusDoze`, added `/sys/class/oplus_chg/battery/fast_charge;1` OEM fast-charge detection + `vendor_sysfs_usb_supply` SELinux rule
  - `pixelos-ktm/device_oneplus_ktm` (`seventeen`): forked fresh from `LineageOS` `lineage-24.0`; `custom_ktm.mk` with aligned `BuildSystemFingerprint`, RKP properties, single `OP6113L1` OTA assert, stock ColorOS 16 `odm/bin/hw/ufcsd`, official Ace 6 Aperture multi-camera + 4K60 overlay, PixelOS native refresh rate preserved, `PixelOSUpdaterOverlayKtm` for `net.pixelos.ota`
  - `pixelos-ktm/kernel_oneplus_sm8750` (`seventeen-bakasu`): independent fork + `sync-upstream-bakasu.yml` retaining `CONFIG_LOCALVERSION="-android15-8-g<12-char-sha>"`
  - `pixelos-ktm/pixelos_ktm_manifest` (`seventeen`): minimal 20-line `ktm.xml`, full Android 17 `gen_pixelos_keys.sh`, `cloud_build_pixelos.sh`, `aws_spot_launch.sh`, `gen_ota_json.py` (PixelOS 17 `NetworkUpdate.kt` schema), SourceForge publisher, `local_verify_device.sh`, and `HANDOFF.md`
  - `pixelos-ktm/ota-info` (`main`): initialized for `net.pixelos.ota`

---

## v1 First Build & Real-Device Verification (Next — On Build/Signing Machine)
- [ ] Generate permanent `PIXELOS-KTM` Android 17 private signing keyset (`~/.pixelos-ktm-keys/`) via `scripts/gen_pixelos_keys.sh` and back up offline
- [ ] Create SourceForge project `pixelos-ktm` (or configure `SF_PROJECT`) and stage SSH key
- [ ] Launch AWS Spot 64-vCPU instance (`c7i.16xlarge` / `m7i.16xlarge` + 550 GB gp3 EBS, or `i7i.12xlarge` local NVMe) and build `custom_ktm-cp2a-user` (`m pixelos`)
- [ ] Verify post-build cloud gates: `check_keys.py` clean, `boot.img` banner `6.6.164-android15-8-g2d6daf0b0524`, `ro.system.build.fingerprint == ro.vendor.build.fingerprint`, `release-keys`, `odm/bin/hw/ufcsd` present, `ims-ext-common.jar` present
- [ ] Clean-flash v1 on OnePlus Ace 6 (`PLQ110`) and run `scripts/local_verify_device.sh check`:
  - [ ] CMCC 5G NR SA outbound + inbound voice calls (0 `org.codeaurora.ims` crashes)
  - [ ] Full partition fingerprint match + `release-keys` + `Enforcing` + 0 AVC denials
  - [ ] Stock OPLUS Face Unlock enrollment & unlock + Ultrasonic UDFPS
  - [ ] SUPERVOOC / UFCS / PD fast charging + lockscreen "Charging rapidly" + `ufcsd` running
  - [ ] Aperture multi-camera + 4K60 video; native PixelOS Refresh Rate (120Hz default, 165Hz selectable)
  - [ ] PixelOS native `SpoofManager` (PIF + Keybox) -> Play Integrity 3 greens (`BASIC + DEVICE + STRONG`), Native Detector, Hang Seng Bank (`com.hangseng.rbmobile`)
  - [ ] Publish v1 to SourceForge + `pixelos-ktm/ota-info` and verify `Settings -> System -> System update`

---

## Standard Pre-Rebuild Sync Policy (Mandatory Before Every Release)
1. **PixelOS 17 upstream**: `repo sync` pulls latest `PixelOS-AOSP` (`seventeen`) cleanly (zero upstream forks!).
2. **LineageOS `lineage-24.0` upstream**: Rebase `pixelos-ktm/{device_oneplus_ktm,device_oneplus_sm8750-common}` onto latest `LineageOS/lineage-24.0`.
3. **Kernel stack**: Trigger `.github/workflows/sync-upstream-bakasu.yml` in `pixelos-ktm/kernel_oneplus_sm8750` (auto-syncs `LineageOS` kernel + `meanlint/oneplus-ace6-ktm-bakasu-kernel` + `BakaSU` + `SuSFS` + GKI `CONFIG_LOCALVERSION`).
