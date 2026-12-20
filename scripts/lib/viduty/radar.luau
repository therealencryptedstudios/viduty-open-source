--!strict
-- Patrol-car radar readings shown in the traffic prompt and plate check.
local Radar = {}

function Radar.format(metres_per_second: number?, metric: boolean): string?
	if metres_per_second == nil or metres_per_second < 0
		or metres_per_second ~= metres_per_second or metres_per_second == math.huge then
		return nil
	end
	local multiplier = if metric then 3.6 else 2.236936292
	local unit = if metric then "km/h" else "mph"
	return string.format("%d %s", math.round(metres_per_second * multiplier), unit)
end

function Radar.citation(speedMps: number?, limitMps: number?, metric: boolean): any
	local speed = Radar.format(speedMps, metric)
	local limit = Radar.format(limitMps, metric)
	if speed == nil or limit == nil or (limitMps :: number) < 2 or (limitMps :: number) > 45 then
		return nil
	end
	local overMph = math.floor(((speedMps :: number) - (limitMps :: number)) * 2.236936292 + 0.001)
	if overMph < 1 then return nil end
	local amount = if overMph < 10 then 75 elseif overMph < 15 then 150 elseif overMph < 20 then 225
		elseif overMph < 30 then 300 else 450
	return { amount = amount, evidence = speed .. " in a " .. limit .. " zone" }
end

return Radar
