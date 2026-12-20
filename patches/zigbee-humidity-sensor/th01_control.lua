-- TH01 reporting control. Desired settings are persistent; actual settings are
-- only accepted from ReadReportingConfigurationResponse, never from an ACK.
local control = {}
local th01 = require "th01_reporting"
local clusters = require "st.zigbee.zcl.clusters"
local dt = require "st.zigbee.data_types"
local read = require "st.zigbee.zcl.global_commands.read_reporting_configuration"
local json = require "st.json"
local bridge = require "st_bridge"
local STORE, RUNTIME = "th01_reporting_desired_v1", "th01_reporting_runtime_v1"
local MAX_ATTEMPTS, TIMEOUT, READ_DELAY = 3, 120, 2
local specs = {
  {name="temperature", prefix="th01Temp", cluster=clusters.TemperatureMeasurement, scale=10},
  {name="humidity", prefix="th01Humidity", cluster=clusters.RelativeHumidity, scale=100}
}

local function val(x)
  if type(x) == "table" then return x.value end
  return x
end

local function flat(p)
  local out = {}
  for i, a in ipairs(th01.values(p)) do
    local s = specs[i]
    out[s.prefix.."Min"] = a.minimum_interval
    out[s.prefix.."Max"] = a.maximum_interval
    out[s.prefix.."Change"] = a.reportable_change / s.scale
  end
  return out
end

local function equal(a,b)
  return a and b and a.min_interval == b.min_interval and a.max_interval == b.max_interval
      and a.reportable_change == b.reportable_change
end

local function public(a)
  return {min_interval=a.minimum_interval, max_interval=a.maximum_interval,
    reportable_change=a.reportable_change / 100}
end

-- Merge only preference values that actually changed since the last snapshot.
-- MQTT cannot edit SmartThings app preferences; unrelated edits preserve MQTT values.
local function desired(device)
  local prefs = flat(device.preferences)
  local stored = device:get_field(STORE)
  local out = {}
  for k,v in pairs(prefs) do
    out[k] = stored and stored.prefs[k] == v and stored.desired[k] or v
  end
  -- If an app change conflicts with a previous MQTT bound, use the app pair.
  for _,s in ipairs(specs) do
    local lo,hi=s.prefix.."Min",s.prefix.."Max"
    if out[lo] > out[hi] then out[lo],out[hi]=prefs[lo],prefs[hi] end
  end
  return out, prefs
end

local function save(device, p, prefs)
  device:set_field(STORE, {desired=p, prefs=prefs}, {persist=true})
end

function control.configuration(device, original)
  if not th01.matches(device) then return original end
  local p,prefs=desired(device)
  save(device,p,prefs)
  return th01.configuration(device,original,p)
end

-- Validate an entire partial update before making any change. Numbers use
-- seconds / degrees Celsius / percentage points, not Zigbee raw units.
function control.validate(p, payload)
  if type(payload)~="table" then return nil,"expected JSON object" end
  local next_p={}
  for k,v in pairs(p) do next_p[k]=v end
  local count,selected=0,{}
  for name,fields in pairs(payload) do
    local s,index
    for i,candidate in ipairs(specs) do if name==candidate.name then s,index=candidate,i end end
    if not s or type(fields)~="table" then return nil,"unknown or invalid group: "..tostring(name) end
    for key,v in pairs(fields) do
      local suffix,lo,hi,scale
      if key=="min_interval" then suffix,lo,hi,scale="Min",10,300,1
      elseif key=="max_interval" then suffix,lo,hi,scale="Max",60,7200,1
      elseif key=="reportable_change" then
        suffix,lo,hi,scale="Change",1,(s.name=="temperature" and 20 or 10),(s.name=="temperature" and 10 or 1)
      else return nil,"unknown field: "..tostring(key) end
      if type(v)~="number" or v~=v or v==math.huge or v==-math.huge then return nil,"invalid number: "..key end
      local n=v*scale
      local rounded=math.floor(n+0.5)
      if math.abs(n-rounded)>1e-8 or rounded<lo or rounded>hi then return nil,"out of range or precision: "..key end
      next_p[s.prefix..suffix]=rounded
      count=count+1
      selected[index]=true
    end
  end
  if count==0 then return nil,"empty update" end
  for _,s in ipairs(specs) do
    if next_p[s.prefix.."Min"]>next_p[s.prefix.."Max"] then return nil,"min_interval exceeds max_interval" end
  end
  return next_p,nil,selected
end

local function runtime(device)
  return device:get_field(RUNTIME)
end

local function publish(device,topic,value,retain)
  local mqtt=bridge.mqtt
  if mqtt and mqtt.connected then
    mqtt:publish("stb/"..device.id.."/config/"..topic,json.encode(value),retain)
  end
end

local function state(device)
  local p=desired(device)
  local r=runtime(device)
  local out={desired={},actual={},status={},configure_status={},read_status={},attempts={}}
  if r then
    out.requested={}
    for i,s in ipairs(specs) do if r.selected[i] then out.requested[#out.requested+1]=s.name end end
    if r.current then out.active_cluster=specs[r.current].name end
  end
  for i,a in ipairs(th01.values(p)) do
    local name=specs[i].name
    out.desired[name]=public(a)
    local slot=r and r.slots[i]
    if slot then
      out.actual[name]=slot.actual
      out.status[name]=slot.status
      out.configure_status[name]=slot.configure_status
      out.read_status[name]=slot.read_status
      out.attempts[name]=slot.attempts
    else out.status[name]="unknown" end
  end
  return out
end

local function publish_state(device)
  if th01.matches(device) then publish(device,"state",state(device),true) end
end

local function result(device,status,reason)
  publish(device,"result",{status=status,reason=reason},false)
end

-- Only one cluster may have an in-flight Zigbee operation. A completed
-- cluster advances the queue, even when it timed out or returned an error.
local attempt
local function active(r)
  return r and r.current~=nil
end

local function advance(device,r)
  if runtime(device)~=r or bridge.devices[device.id]~=device then return end
  r.current=nil
  for i=1,#specs do
    if r.selected[i] and not r.slots[i].done then
      r.current=i
      attempt(device,r,i)
      return
    end
  end
  publish_state(device)
  local ok=true
  for i=1,#specs do
    if r.selected[i] and r.slots[i].status~="verified" then ok=false end
  end
  result(device,ok and "verified" or "unverified",r.mode)
end

-- Build the request from the SDK-generated attribute read envelope; this
-- preserves the actual device address, endpoint, profile and cluster.
local function read_message(device,s)
  local attr=s.cluster.attributes.MeasuredValue
  local msg=attr:read(device)
  msg.body.zcl_header.cmd=dt.ZCLCommandId(0x08)
  msg.body.zcl_body=read.ReadReportingConfiguration({
    read.ReadReportingConfigurationAttributeRecord(0x00,attr.ID)
  })
  return msg
end

local function send_read(device,r,i,token)
  local slot=r.slots[i]
  if bridge.devices[device.id]~=device or runtime(device)~=r or r.current~=i or slot.done or slot.attempts~=token or slot.phase~="configure" then return end
  slot.phase="read"
  device:send(read_message(device,specs[i]))
end

attempt=function(device,r,i)
  if bridge.devices[device.id]~=device or runtime(device)~=r or r.current~=i then return end
  local slot=r.slots[i]
  if slot.done then return end
  if slot.attempts>=MAX_ATTEMPTS then
    slot.done=true
    if slot.status=="pending" then slot.status="timeout" end
    advance(device,r)
    return
  end
  slot.attempts=slot.attempts+1
  slot.last_attempt=os.time()
  slot.status="pending"
  slot.configure_status=nil
  slot.read_status=nil
  slot.actual=nil
  local token=slot.attempts
  local a=r.attributes[i]
  local attr=specs[i].cluster.attributes.MeasuredValue
  slot.phase=r.mode=="set" and "configure" or "read"
  if r.mode=="set" then
    device:add_configured_attribute(a)
    device:send(attr:configure_reporting(device,a.minimum_interval,a.maximum_interval,a.reportable_change))
    device.thread:call_with_delay(READ_DELAY,function() send_read(device,r,i,token) end)
  else
    device:send(read_message(device,specs[i]))
  end
  device.thread:call_with_delay(TIMEOUT,function()
    if runtime(device)==r and not slot.done and slot.attempts==token then attempt(device,r,i) end
  end)
  publish_state(device)
end

local function start(device,mode,p,selected)
  local previous=runtime(device)
  local r={mode=mode,attributes=th01.values(p),slots={},selected=selected or {true,true}}
  for i=1,#specs do
    if r.selected[i] then
      r.slots[i]={status="queued",attempts=0}
    elseif previous and previous.slots[i] and previous.slots[i].done then
      -- Retain the previous observation of an untouched cluster; it is not
      -- part of this operation's result and does not trigger a write/read.
      r.slots[i]=previous.slots[i]
    else
      r.slots[i]={status="unknown",done=true}
    end
  end
  device:set_field(RUNTIME,r)
  result(device,"pending",mode)
  advance(device,r)
end

function control.info_changed(_,device,_,args)
  if not th01.matches(device) then return end
  local previous=flat(args and args.old_st_store and args.old_st_store.preferences)
  local current=flat(device.preferences)
  local selected={}
  for i,s in ipairs(specs) do
    for _,suffix in ipairs({"Min","Max","Change"}) do
      local k=s.prefix..suffix
      if previous[k]~=current[k] then selected[i]=true end
    end
  end
  if not next(selected) then return end
  -- If an app edit supersedes an in-flight operation, also finish its
  -- outstanding clusters, with the new desired values.
  local r=runtime(device)
  if active(r) then
    for i=1,#specs do
      if r.selected[i] and not r.slots[i].done then selected[i]=true end
    end
  end
  local p,prefs=desired(device)
  save(device,p,prefs)
  start(device,"set",p,selected)
end

local function on_command(topic,payload,retained)
  local id,command=topic:match("^stbc/([^/]+)/config/([^/]+)$")
  local device=id and bridge.devices[id]
  if not device or not th01.matches(device) then return end
  device.thread:queue_event(function()
    if bridge.devices[id]~=device then return end
    if retained then result(device,"rejected","retained commands are not allowed"); return end
    if command~="get" and command~="set" then return end
    if active(runtime(device)) then result(device,"busy","reporting operation in progress"); return end
    local p,prefs=desired(device)
    local selected
    if command=="set" then
      local ok,input=pcall(json.decode,payload)
      if not ok then result(device,"rejected","invalid JSON"); return end
      local validated,err,groups=control.validate(p,input)
      if not validated then result(device,"rejected",err); return end
      p=validated
      selected=groups
      save(device,p,prefs)
    end
    start(device,command,p,selected)
  end)
end

local function matching_slot(device,i,rx)
  if not th01.matches(device) then return end
  local r=runtime(device)
  local slot=r and r.slots[i]
  if not slot or r.current~=i or slot.done then return end
  if val(rx.address_header.src_endpoint)~=device:get_endpoint(specs[i].cluster.ID) then return end
  return r,slot
end

local function configure_response(i)
  return function(_,device,rx)
    local r,slot=matching_slot(device,i,rx)
    if not slot or r.mode~="set" then return end
    local body=rx.body.zcl_body
    local status=val(body.global_status)
    if status==nil then
      for _,rec in ipairs(body.attr_records or {}) do
        if val(rec.attr_id)==0 and val(rec.direction)==0 then status=val(rec.status); break end
      end
    end
    if status==nil then return end
    slot.configure_status=status
    send_read(device,r,i,slot.attempts)
    publish_state(device)
  end
end

local function read_response(i)
  return function(_,device,rx)
    local r,slot=matching_slot(device,i,rx)
    if not slot or slot.phase~="read" then return end
    for _,rec in ipairs(rx.body.zcl_body.read_reporting_records or {}) do
      if val(rec.status)~=0 and (rec.attr_id==nil or val(rec.attr_id)==0) then
        slot.status="read_error"
        slot.read_status=val(rec.status)
        slot.done=true
      elseif val(rec.status)==0 and val(rec.attr_id)==0 and val(rec.direction)==0 then
        local min,max,change=val(rec.minimum_reporting_interval),val(rec.maximum_reporting_interval),val(rec.reportable_change)
        if type(min)~="number" or type(max)~="number" or type(change)~="number" then return end
        slot.read_status=0
        slot.actual={min_interval=min,max_interval=max,reportable_change=change/100}
        slot.status=equal(slot.actual,public(r.attributes[i])) and "verified" or "mismatch"
        if r.mode=="set" and slot.configure_status and slot.configure_status~=0 then slot.status="configure_error" end
        slot.done=true
      end
      if slot.done then advance(device,r); return end
    end
  end
end

control.global_handlers={}
for i,s in ipairs(specs) do
  control.global_handlers[s.cluster.ID]={[0x07]=configure_response(i),[0x09]=read_response(i)}
end

-- All entities share the existing HA device and MQTT configuration protocol.
-- Number states represent desired settings; only the diagnostic sensors
-- expose readback and verification status. No optimistic or retained writes.
local function discover(device)
  local mqtt=bridge.mqtt
  if not mqtt or not mqtt.connected then return end
  local st="stb/"..device.id.."/config/"
  local cmd="stbc/"..device.id.."/config/"
  local topics=bridge.topics and bridge.topics[device.id]
  local dev={identifiers={"stb_"..device.id},name=device.label or device.id,
    manufacturer=device:get_manufacturer(),model=device:get_model(),via_device=bridge.bridge_id}
  local function add(domain,key,payload)
    local uid="stb_"..device.id.."_th01_"..key
    local topic="homeassistant/"..domain.."/"..uid.."/config"
    payload.unique_id=uid
    payload.device=dev
    payload.availability={{topic=bridge.status_topic},{topic="stb/"..device.id.."/availability"}}
    payload.availability_mode="all"
    mqtt:publish(topic,json.encode(payload),true)
    if topics then topics[#topics+1]=topic end
  end
  for _,s in ipairs(specs) do
    local group=s.name
    local label=group:sub(1,1):upper()..group:sub(2)
    local temp=group=="temperature"
    for _,field in ipairs({
      {key="min_interval",label="minimum reporting interval",min=10,max=300,step=1,unit="s"},
      {key="max_interval",label="maximum reporting interval",min=60,max=7200,step=1,unit="s"},
      {key="reportable_change",label="reporting threshold",min=temp and 0.1 or 1,
        max=temp and 2 or 10,step=temp and 0.1 or 1,unit=temp and "°C" or "%"}
    }) do
      add("number",group.."_"..field.key,{
        name=label.." "..field.label,entity_category="config",
        min=field.min,max=field.max,step=field.step,unit_of_measurement=field.unit,mode="box",
        state_topic=st.."state",value_template="{{ value_json.desired."..group.."."..field.key.." }}",
        command_topic=cmd.."set",
        command_template='{"'..group..'":{"'..field.key..'": {{ value | float }}}}',
        optimistic=false,retain=false,qos=1
      })
    end
    add("sensor",group.."_status",{
      name=label.." reporting status",entity_category="diagnostic",
      state_topic=st.."state",value_template="{{ value_json.status."..group.." }}",
      json_attributes_topic=st.."state",
      json_attributes_template="{{ value_json.actual."..group.." | default({}) | tojson }}"
    })
  end
  add("button","read",{
    name="Read reporting configuration",entity_category="config",
    command_topic=cmd.."get",payload_press="get",retain=false,qos=1
  })
  add("sensor","result",{
    name="Reporting operation result",entity_category="diagnostic",
    state_topic=st.."result",value_template="{{ value_json.status }}",
    json_attributes_topic=st.."result",
    json_attributes_template="{{ {'reason': value_json.reason} | tojson }}"
  })
end

function control.attach()
  bridge.subscribe("stbc/+/config/+",on_command)
  bridge.on_discovery(function(device)
    if not th01.matches(device) then return end
    discover(device)
    publish_state(device)
    local topics=bridge.topics and bridge.topics[device.id]
    if topics then topics[#topics+1]="stb/"..device.id.."/config/state" end
  end)
  bridge.on_event(function(device,_,cap)
    if not th01.matches(device) or (cap~="temperatureMeasurement" and cap~="relativeHumidityMeasurement") then return end
    local r=runtime(device)
    if not active(r) then return end
    -- A report is an opportunity to reach a sleepy sensor, but never retry
    -- more than three times per cluster or too soon after the last attempt.
    local i=r.current
    local slot=r.slots[i]
    if not slot.done and slot.attempts<MAX_ATTEMPTS and os.time()-slot.last_attempt>=30 then attempt(device,r,i) end
  end)
end

return control
