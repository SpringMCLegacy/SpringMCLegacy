function widget:GetInfo()
	return {
		name		= "AoE Debug (MC:L)",
		desc		= "Debug: draws every weapon explosion's damage AoE as a faint red circle, shaded by the weapon's damage falloff (edgeEffectiveness), fading out over 1 to 5 s",
		author		= "Claude for MCL",
		date		= "19/12/2026",
		license		= "GNU GPL v2",
		layer		= 0,
		enabled		= false,	-- costs a lot of FPS in a big battle; F11 to switch it on
		handler		= true,	-- needs the real widgetHandler to hook the Explosion call-in
	}
end

--------------------------------------------------------------------------------
-- Tuning
--------------------------------------------------------------------------------

local COLOR			= {1.0, 0.15, 0.1}	-- red
local FILL_ALPHA	= 0.22	-- fill alpha where the weapon does 100% damage (scaled by the damage falloff outward)
local RIM_ALPHA		= 0.45	-- edge ring alpha at full strength
local MIN_LIFE		= 1.0	-- seconds (game time), smallest AoE
local MAX_LIFE		= 5.0	-- seconds (game time), cap
local FULL_LIFE_RADIUS = 200	-- AoE radius (elmos) that gets MAX_LIFE; smaller scales linearly down to MIN_LIFE
local HOLD_FRACTION	= 0.25	-- first part of the life at full strength, then fade to nothing
local MAX_CIRCLES	= 1500	-- safety cap (continuous beams explode every frame); oldest dropped first
local MIN_RADIUS	= 2		-- draw at least this big so tiny AoEs are still visible
local FALLOFF_RINGS	= 10	-- concentric bands used to shade the damage falloff (more = smoother, slower)

--------------------------------------------------------------------------------

local spGetGameFrame		= Spring.GetGameFrame
local spGetFrameTimeOffset	= Spring.GetFrameTimeOffset
local spGetGroundHeight		= Spring.GetGroundHeight

local glColor		= gl.Color
local glVertex		= gl.Vertex
local glBeginEnd	= gl.BeginEnd
local glDepthTest	= gl.DepthTest
local glBlending	= gl.Blending
local glLineWidth	= gl.LineWidth
local glPolygonOffset = gl.PolygonOffset
local GL_TRIANGLE_FAN = GL.TRIANGLE_FAN
local GL_TRIANGLE_STRIP = GL.TRIANGLE_STRIP
local GL_LINE_LOOP	= GL.LINE_LOOP

local mathCos, mathSin, mathMax, mathMin, mathFloor = math.cos, math.sin, math.max, math.min, math.floor
local TWO_PI = 2 * math.pi
local GAME_SPEED = Game.gameSpeed or 30

local aoeRadius = {}	-- weaponDefID -> damage AoE radius (elmos)
local profiles = {}		-- weaponDefID -> {x = ring radii as fraction of R, a = fill alpha per ring}
local circles = {}		-- ring buffer of active circles
local head, count = 1, 0	-- head = oldest

local function Now()
	return (spGetGameFrame() + (spGetFrameTimeOffset() or 0)) / GAME_SPEED
end

local function GroundY(x, z)
	return mathMax(spGetGroundHeight(x, z), 0)	-- sit on water surface, not seabed
end

-- Engine damage falloff (Recoil CGameHelper::DoExplosionDamage), x = dist / R:
--   mod = (R - d) / (R - d * edgeEffectiveness) = (1 - x) / (1 - x * e)
-- e = 1 means full damage everywhere; e = 0 is a straight line to 0 at the rim;
-- negative e drops faster. (The engine measures d to the target's collision
-- volume, so big units take a bit more than the shading shows at their centre.)
local function DamageMod(x, e)
	if e >= 1 or x <= 0 then return 1 end
	if x >= 1 then return 0 end
	return (1 - x) / (1 - x * e)
end

local function MakeProfile(e)
	local xs, as = {}, {}
	local n = (e >= 1) and 1 or FALLOFF_RINGS
	for i = 1, n do
		local t = i / n
		local x = 1 - (1 - t) * (1 - t)	-- bands packed toward the rim, where high-e curves drop
		xs[i] = x
		as[i] = FILL_ALPHA * DamageMod(x, e)
	end
	return {x = xs, a = as, n = n}
end

-- Precompute the mesh once at creation: terrain-draped, unless it is an
-- airburst well above the ground, then a flat disc at the blast height.
-- ring k vertex i is at index (k - 1) * segs + i
local function MakeCircle(x, y, z, r, prof)
	local segs = mathMin(48, mathMax(12, mathFloor(r / 5)))
	local gy = GroundY(x, z)
	local airburst = (y - gy) > mathMax(r * 0.5, 20)
	local cosT, sinT = {}, {}
	for i = 1, segs do
		local a = TWO_PI * (i - 1) / segs
		cosT[i], sinT[i] = mathCos(a), mathSin(a)
	end
	local vx, vy, vz = {}, {}, {}
	local idx = 0
	for k = 1, prof.n do
		local rr = r * prof.x[k]
		for i = 1, segs do
			idx = idx + 1
			local px, pz = x + rr * cosT[i], z + rr * sinT[i]
			vx[idx], vz[idx] = px, pz
			vy[idx] = airburst and y or (GroundY(px, pz) + 2)
		end
	end
	local cy = airburst and y or (gy + 2)
	local life = MIN_LIFE + (MAX_LIFE - MIN_LIFE) * mathMin(1, r / FULL_LIFE_RADIUS)
	return {x = x, y = cy, z = z, vx = vx, vy = vy, vz = vz, segs = segs, prof = prof, born = Now(), life = life}
end

local function AddCircle(c)
	if count >= MAX_CIRCLES then
		circles[head] = nil
		head = head % MAX_CIRCLES + 1
		count = count - 1
	end
	circles[(head + count - 1) % MAX_CIRCLES + 1] = c
	count = count + 1
end

--------------------------------------------------------------------------------

-- The widget handler LuaUI actually runs (D:\Spring\LuaUI\widgets.lua, the
-- engine's copy, which wins over the game's because LuaUI loads RAW_FIRST)
-- does not route the Explosion call-in, so hook it here on the handler itself.
local hooked = false

local function OnExplosion(weaponDefID, px, py, pz)
	local r = aoeRadius[weaponDefID]
	if not r then return end
	AddCircle(MakeCircle(px, py, pz, mathMax(r, MIN_RADIUS), profiles[weaponDefID]))
end

function widget:Initialize()
	if not (Script and Script.SetWatchExplosion) then
		Spring.Echo("[AoE Debug] this engine has no LuaUI Script.SetWatchExplosion; widget disabled")
		widgetHandler:RemoveWidget(self)
		return
	end
	local wh = widgetHandler
	local prev = wh.Explosion	-- keep any existing router (the game's own widgets.lua has one)
	wh.ExplosionList = wh.ExplosionList or {}
	wh.Explosion = function(handler, weaponDefID, px, py, pz, ownerID, projectileID)
		if prev then prev(handler, weaponDefID, px, py, pz, ownerID, projectileID) end
		if hooked then OnExplosion(weaponDefID, px, py, pz) end
	end
	wh:UpdateCallIn("Explosion")
	hooked = true

	local n = 0
	for wdID, wd in pairs(WeaponDefs) do
		n = n + 1
		aoeRadius[wdID] = wd.damageAreaOfEffect or 0	-- engine already halves the areaOfEffect tag: this is a radius
		profiles[wdID] = MakeProfile(wd.edgeEffectiveness or 0)
		Script.SetWatchExplosion(wdID, true)
	end
	--Spring.Echo("[AoE Debug] watching explosions of " .. n .. " weapon defs")
end

function widget:Shutdown()
	-- the hook stays installed (removing it could leave the engine calling a
	-- nil global) but goes quiet, and the engine stops sending explosions
	hooked = false
	if Script and Script.SetWatchExplosion then
		for wdID in pairs(WeaponDefs) do
			Script.SetWatchExplosion(wdID, false)
		end
	end
end

-- fill: centre fan out to ring 1, then a strip per band; alpha per vertex
-- follows the damage falloff, times the time fade f
local fadeR, fadeG, fadeB, fadeF = 1, 0, 0, 1

local function DrawFill(c)
	local vx, vy, vz, segs, prof = c.vx, c.vy, c.vz, c.segs, c.prof
	local as = prof.a
	glColor(fadeR, fadeG, fadeB, FILL_ALPHA * fadeF)
	glVertex(c.x, c.y, c.z)
	glColor(fadeR, fadeG, fadeB, as[1] * fadeF)
	for i = 1, segs do
		glVertex(vx[i], vy[i], vz[i])
	end
	glVertex(vx[1], vy[1], vz[1])
end

local function DrawBand(c, k)	-- one triangle strip between ring k and ring k + 1
	local vx, vy, vz, segs = c.vx, c.vy, c.vz, c.segs
	local as = c.prof.a
	local inner, outer = (k - 1) * segs, k * segs
	local ai, ao = as[k] * fadeF, as[k + 1] * fadeF
	for i = 1, segs + 1 do
		local j = (i > segs) and 1 or i
		glColor(fadeR, fadeG, fadeB, ai)
		glVertex(vx[inner + j], vy[inner + j], vz[inner + j])
		glColor(fadeR, fadeG, fadeB, ao)
		glVertex(vx[outer + j], vy[outer + j], vz[outer + j])
	end
end

local function DrawRim(c)
	local vx, vy, vz, segs = c.vx, c.vy, c.vz, c.segs
	local base = (c.prof.n - 1) * segs	-- outermost ring sits on the AoE edge
	for i = 1, segs do
		glVertex(vx[base + i], vy[base + i], vz[base + i])
	end
end

function widget:DrawWorldPreUnit()
	if count == 0 then return end
	local now = Now()

	-- drop expired circles from the front (all lifetimes are short, so near-FIFO is fine)
	while count > 0 do
		local c = circles[head]
		if now - c.born < c.life then break end
		circles[head] = nil
		head = head % MAX_CIRCLES + 1
		count = count - 1
	end
	if count == 0 then return end

	glDepthTest(true)
	glPolygonOffset(-4, -4)
	glBlending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	glLineWidth(1.5)
	local r, g, b = COLOR[1], COLOR[2], COLOR[3]
	fadeR, fadeG, fadeB = r, g, b
	for k = 0, count - 1 do
		local c = circles[(head + k - 1) % MAX_CIRCLES + 1]
		local t = (now - c.born) / c.life
		if t < 1 then
			local f = 1
			if t > HOLD_FRACTION then
				f = 1 - (t - HOLD_FRACTION) / (1 - HOLD_FRACTION)
				f = f * f * (3 - 2 * f)	-- smoothstep fade
			end
			fadeF = f
			glBeginEnd(GL_TRIANGLE_FAN, DrawFill, c)
			for band = 1, c.prof.n - 1 do
				glBeginEnd(GL_TRIANGLE_STRIP, DrawBand, c, band)
			end
			glColor(r, g, b, RIM_ALPHA * f)
			glBeginEnd(GL_LINE_LOOP, DrawRim, c)
		end
	end
	glLineWidth(1)
	glPolygonOffset(false)
	glDepthTest(false)
	glColor(1, 1, 1, 1)
end
