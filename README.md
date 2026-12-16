# AlexWrt

基于 **OpenWrt 官方稳定版** 的 x86_64 / PVE 固件发行项目。固件使用官方 OpenWrt 主源码，软件包与 LuCI 生态优先采用同版本 ImmortalWrt feeds，并集成 PassWall / PassWall2、Argon、TTYD 和简体中文。

## 构建策略

- 默认通过 GitHub Releases API 自动解析 OpenWrt 最新正式稳定版；不使用 snapshot、master 或 RC。
- 当前初始化时检测到的最新稳定标签为 **v25.12.6**。后续以工作流运行时解析结果为准。
- 平台：x86_64，target x86，subtarget 64，generic，兼容 PVE。
- ImmortalWrt packages / luci feeds 自动使用与 OpenWrt 主版本号对应的 `openwrt-X.Y` 分支（例如 25.12.6 对应 `openwrt-25.12`）；PassWall 使用该 LuCI feed 内的版本，避免重复 feed 冲突；PassWall2 使用上游项目，依赖来自 `Openwrt-Passwall/openwrt-passwall-packages`。OpenWrt 主源码仍来自官方标签。
- PassWall2 默认预装；PassWall 保留为可选包（构建为独立 APK，不默认写入系统镜像）。仅链接本固件实际需要的 LuCI 与依赖包；PassWall 专用依赖 feed 仅安装 PassWall2 默认功能及可选 PassWall 所需的包目录，不全量注册无关代理组件。
- Argon 主题、TTYD Web SSH 终端、LuCI 简体中文和相关依赖纳入固件；显式固定 `uhttpd` 与 `uhttpd-mod-ubus`，避免出现 LuCI 已安装但 Web 管理服务缺失的镜像。
- 保留官方 x86 镜像的二进制内容和格式；Release 文件名统一增加完整版本前缀（例如 `openwrt-25.12.6-x86-64-...`），并额外生成对应 QCOW2 和 x86 sysupgrade 镜像副本。发布前必须同时具备 BIOS、UEFI combined 镜像、对应 QCOW2 和 sysupgrade 副本。
- 每个固件文件名包含完整 OpenWrt 版本号；Release 同时发布 SHA256SUMS 和构建清单。
- Actions Artifact 保存完整构建日志；Release 发布前重新校验 SHA256SUMS、固件内置 APK 信任密钥、官方软件源与同次构建 PassWall 仓库签名，以及 BIOS/UEFI 镜像和 QCOW2 文件。

## 签名与校验

不在仓库中保存或提交任何私钥。构建流程验证所选 OpenWrt 正式 Release / 标签信息，并为全部发行附件生成 SHA-256 校验文件。启用 OpenWrt 25.12.6 支持的 APK 软件源索引签名：`CONFIG_USE_APK=y`、`CONFIG_SIGNED_PACKAGES=y`。当前 v25.12.6 标签捆绑的 APK 3.0.5 支持签名仓库索引，但不支持单个 APK 文件的独立签名；因此本项目不伪造逐包签名配置，也不回移未经验证的 APK 工具改动。工作流会从所选稳定版源码动态读取 APK 工具版本，未来稳定版仍只承诺实际验证通过的索引签名能力。签名索引包含软件包校验值。AlexWrt 本次构建的 APK 仓库公钥内置于固件的 `/etc/apk/keys/public-key.pem`；固件 usign 信任公钥内置于 `/etc/opkg/keys/`，两者用途不同。PassWall/PassWall2 源码 feed 只参与本次源码编译，不会被错误地发布成 `downloads.openwrt.org` 下不存在的官方二进制 feed，也不再把第三方 SourceForge APK 索引写入固件默认软件源。构建后使用目标固件中的 APK 信任密钥验证官方软件源及本次构建生成的所有本地 APK 索引。PassWall 和 PassWall2 的可选软件包及依赖收录在与固件同次构建、由同一 AlexWrt 构建密钥签名的 APK 仓库压缩包中；需要安装或更新可选 PassWall 软件包时，先解压该仓库包，再将其中的 `luci`、`passwall2`、`passwall_packages` 软件源目录作为本地 APK 仓库加入设备。固件默认软件源不依赖第三方 PassWall 索引，因此第三方索引签名不匹配或不可用不会阻断官方软件包更新。项目自己的仓库验证与安装步骤不使用 `--allow-untrusted`；OpenWrt 25.12.6 上游构建系统在生成索引时会用该选项收录尚未逐包签名的 APK 文件，但索引本身由构建密钥签名，客户端按索引签名及其中的包校验值验证完整性。PassWall/PassWall2 同次构建的 APK 仓库压缩包必须与同一次构建的固件配套使用，不同构建的临时签名密钥不保证互相兼容。

OpenWrt 25.12 的 x86 镜像构建使用 usign/ucert 对固件签名，签名数据直接嵌入 combined 镜像。为避免并行 Make 下镜像任务先于 base-files 密钥初始化而静默跳过签名，构建流程先执行 `make tools/install`，提前生成并验证 `key-build` / `key-build.ucert`，然后才启动并行固件编译。构建阶段逐一通过 `fwtool` 临时提取镜像内嵌的 ucert 签名，并按设备端 sysupgrade 的校验路径使用 `ucert -V` 验证；提取出的 `.ucert` 文件仅用于构建期间验证，不会复制到 Release。对应 usign 公钥已安装在固件的 `/etc/opkg/keys/`，使 sysupgrade 的 `fwtool_check_signature()` 能实际验证签名，而不是因缺少信任公钥而静默跳过。

**不发布独立证书文件**：GitHub Release 和构建附件不单独提供 APK PEM 公钥、固件 usign 公钥或 `.ucert` sidecar。公钥和固件签名均保留在固件内部，用户无需手动导入证书。签名私钥仅在本次构建工作区内生成和使用，不写入仓库、不放入固件、不上传构建 Artifact 或 Release。QCOW2 是从已签名的 combined 镜像转换而来，下载完整性仍通过 SHA256SUMS 校验。

## 发行文件

- OpenWrt 官方格式：由所选官方源码版本的 x86_64 generic target 生成。
- `*-combined-efi.img.gz` / `*-combined.img.gz`：磁盘镜像（UEFI / BIOS）。
- `*.qcow2`：由对应官方 raw combined 镜像转换。
- `*-sysupgrade.img.gz`：x86 sysupgrade 使用的 combined 磁盘镜像副本；不是 tar 包。升级前必须备份配置，并确认目标磁盘布局及 BIOS/UEFI 启动方式。
- PassWall/PassWall2 同次构建 APK 软件仓库（含依赖和目标内核包，由固件内置的 AlexWrt APK 公钥验证）、构建清单、完整构建日志（Artifact 与 Release 均提供）、SHA256SUMS；公钥内置于固件，不单独发布。

### 使用同次构建的 PassWall APK 仓库

固件默认不启用第三方 PassWall 远程软件源，避免其签名异常或源不可用影响官方软件包更新。需要安装可选 PassWall，或更新 PassWall/PassWall2 时，使用与当前固件版本完全匹配的 `AlexWrt-PassWall-APK-repositories-版本号.tar.gz`： 升级旧版 AlexWrt 时，首次启动还会自动清理旧版遗留的 SourceForge PassWall 软件源及其公钥。

```sh
mkdir -p /root/alexwrt-passwall-repo
tar -xzf AlexWrt-PassWall-APK-repositories-25.12.6.tar.gz -C /root/alexwrt-passwall-repo
{
  find /root/alexwrt-passwall-repo/x86_64 -type f -name packages.adb -print
  if [ -d /root/alexwrt-passwall-repo/target-packages ]; then
    find /root/alexwrt-passwall-repo/target-packages -type f -name packages.adb -print
  fi
} | sort | while IFS= read -r index; do
  printf 'ndx file://%s\\n' "$index"
done > /etc/apk/repositories.d/passwall.list
apk update
```

将示例文件名中的版本号替换为当前固件版本。仓库索引由该固件同次构建的 APK 私钥签名，验证公钥已内置在固件中；不要混用其他版本或其他构建批次的仓库包。未配置本地 PassWall 仓库时，`apk update` / `apk upgrade` 只使用固件配置的官方 OpenWrt 软件源。

## 触发构建

GitHub Actions → **AlexWrt Build** → Run workflow。留空 OpenWrt tag 即自动选取最新正式稳定版；也可输入明确的正式标签（例如 `v25.12.6`）。

自动构建：每周检查一次官方最新稳定版；推送到 main 时执行审查和构建，但不自动覆盖已有 Release。

## 重要说明

OpenWrt x86 的 sysupgrade 会写入系统磁盘，可能改变分区布局。PVE 首次安装建议使用 QCOW2 新建虚拟磁盘；只有在确认现有系统为兼容的 x86_64 布局后才使用 sysupgrade。固件不预设 root 密码，首次启动后应立即设置密码并限制管理访问。
