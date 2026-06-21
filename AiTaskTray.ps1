param(
    [switch]$StartMinimized,
    [switch]$DemoMode
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

[System.Windows.Forms.Application]::EnableVisualStyles()

$script:AppRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:DataRoot = Join-Path $script:AppRoot "data"
$script:AdapterRoot = Join-Path $script:DataRoot "adapters"
$script:SettingsPath = Join-Path $script:DataRoot "settings.json"
$script:HistoryPath = Join-Path $script:DataRoot "history.json"
$script:KnownStates = @{}
$script:Tasks = @()
$script:UnreadCount = 0
$script:ClosingForReal = $false

New-Item -ItemType Directory -Force -Path $script:AdapterRoot | Out-Null

function Get-DefaultSettings {
    return [ordered]@{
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
    }
}

function Save-JsonFile([string]$Path, $Value) {
    $json = $Value | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($Path, $json, [System.Text.UTF8Encoding]::new($false))
}

function Load-Settings {
    if (-not (Test-Path -LiteralPath $script:SettingsPath)) {
        $defaults = Get-DefaultSettings
        Save-JsonFile $script:SettingsPath $defaults
        return [pscustomobject]$defaults
    }

    try {
        $loaded = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $defaults = Get-DefaultSettings
        foreach ($key in $defaults.Keys) {
            if ($null -eq $loaded.PSObject.Properties[$key]) {
                $loaded | Add-Member -NotePropertyName $key -NotePropertyValue $defaults[$key]
            }
        }
        return $loaded
    } catch {
        $defaults = Get-DefaultSettings
        Save-JsonFile $script:SettingsPath $defaults
        return [pscustomobject]$defaults
    }
}

$script:Settings = Load-Settings

function Initialize-SampleAdapters {
    $codexPath = Join-Path $script:AdapterRoot "codex.json"
    $chatGptPath = Join-Path $script:AdapterRoot "chatgpt.json"

    if (-not (Test-Path -LiteralPath $codexPath)) {
        Save-JsonFile $codexPath @(
            [ordered]@{
                id = "codex-dashboard"
                service = "Codex"
                title = "AI 통합 대시보드 구현"
                status = "running"
                progress = 68
                startedAt = (Get-Date).AddMinutes(-18).ToString("o")
                updatedAt = (Get-Date).ToString("o")
                result = "트레이 앱과 어댑터를 구현하고 있습니다."
                url = "https://chatgpt.com/codex"
            }
        )
    }

    if (-not (Test-Path -LiteralPath $chatGptPath)) {
        Save-JsonFile $chatGptPath @(
            [ordered]@{
                id = "chatgpt-research"
                service = "ChatGPT"
                title = "자료 조사 및 요약"
                status = "waiting"
                progress = 45
                startedAt = (Get-Date).AddMinutes(-31).ToString("o")
                updatedAt = (Get-Date).AddMinutes(-2).ToString("o")
                result = "다음 조사 범위에 대한 사용자 확인이 필요합니다."
                url = "https://chatgpt.com/"
            }
        )
    }
}

Initialize-SampleAdapters

function Normalize-Task($Task, [string]$SourceFile) {
    $now = Get-Date
    $started = $now
    $updated = $now
    [datetime]::TryParse([string]$Task.startedAt, [ref]$started) | Out-Null
    [datetime]::TryParse([string]$Task.updatedAt, [ref]$updated) | Out-Null

    $status = ([string]$Task.status).ToLowerInvariant()
    if ($status -notin @("running", "waiting", "completed", "failed")) {
        $status = "waiting"
    }

    $progress = 0
    [int]::TryParse([string]$Task.progress, [ref]$progress) | Out-Null
    $progress = [Math]::Max(0, [Math]::Min(100, $progress))

    return [pscustomobject]@{
        id = if ($Task.id) { [string]$Task.id } else { [guid]::NewGuid().ToString() }
        service = if ($Task.service) { [string]$Task.service } else { "기타 AI" }
        title = if ($Task.title) { [string]$Task.title } else { "이름 없는 작업" }
        status = $status
        progress = $progress
        startedAt = $started
        updatedAt = $updated
        result = [string]$Task.result
        url = [string]$Task.url
        sourceFile = $SourceFile
        isStale = ($status -eq "running" -and ($now - $updated).TotalMinutes -ge [double]$script:Settings.staleMinutes)
    }
}

function Read-AllTasks {
    $items = [System.Collections.Generic.List[object]]::new()
    foreach ($file in Get-ChildItem -LiteralPath $script:AdapterRoot -Filter "*.json" -File -ErrorAction SilentlyContinue) {
        try {
            $content = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($task in @($content)) {
                $normalized = Normalize-Task $task $file.FullName
                if (@($script:Settings.enabledServices) -contains $normalized.service -or
                    @($script:Settings.enabledServices).Count -eq 0) {
                    $items.Add($normalized)
                }
            }
        } catch {
            Write-Warning "어댑터 파일을 읽지 못했습니다: $($file.FullName)"
        }
    }
    return @($items | Sort-Object @{ Expression = {
        switch ($_.status) { "failed" { 0 }; "waiting" { 1 }; "running" { 2 }; default { 3 } }
    } }, updatedAt -Descending)
}

function Get-StatusText([string]$Status, [bool]$IsStale = $false) {
    if ($IsStale) { return "정체" }
    switch ($Status) {
        "running" { "실행 중" }
        "waiting" { "입력 대기" }
        "completed" { "완료" }
        "failed" { "실패" }
        default { "알 수 없음" }
    }
}

function Get-StatusColor([string]$Status, [bool]$IsStale = $false) {
    if ($IsStale) { return [System.Drawing.Color]::FromArgb(255, 159, 67) }
    switch ($Status) {
        "running" { [System.Drawing.Color]::FromArgb(59, 130, 246) }
        "waiting" { [System.Drawing.Color]::FromArgb(245, 158, 11) }
        "completed" { [System.Drawing.Color]::FromArgb(34, 197, 94) }
        "failed" { [System.Drawing.Color]::FromArgb(239, 68, 68) }
        default { [System.Drawing.Color]::FromArgb(148, 163, 184) }
    }
}

function Get-ElapsedText([datetime]$StartedAt) {
    $span = (Get-Date) - $StartedAt
    if ($span.TotalDays -ge 1) { return "{0}일 {1}시간" -f [int]$span.TotalDays, $span.Hours }
    if ($span.TotalHours -ge 1) { return "{0}시간 {1}분" -f [int]$span.TotalHours, $span.Minutes }
    return "{0}분" -f [Math]::Max(0, [int]$span.TotalMinutes)
}

function Test-QuietHours {
    if (-not $script:Settings.quietHoursEnabled) { return $false }
    try {
        $now = (Get-Date).TimeOfDay
        $start = [timespan]::Parse($script:Settings.quietStart)
        $end = [timespan]::Parse($script:Settings.quietEnd)
        if ($start -le $end) { return ($now -ge $start -and $now -lt $end) }
        return ($now -ge $start -or $now -lt $end)
    } catch {
        return $false
    }
}

function New-TrayIcon([int]$Unread) {
    $bitmap = [System.Drawing.Bitmap]::new(32, 32)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $graphics.Clear([System.Drawing.Color]::Transparent)
    $graphics.FillEllipse([System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(99, 102, 241)), 2, 2, 28, 28)
    $font = [System.Drawing.Font]::new("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
    $format = [System.Drawing.StringFormat]::new()
    $format.Alignment = [System.Drawing.StringAlignment]::Center
    $format.LineAlignment = [System.Drawing.StringAlignment]::Center
    $text = if ($Unread -gt 0) { [string][Math]::Min(9, $Unread) } else { "AI" }
    $graphics.DrawString($text, $font, [System.Drawing.Brushes]::White, [System.Drawing.RectangleF]::new(1, 1, 30, 30), $format)
    $iconHandle = $bitmap.GetHicon()
    $icon = [System.Drawing.Icon]::FromHandle($iconHandle).Clone()
    $graphics.Dispose()
    $bitmap.Dispose()
    $font.Dispose()
    return $icon
}

$script:BackColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
$script:PanelColor = [System.Drawing.Color]::FromArgb(30, 41, 59)
$script:PanelAltColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
$script:TextColor = [System.Drawing.Color]::FromArgb(241, 245, 249)
$script:MutedColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
$script:AccentColor = [System.Drawing.Color]::FromArgb(99, 102, 241)

$script:TrayIcon = [System.Windows.Forms.NotifyIcon]::new()
$script:TrayIcon.Icon = New-TrayIcon 0
$script:TrayIcon.Text = "AI 작업 센터"
$script:TrayIcon.Visible = $true

$script:Menu = [System.Windows.Forms.ContextMenuStrip]::new()
$script:Menu.BackColor = $script:PanelColor
$script:Menu.ForeColor = $script:TextColor
$showItem = $script:Menu.Items.Add("대시보드 열기")
$refreshItem = $script:Menu.Items.Add("지금 새로고침")
$dataItem = $script:Menu.Items.Add("어댑터 폴더 열기")
$script:Menu.Items.Add("-") | Out-Null
$exitItem = $script:Menu.Items.Add("종료")
$script:TrayIcon.ContextMenuStrip = $script:Menu

$script:Form = [System.Windows.Forms.Form]::new()
$script:Form.Text = "AI 작업 센터"
$script:Form.Size = [System.Drawing.Size]::new(1040, 720)
$script:Form.MinimumSize = [System.Drawing.Size]::new(820, 560)
$script:Form.StartPosition = "CenterScreen"
$script:Form.BackColor = $script:BackColor
$script:Form.ForeColor = $script:TextColor
$script:Form.Font = [System.Drawing.Font]::new("Segoe UI", 10)
$script:Form.Icon = New-TrayIcon 0

$header = [System.Windows.Forms.Panel]::new()
$header.Dock = "Top"
$header.Height = 82
$header.BackColor = $script:PanelColor
$script:Form.Controls.Add($header)

$title = [System.Windows.Forms.Label]::new()
$title.Text = "AI 작업 센터"
$title.Font = [System.Drawing.Font]::new("Segoe UI", 20, [System.Drawing.FontStyle]::Bold)
$title.AutoSize = $true
$title.Location = [System.Drawing.Point]::new(22, 14)
$header.Controls.Add($title)

$subtitle = [System.Windows.Forms.Label]::new()
$subtitle.Text = "여러 AI의 진행 상황을 한눈에 확인하세요"
$subtitle.ForeColor = $script:MutedColor
$subtitle.AutoSize = $true
$subtitle.Location = [System.Drawing.Point]::new(25, 51)
$header.Controls.Add($subtitle)

$refreshButton = [System.Windows.Forms.Button]::new()
$refreshButton.Text = "새로고침"
$refreshButton.Size = [System.Drawing.Size]::new(96, 36)
$refreshButton.Anchor = "Top,Right"
$refreshButton.Location = [System.Drawing.Point]::new(910, 22)
$refreshButton.FlatStyle = "Flat"
$refreshButton.BackColor = $script:AccentColor
$refreshButton.ForeColor = [System.Drawing.Color]::White
$refreshButton.FlatAppearance.BorderSize = 0
$header.Controls.Add($refreshButton)

$tabControl = [System.Windows.Forms.TabControl]::new()
$tabControl.Dock = "Fill"
$tabControl.Padding = [System.Drawing.Point]::new(16, 7)
$tabControl.Appearance = "Normal"
$script:Form.Controls.Add($tabControl)
$tabControl.BringToFront()

$dashboardTab = [System.Windows.Forms.TabPage]::new("대시보드")
$notificationsTab = [System.Windows.Forms.TabPage]::new("알림 센터")
$settingsTab = [System.Windows.Forms.TabPage]::new("설정")
foreach ($tab in @($dashboardTab, $notificationsTab, $settingsTab)) {
    $tab.BackColor = $script:BackColor
    $tab.ForeColor = $script:TextColor
    $tabControl.TabPages.Add($tab)
}

$summaryPanel = [System.Windows.Forms.FlowLayoutPanel]::new()
$summaryPanel.Dock = "Top"
$summaryPanel.Height = 100
$summaryPanel.Padding = [System.Windows.Forms.Padding]::new(12)
$summaryPanel.WrapContents = $false
$dashboardTab.Controls.Add($summaryPanel)

$script:SummaryLabels = @{}
foreach ($summary in @(
    @{ Key = "total"; Label = "전체"; Color = $script:AccentColor },
    @{ Key = "running"; Label = "실행 중"; Color = (Get-StatusColor "running") },
    @{ Key = "waiting"; Label = "입력 대기"; Color = (Get-StatusColor "waiting") },
    @{ Key = "completed"; Label = "완료"; Color = (Get-StatusColor "completed") },
    @{ Key = "failed"; Label = "실패"; Color = (Get-StatusColor "failed") }
)) {
    $panel = [System.Windows.Forms.Panel]::new()
    $panel.Size = [System.Drawing.Size]::new(165, 72)
    $panel.Margin = [System.Windows.Forms.Padding]::new(7)
    $panel.BackColor = $script:PanelColor
    $summaryPanel.Controls.Add($panel)

    $number = [System.Windows.Forms.Label]::new()
    $number.Text = "0"
    $number.Font = [System.Drawing.Font]::new("Segoe UI", 20, [System.Drawing.FontStyle]::Bold)
    $number.ForeColor = $summary.Color
    $number.AutoSize = $true
    $number.Location = [System.Drawing.Point]::new(14, 7)
    $panel.Controls.Add($number)
    $script:SummaryLabels[$summary.Key] = $number

    $label = [System.Windows.Forms.Label]::new()
    $label.Text = $summary.Label
    $label.ForeColor = $script:MutedColor
    $label.AutoSize = $true
    $label.Location = [System.Drawing.Point]::new(16, 45)
    $panel.Controls.Add($label)
}

$filterPanel = [System.Windows.Forms.Panel]::new()
$filterPanel.Dock = "Top"
$filterPanel.Height = 50
$filterPanel.BackColor = $script:BackColor
$dashboardTab.Controls.Add($filterPanel)
$filterPanel.BringToFront()

$searchBox = [System.Windows.Forms.TextBox]::new()
$searchBox.Size = [System.Drawing.Size]::new(300, 32)
$searchBox.Location = [System.Drawing.Point]::new(18, 8)
$searchBox.BackColor = $script:PanelColor
$searchBox.ForeColor = $script:TextColor
$searchBox.BorderStyle = "FixedSingle"
$filterPanel.Controls.Add($searchBox)

$serviceFilter = [System.Windows.Forms.ComboBox]::new()
$serviceFilter.DropDownStyle = "DropDownList"
$serviceFilter.Size = [System.Drawing.Size]::new(160, 32)
$serviceFilter.Location = [System.Drawing.Point]::new(330, 8)
$serviceFilter.BackColor = $script:PanelColor
$serviceFilter.ForeColor = $script:TextColor
$serviceFilter.Items.Add("모든 AI") | Out-Null
$serviceFilter.SelectedIndex = 0
$filterPanel.Controls.Add($serviceFilter)

$statusFilter = [System.Windows.Forms.ComboBox]::new()
$statusFilter.DropDownStyle = "DropDownList"
$statusFilter.Size = [System.Drawing.Size]::new(160, 32)
$statusFilter.Location = [System.Drawing.Point]::new(500, 8)
$statusFilter.BackColor = $script:PanelColor
$statusFilter.ForeColor = $script:TextColor
@("모든 상태", "실행 중", "입력 대기", "완료", "실패", "정체") | ForEach-Object { $statusFilter.Items.Add($_) | Out-Null }
$statusFilter.SelectedIndex = 0
$filterPanel.Controls.Add($statusFilter)

$script:TaskGrid = [System.Windows.Forms.DataGridView]::new()
$script:TaskGrid.Dock = "Fill"
$script:TaskGrid.BackgroundColor = $script:BackColor
$script:TaskGrid.BorderStyle = "None"
$script:TaskGrid.AllowUserToAddRows = $false
$script:TaskGrid.AllowUserToDeleteRows = $false
$script:TaskGrid.AllowUserToResizeRows = $false
$script:TaskGrid.ReadOnly = $true
$script:TaskGrid.MultiSelect = $false
$script:TaskGrid.SelectionMode = "FullRowSelect"
$script:TaskGrid.RowHeadersVisible = $false
$script:TaskGrid.AutoSizeColumnsMode = "Fill"
$script:TaskGrid.ColumnHeadersHeight = 38
$script:TaskGrid.RowTemplate.Height = 45
$script:TaskGrid.EnableHeadersVisualStyles = $false
$script:TaskGrid.ColumnHeadersDefaultCellStyle.BackColor = $script:PanelAltColor
$script:TaskGrid.ColumnHeadersDefaultCellStyle.ForeColor = $script:TextColor
$script:TaskGrid.ColumnHeadersDefaultCellStyle.SelectionBackColor = $script:PanelAltColor
$script:TaskGrid.DefaultCellStyle.BackColor = $script:PanelColor
$script:TaskGrid.DefaultCellStyle.ForeColor = $script:TextColor
$script:TaskGrid.DefaultCellStyle.SelectionBackColor = [System.Drawing.Color]::FromArgb(55, 65, 110)
$script:TaskGrid.DefaultCellStyle.SelectionForeColor = [System.Drawing.Color]::White
$script:TaskGrid.AlternatingRowsDefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(36, 48, 68)
$script:TaskGrid.Columns.Add("Service", "AI") | Out-Null
$script:TaskGrid.Columns.Add("Title", "작업") | Out-Null
$script:TaskGrid.Columns.Add("Status", "상태") | Out-Null
$script:TaskGrid.Columns.Add("Progress", "진행률") | Out-Null
$script:TaskGrid.Columns.Add("Elapsed", "경과 시간") | Out-Null
$script:TaskGrid.Columns.Add("Updated", "마지막 업데이트") | Out-Null
$script:TaskGrid.Columns.Add("Result", "최근 결과") | Out-Null
$script:TaskGrid.Columns["Service"].FillWeight = 70
$script:TaskGrid.Columns["Title"].FillWeight = 145
$script:TaskGrid.Columns["Status"].FillWeight = 72
$script:TaskGrid.Columns["Progress"].FillWeight = 60
$script:TaskGrid.Columns["Elapsed"].FillWeight = 75
$script:TaskGrid.Columns["Updated"].FillWeight = 105
$script:TaskGrid.Columns["Result"].FillWeight = 180
$dashboardTab.Controls.Add($script:TaskGrid)
$script:TaskGrid.BringToFront()

$notificationInfo = [System.Windows.Forms.Label]::new()
$notificationInfo.Text = "완료, 실패, 입력 대기, 정체 알림 기록"
$notificationInfo.ForeColor = $script:MutedColor
$notificationInfo.AutoSize = $true
$notificationInfo.Location = [System.Drawing.Point]::new(18, 18)
$notificationsTab.Controls.Add($notificationInfo)

$script:HistoryList = [System.Windows.Forms.ListBox]::new()
$script:HistoryList.Location = [System.Drawing.Point]::new(18, 50)
$script:HistoryList.Anchor = "Top,Bottom,Left,Right"
$script:HistoryList.Size = [System.Drawing.Size]::new(975, 540)
$script:HistoryList.BackColor = $script:PanelColor
$script:HistoryList.ForeColor = $script:TextColor
$script:HistoryList.BorderStyle = "None"
$script:HistoryList.Font = [System.Drawing.Font]::new("Segoe UI", 10)
$notificationsTab.Controls.Add($script:HistoryList)

$settingsTitle = [System.Windows.Forms.Label]::new()
$settingsTitle.Text = "알림 및 실행 설정"
$settingsTitle.Font = [System.Drawing.Font]::new("Segoe UI", 16, [System.Drawing.FontStyle]::Bold)
$settingsTitle.AutoSize = $true
$settingsTitle.Location = [System.Drawing.Point]::new(24, 22)
$settingsTab.Controls.Add($settingsTitle)

function Add-CheckBox([string]$Text, [int]$Y, [bool]$Checked) {
    $box = [System.Windows.Forms.CheckBox]::new()
    $box.Text = $Text
    $box.Checked = $Checked
    $box.AutoSize = $true
    $box.Location = [System.Drawing.Point]::new(28, $Y)
    $box.ForeColor = $script:TextColor
    $settingsTab.Controls.Add($box)
    return $box
}

$notifyCheck = Add-CheckBox "Windows 알림 사용" 75 $script:Settings.notificationsEnabled
$soundCheck = Add-CheckBox "알림 소리 사용" 110 $script:Settings.soundEnabled
$completedCheck = Add-CheckBox "완료 알림" 160 $script:Settings.notifyCompleted
$failedCheck = Add-CheckBox "실패 알림" 195 $script:Settings.notifyFailed
$waitingCheck = Add-CheckBox "사용자 입력 대기 알림" 230 $script:Settings.notifyWaiting
$staleCheck = Add-CheckBox "장시간 정체 알림" 265 $script:Settings.notifyStale
$quietCheck = Add-CheckBox "방해 금지 시간 사용" 315 $script:Settings.quietHoursEnabled
$autoStartCheck = Add-CheckBox "Windows 로그인 시 자동 실행" 405 $script:Settings.autoStart

$quietLabel = [System.Windows.Forms.Label]::new()
$quietLabel.Text = "방해 금지 시간"
$quietLabel.AutoSize = $true
$quietLabel.Location = [System.Drawing.Point]::new(50, 352)
$settingsTab.Controls.Add($quietLabel)

$quietStartBox = [System.Windows.Forms.TextBox]::new()
$quietStartBox.Text = $script:Settings.quietStart
$quietStartBox.Location = [System.Drawing.Point]::new(160, 348)
$quietStartBox.Size = [System.Drawing.Size]::new(75, 30)
$quietStartBox.BackColor = $script:PanelColor
$quietStartBox.ForeColor = $script:TextColor
$settingsTab.Controls.Add($quietStartBox)

$quietDash = [System.Windows.Forms.Label]::new()
$quietDash.Text = "—"
$quietDash.AutoSize = $true
$quietDash.Location = [System.Drawing.Point]::new(244, 352)
$settingsTab.Controls.Add($quietDash)

$quietEndBox = [System.Windows.Forms.TextBox]::new()
$quietEndBox.Text = $script:Settings.quietEnd
$quietEndBox.Location = [System.Drawing.Point]::new(270, 348)
$quietEndBox.Size = [System.Drawing.Size]::new(75, 30)
$quietEndBox.BackColor = $script:PanelColor
$quietEndBox.ForeColor = $script:TextColor
$settingsTab.Controls.Add($quietEndBox)

$openAdaptersButton = [System.Windows.Forms.Button]::new()
$openAdaptersButton.Text = "어댑터 폴더 열기"
$openAdaptersButton.Location = [System.Drawing.Point]::new(28, 460)
$openAdaptersButton.Size = [System.Drawing.Size]::new(145, 38)
$openAdaptersButton.FlatStyle = "Flat"
$openAdaptersButton.BackColor = $script:PanelAltColor
$openAdaptersButton.ForeColor = $script:TextColor
$settingsTab.Controls.Add($openAdaptersButton)

$saveSettingsButton = [System.Windows.Forms.Button]::new()
$saveSettingsButton.Text = "설정 저장"
$saveSettingsButton.Location = [System.Drawing.Point]::new(185, 460)
$saveSettingsButton.Size = [System.Drawing.Size]::new(120, 38)
$saveSettingsButton.FlatStyle = "Flat"
$saveSettingsButton.BackColor = $script:AccentColor
$saveSettingsButton.ForeColor = [System.Drawing.Color]::White
$saveSettingsButton.FlatAppearance.BorderSize = 0
$settingsTab.Controls.Add($saveSettingsButton)

$privacyLabel = [System.Windows.Forms.Label]::new()
$privacyLabel.Text = "개인정보 보호: 이 앱은 어댑터 폴더의 로컬 JSON 파일만 읽으며 외부 서버로 데이터를 전송하지 않습니다."
$privacyLabel.AutoSize = $true
$privacyLabel.ForeColor = $script:MutedColor
$privacyLabel.Location = [System.Drawing.Point]::new(28, 525)
$settingsTab.Controls.Add($privacyLabel)

function Add-History([string]$Message) {
    $entry = "{0}  {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
    $script:HistoryList.Items.Insert(0, $entry)
    while ($script:HistoryList.Items.Count -gt 200) {
        $script:HistoryList.Items.RemoveAt($script:HistoryList.Items.Count - 1)
    }
    Save-JsonFile $script:HistoryPath @($script:HistoryList.Items)
}

function Load-History {
    if (-not (Test-Path -LiteralPath $script:HistoryPath)) { return }
    try {
        $entries = Get-Content -LiteralPath $script:HistoryPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($entry in @($entries)) { $script:HistoryList.Items.Add([string]$entry) | Out-Null }
    } catch {}
}

function Should-Notify($Task, [string]$EventStatus) {
    if (-not $script:Settings.notificationsEnabled -or (Test-QuietHours)) { return $false }
    switch ($EventStatus) {
        "completed" { return [bool]$script:Settings.notifyCompleted }
        "failed" { return [bool]$script:Settings.notifyFailed }
        "waiting" { return [bool]$script:Settings.notifyWaiting }
        "stale" { return [bool]$script:Settings.notifyStale }
        default { return $false }
    }
}

function Show-TaskNotification($Task, [string]$EventStatus) {
    $statusText = if ($EventStatus -eq "stale") { "장시간 정체" } else { Get-StatusText $EventStatus }
    $message = "$($Task.service) · $($Task.title)`n$statusText"
    if ($Task.result) { $message += ": $($Task.result)" }
    Add-History $message
    $script:UnreadCount++
    $oldIcon = $script:TrayIcon.Icon
    $script:TrayIcon.Icon = New-TrayIcon $script:UnreadCount
    if ($oldIcon) { $oldIcon.Dispose() }
    $script:TrayIcon.Text = "AI 작업 센터 - 미확인 $($script:UnreadCount)개"
    if (Should-Notify $Task $EventStatus) {
        $iconType = if ($EventStatus -eq "failed") {
            [System.Windows.Forms.ToolTipIcon]::Error
        } elseif ($EventStatus -eq "waiting" -or $EventStatus -eq "stale") {
            [System.Windows.Forms.ToolTipIcon]::Warning
        } else {
            [System.Windows.Forms.ToolTipIcon]::Info
        }
        $script:TrayIcon.BalloonTipTitle = "$($Task.service) 작업 $statusText"
        $script:TrayIcon.BalloonTipText = "$($Task.title)`n$($Task.result)"
        $script:TrayIcon.BalloonTipIcon = $iconType
        $script:TrayIcon.ShowBalloonTip(7000)
        if ($script:Settings.soundEnabled) { [System.Media.SystemSounds]::Asterisk.Play() }
    }
}

function Apply-TaskFilters {
    $query = $searchBox.Text.Trim().ToLowerInvariant()
    $service = [string]$serviceFilter.SelectedItem
    $status = [string]$statusFilter.SelectedItem
    foreach ($row in $script:TaskGrid.Rows) {
        $task = $row.Tag
        $visible = $true
        if ($query -and -not ("$($task.service) $($task.title) $($task.result)".ToLowerInvariant().Contains($query))) {
            $visible = $false
        }
        if ($service -and $service -ne "모든 AI" -and $task.service -ne $service) { $visible = $false }
        if ($status -and $status -ne "모든 상태" -and (Get-StatusText $task.status $task.isStale) -ne $status) { $visible = $false }
        $row.Visible = $visible
    }
}

function Refresh-Dashboard([bool]$DetectChanges = $true) {
    $tasks = Read-AllTasks

    if ($DetectChanges) {
        foreach ($task in $tasks) {
            $eventStatus = if ($task.isStale) { "stale" } else { $task.status }
            $stateKey = "$($task.id)|$eventStatus"
            $previous = $script:KnownStates[$task.id]
            if ($null -ne $previous -and $previous -ne $eventStatus -and $eventStatus -in @("completed", "failed", "waiting", "stale")) {
                Show-TaskNotification $task $eventStatus
            }
            $script:KnownStates[$task.id] = $eventStatus
        }
    } else {
        foreach ($task in $tasks) {
            $script:KnownStates[$task.id] = if ($task.isStale) { "stale" } else { $task.status }
        }
    }

    $script:Tasks = $tasks
    $script:TaskGrid.Rows.Clear()
    $services = @($tasks | Select-Object -ExpandProperty service -Unique | Sort-Object)
    $currentService = [string]$serviceFilter.SelectedItem
    $serviceFilter.Items.Clear()
    $serviceFilter.Items.Add("모든 AI") | Out-Null
    foreach ($serviceName in $services) { $serviceFilter.Items.Add($serviceName) | Out-Null }
    $serviceIndex = $serviceFilter.Items.IndexOf($currentService)
    $serviceFilter.SelectedIndex = if ($serviceIndex -ge 0) { $serviceIndex } else { 0 }

    foreach ($task in $tasks) {
        $rowIndex = $script:TaskGrid.Rows.Add(
            $task.service,
            $task.title,
            (Get-StatusText $task.status $task.isStale),
            "$($task.progress)%",
            (Get-ElapsedText $task.startedAt),
            $task.updatedAt.ToString("MM-dd HH:mm"),
            $task.result
        )
        $row = $script:TaskGrid.Rows[$rowIndex]
        $row.Tag = $task
        $row.Cells["Status"].Style.ForeColor = Get-StatusColor $task.status $task.isStale
        $row.Cells["Status"].Style.Font = [System.Drawing.Font]::new("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    }

    $script:SummaryLabels.total.Text = [string]$tasks.Count
    $script:SummaryLabels.running.Text = [string]@($tasks | Where-Object status -eq "running").Count
    $script:SummaryLabels.waiting.Text = [string]@($tasks | Where-Object status -eq "waiting").Count
    $script:SummaryLabels.completed.Text = [string]@($tasks | Where-Object status -eq "completed").Count
    $script:SummaryLabels.failed.Text = [string]@($tasks | Where-Object status -eq "failed").Count

    $running = @($tasks | Where-Object status -eq "running").Count
    $waiting = @($tasks | Where-Object status -eq "waiting").Count
    $failed = @($tasks | Where-Object status -eq "failed").Count
    $script:TrayIcon.Text = if ($script:UnreadCount -gt 0) {
        "AI 작업 센터 - 실행 $running, 대기 $waiting, 실패 $failed, 미확인 $($script:UnreadCount)"
    } else {
        "AI 작업 센터 - 실행 $running, 대기 $waiting, 실패 $failed"
    }
    Apply-TaskFilters
}

function Show-Dashboard {
    $script:UnreadCount = 0
    $oldIcon = $script:TrayIcon.Icon
    $script:TrayIcon.Icon = New-TrayIcon 0
    if ($oldIcon) { $oldIcon.Dispose() }
    Refresh-Dashboard $true
    $script:Form.Show()
    $script:Form.WindowState = "Normal"
    $script:Form.Activate()
}

function Set-AutoStart([bool]$Enabled) {
    $startupFolder = [Environment]::GetFolderPath("Startup")
    $shortcutPath = Join-Path $startupFolder "AI 작업 센터.lnk"
    if ($Enabled) {
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($shortcutPath)
        $shortcut.TargetPath = (Get-Command powershell.exe).Source
        $shortcut.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$($MyInvocation.ScriptName)`" -StartMinimized"
        $shortcut.WorkingDirectory = $script:AppRoot
        $shortcut.IconLocation = "$env:SystemRoot\System32\shell32.dll,44"
        $shortcut.Save()
    } elseif (Test-Path -LiteralPath $shortcutPath) {
        Remove-Item -LiteralPath $shortcutPath -Force
    }
}

$showItem.Add_Click({ Show-Dashboard })
$refreshItem.Add_Click({ Refresh-Dashboard $true })
$dataItem.Add_Click({ Start-Process explorer.exe -ArgumentList "`"$script:AdapterRoot`"" })
$exitItem.Add_Click({
    $script:ClosingForReal = $true
    $script:TrayIcon.Visible = $false
    $script:Form.Close()
})
$script:TrayIcon.Add_DoubleClick({ Show-Dashboard })
$script:TrayIcon.Add_BalloonTipClicked({ Show-Dashboard })
$refreshButton.Add_Click({ Refresh-Dashboard $true })
$openAdaptersButton.Add_Click({ Start-Process explorer.exe -ArgumentList "`"$script:AdapterRoot`"" })
$searchBox.Add_TextChanged({ Apply-TaskFilters })
$serviceFilter.Add_SelectedIndexChanged({ Apply-TaskFilters })
$statusFilter.Add_SelectedIndexChanged({ Apply-TaskFilters })

$script:TaskGrid.Add_CellDoubleClick({
    param($sender, $eventArgs)
    if ($eventArgs.RowIndex -lt 0) { return }
    $task = $script:TaskGrid.Rows[$eventArgs.RowIndex].Tag
    if ($task.url) {
        try { Start-Process $task.url } catch {}
    }
})

$saveSettingsButton.Add_Click({
    try {
        [timespan]::Parse($quietStartBox.Text) | Out-Null
        [timespan]::Parse($quietEndBox.Text) | Out-Null
    } catch {
        [System.Windows.Forms.MessageBox]::Show("시간은 HH:mm 형식으로 입력하세요.", "설정 오류", "OK", "Warning") | Out-Null
        return
    }
    $script:Settings.notificationsEnabled = $notifyCheck.Checked
    $script:Settings.soundEnabled = $soundCheck.Checked
    $script:Settings.notifyCompleted = $completedCheck.Checked
    $script:Settings.notifyFailed = $failedCheck.Checked
    $script:Settings.notifyWaiting = $waitingCheck.Checked
    $script:Settings.notifyStale = $staleCheck.Checked
    $script:Settings.quietHoursEnabled = $quietCheck.Checked
    $script:Settings.quietStart = $quietStartBox.Text
    $script:Settings.quietEnd = $quietEndBox.Text
    $script:Settings.autoStart = $autoStartCheck.Checked
    Save-JsonFile $script:SettingsPath $script:Settings
    Set-AutoStart $autoStartCheck.Checked
    [System.Windows.Forms.MessageBox]::Show("설정을 저장했습니다.", "AI 작업 센터", "OK", "Information") | Out-Null
})

$script:Form.Add_FormClosing({
    param($sender, $eventArgs)
    if (-not $script:ClosingForReal) {
        $eventArgs.Cancel = $true
        $script:Form.Hide()
        $script:TrayIcon.ShowBalloonTip(2500, "AI 작업 센터", "앱이 시스템 트레이에서 계속 실행됩니다.", [System.Windows.Forms.ToolTipIcon]::Info)
    }
})

$script:RefreshTimer = [System.Windows.Forms.Timer]::new()
$script:RefreshTimer.Interval = [Math]::Max(1000, [int]$script:Settings.refreshSeconds * 1000)
$script:RefreshTimer.Add_Tick({ Refresh-Dashboard $true })
$script:RefreshTimer.Start()

Load-History
Refresh-Dashboard $false
Set-AutoStart ([bool]$script:Settings.autoStart)

if (-not $StartMinimized) {
    $script:Form.Add_Shown({ $script:Form.Activate() })
} else {
    $script:Form.Add_Shown({ $script:Form.Hide() })
}

[System.Windows.Forms.Application]::Run($script:Form)

$script:RefreshTimer.Stop()
$script:TrayIcon.Visible = $false
$script:TrayIcon.Dispose()
$script:Form.Dispose()
