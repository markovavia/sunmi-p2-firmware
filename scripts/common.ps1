# Общие функции для всех скриптов прошивки Sunmi P2.
# Подключается через: . "$PSScriptRoot\common.ps1"

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$env:PYTHONIOENCODING = 'utf-8'   # русский вывод Python без кракозябр

$Root      = Split-Path -Parent $PSScriptRoot
$Work      = Join-Path $Root 'work'            # всё скачанное и временное (в .gitignore)
$Images    = Join-Path $Work 'images'          # распакованные образы разделов
$Backups   = Join-Path $Root 'backups'         # личные разделы аппарата (в .gitignore)
$Firmware  = Join-Path $Root 'firmware'
$Tools     = Join-Path $Root 'tools'
$MtkDir    = Join-Path $Work 'mtkclient'
$VenvPy    = Join-Path $Work 'venv\Scripts\python.exe'
$AdbExe    = Join-Path $Work 'platform-tools\adb.exe'

$Config    = Get-Content (Join-Path $Firmware 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json

foreach ($d in @($Work, $Images, $Backups)) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
}

function Say([string]$text, [string]$color = 'Gray') { Write-Host $text -ForegroundColor $color }
function Step([string]$text) { Write-Host ''; Write-Host "==> $text" -ForegroundColor Cyan }
function Fail([string]$text) { Write-Host ''; Write-Host "ОШИБКА: $text" -ForegroundColor Red; exit 1 }

function Confirm-Yes([string]$question) {
    $a = Read-Host "$question [да/нет]"
    return ($a -match '^(д|да|y|yes)$')
}

function Get-Sha256([string]$path) {
    return (Get-FileHash -Algorithm SHA256 -Path $path).Hash.ToLowerInvariant()
}

# Скачивает файл и сверяет SHA-256. Уже скачанный и правильный файл не качает заново.
function Get-Verified([string]$url, [string]$dest, [string]$sha256) {
    if ((Test-Path $dest) -and ((Get-Sha256 $dest) -eq $sha256)) { return }
    Say "  скачиваю $url"
    $tmp = "$dest.part"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing
    $got = Get-Sha256 $tmp
    if ($got -ne $sha256) {
        Remove-Item $tmp -Force
        Fail "контрольная сумма не совпала для $url`n  ожидалось $sha256`n  получено  $got"
    }
    Move-Item -Force $tmp $dest
}

# Запуск mtkclient. Все команды идут в ОДНОМ подключении (multi), чтобы не входить в BROM много раз.
# Имена файлов в командах — без пробелов: mtkclient запускается из папки $cwd.
function Invoke-Mtk([string[]]$commands, [string]$cwd, [string]$logName) {
    if (-not (Test-Path $VenvPy)) { Fail 'mtkclient не установлен. Сначала запустите scripts\prepare.ps1' }
    foreach ($c in $commands) { if ($c -match ';') { Fail "в команде не должно быть ';': $c" } }
    $joined = ($commands -join ';')
    $log = Join-Path $Work "$logName.log"
    Say ''
    Say '  Подключите терминал в режиме BROM:' Yellow
    Say '   1) выньте батарею (или выключите аппарат);' Yellow
    Say '   2) зажмите ФУНКЦИОНАЛЬНУЮ клавишу (над кнопкой питания);' Yellow
    Say '   3) не отпуская её, подключите USB-кабель к компьютеру;' Yellow
    Say '   4) отпустите клавишу, когда появится "Port - Device detected".' Yellow
    Say ''
    Push-Location $cwd
    try {
        & $VenvPy (Join-Path $MtkDir 'mtk.py') multi $joined 2>&1 | Tee-Object -FilePath $log
    } finally { Pop-Location }
    $text = Get-Content $log -Raw -Encoding UTF8
    if ($text -match '(?im)^.*(Failed to|Error: Couldn|Traceback|doesn''t exist|You need to give).*$') {
        Fail "mtkclient сообщил об ошибке: $($Matches[0].Trim())`nПолный журнал: $log"
    }
    return $text
}

# Размер eMMC из файла .state, который mtkclient пишет в рабочую папку после подключения.
function Get-FlashSize([string]$cwd) {
    $state = Join-Path $cwd '.state'
    if (-not (Test-Path $state)) { return $null }
    $j = Get-Content $state -Raw | ConvertFrom-Json
    return [int64]$j.flashsize
}

function Invoke-Adb([string[]]$adbArgs) {
    & $AdbExe @adbArgs
    if ($LASTEXITCODE -ne 0) { Fail "adb $($adbArgs -join ' ') завершился с ошибкой" }
}
