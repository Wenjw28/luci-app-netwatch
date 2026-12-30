#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Build both OpenWrt package formats from the same payload:
#   - .apk  (apk-tools 3, OpenWrt 25.12+ / ImmortalWrt snapshot / OpenONU / PonWrt)
#   - .ipk  (opkg, OpenWrt 24.10 and earlier / ImmortalWrt 24.10)
#
# Run as root: sudo bash scripts/build.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PKG_NAME="luci-app-netwatch"
VERSION="$(tr -d ' \r\n' < "$ROOT/VERSION")"
DIST="$ROOT/dist"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/netwatch-build.XXXXXX")"

cleanup() {
	rm -rf "$WORK"
}
trap cleanup EXIT

export LC_ALL=C
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}"

if [ "$(id -u)" -ne 0 ]; then
	echo "ERROR: run as root (sudo bash scripts/build.sh)" >&2
	exit 1
fi

if [ -z "$VERSION" ]; then
	echo "ERROR: VERSION is empty" >&2
	exit 1
fi

if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+-r[0-9]+$ ]]; then
	echo "ERROR: VERSION must look like X.Y.Z-rN (got '$VERSION')" >&2
	exit 1
fi

for cmd in awk cp curl find gzip id mktemp od sed sha256sum tar; do
	command -v "$cmd" >/dev/null 2>&1 || {
		echo "ERROR: missing command: $cmd" >&2
		exit 1
	}
done

mkdir -p "$DIST"
rm -f "$DIST"/*.apk "$DIST"/*.ipk "$DIST"/sha256sums.txt

# ---------------------------------------------------------------------------
# Common payload tree
# ---------------------------------------------------------------------------
BASE="$WORK/base"
mkdir -p "$BASE"
cp -a "$ROOT/files/." "$BASE/"
chown -R 0:0 "$BASE"
find "$BASE" -type d -exec chmod 0755 {} +
find "$BASE" -type f -exec chmod 0644 {} +
chmod 0755 "$BASE/etc/init.d/netwatch" "$BASE/usr/libexec/netwatch/ctl"

# ---------------------------------------------------------------------------
# apk-tools 3 (apk mkpkg)
# ---------------------------------------------------------------------------
APK_BIN="${APK_TOOLS:-}"

if [ -z "$APK_BIN" ]; then
	APK_MIRROR="${APK_MIRROR:-https://dl-cdn.alpinelinux.org/alpine/latest-stable/main/x86_64}"
	echo "==> downloading apk-tools-static from $APK_MIRROR"
	curl -fsSL --retry 3 --retry-delay 2 "$APK_MIRROR/APKINDEX.tar.gz" -o "$WORK/APKINDEX.tar.gz"
	APK_PKG_VER="$(tar -xOzf "$WORK/APKINDEX.tar.gz" APKINDEX | awk '
		BEGIN { RS=""; FS="\n"; done=0 }
		!done {
			found=0; ver="";
			for (i=1; i<=NF; i++) {
				if ($i == "P:apk-tools-static") found=1;
				if ($i ~ /^V:/) ver=substr($i, 3);
			}
			if (found && ver != "") { print ver; done=1 }
		}')"
	if [ -z "$APK_PKG_VER" ]; then
		echo "ERROR: apk-tools-static not found in APKINDEX" >&2
		exit 1
	fi
	curl -fsSL --retry 3 --retry-delay 2 \
		"$APK_MIRROR/apk-tools-static-${APK_PKG_VER}.apk" \
		-o "$WORK/apk-tools-static.apk"
	tar -xzf "$WORK/apk-tools-static.apk" -C "$WORK" sbin/apk.static
	chmod 0755 "$WORK/sbin/apk.static"
	APK_BIN="$WORK/sbin/apk.static"
fi

if [ ! -x "$APK_BIN" ]; then
	echo "ERROR: APK_TOOLS is not executable: $APK_BIN" >&2
	exit 1
fi
case "$("$APK_BIN" --version 2>/dev/null)" in
	apk-tools\ 3.*) ;;
	*)
		echo "ERROR: apk-tools >= 3.0 is required for 'apk mkpkg'" >&2
		exit 1
		;;
esac

APK_STAGE="$WORK/apk-stage"
mkdir -p "$APK_STAGE"
cp -a "$BASE/." "$APK_STAGE/"
chown -R 0:0 "$APK_STAGE"

APK_META="$APK_STAGE/lib/apk/packages"
mkdir -p "$APK_META"
(
	cd "$APK_STAGE"
	find . \( -type f -o -type l \) | sed 's|^\./|/|' | sort
) > "$WORK/apk-files.list"
mv "$WORK/apk-files.list" "$APK_META/$PKG_NAME.list"
: > "$APK_META/$PKG_NAME.conffiles"
: > "$APK_META/$PKG_NAME.conffiles_static"
while IFS= read -r f; do
	[ -n "$f" ] || continue
	echo "$f" >> "$APK_META/$PKG_NAME.conffiles"
	echo "$f $(sha256sum "$APK_STAGE$f" | awk '{print $1}')" >> "$APK_META/$PKG_NAME.conffiles_static"
done < "$ROOT/packaging/conffiles"
chmod 0644 "$APK_META"/*
chown -R 0:0 "$APK_META"
chmod 0755 "$APK_STAGE/lib" "$APK_STAGE/lib/apk" "$APK_META"

APK_OUT="$DIST/${PKG_NAME}-${VERSION}.apk"
echo "==> building $(basename "$APK_OUT")"
SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" "$APK_BIN" mkpkg \
	--info "name:$PKG_NAME" \
	--info "version:$VERSION" \
	--info "description:Automatic WAN/PON recovery after a configurable internet outage, with LuCI settings and status." \
	--info "arch:noarch" \
	--info "license:GPL-2.0" \
	--info "origin:luci-app-netwatch" \
	--info "maintainer:luci-app-netwatch contributors" \
	--info "depends:luci-base" \
	--script "post-install:$ROOT/packaging/post-install" \
	--script "post-upgrade:$ROOT/packaging/post-upgrade" \
	--script "pre-deinstall:$ROOT/packaging/pre-deinstall" \
	--script "post-deinstall:$ROOT/packaging/post-deinstall" \
	--files "$APK_STAGE" \
	--output "$APK_OUT"

APK_MAGIC="$(od -An -tx1 -N4 "$APK_OUT" | tr -d ' \n')"
if [ "$APK_MAGIC" != "41444264" ]; then
	echo "ERROR: $APK_OUT is not an APKv3/ADB package (magic=$APK_MAGIC)" >&2
	exit 1
fi

# ---------------------------------------------------------------------------
# ipk (opkg)
# ---------------------------------------------------------------------------
IPK_STAGE="$WORK/ipk-stage"
IPK_CONTROL="$WORK/ipk-control"
IPK_OUTER="$WORK/ipk-outer"
mkdir -p "$IPK_STAGE" "$IPK_CONTROL" "$IPK_OUTER"
cp -a "$BASE/." "$IPK_STAGE/"
chown -R 0:0 "$IPK_STAGE"

tar --owner=0 --group=0 --numeric-owner -czf "$WORK/data.tar.gz" -C "$IPK_STAGE" .
DATA_SIZE="$(gzip -dc "$WORK/data.tar.gz" | wc -c | tr -d ' ')"

cat > "$IPK_CONTROL/control" <<EOF
Package: $PKG_NAME
Version: $VERSION
Depends: luci-base
Source: luci-app-netwatch
SourceName: $PKG_NAME
License: GPL-2.0
Section: luci
SourceDateEpoch: $SOURCE_DATE_EPOCH
Maintainer: luci-app-netwatch contributors
Architecture: all
Installed-Size: $DATA_SIZE
Description: Automatic WAN/PON recovery after a configurable internet outage, with LuCI settings and status.
EOF

cp "$ROOT/packaging/conffiles" "$IPK_CONTROL/conffiles"
cp "$ROOT/packaging/post-install" "$IPK_CONTROL/postinst"
cp "$ROOT/packaging/pre-deinstall" "$IPK_CONTROL/prerm"
cp "$ROOT/packaging/post-deinstall" "$IPK_CONTROL/postrm"
chmod 0644 "$IPK_CONTROL/control" "$IPK_CONTROL/conffiles"
chmod 0755 "$IPK_CONTROL/postinst" "$IPK_CONTROL/prerm" "$IPK_CONTROL/postrm"
chown -R 0:0 "$IPK_CONTROL"

tar --owner=0 --group=0 --numeric-owner -czf "$WORK/control.tar.gz" -C "$IPK_CONTROL" .
printf '2.0\n' > "$IPK_OUTER/debian-binary"
cp "$WORK/data.tar.gz" "$IPK_OUTER/data.tar.gz"
cp "$WORK/control.tar.gz" "$IPK_OUTER/control.tar.gz"

IPK_OUT="$DIST/${PKG_NAME}_${VERSION}_all.ipk"
echo "==> building $(basename "$IPK_OUT")"
(
	cd "$IPK_OUTER"
	tar --owner=0 --group=0 --numeric-owner -czf "$IPK_OUT" \
		./debian-binary ./data.tar.gz ./control.tar.gz
)

# ---------------------------------------------------------------------------
# Checksums
# ---------------------------------------------------------------------------
(
	cd "$DIST"
	sha256sum "${PKG_NAME}-${VERSION}.apk" "${PKG_NAME}_${VERSION}_all.ipk" > sha256sums.txt
)

echo
echo "==> artifacts"
ls -lh "$APK_OUT" "$IPK_OUT" "$DIST/sha256sums.txt"
echo
cat "$DIST/sha256sums.txt"
