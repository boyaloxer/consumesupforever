-- Consumes Up Forever: one button for the consumables you keep up.
--
-- You tick the flasks, elixirs, scrolls, food and weapon stones, oils and
-- poisons you want in the options window (/cuf). Each press of the button -
-- its key, or a click on it - uses the first ticked consumable whose buff is
-- not on you and that is in your bags. With everything up a press does
-- nothing.
--
-- How a press works: a key or click may only run what was set on the button
-- beforehand, and only out of combat may that be changed. So the addon reads
-- your buffs, your weapons and your bags whenever one of them changes, picks
-- the next consumable, and writes "/use <that item>" onto the button. In
-- combat the button is emptied: your buffs cannot be read there.
--
-- It never guesses. Where the client will not say whether a buff is up, the
-- consumable is left alone; one that was used and still shows no buff is set
-- aside instead of being used again.
local ADDON, ns = ...

local CP = {}
ns.CP = CP
_G.ConsumesUpForever = CP

local KEY_BUTTON = "ConsumesUpForeverButton"        -- what the key presses: never hidden, never seen
local ICON_BUTTON = "ConsumesUpForeverIcon"         -- the button on screen
CP.BINDING = "CLICK " .. KEY_BUTTON .. ":LeftButton"
BINDING_HEADER_CONSUMESUPFOREVER = "Consumes Up Forever"
_G["BINDING_NAME_" .. CP.BINDING] = "Use the next consumable"

CP.ICON = "Interface\\AddOns\\ConsumesUpForever\\Icon.tga"      -- the addon's own picture, small (64): the buttons
CP.PICTURE = "Interface\\AddOns\\ConsumesUpForever\\Picture.tga"   -- the same picture, larger (128): the options window
local MINIMAP_NAME = "Consumes Up Forever"                         -- the minimap button's name in LibDBIcon

local MAIN_HAND, OFF_HAND = 16, 17
local HAND_NAME = { [MAIN_HAND] = "main hand", [OFF_HAND] = "off hand" }

-- The pages of the options window, and the order consumables are used in
-- (weapons first, see CP:Steps; food that is eaten sitting down last).
ns.PAGES = {
	{ key = "flask", title = "Flasks" },
	{ key = "elixir", title = "Elixirs" },
	{ key = "scroll", title = "Scrolls" },
	{ key = "food", title = "Food and drink" },
	{ key = "weapon", title = "Weapons" },
	{ key = "potion", title = "Potions" },
	{ key = "other", title = "Other" },
}

local TRIES = 3              -- presses on one consumable that change nothing ...
local TRIES_OVER = 8         -- ... over this many seconds, before it is set aside
local USED_WAIT = 5          -- seconds a used consumable has to show its buff
local USED_WAIT_FOOD = 20    -- the same for food, which is eaten for ten seconds first
local ASIDE = 120            -- seconds a consumable that did not take is left alone
local HOLD = 1.5             -- seconds a consumable is not pressed again after a press, for its buff to show
local WEAPON_GAIN = 10       -- a weapon's enchant with this many more seconds to go than before a press was put on again
local COOL = 1               -- seconds until one the game called not ready is pressed again, where the client gives no cooldown for it ...
local COOL_LONG = 10         -- ... and from the fifth such answer in a row
local SETTLE = 0.5           -- after a press nothing is on the button until the game has answered it (a cooldown began, or it said no), or for this long

local db
local playerClass
local keyButton, iconButton, holder
local macroNow = ""          -- what the buttons run right now
local watch = {}             -- step key -> the presses that went to it and have not shown a buff yet
local aside = {}             -- step key -> until when it is left alone
local proven = {}            -- item id -> its buff was seen on us: what we read for it is right
local short = {}             -- step key -> renewing it did not make it last longer: not renewed early again
local clash = {}             -- step key -> the consumable that knocked it off: the two do not stack
local seenState = {}         -- step key -> its state at the last look
local seenTime = {}          -- step key -> the seconds its buff had to go at the last look
local landings = {}          -- the consumables that just went on: { key, label, at }
local lastNext = nil         -- what the button showed at the last look, for the log
local lastPress = -100
local lastStep               -- the key of the step the last press went to
local castStep               -- the key of the weapon's step whose press may have begun a cast (see Renewed)
local notReadyAt = -100      -- when the game said "Item is not ready yet" in the middle of a press
local settleUntil = nil      -- a press went to a consumable and the game has not answered it yet: nothing is on the button till then
local lastIdle = -100        -- when the log last said that a press found the button empty for a cooldown
local coolEnds = nil         -- when the cooldown of the consumable that is shown, waiting, ends: the button is filled then
local pressing = false       -- between a press's PreClick and its PostClick
local lastUse = -100         -- when a consumable a press went to was last seen going off
local lastBuffs = nil        -- the buffs on you at the last look, for the log
local seenCount = {}         -- item id -> how many were in the bags at the last look, for the log
local lastReport = 0
local dirty = true

CP.steps = {}                -- the ticked consumables in the order they are used, with their state
CP.next = nil                -- the one a press uses

-- ---------------------------------------------------------------------------
-- Reading the client. In combat Forever hands addons "secret" values that may
-- not be compared: anything secret counts as not known.
-- ---------------------------------------------------------------------------

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function Plain(v)
	if IsSecret(v) then return nil end
	return v
end

local function Call(fn, ...)
	if type(fn) ~= "function" then return false end
	return pcall(fn, ...)
end

-- The log: what was pressed and what changed, kept with the settings so that
-- it can be read after a /reload. /cuf log shows the end of it.
local LOG_MAX = 1500
local lastLogged, repeats = nil, 1
local function Log(text)
	local log = db and db.log
	if not log then return end
	local stamp = string.format("%s %.1f ", date and date("%H:%M:%S") or "", GetTime())
	if text == lastLogged and #log > 0 then          -- the same again: one line, counted
		repeats = repeats + 1
		log[#log] = stamp .. text .. " (x" .. repeats .. ")"
		return
	end
	lastLogged, repeats = text, 1
	log[#log + 1] = stamp .. text
	if #log > LOG_MAX + 100 then
		local keep = {}
		for i = #log - LOG_MAX + 1, #log do keep[#keep + 1] = log[i] end
		db.log = keep
	end
end

local function Say(text)
	print("|cff33ff99Consumes Up Forever|r: " .. text)
	Log("said: " .. text)
end
CP.Say = Say

local function InCombat()
	return InCombatLockdown() and true or false
end

function CP.ItemCount(id)
	local ok, n = Call((C_Item and C_Item.GetItemCount) or GetItemCount, id, false, false)
	n = ok and Plain(n) or nil
	return type(n) == "number" and n or 0
end
local ItemCount = CP.ItemCount

function CP.ItemIcon(id)
	local ok, icon = Call((C_Item and C_Item.GetItemIconByID) or GetItemIcon, id)
	icon = ok and Plain(icon) or nil
	return icon or "Interface\\Icons\\INV_Misc_QuestionMark"
end

-- The spell an item casts when it is used, or nil where the client does not say.
local function ItemSpell(id)
	local ok, _, spell = Call((C_Item and C_Item.GetItemSpell) or GetItemSpell, id)
	spell = ok and Plain(spell) or nil
	return type(spell) == "number" and spell or nil
end

-- The cooldown the client gives for an item: the seconds it has to go, when it
-- began and how long it is; nothing when it has none. The three seconds that
-- flasks and elixirs share from one to the next are in it (seen 12/24: Elixir
-- of Minor Force pressed 1.5 s after Elixir of the Mongoose, "Item is not ready
-- yet", and the client gave a cooldown of 3 s begun as the Mongoose was drunk) -
-- a tenth of a second or so after the press that began them, once the game
-- has answered it (see SETTLE).
local function CooldownOf(id)
	local fn = (C_Item and C_Item.GetItemCooldown) or (C_Container and C_Container.GetItemCooldown) or GetItemCooldown
	local ok, start, duration = Call(fn, id)
	start, duration = ok and Plain(start) or nil, ok and Plain(duration) or nil
	if type(start) ~= "number" or type(duration) ~= "number" or duration <= 0 then return nil end
	local left = start + duration - GetTime()
	if left <= 0 then return nil end
	return left, start, duration
end

local function OnCooldown(id)
	return CooldownOf(id) ~= nil
end

-- What each way of asking the client for an item's cooldown answers, for the log.
local function CooldownRead(id)
	local out = {}
	for _, way in ipairs({ { "C_Item", C_Item and C_Item.GetItemCooldown },
			{ "C_Container", C_Container and C_Container.GetItemCooldown }, { "GetItemCooldown", GetItemCooldown } }) do
		if way[2] then
			local ok, start, duration, enable = Call(way[2], id)
			out[#out + 1] = string.format("%s %s/%s/%s/%s", way[1], tostring(ok), tostring(Plain(start)),
				tostring(Plain(duration)), tostring(Plain(enable)))
		else
			out[#out + 1] = way[1] .. " none"
		end
	end
	return table.concat(out, ", ")
end

local lastCast = -100         -- when a cast of yours was last seen going

local function Casting()
	local ok, name = Call(UnitCastingInfo, "player")
	local going = ok and (IsSecret(name) or name) and true or false
	if not going then
		ok, name = Call(UnitChannelInfo, "player")
		going = ok and (IsSecret(name) or name) and true or false
	end
	if going then lastCast = GetTime() end
	return going
end

-- A cast that has only just ended: what it did (the stone on the weapon, the
-- item gone from the bags) may not show yet.
local function JustCast()
	return GetTime() - lastCast < 0.7
end

-- The buffs on you: their spell ids and names. `hidden` when the client will
-- not show them all, and then nothing is known.
local function ReadAuras()
	local snap = { ids = {}, names = {}, hidden = false }
	if InCombat() then
		snap.hidden = true
		return snap
	end
	if C_Secrets and C_Secrets.ShouldAurasBeSecret then
		local ok, secret = pcall(C_Secrets.ShouldAurasBeSecret)
		if not ok or IsSecret(secret) or secret then
			snap.hidden = true
			return snap
		end
	end
	local byIndex = C_UnitAuras and C_UnitAuras.GetAuraDataByIndex
	if not byIndex and not UnitBuff then
		snap.hidden = true
		return snap
	end
	local now = GetTime()
	local ok = pcall(function()
		for i = 1, 255 do
			local id, name, ends, full
			if byIndex then
				local aura = byIndex("player", i, "HELPFUL")
				if IsSecret(aura) then error("secret") end
				if aura == nil then break end
				id, name, ends, full = aura.spellId, aura.name, aura.expirationTime, aura.duration
			else
				local n, _, _, _, d, e, _, _, _, spellId = UnitBuff("player", i)
				if IsSecret(n) then error("secret") end
				if n == nil then break end
				id, name, ends, full = spellId, n, e, d
			end
			if IsSecret(id) or IsSecret(name) or type(id) ~= "number" then error("secret") end
			-- what is up: .left seconds to go and .full seconds it lasts, nil where the client does not say
			local buff = { name = type(name) == "string" and name or "?" }
			if not IsSecret(ends) and type(ends) == "number" and ends > 0 then buff.left = ends - now end
			if not IsSecret(full) and type(full) == "number" and full > 0 then buff.full = full end
			snap.ids[id] = buff
			if type(name) == "string" then snap.names[name] = buff end
		end
	end)
	if not ok then snap.hidden = true end
	return snap
end

-- What is in a hand: hand.item (nil for nothing), hand.weapon, its subclass and
-- inventory type, and whether it carries a stone or oil (hand.stone) and an
-- imbue such as a poison (hand.imbue). Those two are nil where the client does
-- not say. Forever lets a weapon carry one of each.
local function ReadHand(slot)
	local hand = { slot = slot, left = {} }       -- left.stone, left.imbue: seconds to go, where known
	local ok, id = Call(GetInventoryItemID, "player", slot)
	id = ok and Plain(id) or nil
	if type(id) ~= "number" or id == 0 then return hand end
	hand.item = id
	local okInfo, _, _, _, _, _, classID, subclassID = Call((C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant, id)
	if okInfo and Plain(classID) == 2 then
		hand.weapon = true
		hand.subclass = Plain(subclassID)
	end
	local okType, invType = Call(C_Item and C_Item.GetItemInventoryTypeByID, id)
	hand.invtype = okType and Plain(invType) or nil

	if InCombat() then return hand end
	if C_Item and C_Item.GetWeaponEnchantInfo and Enum and Enum.WeaponSlot and Enum.ItemEnchantType then
		local which = slot == MAIN_HAND and Enum.WeaponSlot.MainHand or Enum.WeaponSlot.OffHand
		pcall(function()
			if which == nil then return end
			local list = C_Item.GetWeaponEnchantInfo(which)
			if IsSecret(list) or type(list) ~= "table" then return end
			local stone, imbue, left = false, false, {}
			for _, enchant in ipairs(list) do
				if IsSecret(enchant) or type(enchant) ~= "table" then return end
				local has, kind, ms = enchant.hasEnchant, enchant.enchantType, enchant.timeLeft
				if IsSecret(has) or IsSecret(kind) then return end
				local secs = not IsSecret(ms) and type(ms) == "number" and ms > 0 and ms / 1000 or nil
				if has then
					if kind == Enum.ItemEnchantType.Imbue then
						imbue, left.imbue = true, secs
					elseif kind == Enum.ItemEnchantType.Temporary then
						stone, left.stone = true, secs
					end
				end
			end
			hand.stone, hand.imbue, hand.left = stone, imbue, left
		end)
	elseif GetWeaponEnchantInfo then
		-- The older call knows one temporary enchant per weapon, of either kind.
		local okOld, hasMain, mainMs, _, _, hasOff, offMs = pcall(GetWeaponEnchantInfo)
		if okOld and not IsSecret(hasMain) and not IsSecret(hasOff) then
			local has = ((slot == MAIN_HAND and hasMain) or (slot == OFF_HAND and hasOff)) and true or false
			local ms = slot == MAIN_HAND and mainMs or offMs
			local secs = has and not IsSecret(ms) and type(ms) == "number" and ms > 0 and ms / 1000 or nil
			hand.stone, hand.imbue = has, has
			hand.left = { stone = secs, imbue = secs }
		end
	end
	return hand
end

-- Does this stone, oil or poison go on what is in the hand?
local function Fits(entry, hand)
	if not hand.weapon then return false end
	if entry.subclasses and type(hand.subclass) == "number" and hand.subclass < 31
		and bit.band(entry.subclasses, bit.lshift(1, hand.subclass)) == 0 then
		return false
	end
	if entry.invtypes and type(hand.invtype) == "number" and hand.invtype < 31
		and bit.band(entry.invtypes, bit.lshift(1, hand.invtype)) == 0 then
		return false
	end
	return true
end

-- ---------------------------------------------------------------------------
-- The list of consumables and what is ticked
-- ---------------------------------------------------------------------------

ns.ByID = {}
ns.Groups = {}       -- exclusive group -> its consumables: only one of them can be ticked

local function BuildIndex()
	for _, entry in ipairs(ns.Data) do
		ns.ByID[entry.id] = entry
		if entry.group then
			ns.Groups[entry.group] = ns.Groups[entry.group] or {}
			table.insert(ns.Groups[entry.group], entry)
		end
	end
end

-- Listed for this character: its class can use it and it is of a level to.
function CP:Usable(entry)
	if entry.classes and not entry.classes[playerClass] then return false end
	local ok, level = Call(UnitLevel, "player")
	level = ok and Plain(level) or nil
	return type(level) ~= "number" or level <= 0 or entry.lvl <= level
end

function CP:IsPicked(id)
	return db.picks[id] and true or false
end

-- Ticks or unticks a consumable. Ticking one unticks the others of its
-- exclusive group: the game keeps only one of them on you.
function CP:SetPicked(id, on)
	local entry = ns.ByID[id]
	if not entry or entry.page == "weapon" then return end
	if on then
		for _, other in ipairs(entry.group and ns.Groups[entry.group] or {}) do
			db.picks[other.id] = nil
		end
		db.picks[id] = true
	else
		db.picks[id] = nil
	end
	self:Changed()
end

local function KindOf(entry)
	return entry.imbue and "imbue" or "stone"
end

function CP:HandPick(slot, entry)
	return db.hands[slot][KindOf(entry)] == entry.id
end

-- A hand takes one stone or oil and one imbue: ticking one replaces the other
-- of its kind there.
function CP:SetHandPick(slot, id, on)
	local entry = ns.ByID[id]
	if not entry or entry.page ~= "weapon" or not db.hands[slot] then return end
	local kind = KindOf(entry)
	if on then
		db.hands[slot][kind] = id
	elseif db.hands[slot][kind] == id then
		db.hands[slot][kind] = nil
	end
	self:Changed()
end

-- Renewing early: the minutes a buff must have left to count as up. 0 is off.
CP.EARLY_MAX = 15

function CP:Early()
	return db and db.early or 0
end

function CP:SetEarly(minutes)
	minutes = math.floor((tonumber(minutes) or 0) + 0.5)
	minutes = math.max(0, math.min(CP.EARLY_MAX, minutes))
	if minutes == db.early then return end
	db.early = minutes
	wipe(short)
	self:Refresh()
end

function CP:ClearAll()
	wipe(db.picks)
	wipe(db.hands[MAIN_HAND])
	wipe(db.hands[OFF_HAND])
	self:Changed()
end

function CP:Changed()
	wipe(aside)
	wipe(watch)
	wipe(clash)
	self:Refresh()
end

-- ---------------------------------------------------------------------------
-- What is up and what is next
-- ---------------------------------------------------------------------------

-- When a ticked buff has its turn: 1 with the rest, 2 food that is eaten
-- sitting down, 3 Dragonbreath Chili and the like - food that is not eaten
-- sitting down, which a meal eaten after it takes off again.
local function Turn(entry)
	if entry.eat then return 2 end
	if entry.page == "food" then return 3 end
	return 1
end

-- The ticked consumables in the order they are used: the weapons first (stone
-- or oil, then the imbue, main hand first), then the buffs page by page, then
-- the food and drink that is taken sitting down, which casting or applying
-- anything after it would interrupt, and once that is eaten the chili.
function CP:Steps()
	local steps = {}
	for _, slot in ipairs({ MAIN_HAND, OFF_HAND }) do
		for _, kind in ipairs({ "stone", "imbue" }) do
			local entry = ns.ByID[db.hands[slot][kind] or 0]
			if entry then
				steps[#steps + 1] = { key = entry.id .. ":" .. slot, entry = entry, slot = slot, kind = kind,
					label = entry.name .. " (" .. HAND_NAME[slot] .. ")" }
			end
		end
	end
	for pass = 1, 3 do
		for _, entry in ipairs(ns.Data) do
			if entry.page ~= "weapon" and db.picks[entry.id] and Turn(entry) == pass then
				steps[#steps + 1] = { key = tostring(entry.id), entry = entry, label = entry.name,
					afterFood = pass == 3 or nil }
			end
		end
	end
	return steps
end

-- The buff that is up out of these, or nil.
local function AnyUp(snap, auras)
	for _, id in ipairs(auras or {}) do
		if snap.ids[id] then return snap.ids[id] end
	end
	return nil
end

local wellFedName
local function WellFed(snap)
	if snap.names["Well Fed"] then return snap.names["Well Fed"] end
	if wellFedName == nil then
		local ok, name = Call(C_Spell and C_Spell.GetSpellName, 19705)       -- Well Fed, in the client's language
		name = ok and Plain(name) or nil
		wellFedName = type(name) == "string" and name or false
	end
	return wellFedName and snap.names[wellFedName] or nil
end

-- Renewing early: with the setting at some minutes, a buff with less than
-- that to go counts as running out and is used again, so that it does not
-- drop in the middle of a fight. The setting is taken at its word: at 8 min
-- a buff with 6 min left is renewed. (Until 1.4.6 never with more than half
-- of the buff's time left, which made that 5 min for the chili's 10.) The one
-- limit left is that a buff is not renewed in its first two minutes, or one
-- that lasts about as long as the setting would be used over and over. Not
-- where the time to go is unknown or a renewal did not make it longer.
local EARLY_KEEP = 120
local function RunningOut(step, left, full)
	local limit = (db.early or 0) * 60
	if limit <= 0 or type(left) ~= "number" or short[step.key] then return false end
	if type(full) == "number" and full > 0 then limit = math.min(limit, full - EARLY_KEEP) end
	return left < limit
end

-- The state of one ticked consumable:
--   done     its buff is up (or a stronger one of its group is)
--   busy     being eaten or drunk right now
--   todo     to be used: not up, and in the bags
--   wait     just pressed: its buff is given a moment to show (see Watch)
--   none     not up, none in the bags
--   aside    did not take; left alone for now
--   unknown  the client will not say whether it is up
--   noweapon / unfit   nothing in that hand / it does not go on that weapon
local function StateOf(step, snap, hands)
	local entry = step.entry
	local low = nil                 -- seconds to go on a buff that is up but running out
	step.low, step.left, step.time = nil, nil, nil
	if step.slot then
		local hand = hands[step.slot]
		if not hand.item then return "noweapon" end
		if not Fits(entry, hand) then return "unfit" end
		local has = hand[step.kind]
		if has == nil then return "unknown" end
		if has then
			local left = hand.left and hand.left[step.kind]
			step.time = left
			if not RunningOut(step, left) then return "done" end
			low = left
		end
	else
		if snap.hidden then return "unknown" end
		local buff = AnyUp(snap, entry.auras) or (entry.wellFed and WellFed(snap)) or nil
		step.time = buff and buff.left or nil
		if buff and not RunningOut(step, buff.left, buff.full) then return "done" end
		if entry.eat and snap.ids[entry.eat] then return "busy" end
		if buff then
			low = buff.left
		else
			for _, other in ipairs(entry.group and ns.Groups[entry.group] or {}) do
				local up = other ~= entry and other.lvl >= entry.lvl and AnyUp(snap, other.auras)
				if up then
					if not RunningOut(step, up.left, up.full) then return "done" end
					low = up.left
				end
			end
		end
	end
	step.left = low
	if clash[step.key] and not low then return "clash" end
	if aside[step.key] then
		if aside[step.key] > GetTime() then return "aside" end
		aside[step.key] = nil
	end
	if ItemCount(entry.id) == 0 then
		if low then
			step.low = "none"       -- still up, nothing in the bags to renew it with
			return "done"
		end
		return "none"
	end
	step.low = low and "renew" or nil
	return "todo"
end

local function MacroFor(step)
	if step.slot then
		return string.format("/use item:%d\n/use %d", step.entry.id, step.slot)
	end
	return string.format("/use item:%d", step.entry.id)
end

-- Keeps watch on a consumable that presses went to. After a press it is not
-- pressed again for a moment ("wait"), so that mashing the key goes on to the
-- next consumable instead of using the same one twice before its buff shows.
-- One that left the bags and shows no buff is waited for, then never used
-- again this session unless its buff has been seen before; one that simply
-- did not go off is left alone for two minutes.
--
-- A stone, oil or poison can be ticked for both hands, and then one item goes
-- on two weapons: one leaving the bags does not say which hand took it. (On
-- 12/22 the main hand's stone was taken for the off hand's, which then went
-- without.) What says that a press of a hand's step worked:
--   * that hand's enchant has more time to go than before the press, or is
--     there where none was (Renewed), or
--   * the cast that press began has ended and one has left the bags
--     (`castAt`, set where a cast ends) - the one sign there is where the
--     client does not show the enchant, which must not be put on again and
--     again.
local function Renewed(step, seen)
	local left = step.time          -- what that hand's enchant has to go (StateOf); nil: there is none
	if type(left) ~= "number" then return false end
	if type(seen.leftWas) ~= "number" then return true end      -- there was none before the press
	return left > seen.leftWas + WEAPON_GAIN
end

local function Watch(step, state)
	local id = step.entry.id
	local seen = watch[step.key]
	if state == "done" or state == "busy" then
		if seen then lastUse = GetTime() end
		proven[id] = true
		aside[step.key] = nil
		watch[step.key] = nil
		return state
	end
	if not seen then return state end
	if state ~= "todo" then
		watch[step.key] = nil
		return state
	end
	local now = GetTime()
	if not seen.usedAt then
		local used
		if step.slot then
			used = Renewed(step, seen) or (seen.castAt ~= nil and ItemCount(id) < seen.count)
		else
			used = ItemCount(id) < seen.count
		end
		if used then seen.usedAt, lastUse = now, now end
	end
	if seen.usedAt then
		if now - seen.usedAt <= (step.entry.eat and USED_WAIT_FOOD or USED_WAIT) or Casting() or JustCast() then return "wait" end
		if step.low then
			-- Just used, and it still has little time to go: it does not last long enough to renew early.
			short[step.key] = true
			watch[step.key] = nil
			step.low = nil
			Say(step.label .. " lasts less than the renew-early setting, so it is renewed only once it has run out.")
			return "done"
		end
		if proven[id] then
			aside[step.key] = now + ASIDE
			Say(step.label .. " was used but its buff is not on you. Leaving it alone for two minutes.")
		else
			aside[step.key] = math.huge
			Say(step.label .. " was used, but I cannot see its buff, so I will not use it again until you reload. "
				.. "Please tell the author: item " .. id .. ".")
		end
		watch[step.key] = nil
		return "aside"
	end
	-- (one the game called not ready - see NotReady - is pressed again sooner: it has no buff to wait for)
	if now < (seen.cool or seen.last + HOLD) or Casting() or JustCast() then return "wait" end
	if seen.presses >= TRIES and now - seen.first > TRIES_OVER and not OnCooldown(id) then
		aside[step.key] = now + ASIDE
		Say(step.label .. " did not go off in " .. seen.presses .. " presses. Leaving it alone for two minutes.")
		watch[step.key] = nil
		return "aside"
	end
	return state
end

local function SetMacro(text)
	if text == macroNow or InCombat() then return end
	keyButton:SetAttribute("macrotext", text)
	iconButton:SetAttribute("macrotext", text)
	macroNow = text
end

-- Reads everything again, picks the next consumable and puts it on the button.
function CP:Refresh()
	dirty = false
	if not db or not keyButton then return end
	local steps = self:Steps()
	local snap = ReadAuras()
	local hands = { [MAIN_HAND] = ReadHand(MAIN_HAND), [OFF_HAND] = ReadHand(OFF_HAND) }
	-- The next one: the first that is to be used and off cooldown. Food that is
	-- eaten sitting down waits until nothing else is left, on cooldown or just
	-- pressed, since whatever came after it would get you up again.
	local casting = Casting()
	local now = GetTime()
	-- For the log: every buff that came onto you or went off you since the last look.
	if snap.hidden then
		lastBuffs = nil
	else
		if lastBuffs then
			for id, buff in pairs(snap.ids) do
				if not lastBuffs[id] then Log(string.format("buff on: %s (%d)", buff.name, id)) end
			end
			for id, buff in pairs(lastBuffs) do
				if not snap.ids[id] then
					Log(string.format("buff off: %s (%d)%s", buff.name, id,
						buff.left and string.format(", it had %d s left", math.floor(buff.left)) or ""))
				end
			end
		end
		lastBuffs = snap.ids
	end
	for _, step in ipairs(steps) do
		step.state = Watch(step, StateOf(step, snap, hands))
		step.count = ItemCount(step.entry.id)
	end
	-- What just went on, and what dropped off as it did. Two consumables that
	-- knock each other off would otherwise be used in turns for as long as the
	-- bags last: the one used first, which the later one knocked off, is not
	-- used again. One that a consumable before it knocked off (the chili, when
	-- a meal is eaten again) is simply used again after it.
	for i = #landings, 1, -1 do
		if now - landings[i].at > 3 then table.remove(landings, i) end
	end
	for i, step in ipairs(steps) do
		step.order = i
		local before = seenState[step.key]
		local id = step.entry.id
		if seenCount[id] and seenCount[id] ~= step.count then
			Log(string.format("%s: %d -> %d in the bags", step.entry.name, seenCount[id], step.count))
		end
		seenCount[id] = step.count
		if before ~= step.state then
			Log(string.format("%s: %s -> %s%s", step.label, before or "new", step.state,
				step.time and string.format(" (%d s left)", math.floor(step.time)) or ""))
			if before and before ~= "unknown" and (step.state == "done" or step.state == "busy") then
				landings[#landings + 1] = { key = step.key, label = step.label, at = now, order = i }
			end
		end
	end
	for _, step in ipairs(steps) do
		local before, had = seenState[step.key], seenTime[step.key]
		if before == "done" and (step.state == "todo" or step.state == "none") and not step.low
			and (had == nil or had > 10) then
			for _, landed in ipairs(landings) do
				if landed.key ~= step.key and landed.order > step.order then
					clash[step.key] = landed.label
					step.state = "clash"
					watch[step.key] = nil
					Say(string.format("%s dropped off when %s went on: the two do not stack. %s will not be used again "
						.. "- untick one of them.", step.label, landed.label, step.label))
					break
				end
			end
		end
		seenState[step.key], seenTime[step.key] = step.state, step.time
	end

	-- The chili waits for the meal: it is used once no ticked food is still to be eaten or being eaten.
	local nextStep, waiting, sitDown, others, afterFood, meal = nil, nil, nil, false, nil, false
	for _, step in ipairs(steps) do
		if step.entry.eat and (step.state == "todo" or step.state == "wait" or step.state == "busy") then meal = true end
		if step.state == "todo" then
			if step.entry.eat then
				sitDown = sitDown or step
			elseif step.afterFood then
				afterFood = afterFood or step
			elseif not OnCooldown(step.entry.id) then
				nextStep = nextStep or step
			else
				waiting = waiting or step
			end
		elseif step.state == "wait" and not step.entry.eat then
			others = true
		end
	end
	self.steps = steps
	if InCombat() then
		self.next, self.shown = nil, nil       -- the button was emptied when the fight began
		self.cooling, self.settling, coolEnds, settleUntil = nil, nil, nil, nil
	else
		-- While you are casting or applying something the button is empty and shows
		-- what comes after: a press then would be refused, or cut the cast short.
		-- The same for a consumable on cooldown (flasks and elixirs share three
		-- seconds from one to the next): it is shown with the time it has to go,
		-- as on an action button, and a press does nothing until that is over -
		-- mashing the key then uses it the moment it can be used, where a press
		-- before that was refused. And for the moment after a press, until the
		-- game has answered it: the cooldown that press began is not known yet.
		self.shown = nextStep or waiting or (not others and sitDown) or (not meal and afterFood) or nil
		local left, start, duration
		if self.shown and self.shown == waiting then left, start, duration = CooldownOf(waiting.entry.id) end
		self.cooling = left and { start = start, duration = duration } or nil
		coolEnds = left and now + left or nil
		if settleUntil and now >= settleUntil then settleUntil = nil end
		self.settling = settleUntil ~= nil
		self.next = not casting and not self.cooling and not self.settling and self.shown or nil
		SetMacro(self.next and MacroFor(self.next) or "")
	end
	local showing = (self.shown and self.shown.label or "nothing") .. (casting and " (casting: the button is empty)"
		or self.cooling and " (on cooldown: the button is empty)" or "")
	if showing ~= lastNext then
		lastNext = showing
		Log("button: " .. showing .. ((not casting and self.cooling) and string.format(", %.1f s to go of %.1f",
			self.cooling.start + self.cooling.duration - now, self.cooling.duration) or ""))
	end
	self:Paint()
	if ns.Options then ns.Options:Refresh() end
end

function CP:Dirty()
	dirty = true
end

-- Counts of the ticked consumables by state, and whether nothing is left to do.
function CP:Summary()
	local sum = { total = #self.steps, done = 0, todo = 0, none = 0, other = 0 }
	for _, step in ipairs(self.steps) do
		if step.state == "done" or step.state == "busy" then
			sum.done = sum.done + 1
		elseif step.state == "todo" then
			sum.todo = sum.todo + 1
		elseif step.state == "none" then
			sum.none = sum.none + 1
		else
			sum.other = sum.other + 1
		end
	end
	sum.ready = sum.total > 0 and sum.done == sum.total
	return sum
end

local STATE_TEXT = {
	done = "|cff40ff40up|r",
	busy = "|cff40ff40eating|r",
	todo = "|cffffd100to use|r",
	wait = "|cffffd100just used|r",
	none = "|cffff4040none in your bags|r",
	aside = "|cffff8000did not take, left alone|r",
	unknown = "|cff909090cannot tell right now|r",
	noweapon = "|cff909090nothing in that hand|r",
	unfit = "|cff909090does not go on that weapon|r",
}

-- One line per ticked consumable, for the tooltip, the options window and /cuf status.
function CP:Lines()
	local lines = {}
	for _, step in ipairs(self.steps) do
		local text = STATE_TEXT[step.state] or step.state
		local mins = step.left and math.max(1, math.ceil(step.left / 60))
		if step.state == "clash" then
			text = "|cffff8000does not stack with " .. (clash[step.key] or "another") .. ", left alone|r"
		elseif step.state == "todo" and step == (self.next or self.shown) then
			text = step.low and string.format("|cffffd100next|r |cff909090(%d min left)|r", mins) or "|cffffd100next|r"
		elseif step.state == "todo" and step.low then
			text = string.format("|cffffd100running out|r |cff909090(%d min left)|r", mins)
		elseif step.state == "done" and step.low == "none" then
			text = string.format("|cff40ff40up|r |cffff4040(%d min left, none in your bags)|r", mins)
		end
		lines[#lines + 1] = { left = step.label, right = text }
	end
	return lines
end

-- A press with nothing to use: say why, at most every few seconds.
local function Report()
	local now = GetTime()
	if now - lastReport < 3 or not db.chat then return end
	lastReport = now
	if InCombat() then
		Say("not in combat - your buffs cannot be read there.")
		return
	end
	local sum = CP:Summary()
	if sum.total == 0 then
		Say("nothing is ticked yet. /cuf opens the options.")
	elseif sum.ready then
		Say("everything is up.")
	else
		local out = {}
		for _, step in ipairs(CP.steps) do
			if step.state == "none" then out[#out + 1] = step.label end
		end
		if #out > 0 then
			Say("nothing left to use. Not in your bags: " .. table.concat(out, ", ") .. ".")
		else
			Say("nothing to use right now.")
		end
	end
end

-- Runs before every press of either button: notes what the press is about to use.
local clicked
local function AboutToPress()
	pressing = true
	clicked = CP.next
end

-- The game answered the last press with "Item is not ready yet": the item is on a
-- cooldown the addon had not seen (elixirs and flasks share three seconds from
-- one to the next, and the client gives them only once the game has answered
-- the press that began them). That press is not one that failed - three of
-- those set a consumable aside for two minutes, as they did Elixir of Minor
-- Force on 12/21. Where the client now gives the item's cooldown, the button
-- is filled again when that ends (Refresh); where it gives none, the item is
-- pressed again a second later (from the fifth such answer since anything
-- last went off: ten seconds later).
local function NotReady()
	local seen = lastStep and watch[lastStep]
	local now = GetTime()
	notReadyAt = -100
	if castStep and castStep == lastStep then castStep = nil end      -- that press began no cast
	if not seen or seen.usedAt or now - seen.last > 0.5 then return end
	seen.presses = math.max(0, seen.presses - 1)
	if (seen.notReadyAt or -100) < lastUse then seen.notReady = 0 end      -- a shared cooldown began again
	seen.notReady, seen.notReadyAt = (seen.notReady or 0) + 1, now
	-- Where the client gives the item's cooldown, that says when it can be used (see Refresh): nothing more
	-- is waited for. Where it gives none, it is pressed again a second later.
	local told = seen.id and CooldownOf(seen.id)
	local again = told and 0 or (seen.notReady > 4 and COOL_LONG or COOL)
	seen.cool = now + again
	Log(string.format("not ready (%d in a row): %s. The client's cooldown for item %s: %s", seen.notReady,
		told and string.format("on the button again when its cooldown ends, in %.1f s", told)
			or string.format("pressed again in %d s", again),
		tostring(seen.id), seen.id and CooldownRead(seen.id) or "?"))
	settleUntil = nil       -- the game has answered that press
	dirty = true
	if again > 0 and C_Timer and C_Timer.After then C_Timer.After(again + 0.05, function() dirty = true end) end
end

-- Runs after every press of either button.
local function Pressed(self, mouseButton, down)
	pressing = false
	if mouseButton == "RightButton" then
		if not down and ns.Options then ns.Options:Toggle() end
		return
	end
	if self == iconButton and IsShiftKeyDown() then return end       -- that is for moving it; nothing was used
	-- A press comes here twice, going down and coming up: count the one the game acts on.
	local ok, onDown = Call(GetCVarBool, "ActionButtonUseKeyDown")
	onDown = ok and Plain(onDown) and true or false
	if (down and true or false) ~= onDown then
		if GetTime() - notReadyAt < 0.3 then NotReady() end     -- the answer to the half that counted
		return
	end
	local now = GetTime()
	local step = clicked        -- what was on the button as the press came, before anything it set off
	clicked = nil
	lastPress = now
	lastStep = nil
	if not step or InCombat() then
		if not InCombat() and (Casting() or JustCast()) then
			Log("press: nothing, a cast is going")      -- the button is empty until it ends
			return
		end
		if not InCombat() and CP.shown and (CP.cooling or CP.settling) then
			-- the button is empty until the cooldown is over, or the game has answered the press before
			if now - lastIdle > 1 then
				lastIdle = now
				Log(string.format("press: nothing, %s %s", CP.shown.label, CP.cooling
					and string.format("is on cooldown for another %.1f s", CP.cooling.start + CP.cooling.duration - now)
					or "waits for the game's answer to the press before"))
			end
			return
		end
		Log("press: nothing to use")
		Report()
		return
	end
	lastStep = step.key
	castStep = step.slot and step.key or nil
	local seen = watch[step.key]
	Log(string.format("press: %s (item %d, %d in the bags before)%s", step.label, step.entry.id,
		step.count or -1, seen and (", press " .. (seen.presses + 1)) or ""))
	if seen then
		if seen.leftWas == nil then seen.leftWas = step.time end
		seen.presses, seen.last, seen.cool, seen.id = seen.presses + 1, now, nil, step.entry.id
	else
		-- step.count is what was in the bags before this press
		watch[step.key] = { count = step.count or ItemCount(step.entry.id), first = now, last = now, presses = 1,
			id = step.entry.id, leftWas = step.time }
	end
	settleUntil = now + SETTLE      -- what this press began (a cooldown others share) is not known yet
	if now - notReadyAt < 0.3 then NotReady() end
	dirty = true
end

-- ---------------------------------------------------------------------------
-- The buttons
-- ---------------------------------------------------------------------------

-- The button on screen is drawn like the game's own action buttons: their
-- frame, their rounded corners, their pressed and mouse-over looks. The
-- measures are the game's for its 45 wide button, which ours is too.
local SIZE = 45                             -- the button on screen, across: an action button's size
local ART = {
	frame = "UI-HUD-ActionBar-IconFrame",
	down = "UI-HUD-ActionBar-IconFrame-Down",
	over = "UI-HUD-ActionBar-IconFrame-Mouseover",
	mask = "UI-HUD-ActionBar-IconFrame-Mask",
}
local cropItem, cropOwn = 0.07, 0.07        -- how much of a picture's edge is left out: an item's, the addon's own

-- Dresses the button. False when this client has not got that art, and then
-- nothing was changed.
local function Dress(button, backing)
	local info = C_Texture and C_Texture.GetAtlasInfo
	if not info or not button.CreateMaskTexture or not button.Icon.AddMaskTexture then return false end
	for _, atlas in pairs(ART) do
		if not info(atlas) then return false end
	end
	local k = SIZE / 45
	local mask = button:CreateMaskTexture()             -- the rounded corners
	mask:SetAtlas(ART.mask)
	mask:SetPoint("TOPLEFT", -8 * k, 8 * k)
	mask:SetPoint("BOTTOMRIGHT", 8 * k, -8 * k)
	button.Icon:AddMaskTexture(mask)
	backing:ClearAllPoints()
	backing:SetAllPoints()
	backing:SetColorTexture(0.04, 0.04, 0.04, 1)        -- behind the addon's own picture, which has no background
	backing:AddMaskTexture(mask)
	local function Art(atlas, set)
		local texture = button:CreateTexture()
		texture:SetAtlas(atlas)
		set(button, texture)
		texture:ClearAllPoints()
		texture:SetPoint("TOPLEFT")
		texture:SetSize(46 * k, 45 * k)
	end
	Art(ART.frame, button.SetNormalTexture)
	Art(ART.down, button.SetPushedTexture)
	Art(ART.over, button.SetHighlightTexture)
	button.Count:ClearAllPoints()
	button.Count:SetPoint("BOTTOMRIGHT", -4, 4)
	cropItem, cropOwn = 0, 0.03                         -- an item's picture whole, as on the action bars
	return true
end

-- The button's picture is the consumable the next press uses. With nothing
-- left to use it is the addon's own picture, grey in combat.
function CP:Paint()
	if not iconButton then return end
	local icon, count, desaturate = CP.ICON, "", false
	if InCombat() then
		desaturate = true
	elseif self.next or self.shown then
		local step = self.next or self.shown
		icon = CP.ItemIcon(step.entry.id) or CP.ICON
		count = step.count > 1 and tostring(step.count) or ""
	end
	iconButton.Icon:SetTexture(icon)
	local crop = icon == CP.ICON and cropOwn or cropItem
	iconButton.Icon:SetTexCoord(crop, 1 - crop, crop, 1 - crop)
	iconButton.Icon:SetDesaturated(desaturate)
	iconButton.Count:SetText(count)
	-- One that is on cooldown is shown with the time it has to go, as an action button shows it.
	local swipe, cooling = iconButton.Swipe, not InCombat() and self.cooling or nil
	if swipe then
		if cooling then
			if swipe.start ~= cooling.start or swipe.duration ~= cooling.duration then
				swipe.start, swipe.duration = cooling.start, cooling.duration
				pcall(swipe.SetCooldown, swipe, cooling.start, cooling.duration)
			end
		elseif swipe.start then
			swipe.start, swipe.duration = nil, nil
			pcall(swipe.SetCooldown, swipe, 0, 0)
		end
	end
	if GameTooltip:IsOwned(iconButton) then self:ShowTooltip() end
end

function CP:ShowTooltip()
	GameTooltip:SetOwner(iconButton, "ANCHOR_RIGHT")
	GameTooltip:SetText("Consumes Up Forever")
	if InCombat() then
		GameTooltip:AddLine("Does nothing in combat.", 1, 1, 1)
	elseif #self.steps == 0 then
		GameTooltip:AddLine("Nothing is ticked yet.", 1, 1, 1)
	end
	for _, line in ipairs(self:Lines()) do
		GameTooltip:AddDoubleLine(line.left, line.right, 1, 1, 1)
	end
	GameTooltip:AddLine(" ")
	GameTooltip:AddLine("Left-click: use the next one. Right-click: options.", 0.6, 0.6, 0.6)
	if not db.button.locked then
		GameTooltip:AddLine("Shift + left-drag: move it.", 0.6, 0.6, 0.6)
	end
	GameTooltip:Show()
end

local function SavePlace()
	local point, _, relative, x, y = holder:GetPoint(1)
	db.button.point = { point or "CENTER", relative or "CENTER", x or 0, y or 0 }
end

local function Place()
	local at = db.button.point
	holder:ClearAllPoints()
	holder:SetPoint(at[1], UIParent, at[2], at[3], at[4])
end

local function MakeButton(name, parent)
	local button = CreateFrame("Button", name, parent, "SecureActionButtonTemplate")
	button:RegisterForClicks("AnyUp", "AnyDown")
	button:SetAttribute("type1", "macro")
	button:SetAttribute("macrotext", "")
	button:SetScript("PreClick", AboutToPress)
	button:SetScript("PostClick", Pressed)
	return button
end

local function BuildButtons()
	keyButton = MakeButton(KEY_BUTTON, UIParent)
	keyButton:SetSize(1, 1)
	keyButton:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -10, 10)       -- off the screen
	keyButton:EnableMouse(false)

	-- The button on screen sits in a holder, which is what moves when the
	-- button is dragged with Shift held. A Shift + left-click uses nothing.
	holder = CreateFrame("Frame", "ConsumesUpForeverHolder", UIParent)
	holder:SetSize(SIZE, SIZE)
	holder:SetMovable(true)
	holder:SetClampedToScreen(true)
	Place()

	iconButton = MakeButton(ICON_BUTTON, holder)
	iconButton:SetAllPoints(holder)
	iconButton.Icon = iconButton:CreateTexture(nil, "BACKGROUND", nil, 1)      -- under the frame, over the backing
	iconButton.Icon:SetAllPoints()
	local border = iconButton:CreateTexture(nil, "BACKGROUND", nil, 0)
	iconButton.Count = iconButton:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
	local ok, dressed = pcall(Dress, iconButton, border)
	if not (ok and dressed) then
		-- No action button art to be had: a plain dark square, one wider all round.
		cropItem, cropOwn = 0.07, 0.07
		border:ClearAllPoints()
		border:SetPoint("TOPLEFT", -1, 1)
		border:SetPoint("BOTTOMRIGHT", 1, -1)
		border:SetColorTexture(0, 0, 0, 0.8)
		iconButton:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		iconButton.Count:ClearAllPoints()
		iconButton.Count:SetPoint("BOTTOMRIGHT", -2, 2)
	end
	-- The time a consumable on cooldown has to go, drawn over its picture as on an action button.
	local okSwipe, swipe = pcall(CreateFrame, "Cooldown", nil, iconButton, "CooldownFrameTemplate")
	if okSwipe and swipe then
		swipe:ClearAllPoints()
		swipe:SetPoint("TOPLEFT", 3, -3)
		swipe:SetPoint("BOTTOMRIGHT", -3, 3)
		pcall(swipe.SetDrawEdge, swipe, false)
		iconButton.Swipe = swipe
	end
	iconButton:SetScript("OnEnter", function() CP:ShowTooltip() end)
	iconButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

	iconButton:SetAttribute("shift-type1", "none")        -- a type the game has no action for
	iconButton:RegisterForDrag("LeftButton")
	local moving = false
	iconButton:SetScript("OnDragStart", function()
		if db.button.locked or InCombat() or not IsShiftKeyDown() then return end
		moving = true
		holder:StartMoving()
	end)
	iconButton:SetScript("OnDragStop", function()
		if not moving then return end
		moving = false
		holder:StopMovingOrSizing()
		SavePlace()
	end)
end

-- Shows or hides the button on screen as the settings say. Only out of combat.
function CP:ApplyButton()
	if not holder or InCombat() then return false end
	holder:SetShown(db.button.shown)
	return true
end

function CP:SetShown(on)
	db.button.shown = on and true or false
	if not self:ApplyButton() then Say("the button changes when you leave combat.") end
end

function CP:SetLocked(on)
	db.button.locked = on and true or false
end

function CP:ResetPlace()
	if InCombat() then
		Say("can't move the button in combat.")
		return
	end
	db.button.point = { "CENTER", "CENTER", 0, -120 }
	Place()
end

-- ---------------------------------------------------------------------------
-- The minimap button. It goes through LibDataBroker and LibDBIcon, like most
-- addons' do, so it can be dragged round the minimap and is picked up by
-- button collectors. A click opens the options; its tooltip is the list.
-- ---------------------------------------------------------------------------

local function MinimapLibs()
	if not LibStub then return nil end
	return LibStub("LibDataBroker-1.1", true), LibStub("LibDBIcon-1.0", true)
end

local function BuildMinimapButton()
	local broker, buttons = MinimapLibs()
	if not (broker and buttons) or buttons:IsRegistered(MINIMAP_NAME) then return end
	local launcher = broker:NewDataObject(MINIMAP_NAME, {
		type = "launcher",
		text = "Consumes Up Forever",
		icon = CP.ICON,
		-- The glove takes the middle 0.1 - 0.9 of the picture. LibDBIcon shows
		-- a twentieth less on each side than it is given, so this shows 0.08 - 0.92:
		-- the whole glove, as large as the button's picture can be.
		iconCoords = { 0.033, 0.967, 0.033, 0.967 },
		OnClick = function()
			if ns.Options then ns.Options:Toggle() end
		end,
		OnTooltipShow = function(tooltip)
			tooltip:AddLine("Consumes Up Forever")
			local lines = CP:Lines()
			if InCombat() then
				tooltip:AddLine("Does nothing in combat.", 1, 1, 1)
			elseif #lines == 0 then
				tooltip:AddLine("Nothing is ticked yet.", 1, 1, 1)
			end
			for _, line in ipairs(lines) do
				tooltip:AddDoubleLine(line.left, line.right, 1, 1, 1)
			end
			tooltip:AddLine(" ")
			tooltip:AddLine("Click to open the options.", 0.6, 0.6, 0.6)
		end,
	})
	if launcher then buttons:Register(MINIMAP_NAME, launcher, db.minimap) end
end

function CP:MinimapShown()
	return not db.minimap.hide
end

function CP:SetMinimap(on)
	db.minimap.hide = not on
	local _, buttons = MinimapLibs()
	if not (buttons and buttons:IsRegistered(MINIMAP_NAME)) then return end
	if on then buttons:Show(MINIMAP_NAME) else buttons:Hide(MINIMAP_NAME) end
end

-- ---------------------------------------------------------------------------
-- The key
-- ---------------------------------------------------------------------------

function CP:BoundKeyText()
	local key = GetBindingKey(self.BINDING)
	if not key then return nil end
	return GetBindingText(key, nil, true) or key
end

-- Binds a key such as "F", "CTRL-E" or "BUTTON4" to the button; nil clears it.
function CP:Bind(key)
	if InCombat() then
		Say("can't change key bindings in combat.")
		return false
	end
	local first, second = GetBindingKey(self.BINDING)
	if first then SetBinding(first, nil) end
	if second then SetBinding(second, nil) end
	if key then
		key = key:upper()
		local previous = GetBindingAction(key)
		if not SetBinding(key, self.BINDING) then
			Say("couldn't bind " .. key .. ".")
			return false
		end
		if previous and previous ~= "" and previous ~= self.BINDING then
			Say(string.format("%s was bound to %s before.", GetBindingText(key, nil, true) or key,
				GetBindingName and GetBindingName(previous) or previous))
		end
	end
	SaveBindings(GetCurrentBindingSet())
	if key then
		Say("key set to |cffffff00" .. (GetBindingText(key, nil, true) or key) .. "|r.")
	else
		Say("key cleared.")
	end
	if ns.Options then ns.Options:Refresh() end
	return true
end

-- A key set while the addon was still called ConsumePrep comes along.
local function CarryOldKey()
	if InCombat() or GetBindingKey(CP.BINDING) then return end
	local old = "CLICK Consume" .. "PrepButton:LeftButton"
	local first, second = GetBindingKey(old)
	if not first then return end
	SetBinding(first, CP.BINDING)
	if second then SetBinding(second, CP.BINDING) end
	SaveBindings(GetCurrentBindingSet())
end

-- ---------------------------------------------------------------------------
-- Settings, events, commands
-- ---------------------------------------------------------------------------

local function InitDB()
	ConsumesUpForeverDB = type(ConsumesUpForeverDB) == "table" and ConsumesUpForeverDB or {}
	db = ConsumesUpForeverDB
	if type(db.picks) ~= "table" then db.picks = {} end
	if type(db.hands) ~= "table" then db.hands = {} end
	for _, slot in ipairs({ MAIN_HAND, OFF_HAND }) do
		if type(db.hands[slot]) ~= "table" then db.hands[slot] = {} end
	end
	if type(db.button) ~= "table" then db.button = {} end
	if db.button.shown == nil then db.button.shown = true end
	if db.button.locked == nil then db.button.locked = false end
	if type(db.button.point) ~= "table" or #db.button.point ~= 4 then
		db.button.point = { "CENTER", "CENTER", 0, -120 }
	end
	if type(db.minimap) ~= "table" then db.minimap = {} end     -- LibDBIcon keeps the button's place here
	if db.chat == nil then db.chat = true end
	if db.onlyBags == nil then db.onlyBags = false end
	if type(db.early) ~= "number" or db.early < 0 or db.early > CP.EARLY_MAX then db.early = 0 end
	if type(db.log) ~= "table" then db.log = {} end
	-- Drop ticks for consumables a newer list no longer has.
	for id in pairs(db.picks) do
		if not ns.ByID[id] or ns.ByID[id].page == "weapon" then db.picks[id] = nil end
	end
	for _, hand in pairs(db.hands) do
		for kind, id in pairs(hand) do
			local entry = ns.ByID[id]
			if not entry or entry.page ~= "weapon" or KindOf(entry) ~= kind then hand[kind] = nil end
		end
	end
	CP.db = db
end

local frame = CreateFrame("Frame")
local sinceTick = 0

frame:SetScript("OnEvent", function(_, event, arg1, arg2, arg3)
	if event == "ADDON_LOADED" then
		if arg1 ~= ADDON then return end
		BuildIndex()
		InitDB()
	elseif event == "PLAYER_LOGIN" then
		local _, class = UnitClass("player")
		playerClass = Plain(class)
		local okVersion, version = Call(C_AddOns and C_AddOns.GetAddOnMetadata, ADDON, "Version")
		Log(string.format("--- login: version %s, %s, renew early %d min", tostring(okVersion and version or "?"),
			tostring(playerClass), db.early))
		BuildButtons()
		pcall(BuildMinimapButton)
		pcall(CarryOldKey)
		CP:ApplyButton()
		CP:Refresh()
	elseif event == "PLAYER_REGEN_DISABLED" then
		-- The last moment the button can be changed: a fight starts with it empty.
		if keyButton then
			pcall(SetMacro, "")
			CP.next, CP.shown = nil, nil
			CP:Paint()
		end
		Log("combat starts")
	elseif event == "PLAYER_REGEN_ENABLED" then
		Log("combat ends")
		CP:ApplyButton()
		dirty = true
	elseif event == "UI_ERROR_MESSAGE" then
		-- What the game answers a press with: "Item is not ready yet", "Can't do that while moving" ...
		if GetTime() - lastPress < 2 then
			local text = Plain(arg2)
			Log("the game says: " .. tostring(text))
			if text ~= nil and (text == ERR_ITEM_COOLDOWN or text == "Item is not ready yet.") then
				-- (in the middle of a press: PostClick, which knows what the press went to, lays it to that)
				if pressing then notReadyAt = GetTime() else NotReady() end
			elseif not pressing and settleUntil then
				settleUntil = nil       -- the game has answered the press, with something else
				dirty = true
			end
		end
	elseif event == "REPLACE_ENCHANT" then
		Log(string.format("the game asks: replace %s with %s?", tostring(Plain(arg1)), tostring(Plain(arg2))))
	elseif InCombat() then
		return          -- nothing can be read or changed there; the once-a-second look keeps the window right
	elseif event == "BAG_UPDATE_COOLDOWN" then
		settleUntil = nil       -- the game's answer to a press: a cooldown has begun, and the client gives it now
		dirty = true
	elseif event == "UNIT_AURA" or event == "UNIT_INVENTORY_CHANGED" then
		if arg1 == "player" then dirty = true end
	elseif event:sub(1, 14) == "UNIT_SPELLCAST" then
		-- A cast of yours starting or ending: the button empties and fills with it.
		if arg1 ~= "player" then return end
		if event == "UNIT_SPELLCAST_SUCCEEDED" then
			if GetTime() - lastPress < 15 then Log("cast done: spell " .. tostring(Plain(arg3))) end
			-- The cast that the press of a weapon's step began (see Renewed): the item's own spell,
			-- where the client says which that is.
			local seen = castStep and watch[castStep]
			if seen and not seen.castAt then
				local spell, cast = ItemSpell(seen.id), Plain(arg3)
				if spell == nil or cast == nil or spell == cast then
					seen.castAt = GetTime()
					Log("that cast was the press on " .. tostring(castStep))
					castStep = nil
				end
			end
		end
		Casting()
		if event ~= "UNIT_SPELLCAST_START" and event ~= "UNIT_SPELLCAST_CHANNEL_START" then lastCast = GetTime() end
		CP:Refresh()
	else
		dirty = true
	end
end)

-- A change is acted on in the next frame; once a second everything is read
-- again anyway, for what has no event: a weapon's stone running out, an item
-- coming off cooldown, a consumable that did not take.
frame:SetScript("OnUpdate", function(_, elapsed)
	sinceTick = sinceTick + elapsed
	if sinceTick >= 1 then
		sinceTick = 0
		dirty = true
	end
	-- The cooldown of the consumable that is shown has ended, or the wait for the game's answer
	-- to a press: the button is filled in this frame, not at the next look a second on.
	local now = GetTime()
	if (coolEnds and now >= coolEnds) or (settleUntil and now >= settleUntil) then dirty = true end
	if dirty and keyButton then CP:Refresh() end
end)

for _, event in ipairs({ "ADDON_LOADED", "PLAYER_LOGIN", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
	"UNIT_AURA", "UNIT_INVENTORY_CHANGED", "BAG_UPDATE_DELAYED", "PLAYER_EQUIPMENT_CHANGED",
	"BAG_UPDATE_COOLDOWN", "PLAYER_ENTERING_WORLD", "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_STOP",
	"UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED",
	"UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_CHANNEL_STOP", "UI_ERROR_MESSAGE", "REPLACE_ENCHANT" }) do
	pcall(frame.RegisterEvent, frame, event)
end

local function Status()
	CP:Refresh()
	if #CP.steps == 0 then
		Say("nothing is ticked yet. /cuf opens the options.")
		return
	end
	local sum = CP:Summary()
	Say(sum.ready and "everything is up." or string.format("%d of %d up.", sum.done, sum.total))
	for _, line in ipairs(CP:Lines()) do
		print("   " .. line.left .. ": " .. line.right)
	end
end

SLASH_CONSUMESUPFOREVER1 = "/consumesup"
SLASH_CONSUMESUPFOREVER2 = "/cuf"
SlashCmdList.CONSUMESUPFOREVER = function(text)
	local cmd, arg = (text or ""):match("^%s*(%S*)%s*(.-)%s*$")
	cmd = cmd:lower()
	if cmd == "" or cmd == "options" or cmd == "config" then
		if ns.Options then ns.Options:Toggle() end
	elseif cmd == "status" then
		Status()
	elseif cmd == "bind" then
		if arg == "" then
			local key = CP:BoundKeyText()
			Say(key and ("the key is |cffffff00" .. key .. "|r.") or "no key is set. /cuf bind SHIFT-E sets one.")
		else
			CP:Bind(arg)
		end
	elseif cmd == "unbind" then
		CP:Bind(nil)
	elseif cmd == "show" then
		CP:SetShown(true)
	elseif cmd == "hide" then
		CP:SetShown(false)
	elseif cmd == "minimap" then
		CP:SetMinimap(not CP:MinimapShown())
		Say("minimap button " .. (CP:MinimapShown() and "shown." or "hidden."))
	elseif cmd == "log" then
		if arg:lower() == "clear" then
			wipe(db.log)
			Say("log cleared.")
		else
			local log = db.log
			Say(string.format("the last of %d log lines (the whole log is saved at /reload or logout):", #log))
			for i = math.max(1, #log - 29), #log do print("   " .. log[i]) end
		end
	elseif cmd == "early" then
		if tonumber(arg) then CP:SetEarly(tonumber(arg)) end
		local minutes = CP:Early()
		Say(minutes > 0 and string.format("buffs with less than %d min left are renewed.", minutes)
			or string.format("buffs are renewed only once they have run out. /cuf early 5 renews them with less than "
				.. "5 min left (0 to %d).", CP.EARLY_MAX))
	elseif cmd == "lock" then
		CP:SetLocked(true)
	elseif cmd == "unlock" then
		CP:SetLocked(false)
	elseif cmd == "reset" then
		CP:ResetPlace()
	else
		Say("commands:")
		print("   /cuf - the options window, where you tick your consumables")
		print("   /cuf status - what is up and what is not")
		print("   /cuf bind <key> - the key that uses the next consumable (/cuf unbind clears it)")
		print("   /cuf early <minutes> - renews buffs that have less than this left (0 is off)")
		print("   /cuf log - the last of what was pressed and what changed (/cuf log clear empties it)")
		print("   /cuf show, hide - the button on screen")
		print("   /cuf lock, unlock, reset - its place")
		print("   /cuf minimap - shows or hides the minimap button")
	end
end
