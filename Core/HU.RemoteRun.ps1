#Requires -Version 5.1
<#
.SYNOPSIS
    Handy-Fernbedienung: Laeufe ohne Oberflaeche (Snippet, Erweiterung, Teams-Meldung) - Live-Ausgabe in den Zustand $S.
.DESCRIPTION
    Invoke-HURemoteRun laeuft in einem eigenen Hintergrund-Runspace (von UI-Remote.ps1 gestartet). Es oeffnet nie einen
    Dialog (Review 031 B2) und arbeitet je Tenant in einem frischen Runspace. Abbruch ueber $S.CancelReq.
    Jede Zeile geht in den Ringpuffer des Handys und vollstaendig in Logs\Remote\<Datum>.log.
.NOTES
    Zielmaschine: der PC, auf dem HU-MultiTenant laeuft (Windows PowerShell 5.1).
#>

# PC waehrend eines Laufs wach halten (ES_CONTINUOUS | ES_SYSTEM_REQUIRED); Aus = Normalzustand
function Set-HURemoteAwake([bool]$On) {
    try {
        if (-not ('HURemote.Power' -as [type])) {
            Add-Type -Namespace HURemote -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);' -ErrorAction Stop
        }
        [void][HURemote.Power]::SetThreadExecutionState($(if ($On) { [uint32]0x80000001 } else { [uint32]0x80000000 }))
    } catch { }
}

# Objekt -> eine Textzeile (hoechstens 6 Eigenschaften)
function ConvertTo-HURemoteLine($o) {
    if ($null -eq $o) { return '' }
    if ($o -is [string] -or $o -is [ValueType]) { return "$o" }
    return ((@($o.PSObject.Properties | Where-Object { $_.MemberType -match 'Property' } | Select-Object -First 6 | ForEach-Object { "$($_.Name): $($_.Value)" })) -join ' | ')
}

# Kennwoerter/Token in Zeilen nie ans Handy (Review 031 B17)
function Protect-HURemoteText([string]$Text, [string[]]$Secrets = @()) {
    $t = "$Text"
    foreach ($s in @($Secrets)) { if ("$s".Length -ge 8) { $t = $t.Replace("$s", '***') } }
    $t = $t -replace 'eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}', '***'   # JWT (Token)
    $t = $t -replace '(?i)((client_?secret|password|kennwort|passwort)\s*[=:]\s*)\S+', '$1***'
    return $t
}

# Geheimnisse fuer die Maske, Stand jetzt: Liste des Laufs plus was ein Kind-Runspace in seine Senke eingetragen hat.
# Nur Werte ab 8 Zeichen (kuerzere wuerden harmlosen Text zerstoeren), laengere zuerst (ein Wert kann einen anderen enthalten).
function Get-HURemoteSecretList($Secrets, $Sink = $null) {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($src in @($Secrets, $Sink)) {
        if ($null -eq $src) { continue }
        $arr = if ($src -is [System.Collections.ArrayList]) { $src.ToArray() } else { @($src) }
        foreach ($v in $arr) { $s = "$v"; if ($s.Length -ge 8 -and -not $out.Contains($s)) { $out.Add($s) } }
    }
    return [string[]]@($out | Sort-Object Length -Descending)
}

# Kind-Runspace: traegt die Geheimnisse des Laufs in seine Senke $__SecretSink ein - nur was der Lauf ohnehin braucht
# (Token des Tenants, Client-Secret des Tenants ohne Zertifikat, Webhook-Adressen der Ziele dieses Laufs). Fehler beim
# Sammeln stoppen den Lauf nie. Die Senke ist je Kind neu und leer; der Elternlauf liest sie und maskiert damit.
function Get-HURemoteSecretPrelude {
    return @'
function Add-HURunSecret { param([object[]]$Values) try { foreach ($v in @($Values)) { $s = "$v"; if ($null -ne $__SecretSink -and $s.Length -ge 8 -and -not $__SecretSink.Contains($s)) { [void]$__SecretSink.Add($s) } } } catch { } }
function Add-HURunTenantSecret {
    param([string]$Key, [string]$Token = '')
    Add-HURunSecret @($Token)
    try {
        $t = @($Settings.tenants | Where-Object { "$($_.key)" -eq $Key })[0]
        if ($t -and "$($t.auth)" -ne 'certificate' -and (Get-Command Get-StoredCredential -ErrorAction SilentlyContinue)) {
            $ss = Get-StoredCredential -TenantKey $Key -Settings $Settings -WarningAction SilentlyContinue -ErrorAction SilentlyContinue
            if ($ss -is [System.Security.SecureString]) {
                $b = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss)
                try { Add-HURunSecret @([System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($b)) } finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
            }
        }
    } catch { }
}
function Add-HURunWebhookSecret {
    param([string[]]$Ids)
    try {
        $want = @($Ids | Where-Object { "$_" })
        if (-not $want.Count -or -not (Get-Command Get-HUNotifyConfig -ErrorAction SilentlyContinue)) { return }
        foreach ($x in @((Get-HUNotifyConfig).Targets)) { if ($x -and $want -contains "$($x.Id)") { Add-HURunSecret @("$($x.Url)") } }
    } catch { }
}
'@
}

# Streams eines Runspaces seit dem letzten Mal lesen -> Zeilen
function Read-HURemoteStreams($Ps, $Out, $Pos, $S, [string]$Prefix, $Secrets, $Log, $Sink = $null) {
    # erst die Zahl der vorhandenen Eintraege, dann die Geheimnisse: was das Kind vor einer Ausgabe eintraegt, ist dabei
    $info = $Ps.Streams.Information; $w = $Ps.Streams.Warning; $e = $Ps.Streams.Error
    $nI = $info.Count; $nO = $Out.Count; $nW = $w.Count; $nE = $e.Count
    $sec = Get-HURemoteSecretList $Secrets $Sink
    $add = {
        param($txt, $lvl)
        $x = Protect-HURemoteText $txt $sec
        foreach ($ln in ("$x" -split "`r?`n")) {
            if (-not "$ln".Trim()) { continue }
            Add-HURemoteLineTo $S ("$Prefix$ln") $lvl
            if ($Log) { & $Log ("[$lvl] $Prefix$ln") }
        }
    }
    while ($Pos.Info -lt $nI) { $m = $info[$Pos.Info]; $Pos.Info++; $c = ''; try { $c = "$($m.MessageData.ForegroundColor)" } catch { }; & $add "$($m.MessageData)" $(switch -Regex ($c) { 'Green' { 'OK' } 'Yellow' { 'Warn' } 'Red' { 'Error' } default { 'Info' } }) }
    while ($Pos.Out -lt $nO) { $o = $Out[$Pos.Out]; $Pos.Out++; & $add (ConvertTo-HURemoteLine $o) 'Info' }
    while ($Pos.Warn -lt $nW) { & $add "$($w[$Pos.Warn].Message)" 'Warn'; $Pos.Warn++ }
    while ($Pos.Err -lt $nE) { $Pos.Errs++; & $add "$($e[$Pos.Err].Exception.Message)" 'Error'; $Pos.Err++ }
}

# Neue Zeilen einer Protokolldatei (Erweiterungen/Teams schreiben ueber Write-HULog)
function Read-HURemoteLogTail([string]$File, $Pos, $S, [string]$Prefix, $Secrets, $Log, $Sink = $null) {
    if (-not (Test-Path -LiteralPath $File)) { return }
    try {
        $fs = [IO.File]::Open($File, 'Open', 'Read', 'ReadWrite')
        try {
            if ($fs.Length -le $Pos.Bytes) { return }
            [void]$fs.Seek($Pos.Bytes, 'Begin')
            $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
            $txt = $sr.ReadToEnd()
            $Pos.Bytes = $fs.Length
        } finally { $fs.Dispose() }
        $sec = Get-HURemoteSecretList $Secrets $Sink   # nach dem Lesen (wie bei den Streams)
        foreach ($ln in ($txt -split "`r?`n")) {
            if (-not "$ln".Trim()) { continue }
            $lvl = if ($ln -match '\[ERROR\]') { 'Error' } elseif ($ln -match '\[WARN\]') { 'Warn' } elseif ($ln -match '\[OK\]') { 'OK' } elseif ($ln -match '\[DEBUG\]') { continue } else { 'Info' }
            if ($lvl -eq 'Error') { $Pos.Errs++ }
            # Zeitstempel/Stufe vorne weg - am Handy steht die Uhrzeit schon
            $z = Protect-HURemoteText ($ln -replace '^\[[^\]]*\]\s*\[[^\]]*\]\s*(\S+\s+)?\[[A-Z]+\]\s*', '') $sec
            Add-HURemoteLineTo $S ("$Prefix$z") $lvl
            if ($Log) { & $Log ("[$lvl] $Prefix$z") }
        }
    } catch { }
}

# Einen Kind-Runspace ausfuehren, dabei Zeilen weitergeben, Abbruch beachten. Rueckgabe: 'ok' | 'error' | 'cancel'
# $Secrets: Liste des Laufs (ArrayList); was das Kind in seine Senke eintraegt, kommt am Ende dazu (auch fuer spaetere Tenants).
function Invoke-HURemoteChild($S, [hashtable]$Vars, [string]$Script, [string]$Prefix, $Secrets, $Log, [string]$TailFile = '', [datetime]$Deadline = [datetime]::MaxValue) {
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'STA'
    $ps = $null; $res = 'ok'; $hung = $false
    $pos = @{ Info = 0; Out = 0; Warn = 0; Err = 0; Errs = 0; Bytes = 0L }
    $sink = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))   # eigene, leere Senke je Kind
    try {
        $rs.Open()
        foreach ($e in $Vars.GetEnumerator()) { $rs.SessionStateProxy.SetVariable([string]$e.Key, $e.Value) }
        $rs.SessionStateProxy.SetVariable('__SecretSink', $sink)
        $ps = [powershell]::Create(); $ps.Runspace = $rs
        [void]$ps.AddScript($Script)
        $out = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
        $inp = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
        $h = $ps.BeginInvoke($inp, $out)
        while (-not $h.IsCompleted) {
            [void]$h.AsyncWaitHandle.WaitOne(250)
            Read-HURemoteStreams $ps $out $pos $S $Prefix $Secrets $Log $sink
            if ($TailFile) { Read-HURemoteLogTail $TailFile $pos $S $Prefix $Secrets $Log $sink }
            if ($S.CancelReq -or (Get-Date) -gt $Deadline) {
                $res = 'cancel'
                # Abbruch-Marke zuerst setzen (Teams: nichts mehr senden), dem Lauf kurz Zeit geben, selbst zu enden
                if ($Vars.ContainsKey('__Cancel') -and $Vars['__Cancel']) {
                    $Vars['__Cancel']['CancelReq'] = $true
                    $w0 = Get-Date
                    while (-not $h.IsCompleted -and ((Get-Date) - $w0).TotalSeconds -lt 15) { [void]$h.AsyncWaitHandle.WaitOne(250) }
                }
                if ((Get-Date) -gt $Deadline) { Add-HURemoteLineTo $S "${Prefix}Zeitlimit erreicht - abgebrochen" 'Error' }
                try { $sh = $ps.BeginStop($null, $null); if (-not $sh.AsyncWaitHandle.WaitOne([TimeSpan]::FromSeconds(10))) { $hung = $true } } catch { }
                break
            }
        }
        if ($hung) {
            # Review 032 B11: haengt der Lauf, die Laufsperre bis zum echten Ende halten (nicht parallel weiterstarten)
            Add-HURemoteLineTo $S "${Prefix}haengt - laeuft noch, die Sperre bleibt bis zum Ende" 'Warning'
            $w = Get-Date
            while (-not $h.IsCompleted) {
                [void]$h.AsyncWaitHandle.WaitOne(1000)
                if (((Get-Date) - $w).TotalSeconds -ge 60) { $w = Get-Date; Add-HURemoteLineTo $S "${Prefix}haengt - laeuft noch" 'Warning' }
            }
            $hung = $false
        }
        if (-not $hung) {
            # Meldung ohne die technische Huelle ("Ausnahme beim Aufrufen von EndInvoke ...") - der eigentliche Grund steckt innen
            try { [void]$ps.EndInvoke($h) } catch { if ($res -ne 'cancel') { $pos.Errs++; $ex = $_.Exception; while ($ex.InnerException -and $ex -is [System.Management.Automation.MethodInvocationException]) { $ex = $ex.InnerException }; Add-HURemoteLineTo $S ("$Prefix" + (Protect-HURemoteText "$($ex.Message)" (Get-HURemoteSecretList $Secrets $sink))) 'Error' } }
            Read-HURemoteStreams $ps $out $pos $S $Prefix $Secrets $Log $sink
            if ($TailFile) { Read-HURemoteLogTail $TailFile $pos $S $Prefix $Secrets $Log $sink }
        }
        if ($res -ne 'cancel' -and $pos.Errs) { $res = 'error' }
    } catch {
        $res = 'error'; Add-HURemoteLineTo $S ("$Prefix" + (Protect-HURemoteText "$($_.Exception.Message)" (Get-HURemoteSecretList $Secrets $sink))) 'Error'
    } finally {
        if (-not $hung) { if ($ps) { $ps.Dispose() }; $rs.Dispose() }
        # Eintraege des Kindes in die Liste des Laufs uebernehmen (Fehlermeldungen danach, weitere Tenants)
        try { if ($Secrets -is [System.Collections.ArrayList]) { foreach ($v in $sink.ToArray()) { if (-not $Secrets.Contains($v)) { [void]$Secrets.Add($v) } } } } catch { }
    }
    return $res
}

<#
.SYNOPSIS
    Fuehrt einen vom Handy bestaetigten Lauf aus. $Req: @{ Item; Tenants; Values; Target; Live; By }.
    $Settings ist eine Kopie (JSON), $AppRoot der Programmordner. Ergebnis steht in $S.Job.
#>
function Invoke-HURemoteRun($S, $Req, $Settings, [string]$AppRoot, [int]$LimitMin = 60) {
    $it = $Req.Item
    $j = $S.Job
    $j.Title = "$($it.Name)"; $j.Kind = "$($it.Kind)"; $j.By = "$($Req.By)"; $j.Live = [bool]$Req.Live
    $j.Started = Get-Date; $j.Ended = $null; $j.Result = ''; $j.Level = ''; $j.Done = @()
    if ("$($it.Kind)" -eq 'intune' -and $Req.Intune) {
        $x = $Req.Intune
        $j.Title = "$(if ($x.Area -eq 'app') { 'App' } else { 'Wartung' }) '$($x.Name)': $(if ($x.Op -eq 'assign') { 'zuweisen' } else { 'Zuweisung aufheben' })"
    }
    $names = @{}; foreach ($t in @($Settings.tenants)) { if ($t -and "$($t.key)") { $names["$($t.key)"] = $(if ("$($t.displayName)") { "$($t.displayName)" } else { "$($t.key)" }) } }
    $tenants = @($Req.Tenants)
    $j.Tenants = @($tenants | ForEach-Object { $names["$_"] })
    $deadline = (Get-Date).AddMinutes($LimitMin)
    # vollstaendiges Protokoll des Laufs (Ringpuffer am Handy ist begrenzt, Review 031 B8)
    $logDir = Join-Path $AppRoot 'Logs\Remote'
    try { if (-not (Test-Path -LiteralPath $logDir)) { [void](New-Item -ItemType Directory -Path $logDir -Force) } } catch { }
    $logFile = Join-Path $logDir ((Get-Date).ToString('yyyy-MM-dd') + '.log')
    $log = { param($l) try { [IO.File]::AppendAllText($logFile, ("{0}  {1}`r`n" -f (Get-Date).ToString('HH:mm:ss'), $l), (New-Object Text.UTF8Encoding $false)) } catch { } }.GetNewClosure()
    # Geheimnisse des Laufs fuer die Maske (Handy und Logs\Remote): die Kind-Runspaces tragen ein, was sie ohnehin im
    # Speicher haben; nach dem Lauf geleert
    $secrets = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
    $S.CancelReq = $null
    Set-HURemoteAwake $true
    $ok = 0; $bad = 0; $cancel = $false
    try {
        Add-HURemoteLineTo $S "=== $($it.Name) - gestartet $(if ("$($Req.Origin)" -eq 'addon') { 'ueber Zusatzmodul' } else { "vom Handy '$($Req.By)'" })$(if ($Req.Live) { ' - ECHTER LAUF' } else { '' }) ===" 'Head'
        & $log "=== $($it.Name) ($($it.Kind)) vom Handy '$($Req.By)' $(if ($Req.Live) { 'ECHTER LAUF' } else { '' }) Tenants: $($j.Tenants -join ', ')"
        # Pflicht-Hinweis an Teams bei echtem Lauf vom Handy (Review 031 B4): an die Ziele mit "Hinweis bei Problemen" (Kategorie Jobs)
        # 2.5.3: nicht bei Laeufen eines Zusatzmoduls, die am PC freigegeben wurden, solange jemand am PC sitzt
        $addonAtPc = [bool](("$($Req.Origin)" -eq 'addon') -and $Req.AtPc)   # 064 B4a: ohne ContainsKey (Hashtable oder Objekt)
        if ($Req.Live -and $addonAtPc) { & $log 'Teams-Hinweis entfaellt: Lauf ueber Zusatzmodul, am PC freigegeben (PC und App entsperrt, Sitzung verbunden, Eingabe in den letzten 5 Minuten)' }
        if ($Req.Live -and -not $addonAtPc) {
            try {
                Import-Module (Join-Path $AppRoot 'Core\HU.Notify.psm1') -Force -DisableNameChecking -ErrorAction Stop
                Grant-HUSendApproval -Reason 'Hinweis Fernbedienung'
                # 2.5.3: von einem Zusatzmodul gestartet (am PC oder Handy freigegeben) nicht als "vom Handy" melden; Vorschau ohne doppelten Titel
                $isAddon = ("$($Req.Origin)" -eq 'addon')
                $origin = $(if ($isAddon) { 'ueber Zusatzmodul' } else { 'vom Handy' })
                $who = $(if ($isAddon) { "Gestartet ueber ein Zusatzmodul, nach Freigabe$(if ("$($Req.ApprovedBy)") { " ($($Req.ApprovedBy))" }) - am PC $env:COMPUTERNAME" } else { "Gestartet von '$($Req.By)' am PC $env:COMPUTERNAME" })
                $r = Send-HUNotify -Category Jobs -Level Warning -Source 'Fernbedienung' -Title "ECHTER LAUF $($origin): $($it.Name)" -Lines @($who, "Tenants: $($j.Tenants -join ', ')") -Preview "Tenants: $($j.Tenants -join ', ')"
                if (-not $r.Ok) { Add-HURemoteLineTo $S "Teams-Hinweis nicht gesendet: $($r.Text)" 'Warn' }
            } catch { Add-HURemoteLineTo $S "Teams-Hinweis nicht gesendet: $($_.Exception.Message)" 'Warn' }
        }
        switch ("$($it.Kind)") {
            'snippet' {
                $code = "$($it.Code)"
                foreach ($tk in $tenants) {
                    if ($S.CancelReq -or (Get-Date) -gt $deadline) { $cancel = $true; break }
                    $nm = $names["$tk"]
                    Add-HURemoteLineTo $S "--- $nm ---" 'Head'
                    $vars = @{ AppRoot = $AppRoot; Settings = ($Settings | ConvertTo-Json -Depth 20 | ConvertFrom-Json); __Code = $code; __Tk = "$tk"; __Vals = $Req.Values; __Route = $it.Route; __Name = "$($it.Name)"; __Tenants = [string[]]$tenants }
                    $r = Invoke-HURemoteChild $S $vars ((Get-HURemoteSecretPrelude) + "`n" + {
                        foreach ($m in 'HU.Auth', 'HU.Graph', 'HU.Notify') { Import-Module (Join-Path $AppRoot "Core\$m.psm1") -Force -DisableNameChecking -ErrorAction Stop }
                        . (Join-Path $AppRoot 'Core\HU.QSParams.ps1')
                        . (Join-Path $AppRoot 'Core\HU.QSRuntime.ps1')
                        # Teams nur, wenn das Snippet zu einer Meldung gehoert (deren Ziele) - sonst gesperrt
                        if ($__Route) { Grant-HUSendApproval -Reason "Handy: $__Name"; Set-HUNotifyRoute -Name $__Route.Name -TargetIds @($__Route.TargetIds) }
                        $global:TenantKey = $__Tk; $global:Schule = $__Tk; $global:Tenants = $__Tenants
                        $global:Token = Get-HUToken -Tenant $__Tk
                        Add-HURunTenantSecret $__Tk $global:Token
                        if ($__Route) { Add-HURunWebhookSecret @($__Route.TargetIds) }
                        foreach ($k in @($__Vals.Keys)) { Set-Variable -Name $k -Value $__Vals[$k] -Scope Global }
                        $sb = [scriptblock]::Create($__Code)
                        do { & $sb } while ($false)
                    }.ToString()) "" $secrets $log '' $deadline
                    $j.Done = @($j.Done) + @("$($nm): $r")
                    if ($r -eq 'ok') { $ok++ } elseif ($r -eq 'cancel') { $cancel = $true; break } else { $bad++ }
                }
            }
            'ext' {
                foreach ($tk in $tenants) {
                    if ($S.CancelReq -or (Get-Date) -gt $deadline) { $cancel = $true; break }
                    $nm = $names["$tk"]
                    Add-HURemoteLineTo $S "--- $nm ---" 'Head'
                    $tail = Join-Path ([IO.Path]::GetTempPath()) ("hu-remote-{0}.log" -f [guid]::NewGuid().ToString('N').Substring(0, 8))
                    # Probelauf nur, wenn die Erweiterung ihn kann und er am Handy angehakt ist; 'nur lesend' laeuft normal
                    $dry = [bool]($Req.Values -and $Req.Values.ContainsKey('Probelauf') -and $Req.Values['Probelauf'] -eq $true)
                    $vars = @{ AppRoot = $AppRoot; Settings = $Settings; __Tk = "$tk"; __Path = "$($it.Path)"; __Hash = "$($it.Hash)"; __Vals = $Req.Values; __Dry = $dry; __Tail = $tail }
                    $r = Invoke-HURemoteChild $S $vars ((Get-HURemoteSecretPrelude) + "`n" + {
                        foreach ($m in 'HU.Logging', 'HU.Auth', 'HU.Tenant', 'HU.Graph', 'HU.Extensions', 'HU.Excel', 'HU.Notify') { $p = Join-Path $AppRoot "Core\$m.psm1"; if (Test-Path $p) { Import-Module $p -Force -DisableNameChecking -ErrorAction Stop } }
                        Initialize-Logging -LogFilePath $__Tail -MinLevel 'INFO'
                        $ext = @(Get-AllExtensions -SearchPaths @(Join-Path $AppRoot 'Extensions') -ForceRescan | Where-Object { $_.Path -eq $__Path })[0]
                        if (-not $ext) { throw 'Erweiterung nicht gefunden' }
                        $sha = [System.Security.Cryptography.SHA256]::Create()
                        try { $h = ([BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($__Path))) -replace '-', '').ToLowerInvariant() } finally { $sha.Dispose() }
                        if ($h -ne $__Hash) { throw 'Erweiterung wurde seit der Freigabe geaendert - am PC neu freigeben' }
                        $tok = Get-GraphToken -TenantKey $__Tk -Settings $Settings
                        Add-HURunTenantSecret $__Tk $tok
                        $cp = @{}; foreach ($k in @($__Vals.Keys)) { if ($k -ne 'Probelauf') { $cp[$k] = $__Vals[$k] } }
                        $p = @{ Extension = $ext; TenantKey = $__Tk; Token = $tok; CustomParameters = $cp }
                        if ($__Dry) { $p.WhatIf = $true }
                        $res = Invoke-ExtensionScript @p
                        if ($res -and $res.PSObject.Properties['Success'] -and -not $res.Success) { throw "$($res.ErrorMessage)" }
                        foreach ($o in @($res.Output)) { if ($o -is [string] -and $o -match '\.(xlsx|html|csv)$') { Write-Host "Report am PC: $(Split-Path $o -Leaf)" -ForegroundColor Green } }
                    }.ToString()) "" $secrets $log $tail $deadline
                    Remove-Item -LiteralPath $tail -Force -ErrorAction SilentlyContinue
                    $j.Done = @($j.Done) + @("$($nm): $r")
                    if ($r -eq 'ok') { $ok++ } elseif ($r -eq 'cancel') { $cancel = $true; break } else { $bad++ }
                }
            }
            'teams' {
                $tail = Join-Path ([IO.Path]::GetTempPath()) ("hu-remote-{0}.log" -f [guid]::NewGuid().ToString('N').Substring(0, 8))
                $job = "$($it.JobJson)" | ConvertFrom-Json
                if (-not $it.FixedTenants) { $job.Tenants = @($tenants) }
                if (@($it.Params).Count) { $job.Options | Add-Member -NotePropertyName params -NotePropertyValue ([pscustomobject]$Req.Values) -Force }
                $ids = @(); if ("$($Req.Target)") { $ids = @("$($Req.Target)") }
                # eigene Abbruch-Marke je Lauf (G28): wird beim Abbruch gesetzt und nie zurueckgesetzt - auch ein
                # haengender Lauf sendet danach keine Karte mehr
                $vars = @{ AppRoot = $AppRoot; Settings = $Settings; __Job = $job; __Ids = $ids; __Tail = $tail; __Cancel = [hashtable]::Synchronized(@{ CancelReq = $false }) }
                $r = Invoke-HURemoteChild $S $vars ((Get-HURemoteSecretPrelude) + "`n" + {
                    foreach ($m in 'HU.Logging', 'HU.Auth', 'HU.Tenant', 'HU.Graph', 'HU.Intune', 'HU.SecCatalog', 'HU.Notify', 'HU.TeamsJobs') { $p = Join-Path $AppRoot "Core\$m.psm1"; if (Test-Path $p) { Import-Module $p -Force -DisableNameChecking -ErrorAction Stop } }
                    Initialize-Logging -LogFilePath $__Tail -MinLevel 'INFO'
                    Grant-HUSendApproval -Reason 'Handy: Meldung'   # Bestaetigung am Handy ist die Freigabe
                    # Maske: Client-Secrets der Tenants und Webhook-Adressen der Ziele dieser Meldung (Token sind JWT, die maskiert ohnehin)
                    foreach ($k in @($__Job.Tenants)) { Add-HURunTenantSecret "$k" }
                    Add-HURunWebhookSecret @(if (@($__Ids).Count) { $__Ids } else { @($__Job.Targets) })
                    $res = Invoke-HUTeamsJob -Job $__Job -Settings $Settings -AppRoot $AppRoot -TargetIds $__Ids -Cancel $__Cancel
                    if ($res.Success) { Write-Host "$($res.Message)" -ForegroundColor Green } else { Write-Host "$($res.Message)" -ForegroundColor Red; Write-Error "$($res.Message)" -ErrorAction Continue }
                }.ToString()) "" $secrets $log $tail $deadline
                Remove-Item -LiteralPath $tail -Force -ErrorAction SilentlyContinue
                if ($r -eq 'ok') { $ok++ } elseif ($r -eq 'cancel') { $cancel = $true } else { $bad++ }
            }
            'intune' {
                # Apps/Wartung: zuweisen oder aufheben - immer genau ein Tenant, nur mit Kuerzel + PIN bestaetigt
                $tk = "$(@($tenants)[0])"
                Add-HURemoteLineTo $S "--- $($names[$tk]) ---" 'Head'
                $tail = Join-Path ([IO.Path]::GetTempPath()) ("hu-remote-{0}.log" -f [guid]::NewGuid().ToString('N').Substring(0, 8))
                $vars = @{ AppRoot = $AppRoot; Settings = $Settings; __Tk = $tk; __X = $Req.Intune; __Tail = $tail }
                $r = Invoke-HURemoteChild $S $vars ((Get-HURemoteSecretPrelude) + "`n" + {
                    foreach ($m in 'HU.Logging', 'HU.Auth', 'HU.Tenant', 'HU.Graph', 'HU.Intune') { $p = Join-Path $AppRoot "Core\$m.psm1"; if (Test-Path $p) { Import-Module $p -Force -DisableNameChecking -ErrorAction Stop } }
                    Initialize-Logging -LogFilePath $__Tail -MinLevel 'INFO'
                    Add-HURunTenantSecret $__Tk
                    $x = $__X
                    $lbl = switch ("$($x.Kind)") { 'allDevices' { 'Alle Geraete' } 'allUsers' { 'Alle Benutzer' } 'exclude' { "Ausschluss '$($x.GroupName)'" } default { "Gruppe '$($x.GroupName)'" } }
                    $tg = @{ Kind = "$($x.Kind)"; Intent = "$($x.Intent)"; GroupId = "$($x.GroupId)"; Label = $lbl }
                    if ($x.Area -eq 'app') {
                        if ($x.Op -eq 'assign') {
                            $a = Invoke-HUIntuneGraph -TenantKey $__Tk -Settings $Settings -Endpoint "/deviceAppManagement/mobileApps/$($x.Id)"
                            $n = Set-HUAppAssignment -TenantKey $__Tk -Settings $Settings -AppId $x.Id -AppKind (Get-HUAppKindFromType "$($a.'@odata.type')") -Targets @($tg)
                            Write-Host "Zugewiesen: $lbl ($($x.Intent)) - insgesamt $n Zuweisung(en)" -ForegroundColor Green
                        } else {
                            $n = Remove-HUAppAssignments -TenantKey $__Tk -Settings $Settings -AppId $x.Id -Keys $x.Remove
                            if (-not $n) { throw 'Zuweisung nicht gefunden (schon entfernt?)' }
                            Write-Host "$n Zuweisung(en) aufgehoben" -ForegroundColor Green
                        }
                    } else {
                        if ($x.Op -eq 'assign') {
                            $sc = if ($x.Schedule) { [pscustomobject]$x.Schedule } else { [pscustomobject]@{ Type = 'daily'; Interval = 1; Time = '08:00'; Date = '' } }
                            $n = Set-HURemediationAssignment -TenantKey $__Tk -Settings $Settings -Id $x.Id -Targets @($tg) -Schedule $sc
                            Write-Host "Zugewiesen: $lbl - insgesamt $n Zuweisung(en)" -ForegroundColor Green
                        } else {
                            $n = Remove-HURemediationAssignments -TenantKey $__Tk -Settings $Settings -Id $x.Id -Keys $x.Remove
                            if (-not $n) { throw 'Zuweisung nicht gefunden (schon entfernt?)' }
                            Write-Host "$n Zuweisung(en) aufgehoben" -ForegroundColor Green
                        }
                    }
                }.ToString()) "" $secrets $log $tail $deadline
                Remove-Item -LiteralPath $tail -Force -ErrorAction SilentlyContinue
                $j.Done = @($j.Done) + @("$($names[$tk]): $r")
                if ($r -eq 'ok') { $ok++ } elseif ($r -eq 'cancel') { $cancel = $true } else { $bad++ }
                # Zwischenspeicher dieses Tenants verwerfen - die Liste am Handy zeigt dann den neuen Stand
                try { foreach ($k in @($S.ICache.Keys)) { if ("$k" -like "*|$($Req.Intune.Area)|$tk|*") { $S.ICache.Remove($k) } } } catch { }
            }
            default { Add-HURemoteLineTo $S "Unbekannte Art '$($it.Kind)'" 'Error'; $bad++ }
        }
    } catch {
        $bad++; Add-HURemoteLineTo $S "Fehler: $(Protect-HURemoteText "$($_.Exception.Message)" $secrets)" 'Error'
    } finally {
        Set-HURemoteAwake $false
        $total = @($tenants).Count; if ("$($it.Kind)" -eq 'teams') { $total = 1 }
        if ($cancel) { $j.Result = "abgebrochen ($ok von $total fertig)"; $j.Level = 'Warning' }
        elseif ($bad) { $j.Result = $(if ($ok) { "teilweise: $ok ok, $bad mit Fehler" } else { "Fehler ($bad)" }); $j.Level = 'Error' }
        else { $j.Result = $(if ("$($it.Kind)" -eq 'teams') { 'gesendet' } elseif ("$($it.Kind)" -eq 'intune') { 'erledigt' } else { "OK ($ok Tenant$(if ($ok -ne 1) { 's' }))" }); $j.Level = 'OK' }
        $j.Ended = Get-Date
        Add-HURemoteLineTo $S "=== Ende: $($j.Result) ===" $(switch ($j.Level) { 'OK' { 'OK' } 'Warning' { 'Warn' } default { 'Error' } })
        & $log "=== Ende: $($j.Result)"
        try { $secrets.Clear() } catch { }
        $S.CancelReq = $null
    }
}

<#
.SYNOPSIS
    Apps/Wartung fuer das Handy lesen (eigener Runspace, laeuft solange die Fernbedienung an ist).
    Nimmt Anfragen aus $S.IQueue und legt das Ergebnis als JSON in $S.ICache ab. Nur lesend.
#>
function Start-HURemoteIntuneWorker($S, $Settings, [string]$AppRoot) {
    foreach ($m in 'HU.Logging', 'HU.Auth', 'HU.Tenant', 'HU.Graph', 'HU.Intune', 'HU.SecCatalog') { $p = Join-Path $AppRoot "Core\$m.psm1"; if (Test-Path $p) { Import-Module $p -Force -DisableNameChecking -ErrorAction Stop } }
    $logDir = Join-Path $AppRoot 'Logs\Remote'
    try { if (-not (Test-Path -LiteralPath $logDir)) { [void](New-Item -ItemType Directory -Path $logDir -Force) } } catch { }
    try { Initialize-Logging -LogFilePath (Join-Path $logDir '{date}_Intune.log') -MinLevel 'INFO' } catch { }
    $addonLoaded = @{}   # Core-Datei eines Zusatzmoduls -> Aenderungszeit beim Laden (geaendert = neu laden)
    $purgeAt = [datetime]::MinValue
    while ($S.Run) {
        # Einmal-Ergebnisse (z.B. Kennwort), die keiner abgeholt hat, nach einer Minute verwerfen
        if ((Get-Date) -gt $purgeAt) {
            $purgeAt = (Get-Date).AddSeconds(5)
            try { foreach ($k in @($S.ICache.Keys)) { $x = $S.ICache[$k]; if ($x -and $x.Once -and $x.State -ne 'pending' -and ((Get-Date) - $x.At).TotalSeconds -gt 60) { $S.ICache.Remove($k) } } } catch { }
        }
        $q = $null
        try { if ($S.IQueue.Count) { $q = $S.IQueue.Dequeue() } } catch { $q = $null }
        if (-not $q) { Start-Sleep -Milliseconds 200; continue }
        $data = $null; $err = ''
        try {
            if ($q.Op -eq 'sec') { $data = Get-HURemoteSecData $S $Settings @($q.Keys) @($q.SevOff) @($q.AreaOff) $AppRoot }
            elseif ($q.Op -eq 'secitems') { $data = Get-HURemoteSecItems $q $Settings }
            elseif ($q.Op -eq 'addon') {
                # Zusatzmodul: Core-Datei hier (Bereich der Schleife) laden, damit ihre Funktionen bleiben; Pfad und
                # Funktionsname hat der Katalog am PC geprueft (Datei im Modulordner, Invoke-HUAddonRemote<Name>)
                $mt = (Get-Item -LiteralPath $q.Core -ErrorAction Stop).LastWriteTimeUtc
                if (-not $addonLoaded.ContainsKey($q.Core) -or $addonLoaded[$q.Core] -ne $mt) { . $q.Core; $addonLoaded[$q.Core] = $mt }
                if (-not (Get-Command $q.Fn -CommandType Function -ErrorAction SilentlyContinue)) { throw "Zusatzmodul $($q.Addon): Funktion $($q.Fn) fehlt" }
                $data = & $q.Fn -Op $q.AOp -Tenant $q.Tenant -Arg $q.Arg -Settings $Settings
            }
            elseif ($q.Op -eq 'detail') { $data = Get-HURemoteIntuneData $q $Settings } else { $data = [object[]]@(Get-HURemoteIntuneData $q $Settings) }
        }
        catch {
            $err = "$($_.Exception.Message)"
            if ($q.Op -notin 'sec', 'secitems', 'addon' -and $err -match '403|Forbidden|Authorization') { $err = 'Berechtigung fehlt (lesen: DeviceManagementApps.Read.All bzw. DeviceManagementScripts.Read.All, Group.Read.All; aendern: die ReadWrite-Rechte - am PC unter Rechte erteilen)' }
            if ($err.Length -gt 300) { $err = $err.Substring(0, 300) }
        }
        $json = ''
        if (-not $err) {
            try { $json = if ($data -is [array] -and -not $data.Count) { '[]' } else { ConvertTo-Json -InputObject $data -Depth 8 -Compress } } catch { $err = "Ergebnis nicht lesbar: $($_.Exception.Message)" }
        }
        $S.ICache[$q.Key] = @{ State = $(if ($err) { 'error' } else { 'done' }); At = (Get-Date); Data = $json; Error = $err; Once = [bool]$q.Once }
        $data = $null; $json = ''
    }
}
<#
.SYNOPSIS
    Sicherheitskatalog fuer das Handy: alle Tenants der Fernbedienung, je Regel Status, Grund, Zahl und Kurztext.
    Keine Detaillisten (Konten, Geraete, Apps) - die bleiben am PC. Fehler eines Tenants stehen nur bei diesem Tenant.
#>
function Get-HURemoteSecData($S, $Settings, [string[]]$Keys = @(), [string[]]$SevOff = @(), [string[]]$AreaOff = @(), [string]$AppRoot = '') {
    $rank = @{ Kritisch = 0; Hoch = 1; Mittel = 2; Niedrig = 3 }
    $allRules = @(Get-HUSecRules)
    # am Handy ausgeblendete Grade und Bereiche nicht pruefen (spart Zeit, v. a. Anmeldeprotokolle und Teams)
    $SevOff = @($SevOff | Where-Object { $_ }); $AreaOff = @($AreaOff | Where-Object { $_ })
    $rules = @($allRules | Where-Object { $SevOff -notcontains "$($_.Sev)" -and $AreaOff -notcontains "$($_.Area)" } | Sort-Object @{ Expression = { if ($rank.ContainsKey("$($_.Sev)")) { $rank["$($_.Sev)"] } else { 9 } } }, @{ Expression = { "$($_.Id)" } })
    $ids = @($rules | ForEach-Object { "$($_.Id)" })
    # Regeln mit Detailliste: Bezeichnung und ob Personendaten drin sind (ohne Export-Freigabe = Personendaten, dann PIN)
    foreach ($r in $rules) {
        if ($r.PSObject.Properties['Items']) { $S.SecRules["$($r.Id)"] = @{ Label = (Get-HUSecItemsLabel "$($r.Id)"); Pii = (-not (Test-HUSecItemsExport "$($r.Id)")) } }
    }
    $tenants = New-Object System.Collections.Generic.List[object]
    $cells = New-Object System.Collections.Generic.List[object]
    foreach ($t in @($S.Tenants)) {
        $k = "$($t.key)"; if (-not $k) { continue }
        if (@($Keys | Where-Object { $_ }).Count -and $Keys -notcontains $k) { continue }   # nur die am Handy gewaehlten Tenants
        $res = @(); $terr = ''
        try { $res = @(if (-not $ids.Count) { } elseif ($ids.Count -lt $allRules.Count) { Invoke-HUSecCatalog -TenantKey $k -Settings $Settings -RuleIds $ids } else { Invoke-HUSecCatalog -TenantKey $k -Settings $Settings }) }
        catch { $terr = "$($_.Exception.Message)"; if ($terr.Length -gt 200) { $terr = $terr.Substring(0, 200) } }
        $l = Get-HUSecLight -Results $res -Key $k
        $tenants.Add([ordered]@{ key = $k; name = "$($t.name)"; light = "$($l.Color)"; ok = [int]$l.Ok; checked = [int]$l.Checked; err = $terr })
        foreach ($r in @($res | Where-Object { $_.RuleId -and $_.RuleId -ne '-' })) {
            $d = "$($r.Detail)"; if ($d.Length -gt 240) { $d = $d.Substring(0, 240) + ' ...' }
            # i = nicht vollstaendig gelesen (Complete = false); das Handy rechnet damit die Ampel einer Teilauswahl wie Get-HUSecLight
            $cells.Add([ordered]@{ t = $k; r = "$($r.RuleId)"; s = "$($r.Status)"; x = "$($r.Reason)"; c = $(if ($null -ne $r.Count -and "$($r.Count)" -ne '') { [int]$r.Count } else { $null }); i = [bool]($r.PSObject.Properties['Complete'] -and $r.Complete -eq $false); d = $d })
        }
    }
    return [ordered]@{
        rules   = @($rules | ForEach-Object { $m = $S.SecRules["$($_.Id)"]; [ordered]@{ id = "$($_.Id)"; sev = "$($_.Sev)"; area = "$($_.Area)"; title = "$($_.Title)"; why = (Get-HUSecWhy "$($_.Id)"); items = $(if ($m) { "$($m.Label)" } else { '' }); pii = [bool]($m -and $m.Pii); fix = (ConvertTo-HURemoteSecFix "$($_.Id)" $AppRoot) } })
        tenants = @($tenants.ToArray())
        cells   = @($cells.ToArray())
        total   = $allRules.Count
        sevOff  = @($SevOff)
        areaOff = @($AreaOff)
    }
}
# "So behebst du es" fuers Handy: nur Text und gepruefte Microsoft-Links (Learn, festes Portal)
function ConvertTo-HURemoteSecFix([string]$RuleId, [string]$AppRoot) {
    $f = $null
    try { $f = Get-HUSecFix -RuleId $RuleId -LocalPath $(if ($AppRoot) { Join-Path $AppRoot 'Docs\Behebung.json' } else { '' }) } catch { return $null }
    if (-not $f) { return $null }
    if (-not $f.Has) { return [ordered]@{ has = $false; search = "$($f.SearchUrl)" } }
    return [ordered]@{
        has = $true; path = "$($f.Path)"; steps = @($f.Steps | ForEach-Object { "$_" }); note = "$($f.Note)"
        learn = @($f.Learn | ForEach-Object { [ordered]@{ t = "$($_.Title)"; u = "$($_.Url)" } })
        portal = "$($f.PortalUrl)"; portalName = "$($f.PortalName)"; checked = "$($f.Checked)"; old = [bool]$f.Old
    }
}
# Detailliste einer Regel (wie "Konten anzeigen" am PC) als Spalten und Zeilen; hoechstens 1000 Zeilen
function Get-HURemoteSecItems($Q, $Settings) {
    $rows = @(Get-HUSecItems -TenantKey "$($Q.Tenant)" -Settings $Settings -RuleId "$($Q.Id)")
    $rule = @(Get-HUSecRules | Where-Object { "$($_.Id)" -eq "$($Q.Id)" })[0]
    if ($rule -and $rule.PSObject.Properties['ItemsSort'] -and "$($rule.ItemsSort)") { $rows = @($rows | Sort-Object -Property "$($rule.ItemsSort)" -Descending:([bool]($rule.PSObject.Properties['ItemsDesc'] -and $rule.ItemsDesc))) }
    $cols = @(); if ($rows.Count) { $cols = @($rows[0].PSObject.Properties | ForEach-Object { "$($_.Name)" }) }
    $out = @($rows | Select-Object -First 1000 | ForEach-Object { $o = $_; , @($cols | ForEach-Object { $v = $o.$_; if ($null -eq $v) { '' } else { "$v" } }) })
    return [ordered]@{ label = (Get-HUSecItemsLabel "$($Q.Id)"); cols = $cols; rows = $out; total = $rows.Count }
}
function ConvertTo-HURemoteAsgRows($Rows) {
    return @(@($Rows) | Where-Object { $_ } | ForEach-Object {
            [ordered]@{ key = "$($_.Key)"; ziel = "$($_.Ziel)"; kind = "$($_.Kind)"
                info = $(if ($_.PSObject.Properties['Intent']) { switch ("$($_.Intent)") { 'required' { 'Erforderlich' } 'available' { 'Verfuegbar' } 'uninstall' { 'Deinstallieren' } default { "$($_.Intent)" } } } else { "$($_.Zeitplan)" }) }
        } | Sort-Object { $_.ziel })
}
function Get-HURemoteIntuneData($Q, $Settings) {
    $tk = "$($Q.Tenant)"
    switch ("$($Q.Op)") {
        'list' {
            if ($Q.Area -eq 'app') {
                return @(@(Get-HUTenantAppList -TenantKey $tk -Settings $Settings) | Sort-Object Name | ForEach-Object {
                        [ordered]@{ id = "$($_.Id)"; name = "$($_.Name)"; sub = (@("$($_.Typ)", "$($_.Version)") | Where-Object { $_ }) -join ' '; n = @($_.Assignments).Count } })
            }
            return @(@(Get-HUTenantRemediationList -TenantKey $tk -Settings $Settings) | Sort-Object Name | ForEach-Object {
                    [ordered]@{ id = "$($_.Id)"; name = "$($_.Name)"; sub = "$($_.Description)"; n = $(if ($_.AssignKnown) { @($_.Assignments).Count } else { -1 }) } })
        }
        'detail' {
            if ($Q.Area -eq 'app') {
                $a = Invoke-HUIntuneGraph -TenantKey $tk -Settings $Settings -Endpoint "/deviceAppManagement/mobileApps/$($Q.Id)"
                return [ordered]@{ id = "$($Q.Id)"; name = "$($a.displayName)"; desc = "$($a.description)"; kind = (Get-HUAppKindFromType "$($a.'@odata.type')")
                    summary = (Get-HUAppInstallSummary -TenantKey $tk -Settings $Settings -AppId $Q.Id); asg = @(ConvertTo-HURemoteAsgRows @(Get-HUAppAssignmentRows -TenantKey $tk -Settings $Settings -AppId $Q.Id)) }
            }
            $d = Get-HURemediationDetail -TenantKey $tk -Settings $Settings -Id $Q.Id
            return [ordered]@{ id = "$($Q.Id)"; name = "$($d.Name)"; desc = "$($d.Description)"; kind = 'rem'; summary = "$($d.Summary)"; asg = @(ConvertTo-HURemoteAsgRows @($d.Assignments)) }
        }
        'devices' {
            if ($Q.Area -eq 'app') {
                return @(@(Get-HUAppInstallStatus -TenantKey $tk -Settings $Settings -AppId $Q.Id) | Sort-Object Status, Geraet | ForEach-Object {
                        [ordered]@{ d = "$($_.Geraet)"; u = "$($_.Benutzer)"; s = "$($_.Status)"; x = (@("$($_.Version)", "$($_.Hinweis)") | Where-Object { $_ }) -join ' - ' } })
            }
            return @(@(Get-HURemediationRunStates -TenantKey $tk -Settings $Settings -Id $Q.Id) | Sort-Object Pruefung, Geraet | ForEach-Object {
                    [ordered]@{ d = "$($_.Geraet)"; u = "$($_.Benutzer)"; s = "$($_.Pruefung)$(if ("$($_.Reparatur)" -and "$($_.Reparatur)" -ne '-') { " / $($_.Reparatur)" })"; x = "$($_.Zeit)" } })
        }
        'groups' {
            return @(@(Get-HUTenantGroups -TenantKey $tk -Settings $Settings) | Sort-Object Name | ForEach-Object { [ordered]@{ id = "$($_.Id)"; name = "$($_.Name)"; typ = "$($_.Typ)" } })
        }
    }
    throw 'Unbekannte Abfrage'
}
