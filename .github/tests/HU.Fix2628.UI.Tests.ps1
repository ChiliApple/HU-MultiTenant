#Requires -Version 5.1
<#
.SYNOPSIS
    Pester 5: Fix-Runde 2.6.28 Oberflaeche - Rueckfragen und Warnungen beim Muster anwenden, nicht lesbare Version bei der Update-Pruefung, tote Haken und Texte. Ohne Netzwerk, nur kuenstliche Daten.
.NOTES
    Aufruf: Invoke-Pester .github\tests\HU.Fix2628.UI.Tests.ps1
#>

BeforeAll {
    Set-StrictMode -Version 1.0   # wie Main.ps1
    $script:Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:OldAppData = $env:APPDATA; $script:OldLocal = $env:LOCALAPPDATA
    $script:Tmp = Join-Path ([IO.Path]::GetTempPath()) ("HU-F2628-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path (Join-Path $script:Tmp 'appdata') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $script:Tmp 'local') -Force | Out-Null
    $env:APPDATA = Join-Path $script:Tmp 'appdata'; $env:LOCALAPPDATA = Join-Path $script:Tmp 'local'
    foreach ($m in 'HU.Logging', 'HU.Intune', 'HU.SecCatalog', 'HU.EntraRestore', 'HU.Muster', 'HU.Transfer', 'HU.MusterApply') { Import-Module (Join-Path $script:Root "Core\$m.psm1") -Force -DisableNameChecking }
    $script:Set = [pscustomobject]@{ ui = [pscustomobject]@{ backupPath = (Join-Path $script:Tmp 'Backups') }; tenants = @([pscustomobject]@{ key = 'T1' }) }
    Set-HUMaStateRoot (Join-Path $script:Tmp 'state')
    $script:Pk = Join-Path $script:Tmp 'paket'
    foreach ($d in 'Conditional_Access', 'Entra-Einstellung') { New-Item -ItemType Directory -Path (Join-Path $script:Pk $d) -Force | Out-Null }
    [IO.File]::WriteAllText((Join-Path $script:Pk 'Conditional_Access/001.json'), (@{ displayName = 'Testrichtlinie'; state = 'enabledForReportingButNotEnforced'; conditions = @{} } | ConvertTo-Json -Depth 10))
    [IO.File]::WriteAllText((Join-Path $script:Pk 'Entra-Einstellung/002.json'), (@{ id = 'authorizationPolicy'; allowInvitesFrom = 'none' } | ConvertTo-Json -Depth 10))
    $script:Pkg = [pscustomobject]@{ Id = 'p1'; Title = 'Testpaket'; Folder = $script:Pk; Items = @() }
    $script:ItCa = [pscustomobject]@{ Typ = 'Conditional Access'; Name = 'Testrichtlinie'; Id = 'ca-1'; File = 'Conditional_Access/001.json'; Source = 'mitgeliefert' }
    $script:ItAz = [pscustomobject]@{ Typ = 'Entra-Einstellung'; Name = 'Autorisierungsrichtlinie'; Id = 'authorizationPolicy'; File = 'Entra-Einstellung/002.json'; Source = 'mitgeliefert' }
    function global:New-F28Plan([string]$Kind = 'authz', [string]$Method = 'PATCH', [string[]]$Confirms = @(), [string[]]$Warnings = @(), [string]$Name = 'x', [switch]$NoLists) {
        $p = [pscustomobject]@{ Kind = $Kind; Method = $Method; Body = @{ displayName = $Name }; Changes = New-Object System.Collections.Generic.List[object]; Blocks = New-Object System.Collections.Generic.List[string] }
        $p.Changes.Add([pscustomobject]@{ Feld = 'f0'; Expected = 1 })
        if (-not $NoLists) {
            $c = New-Object System.Collections.Generic.List[string]; foreach ($x in $Confirms) { $c.Add($x) }
            $w = New-Object System.Collections.Generic.List[string]; foreach ($x in $Warnings) { $w.Add($x) }
            $p | Add-Member -NotePropertyName Confirms -NotePropertyValue $c
            $p | Add-Member -NotePropertyName Warnings -NotePropertyValue $w
        }
        return $p
    }
    Mock -ModuleName HU.MusterApply Get-HUMusterLocationNames { @{} }
    Mock -ModuleName HU.MusterApply Get-HUMusterTagNames { @{} }
    $script:CfText = 'allowInvitesFrom = none: niemand kann danach Gaeste einladen.'
    $script:WnText = 'Richtlinie fuer Benutzeraktionen: sie wird AUSGESCHALTET angelegt.'
}

AfterAll {
    $env:APPDATA = $script:OldAppData; $env:LOCALAPPDATA = $script:OldLocal
    Remove-Item -LiteralPath $script:Tmp -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item function:global:New-F28Plan -ErrorAction SilentlyContinue
}

Describe 'Muster anwenden: Rueckfragen und Warnungen des Plans (Kern)' {
    It 'Zeile traegt Rueckfragen und Warnungen des Plans' {
        Mock -ModuleName HU.MusterApply Get-HUEntraTransferPlan { New-F28Plan -Confirms @($script:CfText) -Warnings @($script:WnText) }
        $r = Get-HUMaRow -Settings $script:Set -TargetKey 'Z' -Package $script:Pkg -Item $script:ItAz
        $r.Status | Should -Be 'angleichen'
        @($r.Confirms) | Should -Be @($script:CfText)
        @($r.Warnings) | Should -Be @($script:WnText)
    }
    It 'Zeile ohne Listen im Plan (aeltere Plaene): leere Rueckfragen und Warnungen, sonst wie bisher' {
        Mock -ModuleName HU.MusterApply Get-HUEntraTransferPlan { New-F28Plan -Kind 'caNew' -Method 'POST' -Name 'Testrichtlinie' -NoLists }
        $r = Get-HUMaRow -Settings $script:Set -TargetKey 'Z' -Package $script:Pkg -Item $script:ItCa
        $r.Status | Should -Be 'neu'
        $r.Default | Should -BeTrue
        @($r.Confirms).Count | Should -Be 0
        @($r.Warnings).Count | Should -Be 0
    }
    It 'gesperrte Zeile ohne Plan hat leere Listen' {
        $r = Get-HUMaRow -Settings $script:Set -TargetKey 'Z' -Package $script:Pkg -Item ([pscustomobject]@{ Typ = 'App'; Name = 'a'; Id = 'a'; File = 'x.json'; Source = 'mitgeliefert' })
        $r.Status | Should -Be 'gesperrt'
        @($r.Confirms).Count | Should -Be 0
    }
    It 'offene Rueckfragen: Vergleich ueber den vollen Text, fehlende Liste = keine' {
        $p = New-F28Plan -Confirms @('A', 'B')
        @(Get-HUMaOpenConfirms $p @()) | Should -Be @('A', 'B')
        @(Get-HUMaOpenConfirms $p @('A')) | Should -Be @('B')
        @(Get-HUMaOpenConfirms $p @('A', 'B')).Count | Should -Be 0
        @(Get-HUMaOpenConfirms (New-F28Plan -NoLists) @()).Count | Should -Be 0
        @(Get-HUMaOpenConfirms $null @()).Count | Should -Be 0
    }
    It 'Anwenden ohne bestaetigte Rueckfrage wird im Kern abgelehnt, nichts geschrieben, im Durchgang festgehalten' {
        Mock -ModuleName HU.MusterApply Get-HUEntraTransferPlan { New-F28Plan -Confirms @($script:CfText) }
        Mock -ModuleName HU.MusterApply Invoke-HUEntraTransfer { [pscustomobject]@{ Ok = $true; UndoFile = ''; Mismatch = @() } }
        $run = New-HUMaRun -Settings $script:Set -TenantKey 'Z' -Packages @('Testpaket')
        $row = [pscustomobject]@{ Typ = $script:ItAz.Typ; Name = $script:ItAz.Name; Paket = 'Testpaket'; PaketId = 'p1'; Folder = $script:Pk; File = $script:ItAz.File; Id = $script:ItAz.Id; Source = 'mitgeliefert'; Status = 'angleichen'; Reason = '' }
        $r = Invoke-HUMaStep -Settings $script:Set -TargetKey 'Z' -Row $row -Run $run
        $r.Ok | Should -BeFalse
        $r.Text | Should -BeLike '*Rueckfrage nicht bestaetigt*'
        Should -Invoke -ModuleName HU.MusterApply Invoke-HUEntraTransfer -Times 0
        # auch mit leerer Liste bestaetigter Texte
        $row | Add-Member -NotePropertyName Confirmed -NotePropertyValue @()
        (Invoke-HUMaStep -Settings $script:Set -TargetKey 'Z' -Row $row -Run $run).Ok | Should -BeFalse
        Should -Invoke -ModuleName HU.MusterApply Invoke-HUEntraTransfer -Times 0
        $saved = Read-HUBackupJson $run.File
        @($saved.Steps).Count | Should -Be 2
        $saved.Steps[0].Ok | Should -BeFalse
    }
    It 'Rueckfrage bestaetigt: wird geschrieben' {
        Mock -ModuleName HU.MusterApply Get-HUEntraTransferPlan { New-F28Plan -Confirms @($script:CfText) -Warnings @($script:WnText) }
        Mock -ModuleName HU.MusterApply Invoke-HUEntraTransfer { [pscustomobject]@{ Ok = $true; UndoFile = ''; Mismatch = @() } }
        $run = New-HUMaRun -Settings $script:Set -TenantKey 'Z' -Packages @('Testpaket') -Now (Get-Date).AddSeconds(2)
        $row = [pscustomobject]@{ Typ = $script:ItAz.Typ; Name = $script:ItAz.Name; Paket = 'Testpaket'; PaketId = 'p1'; Folder = $script:Pk; File = $script:ItAz.File; Id = $script:ItAz.Id; Source = 'mitgeliefert'; Status = 'angleichen'; Reason = ''; Confirmed = @($script:CfText) }
        (Invoke-HUMaStep -Settings $script:Set -TargetKey 'Z' -Row $row -Run $run).Ok | Should -BeTrue
        Should -Invoke -ModuleName HU.MusterApply Invoke-HUEntraTransfer -Times 1
    }
    It 'Rueckfrage erst beim Anwenden neu dazugekommen (z. B. wartet -> neu): nicht geschrieben' {
        Mock -ModuleName HU.MusterApply Get-HUEntraTransferPlan { New-F28Plan -Kind 'caNew' -Method 'POST' -Name 'Testrichtlinie' -Confirms @('neu dazugekommen') }
        Mock -ModuleName HU.MusterApply Invoke-HUEntraTransfer { [pscustomobject]@{ Ok = $true; UndoFile = ''; Mismatch = @() } }
        $run = New-HUMaRun -Settings $script:Set -TenantKey 'Z' -Packages @('Testpaket') -Now (Get-Date).AddSeconds(4)
        $row = [pscustomobject]@{ Typ = $script:ItCa.Typ; Name = $script:ItCa.Name; Paket = 'Testpaket'; PaketId = 'p1'; Folder = $script:Pk; File = $script:ItCa.File; Id = $script:ItCa.Id; Source = 'mitgeliefert'; Status = 'wartet'; Reason = ''; Confirmed = @() }
        $r = Invoke-HUMaStep -Settings $script:Set -TargetKey 'Z' -Row $row -Run $run
        $r.Ok | Should -BeFalse
        $r.Text | Should -BeLike '*neu dazugekommen*'
        Should -Invoke -ModuleName HU.MusterApply Invoke-HUEntraTransfer -Times 0
    }
    It 'ohne Rueckfragen laeuft es wie bisher (auch ohne Confirmed an der Zeile)' {
        Mock -ModuleName HU.MusterApply Get-HUEntraTransferPlan { New-F28Plan -Kind 'caNew' -Method 'POST' -Name 'Testrichtlinie' -Warnings @($script:WnText) }
        Mock -ModuleName HU.MusterApply Invoke-HUEntraTransfer { [pscustomobject]@{ Ok = $true; UndoFile = ''; Mismatch = @() } }
        $run = New-HUMaRun -Settings $script:Set -TenantKey 'Z' -Packages @('Testpaket') -Now (Get-Date).AddSeconds(6)
        $row = [pscustomobject]@{ Typ = $script:ItCa.Typ; Name = $script:ItCa.Name; Paket = 'Testpaket'; PaketId = 'p1'; Folder = $script:Pk; File = $script:ItCa.File; Id = $script:ItCa.Id; Source = 'mitgeliefert'; Status = 'neu'; Reason = '' }
        $r = Invoke-HUMaStep -Settings $script:Set -TargetKey 'Z' -Row $row -Run $run
        $r.Ok | Should -BeTrue
        $r.Text | Should -Be 'neu angelegt'
        Should -Invoke -ModuleName HU.MusterApply Invoke-HUEntraTransfer -Times 1
    }
}

Describe 'Muster anwenden: Oberflaeche (Quelltext und XAML)' {
    BeforeAll {
        $script:MaSrc = [IO.File]::ReadAllText((Join-Path $script:Root 'Functions\UI-MusterApply.ps1'), [Text.Encoding]::UTF8)
    }
    It 'Hintergrundlauf bekommt die bestaetigten Rueckfragen je Zeile (neben Status und Reason)' {
        $m = [regex]::Match($script:MaSrc, '\$rows = @\(\$todo \| ForEach-Object \{ \[pscustomobject\]@\{[^\r\n]*')
        $m.Success | Should -BeTrue
        $m.Value | Should -Match 'Confirmed = \(& \$S\.CfDone \$_\)'
        $m.Value | Should -Match 'Status = \$_\.Status'
    }
    It 'Anwenden erst, wenn keine Rueckfrage offen ist (Schritt 4)' {
        $script:MaSrc | Should -Match "4 \{ & \`$S\.BuildCf;[^\r\n]*-and -not \(& \`$S\.CfOpen\)"
    }
    It 'Haken wie beim einzelnen Zurueckschreiben: Verstanden, Farbe, Stil, Hilfetext; Haken je Tenant neu' {
        $script:MaSrc | Should -Match '\$ct\.Text = "Verstanden: \$cf"; \$ct\.TextWrapping = ''Wrap'''
        $script:MaSrc | Should -Match "Get-HUBrush '#FF8A65' 'Fg'"
        $script:MaSrc | Should -Match "FindResource\('DarkCheckBox'\)"
        $script:MaSrc | Should -Match "'Vor dem Anwenden bewusst bestaetigen'"
        $script:MaSrc | Should -Match '\$S\.CfOk = @\{\}; \$S\.CfSig = \$null'
    }
    It 'kein Text behauptet mehr, Conditional Access komme immer nur im Modus Nur Bericht' {
        $script:MaSrc | Should -Not -Match "kommt immer NEU im Modus 'Nur Bericht'"
        $script:MaSrc | Should -Not -Match 'Conditional Access: neu, Nur Bericht\. '
        $script:MaSrc | Should -Match 'Benutzeraktionen ausgeschaltet'
    }
    It 'Fenster-XAML laedt mit Theme; Bereich der Rueckfragen ist anfangs ausgeblendet' {
        if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { Set-ItResult -Skipped -Because 'WPF braucht STA'; return }
        Add-Type -AssemblyName PresentationFramework
        $x = [regex]::Match($script:MaSrc, "(?s)@'\s*\r?\n(<Window\b.*?</Window>)\s*\r?\n'@").Groups[1].Value
        $x | Should -Not -BeNullOrEmpty
        $theme = [IO.File]::ReadAllText((Join-Path $script:Root 'XAML\Theme.xaml'), [Text.Encoding]::UTF8)
        $res = [regex]::Match($theme, '(?s)<ResourceDictionary[^>]*>(.*)</ResourceDictionary>').Groups[1].Value
        $w = [System.Windows.Markup.XamlReader]::Parse($x.Replace('<!--HU:THEME-->', $res))
        $w.FindName('pnlCf') | Should -Not -BeNullOrEmpty
        "$($w.FindName('scrCf').Visibility)" | Should -Be 'Collapsed'
        $w.FindName('gridPrev') | Should -Not -BeNullOrEmpty
    }
}

Describe 'Update-Pruefung: Version im Kanal nicht lesbar' {
    BeforeAll {
        $script:AppRoot = $script:Root
        . (Join-Path $script:Root 'Functions\UI-Update.ps1')
    }
    It 'Vergleich: neuer, gleich, aelter' {
        Compare-HUUpdateVersion '2.6.28' '2.6.27' | Should -BeGreaterThan 0
        Compare-HUUpdateVersion '2.6.27' '2.6.27' | Should -Be 0
        Compare-HUUpdateVersion '2.6.26' '2.6.27' | Should -BeLessThan 0
    }
    It 'nicht lesbar ergibt $null, nicht 0' {
        $null -eq (Compare-HUUpdateVersion '' '2.6.27') | Should -BeTrue
        $null -eq (Compare-HUUpdateVersion 'v2.6.x' '2.6.27') | Should -BeTrue
        $null -eq (Compare-HUUpdateVersion '2.6.27' 'unbekannt') | Should -BeTrue
    }
    It 'Meldung "nicht lesbar" statt "aktuell", auch beim stillen Start' {
        $src = [IO.File]::ReadAllText((Join-Path $script:Root 'Functions\UI-Update.ps1'), [Text.Encoding]::UTF8)
        $i = $src.IndexOf('$cmp = Compare-HUUpdateVersion $remote $script:Version')
        $i | Should -BeGreaterThan 0
        $part = $src.Substring($i, [Math]::Min(1500, $src.Length - $i))
        $part.IndexOf('Version aktuell') | Should -BeGreaterThan 0
        $part | Should -Match 'if \(\$null -eq \$cmp\)'
        $part | Should -Match 'Version im \$chan nicht lesbar'
        $part.IndexOf('nicht lesbar') | Should -BeLessThan $part.IndexOf('Version aktuell')
    }
}

Describe 'Inhalte und tote Elemente' {
    BeforeAll {
        $script:Xaml = [IO.File]::ReadAllText((Join-Path $script:Root 'XAML\MainWindow.xaml'), [Text.Encoding]::UTF8)
    }
    It 'Prompt-Hinweise neutral: "in einen KI-Assistenten einfuegen" statt einer Liste von Produkten' {
        foreach ($f in 'XAML\MainWindow.xaml', 'Functions\UI-Maint.ps1', 'Docs\Anleitung.html', 'Docs\Einstieg.html') {
            $t = [IO.File]::ReadAllText((Join-Path $script:Root $f), [Text.Encoding]::UTF8)
            $t | Should -Match 'in einen KI-Assistenten einf' -Because $f
            $t | Should -Not -Match 'in [A-Z][A-Za-z]+, [A-Z][A-Za-z]+ oder [A-Z][A-Za-z]+ einf' -Because $f
            $t | Should -Not -Match 'in [A-Z][A-Za-z]+/[A-Z][A-Za-z]+/[A-Z][A-Za-z]+ einf' -Because $f
        }
    }
    It 'tote Haken Ausgabe protokollieren und Verbunden bleiben sind weg' {
        $script:Xaml | Should -Not -Match 'chkLogging'
        $script:Xaml | Should -Not -Match 'chkKeepConnected'
        $script:Xaml | Should -Match 'x:Name="chkDryRun"'
    }
    It 'Knopf bei Windows-Updates sagt, dass er loescht (mit Rueckfrage)' {
        $script:Xaml | Should -Match 'x:Name="btnWuDelete" Content="Loeschen \.\.\."'
    }
}
