local function createHttpDirectory(self)
  local binaryServer = require("opcua.binary.server_connection_http").new(self.config, self.services, self.model)
  return binaryServer
end

local function method(name)
  return function(self, params)
    local services = self.services
    return services[name](services, params)
  end
end

local function validateEvent(self, params)
  return require("opcua.events.validate")(self.services.nodeset, params)
end

local function exportXmlModels(self, output, namespaceURIs)
  return self.model:exportXml(output, namespaceURIs)
end

local function extendServer(S)
  S.addNodes = method("addNodes")
  S.addReferences = method("addReferences")
  S.deleteNodes = method("deleteNodes")
  S.deleteReferences = method("deleteReferences")
  S.emitEvent = method("emitEvent")
  S.validateEvent = validateEvent
  S.exportXmlModels = exportXmlModels
  if ba then
    S.createHttpDirectory = createHttpDirectory
  end
end

return extendServer
