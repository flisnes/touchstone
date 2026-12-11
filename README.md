# Touchstone

Auction house price history for World of Warcraft: Forever, as an in-game addon and a website.

- **Addon:** prices in item tooltips, a Touchstone window with an item's market and price chart that also buys and sells at the auctioneer, price history in the auction house window, a log of your own trades and the value of your stock across your characters, and marks on auctions priced near the vendor price.
- **Website:** <https://flisnes.github.io/touchstone/> lists every item with its daily prices, estimated sales, market trends, in-game tooltip and crafting cost, for all four regions (EU, US, KR, TW).

Prices are collected every hour from the Battle.net API and published once a day, covering the last 29 days, with hourly prices for the last 7 of them. The addon gets its prices from a data pack: one per region (EU, US, KR, TW), published daily.

Data source: Blizzard Entertainment. Touchstone is not affiliated with or endorsed by Blizzard Entertainment. See [PRIVACY.md](PRIVACY.md) for what is collected and how long it is kept.

## Installing

The addon comes in two parts, both in the [latest release](https://github.com/flisnes/touchstone/releases/latest):

- `Touchstone-<version>.zip`: the addon itself, in two folders: `Touchstone` and `Touchstone_Cache`, the storage for kept hourly prices (see below). It changes only when the addon does.
- `Touchstone_Data_<region>-<date>.zip`: the prices of one region (`EU`, `US`, `KR` or `TW`). A new one comes out every day.

1. Download the addon and the data pack of your region.
2. Extract both into `<WoW folder>\_forever_\Interface\AddOns`, so that the folders `AddOns\Touchstone`, `AddOns\Touchstone_Cache` and, for example, `AddOns\Touchstone_Data_EU` exist.
3. Restart the game, or type `/reload` if it is running.

The addon loads the data pack of the region you play in. Without it, the trade log and the vendor price marks still work, and the addon says which data pack to install.

To get fresh prices, replace the data pack with the newest one, and the addon when there is a new version. This PowerShell script from a copy of this repository installs the newest of both:

```powershell
.\tools\update-addon.ps1 -AddOnsPath "<WoW folder>\_forever_\Interface\AddOns" -Region eu
```

Your settings, your trade log and the hourly prices you keep are in the game's saved variables and survive updates. The addon hides prices older than 30 days, so a data pack that is not updated gradually shows less data.

## Using the addon

- **Tooltips:** every item tooltip shows the latest daily median and the 7-day and 29-day averages, and names the auction house the prices are from.
- **Touchstone window:** `/touchstone` opens a window that works anywhere, with the tabs Item, Trades and Settings. The Item tab shows what an item usually costs, what it sells for, how many sell a day, where the market is going, and a chart of the lowest listing, the sale price and the units sold. To pick an item, type in the search box, shift-click the item while the window is open, or bind a key that opens the window for the item under the mouse (in the settings, or in the game's key bindings under "Touchstone"). The items you looked at are listed at the left, and Watch keeps one at the top of that list.
- **Crafting:** an item that recipes refer to gets a row of views above the chart. "Crafting" shows the recipe that makes the item: how it is learned (a trainer, or the pattern, plans or formula), the materials with the price of one and of all of them, the cost to craft, how that compares with the item's own price, and how many of the item sell a day. For a pattern, plans or formula the view is called "Teaches" and shows the recipe it teaches. "Used in" lists the recipes the item is a material of, with their profession, how many they need and the price of what they make; the mouse wheel scrolls the list. Every item in these views opens that item, a recipe in the list opens the item it makes on its crafting view, and "Back" returns the way you came. A recipe that makes no item, such as an enchantment, is shown in the item's place. Prices are those of the house shown, as on the website: what units sold for in the last 7 days, or the latest daily median for an item with no sales seen. Materials that vendors sell can cost less there.
- **Hourly prices:** the chart's choices "7 days" and "29 days" show one value per day, and "Hourly" shows one price per hour for the last 7 days: the median price of each scan. The data pack has no hourly prices older than that. With "Keep the hourly prices for a month" in the settings, the addon saves the hourly prices of your auction house each time you log in with a newer data pack, until they are 30 days old, and the chart gets a second hourly choice for all of them. This takes about 20 to 30 MB of memory and disk space for each auction house you use, and makes logging in and out slower, so it is off by default. Days without an update of the data pack stay daily if more than a week passes between two updates. Turning the setting off deletes the saved prices.
- **Search:** the search box of the Touchstone window lists, as you type, the items that have every typed word in their English name, in any order and also as part of a word: `dyn sol` finds Solid Dynamite. An item id works too, and a shift-click on an item with the cursor in the box puts its name there. Click an item, or press Enter for the marked one; the arrow keys and the mouse wheel move through the list, and Esc clears the search.
- **Comparing houses:** the buttons Alliance, Horde and Blackwater in the Touchstone window show the item in another house of your ruleset. This does not change the tooltips.
- **Age of the prices:** the Touchstone window tells how old its newest prices are. The text turns amber when a newer data pack is out and red when the data is more than two days old.
- **At an auctioneer:** while the auction house is open, the Touchstone window says "Connected" in place of the age. It then asks the auction house for the auctions of each item you open in the window, and the chart ends with a green point "Now": the cheapest auction with a buyout price, over all variants of the item. The refresh button beside "Connected" reads the price again, and spins while it does. The same is read for every item you open in the auction house window itself. At an Alliance or Horde auctioneer the price counts for that faction's house of your ruleset, at any other auctioneer for the Blackwater house, and the window shows that house while the auction house is open, unless you pick another. The addon remembers these prices: away from the auctioneer the chart ends with the point "Seen" and the window tells how long ago that was, until the data pack has a newer scan.
- **Buying:** at an auctioneer every item in the Touchstone window has the views "Buy" and "Sell" next to its prices. "Buy" lists the item's auctions, cheapest first. For goods sold by quantity (cloth, ore, herbs), type how many you want, or click a price in the list to take everything up to it; the button states what that costs. For other items the cheapest auction is marked, and a click in the list marks another. Nothing is bought without a click on the button. If cheaper auctions were sold since the list was read, so that your quantity costs more than the button said, nothing is bought until you confirm the new price. If someone else gets there first, the addon reads the auctions again and lines up the next: the same quantity, or the item's next cheapest auction. The button then states that price; if it is higher than what you tried to pay, it reads "Confirm" and rests for a second, so that a second click made in haste buys nothing. The game takes a purchase only from a click, so the addon cannot buy the next one by itself.
- **Selling:** "Sell" shows how many of the item you have in your bags, a price, how long the auction lasts, the deposit, and the auctions yours would stand among. The price offered is just under the cheapest auction of another seller, or your own price if yours is the cheapest; "Usual" and "Sells for" put in the usual lowest listing or the price it sold for in the last 7 days, and a click on an auction in the list undercuts that one. You can also type a price, such as `12g 50s`. An item is posted with a buyout price and no bid. For a weapon or a piece of armour, each variant in your bags ("of the Owl") is posted on its own, and only auctions with the same name count for its price. While the auction house is open, "Bags" above the list at the left shows what you carry that can be sold; a click on an item there opens its "Sell" view. Both views work only while the game's auction house window is open: closing it ends the visit.
- **Auction house window:** the item you select or put in the sell slot shows its price history with a chart.
- **Touchstone tab:** the auction house window gets a Touchstone tab with the trade log, the stock and the settings.
- **Trade log:** auction house purchases and sales are recorded when you collect their mail from the mailbox, with totals per item, per category and overall. A sale counts with its proceeds after the auction house cut. A sale to a vendor is recorded with what the vendor paid, except for items of Poor quality. Deposits and purchases from vendors are not tracked.
- **One account:** your characters of the same region and ruleset count as one, so the totals cover all of them. The button at the top right switches between "All characters" and the character you play. Goods and money you mail to another of your characters are listed in the log as sent, and are neither spent nor earned. A character is counted by its ruleset once it has logged in with the addon.
- **Stock:** the view "Stock" lists the tradeable items your characters hold, with what you paid for each, what it costs now, the value and the change. The addon counts what is in the bags, and what is in the bank, the mailbox and your auctions each time a character opens them, so the stock is as recent as each character's last visit; the tooltip of a row tells who holds the item where, and when that was last seen. What you paid comes from the trade log, taking the units you hold to be the ones you bought last. Right-click a row to enter what you paid for an item bought before the log knew of it. Click a row to see the item's price history. The price is one per item: the variants of a weapon or a piece of armour ("of the Monkey") share it, so the value of such an item is rough.
- **Vendor price marks:** in the auction house browse results and item listings, a green row costs at most what a vendor pays for the item, and a yellow row up to 10% more. Such a purchase risks little, since the item can be sold to a vendor. The vendor price comes from the game client until you sell the item to a vendor, after which the addon uses the price the vendor paid.

### Commands

| Command | Effect |
|---|---|
| `/touchstone` | Open or close the Touchstone window |
| `/touchstone <item name, link or id>` | Open the Touchstone window on an item, or on the search results when several items have the name |
| `/touchstone trades` | Open the trade log |
| `/touchstone stock` | Open the stock: what your characters hold and what it is worth |
| `/touchstone stock info` | Tell which bags, bank, mailbox and auctions were read, and when |
| `/touchstone settings` | Open the settings |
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

The website lists the items of one auction house with the typical lowest listing, the latest daily median, the estimated units sold per day and a market signal. Search by name or item id, and filter by quality, type, profession or market signal.

- Hover over an item to see its in-game tooltip.
- Select an item to see its tooltip, the lowest listing and the price it sells for, a daily chart, how the latest price compares with the last 29 days, and its prices and sales in the other houses.
- **Sales** are estimated: an auction that disappears before it can have expired, or a stack that shrinks, counts as sold, unless a cheaper identical auction stayed listed. Sales between two scans are missed and some cancels count as sales, so the figures are approximate. The sale price is the price at which half of those units sold.
- **Market signals** compare the last 7 days with the days before, for example "Demand rising" (price and sales up) or "Cheaper, selling more" (price down, sales up). A thin market sells fewer than one a day.
- Crafted items show their recipe: what it creates, the pattern, plans or formula that teaches it (or a trainer), the materials with their sale prices, the cost to craft, how that compares with the crafted item's sale price, and how many of it sell a day. Recipe items show the recipe they teach, and materials list the recipes they are used in. All of these link to each other.
- Each recipe also has a page of its own. Recipes that no listed item leads to, such as enchantments learned from a trainer, appear in the search results as recipes, with their cost to craft.
- The address holds the selected region, house and item, so links can be shared.

## How it works

GitHub Actions in this repository fetch every auction house in all four regions once an hour from the Battle.net Game Data API. A daily run aggregates each completed day, estimates sales by following each auction from scan to scan, writes the day's hourly prices (the median of each scan, kept for 7 days), builds a data pack per region, publishes the release and rebuilds the website. The daily price is the median of that day's hourly medians, weighted by quantity, in copper per unit.

A data pack is a load-on-demand addon, `Touchstone_Data_<REGION>`, with one file, `Data.lua`, written by `collector/build-lua.mjs`. It depends on `Touchstone`, which loads the pack of the player's region at login. `Touchstone_Cache` is a third load-on-demand addon without code: its saved variables hold the kept hourly prices, apart from the settings and the trade log, and the game reads and writes that file only while the setting is on. Its `format` number tells the addon whether it can read the pack, so the two can be updated separately. The addon's version in a release comes from the newest `v*` tag.

| Folder | Content |
|---|---|
| `addon/` | the addon (the data packs are generated, not in git) |
| `collector/` | API client, aggregation, addon data and website build (Node.js) |
| `site/` | the website |
| `.github/workflows/` | collection, daily publishing and tests |

The [Blizzard Developer API Terms of Use](https://www.blizzard.com/en-us/legal/a2989b50-5f16-43b1-abec-2ae17cc09dd6/blizzard-developer-api-terms-of-use) allow API data to be kept for 30 days. This project keeps the 29 complete days before today, publishes only the latest release, and replaces the website every day. The data packs hold Blizzard data, so they are published only where old ones can be deleted automatically, which is GitHub releases for now. The addon itself holds none.

## License

The code of this project is under the [MIT License](LICENSE). The price data in the data packs and on the website comes from Blizzard Entertainment and is not covered by it.
