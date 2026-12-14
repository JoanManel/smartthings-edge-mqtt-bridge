-- MQTT 3.1.1, QoS 0. Handshake is synchronous; one writer owns the socket
-- after SUBACK. Queue entries belong to exactly one connection generation.
local cosock = require "cosock"
local socket = cosock.socket
local log = require "log"
local security = require "st_bridge_security"
local M = {}
M.__index = M
local MAX_PACKET, MAX_QUEUE, MAX_BYTES = 262144, 1024, 2097152
local MAX_EARLY = 32
local function u16(n) return string.char((n >> 8) & 255, n & 255) end
local function str(s) assert(#s <= 65535, "MQTT string too long"); return u16(#s) .. s end
local function packet(h, body)
  local out, n = {}, #body
  repeat
    local b = n % 128; n = n // 128
    out[#out + 1] = string.char(n > 0 and (b | 128) or b)
  until n == 0
  return string.char(h) .. table.concat(out) .. body
end

function M.new(opts)
  local self = setmetatable({ opts = opts, connected = false, generation = 0,
    reconnects = 0, last_error = "", queued = 0, queued_bytes = 0 }, M)
  self.tx, self.rx = cosock.channel.new()
  return self
end

function M:_current(sock, generation)
  return self.sock == sock and self.generation == generation
end

function M:_drop(sock)
  if sock and self.sock ~= sock then return end -- old writer cannot close a new session
  local old = self.sock
  self.sock = nil
  self.connected = false
  self.generation = self.generation + 1
  self.ping_at = nil
  if old then pcall(function() old:close() end) end
end

function M:_fail(sock, err)
  err = security.transport_error(err)
  if self.sock == sock then
    self.last_error = err
    self:_drop(sock)
  end
  return nil, err
end

function M:_write(sock, generation, data)
  local pos = 1
  while pos <= #data do
    if not self:_current(sock, generation) then return nil, "session changed" end
    local count, err = sock:send(data:sub(pos))
    if not self:_current(sock, generation) then return nil, "session changed" end
    -- On timeout/partial error close the stream, never replay a partial packet.
    if type(count) ~= "number" or count <= 0 or count > #data - pos + 1 then
      return self:_fail(sock, "send: " .. tostring(err or "invalid byte count"))
    end
    pos = pos + count
  end
  return true
end

function M:_enqueue(data)
  if not self.connected then return false end
  if #data > MAX_PACKET + 5 or self.queued >= MAX_QUEUE or self.queued_bytes + #data > MAX_BYTES then
    self:_fail(self.sock, "MQTT queue limit reached") -- reconnect resynchronizes state
    return false
  end
  local item = { data = data, sock = self.sock, generation = self.generation }
  self.queued = self.queued + 1
  self.queued_bytes = self.queued_bytes + #data
  local ok, result, err = pcall(self.tx.send, self.tx, item)
  if not ok or result == false or (result == nil and err ~= nil) then
    self.queued = self.queued - 1; self.queued_bytes = self.queued_bytes - #data
    self:_fail(item.sock, "MQTT queue send failed")
    return false
  end
  return true
end

function M:_consume(item)
  self.queued = self.queued - 1
  self.queued_bytes = self.queued_bytes - #item.data
  if not self.connected or not self:_current(item.sock, item.generation) then return false end
  local ok, result = pcall(self._write, self, item.sock, item.generation, item.data)
  if not ok then self:_fail(item.sock, "MQTT writer exception"); return false end
  return result == true
end

function M:publish(topic, payload, retain)
  if not self.connected then return false end
  payload = payload or ""
  if type(topic) ~= "string" or #topic == 0 or #topic > 65535 or topic:find("[+#%z]")
      or type(payload) ~= "string" or #topic + #payload + 2 > MAX_PACKET then return false end
  return self:_enqueue(packet(0x30 | (retain and 1 or 0), str(topic) .. payload))
end

function M:_read_packet(sock, generation)
  local function read(n)
    if not self:_current(sock, generation) then return nil, "session changed" end
    local data, err = sock:receive(n)
    if not self:_current(sock, generation) then return nil, "session changed" end
    if not data or #data ~= n then return nil, err or "short read" end
    return data
  end
  local h, err = read(1)
  if not h then return nil, err end
  local mult, len, done = 1, 0, false
  for _ = 1, 4 do
    local b, e = read(1)
    if not b then return nil, e end
    b = b:byte(); len = len + (b & 127) * mult
    if len > MAX_PACKET then return nil, "packet too large" end
    if (b & 128) == 0 then done = true; break end
    mult = mult * 128
  end
  if not done then return nil, "invalid remaining length" end
  local body = ""
  if len > 0 then body, err = read(len); if not body then return nil, err end end
  return h:byte(), body
end

function M.decode_publish(header, body)
  if (header >> 4) ~= 3 or (header & 0x06) ~= 0 or (header & 0x08) ~= 0 then
    return nil, "unsupported PUBLISH flags"
  end
  if #body < 3 then return nil, "truncated PUBLISH" end
  local n = (body:byte(1) << 8) | body:byte(2)
  if n == 0 or n > #body - 2 then return nil, "invalid topic length" end
  local topic = body:sub(3, 2 + n)
  if topic:find("[+#%z]") then return nil, "invalid publish topic" end
  return topic, body:sub(3 + n), (header & 1) ~= 0
end

function M.validate_suback(header, body, id, count)
  if header ~= 0x90 or #body ~= count + 2 or body:sub(1, 2) ~= u16(id) then
    return nil, "invalid SUBACK"
  end
  for i = 3, #body do
    if body:byte(i) ~= 0 then return nil, "subscription refused or invalid QoS" end
  end
  return true
end

function M:_deliver(header, body)
  local topic, payload, retained = M.decode_publish(header, body)
  if not topic then return nil, payload end
  if self.opts.on_message then
    local ok = pcall(self.opts.on_message, topic, payload, retained)
    if not ok then log.warn("[st_bridge] MQTT message callback failed") end
  end
  return true
end

function M:_session()
  local o = {}; for k, v in pairs(self.opts) do o[k] = v end -- configuration snapshot
  if not o.host or o.host == "" then return nil, "no MQTT broker configured" end
  if o.password and not o.username then return nil, "MQTT password requires username" end
  local sock = assert(socket.tcp())
  self.sock = sock
  local generation = self.generation
  sock:settimeout(10)
  local ok, err = sock:connect(o.host, o.port)
  if not self:_current(sock, generation) then return nil, "session changed" end
  if not ok then return self:_fail(sock, "connect: " .. tostring(err)) end
  local flags, payload = 2, str(o.client_id)
  if o.will_topic then flags = flags | 0x24; payload = payload .. str(o.will_topic) .. str(o.will_payload or "") end
  if o.username then flags = flags | 0x80; payload = payload .. str(o.username) end
  if o.password then flags = flags | 0x40; payload = payload .. str(o.password) end
  ok, err = self:_write(sock, generation, packet(0x10, str("MQTT") .. string.char(4, flags) .. u16(o.keepalive) .. payload))
  if not ok then return nil, err end
  local h, b = self:_read_packet(sock, generation)
  if h ~= 0x20 or #b ~= 2 or b:byte(1) ~= 0 then return self:_fail(sock, "invalid CONNACK") end
  if b:byte(2) ~= 0 then return self:_fail(sock, "CONNACK refused rc=" .. b:byte(2)) end
  -- A clean session needs all subscriptions confirmed before publishing online.
  local topics = o.subscriptions and o.subscriptions() or {}
  local early = {}
  if #topics > 0 then
    local id = 1
    local sub = u16(id)
    for _, topic in ipairs(topics) do sub = sub .. str(topic) .. string.char(0) end
    ok, err = self:_write(sock, generation, packet(0x82, sub))
    if not ok then return nil, err end
    while true do
      h, b = self:_read_packet(sock, generation)
      if not h then return self:_fail(sock, "SUBACK read: " .. tostring(b)) end
      if h == 0x90 then
        ok, err = M.validate_suback(h, b, id, #topics)
        if not ok then return self:_fail(sock, err) end
        break
      end
      -- MQTT allows PUBLISH before SUBACK. Bound the buffer; deliver only after ready.
      if (h >> 4) ~= 3 or #early >= MAX_EARLY or #b > 16384 then return self:_fail(sock, "unexpected pre-SUBACK packet") end
      if not M.decode_publish(h, b) then return self:_fail(sock, "invalid pre-SUBACK PUBLISH") end
      early[#early + 1] = { h, b }
    end
  end
  if not self:_current(sock, generation) then return nil, "session changed" end
  self.connected, self.session_ok, self.last_error = true, true, ""
  sock:settimeout(o.keepalive * 2)
  if o.on_connect and not pcall(o.on_connect, self) then return self:_fail(sock, "on_connect callback failed") end
  for _, p in ipairs(early) do
    if not self:_current(sock, generation) then return nil, "session changed" end
    self:_deliver(p[1], p[2])
  end
  while self.connected and self:_current(sock, generation) do
    h, b = self:_read_packet(sock, generation)
    if not h then return self:_fail(sock, "read: " .. tostring(b)) end
    if (h >> 4) == 3 then
      ok, err = self:_deliver(h, b); if not ok then return self:_fail(sock, err) end
    elseif h == 0xD0 and #b == 0 then
      self.ping_at = nil
    else return self:_fail(sock, "unexpected MQTT packet") end
  end
  return nil, "disconnected"
end

function M:_ping(now)
  if not self.connected then return end
  if self.ping_at then
    if now - self.ping_at >= self.opts.keepalive then self:_fail(self.sock, "PINGRESP timeout") end
    return
  end
  self.ping_at = now
  self:_enqueue(string.char(0xC0, 0))
end

function M:start()
  if self.started then return end
  self.started = true
  cosock.spawn(function()
    while true do local item = self.rx:receive(); if item then self:_consume(item) end end
  end, "st_bridge mqtt writer")
  cosock.spawn(function()
    while true do socket.sleep(self.opts.keepalive // 2); self:_ping(os.time()) end
  end, "st_bridge mqtt ping")
  cosock.spawn(function()
    local backoff = 5
    while true do
      local ok, _, err = pcall(self._session, self)
      if not ok then err = "MQTT session exception" end -- do not leak credentials in exceptions
      self:_drop()
      self.last_error = security.transport_error(err or "disconnected")
      if self.session_ok then backoff = 5; self.session_ok = false end
      log.warn("[st_bridge] MQTT session ended: " .. self.last_error .. ", retry in " .. backoff .. "s")
      socket.sleep(backoff)
      self.reconnects = self.reconnects + 1
      backoff = math.min(backoff * 2, 60)
    end
  end, "st_bridge mqtt session")
end
return M
