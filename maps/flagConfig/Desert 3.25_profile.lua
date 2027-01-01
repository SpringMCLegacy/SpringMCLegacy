local resources = {
	{ -- east plateau
		x =7888,
		z =2305,
		feature = nil,
		radiusmult = 0.5,
		points = 0,
	},
	{ -- west plateau
		x =1261,
		z =4589,
		feature = nil,
		radiusmult = 0.5,
		points = 0,
	},
	{ -- south
		x =3607,
		z =5511,
		feature = nil,
	},
	{ -- north
		x =5532,
		z =1857,
		feature = nil,
	},
	{ -- central basin
		x =4584,
		z =3856,
		feature = nil,
		radiusmult = 1.2,
		points = 6,
	},
}

local temps = {
	ambient = 34,
	water = 18,
	weather = { dust = 2, heat = 2, wind = 1 },
}

local starts = {
	[0] = { -- teamID
		x = 501,
		z = 1020,
		radiusmult = 0.75,
	},
	[1] = { -- teamID
		x = 8954,
		z = 5770,
		radiusmult = 0.75,
	},
}

return resources, temps, starts
