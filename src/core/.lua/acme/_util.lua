local productionUrl="https://acme-v02.api.letsencrypt.org/directory"
local stagingUrl="https://acme-staging-v02.api.letsencrypt.org/directory"

local function err(code,message,extra)
   local value=extra or {}
   value.code,value.message=code,message or code
   return value
end

local function copy(value)
   if type(value) ~= "table" then return value end
   local result={}
   for name,item in pairs(value) do result[copy(name)]=copy(item) end
   return result
end

local function callback(fn,...)
   if not fn then return end
   local ok,message=pcall(fn,...)
   if not ok and type(trace) == "function" then trace("SharkTrust callback error: ",tostring(message)) end
end

local function reject(fn,code,message,extra)
   local value=err(code,message,extra)
   callback(fn,nil,value)
   return nil,value
end

local function schedule(run,action,done)
   run(function() done(action()) end)
   return true
end

local function isHttps(value)
   return type(value) == "string" and value:match("^https://[^/%s]+") and not value:find("[\r\n#]")
end

local function resolveService(service)
   if type(service) ~= "table" or type(service.production) ~= "boolean" then
      return nil,err("invalid_service","ACME service.production must be true or false")
   end
   if service.productionUrl ~= nil and not isHttps(service.productionUrl) or
      service.stagingUrl ~= nil and not isHttps(service.stagingUrl) then
      return nil,err("invalid_directory_url","ACME directory URLs must use HTTPS")
   end
   local resolved=copy(service)
   resolved.directoryUrl=service.production and (service.productionUrl or productionUrl) or
      (service.stagingUrl or stagingUrl)
   resolved.serviceId=ba.crypto.hash"sha256"(resolved.directoryUrl)(true,"hex")
   return resolved
end

-- Resolve an explicit or compiled zone identity without opening a connection.
local function identity(options,portalOnly)
   if options and (options.portalUrl ~= nil or options.zoneKey ~= nil or
      options.proof ~= nil) then return options end
   local ok,module=pcall(require,"etokengen")
   if not ok then ok,module=pcall(require,"tokengen") end
   if not ok or type(module.proof) ~= "function" then
      return nil,err("sharktrust_not_configured")
   end
   local portal,zoneKey=module.info()
   if portalOnly then return portal end
   local value=options and copy(options) or {}
   value.portalUrl="https://"..portal
   value.zoneKey=(zoneKey:gsub(".",function(c) return string.format("%02x",c:byte()) end))
   value.proof=module.proof
   return value
end

-- Host bootstrap captures the private TPM callbacks before loading the
-- protocol. The engine publishes its factories on this same table later.
local engine,trustedTpm={}
-- Called once by the Mako or Xedge TPM bootstrap before it publishes ba.tpm.
engine.setTPM=function(t)
   local jwtSign=t.jwtSign
   if not jwtSign and t.jwtsign then
      jwtSign=function(name,payload,header) return t.jwtsign(payload,name,header) end
   end
   trustedTpm={jwtSign=jwtSign,keyParams=t.keyParams or t.keyparams,
      createKey=t.createKey or t.createkey,hasKey=t.hasKey or t.haskey,
      createCsr=t.createCsr or t.createcsr}
   engine.setTPM=nil
end

local function keyFunctions(tpm,jwt)
   tpm=trustedTpm or tpm
   local function tpmMethod(name) return tpm and type(tpm[name]) == "function" and tpm[name] or nil end
   local function createNamed(create,name,options)
      local ok,problem=create(name,options)
      -- Existing custom TPM callbacks may return no values on success.
      if ok==false or not ok and problem then
         return nil,type(problem)=="table" and problem or err("key_creation_failed",problem)
      end
      return true
   end
   local function restore(key)
      if type(key) ~= "table" or key.provider ~= "tpm" then return true end
      local has,create=tpmMethod"hasKey",tpmMethod"createKey"
      if has and not has(key.name) then
         if not create then return nil,err("tpm_unavailable") end
         return createNamed(create,key.name,key.options)
      end
      return true
   end
   local function sign(key,payload,header)
      if type(key) == "table" and key.provider == "tpm" then
         local method=tpmMethod"jwtSign"
         if not method then return nil,err("tpm_unavailable") end
         local ok,problem=restore(key)
         if not ok then return nil,problem end
         local a,b=method(key.name,payload,header)
         if not a then return nil,type(b) == "table" and b or err("sign_failed",b) end
         return b or a
      end
      local a,b=jwt.sign(payload,key,header)
      if not a then return nil,type(b) == "table" and b or err("sign_failed",b) end
      return b or a
   end
   local function params(key)
      if type(key) == "table" and key.provider == "tpm" then
         local method=tpmMethod"keyParams"
         if not method then return nil,err("tpm_unavailable") end
         local ok,problem=restore(key)
         if not ok then return nil,problem end
         return method(key.name)
      end
      return ba.crypto.keyparams(key)
   end
   local function createKey(name,options)
      options=options or {}
      local kind=options.type or "ecc"
      if kind ~= "ecc" and kind ~= "rsa" then return nil,err("invalid_key_type") end
      local create,has=tpmMethod"createKey",tpmMethod"hasKey"
      if kind == "ecc" and create then
         local keyOptions={key="ecc",curve=options.curve or "SECP384R1"}
         local exists=false
         if has then exists=has(name) end
         if not exists then
            local ok,problem=createNamed(create,name,keyOptions)
            if not ok then return nil,problem end
         end
         return {provider="tpm",name=name,options=keyOptions}
      end
      local keyOptions=kind == "rsa" and
         {key="rsa",bits=options.bits or 2048} or {key="ecc",curve=options.curve or "SECP384R1"}
      return ba.create.key(keyOptions)
   end
   local function createCsr(key,domain,identifiers)
      local dn,types,usage={commonname=domain},{"SSL_CLIENT","SSL_SERVER"},{"DIGITAL_SIGNATURE","KEY_ENCIPHERMENT"}
      local san
      if identifiers then
         local names={}
         for i,id in ipairs(identifiers) do names[i]=(id.type=="ip" and "IP:" or "")..id.value end
         san=table.concat(names,";")
         dn.commonname=identifiers[1].value
      end
      local method,handle=ba.create.csr,key
      if type(key) == "table" and key.provider == "tpm" then
         method=tpmMethod"createCsr"
         if not method then return nil,err("tpm_unavailable") end
         local ok,problem=restore(key)
         if not ok then return nil,problem end
         handle=key.name
      end
      if san then return method(handle,dn,san,types,usage) end
      return method(handle,dn,types,usage)
   end
   return sign,params,createKey,createCsr
end

return {engine=engine,keyFunctions=keyFunctions,identity=identity,
   err=err,copy=copy,callback=callback,isHttps=isHttps,
   resolveService=resolveService,reject=reject,schedule=schedule}
