# NanoPi NEO3 Plus — тестовый образ B без обхода VO

Эта ветка содержит контрольную сборку A/B для проверки сбоя RK3528 при
загрузке. Образ B собран на OpenWrt `main` с Linux 6.18.66 и U-Boot v2026.10.
Единственная правка исходников по сравнению с контрольным образом A —
удалён патч, который удерживает домен питания VO активным.

[Скачать тестовый образ B из GitHub Actions](https://github.com/Argone7/nanopi-neo3-plus-openwrt/actions/runs/47771777722/artifacts/16040209402).
В архиве находится ext4-образ `*-ext4-sd.img.gz` для записи на microSD.
Если архив истёк, см. [запуск сборки B](https://github.com/Argone7/nanopi-neo3-plus-openwrt/actions/runs/47771777722).

## Результат теста

На холодном старте без подключённого USB образ B остановился с
`Asynchronous SError Interrupt` до монтирования корневого раздела.
[Контрольный образ A с обходом VO](https://github.com/Argone7/nanopi-neo3-plus-openwrt/actions/runs/47688343285/artifacts/16006922893)
загрузился и распознал USB 2.0 и USB 3.0. Образ B предназначен для
воспроизведения этого сбоя.
