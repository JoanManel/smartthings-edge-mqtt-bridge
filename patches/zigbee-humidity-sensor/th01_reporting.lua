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

function th01.configuration(device, original)
  if not th01.matches(device) then return original end
  local result = {}
  local custom = th01.values(device.preferences)
  for _, attr in ipairs(original or {}) do
    local replacement = attr
    for _, candidate in ipairs(custom) do
      if attr.cluster == candidate.cluster and attr.attribute == candidate.attribute then
        replacement = candidate
      end
    end
    result[#result + 1] = replacement
  end
  return result
end

function th01.migrate(device)
  if th01.matches(device) and (device.preferences or {}).th01TempMin == nil then
    device:try_update_metadata({profile = "humidity-temp-battery-th01"})
  end
end

function th01.info_changed(driver, device, event, args)
  if not th01.matches(device) then return end
  local previous = th01.values(args and args.old_st_store and args.old_st_store.preferences)
  local current = th01.values(device.preferences)
  local attributes = {temperature.attributes.MeasuredValue, humidity.attributes.MeasuredValue}
  for i, attr in ipairs(current) do
    local old = previous[i]
    if attr.minimum_interval ~= old.minimum_interval or attr.maximum_interval ~= old.maximum_interval
        or attr.reportable_change ~= old.reportable_change then
      device:add_configured_attribute(attr)
      device:send(attributes[i]:configure_reporting(device, attr.minimum_interval,
        attr.maximum_interval, attr.reportable_change))
    end
  end
end

return th01
