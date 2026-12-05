<#
.SYNOPSIS
Development setup: links the addon into a WoW AddOns folder and builds the
data pack of one region from the hourly scans, including the incomplete
current day and one value per scan for the last days.

.DESCRIPTION
1. Creates junctions <AddOnsPath>\AuctionLedger -> addon\AuctionLedger and
   <AddOnsPath>\AuctionLedger_Data_<REGION> -> addon\AuctionLedger_Data_<REGION>,
   so edits to the addon and new data take effect with /reload.
2. Takes the completed days from the public "data" branch (the aggregates the
   nightly release is built from), downloads the scans of today and of window
   days not published yet from the private data repository, and aggregates
   those.
3. Downloads the scans of the last -ScanDays days and reduces each to a
   snapshot in snapshots\<region> (collector\reduce-scans.mjs), from which
   the addon gets one value per scan. A scan is downloaded once: about 10 MB
   each for EU or US, 24 per day.
4. Downloads the item names of the website (its items.json), for the addon's
   search. Without a website, or when the download fails, the search has the
   names of the last download, or none.
5. Writes the data pack addon\AuctionLedger_Data_<REGION> (git-ignored):
   Data.lua and its TOC.

Run it again to pick up new scans, then /reload in game. Needs git, Node 22 or
later and gh with access to the data repository. Local scans are deleted once
they are reduced and their day is published, or they leave the 29-day window.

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
    # Days with one value per scan in the addon, at most 29. 0 leaves them out.
    [ValidateRange(0, 29)] [int] $ScanDays = 3,
    # House ids that get the values per scan, for a smaller Data.lua. Default: every house.
    [int[]] $ScanHouses = @(),
    # Only create the junction.
    [switch] $LinkOnly
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Assert-ExitCode([string] $What) {
    if ($LASTEXITCODE -ne 0) { throw "$What failed (exit code $LASTEXITCODE)." }
}

$root = Split-Path $PSScriptRoot -Parent
$pack = "AuctionLedger_Data_$($Region.ToUpper())"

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
Add-Junction 'AuctionLedger'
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
    $scanDir = Join-Path $root 'scans'
    $snapshotDir = Join-Path $root "snapshots\$Region"
    New-Item -ItemType Directory -Force $dailyDir, $scanDir, $snapshotDir | Out-Null

    # 2a. Completed days from the "data" branch. A local file with another
    # hash (built here from scans while its day was incomplete, or replaced by
    # a backfill) is downloaded again.
    $published = @{}
    git ls-remote --exit-code --heads origin data | Out-Null
    if ($LASTEXITCODE -eq 0) {
        $listing = gh api "repos/$Repo/contents/daily/${Region}?ref=data" --jq '.[] | [.name, .sha] | @tsv'
        if ($LASTEXITCODE -eq 0) {
            foreach ($line in $listing) {
                $name, $sha = $line -split "`t"
                if ($name -like '*.json.gz') { $published[$name] = $sha }
            }
        } else {
            Write-Host "The data branch has no days for region $Region."
        }
    } elseif ($LASTEXITCODE -ne 2) {
        throw "git ls-remote failed (exit code $LASTEXITCODE)."
    }
    $fetched = 0
    foreach ($name in $published.Keys) {
        $file = Join-Path $dailyDir $name
        if ((Test-Path $file) -and (git hash-object --no-filters -- $file) -eq $published[$name]) { continue }
        Invoke-WebRequest "https://raw.githubusercontent.com/$Repo/data/daily/$Region/$name" -OutFile $file -UseBasicParsing
        $fetched++
    }
    Write-Host "Published days: $($published.Count) on the data branch, $fetched downloaded"

    # 2b and 3. Scans of today and of window days that are not published
    # ($needed), and scans of the last $ScanDays days without a snapshot.
    $today = [DateTime]::UtcNow.ToString('yyyy-MM-dd')
    $oldest = [DateTime]::UtcNow.AddDays(-29).ToString('yyyy-MM-dd')
    $since = [DateTime]::UtcNow.AddDays(-$ScanDays).ToString('yyyyMMddTHHmmZ')
    $releaseId = gh api "repos/$DataRepo/releases/tags/scans-$Region" --jq .id
    if ($LASTEXITCODE -ne 0) { throw "No scans-$Region release in $DataRepo, or gh has no access to it." }
    $assets = gh api --paginate "repos/$DataRepo/releases/$releaseId/assets?per_page=100" --jq '.[] | [.name, .size] | @tsv'
    Assert-ExitCode 'Listing scans'

    $needed = @{}
    $wanted = @{}
    foreach ($line in $assets) {
        $name, $size = $line -split "`t"
        if ($name -notmatch "^scan-$Region-((\d{4})(\d{2})(\d{2})T\d{4}Z)\.json\.gz$") { continue }
        $stamp = $Matches[1]
        $day = "$($Matches[2])-$($Matches[3])-$($Matches[4])"
        if ($day -lt $oldest -or $day -gt $today) { continue }
        if (-not $published.ContainsKey("$day.json.gz")) {
            $needed[$name] = [long]$size
            $wanted[$name] = [long]$size
        }
        if ($ScanDays -gt 0 -and $stamp -ge $since -and -not (Test-Path (Join-Path $snapshotDir "$stamp.json.gz"))) {
            $wanted[$name] = [long]$size
        }
    }

    # Reduces the local scans without a snapshot, then deletes the scans that
    # the daily aggregates do not need.
    $script:removed = 0
    function Update-Snapshots {
        if ($ScanDays -gt 0) {
            node collector/reduce-scans.mjs --region $Region --scans $scanDir --out snapshots
            Assert-ExitCode 'reduce-scans.mjs'
        }
        foreach ($file in Get-ChildItem $scanDir -Filter "scan-$Region-*.json.gz") {
            if (-not $needed.ContainsKey($file.Name)) {
                Remove-Item $file.FullName
                $script:removed++
            }
        }
    }

    # A size mismatch is an interrupted download. In batches, so that the
    # first run does not hold every scan of $ScanDays days on disk at once.
    $missing = @($wanted.Keys | Sort-Object | Where-Object {
        $file = Get-Item (Join-Path $scanDir $_) -ErrorAction SilentlyContinue
        -not $file -or $file.Length -ne $wanted[$_]
    })
    for ($i = 0; $i -lt $missing.Count; $i += 24) {
        $last = [Math]::Min($i + 23, $missing.Count - 1)
        Write-Host "Downloading scans $($i + 1) to $($last + 1) of $($missing.Count)"
        $patterns = $missing[$i..$last] | ForEach-Object { '--pattern'; $_ }
        gh release download "scans-$Region" --repo $DataRepo --dir $scanDir --clobber @patterns
        Assert-ExitCode 'Downloading scans'
        Update-Snapshots
    }
    Update-Snapshots
    Write-Host "Scans: $($needed.Count) kept for the daily aggregates, $($missing.Count) downloaded, $removed deleted"

    # 2c and 5. --force rebuilds every day that has local scans, so a day
    # aggregated while incomplete is replaced.
    node collector/aggregate.mjs --region $Region --scans $scanDir --data data --force --include-today
    Assert-ExitCode 'aggregate.mjs'
    # 4. The website's item list. Not fatal: the addon also finds items by id.
    $namesFile = Join-Path $root "out\items-$Region.json"
    New-Item -ItemType Directory -Force (Split-Path $namesFile) | Out-Null
    $site = gh api "repos/$Repo/pages" --jq .html_url
    if ($LASTEXITCODE -eq 0 -and $site) {
        try {
            Invoke-WebRequest "$($site.TrimEnd('/'))/data/$Region/items.json" -OutFile "$namesFile.part" -UseBasicParsing
            Move-Item "$namesFile.part" $namesFile -Force
        } catch {
            Write-Warning "Item names not downloaded: $($_.Exception.Message)"
        }
    } else {
        Write-Warning "No website found for $Repo, so no item names were downloaded."
    }

    $scanArgs = @('--scan-days', $ScanDays, '--snapshots', 'snapshots', '--names', $namesFile)
    if ($ScanHouses.Count -gt 0) { $scanArgs += '--scan-houses', ($ScanHouses -join ',') }
    node collector/build-lua.mjs --region $Region --data data --include-today @scanArgs
    Assert-ExitCode 'build-lua.mjs'
} finally {
    Pop-Location
}

Write-Host 'Done. In game: /reload (restart the client the first time, so it finds the new addon).'
