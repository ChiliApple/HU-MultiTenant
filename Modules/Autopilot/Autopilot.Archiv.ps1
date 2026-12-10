#Requires -Version 5.1
<#
.SYNOPSIS
    Zusatzmodul Autopilot - Hash-Archiv: Dateien einlesen, verschluesselt ablegen (DPAPI), zusammenfuehren.
.DESCRIPTION
    Reine Funktionen ohne Oberflaeche und ohne Graph (testbar). Ablage je Tenant in
    %APPDATA%\HU-MultiTenant\AddonData\Autopilot\HashArchiv_<Tenant>.dat (Get-HUAddonDataDir, sonst gleicher Pfad).
    Der Hash ist bei jedem Lesen am Geraet anders - deshalb mehrere Hashes je Seriennummer, der neueste gilt.
    Benutzer (Assigned User) aus CSV-Dateien wird bewusst NICHT gespeichert (Konzept 3.3).
.NOTES
    Zielmaschine: der PC, auf dem HU-MultiTenant laeuft (Daten nur fuer diesen Windows-Benutzer lesbar).
#>

$script:APArchivEntropy = [Text.Encoding]::UTF8.GetBytes('HU-MultiTenant-Autopilot-Hash-Archiv-v1')
try { Add-Type -AssemblyName System.Security -ErrorAction Stop } catch { }

function Get-APArchivDir {
    if (Get-Command Get-HUAddonDataDir -ErrorAction SilentlyContinue) { return (Get-HUAddonDataDir 'Autopilot') }
    $d = Join-Path $env:APPDATA 'HU-MultiTenant\AddonData\Autopilot'
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    return $d
}
function Get-APArchivDatei([string]$Tenant, [string]$Dir = '') {
    $k = ("$Tenant" -replace '[^A-Za-z0-9_-]', '')
    if (-not $k) { throw 'Tenant fehlt' }
    $base = if ($Dir) { $Dir } else { Get-APArchivDir }
    return (Join-Path $base "HashArchiv_$k.dat")
}

function Get-APSha([string]$Text) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return (-join ($sha.ComputeHash([Text.Encoding]::ASCII.GetBytes("$Text")) | ForEach-Object { $_.ToString('x2') })) } finally { $sha.Dispose() }
}
function Test-APHashText([string]$Hash) {
    $h = "$Hash".Trim()
    if ($h.Length -lt 1000) { return $false }
    try { return ([Convert]::FromBase64String($h).Length -gt 500) } catch { return $false }
}
function ConvertTo-APSerialKey([string]$S) { return ("$S" -replace '\s', '').ToUpperInvariant() }

# Ein Archiv-Eintrag = ein Hash einer Seriennummer aus einer Quelle
function New-APArchivEintrag {
    param([string]$Seriennummer, [string]$Hash, [string]$Quelle, [string]$Datei = '', [string]$Lieferung = '', [string]$ProductId = '', [string]$GroupTag = '', [string]$Eingelesen = '')
    $h = "$Hash".Trim()
    return [pscustomobject]@{
        Seriennummer = "$Seriennummer".Trim()
        ProductId    = "$ProductId".Trim()
        Hash         = $h
        Sha          = (Get-APSha $h)
        Quelle       = $Quelle
        Datei        = $Datei
        Lieferung    = $Lieferung
        GroupTag     = "$GroupTag".Trim()
        Eingelesen   = $(if ($Eingelesen) { $Eingelesen } else { (Get-Date).ToString('yyyy-MM-dd HH:mm') })
    }
}

# --- Ablage (DPAPI, aktueller Windows-Benutzer) ------------------------------------------------
function Read-APArchiv([string]$Tenant, [string]$Dir = '') {
    $f = Get-APArchivDatei $Tenant $Dir
    if (-not (Test-Path -LiteralPath $f)) { return @() }
    $enc = [IO.File]::ReadAllBytes($f)
    $raw = [Security.Cryptography.ProtectedData]::Unprotect($enc, $script:APArchivEntropy, [Security.Cryptography.DataProtectionScope]::CurrentUser)
    $j = [Text.Encoding]::UTF8.GetString($raw) | ConvertFrom-Json
    return @($j.eintraege | Where-Object { $_ })
}
function Save-APArchiv([string]$Tenant, [object[]]$Eintraege, [string]$Dir = '') {
    $f = Get-APArchivDatei $Tenant $Dir
    $obj = [pscustomobject]@{ version = 1; tenant = $Tenant; gespeichert = (Get-Date).ToString('s'); eintraege = @($Eintraege) }
    $raw = [Text.Encoding]::UTF8.GetBytes(($obj | ConvertTo-Json -Depth 5 -Compress))
    $enc = [Security.Cryptography.ProtectedData]::Protect($raw, $script:APArchivEntropy, [Security.Cryptography.DataProtectionScope]::CurrentUser)
    $tmp = "$f.tmp"
    [IO.File]::WriteAllBytes($tmp, $enc)
    # PowerShell macht aus `$null` sonst einen leeren Text ("Pfad hat ein ungueltiges Format") - deshalb [NullString]::Value
    if (Test-Path -LiteralPath $f) { [IO.File]::Replace($tmp, $f, [NullString]::Value) } else { [IO.File]::Move($tmp, $f) }
}

# Neue Eintraege hinzufuegen; gleicher Hash (SHA256) bei gleicher Seriennummer = schon bekannt
function Merge-APArchiv([object[]]$Alt, [object[]]$Neu) {
    $liste = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($e in @($Alt)) { if (-not $e) { continue }; $k = "$(ConvertTo-APSerialKey $e.Seriennummer)|$($e.Sha)"; if (-not $seen.ContainsKey($k)) { $seen[$k] = 1; [void]$liste.Add($e) } }
    $n = 0; $b = 0
    foreach ($e in @($Neu)) {
        if (-not $e) { continue }
        $k = "$(ConvertTo-APSerialKey $e.Seriennummer)|$($e.Sha)"
        if ($seen.ContainsKey($k)) { $b++; continue }
        $seen[$k] = 1; [void]$liste.Add($e); $n++
    }
    return [pscustomobject]@{ Liste = @($liste.ToArray()); Neu = $n; Bekannt = $b }
}

# --- Dateien lesen ---------------------------------------------------------------------------
# Spalte finden (Gross/klein, Leerzeichen, - und _ egal)
function Get-APSpaltenwert($Row, [string[]]$Namen) {
    foreach ($p in $Row.PSObject.Properties) {
        $n = ("$($p.Name)" -replace '[\s_-]', '').ToLowerInvariant()
        if ($Namen -contains $n) { return "$($p.Value)" }
    }
    return $null
}
$script:APSpalten = @{
    Serial = @('deviceserialnumber', 'serialnumber', 'seriennummer', 'serial')
    Hash   = @('hardwarehash', 'hash', 'devicehardwaredata', '4khh', 'hardwarehash4k')
    Pid    = @('windowsproductid', 'productid', 'produktid')
    Tag    = @('grouptag', 'gruppentag', 'ordertag')
}
# Liefert @{ Eintraege; Fehler (Liste Text); Format }
function Read-APHashDatei([string]$Pfad, [string]$Quelle = 'Datei') {
    $res = [pscustomobject]@{ Eintraege = @(); Fehler = @(); Format = '' }
    $name = [IO.Path]::GetFileName($Pfad)
    $lief = [IO.Path]::GetFileNameWithoutExtension($Pfad)
    $ext = [IO.Path]::GetExtension($Pfad).ToLowerInvariant()
    $rows = @()
    if ($ext -eq '.csv' -or $ext -eq '.txt') {
        $first = @(Get-Content -LiteralPath $Pfad -TotalCount 1 -Encoding UTF8)[0]
        $delim = if (([regex]::Matches("$first", ';')).Count -gt ([regex]::Matches("$first", ',')).Count) { ';' } else { ',' }
        $rows = @(Import-Csv -LiteralPath $Pfad -Delimiter $delim -Encoding UTF8)
        $res.Format = "CSV ($delim)"
    } elseif ($ext -eq '.xlsx') {
        $ok = $false
        if (Get-Command Initialize-HUExcel -ErrorAction SilentlyContinue) { try { $ok = [bool](Initialize-HUExcel) } catch { $ok = $false } }
        if (-not $ok -or -not (Get-Command Import-Excel -ErrorAction SilentlyContinue)) { $res.Fehler = @("$name`: Excel kann nicht gelesen werden (Modul ImportExcel fehlt) - bitte als CSV speichern"); return $res }
        $rows = @(Import-Excel -Path $Pfad)
        $res.Format = 'Excel'
    } else { $res.Fehler = @("$name`: Dateityp $ext wird nicht unterstuetzt (CSV oder Excel)"); return $res }
    if (-not $rows.Count) { $res.Fehler = @("$name`: keine Zeilen"); return $res }
    if ($null -eq (Get-APSpaltenwert $rows[0] $script:APSpalten.Serial) -or $null -eq (Get-APSpaltenwert $rows[0] $script:APSpalten.Hash)) {
        $res.Fehler = @("$name`: Spalten 'Device Serial Number' und 'Hardware Hash' nicht gefunden"); return $res
    }
    $out = New-Object System.Collections.ArrayList; $err = New-Object System.Collections.ArrayList
    $i = 1
    foreach ($r in $rows) {
        $i++
        $s = "$(Get-APSpaltenwert $r $script:APSpalten.Serial)".Trim()
        $h = "$(Get-APSpaltenwert $r $script:APSpalten.Hash)".Trim()
        if (-not $s -and -not $h) { continue }
        if (-not $s) { [void]$err.Add("$name Zeile $i`: Seriennummer fehlt"); continue }
        if (-not (Test-APHashText $h)) { [void]$err.Add("$name Zeile $i ($s): Hash fehlt oder ungueltig"); continue }
        [void]$out.Add((New-APArchivEintrag -Seriennummer $s -Hash $h -Quelle $Quelle -Datei $name -Lieferung $lief -ProductId "$(Get-APSpaltenwert $r $script:APSpalten.Pid)" -GroupTag "$(Get-APSpaltenwert $r $script:APSpalten.Tag)"))
    }
    $res.Eintraege = @($out.ToArray()); $res.Fehler = @($err.ToArray())
    return $res
}

# --- Anzeige ---------------------------------------------------------------------------------
# Eine Zeile je Seriennummer (neuester Hash) + Abgleich mit den geladenen Autopilot-Geraeten des Tenants.
# Ohne geladene Uebersicht reicht fuer 'In Autopilot' die Liste der Seriennummern ($SerienSet, Schluessel = ConvertTo-APSerialKey).
function Get-APArchivZeilen([object[]]$Eintraege, [object[]]$ApRows, [switch]$MitFehlenden, [hashtable]$SerienSet) {
    $ap = @{}
    foreach ($r in @($ApRows)) { if ($r) { $ap[(ConvertTo-APSerialKey $r.Seriennummer)] = $r } }
    $out = New-Object System.Collections.ArrayList
    $da = @{}
    foreach ($g in @(@($Eintraege) | Where-Object { $_ } | Group-Object { ConvertTo-APSerialKey $_.Seriennummer })) {
        $neu = @($g.Group | Sort-Object Eingelesen -Descending)[0]
        $k = "$($g.Name)"; $da[$k] = 1
        $a = if ($ap.ContainsKey($k)) { $ap[$k] } else { $null }
        [void]$out.Add([pscustomobject]@{
                Seriennummer = "$($neu.Seriennummer)"
                HashDa       = 'ja'
                Anzahl       = $g.Count
                Quelle       = "$($neu.Quelle)"
                Lieferung    = "$($neu.Lieferung)"
                Eingelesen   = "$($neu.Eingelesen)"
                InAutopilot  = $(if ($a) { 'ja' } elseif (@($ApRows).Count) { 'nein' } elseif ($null -ne $SerienSet) { if ($SerienSet.ContainsKey($k)) { 'ja' } else { 'nein' } } else { '?' })
                Geraetename  = $(if ($a) { "$($a.Geraetename)" } else { '' })
                Benutzer     = $(if ($a) { "$($a.Benutzer)" } else { '' })
                GroupTag     = $(if ($a) { "$($a.GroupTag)" } else { "$($neu.GroupTag)" })
                Modell       = $(if ($a) { "$($a.Modell)" } else { '' })
                Eingerichtet = $(if ($a) { "$($a.EingerichtetAm)" } else { '' })
                IntuneId     = $(if ($a) { "$($a.IntuneId)" } else { '' })
                Ausgeschieden = (Get-APAusgeschieden $g.Group)
            })
    }
    if ($MitFehlenden) {
        foreach ($k in $ap.Keys) {
            if ($da.ContainsKey($k)) { continue }
            $a = $ap[$k]
            [void]$out.Add([pscustomobject]@{
                    Seriennummer = "$($a.Seriennummer)"; HashDa = 'nein'; Anzahl = 0; Quelle = ''; Lieferung = ''; Eingelesen = ''
                    InAutopilot = 'ja'; Geraetename = "$($a.Geraetename)"; Benutzer = "$($a.Benutzer)"; GroupTag = "$($a.GroupTag)"; Modell = "$($a.Modell)"; Eingerichtet = "$($a.EingerichtetAm)"; IntuneId = "$($a.IntuneId)"; Ausgeschieden = ''
                })
        }
    }
    return @($out.ToArray())
}
# Ausgeschieden markieren (Datum) bzw. aufheben (leer) - gilt fuer alle Hashes der Seriennummer; der Hash bleibt im Archiv
function Set-APAusgeschieden([object[]]$Eintraege, [string[]]$Serien, [string]$Datum) {
    $set = @{}; foreach ($x in @($Serien)) { $set[(ConvertTo-APSerialKey $x)] = 1 }
    foreach ($e in @($Eintraege)) {
        if (-not $e) { continue }
        if ($set.ContainsKey((ConvertTo-APSerialKey $e.Seriennummer))) { $e | Add-Member -NotePropertyName Ausgeschieden -NotePropertyValue $Datum -Force }
        $e
    }
}
function Get-APAusgeschieden([object[]]$Gruppe) {
    $d = @($Gruppe | ForEach-Object { if ($_.PSObject.Properties['Ausgeschieden']) { "$($_.Ausgeschieden)" } } | Where-Object { $_ } | Sort-Object -Descending)
    if ($d.Count) { return $d[0] } return ''
}
# Neuester Hash je Seriennummer (fuer Export)
function Get-APNeuesterHash([object[]]$Eintraege, [string]$Seriennummer) {
    $k = ConvertTo-APSerialKey $Seriennummer
    return (@(@($Eintraege) | Where-Object { $_ -and (ConvertTo-APSerialKey $_.Seriennummer) -eq $k } | Sort-Object Eingelesen -Descending) | Select-Object -First 1)
}


# --- Ausscheiden: Vorgaenge (verschluesselt wie das Archiv) und Protokolle -------------------------
function Get-APVorgangDatei([string]$Tenant, [string]$Dir = '') {
    $k = ("$Tenant" -replace '[^A-Za-z0-9_-]', '')
    if (-not $k) { throw 'Tenant fehlt' }
    $base = if ($Dir) { $Dir } else { Get-APArchivDir }
    return (Join-Path $base "Ausscheiden_$k.dat")
}
function Read-APVorgaenge([string]$Tenant, [string]$Dir = '') {
    $f = Get-APVorgangDatei $Tenant $Dir
    if (-not (Test-Path -LiteralPath $f)) { return @() }
    $raw = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($f), $script:APArchivEntropy, [Security.Cryptography.DataProtectionScope]::CurrentUser)
    return @(([Text.Encoding]::UTF8.GetString($raw) | ConvertFrom-Json).vorgaenge | Where-Object { $_ })
}
function Save-APVorgaenge([string]$Tenant, [object[]]$Liste, [string]$Dir = '') {
    $f = Get-APVorgangDatei $Tenant $Dir
    $raw = [Text.Encoding]::UTF8.GetBytes(([pscustomobject]@{ version = 1; tenant = $Tenant; vorgaenge = @($Liste) } | ConvertTo-Json -Depth 6 -Compress))
    $tmp = "$f.tmp"
    [IO.File]::WriteAllBytes($tmp, [Security.Cryptography.ProtectedData]::Protect($raw, $script:APArchivEntropy, [Security.Cryptography.DataProtectionScope]::CurrentUser))
    if (Test-Path -LiteralPath $f) { [IO.File]::Replace($tmp, $f, [NullString]::Value) } else { [IO.File]::Move($tmp, $f) }
}
function Get-APProtokollDir([string]$Tenant, [string]$Dir = '') {
    $k = ("$Tenant" -replace '[^A-Za-z0-9_-]', '')
    $base = if ($Dir) { $Dir } else { Get-APArchivDir }
    $d = Join-Path $base "Ausscheiden\$k\$((Get-Date).ToString('yyyy-MM-dd'))"
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    return $d
}
function ConvertTo-APHtml([string]$T) { return [Net.WebUtility]::HtmlEncode("$T") }

# Reiter fuer genau einen Tenant (Aufnehmen, Ausscheiden, Hash-Archiv): nur bei genau einem Haken ein Tenant, sonst leer.
# Nie auf "den ersten Haken" ausweichen - sonst wirkt eine Aktion (z. B. Wipe) im falschen Tenant.
function Get-APEinzigerTenant([string[]]$Keys) {
    $k = @($Keys | Where-Object { "$_" })
    if ($k.Count -eq 1) { return "$($k[0])" }
    return ''
}
function Get-APEinTenantHinweis([int]$Anzahl) {
    if ($Anzahl -eq 1) { return '' }
    if ($Anzahl -lt 1) { return 'Dieser Reiter arbeitet in genau einem Tenant. Bitte oben einen Tenant anhaken.' }
    return "Dieser Reiter arbeitet in genau einem Tenant. Oben sind $Anzahl Tenants angehakt - bitte nur einen anhaken."
}

# --- Texte fuer Dokumente (Protokoll, Hinweis fuer die Eltern, Mailtext, Uebergabe): mit Umlauten und ausgefuellten Werten ---
# Gespeicherte Werte (Schritte, Status) bleiben ASCII, weil der Code sie vergleicht. Erst beim Schreiben eines Dokuments
# werden bekannte Wortstaemme umgewandelt. Nur eindeutige Staemme (kein allgemeines ue -> ü, sonst "neue" -> falsch).
$script:APUmlautStaemme = @(
    @('Primaer', 'Primär'), @('primaer', 'primär'), @('Zurueck', 'Zurück'), @('zurueck', 'zurück'), @('Schluessel', 'Schlüssel'),
    @('Uebergabe', 'Übergabe'), @('uebergabe', 'übergabe'), @('Bestaetig', 'Bestätig'), @('bestaetig', 'bestätig'), @('Loesch', 'Lösch'), @('loesch', 'lösch'),
    @('veraender', 'veränder'), @('laeuft', 'läuft'), @('Fuehr', 'Führ'), @('fuehr', 'führ'), @('Geraet', 'Gerät'), @('geraet', 'gerät'),
    @('traeger', 'träger'), @('Traeger', 'Träger'), @('Waehl', 'Wähl'), @('waehl', 'wähl'), @('haeng', 'häng'), @('Haeng', 'Häng'),
    @('Pruef', 'Prüf'), @('pruef', 'prüf'), @('Eintraeg', 'Einträg'), @('unterstuetz', 'unterstütz'), @('Rueckgaengig', 'Rückgängig'),
    @('rueckgaengig', 'rückgängig'), @('moeglich', 'möglich'), @('spaeter', 'später'), @('Spaeter', 'Später'), @('\bfuer\b', 'für'), @('\bueber\b', 'über'), @('\bUeber\b', 'Über')
)
# Je Wort; Woerter mit _ . @ \ / (Dateinamen, Adressen, Pfade) bleiben unveraendert
function ConvertTo-APUmlaut([string]$T) {
    return [regex]::Replace("$T", '[^\s,;:()]+', [Text.RegularExpressions.MatchEvaluator] {
            param($m)
            $w = $m.Value
            if ($w -match '[_@\\/]|\.[^.!?]') { return $w }
            foreach ($p in $script:APUmlautStaemme) { $w = $w -creplace $p[0], $p[1] }
            return $w
        })
}
# Ergebnis eines Schritts fuer das Dokument: Umlaute, leere Angaben ("Primaerbenutzer " ohne Wert) weglassen
function ConvertTo-APSchrittText([string]$T) {
    $s = ConvertTo-APUmlaut $T
    $s = $s -replace '(,\s*)?\b(Group Tag|Profil|Primärbenutzer)\s*(?=,|$)', ''
    return ($s.Trim() -replace '^,\s*', '')
}
# "2026-11-30 07:16" -> "30.11.2026 07:16" (anderes bleibt, wie es ist)
function ConvertTo-APDatumText([string]$T) {
    $d = [datetime]::MinValue
    foreach ($f in 'yyyy-MM-dd HH:mm:ss', 'yyyy-MM-dd HH:mm', 'yyyy-MM-dd') {
        if ([datetime]::TryParseExact("$T", $f, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$d)) { return $d.ToString($(if ($f.Length -gt 10) { $f.Replace('yyyy-MM-dd', 'dd.MM.yyyy') } else { 'dd.MM.yyyy' })) }
    }
    return "$T"
}
# Tabellenzeile nur, wenn ein Wert da ist
function Get-APHtmlZeile([string]$Name, [string]$Wert) {
    if (-not "$Wert".Trim()) { return '' }
    return "<tr><th>$(ConvertTo-APHtml $Name)</th><td>$(ConvertTo-APHtml "$Wert".Trim())</td></tr>"
}
function Get-APGeraetText($V) { return ("$($V.Hersteller) $($V.Modell)".Trim()) }
function Get-APVorgangArt($V) { if ($V.PSObject.Properties['Art'] -and "$($V.Art)") { return "$($V.Art)" } return 'Ausscheiden' }
# BitLocker-Schluessel als Tabelle (Laufwerk, Schluessel-ID, Schluessel); nur Eintraege mit Schluessel
function Get-APSchluesselTabelle([object[]]$Schluessel) {
    $k = @($Schluessel | Where-Object { $_ -and "$($_.Schluessel)" })
    if (-not $k.Count) { return '' }
    $z = (@($k | ForEach-Object { "<tr><td>$(ConvertTo-APHtml (ConvertTo-APUmlaut $_.Laufwerk))</td><td>$(ConvertTo-APHtml $_.Id)</td><td class='k'>$(ConvertTo-APHtml $_.Schluessel)</td></tr>" }) -join "`n")
    return "<table><tr><th>Laufwerk</th><th>Schlüssel-ID</th><th>Wiederherstellungsschlüssel</th></tr>`n$z`n</table>"
}

# Protokoll je Geraet (HTML zum Drucken) + Import-CSV fuer die neue Schule (wenn ein Hash da ist). Rueckgabe: Pfade
# Das Protokoll enthaelt nie einen BitLocker-Schluessel.
function Get-APAusProtokollHtml($Vorgang, [string]$TenantName, $Hash) {
    $v = $Vorgang
    $ser = ("$($v.Seriennummer)" -replace '[^A-Za-z0-9_-]', '')
    $zeilen = (@($v.Schritte | Where-Object { $_ } | ForEach-Object { "<tr><td>$(ConvertTo-APHtml (ConvertTo-APDatumText $_.Zeit))</td><td>$(ConvertTo-APHtml (ConvertTo-APUmlaut $_.Schritt))</td><td>$(ConvertTo-APHtml (ConvertTo-APSchrittText $_.Ergebnis))</td></tr>" }) -join "`n")
    $hashTxt = if ($Hash -and "$($Hash.Hash)") {
        "<p class='h'>$(ConvertTo-APHtml $Hash.Hash)</p>$(if ("$($Hash.ProductId)") { "<p>Product ID: $(ConvertTo-APHtml $Hash.ProductId)</p>" })" +
        "<p>Mit diesem Hash bzw. der beiliegenden Datei <b>${ser}_Autopilot-Import.csv</b> kann die IT einer neuen Schule das Gerät wieder per Windows Autopilot registrieren.</p>"
    } else { '<p><b>Kein Hardware-Hash im Archiv.</b> Eine neue Schule kann das Gerät nur mit einem neu am Gerät ausgelesenen Hash registrieren.</p>' }
    $titel = if ((Get-APVorgangArt $v) -eq 'Zurueckziehen') { 'Protokoll Zurückziehen' } else { 'Ausscheidungsprotokoll' }
    return @"
<!DOCTYPE html><html lang="de"><head><meta charset="utf-8"><title>$titel $ser</title>
<style>body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#222}h1{font-size:20px}table{border-collapse:collapse;width:100%;margin:8px 0 16px}td,th{border:1px solid #bbb;padding:4px 8px;text-align:left;font-size:13px}th{background:#eee}.h{font-family:Consolas,monospace;font-size:9px;word-break:break-all}</style></head><body>
<h1>$titel</h1>
<table>
$(Get-APHtmlZeile 'Schule' $TenantName)
$(Get-APHtmlZeile 'Datum' (ConvertTo-APDatumText $v.Start))
$(Get-APHtmlZeile 'Seriennummer' $v.Seriennummer)
$(Get-APHtmlZeile 'Hersteller und Modell' (Get-APGeraetText $v))
$(Get-APHtmlZeile 'Gerätename' $v.Geraetename)
$(Get-APHtmlZeile 'Group Tag (bisher)' $v.GroupTag)
$(Get-APHtmlZeile 'Bisheriger Primärbenutzer' $v.Benutzer)
</table>
<h2>Schritte</h2><table><tr><th>Zeit</th><th>Schritt</th><th>Ergebnis</th></tr>
$zeilen
</table>
<h2>Hardware-Hash</h2>$hashTxt
</body></html>
"@
}
function Write-APAusProtokoll($Vorgang, [string]$TenantName, $Hash, [string]$Ordner) {
    $v = $Vorgang
    $ser = ("$($v.Seriennummer)" -replace '[^A-Za-z0-9_-]', '')
    $html = Get-APAusProtokollHtml $v $TenantName $Hash
    $f = Join-Path $Ordner "${ser}_Ausscheidungsprotokoll.html"
    [IO.File]::WriteAllText($f, $html, (New-Object Text.UTF8Encoding($true)))
    $out = @($f)
    if ($Hash -and "$($Hash.Hash)") {
        $c = Join-Path $Ordner "${ser}_Autopilot-Import.csv"
        @([pscustomobject]@{ 'Device Serial Number' = "$($v.Seriennummer)"; 'Windows Product ID' = "$($Hash.ProductId)"; 'Hardware Hash' = "$($Hash.Hash)" }) | Export-Csv -LiteralPath $c -NoTypeInformation -Encoding UTF8
        $out += $c
    }
    return $out
}


# --- Liste fuer das Ausscheiden (Abgaenger): Seriennummern und/oder UPNs aus CSV, Excel oder Text ---------------
$script:APSpaltenUpn = @('userprincipalname', 'upn', 'benutzer', 'user', 'mail', 'email', 'emailadresse', 'primaryuser', 'assigneduser', 'schueler')
function Read-APListeDatei([string]$Pfad) {
    $ext = [IO.Path]::GetExtension($Pfad).ToLowerInvariant()
    $rows = @()
    if ($ext -eq '.xlsx') {
        if (Get-Command Initialize-HUExcel -ErrorAction SilentlyContinue) { try { [void](Initialize-HUExcel) } catch { } }
        if (-not (Get-Command Import-Excel -ErrorAction SilentlyContinue)) { throw 'Excel kann nicht gelesen werden (Modul ImportExcel fehlt) - bitte als CSV speichern' }
        $rows = @(Import-Excel -Path $Pfad)
    } elseif ($ext -in '.csv', '.txt') {
        $lines = @(Get-Content -LiteralPath $Pfad -Encoding UTF8 | Where-Object { "$_".Trim() })
        if (-not $lines.Count) { return @() }
        $first = "$($lines[0])"
        $delim = if (([regex]::Matches($first, ';')).Count -gt ([regex]::Matches($first, ',')).Count) { ';' } else { ',' }
        if ($first -notmatch '[;,]' -and $lines.Count -ge 1) {
            # eine Spalte ohne Trennzeichen: Kopfzeile nur, wenn sie wie ein Spaltenname aussieht
            $kopf = ($first -replace '[\s_-]', '').ToLowerInvariant()
            $daten = if (($script:APSpalten.Serial + $script:APSpaltenUpn) -contains $kopf) { @($lines | Select-Object -Skip 1) } else { $lines }
            return @(foreach ($l in $daten) { $v = "$l".Trim().Trim('"'); if ($v) { if ($v -match '@') { [pscustomobject]@{ Seriennummer = ''; Upn = $v } } else { [pscustomobject]@{ Seriennummer = $v; Upn = '' } } } })
        }
        $rows = @(Import-Csv -LiteralPath $Pfad -Delimiter $delim -Encoding UTF8)
    } else { throw "Dateityp $ext wird nicht unterstuetzt (CSV, TXT oder Excel)" }
    return @(foreach ($r in $rows) {
            $s = "$(Get-APSpaltenwert $r $script:APSpalten.Serial)".Trim()
            $u = "$(Get-APSpaltenwert $r $script:APSpaltenUpn)".Trim()
            if ($s -or $u) { [pscustomobject]@{ Seriennummer = $s; Upn = $(if ($u -match '@') { $u } else { '' }) } }
        })
}

# --- Ausscheide-Paket fuer die Eltern (ZIP je Geraet) --------------------------------------------------------
function Get-APNachname([string]$Upn) {
    $l = ("$Upn" -split '@')[0]
    $teile = @($l -split '[._]' | Where-Object { $_ })
    $n = if ($teile.Count -gt 1) { $teile[-1] } elseif ($teile.Count) { $teile[0] } else { 'Geraet' }
    return (($n -replace '[^A-Za-z0-9-]', '') -replace '^$', 'Geraet')
}
# Zustand des Geraets fuer die Eltern: nur, was der Vorgang sicher belegt. Rueckgabe: Text + Sicher (false = Vorgang unfertig,
# neutraler Satz; die Oberflaeche warnt dann mit der Seriennummer).
#   Zurueckziehen: Retire gesendet/pending/active/done (Wipe) -> entlassen, Daten bleiben
#   Ausscheiden:   Wipe done                                   -> zurueckgesetzt
#                  Wipe gesendet/pending/active, Intune weg   -> Auftrag geschickt (vermutlich schon ausgefuehrt)
#                  Wipe gesendet/pending/active               -> wird beim naechsten Start zurueckgesetzt
#                  kein Intune-Eintrag und Autopilot entfernt -> nicht mehr registriert
#   sonst (nicht gesendet, Fehler, failed, canceled, unbekannt, leer, Autopilot noch da) -> neutral
function Get-APZustand($V) {
    $w = "$($V.Wipe)"
    $ap = "$(if ($V.PSObject.Properties['Autopilot']) { $V.Autopilot })"
    $apWeg = $ap -in 'entfernt', 'nicht (mehr) da'
    if ((Get-APVorgangArt $V) -eq 'Zurueckziehen') {
        # nach dem Senden schreibt die Nachverfolgung den Stand der Retire-Aktion in Wipe (pending, active, done)
        if ($w -in 'gesendet', 'pending', 'active', 'done') { return [pscustomobject]@{ Text = 'Das Gerät wurde aus der Verwaltung der Schule entlassen. Die Daten auf dem Gerät bleiben erhalten.'; Sicher = $true } }
    } elseif ($w -eq 'done') {
        return [pscustomobject]@{ Text = 'Das Gerät wurde aus der Verwaltung der Schule entlassen und auf den Auslieferungszustand zurückgesetzt.'; Sicher = $true }
    } elseif (($w -in @('gesendet', 'pending', 'active')) -and ("$(if ($V.PSObject.Properties['Intune']) { $V.Intune })" -in @('weg', 'geloescht'))) {
        # Intune hat das Geraet entfernt, waehrend der Wipe noch als offen gilt: meist schon ausgefuehrt, aber nicht belegt
        return [pscustomobject]@{ Text = 'Das Gerät wurde aus der Verwaltung der Schule entlassen. Der Auftrag, es auf den Auslieferungszustand zurückzusetzen, wurde an das Gerät geschickt, dabei werden alle Daten darauf gelöscht.'; Sicher = $true }
    } elseif ($w -in 'gesendet', 'pending', 'active') {
        return [pscustomobject]@{ Text = 'Das Gerät wurde aus der Verwaltung der Schule entlassen. Es wird beim nächsten Start mit Internetverbindung auf den Auslieferungszustand zurückgesetzt, alle Daten darauf werden dabei gelöscht.'; Sicher = $true }
    } elseif ($w -eq 'kein Intune-Eintrag' -and $apWeg) {
        return [pscustomobject]@{ Text = 'Das Gerät wurde aus der Verwaltung der Schule entlassen und ist bei der Schule nicht mehr registriert.'; Sicher = $true }
    }
    return [pscustomobject]@{ Text = 'Die Schule nimmt das Gerät aus ihrer Verwaltung.'; Sicher = $false }
}
function Get-APZustandText($V) { return (Get-APZustand $V).Text }

# --- Name des bisherigen Benutzers fuer Ordner- und Dateinamen ---------------------------------------------------
# Die UPN-Form ist je Schule verschieden (NACHNAME.Vorname, Vorname.NACHNAME, vorname.nachname, Kuerzel). Bevorzugt kommen
# Vor- und Nachname aus Entra (Oberflaeche liest sie beim Erstellen der Pakete), sonst diese Regel:
#   ein Teil ganz in Grossbuchstaben = Nachname, die anderen = Vorname; zwei Teile ohne Grossschrift = vorname.nachname;
#   sonst der ganze Teil vor dem @ als Nachname. Ohne Benutzer: Nachname 'ohne-Benutzer'.
function Get-APNameAusUpn([string]$Upn) {
    $l = ("$Upn" -split '@')[0].Trim()
    if (-not $l) { return [pscustomobject]@{ Vorname = ''; Nachname = 'ohne-Benutzer' } }
    $teile = @($l -split '[._]' | Where-Object { $_ })
    $gross = @($teile | Where-Object { $_.Length -gt 1 -and $_ -cmatch '^[^a-zäöüß]+$' -and $_ -cmatch '[A-ZÄÖÜ]' })
    if ($teile.Count -ge 2 -and $gross.Count -eq 1) {
        return [pscustomobject]@{ Vorname = ((@($teile | Where-Object { $_ -cne $gross[0] }) -join ' ')); Nachname = $gross[0] }
    }
    if ($teile.Count -eq 2 -and -not $gross.Count) { return [pscustomobject]@{ Vorname = $teile[0]; Nachname = $teile[1] } }
    return [pscustomobject]@{ Vorname = ''; Nachname = $l }
}
# Teil eines Datei- oder Ordnernamens: Umlaute umschreiben (Dateinamen bleiben ASCII), nur Buchstaben, Ziffern, Bindestrich
function ConvertTo-APDateiTeil([string]$T) {
    $s = "$T".Trim()
    foreach ($p in @(@('ä', 'ae'), @('ö', 'oe'), @('ü', 'ue'), @('Ä', 'Ae'), @('Ö', 'Oe'), @('Ü', 'Ue'), @('ß', 'ss'))) { $s = $s.Replace($p[0], $p[1]) }
    $s = $s.Normalize([Text.NormalizationForm]::FormD)
    $s = -join @($s.ToCharArray() | Where-Object { [Globalization.CharUnicodeInfo]::GetUnicodeCategory($_) -ne [Globalization.UnicodeCategory]::NonSpacingMark })
    $s = ($s -replace '[\s_]+', '-') -replace '[^A-Za-z0-9-]', ''
    return ($s -replace '-{2,}', '-').Trim('-')
}
# Geraeteordner: Nachname_Vorname_Seriennummer (Teile, die fehlen, fallen weg); $Name aus Entra oder Get-APNameAusUpn
function Get-APGeraeteOrdnerName($Name, [string]$Seriennummer) {
    $teile = @((ConvertTo-APDateiTeil $Name.Nachname), (ConvertTo-APDateiTeil $Name.Vorname), (ConvertTo-APDateiTeil $Seriennummer)) | Where-Object { $_ }
    $n = $teile -join '_'
    if ($n.Length -gt 80) { $n = $n.Substring(0, 80).TrimEnd('_', '-') }
    return $n
}
# Hinweis fuer die Eltern (HTML im ZIP). Mit BitLocker-Schluessel, wenn einer gelesen wurde.
function Get-APElternHinweisHtml($Vorgang, [string]$TenantName, $Hash, [object[]]$Schluessel = @()) {
    $v = $Vorgang
    $ser = ("$($v.Seriennummer)" -replace '[^A-Za-z0-9_-]', '')
    $mitHash = [bool]($Hash -and "$($Hash.Hash)")
    $art = Get-APVorgangArt $v
    $schule = if ($mitHash) {
        "<p>Wechselt Ihr Kind an eine andere Schule, die Geräte mit <b>Windows Autopilot</b> verwaltet, geben Sie bitte die beiliegende Datei <b>${ser}_Autopilot-Import.csv</b> an die IT der neuen Schule weiter. Damit kann das Gerät dort wieder registriert werden.</p>`n" +
        "<p>Die Datei enthält die Seriennummer und eine technische Kennung des Geräts (Hardware-Hash), aber keine persönlichen Daten. Bitte nur an die IT der neuen Schule weitergeben.</p>"
    } else {
        '<p>Wechselt Ihr Kind an eine andere Schule, die Geräte mit <b>Windows Autopilot</b> verwaltet: Die IT der neuen Schule kann die dafür nötige technische Kennung des Geräts (Hardware-Hash) selbst am Gerät auslesen. Unserer Schule liegt diese Kennung nicht vor.</p>'
    }
    $tab = Get-APSchluesselTabelle $Schluessel
    $bl = if ($tab) {
        "<h2>BitLocker-Wiederherstellungsschlüssel</h2>`n" +
        '<p>Fragt das Gerät beim Start nach einem BitLocker-Wiederherstellungsschlüssel, geben Sie den Schlüssel aus dieser Tabelle ein. Die Schlüssel-ID am Bildschirm zeigt, welcher Schlüssel passt.</p>' + "`n$tab`n" +
        "<p>Bitte gut aufbewahren und nicht weitergeben.$(if ($art -ne 'Zurueckziehen') { ' Nach dem Zurücksetzen des Geräts gilt der Schlüssel nicht mehr.' })</p>"
    } else { '' }
    return @"
<!DOCTYPE html><html lang="de"><head><meta charset="utf-8"><title>Hinweis zum Gerät $ser</title>
<style>body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#222;max-width:760px}h1{font-size:20px}h2{font-size:16px;margin-top:22px}table{border-collapse:collapse;width:100%;margin:8px 0 16px}td,th{border:1px solid #bbb;padding:5px 8px;text-align:left;font-size:13px}th{background:#eee}.k{font-family:Consolas,monospace;font-size:15px}</style></head><body>
<h1>Hinweis zum Schulgerät</h1>
<table>
$(Get-APHtmlZeile 'Schule' $TenantName)
$(Get-APHtmlZeile 'Gerät' (Get-APGeraetText $v))
$(Get-APHtmlZeile 'Seriennummer' $v.Seriennummer)
$(Get-APHtmlZeile 'Datum' (ConvertTo-APDatumText $v.Start))
</table>
<p>$(ConvertTo-APHtml (Get-APZustandText $v))</p>
<h2>Neue Schule</h2>
$schule
$bl
<p>Das beiliegende Protokoll zeigt, was die Schule am Gerät gemacht hat.</p>
</body></html>
"@
}
# Mail an die Eltern je Geraet aus einer Vorlage (je Tenant aenderbar, Rechtsklick auf "Pakete fuer Eltern ...").
# Aufbau: erste Zeile "Betreff: ...", danach Absaetze, getrennt durch eine Leerzeile. Platzhalter in geschweiften Klammern.
# Ein Absatz, der nach dem Einsetzen leer ist (z. B. {BitLocker-Absatz} ohne Schluessel), faellt weg.
# Der Schluessel selbst steht nie im Mailtext (nur im ZIP). Die Signatur fuegt der Absender in Outlook ein.
$script:APMailPlatzhalter = @('Seriennummer', 'Geraet', 'Schule', 'Vorname', 'Nachname', 'Datum', 'ZipDatei', 'Zustand', 'Hash-Absatz', 'BitLocker-Absatz')
$script:APMailVorlageStandard = @'
Betreff: Schulgerät Ihres Kindes (Seriennummer {Seriennummer})

Sehr geehrte Eltern,

im Anhang finden Sie die Unterlagen zum Schulgerät Ihres Kindes ({Geraet}, Seriennummer {Seriennummer}) als ZIP-Datei {ZipDatei}. {Zustand}

{Hash-Absatz}

{BitLocker-Absatz}

Mit freundlichen Grüßen
'@
# Kopf der Vorlagendatei (Zeilen mit # am Anfang werden ignoriert)
$script:APMailVorlageKopf = @'
# Mailvorlage für "Pakete für Eltern". Zeilen mit # am Anfang werden ignoriert.
# Erste Zeile: Betreff: ...   Absätze durch eine Leerzeile trennen. Die Signatur fügst du in Outlook ein.
# Platzhalter: {Seriennummer} {Geraet} {Schule} {Vorname} {Nachname} {Datum} {ZipDatei} {Zustand} {Hash-Absatz} {BitLocker-Absatz}
# {Hash-Absatz} und {BitLocker-Absatz} sind fertige Sätze der App. Treffen sie nicht zu, sind sie leer und der Absatz fällt weg.
'@
function Get-APElternMail($Vorgang, [bool]$MitHash, [bool]$MitSchluessel, [string]$ZipName, [string]$Vorlage = '', [string]$TenantName = '', $Name = $null) {
    $v = $Vorgang
    $ser = ("$($v.Seriennummer)" -replace '[^A-Za-z0-9_-]', '')
    $werte = @{
        'Seriennummer'     = "$($v.Seriennummer)"
        'Geraet'           = (Get-APGeraetText $v)
        'Schule'           = "$TenantName".Trim()
        'Vorname'          = "$(if ($Name) { $Name.Vorname })"
        'Nachname'         = "$(if ($Name -and $Name.Nachname -ne 'ohne-Benutzer') { $Name.Nachname })"
        'Datum'            = (ConvertTo-APDatumText ("$($v.Start)" -replace ' .*$', ''))
        'ZipDatei'         = "$ZipName"
        'Zustand'          = (Get-APZustandText $v)
        'Hash-Absatz'      = $(if ($MitHash) { "Wechselt Ihr Kind an eine Schule, die Geräte mit Windows Autopilot verwaltet, geben Sie bitte die Datei ${ser}_Autopilot-Import.csv aus der ZIP-Datei an die IT der neuen Schule weiter." } else { 'Wechselt Ihr Kind an eine Schule, die Geräte mit Windows Autopilot verwaltet, kann die IT der neuen Schule das Gerät dort selbst neu registrieren.' })
        'BitLocker-Absatz' = $(if ($MitSchluessel) { 'Fragt das Gerät beim Start nach einem BitLocker-Wiederherstellungsschlüssel: Er steht in der Datei Hinweis_fuer_Eltern.html in der ZIP-Datei. Bitte gut aufbewahren und nicht weitergeben.' } else { '' })
    }
    $text = if ("$Vorlage".Trim()) { "$Vorlage" } else { $script:APMailVorlageStandard }
    $zeilen = @(($text -replace "`r", '') -split "`n" | Where-Object { $_ -notmatch '^\s*#' })
    $betreff = ''
    $i = 0; while ($i -lt $zeilen.Count -and -not $zeilen[$i].Trim()) { $i++ }
    if ($i -lt $zeilen.Count -and $zeilen[$i] -match '^\s*Betreff:\s*(.*)$') { $betreff = $Matches[1]; $i++ }
    $rest = if ($i -lt $zeilen.Count) { ($zeilen[$i..($zeilen.Count - 1)] -join "`n") } else { '' }
    $ersetze = { param($s) foreach ($k in $werte.Keys) { $s = $s.Replace("{$k}", "$($werte[$k])") }; (($s -replace '\(\s*,\s*', '(') -replace '[ \t]{2,}', ' ') -replace '[ \t]+(\r?\n|$)', '$1' }
    $absaetze = @(($rest -split "\n\s*\n") | ForEach-Object { (& $ersetze $_).Trim() } | Where-Object { $_ })
    if (-not $betreff) { $betreff = 'Schulgerät Ihres Kindes (Seriennummer {Seriennummer})' }
    return [pscustomobject]@{ Betreff = (& $ersetze $betreff).Trim(); Absaetze = $absaetze }
}
# Mail als Text (Vorschau, Tests)
function ConvertTo-APMailText($Mail) {
    return ((@("Betreff: $($Mail.Betreff)", '') + (@($Mail.Absaetze) -join "`n`n").Split("`n")) -join "`r`n")
}
# Vorlage des Tenants lesen (leer = Standard); Datei Mailvorlage_<Tenant>.txt im Datenordner des Moduls (UTF-8)
function Get-APMailVorlageDatei([string]$Tenant, [string]$Dir = '') {
    $k = ("$Tenant" -replace '[^A-Za-z0-9_-]', '')
    if (-not $k) { throw 'Tenant fehlt' }
    return (Join-Path $(if ($Dir) { $Dir } else { Get-APArchivDir }) "Mailvorlage_$k.txt")
}
function Get-APMailVorlage([string]$Tenant, [string]$Dir = '') {
    $f = Get-APMailVorlageDatei $Tenant $Dir
    if (Test-Path -LiteralPath $f) { return [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8) }
    return ''
}
# Vorlage anlegen, falls es sie noch nicht gibt (Standardtext mit Erklaerung); Rueckgabe: Pfad
function Initialize-APMailVorlage([string]$Tenant, [string]$Dir = '', [switch]$Neu) {
    $f = Get-APMailVorlageDatei $Tenant $Dir
    if ($Neu -or -not (Test-Path -LiteralPath $f)) { [IO.File]::WriteAllText($f, (($script:APMailVorlageKopf + "`n" + $script:APMailVorlageStandard) -replace "`r?`n", "`r`n"), (New-Object Text.UTF8Encoding($true))) }
    return $f
}
# Platzhalter in einer Vorlage, die die App nicht kennt (Tippfehler) - fuer einen Hinweis
function Get-APMailVorlageFremd([string]$Vorlage) {
    return @([regex]::Matches("$Vorlage", '\{([^{}\r\n]{1,40})\}') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $script:APMailPlatzhalter -notcontains $_ } | Select-Object -Unique)
}
# Betreff nach RFC 2047 (UTF-8, Base64), in Stuecken unter 75 Zeichen je Wort, nie mitten in einem Zeichen geteilt
function ConvertTo-APMimeKopf([string]$T) {
    if ($T -notmatch '[^\x20-\x7E]') { return $T }
    $teile = @(); $s = "$T"
    while ($s.Length) { $n = [Math]::Min(12, $s.Length); if ($n -lt $s.Length -and [char]::IsHighSurrogate($s[$n - 1])) { $n-- }; $teile += "=?utf-8?B?$([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($s.Substring(0, $n))))?="; $s = $s.Substring($n) }
    return ($teile -join "`r`n ")
}
function ConvertTo-APBase64Zeilen([byte[]]$Bytes) {
    $b = [Convert]::ToBase64String($Bytes)
    return ((@(for ($i = 0; $i -lt $b.Length; $i += 76) { $b.Substring($i, [Math]::Min(76, $b.Length - $i)) })) -join "`r`n")
}
# Mail-Entwurf (.eml): X-Unsent: 1 -> Outlook (klassisch) oeffnet ihn als neuen, ungesendeten Entwurf mit Anhang.
# Am 30.11.2026 im klassischen Outlook 16 geprueft (HTML, Empfaenger, Anhang, Umlaute). Signatur kommt nicht von selbst.
# Ohne BOM, CRLF. $An darf leer sein.
function New-APElternEml($Mail, [string]$An, [string]$Anhang, [string]$Datei) {
    $enc = { param($t) [Net.WebUtility]::HtmlEncode("$t") }
    $html = "<html><head><meta charset=`"utf-8`"></head><body style=`"font-family:Calibri,Arial,sans-serif;font-size:11pt`">" +
    (@($Mail.Absaetze | ForEach-Object { "<p>$((& $enc $_) -replace '\r?\n', '<br>')</p>" }) -join '') + '<p>&nbsp;</p></body></html>'
    $grenze = 'HU-AP-' + [guid]::NewGuid().ToString('N')
    $an = ("$An" -replace '[\r\n]', '').Trim()
    $z = @('X-Unsent: 1', "To: $an", "Subject: $(ConvertTo-APMimeKopf $Mail.Betreff)", 'MIME-Version: 1.0', 'Content-Type: multipart/mixed;', " boundary=`"$grenze`"", '',
        "--$grenze", 'Content-Type: text/html; charset=utf-8', 'Content-Transfer-Encoding: base64', '', (ConvertTo-APBase64Zeilen ([Text.Encoding]::UTF8.GetBytes($html))))
    if ($Anhang) {
        $n = ([IO.Path]::GetFileName($Anhang) -replace '[^A-Za-z0-9._-]', '_')
        $z += @("--$grenze", "Content-Type: application/zip; name=`"$n`"", "Content-Disposition: attachment; filename=`"$n`"", 'Content-Transfer-Encoding: base64', '',
            (ConvertTo-APBase64Zeilen ([IO.File]::ReadAllBytes($Anhang))))
    }
    $z += "--$grenze--"
    [IO.File]::WriteAllText($Datei, (($z -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding($false)))
}
# Sammel-ZIP fuer den Kustoden: alle Dateien unter $Ordner (Geraeteordner + Uebersicht), ohne die ZIP selbst
function New-APSammelZip([string]$Ordner, [string]$ZipName) {
    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop } catch { }
    try { Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop } catch { }
    $ziel = Join-Path $Ordner $ZipName
    if (Test-Path -LiteralPath $ziel) { Remove-Item -LiteralPath $ziel -Force }
    $basis = (Get-Item -LiteralPath $Ordner).FullName.TrimEnd('\') + '\'
    $dateien = @(Get-ChildItem -LiteralPath $Ordner -Recurse -File | Where-Object { $_.FullName -ne $ziel })
    $zip = [IO.Compression.ZipFile]::Open($ziel, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($f in $dateien) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f.FullName, $f.FullName.Substring($basis.Length).Replace('\', '/')) }
    } finally { $zip.Dispose() }
    return $ziel
}
function New-APAusPaket($Vorgang, [string]$TenantName, $Hash, [string]$Ordner, [object[]]$Schluessel = @(), [string]$ZipName = '') {
    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop } catch { }
    try { Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop } catch { }
    $v = $Vorgang
    $ser = ("$($v.Seriennummer)" -replace '[^A-Za-z0-9_-]', '')
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("hu-ap-paket-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
        # Protokoll und Import-CSV (ohne Schluessel) ueber den Temp-Ordner; der Hinweis mit Schluessel geht direkt in die ZIP,
        # damit der Schluessel nie als Datei im Temp-Ordner liegt
        [void](Write-APAusProtokoll $v $TenantName $Hash $tmp)
        $anl = Get-APElternHinweisHtml $v $TenantName $Hash $Schluessel
        $zip = Join-Path $Ordner $(if ($ZipName) { $ZipName } else { "${ser}_$(Get-APNachname $v.Benutzer)_Ausscheiden.zip" })
        if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
        [IO.Compression.ZipFile]::CreateFromDirectory($tmp, $zip)
        $za = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Update)
        try {
            $sw = New-Object IO.StreamWriter(($za.CreateEntry('Hinweis_fuer_Eltern.html')).Open(), (New-Object Text.UTF8Encoding($true)))
            try { $sw.Write($anl) } finally { $sw.Dispose() }
        } finally { $za.Dispose() }
        return $zip
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
# Uebergabe-Bestaetigung mit BitLocker-Schluessel - NUR zum Drucken, wird nicht dauerhaft gespeichert
function Write-APUebergabe($Vorgang, [string]$TenantName, [object[]]$Schluessel, [string]$Datei) {
    $v = $Vorgang
    $k = Get-APSchluesselTabelle $Schluessel
    if (-not $k) { $k = '<table><tr><td>kein Wiederherstellungsschlüssel gefunden</td></tr></table>' }
    $html = @"
<!DOCTYPE html><html lang="de"><head><meta charset="utf-8"><title>Übergabe $(ConvertTo-APHtml $v.Seriennummer)</title>
<style>body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#222;max-width:820px}table{border-collapse:collapse;width:100%;margin:8px 0 16px}td,th{border:1px solid #bbb;padding:5px 8px;text-align:left;font-size:13px}th{background:#eee}.k{font-family:Consolas,monospace;font-size:15px}.u{margin-top:48px;display:flex;gap:48px}.u div{flex:1;border-top:1px solid #333;padding-top:4px;font-size:12px}</style></head><body>
<h1>Übergabe-Bestätigung</h1>
<table>
$(Get-APHtmlZeile 'Schule' $TenantName)
$(Get-APHtmlZeile 'Datum' ((Get-Date).ToString('dd.MM.yyyy')))
$(Get-APHtmlZeile 'Gerät' (Get-APGeraetText $v))
$(Get-APHtmlZeile 'Seriennummer' $v.Seriennummer)
$(Get-APHtmlZeile 'Bisheriger Benutzer' $v.Benutzer)
</table>
<p>Das Gerät wurde aus der Verwaltung der Schule entlassen (Zurückziehen). Die Daten auf dem Gerät bleiben erhalten.
Die Anmeldung ist weiterhin nur mit dem bisherigen Schulkonto möglich. Wird dieses nach dem Schulaustritt deaktiviert, ist eine Anmeldung nur noch mit einem vorhandenen lokalen Konto möglich.
<b>Empfehlung:</b> Daten sichern und Windows anschließend selbst neu einrichten.</p>
<h2>BitLocker-Wiederherstellungsschlüssel</h2>
<p>Gut aufbewahren. Wird beim Start ein Wiederherstellungsschlüssel verlangt, ist er hier zu finden.</p>
$k
<div class="u"><div>Schule</div><div>Erziehungsberechtigte(r)</div></div>
</body></html>
"@
    [IO.File]::WriteAllText($Datei, $html, (New-Object Text.UTF8Encoding($true)))
}


# --- Aufbewahrung (Konzept 4.7, Betreiber 26.10.: 6 Monate): alte Protokoll-/Paket-Ordner finden -------------------
# Ordner Ausscheiden\<Tenant>\<yyyy-MM-dd>\ - das Datum im Ordnernamen zaehlt. Geloescht wird nur nach Rueckfrage.
function Get-APAlteProtokolle([int]$Monate = 6, [string]$Dir = '') {
    $base = Join-Path $(if ($Dir) { $Dir } else { Get-APArchivDir }) 'Ausscheiden'
    if (-not (Test-Path -LiteralPath $base)) { return @() }
    $grenze = (Get-Date).Date.AddMonths(-$Monate)
    foreach ($t in @(Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue)) {
        foreach ($d in @(Get-ChildItem -LiteralPath $t.FullName -Directory -ErrorAction SilentlyContinue)) {
            $dt = [datetime]::MinValue
            if ([datetime]::TryParseExact($d.Name, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$dt) -and $dt -lt $grenze) {
                [pscustomobject]@{ Tenant = $t.Name; Datum = $d.Name; Pfad = $d.FullName; Dateien = @(Get-ChildItem -LiteralPath $d.FullName -Recurse -File -ErrorAction SilentlyContinue).Count }
            }
        }
    }
}
# abgeschlossene Vorgaenge aelter als die Grenze (enthalten UPN) - fuer das Aufraeumen der Vorgangsliste
function Select-APVorgaengeBehalten([object[]]$Vorgaenge, [int]$Monate = 6) {
    $grenze = (Get-Date).AddMonths(-$Monate)
    foreach ($v in @($Vorgaenge)) {
        $dt = [datetime]::MinValue
        $alt = ([datetime]::TryParse("$($v.Start)", [ref]$dt) -and $dt -lt $grenze)
        $offen = -not ("$($v.Intune)" -in 'geloescht', 'weg' -or "$($v.Autopilot)" -eq 'wiederholt' -or ("$($v.Intune)" -eq 'kein Eintrag' -and "$($v.Autopilot)" -in 'entfernt', 'nicht (mehr) da'))
        if (-not $alt -or $offen) { $v }
    }
}
