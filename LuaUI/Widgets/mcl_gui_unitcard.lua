function widget:GetInfo()
	return {
		name      = "Unit Card",
		desc      = "Displays unit information.",
		author    = "Smoth + zvero + ChatGPT",
		date      = "Jan, 2014",
		license   = "PD",
		layer     = 5,
		enabled   = true  -- loaded by default?
	}
end

--spring stuffs
local spGetSelectedUnits	= Spring.GetSelectedUnits
local spGetUnitDefID		= Spring.GetUnitDefID
local spGetUnitRulesParam	= Spring.GetUnitRulesParam
local spGetUnitHealth		= Spring.GetUnitHealth
local spGiveOrderToUnit		= Spring.GiveOrderToUnit
local spGetUnitWeaponState	= Spring.GetUnitWeaponState
local spGetGameFrame		= Spring.GetGameFrame
local spGetFrameTimeOffset	= Spring.GetFrameTimeOffset

local darkGreen	= { 0.0, 0.7, 0.0, 1.0}
local white	= { 1.0, 1.0, 1.0, 1.0}
local grey	= { 0.4, 0.4, 0.4, 1.0}
local red	= { 1.0, 0.0, 0.0, 1.0}
local black = { 0.0, 0.0, 0.0, 1.0}
local clear = { 0.0, 0.0, 0.0, 0.0}
local olive = { 0.25, 0.3, 0.1, 1.0}

-- 2026-12: drawn with RmlUi (LuaUI/rml/unit_card.rml) instead of Chili. The
-- weapon reload colours (empty bed / loaded fill per status) now live in that
-- file. Same layout, damage display, heat warning, bars, ammo and weapon toggles.
-- Hold Ctrl and drag the card to move it; the spot is saved.
local RML_FILE   = "LuaUI/rml/unit_card.rml"
local MODEL_NAME = "mcl_unit_card"
local MCLUI, document, model
local savedPositions = {}

local GameConstants = VFS.Include("gamedata/GameConstants.lua", nil, VFS.ZIP)
local ammoTypesInclude = GameConstants.ammoTypes
local ammoTypes = {}
for ammoType, _ in pairs(ammoTypesInclude) do
	ammoTypes[ammoType:lower()] = "ammo_" .. ammoType:lower()
end

local jumpJetsColor	= { 0.3, 0.5, 1.0, 1.0}
local HPColor		= { 0.0, 0.5, 1.0, 1.0}
local XPColor		= white
local heatColorTable		= clear


-- current mech
local currentUnitDefId
local currentUnitType
local currentUnitId
local lastUnitId

local CMD_WEAPON_TOGGLE = Spring.GetGameRulesParam("CMD_WEAPON_TOGGLE")

-- stores all known ammo types for this mech
local ammoNameCache		= {}

local dangerZONE	= false
local phase			= 0

local maxWeaponCount = 32;
local GAME_SPEED = (Game and Game.gameSpeed) or 30

-- because concatination creates strings in mem that can flood the garbage collector
-- we are going to use this lookuptable to mittigate the string building
local weapon_Lookup	= {}

for i=1,maxWeaponCount do
	weapon_Lookup[i] = "weapon_" .. i
end

-------------------------------------------------------------------------------------
-- Function to read string into table
-------------------------------------------------------------------------------------
local function StringToTable(input)
   return loadstring("return " .. (input or "{}"))()
end

-------------------------------------------------------------------------------------
-- Reload helpers
-------------------------------------------------------------------------------------
local function Clamp01(value)
	if value <= 0 then
		return 0
	elseif value >= 1 then
		return 1
	end
	return value
end

local function SafeGetUnitWeaponState(unitID, weaponNum, stateName)
	if not spGetUnitWeaponState then
		return nil
	end

	local ok, value = pcall(spGetUnitWeaponState, unitID, weaponNum, stateName)
	if ok and type(value) == "number" then
		return value
	end

	return nil
end

-- Return the best live estimate of the complete reload cycle in simulation
-- frames. Current Recoil exposes reloadTimeXP as the weapon reload time after
-- the owning unit's reload-speed/experience modifier, in seconds. reloadTime
-- and the static WeaponDef value are retained only as compatibility fallbacks.
local function GetWeaponReloadDurationFrames(unitID, weaponNum, weaponDefID, remainingFrames)
	local candidates = {}

	local reloadTimeXP = SafeGetUnitWeaponState(unitID, weaponNum, "reloadTimeXP")
	if reloadTimeXP and reloadTimeXP > 0 then
		candidates[#candidates + 1] = reloadTimeXP * GAME_SPEED
	end

	local legacyReloadTime = SafeGetUnitWeaponState(unitID, weaponNum, "reloadTime")
	if legacyReloadTime and legacyReloadTime > 0 then
		candidates[#candidates + 1] = legacyReloadTime * GAME_SPEED
	end

	local weaponDef = weaponDefID and WeaponDefs[weaponDefID]
	if weaponDef then
		local staticReload = weaponDef.reloadTime or weaponDef.reloadtime or weaponDef.reload
		if type(staticReload) == "number" and staticReload > 0 then
			candidates[#candidates + 1] = staticReload * GAME_SPEED
		end
	end

	-- A full reload duration cannot be shorter than the amount of reload still
	-- remaining. This also rejects a value if an older engine exposes a field
	-- with different semantics than current Recoil documentation.
	for i = 1, #candidates do
		local frames = candidates[i]
		if frames >= remainingFrames - 1 then
			return math.max(frames, remainingFrames)
		end
	end

	-- Last-resort fallback. This means a weapon first selected midway through a
	-- reload begins at 0%, but still reaches 100% exactly at reloadFrame. On
	-- current Recoil builds the live duration fields above should be available.
	return math.max(remainingFrames, 1)
end

local function GetCurrentFrameTime()
	local gameFrame = spGetGameFrame and spGetGameFrame() or 0

	-- Interpolate between simulation frames when the engine provides a render
	-- offset. Reload readiness itself remains anchored to reloadFrame.
	if spGetFrameTimeOffset then
		local ok, offset = pcall(spGetFrameTimeOffset)
		if ok and type(offset) == "number" then
			gameFrame = gameFrame + offset
		end
	end

	return gameFrame
end

local function GetWeaponReloadProgress(unitID, weaponNum, weaponDefID, gameFrame)
	local reloadFrame = SafeGetUnitWeaponState(unitID, weaponNum, "reloadFrame")

	if not reloadFrame or reloadFrame <= gameFrame then
		return 1
	end

	local remainingFrames = reloadFrame - gameFrame
	local durationFrames = GetWeaponReloadDurationFrames(
		unitID,
		weaponNum,
		weaponDefID,
		remainingFrames
	)

	if not durationFrames or durationFrames <= 0 then
		return 1
	end

	return Clamp01(1 - (remainingFrames / durationFrames))
end

-------------------------------------------------------------------------------------
-- RmlUi helpers
-------------------------------------------------------------------------------------
local function ColorHex(c)
	local function b(v) return math.floor(Clamp01(v or 0) * 255 + 0.5) end
	return string.format("#%02x%02x%02x%02x", b(c[1]), b(c[2]), b(c[3]), b(c[4] == nil and 1 or c[4]))
end
local CLEAR_HEX = ColorHex(clear)

-- write a top-level model value only when it changed
local function Set(key, value)
	if model and model[key] ~= value then
		model[key] = value
	end
end

-------------------------------------------------------------------------------------
-- weapons shown on the card: { [i] = {weaponNum, weaponDefID} }
-------------------------------------------------------------------------------------
-- Model arrays never shrink while the card is open: RmlUi rows bound to an index
-- that just vanished log "Could not get value from data variable" and an empty
-- "image-color: ;" on the frame a unit or team changes. Spare rows get show=false.
local arrayHigh = { weapons = 0, ammo = 0, perks = 0 }
local function PadRows(name, rows, blank)
	local n = #rows
	for i = 1, n do rows[i].show = true end
	if n > arrayHigh[name] then arrayHigh[name] = n end
	for i = n + 1, arrayHigh[name] do rows[i] = blank() end
	return rows
end
local function BlankWeapon() return { show = false, caption = "", status = "disabled", fill = 0, fill_inner = 100 } end
local function BlankAmmo() return { show = false, name = "", pct = 0 } end

local shownWeapons = {}
local weaponRows = {}       -- model rows, rebuilt per unit
local weaponRowsKey         -- change detection for per-frame updates

local function WeaponRowState(unitID, weaponNum, weaponDefID, gameFrame)
	local status = spGetUnitRulesParam(unitID, weapon_Lookup[weaponNum])
	if status ~= "active" and status ~= "disabled" and status ~= "destroyed" then
		status = "disabled"
	end
	local progress
	if status == "destroyed" then
		-- A destroyed weapon has no tactically meaningful reload state.
		progress = 1
	else
		progress = GetWeaponReloadProgress(unitID, weaponNum, weaponDefID, gameFrame)
	end
	-- 0.5% steps: smooth enough, and ready weapons cause no document updates
	local fill = math.floor(progress * 200 + 0.5) / 2
	return status, fill
end

local function UpdateWeaponRows(unitID, gameFrame)
	local changed = false
	for i = 1, #shownWeapons do
		local w = shownWeapons[i]
		local status, fill = WeaponRowState(unitID, w[1], w[2], gameFrame)
		local row = weaponRows[i]
		if row.status ~= status or row.fill ~= fill then
			row.status = status
			row.fill = fill
			row.fill_inner = fill > 0 and (10000 / fill) or 100
			changed = true
		end
	end
	if changed or weaponRowsKey ~= unitID then
		weaponRowsKey = unitID
		model.weapons = weaponRows
	end
end

local function ToggleWeapon(weaponNum)
	if MCLUI and MCLUI.IsMoveMode() then return end -- Ctrl+click moves the card
	if currentUnitId and spGetUnitRulesParam(currentUnitId, weapon_Lookup[weaponNum]) ~= "destroyed" then
		spGiveOrderToUnit(currentUnitId, CMD_WEAPON_TOGGLE, {weaponNum}, {})
		-- weapon status is authoritative on the synced side; Update() will read it
	end
end

-------------------------------------------------------------------------------------
-- Damage display: a still picture of the selected unit's own model in its resting
-- pose (turrets and outposts: deployed), drawn flat (no perspective) with scan lines. Only the damage colours change. Every damageable part is outlined and coloured by its
-- own HP, everything else by the unit's health. Two passes:
--   1. the unit's pieces into doll.geom, storing part, health, depth and shading
--   2. doll.geom into doll.tex, adding outlines, colour and scan lines
-- It is redrawn only when the unit, its damage or the size of the card changes.
-- <texture id="doll-view"> in unit_card.rml shows doll.tex at one texel per pixel.
-------------------------------------------------------------------------------------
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

local doll = {}				-- textures, shaders and the current unit's pieces and parts

local DOLL_GEOM_VS = [[
#version 130
uniform vec4 rightAxis;		// model axis pointing right in the picture, w = model units to clip space
uniform vec4 upAxis;
uniform vec4 viewAxis;		// towards the viewer, w = depth scale
uniform vec4 center;		// model point in the middle of the picture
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
uniform vec4 viewAxis;
uniform vec4 part;
in float depth;
in vec3 normal;
void main() {
	float facing = abs(dot(normalize(normal + vec3(1e-5)), viewAxis.xyz));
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
uniform vec4 look;			// picture height, scan line period, outline width (pixels)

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
			detail = detail || floor(n.w) != floor(c.w) || n.z - c.z > 0.12;
		}
		if (outline) {
			sum += vec4(0.0, 0.0, 0.0, 1.0);
		} else if (c.x > 0.0) {
			vec3 colour = c.y < 0.01 ? vec3(0.13) : vec3(1.0 - c.y, c.y, 0.0);
			colour *= scan * (0.65 + 0.6 * fract(c.w) / 0.9);
			if (detail) colour *= 0.35;
			sum += vec4(colour, 1.0);
		}
	}
	gl_FragColor = sum / float(SS * SS);	// premultiplied alpha, as RmlUi blends it
}
]]

local function FreeDoll()
	for _, name in ipairs({"tex", "geom", "oldTex"}) do
		if doll[name] then gl.DeleteTexture(doll[name]) end
	end
	if doll.geomShader then gl.DeleteShader(doll.geomShader) end
	if doll.shader then gl.DeleteShader(doll.shader) end
	doll = {}
end

-- HP param of the part a piece belongs to, or nil for the body
local function PieceParam(unitID, infos, name)
	while infos[name] do
		local param = PART_PARAMS[name]
		local wheel = name:match("^wheel(%d+)")
		if wheel and doll.wheeled then
			param = "limb_hp_wheel" .. wheel
		end
		if param and spGetUnitRulesParam(unitID, param) then return param end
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
				Spring.Echo("[Unit Card] deployed pose of " .. unitName .. ": " .. tostring(err))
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

-- Collects the unit's visible pieces, sorts them into parts and frames the unit.
local function BuildDoll(unitID, unitType)
	local infos, numbers = {}, Spring.GetUnitPieceMap(unitID) or {}
	for name, number in pairs(numbers) do
		infos[name] = Spring.GetUnitPieceInfo(unitID, number)
	end
	local ud = UnitDefs[spGetUnitDefID(unitID)]
	local cp = ud.customParams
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
	doll.wheeled = cp.wheels
	doll.pieces = {}
	doll.parts = { { health = 1 } } -- [1] is the body
	doll.dirty = true

	local tracked = not cp.wheels and (numbers.trackl or numbers.trackr)
	local partOf = {}
	local mins, maxs = {math.huge, math.huge, math.huge}, {-math.huge, -math.huge, -math.huge}
	for name, info in pairs(infos) do
		-- a tracked vehicle shows its tracks whole, without the road wheels inside them
		local roadWheel = tracked and name:find("^wheel")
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
			local param = PieceParam(unitID, infos, name)
			local part = 1
			if param then
				if not partOf[param] then
					partOf[param] = #doll.parts + 1
					doll.parts[partOf[param]] = { param = param, health = 1 }
				end
				part = partOf[param]
			end
			-- from above the hull covers wheels and tracks: draw them over it, but
			-- under the turret and rotors
			local layer = 0
			if top and param then
				layer = (param:find("track") or param:find("wheel")) and 1 or param:find("wing") and 0 or 2
			end
			doll.pieces[#doll.pieces + 1] = {
				number = numbers[name], part = part, layer = layer, matrix = m,
			}
		end
	end
	if #doll.pieces == 0 then mins, maxs = {0, 0, 0}, {0, 0, 0} end -- draws an empty picture
	doll.center, doll.half = {}, {}
	for axis = 1, 3 do
		doll.center[axis] = (mins[axis] + maxs[axis]) / 2
		doll.half[axis] = math.max(1, (maxs[axis] - mins[axis]) / 2)
	end
	-- flat things (vehicle pad, dropzone) are only a line from the front
	top = top or doll.half[2] < doll.half[1] / 4
	doll.right = top and {-1, 0, 0} or {1, 0, 0}
	doll.up = top and {0, 0, 1} or {0, 1, 0}
	doll.view = top and {0, 1, 0} or {0, 0, 1}
end

local function UpdateDollHealth(unitHealth)
	for i, part in ipairs(doll.parts) do
		local health = i == 1 and unitHealth or (spGetUnitRulesParam(currentUnitId, part.param) or 100) / 100
		health = Clamp01(health)
		if part.health ~= health then
			part.health = health
			doll.dirty = true
		end
	end
end

local function Dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end

-- Textures follow the size of the element. The replaced picture is kept until the
-- next draw because RmlUi reads the new src only at its next update. src is set twice:
-- the engine's <texture> element has been seen to stay blank after the first time.
local function SizeDoll(el, width, height)
	if doll.resend then
		doll.resend = false
		el:SetAttribute("src", doll.tex)
	end
	if doll.oldTex then
		gl.DeleteTexture(doll.oldTex)
		doll.oldTex = nil
	end
	if doll.tex and doll.width == width and doll.height == height then return true end
	if doll.geom then gl.DeleteTexture(doll.geom) end
	doll.oldTex = doll.tex
	doll.width, doll.height = width, height
	doll.geom = gl.CreateTexture(width * DOLL_SUPERSAMPLE, height * DOLL_SUPERSAMPLE, {
		format = 0x8814, -- GL_RGBA32F
		min_filter = GL.NEAREST, mag_filter = GL.NEAREST,
		wrap_s = GL.CLAMP_TO_EDGE, wrap_t = GL.CLAMP_TO_EDGE,
		fbo = true, fboDepth = true,
	})
	doll.tex = gl.CreateTexture(width, height, {
		min_filter = GL.NEAREST, mag_filter = GL.NEAREST,
		wrap_s = GL.CLAMP_TO_EDGE, wrap_t = GL.CLAMP_TO_EDGE,
		fbo = true,
	})
	if not (doll.geom and doll.tex) then return false end
	el:SetAttribute("src", doll.tex)
	el.style.visibility = "visible"
	doll.resend = true
	doll.dirty = true
	return true
end

local function DollShaders()
	if doll.shader then return true end
	doll.geomShader = gl.CreateShader({ vertex = DOLL_GEOM_VS, fragment = DOLL_GEOM_FS })
	doll.shader = doll.geomShader and gl.CreateShader({
		vertex = DOLL_VS, fragment = DOLL_FS, uniformInt = { geom = 0 },
	})
	if not doll.shader then
		Spring.Echo("[Unit Card] damage display shader failed: " .. tostring(gl.GetShaderLog()))
		return false
	end
	doll.uniforms = {}
	for _, name in ipairs({"rightAxis", "upAxis", "viewAxis", "center", "part"}) do
		doll.uniforms[name] = gl.GetUniformLocation(doll.geomShader, name)
	end
	doll.uniforms.look = gl.GetUniformLocation(doll.shader, "look")
	return true
end

local function DrawDollPieces(unitID, scaleX, scaleY)
	local u, r, up, v, c = doll.uniforms, doll.right, doll.up, doll.view, doll.center
	gl.DepthMask(true)
	gl.Clear(GL.COLOR_BUFFER_BIT, 0, 0, 0, 0)
	gl.Clear(GL.DEPTH_BUFFER_BIT, 1)
	gl.DepthTest(GL.LEQUAL)
	gl.UseShader(doll.geomShader)
	gl.Uniform(u.rightAxis, r[1], r[2], r[3], scaleX)
	gl.Uniform(u.upAxis, up[1], up[2], up[3], scaleY)
	gl.Uniform(u.viewAxis, v[1], v[2], v[3], 1 / math.max(doll.half[1], doll.half[2], doll.half[3]))
	gl.Uniform(u.center, c[1], c[2], c[3], 0)
	for i, piece in ipairs(doll.pieces) do
		gl.Uniform(u.part, piece.part, doll.parts[piece.part].health, piece.layer, i)
		gl.PushMatrix()
		gl.MultMatrix(unpack(piece.matrix))
		gl.UnitPiece(unitID, piece.number)
		gl.PopMatrix()
	end
	gl.UseShader(0)
	gl.DepthTest(false)
	gl.DepthMask(false)
end

local function DrawDollPicture()
	gl.UseShader(doll.shader)
	gl.Uniform(doll.uniforms.look, doll.height, math.max(3, math.floor(doll.height / 57 + 0.5)),
		math.max(1, doll.height / 170), 0)
	gl.Texture(0, doll.geom)
	gl.TexRect(-1, -1, 1, 1)
	gl.Texture(0, false)
	gl.UseShader(0)
end

local function DrawDoll()
	local el = document:GetElementById("doll-view")
	local width, height = math.floor(el.offset_width + 0.5), math.floor(el.offset_height + 0.5)
	if doll.failed or width < 8 or height < 8 or not spGetUnitDefID(currentUnitId) then return end
	if not (DollShaders() and SizeDoll(el, width, height)) then
		doll.failed = true
		return
	end
	if not doll.dirty then return end
	doll.dirty = false

	-- pixels per model unit
	local halfW, halfH = width / 2 * DOLL_MARGIN, height / 2 * DOLL_MARGIN
	local scale = math.min(halfW / math.abs(Dot(doll.half, doll.right)), halfH / math.abs(Dot(doll.half, doll.up)))

	gl.Blending(false)
	gl.Culling(false)
	gl.RenderToTexture(doll.geom, DrawDollPieces, currentUnitId, scale * 2 / width, scale * 2 / height)
	gl.RenderToTexture(doll.tex, DrawDollPicture)
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
end

-------------------------------------------------------------------------------------
-- constrols strobing effect used by the heat warning
-------------------------------------------------------------------------------------
local function HeatPulse()
	phase = phase + 0.2
	if dangerZONE == true then -- LANA! LAAAAAAAAAANA!
		local pulseValue = .5+.5*math.sin(phase)
		local inversePulseValue = .5*math.sin(phase/2)
		Set("warning_color", ColorHex({pulseValue, 0,  0, 1}))
		Set("danger_color", ColorHex({(inversePulseValue)+0.5,(0.5*inversePulseValue)+0.5,0,1}))
		Set("danger_text", "DANGER")
	else
		Set("warning_color", CLEAR_HEX)
		Set("danger_text", "")
	end
end

-------------------------------------------------------------------------------------
-- heat, jump, xp and ammo
-------------------------------------------------------------------------------------
-- Status markers under the name: the same icons, order and rules as the ones over
-- mechs (gui_mcl_healthbar.lua shares them as WG.MCLUnitAuras). XP is not in the
-- strip; a perk lights up the XP button on the damage display instead.
-- premultiplied-alpha copies of bitmaps/icons/*.png (RmlUi blends premultiplied)
-------------------------------------------------------------------------------------
local MARKER_DIR = "/LuaUI/rml/skin/icons/"
local markerRows = {} -- one row per marker type, always the same length
local lastMarkersKey
local lastMarkerFrame
local function UpdateMarkers(unitID)
	local auras = WG.MCLUnitAuras
	if not auras then return end
	local active = unitID and auras.Compute(unitID)
	local keyParts = {}
	local i = 0
	for _, auraType in ipairs(auras.order) do
		if auraType ~= "xp" then
			i = i + 1
			local aura = active and active[auraType]
			local show = (aura and aura.value and aura.value > 0) and true or false
			markerRows[i] = { show = show, src = MARKER_DIR .. auraType .. ".png" }
			keyParts[i] = show and "1" or "0"
		end
	end
	local xp = active and active.xp
	local perk = (xp and xp.value and xp.value > 0) and true or false
	local key = table.concat(keyParts) .. (perk and "P" or "")
	if key ~= lastMarkersKey then
		lastMarkersKey = key
		model.markers = markerRows
		model.perk = perk
	end
end

-------------------------------------------------------------------------------------
local lastAmmoKey
local function UpdateStats(health, maxHealth)
	UpdateDollHealth(health / maxHealth)

	Set("jump", math.floor(Clamp01((spGetUnitRulesParam(currentUnitId, "jump_reload_bar") or 0) / 100) * 1000) / 10)
	Set("xp", math.floor(Clamp01((spGetUnitRulesParam(currentUnitId, "perk_xp") or 0) / 100) * 1000) / 10)

	-- update ammo display when units have ammo (bars run 0-100 like Chili's)
	local rows, keyParts = {}, {}
	if ammoNameCache[currentUnitDefId] then
		for k,v in pairs(ammoNameCache[currentUnitDefId])do
			local value = 0
			if ammoTypes[v] then
				value = tonumber(spGetUnitRulesParam(currentUnitId, ammoTypes[v])) or 0
			else
				Spring.Echo("ammo type:", v, "is new, please edit the table ammoTypes in mcl_gui_unitcard.lua")
			end
			local pct = math.max(0, math.min(100, value))
			rows[k] = { name = v, pct = pct }
			keyParts[k] = v .. pct
		end
	end
	local key = table.concat(keyParts, ",")
	if key ~= lastAmmoKey then
		lastAmmoKey = key
		model.ammo = PadRows("ammo", rows, BlankAmmo)
	end

	local heat			= spGetUnitRulesParam(currentUnitId, "heat") or 0
	local excessHeat	= spGetUnitRulesParam(currentUnitId, "excess_heat") or 0

	if heat >10 then
		heatColorTable	= { heat/100, (100-heat)/100, 0, 1}
	else
		heatColorTable	= clear
	end

	dangerZONE = excessHeat > 50
	HeatPulse()

	Set("heat_color", ColorHex(heatColorTable))
	Set("heat", math.floor(math.max(0, math.min(100, heat)) * 10) / 10)
	Set("excess_heat", math.floor(math.max(0, math.min(100, excessHeat)) * 10) / 10)
	if heat > 50 then
		Set("screen_color", ColorHex(heatColorTable))
	else
		Set("screen_color", CLEAR_HEX)
	end
end

-------------------------------------------------------------------------------------
-- Initializes unit stats when the selected unit changes
-------------------------------------------------------------------------------------
local function FillCardStats()
	if currentUnitId and spGetUnitDefID(currentUnitId) then
		local health, maxHealth	= spGetUnitHealth(currentUnitId)
		local currentDef		= UnitDefs[currentUnitDefId]
		local weapons			= currentDef.weapons
		local weaponCount		= #weapons
		if currentDef.customParams.sectorangle then
			weaponCount = weaponCount - 1 -- skip special 'Sight' weapon (last)
		end

		Set("name", UnitDefs[currentUnitDefId].humanName)

		shownWeapons, weaponRows = {}, {}
		for weaponNum = 1, math.min(weaponCount, maxWeaponCount) do
			local weaponUnitDef = weapons[weaponNum]
			local weaponDefID = weaponUnitDef.weaponDef
			shownWeapons[weaponNum] = { weaponNum, weaponDefID }
			weaponRows[weaponNum] = {
				caption = WeaponDefs[weaponDefID].description or "",
				status = "", fill = -1, fill_inner = 100,
			}
		end
		PadRows("weapons", weaponRows, BlankWeapon)
		weaponRowsKey = nil
		UpdateWeaponRows(currentUnitId, GetCurrentFrameTime())

		if health and maxHealth and maxHealth > 0 then
			UpdateStats(health, maxHealth)
		end
	end
end

-------------------------------------------------------------------------------------
-- Init
-------------------------------------------------------------------------------------
-- Card scale: the card is 15% x 35% of the screen at scale 1 and every inner
-- size is in % or em of the card's font-size (10dp), so these three set it all.
local CARD_W, CARD_H, CARD_FONT = 15, 35, 10
local cardScale = 1
local nameFont -- Spring font used to measure the unit name (FitName)
local function SetCardScale(s)
	cardScale = math.max(1, s or 1)
	local card = document and document:GetElementById("card")
	if not card then return end
	card.style.width = string.format("%.3f%%", CARD_W * cardScale)
	card.style.height = string.format("%.3f%%", CARD_H * cardScale)
	card.style["font-size"] = string.format("%.2fdp", CARD_FONT * cardScale)
end

-------------------------------------------------------------------------------------
-- Perk window (#232): the XP button slides it out of the side of the card. Its rows
-- are the mech's own perk commands (unit_perks.lua keeps their name, level text and
-- disabled state up to date), and picking one gives that same command.
-------------------------------------------------------------------------------------
local PERK_W = 30          -- em, same as #perk-window in unit_card.rml
local PERK_SLIDE_TIME = 0.2 -- seconds
local perkCmds = {}        -- [row] = cmdID if it can be bought now, else false
local perksWanted = false  -- open (or opening)
local perkSlide = 0        -- 0 closed .. 1 fully out
local lastPerksKey
local mouseWasDown = false

local function BlankPerk() return { show = false, name = "", level = 0, tip = "", status = "locked", src = "/bitmaps/ui/perks/deadshot.png" } end

local function RefreshPerks()
	local descs = currentUnitType == "mech" and currentUnitId and Spring.GetUnitCmdDescs(currentUnitId)
	local mine = descs and Spring.GetUnitTeam(currentUnitId) == Spring.GetMyTeamID() and not Spring.GetSpectatingState()
	local rows, keyParts = {}, {}
	perkCmds = {}
	for _, desc in ipairs(descs or {}) do
		if desc.action and desc.action:find("^perk") then
			-- names are padded for the order menu, with the level added in brackets
			local text = desc.name:gsub("%s+", " ")
			local trained = text:find("(Trained)", 1, true) ~= nil
			-- the window draws three hexagons: every perk has 3 levels (perk_defs.lua)
			local level = trained and 3 or tonumber(text:match("%((%d+) of")) or 0
			local status = (trained and "trained") or (mine and not desc.disabled and "available") or "locked"
			local i = #rows + 1
			perkCmds[i] = status == "available" and desc.id
			rows[i] = {
				name = text:gsub("%(.-%)", ""):match("^%s*(.-)%s*$"),
				level = level,
				tip = desc.tooltip or "",
				status = status,
				src = "/" .. (desc.texture or "bitmaps/ui/perks/deadshot.png"),
			}
			keyParts[i] = desc.id .. status .. text
		end
	end
	local xp = spGetUnitRulesParam(currentUnitId or -1, "perk_xp") or 0
	Set("perk_button", #rows > 0)
	Set("perk_title", (model.perk and "Perk point available") or ("Pilot perks  XP " .. math.floor(xp) .. "%"))
	local key = table.concat(keyParts, ",")
	if key ~= lastPerksKey then
		lastPerksKey = key
		model.perks = PadRows("perks", rows, BlankPerk)
	end
	return #rows > 0
end

local function ClosePerks(instantly)
	perksWanted = false
	if instantly then
		perkSlide = 0
		Set("perk_open", false)
	end
end

local function TogglePerks()
	if MCLUI.IsMoveMode() then return end -- Ctrl+click moves the card
	if perksWanted then
		ClosePerks()
	elseif RefreshPerks() then
		perksWanted = true
	end
end

local function PickPerk(row)
	if MCLUI.IsMoveMode() or not perksWanted then return end
	local cmdID = perkCmds[row]
	if cmdID and currentUnitId then
		spGiveOrderToUnit(currentUnitId, cmdID, {}, {})
		ClosePerks()
	end
end

-- a press on any MCL panel: close unless it is on the window or its button
local function PerkPanelPress(x, y)
	if not perksWanted or MCLUI.IsMoveMode() then return end
	for _, id in ipairs({"perk-slide", "perk-box"}) do
		local el = document:GetElementById(id)
		if el and x >= el.absolute_left and x <= el.absolute_left + el.offset_width
		and y >= el.absolute_top and y <= el.absolute_top + el.offset_height then
			return
		end
	end
	ClosePerks()
end

local function UpdatePerkSlide(dt)
	-- presses that reach the engine were not on a panel, so they are outside
	local _, _, left, middle, right = Spring.GetMouseState()
	local down = left or middle or right
	if down and not mouseWasDown then ClosePerks() end
	mouseWasDown = down

	local target = perksWanted and 1 or 0
	if perkSlide == target then return end
	local step = (dt or 0) / PERK_SLIDE_TIME
	perkSlide = perksWanted and math.min(1, perkSlide + step) or math.max(0, perkSlide - step)
	local slide = document:GetElementById("perk-slide")
	local width = PERK_W * (1 - (1 - perkSlide) ^ 2) -- ease out
	-- left of the card, or right of it when the card sits too close to the left edge
	local dp = (MCLUI.context and MCLUI.context.dp_ratio) or 1
	local toLeft = document:GetElementById("card").absolute_left >= PERK_W * CARD_FONT * cardScale * dp
	slide:SetClass("right", not toLeft)
	slide.style.left = toLeft and "auto" or "100%"
	slide.style.right = toLeft and "100%" or "auto"
	slide.style.width = string.format("%.2fem", width)
	Set("perk_open", perkSlide > 0)
end

function widget:Initialize()
	local tempAmmoTable	= {}
	for unitDefId, unitDef in pairs(UnitDefs)do
		if unitDef.customParams and unitDef.customParams.maxammo then
			tempAmmoTable[unitDefId] =	StringToTable(unitDef.customParams.maxammo)
		end
	end

	for unitDefId,_ in pairs(UnitDefs)do
		local counter = 1
		--not all units may have ammo ratings
		if tempAmmoTable[unitDefId] then
			ammoNameCache[unitDefId] = {}
			for k,v in pairs(tempAmmoTable[unitDefId])do
				ammoNameCache[unitDefId][counter] = k
				counter = counter+1
			end
		end
	end

	MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
	if not MCLUI then
		Spring.Echo("[Unit Card] RmlUi is not available")
		widgetHandler:RemoveWidget()
		return
	end

	document, model = MCLUI.LoadDocument(RML_FILE, {
		name = MODEL_NAME,
		data = {
			visible = false,
			name = "No Mech Selected",
			screen_color = CLEAR_HEX,
			warning_color = CLEAR_HEX,
			danger_color = CLEAR_HEX,
			danger_text = "",
			weapons = {},
			heat = 0, heat_color = CLEAR_HEX, excess_heat = 0,
			jump = 0, xp = 0,
			ammo = {},
			markers = {}, perk = false,
			perks = {}, perk_button = false, perk_open = false, perk_title = "",
			toggle_perks = function() TogglePerks() end,
			pick_perk = function(event, index) PickPerk((tonumber(index) or -1) + 1) end,
			toggle_weapon = function(event, index)
				local row = shownWeapons[(tonumber(index) or -1) + 1]
				if row then ToggleWeapon(row[1]) end
			end,
		},
	})
	if not document then
		widgetHandler:RemoveWidget()
		return
	end
	local card = document:GetElementById("card")
	MCLUI.OnPanelPress("unit_card_perks", PerkPanelPress)
	MCLUI.MakeDraggable(card, savedPositions, "card")
	-- Ctrl + corner grips scale the whole card; its normal size is the minimum
	SetCardScale(tonumber(savedPositions.card_scale) or 1)
	MCLUI.MakeResizable(card, {
			tl = document:GetElementById("grip-tl"), tr = document:GetElementById("grip-tr"),
			bl = document:GetElementById("grip-bl"), br = document:GetElementById("grip-br"),
		},
		function() return cardScale end, SetCardScale, savedPositions, "card")
end

local function ShowCard(show)
	Set("visible", show)
end

-- Where the weapon-group buttons go: the strip above the weapon list. Returns
-- left, top, width, height in pixels, or nil while the card is hidden.
-- Used by mcl_gui_shooter_weapon_groups.lua so the buttons move with the card.
local function GroupSlotRect()
	if not (document and model and model.visible) then return nil end
	local slot = document:GetElementById("wg-slot")
	if not slot or slot.offset_width <= 0 then return nil end
	return slot.absolute_left, slot.absolute_top, slot.offset_width, slot.offset_height, cardScale
end
WG.MCLUnitCardGroupSlot = GroupSlotRect

function widget:Shutdown()
	WG.MCLUnitCardGroupSlot = nil
	if nameFont then gl.DeleteFont(nameFont) nameFont = nil end
	if MCLUI then
		MCLUI.OnPanelPress("unit_card_perks", nil)
		MCLUI.CloseDocument(document, model and MODEL_NAME)
	end
	document, model = nil, nil
	FreeDoll()
end

function widget:GetConfigData()
	return { positions = savedPositions }
end

function widget:SetConfigData(data)
	if type(data) == "table" and type(data.positions) == "table" then
		savedPositions = data.positions
	end
end

function widget:ViewResize()
	if MCLUI then MCLUI.UpdateScale() end
end

-------------------------------------------------------------------------------------
-- update
-------------------------------------------------------------------------------------
-- 2026-12 (Aidan): the unit name always fits the card. Reading the laid-out
-- width back from RmlUi lags behind style changes (sizes jittered), so the
-- text is measured with the same font through Spring's font engine instead:
-- width = GetTextWidth(name) * font px. Recomputed only when the name, the
-- card scale or the screen changes. NAME_EM matches #name in unit_card.rml.
local NAME_EM = 2.2
local NAME_ROOM = 0.85 -- share of the card width the name may use
local nameKey
local function FitName()
	local nameEl = document:GetElementById("name")
	if not nameEl then return end
	local name = tostring(model.name or "")
	local vsx = Spring.GetViewGeometry()
	local dp = (MCLUI.context and MCLUI.context.dp_ratio) or 1
	local key = name .. "|" .. cardScale .. "|" .. vsx .. "|" .. dp
	if key == nameKey then return end
	if not nameFont then
		nameFont = gl.LoadFont("LuaUI/Fonts/bt_oldstyle.ttf", 32, 0, 0)
		if not nameFont then return end
	end
	nameKey = key
	local namePx = NAME_EM * CARD_FONT * cardScale * dp
	local textW = nameFont:GetTextWidth(name) * namePx
	local room = vsx * CARD_W * cardScale / 100 * NAME_ROOM
	local fit = (textW > room and textW > 0) and (room / textW) or 1
	nameEl.style["font-size"] = string.format("%.3fem", NAME_EM * fit)
end

function widget:Update(s)
	if not model then return end
	MCLUI.Poll()
	FitName()
	UpdatePerkSlide(s)

	local health, maxHealth

	--if we have anything selected
	local currentUnits = spGetSelectedUnits()
	--if we have only 1 unit selected
	--if #currentUnits == 1 then
	--	WG.currentUnitId = currentUnits[1]
	--end
	-- 2026-12 (Aidan): the card only shows a selected unit; nothing selected
	-- empties it. With several selected it keeps the shown unit if it is still
	-- one of them, otherwise shows the first.
	if #currentUnits == 0 then
		WG.currentUnitId = nil
	elseif not (WG.currentUnitId and Spring.IsUnitSelected(WG.currentUnitId)) then
		WG.currentUnitId = currentUnits[1]
	end

	--only once, only on unit change
	if WG.currentUnitId ~= lastUnitId then
		lastUnitId			= WG.currentUnitId
		currentUnitId		= WG.currentUnitId
		currentUnitDefId	= currentUnitId and spGetUnitDefID(currentUnitId)
		local unitDef		= currentUnitDefId and UnitDefs[currentUnitDefId]
		local unitType		= unitDef and unitDef.customParams.baseclass

		if unitType then
			ShowCard(true)
			currentUnitType	= unitType
			BuildDoll(currentUnitId, unitType)
			FillCardStats()
			UpdateMarkers(currentUnitId)
			ClosePerks(true)
			RefreshPerks()
			-- a new unit starts at the top of its (scrollable) weapon list
			local list = document and document:GetElementById("weapon-list")
			if list then list.scroll_top = 0 end
		else
			ClosePerks(true)
			ShowCard(false) -- nothing (or no card-type unit) selected
		end
	-- not a new unit lets update it's stats.
	elseif currentUnitId and spGetUnitDefID(currentUnitId) then
		UpdateWeaponRows(currentUnitId, GetCurrentFrameTime())
		-- markers twice a second, like the floating icons (AURA_INTERVAL 30 frames)
		local frame = spGetGameFrame and spGetGameFrame() or 0
		if not lastMarkerFrame or frame - lastMarkerFrame >= 15 or frame < lastMarkerFrame then
			lastMarkerFrame = frame
			UpdateMarkers(currentUnitId)
			RefreshPerks()
		end
		health, maxHealth	= spGetUnitHealth(currentUnitId)
		if maxHealth and health > 0 then
			UpdateStats(health, maxHealth)
		else
			ShowCard(false)
		end
	end
end

-- the picture is made here because Recoil only allows rendering inside a draw
-- call-in; RmlUi puts it on the card right after DrawScreen
function widget:DrawScreen()
	if document and model and model.visible and currentUnitId then
		DrawDoll()
	end
end
