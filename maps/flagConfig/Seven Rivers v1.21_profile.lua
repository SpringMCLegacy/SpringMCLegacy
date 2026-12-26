local resources = {
	{
		x = 5777,
		z = 924,
		feature = nil
	},
	{
		x = 5547,--
		z = 3076,
		feature = nil
	},
	{
		x = 10043,--
		z = 3640,
		feature = nil
	},
	{
		x = 2294,--
		z = 4717,
		feature = nil
	},
	{
		x = 6637,--
		z = 5021,
		feature = nil
	},
	{
		x = 6577,
		z = 7251,
		feature = nil
	},
}

local temps = {
	ambient = 28,
	water = 16,
	weather = { rain = 1, dust, heat = 1, fog = 1 },
}

local starts = {
	[0] = { -- teamID
		x = 2242,
		z = 963,
	},
	[1] = { -- teamID
		x = 10080,
		z = 7237,
	},
	[2] = { -- teamID
		x = 11069,
		z = 447,
	},
	[3] = { -- teamID
		x = 449,
		z = 7528,
	},
}

return resources, temps, starts