-- Bot Buddy (LuaRules/Gadgets/ai_botBuddy.lua): every number that decides how a Bot Buddy's
-- simulated economy, buildings and army work. Nothing in here touches the player's own C-Bills,
-- tonnage or salvage.
--
-- Metal:   dug up by Extractors on metal spots, stored in the HQ and Silos. Pays for buildings,
--          upgrades and Excavators.
-- C-Bills: made from metal by Refineries. Pay for combat vehicles.
-- Power:   not stored. Every Power Plant adds to the output, everything else uses some. When the
--          output is short, extractors, refineries, factories and repair yards slow down by the
--          same fraction. A Buddy always tries to have powerMargin more than it needs.
--
-- Lists with three values are for a new building, after upgrade 1 and after upgrade 2.

return {
	-- START -------------------------------------------------------------------------------------
	start = {
		metal = 1900,
		cbills = 20000,
		excavators = 2,
		hqDistance = 110, -- gap between the beacon's capture circle and the middle of the HQ
	},
	respawnDelay = 180, -- seconds after losing its last HQ, Factory and Excavator until a Buddy whose
	                    -- team still holds a beacon gets a new HQ and Excavators there. false = never

	-- BUILDINGS ---------------------------------------------------------------------------------
	-- metal = price, time = seconds for one Excavator, power = use in MW (output for the Power Plant),
	-- max = most a Buddy will own, working or not; perBase = that many more for every base after the first
	-- upgradeMetal / upgradeTime = for upgrade 1 and upgrade 2
	buildings = {
		hq = {
			unit = "botbuddy_hq", metal = 1200, time = 80, power = {20, 25, 30}, max = 1,
			upgradeMetal = {600, 1000}, upgradeTime = {45, 60},
			storage = {2500, 3500, 5000},
			perBase = 1,
			defence = {1.0, 1.15, 1.3}, -- how much of its army a Buddy keeps at home around a better HQ
		},
		powerplant = {
			unit = "botbuddy_powerplant", metal = 250, time = 30, power = {100, 160, 240}, max = 14, perBase = 4,
			upgradeMetal = {180, 280}, upgradeTime = {25, 35},
		},
		extractor = {
			unit = "botbuddy_extractor", metal = 160, time = 20, power = {10, 14, 18}, max = 24, perBase = 5,
			upgradeMetal = {130, 220}, upgradeTime = {20, 30},
			rate = {4, 6, 8.5}, -- metal per second
		},
		refinery = {
			unit = "botbuddy_refinery", metal = 300, time = 35, power = {30, 40, 50}, max = 6, perBase = 1,
			upgradeMetal = {220, 350}, upgradeTime = {30, 40},
			rate = {12, 18, 26}, -- metal per second turned into C-Bills
			cbills = {16, 17, 18}, -- C-Bills per unit of metal
		},
		factory = {
			unit = "botbuddy_factory", metal = 450, time = 45, power = {35, 50, 65}, max = 3, perBase = 1,
			upgradeMetal = {450, 800}, upgradeTime = {45, 60},
			speed = {1, 1.2, 1.45}, -- production speed; which vehicles each level can make is under "production"
			exit = "back", -- the side of the model with the roller door
		},
		silo = {
			unit = "botbuddy_silo", metal = 150, time = 20, power = {4, 5, 6}, max = 6, perBase = 1,
			upgradeMetal = {110, 180}, upgradeTime = {20, 30},
			storage = {1500, 2500, 4000},
		},
		yard = {
			unit = "botbuddy_yard", metal = 300, time = 30, power = {20, 28, 36}, max = 2, perBase = 1,
			upgradeMetal = {200, 320}, upgradeTime = {30, 40},
			slots = {2, 3, 4}, -- vehicles repaired at once
			repair = {3, 4.5, 6}, -- percent of full health per second, each
			mechSlots = {1, 1, 2}, -- the players' Mechs repaired at once, next to the vehicles
			mechRepair = {0.5, 0.75, 1.0}, -- percent per second. Lost limbs and ammo stay a job for the Mech Bay
			radius = 170, -- how close a vehicle has to park
		},
		turret = { -- a foundation with one of the standard deployable turrets on it, see "turrets"
			unit = "botbuddy_turret", metal = 260, time = 30, power = {5, 5, 5}, max = 6, perBase = 4,
			upgradeMetal = {}, upgradeTime = {}, -- the model has no upgrades
		},
	},
	powerMargin = 0.2,

	-- BASES -------------------------------------------------------------------------------------
	-- Every beacon its player holds can get a base of its own: first an HQ, then the list below
	bases = {
		max = 5, -- most HQs a Buddy will have...
		total = 24, -- ...and all Buddies in the game together, shared out evenly (at least 2 each)
		after = 3, -- minutes before the first new base
		pause = 60, -- seconds between finishing one HQ and starting on the next
		claim = 1700, -- a beacon with one of our HQs this close has its base already
		build = {"turret", "powerplant", "yard", "factory", "turret", "refinery", "silo", "turret"},
	},

	-- TURRETS -----------------------------------------------------------------------------------
	turrets = {
		units = { -- how likely each one is
			botbuddy_turret_ac10 = 3, botbuddy_turret_ac20 = 2, botbuddy_turret_lpl = 3,
			botbuddy_turret_ppc = 3, botbuddy_turret_lrm = 2, botbuddy_turret_mortar = 2,
		},
		-- these come first: turret number "first" of every base and every so many after that (everyAir = once
		-- enemy aircraft have been seen). A lost one is replaced before anything else is built
		special = {
			{unit = "botbuddy_turret_ac2", first = 2, every = 3, everyAir = 2}, -- against aircraft
			{unit = "botbuddy_turret_ams", first = 6, every = 6, everyAir = 6}, -- against missiles
		},
		perMinute = 0.4, -- how many a Buddy has by now, on top of two
		-- what they are put next to: a higher number gets one sooner. Halved for every turret already there
		protect = {hq = 3, factory = 2.5, refinery = 1.6, powerplant = 1.4, yard = 1.2, silo = 1, extractor = 1.3},
		cover = 480, -- a turret protects what is this close to it
		distance = 230, -- furthest from the building it protects
	},
	baseIncome = {metal = 1.5, cbills = 15}, -- per second while an HQ stands, so nobody is ever stuck at zero
	rich = 50000, -- C-Bills at which refineries stop and the metal goes into the base instead
	spareRefine = 0.35, -- while a building is being saved up for, refineries only get this share of the metal

	-- EXCAVATORS --------------------------------------------------------------------------------
	excavator = {
		unit = "excavator", metal = 220, time = 22,
		min = 2, max = 7, perExtractors = 3, -- one more for every 3 extractors, and one for every base after the first
		park = 18, -- drives up to this far from the edge of the building, so the shovel touches it...
		reach = 24, -- ...and starts work from here
		farReach = 60, -- good enough if something is in the way
		repairRate = 1.2, -- percent per second when patching up a building
		hqTime = 75, -- seconds for the HQ to put one together when there is no Factory left
		fleeTime = 10, -- seconds it runs home for after being shot at
	},

	-- BASE LAYOUT (elmos) -----------------------------------------------------------------------
	layout = {
		gap = 60, -- free ground between two buildings: enough for the widest vehicle
		beaconGap = 40, -- between a beacon's capture circle and a building
		outpostGap = 95, -- between an outpost slot and a building (extractors in a beacon's circle too)
		spotGap = 30, -- keeps other buildings off metal spots
		exitLength = 190, -- kept clear in front of a factory door
		radius = 1600, -- how far from an HQ its base may spread
		edge = 90, -- from the edge of the map
		tilt = 18, -- buildings are turned up to this many degrees off north, east, south or west
		-- how freely the direction is picked: 0 = always towards the enemy, 1 = now and then sideways,
		-- not listed = any of the four
		variety = {factory = 0.8, turret = 0.8},
	},

	-- METAL SPOTS -------------------------------------------------------------------------------
	metalSpots = {
		merge = 110, -- deposits closer together than this count as one spot
		patchCells = 170, -- a deposit with more metal-map cells than this is a field...
		patchSpacing = 380, -- ...and gets one spot every so many elmos
		max = 120,
		perBeacon = 3, -- maps without metal: spots placed around every beacon and start...
		beaconOffset = 190, -- ...this far outside its circle
	},
	contestRatio = 1.25, -- an Extractor may be this much further from home than from an enemy Buddy's home

	-- PRODUCTION --------------------------------------------------------------------------------
	-- What each Factory level can make: everything that used to land at a Vehicle Pad.
	-- weights = how likely each weight class is, vtol = lowest level for VTOLs
	production = {
		{weights = {light = 7, medium = 3}, class = {regular = 82, apc = 9, arty = 9}},
		{weights = {light = 7, medium = 3, heavy = 1}, class = {regular = 72, apc = 10, arty = 10, vtol = 8}},
		{weights = {light = 7, medium = 3, heavy = 1.2, assault = 0.25}, class = {regular = 66, apc = 11, arty = 12, vtol = 11}},
		share = {medium = 0.35, heavy = 0.12, assault = 0.04}, -- never more than this share of the army cap (but always one)
		-- within its weight class one of these is this many times as likely as any other vehicle
		favour = {savannah = 3, skulker = 3, packrat = 3, scorpion = 3, odin = 2, mithras = 2},
		allTerrain = 0.2, -- share of hovers where tracked and wheeled vehicles can reach the enemy as well
		time = 10, timePerPrice = 2.0, -- seconds, and seconds for every 1000 C-Bills of the price
	},
	armyCap = 26, -- most combat vehicles a Buddy keeps (modoption bot_buddy_units)...
	armyTotal = 128, -- ...and all Buddies in the game together, shared out evenly

	-- ARMY --------------------------------------------------------------------------------------
	army = {
		homeGuard = 3, -- vehicles that stay behind
		attackSize = 5, attackGrowth = 0.35, attackMax = 11, -- vehicles in an attack: at first, more per minute, at most
		attackPause = 40, -- seconds between two attacks setting off
		twoProng = 0.4, -- chance that a big enough army attacks from two sides at once
		raidChance = 0.35, raidSize = 3, raidSpeed = 60, -- quick groups (kph and up) that go for extractors
		scoutPause = 100, -- seconds between scouts
		firstAttack = 150, -- seconds before the first attack or raid
		emptyBeacon = 300, -- seconds an enemy beacon with nobody around is left alone after a visit
		retreatRatio = 1.9, -- falls back when the enemies nearby are this much stronger...
		retreatLosses = 0.35, -- ...or this share of the group is all that is left
		repairIdle = 0.85, -- the same for a vehicle that has nothing to do or comes back from a fight
		repairTime = 300, -- seconds it stays near the yard at most
		repairAt = 0.45, repairDone = 0.95, -- health at which a vehicle leaves for the yard / comes back
		alertRadius = 1000, -- enemies this close to a building or a friendly beacon are an attack on it
		defendRange = 4500, -- groups further away than this don't turn round to help
		spread = 420, -- a vehicle this far ahead of its group waits for it
		sight = 1000,
		-- long-range support vehicles (these words in the description) stop and fire once something is in range
		standoff = {
			roles = {"Support", "Artillery", "Sniper"},
			minRange = 1000, -- counts weapons that reach this far
			maxRange = 2400, share = 0.88, -- from this share of their range, but no further away than maxRange
		},
	},

	-- VEHICLE PAD -------------------------------------------------------------------------------
	-- With the modoption bot_buddy off there are no bases: Vehicle Pads (outpost_vehiclePad.lua) deliver the
	-- vehicles and they fight by the "army" settings above, except for these. A pad delivers far less than a
	-- base makes, so its groups are smaller
	padArmy = {
		homeGuard = 1,
		attackSize = 4, attackGrowth = 0.2, attackMax = 9,
		firstAttack = 0,
	},

	-- BALANCE -----------------------------------------------------------------------------------
	-- Two Buddies left alone should keep each other in check. The one that is behind works a bit
	-- faster and the one ahead a bit slower: (enemy strength / own strength) ^ power, within min and max.
	balance = {power = 0.6, min = 0.75, max = 1.4, base = 60},

	-- LOOK --------------------------------------------------------------------------------------
	dust = {effect = "botbuddy_build_dust", every = 8, puffs = 5}, -- frames, puffs each time
}
