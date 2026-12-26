#!/usr/bin/env python3
"""Fail the firmware build if any FIT image would overflow RTL9617C U-Boot."""

from __future__ import annotations

import argparse
import gzip
import re
import shutil
import struct
import subprocess
import sys
from pathlib import Path

FIT_LIMIT = 48 * 1024 * 1024  # 50331648
KERNEL_LIMIT = 16 * 1024 * 1024  # 16777216
ARM64_MAGIC = b"ARM\x64"


def run_dumpimage(args: list[str]) -> str:
    proc = subprocess.run(
        ["dumpimage", *args],
        check=False,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(proc.stdout.strip() or f"dumpimage {' '.join(args)} failed")
    return proc.stdout


def parse_images(listing: str) -> list[dict[str, str]]:
    images: list[dict[str, str]] = []
    current: dict[str, str] | None = None
    for raw in listing.splitlines():
        line = raw.rstrip()
        match = re.match(r"\s*Image\s+(\d+)\s+\(([^)]+)\)\s*$", line)
        if match:
            if current:
                images.append(current)
            current = {"index": match.group(1), "name": match.group(2)}
            continue
        if current is None:
            continue
        field = re.match(r"\s*([A-Za-z][A-Za-z0-9 ]+):\s*(.*)$", line)
        if field:
            current[field.group(1).strip().lower()] = field.group(2).strip()
    if current:
        images.append(current)
    return images


def decompress_kernel(blob: bytes, compression: str) -> bytes:
    kind = (compression or "none").split()[0].lower()
    if kind in {"", "none", "uncompressed"}:
        return blob
    if kind in {"gzip", "gz"}:
        return gzip.decompress(blob)
    raise RuntimeError(f"unsupported kernel compression: {compression}")


def arm64_image_size(image: bytes) -> int | None:
    if len(image) < 64:
        return None
    magic = image[56:60]
    if magic != ARM64_MAGIC:
        return None
    return struct.unpack_from("<Q", image, 16)[0]


def is_recovery(path: Path) -> bool:
    name = path.name.lower()
    return "recovery" in name or "initramfs" in name


def inspect_itb(path: Path) -> dict[str, object]:
    size = path.stat().st_size
    listing = run_dumpimage(["-l", str(path)])
    images = parse_images(listing)
    kernel = next(
        (
            img
            for img in images
            if img.get("type", "").lower().startswith("kernel")
            or img.get("name", "").startswith("kernel")
        ),
        None,
    )
    if kernel is None:
        raise RuntimeError(f"{path.name}: FIT has no kernel image node")

    extracted = path.with_suffix(path.suffix + f".kernel-{kernel['index']}.bin")
    try:
        run_dumpimage(["-T", "flat_dt", "-p", kernel["index"], "-o", str(extracted), str(path)])
        compressed = extracted.read_bytes()
    finally:
        if extracted.exists():
            extracted.unlink()

    raw = decompress_kernel(compressed, kernel.get("compression", "none"))
    image_size = arm64_image_size(raw)
    has_initrd = any(
        "ramdisk" in img.get("type", "").lower()
        or "initrd" in img.get("name", "").lower()
        or img.get("type", "").lower().startswith("ramdisk")
        for img in images
    )
    return {
        "path": path,
        "size": size,
        "kernel_raw": len(raw),
        "image_size": image_size,
        "has_initrd": has_initrd,
        "recovery": is_recovery(path),
        "kernel_name": kernel.get("name", "kernel"),
        "compression": kernel.get("compression", "none"),
    }


def fmt_mib(n: int | None) -> str:
    if n is None:
        return "-"
    return f"{n / (1024 * 1024):.2f} MiB"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("firmware_dir", help="Directory that contains generated *.itb files")
    args = parser.parse_args()

    root = Path(args.firmware_dir)
    if not root.is_dir():
        print(f"::error::firmware directory does not exist: {root}", file=sys.stderr)
        return 1

    images = sorted(root.rglob("*.itb"))
    if not images:
        print(f"::error::no *.itb files found under {root}", file=sys.stderr)
        return 1

    if not shutil.which("dumpimage"):
        print("::error::dumpimage (u-boot-tools) is not installed", file=sys.stderr)
        return 1

    rows = []
    errors: list[str] = []
    for path in images:
        try:
            info = inspect_itb(path)
        except Exception as exc:  # noqa: BLE001 - surface parse failures as workflow errors
            errors.append(f"{path.name}: {exc}")
            continue
        rows.append(info)
        if info["size"] >= FIT_LIMIT:
            errors.append(
                f"{path.name}: FIT size {info['size']} >= {FIT_LIMIT} (48 MiB U-Boot ceiling)"
            )
        if info["kernel_raw"] >= KERNEL_LIMIT:
            errors.append(
                f"{path.name}: decompressed kernel-1 {info['kernel_raw']} >= {KERNEL_LIMIT} (16 MiB)"
            )
        image_size = info["image_size"]
        if image_size is None:
            errors.append(f"{path.name}: decompressed kernel-1 is not an ARM64 Image")
        elif image_size >= KERNEL_LIMIT:
            errors.append(
                f"{path.name}: ARM64 image_size {image_size} >= {KERNEL_LIMIT} (16 MiB)"
            )
        if info["recovery"] and not info["has_initrd"]:
            errors.append(
                f"{path.name}: recovery FIT has no separate RAMDisk/initrd node"
            )

    print("FIT / kernel boot-safety summary")
    print(
        f"{'image':<72} {'fit':>12} {'kernel':>12} {'image_size':>12} {'initrd':>8}"
    )
    for info in rows:
        print(
            f"{info['path'].name:<72} "
            f"{fmt_mib(info['size']):>12} "
            f"{fmt_mib(info['kernel_raw']):>12} "
            f"{fmt_mib(info['image_size']):>12} "
            f"{('yes' if info['has_initrd'] else 'no'):>8}"
        )

    if errors:
        for err in errors:
            print(f"::error::{err}")
        return 1
    print(f"checked {len(rows)} FIT image(s); all under 48 MiB / 16 MiB with separate recovery initrd")
    return 0


if __name__ == "__main__":
    sys.exit(main())
