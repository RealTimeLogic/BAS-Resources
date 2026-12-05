local const = require("opcua.const")
local hierarchy = require("opcua.model.hierarchy")
local numericRange = require("opcua.numeric_range")
local status = require("opcua.status_codes")
local tools = require("opcua.tools")

local Attr = const.AttributeId
local DataType = const.DataTypeId
local NodeClass = const.NodeClass
local ValueRank = const.ValueRank
local BaseEventType = "i=2041"
local HierarchicalReferences = const.ReferenceType.HierarchicalReferences

local M = {}

local function target(node)
  return {
    declarationId = node.Attrs.NodeId,
    nodeClass = node.Attrs.NodeClass,
    dataType = node.Attrs.DataType,
    valueRank = node.Attrs.Rank,
  }
end

local function relativePath(nodes, operand)
  local browsePath = operand.BrowsePath
  local elements = browsePath and browsePath.Elements
  if type(elements) ~= "table" then
    return nil, status.BadFilterOperandInvalid
  end

  local count = 0
  for index, element in pairs(elements) do
    if type(index) ~= "number" or index % 1 ~= 0 or index < 1 or index > #elements or type(element) ~= "table" then
      return nil, status.BadFilterOperandInvalid
    end
    count = count + 1
    if not tools.qualifiedNameValid(element.TargetName) then
      return nil, status.BadBrowseNameInvalid
    end
    local referenceType = nodes[element.ReferenceTypeId]
    if not referenceType or referenceType.Attrs.NodeClass ~= NodeClass.ReferenceType then
      return nil, status.BadReferenceTypeIdInvalid
    end
    if type(element.IsInverse) ~= "boolean" or type(element.IncludeSubtypes) ~= "boolean" then
      return nil, status.BadFilterOperandInvalid
    end
  end
  if count ~= #elements then
    return nil, status.BadFilterOperandInvalid
  end
  return elements, status.Good
end

local function resolveDeclaration(nodes, eventType, path)
  local success, node = pcall(nodes.resolveTypePath, nodes, eventType, path)
  if not success then
    if node == status.BadNoMatch then
      return
    end
    error(node)
  end
  return node
end

local function indexable(nodes, targetInfo)
  if targetInfo.nodeClass ~= NodeClass.Variable then
    return false
  end
  if targetInfo.valueRank ~= ValueRank.Scalar then
    return true
  end
  return hierarchy.isSubtype(nodes, targetInfo.dataType, DataType.String) or hierarchy.isSubtype(nodes, targetInfo.dataType, DataType.ByteString)
end

local function attributeValid(attributeId, targetInfo, simple)
  if attributeId == Attr.Value then
    return targetInfo.nodeClass == NodeClass.Variable or not simple and targetInfo.nodeClass == NodeClass.VariableType
  elseif attributeId ~= Attr.NodeId then
    return false
  elseif not simple then
    return true
  end
  return targetInfo.nodeClass == NodeClass.Object
end

local function validateTargets(nodes, resolved, simple)
  local rangeValid = resolved.indexRange == nil
  if resolved.staticTarget then
    if not attributeValid(resolved.attributeId, resolved.staticTarget, simple) then
      return nil, status.BadAttributeIdInvalid
    end
    rangeValid = rangeValid or indexable(nodes, resolved.staticTarget)
  end
  for _, targetInfo in pairs(resolved.targets) do
    if not attributeValid(resolved.attributeId, targetInfo, simple) then
      return nil, status.BadAttributeIdInvalid
    end
    rangeValid = rangeValid or indexable(nodes, targetInfo)
  end
  if not rangeValid then
    return nil, status.BadTypeMismatch
  end
  return resolved, status.Good
end

local function resolve(nodes, operand, simple)
  if type(operand.Alias) ~= "string" then
    return nil, status.BadFilterOperandInvalid
  end

  local typeId = operand.NodeId
  local typeNode = nodes[typeId]
  if not typeNode then
    return nil, simple and status.BadTypeDefinitionInvalid or status.BadNodeIdUnknown
  end
  local nodeClass = typeNode.Attrs.NodeClass
  local eventType = nodeClass == NodeClass.ObjectType and hierarchy.isSubtype(nodes, typeId, BaseEventType)
  if simple and not eventType then
    return nil, status.BadTypeDefinitionInvalid
  end
  if not simple and nodeClass ~= NodeClass.ObjectType and nodeClass ~= NodeClass.VariableType and nodeClass ~= NodeClass.DataType and nodeClass ~= NodeClass.ReferenceType then
    return nil, status.BadNodeClassInvalid
  end

  local path, code = relativePath(nodes, operand)
  if code ~= status.Good then
    return nil, code
  end

  local attributeId = operand.AttributeId
  if attributeId ~= Attr.Value and attributeId ~= Attr.NodeId then
    return nil, status.BadAttributeIdInvalid
  end

  local indexRange
  indexRange, code = numericRange.parse(operand.IndexRange)
  if code ~= status.Good then
    return nil, code
  end

  local names = {}
  for i, element in ipairs(path) do
    names[i] = element.TargetName
  end
  local resolved = {
    nodeId = typeId,
    alias = operand.Alias,
    browsePath = tools.copy(path),
    pathKey = tools.composeBrowsePath(names),
    attributeId = attributeId,
    indexRange = indexRange,
    empty = #path == 0,
    targets = {},
  }

  if not eventType then
    local declaration = typeNode
    if not resolved.empty then
      local success
      success, declaration = pcall(nodes.resolvePath, nodes, typeNode, path)
      if not success then
        if declaration == status.BadNoMatch then
          return nil, status.BadNodeIdUnknown
        end
        error(declaration)
      end
    end
    resolved.staticTarget = target(declaration)
    return validateTargets(nodes, resolved, simple)
  end

  local applicableTypes = nodes:getSubtypes(typeId)
  if resolved.empty then
    for eventTypeId in pairs(applicableTypes) do
      resolved.targets[eventTypeId] = {
        declarationId = eventTypeId,
        nodeClass = NodeClass.Object,
      }
    end
    return validateTargets(nodes, resolved, simple)
  end

  if typeId ~= BaseEventType and not resolveDeclaration(nodes, typeNode, path) then
    return nil, status.BadNodeIdUnknown
  end

  for eventTypeId in pairs(applicableTypes) do
    local declaration = resolveDeclaration(nodes, nodes[eventTypeId], path)
    if declaration then
      resolved.targets[eventTypeId] = target(declaration)
    end
  end
  if next(resolved.targets) == nil then
    return nil, status.BadNodeIdUnknown
  end
  return validateTargets(nodes, resolved, simple)
end

function M.resolve(nodes, operand)
  return resolve(nodes, operand, false)
end

function M.resolveSimple(nodes, operand)
  local elements = {}
  for i, name in ipairs(operand.BrowsePath) do
    elements[i] = {
      ReferenceTypeId = HierarchicalReferences,
      IsInverse = false,
      IncludeSubtypes = true,
      TargetName = name,
    }
  end
  return resolve(nodes, {
    NodeId = operand.TypeDefinitionId,
    Alias = "",
    BrowsePath = {Elements = elements},
    AttributeId = operand.AttributeId,
    IndexRange = operand.IndexRange,
  }, true)
end

-- objectIds maps path keys to visible Object NodeIds; "" is the Event NodeId, not sourceNode.
function M.evaluate(operand, event)
  local targetInfo = operand.targets[event.eventType] or operand.staticTarget
  if not targetInfo then
    return tools.variant.null()
  end

  if operand.attributeId == Attr.Value then
    local value = event.fields[operand.pathKey]
    if not value then
      return tools.variant.null()
    end
    local selected = numericRange.apply(operand.indexRange, value)
    return selected or tools.variant.null()
  end

  if not operand.staticTarget and (operand.empty or targetInfo.nodeClass == NodeClass.Object) then
    local nodeId = event.objectIds and event.objectIds[operand.pathKey]
    if not nodeId then
      return tools.variant.null()
    end
    return tools.variant.nodeid(nodeId)
  end
  return tools.variant.nodeid(targetInfo.declarationId)
end

return M
