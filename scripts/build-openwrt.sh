#!/usr/bin/env bash
set -euo pipefail
umask 022

if (( $# != 2 )); then
    echo "Usage: $0 <u-boot-rockchip.bin> <output-directory>" >&2
    exit 2
fi

repo_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
uboot=$(realpath -e -- "$1")
output_dir=$(realpath -m -- "$2")
build_parent=${OPENWRT_BUILD_DIR:-${TMPDIR:-/tmp}}
jobs=${BUILD_JOBS:-$(nproc)}
openwrt_tag=v25.12.6
openwrt_commit=64900e756efa667774214f9c6b17c113222e01f7
packages_commit=093d551675b1119a06ef224d419905e8d6b2af1a
kernel_version=6.12.112
official_kernel_abi=5eacf764ba9415e5d7ff4aecb2e45c4d
device=friendlyarm_nanopi-neo3-plus
image_name=openwrt-${openwrt_tag#v}-rockchip-armv8-${device}-ext4-sd.img.gz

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
collect_diagnostics() {
    local diagnostic diagnostic_name
    mkdir -p -- "$output_dir/diagnostics"
    for diagnostic in .config tmp/neo3-kernel.config.target \
        tmp/neo3-kernel.config.override tmp/neo3-kernel.config.set \
        tmp/official-kernel.build.config tmp/official-kernel.target \
        tmp/official-kernel.override tmp/official-kernel.set; do
        if [[ -f "$source_dir/$diagnostic" ]]; then
            diagnostic_name=${diagnostic##*/}
            [[ $diagnostic_name != .config ]] || diagnostic_name=build.config
            cp -- "$source_dir/$diagnostic" "$output_dir/diagnostics/$diagnostic_name"
        fi
    done
    for diagnostic in "$source_dir"/build_dir/target-*/linux-rockchip_armv8/linux-"$kernel_version"/.config \
        "$source_dir"/build_dir/target-*/linux-rockchip_armv8/linux-"$kernel_version"/.config.set \
        "$source_dir"/build_dir/target-*/linux-rockchip_armv8/linux-"$kernel_version"/.vermagic; do
        if [[ -f "$diagnostic" ]]; then
            diagnostic_name=${diagnostic##*/}
            cp -- "$diagnostic" "$output_dir/diagnostics/kernel$diagnostic_name"
        fi
    done
}
trap 'status=$?; if (( status == 0 )); then rm -rf -- "$work_dir"; else printf "Build directory: %s\n" "$work_dir" >&2; collect_diagnostics || true; fi' EXIT

git -c core.autocrlf=false clone --quiet --depth 1 --single-branch \
    --branch "$openwrt_tag" https://github.com/openwrt/openwrt.git "$source_dir"
cd -- "$source_dir"
if [[ $(git rev-parse HEAD) != "$openwrt_commit" ]]; then
    echo "OpenWrt tag $openwrt_tag does not resolve to $openwrt_commit" >&2
    exit 1
fi

git apply --whitespace=error-all "$repo_dir"/patches/*.patch
install -m 0644 -- "$uboot" .nanopi-neo3-plus-u-boot-rockchip.bin
cp -a -- "$repo_dir/files" .
chmod 0755 -- files/etc/init.d/neo3-fan
mkdir -p -- files/etc/rc.d
ln -s -- ../init.d/neo3-fan files/etc/rc.d/S95neo3-fan
./scripts/feeds update -a
# This release feed needs the upstream stable fix for a recursive Kconfig
# dependency, even when luci-app-weechat is not selected. Keep its commit pinned.
# https://github.com/openwrt/packages/commit/9edff735c87c0955998e134164fd4bff8ad54b44
packages_patch="$repo_dir/feed-patches/packages/0001-weechat-fix-recursive-Kconfig-dependency.patch"
if [[ $(git -C feeds/packages rev-parse HEAD) != "$packages_commit" ]]; then
    echo "Expected packages feed commit $packages_commit before applying the weechat fix." >&2
    exit 1
fi
if ! git -C feeds/packages apply --check --whitespace=error-all "$packages_patch"; then
    echo 'The upstream weechat fix does not apply to the pinned packages feed.' >&2
    exit 1
fi
git -C feeds/packages apply --whitespace=error-all "$packages_patch"
./scripts/feeds update -i packages
./scripts/feeds install -a
# This unselected app still generates a self-dependency with the release's
# Kconfig metadata generator. Remove its feed link before scanning packages.
./scripts/feeds uninstall luci-app-weechat
if [[ -e package/feeds/luci/luci-app-weechat || -L package/feeds/luci/luci-app-weechat ]]; then
    echo 'Failed to remove the unused luci-app-weechat feed link.' >&2
    exit 1
fi

render_kernel_config() {
    local config_base=$1
    scripts/kconfig.pl '+' target/linux/generic/config-6.12 \
        target/linux/rockchip/armv8/config-6.12 > "$config_base.target"
    awk '/^(#[[:space:]]+)?CONFIG_KERNEL/{sub("CONFIG_KERNEL_","CONFIG_");print}' \
        .config >> "$config_base.target"
    printf '%s\n' '# CONFIG_KALLSYMS_EXTRA_PASS is not set' \
        '# CONFIG_KALLSYMS_ALL is not set' 'CONFIG_KALLSYMS_UNCOMPRESSED=y' \
        >> "$config_base.target"
    scripts/package-metadata.pl kconfig tmp/.packageinfo .config 6.12 > "$config_base.override"
    scripts/kconfig.pl 'm+' '+' "$config_base.target" /dev/null \
        "$config_base.override" > "$config_base.merged"
    grep -v INITRAMFS "$config_base.merged" > "$config_base.set"
    printf '%s\n' 'CONFIG_INITRAMFS_SOURCE=""' '# CONFIG_INITRAMFS_FORCE is not set' \
        '# CONFIG_INITRAMFS_PRESERVE_MTIME is not set' >> "$config_base.set"
}

# Render a reference from the release's pinned build settings using
# exactly the same sources and metadata. It is never used as the image config.
official_seed=tmp/official-kernel.seed
curl --fail --location --retry 3 --output "$official_seed" \
    https://downloads.openwrt.org/releases/25.12.6/targets/rockchip/armv8/config.buildinfo
printf '%s  %s\n' e411be5a75ad92c38b816d8e577d81e49ba362b47bbbeccec195a2ddb7f61ea7 \
    "$official_seed" | sha256sum --check --strict
cp -- "$official_seed" .config
make defconfig
cp -- .config tmp/official-kernel.build.config
render_kernel_config tmp/official-kernel

# feeds commands may refresh .config before all package definitions exist.
# Load the requested configuration only after the feed operations finish.
cp -- "$repo_dir/config/openwrt-25.12.6.config" .config
make defconfig
for option in "TARGET_rockchip_armv8_DEVICE_$device" TARGET_ROOTFS_EXT4FS VERSION_FILENAMES ALL_KMODS BUILDBOT PER_FEED_REPO; do
    if ! grep -qx "CONFIG_$option=y" .config; then
        echo "Missing required OpenWrt option CONFIG_$option" >&2
        exit 1
    fi
done
while IFS= read -r setting; do
    if [[ $setting == CONFIG_PACKAGE_*=y || $setting == CONFIG_PACKAGE_*=m || $setting == '# CONFIG_PACKAGE_'*' is not set' ]]; then
        if ! grep -Fxq -- "$setting" .config; then
            echo "Package selection was not retained: $setting" >&2
            exit 1
        fi
    fi
done < "$repo_dir/config/openwrt-25.12.6.config"
for package in kmod-hwmon-pwmfan luci-app-attendedsysupgrade attendedsysupgrade-common owut; do
    if grep -Fxq "CONFIG_PACKAGE_$package=y" .config; then
        echo "Excluded rootfs package selected by configuration defaults: $package" >&2
        exit 1
    fi
done
echo 'Selected image packages:'
grep '^CONFIG_PACKAGE_.*=y$' .config | LC_ALL=C sort
if grep -qx 'CONFIG_TARGET_ROOTFS_SQUASHFS=y' .config; then
    echo 'The OpenWrt SD build must use ext4 only.' >&2
    exit 1
fi

check_kernel_config() {
    local config_file=$1 option
    for option in HWMON PWM PWM_ROCKCHIP THERMAL THERMAL_OF \
        OF I2C_RK3X RTC_CLASS RTC_DRV_HYM8563 RTC_HCTOSYS RTC_SYSTOHC; do
        if ! grep -Fxq "CONFIG_$option=y" "$config_file"; then
            echo "Missing built-in kernel option CONFIG_$option in $config_file" >&2
            exit 1
        fi
    done
    grep -Fxq 'CONFIG_SENSORS_PWM_FAN=m' "$config_file"
    grep -Fxq '# CONFIG_KALLSYMS is not set' "$config_file"
    grep -Fxq 'CONFIG_RTC_HCTOSYS_DEVICE="rtc0"' "$config_file"
    grep -Fxq 'CONFIG_RTC_SYSTOHC_DEVICE="rtc0"' "$config_file"
}

check_kernel_abi() {
    local config_file=$1 abi
    abi=$(grep '=[ym]' "$config_file" | LC_ALL=C sort | md5sum)
    abi=${abi%% *}
    printf 'OpenWrt kernel ABI: %s (expected %s)\n' "$abi" "$official_kernel_abi"
    if [[ $abi != "$official_kernel_abi" ]]; then
        echo 'The effective kernel configuration does not match the official rockchip/armv8 ABI.' >&2
        return 1
    fi
}

# Reproduce Kernel/Configure/Default from the pinned kernel-defaults.mk,
# including its forced KALLSYMS entries and Kernel/SetNoInitramfs step.
# This computes the upstream ABI naturally before compiling the toolchain.
kernel_preflight=tmp/neo3-kernel.config
render_kernel_config "$kernel_preflight"
check_kernel_config "$kernel_preflight.set"
echo 'Official reference configuration:'
check_kernel_abi tmp/official-kernel.set
echo 'NanoPi NEO3 Plus configuration:'
if ! check_kernel_abi "$kernel_preflight.set"; then
    diff -u <(grep '=[ym]' tmp/official-kernel.set | LC_ALL=C sort) \
        <(grep '=[ym]' "$kernel_preflight.set" | LC_ALL=C sort) || true
    exit 1
fi
echo 'Official kernel ABI, built-in RTC and modular PWM fan preflight: PASS'

make -j"$jobs" download
make -j"$jobs" V=s

shopt -s nullglob
kernel_configs=(build_dir/target-*/linux-rockchip_armv8/linux-"$kernel_version"/.config)
if (( ${#kernel_configs[@]} != 1 )); then
    echo 'Expected one configured Linux kernel for the selected target.' >&2
    exit 1
fi
check_kernel_config "${kernel_configs[0]}"
kernel_dir=${kernel_configs[0]%/.config}
check_kernel_abi "$kernel_dir/.config.set"
if [[ $(cat "$kernel_dir/.vermagic") != "$official_kernel_abi" ]]; then
    echo 'The generated kernel .vermagic does not match the official ABI.' >&2
    exit 1
fi
if grep -Eq '(^|/)drivers/hwmon/pwm-fan[.]ko$' "$kernel_dir/modules.builtin"; then
    echo 'The PWM fan driver must be a module, not built into the kernel.' >&2
    exit 1
fi
test -s "$kernel_dir/drivers/hwmon/pwm-fan.ko"
grep -Eq '(^|/)drivers/rtc/rtc-hym8563[.]ko$' "$kernel_dir/modules.builtin"
root_dirs=(build_dir/target-*/root-rockchip)
if (( ${#root_dirs[@]} != 1 )); then
    echo 'Expected one root filesystem for the selected device.' >&2
    exit 1
fi
test ! -e "${root_dirs[0]}/lib/modules/$kernel_version/pwm-fan.ko"
test ! -e "${root_dirs[0]}/lib/apk/packages/kmod-hwmon-pwmfan.list"
echo 'Official kernel ABI, built-in RTC and PWM fan absent from rootfs: PASS'

image="bin/targets/rockchip/armv8/$image_name"
test -s "$image"
gzip -t -- "$image"

# Check the complete disk image, including the handoff from the U-Boot job.
python3 - "$image" "$uboot" <<'PY'
import gzip
import struct
import sys
from pathlib import Path

sector_size = 512
loader_offset = 64 * sector_size
loader = Path(sys.argv[2]).read_bytes()

with gzip.open(sys.argv[1], "rb") as image:
    mbr = image.read(sector_size)
    if len(mbr) != sector_size or mbr[510:] != b"\x55\xaa":
        raise SystemExit("Missing MBR signature")

    boot_lba, boot_sectors = struct.unpack_from("<II", mbr, 454)
    root_lba, root_sectors = struct.unpack_from("<II", mbr, 470)
    if (
        boot_lba != 65536
        or not boot_sectors
        or root_lba < boot_lba + boot_sectors
        or not root_sectors
        or loader_offset + len(loader) > boot_lba * sector_size
    ):
        raise SystemExit("Invalid OpenWrt SD partition layout")

    image.seek(loader_offset)
    if image.read(len(loader)) != loader:
        raise SystemExit("U-Boot artifact does not match the image at LBA 64")

    for label, lba in (("boot", boot_lba), ("root", root_lba)):
        image.seek(lba * sector_size + 1024)
        superblock = image.read(1024)
        # Verify the filesystem magic and the ext4 extents feature.
        if (
            len(superblock) != 1024
            or superblock[0x38:0x3A] != b"\x53\xef"
            or not (struct.unpack_from("<I", superblock, 0x60)[0] & 0x40)
        ):
            raise SystemExit(f"The {label} partition does not contain ext4")
PY

mkdir -p -- "$output_dir"
install -m 0644 -- "$image" "$output_dir/$image_name"
install -m 0644 -- .config "$output_dir/build.config"
manifests=(bin/targets/rockchip/armv8/*.manifest)
if (( ${#manifests[@]} != 1 )); then
    echo 'Expected one package manifest for the selected device.' >&2
    exit 1
fi
install -m 0644 -- "${manifests[0]}" "$output_dir/packages.manifest"
grep -Fxq "kernel - $kernel_version~$official_kernel_abi-r1" "$output_dir/packages.manifest"
if grep -Eq '^(kmod-hwmon-pwmfan|luci-app-attendedsysupgrade|attendedsysupgrade-common) - ' "$output_dir/packages.manifest"; then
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
    printf '%s\n' "OpenWrt $openwrt_tag $openwrt_commit" \
        "Packages feed $packages_commit + upstream fix 9edff735c87c0955998e134164fd4bff8ad54b44" \
        "U-Boot SHA-256 ${uboot_sha256%% *}" \
        "Kernel ABI $official_kernel_abi (official OpenWrt $openwrt_tag rockchip/armv8)" > build-info.txt
    sha256sum -- "$image_name" build.config build-info.txt packages.manifest \
        kernel.config kernel.config.set kernel.vermagic Module.symvers > SHA256SUMS
)
