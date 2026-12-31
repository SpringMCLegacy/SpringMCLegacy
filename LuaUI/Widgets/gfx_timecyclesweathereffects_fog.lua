function widget:GetInfo()
	return {
		name      = "GFX Fog",
		desc      = "An even distance haze, and volumetric fog in great drifting banks that also pools in low ground, takes sun shafts and shadows, and has local coloured volumes. Driven by the Weather widget",
		author    = "trepan, user, aegis, jK, Doo (volumetric rewrite 2026)",
		date      = "2026-11-10",
		version   = "5.0",
		license   = "GNU GPL, v2 or later",
		layer     = 1,
		enabled   = true,
	}
end

--------------------------------------------------------------------------------
--
--  Version 4 treated fog as one uniform slab: the length of the view ray inside
--  it, faded to one colour. This one marches each view ray through a density
--  field at reduced resolution and blends the result over the scene:
--
--    density   falls off with height above a heavily blurred copy of the
--              terrain, so fog lies over the land at every level, pools in
--              whatever is lower than its surroundings and lets ridges and
--              mesas stand clear; two octaves of drifting 3D noise carve it
--              (wisps, a ragged top)
--    light     every step asks the sun's shadow map whether it is lit, so
--              hills and units cast shafts of shadow through the fog and
--              sunlit fog glows, more so looking toward the sun
--    volumes   up to MAX_VOLUMES local blobs with their own colour, density
--              and glow, placed by other widgets (WG.fog.AddVolume) or by
--              gadgets (Script.LuaUI.FogVolumeAdd). Battle smoke uses them.
--
--  How much fog there is still comes from the Weather widget (rain, heat),
--  plus a little standing mist that thickens at night. Colour is Weather's fog
--  colour lit by the scene's sun and ambient light, so it follows the time of
--  day by itself.
--
--  Cost is steps x pixels / RES_DIV^2; the shadow lookups are the dear part.
--  WG.fog.SetQuality(0..3) trades it down: 0 off, 1 low (no shafts),
--  2 medium, 3 high.
--
--------------------------------------------------------------------------------

--------------------------------------------------------------------------------
-- Tuning
--------------------------------------------------------------------------------

local TUNE = {
	-- how much fog (0..1) before Weather adds rain / heat haze
	baseMist      = 0.20,   -- standing mist by day
	nightMist     = 0.22,   -- more of it at full night
	amountMult    = 1.0,    -- overall multiplier (the options menu sets this)

	-- the haze: thin, even air over the whole map that hides the distance
	-- (Weather strengthens it for dust storms, blizzards and the like)
	hazeDensity   = 0.000035, -- extinction per elmo at the lowest ground
	hazeHeight    = 900,    -- it thins by e every this much above that

	-- the banks: huge patches of fog with clearer land between them
	bankPeriod    = 16000,  -- elmos until the pattern repeats; patches are about a quarter of it
	bankCover     = 0.35,   -- share of the map under a bank in calm weather
	bankOutside   = 0.18,   -- fog left between the banks, lying in the low ground
	bankLift      = 1.3,    -- scale heights a bank stands above the low fog
	bankSoft      = 0.09,   -- how soft its edge is

	-- density
	densityFull   = 0.0010, -- extinction per elmo at the fog base when the amount is 1
	falloff       = 120,    -- scale height (elmos): the fog thins by e every this much above its base
	blurRadius    = 520,    -- the base is the terrain blurred over this radius (elmos)
	baseBias      = -0.25,  -- base offset in scale heights (negative = thinner on level ground)
	topScales     = 3.2,    -- the march stops this many scale heights above the highest base

	-- noise (world elmos per repeat of the 64^3 noise cube)
	noiseScale1   = 1500,
	noiseScale2   = 430,
	noiseAmount   = 0.85,   -- 0 = smooth layer, 1 = fully carved by noise
	noiseHeight   = 0.9,    -- how far (in scale heights) noise pushes the top up and down
	windSpeed     = 14,     -- elmos per second the fog drifts (along the map wind)

	-- colour and light. Fog is near white and takes its colour from the light
	-- that falls on it; only this share comes from the map's own fog colour.
	-- (Painted fully in that colour it vanished on maps whose fog colour
	-- matches their ground, which is most of them.)
	fogWhite      = 0.92,
	mapTint       = 0.35,
	sunScatter    = 1.25,   -- sunlit fog brightness
	ambScatter    = 0.85,   -- shadowed fog brightness
	anisotropy    = 0.55,   -- forward scattering: fog toward the sun glows
	glareKnee     = 0.58,   -- fog brighter than this is held back more and more ...
	glareMax      = 0.78,   -- ... and never gets past this (1 = white), whatever the map's sun
	maxDist       = 28000,  -- view rays are not marched past this
	fullSteps     = 14000,  -- rays longer than this get more steps, so that far fog costs no detail nearby
	edgeFade      = 2800,   -- the layer fades out over this distance past the map's edge

	-- battle smoke: a dark volume where a unit with a big death explosion died
	battleSmoke   = true,
	smokeMinAoE   = 110,
	smokeLife     = 26,     -- seconds
	smokeColor    = { 0.27, 0.25, 0.23 },
	smokeDensity  = 0.0050,

	-- third-person direct control: a wall of haze where the view ends. How far away it
	-- stands is SIGHT_RANGE in gui_shooter_control.lua
	wallDepth     = 700,    -- it thickens over this distance before the view ends
	wallOpacity   = 0.8,    -- how much of what lies behind it is hidden (1 = everything)
	wallHeight    = 60,     -- against the sky it is full up to this height above the ground ...
	wallFade      = 620,    -- ... and thins out over this much more
	wallRoll      = 260,    -- before the end it lies on the ground, about this deep
	wallNoise     = 0.7,    -- how uneven it is (0 = level); only broad swells reach its top
}

local MAX_VOLUMES = 8

-- per quality: march steps, resolution divisor, shadow lookups
local QUALITY = {
	[1] = { steps = 12, div = 4, shadows = false },
	[2] = { steps = 22, div = 3, shadows = true  },
	[3] = { steps = 40, div = 2, shadows = true  },
}
local quality = 2

local DEBUG = false -- echoes the fog state every 120 draw frames

--------------------------------------------------------------------------------
-- Speedups
--------------------------------------------------------------------------------

local glCreateTexture      = gl.CreateTexture
local glDeleteTexture      = gl.DeleteTexture
local glCopyToTexture      = gl.CopyToTexture
local glRenderToTexture    = gl.RenderToTexture
local glTexture            = gl.Texture
local glBlending           = gl.Blending
local glDepthTest          = gl.DepthTest
local glDepthMask          = gl.DepthMask
local glCulling            = gl.Culling
local glGetAtmosphere      = gl.GetAtmosphere
local spEcho               = Spring.Echo
local spGetWind            = Spring.GetWind
local spGetTimer           = Spring.GetTimer
local spDiffTimers         = Spring.DiffTimers

local max, min, floor, sqrt = math.max, math.min, math.floor, math.sqrt

local GL_DEPTH_COMPONENT24 = 0x81A6
local GL_RGBA16F           = 0x881A
local GL_R32F              = 0x822E

-- Portable package: everything this widget needs beyond the engine ships in SUPPORT_DIR. Each
-- file is looked for there first and then where Recoil games usually keep their own copy, so the
-- package works whether or not the game has these already.
local SUPPORT_DIR = "LuaUI/weather_support/"
local function FirstExisting(paths)
	for i = 1, #paths do
		if VFS.FileExists(paths[i]) then return paths[i] end
	end
end
local NOISE_TEX = FirstExisting({ -- a 64^3 noise cube
	SUPPORT_DIR .. "noise64_cube_3.dds",
	-- Zero-K ships the same cube in ModelMaterials_GL4/ (note the casing)
	"ModelMaterials_GL4/noise64_cube_3.dds",
	"modelmaterials_gl4/noise64_cube_3.dds",
	"LuaUI/images/noisetextures/noise64_cube_3.dds",
})

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local LuaShader, InstanceVBOTable
local marchShader, compositeShader, wallShader
local quadVAO
local depthTexture, fogTexture
local vsx, vsy, vpx, vpy = 1, 1, 0, 0
local fsx, fsy = 1, 1

local fogBottom, fogTop = 0, 500 -- lowest and highest fog base on the map
local baseTexture                 -- the blurred terrain, one texel per ~1/256 of the map
local baseTextureAge = 1e9
local blurShader
local bankTexture, bankShader       -- where the fog banks lie: a pattern that tiles, drawn once
local BANK_TEX_SIZE = 256
local BASE_TEX_SIZE = 256
local BASE_REFRESH = 20           -- seconds between re-blurs (terrain deforms)
local timer0 = spGetTimer()
local windOffX, windOffZ = 0, 0
local lastNow = 0

-- local volumes: id -> {x, y, z, radius, height, r, g, b, density, emission, noise, born, life, fadeIn, fadeOut}
local volumes = {}
local volumeCount = 0
local nextVolumeID = 1

--------------------------------------------------------------------------------
-- Shaders
--------------------------------------------------------------------------------

local quadVS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack : require
layout (location = 0) in vec4 pos; // xy = clip position, zw = uv
out vec2 uv;
out float gl_ClipDistance[4]; // the engine has some of these switched on before particles
void main() {
	gl_ClipDistance[0] = gl_ClipDistance[1] = gl_ClipDistance[2] = gl_ClipDistance[3] = 1.0;
	uv = pos.zw;
	gl_Position = vec4(pos.xy, 0.0, 1.0);
}
]]

local marchFS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack : require
#line 20000
//__ENGINEUNIFORMBUFFERDEFS__

#define MAX_VOLUMES 8
#define DEPTH_CLIP01 __DEPTH_CLIP01__
// shadow lookups only this close to the eye: farther than this, the shadow
// map's resolution makes consecutive march steps flip lit/shadow, which reads
// as zebra stripes in distant fog. Far fog is treated as fully lit.
#define SHADOW_MAX_DIST 5000.0

uniform sampler2D depthTex;
uniform sampler2DShadow shadowTex;
uniform sampler3D noiseTex;
uniform sampler2D baseTex; // blurred terrain height: where the fog layer sits
uniform sampler2D bankTex; // the pattern of the fog banks, spread evenly over 0..1

uniform vec4 fogColorDensity; // rgb = fog tint, a = extinction per elmo at the base
uniform vec4 fogShape;        // x = base bias (scale heights), y = scale height, z = march bottom, w = march top
uniform vec4 noiseParams;     // x = 1/scale1, y = 1/scale2, z = amount, w = height push (scale heights)
uniform vec4 lightParams;     // x = sun scatter, y = ambient scatter, z = anisotropy, w = 1 if shadows
uniform vec4 marchParams;     // x = steps, y = max distance, z = wind offset x, w = wind offset z

uniform vec4 bankParams;      // x = 1/period, yz = drift, w = the pattern is a bank above this
uniform vec4 bankShape;       // x = fog between banks, y = lift (scale heights), z = edge softness
uniform vec4 haze;            // x = extinction per elmo, y = scale height, z = height of its base
uniform vec3 hazeColor;

uniform float fullSteps;      // ray length (elmos) that the step count is meant for
uniform vec2 glare;           // brightness where fog starts to be held back, and its limit
uniform float edgeFade;       // elmos past the map edge over which the layer fades out
uniform int numVolumes;
uniform vec4 volPos[MAX_VOLUMES]; // xyz = centre, w = radius
uniform vec4 volCol[MAX_VOLUMES]; // rgb = colour, a = extinction per elmo at the centre
uniform vec4 volExt[MAX_VOLUMES]; // x = radius / height (y squash), y = emission, z = noise amount

in vec2 uv;
out vec4 fragColor;

// Interleaved gradient noise (Jimenez): a cheap dither that blurs away cleanly
float IGN(vec2 p) {
	return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

// Sun and sky together light the fog well past white on most maps: keep the colour, bend the
// brightness over toward a limit
vec3 Tame(vec3 c) {
	float m = max(c.r, max(c.g, c.b));
	if (m <= glare.x) return c;
	float span = glare.y - glare.x;
	return c * ((glare.x + span * (1.0 - exp((glare.x - m) / span))) / m);
}

void main() {
	float depth = texture(depthTex, uv).x;
	// the engine uses a 0..1 clip-space depth where the driver allows it
	#if DEPTH_CLIP01
		vec4 wp4 = cameraViewProjInv * vec4(uv * 2.0 - 1.0, depth, 1.0);
	#else
		vec4 wp4 = cameraViewProjInv * vec4(vec3(uv, depth) * 2.0 - 1.0, 1.0);
	#endif
	vec3 worldPos = wp4.xyz / wp4.w;
	vec3 eye = cameraViewInv[3].xyz;
	vec3 toPoint = worldPos - eye;
	float len = length(toPoint);
	vec3 dir = toPoint / max(len, 0.001);
	len = min(len, marchParams.y);

	// the part of the ray between the march bottom and top
	float tmin = 0.0;
	float tmax = len;
	if (abs(dir.y) > 0.0001) {
		float ta = (fogShape.z - eye.y) / dir.y;
		float tb = (fogShape.w - eye.y) / dir.y;
		tmin = max(tmin, min(ta, tb));
		tmax = min(tmax, max(ta, tb));
	} else if (eye.y < fogShape.z || eye.y > fogShape.w) {
		tmax = -1.0;
	}
	int steps = tmax > tmin ? int(marchParams.x * max((tmax - tmin) / fullSteps, 1.0)) : 0;
	float ds = (tmax - tmin) / float(max(steps, 1));
	// static dither: the original animated this offset, which shimmered in
	// distant fog (there is no TAA here to average the animation away)
	float t = tmin + ds * IGN(gl_FragCoord.xy);

	// how much light fog scatters toward the eye from the sun's direction
	float g = lightParams.z;
	float cosT = dot(dir, normalize(sunDir.xyz));
	float hg = (1.0 - g * g) / pow(max(1.0 + g * g - 2.0 * g * cosT, 0.001), 1.5);
	float phase = min(mix(1.0, hg, 0.6), 3.5);

	vec3 sunLight = sunDiffuseMap.rgb * lightParams.x * phase;
	vec3 ambLight = (sunAmbientMap.rgb + 0.25 * sunDiffuseMap.rgb) * lightParams.y;
	vec3 windOff = vec3(marchParams.z, 0.0, marchParams.w);

	vec3 scatter = vec3(0.0);
	float trans = 1.0;

	for (int i = 0; i < steps; i++) {
		vec3 p = eye + dir * t;
		float d = t; // distance of this sample from the eye
		t += ds;

		// Two octaves of drifting noise, the second drifting the other way a
		// little faster. Distance LOD: at range the march undersamples these
		// octaves (step length >> their period) and they draw zebra stripes,
		// so each octave fades toward its 0.5 mean with distance -- the fine
		// 430-elmo octave first, the 1500-elmo one farther out. At n = 0.5 the
		// carve term is neutral, so distant fog stays dense but goes smooth;
		// the fetches are also skipped entirely once an octave is faded out.
		float dFade1 = 1.0 - smoothstep(7000.0, 11000.0, d);
		float dFade2 = 1.0 - smoothstep(2500.0, 6000.0, d);
		float n1 = 0.5;
		float n2 = 0.5;
		if (dFade1 > 0.001) n1 = textureLod(noiseTex, (p + windOff) * noiseParams.x, 0.0).a;
		if (dFade2 > 0.001) n2 = textureLod(noiseTex, (p - windOff * 1.7).zyx * noiseParams.y, 0.0).a;
		float n = 0.5 + (n1 - 0.5) * 0.65 * dFade1 + (n2 - 0.5) * 0.35 * dFade2;

		// the layer: exponential in height, its top pushed up and down by the noise
		float base = textureLod(baseTex, p.xz / mapSize.xy, 0.0).r;
		float h = (p.y - base) / fogShape.y - fogShape.x - (n - 0.5) * noiseParams.w;
		// the banks: great patches where the fog is full and stands tall enough to roll over
		// hills; between them only a little is left lying in the low ground
		float bank = textureLod(bankTex, (p.xz + bankParams.yz) * bankParams.x, 0.0).r + (n - 0.5) * 0.12;
		bank = smoothstep(bankParams.w - bankShape.z, bankParams.w + bankShape.z, bank);
		h -= bank * bankShape.y;
		float dGlobal = fogColorDensity.a * exp(-max(h, 0.0)) * mix(bankShape.x, 1.0, bank);
		dGlobal *= mix(1.0, 2.0 * smoothstep(0.28, 0.72, n), noiseParams.z);
		// no land past the map's edge: the layer thins out into a soft bank there
		vec2 outside = max(max(-p.xz, p.xz - mapSize.xy), vec2(0.0));
		dGlobal *= 1.0 - smoothstep(0.0, edgeFade, length(outside));

		float sigma = dGlobal;
		vec3 albedo = fogColorDensity.rgb * dGlobal;
		vec3 emission = vec3(0.0);

		for (int v = 0; v < numVolumes; v++) {
			vec3 q = p - volPos[v].xyz;
			q.y *= volExt[v].x;
			float d2 = dot(q, q) / (volPos[v].w * volPos[v].w);
			if (d2 < 1.0) {
				float f = 1.0 - d2;
				float dv = volCol[v].a * f * f * mix(1.0, 2.0 * n, volExt[v].z);
				sigma += dv;
				albedo += volCol[v].rgb * dv;
				emission += volCol[v].rgb * dv * volExt[v].y;
			}
		}

		if (sigma > 0.000001) {
			albedo /= sigma;
			float lit = 1.0;
			if (lightParams.w > 0.5 && d < SHADOW_MAX_DIST) {
				vec3 sc = (shadowView * vec4(p, 1.0)).xyz;
				sc.xy += vec2(0.5);
				if (all(greaterThan(sc.xy, vec2(0.0))) && all(lessThan(sc.xy, vec2(1.0)))) {
					lit = texture(shadowTex, sc);
				}
			}
			float a = 1.0 - exp(-sigma * ds);
			scatter += trans * (a * Tame(albedo * (sunLight * lit + ambLight)) + emission * ds);
			trans *= 1.0 - a;
			if (trans < 0.01) {
				trans = 0.0;
				break;
			}
		}
	}

	// The haze lies between the eye and all of that: even everywhere on the map, thinning slowly with
	// height, so its share of the ray has a plain formula and needs no march
	float rise = dir.y / haze.y;
	len = min(len, fullSteps); // it is as thick as it gets by then, and more would white out the horizon
	float air = abs(rise * len) > 0.0001 ? (1.0 - exp(-rise * len)) / rise : len;
	float hazeTrans = exp(-haze.x * air * exp(-max(eye.y - haze.z, 0.0) / haze.y));
	vec3 hazeLight = sunDiffuseMap.rgb * lightParams.x * mix(1.0, phase, 0.35) + ambLight;
	scatter = Tame(hazeColor * hazeLight) * (1.0 - hazeTrans) + hazeTrans * scatter;
	trans *= hazeTrans;

	fragColor = vec4(scatter, trans);
}
]]

-- Blends the reduced-resolution fog over the scene. A 3x3 tent blur removes
-- the march's dither; taps whose scene depth is far from this pixel's are
-- weighted down so fog does not smear across the edges of units and cliffs.
local compositeFS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack : require
#line 30000
uniform sampler2D fogTex;
uniform sampler2D depthTex;
uniform vec2 fogTexel; // 1 / fog texture size

in vec2 uv;
out vec4 fragColor;

float Lin(float d) { // monotonic stand-in for linear depth, enough for edge weights
	return 1.0 / max(1.0 - d, 0.00002);
}

void main() {
	float here = Lin(texture(depthTex, uv).x);
	vec4 sum = vec4(0.0);
	float wsum = 0.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 o = vec2(float(x), float(y)) * fogTexel;
			float there = Lin(texture(depthTex, uv + o).x);
			float w = (2.0 - abs(float(x))) * (2.0 - abs(float(y)));
			w *= 1.0 / (1.0 + 40.0 * abs(there - here) / here);
			sum += texture(fogTex, uv + o) * w;
			wsum += w;
		}
	}
	fragColor = sum / wsum; // rgb = light scattered toward the eye, a = what is left of the scene
}
]]

-- The end of the view in third-person direct control: a round wall of haze about the
-- Mech. Everything behind it is veiled in the haze's own colour (wallOpacity). It hugs the ground
-- as it thickens, and only its soft top lets the sky through.
local wallFS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack : require
#line 35000
//__ENGINEUNIFORMBUFFERDEFS__
#define DEPTH_CLIP01 __DEPTH_CLIP01__
// The engine draws the sky as a box at the far plane, and its depth is rounded to a step below 1.0
// over whole triangles of it. Asking for exactly 1.0 painted those over as if they were land.
#define SKY_DEPTH 0.999999

uniform sampler2D depthTex;
uniform sampler3D noiseTex;
uniform sampler2D baseTex;

uniform vec4 wallCentre;  // xyz = the Mech, w = where the view ends
uniform vec4 wallShape;   // x = depth, y = height, z = fade above that, w = depth of the roll on the ground
uniform vec4 wallNoise;   // x = 1/scale, y = strength, zw = wind offset
uniform float wallOpacity;
uniform vec3 hazeColor;
uniform vec3 lightParams; // sun scatter, ambient scatter, anisotropy
uniform vec2 glare;

in vec2 uv;
out vec4 fragColor;

vec3 Tame(vec3 c) { // as in the march
	float m = max(c.r, max(c.g, c.b));
	if (m <= glare.x) return c;
	float span = glare.y - glare.x;
	return c * ((glare.x + span * (1.0 - exp((glare.x - m) / span))) / m);
}

float Base(vec2 xz) {
	return textureLod(baseTex, clamp(xz / mapSize.xy, 0.0, 1.0), 0.0).r;
}

float Noise(vec3 p) {
	p += vec3(wallNoise.z, 0.0, wallNoise.w);
	return textureLod(noiseTex, p * wallNoise.x, 0.0).a * 0.65
		+ textureLod(noiseTex, p.zyx * wallNoise.x * 3.1, 0.0).a * 0.35;
}

void main() {
	float depth = texture(depthTex, uv).x;
	#if DEPTH_CLIP01
		vec4 wp4 = cameraViewProjInv * vec4(uv * 2.0 - 1.0, depth, 1.0);
	#else
		vec4 wp4 = cameraViewProjInv * vec4(vec3(uv, depth) * 2.0 - 1.0, 1.0);
	#endif
	vec3 worldPos = wp4.xyz / wp4.w;
	vec3 eye = cameraViewInv[3].xyz;
	vec3 dir = normalize(worldPos - eye);
	float range = wallCentre.w;
	float wall = 0.0;

	if (depth < SKY_DEPTH) {
		// something solid: gone at the end of the view, and the ground goes first
		float r = length(worldPos.xz - wallCentre.xz);
		float s = clamp((r - range + wallShape.x) / wallShape.x, 0.0, 1.0);
		if (s <= 0.0) discard;
		s = clamp(s + (Noise(worldPos) - 0.5) * wallNoise.y * 4.0 * s * (1.0 - s) * 0.5, 0.0, 1.0);
		float lift = clamp((worldPos.y - Base(worldPos.xz)) / wallShape.w, 0.0, 1.0);
		wall = (r >= range) ? 1.0 : smoothstep(0.0, 1.0, pow(s, mix(0.8, 2.0, lift)));
	} else {
		// sky: how high above the ground does this ray leave the circle?
		vec2 o = eye.xz - wallCentre.xz;
		float a = max(dot(dir.xz, dir.xz), 0.000001);
		float b = dot(o, dir.xz);
		float c = dot(o, o) - range * range;
		float t = (-b + sqrt(max(b * b - a * c, 0.0))) / a;
		vec3 p = eye + dir * t;
		float h = p.y - max(Base(p.xz), wallCentre.y);
		// broad, gentle swells only: finer noise draws a torn edge against the sky
		vec3 q = p + vec3(wallNoise.z, 0.0, wallNoise.w);
		h -= (textureLod(noiseTex, q * wallNoise.x * 0.15, 0.0).a - 0.5) * wallNoise.y * wallShape.z * 0.5;
		wall = 1.0 - smoothstep(wallShape.y, wallShape.y + wallShape.z, h);
	}
	if (wall < 0.002) discard;

	// the colour the march gives the haze
	float g = lightParams.z;
	float hg = (1.0 - g * g) / pow(max(1.0 + g * g - 2.0 * g * dot(dir, normalize(sunDir.xyz)), 0.001), 1.5);
	float phase = min(mix(1.0, hg, 0.6), 3.5);
	vec3 light = sunDiffuseMap.rgb * lightParams.x * mix(1.0, phase, 0.35)
		+ (sunAmbientMap.rgb + 0.25 * sunDiffuseMap.rgb) * lightParams.y;
	fragColor = vec4(Tame(hazeColor * light), wall * wallOpacity);
}
]]

-- The terrain, blurred: each texel is the average height (sea counted as its
-- surface) of the ground around it. Drawn rarely, into a small texture.
local blurFS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack : require
#line 40000
uniform sampler2D heightmapTex;
uniform vec2 blurUV; // blur radius as a fraction of the map, per axis

in vec2 uv;
out vec4 fragColor;

void main() {
	float sum = 0.0;
	float wsum = 0.0;
	for (int y = -4; y <= 4; y++) {
		for (int x = -4; x <= 4; x++) {
			vec2 o = vec2(float(x), float(y)) / 4.0;
			float w = exp(-2.5 * dot(o, o));
			float h = textureLod(heightmapTex, clamp(uv + o * blurUV, 0.002, 0.998), 0.0).x;
			sum += max(h, 0.0) * w;
			wsum += w;
		}
	}
	fragColor = vec4(sum / wsum, 0.0, 0.0, 1.0);
}
]]

-- The banks: soft noise that tiles, bent by more noise so the patches get lobes and
-- inlets, then levelled so that a threshold of 0.65 leaves about 35% of it above
local bankFS = [[
#version 420
#line 50000
in vec2 uv;
out vec4 fragColor;

float Hash(vec2 p, float cells) {
	p = mod(p, cells);
	vec3 q = fract(vec3(p.xyx) * 0.1031 + 0.37);
	q += dot(q, q.yzx + 33.33);
	return fract((q.x + q.y) * q.z);
}
float Noise(vec2 p, float cells) {
	vec2 i = floor(p), f = p - i;
	f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	return mix(mix(Hash(i, cells), Hash(i + vec2(1, 0), cells), f.x),
		mix(Hash(i + vec2(0, 1), cells), Hash(i + vec2(1, 1), cells), f.x), f.y);
}

void main() {
	vec2 bend = vec2(Noise(uv * 8.0 + 3.0, 8.0), Noise(uv * 8.0 + 5.0, 8.0)) - 0.5;
	vec2 p = uv + bend * 0.11;
	float n = Noise(p * 5.0, 5.0) * 0.66 + Noise(p * 11.0, 11.0) * 0.24 + Noise(p * 23.0, 23.0) * 0.10;
	fragColor = vec4(1.0 / (1.0 + exp(-(n - 0.5) / 0.095)), 0.0, 0.0, 1.0);
}
]]

--------------------------------------------------------------------------------
-- Resources
--------------------------------------------------------------------------------

local function DeleteTextures()
	if depthTexture then glDeleteTexture(depthTexture); depthTexture = nil end
	if fogTexture then glDeleteTexture(fogTexture); fogTexture = nil end
end

local function DrawQuad()
	quadVAO:DrawArrays(GL.TRIANGLES)
end

local function RefreshBaseTexture()
	blurShader:Activate()
	blurShader:SetUniform("blurUV", TUNE.blurRadius / Game.mapSizeX, TUNE.blurRadius / Game.mapSizeZ)
	glTexture(0, "$heightmap")
	glBlending(false)
	glRenderToTexture(baseTexture, DrawQuad)
	glTexture(0, false)
	blurShader:Deactivate()
	baseTextureAge = 0
end

local function DrawBankTexture()
	bankShader:Activate()
	glBlending(false)
	glRenderToTexture(bankTexture, DrawQuad)
	bankShader:Deactivate()
	bankShader:Finalize()
	bankShader = nil
end

local function CreateTextures()
	DeleteTextures()
	if WG.fog then WG.fog.depthTexture = nil end
	vsx, vsy, vpx, vpy = Spring.GetViewGeometry()
	local q = QUALITY[quality] or QUALITY[2]
	fsx, fsy = max(1, floor(vsx / q.div)), max(1, floor(vsy / q.div))

	depthTexture = glCreateTexture(vsx, vsy, {
		format     = GL_DEPTH_COMPONENT24,
		min_filter = GL.NEAREST,
		mag_filter = GL.NEAREST,
		wrap_s     = GL.CLAMP_TO_EDGE,
		wrap_t     = GL.CLAMP_TO_EDGE,
	})
	fogTexture = glCreateTexture(fsx, fsy, {
		format     = GL_RGBA16F,
		border     = false,
		min_filter = GL.LINEAR,
		mag_filter = GL.LINEAR,
		wrap_s     = GL.CLAMP_TO_EDGE,
		wrap_t     = GL.CLAMP_TO_EDGE,
		fbo        = true,
	})
	return depthTexture and fogTexture
end

local function Goodbye(reason)
	spEcho("[GFX Fog] " .. reason .. ", removing")
	widgetHandler:RemoveWidget(widget)
end

--------------------------------------------------------------------------------
-- Local volumes
--------------------------------------------------------------------------------

local function Now()
	return spDiffTimers(spGetTimer(), timer0)
end

-- def: { x, y, z, radius, height (default radius), color = {r, g, b}, density
-- (extinction per elmo at the centre, about 0.002 thin to 0.01 thick),
-- emission (0 = only lit, 1+ = glows), noise (0..1), life (seconds, nil =
-- until removed), fadeIn, fadeOut (seconds) }. Returns an id.
local function AddVolume(def)
	if type(def) ~= "table" or not (def.x and def.z and def.radius) then
		return nil
	end
	local id = nextVolumeID
	nextVolumeID = id + 1
	local color = def.color or {}
	volumes[id] = {
		x = def.x, y = def.y or Spring.GetGroundHeight(def.x, def.z) or 0, z = def.z,
		radius   = max(1, def.radius),
		height   = max(1, def.height or def.radius),
		r = color[1] or def.r or 0.6, g = color[2] or def.g or 0.6, b = color[3] or def.b or 0.6,
		density  = def.density or 0.004,
		emission = def.emission or 0,
		noise    = def.noise or 0.7,
		born     = Now(),
		life     = def.life,
		fadeIn   = def.fadeIn or 1.5,
		fadeOut  = def.fadeOut or 4,
	}
	volumeCount = volumeCount + 1
	return id
end

local function RemoveVolume(id)
	if volumes[id] then
		volumes[id] = nil
		volumeCount = volumeCount - 1
	end
end

local function SetVolume(id, def)
	local v = volumes[id]
	if not v or type(def) ~= "table" then return false end
	for k, value in pairs(def) do
		if k == "color" then
			v.r, v.g, v.b = value[1] or v.r, value[2] or v.g, value[3] or v.b
		elseif v[k] ~= nil or k == "life" then
			v[k] = value
		end
	end
	return true
end

-- The volumes to draw this frame, strongest fade first: {v, fade} pairs.
local active = {}
local function CollectVolumes(now, camX, camY, camZ)
	local n = 0
	for id, v in pairs(volumes) do
		local age = now - v.born
		local fade = min(1, age / max(0.01, v.fadeIn))
		if v.life then
			local left = v.life - age
			if left <= 0 then
				volumes[id] = nil
				volumeCount = volumeCount - 1
				fade = 0
			else
				fade = min(fade, left / max(0.01, v.fadeOut))
			end
		end
		if fade > 0 then
			n = n + 1
			local e = active[n]
			if not e then e = {}; active[n] = e end
			local dx, dy, dz = v.x - camX, v.y - camY, v.z - camZ
			e.v, e.fade, e.dist = v, fade, dx * dx + dy * dy + dz * dz
		end
	end
	for i = n + 1, #active do active[i] = nil end
	if n > MAX_VOLUMES then
		table.sort(active, function(a, b) return a.dist < b.dist end)
		for i = MAX_VOLUMES + 1, n do active[i] = nil end
		n = MAX_VOLUMES
	end
	return n
end

--------------------------------------------------------------------------------
-- Battle smoke
--------------------------------------------------------------------------------

local smokeRadius = {} -- unitDefID -> radius of the smoke its death leaves, or false
local function SmokeRadius(unitDefID)
	local r = smokeRadius[unitDefID]
	if r == nil then
		r = false
		local ud = UnitDefs[unitDefID]
		local wd = ud and ud.deathExplosion and WeaponDefNames[ud.deathExplosion]
		local aoe = wd and wd.damageAreaOfEffect or 0
		if aoe >= TUNE.smokeMinAoE then
			r = max(160, min(700, aoe * 1.7))
		end
		smokeRadius[unitDefID] = r
	end
	return r
end

function widget:UnitDestroyed(unitID, unitDefID)
	if not TUNE.battleSmoke or quality == 0 then return end
	local r = SmokeRadius(unitDefID)
	if not r then return end
	local _, _, _, _, buildProgress = Spring.GetUnitHealth(unitID)
	if buildProgress and buildProgress < 1 then return end
	local x, y, z = Spring.GetUnitPosition(unitID)
	if not x then return end
	if volumeCount >= MAX_VOLUMES * 2 then return end -- a big battle: enough smoke already
	AddVolume({
		x = x, y = y + r * 0.15, z = z, radius = r, height = r * 0.55,
		color = TUNE.smokeColor, density = TUNE.smokeDensity, noise = 0.9,
		life = TUNE.smokeLife, fadeIn = 0.6, fadeOut = TUNE.smokeLife * 0.6,
	})
end

--------------------------------------------------------------------------------
-- Callins
--------------------------------------------------------------------------------

function widget:ViewResize()
	if not CreateTextures() then
		Goodbye("could not create its textures")
	end
end

local function SetQuality(q)
	q = max(0, min(3, floor(tonumber(q) or 2)))
	if q ~= quality then
		quality = q
		if marchShader and q > 0 then CreateTextures() end
	end
end

function widget:Initialize()
	if not (gl.GetVAO and gl.GetVBO and glRenderToTexture) then
		Goodbye("GL4 buffers or render-to-texture unavailable")
		return
	end
	if not NOISE_TEX then
		Goodbye("noise texture not found (expected " .. SUPPORT_DIR .. "noise64_cube_3.dds)")
		return
	end
	-- Zero-K ships its own (engine-matched) copies in modules/graphics/, so try
	-- those first; the bundled SUPPORT_DIR copies are the fallback for games that
	-- ship neither.
	local shaderLib = FirstExisting({ "modules/graphics/LuaShader.lua", SUPPORT_DIR .. "LuaShader.lua",
	                                  "LuaUI/Include/LuaShader.lua", "LuaUI/Widgets/Include/LuaShader.lua" })
	local vboLib    = FirstExisting({ "modules/graphics/instancevbotable.lua", SUPPORT_DIR .. "instancevbotable.lua",
	                                  "LuaUI/Include/instancevbotable.lua", "LuaUI/Widgets/Include/instancevbotable.lua" })
	LuaShader = gl.LuaShader or (shaderLib and VFS.Include(shaderLib))
	InstanceVBOTable = gl.InstanceVBOTable or (vboLib and VFS.Include(vboLib))
	if not (LuaShader and InstanceVBOTable) then
		Goodbye("LuaShader / instancevbotable not found (expected in " .. SUPPORT_DIR .. ")")
		return
	end
	local engineDefs = LuaShader.GetEngineUniformBufferDefs and LuaShader.GetEngineUniformBufferDefs()
	if not engineDefs then
		Goodbye("engine uniform buffer definitions missing")
		return
	end

	marchShader = LuaShader({
		vertex   = quadVS,
		fragment = marchFS:gsub("//__ENGINEUNIFORMBUFFERDEFS__", engineDefs)
			:gsub("__DEPTH_CLIP01__", (Platform and Platform.glSupportClipSpaceControl) and "1" or "0"),
		uniformInt = { depthTex = 0, shadowTex = 1, noiseTex = 2, baseTex = 3, bankTex = 4, numVolumes = 0 },
	}, "GFX Fog march")
	if not marchShader:Initialize() then
		Goodbye("march shader failed to compile")
		return
	end
	compositeShader = LuaShader({
		vertex   = quadVS,
		fragment = compositeFS,
		uniformInt = { fogTex = 0, depthTex = 1 },
	}, "GFX Fog composite")
	if not compositeShader:Initialize() then
		Goodbye("composite shader failed to compile")
		return
	end

	wallShader = LuaShader({
		vertex   = quadVS,
		fragment = wallFS:gsub("//__ENGINEUNIFORMBUFFERDEFS__", engineDefs)
			:gsub("__DEPTH_CLIP01__", (Platform and Platform.glSupportClipSpaceControl) and "1" or "0"),
		uniformInt = { depthTex = 0, noiseTex = 1, baseTex = 2 },
	}, "GFX Fog wall")
	if not wallShader:Initialize() then
		spEcho("[GFX Fog] the third-person haze wall failed to compile and will be missing")
		wallShader = nil
	end

	quadVAO = InstanceVBOTable.MakeTexRectVAO()
	if not quadVAO then
		Goodbye("could not create its quad")
		return
	end

	blurShader = LuaShader({
		vertex   = quadVS,
		fragment = blurFS,
		uniformInt = { heightmapTex = 0 },
	}, "GFX Fog base blur")
	if not blurShader:Initialize() then
		Goodbye("blur shader failed to compile")
		return
	end
	baseTexture = glCreateTexture(BASE_TEX_SIZE, BASE_TEX_SIZE, {
		format     = GL_R32F,
		border     = false,
		min_filter = GL.LINEAR,
		mag_filter = GL.LINEAR,
		wrap_s     = GL.CLAMP_TO_EDGE,
		wrap_t     = GL.CLAMP_TO_EDGE,
		fbo        = true,
	})
	if not baseTexture then
		Goodbye("could not create the fog base texture")
		return
	end

	bankShader = LuaShader({ vertex = quadVS, fragment = bankFS }, "GFX Fog banks")
	bankTexture = bankShader:Initialize() and glCreateTexture(BANK_TEX_SIZE, BANK_TEX_SIZE, {
		format     = GL_R32F,
		border     = false,
		min_filter = GL.LINEAR,
		mag_filter = GL.LINEAR,
		wrap_s     = GL.REPEAT,
		wrap_t     = GL.REPEAT,
		fbo        = true,
	})
	if not bankTexture then
		Goodbye("could not create the fog bank texture")
		return
	end

	-- the march runs between the lowest and the highest ground (sea as its surface)
	local minH, maxH = Spring.GetGroundExtremes()
	fogBottom, fogTop = max(minH or 0, 0), max(maxH or 0, 0)

	if not CreateTextures() then
		Goodbye("could not create its textures")
		return
	end

	WG.fog = {
		AddVolume    = AddVolume,
		RemoveVolume = RemoveVolume,
		SetVolume    = SetVolume,
		GetQuality   = function() return quality end,
		SetQuality   = SetQuality,
		GetAmount    = function() return TUNE.amountMult end,
		SetAmount    = function(v) TUNE.amountMult = max(0, min(3, tonumber(v) or 1)) end,
		GetBattleSmoke = function() return TUNE.battleSmoke end,
		SetBattleSmoke = function(v) TUNE.battleSmoke = v and true or false end,
		tune         = TUNE,
	}
	-- for gadgets: Script.LuaUI.FogVolumeAdd(def) -> id, Script.LuaUI.FogVolumeRemove(id)
	widgetHandler:RegisterGlobal("FogVolumeAdd", AddVolume)
	widgetHandler:RegisterGlobal("FogVolumeRemove", RemoveVolume)
end

function widget:Shutdown()
	widgetHandler:DeregisterGlobal("FogVolumeAdd")
	widgetHandler:DeregisterGlobal("FogVolumeRemove")
	WG.fog = nil
	DeleteTextures()
	if baseTexture then glDeleteTexture(baseTexture); baseTexture = nil end
	if bankTexture then glDeleteTexture(bankTexture); bankTexture = nil end
	if bankShader then bankShader:Finalize(); bankShader = nil end
	if blurShader then blurShader:Finalize(); blurShader = nil end
	if quadVAO then quadVAO:Delete(); quadVAO = nil end
	if marchShader then marchShader:Finalize(); marchShader = nil end
	if compositeShader then compositeShader:Finalize(); compositeShader = nil end
	if wallShader then wallShader:Finalize(); wallShader = nil end
end

function widget:GetConfigData()
	return { quality = quality, amount = TUNE.amountMult, battleSmoke = TUNE.battleSmoke }
end

function widget:SetConfigData(data)
	if data.quality ~= nil then quality = max(0, min(3, floor(tonumber(data.quality) or 2))) end
	if data.amount ~= nil then TUNE.amountMult = max(0, min(3, tonumber(data.amount) or 1)) end
	if data.battleSmoke ~= nil then TUNE.battleSmoke = data.battleSmoke and true or false end
end

-- the march, into the reduced-resolution texture (run by gl.RenderToTexture)

-- everything the march needs to know about the haze and the banks
local function SetHazeAndBanks(wg, r, g, b, hazeDensity)
	local cover = min(1.1, TUNE.bankCover + (wg.cover or 0)) -- above 1: no gaps left
	marchShader:SetUniform("bankParams", 1 / TUNE.bankPeriod, wg.bankX or 0, wg.bankZ or 0, 1 - cover)
	marchShader:SetUniform("bankShape", TUNE.bankOutside, TUNE.bankLift, TUNE.bankSoft, 0)
	marchShader:SetUniform("haze", hazeDensity, TUNE.hazeHeight, fogBottom, 0)
	local day = 1 - 0.6 * (wg.night or 0)
	marchShader:SetUniform("hazeColor", r * day, g * day, b * day)
end

-- the colour of the air before light falls on it
local function FogColor(wg)
	local fr, fg, fb = wg.fogR, wg.fogG, wg.fogB
	if not fr then fr, fg, fb = glGetAtmosphere("fogColor") end
	local white, tint = TUNE.fogWhite, TUNE.mapTint
	fr = white + ((fr or 0.5) - white) * tint
	fg = white + ((fg or 0.5) - white) * tint
	fb = white + ((fb or 0.5) - white) * tint
	local veil = wg.veil or 0 -- dust, snow, ash and thunderclouds bring their own colour
	if veil > 0 then
		fr, fg, fb = fr + (wg.veilR - fr) * veil, fg + (wg.veilG - fg) * veil, fb + (wg.veilB - fb) * veil
	end
	return fr, fg, fb
end

-- The third-person wall of haze. It is part of the game, not of the weather: it stands at
-- any fog quality and amount. Drawn before the particles, or it would paint over every
-- laser and explosion that has it for a background.
function widget:DrawWorldPreParticles(drawAboveWater, drawBelowWater, drawReflection, drawRefraction)
	if drawReflection or drawRefraction or drawAboveWater == false then return end
	local shooter = WG.MCLShooterControl
	if not (wallShader and depthTexture and shooter and shooter.GetSightWall) then return end
	local x, y, z, range = shooter.GetSightWall()
	if not x then return end

	glCopyToTexture(depthTexture, 0, 0, vpx, vpy, vsx, vsy)
	glDepthTest(false)
	glDepthMask(false)
	glCulling(false)
	if baseTextureAge > BASE_REFRESH then RefreshBaseTexture() end

	local wg = WG.weather or {}
	local day = 1 - 0.6 * (wg.night or 0)
	local r, g, b = FogColor(wg)
	wallShader:Activate()
	wallShader:SetUniform("wallCentre", x, y, z, range)
	wallShader:SetUniform("wallShape", TUNE.wallDepth, TUNE.wallHeight, TUNE.wallFade, TUNE.wallRoll)
	wallShader:SetUniform("wallNoise", 1 / TUNE.noiseScale1, TUNE.wallNoise, windOffX, windOffZ)
	wallShader:SetUniform("wallOpacity", TUNE.wallOpacity)
	wallShader:SetUniform("hazeColor", r * day, g * day, b * day)
	wallShader:SetUniform("lightParams", TUNE.sunScatter, TUNE.ambScatter, TUNE.anisotropy)
	wallShader:SetUniform("glare", TUNE.glareKnee, TUNE.glareMax)
	glTexture(0, depthTexture)
	glTexture(1, NOISE_TEX)
	glTexture(2, baseTexture)
	glBlending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	quadVAO:DrawArrays(GL.TRIANGLES)
	wallShader:Deactivate()
	glTexture(2, false)
	glTexture(1, false)
	glTexture(0, false)

	-- the state the engine had set up for its particles
	glBlending(GL.ONE, GL.ONE_MINUS_SRC_ALPHA)
	glDepthTest(true)
end

function widget:DrawWorld()
	if quality == 0 or not (marchShader and depthTexture and fogTexture) then
		return
	end
	local q = QUALITY[quality]

	-- how much fog: standing mist (more at night) plus what Weather asks for
	-- (without the Weather widget: the haze and the standing mist only)
	local wg = WG.weather or {}
	local fr, fg, fb = FogColor(wg)
	local night, heat = wg.night or 0, max(0, min(1, wg.heat or 0))
	local hazeDensity = TUNE.hazeDensity * TUNE.amountMult * (wg.haze or 1)
	-- Heat burns the mist off: at full heat there is no ground fog at all unless it is raining.
	-- (It used to be the other way round: the standing mist stayed and Weather's heat haze, which
	-- is part of fogStart, was added on top, so a scorching day had more fog than a mild one.)
	local amount = (TUNE.baseMist + TUNE.nightMist * max(0, min(1, night))) * (1 - heat) * (wg.mist or 1)
			+ (wg.fog or 0)
	amount = max(0, min(1.5, amount * TUNE.amountMult))

	local now = Now()
	local camX, camY, camZ = Spring.GetCameraPosition()
	local nVolumes = CollectVolumes(now, camX, camY, camZ)
	if amount <= 0.01 and nVolumes == 0 and hazeDensity <= 0 then
		return
	end

	-- the fine detail drifts with the wind (a breeze even on a still day), faster in a storm
	local dt = max(0, min(0.25, now - lastNow))
	lastNow = now
	local wx, wz = wg.windX, wg.windZ
	if not wx then
		local _
		_, _, _, _, wx, _, wz = spGetWind()
		wx, wz = wx or 1, wz or 0
	end
	local drift = TUNE.windSpeed * dt * (1 + 6 * (wg.wind or 0))
	local wl = sqrt(wx * wx + wz * wz)
	if wl < 0.01 then wx, wz, wl = 1, 0, 1 end
	windOffX = windOffX - wx / wl * drift
	windOffZ = windOffZ - wz / wl * drift

	-- the march covers the fog layer and every volume
	local bottom = fogBottom - 20
	local top = fogTop + TUNE.falloff * (TUNE.topScales + TUNE.bankLift + TUNE.noiseHeight * 0.5)
	if amount <= 0.01 then top = bottom end
	for i = 1, nVolumes do
		local v = active[i].v
		local lo, hi = v.y - v.height, v.y + v.height
		if amount <= 0.01 and i == 1 then bottom, top = lo, hi end
		if lo < bottom then bottom = lo end
		if hi > top then top = hi end
	end

	-- MC:L Fog of War and GFX Heat Shimmer need the same copy: the first one in a frame makes it
	local frame = Spring.GetDrawFrame()
	local shared = WG.fog
	local sceneDepth = depthTexture
	if shared and shared.depthTexture and shared.depthFrame == frame then
		sceneDepth = shared.depthTexture
	else
		glCopyToTexture(depthTexture, 0, 0, vpx, vpy, vsx, vsy)
		if shared then
			shared.depthTexture, shared.depthFrame = depthTexture, frame
		end
	end

	glDepthTest(false)
	glDepthMask(false)
	glCulling(false)

	baseTextureAge = baseTextureAge + dt
	if bankShader then DrawBankTexture() end
	if baseTextureAge > BASE_REFRESH then
		RefreshBaseTexture()
	end

	-- 1: march into the reduced-resolution texture
	local shadows = q.shadows and Spring.HaveShadows()
	marchShader:Activate()
	SetHazeAndBanks(wg, fr, fg, fb, hazeDensity)
	marchShader:SetUniform("fogColorDensity", fr, fg, fb, TUNE.densityFull * amount)
	marchShader:SetUniform("fogShape", TUNE.baseBias, TUNE.falloff, bottom, top)
	marchShader:SetUniform("noiseParams", 1 / TUNE.noiseScale1, 1 / TUNE.noiseScale2, TUNE.noiseAmount, TUNE.noiseHeight)
	marchShader:SetUniform("lightParams", TUNE.sunScatter, TUNE.ambScatter, TUNE.anisotropy, shadows and 1 or 0)
	marchShader:SetUniform("marchParams", q.steps, TUNE.maxDist, windOffX, windOffZ)
	marchShader:SetUniform("fullSteps", TUNE.fullSteps)
	marchShader:SetUniform("glare", TUNE.glareKnee, TUNE.glareMax)
	marchShader:SetUniform("edgeFade", TUNE.edgeFade)
	marchShader:SetUniformInt("numVolumes", nVolumes)
	for i = 1, nVolumes do
		local e = active[i]
		local v = e.v
		local k = "[" .. (i - 1) .. "]"
		marchShader:SetUniform("volPos" .. k, v.x, v.y, v.z, v.radius)
		marchShader:SetUniform("volCol" .. k, v.r, v.g, v.b, v.density * e.fade)
		marchShader:SetUniform("volExt" .. k, v.radius / v.height, v.emission, v.noise, 0)
	end
	glTexture(0, sceneDepth)
	if shadows then glTexture(1, "$shadow") end
	glTexture(2, NOISE_TEX)
	glTexture(3, baseTexture)
	glTexture(4, bankTexture)
	glBlending(false)
	glRenderToTexture(fogTexture, DrawQuad)
	marchShader:Deactivate()
	glTexture(1, false)
	glTexture(2, false)
	glTexture(3, false)
	glTexture(4, false)

	-- 2: blend it over the scene: scene x transmittance + scattered light
	compositeShader:Activate()
	compositeShader:SetUniform("fogTexel", 1 / fsx, 1 / fsy)
	glTexture(0, fogTexture)
	glTexture(1, sceneDepth)
	glBlending(GL.ONE, GL.SRC_ALPHA)
	quadVAO:DrawArrays(GL.TRIANGLES)
	compositeShader:Deactivate()
	glTexture(0, false)
	glTexture(1, false)

	glBlending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	glDepthMask(true)
	glDepthTest(true)

	if DEBUG and Spring.GetDrawFrame() % 120 == 0 then
		spEcho(string.format("[GFX Fog] amount %.2f  haze %.6f  volumes %d  q %d  shadows %s", amount, hazeDensity, nVolumes, quality, tostring(shadows)))
	end
end
