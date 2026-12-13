#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests WIN-Updates 2.6.32: Fortschritt aus den Intune-Exportberichten (Abruf, Summen je Richtlinie,
    offene Geraete eines Feature-Updates) und die Verdrahtung in der Oberflaeche.
#>

BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Import-Module (Join-Path $root 'Core\HU.Intune.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'Core\HU.WinUpdate.psm1') -Force -DisableNameChecking
    $script:Ui = [IO.File]::ReadAllText((Join-Path $root 'Functions\UI-WinUpdates.ps1'))
    $script:Xaml = [IO.File]::ReadAllText((Join-Path $root 'XAML\MainWindow.xaml'))
    $script:Labels = [IO.File]::ReadAllText((Join-Path $root 'Functions\UI-Settings.ps1'))
    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop } catch { }
    try { Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop } catch { }
    # ZIP mit einer JSON-Datei wie beim Exportbericht
    $script:NewZip = {
        param([string]$Path, [string]$Json, [string]$Entry = 'Bericht_1.json')
        $fs = [IO.File]::Open($Path, [IO.FileMode]::Create)
        try {
            $z = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
            try { $e = $z.CreateEntry($Entry); $w = New-Object IO.StreamWriter($e.Open(), (New-Object Text.UTF8Encoding($false))); $w.Write($Json); $w.Dispose() } finally { $z.Dispose() }
        } finally { $fs.Dispose() }
    }
    $script:S = [pscustomobject]@{}
}

Describe 'Fortschritt: Berichtsdatei lesen' {
    It 'JSON mit values wird zu Zeilen, leeres values zu keiner Zeile' {
        $r = @(ConvertFrom-HUWuReportJson '{"columns":["PolicyId"],"values":[{"PolicyId":"p1","CountDevicesErrorStatus":2},{"PolicyId":"p2"}]}')
        $r.Count | Should -Be 2
        $r[0].PolicyId | Should -Be 'p1'
        @(ConvertFrom-HUWuReportJson '{"columns":[],"values":[]}').Count | Should -Be 0
    }
    It 'unerwartetes Format wirft' {
        { ConvertFrom-HUWuReportJson 'PolicyId,Name' } | Should -Throw '*kein JSON-Objekt*'
        { ConvertFrom-HUWuReportJson '{"x":1}' } | Should -Throw '*values*'
    }
    It 'ZIP: erste JSON-Datei wird gelesen, ohne JSON-Datei wirft es' {
        $z = Join-Path ([IO.Path]::GetTempPath()) ("HU-FT-" + [guid]::NewGuid().ToString('N') + '.zip')
        try {
            & $script:NewZip $z '{"values":[{"PolicyId":"p1"}]}'
            @(Read-HUWuReportZip $z).Count | Should -Be 1
            & $script:NewZip $z 'x' 'liesmich.txt'
            { Read-HUWuReportZip $z } | Should -Throw '*keine JSON-Datei*'
        } finally { Remove-Item -LiteralPath $z -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Fortschritt: Bericht abrufen' {
    BeforeEach {
        $script:Calls = New-Object System.Collections.Generic.List[object]
        $script:Poll = 0
        $script:Before = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'HU-Bericht-*.zip' -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
        Mock -ModuleName HU.WinUpdate Start-Sleep { }
    }
    It 'legt den Auftrag an, wartet, laedt und raeumt die Datei weg' {
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph {
            $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body })
            if ("$Method" -eq 'POST') { return [pscustomobject]@{ id = 'Job_1'; status = 'notStarted' } }
            $script:Poll++
            if ($script:Poll -lt 2) { return [pscustomobject]@{ id = 'Job_1'; status = 'inProgress' } }
            return [pscustomobject]@{ id = 'Job_1'; status = 'completed'; url = 'https://beispiel.invalid/datei.zip?sig=geheim' }
        }
        Mock -ModuleName HU.WinUpdate Invoke-WebRequest { & $script:NewZip $OutFile '{"values":[{"PolicyId":"p1","DeviceName":"PC-1"},{"PolicyId":"p1","DeviceName":"PC-2"}]}' }
        $r = @(Get-HUWuReport -TenantKey 't' -Settings $script:S -ReportName 'FeatureUpdateDeviceState' -Filter "(PolicyId eq 'p1')" -Select @('PolicyId', 'DeviceName'))
        $r.Count | Should -Be 2
        $p = @($script:Calls | Where-Object { $_.M -eq 'POST' })
        $p.Count | Should -Be 1
        $p[0].Ep | Should -Be '/deviceManagement/reports/exportJobs'
        $p[0].B.reportName | Should -Be 'FeatureUpdateDeviceState'
        $p[0].B.format | Should -Be 'json'
        $p[0].B.filter | Should -Be "(PolicyId eq 'p1')"
        @($p[0].B.select) | Should -Be @('PolicyId', 'DeviceName')
        @($script:Calls | Where-Object { $_.M -ne 'POST' })[0].Ep | Should -Be "/deviceManagement/reports/exportJobs('Job_1')"
        Should -Invoke -ModuleName HU.WinUpdate Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $TimeoutSec -gt 0 -and -not $Headers }
        $after = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'HU-Bericht-*.zip' -ErrorAction SilentlyContinue | ForEach-Object { $_.Name } | Where-Object { $script:Before -notcontains $_ })
        $after.Count | Should -Be 0
    }
    It 'ohne Filter und Auswahl stehen die Felder nicht im Auftrag' {
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); [pscustomobject]@{ id = 'J2'; status = 'completed'; url = 'https://beispiel.invalid/x.zip' } }
        Mock -ModuleName HU.WinUpdate Invoke-WebRequest { & $script:NewZip $OutFile '{"values":[]}' }
        @(Get-HUWuReport -TenantKey 't' -Settings $script:S -ReportName 'FeatureUpdatePolicyStatusSummary').Count | Should -Be 0
        $b = @($script:Calls | Where-Object { $_.M -eq 'POST' })[0].B
        $b.ContainsKey('filter') | Should -BeFalse
        $b.ContainsKey('select') | Should -BeFalse
    }
    It 'Fehler beim Laden nennt die Adresse nicht und raeumt auf' {
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { [pscustomobject]@{ id = 'J3'; status = 'completed'; url = 'https://beispiel.invalid/x.zip?sig=geheim' } }
        Mock -ModuleName HU.WinUpdate Invoke-WebRequest { throw 'Fehler bei https://beispiel.invalid/x.zip?sig=geheim nicht erreichbar' }
        $err = ''
        try { [void](Get-HUWuReport -TenantKey 't' -Settings $script:S -ReportName 'FeatureUpdatePolicyStatusSummary') } catch { $err = "$($_.Exception.Message)" }
        $err | Should -Match 'Bericht FeatureUpdatePolicyStatusSummary'
        $err | Should -Not -Match 'geheim'
        $err | Should -Not -Match 'beispiel\.invalid'
    }
    It 'Intune meldet failed: wirft, kein Download' {
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { [pscustomobject]@{ id = 'J4'; status = 'failed' } }
        Mock -ModuleName HU.WinUpdate Invoke-WebRequest { throw 'darf nicht aufgerufen werden' }
        { Get-HUWuReport -TenantKey 't' -Settings $script:S -ReportName 'FeatureUpdatePolicyStatusSummary' } | Should -Throw "*meldet 'failed'*"
        Should -Invoke -ModuleName HU.WinUpdate Invoke-WebRequest -Times 0 -Exactly
    }
    It 'ungueltiger Berichtsname und unerwartete Auftragskennung gehen nicht weiter' {
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { [pscustomobject]@{ id = "a')/x"; status = 'notStarted' } }
        Mock -ModuleName HU.WinUpdate Invoke-WebRequest { throw 'darf nicht aufgerufen werden' }
        { Get-HUWuReport -TenantKey 't' -Settings $script:S -ReportName 'Feature Update' } | Should -Throw '*ungueltig*'
        { Get-HUWuReport -TenantKey 't' -Settings $script:S -ReportName 'FeatureUpdateDeviceState' } | Should -Throw '*Auftragskennung*'
        Should -Invoke -ModuleName HU.WinUpdate Invoke-HUIntuneGraph -Times 1 -Exactly
    }
    It 'Fehlertext: Recht und Drosselung benannt, lange Texte gekuerzt' {
        Get-HUWuReportErrorText 'Graph POST x : 403 - Forbidden' | Should -Match 'Berechtigung fehlt'
        Get-HUWuReportErrorText '429 Too Many Requests' | Should -Match 'drosselt'
        (Get-HUWuReportErrorText ('x' * 500)).Length | Should -BeLessThan 170
    }
}

Describe 'Fortschritt: Zielversion und Summen' {
    BeforeAll {
        $script:Pol = { param($art, $id, $ver) [pscustomobject]@{ Tenant = 't'; Art = $art; Name = "N-$id"; Id = $id; Hinweis = ''; Fortschritt = ''; Raw = [pscustomobject]@{ id = $id; featureUpdateVersion = $ver } } }
        $script:Dev = { param($b) [pscustomobject]@{ BuildNr = $b; Id = "d$b" } }
    }
    It 'Zielversion -> Build aus der festen Liste und aus dem Katalog' {
        Get-HUWuTargetBuild 'Windows 11, version 25H2' | Should -Be 26200
        Get-HUWuTargetBuild 'Windows 10, version 22H2' | Should -Be 19045
        Get-HUWuTargetBuild 'Windows 11, version 22H2' | Should -Be 22621
        Get-HUWuTargetBuild 'Windows 11, version 26H2' | Should -Be 0
        Get-HUWuTargetBuild 'Windows 11, version 26H2' @{ 26300 = @([pscustomobject]@{ VersionName = '26H2' }); 19045 = @([pscustomobject]@{ VersionName = '22H2' }) } | Should -Be 26300
        Get-HUWuTargetBuild 'ohne Version' | Should -Be 0
    }
    It 'nicht geladen: Spalte bleibt leer' {
        $p = & $script:Pol 'Feature-Update' 'f1' 'Windows 11, version 25H2'
        Set-HUWuProgress @($p) $null @()
        $p.Fortschritt | Should -Be ''
    }
    It 'Feature-Update: offen und Fehler aus dem Bericht, auf Zielversion aus der Geraeteliste' {
        $p = & $script:Pol 'Feature-Update' 'f1' 'Windows 11, version 25H2'
        $sums = @{ 'Feature-Update' = @([pscustomobject]@{ PolicyId = 'f1'; CountDevicesInProgressStatus = 393; CountDevicesErrorStatus = 2; CountDevicesSuccessStatus = 0 }) }
        Set-HUWuProgress @($p) $sums @((& $script:Dev 26200), (& $script:Dev 26300), (& $script:Dev 26100), (& $script:Dev 19045))
        $p.Fortschritt | Should -Be 'offen 393, Fehler 2; im Tenant auf 25H2 oder neuer: 2 von 4'
    }
    It 'Richtlinie fehlt im Bericht: keine Daten statt 0' {
        $p = & $script:Pol 'Feature-Update' 'f9' 'Windows 11, version 25H2'
        Set-HUWuProgress @($p) @{ 'Feature-Update' = @() } @()
        $p.Fortschritt | Should -Be 'keine Daten im Bericht'
    }
    It 'Bericht nicht lesbar: der Grund steht in der Spalte' {
        $p = & $script:Pol 'Treiber-Update' 'd1' ''
        Set-HUWuProgress @($p) @{ 'Treiber-Update' = 'Berechtigung fehlt (x)' } @()
        $p.Fortschritt | Should -Be 'nicht lesbar: Berechtigung fehlt (x)'
    }
    It 'Treiber-Richtlinie und Expedite: fertig, laeuft, Fehler, abgebrochen nur wenn vorhanden' {
        $d = & $script:Pol 'Treiber-Update' 'd1' ''; $e = & $script:Pol 'Expedite' 'e1' ''
        $sums = @{ 'Treiber-Update' = @([pscustomobject]@{ PolicyId = 'd1'; CountDevicesSuccessStatus = 6; CountDevicesInProgressStatus = 61; CountDevicesErrorStatus = 2; CountDevicesCancelledStatus = 0 })
            'Expedite' = @([pscustomobject]@{ PolicyId = 'e1'; CountDevicesSuccessStatus = 1; CountDevicesInProgressStatus = 0; CountDevicesErrorStatus = 0; CountDevicesCancelledStatus = 3 }) }
        Set-HUWuProgress @($d, $e) $sums @()
        $d.Fortschritt | Should -Be 'fertig 6, laeuft 61, Fehler 2'
        $e.Fortschritt | Should -Be 'fertig 1, laeuft 0, Fehler 0, abgebrochen 3'
    }
    It 'Update-Ring bekommt keinen Fortschritt, ein zweiter Aufruf haengt nichts an' {
        $r = & $script:Pol 'Update-Ring' 'r1' ''; $p = & $script:Pol 'Feature-Update' 'f1' 'Windows 11, version 25H2'
        $sums = @{ 'Feature-Update' = @([pscustomobject]@{ PolicyId = 'f1'; CountDevicesInProgressStatus = 1; CountDevicesErrorStatus = 0 }); 'Update-Ring' = @() }
        Set-HUWuProgress @($r, $p) $sums @(); $a = "$($p.Fortschritt)"
        Set-HUWuProgress @($r, $p) $sums @()
        $r.Fortschritt | Should -Be ''
        $p.Fortschritt | Should -Be $a
        $p.Hinweis | Should -Be ''
    }
    It 'Zusammenfassung ueber Tenants: ein Tenant nur Text, mehrere mit Namen' {
        $mk = { param($t, $f) [pscustomobject]@{ Tenant = $t; Art = 'Feature-Update'; Name = 'F'; Einstellung = 'x'; Pause = ''; Zuweisung = 'z'; Hinweis = ''; Fortschritt = $f } }
        $one = @(Get-HUWuPolicyGroups @([pscustomobject]@{ Policies = @((& $mk 'a' 'offen 1, Fehler 0')) }) @{ a = 'Schule A' })
        $one[0].Fortschritt | Should -Be 'offen 1, Fehler 0'
        $two = @(Get-HUWuPolicyGroups @([pscustomobject]@{ Policies = @((& $mk 'a' 'offen 1, Fehler 0')) }, [pscustomobject]@{ Policies = @((& $mk 'b' '')) }, [pscustomobject]@{ Policies = @((& $mk 'c' 'offen 5, Fehler 1')) }) @{ a = 'Schule A'; b = 'Schule B'; c = 'Schule C' })
        $two[0].Fortschritt | Should -Be 'Schule A: offen 1, Fehler 0 | Schule C: offen 5, Fehler 1'
    }
}

Describe 'Fortschritt: offene Geraete' {
    It 'bekannte Zustaende deutsch, Version und Sync aus der Geraeteliste, kein Alarm bei 0' {
        $r = [pscustomobject]@{ PolicyId = 'f1'; DeviceId = 'ABC-1'; DeviceName = 'PC-1'; AggregateState = 'InProgress'; AggregateState_loc = 'In progress'; CurrentDeviceUpdateStatus = 2; CurrentDeviceUpdateStatus_loc = 'Offering'
            CurrentDeviceUpdateSubstatus = 4; CurrentDeviceUpdateSubstatus_loc = 'Offer ready'; FeatureUpdateVersion = 'Windows 11, version 26H2'; LatestAlertMessage = 0; LatestAlertMessage_loc = ''; LatestAlertRecommendedAction = 0; EventDateTimeUTC = '2026-10-28 17:29:22.0000000' }
        $x = ConvertTo-HUWuProgressRow 'Schule A' 'Profil' $r @{ 'abc-1' = [pscustomobject]@{ Geraet = 'PC-EINS'; Version = 'Windows 11 25H2 (26200)'; LetzterSync = '2026-12-13 09:00' } }
        $x.Tenant | Should -Be 'Schule A'
        $x.Geraet | Should -Be 'PC-EINS'
        $x.Zustand | Should -Be 'offen'
        $x.Schritt | Should -Be 'angeboten / Angebot bereit'
        $x.'Version jetzt' | Should -Be 'Windows 11 25H2 (26200)'
        $x.Ziel | Should -Be 'Windows 11, version 26H2'
        $x.'Stand vom' | Should -Be '2026-10-28'
        $x.'Letzter Sync' | Should -Be '2026-12-13 09:00'
        $x.Alarm | Should -Be ''
        $x.Empfehlung | Should -Be ''
        @($x.PSObject.Properties.Name) | Should -Not -Contain 'Benutzer'
    }
    It 'unbekannte Zustaende bleiben, wie Intune sie nennt; Geraet nicht mehr in Intune; Alarm mit Empfehlung' {
        $r = [pscustomobject]@{ DeviceId = 'zzz'; DeviceName = 'PC-9'; AggregateState = 'Paused'; AggregateState_loc = 'Paused by admin'; CurrentDeviceUpdateStatus = 9; CurrentDeviceUpdateStatus_loc = 'Something new'
            CurrentDeviceUpdateSubstatus = 37; CurrentDeviceUpdateSubstatus_loc = 'Not supported'; LatestAlertMessage = 12; LatestAlertMessage_loc = 'Safeguard hold'; LatestAlertMessageDescription = 3; LatestAlertMessageDescription_loc = 'Treiber blockiert'
            LatestAlertRecommendedAction = 5; LatestAlertRecommendedAction_loc = 'Treiber aktualisieren'; EventDateTimeUTC = '' }
        $x = ConvertTo-HUWuProgressRow 'T' 'P' $r @{}
        $x.Geraet | Should -Be 'PC-9'
        $x.Zustand | Should -Be 'Paused by admin'
        $x.Schritt | Should -Be 'Something new / Geraet nicht geeignet'
        $x.'Version jetzt' | Should -Be 'nicht mehr in Intune'
        $x.Alarm | Should -Be 'Safeguard hold: Treiber blockiert'
        $x.Empfehlung | Should -Be 'Treiber aktualisieren'
        $x.'Stand vom' | Should -Be ''
    }
    It 'Sortierung: Fehler, abgebrochen, offen, fertig' {
        $mk = { param($z, $g) [pscustomobject]@{ Tenant = 'T'; Geraet = $g; Zustand = $z } }
        $s = @(Get-HUWuProgressSorted @((& $mk 'offen' 'b'), (& $mk 'fertig' 'a'), (& $mk 'Fehler' 'z'), (& $mk 'abgebrochen' 'c'), (& $mk 'offen' 'a')))
        (@($s | ForEach-Object { "$($_.Zustand)-$($_.Geraet)" }) -join ',') | Should -Be 'Fehler-z,abgebrochen-c,offen-a,offen-b,fertig-a'
    }
    It 'der Geraetebericht fragt keinen Benutzer ab' {
        $sel = @(Get-HUWuDeviceStateSelect)
        $sel | Should -Contain 'DeviceId'
        $sel | Should -Not -Contain 'UPN'
    }
}

Describe 'Fortschritt: Oberflaeche' {
    It 'beide Knoepfe haben einen Hilfetext' {
        $script:Xaml | Should -Match 'x:Name="btnWuProgress" Content="Fortschritt laden"[^>]*ToolTip="[^"]{40,}"'
        $script:Xaml | Should -Match 'x:Name="btnWuDevices" Content="Offene Geraete zeigen \.\.\."[^>]*ToolTip="[^"]{40,}"'
    }
    It 'Knoepfe sind verdrahtet, der Auftrag hat eine Bezeichnung' {
        $script:Ui | Should -Match '\[''btnWuProgress''\]\.Add_Click\(\{ Start-HUWuProgress \}\)'
        $script:Ui | Should -Match '\[''btnWuDevices''\]\.Add_Click\(\{ Start-HUWuProgressDevices \}\)'
        $script:Labels | Should -Match "'WuProgress'\s+= '"
    }
    It 'offene Geraete nur beim Feature-Update, die Kennung muss eine GUID sein' {
        $script:Ui | Should -Match '\[''btnWuDevices''\]\.Visibility = \$\(if \(\$g\.Art -eq ''Feature-Update''\)'
        $m = [regex]::Match($script:Ui, '(?s)function Start-HUWuProgressDevices \{.*?\r?\n\}')
        $m.Success | Should -BeTrue
        $m.Value | Should -Match '-match ''\^\[0-9a-fA-F\]\{8\}'
        $m.Value.IndexOf('-match ''^[0-9a-fA-F]{8}') | Should -BeLessThan $m.Value.IndexOf('PolicyId eq')
    }
    It 'der Berichtsabruf laeuft nicht im Auftrag der Aenderungen (kein Angebot eines Schreibrechts)' {
        foreach ($fn in 'Start-HUWuProgress', 'Start-HUWuProgressDevices') {
            $m = [regex]::Match($script:Ui, "(?s)function $fn \{.*?\r?\n\}")
            $m.Success | Should -BeTrue
            $m.Value | Should -Match "Start-HUJob -Name 'WuProgress'"
            $m.Value | Should -Not -Match 'Request-HUMissingRight'
            $m.Value | Should -Not -Match 'ReadWrite'
        }
    }
    It 'die Spalte Fortschritt gibt es erst, wenn etwas geladen ist' {
        $script:Ui | Should -Match 'if \(\$prog\) \{ \$o\[''Fortschritt''\] = '
    }
}
