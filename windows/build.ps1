# Autor: Sebastian Jętczak
# Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.
#
# Usage: powershell -File windows\build.ps1 [-Test] [-SkipInstaller]
# Builds dist\Keel-<version>-Windows-x64-Setup.exe and dist\Keel-<version>-Windows-x64.zip.
# Requires Windows x64, Swift 6.4, Visual Studio 2022 or later with C++, the .NET SDK and Inno Setup 6.

param([switch]$Test, [switch]$SkipInstaller)
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot)

# Natywne programy zgłaszają błąd kodem wyjścia, którego PowerShell sam nie sprawdza.
function Invoke-Tool([string]$Program, [string[]]$Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program failed with code $LASTEXITCODE" }
}

$version = [regex]::Match((Get-Content scripts\Info.plist -Raw), 'CFBundleShortVersionString</key>\s*<string>([\d.]+)<').Groups[1].Value
if (-not $version) { throw 'Version not found in scripts\Info.plist' }

# Kompilator Swift korzysta z nagłówków i programu łączącego Visual Studio.
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$studio = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $studio) { throw 'Visual Studio with C++ tools not found' }
if (-not $env:VCToolsInstallDir) {
    cmd /c "`"$studio\VC\Auxiliary\Build\vcvars64.bat`" >nul && set" | ForEach-Object {
        if ($_ -match '^([^=]+)=(.*)$') { Set-Item "env:$($Matches[1])" $Matches[2] }
    }
}

$work = 'build\windows'
$stage = "$work\Keel"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item $stage -ItemType Directory -Force | Out-Null
New-Item dist -ItemType Directory -Force | Out-Null

# Interfejs kompiluje się obok silnika, bo nic ich na tym etapie nie łączy.
$interface = Start-Job -ArgumentList "$PWD", $work, $version {
    param($root, $work, $version)
    Set-Location $root
    & dotnet build windows\App\Keel.csproj -c Release -v quiet -nologo "-p:Version=$version" "-p:BaseIntermediateOutputPath=$root/$work/obj/" -o "$work\app"
    if ($LASTEXITCODE) { throw 'The interface did not compile' }
}
try {
    if ($Test) { Invoke-Tool swift @('test', '-c', 'release', '--scratch-path', "$work\swift") }
    Invoke-Tool swift @('build', '-c', 'release', '--product', 'KeelEngine', '--scratch-path', "$work\swift")
} finally {
    Receive-Job $interface -Wait -ErrorAction Continue
}
if ($interface.State -ne 'Completed') { throw 'The interface did not compile' }
Copy-Item "$work\app\Keel.exe" $stage

# Obok programu trafiają tylko te biblioteki, z których silnik rzeczywiście korzysta.
$engine = (Get-ChildItem "$work\swift" -Recurse -Filter KeelEngine.dll | Select-Object -First 1).FullName
$runtime = Split-Path (Get-Command swiftCore.dll -ErrorAction Stop).Source
$redist = (Get-ChildItem "$studio\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory | Sort-Object FullName | Select-Object -Last 1).FullName
$pending = [Collections.Generic.Queue[string]]::new()
$pending.Enqueue($engine)
$copied = @{}
while ($pending.Count) {
    $file = $pending.Dequeue()
    if ($copied[(Split-Path $file -Leaf).ToLower()]) { continue }
    $copied[(Split-Path $file -Leaf).ToLower()] = $true
    Copy-Item $file $stage
    foreach ($line in (& dumpbin /nologo /dependents $file)) {
        $name = $line.Trim()
        if ($name -notmatch '^[\w.+-]+\.dll$') { continue }
        foreach ($folder in $runtime, $redist) { if (Test-Path "$folder\$name") { $pending.Enqueue("$folder\$name"); break } }
    }
}
Copy-Item PRIVACY_POLICY.md, LICENSE, windows\THIRD_PARTY_NOTICES.txt $stage

if (-not $SkipInstaller) {
    $compiler = (Get-Command ISCC.exe -ErrorAction SilentlyContinue).Source
    if (-not $compiler) { $compiler = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe" }
    Invoke-Tool $compiler @('/Q', "/DVersion=$version", "/DSource=$PWD\$stage", "/DOutput=$PWD\dist", 'windows\Installer\Keel.iss')
}

# Ten plik obok programu włącza tryb przenośny: ustawienia i pliki robocze trafiają do folderu Data.
$portable = "$work\portable\Keel"
if (Test-Path "$work\portable") { Remove-Item "$work\portable" -Recurse -Force }
New-Item "$work\portable" -ItemType Directory | Out-Null
Copy-Item $stage $portable -Recurse
Set-Content "$portable\portable.txt" 'Keel keeps its settings and temporary files in the Data folder next to this file. Delete this file to use %LOCALAPPDATA%\Keel instead.'
Compress-Archive $portable "dist\Keel-$version-Windows-x64.zip" -Force
Get-ChildItem dist -Filter "Keel-$version-Windows*" | ForEach-Object { '{0}  {1:N1} MB' -f $_.Name, ($_.Length / 1MB) }
