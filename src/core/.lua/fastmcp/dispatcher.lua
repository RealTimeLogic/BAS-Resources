local FastMCP = require "fastmcp.engine"
local pcall=FastMCP.pcall
local Dispatcher = {}

local jsonEncode = ba.json.encode

local function jsonRpcError(id, code, message, data)
   local err = {
      code = code,
      message = tostring(message)
   }
   if data ~= nil then err.data = data end
   return {
      jsonrpc = "2.0",
      id = id,
      error = err
   }
end

local function stripMarker(t)
   if type(t) ~= "table" then return t end
   local out = {}
   for k, v in pairs(t) do
      if k ~= "fastmcpType" then out[k] = v end
   end
   return out
end

local function contentItem(item)
   if type(item) ~= "table" then
      return { type = "text", text = tostring(item) }
   end
   if item.type == "json" then
      -- Encode one array element so scalar JSON content also uses the native encoder.
      local encoded, err = jsonEncode({item.json or item.value or {}})
      if not encoded then return nil, err end
      return { type = "text", text = encoded:sub(2, -2) }
   end
   return stripMarker(item)
end

local function contentArray(content)
   local out = FastMCP.array()
   if type(content) ~= "table" then
      return FastMCP.array{ { type = "text", text = tostring(content) } }
   end
   for _, item in ipairs(content) do
      local converted, err = contentItem(item)
      if not converted then return nil, err end
      out[#out + 1] = converted
   end
   return out
end

function Dispatcher.toMcpToolResult(value)
   if FastMCP.isProtocolError(value) then return value end
   if FastMCP.isError(value) then
      local result = {
	 content = FastMCP.array{
	    { type = "text", text = value.message }
	 },
	 isError = true
      }
      if value.details ~= nil then result.structuredContent = value.details end
      if value.meta ~= nil then result._meta = value.meta end
      return result
   end
   if FastMCP.isToolResult(value) then
      local content, err = contentArray(value.content or {})
      if not content then return nil, err end
      local result = {
	 content = content,
	 structuredContent = value.structuredContent,
	 isError = value.isError == true,
	 _meta = value.meta
      }
      return result
   end
   if type(value) == "string" then
      return {
	 content = FastMCP.array{
	    { type = "text", text = value }
	 },
	 isError = false
      }
   end
   if type(value) == "table" then
      local encoded, err = jsonEncode(value)
      if not encoded then return nil, err end
      return {
	 content = FastMCP.array{
	    { type = "text", text = encoded }
	 },
	 structuredContent = value,
	 isError = false
      }
   end
   if value == nil then
      return { content = FastMCP.array(), isError = false }
   end
   return {
      content = FastMCP.array{
	 { type = "text", text = tostring(value) }
      },
      isError = false
   }
end

local function contentToResourceEntry(item, uri, defaultMimeType)
   item = item or {}
   local entry = {
      uri = item.uri or uri,
      mimeType = item.mimeType or defaultMimeType or "text/plain",
      _meta = item.meta
   }
   if item.blob ~= nil then
      entry.blob = ba.b64encode(item.blob)
   elseif item.blobBase64 ~= nil then
      entry.blob = item.blobBase64
   elseif item.text ~= nil then
      entry.text = tostring(item.text)
   elseif type(item.value) == "table" then
      local encoded, err = jsonEncode(item.value)
      if not encoded then return nil, err end
      entry.text = encoded
      entry.mimeType = item.mimeType or defaultMimeType or "application/json"
   elseif item.value ~= nil then
      entry.text = tostring(item.value)
   else
      entry.text = ""
   end
   return entry
end

function Dispatcher.toMcpResourceResult(value, uri, defaultMimeType)
   if FastMCP.isProtocolError(value) then return value end
   if FastMCP.isError(value) then
      return FastMCP.protocolError(-32603, value.message, value.details)
   end
   if FastMCP.isResourceResult(value) then
      local result = { contents = FastMCP.array(), _meta = value.meta }
      for _, item in ipairs(value.contents or {}) do
	 local entry, err = contentToResourceEntry(item, uri, defaultMimeType)
	 if not entry then return nil, err end
	 result.contents[#result.contents + 1] = entry
      end
      return result
   end
   if FastMCP.isResourceContent(value) then
      local entry, err = contentToResourceEntry(value, uri, value.mimeType or defaultMimeType)
      if not entry then return nil, err end
      return {
	 contents = FastMCP.array{
	    entry
	 }
      }
   end
   if type(value) == "table" then
      local encoded, err = jsonEncode(value)
      if not encoded then return nil, err end
      return {
	 contents = FastMCP.array{
	    {
	       uri = uri,
	       mimeType = defaultMimeType or "application/json",
	       text = encoded
	    }
	 }
      }
   end
   return {
      contents = FastMCP.array{
	 {
	    uri = uri,
	    mimeType = defaultMimeType or "text/plain",
	    text = value == nil and "" or tostring(value)
	 }
      }
   }
end

local function promptContent(content)
   if type(content) == "string" then
      return { type = "text", text = content }
   end
   if type(content) == "table" then
      if content.fastmcpType then return stripMarker(content) end
      return content
   end
   return { type = "text", text = tostring(content) }
end

function Dispatcher.toMcpPromptResult(value, prompt)
   if FastMCP.isProtocolError(value) then return value end
   if FastMCP.isError(value) then
      return FastMCP.protocolError(-32603, value.message, value.details)
   end

   local description = prompt and prompt.description or nil
   local meta = prompt and prompt.meta or nil

   if FastMCP.isPromptResult(value) then
      description = value.description or description
      meta = value.meta or meta
      value = value.messages or {}
   end

   if type(value) == "string" then
      return {
	 description = description,
	 messages = {
	    {
	       role = "user",
	       content = { type = "text", text = value }
	    }
	 },
	 _meta = meta
      }
   end

   local messages = FastMCP.array()
   if type(value) == "table" then
      for _, msg in ipairs(value) do
	 if type(msg) == "string" then
	    messages[#messages + 1] = {
	       role = "user",
	       content = { type = "text", text = msg }
	    }
	 elseif type(msg) == "table" then
	    messages[#messages + 1] = {
	       role = msg.role or "user",
	       content = promptContent(msg.content)
	    }
	 end
      end
   end

   return {
      description = description,
      messages = messages,
      _meta = meta
   }
end

local function serializedResult(result, err)
   if result ~= nil then return result end
   return FastMCP.protocolError(-32603, "Response serialization failed", tostring(err))
end

local cacheable = {
   ["server/discover"]=true, ["tools/list"]=true, ["prompts/list"]=true,
   ["resources/list"]=true, ["resources/templates/list"]=true, ["resources/read"]=true
}

local function isObject(value)
   return type(value) == "table" and value[1] == nil and not FastMCP.isArray(value)
end

local function invoke(mcp, method, params, ctx)
   if method == "server/discover" then
      return mcp:discover(ctx)
   elseif method == "tools/list" then
      return { tools = mcp:listTools(ctx) }
   elseif method == "resources/list" then
      return { resources = mcp:listResources(ctx) }
   elseif method == "resources/templates/list" then
      return { resourceTemplates = mcp:listResourceTemplates(ctx) }
   elseif method == "prompts/list" then
      return { prompts = mcp:listPrompts(ctx) }
   elseif method == "resources/read" then
      if type(params.uri) ~= "string" then return FastMCP.protocolError(-32602, "Expected a resource URI") end
      local value, component = mcp:readResource(params.uri, ctx)
      return serializedResult(Dispatcher.toMcpResourceResult(value, params.uri, component and component.mimeType))
   elseif method == "tools/call" or method == "prompts/get" then
      if type(params.name) ~= "string" or (params.arguments ~= nil and not isObject(params.arguments)) then
         return FastMCP.protocolError(-32602, "Expected a name and optional arguments object")
      end
      local args = params.arguments or {}
      if method == "tools/call" then
         return serializedResult(Dispatcher.toMcpToolResult(mcp:callTool(params.name, args, ctx)))
      end
      local value, prompt = mcp:getPrompt(params.name, args, ctx)
      return Dispatcher.toMcpPromptResult(value, prompt)
   end
   return FastMCP.protocolError(-32601, "Method not found: " .. method)
end

local function dispatch(mcp, msg, ctx)
   if not isObject(msg) then return jsonRpcError(nil, -32600, "Expected one JSON-RPC message") end
   local id = msg.id
   if id ~= nil and type(id) ~= "string" and (type(id) ~= "number" or id % 1 ~= 0) then
      return jsonRpcError(nil, -32600, "Invalid request ID")
   end
   if msg.jsonrpc ~= "2.0" or type(msg.method) ~= "string" or msg.result ~= nil or msg.error ~= nil then
      return jsonRpcError(id, -32600, "Invalid JSON-RPC message")
   end
   -- Notifications are one-way. They must never invoke request handlers.
   if id == nil then return nil end
   local params = msg.params
   local meta = isObject(params) and params._meta
   local version = isObject(meta) and meta["io.modelcontextprotocol/protocolVersion"]
   local capabilities = isObject(meta) and meta["io.modelcontextprotocol/clientCapabilities"]
   if type(version) ~= "string" or not isObject(capabilities) then
      return jsonRpcError(id, -32602, "Expected protocolVersion and clientCapabilities in params._meta")
   end
   if version ~= FastMCP.protocolVersion then
      return jsonRpcError(id, -32022, "Unsupported protocol version", {
         requested=version, supported=FastMCP.array{FastMCP.protocolVersion}
      })
   end
   local info = meta["io.modelcontextprotocol/clientInfo"]
   if info ~= nil and (not isObject(info) or type(info.name) ~= "string" or type(info.version) ~= "string") then
      return jsonRpcError(id, -32602, "Invalid clientInfo")
   end
   ctx.jsonrpcId, ctx.method, ctx.meta = id, msg.method, meta
   ctx.protocolVersion = version
   ctx.client = { info=info, capabilities=capabilities }
   local result = invoke(mcp, msg.method, params, ctx)
   if FastMCP.isProtocolError(result) then return jsonRpcError(id, result.code, result.message, result.data) end

   -- Copy metadata because a registered prompt or tool may reuse its table.
   local outMeta = {}
   for k, v in pairs(result._meta or {}) do outMeta[k] = v end
   outMeta["io.modelcontextprotocol/serverInfo"] = mcp:serverInfo()
   result._meta = outMeta
   result.resultType = "complete"
   if cacheable[msg.method] then
      result.ttlMs = 0
      result.cacheScope = "private"
   end
   return { jsonrpc="2.0", id=id, result=result }
end

function Dispatcher.dispatch(mcp, msg, ctx)
   local ok, response = pcall(dispatch, mcp, msg, ctx or {})
   if ok then return response end
   return jsonRpcError(type(msg) == "table" and msg.id or nil, -32603, "Internal error")
end

Dispatcher.jsonRpcError = jsonRpcError
Dispatcher.jsonEncode = jsonEncode

return Dispatcher
