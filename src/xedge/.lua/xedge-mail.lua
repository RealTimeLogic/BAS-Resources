-- Load mail on first use. Plain SMTP does not retain the OAuth handlers.
local cfg,save,setup,resetMailLog,trim,log,mail,action=...
local service,sendAuthorized={}

local function google(origin)
   local id=cfg.openid
   if origin and id and id.provider=="oidc" and id.issuer=="https://accounts.google.com" and
      id.redirect_uri==origin.."/rtl/login/" then return id end
end

local function saveMail(id,keepLog)
   local old,log=cfg.smtp,cfg.elog
   local enabled,auto=log.smtp,log.enablelog
   cfg.smtp,log.smtp=id,id~=nil
   if id and id.provider or old and old.provider then log.enablelog=false end
   local ok,saved=pcall(save)
   if not ok or not saved then
      cfg.smtp,log.smtp,log.enablelog=old,enabled,auto
      return nil,"Cannot save email settings."
   end
   mail.send=nil
   if not keepLog then resetMailLog() end
   return true
end

-- Keep grant diagnostics out of the SMTP conversation. The third result
-- marks transient failures known to precede submission of the message.
local function authorizationError(e)
   if e=="storage" then return nil,"Cannot save email authorization.",true end
   if e=="credential" or e=="reauthorize" or e=="expired" or e=="conflict" then
      return nil,"Reconnect the account in Email settings."
   end
   return nil,"Email authorization unavailable. Check the clock and connection.",
      e=="busy" or e=="network" or e=="timeout" or e=="provider"
end

local function smtp(s,msg,grant)
   require"socket.mail"
   local opt,reason={server=s.server,port=s.port}
   if grant then
      opt.user,opt.xoauth2=s.email,function()
         local token,e=grant:accessToken()
         reason=e
         return token
      end
   elseif s.user and s.user~="" then
      opt.user,opt.password=s.user,s.password
   end
   if grant or s.connsec=="tls" or s.connsec=="starttls" then
      opt.shark=ba.sharkclient()
      if not opt.shark then return nil,"TLS unavailable." end
      opt.starttls=s.connsec=="starttls"
   end
   local ok,err=socket.mail(opt):send(msg)
   if ok then return true end
   if reason then return authorizationError(reason) end
   if err=="cannotconnect" then return nil,err,true end
   if grant then return nil,"SMTP failed. Check TLS, SMTP AUTH and send permission." end
   log("Sending email failed: %s",err)
   return nil,err
end

function service.send(m,s)
   m = m or {}
   local msg={}
   for k,v in pairs(m) do msg[k]=v end
   msg.from = m.from or s.email
   msg.to = m.to or s.email
   msg.subject = m.subject or cfg.elog.subject or "Xedge"
   if not m.body and not m.htmlbody and not m.txtbody then msg.body = "Xedge" end
   if s.provider then return sendAuthorized(msg) end
   return smtp(s,msg)
end

function service.smtp(cmd,d)
   local old,ecfg=cfg.smtp,cfg.elog
   d.cmd=nil
   if not next(d) then
      local rsp={ok=true,admin=setup.admin(cmd)~=nil}
      local login=rsp.admin and cfg.openid and google(require"oauth2"._origin(cmd:url(),true))
      if login then rsp.googleClient=login.client_id end
      for k,v in pairs(ecfg) do rsp[k]=v end
      if old then
         rsp.email,rsp.provider=old.email,old.provider
         if not old.provider or rsp.admin then
            for _,k in ipairs{"server","port","connsec","user","client_id","tenant","issuer",
                              "authorization_endpoint","token_endpoint","scope"} do rsp[k]=old[k] end
            rsp.hasPassword=old.password and old.password~=""
         end
      end
      return cmd:json(rsp)
   end
   if cmd:method()~="POST" then return cmd:senderror(405) end
   if old and old.provider then return cmd:json{err="Disconnect OAuth mail first."} end
   local s={}
   for _,k in ipairs{"email","server","port","user","password","connsec"} do
      s[k]=trim(d[k] or "")
   end
   local same=old and old.server==s.server and tostring(old.port)==s.port and
      (old.user or "")==s.user and old.connsec==s.connsec
   if same and s.password=="" then s.password=old.password or "" end
   local enabled=s.email~="" or s.server~="" or s.user~="" or s.password~=""
   if enabled then
      if #s.server<5 or #s.email<5 or not tonumber(s.port) or
         s.user~="" and s.password=="" or not ({tls=true,starttls=true,none=true})[s.connsec] then
         return cmd:json{err="Check the SMTP settings or clear all fields to disable email."}
      end
      local unchanged=same and old.email==s.email and (old.password or "")==s.password and ecfg.smtp
      if not unchanged or d.test=="true" then
         local ok,err=service.send({body="Test email"},s)
         if not ok then return cmd:json{err=err or "Test email failed."} end
      end
      if unchanged then return cmd:json{ok=true} end
   elseif d.test=="true" then return cmd:json{err="Enter SMTP settings first."} end
   if d.test=="true" then return cmd:json{ok=true} end
   if old~=cfg.smtp then return cmd:json{err="Email settings changed. Reopen Email."} end
   local ok,err=saveMail(enabled and s or nil,same and enabled and old.email==s.email)
   cmd:json{ok=ok,err=err}
end

function service.elog(cmd,d)
   if cmd:method()~="POST" then return cmd:senderror(405) end
   local maxbuf,maxtime = math.tointeger(d.maxbuf), math.tointeger(d.maxtime)
   local subject=trim(d.subject or "")
   if not maxbuf or maxbuf<1 or not maxtime or maxtime<1 or subject:find("%c") then
      return cmd:json{err="Check the subject, buffer size and time."}
   end
   local old=cfg.elog
   cfg.elog={smtp=old.smtp,maxbuf=maxbuf,maxtime=maxtime,enablelog=d.enablelog=="true",
              subject=subject~="" and subject or "Xedge Log"}
   if not save() then cfg.elog=old return cmd:json{err="Cannot save email log settings."} end
   if not cfg.elog.enablelog then resetMailLog() end
   cmd:json{ok=true}
end

if action=="send" and not cfg.smtp.provider then
   mail.send=service.send
   return service.send
end
if action~="mailauth" and action~="send" then return service[action] end

local oauth=require"oauth2"
local upload="https://gmail.googleapis.com/upload/gmail/v1/users/me/messages/send"
local trial

-- Preserve the URI and storage binding of existing Google registrations.
local function path(provider)
   return provider=="gmail" and "/rtl/private/gmail.lsp" or "/rtl/private/mail.lsp"
end

local function create(id)
   if id.provider=="custom" then return oauth.create(id) end
   local op={client_id=id.client_id,client_secret=id.client_secret,redirect_uri=id.redirect_uri}
   if id.provider=="gmail" then
      op.issuer="https://accounts.google.com"
      op.authorization_endpoint=op.issuer.."/o/oauth2/v2/auth"
      op.token_endpoint="https://oauth2.googleapis.com/token"
      op.scope="https://www.googleapis.com/auth/gmail.send"
      op.access_type,op.prompt="offline","consent"
   elseif id.provider=="microsoft365" or id.provider=="outlook" then
      local ms="https://login.microsoftonline.com/"
      local base=ms..id.tenant.."/oauth2/v2.0/"
      op.issuer=ms..(id.tenant=="consumers" and "9188040d-6c67-4c5b-b112-36a304b66dad" or id.tenant).."/v2.0"
      op.authorization_endpoint,op.token_endpoint=base.."authorize",base.."token"
      op.scope="https://outlook.office.com/SMTP.Send offline_access"
   end
   return oauth.create(op)
end

local function registration(d,origin,old)
   local p=d.provider
   local id={provider=p,email=d.email,client_id=d.client_id,client_secret=d.client_secret,
             redirect_uri=origin..path(p)}
   if not id.email or #id.email>254 or not id.email:match("^[%w._+%%%-]+@[%w.-]+%.%a+$") then
      return nil,"Enter one email address."
   end
   if not id.client_id or #id.client_id>256 or not id.client_id:match("^[!-~]+$") then
      return nil,"Enter the application client ID."
   end
   if p=="gmail" then
      if not id.client_id:match("^[%w%-]+%.apps%.googleusercontent%.com$") then
         return nil,"Enter the Google web client ID."
      end
      if d.use_login=="true" then
         local login=google(origin)
         if not login or login.client_id~=id.client_id then return nil,"Check the Google Sign-In registration." end
         id.client_secret=login.client_secret
      end
   elseif p=="microsoft365" or p=="outlook" then
      local personal=p=="outlook"
      local tenant=(d.tenant or ""):lower()
      if not personal and (#tenant~=36 or not tenant:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x+$")) then
         return nil,"Enter the Microsoft directory (tenant) ID."
      end
      id.tenant=personal and "consumers" or tenant
      id.server=personal and "smtp-mail.outlook.com" or "smtp.office365.com"
      id.port,id.connsec=587,"starttls"
   elseif p=="custom" then
      local port=math.tointeger(d.port)
      if not d.server or #d.server>253 or not d.server:match("^[%w][%w.-]*%.[%w-]+$") or
         not port or port<1 or port>65535 or
         d.connsec~="tls" and d.connsec~="starttls" then return nil,"Check SMTP host, port and TLS mode." end
      id.server,id.port,id.connsec=d.server,port,d.connsec
      id.issuer,id.scope=d.issuer,d.scope
      id.authorization_endpoint,id.token_endpoint=d.authorization_endpoint,d.token_endpoint
      if not id.scope or #id.scope>1024 then return nil,"Enter the SMTP OAuth scopes." end
   else return nil,"Choose an OAuth mail provider." end
   -- Never forward a saved secret to an edited endpoint or SMTP destination.
   if id.client_secret=="" and old and old.provider==p then
      for k,v in pairs(id) do
         if k~="email" and k~="client_secret" and old[k]~=v then return nil,"Re-enter the client secret." end
      end
      id.client_secret=old.client_secret
   end
   if not id.client_secret or #id.client_secret>512 or not id.client_secret:match("^[!-~]+$") then
      return nil,"Enter the client secret."
   end
   local ok,client=pcall(create,id)
   if not ok then return nil,"Check the OAuth HTTPS URLs, scopes and credentials." end
   return id,client
end

-- A candidate's first record stays in memory until the administrator tests it.
-- Once active, commit both refresh markers and rotated tokens to xcfg.bin.
local function store(id)
   local function write(_,record,revision)
      local old=id.record
      if (old and old.revision or 0)~=revision then return nil,"conflict" end
      if cfg.smtp~=id and (not trial or trial.id~=id) then return nil,"conflict" end
      id.record=record
      if cfg.smtp==id then
         local ok,saved=pcall(save)
         if not ok or not saved then id.record=old return nil,"storage" end
      end
      return true
   end
   local resource=id.provider=="gmail" and upload or id.connsec.."://"..id.server..":"..id.port
   return {account=id.email,resource=resource,save=write,
      load=function() if id.record then return id.record end return nil,"missing" end,
      remove=function(s,n) return write(s,nil,n) end}
end

local function header(v)
   if type(v)=="table" then
      for _,s in ipairs(v) do if type(s)~="string" or s:find("%c") then return false end end
      return true
   end
   return v==nil or type(v)=="string" and not v:find("%c")
end

local function submit(t,msg)
   for _,k in ipairs{"from","to","cc","bcc","replyto","reply-to","subject","charset"} do
      if not header(msg[k]) then return nil,"Invalid email header." end
   end
   local id,grant=t.id,t.grant
   if id.provider~="gmail" then return smtp(id,msg,grant) end
   -- Gmail routes by message headers. Build the unstuffed MIME message once.
   require"socket.mail"
   local source=socket.mailmessage(msg,true)
   local chunks,size={},0
   while true do
      local part,err=source()
      if err then return nil,"Cannot read email content." end
      if not part then break end
      size=size+#part
      if size>65536 or #chunks>=128 then return nil,"Gmail message exceeds the device buffer." end
      chunks[#chunks+1]=part
   end
   local token,err=grant:accessToken()
   if not token then return authorizationError(err) end
   local h <close> = require"httpc".create{persistent=false}
   if not h or not h:timeout(20000) or not h:request{
      url=upload,method="POST",trusted=true,query={uploadType="media"},size=size,
      header={Authorization="Bearer "..token,["Content-Type"]="message/rfc822"}
   } then return nil,"Cannot connect to Gmail. Check the clock and trusted certificates.",true end
   local status
   for _,part in ipairs(chunks) do
      local ok,code=h:write(part)
      if not ok then status=code or "unknown" break end
   end
   status=status or h:status()
   if status==200 then return true end
   if status==401 then return nil,"Reconnect Gmail in Email settings." end
   if status==403 then return nil,"Check Gmail API access and permission to send mail." end
   if type(status)=="number" and status>=400 and status<500 and status~=408 then
      return nil,"Gmail rejected the message (HTTP "..status..")."
   end
   return nil,"Delivery uncertain. Check Gmail Sent before trying again."
end

local function deliver(t,msg)
   mail.busy=true
   local ok,result,err,retry=pcall(submit,t,msg)
   mail.busy=false
   if not ok then return nil,"Cannot send email." end
   return result,err,retry
end

sendAuthorized=function(msg)
   if mail.busy then return nil,"Email is busy.",true end
   if not mail.current then
      local id=cfg.smtp
      local ok,client=pcall(create,id)
      if not ok or not client then return nil,"Check email settings." end
      local grant,e=client:restore(store(id))
      if not grant then client:close() return authorizationError(e) end
      mail.current={id=id,client=client,grant=grant}
   end
   return deliver(mail.current,msg)
end

if action=="send" then mail.send=service.send return service.send end

local function test(id)
   local name=id.provider=="gmail" and "Gmail" or "email"
   return {from=id.email,to=id.email,subject="Xedge "..name.." test",body="Test email from Xedge."}
end

local function cancel(expired)
   if trial and (not expired or expired==trial) then
      trial.timer:cancel()
      if not mail.current or mail.current.client~=trial.client then trial.client:close() end
      trial,mail.mailauth,mail.callback,mail.cancel=nil,nil,nil,nil
   end
end

local function replace(t)
   local ok,err=saveMail(t and t.id)
   if not ok then return nil,err end
   if mail.current then mail.current.client:close() end
   mail.current=t and {id=t.id,client=t.client,grant=t.grant}
   if t then mail.send=service.send end
   cancel()
   return true
end

function service.callback(r)
   if not trial or not setup.admin(r,trial) or r:method()~="GET" or r:url()~=trial.id.redirect_uri then return end
   local t=trial
   local p=r:data()
   if not t.phase and p.start=="1" then
      t.phase="sent"
      if t.client:authorize(r) then return true end
      t.err="Cannot start mail authorization."
   elseif t.phase=="sent" and (p.error or p.code) then
      t.phase="exchanging"
      local grant,why=t.client:callback(r)
      if trial~=t then return end
      if grant then
         if grant:persist(store(t.id)) then
            t.grant=grant
         else t.err="No offline access. Reconnect and allow Xedge to send mail." end
      elseif why=="denied" then t.err="Mail permission was declined."
      elseif why=="credential" then t.err="Check your OAuth client ID and secret."
      else t.err="Mail authorization failed. Check the registration, clock and network." end
   else return end
   t.phase="done"
   return r:sendredirect("/rtl/private/mail.lsp?done=1",false,true)
end

local function configure(r,d)
   if not setup.admin(r) or r:method()~="POST" then return nil,"Sign in as an Xedge administrator first." end
   local origin=oauth._origin(r:url(),true)
   if not origin then return nil,"Open Xedge over HTTPS or http://localhost." end
   local old=cfg.smtp
   if d.action=="connect" then
      if mail.busy then return nil,"Email is busy." end
      local id,client=registration(d,origin,old)
      if not id then return nil,client end
      cancel()
      local t,err=setup.begin(r,"xedgeMail",id,client,cancel)
      if not t then return nil,err end
      trial,t.previous=t,old
      mail.mailauth,mail.callback,mail.cancel=service.mailauth,service.callback,cancel
      return {ticket=t.key}
   end
   if d.action=="disconnect" or d.action=="test" then
      if not old or not old.provider or old.provider~=d.provider or old.email~=d.email then
         return nil,"Reopen Email settings."
      end
      if mail.busy then return nil,"Email is busy." end
      if d.action=="disconnect" then return replace() end
      return sendAuthorized(test(old))
   end
   if not trial or not setup.admin(r,trial) or d.ticket~=trial.key or origin..path(trial.id.provider)~=trial.id.redirect_uri then
      return nil,"Start a new email connection."
   end
   local t=trial
   if t.busy then return nil,"An email test is in progress." end
   if d.action=="cancel" then cancel() return true end
   if d.action=="result" then
      if t.err then cancel() return nil,t.err end
      return {ready=t.grant~=nil}
   end
   if d.action~="save" or not t.grant or t.previous~=cfg.smtp or d.email~=t.id.email or d.provider~=t.id.provider then
      return nil,"Reconnect the email account."
   end
   if mail.busy then return nil,"Email is busy." end
   if not t.accepted then
      t.busy=true
      local sent,err=deliver(t,test(t.id))
      t.busy=false
      if not sent then return nil,err end
      t.accepted=true -- A storage retry must not submit the same message again.
   end
   if trial~=t or not setup.admin(r,t) or t.previous~=cfg.smtp then
      return nil,"Test sent but settings changed. Reopen Email."
   end
   if replace(t) then return true end
   return nil,"Test accepted but settings were not saved. Retry to save without sending again."
end

function service.mailauth(r,d)
   local result,err=configure(r,d)
   r:json{ok=not not result,err=err,data=type(result)=="table" and result or nil}
end

return service.mailauth
