# AlexWrt

面向 JDCloud RE-CS-02 / AX6600 与 PVE x86_64 的双固件自动构建项目。

## 上游参考
- 设备适配与配置参考：https://github.com/ones20250/Openwrt-AX6600
- IPQ 专用源码（设备适配仓库当前采用）：https://github.com/ones20250/immortalwrt_ipq
- ImmortalWrt：https://github.com/immortalwrt/immortalwrt
- OpenWrt：https://github.com/openwrt/openwrt
- PassWall2：https://github.com/Openwrt-Passwall/openwrt-passwall2
- PassWall packages：https://github.com/Openwrt-Passwall/openwrt-passwall-packages

## 两条构建线
1. AX6600：采用 ones20250 的 IPQ60xx 设备适配源码，目标固定为 qualcommax/ipq60xx JDCloud RE-CS-02。设备适配、分区布局和无线驱动不能简单替换成通用 OpenWrt 主线。
2. PVE：每日解析 OpenWrt 最新正式稳定 release tag，以该 tag 为基础编译 x86_64。保留与该稳定版本匹配的 OpenWrt 官方 feeds；仅将 packages feed 的 Go 工具链目录覆盖为经审核并固定 SHA 的上游提交（当前固定 db68036ba5ad65a76a82c598a840089c4b57cad2，Go 1.27.4），其余 packages feed 保持稳定分支。不得直接拉取滚动 master，以保证同一源码版本可复现。ImmortalWrt 软件包生态作为兼容层逐项验证后引入，不能把 ImmortalWrt 整个发行版 feed 未经验证混入 OpenWrt 主线。

## PassWall2、依赖与签名
PassWall2 和 passwall-packages 在构建时从上游克隆并记录 commit，优先从源码编译进固件。预选依赖包括 xray-core、sing-box、v2ray-geoip、v2ray-geosite、tcping、geoview。PVE 的 OpenWrt 25.12 稳定 packages feed 默认 Go 版本为 1.26；因此构建仅覆盖 Go 工具链目录为已审核并固定提交的 Go 1.27.4 配方，以满足当前固定 PassWall/Xray 源码的 Go 版本要求。该覆盖不改变其余官方 feed 包。AX6600 使用独立的固定平台源码与 PassWall 源码，不应用 PVE 的 Go 工具链覆盖。

不使用 apk add --allow-untrusted，不关闭签名校验，不把本地临时 key 当作官方 key。PassWall 上游 APK feed 的签名公钥必须与实际索引签名匹配；遇到 key 下载失败、证书时间错误或验签失败时必须停止，不得绕过。

PVE 构建会跳过未选入固件的 Prosody feed 包：当前稳定 feed 中该包引用的四个 Lua 5.4 模块不可用，且 Prosody 不属于本固件功能范围。不会修改官方 Prosody 配方或关闭依赖检查。当前首版采用源码编译预装 PassWall2，尚未宣称已配置可在线更新的 AlexWrt 自有签名 APK/IPK 仓库。后续自有 feed 必须使用 GitHub Secrets 中的专用私钥签名，并在镜像内预置对应公钥。

## AX6600 稳定构建基线

AX6600 不再直接跟随 `ones20250/immortalwrt_ipq` 的滚动 `main` 分支，也不自动追踪开发快照。构建固定到最近一次完整通过编译、配置验收、固件产物校验和 Release 发布的源码提交 `0b433e656fd6886aa2f32f923c8d2d8dfc94835e`。PassWall2 与 passwall-packages 同样固定到该次成功构建使用的已验证提交。只有人工审核新稳定基线并更新这些 commit 锁定值后，AX6600 才会升级源码；这样优先保证可复现性和稳定性，而不是追逐每日上游变化。

## AX6600 QCN9074 调试配置

AX6600 构建启用 Linux Dynamic Debug，并启用 ath11k 调试及内核配置导出（IKCONFIG）。Dynamic Debug 默认不打开调试打印；需要诊断时再按文件/模块选择性启用。它会增加约 2% 的内核代码体积。构建流程会检查最终生成的 Linux 内核 `.config`，并将其作为 `kernel.config.txt` 随固件产物发布，避免配置片段未生效却误以为已启用。

## 更新
- 软件包：使用系统原生包管理器及发行版官方签名仓库。PassWall2 更新随本项目成功构建的固件发布；自有签名 feed 部署完成前，不会伪称可从第三方仓库无缝更新。
- 整机：包含 attendedsysupgrade。通过 LuCI/ASU 检查匹配设备的 sysupgrade 并确认执行。默认不启用无人确认的强制自动刷写，避免断电、分区不匹配或错误镜像导致变砖。
- AX6600 必须区分 factory 与 sysupgrade 镜像；刷机前备份分区、配置并确认恢复方式。

## 产物
Actions 构建成功后上传固件、最终 .config、上游 commit 清单和 SHA256SUMS，并创建日期 Release。构建失败、目标镜像缺失或签名检查失败时不发布。

## 状态说明
这是首版自动构建骨架。第一次 Actions 运行会实际验证上游分支、目标 profile、包名和内核 ABI。当前尚未完成真实设备刷机验证；AX6600 factory 镜像仅在上游确实生成并通过文件检查时发布。

## LuCI 中文界面与 Argon 主题

AX6600 与 PVE 两条构建线均集成上游 Argon 主题，固定到已发布的 v3.1.4 对应源码提交 `c5c0873e122dc767c7ab0198c8bffc6e952b5cfb`，不直接跟随滚动分支。首次启动时通过 UCI defaults 将 LuCI 默认语言设为简体中文（`zh_cn`），默认主题设为 Argon（`/luci-static/argon`）。

固件预装 LuCI 基础中文语言包、Firewall、软件包管理器、Attended Sysupgrade、Argon 配置页和 PassWall2 中文语言包；AX6600 额外包含 Samba4 中文语言包。翻译包是否可用由构建阶段的最终 `.config` 检查验证。第三方插件只有在上游提供对应简体中文 PO 翻译时才能完整汉化；没有上游中文目录的插件仍会显示其原始语言，不会伪造翻译包。
