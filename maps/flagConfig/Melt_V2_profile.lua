local resources = {
	{
		x = 4130,
		z = 3660,
		feature = nil
	},
	{
		x = 1259,
		z = 3906,
		feature = nil
	},
	{
		x = 6825,
		z = 3855,
		feature = nil
	},
	{
		x = 4049,
		z = 1112,
		feature = nil
	},
	{
		x = 4254,
		z = 6360,
		feature = nil
	},
}

local temps = {
	ambient = -20,
	water = -30, -- no water on Melt
	weather = { blizzard = 2, snow = 1, wind = 1 },
}

return resources, temps