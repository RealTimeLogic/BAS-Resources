-- Compact data-change subscription engine.  One instance and one timer serve
-- the whole server; node writes are fanned out through the services hook list.
local compat = require("opcua.compat")
local const = require("opcua.const")
local status = require("opcua.status_codes")
local tools = require("opcua.tools")
local eventFilter = require("opcua.events.filter")

local Good = status.Good
local Mode = const.MonitoringMode
local Trigger = const.DataChangeTrigger
local Deadband = const.DeadbandType
local Attr = const.AttributeId
local InfoTypeDataValue <const> = 0x400
local Overflow <const> = 0x080

local NORMAL <const> = 1
local LATE <const> = 2
local KEEPALIVE <const> = 3

local M = {}
M.__index = M

local function clamp(v, lo, hi)
  v = tonumber(v) or lo
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
end

local function changed(item, value)
  local old = item.Last
  if old == nil then
    return true
  end
  local trigger = item.Trigger
  if old.StatusCode ~= value.StatusCode then
    return true
  end
  if trigger == Trigger.Status then
    return false
  end

  local a, b = old.Value, value.Value
  if item.Deadband and item.Deadband > 0 and type(a) == "number" and type(b) == "number" then
    if math.abs(a - b) > item.Deadband then
      return true
    end
  elseif not tools.deepEqual(a, b) then
    return true
  end
  return trigger == Trigger.StatusValueTimestamp and
    old.SourceTimestamp ~= value.SourceTimestamp
end

local function timestamps(value, mode)
  value = tools.copy(value)
  if mode == const.TimestampsToReturn.Source then
    value.ServerTimestamp, value.ServerPicoseconds = nil, nil
  elseif mode == const.TimestampsToReturn.Server then
    value.SourceTimestamp, value.SourcePicoseconds = nil, nil
  elseif mode == const.TimestampsToReturn.Neither then
    value.SourceTimestamp, value.SourcePicoseconds = nil, nil
    value.ServerTimestamp, value.ServerPicoseconds = nil, nil
  end
  return value
end

local function available(sub)
  local result = {}
  for i = 1, #sub.RetransmitOrder do
    result[i] = sub.RetransmitOrder[i]
  end
  return result
end

-- Advance a nonzero UInt32 counter, wrapping at its maximum value.
local function nextCounterValue(value)
  return value == 0xFFFFFFFF and 1 or value + 1
end

local function nextSequence(sub)
  local sequence = sub.Sequence
  sub.Sequence = nextCounterValue(sequence)
  return sequence
end

local function deliverStatusChange(session)
  local changes = session.StatusChanges
  if not changes[1] or not session.PublishRequests[1] then
    return false
  end

  local change = table.remove(changes, 1)
  local publish = table.remove(session.PublishRequests, 1)
  publish.respond({
    SubscriptionId = change.SubscriptionId,
    AvailableSequenceNumbers = {},
    MoreNotifications = false,
    NotificationMessage = change.NotificationMessage,
    Results = publish.Results,
    DiagnosticInfos = {},
  })
  return true
end

local function failPublishRequests(session, code)
  for _, publish in ipairs(session.PublishRequests) do
    publish.respond(nil, code)
  end
  session.PublishRequests = {}
end

-- Assign a Subscription-wide order to a queued notification.
local function stamp(item, value)
  local owner = item.Sub or item
  owner.NextNotificationOrdinal = owner.NextNotificationOrdinal or 1
  value.QueueOrdinal = owner.NextNotificationOrdinal
  owner.NextNotificationOrdinal = owner.NextNotificationOrdinal + 1
  return value
end

-- Add a notification at the requested queue position.
local function enqueue(item, value, index)
  value = stamp(item, value)
  if index then
    table.insert(item.Queue, index, value)
  else
    item.Queue[#item.Queue + 1] = value
  end
end

-- Remove private queue metadata before publishing a notification.
local function dequeue(item)
  local value = table.remove(item.Queue, 1)
  if value.QueueOverflow then item.OverflowQueued = false end
  value.QueueOrdinal = nil
  value.QueueOverflow = nil
  return value
end

-- Return items in stable MonitoredItemId order.
local function sortedItems(items)
  local result = {}
  for key, value in pairs(items) do
    result[#result + 1] = type(value) == "table" and value or key
  end
  table.sort(result, function(left, right) return left.Id < right.Id end)
  return result
end

-- result for CreateMonitoredItems response
local function createResult(code, filterResult)
  return {
    StatusCode = code,
    MonitoredItemId = 0,
    RevisedSamplingInterval = 0,
    RevisedQueueSize = 0,
    FilterResult = filterResult or {TypeId = "i=0"}
  }
end

-- result for ModifyMonitoredItems response
local function modifyResult(code, filterResult)
  return {
    StatusCode = code,
    RevisedSamplingInterval = 0,
    RevisedQueueSize = 0,
    FilterResult = filterResult or {TypeId = "i=0"}
  }
end

function M.new(services, config)
  local c = config.subscriptions or {}
  local maxQueueSize = c.maxQueueSize or 8
  local manager = {
    Services = services,
    Subscriptions = {},
    Watched = {},
    EventItems = {},
    NextSubscriptionId = 1,
    NextMonitoredItemId = 1,
    MinPublishingInterval = c.minPublishingInterval or 50,
    MaxPublishingInterval = c.maxPublishingInterval or 3600000,
    MinSamplingInterval = c.minSamplingInterval or 10,
    MaxSubscriptionsPerSession = c.maxSubscriptionsPerSession or 2,
    MaxMonitoredItemsPerSubscription = c.maxMonitoredItemsPerSubscription or 16,
    MaxPublishRequestsPerSession = c.maxPublishRequestsPerSession or 2,
    MaxQueueSize = maxQueueSize,
    DefaultEventQueueSize = clamp(c.defaultEventQueueSize or maxQueueSize, 1, maxQueueSize),
    MaxRetransmitQueueSize = c.maxRetransmitQueueSize or 8,
    TickInterval = c.tickInterval or 20,
  }

  return setmetatable(manager, M)
end

function M:start()
  if self.Timer then
    return
  end
  self.Timer = compat.timer(function()
    self:tick()
    return true
  end)

  self.Timer:set(self.TickInterval)
end

function M:shutdown()
  if self.Timer then
    self.Timer:cancel()
    self.Timer = nil
  end
  for nodeId, watch in pairs(self.Watched) do
    self.Services:removeWriteHook(nodeId, watch.Hook)
  end

  self.Watched = {}
  self.EventItems = {}
  self.Subscriptions = {}
end

function M:revise(req, sub)
  sub.Interval = clamp(req.RequestedPublishingInterval,
    self.MinPublishingInterval, self.MaxPublishingInterval)
  sub.KeepAlive = math.max(1, req.RequestedMaxKeepAliveCount)
  sub.Lifetime = math.max(3 * sub.KeepAlive, req.RequestedLifetimeCount)
  sub.Priority = req.Priority
  sub.MaxNotifications = math.max(0, req.MaxNotificationsPerPublish)
end

function M:createSubscription(session, req)
  if session.SubscriptionCount >= self.MaxSubscriptionsPerSession then
    error(status.BadTooManySubscriptions)
  end
  local id = self.NextSubscriptionId
  -- Skip IDs still owned by active subscriptions after wrapping.
  while self.Subscriptions[id] do
    id = nextCounterValue(id)
    if id == self.NextSubscriptionId then
      error(status.BadTooManySubscriptions)
    end
  end
  self.NextSubscriptionId = nextCounterValue(id)
  local now = compat.timestamp()
  local sub = {
    Id = id,
    Session = session,
    Enabled = req.PublishingEnabled ~= false,
    State = NORMAL,
    Items = {},
    ItemCount = 0,
    Sequence = 1,
    Retransmit = {},
    RetransmitOrder = {},
    NextNotificationOrdinal = 1,
    KeepAliveCounter = 0,
    LifetimeCounter = 0,
    MessageSent = false,
    MoreNotifications = false,
    Interval = 1000,
    KeepAlive = 1,
    Lifetime = 3,
    MaxNotifications = 0,
    Priority = 0
  }

  self:revise(req, sub)
  self.Subscriptions[id] = sub

  sub.NextPublish = now + sub.Interval / 1000
  session.Subscriptions[id] = true
  session.SubscriptionCount = session.SubscriptionCount + 1

  return {
    SubscriptionId = id,
    RevisedPublishingInterval = sub.Interval,
    RevisedLifetimeCount = sub.Lifetime,
    RevisedMaxKeepAliveCount = sub.KeepAlive,
  }
end

function M:get(session, id)
  local sub = self.Subscriptions[id]
  if not sub or sub.Session ~= session then
    error(status.BadSubscriptionIdInvalid)
  end
  return sub
end

function M:modifySubscription(session, req)
  local sub = self:get(session, req.SubscriptionId)
  sub.LifetimeCounter = 0
  local previousPriority = sub.Priority
  self:revise(req, sub)
  if sub.Priority ~= previousPriority then
    session.PublishRound = nil
  end
  sub.NextPublish = compat.timestamp() + sub.Interval / 1000
  return {RevisedPublishingInterval = sub.Interval,
    RevisedLifetimeCount = sub.Lifetime, RevisedMaxKeepAliveCount = sub.KeepAlive}
end

function M:unwatch(item)
  if item.Kind == "event" then
    local items = self.EventItems[item.Node.NodeId]
    if items then
      items[item] = nil
      if next(items) == nil then
        self.EventItems[item.Node.NodeId] = nil
      end
    end
    return
  end
  local watch = self.Watched[item.Node.NodeId]
  if not watch then
    return
  end
  watch.Items[item] = nil
  if next(watch.Items) == nil then
    self.Services:removeWriteHook(item.Node.NodeId, watch.Hook)
    self.Watched[item.Node.NodeId] = nil
  end
end

function M:deleteSubscription(sub, code, now)
  local session = sub.Session
  if code then
    session.StatusChanges[#session.StatusChanges + 1] = {
      SubscriptionId = sub.Id,
      NotificationMessage = {
        SequenceNumber = nextSequence(sub),
        PublishTime = now or compat.timestamp(),
        NotificationData = {{
          TypeId = "i=818",
          Body = {Status = code, DiagnosticInfo = {}},
        }},
      },
    }
  end

  self.Subscriptions[sub.Id] = nil
  session.Subscriptions[sub.Id] = nil
  if session.PublishRound then
    session.PublishRound[sub.Id] = nil
  end
  session.SubscriptionCount = math.max(0, session.SubscriptionCount - 1)
  for _, item in pairs(sub.Items) do
    self:unwatch(item)
  end
  if code then deliverStatusChange(session) end
end

function M:deleteSubscriptions(session, ids)
  local result = {}
  local deleted = false
  for i, id in ipairs(ids or {}) do
    local sub = self.Subscriptions[id]
    if sub and sub.Session == session then
      self:deleteSubscription(sub)
      deleted = true
      result[i] = Good
    else
      result[i] = status.BadSubscriptionIdInvalid
    end
  end
  if deleted and session.SubscriptionCount == 0 then
    failPublishRequests(session, status.BadNoSubscription)
  end
  return {Results = result}
end

function M:deleteSession(session)
  local list = {}
  for id in pairs(session.Subscriptions) do
    list[#list + 1] = id
  end
  for _, id in ipairs(list) do
    self:deleteSubscription(self.Subscriptions[id])
  end
  failPublishRequests(session, status.BadSessionClosed)
  session.StatusChanges = {}
end

function M:setPublishingMode(session, req)
  local result = {}
  for i, id in ipairs(req.SubscriptionIds or {}) do
    local sub = self.Subscriptions[id]
    if sub and sub.Session == session then
      sub.Enabled = req.PublishingEnabled
      sub.LifetimeCounter = 0
      sub.MoreNotifications = false
      result[i] = Good
    else
      result[i] = status.BadSubscriptionIdInvalid
    end
  end
  return {Results = result}
end

function M.dataChangeFilter(params)
  local f = params.Filter
  if not tools.extensionObjectValid(f) then
    return nil, status.BadMonitoredItemFilterInvalid
  end
  if not f.Body then
    return Trigger.StatusValue, nil
  end
  if f.TypeId ~= "i=722" then
    return nil, status.BadMonitoredItemFilterUnsupported
  end
  if type(f.Body) ~= "table" then
    return nil, status.BadMonitoredItemFilterInvalid
  end
  local b = f.Body
  if b.DeadbandType == Deadband.Percent then
    return nil, status.BadMonitoredItemFilterUnsupported
  end
  if b.DeadbandType ~= Deadband.None and b.DeadbandType ~= Deadband.Absolute then
    return nil, status.BadDeadbandFilterInvalid
  end
  return b.Trigger,
    b.DeadbandType == Deadband.Absolute and b.DeadbandValue or nil
end

function M.queue(item, value)
  value = tools.copy(value)
  value.StatusCode = value.StatusCode or Good
  if not changed(item, value) then
    return
  end
  item.Last = value
  value = timestamps(value, item.Timestamps)
  local q = item.Queue
  if #q >= item.QueueSize then
    if item.QueueSize == 1 then
      table.remove(q, 1)
    elseif item.DiscardOldest then
      table.remove(q, 1)
      q[1].StatusCode = q[1].StatusCode | InfoTypeDataValue | Overflow
    else
      table.remove(q)
      value.StatusCode = value.StatusCode | InfoTypeDataValue | Overflow
    end
  end
  enqueue(item, value)
end

function M:sample(item, now)
  now = now or compat.timestamp()
  local response = self.Services:read({NodesToRead = {item.Node}})
  M.queue(item, response.Results[1])
  item.Pending = nil
  item.NextSample = now + item.SamplingInterval / 1000
end

function M:onWrite(nodeId, attributeId)
  local watch = self.Watched[nodeId]
  local now = compat.timestamp()
  for _, item in ipairs(sortedItems(watch.Items)) do
    if item.Mode ~= Mode.Disabled and item.Node.AttributeId == attributeId then
      if item.SamplingInterval <= 0 or now >= item.NextSample then
        self:sample(item, now)
      else
        item.Pending = true
      end
    end
  end
end

function M:addWatch(item)
  local watch = self.Watched[item.Node.NodeId]
  if not watch then
    watch = {Items = {}}
    watch.Hook = self.Services:addWriteHook(item.Node.NodeId,
      function(nodeId, attributeId) self:onWrite(nodeId, attributeId) end)
    self.Watched[item.Node.NodeId] = watch
  end
  watch.Items[item] = true
end

local function validMode(mode)
  return mode == Mode.Disabled or mode == Mode.Sampling or mode == Mode.Reporting
end

-- Revise sampling while respecting the Variable's own minimum interval.
local function reviseSamplingInterval(manager, sub, node, requested)
  if node.AttributeId == Attr.EventNotifier then
    return 0
  end
  if requested < 0 then
    requested = sub.Interval
  end
  local target = manager.Services.nodeset[node.NodeId]
  local minimum = target and target.Attrs.MinimumSamplingInterval or 0
  requested = math.max(requested, minimum)
  if requested > 0 then
    requested = math.max(requested, manager.MinSamplingInterval)
  end
  return requested
end

-- Revise a requested queue size, including Event-specific sentinel values.
local function reviseQueueSize(manager, kind, requested)
  requested = math.floor(requested)
  if kind == "event" then
    if requested == 0 then return manager.DefaultEventQueueSize end
    if requested == 0xFFFFFFFF then return manager.MaxQueueSize end
  end
  return clamp(requested, 1, manager.MaxQueueSize)
end

-- Count queued notifications without counting an Event overflow marker.
local function notificationCount(item)
  return #item.Queue - (item.OverflowQueued and 1 or 0)
end

-- Find the overflow control Event in an Event MonitoredItem queue.
local function overflowIndex(item)
  if not item.OverflowQueued then
    return
  end
  for index, value in ipairs(item.Queue) do
    if value.QueueOverflow then
      return index
    end
  end
end

-- Move an existing overflow control Event to the position for a discard policy.
local function positionOverflow(item, discardOldest)
  local index = overflowIndex(item)
  if not index then return end
  local overflow = table.remove(item.Queue, index)
  if discardOldest then
    table.insert(item.Queue, 1, overflow)
  else
    item.Queue[#item.Queue + 1] = overflow
  end
end

-- Trim a notification queue while preserving any Event overflow marker.
local function trimQueue(item, size, discardOldest)
  positionOverflow(item, discardOldest)
  while notificationCount(item) > size do
    local index
    if discardOldest then
      index = item.OverflowQueued and 2 or 1
    else
      index = item.OverflowQueued and #item.Queue - 1 or #item.Queue
    end
    table.remove(item.Queue, index)
  end
end

function M:createMonitoredItem(sub, req, timestampsToReturn)
  local node = req.ItemToMonitor
  local params = req.RequestedParameters
  if not validMode(req.MonitoringMode) then
    return createResult(status.BadMonitoringModeInvalid)
  end
  if not self.Services.nodeset[node.NodeId] then
    return createResult(status.BadNodeIdUnknown)
  end
  if node.IndexRange and node.IndexRange ~= "" then
    return createResult(status.BadIndexRangeInvalid)
  end
  if node.DataEncoding and node.DataEncoding.Name and node.DataEncoding.Name ~= "" then
    return createResult(status.BadDataEncodingUnsupported)
  end
  local kind, trigger, deadband, compiledFilter, revisedFilter
  if node.AttributeId == Attr.Value then
    kind = "data"
    trigger, deadband = M.dataChangeFilter(params)
    if not trigger then return createResult(deadband) end
  elseif node.AttributeId == Attr.EventNotifier then
    local target = self.Services.nodeset[node.NodeId]
    local cls = target.Attrs.NodeClass
    if cls ~= const.NodeClass.Object and cls ~= const.NodeClass.View then
      return createResult(status.BadNodeClassInvalid)
    end
    if ((target.Attrs[Attr.EventNotifier] or 0) & 1) == 0 then
      return createResult(status.BadFilterNotAllowed)
    end
    if cls == const.NodeClass.View then
      return createResult(status.BadNotSupported)
    end
    kind = "event"
    compiledFilter, revisedFilter, trigger =
      eventFilter.compile(self.Services, params.Filter)
    if not compiledFilter then return createResult(trigger, revisedFilter) end
  else
    return createResult(status.BadAttributeIdInvalid)
  end
  local id = self.NextMonitoredItemId
  self.NextMonitoredItemId = id + 1
  local sampling = reviseSamplingInterval(self, sub, node, params.SamplingInterval)
  local queueSize = reviseQueueSize(self, kind, params.QueueSize)
  local item = {
    Id = id, Kind = kind, Sub = sub, Node = node,
    ClientHandle = params.ClientHandle, Mode = req.MonitoringMode,
    SamplingInterval = sampling, QueueSize = queueSize, DiscardOldest = params.DiscardOldest,
    Queue = {}, NextSample = compat.timestamp(), Timestamps = timestampsToReturn,
    Trigger = trigger, Deadband = deadband, EventFilter = compiledFilter,
  }
  sub.Items[id] = item
  sub.ItemCount = sub.ItemCount + 1

  if kind == "data" then
    self:addWatch(item)
  else
    local items = self.EventItems[node.NodeId] or {}
    items[item] = true
    self.EventItems[node.NodeId] = items
  end
  if kind == "data" and item.Mode ~= Mode.Disabled then
    self:sample(item)
  end
    return {
      StatusCode = Good,
      MonitoredItemId = id,
      RevisedSamplingInterval = sampling,
      RevisedQueueSize = queueSize,
      FilterResult = revisedFilter or {TypeId = "i=0"}
    }
end

function M:createMonitoredItems(session, req)
  local sub = self:get(session, req.SubscriptionId)
  if req.TimestampsToReturn < 0 or req.TimestampsToReturn > 3 then
    error(status.BadTimestampsToReturnInvalid)
  end
  local result = {}
  for i, item in ipairs(req.ItemsToCreate or {}) do
    if sub.ItemCount >= self.MaxMonitoredItemsPerSubscription then
      result[i] = createResult(status.BadTooManyMonitoredItems)
    else
      result[i] = self:createMonitoredItem(sub, item, req.TimestampsToReturn)
    end
  end
  return {Results = result}
end

function M:modifyMonitoredItem(sub, req, timestampsToReturn)
  local item = sub.Items[req.MonitoredItemId]
  local params = req.RequestedParameters
  if not item then
    return modifyResult(status.BadMonitoredItemIdInvalid)
  end

  local trigger, deadband, compiledFilter, revisedFilter
  local code
  if item.Kind == "event" then
    compiledFilter, revisedFilter, code =
      eventFilter.compile(self.Services, params.Filter)
  else
    trigger, deadband = M.dataChangeFilter(params)
    code = trigger and Good or deadband
  end
  if code ~= Good then
    return modifyResult(code, revisedFilter)
  end

  local sampling = reviseSamplingInterval(self, sub, item.Node, params.SamplingInterval)
  local size = reviseQueueSize(self, item.Kind, params.QueueSize)

  trimQueue(item, size, params.DiscardOldest)
  item.SamplingInterval = sampling
  item.NextSample = compat.timestamp() + sampling / 1000
  item.QueueSize = size
  item.DiscardOldest = params.DiscardOldest
  item.ClientHandle = params.ClientHandle
  item.Timestamps = timestampsToReturn
  item.Trigger = trigger
  item.Deadband = deadband
  item.EventFilter = compiledFilter or item.EventFilter

  return {
    StatusCode = Good,
    RevisedSamplingInterval = sampling,
    RevisedQueueSize = size,
    FilterResult = revisedFilter or {TypeId = "i=0"}
  }
end

function M:modifyMonitoredItems(session, req)
  local sub = self:get(session, req.SubscriptionId)
  if req.TimestampsToReturn < 0 or req.TimestampsToReturn > 3 then
    error(status.BadTimestampsToReturnInvalid)
  end
  local result = {}
  for i, change in ipairs(req.ItemsToModify or {}) do
    result[i] = self:modifyMonitoredItem(sub, change, req.TimestampsToReturn)
  end
  return {Results = result}
end

function M:setMonitoringMode(session, req)
  local sub = self:get(session, req.SubscriptionId)
  if not validMode(req.MonitoringMode) then
    error(status.BadMonitoringModeInvalid)
  end
  local result = {}
  for i, id in ipairs(req.MonitoredItemIds or {}) do
    local item = sub.Items[id]
    if not item then
      result[i] = status.BadMonitoredItemIdInvalid
    else
      local old = item.Mode
      item.Mode = req.MonitoringMode
      result[i] = Good
      if item.Mode == Mode.Disabled then
        item.Queue, item.Pending = {}, nil
        item.OverflowQueued = false
      elseif old == Mode.Disabled and item.Kind == "data" then
        item.Last = nil
        self:sample(item)
      end
    end
  end
  return {Results = result}
end

function M:deleteMonitoredItems(session, req)
  local sub = self:get(session, req.SubscriptionId)
  local result = {}
  for i, id in ipairs(req.MonitoredItemIds or {}) do
    local item = sub.Items[id]
    if item then
      self:unwatch(item)
      sub.Items[id] = nil
      sub.ItemCount = sub.ItemCount-1
      result[i] = Good
    else
      result[i] = status.BadMonitoredItemIdInvalid
    end
  end
  return {Results = result}
end

-- Select the oldest reportable queue head in a Subscription.
local function nextQueuedItem(sub)
  local selected
  for _, item in pairs(sub.Items) do
    local value = item.Mode == Mode.Reporting and item.Queue[1]
    if value and (not selected or value.QueueOrdinal < selected.Queue[1].QueueOrdinal) then
      selected = item
    end
  end
  return selected
end

function M:notification(sub, now)
  local data, events, count, limit = {}, {}, 0, sub.MaxNotifications
  if limit == 0 then
    limit = math.huge
  end
  while count < limit do
    local item = nextQueuedItem(sub)
    if not item then break end
    count = count + 1
    if item.Kind == "event" then
      events[#events + 1] = {
        ClientHandle = item.ClientHandle,
        EventFields = dequeue(item),
      }
    else
      data[#data + 1] = {
        ClientHandle = item.ClientHandle,
        Value = dequeue(item),
      }
    end
  end
  if count == 0 then
    return
  end
  local sequence = nextSequence(sub)
  local notificationData = {}
  if data[1] then
    notificationData[#notificationData + 1] = {
      TypeId = "i=809", Body = {MonitoredItems = data, DiagnosticInfos = {}}}
  end
  if events[1] then
    notificationData[#notificationData + 1] = {
      TypeId = "i=914", Body = {Events = events}}
  end
  local message = {SequenceNumber = sequence, PublishTime = now,
    NotificationData = notificationData}
  sub.Retransmit[sequence] = tools.copy(message)
  sub.RetransmitOrder[#sub.RetransmitOrder+1] = sequence
  if #sub.RetransmitOrder > self.MaxRetransmitQueueSize then
    sub.Retransmit[table.remove(sub.RetransmitOrder, 1)] = nil
  end
  return message
end

-- Add a regular Event while preserving the overflow marker's required position.
local function enqueueEvent(item, fields)
  if item.OverflowQueued and not item.DiscardOldest then
    enqueue(item, fields, #item.Queue)
  else
    enqueue(item, fields)
  end
end

-- Add the overflow control Event without applying the user's WhereClause.
local function enqueueOverflow(manager, item)
  local event = manager.Services.events:queueOverflow()
  local fields = eventFilter.project(item.EventFilter, event)
  fields.QueueOverflow = true
  item.OverflowQueued = true
  if item.DiscardOldest then
    enqueue(item, fields, 1)
  else
    enqueue(item, fields)
  end
end

-- Queue one projected Event and report the first loss with a control Event.
local function queueEvent(manager, item, fields)
  if notificationCount(item) >= item.QueueSize then
    local index
    if item.DiscardOldest then
      index = item.OverflowQueued and 2 or 1
    else
      index = item.OverflowQueued and #item.Queue - 1 or #item.Queue
    end
    table.remove(item.Queue, index)
    enqueueEvent(item, fields)
    if not item.OverflowQueued then enqueueOverflow(manager, item) end
  else
    enqueueEvent(item, fields)
  end
end

function M:queueEvent(notifiers, event, isSubtype)
  local visited = {}
  local items = {}
  for notifierId in pairs(notifiers) do
    for item in pairs(self.EventItems[notifierId] or {}) do
      if not visited[item] then
        visited[item] = true
        items[#items + 1] = item
      end
    end
  end
  table.sort(items, function(left, right) return left.Id < right.Id end)
  for _, item in ipairs(items) do
    if item.Mode ~= Mode.Disabled and
        eventFilter.matches(item.EventFilter, event, isSubtype) then
      local fields = eventFilter.project(item.EventFilter, event)
      queueEvent(self, item, fields)
    end
  end
end

function M.hasNotifications(sub)
  for _, item in pairs(sub.Items) do
    if item.Mode == Mode.Reporting and item.Queue[1] then
      return true
    end
  end
  return false
end

function M:respond(sub, publish, now, keepAlive)
  local message, moreNotifications
  if keepAlive then
    message = {SequenceNumber = sub.Sequence, PublishTime = now, NotificationData = {}}
    moreNotifications = false
  else
    message = self:notification(sub, now)
    moreNotifications = M.hasNotifications(sub)
  end
  sub.KeepAliveCounter = 0
  sub.MessageSent = true
  sub.MoreNotifications = moreNotifications
  sub.State = keepAlive and KEEPALIVE or NORMAL
  publish.respond({SubscriptionId = sub.Id, AvailableSequenceNumbers = available(sub),
    MoreNotifications = moreNotifications, NotificationMessage = message,
    Results = publish.Results, DiagnosticInfos = {}})
end

local function highestReady(ready, served)
  local selected
  for sub in pairs(ready) do
    if not served[sub.Id] and (not selected or sub.Priority > selected.Priority or
        (sub.Priority == selected.Priority and sub.Id < selected.Id)) then
      selected = sub
    end
  end
  return selected
end

-- A scheduling round gives each ready Subscription one response. Persisting
-- the round across Publish calls also prevents a continuous notification
-- backlog from starving another Subscription in the same Session.
local function selectReady(session, ready)
  local served = session.PublishRound
  if not served then
    served = {}
    session.PublishRound = served
  end
  local selected = highestReady(ready, served)
  if not selected and next(ready) then
    served = {}
    session.PublishRound = served
    selected = highestReady(ready, served)
  end
  return selected
end

-- A true ready value sends Notifications; false sends one keep-alive.
local function drainReady(manager, session, now, ready)
  local delivered = false
  local responded = {}
  while session.PublishRequests[1] do
    local sub = selectReady(session, ready)
    if not sub then
      break
    end
    local keepAlive = ready[sub] == false
    session.PublishRound[sub.Id] = true
    sub.LifetimeCounter = 0
    manager:respond(sub, table.remove(session.PublishRequests, 1), now, keepAlive)
    delivered = true
    responded[sub] = true
    if keepAlive or not sub.MoreNotifications then
      ready[sub] = nil
    end
  end
  return delivered, responded
end

-- A LATE Subscription or one with MoreNotifications consumes a newly queued
-- Publish request immediately instead of waiting for another publishing cycle.
local function deliverReady(manager, session, now)
  local ready = {}
  for _, sub in pairs(manager.Subscriptions) do
    if sub.Session == session then
      local notifications = sub.Enabled and M.hasNotifications(sub)
      if sub.State == LATE then
        ready[sub] = notifications
      elseif sub.MoreNotifications and notifications then
        ready[sub] = true
      end
    end
  end
  return drainReady(manager, session, now, ready)
end

-- Deliver queued notifications to already-outstanding Publish requests. This
-- is used during graceful shutdown so a final lifecycle Event is not dropped.
function M:flush(now)
  now = now or compat.timestamp()
  local sessions = {}
  for _, sub in pairs(self.Subscriptions) do
    if sub.Enabled and M.hasNotifications(sub) and sub.Session.PublishRequests[1] then
      local session = sub.Session
      local ready = sessions[session] or {}
      ready[sub] = true
      sessions[session] = ready
    end
  end
  for session, ready in pairs(sessions) do
    drainReady(self, session, now, ready)
  end
end

function M:publish(session, req, respond, channelId)
  local hasStatusChange = session.StatusChanges[1]
  if session.SubscriptionCount == 0 and not hasStatusChange then
    error(status.BadNoSubscription)
  end
  if #session.PublishRequests >= self.MaxPublishRequestsPerSession then
    error(status.BadTooManyPublishRequests)
  end
  local results = {}
  for i, ack in ipairs(req.SubscriptionAcknowledgements) do
    local sub = self.Subscriptions[ack.SubscriptionId]
    if not sub or sub.Session ~= session then
      results[i] = status.BadSubscriptionIdInvalid
    elseif not sub.Retransmit[ack.SequenceNumber] then
      results[i] = status.BadSequenceNumberUnknown
    else
      sub.Retransmit[ack.SequenceNumber] = nil
      for n, v in ipairs(sub.RetransmitOrder) do
        if v == ack.SequenceNumber then
          table.remove(sub.RetransmitOrder, n)
          break
        end
      end
      results[i] = Good
    end
  end
  local timeout = req.RequestHeader.TimeoutHint / 1000
  session.PublishRequests[#session.PublishRequests+1] = {
    respond = respond,
    Results = results,
    ChannelId = channelId,
    Deadline = timeout>0 and compat.timestamp()+timeout or nil
  }
  if deliverStatusChange(session) then
    return
  end
  local now = compat.timestamp()
  if deliverReady(self, session, now) then
    return
  end
  self:tick(now)
end

function M:cancelChannel(channelId)
  for _, sub in pairs(self.Subscriptions) do
    local q = sub.Session.PublishRequests
    local i = 1
    while q[i] do
      if q[i].ChannelId == channelId then
        table.remove(q, i)
      else
        i = i+1
      end
    end
  end
end

function M:republish(session, req)
  local sub = self:get(session, req.SubscriptionId)
  sub.LifetimeCounter = 0
  local msg = sub.Retransmit[req.RetransmitSequenceNumber]
  if not msg then
    error(status.BadMessageNotAvailable)
  end
  return {NotificationMessage = tools.copy(msg)}
end

function M:tick(now)
  now = now or compat.timestamp()
  for _, sub in pairs(self.Subscriptions) do
    for _, item in ipairs(sortedItems(sub.Items)) do
      if item.Kind == "data" and item.Mode ~= Mode.Disabled and
          now >= item.NextSample then
        if item.Pending or self.Services.nodeset[item.Node.NodeId].Attrs.NodeCallback then
          self:sample(item, now)
        else
          item.NextSample = now+item.SamplingInterval/1000
        end
      end
    end
  end
  -- Expire timed-out Publish requests before assigning publishing cycles.
  local sessions = {}
  for _, sub in pairs(self.Subscriptions) do
    sessions[sub.Session] = true
  end
  for session in pairs(sessions) do
    local q = session.PublishRequests
    local i = 1
    while q[i] do
      if q[i].Deadline and now>=q[i].Deadline then
        local p = table.remove(q, i)
        p.respond(nil, status.BadTimeout)
      else
        i = i+1
      end
    end
  end
  local expired = {}
  local readyBySession = {}
  for _, sub in pairs(self.Subscriptions) do
    if now >= sub.NextPublish then
      sub.NextPublish = now+sub.Interval/1000
      local q = sub.Session.PublishRequests
      if q[1] then
        sub.LifetimeCounter = 0
        local ready
        if sub.Enabled and M.hasNotifications(sub) then
          ready = true
        elseif sub.State == LATE or not sub.MessageSent then
          ready = false
        else
          sub.KeepAliveCounter = sub.KeepAliveCounter+1
          if sub.KeepAliveCounter>=sub.KeepAlive then
            ready = false
          else
            sub.State = KEEPALIVE
          end
        end
        if ready ~= nil then
          local candidates = readyBySession[sub.Session] or {}
          candidates[sub] = ready
          readyBySession[sub.Session] = candidates
        end
      else
        sub.LifetimeCounter = sub.LifetimeCounter+1
        if sub.State ~= LATE then
          if not sub.MessageSent or (sub.Enabled and M.hasNotifications(sub)) then
            sub.State = LATE
          else
            sub.KeepAliveCounter = sub.KeepAliveCounter+1
            sub.State = sub.KeepAliveCounter>=sub.KeepAlive and LATE or KEEPALIVE
          end
        end
        if sub.LifetimeCounter>=sub.Lifetime then
          expired[#expired+1] = sub
        end
      end
    end
  end
  for session, ready in pairs(readyBySession) do
    local _, responded = drainReady(self, session, now, ready)
    for sub in pairs(ready) do
      if not responded[sub] then
        sub.State = LATE
      end
    end
  end
  for _, sub in ipairs(expired) do
    self:deleteSubscription(sub, status.BadTimeout, now)
  end
end

return M
