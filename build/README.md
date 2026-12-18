# Build Mako and Xedge resource packages

These scripts package the Lua modules, web pages, and other files that
Mako Server and Xedge load at runtime. You can also assemble your own ZIP.
Build the native Barracuda App Server (BAS) executable or firmware separately.

If you just want to run Mako, download the [Mako Developer Edition](https://makoserver.net/documentation/developer-package/).
The [Mako resource ZIP](https://makoserver.net/download/packages/mako.zip) and
[Xedge app for Mako](https://makoserver.net/download/packages/Xedge.zip) are also available separately.

## Choose a package

- **Mako Server** loads its resources from `mako.zip`.
- **Standalone Xedge** embeds `Xedge.zip` in the firmware. The ZIP includes
  the shared Lua libraries. If flash space is limited, you can
  [assemble a smaller ZIP](#build-a-smaller-standalone-xedge-zip).
- **Xedge on Mako** uses Mako's shared Lua libraries, automatic certificate
  management, and network listeners. Build the app and `mako.zip` from the
  same checkout.

**If you need both Xedge editions, save a copy of the first `Xedge.zip`
before you build the second.** Both builders replace `build/Xedge.zip`.

Run one command from `build/`. On Windows, use Command Prompt. On Linux,
install `zip` first and use Bash. Standalone Xedge also requires
[`bin2c`](#build-tools), even for a ZIP-only build.

| What are you building? | Windows | Linux | Default output in `build/` |
| --- | --- | --- | --- |
| Mako Server resources | `mako.cmd` | `bash mako.sh` | `mako.zip` |
| Standalone Xedge resources | `Xedge.cmd` | `bash Xedge.sh` | `Xedge.zip` and `XedgeZip.c` |
| Xedge as a Mako Server application | `XedgeMako.cmd` | `bash XedgeMako.sh` | `Xedge.zip` |

To tell the two `Xedge.zip` files apart, look at the root of the archive.
Standalone Xedge has `.config`. The Mako app has `.preload`.

## Choose what to include

### FastMCP modules

Mako Server and Xedge can run without AI or FastMCP. The default `mako.zip`
and standalone `Xedge.zip` include four [FastMCP](https://realtimelogic.com/ba/doc/en/lua/FastMCP.html)
modules for the Model Context Protocol (MCP). Xedge on Mako uses the modules
in `mako.zip`.

**Check your applications before removing FastMCP.**
[FuguHub](https://github.com/RealTimeLogic/FuguHub) on Mako and
[LSP-Claw](https://github.com/RealTimeLogic/LSP-Claw) on Mako or Xedge load
all four modules from the host at startup, even if you never connect an AI
client.

Applications that enable [OAuth for FastMCP](https://realtimelogic.com/ba/doc/en/lua/FastMCP.html#oauth)
also need the matching `.lua/oauth2.lua` in the host package. The default
packages include it. FastMCP loads no OAuth code on its own.

If none of your applications use FastMCP, omit `.lua/fastmcp/` from your
custom ZIP. For standalone Xedge, remove that directory from the unpacked
resources before you [rebuild the ZIP and regenerate `XedgeZip.c`](#build-a-smaller-standalone-xedge-zip).

### Build a smaller standalone Xedge ZIP

If your device runs Lua applications without the browser-based Xedge editor,
you can save flash space by keeping the Xedge engine and omitting the editor
pages, JavaScript, and stylesheets.

1. Unpack the standalone `Xedge.zip` into a new directory, or create your
   own resource directory. The [Xedge release guide](https://realtimelogic.com/ba/examples/xedge/readme.html#release)
   shows how to trim the standard package or supply your own startup code.
2. Keep the startup script `.config` at the root of the resource directory.
   Preserve the paths that your startup code, the Xedge engine, and your
   applications use to load files.
3. If the parent directory already contains `Xedge.zip` or `XedgeZip.c`,
   move those files aside. An existing ZIP can retain files you meant to
   exclude.
4. From the directory that contains `.config`, run the commands for your
   platform.

**Windows (Command Prompt)**

Set `BAS_TOOLS` to the full path of the [bundled Windows tools](../tools/windows)
in your checkout.

```bat
set "BAS_TOOLS=C:\path\to\BAS-Resources\tools\windows"
"%BAS_TOOLS%\zip.exe" -9 -r ..\Xedge.zip .
"%BAS_TOOLS%\bin2c.exe" -z getLspZipReader ..\Xedge.zip ..\XedgeZip.c
```

**Linux (Bash)**

Run with `zip` and `bin2c` on your path.

```sh
zip -9 -r ../Xedge.zip .
cd ..
bin2c -z getLspZipReader Xedge.zip XedgeZip.c
```

Both examples create `Xedge.zip` and `XedgeZip.c` one level above the resource
directory. Check that the ZIP contains `.config` at the root and only the
files you selected. Compile the new `XedgeZip.c` into the firmware. The size
of `Xedge.zip` is the number of resource bytes in the C array.

### OPC UA profiles

For OPC Unified Architecture (OPC UA), choose **minimal** for a binary TCP
client or server that needs discovery, sessions, browsing, reads, and writes.
Choose **full** for server subscriptions, methods, events, HTTP or WebSocket
transport, JSON, MQTT Pub/Sub, or XML model import and export.

At the OPC UA prompt, `n` omits OPC UA. The profile you get with `y`
depends on the builder.

| Builder | OPC UA selection |
| --- | --- |
| Standalone Xedge on Windows or Linux | `y` selects **minimal** (profile `3`). |
| Mako on Windows | `y` selects **full** (profile `1`). |
| Mako on Linux | No prompt. Defaults to **full**. A nonempty `OPCUA_ROOT` overrides the profile with `2` so a development checkout can supply its own modules. |
| Xedge on Mako | Uses Mako's profile. |

To skip the prompt, set `BA_ENABLE_LUA_OPCUA` before building. Use the same
numeric value in the native build. The Mako and Xedge makefiles in the BAS
software development kit (SDK) pass it to both the C compiler and the
resource builder.

| `BA_ENABLE_LUA_OPCUA` | Native build | Lua files in the ZIP |
| --- | --- | --- |
| `0` | OPC UA disabled | None |
| `1` | Full namespace 0 (the standard information model) | All OPC UA Lua modules |
| `2` | Register a separately linked module | None. The application supplies the Lua files. |
| `3` | Minimal namespace 0 | Binary TCP client/server and minimal model files |

For **full** OPC UA in standalone Xedge, run the example for your platform
from `build/`. The Windows setting stays in effect in that Command Prompt
window until you change or clear it.

```bat
rem Windows Command Prompt
set "BA_ENABLE_LUA_OPCUA=1"
Xedge.cmd
```

```sh
# Linux. The setting applies to this build only.
BA_ENABLE_LUA_OPCUA=1 bash Xedge.sh
```

On Windows, `Xedge.cmd` also accepts `IncludeOpcUa=yes` (minimal) or
`IncludeOpcUa=no` (omit OPC UA). An explicit `BA_ENABLE_LUA_OPCUA` takes
precedence.

The minimal profile uses [opcua-min.txt](opcua-min.txt). Each line names a
source directory followed by any filename patterns to exclude. Full builds
copy every `.lua` file under `src/opcua`.

### Lua minification on Windows and Linux

Standalone Xedge minifies Lua by default. Mako and Xedge on Mako package
the original Lua by default. Set `BAS_MINIFY_LUA=yes` or
`BAS_MINIFY_LUA=no` to override either default.

**For source-level debugging, set `BAS_MINIFY_LUA=no` and rebuild the package.**
For embedded resources, rebuild the firmware with the regenerated `XedgeZip.c`.
With minification on, the debugger shows shortened local names, and breakpoints
and tracebacks use line numbers from the packaged source.

The minifier works on a temporary copy of the `.lua` files. It removes blank
lines and shortens local variable, parameter, and function names while keeping
public field names. Frequently used names get the shortest spellings, and
separate scopes can reuse them. The Lua compiler checks the changes. If the
tool, staging, or verification fails, the builder warns and packages the
original Lua files.

### JavaScript and CSS

Answer `y` at the JavaScript and CSS prompt to minify these files, or `n` to
keep them as written. Minification requires Node.js and npm. This choice is
independent of `BAS_MINIFY_LUA`.

| Builder | How to skip the JavaScript and CSS prompt |
| --- | --- |
| Mako on Windows or Linux | Set `MinifyMakoZip=yes` or `MinifyMakoZip=no`. |
| Either Xedge builder on Windows | Set `MinifyXedgeZip=yes` or `MinifyXedgeZip=no`. |
| Either Xedge builder on Linux | The script reads a lowercase `y` or `n` from standard input. |

### Optional Lua libraries

Mako and standalone Xedge look for these directories **beside the BAS-Resources
checkout**. When a directory is present, the builder copies its Lua support
files. Enable the corresponding native module when compiling the executable.

| Directory | Files added to the package |
| --- | --- |
| `lua-protobuf` | `protoc.lua`, `serpent.lua`, and the Sparkplug resources |
| `LPeg` | `re.lua` for the LPeg pattern-matching library |
| `CBOR` and `LPeg` | `cbor_s.lua` for Concise Binary Object Representation (CBOR) |

## Match the resources to the host

### PSA resources

Standalone Xedge uses the software Trusted Platform Module (softTPM) by
default. For firmware that uses a Platform Security Architecture (PSA)
Crypto provider, select PSA in both the native and resource builds.

**If you are switching from softTPM or from PSA roots that use PBKDF2 or
SP 800-108, recover your encrypted data first.** Use the original setup
to read the data you need. The new keys cannot decrypt it, and BAS does
not migrate it automatically.

1. Check that the provider supports persistent keys, AES-256-GCM, and
   HKDF-SHA-512 (HKDF-SHA-256 if `SHARKSSL_USE_SHA_512=0`).
2. For device-only data, set the native option
   `BA_PSA_GLOBALKEY_USE_DEVICE_ROOT=1`. To share encrypted data across
   devices, leave it at `0`, provision a common global root, and use matching
   key derivation settings.
3. Set `SHARKSSL_PSA_CONSUMER=1` in the native build.
4. Set `SHARKSSL_PSA_CONSUMER=1` in the resource builder's environment.
   On Windows, `Xedge-PSA.cmd` sets this variable and runs `Xedge.cmd`.

The standalone builder installs Mako's `psatpm.lua` as `.lua/tpm.lua` when
`SHARKSSL_PSA_CONSUMER=1`. An unset variable or `0` selects softTPM.

Mako always packages `psatpm.lua` and initializes it in `.openports` when the
executable uses PSA. Xedge on Mako uses Mako's initialized TPM. A PSA host
stops at startup if it cannot initialize its roots.

The [PSA integration guide](https://realtimelogic.com/ba/doc/en/C/reference/html/PSAIntegration.html)
covers provider requirements, provisioning, and the native build settings.

### Standalone Xedge CA certificates

Compile both BAS and the standalone Xedge host with `BA_ENABLE_EMBEDDED_CA=1`.
Standalone Xedge reads its trusted certificate authority (CA) roots from
`inc/cacert.h` in BAS. Its package omits `.certificate/cacert.shark`. A host
that expects the file needs a matching file-based package. Mako and Xedge on
Mako use Mako's trust configuration.

To change which issuers the default Transport Layer Security (TLS) client
trusts, choose one of these options.

- To update the standard roots, run `mkEmbeddedCaCert.cmd` or
  `mkEmbeddedCaCert.sh` in the full BAS SDK.
- For a private or smaller trust store, run
  `SharkSSLParseCAList your-roots.pem > cacert.h` and place the header on
  the BAS include path.

Rebuild the firmware to use the new root set.

### Random-generator startup

The native host initializes the random generator before Lua starts. On
non-PSA hosts, the shared [seed.lua](../src/core/.lua/seed.lua) adds public
beacon data and clock timing as supplemental input. Its background worker
uses authenticated HTTPS and logs download failures.

Mako starts the worker assuming a valid clock. Standalone Xedge starts it
when the device clock is less than a day behind the firmware build time or
when it receives a time synchronization event. Xedge on Mako uses Mako's
worker. PSA hosts use their provider's random generator.

## Build tools

- **`zip`** creates the archives. Windows users can add the bundled
  [tools/windows](../tools/windows) directory to `PATH` for both `zip.exe`
  and `bin2c.exe`.
- **`bin2c`** converts the standalone Xedge ZIP to a C array for embedding.
  If you only need the ZIP, set `NO_BIN2C=1`. To generate `XedgeZip.c`
  again, unset `NO_BIN2C`. Even `NO_BIN2C=0` skips generation.
  Both standalone builders still check for `bin2c` at startup. Windows and
  64-bit Linux binaries are included. To build the tool yourself, run
  `gcc -o bin2c bin2c.c` in the directory containing the
  [bin2c source](https://github.com/RealTimeLogic/BAS/blob/main/tools/bin2c.c).
- **`xlua`** minifies Lua. The builders try the bundled Windows x64 or static
  Linux x86-64 binary, then look on `PATH` for a Lua 5.5 `xlua` with LPeg
  and the BAS filesystem functions.

### Rebuild the bundled Lua tool

For prerequisites, plugin options, and cross-compilation, see the
[xlua build guide](https://github.com/RealTimeLogic/BAS/blob/main/tools/xlua/README.md)
for the [amalgamated BAS interpreter](https://github.com/RealTimeLogic/BAS/blob/main/tools/xlua/xlua.c).
With BAS and BAS-Resources checked out side by side, you can also
[open the guide locally](../../BAS/tools/xlua/README.md).

**Packaging quick reference**

If you maintain the bundled `xlua`, use [`xlua.mk`](https://github.com/RealTimeLogic/BAS/blob/main/xlua.mk) in the BAS SDK and place
LPeg next to BAS (or set `LPEGDIR`). The packaging build uses
`BA_ENABLE_LUA_OPCUA=0 NO_SQL=1 PROTOBUFDIR= CBORDIR= XLUA_MDNS=0 XLUA_DEBUGGER=0 XLUA_MODULE_INTERFACE=0`.
For Windows, use the static MSVC runtime (`CFLAGS=/MT`). For Linux x86-64,
use a musl toolchain with `LDFLAGS="-static -s"`. Check the resulting tool
with `xlua -e "print(_VERSION, require('lpeg').version)"`.
