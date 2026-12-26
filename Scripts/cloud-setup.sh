#!/bin/bash
# Installs the X11 and Xft development files for the Linux build on a cloud machine without root rights.
# For Debian 13 on x64, with g++, pkgconf and the X11 and Xft runtime libraries already there.
# With root rights use the apt-get line of .github/workflows/desktop.yml instead.
set -eu
root="$HOME/one-linux"
mkdir -p "$root"
cd "$root"
while read -r hash path; do
  file=${path##*/}
  curl -fsSL "https://deb.debian.org/debian/pool/main/$path" -o "$file"
  echo "$hash  $file" | sha256sum -c -
  dpkg-deb -x "$file" .
done <<'PACKAGES'
530de60c9c6dadd997ae7d74eca2a41b25e849373a5ad5dcdb619aa05713d6e0  libx/libx11/libx11-dev_1.8.12-1_amd64.deb
98bdb10d271fa005b4f4b75721b1c57800353811157af036aed3e4501494ba66  x/xft/libxft-dev_2.3.6-1+b4_amd64.deb
6a6764500eb8171d3cd6d793c09902974f8ea87bd20c68d9eac5f1eeaf3fc407  x/xorgproto/x11proto-dev_2024.1-1_all.deb
55121741c44e03cbeb03dabb5721ded1341c987f055d7cae991de7431c9edfa6  libx/libxrender/libxrender-dev_0.9.12-1_amd64.deb
e7c533d87da316da3b127d136c0d1f0238a936c4b0797cb5ab67ebac3cf7151e  f/fontconfig/libfontconfig-dev_2.15.0-2.3_amd64.deb
7cf36283c8920451fe39435e24675bf4a354340c3fd107155af2bdf449f820df  f/freetype/libfreetype-dev_2.13.3+dfsg-1+deb13u2_amd64.deb
669949f8d5dff76616630d839b9047b76af553c62c376458094bd759f8fdb903  libx/libxcb/libxcb1-dev_1.17.0-2+b1_amd64.deb
1e29410af794a3d3790aab9fa0c1b0ec9324697502e982fce4dcdd4610ce3e8a  libx/libxau/libxau-dev_1.0.11-1_amd64.deb
bc845297d20cf63388c6b248d9ee169a3890347cb1c29bcd9f771684bf17b528  libx/libxdmcp/libxdmcp-dev_1.1.5-1_amd64.deb
b395471bf69087a18a6baa04d68a9d50497b20f8a2602d9729c7069f820bbe6b  b/bzip2/libbz2-dev_1.0.8-6_amd64.deb
c340b3a68d3e494290db3952293cbb64f01a8ea1ac75ae0ac6980a3418782415  libp/libpng1.6/libpng-dev_1.6.48-1+deb13u6_amd64.deb
PACKAGES
lib=usr/lib/x86_64-linux-gnu
ln -sfn /$lib/libX11.so.6.4.0 "$lib/"
ln -sfn /$lib/libXft.so.2.3.6 "$lib/"
cat > env.sh <<'ENV'
export PKG_CONFIG_SYSROOT_DIR="$HOME/one-linux" PKG_CONFIG_PATH="$HOME/one-linux/usr/lib/x86_64-linux-gnu/pkgconfig:$HOME/one-linux/usr/share/pkgconfig"
ENV
source env.sh
pkg-config --exists x11 xft
echo "Done. Next: source ~/one-linux/env.sh"
