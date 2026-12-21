-- Shared ACME transport defaults. Set trust before starting client runtimes.
local M,shark={}
function M.setCertStore(store)
   shark=store and ba.create.sharkssl(store) or nil
end
function M.options(options)
   local op={}
   for k,v in pairs(options or {}) do op[k]=v end
   if op.shark==nil then op.shark=shark or ba.sharkclient() end
   return op
end
function M.create(options)
   return require"httpc".create(M.options(options))
end

local transient={cannotresolve=true,cannotconnect=true,timeout=true,
   socketreadfailed=true,socketwritefailed=true}

function M._request(factory,options,clients,request,body)
   local U=require"acme/_util"
   local http=factory(U.copy(options or {}))
   if not http then return nil,U.err("http_create_failed",nil,{url=request.url}) end
   clients[http]=true
   local function close(phase,message,status)
      clients[http]=nil
      http:close()
      if phase then
         message=tostring(message)
         local retry=transient[message] == true
         return nil,U.err("transport_error",message,{cause=message,phase=phase,url=request.url,
            status=status,temporary=retry,retryable=retry})
      end
   end
   local phase="request"
   local ok,message=http:request(request)
   if ok and body ~= nil then phase="write" ok,message=http:write(body) end
   if not ok then return close(phase,message) end
   local status,headers=http:status(),{}
   for name,value in pairs(http:header() or {}) do headers[name:lower()]=value end
   local data=""
   if request.method ~= "HEAD" then
      data,message=http:read"a"
      if data == nil and status ~= 204 then return close("read",message,status) end
      data=data or ""
   end
   close()
   return {status=status,headers=headers,body=data}
end

return M
