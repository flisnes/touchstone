<#
.SYNOPSIS
Development setup: links the addon into a WoW AddOns folder and builds the
data pack of one region from the hourly scans, including the incomplete
current day.

.DESCRIPTION
1. Creates junctions in <AddOnsPath> for Touchstone and
   Touchstone_Data_<REGION> to the folders of the same names in addon\,
   so edits to the addon and new data take effect with /reload.
2. Takes what is published on the "data" branch: the daily aggregates of the
   completed days, the hourly prices of the last days and how the auctions
   of the last two weeks sold, for the chance to sell (the files the nightly
   release is built from).
3. Downloads the scans of today, and of window days not published yet, from
   the private data repository and aggregates them. For a day of the last
   -HourlyDays days that has no hourly prices yet, it downloads that day's
   scans as well, builds the hourly prices from them and deletes the scans:
   about 10 MB a scan for EU or US, 24 a day, each day only once.
4. Downloads the item names (items.json) and the recipes (crafting.json) of
   the website, for the addon's search and its crafting costs. Without a
   website, or when a download fails, the addon has those of the last
   download, or none.
5. Writes the data pack addon\Touchstone_Data_<REGION> (git-ignored):
   Data.lua and its TOC.

Run it again to pick up new scans, then /reload in game. Needs git, Node 22 or
later and gh with access to the data repository. Local scans are deleted once
their day is published or has left the 29-day window.

.EXAMPLE
.\tools\dev-sync.ps1

.EXAMPLE
.\tools\dev-sync.ps1 -Region us -AddOnsPath "D:\World of Warcraft\_forever_\Interface\AddOns"
#>
param(
    [string] $AddOnsPath = 'C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns',
    [string] $Region = 'eu',
    # Default: the repository of this checkout, and <owner>/auction-ledger-data.
    [string] $Repo,
    [string] $DataRepo,
    # Days before today with hourly prices in the data pack. 0 leaves them out, as in a
    # release: hourly prices are held back for now.
    [Alias('ScanDays')] [ValidateRange(0, 29)] [int] $HourlyDays = 0,
    # House ids that get the hourly prices, for a smaller Data.lua. Default: every house.
    [int[]] $ScanHouses = @(),
    # Only create the junctions.
    [switch] $LinkOnly
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Assert-ExitCode([string] $What) {
    if ($LASTEXITCODE -ne 0) { throw "$What failed (exit code $LASTEXITCODE)." }
}

# Runs a command that may fail, without its error text. With the preference
# 'Stop', Windows PowerShell turns the error text of a program into an error
# of the script when it is redirected.
function Invoke-Quiet([scriptblock] $Command) {
    $ErrorActionPreference = 'Continue'
    & $Command 2>$null
}

$root = Split-Path $PSScriptRoot -Parent
$pack = "Touchstone_Data_$($Region.ToUpper())"

# 1. Junctions, which unlike symbolic links need no administrator rights.
function Add-Junction([string] $Name) {
    $source = Join-Path $root "addon\$Name"
    New-Item -ItemType Directory -Force $source | Out-Null
    $link = Join-Path $AddOnsPath $Name
    $existing = Get-Item $link -ErrorAction SilentlyContinue
    if (-not $existing) {
        New-Item -ItemType Junction -Path $link -Target $source | Out-Null
        Write-Host "Linked $link -> $source"
    } elseif (-not $existing.LinkType) {
        throw "$link is a real folder (an installed release?). Remove it and run again."
    } elseif (([string]($existing.Target | Select-Object -First 1)).TrimEnd('\') -ne $source) {
        throw "$link points to $($existing.Target), not to $source. Remove it and run again."
    }
}
if (-not (Test-Path $AddOnsPath)) { throw "AddOns folder not found: $AddOnsPath" }
Add-Junction 'Touchstone'
Add-Junction $pack
if ($LinkOnly) { return }

Push-Location $root
try {
    if (-not $Repo) {
        $Repo = gh repo view --json nameWithOwner --jq .nameWithOwner
        Assert-ExitCode 'gh repo view'
    }
    if (-not $DataRepo) { $DataRepo = "$($Repo.Split('/')[0])/auction-ledger-data" }

    $dailyDir = Join-Path $root "data\daily\$Region"
    $hourlyDir = Join-Path $root "data\hourly\$Region"
    $sellDir = Join-Path $root "data\sell\$Region"
    $scanDir = Join-Path $root 'scans'
    New-Item -ItemType Directory -Force $dailyDir, $hourlyDir, $sellDir, $scanDir | Out-Null

    # 2. The files of one kind ("daily", "hourly" or "sell") on the "data" branch, as
    # name -> hash. A local file with another hash (built here from scans
    # while its day was incomplete, or replaced by a backfill) is downloaded
    # again.
    git ls-remote --exit-code --heads origin data | Out-Null
    $hasDataBranch = $LASTEXITCODE -eq 0
    if (-not $hasDataBranch -and $LASTEXITCODE -ne 2) { throw "git ls-remote failed (exit code $LASTEXITCODE)." }
    function Get-Published([string] $Kind, [string] $Dir) {
        $published = @{}
        if (-not $hasDataBranch) { return $published }
        $listing = Invoke-Quiet { gh api "repos/$Repo/contents/$Kind/${Region}?ref=data" --jq '.[] | [.name, .sha] | @tsv' }
        if ($LASTEXITCODE -ne 0) {
            Write-Host "The data branch has no $Kind files for region $Region."
            return $published
        }
        foreach ($line in $listing) {
            $name, $sha = $line -split "`t"
            if ($name -like '*.json.gz') { $published[$name] = $sha }
        }
        $fetched = 0
        foreach ($name in $published.Keys) {
            $file = Join-Path $Dir $name
            if ((Test-Path $file) -and (git hash-object --no-filters -- $file) -eq $published[$name]) { continue }
            Invoke-WebRequest "https://raw.githubusercontent.com/$Repo/data/$Kind/$Region/$name" -OutFile $file -UseBasicParsing
            $fetched++
        }
        Write-Host "Published $Kind files: $($published.Count) on the data branch, $fetched downloaded"
        return $published
    }
    $published = Get-Published 'daily' $dailyDir
    $publishedHourly = Get-Published 'hourly' $hourlyDir
    Get-Published 'sell' $sellDir | Out-Null

    # 3. The scans: of today and of window days that are not published
    # ($needed, kept on disk so that each run rebuilds those days), and of
    # days of the last $HourlyDays days without hourly prices ($hourlyOnly).
    $today = [DateTime]::UtcNow.ToString('yyyy-MM-dd')
    $oldest = [DateTime]::UtcNow.AddDays(-29).ToString('yyyy-MM-dd')
    $hourlyOldest = [DateTime]::UtcNow.AddDays(-$HourlyDays).ToString('yyyy-MM-dd')
    # The hourly prices built earlier stay on disk for a week, whether the pack takes them or not.
    $keptHourly = [Math]::Max($HourlyDays, 7)
    $releaseId = Invoke-Quiet { gh api "repos/$DataRepo/releases/tags/scans-$Region" --jq .id }
    if ($LASTEXITCODE -ne 0) { throw "No scans-$Region release in $DataRepo, or gh has no access to it." }
    $assets = gh api --paginate "repos/$DataRepo/releases/$releaseId/assets?per_page=100" --jq '.[] | [.name, .size] | @tsv'
    Assert-ExitCode 'Listing scans'

    # Whether a completed day has hourly prices here that cover all of it. A
    # file written before the day ended was built here from a part of its
    # scans and is not published yet: it is built again.
    function Test-Hourly([string] $Day) {
        if ($publishedHourly.ContainsKey("$Day.json.gz")) { return $true }
        $file = Get-Item (Join-Path $hourlyDir "$Day.json.gz") -ErrorAction SilentlyContinue
        if (-not $file) { return $false }
        $dayEnd = [DateTime]::ParseExact($Day, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture).AddDays(1)
        if ($file.LastWriteTimeUtc -ge $dayEnd) { return $true }
        Remove-Item $file.FullName
        return $false
    }

    $needed = @{}
    $hourlyOnly = @{}
    $hasHourly = @{}
    foreach ($line in $assets) {
        $name, $size = $line -split "`t"
        if ($name -notmatch "^scan-$Region-(\d{4})(\d{2})(\d{2})T\d{4}Z\.json\.gz$") { continue }
        $day = "$($Matches[1])-$($Matches[2])-$($Matches[3])"
        if ($day -lt $oldest -or $day -gt $today) { continue }
        if (-not $published.ContainsKey("$day.json.gz")) {
            $needed[$name] = [long]$size
        } elseif ($HourlyDays -gt 0 -and $day -ge $hourlyOldest) {
            if (-not $hasHourly.ContainsKey($day)) { $hasHourly[$day] = Test-Hourly $day }
            if (-not $hasHourly[$day]) {
                if (-not $hourlyOnly.ContainsKey($day)) { $hourlyOnly[$day] = @{} }
                $hourlyOnly[$day][$name] = [long]$size
            }
        }
    }

    # Downloads the scans of $Wanted (name -> size) that are not on disk. A
    # size mismatch is an interrupted download.
    $script:downloaded = 0
    function Get-Scans([hashtable] $Wanted) {
        $missing = @($Wanted.Keys | Sort-Object | Where-Object {
            $file = Get-Item (Join-Path $scanDir $_) -ErrorAction SilentlyContinue
            -not $file -or $file.Length -ne $Wanted[$_]
        })
        for ($i = 0; $i -lt $missing.Count; $i += 24) {
            $last = [Math]::Min($i + 23, $missing.Count - 1)
            $patterns = $missing[$i..$last] | ForEach-Object { '--pattern'; $_ }
            gh release download "scans-$Region" --repo $DataRepo --dir $scanDir --clobber @patterns
            Assert-ExitCode 'Downloading scans'
        }
        $script:downloaded += $missing.Count
    }
    # Deletes the local scans that the daily aggregates do not need.
    $script:removed = 0
    function Remove-Scans {
        foreach ($file in Get-ChildItem $scanDir -Filter "scan-$Region-*.json.gz") {
            if (-not $needed.ContainsKey($file.Name)) {
                Remove-Item $file.FullName
                $script:removed++
            }
        }
    }

    # A day at a time, so that the first run does not hold the scans of every
    # day on disk at once. Without --force only the hourly prices are written:
    # the day has its daily aggregate.
    foreach ($day in ($hourlyOnly.Keys | Sort-Object)) {
        Write-Host "Hourly prices of ${day}: downloading $($hourlyOnly[$day].Count) scans"
        Get-Scans $hourlyOnly[$day]
        node collector/aggregate.mjs --region $Region --scans $scanDir --data data --hourly-days $keptHourly --include-today
        Assert-ExitCode 'aggregate.mjs'
        Remove-Scans
    }

    Get-Scans $needed
    Remove-Scans
    Write-Host "Scans: $($needed.Count) kept for the daily aggregates, $downloaded downloaded, $removed deleted"

    # --force rebuilds every day that has local scans, so a day aggregated
    # while incomplete is replaced, with its hourly prices.
    node collector/aggregate.mjs --region $Region --scans $scanDir --data data --force --include-today --hourly-days $keptHourly
    Assert-ExitCode 'aggregate.mjs'

    # 4. The website's item list and recipes. Not fatal: the addon also finds
    # items by id, and shows no crafting without recipes.
    $namesFile = Join-Path $root "out\items-$Region.json"
    $recipesFile = Join-Path $root 'out\crafting.json'
    New-Item -ItemType Directory -Force (Split-Path $namesFile) | Out-Null
    $site = Invoke-Quiet { gh api "repos/$Repo/pages" --jq .html_url }
    if ($LASTEXITCODE -eq 0 -and $site) {
        $downloads = @(
            @{ What = 'Item names'; Path = "data/$Region/items.json"; File = $namesFile },
            @{ What = 'Recipes'; Path = 'data/crafting.json'; File = $recipesFile })
        foreach ($download in $downloads) {
            try {
                Invoke-WebRequest "$($site.TrimEnd('/'))/$($download.Path)" -OutFile "$($download.File).part" -UseBasicParsing
                Move-Item "$($download.File).part" $download.File -Force
            } catch {
                Write-Warning "$($download.What) not downloaded: $($_.Exception.Message)"
            }
        }
    } else {
        Write-Warning "No website found for $Repo, so no item names and recipes were downloaded."
    }

    # 5. The data pack.
    $packArgs = @('--hourly-days', $HourlyDays, '--names', $namesFile, '--recipes', $recipesFile)
    if ($ScanHouses.Count -gt 0) { $packArgs += '--scan-houses', ($ScanHouses -join ',') }
    node collector/build-lua.mjs --region $Region --data data --include-today @packArgs
    Assert-ExitCode 'build-lua.mjs'
} finally {
    Pop-Location
}

Write-Host 'Done. In game: /reload (restart the client the first time, so it finds the new addons).'
