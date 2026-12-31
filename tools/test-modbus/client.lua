-- run.py starts this script in a disposable Mako process with no web ports.
local connect=require"modbus.client".connect
local disk=ba.openio"home"
local store=ba.create.certstore()
assert(assert(store:addcert(disk,"ca.pem"))==1)
local function context(roots,identify)
   local shark=assert(ba.create.sharkssl(roots,{cachesize=0}))
   if identify then
      local cert=assert(ba.create.sharkcert(disk,"client.pem","client.key"))
      assert(shark:addcert(cert))
   end
   return shark
end
local tls=context(store,true)

-- Inspect default ports without opening privileged listeners. No callback or
-- request may run before validation, even with async and nocheck supplied.
local native=ba.socket.connect
local calls,closed,checks=0,0,0
local sock={}
function sock:owner() return false end
function sock:close() closed=closed+1 end
function sock:trusted(host)
   assert(host=="plc.test")
   checks=checks+1
   return nil,"cert"
end
ba.socket.connect=function(host,port,opt)
   calls=calls+1
   assert(host=="plc.test" and port==(opt.shark and 802 or 502))
   return sock
end
for _,port in ipairs{802,"802"} do
   local mb,err=connect("plc.test",{port=port})
   assert(not mb and err=="sslnotenabled")
end
assert(not pcall(connect,"plc.test\0other",{shark=tls}))
assert(not pcall(connect,"",{shark=tls}))
assert(not pcall(connect,{read=error},{shark=tls}))
assert(calls==0)
assert(connect("plc.test")):close()
local rejected,why=connect("plc.test",{shark=tls,async=true,nocheck=true})
assert(not rejected and why=="cert" and calls==2 and checks==1 and closed==2)
function sock:trusted() return true end
function sock:event() return nil,"noasyncwrite" end
rejected,why=connect("plc.test",{shark=tls,async=true})
assert(not rejected and why=="noasyncwrite" and calls==3 and closed==3)
ba.socket.connect=native

local host="127.0.0.1"
local function run(case)
   local failure
   local opt={port=case.port,timeout=3000,onclose=function(err) failure=err end}
   if case.mode~="plain" then opt.shark=tls end
   if case.mode=="untrusted" then opt.shark=context(nil,true) end
   if case.mode=="missing" then opt.shark=context(store,false) end
   if case.mode=="async" or case.mode=="wrong" then opt.async=true end
   local addr=host
   if case.supplied then
      addr=assert(native(host,opt.port,opt))
      assert(not pcall(connect,addr,{shark=tls}))
      opt.shark,opt.port=nil,nil
   end
   local mb,start=connect(addr,opt)
   if case.error then
      assert(not failure and mb==nil and type(start)=="string" and
         (start==case.error or case.mode=="missing"),tostring(start))
      if case.supplied then
         local _,valid=addr:state()
         assert(not valid)
      end
      return
   end
   assert(mb,start)
   if opt.async or case.mode=="owner" then
      local done
      local id=assert(mb:rholding(10,1,7,function(data,err,transaction,client)
         assert(not err and data[1]==0x1234 and transaction==0 and client==mb)
         client:close()
         done=true
      end))
      assert(id==0)
      if case.mode=="owner" then
         start()
      else
         assert(start==nil)
         -- Only the test worker waits. The dispatcher runs the callback.
         for i=1,400 do if done or failure then break end ba.sleep(10) end
      end
      assert(done,failure or "no async response")
   else
      local result,err
      if case.mode=="write" or case.mode=="badEcho" then
         result,err=mb:wholding(10,0x1234,7)
      else
         result,err=mb:rholding(10,1,7)
      end
      if case.replyError then
         assert(result==nil and err==case.replyError and not mb:connected())
      elseif case.mode=="write" then
         assert(result==true)
      else
         assert(not err and result[1]==0x1234)
      end
      mb:close()
   end
end

local cases=disk:dofile"cases.lua"
for _,case in ipairs(cases) do
   if case.mode=="owner" then
      local finished
      ba.socket.event(function() run(case) finished=true end)
      for i=1,500 do if finished then break end ba.sleep(10) end
      assert(finished,"cosocket did not finish")
   else
      run(case)
   end
   trace("MODBUS_PASS",case.mode)
end
trace("MODBUS_TLS_PASS",#cases)
