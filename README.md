# Auction Ledger

Auction house price history for World of Warcraft: Forever. GitHub Actions collects prices in all four API regions (EU, US, KR, TW) from the Battle.net Game Data API every hour, whether or not anyone is playing. A daily release ships the last 29 days to an in-game addon, and a GitHub Pages website shows the same window for every region.

Data source: Blizzard Entertainment. This project is not affiliated with or endorsed by Blizzard Entertainment. See [PRIVACY.md](PRIVACY.md) for what is collected and how long it is kept.

## How it works

| Step | Where | Schedule |
|---|---|---|
| Fetch every auction house, one parallel job per region, upload the full scan to the region's `scans-<region>` release in the private data repository, delete scans older than 29 days | `.github/workflows/collect.yml` | every hour at :52 UTC, started by the external trigger |
| Per region, reduce each scan to `[min, median, quantity]` per item, aggregate completed UTC days, delete days outside the window, replace the `data` branch with one commit | `.github/workflows/publish.yml` | daily at 00:47 UTC |
| Generate `Data.lua` for `ADDON_REGION` (default EU) with daily series and price statistics, zip the addon, publish today's release, delete all older releases | same workflow | daily |
| Fetch item names and icons, build the website for every region, deploy it to GitHub Pages | same workflow | daily |
| Run the collector unit tests | `.github/workflows/test.yml` | on push and pull request |

Prices are in copper per unit. The daily value per item is the median of the scan medians, and the median within a scan is weighted by quantity.

## Scans and backfill

Each collection run stores one full scan per region as an asset of the `scans-<region>` pre-release in a private repository (`auction-ledger-data`). The scans are for internal processing and development only and are not published: every listing with auction id, item id, bonus lists and modifiers, buyout, bid, quantity and time left (format in `collector/lib/scan.mjs`). On 4 Dec 2026 an EU scan was 12 MB gzipped, a US scan 9 MB and a KR or TW scan under 1 MB; at that size all regions together come to about 15 GB for 29 days. Release assets have no total size limit; Actions artifacts would count against a 500 MB quota on the free plan. A release holds at most 1000 assets, so each region has its own (about 700 scans each), which is also why collection is not more frequent than hourly.

The API replaces the data of a house once an hour, at a minute that differs per region and moves over time. On 4 Dec 2026 it was :17 to :24 in EU, :04 or :26 in US, :40 to :44 in KR and :40 to :47 in TW. A run close to such a minute sees some houses before and some after their update, and misses a version when the minute shifts across it, so the collection minute (:52) is away from all of them. The log of a collect run tells the age of each house's data: move the minute in `tools/trigger/crontab` if an age comes near 0 or 60 minutes.

After a change to how scans are reduced or aggregated, run "Publish daily data and addon release" manually with **backfill** checked. It rebuilds every daily aggregate, in every region, that still has scans. The oldest window day can miss its first scans, since scans are deleted 29 days after collection.

## Price statistics

The daily aggregates hold, per house and item, `[minUnit, medianOfMedians, meanQuantity, samples, medianOfMins]`. `medianOfMins` is the typical lowest listing of the day, comparable with the lowest buyout of a live scan.

`collector/build-lua.mjs` adds a `stats` table to each house in `Data.lua` for items listed on at least 3 days of the window. Each entry is a comma-separated string, with field names in `AuctionLedger_Data.statFields`:

| Field | Meaning |
|---|---|
| `days` | days with listings |
| `quantity` | median of the daily mean quantity |
| `median.*` | statistics of the daily median series |
| `low.*` | statistics of the daily typical lowest listing series |

Statistics per series (`collector/lib/window-stats.mjs`):

| Field | Meaning | Used for |
|---|---|---|
| `median`, `mad` | median, median absolute deviation (unscaled) | % from baseline, robust z-score `(now - median) / (1.4826 * mad)` |
| `p10`, `p25`, `p75`, `p90` | quantiles with linear interpolation | percentile rank |
| `mean`, `std` | population mean and standard deviation | Bollinger band |
| `slope`, `trend`, `resMad` | Theil-Sen slope in copper per day, fitted value for today, median absolute residual | trend-adjusted deviation |

To drop a statistic, remove it from `SERIES_FIELDS`. The addon looks fields up by name, so the remaining ones keep working.

Forever lists auction houses under rulesets instead of connected realms (`dynamic-forever-{region}`, `/data/wow/ruleset/{id}/auctions/{houseId}` plus `/commodities`). This comes from community testing, not Blizzard documentation.

## Website

`collector/build-site.mjs` copies `site/` (plain HTML, CSS and JavaScript, no build step) and writes JSON for every region with data in the window. The page lists the items of one auction house with the latest daily median, the 29-day median and the typical lowest listing, and filters them by name, item id, quality and type. Selecting an item shows its daily chart, a verdict (robust z-score and percentile rank of the latest day, as in `docs/ideas.md`), the trend, and its prices in the other houses. The URL hash holds the selection (`#eu/113/2589`), so links can be shared.

| File | Content |
|---|---|
| `data/regions.json` | regions, icon URL base, build time |
| `data/<region>/meta.json` | window days, houses, item classes |
| `data/<region>/items.json` | name, local name (KR, TW), quality, type and icon per listed item |
| `data/<region>/houses/<key>.json` | one summary row per item listed in that house, for the item list |
| `data/<region>/series/<n>.json` | daily series of every house for item ids with `id % 256 = n`, loaded when an item is opened |

All four regions come to about 120 MB in about 1,100 files (29 MB gzipped).

Item names come from the item search endpoint (`collector/lib/catalog.mjs`). `static-forever` lacks most original items, so `static-classic1x` (Classic Era) fills the gaps. About 4% of listed items, mostly ids above 250000, are in neither and are shown by id. The catalog takes about 50 requests and is fetched again on every run, so names are never stored. Icons load from Blizzard's render server.

## Data retention

The [Blizzard Developer API Terms of Use](https://www.blizzard.com/en-us/legal/a2989b50-5f16-43b1-abec-2ae17cc09dd6/blizzard-developer-api-terms-of-use), section 2(t), limit retention of API data to 30 days. This project keeps the 29 complete UTC days before today (`collector/lib/retention.mjs`):

- Daily aggregates older than the window are deleted, and the `data` branch is rewritten as a single commit, so its history holds no older days.
- Only the release published today is kept.
- The addon hides any day older than 30 days by the player's clock, so an outdated install stops showing expired data.
- Full scans are deleted from every `scans-<region>` release 29 days after collection, by both workflows, including regions that are no longer collected.
- Each daily run replaces the whole website. Deploy artifacts expire after one day. The page hides any day older than 30 days by the viewer's clock, as the addon does, so the site shows no expired days if the daily run stops.

## Setup

1. Create an API client at <https://develop.battle.net/access/clients> and copy the client ID and secret.
2. Copy `.env.example` to `.env` and fill in the two values.
3. Run `npm run probe` (Node 22 or later) and check the output against the items under "To verify".
4. Push the repository to GitHub and add the repository secrets `BNET_CLIENT_ID` and `BNET_CLIENT_SECRET`.
5. Create a private repository `<owner>/auction-ledger-data` with at least one commit. Create a fine-grained personal access token with access to that repository only and the repository permission Contents: Read and write. Add it to this repository as the secret `DATA_REPO_TOKEN`. The token expires; renew it before then, or collection stops.
6. Optional repository variables: `DATA_REPO` (default `<owner>/auction-ledger-data`), `REGIONS`, a JSON array of regions to collect and aggregate (default `["eu","us","kr","tw"]`), and `ADDON_REGION`, the region packaged in the addon release (default `eu`).
7. Under Settings > Pages, set Source to "GitHub Actions". The publish workflow deploys the website to `https://<owner>.github.io/<repository>/`. It uses the existing `BNET_CLIENT_ID` and `BNET_CLIENT_SECRET` secrets for item names, and needs no other token.
8. Run "Collect auction scan" manually once to confirm it works. The first release and the first website data appear the day after the first full UTC day of collection.

## External trigger

GitHub's `schedule` event is not reliable enough for the collection. In November 2026 scheduled runs of this repository started 6 to 10 hours late, and a late workflow gets its next run queued only at the first slot after the previous one started, so a two-hour cron ran two or three times a day. Runs started through the API start at once. A cron job on an always-on machine therefore starts both workflows. The collect workflow has no `schedule` of its own; the publish workflow keeps its daily one as a fallback. Extra runs do no harm: runs of a workflow queue behind each other, and a scan with unchanged API data is skipped during aggregation.

Setup on a Linux machine with `curl`, cron and its time zone set to UTC:

1. Create a fine-grained personal access token at <https://github.com/settings/personal-access-tokens/new>: repository access "Only select repositories" with this repository, repository permission "Actions: Read and write", nothing else. The token expires; when it does, collection stops until it is renewed.
2. Copy `tools/trigger/` to `~/auction-ledger-trigger/` on the machine and make the two scripts executable.
3. Run `~/auction-ledger-trigger/set-token.sh` in an interactive terminal and paste the token. It stores the token in `~/.config/auction-ledger/auth-header`, readable by that user only, and starts one collect run as a test.
4. Add the lines of `tools/trigger/crontab` to the user's crontab.

`~/.config/auction-ledger/dispatch.log` has one line per call. To renew the token, run `set-token.sh` again.

## Installing the addon

Download the zip from the latest release and extract it into `<WoW folder>\_forever_\Interface\AddOns`, or run:

```powershell
.\tools\update-addon.ps1 -AddOnsPath "<WoW folder>\_forever_\Interface\AddOns"
```

The script and release downloads need the repository to be public, or friends need read access and a token.

In game:

- Item tooltips show the latest daily median and the 7-day and 29-day averages, under a line that names the auction house the prices are from, for example "Auction Ledger (Horde: Normal)".
- The auction house window has a Ledger tab with the trade log (see "Trade log") and the settings. `/ledger trades` and `/ledger settings` open the same in a window of its own, also away from an auctioneer.
- The auction house window shows the price history of the item in focus: its latest median, its averages and a line chart of its prices, with the highest and the lowest price at the axis and the date and price of each point on mouseover. It appears when the item's row is clicked or the item is put in the sell slot, without waiting for the server. Where it is shown depends on the view:
  - With a commodity's auctions open, it is in the free space below the Buy button.
  - With the auctions of an item that is not a commodity open, that view has no free space, so it covers the category list at the left. Its close button brings the list back until another item is opened.
  - In the sell views, it is below the button that posts the auction, if there is room for a chart.
  - Elsewhere (the owned auctions, Auctionator's Shopping and Selling tabs, a sell view without room) it is in a frame docked to the right edge of the window. A setting puts it there always.
  - Auctionator's Cancelling tab is ignored, since its undercut scan searches every owned auction. `/ledger ah` turns the price history in the window on or off.
- `/ledger <item link or id>` opens the same price history in a window of its own, also away from an auctioneer.
- A key opens that window for the item under the mouse: an item in a bag, on the character, at a vendor, in a tooltip from a chat link, or anywhere else that shows an item tooltip. With no tooltip shown, it takes the item link last opened from the chat. Pressed again on the same item, it closes the window. The key has no default: set it in the settings of the addon or in the game's key binding options, under "Auction Ledger" (`Bindings.xml`).
- The addon uses the auction house of your character's ruleset and faction (see "Auction houses"). `/ledger house` lists the houses and tells your ruleset, `/ledger house <n>` selects another house for that ruleset and faction, and `/ledger house auto` returns to the detected one.
- Auctions priced near the vendor price are marked in Blizzard's auction house window (see "Vendor price marks"). `/ledger vendor` turns the marks on or off.

The settings turn the tooltip lines, the price history in the auction house window and the vendor price marks on or off, set the margin of the marks and the key for an item's price history, and select the auction house. They also show the dates of the price data and the attribution to Blizzard, which is in the price history window and in the output of `/ledger` as well.

The Ledger tab is added with the LibAHTab library when another addon has loaded it (Auctionator and TradeSkillMaster bundle it), so that the tabs of all addons line up. Without the library, `Ledger.lua` adds the tab by the same method.

### Trade log

`Trades.lua` records what each character buys and sells at the auction house. The Ledger tab and `/ledger trades` show the totals per item, per item category and overall, and a log of every trade with its time. A button switches between the current character and all characters.

- A trade is recorded when you collect its mail: "Auction won" for a purchase, "Auction successful" for a sale. Collecting by hand, with Open All or with another addon all count. Trades from before the addon was installed are recorded only if their mail is still in the inbox.
- A sale counts with its proceeds: the price less the auction house's cut. Net is proceeds minus purchases, so an item you bought and still hold shows as a loss until it sells.
- Not tracked: deposits (a sale returns its deposit; the deposit lost on an expired or cancelled auction is in no mail), and sales to a vendor.
- A sale's time is when its mail arrived, one hour after the sale.
- A sale's mail names the item but has no item id. The id comes from an earlier purchase or posting of the item with the addon installed, or from the client if it has loaded the item. Until then the sale is listed by name under the category "Unknown".
- The log is kept in the saved variables (`WTF\Account\<account>\SavedVariables\AuctionLedger.lua`) and is not removed by an addon update. It is the player's own game data, not Battle.net API data, so the 30-day limit does not apply to it.

### Vendor price marks

`VendorPrice.lua` marks auctions that cost about what a vendor pays for the item. If the price does not rise, the item can be sold to a vendor at little or no loss. A green row costs at most the vendor price, a yellow row up to 10% more. `/ledger vendor <percent>` changes the 10%.

- Marked lists: the browse results (by the item's lowest price), and the listings shown after opening an item, in Blizzard's Buy tab. Opening an item from Auctionator's Shopping tab shows the same listings. Auctionator's own lists are not marked.
- Auctions without a buyout are not marked.
- The vendor price is the client's. The ForeverForge addon reports that the Forever servers pay less than the client says for some items. When a vendor window is open, the addon reads what the vendor paid from the buyback list and uses that price from then on, for every character. So a mark on an item you have never sold to a vendor is a hint, not a guarantee: sell one to a vendor to confirm the price before buying many. Weapons and armour always use the client's price, since a damaged one sells for less.

## Development setup

```powershell
.\tools\dev-sync.ps1
```

The script links `addon\AuctionLedger` into the AddOns folder with a junction, so an edit to the addon takes effect with `/reload`. It then builds `Data.lua` from the hourly scans instead of the nightly release: completed days come from the `data` branch, and today and any window day not published yet are aggregated locally from the scans in the private repository. The incomplete current day is added as a 30th day. Run the script again to pick up new scans.

The script also gives the addon one value per scan for the last 3 days, which the nightly release does not have:

- Each scan of those days is downloaded once (about 10 MB for EU or US, 24 per day) and reduced to a snapshot in `snapshots/<region>` (`collector/reduce-scans.mjs`): minimum, median and quantity per house and item. A scan that repeats the API data of an earlier one is left out.
- `Data.lua` gets `scanTimes` and, per house, a `scans` table with the scan medians per item (`build-lua.mjs --scan-days`). The groups of houses have daily values only.
- In game, the tooltip and the price history start with the price in the latest scan, and the charts draw one point per scan. A button at each chart switches between "Per scan" and "Per day". Scan times are shown in local time. `/ledger` reports the number of scans.
- `-ScanDays <n>` changes the 3 days (at most 29; 0 leaves the scans out). `-ScanHouses 111,114,117` writes the scan values for those houses only. The scan values are the largest part of the file: about 0.34 MB per scan with all houses in EU, so 3 days add about 24 MB, and three houses about a third of that.

It needs git, Node 22 or later and `gh` with access to the private repository. `-AddOnsPath` and `-Region` override the defaults (the standard install folder, `eu`). Local scans in `scans/` are deleted once they are reduced and their day is published, or they leave the 29-day window. Snapshots are deleted after 29 days, when the script next runs. `Data.lua` is generated and git-ignored; without it the addon loads and reports that it has no price data.

## Auction houses

Forever has no realms. All characters of one ruleset and faction in a region share an auction house, and Blackwater is the neutral house. Every region lists the same 15 house ids, three per ruleset. House names do not include the ruleset, and every ruleset in the API lists all 15 houses, so the API does not say which house a ruleset uses. Item auctions per house on 2026-11-27 (Alliance / Horde / Blackwater):

| Ruleset | Houses | EU | US | KR | TW |
|---|---|---|---|---|---|
| PvP | 110, 113, 116 | 138k / 138k / 15k | 122k / 139k / 11k | 34k / 35k / 3k | 13k / 14k / 1k |
| Normal | 111, 114, 117 | 143k / 126k / 19k | 128k / 134k / 14k | 7k / 3k / 0 | 7k / 6k / 0 |
| Hardcore (not opened) | 112, 115, 118 | empty | empty | empty | empty |
| RP | 119, 120, 121 | 21k / 12k / 0.5k | 30k / 21k / 1k | empty | empty |
| RP-PvP | 123, 124, 125 | 16k / 15k / 0.8k | 28k / 31k / 1k | empty | empty |

The ruleset of each house is from a [post in Blizzard's API forum](https://us.forums.blizzard.com/en/blizzard/t/wow-forever-auction-api-what-do-the-5-sets-of-auction-house/60822) by a community member, not from Blizzard. It fits the data: KR and TW have only the PvP and Normal rulesets, and only those houses have auctions there. One house is confirmed: of 25,513 lowest prices in an in-game scan of the EU Normal Horde house on 2026-11-27, 55% were the buyout of an auction of that item in house 114 nine hours later, against 10% or less in every other house.

The addon reads the character's ruleset with `C_GameRules.IsGameRuleActive` (`Enum.GameRule.PvPRuleset`, `RPRuleset`, `HardcoreRuleset`), as Auctionator does, and uses the house of that ruleset and faction. It does not switch to the Blackwater house at a neutral auctioneer; select that with `/ledger house`.

Stackable goods are commodities with a `unit_price`. Item auctions are single items: none of 644,495 EU item auctions had a quantity above 1.

## To verify

- **The addon in game.** The interface number (`16001`, client 1.60.1) and the AddOns folder (`_forever_`) match an installed client. The addon logic has run against generated data outside the game, but the tooltip lines and the chart window have not been checked in the client.
- **Trade log, vendor price marks, Ledger tab and house detection in game.** They have run against stubs of the game's functions outside the game, not in the client. To check: a purchase and a sale appear in the trade log after their mail is collected, with the right quantity and amount; collecting many mails with Open All records each once; the green and yellow rows are visible in the browse results and in both listing views; the Ledger tab sits beside the other tabs, its buttons are clear of the window's portrait and its settings work; `/ledger` reports the house of the character's ruleset.
- **Price history in the auction house window, and its key, in game.** They have run against stubs of the game's functions, not in the client. The view over the category list has been seen in the client; the line chart and the place below the Buy button have not. To check: the chart sits below the Buy button of a commodity and covers the category list for other items, and leaves when the search results return; its line and axis texts are drawn; it fits below the post button in the sell views, or else docks beside the window; the "Set key" button in the settings takes a key, the key is listed under "Auction Ledger" in the game's key binding options, and it opens the window for an item in a bag and for a chat link.
- **Random suffixes.** Prices are keyed by item id only, so "of the Bear" and "of the Eagle" variants share one price. The scans keep each auction's bonus lists, so suffix prices can be added with a backfill.

## Local commands

```sh
npm run probe                                    # inspect the live API
npm run collect -- --region eu --out out         # one full scan to out/
npm run aggregate -- --scans out --data data     # aggregate completed days
npm run build-lua -- --data data                 # write addon/AuctionLedger/Data.lua
npm run fetch-catalog                            # item names and icons to out/catalog.json.gz
npm run build-site -- --data data                # write the website to _site/
npm test                                         # unit tests
```

## Limits

- Collection depends on the external trigger: GitHub delays scheduled runs by hours and skips slots (see "External trigger"), so the collect workflow has no schedule. While the trigger machine is down or its token has expired, no scans are collected, and the release arrives hours late. A skipped publish run is caught up by the next one, since scans are kept for 29 days.
- GitHub disables scheduled workflows in public repositories after 60 days without activity. The daily pushes to `data` should prevent this, but check the Actions tab if releases stop.
