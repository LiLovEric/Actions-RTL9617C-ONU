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

# OpenONU 主线自带 honk / luci-app-honk，与模板 kenzok8 包重名。
# 先删掉 in-tree 副本，再拉共用模板，避免 scan.mk 重复定义。
if [ -d package/network/services/honk ]; then
  rm -rf package/network/services/honk
  echo "✅ 已移除上游 in-tree package/network/services/honk，改用模板包"
fi
if [ -d package/luci-app-honk ]; then
  rm -rf package/luci-app-honk
  echo "✅ 已移除上游 in-tree package/luci-app-honk，改用模板包"
fi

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
#   核心源码: https://github.com/daeuniverse/honk
#   OpenWrt 包: https://github.com/kenzok8/openwrt-honk
#     仓库根下有 honk/、luci-app-honk/，挪到 package/custom
#     预编译 aarch64 核心从 GitHub Releases 下载，不在本机编 Rust
#     Makefile 里的 CORE_COMMIT 钉住 daeuniverse/honk
# ---------------------------------------------------------
if [ "$ADD_HONK" = "true" ]; then
  if clone https://github.com/kenzok8/openwrt-honk "$PKG_DIR/openwrt-honk" main; then
    rm -rf "$PKG_DIR/honk" "$PKG_DIR/luci-app-honk"
    mv "$PKG_DIR/openwrt-honk/honk" "$PKG_DIR/honk"
    mv "$PKG_DIR/openwrt-honk/luci-app-honk" "$PKG_DIR/luci-app-honk"
    rm -rf "$PKG_DIR/openwrt-honk"
    if [ ! -f "$PKG_DIR/honk/Makefile" ] || [ ! -f "$PKG_DIR/luci-app-honk/Makefile" ]; then
      echo "::error::honk 或 luci-app-honk 的 Makefile 不存在"
      exit 1
    fi
    if ! grep -q 'daeuniverse/honk' "$PKG_DIR/honk/Makefile"; then
      echo "::error::honk/Makefile 未指向 daeuniverse/honk，打包来源可能已变化"
      exit 1
    fi
    echo "✅ 已就绪: honk + luci-app-honk（核心来自 daeuniverse/honk）"
  else
    echo "::error::openwrt-honk 拉取失败"
    exit 1
  fi

  # v2ray-geoip / v2ray-geosite（honk DEPENDS 需要）
  # 官方 packages feed 通常已带 v2ray-geodata；这里再备一份，避免个别源码缺包。
  if clone https://github.com/kenzok8/small "$PKG_DIR/small-tmp" master; then
    if [ -d "$PKG_DIR/small-tmp/v2ray-geodata" ]; then
      rm -rf "$PKG_DIR/v2ray-geodata"
      mv "$PKG_DIR/small-tmp/v2ray-geodata" "$PKG_DIR/v2ray-geodata"
      echo "✅ 已就绪: v2ray-geodata"
    else
      echo "::warning::small 里未找到 v2ray-geodata，请确认目录名"
      ls "$PKG_DIR/small-tmp" | head -30
    fi
    rm -rf "$PKG_DIR/small-tmp"
  else
    echo "::error::kenzok8/small 拉取失败（geo 数据）"
    exit 1
  fi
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
  [ -f "$PKG_DIR/honk/Makefile" ] || { echo "::error::honk 未拉到"; exit 1; }
  [ -f "$PKG_DIR/luci-app-honk/Makefile" ] || { echo "::error::luci-app-honk 未拉到"; exit 1; }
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
