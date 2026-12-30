# luci-app-netwatch

OpenWrt / LuCI 断网自动重启插件：持续检测互联网连通性，断网达到设定时间后自动重启 **PON** 和/或 **WAN**。

适用于 OpenWrt 25.12+、ImmortalWrt snapshot、OpenONU、PonWrt（apk 系统），也提供 OpenWrt 24.10 及更早 / ImmortalWrt 24.10 使用的 ipk 包。

> 当前主要实机验证环境：**OpenONU（FiberHome HG5382A，Linux 7.4，apk 包管理）**。  
> PON 重启流程依赖 OpenONU/PonWrt 的 `airoha-pond`、`/etc/init.d/pon` 和 `pon0` 设备；其他固件如需使用，请按实际环境调整 `ctl` 中的 `pon_restart()`。

## 功能

- 多目标 Ping 检测（可配置目标），全部失败时可选 HTTP 备用检测
- **断网持续时间可配置**：连续断网满 N 秒后才触发重启，避免误触发
- 可分别选择重启 **WAN**、**PON**，默认两者都重启
- 同时启用时：先重启 PON 并等待，再重启 WAN/PPPoE
- 重启后冷却时间可配置，避免反复重启
- 开机后等待时间可配置，避免启动阶段误触发
- LuCI 页面实时显示在线状态、已断网秒数、最近检测/重启时间、重启次数和最近动作
- 提供“立即重启 WAN/PON”按钮
- 支持开机自启、自动启用、安装/卸载脚本

## 安装

### apk 系统

适用于 OpenWrt 25.12+ / ImmortalWrt snapshot / OpenONU / PonWrt：

```sh
apk add --allow-untrusted ./luci-app-netwatch-*.apk
```

如果系统已经关闭软件包签名校验，可以去掉 `--allow-untrusted`：

```sh
apk add ./luci-app-netwatch-*.apk
```

### opkg 系统

适用于 OpenWrt 24.10 及更早 / ImmortalWrt 24.10：

```sh
opkg install ./luci-app-netwatch_*.ipk
```

安装后刷新 LuCI，在 **服务 → 断网自动重启** 配置和查看状态。

卸载：

```sh
# apk
apk del luci-app-netwatch

# opkg
opkg remove luci-app-netwatch
```

## 配置项

配置文件：`/etc/config/netwatch`

| 选项 | 默认值 | 说明 |
| --- | --- | --- |
| `enabled` | `1` | 启用插件 |
| `fail_timeout` | `120` | 断网持续多少秒后触发重启 |
| `check_interval` | `15` | 检测间隔（秒） |
| `boot_delay` | `90` | 开机后等待多少秒再开始检测 |
| `cooldown` | `300` | 触发一次重启后的冷却时间（秒） |
| `ping_targets` | `223.5.5.5 119.29.29.29 114.114.114.114` | Ping 检测目标（空格分隔） |
| `check_url` | `http://connect.rom.miui.com/generate_204` | HTTP 备用检测地址，留空关闭 |
| `restart_wan` | `1` | 是否重启 WAN |
| `wan_iface` | `wan` | WAN 的逻辑接口名（netifd） |
| `restart_pon` | `1` | 是否重启 PON |
| `pon_wait` | `20` | 重启 PON 后等待多少秒再重启 WAN |

## 状态与手动操作

```sh
# 当前状态（JSON）
cat /tmp/netwatch/status.json

# 查看日志
logread -e netwatch

# 立即检测一次
/usr/libexec/netwatch/ctl check

# 立即按当前配置重启一次 WAN/PON
/usr/libexec/netwatch/ctl restart
```

立即重启按钮对应 `/usr/libexec/netwatch/ctl restart`。

## 工作流程

1. 服务启动后等待 `boot_delay` 秒。
2. 每 `check_interval` 秒执行一次检测：
   - 依次 Ping `ping_targets`，任一成功即在线；
   - 全部失败且配置了 `check_url` 时，用 `curl`（或 `wget`）请求该地址，成功也认为在线。
3. 连续失败时开始记录断网时间；未满 `fail_timeout` 不动作。
4. 断网达到 `fail_timeout` 且不在冷却期：
   - 配置了 `restart_pon`：停止 `airoha-pond` → 关闭 PON 接口 → 重启 `pon` 服务 → 启动 `airoha-pond` → 拉起 PON 接口；
   - 等待 `pon_wait` 秒；
   - 配置了 `restart_wan`：通过 netifd 重启 `wan` 接口。
5. 重启后进入 `cooldown` 冷却期；冷却期结束仍未恢复则再次触发。

检测到网络恢复后，断网计时清零。

## 仓库结构

```text
.
├── .github/workflows/build.yml   # CI：自动构建 apk + ipk 并发布 Release
├── files/                        # 打包进固件的文件（映射到 /）
├── packaging/                    # conffiles、安装/卸载脚本
├── scripts/build.sh              # 同时构建 .apk 与 .ipk
├── VERSION                       # 版本号，例如 1.0.0-r1
├── LICENSE                       # GPL-2.0
└── README.md
```

## 自动构建与发布

GitHub Actions（`.github/workflows/build.yml`）在以下情况自动运行：

- 推送到 `main`：构建并更新滚动预发布 `latest`；
- 推送 `v*` 标签：构建并发布同名正式 Release；
- 手动触发 `workflow_dispatch`。

每次构建都会同时产出：

- `luci-app-netwatch-<version>.apk`
- `luci-app-netwatch_<version>_all.ipk`
- `sha256sums.txt`

产物会自动附加到对应 Release。

发新版本示例：

```sh
echo 1.0.0-r3 > VERSION
git commit -am "release: 1.0.0-r3"
git tag v1.0.0-r3
git push origin main --tags
```

## 本地构建

需要 Linux root 环境（`apk mkpkg` 会记录 root:root 文件属主）：

```sh
sudo bash scripts/build.sh
```

脚本需要 `bash`、`curl`、`tar`、`gzip`、`sha256sum`、`awk` 等常见工具。未设置 `APK_TOOLS` 时，会自动从 Alpine 镜像下载 `apk-tools-static`（仅构建机使用，不会打包进产物）。

如需指定已有的 apk-tools 3 静态程序：

```sh
sudo APK_TOOLS=/path/to/apk.static bash scripts/build.sh
```

## 许可

本项目采用 **GNU General Public License v2.0（GPL-2.0-only）**，详见 [LICENSE](LICENSE)。
