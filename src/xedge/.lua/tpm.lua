local maxHash=pcall(ba.crypto.hash,"sha512") and "sha512" or "sha256"
local sfmt,jencode,jdecode,symmetric,PBKDF2,keyparams,sign,jwtsign,createkey,createcsr,createcertificate,sharkcert=
string.format,ba.json.encode,ba.json.decode,ba.crypto.symmetric,ba.crypto.PBKDF2,ba.crypto.keyparams,
ba.crypto.sign,require"jwt".sign,ba.create.key,ba.create.csr,ba.create.certificate,ba.create.sharkcert

local function setuser(ju,db,name,pwd)
   if pwd then
      if type(pwd) == "string" then
	 pwd={pwd=pwd,roles={}}
      end
      db[name]=pwd
   else
      db[name]=nil
   end
   local ok,err=ju:set(db)
   if not ok then error(err,3) end
end


local function initializeTPM(gpkey,upkey)
   assert(nil==ba.tpm)
   local keys={}
   local function tpmGetKey(kname)
      local key=keys[kname]
      if not key then error(sfmt("ECC key %s not found",tostring(kname)),3) end
      return key
   end
   local function tpmSign(h,kname,op) return sign(h,tpmGetKey(kname),op) end
   local function tpmJwtsign(p,kname,op) return jwtsign(p,function(h) return sign(h,tpmGetKey(kname)) end,op) end
   local function tpmKeyparams(kname) return keyparams(tpmGetKey(kname)) end
   local function tpmCreatecsr(kname,...) return createcsr(tpmGetKey(kname),...) end
   local function tpmCreatecertificate(kname,csr,certOrValidFrom,...)
      local key=tpmGetKey(kname)
      if type(certOrValidFrom) == "string" then
         return createcertificate(csr,certOrValidFrom,key,...)
      end
      return createcertificate(csr,key,certOrValidFrom,...)
   end
   local function tpmCreatekey(kname,op)
      if keys[kname] then error(sfmt("ECC key %s exists",kname),2) end
      op=op or {}
      if op.key and op.key ~= "ecc" then error("TPM can only create ECC keys",2) end
      local newOp={}
      for k,v in pairs(op) do newOp[k]=v end
      -- ECC uses only the leading bytes, at most 76 for SECP521R1.
      newOp.rnd=PBKDF2(maxHash,"#$"..kname,upkey,5,76)
      local key,err=createkey(newOp)
      if not key then return nil,err end
      keys[kname]=key
      return true
   end
   local function tpmHaskey(kname) return keys[kname] and true or false end
   local function tpmSharkcert(kname,certdata) return sharkcert(certdata,tpmGetKey(kname)) end
   require"acme/_util".engine.setTPM{jwtsign=tpmJwtsign,keyparams=tpmKeyparams,
      createcsr=tpmCreatecsr,createkey=tpmCreatekey,haskey=tpmHaskey}
   local t={
      haskey=tpmHaskey, createkey=tpmCreatekey, createcsr=tpmCreatecsr,
      createcertificate=tpmCreatecertificate, sign=tpmSign, jwtsign=tpmJwtsign,
      keyparams=tpmKeyparams, sharkcert=tpmSharkcert
   }
   function t.globalkey(k,l) return PBKDF2(maxHash,k,gpkey,5,l) end
   function t.uniquekey(k,l) return PBKDF2(maxHash,k,upkey,5,l) end
   function t.jsonuser(k,global)
      k=PBKDF2("sha256","@#"..k,global and gpkey or upkey,6,1)
      local function enc(db)
	 local iv=ba.rndbs(12)
	 local gcmEnc=symmetric("GCM",k,iv)
	 local cipher,tag=gcmEnc:encrypt(jencode(db))
	 return iv..tag..cipher
      end
      local function dec(encdb)
	 if type(encdb)=="string" and #encdb >= 28 and #encdb-28 <= 0xffff then
	    local iv=encdb:sub(1,12)
	    local tag=encdb:sub(13,28)
	    local gcmDec=symmetric("GCM",k,iv)
	    local json=gcmDec and gcmDec:decrypt(encdb:sub(29),tag)
	    local db=json and jdecode(json)
	    if db then return db end
	 end
	 return nil,"Data corrupt"
      end
      local ju,db=ba.create.jsonuser(),{}
      return {
	 users=function() local x={} for u in pairs(db) do table.insert(x,u) end return x end,
	 setuser=function(name,pwd) setuser(ju,db,name,pwd) return enc(db) end,
	 setdb=function(encdb) local d,err,ok=dec(encdb) if d then ok,err=ju:set(d) if ok then db=d return ok end end return nil,err end,
	 getauth=function() return ju end
      }
   end
   ba.tpm=t
end

-- Collect C-supplied secrets; true ends the feed, nil retains the legacy fallback.
local gklist,uklist,tins={},{},table.insert
return function(x,u)
   if type(x)=="string" then
      tins(uklist,x)
      if not u then tins(gklist,x) end
      return
   end
   if not x then
      tins(gklist,"X")
      uklist=gklist
   end
   local ghf,uhf=ba.crypto.hash(maxHash),ba.crypto.hash(maxHash)
   assert(#gklist > 0 and #uklist > 0)
   for _,k in ipairs(gklist) do ghf(k) end
   for _,k in ipairs(uklist) do uhf(k) end
   local gpkey=ghf(true)
   initializeTPM(gpkey,uhf(true))
   gklist,uklist=nil,nil
   return gpkey -- Preserve the existing configuration encryption key.
end
