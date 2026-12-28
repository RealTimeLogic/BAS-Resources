local b64enc, jenc = ba.b64urlencode, ba.json.encode
local b64dec, jdec = ba.b64decode, ba.json.decode
local function table2B64(t) return b64enc(jenc(t)) end

local function hmacKey(secret)
   return type(secret)=="string" and #secret>0 and not secret:find("-----BEGIN ",1,true)
end

local function shallowCopy(t)
   local newTable = {}
   for k, v in pairs(t) do newTable[k] = v end
   return newTable
end

local function sign(payload, secret, options)
   options = options and shallowCopy(options) or {alg="HS256"}
   options.typ = "JWT"
   if options.kid then options.kid = tostring(options.kid) end
   local signature, err
   local header = table2B64(options)
   payload = type(payload) == "table" and table2B64(payload) or payload
   local data = header .. "." .. payload
   local alg,htype=options.alg:sub(1,2),options.alg:sub(3)
   if "HS" == alg then
      if not hmacKey(secret) then return nil,"Expected an HMAC secret" end
      signature=b64enc(ba.crypto.hash("hmac","sha"..htype, secret)(data)(true))
   else
      local hash = ba.crypto.hash("sha"..htype)(data)(true)
      if "function" == type(secret) then
         signature,err=secret(hash)
      else
         signature,err=ba.crypto.sign(hash, secret)
      end
      if not signature then return nil, err end
      if "ES" == alg then
	 local r, s = ba.crypto.sigparams(signature)
	 if not r or not s then return nil, "Unknown ECDSA signature" end
	 signature = b64enc(r .. s)
      elseif "RS" == alg then
	 signature = b64enc(signature)
      end
   end
   if not signature then
      return nil,"Unsupported algorithm"
   end
   return header .. "." .. payload .. "." .. signature, {
      protected = header,
      payload = payload,
      signature = signature
   }
end

local keyTypes={
   HS256="HMAC", HS384="HMAC", HS512="HMAC",
   RS256="RSA", RS384="RSA", RS512="RSA",
   ES256="SECP256R1", ES384="SECP384R1", ES512="SECP521R1"
}
local widths={ES256=32,ES384=48,ES512=66}

local function decode(s)
   local bytes=b64dec(s)
   if bytes and b64enc(bytes)==s then return bytes end
end

local function verify(jwt, secret, alg, kid)
   if type(jwt)~="string" then return nil,"Invalid JWT format" end
   local a,b,c=jwt:match("^([%w_-]+)%.([%w_-]+)%.([%w_-]+)$")
   if not a then return nil,"Invalid JWT format" end
   -- Select the verifier from trusted application settings only.
   local family=keyTypes[alg]
   if not family then return nil,"Expected a supported JWT algorithm" end
   local raw=decode(a)
   if not raw then return nil,"Invalid JWT header" end
   local header,more=jdec(raw,true,8)
   if type(header)~="table" or more or header.alg~=alg or
      header.crit~=nil or header.b64~=nil then
      return nil,"Invalid JWT header"
   end
   if kid==true then
      if type(secret)~="table" or type(header.kid)~="string" or
         #header.kid==0 or #header.kid>255 or header.kid:find("%c") then
         return nil,"Invalid JWT key identifier"
      end
      secret=rawget(secret,header.kid)
      if not secret then return nil,"Unknown JWT key identifier" end
   elseif kid~=nil and kid~=false then
      return nil,"Invalid JWT key selection"
   end
   local signature=decode(c)
   if not signature or #signature==0 or #signature>65535 then
      return nil,"Invalid signature"
   end
   local data,digest=a.."."..b,"sha"..alg:sub(3)
   local valid,err
   if family=="HMAC" then
      if not hmacKey(secret) then
         return nil,"Expected an HMAC secret"
      end
      local expected=ba.crypto.hash("hmac",digest,secret)(data)(true)
      valid=false
      if #expected==#signature then
         local diff=0
         for i=1,#expected do
            diff=diff | (expected:byte(i) ~ signature:byte(i))
         end
         valid=diff==0
      end
   else
      local width=widths[alg]
      local op={keytype=family}
      if type(secret)=="table" then
         if secret.alg~=nil and secret.alg~=alg then return nil,"Unexpected key algorithm" end
         if width and not (secret.n or secret.e) and type(secret.x)=="string" and
            type(secret.y)=="string" and #secret.x==width and #secret.y==width then
            op.x,op.y=secret.x,secret.y
         elseif not width and not (secret.x or secret.y) and
            type(secret.n)=="string" and type(secret.e)=="string" then
            op.n,op.e=secret.n,secret.e
         else
            return nil,"Unexpected public key type"
         end
      elseif type(secret)~="string" or #secret==0 then
         return nil,"Expected a public key"
      end
      if width then
         if #signature~=2*width then return nil,"Invalid signature" end
         signature=ba.crypto.sigparams(signature:sub(1,width),signature:sub(width+1))
         if not signature then return nil,"Invalid signature" end
      end
      local hash=ba.crypto.hash(digest)(data)(true)
      if type(secret)=="table" then
         valid,err=ba.crypto.verify(signature,hash,op)
      else
         valid,err=ba.crypto.verify(signature,secret,hash,op)
      end
      if valid==nil then return nil,err end
   end
   raw=decode(b)
   if not raw then return nil,"Invalid JWT payload" end
   local payload,extra=jdec(raw,true,32)
   if type(payload)~="table" or extra then return nil,"Invalid JWT payload" end
   return valid,header,payload
end

return {
   sign=sign,
   verify=verify
}
