#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests fuer den Patchstand "in der Frist" (2.6.35): Frist aus den zugewiesenen Update-Ringen,
    Anwendung auf die Geraete, Uebersicht und Kurzfassung, Haken in der Oberflaeche.
#>

BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:Root = $root
    Import-Module (Join-Path $root 'Core\HU.Intune.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'Core\HU.WinUpdate.psm1') -Force -DisableNameChecking
    $r2 = { param($u, $d) [pscustomobject]@{ osBuild = [pscustomobject]@{ buildNumber = 26200; updateBuildRevision = $u }; releaseDateTime = $d } }
    $mk = { param($id, $cls, $d, $revs) [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = $id; displayName = $id; classification = $cls; releaseDateTime = $d; productRevisions = $revs } }
    $script:Cat = ConvertFrom-HUWuCatalog @(
        (& $mk 'dez-oob' 'security' '2026-12-10T00:00:00Z' @((& $r2 10187 '2026-12-10T00:00:00Z'), (& $r2 10251 '2026-12-10T00:00:00Z')))
        (& $mk 'dez' 'security' '2026-12-08T00:00:00Z' @((& $r2 10185 '2026-12-08T00:00:00Z'), (& $r2 10248 '2026-12-08T00:00:00Z')))
        (& $mk 'nov' 'security' '2026-11-10T00:00:00Z' @((& $r2 9911 '2026-11-10T00:00:00Z'), (& $r2 9974 '2026-11-10T00:00:00Z')))
        (& $mk 'okt' 'security' '2026-10-13T00:00:00Z' @((& $r2 9711 '2026-10-13T00:00:00Z')))
    )
    $script:Now = [datetime]'2026-12-13T12:00:00'
    $script:Ring = { param($name, $qd, $dq, $gp, $asg = 'Gruppe a', $text = 'Gruppe a')
        $raw = [pscustomobject]@{ displayName = $name }
        if ($null -ne $qd) { $raw | Add-Member -NotePropertyName qualityUpdatesDeferralPeriodInDays -NotePropertyValue $qd }
        if ($null -ne $dq) { $raw | Add-Member -NotePropertyName deadlineForQualityUpdatesInDays -NotePropertyValue $dq }
        if ($null -ne $gp) { $raw | Add-Member -NotePropertyName deadlineGracePeriodInDays -NotePropertyValue $gp }
        $al = @(); if ($asg) { $al = @([pscustomobject]@{ Key = 'group|a'; Ziel = $asg }) }
        [pscustomobject]@{ Art = 'Update-Ring'; Name = $name; Zuweisung = $text; AsgList = $al; Raw = $raw }
    }
    $script:Dev = { param($ubr)
        $bi = Get-HUWuBuildInfo "10.0.26200.$ubr" $script:Cat
        [pscustomobject]@{ Tenant = 'a'; Geraet = "g$ubr"; Version = $bi.Label; Build = "10.0.26200.$ubr"; BuildNr = 26200; OhneSync = $false
            Patchstand = (Get-HUWuPatchState $bi $script:Cat); Fehlend = (Get-HUWuMissingCount $bi $script:Cat) }
    }
}

Describe 'WIN-Updates: Frist aus den Update-Ringen' {
    It 'ohne Ring gilt der Standard' {
        $g = Get-HUWuGrace @()
        $g.Days | Should -Be 10
        $g.Source | Should -Match 'Standard'
    }
    It 'Aufschub plus Frist plus Nachfrist des zugewiesenen Rings' {
        $g = Get-HUWuGrace @((& $script:Ring 'R1' 3 7 2))
        $g.Days | Should -Be 12
        $g.Source | Should -Match 'R1'
    }
    It 'bei mehreren zugewiesenen Ringen gilt der laengste' {
        (Get-HUWuGrace @((& $script:Ring 'kurz' 0 2 0), (& $script:Ring 'lang' 7 7 3), (& $script:Ring 'mittel' 3 7 0))).Days | Should -Be 17
        (Get-HUWuGrace @((& $script:Ring 'kurz' 0 2 0), (& $script:Ring 'lang' 7 7 3))).Source | Should -Match 'lang'
    }
    It 'Ring ohne Frist: Aufschub plus 7 Tage, die Nachfrist zaehlt dann nicht' {
        (Get-HUWuGrace @((& $script:Ring 'R' 5 $null 3))).Days | Should -Be 12
        (Get-HUWuGrace @((& $script:Ring 'R' $null $null $null))).Days | Should -Be 7
    }
    It 'nicht zugewiesene Ringe und reine Ausschluesse zaehlen nicht' {
        (Get-HUWuGrace @((& $script:Ring 'frei' 30 30 7 '' 'nicht zugewiesen'))).Days | Should -Be 10
        (Get-HUWuGrace @((& $script:Ring 'aus' 30 30 7 'Ausschluss: Gruppe a' 'Ausschluss: Gruppe a'))).Days | Should -Be 10
        (Get-HUWuGrace @((& $script:Ring 'frei' 30 30 7 '' 'nicht zugewiesen'), (& $script:Ring 'R1' 3 7 2))).Days | Should -Be 12
    }
    It 'nicht lesbare Zuweisung: Standard statt einer geratenen Frist' {
        $g = Get-HUWuGrace @((& $script:Ring 'R1' 3 7 2), (& $script:Ring 'X' 0 0 0 'Gruppe a' 'nicht lesbar (siehe Protokoll)'))
        $g.Days | Should -Be 10
        $g.Source | Should -Match 'nicht lesbar'
    }
    It 'andere Arten zaehlen nicht als Ring' {
        $p = & $script:Ring 'F' 30 30 7; $p.Art = 'Feature-Update'
        (Get-HUWuGrace @($p)).Days | Should -Be 10
    }
}

Describe 'WIN-Updates: Patchstand in der Frist' {
    It 'nur junge Updates fehlen: in der Frist' {
        Test-HUWuInGrace (Get-HUWuBuildInfo '10.0.26200.9911') $script:Cat 10 $script:Now | Should -BeTrue
        Test-HUWuInGrace (Get-HUWuBuildInfo '10.0.26200.10248') $script:Cat 10 $script:Now | Should -BeTrue
    }
    It 'ein altes Update fehlt mit: nicht in der Frist' {
        Test-HUWuInGrace (Get-HUWuBuildInfo '10.0.26200.9711') $script:Cat 10 $script:Now | Should -BeFalse
        Test-HUWuInGrace (Get-HUWuBuildInfo '10.0.26200.9000') $script:Cat 10 $script:Now | Should -BeFalse
    }
    It 'nichts fehlt oder Frist 0: nicht in der Frist' {
        Test-HUWuInGrace (Get-HUWuBuildInfo '10.0.26200.10251') $script:Cat 10 $script:Now | Should -BeFalse
        Test-HUWuInGrace (Get-HUWuBuildInfo '10.0.26200.9911') $script:Cat 0 $script:Now | Should -BeFalse
    }
    It 'Grenze: genau so alt wie die Frist zaehlt noch, danach nicht mehr' {
        $d = @(@($script:Cat[26200]) | Where-Object { $_.Ubr -eq 10187 })[0].Date
        $bi = Get-HUWuBuildInfo '10.0.26200.10185'
        Test-HUWuInGrace $bi $script:Cat 5 $d.AddDays(5) | Should -BeTrue
        Test-HUWuInGrace $bi $script:Cat 5 $d.AddDays(5).AddMinutes(1) | Should -BeFalse
    }
    It 'Update ohne Datum ist nie in der Frist' {
        $r = { param($u) [pscustomobject]@{ osBuild = [pscustomobject]@{ buildNumber = 26200; updateBuildRevision = $u } } }
        $c = ConvertFrom-HUWuCatalog @(
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = 'a'; classification = 'security'; productRevisions = @((& $r 100)) }
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = 'b'; classification = 'security'; productRevisions = @((& $r 200)) }
        )
        Test-HUWuInGrace (Get-HUWuBuildInfo '10.0.26200.100') $c 30 $script:Now | Should -BeFalse
    }
    It 'Build ohne Katalog: nicht in der Frist' {
        Test-HUWuInGrace (Get-HUWuBuildInfo '10.0.22631.1') $script:Cat 10 $script:Now | Should -BeFalse
    }
}

Describe 'WIN-Updates: Frist im Inventar, in Uebersicht und Kurzfassung' {
    BeforeEach {
        $script:Inv = [pscustomobject]@{ Tenant = 'a'; Catalog = $script:Cat; Errors = @()
            Policies = @((& $script:Ring 'R1' 3 7 2))
            Devices = @((& $script:Dev 10251), (& $script:Dev 10185), (& $script:Dev 9974), (& $script:Dev 9911), (& $script:Dev 9711)) }
        Set-HUWuGrace $script:Inv $script:Now
    }
    It 'setzt die Frist am Inventar und den Patchstand der Geraete' {
        $script:Inv.Frist.Days | Should -Be 12
        (@($script:Inv.Devices | ForEach-Object { $_.Patchstand }) -join ',') | Should -Be 'aktuell,frist,frist,frist,veraltet'
    }
    It 'die Zahl der fehlenden Updates bleibt die echte' {
        (@($script:Inv.Devices | ForEach-Object { $_.Fehlend }) -join ',') | Should -Be '0,1,2,2,3'
    }
    It 'nach Ablauf der Frist gilt wieder die Zahl der fehlenden Updates' {
        $i = [pscustomobject]@{ Tenant = 'a'; Catalog = $script:Cat; Errors = @(); Policies = @((& $script:Ring 'R1' 3 7 2)); Devices = @((& $script:Dev 10185), (& $script:Dev 9911)) }
        Set-HUWuGrace $i ([datetime]'2027-01-20')
        (@($i.Devices | ForEach-Object { $_.Patchstand }) -join ',') | Should -Be 'zurueck,veraltet'
    }
    It 'Kurzfassung nennt die Geraete in der Frist mit den Tagen, die Summe stimmt' {
        $s = Get-HUWuSummary $script:Inv
        $s.Text | Should -Match '1 aktuell, 3 in der Frist \(12 T\.\), 0 mit 1 fehlenden Update, 1 veraltet'
        $s.InGrace | Should -Be 3
        ($s.Current + $s.InGrace + $s.Behind + $s.Old) | Should -Be $s.Total
    }
    It 'Geraete in der Frist machen die Ampel nicht gelb oder rot' {
        $i = [pscustomobject]@{ Tenant = 'a'; Catalog = $script:Cat; Errors = @(); Policies = @((& $script:Ring 'R1' 3 7 2)); Devices = @((& $script:Dev 10251), (& $script:Dev 10185), (& $script:Dev 9911)) }
        Set-HUWuGrace $i $script:Now
        (Get-HUWuSummary $i).Ampel | Should -Be 'gruen'
    }
    It 'Kurzfassung ohne Frist-Angabe am Inventar bleibt wie bisher' {
        $i = [pscustomobject]@{ Tenant = 'a'; Catalog = $script:Cat; Devices = @((& $script:Dev 10251), (& $script:Dev 9711)) }
        (Get-HUWuSummary $i).Text | Should -Match '^2 Geraete: 1 aktuell, 0 mit 1 fehlenden Update, 1 veraltet'
    }
    It 'Uebersicht: Zelle nennt die Frist, Im Plan zaehlt aktuell und Frist' {
        $m = @(Get-HUWuMatrix @($script:Inv) @{ a = 'Tenant A' } $script:Now)
        $m[0].'Tenant A' | Should -Be '5 (1 aktuell, 3 in der Frist)'
        $m[0].'Aktuell %' | Should -Be 20
        $m[0].'Im Plan %' | Should -Be 80
    }
    It 'Uebersicht ohne Geraete in der Frist: Zelle wie bisher' {
        $i = [pscustomobject]@{ Tenant = 'a'; Catalog = $script:Cat; Devices = @((& $script:Dev 10251), (& $script:Dev 9711)) }
        @(Get-HUWuMatrix @($i) @{ a = 'Tenant A' } $script:Now)[0].'Tenant A' | Should -Be '2 (1 aktuell)'
    }
    It 'ein Tenant, der Im Plan % heisst, ueberschreibt die Spalte nicht' {
        $m = @(Get-HUWuMatrix @($script:Inv) @{ a = 'Im Plan %' } $script:Now)
        $m[0].'Im Plan %' | Should -Be 80
        $m[0].'Im Plan % (a)' | Should -Be '5 (1 aktuell, 3 in der Frist)'
    }
}

Describe 'WIN-Updates: Frist in der Oberflaeche' {
    BeforeAll {
        $script:Ui = [IO.File]::ReadAllText((Join-Path $script:Root 'Functions\UI-WinUpdates.ps1'))
        $script:Xaml = [IO.File]::ReadAllText((Join-Path $script:Root 'XAML\MainWindow.xaml'))
    }
    It 'eigener Haken mit Hilfetext, nicht der Haken fuer unbekannt' {
        $script:Xaml | Should -Match 'x:Name="chkWuGrace" Content="in der Frist"[^>]*ToolTip="[^"]{20,}"'
        $script:Ui | Should -Match "'frist' \{ \`$c\['chkWuGrace'\] \}"
        $script:Ui | Should -Match "'chkWuBehind', 'chkWuGrace', 'chkWuCurrent'"
    }
    It 'Anzeige und Zeilenfarbe kennen den neuen Patchstand' {
        $script:Ui | Should -Match "'frist' \{ return 'in der Frist' \}"
        $script:Ui | Should -Match "-eq 'in der Frist'\) \{ '#90CAF9' \}"
    }
    It 'die Uebersicht faerbt nach Im Plan und reicht die Frist an die gefilterte Kopie weiter' {
        $script:Ui | Should -Match "Get-HUWuCell \`$o 'Im Plan %'"
        $script:Ui | Should -Match "Frist = \`$\(if \(\`$i\.PSObject\.Properties\['Frist'\]\)"
    }
    It 'die Hinweiszeilen nennen Tage und Herkunft der Frist' {
        $script:Ui | Should -Match '\$\(\$_\.Frist\.Days\) T\. \(\$\(\$_\.Frist\.Source\)\)'
    }
}
