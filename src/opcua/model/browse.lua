local const = require("opcua.const")
local StatusCode = require("opcua.status_codes")
local address_space_create = require("opcua.model.address_space")
local hierarchy = require("opcua.model.hierarchy")
local tools = require("opcua.tools")
local Null = require("opcua.node_id").Null

local tins = table.insert
local tremove = table.remove

local BadBrowseNameInvalid = StatusCode.BadBrowseNameInvalid
local BadNodeClassInvalid = StatusCode.BadNodeClassInvalid
local BadReferenceTypeIdInvalid = StatusCode.BadReferenceTypeIdInvalid
local BadDuplicateReferenceNotAllowed = StatusCode.BadDuplicateReferenceNotAllowed
local BadInvalidSelfReference = StatusCode.BadInvalidSelfReference
local BadInternalError = StatusCode.BadInternalError
local BadNoMatch = StatusCode.BadNoMatch
local BadNodeIdUnknown = StatusCode.BadNodeIdUnknown
local BadNodeAttributesInvalid = StatusCode.BadNodeAttributesInvalid
local BadTypeDefinitionInvalid = StatusCode.BadTypeDefinitionInvalid
local BadAttributeIdInvalid = StatusCode.BadAttributeIdInvalid

local VariantType = const.VariantType
local NodeClass = const.NodeClass
local ValueRank = const.ValueRank
local AccessLevel = const.AccessLevel
local AttributeId = const.AttributeId
local DataTypeId = const.DataTypeId

local HasTypeDefinition = "i=40"
local HasProperty = "i=46"
local HasComponent = "i=47"
local Organizes = "i=35"
local HasSubtype = "i=45"
local HasEncoding = "i=38"

local BaseObjectTypeNodeId = "i=58"
local BaseDataVariableType = "i=63"
local RootNodeId = "i=84"
local FolderTypeId = "i=61"

local PropertyTypeIdNodeId = "i=68"

local function createQualifiedName(name)
  if type(name) == "string" then
    name = {Name = name}
  elseif not tools.qualifiedNameValid(name) then
    error(BadBrowseNameInvalid)
  end
  return name
end

local function createBaseNode(model, nodes, nodeClass, browseName, nodeId)
  if nodeId == nil or nodeId == Null then
    nodeId = model:newNodeId()
  end

  browseName = createQualifiedName(browseName)

  local node = nodes:newNode(nodeId, nodeClass)
  node.Attrs.BrowseName = browseName
  node.Attrs.DisplayName = {Text = browseName.Name}
  return node
end

local function getVariableDataTypeId(variant)
  if not variant then
    return BaseDataVariableType
  end
  if variant.Type == VariantType.ExtensionObject then
    if variant.IsArray and variant.Value and variant.Value[1] then
      return variant.Value[1].TypeId
    elseif variant.Value then
      return variant.Value.TypeId
    end
    return BaseDataVariableType
  end
  return tools.getVariantTypeId(variant)
end

local function getNode(nodes, nodeId)
  local node = nodes[nodeId]
  if node == nil then
    error(BadNodeIdUnknown)
  end

  return node
end

local function toNode(nodes, obj, default)
  if type(obj) == "string" then
    return getNode(nodes, obj)
  elseif type(obj) == "table" then
    if obj.Node ~= nil then
      return obj.Node
    elseif obj.Attrs ~= nil then
      return obj
    end
  elseif obj == nil and default ~= nil then
    return toNode(nodes, default)
  end

  error(BadInternalError)
end

local function toClassNode(nodes, obj, default, class)
  local node = toNode(nodes, obj, default)
  if (node.Attrs.NodeClass & class) == 0 then
    error(BadNodeClassInvalid)
  end
  return node
end

local function toRefTypeNode(nodes, obj, default)
  local node = toNode(nodes, obj, default)
  if node.Attrs.NodeClass ~= NodeClass.ReferenceType then
    error(BadReferenceTypeIdInvalid)
  end
  return node
end

local function toObjectTypeNode(nodes, obj, default)
  return toClassNode(nodes, obj, default, NodeClass.ObjectType)
end

local function toVariableTypeNode(nodes, obj, default)
  return toClassNode(nodes, obj, default, NodeClass.VariableType)
end

local function createVariableNode(model, nodes, browseName, value, variableTypeNode, nodeId)
  -- Only mandatory Variable attributes
  local rank = ValueRank.Any
  local dataType
  local arrayDimensions = nil

  if value ~= nil then
    if not tools.dataValueValid(value) then
      error(BadNodeAttributesInvalid)
    end
    if value.IsArray then
      if value.ArrayDimensions and value.ArrayDimensions[1] ~= nil and value.ArrayDimensions[2] == nil then
        rank = ValueRank.OneDimension
      else
        rank = ValueRank.Any
      end
      if value.ArrayDimensions then
        arrayDimensions = value.ArrayDimensions
      end
    else
      rank = ValueRank.Scalar
    end
    dataType = getVariableDataTypeId(value)
  end

  if variableTypeNode ~= nil then
    local dtype
    if variableTypeNode.Attrs.NodeClass == NodeClass.VariableType then
      dtype = variableTypeNode.Attrs.DataType
    elseif variableTypeNode.Attrs.NodeClass == NodeClass.DataType then
      dtype = variableTypeNode.Attrs.NodeId
    else
      error(BadInternalError)
    end
    if dataType ~= nil and dtype ~= nil and dataType ~= dtype then
      error(BadInternalError)
    end
    dataType = dtype
  end

  local node = createBaseNode(model, nodes, NodeClass.Variable, browseName, nodeId)
  -- Confiuring attribute before setting value: value is checked against other attributes
  node.Attrs.DataType = dataType or BaseDataVariableType
  node.Attrs.Rank = rank
  node.Attrs.Value = value
  node.Attrs.ArrayDimensions = arrayDimensions
  node.Attrs.Historizing = false
  node.Attrs.AccessLevel = AccessLevel.CurrentReadWrite
  node.Attrs.UserAccessLevel = AccessLevel.CurrentReadWrite
  return node
end

local function createVariableTypeNode(model, nodes, browseName, value, nodeId)
  -- Only mandatory Variable attributes
  local node = createBaseNode(model, nodes, NodeClass.VariableType, browseName, nodeId)
  if value then
    node.Attrs.Value = value
  end
  node.Attrs.DataType = getVariableDataTypeId(value)
  node.Attrs.Rank = ValueRank.Any
  node.Attrs.IsAbstract = false
  return node
end

local function createObjectNode(model, nodes, browseName, nodeId)
  local node = createBaseNode(model, nodes, NodeClass.Object, browseName, nodeId)
  node.Attrs.EventNotifier = 0
  return node
end

local function createObjectTypeNode(model, nodes, browseName, nodeId)
  local node = createBaseNode(model, nodes, NodeClass.ObjectType, browseName, nodeId)
  node.Attrs.IsAbstract = false
  return node
end

local function createDataTypeNode(model, nodes, browseName, nodeId)
  local node = createBaseNode(model, nodes, NodeClass.DataType, browseName, nodeId)
  node.Attrs.IsAbstract = false
  return node
end

local browser = {}

local function newBrowser(model, nodes, node)
  assert(nodes, "Address space empty")

  if node == nil then
    node = nodes[RootNodeId]
  elseif type(node) == "string" then
    node = nodes[node]
  end

  if not node then
    error(BadNodeIdUnknown)
  end

  assert(node, "No root node")

  local obj = {
    Model = model,
    Nodes = nodes,
    Node = node,
    Attrs = node.Attrs
  }

  setmetatable(obj, {__index=browser})

  return obj
end

function browser:children()
  local children = {}
  for _, ref in ipairs(self.Node.Refs) do
    if ref.isForward then
      local targetNode = self.Nodes[ref.target]
      if targetNode then
        tins(children, newBrowser(self.Model, self.Nodes, targetNode))
      end
    end
  end
  return children
end

function browser:path(names)
  local node = self.Nodes:resolvePath(self.Node.Attrs[AttributeId.NodeId], names)
  return newBrowser(self.Model, self.Nodes, node)
end

function browser:getNode(nodeId)
  local node = getNode(self.Nodes, nodeId)
  return newBrowser(self.Model, self.Nodes, node)
end

function browser:objectsFolder()
  return self:getNode("i=85")
end

function browser:typesFolder()
  return self:getNode("i=86")
end


local function addReference(sourceNode, targetNode, referenceTypeId)
  tins(sourceNode.Refs, {
    isForward = true,
    target = targetNode.Attrs.NodeId,
    type = referenceTypeId,
  })

  tins(targetNode.Refs, {
    isForward = false,
    target = sourceNode.Attrs.NodeId,
    type = referenceTypeId,
  })
end

local function referenceIndex(node, referenceTypeId, targetNodeId, isForward)
  for index, ref in ipairs(node.Refs or {}) do
    if ref.type == referenceTypeId and ref.target == targetNodeId and
        ref.isForward == isForward then
      return index
    end
  end
end

local function addEditableReference(self, tgt, refType, isForward)
  if isForward == nil then
     isForward = true
  end
  if type(isForward) ~= "boolean" then
    error(BadInternalError)
  end

  local srcNode = self.Node
  local tgtNode = toNode(self.Nodes, tgt)
  local refTypeNode = toRefTypeNode(self.Nodes, refType)
  local srcNodeId = srcNode.Attrs.NodeId
  local tgtNodeId = tgtNode.Attrs.NodeId
  local refTypeId = refTypeNode.Attrs.NodeId

  if srcNodeId == tgtNodeId then
    error(BadInvalidSelfReference)
  end

  if referenceIndex(srcNode, refTypeId, tgtNodeId, isForward) then
    error(BadDuplicateReferenceNotAllowed)
  end

  srcNode.Refs[#srcNode.Refs + 1] = {
    isForward = isForward,
    target = tgtNodeId,
    type = refTypeId,
  }
  if not referenceIndex(tgtNode, refTypeId, srcNodeId, not isForward) then
    tgtNode.Refs[#tgtNode.Refs + 1] = {
      isForward = not isForward,
      target = srcNodeId,
      type = refTypeId,
    }
  end
  self.Nodes:saveNodes({srcNode, tgtNode})
  return self
end

local function deleteEditableReference(self, tgt, refType, isForward, deleteBidirectional)
  if isForward == nil then
    isForward = true
  end
  if deleteBidirectional == nil then
    deleteBidirectional = true
  end
  if type(isForward) ~= "boolean" or type(deleteBidirectional) ~= "boolean" then
    error(BadInternalError)
  end

  local srcNode = self.Node
  local tgtNode = toNode(self.Nodes, tgt)
  local refTypeNode = toRefTypeNode(self.Nodes, refType)
  local srcNodeId = srcNode.Attrs.NodeId
  local tgtNodeId = tgtNode.Attrs.NodeId
  local refTypeId = refTypeNode.Attrs.NodeId
  local srcIndex = referenceIndex(srcNode, refTypeId, tgtNodeId, isForward)
  if not srcIndex then
    error(BadNoMatch)
  end

  table.remove(srcNode.Refs, srcIndex)
  local changed = {srcNode}
  if deleteBidirectional then
    local tgtIndex = referenceIndex(tgtNode, refTypeId, srcNodeId, not isForward)
    if tgtIndex then
      table.remove(tgtNode.Refs, tgtIndex)
    end
    changed[#changed + 1] = tgtNode
  end
  self.Nodes:saveNodes(changed)
  return self
end

local function expandHierarchy(startNode, rootNode, model, nodes)
  local newNodes = {}
  local stack = { {type=rootNode, object=startNode} }

  -- Depth-first search around fields of object type
  while #stack > 0 do
    local item = tremove(stack)
    local typeNode = item.type
    local objectNode = item.object
    local typeHierarchy = hierarchy.getSupertypes(nodes, typeNode)

    for _, hierarchyNode in ipairs(typeHierarchy) do
      for _, ref in ipairs(hierarchyNode.Refs) do
        if not ref.isForward then
          goto continue
        end

        local refNode = nodes[ref.target]
        if not refNode then
          error(BadNodeIdUnknown)
        end

        if ref.type == HasTypeDefinition then
          addReference(objectNode, refNode, ref.type)
          tins(newNodes, refNode)
        elseif ref.type == HasProperty or ref.type == HasComponent then
          local objectField = nodes:newNode(model:newNodeId(), refNode.Attrs)
          addReference(objectNode, objectField, ref.type)
          tins(newNodes, objectField)
          tins(stack, {type=refNode, object=objectField})
        end

        ::continue::
      end
    end
  end

  nodes:saveNodes(newNodes)

end

local addProperty
local addVariable
local addObject
local addField
local setValues

local newObject
local newObjectType
local newVariable
local newVariableType
local newMethod
local newReferenceType
local newStructure
local newEnum
local newEditNode
local newDataType


local function getChild(self, propertyName, referenceTypeId, nodeClassMask)
  local element = {
    TargetName = {Name=propertyName},
    ReferenceTypeId = referenceTypeId,
    IsInverse = false,
    IncludeSubtypes = false,
  }

  local node = self.Nodes:resolvePath(self.Node, {element})
  if (node.Attrs.NodeClass & nodeClassMask) == 0 then
    error(BadNodeClassInvalid)
  end
  return node
end

local function getProperty(self, propertyName)
  local node = getChild(self, propertyName, HasProperty, NodeClass.Variable)
  return newEditNode(self, node)
end

local function getComponent(self, propertyName)
  local node = getChild(self, propertyName, HasComponent, NodeClass.Variable | NodeClass.Object)
  return newEditNode(self, node)
end

addObject = function (self, browseName, objectType, nodeId, refType)
  local objectTypeNode = toObjectTypeNode(self.Nodes, objectType, BaseObjectTypeNodeId)
  local refTypeNode = toRefTypeNode(self.Nodes, refType, HasComponent)

  local newObjectNode = createObjectNode(self.Model, self.Nodes, browseName, nodeId)
  expandHierarchy(newObjectNode, objectTypeNode, self.Model, self.Nodes)
  addReference(self.Node, newObjectNode, refTypeNode.Attrs.NodeId)
  addReference(newObjectNode, objectTypeNode, HasTypeDefinition)

  self.Nodes:saveNodes({newObjectNode, self.Node})

  return newObject(newObjectNode, self.Model, self.Nodes)
end

addVariable = function (self, browseName, value, variableType, nodeId, refType)
  -- Only mandatory Variable attributes
  local refTypeNode = toRefTypeNode(self.Nodes, refType, HasComponent)
  local variableTypeNode = variableType and toVariableTypeNode(self.Nodes, variableType)
  local newNode = createVariableNode(self.Model, self.Nodes, browseName, value, variableTypeNode, nodeId)

  if variableType ~= nil then
    expandHierarchy(newNode, variableTypeNode, self.Model, self.Nodes)
    addReference(newNode, variableTypeNode, HasTypeDefinition)
  end

  addReference(self.Node, newNode, refTypeNode.Attrs.NodeId)

  self.Nodes:saveNodes({newNode, self.Node})

  return newVariable(newNode, self.Model, self.Nodes)
end

addProperty = function (self, browseName, value, variableType, nodeId, refType)
  assert(self.Node.Attrs.NodeClass == NodeClass.Object or self.Node.Attrs.NodeClass == NodeClass.ObjectType, "Properties can be added only to objects")

  local variableTypeNode = variableType and toClassNode(self.Nodes, variableType, nil, NodeClass.VariableType | NodeClass.DataType)
  local newNode = createVariableNode(self.Model, self.Nodes, browseName, value, variableTypeNode, nodeId)

  local propertyTypeNode = toVariableTypeNode(self.Nodes, PropertyTypeIdNodeId)
  addReference(newNode, propertyTypeNode, HasTypeDefinition)
  local refTypeNode = toRefTypeNode(self.Nodes, refType, HasProperty)
  addReference(self.Node, newNode, refTypeNode.Attrs.NodeId)

  self.Nodes:saveNodes({newNode, propertyTypeNode, self.Node})

  return newVariable(newNode, self.Model, self.Nodes)
end

local function addFolder(self, browseName, nodeId)
  return self:addObject(browseName, FolderTypeId, nodeId, Organizes)
end

addField = function (self, browseName, dataType, rank, _) -- luacheck: ignore 212
  -- Only mandatory Variable attributes
  local node = self.Node
  local definition = node.Attrs.DataTypeDefinition or {}
  for _, field in ipairs(definition) do
    if field.Name == browseName then
      error(BadAttributeIdInvalid)
    end
  end

  tins(definition, {
    Name = browseName,
    DisplayName = {Text = browseName.Name},
    DataType = dataType,
    ValueRank = rank,
    IsOptional = false,
  })

  node.Attrs.DataTypeDefinition = definition

  self.Nodes:saveNodes({node})
end

local function setFields(self, fields)
  local definition = {}
  for _, field in ipairs(fields) do
    tins(definition, field)
  end
  self.Node.Attrs.DataTypeDefinition = definition
  self.Nodes:saveNodes({self.Node})
end

local function getField(self, fieldName)
  local definition = self.Node.Attrs.DataTypeDefinition
  for _, field in ipairs(definition) do
    if field.Name == fieldName then
      return field
    end
  end
  error(BadAttributeIdInvalid)
end

local function getFields(self)
  return self.Node.Attrs.DataTypeDefinition
end

function setValues(self, values)
  local definition = {}
  for i, value in ipairs(values) do
    tins(definition, {
      Name = value,
      DisplayName = {Text = value},
      Value = i - 1,
    })
  end
  self.Node.Attrs.DataTypeDefinition = definition
end


local function editPath(self, names)
  local node = self.Nodes:resolvePath(self.Node or RootNodeId, names)
  return newEditNode(self, node)
end

local function newNodeBase(node, model, nodes, base)
  local obj = {
    Node = node,
    Attrs = node.Attrs,
    Model = model,
    Nodes = nodes,
  }
  setmetatable(obj, {__index=base})
  return obj
end

local function getValues(self)
  local definition = self.Node.Attrs.DataTypeDefinition
  local values = {}
  for _, field in ipairs(definition) do
    tins(values, field.Name)
  end
  return values
end

-- All objects must have three fields:
--  Node,
--  Attrs,
--  Model

local Object = {
  addProperty = addProperty,
  addVariable = addVariable,
  addObject = addObject,
  addFolder = addFolder,
  addReference = addEditableReference,
  deleteReference = deleteEditableReference,

  getProperty = getProperty,
  getVariable = getProperty,
  getComponent = getComponent,
  path = editPath
}

local ObjectType = {
  addProperty = addProperty,
  addVariable = addVariable,
  addObject = addObject,
  addFolder = addFolder,
  addReference = addEditableReference,
  deleteReference = deleteEditableReference,

  getProperty = getProperty,
  getVariable = getProperty,
  getComponent = getComponent,
  path = editPath
}

local Variable = {
  addVariable = addVariable,
  addReference = addEditableReference,
  deleteReference = deleteEditableReference,
  getVariable = getProperty,
  path = editPath
}

local VariableType = {
  addVariable = addVariable,
  addReference = addEditableReference,
  deleteReference = deleteEditableReference,
  getVariable = getProperty,
  path = editPath
}

local ReferenceType = {
  addReference = addEditableReference,
  deleteReference = deleteEditableReference,
}

local Structure = {
  addReference = addEditableReference,
  deleteReference = deleteEditableReference,
  addField = addField,
  setFields = setFields,
  getField = getField,
  getFields = getFields,
  path = editPath,
}

local Enum = {
  addReference = addEditableReference,
  deleteReference = deleteEditableReference,
  setValues = setValues,
  getValues = getValues,
  path = editPath,
}

local Method = {
  addReference = addEditableReference,
  deleteReference = deleteEditableReference,
  path = editPath,
}

function Variable:setValueCallback(func)
  assert(type(func) == "function", "valueCallback must be a function")
  self.Node.Attrs.NodeCallback = func
end

newObject = function(node, model, nodes)
  return newNodeBase(node, model, nodes, Object)
end

newObjectType = function(node, model, nodes)
  return newNodeBase(node, model, nodes, ObjectType)
end

newVariable = function (node, model, nodes)
  return newNodeBase(node, model, nodes, Variable)
end

newVariableType = function(node, model, nodes)
  return newNodeBase(node, model, nodes, VariableType)
end

newMethod = function(node, model, nodes)
  return newNodeBase(node, model, nodes, Method)
end

newReferenceType = function(node, model, nodes)
  return newNodeBase(node, model, nodes, ReferenceType)
end

newStructure = function(node, model, nodes)
  return newNodeBase(node, model, nodes, Structure)
end

newEnum = function(node, model, nodes)
  return newNodeBase(node, model, nodes, Enum)
end

newDataType = function(node, model, nodes)
  local info = nodes:getTypeInfo(node.Attrs.NodeId)
  local baseId = info and info:getBaseId()
  if baseId == "i=22" then
    return newStructure(node, model, nodes)
  elseif baseId == "i=29" then
    return newEnum(node, model, nodes)
  else
    error("Unknown data type")
  end
end

local editor = {}

function editor:addObjectType(browseName, baseType)
  assert(type(browseName) == "string", "browseName must be a string")
  local objectTypeNode = createObjectTypeNode(self.Model, self.Nodes, browseName)
  local baseObjectTypeNode =
    toObjectTypeNode(self.Nodes, baseType, BaseObjectTypeNodeId)
  addReference(baseObjectTypeNode, objectTypeNode, HasSubtype)
  self.Nodes:saveNodes({objectTypeNode, baseObjectTypeNode})
  return newObjectType(objectTypeNode, self.Model, self.Nodes)
end

function editor:addVariableType(browseName, baseType)
  local variableTypeNode = createVariableTypeNode(self.Model, self.Nodes, browseName)
  local baseVariableTypeNode =
    toVariableTypeNode(self.Nodes, baseType, BaseDataVariableType)
  addReference(baseVariableTypeNode, variableTypeNode, HasSubtype)
  self.Nodes:saveNodes({variableTypeNode, baseVariableTypeNode})
  return newVariableType(variableTypeNode, self.Model, self.Nodes)
end

function editor:addStructure(browseName, nodeId)
  local baseDataTypeNode = self.Nodes[DataTypeId.Structure]
  if not baseDataTypeNode then
    error("BaseDataType not found")
  end

  local dataTypeNode = createDataTypeNode(self.Model, self.Nodes, browseName, nodeId)
  local jsonId = self.Model:newNodeId()
  local binaryId = self.Model:newNodeId()
  addReference(baseDataTypeNode, dataTypeNode, HasSubtype)

  local binaryNode = createObjectNode(
    self.Model, self.Nodes, "Default Binary", binaryId)
  addReference(dataTypeNode, binaryNode, HasEncoding)

  local baseNodeType = self:getNode('i=76')
  addReference(binaryNode, baseNodeType.Node, HasTypeDefinition)

  local jsonNode = createObjectNode(
    self.Model, self.Nodes, "Default JSON", jsonId)
  addReference(dataTypeNode, jsonNode, HasEncoding)
  addReference(jsonNode, baseNodeType.Node, HasTypeDefinition)

  self.Nodes:saveNodes({
    dataTypeNode,
    binaryNode,
    jsonNode,
    baseDataTypeNode,
  })

  return newStructure(dataTypeNode, self.Model, self.Nodes)
end


function editor:addEnum(browseName, values, nodeId)
  local baseDataTypeNode = self.Nodes[DataTypeId.Enumeration]
  if not baseDataTypeNode then
    error("BaseEnum not found")
  end

  local dataTypeNode = createDataTypeNode(self.Model, self.Nodes, browseName, nodeId)
  local definition = {}
  for i, value in ipairs(values) do
    if type(value) ~= "string" then
      error(BadTypeDefinitionInvalid)
    end
    tins(definition, {
      Name = value,
      DisplayName = {Text = value},
      Value = i - 1,
    })
  end
  dataTypeNode.Attrs.DataTypeDefinition = definition

  addReference(baseDataTypeNode, dataTypeNode, HasSubtype)

  self.Nodes:saveNodes({dataTypeNode, baseDataTypeNode})

  return newEnum(dataTypeNode, self.Model, self.Nodes)
end

function editor:addObject(browseName, objectType, nodeId, refType)
  local objects = self:path({"Objects"})
  return objects:addObject(browseName, objectType, nodeId, refType)
end

local nodeFactoryMap <const> = {
  [NodeClass.Object] = newObject,
  [NodeClass.ObjectType] = newObjectType,
  [NodeClass.Variable] = newVariable,
  [NodeClass.VariableType] = newVariableType,
  [NodeClass.Method] = newMethod,
  [NodeClass.ReferenceType] = newReferenceType,
  [NodeClass.DataType] = newDataType,
}

newEditNode = function(self, node)
  if type(node) == "string" then
    node = getNode(self.Nodes, node)
  end

  local factory = nodeFactoryMap[node.Attrs.NodeClass]
  if not factory then
    error(BadNodeIdUnknown)
  end
  self.Nodes:saveNodes({node})
  return factory(node, self.Model, self.Nodes)
end

function editor:findNode(node)
  if type(node) == "string" then
    node = self.Nodes[node]
  end
  if node == nil then
    return nil
  end
  return newEditNode(self, node)
end

function editor:addReference(source, target, referenceType, isForward)
  local sourceNode = toNode(self.Nodes, source)
  return newEditNode(self, sourceNode):addReference(target, referenceType, isForward)
end

function editor:deleteReference(
    source, target, referenceType, isForward, deleteBidirectional)
  local sourceNode = toNode(self.Nodes, source)
  return newEditNode(self, sourceNode):deleteReference(target, referenceType, isForward, deleteBidirectional)
end

editor.getNode = newEditNode

editor.path = editPath

function editor:objectsFolder()
  return self:getNode("i=85")
end

function editor:typesFolder()
  return self:getNode("i=86")
end

function editor:save()
  self.Nodes:save()
end

local extensionLoaded, extendBrowser = pcall(require, "opcua.model.browse_ext")
if extensionLoaded then
  extendBrowser(editor, Object, ObjectType, Method, {
    createBaseNode = createBaseNode,
    createVariableNode = createVariableNode,
    toNode = toNode,
    toObjectTypeNode = toObjectTypeNode,
    addReference = addReference,
    getChild = getChild,
    newEditNode = newEditNode,
    newMethod = newMethod,
  })
elseif not tostring(extendBrowser):find("module 'opcua.model.browse_ext' not found:", 1, true) then
  error(extendBrowser, 0)
end

return {
  newBrowser = newBrowser,
  newEditor = function(model)
    local nodes = address_space_create(
      model.Nodes, {trackMutableReads = true})
    nodes:setModel(model)
    local newEditor = {
      Model = model,
      Nodes = nodes,
    }
    setmetatable(newEditor, {__index=editor})
    return newEditor
  end
}
