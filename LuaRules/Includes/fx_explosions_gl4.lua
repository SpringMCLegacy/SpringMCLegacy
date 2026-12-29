--------------------------------------------------------------------------------
-- GL4 explosions: fireballs, smoke, sparks, dust, glow and the light they cast.
--
-- Used from LuaRules unsynced through GG.FXExplosions, which LuaRules/Gadgets/fx_emitSfx.lua
-- sets up and draws; LuaRules/Gadgets/fx_shockwaves.lua feeds it every explosion whose
-- effect is listed in LuaRules/Configs/fx_explosion_fxs.lua (sizes and colours live there).
--
-- One explosion is one GPU instance. The shader works out everything from the game frame and
-- a random seed (where each spark, dust puff and clod is), so Lua only adds and drops rows.
--
-- The fire and smoke come from 3D fluid simulations baked to 8x8 sheets
-- (bitmaps/fx_explosions/*). Two sheets go together:
--   _a: light arriving from the right, from above and from behind, and the opacity
--   _b: light arriving from the left, from below and from the front, and the glow of the fire
-- so smoke is shaded by the map's real sun, and the fire gets its colour here.
--
-- Drawn in two passes over a copy of the screen and its depth:
--   1. light: brightens ground, units and buildings around the blast, and darkens them where its
--      smoke keeps the sun off
--   2. dust haze, fireball, clods, sparks, glow; all fade out softly where they meet the ground
--
-- To sit in the scene and not on top of it, smoke and dust take their light from the map: its sun and
-- sky, the shadows of hills and units, and the colour of the ground below, thrown back up at them.
--
-- An effect with a beam entry (the orbital laser) is a burn that goes on for as long as its weapon
-- keeps hitting: the beam down from the sky, the glare where it lands and embers rising round it.
-- It is one instance of a second table, moved along by every hit, drawn over everything else.
-- Rounds falling from orbit (Explosions.Falling) use the same table: a wide, faint shaft of light
-- that narrows and brightens as the round comes down.
--
-- Weapons light the scene too: Explosions.Flash is a brief light at the muzzle, and
-- Explosions.SetLights takes the lights of beams and projectiles in flight, once per game frame
-- (both from LuaRules/Gadgets/fx_projectiles.lua; LuaRules/Configs/fx_light_fxs.lua has the values).
--
-- Explosions.Arc is a bolt of lightning between two points (a PPC's hit, from fx_shockwaves.lua);
-- effects with arcs throw short ones out of the impact.
--------------------------------------------------------------------------------

local Explosions = {}

local spGetGameFrame       = Spring.GetGameFrame
local spGetViewGeometry    = Spring.GetViewGeometry
local spGetGroundHeight    = Spring.GetGroundHeight
local spEcho               = Spring.Echo
local rand = math.random

local MAX_EXPLOSIONS = 400 -- at once; past this the oldest go first
local RING, CLODS, SPARKS = 44, 14, 48 -- quads per explosion for each part
local SKIRT = 9 -- how many of the dust sprites lie in front of the fireball, over its foot
local MAX_BEAMS, EMBERS = 8, 56 -- burning at once, embers for each
local MAX_FALLING = 40 -- rounds on their way down
local HALO = 0.35 -- strength of the glow in the air round a fireball, 0 to 1
local SHADOW = 0.9 -- how dark the shadow of the smoke is, 0 to 1
local CRISP = 0.5 -- edges and contrast of fire and smoke, 0 to 1: 0 is soft, as baked, 1 is hard
local MAX_ARCS = 240 -- bolts of lightning, short ones round a hit included
local MAX_SHEATHS = 100 -- shots with plasma round them
local MAX_COILS, COIL = 500, 96 -- corkscrews, rings and balls of plasma; pieces in the thread of each
local MAX_SHELLS, SHELL = 400, 14 -- shells in flight; pieces in the strip of each
local MAX_LIGHTS = 500 -- muzzle flashes, beams and projectiles in flight
local AIRBURST = 20 -- elmos above ground from which a blast counts as in the air

local SHEETS = { ground1 = 0, ground2 = 1, air = 2 }
local TEXTURES = {
	"bitmaps/fx_explosions/ground1_a.png", "bitmaps/fx_explosions/ground1_b.png",
	"bitmaps/fx_explosions/ground2_a.png", "bitmaps/fx_explosions/ground2_b.png",
	"bitmaps/fx_explosions/air_a.png", "bitmaps/fx_explosions/air_b.png",
}

--------------------------------------------------------------------------------
-- Shaders
--------------------------------------------------------------------------------

local vsSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 10000

layout (location = 0) in vec4 corner;   // xy: -1..1 quad corner, z: number within its part, w: part
layout (location = 1) in vec4 posStart; // world pos, first frame
layout (location = 2) in vec4 shape;    // fireball radius, life (frames), seed 0..1, sheet
layout (location = 3) in vec4 light;    // colour * strength, radius
layout (location = 4) in vec4 amounts;  // light life, number of sparks, spark speed, dust ring radius
layout (location = 5) in vec4 extra;    // number of clods, smoke brightness, heat, glow size
layout (location = 6) in vec4 misc;     // 1 on the ground, 0 in the air or on water; spark colour
// Plain lights use the same layout for the light pass: misc.x 2 = a line from posStart to posStart + extra,
// 3 = a point moving by extra each frame; amounts.x is their life, 0 for one that is renewed every frame.

uniform sampler2D heightMap;
uniform sampler2D miniMap;

//__ENGINEUNIFORMBUFFERDEFS__
//__SHADOWDEFS__

out DataVS {
	vec4 uv;          // xy: 0..1 across the quad, z: sheet frame, w: view depth
	vec4 tint;        // rgb, opacity
	vec3 sunLocal;    // direction to the sun in the quad's own axes
	float blastLight; // strength of the blast's light here
	flat vec3 blastColor;
	flat vec4 look;   // part, sheet, age 0..1, heat
	flat float softness;
	float sunlit;     // share of the sun that gets here past hills and units
	flat vec3 ground; // colour of the ground below
};
#if LIGHT == 1
out LightVS {
	flat vec4 lightPos; // start, radius
	flat vec3 lightEnd; // same as the start for a point
	flat vec3 lightColor;
	flat vec4 smokeLow;  // the smoke that casts a shadow, as two soft balls: centre, radius
	flat vec4 smokeHigh;
	flat vec2 kind;      // how thick that smoke is, 1 for a blast with a fireball
};
#endif

float hash(float n) { return fract(sin((n + shape.z * 91.7) * 12.9898) * 43758.5453); }
float GroundAt(vec2 xz) { return max(textureLod(heightMap, heightmapUVatWorldPos(xz), 0.0).x, 0.0); }
void Hide() { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); }

// How far the wind has carried the top of the smoke; its foot stays where it is.
vec3 Drift(float a) {
	float speed = length(windInfo.xz);
	return speed > 0.01 ? vec3(windInfo.x, 0.0, windInfo.z) / speed * min(speed * 0.05, 0.7) * shape.x * a : vec3(0.0);
}

// strength of the blast's own light, 1 at the start
float Burn(float age) {
	float u = clamp(age / max(amounts.x, 1.0), 0.0, 1.0);
	return (1.0 - u) * (1.0 - u) * (0.45 + 0.55 * exp(-u * 9.0)) * (1.0 + 0.10 * sin(age * 2.7 + shape.z * 40.0));
}

// Where a thrown bit is after t frames, with air drag k; vel is its velocity then.
vec3 Throw(vec3 v0, float k, float g, float t, out vec3 vel) {
	vec3 fall = vec3(0.0, -g / k, 0.0);
	float e = exp(-k * t);
	vel = fall + (v0 - fall) * e;
	return fall * t + (v0 - fall) * (1.0 - e) / k;
}

// the baked frames bunch up early in the blast, where it moves fast
float SheetFrame(float a) { return (sqrt(0.1225 + 2.6 * a) - 0.35) / 1.3 * 63.0; }

void main()
{
	uv = vec4(corner.xy * 0.5 + 0.5, 0.0, 0.0);
	tint = vec4(1.0);
	sunLocal = vec3(0.0, 1.0, 0.0);
	blastLight = 0.0;
	blastColor = light.rgb;
	look = vec4(corner.w, shape.w, 0.0, extra.z);
	softness = 1.0;
	sunlit = 1.0;
	ground = vec3(0.5);

	float age = timeInfo.x + timeInfo.w - posStart.w;
	float R = shape.x;
	int part = int(corner.w + 0.5);
	float n = corner.z;
	if (age < 0.0) { Hide(); return; }

	#if LIGHT == 1
		bool burning = amounts.x <= 0.0 || age < amounts.x;
		float a = age / max(shape.y, 1.0);
		bool smoking = misc.x < 1.5 && R > 0.0 && a < 1.0;
		if (!burning && !smoking) { Hide(); return; }
		lightPos = vec4(posStart.xyz + vec3(0.0, R * 0.55 * misc.x, 0.0), burning ? light.w : 1.0);
		lightEnd = lightPos.xyz;
		kind = vec2(0.0, misc.x < 1.5 && R > 0.0 ? 1.0 : 0.0);
		smokeLow = smokeHigh = vec4(lightPos.xyz, 1.0);
		if (smoking) {
			float grown = 1.0 - exp(-10.0 * a);
			vec3 drift = Drift(a);
			if (misc.x > 0.5) {
				smokeLow = vec4(posStart.xyz + vec3(0.0, R * 0.5, 0.0) + drift * 0.25, R * 0.80 * grown);
				smokeHigh = vec4(posStart.xyz + vec3(0.0, R * (0.5 + 0.9 * grown), 0.0) + drift * 0.7, R * 0.65 * grown);
			} else {
				smokeLow = smokeHigh = vec4(posStart.xyz + drift * 0.5, R * 0.85 * grown);
			}
			kind.x = mix(0.68, 1.0, smoothstep(8.0, 60.0, R)) * smoothstep(0.0, 0.08, a) * (1.0 - smoothstep(0.30, 0.95, a));
		}
		if (misc.x > 1.5) {
			float left = amounts.x > 0.0 ? 1.0 - age / amounts.x : 1.0;
			lightColor = light.rgb * left * left;
			lightPos.xyz = posStart.xyz + (misc.x > 2.5 ? extra.xyz * age : vec3(0.0));
			lightEnd = lightPos.xyz + (misc.x > 2.5 ? vec3(0.0) : extra.xyz);
		} else {
			lightColor = burning ? light.rgb * Burn(age) : vec3(0.0);
		}
		// the part of the screen the light or the shadow can reach: a box along the line between its two ends
		float reach = max(lightPos.w, smoking ? R * 5.0 : 0.0);
		vec4 c0 = cameraViewProj * vec4(lightPos.xyz, 1.0), c1 = cameraViewProj * vec4(lightEnd, 1.0);
		if (max(c0.w, c1.w) < -reach) { Hide(); return; } // behind the camera
		vec2 ndc = corner.xy;
		if (min(c0.w, c1.w) > reach * 1.2) { // else the camera is inside it: the whole screen
			vec2 view = vec2(cameraProj[1][1] / cameraProj[0][0], 1.0); // to square units
			vec2 p0 = c0.xy / c0.w * view, p1 = c1.xy / c1.w * view;
			float r0 = 1.25 * reach * cameraProj[1][1] / sqrt(c0.w * c0.w - reach * reach);
			float r1 = 1.25 * reach * cameraProj[1][1] / sqrt(c1.w * c1.w - reach * reach);
			vec2 along = length(p1 - p0) > 0.0001 ? normalize(p1 - p0) : vec2(1.0, 0.0);
			vec2 p = (corner.x < 0.0 ? p0 - along * r0 : p1 + along * r1) + vec2(-along.y, along.x) * corner.y * max(r0, r1);
			ndc = p / view;
		}
		gl_Position = vec4(ndc, 0.0, 1.0);
		return;
	#endif

	vec3 camPos = cameraViewInv[3].xyz;
	vec3 camRight = cameraViewInv[0].xyz, camUp = cameraViewInv[1].xyz, camBack = cameraViewInv[2].xyz;
	vec3 center = posStart.xyz;
	vec2 size = vec2(R);
	float roll = 0.0, flip = 1.0, push = 0.0;
	vec3 ax = camRight, ay = camUp;

	vec3 earth = textureLod(miniMap, clamp(center.xz / mapSize.xy, 0.0, 1.0), 3.0).rgb;
	ground = earth;

	if (part == 1) { // ---- dust rolling out along the ground: many big, faint sprites, so no single one shows
		float reach = amounts.w;
		float life = (40.0 + shape.y * 0.75) * (0.55 + 0.45 * hash(n + 3.1));
		float a = age / life;
		bool alone = extra.z < 0.0; // dust without a blast, see Explosions.Dust
		if (reach <= 0.0 || a >= 1.0 || n >= (alone ? -extra.z : 14.0 + reach * 0.3)) { Hide(); return; }
		float ang = 2.39996 * n + 6.2832 * hash(0.0) + 0.7 * hash(n); // golden angle: even all round
		float d = reach * (0.15 + 1.10 * hash(n + 7.0)) * (1.0 - exp(-4.5 * a)); // from standing still to the full reach
		float s = reach * (0.24 + 0.26 * hash(n + 11.0)) * (0.5 + 1.0 * sqrt(a));
		size = vec2(s, s * 0.68); // it hugs the ground
		center.xz += vec2(cos(ang), sin(ang)) * d;
		if (n < SKIRT && !alone) { // these lie over the foot of the fireball, so that it stands in the dust
			vec2 near = normalize(camBack.xz + 0.0001);
			vec2 off = center.xz - posStart.xz;
			center.xz = posStart.xz + (off - near * min(dot(off, near), 0.0) * 2.0) * 0.55 + near * R * 0.45;
		}
		center.y = GroundAt(center.xz) + size.y * (0.25 + 0.35 * a);
		roll = (hash(n + 5.0) - 0.5) * 0.7;
		tint.rgb = mix(earth * 1.14 + 0.02, vec3(0.76, 0.66, 0.56), 0.15);
		tint.a = 0.40 * smoothstep(0.0, 0.14, a) * pow(1.0 - a, 1.3);
		if (alone) { // nothing burns to light it, so it is paler, to show against the ground it comes from
			tint.rgb = mix(earth * 1.35 + 0.05, vec3(0.80, 0.72, 0.62), 0.32);
			tint.a *= extra.y;
		}
		push = s * 0.6;
		softness = s * 0.8;
		look.y = hash(n + 13.0) * 40.0;
		look.z = a;
	} else if (part == 2) { // ---- fireball and smoke
		float a = age / shape.y;
		if (R <= 0.0 || a >= 1.0) { Hide(); return; }
		float h = R * 1.55;
		size = vec2(h);
		roll = (hash(1.0) - 0.5) * 0.24;
		flip = hash(2.0) > 0.5 ? 1.0 : -1.0;
		if (shape.w > 1.5) roll = 6.2832 * hash(1.0) * (1.0 - misc.x);
		ax = camRight * cos(roll) + camUp * sin(roll);
		ay = camUp * cos(roll) - camRight * sin(roll);
		if (shape.w < 1.5) center += ay * h * 0.56; // ground zero sits this far below the middle of the sheet
		uv.z = SheetFrame(a);
		tint = vec4(extra.y * mix(vec3(1.0), earth * 2.2 + 0.15, mix(0.35, 0.52, a) * misc.x), mix(0.68, 1.0, smoothstep(8.0, 60.0, R))); // blasts on the ground carry some of it up
		push = h * 0.85;
		softness = h * (0.30 - 0.10 * CRISP);
		look.z = a;
	} else if (part == 3) { // ---- clods of earth
		float life = 26.0 + 2.2 * sqrt(R) * (0.6 + 0.8 * hash(n + 20.0));
		if (n >= extra.x || age >= life) { Hide(); return; }
		float ang = 6.2832 * hash(n + 21.0), up = mix(0.45, 0.95, hash(n + 22.0));
		vec3 dir = vec3(cos(ang) * sqrt(1.0 - up * up), up, sin(ang) * sqrt(1.0 - up * up));
		vec3 vel;
		center += Throw(dir * (0.9 + 0.55 * sqrt(R)) * (0.4 + 0.9 * hash(n + 23.0)), 0.035, 0.17, age, vel);
		if (center.y < GroundAt(center.xz)) { Hide(); return; }
		size = vec2((0.35 + 0.11 * sqrt(R)) * (0.5 + hash(n + 24.0)));
		roll = age * (hash(n + 25.0) - 0.5) * 0.9;
		tint.rgb = earth * 0.7 + light.rgb * Burn(age) * 0.12;
		tint.a = 1.0 - smoothstep(0.7, 1.0, age / life);
		look.z = hash(n + 26.0);
	} else if (part == 4) { // ---- sparks: streaks that cool as they fly
		float life = (9.0 + 3.0 * sqrt(max(R, 1.0))) * (0.35 + 0.9 * hash(n + 30.0));
		if (n >= amounts.y || age >= life) { Hide(); return; }
		float ang = 6.2832 * hash(n + 31.0), up = mix(misc.x > 0.5 ? 0.05 : -1.0, 1.0, hash(n + 32.0));
		vec3 dir = vec3(cos(ang) * sqrt(1.0 - up * up), up, sin(ang) * sqrt(1.0 - up * up));
		vec3 vel;
		center += Throw(dir * amounts.z * (0.25 + 0.95 * hash(n + 33.0)), 0.075, 0.13, age, vel);
		center.y = max(center.y, GroundAt(center.xz) + 0.5);
		float a = age / life;
		float dist = length(camPos - center);
		float w = max((0.28 + 0.035 * sqrt(R)) * (0.6 + 0.8 * hash(n + 34.0)), dist * 0.0012); // never thinner than about a pixel
		vec3 along = vel * 2.0;
		vec3 side = cross(along, camPos - center);
		float sl = length(side);
		side = sl > 0.0001 ? side / sl : camRight;
		vec3 pos = center + side * corner.x * w + along * (corner.y * 0.5 - 0.5) + normalize(vel + 0.0001) * corner.y * w;
		tint = vec4(misc.yzw * mix(vec3(2.6, 2.2, 1.6), vec3(1.3, 0.42, 0.10), smoothstep(0.0, 0.8, a)), 1.0);
		tint.rgb *= (1.0 - a * a) * (0.6 + 0.4 * sin(age * 3.1 + n * 7.0));
		gl_Position = cameraViewProj * vec4(pos, 1.0);
		uv.w = -(cameraView * vec4(pos, 1.0)).z;
		softness = 1.0;
		return;
	} else { // ---- glow in the air around the fire
		float flash = exp(-age / (1.2 + 0.16 * sqrt(max(R, 1.0))));
		float glow = flash + 0.34 * Burn(age);
		if (extra.w <= 0.0 || glow < 0.012) { Hide(); return; }
		if (misc.x > 0.5) center.y += R * 0.45;
		size = vec2(extra.w * (0.8 + 0.35 * (1.0 - flash)));
		tint = vec4(light.rgb / max(max(light.r, light.g), max(light.b, 0.001)) * glow, flash);
		if (R > 0.0) tint *= HALO; // the light it casts does the work; hits without a fireball are all glow
		push = extra.w * 0.45;
		softness = extra.w * 0.25;
	}

	if (part != 2) {
		ax = camRight * cos(roll) + camUp * sin(roll);
		ay = camUp * cos(roll) - camRight * sin(roll);
	}
	sunLocal = vec3(dot(sunDir.xyz, ax) * flip, dot(sunDir.xyz, ay), dot(sunDir.xyz, camBack));
	if (part == 1) {
		float fall = clamp(1.0 - distance(posStart.xyz, center) / max(light.w, 1.0), 0.0, 1.0);
		blastLight = Burn(age) * fall * fall;
	}

	// Sprites are flat, blasts are not: draw them nearer the camera (same place and size on
	// screen) so the ground they stand on does not slice through them.
	vec3 toCam = camPos - center;
	float dist = length(toCam);
	push = min(push, dist * 0.5);
	center += toCam / dist * push;
	size *= (dist - push) / dist;

	vec3 pos = center + ax * corner.x * size.x + ay * corner.y * size.y;
	if (part == 1) {
		sunlit = SunAt(posStart.xyz + vec3(center.x - posStart.x, 2.0, center.z - posStart.z));
	} else if (part == 2) {
		float up = max((corner.y + 0.56 * misc.x) * R * 1.2, R * 0.15 - (1.0 - misc.x) * R);
		vec3 at = posStart.xyz + vec3(0.0, up, 0.0);
		sunlit = (SunAt(at) + SunAt(at + camRight * R * 0.6) + SunAt(at - camRight * R * 0.6)) / 3.0;
		pos += Drift(look.z) * max(corner.y * 0.5 + 0.4, 0.0) * (dist - push) / dist;
	}
	uv.x = corner.x * flip * 0.5 + 0.5;
	uv.w = -(cameraView * vec4(pos, 1.0)).z;
	gl_Position = cameraViewProj * vec4(pos, 1.0);
}
]]

local shadowDefs = [[
uniform sampler2DShadow shadowTex;
uniform float haveShadows;
// 1 where the sun gets to, 0 in the shadow of a hill or a unit
float SunAt(vec3 p) {
	if (haveShadows < 0.5) return 1.0;
	vec2 at = (shadowView * vec4(p, 1.0)).xy + 0.5;
	if (any(lessThan(at, vec2(0.0))) || any(greaterThan(at, vec2(1.0)))) return 1.0;
	return textureLod(shadowTex, vec3(at, (shadowView * vec4(p, 1.0)).z), 0.0);
}
]]

local depthDefs = [[
uniform sampler2D depthTex;
float SceneNDC(ivec2 p) {
	float d = texelFetch(depthTex, clamp(p, ivec2(0), textureSize(depthTex, 0) - 1), 0).x;
	#if DEPTH_CLIP01 == 1
		return d;
	#else
		return d * 2.0 - 1.0;
	#endif
}
]]

local fsLightSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 20000

uniform sampler2D screenTex;
//__DEPTHDEFS__
//__ENGINEUNIFORMBUFFERDEFS__
//__SHADOWDEFS__

in LightVS {
	flat vec4 lightPos;
	flat vec3 lightEnd;
	flat vec3 lightColor;
	flat vec4 smokeLow;
	flat vec4 smokeHigh;
	flat vec2 kind;
};
out vec4 fragColor; // light to add, share of the scene to take away

// how much smoke the sun shines through on its way to P
float Smoke(vec4 ball, vec3 P) {
	vec3 to = ball.xyz - P;
	float ahead = dot(to, sunDir.xyz);
	vec3 off = to - sunDir.xyz * ahead;
	return exp(-dot(off, off) / max(ball.w * ball.w, 0.01) * 1.3) * smoothstep(-0.5, 0.5, ahead / max(ball.w, 0.1));
}

vec3 WorldAt(ivec2 p) {
	vec2 ndc = (vec2(p) + 0.5) / vec2(textureSize(depthTex, 0)) * 2.0 - 1.0;
	vec4 w = cameraViewProjInv * vec4(ndc, SceneNDC(p), 1.0);
	return w.xyz / w.w;
}

void main()
{
	ivec2 p = ivec2(gl_FragCoord.xy - viewGeometry.zw);
	vec3 P = WorldAt(p);
	vec3 line = lightEnd - lightPos.xyz;
	vec3 toLight = lightPos.xyz + line * clamp(dot(P - lightPos.xyz, line) / max(dot(line, line), 0.001), 0.0, 1.0) - P;
	float d = length(toLight);
	if (d >= lightPos.w && kind.x < 0.004) discard;

	// surface direction from the depth, taking the nearer neighbour on each side so edges stay clean
	vec3 r = WorldAt(p + ivec2(1, 0)) - P, l = P - WorldAt(p - ivec2(1, 0));
	vec3 u = WorldAt(p + ivec2(0, 1)) - P, b = P - WorldAt(p - ivec2(0, 1));
	vec3 N = cross(dot(r, r) < dot(l, l) ? r : l, dot(u, u) < dot(b, b) ? u : b);
	N = normalize(N + 1e-9);
	if (dot(N, cameraViewInv[3].xyz - P) < 0.0) N = -N;

	float ndl = max(dot(N, toLight / max(d, 0.001)) * 0.8 + 0.2, 0.0);
	float x = d / lightPos.w;
	float fall = max(1.0 - x * x, 0.0);
	fall = fall * fall / (1.0 + mix(9.0, 14.0, kind.y) * x * x);
	vec3 scene = texelFetch(screenTex, p, 0).rgb;
	vec3 lit = lightColor * ndl * fall;
	vec3 bySun = sunDiffuseMap.rgb * max(dot(N, sunDir.xyz), 0.0);
	float open = kind.y > 0.5 ? SunAt(P + N * 4.0) : 1.0;
	// what is dark for lack of sun is not a dark colour: an explosion lights that up as well
	vec3 day = clamp(bySun * open + sunAmbientMap.rgb, 0.3, 1.0);
	lit *= scene * 2.2 / mix(vec3(1.0), day, kind.y) + mix(0.09, 0.03, kind.y); // the constant lets a coloured light show on ground of another colour
	// an explosion's light levels off near white, so the ground keeps its texture
	lit = mix(lit, lit / (1.0 + 0.55 * max(lit.r, max(lit.g, lit.b))), kind.y);

	float shade = 0.0;
	if (kind.x > 0.004) {
		float smoke = 1.0 - exp(-3.5 * kind.x * (Smoke(smokeLow, P) + Smoke(smokeHigh, P)));
		smoke *= 1.0 - smoothstep(2.5, 5.0, length(P - smokeLow.xyz) / max(smokeLow.w, 0.1) * 0.8);
		float share = dot(bySun, vec3(1.0)) / max(dot(bySun + sunAmbientMap.rgb, vec3(1.0)), 0.01);
		shade = smoke * share * SHADOW * open; // nothing to take away where it is in shadow already
	}
	fragColor = vec4(lit, shade);
}
]]

local fsSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 30000

uniform sampler2D ground1A;
uniform sampler2D ground1B;
uniform sampler2D ground2A;
uniform sampler2D ground2B;
uniform sampler2D airA;
uniform sampler2D airB;
//__DEPTHDEFS__
//__ENGINEUNIFORMBUFFERDEFS__

in DataVS {
	vec4 uv;
	vec4 tint;
	vec3 sunLocal;
	float blastLight;
	flat vec3 blastColor;
	flat vec4 look;
	flat float softness;
	float sunlit;
	flat vec3 ground;
};
out vec4 fragColor; // premultiplied: alpha 0 adds light, alpha 1 covers

vec4 Cell(sampler2D tex, vec2 p, float frame) { // two neighbouring frames, blended
	float f = clamp(frame, 0.0, 62.999), i = floor(f);
	p = clamp(p, 0.004, 0.996);
	vec2 c0 = vec2(mod(i, 8.0), floor(i / 8.0)), c1 = vec2(mod(i + 1.0, 8.0), floor((i + 1.0) / 8.0));
	vec2 dx = dFdx(p) / 8.0, dy = dFdy(p) / 8.0;
	p.y = 1.0 - p.y; // row 0 of the image is its top
	vec4 here = mix(textureGrad(tex, (c0 + p) / 8.0, dx, dy), textureGrad(tex, (c1 + p) / 8.0, dx, dy), f - i);
	// crisper: push every texel away from the average of what is around it
	vec2 size = vec2(textureSize(tex, 0));
	float lod = max(0.5 * log2(max(dot(dx * size, dx * size), dot(dy * size, dy * size))), 0.0) + 2.6;
	vec4 around = mix(textureLod(tex, (c0 + p) / 8.0, lod), textureLod(tex, (c1 + p) / 8.0, lod), f - i);
	return clamp(here + (here - around) * 0.45 * CRISP, 0.0, 1.0);
}

float Rand(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float Noise(vec2 p) {
	vec2 i = floor(p), f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(Rand(i), Rand(i + vec2(1, 0)), f.x), mix(Rand(i + vec2(0, 1)), Rand(i + vec2(1, 1)), f.x), f.y);
}

// light reaching the eye from one direction, from the six baked ones
float SixWay(vec4 a, vec4 b, vec3 L) {
	vec3 w = L * L;
	float s = w.x * (L.x > 0.0 ? a.r : b.r) + w.y * (L.y > 0.0 ? a.g : b.g) + w.z * (L.z > 0.0 ? b.b : a.b);
	float full = s / max(a.a, 0.01);
	full = mix(full, min(full, 1.0) * mix(0.62, 1.0, smoothstep(0.05, 0.55, a.a)), CRISP); // no bright rim where it is thin
	return a.a * pow(full, 1.5 + 0.35 * CRISP) * (1.55 + 0.20 * CRISP); // deepen the folds
}

vec3 FireColor(float i) { // deep red, orange, yellow, white with rising heat
	return vec3(1.0) - exp(-vec3(3.4 * i, 1.75 * pow(i, 1.45), 0.50 * pow(i, 2.2)));
}

void main()
{
	int part = int(look.x + 0.5);
	ivec2 p = ivec2(gl_FragCoord.xy - viewGeometry.zw);
	float sceneDepth = cameraProj[3][2] / (SceneNDC(p) + cameraProj[2][2]);
	float soft = clamp((sceneDepth - uv.w) / softness, 0.0, 1.0);
	vec2 q = uv.xy * 2.0 - 1.0;

	if (part == 1) {
		// soft all the way to its edge, with slowly churning wisps instead of an outline
		float body = 1.0 - smoothstep(0.0, 1.0, length(q));
		if (body <= 0.0) discard;
		vec2 w = q * 1.5 + look.y;
		float wisps = Noise(w + look.z * 0.8) * 0.6 + Noise(w * 2.3 - look.z * 1.3) * 0.4;
		float al = tint.a * soft * body * (0.35 + 1.3 * wisps);
		vec3 lit = tint.rgb * (sunDiffuseMap.rgb * sunlit * (0.30 + 0.60 * max(sunDir.y, 0.0)) + sunAmbientMap.rgb * 0.8);
		lit += tint.rgb * blastColor * blastLight * 0.35;
		fragColor = vec4(lit * al, al);
	} else if (part == 2) {
		vec4 a, b;
		if (look.y < 0.5)         { a = Cell(ground1A, uv.xy, uv.z); b = Cell(ground1B, uv.xy, uv.z); }
		else if (look.y < 1.5)    { a = Cell(ground2A, uv.xy, uv.z); b = Cell(ground2B, uv.xy, uv.z); }
		else                      { a = Cell(airA, uv.xy, uv.z);     b = Cell(airB, uv.xy, uv.z); }
		if (a.a < 0.004 && b.a < 0.004) discard;

		// Detail finer than the sheets have, drifting outward with the smoke: it frays the thin
		// edges and leaves the thick middle alone.
		vec2 w = q * (9.0 - 3.0 * look.z) + look.w * 0.01 + vec2(0.0, -look.z * 3.0);
		w += (vec2(Noise(w * 0.7 + 3.1), Noise(w * 0.7 + 17.3)) - 0.5) * 1.6;
		float grain = Noise(w) * 0.5 + Noise(w * 2.1 + 5.0) * 0.3 + Noise(w * 4.3 + 9.0) * 0.2 - 0.5;
		float whole = max(a.a, 0.004);
		float cut = clamp(whole + grain * 0.75 * (1.0 - whole), 0.0, 1.0);
		cut = smoothstep(0.04, 0.86, cut) * smoothstep(0.0, 0.10, whole); // a tighter edge
		cut = mix(whole, cut, CRISP);
		float veil = grain;
		grain *= CRISP;
		a *= cut / whole;
		b.rgb *= cut / whole;
		a.rgb *= 1.0 + grain * 0.5;
		b.rgb *= 1.0 + grain * 0.5;

		vec3 sun = sunDiffuseMap.rgb * sunlit * SixWay(a, b, normalize(sunLocal));
		float open = (a.r + a.b + b.r + b.b) * 0.17 + a.g * 0.32 + b.g * 0.0;
		vec3 bounce = ground * (sunDiffuseMap.rgb * max(sunDir.y, 0.0) * mix(0.5, 1.0, sunlit) + sunAmbientMap.rgb) * b.g; // off the ground below
		vec3 smoke = tint.rgb * (sun * 1.5 + sunAmbientMap.rgb * open * 0.75 + bounce * 0.55);

		// smoke thins from its edges inward as it ages
		float keep = tint.a * soft;
		float thin = smoothstep(0.25, 0.9, look.z);
		keep *= mix(1.0, smoothstep(0.0, 0.9, a.a), thin);
		// and comes apart in wisps, where it would otherwise fade like a picture
		float gone = smoothstep(0.30, 1.0, look.z);
		float wisp = Noise(q * 3.0 + look.w + vec2(0.0, -look.z * 1.5)) * 0.65 + (veil + 0.5) * 0.35;
		keep *= smoothstep(gone * 1.5 - 0.9, gone * 1.5 - 0.2, wisp) * (1.0 - 0.75 * gone) * (1.0 - smoothstep(0.9, 1.0, look.z));
		// the foot loses itself in the dust
		if (look.y < 1.5) keep *= mix(1.0, mix(0.25, 1.0, smoothstep(0.16, 0.36, uv.y + veil * 0.16)), smoothstep(0.04, 0.16, look.z));
		float heat = -log(max(1.0 - b.a, 0.004)) / 1.5;
		heat *= mix(1.0, mix(0.74, 1.12, smoothstep(0.03, 0.6, heat + grain * 0.35)), CRISP); // dark creases between bright billows
		heat *= mix(1.0, smoothstep(-0.28, 0.20, veil), 0.6 * smoothstep(0.0, 0.12, look.z)); // soot drawn over it as it cools
		vec3 fire = FireColor(heat * look.w);
		fire = mix(fire, vec3(dot(fire, vec3(0.30, 0.59, 0.11))), 0.05);
		fragColor = vec4(smoke * keep + fire * min(soft * 1.5, 1.0), a.a * keep);
	} else if (part == 3) {
		float ang = atan(q.y, q.x);
		float edge = 0.62 + 0.16 * sin(ang * 3.0 + look.z * 20.0) + 0.12 * sin(ang * 5.0 + look.z * 50.0);
		float al = smoothstep(edge, edge - 0.25, length(q)) * tint.a;
		fragColor = vec4(tint.rgb * (0.7 + 0.5 * q.y) * al, al);
	} else if (part == 4) {
		float across = 1.0 - q.x * q.x;
		float tail = smoothstep(-1.0, 0.7, q.y) * smoothstep(1.0, 0.75, q.y);
		fragColor = vec4(tint.rgb * across * across * tail, 0.0);
	} else {
		float d = length(q);
		if (d >= 1.0) discard;
		float halo = pow(1.0 - d, 2.6);
		float core = exp(-d * d * 26.0) * tint.a;
		fragColor = vec4((tint.rgb * halo * 0.50 + vec3(1.0, 0.92, 0.80) * core * 0.9) * soft, 0.0);
	}
}
]]

-- The beam: glare at the impact, the column of light, embers. Blended so that it saturates
-- softly to white instead of clipping.
local vsBeamSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 40000

layout (location = 0) in vec4 corner;   // xy: -1..1 quad corner, z: number within its part, w: part
layout (location = 1) in vec4 hitStart; // where it lands, first frame
layout (location = 2) in vec4 topEnd;   // where it comes from, frame it went out
layout (location = 3) in vec4 velSeed;  // movement of the impact per frame, seed 0..1
layout (location = 4) in vec4 colWidth; // colour, radius of the white core
layout (location = 5) in vec4 sizes;    // radius of the glow round the column, radius of the glare, brightness, 1 for a falling round
// A falling round: hitStart is the ground below it, topEnd where it is and how far it has come (0..1),
// velSeed its movement, sizes the radii of its shaft and halo when it is still far up.

//__DEPTHDEFS__
//__ENGINEUNIFORMBUFFERDEFS__

out DataVS {
	vec4 uv;          // xy: position in the quad (column: elmos from the axis, elmos above the impact)
	flat vec4 look;   // part, time in frames, seed, strength
	flat vec4 color;  // colour, core radius
	flat float reach; // radius the quad covers
};

float hash(float n) { return fract(sin((n + velSeed.w * 91.7) * 12.9898) * 43758.5453); }
void Hide() { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); }

// how much of the impact the camera can see, so hills and buildings hide the glare
float Visible(vec3 c) {
	float seen = 0.0;
	ivec2 res = textureSize(depthTex, 0);
	for (int i = 0; i < 9; i++) {
		vec3 q = c + (cameraViewInv[0].xyz * (float(i % 3) - 1.0) + cameraViewInv[1].xyz * (float(i / 3) - 1.0)) * colWidth.w * 1.6;
		vec4 clip = cameraViewProj * vec4(q, 1.0);
		vec2 ndc = clip.xy / clip.w;
		float d = -(cameraView * vec4(q, 1.0)).z;
		float scene = cameraProj[3][2] / (SceneNDC(ivec2((ndc * 0.5 + 0.5) * vec2(res))) + cameraProj[2][2]);
		seen += (any(greaterThan(abs(ndc), vec2(1.0))) || scene > d - colWidth.w * 4.0) ? 1.0 : 0.0;
	}
	return smoothstep(0.0, 0.7, seen / 9.0);
}

void main()
{
	float now = timeInfo.x + timeInfo.w;
	float age = now - hitStart.w, gone = max(now - topEnd.w, 0.0);
	int part = int(corner.w + 0.5);
	vec3 camPos = cameraViewInv[3].xyz;
	vec3 hit = hitStart.xyz + velSeed.xyz * timeInfo.w * (gone > 0.0 ? 0.0 : 1.0);
	uv = vec4(0.0);
	look = vec4(corner.w, now, velSeed.w, 0.0);
	color = colWidth;
	reach = 1.0;
	float power = smoothstep(-0.5, 3.0, age) * (1.0 + 0.9 * exp(-max(age, 0.0) / 6.0)) * sizes.z;
	power *= 1.0 + 0.05 * sin(now * 2.9) + 0.04 * sin(now * 4.7 + 1.0); // alive, not flickering

	if (sizes.w > 0.5) {
		float near = topEnd.w;
		vec3 p = topEnd.xyz + velSeed.xyz * timeInfo.w;
		look = vec4(3.0 + corner.w, now, near, sizes.z * smoothstep(0.0, 20.0, age));
		color.w = p.y - hitStart.y;
		if (part == 0) { // ---- halo round the round itself
			float dist = length(camPos - p);
			if (dot(cameraViewInv[2].xyz, camPos - p) <= 1.0) { Hide(); return; }
			reach = max(sizes.y * mix(1.0, 0.25, near), dist * 0.04);
			look.w *= mix(0.12, 1.1, near * near) * Visible(p);
			uv.xy = corner.xy;
			gl_Position = cameraViewProj * vec4(p + (cameraViewInv[0].xyz * corner.x + cameraViewInv[1].xyz * corner.y) * reach, 1.0);
		} else if (part == 1) { // ---- shaft of light from the round down to the ground
			vec3 side = cross(vec3(0.0, 1.0, 0.0), camPos - hitStart.xyz);
			float sl = length(side);
			side /= max(sl, 0.001);
			reach = sizes.x * mix(1.0, 0.13, near);
			look.w *= mix(0.16, 0.95, near * near) * smoothstep(0.3, 1.2, sl / reach);
			uv.xy = vec2(corner.x * reach, mix(0.0, color.w + 2500.0, corner.y * 0.5 + 0.5));
			gl_Position = cameraViewProj * vec4(hitStart.xyz + side * uv.x + vec3(0.0, uv.y, 0.0), 1.0);
		} else {
			Hide();
		}
		return;
	}

	if (part == 0) { // ---- glare
		float fade = clamp(1.0 - gone / 24.0, 0.0, 1.0);
		vec3 c = hit + vec3(0.0, colWidth.w * 0.6, 0.0);
		if (fade <= 0.0 || (cameraViewProj * vec4(c, 1.0)).w <= 1.0) { Hide(); return; }
		look.w = power * fade * fade * Visible(c);
		if (look.w <= 0.004) { Hide(); return; }
		reach = max(sizes.y, length(camPos - c) * 0.16) * mix(0.6, 1.0, fade);
		color.w = colWidth.w / reach;
		uv.xy = corner.xy;
		gl_Position = cameraViewProj * vec4(c + (cameraViewInv[0].xyz * corner.x + cameraViewInv[1].xyz * corner.y) * reach, 1.0);
	} else if (part == 1) { // ---- the column of light, turned to face the camera
		float fade = clamp(1.0 - gone / 12.0, 0.0, 1.0);
		if (fade <= 0.0) { Hide(); return; }
		vec3 up = topEnd.xyz - hitStart.xyz;
		float len = length(up);
		up /= len;
		vec3 side = cross(up, camPos - hit);
		float sl = length(side); // distance from the camera to the beam's axis
		side /= max(sl, 0.001);
		look.w = power * fade * fade * smoothstep(20.0, 160.0, sl);
		color.w = colWidth.w * (0.25 + 0.75 * fade) * smoothstep(-1.0, 5.0, age);
		reach = sizes.x;
		uv.xy = vec2(corner.x * reach, mix(-colWidth.w * 2.0, len, corner.y * 0.5 + 0.5));
		gl_Position = cameraViewProj * vec4(hit + side * uv.x + up * uv.y, 1.0);
	} else { // ---- embers drawn up round the beam
		float n = corner.z;
		float life = mix(22.0, 50.0, hash(n + 1.0));
		float t = (now + hash(n + 2.0) * life) / life;
		float born = floor(t);
		t -= born;
		float bornAt = now - t * life;
		if (bornAt < hitStart.w || bornAt > topEnd.w) { Hide(); return; } // only while it burns
		float r1 = hash(n + born * 7.3), r2 = hash(n + born * 3.1 + 40.0);
		float ang = 6.2832 * r1 + t * mix(2.0, 5.0, r2);
		float d = mix(colWidth.w * 1.2, sizes.x * 0.75, r2) * (0.35 + 0.65 * sqrt(t));
		// each stays where it was thrown up, so a moving beam leaves them behind it
		vec3 c = hit - velSeed.xyz * t * life + vec3(cos(ang) * d, 4.0 + sizes.x * (0.6 + 1.5 * r1) * t * (0.5 + 0.5 * t), sin(ang) * d);
		float s = max(mix(1.3, 2.8, r2) * (1.0 - 0.6 * t), length(camPos - c) * 0.0018);
		look.w = min(power, 1.4) * smoothstep(0.0, 0.1, t) * (1.0 - t);
		uv.xy = corner.xy;
		gl_Position = cameraViewProj * vec4(c + cameraViewInv[0].xyz * corner.x * s + cameraViewInv[1].xyz * corner.y * s * 2.2, 1.0);
	}
}
]]

local fsBeamSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 50000

in DataVS {
	vec4 uv;
	flat vec4 look;
	flat vec4 color;
	flat float reach;
};
out vec4 fragColor;

float Rand(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float Noise(vec2 p) {
	vec2 i = floor(p), f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(Rand(i), Rand(i + vec2(1, 0)), f.x), mix(Rand(i + vec2(0, 1)), Rand(i + vec2(1, 1)), f.x), f.y);
}
// noise round a circle, without a seam
float Around(float ang, float n, float t) {
	return Noise(vec2(cos(ang), sin(ang)) * n + vec2(t, look.z * 60.0 - t * 0.6));
}

void main()
{
	const vec3 WHITE = vec3(1.0, 0.97, 0.90);
	float t = look.y;
	vec3 c;
	if (look.x < 0.5) { // glare: a white heart, a warm bloom, fine shifting rays, a long thin streak
		vec2 q = uv.xy;
		float d = length(q);
		if (d >= 1.0) discard;
		float edge = (1.0 - d) * (1.0 - d);
		float core = color.w; // radius of the beam as a share of the quad
		float ang = atan(q.y, q.x);
		float x = d / core;
		float heart = 8.0 * exp(-x * x * 0.085);
		float bloom = 3.2 / (1.0 + x * x * 0.040) + 0.45 * edge;
		float rays = pow(Around(ang, 7.0, t * 0.012), 3.0) * 1.6 + pow(Around(ang, 19.0, -t * 0.020), 4.0) * 1.8;
		rays *= exp(-d * 4.2) * smoothstep(core * 0.5, core * 4.0, d);
		float streak = exp(-abs(q.y) / (core * 0.32)) * exp(-abs(q.x) * 4.5) * 0.8;
		c = WHITE * (heart + streak * 0.6) + mix(color.rgb, WHITE, 0.35 * exp(-x * 0.12)) * (bloom + rays + streak * 0.5) * edge;
	} else if (look.x < 1.5) { // column
		float h = uv.y, d = abs(uv.x);
		float wob = Noise(vec2(h * 0.012 + t * 0.55, look.z * 50.0));      // surges running down it
		float fine = Noise(vec2(h * 0.05 + t * 1.3, uv.x * 0.10 + 7.0));   // filaments
		float foot = exp(-max(h, 0.0) / (color.w * 6.0));                  // it swells where it lands
		float w = color.w * (0.86 + 0.28 * wob) * (1.0 + 0.9 * foot);
		float x = d / w;
		float core = 4.0 * exp(-x * x * x * x * 1.6);
		float sheath = 1.35 * exp(-x * x * 0.30) * (0.65 + 0.7 * fine);
		float edge = max(1.0 - d / reach, 0.0);
		float glow = (0.95 / (1.0 + x * x * 0.07) + 0.16) * edge * edge * (0.8 + 0.4 * wob);
		glow *= smoothstep(-color.w, color.w * 5.0, h); // the glare takes over near the ground
		c = WHITE * core + color.rgb * (sheath + glow);
	} else if (look.x > 3.5) { // shaft of light under a falling round, and its wake above
		float x = abs(uv.x) / reach, near = look.z;
		float below = color.w - uv.y;
		float along = below > 0.0 ? exp(-below / mix(6000.0, 800.0, near)) : exp(below / 350.0);
		float a = exp(-x * x * 5.0) * (1.0 - x) * along * smoothstep(0.0, reach * 0.9, uv.y);
		float line = exp(-x * x * 90.0) * near * near * along;
		c = color.rgb * a + mix(color.rgb, WHITE, 0.6) * line * 0.8;
		c = max(c + (Rand(gl_FragCoord.xy) - 0.5) * 0.012, 0.0); // hides banding in so faint a gradient
	} else if (look.x > 2.5) { // halo of a falling round
		float d = length(uv.xy), near = look.z;
		if (d >= 1.0) discard;
		c = color.rgb * exp(-d * d * mix(2.5, 7.0, near)) * (1.0 - d) + WHITE * exp(-d * d * 160.0) * near * near * 4.0;
		c = max(c + (Rand(gl_FragCoord.xy) - 0.5) * 0.012, 0.0);
	} else { // ember
		float d = length(uv.xy);
		float a = max(1.0 - d, 0.0);
		c = mix(color.rgb * vec3(1.0, 0.75, 0.5), WHITE, a * a) * a * a * 5.0;
	}
	fragColor = vec4(1.0 - exp(-c * look.w), 0.0);
}
]]

-- Lightning (Explosions.Arc): one flat strip per arc, turned to the camera. The strike and its side
-- strands are worked out in the fragment shader. The same strips draw the plasma round a PPC's shot.
local vsArcSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 60000

layout (location = 0) in vec4 corner;    // xy: -1..1
layout (location = 1) in vec4 fromStart; // where it comes from, first frame
layout (location = 2) in vec4 toLife;    // where it goes, frames until the last of it is gone
layout (location = 3) in vec4 colSeed;   // colour, random seed
layout (location = 4) in vec4 form;      // width of the core, how far it strays, frames it keeps striking, brightness
                                         // plasma round a shot: radius, how far along the shot is, minus its speed per frame, brightness

//__ENGINEUNIFORMBUFFERDEFS__

out DataVS {
	vec4 uv;          // along and across in elmos, depth
	flat vec4 color;  // colour, seed
	flat vec4 shape;  // form, with the core never thinner than about a pixel
	flat vec4 look;   // age, life, length, half width of the strip
};

void main()
{
	float age = timeInfo.x + timeInfo.w - fromStart.w;
	vec3 along = toLife.xyz - fromStart.xyz;
	float len = max(length(along), 0.01);
	along /= len;
	vec3 camPos = cameraViewInv[3].xyz;
	vec3 side = cross(along, camPos - fromStart.xyz);
	float sl = length(side);
	if (age < 0.0 || age >= toLife.w || sl < 0.01) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
	side /= sl;
	color = colSeed;
	shape = form;
	float dist = length(camPos - (fromStart.xyz + along * clamp(dot(camPos - fromStart.xyz, along), 0.0, len)));
	shape.x = max(shape.x, dist * 0.0008);
	float across = form.y * 1.5 + shape.x * 26.0;
	float over = shape.x * 8.0; // the strip reaches this far past both ends
	vec3 from = fromStart.xyz;
	if (form.z < 0.0) {
		from -= along * form.z * age; // it flies on between game frames
		across = over = shape.x * 2.0;
	}
	look = vec4(age, toLife.w, len, across);
	uv.x = mix(-over, len + over, corner.x * 0.5 + 0.5);
	uv.y = corner.y * across;
	vec3 pos = from + along * uv.x + side * uv.y;
	uv.zw = vec2(-(cameraView * vec4(pos, 1.0)).z, 0.0);
	gl_Position = cameraViewProj * vec4(pos, 1.0);
}
]]

local fsArcSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 70000

//__DEPTHDEFS__
//__ENGINEUNIFORMBUFFERDEFS__

in DataVS {
	vec4 uv;
	flat vec4 color;
	flat vec4 shape;
	flat vec4 look;
};
out vec4 fragColor;

float Rand(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float Noise(vec2 p) {
	vec2 i = floor(p), f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(Rand(i), Rand(i + vec2(1, 0)), f.x), mix(Rand(i + vec2(0, 1)), Rand(i + vec2(1, 1)), f.x), f.y);
}
float Kinks(float s, float seed) { // straight pieces between random points
	float i = floor(s);
	return mix(Rand(vec2(i, seed)), Rand(vec2(i + 1.0, seed)), s - i) - 0.5;
}
// how far a strand strays from the straight line, in elmos
float Path(float s, float seed) {
	float a = shape.y;
	float w = Kinks(s / (a * 3.2), seed) * 1.15 + Kinks(s / (a * 1.1), seed + 3.0) * 0.55
		+ Kinks(s / (a * 0.4), seed + 7.0) * 0.24 + Kinks(s / (a * 0.15), seed + 11.0) * 0.09;
	float ends = clamp(min(s, look.z - s) / min(a * 3.0, look.z * 0.4), 0.0, 1.0); // held at both ends
	return w * a * sqrt(ends);
}
float Off(float s, float u, float seed) { // distance from a strand
	float p = Path(s, seed), e = shape.y * 0.05;
	float slope = (Path(s + e, seed) - p) / e;
	return abs(u - p) / sqrt(1.0 + slope * slope);
}
vec3 Strand(float d, float w) { // white core in a coloured glow
	float x = d / w;
	return vec3(0.92, 0.97, 1.0) * exp(-x * x) * 3.2 + color.rgb * (1.5 * exp(-x * 0.55) + 1.1 / (1.0 + x * x * 0.10) + 0.22 * exp(-x * 0.13));
}

void main()
{
	float age = look.x, life = look.y, len = look.z, s = uv.x, u = uv.y, w = shape.x;
	float seed = floor(color.w * 900.0);
	float inside = smoothstep(-w * 8.0, 0.0, s) * smoothstep(-w * 8.0, 0.0, len - s);
	float edge = 1.0 - smoothstep(0.55, 1.0, abs(u) / look.w);
	vec3 c = vec3(0.0);
	float soft = clamp((cameraProj[3][2] / (SceneNDC(ivec2(gl_FragCoord.xy - viewGeometry.zw)) + cameraProj[2][2]) - uv.z) / (w * (shape.z < 0.0 ? 1.0 : 4.0)), 0.0, 1.0);

	if (shape.z < 0.0) { // plasma round a shot: a soft pillar of light, fullest at the shot, tapering ahead and behind
		float near = clamp(s < shape.y ? s / shape.y : (len - s) / (len - shape.y), 0.0, 1.0); // 1 at the shot, 0 at both ends
		float r = w * sqrt(max(1.0 - (1.0 - near) * (1.0 - near), 0.02));
		float x = u / r;
		float t = timeInfo.x + timeInfo.w;
		float flow = Noise(vec2(s / (w * 2.2) + t * 0.9, u / w * 1.4 + color.w * 60.0)) * 0.6
			+ Noise(vec2(s / (w * 0.9) + t * 1.7, u / w * 3.0 + color.w * 90.0)) * 0.4;
		float strength = mix(0.55, 1.0, near) * smoothstep(0.0, 0.55, near);
		c = color.rgb * (exp(-x * x * 2.4) + 0.8 * exp(-x * x * 9.0)) * (0.45 + 1.0 * flow) + vec3(0.92, 0.97, 1.0) * exp(-x * x * 200.0) * 0.4;
		fragColor = vec4(1.0 - exp(-c * strength * shape.w * edge * soft), 0.0);
		return;
	}

	// it strikes again and again along new paths, each fading until the next
	float every = 2.6;
	float n = floor(age / every), since = age - n * every;
	float hold = 1.0 - smoothstep(shape.z * 0.55, shape.z, age);
	if (hold > 0.0) {
		float k = seed + n * 13.0;
		float power = hold * (0.65 + 0.5 * Rand(vec2(n, seed))) * exp(-since * 0.28);
		float x = clamp(s, 0.0, len);
		c += Strand(Off(x, u, k), w) * power;
		// thinner strands that leave it and come back
		for (int i = 1; i <= 2; i++) {
			float fi = float(i);
			float here = smoothstep(0.50, 0.72, Noise(vec2(x / (shape.y * 4.5) + fi * 17.0, k)));
			float d = Off(x, u * mix(0.75, 0.62, fi - 1.0), k + 100.0 * fi);
			c += Strand(d, w * 0.5) * power * 0.55 * here;
		}
	}

	fragColor = vec4(1.0 - exp(-c * shape.w * inside * edge * soft), 0.0);
}
]]

--------------------------------------------------------------------------------
-- Plasma coils: glowing threads wound round an axis (corkscrews, and rings, which are one turn
-- with no length) and the ball of plasma in the middle of a hit
--------------------------------------------------------------------------------

local coilNoise = [[
float Rand(vec3 p) { return fract(sin(dot(p, vec3(127.1, 311.7, 74.7))) * 43758.5453); }
float Noise(vec3 p) {
	vec3 i = floor(p), f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	vec4 a = vec4(Rand(i), Rand(i + vec3(1, 0, 0)), Rand(i + vec3(0, 1, 0)), Rand(i + vec3(1, 1, 0)));
	vec4 b = vec4(Rand(i + vec3(0, 0, 1)), Rand(i + vec3(1, 0, 1)), Rand(i + vec3(0, 1, 1)), Rand(i + vec3(1, 1, 1)));
	a = mix(a, b, f.z);
	return mix(mix(a.x, a.y, f.x), mix(a.z, a.w, f.x), f.y);
}
]]

local vsCoilSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 80000

layout (location = 0) in vec4 corner;      // xy: -1..1, which piece of the thread
layout (location = 1) in vec4 centerStart; // where it starts, first frame
layout (location = 2) in vec4 axisLife;    // the axis, frames it lasts
layout (location = 3) in vec4 colSeed;     // colour, random seed
layout (location = 4) in vec4 form;        // radius at first and at last, width of the core, 0: a thread, 1: a ball, 2: the sheet
                                           // of plasma between a thread and its axis
layout (location = 5) in vec4 twist;       // turns, length, spin per frame, angle it starts at
layout (location = 6) in vec4 drift;       // how it moves per frame, 1: what a shot leaves behind it in the air

//__ENGINEUNIFORMBUFFERDEFS__

out DataVS {
	vec4 uv;         // thread: along and across the piece in elmos; ball: place in it -1..1; sheet: along 0..1, from the
	                 // thread to the axis 0..1, angle; depth
	flat vec4 piece; // thread: half its length, width of the core, brightness, how much plasma flows here
	flat vec4 color; // colour, seed
	flat vec4 look;  // age 0..1, kind (form.w), how fast a corkscrew comes out (0: a ring), radius
};

//__NOISE__

float age, t, ease;
vec3 e1, e2;

vec3 Thread(float u) {
	float a = 6.28319 * twist.x * u + twist.w + twist.z * age;
	float r = mix(form.x, form.y, ease);
	if (twist.y > 0.0) { // a corkscrew opens up from a narrow end, and wavers
		r *= drift.w > 0.5 ? mix(0.35, 1.0, smoothstep(0.0, 0.16, u)) * mix(1.0, 0.05, smoothstep(0.15, 1.0, u)) : 0.22 + 0.78 * pow(max(u, 0.0), 0.7);
		r *= 1.0 + 0.16 * sin(u * 17.0 + colSeed.w * 40.0 + age * 0.5) * u;
	}
	return axisLife.xyz * (twist.y * u * mix(drift.w > 0.5 ? 0.9 : 0.6, 1.0, ease)) + (e1 * cos(a) + e2 * sin(a)) * r;
}

void main()
{
	age = timeInfo.x + timeInfo.w - centerStart.w;
	t = age / axisLife.w;
	gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
	color = colSeed;
	uv = vec4(0.0);
	piece = vec4(0.0);
	look = vec4(t, form.w, twist.y > 0.0 ? (drift.w > 0.5 ? 9.0 : 3.2) : 0.0, 0.0); // behind a shot it is there almost at once
	if (t < 0.0 || t >= 1.0 || (form.w == 1.0 && corner.z > 0.5)) return;
	ease = 1.0 - (1.0 - t) * (1.0 - t) * (1.0 - t);
	look.w = mix(form.x, form.y, ease);
	vec3 camPos = cameraViewInv[3].xyz;
	vec3 center = centerStart.xyz + drift.xyz * age;
	if (form.w == 1.0) {
		uv.xy = corner.xy * 1.7;
		// drawn in front of the ball, so what it hit doesn't cut it in half
		vec4 view = cameraView * vec4(center, 1.0);
		uv.w = -view.z;
		float nearer = max(1.0 - look.w / max(uv.w, 1.0), 0.2);
		view.xy += uv.xy * look.w;
		view.xyz *= nearer;
		gl_Position = cameraProj * view;
		return;
	}
	e1 = normalize(cross(axisLife.xyz, abs(axisLife.y) < 0.9 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0)));
	e2 = cross(axisLife.xyz, e1);
	float u = (corner.z + (form.w == 2.0 ? corner.x * 0.5 + 0.5 : 0.5)) / float(COIL);
	vec3 pos = center + Thread(u);
	float angle = 6.28319 * twist.x * u;
	if (form.w == 2.0) {
		vec3 axis = center + axisLife.xyz * dot(pos - center, axisLife.xyz);
		pos = mix(pos, axis, (corner.y * 0.5 + 0.5) * (twist.y > 0.0 ? 0.9 : 0.55));
		uv = vec4(u, corner.y * 0.5 + 0.5, angle, -(cameraView * vec4(pos, 1.0)).z);
		gl_Position = cameraViewProj * vec4(pos, 1.0);
		return;
	}
	// a piece of the thread, seen from here: the soft ends of neighbours add up to an even line
	vec4 a = cameraView * vec4(center + Thread(u - 0.5 / float(COIL)), 1.0);
	vec4 b = cameraView * vec4(center + Thread(u + 0.5 / float(COIL)), 1.0);
	vec2 along = b.xy - a.xy;
	float len = length(along);
	along = len > 0.0001 ? along / len : vec2(1.0, 0.0);
	vec2 c = vec2(cos(angle), sin(angle));
	float now = timeInfo.x + timeInfo.w, seed = colSeed.w * 60.0;
	float flow = Noise(vec3(c.x * 1.1 + seed, c.y * 1.1 + u * twist.y * 0.05, now * 0.14)) * 0.6
		+ Noise(vec3(c * 3.2 + seed, u * twist.y * 0.15 - now * 0.3)) * 0.4;
	float power;
	if (twist.y > 0.0) { // a corkscrew bores its way out, then lets go from the near end
		power = smoothstep(0.0, 0.15, t * look.z - u) * smoothstep(-0.45, 0.10, u - (t * 1.6 - 0.6)) * smoothstep(1.0, drift.w > 0.5 ? 0.92 : 0.80, u) * smoothstep(1.0, 0.45, t);
	} else {
		power = pow(1.0 - t, 1.3);
	}
	power *= smoothstep(t * 0.5 - 0.35, t * 0.5 + 0.25, flow) * (0.5 + 0.9 * flow);
	// the far side is dimmer, so it reads as a coil and not as a lattice
	float back = dot(Thread(u) - axisLife.xyz * dot(Thread(u), axisLife.xyz), normalize(camPos - center)) / max(look.w, 0.01);
	power *= mix(0.35, 1.0, smoothstep(-0.7, 0.5, back)) * min(length(b.xyz - a.xyz) / max(len, 0.001), 1.6);
	if (power < 0.01) return;
	float thick = form.z * (0.65 + 0.8 * flow);
	if (drift.w > 0.5) thick *= mix(1.0, 0.13, smoothstep(0.0, 0.80, t)) * mix(1.0, 0.08, smoothstep(0.05, 1.0, u)); // thick at first, then it thins out, drawn to a point
	float w = max(thick, length(camPos - pos) * 0.0008);
	piece = vec4(len * 0.5, w, power, flow);
	vec2 reach = vec2(len * 0.5 + w * 6.0, w * 6.0);
	uv.xy = corner.xy * reach;
	vec4 view = 0.5 * (a + b);
	uv.w = -view.z;
	view.xy += along * uv.x + vec2(-along.y, along.x) * uv.y;
	gl_Position = cameraProj * view;
}
]]

local fsCoilSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 90000

//__DEPTHDEFS__
//__ENGINEUNIFORMBUFFERDEFS__

in DataVS {
	vec4 uv;
	flat vec4 piece;
	flat vec4 color;
	flat vec4 look;
};
out vec4 fragColor;

const vec3 WHITE = vec3(0.90, 0.96, 1.0);

//__NOISE__

void main()
{
	float t = look.x, now = timeInfo.x + timeInfo.w, seed = color.w * 60.0;
	float scene = cameraProj[3][2] / (SceneNDC(ivec2(gl_FragCoord.xy - viewGeometry.zw)) + cameraProj[2][2]);
	vec3 c;
	if (look.y == 1.0) { // the ball: threads of plasma crawling over a glowing bubble that comes apart
		float r2 = dot(uv.xy, uv.xy);
		float z = sqrt(max(1.0 - r2, 0.0));
		vec3 p = vec3(uv.xy, z) * 1.9 + vec3(seed, now * 0.10, seed * 0.7);
		p += (vec3(Noise(p * 1.3), Noise(p * 1.3 + 7.0), Noise(p * 1.3 + 19.0)) - 0.5) * 1.3;
		float n = Noise(p * 1.6);
		float thread = pow(1.0 - abs(2.0 * n - 1.0), 4.5);
		float whole = smoothstep(t * 1.15 - 0.25, t * 1.15 + 0.1, Noise(p * 1.1 + 31.0));
		float in1 = smoothstep(1.0, 0.90, sqrt(r2));
		float rim = pow(1.0 - z, 2.2);
		c = color.rgb * in1 * whole * (0.8 + 0.5 * rim + 2.6 * thread) + WHITE * in1 * whole * pow(thread, 3.0) * 0.6;
		c += color.rgb * exp(-r2 * 1.6) * 1.2 * (1.0 - t);
		float burst = max(1.0 - t / 0.45, 0.0);
		c += (WHITE * 2.6 * exp(-r2 * 9.0) + color.rgb * 1.6 * exp(-r2 * 2.6)) * burst * burst;
		c *= (1.0 - t) * smoothstep(1.7, 1.2, sqrt(r2));
		c *= clamp((scene - uv.w + z * look.w) / (look.w * 0.35), 0.0, 1.0);
	} else {
		if (look.y == 2.0) { // the sheet
			float streak = Noise(vec3(uv.z * 0.9 - now * 0.15, uv.y * 4.5 + seed, now * 0.1));
			float power = look.z > 0.0 ? smoothstep(0.0, 0.15, t * look.z - uv.x) * smoothstep(-0.45, 0.10, uv.x - (t * 1.6 - 0.6)) * smoothstep(1.0, 0.6, uv.x)
				: 1.0;
			float in2 = 1.0 - uv.y;
			c = color.rgb * in2 * sqrt(in2) * (0.25 + 3.2 * streak * streak) * power * pow(1.0 - t, 1.3) * (look.z > 0.0 ? 0.8 : 1.3);
		} else {
			vec2 q = uv.xy / piece.y;
			float h = piece.x / piece.y;
			vec2 ends = vec2(q.x + h, q.x - h);
			float core = 0.5 * (tanh(ends.x * 1.2) - tanh(ends.y * 1.2)) * exp(-q.y * q.y);
			float halo = 0.5 * (tanh(ends.x * 0.45) - tanh(ends.y * 0.45)) * exp(-q.y * q.y * 0.14);
			c = (WHITE * core * piece.w * 1.6 / (1.0 + 0.3 * max(piece.y - 1.5, 0.0)) + color.rgb * (core * 1.4 + halo * 0.9)) * piece.z;
			c *= smoothstep(1.0, 0.75, length(max(vec2(abs(q.x) - h, q.y), 0.0)) / 6.0);
		}
		c *= clamp((scene - uv.w) / 3.0 + 0.3, 0.0, 1.0);
	}
	fragColor = vec4(1.0 - exp(-c), 0.0);
}
]]

--------------------------------------------------------------------------------
-- Shells and bullets in flight: a white-hot slug drawing a cooling tracer and a wisp of smoke. The
-- strip bends along the arc it has flown.
--------------------------------------------------------------------------------

local vsShellSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 100000

layout (location = 0) in vec4 corner;    // xy: -1..1, which piece of the strip; the last is the glow round the shell
layout (location = 1) in vec4 posStart;  // where it is as the frame starts, that frame
layout (location = 2) in vec4 velGrav;   // how far it moves in a frame, how much faster it falls each frame
layout (location = 3) in vec4 form;      // radius, length of the tracer, of the smoke, how thin it may get far away
layout (location = 4) in vec4 colHeat;   // colour of the tracer, brightness
layout (location = 5) in vec4 extra;     // how far it has flown, random seed, how thick the smoke is, glow

//__ENGINEUNIFORMBUFFERDEFS__

out DataVS {
	vec4 uv;         // behind the middle of the shell and across, in elmos (glow: -1..1); depth; 1: the glow
	flat vec4 shape; // form
	flat vec4 color;
	flat vec4 more;  // extra
};

void main()
{
	float age = timeInfo.x + timeInfo.w - posStart.w;
	gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
	uv = vec4(0.0);
	shape = form; color = colHeat; more = extra;
	if (age < 0.0 || age > 2.0) return;
	// it trails back no further than the way it has come, up to this very moment: a fast shell has crossed
	// a hundred elmos by the end of its first frame, and may have hit something by the next
	more.x += length(velGrav.xyz) * age;
	shape.y = min(form.y, more.x + 4.0);
	shape.z = min(form.z, more.x);
	vec3 camPos = cameraViewInv[3].xyz;
	vec3 now = posStart.xyz + velGrav.xyz * age;
	float dist = length(camPos - now);
	shape.x = max(form.x, dist * form.w); // never much thinner than a pixel
	float r = shape.x;
	if (corner.z > float(SHELL) - 0.5) {
		uv = vec4(corner.xy, 0.0, 1.0);
		vec4 view = cameraView * vec4(now, 1.0);
		uv.z = -view.z;
		view.xy += corner.xy * r * 7.0;
		gl_Position = cameraProj * view;
		return;
	}
	float speed = max(length(velGrav.xyz), 0.01);
	float front = r * 2.5;
	float s = mix(-front, max(shape.y, shape.z), (corner.z + corner.x * 0.5 + 0.5) / float(SHELL));
	float back = max(s, 0.0) / speed;
	vec3 pos = now - velGrav.xyz * (s / speed) - vec3(0.0, 0.5 * velGrav.w * back * back, 0.0);
	vec3 along = normalize(-velGrav.xyz - vec3(0.0, velGrav.w * back, 0.0));
	vec3 side = cross(along, normalize(camPos - pos));
	side /= max(length(side), 0.05);
	uv = vec4(s, corner.y * r * 4.0, 0.0, 0.0);
	pos += side * uv.y;
	uv.z = -(cameraView * vec4(pos, 1.0)).z;
	gl_Position = cameraViewProj * vec4(pos, 1.0);
}
]]

local fsShellSrc = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
//__DEFINES__
#line 110000

//__DEPTHDEFS__
//__ENGINEUNIFORMBUFFERDEFS__

in DataVS {
	vec4 uv;
	flat vec4 shape;
	flat vec4 color;
	flat vec4 more;
};
out vec4 fragColor;

float Rand(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float Noise(vec2 p) {
	vec2 i = floor(p), f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(Rand(i), Rand(i + vec2(1, 0)), f.x), mix(Rand(i + vec2(0, 1)), Rand(i + vec2(1, 1)), f.x), f.y);
}

void main()
{
	float r = shape.x;
	float scene = cameraProj[3][2] / (SceneNDC(ivec2(gl_FragCoord.xy - viewGeometry.zw)) + cameraProj[2][2]);
	float soft = clamp((scene - uv.z) / (r * 2.0) + 0.4, 0.0, 1.0);
	if (uv.w > 0.5) { // the glow in the air
		float d2 = dot(uv.xy, uv.xy);
		vec3 c = color.rgb * more.w * (0.55 * exp(-d2 * 14.0) + 0.16 * exp(-d2 * 3.5)) * smoothstep(1.0, 0.5, d2);
		fragColor = vec4(c * soft, 0.0);
		return;
	}
	float s = uv.x, u = uv.y;
	float air = more.x - s; // a place in the air, so that smoke stays where it is while the shell flies on
	vec3 c = vec3(0.0);
	float alpha = 0.0;

	// smoke
	if (shape.z > 0.0 && s > 0.0) {
		float k = s / shape.z;
		float wide = r * mix(0.8, 2.5, sqrt(clamp(k, 0.0, 1.0)));
		float drift = (Noise(vec2(air * 0.035, more.y * 50.0)) - 0.5) * r * 1.6 * k;
		float x = (u - drift) / wide;
		float puffs = Noise(vec2(air * 0.10, x * 0.9 + more.y * 90.0)) * 0.6 + Noise(vec2(air * 0.27, x * 2.0)) * 0.4;
		alpha = more.z * exp(-x * x * 1.6) * smoothstep(0.0, 0.12, k) * pow(max(1.0 - k, 0.0), 1.2) * (0.35 + 1.2 * puffs);
		c = vec3(0.62, 0.60, 0.57) * (sunDiffuseMap.rgb * 0.45 + sunAmbientMap.rgb * 0.7) * alpha;
	}

	// the tracer: white-hot at the shell, cooling to a dull red behind it
	float k = clamp(s / shape.y, 0.0, 1.0);
	float w = r * mix(1.0, 0.25, sqrt(k));
	float x = u / w;
	float streak = 0.65 + 0.7 * Noise(vec2(air * 0.09, u / r * 1.6 + more.y * 70.0));
	float head = smoothstep(-r * 2.4, r * 0.4, s - abs(u) * 0.9);
	float cool = 1.0 - k;
	vec3 hot = mix(vec3(0.75, 0.10, 0.02), color.rgb, smoothstep(0.0, 0.65, cool));
	vec3 fire = hot * exp(-x * x * 1.1) * 1.7 * cool * cool * streak
		+ vec3(1.0, 0.90, 0.68) * exp(-x * x * 3.0) * 2.2 * pow(cool, 7.0);
	fire += hot * exp(-abs(u) / r * 1.3) * 0.28 * cool * cool * cool;
	fire *= head * color.a;
	fire = 1.0 - exp(-fire);
	c += fire;
	alpha = max(alpha, max(fire.r, max(fire.g, fire.b))); // only adding light, it would vanish over snow and pale sand

	float edge = smoothstep(r * 4.0, r * 3.0, abs(u));
	fragColor = vec4(c, alpha) * edge * soft;
}
]]

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local IVT
local lightShader, shader
local quadVBO, instances
local beamShader, beamVBO, beamInstances
local arcShader, arcInstances
local coilShader, coilVBO, coilInstances
local coils = {}   -- list of instance values
local shellShader, shellVBO, shellInstances
local shells = {}  -- list of instance values, replaced every game frame
local arcs = {}    -- list of instance values, oldest first
local sheaths = {} -- the same for plasma round shots in flight, replaced every game frame
local screenTex, depthTex
local vsx, vsy, vpx, vpy = 1, 1, 0, 0
local numVertices = 0

local configs = {}
local live = {}    -- list of {endFrame =, [1..24] instance values}, oldest first
local pending = {} -- secondary blasts waiting for their frame
local lightInstances
local falling = {} -- key -> a round falling from orbit, laid out like a beam
local flashes = {} -- list of muzzle flashes, rows for the light pass
local flying = {}  -- rows for beams and projectiles in flight, replaced every game frame
local beams = {}   -- key -> a burning beam: {x, y, z, ... instance values, light = its row for the light pass}
local lastHit = {} -- key -> frame, so a beam that hits every frame doesn't pile up
local dirty = false

local function MakeShader(fs, light, uniformInt, name, vs)
	local LuaShader = gl.LuaShader
	local engineDefs = LuaShader.GetEngineUniformBufferDefs()
	local clip01 = (not Platform or Platform.glSupportClipSpaceControl) and "1" or "0"
	local defines = LuaShader.CreateShaderDefinesString({ LIGHT = light, CRISP = string.format("%.3f", CRISP), HALO = string.format("%.3f", HALO), SHADOW = string.format("%.3f", SHADOW), DEPTH_CLIP01 = clip01, RING = RING, SKIRT = SKIRT, COIL = COIL, SHELL = SHELL })
	local function Fill(src)
		src = src:gsub("//__DEPTHDEFS__", function() return depthDefs end)
		src = src:gsub("//__SHADOWDEFS__", function() return shadowDefs end)
		src = src:gsub("//__ENGINEUNIFORMBUFFERDEFS__", function() return engineDefs end)
		src = src:gsub("//__DEFINES__", function() return defines end)
		return src
	end
	local s = LuaShader({ vertex = Fill(vs or vsSrc), fragment = Fill(fs), uniformInt = uniformInt }, name)
	return s:Initialize() and s or nil
end

local function FreeScreenTextures()
	if screenTex then gl.DeleteTexture(screenTex); screenTex = nil end
	if depthTex then gl.DeleteTexture(depthTex); depthTex = nil end
end

local function MakeScreenTextures()
	FreeScreenTextures()
	vsx, vsy, vpx, vpy = spGetViewGeometry()
	local opts = { min_filter = GL.NEAREST, mag_filter = GL.NEAREST, wrap_s = GL.CLAMP_TO_EDGE, wrap_t = GL.CLAMP_TO_EDGE }
	screenTex = gl.CreateTexture(vsx, vsy, opts)
	opts.format = 0x1902 -- GL_DEPTH_COMPONENT
	depthTex = gl.CreateTexture(vsx, vsy, opts)
	return screenTex and depthTex
end

function Explosions.Init(fxConfigs)
	configs = fxConfigs
	if not (gl.CreateShader and gl.GetVBO and gl.GetVAO and gl.CopyToTexture) then
		spEcho("fx_explosions_gl4: no GL4 support, explosions disabled")
		return false
	end
	if not (gl.LuaShader and gl.InstanceVBOTable) then
		VFS.Include("modules/graphics/init.lua").Init(gl)
	end
	IVT = gl.InstanceVBOTable

	lightShader = MakeShader(fsLightSrc, 1, { screenTex = 8, depthTex = 9, shadowTex = 6 }, "MCL Explosion Light GL4")
	shader = MakeShader(fsSrc, 0, {
		ground1A = 0, ground1B = 1, ground2A = 2, ground2B = 3, airA = 4, airB = 5,
		depthTex = 9, heightMap = 10, miniMap = 11, shadowTex = 6,
	}, "MCL Explosions GL4")
	beamShader = MakeShader(fsBeamSrc, 0, { depthTex = 9 }, "MCL Orbital Beam GL4", vsBeamSrc)
	arcShader = MakeShader(fsArcSrc, 0, { depthTex = 9 }, "MCL Lightning GL4", vsArcSrc)
	coilShader = MakeShader(fsCoilSrc:gsub("//__NOISE__", coilNoise), 0, { depthTex = 9 }, "MCL Plasma Coils GL4", vsCoilSrc:gsub("//__NOISE__", coilNoise))
	shellShader = MakeShader(fsShellSrc, 0, { depthTex = 9 }, "MCL Shells GL4", vsShellSrc)
	if not (lightShader and shader and beamShader and arcShader and coilShader and shellShader) then
		spEcho("fx_explosions_gl4: shader compile failed, explosions disabled")
		return false
	end

	-- the light's quad first, then the parts in the order they are drawn
	local verts = {}
	local function Quads(part, count, first)
		for i = first or 0, count - 1 do
			for _, c in ipairs({ { -1, -1 }, { 1, -1 }, { 1, 1 }, { 1, 1 }, { -1, 1 }, { -1, -1 } }) do
				verts[#verts + 1] = c[1]
				verts[#verts + 1] = c[2]
				verts[#verts + 1] = i
				verts[#verts + 1] = part
			end
		end
	end
	Quads(0, 1)
	Quads(1, RING, SKIRT)
	Quads(3, CLODS)
	Quads(2, 1)
	Quads(1, SKIRT)
	Quads(4, SPARKS)
	Quads(5, 1)
	numVertices = #verts / 4
	quadVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not quadVBO then return false end
	quadVBO:Define(numVertices, { { id = 0, name = "corner", size = 4 } })
	quadVBO:Upload(verts)

	verts = {}
	Quads(0, 1)
	Quads(1, 1)
	Quads(2, EMBERS)
	beamVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not beamVBO then return false end
	beamVBO:Define(#verts / 4, { { id = 0, name = "corner", size = 4 } })
	beamVBO:Upload(verts)
	beamInstances = IVT.makeInstanceVBOTable({
		{ id = 1, name = "hitStart", size = 4 },
		{ id = 2, name = "topEnd", size = 4 },
		{ id = 3, name = "velSeed", size = 4 },
		{ id = 4, name = "colWidth", size = 4 },
		{ id = 5, name = "sizes", size = 4 },
	}, MAX_BEAMS + MAX_FALLING, "MCL orbital beams GL4")
	if not beamInstances then return false end
	beamInstances.VAO = IVT.makeVAOandAttach(beamVBO, beamInstances.instanceVBO)

	arcInstances = IVT.makeInstanceVBOTable({
		{ id = 1, name = "fromStart", size = 4 },
		{ id = 2, name = "toLife", size = 4 },
		{ id = 3, name = "colSeed", size = 4 },
		{ id = 4, name = "form", size = 4 },
	}, MAX_ARCS + MAX_SHEATHS, "MCL lightning GL4")
	if not arcInstances then return false end
	arcInstances.VAO = IVT.makeVAOandAttach(quadVBO, arcInstances.instanceVBO)

	verts = {}
	Quads(0, COIL)
	coilVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not coilVBO then return false end
	coilVBO:Define(#verts / 4, { { id = 0, name = "corner", size = 4 } })
	coilVBO:Upload(verts)
	coilInstances = IVT.makeInstanceVBOTable({
		{ id = 1, name = "centerStart", size = 4 },
		{ id = 2, name = "axisLife", size = 4 },
		{ id = 3, name = "colSeed", size = 4 },
		{ id = 4, name = "form", size = 4 },
		{ id = 5, name = "twist", size = 4 },
		{ id = 6, name = "drift", size = 4 },
	}, MAX_COILS, "MCL plasma coils GL4")
	if not coilInstances then return false end
	coilInstances.VAO = IVT.makeVAOandAttach(coilVBO, coilInstances.instanceVBO)

	verts = {}
	Quads(0, SHELL + 1)
	shellVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not shellVBO then return false end
	shellVBO:Define(#verts / 4, { { id = 0, name = "corner", size = 4 } })
	shellVBO:Upload(verts)
	shellInstances = IVT.makeInstanceVBOTable({
		{ id = 1, name = "posStart", size = 4 },
		{ id = 2, name = "velGrav", size = 4 },
		{ id = 3, name = "form", size = 4 },
		{ id = 4, name = "colHeat", size = 4 },
		{ id = 5, name = "extra", size = 4 },
	}, MAX_SHELLS, "MCL shells GL4")
	if not shellInstances then return false end
	shellInstances.VAO = IVT.makeVAOandAttach(shellVBO, shellInstances.instanceVBO)

	local layout = {
		{ id = 1, name = "posStart", size = 4 },
		{ id = 2, name = "shape", size = 4 },
		{ id = 3, name = "light", size = 4 },
		{ id = 4, name = "amounts", size = 4 },
		{ id = 5, name = "extra", size = 4 },
		{ id = 6, name = "misc", size = 4 },
	}
	lightInstances = IVT.makeInstanceVBOTable(layout, MAX_LIGHTS + MAX_BEAMS + MAX_FALLING, "MCL lights GL4")
	if not lightInstances then return false end
	lightInstances.VAO = IVT.makeVAOandAttach(quadVBO, lightInstances.instanceVBO)
	instances = IVT.makeInstanceVBOTable(layout, MAX_EXPLOSIONS, "MCL explosions GL4")
	if not instances then return false end
	instances.numVertices = numVertices
	instances.primitiveType = GL.TRIANGLES
	instances.vertexVBO = quadVBO
	instances.VAO = IVT.makeVAOandAttach(quadVBO, instances.instanceVBO)
	return MakeScreenTextures() and true or false
end

function Explosions.ViewResize()
	if instances then MakeScreenTextures() end
end

--------------------------------------------------------------------------------
-- Adding and dropping
--------------------------------------------------------------------------------

local WHITE = { 1, 1, 1 }

local function AddArc(x1, y1, z1, x2, y2, z2, start, life, c, width, stray, strikes, brightness)
	if #arcs >= MAX_ARCS then table.remove(arcs, 1) end
	arcs[#arcs + 1] = { x1, y1, z1, start, x2, y2, z2, life, c[1], c[2], c[3], rand(), width, stray, strikes, brightness }
	dirty = true
end

-- Short arcs that crawl out of a hit. t: the arcs table of an effect
local function Discharge(t, color, x, y, z, frame, onGround)
	for i = 1, t.count do
		local ang = 6.2832 * (i + rand() * 0.8) / t.count
		local up = onGround and rand() * 0.75 or rand() * 1.7 - 0.85
		local flat = math.sqrt(1 - up * up)
		local len = t.length * (0.45 + 0.75 * rand())
		local tx, ty, tz = x + math.cos(ang) * flat * len, y + up * len, z + math.sin(ang) * flat * len
		ty = math.max(ty, spGetGroundHeight(tx, tz) + 1)
		local strikes = 4 + rand() * 4
		AddArc(x, y + 1, z, tx, ty, tz, frame + math.floor((i - 1) / t.count * t.life * rand()), strikes,
			color, t.width * (0.7 + 0.5 * rand()), len * 0.24, strikes, t.brightness)
	end
end

-- A bolt of lightning between two points, for effects with a bolt table in the config.
function Explosions.Arc(name, x1, y1, z1, x2, y2, z2)
	local fx = configs[name]
	local b = fx and fx.bolt
	if not instances or not b then return end
	AddArc(x1, y1, z1, x2, y2, z2, spGetGameFrame(), b.strikes, fx.color, b.width, b.stray, b.strikes, 1)
	local c, l = fx.color, b.light
	Explosions.Flash(x1, y1, z1, c[1] * l, c[2] * l, c[3] * l, b.lightRadius, b.strikes, x2 - x1, y2 - y1, z2 - z1)
end

-- One coil of plasma round the axis ax, ay, az (length 1). turns with length: a corkscrew; 1 turn
-- without: a ring; no turns: a ball. delay: frames until it shows; vx, vy, vz: it moves along with this;
-- left: 1 if it is what a shot leaves behind it
local function AddCoil(x, y, z, ax, ay, az, delay, life, c, bright, r1, r2, width, turns, length, spin, angle, vx, vy, vz, left)
	local seed = rand()
	for kind = turns == 0 and 1 or 0, turns == 0 and 1 or 2, 2 do -- a ball, or a thread and its sheet
		if #coils >= MAX_COILS then table.remove(coils, 1) end
		coils[#coils + 1] = { x, y, z, spGetGameFrame() + delay, ax, ay, az, life, c[1] * bright, c[2] * bright, c[3] * bright, seed,
			r1, r2, width, kind, turns, length, spin, angle, vx or 0, vy or 0, vz or 0, left or 0 }
	end
	dirty = true
end

local function Unit(x, y, z)
	local l = math.sqrt(x * x + y * y + z * z)
	if l < 0.001 then return 0, 1, 0 end
	return x / l, y / l, z / l
end

-- The muzzle flare of a PPC: twisting strands of the plasma round the shot, left behind in the air.
-- dx, dy, dz: where the shot goes; vx, vy, vz: how the shooter moves
-- cfg: an entry of flares in LuaRules/Configs/fx_light_fxs.lua
function Explosions.Corkscrew(cfg, x, y, z, dx, dy, dz, vx, vy, vz)
	if not instances then return end
	dx, dy, dz = Unit(dx, dy, dz)
	local angle = rand() * 6.2832
	for i = 1, cfg.strands do
		local k = i == 1 and 1 or 0.6 -- one leads, the others wind round with it
		AddCoil(x, y, z, dx, dy, dz, 0, cfg.life, cfg.color, cfg.brightness * k, cfg.radius, cfg.radius * 1.2,
			cfg.width * k, cfg.turns, cfg.length, cfg.spin, angle + 6.2832 * i / cfg.strands, 0, 0, 0, 1)
	end
	AddCoil(x, y, z, dx, dy, dz, 0, cfg.life * 0.45, cfg.color, cfg.brightness, cfg.radius * 0.5, cfg.radius * 0.9, 0, 0, 0, 0, 0, vx, vy, vz)
end

-- The hit of a PPC: a ball of plasma that comes apart, a ring blasted out across the line of fire
-- a swirl thrown back up the line of fire, and more rings round it. dx, dy, dz: the way the shot came
local function Burst(t, c, x, y, z, dx, dy, dz)
	local r = t.radius
	dx, dy, dz = Unit(dx, dy, dz)
	AddCoil(x, y, z, 0, 1, 0, 0, t.life, c, t.brightness, r * 0.35, r, 0, 0, 0, 0, 0)
	AddCoil(x, y, z, dx, dy, dz, 0, t.life * 0.8, c, t.brightness, r * 0.4, r * 1.9, t.width * 1.2, 1, 0, 0.1, 0)
	local angle = rand() * 6.2832
	for i = 1, 2 do
		local k = i == 1 and 1 or 0.5
		AddCoil(x, y, z, -dx, -dy, -dz, 1, t.life, c, t.brightness * k, r * 0.5, r * 1.2, t.width * k, 1.1, r * 2.0, 0.3, angle + i * 3.1416)
	end
	for i = 1, t.rings do
		local a, up = 6.2832 * (i + rand() * 0.6) / t.rings, 0.25 + 0.5 * rand()
		local flat = math.sqrt(1 - up * up)
		AddCoil(x, y, z, math.cos(a) * flat, up, math.sin(a) * flat, 1 + i, t.life, c, t.brightness * 0.8, r * 0.7, r * (1.25 + 0.2 * rand()),
			t.width, 1, 0, 0.25, rand() * 6.2832)
	end
end

-- Shows the effect called name (an entry of fx_explosion_fxs.lua) at a world position, for
-- everyone: explosions are seen outside sight and radar range too.
-- dx, dy, dz: the way the shot came, for effects with a burst table
-- key: hits that share one within 4 frames count as the same hit (a beam on its target).
function Explosions.Add(name, x, y, z, key, dx, dy, dz)
	local fx = configs[name]
	if not instances or not fx then return end
	if fx.dust then return Explosions.Dust(name, x, y, z, 1) end
	local frame = spGetGameFrame()
	if key then
		if frame - (lastHit[key] or -100) < 4 then return end
		lastHit[key] = frame
	end

	local ground = spGetGroundHeight(x, z)
	local surface = math.max(ground, 0)
	local onGround = ground >= -2 and y - surface < (fx.groundReach or AIRBURST)
	local r = fx.radius or 0
	local size = 0.92 + 0.16 * rand() -- no two quite alike
	if fx.burst then Burst(fx.burst, fx.burst.color or fx.color, x, y, z, dx or 0, dy or 1, dz or 0) end
	if fx.shockwave and GG.FXDistortion then GG.FXDistortion.AddShockwave(x, y, z, fx.shockwave, 14) end
	local sheet = fx.sheet
	if not sheet then sheet = (y - surface < AIRBURST or fx.groundReach and onGround) and (rand() < 0.5 and "ground1" or "ground2") or "air" end
	if sheet ~= "air" then y = surface end -- the ground sheets stand on the ground
	local c, sc = fx.color, fx.sparkColor or WHITE
	local life = (fx.life or 1) * (0.92 + 0.16 * rand())
	local lightLife = fx.lightLife or life * 0.4
	local e = {
		x, y, z, frame,
		r * size, life, rand(), SHEETS[sheet],
		c[1] * fx.light, c[2] * fx.light, c[3] * fx.light, fx.lightRadius,
		lightLife, math.min(fx.sparks or 0, SPARKS), fx.sparkSpeed or 0, onGround and fx.ring or 0,
		onGround and math.min(fx.clods or 0, CLODS) or 0, fx.smoke or 0.5, fx.heat or 1, fx.glow or 0,
		onGround and 1 or 0, sc[1], sc[2], sc[3],
	}
	-- longest-lived part: smoke, dust (see the shader), light, or sparks
	e.endFrame = frame + math.max(life, lightLife, (onGround and fx.ring) and 40 + life * 0.75 or 0,
		(fx.sparks or 0) > 0 and (9 + 3 * math.sqrt(math.max(r, 1))) * 1.25 or 0,
		(onGround and fx.clods) and 26 + 3.1 * math.sqrt(r) or 0) + 1
	live[#live + 1] = e
	if #live > MAX_EXPLOSIONS then table.remove(live, 1) end
	dirty = true

	if fx.arcs then Discharge(fx.arcs, c, x, y, z, frame, onGround) end

	-- later, smaller blasts around it (ammunition cooking off)
	for _, pop in ipairs(fx.pops or {}) do
		for _ = 1, pop.count do
			pending[#pending + 1] = {
				name = pop.name, frame = frame + pop.delay[1] + rand() * (pop.delay[2] - pop.delay[1]),
				x = x + (rand() - 0.5) * 2 * pop.spread, y = y + rand() * (pop.rise or pop.spread * 0.5), z = z + (rand() - 0.5) * 2 * pop.spread,
			}
		end
	end
end

-- Dust alone, blown along the ground by a landing, jets, rotors or an air cushion: the same dust that
-- runs out from an explosion. name: a config entry with a dust table; strength: 0 to 1
function Explosions.Dust(name, x, y, z, strength)
	local d = configs[name] and configs[name].dust
	if not instances or not d or #live >= MAX_EXPLOSIONS * 0.75 then return end -- explosions need the rest
	strength = math.max(0, math.min(1, strength))
	local frame = spGetGameFrame()
	local function At(range) return (range[1] + (range[2] - range[1]) * strength) * (0.9 + 0.2 * rand()) end
	local life = At(d.life)
	live[#live + 1] = {
		x, y, z, frame,
		0, (life - 40) / 0.75, rand(), 0, -- the shader makes the dust last 40 + 0.75 of this
		0, 0, 0, 1,
		0.001, 0, 0, At(d.reach),
		0, At(d.thick), -math.min(RING, At(d.puffs)), 0,
		1, 1, 1, 1,
		endFrame = frame + life + 1,
	}
	dirty = true
end

-- A hit of a beam that burns on (config entry with a beam table). Call it for every hit; the
-- burn goes out by itself when they stop. tx, ty, tz: where the beam comes from.
function Explosions.Burn(name, key, x, y, z, tx, ty, tz)
	local fx = configs[name]
	if not instances or not fx then return end
	local cfg = fx.beam
	local frame = spGetGameFrame()
	local b = beams[key]
	if not b or b.out then
		b = {
			x, y, z, frame,
			tx, ty, tz, frame + 1e6,
			0, 0, 0, rand(),
			cfg.color[1], cfg.color[2], cfg.color[3], cfg.width,
			cfg.glow, cfg.glare, cfg.brightness or 1, 0,
			hit = frame,
		}
		local c, l = cfg.color, cfg.light
		b.light = { x, y, z, frame, 0, 1, rand(), 0, c[1] * l, c[2] * l, c[3] * l, cfg.lightRadius,
			1000, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1 }
		beams[key] = b
		if cfg.start then Explosions.Add(cfg.start, x, y, z) end
		if cfg.shockwave and GG.FXDistortion then GG.FXDistortion.AddShockwave(x, y, z, cfg.shockwave, 23) end
	elseif b.hit == frame then -- it went through a unit to the ground: keep the lower hit
		if y >= b[2] then return end
		b[2] = y
	else
		local dt = frame - b.hit
		y = b[2] + (y - b[2]) * 0.5 -- eases over the edges of units and buildings
		b[9], b[10], b[11] = (x - b[1]) / dt, (y - b[2]) / dt, (z - b[3]) / dt
		b[1], b[2], b[3] = x, y, z
		b[5], b[6], b[7] = tx, ty, tz
		b.hit = frame
	end
	local e = b.light
	e[1], e[2], e[3], e[4] = b[1], b[2] + cfg.width * 2.5, b[3], frame -- just above the ground, so it rakes across it
	dirty = true
	Explosions.Add(name, x, b[2], z, key) -- fire, sparks and smoke along the cut
end

-- A light with no fire of its own: a point, or a line when ex, ey, ez reaches to its other end.
-- life: frames it takes to fade, 0 for one that is renewed every game frame.
local function LightRow(x, y, z, r, g, b, radius, life, ex, ey, ez, moving)
	return { x, y, z, spGetGameFrame(), 0, 1, 0, 0, r, g, b, radius,
		life, 0, 0, 0, ex or 0, ey or 0, ez or 0, 0, moving and 3 or 2, 1, 1, 1 }
end
Explosions.LightRow = LightRow

-- A brief light, as from a muzzle; along a line if ex, ey, ez reaches to its other end.
function Explosions.Flash(x, y, z, r, g, b, radius, life, ex, ey, ez)
	if not instances then return end
	if #flashes >= MAX_LIGHTS / 2 then table.remove(flashes, 1) end
	flashes[#flashes + 1] = LightRow(x, y, z, r, g, b, radius, life, ex, ey, ez)
	dirty = true
end

-- The lights of everything in flight: a list of rows from LightRow, good until the next call.
-- plasma: a list of rows from PlasmaRow, rounds: a list of rows from ShellRow, likewise
function Explosions.SetLights(rows, plasma, rounds)
	plasma, rounds = plasma or {}, rounds or {}
	if rows[1] or flying[1] or plasma[1] or sheaths[1] or rounds[1] or shells[1] then dirty = true end
	flying, sheaths, shells = rows, plasma, rounds
end

-- An autocannon or artillery shell drawn at x, y, z as the frame starts, that moves by vx, vy, vz a
-- frame. gravity: how much faster it falls each frame; flown: how far it has come, so that nothing
-- trails out behind the gun. cfg: an entry of shells in LuaRules/Configs/fx_light_fxs.lua
function Explosions.ShellRow(cfg, x, y, z, vx, vy, vz, gravity, flown, seed)
	local c = cfg.color
	return { x, y, z, spGetGameFrame(), vx, vy, vz, gravity,
		cfg.radius, cfg.length, cfg.smoke or 0, cfg.fine and 0.00065 or 0.0009,
		c[1], c[2], c[3], cfg.brightness or 1, flown, seed, cfg.smokiness or 0, cfg.glow or 1 }
end

-- Plasma round a shot drawn at x, y, z as the frame starts, that moves by vx, vy, vz a frame, reaching half of length ahead of it and half behind;
-- behind: less than that just after it is fired.
-- cfg: an entry of plasma in LuaRules/Configs/fx_light_fxs.lua
function Explosions.PlasmaRow(cfg, x, y, z, vx, vy, vz, behind, seed)
	local speed = math.max(math.sqrt(vx * vx + vy * vy + vz * vz), 0.01)
	local half = cfg.length * 0.5
	behind = math.min(behind, half)
	local b, a, c = behind / speed, half / speed, cfg.color
	return { x - vx * b, y - vy * b, z - vz * b, spGetGameFrame(), x + vx * a, y + vy * a, z + vz * a, 3,
		c[1], c[2], c[3], seed, cfg.radius, behind, -speed, cfg.brightness }
end

-- A round falling from orbit. Call it every game frame with where it is drawn as the frame starts
-- (its place before it moves) and how it moves.
-- cfg: an entry of falling in LuaRules/Configs/fx_light_fxs.lua
function Explosions.Falling(key, cfg, x, y, z, vx, vy, vz)
	if not instances then return end
	local frame = spGetGameFrame()
	local ground = math.max(spGetGroundHeight(x, z), 0)
	local f = falling[key]
	if not f then
		f = { start = frame, from = math.max(y - ground, 1), seed = rand() }
		falling[key] = f
	end
	if not cfg.shaft then -- just a glow on the ground that comes up as the round gets near
		local k = 1 - (y - ground) / cfg.height
		f.seen = frame
		f.light = nil
		if k > 0 then
			k = cfg.light * math.min(k, 1) ^ 2
			f.light = LightRow(x, ground + cfg.lightRadius * 0.35, z, cfg.color[1] * k, cfg.color[2] * k, cfg.color[3] * k, cfg.lightRadius, 0)
		end
		dirty = true
		return
	end
	local near = math.sqrt(1 - math.max(0, math.min(1, (y - ground) / f.from))) -- even in time, as it falls ever faster
	local c = cfg.color
	f.seen = frame
	f.row = { x, ground, z, f.start, x, y, z, near, vx, vy, vz, f.seed, c[1], c[2], c[3], 20, cfg.shaft, cfg.halo, cfg.brightness, 1 }
	-- on the ground: a wide, faint pool of light that draws together under the round
	local radius = cfg.lightRadius * (1 - 0.72 * near)
	local strength = cfg.light * (0.05 + 0.95 * near * near * near)
	f.light = LightRow(x, ground + radius * 0.3, z, c[1] * strength, c[2] * strength, c[3] * strength, radius, 0)
	dirty = true
end

local function UpdateLights(frame)
	local n, count = 0, #flashes
	for i = 1, count do
		local e = flashes[i]
		if e[4] + e[13] > frame then
			n = n + 1
			flashes[n] = e
		end
	end
	for i = n + 1, count do flashes[i] = nil end
	if n ~= count then dirty = true end
	for key, f in pairs(falling) do
		if frame - f.seen > 1 then
			falling[key] = nil
			dirty = true
		end
	end
end

local function UpdateArcs(frame)
	local n, count = 0, #arcs
	for i = 1, count do
		local a = arcs[i]
		if a[4] + a[8] > frame then
			n = n + 1
			arcs[n] = a
		end
	end
	for i = n + 1, count do arcs[i] = nil end
	if n ~= count then dirty = true end
end

local function UpdateCoils(frame)
	local n, count = 0, #coils
	for i = 1, count do
		local e = coils[i]
		if e[4] + e[8] > frame then
			n = n + 1
			coils[n] = e
		end
	end
	for i = n + 1, count do coils[i] = nil end
	if n ~= count then dirty = true end
end

local function UpdateBeams(frame)
	for key, b in pairs(beams) do
		if not b.out and frame - b.hit > 2 then
			b.out = frame
			b[8] = frame
			b.light[4], b.light[13] = frame, 26 -- now let the light die down
			dirty = true
		elseif b.out and frame - b.out > 60 then
			beams[key] = nil
			dirty = true
		end
	end
end

-- Once per game frame.
function Explosions.Update(frame)
	if not instances then return end
	UpdateBeams(frame)
	UpdateLights(frame)
	UpdateArcs(frame)
	UpdateCoils(frame)
	for i = #pending, 1, -1 do
		local p = pending[i]
		if p.frame <= frame then
			pending[i] = pending[#pending]
			pending[#pending] = nil
			Explosions.Add(p.name, p.x, p.y, p.z)
		end
	end
	local n = 0
	local count = #live
	for i = 1, count do
		local e = live[i]
		if e.endFrame > frame then
			n = n + 1
			live[n] = e
		end
	end
	for i = n + 1, count do live[i] = nil end
	if n ~= count then dirty = true end
	if frame % 300 == 0 then
		for key, last in pairs(lastHit) do
			if frame - last > 30 then lastHit[key] = nil end
		end
	end
end

--------------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------------

local function Upload()
	local data, step = instances.instanceData, instances.instanceStep
	local n = #live
	for i = 1, n do
		local e, o = live[i], (i - 1) * step
		for j = 1, step do data[o + j] = e[j] end
	end
	instances.usedElements = n
	if n > 0 then IVT.uploadAllElements(instances) end

	-- beams and falling rounds, each with a light
	local bData, bStep, bn = beamInstances.instanceData, beamInstances.instanceStep, 0
	local lData, ln = lightInstances.instanceData, 0
	local function Light(row)
		for j = 1, step do lData[ln * step + j] = row[j] end
		ln = ln + 1
	end
	for _, b in pairs(beams) do
		if bn == MAX_BEAMS then break end
		for j = 1, bStep do bData[bn * bStep + j] = b[j] end
		bn = bn + 1
		Light(b.light)
	end
	for _, f in pairs(falling) do
		if bn == MAX_BEAMS + MAX_FALLING then break end
		if f.row then
			for j = 1, bStep do bData[bn * bStep + j] = f.row[j] end
			bn = bn + 1
		end
		if f.light then Light(f.light) end
	end
	for _, rows in ipairs({ flashes, flying }) do
		for i = 1, #rows do
			if ln == MAX_LIGHTS + MAX_BEAMS + MAX_FALLING then break end
			Light(rows[i])
		end
	end
	beamInstances.usedElements = bn
	lightInstances.usedElements = ln
	if bn > 0 then IVT.uploadAllElements(beamInstances) end
	if ln > 0 then IVT.uploadAllElements(lightInstances) end

	local aData = arcInstances.instanceData
	local an = 0
	for _, rows in ipairs({ arcs, sheaths }) do
		for i = 1, #rows do
			if an == MAX_ARCS + MAX_SHEATHS then break end
			for j = 1, 16 do aData[an * 16 + j] = rows[i][j] end
			an = an + 1
		end
	end
	arcInstances.usedElements = an
	if an > 0 then IVT.uploadAllElements(arcInstances) end

	local sData = shellInstances.instanceData
	local sn = math.min(#shells, MAX_SHELLS)
	for i = 1, sn do
		for j = 1, 20 do sData[(i - 1) * 20 + j] = shells[i][j] end
	end
	shellInstances.usedElements = sn
	if sn > 0 then IVT.uploadAllElements(shellInstances) end

	local cData = coilInstances.instanceData
	for i = 1, #coils do
		for j = 1, 24 do cData[(i - 1) * 24 + j] = coils[i][j] end
	end
	coilInstances.usedElements = #coils
	if coils[1] then IVT.uploadAllElements(coilInstances) end
	dirty = false
end

local function TinyTriangle()
	gl.Vertex(0, 0, 0)
	gl.Vertex(1, 0, 0)
	gl.Vertex(0, 1, 0)
end

function Explosions.Draw()
	if not instances or not (live[1] or flashes[1] or flying[1] or arcs[1] or sheaths[1] or coils[1] or shells[1] or next(beams) or next(falling)) then return end
	if dirty then Upload() end
	local count, lights = instances.usedElements, lightInstances.usedElements

	gl.CopyToTexture(screenTex, 0, 0, vpx, vpy, vsx, vsy)
	gl.CopyToTexture(depthTex, 0, 0, vpx, vpy, vsx, vsy)

	gl.Culling(false)
	gl.DepthMask(false)
	gl.Texture(8, screenTex)
	gl.Texture(9, depthTex)
	gl.Texture(10, "$heightmap")
	gl.Texture(11, "$minimap")

	local shadows = Spring.HaveShadows()
	if shadows then gl.Texture(6, "$shadow") end

	gl.DepthTest(false)
	gl.Blending(GL.ONE, GL.ONE_MINUS_SRC_ALPHA)
	lightShader:Activate()
	lightShader:SetUniform("haveShadows", shadows and 1 or 0)
	if count > 0 then instances.VAO:DrawArrays(GL.TRIANGLES, 6, 0, count, 0) end
	if lights > 0 then lightInstances.VAO:DrawArrays(GL.TRIANGLES, 6, 0, lights, 0) end
	lightShader:Deactivate()

	gl.DepthTest(true)
	-- Some Radeon drivers draw the first thing after the light pass fully transparent: autocannon rounds in
	-- flight vanished whenever no explosion was on screen. So the first thing is a triangle nobody can see.
	gl.Color(0, 0, 0, 0)
	gl.BeginEnd(GL.TRIANGLES, TinyTriangle)
	gl.Color(1, 1, 1, 1)
	if count > 0 then
		gl.Blending(GL.ONE, GL.ONE_MINUS_SRC_ALPHA)
		for i = 1, #TEXTURES do gl.Texture(i - 1, TEXTURES[i]) end
		shader:Activate()
		shader:SetUniform("haveShadows", shadows and 1 or 0)
		instances.VAO:DrawArrays(GL.TRIANGLES, numVertices - 6, 6, count, 0)
		shader:Deactivate()
	end

	if shellInstances.usedElements > 0 then
		gl.Blending(GL.ONE, GL.ONE_MINUS_SRC_ALPHA)
		shellShader:Activate()
		shellInstances.VAO:DrawArrays(GL.TRIANGLES, (SHELL + 1) * 6, 0, shellInstances.usedElements, 0)
		shellShader:Deactivate()
	end

	local burning = beamInstances.usedElements
	if burning > 0 then
		gl.Blending(GL.ONE, GL.ONE_MINUS_SRC_COLOR)
		beamShader:Activate()
		beamInstances.VAO:DrawArrays(GL.TRIANGLES, 6 + EMBERS * 6, 6, burning, 0)
		gl.DepthTest(false) -- the glare checks for itself whether the impact is in view
		beamInstances.VAO:DrawArrays(GL.TRIANGLES, 6, 0, burning, 0)
		beamShader:Deactivate()
		gl.DepthTest(true)
	end

	if arcInstances.usedElements > 0 then
		gl.Blending(GL.ONE, GL.ONE_MINUS_SRC_COLOR)
		arcShader:Activate()
		arcInstances.VAO:DrawArrays(GL.TRIANGLES, 6, 0, arcInstances.usedElements, 0)
		arcShader:Deactivate()
	end

	if coilInstances.usedElements > 0 then
		gl.Blending(GL.ONE, GL.ONE_MINUS_SRC_COLOR)
		coilShader:Activate()
		coilInstances.VAO:DrawArrays(GL.TRIANGLES, COIL * 6, 0, coilInstances.usedElements, 0)
		coilShader:Deactivate()
	end

	for i = 0, 11 do gl.Texture(i, false) end
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
end

function Explosions.Shutdown()
	if instances then
		if instances.VAO then instances.VAO:Delete() end
		if instances.instanceVBO then instances.instanceVBO:Delete() end
		instances = nil
	end
	if lightInstances then
		if lightInstances.VAO then lightInstances.VAO:Delete() end
		if lightInstances.instanceVBO then lightInstances.instanceVBO:Delete() end
		lightInstances = nil
	end
	if beamInstances then
		if beamInstances.VAO then beamInstances.VAO:Delete() end
		if beamInstances.instanceVBO then beamInstances.instanceVBO:Delete() end
		beamInstances = nil
	end
	if arcInstances then
		if arcInstances.VAO then arcInstances.VAO:Delete() end
		if arcInstances.instanceVBO then arcInstances.instanceVBO:Delete() end
		arcInstances = nil
	end
	if coilInstances then
		if coilInstances.VAO then coilInstances.VAO:Delete() end
		if coilInstances.instanceVBO then coilInstances.instanceVBO:Delete() end
		coilInstances = nil
	end
	if coilVBO then coilVBO:Delete(); coilVBO = nil end
	if coilShader then coilShader:Finalize(); coilShader = nil end
	if shellInstances then
		if shellInstances.VAO then shellInstances.VAO:Delete() end
		if shellInstances.instanceVBO then shellInstances.instanceVBO:Delete() end
		shellInstances = nil
	end
	if shellVBO then shellVBO:Delete(); shellVBO = nil end
	if shellShader then shellShader:Finalize(); shellShader = nil end
	if arcShader then arcShader:Finalize(); arcShader = nil end
	if beamVBO then beamVBO:Delete(); beamVBO = nil end
	if beamShader then beamShader:Finalize(); beamShader = nil end
	if quadVBO then quadVBO:Delete(); quadVBO = nil end
	if lightShader then lightShader:Finalize(); lightShader = nil end
	if shader then shader:Finalize(); shader = nil end
	for i = 1, #TEXTURES do gl.DeleteTexture(TEXTURES[i]) end
	FreeScreenTextures()
	live, pending, beams, falling, flashes, flying, arcs, sheaths, coils, shells = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
end

return Explosions
