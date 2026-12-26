# Шаг 2. Прошивка готовыми образами из релиза.
# Личные разделы (серийник, IMEI, калибровка) берутся ТОЛЬКО из вашей резервной копии (scripts\backup.ps1).

param(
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

# ---------- 5. Команды прошивки ----------
$gen  = @($m.generic | Where-Object { $_ -ne 'boot' })
$cmds = @()
$cmds += 'wo 0x0 0x8000 pgpt.bin'
$cmds += ('wo 0x{0:X} 0x{1:X} sgpt.bin' -f [int64]$m.sgpt_offset, [int64]$m.sgpt_length)
$cmds += ('w {0} {1}' -f ($gen -join ','), (($gen | ForEach-Object { "$_.bin" }) -join ','))
$cmds += 'w boot boot_pc.bin'
$cmds += ('w {0} {1}' -f ($m.blank -join ','), (($m.blank | ForEach-Object { "$_.img" }) -join ','))
if ($restore.Count) { $cmds += ('w {0} {1}' -f ($restore -join ','), (($restore | ForEach-Object { "my_$_.bin" }) -join ',')) }
$erase = @($Config.partitions.erase | Where-Object { $newNames -contains $_ })
if ($erase.Count) { $cmds += "e $($erase -join ',')" }
if ($Config.partitions.unlock_seccfg -and -not $NoUnlock) { $cmds += 'da seccfg unlock' }
$cmds += 'reset'

Say ''
Say 'Будет выполнено за одно подключение:' Cyan
$cmds | ForEach-Object { Say "  $_" }
Say ''
Say 'Все данные на аппарате (приложения, настройки, файлы) будут стёрты.' Yellow
if (-not (Confirm-Yes 'Прошиваем?')) {
    Remove-Item (Join-Path $Images 'my_*.bin') -Force -ErrorAction SilentlyContinue
    Fail 'отменено'
}

# ---------- 6. Preloader (по желанию) ----------
if ($WritePreloader) {
    Step 'Записываю preloader (отдельное подключение)'
    $pl = Join-Path $Images 'preloader.bin'
    Push-Location $Images
    try {
        & $VenvPy (Join-Path $MtkDir 'mtk.py') wo 0x0 ('0x{0:X}' -f (Get-Item $pl).Length) preloader.bin --parttype boot1 --preloader preloader.bin
        if ($LASTEXITCODE -ne 0) { Fail 'не удалось записать preloader' }
    } finally { Pop-Location }
}

# ---------- 7. Прошивка ----------
Step 'Прошиваю (system пишется 5–10 минут, не отключайте кабель)'
Invoke-Mtk $cmds $Images 'flash' | Out-Null
Remove-Item (Join-Path $Images 'my_*.bin') -Force -ErrorAction SilentlyContinue

Say ''
Say 'Прошивка записана. Вставьте батарею и включите аппарат. Первая загрузка — до 5 минут.' Green
