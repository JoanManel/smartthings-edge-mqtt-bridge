package.path = './bridge/?.lua;' .. package.path
local s = require 'st_bridge_security'
local n = 0
local function check(x) assert(x); n = n + 1 end
local secret = 'synthetic secret\nwith +% characters'
check(s.bridge_error('command') == 'capability command failed')
check(s.bridge_error('publish') == 'state publication failed')
check(s.bridge_error(secret) == 'bridge error')
check(s.log_summary('ERROR') == 'ERROR driver error (details omitted)')
check(s.log_summary(secret) == 'WARN driver warning (details omitted)')
for _, stage in ipairs({'connect','send','read','SUBACK read'}) do
  check(s.transport_error(stage..': timeout') == stage..': timeout')
  check(s.transport_error(stage..': '..secret) == stage..' failed')
  check(s.transport_error(stage..' failed') == stage..' failed')
end
check(s.transport_error('CONNACK refused rc=5') == 'CONNACK refused rc=5')
check(s.transport_error('CONNACK refused rc=5 '..secret) == 'MQTT transport error')
check(s.transport_error('PINGRESP timeout') == 'PINGRESP timeout')
check(s.transport_error('') == '')
check(s.transport_error(nil) == 'MQTT transport error')
check(s.transport_error({password=secret}) == 'MQTT transport error')
check(s.clean_password('  pass  ') == '  pass  ')
check(s.clean_password(' ') == ' ')
check(s.clean_password('') == nil)
check(s.clean_password(nil) == nil)
check(s.clean_password(42) == nil)
print(string.format('OK - %d security checks passed', n))
