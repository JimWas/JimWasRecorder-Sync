<#
  JimWasRecorder Sync - copies JimWasRecorder video/audio from a jailbroken iPhone (SSH) to a PC folder.
  GUI:       JimWasRecorderSync.ps1 [-Minimized]
  Headless:  JimWasRecorderSync.ps1 -SyncOnce | -TestConnection | -SetupKey   (alias -NoGui = -SyncOnce)
  Exit codes (headless): 0 OK, 1 error, 2 phone offline, 3 partial/cancelled
#>
param([switch]$NoGui, [switch]$SyncOnce, [switch]$TestConnection, [switch]$SetupKey, [switch]$Minimized)

$ErrorActionPreference = 'Stop'
$AppDir   = Split-Path -Parent $MyInvocation.MyCommand.Path
$CorePath = Join-Path $AppDir 'JWRCore.ps1'
. $CorePath
Initialize-JwrAppData

function Get-ExitCode($r) { switch ($r.Status) { 'OK' { 0 } 'Offline' { 2 } 'Partial' { 3 } 'Cancelled' { 3 } default { 1 } } }

if ($NoGui -or $SyncOnce -or $TestConnection -or $SetupKey) {
    $s = Get-JwrSettings
    if ($TestConnection) { $r = Test-JwrConnection $s }
    elseif ($SetupKey)   { $r = Install-JwrKey $s }
    else {
        $r = Invoke-JwrSync $s
        if ($r.Status -ne 'Offline') {
            $s.LastSync = (Get-Date -Format 'yyyy-MM-dd HH:mm'); $s.LastSyncSummary = $r.Message; Save-JwrSettings $s
        }
    }
    $r | Format-List | Out-String | Write-Host
    exit (Get-ExitCode $r)
}

# ---------------- GUI ----------------
$mutex = New-Object System.Threading.Mutex($false, 'Local\JimWasRecorderSyncGui')
if (-not $mutex.WaitOne(0)) {
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show('JimWasRecorder Sync is already running (check the system tray).', 'JimWasRecorder Sync') | Out-Null
    exit
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$global:JwrState = [hashtable]::Synchronized(@{
    Log = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    Cancel = $false; Busy = $false; Kind = ''; TotalBytes = 0L; DoneBytes = 0L; CurrentFile = ''; Result = $null
})
$script:Job = $null
$script:Settings = Get-JwrSettings

# --- form + controls
$form = New-Object System.Windows.Forms.Form
$form.Text = 'JimWasRecorder Sync'
$form.Size = New-Object System.Drawing.Size(700, 720)
$form.MinimumSize = New-Object System.Drawing.Size(700, 600)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)
try { $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon((Join-Path $PSHOME 'powershell.exe')) } catch {}

function New-Label($text, $x, $y, $w = 110) { $l = New-Object System.Windows.Forms.Label; $l.Text = $text; $l.Location = "$x,$($y+3)"; $l.Size = "$w,20"; $l }
function New-TextBox($x, $y, $w) { $t = New-Object System.Windows.Forms.TextBox; $t.Location = "$x,$y"; $t.Size = "$w,23"; $t }
function New-Button($text, $x, $y, $w = 110) { $b = New-Object System.Windows.Forms.Button; $b.Text = $text; $b.Location = "$x,$y"; $b.Size = "$w,28"; $b }
function New-Check($text, $x, $y, $w = 300) { $c = New-Object System.Windows.Forms.CheckBox; $c.Text = $text; $c.Location = "$x,$y"; $c.Size = "$w,22"; $c }

$gConn = New-Object System.Windows.Forms.GroupBox; $gConn.Text = 'iPhone (SSH)'; $gConn.Location = '10,8'; $gConn.Size = '664,125'; $gConn.Anchor = 'Top,Left,Right'
$tbHost = New-TextBox 80 22 130; $tbPort = New-TextBox 255 22 50; $tbUser = New-TextBox 350 22 80
$tbPass = New-TextBox 510 22 140; $tbPass.UseSystemPasswordChar = $true
$tbRemote = New-TextBox 80 54 570; $tbRemote.Anchor = 'Top,Left,Right'
$btnTest = New-Button 'Test Connection' 80 86 130
$btnKey = New-Button 'Set up key login' 220 86 130
$lblAuth = New-Label '' 360 88 290
$gConn.Controls.AddRange(@((New-Label 'Phone IP' 10 22 65), $tbHost, (New-Label 'Port' 220 22 35), $tbPort,
    (New-Label 'User' 315 22 35), $tbUser, (New-Label 'Password' 440 22 65), $tbPass,
    (New-Label 'Remote folder' 10 54 70), $tbRemote, $btnTest, $btnKey, $lblAuth))

$gDest = New-Object System.Windows.Forms.GroupBox; $gDest.Text = 'Destination'; $gDest.Location = '10,138'; $gDest.Size = '664,90'; $gDest.Anchor = 'Top,Left,Right'
$tbDest = New-TextBox 150 22 410; $tbDest.Anchor = 'Top,Left,Right'
$btnBrowse = New-Button 'Browse...' 568 20 85; $btnBrowse.Anchor = 'Top,Right'
$tbAlso = New-TextBox 150 54 410; $tbAlso.Anchor = 'Top,Left,Right'
$btnBrowse2 = New-Button 'Add...' 568 52 85; $btnBrowse2.Anchor = 'Top,Right'
$gDest.Controls.AddRange(@((New-Label 'Copy to folder' 10 22 135), $tbDest, $btnBrowse, (New-Label 'Also skip if already in' 10 54 135), $tbAlso, $btnBrowse2))

$gOpt = New-Object System.Windows.Forms.GroupBox; $gOpt.Text = 'Options'; $gOpt.Location = '10,233'; $gOpt.Size = '664,100'; $gOpt.Anchor = 'Top,Left,Right'
$cbDelete = New-Check 'Delete from iPhone after verified copy (size match)' 10 20 330
$cbRec = New-Check 'Skip files still recording' 10 44 200
$cbAuto = New-Check 'Auto-sync every' 10 68 115
$numInt = New-Object System.Windows.Forms.NumericUpDown; $numInt.Location = '125,68'; $numInt.Size = '55,23'; $numInt.Minimum = 1; $numInt.Maximum = 1440
$lblMin = New-Label 'minutes' 185 66 60
$cbMin = New-Check 'Start minimized to tray' 360 20 250
$cbLogin = New-Check 'Run at Windows login' 360 44 250
$gOpt.Controls.AddRange(@($cbDelete, $cbRec, $cbAuto, $numInt, $lblMin, $cbMin, $cbLogin))

$btnSync = New-Button 'Sync Now' 10 340 110; $btnSync.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$btnCancel = New-Button 'Cancel' 128 340 80; $btnCancel.Enabled = $false
$btnOpen = New-Button 'Open folder' 216 340 100
$btnLog = New-Button 'Log file' 324 340 80
$lblFile = New-Label '' 414 342 260; $lblFile.Anchor = 'Top,Left,Right'
$prog = New-Object System.Windows.Forms.ProgressBar; $prog.Location = '10,374'; $prog.Size = '664,18'; $prog.Maximum = 1000; $prog.Anchor = 'Top,Left,Right'
$tbLog = New-Object System.Windows.Forms.TextBox; $tbLog.Multiline = $true; $tbLog.ReadOnly = $true; $tbLog.ScrollBars = 'Vertical'
$tbLog.Location = '10,398'; $tbLog.Size = '664,250'; $tbLog.Anchor = 'Top,Bottom,Left,Right'; $tbLog.Font = New-Object System.Drawing.Font('Consolas', 8.5); $tbLog.BackColor = [System.Drawing.Color]::White
$status = New-Object System.Windows.Forms.StatusStrip; $stLbl = New-Object System.Windows.Forms.ToolStripStatusLabel; $stLbl.Spring = $true; $stLbl.TextAlign = 'MiddleLeft'
[void]$status.Items.Add($stLbl)
$form.Controls.AddRange(@($gConn, $gDest, $gOpt, $btnSync, $btnCancel, $btnOpen, $btnLog, $lblFile, $prog, $tbLog, $status))

$tip = New-Object System.Windows.Forms.ToolTip
$tip.SetToolTip($tbPass, 'Leave blank to keep the saved password. Stored encrypted (Windows DPAPI, your account only).')
$tip.SetToolTip($tbAlso, 'Semicolon-separated folders. A phone file with the same name and size in any of these counts as already copied.')
$tip.SetToolTip($cbRec, 'Skips files modified in the last 60 seconds or listed in the .inprogress folder.')
$tip.SetToolTip($btnKey, 'One-time: creates an SSH key on this PC and adds it to the phone so no password is needed.')

# --- tray
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = $form.Icon; $tray.Text = 'JimWasRecorder Sync'; $tray.Visible = $true
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miOpen = $menu.Items.Add('Open'); $miSync = $menu.Items.Add('Sync now'); [void]$menu.Items.Add('-'); $miExit = $menu.Items.Add('Exit')
$tray.ContextMenuStrip = $menu
function Show-Main { $form.Show(); $form.ShowInTaskbar = $true; $form.WindowState = 'Normal'; $form.Activate() }
$tray.add_DoubleClick({ Show-Main })
$miOpen.add_Click({ Show-Main })
$miExit.add_Click({ $script:ReallyExit = $true; $form.Close() })

# --- settings <-> UI
function Set-UiFromSettings($s) {
    $tbHost.Text = $s.Host; $tbPort.Text = [string]$s.Port; $tbUser.Text = $s.User; $tbRemote.Text = $s.RemoteFolder
    $tbDest.Text = $s.DestFolder; $tbAlso.Text = $s.AlsoCheckFolders
    $cbDelete.Checked = [bool]$s.DeleteAfterCopy; $cbRec.Checked = [bool]$s.SkipRecording; $cbAuto.Checked = [bool]$s.AutoSync
    $numInt.Value = [Math]::Min(1440, [Math]::Max(1, [int]$s.IntervalMinutes)); $cbMin.Checked = [bool]$s.StartMinimized; $cbLogin.Checked = [bool]$s.RunAtLogin
    $tbPass.Text = ''
    Update-AuthLabel
    if ($s.LastSync) { $stLbl.Text = "Last sync: $($s.LastSync) - $($s.LastSyncSummary)" } else { $stLbl.Text = 'Not synced yet.' }
}
function Update-AuthLabel {
    $parts = @()
    if (Test-Path $JwrKeyPath) { $parts += 'SSH key: yes' } else { $parts += 'SSH key: not set up' }
    if ($script:Settings.PasswordEnc) { $parts += 'password: saved (encrypted)' } else { $parts += 'password: none saved' }
    $lblAuth.Text = $parts -join ' | '
}
function Get-SettingsFromUi {
    $s = $script:Settings
    $s.Host = $tbHost.Text.Trim(); $s.User = $tbUser.Text.Trim(); $s.RemoteFolder = $tbRemote.Text.Trim().TrimEnd('/')
    $port = 22; if ([int]::TryParse($tbPort.Text.Trim(), [ref]$port)) { $s.Port = $port }
    if ($tbPass.Text -ne '') { $s.PasswordEnc = Protect-JwrPassword $tbPass.Text; $tbPass.Text = '' }
    $s.DestFolder = $tbDest.Text.Trim(); $s.AlsoCheckFolders = $tbAlso.Text.Trim()
    $s.DeleteAfterCopy = $cbDelete.Checked; $s.SkipRecording = $cbRec.Checked; $s.AutoSync = $cbAuto.Checked
    $s.IntervalMinutes = [int]$numInt.Value; $s.StartMinimized = $cbMin.Checked; $s.RunAtLogin = $cbLogin.Checked
    $script:Settings = $s; Update-AuthLabel
    $s
}
function Save-Ui { Save-JwrSettings (Get-SettingsFromUi) }

function Set-RunAtLogin([bool]$on) {
    $lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'JimWasRecorder Sync.lnk'
    if ($on) {
        $ws = New-Object -ComObject WScript.Shell; $sc = $ws.CreateShortcut($lnk)
        $sc.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
        $sc.Arguments = '"' + (Join-Path $AppDir 'Launch.vbs') + '" -Minimized'
        $sc.WorkingDirectory = $AppDir; $sc.IconLocation = (Join-Path $PSHOME 'powershell.exe') + ',0'; $sc.Save()
    } elseif (Test-Path $lnk) { Remove-Item $lnk -Force }
}

# --- background jobs
function Start-BgJob([string]$Kind) {
    if ($global:JwrState.Busy) { return }
    $s = Get-SettingsFromUi
    try { Save-JwrSettings $s } catch {}
    if ($Kind -eq 'sync' -and -not $s.DestFolder) { [System.Windows.Forms.MessageBox]::Show('Pick a destination folder first.') | Out-Null; return }
    $global:JwrState.Busy = $true; $global:JwrState.Cancel = $false; $global:JwrState.Kind = $Kind; $global:JwrState.Result = $null
    $global:JwrState.TotalBytes = 0L; $global:JwrState.DoneBytes = 0L; $global:JwrState.CurrentFile = ''
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $iss.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::Bypass
    $rs = [RunspaceFactory]::CreateRunspace($iss); $rs.Open()
    $rs.SessionStateProxy.SetVariable('JwrState', $global:JwrState)
    $rs.SessionStateProxy.SetVariable('JwrCoreFile', $CorePath)
    $rs.SessionStateProxy.SetVariable('JobSettings', ($s | ConvertTo-Json | ConvertFrom-Json))
    $rs.SessionStateProxy.SetVariable('JobKind', $Kind)
    $ps = [PowerShell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript({
        $ErrorActionPreference = 'Stop'
        try {
            . $JwrCoreFile
            switch ($JobKind) {
                'sync' { $res = Invoke-JwrSync $JobSettings }
                'test' { $res = Test-JwrConnection $JobSettings }
                'key'  { $res = Install-JwrKey $JobSettings }
            }
            $JwrState.Result = $res
        } catch {
            $JwrState.Log.Enqueue((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + " [ERROR] $($_.Exception.Message)")
            $JwrState.Result = [pscustomobject]@{ Status = 'Error'; Message = "$($_.Exception.Message)" }
        } finally { $JwrState.Busy = $false }
    }.ToString())
    $script:Job = @{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke(); Kind = $Kind }
    $btnSync.Enabled = $false; $btnTest.Enabled = $false; $btnKey.Enabled = $false; $btnCancel.Enabled = ($Kind -eq 'sync')
    $prog.Value = 0
    $stLbl.Text = switch ($Kind) { 'sync' { 'Syncing...' } 'test' { 'Testing connection...' } 'key' { 'Setting up key login...' } }
}

function Complete-BgJob {
    $j = $script:Job; $script:Job = $null
    try { $j.PS.EndInvoke($j.Handle) | Out-Null } catch {}
    $j.PS.Dispose(); $j.RS.Dispose()
    $r = $global:JwrState.Result
    $btnSync.Enabled = $true; $btnTest.Enabled = $true; $btnKey.Enabled = $true; $btnCancel.Enabled = $false
    $lblFile.Text = ''
    Update-AuthLabel
    if ($env:JWR_SELFTEST) { Write-JwrLog "SELFTEST $($j.Kind) -> $($r.Status): $($r.Message)"; $form.Close(); return }
    if (-not $r) { $stLbl.Text = 'Finished.'; return }
    switch ($j.Kind) {
        'sync' {
            $prog.Value = $(if ($r.Status -eq 'OK' -or $r.Status -eq 'Partial') { 1000 } else { $prog.Value })
            if ($r.Status -eq 'Offline') { $stLbl.Text = "Phone offline at $(Get-Date -Format 'HH:mm') - will retry. Last sync: $($script:Settings.LastSync)" }
            else {
                $script:Settings.LastSync = (Get-Date -Format 'yyyy-MM-dd HH:mm'); $script:Settings.LastSyncSummary = $r.Message
                try { Save-JwrSettings $script:Settings } catch {}
                $stLbl.Text = "Last sync: $($script:Settings.LastSync) - [$($r.Status)] $($r.Message)"
                if ($r.Copied -gt 0 -and -not $form.Visible) { $tray.ShowBalloonTip(5000, 'JimWasRecorder Sync', "$($r.Copied) new recording(s) copied.", 'Info') }
            }
        }
        default {
            $stLbl.Text = "[$($r.Status)] $($r.Message)"
            if ($form.Visible) { [System.Windows.Forms.MessageBox]::Show($r.Message, "JimWasRecorder Sync - $($r.Status)") | Out-Null }
        }
    }
}

# --- UI timer: drain log, update progress
$uiTimer = New-Object System.Windows.Forms.Timer; $uiTimer.Interval = 250
$uiTimer.add_Tick({
    $line = $null; $sb = New-Object System.Text.StringBuilder
    while ($global:JwrState.Log.TryDequeue([ref]$line)) { [void]$sb.AppendLine($line) }
    if ($sb.Length) {
        if ($tbLog.TextLength -gt 200000) { $tbLog.Text = $tbLog.Text.Substring(100000) }
        $tbLog.AppendText($sb.ToString())
    }
    if ($script:Job) {
        $t = [double]$global:JwrState.TotalBytes
        if ($t -gt 0) { $prog.Value = [int][Math]::Min(1000, 1000 * $global:JwrState.DoneBytes / $t) }
        if ($global:JwrState.CurrentFile) {
            $lblFile.Text = '{0}  ({1} / {2})' -f $global:JwrState.CurrentFile, (Format-JwrSize $global:JwrState.DoneBytes), (Format-JwrSize $t)
        }
        if (-not $global:JwrState.Busy -and $script:Job.Handle.IsCompleted) { Complete-BgJob }
    }
})

$autoTimer = New-Object System.Windows.Forms.Timer
function Update-AutoTimer {
    $autoTimer.Stop()
    if ($cbAuto.Checked) { $autoTimer.Interval = [int]$numInt.Value * 60000; $autoTimer.Start() }
}
$autoTimer.add_Tick({ if (-not $global:JwrState.Busy) { Start-BgJob 'sync' } })

# --- events
$btnSync.add_Click({ Start-BgJob 'sync' })
$miSync.add_Click({ Start-BgJob 'sync' })
$btnTest.add_Click({ Start-BgJob 'test' })
$btnKey.add_Click({ Start-BgJob 'key' })
$btnCancel.add_Click({ $global:JwrState.Cancel = $true; $stLbl.Text = 'Cancelling...' })
$btnOpen.add_Click({ $d = $tbDest.Text.Trim(); if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null }; Start-Process explorer.exe $d })
$btnLog.add_Click({ if (Test-Path $JwrLogPath) { Start-Process notepad.exe $JwrLogPath } })
$btnBrowse.add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog; $dlg.Description = 'Folder to copy recordings into'; $dlg.ShowNewFolderButton = $true
    if (Test-Path $tbDest.Text) { $dlg.SelectedPath = $tbDest.Text }
    if ($dlg.ShowDialog() -eq 'OK') { $tbDest.Text = $dlg.SelectedPath; Save-Ui }
})
$btnBrowse2.add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog; $dlg.Description = 'Also treat files in this folder as already copied'
    if ($dlg.ShowDialog() -eq 'OK') { $tbAlso.Text = (@($tbAlso.Text.Split(';') | Where-Object { $_.Trim() }) + $dlg.SelectedPath) -join ';'; Save-Ui }
})
$cbDelete.add_CheckedChanged({
    if ($cbDelete.Checked -and $script:UiReady) {
        $a = [System.Windows.Forms.MessageBox]::Show("After each sync, recordings that have a verified (same size) copy on this PC will be DELETED from the iPhone.`n`nContinue?", 'Delete from iPhone', 'YesNo', 'Warning')
        if ($a -ne 'Yes') { $cbDelete.Checked = $false }
    }
    if ($script:UiReady) { Save-Ui }
})
$cbAuto.add_CheckedChanged({ if ($script:UiReady) { Save-Ui; Update-AutoTimer } })
$numInt.add_ValueChanged({ if ($script:UiReady) { Save-Ui; Update-AutoTimer } })
$cbRec.add_CheckedChanged({ if ($script:UiReady) { Save-Ui } })
$cbMin.add_CheckedChanged({ if ($script:UiReady) { Save-Ui } })
$cbLogin.add_CheckedChanged({ if ($script:UiReady) { try { Set-RunAtLogin $cbLogin.Checked; Save-Ui } catch { [System.Windows.Forms.MessageBox]::Show("Could not change startup setting: $_") | Out-Null } } })

$form.add_Resize({ if ($form.WindowState -eq 'Minimized') { $form.Hide(); $form.ShowInTaskbar = $false } })
$form.add_FormClosing({
    param($sender, $e)
    if ($global:JwrState.Busy) {
        $a = [System.Windows.Forms.MessageBox]::Show('A transfer is running. Stop it and exit?', 'JimWasRecorder Sync', 'YesNo')
        if ($a -ne 'Yes') { $e.Cancel = $true; return }
        $global:JwrState.Cancel = $true; $deadline = (Get-Date).AddSeconds(5)
        while ($global:JwrState.Busy -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200 }
    }
    try { Save-Ui } catch {}
    $tray.Visible = $false; $tray.Dispose()
})
$form.add_Shown({
    if ($Minimized -or $script:Settings.StartMinimized) { $form.WindowState = 'Minimized' }
    if ($env:JWR_SELFTEST) { Start-BgJob $env:JWR_SELFTEST; return }   # developer self-test hook
    if ($script:Settings.AutoSync) { Start-BgJob 'sync' }
})

Set-UiFromSettings $script:Settings
$script:UiReady = $true
Update-AutoTimer
$uiTimer.Start()
Write-JwrLog "JimWasRecorder Sync started. Settings: $JwrSettingsPath"
[System.Windows.Forms.Application]::Run($form)
$mutex.ReleaseMutex()
