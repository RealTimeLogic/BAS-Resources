# Build Mako and Xedge resource packages

The scripts in this directory are optional. Use them to build the standard
Barracuda App Server (BAS) resource packages, or assemble your own ZIP with
just the Lua modules, web pages, and other files your device needs. The native
executable or firmware has its own build.

## Choose a package

Run one command from the `build` directory. On Windows, use Command Prompt.
On Linux, use Bash and install `zip` first.

| What are you building? | Windows | Linux | Output in `build/` |
| --- | --- | --- | --- |
| Mako Server resources | `mako.cmd` | `bash mako.sh` | `mako.zip` |
| Standalone Xedge resources | `Xedge.cmd` | `bash Xedge.sh` | `Xedge.zip` and `XedgeZip.c` |
| Xedge as a Mako Server application | `XedgeMako.cmd` | `bash XedgeMako.sh` | `Xedge.zip` |

Both Xedge builders write the same filename. Save the first `Xedge.zip` before
building the other edition if you need both. Standalone Xedge includes the
shared Lua libraries. Xedge on Mako uses the matching Mako installation for
those libraries, automatic certificate management, and network listeners.

If you just want to run the software, download the [Mako Developer Edition](https://makoserver.net/documentation/developer-package/).
The [Mako resource ZIP](https://makoserver.net/download/packages/mako.zip) and
[Xedge app for Mako](https://makoserver.net/download/packages/Xedge.zip) are also available separately.

## Choose what to include

### Build a smaller standalone Xedge ZIP

Standalone Xedge embeds its resource ZIP in firmware. On a device with limited
flash, you can save space by leaving out unused files. For example, a device
that runs Lua applications without the browser-based Xedge IDE can keep the
Xedge engine and omit the editor pages, JavaScript, and stylesheets.

Start with the contents of the standard `Xedge.zip` or assemble a resource
directory of your own. Keep the startup script `.config` at the root and
preserve the paths of the files your startup code, engine, and applications
load. The [Xedge release guide](https://realtimelogic.com/ba/examples/xedge/readme.html#release)
shows both how to trim the standard engine's resources and how to use your
own `.config` and Lua code.

Run either example from inside your custom resource directory, where `.config`
is located. Both examples write `Xedge.zip` and `XedgeZip.c` to the parent
directory. Start with a fresh output ZIP so it contains only the files you
selected.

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

Compile the generated `XedgeZip.c` into the firmware. The size of `Xedge.zip`
is the number of resource bytes embedded in the C array.

### OPC UA profiles

For OPC Unified Architecture (OPC UA), choose **minimal** for a binary TCP
client or server that needs discovery, sessions, browsing, reads, and writes.
Choose **full** for server subscriptions, methods, events, HTTP or WebSocket
transport, JSON, MQTT Pub/Sub, or XML model import and export.

The standalone Xedge scripts prompt for OPC UA. Answer `y` for minimal or `n`
to omit it. On Windows, Mako also prompts, but `y` selects full. On Linux,
Mako includes full by default. Xedge running on Mako uses the host's profile.

To skip the OPC UA prompt, set `BA_ENABLE_LUA_OPCUA` before building. Use the
same numeric value in the native build. The SDK Mako and Xedge makefiles pass
it to both the C compiler and the resource builder.

| `BA_ENABLE_LUA_OPCUA` | Native build | Lua files in the ZIP |
| --- | --- | --- |
| `0` | OPC UA disabled | None |
| `1` | Full namespace 0 (the standard information model) | All OPC UA Lua modules |
| `2` | Register a separately linked module | None. The application supplies the Lua files. |
| `3` | Minimal namespace 0 | Binary TCP client/server and minimal model files |

To build standalone Xedge with full OPC UA, run either example from `build/`.

```bat
rem Windows Command Prompt
set "BA_ENABLE_LUA_OPCUA=1"
Xedge.cmd
```

```sh
# Linux. The setting applies to this build only.
BA_ENABLE_LUA_OPCUA=1 bash Xedge.sh
```

On Windows, `Xedge.cmd` also accepts `IncludeOpcUa=yes` (minimal) or `no`.
An explicit `BA_ENABLE_LUA_OPCUA` takes precedence. On Linux, `mako.sh` uses
profile `2` whenever `OPCUA_ROOT` is set to a nonempty path, so a development
checkout can supply its own modules.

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

By default, standalone Xedge uses the software Trusted Platform Module
(softTPM). For firmware built with a Platform Security Architecture (PSA)
Crypto provider, set `SHARKSSL_PSA_CONSUMER=1` **both** in the native build
and in the environment when building the resources. On Windows,
`Xedge-PSA.cmd` sets the resource option and runs `Xedge.cmd`.

The standalone builder installs Mako's `psatpm.lua` as `.lua/tpm.lua` when
the setting is `1`. Unset or `0` selects softTPM. Mako always packages
`psatpm.lua` and initializes it in `.openports` when the executable uses PSA.
Xedge on Mako inherits the initialized TPM. A PSA host stops at startup if it
cannot initialize its roots.

The provider must support persistent keys, HKDF-SHA-512 (HKDF-SHA-256 when
`SHARKSSL_USE_SHA_512=0`), and AES-256-GCM. For device-only data, set the
native option `BA_PSA_GLOBALKEY_USE_DEVICE_ROOT=1`. To share encrypted data
across devices, leave it at `0` and provision a common global root. Recover
any data you need before switching from softTPM or from PSA roots that use
PBKDF2 or SP 800-108.
The [PSA integration guide](https://realtimelogic.com/ba/doc/en/C/reference/html/PSAIntegration.html)
covers provider requirements, provisioning, and the native build settings.

### Standalone Xedge CA certificates

Compile both BAS and the standalone Xedge host with `BA_ENABLE_EMBEDDED_CA=1`.
Standalone Xedge reads its trusted certificate authority (CA) roots from
`inc/cacert.h` in BAS. Its package omits `.certificate/cacert.shark`. A host
that expects the file needs a matching file-based package. Mako and Xedge on
Mako use Mako's trust configuration.

To update the embedded roots, run `mkEmbeddedCaCert.cmd` or `mkEmbeddedCaCert.sh`
in the full BAS SDK and rebuild the firmware. For a private or smaller trust
store, run `SharkSSLParseCAList your-roots.pem > cacert.h`, place the header on
the BAS include path, and rebuild. The new root set determines which issuers
the default TLS client trusts.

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
  Set `NO_BIN2C=1` to skip generating `XedgeZip.c`. Both standalone builders
  still check for `bin2c` at startup. Windows and 64-bit Linux binaries are
  included. To build the tool yourself, run `gcc -o bin2c bin2c.c` in the
  directory containing the [bin2c source](https://github.com/RealTimeLogic/BAS/blob/main/tools/bin2c.c).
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
