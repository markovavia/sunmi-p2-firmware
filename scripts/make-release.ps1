# Для автора сборки. Снимает слепок с РАБОЧЕГО аппарата и делает из него релиз:
#  - общие разделы берутся с аппарата как есть;
#  - личные разделы (серийник, IMEI, калибровка, ключи) в релиз НЕ попадают;
#  - userdata и cache заменяются пустыми ext4 (никаких ваших приложений, Wi-Fi и аккаунтов);
#  - из ядра убирается ADB-ключ этого компьютера (при прошивке вставится ключ того, кто шьёт);
#  - все образы проверяются на личные строки из work\personal_strings.txt.
#
#   powershell -ExecutionPolicy Bypass -File scripts\make-release.ps1 [-BlankCache <cache.img> -BlankUserdata <userdata.img>] [-Upload]

param(
    [string]$BlankCache = '',      # по умолчанию source\ton\cache_384.img, если есть
    [string]$BlankUserdata = '',   # по умолчанию source\ton\userdata_ext4.img, если есть
    [string]$DumpName = '',        # уже снятый слепок в work\ (повторная сборка без аппарата)
    [ValidateSet('Auto', 'Manual')]
    [string]$Mode = 'Auto',        # Auto — один вход в BROM; Manual — по шагам
    [string]$DramPreloader = '',   # preloader для настройки памяти; по умолчанию source\v2-stock\preloader_v2.bin
    [switch]$Upload
)

. "$PSScriptRoot\common.ps1"
$P2 = Join-Path $Tools 'p2tool.py'
$src = Join-Path $Root 'source\ton'
if (-not $BlankCache)    { $BlankCache    = Join-Path $src 'cache_384.img' }
if (-not $BlankUserdata) { $BlankUserdata = Join-Path $src 'userdata_ext4.img' }
if (-not $DramPreloader) { $d = Join-Path $Root 'source\v2-stock\preloader_v2.bin'; if (Test-Path $d) { $DramPreloader = $d } }
foreach ($f in @($BlankCache, $BlankUserdata)) { if (-not (Test-Path $f)) { Fail "нет пустого образа $f — укажите -BlankCache и -BlankUserdata" } }
function Tool([string[]]$a) { $o = & $VenvPy $P2 @a; if ($LASTEXITCODE -ne 0) { Fail "p2tool $($a[0]) завершился с кодом $LASTEXITCODE" }; return $o }

# ---------- 1. Слепок ----------
if (-not $DumpName) {
    $DumpName = 'dump-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    $dump = Join-Path $Work $DumpName
    New-Item -ItemType Directory -Force -Path $dump | Out-Null
    Step "Снимаю слепок рабочего аппарата в work\$DumpName (займёт 10–15 минут)"
    $steps = @(
        @{ title = 'Все разделы, кроме userdata и cache (10–15 минут)'; cmd = 'rl parts --skip userdata,cache' },
        @{ title = 'Таблица разделов';                                 cmd = 'ro 0x0 0x8000 pgpt.bin' },
        @{ title = 'Preloader (boot1)';                                cmd = 'ro 0x0 0x40000 preloader.bin --parttype boot1' }
    )
    Write-ManualCommands $steps $dump (Join-Path $Work 'manual-dump-commands.txt') 'Слепок эталонного Sunmi P2 — те же шаги, что делает make-release.ps1 -Mode Manual' $DramPreloader
    Invoke-MtkSteps $steps $dump 'dump' $Mode @() $DramPreloader
} elseif (Test-Path $DumpName) {
    $dump = (Resolve-Path $DumpName).Path        # полный путь, например source\device-dump-20261226
} else {
    $dump = Join-Path $Work $DumpName
}
$parts = Join-Path $dump 'parts'
$flash = Get-FlashSize $dump
if (-not $flash) { Fail "в $dump нет .state с размером eMMC" }

# ---------- 2. Разбор разделов ----------
Step 'Раскладываю разделы по классам'
$layout = (Tool @('gpt-list', (Join-Path $dump 'pgpt.bin'))) -join "`n" | ConvertFrom-Json
if ([int64]$layout.disk_bytes -ne $flash) { Fail "GPT описывает диск $($layout.disk_bytes) байт, а eMMC $flash" }
$cls = $Config.partitions
$stage = Join-Path $Work 'release-stage'
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force -Path $stage | Out-Null

$generic = @(); $blank = @(); $unknown = @()
foreach ($p in $layout.partitions) {
    $n = $p.name
    if ($cls.generic -contains $n) {
        $src = Join-Path $parts "$n.bin"
        if (-not (Test-Path $src)) { Fail "в слепке нет $n.bin" }
        if ($n -eq 'boot') {
            Tool @('boot-key', 'strip', $src, (Join-Path $stage 'boot.bin')) | Out-Null
            $bi = (Tool @('boot-info', (Join-Path $stage 'boot.bin'))) | ConvertFrom-Json
            if (-not $bi.magisk) { Fail 'в ядре с аппарата нет Magisk — это не тот аппарат или не та сборка' }
            if ($bi.adb_keys) { Fail 'не удалось убрать ADB-ключ из ядра' }
            # вариант установки без root собирается из этого ядра (flash.ps1 -NoRoot): проверить, что получится
            $nr = Join-Path $env:TEMP 'p2_boot_noroot_check.bin'
            Tool @('boot-unroot', (Join-Path $stage 'boot.bin'), $nr) | Out-Null
            Remove-Item $nr -Force
        } else {
            Copy-Item $src (Join-Path $stage "$n.bin")
        }
        $generic += $n
    } elseif ($cls.blank -contains $n) {
        $img = @{ cache = $BlankCache; userdata = $BlankUserdata }[$n]
        if ((Get-Item $img).Length -gt [int64]$p.bytes) { Fail "$img больше раздела $n ($($p.bytes) байт)" }
        Copy-Item $img (Join-Path $stage "$n.img")
        $blank += $n
    } elseif (($cls.personal -contains $n) -or ($cls.erase -contains $n)) {
        Say "  пропускаю (личный/стираемый): $n"
    } else {
        $unknown += $n
    }
}
if ($unknown.Count) { Fail "неизвестные разделы: $($unknown -join ', '). Впишите их в firmware\config.json (generic или personal) и запустите с -DumpName $DumpName" }

Copy-Item (Join-Path $dump 'pgpt.bin') (Join-Path $stage 'pgpt.bin')
$sg = (Tool @('gpt-backup', (Join-Path $stage 'pgpt.bin'), (Join-Path $stage 'sgpt.bin'))) | ConvertFrom-Json
Copy-Item (Join-Path $dump 'preloader.bin') (Join-Path $stage 'preloader.bin')
# шаблон proinfo без серийника: для тех, у кого раздел утерян (серийник вписывается с наклейки)
Tool @('proinfo-template', (Join-Path $parts 'proinfo.bin'), (Join-Path $stage 'proinfo_template.bin')) | Out-Null

# ---------- 3. Проверка на личные данные ----------
Step 'Ищу в образах личные данные'
$strings = Join-Path $Work 'scan_strings.txt'
$lines = @()
$own = Join-Path $Work 'personal_strings.txt'
if (Test-Path $own) { $lines += Get-Content $own -Encoding UTF8 } else { Say "  (нет $own — проверю только серийник и ADB-ключ)" Yellow }
$lines += (Tool @('serial', (Join-Path $parts 'proinfo.bin')))
$adbpub = Join-Path $env:USERPROFILE '.android\adbkey.pub'
if (Test-Path $adbpub) {
    $k = (Get-Content $adbpub -Raw).Trim(); $lines += $k.Substring(8, 60)
    $who = ($k -split ' ')[-1]; if ($who -notmatch '^unknown@') { $lines += $who }
}
$lines | Where-Object { $_ -and $_.Trim().Length -ge 6 } | Set-Content $strings -Encoding UTF8
& $VenvPy $P2 scan $strings (Get-ChildItem $stage -File | ForEach-Object FullName)
if ($LASTEXITCODE -eq 3) { Fail 'в образах найдены личные данные (см. выше). Релиз НЕ собран.' }
if ($LASTEXITCODE -ne 0) { Fail 'проверка не выполнилась' }
Say '  личных данных не найдено' Green

# ---------- 4. Упаковка ----------
Step 'Упаковываю (gzip) и считаю контрольные суммы'
$out = Join-Path $Work "release-$($Config.release.tag)-out"
if (Test-Path $out) { Remove-Item -Recurse -Force $out }
Tool @('pack', $stage, $out) | ForEach-Object { Say "  $_" }
$files = (Get-Content (Join-Path $out 'files.json') -Raw -Encoding UTF8 | ConvertFrom-Json).files
Remove-Item (Join-Path $out 'files.json')
$manifest = [ordered]@{
    device      = $Config.device.model
    tag         = $Config.release.tag
    created     = (Get-Date -Format 's')
    flash_bytes = $flash
    sgpt_offset = $sg.offset
    sgpt_length = $sg.length
    generic     = $generic
    blank       = $blank
    files       = $files
}
$manifest | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $out $Config.release.manifest) -Encoding UTF8
foreach ($f in $files) { if ($f.gz_bytes -ge 2GB) { Fail "$($f.gz) больше 2 ГБ — GitHub Releases его не примет" } }
Say "  готово: $out" Green

# ---------- 5. Публикация ----------
if ($Upload) {
    Step "Выкладываю в GitHub Releases ($($Config.release.repo), $($Config.release.tag))"
    $assets = Get-ChildItem $out -File | ForEach-Object FullName
    & gh release view $Config.release.tag --repo $Config.release.repo *> $null
    if ($LASTEXITCODE -ne 0) {
        & gh release create $Config.release.tag --repo $Config.release.repo --title "Sunmi P2 $($Config.release.tag)" --notes-file (Join-Path $Root 'docs\release-notes.md') @assets
    } else {
        & gh release upload $Config.release.tag --repo $Config.release.repo --clobber @assets
    }
    if ($LASTEXITCODE -ne 0) { Fail 'не удалось выложить релиз' }
    Say '  релиз опубликован' Green
}
