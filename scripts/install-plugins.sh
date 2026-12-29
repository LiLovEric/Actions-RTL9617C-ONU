#!/bin/bash
#
# install-plugins.sh — 在 feeds update 之前运行，cwd = openwrt 根目录
#
# 三份源码共用这一份脚本，拉取同一套模板插件：
#   OpenClash / AdGuard Home Lite
#
# 开关集中在下面，改 true/false 即可。不要按源码分支跳过。
#

set -o pipefail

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

# ---------------------------------------------------------
# OpenClash（vernesong/OpenClash）
# 仓库结构：根目录下有 luci-app-openclash/，需挪到 package/custom
# 预置 GeoSite.dat / Country.mmdb 等不打进 squashfs，运行时再在线更新。
# ---------------------------------------------------------
strip_openclash_prebuilt_geo() {
  local oc_dir="$PKG_DIR/luci-app-openclash"
  local geo_dir="$oc_dir/root/etc/openclash"
  local mk="$oc_dir/Makefile"
  local leftover=""

  if [ ! -d "$geo_dir" ]; then
    echo "::error::luci-app-openclash 缺少 root/etc/openclash"
    exit 1
  fi
  if [ ! -f "$mk" ]; then
    echo "::error::luci-app-openclash/Makefile 不存在"
    exit 1
  fi

  # Makefile 用 $(CP) root/* 整树安装；按文件名硬装缺失的 Geo 库会让打包失败。
  if grep -Eq 'GeoSite\.dat|GeoIP\.dat|Country\.mmdb|GeoASN\.mmdb|ASN\.mmdb|GeoLite2-ASN\.mmdb' "$mk"; then
    echo "::error::luci-app-openclash/Makefile 仍按文件名安装 Geo 数据库，去掉预置文件后会失败"
    grep -nE 'GeoSite\.dat|GeoIP\.dat|Country\.mmdb|GeoASN\.mmdb|ASN\.mmdb|GeoLite2-ASN\.mmdb' "$mk" || true
    exit 1
  fi

  echo "--- OpenClash root/etc/openclash 预置文件 ---"
  find "$geo_dir" -maxdepth 1 -type f -printf '  %s\t%f\n' | sort

  # 当前上游带 GeoSite.dat / Country.mmdb；同时清掉可能出现的 GeoIP / ASN 库。
  find "$geo_dir" -maxdepth 1 -type f \( \
      -iname 'GeoSite.dat' -o -iname 'GeoIP.dat' \
      -o -iname 'geosite.dat' -o -iname 'geoip.dat' \
      -o -iname 'Country.mmdb' -o -iname 'GeoASN.mmdb' \
      -o -iname 'ASN.mmdb' -o -iname 'GeoLite2-ASN.mmdb' \
      -o -iname 'Geo*.dat' -o -iname 'Geo*.mmdb' \
    \) -print -delete | sed 's/^/  去掉 /'

  leftover="$(find "$geo_dir" -maxdepth 1 -type f \( \
      -iname 'Geo*.dat' -o -iname '*.mmdb' -o -iname 'geoip.dat' -o -iname 'geosite.dat' \
    \) -print)"
  if [ -n "$leftover" ]; then
    echo "::error::OpenClash 仍残留预置 Geo 数据库:"
    printf '%s\n' "$leftover"
    exit 1
  fi
  echo "✅ 已去掉 OpenClash 预置 Geo 数据库，运行时可再在线更新"
}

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
    strip_openclash_prebuilt_geo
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
if [ "$ADD_OPENCLASH" = "true" ]; then
  [ -f "$PKG_DIR/luci-app-openclash/Makefile" ] || { echo "::error::luci-app-openclash 未拉到"; exit 1; }
  if find "$PKG_DIR/luci-app-openclash/root/etc/openclash" -maxdepth 1 -type f \( \
       -iname 'Geo*.dat' -o -iname '*.mmdb' -o -iname 'geoip.dat' -o -iname 'geosite.dat' \
     \) | grep -q .; then
    echo "::error::luci-app-openclash 仍带预置 Geo 数据库"
    exit 1
  fi
fi
if [ "$ADD_ADGUARDHOME_LITE" = "true" ] && [ ! -f "$PKG_DIR/luci-app-adguardhome-lite/Makefile" ]; then
  echo "::error::luci-app-adguardhome-lite 未拉到"
  exit 1
fi

echo "=========================================="
echo "install-plugins.sh 完成"
echo "=========================================="
