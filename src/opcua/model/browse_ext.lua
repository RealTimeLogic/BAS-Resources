local const = require("opcua.const")
local StatusCode = require("opcua.status_codes")
local hierarchy = require("opcua.model.hierarchy")
local tools = require("opcua.tools")

local NodeClass = const.NodeClass
local ValueRank = const.ValueRank
local BadTypeDefinitionInvalid = StatusCode.BadTypeDefinitionInvalid
local BaseEventTypeNodeId <const> = "i=2041"
local ArgumentTypeNodeId <const> = "i=296"
local PropertyTypeIdNodeId <const> = "i=68"
local HasComponent <const> = "i=47"
local HasProperty <const> = "i=46"
local HasTypeDefinition <const> = "i=40"
local tins = table.insert

return function(editor, Object, ObjectType, Method, helpers)
  local createBaseNode = helpers.createBaseNode
  local createVariableNode = helpers.createVariableNode
  local toNode = helpers.toNode
  local toObjectTypeNode = helpers.toObjectTypeNode
  local addReference = helpers.addReference
  local getChild = helpers.getChild
  local newEditNode = helpers.newEditNode
  local newMethod = helpers.newMethod

  local function createMethodNode(model, nodes, browseName, func, nodeId)
    local node = createBaseNode(model, nodes, NodeClass.Method, browseName, nodeId)
    node.Attrs.Executable = true
    node.Attrs.UserExecutable = true
    node.Attrs.NodeCallback = func
    return node
  end

  local function getMethod(self, propertyName)
    local node = getChild(self, propertyName, HasComponent, NodeClass.Method)
    return newEditNode(self, node)
  end

  local function newArgumentsValue(_, arguments)
    local inputValues = {}
    for _, argument in ipairs(arguments) do
      tins(inputValues, {
          TypeId = ArgumentTypeNodeId,
          Body = {
            Name = argument.Name,
            DataType = argument.DataType,
            ValueRank = argument.ValueRank or ValueRank.Any,
            Description = argument.Description or {},
            ArrayDimensions = argument.ArrayDimensions or {}
          }
      })
    end

    local inputArgumentsValue = tools.variant.extensionobject(inputValues, true)

    return inputArgumentsValue
  end

  local function addMethod(self, browseName, func, inputArguments, outputArguments, nodeId)
    assert(type(func) == "function", "no function provided")

    local methodNode = createMethodNode(self.Model, self.Nodes, browseName, func, nodeId)

    local propertyTypeNode = toNode(self.Nodes, PropertyTypeIdNodeId)

    local inputArgumentsValue = newArgumentsValue(self, inputArguments)
    local outputArgumentsValue = newArgumentsValue(self, outputArguments)

    local inputArgumentsNode = createVariableNode(self.Model, self.Nodes, "InputArguments", inputArgumentsValue)
    inputArgumentsNode.Attrs.Rank = ValueRank.OneDimension
    inputArgumentsNode.Attrs.ArrayDimensions = {1}
    addReference(inputArgumentsNode, propertyTypeNode, HasTypeDefinition)

    local outputArgumentsNode = createVariableNode(self.Model, self.Nodes, "OutputArguments", outputArgumentsValue)
    outputArgumentsNode.Attrs.Rank = ValueRank.OneDimension
    outputArgumentsNode.Attrs.ArrayDimensions = {1}
    addReference(outputArgumentsNode, propertyTypeNode, HasTypeDefinition)

    addReference(methodNode, inputArgumentsNode, HasProperty)
    addReference(methodNode, outputArgumentsNode, HasProperty)
    addReference(self.Node, methodNode, HasComponent)

    self.Nodes:saveNodes({
      inputArgumentsNode,
      outputArgumentsNode,
      methodNode,
      propertyTypeNode,
      self.Node,
    })

    return newMethod(methodNode, self.Model, self.Nodes)
  end

  local function setInputArguments(self, inputArguments)
    local value = newArgumentsValue(self, inputArguments)
    local inputArgumentsNode = self:path({"InputArguments"})
    inputArgumentsNode.Attrs.Value = value
    self.Nodes:saveNodes({inputArgumentsNode})
  end

  local function setOutputArguments(self, outputArguments)
    local value = newArgumentsValue(self, outputArguments)
    local outputArgumentsNode = self:path({"OutputArguments"})
    outputArgumentsNode.Attrs.Value = value
    self.Nodes:saveNodes({outputArgumentsNode})
  end

  local function addEventType(self, browseName, baseType)
    local baseEventTypeNode =
      toObjectTypeNode(self.Nodes, baseType, BaseEventTypeNodeId)
    if not hierarchy.isSubtype(self.Nodes, baseEventTypeNode, BaseEventTypeNodeId) then
      error(BadTypeDefinitionInvalid)
    end
    return self:addObjectType(browseName, baseEventTypeNode)
  end

  editor.addEventType = addEventType
  Object.addMethod = addMethod
  Object.getMethod = getMethod
  ObjectType.addMethod = addMethod
  ObjectType.getMethod = getMethod
  Method.setInputArguments = setInputArguments
  Method.setOutputArguments = setOutputArguments
end
