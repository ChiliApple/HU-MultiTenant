#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests (Pester 5) fuer das mitgelieferte Modul Autopilot (Modules\Autopilot) - reine Funktionen und Aufbau, ohne Graph und ohne Oberflaeche.
#>
BeforeAll {
    $script:App = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:Root = Join-Path (Join-Path $script:App 'Modules') 'Autopilot'
    . (Join-Path $script:Root 'Autopilot.Archiv.ps1')
    $script:Tmp = Join-Path ([IO.Path]::GetTempPath()) ('HU-AP-Test-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:Tmp -Force | Out-Null
}
AfterAll { Remove-Item -LiteralPath $script:Tmp -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'addon.json' {
    It 'Kennung, Version, Mindestversion und Reiter' {
        $j = Get-Content -LiteralPath (Join-Path $script:Root 'addon.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $j.id | Should -Be 'Autopilot'
        ($j.version -as [version]) | Should -Not -BeNullOrEmpty
        ($j.minApp -as [version]) | Should -BeGreaterOrEqual ([version]'2.5.2')
        $j.tab.init | Should -Be 'Initialize-HUAddonAutopilot'
        Test-Path -LiteralPath (Join-Path $script:Root $j.tab.xaml) | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Root $j.tab.script) | Should -BeTrue
    }
    It 'CHANGELOG hat einen Abschnitt fuer die Version (Release-Text der CI)' {
        $j = Get-Content -LiteralPath (Join-Path $script:Root 'addon.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        (Get-Content -LiteralPath (Join-Path $script:Root 'CHANGELOG.md') -Raw -Encoding UTF8) | Should -Match ("(?m)^## v" + [regex]::Escape($j.version) + '\b')
    }
}

Describe 'Hash-Archiv' {
    It 'Seriennummer: ohne Leerzeichen, gross' {
        ConvertTo-APSerialKey ' ab 12 c ' | Should -Be 'AB12C'
    }
    It 'Hash-Text: zu kurz oder kein Base64 wird abgelehnt' {
        Test-APHashText 'abc' | Should -BeFalse
        Test-APHashText ('!' * 1200) | Should -BeFalse
        Test-APHashText ([Convert]::ToBase64String((New-Object byte[] 900))) | Should -BeTrue
    }
    It 'Zusammenfuehren: gleicher Hash bei gleicher Seriennummer ist schon bekannt' {
        $h = [Convert]::ToBase64String((New-Object byte[] 900))
        $a = New-APArchivEintrag -Seriennummer 'PF1' -Hash $h -Quelle 'Datei'
        $b = New-APArchivEintrag -Seriennummer 'pf1 ' -Hash $h -Quelle 'Intune'
        $m = Merge-APArchiv @($a) @($b)
        $m.Neu | Should -Be 0; $m.Bekannt | Should -Be 1; @($m.Liste).Count | Should -Be 1
    }
    It 'Ablage verschluesselt (DPAPI) und wieder lesbar' -Skip:($env:OS -ne 'Windows_NT') {
        $h = [Convert]::ToBase64String((New-Object byte[] 900))
        Save-APArchiv 'T1' @((New-APArchivEintrag -Seriennummer 'PF1' -Hash $h -Quelle 'Datei')) $script:Tmp
        $f = Get-APArchivDatei 'T1' $script:Tmp
        [IO.File]::ReadAllText($f) | Should -Not -Match 'PF1'
        @(Read-APArchiv 'T1' $script:Tmp)[0].Seriennummer | Should -Be 'PF1'
    }
}

Describe 'Modul-Aufbau (wie die CI eines Zusatzmoduls)' {
    It 'Skripte ohne Syntaxfehler, Nicht-ASCII nur mit BOM' {
        foreach ($f in Get-ChildItem -LiteralPath $script:Root -Filter '*.ps1' -File) {
            $e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$e)
            @($e).Count | Should -Be 0 -Because $f.Name
            $b = [IO.File]::ReadAllBytes($f.FullName)
            $bom = ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
            ($bom -or -not @($b | Where-Object { $_ -gt 0x7F }).Count) | Should -BeTrue -Because $f.Name
        }
    }
    It 'Tab.xaml gueltig, Theme-Platzhalter, Namen mit Praefix ap, alle benutzten Steuerelemente vorhanden' {
        $xaml = Get-Content -LiteralPath (Join-Path $script:Root 'Tab.xaml') -Raw -Encoding UTF8
        { [void][xml]$xaml } | Should -Not -Throw
        $xaml | Should -Match '<!--HU:THEME-->'
        # Schluessel, die das Theme schon setzt, duerfen im Reiter nicht noch einmal stehen (sonst laedt der Reiter nicht: doppelter Schluessel)
        $theme = Get-Content -LiteralPath (Join-Path (Join-Path $script:App 'XAML') 'Theme.xaml') -Raw -Encoding UTF8
        foreach ($k in @([regex]::Matches($theme, 'x:Key="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })) { $xaml | Should -Not -Match ('x:Key="' + [regex]::Escape($k) + '"') -Because $k }
        $names = @([regex]::Matches($xaml, 'x:Name="([A-Za-z0-9_]+)"') | ForEach-Object { $_.Groups[1].Value })
        @($names | Where-Object { $_ -notmatch '^(ap|tab)' }).Count | Should -Be 0
        $code = Get-Content -LiteralPath (Join-Path $script:Root 'Addon.ps1') -Raw -Encoding UTF8
        foreach ($m in [regex]::Matches($code, "Controls\['(ap[A-Z][A-Za-z0-9]+)'\]")) { $names | Should -Contain $m.Groups[1].Value }
    }
    It 'StrictMode: jede $script:AP-Variable ist auf oberster Ebene vorbelegt' {
        $top = @('Addon.ps1', 'Autopilot.Core.ps1', 'Autopilot.Archiv.ps1') | ForEach-Object { Get-Content -LiteralPath (Join-Path $script:Root $_) -Encoding UTF8 }
        $init = @($top | Where-Object { $_ -match '^\$script:' } | ForEach-Object { [regex]::Matches($_, '\$script:(\w+)\s*=') | ForEach-Object { $_.Groups[1].Value } })
        $code = Get-Content -LiteralPath (Join-Path $script:Root 'Addon.ps1') -Raw -Encoding UTF8
        foreach ($v in @([regex]::Matches($code, '\$script:(AP\w+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)) { $init | Should -Contain $v }
    }
}

Describe 'Uebersicht: Zeitfilter nur letzte' {
    BeforeAll {
        $r = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
        $script:ApCode = Get-Content -LiteralPath (Join-Path $r 'Modules\Autopilot\Addon.ps1') -Raw -Encoding UTF8
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $r 'Modules\Autopilot\Addon.ps1'), [ref]$null, [ref]$null)
        foreach ($n in 'Get-APZeitAb', 'Test-APZeitNeu') {
            $fn = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }.GetNewClosure(), $true)
            . ([scriptblock]::Create($fn.Extent.Text))
        }
        $script:ApXaml = Get-Content -LiteralPath (Join-Path $r 'Modules\Autopilot\Tab.xaml') -Raw -Encoding UTF8
        $script:ApCore = Get-Content -LiteralPath (Join-Path $r 'Modules\Autopilot\Autopilot.Core.ps1') -Raw -Encoding UTF8
    }
    It 'Beginn: Stunden zurueck, heute ab Mitternacht' {
        $j = [datetime]'2026-11-23 10:30:45'
        Get-APZeitAb 24 $j | Should -Be ([datetime]'2026-11-22 10:30:45')
        Get-APZeitAb 4 $j | Should -Be ([datetime]'2026-11-23 06:30:45')
        Get-APZeitAb 0 $j | Should -Be ([datetime]'2026-11-23 00:00:00')
        # kurz nach Mitternacht: heute ist enger als 4 Stunden
        Get-APZeitAb 0 ([datetime]'2026-11-23 00:05:00') | Should -Be ([datetime]'2026-11-23 00:00:00')
    }
    It 'Zeit im Zeitraum: Grenze zaehlt mit der ganzen Minute, leer und unlesbar nie' {
        $ab = [datetime]'2026-11-22 10:30:45'
        Test-APZeitNeu '2026-11-22 10:31' $ab | Should -BeTrue
        Test-APZeitNeu '2026-11-22 10:30' $ab | Should -BeTrue
        Test-APZeitNeu '2026-11-22 10:29' $ab | Should -BeFalse
        # echte Uhrzeit hat Bruchteile unter einer Millisekunde: die Grenzminute zaehlt trotzdem
        $echt = ([datetime]'2026-11-22 14:01:06').AddTicks(706993)
        Test-APZeitNeu '2026-11-22 14:01' $echt | Should -BeTrue
        Test-APZeitNeu '2026-11-22 14:00' $echt | Should -BeFalse
        $jetzt = Get-APZeitAb 24 (Get-Date)
        Test-APZeitNeu $jetzt.ToString('yyyy-MM-dd HH:mm') $jetzt | Should -BeTrue
        Test-APZeitNeu '2026-11-23 09:00' $ab | Should -BeTrue
        Test-APZeitNeu '' $ab | Should -BeFalse
        Test-APZeitNeu '  ' $ab | Should -BeFalse
        Test-APZeitNeu '22.11.2026 11:00' $ab | Should -BeFalse
        Test-APZeitNeu 'nein' $ab | Should -BeFalse
    }
    It 'heute: gestern 23:59 faellt heraus, heute 00:00 bleibt' {
        $ab = Get-APZeitAb 0 ([datetime]'2026-11-23 08:00:00')
        Test-APZeitNeu '2026-11-22 23:59' $ab | Should -BeFalse
        Test-APZeitNeu '2026-11-23 00:00' $ab | Should -BeTrue
    }
    It 'Zeitraeume und Zeitbasis stehen an einer Stelle, die Felder gibt es in der Zeile' {
        $script:ApCode | Should -Match "(?m)^\`$script:APZeitSpannen = .*'4 h'.*'24 h'.*'48 h'.*'heute'; Stunden = 0"
        $script:ApCode | Should -Match "(?m)^\`$script:APZeitBasis = .*Feld = 'EingerichtetAm'.*Feld = 'ProfilZugewiesenAm'"
        $script:ApCore | Should -Match "(?m)^\s+EingerichtetAm\s+="
        $script:ApCore | Should -Match "(?m)^\s+ProfilZugewiesenAm\s+=.*deploymentProfileAssignedDateTime"
    }
    It 'Steuerelemente vorhanden, Haken startet aus, Liste zeichnet nur bei gesetztem Haken neu' {
        foreach ($n in 'apChkZeit', 'apCmbZeit', 'apCmbZeitBasis') { $script:ApXaml | Should -Match ('x:Name="' + $n + '"') }
        ([regex]::Match($script:ApXaml, '<CheckBox x:Name="apChkZeit"[^>]*>').Value) | Should -Not -Match 'IsChecked'
        $script:ApCode | Should -Match "apCmbZeit\.Add_SelectionChanged\(\{ if \(\`$script:Controls\['apChkZeit'\]\.IsChecked\) \{ Update-APGrid \} \}\)"
        $script:ApCode | Should -Match "apCmbZeitBasis\.Add_SelectionChanged\(\{ if \(\`$script:Controls\['apChkZeit'\]\.IsChecked\) \{ Update-APGrid \} \}\)"
        $script:ApCode | Should -Not -Match "Set-HUStateValue 'apChkZeit'"
    }
}

Describe 'Hash speichern: Dateiname mit Seriennummer' {
    BeforeAll {
        $r = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $r 'Modules\Autopilot\Addon.ps1'), [ref]$null, [ref]$null)
        $fn = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Get-APHashDateiname' }, $true)
        . ([scriptblock]::Create($fn.Extent.Text))
    }
    It 'ein Geraet, mehrere Geraete, unsichere Zeichen' {
        Get-APHashDateiname @('PF4W22X6') 'Schule A' ([datetime]'2026-10-27') | Should -Be 'Autopilot-Hash_PF4W22X6_20261027.csv'
        Get-APHashDateiname @('A1', 'B2', 'C3') 'Schule A' ([datetime]'2026-10-27') | Should -Be 'Autopilot-Hash_Schule_A_3-Geraete_20261027.csv'
        Get-APHashDateiname @('X/Y:Z') '' ([datetime]'2026-10-27') | Should -Be 'Autopilot-Hash_X_Y_Z_20261027.csv'
    }
}

Describe 'Pakete fuer Eltern: Texte, Werte, BitLocker' {
    BeforeAll {
        # Umlaute als Zeichencode, damit die Testdatei ASCII bleibt
        $script:ae = [string][char]0xE4; $script:ue = [string][char]0xFC
        $script:KeyTxt = '111111-222222-333333-444444-555555-666666-777777-888888'
        $script:V = [pscustomobject]@{
            Id = 'id1'; Tenant = 'T1'; Seriennummer = 'TEST0001'; Geraetename = ''; Benutzer = ''; Hersteller = 'Hersteller'; Modell = 'Modell X'
            GroupTag = 'TAG-1'; Start = '2026-11-30 07:16'; Wipe = 'kein Intune-Eintrag'; Art = 'Ausscheiden'; AadId = '00000000-0000-0000-0000-000000000001'
            Schritte = @([pscustomobject]@{ Zeit = '2026-11-30 07:16:53'; Schritt = 'Ausscheiden gestartet'; Ergebnis = 'Group Tag TAG-1, Profil zugewiesen, Primaerbenutzer ' })
        }
        $script:H = [pscustomobject]@{ Hash = [Convert]::ToBase64String((New-Object byte[] 900)); ProductId = '' }
        $script:K = @([pscustomobject]@{ Id = 'aaaaaaaa-0000-0000-0000-000000000001'; Laufwerk = 'Betriebssystem'; Schluessel = $script:KeyTxt })
    }
    It 'Umlaute nur fuer bekannte Wortstaemme, gespeicherte Woerter wie "neue" bleiben' {
        ConvertTo-APUmlaut 'Primaerbenutzer fuer Geraet geloescht' | Should -BeExactly "Prim$($ae)rbenutzer f$($ue)r Ger$($ae)t gel$([char]0xF6)scht"
        ConvertTo-APUmlaut 'neue Quelle, aktuell' | Should -BeExactly 'neue Quelle, aktuell'
        # Dateinamen und Adressen bleiben, wie sie sind
        ConvertTo-APUmlaut 'TEST0001_Geraet_Ausscheiden.zip, BitLocker-Schluessel: keiner' | Should -BeExactly "TEST0001_Geraet_Ausscheiden.zip, BitLocker-Schl$($ue)ssel: keiner"
        ConvertTo-APUmlaut 'fuer.pruefer@schule.example' | Should -BeExactly 'fuer.pruefer@schule.example'
        # Satzzeichen am Wortende hindert nicht
        ConvertTo-APUmlaut 'Eintrag geloescht. Spaeter pruefen!' | Should -BeExactly "Eintrag gel$([char]0xF6)scht. Sp$($ae)ter pr$($ue)fen!"
    }
    It 'Gruppenpruefung mit Positivliste: nur eine reine Oder-Kette mit dem Tag in devicePhysicalIds -any (_ -eq ...) ist sicher' {
        # 2.6.27: "sicher" entscheidet allein Test-APRegelFaengtTag (kleine Grammatik). Faelle aus allen Pruefrunden von 2.6.26,
        # die "sicher"-Faelle am 30.11.2026 bei Entra (evaluateDynamicMembership) gegen ein echtes Geraet gegengeprueft.
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Root 'Autopilot.Core.ps1'), [ref]$null, [ref]$null)
        foreach ($n in 'Get-APRegelTerme', 'Find-APTagGruppen', 'New-APGruppenRegel', 'Get-APRegelToken', 'Test-APRegelFaengtTag') { . ([scriptblock]::Create(($ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true)).Extent.Text)) }
        . ([scriptblock]::Create(($ast.Find({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq '$script:APRegelToken' }, $true)).Extent.Text))
        $art = { param($regel, $tag) $r = @(Find-APTagGruppen $tag @([pscustomobject]@{ Id = '1'; Name = 'G'; Regel = $regel; Profile = @('P'); Verarbeitung = 'On' })); if ($r.Count) { $r[0].Art } else { '' } }
        $eq = '(device.devicePhysicalIds -any (_ -eq "[OrderID]:TAG-A"))'
        $d = [string][char]0x2013
        # sicher
        & $art $eq 'TAG-A' | Should -Be 'sicher'
        & $art "$eq -or (device.extensionAttribute1 -eq `"2025`")" 'TAG-A' | Should -Be 'sicher' -Because '-or mit anderem Attribut'
        & $art "$eq -or (device.displayName -startsWith `"X-`")" 'TAG-A' | Should -Be 'sicher'
        & $art "$eq or (device.displayName -eq `"x`")" 'TAG-A' | Should -Be 'sicher' -Because 'or ohne Bindestrich'
        & $art '(device.devicePhysicalIds any (_ eq "[OrderID]:TAG-A"))' 'TAG-A' | Should -Be 'sicher' -Because 'any/eq ohne Bindestrich'
        & $art "$eq -or (device.displayName -eq `"PC 1 -and 2`")" 'TAG-A' | Should -Be 'sicher' -Because '-and nur im Text'
        & $art '(device.devicePhysicalIds -any (_ -eq "[orderid]:tag-a"))' 'TAG-A' | Should -Be 'sicher' -Because 'Gross/Klein egal'
        & $art "((device.displayName -eq `"x`") -or ($eq))" 'TAG-A' | Should -Be 'sicher' -Because 'Klammern'
        & $art "$eq -or (device.devicePhysicalIds -any (_ -eq `"[OrderID]:TAG-B`"))" 'TAG-B' | Should -Be 'sicher'
        # unsicher
        & $art "$eq -and (device.accountEnabled -eq true)" 'TAG-A' | Should -Be 'unsicher'
        & $art "$eq and (device.accountEnabled -eq true)" 'TAG-A' | Should -Be 'unsicher' -Because 'and ohne Bindestrich'
        & $art "(device.accountEnabled -eq true)-and$eq" 'TAG-A' | Should -Be 'unsicher'
        & $art "-not ($eq)" 'TAG-A' | Should -Be 'unsicher'
        & $art "not $eq" 'TAG-A' | Should -Be 'unsicher'
        & $art '(device.devicePhysicalIds -all (_ -eq "[OrderID]:TAG-A"))' 'TAG-A' | Should -Be 'unsicher'
        & $art '(device.devicePhysicalIds -any (_ -eq "[OrderID]:TAG-A" and _ -startsWith "[ZTDId]"))' 'TAG-A' | Should -Be 'unsicher'
        & $art '(device.devicePhysicalIds -any (_ -in ["[OrderID]:TAG-A","[OrderID]:TAG-B"]))' 'TAG-A' | Should -Be 'unsicher' -Because 'in-Liste an dieser Stelle nimmt Entra nicht an'
        & $art "$eq ${d}or (device.displayName -eq `"x`")" 'TAG-A' | Should -Be 'unsicher' -Because 'Gedankenstrich'
        foreach ($wert in '"a`""', '"a\""', '"a`"b"') { & $art "(device.displayName -eq $wert) -and $eq" 'TAG-A' | Should -Be 'unsicher' -Because "Wert $wert" }
        & $art ('(device.displayName -eq "a`"") -or ' + $eq) 'TAG-A' | Should -Be 'unsicher' -Because 'Backtick'
        & $art '(device.displayName -eq "[OrderID]:TAG-A")' 'TAG-A' | Should -Be 'unsicher' -Because 'falsche Eigenschaft: nicht sicher, zur Pruefung angezeigt'
        & $art '(device.devicePhysicalIds -any (_ -ne "[OrderID]:TAG-X"))' 'TAG-A' | Should -Be 'unsicher'
        & $art '(device.devicePhysicalIds -any (_ -startsWith "[OrderID]:TAG-"))' 'TAG-A' | Should -Be 'mehrere'
        & $art "$eq -or (device.unbekannt.x -eq `"y`")" 'TAG-A' | Should -Be 'unsicher' -Because 'unbekannter Aufbau'
        & $art $eq 'TAG-B' | Should -Be ''
        # Grammatik eng (checker 30.11.2026): Liste hinter eq, any ohne Klammer in einer Oder-Kette, zu tiefe Verschachtelung
        & $art '(device.devicePhysicalIds -any (_ -eq ["[OrderID]:TAG-A"]))' 'TAG-A' | Should -Be 'unsicher' -Because 'eq mit Liste nimmt Entra nicht an'
        & $art '(device.devicePhysicalIds -any (_ -eq ["x","[OrderID]:TAG-A"]))' 'TAG-A' | Should -Be 'unsicher'
        & $art 'device.displayName -eq "x" or device.devicePhysicalIds -any (_ -eq "[OrderID]:TAG-A")' 'TAG-A' | Should -Be 'unsicher' -Because 'any ohne Klammer hinter or'
        & $art 'device.devicePhysicalIds -any (_ -eq "[OrderID]:TAG-A")' 'TAG-A' | Should -Be 'sicher' -Because 'any allein ohne Klammer'
        & $art 'device.devicePhysicalIds -any (_ -eq "[OrderID]:TAG-A") -or (device.displayName -eq "x")' 'TAG-A' | Should -Be 'unsicher' -Because 'any ohne Klammer als erster Term'
        & $art '((device.displayName -eq "x") -or device.devicePhysicalIds -any (_ -eq "[OrderID]:TAG-A"))' 'TAG-A' | Should -Be 'unsicher' -Because 'any ohne Klammer in geklammerter Kette'
        & $art '(device.displayName -eq "x") -or (device.devicePhysicalIds -any (_ -eq "[OrderID]:TAG-A"))' 'TAG-A' | Should -Be 'sicher' -Because 'any in eigener Klammer'
        & $art ('(' * 25 + $eq + ')' * 25) 'TAG-A' | Should -Be 'unsicher' -Because 'zu tief verschachtelt'
        & $art ('(' * 5 + $eq + ')' * 5) 'TAG-A' | Should -Be 'sicher'
        # weitere sichere Schreibweisen (bei Entra gegengeprueft)
        & $art '(device.devicePhysicalIds -ANY (_ -EQ "[OrderID]:TAG-A")) -OR (device.displayName -eq "x")' 'TAG-A' | Should -Be 'sicher' -Because 'Grossschreibung'
        & $art "(device.devicePhysicalIds`t-any`r`n(_ -eq `"[OrderID]:TAG-A`"))" 'TAG-A' | Should -Be 'sicher' -Because 'Tabulator und Zeilenumbruch'
        & $art '(device.devicePhysicalIds -any (_ -eq "[OrderID]:TAG-X" -or _ -eq "[OrderID]:TAG-A"))' 'TAG-A' | Should -Be 'sicher' -Because 'mehrere Vergleiche mit or in any'
        & $art '(user.devicePhysicalIds -any (_ -eq "[OrderID]:TAG-A"))' 'TAG-A' | Should -Not -Be 'sicher' -Because 'falsche Eigenschaft'
        # Rundlauf: die Regel, die die App selbst anlegt, ist fuer jeden gueltigen Tag sicher
        foreach ($t in 'TAG-ALL', '2025-ALL', 'K1-AND', 'X_-not', 'A-Not-B', 'SN-2025', '-', '_') { & $art (New-APGruppenRegel $t) $t | Should -Be 'sicher' -Because $t }
    }
    It 'Gruppenwahl: bei mehreren sicheren Gruppen die mit Profil, Loeschen nur fuer die eigene -eq-Gruppe' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Root 'Autopilot.Core.ps1'), [ref]$null, [ref]$null)
        foreach ($n in 'New-APGruppenRegel', 'Select-APSichereGruppe', 'Find-APEigeneGruppe') { . ([scriptblock]::Create(($ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true)).Extent.Text)) }
        $ohne = [pscustomobject]@{ Name = 'AP-TAG-A'; Art = 'sicher'; Profile = @(); Aktiv = 'On'; VonApp = $true; Regel = (New-APGruppenRegel 'TAG-A') }
        $mit = [pscustomobject]@{ Name = 'Gruppe B'; Art = 'sicher'; Profile = @('Profil X'); Aktiv = 'On'; VonApp = $false; Regel = '' }
        $pause = [pscustomobject]@{ Name = 'A Pause'; Art = 'sicher'; Profile = @('Profil Y'); Aktiv = 'Paused'; VonApp = $false; Regel = '' }
        $uns = [pscustomobject]@{ Name = 'U'; Art = 'unsicher'; Profile = @('Profil Z'); Aktiv = 'On'; VonApp = $false; Regel = '' }
        (Select-APSichereGruppe @($ohne, $mit)).Name | Should -Be 'Gruppe B'
        (Select-APSichereGruppe @($pause, $mit, $ohne)).Name | Should -Be 'Gruppe B' -Because 'Verarbeitung On vor Paused'
        (Select-APSichereGruppe @($ohne)).Name | Should -Be 'AP-TAG-A'
        $nurAus = [pscustomobject]@{ Name = 'A Ausschluss'; Art = 'sicher'; Profile = @('Profil Q (ausgeschlossen)'); Aktiv = 'On'; VonApp = $false; Regel = '' }
        (Select-APSichereGruppe @($nurAus, $mit)).Name | Should -Be 'Gruppe B' -Because 'Ausschluss ist kein Profil'
        Select-APSichereGruppe @($uns) | Should -BeNullOrEmpty
        (Find-APEigeneGruppe @($mit, $ohne) 'TAG-A').Name | Should -Be 'AP-TAG-A'
        $erweitert = [pscustomobject]@{ Name = 'AP-TAG-A'; Art = 'sicher'; Profile = @(); Aktiv = 'On'; VonApp = $true; Regel = "$(New-APGruppenRegel 'TAG-A') -or (device.displayName -eq `"x`")" }
        Find-APEigeneGruppe @($erweitert) 'TAG-A' | Should -BeNullOrEmpty -Because 'erweiterte Regel wird nicht zum Loeschen angeboten'
        Find-APEigeneGruppe @($mit) 'TAG-A' | Should -BeNullOrEmpty
    }
    It 'Reiter fuer genau einen Tenant: nur bei genau einem Haken, nie der erste von mehreren' {
        Get-APEinzigerTenant @() | Should -Be ''
        Get-APEinzigerTenant @('T1') | Should -Be 'T1'
        Get-APEinzigerTenant @('T1', 'T2') | Should -Be '' -Because 'nicht auf den ersten Haken ausweichen'
        Get-APEinzigerTenant @('', 'T2') | Should -Be 'T2'
        Get-APEinTenantHinweis 1 | Should -Be ''
        Get-APEinTenantHinweis 0 | Should -Match 'einen Tenant anhaken'
        Get-APEinTenantHinweis 3 | Should -Match '3 Tenants angehakt'
        # das Dropdown ist weg, die Hinweisflaechen sind da
        $xaml = Get-Content -LiteralPath (Join-Path $script:Root 'Tab.xaml') -Raw -Encoding UTF8
        $xaml | Should -Not -Match 'apCmbTenant|apEinTenant"'
        foreach ($s in 'Auf', 'Aus', 'Archiv') { $xaml | Should -Match "x:Name=`"apEinHinweis$s`"" }
    }
    It 'Laufordner: zweiter Lauf in derselben Minute bekommt einen eigenen Ordner' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Root 'Addon.ps1'), [ref]$null, [ref]$null)
        $fn = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Get-APFreierOrdner' }, $true)
        . ([scriptblock]::Create($fn.Extent.Text))
        $p = Join-Path $script:Tmp 'Pakete_0723'
        Get-APFreierOrdner $p | Should -Be $p
        New-Item -ItemType Directory -Path $p -Force | Out-Null
        Get-APFreierOrdner $p | Should -Be "${p}_2"
        New-Item -ItemType Directory -Path "${p}_2" -Force | Out-Null
        Get-APFreierOrdner $p | Should -Be "${p}_3"
    }
    It 'Schritt-Ergebnis: leere Angabe faellt weg, Datum deutsch' {
        ConvertTo-APSchrittText 'Group Tag TAG-1, Profil zugewiesen, Primaerbenutzer ' | Should -BeExactly 'Group Tag TAG-1, Profil zugewiesen'
        ConvertTo-APSchrittText 'Group Tag , Profil , Primaerbenutzer a.b@schule.example' | Should -BeExactly "Prim$($ae)rbenutzer a.b@schule.example"
        ConvertTo-APDatumText '2026-11-30 07:16' | Should -Be '30.11.2026 07:16'
        ConvertTo-APDatumText '2026-11-30 07:16:53' | Should -Be '30.11.2026 07:16:53'
        ConvertTo-APDatumText 'irgendwas' | Should -Be 'irgendwas'
    }
    It 'Protokoll: Umlaute, keine leeren Zeilen, kein Schluessel, ohne Hash kein CSV-Verweis' {
        $p = Get-APAusProtokollHtml $script:V 'Schule A' $null
        $p | Should -Match "Ger$($ae)t"
        $p | Should -Not -Match 'Geraet|Primaerbenutzer'
        $p | Should -Not -Match 'Autopilot-Import\.csv'
        $p | Should -Not -Match '<td></td>'
        $p | Should -Not -Match ([regex]::Escape($script:KeyTxt))
        (Get-APAusProtokollHtml $script:V 'Schule A' $script:H) | Should -Match 'TEST0001_Autopilot-Import\.csv'
    }
    It 'Hinweis fuer Eltern: mit Schluessel und Hash, ohne beides, keine Platzhalter' {
        $mit = Get-APElternHinweisHtml $script:V 'Schule A' $script:H $script:K
        $mit | Should -Match ([regex]::Escape($script:KeyTxt))
        $mit | Should -Match 'TEST0001_Autopilot-Import\.csv'
        $mit | Should -Match 'Nach dem Zur'
        $ohne = Get-APElternHinweisHtml $script:V 'Schule A' $null @()
        $ohne | Should -Not -Match 'BitLocker'
        $ohne | Should -Not -Match 'Autopilot-Import\.csv'
        $ohne | Should -Not -Match 'Geraet|enthaelt|persoenlich'
        foreach ($x in $mit, $ohne) { $x | Should -Not -Match '&lt;[A-Za-z]+&gt;|<Seriennummer>|<Name>' }
        # Eintrag ohne Schluesseltext zaehlt nicht
        (Get-APElternHinweisHtml $script:V 'Schule A' $null @([pscustomobject]@{ Id = 'x'; Laufwerk = 'Betriebssystem'; Schluessel = '' })) | Should -Not -Match 'BitLocker'
    }
    It 'Zustand: nur belegte Saetze, sonst neutral (unfertiger Vorgang)' {
        $w = $script:V.PSObject.Copy(); $w | Add-Member -NotePropertyName Autopilot -NotePropertyValue 'entfernt' -Force
        $w.Wipe = 'pending'; (Get-APZustand $w).Sicher | Should -BeTrue; Get-APZustandText $w | Should -Match 'beim n'
        # Intune hat das Geraet entfernt, Wipe noch offen: kein "beim naechsten Start", trotzdem belegt
        foreach ($x in 'gesendet', 'pending', 'active') { foreach ($i in 'weg', 'geloescht') {
                $w | Add-Member -NotePropertyName Intune -NotePropertyValue $i -Force; $w.Wipe = $x
                (Get-APZustand $w).Sicher | Should -BeTrue; Get-APZustandText $w | Should -Match 'Auftrag'; Get-APZustandText $w | Should -Not -Match 'beim n' } }
        $w.Intune = 'da'
        $w.Wipe = 'done'; Get-APZustandText $w | Should -Match 'zur.ckgesetzt\.$'
        $w.Wipe = 'kein Intune-Eintrag'; Get-APZustandText $w | Should -Match 'nicht mehr registriert'
        foreach ($x in 'nicht gesendet', 'Fehler', 'failed', 'canceled', 'unbekannt', '') { $w.Wipe = $x; (Get-APZustand $w).Sicher | Should -BeFalse -Because "Wipe '$x'" }
        $w.Wipe = 'kein Intune-Eintrag'; $w.Autopilot = 'noch da'; (Get-APZustand $w).Sicher | Should -BeFalse
        $w.Art = 'Zurueckziehen'
        # die Nachverfolgung ueberschreibt "gesendet" mit dem Stand der Retire-Aktion
        foreach ($x in 'gesendet', 'pending', 'active', 'done') { $w.Wipe = $x; (Get-APZustand $w).Sicher | Should -BeTrue -Because "Retire '$x'"; Get-APZustandText $w | Should -Match 'Daten auf dem Ger.t bleiben erhalten' }
        $w.Wipe = 'nicht gesendet'; (Get-APZustand $w).Sicher | Should -BeFalse
        Get-APZustandText $w | Should -Not -Match 'Daten'
        # alter Vorgang ohne Feld Autopilot (StrictMode)
        Set-StrictMode -Version 1; try { (Get-APZustand $script:V).Sicher | Should -BeFalse } finally { Set-StrictMode -Off }
    }
    It 'Mail aus der Standardvorlage: ausgefuellt, Absaetze nach Fall, Schluessel nie im Text' {
        $m = Get-APElternMail $script:V $true $true 'TEST0001_Muster_Ausscheiden.zip' '' 'Schule A' $null
        $m.Betreff | Should -Be ('Schulger{0}t Ihres Kindes (Seriennummer TEST0001)' -f $script:ae)
        $t = ConvertTo-APMailText $m
        $t | Should -Match 'Hersteller Modell X, Seriennummer TEST0001\) als ZIP-Datei TEST0001_Muster_Ausscheiden\.zip'
        $t | Should -Match 'TEST0001_Autopilot-Import\.csv aus der ZIP-Datei'
        $t | Should -Match 'Hinweis_fuer_Eltern\.html in der ZIP-Datei'
        $t | Should -Match "Gr$([char]0xFC)$([char]0xDF)en$"
        $t | Should -Not -Match '\{[A-Za-z-]+\}|<[A-Za-z]+>'
        $t | Should -Not -Match ([regex]::Escape($script:KeyTxt))
        $o = ConvertTo-APMailText (Get-APElternMail $script:V $false $false 'x.zip' '' 'Schule A' $null)
        $o | Should -Not -Match 'Autopilot-Import\.csv|BitLocker'
        $o | Should -Not -Match "`r`n`r`n`r`n" -Because 'leere Absaetze fallen weg'
        # ohne Hersteller/Modell keine leere Klammer
        $g = $script:V.PSObject.Copy(); $g.Hersteller = ''; $g.Modell = ''
        (ConvertTo-APMailText (Get-APElternMail $g $false $false 'x.zip' '' '' $null)) | Should -Match '\(Seriennummer TEST0001\)'
    }
    It 'Mail aus eigener Vorlage: Betreff, Platzhalter, Kommentare, unbekannte Platzhalter' {
        $vl = "# Kommentar`r`nBetreff: Geraet {Seriennummer} von {Vorname} {Nachname}`r`n`r`nHallo,`r`nZeile 2 {Schule}`r`n`r`n{BitLocker-Absatz}`r`n`r`nLG {Tippfehler}"
        $m = Get-APElternMail $script:V $false $false 'x.zip' $vl 'Schule A' ([pscustomobject]@{ Vorname = 'Max'; Nachname = 'Muster' })
        $m.Betreff | Should -Be 'Geraet TEST0001 von Max Muster'
        @($m.Absaetze).Count | Should -Be 2
        $m.Absaetze[0] | Should -Be "Hallo,`nZeile 2 Schule A"
        $m.Absaetze[1] | Should -Be 'LG {Tippfehler}'
        @(Get-APMailVorlageFremd $vl) | Should -Be @('Tippfehler')
        @(Get-APMailVorlageFremd $script:APMailVorlageStandard).Count | Should -Be 0
        # ohne Name kein doppeltes Leerzeichen, 'ohne-Benutzer' wird nicht eingesetzt
        (Get-APElternMail $script:V $false $false 'x.zip' $vl '' ([pscustomobject]@{ Vorname = ''; Nachname = 'ohne-Benutzer' })).Betreff | Should -Be 'Geraet TEST0001 von'
    }
    It 'Mailvorlage: anlegen mit Erklaerung, lesen, zuruecksetzen' {
        $d = Join-Path $script:Tmp 'vorlage'; New-Item -ItemType Directory -Path $d -Force | Out-Null
        Get-APMailVorlage 'T1' $d | Should -Be ''
        $f = Initialize-APMailVorlage 'T1' $d
        $txt = Get-APMailVorlage 'T1' $d
        $txt | Should -Match '^# Mailvorlage'
        (Get-APElternMail $script:V $false $false 'x.zip' $txt '' $null).Betreff | Should -Match 'Seriennummer TEST0001'
        [IO.File]::WriteAllText($f, 'Betreff: eigen', [Text.Encoding]::UTF8)
        [void](Initialize-APMailVorlage 'T1' $d); Get-APMailVorlage 'T1' $d | Should -Be 'Betreff: eigen' -Because 'vorhandene Vorlage bleibt'
        [void](Initialize-APMailVorlage 'T1' $d -Neu); Get-APMailVorlage 'T1' $d | Should -Match '^# Mailvorlage'
    }
    It 'Name aus der UPN je Schulschema, Ordnername ASCII ohne Umlaute' {
        $n = Get-APNameAusUpn 'MUSTER.Max@schule.example'; $n.Nachname | Should -BeExactly 'MUSTER'; $n.Vorname | Should -BeExactly 'Max'
        $n = Get-APNameAusUpn 'Max.MUSTER@schule.example'; $n.Nachname | Should -BeExactly 'MUSTER'; $n.Vorname | Should -BeExactly 'Max'
        $n = Get-APNameAusUpn 'max.muster@schule.example'; $n.Nachname | Should -BeExactly 'muster'; $n.Vorname | Should -BeExactly 'max'
        $n = Get-APNameAusUpn 'mm123@schule.example'; $n.Nachname | Should -BeExactly 'mm123'; $n.Vorname | Should -Be ''
        (Get-APNameAusUpn '').Nachname | Should -Be 'ohne-Benutzer'
        Get-APGeraeteOrdnerName ([pscustomobject]@{ Vorname = "J$($script:ue)rgen Max"; Nachname = "M$($script:ue)ller-$([char]0xDF)a" }) 'AB/12' | Should -BeExactly 'Mueller-ssa_Juergen-Max_AB12'
        Get-APGeraeteOrdnerName ([pscustomobject]@{ Vorname = ''; Nachname = 'ohne-Benutzer' }) 'TEST0001' | Should -BeExactly 'ohne-Benutzer_TEST0001'
        Get-APGeraeteOrdnerName ([pscustomobject]@{ Vorname = 'Ren'; Nachname = "Ca$([char]0xF1)$([char]0xE9)" }) 'X1' | Should -BeExactly 'Cane_Ren_X1'
    }
    It 'Mail-Entwurf (.eml): unversendet, ohne BOM, Betreff kodiert, HTML-Text und ZIP als Anhang' {
        $d = Join-Path $script:Tmp 'eml'; New-Item -ItemType Directory -Path $d -Force | Out-Null
        $zipF = Join-Path $d 'TEST0001_Muster_Ausscheiden.zip'; [IO.File]::WriteAllBytes($zipF, [byte[]](1..200))
        $f = Join-Path $d 'Mail an Eltern.eml'
        New-APElternEml (Get-APElternMail $script:V $true $false 'TEST0001_Muster_Ausscheiden.zip' '' 'Schule A' $null) '' $zipF $f
        $b = [IO.File]::ReadAllBytes($f)
        $b[0] | Should -Not -Be 0xEF
        $raw = [Text.Encoding]::ASCII.GetString($b)
        $raw | Should -Match '^X-Unsent: 1\r\n'
        $raw | Should -Match '\r\nTo: \r\n'
        $raw | Should -Match 'Subject: =\?utf-8\?B\?'
        @($raw -split "`r`n" | Where-Object { $_.Length -gt 78 }).Count | Should -Be 0
        $raw | Should -Match 'filename="TEST0001_Muster_Ausscheiden\.zip"'
        @([regex]::Matches($raw, '(?<!\r)\n')).Count | Should -Be 0
        # Anhang entspricht der Datei, Betreff zurueckgelesen
        $teile = $raw -split '--HU-AP-[0-9a-f]{32}'
        $anh = ($teile | Where-Object { $_ -match 'application/zip' }) -split "`r`n`r`n", 2
        [Convert]::FromBase64String(($anh[1] -replace '\s', '')) | Should -Be ([byte[]](1..200))
        $sub = -join @([regex]::Matches($raw, '=\?utf-8\?B\?([^?]+)\?=') | ForEach-Object { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($_.Groups[1].Value)) })
        $sub | Should -Be ('Schulger{0}t Ihres Kindes (Seriennummer TEST0001)' -f $script:ae)
        $html = ($teile | Where-Object { $_ -match 'text/html' }) -split "`r`n`r`n", 2
        [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(($html[1] -replace '\s', ''))) | Should -Match '<p>Sehr geehrte Eltern,</p>'
    }
    It 'Sammel-ZIP: alle Geraeteordner und Uebersicht, nicht sich selbst' {
        $d = Join-Path $script:Tmp 'lauf'; New-Item -ItemType Directory -Path (Join-Path $d 'Muster_Max_TEST0001') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $d 'Uebersicht.csv') -Value 'u'
        Set-Content -LiteralPath (Join-Path $d 'Muster_Max_TEST0001\Mail an Eltern.eml') -Value 'e'
        $z = New-APSammelZip $d 'Kustode_Schule-A_2026-11-30_0723.zip'
        [void](New-APSammelZip $d 'Kustode_Schule-A_2026-11-30_0723.zip')
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($z)
        try { @($zip.Entries | ForEach-Object { $_.FullName } | Sort-Object) | Should -Be @('Muster_Max_TEST0001/Mail an Eltern.eml', 'Uebersicht.csv') } finally { $zip.Dispose() }
    }
    It 'Umlaute: alle festen Schritt- und Ergebnistexte aus Oberflaeche und Core ohne ae/oe/ue-Ersatz' {
        $erlaubt = '(?i)neue|aktuell|quelle|steuer|treue|bauer|mauer|feuer|abenteuer|blue|que|due|true|Aufgaben|Michael|Rafael|Israel|Joel|Noel|Autopilot|poe|Status|Profil'
        $texte = New-Object System.Collections.Generic.List[string]
        foreach ($n in 'Addon.ps1', 'Autopilot.Core.ps1') {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Root $n), [ref]$null, [ref]$null)
            foreach ($cmd in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] -and $x.GetCommandName() -eq 'Add-APAusSchritt' }, $true)) {
                foreach ($e in @($cmd.CommandElements | Select-Object -Skip 2)) { if ($e -is [System.Management.Automation.Language.StringConstantExpressionAst] -or $e -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) { $texte.Add(($e.Value -replace '\$\([^)]*\)|\$\w+', '')) } }
            }
        }
        $texte.Count | Should -BeGreaterThan 5
        foreach ($t in $texte) {
            $o = ConvertTo-APUmlaut $t
            foreach ($w in @($o -split '[^A-Za-z]+' | Where-Object { $_ -cmatch '(ae|oe|ue|Ae|Oe|Ue)' -and $_ -notmatch $erlaubt })) { $w | Should -BeNullOrEmpty -Because "Text '$t' ergibt '$o'" }
        }
        # Status- und Laufwerkstexte, die im Dokument erscheinen
        foreach ($t in 'Wechseldatentraeger', 'vermutlich ausgefuehrt (Intune-Eintrag weg)', 'Ausfuehrung von Intune nicht bestaetigt', 'unveraendert') { ConvertTo-APUmlaut $t | Should -Not -Match '(ae|oe|ue)' -Because $t }
    }
    It 'Paket: ZIP mit Hinweis und Protokoll, Schluessel nur im Hinweis' {
        $d = Join-Path $script:Tmp 'paket'; New-Item -ItemType Directory -Path $d -Force | Out-Null
        $z = New-APAusPaket $script:V 'Schule A' $script:H $d $script:K
        Test-Path -LiteralPath $z | Should -BeTrue
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($z)
        try {
            $namen = @($zip.Entries | ForEach-Object { $_.Name })
            $namen | Should -Contain 'Hinweis_fuer_Eltern.html'
            $namen | Should -Contain 'TEST0001_Ausscheidungsprotokoll.html'
            $namen | Should -Contain 'TEST0001_Autopilot-Import.csv'
            foreach ($e in $zip.Entries) {
                $sr = New-Object IO.StreamReader($e.Open()); $txt = $sr.ReadToEnd(); $sr.Dispose()
                if ($e.Name -eq 'Hinweis_fuer_Eltern.html') { $txt | Should -Match ([regex]::Escape($script:KeyTxt)) } else { $txt | Should -Not -Match ([regex]::Escape($script:KeyTxt)) -Because $e.Name }
            }
        } finally { $zip.Dispose() }
    }
    It 'Uebergabe: Umlaute und Schluessel' {
        $f = Join-Path $script:Tmp 'uebergabe.html'
        Write-APUebergabe $script:V 'Schule A' $script:K $f
        $t = [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8)
        $t | Should -Match "Best$($ae)tigung"
        $t | Should -Match ([regex]::Escape($script:KeyTxt))
    }
}

Describe 'Ausscheiden: Loeschen laeuft schon' {
    BeforeAll {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Root 'Autopilot.Core.ps1'), [ref]$null, [ref]$null)
        . ([scriptblock]::Create(($ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Test-APLoeschenLaeuft' }, $true)).Extent.Text))
    }
    It '400 mit ZtdDeviceDeletionInProgess gilt als laufendes Loeschen, andere Fehler und Erfolg nicht' {
        $msg = '{ "_version": 3, "Message": "Deletion for the device ...", "CustomApiErrorPhrase": "ZtdDeviceDeletionInProgess" }'
        Test-APLoeschenLaeuft ([pscustomobject]@{ IsError = $true; StatusCode = 400; ErrorMessage = $msg }) | Should -BeTrue
        Test-APLoeschenLaeuft ([pscustomobject]@{ IsError = $true; StatusCode = 400; ErrorMessage = 'ZtdDeviceDeletionInProgress' }) | Should -BeTrue -Because 'richtige Schreibweise'
        Test-APLoeschenLaeuft ([pscustomobject]@{ IsError = $true; StatusCode = 400; ErrorMessage = 'BadRequest' }) | Should -BeFalse
        Test-APLoeschenLaeuft ([pscustomobject]@{ IsError = $true; StatusCode = 403; ErrorMessage = $msg }) | Should -BeFalse
        Test-APLoeschenLaeuft ([pscustomobject]@{ IsError = $false; StatusCode = 204; ErrorMessage = '' }) | Should -BeFalse
        Test-APLoeschenLaeuft $null | Should -BeFalse
    }
}

Describe 'Status pruefen: Autopilot-Eintrag nachsehen' {
    BeforeAll {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Root 'Autopilot.Core.ps1'), [ref]$null, [ref]$null)
        foreach ($n in 'Get-APApNochDa', 'ConvertTo-APSerial') { . ([scriptblock]::Create(($ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true)).Extent.Text)) }
        function Get-APToken { 'tok' }
        function Get-APApSet { @{ 'NOCHDA1' = 'id-1' } }
    }
    It 'meldet je Seriennummer, ob sie noch in der Autopilot-Liste steht' {
        $r = @(Get-APApNochDa 'T' $null @('nochda1', 'WEG 2', ''))
        $r.Count | Should -Be 2
        ($r | Where-Object { $_.Seriennummer -eq 'nochda1' }).Da | Should -BeTrue
        ($r | Where-Object { $_.Seriennummer -eq 'WEG 2' }).Da | Should -BeFalse
        @(Get-APApNochDa 'T' $null @()).Count | Should -Be 0
    }
}
