#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests: Erweiterung unter PowerShell 7 - das Graph-Token geht ueber die Standardeingabe an den Kindprozess,
    nicht ueber die Argumentliste (Functions\UI-Extensions.ps1, Core\Invoke-PS7Extension.ps1). Startfehler geben die
    Knoepfe wieder frei.
.NOTES
    Zielmaschine: CI (Windows PowerShell 5.1 und PowerShell 7). Kein Netz, erfundenes Token, eigenes leeres APPDATA/LOCALAPPDATA.
#>

# Erkennung zur Discovery-Zeit: echter Kindprozess nur, wenn pwsh vorhanden ist
$script:Pwsh = $null
$pc = Get-Command pwsh -ErrorAction SilentlyContinue
if ($pc) { $script:Pwsh = $pc.Source }

BeforeAll {
    $script:Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('HU-Fix2628-Ext-' + [guid]::NewGuid().ToString('N'))
    $script:OldAppData = $env:APPDATA; $script:OldLocal = $env:LOCALAPPDATA
    $env:APPDATA = Join-Path $script:TestRoot 'appdata'; $env:LOCALAPPDATA = Join-Path $script:TestRoot 'local'
    New-Item -Path $env:APPDATA, $env:LOCALAPPDATA -ItemType Directory -Force | Out-Null
    Set-StrictMode -Version 1.0
    $pcmd = Get-Command pwsh -ErrorAction SilentlyContinue
    $script:PwshPath = if ($pcmd) { $pcmd.Source } else { $null }
    $err = $null
    $script:UiAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Repo 'Functions\UI-Extensions.ps1'), [ref]$null, [ref]$err)
    $script:Wrapper = Join-Path $script:Repo 'Core\Invoke-PS7Extension.ps1'
    # Start wie in UI-Extensions.ps1, Token als eine Zeile ueber die Standardeingabe (leer = nichts schreiben)
    function script:Start-WrapperTest([string]$Token, [switch]$NoStdinFlag, [byte[]]$RawPrefix = @()) {
        $app = Join-Path $script:TestRoot 'leer-app'; New-Item -Path $app -ItemType Directory -Force | Out-Null
        $ext = Join-Path $script:TestRoot 'Ext-Laenge.ps1'
        Set-Content -LiteralPath $ext -Encoding UTF8 -Value 'function Invoke-LaengeTest { param([string]$TenantKey, [string]$Token) "LEN=$($Token.Length)" }'
        $res = Join-Path $script:TestRoot ('res-' + [guid]::NewGuid().ToString('N') + '.json')
        $a = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $script:Wrapper, '-AppRoot', $app, '-ExtensionPath', $ext, '-TenantKey', 'testtenant', '-LogFile', (Join-Path $script:TestRoot 'w.log'), '-ResultFile', $res)
        if (-not $NoStdinFlag) { $a += '-TokenFromStdin' }
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:PwshPath
        $psi.Arguments = ($a | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join ' '
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardInput = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        if ($RawPrefix.Count) { $p.StandardInput.BaseStream.Write($RawPrefix, 0, $RawPrefix.Count); $p.StandardInput.BaseStream.Flush() }
        if ($Token) { $p.StandardInput.WriteLine($Token) }
        $p.StandardInput.Close()
        [void]$p.WaitForExit(120000)
        $j = $null; if (Test-Path -LiteralPath $res) { $j = [IO.File]::ReadAllText($res) | ConvertFrom-Json }
        return [pscustomobject]@{ Args = $psi.Arguments; Exit = $p.ExitCode; R = $j }
    }
}
AfterAll {
    $env:APPDATA = $script:OldAppData; $env:LOCALAPPDATA = $script:OldLocal
    Remove-Item -LiteralPath $script:TestRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'PS7-Erweiterung: Token nicht in der Argumentliste' {
    It 'die gebaute Argumentliste enthaelt kein Token, sondern -TokenFromStdin' {
        $asg = @($script:UiAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and "$($n.Left)" -eq '$pwshArgs' }, $true))
        $asg.Count | Should -BeGreaterThan 0
        foreach ($x in $asg) {
            $x.Right.Extent.Text | Should -Not -Match '(?i)bgToken|CurrentToken|''-Token'''
        }
        ($asg | ForEach-Object { $_.Right.Extent.Text }) -join "`n" | Should -Match "'-TokenFromStdin'"
        # Arguments entsteht nur aus der Liste
        $arg = @($script:UiAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and "$($n.Left)" -eq '$psi.Arguments' }, $true))
        $arg.Count | Should -Be 1
        $arg[0].Right.Extent.Text | Should -Not -Match '(?i)token'
    }
    It 'Token geht ueber die Standardeingabe (eine Zeile, danach geschlossen), Ausgaben bleiben unumgeleitet' {
        $src = $script:UiAst.Extent.Text
        $src | Should -Match '\$psi\.RedirectStandardInput = \$true'
        $src | Should -Match '\$bgProcess\.StandardInput\.WriteLine\(\$bgToken\)'
        $src | Should -Match '\$bgProcess\.StandardInput\.Close\(\)'
        $src | Should -Not -Match 'RedirectStandardOutput|RedirectStandardError'
    }
    It 'Starter: -Token ist kein Pflichtparameter mehr, -TokenFromStdin vorhanden' {
        $err = $null
        $w = [System.Management.Automation.Language.Parser]::ParseFile($script:Wrapper, [ref]$null, [ref]$err)
        @($err).Count | Should -Be 0
        $pt = @($w.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Token' })[0]
        $pt | Should -Not -BeNullOrEmpty
        $pt.Extent.Text | Should -Not -Match 'Mandatory'
        @($w.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'TokenFromStdin' }).Count | Should -Be 1
    }
}

Describe 'PS7-Erweiterung: Startfehler geben die Knoepfe frei' {
    It 'der Start steckt in try, der catch setzt Zustand und Knoepfe zurueck' {
        $start = @($script:UiAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Static -and "$($n.Member)" -eq 'Start' -and "$($n.Expression)" -like '*Diagnostics.Process*' }, $true))[0]
        $start | Should -Not -BeNullOrEmpty
        $tr = $start.Parent
        while ($tr -and -not ($tr -is [System.Management.Automation.Language.TryStatementAst])) { $tr = $tr.Parent }
        $tr | Should -Not -BeNullOrEmpty
        $c = ($tr.CatchClauses | ForEach-Object { $_.Body.Extent.Text }) -join "`n"
        $c | Should -Match '\$script:IsRunning = \$false'
        $c | Should -Match "btnStart'\]\.IsEnabled = \`$true"
        $c | Should -Match "btnCancel'\]\.IsEnabled = \`$false"
        $c | Should -Match 'Kill\(\)'
        # auch der PS5-Zweig (Runspace) liegt im selben try
        $tr.Body.Extent.Text | Should -Match 'BeginInvoke\(\)'
        $tr.Body.Extent.Text | Should -Match '\$pollTimer\.Start\(\)'
    }
}

Describe 'PS7-Erweiterung: echter Kindprozess' {
    It 'Token ueber die Standardeingabe kommt an, steht aber nicht in den Argumenten' -Skip:(-not $script:Pwsh) {
        $tok = 'eyJTEST' + ('A' * 900) + '.ERFUNDEN' + ('B' * 200)
        $r = Start-WrapperTest -Token $tok
        $r.Args | Should -Not -Match 'ERFUNDEN'
        $r.R.Success | Should -BeTrue
        $r.R.Output | Should -Be ('LEN={0}' -f $tok.Length)
        $r.Exit | Should -Be 0
    }
    It 'Vorspann eines UTF-8-Schreibers (BOM, als Fremdzeichen gelesen) wird entfernt' -Skip:(-not $script:Pwsh) {
        $tok = 'eyJTEST' + ('C' * 300)
        # die drei Bytes einer UTF-8-BOM roh vor der Zeile - das Kind liest sie in seiner Konsolen-Codepage als Fremdzeichen
        $r = Start-WrapperTest -Token $tok -RawPrefix ([byte[]](0xEF, 0xBB, 0xBF))
        $r.R.Output | Should -Be ('LEN={0}' -f $tok.Length)
        $r = Start-WrapperTest -Token ([string][char]0xFEFF + $tok)
        $r.R.Output | Should -Be ('LEN={0}' -f $tok.Length)
    }
    It 'ohne Token: klare Meldung statt Haenger' -Skip:(-not $script:Pwsh) {
        $r = Start-WrapperTest -Token ''
        $r.R.Success | Should -BeFalse
        $r.R.ErrorMessage | Should -Match 'Kein Token'
        $r = Start-WrapperTest -Token 'eyJXXXXXXXXXXXX' -NoStdinFlag
        $r.R.Success | Should -BeFalse
    }
}
