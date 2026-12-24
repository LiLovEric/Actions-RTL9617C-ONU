# Actions-RTL9617C-ONU

用 GitHub Actions 编译 **Realtek RTL9617C（Taurus）** 光猫（ONU）固件。仓库结构参照 [`LiLovEric/Actions-OpenWrt-RTL9617C`](https://github.com/LiLovEric/Actions-OpenWrt-RTL9617C)，起步机型为 **友华 PT1500-H10** 与 **友华 PT1500-H01**。

编译时可选择：

- 源码仓库
- 机型
- 是否复用预编译工具链
- 是否发布到 GitHub Releases

一共四个 workflow：

| Workflow | 干什么 | 什么时候用 |
|---|---|---|
| **RTL9617C ONU Builder** | 编固件，产物上传 Artifact；可选发布 Release | 平时编 PT1500 固件 |
| **Toolchain Builder** | 只编工具链，结果按源码分别缓存 | 上游升了 GCC / 改了 `toolchain/`，或想提前准备工具链 |
| **Update Checker** | 每 6 小时检查三份上游新提交并提醒（不自动构建） | 自动巡检或手动检查 |
| **Validate builder files** | 检查 workflow YAML、脚本语法和机型映射 | push / PR 时自动跑 |

---

## 源码与默认分支

| `source` | 默认分支 | 目标名 | 内核 |
|---|---|---|---|
| [`lyq1996/rtl9617c-openwrt`](https://github.com/lyq1996/rtl9617c-openwrt) | `refactor` | `taurus/generic` | Linux 6.18 |
| [`crysister/rtl9617c-immortalwrt`](https://github.com/crysister/rtl9617c-immortalwrt) | `master` | `taurus/generic` | Linux 6.18 |
| [`OpenONU/OpenONU`](https://github.com/OpenONU/OpenONU) | `main` | `rtl9617c/generic` | Linux 7.4 |

`branch` 保持 `auto` 即可按上表切换；需要编指定分支时再手填覆盖。

当前三份上游都提供下面两款机型。构建开始后会读取克隆下来的 `image/Makefile`，按 `DEVICE_MODEL` 核对；如果某源码不再支持所选机型，任务会直接失败并列出该源码实际提供的 profile，不会改去编另一台设备。

| 机型选项 | 上游 profile | 硬件 |
|---|---|---|
| `PT1500-H10` | `youhua_pt1500_h10_2p5g` | 10G PON + 2.5G 口 + 原生 FXS 电话口 |
| `PT1500-H01` | `youhua_pt1500_h01_2p5g` | 10G PON + 2.5G 口，无电话口 |
| `all` | 以上两款 | 一次编译这两台 PT1500 |

---

## 快速开始

### 编固件

1. 打开仓库 **Actions**，左侧选 **RTL9617C ONU Builder**
2. 点 **Run workflow**，核对参数（默认在当前分支运行）：
   - **source**：三选一，默认 `lyq1996/rtl9617c-openwrt`
   - **model**：`PT1500-H10`、`PT1500-H01` 或 `all`
   - **branch**：默认 `auto`
   - **reuse_toolchain**：`true` = 命中该源码的工具链缓存；`false` = 强制重编工具链
   - **upload_release**：`true`（默认）= 发布到本仓库 Releases；`false` = 只保留 Artifact
3. 跑完后在本轮 Actions 页面底部下载 Artifacts。若打开了 Release，再到 **Releases** 下载 `*-sysupgrade.itb` / `*-recovery.itb`

刷机前请备份原厂光模块校准分区，并确认 `board_name` 与镜像 profile 一致。PT1500-H10 与 PT1500-H01 的固件不能混刷。

### 先编工具链

1. Actions 左侧选 **Toolchain Builder**
2. 选择与固件构建相同的 **source / branch**
3. `force_rebuild=false` 时，已有缓存则跳过

工具链缓存 key 带源码短名，三份上游互不覆盖。固件构建在 `reuse_toolchain=true` 时会自动命中对应缓存。

---

## 各源码的配置差异

公共包写在 `configs/rtl9617c.config`（LuCI、PON / PE / QoS v2、转发卸载）。目标平台符号由 workflow 按源码树写入：lyq1996 / crysister 使用 `CONFIG_TARGET_taurus`，OpenONU 使用 `CONFIG_TARGET_rtl9617c`。

| 源码 | overlay | 附加插件 | 说明 |
|---|---|---|---|
| lyq1996 | `configs/lyq1996.config` | OpenClash、AdGuard Home Lite、Honk | 官方 LuCI，主题用 bootstrap |
| crysister | `configs/crysister.config` | 同上 | ImmortalWrt LuCI，主题用 argon |
| OpenONU | `configs/openonu.config` | 不叠加上述大插件 | Linux 7.4，遵守 48 MiB `.itb` / 16 MiB kernel 窗口，关闭 BTF，使用 OpenONU 主题 |

`diy-part1.sh` 只在前两份源码上拉取模板插件。OpenONU 构建会额外执行上游的 `scripts/patch-feeds.py`。

---

## 目录说明

| 路径 | 作用 |
|---|---|
| `.github/workflows/openwrt-builder.yml` | 固件构建 |
| `.github/workflows/toolchain-builder.yml` | 工具链构建 |
| `.github/workflows/update-checker.yml` | 三份上游提交巡检 |
| `.github/workflows/validate.yml` | YAML / 脚本 / 机型映射检查 |
| `.github/scripts/resolve-build.sh` | 解析 source/branch/model，并核对上游是否支持该机型 |
| `.github/scripts/toolchain-fingerprint.sh` | 工具链指纹 |
| `.github/scripts/merge-config.sh` | 合并配置片段 |
| `configs/rtl9617c.config` | 公共基准配置 |
| `configs/*.config` | 按源码叠加的差异配置 |
| `diy-part1.sh` / `diy-part2.sh` | feeds 前拉插件；配置后设时区并校验 IPTV 列表 |
| `files/www/iptv.m3u8` | 打进固件的 IPTV 列表 |

---

## 致谢

- [LiLovEric/Actions-OpenWrt-RTL9617C](https://github.com/LiLovEric/Actions-OpenWrt-RTL9617C) —— 本仓库参照的 Actions 模板
- [lyq1996/rtl9617c-openwrt](https://github.com/lyq1996/rtl9617c-openwrt)
- [crysister/rtl9617c-immortalwrt](https://github.com/crysister/rtl9617c-immortalwrt)
- [OpenONU/OpenONU](https://github.com/OpenONU/OpenONU)
- [P3TERX/Actions-OpenWrt](https://github.com/P3TERX/Actions-OpenWrt)

## License

[MIT](./LICENSE)

