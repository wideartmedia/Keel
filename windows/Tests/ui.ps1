# Autor: Sebastian Jętczak
# Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.
#
# Usage: powershell -File windows\Tests\ui.ps1 -Program <Keel.exe> -Clip <clip.mp4> -Output <folder>
# Drives the real program through UI Automation: every stage in every language, then a clean exit.

param([string]$Program, [string]$Clip, [string]$Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Screen {
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr window, IntPtr canvas, uint flags);
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr window, int id);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr first, IntPtr second);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Box box);
    public struct Box { public int Left, Top, Right, Bottom; }
}
'@
$A = [System.Windows.Automation.AutomationElement]
$Scope = [System.Windows.Automation.TreeScope]
New-Item $Output -ItemType Directory -Force | Out-Null

function Find($Root, [string]$Name, [double]$Seconds = 10) {
    $condition = New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, $Name)
    $limit = (Get-Date).AddSeconds($Seconds)
    do {
        $found = $Root.FindFirst($Scope::Descendants, $condition)
        if ($found) { return $found }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $limit)
    throw "Not found: $Name"
}
function Press($Element) {
    $pattern = $null
    foreach ($kind in [System.Windows.Automation.SelectionItemPattern], [System.Windows.Automation.InvokePattern], [System.Windows.Automation.TogglePattern]) {
        if (-not $Element.TryGetCurrentPattern($kind::Pattern, [ref]$pattern)) { continue }
        if ($pattern -is [System.Windows.Automation.SelectionItemPattern]) { $pattern.Select() }
        elseif ($pattern -is [System.Windows.Automation.InvokePattern]) { $pattern.Invoke() }
        else { $pattern.Toggle() }
        Start-Sleep -Milliseconds 250
        return
    }
    throw "Cannot press: $($Element.Current.Name)"
}
# Okno modalne zatrzymuje wywołanie do swojego zamknięcia, więc przycisk naciska osobny proces.
function PressApart([string]$Name) {
    Start-Job -ArgumentList $process.Id, $Name {
        param($id, $name)
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
        $E = [System.Windows.Automation.AutomationElement]
        $w = $E::FromHandle((Get-Process -Id $id).MainWindowHandle)
        $b = $w.FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition($E::NameProperty, $name)))
        $b.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    }
}
# Przycisk może mieć tę samą nazwę co otwierane okno, więc liczy się rodzaj elementu.
function Dialog {
    $kind = New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Window)
    for ($i = 0; $i -lt 100; $i++) {
        Start-Sleep -Milliseconds 200
        $found = $window.FindFirst($Scope::Descendants, $kind)
        if ($found) { return $found }
    }
    throw 'The dialog did not open'
}
function Save([IntPtr]$Window, [string]$Name) {
    $box = New-Object Screen+Box
    [Screen]::GetWindowRect($Window, [ref]$box) | Out-Null
    $image = New-Object System.Drawing.Bitmap(($box.Right - $box.Left), ($box.Bottom - $box.Top))
    $graphics = [System.Drawing.Graphics]::FromImage($image)
    $canvas = $graphics.GetHdc()
    [Screen]::PrintWindow($Window, $canvas, 2) | Out-Null
    $graphics.ReleaseHdc($canvas)
    $image.Save("$Output\$Name.jpg", [System.Drawing.Imaging.ImageFormat]::Jpeg)
    $graphics.Dispose(); $image.Dispose()
}
# Wszystkie zrzuty na jednej stronie, do obejrzenia bez rozpakowywania.
function Sheet {
    $page = Get-ChildItem $Output -Filter *.jpg | Sort-Object Name | ForEach-Object {
        '<h2>{0}</h2><img src="data:image/jpeg;base64,{1}">' -f $_.BaseName, [Convert]::ToBase64String([IO.File]::ReadAllBytes($_.FullName))
    }
    Set-Content "$Output.html" "<!DOCTYPE html><meta charset=utf-8><title>Keel</title><style>body{background:#888;font:14px sans-serif}img{max-width:100%}</style>$page" -Encoding UTF8
}
# Teksty z tych samych plików, z których korzysta program.
function Texts([string]$Language) {
    $table = @{}
    foreach ($file in "resources\$Language.lproj\Localizable.strings", "windows\App\Strings\$Language.strings") {
        foreach ($m in [regex]::Matches((Get-Content $file -Raw -Encoding UTF8), '"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')) { $table[$m.Groups[1].Value] = $m.Groups[2].Value }
    }
    $table
}

$texts = @{}
foreach ($language in 'en', 'pl', 'de', 'es') { $texts[$language] = Texts $language }
foreach ($language in 'pl', 'de', 'es') {
    $missing = $texts.en.Keys | Where-Object { -not $texts[$language].ContainsKey($_) }
    if ($missing) { throw "Missing in ${language}: $missing" }
}

$folder = Split-Path $Program
$data = if (Test-Path "$folder\portable.txt") { "$folder\Data" } else { "$env:LOCALAPPDATA\Keel" }
if (Test-Path "$data\settings.json") { Remove-Item "$data\settings.json" }
$started = Get-Date
$process = Start-Process $Program -ArgumentList "`"$Clip`"" -PassThru
try {
    $limit = (Get-Date).AddSeconds(40)
    while (-not $process.MainWindowHandle -or $process.MainWindowHandle -eq [IntPtr]::Zero) {
        if ($process.HasExited) { throw "Keel exited with code $($process.ExitCode)" }
        if ((Get-Date) -gt $limit) { throw 'The window did not open' }
        Start-Sleep -Milliseconds 200
        $process.Refresh()
    }
    $handle = $process.MainWindowHandle
    $window = $A::FromHandle($handle)
    Save $handle '00-start'
    # Po analizie program sam przechodzi do etapu 2.
    Find $window $texts.en['next.compare'] 120 | Out-Null
    $slider = $window.FindAll($Scope::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Slider))) |
        Where-Object { $_.Current.Name -eq $texts.en['intensity'] } | Select-Object -First 1
    $slider.GetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern).SetValue(0.8)
    Start-Sleep -Seconds 2

    $names = @{ en = 'English'; pl = 'Polski'; de = 'Deutsch'; es = 'Español' }
    $current = 'en'
    foreach ($language in 'en', 'pl', 'de', 'es') {
        if ($language -ne $current) {
            Press (Find $window $texts[$current]['language'])
            # Menu jest osobnym oknem tego samego programu.
            $own = New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $process.Id)
            $item = $null
            for ($i = 0; $i -lt 50 -and -not $item; $i++) {
                foreach ($top in $A::RootElement.FindAll($Scope::Children, $own)) {
                    $item = $top.FindFirst($Scope::Subtree, (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, $names[$language])))
                    if ($item) { break }
                }
                Start-Sleep -Milliseconds 100
            }
            if (-not $item) { throw "Language not in the menu: $language" }
            Press $item
            $current = $language
        }
        $t = $texts[$language]
        $number = 1
        foreach ($stage in 'load', 'stabilize', 'compare', 'export') {
            Press (Find $window "$number. $($t["stage.$stage"])")
            if ($stage -eq 'compare') {
                foreach ($mode in 'sideBySide', 'crop', 'split') { Press (Find $window $t["compare.$mode"]); Start-Sleep -Milliseconds 500; if ($language -eq 'en') { Save $handle "$language-3-$mode" } }
            }
            Start-Sleep -Milliseconds 500
            Save $handle "$language-$number-$stage"
            $number++
        }
        Press (Find $window "2. $($t['stage.stabilize'])")
        $kept = $window.FindAll($Scope::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Slider))) |
            Where-Object { $_.Current.Name -eq $t['intensity'] } | Select-Object -First 1
        $value = $kept.GetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern).Current.Value
        if ([Math]::Abs($value - 0.8) -gt 0.001) { throw "The setting was lost after switching to ${language}: $value" }
        Press (Find $window $t['diagnostics.show'])
        Start-Sleep -Milliseconds 500
        Save $handle "$language-5-diagnostics"
        Press (Find $window $t['diagnostics.hide'])
    }
    $saved = Get-Content "$data\settings.json" -Raw
    if ($saved -notmatch '"language":"es"') { throw "The language was not saved: $saved" }

    $job = PressApart $texts.es['menu.about']
    $dialog = Dialog
    Start-Sleep -Milliseconds 800
    Save ([IntPtr]$dialog.Current.NativeWindowHandle) 'es-6-about'
    Find $dialog $texts.es['about.author'] | Out-Null
    $dialog.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
    Wait-Job $job -Timeout 20 | Out-Null
    Remove-Job $job -Force

    # Eksport tak, jak robi to użytkownik: jakość, systemowe okno folderu, zapis obok oryginału.
    $t = $texts.es
    $before = (Get-FileHash $Clip).Hash
    $result = Join-Path (Split-Path $Clip) "$([IO.Path]::GetFileNameWithoutExtension($Clip))_keel.mp4"
    if (Test-Path $result) { throw "Already exists: $result" }
    Press (Find $window "4. $($t['stage.export'])")
    Press (Find $window $t['preset.social'])
    $job = PressApart $t['export.chooseFolder']
    $dialog = Dialog
    Find $dialog $t['panel.folder.button'] | Out-Null
    $picker = [IntPtr]$dialog.Current.NativeWindowHandle
    Start-Sleep -Seconds 1
    Save $picker 'es-7-folder'
    # Okno systemowe nie wystawia przycisku testom, więc dostaje polecenie OK. Pomija je, dopóki wczytuje zawartość.
    for ($i = 0; $i -lt 15 -and $job.State -eq 'Running'; $i++) {
        [Screen]::PostMessage($picker, 0x111, [IntPtr]1, [Screen]::GetDlgItem($picker, 1)) | Out-Null
        Wait-Job $job -Timeout 2 | Out-Null
    }
    if ($job.State -eq 'Running') { throw 'The folder window did not close' }
    Remove-Job $job -Force
    Press (Find $window $t['export.start'])
    Start-Sleep -Seconds 2
    Save $handle 'es-8-exporting'
    Find $window $t['export.reveal'] 150 | Out-Null
    Save $handle 'es-9-exported'
    if (-not (Test-Path $result)) { throw "No exported file: $result" }
    'Exported {0:N1} MB' -f ((Get-Item $result).Length / 1MB)
    if ((Get-Item $result).Length -lt 100KB) { throw 'The exported file is too small' }
    if ((Get-FileHash $Clip).Hash -ne $before) { throw 'The original clip was changed' }
    Remove-Item $result

    $process.Refresh()
    '{0:N0} MB of memory, {1:N1} s of processor time' -f ($process.WorkingSet64 / 1MB), $process.TotalProcessorTime.TotalSeconds
    if (Get-NetTCPConnection -OwningProcess $process.Id -ErrorAction SilentlyContinue) { throw 'Keel opened a network connection' }
    $window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
    if (-not $process.WaitForExit(30000)) { throw 'Keel did not close' }
    if ($process.ExitCode) { throw "Keel closed with code $($process.ExitCode)" }
    $rest = Get-ChildItem "$data\Temp" -ErrorAction SilentlyContinue
    if ($rest) { throw "Temporary files were left: $rest" }
    'UI test passed'
    Sheet
} catch {
    # Treść nieobsłużonego wyjątku zapisuje tylko dziennik systemu.
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = '.NET Runtime', 'Application Error'; StartTime = $started } -ErrorAction SilentlyContinue |
        Select-Object -First 2 | ForEach-Object { Write-Host $_.Message }
    if (-not $process.HasExited) { try { Save $process.MainWindowHandle 'failure' } catch { } ; Stop-Process $process -Force }
    Sheet
    throw
}
