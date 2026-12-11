# AlexWrt

基于 **OpenWrt 官方稳定版** 的 x86_64 / PVE 固件发行项目。固件使用官方 OpenWrt 主源码，软件包与 LuCI 生态优先采用同版本 ImmortalWrt feeds，并集成 PassWall / PassWall2、Argon、TTYD 和简体中文。

## 构建策略

- 默认通过 GitHub Releases API 自动解析 OpenWrt 最新正式稳定版；不使用 snapshot、master 或 RC。
- 当前初始化时检测到的最新稳定标签为 **v25.12.6**。后续以工作流运行时解析结果为准。
- 平台：x86_64，target x86，subtarget 64，generic，兼容 PVE。
- ImmortalWrt packages / luci feeds 固定使用与 OpenWrt 稳定系列对应的 `openwrt-25.12` 分支；OpenWrt 主源码仍来自官方标签。
- PassWall2 默认预装；PassWall 保留为可选包（构建为独立 IPK，不默认写入系统镜像）。
- Argon 主题、TTYD Web SSH 终端、LuCI 简体中文和相关依赖纳入固件。
- 官方生成的 x86 镜像原样保留；额外生成 QCOW2 和 x86 sysupgrade 镜像副本。
- 每个固件文件名包含完整 OpenWrt 版本号；Release 同时发布 SHA256SUMS 和构建清单。

## 签名与校验

不在仓库中保存或提交任何私钥。构建流程验证所选 OpenWrt 正式 Release / 标签信息，并为全部发行附件生成 SHA-256 校验文件。自编译 APK/IPK 的仓库签名需要专用私钥；在没有明确启用并配置 GitHub Actions Secret 前，不伪称自编译包已完成密码学签名，也不使用 `--allow-untrusted` 绕过验证。

## 发行文件

- OpenWrt 官方格式：由所选官方源码版本的 x86_64 generic target 生成。
- `*-combined-efi.img.gz` / `*-combined.img.gz`：磁盘镜像（UEFI / BIOS）。
- `*.qcow2`：由对应官方 raw combined 镜像转换。
- `*-sysupgrade.img.gz`：x86 sysupgrade 使用的 combined 磁盘镜像副本；不是 tar 包。升级前必须备份配置，并确认目标磁盘布局及 BIOS/UEFI 启动方式。
- PassWall 可选 IPK、构建清单、SHA256SUMS。

## 触发构建

GitHub Actions → **AlexWrt Build** → Run workflow。留空 OpenWrt tag 即自动选取最新正式稳定版；也可输入明确的正式标签（例如 `v25.12.6`）。

自动构建：每周检查一次官方最新稳定版；推送到 main 时执行审查和构建，但不自动覆盖已有 Release。

## 重要说明

OpenWrt x86 的 sysupgrade 会写入系统磁盘，可能改变分区布局。PVE 首次安装建议使用 QCOW2 新建虚拟磁盘；只有在确认现有系统为兼容的 x86_64 布局后才使用 sysupgrade。固件不预设 root 密码，首次启动后应立即设置密码并限制管理访问。
