#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests (Pester 5) fuer reine Funktionen von HU-MultiTenant - ohne Netzwerk, ohne Oberflaeche.
.NOTES
    Aufruf: Invoke-Pester .github\tests   (oder ueber Invoke-CITests.ps1)
#>

BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:AppRoot = $root
    if ($IsWindows -or $PSVersionTable.PSVersion.Major -le 5) { Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase }
    if (-not $env:APPDATA) { $env:APPDATA = [System.IO.Path]::GetTempPath() }
    Import-Module (Join-Path $root 'Core\HU.Auth.psm1') -Force -DisableNameChecking
    function Write-HULogWarn { param($Message) }
    function Write-HULogDebug { param($Message) }
    . (Join-Path $root 'Functions\UI-Common.ps1')
    . (Join-Path $root 'Functions\UI-State.ps1')
    . (Join-Path $root 'Functions\UI-Snippets.ps1')
    . (Join-Path $root 'Functions\UI-Settings.ps1')
    . (Join-Path $root 'Functions\UI-Tenants.ps1')
    . (Join-Path $root 'Functions\Core-Update.ps1')
    . (Join-Path $root 'Core\HU.QSParams.ps1')
    . (Join-Path $root 'Functions\UI-QSTable.ps1')
}

Describe 'Reiter verschieben: Reihenfolge' {
    It 'gespeicherte Reihenfolge, unbekannte weg, neue hinten' {
        (Get-HUTabOrder -Saved @('tabTeams', 'tabAlt', 'tabApps') -Current @('tabQuickScript', 'tabApps', 'tabTeams', 'tabNeu')) -join ',' | Should -Be 'tabTeams,tabApps,tabQuickScript,tabNeu'
        (Get-HUTabOrder -Saved @() -Current @('a', 'b')) -join ',' | Should -Be 'a,b'
        (Get-HUTabOrder -Saved @('b', 'b', 'a') -Current @('a', 'b')) -join ',' | Should -Be 'b,a'
    }
    It 'beim Start eingebunden, Kontextmenue zum Zuruecksetzen' {
        $src = Get-Content -LiteralPath (Join-Path $script:AppRoot 'Functions\UI-State.ps1') -Raw
        $src | Should -Match 'try \{ Initialize-HUTabDrag \}'
        $src | Should -Match 'Reiter-Reihenfolge zuruecksetzen'
    }
}

Describe 'Secret-Ablauf: Select-AppSecretMatch' {
    It 'erkennt das gespeicherte Secret am Hint' {
        $creds = @(
            [pscustomobject]@{ hint = 'abc'; displayName = 'alt'; endDateTime = '2026-01-01T00:00:00Z' }
            [pscustomobject]@{ hint = 'xYz'; displayName = 'neu'; endDateTime = '2031-06-30T12:00:00Z' }
        )
        $r = Select-AppSecretMatch -PasswordCredentials $creds -Hint 'xYz'
        $r.Matched | Should -BeTrue
        $r.DisplayName | Should -Be 'neu'
        $r.EndDate.Year | Should -Be 2031
    }
    It 'Hint ist case-sensitiv' {
        $creds = @([pscustomobject]@{ hint = 'xyz'; displayName = 'a'; endDateTime = '2031-06-30T12:00:00Z' })
        (Select-AppSecretMatch -PasswordCredentials $creds -Hint 'XYZ').Matched | Should -BeFalse
    }
    It 'ohne Treffer: naechstes noch gueltiges Secret' {
        $creds = @(
            [pscustomobject]@{ hint = 'aaa'; displayName = 'abgelaufen'; endDateTime = '2020-01-01T00:00:00Z' }
            [pscustomobject]@{ hint = 'bbb'; displayName = 'spaet'; endDateTime = '2035-01-01T00:00:00Z' }
            [pscustomobject]@{ hint = 'ccc'; displayName = 'frueh'; endDateTime = '2033-01-01T00:00:00Z' }
        )
        $r = Select-AppSecretMatch -PasswordCredentials $creds -Hint 'zzz'
        $r.Matched | Should -BeFalse
        $r.DisplayName | Should -Be 'frueh'
    }
    It 'keine Secrets: kein Datum' {
        (Select-AppSecretMatch -PasswordCredentials @() -Hint 'abc').EndDate | Should -BeNullOrEmpty
    }
}

Describe 'Secret-Ablauf: Anzeige (Get-HUSecretInfo)' {
    BeforeEach {
        $script:Settings = [pscustomobject]@{ tenants = @([pscustomobject]@{ key = 'T1'; displayName = 'Schule 1' }); ui = [pscustomobject]@{ secretWarnDays = 30 } }
        $script:SecretCache = @{}
    }
    It 'Stufen nach Resttagen' {
        $script:SecretCache['T1'] = [pscustomobject]@{ Status = 'OK'; EndDate = (Get-Date).AddDays(100).ToString('s'); Matched = $true; Checked = (Get-Date).ToString('s'); Error = '' }
        (Get-HUSecretInfo 'T1').Level | Should -Be 'OK'
        $script:SecretCache['T1'].EndDate = (Get-Date).AddDays(20).ToString('s')
        (Get-HUSecretInfo 'T1').Level | Should -Be 'Warn'
        $script:SecretCache['T1'].EndDate = (Get-Date).AddDays(3).ToString('s')
        (Get-HUSecretInfo 'T1').Level | Should -Be 'Critical'
        $script:SecretCache['T1'].EndDate = (Get-Date).AddDays(-2).ToString('s')
        (Get-HUSecretInfo 'T1').Level | Should -Be 'Expired'
    }
    It 'manuelles Datum, wenn Graph nichts liefert' {
        $script:Settings.tenants[0] | Add-Member -NotePropertyName secretExpires -NotePropertyValue ((Get-Date).AddDays(200).ToString('yyyy-MM-dd'))
        $i = Get-HUSecretInfo 'T1'
        $i.Source | Should -Be 'manuell'
        $i.Days | Should -BeGreaterThan 190
    }
    It 'unbekannt ohne Daten' {
        (Get-HUSecretInfo 'T1').Level | Should -Be 'Unknown'
    }
}

Describe 'Snippets: Speicher' {
    BeforeEach {
        $script:SnippetsPath = Join-Path ([System.IO.Path]::GetTempPath()) ("hu-snip-$([guid]::NewGuid().ToString('N')).json")
    }
    AfterEach { Remove-Item "$script:SnippetsPath*" -Force -ErrorAction SilentlyContinue }

    It 'liest alte Dateien ohne Beschreibung' {
        '{ "snippets": [ { "name": "A", "code": "1", "created": "2026-01-02 10:00:00" } ] }' | Set-Content $script:SnippetsPath -Encoding UTF8
        $s = @(Get-HUSnippets)
        $s.Count | Should -Be 1
        $s[0].description | Should -Be ''
        $s[0].modified | Should -Be '2026-01-02 10:00:00'
    }
    It 'anlegen, aendern, umbenennen, Sicherung' {
        Set-HUSnippet -Name 'Eins' -Code 'Get-Date' -Description 'Datum' | Should -BeTrue
        Set-HUSnippet -Name 'Zwei' -Code '1+1' | Should -BeTrue
        @(Get-HUSnippets).Count | Should -Be 2
        Set-HUSnippet -Name 'Eins' -Code 'Get-Date -Format s' | Should -BeTrue
        $e = @(Get-HUSnippets | Where-Object name -eq 'Eins')[0]
        $e.code | Should -Be 'Get-Date -Format s'
        $e.description | Should -Be 'Datum'
        Set-HUSnippet -Name 'Eins neu' -Code $e.code -OldName 'Eins' | Should -BeTrue
        @(Get-HUSnippets).name | Should -Contain 'Eins neu'
        @(Get-HUSnippets).name | Should -Not -Contain 'Eins'
        Test-Path "$($script:SnippetsPath).bak" | Should -BeTrue
    }
    It 'ein einzelnes Snippet bleibt ein JSON-Array' {
        Set-HUSnippet -Name 'Solo' -Code 'x' | Should -BeTrue
        (Get-Content $script:SnippetsPath -Raw) | Should -Match '"snippets":\s*\['
    }
    It 'Favoriten: Standard aus, umschalten, in der Auswahl oben' {
        Set-HUSnippet -Name 'A' -Code '1' | Should -BeTrue
        Set-HUSnippet -Name 'B' -Code '2' | Should -BeTrue
        Set-HUSnippet -Name 'C' -Code '3' | Should -BeTrue
        @(Get-HUSnippets | Where-Object favorite).Count | Should -Be 0
        Switch-HUSnippetFavorite 'C' | Should -BeTrue
        $items = @(Get-HUSnippetComboItems (Get-HUSnippets))
        $items[0].Name | Should -Be 'C'
        $items[0].Fav | Should -BeTrue
        $items[1].Name | Should -Be 'A'
        Set-HUSnippet -Name 'C' -Code '33' | Should -BeTrue
        (Get-HUSnippet 'C').favorite | Should -BeTrue
        Switch-HUSnippetFavorite 'C' | Should -BeFalse
    }
    It 'Umlaute bleiben erhalten' {
        Set-HUSnippet -Name 'Geräte prüfen' -Code '"Größe"' -Description 'für Schüler' | Should -BeTrue
        $e = @(Get-HUSnippets)[0]
        $e.name | Should -Be 'Geräte prüfen'
        $e.description | Should -Be 'für Schüler'
    }
}

Describe 'Einstellungen' {
    It 'ergaenzt fehlende Abschnitte' {
        $s = Initialize-HUSettingsDefaults ([pscustomobject]@{ tenants = @() })
        $s.ui.startTab | Should -Be 'QuickScript'
        $s.ui.secretWarnDays | Should -Be 30
        $s.credentials.credentialNamePrefix | Should -Be 'HU-'
        $s.logging.logLevel | Should -Be 'Info'
    }
    It 'behaelt vorhandene Werte' {
        $s = Initialize-HUSettingsDefaults ([pscustomobject]@{ tenants = @(); ui = [pscustomobject]@{ startTab = 'Extensions' } })
        $s.ui.startTab | Should -Be 'Extensions'
    }
    It 'GUID-Pruefung' {
        Test-HUGuid '5c0ffee0-1234-4abc-8def-0123456789ab' | Should -BeTrue
        Test-HUGuid '<TENANT-ID>' | Should -BeFalse
    }
}

Describe 'Fensterzustand' {
    It 'Verhaeltnis zweier Hoehen' {
        Get-HURatio 300 100 | Should -Be 0.75
        Get-HURatio 0 0 | Should -Be 0
    }
}

Describe 'Update-Bibliothek' {
    It 'Pruefsummen-Datei lesen' {
        $m = ConvertFrom-HMManifest ("{0}  Main.ps1`n{1}  Core/HU.Auth.psm1`n" -f ('a' * 64), ('B' * 64))
        $m['Main.ps1'] | Should -Be ('a' * 64)
        $m['Core/HU.Auth.psm1'] | Should -Be ('b' * 64)
    }
    It 'Kanal Stabil ignoriert Vorab-Releases' {
        $rel = @(
            [pscustomobject]@{ Version = [version]'2.0.1'; Prerelease = $true; ManifestUrl = 'x'; SignatureUrl = 'y' }
            [pscustomobject]@{ Version = [version]'2.0.0'; Prerelease = $false; ManifestUrl = 'x'; SignatureUrl = 'y' }
        )
        (Select-HMRelease $rel 'Stable').Version | Should -Be ([version]'2.0.0')
        (Select-HMRelease $rel 'Test').Version | Should -Be ([version]'2.0.1')
    }
    It 'offizielle Quelle: Signaturpflicht' {
        $cfg = Get-HMUpdateConfig (Join-Path ([System.IO.Path]::GetTempPath()) 'gibt-es-nicht')
        $cfg.Repo | Should -Be 'HU-MultiTenant'
        $cfg.RequireSignature | Should -BeTrue
    }
    Context 'Signieren: Warten auf das neue Release' {
        BeforeAll {
            $script:BsNow = [datetime]::Parse('2026-10-28T16:38:00Z', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]'AdjustToUniversal, AssumeUniversal')
            $script:BsCommit = [pscustomobject]@{ sha = 'abc123'; commit = [pscustomobject]@{ committer = [pscustomobject]@{ date = '2026-10-28T16:34:21Z' } } }
        }
        It 'Merge vor wenigen Minuten, noch kein Release -> Building' {
            $st = ConvertTo-HMMainBuildState $script:BsCommit @() $script:BsNow
            $st.AgeMin | Should -Be 3
            $st.Tag | Should -BeNullOrEmpty
            Get-HMBuildWaitState $st | Should -Be 'Building'
        }
        It 'Release da, Pruefsumme fehlt noch -> Building' {
            $rel = @([pscustomobject]@{ target_commitish = 'abc123'; tag_name = 'v9.9.9'; assets = @() })
            Get-HMBuildWaitState (ConvertTo-HMMainBuildState $script:BsCommit $rel $script:BsNow) | Should -Be 'Building'
        }
        It 'Release mit Pruefsumme -> Ready' {
            $rel = @([pscustomobject]@{ target_commitish = 'abc123'; tag_name = 'v9.9.9'; assets = @([pscustomobject]@{ name = $script:HMManifestName }) })
            $st = ConvertTo-HMMainBuildState $script:BsCommit $rel $script:BsNow
            $st.Tag | Should -Be 'v9.9.9'
            Get-HMBuildWaitState $st | Should -Be 'Ready'
        }
        It 'alter Commit ohne Release (Version nicht erhoeht) -> None' {
            Get-HMBuildWaitState (ConvertTo-HMMainBuildState $script:BsCommit @() $script:BsNow.AddMinutes(40)) | Should -Be 'None'
        }
        It 'Datum als DateTime (PowerShell 7) wird genauso gelesen' {
            $c = [pscustomobject]@{ sha = 'abc123'; commit = [pscustomobject]@{ committer = [pscustomobject]@{ date = $script:BsNow.AddMinutes(-5) } } }
            (ConvertTo-HMMainBuildState $c @() $script:BsNow).AgeMin | Should -Be 5
        }
    }
    It 'Update: jeder Web-Aufruf hat ein Zeitlimit (ohne -TimeoutSec haengt Pull unter 5.1 ewig)' {
        $ohne = @()
        foreach ($rel in @('Pull.ps1', 'Functions\Core-Update.ps1')) {
            $tok = $null; $err = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:AppRoot $rel), [ref]$tok, [ref]$err)
            $calls = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in @('Invoke-WebRequest', 'Invoke-RestMethod', 'iwr', 'irm') }, $true)
            foreach ($c in $calls) {
                $el = @($c.CommandElements)
                $ix = -1
                for ($k = 0; $k -lt $el.Count; $k++) { if ($el[$k] -is [System.Management.Automation.Language.CommandParameterAst] -and $el[$k].ParameterName -eq 'TimeoutSec') { $ix = $k } }
                # fehlt oder 0 (= unendlich) -> melden
                $wert = $(if ($ix -ge 0 -and $ix + 1 -lt $el.Count) { "$($el[$ix + 1].Extent.Text)" } else { '' })
                if ($ix -lt 0 -or $wert -eq '0') { $ohne += '{0}:{1}' -f $rel, $c.Extent.StartLineNumber }
            }
        }
        $ohne -join ', ' | Should -BeNullOrEmpty
    }
}

Describe 'Alle Releases signieren und freigeben (2.6.23)' {
    BeforeAll {
        function New-R([string]$Tag, [bool]$Pre, [bool]$Man, [bool]$Sig) {
            [pscustomobject]@{ Version = [version]($Tag.TrimStart('v')); Tag = $Tag; Prerelease = $Pre; ManifestUrl = $(if ($Man) { 'm' } else { '' }); SignatureUrl = $(if ($Sig) { 's' } else { '' }) }
        }
        $script:Job = [pscustomobject]@{ Owner = 'o'; Repo = 'r'; Token = 't'; Sign = @('v1.0.5'); Publish = 'v1.0.5' }
    }
    Context 'Was offen ist (Get-HMReleasePlan)' {
        It 'neues Vorab-Release ohne Signatur: signieren und freigeben' {
            $p = Get-HMReleasePlan @((New-R 'v1.0.5' $true $true $false), (New-R 'v1.0.4' $false $true $true))
            $p.ToSign | Should -Be @('v1.0.5')
            $p.Publish | Should -Be 'v1.0.5'
            $p.Stable | Should -Be 'v1.0.4'
        }
        It 'schon signiertes Vorab-Release: nur freigeben; mehrere: das neueste' {
            $p = Get-HMReleasePlan @((New-R 'v1.0.3' $true $true $true), (New-R 'v1.0.4' $true $true $true), (New-R 'v1.0.2' $false $true $true))
            @($p.ToSign).Count | Should -Be 0
            $p.Publish | Should -Be 'v1.0.4'
        }
        It 'alles freigegeben: nichts offen; Release ohne Pruefsummen-Datei wird gemeldet, nicht freigegeben' {
            $p = Get-HMReleasePlan @((New-R 'v1.0.4' $false $true $true), (New-R 'v1.0.3' $true $true $true))
            @($p.ToSign).Count | Should -Be 0
            $p.Publish | Should -Be ''
            $q = Get-HMReleasePlan @((New-R 'v1.0.5' $true $false $false), (New-R 'v1.0.4' $false $true $true))
            $q.Publish | Should -Be ''
            $q.NoManifest | Should -Be @('v1.0.5')
        }
        It 'ohne freigegebenes Release: neuestes Vorab-Release ist der Kandidat' {
            (Get-HMReleasePlan @((New-R 'v0.1.0' $true $true $false))).Publish | Should -Be 'v0.1.0'
            (Get-HMReleasePlan @()).Publish | Should -Be ''
        }
    }
    Context 'Ein Auftrag (Invoke-HMReleaseJob)' {
        It 'signieren klappt: danach wird freigegeben' {
            Mock Invoke-HMReleaseSigning { @([pscustomobject]@{ Tag = 'v1.0.5'; Ok = $true; Text = 'signiert' }) }
            Mock Publish-HMRelease { }
            $r = Invoke-HMReleaseJob $script:Job 'x' -RetrySec 0
            $r.Ok | Should -BeTrue
            $r.Published | Should -Be 'v1.0.5'
            $r.Text | Should -Be 'v1.0.5 signiert, v1.0.5 freigegeben'
            Should -Invoke Publish-HMRelease -Times 1 -Exactly
        }
        It 'signieren scheitert: keine Freigabe, Schreibrecht-Fehler wird erkannt' {
            Mock Invoke-HMReleaseSigning { @([pscustomobject]@{ Tag = 'v1.0.5'; Ok = $false; Text = 'kein Schreibrecht (HTTP 403) - Token pruefen' }) }
            Mock Publish-HMRelease { }
            $r = Invoke-HMReleaseJob $script:Job 'x' -RetrySec 0
            $r.Ok | Should -BeFalse
            $r.Auth | Should -BeTrue
            $r.Published | Should -Be ''
            $r.Text | Should -Match 'nicht freigegeben, weil das Signieren nicht ging'
            Should -Invoke Publish-HMRelease -Times 0 -Exactly
        }
        It 'Signatur bei GitHub noch nicht sichtbar: Freigabe wird wiederholt' {
            Mock Invoke-HMReleaseSigning { @([pscustomobject]@{ Tag = 'v1.0.5'; Ok = $true; Text = 'signiert' }) }
            $script:PubTry = 0
            Mock Publish-HMRelease { $script:PubTry++; if ($script:PubTry -lt 2) { throw "v1.0.5 ist nicht signiert - zuerst 'Release signieren'" } }
            (Invoke-HMReleaseJob $script:Job 'x' -RetrySec 0).Published | Should -Be 'v1.0.5'
            Should -Invoke Publish-HMRelease -Times 2 -Exactly
        }
        It 'nur signieren (ohne Freigabe) und nur freigeben (nichts zu signieren)' {
            Mock Invoke-HMReleaseSigning { @([pscustomobject]@{ Tag = 'v1.0.5'; Ok = $true; Text = 'signiert' }) }
            Mock Publish-HMRelease { }
            $a = Invoke-HMReleaseJob ([pscustomobject]@{ Owner = 'o'; Repo = 'r'; Token = 't'; Sign = @('v1.0.5'); Publish = '' }) 'x'
            $a.Published | Should -Be ''
            Should -Invoke Publish-HMRelease -Times 0 -Exactly
            $b = Invoke-HMReleaseJob ([pscustomobject]@{ Owner = 'o'; Repo = 'r'; Token = 't'; Sign = @(); Publish = 'v1.0.4' }) 'x'
            $b.Published | Should -Be 'v1.0.4'
            Should -Invoke Invoke-HMReleaseSigning -Times 1 -Exactly
        }
        It 'leere Signierliste ($null oder leerer Text): nie ohne Tags signieren (das wuerde alles Unsignierte signieren)' {
            Mock Invoke-HMReleaseSigning { @() }
            Mock Publish-HMRelease { }
            [void](Invoke-HMReleaseJob ([pscustomobject]@{ Owner = 'o'; Repo = 'r'; Token = 't'; Sign = $null; Publish = '' }) 'x')
            [void](Invoke-HMReleaseJob ([pscustomobject]@{ Owner = 'o'; Repo = 'r'; Token = 't'; Sign = @(''); Publish = '' }) 'x')
            Should -Invoke Invoke-HMReleaseSigning -Times 0 -Exactly
        }
        It 'Signieren wirft: keine Freigabe; Freigabe mit HTTP 403: Schreibrecht fehlt; Rueckgabe traegt Besitzer/Name' {
            Mock Invoke-HMReleaseSigning { throw 'Zertifikat fehlt' }
            Mock Publish-HMRelease { }
            $a = Invoke-HMReleaseJob $script:Job 'x' -RetrySec 0
            $a.Ok | Should -BeFalse
            $a.Key | Should -Be 'o/r'
            Should -Invoke Publish-HMRelease -Times 0 -Exactly
            Mock Publish-HMRelease { $ex = [Exception]::new('verboten'); Add-Member -InputObject $ex NoteProperty Response ([pscustomobject]@{ StatusCode = 403 }); throw $ex }
            $b = Invoke-HMReleaseJob ([pscustomobject]@{ Owner = 'o'; Repo = 'r'; Token = 't'; Sign = @(); Publish = 'v1.0.4' }) 'x' -RetrySec 0
            $b.Ok | Should -BeFalse
            $b.Auth | Should -BeTrue
            $b.Published | Should -Be ''
            $b.Text | Should -Match 'v1.0.4 nicht freigegeben'
        }
    }
    It 'StrictMode: die Sperren der Release-Ablaeufe sind in Main.ps1 vorbelegt' {
        $main = [IO.File]::ReadAllText((Join-Path $script:AppRoot 'Main.ps1'), [Text.Encoding]::UTF8)
        $up = [IO.File]::ReadAllText((Join-Path $script:AppRoot 'Functions\UI-Update.ps1'), [Text.Encoding]::UTF8)
        foreach ($v in @([regex]::Matches($up, 'if \(\$script:(\w+Ctx)\)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)) {
            $main | Should -Match ('\$script:' + $v + ' = \$null') -Because $v
        }
        $main | Should -Match '\$script:AllCtx = \$null'
    }
    It 'Menue: Eintrag nur fuer Herausgeber, Rueckfragen mit Warnung, nach Modul-Freigabe Modulpruefung' {
        $up = [IO.File]::ReadAllText((Join-Path $script:AppRoot 'Functions\UI-Update.ps1'), [Text.Encoding]::UTF8)
        $up | Should -Match "\`$miAll = & \`$add 'Alle Releases signieren und freigeben \(Herausgeber\) \.\.\.' \{ Start-HUReleaseAll \}"
        $up | Should -Match '\$script:UpdMenuSign = @\(\$sep, \$miAll,'
        $fn = [regex]::Match($up, '(?s)function Start-HUReleaseAll \{.*?\n\}').Value
        $fn | Should -Match 'if \(\$script:AllCtx\)'
        $fn | Should -Match 'Invoke-HMReleaseJob \$j \$tp'
        $fn | Should -Match 'if \(\$addonPub\) \{ try \{ Start-HUAddonUpdate -Loud \}'
        @([regex]::Matches($fn, 'Confirm-HU ')).Count | Should -Be 2
        @([regex]::Matches($fn, 'Confirm-HU -Warning')).Count | Should -Be 2
    }
}

Describe 'Snippet-Parameter' {
    It 'liest @param-Zeilen (Format wie .PARAM)' {
        $code = "# @param DryRun|bool|Nur anzeigen|true`n# @param Tage|int|Tage|30`n# @param Modus|choice|Modus|B|A;B;C`n# @param Name`n# @param 1kaputt|int`nWrite-Host x"
        $p = @(Get-HUQSParams $code)
        $p.Count | Should -Be 4
        $p[0].Type | Should -Be 'bool'
        $p[2].Choices | Should -Be @('A', 'B', 'C')
        $p[3].Type | Should -Be 'string'
        $p[3].Label | Should -Be 'Name'
    }
    It 'Werte typisieren' {
        $b = [pscustomobject]@{ Name = 'X'; Type = 'bool'; Label = 'X' }
        ConvertTo-HUQSParamValue $b 'true' | Should -BeTrue
        ConvertTo-HUQSParamValue $b 'nein' | Should -BeFalse
        $i = [pscustomobject]@{ Name = 'T'; Type = 'int'; Label = 'Tage' }
        ConvertTo-HUQSParamValue $i ' 42 ' | Should -Be 42
        { ConvertTo-HUQSParamValue $i 'abc' } | Should -Throw
    }
    It 'erkennt echten Lauf (DryRun aus)' {
        $p = @(Get-HUQSParams "# @param DryRun|bool|x|true")
        Test-HUQSLiveRun $p @{ DryRun = $true } | Should -BeFalse
        Test-HUQSLiveRun $p @{ DryRun = $false } | Should -BeTrue
        Test-HUQSLiveRun @(Get-HUQSParams "# @param Export|bool|x|true") @{ Export = $false } | Should -BeFalse
    }
}

Describe 'Apps: Kategorien (Set-HUAppCategories)' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It 'setzt nur vorhandene, fuegt hinzu und entfernt ueberzaehlige' {
        InModuleScope HU.Intune {
            $script:calls = New-Object System.Collections.Generic.List[string]
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -like '*/mobileAppCategories') { return @([pscustomobject]@{ id = 'c1'; displayName = 'Schule' }, [pscustomobject]@{ id = 'c2'; displayName = 'Alt' }) }
                return @([pscustomobject]@{ id = 'c2' })
            }
            Mock Invoke-HUIntuneGraph { $script:calls.Add("$Method $Endpoint") }
            $r = Set-HUAppCategories -TenantKey 't' -Settings ([pscustomobject]@{}) -AppId 'a1' -Names @('Schule', 'Gibtsnicht', 'Schule')
            $r | Should -Match 'nicht vorhanden: Gibtsnicht'
            $script:calls | Should -Not -Contain 'POST /deviceAppManagement/mobileAppCategories'
            $script:calls | Should -Contain 'POST /deviceAppManagement/mobileApps/a1/categories/$ref'
            $script:calls | Should -Contain 'DELETE /deviceAppManagement/mobileApps/a1/categories/c2/$ref'
        }
    }
    It 'keine passende Kategorie -> nichts entfernen' {
        InModuleScope HU.Intune {
            Mock Get-HUIntuneGraphAll { return @([pscustomobject]@{ id = 'c1'; displayName = 'Schule' }) }
            Mock Invoke-HUIntuneGraph { throw 'darf nicht aufgerufen werden' }
            Set-HUAppCategories -TenantKey 't' -Settings ([pscustomobject]@{}) -AppId 'a1' -Names @('Gibtsnicht') | Should -Match 'nichts geaendert'
        }
    }
    It 'leere Liste aendert nichts' {
        InModuleScope HU.Intune {
            Mock Invoke-HUIntuneGraph { throw 'darf nicht aufgerufen werden' }
            Mock Get-HUIntuneGraphAll { throw 'darf nicht aufgerufen werden' }
            Set-HUAppCategories -TenantKey 't' -Settings ([pscustomobject]@{}) -AppId 'a1' -Names @(' ', '') | Should -Be ''
        }
    }
}

Describe 'Analyse: Zuweisungen' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It 'Gruppe, verschachtelt, Alle Geraete, Ausschluss' {
        $t = @{ Groups = @{ 'g1' = 'Schueler'; 'p1' = 'Alle Schueler (ueber Schueler)' }; AllDevices = $true; AllUsers = $false }
        $a = @([pscustomobject]@{ intent = 'required'; target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'p1' } })
        $m = Test-HUAssignmentMatch $a $t
        $m.Via | Should -Be @('Alle Schueler (ueber Schueler)'); $m.Intent | Should -Be @('required'); $m.Excluded.Count | Should -Be 0
        $m2 = Test-HUAssignmentMatch @([pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget' } }, [pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.exclusionGroupAssignmentTarget'; groupId = 'g1' } }) $t
        $m2.Via | Should -Be @('Alle Geraete'); $m2.Excluded | Should -Be @('Schueler')
        Test-HUAssignmentMatch @([pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.allLicensedUsersAssignmentTarget' } }) $t | Should -BeNullOrEmpty
        Test-HUAssignmentMatch @([pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'zz' } }) $t | Should -BeNullOrEmpty
    }
    It 'Bericht: Zeilen je Objektart, Fehler einer Art bricht nicht ab' {
        if (-not (Get-Command Write-HULog -ErrorAction SilentlyContinue)) { function global:Write-HULog { param($Message, $Level, $Tenant) } }
        InModuleScope HU.Intune {
            Mock Resolve-HUAssignmentTarget { @{ Label = 'Schueler'; Groups = @{ 'g1' = 'Schueler' }; AllDevices = $true; AllUsers = $true; Note = '' } }
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -like '/deviceAppManagement/mobileApps*') { return @([pscustomobject]@{ displayName = '7-Zip'; assignments = @([pscustomobject]@{ intent = 'required'; target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'g1' } }) }) }
                if ($Endpoint -like '*configurationPolicies*') { return @([pscustomobject]@{ name = 'Edge'; assignments = @([pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget' } }) }) }
                if ($Endpoint -like '*deviceHealthScripts*') { throw '403' }
                return @()
            }
            $r = @(Get-HUAssignmentReport -TenantKey 't' -Settings ([pscustomobject]@{}) -Kind group -Name 'Schueler')
            $r.Count | Should -Be 2
            ($r | Where-Object Typ -eq 'App').Absicht | Should -Be 'Erforderlich'
            ($r | Where-Object Typ -eq 'Einstellungskatalog').Ueber | Should -Be 'Alle Geraete'
        }
    }
    It 'Treiber- und Qualitaets-Updates: Zuweisungen je Objekt nachgeladen' {
        if (-not (Get-Command Write-HULog -ErrorAction SilentlyContinue)) { function global:Write-HULog { param($Message, $Level, $Tenant) } }
        InModuleScope HU.Intune {
            Mock Resolve-HUAssignmentTarget { @{ Label = 'Schueler'; Groups = @{ 'g1' = 'Schueler' }; AllDevices = $false; AllUsers = $false; Note = '' } }
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -eq '/deviceManagement/windowsDriverUpdateProfiles') { return @([pscustomobject]@{ id = 'd1'; displayName = 'Treiber Auto' }) }
                if ($Endpoint -eq '/deviceManagement/windowsDriverUpdateProfiles/d1/assignments') { return @([pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'g1' } }) }
                if ($Endpoint -eq '/deviceManagement/windowsQualityUpdatePolicies') { return @([pscustomobject]@{ id = 'q1'; displayName = 'Hotpatch' }) }
                if ($Endpoint -eq '/deviceManagement/windowsQualityUpdatePolicies/q1/assignments') { throw '403' }
                return @()
            }
            $r = @(Get-HUAssignmentReport -TenantKey 't' -Settings ([pscustomobject]@{}) -Kind group -Name 'Schueler')
            $r.Count | Should -Be 1
            $r[0].Typ | Should -Be 'Treiber-Update'
            $r[0].Name | Should -Be 'Treiber Auto'
        }
    }
    It 'Benutzer ohne Domain: UPN-Anfang, mit Intune-Geraeten und deren Gruppen' {
        InModuleScope HU.Intune {
            Mock Invoke-HUIntuneGraph {
                if ($Endpoint -like '/users?*startswith*') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'u1'; displayName = 'Max'; userPrincipalName = 'max@schule.at' }) } }
                if ($Endpoint -like '/devices?*') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'd1' }) } }
                throw "unerwartet: $Endpoint"
            }
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -like '/users/u1/transitiveMemberOf*') { return @([pscustomobject]@{ id = 'gu'; displayName = '3A' }) }
                if ($Endpoint -like '/deviceManagement/managedDevices*') { return @([pscustomobject]@{ id = 'm1'; deviceName = 'NB01'; azureADDeviceId = 'aad1' }) }
                if ($Endpoint -like '/devices/d1/transitiveMemberOf*') { return @([pscustomobject]@{ id = 'gd'; displayName = 'MDM-Notebooks' }) }
                return @()
            }
            $t = Resolve-HUAssignmentTarget -TenantKey 't' -Settings ([pscustomobject]@{}) -Kind user -Name 'max'
            $t.Label | Should -Match '^max@schule\.at'
            $t.Groups['gu'] | Should -Match '3A'
            $t.Groups['gd'] | Should -Match 'MDM-Notebooks.*NB01'
            $t.AllDevices | Should -BeTrue
            $t.AllUsers | Should -BeTrue
        }
    }
}

Describe 'Quelltext-Fallen' {
    It '[char] nur bis 0xFFFF (Emoji ueber [char]::ConvertFromUtf32) - sonst bricht der Start ab' {
        $bad = @()
        foreach ($f in @(Get-ChildItem (Join-Path $script:AppRoot 'Functions'), (Join-Path $script:AppRoot 'Core') -Include *.ps1, *.psm1 -Recurse -File)) {
            $n = 0
            foreach ($ln in Get-Content -LiteralPath $f.FullName -Encoding UTF8) { $n++; if ($ln -match '\[char\]0x[0-9A-Fa-f]{5,}') { $bad += "$($f.Name):$n" } }
        }
        $bad | Should -BeNullOrEmpty
    }
    # PowerShell 7: gleiche Ergebnisse wie 5.1 - JSON nie mit der Standardtiefe 2 (schneidet still ab), kein System.Web
    It 'Extensions mit Excel-Export laden ImportExcel selbst (Initialize-HUExcel) - unter PS 7 ist es sonst nicht geladen' {
        $bad = foreach ($f in @(Get-ChildItem (Join-Path $script:AppRoot 'Extensions') -Filter *.ps1 -Recurse -File)) {
            $t = [IO.File]::ReadAllText($f.FullName)
            if ($t -match 'Export-Excel' -and $t -notmatch 'Initialize-HUExcel') { $f.Name }
        }
        @($bad) | Should -BeNullOrEmpty
    }
    # $x = if (@($P).Count) { @($P) } else { ... }: ohne Aufrufwert ist [string[]]$P = $null, @($null).Count = 1 und die
    # Zuweisung entpackt @($null) zu $null -> der Standardweg wird nie genommen (Autopilot "Laden" meldete "keinen Tenant markiert")
    It 'Array-Parameter mit Standardweg haben einen leeren Standardwert' {
        $bad = @()
        $files = @(Get-ChildItem (Join-Path $script:AppRoot 'Functions'), (Join-Path $script:AppRoot 'Core'), (Join-Path $script:AppRoot 'Modules') -Include *.ps1, *.psm1 -Recurse -File)
        foreach ($f in $files) {
            $t = [IO.File]::ReadAllText($f.FullName)
            foreach ($m in [regex]::Matches($t, 'if \(@\(\$(\w+)\)\.Count\) \{ @\(\$\1\) \}')) {
                $nm = $m.Groups[1].Value
                # Kopf der umgebenden Funktion (letztes 'function' davor)
                $fi = $t.LastIndexOf('function ', $m.Index); if ($fi -lt 0) { continue }
                $kopf = $t.Substring($fi, [Math]::Min(400, $m.Index - $fi)).Split("`n")[0]
                if ($kopf -match ('\[string\[\]\]\$' + $nm + '\s*[,)]')) { $bad += "$($f.Name): `$$nm ohne = @()" }
            }
        }
        $bad | Should -BeNullOrEmpty
    }
    It 'PS 7: ConvertTo-Json immer mit -Depth, kein System.Web' {
        $bad = @()
        $files = @(Get-ChildItem (Join-Path $script:AppRoot 'Functions'), (Join-Path $script:AppRoot 'Core') -Include *.ps1, *.psm1 -Recurse -File) + @(Get-Item (Join-Path $script:AppRoot 'Main.ps1'), (Join-Path $script:AppRoot 'Pull.ps1'))
        foreach ($f in $files) {
            $n = 0
            foreach ($ln in Get-Content -LiteralPath $f.FullName -Encoding UTF8) {
                $n++
                if ($ln -match '^\s*#') { continue }
                if ($ln -match 'ConvertTo-Json(?!\w)' -and $ln -notmatch '-Depth' -and $ln -notmatch 'erzeugt den Body') { $bad += "$($f.Name):$n (ConvertTo-Json ohne -Depth)" }
                if ($ln -match 'System\.Web\b') { $bad += "$($f.Name):$n (System.Web)" }
            }
        }
        $bad | Should -BeNullOrEmpty
    }
}

Describe 'Release-Texte' {
    It 'keine @-Erwaehnungen ausserhalb von Code (GitHub macht daraus Benutzer-Erwaehnungen/Contributors)' {
        $bad = @()
        foreach ($f in 'CHANGELOG.md', 'README.md') {
            $n = 0
            foreach ($ln in Get-Content -LiteralPath (Join-Path $script:AppRoot $f) -Encoding UTF8) {
                $n++
                $plain = [regex]::Replace($ln, '`[^`]*`', '')
                if ($plain -match '(?<![\w.])@[A-Za-z0-9][A-Za-z0-9-]*') { $bad += "${f}:$n $($Matches[0])" }
            }
        }
        $bad | Should -BeNullOrEmpty
    }
}

Describe 'Wartung: @param-Felder' {
    It 'Wert setzen und wieder lesen (Sonderzeichen, Zahl, Ja/Nein)' {
        $code = "# @param Pw|string|Passwort|`n# @param Max|int|Max|3`n# @param On|bool|An|true`nexit 0"
        $c = Set-HURemParamValues $code @{ Pw = "a'b’c # d" } -FillDefaults
        $v = Get-HURemParamValues $c
        $v.Pw | Should -BeExactly "a'b’c # d"
        $v.Max | Should -Be 3
        $v.On | Should -BeTrue
        $e = $null; [void][System.Management.Automation.Language.Parser]::ParseInput($c, [ref]$null, [ref]$e); @($e).Count | Should -Be 0
    }
    It 'vorhandene Wertzeile wird ersetzt, nicht verdoppelt' {
        $c = Set-HURemParamValues "# @param X|string|X|`n`$X = 'alt'  # @value`nexit 0" @{ X = 'neu' }
        ([regex]::Matches($c, '@value')).Count | Should -Be 1
        (Get-HURemParamValues $c).X | Should -Be 'neu'
    }
    It 'mehrzeiliger Text und ungueltige Zahl werden abgelehnt' {
        { Set-HURemParamValues "# @param X|string|X|" @{ X = "a`nb" } } | Should -Throw
        { Set-HURemParamValues "# @param N|int|N|" @{ N = 'abc' } } | Should -Throw
    }
    It 'Pruefung: Verwendung vor dem Feld, param()-Block, Funktion' {
        @(Test-HURemParams "Write-Output `$X`n# @param X|string|X|`n`$X = 'a'  # @value" | Where-Object Stufe -eq 'Fehler').Count | Should -Be 1
        @(Test-HURemParams "param(`$a)`n# @param X|string|X|`n`$X = 'a'  # @value" | Where-Object Stufe -eq 'Fehler').Count | Should -BeGreaterThan 0
        @(Test-HURemParams "function F {`n# @param X|string|X|`n`$X = 'a'  # @value`n}" | Where-Object Stufe -eq 'Fehler').Count | Should -Be 1
        @(Test-HURemParams "# @param X|string|X|`n`$X = 'a'  # @value`nWrite-Output `$X").Count | Should -Be 0
    }
    It 'Zuweisungen am Anfang werden zu Feldern' {
        $code = "`$Name = 'AdminKonto'`n`$N = 5`n`$B = `$true`n`$D = Get-Date`n`$Spaet = 'x'"
        @(Get-HURemParamCandidates $code | ForEach-Object Name) | Should -Be @('Name', 'N', 'B')
        $c = Convert-HURemAssignToParam $code @('Name', 'N', 'B')
        $v = Get-HURemParamValues $c
        $v.Name | Should -Be 'AdminKonto'; $v.N | Should -Be 5; $v.B | Should -BeTrue
        @(Get-HUQSParams $c).Count | Should -Be 3
        @(Test-HURemParams $c).Count | Should -Be 0
    }
}

Describe 'Tabelle' {
    It 'nur echte Objekte' {
        Test-HUQSTableObject 'text' | Should -BeFalse
        Test-HUQSTableObject 5 | Should -BeFalse
        Test-HUQSTableObject (Get-Date) | Should -BeFalse
        Test-HUQSTableObject ([pscustomobject]@{ a = 1 }) | Should -BeTrue
        Test-HUQSTableObject @{ a = 1 } | Should -BeTrue
    }
    It 'Spalten vereinigen, Listen verbinden, @odata weglassen' {
        $r = ConvertTo-HUQSRows @([pscustomobject]@{ A = 1; L = @('x', 'y'); '@odata.type' = 't' }, [pscustomobject]@{ B = 'z' })
        $r.Columns | Should -Be @('A', 'L', 'B')
        $r.Rows[0].L | Should -Be 'x, y'
        $r.Rows[1].A | Should -Be ''
        $r.Rows[1].B | Should -Be 'z'
    }
}

Describe 'Snippet-Kategorien' {
    BeforeEach { $script:SnippetsPath = Join-Path ([System.IO.Path]::GetTempPath()) ("hu-snip-$([guid]::NewGuid().ToString('N')).json") }
    AfterEach { Remove-Item "$script:SnippetsPath*" -Force -ErrorAction SilentlyContinue }
    It 'Favoriten zuerst, dann Kategorien alphabetisch, ohne Kategorie zuletzt' {
        '{ "snippets": [ {"name":"u1","code":"1"}, {"name":"i1","code":"1","category":"Intune"}, {"name":"b1","code":"1","category":"Benutzer"}, {"name":"f1","code":"1","category":"Intune","favorite":true}, {"name":"i2","code":"1","category":"Intune"} ] }' | Set-Content $script:SnippetsPath -Encoding UTF8
        $items = @(Get-HUSnippetComboItems (Get-HUSnippets))
        ($items | ForEach-Object Name) -join ',' | Should -Be 'f1,b1,i1,i2,u1'
        $items[1].CatShort | Should -Be '[Benutzer]'
        Get-HUSnippetCategories (Get-HUSnippets) | Should -Be @('Benutzer', 'Intune')
    }
    It 'Beispiel-Snippets sind gueltig' {
        $ex = Join-Path $script:AppRoot 'Config\quick-snippets.example.json'
        $j = Get-Content $ex -Raw -Encoding UTF8 | ConvertFrom-Json
        @($j.snippets).Count | Should -BeGreaterThan 8
        foreach ($s in $j.snippets) {
            $t = $null; $e = $null
            [void][System.Management.Automation.Language.Parser]::ParseInput($s.code, [ref]$t, [ref]$e)
            "$($s.name): $($e.Count)" | Should -Be "$($s.name): 0"
            $s.description | Should -Not -BeNullOrEmpty
        }
    }
}

Describe 'Quick-Script-Laufzeit' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Graph.psm1') -Force -DisableNameChecking
        . (Join-Path $script:AppRoot 'Core\HU.QSRuntime.ps1')
    }
    It 'Get-HUToken merkt sich den Tenant, Update-HUQSToken holt ein aktuelles Token' {
        $global:Settings = [pscustomobject]@{ tenants = @() }
        $global:TenantKey = 'T1'
        $script:calls = 0
        Mock Get-GraphToken { $script:calls++; "tok-$TenantKey-$($script:calls)" }
        $t1 = Get-HUToken
        $t1 | Should -Be 'tok-T1-1'
        Update-HUQSToken $t1 | Should -Be 'tok-T1-2'
        Update-HUQSToken 'fremd' | Should -Be 'fremd'
        (Get-HUToken -Tenant 'T2') | Should -Be 'tok-T2-3'
    }
}

Describe 'Graph-Batch (Invoke-GraphBatchGet)' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Graph.psm1') -Force -DisableNameChecking
    }
    It 'teilt in Pakete zu 20 und liefert nur Status 200' {
        $script:calls = 0
        Mock -ModuleName HU.Graph Invoke-GraphRequest {
            $script:calls++
            [pscustomobject]@{ responses = @($Body.requests | ForEach-Object { [pscustomobject]@{ id = $_.id; status = $(if ($_.url -like '*x3') { 404 } else { 200 }); body = [pscustomobject]@{ url = $_.url } } }) }
        }
        $req = @{}; 1..45 | ForEach-Object { $req["k$_"] = "/u/x$_" }
        $r = Invoke-GraphBatchGet -Token 't' -Requests $req
        $script:calls | Should -Be 3
        $r.Count | Should -Be 44
        $r['k7'].url | Should -Be '/u/x7'
    }
    It 'wiederholt 429 nach Wartezeit' {
        $script:n = 0
        Mock -ModuleName HU.Graph Start-Sleep { }
        Mock -ModuleName HU.Graph Invoke-GraphRequest {
            $script:n++
            $st = if ($script:n -eq 1) { 429 } else { 200 }
            [pscustomobject]@{ responses = @($Body.requests | ForEach-Object { [pscustomobject]@{ id = $_.id; status = $st; headers = [pscustomobject]@{ 'Retry-After' = '1' }; body = 'ok' } }) }
        }
        $r = Invoke-GraphBatchGet -Token 't' -Requests @{ a = '/a'; b = '/b' }
        $script:n | Should -Be 2
        $r.Count | Should -Be 2
    }
}

Describe 'Intune: Apps und Wartung (HU.Intune)' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking
    }
    It 'MSI-Erkennung mit Mindestversion' {
        $r = ConvertTo-HUDetectionRule ([pscustomobject]@{ Type = 'msi'; ProductCode = '{11111111-2222-3333-4444-555555555555}'; Version = '1.2.3'; VersionCheck = $true })
        $r['@odata.type'] | Should -Be '#microsoft.graph.win32LobAppProductCodeRule'
        $r.productVersionOperator | Should -Be 'greaterThanOrEqual'
        $r.productVersion | Should -Be '1.2.3'
    }
    It 'Registry-Erkennung ohne Wert = vorhanden' {
        $r = ConvertTo-HUDetectionRule ([pscustomobject]@{ Type = 'registry'; KeyPath = 'HKEY_LOCAL_MACHINE\SOFTWARE\X'; ValueName = ''; Check32 = $true })
        $r.operationType | Should -Be 'exists'
        $r.check32BitOn64System | Should -BeTrue
    }
    It 'ungueltige Erkennung wird abgelehnt' {
        { ConvertTo-HUDetectionRule ([pscustomobject]@{ Type = 'msi'; ProductCode = 'abc' }) } | Should -Throw
        { ConvertTo-HUDetectionRule ([pscustomobject]@{ Type = 'file'; Path = 'C:\X' }) } | Should -Throw
    }
    It 'Win32-Payload: Pflichtfelder, Kontext, MSI-Info' {
        $def = [pscustomobject]@{ Name = 'Test'; Publisher = ''; Description = ''; Version = '1.0'; SetupFile = 'a.msi'; InstallCmd = 'msiexec /i "a.msi" /qn'; UninstallCmd = 'msiexec /x {11111111-2222-3333-4444-555555555555} /qn'
            RunAs = 'user'; Kind = 'msi'; UpgradeCode = ''; Detection = [pscustomobject]@{ Type = 'msi'; ProductCode = '{11111111-2222-3333-4444-555555555555}' } }
        $p = ConvertTo-HUWin32Payload $def 'a.intunewin'
        $p.fileName | Should -Be 'a.intunewin'
        $p.installExperience.runAsAccount | Should -Be 'user'
        $p.installExperience.deviceRestartBehavior | Should -Be 'suppress'
        $p.publisher | Should -Be '-'
        $p.msiInformation.productCode | Should -Be '{11111111-2222-3333-4444-555555555555}'
        @($p.rules).Count | Should -Be 1
        $def.UninstallCmd = ''
        { ConvertTo-HUWin32Payload $def } | Should -Throw
    }
    It 'Win32-App aktualisieren: PATCH ohne applicableArchitectures (Intune lehnt es ab, Einstellung bleibt)' {
        $def = [pscustomobject]@{ Name = 'Test'; Publisher = 'P'; Description = ''; Version = '1.0'; SetupFile = 'a.exe'; InstallCmd = 'a.exe /S'; UninstallCmd = 'u.exe /S'
            RunAs = 'system'; Kind = 'exe'; UpgradeCode = ''; Detection = [pscustomobject]@{ Type = 'file'; Path = 'C:\X'; FileName = 'a.exe' } }
        (ConvertTo-HUWin32Payload $def).applicableArchitectures | Should -Be 'x64' -Because 'Anlegen bleibt unveraendert'
        $script:Sent = $null
        Mock -ModuleName HU.Intune Invoke-HUIntuneGraph { $script:Sent = @{ M = $Method; B = $Body }; $null }
        Update-HUWin32App -TenantKey 't' -Settings ([pscustomobject]@{}) -AppId 'a1' -Def $def -IntuneWinName 'a.intunewin'
        $script:Sent.M | Should -Be 'PATCH'
        $script:Sent.B.ContainsKey('applicableArchitectures') | Should -BeFalse
        $script:Sent.B.ContainsKey('allowedArchitectures') | Should -BeFalse
        $script:Sent.B.displayVersion | Should -Be '1.0'
    }
    It 'Zeitplan taeglich / stuendlich / einmal' {
        $d = New-HURunSchedule @{ Type = 'daily'; Interval = 2; Time = '7:30' }
        $d['@odata.type'] | Should -Be '#microsoft.graph.deviceHealthScriptDailySchedule'
        $d.time | Should -Be '07:30:00.0000000'
        $d.interval | Should -Be 2
        (New-HURunSchedule @{ Type = 'hourly'; Interval = 50 }).interval | Should -Be 23
        (New-HURunSchedule @{ Type = 'once'; Time = '08:00'; Date = '2026-11-02' }).date | Should -Be '2026-11-02'
    }
    It 'Remediation-Payload: Base64 UTF-8 ohne BOM' {
        $p = ConvertTo-HURemediationPayload ([pscustomobject]@{ Name = 'X'; Description = ''; Detection = "Write-Output 'ä'; exit 0"; Remediation = ''; RunAs = 'system'; RunAs32 = $false })
        $bytes = [Convert]::FromBase64String($p.detectionScriptContent)
        $bytes[0] | Should -Not -Be 0xEF
        [Text.Encoding]::UTF8.GetString($bytes) | Should -Match 'ä'
        $p.runAsAccount | Should -Be 'system'
    }
    It 'Skriptpruefung findet typische Fehler' {
        $r = @(Test-HURemediationScript -Code "Write-Output 'x'`nRestart-Computer`nexit 0" -Kind detection)
        @($r | Where-Object { $_.Stufe -eq 'Fehler' }).Count | Should -Be 2
        $ok = @(Test-HURemediationScript -Code "if (1) { Write-Output 'p'; exit 1 }`nWrite-Output 'ok'; exit 0" -Kind detection)
        @($ok | Where-Object { $_.Stufe -in 'Fehler', 'Warnung' }).Count | Should -Be 0
        @(Test-HURemediationScript -Code 'Set-ItemProperty HKCU:\X -Name a -Value 1' -Kind remediation -RunAs system | Where-Object { $_.Stufe -eq 'Warnung' }).Count | Should -BeGreaterThan 0
    }
    It 'KI-Antwort wird aufgeteilt (Codebloecke und Ueberschriften)' {
        $t = "Hier:`n``````powershell`nexit 1`n```````n``````powershell`nexit 0`n``````"
        $s = Split-HUAiAnswer $t
        $s.Detection | Should -Be 'exit 1'
        $s.Remediation | Should -Be 'exit 0'
        $s2 = Split-HUAiAnswer "### Pruefskript`nA`n### Reparaturskript`nB"
        $s2.Detection | Should -Be 'A'
        $s2.Remediation | Should -Be 'B'
        (Get-HUAiPrompt -Task 'Test') | Should -Match '### Pruefskript'
    }
    It 'Sandbox-Ergebnis -> Erkennung und Deinstallation' {
        $msi = ConvertFrom-HUSandboxEntry ([pscustomobject]@{ Key = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{11111111-2222-3333-4444-555555555555}'; DisplayName = 'A'; DisplayVersion = '2.0'; UninstallString = 'MsiExec.exe /I{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = '' })
        $msi.Detection.Type | Should -Be 'msi'
        $msi.UninstallCmd | Should -Be 'msiexec /x {11111111-2222-3333-4444-555555555555} /qn /norestart'
        $reg = ConvertFrom-HUSandboxEntry ([pscustomobject]@{ Key = 'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Foo_is1'; DisplayName = 'Foo'; DisplayVersion = '1.5'; UninstallString = 'x'; QuietUninstallString = '"C:\Foo\unins000.exe" /SILENT' })
        $reg.Detection.Type | Should -Be 'registry'
        $reg.Detection.Check32 | Should -BeTrue
        $reg.Detection.KeyPath | Should -Not -Match 'WOW6432Node'
        $reg.UninstallCmd | Should -Match 'unins000'
        $best = Select-HUSandboxEntry -Entries @([pscustomobject]@{ DisplayName = 'Microsoft Visual C++ 2015 Redistributable'; UninstallString = 'x' }, [pscustomobject]@{ DisplayName = 'Foo Editor'; UninstallString = 'y' }) -AppName 'Foo Editor 3'
        $best.DisplayName | Should -Be 'Foo Editor'
    }
    It 'Store-ID erkennen' {
        Get-HUStoreIdFromText 'https://apps.microsoft.com/detail/9nksqgp7f2nh?hl=de-at' | Should -Be '9NKSQGP7F2NH'
        Get-HUStoreIdFromText 'XP89DCGQ3K6VLD' | Should -Be 'XP89DCGQ3K6VLD'
        Test-HUStoreId 'ABC' | Should -BeFalse
    }
    It 'Quellordner wird nur bei Aenderung neu kopiert' {
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ("hu-src-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path "$tmp\in" -Force | Out-Null
        Set-Content -LiteralPath "$tmp\in\setup.exe" -Value 'x'
        Set-Content -LiteralPath "$tmp\in\config.ini" -Value 'y'
        $a = Sync-HUAppSource -SetupPath "$tmp\in\setup.exe" -WholeFolder $true -Destination "$tmp\out"
        $a.Copied | Should -BeTrue
        @(Get-ChildItem "$tmp\out").Count | Should -Be 2
        (Sync-HUAppSource -SetupPath "$tmp\in\setup.exe" -WholeFolder $true -Destination "$tmp\out").Copied | Should -BeFalse
        $b = Sync-HUAppSource -SetupPath "$tmp\in\setup.exe" -WholeFolder $false -Destination "$tmp\out"
        $b.Copied | Should -BeTrue
        @(Get-ChildItem "$tmp\out").Count | Should -Be 1
        Remove-Item -LiteralPath $tmp -Recurse -Force
    }
}

Describe 'Intune: App-Symbol' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking
    }
    It 'Symbol-Ort aus DisplayIcon lesen' {
        $l = Split-HUIconLocation '"C:\Program Files\Foo\foo.exe",-101'
        $l.Path | Should -Be 'C:\Program Files\Foo\foo.exe'
        $l.Index | Should -Be -101
        (Split-HUIconLocation 'C:\x\a.ico').Index | Should -Be 0
    }
    It 'Bild wird auf 256 px verkleinert und als largeIcon mitgegeben' -Skip:($env:OS -ne 'Windows_NT') {
        Add-Type -AssemblyName System.Drawing
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ("hu-icon-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        $b = New-Object System.Drawing.Bitmap(400, 200); $b.Save("$tmp\in.jpg", [System.Drawing.Imaging.ImageFormat]::Jpeg); $b.Dispose()
        [void](ConvertTo-HUIconPng -Path "$tmp\in.jpg" -OutFile "$tmp\out.png")
        $img = [System.Drawing.Image]::FromFile("$tmp\out.png"); $img.Width | Should -Be 256; $img.Height | Should -Be 128; $img.Dispose()
        [void](ConvertTo-HUIconPng -Path "$env:windir\System32\notepad.exe" -OutFile "$tmp\np.png")
        (Get-Item "$tmp\np.png").Length | Should -BeGreaterThan 100
        $def = [pscustomobject]@{ Name = 'T'; Version = '1'; SetupFile = 's.exe'; InstallCmd = 's.exe /S'; UninstallCmd = 'u.exe /S'; RunAs = 'system'; Kind = 'exe'
            Detection = [pscustomobject]@{ Type = 'file'; Path = 'C:\T'; FileName = 't.exe' }; IconFile = "$tmp\out.png" }
        $p = ConvertTo-HUWin32Payload $def
        $p.largeIcon.type | Should -Be 'image/png'
        $p.largeIcon.value.Length | Should -BeGreaterThan 100
        Remove-Item -LiteralPath $tmp -Recurse -Force
    }
}

Describe 'Intune: Gruppen' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It 'nur zuweisbare Gruppen, Typ lesbar' {
        (ConvertTo-HUGroupRow ([pscustomobject]@{ id = '1'; displayName = 'A'; groupTypes = @(); securityEnabled = $true })).Typ | Should -Be 'Sicherheit'
        (ConvertTo-HUGroupRow ([pscustomobject]@{ id = '2'; displayName = 'B'; groupTypes = @('Unified', 'DynamicMembership'); securityEnabled = $false })).Typ | Should -Be 'Microsoft 365 (dynamisch)'
        ConvertTo-HUGroupRow ([pscustomobject]@{ id = '3'; displayName = 'Verteiler'; groupTypes = @(); securityEnabled = $false; mailEnabled = $true }) | Should -BeNullOrEmpty
    }
}

Describe 'Intune: stille Deinstallation' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It 'ergaenzt NSIS-, Inno- und laesst MSI/stille Befehle in Ruhe' {
        Add-HUSilentUninstall '"C:\Program Files (x86)\VideoLAN\VLC\uninstall.exe"' 'NSIS' | Should -Be '"C:\Program Files (x86)\VideoLAN\VLC\uninstall.exe" /S'
        Add-HUSilentUninstall 'C:\Program Files\Foo\unins000.exe' | Should -Be '"C:\Program Files\Foo\unins000.exe" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
        Add-HUSilentUninstall '"C:\x\setup.exe" --uninstall' | Should -Be '"C:\x\setup.exe" --uninstall'
        Add-HUSilentUninstall '"C:\x\uninstall.exe" /S' | Should -Be '"C:\x\uninstall.exe" /S'
        Add-HUSilentUninstall 'MsiExec.exe /X{1}' | Should -Be 'MsiExec.exe /X{1}'
        $e = ConvertFrom-HUSandboxEntry ([pscustomobject]@{ Key = 'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\VLC media player'; DisplayName = 'VLC media player'; DisplayVersion = '3.0.23'; UninstallString = '"C:\Program Files (x86)\VideoLAN\VLC\uninstall.exe"'; QuietUninstallString = '' }) -InstallerType 'NSIS'
        $e.UninstallCmd | Should -Match '/S$'
    }
}

Describe 'Intune: Skript als Setup (Get-HUSetupInfo)' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking
        $script:SDir = Join-Path ([IO.Path]::GetTempPath()) "hu-setup-$([guid]::NewGuid().ToString('N'))\MeinPlugin-1.2.3"
        New-Item -ItemType Directory -Path $script:SDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:SDir 'Install.ps1') -Value 'param([switch]$AllUsers, [switch]$Uninstall)' -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $script:SDir 'Simple.ps1') -Value 'Write-Host hi' -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $script:SDir 'run.cmd') -Value '@echo off' -Encoding ASCII
    }
    AfterAll { Remove-Item -LiteralPath (Split-Path $script:SDir -Parent) -Recurse -Force -ErrorAction SilentlyContinue }
    It 'PowerShell-Skript: Name/Version aus dem Ordner, -AllUsers und -Uninstall uebernommen' {
        $i = Get-HUSetupInfo -Path (Join-Path $script:SDir 'Install.ps1')
        $i.Kind | Should -Be 'script'
        $i.Name | Should -Be 'MeinPlugin'
        $i.Version | Should -Be '1.2.3'
        $i.InstallCmd | Should -Be '%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File "Install.ps1" -AllUsers'   # 64-Bit unter Intune (IME ist 32-Bit)
        $i.UninstallCmd | Should -Be '%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File "Install.ps1" -AllUsers -Uninstall'
    }
    It 'Skript ohne Parameter: kein Deinstallationsbefehl' {
        $i = Get-HUSetupInfo -Path (Join-Path $script:SDir 'Simple.ps1')
        $i.InstallCmd | Should -Be '%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File "Simple.ps1"'
        $i.UninstallCmd | Should -Be ''
    }
    It 'Batch-Datei ueber cmd.exe' {
        $i = Get-HUSetupInfo -Path (Join-Path $script:SDir 'run.cmd')
        $i.Kind | Should -Be 'script'
        $i.InstallerType | Should -Be 'Batch'
        $i.InstallCmd | Should -Be '%SystemRoot%\Sysnative\cmd.exe /c "run.cmd"'
    }
    It 'Sandbox: wie Intune aus 32-Bit-cmd, im 64-Bit-Modus Sysnative -> System32' {
        $sb = (& (Get-Module HU.Intune) { $script:SandboxScript })
        $sb | Should -Match "SysWOW64\\cmd\.exe"
        $sb | Should -Match 'Arch32'
        $line = '%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe -File "a.ps1"'
        ($line -replace '(?i)%(SystemRoot|windir)%\\Sysnative\\', '%$1%\System32\') | Should -Be '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -File "a.ps1"'
        $sb | Should -Match ([regex]::Escape("-replace '(?i)%(SystemRoot|windir)%\\Sysnative\\', '%`$1%\System32\'"))
    }
}

Describe 'Apps: Setup-Ordner (Copy-HUSetupToStore)' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking
        $script:T = Join-Path ([IO.Path]::GetTempPath()) "hu-store-$([guid]::NewGuid().ToString('N'))"
        $script:Src = Join-Path $script:T 'dl\Plugin-1.0'
        New-Item -ItemType Directory -Path (Join-Path $script:Src 'sub') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:Src 'Install.ps1') -Value 'x'
        Set-Content -LiteralPath (Join-Path $script:Src 'sub\a.dll') -Value 'y'
        $script:Root = Join-Path $script:T 'store'
    }
    AfterAll { Remove-Item -LiteralPath $script:T -Recurse -Force -ErrorAction SilentlyContinue }
    It 'kopiert den ganzen Ordner nach <App>\<Version>' {
        $p = Copy-HUSetupToStore -Root $script:Root -AppName 'Plugin' -Version '1.0' -SetupPath (Join-Path $script:Src 'Install.ps1') -WholeFolder $true
        $p | Should -Be (Join-Path $script:Root 'Plugin\1.0\Install.ps1')
        Test-Path -LiteralPath (Join-Path $script:Root 'Plugin\1.0\sub\a.dll') | Should -BeTrue
    }
    It 'liegt es schon in der Ablage, bleibt der Pfad' {
        $in = Join-Path $script:Root 'Plugin\1.0\Install.ps1'
        Copy-HUSetupToStore -Root $script:Root -AppName 'Plugin' -Version '1.0' -SetupPath $in -WholeFolder $true | Should -Be $in
    }
    It 'behaelt nur die letzten zwei Versionen' {
        foreach ($v in '1.1', '1.2') { Start-Sleep -Milliseconds 50; [void](Copy-HUSetupToStore -Root $script:Root -AppName 'Plugin' -Version $v -SetupPath (Join-Path $script:Src 'Install.ps1')) }
        @(Get-ChildItem -LiteralPath (Join-Path $script:Root 'Plugin') -Directory | ForEach-Object Name | Sort-Object) | Should -Be @('1.1', '1.2')
    }
}

Describe 'Intune: Abhaengigkeiten' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It 'ersetzt Abhaengigkeiten, behaelt Ersetzungen (Supersedence)' {
        $ex = @(
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.mobileAppSupersedence'; targetType = 'child'; targetId = 'old'; supersedenceType = 'update' }
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.mobileAppDependency'; targetType = 'child'; targetId = 'gone'; dependencyType = 'autoInstall' }
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.mobileAppDependency'; targetType = 'parent'; targetId = 'parentApp'; dependencyType = 'autoInstall' }
        )
        $b = Get-HUDependencyBody -Existing $ex -DependencyIds @('drv', 'rt', 'drv') -AutoInstall $true
        $r = @($b.relationships)
        $r.Count | Should -Be 3
        @($r | Where-Object { $_['@odata.type'] -match 'Supersedence' }).Count | Should -Be 1
        @($r | Where-Object { $_.targetId -eq 'gone' }).Count | Should -Be 0
        @($r | Where-Object { $_['@odata.type'] -match 'Dependency' } | ForEach-Object { $_.dependencyType } | Select-Object -Unique) | Should -Be 'autoInstall'
        (@((Get-HUDependencyBody -Existing @() -DependencyIds @('x') -AutoInstall $false).relationships)[0]).dependencyType | Should -Be 'detect'
        ((Get-HUDependencyBody -Existing @() -DependencyIds @()) | ConvertTo-Json -Compress) | Should -Be '{"relationships":[]}'
    }
}

Describe 'Intune: vorhandene Apps und Installationshuelle' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It 'Zuweisung wird lesbar und ueber Tenants vergleichbar' {
        $a = [pscustomobject]@{ intent = 'required'; target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'g1' }; settings = [pscustomobject]@{ notifications = 'hideAll'; installTimeSettings = $null } }
        $r = ConvertFrom-HUAssignment $a @{ g1 = 'Schueler' }
        $r.Key | Should -Be 'group|schueler'
        $r.Ziel | Should -Be 'Schueler'
        $r.Notify | Should -Be 'hideAll'
        $x = ConvertFrom-HUAssignment ([pscustomobject]@{ intent = 'required'; target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.exclusionGroupAssignmentTarget'; groupId = 'g1' } }) @{ g1 = 'Lehrer' }
        $x.Ziel | Should -Be 'Ausschluss: Lehrer'
        (ConvertFrom-HUAssignment ([pscustomobject]@{ intent = 'available'; target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.allLicensedUsersAssignmentTarget' } })).Kind | Should -Be 'allUsers'
        Get-HUAppKindFromType '#microsoft.graph.winGetApp' | Should -Be 'winget'
        Get-HUAppKindFromType 'officeSuiteApp' | Should -Be 'other'
    }
    It 'ohne Desktop-Verknuepfung: Huelle und Befehl' {
        $p = Get-HUInstallPlan ([pscustomobject]@{ InstallCmd = '"vlc.exe" /S'; NoDesktop = $true })
        $p.Cmd | Should -Match 'Sysnative.*HU-Install\.ps1'
        $p.Extra['HU-Install.ps1'] | Should -Match 'exit \$p\.ExitCode'
        $e = $null; [void][System.Management.Automation.Language.Parser]::ParseInput($p.Extra['HU-Install.ps1'], [ref]$null, [ref]$e); @($e).Count | Should -Be 0
        (Get-HUInstallPlan ([pscustomobject]@{ InstallCmd = 'a.exe'; NoDesktop = $true }) -Sandbox).Cmd | Should -Match '^powershell\.exe'
        (Get-HUInstallPlan ([pscustomobject]@{ InstallCmd = 'a.exe /S'; NoDesktop = $false })).Cmd | Should -Be 'a.exe /S'
    }
}

Describe 'Intune: Seitenweises Lesen und App-Liste' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking
        if (-not (Get-Command Write-HULog -ErrorAction SilentlyContinue)) { function global:Write-HULog { param($Message, $Level, $Tenant) } }
    }
    It 'liefert einzelne Eintraege (nicht ein verschachteltes Array) und filtert Windows-Apps' {
        Mock -ModuleName HU.Intune Invoke-HUIntuneGraph {
            if ($Endpoint -like '*mobileApps*') {
                [pscustomobject]@{ value = @(
                        [pscustomobject]@{ '@odata.type' = '#microsoft.graph.win32LobApp'; id = '1'; displayName = 'VLC'; displayVersion = '3'; publisher = 'V'; assignments = @([pscustomobject]@{ intent = 'required'; target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'g1' } }) }
                        [pscustomobject]@{ '@odata.type' = '#microsoft.graph.iosStoreApp'; id = '2'; displayName = 'iOS'; assignments = @() }
                        [pscustomobject]@{ '@odata.type' = '#microsoft.graph.winGetApp'; id = '3'; displayName = 'Teams'; assignments = @() }
                    ) }
            } else { [pscustomobject]@{ value = @([pscustomobject]@{ id = 'g1'; displayName = 'Schueler' }) } }
        }
        @(Get-HUIntuneGraphAll -TenantKey 't' -Settings @{} -Endpoint '/deviceAppManagement/mobileApps').Count | Should -Be 3
        $l = @(Get-HUTenantAppList -TenantKey 't' -Settings @{})
        $l.Count | Should -Be 2
        ($l | Where-Object Name -eq 'VLC').Assignments[0].Ziel | Should -Be 'Schueler'
        ($l | Where-Object Name -eq 'Teams').Kind | Should -Be 'winget'
    }
}

Describe 'Support: Anonymisieren' {
    BeforeAll { . (Join-Path $script:AppRoot 'Functions\UI-Support.ps1') }
    It 'ersetzt Namen, Mails, IDs, IPs und Tokens' {
        $map = @(@{ From = 'Musterschule Nord'; To = 'Tenant-1' }, @{ From = 'musterschule.example'; To = 'Tenant-1' })
        $t = ConvertTo-HURedacted 'Musterschule Nord: max.muster@musterschule.example an 192.0.2.10 id 0f0f0f0f-1234-4abc-9def-0123456789ab Bearer eyJhbGciOiJSUzI1NiIs.eyJhdWQiOiJodHRwczov.abc sig=XYZ' $map
        $t | Should -Not -Match 'Musterschule|max\.muster|192\.0\.2\.10|1234-4abc|XYZ'
        $t | Should -Match 'Tenant-1'
        $t | Should -Match '0f0f0f0f-\*\*\*\*'
    }
}

Describe 'Intune: Inno-Deinstallation (Greenshot-Fall)' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It '/SILENT wird zu /VERYSILENT, laufende App wird vorher beendet, kein doppeltes Anhaengen' {
        $e = ConvertFrom-HUSandboxEntry ([pscustomobject]@{ Key = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Greenshot_is1'; DisplayName = 'Greenshot'; DisplayVersion = '1.3'
                UninstallString = '"C:\Program Files\Greenshot\unins000.exe"'; QuietUninstallString = '"C:\Program Files\Greenshot\unins000.exe" /SILENT'; DisplayIcon = 'C:\Program Files\Greenshot\Greenshot.exe' }) 'Inno Setup'
        $e.UninstallCmd | Should -Be 'cmd.exe /c "taskkill /f /im "Greenshot.exe" >nul 2>&1 & "C:\Program Files\Greenshot\unins000.exe" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART"'
        Add-HUSilentUninstall $e.UninstallCmd 'Inno Setup' | Should -Be $e.UninstallCmd
        (Get-HUExeInstallerType -Path $PSCommandPath).Type | Should -Not -BeNullOrEmpty
    }
}

Describe 'Wartung: vorhandene Skripte lesen' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It 'liest Zeitplaene, Zuweisungen, Skripttext und Status' {
        (ConvertFrom-HURunSchedule ([pscustomobject]@{ '@odata.type' = '#microsoft.graph.deviceHealthScriptDailySchedule'; interval = 2; time = '07:30:00.0000000'; useUtc = $false })).Text | Should -Be 'alle 2 Tage um 07:30'
        $o = ConvertFrom-HURunSchedule ([pscustomobject]@{ '@odata.type' = '#microsoft.graph.deviceHealthScriptRunOnceSchedule'; interval = 1; time = '7:05:00'; date = '2026-10-12'; useUtc = $false })
        $o.Type | Should -Be 'once'; $o.Date | Should -Be '12.10.2026'; $o.Time | Should -Be '07:05'
        (ConvertFrom-HURunSchedule ([pscustomobject]@{ '@odata.type' = '#microsoft.graph.deviceHealthScriptHourlySchedule'; interval = 4 })).Text | Should -Be 'alle 4 Std.'
        $a = ConvertFrom-HURemAssignment ([pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.exclusionGroupAssignmentTarget'; groupId = 'g1' }; runRemediationScript = $true; runSchedule = $null }) @{ g1 = 'Lehrer' }
        $a.Key | Should -Be 'exclude|lehrer'; $a.Zeitplan | Should -Be ''
        # Reparatur richtet sich nach dem Reparaturskript, nicht nach runRemediationScript (Intune liefert dort immer false)
        $gA = [pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = 'g1' }; runRemediationScript = $false; runSchedule = $null }
        (ConvertFrom-HURemAssignment $gA @{ g1 = 'Lehrer' } $true).Reparatur | Should -Be 'ja'
        (ConvertFrom-HURemAssignment $gA @{ g1 = 'Lehrer' } $false).Reparatur | Should -Be 'nein (nur pruefen)'
        (ConvertFrom-HURemAssignment $gA @{ g1 = 'Lehrer' }).Reparatur | Should -Be ''
        (ConvertFrom-HURemAssignment $gA @{ g1 = 'Lehrer' } $true).RunRemediationScript | Should -BeFalse
        $exA = [pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.exclusionGroupAssignmentTarget'; groupId = 'g1' }; runRemediationScript = $false; runSchedule = $null }
        (ConvertFrom-HURemAssignment $exA @{ g1 = 'Lehrer' } $true).Reparatur | Should -Be ''
        ConvertFrom-HUBase64Text ([Convert]::ToBase64String([byte[]](0xFF, 0xFE) + [Text.Encoding]::Unicode.GetBytes('exit 1'))) | Should -Be 'exit 1'
        ConvertFrom-HUBase64Text (ConvertTo-HUBase64Utf8 "Write-Output 'Ä'") | Should -Be "Write-Output 'Ä'"
        ConvertTo-HUInstallStateText '3' | Should -Be 'Nicht installiert'
        ConvertTo-HUInstallStateText 'Installed' | Should -Be 'Installiert'
    }
}

Describe 'App-Updates: winget' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Winget.psm1') -Force -DisableNameChecking }
    It 'Versionen vergleichen' {
        Compare-HUVersion '24.08' '24.09' | Should -Be -1
        Compare-HUVersion '1.10' '1.9' | Should -Be 1
        Compare-HUVersion 'v3.0' '3.0.0.0' | Should -Be 0
        Compare-HUVersion '131.0.6778.86' '131.0.6778.109' | Should -Be -1
        Compare-HUVersion '2.0' '2.0-beta' | Should -Not -Be 0
    }
    It 'Suchtabelle zerlegen (deutsche Kopfzeile, Fortschritt davor)' {
        $lines = @(
            '   - ',
            'Name                ID                 Version   Übereinstimmung  Quelle',
            '-------------------------------------------------------------------------',
            '7-Zip               7zip.7zip          24.09                      winget',
            '7-Zip ZS            mcmilk.7zip-zstd   24.09.0.0 Tag: 7zip        winget'
        )
        $r = @(ConvertFrom-HUWingetTable $lines)
        $r.Count | Should -Be 2
        $r[0].Id | Should -Be '7zip.7zip'
        $r[0].Version | Should -Be '24.09'
        $r[1].Id | Should -Be 'mcmilk.7zip-zstd'
    }
    It 'neueste Version aus winget show (ohne Modul)' {
        InModuleScope HU.Winget {
            Mock Test-HUWingetModule { $false }
            Mock Invoke-HUWinget { @('Gefunden 7-Zip [7zip.7zip]', 'Version: 24.09', 'Herausgeber: Igor Pavlov') }
            Get-HUWingetLatest '7zip.7zip' | Should -Be '24.09'
        }
    }
}

Describe 'App-Updates: Build-Angaben' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Winget.psm1') -Force -DisableNameChecking }
    It '+Build zaehlt nicht' {
        Compare-HUVersion '1.3.323+7f37e7a' '1.3.323' | Should -Be 0
        Compare-HUVersion '1.3.323+7f37e7a' '1.3.324' | Should -Be -1
    }
}

Describe 'Analyse: Tenant-Vergleich' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking
        if (-not (Get-Command Write-HULog -ErrorAction SilentlyContinue)) { function global:Write-HULog { param($Message, $Level, $Tenant) } }
    }
    It 'Fingerabdruck ignoriert IDs, Zeitstempel und Namen' {
        $a = '{"id":"1","displayName":"A","createdDateTime":"x","@odata.type":"#microsoft.graph.windows10GeneralConfiguration","passwordRequired":true,"list":[{"id":"9","v":1}]}' | ConvertFrom-Json
        $b = '{"id":"2","displayName":"B","createdDateTime":"y","@odata.type":"#microsoft.graph.windows10GeneralConfiguration","passwordRequired":true,"list":[{"id":"8","v":1}]}' | ConvertFrom-Json
        $c = '{"id":"3","displayName":"A","@odata.type":"#microsoft.graph.windows10GeneralConfiguration","passwordRequired":false,"list":[{"v":1}]}' | ConvertFrom-Json
        Get-HUCompareHash $a | Should -Be (Get-HUCompareHash $b)
        Get-HUCompareHash $a | Should -Not -Be (Get-HUCompareHash $c)
    }
    It 'Matrix: fehlt, abweichend, ueberall' {
        $rows = @(
            [pscustomobject]@{ Tenant = 't1'; Typ = 'Compliance'; Name = 'Win'; Id = 'a'; Hash = 'h1'; Copy = 'compliance' }
            [pscustomobject]@{ Tenant = 't2'; Typ = 'Compliance'; Name = 'win'; Id = 'b'; Hash = 'h2'; Copy = 'compliance' }
            [pscustomobject]@{ Tenant = 't1'; Typ = 'Wartung'; Name = 'Disk'; Id = 'c'; Hash = ''; Copy = 'generic' }
        )
        $m = @(Get-HUCompareMatrix $rows @('t1', 't2'))
        $w = $m | Where-Object Typ -eq 'Wartung'
        $w.Missing | Should -Be @('t2'); $w.Status | Should -Match 'nur in einem'
        $cp = $m | Where-Object Typ -eq 'Compliance'
        $cp.Missing.Count | Should -Be 0; $cp.Status | Should -Match 'abweichend'
    }
    It 'Matrix: nur im Muster wird eigens benannt' {
        $rows = @([pscustomobject]@{ Tenant = '__MUSTER__'; Typ = 'Bedingter Zugriff'; Name = 'Vorlage'; Id = 'x'; Hash = 'h'; Copy = 'ca' })
        $m = @(Get-HUCompareMatrix $rows @('__MUSTER__', 't1', 't2'))
        $m[0].Status | Should -Be 'nur im Muster (fehlt in allen Tenants)'
    }
    It 'Matrix: Copy-Kennzeichen kommt von der ersten Zeile MIT Kennzeichen (Muster-Stand zuerst in der Gruppe)' {
        $rows = @(
            [pscustomobject]@{ Tenant = '__MUSTER__'; Typ = 'Konfiguration'; Name = 'Win'; Id = 'a'; Hash = 'h1'; Copy = '' }
            [pscustomobject]@{ Tenant = 't2'; Typ = 'Konfiguration'; Name = 'Win'; Id = 'b'; Hash = 'h1'; Copy = 'generic' }
        )
        @(Get-HUCompareMatrix $rows @('__MUSTER__', 't2', 't3'))[0].Copy | Should -Be 'generic'
    }
    It 'Kopieren (generisch): ohne IDs/Zuweisungen, mit Inhalt, POST in den Ziel-Tenant' {
        InModuleScope HU.Intune {
            $script:posted = $null
            Mock Invoke-HUIntuneGraph {
                if ($Method -eq 'POST') { $script:posted = @{ T = $TenantKey; E = $Endpoint; B = $Body }; return [pscustomobject]@{ id = 'neu' } }
                return ('{"id":"s1","displayName":"Disk","createdDateTime":"x","isGlobalScript":false,"detectionScriptContent":"ZQ==","assignments":[{"id":"z"}],"@odata.context":"ctx"}' | ConvertFrom-Json)
            }
            Copy-HUIntuneObject -Typ 'Wartung' -SourceTenant 'a' -SourceId 's1' -TargetTenant 'b' -Settings ([pscustomobject]@{}) | Should -Be 'neu'
            $script:posted.T | Should -Be 'b'
            $script:posted.E | Should -Be '/deviceManagement/deviceHealthScripts'
            $script:posted.B.ContainsKey('id') | Should -BeFalse
            $script:posted.B.ContainsKey('assignments') | Should -BeFalse
            $script:posted.B.ContainsKey('@odata.context') | Should -BeFalse
            $script:posted.B.detectionScriptContent | Should -Be 'ZQ=='
        }
    }
    It 'nur anzeigen: Conditional Access wird nicht kopiert' {
        { Copy-HUIntuneObject -Typ 'Conditional Access' -SourceTenant 'a' -SourceId 'x' -TargetTenant 'b' -Settings ([pscustomobject]@{}) } | Should -Throw
    }
}

Describe 'Analyse: Vergleich-Details' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It 'nur abweichende Einstellungen, Katalog nach settingDefinitionId (Reihenfolge egal)' {
        $a = '{"id":"1","name":"X","settings":[{"id":"0","settingInstance":{"settingDefinitionId":"s_a","choiceSettingValue":{"value":"on"}}},{"id":"1","settingInstance":{"settingDefinitionId":"s_b","simpleSettingValue":{"value":5}}}]}' | ConvertFrom-Json
        $b = '{"id":"2","name":"X","settings":[{"id":"0","settingInstance":{"settingDefinitionId":"s_b","simpleSettingValue":{"value":7}}},{"id":"1","settingInstance":{"settingDefinitionId":"s_a","choiceSettingValue":{"value":"on"}}}]}' | ConvertFrom-Json
        $d = @(Get-HUCompareDiff @{ t1 = (ConvertTo-HUFlatMap $a); t2 = (ConvertTo-HUFlatMap $b) } @('t1', 't2'))
        $d.Count | Should -Be 1
        $d[0].Einstellung | Should -Match 's_b'
        $d[0].T0 | Should -Be '5'; $d[0].T1 | Should -Be '7'
    }
    It 'lange Skriptinhalte als Kurzform, fehlende Werte als (nicht gesetzt)' {
        $m1 = ConvertTo-HUFlatMap ([pscustomobject]@{ detectionScriptContent = ('QUJD' * 50); extra = 'x' })
        $m2 = ConvertTo-HUFlatMap ([pscustomobject]@{ detectionScriptContent = ('QUJE' * 50) })
        $m1.detectionScriptContent | Should -Match '^\(Inhalt, 200 Zeichen'
        $d = @(Get-HUCompareDiff @{ a = $m1; b = $m2 } @('a', 'b'))
        ($d | Where-Object Einstellung -eq 'extra').T1 | Should -Be '(nicht gesetzt)'
        $d.Count | Should -Be 2
    }
    It 'CA-Authentifizierungsstaerke: Muster nur mit Kennung = Tenant ausgeklappt; andere Staerke weicht ab' {
        $m = '{"grantControls":{"operator":"OR","authenticationStrength":{"id":"00000000-0000-0000-0000-000000000004"}}}' | ConvertFrom-Json
        $t = '{"grantControls":{"operator":"OR","authenticationStrength":{"id":"00000000-0000-0000-0000-000000000004","displayName":"Phishing-resistant MFA","policyType":"builtIn","requirementsSatisfied":"mfa","allowedCombinations":["fido2","windowsHelloForBusiness"]}}}' | ConvertFrom-Json
        $o = '{"grantControls":{"operator":"OR","authenticationStrength":{"id":"aaaaaaaa-1111-2222-3333-444444444444","displayName":"Schule MFA"}}}' | ConvertFrom-Json
        @(Get-HUCompareDiff @{ m = (ConvertTo-HUFlatMap $m); t = (ConvertTo-HUFlatMap $t) } @('m', 't')).Count | Should -Be 0
        (ConvertTo-HUFlatMap $t)['grantControls.authenticationStrength'] | Should -Be 'eingebaut: Phishing-resistente MFA'
        $d = @(Get-HUCompareDiff @{ m = (ConvertTo-HUFlatMap $m); o = (ConvertTo-HUFlatMap $o) } @('m', 'o'))
        $d.Count | Should -Be 1; $d[0].T1 | Should -Be 'Schule MFA'
    }
    It 'Detailfenster: eine Zeile je Einstellung mit kurzem Namen, nur auf einer Seite gesetzt = abweichend' {
        # Tenant a hat SmartScreen gesetzt, b nicht; Netzwerkschutz ist in beiden gleich
        $a = '{"id":"1","name":"X","settings":[{"id":"0","settingInstance":{"settingDefinitionId":"device_vendor_msft_policy_config_browser_allowsmartscreen","choiceSettingValue":{"value":"on"}}},{"id":"1","settingInstance":{"settingDefinitionId":"device_vendor_msft_policy_config_defender_enablenetworkprotection","choiceSettingValue":{"value":"block"}}}]}' | ConvertFrom-Json
        $b = '{"id":"2","name":"X","settings":[{"id":"0","settingInstance":{"settingDefinitionId":"device_vendor_msft_policy_config_defender_enablenetworkprotection","choiceSettingValue":{"value":"block"}}}]}' | ConvertFrom-Json
        $rows = @(Get-HUCompareRows @{ a = (ConvertTo-HUFlatMap $a); b = (ConvertTo-HUFlatMap $b) } @('a', 'b'))
        # jede Einstellung genau einmal, kein langer Schluessel mehr
        @($rows | Group-Object Einstellung | Where-Object Count -gt 1).Count | Should -Be 0
        @($rows | Where-Object { $_.Einstellung -match 'device_vendor_msft_policy_config_' }).Count | Should -Be 0
        $smart = @($rows | Where-Object { $_.Einstellung -match 'browser_allowsmartscreen' })
        $smart.Count | Should -BeGreaterThan 0
        @($smart | Where-Object Unterschied -ne 'abweichend').Count | Should -Be 0
        @($smart | Where-Object T1 -ne '(nicht gesetzt)').Count | Should -Be 0
        $netz = @($rows | Where-Object { $_.Einstellung -match 'enablenetworkprotection' })
        $netz.Count | Should -BeGreaterThan 0
        @($netz | Where-Object Unterschied -ne 'gleich').Count | Should -Be 0
        # abweichende stehen oben
        $rows[0].Unterschied | Should -Be 'abweichend'
    }
    It 'Detailfenster: leerer Wert auf einer Seite ist nie gleich' {
        $rows = @(Get-HUCompareRows @{ a = @{ 'x' = 'on'; 'y' = '1' }; b = @{ 'x' = ''; 'y' = '1' } } @('a', 'b'))
        ($rows | Where-Object Einstellung -eq 'x').Unterschied | Should -Be 'abweichend'
        ($rows | Where-Object Einstellung -eq 'y').Unterschied | Should -Be 'gleich'
        $rows.Count | Should -Be 2
    }
}

Describe 'Analyse: IDs je Tenant aufloesen' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It 'gleiche Gruppe mit verschiedenen IDs ist kein Unterschied' {
        InModuleScope HU.Intune {
            Mock Get-HUIntuneGraphAll { @([pscustomobject]@{ id = '11111111-1111-1111-1111-111111111111'; displayName = 'Oesterreich' }) }
            Mock Invoke-HUIntuneGraph { if ($Endpoint -like '/groups/*') { [pscustomobject]@{ displayName = 'Lehrer' } } else { throw '404' } }
            $m1 = Resolve-HUFlatMapIds -TenantKey 'a' -Settings ([pscustomobject]@{}) -Map @{ 'conditions.users.includeGroups' = 'aaaaaaaa-0000-0000-0000-000000000001'; 'conditions.locations.excludeLocations' = '11111111-1111-1111-1111-111111111111' }
            $m2 = Resolve-HUFlatMapIds -TenantKey 'b' -Settings ([pscustomobject]@{}) -Map @{ 'conditions.users.includeGroups' = 'bbbbbbbb-0000-0000-0000-000000000002'; 'conditions.locations.excludeLocations' = '11111111-1111-1111-1111-111111111111' }
            $m1['conditions.users.includeGroups'] | Should -Be 'Lehrer (Gruppe)'
            $m1['conditions.locations.excludeLocations'] | Should -Be 'Oesterreich (Ort)'
            @(Get-HUCompareDiff @{ a = $m1; b = $m2 } @('a', 'b')).Count | Should -Be 0
        }
    }
}

Describe 'Analyse: Listen im Vergleich' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It 'zeigt gemeinsame Anzahl und je Tenant nur das Zusaetzliche' {
        $d = @(Get-HUCompareDiff @{ a = @{ r = 'A, B, C' }; b = @{ r = 'A, B, D, E' } } @('a', 'b'))
        $d[0].T0 | Should -Be '(gleich: 2) + C'
        $d[0].T1 | Should -Be '(gleich: 2) + D, E'
    }
}

Describe 'Backup und Verlauf' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking
        if (-not (Get-Command Write-HULog -ErrorAction SilentlyContinue)) { function global:Write-HULog { param($Message, $Level, $Tenant) } }
        $script:bakRoot = Join-Path ([IO.Path]::GetTempPath()) ("hu-bak-" + [guid]::NewGuid().ToString('N').Substring(0, 6))
    }
    AfterAll { Remove-Item -LiteralPath $script:bakRoot -Recurse -Force -ErrorAction SilentlyContinue }
    It 'sichert, vergleicht zwei Staende (geaendert, neu, geloescht, Zuweisung) und zeigt Details' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:bakRoot } {
            param($Root)
            $script:val = 1; $script:grp = 'g1'; $script:extra = $false
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -like '*/assignments') { return @([pscustomobject]@{ intent = 'apply'; target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = $script:grp } }) }
                if ($Endpoint -eq '/deviceManagement/deviceHealthScripts') {
                    $l = @([pscustomobject]@{ id = 'r1'; displayName = 'Disk' })
                    if ($script:extra) { $l += [pscustomobject]@{ id = 'r2'; displayName = 'Neu' } }
                    return $l
                }
                if ($Endpoint -eq '/deviceManagement/deviceCompliancePolicies' -and -not $script:extra) { return @([pscustomobject]@{ id = 'c1'; displayName = 'Alt' }) }
                return @()
            }
            Mock Invoke-HUIntuneGraph { [pscustomobject]@{ id = ($Endpoint -split '/')[-1] -replace '\?.*$', ''; displayName = 'x'; description = "Text $($script:val)"; detectionScriptContent = 'QQ=='; runAsAccount = 'system'; value = $script:val } }
            $b1 = Save-HUTenantBackup -TenantKey 'T1' -Settings ([pscustomobject]@{}) -Root $Root
            Start-Sleep -Milliseconds 1100
            $script:val = 2; $script:grp = 'g2'; $script:extra = $true
            $b2 = Save-HUTenantBackup -TenantKey 'T1' -Settings ([pscustomobject]@{}) -Root $Root
            @(Get-HUBackupList -Root $Root -TenantKey 'T1').Count | Should -Be 2
            $rows = @(Compare-HUBackups -FolderA $b1.Folder -FolderB $b2.Folder)
            ($rows | Where-Object Id -eq 'r1').Aenderung | Should -Match 'Einstellungen geaendert'
            ($rows | Where-Object Id -eq 'r1').Aenderung | Should -Match 'Zuweisungen geaendert'
            ($rows | Where-Object Id -eq 'r1').Aenderung | Should -Match 'Beschreibung geaendert'
            ($rows | Where-Object Id -eq 'r2').Aenderung | Should -Be 'neu'
            ($rows | Where-Object Id -eq 'c1').Aenderung | Should -Be 'geloescht'
            $r1 = $rows | Where-Object Id -eq 'r1'
            $d = @(Get-HUBackupItemDiff $r1.FileA $r1.FileB)
            ($d | Where-Object Einstellung -eq 'value').T1 | Should -Be '2'
            ($d | Where-Object Einstellung -eq 'description').T1 | Should -Be 'Text 2'
            @($d | Where-Object { $_.Einstellung -like 'assignments*' }).Count | Should -BeGreaterThan 0
            Remove-HUOldBackups -Root $Root -TenantKey 'T1' -Keep 1 | Should -Be 1
        }
    }
    It 'Wiederherstellen legt neu an (Name mit Zusatz, ohne Zuweisungen, CA deaktiviert)' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:bakRoot } {
            param($Root)
            $f = Join-Path $Root 'ca.json'
            Write-HUBackupJson $f ([pscustomobject]@{ id = 'p1'; displayName = '201 - MFA'; state = 'enabled'; assignments = @(); conditions = [pscustomobject]@{ users = [pscustomobject]@{ includeGroups = @('g1') } } })
            $script:posted = $null
            Mock Invoke-HUIntuneGraph { $script:posted = @{ E = $Endpoint; B = $Body }; [pscustomobject]@{ id = 'neu' } }
            Restore-HUBackupItem -TenantKey 'T1' -Settings ([pscustomobject]@{}) -Typ 'Conditional Access' -File $f -Name '201 - MFA (wiederhergestellt)' | Should -Be 'neu'
            $script:posted.B.state | Should -Be 'disabled'
            $script:posted.B.displayName | Should -Be '201 - MFA (wiederhergestellt)'
            $script:posted.B.ContainsKey('id') | Should -BeFalse
            $script:posted.B.ContainsKey('assignments') | Should -BeFalse
        }
    }
}

Describe 'Backup: Entra-Einstellungen (Baseline)' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking
        if (-not (Get-Command Write-HULog -ErrorAction SilentlyContinue)) { function global:Write-HULog { param($Message, $Level, $Tenant) } }
        $script:entraRoot = Join-Path ([IO.Path]::GetTempPath()) ("hu-entra-" + [guid]::NewGuid().ToString('N').Substring(0, 6))
    }
    AfterAll { Remove-Item -LiteralPath $script:entraRoot -Recurse -Force -ErrorAction SilentlyContinue }
    It 'sichert Einzel-Einstellungen und Listen; fehlendes Recht = nicht gesichert, Stand bleibt vollstaendig; Aenderung im Verlauf' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:entraRoot } {
            param($Root)
            $script:guest = 'none'
            $f403 = { $ex = New-Object System.Exception('Graph GET /domains: Insufficient privileges'); $ex.Data['StatusCode'] = 403; throw $ex }
            Mock Get-HUIntuneGraphAll {
                switch -Wildcard ($Endpoint) {
                    '/identity/conditionalAccess/namedLocations' { return @([pscustomobject]@{ id = 'n1'; displayName = 'Schule'; isTrusted = $true; ipRanges = @([pscustomobject]@{ cidrAddress = '192.0.2.0/24' }) }) }
                    '/groupSettings' { return @([pscustomobject]@{ id = 's1'; displayName = 'Password Rule Settings'; values = @([pscustomobject]@{ name = 'LockoutThreshold'; value = '10' }) }) }
                    '/policies/crossTenantAccessPolicy/partners' { return @([pscustomobject]@{ tenantId = '11111111-2222-3333-4444-555555555555'; isServiceProvider = $false }) }
                    '/domains' { & $f403 }
                    default { return @() }
                }
            }
            Mock Invoke-HUIntuneGraph {
                switch ($Endpoint) {
                    '/policies/authorizationPolicy' { [pscustomobject]@{ id = 'authorizationPolicy'; allowInvitesFrom = $script:guest; defaultUserRolePermissions = [pscustomobject]@{ allowedToCreateApps = $false } } }
                    '/policies/crossTenantAccessPolicy/default' { [pscustomobject]@{ isServiceDefault = $true; b2bCollaborationInbound = [pscustomobject]@{ applications = [pscustomobject]@{ accessType = 'allowed' } } } }
                    default { [pscustomobject]@{ id = 'x'; isEnabled = $false } }
                }
            }
            $b1 = Save-HUTenantBackup -TenantKey 'T1' -Settings ([pscustomobject]@{}) -Root $Root
            $b1.Complete | Should -BeTrue
            @($b1.MissingPerms) | Should -Be @('Domain.Read.All')
            $ix = Read-HUBackupJson (Join-Path $b1.Folder 'index.json')
            @($ix.FailedTypes) | Should -Contain 'Domain'
            $e = @($ix.Items | Where-Object Typ -eq 'Entra-Einstellung')
            @($e).Count | Should -Be 6
            (@($e | ForEach-Object Id) | Sort-Object) -join ',' | Should -Be 'adminConsentRequestPolicy,authenticationMethodsPolicy,authorizationPolicy,crossTenantAccessDefault,deviceRegistrationPolicy,securityDefaults'
            ($e | Where-Object Id -eq 'crossTenantAccessDefault').Name | Should -Be 'Cross-Tenant-Zugriff (Standard)'
            ($ix.Items | Where-Object Typ -eq 'Benannter Ort').Name | Should -Be 'Schule'
            ($ix.Items | Where-Object Typ -eq 'Verzeichniseinstellung').Name | Should -Be 'Password Rule Settings'
            ($ix.Items | Where-Object Typ -eq 'Cross-Tenant-Partner').Id | Should -Be '11111111-2222-3333-4444-555555555555'
            Test-Path -LiteralPath (Join-Path $b1.Folder ($e | Where-Object Id -eq 'authorizationPolicy').File) | Should -BeTrue
            Start-Sleep -Milliseconds 1100
            $script:guest = 'everyone'
            $b2 = Save-HUTenantBackup -TenantKey 'T1' -Settings ([pscustomobject]@{}) -Root $Root
            $rows = @(Compare-HUBackups -FolderA $b1.Folder -FolderB $b2.Folder)
            ($rows | Where-Object Id -eq 'authorizationPolicy').Aenderung | Should -Be 'Einstellungen geaendert'
            ($rows | Where-Object Id -eq 'n1').Aenderung | Should -Be 'gleich'
            $r = $rows | Where-Object Id -eq 'authorizationPolicy'
            (@(Get-HUBackupItemDiff $r.FileA $r.FileB) | Where-Object Einstellung -eq 'allowInvitesFrom').T1 | Should -Be 'everyone'
        }
    }
    It '048 B1: gleichnamige Einstellungen (Computer/Benutzer) - Aenderung an einer bleibt sichtbar (Verlauf und Tenant-Vergleich)' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:entraRoot } {
            param($Root)
            $dv = { param($cls, $en) [pscustomobject]@{ enabled = $en; definition = [pscustomobject]@{ displayName = 'Startseite festlegen'; classType = $cls; categoryPath = '\Edge' } } }
            $mk = { param($u) [pscustomobject]@{ id = 'g1'; displayName = 'Edge'; definitionValues = @((& $dv 'machine' $true), (& $dv 'user' $u)) } }
            $oa = & $mk $true; $ob = & $mk $false
            (Get-HUCompareHash $oa) | Should -Not -Be (Get-HUCompareHash $ob)
            $m = ConvertTo-HUFlatMap $oa
            $m.Keys | Should -Contain 'definitionValues[Startseite festlegen#2].enabled'
            # Verlauf
            $a = Join-Path $Root 'kol-alt'; $b = Join-Path $Root 'kol-neu'
            New-Item -ItemType Directory -Path (Join-Path $a 'A'), (Join-Path $b 'A') -Force | Out-Null
            Write-HUBackupJson (Join-Path $a 'A\e.json') $oa; Write-HUBackupJson (Join-Path $b 'A\e.json') $ob
            Write-HUBackupJson (Join-Path $a 'index.json') ([pscustomobject]@{ Errors = 0; Complete = $true; FailedTypes = @(); Types = @('Administrative Vorlage'); Items = @([pscustomobject]@{ Typ = 'Administrative Vorlage'; Name = 'Edge'; Id = 'g1'; File = 'A\e.json'; Hash = (Get-HUCompareHash $oa); AHash = '' }) })
            Write-HUBackupJson (Join-Path $b 'index.json') ([pscustomobject]@{ Errors = 0; Complete = $true; FailedTypes = @(); Types = @('Administrative Vorlage'); Items = @([pscustomobject]@{ Typ = 'Administrative Vorlage'; Name = 'Edge'; Id = 'g1'; File = 'A\e.json'; Hash = (Get-HUCompareHash $ob); AHash = '' }) })
            (@(Compare-HUBackups -FolderA $a -FolderB $b))[0].Aenderung | Should -Be 'Einstellungen geaendert'
            # Tenant-Vergleich: auch wenn die zwei gleichnamigen in anderer Reihenfolge kommen und eine geaendert ist
            $oc = [pscustomobject]@{ id = 'g1'; displayName = 'Edge'; definitionValues = @((& $dv 'user' $false), (& $dv 'machine' $true)) }
            $rows = @([pscustomobject]@{ Tenant = 'A'; Typ = 'Administrative Vorlage'; Name = 'Edge'; Id = 'g1'; Hash = (Get-HUCompareHashNeutral $oa); Copy = ''; Info = ''; Obj = $oa },
                [pscustomobject]@{ Tenant = 'B'; Typ = 'Administrative Vorlage'; Name = 'Edge'; Id = 'g1'; Hash = (Get-HUCompareHashNeutral $oc); Copy = ''; Info = ''; Obj = $oc })
            (@(Get-HUCompareMatrix -Rows $rows -Keys @('A', 'B')))[0].Status | Should -Be 'ueberall, Einstellungen abweichend'
        }
    }
    It 'Tenant-Vergleich: nur andere Reihenfolge oder andere Kennungen ist nicht abweichend, anderer Wert schon' {
        InModuleScope HU.Intune {
            $mk = { param($t, $list, $guest, $flag) $o = [pscustomobject]@{ id = 'authorizationPolicy'; guestUserRoleId = $guest; allowInvitesFrom = $flag; permissionGrantPolicyIdsAssignedToDefaultUserRole = $list }
                [pscustomobject]@{ Tenant = $t; Typ = 'Entra-Einstellung'; Name = 'Autorisierungsrichtlinie'; Id = 'authorizationPolicy'; Hash = (Get-HUCompareHashNeutral $o); Copy = ''; Info = ''; Obj = $o } }
            $rows = @((& $mk 'A' @('p1', 'p2') '11111111-1111-1111-1111-111111111111' 'everyone'), (& $mk 'B' @('p2', 'p1') '22222222-2222-2222-2222-222222222222' 'everyone'))
            $m = @(Get-HUCompareMatrix -Rows $rows -Keys @('A', 'B'))
            $m[0].Status | Should -Be 'ueberall'
            $rows2 = @((& $mk 'A' @('p1') '11111111-1111-1111-1111-111111111111' 'everyone'), (& $mk 'B' @('p1') '11111111-1111-1111-1111-111111111111' 'none'))
            (@(Get-HUCompareMatrix -Rows $rows2 -Keys @('A', 'B')))[0].Status | Should -Be 'ueberall, Einstellungen abweichend'
        }
    }
    It 'Verlauf: nur andere Reihenfolge einer einfachen Liste ist keine Aenderung; langer Text mit Aenderung hinten schon' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:entraRoot } {
            param($Root)
            $a = Join-Path $Root 'ord-alt'; $b = Join-Path $Root 'ord-neu'
            New-Item -ItemType Directory -Path (Join-Path $a 'E'), (Join-Path $b 'E') -Force | Out-Null
            $long = 'x' * 250
            $oa = [pscustomobject]@{ id = 'authorizationPolicy'; permissionGrantPolicyIdsAssignedToDefaultUserRole = @('p1', 'p2'); note = $long + 'A' }
            $ob = [pscustomobject]@{ id = 'authorizationPolicy'; permissionGrantPolicyIdsAssignedToDefaultUserRole = @('p2', 'p1'); note = $long + 'A' }
            $oc = [pscustomobject]@{ id = 'oma'; v = $long + 'A' }
            $od = [pscustomobject]@{ id = 'oma'; v = $long + 'B' }
            Write-HUBackupJson (Join-Path $a 'E\ap.json') $oa; Write-HUBackupJson (Join-Path $b 'E\ap.json') $ob
            Write-HUBackupJson (Join-Path $a 'E\om.json') $oc; Write-HUBackupJson (Join-Path $b 'E\om.json') $od
            foreach ($pair in @(@($a, $oa, $oc), @($b, $ob, $od))) {
                Write-HUBackupJson (Join-Path $pair[0] 'index.json') ([pscustomobject]@{ Errors = 0; Complete = $true; FailedTypes = @(); Types = @('Entra-Einstellung', 'Konfiguration'); Items = @(
                            [pscustomobject]@{ Typ = 'Entra-Einstellung'; Name = 'Autorisierungsrichtlinie'; Id = 'authorizationPolicy'; File = 'E\ap.json'; Hash = (Get-HUCompareHash $pair[1]); AHash = '' }
                            [pscustomobject]@{ Typ = 'Konfiguration'; Name = 'OMA'; Id = 'oma'; File = 'E\om.json'; Hash = (Get-HUCompareHash $pair[2]); AHash = '' }) })
            }
            $rows = @(Compare-HUBackups -FolderA $a -FolderB $b)
            ($rows | Where-Object Id -eq 'authorizationPolicy').Aenderung | Should -Be 'gleich'
            ($rows | Where-Object Id -eq 'oma').Aenderung | Should -Be 'Einstellungen geaendert'
            @(Get-HUBackupItemDiff -FileA (Join-Path $a 'E\om.json') -FileB (Join-Path $b 'E\om.json')).Count | Should -Be 1
        }
    }
    It 'Administrative Vorlage: andere Reihenfolge der Werte ist keine Aenderung, anderer Wert schon' {
        InModuleScope HU.Intune {
            $pv = { param($l, $v) [pscustomobject]@{ value = $v; presentation = [pscustomobject]@{ label = $l; spin = $true } } }
            $mk = { param($vals) [pscustomobject]@{ id = 'g1'; displayName = 'Zeitsync'; definitionValues = @([pscustomobject]@{ enabled = $true; definition = [pscustomobject]@{ displayName = 'Configure Windows NTP Client'; classType = 'machine' }; presentationValues = $vals }) } }
            $a = & $mk @((& $pv 'EventLogFlags' 0), (& $pv 'Type' 'NT5DS'), (& $pv 'SpecialPollInterval' 1024))
            $b = & $mk @((& $pv 'SpecialPollInterval' 1024), (& $pv 'EventLogFlags' 0), (& $pv 'Type' 'NT5DS'))
            $c = & $mk @((& $pv 'SpecialPollInterval' 3600), (& $pv 'EventLogFlags' 0), (& $pv 'Type' 'NT5DS'))
            (Get-HUCompareHash $a) | Should -Be (Get-HUCompareHash $b)
            (Get-HUCompareHash $a) | Should -Not -Be (Get-HUCompareHash $c)
            $ma = ConvertTo-HUFlatMap $a; $mb = ConvertTo-HUFlatMap $b; $mc = ConvertTo-HUFlatMap $c
            @(Get-HUCompareDiff @{ A = $ma; B = $mb } @('A', 'B')).Count | Should -Be 0
            $d = @(Get-HUCompareDiff @{ A = $ma; B = $mc } @('A', 'B'))
            $d.Count | Should -Be 1
            $ma.Keys | Should -Contain 'definitionValues[Configure Windows NTP Client].presentationValues[SpecialPollInterval].value'
        }
    }
    It 'Defender-Connector: lastHeartbeatDateTime ist keine Aenderung, auch gegen aeltere Staende' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:entraRoot } {
            param($Root)
            $a = Join-Path $Root 'hb-alt'; $b = Join-Path $Root 'hb-neu'
            New-Item -ItemType Directory -Path (Join-Path $a 'D'), (Join-Path $b 'D') -Force | Out-Null
            $oa = [pscustomobject]@{ id = 'd1'; partnerState = 'enabled'; lastHeartbeatDateTime = '2026-10-22T04:51:20Z' }
            $ob = [pscustomobject]@{ id = 'd1'; partnerState = 'enabled'; lastHeartbeatDateTime = '2026-10-23T04:55:24Z' }
            $oc = [pscustomobject]@{ id = 'd2'; partnerState = 'enabled'; lastHeartbeatDateTime = '2026-10-22T04:51:20Z' }
            $od = [pscustomobject]@{ id = 'd2'; partnerState = 'unavailable'; lastHeartbeatDateTime = '2026-10-23T04:55:24Z' }
            Write-HUBackupJson (Join-Path $a 'D\d1.json') $oa; Write-HUBackupJson (Join-Path $b 'D\d1.json') $ob
            Write-HUBackupJson (Join-Path $a 'D\d2.json') $oc; Write-HUBackupJson (Join-Path $b 'D\d2.json') $od
            # alter Stand: Fingerabdruck mit Zeitstempel (wie vor dem Fix)
            $old = { param($o) $j = $o | ConvertTo-Json -Compress; "alt-$($j.GetHashCode())" }
            Write-HUBackupJson (Join-Path $a 'index.json') ([pscustomobject]@{ Errors = 0; Complete = $true; FailedTypes = @(); Types = @('Defender-Connector'); Items = @(
                        [pscustomobject]@{ Typ = 'Defender-Connector'; Name = 'd1'; Id = 'd1'; File = 'D\d1.json'; Hash = (& $old $oa); AHash = '' }
                        [pscustomobject]@{ Typ = 'Defender-Connector'; Name = 'd2'; Id = 'd2'; File = 'D\d2.json'; Hash = (& $old $oc); AHash = '' }) })
            Write-HUBackupJson (Join-Path $b 'index.json') ([pscustomobject]@{ Errors = 0; Complete = $true; FailedTypes = @(); Types = @('Defender-Connector'); Items = @(
                        [pscustomobject]@{ Typ = 'Defender-Connector'; Name = 'd1'; Id = 'd1'; File = 'D\d1.json'; Hash = (Get-HUCompareHash $ob); AHash = '' }
                        [pscustomobject]@{ Typ = 'Defender-Connector'; Name = 'd2'; Id = 'd2'; File = 'D\d2.json'; Hash = (Get-HUCompareHash $od); AHash = '' }) })
            $rows = @(Compare-HUBackups -FolderA $a -FolderB $b)
            ($rows | Where-Object Id -eq 'd1').Aenderung | Should -Be 'gleich'
            ($rows | Where-Object Id -eq 'd2').Aenderung | Should -Be 'Einstellungen geaendert'
            (Get-HUCompareHash $oa) | Should -Be (Get-HUCompareHash $ob)
        }
    }
    It 'Backup-Dateinamen eindeutig, auch bei gleichem langem Namen und gleichem Kennungs-Anfang' {
        InModuleScope HU.Intune {
            $u = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
            $long = 'Unbekannte Rolle eb1d8c34-acf5-460d-8424-c1fa6fbdb85 - Microsoft '
            $r1 = Get-HUBackupRelPath $u 'Entra-Rollenzuweisung' ($long + 'Office 365 Portal') 'abcdefgh-1111'
            $r2 = Get-HUBackupRelPath $u 'Entra-Rollenzuweisung' ($long + 'Rights Management Services') 'abcdefgh-2222'
            $r3 = Get-HUBackupRelPath $u 'Entra-Rollenzuweisung' ($long + 'Rights Management Services') 'abcdefgh-2222'
            $r1 | Should -Not -Be $r2
            $r2 | Should -Match 'abcdefgh-2222\.json$'
            $r3 | Should -Match '_2\.json$'
            Get-HUBackupRelPath $u 'Compliance' 'Win' 'c1234567890' | Should -Be 'Compliance\Win__c1234567.json'
        }
    }
    It 'Rollenzuweisung: wechselnde Benutzerdaten des Mitglieds (Lizenzen, Plaene) gelten nicht als Aenderung' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:entraRoot } {
            param($Root)
            $a = Join-Path $Root 'ra-alt'; $b = Join-Path $Root 'ra-neu'
            New-Item -ItemType Directory -Path (Join-Path $a 'R'), (Join-Path $b 'R') -Force | Out-Null
            $mk = { param($plan, $upn) [pscustomobject]@{ id = 'ra1'; roleDefinitionId = 'r1'; principalId = 'u1'; directoryScopeId = '/'
                    principal = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.user'; id = 'u1'; displayName = 'Admin'; userPrincipalName = $upn; assignedPlans = @([pscustomobject]@{ service = $plan; capabilityStatus = 'Enabled' }) } } }
            $oa = & $mk 'exchange' 'a@x'; $ob = & $mk 'SharePoint' 'a@x'; $oc = & $mk 'SharePoint' 'b@x'
            Write-HUBackupJson (Join-Path $a 'R\ra.json') $oa; Write-HUBackupJson (Join-Path $a 'R\ra2.json') $oa; Write-HUBackupJson (Join-Path $b 'R\ra.json') $ob; Write-HUBackupJson (Join-Path $b 'R\rc.json') $oc
            Write-HUBackupJson (Join-Path $a 'index.json') ([pscustomobject]@{ Errors = 0; Complete = $true; FailedTypes = @(); Types = @('Entra-Rollenzuweisung'); Items = @(
                        [pscustomobject]@{ Typ = 'Entra-Rollenzuweisung'; Name = 'GA - a'; Id = 'ra1'; File = 'R\ra.json'; Hash = (Get-HUCompareHash $oa); AHash = '' }
                        [pscustomobject]@{ Typ = 'Entra-Rollenzuweisung'; Name = 'GA - c'; Id = 'ra2'; File = 'R\ra2.json'; Hash = (Get-HUCompareHash $oa); AHash = '' }) })
            Write-HUBackupJson (Join-Path $b 'index.json') ([pscustomobject]@{ Errors = 0; Complete = $true; FailedTypes = @(); Types = @('Entra-Rollenzuweisung'); Items = @(
                        [pscustomobject]@{ Typ = 'Entra-Rollenzuweisung'; Name = 'GA - a'; Id = 'ra1'; File = 'R\ra.json'; Hash = (Get-HUCompareHash $ob); AHash = '' }
                        [pscustomobject]@{ Typ = 'Entra-Rollenzuweisung'; Name = 'GA - c'; Id = 'ra2'; File = 'R\rc.json'; Hash = (Get-HUCompareHash $oc); AHash = '' }) })
            $rows = @(Compare-HUBackups -FolderA $a -FolderB $b)
            ($rows | Where-Object Id -eq 'ra1').Aenderung | Should -Be 'gleich'
            # anderes Mitglied bleibt eine Aenderung
            ($rows | Where-Object Id -eq 'ra2').Aenderung | Should -Be 'Einstellungen geaendert'
            # Detailansicht ohne Benutzerdaten
            @(Get-HUBackupItemDiff -FileA (Join-Path $a 'R\ra.json') -FileB (Join-Path $b 'R\ra.json')).Count | Should -Be 0
            # gekuerztes Mitglied: nur Kennung, Art, Namen
            $t = ConvertTo-HURoleAsgComparable $oa
            @($t.principal.PSObject.Properties.Name | Sort-Object) -join ',' | Should -Be '@odata.type,displayName,id,userPrincipalName'
            $oa.principal.PSObject.Properties['assignedPlans'] | Should -Not -BeNullOrEmpty
            # andere Objekte unveraendert
            $x = [pscustomobject]@{ id = 'p'; displayName = 'Pol' }
            [object]::ReferenceEquals((ConvertTo-HURoleAsgComparable $x), $x) | Should -BeTrue
        }
    }
    It 'aelterer Stand ohne Entra-Arten: "erstmals gesichert" statt "neu"; Listen ueber Name bzw. sprechende Kennung' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:entraRoot } {
            param($Root)
            $a = Join-Path $Root 'alt'; $b = Join-Path $Root 'neu'
            New-Item -ItemType Directory -Path $a, $b -Force | Out-Null
            Write-HUBackupJson (Join-Path $a 'index.json') ([pscustomobject]@{ Errors = 0; Complete = $true; FailedTypes = @(); Items = @([pscustomobject]@{ Typ = 'Compliance'; Name = 'Win'; Id = 'c1'; File = ''; Hash = 'h'; AHash = '' }) })
            Write-HUBackupJson (Join-Path $b 'index.json') ([pscustomobject]@{ Errors = 0; Complete = $true; FailedTypes = @(); Types = @('Compliance', 'Entra-Einstellung'); Items = @(
                        [pscustomobject]@{ Typ = 'Compliance'; Name = 'Win'; Id = 'c1'; File = ''; Hash = 'h'; AHash = '' }
                        [pscustomobject]@{ Typ = 'Compliance'; Name = 'iOS'; Id = 'c2'; File = ''; Hash = 'h'; AHash = '' }
                        [pscustomobject]@{ Typ = 'Entra-Einstellung'; Name = 'Autorisierungsrichtlinie'; Id = 'authorizationPolicy'; File = ''; Hash = 'h'; AHash = '' }) })
            $rows = @(Compare-HUBackups -FolderA $a -FolderB $b)
            ($rows | Where-Object Id -eq 'authorizationPolicy').Aenderung | Should -Be 'erstmals gesichert'
            ($rows | Where-Object Id -eq 'c2').Aenderung | Should -Be 'neu'
            # umgekehrt: Art im neueren Stand nicht mehr gesichert
            ((@(Compare-HUBackups -FolderA $b -FolderB $a)) | Where-Object Id -eq 'authorizationPolicy').Aenderung | Should -Be 'nicht mehr gesichert'
            $m = ConvertTo-HUFlatMap ([pscustomobject]@{ values = @([pscustomobject]@{ name = 'LockoutThreshold'; value = '10' }); authenticationMethodConfigurations = @([pscustomobject]@{ id = 'Fido2'; state = 'enabled' }, [pscustomobject]@{ id = '0e1d6a7b-1111-2222-3333-444444444444'; state = 'x' }) })
            $m['values[LockoutThreshold].value'] | Should -Be '10'
            $m['authenticationMethodConfigurations[Fido2].state'] | Should -Be 'enabled'
            $m['authenticationMethodConfigurations[1].state'] | Should -Be 'x'
        }
    }
    It 'weitere Intune-Arten: Zuweisungen per expand bzw. je Eintrag, Teil-Listen, eingebaute ausgelassen, nicht verfuegbar = kein Fehler' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:entraRoot } {
            param($Root)
            $g = { param($id) [pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = $id } } }
            Mock Get-HUIntuneGraphAll {
                switch -Wildcard ($Endpoint) {
                    '/deviceAppManagement/iosManagedAppProtections*' { return @([pscustomobject]@{ id = 'p1'; displayName = 'iOS MAM'; apps = @([pscustomobject]@{ id = 'a' }); assignments = @(& $g 'g1') }) }
                    '/deviceAppManagement/windowsManagedAppProtections*' { $ex = New-Object System.Exception('Graph GET: 400 Bad Request'); $ex.Data['StatusCode'] = 400; throw $ex }
                    '/deviceManagement/intents' { return @([pscustomobject]@{ id = 'i1'; displayName = 'BitLocker alt' }) }
                    '/deviceManagement/intents/i1/settings' { return @([pscustomobject]@{ definitionId = 'd1'; valueJson = 'true' }) }
                    '/deviceManagement/intents/i1/assignments' { return @(& $g 'g2') }
                    '/deviceManagement/roleScopeTags' { return @([pscustomobject]@{ id = '0'; displayName = 'Default'; isBuiltIn = $true }, [pscustomobject]@{ id = '1'; displayName = 'Schule A'; isBuiltIn = $false }) }
                    '/deviceManagement/roleScopeTags/1/assignments' { return @() }
                    '/deviceManagement/roleDefinitions' { return @([pscustomobject]@{ id = 'r0'; displayName = 'Help Desk Operator'; isBuiltIn = $true }) }
                    default { return @() }
                }
            }
            Mock Invoke-HUIntuneGraph { [pscustomobject]@{ id = 'x' } }
            $b = Save-HUTenantBackup -TenantKey 'T3' -Settings ([pscustomobject]@{}) -Root $Root -Types @('App-Schutz', 'Endpunktsicherheit (alt)', 'Bereichsmarkierung', 'Intune-Rolle')
            $b.Complete | Should -BeTrue
            $ix = Read-HUBackupJson (Join-Path $b.Folder 'index.json')
            $p = $ix.Items | Where-Object Id -eq 'p1'
            $p.Typ | Should -Be 'App-Schutz'; $p.AHash | Should -Match 'g1'
            $i = $ix.Items | Where-Object Id -eq 'i1'
            $i.AHash | Should -Match 'g2'
            (Read-HUBackupJson (Join-Path $b.Folder $i.File)).settings[0].definitionId | Should -Be 'd1'
            @($ix.Items | Where-Object Typ -eq 'Bereichsmarkierung').Name | Should -Be @('Schule A')
            @($ix.Items | Where-Object Typ -eq 'Intune-Rolle').Count | Should -Be 0
            @($ix.Types) | Should -Contain 'Intune-Rolle'
            @($ix.FailedTypes).Count | Should -Be 0
        }
    }
    It 'Tenant-Vergleich: weitere Arten und Entra-Einstellungen, GUIDs zaehlen nicht, fehlendes Recht = nicht lesbar' {
        InModuleScope HU.Intune {
            Mock Write-HULog { }
            Mock Invoke-HUIntuneGraph {
                switch -Wildcard ($Endpoint) {
                    '/policies/authorizationPolicy' { return [pscustomobject]@{ id = 'authorizationPolicy'; allowInvitesFrom = $(if ($TenantKey -eq 'A') { 'everyone' } else { 'adminsAndGuestInviters' }) } }
                    '/policies/identitySecurityDefaultsEnforcementPolicy' { $ex = New-Object System.Exception('Graph GET: 403'); $ex.Data['StatusCode'] = 403; throw $ex }
                    default { return [pscustomobject]@{ id = 'x' } }
                }
            }
            Mock Get-HUIntuneGraphAll {
                switch -Wildcard ($Endpoint) {
                    '/deviceManagement/assignmentFilters*' { return @([pscustomobject]@{ id = $(if ($TenantKey -eq 'A') { '11111111-1111-1111-1111-111111111111' } else { '22222222-2222-2222-2222-222222222222' }); displayName = 'Nur Windows'; rule = '(device.osVersion -startsWith "10")' }) }
                    '/domains' { return @([pscustomobject]@{ id = "$TenantKey.example" }) }
                    default { return @() }
                }
            }
            $rows = @(foreach ($k in 'A', 'B') { Get-HUCompareInventory -TenantKey $k -Settings ([pscustomobject]@{}) -Types @('Zuweisungsfilter', 'Entra-Einstellung', 'Domain') })
            $m = @(Get-HUCompareMatrix $rows @('A', 'B'))
            $f = $m | Where-Object { $_.Typ -eq 'Zuweisungsfilter' }
            $f.Status | Should -Be 'ueberall'
            $f.Copy | Should -BeNullOrEmpty
            @($f.Items)[0].Obj.rule | Should -Match 'startsWith'
            ($m | Where-Object { $_.Name -eq 'Autorisierungsrichtlinie' }).Status | Should -Match 'Einstellungen abweichend'
            ($m | Where-Object { $_.Name -eq 'Sicherheitsstandards' }) | Should -BeNullOrEmpty
            @($rows | Where-Object { $_.PSObject.Properties['Error'] -and $_.Error -match 'Policy.Read.All' }).Count | Should -Be 2
            @($m | Where-Object Typ -eq 'Domain').Count | Should -Be 0
        }
    }

    It 'Entra-Rest: eingebaute ausgelassen, Rollenzuweisung mit Rollen- und Mitgliedsname, optionales Recht ohne Warnung' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:entraRoot } {
            param($Root)
            $script:warn = @()
            Mock Write-HULog { if ($Level -eq 'WARN') { $script:warn += $Message } }
            Mock Get-HUIntuneGraphAll {
                switch -Wildcard ($Endpoint) {
                    '/policies/authenticationStrengthPolicies' { return @([pscustomobject]@{ id = 'b'; displayName = 'MFA'; policyType = 'builtIn' }, [pscustomobject]@{ id = 'c'; displayName = 'Lehrer-MFA'; policyType = 'custom' }) }
                    '/policies/permissionGrantPolicies' { return @([pscustomobject]@{ id = 'microsoft-user-default-low'; displayName = 'Standard' }, [pscustomobject]@{ id = 'eigen'; displayName = 'Eigene' }) }
                    '/roleManagement/directory/roleDefinitions?*' { return @([pscustomobject]@{ id = '62e9'; displayName = 'Global Administrator' }) }
                    '/roleManagement/directory/roleAssignments*' { return @([pscustomobject]@{ id = 'ra1'; roleDefinitionId = '62e9'; directoryScopeId = '/'; principal = [pscustomobject]@{ userPrincipalName = 'admin@schule.example' } }, [pscustomobject]@{ id = 'ra2'; roleDefinitionId = 'eb1d'; directoryScopeId = '/'; principal = [pscustomobject]@{ displayName = 'Dienst A' } }, [pscustomobject]@{ id = 'ra3'; roleDefinitionId = 'zz99'; directoryScopeId = '/'; principal = [pscustomobject]@{ displayName = 'Dienst B' } }) }
                    '/directoryRoleTemplates' { return @([pscustomobject]@{ id = '62e9'; displayName = 'Vorlage GA' }, [pscustomobject]@{ id = 'eb1d'; displayName = 'Altrolle' }) }
                    '/groupLifecyclePolicies' { $ex = New-Object System.Exception('Graph GET: 403'); $ex.Data['StatusCode'] = 403; throw $ex }
                    default { return @() }
                }
            }
            Mock Invoke-HUIntuneGraph { [pscustomobject]@{ id = 'x' } }
            $b = Save-HUTenantBackup -TenantKey 'T4' -Settings ([pscustomobject]@{}) -Root $Root -Types @('Authentifizierungsstaerke', 'Zustimmungsrichtlinie', 'Entra-Rollenzuweisung', 'Gruppen-Ablauf', 'Dienst-Einstellung')
            $ix = Read-HUBackupJson (Join-Path $b.Folder 'index.json')
            @($ix.Items | Where-Object Typ -eq 'Authentifizierungsstaerke').Name | Should -Be @('Lehrer-MFA')
            @($ix.Items | Where-Object Typ -eq 'Zustimmungsrichtlinie').Name | Should -Be @('Eigene')
            @($ix.Items | Where-Object Typ -eq 'Entra-Rollenzuweisung' | ForEach-Object Name | Sort-Object) | Should -Be @('Altrolle - Dienst A', 'Global Administrator - admin@schule.example', 'Unbekannte Rolle zz99 - Dienst B')
            @($ix.Items | Where-Object Typ -eq 'Dienst-Einstellung').Count | Should -Be 2
            @($ix.FailedTypes) | Should -Contain 'Gruppen-Ablauf'
            @($b.MissingPerms).Count | Should -Be 0
            @($script:warn).Count | Should -Be 0
            $b.Complete | Should -BeTrue
        }
    }
    It 'anderer Lesefehler zaehlt als Fehler (Stand unvollstaendig), 403 erkannt auch am Text' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:entraRoot } {
            param($Root)
            Mock Get-HUIntuneGraphAll { if ($Endpoint -eq '/identity/conditionalAccess/namedLocations') { throw 'Graph GET: 500 Serverfehler' }; return @() }
            Mock Invoke-HUIntuneGraph { [pscustomobject]@{ id = 'x' } }
            $b = Save-HUTenantBackup -TenantKey 'T2' -Settings ([pscustomobject]@{}) -Root $Root
            $b.Complete | Should -BeFalse
            $b.Errors | Should -Be 1
            Test-HUGraphForbidden (New-Object System.Exception('Authorization_RequestDenied')) | Should -BeTrue
            Test-HUGraphForbidden (New-Object System.Exception('Graph GET: 404 nicht gefunden')) | Should -BeFalse
        }
    }
}

Describe 'Backup: Administrative Vorlagen' {
    BeforeAll { Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking }
    It 'liest Einstellungen getrennt (expand hoechstens 1 Ebene)' {
        InModuleScope HU.Intune {
            Mock Invoke-HUIntuneGraph { if ($Endpoint -match 'expand') { throw 'zu tief' }; [pscustomobject]@{ id = 'a1'; displayName = 'Zeitsync' } }
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -like '*/presentationValues*') { return @([pscustomobject]@{ value = 'pool.ntp.org'; presentation = [pscustomobject]@{ id = 'p1' } }) }
                @([pscustomobject]@{ id = 'v1'; enabled = $true; definition = [pscustomobject]@{ id = 'd1'; displayName = 'NTP' } })
            }
            $o = Get-HUCompareObject -TenantKey 't' -Settings ([pscustomobject]@{}) -Typ 'Administrative Vorlage' -Id 'a1'
            @($o.definitionValues).Count | Should -Be 1
            @($o.definitionValues)[0].presentationValues[0].presentation.id | Should -Be 'p1'
            Should -Invoke Get-HUIntuneGraphAll -ParameterFilter { $Endpoint -like '*/definitionValues?$expand=definition' }
            Should -Invoke Get-HUIntuneGraphAll -ParameterFilter { $Endpoint -like '*/definitionValues/v1/presentationValues?$expand=presentation' }
        }
    }
}

Describe 'Pruefbefunde 2.1.7' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking
        if (-not (Get-Command Write-HULog -ErrorAction SilentlyContinue)) { function global:Write-HULog { param($Message, $Level, $Tenant) } }
        $script:tmp = Join-Path ([IO.Path]::GetTempPath()) ("hu-217-" + [guid]::NewGuid().ToString('N').Substring(0, 6))
        New-Item -ItemType Directory -Path $script:tmp | Out-Null
    }
    AfterAll { Remove-Item -LiteralPath $script:tmp -Recurse -Force -ErrorAction SilentlyContinue }

    It 'H1: kaputte JSON wird erkannt und ersetzt die Sicherung nicht' {
        $f = Join-Path $script:tmp 'apps.json'
        Set-Content -LiteralPath "$f.bak" -Value '{"apps":[{"Name":"gut"}]}' -Encoding UTF8
        Set-Content -LiteralPath $f -Value '{"apps":[{"Name":' -Encoding UTF8
        (Read-HUJsonFileChecked $f).Error | Should -Not -BeNullOrEmpty
        (Read-HUJsonFileChecked (Join-Path $script:tmp 'fehlt.json')).Error | Should -BeNullOrEmpty
        Write-HUJsonFile -Path $f -Object ([pscustomobject]@{ apps = @() }) -Backup
        (Get-Content -LiteralPath "$f.bak" -Raw) | Should -Match 'gut'
    }
    It 'H2: nichts lesbar -> kein Stand, Fehler; unvollstaendige Staende verdraengen keine vollstaendigen' {
        InModuleScope HU.Intune -Parameters @{ Root = (Join-Path $script:tmp 'bak') } {
            param($Root)
            Mock Get-HUIntuneGraphAll { throw '401' }
            { Save-HUTenantBackup -TenantKey 'T' -Settings ([pscustomobject]@{}) -Root $Root } | Should -Throw '*nichts lesbar*'
            @(Get-HUBackupList -Root $Root -TenantKey 'T').Count | Should -Be 0
            # 2 vollstaendige alt, 3 unvollstaendige neu, Keep 2 -> nichts Vollstaendiges loeschen
            $d = Join-Path $Root 'T'
            $mk = { param($n, $c) $p = Join-Path $d $n; New-Item -ItemType Directory -Path $p -Force | Out-Null; Write-HUBackupJson (Join-Path $p 'index.json') ([pscustomobject]@{ Errors = $(if ($c) { 0 } else { 3 }); Complete = $c; Items = @() }) }
            & $mk '2026-10-01_080000' $true; & $mk '2026-10-02_080000' $true
            & $mk '2026-10-03_080000' $false; & $mk '2026-10-04_080000' $false; & $mk '2026-10-05_080000' $false
            Remove-HUOldBackups -Root $Root -TenantKey 'T' -Keep 2 | Out-Null
            $left = @(Get-HUBackupList -Root $Root -TenantKey 'T')
            @($left | Where-Object Complete).Count | Should -Be 2
            ($left | Where-Object { -not $_.Complete } | Select-Object -First 1).Label | Should -Match 'unvollst'
        }
    }
    It 'Ablaufdatum: alte Staende und alte Sicherungen vor dem Zurueckschreiben gehen, der neueste vollstaendige bleibt' {
        InModuleScope HU.Intune -Parameters @{ Root = (Join-Path $script:tmp 'bakexp') } {
            param($Root)
            $d = Join-Path $Root 'T'
            $mk = { param($n, $c) $p = Join-Path $d $n; New-Item -ItemType Directory -Path $p -Force | Out-Null; Write-HUBackupJson (Join-Path $p 'index.json') ([pscustomobject]@{ Errors = $(if ($c) { 0 } else { 3 }); Complete = $c; Items = @() }) }
            & $mk '2025-01-01_080000' $true; & $mk '2025-02-01_080000' $true; & $mk '2026-10-01_080000' $true; & $mk '2025-03-01_080000' $false
            $pre = Join-Path $d '_vor-zurueckschreiben'; New-Item -ItemType Directory -Path $pre -Force | Out-Null
            $oldF = Join-Path $pre 'alt.json'; $newF = Join-Path $pre 'neu.json'
            Set-Content -LiteralPath $oldF -Value '{}'; Set-Content -LiteralPath $newF -Value '{}'
            (Get-Item -LiteralPath $oldF).LastWriteTime = [datetime]'2025-01-01'
            (Get-Item -LiteralPath $newF).LastWriteTime = [datetime]'2026-10-20'
            Remove-HUOldBackups -Root $Root -TenantKey 'T' -Keep 30 -MaxDays 365 -Now ([datetime]'2026-10-22') | Should -Be 4
            @(Get-HUBackupList -Root $Root -TenantKey 'T').Name | Should -Be @('2026-10-01_080000')
            Test-Path -LiteralPath $oldF | Should -BeFalse
            Test-Path -LiteralPath $newF | Should -BeTrue
            # 046 B4: die juengste Sicherung bleibt, auch wenn sie abgelaufen ist
            Remove-HUOldBackups -Root $Root -TenantKey 'T' -Keep 30 -MaxDays 1 -Now ([datetime]'2030-01-01') | Out-Null
            Test-Path -LiteralPath $newF | Should -BeTrue
            # alles abgelaufen: der neueste vollstaendige bleibt trotzdem
            Remove-HUOldBackups -Root $Root -TenantKey 'T' -Keep 30 -MaxDays 1 -Now ([datetime]'2030-01-01') | Out-Null
            @(Get-HUBackupList -Root $Root -TenantKey 'T').Count | Should -Be 1
            # 0 = kein Ablauf
            & $mk '2020-01-01_080000' $true
            Remove-HUOldBackups -Root $Root -TenantKey 'T' -Keep 30 -MaxDays 0 -Now ([datetime]'2030-01-01') | Should -Be 0
        }
    }
    It 'M2: Eintraege einer nicht gelesenen Art sind "unbekannt", nicht "geloescht"' {
        InModuleScope HU.Intune -Parameters @{ Root = (Join-Path $script:tmp 'cmp') } {
            param($Root)
            $a = Join-Path $Root 'A'; $b = Join-Path $Root 'B'
            New-Item -ItemType Directory -Path $a, $b -Force | Out-Null
            Write-HUBackupJson (Join-Path $a 'index.json') ([pscustomobject]@{ Errors = 0; Complete = $true; FailedTypes = @(); Items = @([pscustomobject]@{ Typ = 'Compliance'; Name = 'Win'; Id = 'c1'; File = ''; Hash = 'h'; AHash = '' }) })
            Write-HUBackupJson (Join-Path $b 'index.json') ([pscustomobject]@{ Errors = 1; Complete = $false; FailedTypes = @('Compliance'); Items = @() })
            (@(Compare-HUBackups -FolderA $a -FolderB $b))[0].Aenderung | Should -Match 'unbekannt'
        }
    }
    It 'M1: nicht lesbare Art im Vergleich = "?" statt "fehlt"' {
        $rows = @(
            [pscustomobject]@{ Tenant = 't1'; Typ = 'Compliance'; Name = 'Win'; Id = 'a'; Hash = ''; Copy = 'compliance' }
            [pscustomobject]@{ Tenant = 't2'; Typ = 'Compliance'; Name = ''; Id = ''; Hash = ''; Copy = ''; Error = '403' }
        )
        $m = @(Get-HUCompareMatrix $rows @('t1', 't2'))
        $m.Count | Should -Be 1
        $m[0].Missing.Count | Should -Be 0
        $m[0].Unknown | Should -Be @('t2')
        $m[0].Status | Should -Match 'nicht lesbar'
    }
    It 'M4: POST wird bei 502 nicht wiederholt, GET schon' {
        InModuleScope HU.Intune {
            Mock Get-GraphToken { 'tok' }
            Mock Start-Sleep { }
            Mock Invoke-HUGraphRaw { [pscustomobject]@{ IsError = $true; StatusCode = 502; ErrorMessage = '502 - Bad Gateway'; RetryAfter = 0 } }
            { Invoke-HUIntuneGraph -TenantKey t -Settings ([pscustomobject]@{}) -Endpoint '/x' -Method POST -Body @{ a = 1 } } | Should -Throw
            Should -Invoke Invoke-HUGraphRaw -Times 1 -Exactly
            { Invoke-HUIntuneGraph -TenantKey t -Settings ([pscustomobject]@{}) -Endpoint '/x' } | Should -Throw
            Should -Invoke Invoke-HUGraphRaw -Times 5 -Exactly
        }
    }
    It 'Fehler tragen den Statuscode' {
        InModuleScope HU.Intune {
            Mock Get-GraphToken { 'tok' }
            Mock Invoke-HUGraphRaw { [pscustomobject]@{ IsError = $true; StatusCode = 404; ErrorMessage = '404 - NotFound'; RetryAfter = 0 } }
            $code = 0
            try { Invoke-HUIntuneGraph -TenantKey t -Settings ([pscustomobject]@{}) -Endpoint '/x' } catch { $code = [int]$_.Exception.Data['StatusCode'] }
            $code | Should -Be 404
        }
    }
    It 'M5: haengender nextLink bricht mit Fehler ab statt Teilergebnis' {
        InModuleScope HU.Intune {
            Mock Invoke-HUIntuneGraph { [pscustomobject]@{ value = @(1); '@odata.nextLink' = 'https://graph/next' } }
            { Get-HUIntuneGraphAll -TenantKey t -Settings ([pscustomobject]@{}) -Endpoint '/x' } | Should -Throw '*unvollstaendig*'
        }
    }
    It 'H4: gleichnamige Gruppen - nicht raten, nicht entfernen' {
        InModuleScope HU.Intune {
            Mock Invoke-HUIntuneGraph { [pscustomobject]@{ value = @([pscustomobject]@{ id = 'g1'; displayName = 'Schueler' }, [pscustomobject]@{ id = 'g2'; displayName = 'Schueler' }) } }
            { Find-HUGroup -TenantKey t -Settings ([pscustomobject]@{}) -Name 'Schueler' } | Should -Throw '*2-mal*'
            $rows = @([pscustomobject]@{ Key = 'group|schueler'; GroupId = 'g1' }, [pscustomobject]@{ Key = 'group|schueler'; GroupId = 'g2' })
            { Assert-HUAssignmentKeysUnique -Rows $rows -Keys @('group|schueler') } | Should -Throw '*gleichnamige*'
            { Assert-HUAssignmentKeysUnique -Rows @($rows[0]) -Keys @('group|schueler') } | Should -Not -Throw
        }
    }
    It 'M7: Administrative Vorlage mit fehlenden Einstellungen gilt nicht als OK' {
        InModuleScope HU.Intune {
            Mock Invoke-HUIntuneGraph { if ($Endpoint -like '*/definitionValues') { throw '400' }; [pscustomobject]@{ id = 'neu' } }
            $o = [pscustomobject]@{ displayName = 'Zeit'; description = ''; definitionValues = @([pscustomobject]@{ enabled = $true; definition = [pscustomobject]@{ id = 'd1'; displayName = 'NTP' }; presentationValues = @() }) }
            { New-HUIntuneObject -TenantKey t -Settings ([pscustomobject]@{}) -Typ 'Administrative Vorlage' -Obj $o } | Should -Throw '*UNVOLLSTAENDIG*'
        }
    }
    It 'N5: Entra-Client-Secret wird im Protokoll maskiert' {
        Import-Module (Join-Path $script:AppRoot 'Core\HU.Logging.psm1') -Force -DisableNameChecking
        $s = 'abc8Q~' + ('Ab1_-.' * 6)
        Protect-LogMessage -Message "Secret: $s" | Should -Not -Match ([regex]::Escape($s))
    }
}
