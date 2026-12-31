local AMS = Weapon:New{
	name                    = "AMS",
	weaponType              = "Cannon",
	explosionGenerator    	= "custom:MG_Hit",
--	soundHit              	= [[MG_Hit]],
	-- the sound, and what it destroys: LuaRules/Configs/interception.lua
	burnblow				= false, 	--Bullets explode at range limit.
	collideFriendly			= false,
	noSelfDamage            = true,
	turret                  = true,
	range                   = 750,
	--accuracy                = 100,
	areaOfEffect            = 25,
	weaponVelocity          = 2400,
	reloadtime              = 0.1,
	burst					= 5,
	burstrate				= 0.01,
	--sprayAngle 				= 100,
	size					= 0.5,
	separation				= 1, 		--Distance between each plasma particle.
	stages					= 10, 		--Number of particles used in one plasma shot.
	AlphaDecay				= 0.05, 		--How much a plasma particle is more transparent than the previous particle. 
	rgbcolor				= "1 0.8 0",
	intensity				= 0.9,
	
	collisionsize = 5,
	interceptor = 2, -- nothing is targetable = 2, so the engine never fires it: game_weapons.lua does
	coverage = 750,
	interceptsolo = false,
	proximitypriority = 2000,
	predictboost = 50000,
	damage = {
		default = 1,--1 DPS
	},
	customparams = {
		cegflare			= "MG_MUZZLEFLASH",
		flareonshot			= true,
		projectilelups		= {"amsTracer"},
		weaponclass			= "ams",
    },
}

return lowerkeys({ 
	AMS = AMS,
	HAMS = AMS:New{
		areaOfEffect 	= 50,
		coverage		= 1000,
		range			= 1000,
	},
})