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
   local id,shark=op.client_id,op.shark
   assert(shark==nil or type(shark)=="userdata","Invalid shark")
   local registration="&client_id="..encode(id)
   local common=registration.."&redirect_uri="..encode(redirect)
   local query="?response_type=code"..common..(scope and "&scope="..encode(scope) or "")..
      (op.access_type and "&access_type=offline" or "").."&code_challenge_method=S256"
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
      if not tx or req:method()~="GET" or req:url()~=redirect then return nil,"invalid_state" end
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

local day=86400
local cooldown=setmetatable({},{__mode="v"})

local function contains(list,value)
   if type(list)=="table" then
      for _,v in ipairs(list) do if v==value then return true end end
   end
end

local function name(v)
   return type(v)=="string" and #v>0 and #v<=255 and not v:find("%c")
end

local function binary(s)
   if type(s)=="string" and s:match("^[%w_-]+$") then
      local bytes=ba.b64decode(s)
      if bytes and ba.b64urlencode(bytes)==s then return bytes end
   end
end

local function publicKeys(set)
   local list=set and set.keys
   if type(list)~="table" or #list>32 then return end
   local keys,seen={},{}
   for _,k in ipairs(list) do
      if type(k)~="table" then return end
      local id=k.kid
      if id~=nil then
         if not name(id) or seen[id] then return end
         seen[id]=true
         if k.kty=="RSA" and (k.use==nil or k.use=="sig") and
            (k.alg==nil or k.alg=="RS256") and not k.d and
            (k.key_ops==nil or contains(k.key_ops,"verify") and #k.key_ops==1) then
            local n,e=binary(k.n),binary(k.e)
            if not n or #n<256 or #n>512 or n:byte()<128 or n:byte(-1)%2==0 or
               not e or #e<3 or #e>4 or e:byte()==0 or e:byte(-1)%2==0 then return end
            keys[id]={n=n,e=e}
         end
      end
   end
   if next(keys) then return keys end
end

local function lifetime(control,age)
   local s=(control or ""):lower()
   local seconds=tonumber(s:match('max%-age%s*=%s*"?(%d+)')) or 2*day
   local left=math.min(seconds,2*day)-math.max(0,tonumber(age) or 0)
   if left<0 or left==0 and seconds>0 then return -1 end
   if s:find("no%-store") or s:find("no%-cache") then return 0 end
   return left
end

-- OAuth and OIDC share the bounded key cache implementation and RS256 verification.
-- Each instance owns its own timer, HTTP policy, key set and token type.
local function startVerifier(issuer,mode,provider,validType)
   local gate=cooldown[issuer] or {}
   cooldown[issuer]=gate
   local cache,timer,busy
   local retry=60
   local function load()
      local meta=provider()
      if not meta then return end
      local now,start=os.time(),ba.clock()
      local set,cc,age=mode.get(meta.jwks_uri,nil,65536)
      local keys=publicKeys(set)
      local ttl=math.min(meta.ttl,lifetime(cc,age))
      if not keys or ttl<0 then return end
      meta.time,meta.start,meta.keys,meta.ttl=now,start,keys,ttl
      return meta
   end

   -- Publish a complete snapshot only. A failed refresh cannot extend its life.
   local function refresh()
      if not timer then return end
      local ok,nextSet=pcall(load)
      busy=false
      if not timer then return end
      local delay=retry
      if ok and nextSet then
         -- false means fetch on demand. Never retain a no-store/no-cache response.
         cache=nextSet.ttl>0 and nextSet
         retry=60
         delay=cache and math.max(1,cache.ttl//2) or day
      else
         if not cache then cache=nil end
         retry=math.min(3600,2*retry)
      end
      if not timer:reset(delay*1000) then cache=nil end
      if mode.check then mode.check() end
      if timer and cache~=nil and ok then return nextSet end
   end

   function mode.ready()
      if cache and expired(cache,cache.ttl) then cache=nil end
      if cache==false and not busy then
         busy=true
         return refresh()
      end
      return cache
   end

   local function decode(token,current)
      if not timer then return nil,"closed" end
      if type(token)~="string" or #token>16384 then return nil,"invalid_identity" end
      local a,b,c=token:match("^([^.]+)%.([^.]+)%.([^.]+)$")
      local raw=binary(a)
      if not raw then return nil,"invalid_identity" end
      local h,more=ba.json.decode(raw,true,8)
      if type(h)~="table" or more or h.alg~="RS256" or not name(h.kid) or h.crit~=nil or h.b64~=nil or
         not validType(h.typ) then return nil,"invalid_identity" end
      local payload,sig=binary(b),binary(c)
      if not payload or not sig then return nil,"invalid_identity" end
      -- BAS can decode several adjacent JSON documents. A JWT carries one.
      local p,extra=ba.json.decode(payload,true,8)
      if type(p)~="table" or extra then return nil,"invalid_identity" end
      -- Reject malformed tokens before a no-cache key lookup can block.
      current=current or mode.ready()
      if not current then return nil,"starting" end
      local key=current.keys[h.kid]
      if not key and current.ttl>0 and not busy and (not gate.time or expired(gate,300)) then
         gate.time,gate.start,busy=os.time(),ba.clock(),true
         refresh()
         current=mode.ready()
         key=current and current.keys[h.kid]
      end
      if not key or #sig~=#key.n then return nil,"invalid_identity" end
      -- The algorithm and both JSON objects were checked above. Verify
      -- the original signed bytes without decoding a second copy of each.
      local digest=ba.crypto.hash"sha256"(a.."."..b)(true)
      local called,ok=pcall(ba.crypto.verify,sig,digest,key)
      if not called or ok~=true then return nil,"invalid_identity" end
      return h,p
   end

   function mode.decode(token) return decode(token) end
   function mode.close()
      if timer then timer:cancel() end
      timer,cache=nil,nil
   end

   timer=ba.timer(function()
      if not busy then
         busy=true
         if not ba.thread.run(refresh) then busy=false end
      end
      return true
   end)
   if not timer:set(60000,false,true) then mode.close() return nil,"busy" end
   return decode
end

-- RFC 9068 access tokens have a separate type and audience from OIDC ID tokens.
local function accessType(typ)
   if type(typ)~="string" then return false end
   typ=typ:lower()
   return typ=="at+jwt" or typ=="application/at+jwt"
end

local function validAudience(aud,resource)
   if type(aud)=="string" then return aud==resource end
   if type(aud)~="table" then return false end
   local found=false
   for _,v in ipairs(aud) do
      if type(v)~="string" then return false end
      if v==resource then found=true end
   end
   return found
end

local function validAccess(p,issuer,resource,now)
   return p.iss==issuer and validAudience(p.aud,resource) and
      name(p.sub) and name(p.client_id) and name(p.jti) and p.cnf==nil and
      positive(p.iat) and p.iat<=now+60 and positive(p.exp) and
      p.exp>p.iat and now<p.exp and
      (p.nbf==nil or positive(p.nbf) and p.nbf<=now and p.nbf<p.exp)
end

-- Publish only this resource's document. Other applications and ACME may
-- install independent .well-known handlers on the same server.
local function metadata(relative,document)
   local directory=ba.create.dir(".well-known",1)
   directory:setfunc(function(_ENV,path)
      if path~=relative then return false end
      if request:method()~="GET" then
         response:setstatus(405)
         response:setheader("Allow","GET")
         response:setheader("Content-Length","0")
      else
         response:setcontenttype("application/json")
         response:setheader("Access-Control-Allow-Origin","*")
         response:setcontentlength(#document)
         response:send(document)
      end
      return true
   end)
   return directory
end

local function createResourceServer(op)
   assert(type(op)=="table","OAuth resource options required")
   local issuer,resource,uri=op.issuer,op.resource,op.jwks_uri
   local host=origin(resource)
   assert(host and origin(issuer) and origin(uri),"Invalid OAuth HTTPS URL")
   assert(op.shark==nil or type(op.shark)=="userdata","Invalid shark")
   local path=resource:sub(#host+1)
   assert(not resource:find('[^%w%.:/_~-]') and not path:find("//",1,true) and
          not path:find("/%.%.?/") and not path:find("/%.%.?$") and
          (path=="" or path:sub(-1)~="/"),"Invalid canonical resource URL")
   local scope=scopes(type(op.scope)=="string" and #op.scope<=1024 and op.scope)
   assert(scope and #scope>0,"Invalid resource scope")
   local required={}
   for value in scope:gmatch("%S+") do required[#required+1]=value end

   local relative="oauth-protected-resource"..path
   local url=host.."/.well-known/"..relative
   local directory=metadata(relative,assert(ba.json.encode{
      resource=resource, authorization_servers={issuer},
      scopes_supported=required, bearer_methods_supported={"header"}
   }))
   local challenge='Bearer resource_metadata="'..url..'", scope="'..scope..'"'
   local active=true
   local mode={get=makeExchange(op.shark,nil,function() return active end)}
   -- Both issuer and key URL are operator configuration, never token fields.
   local function provider()
      return {jwks_uri=uri,ttl=day*2}
   end
   local ok,err=startVerifier(issuer,mode,provider,accessType)
   if not ok then return nil,err end
   ok,err=directory:insert()
   if not ok then mode.close() return nil,err end

   local function authenticate(cmd)
      if not active then return nil,503 end
      if not cmd:issecure() then return nil,403 end
      local field=cmd:header("Authorization")
      if not field then return nil,401,challenge end
      if #field>16400 then return nil,401,challenge..', error="invalid_token"' end
      local scheme,token=field:match("^(%a+) +([^%s,]+)$")
      if not scheme or scheme:lower()~="bearer" then
         return nil,400,challenge..', error="invalid_request"'
      end
      local h,p=mode.decode(token)
      local now=os.time()
      if not active or p=="starting" or now<1577836800 then return nil,503 end
      if not h or not validAccess(p,issuer,resource,now) then
         return nil,401,challenge..', error="invalid_token"'
      end
      local granted=type(p.scope)=="string" and #p.scope<=4096 and scopes(p.scope,true)
      for _,value in ipairs(required) do
         if not granted or not granted[value] then
            return nil,403,challenge..', error="insufficient_scope"'
         end
      end
      return {issuer=issuer,subject=p.sub,clientId=p.client_id,scopes=granted}
   end

   local function close()
      if active then
         active=false
         mode.close()
         directory:unlink()
      end
   end
   return {authenticate=authenticate,close=close}
end

return {create=function(op) return create(op) end,createResourceServer=createResourceServer,
        _create=create,_origin=origin,_positive=positive,_random=random,_expired=expired,
        _pending=pending,_startVerifier=startVerifier,_contains=contains,_name=name,_lifetime=lifetime}
