-- Isolated tests: no hub or SDK required.
local function cluster(id)
  return {ID=id, attributes={MeasuredValue={ID=0,base_type="mock",
    configure_reporting=function(self,device,min,max,change)
      return {cluster=id,min=min,max=max,change=change}
    end}}}
end
package.loaded["st.zigbee.zcl.clusters"]={TemperatureMeasurement=cluster(1026),RelativeHumidity=cluster(1029)}
local m=dofile("patches/zigbee-humidity-sensor/th01_reporting.lua")
local d={preferences={},model="TH01",sent={},configured={}}
function d:get_manufacturer() return "eWeLink" end
function d:get_model() return self.model end
function d:send(msg) self.sent[#self.sent+1]=msg end
function d:add_configured_attribute(attr) self.configured[#self.configured+1]=attr end
function d:try_update_metadata(meta) self.metadata=meta end
local v=m.values({})
assert(v[1].minimum_interval==10 and v[1].maximum_interval==7200 and v[1].reportable_change==50)
assert(v[2].minimum_interval==10 and v[2].maximum_interval==7200 and v[2].reportable_change==300)
local battery={cluster=1,attribute=33}
local original={v[1],battery,v[2]}
d.preferences={th01TempMin=10,th01TempMax=300,th01TempChange=1}
local config=m.configuration(d,original)
assert(config[1].maximum_interval==300 and config[1].reportable_change==10)
assert(config[2]==battery and original[1].maximum_interval==7200)
m.info_changed(nil,d,nil,{old_st_store={preferences={}}})
assert(#d.sent==1 and d.sent[1].cluster==1026 and d.sent[1].change==10)
m.info_changed(nil,d,nil,{old_st_store={preferences=d.preferences}})
assert(#d.sent==1)
local invalid=m.values({th01TempMin=300,th01TempMax=60,th01TempChange=99})
assert(invalid[1].minimum_interval==10 and invalid[1].maximum_interval==7200 and invalid[1].reportable_change==50)
d.preferences={}
m.migrate(d)
assert(d.metadata.profile=="humidity-temp-battery-th01")
d.model="SNZB-02P"
assert(m.configuration(d,original)==original)
m.info_changed(nil,d,nil,{})
assert(#d.sent==1)
print("OK - TH01 reporting tests passed")
