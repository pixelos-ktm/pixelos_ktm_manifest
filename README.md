# PixelOS 17 (`seventeen`) for OnePlus Ace 6 (`ktm` / `PLQ110` / `OP6113L1`)

Local manifest, cloud build bootstrap (8 hard gates incl. AutoFDO & non-PAC audit), Android 17 private signing key generator, Cloudflare R2 / SourceForge OTA publishers, and post-flash verification toolkit for **OnePlus Ace 6 (`ktm`, SM8750)** running **PixelOS 17 (`seventeen` / Android 17)**.

> **重装系统迁移、AWS Spot 云端编译与 Cloudflare R2 发布？请直接阅读完整手册：[HANDOFF.md](./HANDOFF.md)。**

## Architecture Highlights
- **Pure Upstream PixelOS 17 (`seventeen`)**: Zero forks of `frameworks/base`, `vendor/lineage`, `vendor/custom`, `device/lineage/sepolicy`, or `hardware/oplus` — PixelOS 17 natively tracks `LineageOS 24.0` QCOM-CAF SM8750 HALs and `vendor/codeaurora/telephony`.
- **Fresh LineageOS 24.0 Device Tree Forks**:
  - `pixelos-ktm/device_oneplus_ktm` (`seventeen` @ `cba81d8`): `custom_ktm.mk`, aligned `release-keys` fingerprints, single `OP6113L1` OTA assert, stock ColorOS 16 `odm/bin/hw/ufcsd`, Ace 6 Aperture multi-camera + 4K60 overlay, `PixelOSUpdaterOverlayKtm` (`net.pixelos.ota`), `PixelOSThemingDefaultsOverlayKtm` (`home_wallpaper` Monet default).
  - `pixelos-ktm/device_oneplus_sm8750-common` (`seventeen` @ `55f180f`): Lineage `libperfmgr` Power HAL + 5 ADPF PID profiles (`persist.vendor.powerhal.disable` opt-out), Skia Graphite Vulkan, Android 17 Rust `mmd` 3-tier ZRAM (`lz4` + `zstd` + 2 GiB writeback capped at 1 GiB/day), mTHP 64KB, dynamic EROFS (`lz4hc,9` + block dedupe), F2FS `atgc,gc_merge`, MGLRU `min_ttl_ms=1000`, `cgroup/system/memory.min=384 MiB`, `oryon` CPU variant + `runtime` HWCAP (non-PAC `armv8-2a-dotprod`), flagship Dalvik Heap + core UI `speed` AOT, Wi-Fi 7 `11BE` hotspot, `health-service.oplus` SOH/cycle reporting, stock OPLUS Face Unlock (`ParanoidSense` disabled), and explicit `TARGET_KERNEL_CLANG_AUTOFDO_PROFILE` `android/` path fix.
- **Standard GKI Inline Kernel (`pixelos-ktm/kernel_oneplus_sm8750` `seventeen-bakasu` @ `56f73e4da8`)**:
  - Linux `6.6.164-android15-8-g2d6daf0b0524` (standard Android 15 GKI KMI release format, zero bare `-4k` / `+` / `-dirty` suffix);
  - Clang ThinLTO + AutoFDO + link-time MLGO + `-mtune=oryon-1`; BakaSU + SuSFS v2.4.0 + Stealth Hardening + Baseband Guard + NoMount + BORE 5.9.6 + ADIOS + BBRv3 + `fq` + NTSync + Droidspaces + AmneziaWG + zstd 1.5.7.
- **Primary Hosting & OTA (`https://pixelos.929652.xyz/`)**:
  - Cloudflare R2 CDN (`scripts/publish_ota_r2.sh`) with mandatory `MAX_KEEP_ROMS=2` retention (< 10 GB free tier), bilingual auto-sync portal (`ota-info/web/index.html`), and same-origin `ota.json` / `changelog.md`. SourceForge (`scripts/publish_ota_sf.sh`) kept as secondary fallback.
- **Production Private Signing Keys (Already Generated — Do NOT Regenerate!)**:
  - Existing permanent `PIXELOS-KTM` keyset (184 files, non-AOSP DN) is already in production and must be restored from offline backup to preserve seamless online A/B OTA updates. Only run `scripts/gen_pixelos_keys.sh` when starting a brand-new signing lineage from scratch.

## Quick Links
- Full operations & OS reinstall restore guide: **[HANDOFF.md](./HANDOFF.md)**
- Release roadmap & verified milestones: **[ROADMAP.md](./ROADMAP.md)**
- Live download portal: **https://pixelos.929652.xyz/**
