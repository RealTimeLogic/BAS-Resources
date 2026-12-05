local const = require("opcua.const")
local hierarchy = require("opcua.model.hierarchy")
local status = require("opcua.status_codes")
local tools = require("opcua.tools")

-- Validate application Event fields against EventType declarations and the
-- shared Variant representation rules.

local NodeClass = const.NodeClass
local VariantType = const.VariantType
local ValueRank = const.ValueRank

local BaseEventType = "i=2041"
local BaseDataType = "i=24"
local Enumeration = const.DataTypeId.Enumeration

local function declaredField(nodes, eventType, path)
  local relativePath = {}
  for index, name in ipairs(path) do
    relativePath[index] = {TargetName = name}
  end

  local success, field = pcall(nodes.resolveTypePath, nodes, eventType, relativePath)
  if not success then
    if field == status.BadNoMatch then
      error(status.BadBrowseNameInvalid)
    end
    error(field)
  end
  if field.Attrs.NodeClass ~= NodeClass.Variable then
    error(status.BadBrowseNameInvalid)
  end
  return field
end

local function valueRankMatches(field, value)
  local rank = field.Attrs.Rank or ValueRank.Scalar
  if rank == ValueRank.Any then return true end

  local dimensions = -1
  if value.IsArray then
    dimensions = value.ArrayDimensions and #value.ArrayDimensions or 1
  end
  if rank == ValueRank.Scalar then
    return dimensions == -1
  elseif rank == ValueRank.ScalarOrOneDimension then
    return dimensions == -1 or dimensions == 1
  elseif rank == ValueRank.OneOrMoreDimensions then
    return dimensions > 0
  end
  return dimensions == rank
end

local function extensionObjectTypeMatches(nodes, value, dataType)
  if value.Type ~= VariantType.ExtensionObject then return false end
  local values = value.IsArray and value.Value or {value.Value}
  if type(values) ~= "table" then return false end
  for _, extensionObject in ipairs(values) do
    if type(extensionObject) ~= "table" or
        not hierarchy.isSubtype(nodes, extensionObject.TypeId, dataType) then
      return false
    end
  end
  return true
end

local function dataTypeMatches(nodes, field, value)
  if not tools.variantValid(value) then return false end
  if value.Type == VariantType.Null then return true end

  local valueTypeId = tools.getVariantTypeId(value)
  local dataType = field.Attrs.DataType or BaseDataType
  if dataType == BaseDataType then return true end
  local typeInfo = nodes:getTypeInfo(dataType)
  local baseType = typeInfo and typeInfo:getBaseId()
  if baseType == Enumeration then
    return value.Type == VariantType.Int32
  elseif baseType == const.DataTypeId.Structure then
    return extensionObjectTypeMatches(nodes, value, dataType)
  elseif baseType then
    return valueTypeId == baseType
  end
  return hierarchy.isSubtype(nodes, valueTypeId, dataType)
end

local function validateField(nodes, eventType, path, value)
  local field = declaredField(nodes, eventType, path)
  if not dataTypeMatches(nodes, field, value) or
      not valueRankMatches(field, value) then
    error(status.BadTypeMismatch)
  end
end

local function validateFields(nodes, eventType, values)
  if values == nil then return end
  if type(values) ~= "table" then error(status.BadInvalidArgument) end

  for name, value in pairs(values) do
    local path = tools.parseBrowsePath(name)
    if name ~= tools.composeBrowsePath(path) then
      error(status.BadBrowseNameInvalid)
    end
    validateField(nodes, eventType, path, value)
  end
end

local function validateBaseFields(params)
  if params.EventId ~= nil and
      (not tools.byteStringValid(params.EventId) or #params.EventId == 0) then
    error(status.BadTypeMismatch)
  end
  if params.Time ~= nil and not tools.doubleValid(params.Time) then
    error(status.BadTypeMismatch)
  end
  if params.SourceName ~= nil and type(params.SourceName) ~= "string" then
    error(status.BadTypeMismatch)
  end
  if params.Message ~= nil and not tools.localizedTextValid(params.Message) then
    error(status.BadTypeMismatch)
  end
  if params.Severity ~= nil and not tools.uint16Valid(params.Severity) then
    error(status.BadTypeMismatch)
  end
end

return function(nodes, params)
  if type(params) ~= "table" then error(status.BadInvalidArgument) end
  validateBaseFields(params)
  local eventTypeId = params.EventType or BaseEventType
  local eventType = nodes[eventTypeId]
  if not eventType or
      eventType.Attrs.NodeClass ~= NodeClass.ObjectType or
      not hierarchy.isSubtype(nodes, eventTypeId, BaseEventType) then
    error(status.BadTypeDefinitionInvalid)
  end
  validateFields(nodes, eventType, params.Fields)
  return true
end
