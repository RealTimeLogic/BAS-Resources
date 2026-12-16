-----------------------------------------------------------------------------
-- SMTP client support for the Lua language.
-- LuaSocket toolkit.
-- Modified by RTL
-----------------------------------------------------------------------------

-----------------------------------------------------------------------------
-- Declare module and import dependencies
-----------------------------------------------------------------------------
local base = _G
local socket = require("socket")
local tp = require("socket.tp")
local ltn12 = require("ltn12")
local mime = require("mime")
local tonumber = base.tonumber
local type = base.type

local _ENV=setmetatable({},{__index=_G})

-----------------------------------------------------------------------------
-- Program constants
-----------------------------------------------------------------------------
-- timeout for connection
TIMEOUT = 60
-- default server used to send e-mails
-- default port
PORT = 25
-- domain used in HELO command and default sendmail
-- If we are under a CGI, try to get from environment
DOMAIN = os and os.getenv and os.getenv("SERVER_NAME") or "localhost"
-- default time zone (means we don't know)
ZONE = "-0000"

---------------------------------------------------------------------------
-- Low level SMTP API
-----------------------------------------------------------------------------
local metat = { __index = {} }

local function ehlo(self,domain)
   self.try(self.tp:command("EHLO",domain or DOMAIN))
   local _,reply=self.try(self.tp:check("250"))
   self.ext,self.xoauth2={},nil
   -- Skip a multiline greeting, but keep support for a lone "250 STARTTLS".
   local lines=reply:sub(4,4)=="-" and reply or "\n"..reply
   for name,v in lines:gmatch("\n250[ %-]([%w%-]+)([^\n]*)") do
      local k=name:upper()
      if v=="" or v:find("^[ \t]") or k=="AUTH" and v:sub(1,1)=="=" then
         self.ext[k]=tonumber(v) or true
         if k=="AUTH" then
            for m in v:gsub("^=",""):gmatch("%S+") do
               if m:upper()=="XOAUTH2" then self.xoauth2=true end
            end
         end
      end
   end
   return reply
end

function metat.__index:greet(domain)
   self.try(self.tp:check("2.."))
   return ehlo(self,domain)
end

function metat.__index:upgrade(shark)
   self.ext,self.xoauth2=nil,nil
   self.try(self.tp:upgrade(shark or base.ba.sharkclient()))
end

function metat.__index:starttls(domain,shark)
   self.try(self.tp:command("STARTTLS"))
   self.try(self.tp:check("220"))
   self:upgrade(shark)
   return ehlo(self,domain)
end


function metat.__index:mail(from)
    self.try(self.tp:command("MAIL", "FROM:" .. from .. (self.fromext or "") ))
    return self.try(self.tp:check("2.."))
end

function metat.__index:rcpt(to)
    self.try(self.tp:command("RCPT", "TO:" .. to .. (self.rcptext or "") ))
    return self.try(self.tp:check("2.."))
end

function metat.__index:data(src, step)
    self.try(self.tp:command("DATA"))
    self.try(self.tp:check("3.."))
    self.try(self.tp:source(src, step))
    self.try(self.tp:send("\r\n.\r\n"))
    return self.try(self.tp:check("2.."))
end

function metat.__index:quit()
    self.try(self.tp:command("QUIT"))
    return self.try(self.tp:check("2.."))
end

function metat.__index:close()
    return self.tp:close()
end

function metat.__index:login(user, password)
    self.try(self.tp:command("AUTH", "LOGIN"))
    self.try(self.tp:check("3.."))
    self.try(self.tp:credentialcmd(mime.b64(user)))
    self.try(self.tp:check("3.."))
    self.try(self.tp:credentialcmd(mime.b64(password)))
    return self.try(self.tp:check("2.."))
end

function metat.__index:plain(user, password)
    local auth = "PLAIN " .. mime.b64("\0" .. user .. "\0" .. password)
    self.try(self.tp:command("AUTH", auth))
    return self.try(self.tp:check("2.."))
end

local function oauth(self,user,password,token)
   local tp,try=self.tp,self.try
   try(password==nil and type(user)=="string" and #user<=512 and user:match("^[^%s%c]+$"),
       "Invalid XOAUTH2 settings")
   local c=tp:getcontrol()
   local sock=c.sock and c:sock()
   local host=self.peer
   try(type(host)=="string" and host:match("^[^%s%c]+$") and sock and sock.trusted and sock:trusted(host)==true,
       "XOAUTH2 requires trusted TLS")
   try(self.xoauth2,"XOAUTH2 not supported")
   if type(token)=="function" then
      local ok,value=pcall(token)
      token=ok and value
   end
   try(type(token)=="string" and #token<=16384 and token:match("^[%w._~+/-]+=*$"),
       "XOAUTH2 token unavailable")
   local data=mime.b64("user="..user.."\1auth=Bearer "..token.."\1\1")
   -- RFC 4954: omit the initial response when AUTH would exceed 512 bytes.
   local short=#data+15<=512
   local err="XOAUTH2 authentication failed"
   try(tp:command("AUTH",short and "XOAUTH2 "..data or "XOAUTH2"),err)
   local code,msg=tp:check("...")
   if not short then
      try(code==334,err)
      if msg:match("^334 ?$") then
         try(tp:credentialcmd(data),err)
         code=tp:check("...")
      end
   end
   -- A provider error challenge requires an empty response. Never echo
   -- diagnostics, repeat the credential or fall back to another mechanism.
   if code==334 then
      try(tp:credentialcmd(""),err)
      tp:check("...")
   end
   try(code==235,err)
   return code
end

function metat.__index:auth(user, password, ext, xoauth2)
    if xoauth2~=nil then return oauth(self,user,password,xoauth2) end
    if not user or not password then return 1 end
    if string.find(ext, "AUTH[^\n]+LOGIN") then
	return self:login(user, password)
    elseif string.find(ext, "AUTH[^\n]+PLAIN") then
	return self:plain(user, password)
    else
	self.try(nil, "authentication not supported")
    end
end

-- send message or throw an exception
function metat.__index:send(mailt)
    self:mail(mailt.from)
    if base.type(mailt.rcpt) == "table" then
	for i,v in base.ipairs(mailt.rcpt) do
	    self:rcpt(v)
	end
    else
	self:rcpt(mailt.rcpt)
    end
    self:data(ltn12.source.chain(mailt.source, mime.stuff()), mailt.step)
end

function open(server, port, create, peername)
    local tp = socket.try(tp.connect(server, port or PORT,
	TIMEOUT, create))
    local s = base.setmetatable({tp=tp,peer=type(server)=="string" and server or peername},metat)
    -- make sure tp is closed if we get an exception
    s.try = socket.newtry(function()
	s:close()
    end)
    return s
end

function metat.__index:help(cmd)
    self.try(self.tp:command("HELP", cmd))
    return self.try(self.tp:check("2.."))
end

---------------------------------------------------------------------------
-- Multipart message source
-----------------------------------------------------------------------------
-- returns a hopefully unique mime boundary
local seqno = 0
local function newboundary()
    seqno = seqno + 1
    return string.format('%s%05d==%05u', os.date('%d%m%Y%H%M%S'),
	ba.rnd(0, 99999), seqno)
end

-- send_message forward declaration
local send_message

-- yield the headers all at once, it's faster
local function send_headers(headers)
    local h = "\r\n"
    for i,v in base.pairs(headers) do
	h = i .. ': ' .. v .. "\r\n" .. h
    end
    coroutine.yield(h)
end

-- yield multipart message body from a multipart message table
local function send_multipart(mesgt)
    -- make sure we have our boundary and send headers
    local bd = newboundary()
    local headers = mesgt.headers or {}
    headers['content-type'] = headers['content-type'] or 'multipart/mixed'
    headers['content-type'] = headers['content-type'] ..
	'; boundary="' ..  bd .. '"'
    send_headers(headers)
    -- send preamble
    if mesgt.body.preamble then
	coroutine.yield(mesgt.body.preamble)
	coroutine.yield("\r\n")
    end
    -- send each part separated by a boundary
    for i, m in base.ipairs(mesgt.body) do
	coroutine.yield("\r\n--" .. bd .. "\r\n")
	send_message(m)
    end
    -- send last boundary
    coroutine.yield("\r\n--" .. bd .. "--\r\n\r\n")
    -- send epilogue
    if mesgt.body.epilogue then
	coroutine.yield(mesgt.body.epilogue)
	coroutine.yield("\r\n")
    end
end

-- yield message body from a source
local function send_source(mesgt)
    -- make sure we have a content-type
    local headers = mesgt.headers or {}
    headers['content-type'] = headers['content-type'] or
	'text/plain; charset="iso-8859-1"'
    send_headers(headers)
    -- send body from source
    while true do
	local chunk, err = mesgt.body()
	if err then coroutine.yield(nil, err)
	elseif chunk then coroutine.yield(chunk)
	else break end
    end
end

-- yield message body from a string
local function send_string(mesgt)
    -- make sure we have a content-type
    local headers = mesgt.headers or {}
    headers['content-type'] = headers['content-type'] or
	'text/plain; charset="iso-8859-1"'
    send_headers(headers)
    -- send body from string
    coroutine.yield(mesgt.body)
end

-- message source
function send_message(mesgt)
    if base.type(mesgt.body) == "table" then send_multipart(mesgt)
    elseif base.type(mesgt.body) == "function" then send_source(mesgt)
    else send_string(mesgt) end
end

-- set default headers
-- PATCH (wini): Redesigned to not upcase first char of key val.
-- The upcasing made case sensitive tests in this code fail
local function adjust_headers(mesgt)
    local t = {}
    t["date"] = mesgt["date"] or os.date("!%a, %d %b %Y %H:%M:%S ") .. (mesgt.zone or ZONE)
    t["x-mailer"] = mesgt["x-mailer"] or socket._VERSION
    for i,v in base.pairs(mesgt.headers or {}) do
       t[string.lower(i)] = v
    end
    t["mime-version"] = "1.0"   -- this can't be overriden
    mesgt.headers = t
end

function message(mesgt)
    adjust_headers(mesgt)
    -- create and return message source
    local co = coroutine.create(function() send_message(mesgt) end)
    return function()
	local ret, a, b = coroutine.resume(co)
	if ret then return a, b
	else return nil, a end
    end
end

local function conaddr(addr)
    if not addr or string.len(addr) < 3 then return nil end
    return select(3,string.find(addr, "(%b<>)"))
end

---------------------------------------------------------------------------
-- High level SMTP API
-----------------------------------------------------------------------------
local function connect(mailt,help)
    local s = open(mailt.server, mailt.port, mailt.create, mailt.peername)
    if mailt.shark and not mailt.starttls then s:upgrade(mailt.shark) end
    local ext = s:greet(mailt.domain)
    if mailt.starttls then
       s.try(s.ext["STARTTLS"], "STARTTLS not supported")
       ext=s:starttls(mailt.domain,mailt.shark)
    end
    if not help or s.ext.HELP then s:auth(mailt.user,mailt.password,ext,mailt.xoauth2) end
    return s
end

local sendmail = socket.protect(function(mailt)
    local s=connect(mailt)
    local sext=s.ext
    s.fromext=""
    s.rcptext=""
    if sext.SIZE and mailt.size then
      s.fromext = s.fromext .." SIZE="..tonumber(mailt.size)
    end

    if sext["8BITMIME"] and mailt["8bit"] then
      s.fromext = s.fromext .." BODY=8BITMIME"
    end

    if sext.DELIVERBY and mailt.deliverby then
      local b,e,n,m = string.find(mailt.deliverby,"(%d*);?([RN]?)")
      s.fromext = s.fromext ..
		  " BY="..tonumber(n)..';'..((m == '' and 'N') or m)
    end

    -- dsn = {ret="FULL", notify="NEVER", id=,
    if sext.DSN and mailt.dsn and type(mailt.dsn) == "table" then
      local t = mailt.dsn
      s.rcptext = s.rcptext ..
	 ((t.notify and " NOTIFY="..string.upper(t.notify))
	  or " NOTIFY=SUCCESS,FAILURE,DELAY")	  -- || NEVER
      s.fromext=s.fromext .. " RET="..(t.ret or "HDRS")	  --	HDRS || FULL
      if t.id then
	s.fromext=s.fromext .. " ENVID="..t.id		  -- upto 100 chars
      end
    end

    s:send(mailt)
    s:quit()
    return s:close()
end)

function send(mailt)
    base.assert(mailt.from, "Sender (from) is required")
    base.assert(mailt.rcpt, "Recipient (rcpt) is required")
    return sendmail(mailt)
end

help = socket.protect(function(mailt)
    local s=connect(mailt,true)
    if not s.ext.HELP then
      s:quit()
      s:close()
      return ""
    end
    local h,t = s:help(mailt.command)
    s:quit()
    s:close()
    return h,t
end)

extensions = socket.protect(function(mailt)
    local s=connect(mailt)
    s:quit()
    s:close()
    return s.ext
end)

return _ENV
