local tools = require("opcua.tools")
local compat = require("opcua.compat")
local n = require("opcua.node_id")
local s = require("opcua.status_codes")

local tins = table.insert

local BadDecodingError = s.BadDecodingError

local dec = {}
dec.__index = dec

function dec.bit()
  error(BadDecodingError)
end

function dec:boolean()
  local val = self:stackLastValue()
  if type(val) ~= "boolean" then
    error(BadDecodingError)
  end
  return val == true
end

function dec:stackLastValue()
  local val = self:stackLast()
  if type(val) == "table" and val.pos then
    local pos <const> = val.pos
    if pos == nil or pos > #val then
      error(BadDecodingError)
    end
    val.pos = pos + 1
    val = val[pos]
  end

  if type(val) == "boolean" then
    return val
  end

  return val ~= compat.jsonNull and val or nil
end

local function integer(lo, hi)
  return function(self)
    local v = self:stackLastValue()
    if type(v) ~= "number" or v < lo or v > hi then
      error(BadDecodingError)
    end
    return v
  end
end

dec.int8 = integer(-128, 127)
dec.uint8 = integer(0, 255)
dec.int16 = integer(-32768, 32767)
dec.uint16 = integer(0, 65535)
dec.int32 = integer(-2147483648, 2147483647)
dec.uint32 = integer(0, 4294967295)
dec.int64 = integer(math.mininteger, math.maxinteger)
dec.uint64 = integer(0, math.maxinteger)

function dec:float()
  local val = self:stackLastValue()
  if type(val) ~= "number" then
    error(BadDecodingError)
  end
  return val
end

dec.double = dec.float

function dec:dateTime()
  local str = self:stackLastValue()
  if type(str) ~= "string" then
    error(BadDecodingError)
  end

  if str == "0001-01-01T00:00:00Z" then
    return nil
  end

  return compat.timestamp(str)
end

function dec:string()
  local val = self:stackLastValue()
  if val ~= nil and type(val) ~= "string" then
    error(BadDecodingError)
  end
  return val
end

function dec:byteString()
  local val = self:string()
  return val and compat.b64decode(val)
end


dec.xmlElement = dec.string
dec.char = dec.uint8
dec.byte = dec.uint8
dec.sbyte = dec.int8
dec.statusCode = dec.uint32


function dec:guid()
  local str = self:string()
  if not tools.guidValid(str) then
    error(s.BadDecodingError)
  end

  return str
end

function dec:localizedText()
  local lt
  if self:stackLastValue() then
    self:beginObject()
    lt = {}
    self:beginField("Locale")
    if self:stackLastValue() then
      lt.Locale = self:string()
    end
    self:endField("Locale")

    self:beginField("Text")
    if self:stackLastValue() then
      lt.Text = self:string()
    end
    self:endField("Text")
    self:endObject()
  end

  return lt
end

function dec:qualifiedName()
  local name = {}
  self:beginObject()
  self:beginField("Name")
  if self:stackLastValue() then
    name.Name = self:string()
  end
  self:endField("Name")

  self:beginField("Uri")
  if self:stackLastValue() then
    name.ns = self:uint16()
  else
    name.ns = 0
  end
  self:endField("Uri")

  self:endObject()
  return name
end

function dec:nodeId()
  self:beginObject()

  local idType = 0
  -- IDtype is skipped for UInt32 IDs
  if self:stackLastValue()["IdType"] ~= nil then
    self:beginField("IdType")
    idType = self:uint8()
    self:endField("IdType")
  end

  self:beginField("Id")
  local nodeIdType
  if idType == nil then
    local valType = type(self:stackLastValue())
    if valType == "number" then
      idType = 0
    elseif valType == "string" then
      idType = 1
    else
      error(s.BadDecodingError)
    end
  end
  local id
  if idType == 0 then
    id = self:uint32()
    nodeIdType = n.FourByte
  elseif idType == 1 then
    id = self:string()
    nodeIdType = n.String
  elseif idType == 2 then
    id = self:guid()
    nodeIdType = n.Guid
  elseif idType == 3 then
    id = self:byteString()
    nodeIdType = n.ByteString
  else
    error(s.BadDecodingError)
  end
  self:endField("Id")

  local ns = 0
  self:beginField("NamespaceIndex")
  if self:stackLastValue() then
    ns = self:uint16()
  end
  self:endField("NamespaceIndex")

  self:beginField("NamespaceUri")
  if self:stackLastValue() then
    if ns then
      error(s.BadDecodingError)
    end
    ns = self:string()
  end
  self:endField("NamespaceUri")

  local si
  self:beginField("ServerIndex")
  if self:stackLastValue() then
    si = self:uint32()
  end
  self:endField("ServerIndex")

  if ns < 0 or ns > 0xFF then
    error(s.BadDecodingError)
  end

  self:endObject()

  return n.toString(id,ns,si, nodeIdType)
end

dec.expandedNodeId = dec.nodeId

function dec:variant(model)
  local v = {}

  local last = self:stackLast()
  local vt

  local t = type(last)
  local hasBody = (t == 'table' and last.Body ~= nil)
  if hasBody then
    self:beginObject()
    self:beginField("Type")
    vt = self:int32()
    self:endField("Type")
  else
    local l = last
    if t == 'table' and last[1] then
      t = type(last[1])
      l = last[1]
    end

    if t == 'number' then
      local _,e = math.modf(l)
      if e == 0 then
        vt = 8 -- Int64
      else
        vt = 11 -- Double
      end
    elseif t == 'string' then
      vt = 12
    elseif t == 'boolean' then
      vt = 1
    else -- I don't know how to decode complex structures..
      error(s.BadDecodingError)
    end
  end

  local decFunc = tools.variantMethod(self, vt)
  if vt ~= 0 and not decFunc then
    error(s.BadDecodingError)
  end

  if hasBody then
    self:beginField("Body")
    last = self:stackLast()
  end

  local val
  local isArray = type(last) == 'table' and last[1] ~= nil
  if decFunc then
    if isArray then
      local arrLen = self:beginArray()

      val = {}
      for _=1,arrLen do
        local curVal = decFunc(self, model)
        tins(val, curVal)
      end

      self:endArray()
    else
      val = decFunc(self, model)
    end
  end

  if hasBody then
    self:endField("Body")
    self:endObject()
  end

  v.Type = vt
  v.IsArray = isArray
  v.Value = val

  return v
end


function dec:dataValue(model)
  self:beginObject()
  local v = {}

  self:beginField("Value")
  if self:stackLastValue() then
    v = self:variant(model)
  end
  self:endField("Value")

  self:beginField("StatusCode")
  if self:stackLastValue() then
    v.StatusCode = self:statusCode()
  end
  self:endField("StatusCode")

  self:beginField("SourceTimestamp")
  if self:stackLastValue() then
    v.SourceTimestamp = self:dateTime()
  end
  self:endField("SourceTimestamp")

  self:beginField("ServerTimestamp")
  if self:stackLastValue() then
    v.ServerTimestamp = self:dateTime()
  end
  self:endField("ServerTimestamp")

  self:beginField("SourcePicoseconds")
  if self:stackLastValue() then
    v.SourcePicoseconds = self:uint16()
  end
  self:endField("SourcePicoseconds")

  self:beginField("ServerPicoseconds")
  if self:stackLastValue() then
    v.ServerPicoseconds = self:uint16()
  end
  self:endField("ServerPicoseconds")

  self:endObject()

  return v
end

function dec:diagnosticInfo()
  self:beginObject()

  local v = {}

  self:beginField("SymbolicId")
  if self:stackLastValue() then
    v.SymbolicId = self:int32()
  end
  self:endField("SymbolicId")

  self:beginField("NamespaceURI")
  if self:stackLastValue() then
    v.NamespaceURI = self:int32()
  end
  self:endField("NamespaceURI")

  self:beginField("Locale")
  if self:stackLastValue() then
    v.Locale = self:int32()
  end
  self:endField("Locale")

  self:beginField("LocalizedText")
  if self:stackLastValue() then
    v.LocalizedText = self:int32()
  end
  self:endField("LocalizedText")

  self:beginField("AdditionalInfo")
  if self:stackLastValue() then
    v.AdditionalInfo = self:string()
  end
  self:endField("AdditionalInfo")

  self:beginField("InnerStatusCode")
  if self:stackLastValue() then
    v.InnerStatusCode = self:statusCode()
  end
  self:endField("InnerStatusCode")

  self:beginField("InnerDiagnosticInfo")
  if self:stackLastValue() then
    v.InnerDiagnosticInfo = self:diagnosticInfo()
  end
  self:endField("InnerDiagnosticInfo")

  self:endObject()

  return v
end


function dec:extensionObject(decoder)
  self:beginObject()

  self:beginField("TypeId")
  local encodedId = self:nodeId()
  self:endField("TypeId")

  local extObject = decoder:getExtObject(encodedId)
  local v = {
    TypeId = extObject and extObject.DataTypeId or encodedId
  }

  if extObject then
    if self:stackLast()["Encoding"] ~= compat.jsonNull then
      self:beginField("Encoding")
      local encoding = self:uint32()
      if encoding ~= 0 then
        v.Encoding = encoding
      end
      self:endField("Encoding")
    end

    self:beginField("Body")
    if self:stackLast() ~= compat.jsonNull then
      v.Body = decoder:Decode(v.TypeId)
    end
    self:endField("Body")
  end

  self:endObject()

  if not tools.extensionObjectValid(v) then
    error(BadDecodingError)
  end
  return v
end

function dec:beginField(name)
  local last = self:stackLast()
  local val = last[name]
  if type(val) == 'boolean' then
    self:stackPush(val)
  else
    self:stackPush(val or compat.jsonNull)
  end
end

function dec:endField()
  self:stackPop()
end

function dec:beginObject()
  if self.stack == nil then
    local data = tostring(self.data)
    self.stack = {compat.parseJson(data)}
  end
  self:stackPush(self:stackLastValue())
end

function dec:endObject()
  self:stackPop()
  if #self.stack == 1 then
    self.stack = nil
  end
end

function dec:beginArray()
  local last = self:stackLast()
  if last == compat.jsonNull then
    return -1
  end
  if type(last) ~= "table" then
    error(BadDecodingError)
  end
  last.pos = 1
  return #last
end

function dec:endArray()
  local last = self:stackLast()
  if last == compat.jsonNull then
    return
  end
  if type(last) ~= "table" then
    error(BadDecodingError)
  end
  last.pos = nil
end

function dec:stackPush(v)
  tins(self.stack, v)
end

function dec:stackPop()
  local stack = self.stack
  stack[#stack] = nil
end


function dec:stackLast()
  if self.stack == nil then
    local data = tostring(self.data)
    local ok, res = pcall(compat.parseJson, data)
    if not ok then
      error(BadDecodingError)
    end
    self.stack = {res}
  end

  local stack = self.stack
  local len = #stack
  return stack[len], stack[len - 1]
end

function dec.new(str)
  local res = {
    data = str,
  }

  setmetatable(res, dec)
  return res
end

return dec
