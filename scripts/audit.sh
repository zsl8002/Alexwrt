#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PS4='+ audit.sh:${LINENO}: '
set -x

required_files=(
  README.md
  .yamllint
  config/x86_64.config
  scripts/build.sh
  scripts/audit.sh
  patches/0001-base-files-install-usign-key-for-apk-image-verification.patch
  files/etc/uci-defaults/99-alexwrt-clean-legacy-passwall-repo
  .github/workflows/build.yml
  .github/workflows/publish.yml
)
for file in "${required_files[@]}"; do
  test -s "$file" || { echo "Missing or empty required file: $file" >&2; exit 1; }
done

# Source provenance and ImmortalWrt branch selection.
grep -Fq 'https://github.com/openwrt/openwrt.git' scripts/build.sh
grep -Fq 'https://github.com/immortalwrt/packages.git' scripts/build.sh
grep -Fq 'https://github.com/immortalwrt/luci.git' scripts/build.sh
grep -Fq "packages.git;\${IMMORTALWRT_BRANCH}" scripts/build.sh
grep -Fq "luci.git;\${IMMORTALWRT_BRANCH}" scripts/build.sh
grep -Fq "IMMORTALWRT_BRANCH=\"openwrt-\$SERIES\"" scripts/build.sh
grep -Fq 'https://github.com/Openwrt-Passwall/openwrt-passwall2.git' scripts/build.sh
grep -Fq 'https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git' scripts/build.sh
grep -Fq 'LEGACY_PASSWALL_CLEANUP=' scripts/build.sh
# shellcheck disable=SC2016 # Match literal shell source without expanding build variables.
grep -Fq 'install -m 0755 "$LEGACY_PASSWALL_CLEANUP"' scripts/build.sh
grep -Fq "rm -f /etc/apk/keys/openwrt-passwall-build.pem" files/etc/uci-defaults/99-alexwrt-clean-legacy-passwall-repo
grep -Fq 'distfeeds="/etc/apk/repositories.d/distfeeds.list"' files/etc/uci-defaults/99-alexwrt-clean-legacy-passwall-repo
# shellcheck disable=SC2016 # Match literal dollar anchor in the cleanup script.
grep -Fq '/passwall_packages/packages\.adb$' files/etc/uci-defaults/99-alexwrt-clean-legacy-passwall-repo
grep -Fq 'openwrt-passwall-build' files/etc/uci-defaults/99-alexwrt-clean-legacy-passwall-repo
# Keep custom source feeds out of official OpenWrt distfeeds; verify the same-build local bundle.
# shellcheck disable=SC2016 # Match literal shell source without expanding build variables.
grep -Fq '"$SRC/scripts/config" --disable FEED_passwall2 --disable FEED_passwall_packages' scripts/build.sh
grep -Fq 'APK_OFFICIAL_REPOSITORY_INDEXES=verified' scripts/build.sh
grep -Fq 'APK_LOCAL_PASSWALL_REPOSITORY_BUNDLE=verified-and-signed-by-AlexWrt-build-key' scripts/build.sh
grep -Fq 'Required same-build PassWall feed index is missing' scripts/build.sh
grep -Fq 'for feed in packages luci passwall2 passwall_packages; do' scripts/build.sh
grep -Fq 'luci-app-passwall-*.apk' scripts/build.sh
grep -Fq 'luci-app-passwall2-*.apk' scripts/build.sh
grep -Fq 'PassWall repository archive is missing its' scripts/build.sh
grep -Fq 'Custom PassWall source feeds leaked into official OpenWrt distfeeds.list.' scripts/build.sh
if grep -Eq 'sourceforge.net/project/openwrt-passwall-build|openwrt-passwall-build.pem|PASSWALL_APK_KEY' scripts/build.sh README.md .github/workflows/*.yml; then
  echo "Third-party PassWall APK feed/key must not be required by firmware package updates." >&2
  exit 2
fi
# Prevent expired rust-lang CI LLVM artifacts from breaking Rust host builds.
grep -Fq 'RUST_MAKEFILE="feeds/packages/lang/rust/Makefile"' scripts/build.sh
grep -Fq -- '--set=llvm.download-ci-llvm=true' scripts/build.sh
grep -Fq -- '--set=llvm.download-ci-llvm=false' scripts/build.sh
grep -Fq "Rust CI LLVM download must remain disabled" scripts/build.sh
grep -Fq 'alexwrt-audit-only' .github/workflows/build.yml
grep -Fq 'alexwrt-x86_64-build-v3' .github/workflows/build.yml
grep -Fq 'cancel-in-progress: false' .github/workflows/build.yml
grep -Fq 'contents: read' .github/workflows/build.yml
grep -Fq 'contents: write' .github/workflows/build.yml
grep -Fq 'actions: read' .github/workflows/publish.yml
grep -Fq 'actions/checkout@v7' .github/workflows/publish.yml
# shellcheck disable=SC2016 # Match the literal expression in the workflow source.
grep -Fq -- '--repo "$GITHUB_REPOSITORY"' .github/workflows/publish.yml
grep -Fq 'line-length: disable' .yamllint
grep -Fq 'yamllint -c .yamllint' .github/workflows/build.yml

# Only the selected PassWall package directories may be installed.
grep -Fq './scripts/feeds install -p passwall_packages' scripts/build.sh
if grep -Fq './scripts/feeds install -p passwall_packages -a' scripts/build.sh; then
  echo "Installing every PassWall package is forbidden; install only required package directories." >&2
  exit 2
fi
grep -Fq 'chinadns-ng dns2socks geoview ipt2socks microsocks' scripts/build.sh
grep -Fq 'shadowsocks-rust shadowsocksr-libev simple-obfs sing-box smartdns' scripts/build.sh
grep -Fq 'tcping v2ray-geodata v2ray-plugin xray-core' scripts/build.sh
grep -Fq "repository_paths+=(\"\$OUT/packages\")" scripts/build.sh
grep -Fq "cp -aL \"\$OUT/packages\" \"\$REPOSITORY_STAGE/target-packages\"" scripts/build.sh
grep -Fq "versioned_image=\"\$OUT/openwrt-\$OPENWRT_VERSION-" scripts/build.sh
grep -Fq "FIRMWARE_ASSET_NAMING=version-prefixed-release-assets" scripts/build.sh
grep -Fq "! -name 'openwrt-x86-64-generic-*.img.gz'" scripts/build.sh
grep -Fq "find \"\$OUT\" -mindepth 1 -maxdepth 1 -type f" scripts/build.sh
grep -Fq "bios_images=(\"\$OUT\"/*-combined.img.gz)" scripts/build.sh
grep -Fq "efi_images=(\"\$OUT\"/*-combined-efi.img.gz)" scripts/build.sh
grep -Fq "*-combined-efi.qcow2" .github/workflows/publish.yml

# Required x86_64, LuCI, language, Argon, TTYD and PassWall2 feature selection.
for option in \
  CONFIG_TARGET_x86=y \
  CONFIG_TARGET_x86_64=y \
  CONFIG_TARGET_x86_64_DEVICE_generic=y \
  CONFIG_PACKAGE_luci=y \
  CONFIG_PACKAGE_luci-light=y \
  CONFIG_PACKAGE_luci-base=y \
  CONFIG_PACKAGE_luci-mod-admin-full=y \
  CONFIG_PACKAGE_uhttpd=y \
  CONFIG_PACKAGE_uhttpd-mod-ubus=y \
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
  CONFIG_DOWNLOAD_CHECK_CERTIFICATE=y; do
  grep -Fqx "$option" config/x86_64.config || {
    echo "Missing required config option: $option" >&2
    exit 3
  }
done

# The build guarantees signed repository indexes; it does not configure
# individual APK-file signatures or firmware .ucert signing.
if grep -Eq '^CONFIG_SIGN_EACH_PACKAGE=|^CONFIG_SIGN_FIRMWARE=' config/x86_64.config; then
  echo "Unsupported signing Kconfig option found for the selected stable source." >&2
  exit 3
fi
grep -Fq "test -n \"\$APK_TOOL_VERSION\"" scripts/build.sh
grep -Fq 'APK_TOOL_VERSION=%s' scripts/build.sh
grep -Fq 'APK_PUBLIC_KEY_EMBEDDED_IN_ROOTFS=verified' scripts/build.sh
grep -Fq 'embedded_key=' scripts/build.sh
grep -Fq 'APK_PACKAGE_FILE_SIGNATURES=not-individually-signed' scripts/build.sh
grep -Fq 'APK_PACKAGE_INTEGRITY=covered-by-signed-index-checksums' scripts/build.sh
grep -Fq 'APK_REPOSITORY_INDEX_SIGNATURES=verified' scripts/build.sh
grep -Fq 'FIRMWARE_UCERT_SIGNATURES=verified' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq 'make tools/install -j2 V=s' scripts/build.sh
grep -Fq 'make package/system/usign/host/compile -j2 V=s' scripts/build.sh
grep -Fq 'make package/system/ucert/host/compile -j2 V=s' scripts/build.sh
grep -Fq "test -x \"\$SRC/staging_dir/host/bin/usign\"" scripts/build.sh
grep -Fq "test -x \"\$SRC/staging_dir/host/bin/ucert\"" scripts/build.sh
grep -Fq "export PATH=\"\$SRC/staging_dir/host/bin:\$PATH\"" scripts/build.sh
grep -Fq 'make package/feeds/packages/smartdns/download -j1 V=s' scripts/build.sh
grep -Fq 'smartdns_download_ok' scripts/build.sh
# shellcheck disable=SC2016 # Match the literal shell source; do not expand JOBS here.
grep -Fq 'make download -j"$JOBS" V=s' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq '"$USIGN_TOOL" -G -s "$SRC/key-build" -p "$SRC/key-build.pub"' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq '"$UCERT_TOOL" -I -c "$SRC/key-build.ucert"' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq '"$UCERT_TOOL" -V -c "$SRC/key-build.ucert" -p "$SRC/key-build.pub"' scripts/build.sh
if ! awk '
  /make download -j"\$JOBS"/ {download=NR}
  /make tools\/install -j2 V=s/ {tools=NR}
  /make package\/system\/usign\/host\/compile -j2 V=s/ {usign=NR}
  /make package\/system\/ucert\/host\/compile -j2 V=s/ {ucert=NR}
  /"\$USIGN_TOOL" -G -s "\$SRC\/key-build"/ {key=NR}
  /"\$UCERT_TOOL" -I -c "\$SRC\/key-build.ucert"/ {cert=NR}
  /make -j"\$JOBS" V=s/ {build=NR}
  END {if (!(download && tools > download && usign > tools && ucert > usign && key > ucert && cert > key && build > cert)) exit 1}
' scripts/build.sh; then
  echo "Firmware signing keys and certificate must be initialized before parallel image compilation." >&2
  exit 3
fi
grep -Fq 'FIRMWARE_UCERT_TRUST_KEY_INSTALLED=/etc/opkg/keys/' scripts/build.sh
grep -Fq "git apply --check \"\$FIRMWARE_KEY_PATCH\"" scripts/build.sh
grep -Fq 'ROOTFS_FIRMWARE_KEY=' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq 'FWTOOL_TOOL="$SRC/staging_dir/host/bin/fwtool"' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
# fwtool extracts one trailer type per invocation; remove signature and metadata separately.
# shellcheck disable=SC2016 # Match literal source text without expanding build variables.
grep -Fq '"$FWTOOL_TOOL" -q -s "$signature_file" -t "$unsigned_image"' scripts/build.sh
# shellcheck disable=SC2016 # Match literal source text without expanding build variables.
grep -Fq '"$UCERT_TOOL" -V -m - -c "$signature_file" -p "$SRC/key-build.pub" < "$unsigned_image"' scripts/build.sh
# shellcheck disable=SC2016 # Match literal source text without expanding build variables.
grep -Fq '"$FWTOOL_TOOL" -q -s /dev/null -t "$tmp_fw"' scripts/build.sh
# shellcheck disable=SC2016 # Match literal source text without expanding build variables.
grep -Fq 'metadata_result="$("$FWTOOL_TOOL" -i /dev/null -t "$tmp_fw" 2>&1)"' scripts/build.sh
grep -Fq 'Data not found' scripts/build.sh
grep -Fq 'Failed to strip fwtool metadata' scripts/build.sh
grep -Fq 'trap on_error ERR' scripts/build.sh
test "$(grep -c '^on_error()' scripts/build.sh)" -eq 1
# shellcheck disable=SC2016 # Match literal source text without expanding build variables.
grep -Fq 'gzip -dc "$tmp_fw" > "$tmp_img"' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq '"$UCERT_TOOL" -V -m - -c "$signature_file" -p "$SRC/key-build.pub"' scripts/build.sh
grep -Fq 'FIRMWARE_UCERT_SIGNATURES=verified' .github/workflows/publish.yml
grep -Fq 'etc/opkg/keys' patches/0001-base-files-install-usign-key-for-apk-image-verification.patch
grep -Fq 'define Build/Configure' patches/0001-base-files-install-usign-key-for-apk-image-verification.patch
if grep -Fqx 'CONFIG_BUILDBOT=y' config/x86_64.config; then
  echo 'BUILDBOT must remain disabled for local APK public-key embedding.' >&2
  exit 3
fi
if grep -Fq -- '--usermode' scripts/build.sh; then
  echo "The selected APK tool does not support --usermode; verification must not pass this unsupported option." >&2
  exit 3
fi
# shellcheck disable=SC2016 # Match literal shell source; variables must not expand in this audit pattern.
if ! awk 'index($0, "sudo \"\$APK_TOOL\" --arch x86_64 --root \"\$VERIFY_ROOT\" --no-logfile") {calls++} index($0, "--repositories-file \"\$REPOSITORIES_FILE\" update") {updated=1} END {if (calls != 2 || !updated) exit 1}' scripts/build.sh; then
  echo "Both APK database initialization and repository update must use the isolated verification root." >&2
  exit 3
fi
grep -Fq 'add --initdb --no-network --no-scripts --virtual alexwrt-apk-index-verification' scripts/build.sh
# shellcheck disable=SC2016 # Match literal shell source without expanding build variables.
grep -Fq 'cp -a "$ROOTFS_DIR/etc/apk/keys/." "$VERIFY_ROOT/etc/apk/keys/"' scripts/build.sh
grep -Fq "printf 'ndx file://%s/packages.adb\\n' \"\$repository_dir\"" scripts/build.sh
grep -Fq 'add --initdb --no-network --no-scripts --virtual alexwrt-apk-index-verification' scripts/build.sh
grep -Fq "test -s \"\$VERIFY_ROOT/lib/apk/db/installed\"" scripts/build.sh
grep -Fq 'trap cleanup_apk_verification EXIT' scripts/build.sh
grep -Fq "sudo rm -rf -- \"\$VERIFY_ROOT\"" scripts/build.sh
grep -Fq -- "--repositories-file \"\$REPOSITORIES_FILE\" update" scripts/build.sh
if grep -Fq 'ROOTFS_APK_DB=' scripts/build.sh; then
  echo "Synthetic APK verification must initialize its own database, not copy a target database." >&2
  exit 3
fi
if ! awk 'index($0, "add --initdb --no-network --no-scripts --virtual alexwrt-apk-index-verification") {initialized=1} index($0, "--repositories-file") {if (!initialized) exit 1; verified=1} END {if (!initialized || !verified) exit 1}' scripts/build.sh; then
  echo "APK verification must initialize the database before updating signed indexes." >&2
  exit 3
fi
grep -Fq "files_tmp=\"\$ROOT/build-metadata/release-FILES.txt.tmp\"" scripts/build.sh
grep -Fq "sums_tmp=\"\$ROOT/build-metadata/release-SHA256SUMS.tmp\"" scripts/build.sh
grep -Fq 'find . -maxdepth 1 -type f ! -iname SHA256SUMS -print0' scripts/build.sh
grep -Fq "printf 'FILES.txt" scripts/build.sh
grep -Fq 'find . -maxdepth 1 -type f ! -name FILES.txt -printf' scripts/build.sh
grep -Fq 'grep -Fqx "FILES.txt" FILES.txt' .github/workflows/publish.yml
grep -Fq "! -name '*.ucert'" scripts/build.sh
grep -Fq 'No standalone certificate/public-key assets are allowed in Release.' .github/workflows/build.yml
grep -Fq 'No standalone certificate/public-key assets are allowed in Release.' .github/workflows/publish.yml
grep -Fq 'find build-metadata/release -maxdepth 1 -type f -print0 | sort -z' .github/workflows/build.yml
# shellcheck disable=SC2016 # Match literal workflow shell syntax; do not expand $file.
grep -Fq 'files+=("$file")' .github/workflows/publish.yml
grep -Fq 'GitHub Release 和构建附件不单独提供' README.md
if grep -Eq 'AlexWrt-(APK|Firmware)-.*public-key|AlexWrt-.*\.ucert' .github/workflows/build.yml .github/workflows/publish.yml; then
  echo "A standalone signing-key or ucert filename is still referenced by a Release workflow." >&2
  exit 3
fi
grep -Fq 'grep -Fqx "build-info.txt" FILES.txt' .github/workflows/publish.yml
grep -Fq 'sha256sum --check SHA256SUMS' scripts/build.sh
grep -Fq "! -iname 'sha256sums'" scripts/build.sh
grep -Fq 'Duplicate case-insensitive SHA256SUMS manifest detected' scripts/build.sh
grep -Fq 'sha256sum --check SHA256SUMS' .github/workflows/publish.yml
grep -Fq 'FIRMWARE_ASSET_NAMING=version-prefixed-release-assets' .github/workflows/publish.yml
grep -Fq "openwrt-\$VERSION-*-combined.img.gz" .github/workflows/publish.yml
grep -Fq "openwrt-\$VERSION-*-combined-efi.img.gz" .github/workflows/publish.yml
grep -Fq "openwrt-\$VERSION-*-combined.qcow2" .github/workflows/publish.yml
grep -Fq "openwrt-\$VERSION-*-combined-efi.qcow2" .github/workflows/publish.yml
grep -Fq "openwrt-\$VERSION-*-combined-sysupgrade.img.gz" .github/workflows/publish.yml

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
sh -n files/etc/uci-defaults/99-alexwrt-clean-legacy-passwall-repo
git diff --check

echo "AlexWrt repository preflight audit passed."
 files/etc/uci-defaults/99-alexwrt-clean-legacy-passwall-repo
grep -Fq 'openwrt-passwall-build' files/etc/uci-defaults/99-alexwrt-clean-legacy-passwall-repo
# Keep custom source feeds out of official OpenWrt distfeeds; verify the same-build local bundle.
# shellcheck disable=SC2016 # Match literal shell source without expanding build variables.
grep -Fq '"$SRC/scripts/config" --disable FEED_passwall2 --disable FEED_passwall_packages' scripts/build.sh
grep -Fq 'APK_OFFICIAL_REPOSITORY_INDEXES=verified' scripts/build.sh
grep -Fq 'APK_LOCAL_PASSWALL_REPOSITORY_BUNDLE=verified-and-signed-by-AlexWrt-build-key' scripts/build.sh
grep -Fq 'Required same-build PassWall feed index is missing' scripts/build.sh
grep -Fq 'for feed in packages luci passwall2 passwall_packages; do' scripts/build.sh
grep -Fq 'luci-app-passwall-*.apk' scripts/build.sh
grep -Fq 'luci-app-passwall2-*.apk' scripts/build.sh
grep -Fq 'PassWall repository archive is missing its' scripts/build.sh
grep -Fq 'Custom PassWall source feeds leaked into official OpenWrt distfeeds.list.' scripts/build.sh
if grep -Eq 'sourceforge.net/project/openwrt-passwall-build|openwrt-passwall-build.pem|PASSWALL_APK_KEY' scripts/build.sh README.md .github/workflows/*.yml; then
  echo "Third-party PassWall APK feed/key must not be required by firmware package updates." >&2
  exit 2
fi
# Prevent expired rust-lang CI LLVM artifacts from breaking Rust host builds.
grep -Fq 'RUST_MAKEFILE="feeds/packages/lang/rust/Makefile"' scripts/build.sh
grep -Fq -- '--set=llvm.download-ci-llvm=true' scripts/build.sh
grep -Fq -- '--set=llvm.download-ci-llvm=false' scripts/build.sh
grep -Fq "Rust CI LLVM download must remain disabled" scripts/build.sh
grep -Fq 'alexwrt-audit-only' .github/workflows/build.yml
grep -Fq 'alexwrt-x86_64-build-v3' .github/workflows/build.yml
grep -Fq 'cancel-in-progress: false' .github/workflows/build.yml
grep -Fq 'contents: read' .github/workflows/build.yml
grep -Fq 'contents: write' .github/workflows/build.yml
grep -Fq 'actions: read' .github/workflows/publish.yml
grep -Fq 'actions/checkout@v7' .github/workflows/publish.yml
# shellcheck disable=SC2016 # Match the literal expression in the workflow source.
grep -Fq -- '--repo "$GITHUB_REPOSITORY"' .github/workflows/publish.yml
grep -Fq 'line-length: disable' .yamllint
grep -Fq 'yamllint -c .yamllint' .github/workflows/build.yml

# Only the selected PassWall package directories may be installed.
grep -Fq './scripts/feeds install -p passwall_packages' scripts/build.sh
if grep -Fq './scripts/feeds install -p passwall_packages -a' scripts/build.sh; then
  echo "Installing every PassWall package is forbidden; install only required package directories." >&2
  exit 2
fi
grep -Fq 'chinadns-ng dns2socks geoview ipt2socks microsocks' scripts/build.sh
grep -Fq 'shadowsocks-rust shadowsocksr-libev simple-obfs sing-box smartdns' scripts/build.sh
grep -Fq 'tcping v2ray-geodata v2ray-plugin xray-core' scripts/build.sh
grep -Fq "repository_paths+=(\"\$OUT/packages\")" scripts/build.sh
grep -Fq "cp -aL \"\$OUT/packages\" \"\$REPOSITORY_STAGE/target-packages\"" scripts/build.sh
grep -Fq "versioned_image=\"\$OUT/openwrt-\$OPENWRT_VERSION-" scripts/build.sh
grep -Fq "FIRMWARE_ASSET_NAMING=version-prefixed-release-assets" scripts/build.sh
grep -Fq "! -name 'openwrt-x86-64-generic-*.img.gz'" scripts/build.sh
grep -Fq "find \"\$OUT\" -mindepth 1 -maxdepth 1 -type f" scripts/build.sh
grep -Fq "bios_images=(\"\$OUT\"/*-combined.img.gz)" scripts/build.sh
grep -Fq "efi_images=(\"\$OUT\"/*-combined-efi.img.gz)" scripts/build.sh
grep -Fq "*-combined-efi.qcow2" .github/workflows/publish.yml

# Required x86_64, LuCI, language, Argon, TTYD and PassWall2 feature selection.
for option in \
  CONFIG_TARGET_x86=y \
  CONFIG_TARGET_x86_64=y \
  CONFIG_TARGET_x86_64_DEVICE_generic=y \
  CONFIG_PACKAGE_luci=y \
  CONFIG_PACKAGE_luci-light=y \
  CONFIG_PACKAGE_luci-base=y \
  CONFIG_PACKAGE_luci-mod-admin-full=y \
  CONFIG_PACKAGE_uhttpd=y \
  CONFIG_PACKAGE_uhttpd-mod-ubus=y \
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
  CONFIG_DOWNLOAD_CHECK_CERTIFICATE=y; do
  grep -Fqx "$option" config/x86_64.config || {
    echo "Missing required config option: $option" >&2
    exit 3
  }
done

# The build guarantees signed repository indexes; it does not configure
# individual APK-file signatures or firmware .ucert signing.
if grep -Eq '^CONFIG_SIGN_EACH_PACKAGE=|^CONFIG_SIGN_FIRMWARE=' config/x86_64.config; then
  echo "Unsupported signing Kconfig option found for the selected stable source." >&2
  exit 3
fi
grep -Fq "test -n \"\$APK_TOOL_VERSION\"" scripts/build.sh
grep -Fq 'APK_TOOL_VERSION=%s' scripts/build.sh
grep -Fq 'APK_PUBLIC_KEY_EMBEDDED_IN_ROOTFS=verified' scripts/build.sh
grep -Fq 'embedded_key=' scripts/build.sh
grep -Fq 'APK_PACKAGE_FILE_SIGNATURES=not-individually-signed' scripts/build.sh
grep -Fq 'APK_PACKAGE_INTEGRITY=covered-by-signed-index-checksums' scripts/build.sh
grep -Fq 'APK_REPOSITORY_INDEX_SIGNATURES=verified' scripts/build.sh
grep -Fq 'FIRMWARE_UCERT_SIGNATURES=verified' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq 'make tools/install -j2 V=s' scripts/build.sh
grep -Fq 'make package/system/usign/host/compile -j2 V=s' scripts/build.sh
grep -Fq 'make package/system/ucert/host/compile -j2 V=s' scripts/build.sh
grep -Fq "test -x \"\$SRC/staging_dir/host/bin/usign\"" scripts/build.sh
grep -Fq "test -x \"\$SRC/staging_dir/host/bin/ucert\"" scripts/build.sh
grep -Fq "export PATH=\"\$SRC/staging_dir/host/bin:\$PATH\"" scripts/build.sh
grep -Fq 'make package/feeds/packages/smartdns/download -j1 V=s' scripts/build.sh
grep -Fq 'smartdns_download_ok' scripts/build.sh
# shellcheck disable=SC2016 # Match the literal shell source; do not expand JOBS here.
grep -Fq 'make download -j"$JOBS" V=s' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq '"$USIGN_TOOL" -G -s "$SRC/key-build" -p "$SRC/key-build.pub"' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq '"$UCERT_TOOL" -I -c "$SRC/key-build.ucert"' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq '"$UCERT_TOOL" -V -c "$SRC/key-build.ucert" -p "$SRC/key-build.pub"' scripts/build.sh
if ! awk '
  /make download -j"\$JOBS"/ {download=NR}
  /make tools\/install -j2 V=s/ {tools=NR}
  /make package\/system\/usign\/host\/compile -j2 V=s/ {usign=NR}
  /make package\/system\/ucert\/host\/compile -j2 V=s/ {ucert=NR}
  /"\$USIGN_TOOL" -G -s "\$SRC\/key-build"/ {key=NR}
  /"\$UCERT_TOOL" -I -c "\$SRC\/key-build.ucert"/ {cert=NR}
  /make -j"\$JOBS" V=s/ {build=NR}
  END {if (!(download && tools > download && usign > tools && ucert > usign && key > ucert && cert > key && build > cert)) exit 1}
' scripts/build.sh; then
  echo "Firmware signing keys and certificate must be initialized before parallel image compilation." >&2
  exit 3
fi
grep -Fq 'FIRMWARE_UCERT_TRUST_KEY_INSTALLED=/etc/opkg/keys/' scripts/build.sh
grep -Fq "git apply --check \"\$FIRMWARE_KEY_PATCH\"" scripts/build.sh
grep -Fq 'ROOTFS_FIRMWARE_KEY=' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq 'FWTOOL_TOOL="$SRC/staging_dir/host/bin/fwtool"' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
# fwtool extracts one trailer type per invocation; remove signature and metadata separately.
# shellcheck disable=SC2016 # Match literal source text without expanding build variables.
grep -Fq '"$FWTOOL_TOOL" -q -s "$signature_file" -t "$unsigned_image"' scripts/build.sh
# shellcheck disable=SC2016 # Match literal source text without expanding build variables.
grep -Fq '"$UCERT_TOOL" -V -m - -c "$signature_file" -p "$SRC/key-build.pub" < "$unsigned_image"' scripts/build.sh
# shellcheck disable=SC2016 # Match literal source text without expanding build variables.
grep -Fq '"$FWTOOL_TOOL" -q -s /dev/null -t "$tmp_fw"' scripts/build.sh
# shellcheck disable=SC2016 # Match literal source text without expanding build variables.
grep -Fq 'metadata_result="$("$FWTOOL_TOOL" -i /dev/null -t "$tmp_fw" 2>&1)"' scripts/build.sh
grep -Fq 'Data not found' scripts/build.sh
grep -Fq 'Failed to strip fwtool metadata' scripts/build.sh
grep -Fq 'trap on_error ERR' scripts/build.sh
test "$(grep -c '^on_error()' scripts/build.sh)" -eq 1
# shellcheck disable=SC2016 # Match literal source text without expanding build variables.
grep -Fq 'gzip -dc "$tmp_fw" > "$tmp_img"' scripts/build.sh
# shellcheck disable=SC2016 # This grep intentionally matches literal source text.
grep -Fq '"$UCERT_TOOL" -V -m - -c "$signature_file" -p "$SRC/key-build.pub"' scripts/build.sh
grep -Fq 'FIRMWARE_UCERT_SIGNATURES=verified' .github/workflows/publish.yml
grep -Fq 'etc/opkg/keys' patches/0001-base-files-install-usign-key-for-apk-image-verification.patch
grep -Fq 'define Build/Configure' patches/0001-base-files-install-usign-key-for-apk-image-verification.patch
if grep -Fqx 'CONFIG_BUILDBOT=y' config/x86_64.config; then
  echo 'BUILDBOT must remain disabled for local APK public-key embedding.' >&2
  exit 3
fi
if grep -Fq -- '--usermode' scripts/build.sh; then
  echo "The selected APK tool does not support --usermode; verification must not pass this unsupported option." >&2
  exit 3
fi
# shellcheck disable=SC2016 # Match literal shell source; variables must not expand in this audit pattern.
if ! awk 'index($0, "sudo \"\$APK_TOOL\" --arch x86_64 --root \"\$VERIFY_ROOT\" --no-logfile") {calls++} index($0, "--repositories-file \"\$REPOSITORIES_FILE\" update") {updated=1} END {if (calls != 2 || !updated) exit 1}' scripts/build.sh; then
  echo "Both APK database initialization and repository update must use the isolated verification root." >&2
  exit 3
fi
grep -Fq 'add --initdb --no-network --no-scripts --virtual alexwrt-apk-index-verification' scripts/build.sh
# shellcheck disable=SC2016 # Match literal shell source without expanding build variables.
grep -Fq 'cp -a "$ROOTFS_DIR/etc/apk/keys/." "$VERIFY_ROOT/etc/apk/keys/"' scripts/build.sh
grep -Fq "printf 'ndx file://%s/packages.adb\\n' \"\$repository_dir\"" scripts/build.sh
grep -Fq 'add --initdb --no-network --no-scripts --virtual alexwrt-apk-index-verification' scripts/build.sh
grep -Fq "test -s \"\$VERIFY_ROOT/lib/apk/db/installed\"" scripts/build.sh
grep -Fq 'trap cleanup_apk_verification EXIT' scripts/build.sh
grep -Fq "sudo rm -rf -- \"\$VERIFY_ROOT\"" scripts/build.sh
grep -Fq -- "--repositories-file \"\$REPOSITORIES_FILE\" update" scripts/build.sh
if grep -Fq 'ROOTFS_APK_DB=' scripts/build.sh; then
  echo "Synthetic APK verification must initialize its own database, not copy a target database." >&2
  exit 3
fi
if ! awk 'index($0, "add --initdb --no-network --no-scripts --virtual alexwrt-apk-index-verification") {initialized=1} index($0, "--repositories-file") {if (!initialized) exit 1; verified=1} END {if (!initialized || !verified) exit 1}' scripts/build.sh; then
  echo "APK verification must initialize the database before updating signed indexes." >&2
  exit 3
fi
grep -Fq "files_tmp=\"\$ROOT/build-metadata/release-FILES.txt.tmp\"" scripts/build.sh
grep -Fq "sums_tmp=\"\$ROOT/build-metadata/release-SHA256SUMS.tmp\"" scripts/build.sh
grep -Fq 'find . -maxdepth 1 -type f ! -iname SHA256SUMS -print0' scripts/build.sh
grep -Fq "printf 'FILES.txt" scripts/build.sh
grep -Fq 'find . -maxdepth 1 -type f ! -name FILES.txt -printf' scripts/build.sh
grep -Fq 'grep -Fqx "FILES.txt" FILES.txt' .github/workflows/publish.yml
grep -Fq "! -name '*.ucert'" scripts/build.sh
grep -Fq 'No standalone certificate/public-key assets are allowed in Release.' .github/workflows/build.yml
grep -Fq 'No standalone certificate/public-key assets are allowed in Release.' .github/workflows/publish.yml
grep -Fq 'find build-metadata/release -maxdepth 1 -type f -print0 | sort -z' .github/workflows/build.yml
# shellcheck disable=SC2016 # Match literal workflow shell syntax; do not expand $file.
grep -Fq 'files+=("$file")' .github/workflows/publish.yml
grep -Fq 'GitHub Release 和构建附件不单独提供' README.md
if grep -Eq 'AlexWrt-(APK|Firmware)-.*public-key|AlexWrt-.*\.ucert' .github/workflows/build.yml .github/workflows/publish.yml; then
  echo "A standalone signing-key or ucert filename is still referenced by a Release workflow." >&2
  exit 3
fi
grep -Fq 'grep -Fqx "build-info.txt" FILES.txt' .github/workflows/publish.yml
grep -Fq 'sha256sum --check SHA256SUMS' scripts/build.sh
grep -Fq "! -iname 'sha256sums'" scripts/build.sh
grep -Fq 'Duplicate case-insensitive SHA256SUMS manifest detected' scripts/build.sh
grep -Fq 'sha256sum --check SHA256SUMS' .github/workflows/publish.yml
grep -Fq 'FIRMWARE_ASSET_NAMING=version-prefixed-release-assets' .github/workflows/publish.yml
grep -Fq "openwrt-\$VERSION-*-combined.img.gz" .github/workflows/publish.yml
grep -Fq "openwrt-\$VERSION-*-combined-efi.img.gz" .github/workflows/publish.yml
grep -Fq "openwrt-\$VERSION-*-combined.qcow2" .github/workflows/publish.yml
grep -Fq "openwrt-\$VERSION-*-combined-efi.qcow2" .github/workflows/publish.yml
grep -Fq "openwrt-\$VERSION-*-combined-sysupgrade.img.gz" .github/workflows/publish.yml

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
sh -n files/etc/uci-defaults/99-alexwrt-clean-legacy-passwall-repo
git diff --check

echo "AlexWrt repository preflight audit passed."
