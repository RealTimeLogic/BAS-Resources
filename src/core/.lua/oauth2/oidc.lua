-- OpenID Connect authorization code flow. Only the host can grant local access.
local oauth=require"oauth2"
local invalid="invalid_identity"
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

local timestamp=oauth._positive

local function create(op,mode)
   local client=oauth._create(op,mode)
   local issuer,id=op.issuer,op.client_id
   local origins={[oauth._origin(issuer)]=true}
   for _,s in ipairs(op.trusted_origins or {}) do
      assert(oauth._origin(s)==s,"Invalid OIDC origin")
      origins[s]=true
   end
   local discovery=issuer:gsub("/$","").."/.well-known/openid-configuration"
   local gate=cooldown[issuer] or {}
   cooldown[issuer]=gate
   local cache,timer,busy
   local retry=60
   local function load()
      local m,control,age=mode.get(discovery)
      if not m or m.issuer~=issuer or not origins[oauth._origin(m.authorization_endpoint)] or
         not origins[oauth._origin(m.token_endpoint)] or not origins[oauth._origin(m.jwks_uri)] or
         not contains(m.response_types_supported,"code") or
         not contains(m.token_endpoint_auth_methods_supported,"client_secret_post") or
         not contains(m.id_token_signing_alg_values_supported,"RS256") or
         m.code_challenge_methods_supported~=nil and not contains(m.code_challenge_methods_supported,"S256") or
         m.response_modes_supported~=nil and not contains(m.response_modes_supported,"query") or
         m.authorization_response_iss_parameter_supported~=nil and
         type(m.authorization_response_iss_parameter_supported)~="boolean" then return end
      local ttl=lifetime(control,age)
      if ttl<0 then return end
      local now,start=os.time(),ba.clock()
      local set,cc,a=mode.get(m.jwks_uri,nil,65536)
      local keys=publicKeys(set)
      if not keys then return end
      ttl=math.min(ttl,lifetime(cc,a))
      if ttl<0 then return end
      return {time=now,start=start,ttl=ttl,keys=keys,token_endpoint=m.token_endpoint,
         authorization_endpoint=m.authorization_endpoint,
         authorization_response_iss_parameter_supported=m.authorization_response_iss_parameter_supported}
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
      if cache and oauth._expired(cache,cache.ttl) then cache=nil end
      if cache==false and not busy then
         busy=true
         return refresh()
      end
      return cache
   end

   local function decode(token,current)
      if not timer then return nil,"closed" end
      current=current or mode.ready()
      if not current then return nil,"starting" end
      if type(token)~="string" or #token>16384 then return nil,invalid end
      local a,b,c=token:match("^([^.]+)%.([^.]+)%.([^.]+)$")
      local raw=binary(a)
      if not raw then return nil,invalid end
      local h,more=ba.json.decode(raw,true,8)
      if type(h)~="table" or more or h.alg~="RS256" or not name(h.kid) or h.crit~=nil or h.b64~=nil or
         h.typ~=nil and h.typ~="JWT" then return nil,invalid end
      local payload,sig=binary(b),binary(c)
      if not payload or not sig then return nil,invalid end
      -- BAS can decode several adjacent JSON documents. A JWT carries one.
      local p,extra=ba.json.decode(payload,true,8)
      if type(p)~="table" or extra then return nil,invalid end
      local key=current.keys[h.kid]
      if not key and current.ttl>0 and not busy and (not gate.time or oauth._expired(gate,300)) then
         gate.time,gate.start,busy=os.time(),ba.clock(),true
         refresh()
         current=mode.ready()
         key=current and current.keys[h.kid]
      end
      if not key or #sig~=#key.n then return nil,invalid end
      -- The algorithm and both JSON objects were checked above. Verify
      -- the original signed bytes without decoding a second copy of each.
      local digest=ba.crypto.hash"sha256"(a.."."..b)(true)
      local called,ok=pcall(ba.crypto.verify,sig,digest,key)
      if not called or ok~=true then return nil,invalid end
      return h,p
   end

   function mode.decode(token) return decode(token) end

   function mode.verify(response,nonce,provider)
      local h,p=decode(response.id_token,provider.ttl==0 and provider)
      if not h then return nil,p end
      local now=os.time()
      if now<1577836800 then return nil,"clock" end
      local aud=p.aud
      if type(aud)=="table" and #aud==1 then aud=aud[1] end
      if p.iss~=issuer or not name(p.sub) or p.sub:find("[^ -~]") or aud~=id or p.azp~=nil and p.azp~=id or
         p.nonce~=nonce or not timestamp(p.iat) or p.iat>now+120 or
         not timestamp(p.exp) or p.exp<now-120 or p.exp<=p.iat or
         p.nbf~=nil and (not timestamp(p.nbf) or p.nbf>now+120 or p.nbf>=p.exp) or
         mode.accept and not mode.accept(p) then return nil,invalid end
      if p.at_hash~=nil then
         local digest=ba.crypto.hash"sha256"(response.access_token)(true)
         if p.at_hash~=ba.b64urlencode(digest:sub(1,16)) then return nil,invalid end
      end
      return h,p
   end

   local close=client.close
   function client:close()
      if timer then timer:cancel() end
      timer,cache=nil,nil
      return close(self)
   end
   timer=ba.timer(function()
      if not busy then
         busy=true
         if not ba.thread.run(refresh) then busy=false end
      end
      return true
   end)
   if not timer:set(60000,false,true) then client:close() return nil,"busy" end
   return client
end

return {create=function(op) return create(op,{}) end,_create=create}
