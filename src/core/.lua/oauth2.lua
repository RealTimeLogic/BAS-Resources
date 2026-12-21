-- OAuth 2.0 authorization code client and protected resource server.
-- The host owns routes and grants. An access token is not a login identity.
local httpc=require"httpc"
local weak={__mode="k"}
local invalid="invalid_response"

local function text(s)
   return type(s)=="string" and s~="" and not s:find("%c")
end

-- Fixed, query-free endpoints. Only a localhost callback may use HTTP.
local function origin(s,callback)
   if not text(s) or #s>2048 or s:find("[ %?#\\]") then return end
   local scheme,host,port,path=s:match("^(https?)://(%w[%w.-]*)(:?%d*)(.*)$")
   local n=port and tonumber(port:sub(2))
   if host and #host<=253 and not host:find("[.-]$") and not host:find("%.%.") and
          not host:find("%-%.") and not host:find("%.%-") and
          (scheme=="https" or callback and host=="localhost") and
          (path=="" or path:sub(1,1)=="/") and
          (port=="" or n and n>=1 and n<=65535) then
      return scheme.."://"..host..port
   end
end

local function scopes(s,asSet)
   if s==nil or s=="" then return asSet and {} or "" end
   if type(s)~="string" or s:find('[^ -~]') or s:find('["\\]') or
      s:find("^ ") or s:find(" $") or s:find("  ") then return end
   local set,list={},{}
   for name in s:gmatch("%S+") do
      if set[name] then return end
      set[name]=true
      list[#list+1]=name
   end
   if asSet then return set end
   table.sort(list)
   return table.concat(list," "),set.openid
end

local function encode(s)
   return (s:gsub("[^%w*._-]",function(c) return ("%%%02X"):format(c:byte()) end))
end

local function random()
   return ba.b64urlencode(ba.rndbs(32))
end

local function pkce(oidc)
   local state,verifier=random(),random()
   return state,verifier,ba.b64urlencode(ba.crypto.hash"sha256"(verifier)(true)),oidc and random()
end

local function failure(e)
   if e=="timeout" then return nil,e end
   if type(e)=="string" and (e:match("^ssl") or e=="nottrusted") then return nil,"tls" end
   return nil,"network"
end

local function expired(t,life)
   local age=os.time()-t.time
   return age<0 or life and (age>=life or ((ba.clock()-t.start)&0xffffffff)/1000>=life)
end

local function pending(session)
   local p=session._oauth2Pending
   if not p then p=setmetatable({},weak) session._oauth2Pending=p end
   return p
end

local function positive(n)
   return type(n)=="number" and n>0 and math.tointeger(n)==n
end

local function makeExchange(shark,oidc,active)
   -- Use native httpc so a redirect can never replay a credential.
   local function exchange(url,body,limit,renew)
      local h <close> = httpc.create{shark=shark,persistent=false}
      if not h then return nil,"network" end
      local start=ba.clock()
      local function budget()
         local left=20000-((ba.clock()-start)&0xffffffff)
         return active() and not (renew and renew.closed) and left>0 and h:timeout(left)
      end
      if not budget() then return nil,"timeout" end
      local header={Accept="application/json"}
      if body then header["Content-Type"]="application/x-www-form-urlencoded" end
      local ok,e=h:request{url=url,method=body and "POST" or "GET",size=body and #body,
                           trusted=true,header=header}
      if not ok then return failure(e) end
      if body then
         if not budget() then return nil,"timeout" end
         if renew then renew.sent=true end -- even a failed write can be partial
         ok,e=h:write(body)
         if not ok then return failure(e) end
      end
      if not budget() then return nil,"timeout" end
      local status,err=h:status()
      if not status then return failure(err) end
      if status~=200 and (not body or status~=400 and status~=401 and
         not (renew and (status==429 or status==503))) then return nil,"provider" end
      local parts,left={},limit or 32768
      repeat
         if not budget() then return nil,"timeout" end
         local data,why=h:read(math.min(2048,left+1))
         if why then return failure(why) end
         if not data then break end
         left=left-#data
         if left<0 then return nil,"oversized" end
         parts[#parts+1]=data
      until false
      if not budget() then return nil,"timeout" end
      local t,extra=ba.json.decode(table.concat(parts),true,8)
      if type(t)~="table" or extra then return nil,invalid end
      if status~=200 or t.error~=nil then
         if oidc and oidc.errors and body and status~=200 then return oidc.errors(t) end
         if renew and status~=200 and not t.access_token and not t.refresh_token and
            (t.error=="invalid_client" or t.error=="temporarily_unavailable") then renew.sent=nil end
         return nil,t.error=="invalid_client" and "credential" or "provider"
      end
      if not body then return t,h:header("Cache-Control"),h:header("Age") end
      local token,life=t.access_token,t.expires_in
      if type(token)~="string" or type(t.token_type)~="string" or
         t.token_type:lower()~="bearer" then return nil,invalid end
      if #token>16384 then return nil,"oversized" end
      if not token:match("^[%w._~+/-]+=*$") or life~=nil and not positive(life) then return nil,invalid end
      return t
   end

   return exchange
end

-- OIDC supplies private discovery and verification functions. Plain OAuth
-- never loads a JWT verifier, creates a timer or exposes the token response.
local function create(op,oidc)
   assert(type(op)=="table" and text(op.client_id) and text(op.client_secret),
          "OAuth client credentials required")
   local issuer,redirect=op.issuer,op.redirect_uri
   local auth,endpoint=op.authorization_endpoint,op.token_endpoint
   assert(origin(issuer) and origin(redirect,true),"Invalid OAuth URL")
   if oidc then assert(auth==nil and endpoint==nil,"OIDC uses discovery")
   else assert(origin(auth) and origin(endpoint),"Invalid OAuth endpoint") end
   local scope=op.scope
   if oidc and scope==nil then scope="openid" end
   local wanted,openid=scopes(scope)
   assert(wanted and openid==(oidc and true) and scope~="","Invalid OAuth scope")
   assert(op.access_type==nil or not oidc and op.access_type=="offline","Invalid access_type")
   assert(op.prompt==nil or not oidc and op.prompt=="consent","Invalid OAuth prompt")
   local id,shark=op.client_id,op.shark
   assert(shark==nil or type(shark)=="userdata","Invalid shark")
   local registration="&client_id="..encode(id)
   local common=registration.."&redirect_uri="..encode(redirect)
   local query="?response_type=code"..common..(scope and "&scope="..encode(scope) or "")..
      (op.access_type and "&access_type=offline" or "")..
      (op.prompt and "&prompt=consent" or "").."&code_challenge_method=S256"
   local form="grant_type=authorization_code"..common.."&client_secret="
   local secret=encode(op.client_secret)
   -- A fresh key invalidates pending redirects after a credential change.
   local owner,grant={}
   local client={}

   local exchange=makeExchange(shark,oidc,function() return owner end)

   local function begin(req,candidate)
      if not owner then return nil,"closed" end
      local generation=owner
      local provider=oidc and oidc.ready()
      if owner~=generation then return nil,"closed" end
      if oidc and not provider then return nil,"starting" end
      local ok,state,verifier,challenge,nonce=pcall(pkce,oidc)
      if not ok then return nil,"crypto" end
      local session=req:session(true)
      if not session then return nil,"invalid_state" end
      local attempts=pending(session)
      attempts[owner]={state=state,verifier=verifier,time=os.time(),start=ba.clock(),
         nonce=nonce,candidate=candidate,endpoint=provider and provider.token_endpoint or endpoint,
         requireIss=provider and provider.authorization_response_iss_parameter_supported}
      local url=(auth or provider.authorization_endpoint)..query.."&state="..state..
         "&code_challenge="..challenge..(nonce and "&nonce="..nonce or "")
      if req:sendredirect(url,false,true) then
         return true
      end
      attempts[owner]=nil
      return nil,"network"
   end

   function client:authorize(req) return begin(req) end

   local function callback(self,req)
      if not owner then return nil,"closed" end
      local generation=owner
      local session=req:session()
      local pending=session and session._oauth2Pending
      local tx=pending and pending[owner]
      if not tx or not tx.state or req:method()~="GET" or req:url()~=redirect then return nil,"invalid_state" end
      local p={}
      for k,v in req:datapairs() do
         if k=="state" or k=="iss" or k=="code" or k=="error" then
            if p[k] then return nil,invalid end
            p[k]=v
         end
      end
      if p.state~=tx.state then return nil,"invalid_state" end
      pending[owner]=nil -- consume before any operation that may yield
      if expired(tx,600) then return nil,"expired" end
      if (p.iss or tx.requireIss) and p.iss~=issuer or p.code and p.error then return nil,invalid end
      if text(p.error) then return nil,"denied" end
      if not text(p.code) then return nil,invalid end
      if #p.code>8192 then return nil,"oversized" end
      local now,start=os.time(),ba.clock()
      local provider=oidc and oidc.ready()
      if owner~=generation then return nil,"closed" end
      if oidc and (not provider or provider.token_endpoint~=tx.endpoint) then return nil,"invalid_state" end
      local value=tx.candidate and encode(tx.candidate.secret) or secret
      local t,e,codes=exchange(tx.endpoint,form..value.."&code="..encode(p.code).."&code_verifier="..tx.verifier)
      if owner~=generation then return nil,"closed" end
      if not t then
         if codes then return nil,e,codes end
         return nil,e
      end
      if oidc then
         local h,claims=oidc.verify(t,tx.nonce,provider)
         if owner~=generation then return nil,"closed" end
         if h and tx.candidate then return h,claims,tx.candidate end
         return h,claims
      end
      return grant(t,now,start)
   end

   function client:close()
      owner,secret,shark=nil,nil,nil
      return true
   end

   if oidc then
      client.login=callback
      oidc.get,oidc.begin=exchange,begin
      -- A recovery form and a redirect occupy the same per-client session
      -- slot. A new sign-in, activation or close invalidates the old form.
      function oidc.recovery(req,previous)
         local session=req:session()
         local ok,token=pcall(random)
         if owner and session and ok then
            local t=previous or {time=os.time(),start=ba.clock()}
            t.token=token
            pending(session)[owner]=t
            return token
         end
      end
      function oidc.redeem(req,token)
         local session=req:session()
         local tx=session and session._oauth2Pending
         local t=tx and tx[owner]
         if t and token and t.token==token and req:method()=="POST" and not expired(t,600) then
            tx[owner]=nil
            return t
         end
      end
      function oidc.activate(value)
         owner,secret={},encode(value)
      end
   else
      client.callback=callback
      local function refresh(t)
         return exchange(endpoint,"grant_type=refresh_token"..registration..
            "&client_secret="..secret.."&refresh_token="..encode(t.refresh_token),nil,t)
      end
      grant=require"oauth2/_grant"(client,issuer,id,wanted,refresh,text,positive,expired,scopes)
   end

   return client
end

return {create=function(op) return create(op) end,
        createResourceServer=function(op)
           return require"oauth2/_resource"(op,origin,scopes,makeExchange)
        end,
        _create=create,_origin=origin,_positive=positive,_random=random,_expired=expired}
