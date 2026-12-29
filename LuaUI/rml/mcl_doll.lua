--------------------------------------------------------------------------------
--  MCL damage display: a still picture of a unit's own model in its resting pose
--  (turrets and outposts: deployed), drawn flat (no perspective). Every damageable
--  part is outlined and coloured by its own HP, everything else by the unit's health.
--  Shared by the Unit Card, the Unit Deck and the Dropship panel (it used to be a
--  section of mcl_gui_unitcard.lua).
--
--      local Doll = VFS.Include("LuaUI/rml/mcl_doll.lua", nil, VFS.ZIP)
--  Every include has its own shaders and textures; call Doll.Free() in Shutdown.
--
--  A unit on the map, in a <texture> element of an RmlUi document:
--    local pic = {}                    one per picture; pic.flat = true for small
--                                      pictures: bold flat shades, no scan lines
--    Doll.Build(pic, unitID)           when the unit changes
--    Doll.UpdateHealth(pic, share, step)  every Update; share = unit health 0..1.
--                                      step (optional): ignore changes under it
--    Doll.Draw(pic, el)                every DrawScreen; redraws only when needed
--    Doll.FreePicture(pic)
--
--  A kind of unit at full health, without needing one on the map:
--    Doll.DefPicture(unitDefID, width, height)
--        returns a texture name, or nil while it isn't ready. Call from DrawScreen.
--        Flat style. Kept per kind and size, a few new ones are drawn per frame.
--    Doll.DefRender(unitDefID, width, height)
--        the same, but drawn like the unitpics: with its own textures, in perspective,
--        from slightly above and 45 degrees to the unit's right, with a white outline.
--    Doll.FreePictures()               frees only these
--
--  Textures are premultiplied, first row at the top, as RmlUi wants them. They can
--  only be drawn inside a draw call-in.
--
--  How it is drawn, in two passes:
--    1. the unit's pieces into a big picture storing part, health, depth and shading
--    2. that into pic.tex, adding outlines, colour and scan lines
--------------------------------------------------------------------------------

local spGetUnitDefID		= Spring.GetUnitDefID
local spGetUnitRulesParam	= Spring.GetUnitRulesParam

local Doll = {}

-- piece that starts a part (it takes its child pieces along) = the part's HP param.
-- wheels are matched by number in PieceParam. A piece whose param the unit doesn't
-- have (e.g. infantry arms) belongs to the body.
local PART_PARAMS = {
	lupperarm	= "limb_hp_left_arm",
	rupperarm	= "limb_hp_right_arm",
	lupperleg	= "limb_hp_left_leg",
	rupperleg	= "limb_hp_right_leg",
	turret		= "limb_hp_turret",
	lwing		= "limb_hp_lwing",
	rwing		= "limb_hp_rwing",
	rotory1		= "limb_hp_rotory1",
	rotory2		= "limb_hp_rotory2",
	trackl		= "limb_hp_trackl",
	trackr		= "limb_hp_trackr",
}
-- seen from above, nose up; everything else is seen from the front
local TOP_VIEW = { vehicle = true, apc = true, vtol = true, aero = true }
local DOLL_SUPERSAMPLE = 3	-- doll.geom texels per pixel, per axis
local DOLL_MARGIN = 0.96	-- share of the picture the unit fills


local DOLL_GEOM_VS = [[
#version 130
uniform vec4 rightAxis;		// model axis pointing right in the picture, w = model units to clip space
uniform vec4 upAxis;
uniform vec4 viewAxis;		// towards the viewer, w = depth scale
uniform vec4 center;		// model point in the middle of the picture, w = 1 for the flat style
uniform vec4 part;			// part number, health 0..1, layer, piece number
out float depth;
out vec3 normal;
void main() {
	// the piece matrix is the whole modelview matrix, so this is model space
	vec3 p = (gl_ModelViewMatrix * gl_Vertex).xyz - center.xyz;
	normal = mat3(gl_ModelViewMatrix) * gl_Normal;
	depth = clamp(0.5 - 0.5 * dot(p, viewAxis.xyz) * viewAxis.w, 0.0, 1.0);
	// 0..1 is in range for both clip space conventions; a higher layer is always nearer
	gl_Position = vec4(dot(p, rightAxis.xyz) * rightAxis.w, dot(p, upAxis.xyz) * upAxis.w,
		(2.0 - part.z + depth) / 3.0 * 0.98 + 0.01, 1.0);
}
]]
local DOLL_GEOM_FS = [[
#version 130
uniform vec4 rightAxis;
uniform vec4 upAxis;
uniform vec4 viewAxis;
uniform vec4 center;
uniform vec4 part;
in float depth;
in vec3 normal;
void main() {
	vec3 n = normalize(normal + vec3(1e-5));
	float facing = abs(dot(n, viewAxis.xyz));
	if (center.w > 0.5) // lit from above
		facing = clamp(0.62 * facing + 0.5 * max(0.0, dot(n, upAxis.xyz)) + 0.12 * dot(n, rightAxis.xyz) + 0.05, 0.0, 1.0);
	gl_FragColor = vec4(part.x, part.y, depth, part.w + 0.9 * facing);
}
]]
local DOLL_VS = [[
#version 130
void main() { gl_Position = gl_Vertex; }
]]
local DOLL_FS = [[
#version 130
#define SS ]] .. DOLL_SUPERSAMPLE .. [[

uniform sampler2D geom;
uniform vec4 look;			// picture height, scan line period, outline width (pixels), 1 = no damage colours
uniform vec4 simple;		// 1 = flat style, depth step that draws a line

ivec2 size;
vec4 Geom(ivec2 p) {
	if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(p, size))) return vec4(0.0);
	return texelFetch(geom, p, 0);
}

void main() {
	size = textureSize(geom, 0);
	// RmlUi has the first texture row at the top, OpenGL at the bottom
	ivec2 corner = ivec2(int(gl_FragCoord.x), int(look.x) - 1 - int(gl_FragCoord.y)) * SS;
	int wide = int(look.z * float(SS) + 0.5);	// outline around a part
	int thin = max(1, wide / 2);				// line between pieces of one part

	// same light and dark rows as the old cutout art
	float scan = 0.62 + 0.22 * sin(6.2831853 * floor(gl_FragCoord.y) / look.y);

	vec4 sum = vec4(0.0);
	for (int sy = 0; sy < SS; sy++)
	for (int sx = 0; sx < SS; sx++) {
		ivec2 p = corner + ivec2(sx, sy);
		vec4 c = Geom(p);
		bool outline = false;
		bool detail = false;
		for (int i = 0; i < 8; i++) {
			ivec2 dir = ivec2[8](ivec2(1,0), ivec2(-1,0), ivec2(0,1), ivec2(0,-1),
				ivec2(1,1), ivec2(-1,1), ivec2(1,-1), ivec2(-1,-1))[i];
			outline = outline || Geom(p + dir * wide).x != c.x || Geom(p + dir * thin).x != c.x;
			vec4 n = Geom(p + dir * thin);
			if (simple.x > 0.5) detail = detail || (n.x > 0.0 && n.z - c.z > simple.y);
			else detail = detail || floor(n.w) != floor(c.w) || n.z - c.z > 0.12;
		}
		if (outline) {
			sum += vec4(0.0, 0.0, 0.0, 1.0);
		} else if (c.x > 0.0 && simple.x > 0.5) {
			// the same green to red as below, but at full brightness and in three flat
			// shades, so it can be read at the size of a stamp
			vec3 colour = c.y < 0.01 ? vec3(0.2) : vec3(1.0 - c.y, c.y, 0.0) / max(c.y, 1.0 - c.y);
			if (c.y >= 0.01) colour = mix(colour, vec3(1.0), 0.18);
			float light = fract(c.w) / 0.9;
			colour *= light > 0.66 ? 0.96 : light > 0.45 ? 0.64 : 0.36;
			if (detail) colour *= 0.25;
			sum += vec4(colour, 1.0);
		} else if (c.x > 0.0) {
			vec3 colour = c.y < 0.01 ? vec3(0.13) : vec3(1.0 - c.y, c.y, 0.0);
			if (look.w > 0.5) colour = vec3(0.62, 0.85, 1.0);
			colour *= scan * (0.65 + 0.6 * fract(c.w) / 0.9);
			if (detail) colour *= 0.35;
			sum += vec4(colour, 1.0);
		}
	}
	gl_FragColor = sum / float(SS * SS);	// premultiplied alpha, as RmlUi blends it
}
]]


--------------------------------------------------------------------------------
-- The style of the unitpics (Doll.DefRender), also in two passes: the textured and lit
-- model into a big picture, then that at its final size with lines and outline added.
--------------------------------------------------------------------------------
local RENDER_YAW	= math.rad(45)	-- camera towards the unit's right
-- share of the unit's width and height that has to fit; the rest runs off the left edge
-- (the tail) and the bottom edge (the feet), as it does in the unitpics
local RENDER_FIT	= {
	vehicle = {0.8, 1}, aero = {0.76, 1},
}
local RENDER_PITCH	= {				-- camera above the horizon
	mech = math.rad(14), vehicle = math.rad(24), aero = math.rad(30),
}
-- All mechs stand before the same camera, so that they can be compared. The lighter ones
-- are enlarged, or an assault mech would be almost twice as tall as a light one.
local MECH_ENLARGE	= {tons = {20, 100}, by = {1.4, 1}}
local MECH_VIEW		= {bottom = 13, top = 82}	-- how much of a mech's height the picture covers, model units
local MECH_DISTANCE	= 170
local RENDER_DISTANCE = 3.2			-- camera distance in unit sizes: smaller = stronger perspective

local RENDER_GEOM_VS = [[
#version 130
uniform vec4 rightAxis;		// w = scale to clip space
uniform vec4 upAxis;
uniform vec4 viewAxis;		// towards the camera, w = its distance
uniform vec4 center;		// what the camera looks at, w = half the unit's depth
uniform vec4 frame;			// middle of the picture on the screen plane
out vec2 uv;
out vec3 normal;
out float depth;
void main() {
	vec3 p = (gl_ModelViewMatrix * gl_Vertex).xyz - center.xyz;
	float d = viewAxis.w - dot(p, viewAxis.xyz);
	float zNear = viewAxis.w - center.w, zFar = viewAxis.w + center.w;
	float b = 0.98 / (1.0 / zNear - 1.0 / zFar);
	uv = gl_MultiTexCoord0.xy;
	normal = mat3(gl_ModelViewMatrix) * gl_Normal;
	depth = (d - zNear) / (zFar - zNear);
	// 0..1 is in range for both clip space conventions
	gl_Position = vec4((dot(p, rightAxis.xyz) - frame.x * d) * rightAxis.w,
		(dot(p, upAxis.xyz) - frame.y * d) * upAxis.w, (0.01 + b / zNear) * d - b, d);
}
]]
local RENDER_GEOM_FS = [[
#version 130
uniform sampler2D skin;
uniform vec4 rightAxis;
uniform vec4 upAxis;
uniform vec4 viewAxis;
uniform vec4 part;			// piece number, 1 = has no texture
in vec2 uv;
in vec3 normal;
in float depth;
void main() {
	vec3 colour = part.y > 0.5 ? vec3(0.4) : texture(skin, uv, -0.7).rgb;
	vec3 n = normalize(normal + vec3(1e-5));
	if (dot(n, viewAxis.xyz) < 0.0) n = -n;
	// light from above and a little left of the camera
	float key = max(0.0, dot(n, normalize(viewAxis.xyz * 0.6 + upAxis.xyz * 0.75 - rightAxis.xyz * 0.25)));
	float sky = 0.5 + 0.5 * dot(n, upAxis.xyz);
	colour *= 0.34 + 0.95 * key + 0.27 * sky;
	vec3 c = floor(clamp(colour, 0.0, 1.0) * 255.0 + 0.5);
	gl_FragColor = vec4(c.r + c.g * 256.0 + c.b * 65536.0, part.x, depth, 1.0);
}
]]
local RENDER_FS = [[
#version 130
#define SS ]] .. DOLL_SUPERSAMPLE .. [[

uniform sampler2D geom;
uniform vec4 look;			// picture height, line width, outline width (pixels), depth step that draws a line

ivec2 size;
vec4 Geom(ivec2 p) {
	if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(p, size))) return vec4(0.0, 0.0, 1.0, 0.0);
	return texelFetch(geom, p, 0);
}
vec3 Colour(float v) {
	return vec3(mod(v, 256.0), mod(floor(v / 256.0), 256.0), floor(v / 65536.0)) / 255.0;
}

void main() {
	size = textureSize(geom, 0);
	ivec2 corner = ivec2(int(gl_FragCoord.x), int(look.x) - 1 - int(gl_FragCoord.y)) * SS;
	float line = look.y * float(SS);
	float wide = look.z * float(SS);

	vec4 sum = vec4(0.0);
	for (int sy = 0; sy < SS; sy++)
	for (int sx = 0; sx < SS; sx++) {
		ivec2 p = corner + ivec2(sx, sy);
		vec4 c = Geom(p);
		if (c.w < 0.5) {
			// around the unit: a black line, the white outline, a soft dark edge
			float gap = 1e3;
			for (int i = 0; i < 24; i++) {
				float a = 6.2831853 * float(i) / 24.0;
				for (int k = 1; k <= 6; k++) {
					float r = float(k) / 6.0 * (line + wide * 1.6);
					if (r < gap && Geom(p + ivec2(round(vec2(cos(a), sin(a)) * r))).w > 0.5) gap = r;
				}
			}
			if (gap <= line) sum += vec4(0.0, 0.0, 0.0, 1.0);
			else if (gap <= line + wide) sum += vec4(1.0);
			else if (gap < 1e2) sum += vec4(0.0, 0.0, 0.0, 0.5);
			continue;
		}
		vec3 colour = Colour(c.x);
		bool edge = false;
		float shade = 0.0;
		for (int i = 0; i < 12; i++) {
			float a = 6.2831853 * float(i) / 12.0;
			vec2 dir = vec2(cos(a), sin(a));
			vec4 n = Geom(p + ivec2(round(dir * line)));
			edge = edge || (n.w > 0.5 && n.z - c.z > look.w);
			// darker next to something that is nearer
			for (int k = 1; k <= 3; k++) {
				vec4 o = Geom(p + ivec2(round(dir * float(k) * 1.3 * float(SS))));
				if (o.w > 0.5) shade += clamp((c.z - o.z - 0.015) * 9.0, 0.0, 1.0) / 36.0;
			}
		}
		colour *= 1.0 - 0.85 * min(1.0, shade * 1.6);
		// more contrast, as the unitpics have
		colour = clamp((colour - 0.42) * 1.25 + 0.47, 0.0, 1.0);
		if (edge) colour *= 0.15;
		sum += vec4(colour, 1.0);
	}
	gl_FragColor = sum / float(SS * SS);	// premultiplied alpha, as RmlUi blends it
}
]]


local function Clamp01(value)
	return math.max(0, math.min(1, value or 0))
end

local shaders				-- { geom, look, uniforms } once compiled, false if that failed
local geoms, geomCount = {}, 0	-- first pass pictures by size, shared by all pictures

local function FreeGeoms()
	for _, tex in pairs(geoms) do gl.DeleteTexture(tex) end
	geoms, geomCount = {}, 0
end

-- Texture for the first pass of a picture. Only used while drawing it, so don't keep it.
local function Geom(pic)
	local key = pic.width .. "x" .. pic.height
	if not geoms[key] then
		if geomCount >= 4 then FreeGeoms() end -- sizes left over from resizing
		geoms[key] = gl.CreateTexture(pic.width * DOLL_SUPERSAMPLE, pic.height * DOLL_SUPERSAMPLE, {
			format = 0x8814, -- GL_RGBA32F
			min_filter = GL.NEAREST, mag_filter = GL.NEAREST,
			wrap_s = GL.CLAMP_TO_EDGE, wrap_t = GL.CLAMP_TO_EDGE,
			fbo = true, fboDepth = true,
		})
		if geoms[key] then geomCount = geomCount + 1 end
	end
	return geoms[key]
end

local function NewTexture(width, height)
	return gl.CreateTexture(width, height, {
		min_filter = GL.NEAREST, mag_filter = GL.NEAREST,
		wrap_s = GL.CLAMP_TO_EDGE, wrap_t = GL.CLAMP_TO_EDGE,
		fbo = true,
	})
end

local function FreePicture(pic)
	for _, name in ipairs({"tex", "oldTex"}) do
		if pic[name] then gl.DeleteTexture(pic[name]) end
		pic[name] = nil
	end
end

-- HP param of the part a piece belongs to, or nil for the body
local function PieceParam(pic, infos, name, wheeled)
	while infos[name] do
		local param = PART_PARAMS[name]
		local wheel = name:match("^wheel(%d+)")
		if wheel and wheeled then
			param = "limb_hp_wheel" .. wheel
		end
		if param and (not pic.unitID or spGetUnitRulesParam(pic.unitID, param)) then return param end
		name = infos[name].parent
	end
end

-- Deployed pose of an outpost: runs the Setup and Deploy of its own animation script
-- (scripts/anims/outposts) in a sandbox where waiting takes no time and every Move,
-- Turn, Hide and Show is only noted down. Upgrades are not part of Deploy, so their
-- parts stay folded. Returns pose[pieceName] = { move, turn, hidden }.
local MAX_SLEEPS = 200 -- ends scripts that loop forever, e.g. the dropzone lights
local function OutpostPose(unitName, numbers)
	local pose = {}
	local function Pose(name)
		pose[name] = pose[name] or { move = {0, 0, 0}, turn = {0, 0, 0} }
		return pose[name]
	end
	local file = "scripts/anims/outposts/" .. (unitName:find("dropzone") and "outpost_dropzone" or unitName) .. ".lua"
	if not VFS.FileExists(file, VFS.ZIP) then return pose end

	-- stands in for Spring, GG and everything else a script may use: can be indexed and
	-- called, and does nothing
	local nothing = setmetatable({}, { __index = function(self) return self end, __call = function() return 0, 0, 0 end })
	local sleeps = 0
	local env = {
		piece = function(...)
			local names = {...}
			for i = 1, #names do names[i] = numbers[names[i]] and names[i] or false end
			return unpack(names)
		end,
		Move = function(name, axis, dest) if name then Pose(name).move[axis] = dest end end,
		Turn = function(name, axis, angle) if name then Pose(name).turn[axis] = angle end end,
		Hide = function(name) if name then Pose(name).hidden = true end end,
		Show = function(name) if name then Pose(name).hidden = false end end,
		Sleep = function()
			sleeps = sleeps + 1
			if sleeps > MAX_SLEEPS then error("endless") end
		end,
		math = setmetatable({ random = function() return 0 end }, { __index = math }),
		pairs = pairs, ipairs = ipairs, tonumber = tonumber, string = string, table = table,
		script = {}, x_axis = 1, y_axis = 2, z_axis = 3,
		-- shared by all of them, from scripts/Outpost.lua
		CRATE_SPEED = 1, base = "base", legs = {}, screws = {}, screwheads = {},
	}
	for i = 1, 4 do
		env.legs[i] = env.piece("leg" .. i)
		env.screws[i] = env.piece("screw" .. i)
		env.screwheads[i] = env.piece("screwhead" .. i)
	end
	setmetatable(env, { __index = function() return nothing end })
	VFS.Include(file, env, VFS.ZIP)
	for _, step in ipairs({"Setup", "Deploy"}) do
		if rawget(env, step) then
			local ok, err = pcall(env[step])
			if not ok and not tostring(err):find("endless") then
				Spring.Echo("[Damage display] deployed pose of " .. unitName .. ": " .. tostring(err))
			end
		end
	end
	return pose
end

-- Deployed pose of a turret, the end of fx() in scripts/Turret.lua: legs folded out,
-- the small ones also standing up on them.
local function TurretPose(cp)
	local large = tonumber(cp.slotcost) == 2
	local pose = {}
	for i = 1, 6 do
		if large then
			pose["leg_" .. i] = { move = {0, 0, 0}, turn = { math.rad(-90), math.rad(-60 * (i - 1) - 30), 0 } }
		else
			local angle = math.rad((i == 1 or i == 4) and -110 or 110)
			pose["leg_" .. i] = { move = {0, 0, 0}, turn = i % 2 == 0 and {0, 0, angle} or {angle, 0, 0} }
		end
		-- heat shield and reentry gear, dropped before landing
		pose["break_" .. i] = { hidden = true }
	end
	if not large then pose.base = { move = {0, 3.5, 0}, turn = {0, 0, 0} } end
	return pose
end

local IDENTITY = {1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  0, 0, 0, 1}

-- Matrices are column-major like gl.MultMatrix wants them. Turn angles apply in the
-- engine's order (y, then x, then z).
local function PieceMatrix(parent, offset, pose)
	local move, turn = pose and pose.move or {0, 0, 0}, pose and pose.turn or {0, 0, 0}
	local cx, sx = math.cos(turn[1]), math.sin(turn[1])
	local cy, sy = math.cos(turn[2]), math.sin(turn[2])
	local cz, sz = math.cos(turn[3]), math.sin(turn[3])
	local own = {
		cy * cz + sy * sx * sz, cx * sz, -sy * cz + cy * sx * sz, 0,
		-cy * sz + sy * sx * cz, cx * cz, sy * sz + cy * sx * cz, 0,
		sy * cx, -sx, cy * cx, 0,
		offset[1] + move[1], offset[2] + move[2], offset[3] + move[3], 1,
	}
	local m = {}
	for column = 0, 3 do
		for row = 1, 4 do
			m[column * 4 + row] = parent[row] * own[column * 4 + 1] + parent[4 + row] * own[column * 4 + 2]
				+ parent[8 + row] * own[column * 4 + 3] + parent[12 + row] * own[column * 4 + 4]
		end
	end
	return m
end

-- Sorts the visible pieces into parts and frames the unit.
-- infos[pieceName] = { parent, offset, min, max, isEmpty }, numbers[pieceName] = number
local function Arrange(pic, ud, infos, numbers)
	local cp = ud.customParams
	local unitType = cp.baseclass
	local pose = {}
	if unitType == "turret" then
		pose = TurretPose(cp)
	elseif unitType == "outpost" then
		pose = OutpostPose(ud.name, numbers)
	end
	-- where each piece sits in the picture
	local matrices = {}
	local function Matrix(name)
		if not infos[name] then return IDENTITY end -- above the root piece
		if not matrices[name] then
			matrices[name] = PieceMatrix(Matrix(infos[name].parent), infos[name].offset, pose[name])
		end
		return matrices[name]
	end
	local top = TOP_VIEW[unitType]
	pic.pieces = {}
	pic.parts = { { health = 1 } } -- [1] is the body
	pic.dirty = true

	local tracked = not cp.wheels and (numbers.trackl or numbers.trackr)
	local partOf = {}
	local mins, maxs = {math.huge, math.huge, math.huge}, {-math.huge, -math.huge, -math.huge}
	for name, info in pairs(infos) do
		-- a tracked vehicle shows its tracks whole, without the road wheels inside them
		local roadWheel = tracked and not pic.render and name:find("^wheel")
		if not info.isEmpty and not roadWheel and not (pose[name] and pose[name].hidden) then
			local m = Matrix(name)
			for axis = 1, 3 do
				local mid, reach = m[12 + axis], 0 -- of the piece's bounding box
				for i = 1, 3 do
					local along = m[(i - 1) * 4 + axis]
					mid = mid + along * (info.min[i] + info.max[i]) / 2
					reach = reach + math.abs(along) * (info.max[i] - info.min[i]) / 2
				end
				mins[axis] = math.min(mins[axis], mid - reach)
				maxs[axis] = math.max(maxs[axis], mid + reach)
			end
			local param = PieceParam(pic, infos, name, cp.wheels)
			local part = 1
			if param then
				if not partOf[param] then
					partOf[param] = #pic.parts + 1
					pic.parts[partOf[param]] = { param = param, health = 1 }
				end
				part = partOf[param]
			end
			-- from above the hull covers wheels and tracks: draw them over it, but
			-- under the turret and rotors
			local layer = 0
			if top and param then
				layer = (param:find("track") or param:find("wheel")) and 1 or param:find("wing") and 0 or 2
			end
			pic.pieces[#pic.pieces + 1] = {
				name = name, number = numbers[name], part = part, layer = layer, matrix = m,
			}
		end
	end
	if #pic.pieces == 0 then mins, maxs = {0, 0, 0}, {0, 0, 0} end -- draws an empty picture
	pic.center, pic.half = {}, {}
	for axis = 1, 3 do
		pic.center[axis] = (mins[axis] + maxs[axis]) / 2
		pic.half[axis] = math.max(1, (maxs[axis] - mins[axis]) / 2)
	end
	-- flat things (vehicle pad, dropzone) are only a line from the front
	top = top or pic.half[2] < pic.half[1] / 4
	pic.right = top and {-1, 0, 0} or {1, 0, 0}
	pic.up = top and {0, 0, 1} or {0, 1, 0}
	pic.view = top and {0, 1, 0} or {0, 0, 1}
end

function Doll.Build(pic, unitID)
	local infos, numbers = {}, Spring.GetUnitPieceMap(unitID) or {}
	for name, number in pairs(numbers) do
		infos[name] = Spring.GetUnitPieceInfo(unitID, number)
	end
	pic.unitID = unitID
	Arrange(pic, UnitDefs[spGetUnitDefID(unitID)], infos, numbers)
end

function Doll.UpdateHealth(pic, unitHealth, step)
	for i, part in ipairs(pic.parts) do
		local health = Clamp01(i == 1 and unitHealth or (spGetUnitRulesParam(pic.unitID, part.param) or 100) / 100)
		-- a destroyed or repaired part always counts, however small the change
		if part.health ~= health and (not step or math.abs(part.health - health) >= step
			or (part.health < 0.01) ~= (health < 0.01) or health == 1) then
			part.health = health
			pic.dirty = true
		end
	end
end

local function Dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end

-- Textures follow the size of the element. The replaced picture is kept until the
-- next draw because RmlUi reads the new src only at its next update. src is set twice:
-- the engine's <texture> element has been seen to stay blank after the first time.
local function SizePicture(pic, el, width, height)
	if pic.resend then
		pic.resend = false
		el:SetAttribute("src", pic.tex)
	end
	if pic.oldTex then
		gl.DeleteTexture(pic.oldTex)
		pic.oldTex = nil
	end
	if pic.tex and pic.width == width and pic.height == height then return true end
	pic.oldTex = pic.tex
	pic.width, pic.height = width, height
	pic.tex = NewTexture(width, height)
	if not (Geom(pic) and pic.tex) then return false end
	el:SetAttribute("src", pic.tex)
	el.style.visibility = "visible"
	pic.resend = true
	pic.dirty = true
	return true
end

local function Shaders()
	if shaders ~= nil then return shaders end
	local geom = gl.CreateShader({ vertex = DOLL_GEOM_VS, fragment = DOLL_GEOM_FS })
	local look = geom and gl.CreateShader({
		vertex = DOLL_VS, fragment = DOLL_FS, uniformInt = { geom = 0 },
	})
	if not look then
		Spring.Echo("[Damage display] shader failed: " .. tostring(gl.GetShaderLog()))
		if geom then gl.DeleteShader(geom) end
		shaders = false
		return false
	end
	shaders = { geom = geom, look = look, uniforms = {} }
	for _, name in ipairs({"rightAxis", "upAxis", "viewAxis", "center", "part"}) do
		shaders.uniforms[name] = gl.GetUniformLocation(geom, name)
	end
	for _, name in ipairs({"look", "simple"}) do
		shaders.uniforms[name] = gl.GetUniformLocation(look, name)
	end
	return shaders
end

-- meshes: triangles by piece number (DefPicture), or nil to draw the unit's own pieces
local function DrawPieces(pic, meshes, scaleX, scaleY)
	local u, r, up, v, c = shaders.uniforms, pic.right, pic.up, pic.view, pic.center
	gl.DepthMask(true)
	gl.Clear(GL.COLOR_BUFFER_BIT, 0, 0, 0, 0)
	gl.Clear(GL.DEPTH_BUFFER_BIT, 1)
	gl.DepthTest(GL.LEQUAL)
	gl.UseShader(shaders.geom)
	gl.Uniform(u.rightAxis, r[1], r[2], r[3], scaleX)
	gl.Uniform(u.upAxis, up[1], up[2], up[3], scaleY)
	gl.Uniform(u.viewAxis, v[1], v[2], v[3], 1 / math.max(pic.half[1], pic.half[2], pic.half[3]))
	gl.Uniform(u.center, c[1], c[2], c[3], pic.flat and 1 or 0)
	for i, piece in ipairs(pic.pieces) do
		gl.Uniform(u.part, piece.part, pic.parts[piece.part].health, piece.layer, i)
		gl.PushMatrix()
		gl.MultMatrix(unpack(piece.matrix))
		if meshes then
			gl.BeginEnd(GL.TRIANGLES, meshes[piece.number])
		else
			gl.UnitPiece(pic.unitID, piece.number)
		end
		gl.PopMatrix()
	end
	gl.UseShader(0)
	gl.DepthTest(false)
	gl.DepthMask(false)
end

-- second pass; plain = no damage colours
local function DrawPicture(pic, plain)
	local u = shaders.uniforms
	local outline = pic.flat and math.max(1, pic.height / 120) or math.max(1, pic.height / 170)
	-- flat style: a line where the depth jumps by 13% of the unit's depth
	local step = pic.flat and 0.13 * math.abs(Dot(pic.half, pic.view)) / math.max(pic.half[1], pic.half[2], pic.half[3]) or 0
	gl.UseShader(shaders.look)
	gl.Uniform(u.look, pic.height, math.max(3, math.floor(pic.height / 57 + 0.5)), outline, plain and 1 or 0)
	gl.Uniform(u.simple, pic.flat and 1 or 0, step, 0, 0)
	gl.Texture(0, Geom(pic))
	gl.TexRect(-1, -1, 1, 1)
	gl.Texture(0, false)
	gl.UseShader(0)
end

local renderShaders			-- like shaders, for the style of the unitpics

local function RenderShaders()
	if renderShaders ~= nil then return renderShaders end
	local geom = gl.CreateShader({ vertex = RENDER_GEOM_VS, fragment = RENDER_GEOM_FS, uniformInt = { skin = 0 } })
	local look = geom and gl.CreateShader({ vertex = DOLL_VS, fragment = RENDER_FS, uniformInt = { geom = 0 } })
	if not look then
		Spring.Echo("[Damage display] unitpic shader failed: " .. tostring(gl.GetShaderLog()))
		if geom then gl.DeleteShader(geom) end
		renderShaders = false
		return false
	end
	renderShaders = { geom = geom, look = look, uniforms = { look = gl.GetUniformLocation(look, "look") } }
	for _, name in ipairs({"rightAxis", "upAxis", "viewAxis", "center", "frame", "part"}) do
		renderShaders.uniforms[name] = gl.GetUniformLocation(geom, name)
	end
	return renderShaders
end

-- Points the camera and fits the unit into the picture
local function AimCamera(pic, unitType, tons, infos)
	local pitch, c = RENDER_PITCH[unitType] or RENDER_PITCH.vehicle, pic.center
	local cy, sy, cp, sp = math.cos(RENDER_YAW), math.sin(RENDER_YAW), math.cos(pitch), math.sin(pitch)
	local r, u, v = {cy, 0, sy}, {sy * sp, cp, -cy * sp}, {-sy * cp, sp, cy * cp}
	pic.right, pic.up, pic.view = r, u, v
	local size = math.sqrt(Dot(pic.half, pic.half))
	pic.distance, pic.reach = size * RENDER_DISTANCE, size * 1.05
	local enlarge
	if unitType == "mech" then
		local range, by = MECH_ENLARGE.tons, MECH_ENLARGE.by
		enlarge = by[1] + (by[2] - by[1]) * Clamp01((tons - range[1]) / (range[2] - range[1]))
		pic.distance = math.max(MECH_DISTANCE / enlarge, size * 1.3)
		-- look at the middle of the view instead of the middle of the mech
		c[2] = c[2] - pic.half[2] + (MECH_VIEW.bottom + MECH_VIEW.top) / 2 / enlarge
		pic.reach = size * 1.6
	end
	local left, right, bottom, top = math.huge, -math.huge, math.huge, -math.huge
	for _, piece in ipairs(pic.pieces) do
		local m, points = piece.matrix, infos[piece.name].points
		for i = 1, #points, 8 do
			local px, py, pz = points[i], points[i + 1], points[i + 2]
			local x = m[1] * px + m[5] * py + m[9] * pz + m[13] - c[1]
			local y = m[2] * px + m[6] * py + m[10] * pz + m[14] - c[2]
			local z = m[3] * px + m[7] * py + m[11] * pz + m[15] - c[3]
			local d = pic.distance - (x * v[1] + y * v[2] + z * v[3])
			local sx, sy = (x * r[1] + y * r[2] + z * r[3]) / d, (x * u[1] + y * u[2] + z * u[3]) / d
			left, right = math.min(left, sx), math.max(right, sx)
			bottom, top = math.min(bottom, sy), math.max(top, sy)
		end
	end
	if left > right then left, right, bottom, top = -1, 1, -1, 1 end
	pic.outline = math.max(1, pic.width / 40)
	local room = 2 * (pic.outline + 2)
	if enlarge then
		pic.scale = (pic.height - room) / (MECH_VIEW.top - MECH_VIEW.bottom) * enlarge * pic.distance
		pic.frameX = (left + right) / 2
		-- in the middle; one that is too tall shows its head and loses its feet
		pic.frameY = math.max((bottom + top) / 2, top - (pic.height - room) / 2 / pic.scale)
		return
	end
	local fit = RENDER_FIT[unitType] or {1, 1}
	pic.scale = math.min((pic.width - room) / (right - left) / fit[1], (pic.height - room) / (top - bottom) / fit[2])
	pic.frameX = math.max((left + right) / 2, right - (pic.width - room) / 2 / pic.scale)
	pic.frameY = math.max((bottom + top) / 2, top - (pic.height - room) / 2 / pic.scale)
end

local function DrawRenderPieces(pic, meshes, texture)
	local u, r, up, v, c = renderShaders.uniforms, pic.right, pic.up, pic.view, pic.center
	gl.DepthMask(true)
	gl.Clear(GL.COLOR_BUFFER_BIT, 0, 0, 1, 0)
	gl.Clear(GL.DEPTH_BUFFER_BIT, 1)
	gl.DepthTest(GL.LEQUAL)
	gl.UseShader(renderShaders.geom)
	if texture then gl.Texture(0, texture) end
	gl.Uniform(u.rightAxis, r[1], r[2], r[3], pic.scale * 2 / pic.width)
	gl.Uniform(u.upAxis, up[1], up[2], up[3], pic.scale * 2 / pic.height)
	gl.Uniform(u.viewAxis, v[1], v[2], v[3], pic.distance)
	gl.Uniform(u.center, c[1], c[2], c[3], pic.reach)
	gl.Uniform(u.frame, pic.frameX, pic.frameY, 0, 0)
	for i, piece in ipairs(pic.pieces) do
		gl.Uniform(u.part, i, texture and 0 or 1, 0, 0)
		gl.PushMatrix()
		gl.MultMatrix(unpack(piece.matrix))
		gl.BeginEnd(GL.TRIANGLES, meshes[piece.number])
		gl.PopMatrix()
	end
	gl.Texture(0, false)
	gl.UseShader(0)
	gl.DepthTest(false)
	gl.DepthMask(false)
end

local function DrawRender(pic)
	gl.UseShader(renderShaders.look)
	gl.Uniform(renderShaders.uniforms.look, pic.height, math.max(0.5, pic.width / 110), pic.outline, 0.045)
	gl.Texture(0, Geom(pic))
	gl.TexRect(-1, -1, 1, 1)
	gl.Texture(0, false)
	gl.UseShader(0)
end

local function Render(pic, meshes)
	-- pixels per model unit
	local halfW, halfH = pic.width / 2 * DOLL_MARGIN, pic.height / 2 * DOLL_MARGIN
	local scale = math.min(halfW / math.abs(Dot(pic.half, pic.right)), halfH / math.abs(Dot(pic.half, pic.up)))
	gl.Blending(false)
	gl.Culling(false)
	gl.RenderToTexture(Geom(pic), DrawPieces, pic, meshes, scale * 2 / pic.width, scale * 2 / pic.height)
	gl.RenderToTexture(pic.tex, DrawPicture, pic)
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
end

function Doll.Draw(pic, el)
	local width, height = math.floor(el.offset_width + 0.5), math.floor(el.offset_height + 0.5)
	if width < 8 or height < 8 then width, height = pic.width or 0, pic.height or 0 end -- not laid out yet
	if pic.failed or width < 8 or height < 8 or not (pic.unitID and spGetUnitDefID(pic.unitID)) then return end
	if not (Shaders() and SizePicture(pic, el, width, height)) then
		pic.failed = true
		return
	end
	if not pic.dirty then return end
	pic.dirty = false
	Render(pic)
end

--------------------------------------------------------------------------------
-- Pictures of a kind of unit. The engine only draws single pieces of units that are
-- on the map, so these read the triangles from the .s3o file.
--------------------------------------------------------------------------------
local NEW_PER_FRAME = 2
local defPictures = {}		-- "unitDefID:width:height" -> pic, false = can't be drawn
local defFrame, defDrawn = -1, 0

local function ReadModel(path)
	local data = VFS.LoadFile(path)
	if not data or data:sub(1, 11) ~= "Spring unit" then return end
	local infos, numbers, meshes = {}, {}, {}
	local function Ints(at, count) return VFS.UnpackU32(data, at + 1, count) end
	local function Floats(at, count) return VFS.UnpackF32(data, at + 1, count) end
	local function Piece(at, parent)
		local head, offset = Ints(at, 10), Floats(at + 40, 3)
		local name = data:sub(head[1] + 1, data:find("\0", head[1] + 1, true) - 1):lower()
		local vertices = head[4] > 0 and Floats(head[5], head[4] * 8) or {}
		-- some models (e.g. all Dervishes) have normals that aren't numbers, gl.Normal
		-- refuses those with an error
		for i = 1, #vertices do
			local value = vertices[i]
			if not (value > -1e6 and value < 1e6) then vertices[i] = 0 end
		end
		local list = head[8] > 0 and Ints(head[9], head[8]) or {}
		local corners = list
		if head[7] == 1 then -- triangle strip, -1 starts a new one
			corners = {}
			for i = 1, #list - 2 do
				if math.max(list[i], list[i + 1], list[i + 2]) < head[4] then
					for k = 0, 2 do corners[#corners + 1] = list[i + k] end
				end
			end
		elseif head[7] == 2 then -- quads
			corners = {}
			for i = 1, #list - 3, 4 do
				for _, k in ipairs({0, 1, 2, 0, 2, 3}) do corners[#corners + 1] = list[i + k] end
			end
		end
		local info = { parent = parent, offset = offset, isEmpty = #corners < 3, points = vertices,
			min = {math.huge, math.huge, math.huge}, max = {-math.huge, -math.huge, -math.huge} }
		for i = 0, head[4] - 1 do
			for axis = 1, 3 do
				local value = vertices[i * 8 + axis]
				info.min[axis], info.max[axis] = math.min(info.min[axis], value), math.max(info.max[axis], value)
			end
		end
		infos[name] = info
		numbers[name] = #meshes + 1
		local function Triangles()
			for _, corner in ipairs(corners) do
				local v = corner * 8
				gl.Normal(vertices[v + 4], vertices[v + 5], vertices[v + 6])
				gl.TexCoord(vertices[v + 7], vertices[v + 8])
				gl.Vertex(vertices[v + 1], vertices[v + 2], vertices[v + 3])
			end
		end
		-- an error must not leave gl.BeginEnd: it would skip the PopMatrix and stop the widget
		meshes[#meshes + 1] = function() pcall(Triangles) end
		if head[2] > 0 then
			for _, child in ipairs(Ints(head[3], head[2])) do Piece(child, name) end
		end
	end
	local root, _, skin = unpack(Ints(36, 3))
	Piece(root, nil)
	skin = skin > 0 and data:sub(skin + 1, (data:find("\0", skin + 1, true) or 0) - 1) or ""
	return infos, numbers, meshes, skin ~= "" and VFS.FileExists("unittextures/" .. skin)
end

local function DefPicture(unitDefID, width, height, render)
	width, height = math.floor(width + 0.5), math.floor(height + 0.5)
	local ud = UnitDefs[unitDefID]
	if not ud or width < 8 or height < 8 then return end
	local key = unitDefID .. ":" .. width .. ":" .. height .. (render and ":render" or "")
	local pic = defPictures[key]
	if pic ~= nil then return pic and pic.tex or nil end

	local frame = Spring.GetDrawFrame()
	if frame ~= defFrame then defFrame, defDrawn = frame, 0 end
	if defDrawn >= NEW_PER_FRAME then return end
	defDrawn = defDrawn + 1
	defPictures[key] = false
	if not (render and RenderShaders() or not render and Shaders()) then return end
	local ok, infos, numbers, meshes, hasTexture = pcall(ReadModel, ud.modelpath or "")
	if not ok then Spring.Echo("[Damage display] can't read " .. tostring(ud.modelpath) .. ": " .. tostring(infos)) end
	if not (ok and infos) then return end
	pic = { width = width, height = height, flat = true, render = render }
	Arrange(pic, ud, infos, numbers)
	pic.tex = NewTexture(width, height)
	if not (pic.tex and Geom(pic)) then
		FreePicture(pic)
		return
	end
	if render then
		AimCamera(pic, ud.customParams.baseclass, tonumber(ud.customParams.tonnage) or 50, infos)
		gl.Blending(false)
		gl.Culling(false)
		gl.RenderToTexture(Geom(pic), DrawRenderPieces, pic, meshes, hasTexture and "%" .. unitDefID .. ":0")
		gl.RenderToTexture(pic.tex, DrawRender, pic)
		gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	else
		Render(pic, meshes)
	end
	defPictures[key] = pic
	return pic.tex
end

function Doll.DefPicture(unitDefID, width, height)
	return DefPicture(unitDefID, width, height)
end

function Doll.DefRender(unitDefID, width, height)
	return DefPicture(unitDefID, width, height, true)
end

function Doll.FreePictures()
	for _, pic in pairs(defPictures) do
		if pic then FreePicture(pic) end
	end
	defPictures = {}
end

-- For pictures whose first pass is drawn by the caller (the Unit Card's target window)
Doll.MARGIN			= DOLL_MARGIN
Doll.Shaders		= Shaders
Doll.SizePicture	= SizePicture
Doll.Geom			= Geom
Doll.DrawPicture	= DrawPicture
Doll.FreePicture	= FreePicture

-- everything but the pictures made with Draw, which their owner frees
function Doll.Free()
	Doll.FreePictures()
	FreeGeoms()
	if shaders then
		gl.DeleteShader(shaders.geom)
		gl.DeleteShader(shaders.look)
	end
	shaders = nil
	if renderShaders then
		gl.DeleteShader(renderShaders.geom)
		gl.DeleteShader(renderShaders.look)
	end
	renderShaders = nil
end

return Doll
