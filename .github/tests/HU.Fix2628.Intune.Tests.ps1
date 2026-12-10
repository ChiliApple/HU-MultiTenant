#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests (Pester 5) zur Fix-Runde 2.6.28, Teil Intune und Katalog: Zeitlimits der Web-Aufrufe, Vollstaendigkeit der
    Sicherung und Aufbewahrung, gleichnamige Gruppen in der Analyse, Sicherungsordner der Windows-Updates, Ampel des
    Sicherheitskatalogs, Ablauf von Ausnahmen in UTC.
.NOTES
    Ohne Netz, ohne Oberflaeche, nur kuenstliche Daten. APPDATA und LOCALAPPDATA zeigen auf einen Temp-Ordner, bevor Module geladen werden.
    Aufruf: Invoke-Pester .github\tests\HU.Fix2628.Intune.Tests.ps1
#>

BeforeAll {
    Set-StrictMode -Version 1.0
    $script:AppRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:OldAppData = $env:APPDATA
    $script:OldLocalAppData = $env:LOCALAPPDATA
    $script:TestHome = Join-Path ([IO.Path]::GetTempPath()) ('HU-Fix2628-' + [guid]::NewGuid().ToString('N'))
    $env:APPDATA = Join-Path $script:TestHome 'appdata'
    $env:LOCALAPPDATA = Join-Path $script:TestHome 'localappdata'
    New-Item -ItemType Directory -Path $env:APPDATA, $env:LOCALAPPDATA -Force | Out-Null
    Import-Module (Join-Path $script:AppRoot 'Core\HU.Intune.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $script:AppRoot 'Core\HU.WinUpdate.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $script:AppRoot 'Core\HU.SecCatalog.psm1') -Force -DisableNameChecking
    if (-not (Get-Command Write-HULog -ErrorAction SilentlyContinue)) { function global:Write-HULog { param($Message, $Level, $Tenant) } }

    # Web-Aufrufe ohne Zeitlimit finden. Rueckgabe: Liste "Datei:Zeile" der Aufrufe ohne -TimeoutSec (direkt oder per Splat) bzw. mit 0.
    $script:FindNoTimeout = {
        param($Ast, [string]$Label)
        $out = @()
        $calls = $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in @('Invoke-WebRequest', 'Invoke-RestMethod', 'iwr', 'irm') }, $true)
        foreach ($c in $calls) {
            $el = @($c.CommandElements)
            $wert = $null
            for ($k = 0; $k -lt $el.Count; $k++) {
                if ($el[$k] -is [System.Management.Automation.Language.CommandParameterAst] -and $el[$k].ParameterName -eq 'TimeoutSec') {
                    $wert = $(if ($el[$k].Argument) { "$($el[$k].Argument.Extent.Text)" } elseif ($k + 1 -lt $el.Count) { "$($el[$k + 1].Extent.Text)" } else { '' })
                }
            }
            if ($null -eq $wert) {
                # Splat: Hashtabelle derselben Funktion mit Schluessel TimeoutSec (oder spaeter $p.TimeoutSec = ...)
                foreach ($sp in @($el | Where-Object { $_ -is [System.Management.Automation.Language.VariableExpressionAst] -and $_.Splatted })) {
                    $name = $sp.VariablePath.UserPath
                    $scope = $c.Parent
                    while ($scope -and -not ($scope -is [System.Management.Automation.Language.FunctionDefinitionAst])) { $scope = $scope.Parent }
                    if (-not $scope) { $scope = $Ast }
                    $asg = $scope.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)
                    foreach ($a in $asg) {
                        $left = $a.Left
                        if ($left -is [System.Management.Automation.Language.VariableExpressionAst] -and $left.VariablePath.UserPath -eq $name) {
                            foreach ($h in @($a.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true))) {
                                foreach ($kv in $h.KeyValuePairs) { if ("$($kv.Item1.Extent.Text)".Trim("'", '"') -eq 'TimeoutSec') { $wert = "$($kv.Item2.Extent.Text)" } }
                            }
                        }
                        elseif ($left -is [System.Management.Automation.Language.MemberExpressionAst] -and "$($left.Expression.Extent.Text)" -eq "`$$name" -and "$($left.Member.Extent.Text)".Trim("'", '"') -eq 'TimeoutSec') { $wert = "$($a.Right.Extent.Text)" }
                    }
                }
            }
            if ($null -eq $wert -or "$wert".Trim() -eq '0') { $out += ('{0}:{1}' -f $Label, $c.Extent.StartLineNumber) }
        }
        return $out
    }

    function script:New-HUFixErr([int]$Code, [string]$Text) {
        $ex = New-Object System.Exception($Text); $ex.Data['StatusCode'] = $Code
        return $ex
    }
    function script:New-HUFixRes([string]$Id, [string]$Status, [string]$Reason = '', $Complete = $true, [string]$Tenant = 'T1') {
        [pscustomobject]@{ Tenant = $Tenant; RuleId = $Id; Status = $Status; Reason = $Reason; Count = 0; Detail = ''; Complete = $Complete }
    }
}

AfterAll {
    $env:APPDATA = $script:OldAppData
    $env:LOCALAPPDATA = $script:OldLocalAppData
    Remove-Module HU.SecCatalog, HU.WinUpdate -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $script:TestHome -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Fix 2.6.28: Zeitlimit fuer jeden Web-Aufruf (Intune, Windows-Updates, Sicherheitskatalog)' {
    It 'jeder Invoke-RestMethod/Invoke-WebRequest traegt -TimeoutSec (direkt oder per Splat)' {
        $ohne = @()
        foreach ($rel in 'Core\HU.Intune.psm1', 'Core\HU.WinUpdate.psm1', 'Core\HU.SecCatalog.psm1') {
            $tok = $null; $err = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:AppRoot $rel), [ref]$tok, [ref]$err)
            $ohne += @(& $script:FindNoTimeout $ast $rel)
        }
        $ohne -join ', ' | Should -BeNullOrEmpty
    }
    It 'die Pruefung erkennt fehlende Zeitlimits und Splat mit Zeitlimit' {
        $src = @'
function A { Invoke-WebRequest -Uri 'https://example.invalid/a' -OutFile 'x' }
function B { Invoke-RestMethod -Uri 'https://example.invalid/b' -TimeoutSec 0 }
function C { $p = @{ Uri = 'https://example.invalid/c'; TimeoutSec = 30 }; Invoke-RestMethod @p }
function D { $q = @{ Uri = 'https://example.invalid/d' }; Invoke-RestMethod @q }
function E { $r = @{ Uri = 'https://example.invalid/e' }; $r.TimeoutSec = 10; Invoke-RestMethod @r }
function F { Invoke-WebRequest -Uri 'https://example.invalid/f' -TimeoutSec:15 }
'@
        $tok = $null; $err = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($src, [ref]$tok, [ref]$err)
        (@(& $script:FindNoTimeout $ast 'x') -join ',') | Should -Be 'x:1,x:2,x:4'
    }
    It 'Graph-Aufruf (Invoke-HUGraphRaw) sendet das Zeitlimit von 120 s' {
        InModuleScope HU.Intune {
            # eigene Funktion statt Mock: unter PowerShell 7 kommen die Parameter im Mock von Invoke-RestMethod nicht an
            $script:SeenTimeout = $null
            function script:Invoke-RestMethod {
                [CmdletBinding()]
                param($Uri, $Method, $Headers, [switch]$UseBasicParsing, $TimeoutSec, $Body, $ContentType)
                $script:SeenTimeout = $TimeoutSec
                [pscustomobject]@{ value = @() }
            }
            try { [void](Invoke-HUGraphRaw -Token 't' -Endpoint '/deviceManagement/deviceCategories') }
            finally { Remove-Item -Path 'function:script:Invoke-RestMethod' -ErrorAction SilentlyContinue }
            $script:SeenTimeout | Should -Be 120
            $script:HUDownloadTimeoutSec | Should -BeGreaterThan 120
        }
    }
}

Describe 'Fix 2.6.28: Sicherung gilt nur vollstaendig, wenn alles gelesen wurde' {
    BeforeAll { $script:BakRoot = Join-Path $script:TestHome 'bak' }
    It 'fehlendes Recht (403) bei einer weiteren Art: Stand unvollstaendig, Recht genannt' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:BakRoot } {
            param($Root)
            Mock Write-HULog { }
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -eq '/deviceManagement/assignmentFilters') { throw (New-Object System.Exception('Graph GET: 403 Forbidden')) }
                if ($Endpoint -eq '/deviceManagement/deviceCategories') { return @([pscustomobject]@{ id = 'k1'; displayName = 'Kategorie A' }) }
                return @()
            }
            $b = Save-HUTenantBackup -TenantKey 'T403' -Settings ([pscustomobject]@{}) -Root $Root -Types @('Zuweisungsfilter', 'Geraetekategorie')
            $b.Complete | Should -BeFalse
            $b.Errors | Should -Be 1
            @($b.MissingPerms) | Should -Be @('DeviceManagementConfiguration.Read.All')
            $ix = Read-HUBackupJson (Join-Path $b.Folder 'index.json')
            $ix.Complete | Should -BeFalse
            @($ix.FailedTypes) | Should -Contain 'Zuweisungsfilter'
            @(Get-HUBackupList -Root $Root -TenantKey 'T403')[0].Label | Should -Match 'unvollst'
        }
    }
    It 'Art gibt es im Tenant nicht (400/404): zaehlt nicht, Stand bleibt vollstaendig' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:BakRoot } {
            param($Root)
            Mock Write-HULog { }
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -eq '/deviceManagement/assignmentFilters') { $ex = New-Object System.Exception('Graph GET: 400 BadRequest'); $ex.Data['StatusCode'] = 400; throw $ex }
                if ($Endpoint -eq '/deviceManagement/windowsDriverUpdateProfiles') { $ex = New-Object System.Exception('Graph GET: 404 NotFound'); $ex.Data['StatusCode'] = 404; throw $ex }
                if ($Endpoint -eq '/deviceManagement/deviceCategories') { return @([pscustomobject]@{ id = 'k1'; displayName = 'Kategorie A' }) }
                return @()
            }
            $b = Save-HUTenantBackup -TenantKey 'T404' -Settings ([pscustomobject]@{}) -Root $Root -Types @('Zuweisungsfilter', 'Treiber-Update', 'Geraetekategorie')
            $b.Complete | Should -BeTrue
            $b.Errors | Should -Be 0
            @($b.MissingPerms).Count | Should -Be 0
        }
    }
    It 'optionales, bewusst nicht erteiltes Recht: nur Hinweis, Stand bleibt vollstaendig' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:BakRoot } {
            param($Root)
            Mock Write-HULog { }
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -eq '/groupLifecyclePolicies') { $ex = New-Object System.Exception('Graph GET: 403'); $ex.Data['StatusCode'] = 403; throw $ex }
                if ($Endpoint -eq '/deviceManagement/deviceCategories') { return @([pscustomobject]@{ id = 'k1'; displayName = 'Kategorie A' }) }
                return @()
            }
            $b = Save-HUTenantBackup -TenantKey 'TOPT' -Settings ([pscustomobject]@{}) -Root $Root -Types @('Gruppen-Ablauf', 'Geraetekategorie')
            $b.Complete | Should -BeTrue
            $b.Errors | Should -Be 0
        }
    }
    It 'Zuweisungen einer weiteren Art nicht lesbar (AHash ?): Eintrag gesichert, Stand unvollstaendig' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:BakRoot } {
            param($Root)
            Mock Write-HULog { }
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -eq '/deviceManagement/deviceComplianceScripts') { return @([pscustomobject]@{ id = 's1'; displayName = 'Skript A' }) }
                if ($Endpoint -eq '/deviceManagement/deviceComplianceScripts/s1/assignments') { throw (New-Object System.Exception('Graph GET: 500 Serverfehler')) }
                return @()
            }
            $b = Save-HUTenantBackup -TenantKey 'TASG' -Settings ([pscustomobject]@{}) -Root $Root -Types @('Compliance-Skript')
            $b.Complete | Should -BeFalse
            $b.Errors | Should -Be 1
            $ix = Read-HUBackupJson (Join-Path $b.Folder 'index.json')
            @($ix.Items | Where-Object Id -eq 's1').AHash | Should -Be '?'
            @($ix.FailedIds).Count | Should -Be 0
        }
    }
    It 'Zuweisungen einer Intune-Art nicht lesbar (AHash ?): Eintrag gesichert, Stand unvollstaendig' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:BakRoot } {
            param($Root)
            Mock Write-HULog { }
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -eq '/deviceManagement/deviceHealthScripts') { return @([pscustomobject]@{ id = 'r1'; displayName = 'Wartung A' }) }
                if ($Endpoint -eq '/deviceManagement/deviceHealthScripts/r1/assignments') { throw (New-Object System.Exception('Graph GET: 500 Serverfehler')) }
                return @()
            }
            Mock Invoke-HUIntuneGraph { [pscustomobject]@{ id = 'r1'; displayName = 'Wartung A'; description = ''; detectionScriptContent = 'QQ=='; runAsAccount = 'system' } }
            $b = Save-HUTenantBackup -TenantKey 'TWAR' -Settings ([pscustomobject]@{}) -Root $Root -Types @('Wartung')
            $b.Complete | Should -BeFalse
            $b.Errors | Should -Be 1
            $ix = Read-HUBackupJson (Join-Path $b.Folder 'index.json')
            @($ix.Items | Where-Object Id -eq 'r1').AHash | Should -Be '?'
            @($ix.FailedIds).Count | Should -Be 0
        }
    }
    It 'alles gelesen: Stand vollstaendig (Gegenprobe)' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:BakRoot } {
            param($Root)
            Mock Write-HULog { }
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -eq '/deviceManagement/deviceComplianceScripts') { return @([pscustomobject]@{ id = 's1'; displayName = 'Skript A' }) }
                return @()
            }
            $b = Save-HUTenantBackup -TenantKey 'TOK' -Settings ([pscustomobject]@{}) -Root $Root -Types @('Compliance-Skript')
            $b.Complete | Should -BeTrue
            $b.Errors | Should -Be 0
        }
    }
    It 'Aufbewahrung: ein Stand mit fehlendem Recht verdraengt den aelteren echten Vollstand nicht' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:BakRoot } {
            param($Root)
            Mock Write-HULog { }
            $old = Join-Path (Join-Path $Root 'TKEEP') '2020-01-01_080000'
            New-Item -ItemType Directory -Path $old -Force | Out-Null
            Write-HUBackupJson (Join-Path $old 'index.json') ([pscustomobject]@{ Errors = 0; Complete = $true; FailedTypes = @(); MissingPerms = @(); Items = @() })
            Mock Get-HUIntuneGraphAll {
                if ($Endpoint -eq '/deviceManagement/assignmentFilters') { $ex = New-Object System.Exception('Graph GET: 403'); $ex.Data['StatusCode'] = 403; throw $ex }
                if ($Endpoint -eq '/deviceManagement/deviceCategories') { return @([pscustomobject]@{ id = 'k1'; displayName = 'Kategorie A' }) }
                return @()
            }
            $b = Save-HUTenantBackup -TenantKey 'TKEEP' -Settings ([pscustomobject]@{}) -Root $Root -Types @('Zuweisungsfilter', 'Geraetekategorie')
            $b.Complete | Should -BeFalse
            Remove-HUOldBackups -Root $Root -TenantKey 'TKEEP' -Keep 1 | Should -Be 0
            $left = @(Get-HUBackupList -Root $Root -TenantKey 'TKEEP')
            $left.Count | Should -Be 2
            @($left | Where-Object Complete).Name | Should -Be @('2020-01-01_080000')
        }
    }
    It 'Aufbewahrung ohne vollstaendigen Stand: hoechstens Keep unvollstaendige, die aeltesten fallen weg' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:BakRoot } {
            param($Root)
            foreach ($tag in 1..5) {
                $d = Join-Path (Join-Path $Root 'TNURTEIL') ('2020-01-0{0}_080000' -f $tag)
                New-Item -ItemType Directory -Path $d -Force | Out-Null
                Write-HUBackupJson (Join-Path $d 'index.json') ([pscustomobject]@{ Errors = 1; Complete = $false; Items = @() })
            }
            Remove-HUOldBackups -Root $Root -TenantKey 'TNURTEIL' -Keep 2 | Should -Be 3
            @(Get-HUBackupList -Root $Root -TenantKey 'TNURTEIL').Name | Should -Be @('2020-01-05_080000', '2020-01-04_080000')
        }
    }
    It 'Aufbewahrung gemischt: Verhalten wie bisher' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:BakRoot } {
            param($Root)
            $plan = [ordered]@{ '2020-01-01_080000' = $true; '2020-01-02_080000' = $false; '2020-01-03_080000' = $false; '2020-01-04_080000' = $true; '2020-01-05_080000' = $false }
            foreach ($tk in 'TGEMISCHT1', 'TGEMISCHT2') {
                foreach ($n in $plan.Keys) {
                    $d = Join-Path (Join-Path $Root $tk) $n
                    New-Item -ItemType Directory -Path $d -Force | Out-Null
                    Write-HUBackupJson (Join-Path $d 'index.json') ([pscustomobject]@{ Errors = $(if ($plan[$n]) { 0 } else { 1 }); Complete = $plan[$n]; Items = @() })
                }
            }
            # Keep 1: der neueste vollstaendige bleibt, unvollstaendige nur, wenn neuer als er
            Remove-HUOldBackups -Root $Root -TenantKey 'TGEMISCHT1' -Keep 1 | Should -Be 3
            @(Get-HUBackupList -Root $Root -TenantKey 'TGEMISCHT1').Name | Should -Be @('2020-01-05_080000', '2020-01-04_080000')
            # Keep 3: weniger vollstaendige als Keep, nichts wird geloescht
            Remove-HUOldBackups -Root $Root -TenantKey 'TGEMISCHT2' -Keep 3 | Should -Be 0
            @(Get-HUBackupList -Root $Root -TenantKey 'TGEMISCHT2').Count | Should -Be 5
        }
    }
    It 'Aufbewahrung: vollstaendige Staende werden nie durch unvollstaendige verdraengt' {
        InModuleScope HU.Intune -Parameters @{ Root = $script:BakRoot } {
            param($Root)
            $plan = [ordered]@{ '2020-01-01_080000' = $true; '2020-01-02_080000' = $true }
            foreach ($tag in 3..7) { $plan[('2020-01-0{0}_080000' -f $tag)] = $false }
            foreach ($n in $plan.Keys) {
                $d = Join-Path (Join-Path $Root 'TVOLL') $n
                New-Item -ItemType Directory -Path $d -Force | Out-Null
                Write-HUBackupJson (Join-Path $d 'index.json') ([pscustomobject]@{ Errors = $(if ($plan[$n]) { 0 } else { 1 }); Complete = $plan[$n]; Items = @() })
            }
            Remove-HUOldBackups -Root $Root -TenantKey 'TVOLL' -Keep 2 | Should -Be 0
            $left = @(Get-HUBackupList -Root $Root -TenantKey 'TVOLL')
            @($left | Where-Object Complete).Name | Should -Be @('2020-01-02_080000', '2020-01-01_080000')
            $left.Count | Should -Be 7
        }
    }
}

Describe 'Fix 2.6.28: Analyse bricht bei gleichnamigen Gruppen ab' {
    It 'zwei Gruppen mit gleichem Namen: klare Meldung statt der ersten' {
        InModuleScope HU.Intune {
            Mock Invoke-HUIntuneGraph { [pscustomobject]@{ value = @([pscustomobject]@{ id = 'g1'; displayName = 'Klasse 1A' }, [pscustomobject]@{ id = 'g2'; displayName = 'Klasse 1A' }) } }
            Mock Get-HUIntuneGraphAll { @() }
            { Resolve-HUAssignmentTarget -TenantKey 't' -Settings ([pscustomobject]@{}) -Kind group -Name 'Klasse 1A' } | Should -Throw "*'Klasse 1A' gibt es 2-mal*"
            { Get-HUAssignmentReport -TenantKey 't' -Settings ([pscustomobject]@{}) -Kind group -Name 'Klasse 1A' } | Should -Throw '*eindeutig*'
        }
    }
    It 'eine Gruppe: wird verwendet wie bisher' {
        InModuleScope HU.Intune {
            Mock Invoke-HUIntuneGraph { [pscustomobject]@{ value = @([pscustomobject]@{ id = 'g1'; displayName = 'Klasse 1A' }) } }
            Mock Get-HUIntuneGraphAll { @() }
            $t = Resolve-HUAssignmentTarget -TenantKey 't' -Settings ([pscustomobject]@{}) -Kind group -Name 'Klasse 1A'
            $t.Groups['g1'] | Should -Be 'Klasse 1A'
            @($t.Groups.Keys).Count | Should -Be 1
        }
    }
}

Describe 'Fix 2.6.28: Sicherung vor Windows-Update-Aenderungen folgt APPDATA' {
    It 'ohne Root landet die Datei unter dem (umgelenkten) APPDATA' {
        $f = Save-HUWuBefore 'tfix' 'Update-Ring' ([pscustomobject]@{ id = 'r1' })
        try {
            $f | Should -BeLike ('{0}*' -f (Join-Path $env:APPDATA 'HU-MultiTenant\WinUpdates-vorher'))
            Test-Path -LiteralPath $f | Should -BeTrue
        } finally { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }   # auch bei Fehlschlag aufraeumen (sonst bliebe sie im echten Profil)
    }
    It 'Standardordner: APPDATA gesetzt -> darunter; APPDATA leer -> GetFolderPath (nur Pfad, nichts angelegt)' {
        InModuleScope HU.WinUpdate {
            $gesetzt = $env:APPDATA
            try {
                Get-HUWuBeforeRoot | Should -Be (Join-Path $gesetzt 'HU-MultiTenant\WinUpdates-vorher')
                $env:APPDATA = ''
                Get-HUWuBeforeRoot | Should -Be (Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'HU-MultiTenant\WinUpdates-vorher')
                $env:APPDATA = '   '
                Get-HUWuBeforeRoot | Should -Be (Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'HU-MultiTenant\WinUpdates-vorher')
            } finally { $env:APPDATA = $gesetzt }
        }
    }
}

Describe 'Fix 2.6.28: Ampel gelb bei Regeln, die wegen Recht oder Technik nicht pruefbar waren' {
    BeforeAll {
        $hand = @(InModuleScope HU.SecCatalog { Get-HUSecManualIds })
        $rules = @(Get-HUSecRules | Where-Object { $hand -notcontains "$($_.Id)" })
        $script:LowIds = @($rules | Where-Object { "$($_.Sev)" -in 'Mittel', 'Niedrig' } | ForEach-Object { "$($_.Id)" })
        $script:AnyIds = @($rules | ForEach-Object { "$($_.Id)" })
        $script:HandId = "$(@($hand)[0])"
    }
    It 'gruen ohne nicht pruefbare Regeln' {
        $l = Get-HUSecLight -Key 'T1' -Results @((New-HUFixRes $script:LowIds[0] 'OK'), (New-HUFixRes $script:LowIds[1] 'Ausnahme'))
        $l.Color | Should -Be 'Gruen'
        $l.NotCheckableTech | Should -Be 0
        $l.IncompleteOk | Should -Be 0
    }
    It 'gruen trotz Lizenz, nicht anwendbar, Manuell und Handpruefung' {
        $res = @(
            (New-HUFixRes $script:LowIds[0] 'OK'),
            (New-HUFixRes $script:LowIds[1] 'NichtPruefbar' 'Lizenz' $false),
            (New-HUFixRes $script:LowIds[2] 'NichtPruefbar' 'NichtAnwendbar'),
            (New-HUFixRes $script:LowIds[3] 'NichtPruefbar' 'Manuell' $false),
            (New-HUFixRes $script:HandId 'NichtPruefbar' 'Manuell'))
        $l = Get-HUSecLight -Key 'T1' -Results $res
        $l.Color | Should -Be 'Gruen'
        $l.NotCheckable | Should -Be 3
        $l.NotCheckableTech | Should -Be 0
    }
    It 'gelb bei fehlendem Recht' {
        $l = Get-HUSecLight -Key 'T1' -Results @((New-HUFixRes $script:LowIds[0] 'OK'), (New-HUFixRes $script:LowIds[1] 'NichtPruefbar' 'Recht' $false))
        $l.Color | Should -Be 'Gelb'
        $l.NotCheckableTech | Should -Be 1
        $l.Deviations | Should -Be 0
        $l.Ok | Should -Be 1
        $l.Checked | Should -Be 1
    }
    It 'gelb bei technischem Fehler' {
        $l = Get-HUSecLight -Key 'T1' -Results @((New-HUFixRes $script:LowIds[0] 'OK'), (New-HUFixRes $script:LowIds[1] 'NichtPruefbar' 'Technisch' $false))
        $l.Color | Should -Be 'Gelb'
        $l.NotCheckableTech | Should -Be 1
    }
    It 'gelb bei erfuellter, aber nicht vollstaendig gelesener Regel (Complete = false)' {
        $l = Get-HUSecLight -Key 'T1' -Results @((New-HUFixRes $script:LowIds[0] 'OK'), (New-HUFixRes 'C06' 'OK' '' $false))
        $l.Color | Should -Be 'Gelb'
        $l.IncompleteOk | Should -Be 1
        $l.Ok | Should -Be 2
    }
    It 'rot bleibt rot (10 Abweichungen, dazu nicht pruefbar wegen Recht)' {
        $res = @($script:AnyIds[0..9] | ForEach-Object { New-HUFixRes $_ 'Abweichung' }) + @(New-HUFixRes $script:AnyIds[10] 'NichtPruefbar' 'Recht' $false)
        (Get-HUSecLight -Key 'T1' -Results $res).Color | Should -Be 'Rot'
    }
    It 'grau bleibt grau, wenn nur nicht pruefbare Regeln da sind' {
        (Get-HUSecLight -Key 'T1' -Results @(New-HUFixRes $script:LowIds[0] 'NichtPruefbar' 'Recht' $false)).Color | Should -Be 'Grau'
    }
    It 'Ansicht Einfach folgt derselben Regel (Recht/Technik gelb, Lizenz bei nicht kritischer Regel gruen)' {
        $ids = @($script:LowIds[0], $script:LowIds[1])
        (Get-HUSecBasicLight -Key 'T1' -Ids $ids -Results @((New-HUFixRes $ids[0] 'OK'), (New-HUFixRes $ids[1] 'NichtPruefbar' 'Recht' $false))).Color | Should -Be 'Gelb'
        (Get-HUSecBasicLight -Key 'T1' -Ids $ids -Results @((New-HUFixRes $ids[0] 'OK'), (New-HUFixRes $ids[1] 'NichtPruefbar' 'Lizenz' $false))).Color | Should -Be 'Gruen'
        $b = Get-HUSecBasicLight -Key 'T1' -Ids $ids -Results @((New-HUFixRes $ids[0] 'OK'), (New-HUFixRes $ids[1] 'OK' '' $false))
        $b.Color | Should -Be 'Gelb'
        $b.IncompleteOk | Should -Be 1
    }
}

Describe 'Fix 2.6.28: Ausnahme laeuft zur richtigen Zeit ab (UTC)' {
    BeforeAll {
        $script:ExRule = 'A30'
        $script:Until = '2026-06-01T10:00:00.0000000Z'
        $script:Res = [pscustomobject]@{ Tenant = 'T1'; RuleId = $script:ExRule; Status = 'Abweichung' }
        $script:Ex = [pscustomobject]@{ id = 'e1'; ruleId = $script:ExRule; tenant = 'T1'; objectId = '-'; created = '2026-01-01T00:00:00.0000000Z'; validUntil = $script:Until }
    }
    It 'eine halbe Stunde vor dem Ablauf (UTC und Ortszeit) gilt sie noch' {
        $vor = [datetime]::new(2026, 6, 1, 9, 30, 0, [DateTimeKind]::Utc)
        (Find-HUSecException $script:Res @($script:Ex) $vor).id | Should -Be 'e1'
        (Find-HUSecException $script:Res @($script:Ex) $vor.ToLocalTime()).id | Should -Be 'e1'
        Get-HUSecExceptionState -Exception $script:Ex -Now $vor.ToLocalTime() | Should -Not -Be 'abgelaufen'
    }
    It 'eine halbe Stunde nach dem Ablauf (UTC und Ortszeit) ist sie abgelaufen' {
        $nach = [datetime]::new(2026, 6, 1, 10, 30, 0, [DateTimeKind]::Utc)
        Find-HUSecException $script:Res @($script:Ex) $nach | Should -BeNullOrEmpty
        Find-HUSecException $script:Res @($script:Ex) $nach.ToLocalTime() | Should -BeNullOrEmpty
        Get-HUSecExceptionState -Exception $script:Ex -Now $nach.ToLocalTime() | Should -Be 'abgelaufen'
    }
    It 'validUntil schon als DateTime (wie ConvertFrom-Json unter PowerShell 7) wird genauso gewertet' {
        $ex = [pscustomobject]@{ id = 'e2'; ruleId = $script:ExRule; tenant = 'T1'; objectId = '-'; created = '2026-01-01T00:00:00.0000000Z'; validUntil = [datetime]::new(2026, 6, 1, 10, 0, 0, [DateTimeKind]::Utc) }
        (Find-HUSecException $script:Res @($ex) ([datetime]::new(2026, 6, 1, 9, 30, 0, [DateTimeKind]::Utc).ToLocalTime())).id | Should -Be 'e2'
        Find-HUSecException $script:Res @($ex) ([datetime]::new(2026, 6, 1, 10, 30, 0, [DateTimeKind]::Utc).ToLocalTime()) | Should -BeNullOrEmpty
    }
    It 'nicht lesbares Ablaufdatum gilt als abgelaufen' {
        $ex = [pscustomobject]@{ id = 'e3'; ruleId = $script:ExRule; tenant = 'T1'; objectId = '-'; created = ''; validUntil = 'kein Datum' }
        Find-HUSecException $script:Res @($ex) ([datetime]::new(2026, 6, 1, 9, 30, 0, [DateTimeKind]::Utc)) | Should -BeNullOrEmpty
        Get-HUSecExceptionState -Exception $ex -Now ([datetime]::new(2026, 6, 1, 9, 30, 0, [DateTimeKind]::Utc)) | Should -Be 'abgelaufen'
    }
}
