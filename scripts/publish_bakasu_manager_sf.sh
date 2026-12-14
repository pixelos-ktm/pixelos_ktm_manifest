#!/usr/bin/env bash
# Fetch the exact matching unmodified arm64-v8a release APK of BakaSU Manager
# from upstream Baka-SU/BakaSU CI (via GitHub API when authenticated or nightly.link
# when unauthenticated, falling back to official Releases), cryptographically verify
# its APK Signature Scheme v2 certificate/signature/digest against the ROM kernel's
# KernelSU/kernel/manager/manager_sign.h, bundle GPL-3.0 LICENSE + README.txt +
# SHA256SUMS.txt, and mirror to SourceForge FRS:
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

for cmd in curl openssl python3 unzip; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "ERROR: Missing required tool: $cmd" >&2; exit 1; }
done

TMP_WORK="$(mktemp -d)"
trap 'rm -rf "$TMP_WORK"' EXIT

echo "=== [1/5] Resolving matching BakaSU commit & official Build Manager CI run ==="
META_JSON="$TMP_WORK/meta.json"
python3 - "$TOKEN" "$KERNEL_REPO" "$KERNEL_BRANCH" "$UPSTREAM_REPO" "$BAKASU_SHA" "$META_JSON" <<'PY'
import json, re, sys, urllib.request

token, kernel_repo, kernel_branch, upstream_repo, forced_sha, out_json = sys.argv[1:7]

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

info = {
    "kernel_repo": kernel_repo,
    "kernel_sha": kernel_sha,
    "kernel_bakasu_sha": full_sha,
    "manager_sha": chosen["head_sha"] if chosen else full_sha,
    "exact_match": exact_match,
    "run_id": chosen["id"] if chosen else None,
    "run_url": chosen["html_url"] if chosen else "",
    "artifact_url": "",
}

if chosen is not None:
    arts = gh_get(f"https://api.github.com/repos/{upstream_repo}/actions/runs/{chosen['id']}/artifacts").get("artifacts", [])
    art = next((a for a in arts if a.get("name") == "Manager-release" and not a.get("expired")), None)
    if art is not None:
        info["artifact_url"] = art["archive_download_url"]

with open(out_json, "w", encoding="utf-8") as f:
    json.dump(info, f, indent=2)
print(json.dumps(info, indent=2))
PY

ART_URL="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("artifact_url") or "")' "$META_JSON")"
RUN_ID="$(python3 -c 'import json,sys; v=json.load(open(sys.argv[1])).get("run_id"); print("" if v is None else v)' "$META_JSON")"
RUN_URL="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("run_url") or "")' "$META_JSON")"
MANAGER_SHA="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["manager_sha"])' "$META_JSON")"
KERNEL_SHA="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["kernel_sha"])' "$META_JSON")"
KERNEL_BAKASU_SHA="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["kernel_bakasu_sha"])' "$META_JSON")"
EXACT_MATCH="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["exact_match"])' "$META_JSON")"
SHORT_MGR_SHA="${MANAGER_SHA:0:8}"
SHORT_KRN_BAKASU_SHA="${KERNEL_BAKASU_SHA:0:8}"

echo "=== [2/5] Downloading unmodified Manager-release artifact & kernel manager_sign.h ==="
APK_SRC=""
MANAGER_SOURCE=""
mkdir -p "$TMP_WORK/extracted"

if [ -n "$TOKEN" ] && [ -n "$ART_URL" ]; then
  if curl -fsSL --retry 3 -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json" \
      "$ART_URL" -o "$TMP_WORK/Manager-release.zip"; then
    unzip -q "$TMP_WORK/Manager-release.zip" -d "$TMP_WORK/extracted"
    APK_SRC="$(find "$TMP_WORK/extracted" -maxdepth 2 -type f -name '*-arm64-v8a-release.apk' | head -n1 || true)"
    [ -n "$APK_SRC" ] && MANAGER_SOURCE="GitHub Actions CI run ${RUN_ID} (authenticated API)"
  fi
fi

if [ -z "$APK_SRC" ] && [ -n "$RUN_ID" ]; then
  echo "Using nightly.link fallback for CI run ${RUN_ID}..."
  if curl -fLSs --retry 3 --connect-timeout 20 --max-time 180 \
      "https://nightly.link/${UPSTREAM_REPO}/actions/runs/${RUN_ID}/Manager-release.zip" \
      -o "$TMP_WORK/Manager-release.zip"; then
    rm -rf "$TMP_WORK/extracted" && mkdir -p "$TMP_WORK/extracted"
    unzip -q "$TMP_WORK/Manager-release.zip" -d "$TMP_WORK/extracted"
    APK_SRC="$(find "$TMP_WORK/extracted" -maxdepth 2 -type f -name '*-arm64-v8a-release.apk' | head -n1 || true)"
    [ -n "$APK_SRC" ] && MANAGER_SOURCE="GitHub Actions CI run ${RUN_ID} (nightly.link)"
  fi
fi

if [ -z "$APK_SRC" ]; then
  echo "Falling back to latest official ${UPSTREAM_REPO} GitHub Release..."
  read -r REL_TAG REL_NAME REL_URL < <(python3 - "$TOKEN" "$UPSTREAM_REPO" <<'PY'
import json, sys, urllib.request
token, repo = sys.argv[1:3]
headers = {"Accept": "application/vnd.github+json", "User-Agent": "pixelos-ktm-publisher"}
if token:
    headers["Authorization"] = f"Bearer {token}"
req = urllib.request.Request(f"https://api.github.com/repos/{repo}/releases?per_page=10", headers=headers)
with urllib.request.urlopen(req, timeout=30) as r:
    rels = json.loads(r.read().decode("utf-8"))
for rel in rels:
    if rel.get("draft"):
        continue
    for a in rel.get("assets", []):
        if a.get("name", "").endswith("arm64-v8a-release.apk"):
            print(rel["tag_name"], a["name"], a["browser_download_url"])
            sys.exit(0)
sys.exit("ERROR: No arm64-v8a-release.apk found in upstream releases")
PY
)
  APK_SRC="$TMP_WORK/extracted/$REL_NAME"
  curl -fLSs --retry 3 "$REL_URL" -o "$APK_SRC"
  MANAGER_SOURCE="GitHub Release ${REL_TAG}"
  RUN_URL="https://github.com/${UPSTREAM_REPO}/releases/tag/${REL_TAG}"
fi

if [ -z "$APK_SRC" ] || [ ! -f "$APK_SRC" ]; then
  echo "ERROR: Could not locate arm64-v8a-release.apk" >&2
  exit 1
fi

echo "=== [3/5] Cryptographically verifying APK Signature Scheme v2 against kernel manager_sign.h ==="
SIGN_H="$TMP_WORK/manager_sign.h"
curl -fsSL "https://raw.githubusercontent.com/${KERNEL_REPO}/${KERNEL_SHA}/KernelSU/kernel/manager/manager_sign.h" -o "$SIGN_H"
EXPECTED_SIZE="$(awk '/#define[[:space:]]+EXPECTED_SIZE_BAKASU[[:space:]]+/{print $3; exit}' "$SIGN_H")"
EXPECTED_HASH="$(awk -F'"' '/#define[[:space:]]+EXPECTED_HASH_BAKASU[[:space:]]+/{print $2; exit}' "$SIGN_H")"
if [ -z "$EXPECTED_SIZE" ] || [ -z "$EXPECTED_HASH" ]; then
  echo "ERROR: Failed to parse EXPECTED_SIZE_BAKASU / EXPECTED_HASH_BAKASU from manager_sign.h" >&2
  exit 1
fi
echo "Kernel manager_sign.h expects: size=${EXPECTED_SIZE}, sha256=${EXPECTED_HASH}"

python3 - "$APK_SRC" "$EXPECTED_SIZE" "$EXPECTED_HASH" <<'PYEOF'
import hashlib, os, struct, subprocess, sys, tempfile

apk_path = sys.argv[1]
expected_size = int(sys.argv[2], 0)
expected_hash = sys.argv[3].lower()

data = open(apk_path, "rb").read()

# 1. Locate ZIP End of Central Directory (EOCD)
eocd = -1
search_start = max(0, len(data) - 65557)
for off in range(len(data) - 22, search_start - 1, -1):
    if data[off:off + 4] == b"PK\x05\x06":
        comment_len = struct.unpack_from("<H", data, off + 20)[0]
        if off + 22 + comment_len == len(data):
            eocd = off
            break
if eocd < 0:
    sys.exit("ERROR: Valid ZIP EOCD not found in APK")

cd_size, cd_offset = struct.unpack_from("<II", data, eocd + 12)
if cd_offset + cd_size != eocd:
    sys.exit(f"ERROR: ZIP central directory mismatch (cd_offset={cd_offset}, cd_size={cd_size}, eocd={eocd})")

# 2. Parse APK Signing Block immediately preceding Central Directory
if cd_offset < 32 or data[cd_offset - 16:cd_offset] != b"APK Sig Block 42":
    sys.exit("ERROR: APK Signing Block v2/v3 magic not found")

blk_size_bottom = struct.unpack_from("<Q", data, cd_offset - 24)[0]
blk_start = cd_offset - blk_size_bottom - 8
if blk_start < 0:
    sys.exit("ERROR: Invalid APK Signing Block size")
blk_size_top = struct.unpack_from("<Q", data, blk_start)[0]
if blk_size_top != blk_size_bottom:
    sys.exit(f"ERROR: APK Signing Block top/bottom size mismatch ({blk_size_top} != {blk_size_bottom})")

v2_val = None
pos = blk_start + 8
end = cd_offset - 24
while pos < end:
    pair_len = struct.unpack_from("<Q", data, pos)[0]
    pair_id = struct.unpack_from("<I", data, pos + 8)[0]
    if pair_id == 0x7109871a:
        v2_val = data[pos + 12:pos + 8 + pair_len]
        break
    pos += 8 + pair_len

if v2_val is None:
    sys.exit("ERROR: APK Signature Scheme v2 block (0x7109871a) not found")

def read_len_prefixed(buf, off):
    n = struct.unpack_from("<I", buf, off)[0]
    return buf[off + 4:off + 4 + n], off + 4 + n

signers_buf, _ = read_len_prefixed(v2_val, 0)
signer_buf, _ = read_len_prefixed(signers_buf, 0)
signed_data, off = read_len_prefixed(signer_buf, 0)
signatures_buf, off = read_len_prefixed(signer_buf, off)
_, off = read_len_prefixed(signer_buf, off)

digests_buf, sd_off = read_len_prefixed(signed_data, 0)
certs_buf, sd_off = read_len_prefixed(signed_data, sd_off)
cert_der, _ = read_len_prefixed(certs_buf, 0)

cert_size = len(cert_der)
cert_sha256 = hashlib.sha256(cert_der).hexdigest()
print(f"APK v2 cert: size=0x{cert_size:x} ({cert_size} bytes), sha256={cert_sha256}")

if cert_size != expected_size or cert_sha256 != expected_hash:
    sys.exit(
        f"ERROR: APK certificate does NOT match official BakaSU key! "
        f"Expected (0x{expected_size:x}, {expected_hash}), got (0x{cert_size:x}, {cert_sha256})"
    )

digests = {}
d_off = 0
while d_off < len(digests_buf):
    item, d_off = read_len_prefixed(digests_buf, d_off)
    alg_id = struct.unpack_from("<I", item, 0)[0]
    dgst, _ = read_len_prefixed(item, 4)
    digests[alg_id] = dgst

sigs = []
s_off = 0
while s_off < len(signatures_buf):
    item, s_off = read_len_prefixed(signatures_buf, s_off)
    alg_id = struct.unpack_from("<I", item, 0)[0]
    sig, _ = read_len_prefixed(item, 4)
    sigs.append((alg_id, sig))

# 3. Verify cryptographic signature over signed_data using cert_der's public key
ALG_MAP = {
    0x0101: ("sha256", "rsa-pss"),
    0x0102: ("sha512", "rsa-pss"),
    0x0103: ("sha256", "rsa-pkcs1"),
    0x0104: ("sha512", "rsa-pkcs1"),
    0x0201: ("sha256", "ecdsa"),
    0x0202: ("sha512", "ecdsa"),
}

verified_alg = None
with tempfile.TemporaryDirectory() as td:
    cert_path = os.path.join(td, "cert.der")
    pub_path = os.path.join(td, "pub.pem")
    sd_path = os.path.join(td, "signed_data.bin")
    sig_path = os.path.join(td, "sig.bin")
    open(cert_path, "wb").write(cert_der)
    open(sd_path, "wb").write(signed_data)
    subprocess.run(
        ["openssl", "x509", "-inform", "DER", "-in", cert_path, "-pubkey", "-noout", "-out", pub_path],
        check=True,
    )
    for alg_id, sig_bytes in sigs:
        if alg_id not in ALG_MAP or alg_id not in digests:
            continue
        hash_name, mode = ALG_MAP[alg_id]
        open(sig_path, "wb").write(sig_bytes)
        cmd = ["openssl", "dgst", f"-{hash_name}", "-verify", pub_path, "-signature", sig_path]
        if mode == "rsa-pss":
            saltlen = "32" if hash_name == "sha256" else "64"
            cmd += ["-sigopt", "rsa_padding_mode:pss", "-sigopt", f"rsa_pss_saltlen:{saltlen}"]
        cmd.append(sd_path)
        res = subprocess.run(cmd, capture_output=True, text=True)
        if res.returncode != 0:
            sys.exit(f"ERROR: APK v2 signature verification FAILED for alg 0x{alg_id:04x}: {res.stderr.strip()}")
        verified_alg = (alg_id, hash_name, mode)
        break

if verified_alg is None:
    sys.exit("ERROR: No supported APK v2 signature algorithm found")

# 4. Verify 1MB-chunked content digest across Section 1 (entries), Section 3 (CD), Section 4 (patched EOCD)
alg_id, hash_name, mode = verified_alg
hash_fn = hashlib.sha256 if hash_name == "sha256" else hashlib.sha512

eocd_patched = bytearray(data[eocd:])
struct.pack_into("<I", eocd_patched, 16, blk_start)

sections = [
    memoryview(data)[0:blk_start],
    memoryview(data)[cd_offset:eocd],
    memoryview(eocd_patched),
]
chunk_size = 1024 * 1024
chunk_digests = []
for sec in sections:
    sec_len = len(sec)
    if sec_len == 0:
        continue
    for off in range(0, sec_len, chunk_size):
        chunk = sec[off:min(off + chunk_size, sec_len)]
        h = hash_fn()
        h.update(b"\xa5")
        h.update(struct.pack("<I", len(chunk)))
        h.update(chunk)
        chunk_digests.append(h.digest())

top = hash_fn()
top.update(b"\x5a")
top.update(struct.pack("<I", len(chunk_digests)))
for cd in chunk_digests:
    top.update(cd)
computed_digest = top.digest()

if computed_digest != digests[alg_id]:
    sys.exit(
        f"ERROR: APK v2 content digest MISMATCH! "
        f"computed={computed_digest.hex()}, signed={digests[alg_id].hex()}"
    )

print(
    f"Verified APK Signature Scheme v2 ({mode}/{hash_name}, {len(chunk_digests)} chunks): "
    f"cryptographic signature & full-file digest PASSED against official BakaSU key!"
)
PYEOF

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

echo "=== [4/5] Generating GPL-3.0 compliant README.txt & SHA256SUMS.txt ==="
cat > "$STAGE_DIR/README.txt" <<EOF
BakaSU Manager (Unmodified Official Upstream Mirror, APK v2 Verified)
=====================================================================

This directory mirrors the unmodified official arm64-v8a release APK of
BakaSU Manager built by upstream GitHub Actions CI, cryptographically verified
against KernelSU/kernel/manager/manager_sign.h (APK Signature Scheme v2) and
matching the BakaSU driver integrated into PixelOS 17 for OnePlus Ace 6 (ktm).

Upstream Project & License (GPL-3.0):
  Repository   : https://github.com/${UPSTREAM_REPO}
  License      : GNU General Public License v3.0 (see LICENSE in this directory)
  Source Tree  : https://github.com/${UPSTREAM_REPO}/tree/${MANAGER_SHA}
  Build Source : ${MANAGER_SOURCE}
  CI/Release   : ${RUN_URL}

Version & Integrity Details:
  Original APK : ${APK_ORIG_NAME}
  Mirrored APK : ${APK_DEST_NAME}
  File Size    : ${APK_SIZE} bytes
  SHA-256      : ${APK_SHA256}
  APK v2 Cert  : size=${EXPECTED_SIZE}, sha256=${EXPECTED_HASH} (PASSED)
  Manager SHA  : ${MANAGER_SHA} (exact kernel match: ${EXACT_MATCH})
  Kernel BakaSU: ${KERNEL_BAKASU_SHA} (${SHORT_KRN_BAKASU_SHA})
  ROM Kernel   : https://github.com/${KERNEL_REPO}/commit/${KERNEL_SHA}
EOF

printf '%s  %s\n' "$APK_SHA256" "$APK_DEST_NAME" > "$STAGE_DIR/${APK_DEST_NAME}.sha256sum"
printf '%s  %s\n' "$APK_SHA256" "$APK_DEST_NAME" > "$STAGE_DIR/SHA256SUMS.txt"

cat > "$STAGE_DIR/bakasu_release_note.txt" <<EOF
BakaSU Manager (matching kernel ${SHORT_KRN_BAKASU_SHA}, APK v2 verified):
- Direct download (SourceForge mirror): https://downloads.sourceforge.net/project/${SF_PROJECT}/${DEVICE}/bakasu-manager/${APK_DEST_NAME}
- Source: ${MANAGER_SOURCE} (${RUN_URL})
- Source code (GPL-3.0): https://github.com/${UPSTREAM_REPO}/tree/${MANAGER_SHA}
- APK SHA-256: ${APK_SHA256}
EOF

echo "Prepared BakaSU manager mirror files in $STAGE_DIR:"
ls -lh "$STAGE_DIR"

if [ "$DRY_RUN" -eq 1 ]; then
  echo "=== [5/5] DRY_RUN=1 — skipping SourceForge upload ==="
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

echo "=== [5/5] Uploading BakaSU manager mirror to SourceForge: $REMOTE_DIR ==="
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
