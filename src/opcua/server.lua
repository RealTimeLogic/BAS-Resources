local trace = require("opcua.trace")
local const = require("opcua.const")
local AttributeId = const.AttributeId

local traceI = trace.inf
local traceE = trace.err
local fmt = string.format

local S = {}
S.__index = S


function S:initialize(initAddons)
  -- services responsible for business logic: sessions, address space etc.
  self.services = require("opcua.services").new(self.config, self.model)
  self.services:start()

  if type(initAddons) == "function" then
    initAddons(self.services)
  end
end

function S:run()
  local infOn = self.config.logging.services.infOn

  if self.config.httpDirName then
    local httpDirFunc = self:createHttpDirectory()
    local dir = ba.create.dir(self.config.httpDirName)
    dir:setfunc(httpDirFunc)
    dir:insert()
    self.httpDir = dir
  end

  for _,endpoint in ipairs(self.config.endpoints) do
    local endpointUrl = endpoint.endpointUrl
    if endpointUrl:find("opc.tcp://") then
      self.binaryServer = require("opcua.binary.server").new(endpoint, self.config, self.services, self.model)
      self.serverSock = require("opcua.socket_rtl").newServerSock(endpoint, self.config)
      self.serverSock:run(self.binaryServer)
    end
    if infOn then traceI(fmt("Ready endpoint: %s", endpointUrl)) end
  end

end

function S:shutdown()
  self.services:shutdown()
  if self.serverSock then
    self.serverSock:shutdown()
  end
  if self.httpDir then
    self.httpDir:unlink()
  end
end


local function browseParams(nodeId)
  return {
    NodeId = nodeId, -- nodeId we want to browse
    BrowseDirection = const.BrowseDirection.Forward,
    ReferenceTypeId = "i=33", -- HierarchicalReferences
    NodeClassMask = const.NodeClass.Unspecified,
    ResultMask = const.BrowseResultMask.All,
    IncludeSubtypes = true,
  }
end

function S:browse(params)
  local request = {
    RequestedMaxReferencesPerNode = 0,
    NodesToBrowse = {}
  }

  -- single node ID
  if type(params) == 'string' then
    request.NodesToBrowse[1] = browseParams(params)
  -- array of nodeIDs
  elseif type(params) == 'table' and params[1] ~= nil then
    for _,nodeId in ipairs(params) do
      table.insert(request.NodesToBrowse, browseParams(nodeId))
    end
  else
    -- manual
    request = params
  end

  return self.services:browse(request)
end

local function allAttributes(nodeId, attrs)
  for _ = 0, const.AttributeId.Max do
    table.insert(attrs, {NodeId=nodeId, AttributeId=AttributeId.Value})
  end
end

function S:read(params)
  local readParams = {}
  if type(params) == 'string' then
    local attrs = {}
    allAttributes(params, attrs)
    readParams.NodesToRead = attrs
  elseif type(params) == 'table' then
    if type(params[1]) == 'string' then
      local attrs = {}
      for _,nodeId in ipairs(params) do
        allAttributes(nodeId, attrs)
      end
      readParams.NodesToRead = attrs
    else
      readParams.NodesToRead = params
    end
  end

  return self.services:read(readParams)
end

function S:write(params)
  return self.services:write(params)
end

function S:setValueCallback(nodeId, callback)
  return self.services:setValueCallback(nodeId, callback)
end

function S:addWriteHook(nodeId, callback)
  return self.services:addWriteHook(nodeId, callback)
end

function S:removeWriteHook(nodeId, id)
  return self.services:removeWriteHook(nodeId, id)
end

function S:loadModels(modelSources)
  self.model:loadModels(modelSources)
  self.model:commit()
end

function S:createNamespace(namespaceUri)
  return self.model:createNamespace(namespaceUri)
end

-- The minimal distribution omits server APIs that require full-profile modules.
local extensionLoaded, extendServer = pcall(require, "opcua.server_ext")
if extensionLoaded then
  extendServer(S)
elseif not tostring(extendServer):find("module 'opcua.server_ext' not found:", 1, true) then
  error(extendServer, 0)
end

function S.new(config, model)
  if not config then
    config = {
      bufSize = 16384,
      securePolicies ={
        {
          securityPolicyUri = "http://opcfoundation.org/UA/SecurityPolicy#None"
        }
      }
    }

    local ip = "localhost"
    local s,err = ba.socket.connect("8.8.8.8",53)
    if err then
      traceE(fmt("opcua.server | Failed to detect local ip: %s", err))
    end

    if s then
      local _,_,ips = string.find(s:sockname(), "(%d+.%d+.%d+.%d+)")
      ip = ips
      s:close()
    end

    config.endpointUrl="opc.tcp://"..ip..":4841"
  end

  local uaConfig = require("opcua.config")
  config = uaConfig.server(config)
  local infOn = config.logging.services.infOn

  if infOn then traceI("Creating model") end
  if model == nil then
    if infOn then traceI("Loading OPCUA Model module") end
    local modelImport = require("opcua.model.init")
    if infOn then traceI("Loading base model") end
    model = modelImport.getBaseModel(config)
    if infOn then traceI("Base model loaded") end
  else
    if infOn then traceI("Using provided model") end
  end

  local srv = {
    config = config,
    model = model
  }

  setmetatable(srv, S)
  return srv
end

return S
