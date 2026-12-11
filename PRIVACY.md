# Privacy policy

Auction Ledger uses the Blizzard Battle.net Game Data API with application credentials only. No player logs in through it.

## What is collected

Public auction house listings for World of Warcraft: Forever: auction id, item id with bonus lists and modifiers, buyout, bid, quantity and time left. Seller names, character data, account data and other personal data are not requested, stored or published.

## What is stored and published

- Per item and auction house: the lowest price, the typical lowest price, the median price, the listed quantity, the estimated units sold and their median price for each day, and statistics derived from these over the 29-day window. Sales are estimated from listings that disappear between scans; no data about buyers or sellers is involved.
- Full scans (every listing, with the fields above) are kept in a private repository for 29 days, to compute the daily aggregates and for development. They are not published.
- Daily aggregates are kept for 30 days on the `data` branch, in the data packs of the current release and on the website, then deleted.
- Per item and auction house, the median price of each scan ("hourly prices") is kept for 7 days on the `data` branch and in the data packs of the current release, then deleted.
- Item names, quality, type, icon ids, tooltip text and profession recipes from the Game Data API are fetched for each daily build and published with the website. The names and qualities of the listed items, and the recipes with the names of the items they refer to, are also in the data packs of that day, for the addon's search and its crafting costs. They are not stored elsewhere.

## Who receives it

The data is published in this repository, on the website and in the Auction Ledger addon, free of charge, for players' personal use. It is not sold, licensed or transferred to anyone, and it is not used for advertising.

## The website

The website is a static page on GitHub Pages. It sets no cookies, uses no analytics and loads no third-party scripts. It loads item icons from Blizzard's render server (render.worldofwarcraft.com), which receives the visitor's IP address like any web request. It stores the last selected region and auction house in the browser's local storage. GitHub, which hosts the page, may log visitors' IP addresses; see the GitHub Privacy Statement.

## The addon

The addon reads the data pack of the player's region, a separate addon installed next to it. In its saved variables, on the player's own computer, it stores its settings, the player's own auction house purchases and sales per character (time, item, quantity and amount, read from the player's auction house mail), the player's sales to vendors, what the player mailed to another of their own characters (time, item or amount, and that character's name), the names, region, ruleset and faction of the player's characters, the tradeable items each of them holds in bags, bank, mailbox and auctions, prices the player entered for those items, vendor prices seen in vendor windows, and the cheapest price of items the player looked at in the auction house, each until the data pack has a newer scan. If the player turns on "Keep the hourly prices for a month", it also stores the hourly prices of the auction houses the player uses, copied from the data packs, and deletes each when it is 30 days old or when the setting is turned off. It does not store the names of other players, in those trades or in mail. It sends nothing over the network.

## Source

Data source: Blizzard Entertainment. This project is not affiliated with or endorsed by Blizzard Entertainment.
