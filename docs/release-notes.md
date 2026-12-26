Стоковая прошивка Sunmi P2 (T6900), Android 7.1.1 B1691, с разблокировкой: установка любых приложений, без пароля
на Настройки и без защитного режима Sunmi; по желанию — root (Magisk 30.7) и магазин Aurora Store.
Варианты без root и без Aurora: `flash.cmd -NoRoot` и `flash.cmd -NoRoot -NoAurora` (ядро без Magisk скрипт собирает
сам из `boot.bin` этого релиза).

Ставить через `flash.cmd` из репозитория: скрипт сам скачает эти файлы и проверит контрольные суммы из `manifest.json`.

- Образы сняты с рабочего аппарата 2026-12-26 и проверены на реальном терминале.
- Подходит для большинства Sunmi P2 (T6900) с eMMC 8 ГБ. Перед прошивкой скрипт делает полную резервную копию.

В релизе **нет личных разделов** (серийный номер, IMEI, калибровка) — они берутся из резервной копии вашего аппарата.
`userdata` и `cache` — пустые.

Каждый раздел — отдельный архив: можно взять только утерянный (`scripts\write-partition.ps1 -Partition <имя>`).
Для `proinfo` есть шаблон без серийника `proinfo_template.bin` — серийник с наклейки вписывается скриптом (`-Serial`).

---

**English.** Stock Sunmi P2 (T6900) firmware, Android 7.1.1 B1691, with the restrictions removed: install any app,
no password on Settings, no Sunmi security mode; root (Magisk 30.7) and the Aurora Store are optional
(`flash.cmd -NoRoot`, `flash.cmd -NoRoot -NoAurora`). Install it with `flash.cmd` from the repository: the script
downloads these files and verifies the checksums from `manifest.json`. Tested on a real terminal; fits most P2 units
with 8 GB eMMC. The release contains **no personal partitions** (serial number, IMEI, calibration) — they come from
your device's backup; `userdata` and `cache` are empty. Each partition is a separate archive
(`scripts\write-partition.ps1 -Partition <name>`); `proinfo_template.bin` is a `proinfo` template without a serial
number — the script writes the serial from the sticker into it (`-Serial`).
