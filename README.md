# BAS-Resources

Use the Lua libraries, startup scripts and web pages in this repository
to build [Mako Server](https://realtimelogic.com/ba/doc/en/Mako.html#quickmap),
[Xedge](https://realtimelogic.com/ba/doc/en/Xedge.html#intro) or your own
Barracuda App Server (BAS) package.

> [!TIP]
> **[Open the build guide for Windows and Linux →](build/README.md)**
>
> The [package table](build/README.md#choose-a-package) lists build commands
> for Mako Server, standalone Xedge and Xedge on Mako. It also helps you
> choose which files to include in a **custom BAS** or **custom Xedge** build.

In a [custom Xedge release build](https://realtimelogic.com/ba/examples/xedge/readme.html#custom-resources),
you choose just the components and libraries your product needs. For
example, keep the application manager and leave out the editor to save flash.

- **Start on your computer.** [Mako Server Developer Edition](https://realtimelogic.com/ba/doc/en/Mako.html#makozip_developer)
  includes Xedge, so you can write Lua in your browser before you have a board.
- **Work on a device.** [Create an Xedge app](https://realtimelogic.com/ba/doc/en/Xedge.html#creating)
  and update it without rebuilding the firmware each time.
- **Customize your package.** [Find the files](#files) for each feature you want to keep.

## Why package the resources as a ZIP?

A single ZIP keeps your pages and Lua libraries together. BAS reads files
as needed, so the whole package doesn't have to fit in random access
memory (RAM). Try the light switch in
[How BAS Runs Lua](https://realtimelogic.com/ba/doc/en/HowLuaRuns.html#boot)
to see what runs at startup and what runs each time you open a page.

| Build | Where the resources come from | Startup script |
| --- | --- | --- |
| [Custom BAS build](https://realtimelogic.com/ba/doc/en/GettingStarted.html#EnablingLua) | Combine [shared libraries](src/core/.lua) with your own application files. Your pages can [call your C driver from Lua](https://realtimelogic.com/ba/doc/en/GettingStarted.html#UsingLSP). | Your host selects the script. The default is `.config`. |
| [Mako Server](https://realtimelogic.com/ba/doc/en/Mako.html#mako_zip) | [src/core](src/core) and [src/mako](src/mako) go into `mako.zip`. | [`.config`](src/mako/.config) |
| [Standalone Xedge](https://realtimelogic.com/ba/examples/xedge/readme.html#compiling) | [src/xedge](src/xedge) and `src/core` go into the firmware's `Xedge.zip`. | [`.config`](src/xedge/.config) |
| [Custom Xedge release build](build/README.md#build-a-smaller-standalone-xedge-zip) | Start with the standalone ZIP and keep only the files your Xedge services and apps need. | [`.config`](src/xedge/.config) |
| [Xedge on Mako](https://realtimelogic.com/ba/doc/en/Mako.html#ide) | `Xedge.zip` contains the app from `src/xedge`. Mako supplies the shared libraries. | [`.preload`](src/xedge/.preload) |

## How standalone Xedge gets its files

The builder converts `Xedge.zip` to `XedgeZip.c`. Compile it into your
firmware and BAS can read the ZIP directly from flash, even on a board
without a file system.
See [how to include your own apps](https://realtimelogic.com/ba/examples/xedge/readme.html#multipart).

### Choose how to package Lua

Keep the original source for debugging. For release builds,
[compare ZIP size and startup time](https://realtimelogic.com/ba/doc/en/HowLuaRuns.html#measure).

Precompiling Lua on the development computer
[cut Lua startup time by 71%](https://realtimelogic.com/ba/doc/en/HowLuaRuns.html#execution)
in our Xedge benchmark. We used a 240 MHz ESP32-S3 with 8 MB of external
pseudo-static RAM (PSRAM). PSRAM gives applications more room, though
uncached reads take longer than with internal RAM. [See the measurements](https://realtimelogic.com/ba/doc/en/HowLuaRuns.html#results)
or [choose your build settings](build/README.md#choose-how-to-package-lua).

### Save flash space with a smaller ZIP

Once you've selected the files for your release, you can
[compress the ZIP](build/README.md#standalone-xedge-compression).
Standalone Xedge also shortens local names in Lua source by default.

## Files

| What you want to change | Where to look |
| --- | --- |
| Mako startup and network ports | [`.config`](src/mako/.config) and [`.openports`](src/mako/.openports). See [Mako configuration](https://realtimelogic.com/ba/doc/en/Mako.html#cfgfile). |
| Xedge apps and the browser editor | [`xedge.lua`](src/xedge/.lua/xedge.lua), [`index.lsp`](src/xedge/index.lsp) and [assets](src/xedge/assets). The [Xedge README](src/xedge/README.md) shows how to register an existing folder. |
| Browser tools | [TraceLogger](https://realtimelogic.com/ba/doc/en/lua/debugging.html#tracelogger) lives in [src/core/tracelogger](src/core/tracelogger). The [sign-in form](https://realtimelogic.com/ba/doc/en/lua/lua.html#sha1_login) uses [sha1.js](src/core/sha1.js) and [spark-md5.min.js](src/core/spark-md5.min.js). |
| Industrial communications | [src/opcua](src/opcua) for [OPC Unified Architecture](https://realtimelogic.com/ba/opcua/index.html#where-to-start) and [src/sparkplug](src/sparkplug) for [Sparkplug B over MQTT](https://realtimelogic.com/ba/doc/en/lua/Sparkplug.html#how-it-works). |

### Shared libraries and browser files

Use this table to find the [Lua libraries](src/core/.lua) for your build.

| Task and example | Lua files in `src/core/.lua/` |
| --- | --- |
| Call a web service with the [HTTP client](https://realtimelogic.com/ba/doc/en/lua/http-client.html#http) or [managed client](https://realtimelogic.com/ba/doc/en/lua/http-client.html#managed) | `http.lua`, `httpm.lua` |
| Publish and subscribe with [MQTT 5](https://realtimelogic.com/ba/doc/en/lua/MQTT.html#create) or [MQTT 3.1.1](https://realtimelogic.com/ba/doc/en/lua/MQTT3.html#connect) | `mqttc.lua` loads `mqtt5c.lua` or `mqtt3c.lua` |
| [Read a Modbus register](https://realtimelogic.com/ba/doc/en/lua/Modbus.html#rholding) or [connect over TLS](https://realtimelogic.com/ba/doc/en/lua/Modbus.html#tls) | `modbus/client.lua` |
| Send live browser updates with [Simple Message Queue (SMQ)](https://realtimelogic.com/ba/doc/en/SMQ.html#example7) | `smq/` and the [browser client](src/core/smq.js) |
| [Read JavaScript Object Notation (JSON) data as it arrives](https://realtimelogic.com/ba/doc/en/lua/json.html#JSONS) or [verify a JSON Web Token](https://realtimelogic.com/ba/doc/en/lua/crypto.html#jwt_verify) | `JSONS.lua`, `jwt.lua` |
| [Use SOAP](https://realtimelogic.com/ba/doc/en/lua/soap.html#examples), [parse XML](https://realtimelogic.com/ba/doc/en/lua/xparser.html#sample) or [call an XML-RPC service](https://realtimelogic.com/ba/doc/en/lua/xml-rpc.html#math-service) | `soap.lua`, `basoap.lua`, `xml2table.lua`, `xmlrpc.lua` |
| [Share files](https://realtimelogic.com/ba/doc/en/lua/wfs.html#standalone-example) or customize the [Web File Manager](https://realtimelogic.com/ba/doc/en/lua/wfs.html#place-a-plugin-command) | `wfs.lua` and the [browser interface](src/core/wfm) |
| Work with [sockets](https://realtimelogic.com/ba/doc/en/lua/sockets.html#socket) and [files](https://realtimelogic.com/ba/doc/en/lua/io-providers.html#rwfile) | `socket.lua`, `rwfile.lua` |

### Optional FastMCP support

[LSP-Claw](https://realtimelogic.com/ba/doc/en/Xedge.html#lspclaw) lets an
AI assistant edit and run Lua in a lab you select on your device or
[on Mako](https://realtimelogic.com/ba/doc/en/Mako.html#lspclaw).
It uses the Model Context Protocol (MCP) to read just the files it
needs, which helps keep token use low. See [how FastMCP works](https://realtimelogic.com/ba/doc/en/lua/FastMCP.html#start)
and [which modules to include](build/README.md#fastmcp-modules).

### OAuth 2.0 and OpenID Connect

A freezer controller uses OAuth 2.0 to get permission to email an alert.
The technician uses OpenID Connect to sign in and adjust the alarm.
[Follow the freezer example](https://realtimelogic.com/ba/doc/en/OAuth2.html#intro)
or learn how to [protect a web service or FastMCP tool](https://realtimelogic.com/ba/doc/en/OAuth2.html#protect-api).
For custom packages, keep [`oauth2.lua`](src/core/.lua/oauth2.lua)
and [`socket.lua`](src/core/.lua/socket.lua) with their
[`oauth2/`](src/core/.lua/oauth2) and [`socket/`](src/core/.lua/socket)
folders.

## Documents

### TPM and default TLS identity

Mako and standalone Xedge use [selfsigned.lua](src/core/.lua/selfsigned.lua)
to create their default Transport Layer Security (TLS) server certificates.
Standalone Xedge and PSA builds of Mako use a named Trusted Platform Module
(TPM) key. Native Mako creates a fresh software key. Clients must trust the
self-signed certificate explicitly.

Use a matching BAS runtime and resource package. The helper selects
`tlsServer` with `selfSigned=true`. The [Modbus client example](https://realtimelogic.com/ba/doc/en/lua/Modbus.html#tls-tpm)
uses `tlsClient` with the same option and exports the public certificate
for the server to trust.

See [server certificate options](https://realtimelogic.com/ba/doc/en/Mako.html#certificate)
and [how Xedge protects its settings](https://realtimelogic.com/ba/doc/en/Xedge.html#config-encryption).

### Xedge REST API

Use the [Xedge REST API](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html) to
[install an uploaded app](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#startapp) from your deployment tool.
For code running on the device, see the [Xedge Lua functions](https://realtimelogic.com/ba/doc/en/Xedge.html#api).

### ACME client

[Mako](https://realtimelogic.com/ba/doc/en/Mako.html#opacme) and
[Xedge](https://realtimelogic.com/ba/doc/en/Xedge.html#cert) can obtain
and renew certificates for you using the Automatic Certificate Management
Environment (ACME) protocol. See the [Lua examples](https://realtimelogic.com/ba/doc/en/lua/acme.html#examples)
for your own BAS host or [set up trust for a private portal](https://realtimelogic.com/ba/doc/en/lua/acme.html#http_trust).
To follow a renewal through the source files,
see the [client architecture](doc/acme-client-architecture.md).

## mkCaCert.sh

To update the certificate authorities (CAs) that Mako trusts when
[connecting to other servers](https://realtimelogic.com/ba/doc/en/lua/tls.html#sharkclient_file_example),
start in the repository root. Save any existing `tools/cacert.pem`
you want to keep. Both examples convert curl's CA bundle to
`src/core/.certificate/cacert.shark`.

In **Linux Bash**, the [script](tools/mkCaCert.sh) uses `wget` and removes
the downloaded `cacert.pem` when it finishes.

```sh
cd tools
sh mkCaCert.sh
```

In **Windows Command Prompt**, run the converter after the download succeeds.

```bat
curl.exe --fail --location --output tools\cacert.pem https://curl.se/ca/cacert.pem
tools\windows\SharkSSLParseCAList.exe -b src\core\.certificate\cacert.shark tools\cacert.pem
```

Rebuild `mako.zip` to include the new list. Standalone Xedge uses
[CA certificates built into the firmware](build/README.md#standalone-xedge-ca-certificates).
