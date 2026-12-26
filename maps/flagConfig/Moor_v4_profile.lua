local resources = {
	{
		x = 6112,
		z = 3225,
		feature = nil
	},
	{
		x = 2750,
		z = 5790,
		feature = nil
	},
	{
		x = 5184,
		z = 6338,
		feature = nil
	},
	{
		x = 7162,
		z = 6147,
		feature = nil
	},
	{
		x = 9697,
		z = 5701,
		feature = nil
	},
	{
		x = 5820,
		z = 9470,
		feature = nil
	},
}

local temps = {
	ambient = 16,
	water = 8,
	weather = { fog = 3, rain = 2, wind = 1, lightning = 1 },
}

local starts = {
	[0] = { -- teamID
		x = 3380,
		z = 3400,
	},
	[1] = { -- teamID
		x = 8850,
		z = 9450,
	},
}

return resources, temps, starts
