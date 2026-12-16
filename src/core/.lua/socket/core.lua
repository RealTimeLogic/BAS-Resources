--[[
socket.core.lua: Included by socket.lua
Provides a compatibility layer between ba.socket and Lua sockets.
See lsocket.c for more info.
Copyright (C) Real-Time Logic 2026
--]]

local G = _G
local s = ba.socket
assert(s, "BA socket lib (lsocket.c) not included in build")
assert(sockcompat, "BA socket lib compat mode in lsocket.c removed")
G.socket=sockcompat
local socket=G.socket


function socket.gettime()
   return G.os.time()
end

function socket.sleep(secs)
   local s=ba.socket.getsock()
   if s then
      ba.timer(function() s:enable() end):set(secs*1000,true)
      s:disable()
   else
      ba.sleep(secs*1000)
   end
end

local sharkssl
function socket.secure(shark)
   sharkssl=shark or G.ba.sharkclient()
end

local tinsert,tconcat,type,ipairs=table.insert,table.concat,type,ipairs


local _ENV={}
local ix={}
local tcpM = { __index = ix }
local function initSock(self)
   if self.s then self.s:close() end
   self.s=nil
   self.recData=nil
   self.received=0
   self.sent=0
   self.recDataIx=1
   self.age=G.os.time()
end


local function bas2SockErr(err)
   return err == "timeout" and err or "closed"
end


local function ix_pruneRecData(self,extra)
   local data = self.recData
   if data then
      self.recData=nil
      if self.recDataIx > 1 then
	 data=data:sub(self.recDataIx)
	 self.recDataIx=1
      end
      if extra then return data..extra end
      return data
   end
   return extra
end


function ix:bind(address, port)
   self.op = { intf=address, port=port, shark=sharkssl }
   return true
end
function ix:close()
   return self.s and self.s:close() or false
end

function ix:connect(address, port)
   local e
   initSock(self)
   if type(address) == "userdata" and address.upgrade then
      self.s=address
      return true
   end
   self.s,e=s.connect(address, port, self.op or {shark=sharkssl})
   if self.s then return true end
   return nil,e
end

function ix:certificate()
   if not self.s then return nil,bas2SockErr() end
   return self.s:certificate()
end

function ix:sockname()
   if not self.s then return nil,bas2SockErr() end
   return self.s:sockname()
end

function ix:getsockname()
   if not self.s then return nil,bas2SockErr() end
   return self.s:sockname()
end

function ix:upgrade(shark)
   if not self.s then return nil,bas2SockErr() end
   local ok,err=self.s:upgrade(shark or G.ba.sharkclient())
   -- Never interpret plaintext read-ahead as part of the TLS stream.
   if ok then self.recData,self.recDataIx=nil,1 end
   return ok,err
end

function ix:dohandshake(op)
   local s=self.s
   if not self:connected() then return nil,"closed" end
   if s:isresumed() ~= nil then return true end
   op = op or self.op
   local shark = op and op.shark or G.ba.sharkclient()
   return s:upgrade(shark)
end

function ix:sslhandshake() return self:dohandshake() end

function ix:peername()
   if not self.s then return nil,bas2SockErr() end
   return self.s:peername()
end

function ix:getpeername()
   if not self.s then return nil,bas2SockErr() end
   return self.s:peername()
end

function ix:getstats()
   return self.received,self.sent,self.age
end

function ix:setstats(received, sent, age)
   self.received,self.sent,self.age=received,sent,age
   return 1
end

function ix:listen(backlog)
   local e
   initSock(self)
   self.s,e=s.bind(self.op.port, self.op)
   if self.s then return true end
   return nil,e
end

function ix:settimeout(value, mode)
   if not value or value <= 0 then
      self.timeout=nil
   else
      self.timeout=value*1000
   end
   return true
end

function ix:gettimeout()
   return self.timeout or G.math.maxinteger
end

function ix:receive(pattern, prefix, maxsize)
   if not self.s then return nil,"closed",prefix or "" end
   local d,e,t
   local recData=self.recData
   pattern = pattern or "l"
   if maxsize ~= nil then
      G.assert((pattern == "l" or pattern == "*l") and
               type(maxsize) == "number" and maxsize >= 1 and
               maxsize % 1 == 0, "Invalid line receive maxsize")
      local n = prefix and #prefix or 0
      G.assert(n < maxsize, "prefix length >= maxsize")
      maxsize = maxsize - n
   end
   if pattern == "a" or pattern == "*a" then
      t={}
      if prefix then tinsert(t,prefix) end
      if recData then tinsert(t,ix_pruneRecData(self)) end
      while true do
	 d,e = self.s:read(self.timeout)
	 if not d then break end
	 tinsert(t,d)
      end
      if e == "timeout" then return nil,e,tconcat(t) end
      if (pattern and #t > 1) or #t > 0 then return tconcat(t) end
      return nil, bas2SockErr(e)
   end
   if pattern == "l" or	 pattern == "*l" then
      while true do
	 if recData then
	    local x,y = recData:find("\r?\n",self.recDataIx)
	    if maxsize then
	       local n = (x or (#recData + 1)) - self.recDataIx
	       -- A trailing CR may be the first half of a split CRLF.
	       if not x and recData:sub(-1) == "\r" then n = n - 1 end
	       if n > maxsize then
		  local last = self.recDataIx + maxsize
		  local partial = recData:sub(self.recDataIx, last - 1)
		  self.recDataIx = last
		  return nil,"oversized",(prefix or "")..partial
	       end
	    end
	    if x then
	       recData=recData:sub(self.recDataIx, x-1)
	       if self.recDataIx >= #self.recData then
		  self.recData = nil
		  self.recDataIx=1
	       else
		  self.recDataIx=y+1
	       end
	       if prefix then return prefix..recData end
	       return recData
	    end
	 end
	 d,e = self.s:read(self.timeout)
	 if not d then
	    return nil,bas2SockErr(e),(prefix or "")..(ix_pruneRecData(self) or "")
	 end
	 recData = ix_pruneRecData(self, d)
	 self.recData=recData
      end
   end
   local recLen
   local len = G.tonumber(pattern)
   G.assert(len and len >= 0 and len % 1 == 0, "Invalid pattern")
   prefix = prefix or ""
   len = len - #prefix
   if len <= 0 then return prefix end
   ::L_recData::
   if recData then
      local left = #recData + 1 - self.recDataIx
      if len == left then return prefix..ix_pruneRecData(self) end
      if len < left then
	 recData = recData:sub(self.recDataIx,self.recDataIx+len-1)
	 self.recDataIx = self.recDataIx + len
	 if prefix then return prefix..recData end
	 return recData
      end
      recData=ix_pruneRecData(self)
      recLen=#recData
      t={recData}
   else
      t={}
      recLen=0
   end
   while recLen < len do
      d,e = self.s:read(self.timeout)
      if not d then
	 return nil,bas2SockErr(e),prefix..tconcat(t)
      end
      tinsert(t,d)
      recLen = recLen + #d
   end
   recData=tconcat(t)
   self.recData=recData
   goto L_recData
end


function ix:send(data,i,j)
   if not self.s then return nil,bas2SockErr() end
   if "table" == type(data) then
      for ix,v in ipairs(data) do
	 if "table" == type(v) then data[ix]=tconcat(v) end
      end
      data = tconcat(data)
   end
   local ok,err=self.s:write(data,i,j)
   if ok ~= nil then return true end
   return nil,err
end

function ix:setoption(...)
   if not self.s then return nil,bas2SockErr() end
   return self.s:setoption(...)
end

function ix:sock(op)
   if "table" == type(op) then self.op=op end
   return self.s
end

function ix:shutdown()
   if not self.s then return nil,bas2SockErr() end
   return self.s:close() -- No shutdown thus use close
end

function ix:connected()
   if self.s then
      local _,valid = self.s:state()
      if valid then return true end
   end
   return nil,"closed"
end

function tcp()
   return G.setmetatable({},tcpM)
end

BLOCKSIZE=512
socket.tcp=tcp

return _ENV
