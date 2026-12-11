#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

required_files=(
  README.md
  config/x86_64.config
  scripts/build.sh
  scripts/audit.sh
  patches/0001-apk-sign-each-package.patch
  .github/workflows/build.yml
  .github/workflows/publish.yml
)
for file in "${required_files[@]}"; do
  test -s "$file" || { echo "Missing or empty required file: $file" >&2; exit 1; }
done

# Source provenance and feed pinning.
grep -Fq 'https://github.com/openwrt/openwrt.git' scripts/build.sh
grep -Fq 'https://github.com/immortalwrt/packages.git' scripts/build.sh
grep -Fq 'https://github.com/immortalwrt/luci.git' scripts/build.sh
grep -Fq 'packages.git;\${IMMORTALWRT_BRANCH}' scripts/build.sh
grep -Fq 'luci.git;\${IMMORTALWRT_BRANCH}' scripts/build.sh
grep -Fq 'IMMORTALWRT_BRANCH="openwrt-$SERIES"' scripts/build.sh
grep -Fq 'https://github.com/Openwrt-Passwall/openwrt-passwall2.git' scripts/build.sh
grep -Fq 'https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git' scripts/build.sh

# Only the selected PassWall package directories may be installed.
grep -Fq './scripts/feeds install -p passwall_packages \' scripts/build.sh
if grep -Fq './scripts/feeds install -p passwall_packages -a' scripts/build.sh; then
  echo "Installing every PassWall package is forbidden; install only required package directories." >&2
  exit 2
fi
grep -Fq 'chinadns-ng dns2socks geoview ipt2socks microsocks' scripts/build.sh
grep -Fq 'shadowsocks-rust shadowsocksr-libev simple-obfs sing-box smartdns' scripts/build.sh
grep -Fq 'tcping v2ray-geodata v2ray-plugin xray-core' scripts/build.sh

# The only OpenWrt source patch is a minimal, auditable APK package-signing backport.
test "$(grep -c '^diff --git ' patches/0001-apk-sign-each-package.patch)" -eq 2
grep -Fq 'config SIGN_EACH_PACKAGE' patches/0001-apk-sign-each-package.patch
grep -Fq '$(if $(CONFIG_SIGN_EACH_PACKAGE),--sign $(BUILD_KEY_APK_SEC),)' patches/0001-apk-sign-each-package.patch
grep -Fq 'git apply --check "$SIGNING_PATCH"' scripts/build.sh
grep -Fq 'git apply "$SIGNING_PATCH"' scripts/build.sh

# Required x86_64, LuCI, language, Argon, TTYD and proxy features.
for option in \
  CONFIG_TARGET_x86=y \
  CONFIG_TARGET_x86_64=y \
  CONFIG_TARGET_x86_64_DEVICE_generic=y \
  CONFIG_PACKAGE_luci=y \
  CONFIG_LUCI_LANG_zh_Hans=y \
  CONFIG_PACKAGE_luci-i18n-base-zh-cn=y \
  CONFIG_PACKAGE_luci-i18n-passwall2-zh-cn=y \
  CONFIG_PACKAGE_luci-i18n-passwall-zh-cn=m \
  CONFIG_PACKAGE_luci-theme-argon=y \
  CONFIG_PACKAGE_luci-i18n-argon-config-zh-cn=y \
  CONFIG_PACKAGE_ttyd=y \
  CONFIG_PACKAGE_luci-app-ttyd=y \
  CONFIG_PACKAGE_luci-app-passwall2=y \
  CONFIG_PACKAGE_luci-app-passwall2_Basic_Core_All=y \
  CONFIG_PACKAGE_luci-app-passwall2_Nftables_Transparent_Proxy=y \
  CONFIG_PACKAGE_luci-app-passwall2_INCLUDE_Haproxy=y \
  CONFIG_PACKAGE_luci-app-passwall2_INCLUDE_Shadowsocks_Rust_Client=y \
  CONFIG_PACKAGE_luci-app-passwall2_INCLUDE_ShadowsocksR_Libev_Client=y \
  CONFIG_PACKAGE_luci-app-passwall2_INCLUDE_Simple_Obfs=y \
  CONFIG_PACKAGE_luci-app-passwall2_INCLUDE_V2ray_Plugin=y \
  CONFIG_PACKAGE_luci-app-passwall=m \
  CONFIG_USE_APK=y \
  CONFIG_SIGNED_PACKAGES=y \
  CONFIG_SIGN_EACH_PACKAGE=y \
  CONFIG_SIGNATURE_CHECK=y \
  CONFIG_DOWNLOAD_CHECK_CERTIFICATE=y; do
  grep -Fqx "$option" config/x86_64.config || {
    echo "Missing required config option: $option" >&2
    exit 3
  }
done

if grep -Eq '^CONFIG_SIGN_FIRMWARE=' config/x86_64.config; then
  echo "Do not claim firmware .ucert signing: this stable source configuration does not enable it." >&2
  exit 3
fi

# Post-build signature verification and private-key isolation are mandatory.
grep -Fq '"$APK_TOOL" --keys-dir "$VERIFY_KEYS" verify "$package_file"' scripts/build.sh
grep -Fq -- '--repositories-file "$REPOSITORIES_FILE" update' scripts/build.sh
grep -Fq 'APK_PACKAGE_SIGNATURES=verified' scripts/build.sh
grep -Fq 'APK_REPOSITORY_INDEX_SIGNATURES=verified' scripts/build.sh
grep -Fq 'FIRMWARE_UCERT_SIGNATURES=not-enabled' scripts/build.sh
grep -Fq 'private-key.pem' scripts/build.sh
grep -Fq 'APK_SIGNING_BACKPORT_PATCH_SHA256' scripts/build.sh
grep -Fq 'sha256sum --check SHA256SUMS' scripts/build.sh
grep -Fq 'sha256sum --check SHA256SUMS' .github/workflows/publish.yml
grep -Fq 'openssl pkey -pubin' .github/workflows/publish.yml

# Never commit private keys or bypass package signature verification.
if grep -RniE --exclude-dir=.git --exclude='*.md' --exclude='audit.sh' -- 'BEGIN (OPENSSH|RSA|EC|PGP) PRIVATE KEY' .; then
  echo "Private key material was found" >&2
  exit 4
fi
if grep -Rni --exclude-dir=.git --exclude='*.md' --exclude='audit.sh' -- '--allow-untrusted' .; then
  echo "An untrusted-package bypass was found" >&2
  exit 4
fi

bash -n scripts/build.sh
bash -n scripts/audit.sh
git diff --check

echo "AlexWrt repository preflight audit passed."
