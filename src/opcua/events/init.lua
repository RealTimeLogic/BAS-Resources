local compat = require("opcua.compat")
local const = require("opcua.const")
local hierarchy = require("opcua.model.hierarchy")
local status = require("opcua.status_codes")
local tools = require("opcua.tools")

local Attr = const.AttributeId
local NodeClass = const.NodeClass

local BaseEventType <const> = "i=2041"
local EventQueueOverflowEventType <const> = "i=3035"
local ServerObject <const> = "i=2253"
local HasEventSource <const> = "i=36"
local HasNotifier <const> = "i=48"

local M = {}
M.__index = M

local function fieldKey(name)
  return "0:"..name
end

local function browseName(node)
  local name = node and node.Attrs.BrowseName
  return type(name) == "table" and name.Name or tostring(name or "")
end

function M.new(services, config)
  return setmetatable({services = services, config = config.events or {}}, M)
end

function M:notifiers(sourceNode)
  local result, seen, pending = {[ServerObject] = true}, {}, {sourceNode}
  while pending[1] do
    local nodeId = table.remove(pending, 1)
    if not seen[nodeId] then
      seen[nodeId] = true
      local node = self.services.nodeset[nodeId]
      if node then
        if ((node.Attrs[Attr.EventNotifier] or 0) & 1) ~= 0 then
          result[nodeId] = true
        end
        for _, ref in ipairs(node.Refs or {}) do
          if ref.isForward == false and
              (ref.type == HasEventSource or ref.type == HasNotifier or
               hierarchy.isSubtype(self.services.nodeset, ref.type, HasEventSource)) then
            pending[#pending + 1] = ref.target
          end
        end
      end
    end
  end
  return result
end

local function addFields(fields, values)
  if not values then return end
  for key, value in pairs(values) do
    local normalizedKey = key
    if not normalizedKey:find(":", 1, true) then
      normalizedKey = fieldKey(normalizedKey)
    end
    fields[normalizedKey] = tools.copy(value)
  end
end

-- Build an Event without routing it to any MonitoredItems.
function M:build(params)
  if type(params) ~= "table" then error(status.BadInvalidArgument) end

  local eventType = params.EventType or BaseEventType
  local typeNode = self.services.nodeset[eventType]
  if not typeNode or typeNode.Attrs.NodeClass ~= NodeClass.ObjectType or
      not hierarchy.isSubtype(self.services.nodeset, eventType, BaseEventType) then
    error(status.BadTypeDefinitionInvalid)
  end

  local sourceNode = params.SourceNode or ServerObject
  local source = self.services.nodeset[sourceNode]
  if not source then error(status.BadSourceNodeIdInvalid) end

  local now = compat.timestamp()
  local eventId = params.EventId or tools.createGuid()
  local fields = {}
  addFields(fields, params.Fields)
  fields[fieldKey("EventId")] = tools.variant.bytestring(eventId)
  fields[fieldKey("EventType")] = tools.variant.nodeid(eventType)
  fields[fieldKey("SourceNode")] = tools.variant.nodeid(sourceNode)
  fields[fieldKey("SourceName")] = tools.variant.string(params.SourceName or browseName(source))
  fields[fieldKey("Time")] = tools.variant.datetime(params.Time or now)
  fields[fieldKey("ReceiveTime")] = tools.variant.datetime(now)
  fields[fieldKey("Message")] = tools.variant.localizedtext(params.Message or {Text = ""})
  fields[fieldKey("Severity")] = tools.variant.uint16(params.Severity or 0)

  return {eventType = eventType, sourceNode = sourceNode, fields = fields}, eventId
end

-- Build and route an application or internally generated Event.
function M:emit(params)
  if self.config.enabled == false then return end
  local event, eventId = self:build(params)
  if self.services.subscriptions then
    self.services.subscriptions:queueEvent(self:notifiers(event.sourceNode), event,
      function(value, base)
        return hierarchy.isSubtype(self.services.nodeset, value, base)
      end)
  end
  return eventId
end

-- Build the per-MonitoredItem control Event used when its Event queue overflows.
function M:queueOverflow()
  return self:build({
    EventType = EventQueueOverflowEventType,
    SourceNode = ServerObject,
    SourceName = "Internal/EventQueueOverflow",
    Message = {Text = "Events were lost because the MonitoredItem queue overflowed"},
    Severity = 500,
  })
end

return {new = M.new, BaseEventType = BaseEventType, ServerObject = ServerObject}
