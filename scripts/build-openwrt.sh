#!/usr/bin/env bash
set -euo pipefail
umask 022

if (( $# != 3 )); then
    echo "Usage: $0 <u-boot-rockchip.bin> <output-directory> <on|off>" >&2
    exit 2
fi

repo_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
uboot=$(realpath -e -- "$1")
output_dir=$(realpath -m -- "$2")
vo_workaround=$3
case "$vo_workaround" in
    on) variant=A-vo-on ;;
    off) variant=B-vo-off ;;
    *) echo 'The VO workaround must be on or off.' >&2; exit 2 ;;
esac
build_parent=${OPENWRT_BUILD_DIR:-${TMPDIR:-/tmp}}
jobs=${BUILD_JOBS:-$(nproc)}
openwrt_commit=b3514a451f64d230196cb691e0ec7c15b7364e04
kernel_series=6.18
device=friendlyarm_nanopi-neo3-plus
board=friendlyarm,nanopi-neo3-plus
board_dts=rk3528-nanopi-neo3-plus
upstream_dts_commit=6782665f70d67c0541ca6a1619b1dd7ddaf70b53
board_dts_blob=853aecbdaad02753ab47f91ff2f20cf5ac75c5d1
pmdomain_clk_fix=c671660ea0afeada9b6694a5a25a276bbb81e2dc
config="$repo_dir/config/openwrt-main.config"
target_dir=bin/targets/rockchip/armv8
image_prefix="openwrt-main-${openwrt_commit:0:12}-rockchip-armv8-$device-$variant-usb2phy-pmdomain-fixes-user-reset"

if [[ $(uname -s) != Linux || $EUID == 0 ]]; then
    echo 'Build OpenWrt as a non-root user on Linux.' >&2
    exit 2
fi
if ! [[ $jobs =~ ^[1-9][0-9]*$ ]]; then
    echo 'BUILD_JOBS must be a positive integer.' >&2
    exit 2
fi
test -s "$uboot"
mkdir -p -- "$build_parent"
build_parent=$(realpath -- "$build_parent")
if [[ $build_parent =~ [[:space:]] ]]; then
    echo 'OpenWrt requires OPENWRT_BUILD_DIR to be a path without spaces.' >&2
    exit 2
fi
work_dir=$(mktemp -d "$build_parent/nanopi-openwrt.XXXXXXXX")
source_dir="$work_dir/openwrt"
cleanup() {
    local status=$?
    if (( status == 0 )); then
        rm -rf -- "$work_dir"
    else
        printf 'Build directory: %s\n' "$work_dir" >&2
        if [[ -f "$source_dir/.config" ]]; then
            mkdir -p "$output_dir/diagnostics"
            cp -- "$source_dir/.config" "$output_dir/diagnostics/build.config"
        fi
    fi
}
trap cleanup EXIT

git init --quiet "$source_dir"
cd -- "$source_dir"
git config core.autocrlf false
git remote add origin https://github.com/openwrt/openwrt.git
git fetch --quiet --depth 1 origin "$openwrt_commit"
git checkout --quiet --detach FETCH_HEAD
test "$(git rev-parse HEAD)" = "$openwrt_commit"
grep -Fxq "KERNEL_PATCHVER:=$kernel_series" target/linux/rockchip/Makefile

port_patches=()
for patch in "$repo_dir"/patches/*.patch; do
    if [[ $vo_workaround == off && ${patch##*/} == 0004-rockchip-keep-rk3528-vo-active.patch ]]; then
        continue
    fi
    port_patches+=("$patch")
done
git apply --whitespace=error-all "${port_patches[@]}"
install -m 0644 -- "$uboot" .nanopi-neo3-plus-u-boot-rockchip.bin
cp -a -- "$repo_dir/files" .
chmod 0755 -- files/etc/init.d/neo3-fan
mkdir -p -- files/etc/rc.d
ln -s -- ../init.d/neo3-fan files/etc/rc.d/S95neo3-fan
install -m 0644 "$repo_dir/config/feeds-main.conf" feeds.conf
./scripts/feeds update -a
while IFS=' ^' read -r method feed url revision; do
    test "$method" = src-git
    test "$(git -C "feeds/$feed" rev-parse HEAD)" = "$revision"
done < feeds.conf
./scripts/feeds install -a

# feeds commands may refresh .config before all package definitions exist.
# Load the requested configuration only after the feed operations finish.
cp -- "$config" .config
make defconfig
for option in "TARGET_rockchip_armv8_DEVICE_$device" TARGET_ROOTFS_EXT4FS TARGET_ROOTFS_SQUASHFS USE_APK PER_FEED_REPO; do
    if ! grep -qx "CONFIG_$option=y" .config; then
        echo "Missing required OpenWrt option CONFIG_$option" >&2
        exit 1
    fi
done
while IFS= read -r setting; do
    if [[ $setting == CONFIG_PACKAGE_*=y || $setting == CONFIG_PACKAGE_*=m ]]; then
        if ! grep -Fxq -- "$setting" .config; then
            echo "Package selection was not retained: $setting" >&2
            exit 1
        fi
    fi
done < "$config"
for package in dnsmasq kmod-hwmon-pwmfan luci-app-attendedsysupgrade attendedsysupgrade-common owut; do
    if grep -Fxq "CONFIG_PACKAGE_$package=y" .config; then
        echo "Excluded rootfs package selected by configuration defaults: $package" >&2
        exit 1
    fi
done
echo 'Selected image packages:'
grep '^CONFIG_PACKAGE_.*=y$' .config | LC_ALL=C sort
make -j"$jobs" download
make -j"$jobs" V=s

shopt -s nullglob
kernel_configs=(build_dir/target-*/linux-rockchip_armv8/linux-"$kernel_series".*/.config)
if (( ${#kernel_configs[@]} != 1 )); then
    echo "Expected one configured Linux $kernel_series kernel." >&2
    exit 1
fi
kernel_dir=${kernel_configs[0]%/.config}
kernel_version=${kernel_dir##*/linux-}
kernel_abi=$(cat "$kernel_dir/.vermagic")
if ! [[ $kernel_abi =~ ^[0-9a-f]{32}$ ]]; then
    echo 'Invalid OpenWrt kernel ABI in .vermagic.' >&2
    exit 1
fi
grep -Fxq 'CONFIG_SENSORS_PWM_FAN=m' "$kernel_dir/.config"
test -s "$kernel_dir/drivers/hwmon/pwm-fan.ko"
grep -Eq '(^|/)drivers/rtc/rtc-hym8563[.]ko$' "$kernel_dir/modules.builtin"
for option in USB_DWC3_DUAL_ROLE USB_EHCI_HCD_PLATFORM USB_OHCI_HCD_PLATFORM; do
    grep -Fxq "CONFIG_$option=y" "$kernel_dir/.config"
done

kernel_dts="$kernel_dir/arch/arm64/boot/dts/rockchip/$board_dts.dts"
if [[ $(git hash-object "$kernel_dts") != "$board_dts_blob" ]]; then
    echo 'The board DTS differs from the accepted Linux DTS with the USER button patch applied.' >&2
    exit 1
fi
actual_vo=off
pmdomain_driver="$kernel_dir/drivers/pmdomain/rockchip/pm-domains.c"
if grep -Fq 'USB PHY probe deferral must not idle the RK3528 VO bus.' \
    "$pmdomain_driver"; then
    actual_vo=on
fi
if [[ $actual_vo != "$vo_workaround" ]]; then
    echo "Expected VO workaround $vo_workaround, found $actual_vo in the kernel source." >&2
    exit 1
fi
if ! grep -Fxq $'\tclk_bulk_put(i, pd->clks);' "$pmdomain_driver"; then
    echo 'Power-domain clock cleanup fix missing from the kernel source.' >&2
    exit 1
fi
usb2phy_driver="$kernel_dir/drivers/phy/rockchip/phy-rockchip-inno-usb2"
if ! grep -Fxq $'\tdisable_delayed_work_sync(&rport->otg_sm_work);' "$usb2phy_driver.c"; then
    echo 'USB2 PHY cleanup fix missing from the kernel source.' >&2
    exit 1
fi
test -s "$usb2phy_driver.o"
board_dtb="${kernel_dir%/*}/image-$board_dts.dtb"
test -s "$board_dtb"

mkdir -p -- "$output_dir"
image_names=()
for filesystem in ext4 squashfs; do
    images=("$target_dir"/*-"$device-$filesystem"-sysupgrade.img.gz)
    if (( ${#images[@]} != 1 )); then
        echo "Expected one NanoPi NEO3 Plus $filesystem sysupgrade image." >&2
        exit 1
    fi
    image=${images[0]}
    test -s "$image"

    # Validate the image contents without changing the original sysupgrade file.
    staging_dir/host/bin/fwtool -T -i "$work_dir/image.json" "$image" |
        gzip -dc > "$work_dir/image.img"
    python3 "$repo_dir/scripts/check-image.py" "$work_dir/image.img" "$uboot" \
        "$filesystem" "$work_dir/image.json" "$board"
    rm -- "$work_dir/image.img" "$work_dir/image.json"

    image_name="$image_prefix-$filesystem-sysupgrade.img.gz"
    install -m 0644 -- "$image" "$output_dir/$image_name"
    image_names+=("$image_name")
done
install -m 0644 -- "$board_dtb" "$output_dir/$board_dts.dtb"
install -m 0644 -- .config "$output_dir/build.config"
manifests=("$target_dir"/*.manifest)
if (( ${#manifests[@]} != 1 )); then
    echo 'Expected one package manifest for the selected device.' >&2
    exit 1
fi
install -m 0644 -- "${manifests[0]}" "$output_dir/packages.manifest"
grep -Eq "^kernel - $kernel_version~$kernel_abi-r[0-9]+$" "$output_dir/packages.manifest"
if grep -Eq '^(dnsmasq|kmod-hwmon-pwmfan|luci-app-attendedsysupgrade|attendedsysupgrade-common|owut) - ' "$output_dir/packages.manifest"; then
    echo 'An excluded package is present in the image manifest.' >&2
    exit 1
fi
install -m 0644 -- "$kernel_dir/.config" "$output_dir/kernel.config"
install -m 0644 -- "$kernel_dir/.config.set" "$output_dir/kernel.config.set"
install -m 0644 -- "$kernel_dir/.vermagic" "$output_dir/kernel.vermagic"
install -m 0644 -- "$kernel_dir/Module.symvers" "$output_dir/Module.symvers"
uboot_sha256=$(sha256sum -- "$uboot")
(
    cd -- "$output_dir"
    printf '%s\n' "OpenWrt main $openwrt_commit" \
        "Linux $kernel_version" \
        "Linux board DTS $upstream_dts_commit" \
        "USER button KEY_RESTART" \
        "VO workaround $actual_vo" \
        "USB2 PHY port work cleanup enabled" \
        "Rockchip power-domain clock cleanup $pmdomain_clk_fix" \
        "U-Boot SHA-256 ${uboot_sha256%% *}" \
        "Kernel ABI $kernel_abi" > build-info.txt
    install -m 0644 "$repo_dir/config/feeds-main.conf" feeds.conf
    sha256sum -- "${image_names[@]}" "$board_dts.dtb" build.config build-info.txt packages.manifest feeds.conf \
        kernel.config kernel.config.set kernel.vermagic Module.symvers > SHA256SUMS
)
