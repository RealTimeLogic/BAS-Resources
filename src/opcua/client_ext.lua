local MessageId = require("opcua.binary.message_id")
local BadNotConnected = require("opcua.status_codes").BadNotConnected

local function send(self, typeId, params, callback, subscription)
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
  if subscription and params and params.TimeoutHint then
    request.RequestHeader.TimeoutHint = params.TimeoutHint
  end
  return self:execRequest(request, callback)
end

-- Only subscription operations that accept a timeout hint set it on the header.
local function method(name, subscription)
  return function(self, params, callback)
    return send(self, MessageId[name], params, callback, subscription)
  end
end

local function deleteSubscriptions(self, subscriptionIds, callback)
  if type(subscriptionIds) == "number" then
    subscriptionIds = {subscriptionIds}
  end

  local params = {SubscriptionIds = subscriptionIds}
  return send(self, MessageId.DELETE_SUBSCRIPTIONS_REQUEST, params, callback, true)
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
  C.addNodes = method("ADD_NODES_REQUEST")
  C.addReferences = method("ADD_REFERENCES_REQUEST")
  C.deleteNodes = method("DELETE_NODES_REQUEST")
  C.deleteReferences = method("DELETE_REFERENCES_REQUEST")
  C.createSubscription = method("CREATE_SUBSCRIPTION_REQUEST")
  C.modifySubscription = method("MODIFY_SUBSCRIPTION_REQUEST", true)
  C.deleteSubscriptions = deleteSubscriptions
  C.setPublishingMode = method("SET_PUBLISHING_MODE_REQUEST", true)
  C.createMonitoredItems = method("CREATE_MONITORED_ITEMS_REQUEST", true)
  C.modifyMonitoredItems = method("MODIFY_MONITORED_ITEMS_REQUEST", true)
  C.setMonitoringMode = method("SET_MONITORING_MODE_REQUEST", true)
  C.deleteMonitoredItems = method("DELETE_MONITORED_ITEMS_REQUEST", true)
  C.publish = method("PUBLISH_REQUEST", true)
  C.republish = method("REPUBLISH_REQUEST", true)
  C.call = call
end

return extendClient
