#Requires -Version 5.1
<#
.SYNOPSIS
    Waechter: Inhaltsregeln des oeffentlichen Repos. Keine Namen von Produkten fremder Anbieter fuer Sprachmodelle, nicht der
    Name des privaten Zusatzmoduls, nicht der Name eines Zugangs dafuer und kein Vorname des Betreibers im ganzen Stand (ohne .git).
.NOTES
    Die gesuchten Woerter stehen hier bewusst nicht im Klartext, sie werden aus Teilstuecken zusammengesetzt.
    Erlaubt bleiben nur: .gitignore, die Pruefregel der Skill-Tests (Skills.Tests.ps1) und die Learn-Regex im Sicherheitskatalog.
    Zielmaschine: CI (Windows PowerShell 5.1 und PowerShell 7). Nur lesen, kein Netz.
#>

BeforeAll {
    $script:Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Set-StrictMode -Version 1.0
    $script:W = $w = @(('Cla' + 'ude'), ('Anth' + 'ropic'), ('Gr' + 'ok'), ('Gem' + 'ini'), ('Chat' + 'GPT'), ('Co' + 'pilot'), ('Open' + 'AI'), ('KI-Zu' + 'gang'))
    $whole = @(('M' + 'CP'), ('U' + 'do'))
    $parts = @($w | ForEach-Object { [regex]::Escape($_) }) + @($whole | ForEach-Object { '\b' + [regex]::Escape($_) + '\b' })
    $script:Rx = New-Object System.Text.RegularExpressions.Regex ('(?i)(' + ($parts -join '|') + ')')
    $script:CoWord = 'co' + 'pilot'
    # Treffer einer Zeile: Liste der gefundenen Woerter (klein)
    function script:Get-Hits([string]$Line) { return @($script:Rx.Matches($Line) | ForEach-Object { $_.Value.ToLowerInvariant() }) }
    # erlaubte Stellen: Datei relativ zum Repo (mit /), Zeile und Treffer
    function script:Test-Allowed([string]$Rel, [string]$Line, [string[]]$Hits) {
        if ($Rel -eq '.gitignore') { return $true }
        if ($Rel -eq '.github/tests/Skills.Tests.ps1' -and $Line -match "Should -Not -Match '\(\?i\)" -and $Line -match '-Because \$f\.FullName') { return $true }
        if ($Rel -eq 'Core/HU.SecCatalog.psm1' -and $Line -match '^\$script:HUSecFixLearnRx = ' -and -not @($Hits | Where-Object { $_ -ne $script:CoWord }).Count) { return $true }
        return $false
    }
    # Stand = Dateien, die Git kennt oder aufnehmen wuerde (getrackt und neu, ohne .gitignore). Lokale Laufzeitdaten
    # (Logs, Einstellungen mit Profilpfaden) zaehlen nicht. Ohne Git: alle Dateien ohne .git und die Laufzeitordner.
    function script:Get-RepoRelPaths {
        $rels = $null
        try {
            $out = @(& git -C $script:Repo ls-files --cached --others --exclude-standard 2>$null)
            if ($LASTEXITCODE -eq 0 -and $out.Count) { $rels = @($out | Where-Object { $_ } | ForEach-Object { "$_".Trim('"') }) }
        } catch { $rels = $null }
        if ($null -ne $rels) { return $rels }
        $skip = '^(\.git|Logs|Reports|Backups|katalog|Templates|Tools|Addons|AddonsDev|\.' + $script:W[0].ToLowerInvariant() + '|\.vscode)(/|$)'
        return @(Get-ChildItem -LiteralPath $script:Repo -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($script:Repo.Length).TrimStart('\', '/').Replace('\', '/') } |
                Where-Object { $_ -notmatch $skip -and $_ -notmatch '^Config/(settings|quick-snippets|apps|remediations|teams-jobs|ui-state|update|installed)\.json' })
    }
    function script:Get-RepoTextFiles {
        foreach ($rel in @(Get-RepoRelPaths)) {
            $full = Join-Path $script:Repo ($rel.Replace('/', [IO.Path]::DirectorySeparatorChar))
            if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }   # im Arbeitsbaum geloescht
            if ([IO.Path]::GetExtension($full) -in '.png', '.ico', '.jpg', '.gif', '.zip') { continue }
            $b = [IO.File]::ReadAllBytes($full)
            $n = [Math]::Min($b.Length, 8000)
            $bin = $false; for ($i = 0; $i -lt $n; $i++) { if ($b[$i] -eq 0) { $bin = $true; break } }
            if ($bin) { continue }
            [pscustomobject]@{ Rel = $rel; Path = $full }
        }
    }
}

Describe 'Inhalt des oeffentlichen Stands' {
    It 'Erkennung greift (kuenstlicher Text), ganze Woerter nur ganz' {
        @(Get-Hits ('x ' + 'cla' + 'ude y')).Count | Should -Be 1
        @(Get-Hits ('Modul ' + 'M' + 'CP' + ' fehlt')).Count | Should -Be 1
        @(Get-Hits ('Hallo ' + 'U' + 'do,')).Count | Should -Be 1
        @(Get-Hits 'sudo und Kommando, Pseudo').Count | Should -Be 0
        @(Get-Hits ('mcpX ' + 'XU' + 'do')).Count | Should -Be 0
    }
    It 'erlaubte Stellen sind eng: nur die genannten Zeilen' {
        Test-Allowed '.github/tests/Skills.Tests.ps1' 'irgendwas' @('x') | Should -BeFalse
        Test-Allowed 'Core/HU.SecCatalog.psm1' '$script:HUSecFixLearnRx = ''x''' @($script:CoWord, ('cla' + 'ude')) | Should -BeFalse
        Test-Allowed 'Core/HU.SecCatalog.psm1' '# Kommentar' @($script:CoWord) | Should -BeFalse
        Test-Allowed 'README.md' 'x' @('x') | Should -BeFalse
    }
    It 'keine verbotenen Woerter ausser an den erlaubten Stellen' {
        $bad = New-Object System.Collections.Generic.List[string]
        $files = @(Get-RepoTextFiles)
        $files.Count | Should -BeGreaterThan 50
        foreach ($f in $files) {
            $no = 0
            foreach ($ln in ([IO.File]::ReadAllText($f.Path, [Text.Encoding]::UTF8) -split "`r?`n")) {
                $no++
                $h = @(Get-Hits $ln)
                if (-not $h.Count) { continue }
                if (Test-Allowed $f.Rel $ln $h) { continue }
                $bad.Add("$($f.Rel):$no")
            }
        }
        ($bad -join ', ') | Should -BeNullOrEmpty
    }
}
