#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

required_files=(
  README.md
  config/x86_64.config
  scripts/build.sh
  .github/workflows/build.yml
  .github/workflows/publish.yml
)
for file in "${required_files[@]}"; do
  test -s "$file" || { echo "Missing or empty required file: $file" >&2; exit 1; }
done

grep -Fq 'https://github.com/openwrt/openwrt.git' scripts/build.sh
grep -Fq 'https://github.com/immortalwrt/packages.git' scripts/build.sh
grep -Fq 'https://github.com/immortalwrt/luci.git' scripts/build.sh
grep -Fq "IMMORTALWRT_BRANCH=\"openwrt-\$SERIES\"" scripts/build.sh
grep -Fq 'https://github.com/Openwrt-Passwall/openwrt-passwall2.git' scripts/build.sh
grep -Fq 'https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git' scripts/build.sh

for option in \
  CONFIG_TARGET_x86=y \
  CONFIG_TARGET_x86_64=y \
  CONFIG_TARGET_x86_64_DEVICE_generic=y \
  CONFIG_PACKAGE_luci=y \
  CONFIG_PACKAGE_luci-i18n-base-zh-cn=y \
  CONFIG_PACKAGE_luci-i18n-passwall2-zh-cn=y \
  CONFIG_PACKAGE_luci-i18n-passwall-zh-cn=m \
  CONFIG_PACKAGE_luci-theme-argon=y \
  CONFIG_PACKAGE_luci-i18n-argon-config-zh-cn=y \
  CONFIG_PACKAGE_ttyd=y \
  CONFIG_PACKAGE_luci-app-ttyd=y \
  CONFIG_PACKAGE_luci-app-passwall2=y \
  CONFIG_PACKAGE_luci-app-passwall=m \
  CONFIG_USE_APK=y \
  CONFIG_SIGNED_PACKAGES=y \
  CONFIG_SIGN_EACH_PACKAGE=y \
  CONFIG_SIGNATURE_CHECK=y \
  CONFIG_DOWNLOAD_CHECK_CERTIFICATE=y; do
  grep -Fqx "$option" config/x86_64.config || {
    echo "Missing required config option: $option" >&2
    exit 2
  }
done

if grep -RniE --exclude-dir=.git --exclude='*.md' --exclude='audit.sh' -- 'BEGIN (OPENSSH|RSA|EC|PGP) PRIVATE KEY' .; then
  echo "Private key material was found" >&2
  exit 3
fi
if grep -Rni --exclude-dir=.git --exclude='*.md' --exclude='audit.sh' -- '--allow-untrusted' .; then
  echo "An untrusted-package bypass was found" >&2
  exit 3
fi

bash -n scripts/build.sh
git diff --check

echo "AlexWrt repository preflight audit passed."
