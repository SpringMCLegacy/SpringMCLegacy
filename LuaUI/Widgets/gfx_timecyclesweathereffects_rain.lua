function widget:GetInfo()
	return {
		name      = "GFX Rain",
		desc      = "GL4 rain with ground splashes, snow, blown dust, wind debris and falling ash, driven by the Weather widget",
		author    = "trepan, Argh, The_Yak, Doo (GL4 rewrite 2026)",
		date      = "2026-07-26",
		version   = "3.2",
		license   = "GNU GPL, v2 or later",
		layer     = -24,
		enabled   = true,
	}
end

--------------------------------------------------------------------------------
-- Tuning
--------------------------------------------------------------------------------

-- Force override for tuning: set 0..1 to lock rain at that density and ignore
-- the weather driver entirely (1 = max storm); -1 = off, follow the weather
local FORCE_RAIN       = -1
local DEBUG            = false  -- echo rain/war/drop counts once per second while tuning

-- Rain: how much
local MAX_RAIN_DROPS   = 24000  -- streak count at full density (geometry is allocated once for this many)
local RAIN_DENSITY_EXP = 0.7    -- <1 makes light/moderate weather look rainier; 1 = linear
-- Rain: how it moves
local RAIN_SPEED       = 1100   -- fall speed, elmos/second
local RAIN_VOLUME      = { 3500, 2800, 3500 } -- wrap volume around the camera; smaller = denser look
-- Rain: how it looks
local STREAK_LEN       = { 25, 50 }           -- min/max streak length (elmos)
local LINE_WIDTH       = 1.5    -- streak thickness in pixels
local RAIN_BASE_RGB    = { 0.50, 0.60, 0.80 }
local RAIN_ALPHA       = 0.65   -- streak alpha at full density
local DENSITY_DIMMING  = 0.35   -- 0..1: per-drop brightness reduction at full density (0 = none; higher = storms darker per streak)

-- Rain: ground impacts (land splashes, rings on water). These are not tied to
-- individual streaks; they are an independent layer that tracks rain density
local MAX_SPLASHES     = 6000   -- impacts alive at full density
local SPLASH_AREA      = 3200   -- diameter (elmos) of the impact field around the camera's ground focus; smaller = denser
local SPLASH_LIFE      = 0.6    -- seconds per impact cycle (water rings use all of it, land splashes the first 60%)
local SPLASH_SIZE      = { 12, 30 }  -- world diameter in elmos: land splash, water ring
local SPLASH_RGBA      = { 0.80, 0.88, 1.00, 0.20 }
local SPLASH_ADDITIVE  = false  -- false = alpha blend (reads on bright terrain), true = additive like the streaks
local SPLASH_FADE      = { 3000, 5000 }  -- camera-to-ground distance where impacts start fading / are skipped entirely
local SPLASH_LIFT      = 6      -- elmos each impact is pulled toward the camera so terrain does not z-fight it

-- Every kind of falling or blown particle. count: how many at full strength; fall: speed down;
-- wind: speed along the wind when calm and in a full gale (elmos per second); volume: the box round
-- the camera they fill. Streaks have a length and a width in pixels, motes a grain size and a sway.
-- color nil = the map's dust colour (dustcolor in its flagConfig profile)
local LAYERS = {
	rain   = { count = MAX_RAIN_DROPS, fall = RAIN_SPEED, wind = { 120, 520 }, volume = RAIN_VOLUME,
		length = STREAK_LEN, width = LINE_WIDTH, color = RAIN_BASE_RGB, additive = true },
	dust   = { count = 12000, fall = 45, wind = { 300, 1000 }, volume = { 3500, 2000, 3500 },
		length = { 30, 100 }, width = 1.5, alpha = 0.34 },
	gusts  = { count = 700, fall = 15, wind = { 500, 1500 }, volume = { 4000, 1800, 4000 },
		length = { 180, 420 }, width = 1.0, alpha = 0.16, color = { 0.92, 0.94, 0.96 } },
	debris = { count = 900, fall = 50, wind = { 100, 800 }, volume = { 3500, 1600, 3500 },
		grain = { 0.7, 1.7 }, sway = 45, alpha = 0.75, color = { 0.30, 0.25, 0.17 } },
	snow   = { count = 20000, fall = 170, wind = { 60, 850 }, volume = { 3500, 2500, 3500 },
		grain = { 1.7, 3.9 }, sway = 14, alpha = 0.85, color = { 0.95, 0.97, 1.00 } },
	ash    = { count = 9000, fall = 85, wind = { 15, 300 }, volume = { 3500, 2500, 3500 },
		grain = { 2.0, 5.0 }, sway = 20, alpha = 0.70, color = { 0.42, 0.40, 0.39 } },
	-- faint wisps along the ground in a strong wind; alpha is how strong they are, pale how far
	-- toward white they are from the colour the Weather widget gives the wind
	wisps  = { count = 1500, fall = 0, wind = { 150, 620 }, volume = { 6000, 100, 6000 },
		grain = { 35, 90 }, stretch = 6, alpha = 0.18, pale = 0.75 },
}
for _, layer in pairs(LAYERS) do layer.moved = { 0, 0, 0 } end

local MIN_VISIBLE      = 0.01   -- skip a layer below this density fraction

--------------------------------------------------------------------------------
-- Speedups
--------------------------------------------------------------------------------

local glCreateShader       = gl.CreateShader
local glDeleteShader       = gl.DeleteShader
local glGetShaderLog       = gl.GetShaderLog
local glGetUniformLocation = gl.GetUniformLocation
local glUseShader          = gl.UseShader
local glUniform            = gl.Uniform
local glUniformInt         = gl.UniformInt
local glTexture            = gl.Texture
local glBlending           = gl.Blending
local glDepthTest          = gl.DepthTest
local glDepthMask          = gl.DepthMask
local glPointSprite        = gl.PointSprite
local glLineWidth          = gl.LineWidth
local spGetCameraPosition  = Spring.GetCameraPosition
local spGetCameraDirection = Spring.GetCameraDirection
local spTraceScreenRay     = Spring.TraceScreenRay
local spGetTimer           = Spring.GetTimer
local spDiffTimers         = Spring.DiffTimers
local spEcho               = Spring.Echo
local mathFloor            = math.floor
local mathSqrt             = math.sqrt
local mathAbs              = math.abs
local mathMax              = math.max
local mathMin              = math.min

local GL_LINES     = GL.LINES
local GL_POINTS    = GL.POINTS
local GL_TRIANGLES = GL.TRIANGLES
local GL_LEQUAL    = GL.LEQUAL
local GL_SRC_ALPHA = GL.SRC_ALPHA
local GL_ONE       = GL.ONE
local GL_ONE_MINUS_SRC_ALPHA = GL.ONE_MINUS_SRC_ALPHA

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local rainShader, ashShader, splashShader, wispShader
local streakVAO, streakVBO
local moteVAO, moteVBO
local wispVAO, wispVBO
local splashVAO, splashVBO
local splashU = {}
local vsx, vsy = 1920, 1080
local voidWater -- resolved on first draw (nil = unknown yet)
local rainU = {} -- uniform locations
local ashU  = {}
local wispU = {}
local startTimer
local debugLast = 0
local lastTime = 0

--------------------------------------------------------------------------------
-- Geometry (built ONCE; the original rebuilt three 15k-line display lists
-- every 150 draw frames and leaked the old ones. All per-drop data is now
-- generated GPU-side from gl_VertexID, so no CPU particle data exists at all)
--------------------------------------------------------------------------------

-- The VBO carries no data anymore (drop positions are hashed from gl_VertexID
-- on the GPU); it exists only so the VAO has a vertex count to draw from.
local function MakeVAO(count, vertsPerParticle)
	local vbo = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not vbo then
		return nil, nil
	end
	vbo:Define(count * vertsPerParticle, {
		{ id = 0, name = "unused", size = 1 },
	})
	local vao = gl.GetVAO()
	vao:AttachVertexBuffer(vbo)
	return vao, vbo
end

--------------------------------------------------------------------------------
-- Shaders: all animation, wrapping, and density culling happen on the GPU
--------------------------------------------------------------------------------

local rainVertSrc = [[
#version 420 compatibility

// NOTE: no vertex attributes. All per-drop data is generated on the GPU from
// gl_VertexID, so there is no attribute stream that can silently fail to bind
// in a compatibility-profile context.

uniform vec3  camPos;
uniform float density;   // 0..1 fraction of drops active
uniform float maxCount;
uniform vec3  volume;    // wrap volume around the camera
uniform vec3  moved;     // how far the layer has blown so far (wraps at 8 volumes)
uniform vec3  velocity;  // how it moves now, per second
uniform vec2  streak;    // min length, random variation (elmos)
uniform vec4  color;

out vec4 vColor;

// Dave Hoskins hash: four decorrelated 0..1 values from one drop index
vec4 hash41(float p)
{
	vec4 p4 = fract(vec4(p) * vec4(0.1031, 0.1030, 0.0973, 0.1099));
	p4 += dot(p4, p4.wzxy + 33.33);
	return fract((p4.xxyz + p4.yzzw) * p4.zywx);
}

void main()
{
	int  dropID = gl_VertexID / 2;
	bool isTail = (gl_VertexID & 1) == 1;

	// density culling: drops beyond the active fraction collapse off-screen
	if (float(dropID) >= density * maxCount) {
		vColor = vec4(0.0);
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		return;
	}

	vec4 rndv  = hash41(float(dropID) + 0.5);
	float rnd  = rndv.w;
	// 0.75 to 1.25 of the layer's speed, in eighths so that wrapping moved is seamless
	float pace = (6.0 + floor(rnd * 4.99)) / 8.0;

	vec3 pos = rndv.xyz * volume + mod(moved * pace, volume);
	pos = mod(pos - camPos, volume) - 0.5 * volume + camPos;

	if (isTail) {
		// the tail trails the head along the way it moves, so wind
		// visibly slants the streaks
		pos -= normalize(velocity) * (streak.x + streak.y * rnd);
	}

	vColor = color;
	vColor.a *= isTail ? 0.15 : (0.6 + 0.4 * rnd);

	gl_Position = gl_ModelViewProjectionMatrix * vec4(pos, 1.0);
}
]]

local rainFragSrc = [[
#version 420 compatibility
in vec4 vColor;
void main()
{
	gl_FragColor = vColor;
}
]]

local ashVertSrc = [[
#version 420 compatibility

uniform float time;
uniform vec3  camPos;
uniform float density;
uniform float maxCount;
uniform vec3  volume;
uniform vec3  moved;    // as for the streaks
uniform vec2  grain;    // size: smallest, and how much more
uniform float sway;     // elmos it wanders to and fro
uniform vec4  color;

out vec4 vColor;

vec4 hash41(float p)
{
	vec4 p4 = fract(vec4(p) * vec4(0.1031, 0.1030, 0.0973, 0.1099));
	p4 += dot(p4, p4.wzxy + 33.33);
	return fract((p4.xxyz + p4.yzzw) * p4.zywx);
}

void main()
{
	if (float(gl_VertexID) >= density * maxCount) {
		vColor = vec4(0.0);
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		return;
	}

	vec4 rndv = hash41(float(gl_VertexID) + 0.7);
	float rnd = rndv.w;

	vec3 pos = rndv.xyz * volume;
	pos += mod(moved * ((4.0 + floor(rnd * 8.99)) / 8.0), volume);
	pos.x += sin(time * (0.5 + rnd)) * sway;
	pos.z += cos(time * (0.7 + rnd)) * sway;
	pos = mod(pos - camPos, volume) - 0.5 * volume + camPos;

	vec4 eyePos = gl_ModelViewMatrix * vec4(pos, 1.0);
	gl_PointSize = clamp((grain.x + grain.y * rnd) * 2000.0 / length(eyePos.xyz), 1.0, 12.0);

	vColor = color;
	vColor.a *= 0.4 + 0.6 * rnd;

	gl_Position = gl_ProjectionMatrix * eyePos;
}
]]

-- Procedural soft dot via gl_PointCoord: no more snowflake .tga dependency
local ashFragSrc = [[
#version 420 compatibility
in vec4 vColor;
void main()
{
	vec2  d  = gl_PointCoord - vec2(0.5);
	float r2 = dot(d, d);
	float a  = smoothstep(0.25, 0.05, r2);
	gl_FragColor = vec4(vColor.rgb, vColor.a * a);
}
]]

-- Long torn wisps of mist, snow or dust that run along the ground in a strong wind. Quads laid over
-- the terrain, each end at its own height; they swell and fade as they go
local wispVertSrc = [[
#version 420 compatibility

uniform float time;
uniform vec3  camPos;
uniform vec3  center;   // middle of the box, on the ground ahead of the camera
uniform float density;
uniform float maxCount;
uniform vec3  volume;
uniform vec3  moved;    // as for the streaks
uniform vec3  velocity;
uniform vec2  grain;    // half height in elmos: smallest, and how much more
uniform float stretch;  // half length over half height
uniform vec2  mapSize;
uniform sampler2D heightTex;
uniform vec4  color;

out vec4 vColor;
out vec3 vShape;        // xy: -1..1 across the quad, z: seed

const vec2 CORNERS[6] = vec2[6](vec2(-1, -1), vec2(1, -1), vec2(1, 1), vec2(1, 1), vec2(-1, 1), vec2(-1, -1));

vec4 hash41(float p)
{
	vec4 p4 = fract(vec4(p) * vec4(0.1031, 0.1030, 0.0973, 0.1099));
	p4 += dot(p4, p4.wzxy + 33.33);
	return fract((p4.xxyz + p4.yzzw) * p4.zywx);
}

float groundAt(vec2 xz)
{
	return max(textureLod(heightTex, (xz / 8.0 + 0.5) / vec2(textureSize(heightTex, 0)), 0.0).r, 0.0);
}

void main()
{
	int id = gl_VertexID / 6;
	vec4 rndv = hash41(float(id) + 0.7);
	float rnd = rndv.w, seed = fract(rnd * 13.7);
	vColor = vec4(0.0);
	vShape = vec3(0.0);
	gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
	if (float(id) >= density * maxCount) return;

	// each keeps to 0.75 to 1.25 of the speed, in eighths so that nothing jumps when moved wraps
	vec3 pos = rndv.xyz * volume + mod(moved * ((6.0 + floor(rnd * 4.99)) / 8.0), volume);
	pos = mod(pos - center, volume) - 0.5 * volume + center;
	if (any(lessThan(pos.xz, vec2(0.0))) || any(greaterThan(pos.xz, mapSize))) return;
	pos.y = groundAt(pos.xz);

	vec2  corner = CORNERS[gl_VertexID % 6];
	vec3  toCam  = camPos - pos;
	float dist   = max(length(toCam), 1.0);
	float size   = grain.x + grain.y * seed;
	vec3  along  = normalize(velocity);
	vec3  side   = normalize(cross(along, toCam));
	pos += along * corner.x * size * stretch + side * corner.y * size;
	pos.y = groundAt(pos.xz) + size * (0.45 + 0.45 * corner.y);

	float breath = sin(3.14159 * fract(time * (0.16 + 0.14 * seed) + rnd * 9.0));
	float rim = 1.0 - smoothstep(0.75, 1.0, length(pos.xz - center.xz) / (0.5 * volume.x));
	vColor = vec4(color.rgb, color.a * breath * breath * rim);
	pos += toCam * min(90.0 / dist, 0.3); // straight toward the eye, so that bumps do not cut it up
	vShape = vec3(corner, rnd * 50.0);
	gl_Position = gl_ModelViewProjectionMatrix * vec4(pos, 1.0);
}
]]

local wispFragSrc = [[
#version 420 compatibility
uniform float time;
in vec4 vColor;
in vec3 vShape;

float Rand(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float Noise(vec2 p) {
	vec2 i = floor(p), f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(Rand(i), Rand(i + vec2(1, 0)), f.x), mix(Rand(i + vec2(0, 1)), Rand(i + vec2(1, 1)), f.x), f.y);
}

void main()
{
	vec2 p = vShape.xy;
	vec2 q = vec2(p.x * 2.2 - time * 0.9, p.y * 2.6) + vShape.z;
	q.y += (Noise(vec2(p.x * 1.7 + vShape.z, vShape.z)) - 0.5) * 2.0;
	float n = Noise(q) * 0.6 + Noise(q * vec2(2.1, 2.7) + 7.0) * 0.4;
	float body = (1.0 - p.x * p.x) * (1.0 - p.y * p.y);
	gl_FragColor = vec4(vColor.rgb, vColor.a * body * smoothstep(0.28, 0.75, n));
}
]]

-- Ground impacts. Each point picks a fresh hashed XZ spot every life cycle,
-- reads the terrain height from $heightmap, and plays a short expand + fade.
-- Below sea level it sits on the water plane and draws a ring instead.
local splashVertSrc = [[
#version 420 compatibility

uniform sampler2D heightTex;
uniform float time;
uniform vec3  camPos;
uniform vec2  center;     // world xz the field wraps around (camera ground focus)
uniform float density;
uniform float maxCount;
uniform float area;       // field diameter
uniform vec2  mapSize;
uniform float life;       // seconds per impact cycle
uniform vec2  size;       // world diameter: land, water
uniform float viewHeight; // viewport height in pixels
uniform float lift;
uniform float waterRings; // 1 = rings on water, 0 = nothing below sea level (voidwater)
uniform vec4  color;

out vec4  vColor;
out float vPhase;
out float vWater;

// Integer hash (PCG). The float hash used for rain degrades once its input
// grows, and the cycle counter here grows for the whole match
uint pcg(uint v)
{
	uint state = v * 747796405u + 2891336453u;
	uint word  = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
	return (word >> 22u) ^ word;
}

float unit(uint h)
{
	return float(h >> 8u) * (1.0 / 16777216.0);
}

void cull()
{
	vColor = vec4(0.0);
	vPhase = 0.0;
	vWater = 0.0;
	gl_PointSize = 1.0;
	gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
}

void main()
{
	if (float(gl_VertexID) >= density * maxCount) {
		cull();
		return;
	}

	// stable per-point randoms: cycle rate variation and phase offset
	uint  id   = uint(gl_VertexID);
	uint  h0   = pcg(id);
	float rnd  = unit(h0);
	float offs = unit(pcg(h0));

	float cyc   = time / life * (0.8 + 0.4 * rnd) + offs;
	float phase = fract(cyc);

	// new position every cycle
	uint  h  = pcg(id ^ pcg(uint(cyc) + 0x9E3779B9u));
	float rx = unit(h);
	h = pcg(h);
	float rz = unit(h);

	vec2 xz = vec2(rx, rz) * area;
	xz = mod(xz - center, area) - 0.5 * area + center;

	if (any(lessThan(xz, vec2(0.0))) || any(greaterThan(xz, mapSize))) {
		cull();
		return;
	}

	// heightmap texel i sits at world coordinate 8 * i
	vec2  uv     = (xz / 8.0 + 0.5) / vec2(textureSize(heightTex, 0));
	float ground = textureLod(heightTex, uv, 0.0).r;
	bool  water  = ground < 0.0;

	// land splashes are quicker than water rings
	float p = water ? phase : phase / 0.6;
	if (p >= 1.0 || (water && waterRings < 0.5)) {
		cull();
		return;
	}

	vec3  pos   = vec3(xz.x, max(ground, 0.0), xz.y);
	vec3  toCam = camPos - pos;
	float dist  = max(length(toCam), 1.0);
	pos += toCam / dist * lift;

	// true world-space size in pixels
	float world = (water ? size.y : size.x) * (0.7 + 0.6 * rnd);
	float px    = world * gl_ProjectionMatrix[1][1] * viewHeight * 0.5 / dist;
	gl_PointSize = clamp(px, 1.0, 64.0);

	float fade = 1.0 - p;
	// circular field with a soft rim, so the wrap boundary is never a visible line
	float rim  = 1.0 - smoothstep(0.8, 1.0, length(xz - center) / (0.5 * area));

	vColor = color;
	vColor.a *= fade * (water ? 1.0 : fade) * rim * smoothstep(0.75, 2.5, px);
	vPhase = p;
	vWater = water ? 1.0 : 0.0;

	gl_Position = gl_ModelViewProjectionMatrix * vec4(pos, 1.0);
}
]]

-- Point sprites face the screen, so the shape is squashed vertically by the
-- camera pitch to make it read as lying flat on the ground
local splashFragSrc = [[
#version 420 compatibility

uniform float squash; // |camera forward y|: 1 looking straight down, smaller at grazing angles

in vec4  vColor;
in float vPhase;
in float vWater;

void main()
{
	vec2 d = gl_PointCoord - vec2(0.5);
	d.y /= squash;
	float r = length(d) * 2.0; // 0 at center, 1 at sprite edge

	float a;
	if (vWater > 0.5) {
		// thin ring expanding outward
		float radius = mix(0.15, 0.88, vPhase);
		float width  = mix(0.16, 0.08, vPhase);
		a = 1.0 - smoothstep(0.0, width, abs(r - radius));
	} else {
		// soft burst expanding outward, with a brighter core early on
		float radius = mix(0.35, 1.0, vPhase);
		a = 1.0 - smoothstep(radius * 0.3, radius, r);
		a += (1.0 - vPhase) * (1.0 - smoothstep(0.0, 0.25, r));
		a = min(a, 1.0);
	}

	gl_FragColor = vec4(vColor.rgb, vColor.a * a);
}
]]

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

local function CompileShader(name, vert, frag)
	local shader = glCreateShader({ vertex = vert, fragment = frag })
	if not shader then
		spEcho("[GFX Rain] " .. name .. " shader compilation failed")
		spEcho(glGetShaderLog())
		return nil
	end
	return shader
end

local function CacheUniforms(shader, t)
	t.time     = glGetUniformLocation(shader, "time")
	t.camPos   = glGetUniformLocation(shader, "camPos")
	t.density  = glGetUniformLocation(shader, "density")
	t.maxCount = glGetUniformLocation(shader, "maxCount")
	t.volume   = glGetUniformLocation(shader, "volume")
	t.moved    = glGetUniformLocation(shader, "moved")
	t.velocity = glGetUniformLocation(shader, "velocity")
	t.grain    = glGetUniformLocation(shader, "grain")
	t.sway     = glGetUniformLocation(shader, "sway")
	t.streak   = glGetUniformLocation(shader, "streak")
	t.center    = glGetUniformLocation(shader, "center")
	t.stretch   = glGetUniformLocation(shader, "stretch")
	t.mapSize   = glGetUniformLocation(shader, "mapSize")
	t.heightTex = glGetUniformLocation(shader, "heightTex")
	t.color    = glGetUniformLocation(shader, "color")
end

local function CacheSplashUniforms(shader, t)
	local names = {
		"heightTex", "time", "camPos", "center", "density", "maxCount", "area", "mapSize",
		"life", "size", "viewHeight", "lift", "waterRings", "color", "squash",
	}
	for i = 1, #names do
		t[names[i]] = glGetUniformLocation(shader, names[i])
	end
end

-- Where the camera is looking on the ground: the impact field wraps around
-- this point, since an RTS camera sits far above the terrain it is viewing
local function GetGroundFocus(cx, cy, cz, dx, dy, dz)
	local _, hit = spTraceScreenRay(vsx * 0.5, vsy * 0.5, true, false, false, false)
	if hit then
		return hit[1], hit[2], hit[3]
	end
	if dy < -0.01 and cy > 0 then
		local k = cy / -dy -- screen center misses the map: intersect the y = 0 plane instead
		return cx + dx * k, 0, cz + dz * k
	end
	return nil
end

-- Kept out of DrawWorld: Lua 5.1 caps a function at 60 upvalues
local function DrawSplashes(t, cx, cy, cz, visDensity, splashCount)
	local dx, dy, dz = spGetCameraDirection()
	local fx, fy, fz = GetGroundFocus(cx, cy, cz, dx, dy, dz)
	if fx then
		local ox, oy, oz = fx - cx, fy - cy, fz - cz
		local camDist = mathSqrt(ox * ox + oy * oy + oz * oz)
		-- zoom fade: impacts are sub-pixel shimmer from far away, so skip the pass
		local fade = (SPLASH_FADE[2] - camDist) / (SPLASH_FADE[2] - SPLASH_FADE[1])
		fade = mathMax(0, mathMin(1, fade))

		if fade > 0 and glTexture(0, "$heightmap") then
			if voidWater == nil then
				-- voidWater is a gl.GetMapRendering key (engine: LuaOpenGL::GetMapRendering).
				-- pcall so an unknown key on some other engine build cannot take the widget down
				local ok, isVoid = pcall(gl.GetMapRendering, "voidWater")
				voidWater = (ok and isVoid) and true or false
			end

			if SPLASH_ADDITIVE then
				glBlending(GL_SRC_ALPHA, GL_ONE)
			else
				glBlending(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA)
			end
			glPointSprite(true, true)

			local u = splashU
			glUseShader(splashShader)
			glUniformInt(u.heightTex, 0)
			glUniform(u.time, t)
			glUniform(u.camPos, cx, cy, cz)
			glUniform(u.center, fx, fz)
			glUniform(u.density, visDensity)
			glUniform(u.maxCount, MAX_SPLASHES)
			glUniform(u.area, SPLASH_AREA)
			glUniform(u.mapSize, Game.mapSizeX, Game.mapSizeZ)
			glUniform(u.life, SPLASH_LIFE)
			glUniform(u.size, SPLASH_SIZE[1], SPLASH_SIZE[2])
			glUniform(u.viewHeight, vsy)
			glUniform(u.lift, SPLASH_LIFT)
			glUniform(u.waterRings, voidWater and 0 or 1)
			glUniform(u.squash, mathMax(0.2, mathAbs(dy)))
			glUniform(u.color, SPLASH_RGBA[1], SPLASH_RGBA[2], SPLASH_RGBA[3], SPLASH_RGBA[4] * fade)
			splashVAO:DrawArrays(GL_POINTS, splashCount)

			glPointSprite(false, false)
			glTexture(0, false)
		end
	end
end

--------------------------------------------------------------------------------
-- Callins
--------------------------------------------------------------------------------

function widget:Initialize()
	if not glCreateShader then
		spEcho("[GFX Rain] no shader support, removing")
		widgetHandler:RemoveWidget()
		return
	end
	if not (gl.GetVBO and gl.GetVAO) then
		spEcho("[GFX Rain] no GL4 VBO/VAO support, removing")
		widgetHandler:RemoveWidget()
		return
	end

	rainShader = CompileShader("rain", rainVertSrc, rainFragSrc)
	ashShader  = CompileShader("ash", ashVertSrc, ashFragSrc)
	if not (rainShader and ashShader) then
		spEcho("[GFX Rain] removing")
		widgetHandler:RemoveWidget()
		return
	end
	CacheUniforms(rainShader, rainU)
	CacheUniforms(ashShader, ashU)
	-- the wisps are an extra: without them the rest still draws
	wispShader = CompileShader("wisp", wispVertSrc, wispFragSrc)
	if wispShader then
		CacheUniforms(wispShader, wispU)
		wispVAO, wispVBO = MakeVAO(LAYERS.wisps.count, 6) -- 6 verts per wisp (quad)
	end

	-- Ground impacts are optional: if anything fails, rain and ash still run
	splashShader = CompileShader("splash", splashVertSrc, splashFragSrc)
	if splashShader then
		CacheSplashUniforms(splashShader, splashU)
		splashVAO, splashVBO = MakeVAO(MAX_SPLASHES, 1) -- 1 vert per impact (point)
		if not splashVAO then
			glDeleteShader(splashShader)
			splashShader = nil
		end
	end
	if not splashShader then
		spEcho("[GFX Rain] ground splashes disabled")
	end
	vsx, vsy = Spring.GetViewGeometry()

	-- one set of points for all the streaks and one for all the motes, as big as the largest layer
	local streaks, motes = 0, 0
	for _, layer in pairs(LAYERS) do
		if layer.length then streaks = mathMax(streaks, layer.count) else motes = mathMax(motes, layer.count) end
	end
	streakVAO, streakVBO = MakeVAO(streaks, 2) -- 2 verts per streak (line)
	moteVAO, moteVBO = MakeVAO(motes, 1)       -- 1 vert per mote (point)
	if not (streakVAO and moteVAO) then
		spEcho("[GFX Rain] VBO creation failed, removing")
		widgetHandler:RemoveWidget()
		return
	end

	startTimer = spGetTimer()
end

function widget:ViewResize(newX, newY)
	vsx, vsy = newX, newY
end

function widget:Shutdown()
	if splashVAO then splashVAO:Delete() end
	if splashVBO then splashVBO:Delete() end
	if streakVAO then streakVAO:Delete() end
	if streakVBO then streakVBO:Delete() end
	if moteVAO then moteVAO:Delete() end
	if moteVBO then moteVBO:Delete() end
	if wispVAO then wispVAO:Delete() end
	if wispVBO then wispVBO:Delete() end
	if glDeleteShader then
		if rainShader then glDeleteShader(rainShader) end
		if ashShader then glDeleteShader(ashShader) end
		if wispShader then glDeleteShader(wispShader) end
		if splashShader then glDeleteShader(splashShader) end
	end
end

-- Lays out one layer's motion and density for this frame. Its travel is added up here rather than
-- worked out from the clock, so the wind can rise and turn without anything jumping.
local function SetLayer(shader, u, layer, amount, dt, wg, t, cx, cy, cz)
	local windX, windZ, wind = wg.windX or 0.89, wg.windZ or 0.45, wg.wind or 0
	local blow = layer.wind[1] + (layer.wind[2] - layer.wind[1]) * wind
	local vx, vy, vz = windX * blow, -layer.fall, windZ * blow
	local m, v = layer.moved, layer.volume
	m[1] = (m[1] + vx * dt) % (v[1] * 8)
	m[2] = (m[2] + vy * dt) % (v[2] * 8)
	m[3] = (m[3] + vz * dt) % (v[3] * 8)

	glUseShader(shader)
	glUniform(u.time, t)
	glUniform(u.camPos, cx, cy, cz)
	glUniform(u.density, amount)
	glUniform(u.maxCount, layer.count)
	glUniform(u.volume, v[1], v[2], v[3])
	glUniform(u.moved, m[1], m[2], m[3])
	glUniform(u.velocity, vx, vy, vz)
	if layer.additive then
		glBlending(GL_SRC_ALPHA, GL_ONE)
	else
		glBlending(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA)
	end
	-- lit things darken at night; dust takes the colour the map gives it
	local c = layer.color or wg.dustColor or RAIN_BASE_RGB
	local lit = layer.additive and 1 or 1 - 0.6 * (wg.night or 0)
	return c[1] * lit, c[2] * lit, c[3] * lit
end

local function DrawStreaks(layer, amount, dt, wg, t, cx, cy, cz, alpha, dim)
	local r, g, b = SetLayer(rainShader, rainU, layer, amount, dt, wg, t, cx, cy, cz)
	glLineWidth(layer.width)
	glUniform(rainU.streak, layer.length[1], layer.length[2] - layer.length[1])
	glUniform(rainU.color, r * dim, g * dim, b * dim, alpha)
	streakVAO:DrawArrays(GL_LINES, mathFloor(amount * layer.count) * 2)
	glLineWidth(1.0)
end

local function DrawMotes(layer, amount, dt, wg, t, cx, cy, cz)
	local r, g, b = SetLayer(ashShader, ashU, layer, amount, dt, wg, t, cx, cy, cz)
	glPointSprite(true, true)
	glUniform(ashU.grain, layer.grain[1], layer.grain[2] - layer.grain[1])
	glUniform(ashU.sway, layer.sway)
	glUniform(ashU.color, r, g, b, layer.alpha)
	moteVAO:DrawArrays(GL_POINTS, mathFloor(amount * layer.count))
	glPointSprite(false, false)
end

local function DrawWisps(amount, dt, wg, t, cx, cy, cz)
	local layer = LAYERS.wisps
	local fx, fy, fz = GetGroundFocus(cx, cy, cz, spGetCameraDirection())
	if not (wispVAO and fx and glTexture(0, "$heightmap")) then
		return
	end
	-- the box lies ahead of the camera, but never so far that the near ground is bare
	local reach = mathMin(1, 0.4 * layer.volume[1] / mathMax(1, mathSqrt((fx - cx) ^ 2 + (fz - cz) ^ 2)))
	layer.color = wg.windColor
	local r, g, b = SetLayer(wispShader, wispU, layer, amount, dt, wg, t, cx, cy, cz)
	local lit, pale = 1 - 0.6 * (wg.night or 0), layer.pale
	glUniform(wispU.center, cx + (fx - cx) * reach, fy, cz + (fz - cz) * reach)
	glUniform(wispU.grain, layer.grain[1], layer.grain[2] - layer.grain[1])
	glUniform(wispU.stretch, layer.stretch)
	glUniform(wispU.mapSize, Game.mapSizeX, Game.mapSizeZ)
	glUniformInt(wispU.heightTex, 0)
	glUniform(wispU.color, r + (lit - r) * pale, g + (lit - g) * pale, b + (lit - b) * pale, layer.alpha)
	wispVAO:DrawArrays(GL_TRIANGLES, mathFloor(amount * layer.count) * 6)
	glTexture(0, false)
end

function widget:DrawWorld()
	if not startTimer then
		return
	end

	-- Nothing falls without the Weather widget: it knows what this map allows
	local wg = WG.weather
	if not (wg and wg.rain) then
		return
	end
	local rainAmount = FORCE_RAIN >= 0 and FORCE_RAIN or wg.rain
	local snow, dust, ash, wind = wg.snow or 0, wg.dust or 0, wg.ash or 0, wg.wind or 0
	local gale = mathMax(0, wind - 0.3) / 0.7 -- a breeze carries no debris
	local t = spDiffTimers(spGetTimer(), startTimer)
	local dt = mathMin(0.25, t - lastTime)
	lastTime = t
	if mathMax(rainAmount, snow, dust, ash, gale) < MIN_VISIBLE then
		return
	end

	local cx, cy, cz = spGetCameraPosition()
	local visDensity = rainAmount ^ RAIN_DENSITY_EXP
	local splashCount = splashShader and mathFloor(visDensity * MAX_SPLASHES) or 0

	if DEBUG then
		local now = os.clock()
		if now - debugLast > 1 then
			debugLast = now
			spEcho(string.format("[GFX Rain] rain=%.2f snow=%.2f dust=%.2f ash=%.2f wind=%.2f", rainAmount, snow, dust, ash, wind))
		end
	end

	glDepthTest(GL_LEQUAL) -- terrain still occludes particles behind hills
	glDepthMask(false)

	-- Ground impacts (drawn first so the streaks layer over them)
	if splashCount > 0 and rainAmount >= MIN_VISIBLE then
		DrawSplashes(t, cx, cy, cz, visDensity, splashCount)
	end

	if rainAmount >= MIN_VISIBLE then
		DrawStreaks(LAYERS.rain, visDensity, dt, wg, t, cx, cy, cz, RAIN_ALPHA * visDensity ^ 0.25, 1 - DENSITY_DIMMING * visDensity)
	end
	if dust >= MIN_VISIBLE then
		DrawStreaks(LAYERS.dust, dust, dt, wg, t, cx, cy, cz, LAYERS.dust.alpha, 1)
	end
	if gale >= MIN_VISIBLE and rainAmount < 0.3 then
		DrawWisps(gale, dt, wg, t, cx, cy, cz)
	end
	if gale >= MIN_VISIBLE and snow < 0.3 then
		if snow + dust + rainAmount < 0.3 then -- bare gusts show only when nothing else rides them
			DrawStreaks(LAYERS.gusts, gale, dt, wg, t, cx, cy, cz, LAYERS.gusts.alpha, 1)
		end
		DrawMotes(LAYERS.debris, gale, dt, wg, t, cx, cy, cz)
	end
	if snow >= MIN_VISIBLE then
		DrawMotes(LAYERS.snow, snow, dt, wg, t, cx, cy, cz)
	end
	if ash >= MIN_VISIBLE then
		DrawMotes(LAYERS.ash, ash, dt, wg, t, cx, cy, cz)
	end

	glUseShader(0)
	glBlending(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA)
	glDepthMask(true)
	glDepthTest(true)
end
