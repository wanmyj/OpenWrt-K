#!/usr/bin/env bash
set -euo pipefail

# WSL imports Windows paths with spaces. OpenWrt splits them into relative
# entries, which GNU find rejects when preparing the rootfs with -execdir.
if [[ -n ${WSL_DISTRO_NAME:-} ]]; then
  export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
fi

recipe=$(cd "$(dirname "$0")" && pwd)
output="$GITHUB_WORKSPACE/firmware"
source="$RUNNER_TEMP/openwrt"
mkdir -p "$output"
git clone --depth 1 --branch v25.12.7 https://github.com/openwrt/openwrt.git "$source"
cd "$source"
test "$(git rev-parse HEAD)" = 9b2171e9c4934faed2e074f9075c26686b55b505
printf 'openwrt %s\n' "$(git rev-parse HEAD)" > "$output/sources.txt"
printf 'recipe %s\n' "$GITHUB_SHA" >> "$output/sources.txt"

# Fetch only the selected external packages. Do not copy the shared files/
# directory, which contains defaults for the other router profiles.
fetch() {
  local name=$1 repo=$2 revision=$3 dir="$RUNNER_TEMP/$1"
  git init -q "$dir"
  git -C "$dir" fetch -q --depth 1 "https://github.com/$repo.git" "$revision"
  git -C "$dir" checkout -q --detach FETCH_HEAD
  test "$(git -C "$dir" rev-parse HEAD)" = "$revision"
  printf '%s %s\n' "$repo" "$revision" >> "$output/sources.txt"
}
fetch turboacc chenmozhijin/turboacc c482c5af783aef8069cde6745bac13f19863732f
fetch nikki nikkinikki-org/OpenWrt-nikki 2f47af550bc2562f103b4966f494e456b0e0b931
fetch passwall2 Openwrt-Passwall/openwrt-passwall2 b24099c6285144ab0d09e6d8f7696d61a911f790
fetch passwall-packages Openwrt-Passwall/openwrt-passwall-packages dbfcde844f84613eb6af24fbc4d59623bb5cbd6b
fetch argon jerrykuku/luci-theme-argon 2480bac3c54b6dddcbef463b7bb106230deac9ae
fetch argon-config jerrykuku/luci-app-argon-config 9f096c916c16be8075610dd137d3b18982f81f1e
fetch wrtbwmon brvphoenix/wrtbwmon f82f9b393842d2113c3253a4902af50bfc757e1a
fetch wrtbwmon-ui brvphoenix/luci-app-wrtbwmon f1b59b2309a0bc45511a1e7432c6c72f080a47d7
fetch immortal-luci immortalwrt/luci 5dac2a419ba34bf1c300a7aa54e0afc09489515d
fetch immortal-packages immortalwrt/packages d9d90fbce5d96da98e82d631cdc9601fca70882b

grep -E '^src-git (packages|luci) ' feeds.conf.default > feeds.conf
./scripts/feeds update -a
for feed in packages luci; do
  printf '%s %s\n' "$feed" "$(git -C "feeds/$feed" rev-parse HEAD)" >> "$output/sources.txt"
done
# The installed FTP service uses ImmortalWrt's UCI schema and wrapper.
mv feeds/packages/net/vsftpd "$RUNNER_TEMP/stock-vsftpd"
cp -a "$RUNNER_TEMP/immortal-packages/net/vsftpd" feeds/packages/net/
# Avoid unrelated feed packages with recursive Kconfig dependencies.
mapfile -t packages < <(sed -n 's/^CONFIG_PACKAGE_\([^=]*\)=y$/\1/p' "$recipe/firmware.config" |
  grep -Ev '^(luci-theme-argon|luci-app-(argon-config|nikki|passwall2.*|openvpn-server|vsftpd|wrtbwmon)|luci-i18n-(nikki|passwall2)-zh-cn|nikki|mihomo-meta|wrtbwmon|kmod-nft-fullcone|dnsmasq_full_nftset)$')
./scripts/feeds install "${packages[@]}" golang golang1.26 golang1.27 yq \
  coreutils coreutils-base64 coreutils-nohup coreutils-timeout libuci-lua lua \
  luci-compat luci-lib-jsonc lyaml resolveip unzip ucode-mod-fs v2ray-geoip v2ray-geosite xray-core \
  uclient-fetch wget-ssl jsonfilter ucode-mod-math haproxy nginx-mod-luci \
  luci-app-openvpn luci-app-package-manager luci-mod-admin-full luci-theme-bootstrap \
  luci-i18n-base-zh-cn luci-i18n-firewall-zh-cn luci-i18n-package-manager-zh-cn

mkdir -p package/gl-mt6000
add_package() {
  local path=$1 name=$2
  test -f "$path/Makefile"
  mkdir -p "package/gl-mt6000/$name"
  git -C "$path" archive --format=tar HEAD ./ | tar -xf - -C "package/gl-mt6000/$name"
}
for pkg in nikki luci-app-nikki mihomo-meta; do
  add_package "$RUNNER_TEMP/nikki/$pkg" "$pkg"
done
add_package "$RUNNER_TEMP/passwall2/luci-app-passwall2" luci-app-passwall2
for pkg in chinadns-ng geoview tcping; do
  add_package "$RUNNER_TEMP/passwall-packages/$pkg" "$pkg"
done
add_package "$RUNNER_TEMP/argon" luci-theme-argon
add_package "$RUNNER_TEMP/argon-config" luci-app-argon-config
add_package "$RUNNER_TEMP/wrtbwmon/wrtbwmon" wrtbwmon
add_package "$RUNNER_TEMP/wrtbwmon-ui/luci-app-wrtbwmon" luci-app-wrtbwmon
for pkg in luci-app-openvpn-server luci-app-vsftpd; do
  add_package "$RUNNER_TEMP/immortal-luci/applications/$pkg" "$pkg"
  sed -i 's|^include ../../luci.mk$|include $(TOPDIR)/feeds/luci/luci.mk|' "package/gl-mt6000/$pkg/Makefile"
done

# APK requires a single owner for /etc/config/openvpn. Keep LuCI's myvpn
# defaults in the conffile installed by openvpn-openssl.
vpn_config=package/gl-mt6000/luci-app-openvpn-server/root/etc/config/openvpn
vpn_defaults=feeds/packages/net/openvpn/files/openvpn.config
test -f "$vpn_defaults"
grep -Fxq "config openvpn 'myvpn'" "$vpn_config"
mv "$vpn_config" "$vpn_defaults"

# Use the exact FullCone patch set for this release, with no fallback to
# a different firewall4, nftables or libnftnl version.
turbo="$RUNNER_TEMP/turboacc"
add_package "$turbo/nft-fullcone" nft-fullcone
grep -Fxq 'KERNEL_PATCHVER:=6.12' target/linux/mediatek/Makefile
cp "$turbo/hack-6.12/952-add-net-conntrack-events-support-multiple-registrant.patch" target/linux/generic/hack-6.12/
printf '\n# CONFIG_NF_CONNTRACK_CHAIN_EVENTS is not set\n' >> target/linux/generic/config-6.12
replace_package() {
  local path=$1 key=$2 name=${1##*/} version
  version=$(sed -n "s/^$key:=//p" "$path/Makefile")
  test -f "$turbo/$name-$version/$name/Makefile"
  mv "$path" "$RUNNER_TEMP/stock-$name"
  cp -a "$turbo/$name-$version/$name" "$path"
}
replace_package package/network/config/firewall4 PKG_SOURCE_VERSION
replace_package package/network/utils/nftables PKG_VERSION
replace_package package/libs/libnftnl PKG_VERSION

cp "$recipe/firmware.config" .config
# OpenWrt rules.mk sets CCACHE_DIR from .config, overriding the environment.
printf 'CONFIG_CCACHE_DIR="%s"\n' "$RUNNER_TEMP/ccache" >> .config
make defconfig
grep -Fxq 'CONFIG_USE_APK=y' .config
grep -Fxq "CONFIG_CCACHE_DIR=\"$RUNNER_TEMP/ccache\"" .config
grep -Fxq 'CONFIG_TARGET_mediatek_filogic_DEVICE_glinet_gl-mt6000=y' .config
./scripts/diffconfig.sh | grep -E '^CONFIG_(PACKAGE_(luci-app|luci-i18n|nikki|mihomo|kmod-nft|wpad|ddns|samba|nginx|openvpn|vsftpd|docker)|KERNEL_CGROUP)' || true
while IFS= read -r entry; do
  if ! grep -Fxq "$entry" .config; then
    echo "Missing required setting: $entry" >&2
    exit 1
  fi
done < <(grep -E '^CONFIG_(PACKAGE_(luci-app-nikki|luci-i18n-nikki-zh-cn|nikki|mihomo-meta|luci-app-passwall2|kmod-nft-fullcone|kmod-nft-offload|wpad-mbedtls|openvpn-openssl|luci-app-dockerman|ddns-scripts-dnspod-v3|luci-app-wrtbwmon|vsftpd|luci-app-vsftpd)|KERNEL_(CGROUPS|CGROUP_PIDS|MEMCG|CGROUP_SCHED|CFS_BANDWIDTH))=y' "$recipe/firmware.config")

make download -j8
df -h .
if ! make -j"${BUILD_JOBS:-$(nproc)}" BUILD_LOG=1 2>&1 | tee build.log; then
  echo 'Parallel build failed; retrying with one job for diagnostics.'
  make -j1 V=s BUILD_LOG=1 2>&1 | tee -a build.log | tail -n 120
fi
target=bin/targets/mediatek/filogic
image=glinet_gl-mt6000-squashfs-sysupgrade.bin
manifest=mediatek-filogic.manifest
cp "$target"/*"$image" "$target"/*"$manifest" "$output/"
cp .config "$output/config.buildinfo"
cd "$output"
for pkg in firewall4 dnsmasq-full ppp-mod-pppoe wpad-mbedtls kmod-mt7915e kmod-nft-fullcone kmod-nft-offload   nikki mihomo-meta luci-app-nikki luci-i18n-nikki-zh-cn luci-app-passwall2 xray-core   luci-nginx nginx-ssl luci-theme-argon luci-app-argon-config luci-i18n-base-zh-cn   ddns-scripts-dnspod-v3 udpxy openvpn-openssl openvpn-easy-rsa luci-app-openvpn-server   samba4-server miniupnpd-nftables vsftpd luci-app-vsftpd ttyd wrtbwmon luci-app-wrtbwmon docker dockerd; do
  grep -q "^$pkg - " *"$manifest" || { echo "Missing package: $pkg"; exit 1; }
done
tar -tf *"$image" > image-contents.txt
for part in kernel root; do
  grep -Fxq "sysupgrade-glinet_gl-mt6000/$part" image-contents.txt
done
"$source/staging_dir/host/bin/fwtool" -i metadata.json *"$image"
python3 -c 'import json; m=json.load(open("metadata.json")); assert "glinet,gl-mt6000" in m["supported_devices"]; assert m["version"]["target"] == "mediatek/filogic"'
sha256sum *"$image" *"$manifest" config.buildinfo sources.txt metadata.json image-contents.txt > SHA256SUMS
cat SHA256SUMS
