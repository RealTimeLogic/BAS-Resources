-- Certificate settings are only needed while an administrator uses the UI.
local cmd,data,response,xcfg,xedge,live,acmeIdentity,acmeHttp,saveCfg,closeAcme,acmeLog,startAcme=...
local action=data.acmd
if action~="isreg" and action~="available" and action~="auto" then
   return cmd:json{err="Unknown acmd"}
end
if not live then return cmd:json{err="No IO"} end

local function acmeSettings(data)
   local current=xcfg.acme or {}
   local private=data.sharkca == true or data.sharkca == "true"
   local manual=data.manualIdentity == true or data.manualIdentity == "true"
   local portal,key,secret=data.portalUrl or current.portalUrl,
      data.zoneKey and #data.zoneKey > 0 and data.zoneKey or current.zoneKey,
      data.secret and #data.secret > 0 and data.secret or current.secret
   local production=current.production
   if data.staging ~= nil then production=not (data.staging == true or data.staging == "true") end
   local same=private == (current.sharkca and true or false) and manual == (current.manualIdentity and true or false) and portal == current.portalUrl and
      key == current.zoneKey and secret == current.secret and (data.name or current.name) == current.name
   return {email=data.email or current.email,name=data.name or current.name,sharkca=private,
      caPem=private and (data.caPem or current.caPem) or nil,
      revcon=not private and (data.revcon == true or data.revcon == "true"),production=production,
      productionUrl=current.productionUrl,stagingUrl=current.stagingUrl,state=same and current.state or nil,
      manualIdentity=manual,portalUrl=portal,zoneKey=key,secret=secret}
end

local function acmeResponse(data)
   local current=xcfg.acme
   local acmeRuntime,acmeClockReady=live()
   local status=acmeRuntime and acmeRuntime:status()
   local ready=false
   for _,record in pairs(status and status.domains or {}) do
      if record.expiresAt and record.expiresAt > os.time() then ready=true break end
   end
   data.portal=current and current.manualIdentity and current.portalUrl or
      xedge.portal or current and current.portalUrl or xedge.compiledPortal or ""
   data.compiledPortal,data.compiledIdentity=xedge.compiledPortal or "",xedge.compiledPortal and true or false
   data.manualIdentity=current and current.manualIdentity and true or false
   data.sharkcaAvailable=ba.createmdns and true or false
   data.sharkca=current and current.sharkca or false
   data.caPem=current and current.caPem or ""
   data.name=data.name or current and current.name
   data.staging=current and current.production == false or false
   data.revcon=xcfg.revcon and true or false
   data.reverseStatus=status and status.reverse or
      {enabled=data.revcon,connected=false,status=0,connections=0}
   data.certificateRetrying=status and status.retryPending or false
   data.nameUnavailable=status and status.lastError and status.lastError.code == "name_unavailable" or false
   local busy=status and (status.starting or status.retryPending or status.operation)
   data.certificateWorking=(not acmeClockReady or busy) and true or false
   data.certificateReady=ready and not data.certificateWorking
   return data
end

response=response:deferred()
local function send(value)
   local json=ba.json.encode(value)
   response:setcontentlength(#json)
   response:send(json)
   response:close()
end

if action=="isreg" then
   local acmeRuntime=live()
   local status=acmeRuntime and acmeRuntime.challenge:status()
   if not status or not status.enrolled then
      send(acmeResponse{ok=true,isreg=false})
      return
   end
   acmeRuntime:isRegistered(function(result,problem)
      local rsp=acmeResponse{ok=true,isreg=result and true or false,
         name=(result and result.name or status.name or ""):match"^[^%.]+",sockname=result and result.sockname,
         email=xcfg.acme and xcfg.acme.email}
      if problem then rsp.connectionError=problem.message or problem.code end
      if not result then send(rsp) return end
      if live()~=acmeRuntime then return send{err="ACME configuration changed"} end
      acmeRuntime.challenge:getWan(function(value,wanProblem)
         rsp.wan=value and value.ipAddress
         if wanProblem then rsp.connectionError=wanProblem.message or wanProblem.code end
         send(rsp)
      end)
   end)
   return
end

local config=acmeSettings(data)
if action=="available" then
   local identity=acmeIdentity(config)
   if not identity then return send{err="SharkTrust is not configured"} end
   local http,problem=acmeHttp(config)
   if problem then return send{err=problem.message or problem.code} end
   identity.http,identity.profile=http,config.sharkca and "sharkca-v1" or nil
   local client,err=require"acme/dns".createClient(identity)
   if not client then return send{err=err.message or err.code} end
   client:isAvailable(data.name,function(result,problem)
      client:close()
      if not result then return send{err=problem and (problem.message or problem.code) or "Cannot check name"} end
      send{ok=true,available=result.available,name=result.name}
   end)
   return
end

if type(config.name) ~= "string" or config.sharkca and not ba.createmdns or
   not config.sharkca and type(config.email) ~= "string" then send{err="Invalid settings"} return end
local _,problem=acmeHttp(config)
if problem then send{err=problem.message or problem.code} return end
local previous,revcon=xcfg.acme,xcfg.revcon
xcfg.acme,xcfg.revcon=config,config.revcon
if not saveCfg() then
   xcfg.acme,xcfg.revcon=previous,revcon
   return send{err="Cannot save ACME settings"}
end
closeAcme(function(_,err)
   if err then acmeLog(true,"ACME cleanup: "..(err.message or err.code)) end
   local _,acmeClockReady=live()
   if not acmeClockReady then send{ok=true,pending=true} return end
   startAcme(function(_,problem)
      local acmeRuntime=live()
      if problem and acmeRuntime and acmeRuntime:status().retryPending then
         send{ok=true,pending=true,nameUnavailable=problem.code == "name_unavailable"}
      else
         send(problem and {err=problem.message or problem.code} or {ok=true})
      end
   end)
end)
