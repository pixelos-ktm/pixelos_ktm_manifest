#!/usr/bin/env bash
# Local post-flash verification & boot log collector for OnePlus Ace 6 (ktm) PixelOS 17
# Usage:
#   bash local_verify_device.sh [check|logs]
set -euo pipefail

MODE="${1:-check}"

if [ "$MODE" = "logs" ]; then
  OUT_DIR="./ktm_pixelos_logs_$(date +%Y%m%d_%H%M%S)"
  mkdir -p "$OUT_DIR"
  echo "Collecting logcat and dmesg into $OUT_DIR ..."
  adb wait-for-device
  adb logcat -b all -d > "$OUT_DIR/logcat_all.txt"
  adb shell "su -c dmesg 2>/dev/null || dmesg" > "$OUT_DIR/dmesg.txt" 2>/dev/null || true
  echo "=== First 30 FATAL / crash lines ==="
  grep -niE "FATAL EXCEPTION|backtrace:|SIGSEGV|SIGABRT|hal.*died|NoSuchMethodError" "$OUT_DIR/logcat_all.txt" | head -n 30 || true
  echo "=== First 30 avc: denied lines ==="
  grep -n "avc: denied" "$OUT_DIR/dmesg.txt" "$OUT_DIR/logcat_all.txt" 2>/dev/null | head -n 30 || true
  echo "Saved full logs to $OUT_DIR"
  exit 0
fi

echo "=== Waiting for ADB device ==="
adb wait-for-device

echo "--- [1/7] Device, Build Props & Partition Fingerprint Consistency ---"
for prop in \
  ro.product.device \
  ro.product.model \
  ro.custom.device \
  ro.custom.version \
  net.pixelos.version \
  net.pixelos.build_type \
  ro.build.type \
  ro.build.tags \
  ro.adb.secure \
  ro.build.fingerprint \
  ro.system.build.fingerprint \
  ro.vendor.build.fingerprint \
  ro.odm.build.fingerprint; do
  printf "  %-30s = %s\n" "$prop" "$(adb shell getprop "$prop" | tr -d '\r')"
done
printf "  %-30s = %s\n" "SELinux" "$(adb shell getenforce | tr -d '\r')"

echo "--- [2/7] Kernel GKI uname -r, LSM (BBG) & /dev/ntsync ---"
adb shell uname -a
adb shell "cat /sys/kernel/security/lsm 2>/dev/null || su -c 'cat /sys/kernel/security/lsm' 2>/dev/null || echo 'INFO: /sys/kernel/security/lsm requires root on user build'"
adb shell ls -l /dev/ntsync 2>/dev/null || echo "WARN: /dev/ntsync not found"

echo "--- [3/7] Fast-Charge Daemon (ufcsd), OPLUS Health HAL & Battery SOH ---"
adb shell "ps -A | grep -E 'ufcsd|charger-V11|gauged|health-service\.oplus'" || echo "WARN: charger/health daemon missing"
adb shell "cat /sys/class/oplus_chg/battery/fast_charge 2>/dev/null" || echo "INFO: fast_charge node requires root or charger plugged"
adb shell "cat /sys/class/oplus_chg/battery/battery_soh 2>/dev/null" | sed 's/^/  sysfs battery_soh = /' || true
adb shell "dumpsys battery | grep -iE 'Max charging|charge counter|cycle count|capacity|health'" || true
adb shell "su -c 'dumpsys android.hardware.health.IHealth/default | grep -oE \"batteryFullChargeUah: [0-9]+|batteryFullChargeDesignCapacityUah: [0-9]+|batteryStateOfHealth: [0-9]+\"' 2>/dev/null" || true

echo "--- [4/7] IMS / Telephony Crash Check (calls regression) ---"
adb shell "logcat -b crash -d | grep -iE 'org\.codeaurora\.ims|NoSuchMethodError' | tail -n 10" || true

echo "--- [5/7] Display Modes & Biometrics / Face HAL ---"
adb shell "dumpsys display | grep -E 'mActiveMode|SupportedModes' | head -n 10" || true
adb shell "ps -A | grep -iE 'biometrics|fingerprint|face'" || true

echo "--- [6/7] SELinux AVC Denied Check ---"
adb shell "su -c 'dmesg | grep \"avc: denied\" | tail -n 15' 2>/dev/null || true"

echo "--- [7/7] Installed org.lineageos.* packages (informational audit) ---"
adb shell "pm list packages | grep -i lineage" || echo "CLEAN: No lineage packages found"
