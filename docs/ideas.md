# Ideas and design notes

Future work and design notes. Numbers come from the EU scans taken 2026-11-27.

## 1. Price verdict: how cheap or expensive is an item now

Goal: compare the current price (tooltip, or the item open in the AH window) with the 29-day history and tell the player how unusual it is.

### Polynomial fit: not worth it

- Daily medians are noisy (resets, one large cheap listing, price wars). Degree 2 to 4 only captures the trend. Degree 8 or more fits noise and swings at the window edges, where "today" is.
- Nothing above degree 2 or 3 is defensible for 29 points, and that is no better than a moving average plus a trend line.
- Size: about 30 bytes per item for 4 coefficients against about 150 bytes for the full series. Point 2 below makes the size question moot.

### Metrics to use instead

| Metric | Output | Per-item data |
|---|---|---|
| % from baseline | "23% below the 29-day median" | median |
| Robust z-score: (now - median) / (1.4826 * MAD) | separates a bargain from normal noise; resistant to spikes | median, MAD |
| Percentile rank | "cheaper than 90% of the last 29 days" | series or a few quantiles |
| Trend-adjusted deviation | compares with where the price is heading | slope, intercept, residual spread (degree 1 fit) |
| Bollinger band | moving average +/- k standard deviations | mean, std |

Preferred pair: robust z-score and percentile rank.

### Status

The data side is implemented: every metric above is computed for the daily median and the daily typical lowest listing, and shipped in `Data.lua` (format in `collector/build-lua.mjs`). The addon reads the statistics by name (`ns.prices.stats`), and the Touchstone window shows the percent from the usual lowest listing and the rank among the days. Statistics are shown only while the whole window is within 30 days by the player's clock (`DATA.days[1] >= cutoffDay()`): unlike the series, they cannot drop the expired days. Remaining:

- A verdict in the tooltip.
- The robust z-score. Handle `mad` or `resMad` equal to 0 (stable prices): use a floor such as 1% of the median.
- Size: the statistics add about 9 MB unpacked to roughly 11 MB of series (29 days, all houses). Drop the fields that turn out not to be useful.

### Pitfalls

- Compare like with like. A live scan gives the lowest buyout, which is below the historical median. Compare it with the `low.*` statistics (the median of the scan minimums per day), or compute the quantity-weighted median of the live listings.
- Thin markets. Ship quantity or the number of days with listings, and show no verdict when data is too sparse.

### Reading the player's AH search

Implemented 2026-12-06 for the cheapest auction (`addon/Touchstone/Live.lua`): it is read from the results of every item search, and the Touchstone window sends a search of its own for the item it shows (`SendSellSearchQuery` for weapons and armour, so that all variants are covered, `SendSearchQuery` for the rest, with an item key written out without an item level; if no results are announced it looks for them anyway and then tries the other search). `/touchstone live` prints what was sent and what came back. The window's pill says "Connected" and the chart ends with the price now; readings are kept in `db.seen` until the data has a newer scan. The house of a reading comes from `UnitFactionGroup("npc")`. To check in game: that faction auctioneers report their faction and neutral ones none, and that the window's own search gets an answer (the first version, which used `MakeItemKey` and `GetItemCommodityStatus`, got none in game on 2026-12-06). A search sent while the auction house window shows another item leaves that view intact (checked in game). Not built yet from the UI plan: "Cheapest now" in the tiles and the verdict, the readout inside the auction house window, and the auctioneer's house for the tooltips.

Earlier notes: feasible (Auctionator does it). Unknown: which AH API the Forever client exposes. The web API splits items and commodities like retail, so the client probably uses `C_AuctionHouse` with `COMMODITY_SEARCH_RESULTS_UPDATED` and `ITEM_SEARCH_RESULTS_UPDATED`. Classic Era uses `QueryAuctionItems` and `GetAuctionItemInfo`. Check in game with `/dump C_AuctionHouse`.

### Feasibility

| Idea | Verdict |
|---|---|
| Polynomial compression | possible, not worth it |
| Median, MAD and slope per item | easy |
| Tooltip verdict | easy |
| Verdict on the item open in the AH window | feasible after the API check |
| Price prediction | not feasible with 29 noisy days |

## 2. Load only the character's auction houses

A Horde character on the Normal ruleset needs only that ruleset's Horde and Blackwater houses.

- Split the data into one load-on-demand addon per house (`## LoadOnDemand: 1`). The main addon calls `C_AddOns.LoadAddOn` (or `LoadAddOn`) for the two houses it needs at login.
- Size: about 7,000 + 4,000 items, roughly 2 MB for 29 days, instead of about 11 MB for all houses.
- The house is known at login: the addon reads the ruleset with `C_GameRules.IsGameRuleActive` and has a table of house ids per ruleset (`RULESET_HOUSES` in `Touchstone.lua`; sources in the README, "Auction houses"). `/touchstone house` overrides it.
- Open: the Blackwater house is used at neutral auctioneers. Load it when the auction house opens there, or always.

## 3. Detailed hourly data for development

Held back from the first release: the hourly prices in the data pack, the setting that keeps them for a month and the folder `Touchstone_Cache` are on the branch `held-back-features`. The release line aggregates the hourly prices and leaves them out of the packs.

Implemented: full scans for all four regions are kept for 29 days as release assets in the private repository `auction-ledger-data` (see "Scans and backfill" in the README). About 12 MB per EU scan and 9 MB per US scan, one per hour since 4 Dec 2026 (every two hours before), about 15 GB in total for 29 days. The workflows write there with a fine-grained token (secret `DATA_REPO_TOKEN`), which expires and must be renewed.
- Use: time-of-day patterns, how quickly cheap listings sell (auction ids are kept), whether the addon would gain from more than one value per day, and random-suffix prices (bonus lists are kept).
- Hourly prices (implemented 2026-12-06): `aggregate.mjs` writes `hourly/<region>/<day>.json.gz` on the `data` branch for the last 7 days, with the median of each scan per house and item (`collector/lib/hourly.mjs`), and `build-lua.mjs` puts them into the data pack, one part per day. The Touchstone window's chart has "Hourly" next to the daily choices. For EU, 7 days are about 56 MB of `Data.lua` (9 MB zipped) on top of the daily data; the addon frees the hourly prices of the other rulesets' houses after login.
- Kept hourly prices (implemented 2026-12-06): with the setting "Keep the hourly prices for a month" the addon copies the hourly prices of the houses in use from each new pack into the saved variables of `Touchstone_Cache` and keeps them for 30 days, about 0.95 MB a day for a house. Design in `Touchstone.lua`, "Keeping hourly prices". Not measured yet: how much slower login, logout and `/reload` get in the game.
- Website (implemented 2026-12-20): the hourly files also hold the lowest listing and the quantity of each scan, and the time of the scan's data. `site.yml` builds and deploys the website after every collection run that stored a scan: the readings of the current day come from `collector/hourly-live.mjs`, which adds each new scan to a file kept in the release `site` of the data repository. The item chart has one point per scan for the last 7 days and today, and the price list shows the newest scan. The site is about 580 MB with these (estimate from EU; GitHub Pages allows 1 GB); if it grows, the quantity per scan is the first thing to drop.
- Still open: loading only the houses of the character's ruleset (section 2), which matters more now that the pack is larger. An item first listed today is not in the website's list until the daily run has its day.

## 4. Sales, peak hours and saturation from the scans

Goal: tell the player how much of an item sells in a day, at what time of day, and how long the listed stock lasts.

Method: follow each auction id from scan to scan.

- A commodity auction that stays with a lower quantity has sold the difference.
- An auction that is gone while it was last seen as `LONG` or `VERY_LONG` (2 hours or more left) was sold or cancelled.
- An auction that is gone after `SHORT` or `MEDIUM` may have expired or sold, unless it is known when it was posted: an auction that is new in a scan was posted after the scan before, and the time left of a new auction tells its duration, so it cannot expire before that scan's time plus the duration. This counts the 2-hour auctions that are gone at the next scan and sales in the last two hours of the others (`collector/lib/sales.mjs`; on the EU scans of December 2026 it raised the units counted by about 45%).
- Only a state of the live auctions (id, item, price, quantity, last `time_left`) has to be carried from one scan to the next, not the scans.

Measured on the EU scans of 2026-11-30 to 2026-12-02 (37 scans, 540 scan pairs over 12 houses):

- Auctions last 2, 8 or 24 hours. Auctions first seen as `MEDIUM` are seen once, as `LONG` 4 times, as `VERY_LONG` 12 or 13 times; 23%, 62% and 15% of the auctions seen. `VERY_LONG` turns `LONG` at 12 hours left, as in retail.
- A 2-hour auction is seen once at most, so by its time left alone its fate is never known.
- Of the 8-hour commodity auctions, 54% were gone with time left, and 73% of the 24-hour ones. For item auctions 33% and 54%.
- New auctions go fast: 42% of the commodity units first seen are gone by the next scan, then 13%, 9% and 7% in the scans after. At a constant rate about 23% of what is posted would sell before any scan sees it; the rate falls with age, so the real share is higher.
- Cancels: 15% of the commodity units gone with time left had a cheaper auction of the same item left untouched, so they were not bought (commodities sell cheapest first). That is a lower bound. Matching a gone auction to a new one of the same item and quantity does not work: 75% match, against 74% of the auctions that stayed.
- The API data changes every hour: the 30 times two scans were an hour apart, the data differed. Hourly scans halve what is missed and see a 2-hour auction twice. The scans are hourly since 4 Dec 2026; the numbers here are from two-hourly scans.
- Normal Horde house (114): Linen Cloth had about 60,000 units a day gone with time left against 22,800 listed, so the stock lasts about 10 hours. Over all items the rate goes from 100,000 units an hour in the scan of about 04 UTC to 283,000 in the scan of about 22 UTC. 4,480 of the 7,535 items had 10 units a day or more.

Status: the tracking is in the collector (`collector/lib/sales.mjs`, run by `aggregate.mjs`) with one refinement: a loss priced above an identical auction that stayed in both scans counts as a cancel, for item auctions too (identical: same item, bonus lists and modifiers). The daily aggregates hold the units sold and the median sale price per item and house, and the website shows them with the trends and signals of `collector/lib/market.mjs`. On 2026-12-04, hourly scans counted about 25% more units than every second of the same scans.

The addon has the daily lowest listing, units sold and sale price series and the market metrics in `Data.lua`, and the Touchstone window shows them: the units sold as bars in a panel of their own under the prices, not on a second axis.

Still to build: a 24-slot profile of the day, and in the addon one tooltip line ("Sells ~60,000/day, 10 hours of stock"). The stock turns over in hours here, so "hours of stock" reads better than days.

## 5. The account's ledger and stock

Held back from the first release: the code is on the branch `held-back-features`, not in the release line.

Implemented 2026-12-06 (`Account.lua`, `Stock.lua`, `Trades.lua`): the characters of one region and ruleset count as one, mail between them is logged as sent, sales to vendors are recorded, and the view "Stock" values what the characters hold against what was paid. Not checked in game yet; `/touchstone stock info` tells which containers were read. To check there: the container numbers of the bank, whether the bank and the mailbox are read on opening, whether `QueryOwnedAuctions` sent at the auctioneer gets an answer without disturbing the price reading of `Live.lua`, and vendor sales with an addon that sells and repairs in the same moment.

Open:

- A price per variant. The scans keep the bonus lists, but the aggregates and the data pack have one price per item id, so twink gear with a good suffix is valued like the rest of its item. Needs a key per variant in the collector and a way to read the variant of an item in the bags.
- The value over time. The price data may not be shown past 30 days, so a chart of the stock's value can only go back that far unless it is built from prices the client read at the auctioneer.
- What crafting consumes and makes: a crafted item has no cost in the stock, and the materials bought for it stay in the purchase history. The recipes in the data pack would give the cost.
- Purchases from vendors (thread, vials) and trades in the trade window.
- Auctions that expired are counted among the auctions until the character visits an auctioneer again.

## 6. Buying and selling from the Touchstone window

Held back from the first release: the code is on the branch `held-back-features`, not in the release line.

Implemented 2026-12-10 (`Auctions.lua`, with the auctions given out by `Live.lua`): at an auctioneer every item in the Touchstone window has the views "Buy" and "Sell", and the list at the left can show the bags. Built from the game's own auction house code for this client (the `Camelot` and `Classic` parts of `Blizzard_AuctionHouseUI` in the public interface source) and its API documentation, and tested with a fake auction house only.

What the game allows decides the design:

- `PlaceBid`, `StartCommoditiesPurchase`, `PostItem`, `PostCommodity` and the two `ConfirmPost` functions are restricted: they work only from a click or a key press. So every purchase and every posting follows a click, and the addon cannot buy the next auction by itself after one was lost. `ConfirmCommoditiesPurchase` is not marked as restricted, so a quote that is no higher than the button said is confirmed at once.
- A commodity purchase is two steps: `StartCommoditiesPurchase` makes the auction house quote the price of the quantity (`COMMODITY_PRICE_UPDATED`), `ConfirmCommoditiesPurchase` buys at it (`COMMODITY_PURCHASE_SUCCEEDED` or `_FAILED`). An item is bought with `PlaceBid(auctionID, buyout)` (`AUCTION_HOUSE_PURCHASE_COMPLETED`, or `AUCTION_HOUSE_SHOW_ERROR`).
- After an item purchase fails, the auctions are read again. If the auction is gone, it was sold and the next is lined up; if it is still there, the purchase was refused and the game's error text is shown.
- The game's auction house window calls `C_AuctionHouse.CloseAuctionHouse()` when it is hidden, so the views work only while that window is open.

To check in game, with `/touchstone live` for what was sent and what came back:

- That a commodity quote arrives and is confirmed without a second click, and that the purchase arrives in the mailbox.
- That `AUCTION_HOUSE_PURCHASE_COMPLETED` and `AUCTION_HOUSE_AUCTION_CREATED` arrive; without them the views say after 6 seconds that the auction house did not answer.
- That `GetItemCommodityStatus` with an item location tells commodities from items, and that the names of the three durations (`AUCTION_DURATION_ONE` to `_THREE`) fit their buttons.
- Whether the auction house takes copper prices here (`SupportsCopperValues`); the undercut is one copper, or one silver without them.
- That a posting which needs confirmation (`AUCTION_HOUSE_POST_WARNING`) is confirmed by the view's button, and that the game's own question about it is closed.
- Item searches are sent with the sort order "Buyout" for weapons and armour, as the game's sell view does, and the rest of a long list of auctions is asked for (`RequestMoreItemSearchResults`).

Open:

- Bids: auctions without a buyout are not listed, and nothing is posted with a bid.
- Posting several identical items in one go (the game's multisell), and cancelling auctions that were undercut.
- Buying the materials of a recipe from its crafting view.
- A price per variant (section 5) would give the "Usual" and "Sells for" prices of a variant; now they are those of the item.

## 7. Automatic distribution through CurseForge or Wago

The first release has data packs for EU and US only. The packs for KR and TW are held back (branch `held-back-features`): the addon's item names and search are English. The website keeps all four regions.

Goal: players get the daily data through the CurseForge app or WowUp, with no script or git.

- Wowhead does not host or distribute addons. CurseForge and Wago Addons do, and both have upload APIs. A project can publish to both.
- Mechanism: after building the zip, the publish workflow uploads it with the CurseForge upload API (`POST https://wow.curseforge.com/api/projects/{id}/upload-file`, API token as a repository secret) or with the BigWigs packager action, which also supports Wago. The project is created once by hand.
- Precedent: as far as known, Oribos Exchange shipped price data through frequent CurseForge releases.

### To check or handle

1. Forever support: a guide reports a WoW Forever file for TSM on CurseForge. Confirm that the CurseForge app finds a Forever install and offers Forever files.
2. Approval delay: CurseForge reviews uploaded files. If review takes hours, the daily update arrives late.
3. Old versions stay downloadable, which conflicts with the 30-day rule (API terms 2(t)). The upload API probably cannot delete files. Mitigations: the addon already hides days older than 30 days by the player's clock; archive or delete old files on the site periodically.
4. Opt the project out of CurseForge author rewards. The API terms forbid using the Data for monetization (2(i)) and ads attached to the application (2(c)).
5. Size: a daily download of 2 to 3 MB per player (about 11 MB unpacked). Per-house loading (section 2) does not reduce the download, only what the game loads.
6. Split into the addon and data packs. Done: `Touchstone` holds the code and no Blizzard data, and `Touchstone_Data_<REGION>` (EU, US, KR, TW) are load-on-demand addons with `Data.lua`, built daily by `collector/build-lua.mjs`. The addon loads the pack of the player's region (`GetCurrentRegionName`, else `GetCurrentRegion`) and checks the pack's `format` against `DATA_FORMAT_MIN`/`MAX`. The daily release has the addon zip (version from the newest `v*` tag) and one zip per region pack.

The GitHub release and `tools/update-addon.ps1` stay as a fallback.

### Deleting old files (checked 2026-12-05)

The 30-day rule needs old data packs deleted without manual work. Upload is scriptable on every site; deletion is not:

| Site | Scripted upload | Scripted delete |
|---|---|---|
| CurseForge | yes (`POST /api/projects/{id}/upload-file`) | none documented; third-party clients note there is no delete or archive endpoint |
| Wago Addons | yes (`POST /api/projects/{id}/version`) | none documented; versions are deleted by hand in the web UI |
| WoWInterface | yes (`/addons/update`) | none; removal by forum request |
| GitHub Releases | yes | yes (the publish workflow does it) |

Decided 2026-12-05: publish the data packs on the addon sites as well and leave older files there, as Oribos Exchange does (898 files on CurseForge back to January 2021, all with a download link), and delete older ones by hand now and then. A script that clicks through the CurseForge author console was ruled out: the console is behind a bot check, and Overwolf's terms forbid automated access and circumventing security mechanisms. Before that decision the plan was: the data packs stay on GitHub releases, and the addon, which holds no Blizzard data, can go to any site. Still open: how players of the CurseForge or Wago apps get the data packs (WowUp installs from a GitHub URL; a repository per region pack would give each its own "latest release"), and asking CurseForge and Wago support whether a delete API or an expiry policy exists.
