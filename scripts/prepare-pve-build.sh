#!/usr/bin/env bash
# OpenWrt stable 25.12's packages feed currently ships Go 1.26, while the
# pinned PassWall Xray-core source requires Go >= 1.27. Overlay only the Go
# toolchain recipes from a reviewed immutable packages-feed commit. Do not
# fetch the moving master branch: reproducible builds require an exact SHA.
#
# Update this pin only after reviewing the Go toolchain changes and security
# fixes in the upstream packages feed.
set -Eeuo pipefail

ROOT="${1:?OpenWrt source directory required}"
FEED_DIR="$ROOT/feeds/packages/lang/golang"
TMP_DIR="${RUNNER_TEMP:-/tmp}/alexwrt-openwrt-packages-go"
GO_TOOLCHAIN_REF="db68036ba5ad65a76a82c598a840089c4b57cad2"

test -d "$ROOT/feeds/packages"
rm -rf "$TMP_DIR"
git clone --no-checkout --filter=blob:none --sparse \
  https://github.com/openwrt/packages.git "$TMP_DIR"
git -C "$TMP_DIR" fetch --depth 1 origin "$GO_TOOLCHAIN_REF"
git -C "$TMP_DIR" checkout --detach FETCH_HEAD
ACTUAL_REF="$(git -C "$TMP_DIR" rev-parse HEAD)"
[ "$ACTUAL_REF" = "$GO_TOOLCHAIN_REF" ] || {
  echo "OpenWrt packages Go-toolchain pin mismatch: $ACTUAL_REF != $GO_TOOLCHAIN_REF" >&2
  exit 1
}
git -C "$TMP_DIR" sparse-checkout set lang/golang

test -f "$TMP_DIR/lang/golang/golang1.27/Makefile"
test -f "$TMP_DIR/lang/golang/golang-values.mk"
test -f "$TMP_DIR/lang/golang/golang-package.mk"

rm -rf "$FEED_DIR"
mkdir -p "$(dirname "$FEED_DIR")"
cp -a "$TMP_DIR/lang/golang" "$FEED_DIR"

# Do not rely on the default selected by whichever feed snapshot was fetched.
sed -i 's/^GO_DEFAULT_VERSION:=.*/GO_DEFAULT_VERSION:=1.27/' "$FEED_DIR/golang-values.mk"
grep -qx 'GO_DEFAULT_VERSION:=1.27' "$FEED_DIR/golang-values.mk"
test -f "$FEED_DIR/golang1.27/Makefile"

{
  echo "openwrt-packages-lang-golang $ACTUAL_REF"
  echo "Go host toolchain selected: 1.27.4"
} >> "${GITHUB_WORKSPACE:-$ROOT}/upstream-commits.txt"

echo "Overlaid only packages/lang/golang from pinned OpenWrt packages commit $ACTUAL_REF."
GO_DEFAULT="$(sed -n 's/^GO_DEFAULT_VERSION:=//p' "$FEED_DIR/golang-values.mk" | head -n1)"
[ "$GO_DEFAULT" = "1.27" ] || {
  echo "Unexpected default Go version: $GO_DEFAULT" >&2
  exit 1
}
grep -qx 'GO_VERSION_MAJOR_MINOR:=1.27' "$FEED_DIR/golang1.27/Makefile" &&
grep -qx 'GO_VERSION_PATCH:=4' "$FEED_DIR/golang1.27/Makefile" || {
  echo "Pinned Go 1.27.4 toolchain recipe was not found." >&2
  exit 1
}
echo "Verified GO_DEFAULT_VERSION=$GO_DEFAULT and pinned Go 1.27.4 recipe."
