#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests: gesperrtes Handy (drei falsche PINs) bekommt keine Inhalte mehr und kann nichts abbrechen (Core\HU.Remote.ps1).
.NOTES
    Zielmaschine: CI (Windows PowerShell 5.1 und PowerShell 7). Ohne Webserver, eigenes leeres APPDATA/LOCALAPPDATA.
#>

BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('HU-Fix2628-Lock-' + [guid]::NewGuid().ToString('N'))
    $script:OldAppData = $env:APPDATA; $script:OldLocal = $env:LOCALAPPDATA
    $env:APPDATA = Join-Path $script:TestRoot 'appdata'; $env:LOCALAPPDATA = Join-Path $script:TestRoot 'local'
    New-Item -Path $env:APPDATA, $env:LOCALAPPDATA -ItemType Directory -Force | Out-Null
    Set-StrictMode -Version 1.0
    . (Join-Path $root 'Core\HU.Remote.ps1')
    $script:Secret = 'NUTZDATEN-XYZ'
    function script:New-LockState {
        $S = New-HURemoteState
        $S.Static = @{}
        $S.Tenants = @([pscustomobject]@{ key = 'a'; name = 'A' }, [pscustomobject]@{ key = 'b'; name = 'B' })
        $S.Pair = @{ Code = '123456'; Until = (Get-Date).AddMinutes(5); Fails = 0; Locked = $false }
        $S.CatalogJson = '{"items":[{"id":"00000000000000a1","name":"' + $script:Secret + '"}],"tenants":[],"targets":[]}'
        $S.CatVer = 7
        $S.Intune = $true; $S.Sec = $true
        $S.PushKey = 'BPublicKeyForTests'
        Add-HURemoteLineTo $S "Zeile mit $($script:Secret)" 'Info'
        $S.Job.Running = $true; $S.Job.Title = "Lauf $($script:Secret)"; $S.Job.Started = Get-Date
        $S.Busy = "Am PC $($script:Secret)"
        $done = @{ State = 'done'; At = (Get-Date); Data = ('[{"name":"' + $script:Secret + '"}]'); Error = '' }
        $S.ICache['list|app|a|'] = $done.Clone()
        $S.ICache['sec|a,b|s:|a:'] = $done.Clone()
        return $S
    }
    function script:Invoke-LockReq($S, [string]$Method, [string]$Path, $Body = $null, [string]$Tok = '', [hashtable]$Query = @{}) {
        $b = if ($null -ne $Body) { $Body | ConvertTo-Json -Depth 5 -Compress } else { '' }
        $r = Get-HURemoteResponse $S @{ Method = $Method; Path = $Path; Body = $b; Ip = '1.0.0.1'; Host = 'pc:8444'; Origin = ''; Auth = $(if ($Tok) { "Bearer $Tok" } else { '' }); Query = $Query }
        $j = $null; try { $j = $r.Text | ConvertFrom-Json } catch { }
        return [pscustomobject]@{ Code = $r.Code; J = $j; Text = "$($r.Text)" }
    }
    function script:Get-PairToken($S) { return (Invoke-LockReq $S POST '/api/pair' @{ code = '123456'; name = 'Test' }).J.token }
    function script:Set-DevLock($S, [bool]$On) { foreach ($d in @($S.Devices.Values)) { $d.Locked = $On } }
    function script:Assert-Locked($R) {
        $R.Code | Should -Be 403
        $R.J.ok | Should -BeFalse
        $R.J.error | Should -Match 'gesperrt'
        $R.Text | Should -Not -Match $script:Secret
        (@($R.J.PSObject.Properties | ForEach-Object { $_.Name }) | Sort-Object) -join ',' | Should -Be 'error,ok' -Because 'nur ok und error, keine Nutzdaten'
    }
}
AfterAll {
    $env:APPDATA = $script:OldAppData; $env:LOCALAPPDATA = $script:OldLocal
    Remove-Item -LiteralPath $script:TestRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Gesperrtes Handy: /api/state' {
    It 'nicht gesperrt: Zeilen, Lauf und seq wie bisher' {
        $S = New-LockState; $t = Get-PairToken $S
        $r = Invoke-LockReq $S GET '/api/state' -Tok $t -Query @{ since = '0' }
        $r.Code | Should -Be 200
        $r.J.locked | Should -BeFalse
        @($r.J.lines).Count | Should -Be 1
        $r.J.job.running | Should -BeTrue
        $r.J.seq | Should -Be 1
        $r.Text | Should -Match $script:Secret
    }
    It 'gesperrt: 200 mit locked, ohne Zeilen, Lauf, busy und seq' {
        $S = New-LockState; $t = Get-PairToken $S; Set-DevLock $S $true
        $r = Invoke-LockReq $S GET '/api/state' -Tok $t -Query @{ since = '0' }
        $r.Code | Should -Be 200
        $r.J.ok | Should -BeTrue
        $r.J.locked | Should -BeTrue
        $r.J.device | Should -Be 'Test'
        $r.J.catVer | Should -Be 7
        @($r.J.lines).Count | Should -Be 0
        $r.J.busy | Should -Be ''
        @($r.J.job.PSObject.Properties).Count | Should -Be 0
        $r.J.PSObject.Properties['seq'] | Should -BeNullOrEmpty
        $r.Text | Should -Not -Match $script:Secret
    }
    It 'gesperrt: wiederholtes Nachfragen fuehrt nicht zur IP-Sperre (Hinweis bleibt sichtbar)' {
        $S = New-LockState; $t = Get-PairToken $S; Set-DevLock $S $true
        1..12 | ForEach-Object { [void](Invoke-LockReq $S GET '/api/state' -Tok $t) }
        1..12 | ForEach-Object { [void](Invoke-LockReq $S GET '/api/catalog' -Tok $t) }
        $r = Invoke-LockReq $S GET '/api/state' -Tok $t
        $r.Code | Should -Be 200
        $r.J.locked | Should -BeTrue
    }
}

Describe 'Gesperrtes Handy: Lesewege ohne Inhalte' {
    It 'catalog: nicht gesperrt mit Eintraegen, gesperrt abgelehnt' {
        $S = New-LockState; $t = Get-PairToken $S
        $r = Invoke-LockReq $S GET '/api/catalog' -Tok $t
        $r.Code | Should -Be 200; $r.Text | Should -Match $script:Secret
        Set-DevLock $S $true
        Assert-Locked (Invoke-LockReq $S GET '/api/catalog' -Tok $t)
    }
    It 'intune: nicht gesperrt aus dem Zwischenspeicher, gesperrt abgelehnt und nichts angefordert' {
        $S = New-LockState; $t = Get-PairToken $S
        $r = Invoke-LockReq $S POST '/api/intune' @{ op = 'list'; area = 'app'; tenant = 'a' } $t
        $r.Code | Should -Be 200; $r.Text | Should -Match $script:Secret
        Set-DevLock $S $true
        Assert-Locked (Invoke-LockReq $S POST '/api/intune' @{ op = 'list'; area = 'app'; tenant = 'a' } $t)
        Assert-Locked (Invoke-LockReq $S POST '/api/intune' @{ op = 'groups'; tenant = 'b' } $t)
        $S.IQueue.Count | Should -Be 0
    }
    It 'sec: nicht gesperrt aus dem Zwischenspeicher, gesperrt abgelehnt und nichts angefordert' {
        $S = New-LockState; $t = Get-PairToken $S
        $r = Invoke-LockReq $S POST '/api/sec' @{ tenants = @('a', 'b') } $t
        $r.Code | Should -Be 200; $r.Text | Should -Match $script:Secret
        Set-DevLock $S $true
        Assert-Locked (Invoke-LockReq $S POST '/api/sec' @{ tenants = @('a', 'b') } $t)
        Assert-Locked (Invoke-LockReq $S POST '/api/sec' @{ tenants = @('a'); force = $true } $t)
        $S.IQueue.Count | Should -Be 0
    }
}

Describe 'Gesperrtes Handy: Abbrechen und Push' {
    It 'cancel: nicht gesperrt angenommen, gesperrt abgelehnt ohne Abbruch' {
        $S = New-LockState; $t = Get-PairToken $S
        (Invoke-LockReq $S POST '/api/cancel' @{ confirm = $true } $t).Code | Should -Be 202
        $S.CancelReq | Should -Not -BeNullOrEmpty
        $S.CancelReq = $null
        Set-DevLock $S $true
        Assert-Locked (Invoke-LockReq $S POST '/api/cancel' @{ confirm = $true } $t)
        $S.CancelReq | Should -BeNullOrEmpty
        # verraet auch nicht, ob etwas laeuft
        $S.Job.Running = $false
        Assert-Locked (Invoke-LockReq $S POST '/api/cancel' @{ confirm = $true } $t)
    }
    It 'push eintragen: nicht gesperrt angenommen, gesperrt abgelehnt' {
        $ep = 'https://fcm.googleapis.com/fcm/send/abcdef'
        $S = New-LockState; $t = Get-PairToken $S
        (Invoke-LockReq $S POST '/api/push' @{ endpoint = $ep } $t).Code | Should -Be 200
        (@($S.Devices.Values)[0]).PushEndpoint | Should -Be $ep
        $S2 = New-LockState; $t2 = Get-PairToken $S2; Set-DevLock $S2 $true
        Assert-Locked (Invoke-LockReq $S2 POST '/api/push' @{ endpoint = $ep } $t2)
        "$((@($S2.Devices.Values)[0]).PushEndpoint)" | Should -Be ''
    }
    It 'gesperrt erlaubt bleibt: Push-Zustand lesen, Push ausschalten, entkoppeln (verringern nur den Zugriff)' {
        $S = New-LockState; $t = Get-PairToken $S
        (@($S.Devices.Values)[0]).PushEndpoint = 'https://fcm.googleapis.com/fcm/send/abcdef'
        Set-DevLock $S $true
        $g = Invoke-LockReq $S GET '/api/push' -Tok $t
        $g.Code | Should -Be 200; $g.J.on | Should -BeTrue
        (Invoke-LockReq $S POST '/api/push/off' @{} $t).Code | Should -Be 200
        "$((@($S.Devices.Values)[0]).PushEndpoint)" | Should -Be ''
        (Invoke-LockReq $S POST '/api/unpair' @{} $t).Code | Should -Be 200
        $S.Devices.Count | Should -Be 0
        # neu koppeln geht nur mit offenem Kopplungsfenster am PC (Code gilt einmal)
        (Invoke-LockReq $S POST '/api/pair' @{ code = '123456' }).Code | Should -Be 409
    }
}
