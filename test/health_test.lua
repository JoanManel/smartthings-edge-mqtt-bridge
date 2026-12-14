-- Pure Lua unit tests; no hub, broker or external dependency.
package.path = './bridge/?.lua;' .. package.path
local h = require 'st_bridge_health'
local n = 0
local function check(x, msg) assert(x, msg); n = n + 1 end
local function device(net, caps, extra)
  local d = {network_type = net, profile = {components = {main = {capabilities = {}}}}}
  for _, c in ipairs(caps) do table.insert(d.profile.components.main.capabilities, {id=c}) end
  if extra then d.profile.components.extra = {capabilities = {{id=extra}}} end
  return d
end
check(h.tracked(device('DEVICE_ZIGBEE', {'switch','refresh'})), 'mains Zigbee')
check(h.tracked(device('DEVICE_ZWAVE', {'switch','refresh'})), 'mains Z-Wave')
check(not h.tracked(device('DEVICE_ZIGBEE', {'switch'})), 'no refresh')
check(not h.tracked(device('DEVICE_ZIGBEE', {'switch','refresh','battery'})), 'battery main')
check(not h.tracked(device('DEVICE_ZIGBEE', {'switch','refresh'},'battery')), 'battery secondary')
check(not h.tracked(device('DEVICE_ZIGBEE', {'motionSensor','refresh'})), 'motion')
check(not h.tracked(device('DEVICE_LAN', {'switch','refresh'})), 'LAN')
check(not h.tracked(device('DEVICE_EDGE_CHILD', {'switch','refresh'})), 'child follows parent')
check(h.is_physical(device('DEVICE_EDGE_CHILD', {})), 'child diagnostic')
check(h.is_physical(device('DEVICE_ZIGBEE', {})), 'Zigbee diagnostic')
check(h.is_physical(device('DEVICE_ZWAVE', {})), 'Z-Wave diagnostic')
check(not h.is_physical(device('DEVICE_LAN', {})), 'LAN no physical diagnostic')
local function ev(now, seen, probe, off, due)
  local o,p=h.evaluate(now,seen,probe,600,1200)
  check(o==off and p==due, 'wrong availability at '..now)
end
ev(1000,nil,nil,true,true)
ev(1001,nil,1000,true,false)
ev(1600,nil,1000,true,true)
ev(1599,1000,nil,false,false)
ev(1600,1000,nil,false,true)
ev(2199,1000,1600,false,false)
ev(2200,1000,1600,true,true)
ev(2800,1000,2200,true,true)
ev(2801,2801,2800,false,false)
ev(900,1000,1000,false,false)
ev(900,nil,1000,true,true)
check(h.timestamp(0)=='1970-01-01T00:00:00Z','timestamp UTC')
local stale=h.reconcile({'a','b'},{'b','c'}, {old=true,c=true})
check(stale.a and stale.old and not stale.b and not stale.c,'profile delta')
stale=h.reconcile({'b','c'},{'a','c'},stale)
check(stale.b and stale.old and not stale.a and not stale.c,'reintroduced topic')
stale=h.reconcile({'a','c'},{},stale)
check(stale.a and stale.b and stale.c and stale.old,'empty profile')
check(next(h.reconcile(nil,{'a'},nil))==nil,'new device')
print(string.format('OK - %d health checks passed', n))
