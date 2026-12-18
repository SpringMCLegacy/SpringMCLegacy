-- Militia squadron templates for the Vehicle Pad (outpost_vehiclePad.lua)
--
-- squads[techBase][toggle][tier] = list of squadron templates
--   techBase: "is" or "cl" (from gamedata/sidedata.lua)
--   toggle:   0 = Regular, 1 = All Terrain (hovers & VTOLs)
--   tier:     Vehicle Pad level (1 = base, 2 = Heavy Units / Medium Units, 3 = Militia Director / VTOL Units)
--
-- Template fields:
--   name   = shown in debug echoes only
--   weight = relative chance of this squadron being picked within its tier
--   units  = list of slots, each {what, count}
--     what = a chassis name without the side prefix, e.g. "scorpion" (becomes "fs_scorpion")
--            or a pool "@class/weight", e.g. "@regular/heavy", which picks a random unit of that
--            class and weight from the side's own militia list (so house uniques show up)
--   A chassis that the side doesn't have (or that a house variant replaces) falls back to a
--   random unit of the same class & weight from the side's list. If a slot still can't be filled
--   the whole template is skipped for that side.
--
-- refTons[toggle][tier]: the pad's delay is scaled by (squad tonnage / refTons), clamped to
-- [DELAY_SCALE_MIN, DELAY_SCALE_MAX], so heavier squadrons take longer to arrive.

local squads = {
	is = {
		[0] = { -- Regular
			[1] = {
				{name = "Scorpion Recon",   weight = 3, units = {{"scorpion", 2}, {"savannah", 1}}},
				{name = "Skulker Pack",     weight = 2, units = {{"skulker", 3}}},
				{name = "Packrat Raiders",  weight = 2, units = {{"packrat", 2}, {"savannah", 1}}},
				{name = "Fire Team",        weight = 2, units = {{"hunter", 1}, {"skulker", 2}}},
				{name = "Medium Section",   weight = 2, units = {{"@regular/medium", 1}, {"scorpion", 1}}},
				{name = "APC Escort",       weight = 1, units = {{"heavyapc", 1}, {"scorpion", 2}}},
			},
			[2] = {
				{name = "Scorpion Recon",   weight = 2, units = {{"scorpion", 2}, {"savannah", 1}}},
				{name = "Medium Pair",      weight = 2, units = {{"@regular/medium", 2}}},
				{name = "Heavy Escort",     weight = 3, units = {{"@regular/heavy", 1}, {"scorpion", 2}}},
				{name = "Missile Spotter",  weight = 1, units = {{"lrmcarrier", 1}, {"savannah", 1}}},
				{name = "Lone Heavy",       weight = 2, units = {{"@regular/heavy", 1}}},
				{name = "Lone Assault",     weight = 1, units = {{"@regular/assault", 1}}},
			},
			[3] = {
				{name = "Heavy Escort",     weight = 2, units = {{"@regular/heavy", 1}, {"scorpion", 2}}},
				{name = "Heavy Pair",       weight = 2, units = {{"@regular/heavy", 2}}},
				{name = "Lone Assault",     weight = 3, units = {{"@regular/assault", 1}}},
				{name = "Assault and Scout",weight = 2, units = {{"@regular/assault", 1}, {"savannah", 1}}},
				{name = "Artillery Battery",weight = 1, units = {{"ballista", 1}, {"skulker", 2}}},
			},
		},
		[1] = { -- All Terrain
			[1] = {
				{name = "Savannah Swarm",   weight = 3, units = {{"savannah", 4}}},
				{name = "Pegasus Flight",   weight = 2, units = {{"pegasus", 1}, {"savannah", 2}}},
			},
			[2] = {
				{name = "Pegasus Pair",     weight = 2, units = {{"pegasus", 2}}},
				{name = "Ferret Screen",    weight = 2, units = {{"ferret", 2}, {"pegasus", 1}}},
				{name = "Warrior Pair",     weight = 2, units = {{"warrior", 2}}},
				{name = "Savannah Swarm",   weight = 1, units = {{"savannah", 4}}},
			},
			[3] = {
				{name = "Cyrano Pair",      weight = 2, units = {{"cyrano", 2}}},
				{name = "Hawk Moth Pair",   weight = 2, units = {{"hawkmoth", 2}}},
				{name = "Gunship Flight",   weight = 2, units = {{"warrior", 1}, {"ferret", 2}}},
				{name = "Pegasus Pair",     weight = 1, units = {{"pegasus", 2}}},
			},
		},
	},
	cl = { -- Clan militia come in Points of two
		[0] = {
			[1] = {
				{name = "Mithras Point",    weight = 3, units = {{"mithras", 2}}},
				{name = "Odin Point",       weight = 2, units = {{"odin", 2}}},
				{name = "Spotter Point",    weight = 2, units = {{"odin", 1}, {"zorya", 1}}},
				{name = "Medium Point",     weight = 2, units = {{"@regular/medium", 1}, {"odin", 1}}},
			},
			[2] = {
				{name = "Mithras Point",    weight = 1, units = {{"mithras", 2}}},
				{name = "Hunter Point",     weight = 3, units = {{"@regular/heavy", 1}, {"odin", 1}}},
				{name = "Medium Pair",      weight = 2, units = {{"@regular/medium", 2}}},
				{name = "Lone Heavy",       weight = 2, units = {{"@regular/heavy", 1}}},
				{name = "Lone Assault",     weight = 1, units = {{"@regular/assault", 1}}},
			},
			[3] = {
				{name = "Lone Assault",     weight = 3, units = {{"@regular/assault", 1}}},
				{name = "Assault Point",    weight = 2, units = {{"@regular/assault", 1}, {"odin", 1}}},
				{name = "Heavy Point",      weight = 2, units = {{"@regular/heavy", 2}}},
			},
		},
		[1] = {
			[1] = {
				{name = "Hephaestus Point", weight = 1, units = {{"hephaestus", 2}}},
			},
			[2] = {
				{name = "Hephaestus Point", weight = 2, units = {{"hephaestus", 2}}},
				{name = "Donar Point",      weight = 2, units = {{"donar", 2}}},
			},
			[3] = {
				{name = "Lone Epona",       weight = 2, units = {{"epona", 1}}},
				{name = "Donar Point",      weight = 2, units = {{"donar", 2}}},
				{name = "Mixed Point",      weight = 1, units = {{"epona", 1}, {"hephaestus", 1}}},
			},
		},
	},
}

-- Tonnage a squadron of this tier is expected to weigh; a squad at refTons uses the pad's normal delay.
local refTons = {
	[0] = {[1] = 60, [2] = 90, [3] = 110},
	[1] = {[1] = 35, [2] = 50, [3] = 55},
}

return {
	squads = squads,
	refTons = refTons,
	DELAY_SCALE_MIN = 0.75,
	DELAY_SCALE_MAX = 1.5,
}
