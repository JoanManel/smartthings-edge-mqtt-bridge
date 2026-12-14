-- Run with Lua 5.3+; fake cosock wire, no external dependencies.
package.path = './bridge/?.lua;' .. package.path
local next_socket, spawned = nil, {}
package.preload.cosock = function()
  return {
    socket = { tcp = function() return assert(next_socket) end, sleep = function() end },
    channel = { new = function()
      local q = {}
      return { send = function(_, x) q[#q+1] = x; return true end },
             { receive = function() return table.remove(q, 1) end }
    end },
    spawn = function(fn, name) spawned[#spawned+1] = {fn, name} end,
  }
end
package.preload.log = function() return { warn = function() end } end
local M = require 'st_bridge_mqtt'
local checks = 0
local function check(x, msg) assert(x, msg); checks = checks + 1 end
local function frame(h, body) return string.char(h, #body) .. body end
local function u16(n) return string.char(n >> 8, n & 255) end
local function pub(topic, payload, retained)
  return frame(retained and 0x31 or 0x30, u16(#topic) .. topic .. payload)
end
local ack = frame(0x20, '\0\0')
local suback = frame(0x90, '\0\1\0\0')
local function sock(input)
  local s = {input = input or '', writes = {}, closed = false}
  function s:settimeout() end
  function s:connect() return 1 end
  function s:close() self.closed = true end
  function s:send(data) self.writes[#self.writes+1] = data; return #data end
  function s:receive(n)
    if #self.input < n then return nil, 'closed', self.input end
    local out = self.input:sub(1,n); self.input = self.input:sub(n+1); return out
  end
  return s
end
local function client(callbacks)
  local opts = {host='broker.test', port=1883, client_id='test', keepalive=60,
    subscriptions=function() return {'stbc/#','homeassistant/status'} end}
  for k,v in pairs(callbacks or {}) do opts[k]=v end
  return M.new(opts)
end
local ready, delivered, seen = 0, {}, {}
local c = client({on_connect=function(m)
  ready=ready+1; check(m.connected, 'ready callback before connected')
  check(#next_socket.writes == 2, 'subscribe not sent before ready')
  check(m:publish('stb/status','online',true), 'online enqueue failed')
end,on_message=function(t,p,r) delivered[#delivered+1]={t,p,r}; seen[#seen+1]=ready end})
next_socket = sock(ack .. pub('homeassistant/status','online',true) .. suback .. pub('stbc/a','on',false))
local _,err = c:_session()
check(ready==1 and #delivered==2 and seen[1]==1, 'pre-SUBACK delivery/ready ordering')
check(delivered[1][3]==true and delivered[2][3]==false, 'retain metadata')
check(next_socket.writes[1]:byte()==0x10 and next_socket.writes[2]:byte()==0x82, 'handshake packet order')
check(not c.connected and next_socket.closed and err:find('read:'), 'EOF does not close')
local old = c.rx:receive()
local s2 = sock(); c.sock=s2; c.connected=true
check(not c:_consume(old) and #s2.writes==0, 'old generation replayed')
check(c.queued==0 and c.queued_bytes==0, 'queue accounting')
check(c:publish('stb/status','new',true), 'new session publish')
check(c:_consume(c.rx:receive()) and #s2.writes==1, 'new session writer')
local previous = next_socket
c:_drop(previous)
check(c.sock==s2 and c.connected, 'old socket dropped new session')
for _,bad in ipairs({frame(0x90,'\0\2\0\0'),frame(0x90,'\0\1\0\128'),frame(0x90,'\0\1\0'),frame(0x91,'\0\1\0\0')}) do
  c=client({on_connect=function() error('must not become ready') end})
  next_socket=sock(ack..bad)
  local ok,e=c:_session()
  check(not ok and not c.connected and next_socket.closed, 'invalid SUBACK accepted')
end
c=client({on_connect=function() error('must not become ready') end})
next_socket=sock(frame(0x20,'\0\5'))
local _,denied=c:_session(); check(denied=='CONNACK refused rc=5' and not c.connected,'bad auth handling')
c=client(); next_socket=sock(ack..suback); c.opts.on_connect=function() error('secret sentinel') end
local _,callback=c:_session(); check(callback=='on_connect callback failed' and not c.connected,'callback exception')
c=client(); local partial=sock(); c.sock=partial; c.connected=true
function partial:send(data) self.writes[#self.writes+1]=data; return math.min(#data,2) end
check(c:_write(partial,c.generation,'abcde') and #partial.writes==3 and partial.writes[2]=='cde','short positive sends')
function partial:send() return nil,'timeout',1 end
local _,failure=c:_write(partial,c.generation,'abc'); check(failure=='send: timeout' and partial.closed and not c.connected,'partial error not dropped')
c=client(); c.sock=sock(); c.connected=true
c:_ping(10); check(c.ping_at==10 and c.queued==1,'ping not enqueued')
c:_ping(30); check(c.queued==1,'duplicate ping')
c:_ping(70); check(not c.connected and c.last_error=='PINGRESP timeout','ping timeout')
c=client(); c.sock=sock(); c.connected=true
for i=1,1024 do assert(c:publish('stb/a','x',true)) end
check(c.queued==1024 and not c:publish('stb/a','x',true) and not c.connected,'queue count bound')
for i=1,1024 do assert(not c:_consume(c.rx:receive())) end
check(c.queued==0 and c.queued_bytes==0,'old queue drain')
c=client(); c.sock=sock(); c.connected=true
local big=string.rep('x',250000)
for i=1,8 do assert(c:publish('stb/a',big,true)) end
check(not c:publish('stb/a',big,true) and not c.connected,'queue byte bound')
c=client(); c.sock=sock(string.char(0x30,0x80,0x80,0x40)); c.connected=true
local h,e=c:_read_packet(c.sock,c.generation); check(not h and e=='packet too large','incoming packet cap')
c=client(); c.sock=sock(string.char(0x30,0x80,0x80,0x80,0x80)); c.connected=true
h,e=c:_read_packet(c.sock,c.generation); check(not h and e=='invalid remaining length','malformed remaining length')
c=client(); c.sock=sock(string.char(0x30,0x04)..'ab'); c.connected=true
h,e=c:_read_packet(c.sock,c.generation); check(not h and e=='closed','partial packet read')
c=client(); c:start(); c:start(); check(#spawned==3,'duplicate start')
print(string.format('OK - %d MQTT transport checks passed', checks))
