function widget:GetInfo()
  return {
    name      = "MC:L - Beacon Ranges",
    desc      = "Ring of segments round each beacon in its owner's colour; captures change it one segment at a time",
    author    = "CarRepairer and Evil4Zerggin; hologram ring by Claude for MCL",
    date      = "28 August 2009; 25 December 2026",
    license   = "GNU GPL v2",
    layer     = 5,
    enabled   = true  --  loaded by default?
  }
end

-- A small hologram round every beacon, a plainer sibling of the Dropzone's (mcl_gui_platters.lua).
-- Its ring of segments shows who owns the beacon and how a capture is going, clockwise from north:
--   owned beacon           all segments in the owner's team colour
--   being decaptured       segments turn grey one at a time
--   neutral beacon         all grey
--   being captured         segments turn the capturing team's colour one at a time
-- The segment being worked on blinks. When the capture stops, segments turn back as the beacon recovers.
-- The white parts turn like the Dropzone's hologram, the segments stay still.
-- On the beacon with the player's own Dropzone only the segments are drawn, in the gap left for them in
-- the Dropzone's hologram (LuaUI/Images/dz).
-- The large zone decal (decal_beacon_zone, placed by scripts/beacon.lua) is tinted in the owner's colour
-- and flashes light grey while somebody is capturing the beacon.
-- The hologram fades out on steep ground, where it would be stretched.
--
-- Match startup: the interface is hidden while the Navbeacons come down. Each one that has landed gets the
-- same graphic flat on the screen, at a fixed size, so it can be read from the overview camera. When the
-- player's Dropzone is there, these go away and the interface comes back.

-- function localisations
-- Synced Read
local GetGroundHeight    = Spring.GetGroundHeight
local GetTeamUnitsByDefs = Spring.GetTeamUnitsByDefs
local GetUnitPosition    = Spring.GetUnitPosition
local GetUnitRulesParam  = Spring.GetUnitRulesParam
local GetTeamColor       = Spring.GetTeamColor
local GetMyTeamID        = Spring.GetMyTeamID
-- Unsynced Read
local GetFrameTimeOffset = Spring.GetFrameTimeOffset
local GetGameFrame       = Spring.GetGameFrame
local GetAllGroundDecals = Spring.GetAllGroundDecals
local GetGroundDecalQuadPos = Spring.GetGroundDecalQuadPos
local SetGroundDecalTint = Spring.SetGroundDecalTint
local IsGUIHidden        = Spring.IsGUIHidden
local IsSphereInView     = Spring.IsSphereInView
local WorldToScreenCoords = Spring.WorldToScreenCoords

-- OpenGL
local glBlending     = gl.Blending
local glCallList     = gl.CallList
local glDepthMask    = gl.DepthMask
local glDepthTest    = gl.DepthTest
local glPolygonOffset = gl.PolygonOffset
local glTexture      = gl.Texture
local glUniform      = gl.Uniform
local glUseShader    = gl.UseShader
local glVertex       = gl.Vertex

local abs, ceil, cos, max, min, pi = math.abs, math.ceil, math.cos, math.max, math.min, math.pi

-- constants
local FLAG_DEF_ID         = { UnitDefNames["beacon"].id }
local FLAG_CAP_THRESHOLD  = 20 -- a beacon changes hands when a team's capping points pass this (game_flagManager.lua)
local GAIA_TEAM_ID        = Spring.GetGaiaTeamID()
local SQUARE              = Game.squareSize

-- look
local RING_RADIUS         = 100  -- outer edge of the hologram, elmos
local DROPZONE_RADIUS     = 4.75 * 28 -- size of the Dropzone's hologram, as in mcl_gui_platters.lua
local SEGMENTS            = 24
local RING_FROM, RING_TO  = 0.62, 0.79 -- inner and outer edge of the segments, parts of the radius
local DROPZONE_FROM, DROPZONE_TO = 0.555, 0.69 -- the same in the Dropzone's hologram
local TURN_SPEED          = 15 / 360 -- turns per second of the white parts, the same as the Dropzone's
local NEUTRAL_COLOUR      = {0.80, 0.83, 0.86, 0.50} -- the 4th is how bright segments of this colour are
local TEAM_ALPHA          = 0.95 -- the same for team colours
local LINE_ALPHA          = 0.75 -- white outer line, arcs and dots
local BACK_ALPHA          = 0.28 -- darkening of the ground behind the segments
local BLINK_SPEED         = 7    -- of the segment being worked on
local SLOPE_START         = 35   -- the hologram starts to fade where the ground is steeper than this, degrees
local SLOPE_END           = 50   -- ... and is down to SLOPE_VISIBLE from here on, so it is never seen stretched over a cliff
local SLOPE_VISIBLE       = 0.05 -- what is left of it there (0 hides it completely)
local COMPLETE_SPEED      = 2.5  -- how fast the last segments change when the beacon changes hands, rings per second
local FLASH_TIME          = 0.7  -- seconds of brightening after that
local POLL_FRAMES         = 6    -- game frames between looks at the beacons' state (it changes every 30)

-- the zone decal; tints are r, g, b, a and 0.5 leaves the decal's own white/grey artwork as it is
local ZONE_NEUTRAL        = {0.62, 0.62, 0.62, 0.9} -- brighter and more solid than the artwork
local ZONE_NEUTRAL_DIM    = {0.5, 0.5, 0.5, 0.5} -- what a neutral beacon flashes to while it is being captured
local ZONE_FLASH          = {0.55, 0.55, 0.55, 0.95} -- light grey
local ZONE_TEAM_BRIGHT    = 0.6  -- times the team colour
local ZONE_TEAM_ALPHA     = 0.85 -- above 0.5 = more solid than the neutral decal, so the colour can be read
local ZONE_FLASH_TIME     = 1.0  -- seconds from one flash to the next

-- match startup
local SPRITE_RADIUS       = 0.045 -- size of the graphic on the screen, part of the screen's height
local SPRITE_GROW_TIME    = 0.4   -- seconds it takes to appear, shrinking into place from SPRITE_GROW times its size
local SPRITE_GROW         = 1.8
local STARTUP_MAX         = 60    -- seconds of game time after which the interface comes back whatever happens

-- variables
local teams = Spring.GetTeamList()
local beacons = {}    -- beacons[unitID] = {x, y, z, hasDropZone, landed, team, base, fill, shown, target, speed, nextBase, flash, capturedUntil, decal, tint}
local dropZoneDefs = {} -- unitDefIDs of the Dropzones
local ringGrid
local groundRing, screenRing -- {shader = , centre = , plane = , ring = , base = , fill = , state = }, uniform locations
local spriteQuad
local lastTime
local startup         -- true from the start of the match until the player's Dropzone is there

local vertexShader = [[
#version 130
uniform sampler2D heightTex;
uniform vec3 centre; // x, z, radius
uniform vec2 plane;  // height, 1 = lie flat at that height like the Dropzone's hologram, 0 = follow the ground
out vec2 pos;        // -1 .. 1 across the hologram, north is -y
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
	steepness = length(rise) / SQUARE * (1.0 - plane.y);
	h = mix(h, plane.x, plane.y);
	vec4 eye = gl_ModelViewMatrix * vec4(world.x, h + 1.0, world.y, 1.0);
	eye.xyz *= 0.995; // nearer to the camera at the same place on screen: keeps it clear of the coarser distant ground
	gl_Position = gl_ProjectionMatrix * eye;
}
]]

-- the same graphic flat on the screen
local screenVertexShader = [[
#version 130
uniform vec3 centre; // x, y, radius in pixels
uniform vec2 plane;  // size of the screen in pixels
out vec2 pos;
out float steepness;

void main() {
	pos = vec2(gl_Vertex.x, -gl_Vertex.y); // north is up
	steepness = 0.0;
	gl_Position = vec4((centre.xy + gl_Vertex.xy * centre.z) / plane * 2.0 - 1.0, 0.0, 1.0);
}
]]

local fragmentShader = [[
#version 130
uniform vec4 base;  // colour and brightness of the segments that have not changed
uniform vec4 fill;  // ... and of those that have
uniform vec3 state; // part of the ring that has changed (0 .. 1), flash, time
uniform vec4 ring;  // inner and outer edge of the segments, 1 = with the white parts, how far those have turned
in vec2 pos;
in float steepness;

const float TAU = 6.2831853;

float Band(float r, float from, float to, float aa) {
	return smoothstep(from - aa, from + aa, r) * (1.0 - smoothstep(to - aa, to + aa, r));
}

// count dashes round the circle, each covering a part of its step
float Dashes(float turn, float count, float part, float r, float aa) {
	return smoothstep(-aa, aa, (0.5 * part - abs(fract(turn * count) - 0.5)) * TAU * r / count);
}

void main() {
	float r = length(pos);
	if (r > 1.08) discard;
	float turn = fract(atan(pos.x, -pos.y) / TAU); // clockwise from north
	float aa = max(0.004, 0.7 * length(fwidth(pos)));

	float segment = floor(turn * SEGMENTS);
	float changed = state.x * SEGMENTS;
	float done = step(segment + 1.0, changed + 0.001);
	float working = (1.0 - done) * step(segment, changed - 0.001);
	vec4 colour = mix(base, fill, max(done, working * (0.5 + 0.5 * sin(state.z * BLINK_SPEED))));

	float R0 = ring.x, R1 = ring.y; // the segments
	float gap = 1.0 - 0.024 * SEGMENTS / (TAU * max(r, 0.3));
	float block = Band(r, R0, R1, aa) * Dashes(turn, SEGMENTS, gap, r, aa);
	float outside = max(max(R0 - r, r - R1), 0.0) / 0.05;
	float light = (block + 0.22 * exp(-outside * outside) * (1.0 - block)) * colour.a * (1.0 + 0.6 * state.y);

	float line = ring.z * LINE_ALPHA * (Band(r, 0.965, 0.985, aa)
		+ 1.05 * Band(r, 0.86, 0.90, aa) * Dashes(turn + ring.w, 4.0, 0.42, r, aa)
		+ 0.75 * Band(r, 0.52, 0.54, aa) * Dashes(turn + ring.w, 48.0, 0.35, r, aa));

	float back = BACK_ALPHA * Band(r, R0 - 0.03, R1 + 0.03, 0.03 + aa);
	float alpha = min(light + line, 1.0);
	alpha += back * (1.0 - alpha);
	float level = mix(1.0, SLOPE_VISIBLE, smoothstep(SLOPE_START, SLOPE_END, steepness));
	if (alpha * level < 0.004) discard;
	gl_FragColor = vec4(min(colour.rgb * light + vec3(0.92, 0.96, 1.0) * line, 1.0), alpha) * level; // premultiplied
}
]]

-- Heightmap squares covering the hologram, as corner offsets from the centre
local function DrawGrid()
	local cells = ceil(RING_RADIUS * 1.08 / SQUARE) + 1
	for cz = -cells, cells - 1 do
		for cx = -cells, cells - 1 do
			glVertex(cx, 0, cz)
			glVertex(cx, 0, cz + 1)
			glVertex(cx + 1, 0, cz + 1)
			glVertex(cx + 1, 0, cz)
		end
	end
end

local function TeamColour(teamID)
	if teamID == GAIA_TEAM_ID then return NEUTRAL_COLOUR end
	local r, g, b = GetTeamColor(teamID)
	return {r, g, b, TEAM_ALPHA}
end

local function UpdateBeacon(unitID, teamID, dropZones)
	local b = beacons[unitID]
	if not b then
		b = {team = teamID, base = TeamColour(teamID), fill = NEUTRAL_COLOUR, shown = 0, target = 0, speed = 0, flash = 0}
		beacons[unitID] = b
	end
	b.seen = true
	b.x, b.y, b.z = GetUnitPosition(unitID)
	local wasLanded = b.landed
	b.landed = b.x and b.y <= GetGroundHeight(b.x, b.z) + 5
	if startup and b.landed and not wasLanded then
		b.landedAt = GetGameFrame() / 30
	end
	b.hasDropZone = false
	for i = 1, #dropZones do
		local x, _, z = GetUnitPosition(dropZones[i])
		if x and abs(x - b.x) < 32 and abs(z - b.z) < 32 then
			b.hasDropZone = true
		end
	end

	if b.team ~= teamID then -- changed hands: change the last segments, then it is the ring's colour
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
	if target > b.target then
		b.capturedUntil = GetGameFrame() / 30 + 1.5 -- the next step comes within a second if they keep at it
	end
	if target ~= b.target then
		b.target = target
		b.speed = abs(target - b.shown) -- get there in the second until the next change
	end
end

local function EndStartup()
	if not startup then return end
	startup = false
	WG.MCLStartup = nil
	Spring.SendCommands("hideinterface 0")
end

local function UpdateBeacons()
	-- mcl_gui_platters.lua draws only the player's own Dropzone
	local dropZones = GetTeamUnitsByDefs(GetMyTeamID(), dropZoneDefs) or {}
	if #dropZones > 0 then EndStartup() end
	for i = 1, #teams do
		local teamBeacons = GetTeamUnitsByDefs(teams[i], FLAG_DEF_ID)
		if teamBeacons then
			for j = 1, #teamBeacons do
				UpdateBeacon(teamBeacons[j], teams[i], dropZones)
			end
		end
	end
	for unitID, b in pairs(beacons) do
		if not b.seen then beacons[unitID] = nil end
		b.seen = nil
	end
end

-- The decal is made by a gadget, so look for it: centred on the beacon and as large as its capture zone
local function FindDecals()
	local missing = false
	for _, b in pairs(beacons) do
		missing = missing or (b.landed and not b.decal)
	end
	if not missing then return end
	local decals = GetAllGroundDecals()
	for i = 1, #decals do
		local x1, z1, x2, _, _, z2 = GetGroundDecalQuadPos(decals[i])
		if x1 and x2 - x1 > 400 then
			for _, b in pairs(beacons) do
				if not b.decal and abs((x1 + x2) / 2 - b.x) < 4 and abs((z1 + z2) / 2 - b.z) < 4 then
					b.decal, b.tint = decals[i], nil
				end
			end
		end
	end
end

local function TintDecal(b, now)
	local r, g, bl, a = unpack(ZONE_NEUTRAL)
	if b.team ~= GAIA_TEAM_ID then
		local c = TeamColour(b.team)
		r, g, bl, a = c[1] * ZONE_TEAM_BRIGHT, c[2] * ZONE_TEAM_BRIGHT, c[3] * ZONE_TEAM_BRIGHT, ZONE_TEAM_ALPHA
	end
	if now < (b.capturedUntil or 0) then
		local f = 0.5 - 0.5 * cos(2 * pi * now / ZONE_FLASH_TIME)
		local grey = (b.team == GAIA_TEAM_ID) and ZONE_NEUTRAL_DIM or ZONE_FLASH
		r, g, bl, a = r + (grey[1] - r) * f, g + (grey[2] - g) * f, bl + (grey[3] - bl) * f, a + (grey[4] - a) * f
	end
	local tint = r + 10 * g + 100 * bl + 1000 * a
	if tint ~= b.tint then
		b.tint = tint
		if not SetGroundDecalTint(b.decal, r, g, bl, a) then b.decal = nil end
	end
end

-- Moves the ring on by dt seconds of game time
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

local function MakeRing(vertex, fragment)
	local shader = gl.CreateShader({
		vertex = vertex,
		fragment = fragment,
		uniformInt = {heightTex = 0},
	})
	if not shader then return end
	local ring = {shader = shader}
	for _, name in ipairs({"centre", "plane", "ring", "base", "fill", "state"}) do
		ring[name] = gl.GetUniformLocation(shader, name)
	end
	return ring
end

function widget:Initialize()
	if not gl.CreateShader then
		Spring.Echo("[Beacon Ranges] shaders are not available, beacon rings will not be drawn")
		widgetHandler:RemoveWidget(self)
		return
	end
	for unitDefID, unitDef in pairs(UnitDefs) do
		if unitDef.name:find("dropzone") then
			dropZoneDefs[#dropZoneDefs + 1] = unitDefID
		end
	end
	local constants = {
		SQUARE = SQUARE, SEGMENTS = SEGMENTS, LINE_ALPHA = LINE_ALPHA, BACK_ALPHA = BACK_ALPHA, BLINK_SPEED = BLINK_SPEED,
		SLOPE_START = math.tan(math.rad(SLOPE_START)), SLOPE_END = math.tan(math.rad(SLOPE_END)), SLOPE_VISIBLE = SLOPE_VISIBLE,
	}
	local function Fill(source)
		return (source:gsub("[%u_]+", function(name)
			return constants[name] and string.format("%.6f", constants[name])
		end))
	end
	groundRing = MakeRing(Fill(vertexShader), Fill(fragmentShader))
	screenRing = groundRing and MakeRing(screenVertexShader, Fill(fragmentShader))
	if not screenRing then
		Spring.Echo("[Beacon Ranges] shader failed: " .. tostring(gl.GetShaderLog()))
		widgetHandler:RemoveWidget(self)
		return
	end
	ringGrid = gl.CreateList(gl.BeginEnd, GL.QUADS, DrawGrid)
	spriteQuad = gl.CreateList(gl.BeginEnd, GL.QUADS, function()
		glVertex(-1.08, -1.08)
		glVertex(1.08, -1.08)
		glVertex(1.08, 1.08)
		glVertex(-1.08, 1.08)
	end)
	UpdateBeacons()
end

function widget:Shutdown()
	EndStartup()
	if groundRing then gl.DeleteShader(groundRing.shader) end
	if screenRing then gl.DeleteShader(screenRing.shader) end
	for _, b in pairs(beacons) do
		if b.decal then SetGroundDecalTint(b.decal, unpack(ZONE_NEUTRAL_DIM)) end
	end
	if ringGrid then gl.DeleteList(ringGrid) end
	if spriteQuad then gl.DeleteList(spriteQuad) end
end

function widget:GameStart()
	if IsGUIHidden() then return end -- the player already hid it, leave that to them
	startup = true
	WG.MCLStartup = true -- LuaUI/rml/mcl_rml.lua keeps the paint scheme picker open, if it is still up
	Spring.SendCommands("hideinterface 1")
end

function widget:GameFrame(n)
	if startup and n > STARTUP_MAX * 30 then EndStartup() end
	if n % POLL_FRAMES == 0 then
		UpdateBeacons()
	end
	if n % 30 == 0 then
		FindDecals()
	end
end

local function SetRingUniforms(ring, b, now)
	local base, fill = b.base, b.fill
	glUniform(ring.base, base[1], base[2], base[3], base[4])
	glUniform(ring.fill, fill[1], fill[2], fill[3], fill[4])
	glUniform(ring.state, b.shown, b.flash, now % 1000)
end

function widget:DrawWorldPreUnit()
	local now = (GetGameFrame() + GetFrameTimeOffset()) / 30
	local dt = max(0, now - (lastTime or now))
	lastTime = now
	for _, b in pairs(beacons) do
		Animate(b, dt)
		if b.decal then TintDecal(b, now) end
	end
	if IsGUIHidden() then return end

	glDepthTest(true)
	glDepthMask(false)
	glBlending(GL.ONE, GL.ONE_MINUS_SRC_ALPHA)
	glTexture(0, "$heightmap")
	glUseShader(groundRing.shader)
	local turned = now * TURN_SPEED % 1
	for _, b in pairs(beacons) do
		if b.landed and IsSphereInView(b.x, b.y, b.z, DROPZONE_RADIUS) then
			if b.hasDropZone then
				glUniform(groundRing.centre, b.x, b.z, DROPZONE_RADIUS)
				glUniform(groundRing.plane, b.y, 1)
				glUniform(groundRing.ring, DROPZONE_FROM, DROPZONE_TO, 0, 0)
				glPolygonOffset(-50, -50) -- as the Dropzone's hologram, which lies flat
			else
				glUniform(groundRing.centre, b.x, b.z, RING_RADIUS)
				glUniform(groundRing.plane, 0, 0)
				glUniform(groundRing.ring, RING_FROM, RING_TO, 1, turned)
				glPolygonOffset(false)
			end
			SetRingUniforms(groundRing, b, now)
			glCallList(ringGrid)
		end
	end
	glUseShader(0)
	glPolygonOffset(false)
	glTexture(0, false)
	glBlending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	glDepthTest(false)
end

-- unlike DrawScreen this also runs while the interface is hidden
function widget:DrawScreenEffects(vsx, vsy)
	if not startup then return end
	local now = (GetGameFrame() + GetFrameTimeOffset()) / 30
	glDepthTest(false)
	glBlending(GL.ONE, GL.ONE_MINUS_SRC_ALPHA)
	glUseShader(screenRing.shader)
	glUniform(screenRing.plane, vsx, vsy)
	glUniform(screenRing.ring, RING_FROM, RING_TO, 1, now * TURN_SPEED % 1)
	for _, b in pairs(beacons) do
		if b.landed then
			local sx, sy, sz = WorldToScreenCoords(b.x, b.y, b.z)
			if sz < 1 then -- in front of the camera
				local grow = max(0, 1 - (now - (b.landedAt or 0)) / SPRITE_GROW_TIME)
				glUniform(screenRing.centre, sx, sy, SPRITE_RADIUS * vsy * (1 + (SPRITE_GROW - 1) * grow * grow))
				SetRingUniforms(screenRing, b, now)
				glCallList(spriteQuad)
			end
		end
	end
	glUseShader(0)
	glBlending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
end
