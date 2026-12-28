local function bind(host, port)
  if host == "*" then
    return ba.socket.bind(port)
  end
  return ba.socket.bind(port, {
    intf = host,
    ipv6 = host ~= nil and host:find(":", 1, true) ~= nil
  })
end

local function createSocket()
  local sockObj = {
    event = function(self, func, ...)
      return self.sock:event(func, ...)
    end,
    enable = function(self, ...)
      return self.sock:enable(...)
    end,
    disable = function(self)
      return self.sock:disable()
    end,
    accept = function(self)
      local sockObj = createSocket()
      sockObj.sock = self.sock:accept()
      return sockObj
    end,
    read = function(self, timeout, _--[[sz]])
      return self.sock:read(timeout)
    end,
    write = function(self, data)
      return self.sock:write(data)
    end,
    close = function(self)
      return self.sock:close()
    end,
    queuelen = function(self, len)
      return self.sock:queuelen(len)
    end
  }

  return sockObj
end

local function connect(address, port)
  local sockObj = createSocket()
  local err
  sockObj.sock, err = ba.socket.connect(address, port)
  return sockObj, err
end


local function getsock()
  local sock = ba.socket.getsock()
  if not sock then
    return
  end

  local sockObj = createSocket()
  local err
  sockObj.sock, err = ba.socket.getsock()
  return sockObj, err
end


local compat = {
  b64decode = ba.b64decode,
  b64encode = ba.b64encode,

  httpc = require("httpc"),

  socket = {
    getsock = getsock,
    bind = bind,
    connect = connect,
    event = ba.socket.event,
    http2sock = ba.socket.http2sock
  },

  timestamp = function(str)
    if type(str) == "number" then
      return str
    end

    local dt = ba.datetime(str or "NOW")
    local secs, ns = dt:ticks()
    local t = secs + ns / 1e9
    return t
  end,

  datestring = function(ts)
    local secs = math.floor(ts)
    local us = math.floor((ts - secs) * 1e6 + 0.5)
    if us == 1000000 then
      secs = secs + 1
      us = 0
    end
    local dt = os.date("!%Y-%m-%dT%H:%M:%S", secs)
    if us == 0 then
      return dt .. "Z"
    end
    local fraction = string.format("%06d", us):gsub("0+$", "")
    return dt .. "." .. fraction .. "Z"
  end,

  clock = ba.clock,
  bytearray = ba.bytearray,
  timer = ba.timer,
  thread = ba.thread,
  xparser = xparser,
  parseJson = ba.json.decode,
  jsonNull = ba.json.null,
}

-- Preserve field access and enumeration without loading unused helpers.
return setmetatable(compat, {
  __index = function(t, name)
    if name == "xml2table" then
      t.xml2table = require("xml2table")
      return t.xml2table
    elseif name == "sleep" then
      t.sleep = require("socket").sleep
      return t.sleep
    end
  end,
  __pairs = function(t)
    local _ = t.xml2table
    local _ = t.sleep
    return next, t, nil
  end
})
