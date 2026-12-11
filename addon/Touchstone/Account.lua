-- The player's characters, and which of them count together. The saved
-- variables belong to the game account, so they hold the trades and the stock
-- of every character on it. The characters of one region and ruleset share
-- the auction houses and can send each other mail, so the trade log
-- (Trades.lua) and the stock (Stock.lua) count them as one: "the account".
--
-- A character is known by its ruleset once it has logged in with this
-- version. One that has trades from before and has not logged in since counts
-- with the account until it does.
--
-- Saved variables:
--   db.characters[character] = { g = "<region>-<ruleset>", f = faction, t = last login }
--   db.ledgerScope           = "character" to show this character alone; nil for the account
local _, ns = ...

local db
local character     -- "<name>-<realm>". Forever has no realms: "<name>-"
local group         -- "<region>-<ruleset>" of this character

local function shortName(key)
	return key:match("^[^-]+") or key
end

local function inAccount(who)
	local entry = db.characters[who]
	return not entry or entry.g == group
end

-- Every character of the account that the saved variables tell of.
local function members()
	local seen, list = {}, {}
	local function add(tbl)
		for who in pairs(tbl or {}) do
			if type(who) == "string" and who:sub(1, 1) ~= "*" and not seen[who] and inAccount(who) then
				seen[who] = true
				list[#list + 1] = who
			end
		end
	end
	add(db.characters)
	add(db.trades)
	add(db.stock)
	table.sort(list)
	return list
end

-- The character of the account with that name, as written in a mail's
-- address: any case, with or without a realm. Nil for anyone else.
local function find(name)
	if type(name) ~= "string" then return nil end
	name = shortName(strtrim(name)):lower()
	if name == "" then return nil end
	for _, who in ipairs(members()) do
		if shortName(who):lower() == name then return who end
	end
	return nil
end

-- Called at login and again in the world, where the ruleset is certain.
local function note()
	group = (ns.region() or "?") .. "-" .. (ns.ruleset() or GetRealmName() or "?")
	local entry = db.characters[character] or {}
	entry.g, entry.f, entry.t = group, UnitFactionGroup("player"), time()
	db.characters[character] = entry
end

ns.account = {
	character = function() return character end,
	group = function() return group end,
	name = shortName,
	inAccount = inAccount,
	members = members,
	find = find,
	-- Whether the views show the account, and whether they show a character.
	wide = function() return db.ledgerScope ~= "character" end,
	shows = function(who)
		if db.ledgerScope == "character" then return who == character end
		return inAccount(who)
	end,
	toggle = function()
		db.ledgerScope = db.ledgerScope ~= "character" and "character" or nil
	end,
	-- "EU, Normal": what the characters of the account have in common.
	describe = function()
		return (group:gsub("%-", ", ", 1))
	end,
}

ns.onLogin[#ns.onLogin + 1] = function(saved)
	db = saved
	db.characters = db.characters or {}
	-- The setting of the versions that showed one character or every character.
	db.tradesAllCharacters = nil
	character = (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
	note()
	local frame = CreateFrame("Frame")
	frame:RegisterEvent("PLAYER_ENTERING_WORLD")
	frame:SetScript("OnEvent", note)
end
