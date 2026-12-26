# Полная установка по шагам. Запускается из flash.cmd.
#   flash.cmd              — спросит режим
#   flash.cmd -Mode Auto   — всё за минимум входов в BROM (2: копия и прошивка)
#   flash.cmd -Mode Manual — по шагам, каждая команда отдельным входом в BROM
#   flash.cmd -NoRoot      — без root (ядро без Magisk)
#   flash.cmd -NoAurora    — без магазина Aurora Store
#   (без -NoRoot/-NoAurora скрипт спросит вариант)

param(
    [ValidateSet('', 'Auto', 'Manual')]
    [string]$Mode = '',
    [switch]$NoRoot,
    [switch]$NoAurora
)

. "$PSScriptRoot\common.ps1"

function Run-Step([string]$script, [hashtable]$params = @{}) {
    & (Join-Path $PSScriptRoot $script) @params   # параметры по имени (массив передал бы их как текст)
    if ($LASTEXITCODE -ne 0) { Fail "шаг $script не выполнен" }
}

Say ''
Say '  Прошивка Sunmi P2 (T6900) — полная установка' Cyan
Say '  1) подготовка компьютера   2) резервная копия аппарата' Cyan
Say '  3) прошивка                4) настройка после загрузки' Cyan
Say ''
Say 'Все данные на аппарате будут стёрты. Серийный номер, IMEI и калибровка сохраняются.' Yellow
if (-not (Confirm-Yes 'Начинаем?')) { exit 0 }

if (-not $Mode) {
    Say ''
    Say 'Режим прошивки:' Cyan
    Say '  [1] Автоматический — всё сразу: 2 входа в BROM (копия и прошивка). Быстрее.' Cyan
    Say '  [2] Ручной — по шагам, как при восстановлении: перед каждой командой отдельный вход в BROM,' Cyan
    Say '      неудачный шаг можно повторить. Дольше, но всё под контролем.' Cyan
    $a = Read-Host 'Выберите 1 или 2'
    if ($a -eq '2') { $Mode = 'Manual' } else { $Mode = 'Auto' }
}
Say "Режим: $(@{ Auto = 'автоматический'; Manual = 'ручной' }[$Mode])" Green

if (-not ($PSBoundParameters.ContainsKey('NoRoot') -or $PSBoundParameters.ContainsKey('NoAurora'))) {
    Say ''
    Say 'Что поставить поверх стоковой прошивки (в любом варианте: установка APK из неизвестных источников,' Cyan
    Say 'без пароля на Настройки, OTA выключено, все приложения Sunmi на месте):' Cyan
    Say '  [1] root (Magisk) + магазин Aurora Store' Cyan
    Say '  [2] без root, с магазином Aurora Store' Cyan
    Say '  [3] без root и без Aurora Store — ближе всего к заводской' Cyan
    $a = Read-Host 'Выберите 1, 2 или 3'
    if ($a -eq '2') { $NoRoot = $true }
    elseif ($a -eq '3') { $NoRoot = $true; $NoAurora = $true }
}
Say ("Вариант: {0}, {1}" -f $(if ($NoRoot) { 'без root' } else { 'с root (Magisk)' }), $(if ($NoAurora) { 'без Aurora Store' } else { 'с Aurora Store' })) Green

Run-Step 'prepare.ps1'

Step 'Шаг 2 из 4: резервная копия (первое подключение в BROM)'
Run-Step 'backup.ps1' @{ Mode = $Mode }

Step 'Шаг 3 из 4: прошивка (второе подключение в BROM)'
Say 'Отключите USB-кабель и выньте батарею — сейчас понадобится снова войти в BROM.' Yellow
Read-Host 'Нажмите Enter, когда будете готовы' | Out-Null
Run-Step 'flash.ps1' @{ Mode = $Mode; NoRoot = [bool]$NoRoot }

Step 'Шаг 4 из 4: настройка'
Say 'Отключите кабель, вставьте батарею и включите аппарат. Пройдите мастер (язык, часовой пояс, Wi-Fi).' Yellow
Say 'Когда появится рабочий стол — подключите USB-кабель.' Yellow
Read-Host 'Нажмите Enter после подключения' | Out-Null
Run-Step 'setup.ps1' @{ NoRoot = [bool]$NoRoot; NoAurora = [bool]$NoAurora }

Say ''
Say 'Установка завершена.' Green
