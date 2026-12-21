# ACME token generator design

When a device asks SharkTrust for a name such as `controller-17`,
the portal checks a proof that the device belongs to your zone.
The generated `tokengen` module creates that proof without giving
Lua the zone secret.

For automatic certificates, start with
[Mako Server's built-in SharkTrust identity](https://realtimelogic.com/ba/doc/en/Mako.html#opacme-embedded)
or [Xedge certificate settings](https://realtimelogic.com/ba/doc/en/Xedge.html#cert).
For your own host, start with the [Automatic Certificate Management Environment (ACME) examples](https://realtimelogic.com/ba/doc/en/lua/acme.html#examples).
The details below explain how the token generator works with the client.

## Lua interface

The [Lua client](../src/core/.lua/acme/dns.lua) tries the embedded
`etokengen` module first, then the loadable `tokengen` module. Both
provide the same two functions.

| Call | What Lua receives | What the client sends |
| --- | --- | --- |
| `info()` | The portal host name without `https://` and the 32-byte zone key | The zone key as 64 lowercase hexadecimal characters in `X-SharkTrust-Zone-Key` for availability checks and registration. |
| `proof(message)` | A 32-byte binary message authentication code (HMAC-SHA-256) | The proof as 43 unpadded base64url characters in `X-SharkTrust-Proof`. |

See [how the client selects an identity](https://realtimelogic.com/ba/doc/en/lua/acme.html#dns_identity).
The generated C code disguises the secret, but the compiled program
still contains the data needed to recover it. Protect the firmware
and control who can access it.

## Proof key derivation

If you supply your own `proof` function, follow the
[host proof callback example](https://realtimelogic.com/ba/doc/en/lua/acme.html#sharktrust_proof).
It shows how to derive the key and which values to pass as text or binary.
Return the raw 32 bytes synchronously. The client handles the encoding.

## Request construction and encoding

The [SharkTrust client](https://realtimelogic.com/ba/doc/en/lua/acme.html#sharktrust)
builds the message for you. The portal checks the exact bytes it receives,
so even a change in spacing can invalidate the proof. Keep the request
body unchanged and preserve every zero byte.

Join the fields in each row with one zero byte between them. Use
lowercase hexadecimal text for the zone key and device credential.

| Request | Fields in order |
| --- | --- |
| Check a name | `SHARKTRUST-AVAILABLE`, zone key, request body |
| Register | `SHARKTRUST-REGISTER`, zone key, request body |
| Send a command after registration | `SHARKTRUST-DEVICE`, device credential, request body |
| Open a reverse connection | `SHARKTRUST-DEVICE`, device credential, empty final field (keep the trailing zero byte) |

After [registration](https://realtimelogic.com/ba/doc/en/lua/acme.html#sharktrust_enroll),
the device sends `Authorization: Bearer <credentialHex>` in place of
the zone-key header. It still sends a proof with every request.
Use HTTPS and keep these headers out of logs.

<details>
<summary>See how Lua prepares a name availability request</summary>

```lua
local tg = require "tokengen" -- Use "etokengen" for the embedded module.
local portal, zoneKeyBytes = tg.info()
local zoneKeyHex = zoneKeyBytes:gsub(".", function(byte)
   return string.format("%02x", byte:byte())
end)
local body = ba.json.encode{command="IsAvailable", name="controller-17"}
local message = "SHARKTRUST-AVAILABLE\0" .. zoneKeyHex .. "\0" .. body
local proofBytes = tg.proof(message)
local headers = {
   ["Content-Type"] = "application/json",
   ["X-SharkTrust-Zone-Key"] = zoneKeyHex,
   ["X-SharkTrust-Proof"] = ba.b64urlencode(proofBytes)
}
-- Send body unchanged to https://<portal>/sharktrust.lsp using trusted HTTPS.
-- Do not re-encode the JSON after calculating its proof or log these headers.
```

</details>

## Local registration identity

The client uses `zoneIdentity` to check that a saved registration belongs
to the selected zone. It combines the zone key text with the binary proof
of `"SHARKTRUST-IDENTITY\0" .. zoneKeyHex`, hashes the result with SHA-256
and encodes it as base64url. This value stays on the device.
See [how registration data is stored](https://realtimelogic.com/ba/doc/en/lua/acme.html#dns-store).
