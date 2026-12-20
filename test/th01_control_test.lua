-- Isolated protocol and state-machine regression tests.
package.path = "patches/zigbee-humidity-sensor/?.lua;"..package.path
local function cluster(id)
  return {ID=id,attributes={MeasuredValue={ID=0,base_type="mock",
    read=function() return {address_header={cluster=id},body={zcl_header={},zcl_body={}}} end,
    configure_reporting=function(_,_,min,max,change)
      return {cluster=id,min=min,max=max,change=change}
    end}}}
end
package.loaded["st.zigbee.zcl.clusters"]={TemperatureMeasurement=cluster(1026),RelativeHumidity=cluster(1029)}
package.loaded["st.zigbee.data_types"]={ZCLCommandId=function(v) return {value=v} end}
package.loaded["st.zigbee.zcl.global_commands.read_reporting_configuration"]={
  ReadReportingConfigurationAttributeRecord=function(dir,id) return {direction=dir,attr_id=id} end,
  ReadReportingConfiguration=function(records) return {records=records} end
}
local payloads={}
package.loaded["st.json"]={
  encode=function(v) return v end,
  decode=function(s) if s=="bad" then error("bad JSON") end return payloads[s] end
}
local pub,subs,discovery,events={},{}
local bridge={devices={},topics={dev={}},bridge_id="stb_bridge_test",status_topic="stb/_bridge/test/status",
  mqtt={connected=true,publish=function(_,t,p,r) pub[#pub+1]={t=t,p=p,r=r} end}}
function bridge.subscribe(f,fn) subs[f]=fn end
function bridge.on_discovery(fn) discovery=fn end
function bridge.on_event(fn) events=fn end
package.loaded["st_bridge"]=bridge
local m=require "th01_control"
local d={id="dev",preferences={th01TempMin=10,th01TempMax=300,th01TempChange=1},
  model="TH01",fields={},persistent={},sent={},configured={},timers={}}
function d:get_manufacturer() return "eWeLink" end
function d:get_model() return self.model end
function d:get_endpoint() return 1 end
function d:get_field(k) return self.fields[k] end
function d:set_field(k,v,opts) self.fields[k]=v; if opts and opts.persist then self.persistent[k]=v end end
function d:send(msg) self.sent[#self.sent+1]=msg end
function d:add_configured_attribute(attr) self.configured[#self.configured+1]=attr end
d.thread={
  queue_event=function(_,fn) fn() end,
  call_with_delay=function(_,delay,fn) d.timers[#d.timers+1]={delay=delay,fn=fn} end
}
bridge.devices.dev=d
m.attach()
local cmd=subs["stbc/+/config/+"]
assert(cmd and discovery and events)
local function state()
  for i=#pub,1,-1 do if pub[i].t=="stb/dev/config/state" then assert(pub[i].r); return pub[i].p end end
end
local function result()
  for i=#pub,1,-1 do if pub[i].t=="stb/dev/config/result" then assert(not pub[i].r); return pub[i].p end end
end
local function response(cluster,cmd,body,endpoint)
  m.global_handlers[cluster][cmd](nil,d,{address_header={src_endpoint={value=endpoint or 1}},body={zcl_body=body}})
end
local function read_reply(cluster,min,max,change)
  response(cluster,9,{read_reporting_records={{status={value=0},direction={value=0},attr_id={value=0},
    minimum_reporting_interval={value=min},maximum_reporting_interval={value=max},reportable_change={value=change}}}})
end
local function drain(delay)
  local timers=d.timers; d.timers={}
  for _,t in ipairs(timers) do if t.delay==delay then t.fn() else d.timers[#d.timers+1]=t end end
end
local battery={cluster=1,attribute=33}
local config=m.configuration(d,{battery})
assert(#config==3 and config[1]==battery and config[2].reportable_change==10)
discovery(d)
assert(state().desired.temperature.reportable_change==0.1 and state().status.temperature=="unknown")
-- HA discovery uses the same device, desired state, and existing get/set topics.
local entities={}
local n=0
for _,msg in ipairs(pub) do
  if msg.t:match("^homeassistant/") then
    local p=msg.p
    assert(msg.r and p.device.identifiers[1]=="stb_dev" and p.device.via_device==bridge.bridge_id)
    assert(p.availability_mode=="all" and p.availability[1].topic==bridge.status_topic
      and p.availability[2].topic=="stb/dev/availability")
    assert(msg.t:match("/"..p.unique_id.."/config$") and not entities[p.unique_id])
    entities[p.unique_id]=p
    n=n+1
  end
end
assert(n==10 and #bridge.topics.dev==11 and #d.sent==0)
local tracked={}
for _,topic in ipairs(bridge.topics.dev) do tracked[topic]=true end
for _,msg in ipairs(pub) do assert(tracked[msg.t]) end
local function entity(key) return assert(entities["stb_dev_th01_"..key]) end
local codec=require "dkjson"
for _,group in ipairs({"temperature","humidity"}) do
  for _,key in ipairs({"min_interval","max_interval","reportable_change"}) do
    local p=entity(group.."_"..key)
    local lo,hi,step=10,300,1
    if key=="max_interval" then lo,hi=60,7200
    elseif key=="reportable_change" then
      lo,hi,step=group=="temperature" and 0.1 or 1,group=="temperature" and 2 or 10,group=="temperature" and 0.1 or 1
    end
    assert(p.min==lo and p.max==hi and p.step==step and p.entity_category=="config")
    assert(p.state_topic=="stb/dev/config/state" and p.value_template=="{{ value_json.desired."..group.."."..key.." }}")
    assert(p.command_topic=="stbc/dev/config/set" and p.retain==false and p.optimistic==false)
    local rendered=p.command_template:gsub("{{ value | float }}",tostring(lo))
    local input=assert(codec.decode(rendered))
    assert(input[group][key]==lo and next(input,group)==nil and next(input[group],key)==nil)
    local valid,err,selected=m.validate({th01TempMin=10,th01TempMax=300,th01TempChange=1,
      th01HumidityMin=10,th01HumidityMax=7200,th01HumidityChange=3},input)
    assert(valid,err)
    assert(selected[group=="temperature" and 1 or 2] and not selected[group=="temperature" and 2 or 1])
  end
  local p=entity(group.."_status")
  assert(p.entity_category=="diagnostic" and p.value_template=="{{ value_json.status."..group.." }}")
  assert(p.json_attributes_topic=="stb/dev/config/state"
    and p.json_attributes_template=="{{ value_json.actual."..group.." | default({}) | tojson }}")
end
assert(entity("read").command_topic=="stbc/dev/config/get" and entity("read").retain==false)
assert(entity("result").state_topic=="stb/dev/config/result")
-- Re-discovery after a broker reconnect only republishes configs and state.
bridge.topics.dev={}
local before=#pub
discovery(d)
assert(#pub==before+11 and #bridge.topics.dev==11 and #d.sent==0)
cmd("stbc/dev/config/get","")
assert(#d.sent==1 and #d.configured==0)
assert(state().active_cluster=="temperature" and state().status.humidity=="queued")
assert(d.sent[1].body.zcl_header.cmd.value==8 and d.sent[1].body.zcl_body.records[1].attr_id==0)
events(d,"main","temperatureMeasurement") -- cannot trigger the queued cluster
assert(#d.sent==1)
read_reply(1029,10,7200,300) -- unsolicited response for queued cluster ignored
assert(state().status.humidity=="queued" and #d.sent==1)
response(1026,9,{read_reporting_records={{status=0,direction=0,attr_id=0,
  minimum_reporting_interval=10,maximum_reporting_interval=300,reportable_change=10}}},2)
assert(state().status.temperature=="pending") -- wrong endpoint
read_reply(1026,10,300,50)
assert(#d.sent==2 and d.sent[2].address_header.cluster==1029)
assert(state().active_cluster=="humidity")
read_reply(1029,10,7200,300)
assert(state().status.temperature=="mismatch" and state().actual.temperature.reportable_change==0.5)
assert(result().status=="unverified")
payloads.invalid={temperature={min_interval=300,max_interval=60}}
cmd("stbc/dev/config/set","invalid")
assert(result().status=="rejected" and #d.sent==2)
payloads.good={temperature={reportable_change=0.2,max_interval=600}}
cmd("stbc/dev/config/set","good",true)
assert(result().status=="rejected" and #d.sent==2)
cmd("stbc/dev/config/set","good")
assert(#d.sent==3 and d.sent[3].change==20 and d.sent[3].max==600)
assert(#state().requested==1 and state().requested[1]=="temperature")
assert(state().status.humidity=="verified" and state().actual.humidity.reportable_change==3)
cmd("stbc/dev/config/get","")
assert(result().status=="busy" and #d.sent==3)
response(1026,7,{global_status={value=0}})
assert(#d.sent==4 and state().configure_status.temperature==0 and state().status.temperature=="pending")
response(1029,7,{attr_records={{status={value=134},attr_id={value=0},direction={value=0}}}})
assert(state().configure_status.humidity==nil and #d.sent==4)
read_reply(1026,10,600,20)
assert(result().status=="verified" and state().actual.temperature.reportable_change==0.2)
assert(state().status.humidity=="verified" and #d.configured==1)
drain(2); drain(120)
assert(#d.sent==4) -- no pending timer should send anything
-- Both groups explicitly requested, even with unchanged values: serial writes.
payloads.both={temperature={reportable_change=0.2},humidity={reportable_change=3}}
cmd("stbc/dev/config/set","both")
assert(#d.sent==5 and state().status.humidity=="queued")
response(1026,7,{global_status={value=0}})
assert(#d.sent==6)
read_reply(1026,10,600,20)
assert(#d.sent==7 and d.sent[7].cluster==1029)
response(1029,7,{attr_records={{status={value=134},attr_id={value=0},direction={value=0}}}})
assert(#d.sent==8 and state().configure_status.humidity==134)
read_reply(1029,10,7200,300)
assert(result().status=="unverified" and state().status.humidity=="configure_error")
drain(2); drain(120)
assert(#d.sent==8)
-- A failed first read must advance to the next cluster, not stall the queue.
cmd("stbc/dev/config/get","")
assert(#d.sent==9 and state().status.humidity=="queued")
drain(120); drain(120); drain(120)
assert(state().status.temperature=="timeout" and state().attempts.temperature==3)
assert(state().active_cluster=="humidity" and #d.sent==12)
read_reply(1029,10,7200,300)
assert(result().status=="unverified" and state().status.humidity=="verified")
drain(120)
assert(#d.sent==12)
-- A partial humidity write must not send a temperature request.
payloads.humidity={humidity={reportable_change=3}}
cmd("stbc/dev/config/set","humidity")
assert(#d.sent==13 and d.sent[13].cluster==1029 and #state().requested==1)
response(1029,7,{global_status={value=0}})
read_reply(1029,10,7200,300)
assert(#d.sent==14 and result().status=="verified" and state().status.temperature=="timeout")
drain(2); drain(120)
-- Reinitialization preserves MQTT settings; no stale verification is persisted.
d.fields=d.persistent; d.persistent={}
config=m.configuration(d,{battery})
assert(config[2].reportable_change==20 and config[2].maximum_interval==600)
discovery(d)
assert(state().status.temperature=="unknown" and state().desired.temperature.reportable_change==0.2)
-- A SmartThings edit changes only the edited preference.
local prev=d.preferences
d.preferences={th01TempMin=20,th01TempMax=300,th01TempChange=1}
m.info_changed(nil,d,nil,{old_st_store={preferences=prev}})
assert(state().desired.temperature.min_interval==20 and state().desired.temperature.max_interval==600)
assert(state().desired.temperature.reportable_change==0.2)
assert(state().active_cluster=="temperature" and state().status.humidity=="unknown")
drain(2); drain(120); drain(2); drain(120); drain(2); drain(120)
assert(state().status.temperature=="timeout" and state().attempts.temperature==3)
assert(result().status=="unverified")
-- Non-TH01 devices are untouched.
local count=#d.sent
d.model="SNZB-02P"
local published=#pub
discovery(d)
assert(#pub==published)
cmd("stbc/dev/config/get","")
m.info_changed(nil,d,nil,{})
assert(#d.sent==count)
assert(m.configuration(d,config)==config)
print("OK - TH01 MQTT control, readback, persistence and bounded retries")
