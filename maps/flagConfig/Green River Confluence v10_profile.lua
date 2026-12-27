local resources = {
	{
		x = 4165,--Center
		z = 3540,
		feature = nil,
		points = 0,
		radiusmult = 0.75,
	},
	{
		x = 1200,--Outer SW
		z = 6070,
		points = 6,
		feature = nil,
	},
	{
		x = 7400,--Outer E
		z = 5065,
		points = 6,
		feature = nil,
	},
	{
		x = 3575,--Outer N
		z = 1005,
		points = 6,
		feature = nil,
	},
	{
		x = 2225,--Center W
		z = 3605,
		feature = nil,
	},
	{
		x = 5500,--Center NE
		z = 2115,
		feature = nil,
	},
	{
		x = 4800,--Center SE
		z = 5440,
		feature = nil,
	},
}

local temps = {
	ambient = 30,
	water = 18,
	weather = { heat = 2, fog = 0.5, dust = 1 },
}

local starts = {
	[0] = { -- teamID, bottom
		x = 4915,
		z = 7820,
		points = 0,
		radiusmult = 0.75,
	},
	[1] = { -- teamID, top right
		x = 7414,
		z = 922,
		points = 0,
		radiusmult = 0.75,
	},
	[2] = { -- teamID, top left`
		x = 345,
		z = 2025,
		points = 0,
		radiusmult = 0.75,
	},
}

return resources, temps, starts