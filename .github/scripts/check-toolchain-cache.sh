#!/usr/bin/env bash
#
# 工具链缓存健康检查
#
# 两个 workflow 共用：
#   .github/workflows/openwrt-builder.yml
#   .github/workflows/toolchain-builder.yml
#
# OpenWrt / OpenONU 的 $(STAGING_DIR) 是 staging_dir/target-<arch>_musl，
# 不会在 staging_dir/ 根目录写 .prepared。完成戳在已缓存的 host / toolchain 目录里。
#
# 用法：
#   check-toolchain-cache.sh check   [openwrt 目录]
#   check-toolchain-cache.sh discard [openwrt 目录]
#
# check：全部通过则打印 healthy=true 并退出 0；否则把失败项打到 stderr，退出 1。
# discard：删掉恢复出来的 host / toolchain 目录，让 make 从头重编。
#

set -euo pipefail

CMD="${1:-}"
TOPDIR="${2:-/workdir/openwrt}"

usage() {
	echo "用法: $0 check|discard [openwrt 目录]" >&2
	exit 2
}

if [ -z "$CMD" ]; then
	usage
fi

if [ ! -d "$TOPDIR" ]; then
	echo "目录不存在: $TOPDIR" >&2
	exit 1
fi

fail_item() {
	local item="$1"
	FAILS+=("$item")
}

first_match() {
	local pattern="$1"
	local candidate
	shopt -s nullglob
	for candidate in $pattern; do
		if [ -e "$candidate" ]; then
			printf '%s\n' "$candidate"
			shopt -u nullglob
			return 0
		fi
	done
	shopt -u nullglob
	return 1
}

check_health() {
	FAILS=()

	if [ ! -e "$TOPDIR/staging_dir/host/.prepared" ]; then
		fail_item "staging_dir/host/.prepared 不存在"
	fi

	if ! first_match "$TOPDIR/staging_dir/host/stamp/.tools_compile_*" >/dev/null; then
		fail_item "staging_dir/host/stamp/.tools_compile_* 不存在"
	fi

	if ! first_match "$TOPDIR/staging_dir/toolchain-*/stamp/.gcc_final_installed" >/dev/null; then
		fail_item "staging_dir/toolchain-*/stamp/.gcc_final_installed 不存在"
	fi

	if [ ! -f "$TOPDIR/staging_dir/host/share/aclocal/libtool.m4" ]; then
		fail_item "staging_dir/host/share/aclocal/libtool.m4 不存在"
	fi

	local tool
	for tool in aclocal autoconf automake; do
		if [ ! -x "$TOPDIR/staging_dir/host/bin/$tool" ]; then
			fail_item "staging_dir/host/bin/$tool 不存在或不可执行"
		fi
	done

	local gcc="" candidate
	shopt -s nullglob
	for candidate in "$TOPDIR"/staging_dir/toolchain-*/bin/*-gcc; do
		if [ -x "$candidate" ]; then
			gcc="$candidate"
			break
		fi
	done
	shopt -u nullglob

	if [ -z "$gcc" ]; then
		fail_item "找不到 staging_dir/toolchain-*/bin/*-gcc"
	elif ! "$gcc" --version >/dev/null 2>&1; then
		fail_item "交叉编译器无法执行 --version: $gcc"
	fi

	if [ "${#FAILS[@]}" -eq 0 ]; then
		echo "healthy=true"
		return 0
	fi

	local joined=""
	local item
	for item in "${FAILS[@]}"; do
		if [ -n "$joined" ]; then
			joined="${joined}; "
		fi
		joined="${joined}${item}"
	done
	echo "healthy=false"
	echo "$joined" >&2
	return 1
}

discard_cache() {
	rm -rf "$TOPDIR/staging_dir/host"
	rm -rf "$TOPDIR"/staging_dir/toolchain-*
	rm -rf "$TOPDIR/build_dir/host"
	rm -rf "$TOPDIR"/build_dir/toolchain-*
	echo "已删除损坏的工具链缓存目录: $TOPDIR"
}

case "$CMD" in
	check)
		check_health
		;;
	discard)
		discard_cache
		;;
	*)
		usage
		;;
esac
