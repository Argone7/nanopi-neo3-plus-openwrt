import json
import struct
import sys
from pathlib import Path


def has_ext4_superblock(image, offset):
    image.seek(offset + 1024)
    superblock = image.read(1024)
    return (
        len(superblock) == 1024
        and superblock[0x38:0x3A] == b"\x53\xef"
        and struct.unpack_from("<I", superblock, 0x60)[0] & 0x40
    )


image_path, loader_path, filesystem, metadata_path, board = sys.argv[1:]
loader = Path(loader_path).read_bytes()
metadata = json.loads(Path(metadata_path).read_text(encoding="utf-8"))
if board not in metadata["supported_devices"]:
    raise SystemExit(f"Sysupgrade metadata does not list {board}")

sector_size = 512
loader_offset = 64 * sector_size

with Path(image_path).open("rb") as image:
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
        or Path(image_path).stat().st_size < (root_lba + root_sectors) * sector_size
    ):
        raise SystemExit("Invalid OpenWrt SD partition layout")

    image.seek(loader_offset)
    if image.read(len(loader)) != loader:
        raise SystemExit("U-Boot artifact does not match the image at LBA 64")

    if not has_ext4_superblock(image, boot_lba * sector_size):
        raise SystemExit("The boot partition does not contain ext4")

    if filesystem == "ext4":
        if not has_ext4_superblock(image, root_lba * sector_size):
            raise SystemExit("The root partition does not contain ext4")
    elif filesystem == "squashfs":
        image.seek(root_lba * sector_size)
        if image.read(4) != b"hsqs":
            raise SystemExit("The root partition does not contain SquashFS")
    else:
        raise SystemExit(f"Unexpected root filesystem: {filesystem}")

print(f"Verified the {filesystem} image layout, bootloader and sysupgrade metadata")
