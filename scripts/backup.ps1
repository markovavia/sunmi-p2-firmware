# Шаг 1. Резервная копия аппарата ДО прошивки.
# Снимает все разделы, кроме больших (system, userdata, cache, sunmi), таблицу разделов и preloader.
# Здесь лежат серийный номер, IMEI и калибровка радио — их нельзя взять ни из какого релиза.

param(
    [ValidateSet('Auto', 'Manual')]
    [string]$Mode = 'Auto',        # Auto — один вход в BROM; Manual — три шага, каждый отдельным входом
    [string]$DramPreloader = ''    # файл настроек памяти для mtkclient; по умолчанию — preloader из релиза
)

. "$PSScriptRoot\common.ps1"

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$dir = Join-Path $Backups $stamp
New-Item -ItemType Directory -Force -Path $dir | Out-Null

if (-not $DramPreloader) { Step 'Скачиваю из релиза файл настроек памяти (preloader, ~70 КБ)'; $DramPreloader = Get-ReleasePreloader }

Step "Резервная копия в $dir"
$steps = @(
    @{ title = 'Все разделы, кроме system, userdata, cache и sunmi'; cmd = 'rl parts --skip system,userdata,cache,sunmi' },
    @{ title = 'Таблица разделов';                                  cmd = 'ro 0x0 0x8000 pgpt.bin' },
    @{ title = 'Preloader (boot1)';                                 cmd = 'ro 0x0 0x40000 preloader_boot1.bin --parttype boot1' }
)
Write-ManualCommands $steps $dir (Join-Path $Work 'manual-backup-commands.txt') 'Резервная копия Sunmi P2 — те же шаги, что делает backup.ps1 -Mode Manual' $DramPreloader
Invoke-MtkSteps $steps $dir 'backup' $Mode @() $DramPreloader

$parts = Join-Path $dir 'parts'
foreach ($need in @('proinfo.bin', 'nvram.bin', 'nvdata.bin')) {
    if (-not (Test-Path (Join-Path $parts $need))) { Fail "в копии нет $need — копия неполная, прошивать нельзя" }
}
if ((Get-Item (Join-Path $dir 'pgpt.bin')).Length -ne 0x8000) { Fail 'таблица разделов прочитана не полностью' }

$serial = (& $VenvPy (Join-Path $Tools 'p2tool.py') serial (Join-Path $parts 'proinfo.bin')) | Select-Object -First 1
$size = Get-FlashSize $dir
@{ serial = $serial; flashsize = $size; created = $stamp } | ConvertTo-Json | Set-Content (Join-Path $dir 'info.json') -Encoding UTF8
Set-Content (Join-Path $Backups 'latest.txt') $stamp -Encoding ASCII

Say ''
Say "Копия готова. Серийный номер аппарата: $serial, eMMC: $size байт." Green
Say "Сохраните папку backups\$stamp в надёжном месте: без неё не восстановить IMEI и серийник." Yellow
