# Touchstone

Auction house price history for World of Warcraft: Forever, as an in-game addon and a website.

- **Addon:** prices in item tooltips, a Touchstone window with an item's market and price chart, price history in the auction house window, a log of your own auction trades, and marks on auctions priced near the vendor price.
- **Website:** <https://flisnes.github.io/touchstone/> lists every item with its daily prices, estimated sales, market trends, in-game tooltip and crafting cost, for all four regions (EU, US, KR, TW).

Prices are collected every hour from the Battle.net API and cover the last 29 days. The website shows each hour's prices; the data packs are published once a day. The addon gets its prices from a data pack: one for the EU region and one for US, published daily. KR and TW are on the website only for now.

Data source: Blizzard Entertainment. Touchstone is not affiliated with or endorsed by Blizzard Entertainment. Names, icons and tooltips of items that Blizzard's data does not have yet, and the tooltips of items it only has from Classic Era, are from [Wowhead](https://www.wowhead.com/forever). See [PRIVACY.md](PRIVACY.md) for what is collected and how long it is kept.

## Installing

With the CurseForge app, install [Touchstone](https://www.curseforge.com/wow/addons/touchstone) and the data pack of your region, [Touchstone Data (EU)](https://www.curseforge.com/wow/addons/touchstone-data-eu) or [Touchstone Data (US)](https://www.curseforge.com/wow/addons/touchstone-data-us).

To install by hand, the addon comes in two parts, both in the [latest release](https://github.com/flisnes/touchstone/releases/latest):

- `Touchstone-<version>.zip`: the addon itself, in the folder `Touchstone`. It changes only when the addon does.
- `Touchstone_Data_<region>-<date>.zip`: the prices of one region (`EU` or `US`). A new one comes out every day.

1. Download the addon and the data pack of your region.
2. Extract both into `<WoW folder>\_forever_\Interface\AddOns`, so that the folders `AddOns\Touchstone` and, for example, `AddOns\Touchstone_Data_EU` exist.
3. Restart the game, or type `/reload` if it is running.

The addon loads the data pack of the region you play in. Without it, the trade log and the vendor price marks still work, and the addon says which data pack to install.

To get fresh prices, replace the data pack with the newest one, and the addon when there is a new version. This PowerShell script from a copy of this repository installs the newest of both:

```powershell
.\tools\update-addon.ps1 -AddOnsPath "<WoW folder>\_forever_\Interface\AddOns" -Region eu
```

Your settings and your trade log are in the game's saved variables and survive updates. The addon hides prices older than 30 days, so a data pack that is not updated gradually shows less data.

## Using the addon

- **Tooltips:** every item tooltip shows the latest daily median and the 7-day and 29-day averages, and names the auction house the prices are from.
- **Touchstone window:** `/touchstone` or the button at the minimap opens a window that works anywhere, with the tabs Item, Trades and Settings. The Item tab shows what an item usually costs, what it sells for, how many sell a day, where the market is going, and a chart of the lowest listing, the sale price and the units sold. To pick an item, type in the search box, shift-click the item while the window is open, or bind a key that opens the window for the item under the mouse (in the settings, or in the game's key bindings under "Touchstone"). The items you looked at are listed at the left, and Watch keeps one at the top of that list.
- **Crafting:** an item that recipes refer to gets a row of views above the chart. "Crafting" shows the recipe that makes the item: how it is learned (a trainer, or the pattern, plans or formula), the materials with the price of one and of all of them, the cost to craft, how that compares with the item's own price, and how many of the item sell a day. For a pattern, plans or formula the view is called "Teaches" and shows the recipe it teaches. "Used in" lists the recipes the item is a material of, with their profession, how many they need and the price of what they make; the mouse wheel scrolls the list. Every item in these views opens that item, a recipe in the list opens the item it makes on its crafting view, and "Back" returns the way you came. A recipe that makes no item, such as an enchantment, is shown in the item's place. Prices are those of the house shown, as on the website: what units sold for in the last 7 days, or the latest daily median for an item with no sales seen. Materials that vendors sell can cost less there.
- **Search:** the search box of the Touchstone window lists, as you type, the items that have every typed word in their English name, in any order and also as part of a word: `dyn sol` finds Solid Dynamite. An item id works too, and a shift-click on an item with the cursor in the box puts its name there. Click an item, or press Enter for the marked one; the arrow keys and the mouse wheel move through the list, and Esc clears the search.
- **Comparing houses:** the buttons Alliance, Horde and Blackwater in the Touchstone window show the item in another house of your ruleset. This does not change the tooltips.
- **Age of the prices:** the Touchstone window tells how old its newest prices are. The text turns amber when a newer data pack is out and red when the data is more than two days old.
- **At an auctioneer:** while the auction house is open, the Touchstone window says "Connected" in place of the age. It then asks the auction house for the auctions of each item you open in the window, and the chart ends with a green point "Now": the cheapest auction with a buyout price, over all variants of the item. The refresh button beside "Connected" reads the price again, and spins while it does. The same is read for every item you open in the auction house window itself. At an Alliance or Horde auctioneer the price counts for that faction's house of your ruleset, at any other auctioneer for the Blackwater house. The addon remembers these prices: away from the auctioneer the chart ends with the point "Seen" and the window tells how long ago that was, until the data pack has a newer scan.
- **Auction house window:** the item you select or put in the sell slot shows its price history with a chart.
- **Chance to sell:** in the sell view, a table lists a few prices, from one copper under the lowest auction upwards, with the units that would sell before yours at each price and the chance that your auction sells out within 2, 8 and 24 hours. The cells are coloured from green (90% or more) through yellow and orange (50%) to red, and the line below names the highest price that keeps 75% for the length you chose. The row of the price you typed is marked. The chance comes from how the item's auctions sold in your house over the last two weeks: how many units were ahead of an auction against how many usually sell in that time, and whether the price was above or below the usual. It is an estimate, and it reads the auctions as the auction house shows them at that moment. "History" switches to the chart and "Chances" back. Items that are rarely posted, and weapons and armour that come in variants, have no table.
- **Touchstone tab:** the auction house window gets a Touchstone tab with the trade log and the settings.
- **Trade log:** purchases and sales are recorded when you collect their mail from the mailbox, with totals per item, per category and overall, for one character or all of them. A sale counts with its proceeds after the auction house cut. Deposits and vendor sales are not tracked.
- **Vendor price marks:** in the auction house browse results and item listings, a green row costs at most what a vendor pays for the item, and a yellow row up to 10% more. Such a purchase risks little, since the item can be sold to a vendor. The vendor price comes from the game client until you sell the item to a vendor, after which the addon uses the price the vendor paid.

### Commands

| Command | Effect |
|---|---|
| `/touchstone` | Open or close the Touchstone window |
| `/touchstone <item name, link or id>` | Open the Touchstone window on an item, or on the search results when several items have the name |
| `/touchstone trades` | Open the trade log |
| `/touchstone settings` | Open the settings |
| `/touchstone minimap` | Show or hide the button at the minimap |
| `/touchstone help` | Show the dates of the price data, the house in use and the commands |
| `/touchstone house` | List the auction houses, the one in use and your ruleset |
| `/touchstone house <n>` | Use house `<n>` for your ruleset and faction |
| `/touchstone house auto` | Use the detected house again |
| `/touchstone ah` | Turn the price history in the auction house window on or off |
| `/touchstone vendor` | Turn the vendor price marks on or off |
| `/touchstone vendor <percent>` | Set the margin of the yellow marks (default 10) |

### Auction houses

Forever has no realms: all characters of one ruleset (PvP, Normal, RP or RP-PvP) and faction in a region share an auction house, and Blackwater is the neutral house. The addon detects your ruleset and faction and uses that house. At a Blackwater auctioneer, select the neutral house with `/touchstone house <n>`.

## Website

The website is updated after every scan, about once an hour. It lists the items of one auction house with the lowest and the median listing of the newest scan, the estimated units sold per day and a market signal. Search by name or item id, and filter by quality, type, profession or market signal.

- Hover over an item to see its in-game tooltip.
- Select an item to see its tooltip, the lowest listing and the price it sells for, a chart, how the latest price compares with the last 29 days, and its prices and sales in the other houses.
- The chart shows one reading per scan for the last 7 days and today (lowest listing, median listing and quantity listed), or one value per day for the 29 days. Sales are counted per day in both.
- **Sales** are estimated: an auction that disappears before it can have expired, or a stack that shrinks, counts as sold, unless a cheaper identical auction stayed listed. Sales between two scans are missed and some cancels count as sales, so the figures are approximate. The sale price is the price at which half of those units sold.
- **Market signals** compare the last 7 days with the days before, for example "Demand rising" (price and sales up) or "Cheaper, selling more" (price down, sales up). A thin market sells fewer than one a day.
- Crafted items show their recipe: what it creates, the pattern, plans or formula that teaches it (or a trainer), the materials with their sale prices, the cost to craft, how that compares with the crafted item's sale price, and how many of it sell a day. Recipe items show the recipe they teach, and materials list the recipes they are used in. All of these link to each other.
- Each recipe also has a page of its own. Recipes that no listed item leads to, such as enchantments learned from a trainer, appear in the search results as recipes, with their cost to craft.
- The address holds the selected region, house and item, so links can be shared.

## How it works

GitHub Actions in this repository fetch every auction house in all four regions twice an hour from the Battle.net Game Data API, and keep a scan each time the API has new data, which is once an hour. A daily run aggregates each completed day, estimates sales by following each auction from scan to scan, writes the day's hourly prices (the lowest price, the median and the quantity of each scan, kept for 7 days and not part of the data packs yet), builds the data packs (EU and US), publishes the release and uploads each data pack to its CurseForge project. The daily price is the median of that day's hourly medians, weighted by quantity, in copper per unit.

The website is built and deployed after every collection run that stored a scan, and after the daily run (`site.yml`). It takes the daily values and the hourly prices of completed days from the daily run, and adds the readings of the current day from the new scans.

A data pack is a load-on-demand addon, `Touchstone_Data_<REGION>`, with one file, `Data.lua`, written by `collector/build-lua.mjs`. It depends on `Touchstone`, which loads the pack of the player's region at login. Its `format` number tells the addon whether it can read the pack, so the two can be updated separately. The addon's version in a release comes from the newest `v*` tag. Pushing such a tag also uploads the addon to CurseForge, with the tag's message as the changelog (`release.yml`).

| Folder | Content |
|---|---|
| `addon/` | the addon (the data packs are generated, not in git) |
| `collector/` | API client, aggregation, addon data and website build (Node.js) |
| `site/` | the website |
| `.github/workflows/` | collection, daily publishing, website, addon release and tests |

The [Blizzard Developer API Terms of Use](https://www.blizzard.com/en-us/legal/a2989b50-5f16-43b1-abec-2ae17cc09dd6/blizzard-developer-api-terms-of-use) allow API data to be kept for 30 days. This project keeps the 29 complete days before today, keeps only the latest GitHub release, and replaces the website with every build. The data packs hold Blizzard data, each the same 29 days. They are also published on CurseForge. The addon itself holds none.

## License

The code of this project is under the [MIT License](LICENSE). The price data in the data packs and on the website comes from Blizzard Entertainment and is not covered by it.
