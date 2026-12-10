#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests: Geheimnisse des Laufs werden in der Laufausgabe der Fernbedienung maskiert (Core\HU.RemoteRun.ps1).
.NOTES
    Zielmaschine: CI (Windows PowerShell 5.1 und PowerShell 7). Kein Netz: HU.Auth ist eine Attrappe. Eigenes leeres
    APPDATA/LOCALAPPDATA. Nur kuenstliche Werte.
#>

# Erkennung zur Discovery-Zeit (DPAPI fuer die Teams-Ziele nur unter Windows)
$script:IsWin = ($PSVersionTable.PSVersion.Major -le 5) -or [bool]$IsWindows

BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('HU-Fix2628-Secrets-' + [guid]::NewGuid().ToString('N'))
    $script:OldAppData = $env:APPDATA; $script:OldLocal = $env:LOCALAPPDATA
    $env:APPDATA = Join-Path $script:TestRoot 'appdata'; $env:LOCALAPPDATA = Join-Path $script:TestRoot 'local'
    New-Item -Path $env:APPDATA, $env:LOCALAPPDATA -ItemType Directory -Force | Out-Null
    Set-StrictMode -Version 1.0
    . (Join-Path $root 'Core\HU.Remote.ps1')
    . (Join-Path $root 'Core\HU.RemoteRun.ps1')
    # Programmordner-Attrappe: HU.Auth ohne Netz, mit gespeicherten (kuenstlichen) Client-Secrets je Tenant
    $script:App = Join-Path $script:TestRoot 'app'
    New-Item -Path (Join-Path $script:App 'Core') -ItemType Directory -Force | Out-Null
    foreach ($f in 'HU.Notify.psm1', 'HU.Graph.psm1', 'HU.QSParams.ps1', 'HU.QSRuntime.ps1') { Copy-Item (Join-Path $root "Core\$f") (Join-Path $script:App 'Core') }
    Set-Content -LiteralPath (Join-Path $script:App 'Core\HU.Auth.psm1') -Encoding UTF8 -Value @'
$script:Sec = @{ a = 'Client-Geheim-A-4711xyz'; b = 'kurz7'; c = 'Zert-Fall-Geheim-999' }
function Get-GraphToken { param($TenantKey, $Settings) "tok-$TenantKey-0123456789" }
function Get-StoredCredential {
    param($TenantKey, $Settings)
    Add-Content -LiteralPath (Join-Path $env:APPDATA 'calls.txt') -Value $TenantKey
    $s = New-Object System.Security.SecureString
    foreach ($ch in "$($script:Sec[$TenantKey])".ToCharArray()) { $s.AppendChar($ch) }
    $s
}
Export-ModuleMember -Function Get-GraphToken, Get-StoredCredential
'@
    $script:Set = [pscustomobject]@{ tenants = @(
            [pscustomobject]@{ key = 'a'; displayName = 'A' },
            [pscustomobject]@{ key = 'b'; displayName = 'B' },
            [pscustomobject]@{ key = 'c'; displayName = 'C'; auth = 'certificate' }) }
    function script:New-SecState {
        $S = New-HURemoteState
        $S.Static = @{}
        $S.Tenants = @([pscustomobject]@{ key = 'a'; name = 'A' }, [pscustomobject]@{ key = 'b'; name = 'B' }, [pscustomobject]@{ key = 'c'; name = 'C' })
        return $S
    }
    function script:Get-RunText($S) { return (@($S.Lines | ForEach-Object { $_.z }) -join "`n") }
    function script:Get-RemoteLog { $f = Join-Path $script:App ('Logs\Remote\' + (Get-Date).ToString('yyyy-MM-dd') + '.log'); if (Test-Path -LiteralPath $f) { return [IO.File]::ReadAllText($f) }; return '' }
}
AfterAll {
    $env:APPDATA = $script:OldAppData; $env:LOCALAPPDATA = $script:OldLocal
    Remove-Module HU.Notify -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $script:TestRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Laufausgabe: Liste der Geheimnisse' {
    It 'nur Werte ab 8 Zeichen, ohne Doppelte, laengere zuerst; Liste und Senke zusammen' {
        $a = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        [void]$a.Add('abcdefgh'); [void]$a.Add('kurz'); [void]$a.Add('')
        $k = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        [void]$k.Add('abcdefgh-lang'); [void]$k.Add('abcdefgh')
        $l = @(Get-HURemoteSecretList $a $k)
        $l -join '|' | Should -Be 'abcdefgh-lang|abcdefgh'
        @(Get-HURemoteSecretList $null $null).Count | Should -Be 0
        Protect-HURemoteText 'x abcdefgh-lang y kurz' $l | Should -Be 'x *** y kurz'
    }
}

Describe 'Laufausgabe: Sammeln mit dem echten HU.Auth' {
    It 'Client-Secret aus dem gespeicherten Credential landet in der Senke, bei Zertifikat nicht' -Skip:(-not $script:IsWin) {
        $rootR = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
        $ps = [powershell]::Create()
        try {
            [void]$ps.AddScript({
                    param($auth, $prelude)
                    Import-Module $auth -Force -DisableNameChecking
                    $Settings = [pscustomobject]@{ credentials = [pscustomobject]@{ credentialNamePrefix = 'HUT-' }; tenants = @(
                            [pscustomobject]@{ key = 'a'; credentialName = '' },
                            [pscustomobject]@{ key = 'z'; credentialName = ''; auth = 'certificate' }) }
                    [void](Save-StoredCredential -TenantKey 'a' -SecretValue 'Echt-Gespeichert-A-0815' -Settings $Settings)
                    [void](Save-StoredCredential -TenantKey 'z' -SecretValue 'Zert-Nicht-Lesen-0815' -Settings $Settings)
                    $global:__SecretSink = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
                    . ([scriptblock]::Create($prelude))
                    Add-HURunTenantSecret 'a' 'tok-echt-0123456789'
                    Add-HURunTenantSecret 'z'
                    , @($global:__SecretSink.ToArray())
                }).AddArgument((Join-Path $rootR 'Core\HU.Auth.psm1')).AddArgument((Get-HURemoteSecretPrelude))
            $sink = @($ps.Invoke() | ForEach-Object { $_ })
        } finally { $ps.Dispose() }
        $sink | Should -Contain 'Echt-Gespeichert-A-0815'
        $sink | Should -Contain 'tok-echt-0123456789'
        $sink | Should -Not -Contain 'Zert-Nicht-Lesen-0815'
    }
}

Describe 'Laufausgabe: Snippet vom Handy' {
    It 'Client-Secret und Token des Laufs werden am Handy und in Logs\Remote maskiert; normale Ausgabe bleibt' {
        $S = New-SecState
        $code = @'
Write-Host "Geheim=Client-Geheim-A-4711xyz Ende" -ForegroundColor Green
"Tok=$Token"
"Kurz=kurz7 normal-ausgabe 12345678 T=$TenantKey"
Write-Warning "Warnung Client-Geheim-A-4711xyz"
'@
        $it = @{ Kind = 'snippet'; Name = 'Maske'; Mode = 'read'; Code = $code; Params = @() }
        Invoke-HURemoteRun $S @{ Item = $it; Tenants = @('a', 'b', 'c'); Values = @{}; By = 'Test' } $script:Set $script:App
        $txt = Get-RunText $S
        $log = Get-RemoteLog
        foreach ($x in @($txt, $log)) {
            $x | Should -Not -Match 'Client-Geheim-A-4711xyz'
            $x | Should -Not -Match 'tok-a-0123456789'
            $x | Should -Not -Match 'tok-b-0123456789'
            $x | Should -Match 'Geheim=\*\*\* Ende'
            $x | Should -Match 'Tok=\*\*\*'
            $x | Should -Match 'Kurz=kurz7 normal-ausgabe 12345678 T=a'
            $x | Should -Match 'T=c'
        }
        $S.Job.Level | Should -Be 'OK'
    }
    It 'gelesen wird nur fuer Tenants des Laufs ohne Zertifikat (keine zusaetzlichen Geheimnisse)' {
        $calls = Join-Path $env:APPDATA 'calls.txt'
        Remove-Item -LiteralPath $calls -ErrorAction SilentlyContinue
        $S = New-SecState
        $it = @{ Kind = 'snippet'; Name = 'Z'; Mode = 'read'; Code = "'nichts'"; Params = @() }
        Invoke-HURemoteRun $S @{ Item = $it; Tenants = @('b', 'c'); Values = @{}; By = 'Test' } $script:Set $script:App
        $c = @(Get-Content -LiteralPath $calls -ErrorAction SilentlyContinue)
        $c -join ',' | Should -Be 'b'
    }
    It 'Fehler beim Sammeln stoppt den Lauf nicht (HU.Auth ohne Get-StoredCredential)' {
        $app2 = Join-Path $script:TestRoot 'app2'
        New-Item -Path (Join-Path $app2 'Core') -ItemType Directory -Force | Out-Null
        Copy-Item (Join-Path $script:App 'Core\*') (Join-Path $app2 'Core') -Force
        Set-Content -LiteralPath (Join-Path $app2 'Core\HU.Auth.psm1') -Encoding UTF8 -Value "function Get-GraphToken { param(`$TenantKey, `$Settings) 'tok-x-0123456789' }`nExport-ModuleMember -Function Get-GraphToken"
        $S = New-SecState
        $it = @{ Kind = 'snippet'; Name = 'O'; Mode = 'read'; Code = "`"Tok=`$Token normal`""; Params = @() }
        Invoke-HURemoteRun $S @{ Item = $it; Tenants = @('a'); Values = @{}; By = 'Test' } $script:Set $app2
        $S.Job.Level | Should -Be 'OK'
        Get-RunText $S | Should -Match 'Tok=\*\*\* normal'
    }
    It 'Webhook-Adresse der Ziele einer Meldung wird maskiert' -Skip:(-not $script:IsWin) {
        $url = 'https://prod-12.westeurope.logic.azure.com:443/workflows/abc/triggers/manual/paths/invoke/ZIELMARKE0123456789'
        # Zieldatei direkt im Format von HU.Notify schreiben (DPAPI, aktuelles Konto) - ohne die prozessuebergreifende
        # Sperre von Set-HUNotifyTargets, die eine gleichzeitig laufende App oder ein anderer Testlauf halten kann
        Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
        $plain = [ordered]@{ v = 1; items = @([ordered]@{ Id = 't1'; Name = 'Admin'; Url = $url; Enabled = $true; Cats = @(); Created = '' }) } | ConvertTo-Json -Depth 6 -Compress
        $enc = [Convert]::ToBase64String([System.Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($plain), [Text.Encoding]::UTF8.GetBytes('HU-Notify-v1'), [System.Security.Cryptography.DataProtectionScope]::CurrentUser))
        $nd = Join-Path $env:APPDATA 'HU-MultiTenant'; New-Item -Path $nd -ItemType Directory -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $nd 'notify-targets.json'), ([ordered]@{ v = 1; scope = 'CurrentUser'; targets = $enc } | ConvertTo-Json -Depth 4 -Compress), (New-Object Text.UTF8Encoding $false))
        Import-Module (Join-Path $script:App 'Core\HU.Notify.psm1') -Force -DisableNameChecking
        @((Get-HUNotifyConfig).Targets | Where-Object { $_.Url -eq $url }).Count | Should -Be 1
        $S = New-SecState
        $it = @{ Kind = 'snippet'; Name = 'M'; Mode = 'read'; Code = "'Ziel=$url Ende'"; Params = @(); Route = @{ Name = 'M'; TargetIds = @('t1') } }
        Invoke-HURemoteRun $S @{ Item = $it; Tenants = @('a'); Values = @{}; By = 'Test' } $script:Set $script:App
        $txt = Get-RunText $S
        $txt | Should -Not -Match 'ZIELMARKE0123456789'
        $txt | Should -Match 'Ziel=\*\*\* Ende'
        (Get-RemoteLog) | Should -Not -Match 'ZIELMARKE0123456789'
    }
}
