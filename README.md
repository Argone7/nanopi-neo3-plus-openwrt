# OpenWrt для NanoPi NEO3 Plus

Ветка `openwrt-main-linux-6.18` собирает образы ext4 и SquashFS для microSD
на базе OpenWrt `main` с Linux 6.18.66, U-Boot v2026.10 и исправлением VO.
Оба файла `*-sysupgrade.img.gz` содержат полные образы диска с метаданными
OpenWrt. Образы и `SHA256SUMS` доступны в артефакте
`nanopi-neo3-plus-openwrt-main-6.18-ext4-squashfs-*` успешного запуска
[GitHub Actions](https://github.com/Argone7/nanopi-neo3-plus-openwrt/actions/workflows/build.yml?query=branch%3Aopenwrt-main-linux-6.18).
Скрипты локальной сборки в конце документа тоже используют эту базу.

Файл `packages.manifest` содержит состав сборки, а `kernel.vermagic` —
её ABI ядра. Для дополнительных `kmod` требуется совпадающий ABI.
Результаты испытаний на плате и сведения о релизе ниже относятся к 25.12.6.

## Релиз OpenWrt 25.12.6

Неофициальный порт OpenWrt для FriendlyElec NanoPi NEO3 Plus на RK3528A.
Образ предназначен для первоначальной записи на **microSD**. Загрузочный и
корневой разделы используют **ext4**; образы SquashFS не собираются.

Используются OpenWrt v25.12.6, Linux 6.12.112 и U-Boot v2026.07.

Готовая сборка: [релиз v25.12.6-neo3-plus-r2](https://github.com/Argone7/nanopi-neo3-plus-openwrt/releases/tag/v25.12.6-neo3-plus-r2).

- [Скачать ext4-образ для microSD (.img.gz)](https://github.com/Argone7/nanopi-neo3-plus-openwrt/releases/download/v25.12.6-neo3-plus-r2/openwrt-25.12.6-rockchip-armv8-friendlyarm_nanopi-neo3-plus-ext4-sd.img.gz)
- [Контрольные суммы SHA-256](https://github.com/Argone7/nanopi-neo3-plus-openwrt/releases/download/v25.12.6-neo3-plus-r2/SHA256SUMS)

## Состояние аппаратной поддержки

| Компонент | Состояние |
| --- | --- |
| microSD | Включена: 4-битная шина, SDR104 с пределом 150 МГц |
| Gigabit Ethernet | Включены GMAC1 и PHY RTL8211F |
| UART0 | Консоль настроена на **1500000, 8N1**. Подключение к UART на плате пока не проверялось. |
| USB Type-A | Включён режим USB 3.0 host/SuperSpeed с поддержкой USB 2.0 |
| eMMC | Включена в Linux и SPL/U-Boot: 8-битная шина, HS200 до 200 МГц, питание VCC 3,3 В и VCCQ 1,8 В. Работа с модулем и загрузка с eMMC на плате пока не проверялись. |
| RTC | Включён HYM8563 на I²C1, адрес `0x51`; драйвер встроен в ядро, `hwclock` присутствует в образе. **Не тестировалось** |
| Вентилятор | Настроено автоматическое управление через PWM4, 20 кГц; драйвер собран как модуль (`CONFIG_SENSORS_PWM_FAN=m`), `kmod-hwmon-pwmfan` не предустановлен. После установки драйвера: пороги 55/65/75 °C, уровни ШИМ 0/128/192/255, гистерезис 5 °C. Двухконтактный разъём не предоставляет измерение RPM. **Не тестировалось** |

### Поддержка eMMC

В SPL, U-Boot и отдельном DTB ядра Linux контроллер eMMC включён.
Узел `/soc/mmc@ffbf0000` (`&sdhci`) имеет `status = "okay"`;
настроены 8-битная шина, HS200 до 200 МГц и питание VCC 3,3 В / VCCQ 1,8 В.
В Linux microSD сохраняет alias `mmc0`, а eMMC использует `mmc1`.

Обнаружение модуля, чтение и запись, самостоятельная загрузка с eMMC и
перезагрузка на плате пока не проверялись.

## Пакеты по сравнению со стандартным набором

Для сравнения используются `default_packages` из
[официального профиля платформы OpenWrt 25.12.6 rockchip/armv8](https://downloads.openwrt.org/releases/25.12.6/targets/rockchip/armv8/profiles.json)
и пакеты `luci`, `luci-app-attendedsysupgrade`, которые добавляет
[Firmware Selector](https://firmware-selector.openwrt.org/config.js).
Официального профиля NanoPi NEO3 Plus в этом релизе нет.

Стандартные системные и сетевые пакеты сохраняются: в частности, Dropbear,
firewall4/nftables, netifd, PPP/PPPoE, DHCPv6 и пакетный менеджер APK.

| Категория | Отличие от указанной базы |
| --- | --- |
| DNS/DHCP | `dnsmasq` заменён на `dnsmasq-full`. |
| Веб-интерфейс | Сохранён стандартный `luci` с его зависимостями. Интерфейс Attended Sysupgrade (`luci-app-attendedsysupgrade`) исключён из сборки. |
| USB-модемы | Добавлены протоколы LuCI, утилиты управления модемами и USB-драйверы, перечисленные ниже. |
| Расширение раздела | Добавлены `parted`, `losetup`, `resize2fs`, `blkid` и файл `/etc/expand-root.sh`. |
| Базовые утилиты уже входят в стандартный набор | `e2fsprogs` и `partx-utils` входят в стандартный набор rockchip/armv8 и сохранены. |

Текущий проверенный образ содержит **165 пакетов с учётом зависимостей**.
Исключены `luci-app-attendedsysupgrade`, `owut`,
`attendedsysupgrade-common` и `rpcd-mod-rpcsys`.
Остальной веб-интерфейс LuCI сохранён.

### ABI ядра и установка драйвера вентилятора

ABI ядра совпадает с официальной сборкой OpenWrt 25.12.6 rockchip/armv8:
`5eacf764ba9415e5d7ff4aecb2e45c4d`.
В APK уже настроен официальный репозиторий модулей для этого ABI:

```text
https://downloads.openwrt.org/releases/25.12.6/targets/rockchip/armv8/kmods/6.12.112-1-5eacf764ba9415e5d7ff4aecb2e45c4d/packages.adb
```

Для установки драйвера вентилятора выполните от root:

```sh
apk update && apk add kmod-hwmon-pwmfan && reboot
```

После перезагрузки модуль загружается автоматически, а скрипт платы
настраивает режим остановки вентилятора. RTC использует встроенный драйвер.

### Набор для USB-модемов

| Режим | Интерфейс LuCI | Утилиты и основные драйверы |
| --- | --- | --- |
| QMI | `luci-proto-qmi` | `uqmi`, `kmod-usb-net-qmi-wwan`, `kmod-usb-wdm` |
| MBIM | `luci-proto-mbim` | `umbim`, `kmod-usb-net-cdc-mbim` |
| NCM | `luci-proto-ncm` | `comgt-ncm`, `kmod-usb-net-cdc-ncm`, `kmod-usb-net-huawei-cdc-ncm` |
| PPP через последовательный порт модема | `luci-proto-3g` | `comgt`, `chat`, `kmod-usb-serial-option`, `kmod-usb-serial-wwan`; базовый `ppp` сохранён |

Дополнительно явно выбраны:

```text
kmod-usb-net-rndis
kmod-usb-acm
kmod-usb-serial-qualcomm
kmod-usb-serial-sierrawireless
usb-modeswitch
```

Основные общие зависимости: `wwan`, `libusb-1.0-0`, `kmod-usb-common`,
`kmod-usb-core`, `kmod-usb-net`, `kmod-usb-net-cdc-ether` и `kmod-usb-serial`.

### Расширение корневого раздела

В образ включён [скрипт OpenWrt expand_root](https://openwrt.org/docs/guide-user/advanced/expand_root)
как `/etc/expand-root.sh`. Его копия в проекте:
[files/etc/expand-root.sh](files/etc/expand-root.sh).
Необходимые `parted`, `losetup`, `resize2fs`, `blkid` и `e2fsprogs` присутствуют.

Расширение не запускается автоматически при первом включении. Для запуска
по SSH от root выполните:

```sh
cd / && sh /etc/expand-root.sh && sh /etc/uci-defaults/70-rootpt-resize
```

Скрипт устанавливает обработчики расширения раздела и файловой системы,
после чего выполняются две перезагрузки.

## Запись образа и первый запуск

Для проверки только образа скачайте `.img.gz` и `SHA256SUMS` в одну папку.
До распаковки образа выполните:

```sh
grep 'ext4-sd[.]img[.]gz$' SHA256SUMS | sha256sum -c -
```

Полный набор релиза — 9 файлов: образ `.img.gz`, `SHA256SUMS`, `build.config`,
`packages.manifest`, `build-info.txt`, `kernel.config`, `kernel.config.set`,
`kernel.vermagic` и `Module.symvers`. Если скачаны все файлы, проверьте
восемь записей из `SHA256SUMS` командой:

```sh
sha256sum -c SHA256SUMS
```

Запишите файл `*-ext4-sd.img.gz` на microSD утилитой записи дисковых образов.
Если утилита не поддерживает gzip, сначала распакуйте `.img.gz` в `.img`.
Это образ для первоначальной записи носителя; обновление через sysupgrade
этого порта пока не проверялось.

По стандартным настройкам Rockchip единственный Ethernet-порт назначается
в LAN: адрес платы `192.168.1.1/24`, на LAN работает DHCP. Для доступа можно
использовать веб-интерфейс `http://192.168.1.1/` или SSH. Задайте пароль root
через LuCI или командой `passwd`.

## Локальная сборка

Сборка выполняется в Linux от обычного пользователя. Для Ubuntu 24.04 x86-64
зависимости перечислены в [.github/workflows/build.yml](.github/workflows/build.yml).
Исходникам OpenWrt требуется регистрозависимая файловая система и путь без
пробелов; в WSL используйте файловую систему дистрибутива.

```bash
bash scripts/build-uboot.sh out/uboot
bash scripts/build-openwrt.sh out/uboot/u-boot-rockchip.bin out/firmware
```

`UBOOT_BUILD_DIR` и `OPENWRT_BUILD_DIR` задают каталоги временной сборки,
`BUILD_JOBS` — число параллельных процессов. При ошибке сборки OpenWrt
скрипт сохраняет рабочий каталог и выводит его путь для диагностики.
