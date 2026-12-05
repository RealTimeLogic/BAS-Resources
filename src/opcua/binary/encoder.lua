local StatusCode = require("opcua.status_codes")
local nodeId = require("opcua.node_id")
local tools = require("opcua.tools")
local const = require("opcua.const")
local compat = require("opcua.compat")
local VariantType = const.VariantType

local modf = math.modf
local floor = math.floor
local tointeger = math.tointeger
local pack = string.pack

local BadEncodingError = StatusCode.BadEncodingError

local enc={}
enc.__index=enc

function enc:bit(num, size)
  if type(num) == "boolean" then
    num = (num == true and 1 or 0)
  elseif type(num) ~= "number" then
    error(BadEncodingError)
  end

  if size == nil or size == 1 then
    size = 1
    num = (num ~= 0 and 1 or 0)
  end

  if size < 1 then
    error(BadEncodingError)
  end

  for _=1,size do
    if self.bits_count < 0 or self.bits_count > 8 then
      error("Internal error: invalid number of bits: "..tostring(self.bits_count))
    end

    self.bits = self.bits | ((num & 1) << self.bits_count)
    self.bits_count = self.bits_count + 1

    if self.bits_count == 8 then
      self.data:pushBack(self.bits)
      self.bits_count = 0
      self.bits = 0
    end

    num = num >> 1
  end
end

function enc:int8(val)
  if self.bits_count ~= 0 or type(val) ~= "number" or val % 1 ~= 0 or not tointeger(val) or
      val < -128 or val > 127 then
    error(BadEncodingError)
  end

  self.data:pushBack(pack("<i1", val))
end

function enc:uint8(val)
  if self.bits_count ~= 0 or type(val) ~= "number" or val % 1 ~= 0 or not tointeger(val) or
      val < 0 or val > 255 then
    error(BadEncodingError)
  end

  self.data:pushBack(pack("<I1", val))
end

function enc:int16(val)
  if self.bits_count ~= 0 or type(val) ~= "number" or val % 1 ~= 0 or not tointeger(val) or
      val < -32768 or val > 32767 then
    error(BadEncodingError)
  end

  self.data:pushBack(pack("<i2", val))
end

function enc:uint16(val)
  if self.bits_count ~= 0 or type(val) ~= "number" or val % 1 ~= 0 or not tointeger(val) or
      val < 0 or val > 65535 then
    error(BadEncodingError)
  end

  self.data:pushBack(pack("<I2", val))
end

function enc:int32(val)
  if self.bits_count ~= 0 or type(val) ~= "number" or val % 1 ~= 0 or not tointeger(val) or
      val < -2147483648 or val > 2147483647 then
    error(BadEncodingError)
  end

  self.data:pushBack(pack("<i4", val))
end

function enc:uint32(val)
  if self.bits_count ~= 0 or type(val) ~= "number" or val % 1 ~= 0 or not tointeger(val) or
      val < 0 or val > 4294967295 then
    error(BadEncodingError)
  end

  self.data:pushBack(pack("<I4", val))
end

function enc:int64(val)
  if self.bits_count ~= 0 or type(val) ~= "number" or val % 1 ~= 0 or not tointeger(val) or
      val < math.mininteger or val > math.maxinteger then
    error(BadEncodingError)
  end

  self.data:pushBack(pack("<i8", val))
end

function enc:uint64(val)
  if self.bits_count ~= 0 or type(val) ~= "number" or val % 1 ~= 0 or not tointeger(val) or
      val < 0 or val > math.maxinteger then
    error(BadEncodingError)
  end

  self.data:pushBack(pack("<I8", val))
end

function enc:float(val)
  if self.bits_count ~= 0 or type(val) ~= "number" then
    error(BadEncodingError)
  end

  self.data:pushBack(pack("<f", val))
end

function enc:double(val)
  if self.bits_count ~= 0 or type(val) ~= "number" then
    error(BadEncodingError)
  end

  self.data:pushBack(pack("<d", val))
end

function enc:boolean(v)
  if type(v) == 'boolean' then
    self:uint8(v and 1 or 0)
  else
    error("invalid boolean type")
  end
end

function enc:array(val)
  if type(val) == "string" then
    self.data:pushBack(val)
  elseif type(val) == "table" then
    for i = 1, #val do
      self:char(val[i])
    end
  else
    error(BadEncodingError)
  end
end

function enc:string(v)
  if v == nil then
    self:int32(-1)
  else
    self:int32(#v)
    self:array(v)
  end
end


enc.char = enc.uint8
enc.byte = enc.uint8
enc.sbyte = enc.int8
enc.statusCode = enc.uint32
enc.byteString = enc.string

function enc:dateTime(v)
  if v == nil then
    self:int64(0)
    return
  end
  if type(v) == "string" then
    v = compat.timestamp(v)
  end

  local secs, fraction = modf(v)
  local ms = floor(fraction * 1000 + 0.5)
  -- Integer arithmetic preserves the 100 ns ticks since 1601 exactly.
  self:int64((secs + 11644473600) * 10000000 + ms * 10000)
end

function enc:localizedText(v)
  self:bit(v.Locale ~= nil and 1 or 0, 1)
  self:bit(v.Text ~= nil and 1 or 0, 1)
  self:bit(0, 6)
  if v.Locale ~= nil then
    self:string(v.Locale)
  end
  if v.Text ~= nil then
    self:string(v.Text)
  end
end

function enc:nodeId(v)
  local id -- id value
  local ns = 0  -- namespace index
  local nsUri
  local si -- server index

  local idType -- mask of NodeId Type with NodeIdType | HasServiceIndex | HasNamespaceUri
  local idEnc  -- encoding function of Id
  local nsiEnc = self.uint16 -- namespace Index endcoding func

  if type(v) == 'table' and v.id ~= nil then
    id = v.id
    if v.ns ~= nil then
      if type(v.ns) == 'number' then
        ns = v.ns
      elseif type(v.ns) == 'string' then
        nsUri = v.ns
      end
    end
    si = v.srv
    idType = v.type
  elseif type(v) == 'string' and not tools.guidValid(v) then
    v = nodeId.fromString(v)
    idType = v.type
    id = v.id
    if type(v.ns) == 'number' then
      ns = v.ns
    elseif type(v.ns) == 'string' then
      nsUri = v.ns
    end
  si = v.srv
  else
    id = v
  end

  if ns < 0 or ns > 0xFF then
    error(BadEncodingError)
  end

  if idType == nil or idType == nodeId.Numeric then
    if type(id) == 'number' then
      if id < 0 then
        error(BadEncodingError)
      end
      if id <= 0xFF and ns == 0 and nsUri == nil then
        idType = nodeId.TwoByte
      else
        if id <= 0xFFFF then
          idType = nodeId.FourByte
        elseif id <= 0xFFFFFFFF then
          idType = nodeId.Numeric
        else
          error(BadEncodingError)
        end
      end
    elseif tools.guidValid(id) then
      idType = nodeId.Guid
    elseif type(id) == 'string' then
      idType = nodeId.String
    elseif type(id) == 'table' then
      idType = nodeId.ByteString
    else
      error(BadEncodingError)
    end
  end

  if idType == nodeId.TwoByte then
    idEnc = self.uint8
    nsiEnc = nil
  elseif idType == nodeId.FourByte then
    idEnc = self.uint16
    nsiEnc = self.uint8
  elseif idType == nodeId.Numeric then
    idType = nodeId.Numeric
    idEnc = self.uint32
  elseif idType == nodeId.String then
    idEnc = self.string
  elseif idType == nodeId.Guid then
    idEnc = self.guid
  elseif idType == nodeId.ByteString then
    idEnc = self.byteString
  else
    error(BadEncodingError)
  end

  if si ~= nil then
    if type(si) ~= 'number' or si < 0 then
      error(BadEncodingError)
    end
    idType = idType | nodeId.ServerIndexFlag
  end

  if nsUri ~= nil then
    idType = idType | nodeId.NamespaceUriFlag
  end

  -- Node ID fields mask
  self:uint8(idType)

  -- namespace index
  if nsiEnc ~= nil then
    nsiEnc(self, ns)
  end

  -- Node ID value
  idEnc(self, id)

  -- namespace Uri
  if nsUri ~= nil then
    self:string(nsUri)
  end

  -- Server Index
  if si ~= nil then
    self:uint32(si)
  end
end

enc.expandedNodeId = enc.nodeId

function enc:variant(v, model)
  local data = v.Value
  local encFunc
  local vt = v.Type

  if vt == VariantType.Null then
    self:byte(0)
    return
  elseif vt == VariantType.Boolean then
    encFunc = self.boolean
  elseif vt == VariantType.SByte then
    encFunc = self.sbyte
  elseif vt == VariantType.Byte then
    encFunc = self.byte
  elseif vt == VariantType.Int16 then
    encFunc = self.int16
  elseif vt == VariantType.UInt16 then
    encFunc = self.uint16
  elseif vt == VariantType.Int32 then
    encFunc = self.int32
  elseif vt == VariantType.UInt32 then
    encFunc = self.uint32
  elseif vt == VariantType.Int64 then
    encFunc = self.int64
  elseif vt == VariantType.UInt64 then
    encFunc = self.uint64
  elseif vt == VariantType.Float then
    encFunc = self.float
  elseif vt == VariantType.Double then
    encFunc = self.double
  elseif vt == VariantType.String then
    encFunc = self.string
  elseif vt == VariantType.DateTime then
    encFunc = self.dateTime
  elseif vt == VariantType.Guid then
    encFunc = self.guid
  elseif vt == VariantType.ByteString then
    encFunc = self.byteString
  elseif vt == VariantType.XmlElement then
    encFunc = self.xmlElement
  elseif vt == VariantType.NodeId then
    encFunc = self.nodeId
  elseif vt == VariantType.ExpandedNodeId then
    encFunc = self.expandedNodeId
  elseif vt == VariantType.StatusCode then
    encFunc = self.statusCode
  elseif vt == VariantType.QualifiedName then
    encFunc = self.qualifiedName
  elseif vt == VariantType.LocalizedText then
    encFunc = self.localizedText
  elseif vt == VariantType.ExtensionObject then
    encFunc = self.extensionObject
  elseif vt == VariantType.DataValue then
    encFunc = self.dataValue
  elseif vt == VariantType.Variant then
    encFunc = self.variant
  elseif vt == VariantType.DiagnosticInfo then
    encFunc = self.diagnosticInfo
  else
    for _,_ in pairs(v) do
      error(BadEncodingError)
    end
    self:byte(0)
    return
  end

  local nullableScalar = not v.IsArray and
    (vt == VariantType.String or
     vt == VariantType.ByteString or
     vt == VariantType.XmlElement)
  assert(data ~= nil or nullableScalar)
  assert(vt ~= nil)
  assert(encFunc ~= nil)

  self:bit(vt, 6)
  if v.ArrayDimensions ~= nil then
    self:bit(1, 1)
  else
    self:bit(0, 1)
  end

  if v.IsArray then
    self:bit(1, 1) -- ArrayLengthSpecified =
    self:int32(#data)
    for i =1,#data do
      encFunc(self, data[i], model)
    end
  else
    self:bit(0, 1) -- ArrayLengthSpecified = 0
    encFunc(self, data, model)
  end

  if v.ArrayDimensions ~= nil then
    self:int32(#v.ArrayDimensions)
    for _,dim in ipairs(v.ArrayDimensions) do
      self:int32(dim)
    end
  end
end

-------------------------------------
----- ExtensionObject ---------------
-------------------------------------

-- Small helper class that calculates size of serialized data.
local function newSizeQ()
  local sizeQ = {
    pushBack = function(self, data)
      local size = type(data) == "number" and 1 or #data
      self.size = self.size + size
    end,

    clear=function(self)
      self.size = 0
    end,
  }

  return sizeQ
end

function enc:extensionObject(v, encoder)
  if not tools.extensionObjectValid(v) then
    error(BadEncodingError)
  end
  local typeId = v.TypeId
  local body = v.Body
  local extObject, encF
  if encoder then
    extObject, encF = encoder:getExtObject(typeId)
  end

  self:expandedNodeId(
    extObject and
      extObject:getEncodingNodeId(encoder.CodecType) or typeId)
  self:bit(body ~= nil and 1 or 0, 1)
  self:bit(0, 7)
  if body ~= nil then
    -- Extension object body is encoded as bytestring.
    -- To encode extension object as byte string we should know its size
    -- To calculate size we use a helper class instead buffer.
    -- After calculating size we encode extension object.
    if encF then
      local extBuf = self.extBuf
      local extEnc = self.extEnc
      if extEnc == nil then
        extBuf = newSizeQ()
        extEnc = enc.new(extBuf)
        self.extEnc = extEnc
        self.extBuf = extBuf
      end
      extBuf:clear()
      -- calculate size of extension object
      local serializer = encoder.Serializer
      encoder.Serializer = extEnc
      local suc, result = pcall(encF, encoder, body, typeId)
      encoder.Serializer = serializer
      if not suc then
        error(result)
      end
      -- serialize size
      self:uint32(extBuf.size)
      -- serialize extension object
      encF(encoder, body, typeId)
    else
      self:byteString(body)
    end
  end
end

--------------------------------------
--- MessageHeader
--------------------------------------
-- headerType - values from HeaderType
-- chunkType - values from ChunkType
-- chunkSize of message chunk
function enc:messageHeader(headerType, chunkType, chunkSize)
  self:array(headerType)
  self:array(chunkType)
  self:uint32(chunkSize)
end

--------------------------------------
--- secureMessageHeader
--------------------------------------
-- headerType - values from HeaderType
-- chunkType - values from ChunkType
-- chunkSize of message chunk
-- channelId of message chunk

function enc:secureMessageHeader(headerType, chunkType, chunkSize, channelId)
  self:array(headerType)
  self:array(chunkType)
  self:uint32(chunkSize)
  self:uint32(channelId)
end

-------------------------------------
--- AsymmetricSecurityHeader
--------------------------------------

function enc:asymmetricSecurityHeader(securityPolicyUri, senderCertificate, receiverCertificateThumbprint)
  self:string(securityPolicyUri)
  self:byteString(senderCertificate)
  self:byteString(receiverCertificateThumbprint)
end

--------------------------------------
--- SymmetricSecurityHeader
--------------------------------------

function enc:symmetricSecurityHeader(val)
  self:uint32(val.TokenId)
end

--------------------------------------
--- SequenceHeader
--------------------------------------

function enc:sequenceHeader(val)
  self:uint32(val.SequenceNumber)
  self:uint32(val.RequestId)
end

--------------------------------------
--- MessageFooter
--------------------------------------

function enc:messageFooter(val)
  self:uint8(val.PaddingSize)
  self:array(val.Padding)
  self:uint8(val.ExtraPaddingSize)
  self:array(val.Signature)
end

--------------------------------------
--- Hello message content
--------------------------------------

function enc:hello(val)
  self:uint32(val.ProtocolVersion)
  self:uint32(val.ReceiveBufferSize)
  self:uint32(val.SendBufferSize)
  self:uint32(val.MaxMessageSize)
  self:uint32(val.MaxChunkCount)
  self:string(val.EndpointUrl)
end

--------------------------------------
--- Acknowledge message content
--------------------------------------

function enc:acknowledge(val)
  self:uint32(val.ProtocolVersion)
  self:uint32(val.ReceiveBufferSize)
  self:uint32(val.SendBufferSize)
  self:uint32(val.MaxMessageSize)
  self:uint32(val.MaxChunkCount)
end

--------------------------------------
--- Error content
--------------------------------------

function enc:error(val)
  self:uint32(val.Error)
  self:string(val.Reason)
end

function enc:diagnosticInfo(v)
  self:bit(v.SymbolicId ~= nil and 1 or 0, 1)
  self:bit(v.NamespaceURI ~= nil and 1 or 0, 1)
  self:bit(v.LocalizedText ~= nil and 1 or 0, 1)
  self:bit(v.Locale ~= nil and 1 or 0, 1)
  self:bit(v.AdditionalInfo ~= nil and 1 or 0, 1)
  self:bit(v.InnerStatusCode ~= nil and 1 or 0, 1)
  self:bit(v.InnerDiagnosticInfo ~= nil and 1 or 0, 1)
  self:bit(0, 1)
  if v.SymbolicId ~= nil then
    self:int32(v.SymbolicId)
  end
  if v.NamespaceURI ~= nil then
    self:int32(v.NamespaceURI)
  end
  if v.Locale ~= nil then
    self:int32(v.Locale)
  end
  if v.LocalizedText ~= nil then
    self:int32(v.LocalizedText)
  end
  if v.AdditionalInfo ~= nil then
    self:string(v.AdditionalInfo)
  end
  if v.InnerStatusCode ~= nil then
    self:statusCode(v.InnerStatusCode)
  end
  if v.InnerDiagnosticInfo ~= nil then
    self:diagnosticInfo(v.InnerDiagnosticInfo)
  end
end

function enc:guid(v)
  assert(type(v) == 'string')

  local d1,d2,d3,d4,d5,d6,d7,d8,d9,d10,d11 =
  string.match(v, "^(%x%x%x%x%x%x%x%x)-(%x%x%x%x)-(%x%x%x%x)-(%x%x)(%x%x)-(%x%x)(%x%x)(%x%x)(%x%x)(%x%x)(%x%x)$")

  if not (d1 and d2 and d3 and d4 and d5 and d6 and d7 and d8 and d9 and d10 and d11) then
    error(StatusCode.BadDecodingError)
  end

  self:uint32(tonumber(d1, 16))
  self:uint16(tonumber(d2, 16))
  self:uint16(tonumber(d3, 16))
  self:byte(tonumber(d4, 16))
  self:byte(tonumber(d5, 16))
  self:byte(tonumber(d6, 16))
  self:byte(tonumber(d7, 16))
  self:byte(tonumber(d8, 16))
  self:byte(tonumber(d9, 16))
  self:byte(tonumber(d10, 16))
  self:byte(tonumber(d11, 16))
end

enc.xmlElement = enc.string

function enc:qualifiedName(v)
  self:uint16(v.ns or 0)
  self:string(v.Name)
end

function enc:dataValue(v, model)
  local valueSpecified =
    v.Type ~= nil and v.Type ~= VariantType.Null
  self:bit(valueSpecified and 1 or 0, 1)
  self:bit(v.StatusCode ~= nil and 1 or 0, 1)
  self:bit(v.SourceTimestamp ~= nil and 1 or 0, 1)
  self:bit(v.ServerTimestamp ~= nil and 1 or 0, 1)
  self:bit(v.SourcePicoseconds ~= nil and 1 or 0, 1)
  self:bit(v.ServerPicoseconds ~= nil and 1 or 0, 1)
  self:bit(0, 2)
  if valueSpecified then
    self:variant(v, model)
  end
  if v.StatusCode ~= nil then
    self:statusCode(v.StatusCode)
  end
  if v.SourceTimestamp ~= nil then
    self:dateTime(v.SourceTimestamp)
  end
  if v.ServerTimestamp ~= nil then
    self:dateTime(v.ServerTimestamp)
  end
  if v.SourcePicoseconds ~= nil then
    self:uint16(v.SourcePicoseconds)
  end
  if v.ServerPicoseconds ~= nil then
    self:uint16(v.ServerPicoseconds)
  end
end

local nilFunc = function() end
enc.beginField = nilFunc
enc.endField = nilFunc
enc.beginObject = nilFunc
enc.endObject = nilFunc
enc.endArray = nilFunc

function enc:beginArray(size)
  self:int32(size)
end

function enc.new(q)
  local res = {
    data = q,
    bits_count = 0,
    bits = 0,
  }
  setmetatable(res, enc)
  return res
end

return enc
