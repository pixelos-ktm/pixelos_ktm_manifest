#!/usr/bin/env bash
# Publish the exact same-commit arm64 NoMount metamodule ZIP matching the NoMount
# kernel driver integrated into PixelOS 17 (pixelos-ktm/kernel_oneplus_sm8750).
#
# Resolution order:
#   1. Reuse matching same-commit NoMount-*-<short_sha>-*-arm64.zip asset from
#      meanlint/oneplus-ace6-ktm-bakasu-kernel GitHub Releases (if already published).
#   2. Otherwise, compile it from the exact same maxsteeel/nomount commit using
#      upstream scripts/build_nomount_module.sh + Zig 0.17.1.
#
# Uploads to SourceForge FRS:
#   /home/frs/project/pixelos-ktm/ktm/nomount-module/
#
# Usage:
#   ./publish_nomount_module_sf.sh [--nomount-sha <sha>] [--out-dir <dir>] [--dry-run]

set -euo pipefail

NOMOUNT_SHA=""
OUT_DIR=""
DRY_RUN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --nomount-sha) NOMOUNT_SHA="$2"; shift 2 ;;
    --out-dir)     OUT_DIR="$2"; shift 2 ;;
    --dry-run)     DRY_RUN=1; shift ;;
    -h|--help)
      echo "Usage: $0 [--nomount-sha <sha>] [--out-dir <dir>] [--dry-run]"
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
BUILDER_REPO="${BUILDER_REPO:-meanlint/oneplus-ace6-ktm-bakasu-kernel}"
BUILDER_BRANCH="${BUILDER_BRANCH:-main}"
NOMOUNT_REPO="${NOMOUNT_REPO:-maxsteeel/nomount}"
NOMOUNT_BRANCH="${NOMOUNT_BRANCH:-dev}"
ZIG_VERSION="${ZIG_VERSION:-0.17.1}"
ZIG_CACHE_DIR="${ZIG_CACHE_DIR:-$HOME/.cache/pixelos-ktm/zig-${ZIG_VERSION}}"

TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
if [ -z "$TOKEN" ] && command -v gh >/dev/null 2>&1; then
  TOKEN="$(gh auth token 2>/dev/null || true)"
fi

for cmd in curl git python3 file tar; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "ERROR: Missing required tool: $cmd" >&2; exit 1; }
done

TMP_WORK="$(mktemp -d)"
trap 'rm -rf "$TMP_WORK"' EXIT

# Provide lightweight Python fallbacks if host lacks system zip/unzip (needed by build_nomount_module.sh)
if ! command -v zip >/dev/null 2>&1; then
  mkdir -p "$TMP_WORK/bin"
  cat > "$TMP_WORK/bin/zip" <<'SHIM'
#!/usr/bin/env python3
import os, sys, zipfile
args = [a for a in sys.argv[1:] if not a.startswith("-")]
out_zip, target = args[0], args[1]
with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
    for root, _, files in os.walk(target):
        for fn in sorted(files):
            full = os.path.join(root, fn)
            arc = os.path.relpath(full, target)
            zf.write(full, arc)
SHIM
  chmod +x "$TMP_WORK/bin/zip"
  export PATH="$TMP_WORK/bin:$PATH"
fi
if ! command -v unzip >/dev/null 2>&1; then
  mkdir -p "$TMP_WORK/bin"
  cat > "$TMP_WORK/bin/unzip" <<'SHIM'
#!/usr/bin/env python3
import sys, zipfile
args = [a for a in sys.argv[1:] if not a.startswith("-")]
with zipfile.ZipFile(args[0], "r") as zf:
    for info in zf.infolist():
        print(f"{info.file_size:10d}  0000-00-00 00:00   {info.filename}")
SHIM
  chmod +x "$TMP_WORK/bin/unzip"
  export PATH="$TMP_WORK/bin:$PATH"
fi

echo "=== [1/4] Resolving exact NoMount commit from ${KERNEL_REPO}@${KERNEL_BRANCH} ==="
META_JSON="$TMP_WORK/meta.json"
python3 - "$TOKEN" "$KERNEL_REPO" "$KERNEL_BRANCH" "$NOMOUNT_REPO" "$BUILDER_REPO" "$NOMOUNT_SHA" "$META_JSON" <<'PY'
import json, re, sys, urllib.request

token, kernel_repo, kernel_branch, nomount_repo, builder_repo, forced_sha, out_json = sys.argv[1:8]

def gh_get(url):
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "pixelos-ktm-publisher",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode("utf-8"))

kernel_commit = gh_get(f"https://api.github.com/repos/{kernel_repo}/commits/{kernel_branch}")
kernel_sha = kernel_commit["sha"]
kernel_msg = kernel_commit["commit"]["message"]

if not forced_sha:
    m = re.search(r"NoMount:\s*([0-9a-fA-F]{7,40})", kernel_msg)
    if not m:
        raise RuntimeError(f"Could not extract NoMount commit SHA from {kernel_repo}@{kernel_branch} commit message")
    forced_sha = m.group(1)

nm_commit = gh_get(f"https://api.github.com/repos/{nomount_repo}/commits/{forced_sha}")
nm_full_sha = nm_commit["sha"]
nm_short7 = nm_full_sha[:7].lower()

# Check if builder_repo Releases already carry a matching same-commit arm64 NoMount ZIP
matched_asset = None
try:
    rels = gh_get(f"https://api.github.com/repos/{builder_repo}/releases?per_page=8")
    for rel in rels:
        if rel.get("draft"):
            continue
        for asset in rel.get("assets", []):
            name = asset.get("name", "")
            low = name.lower()
            if "nomount" in low and nm_short7 in low and low.endswith("-arm64.zip"):
                matched_asset = {
                    "release_tag": rel["tag_name"],
                    "release_url": rel["html_url"],
                    "asset_name": name,
                    "download_url": asset["browser_download_url"],
                }
                break
        if matched_asset:
            break
except Exception as exc:
    print(f"INFO: Could not query {builder_repo} releases ({exc}); will build from source.", file=sys.stderr)

info = {
    "kernel_repo": kernel_repo,
    "kernel_sha": kernel_sha,
    "nomount_repo": nomount_repo,
    "nomount_sha": nm_full_sha,
    "nomount_short": nm_short7,
    "matched_release_asset": matched_asset,
}
with open(out_json, "w", encoding="utf-8") as f:
    json.dump(info, f, indent=2)
print(json.dumps(info, indent=2))
PY

KERNEL_SHA="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["kernel_sha"])' "$META_JSON")"
NM_FULL_SHA="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["nomount_sha"])' "$META_JSON")"
NM_SHORT="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["nomount_short"])' "$META_JSON")"
REL_ASSET_URL="$(python3 -c 'import json,sys; a=json.load(open(sys.argv[1])).get("matched_release_asset") or {}; print(a.get("download_url",""))' "$META_JSON")"
REL_ASSET_NAME="$(python3 -c 'import json,sys; a=json.load(open(sys.argv[1])).get("matched_release_asset") or {}; print(a.get("asset_name",""))' "$META_JSON")"
REL_URL="$(python3 -c 'import json,sys; a=json.load(open(sys.argv[1])).get("matched_release_asset") or {}; print(a.get("release_url",""))' "$META_JSON")"
REL_TAG="$(python3 -c 'import json,sys; a=json.load(open(sys.argv[1])).get("matched_release_asset") or {}; print(a.get("release_tag",""))' "$META_JSON")"

STAGE_DIR="${OUT_DIR:-$TMP_WORK/stage}"
mkdir -p "$STAGE_DIR"

ZIP_PATH=""
SOURCE_NOTE=""

if [ -n "$REL_ASSET_URL" ]; then
  echo "=== [2/4] Downloading matching NoMount metamodule from ${BUILDER_REPO} Release ${REL_TAG} ==="
  ZIP_PATH="$STAGE_DIR/$REL_ASSET_NAME"
  curl -fLSs --retry 3 "$REL_ASSET_URL" -o "$ZIP_PATH"
  SOURCE_NOTE="Upstream kernel release ${BUILDER_REPO}@${REL_TAG} (${REL_URL})"
else
  echo "=== [2/4] Building matching same-commit NoMount arm64 metamodule (${NM_SHORT}) via Zig ${ZIG_VERSION} ==="
  ZIG_BIN="$ZIG_CACHE_DIR/zig"
  if [ ! -x "$ZIG_BIN" ]; then
    ARCH="$(uname -m)"
    case "$ARCH" in
      x86_64|amd64) ZIG_ARCH="x86_64" ;;
      aarch64|arm64) ZIG_ARCH="aarch64" ;;
      *) echo "ERROR: Unsupported host arch for Zig download: $ARCH" >&2; exit 1 ;;
    esac
    mkdir -p "$ZIG_CACHE_DIR"
    echo "Downloading Zig ${ZIG_VERSION} (${ZIG_ARCH}-linux) into ${ZIG_CACHE_DIR}..."
    curl -fLSs --retry 3 "https://ziglang.org/download/${ZIG_VERSION}/zig-${ZIG_ARCH}-linux-${ZIG_VERSION}.tar.xz" \
      | tar -xJ --strip-components=1 -C "$ZIG_CACHE_DIR"
  fi
  "$ZIG_BIN" version

  NM_SRC="$TMP_WORK/nomount"
  git clone -b "$NOMOUNT_BRANCH" "https://github.com/${NOMOUNT_REPO}.git" "$NM_SRC"
  git -C "$NM_SRC" checkout -q "$NM_FULL_SHA"

  BUILD_SCRIPT="$TMP_WORK/build_nomount_module.sh"
  curl -fsSL "https://raw.githubusercontent.com/${BUILDER_REPO}/${BUILDER_BRANCH}/scripts/build_nomount_module.sh" \
    -o "$BUILD_SCRIPT"
  chmod +x "$BUILD_SCRIPT"

  NOMOUNT_BRANCH="$NOMOUNT_BRANCH" bash "$BUILD_SCRIPT" "$NM_SRC" "$STAGE_DIR" "$ZIG_BIN"
  ZIP_PATH="$(find "$STAGE_DIR" -maxdepth 1 -type f -iname '*nomount*-arm64.zip' | head -n1 || true)"
  SOURCE_NOTE="Built from exact kernel NoMount commit ${NOMOUNT_REPO}@${NM_FULL_SHA} via ${BUILDER_REPO}/scripts/build_nomount_module.sh (Zig ${ZIG_VERSION})"
fi

if [ -z "$ZIP_PATH" ] || [ ! -f "$ZIP_PATH" ]; then
  echo "ERROR: NoMount metamodule ZIP not produced!" >&2
  exit 1
fi

# Verify expected metamodule archive layout
python3 - "$ZIP_PATH" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "r") as zf:
    names = set(zf.namelist())
required = [
    "module.prop",
    "customize.sh",
    "bin/nm-arm64",
    "bin/lkmloader-arm64",
    "lkm/.keep",
    "webroot/index.html",
]
missing = [r for r in required if r not in names]
if missing:
    raise SystemExit(f"ERROR: NoMount ZIP missing required entries: {missing}")
print(f"Verified NoMount metamodule ZIP layout ({len(names)} entries OK).")
PY

ZIP_NAME="$(basename "$ZIP_PATH")"
ZIP_SHA256="$(sha256sum "$ZIP_PATH" | awk '{print $1}')"
ZIP_SIZE="$(stat -c%s "$ZIP_PATH")"

curl -fsSL "https://raw.githubusercontent.com/${NOMOUNT_REPO}/${NM_FULL_SHA}/LICENSE" -o "$STAGE_DIR/LICENSE"

echo "=== [3/4] Generating README.txt & SHA256SUMS.txt ==="
cat > "$STAGE_DIR/README.txt" <<EOF
NoMount Metamodule (Exact Same-Commit ABI Match for PixelOS 17 ktm)
===================================================================

This directory provides the arm64 NoMount metamodule ZIP compiled from the
exact same upstream NoMount commit integrated into the PixelOS 17 inline
kernel for OnePlus Ace 6 (ktm / PLQ110).

Upstream Project & License:
  Repository   : https://github.com/${NOMOUNT_REPO}
  Source Tree  : https://github.com/${NOMOUNT_REPO}/tree/${NM_FULL_SHA}
  License      : See LICENSE in this directory
  Build Source : ${SOURCE_NOTE}

Version & Integrity Details:
  Module ZIP   : ${ZIP_NAME}
  File Size    : ${ZIP_SIZE} bytes
  SHA-256      : ${ZIP_SHA256}
  NoMount SHA  : ${NM_FULL_SHA} (${NM_SHORT})
  ROM Kernel   : https://github.com/${KERNEL_REPO}/commit/${KERNEL_SHA}
EOF

printf '%s  %s\n' "$ZIP_SHA256" "$ZIP_NAME" > "$STAGE_DIR/${ZIP_NAME}.sha256sum"
printf '%s  %s\n' "$ZIP_SHA256" "$ZIP_NAME" > "$STAGE_DIR/SHA256SUMS.txt"

cat > "$STAGE_DIR/nomount_release_note.txt" <<EOF
NoMount Metamodule (matching kernel ${NM_SHORT}):
- Direct download (SourceForge mirror): https://downloads.sourceforge.net/project/${SF_PROJECT}/${DEVICE}/nomount-module/${ZIP_NAME}
- Source commit: https://github.com/${NOMOUNT_REPO}/tree/${NM_FULL_SHA}
- Module SHA-256: ${ZIP_SHA256}
EOF

echo "Prepared NoMount metamodule files in $STAGE_DIR:"
ls -lh "$STAGE_DIR"

if [ "$DRY_RUN" -eq 1 ]; then
  echo "=== [4/4] DRY_RUN=1 — skipping SourceForge upload ==="
  cat "$STAGE_DIR/nomount_release_note.txt"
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
REMOTE_DIR="/home/frs/project/${SF_PROJECT}/${DEVICE}/nomount-module"

echo "=== [4/4] Uploading NoMount metamodule to SourceForge: $REMOTE_DIR ==="
sftp -i "$KEY_PATH" -o BatchMode=yes -o StrictHostKeyChecking=accept-new "${SF_USER}@frs.sourceforge.net" <<EOF || true
-mkdir /home/frs/project/${SF_PROJECT}/${DEVICE}
-mkdir ${REMOTE_DIR}
bye
EOF

rsync -avP --partial --timeout=120 \
  -e "$SSH_OPTS" \
  "$STAGE_DIR/$ZIP_NAME" \
  "$STAGE_DIR/${ZIP_NAME}.sha256sum" \
  "$STAGE_DIR/SHA256SUMS.txt" \
  "$STAGE_DIR/README.txt" \
  "$STAGE_DIR/LICENSE" \
  "${SF_USER}@frs.sourceforge.net:${REMOTE_DIR}/"

echo "NoMount metamodule uploaded cleanly!"
cat "$STAGE_DIR/nomount_release_note.txt"
