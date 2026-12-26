# Шаг 2. Прошивка готовыми образами из релиза.
# Личные разделы (серийник, IMEI, калибровка) берутся ТОЛЬКО из вашей резервной копии (scripts\backup.ps1).

param(
    [ValidateSet('Auto', 'Manual')]
    [string]$Mode = 'Auto',        # Auto — всё за один вход в BROM; Manual — по шагам, каждый шаг отдельным входом
    [string]$BackupName = '',      # папка в backups\, по умолчанию — последняя
    [switch]$WritePreloader,       # записать preloader из релиза (только для «мёртвого» аппарата без preloader)
    [switch]$NoUnlock              # не разблокировать загрузчик (seccfg)
)

. "$PSScriptRoot\common.ps1"
$P2 = Join-Path $Tools 'p2tool.py'
function Tool([string[]]$a) { $o = & $VenvPy $P2 @a; if ($LASTEXITCODE -ne 0) { Fail "p2tool $($a[0]) завершился с ошибкой" }; return $o }

# ---------- 1. Резервная копия ----------
Step 'Проверяю резервную копию аппарата'
if (-not $BackupName) {
    $latest = Join-Path $Backups 'latest.txt'
    if (-not (Test-Path $latest)) { Fail 'резервной копии нет. Сначала запустите scripts\backup.ps1' }
    $BackupName = (Get-Content $latest -Raw).Trim()
}
$bdir = Join-Path $Backups $BackupName
$info = Get-Content (Join-Path $bdir 'info.json') -Raw | ConvertFrom-Json
Say "  копия $BackupName, серийник $($info.serial), eMMC $($info.flashsize) байт"

# ---------- 2. Образы релиза ----------
Step 'Скачиваю образы прошивки из релиза'
$rel = $Config.release
$dl = Join-Path $Work "release-$($rel.tag)"
New-Item -ItemType Directory -Force -Path $dl | Out-Null
$manifestPath = Join-Path $dl $rel.manifest
function Get-ReleaseFile([string]$name) {
    $dst = Join-Path $dl $name
    if (Test-Path $dst) { return }
    if (Get-Command gh -ErrorAction SilentlyContinue) {
        & gh release download $rel.tag --repo $rel.repo --pattern $name --dir $dl --clobber
        if ($LASTEXITCODE -eq 0) { return }
    }
    $url = "https://github.com/$($rel.repo)/releases/download/$($rel.tag)/$name"
    Say "  скачиваю $url"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $url -OutFile "$dst.part" -UseBasicParsing
    Move-Item -Force "$dst.part" $dst
}
Get-ReleaseFile $rel.manifest
$m = Get-Content $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
foreach ($f in $m.files) { Get-ReleaseFile $f.gz }
Tool @('unpack', $manifestPath, $dl, $Images) | ForEach-Object { Say "  $_" }

if ([int64]$info.flashsize -ne [int64]$m.flash_bytes) {
    Fail "размер eMMC аппарата ($($info.flashsize)) не совпадает с прошивкой ($($m.flash_bytes)). Эта сборка не для вашего варианта P2."
}

# ---------- 3. Ядро с ADB-ключом этого компьютера ----------
Step 'Добавляю в ядро ADB-ключ этого компьютера (чтобы скрипт настройки получил доступ)'
& $AdbExe start-server *> $null
$key = Join-Path $env:USERPROFILE '.android\adbkey.pub'
if (-not (Test-Path $key)) { Fail "не найден $key — запустите scripts\prepare.ps1" }
Tool @('boot-key', 'inject', (Join-Path $Images 'boot.bin'), (Join-Path $Images 'boot_pc.bin'), $key) | Out-Null

# ---------- 4. Личные разделы из копии ----------
$layout = (Tool @('gpt-list', (Join-Path $Images 'pgpt.bin'))) -join "`n" | ConvertFrom-Json
$newNames = @($layout.partitions | ForEach-Object { $_.name })
$restore = @()
foreach ($p in $Config.partitions.personal) {
    $src = Join-Path $bdir "parts\$p.bin"
    if ((Test-Path $src) -and ($newNames -contains $p)) {
        Copy-Item -Force $src (Join-Path $Images "my_$p.bin")
        $restore += $p
    }
}
Say "  вернём на место: $($restore -join ', ')"

# ---------- 5. Шаги прошивки ----------
# Порядок повторяет тот, что сработал при восстановлении терминала.
function Files([string[]]$names, [string]$ext = '.bin', [string]$prefix = '') { ($names | ForEach-Object { "$prefix$_$ext" }) -join ',' }
$gen = @($m.generic)
$groups = @(
    @{ title = 'Загрузчик и служебные прошивки';      names = @('lk', 'lk2', 'logo', 'loader_ext1', 'loader_ext2', 'boot_para', 'spmfw', 'mcupmfw', 'gz1', 'gz2') },
    @{ title = 'ATF (tee) и модем';                    names = @('tee1', 'tee2', 'md1img', 'md1dsp') },
    @{ title = 'Recovery';                             names = @('recovery') },
    @{ title = 'Система (system пишется 5–10 минут)'; names = @('system', 'sunmi', 'metadata') }
)
$steps = @()
$steps += @{ title = 'Таблица разделов (основная)';  cmd = 'wo 0x0 0x8000 pgpt.bin' }
$steps += @{ title = 'Таблица разделов (резервная)'; cmd = ('wo 0x{0:X} 0x{1:X} sgpt.bin' -f [int64]$m.sgpt_offset, [int64]$m.sgpt_length) }
$used = @('boot')
foreach ($g in $groups) {
    $n = @($g.names | Where-Object { $gen -contains $_ })
    if ($n.Count) { $steps += @{ title = $g.title; cmd = "w $($n -join ',') $(Files $n)" }; $used += $n }
}
$rest = @($gen | Where-Object { $used -notcontains $_ })
if ($rest.Count) { $steps += @{ title = 'Прочие разделы'; cmd = "w $($rest -join ',') $(Files $rest)" } }
$steps += @{ title = 'Ядро с root и ADB-ключом этого компьютера'; cmd = 'w boot boot_pc.bin' }
$steps += @{ title = 'Пустые cache и userdata (userdata 3,7 ГБ — несколько минут)'; cmd = "w $($m.blank -join ',') $(Files $m.blank '.img')" }
if ($restore.Count) {
    $pre = @('# файлы из вашей резервной копии (скрипт копирует их сам; при ручном запуске — эти строки):')
    $pre += @($restore | ForEach-Object { "Copy-Item `"$(Join-Path $bdir "parts\$_.bin")`" my_$_.bin" })
    $steps += @{ title = 'Ваши личные разделы из резервной копии (серийник, IMEI, калибровка)'; cmd = "w $($restore -join ',') $(Files $restore '.bin' 'my_')"; pre = $pre }
}
$erase = @($Config.partitions.erase | Where-Object { $newNames -contains $_ })
if ($erase.Count) { $steps += @{ title = "Стереть служебные: $($erase -join ', ')"; cmd = "e $($erase -join ',')" } }
if ($Config.partitions.unlock_seccfg -and -not $NoUnlock) { $steps += @{ title = 'Разблокировка загрузчика под этот аппарат'; cmd = 'da seccfg unlock' } }

$manualFile = Join-Path $Work 'manual-flash-commands.txt'
Write-ManualCommands $steps $Images $manualFile 'Ручная прошивка Sunmi P2 — те же шаги, что делает flash.ps1 -Mode Manual'

Say ''
if ($Mode -eq 'Manual') {
    Say "Ручной режим: $($steps.Count) шагов, каждый — отдельный вход в BROM:" Cyan
} else {
    Say 'Автоматический режим: всё за одно подключение в BROM:' Cyan
}
$k = 0; $steps | ForEach-Object { $k++; Say ("  {0,2}. {1}" -f $k, $_.title); Say "      mtk $($_.cmd)" DarkGray }
Say ''
Say "Те же команды для полностью ручного запуска сохранены в: $manualFile" DarkGray
Say 'Все данные на аппарате (приложения, настройки, файлы) будут стёрты.' Yellow
if (-not (Confirm-Yes 'Прошиваем?')) {
    Remove-Item (Join-Path $Images 'my_*.bin') -Force -ErrorAction SilentlyContinue
    Fail 'отменено'
}

# ---------- 6. Preloader (по желанию) ----------
if ($WritePreloader) {
    Step 'Записываю preloader (отдельное подключение)'
    $pl = Join-Path $Images 'preloader.bin'
    Invoke-MtkOne ('wo 0x0 0x{0:X} preloader.bin --parttype boot1 --preloader preloader.bin' -f (Get-Item $pl).Length) 'Preloader' $Images 'preloader'
}

# ---------- 7. Прошивка ----------
Step 'Прошиваю'
Invoke-MtkSteps $steps $Images 'flash' $Mode @('reset')
Remove-Item (Join-Path $Images 'my_*.bin') -Force -ErrorAction SilentlyContinue

Say ''
Say 'Прошивка записана. Вставьте батарею и включите аппарат. Первая загрузка — до 5 минут.' Green
