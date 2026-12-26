# Полная установка по шагам. Запускается из flash.cmd.

. "$PSScriptRoot\common.ps1"

function Run-Step([string]$script, [string[]]$extra = @()) {
    & (Join-Path $PSScriptRoot $script) @extra
    if ($LASTEXITCODE -ne 0) { Fail "шаг $script не выполнен" }
}

Say ''
Say '  Прошивка Sunmi P2 (T6900) — полная установка' Cyan
Say '  1) подготовка компьютера   2) резервная копия аппарата' Cyan
Say '  3) прошивка                4) настройка после загрузки' Cyan
Say ''
Say 'Все данные на аппарате будут стёрты. Серийный номер, IMEI и калибровка сохраняются.' Yellow
if (-not (Confirm-Yes 'Начинаем?')) { exit 0 }

Run-Step 'prepare.ps1'

Step 'Шаг 2 из 4: резервная копия (первое подключение в BROM)'
Run-Step 'backup.ps1'

Step 'Шаг 3 из 4: прошивка (второе подключение в BROM)'
Say 'Отключите USB-кабель и выньте батарею — сейчас понадобится снова войти в BROM.' Yellow
Read-Host 'Нажмите Enter, когда будете готовы' | Out-Null
Run-Step 'flash.ps1' $args

Step 'Шаг 4 из 4: настройка'
Say 'Отключите кабель, вставьте батарею и включите аппарат. Пройдите мастер (язык, часовой пояс, Wi-Fi).' Yellow
Say 'Когда появится рабочий стол — подключите USB-кабель.' Yellow
Read-Host 'Нажмите Enter после подключения' | Out-Null
Run-Step 'setup.ps1'

Say ''
Say 'Установка завершена.' Green
