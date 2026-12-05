local tools = require("opcua.tools")
local const = require("opcua.const")
local appCert = require("opcua.app_cert")

local function writeFile(io, filePath, content)
  local file, err = io:open(filePath, "w+")
  if not file then return err or "cannot open "..filePath end
  local result
  result, err = file:write(content)
  if result then result, err = file:flush() end
  local closed, closeErr = file:close()
  if not result then return err or "cannot write "..filePath end
  if not closed then return closeErr or "cannot close "..filePath end
end

local serverScriptPattern = [[
local ua = require('opcua.api')
local config = dofile('%s')
local server = ua.newServer(config)
server:initialize()
server:run()
]]

local function initialize(config, isClient, hostname, applicationName, applicationUri, outputDirectory)
   local io,err = ba.openio("disk")
   if err then error(err) end

   if not outputDirectory then
     outputDirectory = os.getenv("PWD")
   end

   print(string.format("initializing server in the directory '%s'", outputDirectory))

   local mainPath = outputDirectory.."/main.lua"
   local configPath = outputDirectory.."/config.lua"
   local aes128_rsa_oaepCrtPath = outputDirectory.."/aes128_rsa_oaep.pem"
   local aes128_rsa_oaepKeyPath = outputDirectory.."/aes128_rsa_oaep.key"

   -- Generate before writing example files so signing failure preserves them.
   local aes128_rsa_oaepCert
   local aes128_rsa_oaepKey
   if isClient then
     aes128_rsa_oaepCert, aes128_rsa_oaepKey =
       appCert.genClientCertificate(applicationName, applicationUri)
   else
     aes128_rsa_oaepCert, aes128_rsa_oaepKey =
       appCert.genServerCertificate(hostname, applicationName, applicationUri)
   end

   config.applicationName = applicationName
   config.applicationUri = applicationUri
   config.securePolicies ={
     { -- #1: Aes128_Sha256_RsaOaep
        securityPolicyUri = const.SecurityPolicy.Aes128_Sha256_RsaOaep,
        securityMode = const.MessageSecurityMode.SignAndEncrypt,
        certificate = aes128_rsa_oaepCrtPath,
        key = aes128_rsa_oaepKeyPath,
     }
   }

   config.logging = {
    socket = {
      dbgOn = false,  -- debug logs of socket
      infOn = true,  -- information logs about sockets
      errOn = true,  -- Errors on sockets
    },
    binary = {
      dbgOn = false,  -- Debugging traces about binary protocol. Print encoded message hex data.
      infOn = true,  -- Information traces about binary protocol
      errOn = true,  -- Errors in binary protocol
    },
    services = {
      dbgOn = false,  -- Debugging traces about UA services work
      infOn = true,  -- Informations traces
      errOn = true,  -- Errors
    }
  }

  print(string.format("saving configuration file '%s'", configPath))

  local resultConfig = "return "
  local function appendConfig(str)
    resultConfig = resultConfig..str
  end
  tools.printTable(nil, config, appendConfig)
  if err then error(err) end
  err = writeFile(io, configPath, resultConfig)
  if err then error(err) end

  print("saving private key", aes128_rsa_oaepKeyPath)
  err = writeFile(io, aes128_rsa_oaepKeyPath, aes128_rsa_oaepKey)
  if err then error(err) end

  print("saving certificate", aes128_rsa_oaepCrtPath)
  err = writeFile(io, aes128_rsa_oaepCrtPath, aes128_rsa_oaepCert)
  if err then error(err) end

  print(string.format("saving main script '%s'", mainPath))
  local serverScript = string.format(serverScriptPattern, configPath)
  if err then error(err) end
  err = writeFile(io, mainPath, serverScript)
  if err then error(err) end
end

local function initializeServer(hostname, applicationName, applicationUri, outputDirectory)
  local config = {
    listenPort = 4841,
    listenAddress=hostname,
    endpointUrl = "opc.tcp://"..hostname..":4841"
  }

  initialize(config, false, hostname, applicationName, applicationUri, outputDirectory)
end

local function initializeClient(hostname, applicationName, applicationUri, outputDirectory)
  local config = {}
  initialize(config, true, hostname, applicationName, applicationUri, outputDirectory)
end


return {
  initializeServer = initializeServer,
  initializeClient = initializeClient,
}
