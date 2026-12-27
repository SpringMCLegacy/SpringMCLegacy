local Death_Class = Weapon:New{
	soundHit             	= "GEN_ExplodeDeath",
	impulseBoost			= 0,
	impulseFactor			= 0,
	craterBoost				= 0,
	craterMult				= 0,
}

local MechExplode = Death_Class:New{
	name                    = "Mech Explosion",
	explosionGenerator    	= "custom:MechExplode",
	areaOfEffect            = 100,
	damage = {
		default = 1000,
	},
}

-- Same blast damage as MechExplode, different look
local MechExplode_Light = MechExplode:New{
	explosionGenerator    	= "custom:MechExplode_Light",
}

local MechExplode_Heavy = MechExplode:New{
	explosionGenerator    	= "custom:MechExplode_Heavy",
}

local MechExplode_Assault = MechExplode:New{
	explosionGenerator    	= "custom:MechExplode_Assault",
}

local VehicleExplode_Light = MechExplode:New{
	explosionGenerator    	= "custom:VehicleExplode_Light",
}

local VehicleExplode = MechExplode:New{
	explosionGenerator    	= "custom:VehicleExplode",
}

local AeroExplode = MechExplode:New{
	explosionGenerator    	= "custom:AeroExplode",
}

-- Visual only: turrets, battle armor and landing craft had no death explosion, so these deal
-- no damage to keep the balance as it was
local VisualDeath = Death_Class:New{
	areaOfEffect            = 1,
	damage = {
		default = 0,
	},
}

local TurretExplode = VisualDeath:New{
	explosionGenerator    	= "custom:TurretExplode",
}

local TurretExplode_Heavy = VisualDeath:New{
	explosionGenerator    	= "custom:TurretExplode_Heavy",
}

local DropshipExplode = VisualDeath:New{
	explosionGenerator    	= "custom:DropshipExplode",
}

local InfantryExplode = VisualDeath:New{
	explosionGenerator    	= "custom:InfantryExplode",
	soundHit             	= "GEN_Explode2",
}

local OutpostExplode = Death_Class:New{
	name                    = "Outpost Explosion",
	explosionGenerator    	= "custom:OutpostExplode",
	areaOfEffect            = 200,
	damage = {
		default = 1000,
	},
}

local MeltDown = Death_Class:New{
	name                    = "Fusion Core Meltdown",
	soundHit             	= "Meltdown_Boom",
	explosionGenerator    	= "custom:HE_XXXLarge",
	areaOfEffect            = 500,
	damage = {
		default = 10000,
	},	
	alwaysVisible = true,
}

local DFA = Death_Class:New{
	soundHit             	= "dropship_stomp",
	explosionGenerator    	= "custom:mech_dfa_hit", -- nothing to see: Mech.lua makes the landing dust
	areaOfEffect			= 100,
	edgeEffectiveness 		= 0.98,
	damage = {
		default = 100,
	},	
}

local Mine = Death_Class:New{
	name                    = "Mech Explosion",
	explosionGenerator    	= "custom:HE_large",
	areaOfEffect            = 100, -- has to be sufficiently large to hit unit centre from ground...
	damage = {
		default = 1000,
	},
}

return lowerkeys({ 
	MechExplode = MechExplode,
	MechExplode_Light = MechExplode_Light,
	MechExplode_Heavy = MechExplode_Heavy,
	MechExplode_Assault = MechExplode_Assault,
	VehicleExplode_Light = VehicleExplode_Light,
	VehicleExplode = VehicleExplode,
	AeroExplode = AeroExplode,
	TurretExplode = TurretExplode,
	TurretExplode_Heavy = TurretExplode_Heavy,
	DropshipExplode = DropshipExplode,
	InfantryExplode = InfantryExplode,
	OutpostExplode = OutpostExplode,
	MeltDown = MeltDown,
	DFA = DFA,
	Mine = Mine,
})