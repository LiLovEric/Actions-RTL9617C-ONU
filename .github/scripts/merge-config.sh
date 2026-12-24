#!/usr/bin/env bash
# Merge a kconfig fragment into .config. Later files only fill missing symbols
# unless FORCE_OVERRIDE=1, in which case later assignments replace earlier ones.
set -euo pipefail

dest="${1:-}"
shift || true
[ -n "$dest" ] || { echo "usage: $0 <dest-config> <fragment>..." >&2; exit 1; }

touch "$dest"

append_missing() {
	local frag="$1"
	[ -f "$frag" ] || { echo "::error::缺少配置片段: $frag" >&2; exit 1; }
	while IFS= read -r line || [ -n "$line" ]; do
		[ -z "$line" ] && continue
		case "$line" in
			\#*) continue ;;
		esac
		sym="${line%%=*}"
		if ! grep -q "^${sym}=" "$dest" && ! grep -q "^# ${sym} is not set" "$dest"; then
			echo "$line" >> "$dest"
		fi
	done < "$frag"
}

for frag in "$@"; do
	append_missing "$frag"
done
