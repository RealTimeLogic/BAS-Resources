# BAS-Resources

The Barracuda App Server (BAS) combines a web server written in C with a Lua
interpreter. This repository contains the files that [Mako Server](https://realtimelogic.com/ba/doc/en/Mako.html)
and [Xedge](https://realtimelogic.com/ba/doc/en/Xedge.html) use at runtime. They include
Lua startup scripts and libraries, pages that run on the server, and JavaScript
and CSS for the browser.

For example, when you open the Xedge interface, the C web server receives the
request. BAS runs the Lua in [index.lsp](src/xedge/index.lsp), a Lua Server
Page, to produce HTML. The browser then loads [xedge.js](src/xedge/assets/xedge.js)
and [xedge.css](src/xedge/assets/xedge.css) from the same resource package.
Lua can also call functions provided by the C server. Xedge's
[startup script](src/xedge/.config) uses `ba.socket.bind` to find an
available listening port.

## Why package the resources as a ZIP?

A ZIP keeps the files and their directory structure together in one compressed
package. BAS opens it as a read-only file system. Lua can load a module by
path, and the web server can serve a stylesheet from the same archive without
unpacking the files onto disk.

| Where the resources run | What the build packages | How the host uses it |
| --- | --- | --- |
| Mako Server | Shared files from [src/core](src/core) and Mako files from [src/mako](src/mako) | Mako opens `mako.zip` and runs its `.config` startup script. |
| Standalone Xedge | Shared files from `src/core` and Xedge files from [src/xedge](src/xedge) | The firmware build embeds `Xedge.zip` so the device can start Xedge without a separate resource file. |
| Xedge running on Mako | Xedge application files from `src/xedge` | Mako loads this edition of `Xedge.zip` as an application, runs its `.preload` script, and supplies the shared libraries. |

### Optional FastMCP support

**You can develop and run applications on Mako Server and Xedge without AI.**
By default, `mako.zip` and standalone `Xedge.zip` include the four
[FastMCP modules](src/core/.lua/fastmcp) so applications can share one
implementation of the [Model Context Protocol (MCP)](https://realtimelogic.com/ba/doc/en/lua/FastMCP.html).
Including the modules does not start an MCP server or contact an AI service.
Xedge running on Mako uses the copy in `mako.zip`.

Neither host requires FastMCP. If none of your applications use it, you can
[omit the modules from a custom package](build/README.md#fastmcp-modules).
Keep all four for [FuguHub](https://github.com/RealTimeLogic/FuguHub) on Mako
and [LSP-Claw](https://github.com/RealTimeLogic/LSP-Claw) on Mako or Xedge.
Both applications load the modules from the host at startup, even when no
AI client is connected.

### OAuth 2.0 and OpenID Connect

Start with the [OAuth 2.0 and OpenID Connect tutorial](https://realtimelogic.com/ba/doc/en/OAuth2.html)
or look up the [Lua API](https://realtimelogic.com/ba/doc/en/lua/oauth2.html).
Use [`require"oauth2"`](src/core/.lua/oauth2.lua) to call another API or to
[protect your own HTTP API](https://realtimelogic.com/ba/doc/en/lua/oauth2.html#resource-server).
For incoming requests, `oauth2.createResourceServer` checks the signed access
token, audience and required scopes. Use the same callback to
[protect a FastMCP endpoint](https://realtimelogic.com/ba/doc/en/lua/FastMCP.html#oauth).

For outgoing API calls, use `oauth2.create`.
The client [renews grants on demand](https://realtimelogic.com/ba/doc/en/lua/oauth2.html#grants) and can resume
an unattended grant from a protected store supplied by the application.
For user sign-in, use [`require"oauth2/oidc"`](src/core/.lua/oauth2/oidc.lua)
or the [Microsoft Entra adapter](src/core/.lua/oauth2/entra.lua). The host
decides which verified identities may use its resources.

For [SMTP XOAUTH2](https://realtimelogic.com/ba/doc/en/lua/oauth2.html#smtp), pass
the sender's grant through a token supplier to `socket.mail` or `socket.smtp`.
The SMTP client checks TLS and server capabilities before calling the supplier.

Build hosted Xedge and `mako.zip` from the same checkout. Mako must supply
all three modules. Use `appreq` for an application's private modules.
Xedge keeps its [administrator and provider settings](doc/Xedge-REST-API.md#openid)
in the host and loads the shared clients only when needed.

## How standalone Xedge gets its files

1. The resource build combines the shared and Xedge files in `Xedge.zip`.
   For example, [src/xedge/.lua/xedge.lua](src/xedge/.lua/xedge.lua) becomes
   `.lua/xedge.lua` inside the ZIP.
2. The build runs `bin2c` to generate `XedgeZip.c`. This C file contains
   the bytes of the ZIP in a constant array and a function called
   `getLspZipReader()` that gives BAS access to them.
3. The native build compiles `XedgeZip.c` and links it into the firmware. At
   startup, BAS opens the embedded archive and runs [`.config`](src/xedge/.config).
   That script loads `.lua/xedge.lua` from the archive. The Lua interpreter
   executes the packaged Lua code on the device.

The [build scripts](build/README.md#choose-a-package) create the standard
packages and are optional. For a standalone device with limited flash, you can
assemble a smaller ZIP containing only the resources it needs. For example,
a device that runs without the Xedge editor can omit the editor's web files.
Rebuild the firmware with the `XedgeZip.c` generated from your custom ZIP.
See [Build a smaller standalone Xedge ZIP](build/README.md#build-a-smaller-standalone-xedge-zip).

## Files

The directories under [src](src) group files by the host or feature that
uses them. Start with the part you want to change.

| Directory | What to look for |
| --- | --- |
| [src/core](src/core) | Lua libraries shared by Mako and standalone Xedge live in [.lua](src/core/.lua). The [Web File Manager](doc/wfm-ui.md) and [TraceLogger](https://realtimelogic.com/ba/doc/en/lua/auxlua.html#tracelogger) also have browser files here. |
| [src/mako](src/mako) | [`.config`](src/mako/.config) starts Mako, [`.openports`](src/mako/.openports) opens its listeners, and [noapp.shtml](src/mako/noapp.shtml) is the page shown when no applications are loaded. |
| [src/xedge](src/xedge) | [`.lua/xedge.lua`](src/xedge/.lua/xedge.lua) implements the server side of Xedge. Edit [index.lsp](src/xedge/index.lsp) and [assets](src/xedge/assets) for the browser interface. The [Xedge README](src/xedge/README.md) covers security settings for both editions. |
| [src/opcua](src/opcua) | Lua modules for the [OPC UA client and server](https://realtimelogic.com/ba/opcua/index.html). |
| [src/sparkplug](src/sparkplug) | The [MQTT Sparkplug library](https://github.com/RealTimeLogic/LSP-Examples/tree/master/Sparkplug), including `SparkplugB.lua` and its Protocol Buffers definition. |

### Shared libraries and browser files

| Feature | Files under `src/core/` |
| --- | --- |
| [HTTP client](https://realtimelogic.com/ba/doc/en/lua/auxlua.html#http) and [managed HTTP client](https://realtimelogic.com/ba/doc/en/lua/auxlua.html#managed) | `.lua/http.lua`, `.lua/httpm.lua` |
| [FastMCP (Model Context Protocol)](https://realtimelogic.com/ba/doc/en/lua/FastMCP.html) | [`.lua/fastmcp/`](src/core/.lua/fastmcp) for tools, resources, prompts, and Streamable HTTP |
| [MQTT 5](https://realtimelogic.com/ba/doc/en/lua/MQTT.html) and [MQTT 3.1.1](https://realtimelogic.com/ba/doc/en/lua/MQTT3.html) clients | `.lua/mqttc.lua`, `.lua/mqtt3c.lua` |
| [Modbus client](https://realtimelogic.com/ba/doc/en/lua/Modbus.html) and [SMQ messaging](https://realtimelogic.com/ba/doc/en/SMQ.html) | `.lua/modbus/client.lua`, `.lua/smq/` (including the broker), `smq.js` (browser client) |
| [JSON stream parser](https://realtimelogic.com/ba/doc/en/lua/lua.html#JSONS) and [JSON Web Tokens](https://realtimelogic.com/ba/doc/en/lua/auxlua.html#ba_crypto_JWT) | `.lua/JSONS.lua`, `.lua/jwt.lua` |
| [SOAP](https://realtimelogic.com/ba/doc/en/lua/soap.html), [XML parsing](https://realtimelogic.com/ba/doc/en/lua/xparser.html), and [XML-RPC](https://realtimelogic.com/ba/doc/en/lua/xml-rpc.html) | `.lua/soap.lua`, `.lua/basoap.lua`, `.lua/xml2table.lua`, `.lua/xmlrpc.lua` |
| [Web File Server](https://realtimelogic.com/ba/doc/en/lua/lua.html#ba_create_wfs) and its browser interface | `.lua/wfs.lua` (server), `wfm/` (browser) |
| [Form authentication](https://realtimelogic.com/ba/doc/en/lua/lua.html#sha1_login) | `sha1.js` and `spark-md5.min.js` are optional browser helpers. |
| Socket and file helpers | `.lua/socket.lua`, `.lua/rwfile.lua` |
| [TLS client](https://realtimelogic.com/ba/doc/en/lua/auxlua.html#ba_sharkclient) trust store for file-based hosts | `.certificate/cacert.shark`, generated by [mkCaCert.sh](#mkcacertsh) |

## Documents

The [documentation directory](doc/) contains guides for individual features.

### TPM and default TLS identity

Mako and standalone Xedge use [softTPM](https://realtimelogic.com/ba/doc/en/SoftTPM.html)
by default. Custom builds can use protected persistent keys through
[PSA Crypto](https://realtimelogic.com/ba/doc/en/C/reference/html/PSAIntegration.html) while retaining the
[Lua TPM API](https://realtimelogic.com/ba/doc/en/lua/auxlua.html#TPM).
See [build-time resource selection](build/README.md#psa-resources).
Trusted PSA initialization sets `ba.psa=true` before validating the roots.
Startup stops if the roots are missing or incompatible.

Both hosts generate their default self-signed certificate using a named TPM
key. There are no bundled Mako/Xedge default private keys or leaf certificates.
Both hosts also support configured certificates and ACME. Clients must explicitly
trust a self-signed identity. The shared core `.certificate/cacert.shark` remains
the outbound TLS trust store for file-based hosts such as Mako. Standalone
Xedge omits this file and requires BAS and Xedge to be compiled with
`BA_ENABLE_EMBEDDED_CA=1`, using `inc/cacert.h`. Xedge-on-Mako uses Mako's trust
configuration. These trust roots are separate from the default server identity.

Standalone Xedge deliberately encrypts `xcfg.bin` with a global configuration
key so devices in the same OEM trust domain can share configuration. PSA uses
`SHA256(ba.tpm.globalkey("xedge.config",64))`. The OEM must provision the same
global root value and match derivation settings on those devices. Choosing two
independent device-specific roots keeps the same Lua code but makes the file
device-specific. Xedge hosted in Mako uses its device-bound
`uniquekey` policy. See [provisioning and migration](https://realtimelogic.com/ba/doc/en/C/reference/html/PSAIntegration.html#psa-xedge-config).
Copying configuration never substitutes for retaining the PSA signing keys.

### Xedge REST API

[Xedge REST API](doc/Xedge-REST-API.md)

### ACME client

The shared Mako Server and Xedge Automatic Certificate Management Environment
(ACME) client is under `src/core/.lua/acme/`, with host adapters in `src/mako/`
and `src/xedge/`.

- [ACME client public API](https://realtimelogic.com/ba/doc/en/lua/acme.html)
- [ACME client architecture](doc/acme-client-architecture.md)

## mkCaCert.sh

To refresh Mako's file-based trust store from curl's CA bundle, run
[mkCaCert.sh](tools/mkCaCert.sh) on Linux from the repository root.

```sh
cd tools
sh mkCaCert.sh
```

The script writes `src/core/.certificate/cacert.shark`. Rebuild `mako.zip`
to include it. For standalone Xedge, follow the
[embedded CA instructions](build/README.md#standalone-xedge-ca-certificates).
