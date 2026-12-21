-- One active registration. A test login can identify an account but cannot sign it in.
local function public(id)
   if not id then return {} end
   return {provider=id.provider or "entra",tenant=id.tenant,issuer=id.issuer,ssoOnly=id.ssoOnly,
      client_id=id.client_id,client_secret_expires=id.client_secret_expires,
      label=id.label,origins=id.origins,account=id.account,subject=id.subject,redirect_uri=id.redirect_uri}
end

local sso,cfg,save,cmd,data,setup=...
local function log(msg) xedge.elog({ts=true},"SSO: %s",msg) end

local function create(id)
   -- Host policy stays outside the saved registration and the shared TLS client.
   local host=mako and require"loadconf".xedge
   if host and host.ssoShark and not sso.shark then sso.shark=assert(host.ssoShark(ba)) end
   if id.provider=="oidc" then
      assert(not id.account or cfg.userdb[id.account])
      assert(id~=cfg.openid or type(id.subject)=="string" and id.subject~="")
      local origins={}
      for s in (id.origins or ""):gmatch("[^,%s]+") do origins[#origins+1]=s end
      local mode={}
      local client=assert(require"oauth2/oidc"._create({
         issuer=id.issuer,client_id=id.client_id,client_secret=id.client_secret,
         redirect_uri=id.redirect_uri,trusted_origins=origins,shark=sso.shark},mode))
      local function redirect(r,candidate)
         local ok,e=mode.begin(r,candidate)
         if ok then return true end
         return nil,"Sign-in unavailable. Try again.",nil,e
      end
      local function login(r)
         local h,p,candidate=client:login(r)
         if not h then
            if p=="credential" and id==cfg.openid then
               return nil,"The provider rejected the client credentials.",nil,mode.recovery(r)
            end
            return nil,"Sign-in was not completed."
         end
         if id.subject and (id.subject~=p.sub or id.account and not cfg.userdb[id.account]) then
            return nil,"Unlinked administrator account."
         end
         if candidate then
            if sso.busy or id~=cfg.openid then return nil,"Registration changed." end
            local old=id.client_secret
            id.client_secret=candidate.secret
            local ok,saved=pcall(save)
            if not ok or not saved then
               id.client_secret=old
               return nil,"Cannot save configuration."
            end
            mode.activate(id.client_secret)
         end
         return h,p
      end
      local function rotate(r,secret,_,token)
         if not mode.redeem(r,token) or
            not secret or secret=="" or #secret>512 or secret:find("%c") then
            return nil,"Invalid or expired replacement. Sign in again."
         end
         return redirect(r,{secret=secret})
      end
      return {label=id.label or "OpenID Connect",account=id.account,login=login,rotate=rotate,
         sendredirect=function(r) return redirect(r) end,close=function() client:close() end}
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
   if ok then sso.current=c else log("SSO unavailable. Check the registration and resource package.") end
   return
end

-- Only a pending test retains these functions. Active logins keep the client.
local trial
local function cancel(expired)
   if trial and (not expired or expired==trial) then
      trial.timer:cancel()
      if trial.client~=sso.current then trial.client.close() end
      trial,sso.command,sso.test,sso.cancel=nil,nil,nil,nil
   end
end

local function commit(id,client)
   local old=cfg.openid
   if trial then trial.busy=true end
   sso.busy,cfg.openid=true,id
   local ok,saved=pcall(save)
   sso.busy=false
   if trial then trial.busy=false end
   if not ok or not saved then
      cfg.openid=old
      return nil,"Cannot save configuration"
   end
   if sso.current then sso.current.close() end
   sso.current=client
   if not xedge.authenticator then setup.install() end
   cancel()
   return true
end

-- Called only by the login page. Test callbacks never reach request:login.
local function test(r,begin)
   if not trial or not setup.admin(r,trial,true) or sso.busy then return end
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
   if sso.busy or not xedge.registerapp or r:method()~="POST" or not setup.admin(r,nil,true) then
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
      id.ssoOnly=d.ssoOnly=="true" or d.ssoOnly==nil and old and old.ssoOnly or nil
      if id.ssoOnly and next(cfg.userdb) then return nil,"Remove local users before locking Xedge to SSO." end
      if d.provider=="oidc" then
         id.issuer,id.label,id.origins=d.issuer,d.label,d.origins
         if d.account and d.account~="" then id.account=d.account end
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
      local ok,c=pcall(create,id)
      if not ok then return nil,"Check the provider, administrator and HTTPS settings." end
      cancel()
      local t,err=setup.begin(r,"xedgeTest",id,c,cancel)
      if not t then return nil,err end
      trial=t
      sso.command,sso.test,sso.cancel=command,test,cancel
      return {ticket=t.key}
   end
   if not trial or not setup.admin(r,trial,true) or d.ticket~=trial.key then return nil,"Start a new test sign-in." end
   if d.action=="cancel" then cancel() return true end
   if trial.phase~="verified" then return nil,"Test sign-in was not completed." end
   if d.action=="result" then return public(trial.id) end
   if d.action=="approve" then
      if trial.id.ssoOnly and next(cfg.userdb) then return nil,"Local users changed. Test again." end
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
