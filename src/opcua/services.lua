local tools = require("opcua.tools")
local compat = require("opcua.compat")
local crypto = require("opcua.crypto").crypto
local securePolicy = require("opcua.binary.crypto.policy")
local Q = require("opcua.binary.queue")
local BinaryDecoder = require("opcua.binary.decoder")
local srvObject = require("opcua.server_object")
local trace = require("opcua.trace")
local const = require("opcua.const")
local version = require("opcua.version")
local s = require("opcua.status_codes")
local NodeId = require("opcua.node_id")
local numericRange = require("opcua.numeric_range")
local Msg = require("opcua.binary.message_id")

local AttributeId = const.AttributeId
local NodeClass = const.NodeClass

local traceD = trace.dbg
local traceI = trace.inf
local traceE = trace.err

local fmt = string.format
local tins = table.insert

local HasTypeDefinition = "i=40"

local Good = s.Good
local BadInvalidArgument = s.BadInvalidArgument
local BadNodeIdUnknown = s.BadNodeIdUnknown
local BadNodeClassInvalid = s.BadNodeClassInvalid
local BadBrowseDirectionInvalid = s.BadBrowseDirectionInvalid
local BadReferenceTypeIdInvalid =  s.BadReferenceTypeIdInvalid
local BadNothingToDo = s.BadNothingToDo
local BadNoMatch = s.BadNoMatch
local BadInternalError = s.BadInternalError
local BadUserAccessDenied = s.BadUserAccessDenied
local BadIdentityTokenRejected = s.BadIdentityTokenRejected
local BadIdentityTokenInvalid = s.BadIdentityTokenInvalid
local BadApplicationSignatureInvalid = s.BadApplicationSignatureInvalid
local BadUserSignatureInvalid = s.BadUserSignatureInvalid
local BadTooManySessions = s.BadTooManySessions
local BadSessionClosed = s.BadSessionClosed
local BadRequestHeaderInvalid = s.BadRequestHeaderInvalid
local BadSessionNotActivated = s.BadSessionNotActivated

local Svc = {}
Svc.__index = Svc

function Svc:processRequest(connection, msg, channel)
  local responseType
  local service
  local reqName
  local deferred
  local requestType = msg.TypeId
  if requestType == Msg.FIND_SERVERS_REQUEST then
    responseType = Msg.FIND_SERVERS_RESPONSE
    service = self.findServers
    reqName = "FindServers"
  elseif requestType == Msg.GET_ENDPOINTS_REQUEST then
    responseType = Msg.GET_ENDPOINTS_RESPONSE
    service = self.getEndpoints
    reqName = "GetEndpoints"
  elseif requestType == Msg.CREATE_SESSION_REQUEST then
    responseType = Msg.CREATE_SESSION_RESPONSE
    service = self.createSession
    reqName = "CreateSession"
  elseif requestType == Msg.ACTIVATE_SESSION_REQUEST then
    responseType = Msg.ACTIVATE_SESSION_RESPONSE
    service = self.activateSession
    reqName = "ActivateSession"
  elseif requestType == Msg.CLOSE_SESSION_REQUEST then
    responseType = Msg.CLOSE_SESSION_RESPONSE
    service = self.closeSession
    reqName = "CloseSession"
  elseif requestType == Msg.BROWSE_REQUEST then
    responseType = Msg.BROWSE_RESPONSE
    service = self.browse
    reqName = "Browse"
  elseif requestType == Msg.READ_REQUEST then
    responseType = Msg.READ_RESPONSE
    service = self.read
    reqName = "Read"
  elseif requestType == Msg.WRITE_REQUEST then
    responseType = Msg.WRITE_RESPONSE
    service = self.write
    reqName = "Write"
  elseif requestType == Msg.TRANSLATE_BROWSE_PATHS_TO_NODE_IdS_REQUEST then
    responseType = Msg.TRANSLATE_BROWSE_PATHS_TO_NODE_IdS_RESPONSE
    service = self.translateBrowsePaths
    reqName = "TranslateBrowsePathsToNodeIds"
  elseif self.processRequestExt then
    responseType, service, reqName, deferred = self:processRequestExt(requestType)
  end

  if not service or (deferred and not channel) then
    return connection:responseServiceFault(msg, s.BadServiceUnsupported)
  end

  local dbgOn = connection.trace.dbgOn
  local errOn = connection.trace.errOn
  if dbgOn then traceD(fmt("%s Processing %s request handle %d", connection.logId, reqName, msg.Body.RequestHeader.RequestHandle)) end

  local function respond(result, code)
    if code then
      if errOn then traceE(fmt("%s Failed to call %s: %s", connection.logId, reqName, code)) end
      return connection:responseServiceFault(msg, code)
    end
    if dbgOn then traceD(fmt("%s Encoding %s response", connection.logId, reqName)) end
    local response = connection.encoder:createResponse(responseType,
      connection:fillResponseParams(msg, Good), result)
    connection.encoder:message(response)
    return result
  end

  local ok
  local result
  if deferred then
    -- The peer can close between dequeuing a Publish and sending it.
    -- A failed reply must not terminate the shared subscription timer.
    local function reply(data, code)
      local sent, err = pcall(respond, data, code)
      if not sent and errOn then
        traceE(fmt("%s Failed to send deferred %s response: %s", connection.logId, reqName, err))
      end
    end
    ok, result = pcall(service, self, msg.Body, channel, reply)
  else
    ok, result = pcall(service, self, msg.Body, channel)
  end
  if not ok then
    return respond(nil, result)
  elseif not deferred then
    return respond(result)
  end
end

function Svc:start()
  self.nodeset = self.model.Nodes
  self.srvObject = srvObject()
  self.srvObject:start(self.config, self)
  if self.emitServerState then
    self:emitServerState(const.ServerState.Running)
  end
end

function Svc.hello(--[[endpointUrl]])
--  self.EndpointUrl = endpointUrl
end

function Svc:openSecureChannel(req, channel)
  local infOn = self.trace.infOn
  if infOn then traceI(fmt("Services:openSecureChannel(ch:%s)", channel.channelId)) end
  local policy = channel:getLocalPolicy()
  if self.emitAuditOpenSecureChannel then
    self:emitAuditOpenSecureChannel(req, channel, true,  policy)
  end
end

function Svc:closeSecureChannel(_, channel)
  local dbgOn = self.trace.dbgOn
  if dbgOn then traceD(fmt("Services:closeSecureChannel(ch:%s)", channel.channelId)) end

  local channelId = channel.channelId
  if self.subscriptions then
    self.subscriptions:cancelChannel(channelId)
  end
  local session = self.sessions[channelId]
  self.sessions[channelId] = nil
  if session then
    session.channelId = nil
    if dbgOn then traceD(fmt("Services:closeSecureChannel(ch:%s) Session '%s' deactivated", channelId, session.sessionId)) end
  end
end

function Svc:getServerDescription()
  local dbgOn = self.trace.dbgOn
  if dbgOn then traceD("Services:GetServerDescription | ") end

  local endpointUrls = {}
  for _,endpoint in ipairs(self.config.endpoints) do
    tins(endpointUrls, endpoint.endpointUrl)
  end

  return {
    ApplicationUri = self.config.applicationUri,
    ApplicationName = {
      Locale = "en-US",
      Text = self.config.applicationName
    },

    ProductUri = version.ProductUri,
    ApplicationType = const.ApplicationType.Server,
    GatewayServerUri = nil,
    DiscoveryProfileUri = const.ServerProfile.NanoEmbedded2017,
    DiscoveryUrls = endpointUrls
  }
end


function Svc:findServers(req, channel)
  local dbgOn = self.trace.dbgOn

  if dbgOn then traceD("Services:findServers | ") end
  -- Session-less call
  -- if session present then check and touch session
  if req.RequestHeader.AuthenticationToken ~= "i=0" then
    self:checkSession(req, channel)
  end

  return {Servers = {self:getServerDescription()}}
end

function Svc:addEndpointDescriptions(endpointUrl, transportProfileUri, policy, endpoints)
  local certificate = policy.certificate or self.config.certificate
  local der = certificate and crypto.createCert(certificate, self.config.io).der
  local tokenPolicies = {}

  for _,p in ipairs(self.config.userIdentityTokens) do
    tins(tokenPolicies, {PolicyId=p.policyId, SecurityPolicyUri=p.securityPolicyUri, TokenType=p.tokenType, IssuedTokenType=p.issuedTokenType, IssuerEndpointUrl=p.issuerEndpointUrl})
  end

  if string.find(endpointUrl, "http://") or string.find(endpointUrl, "https://") then
    local endpoint = {
      EndpointUrl = endpointUrl,
      ServerCertificate = der,
      SecurityMode = const.MessageSecurityMode.None,
      SecurityPolicyUri = const.SecurityPolicy.None,
      Server = self:getServerDescription(),
      UserIdentityTokens = tokenPolicies,
      TransportProfileUri = transportProfileUri,
      SecurityLevel = 0 -- TODO
    }

    tins(endpoints, endpoint)
  else
    for _,mode in ipairs(policy.securityMode) do
      local endpoint = {
        EndpointUrl = endpointUrl,
        ServerCertificate = der,
        SecurityMode = mode,
        SecurityPolicyUri = policy.securityPolicyUri,
        Server = self:getServerDescription(),
        UserIdentityTokens = tokenPolicies,
        TransportProfileUri = transportProfileUri,
        SecurityLevel = 0 -- TODO
      }

      tins(endpoints, endpoint)
    end
  end
end

function Svc:listEndpoints()
  local endpoints = {}
  for _,endpoint in ipairs(self.config.endpoints) do
    local endpointUrl = endpoint.endpointUrl
    if string.find(endpointUrl, "opc.tcp") == 1 then
      for _,policy in ipairs(self.config.securePolicies) do
        self:addEndpointDescriptions(endpoint.endpointUrl, const.TranportProfileUri.TcpBinary, policy, endpoints)
      end
    elseif string.find(endpointUrl, "opc.wss") == 1 then
      for _,policy in ipairs(self.config.securePolicies) do
        self:addEndpointDescriptions(endpoint.endpointUrl, const.TranportProfileUri.WebSocketBinary, policy, endpoints)
      end
    elseif string.find(endpointUrl, "http://") or string.find(endpointUrl, "https://") then
      local policy = {}
      self:addEndpointDescriptions(endpoint.endpointUrl, const.TranportProfileUri.HttpsBinary, policy, endpoints)
      self:addEndpointDescriptions(endpoint.endpointUrl, const.TranportProfileUri.HttpsJson, policy, endpoints)
    else
      error("Unsupported endpoint uri scheme: ".. endpointUrl)
    end

  end
  return endpoints
end

function Svc:getEndpoints(req, channel)
  local dbgOn = self.trace.dbgOn
  if dbgOn then traceD("Services:getEndpoints | ") end

  -- Session-less call might be called without session
  -- if session present then check and touch session
  if req.RequestHeader.AuthenticationToken ~= "i=0" then
    self:checkSession(req, channel)
  end

  return {Endpoints=self:listEndpoints()}
end


local sessionsNum = math.floor(os.time())
local function getSessionNum()
  sessionsNum = sessionsNum + 1
  return sessionsNum
end

function Svc:createSessionImpl(req, channel)
  assert(channel, "CreateSession call require to pass a channel")

  local errOn = self.trace.errOn
  local infOn = self.trace.infOn
  local dbgOn = self.trace.dbgOn

  if dbgOn then traceD("Services:createSession | ") end

  local session = self.sessions[channel.channelId]
  if session then
    if errOn then traceE(fmt("Services:createSession(ch:%s) | Already has session '%s'.", channel.channelId, session.sessionId)) end
    error(BadTooManySessions)
  end

  local policy = channel:getLocalPolicy()
  local certificateOk, certificateError = pcall(policy.setRemoteCertificate, policy, req.ClientCertificate)
  if not certificateOk then
    if self.emitCertificateAudit then
      self:emitCertificateAudit(req, {}, req.ClientCertificate, "Client application certificate is invalid")
    end
    error(certificateError, 0)
  end
  local sessionTimeoutSecs = math.max(30000, req.RequestedSessionTimeout) / 1000
  local curTime = os.time()
  session = {
    sessionId = "ns=1;i="..getSessionNum(),
    activated = false,
    policy = policy,
    channelId = channel.channelId, -- this is nil for HTTP
    authenticationToken = "ns=1;s="..getSessionNum(),
    nonce = policy:genNonce(32),
    sessionExpirationTime = curTime + sessionTimeoutSecs,
    sessionTimeoutSecs = sessionTimeoutSecs,
    Subscriptions = {},
    SubscriptionCount = 0,
    PublishRequests = {},
    StatusChanges = {},
  }

  local resp = {}
  resp.SessionId = session.sessionId
  resp.AuthenticationToken = session.authenticationToken
  resp.RevisedSessionTimeout = sessionTimeoutSecs * 1000
  resp.ServerNonce = session.nonce
  resp.ServerCertificate = policy:getLocalCert()
  resp.MaxRequestMessageSize = 0
  resp.ServerEndpoints = self:listEndpoints()
  resp.ServerSoftwareCertificates = nil

  if policy.uri ~= const.SecurityPolicy.None then
    resp.ServerSignature = {
      Algorithm = policy.aSignatureUri,
      Signature = policy:asymmetricSign(req.ClientCertificate..req.ClientNonce)
    }
  else
    resp.ServerSignature = {}
  end

  self.sessions[session.authenticationToken] = session
  if session.channelId then
    self.sessions[session.channelId] = session
  end

  self:startSessionCleanup()

  if infOn then traceI(fmt("Services:CreateSession(ch:%s) | Created session '%s'  expiration time '%s'", channel.channelId, session.sessionId, session.sessionExpirationTime)) end

  return resp
end

function Svc:createSession(req, channel)
  local ok, result = pcall(self.createSessionImpl, self, req, channel)
  local session = {}
  local revisedSessionTimeout = 0
  if ok then
    session = self.sessions[result.AuthenticationToken]
    revisedSessionTimeout = result.RevisedSessionTimeout
  end

  if self.emitSessionCreated then
    self:emitSessionCreated(req, session, ok, revisedSessionTimeout, channel)
  end
  if not ok then error(result, 0) end
  return result
end

local function decrypt(policy, data)
  if not policy then
    return data
  end
  local m,err = crypto.decrypt(data, policy.key, policy.params.rsaParams)
  if err then
    traceE(fmt("failed to decrypt token len #%s bytes: %s", #data, err))
    error(BadIdentityTokenInvalid)
  end
  local d = Q.new(#m)
  d:pushBack(m)
  local decoder = BinaryDecoder.new(d)
  local l = decoder:uint32()
  local token = decoder:array(l - 32)
  -- local nonce = decoder:array(32) -- TODO: check nonce

  return token
end


local function checkSignature(policy, signature, ...)
  if not signature or not signature.Signature then
    return
  end

  if signature.Algorithm ~= policy.aSignatureUri then
    return
  end

  if not policy:asymmetricVerify(signature.Signature, ...) then
    return
  end

  return true
end

local function allowAll()
  return true
end

function Svc:activateSessionImpl(req, channel)
  local errOn = self.trace.errOn
  local infOn = self.trace.infOn
  local dbgOn = self.trace.dbgOn

  if dbgOn then traceD(fmt("Services:activateSession |")) end

  local session = self.sessions[req.RequestHeader.AuthenticationToken]
  if not session then
    if infOn then traceI(fmt("Services:activateSession | Session with auth token '%s' not found", req.RequestHeader.AuthenticationToken)) end
    error(BadSessionClosed)
  end
  local sessionId = session.sessionId

  local policy = session.policy
  if policy.secureMode == 2 or policy.secureMode == 3 then
    if not checkSignature(policy, req.ClientSignature, policy.certificate.der, session.nonce) then
      if errOn then traceE(fmt("Services:activateSession(%s) | Invalid client signature", sessionId)) end
      error(BadApplicationSignatureInvalid)
    end
  end

  local authenticate = self.config.authenticate or allowAll
  if dbgOn then traceD(fmt("Services:activateSession(%s) | Validating identity token", sessionId)) end

  local allowed = false
  local clientUserId = ""
  local token = req.UserIdentityToken
  if not tools.extensionObjectValid(token) or type(token.Body) ~= "table" then
    error(BadIdentityTokenInvalid)
  end
  local tokenTypeId = token.TypeId
  local authPolicy
  local encryption
  local tokenPolicy
  for _, p in ipairs(self.config.userIdentityTokens) do
    if p.policyId == token.Body.PolicyId then
      tokenPolicy = p
      break
    end
  end

  if infOn then
    traceI(fmt("Services:activateSession(%s) | Token policy id: '%s', encryption algorithm: '%s'",
      sessionId, token.Body.PolicyId, token.Body.EncryptionAlgorithm))
  end

  if not tokenPolicy then
    if dbgOn then traceD(fmt("Services:activateSession(%s) | Invalid identity token policy", sessionId)) end
    error(BadIdentityTokenRejected)
  end

  if token.Body.EncryptionAlgorithm then
    if infOn then
      traceI(fmt("Services:activateSession(%s) | Decrypting user token with security policy '%s'",
        sessionId, tokenPolicy.securityPolicyUri))
    end
    encryption = securePolicy(self.config)
    authPolicy = encryption(tokenPolicy.securityPolicyUri)
    if authPolicy.aEncryptionAlgorithm ~= token.Body.EncryptionAlgorithm then
      if errOn then traceE(fmt("Services:activateSession(%s) | Cannot find secure policy %s", sessionId, token.Body.EncryptionAlgorithm)) end
      error(BadIdentityTokenRejected)
    end
  end

  if tokenTypeId == "i=319" then
    if infOn then traceI(fmt("Services:activateSession(%s) | Check anonymous token", sessionId)) end
    if tokenPolicy.tokenType ~= const.UserTokenType.Anonymous then
      if errOn then traceE(fmt("Services:activateSession(%s) | Not an anonymous token ", sessionId)) end
      error(BadIdentityTokenRejected)
    end
    allowed = authenticate("anonymous")
    clientUserId = "anonymous"
  elseif tokenTypeId == "i=322" then
    if infOn then traceI(fmt("Services:activateSession(%s) | Check User Name '%s'", sessionId, token.Body.UserName)) end
    local password = decrypt(authPolicy, token.Body.Password)
    allowed = authenticate("username", password, token.Body.UserName)
    clientUserId = token.Body.UserName or ""
  elseif tokenTypeId == "i=325" then
    if infOn then traceI(fmt("Services:activateSession(%s) | Check x509 certificate", sessionId)) end
    if tokenPolicy.securityPolicyUri and tokenPolicy.securityPolicyUri ~= const.SecurityPolicy.None or req.UserTokenSignature.Signature then
      encryption = securePolicy(self.config)
      authPolicy = encryption(tokenPolicy.securityPolicyUri)
      if req.UserTokenSignature.Algorithm ~= authPolicy.aSignatureUri then
        if infOn then traceI(fmt("Services:activateSession(%s) | Unknown encryption algorithm", sessionId)) end
        error(BadUserSignatureInvalid)
      end

      local certificateOk, certificateError = pcall(authPolicy.setRemoteCertificate, authPolicy, token.Body.CertificateData)
      if not certificateOk then
        if self.emitCertificateAudit then
          self:emitCertificateAudit(req, session, token.Body.CertificateData, "User certificate is invalid")
        end
        error(certificateError, 0)
      end
      if not checkSignature(authPolicy, req.UserTokenSignature, authPolicy:getLocalCert(), session.nonce) then
        if infOn then traceI(fmt("Services:activateSession(%s) | Invalid user token signature", sessionId)) end
        error(BadUserSignatureInvalid)
      end
    end
    allowed = authenticate("x509", token.Body.CertificateData)
    clientUserId = "x509"
  elseif tokenTypeId == "i=938" then -- IssuedToken
    local tokenData = decrypt(authPolicy, token.Body.TokenData)
    if tokenPolicy.issuedTokenType == const.IssuedTokenType.Azure then
      if infOn then traceI(fmt("Services:activateSession(%s) | Check Azure token", sessionId)) end
      allowed = authenticate("azure", tokenData, tokenPolicy.issuerEndpointUrl)
    elseif tokenPolicy.issuedTokenType == const.IssuedTokenType.JWT then
      if infOn then traceI(fmt("Services:activateSession(%s) | Check JWT token", sessionId)) end
      allowed = authenticate("jwt", tokenData, tokenPolicy.issuerEndpointUrl)
    elseif tokenPolicy.issuedTokenType == const.IssuedTokenType.OAuth2 then
      if infOn then traceI(fmt("Services:activateSession(%s) | Check OAuth2 token", sessionId)) end
      allowed = authenticate("oauth2", tokenData, tokenPolicy.issuerEndpointUrl)
    elseif tokenPolicy.issuedTokenType == const.IssuedTokenType.OPCUA then
      if infOn then traceI(fmt("Services:activateSession(%s) | Check OPCUA token", sessionId)) end
      allowed = authenticate("opcua", tokenData, tokenPolicy.issuerEndpointUrl)
    else
      if errOn then traceE(fmt("Services:activateSession(%s) | Unknown issued token type '%s'", sessionId, tokenPolicy.issuedTokenType)) end
      error(BadIdentityTokenRejected)
    end
    clientUserId = "issued"
  else
    if errOn then traceE(fmt("Services:activateSession(%s) | Unknown token id '%s'", sessionId, tokenTypeId)) end
    error(BadIdentityTokenRejected)
  end

  assert(type(allowed) == "boolean")

  if not allowed then
    if errOn then traceE(fmt("Services:activateSession(%s) | Access denied", sessionId)) end
    error(BadUserAccessDenied)
  end

  local curTime = os.time()
  session.sessionExpirationTime = curTime + session.sessionTimeoutSecs
  session.nonce = policy:genNonce(32)
  session.activated = true
  session.clientUserId = clientUserId

  local previousChannelId = session.channelId
  if previousChannelId and (not channel or previousChannelId ~= channel.channelId) then
    if self.subscriptions then self.subscriptions:cancelChannel(previousChannelId) end
    self.sessions[previousChannelId] = nil
    session.channelId = nil
  end

  if channel then
    session.channelId = channel.channelId
    self.sessions[session.channelId] = session
  end

  local result = {
    ServerNonce = session.nonce,
    Results = {Good}
  }

  if infOn then traceI(fmt("Services:activateSession(%s) | Access permitted", sessionId)) end

  return result;
end

function Svc:activateSession(req, channel)
  local token = req.RequestHeader.AuthenticationToken
  local session = self.sessions[token] or {}
  local ok, result = pcall(self.activateSessionImpl, self, req, channel)
  local secureChannelId = ""
  if channel then secureChannelId = tostring(channel.channelId) end

  if self.emitSessionActivated then
    self:emitSessionActivated(req, session, ok, secureChannelId)
  end

  if not ok then error(result, 0) end
  return result
end

function Svc:closeSession(req, channel)
  local infOn = self.trace.infOn

  if infOn then traceI("Services:closeSession()") end

  local session = self:getSession(req, channel)
  if req.DeleteSubscriptions ~= false and self.subscriptions then
    self.subscriptions:deleteSession(session)
  end
  if session.channelId ~= nil then
    self.sessions[session.channelId] = nil
  end
  self.sessions[session.authenticationToken] = nil

  if infOn then traceI(fmt("Services:closeSession(%s) | Session closed", session.sessionId)) end
  return {}
end

local function nodeClassMatches(mask, nodeClass)
  if mask == NodeClass.Unspecified then
    return true
  end

  return (mask & nodeClass) ~= 0
end

function Svc:browse(req, channel)
  local errOn = self.trace.errOn
  local infOn = self.trace.infOn
  local dbgOn = self.trace.dbgOn

  if infOn then traceI(fmt("Services:browse()")) end
  local session = self:checkSession(req, channel)
  local sessionId = session.sessionId

  if req.NodesToBrowse[1] == nil then
    if infOn then traceI(fmt("Services:browse(%s) | Nothing to do", sessionId)) end
    error(BadNothingToDo)
  end

  local results = {}
  -- Share subtype expansions within this request; later requests see model edits.
  local subtypeCache = {}
  for _,n in pairs(req.NodesToBrowse) do
    local result = {
      ContinuationPoint = nil,
      References = {}
    }

    if dbgOn then
      traceD(fmt("Services:browse(ch:%s) | NodeID='%s', BrowseDirection=%s, ReferenceID='%s', IncludeSubtypes=%s",
      sessionId, n.NodeId, n.BrowseDirection, n.ReferenceTypeId,n.IncludeSubtypes))
    end

    repeat
      if n.BrowseDirection == nil or n.BrowseDirection < 0 or n.BrowseDirection > 2 then
        if errOn then traceE(fmt("Services:browse(%s) | Invalid browse direction '%s'", sessionId, n.BrowseDirection)) end
        result.StatusCode = BadBrowseDirectionInvalid
        break
      end

      local node = self.nodeset[n.NodeId]
      if node == nil then
        if dbgOn then traceD(fmt("Services:browse(%s) | Unknown node ID '%s'", sessionId, n.NodeId)) end
        result.StatusCode = BadNodeIdUnknown
        break
      end

      -- collect subtypes of reference type
      local refNode = self.nodeset[n.ReferenceTypeId]
      if refNode == nil then
        if errOn then traceE(fmt("Services:browse(%s) | Unknown Reference ID %s", sessionId, n.ReferenceTypeId)) end
        result.StatusCode = BadReferenceTypeIdInvalid
        break
      end

      local refTypes
      if n.IncludeSubtypes == true then
        refTypes = subtypeCache[n.ReferenceTypeId]
        if refTypes == nil then
          refTypes = {}
          if dbgOn then traceD(fmt("Services:browse(%s) | Collecting subtypes of reference", sessionId)) end
          self.nodeset:getSubtypes(refNode, refTypes)
          subtypeCache[n.ReferenceTypeId] = refTypes
        end
      else
        refTypes = {}
        refTypes[n.ReferenceTypeId] = 1
      end

      if dbgOn then traceD(fmt("Services:browse(%s) | node has %d refs", sessionId, #node.Refs)) end

      local isForward = n.BrowseDirection == const.BrowseDirection.Forward
      result.StatusCode = Good
      for _,ref in pairs(node.Refs) do
        repeat
          local refType = ref.type
          if dbgOn then
            traceD(fmt("Services:browse(%s) | TargetNodeId='%s', ReferenceID='%s', isForward='%s'", sessionId, ref.target, refType, ref.isForward))
          end

          if refTypes[refType] == nil or (n.BrowseDirection ~= const.BrowseDirection.Both and ref.isForward ~= isForward) then
            if dbgOn then traceD(fmt("Services:browse(%s) | reference has different direction from %d", sessionId, n.BrowseDirection)) end
            break
          end

          local targetNode = self.nodeset[ref.target]
          if not targetNode then
            if errOn then traceE(fmt("Services:browse(%s) |   Target node '%s' not found", sessionId, ref.target)) end
            error(BadInternalError)
          end

          local displayName = targetNode.Attrs.DisplayName
          local browseName = targetNode.Attrs.BrowseName
          if dbgOn then
            traceD(fmt("Services:browse(%s) |   Target node browseName='%s'", sessionId, browseName.Name))
          end

          local nodeClass = targetNode.Attrs.NodeClass
          if not nodeClassMatches(n.NodeClassMask, nodeClass) then
            break
          end

          local typeDefinition = NodeId.Null

          if nodeClass == NodeClass.Object or nodeClass == NodeClass.Variable then
            for _, r in ipairs(targetNode.Refs) do
              if r.type == HasTypeDefinition then
                typeDefinition = r.target
                break
              end
            end
          end

          local r = {
            NodeId = ref.target,
            ReferenceTypeId = refType,
            IsForward = ref.isForward,
            NodeClass = nodeClass,
            BrowseName = browseName,
            TypeDefinition = typeDefinition,
            DisplayName = displayName
          }

          tins(result.References, r)
          if dbgOn then
            traceD(fmt("Services:browse(%s) |   ReferenceID='%s' ->  BrowseName='%s', TargetNodeID='%s'",
            sessionId, r.ReferenceTypeId, r.BrowseName.Name, r.NodeId))
          end
        until true
      end
    until true

    tins(results, result)
  end
  if infOn then traceI(fmt("Services:browse(%s) | %d results", sessionId, #results)) end
  return {Results=results}
end

function Svc:translateBrowsePath(path, sessionId)
  local dbgOn = self.trace.dbgOn
  if dbgOn then traceD("Services:translateBrowsePath |") end

    -- result for current path
  if path.RelativePath == nil or path.RelativePath.Elements == nil or #path.RelativePath.Elements == 0 then
    if dbgOn then traceD(fmt("Services:translateBrowsePath(%s) | no relative paths to process", sessionId)) end
    error(BadNoMatch)
  end

  local root = self.model:browse(path.StartingNode)
  local node = root:path(path.RelativePath.Elements)

  local targets = {}
  tins(targets, {TargetId=node.Attrs.NodeId, RemainingPathIndex=0xFFFFFFFF})
  return targets
end


function Svc:translateBrowsePaths(req, channel)
  local dbgOn = self.trace.dbgOn
  local infOn = self.trace.infOn

  local session = self:checkSession(req, channel)
  local sessionId = session.sessionId or 0

  if infOn then
    traceD(fmt("Services:translateBrowsePaths(%s)", sessionId))
  end

  if dbgOn then
    traceD(fmt("Services:translateBrowsePaths(%s) | %d paths", sessionId, #req.BrowsePaths))
  end

  if #req.BrowsePaths == 0 then
    if dbgOn then
      traceD(fmt("Services:translateBrowsePaths(%s) | %d nothing to do", sessionId, #req.BrowsePaths))
    end
    error(BadNothingToDo)
  end

  local results = {}

  for _, path in ipairs(req.BrowsePaths) do
    local suc, result = pcall(self.translateBrowsePath, self, path, sessionId)
    if suc == true then
       if dbgOn then traceD(fmt("Services:translateBrowsePaths(%s) | success", sessionId)) end
      tins(results, {StatusCode = s.Good, Targets=result})
    else
      if dbgOn then traceD(fmt("Services:translateBrowsePaths(%s) | error %s", sessionId, result)) end
      tins(results, {StatusCode = result, Targets={}})
    end
  end

  if dbgOn then traceD(fmt("Services:translateBrowsePaths(%s) | done", sessionId)) end
  return {Results=results}
end

function Svc:readValue(r)
  local node = self.nodeset[r.NodeId]
  if node == nil then
    return {StatusCode = BadNodeIdUnknown}
  end
  local range, code = numericRange.parse(r.IndexRange)
  if code ~= Good then
    return {StatusCode = code}
  end
  local val
  if r.AttributeId == AttributeId.Value and
      node.Attrs.NodeClass == const.NodeClass.Variable and node.Attrs.NodeCallback then
    val = node.Attrs.NodeCallback(r.NodeId, nil, range)
    if not tools.dataValueValid(val) then
      val = {StatusCode = BadInternalError}
    end
  else
    val = node:getDataValue(r.AttributeId)
    if range and val.Type ~= nil then
      val, code = numericRange.apply(range, val)
      if not val then
        return {StatusCode = code}
      end
    end
  end
  if val.StatusCode == nil then
    val.StatusCode = Good
  end
  return val
end

function Svc:read(req, channel)
  local dbgOn = self.trace.dbgOn
  local infOn = self.trace.infOn

  if infOn then traceI(fmt("Services:Read()")) end

  local session = self:checkSession(req, channel)
  local sessionId = session.sessionId

  if dbgOn then traceD(fmt("Services:Read(%s) | Reading %s attributes", sessionId, #req.NodesToRead)) end
  if req.NodesToRead == nil or #req.NodesToRead == 0 then
    if infOn then traceI(fmt("Services:Read(%s) | Empty request received", sessionId)) end
    error(BadNothingToDo)
  end

  local results = {}
  for _, r in ipairs(req.NodesToRead) do
    local val
    local node = self.nodeset[r.NodeId]
    if node == nil then
      if dbgOn then traceD(fmt("Services:Read(%s) | Unknown node id %s", sessionId, r.NodeId)) end
      val = {StatusCode = BadNodeIdUnknown}
    else
      if dbgOn then traceD(fmt("Services:Read(%s) | Node id '%s' attribute %d ", sessionId, r.NodeId, r.AttributeId)) end
      val = self:readValue(r)
    end

    if dbgOn and val.StatusCode ~= Good then
      traceD(fmt("Services:Read(%s) | StatusCode %s", sessionId, val.StatusCode))
    end

    tins(results, val)
  end

  return {Results=results}
end

function Svc:writeNode(val)
  local dbgOn = self.trace.dbgOn
  local nodeId = val.NodeId
  local attributeId = val.AttributeId
  local value = val.Value
  if dbgOn then traceD(fmt("Services:Write | searching node '%s'", nodeId)) end
  local n = self.nodeset[nodeId]
  if n == nil then
    if dbgOn then traceD(fmt("Services:Write | node '%s' not found", nodeId)) end
    error(BadNodeIdUnknown)
  end
  local range, code = numericRange.parse(val.IndexRange)
  if code ~= Good then
    error(code)
  end

  local callbackBacked = attributeId == AttributeId.Value and n.Attrs.NodeCallback
  if dbgOn then traceD(fmt("Services:Write | updating attribute '%d' of node '%s' ", attributeId, nodeId)) end
  if callbackBacked then
    if dbgOn then traceD(fmt("Services:Write | writing value node '%s' to custom source", attributeId, nodeId)) end
    n.Attrs.NodeCallback(nodeId, tools.copy(value), tools.copy(range))
  end

  if range then
    local current = n:getDataValue(attributeId)
    if current.Type == nil then
      error(current.StatusCode or s.BadIndexRangeNoData)
    end
    value, code = numericRange.update(range, current, value)
    if not value then
      error(code)
    end
  end

  n.Attrs[attributeId] = value
  return n, Good, callbackBacked, true, range
end

function Svc:write(req, channel)
  local errOn = self.trace.errOn
  local dbgOn = self.trace.dbgOn
  local infOn = self.trace.infOn

  if dbgOn then traceD(fmt("Services:Write")) end

  local session = self:checkSession(req, channel)
  local sessionId = session.sessionId

  if req.NodesToWrite == nil or req.NodesToWrite[1] == nil then
    if errOn then traceE(fmt("Services:Write(%s) | Empty response received", sessionId)) end
    error(BadNothingToDo)
  end

  local results = {}
  local dirtyNodes = {}
  local staged = {}
  for index, val in ipairs(req.NodesToWrite) do
    if infOn then traceI(fmt("Services:Write(%s) | Writing '%s'", sessionId, val.NodeId)) end
    local operation = {
      Index = index,
      NodeId = val.NodeId,
      AttributeId = val.AttributeId,
      IndexRange = val.IndexRange,
      OldValue = tools.variant.null(),
      NewValue = val.Value,
    }
    staged[index] = operation
    local suc, node, code, callbackBacked, dirty, range = pcall(self.writeNode, self, val)
    if suc then
      results[index] = code
      operation.Node = node
      operation.CallbackBacked = callbackBacked
      operation.Range = range
      if dirty then
        dirtyNodes[#dirtyNodes + 1] = node
      end
    else
      results[index] = type(node) == "number" and node or BadInternalError
    end
    if dbgOn then traceD(fmt("Services:Write(%s) | '%s' result '%s'", sessionId, val.NodeId, results[index])) end
  end

  local saved = true
  if #dirtyNodes > 0 then
    local saveError
    saved, saveError = pcall(self.nodeset.saveNodes, self.nodeset, dirtyNodes)
    if not saved then
      saveError = type(saveError) == "number" and saveError or BadInternalError
      for _, operation in ipairs(staged) do
        if operation.Node and not operation.CallbackBacked then
          results[operation.Index] = saveError
        end
      end
    else
      if dbgOn then
        traceD(fmt("Services:Write(%s) | published %d dirty nodes",
          sessionId, #dirtyNodes))
      end
    end
  end

  for _, operation in ipairs(staged) do
    if results[operation.Index] == Good and (saved or operation.CallbackBacked) then
      self:callWriteHook(operation.NodeId, operation.AttributeId, operation.NewValue, operation.Range)
    end
  end

  for _, operation in ipairs(staged) do
    if self.emitWriteAudit then
      self:emitWriteAudit(req, session, operation, results[operation.Index])
    end
  end

  return {Results=results}
end

function Svc:setValueCallback(nodeId, func)
  local dbgOn = self.trace.dbgOn
  if dbgOn then traceD(fmt("Setting source callback for node '%s'", nodeId)) end
  if type(func) ~= 'function' then
    error(BadInvalidArgument)
  end

  local node = self.nodeset[nodeId]
  if nodeId == nil then
    if dbgOn then traceD(fmt("Setting source callback failed: nodeId '%s' unknown", nodeId)) end
    error(BadNodeIdUnknown)
  end
  if node.Attrs[AttributeId.NodeClass] ~= const.NodeClass.Variable then
    if dbgOn then traceD(fmt("Setting source callback failed: nodeId '%s' is not a variable", nodeId)) end
    error(BadNodeClassInvalid)
  end

  node.Attrs.NodeCallback = func
  self.nodeset:saveNodes({node})
  if dbgOn then traceD(fmt("Source callback for nodeId '%s' was set", nodeId)) end
end

function Svc:addWriteHook(nodeId, func)
  if type(func) ~= "function" then
    error(BadInvalidArgument)
  end
  local nodeHooks = self.hooks[nodeId] or {}
  nodeHooks.listeners = nodeHooks.listeners or {}
  self.nextHookId = (self.nextHookId or 0) + 1
  nodeHooks.listeners[self.nextHookId] = func
  self.hooks[nodeId] = nodeHooks
  return self.nextHookId
end

function Svc:removeWriteHook(nodeId, id)
  local hooks = self.hooks[nodeId]
  if not hooks or not hooks.listeners then
    return
  end
  hooks.listeners[id] = nil
  if next(hooks.listeners) == nil then
    self.hooks[nodeId] = nil
  end
end

function Svc:callWriteHook(nodeId, attributeId, value, range)
  local hooks = self.hooks[nodeId]
  if not hooks then
    return
  end

  local dbgOn = self.trace.dbgOn
  local errOn = self.trace.errOn

  if dbgOn then traceD(fmt("Services:Write | calling write hook for node '%s'", nodeId)) end
  -- IMO failing of a hook should not be a fatal error
  local function call(func)
    local ok, err = pcall(func, nodeId, attributeId, tools.copy(value), tools.copy(range))
    if not ok and errOn then traceE(fmt("Services:Write | write hook for node '%s' failed: %s", nodeId, err)) end
  end
  for _, func in pairs(hooks.listeners) do
    call(func)
  end
end

function Svc:getSession(req, channel)
  local dbgOn = self.trace.dbgOn
  local errOn = self.trace.errOn

  -- request header is absent in internal calls
  if req.RequestHeader == nil then
    return {}
  end

  local authenticationToken = req.RequestHeader.AuthenticationToken
  local session = self.sessions[authenticationToken]
  if not session and channel then
    session = self.sessions[channel.channelId]
  end

  if not session then
    if errOn then traceE(fmt("Svc:checkSession() | No session found for token '%s'", authenticationToken)) end
    error(BadSessionClosed)
  end

  local sessionId = session.sessionId
  if dbgOn then traceD(fmt("Svc:checkSession(%s) | Request handle '%s'", sessionId, req.RequestHeader.RequestHandle)) end

  if session.authenticationToken ~= req.RequestHeader.AuthenticationToken then
    if errOn then traceE(fmt("Svc:checkSession(%s) | Wrong '%s' auth token differ. ", sessionId, authenticationToken)) end
    error(BadRequestHeaderInvalid)
  end

  if channel and session.channelId ~= channel.channelId then
    if errOn then traceE(fmt("Svc:checkSession(%s) | channel '%s' lost session. ", session.sessionId, channel.channelId)) end
    error(BadSessionClosed)
  end

  return session
end

function Svc:checkSession(req, channel)
  -- request header is absent in internal calls
  if req.RequestHeader == nil then
    return {}
  end

  local dbgOn = self.trace.dbgOn
  local errOn = self.trace.errOn

  local session = self:getSession(req, channel)
  if not session.activated then
    if errOn then traceE(fmt("Svc:checkSession(%s) | Session inactive. ", session.sessionId)) end
    error(BadSessionNotActivated)
  end

  local time = os.time()
  if time > session.sessionExpirationTime then
    self.sessions[channel.channelId] = nil
    if errOn then traceE(fmt("Svc:checkSession(%s) | Session expired. ", session.sessionId)) end
    error(BadSessionClosed)
  end

  session.sessionExpirationTime = time + session.sessionTimeoutSecs
  if dbgOn then traceD(fmt("Svc:checkSession(%s) | New expiration time '%s'", session.sessionId, session.sessionExpirationTime)) end

  return session
end

function Svc:cleanupSessions()
  local dbgOn = self.trace.dbgOn
  local infOn = self.trace.infOn

  if dbgOn then traceD("Services:cleanupSessions") end
  local cnt = 0
  local time = os.time()
  for channelId, session in pairs(self.sessions) do
    local sessionTimeout = session.sessionExpirationTime - time
    if dbgOn then traceD(fmt("Services:cleanupSessions | session '%s' timeout '%s' secs.", session.sessionId, sessionTimeout)) end
    if sessionTimeout < 0 then
      if self.subscriptions and self.sessions[session.authenticationToken] then
        self.subscriptions:deleteSession(session)
      end
      self.sessions[channelId] = nil
      if infOn then traceI(fmt("Services:cleanupSessions | Deleting expired session '%s' for channel", session.sessionId, session.channelId)) end
    else
      cnt = cnt + 1
    end
  end
  if dbgOn then traceD(fmt("Services:cleanupSessions | Number of alive sessions: %d.", cnt)) end
  if cnt == 0 and self.sessionTimer then
    if dbgOn then traceD(fmt("Services:cleanupSessions | Stopping sessions cleanup timer")) end
    self.sessionTimer:cancel()
    self.sessionTimer = nil
  end
end

function Svc:startSessionCleanup()
  if self.sessionTimer then
    return
  end

  local timer = compat.timer(function()
    self:cleanupSessions()
    return true
  end)
  self.sessionTimer = timer
  timer:set(10000)
end

function Svc:shutdown()
  if self.extShutdown then
    self:extShutdown()
  end

  local timer = self.sessionTimer
  self.sessionTimer = nil
  if timer then
    timer:cancel()
  end
end

local extensionLoaded, extendServices = pcall(require, "opcua.services_ext")
if extensionLoaded then
  extendServices(Svc)
elseif not tostring(extendServices):find("module 'opcua.services_ext' not found:", 1, true) then
  error(extendServices, 0)
end

local function newServices(config, model)
  assert(config ~= nil, "no config")
  assert(model ~= nil, "no model")

  local svc = {
    endpointUrl = config.endpointUrl,
    trace = config.logging.services,
    config = config,
    model = model,
    sessions = {},
    hooks = {},
  }

  setmetatable(svc, Svc)
  return svc
end

return {new=newServices}
