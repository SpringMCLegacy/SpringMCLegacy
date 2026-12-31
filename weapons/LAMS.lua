weaponDef = {
	name                    = "Laser AMS",
	
	weaponType              = "BeamLaser",
	explosionGenerator		= "custom:Laser_XSmall",
--	soundHit              	= [[GEN_Pulse_Explode1]],
	-- the sound, and what it destroys: LuaRules/Configs/interception.lua
	burnblow				= true, 	--Bullets explode at range limit.
	collideFriendly			= true,
	noSelfDamage            = true,
	turret                  = true,
	range                   = 750,
	accuracy                = 5,
	tolerance				= 50000,
	areaOfEffect            = 5,
	weaponVelocity          = 2000,
	weaponTimer				= 0.8,
	reloadtime              = 0.015, --0.33, 4000rpm
	size 					= 0.075,
	laserFlareSize			= 0.075,
	thickness				= 0.75,
	coreThickness			= 0.075,
	beamDecay          		= 1,
	beamTime           		= 0.01,
	beamTTL           		= 1,
	minIntensity			= 1,
	rgbcolor				= "1.0 0.4 0.4",
	intensity				= 0.5,
	
	collisionsize = 5,
	interceptor = 2, -- nothing is targetable = 2, so the engine never fires it: game_weapons.lua does
	coverage = 2500,
	interceptsolo = false,
	proximitypriority = -1,
	predictboost = 500,
	
	beamBurst				= true,
	burst 					= 50,
	burstRate				= 0.001,
	cylinderTargeting		= 5,
	allowNonBlockingAim 	= true,
	collideFriendly			= false,
	
	damage = {
		default = 100,--1 DPS
	},
	customparams = {
		cegflare			= "SMALLLASER_MUZZLEFLASH",
		flareonshot			= true,
		turretturnspeed		= 3000,
		elevationspeed		= 5000,
	},

}

-- Laser Anti-Bombardment System, the heavy turret. The engine never fires it: game_weapons.lua aims and draws the
-- beam, see LuaRules/Configs/interception.lua
local LAB = {}
for k, v in pairs(weaponDef) do LAB[k] = v end
LAB.name			= "LAB"
LAB.range			= 1500 -- what it protects, the same as radius in interception.lua
LAB.coverage		= 1500
LAB.thickness		= 9
LAB.coreThickness	= 0.35
LAB.laserFlareSize	= 9
LAB.rgbcolor		= "1.0 0.06 0.03"
LAB.rgbcolor2		= "1.0 0.75 0.7"
LAB.intensity		= 1
LAB.damage			= {default = 1}
LAB.customparams	= {
	cegflare			= "HEAVYLASER_MUZZLEFLASH",
	flareonshot			= true,
}

return lowerkeys({ LAMS = weaponDef, LAB = LAB })