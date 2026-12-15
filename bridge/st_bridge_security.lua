-- Never export arbitrary exception text or upstream log arguments via MQTT.
local M = {}
local errors = {
  extra = "extra subscription callback failed",
  command = "capability command failed",
  publish = "state publication failed",
  hook = "device hook failed",
  availability = "availability check failed",
}
function M.bridge_error(code)
  return errors[code] or "bridge error"
end
function M.log_summary(level)
  if level == "ERROR" then return "ERROR driver error (details omitted)" end
  return "WARN driver warning (details omitted)"
end
local transport = {
  ["no MQTT broker configured"] = true,
  ["MQTT password requires username"] = true,
  ["session changed"] = true,
  ["disconnected"] = true,
  ["invalid CONNACK"] = true,
  ["invalid SUBACK"] = true,
  ["subscription refused or invalid QoS"] = true,
  ["unexpected pre-SUBACK packet"] = true,
  ["invalid pre-SUBACK PUBLISH"] = true,
  ["on_connect callback failed"] = true,
  ["unexpected MQTT packet"] = true,
  ["PINGRESP timeout"] = true,
  ["MQTT queue limit reached"] = true,
  ["MQTT queue send failed"] = true,
  ["MQTT writer exception"] = true,
  ["MQTT session exception"] = true,
  ["invalid publish topic"] = true,
  ["invalid topic length"] = true,
  ["unsupported PUBLISH flags"] = true,
  ["truncated PUBLISH"] = true,
  ["MQTT transport error"] = true,
}
for _, stage in ipairs({"connect", "send", "read", "SUBACK read"}) do
  transport[stage .. " failed"] = true
  for _, reason in ipairs({"closed", "timeout", "short read", "session changed", "packet too large",
      "invalid remaining length", "invalid byte count", "connection refused"}) do
    transport[stage .. ": " .. reason] = true
  end
end
for rc = 1, 5 do transport["CONNACK refused rc=" .. rc] = true end
function M.transport_error(value)
  if value == "" then return "" end
  if type(value) == "string" and transport[value] then return value end
  if type(value) == "string" then
    for _, stage in ipairs({"connect", "send", "read", "SUBACK read"}) do
      if value:sub(1, #stage + 2) == stage .. ": " then return stage .. " failed" end
    end
  end
  return "MQTT transport error"
end
-- Trim host/username for UI convenience, but passwords are byte-exact.
function M.clean_password(value)
  if type(value) == "string" and value ~= "" then return value end
end
return M
