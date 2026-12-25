#!/usr/bin/env bash
# Merge a kconfig fragment into .config.
#   CONFIG_FOO=y          later files only fill missing symbols
#   # CONFIG_FOO is not set
#                         later files always disable the symbol, even if an
#                         earlier fragment enabled it
# FORCE_OVERRIDE=1 makes later CONFIG_FOO= assignments replace earlier ones.
set -euo pipefail

dest="${1:-}"
shift || true
[ -n "$dest" ] || { echo "usage: $0 <dest-config> <fragment>..." >&2; exit 1; }

touch "$dest"

drop_symbol() {
	local sym="$1"
	sed -i -E "/^${sym}=/d; /^# ${sym} is not set$/d" "$dest"
}

symbol_present() {
	local sym="$1"
	grep -q "^${sym}=" "$dest" || grep -q "^# ${sym} is not set" "$dest"
}

append_fragment() {
	local frag="$1"
	[ -f "$frag" ] || { echo "::error::缺少配置片段: $frag" >&2; exit 1; }
	while IFS= read -r line || [ -n "$line" ]; do
		[ -z "$line" ] && continue
		# Package symbols keep hyphens, e.g. CONFIG_PACKAGE_luci-app-upnp.
		case "$line" in
			'# CONFIG_'*' is not set')
				sym="${line#'# '}"
				sym="${sym%' is not set'}"
				drop_symbol "$sym"
				echo "# ${sym} is not set" >> "$dest"
				continue
				;;
		esac
		case "$line" in
			\#*) continue ;;
		esac
		sym="${line%%=*}"
		if [ "${FORCE_OVERRIDE:-0}" = "1" ]; then
			drop_symbol "$sym"
			echo "$line" >> "$dest"
		elif ! symbol_present "$sym"; then
			echo "$line" >> "$dest"
		fi
	done < "$frag"
}

for frag in "$@"; do
	append_fragment "$frag"
done
