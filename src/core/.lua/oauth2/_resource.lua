local verify=require"oauth2/_verify"
local oauth=require"oauth2"
local name,positive=verify.name,oauth._positive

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

return function(op,origin,scopes,makeExchange)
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
      return {jwks_uri=uri,ttl=172800}
   end
   local ok,err=verify.start(issuer,mode,provider,accessType)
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
