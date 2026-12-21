-- Run in the standalone Xedge staging directory. Publish only a ZIP that
-- the BAS reader can open and whose files match the staged resources.
local archive=...
local windows=package.config:sub(1,1)=="\\"
local home=ba.openio"home"
local candidate,list=".xedge.zip",".xedge.lst"
assert(not os.stat(candidate) and not os.stat(list),"Reserved Xedge staging name")

local function walk(fs,dir,visit)
   for name,isdir in assert(fs:files(dir,true)) do
      if name~="." and name~=".." then
         local path=dir..name
         if isdir then walk(fs,path.."/",visit) else visit(path) end
      end
   end
end

local files,lua,web={},{},{}
walk(home,"",function(path)
   assert(not path:find("[\r\n]"))
   files[path]=true
   local t=path:sub(-4)==".lua" and lua or web
   t[#t+1]=path
end)
local count=#lua+#web
assert(count>0,"No Xedge resources")

local function read(fs,path)
   local f <close> = assert(fs:open(path,"r"))
   return assert(f:read("a"))
end

local function verify()
   local zip <close> = ba.mkio(home,candidate)
   assert(zip,"cannot open ZIP")
   local seen,n={},0
   walk(zip,"",function(path)
      assert(files[path] and not seen[path] and read(zip,path)==read(home,path),path)
      seen[path],n=true,n+1
   end)
   assert(n==count,"Incomplete archive")
end

local function ect(tool)
   -- ECT takes top-level names. Passing the staging directory adds a prefix.
   local roots={}
   for path in pairs(files) do roots[path:match("^[^/]+")]=true end
   local args={}
   for name in pairs(roots) do
      assert(name:match("^[%w_.][%w_. -]*$"),"Unsupported ECT input name")
      args[#args+1]='"'..name..'"'
   end
   table.sort(args)
   return os.execute(tool.." -quiet -zip -9 --strict --disable-png --disable-jpg "..
                     candidate.." "..table.concat(args," "))
end

local function seven(tool)
   local function add(paths,flags)
      if #paths==0 then return true end
      local f=assert(io.open(list,"wb"))
      assert(f:write(table.concat(paths,"\n"),"\n"))
      assert(f:close())
      return os.execute(tool.." a -tzip -mm=Deflate -mx=9 -mfb=258 -mpass=15 "..
         "-sse -spd -spf -mtc=off -bso0 -bsp0 "..flags.." "..candidate.." @"..list)
   end
   -- Omit temporary Lua timestamps on Windows. Keep web asset dates.
   return add(lua,windows and "-mtm=off -mta=off" or "") and add(web,"")
end

local function standard(tool)
   return os.execute(tool.." -D -X -q -r -9 "..candidate.." .")
end

local function try(tool,settings,pack)
   if windows then tool=tool..".exe" end
   local check=windows and "where /q "..tool or "command -v "..tool.." >/dev/null"
   if not os.execute(check) then
      print("Xedge: "..tool.." not found.")
      return
   end
   print("Xedge: trying "..tool.." ("..settings..").")
   io.stdout:flush()
   local phase="compression"
   local ok,err=pcall(function()
      if not pack(tool) then error("command failed",0) end
      phase="verification"
      verify()
   end)
   if os.stat(list) then assert(os.remove(list)) end
   if ok then
      local size=os.stat(candidate).size
      assert(os.rename(candidate,archive))
      print(("Xedge: %s verified %d files, %d bytes."):format(tool,count,size))
      return true
   end
   if os.stat(candidate) then assert(os.remove(candidate)) end
   print(("Xedge: %s failed %s (%s)."):format(tool,phase,tostring(err):gsub("^.-%.lua:%d+: ","")))
end

if try("ect","level 9",ect) then return end
if (os.getenv("XEDGE_7ZIP") or ""):lower()~="no" then
   if not windows and try("7zz","Ultra Deflate",seven) then return end
   if try("7z","Ultra Deflate",seven) then return end
else
   print("Xedge: skipping 7-Zip (XEDGE_7ZIP=no).")
end
if try("zip","level 9",standard) then return end
io.stderr:write("Xedge: no working ZIP compressor. Install ECT, 7-Zip or zip and check PATH.\n")
os.exit(1)
