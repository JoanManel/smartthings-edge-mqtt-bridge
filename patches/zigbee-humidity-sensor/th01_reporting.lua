local th01 = {}
local clusters = require "st.zigbee.zcl.clusters"
local temperature = clusters.TemperatureMeasurement
local humidity = clusters.RelativeHumidity

function th01.matches(device)
  return device:get_manufacturer() == "eWeLink" and device:get_model() == "TH01"
end

local function integer(p, key, default, low, high)
  local n = tonumber(p[key])
  if not n or n ~= math.floor(n) or n < low or n > high then return default end
  return n
end

function th01.values(p)
  p = p or {}
  local tmin = integer(p, "th01TempMin", 10, 10, 300)
  local tmax = integer(p, "th01TempMax", 7200, 60, 7200)
  local hmin = integer(p, "th01HumidityMin", 10, 10, 300)
  local hmax = integer(p, "th01HumidityMax", 7200, 60, 7200)
  if tmin > tmax then tmin, tmax = 10, 7200 end
  if hmin > hmax then hmin, hmax = 10, 7200 end
  return {
    {cluster = temperature.ID, attribute = temperature.attributes.MeasuredValue.ID,
     data_type = temperature.attributes.MeasuredValue.base_type,
     minimum_interval = tmin, maximum_interval = tmax,
     reportable_change = 10 * integer(p, "th01TempChange", 5, 1, 20)},
    {cluster = humidity.ID, attribute = humidity.attributes.MeasuredValue.ID,
     data_type = humidity.attributes.MeasuredValue.base_type,
     minimum_interval = hmin, maximum_interval = hmax,
     reportable_change = 100 * integer(p, "th01HumidityChange", 3, 1, 10)}
  }
end

function th01.configuration(device, original, preferences)
  if not th01.matches(device) then return original end
  local result, seen = {}, {}
  local custom = th01.values(preferences or device.preferences)
  for _, attr in ipairs(original or {}) do
    local replacement = attr
    for i, candidate in ipairs(custom) do
      if attr.cluster == candidate.cluster and attr.attribute == candidate.attribute then
        replacement = candidate
        seen[i] = true
      end
    end
    result[#result + 1] = replacement
  end
  for i, candidate in ipairs(custom) do
    if not seen[i] then result[#result + 1] = candidate end
  end
  return result
end

function th01.migrate(device)
  if th01.matches(device) and (device.preferences or {}).th01TempMin == nil then
    device:try_update_metadata({profile = "humidity-temp-battery-th01"})
  end
end

return th01
