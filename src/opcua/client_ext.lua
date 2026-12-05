local MessageId = require("opcua.binary.message_id")
local BadNotConnected = require("opcua.status_codes").BadNotConnected

local function addNodes(self, params, callback)
  if not self:connected() then
    return nil, BadNotConnected
  end

  local _, err = self:checkSecureChannel()
  if err then
    return nil, err
  end

  local request
  request, err = self.services:createRequest(MessageId.ADD_NODES_REQUEST, params)
  if err then return nil, err end
  return self:execRequest(request, callback)
end

local function addReferences(self, params, callback)
  if not self:connected() then
    return nil, BadNotConnected
  end

  local _, err = self:checkSecureChannel()
  if err then
    return nil, err
  end

  local request
  request, err = self.services:createRequest(MessageId.ADD_REFERENCES_REQUEST, params)
  if err then return
    nil, err
  end

  return self:execRequest(request, callback)
end

local function deleteNodes(self, params, callback)
  if not self:connected() then
    return nil, BadNotConnected
  end

  local _, err = self:checkSecureChannel()
  if err then
    return nil, err
  end

  local request
  request, err =
    self.services:createRequest(MessageId.DELETE_NODES_REQUEST, params)
  if err then return nil, err end
  return self:execRequest(request, callback)
end

local function deleteReferences(self, params, callback)
  if not self:connected() then
    return nil, BadNotConnected
  end

  local _, err = self:checkSecureChannel()
  if err then
    return nil, err
  end

  local request
  request, err = self.services:createRequest(MessageId.DELETE_REFERENCES_REQUEST, params)
  if err then return
    nil, err
  end

  return self:execRequest(request, callback)
end

local function createSubscription(self, sub, callback)
  if not self:connected() then
    return nil, BadNotConnected
  end

  local _, err = self:checkSecureChannel()
  if err then
    return nil, err
  end

  local request
  request, err = self.services:createRequest(MessageId.CREATE_SUBSCRIPTION_REQUEST, sub)
  if err then return nil, err end
  return self:execRequest(request, callback)
end

local function subscriptionRequest(self, typeId, params, callback)
  if not self:connected() then
    return nil, BadNotConnected
  end
  local _, err = self:checkSecureChannel()
  if err then
    return nil, err
  end
  if typeId == MessageId.CREATE_MONITORED_ITEMS_REQUEST then
    for _, item in ipairs(params.ItemsToCreate or {}) do
      local node = item.ItemToMonitor
      node.IndexRange = node.IndexRange or ""
      node.DataEncoding = node.DataEncoding or {ns = 0}
      local p = item.RequestedParameters
      p.Filter = p.Filter or {TypeId = "i=0"}
    end
  elseif typeId == MessageId.MODIFY_MONITORED_ITEMS_REQUEST then
    for _, item in ipairs(params.ItemsToModify or {}) do
      local p = item.RequestedParameters
      p.Filter = p.Filter or {TypeId = "i=0"}
    end
  end
  local request
  request, err = self.services:createRequest(typeId, params)
  if err then
    return nil, err
  end
  if params and params.TimeoutHint then
    request.RequestHeader.TimeoutHint = params.TimeoutHint
  end
  return self:execRequest(request, callback)
end

local function modifySubscription(self, params, callback)
  return subscriptionRequest(self, MessageId.MODIFY_SUBSCRIPTION_REQUEST, params, callback)
end

local function deleteSubscriptions(self, subscriptionIds, callback)
  if type(subscriptionIds) == "number" then
    subscriptionIds = {subscriptionIds}
  end

  local params = {SubscriptionIds = subscriptionIds}
  return subscriptionRequest(self, MessageId.DELETE_SUBSCRIPTIONS_REQUEST, params, callback)
end

local function setPublishingMode(self, params, callback)
  return subscriptionRequest(self, MessageId.SET_PUBLISHING_MODE_REQUEST, params, callback)
end

local function createMonitoredItems(self, params, callback)
  return subscriptionRequest(self, MessageId.CREATE_MONITORED_ITEMS_REQUEST, params, callback)
end

local function modifyMonitoredItems(self, params, callback)
  return subscriptionRequest(self, MessageId.MODIFY_MONITORED_ITEMS_REQUEST, params, callback)
end

local function setMonitoringMode(self, params, callback)
  return subscriptionRequest(self, MessageId.SET_MONITORING_MODE_REQUEST, params, callback)
end

local function deleteMonitoredItems(self, params, callback)
  return subscriptionRequest(self, MessageId.DELETE_MONITORED_ITEMS_REQUEST, params, callback)
end

local function publish(self, params, callback)
  return subscriptionRequest(self, MessageId.PUBLISH_REQUEST, params, callback)
end

local function republish(self, params, callback)
  return subscriptionRequest(self, MessageId.REPUBLISH_REQUEST, params, callback)
end

local function call(self, ojectId, methodId, inputArguments, callback)

  if not self:connected() then
    return nil, BadNotConnected
  end

  local _, err = self:checkSecureChannel()
  if err then
    return nil, err
  end

  local params = {
    MethodsToCall = {
      {
        ObjectId = ojectId,
        MethodId = methodId,
        InputArguments = inputArguments
      }
    }
  }

  local request
  request, err = self.services:createRequest(MessageId.CALL_REQUEST, params)
  if err then return nil, err end
  request.LocaleIds = {}
  request.ProfileUris = {}

  return self:execRequest(request, callback)
end

local function extendClient(C)
  C.addNodes = addNodes
  C.addReferences = addReferences
  C.deleteNodes = deleteNodes
  C.deleteReferences = deleteReferences
  C.createSubscription = createSubscription
  C.modifySubscription = modifySubscription
  C.deleteSubscriptions = deleteSubscriptions
  C.setPublishingMode = setPublishingMode
  C.createMonitoredItems = createMonitoredItems
  C.modifyMonitoredItems = modifyMonitoredItems
  C.setMonitoringMode = setMonitoringMode
  C.deleteMonitoredItems = deleteMonitoredItems
  C.publish = publish
  C.republish = republish
  C.call = call
end

return extendClient
