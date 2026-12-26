#!/bin/sh
set -eu

KERNEL_CROSS="$1"
BUILD_DIR="$2"

LD="${KERNEL_CROSS}ld"
OBJCOPY="${KERNEL_CROSS}objcopy"
READELF="${KERNEL_CROSS}readelf"
PAHOLE="$(command -v pahole || true)"

if [ -z "$PAHOLE" ]; then
	echo "vmlinux-btf: host pahole (dwarves) not found in PATH" >&2
	exit 1
fi

if [ ! -s "$BUILD_DIR/shadow_btf_core.o" ]; then
	echo "vmlinux-btf: missing $BUILD_DIR/shadow_btf_core.o" >&2
	exit 1
fi

OBJS="$BUILD_DIR/shadow_btf_core.o"
for unit in modules private; do
	if [ -s "$BUILD_DIR/shadow_btf_${unit}.o" ]; then
		OBJS="$OBJS $BUILD_DIR/shadow_btf_${unit}.o"
	fi
done

echo "vmlinux-btf: linking $OBJS"
# shellcheck disable=SC2086
"$LD" -r -o "$BUILD_DIR/shadow_btf.o" $OBJS
"$READELF" -S "$BUILD_DIR/shadow_btf.o" | grep -q '\.debug_info'

if "$PAHOLE" --help 2>&1 | grep -q -- '--btf_encode_detached'; then
	"$PAHOLE" --btf_encode_detached="$BUILD_DIR/vmlinux" "$BUILD_DIR/shadow_btf.o"
else
	"$PAHOLE" -J "$BUILD_DIR/shadow_btf.o"
	"$OBJCOPY" --dump-section .BTF="$BUILD_DIR/vmlinux" "$BUILD_DIR/shadow_btf.o"
fi

test -s "$BUILD_DIR/vmlinux"
MAGIC="$(od -An -tx1 -N2 "$BUILD_DIR/vmlinux" | tr -d ' \n')"
if [ "$MAGIC" != "9feb" ]; then
	echo "vmlinux-btf: bad BTF magic '$MAGIC' (expected 9feb)" >&2
	exit 1
fi
echo "vmlinux-btf: generated detached BTF $(wc -c < "$BUILD_DIR/vmlinux") bytes (magic $MAGIC)"
