#Requires -Version 5.1
<#
.SYNOPSIS
    Windows-Updates ueber mehrere Tenants (ab 2.6.3): Versionen und Patchstand der Geraete,
    Update-Ringe, Feature-, Qualitaets- und Treiber-Update-Profile mit Zuweisungen und Pausen.
.DESCRIPTION
    Graph (beta; lesen, ab Schritt 2 auch anlegen, aendern, zuweisen, loeschen):
      /deviceManagement/managedDevices                     Windows-Geraete (osVersion, letzter Sync)
      /deviceManagement/windowsUpdateCatalogItems          Qualitaets-Updates mit Build-Revisionen und Datum (Patchstand)
      /deviceManagement/deviceConfigurations               Update-Ringe (windowsUpdateForBusinessConfiguration)
      /deviceManagement/windowsFeatureUpdateProfiles       Zielversion (z. B. Windows 11, Version 25H2)
      /deviceManagement/windowsQualityUpdateProfiles       Expedite-Richtlinien
      /deviceManagement/windowsQualityUpdatePolicies       Qualitaets-Update-Richtlinien
      /deviceManagement/windowsDriverUpdateProfiles        Treiber-Updates
    Rechte: DeviceManagementManagedDevices.Read.All, DeviceManagementConfiguration.Read.All, Group.Read.All.
    Quellen: learn.microsoft.com/graph/api/resources/intune-deviceconfig-windowsupdateforbusinessconfiguration,
             learn.microsoft.com/graph/api/resources/intune-softwareupdate-windowsqualityupdatecatalogitem (beta)
.NOTES
    Zielmaschine: der PC, auf dem HU-MultiTenant laeuft. Nutzt Invoke-HUIntuneGraph/Get-HUIntuneGraphAll aus HU.Intune.
#>

# Windows-Build -> Version (Windows 11 ab Build 22000). Unbekannte Builds erscheinen als "Build N".
$script:HUWuBuilds = @{   # Hashtable (nicht [ordered]: dort waere [int] ein Positions-Index)
    19044 = @('Windows 10', '21H2'); 19045 = @('Windows 10', '22H2')
    22000 = @('Windows 11', '21H2'); 22621 = @('Windows 11', '22H2'); 22631 = @('Windows 11', '23H2')
    26100 = @('Windows 11', '24H2'); 26200 = @('Windows 11', '25H2')
    # Server und LTSC melden sich ebenfalls als "Windows"
    14393 = @('Windows 10', '1607 / Server 2016'); 17763 = @('Windows 10', '1809 LTSC / Server 2019'); 20348 = @('Windows Server', '2022')
}
# Neuere Versionen (z. B. 26H2) liefert der Update-Katalog von Microsoft selbst (versionName/productName) - die Liste oben ist nur der Rueckfall.
$script:HUWuStaleDays = 30
$script:HUWuSupportDays = 75   # kein Sicherheitspatch seit so vielen Tagen = Version ohne Support
$script:HUWuWin10End = [datetime]'2025-10-14'   # Ende Windows 10 22H2, danach nur ESU: https://learn.microsoft.com/lifecycle/products/windows-10-enterprise-and-education

# '10.0.26200.6899' -> @{ Build; Ubr; Product; Version; Label }. Mit -Catalog: Name aus dem Microsoft-Katalog (auch neue Versionen)
function Get-HUWuBuildInfo([string]$OsVersion, [hashtable]$Catalog = $null) {
    $r = [pscustomobject]@{ Build = 0; Ubr = 0; Product = ''; Version = ''; Label = 'unbekannt' }
    $p = @("$OsVersion".Trim() -split '\.')
    if ($p.Count -lt 3) { return $r }
    $b = 0; $u = 0
    if (-not [int]::TryParse($p[2], [ref]$b)) { return $r }
    if ($p.Count -ge 4) { [void][int]::TryParse($p[3], [ref]$u) }
    $r.Build = $b; $r.Ubr = $u
    $named = $null
    if ($Catalog -and $Catalog.ContainsKey($b)) { $named = @(@($Catalog[$b]) | Where-Object { $_.VersionName } | Select-Object -First 1)[0] }
    if ($named) { $r.Product = $(if ($named.ProductName) { $named.ProductName } else { 'Windows' }); $r.Version = $named.VersionName }
    elseif ($script:HUWuBuilds.ContainsKey($b)) { $r.Product = $script:HUWuBuilds[$b][0]; $r.Version = $script:HUWuBuilds[$b][1] }
    else { $r.Product = $(if ($b -ge 22000) { 'Windows 11' } else { 'Windows 10' }); $r.Version = "Build $b (Vorschau oder unbekannt)" }
    $r.Label = $(if ($r.Version -like "Build *") { "$($r.Product) $($r.Version)" } else { "$($r.Product) $($r.Version) ($b)" })
    return $r
}

# Qualitaets-Update-Katalog -> Build -> Liste @{ Ubr; Date; Security; Name } (neueste zuerst)
function ConvertFrom-HUWuCatalog([object[]]$Items) {
    $map = @{}; $n = 0
    foreach ($it in @($Items)) {
        if (-not $it -or "$($it.'@odata.type')" -notmatch 'windowsQualityUpdateCatalogItem') { continue }
        $sec = "$($it.classification)" -eq 'security'
        # Ein Katalogeintrag kann je Build mehrere Revisionen haben (z. B. 26200.9911 und 26200.9974 im selben Monats-Update) - Key haelt sie zusammen
        $n++; $id = "$($it.PSObject.Properties['id'] | ForEach-Object { $_.Value })"
        $key = $(if ($id) { $id } elseif ("$($it.displayName)") { "$($it.displayName)" } else { "#$n" })
        foreach ($rv in @($it.productRevisions)) {
            $ob = $rv.osBuild
            if (-not $ob) { continue }
            $b = 0; $u = 0
            if (-not [int]::TryParse("$($ob.buildNumber)", [ref]$b) -or -not [int]::TryParse("$($ob.updateBuildRevision)", [ref]$u)) { continue }
            $d = $null
            foreach ($v in "$($rv.releaseDateTime)", "$($it.releaseDateTime)") { if ($v) { try { $d = [datetime]::Parse($v, [Globalization.CultureInfo]::InvariantCulture); break } catch { } } }
            if (-not $map.ContainsKey($b)) { $map[$b] = New-Object System.Collections.Generic.List[object] }
            $map[$b].Add([pscustomobject]@{ Ubr = $u; Date = $d; Security = $sec; Name = "$($it.displayName)"; Kb = "$($it.kbArticleId)"; VersionName = "$($rv.versionName)"; ProductName = "$($rv.productName)"; Key = $key })
        }
    }
    $out = @{}
    foreach ($k in $map.Keys) { $out[$k] = @($map[$k] | Sort-Object Ubr -Descending) }
    return $out
}

# Sicherheitsupdates eines Builds, je Katalogeintrag eines (neueste zuerst): @{ Key; Min; Max; Date; Revs }.
# Ein Update hat oft mehrere Revisionen (zwei Linien, z. B. 26200.10185 und 26200.10248); Revs nennt alle.
# Reihenfolge nach Datum, nicht nach Revision: die Linien aufeinanderfolgender Updates ueberlappen (Nachschub .10187 liegt unter .10248 des Updates davor).
function Get-HUWuSecUpdate([hashtable]$Catalog, [int]$Build) {
    if (-not $Catalog -or -not $Catalog.ContainsKey($Build)) { return @() }
    $sec = @(@($Catalog[$Build]) | Where-Object { $_.Security })
    if (-not $sec.Count) { return @() }
    return @($sec | Group-Object { if ($_.PSObject.Properties['Key'] -and "$($_.Key)") { "$($_.Key)" } else { "ubr:$($_.Ubr)" } } | ForEach-Object {
            $u = @($_.Group | Sort-Object Ubr)
            [pscustomobject]@{ Key = $_.Name; Min = $u[0].Ubr; Max = $u[-1].Ubr; Date = @($u | Where-Object { $_.Date } | ForEach-Object { $_.Date }) | Select-Object -First 1; Revs = @($u | ForEach-Object { $_.Ubr }) }
        } | Sort-Object @{ Expression = { if ($_.Date) { $_.Date } else { [datetime]::MinValue } }; Descending = $true }, @{ Expression = { $_.Min }; Descending = $true })
}

# Anzahl fehlender Sicherheitsupdates aus der Liste von Get-HUWuSecUpdate (neueste zuerst).
# Installiert ist das Update mit der hoechsten Katalog-Revision, die nicht ueber dem Stand des Geraets liegt; es fehlen alle, die danach erschienen sind.
# Liegt der Stand unter allen Revisionen des Katalogs, fehlen alle (der Katalog enthaelt nicht jeden aelteren Stand).
function Get-HUWuMissingOf([object[]]$Updates, [int]$Ubr) {
    $best = -1; $idx = -1
    for ($i = 0; $i -lt @($Updates).Count; $i++) {
        foreach ($r in @($Updates[$i].Revs)) { if ($r -le $Ubr -and $r -gt $best) { $best = $r; $idx = $i } }
    }
    if ($idx -lt 0) { return @($Updates).Count }
    return $idx
}

# Patchstand eines Geraets: Anzahl Sicherheitsupdates des Builds, die nach dem installierten erschienen sind.
# 0 = aktuell, 1 = zurueck, 2+ = veraltet; ohne Katalog-Eintrag fuer den Build = unbekannt.
function Get-HUWuPatchState($Info, [hashtable]$Catalog) {
    if (-not $Info -or -not $Info.Build) { return 'unbekannt' }
    $upd = @(Get-HUWuSecUpdate $Catalog $Info.Build)
    if (-not $upd.Count) { return 'unbekannt' }
    $missing = Get-HUWuMissingOf $upd $Info.Ubr
    if ($missing -eq 0) { return 'aktuell' }
    if ($missing -eq 1) { return 'zurueck' }
    return 'veraltet'
}

# Wie viele Sicherheitsupdates fehlen (fuer die Geraeteliste)
function Get-HUWuMissingCount($Info, [hashtable]$Catalog) {
    if (-not $Info -or -not $Info.Build -or -not $Catalog -or -not $Catalog.ContainsKey($Info.Build)) { return $null }
    return (Get-HUWuMissingOf @(Get-HUWuSecUpdate $Catalog $Info.Build) $Info.Ubr)
}

# Frist eines Tenants in Tagen: so lange nach Erscheinen darf ein Sicherheitsupdate fehlen, ohne dass das Geraet als zurueck gilt.
# Je zugewiesenem Update-Ring: Aufschub Qualitaet + Frist Qualitaet + Nachfrist; der laengste Ring gilt (welcher Ring fuer welches Geraet gilt, ist nicht bekannt).
# Ring ohne Frist: Aufschub + HUWuNoDeadlineDays. Kein zugewiesener Ring oder Zuweisung nicht lesbar: HUWuGraceDefault. Pausen bleiben unberuecksichtigt.
$script:HUWuGraceDefault = 10
$script:HUWuNoDeadlineDays = 7
function Get-HUWuGrace([object[]]$Policies) {
    $best = $null; $name = ''; $unread = $false
    foreach ($r in @($Policies | Where-Object { $_ -and "$($_.Art)" -eq 'Update-Ring' })) {
        if ("$($r.Zuweisung)" -like 'nicht lesbar*') { $unread = $true; continue }
        if (-not @($r.AsgList | Where-Object { $_ -and "$($_.Key)" -notlike 'exclude*' -and "$($_.Ziel)" -notlike 'Ausschluss*' }).Count) { continue }
        $o = $r.Raw
        $g = { param($n) $v = 0; if ($o -and $o.PSObject.Properties[$n] -and $null -ne $o.$n -and [int]::TryParse("$($o.$n)", [ref]$v)) { $v } else { $null } }
        $qd = & $g 'qualityUpdatesDeferralPeriodInDays'; $dq = & $g 'deadlineForQualityUpdatesInDays'; $gp = & $g 'deadlineGracePeriodInDays'
        $d = $(if ($null -ne $qd) { $qd } else { 0 }) + $(if ($null -ne $dq) { $dq + $(if ($null -ne $gp) { $gp } else { 0 }) } else { $script:HUWuNoDeadlineDays })
        if ($null -eq $best -or $d -gt $best) { $best = $d; $name = "$($r.Name)" }
    }
    if ($unread -or $null -eq $best) {
        return [pscustomobject]@{ Days = $script:HUWuGraceDefault; Source = $(if ($unread) { 'Standard (Zuweisung eines Rings nicht lesbar)' } else { 'Standard (kein zugewiesener Ring)' }) }
    }
    return [pscustomobject]@{ Days = [int]$best; Source = "Ring '$name'" }
}

# Bis wann muessen die fehlenden Sicherheitsupdates eines Geraets installiert sein?
# Due = fruehestes Fristende ueber alle fehlenden Updates (Erscheinungsdatum + Frist in Tagen); $null, wenn nichts fehlt, der Build
# nicht im Katalog steht oder einem fehlenden Update das Datum fehlt (NoDate). Einstufung und angezeigtes Datum kommen beide von hier.
function Get-HUWuDue($Info, [hashtable]$Catalog, [int]$Days) {
    $r = [pscustomobject]@{ Missing = 0; Due = $null; NoDate = $false }
    if (-not $Info -or -not $Info.Build) { return $r }
    $upd = @(Get-HUWuSecUpdate $Catalog $Info.Build)
    if (-not $upd.Count) { return $r }
    $m = Get-HUWuMissingOf $upd $Info.Ubr
    $r.Missing = $m
    $due = $null
    for ($i = 0; $i -lt $m; $i++) {
        if (-not $upd[$i].Date) { $r.NoDate = $true; return $r }
        $x = ([datetime]$upd[$i].Date).AddDays([Math]::Max(0, $Days))
        if ($null -eq $due -or $x -lt $due) { $due = $x }
    }
    $r.Due = $due
    return $r
}

# Fehlen dem Geraet nur Sicherheitsupdates, die juenger sind als die Frist? (Update ohne Datum: nie in der Frist)
function Test-HUWuInGrace($Info, [hashtable]$Catalog, [int]$Days, [datetime]$Now = (Get-Date)) {
    if ($Days -le 0) { return $false }
    $x = Get-HUWuDue $Info $Catalog $Days
    return [bool]($x.Missing -gt 0 -and -not $x.NoDate -and $x.Due -and $Now -le $x.Due)
}

# Die Zustaende eines Geraets in der Anzeige - die EINE Stelle fuer Reihenfolge, Namen, Hilfetexte und Farben (Color = Zeile der Geraeteliste, Accent = Zahl und Balken im Kopf).
# Jedes Geraet hat genau einen Zustand; die Zahlen einer Zeile ergeben deshalb zusammen immer die Geraetezahl.
# Neuer Zustand: hier eintragen und in Get-HUWuStateOf zuordnen - Uebersicht, Filter, Hilfetexte und Kurzfassung lesen von hier.
function Get-HUWuStates {
    $ae = [char]0xE4; $ue = [char]0xFC; $gU = [char]0xDC   # nicht $UE: Variablennamen unterscheiden Gross und Klein nicht
    return @(
        [pscustomobject]@{ Key = 'aktuell'; Name = 'Aktuell'; Color = '#E0E0E0'; Accent = '#81C784'; Tip = "Das neueste Sicherheitsupdate der Windows-Version ist installiert." }
        [pscustomobject]@{ Key = 'frist'; Name = "Frist l${ae}uft"; Color = '#90CAF9'; Accent = '#BBBBBB'; Tip = "Ein neues Sicherheitsupdate fehlt noch, die Frist daf${ue}r ist aber nicht um. Die Frist kommt aus dem Update-Ring: Aufschub + Frist + Nachfrist f${ue}r Qualit${ae}tsupdates, gerechnet ab dem Erscheinen des Updates. Das Ger${ae}t installiert von selbst, es ist nichts zu tun." }
        [pscustomobject]@{ Key = 'ueberfaellig'; Name = "${gU}berf${ae}llig"; Color = '#EF9A9A'; Accent = '#F44336'; Tip = "Ein Sicherheitsupdate fehlt, obwohl die Frist aus dem Update-Ring um ist, und das Ger${ae}t meldet sich bei Intune. Hier lohnt das Nachsehen: Neustart offen, Update-Fehler, zu wenig Speicher oder kein Ring zugewiesen." }
        [pscustomobject]@{ Key = 'keinsync'; Name = 'Kein Sync'; Color = '#AAAAAA'; Accent = '#FFB74D'; Tip = "Das Ger${ae}t hat sich seit ${ue}ber $($script:HUWuStaleDays) Tagen nicht bei Intune gemeldet (letzter Sync). Der Patchstand ist nur der vom letzten Sync, ein Update-Ring erreicht das Ger${ae}t erst wieder, wenn es online ist. Z${ae}hlt deshalb nicht als ${ue}berf${ae}llig." }
        [pscustomobject]@{ Key = 'unbekannt'; Name = 'Unbekannt'; Color = '#AAAAAA'; Accent = '#858585'; Tip = "F${ue}r diese Windows-Version steht kein Sicherheitsupdate im Katalog von Intune (sehr neue oder sehr alte Version), der Patchstand l${ae}sst sich nicht bestimmen." }
    )
}
function Get-HUWuStateName([string]$Key) { foreach ($s in @(Get-HUWuStates)) { if ($s.Key -eq $Key) { return "$($s.Name)" } }; return $Key }
function Get-HUWuStaleDays { return [int]$script:HUWuStaleDays }

# Zustand eines Geraets (Schluessel aus Get-HUWuStates). "Kein Sync" hat Vorrang vor allem anderen.
# Ohne das Feld Zustand (aeltere Daten) wird er aus Patchstand und OhneSync abgeleitet.
function Get-HUWuStateOf($Device) {
    if (-not $Device) { return 'unbekannt' }
    if ($Device.PSObject.Properties['Zustand'] -and "$($Device.Zustand)") { return "$($Device.Zustand)" }
    if ($Device.PSObject.Properties['OhneSync'] -and $Device.OhneSync) { return 'keinsync' }
    switch ("$(if ($Device.PSObject.Properties['Patchstand']) { $Device.Patchstand })") {
        'aktuell' { return 'aktuell' } 'frist' { return 'frist' } 'zurueck' { return 'ueberfaellig' } 'veraltet' { return 'ueberfaellig' }
    }
    return 'unbekannt'
}

# Zaehlt die Geraete je Zustand: geordnete Tabelle mit jedem Schluessel aus Get-HUWuStates (auch 0); unbekannte Schluessel landen bei 'unbekannt'.
function Get-HUWuStateCounts([object[]]$Devices) {
    $c = [ordered]@{}; foreach ($s in @(Get-HUWuStates)) { $c[$s.Key] = 0 }
    foreach ($d in @($Devices | Where-Object { $_ })) { $k = Get-HUWuStateOf $d; if (-not $c.Contains($k)) { $k = 'unbekannt' }; $c[$k]++ }
    return $c
}

# Frist auf die Geraete eines Inventars anwenden. Patchstand 'zurueck'/'veraltet' wird 'frist', wenn nur junge Updates fehlen (Fehlend bleibt die echte Zahl).
# Dazu je Geraet: Zustand (siehe Get-HUWuStates), FristBis (Fristende, solange die Frist laeuft) und UeberfaelligTage (ganze Tage seit dem Fristende).
function Set-HUWuGrace($Inventory, [datetime]$Now = (Get-Date)) {
    $gr = Get-HUWuGrace @($Inventory.Policies)
    $Inventory | Add-Member -NotePropertyName Frist -NotePropertyValue $gr -Force
    foreach ($d in @($Inventory.Devices | Where-Object { $_ })) {
        $bis = $null; $tage = $null
        if ("$($d.Patchstand)" -in 'zurueck', 'veraltet', 'frist') {
            $bi = Get-HUWuBuildInfo "$($d.Build)"
            $x = Get-HUWuDue $bi $Inventory.Catalog $gr.Days
            if ($x.Missing -gt 0 -and -not $x.NoDate -and $x.Due) {
                if ($gr.Days -gt 0 -and $Now -le $x.Due) { $d.Patchstand = 'frist'; $bis = $x.Due }
                else { if ("$($d.Patchstand)" -eq 'frist') { $d.Patchstand = Get-HUWuPatchState $bi $Inventory.Catalog }; $tage = [int][Math]::Max(0, [Math]::Floor(($Now - $x.Due).TotalDays)) }
            }
            elseif ("$($d.Patchstand)" -eq 'frist') { $d.Patchstand = Get-HUWuPatchState $bi $Inventory.Catalog }
        }
        $d | Add-Member -NotePropertyName Zustand -NotePropertyValue '' -Force
        $d | Add-Member -NotePropertyName FristBis -NotePropertyValue $bis -Force
        $d | Add-Member -NotePropertyName UeberfaelligTage -NotePropertyValue $tage -Force
        $d.Zustand = Get-HUWuStateOf $d
    }
}

# Neuestes Sicherheitsupdate je Build (fuer die Anzeige); hat es mehrere Revisionen, steht die hoechste dahinter
function Get-HUWuLatestText([hashtable]$Catalog, [int]$Build) {
    $l = @(Get-HUWuSecUpdate $Catalog $Build) | Select-Object -First 1
    if (-not $l) { return '' }
    return "$Build.$($l.Min)$(if ($l.Max -ne $l.Min) { " bzw. .$($l.Max)" })$(if ($l.Date) { " vom $($l.Date.ToString('dd.MM.yyyy'))" })"
}

function Get-HUWuDate($v) {
    if (-not "$v") { return $null }
    try { $d = [datetime]::Parse("$v", [Globalization.CultureInfo]::InvariantCulture); if ($d.Year -lt 2000) { return $null }; return $d } catch { return $null }
}

# Zuweisungen als Text (Gruppen ueber Namen)
function Get-HUWuAssignText([object[]]$Assignments, [hashtable]$Names) {
    $t = @(foreach ($a in @($Assignments | Where-Object { $_ })) {
            try { "$((ConvertFrom-HUAssignment ([pscustomobject]@{ target = $a.target; intent = ''; settings = $null }) $Names).Ziel)" } catch { '?' }
        })
    if (-not $t.Count) { return 'nicht zugewiesen' }
    # Einschliessen zuerst, Ausschluesse dahinter - sonst liest sich 'Ausschluss: X, Alle Geraete' wie zwei Ausschluesse
    $inc = @($t | Where-Object { $_ -notlike 'Ausschluss*' }); $exc = @($t | Where-Object { $_ -like 'Ausschluss*' })
    return ((@(($inc -join ', '), ($exc -join ', ')) | Where-Object { $_ }) -join '; ')
}

# Alles eines Tenants lesen. Fehler einzelner Teile landen in Errors (der Rest bleibt nutzbar).
function Get-HUWuInventory {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [hashtable]$Catalog = $null, [datetime]$Now = (Get-Date))
    $inv = [pscustomobject]@{ Tenant = $TenantKey; Devices = @(); Policies = @(); Drivers = @(); Catalog = $Catalog; Errors = (New-Object System.Collections.Generic.List[string]) }
    # 074 B13/B14: Lizenz vor Recht pruefen, beim Recht den Namen nennen
    $err = { param($what, $e, $right = 'DeviceManagementConfiguration.Read.All')
        $m = "$($e.Exception.Message)"
        if ($m -match '(?i)licen|lizenz|autopatch') { $m = "Windows-Lizenz mit Autopatch-Berechtigung fehlt? ($m)" }
        elseif ($m -match '403|Forbidden|Authorization') { $m = "Berechtigung fehlt: $right - unter Rechte erteilen" }
        elseif ($m -match '429|Too ?Many') { $m = 'Intune drosselt gerade (429) - spaeter neu laden' }
        $inv.Errors.Add("${what} nicht lesbar: $m") }
    # Katalog (je Tenant gleich - wird nur einmal gelesen und weitergereicht)
    if (-not $inv.Catalog) {
        try { $inv.Catalog = ConvertFrom-HUWuCatalog @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint '/deviceManagement/windowsUpdateCatalogItems') }
        catch { & $err 'Update-Katalog' $_; $inv.Catalog = @{} }
    }
    # Geraete
    try {
        $sel = 'id,deviceName,osVersion,lastSyncDateTime,userPrincipalName,managedDeviceOwnerType,model,operatingSystem,joinType'
        $devs = $null
        try { $devs = @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint "/deviceManagement/managedDevices?`$filter=operatingSystem eq 'Windows'&`$select=$sel") }
        catch { $devs = @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint "/deviceManagement/managedDevices?`$filter=operatingSystem eq 'Windows'&`$select=$($sel -replace ',joinType', '')") }   # Rueckfall ohne joinType
        $inv.Devices = @(foreach ($d in $devs) {
                $bi = Get-HUWuBuildInfo "$($d.osVersion)" $inv.Catalog
                $sync = Get-HUWuDate $d.lastSyncDateTime
                [pscustomobject]@{
                    Tenant = $TenantKey; Geraet = "$($d.deviceName)"; Benutzer = "$($d.userPrincipalName)"; Version = $bi.Label; Build = "$($d.osVersion)"
                    Patchstand = (Get-HUWuPatchState $bi $inv.Catalog); Fehlend = (Get-HUWuMissingCount $bi $inv.Catalog); LetzterSync = $(if ($sync) { $sync.ToLocalTime().ToString('yyyy-MM-dd HH:mm') } else { '' })
                    OhneSync = [bool](-not $sync -or ($Now - $sync).TotalDays -gt $script:HUWuStaleDays)
                    Besitz = "$($d.managedDeviceOwnerType)"; Modell = "$($d.model)"; BuildNr = $bi.Build; Id = "$($d.id)"
                    Beitritt = (ConvertTo-HUWuJoinText "$($d.PSObject.Properties['joinType'] | ForEach-Object { $_.Value })")
                }
            })
    } catch { & $err 'Geraete' $_ 'DeviceManagementManagedDevices.Read.All'; $inv | Add-Member -NotePropertyName DevicesFailed -NotePropertyValue $true -Force }
    # Ringe und Profile
    $raw = New-Object System.Collections.Generic.List[object]
    try {
        $rings = $null
        try { $rings = @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint "/deviceManagement/deviceConfigurations?`$filter=isof('microsoft.graph.windowsUpdateForBusinessConfiguration')&`$expand=assignments") }
        catch { $rings = @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint '/deviceManagement/deviceConfigurations?$expand=assignments') }   # Rueckfall ohne Typ-Filter
        foreach ($r in @($rings | Where-Object { "$($_.'@odata.type')" -match 'windowsUpdateForBusinessConfiguration' })) { $raw.Add(@{ Art = 'Update-Ring'; O = $r; Asg = @($r.assignments) }) }
    } catch { & $err 'Update-Ringe' $_ }
    foreach ($src in @(
            @{ Art = 'Feature-Update'; Ep = '/deviceManagement/windowsFeatureUpdateProfiles' }
            @{ Art = 'Expedite'; Ep = '/deviceManagement/windowsQualityUpdateProfiles' }
            @{ Art = 'Qualitaets-Update'; Ep = '/deviceManagement/windowsQualityUpdatePolicies' }
            @{ Art = 'Treiber-Update'; Ep = '/deviceManagement/windowsDriverUpdateProfiles' })) {
        try {
            foreach ($o in @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint $src.Ep)) {
                $asg = @(); $asgErr = $false
                try { $asg = @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint "$($src.Ep)/$($o.id)/assignments") } catch { $asgErr = $true; & $err "Zuweisungen von '$($o.displayName)'" $_ }
                $raw.Add(@{ Art = $src.Art; O = $o; Asg = $asg; AsgErr = $asgErr })
                if ($src.Art -eq 'Treiber-Update') {
                    # anstehende Treiber dieser Richtlinie (learn.microsoft.com/graph/api/resources/intune-softwareupdate-windowsdriverupdateinventory)
                    try {
                        $inv.Drivers = @($inv.Drivers) + @(foreach ($dr in @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint "$($src.Ep)/$($o.id)/driverInventories")) {
                                ConvertTo-HUWuDriverRow -Tenant $TenantKey -ProfileId "$($o.id)" -ProfileName "$($o.displayName)" -D $dr
                            })
                    } catch { & $err "Treiber '$($o.displayName)'" $_ }
                }
            }
        } catch { & $err $src.Art $_ }
    }
    $gids = @($raw | ForEach-Object { @($_.Asg) } | Where-Object { $_ -and $_.target } | ForEach-Object { "$($_.target.groupId)" } | Where-Object { $_ } | Select-Object -Unique)
    $names = @{}; if ($gids.Count) { try { $names = Get-HUGroupNames -TenantKey $TenantKey -Settings $Settings -Ids $gids } catch { } }
    $inv.Policies = @(foreach ($x in $raw) {
            $row = ConvertTo-HUWuPolicyRow -Tenant $TenantKey -Art $x.Art -O $x.O -Asg $x.Asg -Names $names -Now $Now
            # 074 B14: nicht lesbare Zuweisungen nicht als "nicht zugewiesen" zeigen
            if ($x.AsgErr) { $row.Zuweisung = 'nicht lesbar (siehe Protokoll)'; $row.Hinweis = (@('Zuweisungen nicht lesbar', $row.Hinweis) | Where-Object { $_ }) -join '; ' }
            $row
        })
    # deviceReporting der Treiber-Richtlinie ist oft 0, obwohl Geraete Treiber melden - betroffene Geraete aus der Treiberliste zaehlen
    foreach ($p in @($inv.Policies | Where-Object { $_.Art -eq 'Treiber-Update' })) {
        if ("$($p.Zuweisung)" -like 'nicht lesbar*') { continue }
        Update-HUWuDriverPolicyRow $p @($inv.Drivers)
        # Tenant ohne Geraete: dass keine Treiber gemeldet werden, ist dann kein Problem
        if (-not @($inv.Devices).Count) { $p.Hinweis = (@("$($p.Hinweis)" -split '; ' | Where-Object { $_ -and $_ -notlike 'Noch keine Treiber gemeldet*' -and $_ -notlike 'Keine Geraete melden*' }) -join '; ') }
    }
    Add-HUWuCrossHints @($inv.Policies)
    Set-HUWuGrace $inv $Now
    return $inv
}

# 074 B15: Hinweise, die sich erst aus mehreren Ringen/Profilen eines Tenants ergeben (Fehlersuche "Profil wirkt nicht").
# - dieselbe Gruppe in zwei Feature-Update- bzw. Treiber-Profilen
# - Update-Ring mit Feature-Aufschub > 0, obwohl Feature-Update-Profile die Version vorgeben (Microsoft empfiehlt dann 0)
function Add-HUWuCrossHints([object[]]$Rows) {
    $add = { param($r, $t) $r.Hinweis = (@("$($r.Hinweis)", $t) | Where-Object { $_ }) -join '; ' }
    foreach ($art in 'Feature-Update', 'Treiber-Update') {
        $map = @{}
        foreach ($r in @($Rows | Where-Object { $_ -and $_.Art -eq $art })) {
            foreach ($a in @($r.AsgList | Where-Object { $_ -and "$($_.Key)" -like 'group|*' })) {
                if (-not $map.ContainsKey("$($a.Key)")) { $map["$($a.Key)"] = New-Object System.Collections.Generic.List[object] }
                $map["$($a.Key)"].Add([pscustomobject]@{ R = $r; Z = "$($a.Ziel)" })
            }
        }
        foreach ($k in @($map.Keys)) {
            $l = $map[$k]
            if (@($l | ForEach-Object { $_.R.Id } | Select-Object -Unique).Count -lt 2) { continue }
            foreach ($e in $l) {
                $o = @($l | Where-Object { $_.R.Id -ne $e.R.Id } | ForEach-Object { "'$($_.R.Name)'" } | Select-Object -Unique)
                & $add $e.R "$($e.Z) steckt auch in $art $($o -join ', ') - eine Gruppe nur einem $art-Profil zuweisen"
            }
        }
    }
    if (@($Rows | Where-Object { $_ -and $_.Art -eq 'Feature-Update' }).Count) {
        foreach ($r in @($Rows | Where-Object { $_ -and $_.Art -eq 'Update-Ring' })) {
            $fd = $null; if ($r.Raw -and $r.Raw.PSObject.Properties['featureUpdatesDeferralPeriodInDays']) { $fd = $r.Raw.featureUpdatesDeferralPeriodInDays }
            if ($null -ne $fd -and [int]$fd -gt 0) { & $add $r "Feature-Aufschub $fd T. verzoegert die Feature-Update-Profile - mit Profil empfiehlt Microsoft 0" }
        }
    }
}

# Ring/Profil -> Zeile: Art, Name, Einstellung, Pause, Zuweisung
function ConvertTo-HUWuPolicyRow([string]$Tenant, [string]$Art, $O, [object[]]$Asg, [hashtable]$Names, [datetime]$Now = (Get-Date)) {
    $g = { param($n) if ($O.PSObject.Properties[$n]) { $O.$n } else { $null } }
    $set = ''; $pause = ''; $warn = ''
    switch ($Art) {
        'Update-Ring' {
            $dq = & $g 'deadlineForQualityUpdatesInDays'; $df = & $g 'deadlineForFeatureUpdatesInDays'
            $set = "Aufschub Qualitaet $(& $g 'qualityUpdatesDeferralPeriodInDays') T., Feature $(& $g 'featureUpdatesDeferralPeriodInDays') T.; Frist $(if ($null -ne $dq -or $null -ne $df) { "Qualitaet $(if ($null -ne $dq) { "$dq T." } else { '-' }), Feature $(if ($null -ne $df) { "$df T." } else { '-' })" } else { '-' })"
            $gp = & $g 'deadlineGracePeriodInDays'
            if (($null -ne $dq -or $null -ne $df) -and $null -ne $gp) { $set += ", Nachfrist $gp T." }
            $is = & $g 'installationSchedule'
            $ah = ''
            if ($is -and $is.PSObject.Properties['activeHoursStart']) { $ah = "$("$($is.activeHoursStart)".PadRight(5).Substring(0, 5))-$("$($is.activeHoursEnd)".PadRight(5).Substring(0, 5))".Trim() }
            if ($ah) { $set += "; aktive Zeit $ah" }
            if ("$(& $g 'userPauseAccess')" -eq 'enabled') { $set += '; Benutzer duerfen pausieren' }
            if ((& $g 'allowWindows11Upgrade') -eq $true) { $set += '; Windows 10 wird auf 11 gehoben' }
            if ((& $g 'skipChecksBeforeRestart') -eq $true) { $set += '; Neustart-Pruefung: ueberspringen'; $warn = 'Neustart-Pruefung ueberspringen (fuer Ladewagen gedacht)' }
            $p = @()
            foreach ($k in @(@('quality', 'Qualitaet'), @('feature', 'Feature'))) {
                if ((& $g "$($k[0])UpdatesPaused") -eq $true) {
                    $ex = Get-HUWuDate (& $g "$($k[0])UpdatesPauseExpiryDateTime")
                    $p += "$($k[1]) bis $(if ($ex) { $ex.ToLocalTime().ToString('dd.MM.') } else { '?' })"
                    # 074 B15: aktive Pause ist eine haeufige Ursache fuer "Updates kommen nicht"
                    $pt = $(if ($ex -and ($ex - $Now).TotalDays -le 3) { "$($k[1])-Pause endet $($ex.ToLocalTime().ToString('dd.MM.'))" } else { "$($k[1])-Updates pausiert - Geraete bekommen bis dahin keine" })
                    $warn = (@($warn, $pt) | Where-Object { $_ }) -join '; '
                }
            }
            $pause = $p -join ', '
        }
        'Feature-Update' {
            $set = "Zielversion: $(& $g 'featureUpdateVersion')"
            $ro = & $g 'rolloutSettings'
            if ($ro) {
                $s1 = Get-HUWuDate $ro.offerStartDateTimeInUTC; $s2 = Get-HUWuDate $ro.offerEndDateTimeInUTC
                if ($s1 -and $s2) { $set += "; gestaffelt $($s1.ToString('dd.MM.'))-$($s2.ToString('dd.MM.yyyy'))" } elseif ($s1) { $set += "; ab $($s1.ToString('dd.MM.yyyy'))" }
            }
            if ((& $g 'installLatestWindows10OnWindows11IneligibleDevice') -eq $true) { $set += '; Windows 10 auf neuestes Windows 10' }
            $eos = Get-HUWuDate (& $g 'endOfSupportDate')
            if ($eos) { $set += "; Support bis $($eos.ToString('dd.MM.yyyy'))"; if ($eos -lt $Now.AddDays(90)) { $warn = 'Support der Zielversion endet bald' } }
            # Der Name nennt eine andere Windows-Version als die Zielversion (z. B. nach dem Umstellen auf die naechste Version)
            $nv = @(Get-HUWuVersionTokens "$(& $g 'displayName')"); $zv = @(Get-HUWuVersionTokens "$(& $g 'featureUpdateVersion')")
            if ($nv.Count -and $zv.Count -and -not @($nv | Where-Object { $zv -contains $_ }).Count) { $warn = (@($warn, "Name nennt $($nv -join ', '), Zielversion ist $($zv -join ', ') - umbenennen") | Where-Object { $_ }) -join '; ' }
        }
        'Expedite' {
            $ex = & $g 'expeditedUpdateSettings'
            $rel = $(if ($ex) { Get-HUWuDate $ex.qualityUpdateRelease } else { $null })
            $set = $(if ($ex) { "beschleunigt: Update vom $(if ($rel) { $rel.ToString('dd.MM.yyyy') } else { "$($ex.qualityUpdateRelease)" }), Neustart nach $($ex.daysUntilForcedReboot) T." } else { 'Qualitaets-Update-Profil' })
            # 074 B41: Alter zeigen; ein Hinweis (orange) erst bei alten Expedites - sonst uebertoent er echte Warnungen
            $age = $(if ($rel) { [int]($Now.Date - $rel.Date).TotalDays } else { $null })   # Kalendertage (Zeitzone egal)
            if ($null -ne $age) { $set += "; Alter $age T." }
            $warn = $(if ($null -ne $age -and $age -gt 60) { "altes Expedite ($($rel.ToString('MM/yyyy')), $age T.) - entfernen (Microsoft-Empfehlung)" } else { '' })
        }
        'Qualitaets-Update' { $set = "$(if (& $g 'hotpatchEnabled') { 'Hotpatch an' } else { 'Hotpatch aus' })" }
        'Treiber-Update' {
            $at = "$(& $g 'approvalType')"
            $set = "Freigabe: $(if ($at -eq 'automatic') { 'automatisch (empfohlene)' } elseif ($at -eq 'manual') { 'manuell' } else { $at })$(if ($at -eq 'automatic' -and $null -ne (& $g 'deploymentDeferralInDays')) { ", Aufschub $(& $g 'deploymentDeferralInDays') T." })"
            $rep = & $g 'deviceReporting'; $nu = & $g 'newUpdates'
            if ($null -ne $rep) { $set += "; $rep Geraet(e) melden" }
            if ($nu) { $set += "; $nu zu pruefen" }
            $sy = & $g 'inventorySyncStatus'
            if ($sy) { $ls = Get-HUWuDate $sy.lastSuccessfulSyncDateTime; if ($ls) { $set += "; Abgleich $($ls.ToLocalTime().ToString('dd.MM.'))" }; if ("$($sy.driverInventorySyncState)" -and "$($sy.driverInventorySyncState)" -ne 'success') { $warn = "Treiber-Abgleich: $($sy.driverInventorySyncState)" } }
            if ($null -ne $rep -and [int]$rep -eq 0) { $warn = 'Keine Geraete melden - Geraete muessen Entra- oder Hybrid-beigetreten sein, Diagnosedaten mindestens Erforderlich, Dienst wlidsvc an, Windows-Lizenz mit Autopatch-Berechtigung' }
            elseif ($nu) { $warn = (@($warn, "$nu Treiber zu pruefen") | Where-Object { $_ }) -join '; ' }
        }
    }
    $name = "$(& $g 'displayName')"
    # Zuweisungen einzeln (Schluessel + Text) fuer den Bereich "Zuweisungen" wie in der Wartung
    $al = @(foreach ($a in @($Asg | Where-Object { $_ -and $_.target })) {
            $z = '?'; try { $z = "$((ConvertFrom-HUAssignment ([pscustomobject]@{ target = $a.target; intent = ''; settings = $null }) $Names).Ziel)" } catch { }
            [pscustomobject]@{ Key = (Get-HUWuTargetKey $a.target); Ziel = $z }
        })
    return [pscustomobject]@{ Tenant = $Tenant; Art = $Art; Name = $name; Einstellung = $set; Pause = $pause; Zuweisung = (Get-HUWuAssignText $Asg $Names); Hinweis = $warn; Id = "$($O.id)"; AsgList = $al; Raw = $O; Fortschritt = '' }
}

function Update-HUWuDriverPolicyRow($Row, [object[]]$Drivers) {
    $mine = @($Drivers | Where-Object { $_ -and $_.ProfilId -eq $Row.Id })
    $dev = 0; foreach ($d in $mine) { if ([int]$d.Geraete -gt $dev) { $dev = [int]$d.Geraete } }
    $Row.Einstellung = ($Row.Einstellung -replace '; \d+ Geraet\(e\) melden', '') + "; $($mine.Count) Treiber, bis $dev betroffene Geraete"
    if ($dev -gt 0 -and $Row.Hinweis -like 'Keine Geraete melden*') { $Row.Hinweis = '' }
    elseif (-not $mine.Count -and -not @($Row.AsgList).Count) { $Row.Hinweis = (@("$($Row.Hinweis)" -split '; ' | Where-Object { $_ -and $_ -notlike 'Keine Geraete melden*' }) -join '; ') }   # nicht zugewiesen: kein Geraet kann melden
    elseif (-not $mine.Count -and $Row.Hinweis -notlike 'Keine Geraete melden*') { $Row.Hinweis = (@($Row.Hinweis, 'Noch keine Treiber gemeldet - Geraete muessen Entra- oder Hybrid-beigetreten sein, Diagnosedaten mindestens Erforderlich') | Where-Object { $_ }) -join '; ' }
}

# joinType -> Text (Feature-, Qualitaets- und Treiber-Profile wirken nur bei Entra- oder Hybrid-Beitritt)
function ConvertTo-HUWuJoinText([string]$J) {
    switch ($J) {
        'azureADJoined' { return 'Entra' }
        'hybridAzureADJoined' { return 'Hybrid' }
        'azureADRegistered' { return 'nur registriert' }
        default { return $(if ($J) { $J } else { 'unbekannt' }) }
    }
}

# Treiber aus driverInventories -> Zeile
function ConvertTo-HUWuDriverRow([string]$Tenant, [string]$ProfileId, [string]$ProfileName, $D) {
    $st = switch ("$($D.approvalStatus)") { 'needsReview' { 'pruefen' } 'approved' { 'freigegeben' } 'declined' { 'abgelehnt' } 'suspended' { 'ausgesetzt' } default { "$($D.approvalStatus)" } }
    $cat = switch ("$($D.category)") { 'recommended' { 'empfohlen' } 'previouslyApproved' { 'frueher freigegeben' } 'other' { 'sonstige' } default { "$($D.category)" } }
    $rel = Get-HUWuDate $D.releaseDateTime; $dep = Get-HUWuDate $D.deployDateTime
    $n = 0; [void][int]::TryParse("$($D.applicableDeviceCount)", [ref]$n)
    return [pscustomobject]@{
        Tenant = $Tenant; ProfilId = $ProfileId; Profil = $ProfileName; Id = "$($D.id)"
        Treiber = "$($D.name)"; Version = "$($D.version)"; Hersteller = "$($D.manufacturer)"; Klasse = "$($D.driverClass)"; Kategorie = $cat
        Datum = $(if ($rel) { $rel.ToString('yyyy-MM-dd') } else { '' }); Geraete = $n; Status = $st   # ISO: sortiert richtig
        Ab = $(if ($dep -and $st -eq 'freigegeben') { $dep.ToLocalTime().ToString('dd.MM.yyyy') } else { '' })
    }
}

# Treiber ueber Tenants: gleicher Name + Version = eine Zeile, je Tenant "Geraete (Status)"
function Get-HUWuDriverMatrix([object[]]$Inventories, [hashtable]$TenantNames = @{}, [scriptblock]$Filter = $null) {
    $invs = @($Inventories | Where-Object { $_ })
    $all = @($invs | ForEach-Object { @($_.Drivers) } | Where-Object { $_ -and (-not $Filter -or (& $Filter $_)) })
    $rows = foreach ($g in @($all | Group-Object { "$($_.Treiber)|$($_.Version)" })) {
        $f = @($g.Group)[0]
        $o = [ordered]@{ Treiber = $f.Treiber; Version = $f.Version; Hersteller = $f.Hersteller; Klasse = $f.Klasse; Kategorie = $f.Kategorie; Datum = $f.Datum }
        foreach ($i in @($invs | Where-Object { @($_.Drivers).Count })) {
            $col = $(if ($TenantNames.ContainsKey($i.Tenant)) { $TenantNames[$i.Tenant] } else { $i.Tenant })
            if ($o.Contains($col) -or $col -in 'Gesamt', 'Support', 'Geraete', 'Status', 'Key') { $col = "$col ($($i.Tenant))" }   # 074 B26: gleicher Name nicht still ueberschreiben
            $x = @($g.Group | Where-Object { $_.Tenant -eq $i.Tenant })
            $o[$col] = $(if ($x.Count) { "$(($x | Measure-Object Geraete -Sum).Sum) ($(@($x | ForEach-Object { $_.Status } | Select-Object -Unique) -join '/'))" } else { '' })
        }
        $o['Geraete'] = ($g.Group | Measure-Object Geraete -Sum).Sum
        $o['Status'] = (@($g.Group | ForEach-Object { $_.Status } | Select-Object -Unique) -join '/')
        $o['Key'] = "$($g.Name)"   # Treiber|Version - fuer Aktionen (Spalte wird nicht angezeigt)
        [pscustomobject]$o
    }
    return @($rows | Sort-Object @{ e = { if ($_.Status -match 'pruefen') { 0 } else { 1 } } }, @{ e = { $_.Geraete }; Descending = $true }, Treiber)
}

# Uebersicht: je Tenant und Version eine Zeile mit der Zahl der Geraete je Zustand (Spalten = Namen aus Get-HUWuStates).
# Die Zustandsspalten ergeben zusammen immer 'Geraete'. TenantKey ist fuer den Doppelklick da und wird nicht angezeigt.
function Get-HUWuMatrix([object[]]$Inventories, [hashtable]$TenantNames = @{}, [datetime]$Now = (Get-Date)) {
    $invs = @($Inventories | Where-Object { $_ })
    $states = @(Get-HUWuStates)
    $cat = $null; foreach ($i0 in $invs) { if ($i0.Catalog -and $i0.Catalog.Count) { $cat = $i0.Catalog; break } }
    $labels = @($invs | ForEach-Object { @($_.Devices) } | Group-Object Version | Sort-Object @{ e = { @($_.Group)[0].BuildNr }; Descending = $true } | ForEach-Object { $_.Name })
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($l in $labels) {
        $b = @($invs | ForEach-Object { @($_.Devices) } | Where-Object { $_.Version -eq $l })[0].BuildNr
        $patch = $(if ($b -and $cat) { Get-HUWuLatestText $cat $b } else { '' })
        # Support: letzter Sicherheitspatch der Version aelter als ~2,5 Monate = Microsoft liefert nichts mehr
        $last = $null
        # derselbe Eintrag wie "Neuester Patch" (neuestes Update je Katalogeintrag) - nicht die hoechste Einzel-Revision, der Katalog hat Ausreisser (z. B. 19045.8026 im Juli 2025)
        if ($b -and $cat) { $last = @(Get-HUWuSecUpdate $cat $b) | Select-Object -First 1 }
        if ($last -and -not $last.Date) { $last = $null }
        $sup = $(if ($b -eq 19045 -and $Now -ge $script:HUWuWin10End) { 'abgelaufen (Updates nur mit ESU)' }   # Windows 10 22H2: Patches im Katalog sind ESU, ohne ESU-Lizenz kommt nichts
            elseif (-not $last) { '?' } elseif (($Now - $last.Date).TotalDays -gt $script:HUWuSupportDays) { 'abgelaufen' } else { 'laeuft' })
        foreach ($i in @($invs | Sort-Object @{ e = { if ($TenantNames.ContainsKey("$($_.Tenant)")) { "$($TenantNames["$($_.Tenant)"])" } else { "$($_.Tenant)" } } })) {
            $d = @(@($i.Devices) | Where-Object { $_.Version -eq $l })
            if (-not $d.Count) { continue }   # Tenant ohne Geraete dieser Version: keine Zeile
            $o = [ordered]@{ Tenant = $(if ($TenantNames.ContainsKey("$($i.Tenant)")) { "$($TenantNames["$($i.Tenant)"])" } else { "$($i.Tenant)" }); Version = $l; 'Neuester Patch' = $patch; Geraete = $d.Count }
            $cnt = Get-HUWuStateCounts $d
            foreach ($s in $states) { $o["$($s.Name)"] = [int]$cnt[$s.Key] }
            $o['Support'] = $sup
            $o['TenantKey'] = "$($i.Tenant)"
            $rows.Add([pscustomobject]$o)
        }
    }
    return $rows.ToArray()
}

# Kurzfassung je Tenant fuer die Liste links. Text zaehlt je Zustand (Namen aus Get-HUWuStates) und nennt das naechste Fristende.
# Ampel: rot und gelb nur durch Ueberfaellige (gemessen an den Geraeten, die sich melden), "Kein Sync" macht hoechstens gelb.
function Get-HUWuSummary($Inventory) {
    $d = @($Inventory.Devices)
    $n = $d.Count
    $akt = @($d | Where-Object Patchstand -eq 'aktuell').Count
    $zur = @($d | Where-Object Patchstand -eq 'zurueck').Count
    $alt = @($d | Where-Object Patchstand -eq 'veraltet').Count
    $fri = @($d | Where-Object Patchstand -eq 'frist').Count
    $ohne = @($d | Where-Object OhneSync).Count
    $cnt = Get-HUWuStateCounts $d
    $ueb = [int]$cnt['ueberfaellig']; $ks = [int]$cnt['keinsync']; $unb = [int]$cnt['unbekannt']
    # naechstes Fristende unter den Geraeten, deren Frist laeuft
    $bis = @($d | Where-Object { (Get-HUWuStateOf $_) -eq 'frist' -and $_.PSObject.Properties['FristBis'] -and $_.FristBis } | ForEach-Object { [datetime]$_.FristBis } | Sort-Object | Select-Object -First 1)
    $due = $(if ($bis.Count) { $bis[0] } else { $null })
    $top = @($d | Group-Object Version | Sort-Object Count -Descending | Select-Object -First 1)[0]
    $teile = @(foreach ($s in @(Get-HUWuStates)) {
            $z = [int]$cnt[$s.Key]
            if ($s.Key -eq 'unbekannt' -and -not $z) { continue }
            "$($s.Name) $z$(if ($s.Key -eq 'frist' -and $z -and $due) { " (bis $($due.ToString('dd.MM.')))" })"
        })
    $aktiv = $n - $ks
    return [pscustomobject]@{
        Text = "$n Geraete: $($teile -join ', ')"
        Haupt = $(if ($top) { "meist $($top.Name)" } else { '' })
        Total = $n; Current = $akt; InGrace = $fri; Behind = $zur; Old = $alt; Stale = $ohne
        States = $cnt; Overdue = $ueb; NoSync = $ks; Unknown = $unb; Due = $due
        Ampel = $(if (-not $n) { 'grau' } elseif ($ueb -gt [Math]::Max(2.0, $aktiv * 0.1)) { 'rot' } elseif ($ueb -or $ks -gt $n * 0.1) { 'gelb' } else { 'gruen' })
    }
}

# ============================================================================
# Schritt 2: aendern (Graph beta, DeviceManagementConfiguration.ReadWrite.All). Vor jeder Aenderung wird das
# Objekt unter %APPDATA%\HU-MultiTenant\WinUpdates-vorher abgelegt.
# ============================================================================
$script:HUWuEp = @{
    'Update-Ring'       = @{ Ep = '/deviceManagement/deviceConfigurations'; AsgType = '#microsoft.graph.deviceConfigurationAssignment'; Type = '#microsoft.graph.windowsUpdateForBusinessConfiguration'; AllOk = $true }
    'Feature-Update'    = @{ Ep = '/deviceManagement/windowsFeatureUpdateProfiles'; AsgType = '#microsoft.graph.windowsFeatureUpdateProfileAssignment'; Type = '#microsoft.graph.windowsFeatureUpdateProfile'; AllOk = $false }
    'Expedite'          = @{ Ep = '/deviceManagement/windowsQualityUpdateProfiles'; AsgType = '#microsoft.graph.windowsQualityUpdateProfileAssignment'; Type = '#microsoft.graph.windowsQualityUpdateProfile'; AllOk = $false }
    'Treiber-Update'    = @{ Ep = '/deviceManagement/windowsDriverUpdateProfiles'; AsgType = '#microsoft.graph.windowsDriverUpdateProfileAssignment'; Type = '#microsoft.graph.windowsDriverUpdateProfile'; AllOk = $false }
    'Qualitaets-Update' = @{ Ep = '/deviceManagement/windowsQualityUpdatePolicies'; AsgType = '#microsoft.graph.windowsQualityUpdatePolicyAssignment'; Type = '#microsoft.graph.windowsQualityUpdatePolicy'; AllOk = $false }
}
function Get-HUWuEpInfo([string]$Art) { if ($script:HUWuEp.ContainsKey($Art)) { return $script:HUWuEp[$Art] }; throw "Unbekannte Art '$Art'" }

# 074 B28: Wertebereiche (Tage) an einer Stelle - App und Zusatzmodule nehmen dieselben (Graph beta).
# Feature-Aufschub 0-365 wie im Ring-Feld, Fristen 0-30, Neustart-Nachfrist 0-7, Treiber-Aufschub 0-30.
$script:HUWuRanges = @{
    qualityUpdatesDeferralPeriodInDays = @(0, 30); featureUpdatesDeferralPeriodInDays = @(0, 365)
    deadlineForQualityUpdatesInDays = @(0, 30); deadlineForFeatureUpdatesInDays = @(0, 30); deadlineGracePeriodInDays = @(0, 7)
    deploymentDeferralInDays = @(0, 30)
}
function Get-HUWuRange([string]$Field) { if ($script:HUWuRanges.ContainsKey($Field)) { return @($script:HUWuRanges[$Field]) }; throw "Kein Wertebereich fuer '$Field'" }

# 074 B32: Ids kommen aus Graph und landen im URL-Pfad. Zeichen, die den Pfad veraendern wuerden, werden abgewiesen
# (bewusst keine strenge GUID-Pruefung - Graph-Ids anderer Form sollen weiter gehen).
function Assert-HUWuId([string]$Id, [string]$What = 'Id') {
    if (-not "$Id".Trim() -or "$Id" -match '[/\\?#%&\s]') { throw "$What '$Id' ungueltig - erwartet eine Id aus Intune" }
}

# 074 B36: Hinweis zur aktiven Zeit (leer = unauffaellig). Sperrt nichts - die Rueckfrage zeigt den Hinweis.
# Microsoft Learn (Policy CSP Update): ActiveHoursStart/End 0-23 = volle Stunden, ActiveHoursMaxRange 8-18, Standard 18.
function Get-HUWuActiveHoursHint([string]$Start, [string]$End) {
    $p = { param($t) $d = [datetime]::MinValue; if ([datetime]::TryParseExact("$t".Trim(), [string[]]@('HH:mm', 'H:mm'), [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) { $d } else { $null } }
    $s = & $p $Start; $e = & $p $End
    if (-not $s -or -not $e) { return '' }
    $h = @()
    if ($s.Minute -or $e.Minute) { $h += 'Windows rechnet die aktive Zeit in vollen Stunden - die Minuten werden vermutlich nicht beruecksichtigt.' }
    $span = ($e.TimeOfDay - $s.TimeOfDay).TotalHours; if ($span -le 0) { $span += 24 }
    if ($span -gt 18) { $h += "Die aktive Zeit umfasst $([Math]::Round($span, 1)) Stunden. Windows laesst standardmaessig hoechstens 18 Stunden zu - die Spanne wird am Geraet eventuell nicht so uebernommen." }
    return ($h -join ' ')
}

# Uhrzeit aus Graph ('07:00:00.0000000') oder aus einer Eingabe ('7:00', '07:00') -> 'HH:mm'; nicht lesbar = ''
function ConvertTo-HUWuTimeText([string]$T) {
    $m = [regex]::Match("$T".Trim(), '^(\d{1,2}):(\d{2})(:\d{2}(\.\d+)?)?$')
    if (-not $m.Success) { return '' }
    $h = [int]$m.Groups[1].Value; $mi = [int]$m.Groups[2].Value
    if ($h -gt 23 -or $mi -gt 59) { return '' }
    return ('{0:00}:{1:00}' -f $h, $mi)
}

# Aktive Zeit als Graph-Wert fuer installationSchedule (Reihenfolge wie in der Antwort von Graph, damit
# Set-HUWuSettings einen unveraenderten Wert als gleich erkennt). Start/End als 'HH:mm'.
function New-HUWuActiveHours([string]$Start, [string]$End) {
    $s = ConvertTo-HUWuTimeText $Start; $e = ConvertTo-HUWuTimeText $End
    if (-not $s -or -not $e) { throw "Uhrzeit '$Start' bzw. '$End' ungueltig (HH:mm)" }
    return [ordered]@{ '@odata.type' = '#microsoft.graph.windowsUpdateActiveHoursInstall'; activeHoursStart = "$($s):00.0000000"; activeHoursEnd = "$($e):00.0000000" }
}

# Windows-Versionen, die ein Name nennt (z. B. '25H2'), in Grossschreibung
function Get-HUWuVersionTokens([string]$Text) {
    return @([regex]::Matches("$Text", '(?i)(?<![A-Za-z0-9])(\d{2}H[12])(?![A-Za-z0-9])') | ForEach-Object { $_.Groups[1].Value.ToUpper() } | Select-Object -Unique)
}

# Pruefung 075 B2: Wert aus einer Vorlagendatei bereinigen - auch verschachtelte Objekte werden zu Hashtables.
# Erhalten bleibt "@odata.type" mit einem Microsoft-Graph-Typ (z. B. installationSchedule braucht ihn), andere @odata-Angaben fallen weg.
function ConvertTo-HUWuCleanValue($V, [int]$Depth = 0) {
    if ($null -eq $V -or $V -is [string] -or $V -is [ValueType]) { return $V }
    if ($Depth -gt 10) { return $null }
    if ($V -is [System.Collections.IList]) { return , @(foreach ($x in $V) { ConvertTo-HUWuCleanValue $x ($Depth + 1) }) }
    $h = @{}
    $props = if ($V -is [System.Collections.IDictionary]) { @(foreach ($k in $V.Keys) { [pscustomobject]@{ Name = "$k"; Value = $V[$k] } }) } else { @($V.PSObject.Properties) }
    foreach ($pp in $props) {
        $n = "$($pp.Name)"
        if ($n -eq '@odata.type') { if ("$($pp.Value)" -match '^#microsoft\.graph\.[A-Za-z0-9.]+$') { $h[$n] = "$($pp.Value)" }; continue }
        if ($n -like '*@odata*') { continue }
        $h[$n] = ConvertTo-HUWuCleanValue $pp.Value ($Depth + 1)
    }
    return $h
}

# Standardordner der Vorher-Sicherung (nur berechnen, nichts anlegen).
# $env:APPDATA wie im uebrigen Code (GetFolderPath folgt keiner umgelenkten Umgebung, Tests schrieben sonst ins echte Profil);
# ist die Variable leer (z. B. Lauf als SYSTEM), wie frueher ueber GetFolderPath.
function Get-HUWuBeforeRoot {
    $base = "$env:APPDATA"
    if (-not $base.Trim()) { $base = [Environment]::GetFolderPath('ApplicationData') }
    return (Join-Path $base 'HU-MultiTenant\WinUpdates-vorher')
}

# Stand vor einer Aenderung sichern (JSON). Rueckgabe: Pfad.
# 074 B5: Zuweisungen werden mitgesichert (Eigenschaft "assignments"; beim Import werden sie verworfen).
function Save-HUWuBefore([string]$TenantKey, [string]$Art, $Obj, [string]$Root = '', [object[]]$Assignments = $null) {
    if (-not $Root) { $Root = Get-HUWuBeforeRoot }
    if (-not (Test-Path -LiteralPath $Root)) { New-Item -ItemType Directory -Path $Root -Force | Out-Null }
    $safe = ("$TenantKey`_$Art`_$($Obj.id)" -replace '[^A-Za-z0-9_.-]', '_')
    $f = Join-Path $Root ("{0}_{1}.json" -f $safe, (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    if ($null -ne $Assignments) {
        $Obj = $Obj | Select-Object -Property * -ExcludeProperty 'assignments'
        $Obj | Add-Member -NotePropertyName 'assignments' -NotePropertyValue @($Assignments) -Force
    }
    [IO.File]::WriteAllText($f, ($Obj | ConvertTo-Json -Depth 30), [Text.UTF8Encoding]::new($false))
    return $f
}

# Zuweisungen frisch aus Intune lesen. Fehlt "value" (Teilfehler, Drosselung), wird nicht geraten (074 B31).
function Get-HUWuAssignmentsFresh([string]$TenantKey, $Settings, [string]$Art, [string]$Id) {
    $e = Get-HUWuEpInfo $Art; Assert-HUWuId $Id
    $r = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id/assignments"
    if (-not $r -or -not $r.PSObject.Properties['value']) { throw "Zuweisungen von '$Id' nicht lesbar - zur Sicherheit nichts geloescht" }
    return @($r.value | Where-Object { $_ })
}

# Ziel (Kind group|exclude|allDevices|allUsers, GroupId) -> Graph-Ziel
function ConvertTo-HUWuTarget($T) {
    switch ("$($T.Kind)") {
        'group' { return @{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = "$($T.GroupId)" } }
        'exclude' { return @{ '@odata.type' = '#microsoft.graph.exclusionGroupAssignmentTarget'; groupId = "$($T.GroupId)" } }
        'allDevices' { return @{ '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget' } }
        'allUsers' { return @{ '@odata.type' = '#microsoft.graph.allLicensedUsersAssignmentTarget' } }
        default { throw "Unbekanntes Ziel '$($T.Kind)'" }
    }
}

# Schluessel eines vorhandenen Ziels (gleiches Ziel nicht doppelt)
function Get-HUWuTargetKey($Target) {
    $ty = "$($Target.'@odata.type')"
    $k = if ($ty -match 'exclusionGroup') { 'exclude' } elseif ($ty -match 'allDevices') { 'allDevices' } elseif ($ty -match 'allLicensedUsers') { 'allUsers' } else { 'group' }
    return "$k|$("$($Target.groupId)".ToLower())"
}

# Zuweisungen setzen: Add = neue Ziele, RemoveKeys = Schluessel (Get-HUWuTargetKey) zum Entfernen.
# assign ersetzt die komplette Liste - deshalb erst lesen, dann gesamt schreiben. Rueckgabe: Anzahl danach.
# 074 B2: ein schon vorhandenes Ziel bleibt unveraendert (samt Zuweisungsfilter) und wird nur gemeldet.
# 074 B5: Stand samt Zuweisungen wird vorher gesichert. Danach wird zurueckgelesen und verglichen.
# -Info (Hashtable) bekommt: Skipped (schon vorhandene Ziele), Backup (Datei), Mismatch (Text, wenn Intune anders aussieht).
function Set-HUWuAssignment {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Art, [Parameter(Mandatory)][string]$Id,
        [object[]]$Add = @(), [string[]]$RemoveKeys = @(), [string]$BackupRoot = '', [hashtable]$Info = $null)
    $e = Get-HUWuEpInfo $Art; Assert-HUWuId $Id
    foreach ($a in @($Add)) { if (-not $e.AllOk -and "$($a.Kind)" -in 'allDevices', 'allUsers') { throw "$Art laesst sich nur Geraetegruppen zuweisen (Microsoft), nicht 'Alle Geraete' oder 'Alle Benutzer'" } }
    $cur = @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id/assignments")
    $before = $null; try { $before = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id" } catch { }
    if (-not $before) { $before = [pscustomobject]@{ id = $Id } }
    $file = Save-HUWuBefore $TenantKey $Art $before $BackupRoot $cur
    $map = [ordered]@{}
    foreach ($c in $cur) { if ($c.target) { $map[(Get-HUWuTargetKey $c.target)] = $c.target } }
    foreach ($k in @($RemoveKeys)) { if ($map.Contains("$k".ToLower())) { $map.Remove("$k".ToLower()) } elseif ($map.Contains("$k")) { $map.Remove("$k") } }
    $skipped = New-Object System.Collections.Generic.List[string]
    foreach ($a in @($Add)) {
        $t = ConvertTo-HUWuTarget $a; $k = Get-HUWuTargetKey ([pscustomobject]$t)
        if ($map.Contains($k)) { $skipped.Add($k); continue }   # vorhandenes Ziel nicht ersetzen - sonst ginge ein Filter verloren
        $map[$k] = $t
    }
    if ($Info) { $Info['Skipped'] = $skipped.ToArray(); $Info['Backup'] = $file; $Info['Mismatch'] = '' }
    if (-not @($RemoveKeys).Count -and $skipped.Count -eq @($Add).Count) { return $map.Count }   # nichts zu tun
    $body = @{ assignments = @(foreach ($t in $map.Values) { @{ '@odata.type' = $e.AsgType; target = $t } }) }
    [void](Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id/assign" -Method POST -Body $body)
    # zuruecklesen: stimmt die Liste? (Intune kann kurz verzoegert sein - dann nur Hinweis, kein Fehler)
    try {
        $after = @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id/assignments" | Where-Object { $_ -and $_.target } | ForEach-Object { Get-HUWuTargetKey $_.target } | Sort-Object)
        $want = @($map.Keys | Sort-Object)
        if (($after -join ',') -ne ($want -join ',') -and $Info) { $Info['Mismatch'] = "Intune zeigt danach $($after.Count) statt $($want.Count) Zuweisung(en) - bitte neu laden und pruefen (Stand vorher: $file)" }
    } catch { if ($Info) { $Info['Mismatch'] = "Zuweisungen danach nicht lesbar - bitte neu laden und pruefen (Stand vorher: $file)" } }
    return $map.Count
}

# Einstellungen aendern (PATCH). Changes = nur die Felder, die sich aendern sollen. Vorher sichern.
function Set-HUWuSettings {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Art, [Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][hashtable]$Changes, [string]$BackupRoot = '')
    $e = Get-HUWuEpInfo $Art; Assert-HUWuId $Id
    # 074 B11: die Freigabeart einer Treiber-Richtlinie laesst sich nach dem Anlegen nicht aendern (Microsoft Learn)
    if ($Art -eq 'Treiber-Update' -and $Changes.ContainsKey('approvalType')) { throw 'Die Freigabeart (automatisch/manuell) einer Treiber-Richtlinie laesst sich nicht aendern - dafuer eine neue Richtlinie anlegen' }
    $before = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id"
    # 074 B6: nur Felder senden, die sich in DIESEM Tenant wirklich aendern (sonst gleicht Speichern alle Tenants an)
    $body = @{ '@odata.type' = $e.Type }
    foreach ($k in $Changes.Keys) {
        if ($before -and $before.PSObject.Properties[$k]) {
            $old = ConvertTo-Json -InputObject $before.$k -Depth 10 -Compress; $new = ConvertTo-Json -InputObject $Changes[$k] -Depth 10 -Compress
            if ([string]::Equals($old, $new, [StringComparison]::Ordinal)) { continue }   # genau gleich (-eq wuerde Gross/Klein uebergehen: Umbenennen)
        }
        $body[$k] = $Changes[$k]
    }
    if ($body.Count -le 1) { return '' }   # nichts zu aendern - keine Sicherung, kein PATCH (075 Nachpruefung)
    $file = Save-HUWuBefore $TenantKey $Art $before $BackupRoot
    [void](Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id" -Method PATCH -Body $body)
    return $file
}

# Name eines Rings/Profils bereinigen (Eingabe, Vorlagendatei, Zusatzmodul): Steuer- und unsichtbare Zeichen weg,
# Leerraum zusammengezogen, hoechstens 120 Zeichen.
function ConvertTo-HUWuName([string]$Name) {
    $n = ([regex]::Replace("$Name", '[\p{Cc}\p{Cf}]', ' ') -replace '\s+', ' ').Trim()
    if ($n.Length -gt 120) { $n = $n.Substring(0, 120) }
    return $n
}

# Beschreibung bereinigen: Steuerzeichen ausser Zeilenumbruch weg, Raender weg, hoechstens 1000 Zeichen
function ConvertTo-HUWuDescription([string]$Text) {
    $d = ([regex]::Replace("$Text", '[\p{Cf}]|[^\P{Cc}\r\n]', ' ')).Trim()
    if ($d.Length -gt 1000) { $d = $d.Substring(0, 1000) }
    return $d
}

# Arten, die sich umbenennen lassen (App und Zusatzmodule fragen hier nach).
# Qualitaets-Update (Hotpatch-Richtlinie) fehlt: dort ist das Aendern des Namens nicht erprobt.
$script:HUWuRenameArts = @('Update-Ring', 'Feature-Update', 'Treiber-Update', 'Expedite')
function Get-HUWuRenameArts { return @($script:HUWuRenameArts) }

# Umbenennen (PATCH displayName ueber Set-HUWuSettings: vorher sichern, nur senden, was sich aendert).
# Gibt es den neuen Namen bei derselben Art in diesem Tenant schon (frisch aus Intune, ohne Gross/Klein), wird abgelehnt:
# gleichnamige Eintraege stehen in der Anzeige in einer Zeile - Zuweisen, Speichern und Loeschen traefen dann beide.
# Aendert sich nur die Gross-/Kleinschreibung, ist es derselbe Eintrag und erlaubt.
# Mit -Description wird auch die Beschreibung gesetzt (leer = Beschreibung entfernen); ohne den Parameter bleibt sie, wie sie ist.
# Rueckgabe: Pfad der Sicherung, '' = nichts zu aendern. -Info (Hashtable) bekommt: Alt, Neu, Beschreibung ($true = wird geaendert).
function Rename-HUWuProfile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Art, [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][AllowEmptyString()][string]$NewName, [AllowEmptyString()][string]$Description = '', [string]$BackupRoot = '', [hashtable]$Info = $null)
    $e = Get-HUWuEpInfo $Art; Assert-HUWuId $Id
    if ($script:HUWuRenameArts -notcontains $Art) { throw "$Art laesst sich hier nicht umbenennen" }
    $neu = ConvertTo-HUWuName $NewName
    if (-not $neu) { throw 'Neuer Name fehlt' }
    $cur = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id"
    if (-not $cur -or -not $cur.PSObject.Properties['displayName']) { throw "'$Id' nicht lesbar - nichts geaendert" }
    $alt = "$($cur.displayName)"
    $ch = @{}
    if (-not [string]::Equals($alt, $neu, [StringComparison]::Ordinal)) { $ch['displayName'] = $neu }
    $descNew = $false
    if ($PSBoundParameters.ContainsKey('Description')) {
        $d = ConvertTo-HUWuDescription $Description
        # fehlende und leere Beschreibung gelten als gleich
        if (-not [string]::Equals("$($cur.PSObject.Properties['description'] | ForEach-Object { $_.Value })", $d, [StringComparison]::Ordinal)) { $ch['description'] = $d; $descNew = $true }
    }
    if ($Info) { $Info['Alt'] = $alt; $Info['Neu'] = $neu; $Info['Beschreibung'] = $descNew }
    if (-not $ch.Count) { return '' }
    if ($ch.ContainsKey('displayName') -and -not [string]::Equals($alt, $neu, [StringComparison]::OrdinalIgnoreCase)) {
        $have = @(Get-HUWuExistingNames -TenantKey $TenantKey -Settings $Settings -Art $Art)
        if (@($have | Where-Object { [string]::Equals("$_", $neu, [StringComparison]::OrdinalIgnoreCase) }).Count) { throw "$Art '$neu' gibt es in diesem Tenant schon - nicht umbenannt (zwei gleichnamige Eintraege lassen sich nicht getrennt bearbeiten)" }
    }
    return (Set-HUWuSettings -TenantKey $TenantKey -Settings $Settings -Art $Art -Id $Id -Changes $ch -BackupRoot $BackupRoot)
}

# ============================================================================
# Zurueckspielen aus dem Stand vorher (ab 2.6.36): nur Name, Beschreibung und die Einstellungen, die sich auch im
# Detailbereich aendern lassen. Bewusst nicht: Zuweisungen, Staffelung (rolloutSettings), Pausen, Freigabeart.
# Feste Feldliste je Art mit Pruefung von Typ und Wertebereich - eine Sicherungsdatei ist eine Datei auf der Platte
# und koennte veraendert sein. Ein Feld, das in der Sicherung fehlt, wird nie angefasst (fehlt ist nicht null).
# ============================================================================
$script:HUWuRestoreMaxBytes = 2MB
$script:HUWuRestoreFields = @{
    'Update-Ring'    = @(
        @{ F = 'qualityUpdatesDeferralPeriodInDays'; L = 'Aufschub Qualitaet (Tage)'; K = 'int'; Null = $false }
        @{ F = 'featureUpdatesDeferralPeriodInDays'; L = 'Aufschub Feature (Tage)'; K = 'int'; Null = $false }
        @{ F = 'deadlineForQualityUpdatesInDays'; L = 'Frist Qualitaet (Tage)'; K = 'int'; Null = $true }
        @{ F = 'deadlineForFeatureUpdatesInDays'; L = 'Frist Feature (Tage)'; K = 'int'; Null = $true }
        @{ F = 'deadlineGracePeriodInDays'; L = 'Nachfrist (Tage)'; K = 'int'; Null = $true }
        @{ F = 'skipChecksBeforeRestart'; L = 'Neustart-Pruefung ueberspringen'; K = 'bool' }
        @{ F = 'allowWindows11Upgrade'; L = 'Windows 10 auf Windows 11 heben'; K = 'bool' }
        @{ F = 'userPauseAccess'; L = 'Benutzer duerfen pausieren'; K = 'enum'; Values = @('notConfigured', 'enabled', 'disabled') }
        @{ F = 'installationSchedule'; L = 'Aktive Zeit'; K = 'hours' }
    )
    'Feature-Update' = @(
        @{ F = 'featureUpdateVersion'; L = 'Zielversion'; K = 'version' }
        @{ F = 'installLatestWindows10OnWindows11IneligibleDevice'; L = 'Nicht geeignete Windows-10-Geraete auf das neueste Windows 10'; K = 'bool' }
    )
    'Treiber-Update' = @(
        @{ F = 'deploymentDeferralInDays'; L = 'Aufschub (Tage)'; K = 'int'; Null = $false; Auto = $true }
    )
    'Expedite'       = @()
}
$script:HUWuRestoreCommon = @(
    @{ F = 'displayName'; L = 'Name'; K = 'name' }
    @{ F = 'description'; L = 'Beschreibung'; K = 'desc' }
)
# Felder, die sich zurueckspielen lassen (Name und Beschreibung zuerst)
function Get-HUWuRestoreFields([string]$Art) {
    if (-not $script:HUWuRestoreFields.ContainsKey($Art)) { return @() }
    return @($script:HUWuRestoreCommon) + @($script:HUWuRestoreFields[$Art])
}

# Wert eines Feldes aus einem Objekt (Sicherung oder Stand jetzt) pruefen und vereinheitlichen.
# Rueckgabe: Has (Feld vorhanden), Ok (Wert gueltig), Value (fuer den PATCH), Text (fuer Anzeige und Vergleich).
function ConvertTo-HUWuRestoreValue([hashtable]$Spec, $Obj) {
    $r = [pscustomobject]@{ Has = $false; Ok = $false; Value = $null; Text = '' }
    if ($null -eq $Obj -or -not $Obj.PSObject.Properties[$Spec.F]) { return $r }
    $r.Has = $true
    $v = $Obj.PSObject.Properties[$Spec.F].Value
    switch ($Spec.K) {
        'int' {
            if ($null -eq $v) { if ($Spec.Null) { $r.Ok = $true; $r.Text = '(keine)' }; break }
            if ($v -isnot [int] -and $v -isnot [long]) { break }   # Text wie "5" oder Kommazahlen werden nicht geraten
            $rg = Get-HUWuRange $Spec.F
            if ($v -lt $rg[0] -or $v -gt $rg[1]) { break }
            $r.Ok = $true; $r.Value = [int]$v; $r.Text = "$([int]$v)"
        }
        'bool' { if ($v -is [bool]) { $r.Ok = $true; $r.Value = $v; $r.Text = $(if ($v) { 'ja' } else { 'nein' }) } }   # "false" als Text waere sonst wahr
        'enum' { if ($v -is [string] -and @($Spec.Values) -ccontains $v) { $r.Ok = $true; $r.Value = $v; $r.Text = $(switch ($v) { 'enabled' { 'ja' } 'disabled' { 'nein' } default { 'nicht festgelegt' } }) } }
        'version' { if ($v -is [string] -and $v -cmatch '^Windows \d{2}, version [0-9A-Za-z]{2,10}\z') { $r.Ok = $true; $r.Value = $v; $r.Text = $v } }
        'hours' {
            if ($null -eq $v -or $v -is [string] -or $v -is [ValueType] -or "$($v.'@odata.type')" -ne '#microsoft.graph.windowsUpdateActiveHoursInstall') { break }
            $s = ConvertTo-HUWuTimeText "$($v.activeHoursStart)"; $e = ConvertTo-HUWuTimeText "$($v.activeHoursEnd)"
            if (-not $s -or -not $e -or $s -eq $e) { break }
            $r.Ok = $true; $r.Value = (New-HUWuActiveHours $s $e); $r.Text = "$s-$e"
        }
        'name' { if ($v -is [string]) { $n = ConvertTo-HUWuName $v; if ($n) { $r.Ok = $true; $r.Value = $n; $r.Text = $n } } }
        'desc' { if ($null -eq $v -or $v -is [string]) { $d = ConvertTo-HUWuDescription "$v"; $r.Ok = $true; $r.Value = $d; $r.Text = $(if ($d) { $d } else { '(leer)' }) } }
    }
    return $r
}

# Plan: welche Felder der Sicherung weichen vom Stand jetzt ab? Reine Rechnung, kein Zugriff auf Intune.
# Rows: Field, Label, OldText (jetzt), NewText (Sicherung), Value. Notes: was ausgelassen wird und warum.
function Get-HUWuRestorePlan([string]$Art, $Backup, $Current) {
    $rows = New-Object System.Collections.Generic.List[object]; $notes = New-Object System.Collections.Generic.List[string]
    foreach ($sp in @(Get-HUWuRestoreFields $Art)) {
        $b = ConvertTo-HUWuRestoreValue $sp $Backup
        if (-not $b.Has) { continue }
        if (-not $b.Ok) { $notes.Add("$($sp.L): Wert in der Sicherung nicht verwendbar - ausgelassen"); continue }
        $c = ConvertTo-HUWuRestoreValue $sp $Current
        if ($sp.K -eq 'hours' -and -not $c.Ok) { $notes.Add("$($sp.L): der Ring nutzt jetzt keine aktiven Stunden - ausgelassen"); continue }
        if ($sp.Auto -and "$($Current.PSObject.Properties['approvalType'] | ForEach-Object { $_.Value })" -ne 'automatic') { $notes.Add("$($sp.L): gilt nur bei automatischer Freigabe - ausgelassen"); continue }
        if ($c.Has -and $c.Ok -and [string]::Equals($c.Text, $b.Text, [StringComparison]::Ordinal)) { continue }
        # fehlende und leere Beschreibung gelten als gleich
        if ($sp.K -eq 'desc' -and -not $c.Has -and -not $b.Value) { continue }
        $rows.Add([pscustomobject]@{ Field = "$($sp.F)"; Label = "$($sp.L)"; OldText = $(if (-not $c.Has) { '(nicht gesetzt)' } elseif (-not $c.Ok) { '(anderer Wert)' } else { $c.Text }); NewText = $b.Text; Value = $b.Value })
    }
    return [pscustomobject]@{ Rows = $rows.ToArray(); Notes = $notes.ToArray() }
}

# Dateiname-Anfang der Sicherungen eines Eintrags (wie Save-HUWuBefore)
function Get-HUWuBeforePrefix([string]$TenantKey, [string]$Art, [string]$Id) { return (("$TenantKey`_$Art`_$Id" -replace '[^A-Za-z0-9_.-]', '_') + '_') }

# Sicherungen eines Eintrags, neueste zuerst: File (nur Dateiname), Time (aus dem Dateinamen), Name (Name damals).
# Zu grosse oder nicht lesbare Dateien fehlen in der Liste.
function Get-HUWuBeforeFiles([string]$TenantKey, [string]$Art, [string]$Id, [string]$Root = '', [int]$Max = 30) {
    if (-not $Root) { $Root = Get-HUWuBeforeRoot }
    if (-not "$Id".Trim() -or -not (Test-Path -LiteralPath $Root)) { return @() }
    $pre = Get-HUWuBeforePrefix $TenantKey $Art $Id
    $rx = '^' + [regex]::Escape($pre) + '(\d{8}-\d{6}-\d{3})\.json$'
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($f in @(Get-ChildItem -LiteralPath $Root -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $rx } | Sort-Object Name -Descending)) {
        if ($out.Count -ge $Max) { break }
        if ($f.Length -gt $script:HUWuRestoreMaxBytes) { continue }
        $t = [datetime]::MinValue
        if (-not [datetime]::TryParseExact(([regex]::Match($f.Name, $rx).Groups[1].Value), 'yyyyMMdd-HHmmss-fff', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$t)) { continue }
        $n = ''
        try { $n = "$((Read-HUWuBeforeFile -TenantKey $TenantKey -Art $Art -Id $Id -File $f.Name -Root $Root).displayName)" } catch { continue }
        $out.Add([pscustomobject]@{ File = $f.Name; Time = $t; Name = (ConvertTo-HUWuName $n) })
    }
    return $out.ToArray()
}

# Eine Sicherung lesen. -File ist nur der Dateiname: er muss zum Eintrag passen und im Sicherungsordner liegen,
# die Id in der Datei muss die des Eintrags sein.
function Read-HUWuBeforeFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)][string]$Art, [Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$File, [string]$Root = '')
    if (-not $Root) { $Root = Get-HUWuBeforeRoot }
    [void](Get-HUWuEpInfo $Art); Assert-HUWuId $Id
    $pre = Get-HUWuBeforePrefix $TenantKey $Art $Id
    if ($File -notmatch ('^' + [regex]::Escape($pre) + '\d{8}-\d{6}-\d{3}\.json$')) { throw 'Die Sicherung gehoert nicht zu diesem Eintrag' }
    $p = Join-Path $Root $File
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw "Sicherung '$File' nicht gefunden" }
    if ((Get-Item -LiteralPath $p).Length -gt $script:HUWuRestoreMaxBytes) { throw "Sicherung '$File' ist zu gross" }
    $txt = [IO.File]::ReadAllText($p)
    if (-not $txt.TrimStart([char]0xFEFF, ' ', "`t", "`r", "`n").StartsWith('{')) { throw "Sicherung '$File' ist keine lesbare Sicherung" }
    $j = $null
    try { $j = $txt | ConvertFrom-Json } catch { throw "Sicherung '$File' ist nicht lesbar" }
    if (-not $j -or -not $j.PSObject.Properties['id'] -or -not [string]::Equals("$($j.id)", $Id, [StringComparison]::OrdinalIgnoreCase)) { throw "Sicherung '$File' gehoert zu einem anderen Eintrag" }
    $ty = "$($j.PSObject.Properties['@odata.type'] | ForEach-Object { $_.Value })"
    if ($ty -and $ty -ne (Get-HUWuEpInfo $Art).Type) { throw "Sicherung '$File' ist kein $Art" }
    return $j
}

# Zurueckspielen: Felder einer Sicherung wieder in Intune setzen.
# -Fields: nur diese Felder (bestaetigt in der Vorschau). -Expect: Feld -> @{ Old; New } wie in der Vorschau gezeigt;
# weicht der frische Stand davon ab, wird nichts geaendert. Der Name laeuft ueber Rename-HUWuProfile (gleicher Name im Tenant gesperrt).
# Vor jeder Aenderung wird der Stand jetzt gesichert. Danach wird zurueckgelesen.
# Rueckgabe: Pfad der Sicherung des Stands jetzt, '' = nichts zu aendern.
# -Info (Hashtable) bekommt: Applied (Text je Feld), Notes (ausgelassen), Mismatch (Text, wenn Intune danach anders aussieht).
function Restore-HUWuProfile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Art, [Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$File,
        [string[]]$Fields = @(), [hashtable]$Expect = $null, [string]$Root = '', [string]$BackupRoot = '', [hashtable]$Info = $null)
    $e = Get-HUWuEpInfo $Art; Assert-HUWuId $Id
    if (-not $script:HUWuRestoreFields.ContainsKey($Art)) { throw "$Art laesst sich hier nicht zurueckspielen" }
    $bak = Read-HUWuBeforeFile -TenantKey $TenantKey -Art $Art -Id $Id -File $File -Root $Root
    $cur = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id"
    if (-not $cur -or -not $cur.PSObject.Properties['displayName']) { throw "'$Id' nicht lesbar - nichts geaendert" }
    $plan = Get-HUWuRestorePlan $Art $bak $cur
    $want = @($Fields | Where-Object { "$_" })
    $rows = @($plan.Rows | Where-Object { -not $want.Count -or $want -contains $_.Field })
    if ($Expect) {
        # jedes Feld, das geschrieben wuerde, muss in der Vorschau gestanden haben
        foreach ($r0 in $rows) { if (-not $Expect.ContainsKey("$($r0.Field)")) { throw "$($r0.Label) stand nicht in der Vorschau - nichts geaendert" } }
        foreach ($f in @($Expect.Keys)) {
            $row = @($plan.Rows | Where-Object { $_.Field -eq "$f" })[0]
            if (-not $row) { continue }   # steht inzwischen schon auf dem Wert der Sicherung
            if (-not [string]::Equals("$($row.OldText)", "$($Expect[$f].Old)", [StringComparison]::Ordinal) -or -not [string]::Equals("$($row.NewText)", "$($Expect[$f].New)", [StringComparison]::Ordinal)) {
                throw "Der Stand in Intune hat sich seit der Vorschau geaendert ($($row.Label): jetzt $($row.OldText)) - nichts geaendert, bitte neu laden"
            }
        }
    }
    if ($Info) { $Info['Applied'] = @(); $Info['Notes'] = @($plan.Notes); $Info['Mismatch'] = '' }
    if (-not $rows.Count) { return '' }
    $files = @()
    $nameRow = @($rows | Where-Object { $_.Field -eq 'displayName' })[0]; $descRow = @($rows | Where-Object { $_.Field -eq 'description' })[0]
    $ch = @{}
    foreach ($r in @($rows | Where-Object { $_.Field -notin 'displayName', 'description' })) { $ch[$r.Field] = $r.Value }
    if ($nameRow) {
        # nur wenn der Name wirklich zurueckgespielt wird: ueber das Umbenennen (prueft frisch, ob der Name im Tenant frei ist)
        $ra = @{ TenantKey = $TenantKey; Settings = $Settings; Art = $Art; Id = $Id; NewName = "$($nameRow.Value)"; BackupRoot = $BackupRoot }
        if ($descRow) { $ra['Description'] = "$($descRow.Value)" }
        $files += @(Rename-HUWuProfile @ra)
    } elseif ($descRow) { $ch['description'] = "$($descRow.Value)" }   # ohne Haken beim Namen bleibt der Name unberuehrt, auch ein Name mit doppelten Leerzeichen
    if ($ch.Count) {
        try { $files += @(Set-HUWuSettings -TenantKey $TenantKey -Settings $Settings -Art $Art -Id $Id -Changes $ch -BackupRoot $BackupRoot) }
        catch {
            if ($nameRow) { throw "Der Name$(if ($descRow) { ' und die Beschreibung sind' } else { ' ist' }) schon zurueckgespielt (vorher: $(@($files | Where-Object { $_ })[0])), die Einstellungen nicht: $($_.Exception.Message)" }
            throw
        }
    }
    if ($Info) { $Info['Applied'] = @($rows | ForEach-Object { "$($_.Label): $($_.OldText) -> $($_.NewText)" }) }
    # zuruecklesen: steht jetzt, was in der Sicherung stand? (Intune kann kurz verzoegert sein - dann Hinweis, kein Fehler)
    try {
        $after = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id"
        $rest = @((Get-HUWuRestorePlan $Art $bak $after).Rows | Where-Object { @($rows | ForEach-Object { $_.Field }) -contains $_.Field })
        if ($rest.Count -and $Info) { $Info['Mismatch'] = "Intune zeigt danach noch nicht den Wert der Sicherung bei: $(@($rest | ForEach-Object { "$($_.Label) ($($_.OldText))" }) -join ', ') - bitte neu laden und pruefen" }
    } catch { if ($Info) { $Info['Mismatch'] = 'Stand danach nicht lesbar - bitte neu laden und pruefen' } }
    return "$(@($files | Where-Object { $_ })[0])"
}

# Ring: Pause setzen/aufheben (What quality|feature, Action pause|resume|extend)
function Set-HUWuRingPause {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Id,
        [ValidateSet('quality', 'feature')][string]$What, [ValidateSet('pause', 'resume', 'extend')][string]$Action, [string]$BackupRoot = '')
    Assert-HUWuId $Id
    if ($Action -eq 'extend') {
        $ep = "/deviceManagement/deviceConfigurations/$Id/$(if ($What -eq 'quality') { 'extendQualityUpdatesPause' } else { 'extendFeatureUpdatesPause' })"
        [void](Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint $ep -Method POST -Body @{})
        return ''
    }
    return (Set-HUWuSettings -TenantKey $TenantKey -Settings $Settings -Art 'Update-Ring' -Id $Id -Changes @{ "$($What)UpdatesPaused" = ($Action -eq 'pause') } -BackupRoot $BackupRoot)
}

# Katalog: Zielversionen (Feature-Updates) und beschleunigbare Sicherheitsupdates
function Get-HUWuCatalogChoices {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings)
    $items = @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint '/deviceManagement/windowsUpdateCatalogItems')
    $feat = @($items | Where-Object { "$($_.'@odata.type')" -match 'windowsFeatureUpdateCatalogItem' -and "$($_.version)" } | ForEach-Object {
            $eos = Get-HUWuDate $_.endOfSupportDate
            [pscustomobject]@{ Version = "$($_.version)"; Name = "$($_.displayName)"; EndOfSupport = $eos; Text = "$($_.version)$(if ($eos) { " (Support bis $($eos.ToString('dd.MM.yyyy')))" })" }
        } | Sort-Object Version -Descending -Unique)
    $exp = @($items | Where-Object { "$($_.'@odata.type')" -match 'windowsQualityUpdateCatalogItem' -and $_.isExpeditable -eq $true } | ForEach-Object {
            $d = Get-HUWuDate $_.releaseDateTime
            [pscustomobject]@{ Release = "$($_.releaseDateTime)"; Date = $d; Name = "$($_.displayName)"; Security = ("$($_.classification)" -eq 'security')
                Text = "$($_.displayName)$(if ($d) { " vom $($d.ToString('dd.MM.yyyy'))" })$(if ("$($_.classification)" -ne 'security') { ' (kein Sicherheitsupdate)' })" }
        } | Sort-Object Date -Descending)
    return [pscustomobject]@{ Features = $feat; Expeditable = $exp }
}

# Neues Feature-Update-Profil (ohne Zuweisung). Rollout: @{ Mode = 'now'|'date'|'gradual'; Start; End; Interval }
function New-HUWuFeatureProfile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Version,
        [hashtable]$Rollout = @{ Mode = 'now' }, [bool]$Win10Fallback = $false, [string]$Description = '')
    $body = @{ '@odata.type' = '#microsoft.graph.windowsFeatureUpdateProfile'; displayName = $Name; description = $Description; featureUpdateVersion = $Version
        installLatestWindows10OnWindows11IneligibleDevice = $Win10Fallback; roleScopeTagIds = @('0') }
    $ro = ConvertTo-HUWuRollout $Rollout
    if ($ro) { $body.rolloutSettings = $ro }
    $r = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint '/deviceManagement/windowsFeatureUpdateProfiles' -Method POST -Body $body
    return "$($r.id)"
}

function ConvertTo-HUWuRollout([hashtable]$R) {
    if (-not $R -or "$($R.Mode)" -eq 'now') { return $null }
    $iso = { param($d) ([datetime]$d).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
    $o = @{ '@odata.type' = '#microsoft.graph.windowsUpdateRolloutSettings'; offerStartDateTimeInUTC = (& $iso $R.Start) }
    if ("$($R.Mode)" -eq 'gradual') { $o.offerEndDateTimeInUTC = (& $iso $R.End); $o.offerIntervalInDays = [int]$R.Interval }
    return $o
}

# Neue Expedite-Richtlinie (ohne Zuweisung)
function New-HUWuExpedite {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Release, [ValidateRange(0, 2)][int]$RebootDays = 1)
    $body = @{ '@odata.type' = '#microsoft.graph.windowsQualityUpdateProfile'; displayName = $Name; roleScopeTagIds = @('0')
        expeditedUpdateSettings = @{ '@odata.type' = '#microsoft.graph.expeditedWindowsQualityUpdateSettings'; qualityUpdateRelease = $Release; daysUntilForcedReboot = $RebootDays } }
    $r = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint '/deviceManagement/windowsQualityUpdateProfiles' -Method POST -Body $body
    return "$($r.id)"
}

# Neuer Update-Ring (ohne Zuweisung). Feature-Aufschub 0 - die Zielversion kommt ueber das Feature-Update-Profil.
# Felder laut Graph beta windowsUpdateForBusinessConfiguration; Zeiten als 'HH:mm'.
function New-HUWuRing {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Name,
        [ValidateRange(0, 30)][int]$QualityDeferral = 3, [ValidateRange(0, 30)][int]$QualityDeadline = 3, [ValidateRange(0, 30)][int]$FeatureDeadline = 7,
        [ValidateRange(0, 7)][int]$Grace = 2, [string]$ActiveStart = '07:00', [string]$ActiveEnd = '15:00', [bool]$UserPause = $false, [string]$Description = '', [bool]$AllowWin11 = $false)
    $body = New-HUWuRingBody -Name $Name -QualityDeferral $QualityDeferral -QualityDeadline $QualityDeadline -FeatureDeadline $FeatureDeadline -Grace $Grace -ActiveStart $ActiveStart -ActiveEnd $ActiveEnd -UserPause $UserPause -Description $Description -AllowWin11 $AllowWin11
    $r = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint '/deviceManagement/deviceConfigurations' -Method POST -Body $body
    return "$($r.id)"
}

function New-HUWuRingBody([string]$Name, [int]$QualityDeferral, [int]$QualityDeadline, [int]$FeatureDeadline, [int]$Grace, [string]$ActiveStart, [string]$ActiveEnd, [bool]$UserPause, [string]$Description = '', [bool]$AllowWin11 = $false) {
    $tm = { param($t) $d = [datetime]::MinValue; if (-not [datetime]::TryParseExact("$t".Trim(), [string[]]@('HH:mm', 'H:mm'), [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) { throw "Uhrzeit '$t' ungueltig (HH:mm)" }; $d.ToString('HH:mm') + ':00.0000000' }
    return @{
        '@odata.type' = '#microsoft.graph.windowsUpdateForBusinessConfiguration'; displayName = $Name; description = $Description; roleScopeTagIds = @('0')
        automaticUpdateMode = 'autoInstallAtMaintenanceTime'; microsoftUpdateServiceAllowed = $true; driversExcluded = $false; businessReadyUpdatesOnly = 'all'
        qualityUpdatesDeferralPeriodInDays = $QualityDeferral; featureUpdatesDeferralPeriodInDays = 0; qualityUpdatesPaused = $false; featureUpdatesPaused = $false
        deadlineForQualityUpdatesInDays = $QualityDeadline; deadlineForFeatureUpdatesInDays = $FeatureDeadline; deadlineGracePeriodInDays = $Grace; postponeRebootUntilAfterDeadline = $false
        skipChecksBeforeRestart = $false; featureUpdatesRollbackWindowInDays = 10; allowWindows11Upgrade = $AllowWin11   # 074 B10: Standard aus
        userPauseAccess = $(if ($UserPause) { 'enabled' } else { 'disabled' }); userWindowsUpdateScanAccess = 'enabled'; updateNotificationLevel = 'defaultNotifications'
        installationSchedule = @{ '@odata.type' = '#microsoft.graph.windowsUpdateActiveHoursInstall'; activeHoursStart = (& $tm $ActiveStart); activeHoursEnd = (& $tm $ActiveEnd) }
    }
}

# Neue Treiber-Richtlinie (ohne Zuweisung). Aufschub gilt nur bei automatischer Freigabe.
function New-HUWuDriverProfile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Name,
        [ValidateSet('automatic', 'manual')][string]$Approval = 'automatic', [ValidateRange(0, 30)][int]$DeferDays = 7, [string]$Description = '')
    $body = @{ '@odata.type' = '#microsoft.graph.windowsDriverUpdateProfile'; displayName = $Name; description = $Description; approvalType = $Approval; roleScopeTagIds = @('0') }
    if ($Approval -eq 'automatic') { $body.deploymentDeferralInDays = $DeferDays }
    $r = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint '/deviceManagement/windowsDriverUpdateProfiles' -Method POST -Body $body
    return "$($r.id)"
}

# --- Sichern / Importieren (JSON-Datei, ohne Zuweisungen) ---
$script:HUWuExportSkip = @('id', 'createdDateTime', 'lastModifiedDateTime', 'version', 'assignments', 'supportsScopeTags', 'roleScopeTagIds',
    'deviceManagementApplicabilityRuleOsEdition', 'deviceManagementApplicabilityRuleOsVersion', 'deviceManagementApplicabilityRuleDeviceMode',
    'deviceReporting', 'newUpdates', 'inventorySyncStatus', 'releaseDateDisplayName', 'deployableContentDisplayName', 'endOfSupportDate',
    'qualityUpdatesPauseStartDate', 'featureUpdatesPauseStartDate', 'qualityUpdatesPauseExpiryDateTime', 'featureUpdatesPauseExpiryDateTime',
    'qualityUpdatesRollbackStartDateTime', 'featureUpdatesRollbackStartDateTime', 'qualityUpdatesWillBeRolledBack', 'featureUpdatesWillBeRolledBack')

# Graph-Objekt -> Body zum Neuanlegen (Verwaltungsfelder weg, Pause aus, alte Verteilzeitraeume weg)
function ConvertTo-HUWuExportBody([string]$Art, $Raw, [datetime]$Now = (Get-Date)) {
    $ep = Get-HUWuEpInfo $Art
    $b = @{ '@odata.type' = $ep.Type }   # Hashtable: Invoke-HUIntuneGraph will [hashtable]
    foreach ($pp in @($Raw.PSObject.Properties)) {
        $n = "$($pp.Name)"
        if ($n -like '*@odata*' -or $n -eq '@odata.type' -or $script:HUWuExportSkip -contains $n) { continue }
        $b[$n] = $pp.Value
    }
    if ($Art -eq 'Update-Ring') { $b['qualityUpdatesPaused'] = $false; $b['featureUpdatesPaused'] = $false }
    if ($b.ContainsKey('rolloutSettings')) {
        $st = $(if ($b['rolloutSettings']) { Get-HUWuDate $b['rolloutSettings'].offerStartDateTimeInUTC } else { $null })
        if (-not $st -or $st -lt $Now) { $b.Remove('rolloutSettings') }   # Zeitraum liegt in der Vergangenheit -> sofort verfuegbar
    }
    return $b
}

function New-HUWuExportDoc([object[]]$Rows, [hashtable]$Names = @{}, [datetime]$Now = (Get-Date)) {
    $seen = @{}
    $items = @(foreach ($r in @($Rows)) {
            $k = "$($r.Art)|$($r.Name)"
            if ($seen.ContainsKey($k) -or -not $r.Raw) { continue }
            $seen[$k] = 1
            # Werte vorher berechnen: $(if ...) direkt im [ordered]-Literal wirft "Argument types do not match"
            $q = "$($r.Tenant)"; if ($Names.ContainsKey($q)) { $q = "$($Names[$q])" }
            $body = ConvertTo-HUWuExportBody $r.Art $r.Raw $Now
            [pscustomobject]@{ Art = "$($r.Art)"; Name = "$($r.Name)"; Quelle = $q; Body = $body }
        })
    return [pscustomobject]@{ Format = 'HU-WinUpdates'; FormatVersion = 1; Erstellt = $Now.ToString('yyyy-MM-dd HH:mm'); Items = $items }
}

# Datei lesen und pruefen. Rueckgabe: Liste @{ Art; Name; Quelle; Body(hashtable) }
# 074 B3: Datei hoechstens 1 MB und 50 Eintraege; Verwaltungsfelder, Zuweisungen und fremde @odata-Angaben werden verworfen,
# Name ohne Steuerzeichen (max. 120). Angelegt wird immer unter dem angezeigten Namen.
function Read-HUWuExportFile([string]$Path) {
    if ((Get-Item -LiteralPath $Path).Length -gt 1MB) { throw 'Datei zu gross (max. 1 MB) - keine WIN-Updates-Vorlage' }
    $j = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ("$($j.Format)" -ne 'HU-WinUpdates') { throw 'Keine WIN-Updates-Sicherung (Format fehlt)' }
    if (@($j.Items).Count -gt 50) { throw 'Zu viele Eintraege (max. 50)' }
    return @(foreach ($it in @($j.Items)) {
            if (-not $script:HUWuEp.ContainsKey("$($it.Art)") -or -not "$($it.Name)") { continue }
            $name = ConvertTo-HUWuName "$($it.Name)"
            if (-not $name) { continue }
            $h = @{}
            foreach ($pp in @($it.Body.PSObject.Properties)) {
                $n = "$($pp.Name)"
                if ($n -like '*@odata*' -or $script:HUWuExportSkip -contains $n) { continue }
                $h[$n] = ConvertTo-HUWuCleanValue $pp.Value
            }
            $h['@odata.type'] = (Get-HUWuEpInfo "$($it.Art)").Type
            $h['roleScopeTagIds'] = @('0')
            $h['displayName'] = $name
            [pscustomobject]@{ Art = "$($it.Art)"; Name = $name; Quelle = "$($it.Quelle)"; Body = $h }
        })
}

# 074 B40: Namen einer Art frisch aus Intune (Import prueft kurz vor dem Anlegen, nicht gegen die Anzeige)
function Get-HUWuExistingNames {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Art)
    $e = Get-HUWuEpInfo $Art
    $l = @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint $e.Ep)
    if ($Art -eq 'Update-Ring') { $l = @($l | Where-Object { "$($_.'@odata.type')" -match 'windowsUpdateForBusinessConfiguration' }) }
    return @($l | ForEach-Object { "$($_.displayName)" } | Where-Object { $_ })
}

# Aus Sicherung anlegen (ohne Zuweisung). Name optional ueberschreiben.
function New-HUWuFromBody {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Art, [Parameter(Mandatory)]$Body, [string]$Name = '')
    $b = @{}; foreach ($k in @($Body.Keys)) { $b[$k] = $Body[$k] }
    if ($Name) { $b['displayName'] = $Name }
    $r = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint (Get-HUWuEpInfo $Art).Ep -Method POST -Body $b
    return "$($r.id)"
}

# Treiber: approve | decline | suspend fuer mehrere Treiber einer Richtlinie. Rueckgabe: bulkDriverActionResult
function Invoke-HUWuDriverAction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$ProfileId,
        [ValidateSet('approve', 'decline', 'suspend')][string]$Action, [Parameter(Mandatory)][string[]]$DriverIds, [datetime]$Date = (Get-Date))
    Assert-HUWuId $ProfileId 'Treiber-Richtlinie'
    $DriverIds = @($DriverIds | Where-Object { "$_".Trim() })   # Pruefung 078 B2: leere Eintraege nicht senden
    if (-not $DriverIds.Count) { throw 'Keine Treiber gewaehlt - nichts zu tun' }
    $body = @{ actionName = $Action; driverIds = @($DriverIds) }
    if ($Action -eq 'approve') { $body.deploymentDate = $Date.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
    $r = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "/deviceManagement/windowsDriverUpdateProfiles/$ProfileId/executeAction" -Method POST -Body $body
    if ($r -and $r.PSObject.Properties['value']) { return $r.value }
    return $r
}

# Profil loeschen (vorher sichern, samt Zuweisungen). 074 B1: zugewiesene Update-Ringe nie;
# zugewiesene Feature- und Treiber-Profile nur mit -Force (App: zweite Rueckfrage; Zusatzmodule: nie).
function Remove-HUWuProfile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Art, [Parameter(Mandatory)][string]$Id, [string]$BackupRoot = '', [switch]$Force, [hashtable]$Info = $null)
    $e = Get-HUWuEpInfo $Art; Assert-HUWuId $Id
    # frisch nachgesehen, nicht aus der Anzeige
    $asg = @(Get-HUWuAssignmentsFresh $TenantKey $Settings $Art $Id)
    if ($asg.Count) {
        if ($Art -eq 'Update-Ring') { throw 'Update-Ring ist zugewiesen - erst die Zuweisungen entfernen, dann loeschen' }
        if ($Art -in 'Feature-Update', 'Treiber-Update' -and -not $Force) { throw "$Art ist zugewiesen ($($asg.Count) Zuweisung(en)) - erst die Zuweisungen entfernen, dann loeschen" }
    }
    $before = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id"
    $f = Save-HUWuBefore $TenantKey $Art $before $BackupRoot $asg
    if ($Info) { $Info['Assignments'] = @($asg | Where-Object { $_ -and $_.target } | ForEach-Object { Get-HUWuTargetKey $_.target }) }   # 074 B17: fuers Protokoll
    [void](Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "$($e.Ep)/$Id" -Method DELETE)
    return $f
}

# ============================================================================
# Fortschritt (2.6.32): Intune-Exportberichte. Ein Leserecht genuegt (DeviceManagementConfiguration.Read.All).
# Quelle: https://learn.microsoft.com/en-us/intune/intune-service/fundamentals/reports-export-graph-available-reports
# Erfahrung: Der Geraetebericht eines Feature-Updates hinkt nach - Geraete mit der Zielversion fehlen darin oder
# stehen noch als offen. "Auf Zielversion" kommt deshalb aus der Geraeteliste (Build je Geraet).
# ============================================================================
$script:HUWuSummaryReports = @{ 'Feature-Update' = 'FeatureUpdatePolicyStatusSummary'; 'Treiber-Update' = 'DriverUpdatePolicyStatusSummary'; 'Expedite' = 'QualityUpdatePolicyStatusSummary' }
function Get-HUWuSummaryReportName([string]$Art) { if ($script:HUWuSummaryReports.ContainsKey($Art)) { return "$($script:HUWuSummaryReports[$Art])" }; return '' }

# Spalten des Geraeteberichts (ohne Benutzer)
$script:HUWuDeviceStateSelect = @('PolicyId', 'DeviceId', 'DeviceName', 'AggregateState', 'CurrentDeviceUpdateStatus', 'CurrentDeviceUpdateSubstatus', 'FeatureUpdateVersion',
    'LatestAlertMessage', 'LatestAlertMessageDescription', 'LatestAlertRecommendedAction', 'EventDateTimeUTC')
function Get-HUWuDeviceStateSelect { return @($script:HUWuDeviceStateSelect) }

# Inhalt der Berichtsdatei (JSON mit "values") -> Zeilen. Unlesbares wirft.
function ConvertFrom-HUWuReportJson([string]$Json) {
    $t = "$Json".Trim()
    if (-not $t.StartsWith('{')) { throw 'Bericht hat kein erwartetes Format (kein JSON-Objekt)' }
    $j = $t | ConvertFrom-Json
    if (-not $j -or -not $j.PSObject.Properties['values']) { throw 'Bericht hat kein erwartetes Format ("values" fehlt)' }
    return @($j.values | Where-Object { $_ })
}

# Exportbericht lesen: Auftrag anlegen, auf "completed" warten, ZIP laden, JSON lesen. Rueckgabe: Zeilen.
# Die Adresse der Datei ist vorab signiert - sie wird ohne Token geladen und nie protokolliert.
function Get-HUWuReport {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$ReportName,
        [string]$Filter = '', [string[]]$Select = @(), [ValidateRange(10, 600)][int]$TimeoutSec = 120)
    if ($ReportName -notmatch '^[A-Za-z]{3,80}$') { throw "Berichtsname '$ReportName' ungueltig" }
    $body = @{ reportName = $ReportName; format = 'json' }
    if ($Filter) { $body.filter = $Filter }
    if (@($Select).Count) { $body.select = @($Select) }
    $job = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint '/deviceManagement/reports/exportJobs' -Method POST -Body $body
    $id = "$($job.id)"
    if (-not $id) { throw "Bericht $ReportName`: Intune hat keinen Auftrag angelegt" }
    if ($id -match "['/\\?#\s]") { throw "Bericht $ReportName`: unerwartete Auftragskennung" }
    $end = (Get-Date).AddSeconds($TimeoutSec)
    while ("$($job.status)" -notin 'completed', 'failed') {
        if ((Get-Date) -gt $end) { throw "Bericht $ReportName`: nach $TimeoutSec s nicht fertig" }
        Start-Sleep -Seconds 2
        $job = Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint "/deviceManagement/reports/exportJobs('$id')"
    }
    if ("$($job.status)" -ne 'completed' -or -not "$($job.url)") { throw "Bericht $ReportName`: Intune meldet '$($job.status)'" }
    $zip = Join-Path ([IO.Path]::GetTempPath()) ("HU-Bericht-" + [guid]::NewGuid().ToString('N') + '.zip')
    try {
        Invoke-WebRequest -Uri "$($job.url)" -OutFile $zip -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop
        return @(Read-HUWuReportZip $zip)
    } catch {
        # die Adresse (mit Signatur) gehoert nicht ins Protokoll
        throw "Bericht $ReportName`: $(("$($_.Exception.Message)" -replace 'https?://\S+', '<Adresse>'))"
    } finally { Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue }
}

# Erste JSON-Datei aus dem ZIP eines Exportberichts -> Zeilen (hoechstens 50 MB entpackt)
function Read-HUWuReportZip([string]$Path) {
    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop } catch { }
    $z = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $e = @($z.Entries | Where-Object { $_.Name -like '*.json' } | Select-Object -First 1)[0]
        if (-not $e) { throw 'Bericht enthaelt keine JSON-Datei' }
        if ($e.Length -gt 50MB) { throw "Bericht ist zu gross ($([int]($e.Length / 1MB)) MB)" }
        $s = $e.Open()
        try { $rd = New-Object IO.StreamReader($s, [Text.Encoding]::UTF8); $txt = $rd.ReadToEnd() } finally { $s.Dispose() }
        return @(ConvertFrom-HUWuReportJson $txt)
    } finally { $z.Dispose() }
}

# Fehlertext eines Berichtsabrufs fuer Protokoll und Spalte (nur lesen - kein Angebot, ein Schreibrecht zu erteilen)
function Get-HUWuReportErrorText([string]$Message) {
    $m = "$Message"
    if ($m -match '403|Forbidden|Authorization') { return 'Berechtigung fehlt (DeviceManagementConfiguration.Read.All)' }
    if ($m -match '429|Too ?Many') { return 'Intune drosselt gerade (429) - spaeter noch einmal' }
    if ($m.Length -gt 160) { $m = $m.Substring(0, 160) + ' ...' }
    return $m
}

# Zielversion ('Windows 11, version 26H2') -> Build (0 = unbekannt). Erst die feste Liste, dann der Katalog.
function Get-HUWuTargetBuild([string]$VersionText, [hashtable]$Catalog = $null) {
    $tok = @(Get-HUWuVersionTokens $VersionText | Select-Object -First 1)[0]
    if (-not $tok) { return 0 }
    $w10 = ("$VersionText" -match '(?i)windows\s*10')
    foreach ($b in @($script:HUWuBuilds.Keys | Sort-Object -Descending)) {
        $x = $script:HUWuBuilds[$b]
        if ("$($x[1])" -eq $tok -and (("$($x[0])" -eq 'Windows 10') -eq $w10)) { return [int]$b }
    }
    if ($Catalog) {
        foreach ($b in @($Catalog.Keys | Sort-Object -Descending)) {
            if (([int]$b -lt 22000) -ne $w10) { continue }
            if (@(@($Catalog[$b]) | Where-Object { $_ -and "$($_.VersionName)".ToUpper() -eq $tok }).Count) { return [int]$b }
        }
    }
    return 0
}

# Zahl aus einer Berichtszeile (fehlt die Spalte: $null)
function Get-HUWuReportInt($Row, [string]$Name) {
    if (-not $Row -or -not $Row.PSObject.Properties[$Name]) { return $null }
    $n = 0; if ([int]::TryParse("$($Row.$Name)", [ref]$n)) { return $n }
    return $null
}

# Spalte "Fortschritt" der Ringe und Profile setzen. Sums: Art -> Zeilen des Summenberichts ODER Fehlertext;
# $null = noch nicht geladen (Spalte bleibt leer). Fehlt eine Richtlinie im Bericht, steht "keine Daten" - nicht 0.
function Set-HUWuProgress([object[]]$Policies, $Sums, [object[]]$Devices = @(), [hashtable]$Catalog = $null) {
    foreach ($p in @($Policies | Where-Object { $_ })) {
        if (-not $p.PSObject.Properties['Fortschritt']) { $p | Add-Member -NotePropertyName Fortschritt -NotePropertyValue '' -Force }
        $p.Fortschritt = ''
        if (-not (Get-HUWuSummaryReportName "$($p.Art)")) { continue }
        if ($null -eq $Sums -or -not $Sums.ContainsKey("$($p.Art)")) { continue }
        $rows = $Sums["$($p.Art)"]
        if ($rows -is [string]) { $p.Fortschritt = "nicht lesbar: $rows"; continue }
        $r = @(@($rows) | Where-Object { $_ -and "$($_.PolicyId)" -eq "$($p.Id)" } | Select-Object -First 1)[0]
        $txt = ''
        if (-not $r) { $txt = 'keine Daten im Bericht' }
        else {
            $ok = Get-HUWuReportInt $r 'CountDevicesSuccessStatus'; $run = Get-HUWuReportInt $r 'CountDevicesInProgressStatus'
            $bad = Get-HUWuReportInt $r 'CountDevicesErrorStatus'; $can = Get-HUWuReportInt $r 'CountDevicesCancelledStatus'
            $z = { param($v) if ($null -eq $v) { '?' } else { "$v" } }
            if ("$($p.Art)" -eq 'Feature-Update') { $txt = "offen $(& $z $run), Fehler $(& $z $bad)$(if ($ok) { ", laut Bericht fertig $ok" })" }
            else { $txt = "fertig $(& $z $ok), laeuft $(& $z $run), Fehler $(& $z $bad)$(if ($can) { ", abgebrochen $can" })" }
        }
        if ("$($p.Art)" -eq 'Feature-Update') {
            $ver = ''; if ($p.Raw -and $p.Raw.PSObject.Properties['featureUpdateVersion']) { $ver = "$($p.Raw.featureUpdateVersion)" }
            $tb = Get-HUWuTargetBuild $ver $Catalog
            $dv = @($Devices | Where-Object { $_ })
            if ($tb -gt 0 -and $dv.Count) {
                $w10 = ($tb -lt 22000)
                $n = @($dv | Where-Object { [int]$_.BuildNr -ge $tb -and (([int]$_.BuildNr -lt 22000) -eq $w10) }).Count
                $txt += "; im Tenant auf $(@(Get-HUWuVersionTokens $ver)[0]) oder neuer: $n von $($dv.Count)"
            }
        }
        $p.Fortschritt = $txt
    }
}

# Zeile des Geraeteberichts (FeatureUpdateDeviceState) -> Anzeigezeile. DevById: Intune-Id (klein) -> Geraet aus Get-HUWuInventory.
# Bekannte Zustaende deutsch, unbekannte so, wie Intune sie nennt.
function ConvertTo-HUWuProgressRow([string]$Tenant, [string]$Profil, $R, [hashtable]$DevById = @{}) {
    $g = { param($n) if ($R -and $R.PSObject.Properties[$n] -and $null -ne $R.$n) { "$($R.$n)" } else { '' } }
    $loc = { param($n) $v = & $g "$($n)_loc"; if ($v) { $v } else { & $g $n } }
    $st = switch (& $g 'AggregateState') { 'InProgress' { 'offen' } 'Success' { 'fertig' } 'Error' { 'Fehler' } 'Cancelled' { 'abgebrochen' } default { & $loc 'AggregateState' } }
    $map = @{ 'Offering' = 'angeboten'; 'Pending' = 'geplant'; 'Cancelled' = 'abgebrochen'; 'Offer ready' = 'Angebot bereit'; 'Scheduled' = 'eingeplant'; 'Not supported' = 'Geraet nicht geeignet' }
    $tr = { param($v) if ($v -and $map.ContainsKey($v)) { $map[$v] } else { $v } }
    $a = & $tr (& $loc 'CurrentDeviceUpdateStatus'); $b = & $tr (& $loc 'CurrentDeviceUpdateSubstatus')
    $step = (@($a, $b) | Where-Object { $_ } | Select-Object -Unique) -join ' / '
    $alarm = $(if ((& $g 'LatestAlertMessage') -in '', '0') { '' } else { (@((& $loc 'LatestAlertMessage'), (& $loc 'LatestAlertMessageDescription')) | Where-Object { $_ -and $_ -ne '0' } | Select-Object -Unique) -join ': ' })
    $rec = $(if ((& $g 'LatestAlertRecommendedAction') -in '', '0') { '' } else { & $loc 'LatestAlertRecommendedAction' })
    $d = $null; $k = (& $g 'DeviceId').ToLower(); if ($k -and $DevById.ContainsKey($k)) { $d = $DevById[$k] }
    $ev = Get-HUWuDate (& $g 'EventDateTimeUTC')
    return [pscustomobject][ordered]@{
        Tenant = $Tenant; Profil = $Profil; Geraet = $(if ($d) { "$($d.Geraet)" } else { & $g 'DeviceName' }); Zustand = $st; Schritt = $step
        'Version jetzt' = $(if ($d) { "$($d.Version)" } else { 'nicht mehr in Intune' }); Ziel = (& $g 'FeatureUpdateVersion')
        'Stand vom' = $(if ($ev) { $ev.ToString('yyyy-MM-dd') } else { '' }); 'Letzter Sync' = $(if ($d) { "$($d.LetzterSync)" } else { '' })
        Alarm = $alarm; Empfehlung = $rec
    }
}

# Geraetezeilen sortieren: Fehler, abgebrochen, offen, fertig; darin nach Tenant und Geraet
function Get-HUWuProgressSorted([object[]]$Rows) {
    $o = @{ 'Fehler' = 0; 'abgebrochen' = 1; 'offen' = 2; 'fertig' = 3 }
    return @($Rows | Where-Object { $_ } | Sort-Object @{ e = { if ($o.ContainsKey("$($_.Zustand)")) { $o["$($_.Zustand)"] } else { 2 } } }, Tenant, Geraet)
}

# Zeilen gleicher Art+Name ueber Tenants zusammenfassen (wie Wartung > In Intune)
function Get-HUWuPolicyGroups([object[]]$Inventories, [hashtable]$TenantNames = @{}) {
    $all = @($Inventories | Where-Object { $_ } | ForEach-Object { @($_.Policies) })
    foreach ($g in @($all | Group-Object { "$($_.Art)|$("$($_.Name)".ToLower())" } | Sort-Object Name)) {
        $items = @($g.Group)
        $f = $items[0]
        $tn = @($items | ForEach-Object { if ($TenantNames.ContainsKey($_.Tenant)) { $TenantNames[$_.Tenant] } else { $_.Tenant } })
        $sets = @($items | ForEach-Object { $_.Einstellung } | Select-Object -Unique)
        $asg = @($items | ForEach-Object { $_.Zuweisung } | Select-Object -Unique)
        [pscustomobject]@{
            Key = "$($g.Name)"; Art = $f.Art; Name = $f.Name; Tenants = ($tn -join ', ')
            Einstellung = $(if ($sets.Count -le 1) { $sets[0] } else { "je Tenant verschieden ($($sets.Count))" })
            Pause = (@($items | ForEach-Object { $_.Pause } | Where-Object { $_ } | Select-Object -Unique) -join '; ')
            Zuweisung = $(if ($asg.Count -le 1) { $asg[0] } else { 'je Tenant verschieden' })
            Hinweis = (@($items | ForEach-Object { $_.Hinweis } | Where-Object { $_ } | Select-Object -Unique) -join '; ')
            # ein Tenant: nur der Text; mehrere: je Tenant mit Namen davor
            Fortschritt = $(if ($items.Count -eq 1) { "$(if ($f.PSObject.Properties['Fortschritt']) { $f.Fortschritt })" } else {
                    (@(for ($i = 0; $i -lt $items.Count; $i++) { $x = $(if ($items[$i].PSObject.Properties['Fortschritt']) { "$($items[$i].Fortschritt)" } else { '' }); if ($x) { "$($tn[$i]): $x" } }) -join ' | ') })
            Items = $items
        }
    }
}

Export-ModuleMember -Function Add-HUWuCrossHints, ConvertTo-HUWuDescription, Get-HUWuReportErrorText, Get-HUWuSummaryReportName, Get-HUWuDeviceStateSelect, ConvertFrom-HUWuReportJson, Get-HUWuReport, Read-HUWuReportZip, Get-HUWuTargetBuild, Set-HUWuProgress, ConvertTo-HUWuProgressRow, Get-HUWuProgressSorted, ConvertTo-HUWuTimeText, New-HUWuActiveHours, Get-HUWuVersionTokens, ConvertTo-HUWuName, Get-HUWuRenameArts, Rename-HUWuProfile, Get-HUWuExistingNames, Get-HUWuRange, Assert-HUWuId, Get-HUWuActiveHoursHint, ConvertTo-HUWuCleanValue, ConvertTo-HUWuExportBody, New-HUWuExportDoc, Read-HUWuExportFile, New-HUWuFromBody, New-HUWuRing, New-HUWuRingBody, New-HUWuDriverProfile, Get-HUWuEpInfo, Save-HUWuBefore, ConvertTo-HUWuTarget, Get-HUWuTargetKey, Set-HUWuAssignment, Set-HUWuSettings, Set-HUWuRingPause,
    Get-HUWuCatalogChoices, New-HUWuFeatureProfile, Remove-HUWuProfile, Get-HUWuAssignmentsFresh, ConvertTo-HUWuRollout, New-HUWuExpedite, Invoke-HUWuDriverAction, Get-HUWuPolicyGroups,
    ConvertTo-HUWuJoinText, ConvertTo-HUWuDriverRow, Get-HUWuDriverMatrix, Get-HUWuBuildInfo, ConvertFrom-HUWuCatalog, Get-HUWuPatchState, Get-HUWuMissingCount, Get-HUWuRestoreFields, ConvertTo-HUWuRestoreValue, Get-HUWuRestorePlan, Get-HUWuBeforeFiles, Read-HUWuBeforeFile, Restore-HUWuProfile, Get-HUWuGrace, Test-HUWuInGrace, Set-HUWuGrace, Get-HUWuDue, Get-HUWuStates, Get-HUWuStateName, Get-HUWuStaleDays, Get-HUWuStateOf, Get-HUWuStateCounts,Get-HUWuLatestText, Get-HUWuInventory,
    ConvertTo-HUWuPolicyRow, Get-HUWuMatrix, Get-HUWuSummary, Get-HUWuAssignText
