local function loadXml(self, ...)
  local provider = self.Nodes.provider
  local encodeValues = provider.encodeValues

  -- XML values are static model data and may be much larger than the fixed
  -- runtime DataValue buffer. Keep them raw during import. Later writes still
  -- use the provider's normal binary encoding.
  provider.encodeValues = false
  local result = table.pack(pcall(
    require("opcua.model.load_xml"), self, ...))
  provider.encodeValues = encodeValues

  if not result[1] then
    error(result[2], 0)
  end
  return table.unpack(result, 2, result.n)
end

local function createOutput(output)
  if type(output) == "function" then
    return output
  end

  local file = output
  local owned = false
  if type(output) == "string" then
    local err
    file, err = io.open(output, "wb")
    if not file then
      error("could not open output file '" .. output .. "': " ..
        tostring(err), 0)
    end
    owned = true
  elseif io.type(output) ~= "file" then
    error("output must be a filename, file handle, or function", 0)
  end

  local function write(chunk)
    local result, err = file:write(chunk)
    if result == nil then
      error(err or "could not write output", 0)
    end
  end
  return write, owned and file or nil
end

local function exportModel(self, exporter, output, namespaceURIs)
  local write, ownedFile = createOutput(output)
  local result = table.pack(pcall(
    exporter, self, write, namespaceURIs))

  if ownedFile then
    local closed, closeError = ownedFile:close()
    if result[1] and not closed then
      result = table.pack(false,
        closeError or "could not close output file")
    end
  end

  if not result[1] then
    error(result[2], 0)
  end
  return table.unpack(result, 2, result.n)
end

local function exportXml(self, output, namespaceURIs)
  return exportModel(
    self, require("opcua.model.export_xml"), output, namespaceURIs)
end

local function exportPacked(self, output, namespaceURIs)
  return exportModel(
    self, require("opcua.model.export_packed"), output, namespaceURIs)
end

local function createJsonEncoder(self, bta)
  local encoder = require("opcua.json.encoder")
  local serializer = encoder.new(bta)

  return require("opcua.model.encoding").CreateEncoder(
    self, serializer, "Json")
end

local function createJsonDecoder(self, bta)
  local decoder = require("opcua.json.decoder")
  local serializer = decoder.new(bta)

  return require("opcua.model.encoding").CreateDecoder(
    self, serializer, "Json")
end

local function extendModel(Model)
  Model.loadXml = loadXml
  Model.exportXml = exportXml
  Model.exportPacked = exportPacked
  Model.createJsonEncoder = createJsonEncoder
  Model.createJsonDecoder = createJsonDecoder
end

return extendModel
