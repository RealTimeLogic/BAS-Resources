-- Plain OAuth grants. An OIDC sign-in never loads renewal or storage code.
local invalid="invalid_response"

local function refreshToken(s)
   return type(s)=="string" and #s<=16384 and s:match("^[!-~]+$")
end

-- Each protected slot has one host-owned handle per generation. Neither
-- the slot nor its owner should keep an abandoned application alive.
local owners=setmetatable({},{__mode="kv"})

local function operation(s,name,...)
   local ok,v,e=pcall(s[name],s,...)
   if ok then
      if name=="load" and type(v)=="table" or name~="load" and v==true then return v end
      if v==nil and (e=="conflict" or name~="save" and e=="missing") then return nil,e end
   end
   return nil,"storage"
end

return function(client,issuer,id,wanted,refresh,text,positive,expired,scopes)
   local grants=setmetatable({},{__mode="k"})
   local function checkStore(s)
      assert(type(s)=="table" and text(s.resource) and text(s.account) and
         type(s.load)=="function" and type(s.save)=="function" and type(s.remove)=="function",
         "Invalid OAuth store")
   end

   -- Share response validation with the initial code exchange. Never keep
   -- the provider response or an access token in the durable record.
   local function accept(t,r,now,start)
      local rt,ttl=r.refresh_token,r.refresh_token_expires_in
      -- A provider can omit offline_access from the access token's scopes.
      if r.scope~=nil then
         local got=scopes(r.scope)
         if got~=wanted and not (got and (rt or t.refresh_token) and
            scopes(got.." offline_access")==wanted) then return nil,"scope" end
      end
      if rt~=nil and not refreshToken(rt) then return nil,invalid end
      if ttl~=nil then
         if not (rt or t.refresh_token) or not positive(ttl) or ttl>math.maxinteger-now then return nil,invalid end
         t.refresh_expires_at=now+ttl
      end
      t.refresh_token=rt or t.refresh_token
      t.token,t.life,t.time,t.start=r.access_token,r.expires_in,now,start
      return true
   end

   local function load(s)
      local r,e=operation(s,"load")
      if not r then return nil,e end
      if r.version~=1 or not positive(r.revision) or not refreshToken(r.refresh_token) or
         r.refresh_expires_at~=nil and not positive(r.refresh_expires_at) or
         r.state~="ready" and r.state~="refreshing" then return nil,"storage" end
      if r.issuer~=issuer or r.client_id~=id or r.scope~=wanted or
         r.resource~=s.resource or r.account~=s.account then return nil,"conflict" end
      return r
   end

   local function changed(t)
      local s=t.store
      return s and (t.account~=s.account or t.resource~=s.resource)
   end

   local function save(t,state)
      local s,n=t.store,t.revision
      if not s then return true end
      if n>=math.maxinteger or state=="refreshing" and n==math.maxinteger-1 then return nil,"storage" end
      if changed(t) then return nil,"conflict" end
      local ok,e=operation(s,"save",{version=1,revision=n+1,state=state,issuer=issuer,client_id=id,
         scope=wanted,account=t.account,resource=t.resource,refresh_token=t.refresh_token,
         refresh_expires_at=t.refresh_expires_at},n)
      if not grants or t.closed then return nil,"closed" end
      if ok then t.revision=n+1 end
      return ok,e
   end

   local function close(g)
      local t=grants and grants[g]
      if t then t.closed,grants[g]=true,nil end
      return true
   end

   local function bind(g,s)
      local old=owners[s]
      if old then old:close() end
      owners[s]=g
   end

   local function persist(g,s,n)
      checkStore(s)
      if n==nil then n=0 end
      assert(n==0 or positive(n),"Invalid OAuth revision")
      local t=grants and grants[g]
      if not t then return nil,"closed" end
      if t.busy then return nil,"busy" end
      if t.error then return nil,t.error end
      if t.store then return nil,"conflict" end
      if not t.refresh_token or t.refresh_expires_at and t.refresh_expires_at<=os.time() then
         return nil,"reauthorize"
      end
      t.busy,t.store,t.account,t.resource,t.revision=true,s,s.account,s.resource,math.tointeger(n)
      local r,e=load(s)
      if not grants or t.closed then return nil,"closed" end
      local ok
      if r and r.revision==n or not r and e=="missing" and n==0 then
         ok,e=save(t,"ready")
      elseif r or e=="missing" then e="conflict" end
      if not ok then close(g) return nil,e end
      bind(g,s)
      t.busy=nil
      return true
   end

   local function forget(g)
      local t=grants and grants[g]
      if not t then return nil,"closed" end
      -- A candidate awaiting its first commit does not own the previous record.
      if t.store and owners[t.store]~=g then return nil,"busy" end
      close(g)
      if changed(t) then return nil,"conflict" end
      if not t.store then return true end
      local ok,e=operation(t.store,"remove",t.revision)
      if ok or e=="missing" then return true end
      return nil,e
   end

   local function usable(t)
      local life=t.life
      if life and t.refresh_token then life=life-math.min(60,life/10) end
      return t.token and not expired(t,life)
   end

   local function renew(t)
      if not t.pending then
         local ok,err=save(t,"refreshing")
         if not ok then return nil,err end
         local now,start=os.time(),ba.clock()
         local r,e=refresh(t)
         if not grants or t.closed then return nil,"closed" end
         if r and accept(t,r,now,start) then
            t.delay=nil
         elseif t.sent then
            -- Rotation may have consumed the old token. Leave the durable
            -- marker in place so a restart cannot replay it either.
            return nil,"reauthorize"
         elseif e=="credential" then t.error=e
         else
            t.delay=math.min(60000,(t.delay or 500)*2)
            t.start,t.retry=ba.clock(),e
         end
         t.sent=nil
      end
      local ok,e=save(t,"ready")
      if not ok then t.pending=true return nil,e end
      t.pending=nil
      if t.error then return nil,t.error end
      if t.retry then e,t.retry=t.retry,nil return nil,e end
      if changed(t) then return nil,"conflict" end
      if t.refresh_expires_at and t.refresh_expires_at<=os.time() then return nil,"reauthorize" end
      if usable(t) then return t.token end
      return nil,"expired"
   end

   local function accessToken(g)
      local t=grants and grants[g]
      if not t then return nil,"closed" end
      if t.busy then return nil,"busy" end
      if t.error and not t.pending then return nil,t.error end
      if changed(t) then close(g) return nil,"conflict" end
      if t.refresh_expires_at and t.refresh_expires_at<=os.time() then
         t.error,t.token,t.refresh_token,t.pending="reauthorize",nil,nil,nil
         return nil,t.error
      end
      if not t.pending then
         if usable(t) then return t.token end
         if not t.refresh_token then close(g) return nil,"expired" end
         if os.time()<(t.time or 1577836800) then return nil,"clock" end
         if t.delay and ((ba.clock()-t.start)&0xffffffff)<t.delay then return nil,"busy" end
         t.token=nil
      end
      t.busy=true
      local token,e=renew(t)
      t.busy=nil
      if e=="reauthorize" or e=="conflict" then
         t.error,t.token,t.refresh_token,t.pending=e,nil,nil,nil
      end
      return token,e
   end

   local function grant(t)
      local g={accessToken=accessToken,persist=persist,forget=forget,close=close}
      grants[g]=t
      return g
   end

   function client:restore(s)
      checkStore(s)
      if not grants then return nil,"closed" end
      local r,e=load(s)
      if not grants then return nil,"closed" end
      if not r then return nil,e end
      if r.state~="ready" or r.refresh_expires_at and r.refresh_expires_at<=os.time() then
         return nil,"reauthorize"
      end
      local t={store=s,account=r.account,resource=r.resource,revision=math.tointeger(r.revision),
         refresh_token=r.refresh_token,refresh_expires_at=r.refresh_expires_at}
      local g=grant(t)
      bind(g,s)
      return g
   end

   local closeClient=client.close
   function client:close()
      grants=nil
      return closeClient(self)
   end

   return function(r,now,start)
      local t={}
      local ok,e=accept(t,r,now,start)
      if not ok then return nil,e end
      return grant(t)
   end
end
