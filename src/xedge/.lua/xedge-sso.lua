-- One active registration. A test login can identify an account but cannot sign it in.
local function public(id)
   if not id then return {} end
   return {provider=id.provider or "entra",tenant=id.tenant,issuer=id.issuer,
      client_id=id.client_id,client_secret_expires=id.client_secret_expires,
      label=id.label,origins=id.origins,account=id.account,subject=id.subject,redirect_uri=id.redirect_uri}
end

local sso,cfg,save,cmd,data=...
local function log(msg) xedge.elog({ts=true},"SSO: %s",msg) end

local function create(id)
   -- Host policy stays outside the saved registration and the shared TLS client.
   local host=mako and require"loadconf".xedge
   if host and host.ssoShark and not sso.shark then sso.shark=assert(host.ssoShark(ba)) end
   if id.provider=="oidc" then
      assert(cfg.userdb[id.account] and (id~=cfg.openid or type(id.subject)=="string" and id.subject~=""))
      local origins={}
      for s in (id.origins or ""):gmatch("[^,%s]+") do origins[#origins+1]=s end
      local client=assert(require"oauth2/oidc".create{
         issuer=id.issuer,client_id=id.client_id,client_secret=id.client_secret,
         redirect_uri=id.redirect_uri,trusted_origins=origins,shark=sso.shark})
      return {
         label=id.label,account=id.account,
         sendredirect=function(r)
            local ok,e=client:authorize(r)
            if ok then return true end
            return nil,"Sign-in unavailable. Try again.",nil,e
         end,
         login=function(r)
            local h,p=client:login(r)
            if not h then return nil,"Sign-in was not completed." end
            if id.subject and (id.subject~=p.sub or not cfg.userdb[id.account]) then
               return nil,"Unlinked administrator account."
            end
            return h,p
         end,
         close=function() client:close() end
      }
   end
   assert(not id.provider or id.provider=="entra")
   return assert(require"oauth2/entra".init(id,{
      shark=sso.shark,log=log,notify=function(e)
         if cfg.openid==id then log(e.kind.." "..e.message.." "..(e.expires or "")) end
      end,
      savecredential=function()
         if cfg.openid==id and not sso.busy then return save() end
      end
   }))
end

if not cmd then
   local ok,c=pcall(create,cfg.openid)
   if ok then sso.current=c else log("SSO unavailable. Use local recovery.") end
   return
end

-- Only a pending test retains these functions. Active logins keep the client.
local trial
local function cancel()
   if trial then
      trial.timer:cancel()
      if trial.client~=sso.current then trial.client.close() end
      trial,sso.command,sso.test,sso.cancel=nil,nil,nil,nil
   end
end

local function commit(id,client)
   local old=cfg.openid
   sso.busy,cfg.openid=true,id
   local ok,saved=pcall(save)
   sso.busy=false
   if not ok or not saved then
      cfg.openid=old
      return nil,"Cannot save configuration"
   end
   if sso.current then sso.current.close() end
   sso.current=client
   cancel()
   return true
end

local function owned(r)
   local s=r:session()
   return trial and s and s.xadmin and s.xedgeTest==trial.key and r:user()==trial.user
end

-- Called only by the login page. Test callbacks never reach request:login.
local function test(r,begin)
   if not owned(r) or sso.busy then return end
   local t=trial
   if begin then
      if t.phase then return "done" end
      t.phase="sent"
      local ok,_,_,status=t.client.sendredirect(r)
      if ok then return "redirect" end
      t.phase=nil
      return status=="starting" and status or "done"
   end
   if t.phase~="sent" then return end
   t.phase="finished"
   local h,p=t.client.login(r)
   if h and trial==t then
      t.phase="verified"
      if t.id.provider=="oidc" then t.id.subject=p.sub end
   end
   return "done"
end

local command
local function configure(r,d)
   local old=cfg.openid
   local s=r:session()
   if sso.busy or r:method()~="POST" or not s or not s.xadmin or not r:user() then
      return nil,"SSO changes require an administrator POST."
   end
   if d.action=="disable" or not d.action and d.tenant=="" and d.client_id=="" and d.client_secret=="" then
      if not next(cfg.userdb) then return nil,"Set a local administrator password first." end
      return commit()
   end
   if d.action=="test" then
      local origin=require"oauth2"._origin(r:url(),true)
      if not origin then return nil,"Use HTTPS or http://localhost to configure SSO." end
      local id={provider=d.provider,client_id=d.client_id,redirect_uri=origin.."/rtl/login/"}
      if d.provider=="oidc" then
         id.issuer,id.label,id.origins,id.account=d.issuer,d.label,d.origins,d.account
         if not id.label or id.label=="" then id.label="OpenID Connect" end
         if #id.label>48 or id.label:find("[%c<>]") then return nil,"Invalid provider name." end
      elseif d.provider=="entra" then
         id.tenant,id.client_secret_expires=d.tenant,d.client_secret_expires
      else return nil,"Select a provider." end
      if d.client_secret and d.client_secret~="" then id.client_secret=d.client_secret
      elseif old and (old.provider or "entra")==id.provider and old.tenant==id.tenant and
         old.client_id==id.client_id and old.issuer==id.issuer and old.origins==id.origins and
         old.redirect_uri==id.redirect_uri then id.client_secret=old.client_secret
      else return nil,"Enter the new client secret." end
      local key=ba.b64urlencode(ba.rndbs(24))
      local ok,c=pcall(create,id)
      if not ok then return nil,"Check the provider, administrator and HTTPS settings." end
      cancel()
      local timer=ba.timer(function()
         if trial and trial.key==key then
            if sso.busy then return true end
            cancel()
         end
      end)
      if not timer:set(600000) then c.close() return nil,"Cannot schedule test." end
      s.xedgeTest=key
      trial={key=key,user=r:user(),client=c,id=id,timer=timer}
      sso.command,sso.test,sso.cancel=command,test,cancel
      return {ticket=key}
   end
   if not owned(r) or d.ticket~=trial.key then return nil,"Start a new test sign-in." end
   if d.action=="cancel" then cancel() return true end
   if trial.phase~="verified" then return nil,"Test sign-in was not completed." end
   if d.action=="result" then return public(trial.id) end
   if d.action=="approve" then
      if trial.id.account and not cfg.userdb[trial.id.account] then return nil,"Unknown administrator." end
      return commit(trial.id,trial.client)
   end
   return nil,"Unknown action."
end

function command(r,d)
   d.cmd=nil
   if not next(d) then return r:json{ok=true,data=public(cfg.openid)} end
   local result,err=configure(r,d)
   r:json{ok=not not result,err=err,data=type(result)=="table" and result or nil}
end
return command(cmd,data)
