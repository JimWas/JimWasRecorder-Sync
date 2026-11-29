# JWRCore.ps1 - shared sync logic for JimWasRecorder Sync (PowerShell 5.1, no extra installs)
# Dot-source this file. Used by both the GUI and the headless (-SyncOnce / -TestConnection) modes.

$JwrAppData      = Join-Path $env:APPDATA 'JimWasRecorderSync'
$JwrSettingsPath = Join-Path $JwrAppData 'settings.json'
$JwrKeyPath      = Join-Path $JwrAppData 'id_ed25519'
$JwrAskPass      = Join-Path $JwrAppData 'askpass.cmd'
$JwrLogPath      = Join-Path $JwrAppData 'sync.log'
$JwrKnownHosts   = Join-Path $JwrAppData 'known_hosts'

$JwrOpenSshDir = Join-Path $env:WINDIR 'System32\OpenSSH'
if (-not [Environment]::Is64BitProcess -and (Test-Path (Join-Path $env:WINDIR 'Sysnative\OpenSSH\ssh.exe'))) {
    $JwrOpenSshDir = Join-Path $env:WINDIR 'Sysnative\OpenSSH'
}
$JwrSsh       = Join-Path $JwrOpenSshDir 'ssh.exe'
$JwrScp       = Join-Path $JwrOpenSshDir 'scp.exe'
$JwrSshKeygen = Join-Path $JwrOpenSshDir 'ssh-keygen.exe'

function Initialize-JwrAppData {
    if (-not (Test-Path $JwrAppData)) { New-Item -ItemType Directory -Force -Path $JwrAppData | Out-Null }
    # askpass helper: decrypts the DPAPI-protected password passed in an env var (never stored in plain text)
    $ap = @'
@echo off
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$s = ConvertTo-SecureString $env:JWR_PWENC; [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s))"
'@
    $cur = if (Test-Path $JwrAskPass) { Get-Content $JwrAskPass -Raw } else { '' }
    if ($cur -ne $ap) { Set-Content -Path $JwrAskPass -Value $ap -Encoding ASCII -NoNewline }
    if (-not (Test-Path $JwrKnownHosts)) {
        # seed from the user's known_hosts so an already-trusted phone key keeps working
        $uk = Join-Path $env:USERPROFILE '.ssh\known_hosts'
        if (Test-Path $uk) { Copy-Item $uk $JwrKnownHosts -Force } else { New-Item -ItemType File -Path $JwrKnownHosts | Out-Null }
    }
}

function Get-JwrDefaultSettings {
    [ordered]@{
        Host             = '192.168.137.11'
        Port             = 22
        User             = 'root'
        PasswordEnc      = ''
        RemoteFolder     = '/var/mobile/Documents/JimWasRecorder'
        DestFolder       = (Join-Path $env:USERPROFILE 'Downloads\JimWasRecorder')
        AlsoCheckFolders = (Join-Path $env:USERPROFILE 'Downloads')
        Extensions       = 'mov;m4a;mp4;caf;wav'
        DeleteAfterCopy  = $false
        SkipRecording    = $true
        StableSeconds    = 60
        AutoSync         = $false
        IntervalMinutes  = 10
        StartMinimized   = $false
        RunAtLogin       = $false
        LastSync         = ''
        LastSyncSummary  = ''
    }
}

function Get-JwrSettings {
    $d = Get-JwrDefaultSettings
    if (Test-Path $JwrSettingsPath) {
        try {
            $j = Get-Content $JwrSettingsPath -Raw | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { if ($d.Contains($p.Name) -and $null -ne $p.Value) { $d[$p.Name] = $p.Value } }
        } catch { Write-JwrLog "Could not read settings ($_); using defaults." 'WARN' }
    }
    [pscustomobject]$d
}

function Save-JwrSettings($Settings) {
    Initialize-JwrAppData
    $Settings | ConvertTo-Json | Set-Content -Path $JwrSettingsPath -Encoding UTF8
}

function Protect-JwrPassword([string]$Plain) {
    if ([string]::IsNullOrEmpty($Plain)) { return '' }
    ConvertTo-SecureString $Plain -AsPlainText -Force | ConvertFrom-SecureString
}

function Write-JwrLog([string]$Message, [string]$Level = 'INFO') {
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try {
        if ((Test-Path $JwrLogPath) -and (Get-Item $JwrLogPath).Length -gt 5MB) { Move-Item $JwrLogPath "$JwrLogPath.old" -Force }
        Add-Content -Path $JwrLogPath -Value $line -Encoding UTF8
    } catch {}
    if ($global:JwrState) { $global:JwrState.Log.Enqueue($line) } else { Write-Host $line }
}

function ConvertTo-JwrArg([string]$a) {
    if ($a -eq '') { return '""' }
    if ($a -notmatch '[\s"]') { return $a }
    $e = $a -replace '(\\*)"', '$1$1\"'
    $e = $e -replace '(\\+)$', '$1$1'
    return '"' + $e + '"'
}

function ConvertTo-JwrShQuote([string]$s) { "'" + ($s -replace "'", "'\''") + "'" }

function New-JwrProcess([string]$Exe, [string[]]$ArgList, $Settings) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = (($ArgList | ForEach-Object { ConvertTo-JwrArg $_ }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    if ($Settings -and $Settings.PasswordEnc) {
        $psi.EnvironmentVariables['SSH_ASKPASS'] = $JwrAskPass
        $psi.EnvironmentVariables['SSH_ASKPASS_REQUIRE'] = 'force'
        $psi.EnvironmentVariables['DISPLAY'] = 'localhost:0'
        $psi.EnvironmentVariables['JWR_PWENC'] = [string]$Settings.PasswordEnc
    }
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    $p.StandardInput.Close()
    $p
}

function Get-JwrSshOptions($Settings, [switch]$KeyOnly) {
    $o = @('-o', 'ConnectTimeout=8', '-o', 'StrictHostKeyChecking=accept-new', '-o', "UserKnownHostsFile=$JwrKnownHosts",
           '-o', 'ServerAliveInterval=10', '-o', 'ServerAliveCountMax=3', '-o', 'LogLevel=ERROR')
    if (Test-Path $JwrKeyPath) { $o += @('-i', $JwrKeyPath, '-o', 'IdentitiesOnly=yes') }
    if ($KeyOnly -or -not $Settings.PasswordEnc) {
        $o += @('-o', 'BatchMode=yes', '-o', 'PreferredAuthentications=publickey')
    } else {
        $o += @('-o', 'PreferredAuthentications=publickey,keyboard-interactive,password', '-o', 'NumberOfPasswordPrompts=1')
    }
    $o
}

# Runs a POSIX sh script on the phone. The script is base64-encoded so no Windows/zsh quoting or CRLF issues.
function Invoke-JwrRemote($Settings, [string]$Script, [int]$TimeoutSec = 45, [switch]$KeyOnly) {
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Script -replace "`r", '')))
    $remote = "echo $b64 | base64 -d | sh"
    $argv = @(Get-JwrSshOptions $Settings -KeyOnly:$KeyOnly) + @('-p', [string]$Settings.Port, "$($Settings.User)@$($Settings.Host)", $remote)
    $p = New-JwrProcess $JwrSsh $argv $Settings
    $so = $p.StandardOutput.ReadToEndAsync(); $se = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill() } catch {}
        return [pscustomobject]@{ ExitCode = -1; Out = ''; Err = "Timed out after $TimeoutSec s" }
    }
    $p.WaitForExit()
    [pscustomobject]@{ ExitCode = $p.ExitCode; Out = ($so.Result -replace "`r", ''); Err = ($se.Result -replace "`r", '').Trim() }
}

function Test-JwrPort([string]$HostName, [int]$Port, [int]$TimeoutMs = 3000) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($HostName, $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $c.EndConnect($ar); return $true
    } catch { return $false } finally { $c.Close() }
}

function Get-JwrAuthHint([string]$Err) {
    if ($Err -match 'Permission denied') { return 'Login refused: check user/password, or click "Set up key login".' }
    if ($Err -match 'Host key verification failed|REMOTE HOST IDENTIFICATION') { return "The phone's SSH host key changed (re-jailbreak?). Remove its line from $JwrKnownHosts and retry." }
    if ($Err -match 'timed out|Connection refused|No route|unreachable') { return 'Phone not reachable. Is the Windows Mobile Hotspot on and the phone connected/unlocked?' }
    return $Err
}

function Test-JwrConnection($Settings) {
    $r = [pscustomobject]@{ Status = 'Error'; Message = ''; Auth = ''; MediaCount = 0 }
    Write-JwrLog "Testing connection to $($Settings.User)@$($Settings.Host):$($Settings.Port) ..."
    if (-not (Test-JwrPort $Settings.Host ([int]$Settings.Port))) {
        $r.Status = 'Offline'; $r.Message = 'Phone not reachable (is the hotspot on and the phone awake?)'
        Write-JwrLog $r.Message 'WARN'; return $r
    }
    $dir = ConvertTo-JwrShQuote $Settings.RemoteFolder
    $sc = "echo JWR_OK `$(id -un) `$(uname -m); if [ -d $dir ]; then echo DIR_OK; find $dir -maxdepth 1 -type f | wc -l; else echo DIR_MISSING; fi"
    $res = $null
    if (Test-Path $JwrKeyPath) {
        $res = Invoke-JwrRemote $Settings $sc -KeyOnly
        if ($res.ExitCode -eq 0 -and $res.Out -match 'JWR_OK') { $r.Auth = 'key' } else { $res = $null }
    }
    if (-not $res) {
        if (-not $Settings.PasswordEnc) {
            $r.Message = 'Key login not set up and no password saved. Enter the SSH password.'
            Write-JwrLog $r.Message 'ERROR'; return $r
        }
        $res = Invoke-JwrRemote $Settings $sc
        if ($res.ExitCode -eq 0 -and $res.Out -match 'JWR_OK') { $r.Auth = 'password' }
    }
    if (-not $r.Auth) { $r.Message = Get-JwrAuthHint $res.Err; Write-JwrLog "Connection failed: $($r.Message)" 'ERROR'; return $r }
    $lines = $res.Out -split "`n" | Where-Object { $_ -ne '' }
    if ($res.Out -match 'DIR_MISSING') {
        $r.Message = "Connected ($($r.Auth) login), but remote folder not found: $($Settings.RemoteFolder)"
        Write-JwrLog $r.Message 'WARN'; return $r
    }
    $r.Status = 'OK'
    $r.Message = "Connected ($($r.Auth) login) - $($lines[0] -replace '^JWR_OK ','user/arch: '). Folder OK, $($lines[-1].Trim()) file(s) in it (media + logs)."
    Write-JwrLog $r.Message
    $r
}

function Install-JwrKey($Settings) {
    $r = [pscustomobject]@{ Status = 'Error'; Message = '' }
    Initialize-JwrAppData
    if (-not (Test-JwrPort $Settings.Host ([int]$Settings.Port))) { $r.Status = 'Offline'; $r.Message = 'Phone not reachable.'; Write-JwrLog $r.Message 'WARN'; return $r }
    if (-not (Test-Path $JwrKeyPath)) {
        Write-JwrLog 'Generating ed25519 key ...'
        $p = New-JwrProcess $JwrSshKeygen @('-q', '-t', 'ed25519', '-N', '', '-C', "JimWasRecorderSync@$env:COMPUTERNAME", '-f', $JwrKeyPath) $null
        $p.WaitForExit(30000) | Out-Null
        if (-not (Test-Path $JwrKeyPath)) { $r.Message = 'ssh-keygen failed: ' + $p.StandardError.ReadToEnd(); Write-JwrLog $r.Message 'ERROR'; return $r }
    }
    $pub = (Get-Content "$JwrKeyPath.pub" -Raw).Trim()
    if (-not $Settings.PasswordEnc) {
        $chk = Invoke-JwrRemote $Settings 'echo JWR_OK' -KeyOnly
        if ($chk.Out -match 'JWR_OK') { $r.Status = 'OK'; $r.Message = 'Key login already works.'; Write-JwrLog $r.Message; return $r }
        $r.Message = 'Enter the SSH password once so the key can be installed.'; Write-JwrLog $r.Message 'ERROR'; return $r
    }
    $q = ConvertTo-JwrShQuote $pub
    $sc = @"
umask 077
mkdir -p "`$HOME/.ssh" && chmod 700 "`$HOME/.ssh" || exit 5
touch "`$HOME/.ssh/authorized_keys" && chmod 600 "`$HOME/.ssh/authorized_keys" || exit 6
grep -qxF $q "`$HOME/.ssh/authorized_keys" || echo $q >> "`$HOME/.ssh/authorized_keys"
echo "KEYS_OK `$HOME/.ssh/authorized_keys"
"@
    $res = Invoke-JwrRemote $Settings $sc
    if ($res.ExitCode -ne 0 -or $res.Out -notmatch 'KEYS_OK') { $r.Message = 'Installing key failed: ' + (Get-JwrAuthHint $res.Err) + " (exit $($res.ExitCode))"; Write-JwrLog $r.Message 'ERROR'; return $r }
    Write-JwrLog ("Public key added to " + (($res.Out -split "`n" | Where-Object { $_ -match 'KEYS_OK' }) -replace 'KEYS_OK ', ''))
    $chk = Invoke-JwrRemote $Settings 'echo JWR_OK' -KeyOnly
    if ($chk.Out -match 'JWR_OK') { $r.Status = 'OK'; $r.Message = 'Key login set up and verified. The password is now only a fallback.' }
    else { $r.Message = 'Key was added but key-only login still fails: ' + $chk.Err }
    Write-JwrLog $r.Message ($(if ($r.Status -eq 'OK') { 'INFO' } else { 'ERROR' }))
    $r
}

function Get-JwrRemoteListing($Settings) {
    $dir = ConvertTo-JwrShQuote $Settings.RemoteFolder
    $sc = @"
cd $dir || exit 3
echo "NOW `$(date +%s)"
find . -maxdepth 1 -type f -printf 'F\t%s\t%T@\t%f\n'
if [ -d .inprogress ]; then find .inprogress -maxdepth 1 -type f -printf 'P\t%s\t%T@\t%f\n'; fi
echo END
"@
    $res = Invoke-JwrRemote $Settings $sc 60
    if ($res.ExitCode -eq 3) { throw "Remote folder not found: $($Settings.RemoteFolder)" }
    if ($res.ExitCode -ne 0 -or $res.Out -notmatch '(?m)^END$') { throw ('Listing failed: ' + (Get-JwrAuthHint $res.Err) + " (exit $($res.ExitCode))") }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $now = 0.0; $files = @(); $inprog = @{}
    foreach ($line in ($res.Out -split "`n")) {
        if ($line -match '^NOW (\d+)') { $now = [double]$Matches[1]; continue }
        $f = $line -split "`t"
        if ($f.Count -lt 4) { continue }
        if ($f[0] -eq 'F') {
            $files += [pscustomobject]@{ Name = $f[3]; Size = [int64]$f[1]; MTime = [double]::Parse($f[2], $inv) }
        } elseif ($f[0] -eq 'P') { $inprog[$f[3]] = $true }
    }
    [pscustomobject]@{ Now = $now; Files = $files; InProgress = $inprog }
}

function Format-JwrSize([double]$b) {
    if ($b -ge 1GB) { return '{0:N2} GB' -f ($b / 1GB) }
    if ($b -ge 1MB) { return '{0:N1} MB' -f ($b / 1MB) }
    if ($b -ge 1KB) { return '{0:N0} KB' -f ($b / 1KB) }
    return ("{0:N0} B" -f $b)
}

function Set-JwrProgress([string]$Key, $Value) { if ($global:JwrState) { $global:JwrState[$Key] = $Value } }
function Test-JwrCancel { return ($global:JwrState -and $global:JwrState.Cancel) }

function Copy-JwrFile($Settings, $File, [string]$DestDir, [int64]$DoneBefore) {
    $final = Join-Path $DestDir $File.Name
    $part = "$final.part"
    if (Test-Path $part) { Remove-Item $part -Force }
    $remote = "$($Settings.User)@$($Settings.Host):$($Settings.RemoteFolder.TrimEnd('/'))/$($File.Name)"
    $argv = @(Get-JwrSshOptions $Settings) + @('-P', [string]$Settings.Port, '-p', $remote, $part)
    $p = New-JwrProcess $JwrScp $argv $Settings
    $so = $p.StandardOutput.ReadToEndAsync(); $se = $p.StandardError.ReadToEndAsync()
    $lastLen = -1L; $lastChange = Get-Date
    while (-not $p.WaitForExit(300)) {
        if (Test-JwrCancel) { try { $p.Kill() } catch {}; Start-Sleep -Milliseconds 300; Remove-Item $part -Force -ErrorAction SilentlyContinue; return 'Cancelled' }
        $len = 0L; if (Test-Path $part) { $len = (Get-Item $part).Length }
        if ($len -ne $lastLen) { $lastLen = $len; $lastChange = Get-Date }
        elseif (((Get-Date) - $lastChange).TotalSeconds -gt 90) { try { $p.Kill() } catch {}; Start-Sleep -Milliseconds 300; Remove-Item $part -Force -ErrorAction SilentlyContinue; return 'Stalled (no data for 90 s; phone went offline?)' }
        Set-JwrProgress 'DoneBytes' ($DoneBefore + $len)
    }
    $p.WaitForExit()
    $err = ($se.Result -replace "`r", '').Trim()
    $len = 0L; if (Test-Path $part) { $len = (Get-Item $part).Length }
    if ($p.ExitCode -ne 0 -or $len -ne $File.Size) {
        Remove-Item $part -Force -ErrorAction SilentlyContinue
        return "scp failed (exit $($p.ExitCode), got $len of $($File.Size) bytes): $(Get-JwrAuthHint $err)"
    }
    if (Test-Path $final) { Remove-Item $final -Force }
    Move-Item $part $final
    try { (Get-Item $final).LastWriteTimeUtc = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]($File.MTime * 1000)).UtcDateTime } catch {}
    return 'OK'
}

function Invoke-JwrSync($Settings) {
    $r = [pscustomobject]@{ Status = 'OK'; Message = ''; Media = 0; Copied = 0; AlreadyHad = 0; Recording = 0; Failed = 0; Deleted = 0; Bytes = 0L }
    Set-JwrProgress 'TotalBytes' 0L; Set-JwrProgress 'DoneBytes' 0L; Set-JwrProgress 'CurrentFile' ''
    Write-JwrLog "Sync started: $($Settings.User)@$($Settings.Host):$($Settings.RemoteFolder) -> $($Settings.DestFolder)"
    if (-not (Test-JwrPort $Settings.Host ([int]$Settings.Port))) {
        $r.Status = 'Offline'; $r.Message = 'Phone offline - nothing to do (is the hotspot on and the phone awake?)'
        Write-JwrLog $r.Message 'WARN'; return $r
    }
    try { $listing = Get-JwrRemoteListing $Settings }
    catch { $r.Status = 'Error'; $r.Message = "$($_.Exception.Message)"; Write-JwrLog $r.Message 'ERROR'; return $r }

    $exts = @(([string]$Settings.Extensions -split '[;,\s]+') | Where-Object { $_ } | ForEach-Object { '.' + $_.Trim().TrimStart('.').ToLowerInvariant() })
    $media = @($listing.Files | Where-Object { -not $_.Name.StartsWith('.') -and ($exts -contains [IO.Path]::GetExtension($_.Name).ToLowerInvariant()) })
    $r.Media = $media.Count
    $ignored = $listing.Files.Count - $media.Count
    Write-JwrLog ("Phone has {0} media file(s) ({1}); ignoring {2} non-media file(s)." -f $media.Count, (Format-JwrSize (($media | Measure-Object Size -Sum).Sum)), $ignored)

    if (-not (Test-Path $Settings.DestFolder)) { New-Item -ItemType Directory -Force -Path $Settings.DestFolder | Out-Null }
    $checkDirs = @($Settings.DestFolder) + @(([string]$Settings.AlsoCheckFolders -split ';') | ForEach-Object { $_.Trim() } | Where-Object { $_ -and (Test-Path $_) })

    $todo = @(); $verified = @()   # verified = files we have a size-matched local copy of (delete candidates)
    foreach ($f in $media) {
        if ($Settings.SkipRecording) {
            $age = $listing.Now - $f.MTime
            if ($listing.InProgress.ContainsKey($f.Name) -or $age -lt [double]$Settings.StableSeconds) {
                $r.Recording++; Write-JwrLog "Skip (still recording / modified $([int]$age)s ago): $($f.Name)"; continue
            }
        }
        $have = $null
        foreach ($d in $checkDirs) {
            $lp = Join-Path $d $f.Name
            if ((Test-Path -LiteralPath $lp) -and (Get-Item -LiteralPath $lp).Length -eq $f.Size) { $have = $lp; break }
        }
        if ($have) { $r.AlreadyHad++; $verified += [pscustomobject]@{ File = $f; Local = $have } }
        else { $todo += $f }
    }
    if ($r.AlreadyHad) { Write-JwrLog "$($r.AlreadyHad) file(s) already copied (same name + size) - skipped." }

    $total = [int64](($todo | Measure-Object Size -Sum).Sum)
    Set-JwrProgress 'TotalBytes' $total
    Write-JwrLog ("{0} new file(s) to copy ({1})." -f $todo.Count, (Format-JwrSize $total))
    $done = 0L; $i = 0
    foreach ($f in $todo) {
        $i++
        if (Test-JwrCancel) { Write-JwrLog 'Sync cancelled.' 'WARN'; $r.Status = 'Cancelled'; break }
        Set-JwrProgress 'CurrentFile' ("[{0}/{1}] {2}" -f $i, $todo.Count, $f.Name)
        $t0 = Get-Date
        $res = Copy-JwrFile $Settings $f $Settings.DestFolder $done
        if ($res -eq 'OK') {
            $sec = [Math]::Max(0.1, ((Get-Date) - $t0).TotalSeconds)
            $r.Copied++; $r.Bytes += $f.Size; $done += $f.Size
            $verified += [pscustomobject]@{ File = $f; Local = (Join-Path $Settings.DestFolder $f.Name) }
            Write-JwrLog ("Copied [{0}/{1}] {2} ({3}, {4}/s)" -f $i, $todo.Count, $f.Name, (Format-JwrSize $f.Size), (Format-JwrSize ($f.Size / $sec)))
        } elseif ($res -eq 'Cancelled') {
            Write-JwrLog "Sync cancelled during $($f.Name) (partial file removed)." 'WARN'; $r.Status = 'Cancelled'; break
        } else {
            $r.Failed++; Write-JwrLog "FAILED $($f.Name): $res" 'ERROR'
            $done += $f.Size
            if (-not (Test-JwrPort $Settings.Host ([int]$Settings.Port))) { Write-JwrLog 'Phone went offline - stopping this sync.' 'WARN'; $r.Status = 'Offline'; break }
        }
        Set-JwrProgress 'DoneBytes' $done
    }

    if ($Settings.DeleteAfterCopy -and $verified.Count -gt 0 -and $r.Status -eq 'OK') {
        $lines = @('cd ' + (ConvertTo-JwrShQuote $Settings.RemoteFolder) + ' || exit 3')
        foreach ($v in $verified) {
            $lp = (Get-Item -LiteralPath $v.Local -ErrorAction SilentlyContinue)
            if ($lp -and $lp.Length -eq $v.File.Size) {
                # deletes only if the phone copy still has exactly the verified size
                $lines += "find ./$(ConvertTo-JwrShQuote $v.File.Name) -maxdepth 0 -type f -size $($v.File.Size)c -delete -print"
            }
        }
        $lines += 'echo END'
        $res = Invoke-JwrRemote $Settings ($lines -join "`n") 120
        $gone = @($res.Out -split "`n" | Where-Object { $_ -like './*' })
        $r.Deleted = $gone.Count
        Write-JwrLog "Deleted $($gone.Count) verified file(s) from the iPhone."
        if ($res.ExitCode -ne 0) { Write-JwrLog "Delete step reported a problem: $($res.Err)" 'WARN' }
    }

    $r.Message = "{0} new copied ({1}), {2} already had, {3} still recording, {4} failed{5}." -f $r.Copied, (Format-JwrSize $r.Bytes), $r.AlreadyHad, $r.Recording, $r.Failed, $(if ($Settings.DeleteAfterCopy) { ", $($r.Deleted) deleted from phone" } else { '' })
    if ($r.Failed -gt 0 -and $r.Status -eq 'OK') { $r.Status = 'Partial' }
    Write-JwrLog "Sync finished: $($r.Message)"
    $r
}
