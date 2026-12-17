#Requires -Version 5.1
# Pester 5: Fenster "Neu in dieser Version" (ab 2.6.39). Lesen: Functions\Core-Changelog.ps1, Ablauf beim Start: Functions\UI-Changelog.ps1.

BeforeAll {
    Set-StrictMode -Version 1.0
    $script:Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    . (Join-Path $script:Root 'Functions\Core-Changelog.ps1')
    $script:Ae = [string][char]0xE4
    $script:Text = @"
# Changelog

## v1.0.4

Stable-Release der Testversionen 1.0.3 bis 1.0.4 - "Thema".

### Bereich
- **Anh$($script:Ae)nge:** direkt aus der Mail.
  - Auch mehrere.
    - Dritte Ebene mit ``Code``.
- **Zweiter Punkt:** Text.

## v1.0.3 (Testversion, 10.11.2026)

### Hilfe
- **Hilfe:** neu.

## v1.0.2

- **Alt:** alt.
"@
}

Describe 'Abschnitte' {
    It 'erkennt jede Version mit Zusatz, neueste zuerst' {
        $s = @(Get-HUChangelogSections $script:Text)
        $s.Count | Should -Be 3
        $s[0].Version | Should -Be ([version]'1.0.4')
        $s[1].Heading | Should -Be 'v1.0.3 (Testversion, 10.11.2026)'
        $s[2].Version | Should -Be ([version]'1.0.2')
    }
    It 'waehlt neuer als gesehen bis installiert' {
        $s = @(Get-HUChangelogSections $script:Text)
        @(Select-HUChangelogSections $s '1.0.2' '1.0.4' | ForEach-Object { "$($_.Version)" }) | Should -Be @('1.0.4', '1.0.3')
        @(Select-HUChangelogSections $s '1.0.3' '1.0.3').Count | Should -Be 0
        @(Select-HUChangelogSections $s '1.0.2' '1.0.3' | ForEach-Object { "$($_.Version)" }) | Should -Be @('1.0.3')
        @(Select-HUChangelogSections $s $null '1.0.4' | ForEach-Object { "$($_.Version)" }) | Should -Be @('1.0.4')
    }
    It 'Ueberschrift mit Gedankenstrich und Datum wie im Modul Autopilot' {
        $t = "## v0.5.9 $([char]0x2013) 11.12.2026 (mit HU-MultiTenant 2.6.28 Test)`n`n### Bereich`n- **Punkt:** Text."
        $s = @(Get-HUChangelogSections $t)
        $s.Count | Should -Be 1
        $s[0].Version | Should -Be ([version]'0.5.9')
    }
}

Describe 'Bausteine' {
    It 'Kopf, Absatz, Punkte mit Ebenen, fett und Code' {
        $s = @(Get-HUChangelogSections $script:Text)[0]
        $b = @(ConvertTo-HUChangelogBlocks @($s.Lines))
        @($b | ForEach-Object { $_.Kind }) | Should -Be @('Para', 'Heading', 'Bullet', 'Bullet', 'Bullet', 'Bullet')
        @($b | Where-Object { $_.Kind -eq 'Bullet' } | ForEach-Object { $_.Level }) | Should -Be @(0, 1, 2, 0)
        $b[2].Parts[0].Kind | Should -Be 'Bold'
        [string]::Equals($b[2].Parts[0].Text, "Anh$($script:Ae)nge:", [StringComparison]::Ordinal) | Should -BeTrue
        @($b[4].Parts | Where-Object { $_.Kind -eq 'Code' }).Text | Should -Be 'Code'
    }
    It 'unvollstaendige Marken bleiben Text' {
        $p = @(ConvertTo-HUChangelogInline 'a **b ohne Ende')
        $p.Count | Should -Be 1
        $p[0].Kind | Should -Be 'Text'
    }
}

Describe 'Was der Benutzer noch nicht gesehen hat' {
    BeforeAll {
        $script:Dir = Join-Path ([IO.Path]::GetTempPath()) ("hu-cl-" + [guid]::NewGuid().ToString('N'))
        [void](New-Item -ItemType Directory -Path $script:Dir)
        $script:File = Join-Path $script:Dir 'CHANGELOG.md'
        [IO.File]::WriteAllText($script:File, $script:Text, (New-Object Text.UTF8Encoding $true))
    }
    AfterAll { Remove-Item -LiteralPath $script:Dir -Recurse -Force -ErrorAction SilentlyContinue }
    It 'zeigt nur Eintraege mit neuerer Version und bekanntem Stand' {
        $cur = @(
            [pscustomobject]@{ Key = 'HU-MultiTenant'; Title = 'HU-MultiTenant'; Version = '1.0.4'; Path = $script:File }
            [pscustomobject]@{ Key = 'addon:Neu'; Title = 'Neu'; Version = '1.0.4'; Path = $script:File }
            [pscustomobject]@{ Key = 'addon:Gleich'; Title = 'Gleich'; Version = '1.0.3'; Path = $script:File }
        )
        $n = @(Get-HUChangelogNews -Current $cur -Seen @{ 'HU-MultiTenant' = '1.0.2'; 'addon:Gleich' = '1.0.3' })
        $n.Count | Should -Be 1
        $n[0].Title | Should -Be 'HU-MultiTenant'
        @($n[0].Sections | ForEach-Object { "$($_.Version)" }) | Should -Be @('1.0.4', '1.0.3')
    }
    It 'fehlende Datei oder aelterer Stand: nichts' {
        $cur = @([pscustomobject]@{ Key = 'HU-MultiTenant'; Title = 'HU-MultiTenant'; Version = '1.0.4'; Path = 'C:\gibt\es\nicht.md' })
        @(Get-HUChangelogNews -Current $cur -Seen @{ 'HU-MultiTenant' = '1.0.2' }).Count | Should -Be 0
        $cur2 = @([pscustomobject]@{ Key = 'HU-MultiTenant'; Title = 'HU-MultiTenant'; Version = '1.0.2'; Path = $script:File })
        @(Get-HUChangelogNews -Current $cur2 -Seen @{ 'HU-MultiTenant' = '1.0.4' }).Count | Should -Be 0
    }
}

Describe 'Echte Dateien im Repo' {
    It 'CHANGELOG des Programms hat einen Abschnitt zur Version aus version.json' {
        $ver = "$(([IO.File]::ReadAllText((Join-Path $script:Root 'Config\version.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).version)"
        $s = @(Get-HUChangelogSections ([IO.File]::ReadAllText((Join-Path $script:Root 'CHANGELOG.md'), [Text.Encoding]::UTF8)))
        @($s | Where-Object { "$($_.Version)" -eq $ver }).Count | Should -Be 1
        @(ConvertTo-HUChangelogBlocks @($s[0].Lines)).Count | Should -BeGreaterThan 2
    }
    It 'jedes mitgelieferte Modul hat einen Abschnitt zur Version aus addon.json' {
        $dirs = @(Get-ChildItem -LiteralPath (Join-Path $script:Root 'Modules') -Directory)
        $dirs.Count | Should -BeGreaterThan 0
        foreach ($d in $dirs) {
            $ver = "$(([IO.File]::ReadAllText((Join-Path $d.FullName 'addon.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).version)"
            $s = @(Get-HUChangelogSections ([IO.File]::ReadAllText((Join-Path $d.FullName 'CHANGELOG.md'), [Text.Encoding]::UTF8)))
            "$($d.Name): $(@($s | Where-Object { "$($_.Version)" -eq $ver }).Count)" | Should -Be "$($d.Name): 1"
        }
    }
}

Describe 'Ablauf beim Start (Invoke-HUChangelogOnStart)' {
    BeforeAll {
        . (Join-Path $script:Root 'Functions\UI-Changelog.ps1')
        # Stellvertreter fuer Zustand, Protokoll und Fenster (gleicher Bereich wie die Funktionen oben)
        function Get-HUStateValue([string]$Name, $Default = $null) { if ($script:TState.ContainsKey($Name)) { return $script:TState[$Name] }; return $Default }
        function Set-HUStateValue([string]$Name, $Value) { $script:TState[$Name] = $Value }
        function Save-HUUIState { $script:TSaved++ }
        function Write-HULogInfo([string]$Text) { }
        function Write-HULogWarn([string]$Text) { }
        function Show-HUChangelogWindow([object[]]$News, [string]$Heading) { $script:TShown += , @($News); $script:THead = $Heading }
        $script:TDir = Join-Path ([IO.Path]::GetTempPath()) ("hu-cl2-" + [guid]::NewGuid().ToString('N'))
        [void](New-Item -ItemType Directory -Path (Join-Path $script:TDir 'Mod') -Force)
        [IO.File]::WriteAllText((Join-Path $script:TDir 'CHANGELOG.md'), $script:Text, (New-Object Text.UTF8Encoding $true))
        [IO.File]::WriteAllText((Join-Path $script:TDir 'Mod\CHANGELOG.md'), "## v0.2.0`n`n- **Modul:** neu.`n`n## v0.1.0`n`n- **Alt:** alt.", (New-Object Text.UTF8Encoding $false))
        $script:AppRoot = $script:TDir
        $script:Version = '1.0.4'
        $script:LoadedAddons = @([pscustomobject]@{ Id = 'Mod'; Title = 'Modul'; Header = ''; Version = [version]'0.2.0'; Dir = (Join-Path $script:TDir 'Mod') })
    }
    AfterAll { Remove-Item -LiteralPath $script:TDir -Recurse -Force -ErrorAction SilentlyContinue }
    BeforeEach { $script:TState = @{}; $script:TSaved = 0; $script:TShown = @(); $script:THead = ''; $script:Version = '1.0.4'; $script:LoadedAddons[0].Version = [version]'0.2.0' }

    It 'Benutzer von vor 2.6.39 (ohne seenVersions): einmal die aktuelle Version von Programm und Modul, Stand gespeichert' {
        $script:FirstRun = $false
        Invoke-HUChangelogOnStart
        $script:TShown.Count | Should -Be 1
        @($script:TShown[0] | ForEach-Object { "$($_.Title) $($_.Version)" }) | Should -Be @('HU-MultiTenant 1.0.4', 'Modul 0.2.0')
        @($script:TShown[0][0].Sections).Count | Should -Be 1
        $script:TSaved | Should -Be 1
        $script:TState['seenVersions'].'HU-MultiTenant' | Should -Be '1.0.4'
        $script:TState['seenVersions'].'addon:Mod' | Should -Be '0.2.0'
    }
    It 'neue Installation: nichts zeigen, nur merken' {
        $script:FirstRun = $true
        Invoke-HUChangelogOnStart
        $script:TShown.Count | Should -Be 0
        $script:TState['seenVersions'].'HU-MultiTenant' | Should -Be '1.0.4'
    }
    It 'nach einem Update: alle Versionen seit der gesehenen, nur was neuer ist; fremde Eintraege bleiben' {
        $script:FirstRun = $false
        $script:TState['seenVersions'] = [pscustomobject]@{ 'HU-MultiTenant' = '1.0.2'; 'addon:Mod' = '0.2.0'; 'addon:Weg' = '3.0.0' }
        Invoke-HUChangelogOnStart
        $script:TShown.Count | Should -Be 1
        @($script:TShown[0]).Count | Should -Be 1
        @($script:TShown[0][0].Sections | ForEach-Object { "$($_.Version)" }) | Should -Be @('1.0.4', '1.0.3')
        $script:TState['seenVersions'].'addon:Weg' | Should -Be '3.0.0'
    }
    It 'gleicher Stand: kein Fenster' {
        $script:FirstRun = $false
        $script:TState['seenVersions'] = [pscustomobject]@{ 'HU-MultiTenant' = '1.0.4'; 'addon:Mod' = '0.2.0' }
        Invoke-HUChangelogOnStart
        $script:TShown.Count | Should -Be 0
    }
    It 'Ueberschrift: nach Update "seit deinem letzten Start", ohne gemerkten Stand "in dieser Version"' {
        $script:FirstRun = $false
        $script:TState['seenVersions'] = [pscustomobject]@{ 'HU-MultiTenant' = '1.0.2'; 'addon:Mod' = '0.2.0' }
        Invoke-HUChangelogOnStart
        $script:THead | Should -Be 'Neu seit deinem letzten Start'
        $script:TState = @{}
        Invoke-HUChangelogOnStart
        $script:THead | Should -Be 'Neu in dieser Version'
    }
    It 'Rueckschritt (aeltere Version, AddonsDev, zweite Installation) senkt den gemerkten Stand nicht' {
        $script:FirstRun = $false
        $script:Version = '1.0.3'; $script:LoadedAddons[0].Version = [version]'0.1.0'
        $script:TState['seenVersions'] = [pscustomobject]@{ 'HU-MultiTenant' = '1.0.4'; 'addon:Mod' = '0.2.0' }
        Invoke-HUChangelogOnStart
        $script:TShown.Count | Should -Be 0
        $script:TState['seenVersions'].'HU-MultiTenant' | Should -Be '1.0.4'
        $script:TState['seenVersions'].'addon:Mod' | Should -Be '0.2.0'
        # zurueck auf 1.0.4: schon gesehen, kein Fenster
        $script:Version = '1.0.4'; $script:LoadedAddons[0].Version = [version]'0.2.0'
        Invoke-HUChangelogOnStart
        $script:TShown.Count | Should -Be 0
    }
    It 'unlesbare Version (0.0.0) wird nicht gemerkt' {
        $script:FirstRun = $false
        $script:Version = '0.0.0'
        $script:TState['seenVersions'] = [pscustomobject]@{ 'HU-MultiTenant' = '1.0.2'; 'addon:Mod' = '0.2.0' }
        Invoke-HUChangelogOnStart
        $script:TState['seenVersions'].'HU-MultiTenant' | Should -Be '1.0.2'
    }
    It 'FirstRun mit gemerktem Stand (z. B. alle Tenants entfernt): Fenster kommt trotzdem' {
        $script:FirstRun = $true
        $script:TState['seenVersions'] = [pscustomobject]@{ 'HU-MultiTenant' = '1.0.3'; 'addon:Mod' = '0.2.0' }
        Invoke-HUChangelogOnStart
        $script:TShown.Count | Should -Be 1
        @($script:TShown[0][0].Sections | ForEach-Object { "$($_.Version)" }) | Should -Be @('1.0.4')
    }
    It 'neu hinterlegtes Modul: wird gemerkt, kein Fenster' {
        $script:FirstRun = $false
        $script:TState['seenVersions'] = [pscustomobject]@{ 'HU-MultiTenant' = '1.0.4' }
        Invoke-HUChangelogOnStart
        $script:TShown.Count | Should -Be 0
        $script:TState['seenVersions'].'addon:Mod' | Should -Be '0.2.0'
    }
    It 'Schluessel mit Doppelpunkt ueberstehen JSON hin und zurueck' {
        $script:FirstRun = $true
        Invoke-HUChangelogOnStart
        $back = ($script:TState['seenVersions'] | ConvertTo-Json -Depth 5) | ConvertFrom-Json
        $back.'addon:Mod' | Should -Be '0.2.0'
        $back.'HU-MultiTenant' | Should -Be '1.0.4'
    }
}

Describe 'Eingebaut' {
    BeforeAll {
        $script:Main = [IO.File]::ReadAllText((Join-Path $script:Root 'Main.ps1'), [Text.Encoding]::UTF8)
        $script:Upd = [IO.File]::ReadAllText((Join-Path $script:Root 'Functions\UI-Update.ps1'), [Text.Encoding]::UTF8)
    }
    It 'Main.ps1 laedt beide Dateien und ruft das Fenster beim Start nur ohne aktive Sperre auf' {
        $script:Main | Should -Match "'Core-Changelog', 'UI-Changelog'"
        $script:Main | Should -Match 'if \(-not \$script:LockActive\) \{ try \{ Invoke-HUChangelogOnStart \}'
        $script:Main | Should -Match 'Invoke-HUChangelogOnStart \}[^\r\n]*\r?\n[^\r\n]*\r?\n\s*if \(-not \$script:Window\.IsVisible\) \{ return \}'
        $script:Main | Should -Match "Show-HUChangelog; \`$steps \+= 'Neuigkeiten'"
    }
    It 'Rechtsklick auf ? bietet "Neu in dieser Version"' {
        $script:Upd | Should -Match "\`$mn.Header = 'Neu in dieser Version'"
        $script:Upd | Should -Match '\$mn.Add_Click\(\{ Show-HUChangelog \}\)'
    }
}
