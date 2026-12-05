local function createHttpDirectory(self)
  local binaryServer = require("opcua.binary.server_connection_http").new(self.config, self.services, self.model)
  return binaryServer
end

local function addNodes(self, params)
  return self.services:addNodes(params)
end

local function addReferences(self, params)
  return self.services:addReferences(params)
end

local function deleteNodes(self, params)
  return self.services:deleteNodes(params)
end

local function deleteReferences(self, params)
  return self.services:deleteReferences(params)
end

local function emitEvent(self, params)
  return self.services:emitEvent(params)
end

local function validateEvent(self, params)
  return require("opcua.events.validate")(self.services.nodeset, params)
end

local function exportXmlModels(self, output, namespaceURIs)
  return self.model:exportXml(output, namespaceURIs)
end

local function extendServer(S)
  S.addNodes = addNodes
  S.addReferences = addReferences
  S.deleteNodes = deleteNodes
  S.deleteReferences = deleteReferences
  S.emitEvent = emitEvent
  S.validateEvent = validateEvent
  S.exportXmlModels = exportXmlModels
  if ba then
    S.createHttpDirectory = createHttpDirectory
  end
end

return extendServer
