#!/bin/sh
set -eu

KDIR="$1"
BUILD_DIR="$2"
DEST_DIR="$3"
FALLBACK_VER="$4"

KREL="$(cat "$KDIR/include/config/kernel.release" 2>/dev/null || echo "$FALLBACK_VER")"

install -d -m 0755 "$DEST_DIR/usr/lib/debug/boot"
install -m 0644 "$BUILD_DIR/vmlinux" "$DEST_DIR/usr/lib/debug/boot/vmlinux"
ln -sf vmlinux "$DEST_DIR/usr/lib/debug/boot/vmlinux-$KREL"

install -d -m 0755 "$DEST_DIR/usr/share/vmlinux-btf"
printf '%s\n' "$KREL" > "$DEST_DIR/usr/share/vmlinux-btf/version"
