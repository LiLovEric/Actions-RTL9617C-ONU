# RTL9617C ONU 固件构建

用 GitHub Actions 为 PT1500 编译固件。可选源码、机型、是否复用工具链、是否发布 Release。

| Workflow | 用途 |
|---|---|
| **RTL9617C ONU Builder** | 编固件，上传 Artifact，可选发布 Release |
| **Toolchain Builder** | 只编工具链，按源码写入缓存 |
| **Validate builder files** | push / PR 时检查 YAML、脚本和机型映射 |

## 源码与默认分支

| `source` | 默认分支 | 目标 | 内核 |
|---|---|---|---|
| [lyq1996/rtl9617c-openwrt](https://github.com/lyq1996/rtl9617c-openwrt) | `refactor` | `taurus/generic` | Linux 6.18 |
| [crysister/rtl9617c-immortalwrt](https://github.com/crysister/rtl9617c-immortalwrt) | `master` | `taurus/generic` | Linux 6.18 |
| [OpenONU/OpenONU](https://github.com/OpenONU/OpenONU) | `main` | `rtl9617c/generic` | Linux 7.4 |

`branch` 保持 `auto` 即按上表选择。构建会读取上游 `image/Makefile`，源码不支持所选机型时直接失败。

| 机型 | 上游 profile | 硬件 |
|---|---|---|
| `PT1500-H10` | `youhua_pt1500_h10_2p5g` | 10G PON + 2.5G + FXS |
| `PT1500-H01` | `youhua_pt1500_h01_2p5g` | 10G PON + 2.5G |
| `all` | 以上两款 | 一次编两台 |

PT1500-H10 与 PT1500-H01 固件不能混刷。刷机前备份原厂光模块校准分区，并确认 `board_name` 与镜像 profile 一致。

## 编固件

1. 打开 **Actions** → **RTL9617C ONU Builder** → **Run workflow**
2. 参数：
   - **source**：默认 `lyq1996/rtl9617c-openwrt`
   - **model**：`PT1500-H10` / `PT1500-H01` / `all`
   - **branch**：默认 `auto`
   - **config_file**：默认 `auto`
   - **reuse_toolchain**：`true` 复用该源码的工具链缓存；`false` 强制重编
   - **upload_release**：`true` 发布到 Releases；`false` 只保留 Artifact
3. 在该次运行页下载 Artifacts。若开启 Release，再到 **Releases** 取 `*-sysupgrade.itb` / `*-recovery.itb`

## 先编工具链

1. **Actions** → **Toolchain Builder**
2. 选择与固件构建相同的 **source / branch**
3. `force_rebuild=false` 且缓存可用时跳过编译

缓存 key 为 `toolchain-v5-<source-id>-<fingerprint>`。指纹包含 `toolchain/`、`tools/` 以及会影响 host tools 集合的配置。恢复后检查 `staging_dir/host/.prepared`、`staging_dir/host/stamp/.tools_compile_*`、`.libtool_installed`、`staging_dir/toolchain-*/stamp/.gcc_final_installed`、`libtool.m4` 与 `ltoptions.m4` / `ltsugar.m4` / `ltversion.m4` / `lt~obsolete.m4`、可执行的 `aclocal` / `autoconf` / `automake` / `libtoolize` / `libtool`，以及 host `aclocal` 能否展开 `LT_INIT`。下载完成后若复用了缓存，会再跑 `tools/stamp-compile` 并复查；`tools/libtool` 若卸载了宏却因未来时间戳跳过重装，会先修复，仍失败则丢弃缓存并重编。

## 目录

| 路径 | 作用 |
|---|---|
| `configs/base.config` | 公共基准配置（含独立 initramfs / 1024K squashfs） |
| `configs/plugins.config` | OpenClash / Honk / AdGuard Home Lite，以及 detached `vmlinux-btf`。Honk / OpenClash 的 Geo 数据库不预置，使用时再在线更新 |
| `configs/sources/*.config` | 按源码叠加的主题和平台差异 |
| `configs/checks/` | defconfig 后的关键包清单 |
| `packages/vmlinux-btf/` | 给尚未自带该包的源码提供 detached CO-RE BTF |
| `scripts/install-plugins.sh` | feeds 前拉取插件；Honk 使用 OpenONU 的官方 daeuniverse 包，去掉预置 Geo 数据库，并补齐 separate_ramdisk / vmlinux-btf |
| `scripts/check-fit-images.py` | 发布前检查 FIT 体积、kernel Image 16 MiB 上限和独立 initrd |
| `scripts/` | 配置合并、机型解析、工具链指纹与缓存检查 |
| `files/www/iptv.m3u8` | 打进固件的 IPTV 列表 |
| `.github/actions/` | 编译环境、源码准备、工具链缓存 |
| `.github/workflows/` | 固件、工具链、校验 |

[MIT](./LICENSE)
