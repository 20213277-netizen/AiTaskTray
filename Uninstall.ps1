$ErrorActionPreference = "Stop"

Get-Process powershell -ErrorAction SilentlyContinue | Where-Object {
    try { $_.MainWindowTitle -eq "AI 작업 센터" } catch { $false }
} | Stop-Process -Force -ErrorAction SilentlyContinue

$paths = @(
    (Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\AI 작업 센터"),
    (Join-Path ([Environment]::GetFolderPath("Startup")) "AI 작업 센터.lnk"),
    (Join-Path ([Environment]::GetFolderPath("Desktop")) "AI 작업 센터.lnk")
)

foreach ($path in $paths) {
    if (Test-Path -LiteralPath $path) {
        Remove-Item -LiteralPath $path -Recurse -Force
    }
}

Write-Host "AI 작업 센터 바로가기와 자동 실행 등록을 제거했습니다."
Write-Host "데이터와 프로그램 파일은 보존했습니다."
