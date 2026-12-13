#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests fuer das Zurueckspielen aus dem Stand vorher (2.6.36): Core\HU.WinUpdate.psm1
    (Get-HUWuRestorePlan, Get-HUWuBeforeFiles, Read-HUWuBeforeFile, Restore-HUWuProfile) und die Verdrahtung in der Oberflaeche.
#>

BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Import-Module (Join-Path $root 'Core\HU.Intune.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'Core\HU.WinUpdate.psm1') -Force -DisableNameChecking
    $script:Xaml = [IO.File]::ReadAllText((Join-Path $root 'XAML\MainWindow.xaml'))
    $script:Ui = [IO.File]::ReadAllText((Join-Path $root 'Functions\UI-WinUpdates.ps1'))
    $script:Dir = Join-Path ([IO.Path]::GetTempPath()) ("HU-WUZ-" + [guid]::NewGuid().ToString('N'))
    $script:S = [pscustomobject]@{}
    $script:RingType = '#microsoft.graph.windowsUpdateForBusinessConfiguration'
    $script:Hours = { param($s, $e) [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsUpdateActiveHoursInstall'; activeHoursStart = "$($s):00.0000000"; activeHoursEnd = "$($e):00.0000000" } }
    $script:NewRing = {
        [pscustomobject]@{ '@odata.type' = $script:RingType; id = 'r1'; displayName = 'Ring A'; description = 'alt'
            qualityUpdatesDeferralPeriodInDays = 3; featureUpdatesDeferralPeriodInDays = 0
            deadlineForQualityUpdatesInDays = 7; deadlineForFeatureUpdatesInDays = 7; deadlineGracePeriodInDays = 2
            skipChecksBeforeRestart = $false; allowWindows11Upgrade = $false; userPauseAccess = 'disabled'
            installationSchedule = (& $script:Hours '07:00' '15:00'); qualityUpdatesPaused = $false }
    }
    # Sicherung mit festem Zeitstempel im Namen ablegen
    $script:Put = { param($tenant, $art, $obj, $stamp, $dir = $script:Dir)
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $n = (("$tenant`_$art`_$($obj.id)" -replace '[^A-Za-z0-9_.-]', '_') + "_$stamp.json")
        [IO.File]::WriteAllText((Join-Path $dir $n), ($obj | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
        $n
    }
}
AfterAll { Remove-Item -LiteralPath $script:Dir -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Zurueckspielen: Plan aus Sicherung und Stand jetzt' {
    It 'gleicher Stand: nichts zu tun' {
        $p = Get-HUWuRestorePlan 'Update-Ring' (& $script:NewRing) (& $script:NewRing)
        @($p.Rows).Count | Should -Be 0
        @($p.Notes).Count | Should -Be 0
    }
    It 'Ring: Zahl, Schalter, Auswahl und aktive Zeit weichen ab' {
        $b = & $script:NewRing; $c = & $script:NewRing
        $c.qualityUpdatesDeferralPeriodInDays = 10; $c.allowWindows11Upgrade = $true; $c.userPauseAccess = 'enabled'; $c.installationSchedule = (& $script:Hours '08:00' '16:00')
        $p = Get-HUWuRestorePlan 'Update-Ring' $b $c
        (@($p.Rows | ForEach-Object { $_.Field }) -join ',') | Should -Be 'qualityUpdatesDeferralPeriodInDays,allowWindows11Upgrade,userPauseAccess,installationSchedule'
        $q = @($p.Rows)[0]; $q.OldText | Should -Be '10'; $q.NewText | Should -Be '3'; $q.Value | Should -Be 3
        @($p.Rows)[1].Value | Should -BeFalse
        @($p.Rows)[2].NewText | Should -Be 'nein'
        @($p.Rows)[3].NewText | Should -Be '07:00-15:00'
        @($p.Rows)[3].Value['activeHoursStart'] | Should -Be '07:00:00.0000000'
    }
    It 'Feld fehlt in der Sicherung: wird nie angefasst (fehlt ist nicht null)' {
        $c = & $script:NewRing
        $p = Get-HUWuRestorePlan 'Update-Ring' ([pscustomobject]@{ id = 'r1' }) $c
        @($p.Rows).Count | Should -Be 0
        @($p.Notes).Count | Should -Be 0
    }
    It 'Pausen, Staffelung und Zuweisungen stehen nicht in der Feldliste' {
        foreach ($a in 'Update-Ring', 'Feature-Update', 'Treiber-Update', 'Expedite') {
            $f = @(Get-HUWuRestoreFields $a | ForEach-Object { $_.F })
            $f | Should -Contain 'displayName'
            $f | Should -Not -Contain 'rolloutSettings'
            $f | Should -Not -Contain 'assignments'
            $f | Should -Not -Contain 'qualityUpdatesPaused'
            $f | Should -Not -Contain 'approvalType'
        }
        @(Get-HUWuRestoreFields 'Qualitaets-Update').Count | Should -Be 0
    }
    It 'ungueltige Werte der Sicherung werden ausgelassen und genannt' {
        $c = & $script:NewRing
        $b = [pscustomobject]@{ id = 'r1'; qualityUpdatesDeferralPeriodInDays = '5'; featureUpdatesDeferralPeriodInDays = 999; deadlineGracePeriodInDays = -1
            skipChecksBeforeRestart = 'false'; userPauseAccess = 'Enabled'; allowWindows11Upgrade = $null; installationSchedule = 'x' }
        $p = Get-HUWuRestorePlan 'Update-Ring' $b $c
        @($p.Rows).Count | Should -Be 0
        @($p.Notes).Count | Should -Be 7
    }
    It 'Aufschub darf nie leer werden, eine Frist schon' {
        $c = & $script:NewRing
        $b = [pscustomobject]@{ id = 'r1'; qualityUpdatesDeferralPeriodInDays = $null; deadlineForQualityUpdatesInDays = $null }
        $p = Get-HUWuRestorePlan 'Update-Ring' $b $c
        (@($p.Rows | ForEach-Object { $_.Field }) -join ',') | Should -Be 'deadlineForQualityUpdatesInDays'
        @($p.Rows)[0].NewText | Should -Be '(keine)'
        $null -eq @($p.Rows)[0].Value | Should -BeTrue
        @($p.Notes).Count | Should -Be 1
    }
    It 'aktive Zeit nur, wenn der Ring jetzt auch aktive Stunden nutzt' {
        $b = & $script:NewRing; $c = & $script:NewRing
        $c.installationSchedule = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windowsUpdateScheduledInstall'; scheduledInstallDay = 'everyday' }
        $p = Get-HUWuRestorePlan 'Update-Ring' $b $c
        @($p.Rows).Count | Should -Be 0
        @($p.Notes)[0] | Should -Match 'Aktive Zeit'
    }
    It 'Feature-Update: Zielversion und Schalter, Staffelung bleibt' {
        $b = [pscustomobject]@{ id = 'f1'; displayName = 'F'; featureUpdateVersion = 'Windows 11, version 25H2'; installLatestWindows10OnWindows11IneligibleDevice = $false; rolloutSettings = [pscustomobject]@{ offerIntervalInDays = 7 } }
        $c = [pscustomobject]@{ id = 'f1'; displayName = 'F'; featureUpdateVersion = 'Windows 11, version 26H2'; installLatestWindows10OnWindows11IneligibleDevice = $true; rolloutSettings = [pscustomobject]@{ offerIntervalInDays = $null } }
        $p = Get-HUWuRestorePlan 'Feature-Update' $b $c
        (@($p.Rows | ForEach-Object { $_.Field }) -join ',') | Should -Be 'featureUpdateVersion,installLatestWindows10OnWindows11IneligibleDevice'
    }
    It 'Zielversion mit fremden Zeichen wird abgelehnt' {
        $c = [pscustomobject]@{ id = 'f1'; displayName = 'F'; featureUpdateVersion = 'Windows 11, version 26H2' }
        foreach ($v in 'Windows 11, version 25H2/x', '25H2', "Windows 11, version 25H2`n", 'windows 11, version 25H2') {
            $p = Get-HUWuRestorePlan 'Feature-Update' ([pscustomobject]@{ id = 'f1'; featureUpdateVersion = $v }) $c
            @($p.Rows).Count | Should -Be 0
            @($p.Notes).Count | Should -Be 1
        }
    }
    It 'Treiber-Richtlinie: Aufschub nur bei automatischer Freigabe' {
        $b = [pscustomobject]@{ id = 'd1'; approvalType = 'automatic'; deploymentDeferralInDays = 2 }
        @((Get-HUWuRestorePlan 'Treiber-Update' $b ([pscustomobject]@{ id = 'd1'; approvalType = 'automatic'; deploymentDeferralInDays = 5 })).Rows).Count | Should -Be 1
        $p = Get-HUWuRestorePlan 'Treiber-Update' $b ([pscustomobject]@{ id = 'd1'; approvalType = 'manual' })
        @($p.Rows).Count | Should -Be 0
        @($p.Notes)[0] | Should -Match 'automatischer Freigabe'
    }
    It 'Name: auch nur Gross/Klein zaehlt; leere und fehlende Beschreibung sind gleich' {
        $p = Get-HUWuRestorePlan 'Expedite' ([pscustomobject]@{ id = 'e1'; displayName = 'expedite a'; description = '' }) ([pscustomobject]@{ id = 'e1'; displayName = 'Expedite A' })
        (@($p.Rows | ForEach-Object { $_.Field }) -join ',') | Should -Be 'displayName'
        $p2 = Get-HUWuRestorePlan 'Expedite' ([pscustomobject]@{ id = 'e1'; displayName = 'A'; description = $null }) ([pscustomobject]@{ id = 'e1'; displayName = 'A'; description = 'neu' })
        @($p2.Rows)[0].NewText | Should -Be '(leer)'
    }
}

Describe 'Zurueckspielen: Sicherungen finden und lesen' {
    BeforeAll {
        $script:D2 = Join-Path $script:Dir 'liste'
        $r = & $script:NewRing
        $script:F1 = & $script:Put 't' 'Update-Ring' $r '20261101-080000-000' $script:D2
        $r.displayName = 'Ring B'
        $script:F2 = & $script:Put 't' 'Update-Ring' $r '20261213-101500-123' $script:D2
        $o = & $script:NewRing; $o.id = 'r2'
        [void](& $script:Put 't' 'Update-Ring' $o '20261213-120000-000' $script:D2)
        [void](& $script:Put 't2' 'Update-Ring' (& $script:NewRing) '20261213-130000-000' $script:D2)
        [IO.File]::WriteAllText((Join-Path $script:D2 't_Update-Ring_r1_20261213-140000-000.json'), 'kein json')
        [IO.File]::WriteAllText((Join-Path $script:D2 't_Update-Ring_r1_20261213-150000-000.json'), ('{"id":"r1","x":"' + ('a' * 2200000) + '"}'))
        [IO.File]::WriteAllText((Join-Path $script:D2 't_Update-Ring_r1_notiz.json'), '{"id":"r1"}')
    }
    It 'nur die Sicherungen dieses Eintrags, neueste zuerst, mit Zeit und Name damals' {
        $l = @(Get-HUWuBeforeFiles 't' 'Update-Ring' 'r1' $script:D2)
        $l.Count | Should -Be 2
        $l[0].File | Should -Be $script:F2
        $l[0].Name | Should -Be 'Ring B'
        $l[0].Time | Should -Be ([datetime]'2026-12-13T10:15:00.123')
        $l[1].File | Should -Be $script:F1
    }
    It 'Obergrenze gilt, fehlender Ordner und leere Id geben nichts' {
        @(Get-HUWuBeforeFiles 't' 'Update-Ring' 'r1' $script:D2 -Max 1).Count | Should -Be 1
        @(Get-HUWuBeforeFiles 't' 'Update-Ring' 'r1' (Join-Path $script:Dir 'gibtesnicht')).Count | Should -Be 0
        @(Get-HUWuBeforeFiles 't' 'Update-Ring' '' $script:D2).Count | Should -Be 0
    }
    It 'liest nur Dateien, die zum Eintrag gehoeren' {
        (Read-HUWuBeforeFile -TenantKey 't' -Art 'Update-Ring' -Id 'r1' -File $script:F2 -Root $script:D2).displayName | Should -Be 'Ring B'
        { Read-HUWuBeforeFile -TenantKey 't' -Art 'Update-Ring' -Id 'r1' -File '..\liste\t_Update-Ring_r1_20261213-101500-123.json' -Root $script:D2 } | Should -Throw '*gehoert nicht*'
        { Read-HUWuBeforeFile -TenantKey 't' -Art 'Update-Ring' -Id 'r1' -File 't_Update-Ring_r2_20261213-120000-000.json' -Root $script:D2 } | Should -Throw '*gehoert nicht*'
        { Read-HUWuBeforeFile -TenantKey 't' -Art 'Update-Ring' -Id 'r1' -File 't2_Update-Ring_r1_20261213-130000-000.json' -Root $script:D2 } | Should -Throw '*gehoert nicht*'
        { Read-HUWuBeforeFile -TenantKey 't' -Art 'Update-Ring' -Id 'r1' -File 't_Update-Ring_r1_notiz.json' -Root $script:D2 } | Should -Throw '*gehoert nicht*'
        { Read-HUWuBeforeFile -TenantKey 't' -Art 'Update-Ring' -Id 'r1' -File 't_Update-Ring_r1_20200101-000000-000.json' -Root $script:D2 } | Should -Throw '*nicht gefunden*'
    }
    It 'lehnt kaputte, zu grosse und umbenannte Dateien ab' {
        { Read-HUWuBeforeFile -TenantKey 't' -Art 'Update-Ring' -Id 'r1' -File 't_Update-Ring_r1_20261213-140000-000.json' -Root $script:D2 } | Should -Throw '*keine lesbare*'
        { Read-HUWuBeforeFile -TenantKey 't' -Art 'Update-Ring' -Id 'r1' -File 't_Update-Ring_r1_20261213-150000-000.json' -Root $script:D2 } | Should -Throw '*zu gross*'
        # Datei eines anderen Eintrags unter dem Namen dieses Eintrags
        $o = & $script:NewRing; $o.id = 'r9'
        [IO.File]::WriteAllText((Join-Path $script:D2 't_Update-Ring_r1_20261213-160000-000.json'), ($o | ConvertTo-Json -Depth 20))
        { Read-HUWuBeforeFile -TenantKey 't' -Art 'Update-Ring' -Id 'r1' -File 't_Update-Ring_r1_20261213-160000-000.json' -Root $script:D2 } | Should -Throw '*anderen Eintrag*'
        # Ring-Sicherung als Feature-Update ausgegeben
        $x = & $script:NewRing; $x.id = 'f1'
        $n = & $script:Put 't' 'Feature-Update' $x '20261213-170000-000' $script:D2
        { Read-HUWuBeforeFile -TenantKey 't' -Art 'Feature-Update' -Id 'f1' -File $n -Root $script:D2 } | Should -Throw '*kein Feature-Update*'
    }
}

Describe 'Zurueckspielen: anwenden (Graph nachgestellt)' {
    BeforeEach {
        $script:D3 = Join-Path $script:Dir ("lauf-" + [guid]::NewGuid().ToString('N'))
        $script:Bk = Join-Path $script:D3 'neu'
        $script:Calls = New-Object System.Collections.Generic.List[object]
        $script:Cur = & $script:NewRing
        $script:Cur.qualityUpdatesDeferralPeriodInDays = 10; $script:Cur.deadlineGracePeriodInDays = 0; $script:Cur.displayName = 'Ring Neu'
        $script:Apply = $true
        $script:File = & $script:Put 't' 'Update-Ring' (& $script:NewRing) '20261213-090000-000' $script:D3
        Mock -ModuleName HU.WinUpdate Get-HUIntuneGraphAll { @([pscustomobject]@{ '@odata.type' = $script:RingType; displayName = 'Ring Neu' }, [pscustomobject]@{ '@odata.type' = $script:RingType; displayName = 'Belegt' }) }
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph {
            $script:Calls.Add([pscustomobject]@{ Ep = $Endpoint; M = "$Method"; B = $Body })
            if ("$Method" -eq 'PATCH') { if ($script:Apply) { foreach ($k in @($Body.Keys | Where-Object { $_ -ne '@odata.type' })) { $script:Cur.$k = $Body[$k] } }; return }
            $script:Cur | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        }
    }
    It 'setzt nur die bestaetigten Felder, sichert vorher und liest zurueck' {
        $inf = @{}
        $f = Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $script:File -Fields @('qualityUpdatesDeferralPeriodInDays') -Root $script:D3 -BackupRoot $script:Bk -Info $inf
        Test-Path -LiteralPath $f | Should -BeTrue
        (Get-Content -LiteralPath $f -Raw) | Should -Match '"qualityUpdatesDeferralPeriodInDays":\s*10'
        $pa = @($script:Calls | Where-Object { $_.M -eq 'PATCH' })
        $pa.Count | Should -Be 1
        (@($pa[0].B.Keys | Sort-Object) -join ',') | Should -Be '@odata.type,qualityUpdatesDeferralPeriodInDays'
        $pa[0].B['qualityUpdatesDeferralPeriodInDays'] | Should -Be 3
        $pa[0].Ep | Should -Be '/deviceManagement/deviceConfigurations/r1'
        (@($inf.Applied) -join '|') | Should -Be 'Aufschub Qualitaet (Tage): 10 -> 3'
        "$($inf.Mismatch)" | Should -Be ''
        $script:Cur.deadlineGracePeriodInDays | Should -Be 0
        $script:Cur.displayName | Should -Be 'Ring Neu'
    }
    It 'ohne Feldliste: alles, was abweicht - der Name laeuft ueber das Umbenennen' {
        $inf = @{}
        [void](Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $script:File -Root $script:D3 -BackupRoot $script:Bk -Info $inf)
        $pa = @($script:Calls | Where-Object { $_.M -eq 'PATCH' })
        $pa.Count | Should -Be 2
        (@($pa[0].B.Keys | Sort-Object) -join ',') | Should -Be '@odata.type,displayName'
        (@($pa[1].B.Keys | Sort-Object) -join ',') | Should -Be '@odata.type,deadlineGracePeriodInDays,qualityUpdatesDeferralPeriodInDays'
        $script:Cur.displayName | Should -Be 'Ring A'
        @($inf.Applied).Count | Should -Be 3
        "$($inf.Mismatch)" | Should -Be ''
        Should -Invoke -ModuleName HU.WinUpdate Get-HUIntuneGraphAll -Times 1 -Exactly
    }
    It 'Name der Sicherung ist im Tenant schon vergeben: nichts wird geschrieben' {
        $b = & $script:NewRing; $b.displayName = 'Belegt'
        $n = & $script:Put 't' 'Update-Ring' $b '20261213-091500-000' $script:D3
        { Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $n -Root $script:D3 -BackupRoot $script:Bk } | Should -Throw '*gibt es in diesem Tenant schon*'
        @($script:Calls | Where-Object { $_.M -eq 'PATCH' }).Count | Should -Be 0
    }
    It 'Stand hat sich seit der Vorschau geaendert: nichts wird geschrieben' {
        $ex = @{ qualityUpdatesDeferralPeriodInDays = @{ Old = '5'; New = '3' } }
        { Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $script:File -Fields @('qualityUpdatesDeferralPeriodInDays') -Expect $ex -Root $script:D3 -BackupRoot $script:Bk } | Should -Throw '*seit der Vorschau geaendert*'
        @($script:Calls | Where-Object { $_.M -eq 'PATCH' }).Count | Should -Be 0
        Test-Path -LiteralPath $script:Bk | Should -BeFalse
    }
    It 'passt die Vorschau, wird geschrieben' {
        $ex = @{ qualityUpdatesDeferralPeriodInDays = @{ Old = '10'; New = '3' } }
        $f = Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $script:File -Fields @('qualityUpdatesDeferralPeriodInDays') -Expect $ex -Root $script:D3 -BackupRoot $script:Bk
        "$f" | Should -Not -Be ''
        $script:Cur.qualityUpdatesDeferralPeriodInDays | Should -Be 3
    }
    It 'steht schon so: keine Sicherung, kein Schreiben' {
        $script:Cur = & $script:NewRing
        $inf = @{}
        $f = Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $script:File -Root $script:D3 -BackupRoot $script:Bk -Info $inf
        "$f" | Should -Be ''
        @($inf.Applied).Count | Should -Be 0
        @($script:Calls | Where-Object { $_.M -eq 'PATCH' }).Count | Should -Be 0
        Test-Path -LiteralPath $script:Bk | Should -BeFalse
    }
    It 'Intune zeigt danach noch den alten Wert: Hinweis statt Fehler' {
        $script:Apply = $false
        $inf = @{}
        [void](Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $script:File -Fields @('qualityUpdatesDeferralPeriodInDays') -Root $script:D3 -BackupRoot $script:Bk -Info $inf)
        "$($inf.Mismatch)" | Should -Match 'Aufschub Qualitaet'
    }
    It 'nur die Beschreibung: der Name bleibt unberuehrt, auch wenn er doppelte Leerzeichen hat' {
        $script:Cur.displayName = 'Ring  Neu '; $script:Cur.description = 'neu'
        $inf = @{}
        [void](Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $script:File -Fields @('description') -Root $script:D3 -BackupRoot $script:Bk -Info $inf)
        $pa = @($script:Calls | Where-Object { $_.M -eq 'PATCH' })
        $pa.Count | Should -Be 1
        (@($pa[0].B.Keys | Sort-Object) -join ',') | Should -Be '@odata.type,description'
        [string]::Equals("$($script:Cur.displayName)", 'Ring  Neu ', [StringComparison]::Ordinal) | Should -BeTrue
        (@($inf.Applied) -join '|') | Should -Be 'Beschreibung: neu -> alt'
        Should -Invoke -ModuleName HU.WinUpdate Get-HUIntuneGraphAll -Times 0 -Exactly
    }
    It 'ein Feld, das nicht in der Vorschau stand, wird nicht geschrieben' {
        $ex = @{ qualityUpdatesDeferralPeriodInDays = @{ Old = '10'; New = '3' } }
        { Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $script:File -Fields @('qualityUpdatesDeferralPeriodInDays', 'deadlineGracePeriodInDays') -Expect $ex -Root $script:D3 -BackupRoot $script:Bk } | Should -Throw '*stand nicht in der Vorschau*'
        { Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $script:File -Expect $ex -Root $script:D3 -BackupRoot $script:Bk } | Should -Throw '*stand nicht in der Vorschau*'
        @($script:Calls | Where-Object { $_.M -eq 'PATCH' }).Count | Should -Be 0
    }
    It 'scheitern die Einstellungen nach dem Namen, sagt die Meldung, was schon geaendert ist' {
        $script:N = 0
        Mock -ModuleName HU.WinUpdate Invoke-HUIntuneGraph {
            if ("$Method" -eq 'PATCH') { $script:N++; if ($script:N -ge 2) { throw 'HTTP 400' }; foreach ($k in @($Body.Keys | Where-Object { $_ -ne '@odata.type' })) { $script:Cur.$k = $Body[$k] }; return }
            $script:Cur | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        }
        { Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $script:File -Root $script:D3 -BackupRoot $script:Bk } | Should -Throw '*Der Name ist schon zurueckgespielt*HTTP 400*'
        $script:Cur.displayName | Should -Be 'Ring A'
        $script:Cur.qualityUpdatesDeferralPeriodInDays | Should -Be 10
    }
    It 'Frist wird auf leer zurueckgesetzt, wenn die Sicherung keine hatte' {
        $b = & $script:NewRing; $b.deadlineForQualityUpdatesInDays = $null
        $n = & $script:Put 't' 'Update-Ring' $b '20261213-093000-000' $script:D3
        [void](Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r1' -File $n -Fields @('deadlineForQualityUpdatesInDays') -Root $script:D3 -BackupRoot $script:Bk)
        $pa = @($script:Calls | Where-Object { $_.M -eq 'PATCH' })
        $pa.Count | Should -Be 1
        $pa[0].B.ContainsKey('deadlineForQualityUpdatesInDays') | Should -BeTrue
        $null -eq $pa[0].B['deadlineForQualityUpdatesInDays'] | Should -BeTrue
    }
    It 'Hotpatch-Richtlinie und fremde Sicherung werden abgelehnt' {
        { Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Qualitaets-Update' -Id 'r1' -File $script:File -Root $script:D3 } | Should -Throw '*nicht zurueckspielen*'
        { Restore-HUWuProfile -TenantKey 't' -Settings $script:S -Art 'Update-Ring' -Id 'r2' -File $script:File -Root $script:D3 } | Should -Throw '*gehoert nicht*'
        $script:Calls.Count | Should -Be 0
    }
}

Describe 'Zurueckspielen: Oberflaeche' {
    It 'Knopf mit Hilfetext, erst sichtbar, wenn es eine Sicherung gibt' {
        $script:Xaml | Should -Match 'x:Name="btnWuRestore" Content="Zurueckspielen \.\.\."[^>]*Visibility="Collapsed"[^>]*ToolTip="[^"]{40,}"'
        $script:Ui | Should -Match "\`$c\['btnWuRestore'\]\.Add_Click\(\{ Start-HUWuRestore \}\)"
        $script:Ui | Should -Match "Get-HUWuBeforeFiles \`$it0\.Tenant \`$it0\.Art \`$it0\.Id -Max 1"
        $script:Ui | Should -Match "\`$c\['btnWuRestore'\]\.Visibility = \`$\(if \(\`$hasBak\)"
    }
    It 'Ablauf: Auswahl, Vorschau, Rueckfrage, dann erst der Auftrag' {
        $m = [regex]::Match($script:Ui, '(?s)function Start-HUWuRestore \{(.*?)\r?\nfunction Start-HUWuDelete')
        $m.Success | Should -BeTrue
        $b = $m.Groups[1].Value
        $iPick = $b.IndexOf("Key = 'Pick'"); $iPlan = $b.IndexOf('Get-HUWuRestorePlan'); $iAsk = $b.IndexOf('Confirm-HU -Warning'); $iJob = $b.IndexOf("Start-HUWuJob 'restore'")
        $iPick | Should -BeGreaterThan 0
        $iPlan | Should -BeGreaterThan $iPick
        $iAsk | Should -BeGreaterThan $iPlan
        $iJob | Should -BeGreaterThan $iAsk
        $b | Should -Match 'Expect = \$expect'
        $b | Should -Match 'Check = \$true'
        # Unterstrich im Haken-Text verdoppelt (sonst wird er als Tastenkuerzel verschluckt)
        $b | Should -Match "-replace '_', '__'"
    }
    It 'der Auftrag reicht Datei, Felder und Vorschau an den Kern und meldet Hinweise als WARN' {
        $script:Ui | Should -Match "Restore-HUWuProfile -TenantKey \`$tk -Settings \`$Settings -Art \`$x\.Art -Id \`$x\.Id -File ""\`$\(\`$P\.File\)"" -Fields @\(\`$P\.Fields\) -Expect \`$P\.Expect -Info \`$inf"
        $script:Ui | Should -Match "(?s)'restore' \{.*?\`$inf\.Mismatch\) \{ \`$msg \+= .*?\`$lvl = 'WARN' \}"
    }
}
