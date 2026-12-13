#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests fuer das Umbenennen von Update-Ringen und Update-Profilen (2.6.31): Core\HU.WinUpdate.psm1
    (ConvertTo-HUWuName, Get-HUWuRenameArts, Rename-HUWuProfile) und die Verdrahtung in der Oberflaeche.
#>

BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Import-Module (Join-Path $root 'Core\HU.Intune.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'Core\HU.WinUpdate.psm1') -Force -DisableNameChecking
    $script:Xaml = [IO.File]::ReadAllText((Join-Path $root 'XAML\MainWindow.xaml'))
    $script:Ui = [IO.File]::ReadAllText((Join-Path $root 'Functions\UI-WinUpdates.ps1'))
    $script:Bk = Join-Path ([IO.Path]::GetTempPath()) ("HU-WUR-" + [guid]::NewGuid().ToString('N'))
    $script:S = [pscustomobject]@{}
}
AfterAll { Remove-Item -LiteralPath $script:Bk -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Windows-Updates: Name bereinigen' {
    It 'Steuerzeichen und unsichtbare Zeichen werden zu einem Leerzeichen, Raender weg' {
        $n = ConvertTo-HUWuName ("  Win11`tFeature" + [char]0x200D + "-Update`r`n ")
        [string]::Equals($n, 'Win11 Feature -Update', [StringComparison]::Ordinal) | Should -BeTrue
    }
    It 'hoechstens 120 Zeichen' {
        (ConvertTo-HUWuName ('a' * 300)).Length | Should -Be 120
    }
    It 'leer bleibt leer' {
        (ConvertTo-HUWuName "`t `r`n").Length | Should -Be 0
        (ConvertTo-HUWuName '').Length | Should -Be 0
    }
    It 'die Vorlagendatei nimmt dieselbe Bereinigung' {
        $f = Join-Path ([IO.Path]::GetTempPath()) ("HU-WUR-" + [guid]::NewGuid().ToString('N') + '.json')
        try {
            $doc = [pscustomobject]@{ Format = 'HU-WinUpdates'; FormatVersion = 1; Items = @([pscustomobject]@{ Art = 'Update-Ring'; Name = "  Ring`tA  "; Quelle = 'x'; Body = [pscustomobject]@{ displayName = 'alt' } }) }
            [IO.File]::WriteAllText($f, ($doc | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
            $r = @(Read-HUWuExportFile $f)
            $r.Count | Should -Be 1
            [string]::Equals("$($r[0].Name)", 'Ring A', [StringComparison]::Ordinal) | Should -BeTrue
            [string]::Equals("$($r[0].Body['displayName'])", 'Ring A', [StringComparison]::Ordinal) | Should -BeTrue
        } finally { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Windows-Updates: Umbenennen (Core)' {
    BeforeEach { $script:Calls = New-Object System.Collections.Generic.List[object] }
    It 'Arten: Ring, Feature-Update, Treiber-Update, Expedite - Qualitaets-Update nicht' {
        $a = @(Get-HUWuRenameArts)
        $a | Should -Contain 'Update-Ring'
        $a | Should -Contain 'Feature-Update'
        $a | Should -Contain 'Treiber-Update'
        $a | Should -Contain 'Expedite'
        $a | Should -Not -Contain 'Qualitaets-Update'
    }
    It 'Feature-Update: sichert vorher und sendet nur displayName mit @odata.type' {
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { @([pscustomobject]@{ displayName = 'Alt 25H2' }, [pscustomobject]@{ displayName = 'Anderes' }) }
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ("$Method" -in '', 'GET') { [pscustomobject]@{ id = 'f1'; displayName = 'Alt 25H2'; featureUpdateVersion = 'Windows 11, version 26H2' } } }
        $inf = @{}
        $f = Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Feature-Update' -Id 'f1' -NewName '  Win11 Feature-Update ' -BackupRoot $script:Bk -Info $inf
        Test-Path -LiteralPath $f | Should -BeTrue
        (Get-Content -LiteralPath $f -Raw) | Should -Match 'Alt 25H2'
        $inf.Alt | Should -Be 'Alt 25H2'
        $inf.Neu | Should -Be 'Win11 Feature-Update'
        $p = @($script:Calls | Where-Object { $_.M -eq 'PATCH' })
        $p.Count | Should -Be 1
        $p[0].Ep | Should -Be '/deviceManagement/windowsFeatureUpdateProfiles/f1'
        $p[0].B.'@odata.type' | Should -Be '#microsoft.graph.windowsFeatureUpdateProfile'
        [string]::Equals("$($p[0].B.displayName)", 'Win11 Feature-Update', [StringComparison]::Ordinal) | Should -BeTrue
        @($p[0].B.Keys).Count | Should -Be 2
    }
    It 'heisst schon genau so: kein PATCH, keine Sicherung, Rueckgabe leer' {
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { throw 'darf nicht aufgerufen werden' }
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ("$Method" -in '', 'GET') { [pscustomobject]@{ id = 'r1'; displayName = 'Ring A' } } }
        $f = Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -NewName 'Ring A' -BackupRoot $script:Bk
        "$f" | Should -Be ''
        @($script:Calls | Where-Object { $_.M -eq 'PATCH' }).Count | Should -Be 0
    }
    It 'Name gibt es in diesem Tenant schon (ohne Gross/Klein): abgelehnt, kein PATCH' {
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { @([pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsUpdateForBusinessConfiguration'; displayName = 'Ring A' }, [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsUpdateForBusinessConfiguration'; displayName = 'RING B' }) }
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ("$Method" -in '', 'GET') { [pscustomobject]@{ id = 'r1'; displayName = 'Ring A' } } }
        { Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -NewName 'ring b' -BackupRoot $script:Bk } | Should -Throw '*gibt es in diesem Tenant schon*'
        @($script:Calls | Where-Object { $_.M -eq 'PATCH' }).Count | Should -Be 0
    }
    It 'gleicher Name eines anderen Profiltyps in deviceConfigurations stoert einen Ring nicht' {
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { @([pscustomobject]@{ '@odata.type' = '#microsoft.graph.windows10GeneralConfiguration'; displayName = 'Ring B' }) }
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ("$Method" -in '', 'GET') { [pscustomobject]@{ id = 'r1'; displayName = 'Ring A' } } }
        $f = Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -NewName 'Ring B' -BackupRoot $script:Bk
        Test-Path -LiteralPath $f | Should -BeTrue
        @($script:Calls | Where-Object { $_.M -eq 'PATCH' }).Count | Should -Be 1
    }
    It 'nur Gross/Klein geaendert: derselbe Eintrag, wird umbenannt ohne Namensliste' {
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { throw 'darf nicht aufgerufen werden' }
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ("$Method" -in '', 'GET') { [pscustomobject]@{ id = 'd1'; displayName = 'treiber auto' } } }
        $f = Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Treiber-Update' -Id 'd1' -NewName 'Treiber Auto' -BackupRoot $script:Bk
        Test-Path -LiteralPath $f | Should -BeTrue
        $p = @($script:Calls | Where-Object { $_.M -eq 'PATCH' })
        $p.Count | Should -Be 1
        [string]::Equals("$($p[0].B.displayName)", 'Treiber Auto', [StringComparison]::Ordinal) | Should -BeTrue
    }
    It 'leerer Name, falsche Id und nicht erprobte Art rufen Graph nicht auf' {
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { throw 'darf nicht aufgerufen werden' }
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { throw 'darf nicht aufgerufen werden' }
        { Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -NewName "`t " } | Should -Throw '*Name fehlt*'
        { Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1/../x' -NewName 'Neu' } | Should -Throw '*ungueltig*'
        { Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Qualitaets-Update' -Id 'q1' -NewName 'Neu' } | Should -Throw '*nicht umbenennen*'
        { Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Gibt es nicht' -Id 'q1' -NewName 'Neu' } | Should -Throw '*Unbekannte Art*'
        Should -Invoke -ModuleName HU.WinUpdate Invoke-HUIntuneGraph -Times 0 -Exactly
    }
    It 'Beschreibung: ohne den Parameter bleibt sie, mit ihm wird nur sie gesendet, wenn der Name gleich ist' {
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { throw 'darf nicht aufgerufen werden' }
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ("$Method" -in '', 'GET') { [pscustomobject]@{ id = 'f1'; displayName = 'Feature A'; description = 'alt' } } }
        $inf = @{}
        $f = Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Feature-Update' -Id 'f1' -NewName 'Feature A' -Description "  neu`ttext " -BackupRoot $script:Bk -Info $inf
        Test-Path -LiteralPath $f | Should -BeTrue
        $inf.Beschreibung | Should -BeTrue
        $p = @($script:Calls | Where-Object { $_.M -eq 'PATCH' })
        $p.Count | Should -Be 1
        $p[0].B.ContainsKey('displayName') | Should -BeFalse
        [string]::Equals("$($p[0].B.description)", 'neu text', [StringComparison]::Ordinal) | Should -BeTrue
    }
    It 'Beschreibung gleich oder fehlend und leer: kein PATCH; leer entfernt eine vorhandene' {
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ("$Method" -in '', 'GET') { [pscustomobject]@{ id = 'r1'; displayName = 'Ring A'; description = $null } } }
        "$(Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -NewName 'Ring A' -Description '' -BackupRoot $script:Bk)" | Should -Be ''
        @($script:Calls | Where-Object { $_.M -eq 'PATCH' }).Count | Should -Be 0
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ("$Method" -in '', 'GET') { [pscustomobject]@{ id = 'r1'; displayName = 'Ring A'; description = 'weg damit' } } }
        $f = Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -NewName 'Ring A' -Description '' -BackupRoot $script:Bk
        Test-Path -LiteralPath $f | Should -BeTrue
        $p = @($script:Calls | Where-Object { $_.M -eq 'PATCH' })
        $p.Count | Should -Be 1
        $p[0].B.ContainsKey('description') | Should -BeTrue
        "$($p[0].B.description)" | Should -Be ''
    }
    It 'Name und Beschreibung zusammen in einem PATCH; Beschreibung hoechstens 1000 Zeichen' {
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { @() }
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ("$Method" -in '', 'GET') { [pscustomobject]@{ id = 'd1'; displayName = 'Alt'; description = '' } } }
        [void](Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Treiber-Update' -Id 'd1' -NewName 'Neu' -Description ('x' * 1500) -BackupRoot $script:Bk)
        $p = @($script:Calls | Where-Object { $_.M -eq 'PATCH' })
        $p.Count | Should -Be 1
        $p[0].B.displayName | Should -Be 'Neu'
        "$($p[0].B.description)".Length | Should -Be 1000
        (ConvertTo-HUWuDescription "a`r`nb$([char]7)c").Contains("`r`n") | Should -BeTrue
    }
    It 'Eintrag nicht lesbar: nichts geaendert' {
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); $null }
        { Rename-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Expedite' -Id 'e1' -NewName 'Neu' -BackupRoot $script:Bk } | Should -Throw '*nicht lesbar*'
        @($script:Calls | Where-Object { $_.M -eq 'PATCH' }).Count | Should -Be 0
    }
}

Describe 'Windows-Updates: Umbenennen (Oberflaeche)' {
    It 'Knopf mit Hilfetext steht vor dem Loeschen-Knopf' {
        $script:Xaml | Should -Match 'x:Name="btnWuRename" Content="Umbenennen \.\.\."[^>]*ToolTip="[^"]{20,}"'
        $script:Xaml.IndexOf('x:Name="btnWuRename"') | Should -BeLessThan $script:Xaml.IndexOf('x:Name="btnWuDelete"')
    }
    It 'Knopf ist verdrahtet und nur bei umbenennbaren Arten sichtbar' {
        $script:Ui | Should -Match '\[''btnWuRename''\]\.Add_Click\(\{ Start-HUWuRename \}\)'
        $script:Ui | Should -Match '\[''btnWuRename''\]\.Visibility = \$\(if \(@\(Get-HUWuRenameArts\) -contains \$g\.Art\)'
    }
    It 'der Auftrag ruft Rename-HUWuProfile, vorher kommt eine Rueckfrage' {
        $script:Ui | Should -Match "'rename' \{"
        $script:Ui | Should -Match '\$f = Rename-HUWuProfile @ra'
        $script:Ui | Should -Match '\$ra = @\{ TenantKey = \$tk; Settings = \$Settings; Art = \$x\.Art; Id = \$x\.Id; NewName = '
        $m = [regex]::Match($script:Ui, '(?s)function Start-HUWuRename \{.*?\r?\n\}')
        $m.Success | Should -BeTrue
        $m.Value | Should -Match 'Confirm-HU -Warning'
        $m.Value.IndexOf('Confirm-HU -Warning') | Should -BeLessThan $m.Value.IndexOf("Start-HUWuJob 'rename'")
    }
    It 'Beschreibung: freiwilliges Feld im Dialog, gesendet nur wenn geaendert' {
        $m = [regex]::Match($script:Ui, '(?s)function Start-HUWuRename \{.*?\r?\n\}')
        $m.Value | Should -Match "Key = 'Desc'; Label = 'Beschreibung'; .*Optional = \`$true; Tip = '"
        $m.Value | Should -Match 'if \(\$descChanged\) \{ \$pp\[''Desc''\] = \$descNeu \}'
        $script:Ui | Should -Match 'if \(-not \$v -and \$f\.Optional\) \{ \$res\[\$f\.Key\] = ''''; continue \}'
        $script:Ui | Should -Match 'if \(\$P\.ContainsKey\(''Desc''\)\) \{ \$ra\[''Description''\] = '
    }
    It 'gleicher Name im selben Tenant wird schon vor der Rueckfrage gesperrt' {
        $m = [regex]::Match($script:Ui, '(?s)function Start-HUWuRename \{.*?\r?\n\}')
        $m.Value | Should -Match 'gibt es schon in'
        $m.Value.IndexOf('gibt es schon in') | Should -BeLessThan $m.Value.IndexOf('Confirm-HU -Warning')
    }
}
