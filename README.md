# AlexWrt

基于 **OpenWrt 官方稳定版** 的 x86_64 / PVE 固件发行项目。固件使用官方 OpenWrt 主源码，软件包与 LuCI 生态优先采用同版本 ImmortalWrt feeds，并集成 PassWall / PassWall2、Argon、TTYD 和简体中文。

## 构建策略

- 默认通过 GitHub Releases API 自动解析 OpenWrt 最新正式稳定版；不使用 snapshot、master 或 RC。
- 当前初始化时检测到的最新稳定标签为 **v25.12.6**。后续以工作流运行时解析结果为准。
- 平台：x86_64，target x86，subtarget 64，generic，兼容 PVE。
- ImmortalWrt packages / luci feeds 自动使用与 OpenWrt 主版本号对应的 `openwrt-X.Y` 分支（例如 25.12.6 对应 `openwrt-25.12`）；PassWall 使用该 LuCI feed 内的版本，避免重复 feed 冲突；PassWall2 使用上游项目，依赖来自 `Openwrt-Passwall/openwrt-passwall-packages`。OpenWrt 主源码仍来自官方标签。
- PassWall2 默认预装；PassWall 保留为可选包（构建为独立 APK，不默认写入系统镜像）。仅链接本固件实际需要的 LuCI 与依赖包；PassWall 专用依赖 feed 仅安装 PassWall2 默认功能及可选 PassWall 所需的包目录，不全量注册无关代理组件。
- Argon 主题、TTYD Web SSH 终端、LuCI 简体中文和相关依赖纳入固件。
- 官方生成的 x86 镜像原样保留；额外生成 QCOW2 和 x86 sysupgrade 镜像副本。
- 每个固件文件名包含完整 OpenWrt 版本号；Release 同时发布 SHA256SUMS 和构建清单。
- Actions Artifact 保存完整构建日志；Release 发布前重新校验 SHA256SUMS、APK 公钥和 BIOS/UEFI 镜像及 QCOW2 文件。

## 签名与校验

不在仓库中保存或提交任何私钥。构建流程验证所选 OpenWrt 正式 Release / 标签信息，并为全部发行附件生成 SHA-256 校验文件。启用 APK 软件包及仓库索引签名：`CONFIG_USE_APK=y`、`CONFIG_SIGNED_PACKAGES=y`、`CONFIG_SIGN_EACH_PACKAGE=y`。由于 OpenWrt 25.12.6 尚未包含单个 APK 文件签名的 Kconfig/打包开关，项目通过 `patches/0001-apk-sign-each-package.patch` 对官方源码做最小回移（仅增加 Kconfig 选项，并让 `apk mkpkg` 使用构建密钥签名），其余源码仍固定于官方稳定标签。每次 GitHub Actions 构建在临时 Runner 上自动生成 ECDSA 密钥；构建后逐个验证生成的 APK 文件，并通过本地 APK 仓库更新流程验证已签名的软件源索引。公钥随固件安装到 `/etc/apk/keys/`，并作为独立公钥文件随 Release 发布。私钥不写入仓库、不上传 Artifact，也不配置为长期 GitHub Secret；工作流不使用 `--allow-untrusted`。PassWall/PassWall2 同次构建的 APK 仓库压缩包必须与同一次构建的固件配套使用，不同构建的临时签名密钥不保证互相兼容。固件镜像和全部发行附件提供 SHA-256 校验；本项目不启用固件 `.ucert` 签名，也不宣称固件镜像本身带有 OpenWrt sysupgrade `.ucert` 签名。

## 发行文件

- OpenWrt 官方格式：由所选官方源码版本的 x86_64 generic target 生成。
- `*-combined-efi.img.gz` / `*-combined.img.gz`：磁盘镜像（UEFI / BIOS）。
- `*.qcow2`：由对应官方 raw combined 镜像转换。
- `*-sysupgrade.img.gz`：x86 sysupgrade 使用的 combined 磁盘镜像副本；不是 tar 包。升级前必须备份配置，并确认目标磁盘布局及 BIOS/UEFI 启动方式。
- PassWall/PassWall2 同次构建 APK 软件仓库（含依赖）、对应 APK 公钥、构建清单、完整构建日志、SHA256SUMS。

## 触发构建

GitHub Actions → **AlexWrt Build** → Run workflow。留空 OpenWrt tag 即自动选取最新正式稳定版；也可输入明确的正式标签（例如 `v25.12.6`）。

自动构建：每周检查一次官方最新稳定版；推送到 main 时执行审查和构建，但不自动覆盖已有 Release。

## 重要说明

OpenWrt x86 的 sysupgrade 会写入系统磁盘，可能改变分区布局。PVE 首次安装建议使用 QCOW2 新建虚拟磁盘；只有在确认现有系统为兼容的 x86_64 布局后才使用 sysupgrade。固件不预设 root 密码，首次启动后应立即设置密码并限制管理访问。
