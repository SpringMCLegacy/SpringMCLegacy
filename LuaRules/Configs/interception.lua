--------------------------------------------------------------------------------
-- How AMS, LAMS and the LAB shoot. Used by LuaRules/Gadgets/game_weapons.lua ("Missile interception").
-- Distances are in elmos, times in game frames (30 a second).
--
-- AMS and LAMS: no dice. A shell or beam that reaches a missile destroys it, so how many of a burst are stopped
-- follows from these numbers, the distance and the angle. LAMS is also AMS with the Laser AMS module.
--   gap         frames between two shots of one gun. The main knob: half the gap stops about twice as many
--   spread      how far a shot can stray, as a part of the distance (0.1 = 10 elmos off at 100). 0 = dead on, but
--               shells still miss missiles that turn or speed up while the shell is in the air
--   radius      a shot this close to a missile hits it
--   arrowRadius, arrowHits       the same for an Arrow IV, a much bigger target, and the hits it takes to bring one down
--   sound, volume, soundGap      soundGap: frames between two plays
-- How far they reach is the weapon's range in weapons/AMS.lua and weapons/LAMS.lua.
--------------------------------------------------------------------------------
return {
	ams = {
		gap = 3, spread = 0.1, radius = 5, arrowRadius = 15, arrowHits = 2,
		sound = "sounds/weapons/ams_fire.wav", volume = 2, soundGap = 20,
	},
	lams = {
		gap = 5, spread = 0.013, radius = 5, arrowRadius = 12, arrowHits = 4,
		sound = "sounds/weapons/spl_fire.wav", volume = 2, soundGap = 13,
	},
	-- Laser Anti-Bombardment System, the heavy turret. It burns one round at a time, then moves on to the next.
	--   radius    rounds that will land this close to the turret are shot at
	--   reach     how far off it can hit a Cruise Missile on its way in
	--   naval, cruise     chance: to destroy it; burn: frames the laser needs for it; height: not
	--             shot at before it has climbed this far above the ground
	--   swing     frames the beam takes from one target to the next
	lab = {
		radius = 1500, reach = 3000, swing = 3,
		naval = {chance = 0.5, burn = 10}, -- Naval AC and Naval PPC rounds from the Orbital Uplink
		cruise = {chance = 0.75, burn = 60, height = 400},
		sound = "sounds/weapons/heavylbl_fire.wav", volume = 5, soundGap = 90,
	},
}
