# Сборка всего, что получает тестировщик. Обычно её запускает GitHub Actions (задание package в
# .github/workflows/ci.yml); на Маке не запускается: Inno Setup есть только для Windows.
# Запуск на Windows из корня репозитория:
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/package.ps1 [-BuildNumber N] [-SkipTests]
# Результат в папке artifacts\:
#   AutocadMcp-Setup-<версия>.exe        установщик: надстройка для AutoCAD + расширение для Claude Desktop внутри
#   autocad-mcp-<версия>.mcpb            то же расширение для Claude Desktop отдельно
#   mcpb\server\autocad-mcp-server.exe   тот же сервер отдельно, для самопроверки --smoke
#   autocad-drafting-skill-<версия>.zip  навык для Claude (знания по черчению), грузится в Claude отдельно
#   SHA256SUMS.txt                       контрольные суммы четырёх файлов выше
# <версия> = версия из Directory.Build.props, а с -BuildNumber N ещё и номер сборки: 0.1.0.N.
# Без -SkipTests упаковка начинается только после зелёных тестов. CI передаёт -SkipTests,
# потому что задание windows уже прогнало их на этом же коммите.

param(
    [int]$BuildNumber = 0,
    [switch]$SkipTests
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$artifacts = Join-Path $root 'artifacts'

[xml]$props = Get-Content (Join-Path $root 'Directory.Build.props')
$version = ($props.Project.PropertyGroup | Where-Object { $_.Version } | Select-Object -First 1).Version
if (-not $version) { throw 'Не найдена версия в Directory.Build.props' }
# Номер сборки виден тестировщику в именах файлов, в MCPSTATUS и в Claude Desktop,
# иначе две сборки подряд неотличимы. Manifest .mcpb получает semver-вид 0.1.0-build.N.
$fileVersion = if ($BuildNumber -gt 0) { "$version.$BuildNumber" } else { $version }
$manifestVersion = if ($BuildNumber -gt 0) { "$version-build.$BuildNumber" } else { $version }
Write-Host "Версия: $fileVersion (расширение: $manifestVersion)"

function Step([string]$text) { Write-Host ''; Write-Host "==> $text" }

if ($SkipTests) {
    Step '1/7 Тесты пропущены (-SkipTests: их уже прогнало задание windows)'
} else {
    Step '1/7 Тесты (без зелёных тестов упаковки не будет)'
    dotnet test AutocadMcp.sln -c Release
    if ($LASTEXITCODE -ne 0) { throw 'Тесты не прошли. Упаковка остановлена.' }
}

Step '2/7 Очистка папки artifacts'
$full = [IO.Path]::GetFullPath($artifacts)
if (-not $full.StartsWith([IO.Path]::GetFullPath($root))) { throw 'artifacts вне репозитория — остановка' }
if (Test-Path $artifacts) { Remove-Item -Recurse -Force $artifacts }
New-Item -ItemType Directory -Path $artifacts | Out-Null

Step '3/7 Сборка надстройки и Autodesk bundle'
dotnet build src/AutocadMcp.Plugin -c Release "-p:Version=$fileVersion"
if ($LASTEXITCODE -ne 0) { throw 'Надстройка не собралась' }
$bin = Join-Path $root 'src\AutocadMcp.Plugin\bin\Release\net8.0-windows'
$bundle = Join-Path $artifacts 'bundle\AutocadMcp.bundle'
$contents = Join-Path $bundle 'Contents'
New-Item -ItemType Directory -Path $contents -Force | Out-Null
foreach ($f in 'AutocadMcp.Plugin.dll', 'AutocadMcp.Core.dll') { Copy-Item (Join-Path $bin $f) $contents }
# Защита: в пакет не должны попасть DLL самого AutoCAD.
if (Get-ChildItem $contents -Filter 'Ac*.dll') { throw 'В пакет попали DLL AutoCAD — так быть не должно' }
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[IO.File]::WriteAllText((Join-Path $bundle 'PackageContents.xml'),
    (Get-Content 'packaging/bundle/PackageContents.xml' -Raw -Encoding UTF8).Replace('__VERSION__', $fileVersion), $utf8NoBom)

Step '4/7 Сборка MCP-сервера (один exe, .NET не нужен на компьютере тестировщика)'
$serverOut = Join-Path $artifacts 'mcpb\server'
dotnet publish src/AutocadMcp.Server -c Release -r win-x64 --self-contained true "-p:Version=$fileVersion" `
    -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:DebugType=none -o $serverOut
if ($LASTEXITCODE -ne 0) { throw 'MCP-сервер не собрался' }
[IO.File]::WriteAllText((Join-Path $artifacts 'mcpb\manifest.json'),
    (Get-Content 'packaging/mcpb/manifest.json' -Raw -Encoding UTF8).Replace('__VERSION__', $manifestVersion), $utf8NoBom)

Step '5/7 Расширение Claude Desktop (.mcpb): собирается до установщика, он кладёт его внутрь'
# Версия mcpb закреплена, чтобы сборка была повторяемой.
npx -y '@anthropic-ai/mcpb@2.1.2' validate (Join-Path $artifacts 'mcpb\manifest.json')
if ($LASTEXITCODE -ne 0) { throw 'manifest.json не прошёл проверку' }
$mcpbFile = Join-Path $artifacts "autocad-mcp-$fileVersion.mcpb"
npx -y '@anthropic-ai/mcpb@2.1.2' pack (Join-Path $artifacts 'mcpb') $mcpbFile
if ($LASTEXITCODE -ne 0) { throw '.mcpb не собрался' }

Step '6/7 Установщик (Inno Setup)'
$iscc = @(
    (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
    (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw 'Не найден Inno Setup 6 (winget install JRSoftware.InnoSetup)' }
& $iscc "/DAppVersion=$fileVersion" "/DSourceDir=$bundle" "/DMcpbFile=$mcpbFile" 'packaging/installer/AutocadMcp.iss'
if ($LASTEXITCODE -ne 0) { throw 'Установщик не собрался' }

Step '7/7 Навык для Claude (ZIP)'
# В корне архива — папка навыка с тем же именем, что и в SKILL.md (требование Claude к загрузке).
$skillZip = Join-Path $artifacts "autocad-drafting-skill-$fileVersion.zip"
Compress-Archive -Path (Join-Path $root 'skill\autocad-drafting') -DestinationPath $skillZip

$outputs = @(Get-ChildItem $artifacts -File | Where-Object { $_.Extension -in '.exe', '.mcpb', '.zip' }) + @(Get-Item (Join-Path $serverOut 'autocad-mcp-server.exe'))
# Без BOM и с переводом строки LF, чтобы файл читали и sha256sum -c, и Get-FileHash.
$sums = $outputs | ForEach-Object {
    $rel = $_.FullName.Substring($artifacts.Length).TrimStart('\', '/').Replace('\', '/')
    "{0}  {1}" -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower(), $rel
}
[IO.File]::WriteAllText((Join-Path $artifacts 'SHA256SUMS.txt'), ((@($sums) -join "`n") + "`n"), $utf8NoBom)

Write-Host ''
Write-Host 'ГОТОВО. В папке artifacts:'
$outputs | ForEach-Object { Write-Host ("  {0}  ({1:N1} МБ)" -f $_.Name, ($_.Length / 1MB)) }
Write-Host '  SHA256SUMS.txt'
