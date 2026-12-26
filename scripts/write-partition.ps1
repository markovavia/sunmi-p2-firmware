# Записать на аппарат ОДИН или несколько разделов, не прошивая всё целиком.
# Скачивает из релиза только нужные файлы и сверяет их контрольные суммы.
#
#   write-partition.ps1 -List                                  — какие разделы есть и откуда их брать
#   write-partition.ps1 -Partition lk,lk2                      — записать разделы из релиза
#   write-partition.ps1 -Partition proinfo -Serial PB12345A67890  — proinfo из шаблона + серийник с наклейки
#   write-partition.ps1 -Partition nvdata -File D:\backup\nvdata.bin — личный раздел из своего файла
#   write-partition.ps1 -Partition system -DownloadOnly        — только скачать файл, ничего не писать
#   write-partition.ps1 -Partition boot -NoRoot                — ядро без root (Magisk убран, заводские настройки adb)

param(
    [string]$Partition = '',
    [string]$File = '',
    [string]$Serial = '',
    [switch]$List,
    [switch]$DownloadOnly,
    [switch]$NoRoot,
    [ValidateSet('Auto', 'Manual')]
    [string]$Mode = 'Auto'
)

. "$PSScriptRoot\common.ps1"
$P2 = Join-Path $Tools 'p2tool.py'
$cls = $Config.partitions
$m = Get-Content (Get-ReleaseFile $Config.release.manifest) -Raw -Encoding UTF8 | ConvertFrom-Json
$inRelease = @{}; foreach ($f in $m.files) { $inRelease[$f.file] = $f }

if ($List -or -not $Partition) {
    Say "Разделы в релизе $($Config.release.tag):" Cyan
    Say ('  {0,-14} {1,-10} {2,10}  {3}' -f 'раздел', 'класс', 'размер', 'файл в релизе')
    $rows = @()
    foreach ($n in $m.generic) { $rows += ,@($n, 'общий', "$n.bin") }
    foreach ($n in $m.blank)   { $rows += ,@($n, 'пустой', "$n.img") }
    $rows += ,@('pgpt', 'таблица', 'pgpt.bin'); $rows += ,@('sgpt', 'таблица', 'sgpt.bin'); $rows += ,@('preloader', 'boot1', 'preloader.bin')
    foreach ($r in $rows) {
        $f = $inRelease[$r[2]]; $mb = if ($f) { '{0:N1} МБ' -f ($f.bytes / 1MB) } else { '—' }
        Say ('  {0,-14} {1,-10} {2,10}  {3}' -f $r[0], $r[1], $mb, $r[2])
    }
    Say ''
    Say ('  Стираемые (файл не нужен): ' + ($cls.erase -join ', '))
    Say '  boot: из релиза — с root (Magisk); с ключом -NoRoot — без root'
    Say '  proinfo: шаблон proinfo_template.bin + ваш серийник с наклейки под батареей (-Serial PB...)' Yellow
    Say ('  Личные, только из ВАШЕГО файла (-File): ' + (($cls.personal | Where-Object { $_ -ne 'proinfo' }) -join ', ')) Yellow
    Say '  Их нет в релизе: в них IMEI, MAC и калибровка конкретного аппарата. Чужой IMEI — это дубль, который сеть' Yellow
    Say '  может заблокировать, а во многих странах подмена IMEI запрещена. Берите их из своей резервной копии (backups\).' Yellow
    if (-not $Partition) { exit 0 }
}

$work1 = Join-Path $Work 'single'
if (Test-Path $work1) { Remove-Item -Recurse -Force $work1 }   # только файлы этого запуска
New-Item -ItemType Directory -Force -Path $work1 | Out-Null
$names = @($Partition.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($File -and $names.Count -gt 1) { Fail 'с -File можно указать только один раздел' }

$steps = @()
foreach ($n in $names) {
    $title = $n
    if ($File) {
        if (-not (Test-Path $File)) { Fail "нет файла $File" }
        Copy-Item -Force $File (Join-Path $work1 "$n.bin")
        if ($n -eq 'proinfo') { & $VenvPy $P2 serial (Join-Path $work1 'proinfo.bin') | ForEach-Object { Say "  серийник в файле: $_" } }
        $steps += @{ title = "$n из вашего файла"; cmd = "w $n $n.bin" }
        continue
    }
    switch -Regex ($n) {
        '^pgpt$' {
            Copy-Item -Force (Get-ReleaseImage 'pgpt.bin') (Join-Path $work1 'pgpt.bin')
            $steps += @{ title = 'Таблица разделов (основная)'; cmd = 'wo 0x0 0x8000 pgpt.bin' }; break
        }
        '^sgpt$' {
            Copy-Item -Force (Get-ReleaseImage 'sgpt.bin') (Join-Path $work1 'sgpt.bin')
            $steps += @{ title = 'Таблица разделов (резервная)'; cmd = ('wo 0x{0:X} 0x{1:X} sgpt.bin' -f [int64]$m.sgpt_offset, [int64]$m.sgpt_length) }; break
        }
        '^preloader$' {
            $pl = Get-ReleaseImage 'preloader.bin'; Copy-Item -Force $pl (Join-Path $work1 'preloader.bin')
            $steps += @{ title = 'Preloader (boot1)'; cmd = ('wo 0x0 0x{0:X} preloader.bin --parttype boot1' -f (Get-Item $pl).Length) }; break
        }
        '^proinfo$' {
            if (-not $Serial) { Fail 'для proinfo укажите серийник с наклейки под батареей: -Serial PB... (или свой файл: -File)' }
            $t = Get-ReleaseImage 'proinfo_template.bin'
            & $VenvPy $P2 proinfo-serial $t (Join-Path $work1 'proinfo.bin') $Serial
            if ($LASTEXITCODE -ne 0) { Fail 'не удалось вписать серийник' }
            $steps += @{ title = "proinfo с серийником $($Serial.ToUpper())"; cmd = 'w proinfo proinfo.bin' }; break
        }
        default {
            if ($cls.erase -contains $n) { $steps += @{ title = "Стереть $n"; cmd = "e $n" }; break }
            if ($cls.personal -contains $n) { Fail "$n — личный раздел, его нет в релизе. Укажите свой файл: -File <путь> (например из backups\<дата>\parts\$n.bin)" }
            $ext = if ($m.blank -contains $n) { '.img' } else { '.bin' }
            if (-not $inRelease["$n$ext"]) { Fail "раздела $n нет в релизе. Список: write-partition.ps1 -List" }
            if ($n -eq 'boot' -and $NoRoot) {
                & $VenvPy $P2 boot-unroot (Get-ReleaseImage 'boot.bin') (Join-Path $work1 'boot.bin') | Out-Null
                if ($LASTEXITCODE -ne 0) { Fail 'не удалось убрать root из ядра' }
                $steps += @{ title = 'boot без root (из релиза, Magisk убран)'; cmd = 'w boot boot.bin' }; break
            }
            Copy-Item -Force (Get-ReleaseImage "$n$ext") (Join-Path $work1 "$n$ext")
            $steps += @{ title = "$n из релиза"; cmd = "w $n $n$ext" }
        }
    }
}

$dram = Get-ReleasePreloader
$manual = Join-Path $Work 'manual-partition-commands.txt'
Write-ManualCommands $steps $work1 $manual "Запись отдельных разделов: $($names -join ', ')" $dram

if ($DownloadOnly) {
    Say ''
    Say "Файлы готовы в $work1 (ничего не записано):" Green
    Get-ChildItem $work1 -File | Where-Object { $_.Name -ne 'dram_preloader.bin' } | ForEach-Object { Say "  $($_.Name)  $([math]::Round($_.Length / 1MB, 1)) МБ" }
    Say "Команды для ручной записи: $manual" DarkGray
    exit 0
}

Say ''
Say 'Будет записано на аппарат:' Cyan
$k = 0; $steps | ForEach-Object { $k++; Say ("  {0}. {1}" -f $k, $_.title); Say "     mtk $($_.cmd)" DarkGray }
Say 'Остальные разделы не трогаются.' Yellow
if (-not (Confirm-Yes 'Записываем?')) { Fail 'отменено' }
Invoke-MtkSteps $steps $work1 'partition' $Mode @('reset') $dram
Say ''
Say 'Готово. Вставьте батарею и включите аппарат.' Green
