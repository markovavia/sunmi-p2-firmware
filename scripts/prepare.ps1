# Шаг 0. Готовит компьютер: Python-окружение с mtkclient, драйвер UsbDk, adb.
# Повторный запуск безопасен: уже установленное пропускается.

. "$PSScriptRoot\common.ps1"

Step 'Проверяю Python'
$py = Get-Command python -ErrorAction SilentlyContinue
$ver = $null
if ($py) { $ver = & python -c "import sys;print('%d.%d'%sys.version_info[:2])" 2>$null }
if (-not $ver -or [version]$ver -lt [version]'3.9') {
    Say '  Python 3.9+ не найден.' Yellow
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        if (Confirm-Yes '  Установить Python 3.11 через winget?') {
            winget install -e --id Python.Python.3.11 --accept-package-agreements --accept-source-agreements
            Fail 'Python установлен. Закройте это окно и запустите flash.cmd ещё раз.'
        }
    }
    Fail 'Установите Python 3.11 с https://www.python.org/downloads/ (галочка "Add python.exe to PATH") и запустите снова.'
}
Say "  Python $ver — ок" Green

Step 'Устанавливаю mtkclient (закреплённая версия)'
$t = $Config.tools.mtkclient
if (-not (Test-Path (Join-Path $MtkDir 'mtk.py'))) {
    $zip = Join-Path $Work 'mtkclient.zip'
    Get-Verified $t.url $zip $t.sha256
    $tmp = Join-Path $Work 'mtkclient_unzip'
    if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
    Expand-Archive -Path $zip -DestinationPath $tmp
    if (Test-Path $MtkDir) { Remove-Item -Recurse -Force $MtkDir }
    Move-Item (Join-Path $tmp $t.folder) $MtkDir
    Remove-Item -Recurse -Force $tmp
}
if (-not (Test-Path $VenvPy)) {
    & python -m venv (Join-Path $Work 'venv')
    if ($LASTEXITCODE -ne 0) { Fail 'не удалось создать виртуальное окружение Python' }
}
& $VenvPy -m pip install --disable-pip-version-check -q @($t.pip)
if ($LASTEXITCODE -ne 0) { Fail 'pip не смог установить зависимости mtkclient' }
& $VenvPy (Join-Path $MtkDir 'mtk.py') multi --help *> $null
if ($LASTEXITCODE -ne 0) { Fail 'mtkclient не запускается' }
Say '  mtkclient — ок' Green

Step 'Проверяю драйвер UsbDk (нужен mtkclient для BROM)'
if (Get-Service -Name UsbDk -ErrorAction SilentlyContinue) {
    Say '  UsbDk уже установлен' Green
} else {
    $msi = Join-Path $Work 'UsbDk.msi'
    Get-Verified $Config.tools.usbdk.url $msi $Config.tools.usbdk.sha256
    Say '  Сейчас Windows попросит права администратора для установки драйвера.' Yellow
    $p = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qb" -Verb RunAs -Wait -PassThru
    if ($p.ExitCode -ne 0) { Fail "установка UsbDk завершилась с кодом $($p.ExitCode)" }
    Say '  UsbDk установлен. Если mtkclient не увидит аппарат — перезагрузите компьютер.' Green
}

Step 'Проверяю adb (Android platform-tools)'
if (-not (Test-Path $AdbExe)) {
    $zip = Join-Path $Work 'platform-tools.zip'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $Config.tools.platform_tools.url -OutFile $zip -UseBasicParsing
    Expand-Archive -Path $zip -DestinationPath $Work -Force
    Remove-Item $zip
}
Say '  adb — ок' Green

Say ''
Say 'Компьютер готов.' Green
