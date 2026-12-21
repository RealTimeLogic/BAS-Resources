-- OpenID Connect authorization code flow. Only the host can grant local access.
local oauth=require"oauth2"
local invalid="invalid_identity"
local verify=require"oauth2/_verify"
local contains,name,timestamp=verify.contains,verify.name,oauth._positive

local function create(op,mode)
   local client=oauth._create(op,mode)
   local issuer,id=op.issuer,op.client_id
   local origins={[oauth._origin(issuer)]=true}
   for _,s in ipairs(op.trusted_origins or {}) do
      assert(oauth._origin(s)==s,"Invalid OIDC origin")
      origins[s]=true
   end
   local discovery=issuer:gsub("/$","").."/.well-known/openid-configuration"
   local function provider()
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
      local ttl=verify.lifetime(control,age)
      if ttl<0 then return end
      return {jwks_uri=m.jwks_uri,ttl=ttl,token_endpoint=m.token_endpoint,
         authorization_endpoint=m.authorization_endpoint,
         authorization_response_iss_parameter_supported=m.authorization_response_iss_parameter_supported}
   end

   local decode,err=verify.start(issuer,mode,provider,function(typ)
      return typ==nil or typ=="JWT"
   end)
   if not decode then client:close() return nil,err end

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
      mode.close()
      return close(self)
   end
   return client
end

return {create=function(op) return create(op,{}) end,_create=create}
