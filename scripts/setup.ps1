# Шаг 3. Настройка после первой загрузки (по USB через adb, BROM не нужен).
# Прошивка остаётся стоковой: все родные приложения Sunmi на месте. Скрипт только снимает ограничения:
#  - ставит приложение Magisk (если ядро с root) и Aurora Store (если не указан -NoAurora);
#  - включает установку из неизвестных источников;
#  - выключает (не удаляет) Sunmi Toolbox — он ставит пароль на Настройки — и обновление системы OTA;
#  - снимает защитный режим Sunmi: с root — при каждой загрузке, без root — один раз сейчас.
#
#   setup.ps1             — вариант (с root или без) определяется по ядру на аппарате
#   setup.ps1 -NoAurora   — не ставить Aurora Store

param(
    [switch]$NoRoot,     # не ставить Magisk; по умолчанию определяется по ядру (ro.secure)
    [switch]$NoAurora    # не ставить Aurora Store
)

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

if (-not $PSBoundParameters.ContainsKey('NoRoot')) {
    # ядро с Magisk из релиза — ro.secure=0; ядро без root — заводское ro.secure=1
    $NoRoot = ((& $AdbExe shell getprop ro.secure) -join '').Trim() -eq '1'
}
Say ("  вариант: {0}, {1}" -f $(if ($NoRoot) { 'без root' } else { 'с root (Magisk)' }), $(if ($NoAurora) { 'без Aurora Store' } else { 'с Aurora Store' })) Green

Step 'Скачиваю, проверяю и ставлю приложения'
$apkDir = Join-Path $Work 'apks'
New-Item -ItemType Directory -Force -Path $apkDir | Out-Null
foreach ($a in $Config.apps) {
    if (($a.option -eq 'root' -and $NoRoot) -or ($a.option -eq 'aurora' -and $NoAurora)) { Say "  пропускаю: $($a.name)" DarkGray; continue }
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

if ($NoRoot) {
    Step 'Снимаю защитный режим Sunmi (без root — один раз, сейчас)'
    $m = if (((& $AdbExe shell settings get global p1_security_trans_mode) -join '').Trim() -eq '1') { 1 } else { 0 }
    foreach ($pkg in 'com.android.systemui', 'com.android.settings') {
        Invoke-Adb @('shell', 'am', 'broadcast', '-a', 'security.action.set_mode_success', '-p', $pkg, '--ei', 'mode', "$m") | Out-Null
    }
    Say '  готово. Без root это не повторяется при загрузке: если плашка Sunmi вернётся, запустите scripts\setup.ps1 ещё раз.' Yellow
} else {
    Step 'Включаю автоснятие защитного режима Sunmi при загрузке (Magisk service.d)'
    Invoke-Adb @('push', (Join-Path $Firmware 'overlay\sunmi_mode.sh'), '/data/local/tmp/sunmi_mode.sh') | Out-Null
    Say '  Если на экране появится запрос Magisk «Суперпользователь» — нажмите «Предоставить».' Yellow
    $cmd = 'mkdir -p /data/adb/service.d && cp /data/local/tmp/sunmi_mode.sh /data/adb/service.d/ && chmod 755 /data/adb/service.d/sunmi_mode.sh && echo OK'
    $res = (& $AdbExe shell "su -c '$cmd'" 2>&1) -join ' '
    if ($res -notmatch 'OK') { Fail "root не дал доступ ($res). Откройте приложение Magisk на аппарате и запустите scripts\setup.ps1 ещё раз." }
    Say '  готово' Green
}

if (-not $NoRoot) {
    # перезагрузка нужна только Magisk (чтобы заработал service.d); без root настройки действуют сразу,
    # а перезагрузка вернула бы защитный режим Sunmi, который мы только что сняли
    Step 'Перезагружаю аппарат'
    Invoke-Adb @('reboot') | Out-Null
}
Say ''
$what = @('стоковая прошивка Sunmi')
if (-not $NoRoot) { $what += 'root' }
$what += $(if ($NoAurora) { 'установка любых приложений из APK' } else { 'установка любых приложений (Aurora Store и APK)' })
$what += 'без пароля на Настройки'
$when = if ($NoRoot) { 'Готово! На аппарате' } else { 'Готово! Через минуту аппарат загрузится:' }
Say "$when $($what -join ', ')." Green
