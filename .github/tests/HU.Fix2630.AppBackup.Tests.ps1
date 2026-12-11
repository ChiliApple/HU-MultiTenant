#Requires -Version 5.1
<#
.SYNOPSIS
    Pester 5: App-Sicherung 2.6.30 - keine Sicherung in der Sicherung, Quelldateien blockweise, Anzeige "Letzte Sicherung".
.NOTES
    Alle Dateien liegen in einem eigenen Ordner HU-AB-2630-* im Temp-Ordner, APPDATA und LOCALAPPDATA zeigen dorthin.
    Nichts im echten Benutzerprofil. Der Ordner wird am Ende geloescht.
#>

BeforeAll {
    $script:Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:Tmp = Join-Path ([IO.Path]::GetTempPath()) ('HU-AB-2630-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:Tmp -Force | Out-Null
    $script:OldAppData = $env:APPDATA; $script:OldLocal = $env:LOCALAPPDATA
    $env:APPDATA = Join-Path $script:Tmp 'appdata'; $env:LOCALAPPDATA = Join-Path $script:Tmp 'localappdata'
    New-Item -ItemType Directory -Path $env:APPDATA, $env:LOCALAPPDATA -Force | Out-Null
    Import-Module (Join-Path $script:Root 'Core\HU.AppBackup.psm1') -Force -DisableNameChecking
    $script:Pw = 'Korrekt-Pferd-42'
    $script:Iter = 600000
    # kleine Umgebung: App, Daten, Ordner der Tenant-Backups mit einem Tenant-Stand
    $script:MkEnv = {
        param([string]$Name)
        $b = Join-Path $script:Tmp $Name
        $app = Join-Path $b 'app'; $dat = Join-Path $b 'data'; $bk = Join-Path $b 'backups'
        foreach ($d in (Join-Path $app 'Config'), $dat, (Join-Path $bk 'T1\2026')) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
        Set-Content -LiteralPath (Join-Path (Join-Path $app 'Config') 'settings.json') -Value '{"tenants":[{"key":"T1"}],"ui":{}}' -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $dat 'ui-state.json') -Value '{"a":1}' -Encoding UTF8
        $big = New-Object byte[] 200000; (New-Object Random 3).NextBytes($big)
        [IO.File]::WriteAllBytes((Join-Path $bk 'T1\2026\stand.json'), $big)
        Set-Content -LiteralPath (Join-Path $bk 'T1\2026\x.json') -Value '{"b":1}' -Encoding UTF8
        [pscustomobject]@{ B = $b; App = $app; Dat = $dat; Bk = $bk }
    }
    $script:Sources = {
        param($E, [hashtable]$Stats = @{})
        @(Get-HUAppBackupSources -AppRoot $E.App -DataRoot $E.Dat -BackupRoot $E.Bk -IncludeTenantBackups -Stats $Stats)
    }
    $script:Sha = { param([string]$Path) (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
}

AfterAll {
    $env:APPDATA = $script:OldAppData; $env:LOCALAPPDATA = $script:OldLocal
    Remove-Item -LiteralPath $script:Tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'App-Sicherung 2.6.30: keine Sicherung in der Sicherung' {
    It '(a) Sicherungsordner gleich Ordner der Tenant-Backups: zweite Sicherung ohne .husicherung, nicht groesser' {
        $E = & $script:MkEnv 'gleich'
        $t0 = Get-Date '2026-12-10T00:05:00'
        $r1 = New-HUAppBackup -Sources (& $script:Sources $E) -Password $script:Pw -Folder $E.Bk -AppVersion '2.6.30' -Pc 'PC1' -Large -Iterations $script:Iter -Now $t0
        # Teil-Datei eines abgebrochenen Laufs liegt auch noch dort
        Set-Content -LiteralPath (Join-Path $E.Bk 'HU-Sicherung_PC1_2026-12-10_120000.husicherung.tmp') -Value 'teil'
        $st = @{}
        $src2 = & $script:Sources $E $st
        @($src2.Name | Where-Object { $_ -match '\.husicherung' }).Count | Should -Be 0
        $st['OwnSkipped'] | Should -Be 2
        $src2.Name | Should -Contain 'backups/T1/2026/x.json'
        $r2 = New-HUAppBackup -Sources $src2 -Password $script:Pw -Folder $E.Bk -AppVersion '2.6.30' -Pc 'PC1' -Large -Iterations $script:Iter -Now $t0.AddDays(1)
        $r2.Files | Should -Be $r1.Files
        $l1 = (Get-Item -LiteralPath $r1.Path).Length; $l2 = (Get-Item -LiteralPath $r2.Path).Length
        $l2 | Should -BeLessThan ($l1 * 1.2 + 4096)
        $o = Open-HUAppBackup -Path $r2.Path -Password $script:Pw -AppVersion '2.6.30' -AppRoot $E.App -DataRoot $E.Dat -BackupRoot $E.Bk
        $o.Errors.Count | Should -Be 0
        @($o.Rows.Name | Where-Object { $_ -match '\.husicherung' }).Count | Should -Be 0
    }
    It '(b) Sicherungsordner als Unterordner: ebenso, auch fremde Sicherungen in anderen Unterordnern bleiben draussen' {
        $E = & $script:MkEnv 'unter'
        $out = Join-Path $E.Bk 'App-Sicherung'
        $t0 = Get-Date '2026-12-10T00:05:00'
        $r1 = New-HUAppBackup -Sources (& $script:Sources $E) -Password $script:Pw -Folder $out -AppVersion '2.6.30' -Pc 'PC1' -Large -Iterations $script:Iter -Now $t0
        New-Item -ItemType Directory -Path (Join-Path $E.Bk 'T1\alt') -Force | Out-Null
        Copy-Item -LiteralPath $r1.Path -Destination (Join-Path $E.Bk 'T1\alt\HU-Sicherung_PC-2_2026-12-01_010203.husicherung')
        $st = @{}
        $src2 = & $script:Sources $E $st
        @($src2.Name | Where-Object { $_ -match '\.husicherung' }).Count | Should -Be 0
        $st['OwnSkipped'] | Should -Be 2
        $src2.Name | Should -Contain 'backups/T1/2026/x.json'
        $r2 = New-HUAppBackup -Sources $src2 -Password $script:Pw -Folder $out -AppVersion '2.6.30' -Pc 'PC1' -Large -Iterations $script:Iter -Now $t0.AddDays(1)
        $r2.Files | Should -Be $r1.Files
        (Get-Item -LiteralPath $r2.Path).Length | Should -BeLessThan ((Get-Item -LiteralPath $r1.Path).Length * 1.2 + 4096)
    }
    It 'andere Dateien mit aehnlichem Namen bleiben in der Sicherung' {
        $E = & $script:MkEnv 'aehnlich'
        Set-Content -LiteralPath (Join-Path $E.Bk 'T1\HU-Sicherung-Notiz.txt') -Value 'x'
        Set-Content -LiteralPath (Join-Path $E.Bk 'T1\export.husicherung.json') -Value '{}'
        $n = @((& $script:Sources $E).Name)
        $n | Should -Contain 'backups/T1/HU-Sicherung-Notiz.txt'
        $n | Should -Contain 'backups/T1/export.husicherung.json'
    }
    It 'ohne Tenant-Backups und ohne Muster: Zaehler bleibt 0' {
        $E = & $script:MkEnv 'ohne'
        $st = @{}
        [void](Get-HUAppBackupSources -AppRoot $E.App -DataRoot $E.Dat -BackupRoot $E.Bk -Stats $st)
        $st['OwnSkipped'] | Should -Be 0
    }
}

Describe 'App-Sicherung 2.6.30: blockweise kopieren, Format unveraendert' {
    BeforeAll {
        $script:EF = & $script:MkEnv 'format'
        # groesser als ein Kopierblock (1 MB) und krumme Laenge
        $script:BigLen = 3MB + 7
        $b = New-Object byte[] $script:BigLen; (New-Object Random 11).NextBytes($b)
        $script:BigPath = Join-Path $script:EF.Bk 'T1\2026\gross.bin'
        [IO.File]::WriteAllBytes($script:BigPath, $b)
        $script:SrcF = & $script:Sources $script:EF
        $script:RF = New-HUAppBackup -Sources $script:SrcF -Password $script:Pw -Folder (Join-Path $script:EF.B 'out') -AppVersion '2.6.30' -Pc 'PC1' -Large -Iterations $script:Iter
        $script:OF = Open-HUAppBackup -Path $script:RF.Path -Password $script:Pw -AppVersion '2.6.30' -AppRoot $script:EF.App -DataRoot $script:EF.Dat -BackupRoot $script:EF.Bk
    }
    It '(c) Pruefsumme und Groesse im Manifest stimmen mit den Dateien (Get-FileHash)' {
        $script:OF.Errors.Count | Should -Be 0
        $m = @{}; foreach ($f in @($script:OF.Manifest.Files)) { $m["$($f.Name)"] = $f }
        foreach ($s in $script:SrcF) {
            $m.ContainsKey($s.Name) | Should -BeTrue -Because $s.Name
            "$($m[$s.Name].Sha256)" | Should -BeExactly (& $script:Sha $s.Path) -Because $s.Name
            "$($m[$s.Name].Sha256)" | Should -Match '^[0-9a-f]{64}$'
            [int64]$m[$s.Name].Size | Should -Be (Get-Item -LiteralPath $s.Path).Length -Because $s.Name
        }
        [int64]$script:RF.Bytes | Should -Be ([int64](@($script:SrcF | ForEach-Object { (Get-Item -LiteralPath $_.Path).Length }) | Measure-Object -Sum).Sum)
    }
    It '(c) neue Sicherung laesst sich pruefen und wiederherstellen' {
        $sp = Join-Path (Join-Path $script:EF.App 'Config') 'settings.json'
        $orig = & $script:Sha $sp
        Set-Content -LiteralPath $sp -Value '{"tenants":[],"geaendert":true}' -Encoding UTF8
        $w = Restore-HUAppBackup -Opened $script:OF -Areas @('Einstellungen (Tenants, Oberflaeche)') -AppRoot $script:EF.App -DataRoot $script:EF.Dat -BackupRoot $script:EF.Bk -SettingsValidator { param($f) $true }
        $w.Written | Should -Be 1
        & $script:Sha $sp | Should -Be $orig
    }
    It '(d) Datei groesser als ein Kopierblock kommt bytegleich zurueck' {
        $orig = & $script:Sha $script:BigPath
        $row = $script:OF.Rows | Where-Object { $_.Name -eq 'backups/T1/2026/gross.bin' }
        $row | Should -Not -BeNullOrEmpty
        $row.Size | Should -Be $script:BigLen
        [IO.File]::WriteAllBytes($script:BigPath, [byte[]](1, 2, 3))
        $areas = @($script:OF.Rows | Where-Object { $_.Name -like 'backups/*' } | ForEach-Object { $_.Area } | Select-Object -Unique)
        [void](Restore-HUAppBackup -Opened $script:OF -Areas $areas -AppRoot $script:EF.App -DataRoot $script:EF.Dat -BackupRoot $script:EF.Bk)
        (Get-Item -LiteralPath $script:BigPath).Length | Should -Be $script:BigLen
        & $script:Sha $script:BigPath | Should -Be $orig
    }
    It 'Kopieren mit kleinem Puffer: gleiche Pruefsumme wie in einem Stueck' {
        $mod = Get-Module HU.AppBackup
        $data = New-Object byte[] (70000 + 3); (New-Object Random 2).NextBytes($data)
        $res = & $mod {
            param($d)
            $src = New-Object IO.MemoryStream (, $d); $dst = New-Object IO.MemoryStream
            $r = Copy-HUAbStreamHashed -Source $src -Target $dst -BufferSize 4096
            # wiederverwendeter Puffer wie im Sicherungslauf (zweimal derselbe)
            $pb = New-Object byte[] 4096; $outs = @()
            foreach ($k in 1, 2) { $s2 = New-Object IO.MemoryStream (, $d); $d2 = New-Object IO.MemoryStream; $r2 = Copy-HUAbStreamHashed -Source $s2 -Target $d2 -Buffer $pb; $outs += , @($r2.Sha256, [Convert]::ToBase64String($d2.ToArray())) }
            [pscustomobject]@{ R = $r; Out = $dst.ToArray(); Ref = (Get-HUAbSha256 $d); Reuse = $outs }
        } $data
        $res.R.Size | Should -Be $data.Length
        $res.R.Sha256 | Should -BeExactly $res.Ref
        [Convert]::ToBase64String($res.Out) | Should -Be ([Convert]::ToBase64String($data))
        foreach ($o in $res.Reuse) { $o[0] | Should -BeExactly $res.Ref; $o[1] | Should -Be ([Convert]::ToBase64String($data)) }
    }
    It 'leere Datei: Groesse 0 und Pruefsumme der leeren Eingabe' {
        $mod = Get-Module HU.AppBackup
        $r = & $mod { Copy-HUAbStreamHashed -Source (New-Object IO.MemoryStream) -Target ([IO.Stream]::Null) }
        $r.Size | Should -Be 0
        $r.Sha256 | Should -Be 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
    }
}

Describe 'App-Sicherung 2.6.30: Waechter' {
    BeforeAll {
        $script:ModText = [IO.File]::ReadAllText((Join-Path $script:Root 'Core\HU.AppBackup.psm1'))
        $tokens = $null; $errs = $null
        $ast = [Management.Automation.Language.Parser]::ParseInput($script:ModText, [ref]$tokens, [ref]$errs)
        $script:Fn = @{}
        foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { $script:Fn[$f.Name] = $f.Extent.Text }
    }
    It '(e) im Sicherungspfad wird keine Quelldatei mehr ganz in einen MemoryStream gelesen' {
        $script:Fn.ContainsKey('Read-HUAbFileBytes') | Should -BeFalse
        $nb = $script:Fn['New-HUAppBackup']
        $nb | Should -Not -BeNullOrEmpty
        $nb | Should -Not -Match 'ReadAllBytes|Read-HUAbFileBytes|\.CopyTo\('
        $nb | Should -Match 'Copy-HUAbStreamHashed'
        # einziger MemoryStream: das ZIP selbst ohne Tenant-Backups (-Large)
        $ms = @([regex]::Matches($nb, 'MemoryStream'))
        $ms.Count | Should -Be 1
        $line = @($nb -split "`n" | Where-Object { $_ -match 'MemoryStream' })[0]
        $line.Trim() | Should -Match '^\$zs\s*=\s*if \(\$Large\)'
        foreach ($f in 'Open-HUAbReadFile', 'Copy-HUAbStreamHashed') {
            $script:Fn[$f] | Should -Not -BeNullOrEmpty -Because $f
            $script:Fn[$f] | Should -Not -Match 'MemoryStream|ReadAllBytes|ToArray|CopyTo' -Because $f
        }
    }
    It 'eigene Sicherungen werden ueber den Dateinamen ausgelassen (Muster mit Teil-Datei)' {
        $script:ModText | Should -Match ([regex]::Escape("HUAbOwnFileRx = '^HU-Sicherung_[A-Za-z0-9-]{1,40}_\d{4}-\d{2}-\d{2}_\d{6}\.husicherung(\.tmp)?$'"))
        $script:Fn['Get-HUAppBackupSources'] | Should -Match 'HUAbOwnFileRx'
        # Wiederherstellen aelterer Sicherungen bleibt unveraendert erlaubt
        $script:Fn['Resolve-HUAppBackupTarget'] | Should -Not -Match 'HUAbOwnFileRx'
    }
}

Describe 'App-Sicherung 2.6.30: Warnung bei Sicherungen ueber den Grenzen von Pruefen/Wiederherstellen' {
    BeforeAll {
        $script:EW = & $script:MkEnv 'grenzen'
        $script:SrcW = & $script:Sources $script:EW
        $script:ModW = Get-Module HU.AppBackup
        $script:OldLim = & $script:ModW { $script:HUAbLimits.Clone() }
        $script:SetLim = { param([hashtable]$L) & $script:ModW { param($x) foreach ($k in @($x.Keys)) { $script:HUAbLimits[$k] = $x[$k] } } $L }
        $script:NewW = { param([int]$Sec) New-HUAppBackup -Sources $script:SrcW -Password $script:Pw -Folder (Join-Path $script:EW.B 'out') -AppVersion '2.6.30' -Pc 'PC1' -Large -Iterations $script:Iter -Now ((Get-Date '2026-12-11T00:00:00').AddSeconds($Sec)) }
    }
    AfterEach { & $script:SetLim $script:OldLim }
    It 'innerhalb der Grenzen: keine Warnung' {
        $r = & $script:NewW 1
        "$($r.Warning)" | Should -BeNullOrEmpty
    }
    It 'Datei ueber der Grenze je Datei: Sicherung entsteht trotzdem, Warnung nennt Datei und Groesse, Pruefen lehnt wirklich ab' {
        & $script:SetLim @{ EntryBytes = 100000 }
        $r = & $script:NewW 2
        Test-Path -LiteralPath $r.Path | Should -BeTrue
        $r.Warning | Should -Match "Datei 'backups/T1/2026/stand\.json' mit 0\.2 MB"
        $r.Warning | Should -Match 'laesst sich so nicht wiederherstellen'
        $r.Warning | Should -Not -Match 'gesamt'
        $o = Open-HUAppBackup -Path $r.Path -Password $script:Pw -AppVersion '2.6.30' -AppRoot $script:EW.App -DataRoot $script:EW.Dat -BackupRoot $script:EW.Bk
        (@($o.Errors) -join ' ') | Should -Match 'zu gross'
    }
    It 'gesamt ueber der Grenze: Warnung nennt die Gesamtgroesse, Pruefen lehnt wirklich ab' {
        & $script:SetLim @{ TotalBytes = 150000 }
        $r = & $script:NewW 3
        $r.Warning | Should -Match 'gesamt 0\.2 MB'
        $r.Warning | Should -Not -Match "Datei '"
        $o = Open-HUAppBackup -Path $r.Path -Password $script:Pw -AppVersion '2.6.30' -AppRoot $script:EW.App -DataRoot $script:EW.Dat -BackupRoot $script:EW.Bk
        (@($o.Errors) -join ' ') | Should -Match 'zu gross'
    }
    It 'Grenzen kommen aus derselben Quelle wie beim Oeffnen (keine zweite Zahl)' {
        $txt = [IO.File]::ReadAllText((Join-Path $script:Root 'Core\HU.AppBackup.psm1'))
        $fn = [regex]::Match($txt, '(?s)function Get-HUAbLimitWarning.*?\n}').Value
        $fn | Should -Match '\$script:HUAbLimits'
        $fn | Should -Not -Match '512MB|2GB|200000'
        [regex]::Match($txt, '(?s)function New-HUAppBackup.*?\n}').Value | Should -Match 'Get-HUAbLimitWarning'
    }
}

Describe 'App-Sicherung 2.6.30: Anzeige Letzte Sicherung' {
    BeforeAll {
        function Read-HUJsonFile([string]$Path) { if (Test-Path -LiteralPath $Path) { return ([IO.File]::ReadAllText($Path) | ConvertFrom-Json) } return $null }
        function Write-HUJsonFile([string]$Path, $Object, [int]$Depth = 5) { [IO.File]::WriteAllText($Path, ($Object | ConvertTo-Json -Depth $Depth)) }
        . (Join-Path $script:Root 'Functions\UI-State.ps1')
        . (Join-Path $script:Root 'Functions\UI-AppBackup.ps1')
        $script:StateFilePath = Join-Path $script:Tmp 'ui-state.json'
        $script:AbRestored = $false
        $script:Reload = { $script:UIState = $null }
        $script:UiText = [IO.File]::ReadAllText((Join-Path $script:Root 'Functions\UI-AppBackup.ps1'))
    }
    BeforeEach { $script:UIState = $null; Remove-Item -LiteralPath $script:StateFilePath -ErrorAction SilentlyContinue }
    It 'Erfolg wird sofort gespeichert (auch ohne regulaeres Beenden der App)' {
        Set-HUAbOutcome -Ok -Text 'ok, 12 Dateien (3.4 MB), automatisch' -When (Get-Date '2026-12-11T00:09:41')
        Test-Path -LiteralPath $script:StateFilePath | Should -BeTrue
        & $script:Reload
        ConvertTo-HUAbTimeText (Get-HUStateValue 'appBackupLast' '') | Should -Be '11.12.2026 00:09'
        Get-HUStateValue 'appBackupResult' '' | Should -Be 'ok, 12 Dateien (3.4 MB), automatisch'
        (Get-HUAbStatusInfo).HasError | Should -BeFalse
        Format-HUAbStatusText | Should -Be '11.12.2026 00:09  -  ok, 12 Dateien (3.4 MB), automatisch'
    }
    It 'Fehlschlag danach: letzter Erfolg bleibt (Zeit und Groesse), Fehler mit eigener Zeit' {
        Set-HUAbOutcome -Ok -Text 'ok, 12 Dateien (3.4 MB)' -When (Get-Date '2026-12-11T00:09:41')
        Set-HUAbOutcome -Text 'Stream was too long.' -When (Get-Date '2026-12-11T07:21:36')
        & $script:Reload
        $i = Get-HUAbStatusInfo
        $i.Last | Should -Be '11.12.2026 00:09'
        $i.OkText | Should -Be 'ok, 12 Dateien (3.4 MB)'
        $i.HasError | Should -BeTrue
        $i.ErrorTime | Should -Be '11.12.2026 07:21'
        $t = Format-HUAbStatusText $i
        $t | Should -Match '^11\.12\.2026 00:09  -  ok, 12 Dateien \(3\.4 MB\)'
        $t | Should -Match 'Fehlgeschlagen 11\.12\.2026 07:21: Stream was too long\.$'
        # Automatik richtet sich weiter nur nach dem letzten Erfolg
        Test-HUAppBackupDue 'taeglich' (Get-HUStateValue 'appBackupLast' '') (Get-Date '2026-12-11T12:00:00') | Should -BeFalse
    }
    It 'Erfolg nach einem Fehlschlag: Fehler verschwindet' {
        Set-HUAbOutcome -Text 'Netzlaufwerk fehlt' -When (Get-Date '2026-12-11T07:00:00')
        Set-HUAbOutcome -Ok -Text 'ok, 3 Dateien (0.1 MB)' -When (Get-Date '2026-12-11T08:00:00')
        & $script:Reload
        $i = Get-HUAbStatusInfo
        $i.HasError | Should -BeFalse
        $i.Error | Should -BeNullOrEmpty
        Format-HUAbStatusText $i | Should -Be '11.12.2026 08:00  -  ok, 3 Dateien (0.1 MB)'
    }
    It 'noch nie erfolgreich, aber gescheitert' {
        Set-HUAbOutcome -Text 'Automatik: kein Kennwort gespeichert' -When (Get-Date '2026-12-11T07:00:00')
        $t = Format-HUAbStatusText
        $t | Should -Match '^noch keine erfolgreiche'
        $t | Should -Match 'Fehlgeschlagen 11\.12\.2026 07:00: Automatik: kein Kennwort gespeichert'
        Format-HUAbStatusText ([pscustomobject]@{ Last = ''; OkText = ''; Error = ''; ErrorTime = ''; HasError = $false }) | Should -Be 'noch keine'
    }
    It 'Stand aus aelteren Versionen (Fehler im Ergebnistext, ohne eigene Zeit)' {
        Set-HUStateValue 'appBackupLast' '2026-12-10T00:12:45'
        Set-HUStateValue 'appBackupResult' 'FEHLER: Stream was too long.'
        $i = Get-HUAbStatusInfo
        $i.HasError | Should -BeTrue
        $i.Error | Should -Be 'Stream was too long.'
        $i.OkText | Should -BeNullOrEmpty
        $t = Format-HUAbStatusText $i
        $t | Should -Match '^10\.12\.2026 00:12'
        $t | Should -Match 'Fehlgeschlagen \(Zeitpunkt unbekannt\): Stream was too long\.'
        $t | Should -Not -Match 'FEHLER:'
        # naechster Fehlschlag ersetzt den alten Text, ein alter "FEHLER"-Text bleibt nicht als Erfolgstext stehen
        Set-HUAbOutcome -Text 'neu' -When (Get-Date '2026-12-11T09:00:00')
        Get-HUStateValue 'appBackupResult' '' | Should -BeNullOrEmpty
        (Get-HUAbStatusInfo).ErrorTime | Should -Be '11.12.2026 09:00'
    }
    It 'Sicherung setzt den Stand nur ueber Set-HUAbOutcome (mit Speichern)' {
        @([regex]::Matches($script:UiText, "Set-HUStateValue 'appBackup(Last|Result|Error|ErrorTime)'")).Count | Should -Be 7
        $fn = [regex]::Match($script:UiText, '(?s)function Set-HUAbOutcome.*?\n}').Value
        @([regex]::Matches($fn, "Set-HUStateValue 'appBackup(Last|Result|Error|ErrorTime)'")).Count | Should -Be 7
        $fn | Should -Match 'Save-HUUIState'
        $script:UiText | Should -Match 'Set-HUAbOutcome -Ok -Text'
        $script:UiText | Should -Match 'Set-HUAbOutcome -Text "\$err"'
    }
    It 'Fehlschlag ohne Text bleibt als Fehler sichtbar' {
        Set-HUAbOutcome -Ok -Text 'ok, 1 Dateien (0 MB)' -When (Get-Date '2026-12-11T00:09:41')
        Set-HUAbOutcome -Text '' -When (Get-Date '2026-12-11T07:00:00')
        $i = Get-HUAbStatusInfo
        $i.HasError | Should -BeTrue
        $i.Error | Should -Match 'unbekannter Fehler'
        $i.Last | Should -Be '11.12.2026 00:09'
    }
    Context 'Anzeigen im Reiter und in der Kopfzeile (Stellvertreter statt Fenster)' {
        BeforeAll {
            function Get-HUBrush([string]$Color, [string]$Role) { return $Color }
            function Test-HUJobRunning([string]$Name) { return $false }
            function Get-HUProp($Object, [string]$Name, $Default = $null) { if ($Object -and $Object.PSObject.Properties[$Name]) { return $Object.$Name } return $Default }
            $script:Settings = [pscustomobject]@{ ui = [pscustomobject]@{ appBackupMode = 'taeglich' } }
            $script:AbProg = $null
            $script:MkCtl = { [pscustomobject]@{ Text = ''; Foreground = $null; ToolTip = $null; IsEnabled = $true; Content = '' } }
            $script:ShowAll = {
                $c = @{}; foreach ($n in 'txtAbPwInfo', 'btnAbPw', 'btnAbNow', 'btnAbCheck', 'btnAbRestore', 'txtAbLast') { $c[$n] = & $script:MkCtl }
                $script:AbDlg = @{ C = $c; W = $null; Pw = $null }
                $script:Controls = @{ txtAppBackupStatus = (& $script:MkCtl) }
                Set-StrictMode -Version 1
                try { Update-HUAbTabInfo } finally { Set-StrictMode -Off }
                [pscustomobject]@{ Tab = $c.txtAbLast; Head = $script:Controls['txtAppBackupStatus'] }
            }
        }
        AfterAll { $script:AbDlg = $null; $script:Controls = $null }
        It 'Erfolg: eine Zeile, normale Farbe, Kopfzeile ohne Warnung' {
            Set-HUAbOutcome -Ok -Text 'ok, 12 Dateien (3.4 MB)' -When (Get-Date '2026-12-11T00:09:41')
            $r = & $script:ShowAll
            $r.Tab.Text | Should -Be '11.12.2026 00:09  -  ok, 12 Dateien (3.4 MB)'
            $r.Tab.Foreground | Should -Be '#AAAAAA'
            $r.Head.Text | Should -Not -Match '!'
            "$($r.Head.ToolTip)" | Should -Match 'zuletzt 11\.12\.2026 00:09 \(ok, 12 Dateien \(3\.4 MB\)\)'
        }
        It 'Fehler nach Erfolg: beide Zeiten im Reiter, Kopfzeile orange mit beiden Angaben' {
            Set-HUAbOutcome -Ok -Text 'ok, 12 Dateien (3.4 MB)' -When (Get-Date '2026-12-11T00:09:41')
            Set-HUAbOutcome -Text 'Stream was too long.' -When (Get-Date '2026-12-11T07:21:36')
            $r = & $script:ShowAll
            $r.Tab.Text | Should -Match '^11\.12\.2026 00:09  -  ok, 12 Dateien \(3\.4 MB\)'
            $r.Tab.Text | Should -Match 'Fehlgeschlagen 11\.12\.2026 07:21: Stream was too long\.'
            $r.Tab.Foreground | Should -Be '#FF9800'
            $r.Head.Text | Should -Match '!'
            "$($r.Head.ToolTip)" | Should -Match 'fehlgeschlagen 11\.12\.2026 07:21: Stream was too long\.'
            "$($r.Head.ToolTip)" | Should -Match 'Letzte erfolgreiche: 11\.12\.2026 00:09 \(ok, 12 Dateien \(3\.4 MB\)\)'
        }
        It 'Stand aus aelteren Versionen: Fehler ohne Zeit, kein "FEHLER:" neben der alten Erfolgszeit' {
            Set-HUStateValue 'appBackupLast' '2026-12-10T00:12:45'
            Set-HUStateValue 'appBackupResult' 'FEHLER: Stream was too long.'
            $r = & $script:ShowAll
            $r.Tab.Text | Should -Not -Match 'FEHLER:'
            $r.Tab.Text | Should -Match '^10\.12\.2026 00:12\r?\nFehlgeschlagen \(Zeitpunkt unbekannt\): Stream was too long\.$'
            $r.Head.Text | Should -Match '!'
        }
        It 'Erfolg mit Warnung: kurzer Zusatz in Hinweisfarbe, ganzer Text im Tooltip und in der Kopfzeile' {
            Set-HUAbOutcome -Ok -Text 'ok, 9 Dateien (2900 MB)' -When (Get-Date '2026-12-11T00:09:41') -Warning 'Diese Sicherung ist groesser als das ... (gesamt 2900 MB).'
            & $script:Reload
            $r = & $script:ShowAll
            $r.Tab.Text | Should -Match '^11\.12\.2026 00:09  -  ok, 9 Dateien \(2900 MB\)\r?\nHinweis: laesst sich so nicht wiederherstellen'
            $r.Tab.Foreground | Should -Be '#FFB74D'
            "$($r.Tab.ToolTip)" | Should -Match 'gesamt 2900 MB'
            "$($r.Head.ToolTip)" | Should -Match 'Hinweis: Diese Sicherung ist groesser'
            $r.Head.Text | Should -Not -Match '!'
        }
        It 'Warnung bleibt bei einem spaeteren Fehlschlag, verschwindet beim naechsten Erfolg ohne Warnung' {
            Set-HUAbOutcome -Ok -Text 'ok, 9 Dateien (2900 MB)' -When (Get-Date '2026-12-11T00:09:41') -Warning 'zu gross'
            Set-HUAbOutcome -Text 'Netzlaufwerk fehlt' -When (Get-Date '2026-12-11T07:00:00')
            $r = & $script:ShowAll
            $r.Tab.Text | Should -Match 'Hinweis: laesst sich so nicht wiederherstellen'
            $r.Tab.Text | Should -Match 'Fehlgeschlagen 11\.12\.2026 07:00: Netzlaufwerk fehlt'
            $r.Tab.Foreground | Should -Be '#FF9800'
            Set-HUAbOutcome -Ok -Text 'ok, 3 Dateien (1 MB)' -When (Get-Date '2026-12-12T00:09:41')
            & $script:Reload
            $r = & $script:ShowAll
            $r.Tab.Text | Should -Be '12.12.2026 00:09  -  ok, 3 Dateien (1 MB)'
            $r.Tab.Foreground | Should -Be '#AAAAAA'
            $r.Tab.ToolTip | Should -BeNullOrEmpty
        }
        It 'Ergebnis der Sicherung reicht die Warnung an Protokoll und Zustand weiter' {
            $script:UiText | Should -Match 'Warning = "\$\(\$r\.Warning\)"'
            $script:UiText | Should -Match 'Set-HUAbOutcome -Ok -Text .* -Warning \$warn'
            $script:UiText | Should -Match 'if \(\$warn\) \{ Write-HULogWarn'
        }
    }
}
