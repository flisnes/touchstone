# Auction Ledger

Auction house price history for World of Warcraft: Forever, as an in-game addon and a website.

- **Addon:** price history in item tooltips and in the auction house window, a log of your own auction trades, and marks on auctions priced near the vendor price.
- **Website:** <https://flisnes.github.io/wow-auction-ledger/> lists every item with its daily prices, in-game tooltip and crafting cost, for all four regions (EU, US, KR, TW).

Prices are collected every hour from the Battle.net API and published once a day, covering the last 29 days. The addon contains prices for the European region (EU).

Data source: Blizzard Entertainment. Auction Ledger is not affiliated with or endorsed by Blizzard Entertainment. See [PRIVACY.md](PRIVACY.md) for what is collected and how long it is kept.

## Installing

1. Download `AuctionLedger-<date>.zip` from the [latest release](https://github.com/flisnes/wow-auction-ledger/releases/latest).
2. Extract it into `<WoW folder>\_forever_\Interface\AddOns`, so that the folder `AddOns\AuctionLedger` exists.
3. Restart the game, or type `/reload` if it is running.

A new release with fresh prices is published every day. To update, repeat the steps above, or run this PowerShell script from a copy of this repository:

```powershell
.\tools\update-addon.ps1 -AddOnsPath "<WoW folder>\_forever_\Interface\AddOns"
```

Your settings and trade log are kept in the game's saved variables and survive updates. The addon hides prices older than 30 days, so an install that is not updated gradually shows less data.

## Using the addon

- **Tooltips:** every item tooltip shows the latest daily median and the 7-day and 29-day averages, and names the auction house the prices are from.
- **Auction house window:** the item you select or put in the sell slot shows its price history with a chart.
- **Price history anywhere:** `/ledger <item link or id>` opens the chart in a window of its own. You can also bind a key that opens it for the item under the mouse (in the addon settings, or in the game's key bindings under "Auction Ledger").
- **Ledger tab:** the auction house window gets a Ledger tab with the trade log and the settings.
- **Trade log:** purchases and sales are recorded when you collect their mail from the mailbox, with totals per item, per category and overall, for one character or all of them. A sale counts with its proceeds after the auction house cut. Deposits and vendor sales are not tracked.
- **Vendor price marks:** in the auction house browse results and item listings, a green row costs at most what a vendor pays for the item, and a yellow row up to 10% more. Such a purchase risks little, since the item can be sold to a vendor. The vendor price comes from the game client until you sell the item to a vendor, after which the addon uses the price the vendor paid.

### Commands

| Command | Effect |
|---|---|
| `/ledger` | Show the dates of the price data, the house in use and the commands |
| `/ledger <item link or id>` | Open an item's price history |
| `/ledger trades` | Open the trade log |
| `/ledger settings` | Open the settings |
| `/ledger house` | List the auction houses, the one in use and your ruleset |
| `/ledger house <n>` | Use house `<n>` for your ruleset and faction |
| `/ledger house auto` | Use the detected house again |
| `/ledger ah` | Turn the price history in the auction house window on or off |
| `/ledger vendor` | Turn the vendor price marks on or off |
| `/ledger vendor <percent>` | Set the margin of the yellow marks (default 10) |

### Auction houses

Forever has no realms: all characters of one ruleset (PvP, Normal, RP or RP-PvP) and faction in a region share an auction house, and Blackwater is the neutral house. The addon detects your ruleset and faction and uses that house. At a Blackwater auctioneer, select the neutral house with `/ledger house <n>`.

## Website

The website lists the items of one auction house with the latest daily median, the 29-day median and the typical lowest listing. Search by name or item id, and filter by quality, type or profession.

- Hover over an item to see its in-game tooltip.
- Select an item to see its tooltip, a daily chart, how the latest price compares with the last 29 days, and its prices in the other houses.
- Crafted items show their recipe: what it creates, the pattern, plans or formula that teaches it (or a trainer), the materials with their current prices, the cost to craft, and how that compares with buying the item. Recipe items show the recipe they teach, and materials list the recipes they are used in. All of these link to each other.
- Each recipe also has a page of its own. Recipes that no listed item leads to, such as enchantments learned from a trainer, appear in the search results as recipes, with their cost to craft.
- The address holds the selected region, house and item, so links can be shared.

## How it works

GitHub Actions in this repository fetch every auction house in all four regions once an hour from the Battle.net Game Data API. A daily run aggregates each completed day, builds the addon data, publishes the release and rebuilds the website. The daily price is the median of that day's hourly medians, weighted by quantity, in copper per unit.

| Folder | Content |
|---|---|
| `addon/` | the addon |
| `collector/` | API client, aggregation, addon data and website build (Node.js) |
| `site/` | the website |
| `.github/workflows/` | collection, daily publishing and tests |

The [Blizzard Developer API Terms of Use](https://www.blizzard.com/en-us/legal/a2989b50-5f16-43b1-abec-2ae17cc09dd6/blizzard-developer-api-terms-of-use) allow API data to be kept for 30 days. This project keeps the 29 complete days before today, publishes only the latest release, and replaces the website every day.
