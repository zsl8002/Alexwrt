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

# Fetch the exact official stable tag and verify the detached checkout.
git clone --filter=blob:none --depth=1 --branch "$OPENWRT_TAG" https://github.com/openwrt/openwrt.git "$SRC"
cd "$SRC"
SOURCE_COMMIT="$(git rev-parse HEAD)"
test "$(git describe --tags --exact-match)" = "$OPENWRT_TAG"
test "$(git rev-parse "$OPENWRT_TAG^{commit}")" = "$SOURCE_COMMIT"

# OpenWrt 25.12 signs x86 firmware images with usign/ucert even on APK builds.
# Its APK base-files path omits the usign trust key from /etc/opkg/keys.
FIRMWARE_KEY_PATCH="$ROOT/patches/0001-base-files-install-usign-key-for-apk-image-verification.patch"
test -s "$FIRMWARE_KEY_PATCH"
git apply --check "$FIRMWARE_KEY_PATCH"
git apply "$FIRMWARE_KEY_PATCH"

# Use only the matching ImmortalWrt package/LuCI feeds and the PassWall feeds.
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

# Install shared runtime packages, including PassWall2's HAProxy dependency.
./scripts/feeds install -p packages \
  ttyd coreutils coreutils-base64 coreutils-nohup coreutils-timeout \
  lyaml haproxy udns

./scripts/feeds install -p passwall2 luci-app-passwall2

# PassWall/PassWall2 feed package directories required by selected defaults.
# Do not use install -a: that registers unrelated proxies and build dependencies.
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
  'CONFIG_PACKAGE_luci-light=y'
  'CONFIG_PACKAGE_luci-base=y'
  'CONFIG_PACKAGE_luci-mod-admin-full=y'
  'CONFIG_PACKAGE_uhttpd=y'
  'CONFIG_PACKAGE_uhttpd-mod-ubus=y'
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
  'CONFIG_DOWNLOAD_CHECK_CERTIFICATE=y'
)
for option in "${required[@]}"; do
  grep -Fqx "$option" .config || {
    echo "Required Kconfig option missing after make defconfig: $option" >&2
    exit 20
  }
done
if grep -Fqx 'CONFIG_BUILDBOT=y' .config; then
  echo "BUILDBOT must be disabled so base-files embeds the local APK public key." >&2
  exit 21
fi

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

# Verify that the firmware signing key is trusted by sysupgrade in APK images.
USIGN_TOOL="$SRC/staging_dir/host/bin/usign"
UCERT_TOOL="$SRC/staging_dir/host/bin/ucert"
FWTOOL_TOOL="$SRC/staging_dir/host/bin/fwtool"
test -x "$USIGN_TOOL"
test -x "$UCERT_TOOL"
test -x "$FWTOOL_TOOL"
test -s "$SRC/key-build"
test -s "$SRC/key-build.ucert"
test -s "$SRC/key-build.pub"
FIRMWARE_KEY_FINGERPRINT="$("$USIGN_TOOL" -F -p "$SRC/key-build.pub")"
test -n "$FIRMWARE_KEY_FINGERPRINT"
ROOTFS_FIRMWARE_KEY="$(find "$SRC/build_dir" -type f -path "*/etc/opkg/keys/$FIRMWARE_KEY_FINGERPRINT" -print -quit)"
if [ -z "$ROOTFS_FIRMWARE_KEY" ] || ! cmp -s "$SRC/key-build.pub" "$ROOTFS_FIRMWARE_KEY"; then
  echo "Firmware usign public key is missing from /etc/opkg/keys in the target root filesystem." >&2
  exit 22
fi

# Use the APK tool version shipped by the selected OpenWrt stable tag.
# This build signs repository indexes and does not assume individual APK signing support.
APK_TOOL="$SRC/staging_dir/host/bin/apk"
test -x "$APK_TOOL"
APK_TOOL_VERSION="$(sed -n 's/^PKG_VERSION=//p' "$SRC/package/system/apk/Makefile" | head -n 1)"
test -n "$APK_TOOL_VERSION"
[[ "$APK_TOOL_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
test -s "$SRC/private-key.pem"
test -s "$SRC/public-key.pem"
openssl pkey -pubin -in "$SRC/public-key.pem" -noout
embedded_key="$(find "$SRC/build_dir" -type f -path '*/etc/apk/keys/public-key.pem' -print -quit)"
if [ -z "$embedded_key" ] || ! cmp -s "$SRC/public-key.pem" "$embedded_key"; then
  echo "The generated APK public key is missing from the target root filesystem." >&2
  exit 22
fi

VERIFY_ROOT="$ROOT/build-metadata/apk-verify-root"
REPOSITORIES_FILE="$ROOT/build-metadata/apk-repositories.txt"
FIRMWARE_VERIFY_TMP=""
cleanup_apk_verification() {
  rm -rf -- "$VERIFY_ROOT"
  rm -f -- "$REPOSITORIES_FILE"
  if [ -n "$FIRMWARE_VERIFY_TMP" ]; then
    rm -f -- "$FIRMWARE_VERIFY_TMP" "$FIRMWARE_VERIFY_TMP.ucert"
  fi
}
# The verification root is created by sudo-owned APK database operations.
# Always remove it on success or failure so artifact upload cannot hit EACCES.
trap cleanup_apk_verification EXIT
mkdir -p "$VERIFY_ROOT/etc/apk/keys" "$VERIFY_ROOT/lib/apk/db" "$VERIFY_ROOT/var/cache/apk"
# Use the same default trust-key location as an installed OpenWrt system.
install -m 0644 "$SRC/public-key.pem" "$VERIFY_ROOT/etc/apk/keys/public-key.pem"

: > "$REPOSITORIES_FILE"
REPOSITORY_COUNT=0
repository_paths=("$SRC/bin/packages/x86_64")
if [ -d "$OUT/packages" ]; then
  repository_paths+=("$OUT/packages")
fi
while IFS= read -r repository_dir; do
  # APK v3's ndx scheme points directly at Packages.adb; a directory URL
  # would incorrectly make apk append /x86_64/Packages.adb.
  printf 'ndx file://%s/packages.adb\n' "$repository_dir" >> "$REPOSITORIES_FILE"
  REPOSITORY_COUNT=$((REPOSITORY_COUNT + 1))
done < <(find "${repository_paths[@]}" -type f -name packages.adb -printf '%h\n' | sort -u)
if [ "$REPOSITORY_COUNT" -eq 0 ]; then
  echo "No APK repository indexes were generated." >&2
  exit 22
fi

# apk-tools 3.0.5 creates the database during a transaction. --initdb
# without a package constraint can return success without persisting an installed
# database. An empty virtual package forces a real, network-free DB commit.
# Run as the workflow user (not sudo) to keep the verification tree uploadable.
"$APK_TOOL" --arch x86_64 --root "$VERIFY_ROOT" --no-logfile \
  add --initdb --no-network --no-scripts --usermode \
  --virtual alexwrt-apk-index-verification
test -s "$VERIFY_ROOT/lib/apk/db/installed" || {
  echo "APK virtual-package initialization did not create an installed database." >&2
  exit 22
}
test -s "$VERIFY_ROOT/etc/apk/keys/public-key.pem" || {
  echo "APK verification public key is missing from the verification root." >&2
  exit 22
}
# apk update validates every local APK v3 index against the installed trust key.
# Package files are not individually signed; their checksums are covered by the signed index.
"$APK_TOOL" --arch x86_64 --root "$VERIFY_ROOT" --no-logfile \
  --repositories-file "$REPOSITORIES_FILE" update

{
  printf 'APK_TOOL_VERSION=%s\n' "$APK_TOOL_VERSION"
  printf 'APK_PUBLIC_KEY_EMBEDDED_IN_ROOTFS=verified\n'
  printf 'APK_PACKAGE_FILE_SIGNATURES=not-individually-signed\n'
  printf 'APK_PACKAGE_INTEGRITY=covered-by-signed-index-checksums\n'
  printf 'APK_REPOSITORY_INDEX_SIGNATURES=verified (%s indexes)\n' "$REPOSITORY_COUNT"
  printf 'FIRMWARE_ASSET_NAMING=version-prefixed-release-assets\n'
} >> "$ROOT/build-metadata/build-info.txt"
# EXIT trap removes the temporary verification root and repository file.

shopt -s nullglob
bios_images=("$OUT"/*-combined.img.gz)
efi_images=("$OUT"/*-combined-efi.img.gz)
(("${#bios_images[@]}" > 0)) || { echo "No BIOS combined image was generated" >&2; exit 23; }
(("${#efi_images[@]}" > 0)) || { echo "No UEFI combined image was generated" >&2; exit 24; }
images=("${bios_images[@]}" "${efi_images[@]}")

# The upstream x86 image pipeline embeds ucert on the squashfs BIOS/UEFI
# combined images. The ext4 combined images are intentionally unsigned upstream.
# Verify every image that is expected to carry the upstream signature.
signed_images=("$OUT"/*-squashfs-combined.img.gz "$OUT"/*-squashfs-combined-efi.img.gz)
(( "${#signed_images[@]}" == 2 )) || {
  echo "Expected exactly two signed squashfs BIOS/UEFI images; found ${#signed_images[@]}" >&2
  exit 24
}
for image in "${signed_images[@]}"; do
  # OpenWrt's x86 image pipeline appends the fwtool trailer to the completed
  # gzip stream. Extract and strip that trailer from the .img.gz container;
  # decompressing first would discard the trailer and make extraction fail.
  echo "Extracting embedded OpenWrt firmware signature from $image"
  FIRMWARE_VERIFY_TMP="$(mktemp "$ROOT/build-metadata/firmware-payload.XXXXXX")"
  # fwtool's documented extraction mode supports -t to strip the trailer
  # from a writable image. Work on a copy so the original build artifact stays intact.
  cp -- "$image" "$FIRMWARE_VERIFY_TMP"
  "$FWTOOL_TOOL" -t -s "${FIRMWARE_VERIFY_TMP}.ucert" "$FIRMWARE_VERIFY_TMP"
  test -s "${FIRMWARE_VERIFY_TMP}.ucert" || {
    echo "Missing embedded firmware ucert signature: $image" >&2
    exit 24
  }
  gzip -t -- "$FIRMWARE_VERIFY_TMP"
  # ucert must verify exactly the compressed firmware payload that OpenWrt
  # signed before fwtool appended the certificate trailer.
  "$UCERT_TOOL" -V -q -m "$FIRMWARE_VERIFY_TMP" -c "${FIRMWARE_VERIFY_TMP}.ucert" -p "$SRC/key-build.pub"
  cp -- "${FIRMWARE_VERIFY_TMP}.ucert" "${image}.ucert"
  rm -f -- "$FIRMWARE_VERIFY_TMP" "${FIRMWARE_VERIFY_TMP}.ucert"
  FIRMWARE_VERIFY_TMP=""
done
{
  printf 'FIRMWARE_UCERT_SIGNATURES=verified (%s squashfs BIOS/UEFI images)\n' "${#signed_images[@]}"
  printf 'FIRMWARE_UCERT_UNSIGNED_IMAGES=2 (ext4 BIOS/UEFI; upstream x86 pipeline does not embed ucert)\n'
  printf 'FIRMWARE_UCERT_TRUST_KEY_INSTALLED=/etc/opkg/keys/%s\n' "$FIRMWARE_KEY_FINGERPRINT"
} >> "$ROOT/build-metadata/build-info.txt"

# Preserve upstream image names and add explicitly versioned release aliases.
for image in "${images[@]}"; do
  image_name="$(basename "$image")"
  versioned_image="$OUT/openwrt-$OPENWRT_VERSION-${image_name#openwrt-}"
  versioned_base="${versioned_image%.img.gz}"
  [[ "$(basename "$versioned_image")" == *"$OPENWRT_VERSION"* ]] || {
    echo "Versioned firmware filename generation failed: $versioned_image" >&2
    exit 24
  }
  cp -- "$image" "$versioned_image"
  cp -- "$image" "${versioned_base}-sysupgrade.img.gz"
  if [ -f "${image}.ucert" ]; then
    cp -- "${image}.ucert" "${versioned_image}.ucert"
    cp -- "${image}.ucert" "${versioned_base}-sysupgrade.img.gz.ucert"
  fi
  tmp_img="${versioned_base}.raw.tmp"
  gzip -dc -- "$image" > "$tmp_img"
  qemu-img convert -p -f raw -O qcow2 -o compat=1.1 "$tmp_img" "${versioned_base}.qcow2"
  rm -f -- "$tmp_img"
  qemu-img check "${versioned_base}.qcow2"
done

# Export the same-build APK repositories needed for optional PassWall installation.
optional_archive="$ROOT/build-metadata/AlexWrt-PassWall-APK-repositories-$OPENWRT_VERSION.tar.gz"
REPOSITORY_STAGE="$ROOT/build-metadata/package-repositories"
mkdir -p "$REPOSITORY_STAGE"
cp -a "$SRC/bin/packages/x86_64" "$REPOSITORY_STAGE/"
if [ -d "$OUT/packages" ]; then
  cp -aL "$OUT/packages" "$REPOSITORY_STAGE/target-packages"
fi
tar -czf "$optional_archive" -C "$REPOSITORY_STAGE" .
rm -rf "$REPOSITORY_STAGE"
if tar -tzf "$optional_archive" | grep -E '(^|/)(private-key\.pem|key-build)$'; then
  echo "Private signing key leaked into optional package archive." >&2
  exit 25
fi
install -m 0644 "$SRC/public-key.pem" "$ROOT/build-metadata/AlexWrt-APK-public-key-$OPENWRT_VERSION.pem"
install -m 0644 "$SRC/key-build.pub" "$ROOT/build-metadata/AlexWrt-Firmware-usign-public-key-$OPENWRT_VERSION.pub"

mkdir -p "$ROOT/build-metadata/firmware"
# Publish version-prefixed firmware images only; retain upstream originals in OUT.
find "$OUT" -mindepth 1 -maxdepth 1 -type f \
  ! -name 'openwrt-x86-64-generic-*.img.gz' \
  ! -name 'openwrt-x86-64-generic-*.img.gz.ucert' \
  -exec cp -a -t "$ROOT/build-metadata/firmware" -- {} +
cp "$ROOT/build-metadata/build-info.txt" "$ROOT/build-metadata/firmware/"
(
  cd "$ROOT/build-metadata/firmware"
  manifest_tmp="$ROOT/build-metadata/FILES.txt.tmp"
  {
    find . -maxdepth 1 -type f ! -name FILES.txt -printf '%f\n'
    printf 'FILES.txt\n'
  } | sort > "$manifest_tmp"
  mv "$manifest_tmp" FILES.txt
)

mkdir -p "$ROOT/build-metadata/release"
cp -a "$ROOT/build-metadata/firmware/." "$ROOT/build-metadata/release/"
cp "$ROOT/build-metadata/build-info.txt" "$ROOT/build-metadata/release/"
cp "$ROOT/build-metadata/AlexWrt-APK-public-key-$OPENWRT_VERSION.pem" "$ROOT/build-metadata/release/"
cp "$ROOT/build-metadata/AlexWrt-Firmware-usign-public-key-$OPENWRT_VERSION.pub" "$ROOT/build-metadata/release/"
cp "$optional_archive" "$ROOT/build-metadata/release/"
cp "$ROOT/build-metadata/build.log" "$ROOT/build-metadata/release/"

(
  cd "$ROOT/build-metadata/release"
  # Keep temporary manifests outside the release directory so they cannot
  # accidentally include themselves in FILES.txt or SHA256SUMS.
  files_tmp="$ROOT/build-metadata/release-FILES.txt.tmp"
  sums_tmp="$ROOT/build-metadata/release-SHA256SUMS.tmp"
  {
    find . -maxdepth 1 -type f ! -name FILES.txt ! -name SHA256SUMS -printf '%f\n'
    printf 'FILES.txt\n'
  } | sort > "$files_tmp"
  mv "$files_tmp" FILES.txt
  find . -maxdepth 1 -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > "$sums_tmp"
  mv "$sums_tmp" SHA256SUMS
  sha256sum --check SHA256SUMS
)

echo "Build, APK repository signature verification and image post-processing completed for OpenWrt $OPENWRT_VERSION"
