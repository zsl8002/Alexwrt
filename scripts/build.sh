#!/usr/bin/env bash
set -Eeuo pipefail

: "${OPENWRT_TAG:?OPENWRT_TAG is required}"
: "${OPENWRT_VERSION:?OPENWRT_VERSION is required}"

ROOT="${GITHUB_WORKSPACE:-$(pwd)}"
mkdir -p "$ROOT/build-metadata"
exec > >(tee -a "$ROOT/build-metadata/build.log") 2>&1

# Preserve the exact failing command and source line in both Actions logs and build.log.
on_error() {
  local status=$?
  printf 'ERROR: scripts/build.sh failed at line %s (exit %s): %s\n' \
    "${BASH_LINENO[0]:-unknown}" "$status" "$BASH_COMMAND" >&2
  exit "$status"
}
trap on_error ERR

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

# Remove obsolete SourceForge PassWall repositories retained by older AlexWrt images.
LEGACY_PASSWALL_CLEANUP="$ROOT/files/etc/uci-defaults/99-alexwrt-clean-legacy-passwall-repo"
test -s "$LEGACY_PASSWALL_CLEANUP"
mkdir -p "$SRC/files/etc/uci-defaults"
install -m 0755 "$LEGACY_PASSWALL_CLEANUP" "$SRC/files/etc/uci-defaults/99-alexwrt-clean-legacy-passwall-repo"

# Use only the matching ImmortalWrt package/LuCI feeds and the PassWall feeds.
# Removing unused upstream feeds avoids stale routing/telephony/video index warnings.
cat > feeds.conf.default <<EOF
src-git packages https://github.com/immortalwrt/packages.git;${IMMORTALWRT_BRANCH}
src-git luci https://github.com/immortalwrt/luci.git;${IMMORTALWRT_BRANCH}
src-git passwall_packages https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git
EOF
./scripts/feeds update -a

# Keep Rust host builds independent of expiring rust-lang CI LLVM artifacts.
# Normalize older feed revisions and validate the current local-LLVM setting.
RUST_MAKEFILE="feeds/packages/lang/rust/Makefile"
if [ ! -s "$RUST_MAKEFILE" ]; then
  echo "The selected ImmortalWrt packages feed has no Rust host-build Makefile." >&2
  exit 16
fi
# Older feed revisions requested an expired rust-lang CI LLVM artifact.
# Newer revisions already disable that download; normalize only when needed.
if grep -Fq -- '--set=llvm.download-ci-llvm=true' "$RUST_MAKEFILE"; then
  sed -i 's/--set=llvm\.download-ci-llvm=true/--set=llvm.download-ci-llvm=false/' "$RUST_MAKEFILE"
fi
if ! grep -Fq -- '--set=llvm.download-ci-llvm=false' "$RUST_MAKEFILE"; then
  echo "Rust feed changed: cannot confirm local LLVM build mode; review the Rust build configuration." >&2
  exit 16
fi
if grep -Fq -- '--set=llvm.download-ci-llvm=true' "$RUST_MAKEFILE"; then
  echo "Rust CI LLVM download must remain disabled for reproducible CI builds." >&2
  exit 16
fi

# Install the LuCI collection and only the required applications/themes.
./scripts/feeds install -p luci \
  luci luci-light luci-base luci-compat \
  luci-app-package-manager luci-app-firewall \
  luci-mod-admin-full luci-mod-network luci-mod-status luci-mod-system \
  luci-proto-ppp luci-proto-ipv6 luci-theme-bootstrap \
  luci-theme-argon luci-app-ttyd luci-app-passwall

# Install shared runtime packages required by PassWall.
./scripts/feeds install -p packages \
  ttyd coreutils coreutils-base64 coreutils-nohup coreutils-timeout \
  lyaml udns


# PassWall feed package directories required by the selected core options.
# Do not use install -a: that registers unrelated proxies and build dependencies.
./scripts/feeds install -p passwall_packages \
  chinadns-ng dns2socks geoview ipt2socks microsocks \
  shadowsocks-rust shadowsocksr-libev simple-obfs sing-box smartdns \
  tcping v2ray-geodata v2ray-plugin xray-core

# Configure the target and include PassWall with its x86_64 core/features.
cp "$ROOT/config/x86_64.config" .config
printf '\nCONFIG_VERSION_NUMBER="%s"\n' "$OPENWRT_VERSION" >> .config
make defconfig
# These feeds are built locally; do not advertise them as OpenWrt download-server feeds.
"$SRC/scripts/config" --disable FEED_passwall_packages
make defconfig
if grep -Eq '^CONFIG_FEED_passwall_packages=y .config; then
  echo "Custom PassWall source feeds must not be advertised as official OpenWrt binary feeds." >&2
  exit 20
fi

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
    'CONFIG_PACKAGE_luci-i18n-passwall-zh-cn=y'
  'CONFIG_PACKAGE_luci-theme-argon=y'
  'CONFIG_PACKAGE_luci-i18n-argon-config-zh-cn=y'
  'CONFIG_PACKAGE_ttyd=y'
  'CONFIG_PACKAGE_luci-app-ttyd=y'
  'CONFIG_PACKAGE_luci-app-passwall=y'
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
  for feed in packages luci passwall_packages; do
    if [ -d "feeds/$feed/.git" ]; then
      printf '%s=%s\n' "$feed" "$(git -C "feeds/$feed" rev-parse HEAD)"
    fi
  done
  echo
  echo "[config-sha256]"
  sha256sum .config
} > "$ROOT/build-metadata/build-info.txt"

# Verify the SmartDNS source download separately first. The previous CI log
# reported this package as the only failed download, but the aggregate download
# target hid the underlying fetch diagnostic in parallel output.
smartdns_download_ok=0
for attempt in 1 2 3; do
  if make package/feeds/packages/smartdns/download -j1 V=s; then
    smartdns_download_ok=1
    break
  fi
  echo "SmartDNS source download failed (attempt $attempt/3); retrying after transient network/source errors." >&2
  sleep "$attempt"
done
if [ "$smartdns_download_ok" -ne 1 ]; then
  echo "SmartDNS source download failed after 3 attempts; inspect the verbose diagnostics above." >&2
  exit 30
fi

# Download all selected package/toolchain sources. Keep verbose output so
# failed package fetches cannot be hidden by parallel make's terse summary.
make download -j"$JOBS" V=s

# Initialize the firmware signing keys before any parallel image recipe can run.
# The upstream image Makefile silently skips signing when key-build is absent;
# generating keys during base-files compilation can race with early image jobs.
make tools/install -j2 V=s
# usign and ucert are package HostBuild targets, not generic tools/install targets.
# Build both explicitly before generating/verifying firmware signatures.
make package/system/usign/host/compile -j2 V=s
test -x "$SRC/staging_dir/host/bin/usign"
make package/system/ucert/host/compile -j2 V=s
test -x "$SRC/staging_dir/host/bin/ucert"
USIGN_TOOL="$SRC/staging_dir/host/bin/usign"
UCERT_TOOL="$SRC/staging_dir/host/bin/ucert"
# ucert invokes the usign executable by name; expose the freshly built host tool.
export PATH="$SRC/staging_dir/host/bin:$PATH"
test -x "$USIGN_TOOL"
test -x "$UCERT_TOOL"
command -v usign >/dev/null 2>&1 || { echo "usign host tool is not available on PATH" >&2; exit 22; }
if [ ! -s "$SRC/key-build" ] || [ ! -s "$SRC/key-build.pub" ]; then
  "$USIGN_TOOL" -G -s "$SRC/key-build" -p "$SRC/key-build.pub" -c "AlexWrt firmware build key"
fi
if [ ! -s "$SRC/key-build.ucert" ]; then
  "$UCERT_TOOL" -I -c "$SRC/key-build.ucert" -p "$SRC/key-build.pub" -s "$SRC/key-build"
fi
test -s "$SRC/key-build"
test -s "$SRC/key-build.pub"
test -s "$SRC/key-build.ucert"
"$USIGN_TOOL" -F -p "$SRC/key-build.pub" >/dev/null
"$UCERT_TOOL" -V -c "$SRC/key-build.ucert" -p "$SRC/key-build.pub"

make -j"$JOBS" V=s

OUT="$SRC/bin/targets/x86/64"
test -d "$OUT"

# Validate the official repository configuration shipped in the target rootfs.
ROOTFS_DISTFEEDS="$(find "$SRC/build_dir" -type f -path '*/etc/apk/repositories.d/distfeeds.list' -print -quit)"
if [ -z "$ROOTFS_DISTFEEDS" ]; then
  echo "The target rootfs has no APK distfeeds.list." >&2
  exit 22
fi
ROOTFS_DIR="${ROOTFS_DISTFEEDS%/etc/apk/repositories.d/distfeeds.list}"
if grep -Eq '/(passwall_packages|passwall_luci)/packages\.adb' "$ROOTFS_DISTFEEDS"; then
  echo "Custom PassWall source feeds leaked into official OpenWrt distfeeds.list." >&2
  cat "$ROOTFS_DISTFEEDS" >&2
  exit 22
fi
OFFICIAL_REPOSITORY_COUNT="$(grep -cEv '^[[:space:]]*(#|$)' "$ROOTFS_DISTFEEDS" || true)"

# Verify that the firmware signing key is trusted by sysupgrade in APK images.
USIGN_TOOL="$SRC/staging_dir/host/bin/usign"
UCERT_TOOL="$SRC/staging_dir/host/bin/ucert"
test -x "$USIGN_TOOL"
test -x "$UCERT_TOOL"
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
embedded_key="$ROOTFS_DIR/etc/apk/keys/public-key.pem"
if [ ! -s "$embedded_key" ] || ! cmp -s "$SRC/public-key.pem" "$embedded_key"; then
  echo "The generated APK public key is missing from the target root filesystem." >&2
  exit 22
fi

VERIFY_ROOT="$ROOT/build-metadata/apk-verify-root"
REPOSITORIES_FILE="$ROOT/build-metadata/apk-repositories.txt"
cleanup_apk_verification() {
  # APK database/index operations run as root; remove their root-owned tree safely.
  sudo rm -rf -- "$VERIFY_ROOT"
  rm -f -- "$REPOSITORIES_FILE"
}
# The verification root is created by sudo-owned APK database operations.
# Always remove it on success or failure so artifact upload cannot hit EACCES.
trap cleanup_apk_verification EXIT
mkdir -p "$VERIFY_ROOT/etc/apk/keys" "$VERIFY_ROOT/lib/apk/db" "$VERIFY_ROOT/var/cache/apk"
# Use the same default trust-key location as an installed OpenWrt system.
# Copy the exact APK trust keys from the target firmware root filesystem.
cp -a "$ROOTFS_DIR/etc/apk/keys/." "$VERIFY_ROOT/etc/apk/keys/"
test -s "$VERIFY_ROOT/etc/apk/keys/public-key.pem"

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
# Verify official feeds and all same-build local package indexes.
cat "$ROOTFS_DISTFEEDS" >> "$REPOSITORIES_FILE"

# apk-tools 3.0.5 creates the database during a transaction. --initdb
# without a package constraint can return success without persisting an installed
# database. An empty virtual package forces a real, network-free DB commit.
# apk-tools 3.0.5 has no non-root database mode and requires root for --initdb.
# Use sudo for both operations; the EXIT trap removes the resulting root-owned tree.
sudo "$APK_TOOL" --arch x86_64 --root "$VERIFY_ROOT" --no-logfile \
  add --initdb --no-network --no-scripts --virtual alexwrt-apk-index-verification
test -s "$VERIFY_ROOT/lib/apk/db/installed" || {
  echo "APK virtual-package initialization did not create an installed database." >&2
  exit 22
}
test -s "$VERIFY_ROOT/etc/apk/keys/public-key.pem" || {
  echo "APK verification public key is missing from the verification root." >&2
  exit 22
}
# Verify every configured local and remote index using the exact keys embedded in firmware.
apk_update_ok=0
for attempt in 1 2 3; do
  if sudo "$APK_TOOL" --arch x86_64 --root "$VERIFY_ROOT" --no-logfile \
    --repositories-file "$REPOSITORIES_FILE" update; then
    apk_update_ok=1
    break
  fi
  echo "APK repository verification failed (attempt $attempt/3); retrying transient network errors." >&2
  sleep "$attempt"
done
if [ "$apk_update_ok" -ne 1 ]; then
  echo "One or more configured APK repositories are unavailable or have untrusted signatures." >&2
  exit 22
fi

{
  printf 'APK_TOOL_VERSION=%s\n' "$APK_TOOL_VERSION"
  printf 'APK_PUBLIC_KEY_EMBEDDED_IN_ROOTFS=verified\n'
  printf 'APK_PACKAGE_FILE_SIGNATURES=not-individually-signed\n'
  printf 'APK_PACKAGE_INTEGRITY=covered-by-signed-index-checksums\n'
  printf 'APK_REPOSITORY_INDEX_SIGNATURES=verified (%s same-build local indexes)\n' "$REPOSITORY_COUNT"
  printf 'APK_OFFICIAL_REPOSITORY_INDEXES=verified (%s indexes)\n' "$OFFICIAL_REPOSITORY_COUNT"
  printf 'APK_LOCAL_PASSWALL_REPOSITORY_BUNDLE=verified-and-signed-by-AlexWrt-build-key\n'
  printf 'FIRMWARE_ASSET_NAMING=version-prefixed-release-assets\n'
} >> "$ROOT/build-metadata/build-info.txt"
# EXIT trap removes the temporary verification root and repository file.

PS4='+ build.sh:${LINENO}: '
set -x
shopt -s nullglob
bios_images=("$OUT"/*-combined.img.gz)
efi_images=("$OUT"/*-combined-efi.img.gz)
(("${#bios_images[@]}" > 0)) || { echo "No BIOS combined image was generated" >&2; exit 23; }
(("${#efi_images[@]}" > 0)) || { echo "No UEFI combined image was generated" >&2; exit 24; }
images=("${bios_images[@]}" "${efi_images[@]}")

# OpenWrt embeds the ucert signature in each x86 combined image using fwtool.
# Match the device-side sysupgrade verification path: extract the certificate,
# strip the fwtool trailer, and verify the original unsigned image byte stream.
FWTOOL_TOOL="$SRC/staging_dir/host/bin/fwtool"
test -x "$FWTOOL_TOOL"
for image in "${images[@]}"; do
  signature_file="${image}.ucert"
  unsigned_image="${image}.unsigned.tmp"
  cp -- "$image" "$unsigned_image"
  # fwtool stores metadata and signature as separate trailer chunks. Remove
  # the outer signature first, then metadata, before verifying the signed bytes.
  "$FWTOOL_TOOL" -q -s "$signature_file" -t "$unsigned_image"
  test -s "$signature_file" || {
    echo "Embedded firmware ucert signature could not be extracted from $image" >&2
    exit 24
  }
  # The firmware signature covers the gzip payload plus its metadata trailer.
  # Strip only the outer signature here; keep metadata in the signed message.
  "$UCERT_TOOL" -V -m - -c "$signature_file" -p "$SRC/key-build.pub" < "$unsigned_image"
  rm -f -- "$unsigned_image"
done

{
  printf 'FIRMWARE_UCERT_SIGNATURES=verified (%s images)\n' "${#images[@]}"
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
  # The signature remains embedded in each firmware image; the extracted .ucert
  # file is used only for local verification and is never copied as a release asset.
  tmp_fw="${versioned_base}.fwtool.tmp"
  tmp_img="${versioned_base}.raw.tmp"
  # Strip both fwtool trailer chunks in place. fwtool extracts only one chunk
  # type per invocation; removing the signature alone leaves metadata bytes
  # after the gzip stream and makes gzip return exit code 2.
  cp -- "$image" "$tmp_fw"
  # The x86 generic image normally has a signature trailer but no metadata
  # trailer. Remove the signature first; metadata is optional in OpenWrt's
  # upstream image pipeline, so tolerate only the explicit "Data not found"
  # result and fail on CRC, size, I/O, or other fwtool errors.
  "$FWTOOL_TOOL" -q -s /dev/null -t "$tmp_fw"
  if ! metadata_result="$("$FWTOOL_TOOL" -i /dev/null -t "$tmp_fw" 2>&1)"; then
    case "$metadata_result" in
      *"Data not found"*)
        echo "No optional fwtool metadata trailer in $image; continuing."
        ;;
      *)
        printf 'Failed to strip fwtool metadata from %s: %s\n' "$image" "$metadata_result" >&2
        exit 26
        ;;
    esac
  fi
  gzip -dc "$tmp_fw" > "$tmp_img"
  rm -f -- "$tmp_fw"
  test -s "$tmp_img"
  qemu-img convert -p -f raw -O qcow2 -o compat=1.1 "$tmp_img" "${versioned_base}.qcow2"
  rm -f -- "$tmp_img"
  qemu-img check "${versioned_base}.qcow2"
done

# Export the same-build APK repositories needed for optional PassWall installation.
optional_archive="$ROOT/build-metadata/AlexWrt-PassWall-APK-repositories-$OPENWRT_VERSION.tar.gz"
REPOSITORY_STAGE="$ROOT/build-metadata/package-repositories"
mkdir -p "$REPOSITORY_STAGE"
# The optional repository must contain the exact selected PassWall packages and signed feed indexes.
for feed in packages luci passwall_packages; do
  test -s "$SRC/bin/packages/x86_64/$feed/packages.adb" || {
    echo "Required same-build PassWall feed index is missing: $feed" >&2
    exit 25
  }
done
test -n "$(find "$SRC/bin/packages/x86_64/luci" -maxdepth 1 -type f -name 'luci-app-passwall-*.apk' -print -quit)"
cp -a "$SRC/bin/packages/x86_64" "$REPOSITORY_STAGE/"
if [ -d "$OUT/packages" ]; then
  cp -aL "$OUT/packages" "$REPOSITORY_STAGE/target-packages"
fi
tar -czf "$optional_archive" -C "$REPOSITORY_STAGE" .
for feed in luci passwall_packages; do
  tar -tzf "$optional_archive" | grep -Eq "(^|/)x86_64/$feed/packages\\.adb$" || {
    echo "PassWall repository archive is missing its $feed index." >&2
    exit 25
  }
done
rm -rf "$REPOSITORY_STAGE"
if tar -tzf "$optional_archive" | grep -E '(^|/)(private-key\.pem|key-build)$'; then
  echo "Private signing key leaked into optional package archive." >&2
  exit 25
fi
# Trust keys remain embedded in the target root filesystem; do not export them as standalone assets.

mkdir -p "$ROOT/build-metadata/firmware"
# Publish version-prefixed firmware images only; retain upstream originals in OUT.
find "$OUT" -mindepth 1 -maxdepth 1 -type f \
  ! -name 'openwrt-x86-64-generic-*.img.gz' \
  ! -name '*.ucert' \
  ! -iname 'sha256sums' \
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
# Release contains signed firmware images and the signed APK repository bundle, not standalone trust files.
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
  find . -maxdepth 1 -type f ! -iname SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > "$sums_tmp"
  mv "$sums_tmp" SHA256SUMS
  # GitHub release assets and Actions artifacts are case-insensitive; publish one checksum manifest only.
  if find . -maxdepth 1 -type f -iname sha256sums ! -name SHA256SUMS | grep -q .; then
    echo 'Duplicate case-insensitive SHA256SUMS manifest detected in release staging.' >&2
    exit 26
  fi
  sha256sum --check SHA256SUMS
)

echo "Build, APK repository signature verification and image post-processing completed for OpenWrt $OPENWRT_VERSION"
 .config; then
  echo "Custom PassWall source feeds must not be advertised as official OpenWrt binary feeds." >&2
  exit 20
fi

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
    'CONFIG_PACKAGE_luci-i18n-passwall-zh-cn=y'
  'CONFIG_PACKAGE_luci-theme-argon=y'
  'CONFIG_PACKAGE_luci-i18n-argon-config-zh-cn=y'
  'CONFIG_PACKAGE_ttyd=y'
  'CONFIG_PACKAGE_luci-app-ttyd=y'
  'CONFIG_PACKAGE_luci-app-passwall=y'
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
  for feed in packages luci passwall_packages; do
    if [ -d "feeds/$feed/.git" ]; then
      printf '%s=%s\n' "$feed" "$(git -C "feeds/$feed" rev-parse HEAD)"
    fi
  done
  echo
  echo "[config-sha256]"
  sha256sum .config
} > "$ROOT/build-metadata/build-info.txt"

# Verify the SmartDNS source download separately first. The previous CI log
# reported this package as the only failed download, but the aggregate download
# target hid the underlying fetch diagnostic in parallel output.
smartdns_download_ok=0
for attempt in 1 2 3; do
  if make package/feeds/packages/smartdns/download -j1 V=s; then
    smartdns_download_ok=1
    break
  fi
  echo "SmartDNS source download failed (attempt $attempt/3); retrying after transient network/source errors." >&2
  sleep "$attempt"
done
if [ "$smartdns_download_ok" -ne 1 ]; then
  echo "SmartDNS source download failed after 3 attempts; inspect the verbose diagnostics above." >&2
  exit 30
fi

# Download all selected package/toolchain sources. Keep verbose output so
# failed package fetches cannot be hidden by parallel make's terse summary.
make download -j"$JOBS" V=s

# Initialize the firmware signing keys before any parallel image recipe can run.
# The upstream image Makefile silently skips signing when key-build is absent;
# generating keys during base-files compilation can race with early image jobs.
make tools/install -j2 V=s
# usign and ucert are package HostBuild targets, not generic tools/install targets.
# Build both explicitly before generating/verifying firmware signatures.
make package/system/usign/host/compile -j2 V=s
test -x "$SRC/staging_dir/host/bin/usign"
make package/system/ucert/host/compile -j2 V=s
test -x "$SRC/staging_dir/host/bin/ucert"
USIGN_TOOL="$SRC/staging_dir/host/bin/usign"
UCERT_TOOL="$SRC/staging_dir/host/bin/ucert"
# ucert invokes the usign executable by name; expose the freshly built host tool.
export PATH="$SRC/staging_dir/host/bin:$PATH"
test -x "$USIGN_TOOL"
test -x "$UCERT_TOOL"
command -v usign >/dev/null 2>&1 || { echo "usign host tool is not available on PATH" >&2; exit 22; }
if [ ! -s "$SRC/key-build" ] || [ ! -s "$SRC/key-build.pub" ]; then
  "$USIGN_TOOL" -G -s "$SRC/key-build" -p "$SRC/key-build.pub" -c "AlexWrt firmware build key"
fi
if [ ! -s "$SRC/key-build.ucert" ]; then
  "$UCERT_TOOL" -I -c "$SRC/key-build.ucert" -p "$SRC/key-build.pub" -s "$SRC/key-build"
fi
test -s "$SRC/key-build"
test -s "$SRC/key-build.pub"
test -s "$SRC/key-build.ucert"
"$USIGN_TOOL" -F -p "$SRC/key-build.pub" >/dev/null
"$UCERT_TOOL" -V -c "$SRC/key-build.ucert" -p "$SRC/key-build.pub"

make -j"$JOBS" V=s

OUT="$SRC/bin/targets/x86/64"
test -d "$OUT"

# Validate the official repository configuration shipped in the target rootfs.
ROOTFS_DISTFEEDS="$(find "$SRC/build_dir" -type f -path '*/etc/apk/repositories.d/distfeeds.list' -print -quit)"
if [ -z "$ROOTFS_DISTFEEDS" ]; then
  echo "The target rootfs has no APK distfeeds.list." >&2
  exit 22
fi
ROOTFS_DIR="${ROOTFS_DISTFEEDS%/etc/apk/repositories.d/distfeeds.list}"
if grep -Eq '/(passwall_packages|passwall_luci)/packages\.adb' "$ROOTFS_DISTFEEDS"; then
  echo "Custom PassWall source feeds leaked into official OpenWrt distfeeds.list." >&2
  cat "$ROOTFS_DISTFEEDS" >&2
  exit 22
fi
OFFICIAL_REPOSITORY_COUNT="$(grep -cEv '^[[:space:]]*(#|$)' "$ROOTFS_DISTFEEDS" || true)"

# Verify that the firmware signing key is trusted by sysupgrade in APK images.
USIGN_TOOL="$SRC/staging_dir/host/bin/usign"
UCERT_TOOL="$SRC/staging_dir/host/bin/ucert"
test -x "$USIGN_TOOL"
test -x "$UCERT_TOOL"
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
embedded_key="$ROOTFS_DIR/etc/apk/keys/public-key.pem"
if [ ! -s "$embedded_key" ] || ! cmp -s "$SRC/public-key.pem" "$embedded_key"; then
  echo "The generated APK public key is missing from the target root filesystem." >&2
  exit 22
fi

VERIFY_ROOT="$ROOT/build-metadata/apk-verify-root"
REPOSITORIES_FILE="$ROOT/build-metadata/apk-repositories.txt"
cleanup_apk_verification() {
  # APK database/index operations run as root; remove their root-owned tree safely.
  sudo rm -rf -- "$VERIFY_ROOT"
  rm -f -- "$REPOSITORIES_FILE"
}
# The verification root is created by sudo-owned APK database operations.
# Always remove it on success or failure so artifact upload cannot hit EACCES.
trap cleanup_apk_verification EXIT
mkdir -p "$VERIFY_ROOT/etc/apk/keys" "$VERIFY_ROOT/lib/apk/db" "$VERIFY_ROOT/var/cache/apk"
# Use the same default trust-key location as an installed OpenWrt system.
# Copy the exact APK trust keys from the target firmware root filesystem.
cp -a "$ROOTFS_DIR/etc/apk/keys/." "$VERIFY_ROOT/etc/apk/keys/"
test -s "$VERIFY_ROOT/etc/apk/keys/public-key.pem"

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
# Verify official feeds and all same-build local package indexes.
cat "$ROOTFS_DISTFEEDS" >> "$REPOSITORIES_FILE"

# apk-tools 3.0.5 creates the database during a transaction. --initdb
# without a package constraint can return success without persisting an installed
# database. An empty virtual package forces a real, network-free DB commit.
# apk-tools 3.0.5 has no non-root database mode and requires root for --initdb.
# Use sudo for both operations; the EXIT trap removes the resulting root-owned tree.
sudo "$APK_TOOL" --arch x86_64 --root "$VERIFY_ROOT" --no-logfile \
  add --initdb --no-network --no-scripts --virtual alexwrt-apk-index-verification
test -s "$VERIFY_ROOT/lib/apk/db/installed" || {
  echo "APK virtual-package initialization did not create an installed database." >&2
  exit 22
}
test -s "$VERIFY_ROOT/etc/apk/keys/public-key.pem" || {
  echo "APK verification public key is missing from the verification root." >&2
  exit 22
}
# Verify every configured local and remote index using the exact keys embedded in firmware.
apk_update_ok=0
for attempt in 1 2 3; do
  if sudo "$APK_TOOL" --arch x86_64 --root "$VERIFY_ROOT" --no-logfile \
    --repositories-file "$REPOSITORIES_FILE" update; then
    apk_update_ok=1
    break
  fi
  echo "APK repository verification failed (attempt $attempt/3); retrying transient network errors." >&2
  sleep "$attempt"
done
if [ "$apk_update_ok" -ne 1 ]; then
  echo "One or more configured APK repositories are unavailable or have untrusted signatures." >&2
  exit 22
fi

{
  printf 'APK_TOOL_VERSION=%s\n' "$APK_TOOL_VERSION"
  printf 'APK_PUBLIC_KEY_EMBEDDED_IN_ROOTFS=verified\n'
  printf 'APK_PACKAGE_FILE_SIGNATURES=not-individually-signed\n'
  printf 'APK_PACKAGE_INTEGRITY=covered-by-signed-index-checksums\n'
  printf 'APK_REPOSITORY_INDEX_SIGNATURES=verified (%s same-build local indexes)\n' "$REPOSITORY_COUNT"
  printf 'APK_OFFICIAL_REPOSITORY_INDEXES=verified (%s indexes)\n' "$OFFICIAL_REPOSITORY_COUNT"
  printf 'APK_LOCAL_PASSWALL_REPOSITORY_BUNDLE=verified-and-signed-by-AlexWrt-build-key\n'
  printf 'FIRMWARE_ASSET_NAMING=version-prefixed-release-assets\n'
} >> "$ROOT/build-metadata/build-info.txt"
# EXIT trap removes the temporary verification root and repository file.

PS4='+ build.sh:${LINENO}: '
set -x
shopt -s nullglob
bios_images=("$OUT"/*-combined.img.gz)
efi_images=("$OUT"/*-combined-efi.img.gz)
(("${#bios_images[@]}" > 0)) || { echo "No BIOS combined image was generated" >&2; exit 23; }
(("${#efi_images[@]}" > 0)) || { echo "No UEFI combined image was generated" >&2; exit 24; }
images=("${bios_images[@]}" "${efi_images[@]}")

# OpenWrt embeds the ucert signature in each x86 combined image using fwtool.
# Match the device-side sysupgrade verification path: extract the certificate,
# strip the fwtool trailer, and verify the original unsigned image byte stream.
FWTOOL_TOOL="$SRC/staging_dir/host/bin/fwtool"
test -x "$FWTOOL_TOOL"
for image in "${images[@]}"; do
  signature_file="${image}.ucert"
  unsigned_image="${image}.unsigned.tmp"
  cp -- "$image" "$unsigned_image"
  # fwtool stores metadata and signature as separate trailer chunks. Remove
  # the outer signature first, then metadata, before verifying the signed bytes.
  "$FWTOOL_TOOL" -q -s "$signature_file" -t "$unsigned_image"
  test -s "$signature_file" || {
    echo "Embedded firmware ucert signature could not be extracted from $image" >&2
    exit 24
  }
  # The firmware signature covers the gzip payload plus its metadata trailer.
  # Strip only the outer signature here; keep metadata in the signed message.
  "$UCERT_TOOL" -V -m - -c "$signature_file" -p "$SRC/key-build.pub" < "$unsigned_image"
  rm -f -- "$unsigned_image"
done

{
  printf 'FIRMWARE_UCERT_SIGNATURES=verified (%s images)\n' "${#images[@]}"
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
  # The signature remains embedded in each firmware image; the extracted .ucert
  # file is used only for local verification and is never copied as a release asset.
  tmp_fw="${versioned_base}.fwtool.tmp"
  tmp_img="${versioned_base}.raw.tmp"
  # Strip both fwtool trailer chunks in place. fwtool extracts only one chunk
  # type per invocation; removing the signature alone leaves metadata bytes
  # after the gzip stream and makes gzip return exit code 2.
  cp -- "$image" "$tmp_fw"
  # The x86 generic image normally has a signature trailer but no metadata
  # trailer. Remove the signature first; metadata is optional in OpenWrt's
  # upstream image pipeline, so tolerate only the explicit "Data not found"
  # result and fail on CRC, size, I/O, or other fwtool errors.
  "$FWTOOL_TOOL" -q -s /dev/null -t "$tmp_fw"
  if ! metadata_result="$("$FWTOOL_TOOL" -i /dev/null -t "$tmp_fw" 2>&1)"; then
    case "$metadata_result" in
      *"Data not found"*)
        echo "No optional fwtool metadata trailer in $image; continuing."
        ;;
      *)
        printf 'Failed to strip fwtool metadata from %s: %s\n' "$image" "$metadata_result" >&2
        exit 26
        ;;
    esac
  fi
  gzip -dc "$tmp_fw" > "$tmp_img"
  rm -f -- "$tmp_fw"
  test -s "$tmp_img"
  qemu-img convert -p -f raw -O qcow2 -o compat=1.1 "$tmp_img" "${versioned_base}.qcow2"
  rm -f -- "$tmp_img"
  qemu-img check "${versioned_base}.qcow2"
done

# Export the same-build APK repositories needed for optional PassWall installation.
optional_archive="$ROOT/build-metadata/AlexWrt-PassWall-APK-repositories-$OPENWRT_VERSION.tar.gz"
REPOSITORY_STAGE="$ROOT/build-metadata/package-repositories"
mkdir -p "$REPOSITORY_STAGE"
# The optional repository must contain the exact selected PassWall packages and signed feed indexes.
for feed in packages luci passwall_packages; do
  test -s "$SRC/bin/packages/x86_64/$feed/packages.adb" || {
    echo "Required same-build PassWall feed index is missing: $feed" >&2
    exit 25
  }
done
test -n "$(find "$SRC/bin/packages/x86_64/luci" -maxdepth 1 -type f -name 'luci-app-passwall-*.apk' -print -quit)"
cp -a "$SRC/bin/packages/x86_64" "$REPOSITORY_STAGE/"
if [ -d "$OUT/packages" ]; then
  cp -aL "$OUT/packages" "$REPOSITORY_STAGE/target-packages"
fi
tar -czf "$optional_archive" -C "$REPOSITORY_STAGE" .
for feed in luci passwall_packages; do
  tar -tzf "$optional_archive" | grep -Eq "(^|/)x86_64/$feed/packages\\.adb$" || {
    echo "PassWall repository archive is missing its $feed index." >&2
    exit 25
  }
done
rm -rf "$REPOSITORY_STAGE"
if tar -tzf "$optional_archive" | grep -E '(^|/)(private-key\.pem|key-build)$'; then
  echo "Private signing key leaked into optional package archive." >&2
  exit 25
fi
# Trust keys remain embedded in the target root filesystem; do not export them as standalone assets.

mkdir -p "$ROOT/build-metadata/firmware"
# Publish version-prefixed firmware images only; retain upstream originals in OUT.
find "$OUT" -mindepth 1 -maxdepth 1 -type f \
  ! -name 'openwrt-x86-64-generic-*.img.gz' \
  ! -name '*.ucert' \
  ! -iname 'sha256sums' \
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
# Release contains signed firmware images and the signed APK repository bundle, not standalone trust files.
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
  find . -maxdepth 1 -type f ! -iname SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > "$sums_tmp"
  mv "$sums_tmp" SHA256SUMS
  # GitHub release assets and Actions artifacts are case-insensitive; publish one checksum manifest only.
  if find . -maxdepth 1 -type f -iname sha256sums ! -name SHA256SUMS | grep -q .; then
    echo 'Duplicate case-insensitive SHA256SUMS manifest detected in release staging.' >&2
    exit 26
  fi
  sha256sum --check SHA256SUMS
)

echo "Build, APK repository signature verification and image post-processing completed for OpenWrt $OPENWRT_VERSION"
