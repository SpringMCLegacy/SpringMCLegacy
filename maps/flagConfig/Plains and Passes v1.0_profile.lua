local resources = {
	{
		x = 1508,
		z = 3455,
		feature = nil
	},
	{
		x = 3385,
		z = 1603,
		feature = nil
	},
	{
		x = 6892,
		z = 1595,
		feature = nil
	},
	{
		x = 8778,
		z = 3297,
		feature = nil
	},
	{
		x = 8557,
		z = 6604,
		feature = nil
	},
	{
		x = 6998,
		z = 7822,
		feature = nil
	},
	{
		x = 3642,
		z = 7779,
		feature = nil
	},
	{
		x = 2145,
		z = 6375,
		feature = nil
	},
}

local temps = {
	ambient = 16,
	water = 8,
	weather = { rain = 1, fog = 1, wind = 1, lightning = 0.5 },
}

local starts = {
	[0] = { -- teamID
		x = 619,
		z = 718,
	},
	[1] = { -- teamID
		x = 9673,
		z = 9494,
	},
	[2] = { -- teamID
		x = 9591,
		z = 655,
	},
	[3] = { -- teamID
		x = 649,
		z = 9545,
	},
}

return resources, temps, starts
