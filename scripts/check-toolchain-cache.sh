#!/usr/bin/env bash
#
# 工具链缓存健康检查
#
# 两个 workflow 通过 .github/actions/toolchain-cache 共用。
#
# OpenWrt / OpenONU 的 $(STAGING_DIR) 是 staging_dir/target-<arch>_musl，
# 不会在 staging_dir/ 根目录写 .prepared。完成戳在已缓存的 host / toolchain 目录里。
#
# 用法：
#   check-toolchain-cache.sh check     [openwrt 目录]
#   check-toolchain-cache.sh discard   [openwrt 目录]
#   check-toolchain-cache.sh repair    [openwrt 目录]
#   check-toolchain-cache.sh reconcile [openwrt 目录]
#
# check：全部通过则打印 healthy=true 并退出 0；否则把失败项打到 stderr，退出 1。
# discard：删掉恢复出来的 host / toolchain 目录，让 make 从头重编。
# repair：libtool 宏缺失时去掉 .libtool_installed，让 tools/libtool 重新安装。
# reconcile：先 tools/stamp-compile，再检查；不健康则 repair 并重编 libtool。
#

set -euo pipefail

CMD="${1:-}"
TOPDIR="${2:-/workdir/openwrt}"

usage() {
	echo "用法: $0 check|discard|repair|reconcile [openwrt 目录]" >&2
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

host_bin() {
	printf '%s\n' "$TOPDIR/staging_dir/host/bin/$1"
}

aclocal_dir() {
	printf '%s\n' "$TOPDIR/staging_dir/host/share/aclocal"
}

require_host_tool() {
	local tool="$1"
	local path
	path="$(host_bin "$tool")"
	if [ ! -x "$path" ]; then
		fail_item "staging_dir/host/bin/$tool 不存在或不可执行"
		return 1
	fi
	return 0
}

require_aclocal_macro() {
	local macro="$1"
	if [ ! -f "$(aclocal_dir)/$macro" ]; then
		fail_item "staging_dir/host/share/aclocal/$macro 不存在"
		return 1
	fi
	return 0
}

# Collapse a probe log into one stderr line so Actions can show why LT_INIT failed.
probe_reason() {
	local log="$1"
	local text=""
	if [ -f "$log" ]; then
		text="$(tr '\n' ' ' < "$log" | sed 's/[[:space:]][[:space:]]*/ /g; s/^ //; s/ $//' | cut -c1-400)"
	fi
	if [ -n "$text" ]; then
		printf ': %s' "$text"
	fi
}

# OpenWrt's staging_dir/host/bin/aclocal is a wrapper:
#   ${STAGING_DIR_HOST}/bin/aclocal.real $ACLOCAL_INCLUDE $@
# Relocatable autoconf/automake also read STAGING_DIR_HOST for perl @INC,
# m4, autom4te, and share/aclocal. A bare shell call leaves STAGING_DIR_HOST
# empty, so the wrapper executes /bin/aclocal.real and a healthy tree looks
# broken.
host_autotools_env() {
	local hostdir="$TOPDIR/staging_dir/host"
	local include="" candidate staging_dir=""

	export STAGING_DIR_HOST="$hostdir"
	shopt -s nullglob
	for candidate in "$TOPDIR"/staging_dir/target-*; do
		if [ -d "$candidate" ]; then
			staging_dir="$candidate"
			break
		fi
	done
	for candidate in "$hostdir/share/aclocal" "$hostdir"/share/aclocal-*; do
		if [ -d "$candidate" ]; then
			include="${include:+$include }-I $candidate"
		fi
	done
	shopt -u nullglob

	export STAGING_DIR="${staging_dir:-$TOPDIR/staging_dir}"
	export PATH="$hostdir/bin:$PATH"
	export ACLOCAL_INCLUDE="$include"
	export ACLOCAL="$hostdir/bin/aclocal"
	export AUTOCONF="$hostdir/bin/autoconf"
	export AUTOMAKE="$hostdir/bin/automake"
	export AUTOHEADER="$hostdir/bin/autoheader"
	[ -x "$hostdir/bin/m4" ] && export M4="$hostdir/bin/m4"
	[ -x "$hostdir/bin/autom4te" ] && export AUTOM4TE="$hostdir/bin/autom4te"
}

# OpenWrt package autoreconf 依赖 host aclocal 能展开 LT_INIT。
# 只检查文件存在不够：宏文件损坏或 aclocal 搜不到时，musl-fts 仍会在
# automake 阶段报 LIBTOOL undefined。
probe_libtool_macros() {
	local aclocal autoconf tmp log
	aclocal="$(host_bin aclocal)"
	autoconf="$(host_bin autoconf)"

	if [ ! -x "$aclocal" ]; then
		fail_item "staging_dir/host/bin/aclocal 不存在或不可执行"
		return 1
	fi

	tmp="$(mktemp -d)"
	log="$tmp/probe.log"
	cat > "$tmp/configure.ac" <<'EOF'
AC_INIT([rtl9617c-libtool-probe], [0])
LT_INIT
AC_CONFIG_FILES([Makefile])
AC_OUTPUT
EOF

	if ! (
		cd "$tmp" || exit 1
		host_autotools_env
		"$aclocal" -I "$(aclocal_dir)" --output=aclocal.m4
	) >"$log" 2>&1; then
		fail_item "host aclocal 无法展开 LT_INIT$(probe_reason "$log")"
		rm -rf "$tmp"
		return 1
	fi

	if [ ! -f "$tmp/aclocal.m4" ]; then
		fail_item "host aclocal 找不到 LT_INIT / AC_PROG_LIBTOOL: aclocal 未生成 aclocal.m4$(probe_reason "$log")"
		rm -rf "$tmp"
		return 1
	fi

	if ! grep -Eq 'LT_INIT|AC_PROG_LIBTOOL|_LT_DECL|LT_INIT_DECL' "$tmp/aclocal.m4"; then
		fail_item "host aclocal 找不到 LT_INIT / AC_PROG_LIBTOOL$(probe_reason "$log")"
		rm -rf "$tmp"
		return 1
	fi

	if [ -x "$autoconf" ]; then
		if ! (
			cd "$tmp" || exit 1
			host_autotools_env
			"$autoconf" --prepend-include="$(aclocal_dir)" -o configure.probe
		) >"$log" 2>&1; then
			fail_item "host autoconf 无法生成含 LT_INIT 的 configure$(probe_reason "$log")"
			rm -rf "$tmp"
			return 1
		fi
		if [ ! -f "$tmp/configure.probe" ] || grep -q '^LT_INIT$' "$tmp/configure.probe"; then
			fail_item "生成的 configure 仍含未展开的 LT_INIT$(probe_reason "$log")"
			rm -rf "$tmp"
			return 1
		fi
	fi

	rm -rf "$tmp"
	return 0
}

check_health() {
	FAILS=()

	if [ ! -e "$TOPDIR/staging_dir/host/.prepared" ]; then
		fail_item "staging_dir/host/.prepared 不存在"
	fi

	if ! first_match "$TOPDIR/staging_dir/host/stamp/.tools_compile_*" >/dev/null; then
		fail_item "staging_dir/host/stamp/.tools_compile_* 不存在"
	fi

	if [ ! -e "$TOPDIR/staging_dir/host/stamp/.libtool_installed" ]; then
		fail_item "staging_dir/host/stamp/.libtool_installed 不存在"
	fi

	if ! first_match "$TOPDIR/staging_dir/toolchain-*/stamp/.gcc_final_installed" >/dev/null; then
		fail_item "staging_dir/toolchain-*/stamp/.gcc_final_installed 不存在"
	fi

	local macro
	for macro in libtool.m4 ltoptions.m4 ltsugar.m4 ltversion.m4 lt~obsolete.m4; do
		require_aclocal_macro "$macro" || true
	done

	if [ -f "$(aclocal_dir)/libtool.m4" ] && ! grep -q 'LT_INIT' "$(aclocal_dir)/libtool.m4"; then
		fail_item "staging_dir/host/share/aclocal/libtool.m4 已损坏或不含 LT_INIT"
	fi

	local tool
	for tool in aclocal autoconf automake autoheader libtoolize libtool m4; do
		require_host_tool "$tool" || true
	done

	if [ -x "$(host_bin libtoolize)" ] && ! "$(host_bin libtoolize)" --version >/dev/null 2>&1; then
		fail_item "staging_dir/host/bin/libtoolize 无法执行 --version"
	fi

	if [ "${#FAILS[@]}" -eq 0 ]; then
		probe_libtool_macros || true
	fi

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

repair_libtool() {
	local missing=0
	local macro
	for macro in libtool.m4 ltoptions.m4 ltsugar.m4 ltversion.m4 lt~obsolete.m4; do
		if [ ! -f "$(aclocal_dir)/$macro" ]; then
			missing=1
			break
		fi
	done

	if [ "$missing" -eq 0 ] && [ -e "$TOPDIR/staging_dir/host/stamp/.libtool_installed" ]; then
		echo "libtool 宏完整，无需修复"
		return 0
	fi

	# tools/libtool 的 Prepare/Configure 会卸载 aclocal 宏。若
	# .libtool_installed 仍指向未来，make 会跳过重新安装。
	rm -f "$TOPDIR/staging_dir/host/stamp/.libtool_installed"
	echo "已移除 staging_dir/host/stamp/.libtool_installed，准备重新安装 host libtool"
}

reconcile_cache() {
	if [ ! -f "$TOPDIR/.config" ]; then
		echo "缺少 $TOPDIR/.config，无法 reconcile 工具链缓存" >&2
		return 1
	fi

	echo "对齐恢复后的 host tools：make tools/stamp-compile"
	if ! make -C "$TOPDIR" -j"$(nproc)" tools/stamp-compile; then
		echo "tools/stamp-compile 失败，改为从头编译工具链" >&2
		discard_cache
		return 1
	fi

	if check_health; then
		echo "tools/stamp-compile 之后缓存仍健康"
		return 0
	fi

	echo "tools/stamp-compile 之后 libtool/autotools 不完整，尝试修复" >&2
	repair_libtool
	if ! make -C "$TOPDIR" -j"$(nproc)" tools/libtool/compile; then
		echo "重新安装 tools/libtool 失败，改为从头编译工具链" >&2
		discard_cache
		return 1
	fi

	if check_health; then
		echo "已重新安装 host libtool，缓存恢复健康"
		return 0
	fi

	echo "修复后缓存仍不健康，已丢弃并改为从头编译" >&2
	discard_cache
	return 1
}

case "$CMD" in
	check)
		check_health
		;;
	discard)
		discard_cache
		;;
	repair)
		repair_libtool
		;;
	reconcile)
		reconcile_cache
		;;
	*)
		usage
		;;
esac
