local function reseed()
   local c,err=require"http".create{persistent=false}
   if not c then return nil,err end
   c:timeout(10000)
   local requested,reason=c:request{
      trusted=true,url="https://beacon.nist.gov/beacon/2.0/pulse/last"
   }
   if not requested then return nil,reason end
   local status,statusErr=c:status()
   if status~=200 then return nil,statusErr or ("HTTP "..tostring(status)) end
   local data,readErr=c:read"*a"
   if not data or #data==0 then return nil,readErr or "empty beacon response" end
   local hash=ba.crypto.hash("hmac","sha256",ba.clock())
   return ba.rndseed(hash(data)(true,"binary"))
end

ba.thread.run(function()
   local ok,err=reseed()
   if not ok then tracep(false,1,"Internet RNG seed: "..tostring(err)) end
end)

