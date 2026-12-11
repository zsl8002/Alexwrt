#!/usr/bin/env bash
set -Eeuo pipefail

: "${OPENWRT_TAG:?OPENWRT_TAG is required}"
: "${OPENWRT_VERSION:?OPENWRT_VERSION is required}"

ROOT="${GITHUB_WORKSPACE:-$(pwd)}"
mkdir -p "$ROOT/build-metadata"
exec > >(tee -a "$ROOT/build-metadata/build.log") 2>&1

SRC="$ROOT/openwrt"
JOBS="${BUILD_JOBS:-$(nproc)}"
SERIES="${OPENWRT_VERSION%.*}"
IMMORTALWRT_BRANCH="openwrt-$SERIES"
SIGNING_PATCH="$ROOT/patches/0001-apk-sign-each-package.patch"
SIGNING_PATCH_SHA256="$(sha256sum "$SIGNING_PATCH" | awk '{print $1}')"

# Fetch the exact official stable tag and verify the detached checkout.
git clone --filter=blob:none --depth=1 --branch "$OPENWRT_TAG" https://github.com/openwrt/openwrt.git "$SRC"
cd "$SRC"
SOURCE_COMMIT="$(git rev-parse HEAD)"
test "$(git describe --tags --exact-match)" = "$OPENWRT_TAG"
test "$(git rev-parse "$OPENWRT_TAG^{commit}")" = "$SOURCE_COMMIT"

# OpenWrt 25.12.6 signs APK repository indexes but predates the Kconfig switch
# for individual APK signatures. Backport only the two upstream signing changes.
git apply --check "$SIGNING_PATCH"
git apply "$SIGNING_PATCH"
git diff --check
grep -Fq 'config SIGN_EACH_PACKAGE' config/Config-build.in
grep -Fq '$(if $(CONFIG_SIGN_EACH_PACKAGE),--sign $(BUILD_KEY_APK_SEC),)' include/package-pack.mk

# Use only the two matching ImmortalWrt feeds and the two PassWall feeds.
# Removing unused upstream feeds avoids stale routing/telephony/video index warnings.
cat > feeds.conf.default <<EOF
src-git packages https://github.com/immortalwrt/packages.git;${IMMORTALWRT_BRANCH}
src-git luci https://github.com/immortalwrt/luci.git;${IMMORTALWRT_BRANCH}
src-git passwall2 https://github.com/Openwrt-Passwall/openwrt-passwall2.git
src-git passwall_packages https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git
EOF
./scripts/feeds update -a

# Install the LuCI collection and only the required applications/themes.
./scripts/feeds install -p luci \
  luci luci-light luci-base luci-compat \
  luci-app-package-manager luci-app-firewall \
  luci-mod-admin-full luci-mod-network luci-mod-status luci-mod-system \
  luci-proto-ppp luci-proto-ipv6 luci-theme-bootstrap \
  luci-theme-argon luci-app-ttyd luci-app-passwall

# Install the required shared runtime packages, including PassWall2's HAProxy dependency.
./scripts/feeds install -p packages \
  ttyd coreutils coreutils-base64 coreutils-nohup coreutils-timeout \
  lyaml haproxy udns

./scripts/feeds install -p passwall2 luci-app-passwall2

# PassWall/PassWall2 feed package directories required by their selected defaults.
# Do not use install -a: that registers many unrelated proxies and build dependencies.
./scripts/feeds install -p passwall_packages \
  chinadns-ng dns2socks geoview ipt2socks microsocks \
  shadowsocks-rust shadowsocksr-libev simple-obfs sing-box smartdns \
  tcping v2ray-geodata v2ray-plugin xray-core

# Configure the target and explicitly select PassWall2's x86_64 core/features.
cp "$ROOT/config/x86_64.config" .config
printf '\nCONFIG_VERSION_NUMBER="%s"\n' "$OPENWRT_VERSION" >> .config
make defconfig

required=(
  'CONFIG_TARGET_x86=y'
  'CONFIG_TARGET_x86_64=y'
  'CONFIG_TARGET_x86_64_DEVICE_generic=y'
  'CONFIG_PACKAGE_luci=y'
  'CONFIG_LUCI_LANG_zh_Hans=y'
  'CONFIG_PACKAGE_luci-i18n-base-zh-cn=y'
  'CONFIG_PACKAGE_luci-i18n-passwall2-zh-cn=y'
  'CONFIG_PACKAGE_luci-i18n-passwall-zh-cn=m'
  'CONFIG_PACKAGE_luci-theme-argon=y'
  'CONFIG_PACKAGE_luci-i18n-argon-config-zh-cn=y'
  'CONFIG_PACKAGE_ttyd=y'
  'CONFIG_PACKAGE_luci-app-ttyd=y'
  'CONFIG_PACKAGE_luci-app-passwall2=y'
  'CONFIG_PACKAGE_luci-app-passwall2_Basic_Core_All=y'
  'CONFIG_PACKAGE_luci-app-passwall2_Nftables_Transparent_Proxy=y'
  'CONFIG_PACKAGE_luci-app-passwall2_INCLUDE_Haproxy=y'
  'CONFIG_PACKAGE_luci-app-passwall2_INCLUDE_Shadowsocks_Rust_Client=y'
  'CONFIG_PACKAGE_luci-app-passwall2_INCLUDE_ShadowsocksR_Libev_Client=y'
  'CONFIG_PACKAGE_luci-app-passwall2_INCLUDE_Simple_Obfs=y'
  'CONFIG_PACKAGE_luci-app-passwall2_INCLUDE_V2ray_Plugin=y'
  'CONFIG_PACKAGE_luci-app-passwall=m'
  'CONFIG_USE_APK=y'
  'CONFIG_SIGNED_PACKAGES=y'
  'CONFIG_SIGN_EACH_PACKAGE=y'
  'CONFIG_SIGNATURE_CHECK=y'
  'CONFIG_DOWNLOAD_CHECK_CERTIFICATE=y'
)
for option in "${required[@]}"; do
  grep -Fqx "$option" .config || {
    echo "Required Kconfig option missing after make defconfig: $option" >&2
    exit 20
  }
done

{
  echo "OPENWRT_TAG=$OPENWRT_TAG"
  echo "OPENWRT_VERSION=$OPENWRT_VERSION"
  echo "OPENWRT_SOURCE_COMMIT=$SOURCE_COMMIT"
  echo "IMMORTALWRT_BRANCH=$IMMORTALWRT_BRANCH"
  echo "APK_SIGNING_BACKPORT_PATCH_SHA256=$SIGNING_PATCH_SHA256"
  echo "BUILD_UTC=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo
  echo "[feeds]"
  for feed in packages luci passwall2 passwall_packages; do
    if [ -d "feeds/$feed/.git" ]; then
      printf '%s=%s\n' "$feed" "$(git -C "feeds/$feed" rev-parse HEAD)"
    fi
  done
  echo
  echo "[config-sha256]"
  sha256sum .config
} > "$ROOT/build-metadata/build-info.txt"

make download -j"$JOBS"
make -j"$JOBS" V=s

# Verify every generated APK package and every local repository index against
# the same public key that OpenWrt embeds in /etc/apk/keys/.
APK_TOOL="$SRC/staging_dir/host/bin/apk"
test -x "$APK_TOOL"
test -s "$SRC/private-key.pem"
test -s "$SRC/public-key.pem"
openssl pkey -pubin -in "$SRC/public-key.pem" -noout

VERIFY_KEYS="$ROOT/build-metadata/apk-keys"
VERIFY_ROOT="$ROOT/build-metadata/apk-verify-root"
REPOSITORIES_FILE="$ROOT/build-metadata/apk-repositories.txt"
mkdir -p "$VERIFY_KEYS" "$VERIFY_ROOT/etc/apk"
install -m 0644 "$SRC/public-key.pem" "$VERIFY_KEYS/public-key.pem"

APK_COUNT=0
while IFS= read -r -d '' package_file; do
  "$APK_TOOL" --keys-dir "$VERIFY_KEYS" verify "$package_file"
  APK_COUNT=$((APK_COUNT + 1))
done < <(find "$SRC/bin/packages/x86_64" -type f -name '*.apk' -print0)
if [ "$APK_COUNT" -eq 0 ]; then
  echo "No x86_64 APK packages were generated; cannot verify package signatures." >&2
  exit 22
fi

: > "$REPOSITORIES_FILE"
REPOSITORY_COUNT=0
while IFS= read -r repository_dir; do
  printf 'file://%s\n' "$repository_dir" >> "$REPOSITORIES_FILE"
  REPOSITORY_COUNT=$((REPOSITORY_COUNT + 1))
done < <(find "$SRC/bin/packages/x86_64" -type f -name packages.adb -printf '%h\n' | sort -u)
if [ "$REPOSITORY_COUNT" -eq 0 ]; then
  echo "No signed APK repository indexes were generated." >&2
  exit 23
fi
"$APK_TOOL" --root "$VERIFY_ROOT" --keys-dir "$VERIFY_KEYS" \
  --repositories-file "$REPOSITORIES_FILE" update

printf 'APK_PACKAGE_SIGNATURES=verified (%s packages)\n' "$APK_COUNT" >> "$ROOT/build-metadata/build-info.txt"
printf 'APK_REPOSITORY_INDEX_SIGNATURES=verified (%s indexes)\n' "$REPOSITORY_COUNT" >> "$ROOT/build-metadata/build-info.txt"
printf 'FIRMWARE_UCERT_SIGNATURES=not-enabled\n' >> "$ROOT/build-metadata/build-info.txt"
rm -rf "$VERIFY_ROOT" "$VERIFY_KEYS"
rm -f "$REPOSITORIES_FILE"

OUT="$SRC/bin/targets/x86/64"
test -d "$OUT"
shopt -s nullglob
images=("$OUT"/*-combined.img.gz "$OUT"/*-combined-efi.img.gz)
(("${#images[@]}" > 0)) || { echo "No x86 combined images were generated" >&2; exit 24; }

# Preserve official images; add versioned x86 sysupgrade copies and PVE QCOW2 disks.
for image in "${images[@]}"; do
  image_name="$(basename "$image")"
  [[ "$image_name" == *"$OPENWRT_VERSION"* ]] || {
    echo "Firmware image filename is missing full version $OPENWRT_VERSION: $image_name" >&2
    exit 25
  }
  base="${image%.img.gz}"
  cp -- "$image" "${base}-sysupgrade.img.gz"
  if [ -f "${image}.ucert" ]; then
    cp -- "${image}.ucert" "${base}-sysupgrade.img.gz.ucert"
  fi
  tmp_img="${base}.raw.tmp"
  gzip -dc -- "$image" > "$tmp_img"
  qemu-img convert -p -f raw -O qcow2 -o compat=1.1 "$tmp_img" "${base}.qcow2"
  rm -f -- "$tmp_img"
  qemu-img check "${base}.qcow2"
done

# Export the same-build APK repositories needed for optional PassWall installation.
optional_archive="$ROOT/build-metadata/AlexWrt-PassWall-APK-repositories-$OPENWRT_VERSION.tar.gz"
tar -czf "$optional_archive" -C "$SRC/bin/packages" x86_64
if tar -tzf "$optional_archive" | grep -E '(^|/)(private-key\.pem|key-build)$'; then
  echo "Private signing key leaked into optional package archive." >&2
  exit 26
fi
install -m 0644 "$SRC/public-key.pem" "$ROOT/build-metadata/AlexWrt-APK-public-key-$OPENWRT_VERSION.pem"

cp -a "$OUT" "$ROOT/build-metadata/firmware"
(
  cd "$ROOT/build-metadata/firmware"
  find . -maxdepth 1 -type f -printf '%f\n' | sort > FILES.txt
)
cp "$ROOT/build-metadata/build-info.txt" "$ROOT/build-metadata/firmware/"

mkdir -p "$ROOT/build-metadata/release"
cp -a "$ROOT/build-metadata/firmware/." "$ROOT/build-metadata/release/"
cp "$ROOT/build-metadata/build-info.txt" "$ROOT/build-metadata/release/"
cp "$ROOT/build-metadata/AlexWrt-APK-public-key-$OPENWRT_VERSION.pem" "$ROOT/build-metadata/release/"
cp "$optional_archive" "$ROOT/build-metadata/release/"

(
  cd "$ROOT/build-metadata/release"
  find . -maxdepth 1 -type f ! -name SHA256SUMS ! -name FILES.txt -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS.tmp
  mv SHA256SUMS.tmp SHA256SUMS
  sha256sum --check SHA256SUMS
)

echo "Build, APK signature verification and image post-processing completed for OpenWrt $OPENWRT_VERSION"
