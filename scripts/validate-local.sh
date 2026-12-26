#!/usr/bin/env bash
# Local / CI checks that do not compile firmware.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

fail=0
note() { printf '== %s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

note "shell syntax"
while IFS= read -r -d '' f; do
  if ! bash -n "$f"; then
    bad "bash -n $f"
  else
    echo "  ok  $f"
  fi
done < <(find . -path './.git' -prune -o -type f -name '*.sh' -print0)

note "python syntax"
python3 -m py_compile scripts/check-fit-images.py
echo "  ok  scripts/check-fit-images.py"

note "python yaml parse"
python3 - <<'PY'
import pathlib, sys
try:
    import yaml
except ImportError:
    sys.stderr.write("PyYAML is required\n")
    sys.exit(1)

files = (
    list(pathlib.Path(".github").rglob("*.yml"))
    + list(pathlib.Path(".github").rglob("*.yaml"))
)
if not files:
    sys.stderr.write("no workflow yaml found\n")
    sys.exit(1)
for p in files:
    with p.open() as fh:
        data = yaml.safe_load(fh)
    if not isinstance(data, dict):
        sys.stderr.write(f"{p} did not parse to a mapping\n")
        sys.exit(1)
    print(f"  ok  {p}")

for action in (
    ".github/actions/build-env/action.yml",
    ".github/actions/prepare-source/action.yml",
    ".github/actions/toolchain-cache/action.yml",
):
    data = yaml.safe_load(pathlib.Path(action).read_text())
    runs = data.get("runs") or {}
    if runs.get("using") != "composite":
        sys.stderr.write(f"{action} is not a composite action\n")
        sys.exit(1)
    if not runs.get("steps"):
        sys.stderr.write(f"{action} has no steps\n")
        sys.exit(1)
    print(f"  ok  composite {action}")
PY

note "workflow_dispatch inputs"
python3 - <<'PY'
import pathlib, sys, yaml
wf = yaml.safe_load(pathlib.Path(".github/workflows/openwrt-builder.yml").read_text())
# PyYAML maps the GitHub key `on` to boolean True.
trigger = wf.get("on", wf.get(True))
inputs = trigger["workflow_dispatch"]["inputs"]
needed = {
    "source": {
        "lyq1996/rtl9617c-openwrt",
        "crysister/rtl9617c-immortalwrt",
        "OpenONU/OpenONU",
    },
    "model": {"PT1500-H10", "PT1500-H01", "all"},
    "reuse_toolchain": {"true", "false"},
    "upload_release": {"true", "false"},
}
for key, expected in needed.items():
    if key not in inputs:
        sys.stderr.write(f"missing input {key}\n")
        sys.exit(1)
    options = set(inputs[key].get("options") or [])
    if options != expected:
        sys.stderr.write(f"{key} options {sorted(options)} != {sorted(expected)}\n")
        sys.exit(1)
    print(f"  ok  input {key}: {sorted(options)}")
PY

note "resolve-build plan"
for src in lyq1996/rtl9617c-openwrt crysister/rtl9617c-immortalwrt OpenONU/OpenONU; do
  for model in PT1500-H10 PT1500-H01 all; do
    out=$(bash scripts/resolve-build.sh plan "$src" auto "$model")
    echo "$out" | grep -q "^SOURCE=${src}$" || bad "plan source $src"
    echo "$out" | grep -q "^MODEL=" || bad "plan model $model"
    echo "$out" | grep -q "^CONFIG_OVERLAY=configs/sources/" || bad "plan overlay $src"
    if echo "$out" | grep -q "^ADD_TEMPLATE_PLUGINS="; then
      bad "plan should not gate plugins per source ($src)"
    fi
  done
done
if bash scripts/resolve-build.sh plan "not-a-source" auto PT1500-H10 >/tmp/plan-bad.out 2>/tmp/plan-bad.err; then
  bad "unknown source should fail"
else
  echo "  ok  unknown source rejected"
fi
if bash scripts/resolve-build.sh plan lyq1996/rtl9617c-openwrt auto TYFZA1 >/tmp/plan-bad.out 2>/tmp/plan-bad.err; then
  bad "unsupported model should fail"
else
  echo "  ok  unsupported model rejected"
fi

note "resolve-build verify against cloned trees if present"
verify_tree() {
  local dir="$1" label="$2"
  if [ ! -d "$dir/target/linux" ]; then
    if [ "${VALIDATE_REQUIRE_TREES:-0}" = "1" ]; then
      bad "$label tree missing at $dir"
      return 0
    fi
    echo "  skip $label (tree not cloned at $dir)"
    return 0
  fi
  bash scripts/resolve-build.sh verify "$dir" PT1500-H10 >/tmp/verify.out
  grep -q "youhua_pt1500_h10_2p5g" /tmp/verify.out || bad "$label H10 mapping"
  bash scripts/resolve-build.sh verify "$dir" PT1500-H01 >/tmp/verify.out
  grep -q "youhua_pt1500_h01_2p5g" /tmp/verify.out || bad "$label H01 mapping"
  bash scripts/resolve-build.sh verify "$dir" all >/tmp/verify.out
  echo "  ok  $label supports PT1500-H10 and PT1500-H01"
}

verify_tree /tmp/src/lyq "lyq1996"
verify_tree /tmp/src/crysister "crysister"
verify_tree /tmp/src/openonu "OpenONU"

# Negative test: a tree with no PT1500 profiles must fail clearly.
fake=$(mktemp -d)
mkdir -p "$fake/target/linux/taurus/image" "$fake/target/linux/taurus/generic" "$fake/target/linux/taurus/dts"
cat > "$fake/target/linux/taurus/image/Makefile" <<'EOF'
define Device/tianyi_tyfza1_2p5g
  DEVICE_MODEL := TYFZA1
endef
EOF
if bash scripts/resolve-build.sh verify "$fake" PT1500-H01 >/tmp/verify-miss.out 2>/tmp/verify-miss.err; then
  bad "missing PT1500-H01 should fail"
else
  grep -q "不支持机型 PT1500-H01" /tmp/verify-miss.err || bad "missing model error text"
  echo "  ok  missing model fails clearly"
fi
rm -rf "$fake"

note "unified plugin template"
for pkg in luci-app-openclash luci-app-adguardhome-lite honk luci-app-honk luci-lib-daeuniverse; do
  grep -q "^CONFIG_PACKAGE_${pkg}=y" configs/plugins.config || bad "plugins.config missing $pkg"
done
grep -q "^CONFIG_PACKAGE_vmlinux-btf=y" configs/plugins.config || bad "plugins.config missing detached vmlinux-btf for honk"
grep -q "^# CONFIG_KERNEL_DEBUG_INFO is not set" configs/plugins.config || bad "plugins.config does not disable in-kernel DEBUG_INFO"
grep -q "^# CONFIG_KERNEL_DEBUG_INFO_BTF is not set" configs/plugins.config || bad "plugins.config does not disable in-kernel BTF"
if grep -q "^CONFIG_KERNEL_DEBUG_INFO_BTF=y" configs/plugins.config; then
  bad "plugins.config still enables in-kernel BTF"
fi
for sym in KERNEL_BPF_EVENTS KERNEL_KPROBES KERNEL_KPROBE_EVENTS KERNEL_FTRACE KERNEL_CGROUPS KERNEL_CGROUP_BPF KERNEL_XDP_SOCKETS; do
  grep -q "^CONFIG_${sym}=y" configs/plugins.config || bad "plugins.config missing ${sym} for honk CO-RE"
done
grep -q "^CONFIG_PACKAGE_kmod-xdp-sockets-diag=y" configs/plugins.config || bad "plugins.config missing kmod-xdp-sockets-diag"
grep -q "^CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE=y" configs/base.config || bad "base.config missing separate initramfs"
grep -q "^CONFIG_TARGET_INITRAMFS_COMPRESSION_XZ=y" configs/base.config || bad "base.config missing XZ initramfs"
grep -q "^CONFIG_TARGET_SQUASHFS_BLOCK_SIZE=1024" configs/base.config || bad "base.config missing 1024 KiB squashfs"
grep -q "^# CONFIG_PACKAGE_v2ray-geoip is not set" configs/base.config || bad "base.config does not disable v2ray-geoip"
grep -q "^# CONFIG_PACKAGE_v2ray-geosite is not set" configs/base.config || bad "base.config does not disable v2ray-geosite"
if grep -q "^CONFIG_PACKAGE_v2ray-geoip=y" configs/base.config configs/plugins.config; then
  bad "v2ray-geoip is still enabled in the shared firmware configs"
fi
if grep -q "^CONFIG_PACKAGE_v2ray-geosite=y" configs/base.config configs/plugins.config; then
  bad "v2ray-geosite is still enabled in the shared firmware configs"
fi
grep -q "^# CONFIG_PACKAGE_v2ray-geoip is not set" configs/plugins.config || bad "plugins.config does not disable v2ray-geoip"
grep -q "^# CONFIG_PACKAGE_v2ray-geosite is not set" configs/plugins.config || bad "plugins.config does not disable v2ray-geosite"
if grep -q "CONFIG_TARGET_ROOTFS_INITRAMFS" configs/sources/openonu.config; then
  bad "openonu.config still carries shared initramfs settings"
fi
for overlay in configs/sources/lyq1996.config configs/sources/crysister.config configs/sources/openonu.config; do
  if grep -q "CONFIG_PACKAGE_luci-app-openclash" "$overlay" \
     || grep -q "CONFIG_PACKAGE_honk" "$overlay" \
     || grep -q "CONFIG_PACKAGE_luci-app-adguardhome-lite" "$overlay"; then
    bad "$overlay should not carry the shared plugin set"
  fi
done
if grep -q "ADD_TEMPLATE_PLUGINS" scripts/install-plugins.sh scripts/resolve-build.sh \
     .github/workflows/openwrt-builder.yml .github/actions/prepare-source/action.yml; then
  bad "plugin integration is still gated per source"
fi
if grep -q "kenzok8/openwrt-honk" scripts/install-plugins.sh configs/plugins.config README.md \
     configs/sources/openonu.config .github/actions/prepare-source/action.yml; then
  bad "kenzok8/openwrt-honk is still referenced"
fi
grep -q "OpenONU/OpenONU" scripts/install-plugins.sh || bad "install-plugins.sh does not fetch OpenONU honk packages"
grep -q "luci-lib-daeuniverse" scripts/install-plugins.sh || bad "install-plugins.sh missing luci-lib-daeuniverse"
grep -q "separate_ramdisk" scripts/install-plugins.sh || bad "install-plugins.sh does not enable taurus separate_ramdisk"
grep -q "packages/vmlinux-btf" scripts/install-plugins.sh || bad "install-plugins.sh does not install detached vmlinux-btf"
grep -q "package/network/services/honk" scripts/install-plugins.sh || bad "install-plugins.sh does not install OpenONU honk"
grep -q "strip_honk_prebuilt_geo" scripts/install-plugins.sh || bad "install-plugins.sh does not strip Honk prebuilt geo databases"
grep -q "strip_openclash_prebuilt_geo" scripts/install-plugins.sh || bad "install-plugins.sh does not strip OpenClash prebuilt geo databases"
grep -q 'usr/share/honk' scripts/install-plugins.sh || bad "install-plugins.sh does not keep /usr/share/honk after stripping geo symlinks"
if grep -q "v2ray-geodata" .github/actions/prepare-source/action.yml \
   && grep -q "honk 需要 v2ray-geoip / v2ray-geosite" .github/actions/prepare-source/action.yml; then
  bad "prepare-source still requires feeds v2ray-geodata for honk"
fi
grep -q "daeuniverse/honk" scripts/install-plugins.sh || bad "install-plugins.sh missing daeuniverse/honk"
if grep -q "已移除上游 in-tree package/network/services/honk" scripts/install-plugins.sh; then
  bad "install-plugins.sh still deletes OpenONU in-tree honk"
fi
grep -q "vernesong/OpenClash" scripts/install-plugins.sh || bad "install-plugins.sh missing OpenClash"
grep -q "luci-app-adguardhome-lite" scripts/install-plugins.sh || bad "install-plugins.sh missing AdGuard Home Lite"
grep -q "configs/plugins.config" .github/actions/prepare-source/action.yml || bad "prepare-source does not merge plugins.config"
grep -q "CONFIG_KERNEL_RUST" .github/actions/prepare-source/action.yml || bad "prepare-source does not assert OpenONU kernel Rust stays off"
if grep -q "^CONFIG_USE_RUST_TOOLCHAIN=y" configs/base.config; then
  bad "base.config still enables CONFIG_USE_RUST_TOOLCHAIN"
fi

note "IPTV playlist packaging without diy-part2.sh"
[ ! -e diy-part2.sh ] || bad "diy-part2.sh should be removed"
[ ! -e diy-part1.sh ] || bad "diy-part1.sh should be renamed to scripts/install-plugins.sh"
[ ! -e .config ] || bad "legacy root .config should be removed"
[ ! -e configs/rtl9617c.config ] || bad "configs/rtl9617c.config should be merged into configs/base.config"
[ ! -e configs/release.config ] || bad "configs/release.config should be merged into configs/base.config"
for f in README.md scripts/install-plugins.sh \
         .github/workflows/openwrt-builder.yml \
         .github/workflows/toolchain-builder.yml \
         .github/workflows/validate.yml \
         .github/actions/prepare-source/action.yml; do
  if grep -q -e 'diy-part2' -e 'DIY_P2_SH' -e 'diy-part1' -e 'DIY_P1_SH' "$f"; then
    bad "$f still references diy-part scripts"
  fi
  if grep -q -e '\.github/scripts/' -e 'configs/rtl9617c.config' -e 'configs/release.config' \
       -e 'required-packages' "$f"; then
    bad "$f still references the old layout"
  fi
done
grep -q 'files/www/iptv.m3u8' .github/workflows/openwrt-builder.yml || bad "firmware workflow does not check files/www/iptv.m3u8"
grep -q '#EXTM3U' .github/workflows/openwrt-builder.yml || bad "firmware workflow does not validate the IPTV playlist header"
grep -q 'files' .github/actions/prepare-source/action.yml || bad "prepare-source no longer packages files/ into the firmware"
if grep -q 'config_generate' .github/workflows/openwrt-builder.yml \
   || grep -q 'option timezone' .github/workflows/openwrt-builder.yml; then
  bad "firmware workflow still rewrites the default timezone"
fi
head -n 1 files/www/iptv.m3u8 | grep -q '^#EXTM3U' || bad "files/www/iptv.m3u8 is missing the #EXTM3U header"
echo "  ok  IPTV playlist stays packaged; workflow checks it; diy-part scripts are gone"

python3 - <<'PY'
import pathlib, sys
needed = {
    "luci-app-openclash",
    "luci-app-adguardhome-lite",
    "honk",
    "luci-app-honk",
    "luci-lib-daeuniverse",
    "vmlinux-btf",
}
banned_geo = {
    "v2ray-geoip",
    "v2ray-geosite",
}

def load(path):
    pkgs, banned = set(), set()
    for raw in pathlib.Path(path).read_text().splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if line.startswith("!"):
            banned.add(line[1:])
        else:
            pkgs.add(line)
    return pkgs, banned

base_pkgs, base_banned = load("configs/checks/base.txt")
missing = needed - base_pkgs
blocked = needed & base_banned
if missing or blocked:
    sys.stderr.write(f"configs/checks/base.txt plugin mismatch missing={sorted(missing)} banned={sorted(blocked)}\n")
    sys.exit(1)
geo_missing = banned_geo - base_banned
geo_required = banned_geo & base_pkgs
if geo_missing or geo_required:
    sys.stderr.write(
        f"configs/checks/base.txt geo mismatch missing_bans={sorted(geo_missing)} still_required={sorted(geo_required)}\n"
    )
    sys.exit(1)
print(f"  ok  configs/checks/base.txt requires {sorted(needed)}")
print(f"  ok  configs/checks/base.txt bans {sorted(banned_geo)}")

for source in ("lyq1996", "crysister", "openonu"):
    pkgs, banned = load(f"configs/checks/{source}.txt")
    overlap = (pkgs | banned) & (base_pkgs | base_banned)
    if overlap:
        sys.stderr.write(f"configs/checks/{source}.txt repeats shared entries: {sorted(overlap)}\n")
        sys.exit(1)
    print(f"  ok  configs/checks/{source}.txt only keeps source-specific deltas")
PY

note "merged auto config includes shared plugins"
tmpdir=$(mktemp -d)
for overlay in configs/sources/lyq1996.config configs/sources/crysister.config configs/sources/openonu.config; do
  cfg="$tmpdir/$(basename "$overlay")"
  cat configs/base.config > "$cfg"
  bash scripts/merge-config.sh "$cfg" configs/plugins.config "$overlay"
  for pkg in luci-app-openclash luci-app-adguardhome-lite honk luci-app-honk luci-lib-daeuniverse; do
    grep -q "^CONFIG_PACKAGE_${pkg}=y" "$cfg" || bad "$(basename "$overlay") merge missing $pkg"
  done
  grep -q "^CONFIG_PACKAGE_vmlinux-btf=y" "$cfg" || bad "$(basename "$overlay") merge missing vmlinux-btf"
  grep -q "^# CONFIG_PACKAGE_v2ray-geoip is not set" "$cfg" || bad "$(basename "$overlay") merge did not disable v2ray-geoip"
  grep -q "^# CONFIG_PACKAGE_v2ray-geosite is not set" "$cfg" || bad "$(basename "$overlay") merge did not disable v2ray-geosite"
  if grep -q "^CONFIG_PACKAGE_v2ray-geoip=y" "$cfg" || grep -q "^CONFIG_PACKAGE_v2ray-geosite=y" "$cfg"; then
    bad "$(basename "$overlay") merge still enables prebuilt v2ray geo packages"
  fi
  grep -q "^CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE=y" "$cfg" || bad "$(basename "$overlay") merge missing separate initramfs"
  grep -q "^# CONFIG_KERNEL_DEBUG_INFO_BTF is not set" "$cfg" || bad "$(basename "$overlay") merge did not disable in-kernel BTF"
  if grep -q "^CONFIG_KERNEL_DEBUG_INFO_BTF=y" "$cfg"; then
    bad "$(basename "$overlay") merge still enables in-kernel BTF"
  fi
done

note "OpenONU extra LuCI apps stay disabled"
openonu_cfg="$tmpdir/openonu-trim.config"
cat configs/base.config > "$openonu_cfg"
bash scripts/merge-config.sh "$openonu_cfg" configs/plugins.config configs/sources/openonu.config
for pkg in luci-app-rtl9617c-pon luci-app-rtl9617c-pe luci-app-rtl9617c-qos-v2 \
           luci-app-openclash luci-app-adguardhome-lite luci-app-honk \
           luci-lib-daeuniverse luci; do
  grep -q "^CONFIG_PACKAGE_${pkg}=y" "$openonu_cfg" || bad "OpenONU merge missing kept package $pkg"
done
grep -q "^CONFIG_RUST_TOOLCHAIN_PREBUILT=y" "$openonu_cfg" || bad "OpenONU merge missing prebuilt Rust toolchain"
for sym in KERNEL_RUST BUILD_BINDGEN USE_CBINDGEN USE_CORROSION \
           RUST_TOOLCHAIN_NONE RUST_TOOLCHAIN_BUILD RUST_PREFER_DYNAMIC; do
  grep -q "^# CONFIG_${sym} is not set" configs/sources/openonu.config || bad "openonu.config does not disable ${sym}"
  grep -q "^# CONFIG_${sym} is not set" "$openonu_cfg" || bad "OpenONU merge does not disable ${sym}"
  if grep -q "^CONFIG_${sym}=y" "$openonu_cfg"; then
    bad "OpenONU merge still enables ${sym}"
  fi
done
banned_count=0
while IFS= read -r raw; do
  pkg="${raw%%#*}"
  pkg="$(echo "$pkg" | tr -d ' \t\r')"
  [ -z "$pkg" ] && continue
  case "$pkg" in
    !*)
      q="${pkg#!}"
      banned_count=$((banned_count + 1))
      if grep -q "^CONFIG_PACKAGE_${q}=y" "$openonu_cfg" || grep -q "^CONFIG_PACKAGE_${q}=m" "$openonu_cfg"; then
        bad "OpenONU merge still enables $q"
      fi
      grep -q "^# CONFIG_PACKAGE_${q} is not set" "$openonu_cfg" || bad "OpenONU merge does not disable $q"
      ;;
  esac
done < <(cat configs/checks/base.txt configs/checks/openonu.txt)
[ "$banned_count" -gt 0 ] || bad "OpenONU required-packages list has no banned LuCI apps"
if grep -q "^CONFIG_PACKAGE_luci-app-rtl9617c-iptv-v2=y" configs/sources/openonu.config; then
  bad "openonu.config still enables luci-app-rtl9617c-iptv-v2"
fi
# merge-config must honor disable lines from overlays
probe="$tmpdir/merge-probe.config"
printf 'CONFIG_PACKAGE_luci-app-upnp=y\n' > "$probe"
printf '# CONFIG_PACKAGE_luci-app-upnp is not set\n' > "$tmpdir/disable-upnp.config"
bash scripts/merge-config.sh "$probe" "$tmpdir/disable-upnp.config"
grep -q "^# CONFIG_PACKAGE_luci-app-upnp is not set" "$probe" || bad "merge-config did not apply disable lines"
if grep -q "^CONFIG_PACKAGE_luci-app-upnp=y" "$probe"; then
  bad "merge-config left luci-app-upnp enabled after disable"
fi
# defconfig can revive KERNEL_RUST; the OpenONU overlay must turn it back off.
rust_probe="$tmpdir/kernel-rust-probe.config"
printf 'CONFIG_KERNEL_RUST=y\nCONFIG_BUILD_BINDGEN=y\n' > "$rust_probe"
bash scripts/merge-config.sh "$rust_probe" configs/sources/openonu.config
grep -q "^# CONFIG_KERNEL_RUST is not set" "$rust_probe" || bad "OpenONU overlay did not disable revived KERNEL_RUST"
if grep -q "^CONFIG_KERNEL_RUST=y" "$rust_probe"; then
  bad "OpenONU overlay left KERNEL_RUST enabled after disable"
fi
rm -rf "$tmpdir"
echo "  ok  all three overlays inherit the shared plugin set"
echo "  ok  OpenONU extra LuCI apps are disabled; hardware and template apps stay on"

if [ "${VALIDATE_PLUGIN_SOURCES:-0}" = "1" ]; then
  note "plugin source layout"
  plugdir=$(mktemp -d)
  git clone --depth 1 --filter=blob:none --sparse --branch main \
    https://github.com/OpenONU/OpenONU "$plugdir/OpenONU"
  git -C "$plugdir/OpenONU" sparse-checkout set \
    package/network/services/honk package/luci-app-honk package/luci-lib-daeuniverse
  [ -f "$plugdir/OpenONU/package/network/services/honk/Makefile" ] || bad "OpenONU missing honk/Makefile"
  [ -f "$plugdir/OpenONU/package/luci-app-honk/Makefile" ] || bad "OpenONU missing luci-app-honk/Makefile"
  [ -f "$plugdir/OpenONU/package/luci-lib-daeuniverse/Makefile" ] || bad "OpenONU missing luci-lib-daeuniverse/Makefile"
  grep -q "daeuniverse/honk/releases" "$plugdir/OpenONU/package/network/services/honk/Makefile" \
    || bad "OpenONU honk Makefile is not packaged from daeuniverse/honk Releases"
  grep -q "luci-lib-daeuniverse" "$plugdir/OpenONU/package/luci-app-honk/Makefile" \
    || bad "OpenONU luci-app-honk does not depend on luci-lib-daeuniverse"
  git clone --depth 1 -b master https://github.com/vernesong/OpenClash "$plugdir/OpenClash"
  [ -f "$plugdir/OpenClash/luci-app-openclash/Makefile" ] || bad "OpenClash missing luci-app-openclash/Makefile"
  git clone --depth 1 -b main https://github.com/Ozero-top/luci-app-adguardhome-lite "$plugdir/agh"
  [ -f "$plugdir/agh/src/luci-app-adguardhome-lite/Makefile" ] || bad "AdGuard Home Lite layout changed"

  # Run the real installer against an OpenONU-like tree (in-tree honk) and a
  # lyq1996/crysister-like tree (sparse-checkout honk) to prove geo stripping.
  run_plugin_strip_case() {
    local label="$1" seed_honk="$2"
    local tree="$plugdir/tree-$label"
    mkdir -p "$tree/package/network/services" "$tree/target/linux/taurus/image"
    if [ "$seed_honk" = "1" ]; then
      cp -a "$plugdir/OpenONU/package/network/services/honk" "$tree/package/network/services/honk"
      cp -a "$plugdir/OpenONU/package/luci-app-honk" "$tree/package/luci-app-honk"
      cp -a "$plugdir/OpenONU/package/luci-lib-daeuniverse" "$tree/package/luci-lib-daeuniverse"
    fi
    (
      cd "$tree"
      bash "$ROOT/scripts/install-plugins.sh"
    ) || bad "install-plugins.sh failed on $label tree"
    grep -qE '\+v2ray-geoip|\+v2ray-geosite' "$tree/package/network/services/honk/Makefile" \
      && bad "$label honk Makefile still depends on v2ray geo packages"
    grep -qE 'usr/share/honk/geo(ip|site)\.dat' "$tree/package/network/services/honk/Makefile" \
      && bad "$label honk Makefile still installs geoip.dat / geosite.dat symlinks"
    grep -q '$(INSTALL_DIR) $(1)/usr/share/honk' "$tree/package/network/services/honk/Makefile" \
      || bad "$label honk Makefile lost /usr/share/honk"
    if find "$tree/package/custom/luci-app-openclash/root/etc/openclash" -maxdepth 1 -type f \( \
         -iname 'Geo*.dat' -o -iname '*.mmdb' -o -iname 'geoip.dat' -o -iname 'geosite.dat' \
       \) | grep -q .; then
      bad "$label OpenClash still ships prebuilt Geo databases"
    fi
    echo "  ok  $label install-plugins.sh strips Honk / OpenClash prebuilt Geo databases"
  }
  run_plugin_strip_case openonu 1
  run_plugin_strip_case sparse 0
  echo "  ok  plugin source trees still match install-plugins.sh"
  rm -rf "$plugdir"
fi

note "required files"
for f in \
  README.md LICENSE \
  configs/base.config configs/plugins.config \
  configs/sources/lyq1996.config configs/sources/crysister.config configs/sources/openonu.config \
  configs/checks/base.txt configs/checks/lyq1996.txt configs/checks/crysister.txt configs/checks/openonu.txt \
  scripts/install-plugins.sh scripts/resolve-build.sh scripts/merge-config.sh \
  scripts/toolchain-fingerprint.sh scripts/check-toolchain-cache.sh scripts/validate-local.sh \
  scripts/check-fit-images.py packages/vmlinux-btf/Makefile \
  packages/vmlinux-btf/src/Kbuild packages/vmlinux-btf/src/shadow_btf_core.c \
  packages/vmlinux-btf/src/shadow_btf_modules.c packages/vmlinux-btf/src/shadow_btf_private.c \
  packages/vmlinux-btf/files/build-btf.sh packages/vmlinux-btf/files/install-btf.sh \
  files/www/iptv.m3u8 \
  .github/workflows/openwrt-builder.yml \
  .github/workflows/toolchain-builder.yml \
  .github/workflows/validate.yml \
  .github/actions/build-env/action.yml \
  .github/actions/prepare-source/action.yml \
  .github/actions/toolchain-cache/action.yml
do
  [ -e "$f" ] || bad "missing $f"
done
[ ! -d .github/scripts ] || bad ".github/scripts should be moved to scripts/"
echo "  ok  required layout is present"

note "shared composite actions"
python3 - <<'PY'
import pathlib, sys, yaml

def load(path):
    data = yaml.safe_load(pathlib.Path(path).read_text())
    if not isinstance(data, dict):
        sys.stderr.write(f"{path} did not parse to a mapping\n")
        sys.exit(1)
    return data

def steps_of(wf):
    jobs = wf.get("jobs") or {}
    out = []
    for job in jobs.values():
        out.extend(job.get("steps") or [])
    return out

errors = []
for path in (
    ".github/workflows/openwrt-builder.yml",
    ".github/workflows/toolchain-builder.yml",
):
    text = pathlib.Path(path).read_text()
    wf = load(path)
    steps = steps_of(wf)
    uses = [str(s.get("uses") or "") for s in steps]
    if "./.github/actions/prepare-source" not in uses:
        errors.append(f"{path} does not use prepare-source")
    if uses.count("./.github/actions/toolchain-cache") < 2:
        errors.append(f"{path} should restore and save through toolchain-cache")
    if path.endswith("openwrt-builder.yml") and uses.count("./.github/actions/toolchain-cache") < 3:
        errors.append(f"{path} should restore, reconcile, and save through toolchain-cache")
    if "actions/cache/restore@" in text or "actions/cache/save@" in text:
        errors.append(f"{path} still inlines toolchain cache restore/save steps")
    if ".github/scripts/" in text:
        errors.append(f"{path} still references .github/scripts/")

prepare = pathlib.Path(".github/actions/prepare-source/action.yml").read_text()
for needle in (
    "scripts/install-plugins.sh",
    "scripts/merge-config.sh",
    "scripts/resolve-build.sh",
    "configs/base.config",
    "configs/plugins.config",
    "configs/checks/base.txt",
    "CONFIG_KERNEL_RUST",
    "CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE",
    "CONFIG_PACKAGE_vmlinux-btf",
    "PACKAGE_v2ray-geoip",
    "PACKAGE_v2ray-geosite",
):
    if needle not in prepare:
        errors.append(f"prepare-source missing {needle}")

cache = pathlib.Path(".github/actions/toolchain-cache/action.yml").read_text()
cache_wf = load(".github/actions/toolchain-cache/action.yml")
steps = (cache_wf.get("runs") or {}).get("steps") or []
restore = [
    s for s in steps
    if str(s.get("uses") or "").startswith("actions/cache/restore@")
]
save = [
    s for s in steps
    if str(s.get("uses") or "").startswith("actions/cache/save@")
]
if len(restore) != 1:
    errors.append(f"toolchain-cache expected 1 restore step, got {len(restore)}")
if len(save) != 1:
    errors.append(f"toolchain-cache expected 1 save step, got {len(save)}")
for kind, group in (("restore", restore), ("save", save)):
    if not group:
        continue
    with_ = group[0].get("with") or {}
    key = str(with_.get("key") or "")
    cache_path = str(with_.get("path") or "")
    restore_keys = str(with_.get("restore-keys") or "")
    if "toolchain-v5-" not in key:
        errors.append(f"toolchain-cache {kind} key is not toolchain-v5-: {key}")
    for required in (
        "staging_dir/host",
        "staging_dir/toolchain-*",
        "build_dir/toolchain-*",
        "build_dir/host",
    ):
        if required not in cache_path:
            errors.append(f"toolchain-cache {kind} path missing {required}")
    if "staging_dir/.prepared" in cache_path:
        errors.append(f"toolchain-cache {kind} path still caches nonexistent staging_dir/.prepared")
    if restore_keys:
        errors.append(f"toolchain-cache {kind} still has restore-keys: {restore_keys!r}")

if "scripts/toolchain-fingerprint.sh" not in cache:
    errors.append("toolchain-cache does not compute the fingerprint")
if "scripts/check-toolchain-cache.sh" not in cache:
    errors.append("toolchain-cache does not run the health check")
if "toolchain-v4-" in cache or "toolchain-v3-" in cache or "toolchain-v2-" in cache:
    errors.append("toolchain-cache still references stale cache prefixes")
if "reconcile" not in cache:
    errors.append("toolchain-cache does not reconcile restored host tools")
if "tools/stamp-compile" not in pathlib.Path("scripts/check-toolchain-cache.sh").read_text():
    errors.append("health check does not reconcile tools/stamp-compile after restore")
if "tools" not in pathlib.Path("scripts/toolchain-fingerprint.sh").read_text() or "TOOLS_HASH" not in pathlib.Path("scripts/toolchain-fingerprint.sh").read_text():
    errors.append("toolchain fingerprint does not hash tools/")
if "staging_dir/.prepared" in cache:
    errors.append("toolchain-cache still requires nonexistent staging_dir/.prepared")

if "ready == 'true'" not in cache and 'ready == "true"' not in cache:
    errors.append("toolchain-cache save is not gated on ready == 'true'")

fw = pathlib.Path(".github/workflows/openwrt-builder.yml").read_text()
if "steps.tc.outputs.healthy" not in fw:
    errors.append("firmware summary step does not reflect the health check result")
if "scripts/check-fit-images.py" not in fw:
    errors.append("firmware workflow does not run the FIT boot-safety gate")
if "phase: reconcile" not in fw:
    errors.append("firmware workflow does not reconcile restored host tools after download")
if "steps.tc_reconcile.outputs.healthy" not in fw:
    errors.append("firmware cache save does not use the reconcile health result")
if "u-boot-tools" not in pathlib.Path(".github/actions/build-env/action.yml").read_text():
    errors.append("build-env does not install u-boot-tools for dumpimage")
if "dwarves" not in pathlib.Path(".github/actions/build-env/action.yml").read_text():
    errors.append("build-env does not install dwarves/pahole for vmlinux-btf")

if errors:
    sys.stderr.write("\n".join(errors) + "\n")
    sys.exit(1)
print("  ok  workflows share prepare-source and toolchain-cache with toolchain-v5- health guards")
PY

make_healthy_cache() {
  local root="$1"
  rm -rf "$root"
  mkdir -p \
    "$root/staging_dir/host/share/aclocal" \
    "$root/staging_dir/host/bin" \
    "$root/staging_dir/host/stamp" \
    "$root/staging_dir/toolchain-test/bin" \
    "$root/staging_dir/toolchain-test/stamp" \
    "$root/build_dir/host" \
    "$root/build_dir/toolchain-test"
  touch "$root/staging_dir/host/.prepared"
  touch "$root/staging_dir/host/stamp/.tools_compile_y"
  touch "$root/staging_dir/host/stamp/.libtool_installed"
  touch "$root/staging_dir/toolchain-test/stamp/.gcc_final_installed"
  local macro
  for macro in libtool.m4 ltoptions.m4 ltsugar.m4 ltversion.m4 'lt~obsolete.m4'; do
    printf '%s\n' '# serial 1 LT_INIT' 'AC_DEFUN([LT_INIT], [])' > "$root/staging_dir/host/share/aclocal/$macro"
  done
  # Match OpenWrt's host aclocal wrapper: without STAGING_DIR_HOST this
  # expands to /bin/aclocal.real and a healthy tree fails the LT_INIT probe.
  cat > "$root/staging_dir/host/bin/aclocal" <<'EOF'
#!/usr/bin/env sh
${STAGING_DIR_HOST}/bin/aclocal.real $ACLOCAL_INCLUDE $@
EOF
  cat > "$root/staging_dir/host/bin/aclocal.real" <<'EOF'
#!/bin/sh
out=aclocal.m4
prev=
for arg in "$@"; do
  case "$prev" in
    --output) out=$arg ;;
  esac
  case "$arg" in
    --output=*) out=${arg#--output=} ;;
    --output) prev=--output ;;
    *) prev= ;;
  esac
done
macro="${STAGING_DIR_HOST}/share/aclocal/libtool.m4"
if [ ! -f "$macro" ]; then
  echo "aclocal.real: libtool.m4 is missing" >&2
  exit 1
fi
if ! grep -q 'LT_INIT' "$macro"; then
  echo "aclocal.real: libtool.m4 is broken" >&2
  exit 1
fi
printf '%s\n' 'm4_define([LT_INIT], [])' 'LT_INIT' > "$out"
EOF
  cat > "$root/staging_dir/host/bin/autoconf" <<'EOF'
#!/bin/sh
if [ -z "${STAGING_DIR_HOST:-}" ]; then
  echo "autoconf: STAGING_DIR_HOST is required" >&2
  exit 1
fi
out=configure
prev=
for arg in "$@"; do
  case "$prev" in
    -o) out=$arg ;;
  esac
  case "$arg" in
    -o) prev=-o ;;
    *) prev= ;;
  esac
done
printf '%s\n' '#!/bin/sh' '# LT_INIT expanded' > "$out"
EOF
  local tool
  for tool in automake autoheader libtool m4; do
    printf '#!/bin/sh\nexit 0\n' > "$root/staging_dir/host/bin/$tool"
    chmod +x "$root/staging_dir/host/bin/$tool"
  done
  printf '#!/bin/sh\necho libtoolize fake 2.5.4\n' > "$root/staging_dir/host/bin/libtoolize"
  chmod +x "$root/staging_dir/host/bin/"*
  printf '#!/bin/sh\necho fake-gcc\n' > "$root/staging_dir/toolchain-test/bin/aarch64-openwrt-linux-musl-gcc"
  chmod +x "$root/staging_dir/toolchain-test/bin/aarch64-openwrt-linux-musl-gcc"
}

expect_unhealthy() {
  local root="$1" needle="$2" label="$3"
  if bash scripts/check-toolchain-cache.sh check "$root" >/tmp/tc-health.ok 2>/tmp/tc-health.err; then
    bad "cache $label should be unhealthy"
  else
    grep -Fq "$needle" /tmp/tc-health.err || bad "unhealthy cache did not name $label"
    echo "  ok  $label is rejected"
  fi
}

health_root=$(mktemp -d)
make_healthy_cache "$health_root"
if [ -e "$health_root/staging_dir/.prepared" ]; then
  bad "fake healthy tree should not create nonexistent staging_dir/.prepared"
fi
if bash scripts/check-toolchain-cache.sh check "$health_root" >/tmp/tc-health.ok 2>/tmp/tc-health.err; then
  grep -q '^healthy=true$' /tmp/tc-health.ok || bad "healthy cache did not report healthy=true"
  echo "  ok  complete fake toolchain cache is healthy without staging_dir/.prepared"
else
  bad "complete fake toolchain cache should be healthy"
  cat /tmp/tc-health.err || true
fi

rm -f "$health_root/staging_dir/host/.prepared"
expect_unhealthy "$health_root" 'staging_dir/host/.prepared' 'missing staging_dir/host/.prepared'
make_healthy_cache "$health_root"
rm -f "$health_root/staging_dir/host/stamp/.tools_compile_y"
expect_unhealthy "$health_root" 'staging_dir/host/stamp/.tools_compile_*' 'missing tools compile stamp'
make_healthy_cache "$health_root"
rm -f "$health_root/staging_dir/toolchain-test/stamp/.gcc_final_installed"
expect_unhealthy "$health_root" 'staging_dir/toolchain-*/stamp/.gcc_final_installed' 'missing gcc final stamp'
make_healthy_cache "$health_root"
rm -f "$health_root/staging_dir/host/share/aclocal/libtool.m4"
expect_unhealthy "$health_root" 'libtool.m4' 'missing libtool.m4'
make_healthy_cache "$health_root"
rm -f "$health_root/staging_dir/host/bin/autoconf"
expect_unhealthy "$health_root" 'staging_dir/host/bin/autoconf' 'missing autoconf'
make_healthy_cache "$health_root"
rm -f "$health_root/staging_dir/host/bin/libtoolize"
expect_unhealthy "$health_root" 'staging_dir/host/bin/libtoolize' 'missing libtoolize'
make_healthy_cache "$health_root"
rm -f "$health_root/staging_dir/host/share/aclocal/ltoptions.m4"
expect_unhealthy "$health_root" 'ltoptions.m4' 'missing ltoptions.m4'
make_healthy_cache "$health_root"
rm -f "$health_root/staging_dir/host/stamp/.libtool_installed"
expect_unhealthy "$health_root" 'staging_dir/host/stamp/.libtool_installed' 'missing libtool installed stamp'
make_healthy_cache "$health_root"
printf '#!/bin/sh\nexit 1\n' > "$health_root/staging_dir/host/bin/aclocal"
chmod +x "$health_root/staging_dir/host/bin/aclocal"
expect_unhealthy "$health_root" 'LT_INIT' 'aclocal cannot expand LT_INIT'
make_healthy_cache "$health_root"
printf '%s\n' 'this is not a valid m4 macro file' > "$health_root/staging_dir/host/share/aclocal/libtool.m4"
expect_unhealthy "$health_root" 'libtool.m4' 'broken libtool.m4'
make_healthy_cache "$health_root"
: > "$health_root/staging_dir/host/share/aclocal/libtool.m4"
expect_unhealthy "$health_root" 'libtool.m4' 'empty libtool.m4'
make_healthy_cache "$health_root"
printf '#!/bin/sh\necho "aclocal.real: simulated failure" >&2\nexit 1\n' > "$health_root/staging_dir/host/bin/aclocal.real"
chmod +x "$health_root/staging_dir/host/bin/aclocal.real"
expect_unhealthy "$health_root" 'simulated failure' 'aclocal probe captures stderr'
make_healthy_cache "$health_root"
rm -f "$health_root/staging_dir/toolchain-test/bin/aarch64-openwrt-linux-musl-gcc"
expect_unhealthy "$health_root" 'staging_dir/toolchain-*/bin/*-gcc' 'missing cross-gcc'
make_healthy_cache "$health_root"
rm -f "$health_root/staging_dir/host/share/aclocal/libtool.m4"
bash scripts/check-toolchain-cache.sh repair "$health_root" >/tmp/tc-repair.out
[ ! -e "$health_root/staging_dir/host/stamp/.libtool_installed" ] || bad "repair left .libtool_installed after missing libtool.m4"
echo "  ok  repair drops .libtool_installed when libtool macros are missing"

make_healthy_cache "$health_root"
bash scripts/check-toolchain-cache.sh discard "$health_root" >/tmp/tc-discard.out
[ ! -e "$health_root/staging_dir/host" ] || bad "discard left staging_dir/host"
[ ! -e "$health_root/staging_dir/toolchain-test" ] || bad "discard left staging_dir/toolchain-*"
[ ! -e "$health_root/build_dir/host" ] || bad "discard left build_dir/host"
[ ! -e "$health_root/build_dir/toolchain-test" ] || bad "discard left build_dir/toolchain-*"
rm -rf "$health_root"
echo "  ok  discard removes restored host and toolchain directories"

if [ "$fail" -ne 0 ]; then
  echo "validation failed"
  exit 1
fi
echo "validation passed"
