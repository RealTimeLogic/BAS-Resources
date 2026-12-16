-- Single-tenant Entra v2 adapter for the existing ms-sso dot-call interface.
local oauth,oidc=require"oauth2",require"oauth2/oidc"
local fmt=string.format
local kinds={[7000215]="credential-invalid",[7000222]="credential-expired"}

local function guid(s)
   return type(s)=="string" and #s==36 and
      s:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x+$")
end

local function date(s)
   if type(s)~="string" or #s>40 or s:find("%c") then return end
   local y,m,d=s:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)$")
   if y then s=fmt("%04d-%02d-%02dT23:59:59Z",y,m,d)
   elseif not s:match("^%d%d%d%d%-%d%d%-%d%dT") then return end
   local t=ba.datetime(s)
   return t and t:ticks()
end

local function init(cfg,loginOrOptions,options)
   assert(type(cfg)=="table" and guid(cfg.tenant),"Entra tenant GUID required")
   if type(loginOrOptions)=="table" and options==nil then options=loginOrOptions end
   options=type(options)=="function" and {log=options} or options or {}
   local tenant=cfg.tenant:lower()
   local days={}
   for i,n in ipairs(options.alert_days or cfg.alert_days or {1,7,14,30,60}) do
      assert(oauth._positive(n),"Invalid alert_days")
      days[i]=n
   end
   table.sort(days)
   local expires=cfg.client_secret_expires
   if expires==nil then
      local today=ba.datetime(os.time()):date()
      expires=fmt("%04d-%02d-%02d",today.year,today.month,today.day)
      cfg.client_secret_expires=expires
   end
   local untilTime=assert(date(expires),"Invalid Entra credential expiration")
   local owner,alerts,mode={},{},{}
   local saving
   local function log(msg)
      if options.log then pcall(options.log,msg) else trace("SSO:",msg) end
   end
   local function notify(kind,msg,context,n)
      if owner and options.notify and not pcall(options.notify,
         {kind=kind,message=msg..(context or ""),expires=expires,days=n}) then
         log("Notification callback failed")
      end
   end
   local function alert(kind,context)
      if alerts[kind] then return end
      alerts[kind]=true
      notify(kind,kind=="credential-expired" and "The Microsoft Entra client secret has expired."
         or "Microsoft Entra rejected the configured client secret.",context)
   end
   function mode.check()
      local left=untilTime-os.time()
      if left<=0 then return alert("credential-expired") end
      for _,n in ipairs(days) do
         if left/86400<=n then
            if not alerts[n] then
               alerts[n]=true
               notify("credential-expiring",fmt("The Microsoft Entra client secret expires within %d days.",n),nil,n)
            end
            return
         end
      end
   end
   function mode.accept(p)
      return p.ver=="2.0" and p.nbf~=nil and guid(p.oid) and guid(p.tid) and p.tid:lower()==tenant
   end
   function mode.errors(t)
      local codes={}
      if type(t.error_codes)=="table" then
         for i,v in ipairs(t.error_codes) do
            if i>8 then break end
            if oauth._positive(v) and v<=99999999 then codes[#codes+1]=v end
         end
      end
      return nil,t.error=="invalid_client" and "credential" or "provider",codes
   end
   local client,err=oidc._create({
      issuer="https://login.microsoftonline.com/"..tenant.."/v2.0",
      redirect_uri=cfg.redirect_uri,client_id=cfg.client_id,client_secret=cfg.client_secret,
      scope="openid profile",shark=options.shark or cfg.shark
   },mode)
   if not client then return nil,err end

   local function redirect(req,candidate)
      local session=req:session()
      if owner and session then oauth._pending(session)[owner]=nil end
      local ok,e=mode.begin(req,candidate)
      if ok then return true end
      if e=="starting" then return nil,"Microsoft sign-in is initializing. Try again shortly.",nil,e end
      return nil,"Cannot start Microsoft sign-in."
   end

   -- The callback may complete synchronously, asynchronously or after unload.
   local function activate(value,context)
      owner,alerts={},{}
      mode.activate(value.secret)
      expires,untilTime=value.expires,value.time
      cfg.client_secret,cfg.client_secret_expires=value.secret,expires
      if not options.savecredential then return end
      local function done(ok)
         if saving~=done then return end
         saving=nil
         if ok==true then
            notify("credential-updated","The Microsoft Entra client secret was saved.",context)
         else
            log("Credential persistence callback failed"..context)
            notify("credential-update-failed","The new client secret works but could not be saved.",context)
         end
      end
      saving=done
      local ok,result=pcall(options.savecredential,value.secret,{expires=expires},done)
      if not ok or result~="pending" then done(ok and result) end
   end

   local function login(req)
      local session=req:session()
      local context=options.context and options.context(req) or ""
      local h,p,value=client:login(req)
      if h then
         if value and value.time<=os.time() then return nil,"The replacement has expired." end
         if value then activate(value,context) end
         return h,p
      end
      if not owner then return nil,"Microsoft sign-in is closed." end
      log("Microsoft sign-in failed ("..p..")"..context)
      if p=="credential" and not saving and session then
         for _,code in ipairs(value) do
            local kind=kinds[code]
            if kind then
               alert(kind,context)
               local ok,token=pcall(oauth._random)
               if ok and owner then
                  oauth._pending(session)[owner]={token=token,time=os.time(),start=ba.clock()}
                  return nil,"Check the Microsoft Entra client secret.",value,token
               end
            end
         end
      end
      return nil,"Microsoft sign-in was not completed.",value
   end

   local function rotate(req,secret,expiresAt,token)
      local session=req:session()
      local r=session and oauth._pending(session)[owner]
      if not owner or saving or not r or not token or req:method()~="POST" or
         r.token~=token or oauth._expired(r,600) then
         return nil,"The replacement form is invalid or expired."
      end
      local t,err=date(expiresAt)
      if type(secret)~="string" or #secret<8 or #secret>512 or secret:find("%c") then
         err="Enter the client secret value."
      elseif not t or t<=os.time() then err="Enter a future expiration date." end
      if err then
         local ok,nextToken=pcall(oauth._random)
         r.token=ok and nextToken or nil
         return nil,err,r.token
      end
      return redirect(req,{secret=secret,expires=expiresAt,time=t})
   end

   return {sendredirect=function(req) return redirect(req) end,
      login=login,rotate=rotate,decode=mode.decode,
      close=function() owner,saving=nil,nil return client:close() end}
end

return {init=init}
