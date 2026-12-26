local resources = {
	{
		x = 8617,
		z = 2533,
		feature = nil
	},
	{
		x = 9980,
		z = 4056,
		feature = nil
	},
	{
		x = 9442,
		z = 7875,
		feature = nil
	},
	{
		x = 7719,
		z = 10215,
		feature = nil
	},
	{
		x = 5266,
		z = 10895,
		feature = nil
	},
	{
		x = 3010,
		z = 7952,
		feature = nil
	},
	{
		x = 3221,
		z = 3892,
		feature = nil
	},
	{
		x = 4835,
		z = 1887,
		feature = nil
	},
	{
		x = 6182,
		z = 5998,
		feature = nil
	},
}

local temps = {
	ambient = 12,
	water = 4,
	weather = { ash = 1, fog = 1, wind = 1 },
}

local starts = {
	[0] = { -- teamID
		x = 2484,
		z = 1287,
	},
	[1] = { -- teamID
		x = 9928,
		z = 10268,
	},
	[2] = { -- teamID
		x = 10958,
		z = 2440,
	},
	[3] = { -- teamID
		x = 3400,
		z = 10969,
	},
	[4] = { -- teamID
		x = 1876,
		z = 6808,
	},
	[5] = { -- teamID
		x = 9981,
		z = 5972,
	},
	[6] = { -- teamID
		x = 6753,
		z = 1176,
	},
	[7] = { -- teamID
		x = 6326,
		z = 9514,
	},
}

return resources, temps, starts