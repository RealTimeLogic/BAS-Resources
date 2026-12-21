-----------------------------------------------------------------------------
-- LuaSocket helper module
-- Author: Diego Nehab
-- RCS ID: $Id: core.lua,v 1.22 2005/11/22 08:33:29 diego Exp $
-----------------------------------------------------------------------------

-----------------------------------------------------------------------------
-- Declare module and import dependencies
-----------------------------------------------------------------------------
local base = _G
local string = require("string")
local math = require("math")
local core = require("socket.core")

local _ENV=sockcompat
base.sockcompat=nil

-----------------------------------------------------------------------------
-- Exported auxiliar functions
-----------------------------------------------------------------------------
function connect(address, port, laddress, lport)
    local sock, err = core.tcp()
    if not sock then return nil, err end
    if laddress then
	local res, err = sock:bind(laddress, lport, -1)
	if not res then return nil, err end
    end
    local res, err = sock:connect(address, port)
    if not res then return nil, err end
    return sock
end

function bind(host, port, backlog)
    local sock, err = core.tcp()
    if not sock then return nil, err end
    sock:setoption("reuseaddr", true)
    local res, err = sock:bind(host, port)
    if not res then return nil, err end
    res, err = sock:listen(backlog)
    if not res then return nil, err end
    return sock
end

try = newtry()

function choose(table)
    return function(name, opt1, opt2)
	if base.type(name) ~= "string" then
	    name, opt1, opt2 = "default", name, opt1
	end
	local f = table[name or "nil"]
	if not f then base.error("unknown key (".. base.tostring(name) ..")", 3)
	else return f(opt1, opt2) end
    end
end

-----------------------------------------------------------------------------
-- Socket sources and sinks, conforming to LTN12
-----------------------------------------------------------------------------
-- create namespaces inside LuaSocket namespace
sourcet = {}
sinkt = {}

BLOCKSIZE = 2048

-- Keep getfd, dirty and the transfer function on the same socket upvalue.
local function adapter(mode)
    return function(sock, length)
        local call
        if mode == "close-when-done" then
            call = function(self, chunk, err)
                if chunk then return sock:send(chunk) end
                sock:close()
                return 1
            end
        elseif mode == "keep-open" then
            call = function(self, chunk, err)
                if chunk then return sock:send(chunk) end
                return 1
            end
        elseif mode == "by-length" then
            call = function()
                if length <= 0 then return nil end
                local chunk, err = sock:receive(math.min(core.BLOCKSIZE, length))
                if err then return nil, err end
                length = length - string.len(chunk)
                return chunk
            end
        else
            local done
            call = function()
                if done then return nil end
                local chunk, err, partial = sock:receive(core.BLOCKSIZE)
                if not err then return chunk end
                if err ~= "closed" then return nil, err end
                sock:close()
                done = true
                return partial
            end
        end
        return base.setmetatable({
            getfd = function() return sock:getfd() end,
            dirty = function() return sock:dirty() end
        }, {__call = call})
    end
end

sinkt["close-when-done"] = adapter("close-when-done")
sinkt["keep-open"] = adapter("keep-open")
sinkt.default = sinkt["keep-open"]
sink = choose(sinkt)

sourcet["by-length"] = adapter("by-length")
sourcet["until-closed"] = adapter("until-closed")
sourcet.default = sourcet["until-closed"]
source = choose(sourcet)

return _ENV
