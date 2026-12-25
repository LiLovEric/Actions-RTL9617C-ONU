#!/usr/bin/env bash
# Local / CI checks that do not compile firmware.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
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
done < <(find . -path './.git' -prune -o -type f \( -name '*.sh' -o -path './diy-part*.sh' \) -print0)

note "python yaml parse"
python3 - <<'PY'
import pathlib, sys
try:
    import yaml
except ImportError:
    sys.stderr.write("PyYAML is required\n")
    sys.exit(1)

files = list(pathlib.Path(".github").rglob("*.yml")) + list(pathlib.Path(".github").rglob("*.yaml"))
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
    out=$(bash .github/scripts/resolve-build.sh plan "$src" auto "$model")
    echo "$out" | grep -q "^SOURCE=${src}$" || bad "plan source $src"
    echo "$out" | grep -q "^MODEL=" || bad "plan model $model"
    echo "$out" | grep -q "^CONFIG_OVERLAY=configs/" || bad "plan overlay $src"
    if echo "$out" | grep -q "^ADD_TEMPLATE_PLUGINS="; then
      bad "plan should not gate plugins per source ($src)"
    fi
  done
done
if bash .github/scripts/resolve-build.sh plan "not-a-source" auto PT1500-H10 >/tmp/plan-bad.out 2>/tmp/plan-bad.err; then
  bad "unknown source should fail"
else
  echo "  ok  unknown source rejected"
fi
if bash .github/scripts/resolve-build.sh plan lyq1996/rtl9617c-openwrt auto TYFZA1 >/tmp/plan-bad.out 2>/tmp/plan-bad.err; then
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
  bash .github/scripts/resolve-build.sh verify "$dir" PT1500-H10 >/tmp/verify.out
  grep -q "youhua_pt1500_h10_2p5g" /tmp/verify.out || bad "$label H10 mapping"
  bash .github/scripts/resolve-build.sh verify "$dir" PT1500-H01 >/tmp/verify.out
  grep -q "youhua_pt1500_h01_2p5g" /tmp/verify.out || bad "$label H01 mapping"
  bash .github/scripts/resolve-build.sh verify "$dir" all >/tmp/verify.out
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
if bash .github/scripts/resolve-build.sh verify "$fake" PT1500-H01 >/tmp/verify-miss.out 2>/tmp/verify-miss.err; then
  bad "missing PT1500-H01 should fail"
else
  grep -q "不支持机型 PT1500-H01" /tmp/verify-miss.err || bad "missing model error text"
  echo "  ok  missing model fails clearly"
fi
rm -rf "$fake"

note "unified plugin template"
for pkg in luci-app-openclash luci-app-adguardhome-lite honk luci-app-honk; do
  grep -q "^CONFIG_PACKAGE_${pkg}=y" configs/plugins.config || bad "plugins.config missing $pkg"
done
grep -q "^CONFIG_KERNEL_DEBUG_INFO_BTF=y" configs/plugins.config || bad "plugins.config missing kernel BTF for honk"
for overlay in configs/lyq1996.config configs/crysister.config configs/openonu.config; do
  if grep -q "CONFIG_PACKAGE_luci-app-openclash" "$overlay" \
     || grep -q "CONFIG_PACKAGE_honk" "$overlay" \
     || grep -q "CONFIG_PACKAGE_luci-app-adguardhome-lite" "$overlay"; then
    bad "$overlay should not carry the shared plugin set"
  fi
done
if grep -q "ADD_TEMPLATE_PLUGINS" diy-part1.sh .github/scripts/resolve-build.sh .github/workflows/openwrt-builder.yml; then
  bad "plugin integration is still gated per source"
fi
grep -q "kenzok8/openwrt-honk" diy-part1.sh || bad "diy-part1.sh missing kenzok8/openwrt-honk"
grep -q "daeuniverse/honk" diy-part1.sh || bad "diy-part1.sh missing daeuniverse/honk"
grep -q "vernesong/OpenClash" diy-part1.sh || bad "diy-part1.sh missing OpenClash"
grep -q "luci-app-adguardhome-lite" diy-part1.sh || bad "diy-part1.sh missing AdGuard Home Lite"
grep -q "configs/plugins.config" .github/workflows/openwrt-builder.yml || bad "firmware workflow does not merge plugins.config"
grep -q "CONFIG_KERNEL_RUST" .github/workflows/openwrt-builder.yml || bad "firmware workflow does not assert OpenONU kernel Rust stays off"

note "IPTV playlist packaging without diy-part2.sh"
[ ! -e diy-part2.sh ] || bad "diy-part2.sh should be removed"
for f in README.md diy-part1.sh \
         .github/workflows/openwrt-builder.yml \
         .github/workflows/toolchain-builder.yml \
         .github/workflows/validate.yml; do
  if grep -q -e 'diy-part2' -e 'DIY_P2_SH' "$f"; then
    bad "$f still references diy-part2.sh"
  fi
done
grep -q 'files/www/iptv.m3u8' .github/workflows/openwrt-builder.yml || bad "firmware workflow does not check files/www/iptv.m3u8"
grep -q '#EXTM3U' .github/workflows/openwrt-builder.yml || bad "firmware workflow does not validate the IPTV playlist header"
grep -q 'mv files openwrt/files' .github/workflows/openwrt-builder.yml || bad "firmware workflow no longer packages files/ into the firmware"
if grep -q 'config_generate' .github/workflows/openwrt-builder.yml \
   || grep -q 'option timezone' .github/workflows/openwrt-builder.yml; then
  bad "firmware workflow still rewrites the default timezone"
fi
head -n 1 files/www/iptv.m3u8 | grep -q '^#EXTM3U' || bad "files/www/iptv.m3u8 is missing the #EXTM3U header"
echo "  ok  IPTV playlist stays packaged; workflow checks it; diy-part2.sh is gone"

python3 - <<'PY'
import pathlib, sys
needed = {
    "luci-app-openclash",
    "luci-app-adguardhome-lite",
    "honk",
    "luci-app-honk",
}
for name in (
    ".github/required-packages-lyq1996.txt",
    ".github/required-packages-crysister.txt",
    ".github/required-packages-openonu.txt",
):
    pkgs = set()
    banned = set()
    for raw in pathlib.Path(name).read_text().splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if line.startswith("!"):
            banned.add(line[1:])
        else:
            pkgs.add(line)
    missing = needed - pkgs
    blocked = needed & banned
    if missing or blocked:
        sys.stderr.write(f"{name} plugin mismatch missing={sorted(missing)} banned={sorted(blocked)}\n")
        sys.exit(1)
    print(f"  ok  {name} requires {sorted(needed)}")
PY

note "merged auto config includes shared plugins"
tmpdir=$(mktemp -d)
for overlay in configs/lyq1996.config configs/crysister.config configs/openonu.config; do
  cfg="$tmpdir/$(basename "$overlay")"
  cat configs/rtl9617c.config > "$cfg"
  bash .github/scripts/merge-config.sh "$cfg" "$overlay" configs/plugins.config configs/release.config
  for pkg in luci-app-openclash luci-app-adguardhome-lite honk luci-app-honk; do
    grep -q "^CONFIG_PACKAGE_${pkg}=y" "$cfg" || bad "$(basename "$overlay") merge missing $pkg"
  done
  grep -q "^CONFIG_KERNEL_DEBUG_INFO_BTF=y" "$cfg" || bad "$(basename "$overlay") merge missing BTF"
done

note "OpenONU extra LuCI apps stay disabled"
openonu_cfg="$tmpdir/openonu-trim.config"
cat configs/rtl9617c.config > "$openonu_cfg"
bash .github/scripts/merge-config.sh "$openonu_cfg" configs/openonu.config configs/plugins.config configs/release.config
for pkg in luci-app-rtl9617c-pon luci-app-rtl9617c-pe luci-app-rtl9617c-qos-v2 \
           luci-app-openclash luci-app-adguardhome-lite luci-app-honk luci; do
  grep -q "^CONFIG_PACKAGE_${pkg}=y" "$openonu_cfg" || bad "OpenONU merge missing kept package $pkg"
done
grep -q "^CONFIG_RUST_TOOLCHAIN_PREBUILT=y" "$openonu_cfg" || bad "OpenONU merge missing prebuilt Rust toolchain"
for sym in KERNEL_RUST BUILD_BINDGEN USE_CBINDGEN USE_CORROSION \
           RUST_TOOLCHAIN_NONE RUST_TOOLCHAIN_BUILD RUST_PREFER_DYNAMIC; do
  grep -q "^# CONFIG_${sym} is not set" configs/openonu.config || bad "openonu.config does not disable ${sym}"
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
done < .github/required-packages-openonu.txt
[ "$banned_count" -gt 0 ] || bad "OpenONU required-packages list has no banned LuCI apps"
if grep -q "^CONFIG_PACKAGE_luci-app-rtl9617c-iptv-v2=y" configs/openonu.config; then
  bad "openonu.config still enables luci-app-rtl9617c-iptv-v2"
fi
# merge-config must honor disable lines from overlays
probe="$tmpdir/merge-probe.config"
printf 'CONFIG_PACKAGE_luci-app-upnp=y\n' > "$probe"
printf '# CONFIG_PACKAGE_luci-app-upnp is not set\n' > "$tmpdir/disable-upnp.config"
bash .github/scripts/merge-config.sh "$probe" "$tmpdir/disable-upnp.config"
grep -q "^# CONFIG_PACKAGE_luci-app-upnp is not set" "$probe" || bad "merge-config did not apply disable lines"
if grep -q "^CONFIG_PACKAGE_luci-app-upnp=y" "$probe"; then
  bad "merge-config left luci-app-upnp enabled after disable"
fi
# defconfig can revive KERNEL_RUST; the OpenONU overlay must turn it back off.
rust_probe="$tmpdir/kernel-rust-probe.config"
printf 'CONFIG_KERNEL_RUST=y\nCONFIG_BUILD_BINDGEN=y\n' > "$rust_probe"
bash .github/scripts/merge-config.sh "$rust_probe" configs/openonu.config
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
  git clone --depth 1 -b main https://github.com/kenzok8/openwrt-honk "$plugdir/openwrt-honk"
  [ -f "$plugdir/openwrt-honk/honk/Makefile" ] || bad "openwrt-honk missing honk/Makefile"
  [ -f "$plugdir/openwrt-honk/luci-app-honk/Makefile" ] || bad "openwrt-honk missing luci-app-honk/Makefile"
  grep -q "daeuniverse/honk" "$plugdir/openwrt-honk/honk/Makefile" || bad "honk Makefile is not packaged from daeuniverse/honk"
  git clone --depth 1 -b master https://github.com/vernesong/OpenClash "$plugdir/OpenClash"
  [ -f "$plugdir/OpenClash/luci-app-openclash/Makefile" ] || bad "OpenClash missing luci-app-openclash/Makefile"
  git clone --depth 1 -b main https://github.com/Ozero-top/luci-app-adguardhome-lite "$plugdir/agh"
  [ -f "$plugdir/agh/src/luci-app-adguardhome-lite/Makefile" ] || bad "AdGuard Home Lite layout changed"
  git clone --depth 1 -b master https://github.com/kenzok8/small "$plugdir/small"
  [ -f "$plugdir/small/v2ray-geodata/Makefile" ] || bad "kenzok8/small missing v2ray-geodata"
  echo "  ok  plugin source trees still match diy-part1.sh"
  rm -rf "$plugdir"
fi

note "required files"
for f in \
  README.md LICENSE \
  configs/rtl9617c.config configs/plugins.config \
  configs/lyq1996.config configs/crysister.config configs/openonu.config \
  diy-part1.sh files/www/iptv.m3u8 \
  .github/workflows/openwrt-builder.yml \
  .github/workflows/toolchain-builder.yml \
  .github/scripts/check-toolchain-cache.sh
do
  [ -e "$f" ] || bad "missing $f"
done

note "toolchain cache v4 health guards"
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

def cache_steps(steps, action_prefix):
    found = []
    for step in steps:
        uses = str(step.get("uses") or "")
        if uses.startswith(action_prefix):
            found.append(step)
    return found

errors = []
for path in (
    ".github/workflows/openwrt-builder.yml",
    ".github/workflows/toolchain-builder.yml",
):
    text = pathlib.Path(path).read_text()
    wf = load(path)
    steps = steps_of(wf)
    restore = [
        s for s in cache_steps(steps, "actions/cache/restore@")
        if "toolchain-" in str((s.get("with") or {}).get("key") or "")
    ]
    save = [
        s for s in cache_steps(steps, "actions/cache/save@")
        if "toolchain-" in str((s.get("with") or {}).get("key") or "")
    ]
    if len(restore) != 1:
        errors.append(f"{path} expected 1 toolchain restore step, got {len(restore)}")
        continue
    if len(save) != 1:
        errors.append(f"{path} expected 1 toolchain save step, got {len(save)}")
        continue

    for kind, step in (("restore", restore[0]), ("save", save[0])):
        with_ = step.get("with") or {}
        key = str(with_.get("key") or "")
        cache_path = str(with_.get("path") or "")
        restore_keys = str(with_.get("restore-keys") or "")
        if "toolchain-v4-" not in key:
            errors.append(f"{path} {kind} key is not toolchain-v4-: {key}")
        for required in (
            "/workdir/openwrt/staging_dir/host",
            "/workdir/openwrt/staging_dir/toolchain-*",
            "/workdir/openwrt/build_dir/toolchain-*",
            "/workdir/openwrt/build_dir/host",
        ):
            if required not in cache_path:
                errors.append(f"{path} {kind} path missing {required}")
        if "/workdir/openwrt/staging_dir/.prepared" in cache_path:
            errors.append(
                f"{path} {kind} path still caches nonexistent /workdir/openwrt/staging_dir/.prepared"
            )
        if restore_keys:
            errors.append(f"{path} {kind} still has restore-keys: {restore_keys!r}")
        if "toolchain-v3-" in restore_keys or "toolchain-v2-" in restore_keys:
            errors.append(f"{path} {kind} restore-keys still references stale prefixes")

    if "toolchain-v3-" in text or "toolchain-v2-" in text:
        errors.append(f"{path} still references toolchain-v3- or toolchain-v2-")
    if "staging_dir/.prepared" in text:
        errors.append(f"{path} still requires nonexistent staging_dir/.prepared")

    ready_saves = [
        s for s in save
        if "ready == 'true'" in str(s.get("if") or "")
        or 'ready == "true"' in str(s.get("if") or "")
    ]
    if not ready_saves:
        errors.append(f"{path} save step is not gated on ready == 'true'")

    health_ids = {str(s.get("id") or "") for s in steps}
    if path.endswith("openwrt-builder.yml"):
        if "tc_health" not in health_ids:
            errors.append(f"{path} missing post-restore health check id tc_health")
        if "tc_ready" not in health_ids:
            errors.append(f"{path} missing pre-save check id tc_ready")
        summary = next((s for s in steps if s.get("name") == "工具链复用结果"), None)
        if not summary or "steps.tc_health.outputs.healthy" not in str(summary.get("run") or ""):
            errors.append(f"{path} summary step does not reflect the health check result")
    else:
        if "tc_ready" not in health_ids:
            errors.append(f"{path} missing pre-save check id tc_ready")

if errors:
    sys.stderr.write("\n".join(errors) + "\n")
    sys.exit(1)
print("  ok  both workflows use toolchain-v4-, skip nonexistent staging_dir/.prepared, and drop stale restore-keys")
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
  touch "$root/staging_dir/toolchain-test/stamp/.gcc_final_installed"
  touch "$root/staging_dir/host/share/aclocal/libtool.m4"
  local tool
  for tool in aclocal autoconf automake; do
    printf '#!/bin/sh\nexit 0\n' > "$root/staging_dir/host/bin/$tool"
    chmod +x "$root/staging_dir/host/bin/$tool"
  done
  printf '#!/bin/sh\necho fake-gcc\n' > "$root/staging_dir/toolchain-test/bin/aarch64-openwrt-linux-musl-gcc"
  chmod +x "$root/staging_dir/toolchain-test/bin/aarch64-openwrt-linux-musl-gcc"
}

expect_unhealthy() {
  local root="$1" needle="$2" label="$3"
  if bash .github/scripts/check-toolchain-cache.sh check "$root" >/tmp/tc-health.ok 2>/tmp/tc-health.err; then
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
if bash .github/scripts/check-toolchain-cache.sh check "$health_root" >/tmp/tc-health.ok 2>/tmp/tc-health.err; then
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
rm -f "$health_root/staging_dir/toolchain-test/bin/aarch64-openwrt-linux-musl-gcc"
expect_unhealthy "$health_root" 'staging_dir/toolchain-*/bin/*-gcc' 'missing cross-gcc'

make_healthy_cache "$health_root"
bash .github/scripts/check-toolchain-cache.sh discard "$health_root" >/tmp/tc-discard.out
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
