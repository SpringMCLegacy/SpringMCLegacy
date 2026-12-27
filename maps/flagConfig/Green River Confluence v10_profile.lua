local resources = {
	{
		x = 4165,--Center
		z = 3540,
		feature = nil
	},
	{
		x = 1200,--
		z = 6070,
		feature = nil
	},
	{
		x = 7400,--
		z = 5065,
		feature = nil
	},
	{
		x = 3575,--
		z = 1005,
		feature = nil
	},
	{
		x = 2225,--
		z = 3605,
		feature = nil
	},
	{
		x = 5500,
		z = 2115,
		feature = nil
	},
	{
		x = 4800,
		z = 5440,
		feature = nil
	},
}

local temps = {
	ambient = 18,
	water = 10,
	weather = { heat = 2, fog = 0.5, dust = 1 },
}

local starts = {
	[0] = { -- teamID
		x = 4915,
		z = 7820,
	},
	[1] = { -- teamID
		x = 7414,
		z = 922,
	},
	[2] = { -- teamID
		x = 345,
		z = 2025,
	},
}

return resources, temps, starts