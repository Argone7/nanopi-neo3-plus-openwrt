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
openwrt_commit=60ec95f791f326cd8b0d011ed4e7b324e9f3a07b
kernel_series=6.18
device=friendlyarm_nanopi-neo3-plus
config="$repo_dir/config/openwrt-main.config"
target_dir=bin/targets/rockchip/armv8
image_name="openwrt-main-${openwrt_commit:0:12}-rockchip-armv8-$device-ext4-sd.img.gz"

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

git apply --whitespace=error-all "$repo_dir"/patches/*.patch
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
for option in "TARGET_rockchip_armv8_DEVICE_$device" TARGET_ROOTFS_EXT4FS USE_APK PER_FEED_REPO; do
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
if grep -qx 'CONFIG_TARGET_ROOTFS_SQUASHFS=y' .config; then
    echo 'The OpenWrt SD build must use ext4 only.' >&2
    exit 1
fi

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

images=("$target_dir"/*-"$device"-ext4-sd.img.gz)
if (( ${#images[@]} != 1 )); then
    echo 'Expected one NanoPi NEO3 Plus ext4 SD image.' >&2
    exit 1
fi
image=${images[0]}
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
        "U-Boot SHA-256 ${uboot_sha256%% *}" \
        "Kernel ABI $kernel_abi" > build-info.txt
    install -m 0644 "$repo_dir/config/feeds-main.conf" feeds.conf
    sha256sum -- "$image_name" build.config build-info.txt packages.manifest feeds.conf \
        kernel.config kernel.config.set kernel.vermagic Module.symvers > SHA256SUMS
)
