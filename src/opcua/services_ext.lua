local tools = require("opcua.tools")
local compat = require("opcua.compat")
local trace = require("opcua.trace")
local const = require("opcua.const")
local s = require("opcua.status_codes")
local Msg = require("opcua.binary.message_id")

local traceD = trace.dbg
local traceI = trace.inf
local traceE = trace.err

local fmt = string.format
local tins = table.insert

local HasTypeDefinition = "i=40"
local ServerObject = "i=2253"

local EventType = {
  AuditOpenSecureChannel = "i=2060",
  AuditCreateSession = "i=2071",
  AuditActivateSession = "i=2075",
  AuditCertificateInvalid = "i=2086",
  AuditAddNodes = "i=2091",
  AuditDeleteNodes = "i=2093",
  AuditAddReferences = "i=2095",
  AuditDeleteReferences = "i=2097",
  AuditWriteUpdate = "i=2100",
  AuditUpdateMethod = "i=2127",
  GeneralModelChange = "i=2133",
}

local Encoding = {
  AddNodesItem = "i=376",
  AddReferencesItem = "i=381",
  DeleteNodesItem = "i=382",
  DeleteReferencesItem = "i=387",
  ModelChangeStructure = "i=879",
}

local Good = s.Good
local BadInvalidArgument = s.BadInvalidArgument
local BadNodeClassInvalid = s.BadNodeClassInvalid
local BadReferenceTypeIdInvalid =  s.BadReferenceTypeIdInvalid
local BadSourceNodeIdInvalid = s.BadSourceNodeIdInvalid
local BadTargetNodeIdInvalid = s.BadTargetNodeIdInvalid
local BadServerUriInvalid = s.BadServerUriInvalid
local BadNothingToDo = s.BadNothingToDo
local BadParentNodeIdInvalid = s.BadParentNodeIdInvalid
local BadTypeDefinitionInvalid = s.BadTypeDefinitionInvalid
local BadInternalError = s.BadInternalError
local BadNodeIdInvalid = s.BadNodeIdInvalid

local function emitEvent(self, params)
  if self.config.events.enabled == false then return end
  if not self.events then
    self.events = require("opcua.events.init").new(self, self.config)
  end
  return self.events:emit(params)
end

local function auditFields(self, req, session, success)
  local header = req.RequestHeader or {}
  return {
    ActionTimeStamp = tools.variant.datetime(compat.timestamp()),
    Status = tools.variant.boolean(success),
    ServerId = tools.variant.string(self.config.applicationUri),
    ClientAuditEntryId = tools.variant.string(header.AuditEntryId or ""),
    ClientUserId = tools.variant.string(session.clientUserId or ""),
  }
end

local function emitAudit(self, eventType, req, session, success, message, fields, sourceNode, sourceName)
  if self.config.events.enabled == false or self.config.events.auditing == false then return end
  local values = auditFields(self, req, session, success)
  for name, value in pairs(fields) do values[name] = value end
  return self:emitEvent({
    EventType = eventType, SourceNode = sourceNode or ServerObject,
    SourceName = sourceName,
    Message = {Text = message}, Severity = success and 1 or 500,
    Fields = values,
  })
end

local function emitCertificateAudit(self, req, session, certificate, message)
  local fields = {
    Certificate = tools.variant.bytestring(certificate),
    ClientUserId = tools.variant.string("System/Certificate"),
  }
  return self:emitAudit(EventType.AuditCertificateInvalid, req, session, false, message, fields, nil, "Security/Certificate")
end

local function auditOpenSecureChannel(self, req, channel, success, securityPolicyUri, clientCertificate, clientCertificateThumbprint, certificateErrorEventId)
  local fields = {
    SecureChannelId = tools.variant.string(tostring(channel.channelId)),
    ClientCertificate = tools.variant.bytestring(clientCertificate),
    ClientCertificateThumbprint = tools.variant.string(tools.byteStringToString(clientCertificateThumbprint)),
    RequestType = tools.variant.int32(req.RequestType),
    SecurityPolicyUri = tools.variant.string(securityPolicyUri),
    SecurityMode = tools.variant.int32(req.SecurityMode),
    RequestedLifetime = tools.variant.double(req.RequestedLifetime),
    ClientUserId = tools.variant.string("System/OpenSecureChannel"),
  }
  if certificateErrorEventId then
    fields.CertificateErrorEventId = tools.variant.string(tools.byteStringToString(certificateErrorEventId))
  end
  return self:emitAudit(EventType.AuditOpenSecureChannel, req, {}, success, success and "SecureChannel opened" or "SecureChannel open failed", fields, nil, "SecureChannel/OpenSecureChannel")
end

local function emitAuditOpenSecureChannel(self, req, channel, success, policy)
  return self:auditOpenSecureChannel(req, channel, success, policy.uri,
    policy:getRemoteCert() or "", policy:getRemoteThumbprint() or "")
end

local function emitSessionCreated(self, req, session, success, revisedSessionTimeout, channel)
  local thumbprint = success and channel:getLocalPolicy():getRemoteThumbprint() or ""
  return self:emitAudit(EventType.AuditCreateSession, req, session, success,
    success and "Session created" or "Session creation failed", {
      SessionId = tools.variant.nodeid(session.sessionId or "i=0"),
      SecureChannelId = tools.variant.string(tostring(channel.channelId or "")),
      ClientCertificate = tools.variant.bytestring(req.ClientCertificate),
      ClientCertificateThumbprint = tools.variant.string(tools.byteStringToString(thumbprint or "")),
      RevisedSessionTimeout = tools.variant.double(revisedSessionTimeout),
      ClientUserId = tools.variant.string("System/CreateSession"),
    }, nil, "Session/CreateSession")
end

local function emitSessionActivated(self, req, session, success, secureChannelId)
  return self:emitAudit(EventType.AuditActivateSession, req, session, success,
    success and "Session activated" or "Session activation failed", {
      SessionId = tools.variant.nodeid(session.sessionId or "i=0"),
      ClientSoftwareCertificates = tools.variant.extensionobject({}, true),
      UserIdentityToken = tools.variant.extensionobject({TypeId = "i=0"}),
      SecureChannelId = tools.variant.string(secureChannelId),
    }, nil, "Session/ActivateSession")
end

local function emitWriteAudit(self, req, session, operation, statusCode)
  local indexRange = operation.IndexRange and operation.IndexRange ~= "" and
    tools.variant.string(operation.IndexRange) or tools.variant.null()
  return self:emitAudit(EventType.AuditWriteUpdate, req, session, statusCode == Good,
    statusCode == Good and "Attribute written" or "Attribute write failed", {
      AttributeId = tools.variant.uint32(operation.AttributeId),
      IndexRange = indexRange,
      OldValue = operation.OldValue,
      NewValue = operation.NewValue,
    }, operation.Node and operation.NodeId or ServerObject, "Attribute/Write")
end

local function setCommonAttributes(node, nodeAttrs)
  node.Attrs.DisplayName = nodeAttrs.NodeAttributes.Body.DisplayName
  node.Attrs.Description = nodeAttrs.NodeAttributes.Body.Description
  node.Attrs.WriteMask = nodeAttrs.NodeAttributes.Body.WriteMask
  node.Attrs.UserWriteMask = nodeAttrs.NodeAttributes.Body.UserWriteMask
end

local function setVariableAttributes(node, allAttrs)
  setCommonAttributes(node, allAttrs)
  local nodeAttrs = allAttrs.NodeAttributes.Body
  node.Attrs.AccessLevel = nodeAttrs.AccessLevel
  if nodeAttrs.AccessLevel ~= nil then
    node.Attrs.UserAccessLevel = nodeAttrs.UserAccessLevel
  end
  if nodeAttrs.MinimumSamplingInterval ~= nil then
    node.Attrs.MinimumSamplingInterval = nodeAttrs.MinimumSamplingInterval
  end
  node.Attrs.Rank = nodeAttrs.ValueRank
  node.Attrs.Historizing = nodeAttrs.Historizing
end

-- Create Object node attributes from new object parameters
local function setObjectAttributes(node, nodeAttrs)
  setCommonAttributes(node, nodeAttrs)
  if nodeAttrs.EventNotifier then
    node.Attrs.EventNotifier = nodeAttrs.EventNotifier
  end
end

local function nodeTypeDefinition(node)
  for _, ref in ipairs(node.Refs) do
    if ref.isForward ~= false and ref.type == HasTypeDefinition then
      return ref.target
    end
  end
  return "i=0"
end

local function emitModelChanges(self, changes, message)
  if #changes == 0 then return end

  local values = {}
  for index, change in ipairs(changes) do
    values[index] = {
      TypeId = Encoding.ModelChangeStructure,
      Body = change,
    }
  end

  return self:emitEvent({
    EventType = EventType.GeneralModelChange,
    SourceNode = ServerObject,
    SourceName = "NodeManagement/ModelChange",
    Message = {Text = message},
    Severity = 1,
    Fields = {
      Changes = tools.variant.extensionobject(values, true),
    },
  })
end

local function addNode(self, node)
  local dbgOn = self.trace.dbgOn
  local errOn = self.trace.errOn
  local infOn = self.trace.infOn
  if dbgOn then traceD("Services:addNode |") end

  local editor = self.model:edit()

  local parent = editor:findNode(node.ParentNodeId)
  if not parent then
    if errOn then traceE(fmt("Services:addNode | Parent node '%s' not found", node.ParentNodeId)) end
    error(BadParentNodeIdInvalid)
  end

  local typeDefinition
  if node.TypeDefinition then
    typeDefinition = editor:findNode(node.TypeDefinition)
    local nodeClass = typeDefinition.Attrs.NodeClass
    if not typeDefinition or (nodeClass ~= const.NodeClass.VariableType and nodeClass ~= const.NodeClass.ObjectType) then
      if errOn then traceE(fmt("Services:addNode | Type definition node '%s' is not a variable type or object type", node.TypeDefinition)) end
      error(BadTypeDefinitionInvalid)
    end
  end

  local refType = editor:findNode(node.ReferenceTypeId)
  if not refType or refType.Attrs.NodeClass ~= const.NodeClass.ReferenceType then
    if errOn then traceE(fmt("Services:addNode | Reference type node '%s' not found", node.ReferenceTypeId)) end
    error(BadReferenceTypeIdInvalid)
  end

  local newNode
  if node.NodeClass == const.NodeClass.Variable then
    if infOn then traceI("Services:addNode | Adding new variable node.") end
    local initialValue = node.NodeAttributes.Body.Value
    if tools.dataValueValid(initialValue) and initialValue.StatusCode == nil then
      initialValue.StatusCode = Good
    end
    if type(initialValue) == "table" and initialValue.Type ~= nil and
       initialValue.IsArray == nil then
      initialValue.IsArray = false
    end
    newNode = parent:addVariable(node.BrowseName, initialValue, typeDefinition, node.RequestedNewNodeId, refType)
    setVariableAttributes(newNode, node)
  elseif node.NodeClass == const.NodeClass.Object then
    if infOn then traceI("Services:addNode | Adding new object.") end
    newNode = parent:addObject(node.BrowseName, node.TypeDefinition, node.RequestedNewNodeId, node.ReferenceTypeId)
    setObjectAttributes(newNode, node)
  else
    error(BadNodeClassInvalid)
  end

  editor.Nodes:saveNodes({newNode.Node})
  editor:save()

  if infOn then traceI(fmt("Services:addNode | new node '%s' added", newNode.Attrs.NodeId)) end

  return newNode.Attrs.NodeId
end

local function addNodes(self, req, channel)
  local dbgOn = self.trace.dbgOn
  local errOn = self.trace.errOn
  local infOn = self.trace.infOn
  if dbgOn then traceD("Services:addNode |") end

  local session = self:checkSession(req, channel)
  local sessionId = session.sessionId

  if req.NodesToAdd == nil or req.NodesToAdd[1] == nil then
    if infOn then traceD(fmt("Services:addNodes(%s) | Nothing to do", sessionId)) end
    error(BadNothingToDo)
  end


  local results = {}
  for _, node in ipairs(req.NodesToAdd) do
    local suc, result = pcall(self.addNode, self, node)
    if suc == true then
      if infOn then traceD(fmt("Services:addNodes(%s) | Added node id '%s'", sessionId, result)) end
      tins(results, {StatusCode=Good, AddedNodeId=result})
    else
      if errOn then traceD(fmt("Services:addNodes(%s) | Error adding node %s", sessionId, result)) end
      tins(results, {StatusCode=result, AddedNodeId="i=0"})
    end
  end

  local success = true
  for _, result in ipairs(results) do
    if result.StatusCode ~= Good then success = false; break end
  end
  local nodes = {}
  for i, node in ipairs(req.NodesToAdd) do
    local body = tools.copy(node)
    body.RequestedNewNodeId = body.RequestedNewNodeId or "i=0"
    nodes[i] = {TypeId = Encoding.AddNodesItem, Body = body}
  end
  self:emitAudit(EventType.AuditAddNodes, req, session, success,
    success and "Nodes added" or "AddNodes failed", {
    NodesToAdd = tools.variant.extensionobject(nodes, true),
  }, nil, "NodeManagement/AddNodes")

  local changes = {}
  for _, result in ipairs(results) do
    if result.StatusCode == Good then
      changes[#changes + 1] = {
        Affected = result.AddedNodeId,
        AffectedType = nodeTypeDefinition(self.nodeset[result.AddedNodeId]),
        Verb = const.ModelChangeStructureVerbMask.NodeAdded,
      }
    end
  end
  self:emitModelChanges(changes, "Nodes added")

  return {Results=results}
end

local function addReference(self, item)
  local editor = self.model:edit()
  local source = editor:findNode(item.SourceNodeId)
  if not source then error(BadSourceNodeIdInvalid) end

  if item.TargetServerUri ~= nil and item.TargetServerUri ~= "" then
    error(BadServerUriInvalid)
  end

  local target = editor:findNode(item.TargetNodeId)
  if not target then error(BadTargetNodeIdInvalid) end
  if target.Attrs.NodeClass ~= item.TargetNodeClass then
    error(BadNodeClassInvalid)
  end

  local referenceType = editor:findNode(item.ReferenceTypeId)
  if not referenceType or
      referenceType.Attrs.NodeClass ~= const.NodeClass.ReferenceType then
    error(BadReferenceTypeIdInvalid)
  end

  source:addReference(target, referenceType, item.IsForward)
  editor:save()
end

local function addReferences(self, req, channel)
  local session = self:checkSession(req, channel)
  if req.ReferencesToAdd == nil or req.ReferencesToAdd[1] == nil then
    error(BadNothingToDo)
  end

  local results = {}
  for i, item in ipairs(req.ReferencesToAdd) do
    local success, result = pcall(self.addReference, self, item)
    results[i] = success and Good or result
  end

  local success = true
  local references = {}
  local changes = {}
  for index, result in ipairs(results) do
    if result ~= Good then
      success = false
    else
      local item = req.ReferencesToAdd[index]
      changes[#changes + 1] = {
        Affected = item.SourceNodeId,
        AffectedType = nodeTypeDefinition(self.nodeset[item.SourceNodeId]),
        Verb = const.ModelChangeStructureVerbMask.ReferenceAdded,
      }
    end
    references[index] = {
      TypeId = Encoding.AddReferencesItem,
      Body = tools.copy(req.ReferencesToAdd[index]),
    }
  end
  self:emitAudit(EventType.AuditAddReferences, req, session, success,
    success and "References added" or "AddReferences failed", {
      ReferencesToAdd = tools.variant.extensionobject(references, true),
    }, nil, "NodeManagement/AddReferences")
  self:emitModelChanges(changes, "References added")

  return {Results=results}
end

local function deleteNode(self, item)
  local editor = self.model:edit()
  editor.Nodes:deleteNode(item.NodeId, item.DeleteTargetReferences)
  editor:save()
end

local function deleteNodes(self, req, channel)
  local dbgOn = self.trace.dbgOn
  local errOn = self.trace.errOn
  local infOn = self.trace.infOn
  local session = self:checkSession(req, channel)
  local sessionId = session.sessionId

  if req.NodesToDelete == nil or req.NodesToDelete[1] == nil then
    if infOn then traceD(fmt("Services:deleteNodes(%s) | Nothing to do", sessionId)) end
    error(BadNothingToDo)
  end

  local results = {}
  local deletedTypes = {}
  for index, item in ipairs(req.NodesToDelete) do
    local node = self.nodeset[item.NodeId]
    local success, result = pcall(self.deleteNode, self, item)
    if success then
      deletedTypes[index] = nodeTypeDefinition(node)
      if dbgOn then traceD(fmt("Services:deleteNodes(%s) | Deleted node '%s'", sessionId, item.NodeId)) end
      tins(results, Good)
    else
      if errOn then traceE(fmt("Services:deleteNodes(%s) | Failed to delete node '%s': %s", sessionId, item.NodeId, result)) end
      tins(results, result)
    end
  end

  local success = true
  for _, result in ipairs(results) do
    if result ~= Good then success = false; break end
  end
  local nodes = {}
  for i, item in ipairs(req.NodesToDelete) do
    nodes[i] = {TypeId = Encoding.DeleteNodesItem, Body = tools.copy(item)}
  end
  self:emitAudit(EventType.AuditDeleteNodes, req, session, success,
    success and "Nodes deleted" or "DeleteNodes failed", {
    NodesToDelete = tools.variant.extensionobject(nodes, true),
  }, nil, "NodeManagement/DeleteNodes")

  local changes = {}
  for index, result in ipairs(results) do
    if result == Good then
      changes[#changes + 1] = {
        Affected = req.NodesToDelete[index].NodeId,
        AffectedType = deletedTypes[index],
        Verb = const.ModelChangeStructureVerbMask.NodeDeleted,
      }
    end
  end
  self:emitModelChanges(changes, "Nodes deleted")

  return {Results=results}
end

local function deleteReference(self, item)
  local editor = self.model:edit()
  local source = editor:findNode(item.SourceNodeId)
  if not source then error(BadSourceNodeIdInvalid) end

  local target = editor:findNode(item.TargetNodeId)
  if not target then error(BadTargetNodeIdInvalid) end

  local referenceType = editor:findNode(item.ReferenceTypeId)
  if not referenceType or
      referenceType.Attrs.NodeClass ~= const.NodeClass.ReferenceType then
    error(BadReferenceTypeIdInvalid)
  end

  source:deleteReference(target, referenceType, item.IsForward,
    item.DeleteBidirectional)
  editor:save()
end

local function deleteReferences(self, req, channel)
  local session = self:checkSession(req, channel)
  if req.ReferencesToDelete == nil or req.ReferencesToDelete[1] == nil then
    error(BadNothingToDo)
  end

  local results = {}
  for i, item in ipairs(req.ReferencesToDelete) do
    local success, result = pcall(self.deleteReference, self, item)
    results[i] = success and Good or result
  end

  local success = true
  local references = {}
  local changes = {}
  for index, result in ipairs(results) do
    if result ~= Good then
      success = false
    else
      local item = req.ReferencesToDelete[index]
      changes[#changes + 1] = {
        Affected = item.SourceNodeId,
        AffectedType = nodeTypeDefinition(self.nodeset[item.SourceNodeId]),
        Verb = const.ModelChangeStructureVerbMask.ReferenceDeleted,
      }
    end
    references[index] = {
      TypeId = Encoding.DeleteReferencesItem,
      Body = tools.copy(req.ReferencesToDelete[index]),
    }
  end
  self:emitAudit(EventType.AuditDeleteReferences, req, session, success,
    success and "References deleted" or "DeleteReferences failed", {
      ReferencesToDelete = tools.variant.extensionobject(references, true),
    }, nil, "NodeManagement/DeleteReferences")
  self:emitModelChanges(changes, "References deleted")

  return {Results=results}
end

local function createSubscription(self, req, channel)
  local infOn = self.trace.infOn
  if infOn then traceI("Services:createSubscription |") end

  local session = self:checkSession(req, channel)
  return self:getSubscriptionManager():createSubscription(session, req)
end

local function getSubscriptionManager(self)
  if not self.subscriptions then
    self.subscriptions = require("opcua.subscriptions.init").new(self, self.config)
    self.subscriptions:start()
  end
  return self.subscriptions
end

local function modifySubscription(self, req, channel)
  return self:getSubscriptionManager():modifySubscription(self:checkSession(req, channel), req)
end

local function deleteSubscriptions(self, req, channel)
  return self:getSubscriptionManager():deleteSubscriptions(self:checkSession(req, channel), req.SubscriptionIds)
end

local function setPublishingMode(self, req, channel)
  return self:getSubscriptionManager():setPublishingMode(self:checkSession(req, channel), req)
end

local function createMonitoredItems(self, req, channel)
  return self:getSubscriptionManager():createMonitoredItems(self:checkSession(req, channel), req)
end

local function modifyMonitoredItems(self, req, channel)
  return self:getSubscriptionManager():modifyMonitoredItems(self:checkSession(req, channel), req)
end

local function setMonitoringMode(self, req, channel)
  return self:getSubscriptionManager():setMonitoringMode(self:checkSession(req, channel), req)
end

local function deleteMonitoredItems(self, req, channel)
  return self:getSubscriptionManager():deleteMonitoredItems(self:checkSession(req, channel), req)
end

local function publish(self, req, channel, respond)
  return self:getSubscriptionManager():publish(self:checkSession(req, channel), req, respond, channel.channelId)
end

local function republish(self, req, channel)
  return self:getSubscriptionManager():republish(self:checkSession(req, channel), req)
end

local function callMethod(self, method)
  local dbgOn = self.trace.dbgOn
  local errOn = self.trace.errOn
  if dbgOn then traceD("Services:callMethod |") end

  local response = {
    StatusCode = Good,
    InputArgumentResults = {},
    InputArgumentDiagnosticInfos = {},
    OutputArguments = nil
  }

  local browser = self.model:browse()
  local objectNode = browser:getNode(method.ObjectId)
  if objectNode.Attrs.NodeClass ~= const.NodeClass.Object then
    if errOn then traceE(fmt("Services:callMethod | ObjectId '%s' is not an object", method.ObjectId)) end
    response.StatusCode = BadNodeIdInvalid
    return response
  end

  local methodNode = browser:getNode(method.MethodId)
  if methodNode.Attrs.NodeClass ~= const.NodeClass.Method then
    if errOn then traceE(fmt("Services:callMethod | MethodId '%s' is not a method", method.MethodId)) end
    response.StatusCode = s.BadMethodInvalid
    return response
  end

  local inputArgumentsNode = methodNode:path("InputArguments")
  if inputArgumentsNode.Attrs.NodeClass ~= const.NodeClass.Variable then
    if errOn then traceE(fmt("Services:callMethod | InputArguments[1].NodeId '%s' is not a variable", method.InputArguments[1].NodeId)) end
    response.StatusCode = BadNodeIdInvalid
    return response
  end

  local func = methodNode.Attrs.NodeCallback
  if func == nil then
    if errOn then traceE(fmt("Services:callMethod | Node callback is nil")) end
    response.StatusCode = BadInternalError
    return response
  end

  local inputArgsDef = inputArgumentsNode.Attrs.Value.Value
  if #method.InputArguments < #inputArgsDef then
    if errOn then traceE(fmt("Services:callMethod | InputArguments count mismatch")) end
    response.StatusCode = s.BadArgumentsMissing
    return response
  end

  if #method.InputArguments > #inputArgsDef then
    if errOn then traceE(fmt("Services:callMethod | InputArguments count mismatch")) end
    response.StatusCode = s.BadTooManyArguments
    return response
  end

  for idx, field in ipairs(inputArgsDef) do
    local inputArgument = method.InputArguments[idx]
    if field.Body.DataType ~= string.format("i=%s", inputArgument.Type) then
      if errOn then traceE(fmt("Services:callMethod | InputArguments[%d].DataType '%s' is not a %s", idx, inputArgument.Type, field.DataType)) end
      response.StatusCode = BadInvalidArgument
      response.InputArgumentResults[idx] = BadInvalidArgument
    else
      response.InputArgumentResults[idx] = Good
    end
  end

  if response.StatusCode ~= Good then
    return response
  end

  local ok, result = pcall(func, method.ObjectId, method.MethodId, method.InputArguments)
  if ok then
    response.OutputArguments = result
    if dbgOn then traceD(fmt("Services:callMethod | Node callback result: %s", result)) end
  else
    if errOn then traceE(fmt("Services:callMethod | Node callback failed: %s", result)) end
    response.StatusCode = result
  end

  if errOn then traceD(fmt("Services:callMethod | Result: %s", response)) end

  return response
end

local function call(self, req, channel)
  local dbgOn = self.trace.dbgOn
  if dbgOn then traceI("Services:call |") end

  local session = self:checkSession(req, channel)

  local results = {}
  for _, method in ipairs(req.MethodsToCall) do
    local response = self:callMethod(method)
    tins(results, response)
    local sourceNode = self.nodeset[method.ObjectId] and method.ObjectId or nil
    self:emitAudit(EventType.AuditUpdateMethod, req, session,
      response.StatusCode == Good, response.StatusCode == Good and "Method called" or "Method call failed", {
        MethodId = tools.variant.nodeid(method.MethodId),
        InputArguments = tools.variant.variant(tools.copy(method.InputArguments), true),
      }, sourceNode, "Attribute/Call")
  end
  return {Results=results}
end

local function extShutdown(self)
  if self.events then
    self:emitEvent({
      EventType = "i=11446", SourceNode = ServerObject,
      Message = {Text = "Server stopped"}, Severity = 1,
      Fields = {SystemState = tools.variant.int32(const.ServerState.Shutdown)},
    })
    if self.subscriptions then self.subscriptions:flush() end
  end
  if self.subscriptions then
    self.subscriptions:shutdown()
  end
end


local function emitServerState(self, state)
  self:emitEvent({
    EventType = "i=11446", SourceNode = ServerObject,
    Message = {Text = "Server started"}, Severity = 1,
    Fields = {SystemState = tools.variant.int32(state)},
  })
end


local function processRequestExt(self, requestType)
  if requestType == Msg.CREATE_SUBSCRIPTION_REQUEST then
    return Msg.CREATE_SUBSCRIPTION_RESPONSE, self.createSubscription, "CreateSubscription"
  elseif requestType == Msg.MODIFY_SUBSCRIPTION_REQUEST then
    return Msg.MODIFY_SUBSCRIPTION_RESPONSE, self.modifySubscription, "ModifySubscription"
  elseif requestType == Msg.DELETE_SUBSCRIPTIONS_REQUEST then
    return Msg.DELETE_SUBSCRIPTIONS_RESPONSE, self.deleteSubscriptions, "DeleteSubscriptions"
  elseif requestType == Msg.SET_PUBLISHING_MODE_REQUEST then
    return Msg.SET_PUBLISHING_MODE_RESPONSE, self.setPublishingMode, "SetPublishingMode"
  elseif requestType == Msg.CREATE_MONITORED_ITEMS_REQUEST then
    return Msg.CREATE_MONITORED_ITEMS_RESPONSE, self.createMonitoredItems, "CreateMonitoredItems"
  elseif requestType == Msg.MODIFY_MONITORED_ITEMS_REQUEST then
    return Msg.MODIFY_MONITORED_ITEMS_RESPONSE, self.modifyMonitoredItems, "ModifyMonitoredItems"
  elseif requestType == Msg.SET_MONITORING_MODE_REQUEST then
    return Msg.SET_MONITORING_MODE_RESPONSE, self.setMonitoringMode, "SetMonitoringMode"
  elseif requestType == Msg.DELETE_MONITORED_ITEMS_REQUEST then
    return Msg.DELETE_MONITORED_ITEMS_RESPONSE, self.deleteMonitoredItems, "DeleteMonitoredItems"
  elseif requestType == Msg.PUBLISH_REQUEST then
    return Msg.PUBLISH_RESPONSE, self.publish, "Publish", true
  elseif requestType == Msg.REPUBLISH_REQUEST then
    return Msg.REPUBLISH_RESPONSE, self.republish, "Republish"
  elseif requestType == Msg.ADD_NODES_REQUEST then
    return Msg.ADD_NODES_RESPONSE, self.addNodes, "AddNodes"
  elseif requestType == Msg.ADD_REFERENCES_REQUEST then
    return Msg.ADD_REFERENCES_RESPONSE, self.addReferences, "AddReferences"
  elseif requestType == Msg.DELETE_NODES_REQUEST then
    return Msg.DELETE_NODES_RESPONSE, self.deleteNodes, "DeleteNodes"
  elseif requestType == Msg.DELETE_REFERENCES_REQUEST then
    return Msg.DELETE_REFERENCES_RESPONSE, self.deleteReferences, "DeleteReferences"
  elseif requestType == Msg.CALL_REQUEST then
    return Msg.CALL_RESPONSE, self.call, "Call"
  end
end

local function newServices(Svc)
  Svc.processRequestExt = processRequestExt
  Svc.emitEvent = emitEvent
  Svc.emitAudit = emitAudit
  Svc.emitCertificateAudit = emitCertificateAudit
  Svc.auditOpenSecureChannel = auditOpenSecureChannel
  Svc.emitAuditOpenSecureChannel = emitAuditOpenSecureChannel
  Svc.emitSessionCreated = emitSessionCreated
  Svc.emitSessionActivated = emitSessionActivated
  Svc.emitWriteAudit = emitWriteAudit
  Svc.emitServerState = emitServerState
  Svc.emitModelChanges = emitModelChanges
  Svc.addNode = addNode
  Svc.addNodes = addNodes
  Svc.addReference = addReference
  Svc.addReferences = addReferences
  Svc.deleteNode = deleteNode
  Svc.deleteNodes = deleteNodes
  Svc.deleteReference = deleteReference
  Svc.deleteReferences = deleteReferences
  Svc.getSubscriptionManager = getSubscriptionManager
  Svc.createSubscription = createSubscription
  Svc.modifySubscription = modifySubscription
  Svc.deleteSubscriptions = deleteSubscriptions
  Svc.setPublishingMode = setPublishingMode
  Svc.createMonitoredItems = createMonitoredItems
  Svc.modifyMonitoredItems = modifyMonitoredItems
  Svc.setMonitoringMode = setMonitoringMode
  Svc.deleteMonitoredItems = deleteMonitoredItems
  Svc.publish = publish
  Svc.republish = republish
  Svc.callMethod = callMethod
  Svc.call = call
  Svc.extShutdown = extShutdown
end

return newServices
