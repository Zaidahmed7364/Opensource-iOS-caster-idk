<#
.SYNOPSIS
  Runs the real AnyCam Updater.exe on Windows against a local stand-in for GitHub's releases.

.DESCRIPTION
  Uses small made-up versions of AnyCam.exe. Checks that an update replaces the app and the running
  updater itself, that an open AnyCam is closed only after asking, and that a version that doesn't
  start is undone. Needs the .NET SDK and Python.
#>
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Namespace Native -Name User32 -MemberDefinition @"
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr w, IntPtr l);
"@

$port = 18099
$temp = Join-Path ([IO.Path]::GetTempPath()) "anycam-updater-test"
if (Test-Path $temp) { Remove-Item $temp -Recurse -Force }
$web = Join-Path $temp "web\releases"
$app = Join-Path $temp "app"
New-Item -ItemType Directory -Force "$web\latest\download", $app | Out-Null

function New-Package([int]$Build, [string]$Folder, [switch]$Broken) {
    New-Item -ItemType Directory -Force $Folder | Out-Null
    $main = if ($Broken) { "return 3;" } else {
        "System.IO.File.AppendAllText(System.IO.Path.Combine(System.AppDomain.CurrentDomain.BaseDirectory, ""started.txt""), ""$Build "");" +
        "System.Windows.Forms.Application.Run(new System.Windows.Forms.Form()); return 0;" }
    Add-Type -TypeDefinition "class App$Build { [System.STAThread] static int Main() { $main } }" `
        -ReferencedAssemblies System.Windows.Forms -OutputType WindowsApplication -OutputAssembly (Join-Path $Folder "AnyCam.exe")
    Copy-Item "$temp\updater\AnyCam Updater.exe" $Folder
    # Makes each build's updater a different file. Bytes after the end of an .exe are ignored.
    [IO.File]::AppendAllText((Join-Path $Folder "AnyCam Updater.exe"), "build $Build")
    Set-Content (Join-Path $Folder "build.json") "{""build"":$Build,""files"":[""AnyCam.exe"",""AnyCam Updater.exe"",""build.json""]}"
}

function Publish-Package([int]$Build, [switch]$Broken) {
    New-Package $Build "$temp\package-$Build" -Broken:$Broken
    New-Item -ItemType Directory -Force "$web\download\build-$Build" | Out-Null
    $zip = "$web\download\build-$Build\AnyCam-Windows-x64.zip"
    Compress-Archive "$temp\package-$Build\*" $zip
    $hash = (Get-FileHash $zip -Algorithm SHA256).Hash
    Set-Content "$web\latest\download\update.json" "{""build"":$Build,""changes"":[""Test""],""windows"":{""size"":$((Get-Item $zip).Length),""sha256"":""$hash""}}"
}

function Wait-For([string]$What, [scriptblock]$Condition) {
    for ($i = 0; $i -lt 120; $i++) {
        $result = & $Condition
        if ($result) { return $result }
        Start-Sleep -Milliseconds 250
    }
    throw "Waited too long for: $What"
}

function Get-App { Get-Process AnyCam -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq "$app\AnyCam.exe" } }

function Find-Element([Diagnostics.Process]$Process, [string]$Name) {
    $ui = [Windows.Automation.AutomationElement]
    $ofProcess = New-Object Windows.Automation.PropertyCondition($ui::ProcessIdProperty, $Process.Id)
    $named = New-Object Windows.Automation.PropertyCondition($ui::NameProperty, $Name)
    foreach ($window in $ui::RootElement.FindAll("Children", $ofProcess)) {
        $found = $window.FindFirst("Descendants", $named)
        if ($found) { return $found }
    }
}

# UI Automation can't press these buttons from PowerShell, so send the click itself (BM_CLICK).
function Push-Button($Element) {
    [Native.User32]::PostMessage([IntPtr]$Element.Current.NativeWindowHandle, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
}

function Assert-Installed([int]$Build) {
    foreach ($file in "AnyCam.exe", "AnyCam Updater.exe", "build.json") {
        if ((Get-FileHash "$app\$file").Hash -ne (Get-FileHash "$temp\package-$Build\$file").Hash) { throw "$file is not the one of build $Build" }
    }
}

$server = $null; $updater = $null
try {
    $project = Join-Path $PSScriptRoot "..\src\AnyCam.Updater\AnyCam.Updater.csproj"
    dotnet build $project -c Release --nologo -v q "-p:UpdateSource=http://127.0.0.1:$port/releases/" -o "$temp\updater" "-p:IntermediateOutputPath=$temp\obj\"
    if ($LASTEXITCODE -ne 0) { throw "The updater doesn't build." }
    $server = Start-Process python -ArgumentList "-m", "http.server", $port, "--bind", "127.0.0.1", "--directory", "`"$temp\web`"" -PassThru -WindowStyle Hidden
    New-Package 1 "$temp\package-1"
    Copy-Item "$temp\package-1\*" $app

    Write-Host "1. An update installs, replaces the running updater and opens the app"
    Publish-Package 2
    Wait-For "the server" { try { Invoke-WebRequest "http://127.0.0.1:$port/releases/latest/download/update.json" -UseBasicParsing } catch { } } | Out-Null
    $updater = Start-Process "$app\AnyCam Updater.exe" -PassThru
    Wait-For "the updater to finish" { $updater.HasExited } | Out-Null
    Assert-Installed 2
    if (-not (Get-App)) { throw "AnyCam was not opened." }

    Write-Host "2. An open AnyCam is closed only after asking"
    Publish-Package 3
    $open = Get-App
    $updater = Start-Process "$app\AnyCam Updater.exe" -PassThru
    $ok = Wait-For "the question" { Find-Element $updater "OK" }
    if ($open.HasExited) { throw "AnyCam was closed without asking." }
    Assert-Installed 2
    Push-Button $ok
    Wait-For "the updater to finish" { $updater.HasExited } | Out-Null
    if (-not $open.HasExited) { throw "The old AnyCam is still open." }
    Assert-Installed 3
    (Get-App) | ForEach-Object { $_.CloseMainWindow() | Out-Null; $_.WaitForExit(5000) | Out-Null }

    Write-Host "3. A version that doesn't start is undone"
    Publish-Package 4 -Broken
    $updater = Start-Process "$app\AnyCam Updater.exe" -PassThru
    Wait-For "the message" { Find-Element $updater "The old version was put back" } | Out-Null
    Assert-Installed 3

    Write-Host "4. It is not tried again, and the old version still opens"
    Stop-Process $updater -Force; $updater.WaitForExit()
    $updater = Start-Process "$app\AnyCam Updater.exe" -PassThru
    Wait-For "the message" { Find-Element $updater "No working update yet" } | Out-Null
    Push-Button (Find-Element $updater "Open AnyCam")
    Wait-For "the updater to finish" { $updater.HasExited } | Out-Null
    Wait-For "AnyCam" { Get-App } | Out-Null

    Write-Host "All updater checks passed. AnyCam was started as build: $(Get-Content "$app\started.txt")"
}
finally {
    Get-App | Stop-Process -Force
    if ($updater -and -not $updater.HasExited) { Stop-Process $updater -Force }
    if ($server) { Stop-Process $server -Force }
}
