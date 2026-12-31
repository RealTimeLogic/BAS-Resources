local CERTIFICATE_GENERATION_ATTEMPTS = 3

local function tryGenCertificate(isClient, hostname, applicationName, applicationUri)
  local aes128_rsa_oaepConfig = {
    key="rsa",
    bits=2048
  }

  local aes128_rsa_oaepKey, err = ba.create.key(aes128_rsa_oaepConfig)
  if not aes128_rsa_oaepKey then
    return nil, nil, "private key generation failed: "..tostring(err)
  end
  local aes128_rsa_oaepDn = {
    commonname = applicationName,
    organization = "RealTimeLogic",
  }
  local alternativeNames = "URI:"..applicationUri
  if not isClient then alternativeNames = hostname..";"..alternativeNames end
  local certtype = {isClient and "SSL_CLIENT" or "SSL_SERVER"}
  local keyusage = {
    "DIGITAL_SIGNATURE",
    "NON_REPUDIATION",
    "KEY_ENCIPHERMENT",
    "DATA_ENCIPHERMENT",
    "KEY_CERT_SIGN"
  }

  local hashid = "sha256"
  local aes128_rsa_oaepCsr
  aes128_rsa_oaepCsr, err = ba.create.csr(aes128_rsa_oaepKey, aes128_rsa_oaepDn, alternativeNames, certtype, keyusage, hashid)
  if not aes128_rsa_oaepCsr then
    return nil, nil, "certificate signing request generation failed: "..tostring(err)
  end

  local now = assert(ba.datetime("NOW", 0))
  local validFrom = (now - {days = 1}):date()
  -- Use a fixed duration; TimeSpan does not support calendar years.
  local validTo = (now + {days = 10 * 365}):date()

  -- Generate a positive 48-bit serial independently of the private key.
  local serial
  repeat
    local randomBytes = ba.rndbs(6)
    serial = 0
    for i = 1, 6 do
      serial = serial * 256 + randomBytes:byte(i)
    end
  until serial > 0

  local policy = {
    profile = isClient and "opcuaClient" or "opcuaServer",
    selfSigned = true,
    approveSANs = function(names)
      if #names ~= (isClient and 1 or 2) then return false end
      local dns, uri = false, false
      for _, name in ipairs(names) do
        if not dns and hostname and name.type == "DNS" and name.value == hostname then
          dns = true
        elseif not uri and name.type == "URI" and name.value == applicationUri then
          uri = true
        else
          return false
        end
      end
      return (isClient or dns) and uri
    end,
  }

  -- Omit the issuer and sign with the application's own key.
  local aes128_rsa_oaepCert
  aes128_rsa_oaepCert, err = ba.create.certificate(
    aes128_rsa_oaepCsr, aes128_rsa_oaepKey, validFrom, validTo, serial, policy)
  if not aes128_rsa_oaepCert then
    return nil, nil, "certificate generation failed: "..tostring(err)
  end
  return aes128_rsa_oaepCert, aes128_rsa_oaepKey
end

local function genCertificate(isClient, hostname, applicationName, applicationUri)
  if not isClient and
      (type(hostname) ~= "string" or hostname == "" or hostname:find("[;%c]")) then
    error("invalid certificate hostname")
  end
  if type(applicationName) ~= "string" or applicationName == "" or applicationName:find("%c") then
    error("invalid certificate application name")
  end
  if type(applicationUri) ~= "string" or
      not applicationUri:match("^[%a][%w+.-]*:%S+$") or applicationUri:find("[;%s%c]") then
    error("invalid certificate application URI")
  end

  local cert, key, err
  -- Mako can intermittently fail certificate creation, so retry with fresh keys and CSRs.
  for _ = 1, CERTIFICATE_GENERATION_ATTEMPTS do
    cert, key, err = tryGenCertificate(isClient, hostname, applicationName, applicationUri)
    if cert then
      return cert, key
    end
  end
  error("failed to generate certificate after "..CERTIFICATE_GENERATION_ATTEMPTS.." attempts: "..err)
end

local function genClientCertificate(applicationName, applicationUri)
  return genCertificate(true, nil, applicationName, applicationUri)
end

local function genServerCertificate(hostname, applicationName, applicationUri)
  return genCertificate(false, hostname, applicationName, applicationUri)
end

return {
  genClientCertificate = genClientCertificate,
  genServerCertificate = genServerCertificate,
}
