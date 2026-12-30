#!/usr/bin/env bash
# Cloud build bootstrap script for Ubuntu 24.04 LTS (AWS EC2 Spot) — PixelOS 17 QPR2 (17.2, custom_ktm)
# Usage:
#   bash cloud_build_pixelos.sh [user|userdebug] [workspace_dir]
set -euo pipefail

VARIANT="${1:-user}"
WORK_DIR="${2:-$HOME/pixelos}"
KTM_MANIFEST_URL="${KTM_MANIFEST_URL:-https://raw.githubusercontent.com/pixelos-ktm/pixelos_ktm_manifest/seventeen-qpr2/ktm.xml}"

cleanup_secrets() {
  echo "=== [Cleanup] Shredding staged signing/upload keys from RAM & source tree ==="
  if [ -d "/dev/shm/pixelos-keys" ]; then
    find /dev/shm/pixelos-keys -type f -exec shred -u {} + 2>/dev/null || rm -rf /dev/shm/pixelos-keys
    rm -rf /dev/shm/pixelos-keys
  fi
  if [ -d "$WORK_DIR/vendor/lineage-priv/keys" ]; then
    find "$WORK_DIR/vendor/lineage-priv/keys" -type f -exec shred -u {} + 2>/dev/null || rm -rf "$WORK_DIR/vendor/lineage-priv/keys"
    rm -rf "$WORK_DIR/vendor/lineage-priv/keys"
  fi
  if [ -f "/dev/shm/sf_key" ]; then
    shred -u /dev/shm/sf_key 2>/dev/null || rm -f /dev/shm/sf_key
  fi
}
trap cleanup_secrets EXIT

echo "=== [1/6] Mounting instance NVMe store (if present) ==="
NVME_DEV=$(lsblk -dpno NAME,TYPE,MOUNTPOINT | awk '$2=="disk" && $3=="" && $1 ~ /nvme/ {print $1}' | while read -r d; do
  if ! lsblk -no MOUNTPOINT "$d" | grep -q '/'; then
    echo "$d"
    break
  fi
done || true)

if [ -n "${NVME_DEV:-}" ] && [ ! -d "$WORK_DIR/.repo" ]; then
  echo "Found unmounted NVMe disk: $NVME_DEV -> formatting ext4 and mounting to $WORK_DIR"
  sudo mkfs.ext4 -F -m 0 -O ^has_journal "$NVME_DEV"
  sudo mkdir -p "$WORK_DIR"
  sudo mount -o noatime,nodiratime "$NVME_DEV" "$WORK_DIR"
  sudo chown -R "$(id -u):$(id -g)" "$WORK_DIR"
else
  mkdir -p "$WORK_DIR"
fi

df -h "$WORK_DIR"

echo "=== [2/6] Installing Ubuntu 24.04 AOSP/PixelOS build dependencies ==="
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
  bc bison build-essential ccache curl flex g++-multilib gcc-multilib git git-lfs \
  gnupg gperf imagemagick lib32ncurses-dev lib32readline-dev lib32z1-dev \
  libelf-dev liblz4-tool libncurses6 libncurses-dev libsdl1.2-dev libssl-dev \
  libxml2 libxml2-utils lzop pngcrush rsync schedtool squashfs-tools tmux xsltproc \
  zip zlib1g-dev python3 python-is-python3

git lfs install
mkdir -p "$HOME/bin"
if [ ! -x "$HOME/bin/repo" ]; then
  curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$HOME/bin/repo"
  chmod a+x "$HOME/bin/repo"
fi
export PATH="$HOME/bin:$PATH"

git config --global user.name "meanlint"
git config --global user.email "meanlint@users.noreply.github.com"
git config --global color.ui false

echo "=== [3/6] Initializing PixelOS 17 QPR2 (17.2) manifest (with --git-lfs) ==="
cd "$WORK_DIR"
if [ "${SKIP_SYNC:-0}" != "1" ]; then
  repo init -u https://github.com/PixelOS-AOSP/android_manifest.git -b seventeen-qpr2 --git-lfs --depth=1

  mkdir -p .repo/local_manifests
  curl -fsSL "$KTM_MANIFEST_URL" -o .repo/local_manifests/ktm.xml

  echo "=== [4/6] Syncing source tree (upstream PixelOS + GitLab Pixel GMS LFS + ktm) ==="
  # Cap concurrency to -j8 with retries to avoid AOSP HTTP 429 & GitLab LFS throttling
  repo sync -c --no-clone-bundle --no-tags --force-sync -j8 --retry-fetches=5
else
  echo "=== [4/6] Skipping repo init/sync (SKIP_SYNC=1) ==="
fi

# Idempotent QPR2 compatibility shims for TheMuppets lineage-24.0 sm8750-common blobs
# (automatically becomes a no-op once TheMuppets publishes lineage-24.2 blobs):
#  1) vendor.libdpmframework (soc_specific) must reference com.qualcomm.qti.dpm.api@1.0_vendor
#  2) libwfdservice (system_ext) must align with QPR2 android.media.audio.common.types-V6-cpp
#     and split libaudiofoundation_system module
VENDOR_COMMON_BP="$WORK_DIR/vendor/oneplus/sm8750-common/Android.bp"
WFD_SO="$WORK_DIR/vendor/oneplus/sm8750-common/proprietary/system_ext/lib64/libwfdservice.so"
if [ -f "$VENDOR_COMMON_BP" ]; then
  python3 - "$VENDOR_COMMON_BP" << 'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
orig = s
old_dpm = '                "com.qualcomm.qti.dpm.api@1.0",\n                "vendor.qti.hardware.dpmaidlservice-V1-ndk_vendor",'
new_dpm = '                "com.qualcomm.qti.dpm.api@1.0_vendor",\n                "vendor.qti.hardware.dpmaidlservice-V1-ndk_vendor",'
if old_dpm in s:
    s = s.replace(old_dpm, new_dpm, 1)
    print("Shim applied: vendor.libdpmframework -> com.qualcomm.qti.dpm.api@1.0_vendor")
if '"android.media.audio.common.types-V5-cpp"' in s:
    s = s.replace('"android.media.audio.common.types-V5-cpp"', '"android.media.audio.common.types-V6-cpp"')
    print("Shim applied: android.media.audio.common.types-V5-cpp -> V6-cpp")
blocks = re.split(r'(\n(?=[a-z0-9_]+\s*\{))', s)
out = []
for chunk in blocks:
    if 'system_ext_specific: true' in chunk and '"libaudiofoundation"' in chunk:
        chunk = chunk.replace('"libaudiofoundation"', '"libaudiofoundation_system"')
        print("Shim applied: system_ext libaudiofoundation -> libaudiofoundation_system")
    out.append(chunk)
s = "".join(out)
if s != orig:
    open(p, "w").write(s)
PY
fi
if [ -f "$WFD_SO" ] && readelf -d "$WFD_SO" 2>/dev/null | grep -q 'android\.media\.audio\.common\.types-V5-cpp\.so'; then
  PATCHELF="$(find "$WORK_DIR/prebuilts/extract-tools" -name 'patchelf*' -type f 2>/dev/null | sort -V | tail -n1 || command -v patchelf || true)"
  if [ -n "$PATCHELF" ]; then
    "$PATCHELF" --replace-needed android.media.audio.common.types-V5-cpp.so android.media.audio.common.types-V6-cpp.so "$WFD_SO"
    echo "Shim applied: patchelf libwfdservice.so V5-cpp -> V6-cpp"
  fi
fi

echo "=== [5/6] Staging private signing keys (vendor/lineage-priv/keys/) & build env ==="
if [ -d "/dev/shm/pixelos-keys" ]; then
  for req in keys.mk Android.bp testkey.pk8 testkey.x509.pem releasekey.pk8 releasekey.x509.pem platform.pk8 platform.x509.pem; do
    if [ ! -f "/dev/shm/pixelos-keys/$req" ]; then
      echo "ERROR: Missing required signing file /dev/shm/pixelos-keys/$req (generate via scripts/gen_pixelos_keys.sh)" >&2
      exit 1
    fi
  done

  echo "Auditing X.509 Subject DNs in /dev/shm/pixelos-keys/..."
  for cert in /dev/shm/pixelos-keys/*.x509.pem; do
    SUBJ="$(openssl x509 -in "$cert" -noout -subject || true)"
    if echo "$SUBJ" | grep -qiE 'android@android\.com|CN\s*=\s*Android(,|$)'; then
      echo "ERROR: $cert uses AOSP default subject ($SUBJ) which breaks Play Integrity! Regenerate with gen_pixelos_keys.sh." >&2
      exit 1
    fi
  done
  echo "  releasekey Subject: $(openssl x509 -in /dev/shm/pixelos-keys/releasekey.x509.pem -noout -subject)"

  rm -rf "$WORK_DIR/vendor/lineage-priv/keys"
  mkdir -p "$WORK_DIR/vendor/lineage-priv/keys"
  cp -a /dev/shm/pixelos-keys/* "$WORK_DIR/vendor/lineage-priv/keys/"
  chmod 600 "$WORK_DIR/vendor/lineage-priv/keys/"*.pk8
  # Generate avb_custom_key.bin if not pre-generated (avb.pk8 -> avb_custom_key.bin)
  if [ -f "$WORK_DIR/vendor/lineage-priv/keys/avb.pk8" ] && [ ! -f "$WORK_DIR/vendor/lineage-priv/keys/avb_custom_key.bin" ] && [ -f "$WORK_DIR/external/avb/avbtool.py" ]; then
    python3 "$WORK_DIR/external/avb/avbtool.py" extract_public_key \
      --key "$WORK_DIR/vendor/lineage-priv/keys/avb.pk8" \
      --output "$WORK_DIR/vendor/lineage-priv/keys/avb_custom_key.bin" || true
  fi
elif [ "$VARIANT" = "user" ]; then
  echo "ERROR: user build requires private signing keys staged at /dev/shm/pixelos-keys/!" >&2
  echo "Generate once on your secure machine via scripts/gen_pixelos_keys.sh and upload to /dev/shm/pixelos-keys/." >&2
  exit 1
else
  echo "WARNING: /dev/shm/pixelos-keys not found; building $VARIANT with default test-keys."
fi

export USE_CCACHE=1
export CCACHE_EXEC=/usr/bin/ccache
export CCACHE_DIR="$WORK_DIR/.ccache"
ccache -M 50G || true
export BUILD_NUMBER="${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}"
export KBUILD_BUILD_USER="build-user"
export KBUILD_BUILD_HOST="build-host"

echo "=== [6/6] Starting build: custom_ktm-${VARIANT} (m pixelos) ==="
set +u
# shellcheck disable=SC1091
source build/envsetup.sh
breakfast ktm "$VARIANT"
set -u

m pixelos -j"$(nproc)" 2>&1 | tee "$WORK_DIR/build_${VARIANT}.log"

OUT_DIR="$WORK_DIR/out/target/product/ktm"

echo "=== Post-build Verification Gate (v2) ==="
echo "--- [Check 1/8] Kernel .config (ThinLTO/AutoFDO/BBR3/FQ/ADIOS/BORE/BakaSU) & GKI banner ---"
KCFG="$OUT_DIR/obj/KERNEL_OBJ/.config"
if [ ! -f "$KCFG" ]; then
  echo "FATAL: Missing kernel .config at $KCFG!" >&2
  exit 1
fi
grep -E '^(CONFIG_LOCALVERSION|CONFIG_KSU|CONFIG_KSU_SUSFS|CONFIG_BBG|CONFIG_NOMOUNT|CONFIG_NTSYNC|CONFIG_AMNEZIAWG|CONFIG_TCP_CONG_BBR3|CONFIG_DEFAULT_BBR3|CONFIG_DEFAULT_TCP_CONG|CONFIG_NET_SCH_DEFAULT|CONFIG_DEFAULT_FQ|CONFIG_DEFAULT_NET_SCH|CONFIG_MQ_IOSCHED_ADIOS|CONFIG_MQ_IOSCHED_DEFAULT_ADIOS|CONFIG_SCHED_BORE|CONFIG_AUTOFDO_CLANG|CONFIG_LTO_CLANG_THIN|CONFIG_TRIM_UNUSED_KSYMS|CONFIG_LSM)=' "$KCFG" || true
for kflag in \
  CONFIG_KSU=y \
  CONFIG_KSU_SUSFS=y \
  CONFIG_BBG=y \
  CONFIG_NOMOUNT=y \
  CONFIG_DEFAULT_BBR3=y \
  CONFIG_DEFAULT_FQ=y \
  CONFIG_MQ_IOSCHED_DEFAULT_ADIOS=y \
  CONFIG_SCHED_BORE=y \
  CONFIG_AUTOFDO_CLANG=y \
  CONFIG_LTO_CLANG_THIN=y; do
  if ! grep -qx "$kflag" "$KCFG"; then
    echo "FATAL: Missing $kflag in kernel .config!" >&2
    exit 1
  fi
done
if grep -qx 'CONFIG_TRIM_UNUSED_KSYMS=y' "$KCFG"; then
  echo "FATAL: CONFIG_TRIM_UNUSED_KSYMS=y is set (breaks vendor_dlkm KMI)!" >&2
  exit 1
fi
AFDO_PROF="$WORK_DIR/kernel/oneplus/sm8750/android/gki/aarch64/afdo/kernel.afdo"
if [ ! -s "$AFDO_PROF" ]; then
  echo "FATAL: Missing AutoFDO profile at $AFDO_PROF!" >&2
  exit 1
fi
if [ -f "$WORK_DIR/build_${VARIANT}.log" ] && ! grep -q "CLANG_AUTOFDO_PROFILE=.*kernel\.afdo" "$WORK_DIR/build_${VARIANT}.log" && ! grep -q "fprofile-sample-use=" "$OUT_DIR/obj/KERNEL_OBJ/vmlinux.o.cmd" "$OUT_DIR/obj/KERNEL_OBJ/.vmlinux.o.cmd" "$OUT_DIR/obj/KERNEL_OBJ/init/.main.o.cmd" 2>/dev/null; then
  echo "FATAL: AutoFDO profile was not passed to Clang/Kbuild!" >&2
  exit 1
fi
echo "  Kernel .config & AutoFDO profile gate: PASS"
if [ -f "$OUT_DIR/boot.img" ]; then
  BANNER="$(strings "$OUT_DIR/boot.img" | grep -m1 '^Linux version ' || true)"
  echo "boot.img banner: ${BANNER:-<not found uncompressed>}"
fi

echo "--- [Check 2/8] Partition fingerprint & release-keys consistency ---"
SYS_FP="$(grep -m1 '^ro\.system\.build\.fingerprint=' "$OUT_DIR/system/build.prop" | cut -d= -f2- || true)"
VND_FP="$(grep -m1 '^ro\.vendor\.build\.fingerprint=' "$OUT_DIR/vendor/build.prop" | cut -d= -f2- || true)"
SYS_TAGS="$(grep -m1 '^ro\.system\.build\.tags=' "$OUT_DIR/system/build.prop" | cut -d= -f2- || true)"
echo "  ro.system.build.fingerprint = $SYS_FP"
echo "  ro.vendor.build.fingerprint = $VND_FP"
echo "  ro.system.build.tags        = $SYS_TAGS"
if [ -n "$SYS_FP" ] && [ -n "$VND_FP" ] && [ "$SYS_FP" != "$VND_FP" ]; then
  echo "WARNING: system and vendor build fingerprints differ!" >&2
fi

echo "--- [Check 3/8] Hardware HALs & IMS jar (ufcsd / health-service.oplus / ims-ext-common.jar) ---"
ls -lh "$OUT_DIR/odm/bin/hw/ufcsd"
ls -lh "$OUT_DIR/vendor/bin/hw/android.hardware.health-service.oplus"
ls -lh "$OUT_DIR/product/framework/ims-ext-common.jar"

echo "--- [Check 4/8] EROFS dynamic partitions & F2FS atgc/gc_merge fstab ---"
for img in system.img system_ext.img product.img; do
  if [ -f "$OUT_DIR/$img" ]; then
    printf "  %-16s : %s\n" "$img" "$(file -b "$OUT_DIR/$img" 2>/dev/null || echo present)"
  fi
done
grep -E '(/system |/data )' "$OUT_DIR/vendor/etc/fstab.default" || true

echo "--- [Check 5/8] libperfmgr + ADPF, DT_NEEDED audit, Skia Graphite, init.oplus_memory.rc & Monet RRO ---"
POWER_BIN="$OUT_DIR/vendor/bin/hw/android.hardware.power-service.lineage-libperfmgr"
ls -lh "$POWER_BIN" \
       "$OUT_DIR/vendor/lib64/libperfmgr.so" \
       "$OUT_DIR/vendor/etc/powerhint.json" \
       "$OUT_DIR/system_ext/etc/init/init.oplus_memory.rc"
if command -v readelf >/dev/null 2>&1; then
  MISSING_POWER_LIBS=0
  for dep in $(readelf -d "$POWER_BIN" 2>/dev/null | awk '/\(NEEDED\)/{gsub(/[\[\]]/,"",$5); print $5}'); do
    case "$dep" in
      libc.so|libm.so|libdl.so|liblog.so|libbinder_ndk.so) continue ;;
    esac
    if [ ! -e "$OUT_DIR/vendor/lib64/$dep" ] && [ ! -e "$OUT_DIR/system/lib64/$dep" ] && [ ! -e "$OUT_DIR/system_ext/lib64/$dep" ]; then
      echo "ERROR: Power HAL missing DT_NEEDED library: $dep" >&2
      MISSING_POWER_LIBS=1
    fi
  done
  if [ "$MISSING_POWER_LIBS" -ne 0 ]; then
    echo "FATAL: Power HAL has unresolved shared library dependencies!" >&2
    exit 1
  fi
  echo "  Power HAL DT_NEEDED audit: PASS (all shared libs present)"
fi
find "$OUT_DIR/system_ext" -name '*PixelOSThemingDefaultsOverlayKtm*' -ls || true
grep -E '^(persist\.vendor\.powerhal\.disable|debug\.renderengine\.(vulkan|graphite)|debug\.hwui\.use_hint_manager|debug\.sf\.enable_adpf_cpu_hint)=' "$OUT_DIR/vendor/build.prop" || true

echo "--- [Check 6/8] mmd ZRAM, LMKD PSI, Dalvik Heap & ART runtime HWCAP props ---"
grep -E '^(mmd\.zram\.|ro\.lmk\.|dalvik\.vm\.isa\.arm64\.features|dalvik\.vm\.dex2oat-threads)=' "$OUT_DIR/product/etc/build.prop" || true
grep -E '^(dalvik\.vm\.heap(startsize|growthlimit|size|maxfree)|dalvik\.vm\.isa\.arm64\.variant)=' "$OUT_DIR/vendor/build.prop" || true

echo "--- [Check 7/8] Non-PAC bionic safety audit (prevent nrmodeswitcher PAC Exception 0x1c) ---"
for bin in "$OUT_DIR/system/bin/linker64" "$OUT_DIR/system/bin/surfaceflinger"; do
  if [ -f "$bin" ] && command -v readelf >/dev/null 2>&1; then
    NOTE="$(readelf -n "$bin" 2>/dev/null | grep -m1 'AArch64 feature:' || echo '<no GNU_PROPERTY note>')"
    echo "  $(basename "$bin"): $NOTE"
    if echo "$NOTE" | grep -qw 'PAC'; then
      echo "FATAL: $(basename "$bin") has PAC enabled — breaks closed-source OPLUS vendor blobs!" >&2
      exit 1
    fi
  fi
done

echo "--- [Check 8/8] Private signing key audit (check_keys.py) ---"
if [ -d "$WORK_DIR/vendor/lineage-priv/keys" ] && [ -f "$WORK_DIR/lineage/scripts/lineage-priv-template/check_keys.py" ]; then
  (cd "$WORK_DIR/vendor/lineage-priv/keys" && python3 "$WORK_DIR/lineage/scripts/lineage-priv-template/check_keys.py" "$OUT_DIR") || true
fi

echo "=== Build outputs ==="
ls -lh "$OUT_DIR"/PixelOS_ktm-*.zip \
       "$OUT_DIR"/{boot,init_boot,vendor_boot,dtbo,recovery}.img 2>/dev/null || true

# Optional automatic OTA JSON generation & SourceForge FRS upload
OTA_ZIP="$(find "$OUT_DIR" -maxdepth 1 -type f -name 'PixelOS_ktm-*.zip' -printf '%T@ %p\n' 2>/dev/null | sort -nr | head -n1 | cut -d' ' -f2- || true)"
if [ -n "$OTA_ZIP" ] && [ -f "/dev/shm/sf_key" ]; then
  echo "=== [OTA] Detected /dev/shm/sf_key — auto-publishing to SourceForge ==="
  PUB_TMP="$WORK_DIR/.ota_scripts"
  mkdir -p "$PUB_TMP"
  BASE_URL="https://raw.githubusercontent.com/pixelos-ktm/pixelos_ktm_manifest/seventeen-qpr2/scripts"
  curl -fsSL "$BASE_URL/gen_ota_json.py" -o "$PUB_TMP/gen_ota_json.py"
  curl -fsSL "$BASE_URL/publish_ota_sf.sh" -o "$PUB_TMP/publish_ota_sf.sh"
  curl -fsSL "$BASE_URL/publish_bakasu_manager_sf.sh" -o "$PUB_TMP/publish_bakasu_manager_sf.sh"
  curl -fsSL "$BASE_URL/publish_nomount_module_sf.sh" -o "$PUB_TMP/publish_nomount_module_sf.sh"
  chmod +x "$PUB_TMP/gen_ota_json.py" "$PUB_TMP/publish_ota_sf.sh" \
    "$PUB_TMP/publish_bakasu_manager_sf.sh" "$PUB_TMP/publish_nomount_module_sf.sh"
  SF_USER="${SF_USER:-serwelia}" \
  SF_PROJECT="${SF_PROJECT:-pixelos-ktm}" \
  SF_KEY="/dev/shm/sf_key" \
  OTA_OUT_DIR="$OUT_DIR/ota_meta" \
    "$PUB_TMP/publish_ota_sf.sh" "$OTA_ZIP" --with-images --with-bakasu --with-nomount
fi
