#!/usr/bin/env bash
# Publish PixelOS 17 ROM ZIP (+ optional fastboot images) to Cloudflare R2
# and generate/verify streaming Virtual A/B OTA metadata (ktm.json).
#
# Credentials are loaded from R2_ENV_FILE (default: ~/.pixelos-ktm-r2.env):
#   R2_ENDPOINT="https://<ACCOUNT_ID>.r2.cloudflarestorage.com"
#   R2_BUCKET="pixelos-ktm"
#   R2_PUBLIC_URL="https://pixelos.929652.xyz"
#   AWS_ACCESS_KEY_ID="..."
#   AWS_SECRET_ACCESS_KEY="..."
#
# Usage:
#   bash publish_ota_r2.sh <rom.zip> [--with-images]
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <rom.zip> [--with-images]" >&2
  exit 1
fi

ZIP_PATH="$1"
shift
WITH_IMAGES=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --with-images) WITH_IMAGES=1 ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
  shift
done

[ -f "$ZIP_PATH" ] || { echo "ERROR: ROM zip not found: $ZIP_PATH" >&2; exit 1; }

R2_ENV_FILE="${R2_ENV_FILE:-$HOME/.pixelos-ktm-r2.env}"
[ -f "$R2_ENV_FILE" ] || { echo "ERROR: Missing R2 env file: $R2_ENV_FILE" >&2; exit 1; }

set -a
# shellcheck disable=SC1090
source "$R2_ENV_FILE"
set +a

export AWS_DEFAULT_REGION=auto
export AWS_REQUEST_CHECKSUM_CALCULATION=when_required
export AWS_RESPONSE_CHECKSUM_VALIDATION=when_required

DEVICE="${DEVICE:-ktm}"
MAX_KEEP_ROMS="${MAX_KEEP_ROMS:-2}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ZIP_DIR="$(cd "$(dirname "$ZIP_PATH")" && pwd)"
RAW_NAME="$(basename "$ZIP_PATH")"
if [[ "$RAW_NAME" == *-UNOFFICIAL.zip ]]; then
  PUB_NAME="$RAW_NAME"
else
  PUB_NAME="${RAW_NAME%.zip}-UNOFFICIAL.zip"
fi

PUBLIC_BASE="${R2_PUBLIC_URL%/}"
OTA_OUT_DIR="${OTA_OUT_DIR:-$ZIP_DIR/ota_meta}"
mkdir -p "$OTA_OUT_DIR"

ZIP_URL="$PUBLIC_BASE/$DEVICE/$PUB_NAME"
ZIP_BYTES="$(stat -c%s "$ZIP_PATH")"

echo "=== [1/4] Generating OTA metadata (ktm.json & sha256sum) ==="
python3 "$SCRIPT_DIR/gen_ota_json.py" \
  --device "$DEVICE" \
  --publish-name "$PUB_NAME" \
  --download-url "$ZIP_URL" \
  --out-dir "$OTA_OUT_DIR" \
  "$ZIP_PATH"

echo "=== [2/4] Uploading ROM ZIP & checksum to R2 (s3://$R2_BUCKET/$DEVICE/) ==="
aws configure set default.s3.max_concurrent_requests 16
aws configure set default.s3.multipart_chunksize 32MB
aws configure set default.s3.multipart_threshold 32MB

aws s3 cp "$ZIP_PATH" "s3://$R2_BUCKET/$DEVICE/$PUB_NAME" \
  --endpoint-url "$R2_ENDPOINT" --content-type "application/zip"
aws s3 cp "$OTA_OUT_DIR/${PUB_NAME}.sha256sum" "s3://$R2_BUCKET/$DEVICE/${PUB_NAME}.sha256sum" \
  --endpoint-url "$R2_ENDPOINT" --content-type "text/plain"
aws s3 cp "$OTA_OUT_DIR/${DEVICE}.json" "s3://$R2_BUCKET/$DEVICE/ota.json" \
  --endpoint-url "$R2_ENDPOINT" --content-type "application/json; charset=utf-8" --cache-control "no-cache"
if [ -n "${CHANGELOG_PATH:-}" ] && [ -f "$CHANGELOG_PATH" ]; then
  aws s3 cp "$CHANGELOG_PATH" "s3://$R2_BUCKET/$DEVICE/changelog.md" \
    --endpoint-url "$R2_ENDPOINT" --content-type "text/markdown; charset=utf-8" --cache-control "no-cache"
fi

if [ "$WITH_IMAGES" -eq 1 ]; then
  echo "=== [3/4] Uploading 5 fastboot images to R2 ==="
  IMG_DIR="$ZIP_DIR"
  [ -d "$ZIP_DIR/images" ] && IMG_DIR="$ZIP_DIR/images"
  for img in boot.img init_boot.img vendor_boot.img dtbo.img recovery.img; do
    if [ -f "$IMG_DIR/$img" ]; then
      aws s3 cp "$IMG_DIR/$img" "s3://$R2_BUCKET/$DEVICE/images/$img" \
        --endpoint-url "$R2_ENDPOINT" --content-type "application/octet-stream"
    fi
  done
  if [ -f "$OTA_OUT_DIR/SHA256SUMS.txt" ]; then
    aws s3 cp "$OTA_OUT_DIR/SHA256SUMS.txt" "s3://$R2_BUCKET/$DEVICE/images/SHA256SUMS.txt" \
      --endpoint-url "$R2_ENDPOINT" --content-type "text/plain"
  fi
fi

echo "=== [4/5] Verifying public HTTP 200, exact Content-Length & Range 206 ==="
HEAD_OUT="$(curl -sI --max-time 15 "$ZIP_URL")"
HTTP_CODE="$(echo "$HEAD_OUT" | awk 'NR==1{print $2}')"
REMOTE_LEN="$(echo "$HEAD_OUT" | awk 'tolower($1)=="content-length:"{gsub("\r","",$2); print $2}')"
[ "$HTTP_CODE" = "200" ] || { echo "ERROR: Expected HTTP 200, got $HTTP_CODE" >&2; exit 1; }
[ "$REMOTE_LEN" = "$ZIP_BYTES" ] || { echo "ERROR: Content-Length $REMOTE_LEN != local $ZIP_BYTES" >&2; exit 1; }

RANGE_CODE="$(curl -sI --max-time 15 -H 'Range: bytes=0-1023' "$ZIP_URL" | awk 'NR==1{print $2}')"
[ "$RANGE_CODE" = "206" ] || { echo "ERROR: Expected Range HTTP 206, got $RANGE_CODE" >&2; exit 1; }

echo "=== [5/5] Enforcing R2 retention policy (keep latest $MAX_KEEP_ROMS ROM ZIPs, stay <10GB free tier) ==="
mapfile -t ALL_ROMS < <(
  aws s3 ls "s3://$R2_BUCKET/$DEVICE/" --endpoint-url "$R2_ENDPOINT" \
    | awk '{print $4}' \
    | grep -E '^PixelOS_ktm-.*\.zip$' \
    | sort -r
)
echo "  Found ${#ALL_ROMS[@]} ROM ZIP(s) in s3://$R2_BUCKET/$DEVICE/:"
for idx in "${!ALL_ROMS[@]}"; do
  f="${ALL_ROMS[$idx]}"
  if [ "$idx" -lt "$MAX_KEEP_ROMS" ]; then
    echo "    KEEP: $f"
  else
    echo "    PRUNE: $f (+ .sha256sum)"
    aws s3 rm "s3://$R2_BUCKET/$DEVICE/$f" --endpoint-url "$R2_ENDPOINT"
    aws s3 rm "s3://$R2_BUCKET/$DEVICE/${f}.sha256sum" --endpoint-url "$R2_ENDPOINT" 2>/dev/null || true
  fi
done

REMAIN_COUNT="$(aws s3 ls "s3://$R2_BUCKET/$DEVICE/" --endpoint-url "$R2_ENDPOINT" | awk '{print $4}' | grep -cE '^PixelOS_ktm-.*\.zip$' || true)"
[ "$REMAIN_COUNT" -le "$MAX_KEEP_ROMS" ] || { echo "FATAL: R2 ROM count ($REMAIN_COUNT) exceeds limit ($MAX_KEEP_ROMS)!" >&2; exit 1; }
echo "  R2 retention verified: $REMAIN_COUNT / $MAX_KEEP_ROMS ROM ZIP(s) kept."

echo "SUCCESS: $ZIP_URL verified (HTTP 200, $REMOTE_LEN bytes, Range 206 OK)"
echo "OTA JSON ready at: $OTA_OUT_DIR/${DEVICE}.json"
