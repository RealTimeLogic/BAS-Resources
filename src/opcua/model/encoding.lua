local StatusCode = require("opcua.status_codes")

local tins = table.insert
local fmt = string.format

local dbg = false

local function getTypeInfo(codec, nodeId)
  if type(nodeId) == "table" then
    return nodeId
  end
  local info = codec.model.Nodes:getTypeInfo(nodeId)
  if info == nil then
    error("No TypeInfo for node: " .. nodeId)
  end
  return info
end

local Codec <const> = {
  bit = function(s, ...) return s.Serializer:bit(...) end,
  boolean = function(s, ...) return s.Serializer:boolean(...) end,
  int8 = function(s, ...) return s.Serializer:int8(...) end,
  uint8 = function(s, ...) return s.Serializer:uint8(...) end,
  byte = function(s, ...) return s.Serializer:byte(...) end,
  int16 = function(s, ...) return s.Serializer:int16(...) end,
  uint16 = function(s, ...) return s.Serializer:uint16(...) end,
  int32 = function(s, ...) return s.Serializer:int32(...) end,
  uint32 = function(s, ...) return s.Serializer:uint32(...) end,
  int64 = function(s, ...) return s.Serializer:int64(...) end,
  uint64 = function(s, ...) return s.Serializer:uint64(...) end,
  float = function(s, ...) return s.Serializer:float(...) end,
  double = function(s, ...) return s.Serializer:double(...) end,
  dateTime = function(s, ...) return s.Serializer:dateTime(...) end,
  string = function(s, ...) return s.Serializer:string(...) end,
  guid = function(s, ...) return s.Serializer:guid(...) end,
  byteString = function(s, ...) return s.Serializer:byteString(...) end,
  xmlElement = function(s, ...) return s.Serializer:xmlElement(...) end,
  nodeId = function(s, ...) return s.Serializer:nodeId(...) end,
  expandedNodeId = function(s, ...) return s.Serializer:expandedNodeId(...) end,
  statusCode = function(s, ...) return s.Serializer:statusCode(...) end,
  qualifiedName = function(s, ...) return s.Serializer:qualifiedName(...) end,
  localizedText = function(s, ...) return s.Serializer:localizedText(...) end,
  diagnosticInfo = function(s, ...) return s.Serializer:diagnosticInfo(...) end,
  array = function(s, ...) return s.Serializer:array(...) end,

  variant = function(s, ...)
    if s.IsEncoder then
      return s.Serializer:variant(..., s)
    end
    return s.Serializer:variant(s)
  end,

  dataValue = function(s, ...)
    if s.IsEncoder then
      return s.Serializer:dataValue(..., s)
    end
    return s.Serializer:dataValue(s)
  end,

  extensionObject = function(s, ...)
    if s.IsEncoder then
      return s.Serializer:extensionObject(..., s)
    end
    return s.Serializer:extensionObject(s)
  end,

  beginField = function(s, name) return s.Serializer:beginField(name) end,
  endField = function(s, name) return s.Serializer:endField(name) end,
  beginObject = function(s) return s.Serializer:beginObject() end,
  endObject = function(s) return s.Serializer:endObject() end,
  beginArray = function(s, ...) return s.Serializer:beginArray(...) end,
  endArray = function(s, ...) return s.Serializer:endArray(...) end,
  stackLast = function(s)
    return s.Serializer:stackLast()
  end,

  hello = function(s, ...) return s.Serializer:hello(...) end,
  acknowledge = function(s, ...) return s.Serializer:acknowledge(...) end
}

Codec["i=1"] = Codec.boolean
Codec["i=2"] = Codec.int8
Codec["i=3"] = Codec.uint8
Codec["i=4"] = Codec.uint16
Codec["i=5"] = Codec.uint16
Codec["i=6"] = Codec.int32
Codec["i=7"] = Codec.uint32
Codec["i=8"] = Codec.int64
Codec["i=9"] = Codec.uint64
Codec["i=10"] = Codec.float
Codec["i=11"] = Codec.double
Codec["i=13"] = Codec.dateTime
Codec["i=294"] = Codec.dateTime
Codec["i=12"] = Codec.string
Codec["i=14"] = Codec.guid
Codec["i=15"] = Codec.byteString
Codec["i=16"] = Codec.xmlElement
Codec["i=17"] = Codec.nodeId
Codec["i=18"] = Codec.expandedNodeId
Codec["i=19"] = Codec.statusCode
Codec["i=20"] = Codec.qualifiedName
Codec["i=21"] = Codec.localizedText
Codec["i=25"] = Codec.diagnosticInfo
Codec["i=26"] = "error" -- Number
Codec["i=27"] = "error" -- Integer
Codec["i=28"] = "error" -- UInteger
Codec["i=23"] = Codec.dataValue
Codec["i=24"] = Codec.variant

-- NOTE: Decoding enum not to strings but to numbers
-- Search function for decoding base type node
local function encodeEnum(self, val, dataType)
  if type(val) == "string" then
    local fields = getTypeInfo(self, dataType):iterateFields()
    for _, field in fields do
      if field.Name == val then
        val = field.Value
        break
      end
    end
  end
  self:uint32(val)
end

local function decodeEnum(self, dataType)
  local val = self:uint32()
  local fields = getTypeInfo(self, dataType):iterateFields()
  if fields then
    for _, field in fields do
      if field.Value == val then
        return field.Name
      end
    end
  end
  error(StatusCode.BadDecodingError)
end

local function encodeStructure(self, struct, typeInfo)
  local fields, fieldCount =
    getTypeInfo(self, typeInfo):iterateFields()
  local enc = self
  if not fields or fieldCount == 0 then
    return enc:extensionObject(struct, self.model)
  end

  enc:beginObject()
  for _, field in fields do
    local dataType = field.DataType
    local fieldTypeInfo = getTypeInfo(self, dataType)
    local baseId = fieldTypeInfo:getBaseId()
    local encF = self[baseId]
    if not encF then
      error("No encoder for type: " .. dataType)
    end
    enc:beginField(field.Name)

    local val = struct[field.Name]
    if field.ValueRank == 1 then
      if dbg then print("encoding array: "..field.Name) end
      local sz = val == nil and -1 or #val
      enc:beginArray(sz)
      for i=1,sz do
        if dbg then print("encoding array element"..tostring(i)) end
        encF(enc, val[i], fieldTypeInfo)
      end
      enc:endArray(sz)
    else
      if dbg then print("encoding field: " .. field.Name) end
      if type(encF) == "string" then
        error("No encoder for node: " .. field.Name)
      end
      encF(enc, val, fieldTypeInfo)
    end
    enc:endField(field.Name)
  end
  enc:endObject()
end

local function decodeStructure(self, typeInfo)
  local struct = {}
  local dec = self
  dec:beginObject()
  local fields, fieldCount =
    getTypeInfo(self, typeInfo):iterateFields()
  if not fields or fieldCount == 0 then
    struct = dec:extensionObject(self.model)
  else
    for _, field in fields do
      if dbg then print(fmt("decoding field: %s (%s)", field.Name, field.DataType)) end
      local dataType = field.DataType
      local fieldTypeInfo = getTypeInfo(self, dataType)
      local baseId = fieldTypeInfo:getBaseId()
      local decF = self[baseId]
      if not decF then
        error("No decoder for type: " .. dataType)
      end
      dec:beginField(field.Name)
      local val
      if field.ValueRank == 1 then
        if dbg then print("decoding array") end
        local size = dec:beginArray()
        if size > -1 then
          if dbg then print("array size: " .. size) end
          val = {}
          for i = 1, size do
            if dbg then print("decoding array element: " .. i) end
            tins(val, decF(dec, fieldTypeInfo))
          end
        end
        dec:endArray()
      else
        val = decF(dec, fieldTypeInfo)
      end
      struct[field.Name] = val
      dec:endField(field.Name)
    end
  end

  dec:endObject()

  return struct
end

local function encode(self, nodeId, value)
  local typeInfo = getTypeInfo(self, nodeId)
  local baseId = typeInfo:getBaseId()
  local enc = self[baseId]
  if not enc then
    error("No encoder for node: " .. typeInfo:getDataTypeNodeId())
  end
  enc(self, value, typeInfo)
end

local function decode(self, nodeId)
  local typeInfo = getTypeInfo(self, nodeId)
  local dec = self[typeInfo:getBaseId()]
  if not dec then
    error("No decoder for node: " .. typeInfo:getDataTypeNodeId())
  end
  return dec(self, typeInfo)
end

function Codec:getExtObject(nodeId)
  local extObject = self.model.Nodes:getTypeInfo(nodeId)
  local encF = extObject and self[extObject:getBaseId()]
  return extObject, encF
end

local function createCodec(model, serializer, codecType, isEncoder)
  assert(codecType == "Binary" or codecType == "Json", fmt("unsupported OPC UA encoding: %s", codecType))

  local codec = {
    CodecType = codecType,
    model = model,
    Serializer = serializer,
    IsEncoder = isEncoder,
    -- Preserve access to the underlying decoder for transport and Pub/Sub code.
    Deserializer = not isEncoder and serializer or nil,
    ["i=22"] = isEncoder and encodeStructure or decodeStructure,
    ["i=29"] = isEncoder and encodeEnum or Codec.uint32,
  }

  if isEncoder then
    codec.encodeEnum = encodeEnum
    codec.encodeStructure = encodeStructure
    codec.Encode = encode
    codec.BinaryEncode = encode
    codec.JsonEncode = encode
  else
    codec.decodeEnum = decodeEnum
    codec.decodeStructure = decodeStructure
    codec.Decode = decode
    codec.BinaryDecode = decode
    codec.JsonDecode = decode
  end

  local name = isEncoder and "Encoder" or "Decoder"
  return setmetatable(codec, {
    __index = Codec,
    __newindex = function()
      error(name .. " is read-only")
    end
  })
end

return {
  CreateEncoder = function(model, serializer, codecType)
    return createCodec(model, serializer, codecType, true)
  end,
  CreateDecoder = function(model, deserializer, codecType)
    return createCodec(model, deserializer, codecType, false)
  end,
}
