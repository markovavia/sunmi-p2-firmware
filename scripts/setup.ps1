# Шаг 3. Настройка после первой загрузки (по USB через adb, BROM не нужен).
# Прошивка остаётся стоковой: все родные приложения Sunmi на месте. Скрипт только снимает ограничения:
#  - ставит приложение Magisk (root) и Aurora Store (установка любых приложений);
#  - включает установку из неизвестных источников;
#  - выключает (не удаляет) Sunmi Toolbox — он ставит пароль на Настройки — и обновление системы OTA;
#  - включает автоснятие защитного режима Sunmi при каждой загрузке.

. "$PSScriptRoot\common.ps1"

Step 'Жду, пока аппарат загрузится (подключите USB-кабель)'
$ok = $false
for ($i = 0; $i -lt 120; $i++) {
    $state = (& $AdbExe get-state 2>$null)
    if ($state -match 'device') {
        $bc = (& $AdbExe shell getprop sys.boot_completed 2>$null)
        if ("$bc".Trim() -eq '1') { $ok = $true; break }
    } elseif ((& $AdbExe devices) -match 'unauthorized') {
        Say '  На экране аппарата разрешите отладку по USB (галочка «Всегда» и OK).' Yellow
    }
    Start-Sleep -Seconds 5
}
if (-not $ok) { Fail 'аппарат не появился в adb за 10 минут. Проверьте кабель и что Android загрузился.' }
Say "  подключён: $(& $AdbExe shell getprop ro.product.model) / $(& $AdbExe shell getprop ro.build.display.id)" Green

Step 'Скачиваю, проверяю и ставлю приложения'
$apkDir = Join-Path $Work 'apks'
New-Item -ItemType Directory -Force -Path $apkDir | Out-Null
foreach ($a in $Config.apps) {
    $file = Join-Path $apkDir ($a.url.Split('/')[-1])
    Get-Verified $a.url $file $a.sha256
    Say "  ставлю: $($a.name)"
    Invoke-Adb @('install', '-r', $file) | Out-Null
}

Step 'Меняю настройки Android'
foreach ($s in $Config.settings) {
    Invoke-Adb @('shell', 'settings', 'put', $s.ns, $s.key, $s.value) | Out-Null
    $now = (& $AdbExe shell settings get $s.ns $s.key) -join ''
    Say ("  {0} = {1}  ({2})" -f $s.key, $now.Trim(), $s.why)
}

Step 'Выключаю ограничивающие приложения Sunmi (остаются в системе)'
foreach ($d in $Config.disable_packages) {
    $r = (& $AdbExe shell pm disable-user --user 0 $d.package 2>&1) -join ' '
    Say ("  {0,-22} {1}  — {2}" -f $d.package, $r.Trim(), $d.why)
}

Step 'Включаю автоснятие защитного режима Sunmi при загрузке (Magisk service.d)'
Invoke-Adb @('push', (Join-Path $Firmware 'overlay\sunmi_mode.sh'), '/data/local/tmp/sunmi_mode.sh') | Out-Null
Say '  Если на экране появится запрос Magisk «Суперпользователь» — нажмите «Предоставить».' Yellow
$cmd = 'mkdir -p /data/adb/service.d && cp /data/local/tmp/sunmi_mode.sh /data/adb/service.d/ && chmod 755 /data/adb/service.d/sunmi_mode.sh && echo OK'
$res = (& $AdbExe shell "su -c '$cmd'" 2>&1) -join ' '
if ($res -notmatch 'OK') { Fail "root не дал доступ ($res). Откройте приложение Magisk на аппарате и запустите scripts\setup.ps1 ещё раз." }
Say '  готово' Green

Step 'Перезагружаю аппарат'
Invoke-Adb @('reboot') | Out-Null
Say ''
Say 'Готово! Через минуту аппарат загрузится: стоковая прошивка Sunmi, root, установка любых приложений, без пароля на Настройки.' Green
