-- Install the default localhost certificate using the host's named TPM key.
local shark,name=...
local t=ba.tpm
if not t then return nil,"TPM unavailable; TLS is not enabled" end
local ok,err
if not t.haskey(name) then
   ok,err=t.createkey(name,{curve="SECP384R1"})
   if not ok then return nil,err end
end
local csr
csr,err=t.createcsr(name,{commonname="localhost"},"localhost;IP:127.0.0.1",{},{})
if not csr then return nil,err end
-- The CSR and its names were generated locally above.
local function approve() return true end
local now=os.time()
local serial=string.unpack(">I8",ba.rndbs(8))&0x7fffffffffffffff
if serial==0 then serial=1 end
local cert
cert,err=t.createcertificate(name,csr,os.date("!*t",now-60),
   os.date("!*t",now+365*86400),serial,{profile="tlsServerSelfSigned",approveSANs=approve,asSharkCert=true})
if not cert then return nil,err end
-- PSA and older hosts return PEM.
if type(cert)=="string" then
   cert,err=t.sharkcert(name,cert)
   if not cert then return nil,err end
end
ok,err=shark:addcert(cert)
if not ok then return nil,err end
return shark
