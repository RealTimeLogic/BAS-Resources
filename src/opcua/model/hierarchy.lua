local const = require("opcua.const")
local status = require("opcua.status_codes")

local HasSubtype = const.ReferenceType.HasSubtype

local M = {}

local function nodeId(node)
  return node.Attrs.NodeId
end

local function nodeClass(node)
  return node.Attrs.NodeClass
end

function M.directSupertypeId(node)
  for _, ref in ipairs(node.Refs) do
    if ref.type == HasSubtype and ref.isForward == false then
      return ref.target
    end
  end
end

function M.isSubtype(nodes, typeId, baseTypeId)
  local typeNode
  if type(typeId) == "table" then
    typeNode = typeId
    typeId = nodeId(typeNode)
  end
  local visited = {}
  while typeId and not visited[typeId] do
    if typeId == baseTypeId then return true end
    visited[typeId] = true
    typeNode = typeNode or nodes[typeId]
    if typeNode == nil then return false end
    typeId = M.directSupertypeId(typeNode)
    typeNode = nil
  end
  return false
end

function M.isSupertype(nodes, typeId, subtypeId)
  return M.isSubtype(nodes, subtypeId, typeId)
end

function M.getSubtypes(nodes, parent, result)
  result = result or {}
  if type(parent) == "string" then parent = nodes[parent] end
  if parent == nil then return result end

  local expectedClass = nodeClass(parent)
  local visited = {}
  local function collect(node)
    local id = nodeId(node)
    if visited[id] then return end
    visited[id] = true
    result[id] = 1

    for _, ref in ipairs(node.Refs or {}) do
      if ref.type == HasSubtype and ref.isForward == true then
        local subtype = nodes[ref.target]
        if subtype == nil then error(status.BadNodeIdUnknown) end
        if nodeClass(subtype) == expectedClass then collect(subtype) end
      end
    end
  end

  collect(parent)
  return result
end

-- Return the type and all its supertypes in base-to-derived order.
function M.getSupertypes(nodes, typeNode, result)
  result = result or {}
  if type(typeNode) == "string" then typeNode = nodes[typeNode] end
  if typeNode == nil then return result end

  local states = {}
  local function collect(node)
    local id = nodeId(node)
    if states[id] == "visiting" then error(status.BadInternalError) end
    if states[id] == "visited" then return end
    states[id] = "visiting"

    local expectedClass = nodeClass(node)
    for _, ref in ipairs(node.Refs or {}) do
      if ref.type == HasSubtype and ref.isForward == false then
        local supertype = nodes[ref.target]
        if supertype == nil then error(status.BadNodeIdUnknown) end
        if nodeClass(supertype) == expectedClass then collect(supertype) end
      end
    end

    states[id] = "visited"
    result[#result + 1] = node
  end

  collect(typeNode)
  return result
end

return M
