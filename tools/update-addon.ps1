<#
.SYNOPSIS
Installs Auction Ledger and the data pack of one region from the latest
release into a WoW AddOns folder.

.DESCRIPTION
The latest release has the addon (AuctionLedger-<version>.zip, with the
folders AuctionLedger and AuctionLedger_Cache) and one data pack per region
(AuctionLedger_Data_<REGION>-<date>.zip). This installs the addon and the data
pack of -Region, replacing the installed copies. Saved settings, the trade log
and kept hourly prices stay: they are in the game's saved variables. Run it
daily for the newest prices.

.EXAMPLE
.\update-addon.ps1 -AddOnsPath "C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns" -Region eu
#>
param(
    [Parameter(Mandatory)] [string] $AddOnsPath,
    [ValidateSet('eu', 'us', 'kr', 'tw')] [string] $Region = 'eu',
    [string] $Repo = 'flisnes/wow-auction-ledger'
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

if (-not (Test-Path $AddOnsPath)) { throw "AddOns folder not found: $AddOnsPath" }

$release = Invoke-RestMethod "https://api.github.com/repos/$Repo/releases/latest" `
    -Headers @{ 'User-Agent' = 'auction-ledger-updater' }
$pack = "AuctionLedger_Data_$($Region.ToUpper())"
$wanted = @(
    @{ Folders = 'AuctionLedger', 'AuctionLedger_Cache'; Pattern = 'AuctionLedger-*.zip' },
    @{ Folders = @($pack); Pattern = "$pack-*.zip" }
)

# A development setup (tools\dev-sync.ps1) has links to a checkout in place of
# these folders. Removing such a link with its content would empty the checkout.
foreach ($folder in $wanted.Folders) {
    $existing = Get-Item (Join-Path $AddOnsPath $folder) -ErrorAction SilentlyContinue
    if ($existing -and $existing.LinkType) {
        throw "$($existing.FullName) is a link to $($existing.Target), not an installed copy. Remove the link first."
    }
}

foreach ($item in $wanted) {
    $asset = $release.assets | Where-Object { $_.name -like $item.Pattern } | Select-Object -First 1
    if (-not $asset) { throw "Release $($release.tag_name) has no $($item.Pattern)." }
    $zip = Join-Path $env:TEMP $asset.name
    Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing
    foreach ($folder in $item.Folders) {
        $target = Join-Path $AddOnsPath $folder
        if (Test-Path $target) { Remove-Item $target -Recurse -Force }
    }
    Expand-Archive $zip -DestinationPath $AddOnsPath
    Remove-Item $zip
    Write-Host "Installed $($asset.name) into $AddOnsPath"
}
