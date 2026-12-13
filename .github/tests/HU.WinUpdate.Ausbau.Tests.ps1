#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests WIN-Updates 2.6.31: Hinweis "Name nennt eine andere Version als die Zielversion", Uhrzeit-Helfer,
    aktive Zeit, und die zusaetzlichen Ring-Felder im Bereich Einstellungen.
#>

BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Import-Module (Join-Path $root 'Core\HU.Intune.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'Core\HU.WinUpdate.psm1') -Force -DisableNameChecking
    $script:Ui = [IO.File]::ReadAllText((Join-Path $root 'Functions\UI-WinUpdates.ps1'))
    $script:Feat = { param($n, $v) [pscustomobject]@{ id = 'f1'; displayName = $n; featureUpdateVersion = $v } }
}

Describe 'WIN-Updates: Versionen im Namen' {
    It 'findet 25H2 und 26h2, aber nicht in laengeren Woertern' {
        @(Get-HUWuVersionTokens 'Win11 25H2 Schueler') | Should -Be @('25H2')
        @(Get-HUWuVersionTokens 'von 24h2 auf 25H2') | Should -Be @('24H2', '25H2')
        @(Get-HUWuVersionTokens 'Windows 11, version 26H2') | Should -Be @('26H2')
        @(Get-HUWuVersionTokens 'Raum A25H2B').Count | Should -Be 0
        @(Get-HUWuVersionTokens 'Feature-Update Standard').Count | Should -Be 0
        @(Get-HUWuVersionTokens '').Count | Should -Be 0
    }
    It 'Hinweis, wenn der Name eine andere Version nennt als die Zielversion' {
        $r = ConvertTo-HUWuPolicyRow 't' 'Feature-Update' (& $script:Feat 'Win11 25H2 Schueler' 'Windows 11, version 26H2') @() @{}
        $r.Hinweis | Should -Match 'Name nennt 25H2, Zielversion ist 26H2'
    }
    It 'kein Hinweis, wenn Name und Zielversion passen oder der Name keine Version nennt' {
        (ConvertTo-HUWuPolicyRow 't' 'Feature-Update' (& $script:Feat 'Win11 26h2 Schueler' 'Windows 11, version 26H2') @() @{}).Hinweis | Should -Not -Match 'Name nennt'
        (ConvertTo-HUWuPolicyRow 't' 'Feature-Update' (& $script:Feat 'Win11 Feature-Update' 'Windows 11, version 26H2') @() @{}).Hinweis | Should -Not -Match 'Name nennt'
        (ConvertTo-HUWuPolicyRow 't' 'Feature-Update' (& $script:Feat 'von 25H2 auf 26H2' 'Windows 11, version 26H2') @() @{}).Hinweis | Should -Not -Match 'Name nennt'
    }
    It 'der Hinweis ergaenzt einen vorhandenen (Support endet bald)' {
        $o = [pscustomobject]@{ id = 'f1'; displayName = 'Auf 24H2'; featureUpdateVersion = 'Windows 11, version 25H2'; endOfSupportDate = (Get-Date).AddDays(30).ToString('yyyy-MM-ddTHH:mm:ssZ') }
        $r = ConvertTo-HUWuPolicyRow 't' 'Feature-Update' $o @() @{}
        $r.Hinweis | Should -Match 'Support der Zielversion endet bald'
        $r.Hinweis | Should -Match 'Name nennt 24H2'
    }
}

Describe 'WIN-Updates: Uhrzeit und aktive Zeit' {
    It 'Uhrzeit aus Graph und aus der Eingabe wird HH:mm' {
        ConvertTo-HUWuTimeText '07:00:00.0000000' | Should -Be '07:00'
        ConvertTo-HUWuTimeText '7:30' | Should -Be '07:30'
        ConvertTo-HUWuTimeText ' 15:00 ' | Should -Be '15:00'
        ConvertTo-HUWuTimeText '24:00' | Should -Be ''
        ConvertTo-HUWuTimeText '7 Uhr' | Should -Be ''
        ConvertTo-HUWuTimeText '' | Should -Be ''
    }
    It 'aktive Zeit: Graph-Typ zuerst, Zeiten mit Sekunden' {
        $a = New-HUWuActiveHours '7:00' '15:00'
        @($a.Keys)[0] | Should -Be '@odata.type'
        $a['@odata.type'] | Should -Be '#microsoft.graph.windowsUpdateActiveHoursInstall'
        $a.activeHoursStart | Should -Be '07:00:00.0000000'
        $a.activeHoursEnd | Should -Be '15:00:00.0000000'
        { New-HUWuActiveHours 'x' '15:00' } | Should -Throw '*ungueltig*'
    }
    It 'unveraenderte aktive Zeit wird nicht gesendet, geaenderte schon' {
        $script:Calls = New-Object System.Collections.Generic.List[object]
        $bk = Join-Path ([IO.Path]::GetTempPath()) ("HU-WUA-" + [guid]::NewGuid().ToString('N'))
        try {
            Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph { $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = $Method; B = $Body }); if ("$Method" -in '', 'GET') { [pscustomobject]@{ id = 'r1'; installationSchedule = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsUpdateActiveHoursInstall'; activeHoursStart = '07:00:00.0000000'; activeHoursEnd = '15:00:00.0000000' } } } }
            $f = Set-HUWuSettings -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Update-Ring' -Id 'r1' -Changes @{ installationSchedule = (New-HUWuActiveHours '07:00' '15:00') } -BackupRoot $bk
            "$f" | Should -Be ''
            @($script:Calls | Where-Object { $_.M -eq 'PATCH' }).Count | Should -Be 0
            $f = Set-HUWuSettings -TenantKey 't' -Settings ([pscustomobject]@{}) -Art 'Update-Ring' -Id 'r1' -Changes @{ installationSchedule = (New-HUWuActiveHours '08:00' '17:00') } -BackupRoot $bk
            Test-Path -LiteralPath $f | Should -BeTrue
            $p = @($script:Calls | Where-Object { $_.M -eq 'PATCH' })
            $p.Count | Should -Be 1
            $p[0].B.installationSchedule.activeHoursStart | Should -Be '08:00:00.0000000'
        } finally { Remove-Item -LiteralPath $bk -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'die Zeile nennt Pausieren und Windows 11 nur, wenn sie an sind' {
        $o = [pscustomobject]@{ id = 'r1'; displayName = 'Ring'; qualityUpdatesDeferralPeriodInDays = 3; featureUpdatesDeferralPeriodInDays = 0; userPauseAccess = 'enabled'; allowWindows11Upgrade = $true }
        $r = ConvertTo-HUWuPolicyRow 't' 'Update-Ring' $o @() @{}
        $r.Einstellung | Should -Match 'Benutzer duerfen pausieren'
        $r.Einstellung | Should -Match 'Windows 10 wird auf 11 gehoben'
        $o2 = [pscustomobject]@{ id = 'r1'; displayName = 'Ring'; qualityUpdatesDeferralPeriodInDays = 3; featureUpdatesDeferralPeriodInDays = 0; userPauseAccess = 'disabled'; allowWindows11Upgrade = $false }
        $r2 = ConvertTo-HUWuPolicyRow 't' 'Update-Ring' $o2 @() @{}
        $r2.Einstellung | Should -Not -Match 'pausieren'
        $r2.Einstellung | Should -Not -Match 'gehoben'
    }
}

Describe 'WIN-Updates: Ring-Felder im Bereich Einstellungen (Oberflaeche)' {
    It 'aktive Zeit, Pausieren und Windows 11 haben Felder mit Hilfetext' {
        foreach ($k in 'ahs', 'ahe') { $script:Ui | Should -Match ("Add-HUWuField '{0}' " -f $k) }
        $script:Ui | Should -Match "Key = 'up'; Text = 'Benutzer duerfen Updates pausieren'; .*Tip = '"
        $script:Ui | Should -Match "Key = 'w11'; Text = 'Windows 10 auf Windows 11 heben \(wenn geeignet\)'; .*Tip = '"
    }
    It 'aktive Zeit nur bei Ringen mit aktiven Stunden' {
        $script:Ui | Should -Match 'if \(\$is -and \$is\.PSObject\.Properties\[''activeHoursStart''\]\)'
    }
    It 'gespeichert wird nur, was gegenueber der Anzeige anders ist' {
        $m = [regex]::Match($script:Ui, '(?s)function Start-HUWuSave \{.*?\r?\n\}')
        $m.Success | Should -BeTrue
        $m.Value | Should -Match '\$ch\[''installationSchedule''\] = \(New-HUWuActiveHours \$as \$ae\)'
        $m.Value | Should -Match 'if \(\$on -ne \("\$\(& \$sv ''userPauseAccess''\)" -eq ''enabled''\)\)'
        $m.Value | Should -Match 'if \(\$on -ne \(\(& \$sv ''allowWindows11Upgrade''\) -eq \$true\)\)'
    }
}
