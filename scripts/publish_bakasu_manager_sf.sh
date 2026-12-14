#!/usr/bin/env bash
# Fetch the exact matching unmodified arm64-v8a release APK of BakaSU Manager
# from upstream Baka-SU/BakaSU GitHub Actions CI, bundle GPL-3.0 LICENSE +
# source/CI README.txt + SHA256SUMS.txt, and mirror to SourceForge FRS:
#   /home/frs/project/pixelos-ktm/ktm/bakasu-manager/
#
# Usage:
#   ./publish_bakasu_manager_sf.sh [--bakasu-sha <sha>] [--out-dir <dir>] [--dry-run]

set -euo pipefail

BAKASU_SHA=""
OUT_DIR=""
DRY_RUN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --bakasu-sha) BAKASU_SHA="$2"; shift 2 ;;
    --out-dir)    OUT_DIR="$2"; shift 2 ;;
    --dry-run)    DRY_RUN=1; shift ;;
    -h|--help)
      echo "Usage: $0 [--bakasu-sha <sha>] [--out-dir <dir>] [--dry-run]"
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

SF_USER="${SF_USER:-serwelia}"
SF_PROJECT="${SF_PROJECT:-pixelos-ktm}"
DEVICE="${DEVICE:-ktm}"
KERNEL_REPO="${KERNEL_REPO:-pixelos-ktm/kernel_oneplus_sm8750}"
KERNEL_BRANCH="${KERNEL_BRANCH:-seventeen-bakasu}"
UPSTREAM_REPO="Baka-SU/BakaSU"

TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
if [ -z "$TOKEN" ] && command -v gh >/dev/null 2>&1; then
  TOKEN="$(gh auth token 2>/dev/null || true)"
fi
if [ -z "$TOKEN" ]; then
  echo "ERROR: GitHub token required to download Baka-SU/BakaSU CI artifacts (set GITHUB_TOKEN/GH_TOKEN or run 'gh auth login')." >&2
  exit 1
fi

TMP_WORK="$(mktemp -d)"
trap 'rm -rf "$TMP_WORK"' EXIT

echo "=== [1/4] Resolving matching BakaSU commit & official Build Manager CI run ==="
META_JSON="$TMP_WORK/meta.json"
python3 - "$TOKEN" "$KERNEL_REPO" "$KERNEL_BRANCH" "$UPSTREAM_REPO" "$BAKASU_SHA" "$META_JSON" <<'PY'
import json, re, sys, urllib.request

token, kernel_repo, kernel_branch, upstream_repo, forced_sha, out_json = sys.argv[1:7]

def gh_get(url):
    req = urllib.request.Request(
        url,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "User-Agent": "pixelos-ktm-publisher",
        },
    )
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode("utf-8"))

kernel_commit = gh_get(f"https://api.github.com/repos/{kernel_repo}/commits/{kernel_branch}")
kernel_sha = kernel_commit["sha"]
kernel_msg = kernel_commit["commit"]["message"]

if not forced_sha:
    m = re.search(r"BakaSU:\s*([0-9a-fA-F]{7,40})", kernel_msg)
    if not m:
        raise RuntimeError(f"Could not extract BakaSU commit SHA from {kernel_repo}@{kernel_branch} commit message")
    forced_sha = m.group(1)

bakasu_commit = gh_get(f"https://api.github.com/repos/{upstream_repo}/commits/{forced_sha}")
full_sha = bakasu_commit["sha"]

runs = gh_get(f"https://api.github.com/repos/{upstream_repo}/actions/runs?head_sha={full_sha}&per_page=20").get("workflow_runs", [])
chosen = None
exact_match = False
for run in runs:
    if run.get("name") == "Build Manager" and run.get("status") == "completed" and run.get("conclusion") == "success":
        chosen = run
        exact_match = True
        break

if chosen is None:
    runs = gh_get(f"https://api.github.com/repos/{upstream_repo}/actions/runs?status=success&per_page=30").get("workflow_runs", [])
    for run in runs:
        if run.get("name") == "Build Manager":
            chosen = run
            break

if chosen is None:
    raise RuntimeError(f"No successful 'Build Manager' workflow run found in {upstream_repo}")

arts = gh_get(f"https://api.github.com/repos/{upstream_repo}/actions/runs/{chosen['id']}/artifacts").get("artifacts", [])
art = next((a for a in arts if a.get("name") == "Manager-release" and not a.get("expired")), None)
if art is None:
    raise RuntimeError(f"Non-expired 'Manager-release' artifact not found in run {chosen['id']}")

info = {
    "kernel_repo": kernel_repo,
    "kernel_sha": kernel_sha,
    "kernel_bakasu_sha": full_sha,
    "manager_sha": chosen["head_sha"],
    "exact_match": exact_match,
    "run_id": chosen["id"],
    "run_url": chosen["html_url"],
    "artifact_id": art["id"],
    "artifact_url": art["archive_download_url"],
    "artifact_size": art["size_in_bytes"],
}
with open(out_json, "w", encoding="utf-8") as f:
    json.dump(info, f, indent=2)
print(json.dumps(info, indent=2))
PY

ART_URL="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["artifact_url"])' "$META_JSON")"
RUN_URL="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["run_url"])' "$META_JSON")"
MANAGER_SHA="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["manager_sha"])' "$META_JSON")"
KERNEL_SHA="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["kernel_sha"])' "$META_JSON")"
KERNEL_BAKASU_SHA="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["kernel_bakasu_sha"])' "$META_JSON")"
EXACT_MATCH="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["exact_match"])' "$META_JSON")"
SHORT_MGR_SHA="${MANAGER_SHA:0:8}"
SHORT_KRN_BAKASU_SHA="${KERNEL_BAKASU_SHA:0:8}"

echo "=== [2/4] Downloading unmodified Manager-release artifact & GPL-3.0 LICENSE ==="
curl -fsSL -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json" \
  "$ART_URL" -o "$TMP_WORK/Manager-release.zip"

mkdir -p "$TMP_WORK/extracted"
unzip -q "$TMP_WORK/Manager-release.zip" -d "$TMP_WORK/extracted"

APK_SRC="$(find "$TMP_WORK/extracted" -maxdepth 2 -type f -name '*-arm64-v8a-release.apk' | head -n1 || true)"
if [ -z "$APK_SRC" ]; then
  APK_SRC="$(find "$TMP_WORK/extracted" -maxdepth 2 -type f -name '*-universal-release.apk' | head -n1 || true)"
fi
if [ -z "$APK_SRC" ]; then
  echo "ERROR: No release APK found inside Manager-release.zip" >&2
  ls -la "$TMP_WORK/extracted" >&2
  exit 1
fi

STAGE_DIR="${OUT_DIR:-$TMP_WORK/stage}"
mkdir -p "$STAGE_DIR"

APK_ORIG_NAME="$(basename "$APK_SRC")"
if [[ "$APK_ORIG_NAME" == *"$SHORT_MGR_SHA"* ]]; then
  APK_DEST_NAME="$APK_ORIG_NAME"
else
  APK_DEST_NAME="${APK_ORIG_NAME%.apk}_${SHORT_MGR_SHA}.apk"
fi

cp -a "$APK_SRC" "$STAGE_DIR/$APK_DEST_NAME"
APK_SHA256="$(sha256sum "$STAGE_DIR/$APK_DEST_NAME" | awk '{print $1}')"
APK_SIZE="$(stat -c%s "$STAGE_DIR/$APK_DEST_NAME")"

curl -fsSL "https://raw.githubusercontent.com/${UPSTREAM_REPO}/${MANAGER_SHA}/LICENSE" -o "$STAGE_DIR/LICENSE"

echo "=== [3/4] Generating GPL-3.0 compliant README.txt & SHA256SUMS.txt ==="
cat > "$STAGE_DIR/README.txt" <<EOF
BakaSU Manager (Unmodified Official Upstream CI Mirror)
=======================================================

This directory mirrors the unmodified official arm64-v8a release APK of
BakaSU Manager built by upstream GitHub Actions CI, matching the BakaSU
kernel driver integrated into PixelOS 17 for OnePlus Ace 6 (ktm).

Upstream Project & License (GPL-3.0):
  Repository   : https://github.com/${UPSTREAM_REPO}
  License      : GNU General Public License v3.0 (see LICENSE in this directory)
  Source Tree  : https://github.com/${UPSTREAM_REPO}/tree/${MANAGER_SHA}
  CI Build Run : ${RUN_URL}

Version & Integrity Details:
  Original APK : ${APK_ORIG_NAME}
  Mirrored APK : ${APK_DEST_NAME}
  File Size    : ${APK_SIZE} bytes
  SHA-256      : ${APK_SHA256}
  Manager SHA  : ${MANAGER_SHA} (exact kernel match: ${EXACT_MATCH})
  Kernel BakaSU: ${KERNEL_BAKASU_SHA} (${SHORT_KRN_BAKASU_SHA})
  ROM Kernel   : https://github.com/${KERNEL_REPO}/commit/${KERNEL_SHA}
EOF

printf '%s  %s\n' "$APK_SHA256" "$APK_DEST_NAME" > "$STAGE_DIR/${APK_DEST_NAME}.sha256sum"
printf '%s  %s\n' "$APK_SHA256" "$APK_DEST_NAME" > "$STAGE_DIR/SHA256SUMS.txt"

cat > "$STAGE_DIR/bakasu_release_note.txt" <<EOF
BakaSU Manager (matching kernel ${SHORT_KRN_BAKASU_SHA}):
- Direct download (SourceForge mirror): https://downloads.sourceforge.net/project/${SF_PROJECT}/${DEVICE}/bakasu-manager/${APK_DEST_NAME}
- Upstream official CI run: ${RUN_URL}
- Source code (GPL-3.0): https://github.com/${UPSTREAM_REPO}/tree/${MANAGER_SHA}
- APK SHA-256: ${APK_SHA256}
EOF

echo "Prepared BakaSU manager mirror files in $STAGE_DIR:"
ls -lh "$STAGE_DIR"

if [ "$DRY_RUN" -eq 1 ]; then
  echo "=== [4/4] DRY_RUN=1 — skipping SourceForge upload ==="
  cat "$STAGE_DIR/bakasu_release_note.txt"
  exit 0
fi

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
SSH_OPTS="ssh -i $KEY_PATH -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30"
REMOTE_DIR="/home/frs/project/${SF_PROJECT}/${DEVICE}/bakasu-manager"

echo "=== [4/4] Uploading BakaSU manager mirror to SourceForge: $REMOTE_DIR ==="
sftp -i "$KEY_PATH" -o BatchMode=yes -o StrictHostKeyChecking=accept-new "${SF_USER}@frs.sourceforge.net" <<EOF || true
-mkdir /home/frs/project/${SF_PROJECT}/${DEVICE}
-mkdir ${REMOTE_DIR}
bye
EOF

rsync -avP --partial --timeout=120 \
  -e "$SSH_OPTS" \
  "$STAGE_DIR/$APK_DEST_NAME" \
  "$STAGE_DIR/${APK_DEST_NAME}.sha256sum" \
  "$STAGE_DIR/SHA256SUMS.txt" \
  "$STAGE_DIR/README.txt" \
  "$STAGE_DIR/LICENSE" \
  "${SF_USER}@frs.sourceforge.net:${REMOTE_DIR}/"

echo "BakaSU Manager mirror uploaded cleanly!"
cat "$STAGE_DIR/bakasu_release_note.txt"
