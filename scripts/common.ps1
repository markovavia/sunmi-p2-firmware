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

function Show-BromHint {
    Say ''
    Say '  Подключите терминал в режиме BROM:' Yellow
    Say '   1) выньте батарею (или выключите аппарат);' Yellow
    Say '   2) зажмите ФУНКЦИОНАЛЬНУЮ клавишу (над кнопкой питания);' Yellow
    Say '   3) не отпуская её, подключите USB-кабель к компьютеру;' Yellow
    Say '   4) отпустите клавишу, когда появится "Port - Device detected".' Yellow
    Say ''
}

$MtkErrorPattern = '(?im)^.*(Failed to|Error: Couldn|Traceback|doesn''t exist|You need to give).*$'

# Автоматический режим: все команды в ОДНОМ подключении (multi), один вход в BROM.
# Имена файлов в командах — без пробелов: mtkclient запускается из папки $cwd.
# Файл preloader для настройки памяти (DRAM). На аппарат НЕ пишется — mtkclient берёт из него только
# параметры памяти. Без него на P2 подключение зависает на «Jumping to stage 2».
# Копируется в рабочую папку под именем без пробелов.
function Get-PreloaderArgs([string]$preloader, [string]$cwd) {
    if (-not $preloader) { return @() }
    if (-not (Test-Path $preloader)) { Fail "нет файла preloader для настройки памяти: $preloader" }
    $dst = Join-Path $cwd 'dram_preloader.bin'
    if ((Resolve-Path $preloader).Path -ne $dst) { Copy-Item -Force $preloader $dst }
    return @('--preloader', 'dram_preloader.bin')
}

function Invoke-Mtk([string[]]$commands, [string]$cwd, [string]$logName, [string]$preloader = '') {
    if (-not (Test-Path $VenvPy)) { Fail 'mtkclient не установлен. Сначала запустите scripts\prepare.ps1' }
    foreach ($c in $commands) { if ($c -match ';') { Fail "в команде не должно быть ';': $c" } }
    $joined = ($commands -join ';')
    $log = Join-Path $Work "$logName.log"
    $pl = Get-PreloaderArgs $preloader $cwd
    Show-BromHint
    Push-Location $cwd
    try {
        # --preloader ставится ДО multi: так он действует на всё подключение
        & $VenvPy (Join-Path $MtkDir 'mtk.py') @pl multi $joined 2>&1 | Tee-Object -FilePath $log
    } finally { Pop-Location }
    $text = Get-Content $log -Raw -Encoding UTF8
    if ($text -match $MtkErrorPattern) {
        Fail "mtkclient сообщил об ошибке: $($Matches[0].Trim())`nПолный журнал: $log"
    }
    return $text
}

# Ручной режим: одна команда = одно подключение (как при восстановлении).
# При ошибке можно повторить шаг, пропустить его или прервать прошивку.
function Invoke-MtkOne([string]$command, [string]$title, [string]$cwd, [string]$logName, [string]$preloader = '') {
    if (-not (Test-Path $VenvPy)) { Fail 'mtkclient не установлен. Сначала запустите scripts\prepare.ps1' }
    $log = Join-Path $Work "$logName.log"
    $pl = Get-PreloaderArgs $preloader $cwd
    if ($pl.Count -and $command -notmatch '--preloader') { $command = "$command $($pl -join ' ')" }
    while ($true) {
        Say ''
        Say "  $title" Cyan
        Say "  команда: mtk $command"
        Show-BromHint
        Read-Host '  Нажмите Enter, затем подключите аппарат в BROM' | Out-Null
        $out = $null
        Push-Location $cwd
        try {
            # Tee-Object -Variable: вывод виден на экране и сохраняется только для ЭТОЙ попытки
            & $VenvPy (Join-Path $MtkDir 'mtk.py') @($command.Split(' ')) 2>&1 | Tee-Object -Variable out
        } finally { Pop-Location }
        $text = ($out | Out-String)
        Add-Content $log "==> $title`n$text" -Encoding UTF8
        if ($text -notmatch $MtkErrorPattern) { Say '  шаг выполнен' Green; return }
        Say "  ОШИБКА: $($Matches[0].Trim())" Red
        $a = Read-Host '  [п] повторить шаг, [с] пропустить, [в] выйти'
        if ($a -match '^(с|s)') { Say '  шаг пропущен' Yellow; return }
        if ($a -match '^(в|q|e)') { Fail "прошивка прервана на шаге: $title" }
    }
}

# Выполняет список шагов @{title; cmd} в выбранном режиме.
function Invoke-MtkSteps($steps, [string]$cwd, [string]$logName, [string]$mode, [string[]]$autoTail = @(), [string]$preloader = '') {
    if ($mode -eq 'Manual') {
        $log = Join-Path $Work "$logName.log"
        Set-Content $log '' -Encoding UTF8
        $n = 0
        foreach ($s in $steps) {
            $n++
            Invoke-MtkOne $s.cmd ("Шаг $n из $($steps.Count): $($s.title)") $cwd $logName $preloader
        }
        return
    }
    $cmds = @($steps | ForEach-Object { $_.cmd }) + $autoTail
    Invoke-Mtk $cmds $cwd $logName $preloader | Out-Null
}

# Сохраняет шаги в виде команд PowerShell того же формата, что при восстановлении,
# чтобы их можно было выполнить полностью вручную, по одной.
function Write-ManualCommands($steps, [string]$cwd, [string]$path, [string]$header, [string]$preloader = '') {
    $py = $VenvPy; $mtk = Join-Path $MtkDir 'mtk.py'
    if ($preloader) { Get-PreloaderArgs $preloader $cwd | Out-Null }   # dram_preloader.bin сразу рядом с образами
    $lines = @(
        "# $header",
        '# Каждая команда — отдельный вход в BROM: выньте батарею, зажмите функциональную клавишу, подключите USB.',
        '# Выполняйте по одной, дожидаясь окончания предыдущей.',
        '',
        "cd `"$cwd`"; `$py = `"$py`"; `$mtk = `"$mtk`"",
        ''
    )
    $n = 0
    foreach ($s in $steps) {
        $n++; $lines += "# $n. $($s.title)"
        if ($s.pre) { $lines += $s.pre }          # подготовка файлов для этого шага (если нужна)
        $tail = ''; if ($preloader -and $s.cmd -notmatch '--preloader') { $tail = ' --preloader dram_preloader.bin' }
        $lines += "& `$py `$mtk $($s.cmd)$tail"; $lines += ''
    }
    Set-Content $path $lines -Encoding UTF8
}

# Размер eMMC из файла .state, который mtkclient пишет в рабочую папку после подключения.
function Get-FlashSize([string]$cwd) {
    $state = Join-Path $cwd '.state'
    if (-not (Test-Path $state)) { return $null }
    $j = Get-Content $state -Raw | ConvertFrom-Json
    return [int64]$j.flashsize
}

# ---------- файлы релиза ----------
$ReleaseDir = Join-Path $Work "release-$($Config.release.tag)"

# Скачивает файл релиза (gh — для приватного репозитория, иначе по прямой ссылке).
function Get-ReleaseFile([string]$name) {
    New-Item -ItemType Directory -Force -Path $ReleaseDir | Out-Null
    $dst = Join-Path $ReleaseDir $name
    if (Test-Path $dst) { return $dst }
    $rel = $Config.release
    if (Get-Command gh -ErrorAction SilentlyContinue) {
        & gh release download $rel.tag --repo $rel.repo --pattern $name --dir $ReleaseDir --clobber 2>$null
        if ($LASTEXITCODE -eq 0 -and (Test-Path $dst)) { return $dst }
    }
    $url = "https://github.com/$($rel.repo)/releases/download/$($rel.tag)/$name"
    Say "  скачиваю $url"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $url -OutFile "$dst.part" -UseBasicParsing
    Move-Item -Force "$dst.part" $dst
    return $dst
}

# Скачивает из релиза ОДИН файл образа (только его архив), распаковывает и сверяет SHA-256.
function Get-ReleaseImage([string]$file) {
    $out = Join-Path $ReleaseDir $file
    $m = Get-Content (Get-ReleaseFile $Config.release.manifest) -Raw -Encoding UTF8 | ConvertFrom-Json
    $f = $m.files | Where-Object { $_.file -eq $file } | Select-Object -First 1
    if (-not $f) { Fail "в релизе $($Config.release.tag) нет файла $file" }
    if ((Test-Path $out) -and ((Get-Item $out).Length -eq [int64]$f.bytes) -and ((Get-Sha256 $out) -eq $f.sha256)) { return $out }
    $gz = Get-ReleaseFile $f.gz
    if ((Get-Sha256 $gz) -ne $f.gz_sha256) { Remove-Item $gz; Fail "архив $($f.gz) повреждён, запустите ещё раз" }
    $in = [IO.File]::OpenRead($gz); $z = New-Object IO.Compression.GZipStream($in, [IO.Compression.CompressionMode]::Decompress)
    $o = [IO.File]::Create($out); try { $z.CopyTo($o) } finally { $o.Close(); $z.Close(); $in.Close() }
    if ((Get-Sha256 $out) -ne $f.sha256) { Fail "$file после распаковки не совпал по контрольной сумме" }
    return $out
}

# Preloader из релиза — файл настроек памяти для mtkclient (на аппарат не пишется).
# Без него подключение к P2 зависает на «Jumping to stage 2». Скачивается только он (~70 КБ).
function Get-ReleasePreloader { return (Get-ReleaseImage 'preloader.bin') }

function Invoke-Adb([string[]]$adbArgs) {
    & $AdbExe @adbArgs
    if ($LASTEXITCODE -ne 0) { Fail "adb $($adbArgs -join ' ') завершился с ошибкой" }
}
