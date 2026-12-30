#!/usr/bin/env python3
"""Generate PixelOS 17 (net.pixelos.ota / NetworkUpdate.kt) OTA JSON and SHA-256."""

import argparse
import hashlib
import json
import os
import re
import sys
import zipfile


def parse_ota_metadata(zip_path: str) -> dict:
    meta = {}
    with zipfile.ZipFile(zip_path, "r") as zf:
        raw = zf.read("META-INF/com/android/metadata").decode("utf-8", errors="replace")
    for line in raw.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            meta[k.strip()] = v.strip()
    return meta


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def validate_ota_property_files(prop_files: str, package_size: int) -> None:
    ranges = {}
    for token in prop_files.split(","):
        parts = token.strip().split(":", 2)
        if len(parts) != 3:
            raise ValueError(f"Malformed ota-property-files entry: {token}")
        name = parts[0].strip()
        offset = int(parts[1].strip())
        length = int(parts[2].strip())
        if not name or offset < 0 or length <= 0 or offset + length > package_size:
            raise ValueError(f"Invalid range for {name}: {offset}:{length} (size={package_size})")
        ranges[name] = (offset, length)
    if "payload.bin" in ranges:
        for required in ("payload_metadata.bin", "payload_properties.txt"):
            if required not in ranges:
                raise ValueError(f"ota-property-files missing required A/B entry: {required}")


def detect_version(filename: str, explicit: str) -> str:
    if explicit:
        return explicit
    m = re.search(r"PixelOS_[^-]+-(\d+\.\d+)-", filename)
    return m.group(1) if m else "17.2"


def main() -> None:
    ap = argparse.ArgumentParser(description="Generate PixelOS 17 Updater JSON & SHA-256")
    ap.add_argument("zip_path", help="Path to built PixelOS_ktm-*.zip")
    ap.add_argument("--device", default="ktm")
    ap.add_argument("--version", default="", help="Override PixelOS version (auto-detected from filename if omitted)")
    ap.add_argument("--sf-project", default="pixelos-ktm")
    ap.add_argument("--publish-name", default="", help="Override published filename (e.g. *-UNOFFICIAL.zip)")
    ap.add_argument("--download-url", default="", help="Override direct HTTPS download URL")
    ap.add_argument("--out-dir", required=True)
    args = ap.parse_args()

    zip_path = os.path.abspath(args.zip_path)
    filename = args.publish_name or os.path.basename(zip_path)
    size = os.path.getsize(zip_path)
    meta = parse_ota_metadata(zip_path)

    timestamp = int(meta["post-timestamp"])
    os_patch_level = meta["post-security-patch-level"]
    os_sdk_level = int(meta["post-sdk-level"])
    ota_property_files = meta.get("ota-property-files", "").strip()

    if timestamp <= 0:
        raise ValueError(f"Invalid post-timestamp: {timestamp}")
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", os_patch_level):
        raise ValueError(f"Invalid post-security-patch-level: {os_patch_level}")
    if os_sdk_level <= 0:
        raise ValueError(f"Invalid post-sdk-level: {os_sdk_level}")
    if ota_property_files:
        validate_ota_property_files(ota_property_files, size)

    digest = sha256_file(zip_path)
    if not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise ValueError(f"Invalid sha256: {digest}")

    url = args.download_url or (
        f"https://downloads.sourceforge.net/project/{args.sf_project}/{args.device}/{filename}"
    )
    if not url.startswith("https://"):
        raise ValueError(f"Download URL must use HTTPS: {url}")

    file_entry = {
        "filename": filename,
        "os_patch_level": os_patch_level,
        "os_sdk_level": os_sdk_level,
        "sha256": digest,
        "size": size,
        "url": url,
    }
    if ota_property_files:
        file_entry["ota_property_files"] = ota_property_files

    version = detect_version(filename, args.version)
    payload = [
        {
            "datetime": timestamp,
            "files": [file_entry],
            "version": version,
        }
    ]

    os.makedirs(args.out_dir, exist_ok=True)
    json_path = os.path.join(args.out_dir, f"{args.device}.json")
    sha_path = os.path.join(args.out_dir, f"{filename}.sha256sum")

    with open(json_path, "w", encoding="utf-8") as f:
        json.dump(payload, f, indent=4)
        f.write("\n")

    with open(sha_path, "w", encoding="utf-8") as f:
        f.write(f"{digest}  {filename}\n")

    print(f"Wrote {json_path}")
    print(f"Wrote {sha_path}")
    print(f"  filename       = {filename}")
    print(f"  version        = {version}")
    print(f"  datetime       = {timestamp}")
    print(f"  os_patch_level = {os_patch_level}")
    print(f"  os_sdk_level   = {os_sdk_level}")
    print(f"  size           = {size}")
    print(f"  sha256         = {digest}")
    print(f"  streaming A/B  = {'yes' if ota_property_files else 'no'}")


if __name__ == "__main__":
    main()
