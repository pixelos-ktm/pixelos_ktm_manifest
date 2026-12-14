#!/usr/bin/env bash
# Upload built PixelOS 17 OTA zip (and optional fastboot images) to SourceForge FRS,
# wait for mirror availability, and generate net.pixelos.ota ktm.json + .sha256sum.
#
# Usage:
#   SF_USER=serwelia SF_PROJECT=pixelos-ktm SF_KEY=/dev/shm/sf_key \
#     ./publish_ota_sf.sh /path/to/PixelOS_ktm-17.0-YYYYMMDD-HHMM.zip [--with-images] [--with-bakasu] [--with-nomount] [--no-wait]

set -euo pipefail

if [ $# -lt 1 ]; then
  echo "Usage: $0 <ota_zip_path> [--with-images] [--with-bakasu] [--with-nomount] [--no-wait]" >&2
  exit 1
fi

ZIP_PATH="$(readlink -f "$1")"
shift

WITH_IMAGES=0
WITH_BAKASU=0
WITH_NOMOUNT=0
WAIT_MIRROR=1
for arg in "$@"; do
  case "$arg" in
    --with-images)  WITH_IMAGES=1 ;;
    --with-bakasu)  WITH_BAKASU=1 ;;
    --with-nomount) WITH_NOMOUNT=1 ;;
    --no-wait)      WAIT_MIRROR=0 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

if [ ! -f "$ZIP_PATH" ]; then
  echo "ERROR: OTA zip not found: $ZIP_PATH" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEVICE="${DEVICE:-ktm}"
VERSION="${VERSION:-17.0}"
SF_USER="${SF_USER:-serwelia}"
SF_PROJECT="${SF_PROJECT:-pixelos-ktm}"
OUT_DIR="${OTA_OUT_DIR:-$(dirname "$ZIP_PATH")/ota_meta}"

if [ -n "${SF_KEY:-}" ]; then
  KEY_PATH="$SF_KEY"
elif [ -f "/dev/shm/sf_key" ]; then
  KEY_PATH="/dev/shm/sf_key"
elif [ -f "$HOME/.ssh/id_ed25519_sf" ]; then
  KEY_PATH="$HOME/.ssh/id_ed25519_sf"
else
  echo "ERROR: SourceForge SSH key not found (set SF_KEY or stage /dev/shm/sf_key)" >&2
  exit 1
fi

chmod 600 "$KEY_PATH"
ZIP_NAME="$(basename "$ZIP_PATH")"
PUBLISH_SUFFIX="${PUBLISH_SUFFIX:--UNOFFICIAL}"
if [ -n "$PUBLISH_SUFFIX" ] && ! echo "$ZIP_NAME" | grep -qi 'unofficial'; then
  PUBLISH_NAME="${ZIP_NAME%.zip}${PUBLISH_SUFFIX}.zip"
else
  PUBLISH_NAME="$ZIP_NAME"
fi
ZIP_SIZE="$(stat -c%s "$ZIP_PATH")"
ZIP_DIR="$(dirname "$ZIP_PATH")"
SSH_OPTS="ssh -i $KEY_PATH -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30"

echo "=== [1/3] Generating PixelOS 17 Updater JSON & SHA-256 ($PUBLISH_NAME) ==="
python3 "$SCRIPT_DIR/gen_ota_json.py" "$ZIP_PATH" \
  --device "$DEVICE" \
  --version "$VERSION" \
  --sf-project "$SF_PROJECT" \
  --publish-name "$PUBLISH_NAME" \
  --out-dir "$OUT_DIR"

echo "=== [2/3] Uploading $PUBLISH_NAME ($ZIP_SIZE bytes) to SourceForge FRS ==="
REMOTE_DIR="/home/frs/project/${SF_PROJECT}/${DEVICE}"
sftp -i "$KEY_PATH" -o BatchMode=yes -o StrictHostKeyChecking=accept-new "${SF_USER}@frs.sourceforge.net" <<EOF || true
-mkdir /home/frs/project/${SF_PROJECT}/${DEVICE}
bye
EOF

rsync -avP --partial --timeout=120 \
  -e "$SSH_OPTS" \
  "$ZIP_PATH" \
  "${SF_USER}@frs.sourceforge.net:${REMOTE_DIR}/${PUBLISH_NAME}"

rsync -avP --partial --timeout=120 \
  -e "$SSH_OPTS" \
  "$OUT_DIR/${PUBLISH_NAME}.sha256sum" \
  "${SF_USER}@frs.sourceforge.net:${REMOTE_DIR}/${PUBLISH_NAME}.sha256sum"

if [ "$WITH_IMAGES" -eq 1 ]; then
  BUILD_TAG="$(echo "$ZIP_NAME" | grep -oE '[0-9]{8}' | tail -n1 || date +%Y%m%d)"
  IMG_FILES=()
  for img in boot.img init_boot.img vendor_boot.img dtbo.img recovery.img vbmeta.img vbmeta_system.img vbmeta_vendor.img; do
    if [ -f "$ZIP_DIR/$img" ]; then
      IMG_FILES+=("$ZIP_DIR/$img")
    fi
  done
  if [ "${#IMG_FILES[@]}" -gt 0 ]; then
    echo "=== Uploading ${#IMG_FILES[@]} fastboot images to images/${BUILD_TAG}/ ==="
    sftp -i "$KEY_PATH" -o BatchMode=yes -o StrictHostKeyChecking=accept-new "${SF_USER}@frs.sourceforge.net" <<EOF || true
-mkdir ${REMOTE_DIR}/images
-mkdir ${REMOTE_DIR}/images/${BUILD_TAG}
bye
EOF
    rsync -avP --partial --timeout=120 \
      -e "$SSH_OPTS" \
      "${IMG_FILES[@]}" \
      "${SF_USER}@frs.sourceforge.net:${REMOTE_DIR}/images/${BUILD_TAG}/"
  fi
fi

if [ "$WITH_BAKASU" -eq 1 ]; then
  echo "=== [Optional] Mirroring matching v2-verified BakaSU Manager APK (GPL-3.0) to SourceForge ==="
  SF_USER="$SF_USER" SF_PROJECT="$SF_PROJECT" DEVICE="$DEVICE" SF_KEY="$KEY_PATH" \
    "$SCRIPT_DIR/publish_bakasu_manager_sf.sh" --out-dir "$OUT_DIR/bakasu_manager" || \
    echo "WARNING: BakaSU manager mirror step failed (non-fatal; OTA zip already uploaded)." >&2
fi

if [ "$WITH_NOMOUNT" -eq 1 ]; then
  echo "=== [Optional] Publishing matching same-commit NoMount arm64 metamodule to SourceForge ==="
  SF_USER="$SF_USER" SF_PROJECT="$SF_PROJECT" DEVICE="$DEVICE" SF_KEY="$KEY_PATH" \
    "$SCRIPT_DIR/publish_nomount_module_sf.sh" --out-dir "$OUT_DIR/nomount_module" || \
    echo "WARNING: NoMount metamodule publish step failed (non-fatal; OTA zip already uploaded)." >&2
fi

if [ "$WAIT_MIRROR" -eq 1 ]; then
  DL_URL="https://downloads.sourceforge.net/project/${SF_PROJECT}/${DEVICE}/${PUBLISH_NAME}"
  echo "=== [3/3] Waiting for SourceForge mirror sync: $DL_URL ==="
  READY=0
  for i in $(seq 1 30); do
    HDRS="$(curl -sI -L --max-time 20 "$DL_URL" || true)"
    CODE="$(echo "$HDRS" | awk '/^HTTP\//{c=$2} END{print c}')"
    CLEN="$(echo "$HDRS" | awk -F': ' 'tolower($1)=="content-length"{gsub("\r","",$2); l=$2} END{print l}')"
    echo "  [check $i/30] HTTP=${CODE:-none} Content-Length=${CLEN:-none} (expected=$ZIP_SIZE)"
    if [ "$CODE" = "200" ] && [ "$CLEN" = "$ZIP_SIZE" ]; then
      READY=1
      break
    fi
    sleep 20
  done
  if [ "$READY" -ne 1 ]; then
    echo "WARNING: Mirror did not report full Content-Length within 10 minutes; verify URL manually before pushing ota-info." >&2
    exit 2
  fi
  echo "SourceForge mirror verified READY (HTTP 200, $ZIP_SIZE bytes)."
else
  echo "=== [3/3] Skipping mirror readiness wait (--no-wait) ==="
fi

echo "=== OTA metadata ready in $OUT_DIR ==="
ls -lh "$OUT_DIR"
