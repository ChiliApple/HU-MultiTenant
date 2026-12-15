#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests fuer die Zustaende der Geraete in WIN-Updates (2.6.37): Aktuell, Frist laeuft, Ueberfaellig, Kein Sync, Unbekannt.
    Jedes Geraet hat genau einen Zustand, die Zahlen ergeben zusammen die Geraetezahl, Fristende und Einstufung kommen aus einer Stelle.
#>

BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:Root = $root
    Import-Module (Join-Path $root 'Core\HU.Intune.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'Core\HU.WinUpdate.psm1') -Force -DisableNameChecking
    $r2 = { param($u, $d) [pscustomobject]@{ osBuild = [pscustomobject]@{ buildNumber = 26200; updateBuildRevision = $u }; releaseDateTime = $d } }
    $mk = { param($id, $cls, $d, $revs) [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateCatalogItem'; id = $id; displayName = $id; classification = $cls; releaseDateTime = $d; productRevisions = @($revs) } }
    $script:Cat = ConvertFrom-HUWuCatalog @(
        (& $mk 'dez' 'security' '2026-12-08T00:00:00Z' @((& $r2 10185 '2026-12-08T00:00:00Z'), (& $r2 10248 '2026-12-08T00:00:00Z')))
        (& $mk 'nov' 'security' '2026-11-10T00:00:00Z' @((& $r2 9911 '2026-11-10T00:00:00Z'), (& $r2 9974 '2026-11-10T00:00:00Z')))
        (& $mk 'okt' 'security' '2026-10-13T00:00:00Z' @((& $r2 9711 '2026-10-13T00:00:00Z')))
    )
    $script:Now = [datetime]'2026-12-13T12:00:00'
    $script:Ring = [pscustomobject]@{ Art = 'Update-Ring'; Name = 'R1'; Zuweisung = 'Gruppe a'; AsgList = @([pscustomobject]@{ Key = 'group|a'; Ziel = 'Gruppe a' })
        Raw = [pscustomobject]@{ displayName = 'R1'; qualityUpdatesDeferralPeriodInDays = 3; deadlineForQualityUpdatesInDays = 7; deadlineGracePeriodInDays = 2 } }
    $script:Dev = { param($build, [bool]$stale = $false, $tenant = 'a')
        $bi = Get-HUWuBuildInfo $build $script:Cat
        [pscustomobject]@{ Tenant = $tenant; Geraet = "g-$build"; Version = $bi.Label; Build = $build; BuildNr = $bi.Build; OhneSync = $stale
            Patchstand = (Get-HUWuPatchState $bi $script:Cat); Fehlend = (Get-HUWuMissingCount $bi $script:Cat) }
    }
    $script:Inv = { param([object[]]$devs, $tenant = 'a')
        $i = [pscustomobject]@{ Tenant = $tenant; Catalog = $script:Cat; Errors = @(); Policies = @($script:Ring); Devices = @($devs) }
        Set-HUWuGrace $i $script:Now
        $i
    }
}

Describe 'WIN-Updates Zustand: Liste der Zustaende' {
    It 'fuenf Zustaende in fester Reihenfolge, jeder mit Name, Farbe und Hilfetext' {
        $s = @(Get-HUWuStates)
        (@($s | ForEach-Object { $_.Key }) -join ',') | Should -Be 'aktuell,frist,ueberfaellig,keinsync,unbekannt'
        foreach ($x in $s) {
            "$($x.Name)".Length | Should -BeGreaterThan 3
            "$($x.Tip)".Length | Should -BeGreaterThan 40
            "$($x.Color)" | Should -Match '^#[0-9A-F]{6}$'
        }
        @($s | ForEach-Object { $_.Name } | Select-Object -Unique).Count | Should -Be 5
    }
    It 'Namen mit Umlauten, Hilfetext von Kein Sync nennt die Tage' {
        Get-HUWuStateName 'frist' | Should -Be ("Frist l{0}uft" -f [char]0xE4)
        Get-HUWuStateName 'ueberfaellig' | Should -Be ("{0}berf{1}llig" -f [char]0xDC, [char]0xE4)
        Get-HUWuStateName 'gibtsnicht' | Should -Be 'gibtsnicht'
        Get-HUWuStaleDays | Should -Be 30
        (@(Get-HUWuStates) | Where-Object Key -eq 'keinsync').Tip | Should -Match ' 30 Tagen'
    }
}

Describe 'WIN-Updates Zustand: Fristende' {
    It 'nichts fehlt: kein Fristende' {
        $x = Get-HUWuDue (Get-HUWuBuildInfo '10.0.26200.10248') $script:Cat 12
        $x.Missing | Should -Be 0
        $x.Due | Should -BeNullOrEmpty
    }
    It 'ein Update fehlt: Erscheinen plus Frist' {
        $x = Get-HUWuDue (Get-HUWuBuildInfo '10.0.26200.9974') $script:Cat 12
        $x.Missing | Should -Be 1
        ([datetime]$x.Due).ToUniversalTime().ToString('yyyy-MM-dd HH:mm') | Should -Be '2026-12-20 00:00'
    }
    It 'mehrere fehlen: das frueheste Fristende gilt' {
        $x = Get-HUWuDue (Get-HUWuBuildInfo '10.0.26200.9711') $script:Cat 12
        $x.Missing | Should -Be 2
        ([datetime]$x.Due).ToUniversalTime().ToString('yyyy-MM-dd HH:mm') | Should -Be '2026-11-22 00:00'
    }
    It 'Build nicht im Katalog: nichts' {
        $x = Get-HUWuDue (Get-HUWuBuildInfo '10.0.22631.1') $script:Cat 12
        $x.Missing | Should -Be 0
        $x.Due | Should -BeNullOrEmpty
    }
    It 'Einstufung und Datum widersprechen sich nie (Grenze auf die Sekunde)' {
        $bi = Get-HUWuBuildInfo '10.0.26200.9974'
        $due = (Get-HUWuDue $bi $script:Cat 12).Due
        Test-HUWuInGrace $bi $script:Cat 12 $due | Should -BeTrue
        Test-HUWuInGrace $bi $script:Cat 12 $due.AddSeconds(1) | Should -BeFalse
    }
}

Describe 'WIN-Updates Zustand: je Geraet' {
    It 'aktuell, Frist laeuft, ueberfaellig aus dem Patchstand' {
        $i = & $script:Inv @((& $script:Dev '10.0.26200.10248'), (& $script:Dev '10.0.26200.9974'), (& $script:Dev '10.0.26200.9711'))
        (@($i.Devices | ForEach-Object { $_.Zustand }) -join ',') | Should -Be 'aktuell,frist,ueberfaellig'
    }
    It 'Frist laeuft: Fristende am Geraet, keine Tage; ueberfaellig: Tage, kein Fristende' {
        $i = & $script:Inv @((& $script:Dev '10.0.26200.9974'), (& $script:Dev '10.0.26200.9711'))
        ([datetime]$i.Devices[0].FristBis).ToUniversalTime().ToString('yyyy-MM-dd HH:mm') | Should -Be '2026-12-20 00:00'
        $i.Devices[0].UeberfaelligTage | Should -BeNullOrEmpty
        $i.Devices[1].FristBis | Should -BeNullOrEmpty
        $i.Devices[1].UeberfaelligTage | Should -BeGreaterThan 19
        $i.Devices[1].UeberfaelligTage | Should -BeLessThan 23
    }
    It 'Kein Sync hat Vorrang vor jedem Patchstand' {
        $i = & $script:Inv @((& $script:Dev '10.0.26200.10248' $true), (& $script:Dev '10.0.26200.9974' $true), (& $script:Dev '10.0.26200.9711' $true), (& $script:Dev '10.0.22631.1' $true))
        (@($i.Devices | ForEach-Object { $_.Zustand } | Select-Object -Unique) -join ',') | Should -Be 'keinsync'
    }
    It 'Build ohne Katalog: unbekannt' {
        $i = & $script:Inv @((& $script:Dev '10.0.22631.1'))
        $i.Devices[0].Zustand | Should -Be 'unbekannt'
    }
    It 'der alte Patchstand bleibt fuer aeltere Zusatzmodule erhalten' {
        $i = & $script:Inv @((& $script:Dev '10.0.26200.10248'), (& $script:Dev '10.0.26200.9974'), (& $script:Dev '10.0.26200.9711' $true))
        (@($i.Devices | ForEach-Object { $_.Patchstand }) -join ',') | Should -Be 'aktuell,frist,veraltet'
    }
    It 'zweimal anwenden aendert nichts; nach Ablauf der Frist wird aus Frist laeuft ueberfaellig' {
        $i = & $script:Inv @((& $script:Dev '10.0.26200.9974'))
        Set-HUWuGrace $i $script:Now
        $i.Devices[0].Zustand | Should -Be 'frist'
        Set-HUWuGrace $i ([datetime]'2027-01-20')
        $i.Devices[0].Zustand | Should -Be 'ueberfaellig'
        $i.Devices[0].Patchstand | Should -Be 'zurueck'
        $i.Devices[0].FristBis | Should -BeNullOrEmpty
    }
    It 'steht der Patchstand schon auf frist, fehlt aber nichts oder kennt der Katalog den Build nicht, wird er neu berechnet' {
        $d1 = & $script:Dev '10.0.26200.10248'; $d1.Patchstand = 'frist'
        $d2 = & $script:Dev '10.0.22631.1'; $d2.Patchstand = 'frist'
        $i = & $script:Inv @($d1, $d2)
        (@($i.Devices | ForEach-Object { "$($_.Patchstand)/$($_.Zustand)" }) -join ',') | Should -Be 'aktuell/aktuell,unbekannt/unbekannt'
    }
    It 'Export und Textfilter lassen die versteckte Spalte TenantKey aus' {
        $ui = [IO.File]::ReadAllText((Join-Path $script:Root 'Functions\UI-WinUpdates.ps1'))
        $ui | Should -Match '-ExcludeProperty Key, TenantKey,'
        $ui | Should -Match "-notin 'Key', 'TenantKey', 'Id'"
    }
    It 'Geraet ohne das Feld Zustand: aus Patchstand und OhneSync abgeleitet' {
        Get-HUWuStateOf ([pscustomobject]@{ Patchstand = 'zurueck'; OhneSync = $false }) | Should -Be 'ueberfaellig'
        Get-HUWuStateOf ([pscustomobject]@{ Patchstand = 'veraltet' }) | Should -Be 'ueberfaellig'
        Get-HUWuStateOf ([pscustomobject]@{ Patchstand = 'aktuell'; OhneSync = $true }) | Should -Be 'keinsync'
        Get-HUWuStateOf ([pscustomobject]@{ Patchstand = 'frist'; OhneSync = $false }) | Should -Be 'frist'
        Get-HUWuStateOf ([pscustomobject]@{ Name = 'x' }) | Should -Be 'unbekannt'
        Get-HUWuStateOf $null | Should -Be 'unbekannt'
    }
}

Describe 'WIN-Updates Zustand: Uebersicht und Kurzfassung' {
    BeforeEach {
        $script:I1 = & $script:Inv @((& $script:Dev '10.0.26200.10248'), (& $script:Dev '10.0.26200.9974'), (& $script:Dev '10.0.26200.9974'), (& $script:Dev '10.0.26200.9711'),
            (& $script:Dev '10.0.26200.9711' $true), (& $script:Dev '10.0.22631.1'))
    }
    It 'Zaehlung kennt jeden Zustand, auch mit 0, und fremde Schluessel landen bei unbekannt' {
        $c = Get-HUWuStateCounts @($script:I1.Devices)
        (@($c.Keys) -join ',') | Should -Be 'aktuell,frist,ueberfaellig,keinsync,unbekannt'
        (@($c.Values) -join ',') | Should -Be '1,2,1,1,1'
        $x = Get-HUWuStateCounts @([pscustomobject]@{ Zustand = 'neu-und-fremd' })
        $x['unbekannt'] | Should -Be 1
        (Get-HUWuStateCounts @())['aktuell'] | Should -Be 0
    }
    It 'Uebersicht: die Zustandsspalten ergeben in jeder Zeile die Geraetezahl' {
        $i2 = & $script:Inv @((& $script:Dev '10.0.26200.9711' $false 'b'), (& $script:Dev '10.0.26200.10248' $true 'b')) 'b'
        $m = @(Get-HUWuMatrix @($script:I1, $i2) @{ a = 'Schule A'; b = 'Schule B' } $script:Now)
        $m.Count | Should -Be 3
        foreach ($r in $m) {
            $sum = 0; foreach ($s in @(Get-HUWuStates)) { $sum += [int]$r.($s.Name) }
            $sum | Should -Be $r.Geraete
        }
        ($m | Measure-Object Geraete -Sum).Sum | Should -Be 8
    }
    It 'Uebersicht: Spalten in fester Reihenfolge, Zahlen als Zahl, Tenant-Schluessel fuer den Doppelklick' {
        $m = @(Get-HUWuMatrix @($script:I1) @{ a = 'Schule A' } $script:Now)
        $erw = @('Tenant', 'Version', 'Neuester Patch', 'Geraete') + @(Get-HUWuStates | ForEach-Object { $_.Name }) + @('Support', 'TenantKey')
        (@($m[0].PSObject.Properties.Name) -join '|') | Should -Be ($erw -join '|')
        $m[0].Geraete | Should -BeOfType [int]
        $m[0].Aktuell | Should -BeOfType [int]
        $m[0].TenantKey | Should -Be 'a'
        $m[0].Version | Should -Match '26200'
    }
    It 'Uebersicht: gleiche Version nebeneinander, Tenants nach Namen' {
        $i2 = & $script:Inv @((& $script:Dev '10.0.26200.10248' $false 'b')) 'b'
        $m = @(Get-HUWuMatrix @($i2, $script:I1) @{ a = 'Schule A'; b = 'Schule B' } $script:Now)
        (@($m | ForEach-Object { "$($_.BuildNr)$($_.Tenant)" }) -join ',') | Should -Be 'Schule A,Schule B,Schule A'
    }
    It 'Kurzfassung: je Zustand eine Zahl, Fristende genannt, Unbekannt nur wenn vorhanden' {
        $s = Get-HUWuSummary $script:I1
        $s.Text | Should -Match '^6 Geraete: Aktuell 1, Frist l.uft 2 \(bis 20\.12\.\), .berf.llig 1, Kein Sync 1, Unbekannt 1$'
        $s.Overdue | Should -Be 1; $s.NoSync | Should -Be 1; $s.Unknown | Should -Be 1
        ([datetime]$s.Due).ToUniversalTime().ToString('yyyy-MM-dd HH:mm') | Should -Be '2026-12-20 00:00'
        (Get-HUWuSummary (& $script:Inv @((& $script:Dev '10.0.26200.10248')))).Text | Should -Match '^1 Geraete: Aktuell 1, Frist l.uft 0, .berf.llig 0, Kein Sync 0$'
    }
    It 'Kurzfassung: die alten Eigenschaften gibt es weiter (aeltere Zusatzmodule)' {
        $s = Get-HUWuSummary $script:I1
        $s.Total | Should -Be 6; $s.Current | Should -Be 1; $s.InGrace | Should -Be 2; $s.Old | Should -Be 2; $s.Stale | Should -Be 1
    }
}

Describe 'WIN-Updates Zustand: Ampel' {
    BeforeAll {
        $script:Mk = { param([int]$akt, [int]$fri, [int]$ueb, [int]$ks)
            $d = @()
            for ($n = 0; $n -lt $akt; $n++) { $d += [pscustomobject]@{ Version = 'W'; Patchstand = 'aktuell'; OhneSync = $false } }
            for ($n = 0; $n -lt $fri; $n++) { $d += [pscustomobject]@{ Version = 'W'; Patchstand = 'frist'; OhneSync = $false } }
            for ($n = 0; $n -lt $ueb; $n++) { $d += [pscustomobject]@{ Version = 'W'; Patchstand = 'veraltet'; OhneSync = $false } }
            for ($n = 0; $n -lt $ks; $n++) { $d += [pscustomobject]@{ Version = 'W'; Patchstand = 'veraltet'; OhneSync = $true } }
            [pscustomobject]@{ Tenant = 'a'; Devices = $d }
        }
    }
    It 'ohne Geraete grau' { (Get-HUWuSummary (& $script:Mk 0 0 0 0)).Ampel | Should -Be 'grau' }
    It 'nur aktuell und Frist laeuft: gruen' { (Get-HUWuSummary (& $script:Mk 5 95 0 0)).Ampel | Should -Be 'gruen' }
    It 'ein Ueberfaelliger: gelb' { (Get-HUWuSummary (& $script:Mk 50 49 1 0)).Ampel | Should -Be 'gelb' }
    It 'bis 10 Prozent der Geraete mit Sync ueberfaellig: gelb, darueber rot' {
        (Get-HUWuSummary (& $script:Mk 90 0 10 0)).Ampel | Should -Be 'gelb'
        (Get-HUWuSummary (& $script:Mk 89 0 11 0)).Ampel | Should -Be 'rot'
    }
    It 'kleine Tenants: zwei Ueberfaellige sind noch gelb, drei rot' {
        (Get-HUWuSummary (& $script:Mk 3 0 2 0)).Ampel | Should -Be 'gelb'
        (Get-HUWuSummary (& $script:Mk 3 0 3 0)).Ampel | Should -Be 'rot'
    }
    It 'Kein Sync macht nie rot: bis 10 Prozent gruen, darueber gelb' {
        (Get-HUWuSummary (& $script:Mk 90 0 0 10)).Ampel | Should -Be 'gruen'
        (Get-HUWuSummary (& $script:Mk 20 0 0 80)).Ampel | Should -Be 'gelb'
    }
    It 'Ueberfaellige werden an den Geraeten mit Sync gemessen' {
        # 100 Geraete, 60 ohne Sync, 5 ueberfaellig: 5 von 40 = 12,5 % -> rot (an allen gemessen waeren es 5 %)
        (Get-HUWuSummary (& $script:Mk 35 0 5 60)).Ampel | Should -Be 'rot'
    }
}

Describe 'WIN-Updates Zustand: Oberflaeche' {
    BeforeAll {
        $script:Ui = [IO.File]::ReadAllText((Join-Path $script:Root 'Functions\UI-WinUpdates.ps1'))
        $script:Xaml = [IO.File]::ReadAllText((Join-Path $script:Root 'XAML\MainWindow.xaml'))
        $script:Core = [IO.File]::ReadAllText((Join-Path $script:Root 'Core\HU.WinUpdate.psm1'))
    }
    It 'je Zustand genau ein Haken, im Fenster vorhanden und mit Hilfetext' {
        $m = [regex]::Match($script:Ui, '\$script:HUWuStateChecks = \[ordered\]@\{([^}]*)\}')
        $m.Success | Should -BeTrue
        $map = @{}; foreach ($p in [regex]::Matches($m.Groups[1].Value, "(\w+) = '(\w+)'")) { $map[$p.Groups[1].Value] = $p.Groups[2].Value }
        (@($map.Keys | Sort-Object) -join ',') | Should -Be (@(Get-HUWuStates | ForEach-Object { $_.Key } | Sort-Object) -join ',')
        @($map.Values | Select-Object -Unique).Count | Should -Be 5
        foreach ($n in $map.Values) { $script:Xaml | Should -Match ('x:Name="{0}"[^>]*IsChecked="True"[^>]*ToolTip="[^"]{{20,}}"' -f $n) }
    }
    It 'die alten Haken gibt es nicht mehr, weder im Fenster noch im Code' {
        foreach ($n in 'chkWuBehind', 'chkWuStale', 'chkWuActive') {
            $script:Xaml | Should -Not -Match $n
            $script:Ui | Should -Not -Match $n
        }
    }
    It 'Beschriftung und Hilfetext der Haken, Zeilen-Hilfetext und Spaltenkopf kommen aus dem Kern' {
        $script:Ui | Should -Match '\$c\[\$n\]\.Content = "\$\(\$st\.Name\)"; \$c\[\$n\]\.ToolTip = "\$\(\$st\.Tip\)"'
        $script:Ui | Should -Match '\$e\.Row\.ToolTip = \$tip'
        $script:Ui | Should -Match 'ToolTipProperty\), "\$\(\$st\.Tip\)"'
        $script:Ui | Should -Match 'New-Object System\.Windows\.Style \(\[System\.Windows\.Controls\.Primitives\.DataGridColumnHeader\]\), \$s\.ColumnHeaderStyle'
    }
    It 'Filter und Geraeteliste nehmen den Zustand aus dem Kern' {
        $script:Ui | Should -Match '\$script:HUWuStateChecks\["\$\(Get-HUWuStateOf \$D\)"\]'
        $script:Ui | Should -Match 'Patchstand = \(Get-HUWuStateName \(Get-HUWuStateOf \$_\)\)'
        $script:Ui | Should -Not -Match 'Get-HUWuPatchText'
    }
    It 'Doppelklick in der Uebersicht nimmt Version und Tenant mit, die Auswahl links hebt beides auf' {
        $script:Ui | Should -Match "\`$tk0 = ""\`$\(Get-HUWuCell \`$it 'TenantKey'\)"""
        $script:Ui | Should -Match '\$script:WuDevFilter = \$ver; \$script:WuDevTenant = \$tk0'
        ([regex]::Matches($script:Ui, "\`$script:WuDevFilter = ''; \`$script:WuDevTenant = ''")).Count | Should -Be 2
        $script:Ui | Should -Match "-in 'Key', 'TenantKey'"
    }
    It 'Spalten mit Umlaut findet Get-HUWuCell ueber die Ueberschrift' {
        $script:Ui | Should -Match '\[string\]::Equals\("\$\(\$col\.Caption\)", \$Name, \[StringComparison\]::Ordinal\)'
    }
    It 'die 30 Tage stehen im Kern nur an einer Stelle' {
        ([regex]::Matches($script:Core, '\$script:HUWuStaleDays = ')).Count | Should -Be 1
        $script:Ui | Should -Not -Match 'TotalDays -gt 30'
    }
    It 'Uebersicht als Kopf, Kacheln und Balken: Platz im Fenster, Tabelle in der Uebersicht ausgeblendet' {
        $script:Xaml | Should -Match '<WrapPanel DockPanel\.Dock="Top" x:Name="pnlWuHead"[^>]*Visibility="Collapsed"/>'
        $script:Xaml | Should -Match '<ScrollViewer x:Name="svWuOver"[^>]* Visibility="Collapsed"[^>]* VerticalScrollBarVisibility="Auto"'
        $script:Xaml | Should -Match '<StackPanel x:Name="pnlWuOver"'
        foreach ($fn in 'New-HUWuTenantHead', 'New-HUWuVersionBars', 'Update-HUWuHead') { $script:Ui | Should -Match "function $fn\(" }
        $script:Ui | Should -Match "\`$c\['gridWu'\]\.Visibility = \`$\(if \(\`$matrix\) \{ 'Collapsed' \} else \{ 'Visible' \}\)"
    }
    It 'Kacheln und Balken nehmen Namen, Farbe und Hilfetext aus dem Kern, ein Klick auf eine Version zeigt ihre Geraete' {
        $script:Ui | Should -Match '\$g\.ToolTip = "\$\(\$st\.Name\): \$\(\$st\.Tip\)"'
        $script:Ui | Should -Match 'Get-HUBrush "\$\(\$st\.Accent\)" ''Fg'''
        $script:Ui | Should -Match 'GridLength\]::new\(\[double\]\$z, \[System\.Windows\.GridUnitType\]::Star\)'
        $script:Ui | Should -Match '\$script:WuDevFilter = \$p\[1\]; \$script:WuDevTenant = \$p\[0\]'
        $script:Ui | Should -Match "-like 'abgelaufen\*'\) \{"
        foreach ($x in @(Get-HUWuStates)) { "$($x.Accent)" | Should -Match '^#[0-9A-F]{6}$' }
        @(Get-HUWuStates | ForEach-Object { $_.Accent } | Select-Object -Unique).Count | Should -Be 5
    }
    It 'Hilfetexte mit kleinem ue im Satz (Variablennamen unterscheiden Gross und Klein nicht)' {
        $kl = [string][char]0xFC; $gr = [string][char]0xDC
        $alle = (@(Get-HUWuStates | ForEach-Object { $_.Tip }) -join ' ')
        $alle | Should -MatchExactly "daf${kl}r"
        $alle | Should -MatchExactly " ${kl}ber "
        $alle | Should -Not -MatchExactly "[a-z ]${gr}[a-z]"
    }
    It 'Kopfsatz und Kachel zaehlen aktuell gleich und folgen denselben Haken wie die Balken' {
        $script:Ui | Should -Match '\$\(\[int\]\$s\.States\[''aktuell''\]\) von \$\(\$s\.Total\)'
        $script:Ui | Should -Not -Match '\$\(\$s\.Current\) von'
        $script:Ui | Should -Match '(?m)^    Update-HUWuHead \$hi \$names \$rows'
        $script:Ui | Should -Match '\$hi = @\(foreach \(\$i in \$invs\).*Test-HUWuDeviceFilter \$_'
    }
    It 'keine Prozentspalten mehr in der Uebersicht' {
        $m = @(Get-HUWuMatrix @([pscustomobject]@{ Tenant = 'a'; Catalog = @{}; Devices = @([pscustomobject]@{ Version = 'W'; BuildNr = 1; Patchstand = 'aktuell' }) }))
        @($m[0].PSObject.Properties.Name | Where-Object { $_ -like '*%*' }).Count | Should -Be 0
    }
}
