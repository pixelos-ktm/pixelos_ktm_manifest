#!/usr/bin/env bash
# Local post-flash verification & boot log collector for OnePlus Ace 6 (ktm) PixelOS 17 (v2)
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

echo "--- [1/10] Device, Build Props & Partition Fingerprint Consistency ---"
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

echo "--- [2/10] Kernel GKI uname -r, LSM (BBG), /dev/ntsync & Sched/Net/IO ---"
adb shell uname -a
adb shell "su -c '
echo \"  lsm:       \$(cat /sys/kernel/security/lsm 2>/dev/null)\"
echo \"  ntsync:    \$(ls -l /dev/ntsync 2>/dev/null || echo missing)\"
echo \"  tcp_cc:    \$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null) | qdisc: \$(cat /proc/sys/net/core/default_qdisc 2>/dev/null)\"
echo \"  io_sched:  \$(cat /sys/block/sda/queue/scheduler 2>/dev/null)\"
echo \"  sched_bore:\$(cat /proc/sys/kernel/sched_bore 2>/dev/null || echo N/A)\"
' 2>/dev/null || echo 'INFO: root required for full kernel sysctl check'"

echo "--- [3/10] Fast-Charge Daemon (ufcsd), OPLUS Health HAL & Battery SOH/Cycles ---"
adb shell "ps -A | grep -E 'ufcsd|charger-V11|gauged|health-service\.oplus'" || echo "WARN: charger/health daemon missing"
adb shell "cat /sys/class/oplus_chg/battery/battery_soh 2>/dev/null" | sed 's/^/  sysfs battery_soh = /' || true
adb shell "su -c 'dumpsys android.hardware.health.IHealth/default | grep -oE \"batteryFullChargeUah: [0-9]+|batteryFullChargeDesignCapacityUah: [0-9]+|batteryStateOfHealth: [0-9]+|batteryCycleCount: [0-9]+\"' 2>/dev/null" || true

echo "--- [4/10] Power HAL (libperfmgr + ADPF) & Skia Graphite Vulkan ---"
adb shell "ps -A | grep -E 'power-service|surfaceflinger'" || true
for prop in \
  persist.vendor.powerhal.disable \
  vendor.powerhal.init \
  debug.hwui.use_hint_manager \
  debug.sf.enable_adpf_cpu_hint \
  debug.renderengine.vulkan \
  debug.renderengine.graphite \
  debug.renderengine.graphite.precompile; do
  printf "  %-38s = %s\n" "$prop" "$(adb shell getprop "$prop" | tr -d '\r')"
done
adb shell "su -c 'dumpsys SurfaceFlinger | grep -E \"RE Vulkan|RenderEngine chosen blur|RenderEngine supports protected\" | head -n 4' 2>/dev/null || true"
adb shell "su -c 'logcat -d | grep -iE \"powerhal-libperfmgr.*(Failed|Error)\" | tail -n 5' 2>/dev/null || true"

echo "--- [5/10] Memory, Storage & Filesystem Stack (mmd / mTHP / MGLRU / cgroup / EROFS / F2FS) ---"
adb shell "su -c '
echo \"  mmd: enabled=\$(getprop mmd.zram.enabled) setup=\$(getprop mmd.setup_complete) svc=\$(getprop init.svc.mmd)\"
echo \"  zram0: size=\$(cat /sys/block/zram0/disksize 2>/dev/null) alg=\$(cat /sys/block/zram0/comp_algorithm 2>/dev/null)\"
echo \"  zram0: recomp=\$(cat /sys/block/zram0/recomp_algorithm 2>/dev/null) backing=\$(cat /sys/block/zram0/backing_dev 2>/dev/null)\"
echo \"  mTHP: 64kB=\$(cat /sys/kernel/mm/transparent_hugepage/hugepages-64kB/enabled 2>/dev/null) | 16kB=\$(cat /sys/kernel/mm/transparent_hugepage/hugepages-16kB/enabled 2>/dev/null)\"
echo \"  mTHP: defrag=\$(cat /sys/kernel/mm/transparent_hugepage/defrag 2>/dev/null) | shrink_underused=\$(cat /sys/kernel/mm/transparent_hugepage/shrink_underused 2>/dev/null)\"
echo \"  MGLRU: enabled=\$(cat /sys/kernel/mm/lru_gen/enabled 2>/dev/null) | min_ttl_ms=\$(cat /sys/kernel/mm/lru_gen/min_ttl_ms 2>/dev/null)\"
echo \"  cgroup/system: memory.min=\$(cat /sys/fs/cgroup/system/memory.min 2>/dev/null) current=\$(cat /sys/fs/cgroup/system/memory.current 2>/dev/null)\"
echo \"  cpuset: bg=\$(cat /dev/cpuset/background/cpus 2>/dev/null) sys-bg=\$(cat /dev/cpuset/system-background/cpus 2>/dev/null)\"
echo \"  IO: dm-0=\$(cat /sys/block/dm-0/queue/read_ahead_kb 2>/dev/null) sda=\$(cat /sys/block/sda/queue/read_ahead_kb 2>/dev/null) page-cluster=\$(cat /proc/sys/vm/page-cluster 2>/dev/null)\"
mount | grep -E \" on /( |system_ext |product |data )\" | sed \"s/^/  mount: /\"
' 2>/dev/null || echo 'INFO: root required for memory/storage sysfs check'"

echo "--- [6/10] ART / Dalvik Heap, Oryon HWCAP Features & LMKD PSI ---"
for prop in \
  dalvik.vm.heapstartsize \
  dalvik.vm.heapgrowthlimit \
  dalvik.vm.heapsize \
  dalvik.vm.heapmaxfree \
  dalvik.vm.isa.arm64.variant \
  dalvik.vm.isa.arm64.features \
  ro.lmk.psi_partial_stall_ms \
  ro.lmk.swap_free_low_percentage \
  ro.lmk.swap_util_max \
  ro.lmk.kill_heaviest_task; do
  printf "  %-34s = %s\n" "$prop" "$(adb shell getprop "$prop" | tr -d '\r')"
done

echo "--- [7/10] IMS / Telephony Crash Check (calls regression) ---"
adb shell "logcat -b crash -d | grep -iE 'org\.codeaurora\.ims|NoSuchMethodError' | tail -n 10" || true

echo "--- [8/10] Display Modes & Biometrics / Face HAL ---"
adb shell "dumpsys display | grep -E 'mActiveMode|SupportedModes' | head -n 10" || true
adb shell "ps -A | grep -iE 'biometrics|fingerprint|face'" || true

echo "--- [9/10] SELinux AVC Denied Check ---"
adb shell "su -c 'dmesg | grep \"avc: denied\" | tail -n 15' 2>/dev/null || true"

echo "--- [10/10] Installed org.lineageos.* packages (informational audit) ---"
adb shell "pm list packages | grep -i lineage" || echo "CLEAN: No lineage packages found"
