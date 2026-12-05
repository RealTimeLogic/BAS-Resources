local encoder = require("opcua.binary.chunks_encode")
local decoder = require("opcua.binary.chunks_decode")
local securePolicy = require("opcua.binary.crypto.policy")
local Msg = require("opcua.binary.message_id")
local trace = require("opcua.trace")
local const = require("opcua.const")
local StatusCode = require("opcua.status_codes")
local compat = require("opcua.compat")

local fmt = string.format
local traceD = trace.dbg
local traceE = trace.err
local traceI = trace.inf

local Good = StatusCode.Good
local BadSecureChannelClosed = StatusCode.BadSecureChannelClosed
local BadTcpMessageTypeInvalid = StatusCode.BadTcpMessageTypeInvalid
local BadRequestTypeInvalid = StatusCode.BadRequestTypeInvalid
local BadInternalError = StatusCode.BadInternalError
local BadSecureChannelTokenUnknown = StatusCode.BadSecureChannelTokenUnknown
local BadSecurityChecksFailed = StatusCode.BadSecurityChecksFailed
local BadSecurityPolicyRejected = StatusCode.BadSecurityPolicyRejected

local S = {}
S.__index = S

local tokenNum = 1
local function genNextToken()
  tokenNum = tokenNum + 1
  return tokenNum
end

local channelsNum = os.time()

local State = {
  New = 0,    -- just accepted connection.
  Hello = 1,  -- client received acknowledge on hello message.
  Open = 2,   -- client opened secure channel and can send messages.
  Closed = 4, -- client caused error and connection was closed.
}

function S:processData()
  local dbgOn = self.trace.dbgOn
  local errOn = self.trace.errOn

  if self.state == State.New then
    if dbgOn then traceD(fmt("%s Processing HEL", self.logId)) end
    self:processHello()
  elseif self.state == State.Hello then
    self:processOpenSecureChannel()
  elseif self.state == State.Open then
    self:processMessage()
  elseif self.state == State.Closed then
    error(BadSecureChannelClosed)
  else
    if errOn then traceE(fmt("%s Unknown message", self.logId)) end
    error(BadTcpMessageTypeInvalid)
  end

  if dbgOn then traceD(fmt("%s data processed", self.logId)) end
end

function S:processHello()
  local dbgOn = self.trace.dbgOn
  local infOn = self.trace.infOn

  if dbgOn then traceD(fmt("%s decoding hello message", self.logId)) end
  local hello = self.decoder:hello()
  if infOn then traceI(fmt("%s Received Hello: EndpointUrl='%s' SendBufferSize=%d, ReceiveBufferSize=%d", self.logId, hello.EndpointUrl, hello.SendBufferSize, hello.ReceiveBufferSize)) end

  -- Endpoint URLs are used in proxy servers
  if hello.EndpointUrl ~= nil and self.services.hello ~= nil then
    if dbgOn then traceD(fmt("%s Pass HEL to Services", self.logId)) end
    self.services:hello(hello.EndpointUrl)
  end

  local bufSize = math.min(self.config.bufSize, hello.ReceiveBufferSize)
  local messageSize = 1 << 20 -- 1MB
  local maxChunkCount = messageSize // bufSize

  self.decoder:setBufferSize(bufSize)

  local ack = {
    ProtocolVersion = 0,
    ReceiveBufferSize = bufSize,
    SendBufferSize = bufSize,
    MaxMessageSize = messageSize,
    MaxChunkCount = maxChunkCount
  }

  if infOn then
    traceI(fmt("%s Acknowledge: ReceiveBufferSize=%d, SendBufferSize=%d, MaxMessageSize=%d, MaxChunkCount=%d",
        self.logId, ack.ReceiveBufferSize, ack.SendBufferSize, ack.MaxMessageSize, ack.MaxChunkCount))
  end

  self.encoder:acknowledge(ack)
  self.encoder:setChannelId(0)
  self.state = State.Hello
  if infOn then traceI(fmt("%s Connection Acknowledged", self.logId)) end
end


function S:processOpenSecureChannel(msg)
  local dbgOn = self.trace.dbgOn
  local errOn = self.trace.errOn
  local infOn = self.trace.infOn
  if dbgOn then traceD(fmt("%s OpenSecureChannel", self.logId)) end
  if not msg then
    msg = self.decoder:message()
  end

  local req = msg.Body
  local secureHeader = msg.SecureHeader

  local function auditFailure(certificateErrorEventId)
    if self.services.auditOpenSecureChannel then
      self.services:auditOpenSecureChannel(req, self, false, secureHeader.SecurityPolicyUri, secureHeader.SenderCertificate or "", "", certificateErrorEventId)
    end
  end

  if self.state == State.New then
    if errOn then traceE(fmt("%s Failed to open secure channel: Client didn't send hello", self.logId)) end
    self:responseServiceFault(msg, BadRequestTypeInvalid)
    auditFailure()
    return
  elseif self.state == State.Hello then
    if req.RequestType ~= const.SecurityTokenRequestType.Issue then
      if errOn then traceE(fmt("%s Received request type '%s' instead 'issue(0)'", self.logId, req.RequestType)) end
      self:responseServiceFault(msg, BadRequestTypeInvalid)
      auditFailure()
      return
    end
    if infOn then traceI(fmt("%s Issuing new channel token", self.logId)) end
  elseif self.state == State.Open then
    if req.RequestType ~= const.SecurityTokenRequestType.Renew then
      if errOn then traceE(fmt("%s Received request type '%s' instead 'renew(1)'", self.logId, req.RequestType)) end
      self:responseServiceFault(msg, BadRequestTypeInvalid)
      auditFailure()
      return
    end
    if infOn then traceI(fmt("%s Renew channel token", self.logId)) end
  elseif self.state == State.Closed then
    if errOn then traceE(fmt("%s Failed to renew closed channel", self.logId)) end
    self:responseServiceFault(msg, BadSecureChannelClosed)
    auditFailure()
    return
  else
    if errOn then traceE(fmt("Internal errror: Secure channel %d is in invalid state: %d", self.logId, self.state)) end
    auditFailure()
    error(BadInternalError)
  end


  local policyOk, policyError = pcall(function()
    self.encoder:setupPolicy(secureHeader.SecurityPolicyUri, secureHeader.SenderCertificate)
    self.decoder:setupPolicy(secureHeader.SecurityPolicyUri, secureHeader.SenderCertificate)
  end)
  if not policyOk then
    local certificateErrorEventId
    if policyError ~= BadSecurityPolicyRejected and
        secureHeader.SenderCertificate and
        secureHeader.SenderCertificate ~= "" and self.services.emitCertificateAudit then
      certificateErrorEventId = self.services:emitCertificateAudit(req, {}, secureHeader.SenderCertificate, "SecureChannel certificate is invalid")
    end
    auditFailure(certificateErrorEventId)
    error(policyError, 0)
  end
  local serverNonce = self.encoder.policy:genNonce()
  local clientNonce = req.ClientNonce

  local securityOk, securityError = pcall(function()
    self.encoder:setNonces(serverNonce, clientNonce)
    self.encoder:setSecureMode(req.SecurityMode)
    self.decoder:setNonces(clientNonce, serverNonce)
    self.decoder:setSecureMode(req.SecurityMode)
  end)
  if not securityOk then
    auditFailure()
    error(securityError, 0)
  end

  if dbgOn then traceD(fmt("%s Pass open secure channel to services", self.logId)) end
  self.services:openSecureChannel(req, self)

  local responseParams = {
    ChannelId = self.channelId,
    RequestId = msg.RequestId,
    SecurityPolicy = msg.SecureHeader.SecurityPolicyUri,
    Sertificate = self.config.sertificate,
    SertificateThumbprint = self.encoder.policy:getRemoteThumbprint(),
    RequestHandle = req.RequestHeader.RequestHandle,
    RequestCreatedAt = compat.timestamp(),
    ServiceResult = Good,
  }

  local lifeTime = req.RequestedLifetime -- ms
  if lifeTime <= 1000 then
    lifeTime = 1000
  elseif lifeTime > 300000 then
    lifeTime = 300000
  end

  local tokenId = genNextToken()
  local createdAt = compat.timestamp()
  local expiresAt = createdAt + lifeTime / 1000

  self.tokens[tokenId] = {
    createdAt = createdAt,
    expiresAt = expiresAt
  }

  self.encoder:setChannelId(self.channelId)
  self.encoder:setTokenId(tokenId)

  if dbgOn then traceD(fmt("%s Response for OpenSecureChannel", self.logId)) end


  local response = self.encoder:createResponse(Msg.OPEN_SECURE_CHANNEL_RESPONSE, responseParams)
  response.SecurityToken = {
    ChannelId = self.channelId,
    TokenId =   tokenId,
    CreatedAt = createdAt,
    RevisedLifetime = lifeTime,
  }
  response.ServerNonce = serverNonce
  response.ServerProtocolVersion = 0

  self.encoder:message(response)

  self.state = State.Open
  self:cleanupExpredTokens(createdAt)
  if infOn then traceI(fmt("%s Issued secure channel token %s createdAt %s expiresAt %s", self.logId, tokenId, createdAt, expiresAt)) end
end

function S:processCloseSecureChannel(msg)
  local dbgOn = self.trace.dbgOn
  local errOn = self.trace.errOn
  local infOn = self.trace.infOn

  if infOn then traceI(fmt("%s processing CloseSecureChannel", self.logId)) end
  if self.state ~= State.Open then
    if errOn then traceE(fmt("%s Client didn't open channel", self.logId)) end
  else
    if dbgOn then traceD(fmt("%s Pass close secure channel to services", self.logId)) end
    self.services:closeSecureChannel(msg, self)
  end

  self.state = State.Hello
  if infOn then traceI(fmt("%s Secure channel closed", self.logId)) end
  self:responseServiceFault(msg, BadSecureChannelClosed)

  self.encoder:setChannelId(nil)
  self.encoder:setTokenId(nil)
end

function S:processMessage()
  local msg = self.decoder:message()
  if self.state ~= State.Open then
    if self.trace.errOn then traceE(fmt("%s Secure channel is not in opened state.", self.logId)) end
    error(BadTcpMessageTypeInvalid)
  end

  if msg.TypeId == Msg.CLOSE_SECURE_CHANNEL_REQUEST then
    return self:processCloseSecureChannel(msg)
  elseif msg.TypeId == Msg.OPEN_SECURE_CHANNEL_REQUEST then
    return self:processOpenSecureChannel(msg)
  end

  -- Discovery remains available with None when the endpoint requires security.
  local discovery = msg.TypeId == Msg.FIND_SERVERS_REQUEST or msg.TypeId == Msg.GET_ENDPOINTS_REQUEST
  if not discovery and self.nonePolicyEnabled == false and self.decoder.q.policy.uri == const.SecurityPolicy.None then
    error(BadSecurityChecksFailed)
  end

  local ok, err = pcall(self.setToken, self, msg.SecureHeader.TokenId)
  if not ok then
    return self:responseServiceFault(msg, err)
  end
  return self.services:processRequest(self, msg, self)
end

function S.fillResponseParams(_, msg, statusCode)
  return {
    RequestId = msg.RequestId,
    ChannelTokenId = msg.SecureHeader.TokenId,
    ChannelId = msg.ChannelId,
    RequestHandle = msg.Body.RequestHeader.RequestHandle,
    RequestCreatedAt = compat.timestamp(),
    ServiceResult = statusCode or Good
  }
end

function S:responseServiceFault(msg, faultCode)
  if self.trace.E then trace.E(fmt("%s Sending SERVICE_FAULT 0x%x", self.logId, faultCode)) end
  local response = self.encoder:createResponse(Msg.SERVICE_FAULT, self:fillResponseParams(msg, faultCode))
  self.encoder:message(response)
end

function S:setToken(tokenId)
  local errOn = self.trace.errOn
  local time = compat.timestamp()
  self:cleanupExpredTokens(time)

  local token = self.tokens[tokenId]
  if token == nil then
    if errOn then traceE(fmt("%s Unknown token %d", self.logId, tokenId)) end
    error(BadSecureChannelTokenUnknown)
  end

  if time > token.expiresAt then
    if errOn then traceE(fmt("%s Secure token %d expired.", self.logId, tokenId)) end
    error(BadSecurityChecksFailed)
  end

  self.encoder.secureHeader.tokenId = tokenId
  self.logId = fmt("binary | %s:%s", self.channelId, tokenId)
  return Good
end


function S:cleanupExpredTokens(time)
  local dbgOn = self.trace.dbgOn
  local infOn = self.trace.infOn

  if dbgOn then traceD(fmt("%s Cleaning up tokens", self.logId)) end

  for id,token in pairs(self.tokens) do
    if time > token.expiresAt then
      if infOn then traceI(fmt("%s expired token %s ", self.logId, id)) end
      self.tokens[id] = nil
    else
      if dbgOn then traceD(fmt("%s token %s: %f secs ", self.logId, id, token.expiresAt - time)) end
    end
  end

  if dbgOn then traceD(fmt("%s Tokens cleaned up", self.logId)) end
end

function S:getLocalPolicy()
  return self.encoder.policy
end


local function newConnection(config, services, sock, model)
  assert(config)
  assert(services)
  assert(sock)
  assert(config.bufSize >= 8192)
  assert(model)

  local securePolicies = {}
  local nonePolicyEnabled = false
  for _,p in ipairs(config.securePolicies) do
    if p.securityPolicyUri == const.SecurityPolicy.None then
      nonePolicyEnabled = true
    end
    table.insert(securePolicies, p)
  end

  if nonePolicyEnabled == false then
    table.insert(securePolicies,
      {
        securityPolicyUri = const.SecurityPolicy.None,
        securityMode = {const.MessageSecurityMode.None}
      }
    )
  end

  local secureConfig = {
    securePolicies = securePolicies,
    certificate = config.certificate,
    key = config.key,
    io = config.io
  }

  local security = securePolicy(secureConfig)

  local hasChunks = true

  channelsNum = channelsNum + 1
  local c = {
    channelId = channelsNum,
    sock = sock,
    tokens = {},
    services = services,
    decoder = decoder.new(config, security, sock, hasChunks, model),
    encoder = encoder.new(config, security, sock, hasChunks, model),
    state = State.New,
    config = config,
    nonePolicyEnabled = nonePolicyEnabled,
    trace = config.logging.binary,
    logId = fmt("binary | %s:%s", channelsNum, 0)
  }

  setmetatable(c, S)


  return c
end

return {
  new=newConnection,
}
