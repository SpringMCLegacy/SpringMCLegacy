-- Shared script for baseclass "building" (BaseClasses/Units/Buildings.lua).
-- LuaRules/Gadgets/ai_botBuddy.lua calls SetLevel, SetUpgradeProgress, SetWorking and SetPatient.

local upgrades = {piece("upgrade_1"), piece("upgrade_2")} -- shown once that upgrade is installed
local drill, dish, crane = piece("drill"), piece("dish"), piece("crane")

local DRILL_SPEED = math.rad(260)
local DISH_SPEED = math.rad(14)
local CRANE_SPEED = math.rad(110)
local UPGRADE_DEPTH = {}

local working = false

-- level 1 = no upgrades, 2 = first, 3 = both
function SetLevel(level)
	for i = 1, #upgrades do
		if level > i then
			Move(upgrades[i], y_axis, 0)
			Show(upgrades[i])
		else
			Hide(upgrades[i])
		end
	end
end

-- upgrade number 1 or 2 rises out of the building while it is being fitted (progress 0 to 1)
function SetUpgradeProgress(number, progress)
	local upgrade = upgrades[number]
	if not upgrade then return end
	if not UPGRADE_DEPTH[number] then
		UPGRADE_DEPTH[number] = math.min(Spring.GetUnitHeight(unitID) * 0.5, 20)
		Move(upgrade, y_axis, -UPGRADE_DEPTH[number])
		Show(upgrade)
	end
	Move(upgrade, y_axis, -UPGRADE_DEPTH[number] * (1 - progress), 12)
end

-- repair yard: the crane's boom (it points to the back of the model) follows the unit being repaired
local patient
local craneBusy = false

local function CraneFollow()
	craneBusy = true
	while patient do
		local px, _, pz = Spring.GetUnitPosition(patient)
		if not px then break end
		local cx, _, cz = Spring.GetUnitPiecePosDir(unitID, crane)
		local heading = math.atan2(px - cx, pz - cz) + math.pi - GG.Vector.HeadingToRadians(Spring.GetUnitHeading(unitID))
		Turn(crane, y_axis, heading + math.rad(math.random(-5, 5)), CRANE_SPEED)
		WaitForTurn(crane, y_axis)
		Sleep(math.random(300, 900)) -- a small move now and then, it is working after all
	end
	patient, craneBusy = nil, false
end

function SetPatient(newPatient)
	patient = newPatient
	if patient and crane and not craneBusy then StartThread(CraneFollow) end
end

function SetWorking(on)
	if on == working then return end
	working = on
	if drill then
		if on then
			Spin(drill, y_axis, DRILL_SPEED, DRILL_SPEED / 60)
		else
			StopSpin(drill, y_axis, DRILL_SPEED / 60)
		end
	end
	if dish then
		if on then
			Spin(dish, y_axis, DISH_SPEED, DISH_SPEED / 60)
		else
			StopSpin(dish, y_axis, DISH_SPEED / 60)
		end
	end
end

function script.Create()
	SetLevel(1)
end

function script.Killed(recentDamage, maxHealth)
end
