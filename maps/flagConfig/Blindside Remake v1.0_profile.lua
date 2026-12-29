local resources = {
	{ -- west
		x = 3865,
		z = 3404,
		feature = nil,
	},
	{ -- east
		x = 12792,
		z = 4128,
		feature = nil,
	},
	{ -- southwest
		x = 6288,
		z = 6560,
		feature = nil,
	},
	{ -- northeast
		x = 9044,
		z = 1245,
		feature = nil,
	},
	{ -- northwest
		x = 5866,
		z = 1352,
		feature = nil,
	},
	{ -- southeast
		x = 10932,
		z = 6092,
		feature = nil,
	},
	{ -- mideast
		x = 10600,
		z = 3402,
		feature = nil,
	},
	{ -- midwest
		x = 5972,
		z = 4270,
		feature = nil,
	},
	{ -- mid
		x = 8384,
		z = 4311,
		feature = nil,
		points = 0,
		radiusmult = 1.4,
	},
}

local temps = {
	ambient = -14,
	water = -30,
	weather = { blizzard = 2, snow = 5, wind = 1 },
}

local starts = {
	[0] = { -- teamID 1
		x = 1630,
		z = 3906,
	},
	[1] = { -- teamID 2
		x = 14894,
		z = 2735,
	},
	[2] = { -- teamID 3
		x = 3400,
		z = 6205,
	},
	[3] = { -- teamID 4
		x = 12798,
		z = 1295,
	},
	[4] = { -- teamID 1
		x = 3286,
		z = 1211,
	},
	[5] = { -- teamID 2
		x = 13719,
		z = 6501,
	},
}

local camps = {
	{
		x = 8969,
		z = 6476,
	},
	{
		x = 14704,
		z = 4607,
	},
}

return resources, temps, starts, camps
