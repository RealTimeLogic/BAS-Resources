-- A named key uses the host TPM. Without a name, create a fresh native
-- development key for this listener. Never substitute a product-wide key.
local shark,name,validFrom,validTo=...
local t,key,ok,err=ba.tpm,name
if name then
   if not t then return nil,"TPM unavailable; TLS is not enabled" end
   if not t.haskey(name) then
      ok,err=t.createkey(name,{curve="SECP384R1"})
      if not ok then return nil,err end
   end
else
   if not ba.create.key then return nil,"Key generation unavailable" end
   key,err=ba.create.key{curve="SECP384R1"}
   if not key then return nil,err end
   t={createcsr=ba.create.csr,createcertificate=function(k,csr,...)
      return ba.create.certificate(csr,k,...)
   end}
end
local csr
csr,err=t.createcsr(key,{commonname="localhost"},"localhost;IP:127.0.0.1",{},{})
if not csr then return nil,err end
-- The CSR and its names were generated locally above.
local function approve() return true end
if not validFrom then
   local now=os.time()
   validFrom=os.date("!*t",now-60)
   validTo=os.date("!*t",now+365*86400)
end
local serial=string.unpack(">I8",ba.rndbs(8))&0x7fffffffffffffff
if serial==0 then serial=1 end
local cert
cert,err=t.createcertificate(key,csr,validFrom,validTo,serial,
   {profile="tlsServer",selfSigned=true,approveSANs=approve,asSharkCert=true})
if not cert then return nil,err end
-- PSA returns PEM and retains the private key.
if type(cert)=="string" then
   if name then
      cert,err=t.sharkcert(name,cert)
   else
      cert,err=ba.create.sharkcert(cert,key)
   end
   if not cert then return nil,err end
end
ok,err=shark:addcert(cert)
if not ok then return nil,err end
return shark
