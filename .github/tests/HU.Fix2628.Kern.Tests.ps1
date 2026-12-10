#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests (Pester 5) fuer 2.6.28 Kern: Zeitlimit der Web-Aufrufe, Teilergebnis beim Paging, Tenant-Status nach 403.
.DESCRIPTION
    Ohne Netzwerk: Graph- und Web-Aufrufe sind gemockt. APPDATA und LOCALAPPDATA zeigen vor dem Laden der Module
    auf einen eigenen Temp-Ordner (HU.Notify legt beim Laden den Pfad der Teams-Ziele fest).
#>

BeforeAll {
    Set-StrictMode -Version 1.0
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:AppRoot = $root
    $script:TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('HU-Fix2628Kern-' + [guid]::NewGuid().ToString('N'))
    New-Item -Path (Join-Path $script:TestRoot 'Config') -ItemType Directory -Force | Out-Null
    $script:OldAppData = $env:APPDATA
    $script:OldLocalAppData = $env:LOCALAPPDATA
    $env:APPDATA = Join-Path $script:TestRoot 'appdata'
    $env:LOCALAPPDATA = Join-Path $script:TestRoot 'localappdata'
    New-Item -Path $env:APPDATA, $env:LOCALAPPDATA -ItemType Directory -Force | Out-Null

    Import-Module (Join-Path $root 'Core\HU.Auth.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'Core\HU.Graph.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'Core\HU.Tenant.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'Core\HU.Notify.psm1') -Force -DisableNameChecking
    $nf = & (Get-Module HU.Notify) { $script:NotifyFile }
    if (-not "$nf".StartsWith($script:TestRoot)) { throw "Teams-Ziele zeigen nicht in den Testordner ($nf) - Abbruch, damit keine echten Karten gesendet werden" }
    Import-Module (Join-Path $root 'Core\HU.TeamsJobs.psm1') -Force -DisableNameChecking

    # Seiten fuer den Paging-Mock: Endpunkt -> Antwort
    $script:Pages = @{}
    function New-TestPage([object[]]$Items, [string]$Next) {
        $o = [pscustomobject]@{ value = @($Items) }
        if ($Next) { $o | Add-Member -NotePropertyName '@odata.nextLink' -NotePropertyValue $Next }
        return $o
    }
    function New-TestFail([int]$Code) {
        return [pscustomobject]@{ IsError = $true; StatusCode = $Code; ErrorMessage = ('{0} - Testfehler' -f $Code); Endpoint = 'x'; Method = 'GET' }
    }
}

AfterAll {
    Remove-Module HU.TeamsJobs, HU.Notify, HU.Tenant, HU.Graph, HU.Auth -Force -ErrorAction SilentlyContinue
    $env:APPDATA = $script:OldAppData
    $env:LOCALAPPDATA = $script:OldLocalAppData
    Remove-Item -LiteralPath $script:TestRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Zeitlimit: jeder Web-Aufruf im Kern traegt -TimeoutSec' {
    It 'HU.Auth, HU.Graph, HU.Setup, HU.Tenant: direkt oder ueber ein Splat mit TimeoutSec, nie 0' {
        $ohne = @()
        foreach ($rel in @('Core\HU.Auth.psm1', 'Core\HU.Graph.psm1', 'Core\HU.Setup.psm1', 'Core\HU.Tenant.psm1')) {
            $tok = $null; $err = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:AppRoot $rel), [ref]$tok, [ref]$err)
            @($err).Count | Should -Be 0
            $calls = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in @('Invoke-WebRequest', 'Invoke-RestMethod', 'iwr', 'irm') }, $true)
            foreach ($c in $calls) {
                $el = @($c.CommandElements)
                $ok = $false
                for ($k = 0; $k -lt $el.Count; $k++) {
                    if ($el[$k] -is [System.Management.Automation.Language.CommandParameterAst] -and $el[$k].ParameterName -eq 'TimeoutSec') {
                        $wert = $(if ($el[$k].Argument) { "$($el[$k].Argument.Extent.Text)" } elseif ($k + 1 -lt $el.Count) { "$($el[$k + 1].Extent.Text)" } else { '' })
                        if ($wert -and $wert -ne '0') { $ok = $true }
                    }
                    elseif ($el[$k] -is [System.Management.Automation.Language.VariableExpressionAst] -and $el[$k].Splatted) {
                        # Splat: im selben Modul eine Hashtable-Zuweisung an diese Variable mit Schluessel TimeoutSec
                        $vn = $el[$k].VariablePath.UserPath
                        $asg = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.Left.VariablePath.UserPath -eq $vn }, $true)
                        foreach ($a in $asg) {
                            foreach ($h in @($a.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true))) {
                                foreach ($kv in $h.KeyValuePairs) {
                                    if ("$($kv.Item1.Extent.Text)".Trim("'", '"') -eq 'TimeoutSec' -and "$($kv.Item2.Extent.Text)".Trim() -ne '0') { $ok = $true }
                                }
                            }
                        }
                    }
                }
                if (-not $ok) { $ohne += '{0}:{1}' -f $rel, $c.Extent.StartLineNumber }
            }
        }
        $ohne -join ', ' | Should -BeNullOrEmpty
    }
    It 'Zeitlimits sind benannte Konstanten groesser 0' {
        $werte = @{}
        foreach ($rel in @('Core\HU.Auth.psm1', 'Core\HU.Graph.psm1', 'Core\HU.Setup.psm1', 'Core\HU.Tenant.psm1')) {
            $tok = $null; $err = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:AppRoot $rel), [ref]$tok, [ref]$err)
            $asg = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.Left.VariablePath.UserPath -like 'script:*TimeoutSec' }, $true)
            foreach ($a in $asg) { $werte['{0}|{1}' -f $rel, $a.Left.VariablePath.UserPath] = [int]"$($a.Right.Extent.Text)" }
        }
        $werte.Count | Should -BeGreaterOrEqual 5
        foreach ($k in $werte.Keys) { $werte[$k] | Should -BeGreaterThan 0 -Because $k }
        $werte['Core\HU.Auth.psm1|script:TokenRequestTimeoutSec'] | Should -Be 60
        $werte['Core\HU.Graph.psm1|script:GraphTimeoutSec'] | Should -Be 300
    }
    It 'Invoke-GraphRequest uebergibt das Zeitlimit an Invoke-RestMethod' {
        Mock -ModuleName HU.Graph Invoke-RestMethod { [pscustomobject]@{ value = @() } }
        $null = Invoke-GraphRequest -Token 't' -Endpoint '/users'
        Should -Invoke -ModuleName HU.Graph Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { $TimeoutSec -eq 300 }
    }
    It 'Get-GraphToken uebergibt das Zeitlimit an die Token-Anfrage' {
        $set = [pscustomobject]@{ tenants = @([pscustomobject]@{ key = 'T1'; tenantId = '00000000-0000-0000-0000-000000000001'; appId = '00000000-0000-0000-0000-000000000002'; credentialName = 'T1' }) }
        Mock -ModuleName HU.Auth Get-StoredCredential { $s = New-Object System.Security.SecureString; foreach ($ch in 'kuenstlich'.ToCharArray()) { $s.AppendChar($ch) }; $s }
        Mock -ModuleName HU.Auth Invoke-RestMethod { [pscustomobject]@{ access_token = 'a.b.c'; expires_in = 3600 } }
        Clear-TokenCache
        $null = Get-GraphToken -TenantKey 'T1' -Settings $set -ErrorAction SilentlyContinue
        Should -Invoke -ModuleName HU.Auth Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { $TimeoutSec -eq 60 }
    }
}

Describe 'Paging: unvollstaendiger Abruf gilt nie als vollstaendig' {
    # "ohne Stop" heisst: kein -ErrorAction am Aufruf. Abbrechend wirkt nur ein ausdrueckliches -ErrorAction Stop,
    # eine geerbte Voreinstellung Stop (CI-Lauf, PS7-Lauf der Erweiterungen) nicht
    BeforeEach {
        $script:Pages = @{}
        Mock -ModuleName HU.Graph Invoke-GraphRequestWithRetry { $script:Pages[$Endpoint] }
    }

    It 'alle Seiten gelesen: kein Fehler, alle Eintraege' {
        $script:Pages['/x'] = New-TestPage @(1, 2) 'https://graph.microsoft.com/v1.0/x?p=2'
        $script:Pages['https://graph.microsoft.com/v1.0/x?p=2'] = New-TestPage @(3) ''
        $ev = $null; $wv = $null
        $r = @(Invoke-GraphRequestAll -Token 't' -Endpoint '/x' -ErrorVariable ev -WarningVariable wv)
        $r.Count | Should -Be 3
        @($ev).Count | Should -Be 0
        @($wv).Count | Should -Be 0
    }
    It 'Fehler auf Seite 1 mit -ErrorAction Stop: Ausnahme' {
        $script:Pages['/x'] = New-TestFail 403
        { Invoke-GraphRequestAll -Token 't' -Endpoint '/x' -ErrorAction Stop -WarningAction SilentlyContinue } | Should -Throw '*fehlgeschlagen*403*'
    }
    It 'Fehler auf Seite 1 ohne Stop: Fehler im Fehlerkanal, Warnung bleibt, leere Liste' {
        $script:Pages['/x'] = New-TestFail 500
        $ev = $null; $wv = $null
        $r = @(Invoke-GraphRequestAll -Token 't' -Endpoint '/x' -ErrorVariable ev -WarningVariable wv -WarningAction SilentlyContinue 2>$null)
        $r.Count | Should -Be 0
        @($ev).Count | Should -Be 1
        "$(@($ev)[0].Exception.Message)" | Should -Match 'fehlgeschlagen'
        "$(@($ev)[0].FullyQualifiedErrorId)" | Should -Match 'HUGraphPagingFailed'
        @($wv).Count | Should -Be 1
    }
    It 'Fehler auf Folgeseite mit -ErrorAction Stop: Ausnahme' {
        $script:Pages['/x'] = New-TestPage @(1, 2) 'https://graph.microsoft.com/v1.0/x?p=2'
        $script:Pages['https://graph.microsoft.com/v1.0/x?p=2'] = New-TestFail 503
        { Invoke-GraphRequestAll -Token 't' -Endpoint '/x' -ErrorAction Stop -WarningAction SilentlyContinue } | Should -Throw '*unvollstaendig*Seite 2*'
    }
    It 'Fehler auf Folgeseite ohne Stop: Teilergebnis wie bisher, aber Fehler im Fehlerkanal' {
        $script:Pages['/x'] = New-TestPage @(1, 2) 'https://graph.microsoft.com/v1.0/x?p=2'
        $script:Pages['https://graph.microsoft.com/v1.0/x?p=2'] = New-TestFail 503
        $ev = $null; $wv = $null
        $r = @(Invoke-GraphRequestAll -Token 't' -Endpoint '/x' -ErrorVariable ev -WarningVariable wv -WarningAction SilentlyContinue 2>$null)
        $r.Count | Should -Be 2
        @($ev).Count | Should -Be 1
        "$(@($ev)[0].Exception.Message)" | Should -Match 'unvollstaendig'
        @($wv).Count | Should -Be 1
    }
    It 'aeussere Voreinstellung Stop, kein ausdrueckliches -ErrorAction: Teilergebnis und Fehler, keine Ausnahme' {
        $script:Pages['/x'] = New-TestPage @(1, 2) 'https://graph.microsoft.com/v1.0/x?p=2'
        $script:Pages['https://graph.microsoft.com/v1.0/x?p=2'] = New-TestFail 503
        $script:Pages['/deviceManagement/managedDevices?$top=999'] = New-TestFail 403
        # global setzen: eine Modulfunktion sieht nur ihren Modulbereich und den globalen Bereich, keine lokale Variable des Tests
        $vorher = $global:ErrorActionPreference
        $global:ErrorActionPreference = 'Stop'
        try { $erg = & {
            $ev = $null; $wv = $null; $warf = $false; $r = @()
            try { $r = @(Invoke-GraphRequestAll -Token 't' -Endpoint '/x' -ErrorVariable ev -WarningVariable wv -WarningAction SilentlyContinue 2>$null) } catch { $warf = $true }
            $warfStop = $false
            try { $null = Invoke-GraphRequestAll -Token 't' -Endpoint '/x' -ErrorAction Stop -WarningAction SilentlyContinue } catch { $warfStop = $true }
            $evGeraet = $null; $warfGeraet = $false
            try { $null = Get-ManagedDevices -Token 't' -ErrorVariable evGeraet -WarningAction SilentlyContinue 2>$null } catch { $warfGeraet = $true }
            [pscustomobject]@{ Warf = $warf; Anzahl = $r.Count; Fehler = @($ev).Count; Warnungen = @($wv).Count; WarfStop = $warfStop; WarfGeraet = $warfGeraet; FehlerGeraet = @($evGeraet).Count }
        } } finally { $global:ErrorActionPreference = $vorher }
        $erg.Warf | Should -BeFalse
        $erg.Anzahl | Should -Be 2
        $erg.Fehler | Should -Be 1
        $erg.Warnungen | Should -Be 1
        $erg.WarfStop | Should -BeTrue
        $erg.WarfGeraet | Should -BeFalse
        $erg.FehlerGeraet | Should -BeGreaterOrEqual 1
    }
    It 'Quick-Script-Stellvertreter: -ErrorAction Stop wirft, ohne Angabe kommt die Teilliste' {
        $script:Pages['/x'] = New-TestPage @(1, 2) 'https://graph.microsoft.com/v1.0/x?p=2'
        $script:Pages['https://graph.microsoft.com/v1.0/x?p=2'] = New-TestFail 503
        $qs = Join-Path $script:AppRoot 'Core\HU.QSRuntime.ps1'
        $erg = & {
            . $qs
            $warfStop = $false
            try { $null = Invoke-GraphRequestAll -Token 't' -Endpoint '/x' -ErrorAction Stop -WarningAction SilentlyContinue } catch { $warfStop = $true }
            $ev = $null
            $r = @(Invoke-GraphRequestAll -Token 't' -Endpoint '/x' -ErrorVariable ev -WarningAction SilentlyContinue 2>$null)
            [pscustomobject]@{ WarfStop = $warfStop; Anzahl = $r.Count; Fehler = @($ev).Count; Quelle = "$((Get-Command Invoke-GraphRequestAll).CommandType)|$((Get-Command Invoke-GraphRequestAll).ModuleName)" }
        }
        $erg.Quelle | Should -Be 'Function|'
        $erg.WarfStop | Should -BeTrue
        $erg.Anzahl | Should -Be 2
        $erg.Fehler | Should -BeGreaterOrEqual 1
    }
    It 'Hilfsfunktionen reichen ein ausdrueckliches -ErrorAction Stop weiter' {
        Mock -ModuleName HU.Graph Invoke-GraphRequestWithRetry { New-TestFail 403 }
        { Get-CompliancePolicies -Token 't' -ErrorAction Stop -WarningAction SilentlyContinue } | Should -Throw '*fehlgeschlagen*'
        { Get-CompliancePolicyDeviceStatuses -Token 't' -PolicyId 'p1' -ErrorAction Stop -WarningAction SilentlyContinue } | Should -Throw '*fehlgeschlagen*'
        { Get-MalwareAlerts -Token 't' -ErrorAction Stop -WarningAction SilentlyContinue } | Should -Throw '*fehlgeschlagen*'
    }
    It 'Fehlertext nennt nur den Pfad, nicht den Filter' {
        $script:Pages['/users?$filter=x eq ''a@example.invalid'''] = New-TestFail 403
        $ev = $null
        $null = Invoke-GraphRequestAll -Token 't' -Endpoint '/users?$filter=x eq ''a@example.invalid''' -ErrorAction Continue -ErrorVariable ev -WarningAction SilentlyContinue 2>$null
        "$(@($ev)[0].Exception.Message)" | Should -Match '\(/users\)'
        "$(@($ev)[0].Exception.Message)" | Should -Not -Match 'example\.invalid'
    }
    It 'MaxPages erreicht und noch eine Seite offen: Fehler' {
        $script:Pages['/x'] = New-TestPage @(1) 'https://graph.microsoft.com/v1.0/x?p=2'
        $script:Pages['https://graph.microsoft.com/v1.0/x?p=2'] = New-TestPage @(2) 'https://graph.microsoft.com/v1.0/x?p=3'
        { Invoke-GraphRequestAll -Token 't' -Endpoint '/x' -MaxPages 2 -ErrorAction Stop -WarningAction SilentlyContinue } | Should -Throw '*Grenze von 2 Seiten*'
    }
    It 'genau MaxPages Seiten ohne weitere Seite: vollstaendig, kein Fehler' {
        $script:Pages['/x'] = New-TestPage @(1) 'https://graph.microsoft.com/v1.0/x?p=2'
        $script:Pages['https://graph.microsoft.com/v1.0/x?p=2'] = New-TestPage @(2) ''
        $ev = $null
        $r = @(Invoke-GraphRequestAll -Token 't' -Endpoint '/x' -MaxPages 2 -ErrorVariable ev -WarningAction SilentlyContinue)
        $r.Count | Should -Be 2
        @($ev).Count | Should -Be 0
    }
    It 'Get-ManagedDevices reicht den Fehler weiter (Stop und Fehlervariable)' {
        $script:Pages['/deviceManagement/managedDevices?$top=999'] = New-TestFail 403
        { Get-ManagedDevices -Token 't' -ErrorAction Stop -WarningAction SilentlyContinue } | Should -Throw '*fehlgeschlagen*'
        $ev = $null
        $null = Get-ManagedDevices -Token 't' -ErrorAction SilentlyContinue -ErrorVariable ev -WarningAction SilentlyContinue
        @($ev).Count | Should -BeGreaterOrEqual 1
    }
}

Describe 'Teams-Auftraege: fehlgeschlagener Abruf ist nie "in Ordnung"' {
    BeforeAll {
        $script:Set1 = [pscustomobject]@{ tenants = @([pscustomobject]@{ key = 'T1'; displayName = 'Tenant Eins' }); ui = [pscustomobject]@{ secretWarnDays = 30 } }
    }
    BeforeEach {
        $script:Pages = @{}
        Mock -ModuleName HU.Graph Invoke-GraphRequestWithRetry { $script:Pages[$Endpoint] }
        Mock -ModuleName HU.TeamsJobs Get-GraphToken { 'a.b.c' }
        Mock -ModuleName HU.TeamsJobs Get-AppSecretExpiry { [pscustomobject]@{ Status = 'OK'; EndDate = (Get-Date).AddDays(200) } }
    }

    It 'Tages-Ampel: Folgeseite fehlgeschlagen -> Ok falsch, Fehlertext, Karte rot' {
        $ep = '/deviceManagement/managedDevices?$select=id,complianceState,lastSyncDateTime&$top=999'
        $script:Pages[$ep] = New-TestPage @([pscustomobject]@{ id = '1'; complianceState = 'compliant'; lastSyncDateTime = (Get-Date).ToUniversalTime().ToString('o') }) 'https://graph.microsoft.com/v1.0/p2'
        $script:Pages['https://graph.microsoft.com/v1.0/p2'] = New-TestFail 503
        $st = Get-HUDailyTenantStatus -TenantKey 'T1' -Settings $script:Set1 -WarningAction SilentlyContinue
        $st.Ok | Should -BeFalse
        $st.Error | Should -Match 'unvollstaendig'
        $spec = New-HUDailyCardSpec -Statuses @($st)
        $spec.Level | Should -Be 'Error'
        $spec.Rows[0].Status | Should -Be 'Error'
    }
    It 'Lizenzen: Fehler auf Seite 1 -> Ok falsch, Karte nicht "nichts zu melden"' {
        $script:Pages['/subscribedSkus'] = New-TestFail 403
        $st = Get-HULicenseStatus -TenantKey 'T1' -Settings $script:Set1 -WarningAction SilentlyContinue
        $st.Ok | Should -BeFalse
        $spec = New-HULicenseCardSpec -Statuses @($st)
        $spec | Should -Not -BeNullOrEmpty
        $spec.Level | Should -Be 'Error'
    }
    It 'Defender: Folgeseite fehlgeschlagen -> Ok falsch, Karte nicht "nichts zu melden"' {
        $ep = '/deviceManagement/managedDevices?$select=id,deviceName,partnerReportedThreatState&$top=999'
        $script:Pages[$ep] = New-TestPage @([pscustomobject]@{ id = '1'; deviceName = 'PC-1'; partnerReportedThreatState = 'secure' }) 'https://graph.microsoft.com/v1.0/p2'
        $script:Pages['https://graph.microsoft.com/v1.0/p2'] = New-TestFail 500
        $st = Get-HUDefenderStatus -TenantKey 'T1' -Settings $script:Set1 -WarningAction SilentlyContinue
        $st.Ok | Should -BeFalse
        New-HUDefenderCardSpec -Statuses @($st) | Should -Not -BeNullOrEmpty
    }
    It 'Auftrag Defender, gesendet: Exit-Code 1 und kein Erfolg, Meldung nennt den Tenant' {
        $ep = '/deviceManagement/managedDevices?$select=id,deviceName,partnerReportedThreatState&$top=999'
        $script:Pages[$ep] = New-TestFail 500
        Mock -ModuleName HU.TeamsJobs Send-HUNotify { [pscustomobject]@{ Ok = 1; Failed = 0; Text = 'A: gesendet' } }
        $r = Invoke-HUTeamsJob -Job (New-HUTeamsJob -Name 'D' -Kind Defender) -Settings $script:Set1 -AppRoot $script:TestRoot -WarningAction SilentlyContinue
        $r.Success | Should -BeFalse
        $r.Code | Should -Be 1
        $r.Message | Should -Match 'nicht lesbar: Tenant Eins'
        $r.Message | Should -Not -Match 'Nichts zu melden'
    }
    It 'Auftrag Tages-Ampel, gesendet und alles lesbar: Exit-Code 0' {
        Mock -ModuleName HU.TeamsJobs Get-HUDailyTenantStatus { [pscustomobject]@{ Key = $TenantKey; Name = $TenantKey; Ok = $true; Error = ''; Devices = 1; NonCompliant = 0; Stale = 0; StaleDays = 7; NoPolicy = 0; SecretDays = 99; SecretStatus = 'OK' } }
        Mock -ModuleName HU.TeamsJobs Send-HUNotify { [pscustomobject]@{ Ok = 1; Failed = 0; Text = 'A: gesendet' } }
        $r = Invoke-HUTeamsJob -Job (New-HUTeamsJob -Name 'A') -Settings $script:Set1 -AppRoot $script:TestRoot
        $r.Success | Should -BeTrue
        $r.Code | Should -Be 0
    }
    It 'Auftrag Tages-Ampel, ein Tenant nicht lesbar, teilweise gesendet: Code 2 mit Hinweis' {
        Mock -ModuleName HU.TeamsJobs Get-HUDailyTenantStatus { [pscustomobject]@{ Key = $TenantKey; Name = 'Tenant Eins'; Ok = $false; Error = 'Geraete: Testfehler'; Devices = 0; NonCompliant = 0; Stale = 0; StaleDays = 7; NoPolicy = 0; SecretDays = $null; SecretStatus = '' } }
        Mock -ModuleName HU.TeamsJobs Send-HUNotify { [pscustomobject]@{ Ok = 1; Failed = 1; Text = 'A: gesendet; B: 404' } }
        $r = Invoke-HUTeamsJob -Job (New-HUTeamsJob -Name 'A') -Settings $script:Set1 -AppRoot $script:TestRoot
        $r.Success | Should -BeFalse
        $r.Code | Should -Be 2
        $r.Message | Should -Match 'nicht lesbar'
    }
}

Describe 'Berichte: Lesefehler fuehren zum Abbruch statt zu falschen Aussagen' {
    BeforeAll {
        function Write-HULog { param($Message, $Level, $Tenant) }
        function Write-HULogInfo { param($Message, $Tenant) }
        function Write-HULogOK { param($Message, $Tenant) }
        function Write-HULogWarn { param($Message, $Tenant) }
        function Write-HULogError { param($Message, $Tenant) }
        function Write-HULogDebug { param($Message, $Tenant) }
        function Initialize-HUExcel { return $true }
        $ext = Join-Path $script:AppRoot 'Extensions'
        . (Join-Path $ext 'Security\Security-MFAStatusReport.ps1')
        . (Join-Path $ext 'User\User-InactiveUsersReport.ps1')
        . (Join-Path $ext 'Device\Device-StaleSyncMonitor.ps1')
        . (Join-Path $ext 'Security\Security-EnterpriseAppInventory.ps1')
    }
    BeforeEach {
        $script:Pages = @{}
        Mock -ModuleName HU.Graph Invoke-GraphRequestWithRetry { $script:Pages[($Endpoint -split '\?')[0]] }
        Mock Test-GraphPermission { $true }
    }

    It 'die sieben Berichte: jede Listenabfrage hat ein ausdrueckliches -ErrorAction' {
        $ohne = @()
        foreach ($f in @(Get-ChildItem -Path (Join-Path $script:AppRoot 'Extensions') -Recurse -Filter '*.ps1' | Where-Object { $_.Name -ne 'Template.ps1' })) {
            $tok = $null; $err = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tok, [ref]$err)
            $calls = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in @('Invoke-GraphRequestAll', 'Get-ManagedDevices', 'Get-MalwareAlerts') }, $true)
            foreach ($c in $calls) {
                $has = @($c.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -eq 'ErrorAction' }).Count
                if (-not $has) { $ohne += '{0}:{1}' -f $f.Name, $c.Extent.StartLineNumber }
            }
        }
        $ohne -join ', ' | Should -BeNullOrEmpty
    }
    It 'MFA: Fehler auf einer Folgeseite -> kein Erfolg, keine Entwarnung' {
        Mock Invoke-GraphRequestWithRetry {
            if ($Endpoint -like '*p=2*') { return (New-TestFail 503) }
            New-TestPage @([pscustomobject]@{ userPrincipalName = 'a@example.invalid'; isMfaRegistered = $true }) 'https://graph.microsoft.com/v1.0/reports/authenticationMethods/userRegistrationDetails?p=2'
        }
        $r = Invoke-MFAStatusReport -TenantKey 'T1' -Token 'a.b.c'
        $r.Success | Should -BeFalse
        $r.Error | Should -Match 'nicht vollstaendig lesbar'
    }
    It 'Inaktive Benutzer: Benutzerliste nicht lesbar -> kein Erfolg' {
        $script:Pages['/users'] = New-TestFail 403
        $r = Invoke-InactiveUsersReport -TenantKey 'T1' -Token 'a.b.c' -WarningAction SilentlyContinue
        $r.Success | Should -BeFalse
        $r.Error | Should -Match 'nicht vollstaendig lesbar'
    }
    It 'Veraltete Synchronisierung: Anmeldedaten nicht lesbar -> Abbruch statt INAKTIV' {
        $script:Pages['/deviceManagement/managedDevices'] = New-TestPage @([pscustomobject]@{ id = '1'; deviceName = 'PC-1'; userPrincipalName = 'a@example.invalid'; lastSyncDateTime = '2020-01-01T00:00:00Z' }) ''
        $script:Pages['/users'] = New-TestFail 403
        { Invoke-StaleSyncMonitor -TenantKey 'T1' -Token 'a.b.c' -WarningAction SilentlyContinue } | Should -Throw '*Anmeldedaten*nicht lesbar*'
    }
    It 'App-Inventur: Service Principals nur teilweise lesbar -> kein Erfolg' {
        Mock Invoke-GraphRequestWithRetry {
            if ($Endpoint -like '*p=2*') { return (New-TestFail 503) }
            if ($Endpoint -like '/servicePrincipals*') { return (New-TestPage @([pscustomobject]@{ id = 's1'; appId = 'a1'; displayName = 'App'; servicePrincipalType = 'Application' }) 'https://graph.microsoft.com/v1.0/servicePrincipals?p=2') }
            New-TestPage @() ''
        }
        Mock Get-Settings { [pscustomobject]@{ tenants = @([pscustomobject]@{ key = 'T1' }) } }
        $r = Invoke-EnterpriseAppInventory -TenantKey 'T1' -Token 'a.b.c'
        $r.Success | Should -BeFalse
        $r.Error | Should -Match 'nicht vollstaendig lesbar'
    }
}

Describe 'Tenant-Status: Erfolg nach 403 setzt den Rechte-Status zurueck' {
    It 'erst 403 (gelb), dann Erfolg: permissionsOk wahr' {
        Mock -ModuleName HU.Tenant Invoke-RestMethod {
            $e = [System.Exception]::new('verboten')
            $e | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode = 403 })
            throw $e
        }
        $r1 = Test-TenantConnection -TenantKey 'T9' -Token 'a.b.c'
        $r1.IsConnected | Should -BeFalse
        (Get-TenantStatus -TenantKey 'T9').permissionsOk | Should -BeFalse

        Mock -ModuleName HU.Tenant Invoke-RestMethod { [pscustomobject]@{ value = @() } }
        $r2 = Test-TenantConnection -TenantKey 'T9' -Token 'a.b.c'
        $r2.IsConnected | Should -BeTrue
        (Get-TenantStatus -TenantKey 'T9').permissionsOk | Should -BeTrue
        Should -Invoke -ModuleName HU.Tenant Invoke-RestMethod -ParameterFilter { $TimeoutSec -gt 0 }
    }
}
