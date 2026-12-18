local FastMCP = require "fastmcp.engine"
local Dispatcher = require "fastmcp.dispatcher"
local Http = {}
local Streamable = {}
Streamable.__index = Streamable

local function respond(cmd, origin, status, message, limit, challenge)
   cmd:reset()
   if origin then
      cmd:setheader("Access-Control-Allow-Origin", origin)
      cmd:setheader("Vary", "Origin")
   end
   if challenge then
      cmd:setheader("WWW-Authenticate", challenge)
      cmd:setheader("Cache-Control", "no-store")
      if origin then cmd:setheader("Access-Control-Expose-Headers", "WWW-Authenticate") end
   end
   if status == 405 then cmd:setheader("Allow", "POST, OPTIONS") end
   if status == 204 then
      cmd:setheader("Access-Control-Allow-Methods", "POST, OPTIONS")
      cmd:setheader("Access-Control-Allow-Headers", "Content-Type, Accept, Authorization, MCP-Protocol-Version, Mcp-Method, Mcp-Name")
   end
   if not message then
      cmd:setstatus(status)
      cmd:setheader("Content-Length", "0")
      return
   end
   local encoded = Dispatcher.jsonEncode(message)
   if not encoded or #encoded > limit then
      status = 500
      encoded = Dispatcher.jsonEncode(Dispatcher.jsonRpcError(message.id, -32603, "Response serialization failed or exceeded limit"))
      if not encoded or #encoded > limit then
         cmd:setstatus(status)
         cmd:setheader("Content-Length", "0")
         return
      end
   end
   cmd:setstatus(status)
   cmd:setheader("Content-Type", "application/json")
   cmd:write(encoded)
end

local function readBody(cmd, maxBytes)
   local declared = tonumber(cmd:header("Content-Length") or "")
   if declared and declared > maxBytes then return nil, "Request body too large", 413 end
   local body = {}
   local bytes = 0
   local ok = pcall(function()
      for data in cmd:rawrdr() do
         bytes = bytes + #data
         if bytes > maxBytes then error("Request body too large") end
         body[#body + 1] = data
      end
   end)
   if not ok then
      if bytes > maxBytes then return nil, "Request body too large", 413 end
      return nil, "Cannot read request body", 400
   end
   return table.concat(body)
end

local function decodeJsonDocument(body)
   local values = table.pack(pcall(ba.json.decode, body))
   if not values[1] or values.n ~= 2 or values[2] == nil then
      return nil, "Expected one JSON document"
   end
   return values[2]
end

local function firstHeaderValue(value)
   if type(value) ~= "string" then return nil end
   value = value:match("^%s*([^,]+)") or value
   value = value:gsub("^%s+", ""):gsub("%s+$", "")
   return value ~= "" and value or nil
end

local function forwardedParam(value, name)
   value = firstHeaderValue(value)
   if not value then return nil end
   local pattern = name .. '="?([^";,]+)"?'
   return value:match(pattern)
end

local function safeHost(value)
   value = firstHeaderValue(value)
   if not value or value:find("[\r\n]") then return nil end
   if not value:match("^[%w%-%._:%[%]]+$") then return nil end
   return value
end

local function safeProto(value)
   value = string.lower(firstHeaderValue(value) or "")
   if value == "http" or value == "https" then return value end
   return nil
end

local function requestServer(cmd, trustForwardedHeaders)
   local forwarded = trustForwardedHeaders and cmd:header("Forwarded") or nil
   local host = (trustForwardedHeaders and safeHost(cmd:header("X-Forwarded-Host"))) or
	 (trustForwardedHeaders and safeHost(forwardedParam(forwarded, "host"))) or safeHost(cmd:header("Host"))
   if not host then return nil end
   local proto = (trustForwardedHeaders and safeProto(cmd:header("X-Forwarded-Proto"))) or
	 (trustForwardedHeaders and safeProto(forwardedParam(forwarded, "proto"))) or
	 (cmd:issecure() and "https" or "http")
   return {
      origin = proto .. "://" .. host,
      host = host,
      protocol = proto,
      advisory = true
   }
end

local function newContext(cmd, request, trustForwardedHeaders, identity)
   local server = requestServer(cmd, trustForwardedHeaders)
   return {
      identity = identity,
      requestId = request.id ~= nil and tostring(request.id) or nil,
      headers = {
         origin = cmd:header("Origin"),
         accept = cmd:header("Accept"),
         contentType = cmd:header("Content-Type"),
         protocolVersion = cmd:header("MCP-Protocol-Version"),
         authorization = not identity and cmd:header("Authorization") or nil,
         host = cmd:header("Host"),
         forwardedHost = cmd:header("X-Forwarded-Host"),
         forwardedProto = cmd:header("X-Forwarded-Proto"),
         forwarded = cmd:header("Forwarded")
      },
      server = server,
      serverOrigin = server and server.origin or nil,
      log = function(level, message) tracep(false, level, "MCP", message) end
   }
end

local function acceptsBoth(value)
   local json, sse
   for part in (value or ""):lower():gmatch("[^,]+") do
      local media = part:match("^%s*([^;%s]+)")
      local q = part:match(";%s*q%s*=%s*([%d.]+)")
      if not q or (tonumber(q) or 0) > 0 then
         if media == "application/json" then json = true end
         if media == "text/event-stream" then sse = true end
      end
   end
   return json and sse
end

local function decodeName(value)
   if not value then return nil end
   local payload = value:match("^=%?base64%?(.*)%?=$")
   if payload then
      -- Round-trip the encoding since the BAS decoder also accepts Base64url.
      local ok, decoded = pcall(ba.b64decode, payload)
      if ok and decoded and ba.b64encode(decoded) == payload then return decoded end
      return nil
   end
   if value:find("[^\t -~]") or value:find("^%s") or value:find("%s$") then return nil end
   return value
end

local function headerMismatch(cmd, req)
   local version = cmd:header("MCP-Protocol-Version")
   local params = type(req.params) == "table" and req.params or {}
   local meta = type(params._meta) == "table" and params._meta or {}
   local declared = meta["io.modelcontextprotocol/protocolVersion"]
   if not version or version == "" or (declared ~= nil and version ~= declared) then
      return "MCP-Protocol-Version"
   end
   if cmd:header("Mcp-Method") ~= req.method then return "Mcp-Method" end
   local name
   if req.method == "tools/call" or req.method == "prompts/get" then
      name = params.name
   elseif req.method == "resources/read" then
      name = params.uri
   else
      if cmd:header("Mcp-Name") then return "Mcp-Name" end
      return
   end
   if type(name) ~= "string" or decodeName(cmd:header("Mcp-Name")) ~= name then return "Mcp-Name" end
end

local statusByCode = {
   [-32700]=400, [-32600]=400, [-32601]=404, [-32602]=400,
   [-32020]=400, [-32021]=400, [-32022]=400, [-32001]=403
}

function Streamable:handle(cmd)
   local origin = cmd:header("Origin")
   local method = cmd:method()
   local function reply(status, message, challenge)
      return respond(cmd, origin, status, message, self.maxResponseBytes, challenge)
   end
   local function reject(status, code, reason, id)
      return reply(status, Dispatcher.jsonRpcError(id, code, reason))
   end

   if self.authorizeOrigin then
      local ok, allowed, reason = FastMCP.pcall(self.authorizeOrigin, origin, cmd, {})
      if not ok or not allowed then
         origin = nil
         return reject(403, -32001, ok and reason or "Forbidden")
      end
   elseif origin then
      origin = nil
      return reject(403, -32001, "Origin forbidden")
   end
   if method == "OPTIONS" then return reply(204) end
   if method ~= "POST" then return reply(405) end
   local identity
   if self.authenticate then
      -- Authentication errors can contain credentials. Never trace or reflect them.
      local ok, principal, status, challenge = pcall(self.authenticate, cmd)
      if not ok then return reply(503) end
      if not principal then
         status = status or 403
         if status ~= 400 and status ~= 401 and status ~= 403 and status ~= 503 then
            return reply(503)
         end
         if challenge ~= nil and (type(challenge) ~= "string" or #challenge > 4096 or
                                  challenge:find("[^ -~]")) then
            return reply(503)
         end
         return reply(status, nil, challenge)
      end
      if type(principal) ~= "table" then return reply(503) end
      identity = principal
   end
   if not acceptsBoth(cmd:header("Accept")) then
      return reject(406, -32600, "Accept must include application/json and text/event-stream")
   end
   local contentType = (cmd:header("Content-Type") or ""):lower()
   local media = (contentType .. ";"):match("^%s*([^;]-)%s*;")
   if media ~= "application/json" then
      return reject(415, -32600, "Content-Type must be application/json")
   end

   local body, err, status = readBody(cmd, self.maxRequestBodyBytes)
   if not body then return reject(status or 400, -32600, err) end
   local req, parseErr = decodeJsonDocument(body)
   if req == nil then return reject(400, -32700, parseErr) end
   if type(req) ~= "table" or body:match("^%s*%[") then
      return reject(400, -32600, "Expected one JSON-RPC message")
   end
   -- Header requirements apply to requests. A notification has no response ID.
   if req.id ~= nil and type(req.method) == "string" and req.jsonrpc == "2.0" then
      local mismatch = headerMismatch(cmd, req)
      if mismatch then
         return reject(400, -32020, "Missing or mismatched header: " .. mismatch ..
                       " (MCP " .. FastMCP.protocolVersion .. ")", req.id)
      end
   end
   local ctx = newContext(cmd, req, self.trustForwardedHeaders, identity)
   local response = Dispatcher.dispatch(self.mcp, req, ctx)
   if not response then return reply(202) end
   return reply(response.error and statusByCode[response.error.code] or 200, response)
end

function Http.streamable(mcp, options)
   options = options or {}
   local self = setmetatable({
      mcp = mcp,
      authorizeOrigin = options.authorizeOrigin,
      authenticate = options.authenticate,
      trustForwardedHeaders = options.trustForwardedHeaders == true,
      maxRequestBodyBytes = options.maxRequestBodyBytes or 1024 * 1024,
      maxResponseBytes = options.maxResponseBytes or 4 * 1024 * 1024
   }, Streamable)
   assert(self.authenticate == nil or type(self.authenticate) == "function", "authenticate must be a function")
   assert(self.maxRequestBodyBytes > 0 and self.maxResponseBytes > 0, "byte limits must be positive")
   return self
end

return Http
