# Проверка готового пакета без AutoCAD. Её запускает GitHub Actions сразу после scripts/package.ps1,
# чтобы тестировщик получал только сборку, которая хотя бы ставится и запускается:
#   1. на месте все файлы, которые получит тестировщик;
#   2. контрольные суммы совпадают с SHA256SUMS.txt;
#   3. autocad-mcp-server.exe запускается и его версия = номер сборки;
#   4. по протоколу MCP сервер отдаёт ровно инструменты из src/AutocadMcp.Core/ToolNames.cs;
#   4б. сервер пишет свой журнал (%LOCALAPPDATA%\AutocadMcp\logs\server-ГГГГММДД.log);
#   5. в .mcpb лежат manifest.json с нужной версией и сервер; навык в ZIP собран так, как требует Claude;
#   6. проверки установщика: без AutoCAD 2025 и при открытом AutoCAD тихая установка останавливается,
#      с /ALLOWOTHERVERSION=1 ставится, запуск «от имени администратора» попадает в журнал установки;
#      установщик кладёт надстройку нужной версии, расширение Claude, ярлыки в Пуск и копию своего журнала.
#      Для этого проверка временно создаёт в HKCU ключ «AutoCAD 2025 установлен» и флаг совместимости
#      для несуществующего C:\acm-verify-fake\acad.exe, запускает «поддельный AutoCAD» (копия сервера
#      с именем acad.exe) и в конце всё это убирает. Если открыт настоящий AutoCAD, проверка не начнётся.
# Запуск на Windows (pwsh) из корня репозитория: ./scripts/verify-package.ps1 [-BuildNumber N]

param([int]$BuildNumber = 0)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$root = Split-Path -Parent $PSScriptRoot
$artifacts = Join-Path $root 'artifacts'
[xml]$props = Get-Content (Join-Path $root 'Directory.Build.props')
$version = ($props.Project.PropertyGroup | Where-Object { $_.Version } | Select-Object -First 1).Version
$fileVersion = if ($BuildNumber -gt 0) { "$version.$BuildNumber" } else { $version }
$manifestVersion = if ($BuildNumber -gt 0) { "$version-build.$BuildNumber" } else { $version }
# .NET всегда показывает версию сборки из четырёх чисел: 0.1.0 -> 0.1.0.0.
$parts = @($fileVersion.Split('.'))
while ($parts.Count -lt 4) { $parts += '0' }
$assemblyVersion = ($parts[0..3] -join '.')

$script:failed = 0
function Check([string]$name, [bool]$ok, [string]$detail) {
    $mark = if ($ok) { 'OK    ' } else { 'ОШИБКА' }
    Write-Host ("{0}  {1}: {2}" -f $mark, $name, $detail)
    if (-not $ok) { $script:failed++ }
}

# 1. Файлы
$setup = Join-Path $artifacts "AutocadMcp-Setup-$fileVersion.exe"
$mcpb = Join-Path $artifacts "autocad-mcp-$fileVersion.mcpb"
$server = Join-Path $artifacts 'mcpb\server\autocad-mcp-server.exe'
$skillZip = Join-Path $artifacts "autocad-drafting-skill-$fileVersion.zip"
$sumsFile = Join-Path $artifacts 'SHA256SUMS.txt'
foreach ($f in $setup, $mcpb, $server, $skillZip, $sumsFile) { Check 'Файл на месте' (Test-Path $f) $f }
if ($script:failed -gt 0) { throw "Пакет неполный: не хватает файлов ($($script:failed))." }

# 2. Контрольные суммы
$lines = @(Get-Content $sumsFile | Where-Object { $_ })
Check 'Строк в SHA256SUMS.txt' ($lines.Count -eq 4) "$($lines.Count) (ожидалось 4)"
foreach ($line in $lines) {
    $hash, $rel = $line -split '  ', 2
    $path = Join-Path $artifacts ($rel -replace '/', '\')
    $actual = if (Test-Path $path) { (Get-FileHash $path -Algorithm SHA256).Hash.ToLower() } else { '' }
    Check 'Контрольная сумма' ($actual -eq $hash) $rel
}

# 3. Сервер запускается, версия = номер сборки
$serverVersion = (& $server --version | Select-Object -First 1)
Check 'Версия сервера' ("$serverVersion".Trim() -eq $assemblyVersion) "$serverVersion (ожидалась $assemblyVersion)"

# 4. MCP: initialize + tools/list по stdio
$toolNamesCs = Get-Content (Join-Path $root 'src\AutocadMcp.Core\ToolNames.cs') -Raw
$expectedTools = @([regex]::Matches($toolNamesCs, 'public const string \w+ = "([^"]+)";') | ForEach-Object { $_.Groups[1].Value }) | Sort-Object
$psi = [System.Diagnostics.ProcessStartInfo]::new($server)
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$mcp = [System.Diagnostics.Process]::Start($psi)
try {
    function Send-Mcp($message) {
        $mcp.StandardInput.WriteLine(($message | ConvertTo-Json -Compress -Depth 10))
        $mcp.StandardInput.Flush()
    }
    function Receive-Mcp([int]$id) {
        while ($true) {
            $read = $mcp.StandardOutput.ReadLineAsync()
            if (-not $read.Wait(20000)) { throw "Сервер не ответил на запрос $id за 20 с." }
            if ($null -eq $read.Result) { throw "Сервер закрыл вывод, не ответив на запрос $id." }
            $message = $read.Result | ConvertFrom-Json
            if ($message.id -eq $id) { return $message }
        }
    }
    Send-Mcp @{ jsonrpc = '2.0'; id = 1; method = 'initialize'; params = @{ protocolVersion = '2025-06-18'; capabilities = @{}; clientInfo = @{ name = 'ci-verify'; version = '1' } } }
    $init = Receive-Mcp 1
    Check 'MCP initialize' ($null -ne $init.result) "сервер: $($init.result.serverInfo.name) $($init.result.serverInfo.version)"
    Send-Mcp @{ jsonrpc = '2.0'; method = 'notifications/initialized' }
    Send-Mcp @{ jsonrpc = '2.0'; id = 2; method = 'tools/list' }
    $list = Receive-Mcp 2
    $actualTools = @($list.result.tools | ForEach-Object { $_.name }) | Sort-Object
    Check 'Инструменты MCP' (($actualTools -join ',') -eq ($expectedTools -join ',')) ("{0} (ожидались {1})" -f ($actualTools -join ', '), ($expectedTools -join ', '))
}
finally {
    if (-not $mcp.HasExited) { $mcp.Kill() }
    $mcp.WaitForExit(5000) | Out-Null
}

# 4б. Журнал сервера: после запуска выше в нём есть строка о старте
$serverLog = Join-Path $env:LOCALAPPDATA ("AutocadMcp\logs\server-{0}.log" -f (Get-Date -Format 'yyyyMMdd'))
$serverLogText = if (Test-Path $serverLog) { [IO.File]::ReadAllText($serverLog) } else { '' }
Check 'Журнал сервера' ($serverLogText.Contains('Сервер запущен') -and $serverLogText.Contains($assemblyVersion)) $serverLog

# 5. Содержимое .mcpb
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($mcpb)
try {
    $names = @($zip.Entries | ForEach-Object { $_.FullName.Replace('\', '/') })
    Check 'В .mcpb есть сервер' ($names -contains 'server/autocad-mcp-server.exe') 'server/autocad-mcp-server.exe'
    $entry = $zip.GetEntry('manifest.json')
    $manifest = if ($entry) { $reader = [IO.StreamReader]::new($entry.Open()); try { $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() } } else { $null }
    Check 'Версия в manifest.json' ($manifest.version -eq $manifestVersion) "$($manifest.version) (ожидалась $manifestVersion)"
}
finally {
    $zip.Dispose()
}

# 5б. Навык: в корне ZIP папка autocad-drafting, в ней SKILL.md с тем же именем
$zip = [IO.Compression.ZipFile]::OpenRead($skillZip)
try {
    $entry = $zip.Entries | Where-Object { $_.FullName.Replace('\', '/') -eq 'autocad-drafting/SKILL.md' } | Select-Object -First 1
    Check 'В ZIP навыка есть autocad-drafting/SKILL.md' ($null -ne $entry) $skillZip
    if ($entry) {
        $reader = [IO.StreamReader]::new($entry.Open())
        try { $skillText = $reader.ReadToEnd() } finally { $reader.Dispose() }
        Check 'Имя навыка в SKILL.md' ($skillText -match '(?m)^name:\s*autocad-drafting\s*$') 'name: autocad-drafting'
    }
    $backslashed = @($zip.Entries | Where-Object { $_.FullName.Contains('\') }).Count
    Check 'Пути в ZIP навыка через /' ($backslashed -eq 0) "с обратной косой чертой: $backslashed"
}
finally {
    $zip.Dispose()
}

# 6. Установщик: проверки перед установкой и тихая установка (всё на машине CI, временное убирается в finally)
if (Get-Process -Name 'acad' -ErrorAction SilentlyContinue) { throw 'Открыт AutoCAD: закрой его перед проверкой пакета (проверка запускает установщик).' }
$tempRoot = [IO.Path]::GetTempPath()
$installDir = Join-Path $tempRoot "acm-verify-$BuildNumber"
$hkcu = [Microsoft.Win32.Registry]::CurrentUser
$acadSubKey = 'Software\Autodesk\AutoCAD\R25.0'
$layersSubKey = 'Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
$fakeAcadValue = 'C:\acm-verify-fake\acad.exe'
$createdAcadRoot = $null
$layersKey = $null
$fake = $null

function Invoke-Setup([string]$name, [string[]]$extra) {
    $log = Join-Path $tempRoot "acm-verify-$BuildNumber-$name.log"
    $setupArgs = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/DIR=$installDir", "/LOG=$log") + $extra
    $process = Start-Process -FilePath $setup -ArgumentList $setupArgs -PassThru
    $null = $process.Handle  # keeps ExitCode readable after the process ends
    # A silent install never asks anything; if it waits longer, an invisible window is waiting for a click.
    if (-not $process.WaitForExit(180000)) {
        & taskkill.exe /PID $process.Id /T /F | Out-Null
        $text = if (Test-Path $log) { [IO.File]::ReadAllText($log) } else { '' }
        throw "Тихая установка '$name' не закончилась за 3 минуты: установщик ждёт ответа в невидимом окне. Последние строки журнала установки:`n$(($text -split "`n" | Select-Object -Last 15) -join "`n")"
    }
    $text = if (Test-Path $log) { [IO.File]::ReadAllText($log) } else { '' }
    return [pscustomobject]@{ Code = $process.ExitCode; Log = $text }
}

try {
    # 6а. AutoCAD 2025 нет (на машине CI его нет): тихая установка останавливается и пишет почему
    $r = Invoke-Setup 'no-acad' @()
    Check 'Без AutoCAD 2025 установка останавливается' (($r.Code -ne 0) -and $r.Log.Contains('ACM-CHECK STOP acad2025_missing')) "код выхода $($r.Code)"

    # 6б. То же с /ALLOWOTHERVERSION=1: ставится («всё равно установить»)
    $r = Invoke-Setup 'allow' @('/ALLOWOTHERVERSION=1')
    Check 'Установка с /ALLOWOTHERVERSION=1' (($r.Code -eq 0) -and $r.Log.Contains('ACM-CHECK allow_other_version=param')) "код выхода $($r.Code)"

    # 6в. «AutoCAD 2025 установлен» и открыт: установка останавливается, AutoCAD не закрывает
    $createdAcadRoot = @('Software\Autodesk', 'Software\Autodesk\AutoCAD', $acadSubKey) |
        Where-Object { $null -eq $hkcu.OpenSubKey($_) } | Select-Object -First 1
    $hkcu.CreateSubKey($acadSubKey).Dispose()
    $fakeExe = Join-Path $tempRoot 'acm-verify-fake\acad.exe'
    New-Item -ItemType Directory -Path (Split-Path $fakeExe) -Force | Out-Null
    Copy-Item $server $fakeExe -Force
    $fake = Start-Process -FilePath $fakeExe -WindowStyle Hidden -PassThru
    Start-Sleep -Seconds 2
    $r = Invoke-Setup 'acad-open' @()
    Check 'При открытом AutoCAD установка останавливается' (($r.Code -ne 0) -and $r.Log.Contains('ACM-CHECK STOP acad_running')) "код выхода $($r.Code)"
    Check '«Поддельный AutoCAD» не закрыт установщиком' (-not $fake.HasExited) 'acad.exe работает'
    Stop-Process -Id $fake.Id -Force
    $fake.WaitForExit(5000) | Out-Null
    $fake = $null

    # 6г. AutoCAD закрыт, но настроен «от имени администратора»: ставится и предупреждает
    $layersKey = $hkcu.CreateSubKey($layersSubKey)
    $layersKey.SetValue($fakeAcadValue, '~ RUNASADMIN')
    $r = Invoke-Setup 'install' @()
    Check 'Тихая установка' ($r.Code -eq 0) "код выхода $($r.Code)"
    Check 'AutoCAD 2025 найден по ключу реестра' ($r.Log.Contains('acad2025=1')) 'ACM-CHECK acad2025=1'
    Check 'Предупреждение «от имени администратора»' ($r.Log.Contains('ACM-CHECK WARN runasadmin: AutoCAD')) 'в журнале установки'
}
finally {
    if ($fake -and -not $fake.HasExited) { Stop-Process -Id $fake.Id -Force }
    if ($layersKey) { $layersKey.DeleteValue($fakeAcadValue, $false); $layersKey.Dispose() }
    if ($createdAcadRoot) { $hkcu.DeleteSubKeyTree($createdAcadRoot, $false) }
}

foreach ($rel in 'PackageContents.xml', 'Contents\AutocadMcp.Plugin.dll', 'Contents\AutocadMcp.Core.dll') {
    Check 'Установлен файл' (Test-Path (Join-Path $installDir $rel)) $rel
}
$installedPlugin = Join-Path $installDir 'Contents\AutocadMcp.Plugin.dll'
if (Test-Path $installedPlugin) {
    $pluginVersion = [System.Reflection.AssemblyName]::GetAssemblyName($installedPlugin).Version.ToString()
    Check 'Версия надстройки' ($pluginVersion -eq $assemblyVersion) "$pluginVersion (ожидалась $assemblyVersion)"
    [xml]$package = Get-Content (Join-Path $installDir 'PackageContents.xml')
    Check 'Версия в PackageContents.xml' ($package.ApplicationPackage.AppVersion -eq $fileVersion) $package.ApplicationPackage.AppVersion
}
$installedMcpb = Join-Path $env:LOCALAPPDATA 'AutocadMcp\setup\autocad-mcp.mcpb'
$sameMcpb = (Test-Path $installedMcpb) -and ((Get-FileHash $installedMcpb).Hash -eq (Get-FileHash $mcpb).Hash)
Check 'Расширение Claude внутри установщика' $sameMcpb $installedMcpb
$startMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\AutoCAD MCP'
$shortcuts = @(Get-ChildItem $startMenu -Filter '*.lnk' -ErrorAction SilentlyContinue).Count
Check 'Ярлыки в меню Пуск' ($shortcuts -eq 2) "$shortcuts (ожидалось 2: журналы и подключение к Claude)"
$installLogs = @(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'AutocadMcp\logs') -Filter 'install-*.log' -ErrorAction SilentlyContinue)
Check 'Журналы установки рядом с журналом коннектора' ($installLogs.Count -ge 4) "$($installLogs.Count) (ожидалось 4: по одному на каждый запуск выше)"

Write-Host ''
if ($script:failed -gt 0) { throw "ИТОГ: пакет не прошёл проверку, ошибок: $($script:failed). Тестировщику его не отдаём." }
Write-Host "ИТОГ: пакет $fileVersion прошёл проверку."
