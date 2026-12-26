#!/bin/bash
#
# install-plugins.sh — 在 feeds update 之前运行，cwd = openwrt 根目录
#
# 三份源码共用这一份脚本，拉取同一套模板插件：
#   OpenClash / AdGuard Home Lite / Honk
#
# 开关集中在下面，改 true/false 即可。不要按源码分支跳过。
#

set -o pipefail

BUILDER_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

echo "=========================================="
echo "拉取模板插件 (install-plugins.sh - RTL9617C ONU)"
echo "=========================================="

# 修复部分上游 image/Makefile 里的 conntrack-tools 包名
for IMG_MK in target/linux/taurus/image/Makefile target/linux/rtl9617c/image/Makefile; do
  if [ -f "$IMG_MK" ] && grep -qw 'conntrack-tools' "$IMG_MK"; then
    sed -i 's/\bconntrack-tools\b/conntrack/g' "$IMG_MK"
    echo "✅ 已修正 $IMG_MK 中的 conntrack-tools -> conntrack"
  fi
done

# lyq1996 / crysister taurus 目前 FEATURES 只有 ramdisk，Kconfig 不会选出
# USES_SEPARATE_INITRAMFS。image/Makefile 已经用 fit ... with-initrd，
# include/image-commands.mk 在 CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE=y
# 时会写入独立 initrd 节点。把 ramdisk 换成 separate_ramdisk 即可，
# 不必改 image/Makefile。OpenONU rtl9617c 已经是 separate_ramdisk。
for TMK in target/linux/taurus/Makefile target/linux/rtl9617c/Makefile; do
  if [ -f "$TMK" ] && grep -q '^FEATURES:=' "$TMK"; then
    if grep -q 'separate_ramdisk' "$TMK"; then
      echo "✅ $TMK 已启用 separate_ramdisk"
    elif grep -qw 'ramdisk' "$TMK"; then
      sed -i 's/\bramdisk\b/separate_ramdisk/' "$TMK"
      echo "✅ 已将 $TMK 的 ramdisk 改为 separate_ramdisk"
    fi
  fi
done

# 清掉旧模板残留，避免和 OpenONU Honk 包重名。
rm -rf package/custom/honk package/custom/luci-app-honk package/custom/openwrt-honk

# OpenONU 自带 package/kernel/vmlinux-btf；lyq1996 / crysister 没有。
# 缺包时拷入本仓库的 Linux 6.18/7.4 兼容副本。
if [ -f package/kernel/vmlinux-btf/Makefile ]; then
  echo "✅ 上游已带 package/kernel/vmlinux-btf"
else
  if [ ! -f "$BUILDER_ROOT/packages/vmlinux-btf/Makefile" ]; then
    echo "::error::缺少 packages/vmlinux-btf，无法为当前源码提供 detached BTF"
    exit 1
  fi
  mkdir -p package/kernel
  rm -rf package/kernel/vmlinux-btf
  cp -a "$BUILDER_ROOT/packages/vmlinux-btf" package/kernel/vmlinux-btf
  echo "✅ 已安装 packages/vmlinux-btf -> package/kernel/vmlinux-btf"
fi

PKG_DIR="package/custom"
mkdir -p "$PKG_DIR"

clone() {  # clone <url> <dir> [branch]
  local url="$1" dir="$2" br="$3"
  [ -d "$dir" ] && { echo "已存在，跳过: $dir"; return 0; }
  echo "--- git clone $url -> $dir ---"
  if [ -n "$br" ]; then
    git clone --depth 1 -b "$br" "$url" "$dir" 2>&1 | tail -3
  else
    git clone --depth 1 "$url" "$dir" 2>&1 | tail -3
  fi
  if [ -d "$dir" ]; then
    echo "✅ 克隆成功: $dir"
    return 0
  fi
  echo "::error::克隆失败: $url"
  return 1
}

# ---------------------------------------------------------
# 插件开关（三份源码共用）
# ---------------------------------------------------------
ADD_OPENCLASH=true
ADD_ADGUARDHOME_LITE=true
ADD_HONK=true

# ---------------------------------------------------------
# Honk
#   官方核心: OpenONU package/network/services/honk
#     下载 daeuniverse/honk Releases 的 static musl aarch64 包
#   LuCI: OpenONU luci-app-honk + luci-lib-daeuniverse
#   OpenONU 用 in-tree 包；lyq1996 / crysister 从 OpenONU main
#   sparse-checkout 同一套目录，保证三份源码版本一致。
#   v2ray-geoip / v2ray-geosite 由官方 packages feed 的
#   v2ray-geodata 提供，不再额外克隆第三方 geo 包。
# ---------------------------------------------------------
install_openonu_honk_packages() {
  local honk_mk="package/network/services/honk/Makefile"
  local luci_mk="package/luci-app-honk/Makefile"
  local lib_mk="package/luci-lib-daeuniverse/Makefile"

  if [ -f "$honk_mk" ] && [ -f "$luci_mk" ] && [ -f "$lib_mk" ]; then
    echo "✅ 上游已带 OpenONU honk / luci-app-honk / luci-lib-daeuniverse"
  else
    local tmp
    tmp="$(mktemp -d)/OpenONU"
    echo "--- sparse checkout OpenONU honk packages ---"
    git clone --depth 1 --filter=blob:none --sparse --branch main \
      https://github.com/OpenONU/OpenONU "$tmp"
    git -C "$tmp" sparse-checkout set \
      package/network/services/honk \
      package/luci-app-honk \
      package/luci-lib-daeuniverse
    if [ ! -f "$tmp/package/network/services/honk/Makefile" ] \
       || [ ! -f "$tmp/package/luci-app-honk/Makefile" ] \
       || [ ! -f "$tmp/package/luci-lib-daeuniverse/Makefile" ]; then
      echo "::error::OpenONU main 缺少 honk / luci-app-honk / luci-lib-daeuniverse"
      rm -rf "$(dirname "$tmp")"
      exit 1
    fi
    mkdir -p package/network/services
    rm -rf package/network/services/honk package/luci-app-honk package/luci-lib-daeuniverse
    cp -a "$tmp/package/network/services/honk" package/network/services/honk
    cp -a "$tmp/package/luci-app-honk" package/luci-app-honk
    cp -a "$tmp/package/luci-lib-daeuniverse" package/luci-lib-daeuniverse
    rm -rf "$(dirname "$tmp")"
    echo "✅ 已从 OpenONU main 安装 honk + luci-app-honk + luci-lib-daeuniverse"
  fi

  if ! grep -q 'daeuniverse/honk/releases' package/network/services/honk/Makefile; then
    echo "::error::honk/Makefile 未指向 daeuniverse/honk Releases"
    exit 1
  fi
  if ! grep -q 'luci-lib-daeuniverse' package/luci-app-honk/Makefile; then
    echo "::error::luci-app-honk 未依赖 luci-lib-daeuniverse"
    exit 1
  fi
}

if [ "$ADD_HONK" = "true" ]; then
  install_openonu_honk_packages
fi

# ---------------------------------------------------------
# OpenClash（vernesong/OpenClash）
# 仓库结构：根目录下有 luci-app-openclash/，需挪到 package/custom
# ---------------------------------------------------------
if [ "$ADD_OPENCLASH" = "true" ]; then
  echo "::warning::OpenClash 依赖 bash/ruby/ruby-yaml 等，编译时间会明显变长"
  if clone https://github.com/vernesong/OpenClash "$PKG_DIR/OpenClash" master; then
    rm -rf "$PKG_DIR/luci-app-openclash"
    mv "$PKG_DIR/OpenClash/luci-app-openclash" "$PKG_DIR/luci-app-openclash"
    rm -rf "$PKG_DIR/OpenClash"
    if [ ! -f "$PKG_DIR/luci-app-openclash/Makefile" ]; then
      echo "::error::luci-app-openclash/Makefile 不存在"
      exit 1
    fi
    echo "✅ 已就绪: luci-app-openclash"
  else
    echo "::error::OpenClash 拉取失败"
    exit 1
  fi
fi

# ---------------------------------------------------------
# AdGuard Home Lite（Ozero-top/luci-app-adguardhome-lite）
# 源码在 src/luci-app-adguardhome-lite/，需拷到 package/custom
# ---------------------------------------------------------
if [ "$ADD_ADGUARDHOME_LITE" = "true" ]; then
  AGH_TMP="$(mktemp -d)/agh-lite"
  if clone https://github.com/Ozero-top/luci-app-adguardhome-lite "$AGH_TMP" main \
     && [ -f "$AGH_TMP/src/luci-app-adguardhome-lite/Makefile" ]; then
    rm -rf "$PKG_DIR/luci-app-adguardhome-lite"
    cp -r "$AGH_TMP/src/luci-app-adguardhome-lite" "$PKG_DIR/luci-app-adguardhome-lite"
    if [ -f "$AGH_TMP/src/luci-app-adguardhome-lite/VERSION" ]; then
      cp -f "$AGH_TMP/src/luci-app-adguardhome-lite/VERSION" \
            "$PKG_DIR/luci-app-adguardhome-lite/VERSION"
    fi
    echo "✅ 已就绪: luci-app-adguardhome-lite"
  else
    echo "::error::luci-app-adguardhome-lite 拉取失败或目录结构变化"
    rm -rf "$AGH_TMP"
    exit 1
  fi
  rm -rf "$AGH_TMP"
fi

# ---------------------------------------------------------
# 校验
# ---------------------------------------------------------
if [ "$ADD_HONK" = "true" ]; then
  [ -f package/network/services/honk/Makefile ] || { echo "::error::honk 未就绪"; exit 1; }
  [ -f package/luci-app-honk/Makefile ] || { echo "::error::luci-app-honk 未就绪"; exit 1; }
  [ -f package/luci-lib-daeuniverse/Makefile ] || { echo "::error::luci-lib-daeuniverse 未就绪"; exit 1; }
fi
if [ "$ADD_OPENCLASH" = "true" ] && [ ! -f "$PKG_DIR/luci-app-openclash/Makefile" ]; then
  echo "::error::luci-app-openclash 未拉到"
  exit 1
fi
if [ "$ADD_ADGUARDHOME_LITE" = "true" ] && [ ! -f "$PKG_DIR/luci-app-adguardhome-lite/Makefile" ]; then
  echo "::error::luci-app-adguardhome-lite 未拉到"
  exit 1
fi

echo "=========================================="
echo "install-plugins.sh 完成"
echo "=========================================="
