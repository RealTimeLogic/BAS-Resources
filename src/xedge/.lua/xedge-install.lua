-- Loaded only for startApp. Keep application state and policy in xedge.lua.
local cmd,d,walk,execConfig,appIniErr,appsCfg,manageApp,terminateApp,newOrUpdateApp=...
local sfmt,gc=string.format,collectgarbage
local ioname=mako and "home" or "disk"
local unpack=d.deploy=="false"
local dio,zipname=ba.openio(ioname),d.name
local dname=zipname and zipname:match"(.-)%.zip$"
if not dname or unpack and dio:stat(dname) then
   return cmd:json{ok=false,err="Invalid params"}
end
local zio,err=ba.mkio(dio,zipname)
if not zio then return cmd:json{ok=false,err=sfmt("Cannot open %s: %s",zipname,err)} end

local io,name
if unpack then
   local created,ok
   created,err=dio:mkdir(dname)
   if created then io,err=ba.mkio(dio,dname) end
   if io then
      -- walk closes the ZIP and rolls back completed entries on failure.
      ok,err=walk(zio,function(path,isdir)
         if isdir then
            if io:stat(path) then return true end
            return io:mkdir(path)
         end
         local src,err=zio:open(path)
         if not src then return nil,err end
         local dst,why=io:open(path,"w")
         if not dst then src:close() return nil,why end
         while true do
            local data
            data,err=src:read(4096)
            if not data then break end
            local written
            written,err=dst:write(data)
            if not written then err=err or "ioerror" break end
            -- External string buffers do not count toward Lua's GC threshold.
            data=nil
            if gc("isrunning") then gc("step") end
         end
         local readOK,readErr=src:close()
         local written,writeErr=dst:close()
         if readOK and written and not err then return true end
         io:remove(path)
         return nil,err or readErr or writeErr or "ioerror"
      end,io)
   else
      pcall(zio.close,zio)
   end
   if not ok then
      if created and not dio:rmdir(dname) then err=sfmt("%s (cannot remove %s)",err,dname) end
      return cmd:json{ok=false,err=sfmt("Cannot unpack %s: %s",zipname,err)}
   end
   dio:remove(zipname)
   name=dname
else
   io,name=zio,zipname
end

local url=sfmt("%s/%s",ioname,zipname)
local nc={name=name,url=unpack and sfmt("%s/%s",ioname,name) or url}
local api,why=execConfig(io)
if api then
   if type(api.name)=="string" then nc.name=api.name end
   nc.running,nc.autostart=api.autostart,api.autostart
   nc.dirname=type(api.dirname)=="string" and api.dirname
   nc.startprio=api.startprio
else
   if why then err=appIniErr(name,"failed") end
   api={}
end
local previous
for _,cfg in pairs(appsCfg) do
   if cfg.url==url then
      if unpack then terminateApp(cfg.name,true) else previous=cfg end
      break
   end
end

-- Replacing a deployed ZIP keeps its saved settings and runs only upgrade.
local callback,ok,info
if previous then callback=api.upgrade else callback=api.install end
if callback then
   ok,info=pcall(callback,io)
   if not ok then err=appIniErr(name,info) end
end
if previous then
   if previous.running then manageApp(previous.name) end
else
   newOrUpdateApp(nc,ioname,url)
end
cmd:json{ok=not err,upgrade=previous~=nil,err=err,info=info or ""}
