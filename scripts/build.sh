#!/usr/bin/env bash
set -Eeuo pipefail

: "${OPENWRT_TAG:?OPENWRT_TAG is required}"
: "${OPENWRT_VERSION:?OPENWRT_VERSION is required}"

ROOT="${GITHUB_WORKSPACE:-$(pwd)}"
SRC="$ROOT/openwrt"
JOBS="${BUILD_JOBS:-$(nproc)}"
SERIES="${OPENWRT_VERSION%.*}"
IMMORTALWRT_BRANCH="openwrt-$SERIES"

git clone --filter=blob:none --depth=1 --branch "$OPENWRT_TAG" https://github.com/openwrt/openwrt.git "$SRC"
cd "$SRC"

git describe --tags --exact-match
SOURCE_COMMIT="$(git rev-parse HEAD)"
test "$(git describe --tags --exact-match)" = "$OPENWRT_TAG"

# Use the matching ImmortalWrt package and LuCI ecosystem for the same stable series.
sed -i -E "s#^src-git packages .*#src-git packages https://github.com/immortalwrt/packages.git^${IMMORTALWRT_BRANCH}#" feeds.conf.default
sed -i -E "s#^src-git luci .*#src-git luci https://github.com/immortalwrt/luci.git^${IMMORTALWRT_BRANCH}#" feeds.conf.default
cat >> feeds.conf.default <<'EOF'
src-git passwall2 https://github.com/Openwrt-Passwall/openwrt-passwall2.git
src-git passwall_packages https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git
EOF

./scripts/feeds update -a
./scripts/feeds install -a

# Keep the selected official OpenWrt release version in image metadata and filenames.
cp "$ROOT/config/x86_64.config" .config
printf '\nCONFIG_VERSION_NUMBER="%s"\n' "$OPENWRT_VERSION" >> .config
make defconfig

# Fail early if a requested package was silently dropped by Kconfig/feed resolution.
required=(
  'CONFIG_TARGET_x86_64=y'
  'CONFIG_TARGET_x86_64_DEVICE_generic=y'
  'CONFIG_PACKAGE_luci=y'
  'CONFIG_PACKAGE_luci-i18n-base-zh-cn=y'
  'CONFIG_PACKAGE_luci-i18n-passwall2-zh-cn=y'
  'CONFIG_PACKAGE_luci-i18n-passwall-zh-cn=m'
  'CONFIG_PACKAGE_luci-theme-argon=y'
  'CONFIG_PACKAGE_luci-i18n-argon-config-zh-cn=y'
  'CONFIG_PACKAGE_ttyd=y'
  'CONFIG_PACKAGE_luci-app-ttyd=y'
  'CONFIG_PACKAGE_luci-app-passwall2=y'
  'CONFIG_PACKAGE_luci-app-passwall=m'
  'CONFIG_SIGNED_PACKAGES=y'
  'CONFIG_SIGN_EACH_PACKAGE=y'
  'CONFIG_SIGNATURE_CHECK=y'
  'CONFIG_DOWNLOAD_CHECK_CERTIFICATE=y'
  'CONFIG_USE_APK=y'
)
for option in "${required[@]}"; do
  grep -Fqx "$option" .config || {
    echo "Required Kconfig option missing after make defconfig: $option" >&2
    exit 20
  }
done

mkdir -p "$ROOT/build-metadata"
{
  echo "OPENWRT_TAG=$OPENWRT_TAG"
  echo "OPENWRT_VERSION=$OPENWRT_VERSION"
  echo "OPENWRT_SOURCE_COMMIT=$SOURCE_COMMIT"
  echo "IMMORTALWRT_BRANCH=$IMMORTALWRT_BRANCH"
  echo "BUILD_UTC=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo
  echo "[feeds]"
  for feed in packages luci routing telephony passwall2 passwall_packages; do
    if [ -d "feeds/$feed/.git" ]; then
      printf '%s=%s\n' "$feed" "$(git -C "feeds/$feed" rev-parse HEAD)"
    fi
  done
  echo
  echo "[config-sha256]"
  sha256sum .config
} > "$ROOT/build-metadata/build-info.txt"

make download -j"$JOBS"
make -j"$JOBS" V=s 2>&1 | tee "$ROOT/build-metadata/build.log"

OUT="$SRC/bin/targets/x86/64"
test -d "$OUT"
shopt -s nullglob
images=("$OUT"/*-combined.img.gz "$OUT"/*-combined-efi.img.gz)
(("${#images[@]}" > 0)) || { echo "No x86 combined images were generated" >&2; exit 21; }

# Keep official images intact; add full-version sysupgrade aliases and PVE QCOW2 disks.
for image in "${images[@]}"; do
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

# Bundle the built package repository so the optional PassWall APK can be installed later.
if [ -d "$SRC/bin/packages/x86_64" ]; then
  tar -czf "$ROOT/build-metadata/AlexWrt-PassWall-optional-packages-$OPENWRT_VERSION.tar.gz" \
    -C "$SRC/bin/packages" x86_64
fi

cp -a "$OUT" "$ROOT/build-metadata/firmware"
(
  cd "$ROOT/build-metadata/firmware"
  find . -maxdepth 1 -type f -printf '%f\n' | sort > FILES.txt
)
cp "$ROOT/build-metadata/build-info.txt" "$ROOT/build-metadata/firmware/"

# Stage every release attachment together and checksum every downloadable asset.
mkdir -p "$ROOT/build-metadata/release"
cp -a "$ROOT/build-metadata/firmware/." "$ROOT/build-metadata/release/"
cp "$ROOT/build-metadata/build-info.txt" "$ROOT/build-metadata/release/"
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
