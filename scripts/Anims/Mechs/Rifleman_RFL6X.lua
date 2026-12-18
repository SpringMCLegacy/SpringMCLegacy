-- Rifleman_RFL6X: walk, turn and jump animation.
-- Every mech uses the shared procedural gait in scripts/Anims/MechGait.lua. It reads this model's legs
-- when the unit is created (forward-bending knees) and steps so that planted feet stay put at any speed.
-- Note: Mech.lua picks the anim file by chassis name only, so no unit loads this file at present.
-- Tuning settings are listed below, all commented out so the defaults apply.
GAIT = {
	-- Uncomment a line and change its value to tune this chassis (all its variants share this file).
	-- "auto" values are worked out per unit from its tonnage and leg shape when it is created.
	-- R = leg reach (thigh + shin), H = hip height, both measured from the model.

	-- Step rate and stride
	-- cadence      = 0.65,  -- preferred step cycles per second (auto: 0.75 at 20t .. 0.55 at 100t)
	-- cadenceScale = 1,     -- multiplies cadence: < 1 slower, heavier-looking steps
	-- walkCadence  = 1.6,   -- fastest walking cadence (x cadence) before the mech starts to bound
	-- duty         = 0.52,  -- share of a step cycle each foot is planted when walking
	-- runDuty      = 0.16,  -- the same at a flat-out run; under 0.5 both feet leave the ground
	-- stepMin      = 0.3,   -- shortest step, x R (slow walking)
	-- stepMax      = 0.9,   -- longest walking step, x R (auto: from bob and the leg shape)
	-- stepScale    = 1,     -- multiplies the step length the speed asks for

	-- Body
	-- stand        = 0.7,   -- leg straightness while walking: 0 = model's rest pose, 1 = straight
	--                       -- (auto: 0.7 normal knees, 0 bird legs)
	-- bob          = 0.12,  -- hip drop from mid-step to footfall, x H; bigger also allows longer steps
	--                       -- (auto: 0.11 at 20t .. 0.14 at 100t)
	-- bobScale     = 1,     -- multiplies bob
	-- runBob       = 2.4,   -- running step length, as a multiple of bob's drop
	-- sweep        = 40,    -- degrees a leg may swing forward/back of straight down (x1.25 running)
	--                       -- (auto: 40 normal knees, 30 bird legs)
	-- flat         = 0,     -- 0..1 how level the hip stays through a step; higher bends the knees more
	--                       -- (auto: 0 normal knees, 0.75 bird legs)
	-- pushBack     = 0.15,  -- at a run, how much further behind the hip the foot pushes off, x R
	-- toeOff       = 0.12,  -- at a run, how high the heel lifts on push-off, x R
	-- hop          = 0.07,  -- how high the body floats between running strides, x H
	-- roll         = 2,     -- degrees the torso sways over the planted leg (auto: 1.5 .. 3)
	-- rollSign     = 1,     -- set to -1 if the torso sways away from the planted leg
	-- lean         = 1,     -- degrees of forward lean at full speed (auto: 1.5 .. 0.75)

	-- Feet
	-- lift         = 0.17,  -- swing foot height, x H (auto: 0.2 at 20t .. 0.15 at 100t)
	-- runLift      = 1.4,   -- lift multiplier at full run
	-- turnLift     = 0.6,   -- lift multiplier when stepping round on the spot
	-- footRoll     = 16,    -- degrees of heel-to-toe roll during a step
	-- toeCurl      = 12,    -- degrees the front toes curl while the foot is in the air
	-- stompSound   = "stomp",      -- sound at each footfall (false for none)
	-- stompCEG     = "stomp_dust", -- effect at each footfall (false for none)

	-- Turning
	-- twistMax     = 40,    -- degrees a planted leg may twist while the mech turns
	-- abduct       = true,  -- splay a planted leg sideways to keep its foot put while turning

	-- Terrain
	-- terrain      = true,  -- feet follow uneven ground
	-- terrainMax   = 0.3,   -- largest ground difference a foot adapts to, x H
	-- terrainLag   = 0.4,   -- seconds the hip takes to settle to a new ground level

	-- Jumping
	-- jumpCrouch   = 0.28,  -- crouch before take-off, x H
	-- landCrouch   = 0.25,  -- crouch on landing, x H (auto: 0.18 at 20t .. 0.32 at 100t)
}

include "anims/mechgait.lua"
