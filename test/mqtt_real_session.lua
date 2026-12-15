-- Real TCP integration: LuaSocket provides the socket API; cosock scheduling
-- and SmartThings hardware are NOT emulated here. Drive the same MQTT session
-- and queue consumer synchronously, with a real isolated Mosquitto server.
package.path = './bridge/?.lua;' .. package.path
package.preload.cosock = function()
  return {
    socket = require 'socket',
    channel = {new = function()
      local q = {}
      return {send = function(_, x) q[#q+1] = x; return true end},
             {receive = function() return table.remove(q, 1) end}
    end},
  }
end
package.preload.log = function() return {warn = function() end} end
local M = require 'st_bridge_mqtt'
local port = assert(tonumber(arg[1]))
local own = assert(arg[2])
local seen, retained_seen, ready, callback_error = 0, false, false, nil
local command = 'stbc/' .. own .. '/main/switch/cmd'
local status = 'stb/_bridge/zigbee-switch-mqtt/status'
local c
local function flush()
  while c.queued > 0 do assert(c:_consume(c.rx:receive()), 'publish failed') end
end
c = M.new({
  host = '127.0.0.1', port = port, client_id = 'ci-lua-bridge',
  username = 'bridge_light', password = 'ci-light-password', keepalive = 5,
  will_topic = status, will_payload = 'offline',
  subscriptions = function() return {'stbc/#', 'homeassistant/status'} end,
  on_connect = function()
    assert(c.connected)
    ready = true
    assert(c:publish(status, 'online', true))
    flush()
  end,
  on_message = function(t, p, retained)
    -- The transport contains callback exceptions, so record explicit failures.
    if t ~= command then callback_error = 'unauthorized or unexpected topic'; c:_drop(); return end
    if retained then
      if p ~= 'old' then callback_error = 'unexpected retained message'; c:_drop(); return end
      retained_seen = true
      return
    end
    if p ~= 'on' then callback_error = 'unexpected live payload'; c:_drop(); return end
    seen = seen + 1
    assert(c:publish('stb/' .. own .. '/main/switch/switch', 'on', true))
    flush()
    c:_drop()
  end,
})
c:_session()
assert(ready and retained_seen and seen == 1 and not callback_error,
  callback_error or 'missing readiness, retained flag or live command')
print('OK - Lua MQTT session against Mosquitto')
