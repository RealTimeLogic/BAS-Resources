-- LuaSocket multipart MIME source. Shared by socket.smtp and socket.mail.
local socket=require"socket"
local yield=coroutine.yield
local seq=0

local function part(msg)
   local body,h=msg.body,msg.headers or {}
   local boundary
   if type(body)=="table" then
      seq=seq+1
      boundary=string.format("%s%05d==%05u",os.date("%d%m%Y%H%M%S"),ba.rnd(0,99999),seq)
      h["content-type"]=(h["content-type"] or "multipart/mixed")..'; boundary="'..boundary..'"'
   else
      h["content-type"]=h["content-type"] or 'text/plain; charset="iso-8859-1"'
   end
   local headers="\r\n"
   for k,v in pairs(h) do headers=k..": "..v.."\r\n"..headers end
   yield(headers)
   if boundary then
      if body.preamble then yield(body.preamble) yield("\r\n") end
      for _,m in ipairs(body) do
         yield("\r\n--"..boundary.."\r\n")
         part(m)
      end
      yield("\r\n--"..boundary.."--\r\n\r\n")
      if body.epilogue then yield(body.epilogue) yield("\r\n") end
   elseif type(body)=="function" then
      while true do
         local chunk,err=body()
         if err then yield(nil,err)
         elseif chunk then yield(chunk)
         else return end
      end
   else yield(body) end
end

return function(msg,zone)
   local h={date=msg.date or os.date("!%a, %d %b %Y %H:%M:%S ")..(msg.zone or zone or "-0000"),
            ["x-mailer"]=msg["x-mailer"] or socket._VERSION}
   for k,v in pairs(msg.headers or {}) do h[string.lower(k)]=v end
   h["mime-version"]="1.0"
   msg.headers=h
   local co=coroutine.create(function() part(msg) end)
   return function()
      local ok,data,err=coroutine.resume(co)
      if ok then return data,err end
      return nil,data
   end
end
