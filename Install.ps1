param([switch]$NoLaunch)

$ErrorActionPreference = "Stop"
$appRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$appScript = Join-Path $appRoot "AiTaskBar.ps1"

if (-not (Test-Path -LiteralPath $appScript)) {
    throw "AiTaskBar.ps1을 찾을 수 없습니다."
}

$shell = New-Object -ComObject WScript.Shell
$startMenuFolder = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\AI 작업 센터"
New-Item -ItemType Directory -Force -Path $startMenuFolder | Out-Null

function New-AppShortcut([string]$Path, [string]$Arguments) {
    $shortcut = $shell.CreateShortcut($Path)
    $shortcut.TargetPath = (Get-Command powershell.exe).Source
    $shortcut.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$appScript`" $Arguments"
    $shortcut.WorkingDirectory = $appRoot
    $shortcut.IconLocation = "$env:SystemRoot\System32\shell32.dll,44"
    $shortcut.Description = "여러 AI 작업의 상태와 알림을 한눈에 확인합니다."
    $shortcut.Save()
}

New-AppShortcut (Join-Path $startMenuFolder "AI 작업 센터.lnk") ""
New-AppShortcut (Join-Path ([Environment]::GetFolderPath("Startup")) "AI 작업 센터.lnk") "-StartMinimized"
New-AppShortcut (Join-Path ([Environment]::GetFolderPath("Desktop")) "AI 작업 센터.lnk") ""

if (-not $NoLaunch) {
    Start-Process powershell.exe -ArgumentList @(
        "-NoProfile",
        "-ExecutionPolicy", "Bypass",
        "-WindowStyle", "Hidden",
        "-File", "`"$appScript`""
    )
}

Write-Host "AI 작업 센터 설치가 완료되었습니다."
Write-Host "시작 메뉴, 바탕 화면, Windows 자동 시작에 등록했습니다."
