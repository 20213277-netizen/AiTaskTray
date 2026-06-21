param(
    [switch]$StartMinimized,
    [switch]$ShowPanel,
    [switch]$SelfTest
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not ("NativeWindowTools" -as [type])) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class NativeWindowTools {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern int SetWindowRgn(IntPtr hWnd, IntPtr hRgn, bool redraw);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateRoundRectRgn(int left, int top, int right, int bottom, int width, int height);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
}
"@
}

[NativeWindowTools]::SetProcessDPIAware() | Out-Null
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:DataRoot = Join-Path $script:Root "data"
$script:AdapterRoot = Join-Path $script:DataRoot "adapters"
$script:SettingsPath = Join-Path $script:DataRoot "settings.json"
$script:HistoryPath = Join-Path $script:DataRoot "history.json"
$script:StatePath = Join-Path $script:DataRoot "ui-state.json"
$script:Tasks = @()
$script:KnownStates = @{}
$script:TokenInfo = $null
$script:Unread = 0
$script:PanelOpen = $false
$script:Closing = $false
$script:SelectedFilter = "전체"

New-Item -ItemType Directory -Force -Path $script:AdapterRoot | Out-Null

$C = @{
    Background = [Drawing.Color]::FromArgb(13, 18, 30)
    Surface = [Drawing.Color]::FromArgb(22, 29, 44)
    Surface2 = [Drawing.Color]::FromArgb(31, 41, 59)
    Border = [Drawing.Color]::FromArgb(52, 65, 85)
    Text = [Drawing.Color]::FromArgb(241, 245, 249)
    Muted = [Drawing.Color]::FromArgb(148, 163, 184)
    Accent = [Drawing.Color]::FromArgb(124, 92, 255)
    Blue = [Drawing.Color]::FromArgb(59, 130, 246)
    Amber = [Drawing.Color]::FromArgb(245, 158, 11)
    Green = [Drawing.Color]::FromArgb(34, 197, 94)
    Red = [Drawing.Color]::FromArgb(239, 68, 68)
}

function Save-Json([string]$Path, $Value) {
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
}

function Get-Defaults {
    [ordered]@{
        refreshSeconds = 3
        staleMinutes = 15
        notificationsEnabled = $true
        soundEnabled = $true
        quietHoursEnabled = $false
        quietStart = "22:00"
        quietEnd = "08:00"
        notifyCompleted = $true
        notifyFailed = $true
        notifyWaiting = $true
        notifyStale = $true
        autoStart = $true
        enabledServices = @("ChatGPT", "Codex", "Claude", "Gemini")
        notifyServices = @("ChatGPT", "Codex", "Claude", "Gemini")
        notificationDurationSeconds = 7
        widgetWidth = 132
        popupWidth = 470
        popupHeight = 610
        dockInsideTaskbar = $true
        preferDesktopApps = $true
        webFallbackEnabled = $false
        codexIntegrationEnabled = $true
        codexRecentThreadCount = 10
        codexSessionRoot = "$env:USERPROFILE\.codex"
    }
}

function Load-Settings {
    $defaults = Get-Defaults
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try { $loaded = Get-Content $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $loaded = $null }
    }
    if (-not $loaded) { $loaded = [pscustomobject]$defaults }
    foreach ($key in $defaults.Keys) {
        if ($null -eq $loaded.PSObject.Properties[$key]) {
            $loaded | Add-Member -NotePropertyName $key -NotePropertyValue $defaults[$key]
        }
    }
    Save-Json $script:SettingsPath $loaded
    return $loaded
}

$script:Settings = Load-Settings

function Status-Text([string]$Status, [bool]$Stale = $false) {
    if ($Stale) { return "정체" }
    switch ($Status) {
        "running" { "실행 중" }
        "waiting" { "승인 필요" }
        "completed" { "완료" }
        "failed" { "실패" }
        default { "확인 필요" }
    }
}

function Status-Color([string]$Status, [bool]$Stale = $false) {
    if ($Stale) { return $C.Amber }
    switch ($Status) {
        "running" { $C.Blue }
        "waiting" { $C.Amber }
        "completed" { $C.Green }
        "failed" { $C.Red }
        default { $C.Muted }
    }
}

function Normalize-Task($Task, [string]$Source) {
    $now = Get-Date
    $started = $now
    $updated = $now
    [datetime]::TryParse([string]$Task.startedAt, [ref]$started) | Out-Null
    [datetime]::TryParse([string]$Task.updatedAt, [ref]$updated) | Out-Null
    $status = ([string]$Task.status).ToLowerInvariant()
    if ($status -notin @("running", "waiting", "completed", "failed")) { $status = "waiting" }
    $progress = 0
    [int]::TryParse([string]$Task.progress, [ref]$progress) | Out-Null
    $progress = [Math]::Max(0, [Math]::Min(100, $progress))
    $approvalRequired = $status -eq "waiting"
    if ($null -ne $Task.PSObject.Properties["approvalRequired"]) {
        $approvalRequired = [bool]$Task.approvalRequired
    }
    [pscustomobject]@{
        id = if ($Task.id) { [string]$Task.id } else { [guid]::NewGuid().ToString() }
        service = if ($Task.service) { [string]$Task.service } else { "기타 AI" }
        project = if ($Task.project) { [string]$Task.project } else { [string]$Task.title }
        title = if ($Task.title) { [string]$Task.title } else { "이름 없는 작업" }
        status = $status
        progress = $progress
        startedAt = $started
        updatedAt = $updated
        result = [string]$Task.result
        url = [string]$Task.url
        appUrl = [string]$Task.appUrl
        appPath = [string]$Task.appPath
        allowWebFallback = if ($null -ne $Task.PSObject.Properties["allowWebFallback"]) { [bool]$Task.allowWebFallback } else { [bool]$script:Settings.webFallbackEnabled }
        approvalRequired = $approvalRequired
        approvalMessage = [string]$Task.approvalMessage
        approveUrl = [string]$Task.approveUrl
        rejectUrl = [string]$Task.rejectUrl
        source = $Source
        stale = ($status -eq "running" -and ($now - $updated).TotalMinutes -ge [double]$script:Settings.staleMinutes)
    }
}

function Short-Text([string]$Text, [int]$Max = 120) {
    if (-not $Text) { return "" }
    $clean = ($Text -replace "\s+", " ").Trim()
    if ($clean.Length -le $Max) { return $clean }
    return $clean.Substring(0, $Max - 1) + "…"
}

function Compact-Number([double]$Value) {
    if ($Value -ge 1000000) { return "{0:N1}M" -f ($Value / 1000000) }
    if ($Value -ge 1000) { return "{0:N1}K" -f ($Value / 1000) }
    return "{0:N0}" -f $Value
}

function Test-Protocol([string]$Name) {
    if (-not $Name) { return $false }
    foreach ($root in @("HKCU:\Software\Classes\$Name", "Registry::HKEY_CLASSES_ROOT\$Name")) {
        try {
            $item = Get-ItemProperty -LiteralPath $root -ErrorAction Stop
            if ($null -ne $item.PSObject.Properties["URL Protocol"]) { return $true }
        } catch {}
    }
    return $false
}

function Find-CodexSessionFile([string]$ThreadId, [string]$SessionRoot) {
    if (-not $ThreadId -or -not (Test-Path -LiteralPath $SessionRoot)) { return $null }
    $sessions = Join-Path $SessionRoot "sessions"
    if (-not (Test-Path -LiteralPath $sessions)) { return $null }
    try {
        return Get-ChildItem -LiteralPath $sessions -Filter "*.jsonl" -File -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like "*$ThreadId*" } |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
    } catch { return $null }
}

function Read-JsonLineSafe([string]$Line) {
    if (-not $Line) { return $null }
    try { return $Line | ConvertFrom-Json -ErrorAction Stop } catch { return $null }
}

function Get-PayloadText($Payload) {
    if ($null -eq $Payload) { return "" }
    foreach ($name in @("message", "text", "content", "summary")) {
        if ($null -ne $Payload.PSObject.Properties[$name] -and [string]$Payload.$name) {
            return [string]$Payload.$name
        }
    }
    if ($Payload.content -is [array]) {
        $pieces = @()
        foreach ($part in @($Payload.content)) {
            if ($part.text) { $pieces += [string]$part.text }
            elseif ($part.content) { $pieces += [string]$part.content }
        }
        return ($pieces -join " ")
    }
    return ""
}

function Read-CodexTasks {
    $tasks = [Collections.Generic.List[object]]::new()
    if (-not [bool]$script:Settings.codexIntegrationEnabled) { return @() }
    $root = [Environment]::ExpandEnvironmentVariables([string]$script:Settings.codexSessionRoot)
    $indexPath = Join-Path $root "session_index.jsonl"
    if (-not (Test-Path -LiteralPath $indexPath)) { return @() }
    $limit = [Math]::Max(1, [int]$script:Settings.codexRecentThreadCount)
    $indexItems = @()
    try {
        $lines = Get-Content -LiteralPath $indexPath -Tail 300 -Encoding UTF8 -ErrorAction Stop
        foreach ($line in @($lines)) {
            $item = Read-JsonLineSafe $line
            if ($item -and $item.id) { $indexItems += $item }
        }
    } catch { return @() }

    $recent = @($indexItems |
        Sort-Object @{Expression={ try { [datetime]$_.updated_at } catch { [datetime]::MinValue } }} -Descending |
        Group-Object id |
        ForEach-Object { $_.Group | Select-Object -First 1 } |
        Select-Object -First $limit)

    foreach ($thread in $recent) {
        $sessionFile = Find-CodexSessionFile ([string]$thread.id) $root
        $started = try { [datetime]$thread.updated_at } catch { Get-Date }
        $updated = $started
        $lastStarted = [datetime]::MinValue
        $lastComplete = [datetime]::MinValue
        $latestUser = [datetime]::MinValue
        $latestAssistant = [datetime]::MinValue
        $latestText = ""
        $latestFileText = ""
        $tokenTotal = 0
        $rateLimit = 0

        if ($sessionFile) {
            $started = $sessionFile.CreationTime
            $updated = $sessionFile.LastWriteTime
            try {
                foreach ($line in @(Get-Content -LiteralPath $sessionFile.FullName -Tail 900 -Encoding UTF8 -ErrorAction Stop)) {
                    $event = Read-JsonLineSafe $line
                    if (-not $event) { continue }
                    $time = try { [datetime]$event.timestamp } catch { $updated }
                    $payload = $event.payload
                    $ptype = [string]$payload.type
                    if ($ptype -eq "task_started") { $lastStarted = $time }
                    elseif ($ptype -eq "task_complete") { $lastComplete = $time }
                    elseif ($ptype -eq "user_message") { $latestUser = $time }
                    elseif ($ptype -in @("agent_message","message")) {
                        $latestAssistant = $time
                        $text = Get-PayloadText $payload
                        if ($text) { $latestText = $text }
                    } elseif ($ptype -eq "function_call") {
                        if ($payload.name) { $latestFileText = "도구 실행 중: $($payload.name)" }
                    } elseif ($ptype -eq "token_count") {
                        try { $tokenTotal = [double]$payload.info.total_token_usage.total_tokens } catch {}
                        try { $rateLimit = [double]$payload.rate_limits.primary.used_percent } catch {}
                    }
                }
            } catch {}
        }

        $isRunning = ($lastStarted -gt $lastComplete) -or (((Get-Date) - $updated).TotalMinutes -lt 4 -and $latestUser -ge $latestAssistant)
        $status = if ($isRunning) { "running" } elseif ($latestUser -gt $latestAssistant) { "waiting" } else { "completed" }
        $progress = if ($status -eq "running") { 65 } elseif ($status -eq "waiting") { 100 } else { 100 }
        $title = if ($thread.thread_name) { [string]$thread.thread_name } else { "Codex 채팅" }
        $result = if ($latestFileText -and $status -eq "running") { $latestFileText } elseif ($latestText) { Short-Text $latestText 150 } else { "최근 Codex 세션을 추적 중입니다." }
        if ($tokenTotal -gt 0) { $result = "$result · 토큰 $(Compact-Number $tokenTotal)" }
        if ($rateLimit -gt 0) { $result = "$result · 한도 $([int]$rateLimit)%" }

        $raw = [pscustomobject]@{
            id = "codex-$($thread.id)"
            service = "Codex"
            project = $title
            title = $title
            status = $status
            progress = $progress
            startedAt = $started.ToString("o")
            updatedAt = $updated.ToString("o")
            result = $result
            appUrl = if (Test-Protocol "codex") { "codex://" } else { "" }
            url = ""
            allowWebFallback = $false
            approvalRequired = $false
        }
        $tasks.Add((Normalize-Task $raw "codex-live://$($thread.id)"))
    }
    return @($tasks)
}

function Read-CodexTokenInfo {
    if (-not [bool]$script:Settings.codexIntegrationEnabled) { return $null }
    $root = [Environment]::ExpandEnvironmentVariables([string]$script:Settings.codexSessionRoot)
    $sessions = Join-Path $root "sessions"
    if (-not (Test-Path -LiteralPath $sessions)) { return $null }
    try {
        $files = Get-ChildItem -LiteralPath $sessions -Filter "*.jsonl" -File -Recurse -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 12
        $latest = $null
        foreach ($file in @($files)) {
            foreach ($line in @(Get-Content -LiteralPath $file.FullName -Tail 400 -Encoding UTF8 -ErrorAction SilentlyContinue)) {
                $event = Read-JsonLineSafe $line
                if ($event -and [string]$event.payload.type -eq "token_count") { $latest = $event }
            }
            if ($latest) { break }
        }
        if (-not $latest) { return $null }
        $info = $latest.payload.info
        $limits = $latest.payload.rate_limits
        $tokenTimestamp = Get-Date
        try { $tokenTimestamp = [datetime]$latest.timestamp } catch {}
        return [pscustomobject]@{
            timestamp = $tokenTimestamp
            totalTokens = [double]$info.total_token_usage.total_tokens
            inputTokens = [double]$info.total_token_usage.input_tokens
            outputTokens = [double]$info.total_token_usage.output_tokens
            lastTokens = [double]$info.last_token_usage.total_tokens
            contextWindow = [double]$info.model_context_window
            primaryPercent = [double]$limits.primary.used_percent
            secondaryPercent = [double]$limits.secondary.used_percent
            primaryReset = [string]$limits.primary.resets_at
            planType = [string]$limits.plan_type
        }
    } catch { return $null }
}

function Read-Tasks {
    $all = [Collections.Generic.List[object]]::new()
    foreach ($file in Get-ChildItem $script:AdapterRoot -Filter "*.json" -File -ErrorAction SilentlyContinue) {
        try {
            $json = Get-Content $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($raw in @($json)) {
                $task = Normalize-Task $raw $file.FullName
                if (@($script:Settings.enabledServices).Count -eq 0 -or @($script:Settings.enabledServices) -contains $task.service) {
                    $all.Add($task)
                }
            }
        } catch {
            Add-History "어댑터 오류 · $($file.Name) · $($_.Exception.Message)" "failed"
        }
    }
    $liveCodex = @(Read-CodexTasks)
    if ($liveCodex.Count -gt 0) {
        $kept = [Collections.Generic.List[object]]::new()
        foreach ($item in @($all | Where-Object { -not ($_.service -eq "Codex" -and [string]$_.source -like "*.json") })) { $kept.Add($item) }
        $all = $kept
        foreach ($task in $liveCodex) {
            if (@($script:Settings.enabledServices).Count -eq 0 -or @($script:Settings.enabledServices) -contains $task.service) {
                $all.Add($task)
            }
        }
    }
    @($all | Sort-Object @{Expression={
        if ($_.approvalRequired) { 0 }
        elseif ($_.status -eq "failed") { 1 }
        elseif ($_.stale) { 2 }
        elseif ($_.status -eq "running") { 3 }
        else { 4 }
    }}, updatedAt -Descending)
}

function Elapsed([datetime]$Start) {
    $span = (Get-Date) - $Start
    if ($span.TotalDays -ge 1) { return "$([int]$span.TotalDays)일 $($span.Hours)시간" }
    if ($span.TotalHours -ge 1) { return "$([int]$span.TotalHours)시간 $($span.Minutes)분" }
    "$([Math]::Max(0,[int]$span.TotalMinutes))분"
}

function Is-Quiet {
    if (-not $script:Settings.quietHoursEnabled) { return $false }
    try {
        $now = (Get-Date).TimeOfDay
        $from = [timespan]::Parse($script:Settings.quietStart)
        $to = [timespan]::Parse($script:Settings.quietEnd)
        if ($from -le $to) { return $now -ge $from -and $now -lt $to }
        return $now -ge $from -or $now -lt $to
    } catch { return $false }
}

function Read-History {
    if (-not (Test-Path $script:HistoryPath)) { return @() }
    try { return @(Get-Content $script:HistoryPath -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return @() }
}

function Add-History([string]$Message, [string]$Kind = "info") {
    $history = [Collections.Generic.List[object]]::new()
    foreach ($item in @(Read-History)) { $history.Add($item) }
    $history.Insert(0, [ordered]@{ time=(Get-Date).ToString("o"); kind=$Kind; message=$Message })
    while ($history.Count -gt 200) { $history.RemoveAt($history.Count - 1) }
    Save-Json $script:HistoryPath @($history)
}

function Round-Window($Form, [int]$Radius) {
    if ($Form.IsHandleCreated) {
        $region = [NativeWindowTools]::CreateRoundRectRgn(0, 0, $Form.Width + 1, $Form.Height + 1, $Radius, $Radius)
        [NativeWindowTools]::SetWindowRgn($Form.Handle, $region, $true) | Out-Null
    }
}

function Keep-On-Top($Form) {
    if ($Form.IsHandleCreated -and $Form.Visible) {
        [NativeWindowTools]::SetWindowPos(
            $Form.Handle,
            [IntPtr](-1),
            $Form.Left,
            $Form.Top,
            $Form.Width,
            $Form.Height,
            0x0010
        ) | Out-Null
    }
}

function Make-Label([string]$Text, [float]$Size, [Drawing.FontStyle]$Style, [Drawing.Color]$Color) {
    $label = [Windows.Forms.Label]::new()
    $label.Text = $Text
    $label.Font = [Drawing.Font]::new("Segoe UI", $Size, $Style)
    $label.ForeColor = $Color
    $label.BackColor = [Drawing.Color]::Transparent
    $label.AutoSize = $true
    return $label
}

function Make-Button([string]$Text, [Drawing.Color]$BackColor, [int]$Width = 80) {
    $button = [Windows.Forms.Button]::new()
    $button.Text = $Text
    $button.Width = $Width
    $button.Height = 30
    $button.FlatStyle = "Flat"
    $button.FlatAppearance.BorderSize = 0
    $button.BackColor = $BackColor
    $button.ForeColor = $C.Text
    $button.Font = [Drawing.Font]::new("Segoe UI", 9, [Drawing.FontStyle]::Bold)
    $button.Cursor = [Windows.Forms.Cursors]::Hand
    return $button
}

function Make-Icon([int]$Unread) {
    $bmp = [Drawing.Bitmap]::new(32,32)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = "AntiAlias"
    $g.Clear([Drawing.Color]::Transparent)
    $g.FillEllipse([Drawing.SolidBrush]::new($C.Accent),2,2,28,28)
    $text = if ($Unread -gt 0) { [string][Math]::Min(9,$Unread) } else { "AI" }
    $font = [Drawing.Font]::new("Segoe UI",11,[Drawing.FontStyle]::Bold)
    $fmt = [Drawing.StringFormat]::new()
    $fmt.Alignment = "Center"; $fmt.LineAlignment = "Center"
    $g.DrawString($text,$font,[Drawing.Brushes]::White,[Drawing.RectangleF]::new(1,1,30,30),$fmt)
    $icon = [Drawing.Icon]::FromHandle($bmp.GetHicon()).Clone()
    $g.Dispose(); $bmp.Dispose(); $font.Dispose()
    return $icon
}

function Taskbar-WorkingArea {
    [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
}

$script:Tray = [Windows.Forms.NotifyIcon]::new()
$script:Tray.Icon = Make-Icon 0
$script:Tray.Text = "AI 작업 관리"
$script:Tray.Visible = $true

$script:Widget = [Windows.Forms.Form]::new()
$script:Widget.FormBorderStyle = "None"
$script:Widget.StartPosition = "Manual"
$script:Widget.ShowInTaskbar = $false
$script:Widget.TopMost = $true
$script:Widget.BackColor = $C.Surface
$script:Widget.Width = [int]$script:Settings.widgetWidth
$script:Widget.Height = 32
$script:Widget.Opacity = 0.98

$widgetAccent = [Windows.Forms.Panel]::new()
$widgetAccent.Dock = "Left"
$widgetAccent.Width = 4
$widgetAccent.BackColor = $C.Accent
$script:Widget.Controls.Add($widgetAccent)

$script:WidgetStatus = Make-Label "AI 불러오는 중" 8.8 "Bold" $C.Text
$script:WidgetStatus.Location = [Drawing.Point]::new(12,7)
$script:Widget.Controls.Add($script:WidgetStatus)

$script:WidgetBadge = Make-Label "" 9 "Bold" $C.Amber
$script:WidgetBadge.Anchor = "Top,Right"
$script:WidgetBadge.Location = [Drawing.Point]::new($script:Widget.Width - 45,7)
$script:Widget.Controls.Add($script:WidgetBadge)

$widgetChevron = Make-Label "⌃" 13 "Bold" $C.Muted
$widgetChevron.Anchor = "Top,Right"
$widgetChevron.Location = [Drawing.Point]::new($script:Widget.Width - 21,3)
$script:Widget.Controls.Add($widgetChevron)

$script:Popup = [Windows.Forms.Form]::new()
$script:Popup.FormBorderStyle = "None"
$script:Popup.StartPosition = "Manual"
$script:Popup.ShowInTaskbar = $false
$script:Popup.TopMost = $true
$script:Popup.BackColor = $C.Background
$script:Popup.Width = [int]$script:Settings.popupWidth
$script:Popup.Height = [int]$script:Settings.popupHeight
$script:Popup.Opacity = 0.99

$popupHeader = [Windows.Forms.Panel]::new()
$popupHeader.Dock = "Top"
$popupHeader.Height = 108
$popupHeader.BackColor = $C.Surface
$script:Popup.Controls.Add($popupHeader)

$popupTitle = Make-Label "AI 작업 관리" 17 "Bold" $C.Text
$popupTitle.Location = [Drawing.Point]::new(20,14)
$popupHeader.Controls.Add($popupTitle)

$script:PopupSummary = Make-Label "" 9.5 "Regular" $C.Muted
$script:PopupSummary.Location = [Drawing.Point]::new(22,50)
$popupHeader.Controls.Add($script:PopupSummary)

$script:PopupTokenSummary = Make-Label "토큰 사용량을 불러오는 중" 9.2 "Bold" $C.Blue
$script:PopupTokenSummary.Location = [Drawing.Point]::new(22,76)
$popupHeader.Controls.Add($script:PopupTokenSummary)

$closeButton = Make-Button "×" $C.Surface2 36
$closeButton.Height = 34
$closeButton.Font = [Drawing.Font]::new("Segoe UI",15,[Drawing.FontStyle]::Regular)
$closeButton.Anchor = "Top,Right"
$closeButton.Location = [Drawing.Point]::new($script:Popup.Width-52,14)
$popupHeader.Controls.Add($closeButton)

$filterBar = [Windows.Forms.FlowLayoutPanel]::new()
$filterBar.Dock = "Top"
$filterBar.Height = 86
$filterBar.Padding = [Windows.Forms.Padding]::new(14,10,0,0)
$filterBar.BackColor = $C.Background
$script:Popup.Controls.Add($filterBar)
$filterBar.BringToFront()

$filterButtons = @{}
foreach ($name in @("전체","승인","실행","완료","오류")) {
    $button = Make-Button $name $C.Surface2 72
    $button.Height = 29
    $button.Margin = [Windows.Forms.Padding]::new(4,0,4,0)
    $button.Tag = $name
    $button.Add_Click({
        param($sender,$eventArgs)
        $script:SelectedFilter = [string]$sender.Tag
        Render-Cards
    })
    $filterButtons[$name] = $button
    $filterBar.Controls.Add($button)
}

$searchBox = [Windows.Forms.TextBox]::new()
$searchBox.Text = "작업 검색..."
$searchBox.Width = 142
$searchBox.Height = 28
$searchBox.Margin = [Windows.Forms.Padding]::new(4,7,4,0)
$searchBox.BackColor = $C.Surface2
$searchBox.ForeColor = $C.Muted
$searchBox.BorderStyle = "FixedSingle"
$searchBox.Add_GotFocus({ if ($searchBox.Text -eq "작업 검색...") { $searchBox.Text=""; $searchBox.ForeColor=$C.Text } })
$searchBox.Add_LostFocus({ if (-not $searchBox.Text) { $searchBox.Text="작업 검색..."; $searchBox.ForeColor=$C.Muted } })
$searchBox.Add_TextChanged({ if ($searchBox.Text -ne "작업 검색...") { Render-Cards } })
$filterBar.Controls.Add($searchBox)

$serviceBox = [Windows.Forms.ComboBox]::new()
$serviceBox.DropDownStyle = "DropDownList"
$serviceBox.Width = 126
$serviceBox.Height = 28
$serviceBox.Margin = [Windows.Forms.Padding]::new(4,7,4,0)
$serviceBox.BackColor = $C.Surface2
$serviceBox.ForeColor = $C.Text
$serviceBox.Items.Add("모든 AI") | Out-Null
$serviceBox.SelectedIndex = 0
$serviceBox.Add_SelectedIndexChanged({ Render-Cards })
$filterBar.Controls.Add($serviceBox)

$projectBox = [Windows.Forms.ComboBox]::new()
$projectBox.DropDownStyle = "DropDownList"
$projectBox.Width = 126
$projectBox.Height = 28
$projectBox.Margin = [Windows.Forms.Padding]::new(4,7,4,0)
$projectBox.BackColor = $C.Surface2
$projectBox.ForeColor = $C.Text
$projectBox.Items.Add("모든 프로젝트") | Out-Null
$projectBox.SelectedIndex = 0
$projectBox.Add_SelectedIndexChanged({ Render-Cards })
$filterBar.Controls.Add($projectBox)

$script:CardFlow = [Windows.Forms.FlowLayoutPanel]::new()
$script:CardFlow.Dock = "Fill"
$script:CardFlow.FlowDirection = "TopDown"
$script:CardFlow.WrapContents = $false
$script:CardFlow.AutoScroll = $true
$script:CardFlow.Padding = [Windows.Forms.Padding]::new(12,6,8,8)
$script:CardFlow.BackColor = $C.Background
$script:Popup.Controls.Add($script:CardFlow)
$script:CardFlow.BringToFront()

$popupFooter = [Windows.Forms.Panel]::new()
$popupFooter.Dock = "Bottom"
$popupFooter.Height = 54
$popupFooter.BackColor = $C.Surface
$script:Popup.Controls.Add($popupFooter)
$popupFooter.BringToFront()

$historyButton = Make-Button "알림 기록" $C.Surface2 96
$historyButton.Location = [Drawing.Point]::new(14,11)
$popupFooter.Controls.Add($historyButton)

$settingsButton = Make-Button "설정" $C.Surface2 72
$settingsButton.Location = [Drawing.Point]::new(118,11)
$popupFooter.Controls.Add($settingsButton)

$refreshButton = Make-Button "새로고침" $C.Accent 92
$refreshButton.Anchor = "Top,Right"
$refreshButton.Location = [Drawing.Point]::new($script:Popup.Width-108,11)
$popupFooter.Controls.Add($refreshButton)

function Position-Windows {
    $area = Taskbar-WorkingArea
    $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $taskbarHeight = $screen.Bottom - $area.Bottom
    $leftPad = 8
    $widgetX = $area.Left + $leftPad
    if ([bool]$script:Settings.dockInsideTaskbar -and $taskbarHeight -gt 20) {
        $widgetY = $area.Bottom + [Math]::Max(2, [int](($taskbarHeight - $script:Widget.Height) / 2))
        if ($widgetY + $script:Widget.Height -gt $screen.Bottom - 2) { $widgetY = $screen.Bottom - $script:Widget.Height - 2 }
    } else {
        $widgetY = $area.Bottom - $script:Widget.Height - 7
    }
    $script:Widget.Location = [Drawing.Point]::new($widgetX,$widgetY)
    $popupX = $area.Left + 8
    $popupY = $widgetY - $script:Popup.Height - 8
    if ($popupY -lt $area.Top + 8) { $popupY = $area.Top + 8 }
    $script:Popup.Location = [Drawing.Point]::new($popupX,$popupY)
}

function Update-SourceStatus($Task,[string]$Status,[string]$Result) {
    try {
        $data = Get-Content $Task.source -Raw -Encoding UTF8 | ConvertFrom-Json
        $items = @($data)
        foreach ($item in $items) {
            if ([string]$item.id -eq $Task.id) {
                $item.status = $Status
                $item.updatedAt = (Get-Date).ToString("o")
                $item.result = $Result
                if ($null -ne $item.PSObject.Properties["approvalRequired"]) { $item.approvalRequired = $false }
            }
        }
        Save-Json $Task.source $(if ($data -is [array]) { $items } else { $items[0] })
        return $true
    } catch {
        Add-History "승인 상태 저장 실패 · $($Task.title)" "failed"
        return $false
    }
}

function Invoke-Approval($Task,[bool]$Approved) {
    $targetUrl = if ($Approved) { $Task.approveUrl } else { $Task.rejectUrl }
    if ($targetUrl) {
        Start-Process $targetUrl
        Add-History "$($Task.service) · $($Task.title) · $(if($Approved){'승인 화면 열기'}else{'거절 화면 열기'})" "waiting"
    } elseif (Update-SourceStatus $Task $(if($Approved){"running"}else{"failed"}) $(if($Approved){"사용자가 승인했습니다."}else{"사용자가 거절했습니다."})) {
        Add-History "$($Task.service) · $($Task.title) · $(if($Approved){'승인'}else{'거절'})" $(if($Approved){"info"}else{"failed"})
        Refresh-All $true
    } elseif ($Task.url) {
        Open-Task $Task
    }
}

function Start-TaskTarget([string]$Target) {
    if (-not $Target) { return $false }
    try {
        Start-Process $Target
        return $true
    } catch {
        return $false
    }
}

function Open-TaskDesktop($Task) {
    if (-not [bool]$script:Settings.preferDesktopApps) { return $false }
    if (Start-TaskTarget $Task.appUrl) { return $true }
    if (Start-TaskTarget $Task.appPath) { return $true }
    if ($Task.service -eq "ChatGPT" -and (Test-Protocol "chatgpt")) {
        if (Start-TaskTarget "chatgpt://") { return $true }
    }
    if ($Task.service -eq "Codex" -and (Test-Protocol "codex")) {
        if (Start-TaskTarget "codex://") { return $true }
    }
    return $false
}

function Open-Task($Task) {
    if (Open-TaskDesktop $Task) {
        Add-History "$($Task.service) · $($Task.title) · 데스크톱 앱 열기" "info"
        return
    }
    if ($Task.url -and ([bool]$Task.allowWebFallback -or [bool]$script:Settings.webFallbackEnabled)) {
        if (Start-TaskTarget $Task.url) { return }
    }
    Add-History "$($Task.service) · $($Task.title) · 데스크톱 앱 링크가 아직 등록되지 않았습니다." "waiting"
    $script:Tray.BalloonTipTitle = "데스크톱 앱 연동 필요"
    $script:Tray.BalloonTipText = "$($Task.service) 카드에 appUrl 또는 appPath를 넣으면 Chrome 대신 앱으로 열립니다."
    $script:Tray.BalloonTipIcon = "Info"
    $script:Tray.ShowBalloonTip(2500)
}

function New-TaskCard($Task) {
    $card = [Windows.Forms.Panel]::new()
    $card.Width = $script:Popup.ClientSize.Width - 39
    $card.Height = if ($Task.approvalRequired) { 158 } else { 132 }
    $card.Margin = [Windows.Forms.Padding]::new(4,5,4,5)
    $card.BackColor = $C.Surface
    $card.Cursor = [Windows.Forms.Cursors]::Hand
    $card.Tag = $Task

    $bar = [Windows.Forms.Panel]::new()
    $bar.Width = 4
    $bar.Height = $card.Height
    $bar.Location = [Drawing.Point]::new(0,0)
    $bar.BackColor = Status-Color $Task.status $Task.stale
    $card.Controls.Add($bar)

    $service = Make-Label $Task.service.ToUpperInvariant() 8 "Bold" $C.Muted
    $service.Location = [Drawing.Point]::new(16,12)
    $card.Controls.Add($service)

    $status = Make-Label (Status-Text $Task.status $Task.stale) 8.5 "Bold" (Status-Color $Task.status $Task.stale)
    $status.Anchor = "Top,Right"
    $status.Location = [Drawing.Point]::new($card.Width-88,11)
    $card.Controls.Add($status)

    $title = Make-Label $Task.title 11 "Bold" $C.Text
    $title.MaximumSize = [Drawing.Size]::new($card.Width-105,25)
    $title.Location = [Drawing.Point]::new(16,34)
    $card.Controls.Add($title)

    $resultText = if ($Task.approvalRequired -and $Task.approvalMessage) { $Task.approvalMessage } else { $Task.result }
    if (-not $resultText) { $resultText = "상세 진행 내용이 아직 없습니다." }
    $result = Make-Label $resultText 8.8 "Regular" $C.Muted
    $result.AutoSize = $false
    $result.Size = [Drawing.Size]::new($card.Width-32,34)
    $result.Location = [Drawing.Point]::new(16,62)
    $card.Controls.Add($result)

    $progressBack = [Windows.Forms.Panel]::new()
    $progressBack.Size = [Drawing.Size]::new(230,5)
    $progressBack.Location = [Drawing.Point]::new(16,104)
    $progressBack.BackColor = $C.Surface2
    $card.Controls.Add($progressBack)

    $progressFront = [Windows.Forms.Panel]::new()
    $progressFront.Size = [Drawing.Size]::new([Math]::Max(3,[int](230*$Task.progress/100)),5)
    $progressFront.Location = [Drawing.Point]::new(0,0)
    $progressFront.BackColor = Status-Color $Task.status $Task.stale
    $progressBack.Controls.Add($progressFront)

    $meta = Make-Label "$($Task.progress)%  ·  $(Elapsed $Task.startedAt)  ·  $($Task.updatedAt.ToString('HH:mm'))" 8 "Regular" $C.Muted
    $meta.Location = [Drawing.Point]::new(258,98)
    $card.Controls.Add($meta)

    if ($Task.approvalRequired) {
        $approve = Make-Button "승인" $C.Green 74
        $approve.Location = [Drawing.Point]::new($card.Width-166,120)
        $approve.Tag = $Task
        $approve.Add_Click({ param($s,$e); Invoke-Approval $s.Tag $true })
        $card.Controls.Add($approve)
        $reject = Make-Button "거절" $C.Red 66
        $reject.Location = [Drawing.Point]::new($card.Width-84,120)
        $reject.Tag = $Task
        $reject.Add_Click({ param($s,$e); Invoke-Approval $s.Tag $false })
        $card.Controls.Add($reject)
    }

    foreach ($control in @($card,$service,$title,$result,$status,$meta,$progressBack,$progressFront)) {
        $control.Add_Click({
            param($sender,$eventArgs)
            $parent = $sender
            while ($parent -and -not ($parent.Tag -and $parent.Tag.PSObject.Properties["id"])) { $parent = $parent.Parent }
            if ($parent) { Open-Task $parent.Tag }
        })
    }
    return $card
}

function Render-Cards {
    $script:CardFlow.SuspendLayout()
    $script:CardFlow.Controls.Clear()
    foreach ($key in $filterButtons.Keys) {
        $filterButtons[$key].BackColor = if ($key -eq $script:SelectedFilter) { $C.Accent } else { $C.Surface2 }
    }
    $query = if ($searchBox.Text -eq "작업 검색...") { "" } else { $searchBox.Text.Trim().ToLowerInvariant() }
    $selectedService = [string]$serviceBox.SelectedItem
    $selectedProject = [string]$projectBox.SelectedItem
    $filtered = @($script:Tasks | Where-Object {
        $statusMatch = switch ($script:SelectedFilter) {
            "승인" { $_.approvalRequired }
            "실행" { $_.status -eq "running" }
            "완료" { $_.status -eq "completed" }
            "오류" { $_.status -eq "failed" -or $_.stale }
            default { $true }
        }
        $serviceMatch = (-not $selectedService -or $selectedService -eq "모든 AI" -or $_.service -eq $selectedService)
        $projectMatch = (-not $selectedProject -or $selectedProject -eq "모든 프로젝트" -or $_.project -eq $selectedProject)
        $queryMatch = (-not $query -or "$($_.service) $($_.project) $($_.title) $($_.result)".ToLowerInvariant().Contains($query))
        $statusMatch -and $serviceMatch -and $projectMatch -and $queryMatch
    })
    if ($filtered.Count -eq 0) {
        $empty = Make-Label "표시할 작업이 없습니다." 10 "Regular" $C.Muted
        $empty.Margin = [Windows.Forms.Padding]::new(18,30,0,0)
        $script:CardFlow.Controls.Add($empty)
    } else {
        foreach ($task in $filtered) { $script:CardFlow.Controls.Add((New-TaskCard $task)) }
    }
    $script:CardFlow.ResumeLayout()
}

function Should-Notify($Task,[string]$State) {
    if (-not $script:Settings.notificationsEnabled -or (Is-Quiet)) { return $false }
    if (@($script:Settings.notifyServices).Count -gt 0 -and @($script:Settings.notifyServices) -notcontains $Task.service) { return $false }
    switch ($State) {
        "completed" { [bool]$script:Settings.notifyCompleted }
        "failed" { [bool]$script:Settings.notifyFailed }
        "waiting" { [bool]$script:Settings.notifyWaiting }
        "stale" { [bool]$script:Settings.notifyStale }
        default { $false }
    }
}

function Notify-Task($Task,[string]$State) {
    $label = if ($State -eq "stale") { "장시간 정체" } else { Status-Text $State }
    $script:Unread++
    Add-History "$($Task.service) · $($Task.title) · $label · $($Task.result)" $State
    $old = $script:Tray.Icon
    $script:Tray.Icon = Make-Icon $script:Unread
    if ($old) { $old.Dispose() }
    if (Should-Notify $Task $State) {
        $script:Tray.BalloonTipTitle = "$($Task.service) · $label"
        $script:Tray.BalloonTipText = "$($Task.title)`n$($Task.result)"
        $script:Tray.BalloonTipIcon = if ($State -eq "failed") { "Error" } elseif ($State -in @("waiting","stale")) { "Warning" } else { "Info" }
        $script:Tray.ShowBalloonTip([Math]::Max(1000,[int]$script:Settings.notificationDurationSeconds*1000))
        if ($script:Settings.soundEnabled) { [Media.SystemSounds]::Asterisk.Play() }
    }
}

function Update-TokenSummary {
    $token = $script:TokenInfo
    if (-not $token) {
        $script:PopupTokenSummary.Text = "토큰 · 사용량 정보 대기 중"
        $script:PopupTokenSummary.ForeColor = $C.Muted
        return
    }
    $limit = [int][Math]::Min(100, [Math]::Max(0, $token.primaryPercent))
    $recent = if ($token.lastTokens -gt 0) { " · 최근 +$(Compact-Number $token.lastTokens)" } else { "" }
    $script:PopupTokenSummary.Text = "토큰 · 누적 $(Compact-Number $token.totalTokens) · 한도 $limit%$recent"
    $script:PopupTokenSummary.ForeColor = if ($limit -ge 90) { $C.Red } elseif ($limit -ge 70) { $C.Amber } else { $C.Green }
}

function Refresh-All([bool]$Detect = $true) {
    $tasks = Read-Tasks
    $script:TokenInfo = Read-CodexTokenInfo
    if ($Detect) {
        foreach ($task in $tasks) {
            $state = if ($task.stale) { "stale" } else { $task.status }
            if ($script:KnownStates.ContainsKey($task.id) -and $script:KnownStates[$task.id] -ne $state -and $state -in @("waiting","completed","failed","stale")) {
                Notify-Task $task $state
            }
            $script:KnownStates[$task.id] = $state
        }
    } else {
        foreach ($task in $tasks) { $script:KnownStates[$task.id] = if($task.stale){"stale"}else{$task.status} }
    }
    $script:Tasks = $tasks
    $currentService = [string]$serviceBox.SelectedItem
    $currentProject = [string]$projectBox.SelectedItem
    $serviceBox.Items.Clear()
    $serviceBox.Items.Add("모든 AI") | Out-Null
    foreach ($name in @($tasks | Select-Object -ExpandProperty service -Unique | Sort-Object)) { $serviceBox.Items.Add($name) | Out-Null }
    $serviceIndex = $serviceBox.Items.IndexOf($currentService)
    $serviceBox.SelectedIndex = if ($serviceIndex -ge 0) { $serviceIndex } else { 0 }
    $projectBox.Items.Clear()
    $projectBox.Items.Add("모든 프로젝트") | Out-Null
    foreach ($name in @($tasks | Select-Object -ExpandProperty project -Unique | Sort-Object)) { $projectBox.Items.Add($name) | Out-Null }
    $projectIndex = $projectBox.Items.IndexOf($currentProject)
    $projectBox.SelectedIndex = if ($projectIndex -ge 0) { $projectIndex } else { 0 }
    $running = @($tasks | Where-Object status -eq "running").Count
    $approval = @($tasks | Where-Object approvalRequired).Count
    $complete = @($tasks | Where-Object status -eq "completed").Count
    $errors = @($tasks | Where-Object { $_.status -eq "failed" -or $_.stale }).Count
    $script:WidgetStatus.Text = if ($approval -gt 0) { "AI · 승인 $approval" } elseif ($errors -gt 0) { "AI · 오류 $errors" } elseif ($running -gt 0) { "AI · 실행 $running" } else { "AI · 대기" }
    $script:WidgetBadge.Text = if ($script:Unread -gt 0) { [string][Math]::Min(9,$script:Unread) } else { "" }
    $widgetAccent.BackColor = if ($approval -gt 0) { $C.Amber } elseif ($errors -gt 0) { $C.Red } elseif ($running -gt 0) { $C.Blue } else { $C.Green }
    Update-TokenSummary
    $script:PopupSummary.Text = "전체 $($tasks.Count)  ·  실행 $running  ·  승인 $approval  ·  완료 $complete  ·  오류 $errors"
    $script:Tray.Text = "AI 작업 · 실행 $running · 승인 $approval · 토큰 $(if($script:TokenInfo){[int]$script:TokenInfo.primaryPercent}else{0})%"
    if ($script:PanelOpen) { Render-Cards }
}

function Show-Popup {
    Position-Windows
    Refresh-All $true
    $script:Unread = 0
    $old = $script:Tray.Icon
    $script:Tray.Icon = Make-Icon 0
    if ($old) { $old.Dispose() }
    $script:PanelOpen = $true
    Render-Cards
    $script:Popup.Show()
    $script:Popup.Activate()
}

function Hide-Popup {
    $script:PanelOpen = $false
    $script:Popup.Hide()
}

function Toggle-Popup {
    if ($script:PanelOpen) { Hide-Popup } else { Show-Popup }
}

function Show-HistoryWindow {
    $form = [Windows.Forms.Form]::new()
    $form.Text = "AI 작업 알림 기록"
    $form.Size = [Drawing.Size]::new(680,500)
    $form.StartPosition = "CenterScreen"
    $form.BackColor = $C.Background
    $form.ForeColor = $C.Text
    $list = [Windows.Forms.ListBox]::new()
    $list.Dock = "Fill"; $list.BackColor = $C.Surface; $list.ForeColor = $C.Text
    $list.BorderStyle = "None"; $list.Font = [Drawing.Font]::new("Segoe UI",10)
    foreach ($item in @(Read-History)) {
        $time = try { ([datetime]$item.time).ToString("MM-dd HH:mm") } catch { "" }
        $list.Items.Add("$time  $($item.message)") | Out-Null
    }
    $form.Controls.Add($list)
    $form.ShowDialog() | Out-Null
}

function Set-AutoStart([bool]$Enabled) {
    $path = Join-Path ([Environment]::GetFolderPath("Startup")) "AI 작업 센터.lnk"
    if ($Enabled) {
        $shell = New-Object -ComObject WScript.Shell
        $link = $shell.CreateShortcut($path)
        $link.TargetPath = (Get-Command powershell.exe).Source
        $link.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$($MyInvocation.ScriptName)`" -StartMinimized"
        $link.WorkingDirectory = $script:Root
        $link.IconLocation = "$env:SystemRoot\System32\shell32.dll,44"
        $link.Save()
    } elseif (Test-Path $path) { Remove-Item $path -Force }
}

function Show-SettingsWindow {
    $form = [Windows.Forms.Form]::new()
    $form.Text = "AI 작업 관리 설정"
    $form.Size = [Drawing.Size]::new(460,440)
    $form.StartPosition = "CenterScreen"
    $form.BackColor = $C.Background
    $form.ForeColor = $C.Text
    $form.Font = [Drawing.Font]::new("Segoe UI",10)
    $labels = @(
        @("Windows 알림 사용","notificationsEnabled"),
        @("알림 소리 사용","soundEnabled"),
        @("완료 알림","notifyCompleted"),
        @("실패 알림","notifyFailed"),
        @("승인 필요 알림","notifyWaiting"),
        @("장시간 정체 알림","notifyStale"),
        @("방해 금지 시간 사용","quietHoursEnabled"),
        @("Windows 로그인 시 자동 실행","autoStart")
    )
    $boxes = @{}
    $y = 24
    foreach ($pair in $labels) {
        $box = [Windows.Forms.CheckBox]::new()
        $box.Text = $pair[0]; $box.AutoSize = $true; $box.Location = [Drawing.Point]::new(24,$y)
        $box.Checked = [bool]$script:Settings.($pair[1]); $box.ForeColor = $C.Text
        $boxes[$pair[1]] = $box; $form.Controls.Add($box); $y += 36
    }
    $serviceTitle = Make-Label "AI별 알림" 10 "Bold" $C.Text
    $serviceTitle.Location = [Drawing.Point]::new(255,24)
    $form.Controls.Add($serviceTitle)
    $serviceBoxes = @{}
    $serviceY = 58
    foreach ($service in @("ChatGPT","Codex","Claude","Gemini")) {
        $box = [Windows.Forms.CheckBox]::new()
        $box.Text = $service
        $box.AutoSize = $true
        $box.Location = [Drawing.Point]::new(258,$serviceY)
        $box.Checked = @($script:Settings.notifyServices) -contains $service
        $box.ForeColor = $C.Text
        $serviceBoxes[$service] = $box
        $form.Controls.Add($box)
        $serviceY += 34
    }
    $save = Make-Button "저장" $C.Accent 100
    $save.Location = [Drawing.Point]::new(24,330)
    $save.Add_Click({
        foreach ($key in $boxes.Keys) { $script:Settings.$key = $boxes[$key].Checked }
        $script:Settings.notifyServices = @($serviceBoxes.Keys | Where-Object { $serviceBoxes[$_].Checked })
        Save-Json $script:SettingsPath $script:Settings
        Set-AutoStart ([bool]$script:Settings.autoStart)
        $form.Close()
    })
    $open = Make-Button "연동 폴더 열기" $C.Surface2 130
    $open.Location = [Drawing.Point]::new(134,330)
    $open.Add_Click({ Start-Process explorer.exe -ArgumentList "`"$script:AdapterRoot`"" })
    $form.Controls.Add($save); $form.Controls.Add($open)
    $form.ShowDialog() | Out-Null
}

foreach ($control in @($script:Widget,$script:WidgetStatus,$script:WidgetBadge,$widgetChevron,$widgetAccent)) {
    $control.Cursor = [Windows.Forms.Cursors]::Hand
    $control.Add_Click({ Toggle-Popup })
}
$closeButton.Add_Click({ Hide-Popup })
$refreshButton.Add_Click({ Refresh-All $true })
$historyButton.Add_Click({ Show-HistoryWindow })
$settingsButton.Add_Click({ Show-SettingsWindow })
$script:Popup.Add_Deactivate({
    Start-Sleep -Milliseconds 80
    if (-not $ShowPanel -and -not $script:Popup.ContainsFocus) { Hide-Popup }
})
$script:Widget.Add_Shown({ Round-Window $script:Widget 14 })
$script:Popup.Add_Shown({ Round-Window $script:Popup 22 })

$menu = [Windows.Forms.ContextMenuStrip]::new()
$menu.BackColor = $C.Surface; $menu.ForeColor = $C.Text
$openMenu = $menu.Items.Add("작업 패널 열기")
$refreshMenu = $menu.Items.Add("새로고침")
$folderMenu = $menu.Items.Add("연동 폴더 열기")
$menu.Items.Add("-") | Out-Null
$exitMenu = $menu.Items.Add("종료")
$openMenu.Add_Click({ Show-Popup })
$refreshMenu.Add_Click({ Refresh-All $true })
$folderMenu.Add_Click({ Start-Process explorer.exe -ArgumentList "`"$script:AdapterRoot`"" })
$exitMenu.Add_Click({ $script:Closing=$true; $script:Tray.Visible=$false; $script:Widget.Close(); $script:Popup.Close() })
$script:Tray.ContextMenuStrip = $menu
$script:Tray.Add_DoubleClick({ Toggle-Popup })
$script:Tray.Add_BalloonTipClicked({ Show-Popup })

$timer = [Windows.Forms.Timer]::new()
$timer.Interval = [Math]::Max(1000,[int]$script:Settings.refreshSeconds*1000)
$timer.Add_Tick({
    Refresh-All $true
    Position-Windows
    Keep-On-Top $script:Widget
    if ($script:PanelOpen) { Keep-On-Top $script:Popup }
})
$timer.Start()

Position-Windows
Refresh-All $false
Set-AutoStart ([bool]$script:Settings.autoStart)
if ($SelfTest) {
    $approvalTask = $script:Tasks | Where-Object approvalRequired | Select-Object -First 1
    if (-not $approvalTask) { throw "승인 테스트 작업이 없습니다." }
    Invoke-Approval $approvalTask $true
    Write-Output "SELF_TEST_OK:$($approvalTask.id)"
    exit 0
}
$script:Widget.Show()
if ($ShowPanel) { Show-Popup }
Keep-On-Top $script:Widget
if ($ShowPanel) { Keep-On-Top $script:Popup }

[Windows.Forms.Application]::Run()

$timer.Stop()
$script:Tray.Visible = $false
$script:Tray.Dispose()
