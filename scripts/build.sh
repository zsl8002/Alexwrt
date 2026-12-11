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

git clone --filter=blob:none --depth=1 --branch "$OPENWRT_TAG" https://github.com/openwrt/openwrt.git "$SRC"
cd "$SRC"

git describe --tags --exact-match
SOURCE_COMMIT="$(git rev-parse HEAD)"
test "$(git describe --tags --exact-match)" = "$OPENWRT_TAG"

# Keep the official OpenWrt source, but use the matching ImmortalWrt package/LuCI branches.
sed -i -E "s#^src-git packages .*#src-git packages https://github.com/immortalwrt/packages.git;${IMMORTALWRT_BRANCH}#" feeds.conf.default
sed -i -E "s#^src-git luci .*#src-git luci https://github.com/immortalwrt/luci.git;${IMMORTALWRT_BRANCH}#" feeds.conf.default
cat >> feeds.conf.default <<'EOF'
src-git passwall2 https://github.com/Openwrt-Passwall/openwrt-passwall2.git
src-git passwall_packages https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git
EOF

# Only update feeds actually used by this image. Do not link every package from
# ImmortalWrt feeds: unrelated packages can introduce Kconfig recursive deps.
./scripts/feeds update packages luci passwall2 passwall_packages

# Install the LuCI collection and only its runtime/UI dependencies.
./scripts/feeds install -p luci \
  luci luci-light luci-base luci-compat \
  luci-app-package-manager luci-app-firewall \
  luci-mod-admin-full luci-mod-network luci-mod-status luci-mod-system \
  luci-proto-ppp luci-proto-ipv6 luci-theme-bootstrap \
  luci-theme-argon luci-app-ttyd luci-app-passwall

# Add only the packages needed by TTYD and PassWall dependency resolution.
./scripts/feeds install -p packages \
  ttyd coreutils coreutils-base64 coreutils-nohup coreutils-timeout lyaml

# PassWall2 application and its dedicated dependency feed.
./scripts/feeds install -p passwall2 luci-app-passwall2
./scripts/feeds install -p passwall_packages -a

# Preserve the selected official OpenWrt release version in metadata and filenames.
cp "$ROOT/config/x86_64.config" .config
printf '\nCONFIG_VERSION_NUMBER="%s"\n' "$OPENWRT_VERSION" >> .config
make defconfig

# Fail early if requested packages or Chinese language selection were dropped.
required=(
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

OUT="$SRC/bin/targets/x86/64"
test -d "$OUT"
shopt -s nullglob
images=("$OUT"/*-combined.img.gz "$OUT"/*-combined-efi.img.gz)
(("${#images[@]}" > 0)) || { echo "No x86 combined images were generated" >&2; exit 21; }

# Preserve official images; add versioned sysupgrade aliases and PVE QCOW2 disks.
for image in "${images[@]}"; do
  image_name="$(basename "$image")"
  [[ "$image_name" == *"$OPENWRT_VERSION"* ]] || {
    echo "Firmware image filename is missing full version $OPENWRT_VERSION: $image_name" >&2
    exit 23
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

# Include the optional PassWall package repository and the matching build-local APK public key.
if [ -d "$SRC/bin/packages/x86_64" ]; then
  tar -czf "$ROOT/build-metadata/AlexWrt-PassWall-optional-packages-$OPENWRT_VERSION.tar.gz" \
    -C "$SRC/bin/packages" x86_64
fi
if [ -s "$SRC/public-key.pem" ]; then
  openssl pkey -pubin -in "$SRC/public-key.pem" -noout
  install -m 0644 "$SRC/public-key.pem" "$ROOT/build-metadata/AlexWrt-APK-public-key-$OPENWRT_VERSION.pem"
else
  echo "OpenWrt APK public signing key was not generated" >&2
  exit 22
fi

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
optional_archive="$ROOT/build-metadata/AlexWrt-PassWall-optional-packages-$OPENWRT_VERSION.tar.gz"
if [ -f "$optional_archive" ]; then
  cp "$optional_archive" "$ROOT/build-metadata/release/"
fi
(
  cd "$ROOT/build-metadata/release"
  find . -maxdepth 1 -type f ! -name SHA256SUMS ! -name FILES.txt -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS.tmp
  mv SHA256SUMS.tmp SHA256SUMS
)

echo "Build and image post-processing completed for OpenWrt $OPENWRT_VERSION"
