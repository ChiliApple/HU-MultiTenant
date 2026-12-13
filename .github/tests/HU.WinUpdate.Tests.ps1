#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests fuer Core\HU.WinUpdate.psm1 (2.6.3): Build -> Version, Patchstand aus dem Katalog, Ringe/Profile, Uebersicht.
#>

BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Import-Module (Join-Path $root 'Core\HU.Intune.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'Core\HU.WinUpdate.psm1') -Force -DisableNameChecking
    $rev = { param($b, $u, $d) [pscustomobject]@{ osBuild = [pscustomobject]@{ buildNumber = $b; updateBuildRevision = $u }; releaseDateTime = $d } }
    $script:Items = @(
        [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; displayName = '2026.10 B'; classification = 'security'; releaseDateTime = '2026-10-14T00:00:00Z'; productRevisions = @((& $rev 26200 7000 '2026-10-14T00:00:00Z'), (& $rev 26100 7000 '2026-10-14T00:00:00Z')) }
        [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; displayName = '2026.09 B'; classification = 'security'; releaseDateTime = '2026-09-09T00:00:00Z'; productRevisions = @((& $rev 26200 6800 '2026-09-09T00:00:00Z')) }
        [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; displayName = '2026.06 B'; classification = 'security'; releaseDateTime = '2026-06-10T00:00:00Z'; productRevisions = @((& $rev 26200 6000 '2026-06-10T00:00:00Z')) }
        [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; displayName = '2026.10 D'; classification = 'nonSecurity'; releaseDateTime = '2026-10-28T00:00:00Z'; productRevisions = @((& $rev 26200 7100 '2026-10-28T00:00:00Z')) }
        [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsFeatureUpdateCatalogItem'; displayName = '25H2' }
    )
}

Describe 'Windows-Updates: Version und Patchstand' {
    It 'Build -> Version' {
        (Get-HUWuBuildInfo '10.0.26200.6899').Label | Should -Be 'Windows 11 25H2 (26200)'
        (Get-HUWuBuildInfo '10.0.26100.1').Version | Should -Be '24H2'
        (Get-HUWuBuildInfo '10.0.19045.5000').Product | Should -Be 'Windows 10'
        (Get-HUWuBuildInfo '10.0.27000.1').Label | Should -Be 'Windows 11 Build 27000 (Vorschau oder unbekannt)'
        (Get-HUWuBuildInfo '10.0.20348.1').Label | Should -Be 'Windows Server 2022 (20348)'
        (Get-HUWuBuildInfo '').Label | Should -Be 'unbekannt'
    }
    It 'Name neuer Versionen kommt aus dem Katalog (z. B. 26H2)' {
        $it = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; classification = 'security'; releaseDateTime = '2026-10-14T00:00:00Z'
            productRevisions = @([pscustomobject]@{ versionName = '26H2'; productName = 'Windows 11'; releaseDateTime = '2026-10-14T00:00:00Z'; osBuild = [pscustomobject]@{ buildNumber = 26300; updateBuildRevision = 9700 } }) }
        $c = ConvertFrom-HUWuCatalog @($it)
        (Get-HUWuBuildInfo '10.0.26300.9700' $c).Label | Should -Be 'Windows 11 26H2 (26300)'
        (Get-HUWuBuildInfo '10.0.26300.9700').Label | Should -Match 'Vorschau'
    }
    It 'Katalog: nur Qualitaets-Updates, je Build neueste zuerst' {
        $c = ConvertFrom-HUWuCatalog $script:Items
        @($c[26200]).Count | Should -Be 4
        @($c[26200])[0].Ubr | Should -Be 7100
        @($c[26100]).Count | Should -Be 1
    }
    It 'Patchstand: Anzahl neuerer Sicherheitsupdates (0 aktuell, 1 zurueck, 2+ veraltet)' {
        $c = ConvertFrom-HUWuCatalog $script:Items
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.26200.7000') $c | Should -Be 'aktuell'
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.26200.7100') $c | Should -Be 'aktuell'
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.26200.6850') $c | Should -Be 'zurueck'
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.26200.6000') $c | Should -Be 'veraltet'
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.22631.1') $c | Should -Be 'unbekannt'
        Get-HUWuLatestText $c 26200 | Should -Be '26200.7000 vom 14.10.2026'
    }
    It 'Patchstand: zwei Revisionen im selben Update zaehlen als ein Update' {
        $r2 = { param($b, $u) [pscustomobject]@{ osBuild = [pscustomobject]@{ buildNumber = $b; updateBuildRevision = $u }; releaseDateTime = '2026-11-10T18:00:00Z' } }
        $its = @(
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = 'nov'; displayName = '2026.11 B'; classification = 'security'; releaseDateTime = '2026-11-10T18:00:00Z'; productRevisions = @((& $r2 26200 9911), (& $r2 26200 9974)) }
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = 'okt'; displayName = '2026.10 B'; classification = 'security'; releaseDateTime = '2026-10-13T00:00:00Z'; productRevisions = @((& $r2 26200 9711)) }
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = 'sep-oob'; displayName = '2026.09 OOB'; classification = 'security'; releaseDateTime = '2026-09-14T00:00:00Z'; productRevisions = @((& $r2 26200 9448), (& $r2 26200 9457)) }
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = 'nov-d'; displayName = '2026.11 D'; classification = 'nonSecurity'; releaseDateTime = '2026-11-19T18:00:00Z'; productRevisions = @((& $r2 26200 10075)) }
        )
        $c = ConvertFrom-HUWuCatalog $its
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.26200.9911') $c | Should -Be 'aktuell'
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.26200.9974') $c | Should -Be 'aktuell'
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.26200.10075') $c | Should -Be 'aktuell'
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.26200.9818') $c | Should -Be 'zurueck'
        Get-HUWuMissingCount (Get-HUWuBuildInfo '10.0.26200.9818') $c | Should -Be 1
        Get-HUWuMissingCount (Get-HUWuBuildInfo '10.0.26200.9448') $c | Should -Be 2
        Get-HUWuMissingCount (Get-HUWuBuildInfo '10.0.26200.9445') $c | Should -Be 3
        Get-HUWuLatestText $c 26200 | Should -Be '26200.9911 bzw. .9974 vom 10.11.2026'
    }
    It 'Patchstand: ueberlappende Revisionslinien (Nachschub liegt unter der hohen Linie des Updates davor)' {
        $r2 = { param($u, $d) [pscustomobject]@{ osBuild = [pscustomobject]@{ buildNumber = 26200; updateBuildRevision = $u }; releaseDateTime = $d } }
        $mk = { param($id, $cls, $d, $revs) [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = $id; displayName = $id; classification = $cls; releaseDateTime = $d; productRevisions = $revs } }
        $its = @(
            (& $mk 'dez-oob-d' 'nonSecurity' '2026-12-11T00:00:00Z' @((& $r2 10253 '2026-12-11T00:00:00Z')))
            (& $mk 'dez-oob' 'security' '2026-12-11T00:00:00Z' @((& $r2 10187 '2026-12-10T00:00:00Z'), (& $r2 10188 '2026-12-11T00:00:00Z'), (& $r2 10251 '2026-12-10T00:00:00Z')))
            (& $mk 'dez' 'security' '2026-12-08T00:00:00Z' @((& $r2 10185 '2026-12-08T00:00:00Z'), (& $r2 10248 '2026-12-08T00:00:00Z')))
            (& $mk 'nov' 'security' '2026-11-10T00:00:00Z' @((& $r2 9911 '2026-11-10T00:00:00Z'), (& $r2 9974 '2026-11-10T00:00:00Z')))
            (& $mk 'okt' 'security' '2026-10-13T00:00:00Z' @((& $r2 9711 '2026-10-13T00:00:00Z')))
        )
        $c = ConvertFrom-HUWuCatalog $its
        $n = { param($u) Get-HUWuMissingCount (Get-HUWuBuildInfo "10.0.26200.$u") $c }
        # beide Linien des Dezember-Updates: dasselbe Update, der Nachschub fehlt
        (& $n 10185) | Should -Be 1
        (& $n 10248) | Should -Be 1
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.26200.10248') $c | Should -Be 'zurueck'
        # Nachschub auf beiden Linien und das Update darueber: aktuell
        foreach ($u in 10187, 10188, 10251, 10253) { (& $n $u) | Should -Be 0 }
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.26200.10251') $c | Should -Be 'aktuell'
        # November auf beiden Linien: zwei fehlen
        (& $n 9911) | Should -Be 2
        (& $n 9974) | Should -Be 2
        (& $n 9711) | Should -Be 3
        # unter allen Revisionen des Katalogs: alle fehlen
        (& $n 9000) | Should -Be 4
        Get-HUWuLatestText $c 26200 | Should -Be '26200.10187 bzw. .10251 vom 10.12.2026'
    }
    It 'Patchstand: ohne Datum im Katalog gilt die Reihenfolge der Revisionen' {
        $r2 = { param($u) [pscustomobject]@{ osBuild = [pscustomobject]@{ buildNumber = 26200; updateBuildRevision = $u } } }
        $its = @(
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = 'a'; classification = 'security'; productRevisions = @((& $r2 100)) }
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = 'b'; classification = 'security'; productRevisions = @((& $r2 200)) }
        )
        $c = ConvertFrom-HUWuCatalog $its
        Get-HUWuMissingCount (Get-HUWuBuildInfo '10.0.26200.200') $c | Should -Be 0
        Get-HUWuMissingCount (Get-HUWuBuildInfo '10.0.26200.150') $c | Should -Be 1
        Get-HUWuMissingCount (Get-HUWuBuildInfo '10.0.26200.50') $c | Should -Be 2
    }
    It 'Support: Windows 10 22H2 abgelaufen mit ESU-Hinweis, Ausreisser im Katalog zaehlt nicht' {
        $r2 = { param($b, $u, $d) [pscustomobject]@{ osBuild = [pscustomobject]@{ buildNumber = $b; updateBuildRevision = $u }; releaseDateTime = $d } }
        $its = @(
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = 'esu'; displayName = '2026.11 B'; classification = 'security'; releaseDateTime = '2026-11-10T18:00:00Z'; productRevisions = @((& $r2 19045 7846 '2026-11-10T18:00:00Z')) }
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = 'alt'; displayName = '2025.07 B'; classification = 'security'; releaseDateTime = '2025-07-08T00:00:00Z'; productRevisions = @((& $r2 19045 6093 '2025-07-08T00:00:00Z'), (& $r2 19045 8026 '2025-07-08T00:00:00Z')) }
        )
        $c = ConvertFrom-HUWuCatalog $its
        Get-HUWuLatestText $c 19045 | Should -Be '19045.7846 vom 10.11.2026'
        Get-HUWuPatchState (Get-HUWuBuildInfo '10.0.19045.7846') $c | Should -Be 'aktuell'
        $dev = [pscustomobject]@{ Version = (Get-HUWuBuildInfo '10.0.19045.7846').Label; BuildNr = 19045; Patchstand = 'aktuell'; OhneSync = $false }
        $inv = [pscustomobject]@{ Tenant = 'a'; Catalog = $c; Devices = @($dev) }
        @(Get-HUWuMatrix @($inv) @{} ([datetime]'2026-11-27'))[0].Support | Should -Be 'abgelaufen (Updates nur mit ESU)'
        @(Get-HUWuMatrix @($inv) @{} ([datetime]'2025-09-01'))[0].Support | Should -Be 'laeuft'
    }
    It 'Update-Ring: Aufschub, Pause, Neustart-Pruefung' {
        $o = [pscustomobject]@{ id = 'r1'; displayName = 'Ring'; qualityUpdatesDeferralPeriodInDays = 3; featureUpdatesDeferralPeriodInDays = 14; deadlineForQualityUpdatesInDays = 2; deadlineForFeatureUpdatesInDays = 7
            installationSchedule = [pscustomobject]@{ activeHoursStart = '07:00:00.0000000'; activeHoursEnd = '15:00:00.0000000' }; skipChecksBeforeRestart = $true
            qualityUpdatesPaused = $true; qualityUpdatesPauseExpiryDateTime = '2026-10-30T10:00:00Z'; featureUpdatesPaused = $false }
        $r = ConvertTo-HUWuPolicyRow -Tenant 't' -Art 'Update-Ring' -O $o -Asg @([pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget' } }) -Names @{} -Now ([datetime]'2026-10-28')
        $r.Einstellung | Should -Match 'Aufschub Qualitaet 3 T\., Feature 14 T\.; Frist Qualitaet 2 T\., Feature 7 T\.'
        $r.Einstellung | Should -Match 'aktive Zeit 07:00-15:00'
        $r.Pause | Should -Match '^Qualitaet bis 30\.10\.'
        $r.Hinweis | Should -Match 'Neustart-Pruefung'
        $r.Hinweis | Should -Match 'Qualitaet-Pause endet'
        $r.Zuweisung | Should -Be 'Alle Geraete'
    }
    It 'Feature-Update: Zielversion und Zuweisung ueber Gruppennamen' {
        $o = [pscustomobject]@{ id = 'f1'; displayName = 'Auf 25H2'; featureUpdateVersion = 'Windows 11, version 25H2'; endOfSupportDate = '2028-10-10T00:00:00Z' }
        $r = ConvertTo-HUWuPolicyRow -Tenant 't' -Art 'Feature-Update' -O $o -Asg @([pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'g1' } }) -Names @{ g1 = 'Schueler-NB' }
        $r.Einstellung | Should -Match 'Zielversion: Windows 11, version 25H2'
        $r.Zuweisung | Should -Be 'Schueler-NB'
        (ConvertTo-HUWuPolicyRow -Tenant 't' -Art 'Feature-Update' -O $o -Asg @() -Names @{}).Zuweisung | Should -Be 'nicht zugewiesen'
    }
    It 'Uebersicht und Kurzfassung' {
        $c = ConvertFrom-HUWuCatalog $script:Items
        $mk = { param($v, $p, $stale) [pscustomobject]@{ Version = (Get-HUWuBuildInfo $v).Label; BuildNr = (Get-HUWuBuildInfo $v).Build; Patchstand = $p; OhneSync = $stale } }
        $i1 = [pscustomobject]@{ Tenant = 'a'; Catalog = $c; Devices = @((& $mk '10.0.26200.7000' 'aktuell' $false), (& $mk '10.0.26200.6000' 'veraltet' $true), (& $mk '10.0.26100.7000' 'aktuell' $false)) }
        $i2 = [pscustomobject]@{ Tenant = 'b'; Catalog = $c; Devices = @((& $mk '10.0.26200.7000' 'aktuell' $false)) }
        $m = @(Get-HUWuMatrix @($i1, $i2) @{ a = 'Schule A'; b = 'Schule B' })
        # je Tenant und Version eine Zeile; Tenant ohne Geraete der Version hat keine Zeile
        $m.Count | Should -Be 3
        $m[0].Version | Should -Be 'Windows 11 25H2 (26200)'
        $m[0].Tenant | Should -Be 'Schule A'; $m[0].TenantKey | Should -Be 'a'
        $m[0].Geraete | Should -Be 2; $m[0].Aktuell | Should -Be 1; $m[0].'Kein Sync' | Should -Be 1
        $m[1].Tenant | Should -Be 'Schule B'; $m[1].Geraete | Should -Be 1; $m[1].Aktuell | Should -Be 1
        $m[2].Tenant | Should -Be 'Schule A'; $m[2].Version | Should -Match '26100'
        @(Get-HUWuMatrix @($i1) @{} ([datetime]'2026-11-01'))[0].Support | Should -Be 'laeuft'
        @(Get-HUWuMatrix @($i1) @{} ([datetime]'2027-06-01'))[0].Support | Should -Be 'abgelaufen'
        $s = Get-HUWuSummary $i1
        $s.Total | Should -Be 3; $s.Old | Should -Be 1; $s.Stale | Should -Be 1
    }
    It 'Treiber: Zeile, Status, Kategorie und Zusammenfassung ueber Tenants' {
        $d1 = [pscustomobject]@{ id = 'x1'; name = 'Intel Grafik'; version = '31.0.1'; manufacturer = 'Intel'; driverClass = 'Display'; category = 'recommended'; approvalStatus = 'needsReview'; applicableDeviceCount = 120; releaseDateTime = '2026-10-01T00:00:00Z' }
        $d2 = [pscustomobject]@{ id = 'y1'; name = 'Intel Grafik'; version = '31.0.1'; manufacturer = 'Intel'; driverClass = 'Display'; category = 'recommended'; approvalStatus = 'approved'; applicableDeviceCount = 80; deployDateTime = '2026-10-20T00:00:00Z' }
        $r1 = ConvertTo-HUWuDriverRow -Tenant 'a' -ProfileId 'p1' -ProfileName 'Treiber' -D $d1
        $r1.Status | Should -Be 'pruefen'; $r1.Kategorie | Should -Be 'empfohlen'; $r1.Geraete | Should -Be 120; $r1.Datum | Should -Be '2026-10-01'
        $r2 = ConvertTo-HUWuDriverRow -Tenant 'b' -ProfileId 'p2' -ProfileName 'Treiber' -D $d2
        $r2.Ab | Should -Be '20.10.2026'
        $m = @(Get-HUWuDriverMatrix @([pscustomobject]@{ Tenant = 'a'; Drivers = @($r1) }, [pscustomobject]@{ Tenant = 'b'; Drivers = @($r2) }) @{ a = 'A'; b = 'B' })
        $m.Count | Should -Be 1
        $m[0].A | Should -Be '120 (pruefen)'
        $m[0].B | Should -Be '80 (freigegeben)'
        $m[0].Geraete | Should -Be 200
        @(Get-HUWuDriverMatrix @([pscustomobject]@{ Tenant = 'a'; Drivers = @($r1) }) @{} { param($d) $d.Status -eq 'freigegeben' }).Count | Should -Be 0
    }
    It 'Treiber-Richtlinie ohne meldende Geraete gibt einen Hinweis' {
        $o = [pscustomobject]@{ id = 'p1'; displayName = 'Treiber Auto'; approvalType = 'automatic'; deploymentDeferralInDays = 3; deviceReporting = 0; newUpdates = 0 }
        $r = ConvertTo-HUWuPolicyRow -Tenant 't' -Art 'Treiber-Update' -O $o -Asg @() -Names @{}
        $r.Einstellung | Should -Match 'automatisch'
        $r.Hinweis | Should -Match 'Keine Geraete melden'
    }
    It 'Beitritt als Text' {
        ConvertTo-HUWuJoinText 'azureADJoined' | Should -Be 'Entra'
        ConvertTo-HUWuJoinText 'azureADRegistered' | Should -Be 'nur registriert'
        ConvertTo-HUWuJoinText '' | Should -Be 'unbekannt'
    }
}

Describe 'Windows-Updates: aendern (Schritt 2)' {
    BeforeAll {
        $script:Calls = New-Object System.Collections.Generic.List[object]
        $script:Bk = Join-Path ([IO.Path]::GetTempPath()) ("HU-WU-" + [guid]::NewGuid().ToString('N'))
    }
    AfterAll { Remove-Item -LiteralPath $script:Bk -Recurse -Force -ErrorAction SilentlyContinue }
    It 'Zuweisung ergaenzen und entfernen: liest, ersetzt gleiches Ziel, schreibt die ganze Liste' {
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { @([pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'G1' } }, [pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget' } }) }
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); $null }
        $n = Set-HUWuAssignment -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Update-Ring' -Id 'r1' -Add @([pscustomobject]@{ Kind = 'group'; GroupId = 'g2' }) -RemoveKeys @('allDevices|') -BackupRoot $script:Bk
        $n | Should -Be 2
        $c = $script:Calls[-1]
        $c.Ep | Should -Be '/deviceManagement/deviceConfigurations/r1/assign'
        $c.M | Should -Be 'POST'
        @($c.B.assignments).Count | Should -Be 2
        @($c.B.assignments)[0].'@odata.type' | Should -Be '#microsoft.graph.deviceConfigurationAssignment'
        @($c.B.assignments | ForEach-Object { $_.target.groupId }) | Should -Contain 'g2'
    }
    It 'Feature-Update: Alle Geraete wird abgelehnt (nur Gruppen)' {
        { Set-HUWuAssignment -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Feature-Update' -Id 'f1' -Add @([pscustomobject]@{ Kind = 'allDevices' }) } | Should -Throw '*Geraetegruppen*'
    }
    It 'Einstellungen: vorher sichern, PATCH mit @odata.type' {
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ($Method -eq 'GET') { [pscustomobject]@{ id = 'r1'; deadlineForQualityUpdatesInDays = $null } } }
        $f = Set-HUWuSettings -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Update-Ring' -Id 'r1' -Changes @{ deadlineForQualityUpdatesInDays = 3 } -BackupRoot $script:Bk
        Test-Path -LiteralPath $f | Should -BeTrue
        $p = $script:Calls[-1]
        $p.M | Should -Be 'PATCH'
        $p.B.'@odata.type' | Should -Be '#microsoft.graph.windowsUpdateForBusinessConfiguration'
        $p.B.deadlineForQualityUpdatesInDays | Should -Be 3
    }
    It 'Rollout: sofort = keine Einstellung, gestaffelt mit Ende und Abstand' {
        ConvertTo-HUWuRollout @{ Mode = 'now' } | Should -BeNullOrEmpty
        $r = ConvertTo-HUWuRollout @{ Mode = 'gradual'; Start = [datetime]'2026-11-02'; End = [datetime]'2026-11-16'; Interval = 7 }
        $r.offerIntervalInDays | Should -Be 7
        $r.offerEndDateTimeInUTC | Should -Match '^2026-11-1[56]T'
    }
    It 'Treiber freigeben: executeAction mit Datum' {
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); [pscustomobject]@{ value = [pscustomobject]@{ successfulDriverIds = @('d1') } } }
        $r = Invoke-HUWuDriverAction -TenantKey 't' -Settings ([pscustomobject]@{}) -ProfileId 'p1' -Action approve -DriverIds @('d1') -Date ([datetime]'2026-10-28')
        @($r.successfulDriverIds) | Should -Be @('d1')
        $script:Calls[-1].Ep | Should -Be '/deviceManagement/windowsDriverUpdateProfiles/p1/executeAction'
        $script:Calls[-1].B.actionName | Should -Be 'approve'
        $script:Calls[-1].B.deploymentDate | Should -Match '^2026-10-2[78]T'
    }
    It 'Profile ueber Tenants zusammenfassen' {
        $a = [pscustomobject]@{ Tenant = 'a'; Art = 'Update-Ring'; Name = 'Ring'; Einstellung = 'x'; Pause = ''; Zuweisung = 'Alle Geraete'; Hinweis = ''; Id = '1'; AsgList = @() }
        $b = [pscustomobject]@{ Tenant = 'b'; Art = 'Update-Ring'; Name = 'ring'; Einstellung = 'y'; Pause = ''; Zuweisung = 'Alle Geraete'; Hinweis = ''; Id = '2'; AsgList = @() }
        $g = @(Get-HUWuPolicyGroups @([pscustomobject]@{ Policies = @($a) }, [pscustomobject]@{ Policies = @($b) }) @{ a = 'A'; b = 'B' })
        $g.Count | Should -Be 1
        $g[0].Tenants | Should -Be 'A, B'
        $g[0].Einstellung | Should -Match 'verschieden'
        @($g[0].Items).Count | Should -Be 2
    }

    It 'Treiber-Richtlinie: 0 melden wird durch Treiberliste korrigiert' {
        InModuleScope HU.WinUpdate {
            $row = [pscustomobject]@{ Id = 'p1'; Einstellung = 'manuell; 0 Geraet(e) melden'; Hinweis = 'Keine Geraete melden - x' }
            Update-HUWuDriverPolicyRow $row @([pscustomobject]@{ ProfilId = 'p1'; Geraete = 7 }, [pscustomobject]@{ ProfilId = 'p2'; Geraete = 99 })
            $row.Hinweis | Should -Be ''
            $row.Einstellung | Should -Be 'manuell; 1 Treiber, bis 7 betroffene Geraete'
        }
    }

    It 'Neuer Ring: Feature-Aufschub 0, aktive Zeit im Graph-Format' {
        $b = New-HUWuRingBody -Name 'R' -QualityDeferral 3 -QualityDeadline 3 -FeatureDeadline 7 -Grace 2 -ActiveStart '7:00' -ActiveEnd '15:00' -UserPause $false
        $b.featureUpdatesDeferralPeriodInDays | Should -Be 0
        $b.installationSchedule.activeHoursStart | Should -Be '07:00:00.0000000'
        $b.installationSchedule.activeHoursEnd | Should -Be '15:00:00.0000000'
        $b.userPauseAccess | Should -Be 'disabled'
        $b.skipChecksBeforeRestart | Should -BeFalse
        $b.allowWindows11Upgrade | Should -BeFalse   # 074 B10
        (New-HUWuRingBody -Name 'R' -QualityDeferral 3 -QualityDeadline 3 -FeatureDeadline 7 -Grace 2 -ActiveStart '7:00' -ActiveEnd '15:00' -UserPause $false -AllowWin11 $true).allowWindows11Upgrade | Should -BeTrue
        { New-HUWuRingBody -Name 'R' -QualityDeferral 3 -QualityDeadline 3 -FeatureDeadline 7 -Grace 2 -ActiveStart '25:00' -ActiveEnd '15:00' -UserPause $false } | Should -Throw
    }

    It 'Sichern/Importieren: Verwaltungsfelder weg, Pause aus, alter Zeitraum weg, Datei wieder lesbar' {
        $now = [datetime]'2026-10-28'
        $ring = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsUpdateForBusinessConfiguration'; id = 'x'; displayName = 'R'; version = 3; qualityUpdatesPaused = $true; qualityUpdatesDeferralPeriodInDays = 3; createdDateTime = '2024-01-01'; 'assignments@odata.context' = 'y' }
        $feat = [pscustomobject]@{ id = 'f'; displayName = 'F'; featureUpdateVersion = 'Windows 11, version 25H2'; rolloutSettings = [pscustomobject]@{ offerStartDateTimeInUTC = '2025-01-01T00:00:00Z' }; endOfSupportDate = '2027-10-01' }
        $rows = @([pscustomobject]@{ Tenant = 'a'; Art = 'Update-Ring'; Name = 'R'; Raw = $ring }, [pscustomobject]@{ Tenant = 'b'; Art = 'Update-Ring'; Name = 'R'; Raw = $ring }, [pscustomobject]@{ Tenant = 'a'; Art = 'Feature-Update'; Name = 'F'; Raw = $feat })
        $doc = New-HUWuExportDoc $rows @{ a = 'A' } $now
        @($doc.Items).Count | Should -Be 2
        $b = $doc.Items[0].Body
        $b.ContainsKey('id') | Should -BeFalse
        $b.ContainsKey('version') | Should -BeFalse
        $b.ContainsKey('assignments@odata.context') | Should -BeFalse
        $b.qualityUpdatesPaused | Should -BeFalse
        $doc.Items[1].Body.ContainsKey('rolloutSettings') | Should -BeFalse
        $doc.Items[1].Body.ContainsKey('endOfSupportDate') | Should -BeFalse
        $f = Join-Path ([IO.Path]::GetTempPath()) "wu-test-$([guid]::NewGuid()).json"
        try {
            [IO.File]::WriteAllText($f, ($doc | ConvertTo-Json -Depth 20))
            $r = @(Read-HUWuExportFile $f)
            $r.Count | Should -Be 2
            $r[0].Body['@odata.type'] | Should -Be '#microsoft.graph.windowsUpdateForBusinessConfiguration'
            $r[1].Body.featureUpdateVersion | Should -Be 'Windows 11, version 25H2'
            $r[0].Quelle | Should -Be 'A'
        } finally { Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue }
    }

    It 'Treiber-Richtlinie ohne Zuweisung: kein Hinweis "keine Treiber gemeldet"' {
        InModuleScope HU.WinUpdate {
            $row = [pscustomobject]@{ Id = 'p1'; Einstellung = 'x'; Hinweis = ''; AsgList = @() }
            Update-HUWuDriverPolicyRow $row @()
            $row.Hinweis | Should -Be ''
            $row2 = [pscustomobject]@{ Id = 'p2'; Einstellung = 'x'; Hinweis = ''; AsgList = @([pscustomobject]@{ Key = 'g'; Ziel = 'G' }) }
            Update-HUWuDriverPolicyRow $row2 @()
            $row2.Hinweis | Should -BeLike 'Noch keine Treiber gemeldet*'
        }
    }

    # --- 074: Befunde aus der Stable-Pruefung ---
    It '074 B2: vorhandenes Ziel bleibt samt Filter, nur gemeldet; Stand mit Zuweisungen gesichert' {
        $script:Calls.Clear()
        $tg = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'G1'; deviceAndAppManagementAssignmentFilterId = 'f1'; deviceAndAppManagementAssignmentFilterType = 'include' }
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { @([pscustomobject]@{ target = $tg }) }.GetNewClosure()
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ($Method -eq 'GET') { [pscustomobject]@{ id = 'r1'; displayName = 'Ring' } } }
        $inf = @{}
        $n = Set-HUWuAssignment -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Update-Ring' -Id 'r1' -Add @([pscustomobject]@{ Kind = 'group'; GroupId = 'g1' }) -BackupRoot $script:Bk -Info $inf
        $n | Should -Be 1
        @($inf.Skipped).Count | Should -Be 1
        @($script:Calls | Where-Object { $_.M -eq 'POST' }).Count | Should -Be 0   # nichts geschrieben
        $j = Get-Content -LiteralPath $inf.Backup -Raw | ConvertFrom-Json
        @($j.assignments).Count | Should -Be 1
        $j.assignments[0].target.deviceAndAppManagementAssignmentFilterId | Should -Be 'f1'
    }
    It '074 B2: beim Hinzufuegen bleibt der Filter des vorhandenen Ziels erhalten' {
        $script:Calls.Clear()
        $tg = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'G1'; deviceAndAppManagementAssignmentFilterId = 'f1'; deviceAndAppManagementAssignmentFilterType = 'include' }
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { @([pscustomobject]@{ target = $tg }) }.GetNewClosure()
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ($Method -eq 'GET') { [pscustomobject]@{ id = 'r1' } } }
        $inf = @{}
        [void](Set-HUWuAssignment -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Update-Ring' -Id 'r1' -Add @([pscustomobject]@{ Kind = 'group'; GroupId = 'g2' }) -BackupRoot $script:Bk -Info $inf)
        $post = @($script:Calls | Where-Object { $_.M -eq 'POST' })[0]
        $old = @($post.B.assignments | Where-Object { $_.target.groupId -eq 'G1' })[0]
        $old.target.deviceAndAppManagementAssignmentFilterId | Should -Be 'f1'
        $inf.Mismatch | Should -Match 'statt'   # Mock liefert danach weiter nur 1 - wird gemeldet
    }
    It '074 B1/B31: zugewiesenes Feature-Profil nur mit -Force, Ring nie; fehlendes value = nichts loeschen' {
        $script:Calls.Clear()
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph {
            $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method })
            if ($Endpoint -like '*/assignments') { return [pscustomobject]@{ value = @([pscustomobject]@{ target = [pscustomobject]@{ groupId = 'g' } }) } }
            if ($Method -eq 'GET') { return [pscustomobject]@{ id = 'x' } }
        }
        { Remove-HUWuProfile -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Feature-Update' -Id 'f1' -BackupRoot $script:Bk } | Should -Throw '*zugewiesen*'
        { Remove-HUWuProfile -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Treiber-Update' -Id 'd1' -BackupRoot $script:Bk } | Should -Throw '*zugewiesen*'
        { Remove-HUWuProfile -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Update-Ring' -Id 'r1' -BackupRoot $script:Bk -Force } | Should -Throw '*zugewiesen*'
        @($script:Calls | Where-Object { $_.M -eq 'DELETE' }).Count | Should -Be 0
        $f = Remove-HUWuProfile -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Feature-Update' -Id 'f1' -BackupRoot $script:Bk -Force
        @($script:Calls | Where-Object { $_.M -eq 'DELETE' }).Count | Should -Be 1
        @((Get-Content -LiteralPath $f -Raw | ConvertFrom-Json).assignments).Count | Should -Be 1
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { if ($Endpoint -like '*/assignments') { return [pscustomobject]@{ error = 'throttled' } } }
        { Remove-HUWuProfile -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Expedite' -Id 'e1' -BackupRoot $script:Bk } | Should -Throw '*nicht lesbar*'
    }
    It '074 B6/B11: nur geaenderte Felder; Freigabeart der Treiber-Richtlinie nicht aenderbar' {
        $script:Calls.Clear()
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if (-not $Method -or $Method -eq 'GET') { [pscustomobject]@{ id = 'r1'; qualityUpdatesDeferralPeriodInDays = 3; deadlineForQualityUpdatesInDays = 2 } } }
        [void](Set-HUWuSettings -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Update-Ring' -Id 'r1' -Changes @{ qualityUpdatesDeferralPeriodInDays = 3; deadlineForQualityUpdatesInDays = 5 } -BackupRoot $script:Bk)
        $p = @($script:Calls | Where-Object { $_.M -eq 'PATCH' })[0]
        $p.B.ContainsKey('qualityUpdatesDeferralPeriodInDays') | Should -BeFalse
        $p.B.deadlineForQualityUpdatesInDays | Should -Be 5
        $script:Calls.Clear()
        [void](Set-HUWuSettings -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Update-Ring' -Id 'r1' -Changes @{ qualityUpdatesDeferralPeriodInDays = 3 } -BackupRoot $script:Bk)
        @($script:Calls | Where-Object { $_.M -eq 'PATCH' }).Count | Should -Be 0   # nichts geaendert = nichts gesendet
        { Set-HUWuSettings -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Treiber-Update' -Id 'd1' -Changes @{ approvalType = 'automatic' } -BackupRoot $script:Bk } | Should -Throw '*Freigabeart*'
    }
    It '074 B3: Import verwirft id, Zuweisungen und fremde @odata-Angaben; Name ohne Steuerzeichen' {
        $f = Join-Path ([IO.Path]::GetTempPath()) "wu-b3-$([guid]::NewGuid()).json"
        try {
            $doc = @{ Format = 'HU-WinUpdates'; FormatVersion = 1; Items = @(@{ Art = 'Update-Ring'; Name = "Ring$([char]0x202E)`tA"; Body = @{ id = 'x'; assignments = @(@{ target = @{ groupId = 'g' } }); 'x@odata.bind' = 'y'; displayName = 'anders'; qualityUpdatesDeferralPeriodInDays = 3 } }) }
            [IO.File]::WriteAllText($f, ($doc | ConvertTo-Json -Depth 10))
            $r = @(Read-HUWuExportFile $f)
            $r.Count | Should -Be 1
            $r[0].Name | Should -Be 'Ring A'
            $r[0].Body.displayName | Should -Be 'Ring A'
            $r[0].Body.ContainsKey('id') | Should -BeFalse
            $r[0].Body.ContainsKey('assignments') | Should -BeFalse
            $r[0].Body.ContainsKey('x@odata.bind') | Should -BeFalse
            $r[0].Body.qualityUpdatesDeferralPeriodInDays | Should -Be 3
        } finally { Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue }
    }
    It '074 B26: gleicher Tenant-Anzeigename ergibt zwei Zeilen, keine geht verloren' {
        $c = ConvertFrom-HUWuCatalog $script:Items
        $mk = { [pscustomobject]@{ Version = (Get-HUWuBuildInfo '10.0.26200.7000').Label; BuildNr = 26200; Patchstand = 'aktuell'; OhneSync = $false } }
        $m = @(Get-HUWuMatrix @([pscustomobject]@{ Tenant = 'a'; Catalog = $c; Devices = @(& $mk) }, [pscustomobject]@{ Tenant = 'b'; Catalog = $c; Devices = @((& $mk), (& $mk)) }) @{ a = 'Schule'; b = 'Schule' })
        $m.Count | Should -Be 2
        (@($m | ForEach-Object { "$($_.Tenant)|$($_.TenantKey)|$($_.Geraete)" } | Sort-Object) -join ',') | Should -Be 'Schule|a|1,Schule|b|2'
    }
}

Describe 'Windows-Updates: Paket A (2.6.8)' {
    It '074 B28: Wertebereiche an einer Stelle, Feature-Aufschub 0-365' {
        (Get-HUWuRange 'featureUpdatesDeferralPeriodInDays') -join '-' | Should -Be '0-365'
        (Get-HUWuRange 'qualityUpdatesDeferralPeriodInDays') -join '-' | Should -Be '0-30'
        (Get-HUWuRange 'deadlineForQualityUpdatesInDays') -join '-' | Should -Be '0-30'
        (Get-HUWuRange 'deadlineGracePeriodInDays') -join '-' | Should -Be '0-7'
        (Get-HUWuRange 'deploymentDeferralInDays') -join '-' | Should -Be '0-30'
        { Get-HUWuRange 'gibtsnicht' } | Should -Throw
    }
    It '074 B32: Ids mit Pfadzeichen werden abgewiesen, normale Ids gehen' {
        { Assert-HUWuId 'r1' } | Should -Not -Throw
        { Assert-HUWuId ([guid]::NewGuid().ToString()) } | Should -Not -Throw
        { Assert-HUWuId 'a_b-c.d' } | Should -Not -Throw
        foreach ($bad in 'a/b', '..\x', 'x?y=1', 'x#y', 'a%2F', 'a b', '') { { Assert-HUWuId $bad } | Should -Throw -Because "'$bad'" }
    }
    It '074 B32: Set-HUWuSettings mit falscher Id ruft Graph nicht auf' {
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { throw 'darf nicht aufgerufen werden' }
        { Set-HUWuSettings -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Update-Ring' -Id 'r1/../x' -Changes @{ deadlineForQualityUpdatesInDays = 3 } } | Should -Throw '*ungueltig*'
        Should -Invoke -ModuleName HU.WinUpdate Invoke-HUIntuneGraph -Times 0 -Exactly
    }
    It '074 B36: aktive Zeit - Hinweis bei Minuten und mehr als 18 Stunden, sonst leer' {
        Get-HUWuActiveHoursHint '07:00' '15:00' | Should -BeNullOrEmpty
        Get-HUWuActiveHoursHint '22:00' '06:00' | Should -BeNullOrEmpty
        Get-HUWuActiveHoursHint '07:30' '15:00' | Should -BeLike '*vollen Stunden*'
        Get-HUWuActiveHoursHint '05:00' '23:30' | Should -BeLike '*18 Stunden*'
        Get-HUWuActiveHoursHint '04:00' '23:00' | Should -BeLike '*19 Stunden*'
        Get-HUWuActiveHoursHint 'x' '15:00' | Should -BeNullOrEmpty
    }
    It 'Pruefung 075 B2: Import bereinigt verschachtelte Objekte und behaelt deren @odata.type' {
        $f = Join-Path ([IO.Path]::GetTempPath()) "wu-g2-$([guid]::NewGuid()).json"
        try {
            $body = @{ qualityUpdatesDeferralPeriodInDays = 3
                installationSchedule = @{ '@odata.type' = '#microsoft.graph.windowsUpdateActiveHoursInstall'; 'x@odata.context' = 'weg'; activeHoursStart = '07:00:00.0000000'
                    inner = @{ '@odata.type' = 'boese typ'; wert = 1; liste = @(@{ '@odata.id' = 'weg'; ok = 'ja' }) } } }
            $doc = @{ Format = 'HU-WinUpdates'; FormatVersion = 1; Items = @(@{ Art = 'Update-Ring'; Name = 'Ring B'; Body = $body }) }
            [IO.File]::WriteAllText($f, ($doc | ConvertTo-Json -Depth 10))
            $r = @(Read-HUWuExportFile $f)
            $s = $r[0].Body.installationSchedule
            $s | Should -BeOfType [hashtable]
            $s['@odata.type'] | Should -Be '#microsoft.graph.windowsUpdateActiveHoursInstall'
            $s.ContainsKey('x@odata.context') | Should -BeFalse
            $s.activeHoursStart | Should -Be '07:00:00.0000000'
            $s.inner.ContainsKey('@odata.type') | Should -BeFalse
            $s.inner.wert | Should -Be 1
            @($s.inner.liste).Count | Should -Be 1
            @($s.inner.liste)[0].ContainsKey('@odata.id') | Should -BeFalse
            @($s.inner.liste)[0].ok | Should -Be 'ja'
            $r[0].Body.qualityUpdatesDeferralPeriodInDays | Should -Be 3
        } finally { Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue }
    }
    It 'Pruefung 075 B2: Listen einfacher Werte bleiben Listen' {
        $v = ConvertTo-HUWuCleanValue ([pscustomobject]@{ ids = @('a', 'b'); leer = @(); zahl = 5; aus = $false })
        @($v.ids) -join ',' | Should -Be 'a,b'
        @($v.leer).Count | Should -Be 0
        $v.zahl | Should -Be 5
        $v.aus | Should -BeFalse
    }
}

Describe 'Windows-Updates: Paket B (2.6.9)' {
    BeforeAll {
        $script:Row = { param($Art, $Id, $Name, [string[]]$Keys, $Raw = $null)
            [pscustomobject]@{ Tenant = 't'; Art = $Art; Name = $Name; Id = $Id; Hinweis = ''; Raw = $Raw
                AsgList = @(foreach ($k in $Keys) { [pscustomobject]@{ Key = $k; Ziel = "Gruppe $($k.Split('|')[1])" } }) } }
    }
    It '074 B15: dieselbe Gruppe in zwei Feature-Update-Profilen - Hinweis an beiden' {
        $a = & $script:Row 'Feature-Update' 'f1' 'Win11 25H2' @('group|g1')
        $b = & $script:Row 'Feature-Update' 'f2' 'Win11 24H2' @('group|g1', 'group|g2')
        $c = & $script:Row 'Feature-Update' 'f3' 'Andere' @('group|g3')
        Add-HUWuCrossHints @($a, $b, $c)
        $a.Hinweis | Should -BeLike "*steckt auch in Feature-Update 'Win11 24H2'*"
        $b.Hinweis | Should -BeLike "*'Win11 25H2'*"
        $c.Hinweis | Should -BeNullOrEmpty
    }
    It '074 B15: Ausschluss zaehlt nicht, gleiche Gruppe zweimal im selben Profil auch nicht' {
        $a = & $script:Row 'Treiber-Update' 'd1' 'T1' @('group|g1', 'group|g1')
        $b = & $script:Row 'Treiber-Update' 'd2' 'T2' @('exclude|g1')
        Add-HUWuCrossHints @($a, $b)
        $a.Hinweis | Should -BeNullOrEmpty
        $b.Hinweis | Should -BeNullOrEmpty
    }
    It '074 B15: Ring mit Feature-Aufschub > 0 neben Feature-Update-Profil' {
        $r1 = & $script:Row 'Update-Ring' 'r1' 'Ring A' @() ([pscustomobject]@{ featureUpdatesDeferralPeriodInDays = 30 })
        $r2 = & $script:Row 'Update-Ring' 'r2' 'Ring B' @() ([pscustomobject]@{ featureUpdatesDeferralPeriodInDays = 0 })
        Add-HUWuCrossHints @($r1, $r2)
        $r1.Hinweis | Should -BeNullOrEmpty -Because 'ohne Feature-Update-Profil kein Hinweis'
        $f = & $script:Row 'Feature-Update' 'f1' 'Win11' @()
        Add-HUWuCrossHints @($r1, $r2, $f)
        $r1.Hinweis | Should -BeLike '*Feature-Aufschub 30 T.*'
        $r2.Hinweis | Should -BeNullOrEmpty
    }
    It '074 B15: aktive Pause steht im Hinweis' {
        $now = [datetime]'2026-11-03'
        $o = [pscustomobject]@{ id = 'r1'; displayName = 'Ring'; qualityUpdatesPaused = $true; qualityUpdatesPauseExpiryDateTime = '2026-11-20T00:00:00Z'; featureUpdatesPaused = $false }
        $r = ConvertTo-HUWuPolicyRow -Tenant 't' -Art 'Update-Ring' -O $o -Asg @() -Names @{} -Now $now
        $r.Hinweis | Should -BeLike '*Qualitaet-Updates pausiert*'
        $o.qualityUpdatesPauseExpiryDateTime = '2026-11-05T00:00:00Z'
        (ConvertTo-HUWuPolicyRow -Tenant 't' -Art 'Update-Ring' -O $o -Asg @() -Names @{} -Now $now).Hinweis | Should -BeLike '*Qualitaet-Pause endet*'
    }
    It '074 B17: Loeschen meldet die Zuweisungen fuers Protokoll' {
        $bk = Join-Path ([IO.Path]::GetTempPath()) ("HU-WU-B17-" + [guid]::NewGuid().ToString('N'))
        try {
            Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph {
                if ($Endpoint -like '*/assignments') { return [pscustomobject]@{ value = @([pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'G1' } }) } }
                if ($Method -eq 'DELETE') { return $null }
                [pscustomobject]@{ id = 'e1'; displayName = 'Exp' }
            }
            $inf = @{}
            $f = Remove-HUWuProfile -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Expedite' -Id 'e1' -BackupRoot $bk -Info $inf
            Test-Path -LiteralPath $f | Should -BeTrue
            @($inf.Assignments) | Should -Be @('group|g1')
        } finally { Remove-Item -LiteralPath $bk -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It '074 B40: vorhandene Namen frisch - bei Ringen nur Update-Ringe' {
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll {
            @([pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsUpdateForBusinessConfiguration'; displayName = 'Ring A' }
                [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windows10GeneralConfiguration'; displayName = 'Ring B' })
        }
        @(Get-HUWuExistingNames -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Update-Ring') | Should -Be @('Ring A')
        @(Get-HUWuExistingNames -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Feature-Update').Count | Should -Be 2
    }
}

Describe 'Windows-Updates: Paket C (2.6.10)' {
    It '074 B41: Expedite zeigt sein Alter, Hinweis erst ab 60 Tagen' {
        $now = [datetime]'2026-11-03'
        $mk = { param($d) [pscustomobject]@{ id = 'e1'; displayName = 'Exp'; expeditedUpdateSettings = [pscustomobject]@{ qualityUpdateRelease = $d; daysUntilForcedReboot = 1 } } }
        $jung = ConvertTo-HUWuPolicyRow -Tenant 't' -Art 'Expedite' -O (& $mk '2026-10-04T00:00:00Z') -Asg @() -Names @{} -Now $now
        $jung.Einstellung | Should -BeLike '*Alter 30 T.*'
        $jung.Hinweis | Should -BeNullOrEmpty
        $alt = ConvertTo-HUWuPolicyRow -Tenant 't' -Art 'Expedite' -O (& $mk '2026-08-01T00:00:00Z') -Asg @() -Names @{} -Now $now
        $alt.Einstellung | Should -BeLike '*Alter 94 T.*'
        $alt.Hinweis | Should -BeLike 'altes Expedite (08?2026, 94 T.)*'
    }
}

Describe 'Graph-Fehlertext unter PS 5.1 und 7 (2.6.10)' {
    It 'Antworttext aus ErrorDetails (PS 7: Response ohne GetResponseStream)' {
        InModuleScope HU.Intune {
            $er = [System.Management.Automation.ErrorRecord]::new([Exception]::new('Der Antwortstatuscode weist nicht auf einen erfolgreichen Vorgang hin: 400'), 'x', 'NotSpecified', $null)
            $er.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('{"error":{"code":"BadRequest","message":"Feld ungueltig"}}')
            (Get-HUGraphErrorBody $er | ConvertFrom-Json).error.message | Should -Be 'Feld ungueltig'
            $leer = [System.Management.Automation.ErrorRecord]::new([Exception]::new('x'), 'x', 'NotSpecified', $null)
            Get-HUGraphErrorBody $leer | Should -Be ''
            Get-HUGraphRetryAfter $null | Should -Be 0
        }
    }
}

Describe 'Stable-Pruefung 078 (2.6.13)' {
    It 'Pruefung B2: Treiberliste nur aus Leerzeichen geht nicht an Graph' {
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { throw 'darf nicht aufgerufen werden' }
        { Invoke-HUWuDriverAction -TenantKey 't' -Settings ([pscustomobject]@{}) -ProfileId 'p1' -Action 'approve' -DriverIds @(' ') } | Should -Throw '*Keine Treiber*'
        Should -Invoke -ModuleName HU.WinUpdate Invoke-HUIntuneGraph -Times 0 -Exactly
    }
    It 'Pruefung 078 B3: Retry-After als Zeitpunkt wird in Sekunden umgerechnet' {
        try { Add-Type -AssemblyName System.Net.Http -ErrorAction Stop } catch { }
        if (-not ('System.Net.Http.HttpResponseMessage' -as [type])) { Set-ItResult -Skipped -Because 'System.Net.Http fehlt'; return }
        InModuleScope HU.Intune {
            $m = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::ServiceUnavailable)
            $m.Headers.RetryAfter = [System.Net.Http.Headers.RetryConditionHeaderValue]::new([DateTimeOffset]::UtcNow.AddSeconds(20))
            $s = Get-HUGraphRetryAfter $m
            $s | Should -BeGreaterThan 15
            $s | Should -BeLessOrEqual 21
            $m.Headers.RetryAfter = [System.Net.Http.Headers.RetryConditionHeaderValue]::new([TimeSpan]::FromSeconds(7))
            Get-HUGraphRetryAfter $m | Should -Be 7
        }
    }
}
