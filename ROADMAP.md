# PixelOS 17 (`ktm`) Roadmap & Release Checklist

## Phase 0: Repository Setup & Upstream Alignment (Completed)
- [x] Standard Android 15 GKI naming & Linux `6.6.164` (`2d6daf0b0524`) baseline
- [x] Independent `pixelos-ktm` organization setup (zero `yaap-ktm` dependency, zero upstream framework forks)
- [x] `pixelos-ktm/device_oneplus_sm8750-common`, `device_oneplus_ktm`, `kernel_oneplus_sm8750`, `pixelos_ktm_manifest`, `ota-info` initialized

---

## Phase 1: Initial Release & Optimization Rollout (Completed — 2026-12-14 to 2026-12-16)
- [x] Permanent `PIXELOS-KTM` Android 17 signing keyset generated (`~/.pixelos-ktm-keys/`, 184 files, non-AOSP DN) — backed up offline
- [x] Initial build `PixelOS_ktm-17.0-20261214-1221-UNOFFICIAL.zip` built, verified, and published
- [x] Optimization build `PixelOS_ktm-17.0-20261215-1542-UNOFFICIAL.zip` (`3,990,007,152` B, SHA-256 `26ded5e7637ed4839d6f95538584bddabf17adc376442bfedc1df2e5b480483b`):
  - [x] `libperfmgr` Power HAL + 5 ADPF PID profiles (SEPolicy `sys_nice`/`setsched` fixed in `1c3bb82`, `persist.vendor.powerhal.disable` opt-out)
  - [x] Skia Graphite Vulkan RenderEngine + precompiled cache
  - [x] Android 17 Rust `mmd` 3-tier ZRAM (`lz4` + `zstd` + 2 GiB writeback capped at 1 GiB/day, `zram0` handoff fixed in `1c3bb82`)
  - [x] mTHP 64KB (`always`), EROFS (`lz4hc,9` + block dedupe), F2FS `atgc,gc_merge`, MGLRU `min_ttl_ms=1000`, `cgroup/system/memory.min=384 MiB`, `oryon` + `runtime` HWCAP, `health-service.oplus` SOH/cycles, Monet `home_wallpaper` fix
  - [x] 8/8 build gates + 10/10 live Ace 6 checks PASS (0 crashes, 0 feature AVC denials)
  - [x] AWS EC2 Spot instances & 550 GB EBS volume destroyed and audited (`0/0/0/0/0` residue in `ap-southeast-3`)
- [x] Primary hosting migrated from SourceForge (FRS SSH outage) to **Cloudflare R2 CDN** (`https://pixelos.929652.xyz/`)
  - [x] `scripts/publish_ota_r2.sh` deployed with mandatory `MAX_KEEP_ROMS=2` retention (< 10 GB free tier)
  - [x] Bilingual auto-sync portal (`ota-info/web/index.html`) live with same-origin `ota.json`, `changelog.md`, commit-SHA companion labels (`ee6f4c6d` / `d18aecb`), and `ARB = 1` firmware notice
  - [x] Community posts published on XDA and CoolApk

---

## Post-Release Feedback Closure (Completed — 2026-12-21 to 2026-12-23)
- [x] **XDA Bug #1 (AutoFDO skipped during ROM build)**:
  - Root cause: upstream `vendor/lineage/config/BoardConfigKernel.mk` defaults `TARGET_KERNEL_CLANG_AUTOFDO_PROFILE` without the `android/` prefix.
  - Fixed in `device_oneplus_sm8750-common@55f180f` (explicitly points to `$(TARGET_KERNEL_SOURCE)/android/gki/aarch64/afdo/kernel.afdo`).
  - Added hard build gate in `pixelos_ktm_manifest@0bf8bf4` (`cloud_build_pixelos.sh` Check 1/8 exits non-zero if `kernel.afdo` or `-fprofile-sample-use` is missing).
  - Verified standalone CI kernel (`v6.6.164-full-20261214-1759`) running real AutoFDO live on Ace 6.
- [x] **XDA Bug #2 (HDR10 / Dolby Vision tone mapping)**:
  - Verified live on Ace 6 (`trim_slope` DV Profile 8.1 RPU steps cleanly) and confirmed by reporter on official Dolby Labs 4K Profile 5 & 8.1 reference clips.
  - Closed as non-ROM issue (Infinity X 3.12 had DV disabled; MKV source + MX Player HW+ caused the mismatch). Display/Dolby stack kept aligned with upstream.

---

## Next Milestone: Monthly ASB / LineageOS 24.0 Rebase Build
- [ ] Restore `~/.pixelos-ktm-keys/` and credentials on reinstalled btrfs workstation (do NOT regenerate keys)
- [ ] Trigger `kernel_oneplus_sm8750` `Sync Upstream Kernel & BakaSU Stack` workflow
- [ ] Rebase `device_oneplus_ktm` & `device_oneplus_sm8750-common` onto latest `LineageOS/lineage-24.0` (preserving `55f180f` AutoFDO fix)
- [ ] Build next monthly release (first ROM build shipping real AutoFDO in `boot.img`), pass 8/8 gates (incl. Check 1/8 AutoFDO hard gate)
- [ ] Publish to Cloudflare R2 (`MAX_KEEP_ROMS=2` enforced), update `ota-info`, destroy all AWS resources (`0/0/0/0/0`), verify seamless online A/B OTA

---

## Standard Pre-Rebuild Sync Policy (Mandatory Before Every Release)
1. **PixelOS 17 upstream**: `repo sync` pulls latest `PixelOS-AOSP` (`seventeen`) cleanly (zero upstream forks).
2. **LineageOS `lineage-24.0` upstream**: Rebase `pixelos-ktm/{device_oneplus_ktm,device_oneplus_sm8750-common}` onto latest `LineageOS/lineage-24.0`.
3. **Kernel stack**: Trigger `.github/workflows/sync-upstream-bakasu.yml` in `pixelos-ktm/kernel_oneplus_sm8750` before launching AWS build.
