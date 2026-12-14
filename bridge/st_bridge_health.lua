-- Pure helpers for conservative availability and discovery reconciliation.
local M = {}

function M.is_physical(device)
  local n = device.network_type
  return n == "DEVICE_ZIGBEE" or n == "DEVICE_ZWAVE" or n == "DEVICE_EDGE_CHILD"
end

-- Only mains switch-like devices with an advertised main refresh are probed.
function M.tracked(device)
  local n = device.network_type
  if n ~= "DEVICE_ZIGBEE" and n ~= "DEVICE_ZWAVE" then return false end
  local switch, refresh = false, false
  for id, comp in pairs(device.profile.components) do
    for _, cap in pairs(comp.capabilities) do
      if cap.id == "battery" then return false end
      if cap.id == "switch" then switch = true end
      if id == "main" and cap.id == "refresh" then refresh = true end
    end
  end
  return switch and refresh
end

-- No event since driver start means unverified, not online. Probing continues
-- after timeout, but never more often than probe_s. Cache replay is not a sighting.
function M.evaluate(now, last_seen, last_probe, probe_s, offline_s)
  local age = last_seen and math.max(0, now - last_seen) or nil
  local offline = age == nil or age >= offline_s
  local due = age == nil or age >= probe_s
  local interval = last_probe == nil or now < last_probe or now - last_probe >= probe_s
  return offline, due and interval
end

function M.timestamp(epoch)
  return os.date("!%Y-%m-%dT%H:%M:%SZ", epoch)
end

-- Retain obsolete discovery topics while the device is still assigned to this
-- driver. QoS 0 has no acknowledgement; replay tombstones on later rediscovery.
-- Never delete a topic which is in the new profile.
function M.reconcile(previous, current, obsolete)
  local active, stale = {}, {}
  for _, topic in ipairs(current or {}) do active[topic] = true end
  for _, topic in ipairs(previous or {}) do
    if not active[topic] then stale[topic] = true end
  end
  for topic in pairs(obsolete or {}) do
    if not active[topic] then stale[topic] = true end
  end
  return stale
end

return M
