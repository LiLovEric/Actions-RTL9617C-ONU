#!/usr/bin/env bash
#
# Resolve firmware source, default branch, model -> device profile, and
# verify that the cloned tree actually supports the requested PT1500 model.
#
# Usage:
#   resolve-build.sh plan   <source> <branch|auto> <model>
#   resolve-build.sh verify <openwrt-dir> <model>
#
# plan writes key=value lines to stdout (and GITHUB_OUTPUT when set).
# verify inspects the cloned tree and fails if the model is missing.
#

set -euo pipefail

die() {
	echo "::error::$*" >&2
	exit 1
}

emit() {
	local key="$1" val="$2"
	printf '%s=%s\n' "$key" "$val"
	if [ -n "${GITHUB_OUTPUT:-}" ]; then
		printf '%s=%s\n' "$key" "$val" >>"$GITHUB_OUTPUT"
	fi
}

normalize_source() {
	local src="${1:-}"
	src="${src#https://github.com/}"
	src="${src%.git}"
	src="${src%/}"
	printf '%s\n' "$src"
}

plan() {
	local source branch model
	source="$(normalize_source "${1:-}")"
	branch="${2:-auto}"
	model="${3:-}"

	local repo_url="" default_branch="" source_id="" config_overlay=""
	local add_plugins="true" kernel_hint=""

	case "$source" in
		lyq1996/rtl9617c-openwrt)
			repo_url="https://github.com/lyq1996/rtl9617c-openwrt"
			default_branch="refactor"
			source_id="lyq1996"
			config_overlay="configs/lyq1996.config"
			kernel_hint="6.18"
			;;
		crysister/rtl9617c-immortalwrt)
			repo_url="https://github.com/crysister/rtl9617c-immortalwrt"
			default_branch="master"
			source_id="crysister"
			config_overlay="configs/crysister.config"
			kernel_hint="6.18"
			;;
		OpenONU/OpenONU)
			repo_url="https://github.com/OpenONU/OpenONU"
			default_branch="main"
			source_id="openonu"
			config_overlay="configs/openonu.config"
			# OpenONU RTL9617C images must stay inside the U-Boot 48 MiB window
			# and keep the kernel Image under 16 MiB. Heavy extras such as
			# OpenClash / Honk / kernel BTF are therefore not applied.
			add_plugins="false"
			kernel_hint="7.4"
			;;
		*)
			die "不支持的源码: '${1:-}'。可选: lyq1996/rtl9617c-openwrt, crysister/rtl9617c-immortalwrt, OpenONU/OpenONU"
			;;
	esac

	if [ -z "$branch" ] || [ "$branch" = "auto" ]; then
		branch="$default_branch"
	fi

	local profiles=""
	case "$model" in
		PT1500-H10|youhua_pt1500_h10_2p5g)
			model="PT1500-H10"
			profiles="youhua_pt1500_h10_2p5g"
			;;
		PT1500-H01|youhua_pt1500_h01_2p5g)
			model="PT1500-H01"
			profiles="youhua_pt1500_h01_2p5g"
			;;
		all)
			profiles="youhua_pt1500_h10_2p5g youhua_pt1500_h01_2p5g"
			;;
		*)
			die "不支持的机型: '${model}'。起步机型只有 PT1500-H10、PT1500-H01、all"
			;;
	esac

	emit SOURCE "$source"
	emit SOURCE_ID "$source_id"
	emit REPO_URL "$repo_url"
	emit REPO_BRANCH "$branch"
	emit MODEL "$model"
	emit PROFILES "$profiles"
	emit CONFIG_OVERLAY "$config_overlay"
	emit ADD_TEMPLATE_PLUGINS "$add_plugins"
	emit KERNEL_HINT "$kernel_hint"
}

# Extract profile -> DEVICE_MODEL from an OpenWrt image Makefile.
list_profiles() {
	local makefile="$1"
	awk '
		/^define Device\/[^\/]+$/ {
			name=$0
			sub(/^define Device\//, "", name)
			if (name != "Default") current=name
			next
		}
		current != "" && $1 == "DEVICE_MODEL" {
			model=$0
			sub(/^[^=]*:=[[:space:]]*/, "", model)
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", model)
			print current "\t" model
		}
		/^endef/ { current="" }
	' "$makefile"
}

detect_target() {
	local topdir="$1"
	local candidate makefile board
	for candidate in taurus rtl9617c; do
		makefile="$topdir/target/linux/${candidate}/image/Makefile"
		if [ -f "$makefile" ]; then
			board="$candidate"
			printf '%s\n' "$board"
			return 0
		fi
	done
	return 1
}

verify() {
	local topdir="${1:-}"
	local model="${2:-}"
	[ -d "$topdir" ] || die "源码目录不存在: $topdir"
	[ -n "$model" ] || die "verify 需要机型参数"

	local target
	if ! target="$(detect_target "$topdir")"; then
		die "在 $topdir 中找不到 RTL9617C/Taurus 机型定义（已检查 target/linux/taurus 与 target/linux/rtl9617c）"
	fi

	local makefile="$topdir/target/linux/${target}/image/Makefile"
	local subtarget="generic"
	if [ ! -d "$topdir/target/linux/${target}/${subtarget}" ]; then
		die "目标 ${target} 缺少 subtarget ${subtarget}"
	fi

	echo "检测到目标: ${target}/${subtarget}"
	echo "机型定义: $makefile"
	echo "--- 上游已声明的 PT1500 机型 ---"
	list_profiles "$makefile" | awk -F '\t' '$2 ~ /^PT1500-/ { print "  " $1 " -> " $2 }'

	local wanted_models=""
	case "$model" in
		PT1500-H10|PT1500-H01) wanted_models="$model" ;;
		all) wanted_models="PT1500-H10 PT1500-H01" ;;
		*) die "verify 收到未知机型: $model" ;;
	esac

	local resolved=""
	local want expected_profile found_profile found_model
	for want in $wanted_models; do
		case "$want" in
			PT1500-H10) expected_profile="youhua_pt1500_h10_2p5g" ;;
			PT1500-H01) expected_profile="youhua_pt1500_h01_2p5g" ;;
		esac

		found_profile=""
		found_model=""
		while IFS=$'\t' read -r prof mdl; do
			if [ "$mdl" = "$want" ]; then
				found_profile="$prof"
				found_model="$mdl"
				break
			fi
		done < <(list_profiles "$makefile")

		if [ -z "$found_profile" ]; then
			echo "::error::源码不支持机型 ${want}。" >&2
			echo "::error::已在 ${makefile} 中查找 DEVICE_MODEL := ${want}。" >&2
			echo "::error::当前可用 profile:" >&2
			list_profiles "$makefile" | sed 's/^/::error::  /' >&2
			exit 1
		fi

		if [ "$found_profile" != "$expected_profile" ]; then
			echo "::warning::机型 ${want} 的上游 profile 名是 ${found_profile}，与模板常用名 ${expected_profile} 不同，将使用上游实际名称"
		fi

		# Confirm the matching DTS exists so we never silently build another board.
		local dts_guess=""
		case "$want" in
			PT1500-H10) dts_guess="rtl9617c-pt1500-h10-2p5g.dts" ;;
			PT1500-H01) dts_guess="rtl9617c-pt1500-h01-2p5g.dts" ;;
		esac
		if [ ! -f "$topdir/target/linux/${target}/dts/${dts_guess}" ]; then
			die "机型 ${want} 的 profile ${found_profile} 存在，但缺少 DTS ${dts_guess}，拒绝继续"
		fi

		resolved="${resolved:+$resolved }${found_profile}"
		echo "✅ ${want} -> ${found_profile} (${found_model})"
	done

	emit TARGET "$target"
	emit SUBTARGET "$subtarget"
	emit RESOLVED_PROFILES "$resolved"
	if [ "$model" = "all" ]; then
		emit PROFILE "all"
	else
		emit PROFILE "$resolved"
	fi
}

cmd="${1:-}"
shift || true
case "$cmd" in
	plan) plan "$@" ;;
	verify) verify "$@" ;;
	*)
		echo "用法: $0 plan <source> <branch|auto> <model>" >&2
		echo "      $0 verify <openwrt-dir> <model>" >&2
		exit 1
		;;
esac
