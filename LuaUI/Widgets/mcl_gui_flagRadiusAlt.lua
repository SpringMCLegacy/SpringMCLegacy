function widget:GetInfo()
  return {
    name      = "MC:L - Beacon Ranges",
    desc      = "Shows a beacon's capture zone in its owner's colour, and captures as colour growing across it",
    author    = "CarRepairer and Evil4Zerggin; hologram zone by Claude for MCL",
    date      = "28 August 2009; 25 December 2026",
    license   = "GNU GPL v2",
    layer     = 5,
    enabled   = true  --  loaded by default?
  }
end

-- The zone is the old ground decal (bitmaps/Decals/03_beacon_zone.png) redrawn as a hologram that
-- follows the terrain. All artwork is white and tinted here:
--   owned beacon           the owner's team colour
--   being decaptured       white grows out from the centre over the owner's colour
--   neutral beacon         white
--   being captured         the capturing team's colour grows out from the centre over the white
-- When the capture stops, the growth shrinks back as the beacon recovers.
-- The zone fades out on steep ground, where the artwork would be stretched.
-- Texture channels: R outline, G honeycomb, B glow, A inside (project beacon-zone/make_beacon_zone.py).

-- function localisations
-- Synced Read
local GetGroundHeight    = Spring.GetGroundHeight
local GetTeamUnitsByDefs = Spring.GetTeamUnitsByDefs
local GetUnitPosition    = Spring.GetUnitPosition
local GetUnitRulesParam  = Spring.GetUnitRulesParam
local GetTeamColor       = Spring.GetTeamColor
-- Unsynced Read
local GetFrameTimeOffset = Spring.GetFrameTimeOffset
local GetGameFrame       = Spring.GetGameFrame
local IsGUIHidden        = Spring.IsGUIHidden
local IsSphereInView     = Spring.IsSphereInView

-- OpenGL
local glBlending     = gl.Blending
local glCallList     = gl.CallList
local glDepthMask    = gl.DepthMask
local glDepthTest    = gl.DepthTest
local glTexture      = gl.Texture
local glUniform      = gl.Uniform
local glUseShader    = gl.UseShader
local glVertex       = gl.Vertex

local abs, ceil, max, min = math.abs, math.ceil, math.max, math.min

-- constants
local FLAG_DEF_ID         = { UnitDefNames["beacon"].id }
local FLAG_RADIUS         = 460 -- used until the beacon has its BEACON_CAP_RADIUS
local FLAG_CAP_THRESHOLD  = 20 -- a beacon changes hands when a team's capping points pass this (game_flagManager.lua)
local GAIA_TEAM_ID        = Spring.GetGaiaTeamID()
local ZONE_TEXTURE        = "bitmaps/ui/beacon_zone.png"
local ART_SCALE           = 1012 / 1126 -- the zone's width as a part of the texture's (the rest is room for the glow)
local SQUARE              = Game.squareSize

-- look
local NEUTRAL_COLOUR      = {1, 1, 1}
local LINE_ALPHA          = 0.85 -- outline
local MESH_ALPHA          = 0.30 -- honeycomb
local GLOW_ALPHA          = 0.35 -- glow around the outline
local BACK_ALPHA          = 0.12 -- darkening of the ground behind the honeycomb
local GROWN_ALPHA         = 0.20 -- extra solid tint of the part that has been captured
local FRONT_ALPHA         = 0.80 -- bright edge of the growing part
local SLOPE_START         = 35   -- the zone starts to fade where the ground is steeper than this, degrees
local SLOPE_END           = 50   -- ... and is down to SLOPE_VISIBLE from here on, so it is never seen stretched over a cliff
local SLOPE_VISIBLE       = 0.05 -- what is left of it there (0 hides it completely)
local COMPLETE_SPEED      = 2.5  -- how fast the growth runs out to the edge when the beacon changes hands, zones per second
local FLASH_TIME          = 0.7  -- seconds of brightening after that
local POLL_FRAMES         = 6    -- game frames between looks at the beacons' state (it changes every 30)

-- variables
local teams = Spring.GetTeamList()
local beacons = {}    -- beacons[unitID] = {x, y, z, radius, landed, team, base, fill, shown, target, speed, nextBase, flash}
local gridLists = {}  -- gridLists[cells] = display list
local shader
local uCentre, uBase, uFill, uState
local lastTime

local vertexShader = [[
#version 130
uniform sampler2D heightTex;
uniform vec3 centre; // x, z, radius
out vec2 pos;        // -1 .. 1 across the zone
out float steepness; // rise over run of the ground

float Height(ivec2 corner) {
	return texelFetch(heightTex, clamp(corner, ivec2(0), textureSize(heightTex, 0) - 1), 0).x;
}

void main() {
	// the grid lies on the heightmap's own corners, so it matches the ground exactly
	ivec2 corner = ivec2(floor(centre.xy / SQUARE + 0.5)) + ivec2(gl_Vertex.xz);
	corner = clamp(corner, ivec2(0), textureSize(heightTex, 0) - 1);
	vec2 world = vec2(corner) * SQUARE;
	pos = (world - centre.xy) / centre.z;
	float h = Height(corner);
	// the steepest side in each direction, so both the top and the foot of a cliff count as steep
	vec2 rise = vec2(
		max(abs(Height(corner + ivec2(1, 0)) - h), abs(Height(corner - ivec2(1, 0)) - h)),
		max(abs(Height(corner + ivec2(0, 1)) - h), abs(Height(corner - ivec2(0, 1)) - h)));
	steepness = length(rise) / SQUARE;
	vec4 eye = gl_ModelViewMatrix * vec4(world.x, h + 1.0, world.y, 1.0);
	eye.xyz *= 0.995; // nearer to the camera at the same place on screen: keeps it clear of the coarser distant ground
	gl_Position = gl_ProjectionMatrix * eye;
}
]]

local fragmentShader = [[
#version 130
uniform sampler2D zoneTex;
uniform vec3 base;
uniform vec3 fill;
uniform vec3 state; // how far the fill has grown (0 .. 1), strength of its edge, flash
in vec2 pos;
in float steepness;

void main() {
	vec4 art = texture2D(zoneTex, 0.5 + 0.5 * ART_SCALE * pos);
	vec2 a = abs(pos);
	float d = max(a.x + a.y * 0.57735, a.y * 1.1547); // 0 at the centre, 1 on the zone's hexagon
	float edge = state.x * 1.06;
	float aa = 0.004 + fwidth(d);
	float grown = state.x > 0.0 ? 1.0 - smoothstep(edge - aa, edge + aa, d) : 0.0;
	float behind = (edge - d) / 0.10;
	float front = grown * state.y * (0.35 * exp(-behind * behind * 4.0) + 0.65 * exp(-behind * behind * 90.0));

	vec3 colour = mix(base, fill, grown);
	float light = LINE_ALPHA * art.r + MESH_ALPHA * art.g + GLOW_ALPHA * art.b * (1.0 - art.r)
		+ art.a * (GROWN_ALPHA * grown * state.y + FRONT_ALPHA * front);
	light = min(light * (1.0 + 0.8 * state.z) + 0.25 * state.z * art.a, 1.0);
	float back = BACK_ALPHA * art.a * smoothstep(0.1, 0.8, d);
	float alpha = light + back * (1.0 - light);
	float level = mix(1.0, SLOPE_VISIBLE, smoothstep(SLOPE_START, SLOPE_END, steepness));
	if (alpha * level < 0.004) discard;
	gl_FragColor = vec4(colour * light, alpha) * level; // premultiplied
}
]]

-- Heightmap squares covering the zone's hexagon and its glow, as corner offsets from the centre
local function DrawGrid(cells)
	local limit = cells * 1.10
	for cz = -cells, cells - 1 do
		local az = min(abs(cz), abs(cz + 1))
		for cx = -cells, cells - 1 do
			local ax = min(abs(cx), abs(cx + 1))
			if ax + az * 0.57735 <= limit and az * 1.1547 <= limit then
				glVertex(cx, 0, cz)
				glVertex(cx, 0, cz + 1)
				glVertex(cx + 1, 0, cz + 1)
				glVertex(cx + 1, 0, cz)
			end
		end
	end
end

local function GetGrid(radius)
	local cells = ceil(radius / ART_SCALE / SQUARE) + 1
	if not gridLists[cells] then
		gridLists[cells] = gl.CreateList(gl.BeginEnd, GL.QUADS, DrawGrid, cells)
	end
	return gridLists[cells]
end

local function TeamColour(teamID)
	if teamID == GAIA_TEAM_ID then return NEUTRAL_COLOUR end
	local r, g, b = GetTeamColor(teamID)
	return {r, g, b}
end

local function UpdateBeacon(unitID, teamID)
	local b = beacons[unitID]
	if not b then
		b = {team = teamID, base = TeamColour(teamID), fill = NEUTRAL_COLOUR, shown = 0, target = 0, speed = 0, flash = 0}
		beacons[unitID] = b
	end
	b.seen = true
	b.x, b.y, b.z = GetUnitPosition(unitID)
	b.landed = b.x and b.y <= GetGroundHeight(b.x, b.z) + 5
	b.radius = GetUnitRulesParam(unitID, "BEACON_CAP_RADIUS") or FLAG_RADIUS

	if b.team ~= teamID then -- changed hands: run the growth out to the edge, then it is the zone's colour
		b.team = teamID
		b.fill = TeamColour(teamID)
		b.nextBase = b.fill
		return
	end
	if b.nextBase then return end -- still running out
	b.base = TeamColour(teamID)

	local cap, capTeamID = 0, nil
	for i = 1, #teams do
		local value = GetUnitRulesParam(unitID, "cap" .. teams[i]) or 0
		if value > cap then
			cap, capTeamID = value, teams[i]
		end
	end
	if capTeamID then
		b.fill = (teamID == GAIA_TEAM_ID) and TeamColour(capTeamID) or NEUTRAL_COLOUR
	end
	local target = min(cap / (FLAG_CAP_THRESHOLD + 1), 1)
	if target ~= b.target then
		b.target = target
		b.speed = abs(target - b.shown) -- get there in the second until the next change
	end
end

local function UpdateBeacons()
	for i = 1, #teams do
		local teamBeacons = GetTeamUnitsByDefs(teams[i], FLAG_DEF_ID)
		if teamBeacons then
			for j = 1, #teamBeacons do
				UpdateBeacon(teamBeacons[j], teams[i])
			end
		end
	end
	for unitID, b in pairs(beacons) do
		if not b.seen then beacons[unitID] = nil end
		b.seen = nil
	end
end

-- Moves the growth on by dt seconds of game time
local function Animate(b, dt)
	if b.nextBase then
		b.shown = b.shown + COMPLETE_SPEED * dt
		if b.shown >= 1 then
			b.base, b.nextBase = b.nextBase, nil
			b.shown, b.target, b.speed = 0, 0, 0
			b.flash = 1
		end
	elseif b.shown < b.target then
		b.shown = min(b.target, b.shown + b.speed * dt)
	elseif b.shown > b.target then
		b.shown = max(b.target, b.shown - b.speed * dt)
	end
	b.flash = max(0, b.flash - dt / FLASH_TIME)
end

function widget:Initialize()
	if not gl.CreateShader then
		Spring.Echo("[Beacon Ranges] shaders are not available, beacon zones will not be drawn")
		widgetHandler:RemoveWidget(self)
		return
	end
	local constants = {
		SQUARE = SQUARE, ART_SCALE = ART_SCALE, LINE_ALPHA = LINE_ALPHA, MESH_ALPHA = MESH_ALPHA,
		GLOW_ALPHA = GLOW_ALPHA, BACK_ALPHA = BACK_ALPHA, GROWN_ALPHA = GROWN_ALPHA, FRONT_ALPHA = FRONT_ALPHA,
		SLOPE_START = math.tan(math.rad(SLOPE_START)), SLOPE_END = math.tan(math.rad(SLOPE_END)), SLOPE_VISIBLE = SLOPE_VISIBLE,
	}
	local function Fill(source)
		return (source:gsub("[%u_]+", function(name)
			return constants[name] and string.format("%.6f", constants[name])
		end))
	end
	shader = gl.CreateShader({
		vertex = Fill(vertexShader),
		fragment = Fill(fragmentShader),
		uniformInt = {heightTex = 0, zoneTex = 1},
	})
	if not shader then
		Spring.Echo("[Beacon Ranges] shader failed: " .. tostring(gl.GetShaderLog()))
		widgetHandler:RemoveWidget(self)
		return
	end
	uCentre = gl.GetUniformLocation(shader, "centre")
	uBase = gl.GetUniformLocation(shader, "base")
	uFill = gl.GetUniformLocation(shader, "fill")
	uState = gl.GetUniformLocation(shader, "state")
	UpdateBeacons()
end

function widget:Shutdown()
	if shader then gl.DeleteShader(shader) end
	for _, list in pairs(gridLists) do
		gl.DeleteList(list)
	end
	gl.DeleteTexture(ZONE_TEXTURE)
end

function widget:GameFrame(n)
	if n % POLL_FRAMES == 0 then
		UpdateBeacons()
	end
end

function widget:DrawWorldPreUnit()
	local now = (GetGameFrame() + GetFrameTimeOffset()) / 30
	local dt = max(0, now - (lastTime or now))
	lastTime = now
	for _, b in pairs(beacons) do
		Animate(b, dt)
	end
	if IsGUIHidden() then return end

	glDepthTest(true)
	glDepthMask(false)
	glBlending(GL.ONE, GL.ONE_MINUS_SRC_ALPHA)
	glTexture(0, "$heightmap")
	glTexture(1, ZONE_TEXTURE)
	glUseShader(shader)
	for _, b in pairs(beacons) do
		if b.landed and IsSphereInView(b.x, b.y, b.z, b.radius * 1.1) then
			local base, fill = b.base, b.fill
			glUniform(uCentre, b.x, b.z, b.radius)
			glUniform(uBase, base[1], base[2], base[3])
			glUniform(uFill, fill[1], fill[2], fill[3])
			glUniform(uState, b.shown, min(1, b.shown * 20), b.flash)
			glCallList(GetGrid(b.radius))
		end
	end
	glUseShader(0)
	glTexture(1, false)
	glTexture(0, false)
	glBlending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	glDepthTest(false)
end
