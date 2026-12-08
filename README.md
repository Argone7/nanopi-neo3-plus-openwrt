# NanoPi NEO3 Plus — A/B-тест с upstream DTS

Эта ветка собирает два ext4-образа для microSD на OpenWrt `main`
(`b3514a451f64`) с Linux 6.18.66 и общим U-Boot v2026.10.
В обоих образах используется [принятый DTS NEO3 Plus](https://github.com/torvalds/linux/commit/6782665f70d67c0541ca6a1619b1dd7ddaf70b53)
и общий `rk3528-nanopi.dtsi` из OpenWrt.

- `A-vo-on` включает обход перехода домена RK3528 VO в idle.
- `B-vo-off` собирает драйвер доменов питания без этого обхода.

[Сборки этой ветки в GitHub Actions](https://github.com/Argone7/nanopi-neo3-plus-openwrt/actions/workflows/build.yml?query=branch%3Aopenwrt-main-linux-6.18-upstream-dts-ab).
Каждый артефакт содержит образ `*-ext4-sysupgrade.img.gz`, `SHA256SUMS`,
`build-info.txt`, скомпилированный DTB и сведения о пакетах и ядре.

Для сравнения используй одинаковую microSD, питание и USB-периферию,
а UART-лог записывай с подачи питания. Начни с холодной загрузки без USB
и eMMC. Затем проверь USB 2.0, SuperSpeed и перезагрузку с подключённым
накопителем. В этом DTS алиас `mmc0` относится к eMMC, `mmc1` — к microSD.

## Локальная сборка

Собирай на Linux от обычного пользователя. Зависимости перечислены
в [workflow](.github/workflows/build.yml).

```bash
bash scripts/build-uboot.sh out/uboot
bash scripts/build-openwrt.sh out/uboot/u-boot-rockchip.bin out/A on
bash scripts/build-openwrt.sh out/uboot/u-boot-rockchip.bin out/B off
```
