# Build resource packages for BAS, Mako Server and Xedge

Use these scripts to package the Lua libraries, startup files and web
pages for Mako Server or Xedge. You can also choose the files for a
custom build.

- For a **custom Barracuda App Server (BAS) build**, combine the Lua
  libraries you need with [your own startup script](https://realtimelogic.com/ba/doc/en/GettingStarted.html#EnablingLua)
  and web files.
- For a **custom Xedge release build**, start with the standalone Xedge ZIP
  and [keep only the components and libraries your product needs](https://realtimelogic.com/ba/doc/en/Production.html#release).

If you just want to write Lua, start with
[Mako Server Developer Edition](https://realtimelogic.com/ba/doc/en/Mako.html#makozip_developer)
or download [`mako.zip`](https://makoserver.net/download/packages/mako.zip)
and the [Xedge app for Mako](https://makoserver.net/download/packages/Xedge.zip).

## Choose a package

For a standard package, open `build/` in Windows Command Prompt or a Linux
Bash terminal and run the command for your system. For a custom build, see
the last two rows. Build the BAS executable or firmware separately.

<table>
  <thead>
    <tr>
      <th scope="col">Package</th>
      <th scope="col">Windows</th>
      <th scope="col">Linux</th>
      <th scope="col">Output</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td><a href="https://realtimelogic.com/ba/doc/en/Mako.html#mako_zip">Mako Server</a></td>
      <td><code>mako.cmd</code></td>
      <td><code>bash mako.sh</code></td>
      <td><code>mako.zip</code></td>
    </tr>
    <tr>
      <td><a href="https://realtimelogic.com/ba/examples/xedge/readme.html#compiling">Standalone Xedge</a></td>
      <td><code>Xedge.cmd</code></td>
      <td><code>bash Xedge.sh</code></td>
      <td><code>Xedge.zip</code> and <code>XedgeZip.c</code></td>
    </tr>
    <tr>
      <td><a href="https://realtimelogic.com/ba/doc/en/Mako.html#ide">Xedge on Mako</a></td>
      <td><code>XedgeMako.cmd</code></td>
      <td><code>bash XedgeMako.sh</code></td>
      <td><code>Xedge.zip</code></td>
    </tr>
    <tr>
      <td><a href="https://realtimelogic.com/ba/doc/en/GettingStarted.html#UsingLSP">Custom BAS</a></td>
      <td colspan="3">Choose the <a href="../src/core/.lua">Lua libraries</a> your application needs and package them with your own startup script and web files.</td>
    </tr>
    <tr>
      <td><a href="https://realtimelogic.com/ba/examples/xedge/readme.html#custom-resources">Custom Xedge</a></td>
      <td colspan="3"><a href="#build-a-smaller-standalone-xedge-zip">Trim the standalone Xedge ZIP</a> to include only the components and libraries your product needs.</td>
    </tr>
  </tbody>
</table>

**Building standalone Xedge and Xedge on Mako?** Save the first `Xedge.zip`
in another folder before starting the second build. Both commands write
the same file.

- **Standalone Xedge** starts with `.config`. Compile the new `XedgeZip.c`
  into your firmware each time you change the resources.
- **Xedge on Mako** starts with `.preload` and uses Mako's shared libraries.
  Build both ZIPs from the same checkout so Xedge gets the library versions it expects.

The repository includes [Windows tools](../tools/windows). At a `[Y,N]`
prompt, press `Y` or `N` without Enter. On Linux, install `zip` for either
Mako package and answer prompts with lowercase `y` or `n`.
Standalone Xedge can use [any of three compressors](#standalone-xedge-compression).

## Choose what to include

### FastMCP modules

Keep all four [FastMCP modules](https://realtimelogic.com/ba/doc/en/lua/FastMCP.html#modules)
for [LSP-Claw](https://realtimelogic.com/ba/doc/en/Xedge.html#lspclaw)
or [FuguHub](https://github.com/RealTimeLogic/FuguHub). Both load them
at startup, even without an AI assistant connected.

The standard packages include these modules. If no apps use the Model
Context Protocol (MCP), you can omit `.lua/fastmcp/` from a custom ZIP.
For [OAuth access control](https://realtimelogic.com/ba/doc/en/lua/FastMCP.html#oauth),
keep `.lua/oauth2.lua`, `.lua/oauth2/_resource.lua` and `.lua/oauth2/_verify.lua`.

### Build a smaller standalone Xedge ZIP

If customers only use your control panel, you can keep the application
manager and save flash by leaving out the editor.
The [Xedge release guide](https://realtimelogic.com/ba/examples/xedge/readme.html#custom-resources)
shows how to trim the package. You can also [supply your own startup script](https://realtimelogic.com/ba/examples/xedge/readme.html#custom-startup).

1. Unpack the standalone ZIP into a new folder. Keep `.config` at the
   top level and remove the files you don't need.
2. Move any existing `Xedge.zip` and `XedgeZip.c` out of the parent
   folder so old files can't carry over into the new ZIP.
3. From the folder containing `.config`, run the commands for your system.

**Windows Command Prompt**

Replace the sample path with the full path to [tools/windows](../tools/windows).

```bat
set "BAS_TOOLS=C:\path\to\BAS-Resources\tools\windows"
"%BAS_TOOLS%\zip.exe" -9 -r ..\Xedge.zip .
"%BAS_TOOLS%\bin2c.exe" -z getLspZipReader ..\Xedge.zip ..\XedgeZip.c
```

**Linux Bash**

Put `zip` and [`bin2c`](../tools/linux) on your `PATH`.

```sh
zip -9 -r ../Xedge.zip .
bin2c -z getLspZipReader ../Xedge.zip ../XedgeZip.c
```

Both files appear in the parent folder. Check that `.config` is at the
top of the ZIP, then rebuild the firmware with `XedgeZip.c`. If the ZIP
contains precompiled Lua, include [the bytecode checks](xedge-bytecode.h)
in your firmware build.

### OPC UA profiles

For OPC Unified Architecture (OPC UA), use the **same**
`BA_ENABLE_LUA_OPCUA` value in the native build and the resource build.
The Lua files in the ZIP need the matching C functions in the host.
The [BAS configuration guide](https://realtimelogic.com/ba/doc/en/C/reference/html/BaConfigGuide.html#baconfig_modules)
explains how to select native modules.

| Value | What the package includes |
| --- | --- |
| `0` | No OPC UA support. Choose `n` when prompted. |
| `1` | Full client and server with all Lua files in [src/opcua](../src/opcua). Adds subscriptions, methods, events, web connections and publish/subscribe messaging. |
| `2` | Your application supplies the Lua files and links the native module separately. |
| `3` | [Minimal file set](opcua-min.txt) for binary TCP clients and servers. You can browse the model and read and write values. |

Answering `y` selects profile `3` for standalone Xedge or `1` for Mako
on Windows. On Linux, Mako defaults to `1` and uses `2` if `OPCUA_ROOT`
has a value. Xedge on Mako uses Mako's profile.

To build **standalone Xedge with the full profile**, run the commands
for your system in `build/`.

| Windows Command Prompt | Linux Bash |
| --- | --- |
| `set "BA_ENABLE_LUA_OPCUA=1"` then `Xedge.cmd` | `BA_ENABLE_LUA_OPCUA=1 bash Xedge.sh` |

On Windows, run `set "BA_ENABLE_LUA_OPCUA="` afterward to restore the
prompt. Without this variable, `Xedge.cmd` also accepts `IncludeOpcUa=yes`
for minimal or `IncludeOpcUa=no` to omit OPC UA.
See [the OPC UA examples](https://realtimelogic.com/ba/opcua/index.html#where-to-start).

## Choose how to package Lua

[Compare the Lua builds](https://realtimelogic.com/ba/doc/en/HowLuaRuns.html#build-options)
to see how moving compilation to your computer affects startup time
and flash use. Try the [Windows and Linux build commands](https://realtimelogic.com/ba/doc/en/HowLuaRuns.html#build-commands)
in `build/`.

| Your goal | Setting |
| --- | --- |
| Debug with the original variable names and line numbers | `BAS_MINIFY_LUA=no` with precompilation off. This is the default for Mako and Xedge on Mako. |
| Save flash space | `BAS_MINIFY_LUA=yes` shortens local names and removes blank lines. This is the standalone Xedge default. |
| Start standalone Xedge faster | `XEDGE_PRECOMPILE_LUA=yes` compiles Lua on your computer and takes priority over minification. |
| Save random access memory (RAM) without changing the ZIP | Compile BAS with `BA_LUA_STRIP_LIBRARY_LOCALS=1`. |

### Lua minification on Windows and Linux

Look for `Minified and verified` in the build output. The builder works
on temporary copies of the Lua modules and top-level startup scripts.
If verification fails, it warns you and packages the original source.
Breakpoints and error messages refer to the files in the ZIP.

### Optional stripped bytecode for standalone Xedge

Precompiling the same Xedge code
[cut Lua startup time by 71%](https://realtimelogic.com/ba/doc/en/HowLuaRuns.html#execution),
from 953 to 276 milliseconds. Three more optimizations brought it down to
247 milliseconds. Compared with minified source, this build saved
101 kibibytes (KiB) of peak Lua RAM and used 81 KiB more flash for the ZIP.

We used a 240 MHz ESP32-S3 with 8 MB of external pseudo-static RAM (PSRAM).
When data isn't cached, reading from PSRAM takes longer than reading from
internal RAM. [Compare all four builds in How BAS Runs Lua](https://realtimelogic.com/ba/doc/en/HowLuaRuns.html#results).

Stripped *bytecode* contains compiled instructions without the debug
information. Check that [both Lua builds use compatible formats](https://realtimelogic.com/ba/doc/en/HowLuaRuns.html#portability)
so the device can load those instructions. Look for `Precompiled (stripped) and verified`
in the output. The build stops if it can't compile or verify the files.
If you skip C file generation, include [xedge-bytecode.h](xedge-bytecode.h)
in your firmware build.

### Save RAM while keeping Lua source

Set `BA_LUA_STRIP_LIBRARY_LOCALS=1` when compiling the BAS Lua core and
its input/output bindings. Tracebacks keep file names and line numbers.
The debugger can no longer show local variable names in built-in
libraries. See [which files this affects](https://realtimelogic.com/ba/doc/en/HowLuaRuns.html#library-locals).

## Compress the package and choose extras

### Reproducible ZIP files on Linux

The `mako.sh` and `XedgeMako.sh` Bash scripts use Info-ZIP and sort the
file names. Set the optional `SOURCE_DATE_EPOCH` environment variable
to a nonnegative integer number of seconds since the Unix epoch
to store a common UTC timestamp. The builder timestamps a private copy,
leaving the staged files untouched. Without this setting, ZIP entries keep
their local file times.

```sh
# Run from build/ and use the current commit time for the release.
SOURCE_DATE_EPOCH=$(git log -1 --format=%ct) MinifyMakoZip=no ./mako.sh
```

Use the same inputs, file permissions and tools for each build. A fixed
timestamp requires GNU `touch`. ZIP timestamps have two-second resolution.
An invalid timestamp stops the build. Both scripts keep the previous archive
if packaging fails. Windows builders and the standalone
`xedgezip.lua` compressor use their existing settings.

### Standalone Xedge compression

If flash is tight, we recommend [Efficient Compression Tool (ECT)](https://github.com/fhanau/Efficient-Compression-Tool).
You only need one compressor. Put it on `PATH`. With the bundled
`xlua`, the builder tries these tools in order.

| Priority | Windows | Linux | Compression |
| --- | --- | --- | --- |
| 1 | `ect.exe` | `ect` | Level 9, strict lossless |
| 2 | `7z.exe` | `7zz`, then `7z` | [Ultra Deflate](https://7-zip.opensource.jp/chm/cmdline/switches/method.htm) with `-mx=9 -mfb=258 -mpass=15` |
| 3 | `zip.exe` (included) | `zip` | Level 9 |

Windows also checks `%ProgramFiles%\7-Zip`. Set `XEDGE_7ZIP=no` to skip
7-Zip. The builder uses the BAS ZIP reader to compare each file with
the prepared copy. It reports the file count and ZIP size on success,
tries the next tool on failure and stops if none works.

If `xlua` is missing or incompatible, a source build falls back to
`zip` and the original Lua files. Bytecode builds require `xlua`.

#### Install ECT on Windows x64

Use [WinGet](https://github.com/microsoft/winget-pkgs/tree/master/manifests/f/fhanau/Efficient-Compression-Tool)
or extract `ect.exe` from the [Windows ZIP](https://github.com/fhanau/Efficient-Compression-Tool/releases/download/v0.9.5/ect-0.9.5-win64.zip)
to a folder on `PATH`.

```bat
winget install --id fhanau.Efficient-Compression-Tool --exact --source winget --scope user
```

Open a new Command Prompt and run `ect -help`.

#### Install ECT on Ubuntu

Build [ECT 0.9.5](https://github.com/fhanau/Efficient-Compression-Tool/releases/tag/v0.9.5)
in a separate working folder.

```sh
sudo apt install build-essential cmake git nasm
git clone --recursive --branch v0.9.5 https://github.com/fhanau/Efficient-Compression-Tool.git
cd Efficient-Compression-Tool
cmake -S src -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j"$(nproc)"
sudo install -m 755 build/ect /usr/local/bin/ect
ect -help
```

On either platform, once you see the help text, return to `build/` and
[rebuild standalone Xedge](#choose-a-package).

### JavaScript and CSS

Answer `y` to shrink JavaScript and Cascading Style Sheets (CSS) with
Node.js and npm. Answer `n` to keep the files easy to read in the
browser's developer tools. This choice is independent of the Lua settings.

| Builder | How to automate the choice |
| --- | --- |
| Mako on Windows or Linux | Set `MinifyMakoZip=yes` or `MinifyMakoZip=no`. |
| Either Xedge builder on Windows | Set `MinifyXedgeZip=yes` or `MinifyXedgeZip=no`. |
| Either Xedge builder on Linux | Supply `y` or `n` on standard input. For standalone Xedge, set `BA_ENABLE_LUA_OPCUA` first to skip the earlier prompt. |

### Optional Lua libraries

Place these folders **beside BAS-Resources**. For example, put
`projects/LPeg` next to `projects/BAS-Resources`. Mako and standalone
Xedge copy the Lua files they find. Enable the matching
[native modules](https://realtimelogic.com/ba/doc/en/C/reference/html/BaConfigGuide.html#baconfig_modules)
in the host build.

| Folder | Files added |
| --- | --- |
| `lua-protobuf` | `protoc.lua`, `serpent.lua` and [Sparkplug B resources](https://realtimelogic.com/ba/doc/en/lua/Sparkplug.html#prerequisites) |
| `LPeg` | `re.lua` for pattern matching |

### Sparkplug B descriptor

With Lua Protobuf enabled, Mako, Xedge and xlua package
[`SparkplugB.lua`](../src/sparkplug/SparkplugB.lua) and
[`rtl-sparkplug.pb`](../src/sparkplug/rtl-sparkplug.pb) in `.lua/`.
Install both from the same revision. Replace the complete resource ZIP on
upgrade. Rebuild firmware that embeds the ZIP. Sparkplug uses the native
`pb` module directly. Other applications can still use `protoc.lua`.

[build/sparkplug.lua](sparkplug.lua) defines the RTL wire mapping for the
supported subset of [Sparkplug 3.0, section 6.4](https://sparkplug.eclipse.org/specification/version/3.0/documents/sparkplug-specification-3.0.0.pdf).
The specification is copyright © 2016–2022 Eclipse Foundation. The tag
numbers and value types allow other Sparkplug implementations to read
the payloads. The internal message names are private to the plugin.

The descriptor is already built. After changing the mapping, run these
commands from the BAS-Resources root with a protobuf-enabled xlua. Include
the generator and the updated descriptor together in source distributions.

```text
xlua build/sparkplug.lua
xlua build/sparkplug.lua --check
```

The check compares the descriptor byte for byte without updating it.
Use `xlua build/sparkplug.lua --proto` to print the equivalent proto2
schema for inspection. No schema compiler or source schema is needed
on the device for Sparkplug. Custom applications that used the previous
descriptor directly should load their own schema or use
`require"SparkplugB".encode` and `require"SparkplugB".decode`.

## Match the resources to the host

### PSA resources

Standalone Xedge uses a software Trusted Platform Module (TPM) by
default. To use Platform Security Architecture (PSA) Crypto, follow the
[provider setup guide](https://realtimelogic.com/ba/doc/en/C/reference/html/PSAIntegration.html#psa-build).
**Before switching key stores**, recover any encrypted data you need
with the original setup. See [which settings affect compatibility](https://realtimelogic.com/ba/doc/en/C/reference/html/PSAHowItWorks.html#psa-data-compatibility).

[Choose shared or device-specific keys](https://realtimelogic.com/ba/doc/en/C/reference/html/PSAIntegration.html#psa-provisioning),
set `SHARKSSL_PSA_CONSUMER=1` in the native build and select the
matching resources from `build/`.

| Windows Command Prompt | Linux Bash |
| --- | --- |
| `Xedge-PSA.cmd` | `SHARKSSL_PSA_CONSUMER=1 bash Xedge.sh` |

The builder installs [Mako's `psatpm.lua`](../src/mako/.lua/psatpm.lua)
as `.lua/tpm.lua`. To return to the software TPM on Windows, run
`set "SHARKSSL_PSA_CONSUMER="` before the next build. The Linux setting
applies to one command.

[Mako](https://realtimelogic.com/ba/doc/en/Mako.html#psa) always packages
`psatpm.lua`. Xedge on Mako uses the key store Mako initializes.

### Standalone Xedge CA certificates

Standalone Xedge reads trusted certificate authority (CA) roots from
`inc/cacert.h`. Compile both BAS and Xedge with `BA_ENABLE_EMBEDDED_CA=1`.
The ZIP omits `.certificate/cacert.shark`. See
[how to update the embedded roots on Windows or Linux](https://realtimelogic.com/ba/examples/xedge/readme.html#embedded-ca)
and [how the client uses them](https://realtimelogic.com/ba/doc/en/lua/tls.html#sharkclient_embedded_example).
Xedge on Mako uses [Mako's CA list](../README.md#mkcacertsh).

### Random-generator startup

Native Mako and xlua request 48 bytes from the operating system before
starting Lua. If initialization fails, the host warns and continues.
Operations that require secure randomness can fail until it is available.

Native standalone Xedge calls [`xedgeGetEntropy`](https://realtimelogic.com/ba/examples/xedge/readme.html#entropy)
before it opens the resource ZIP. The platform must supply the complete
buffer or Xedge stops. PSA builds use the platform provider.
Startup seeding requires no Internet connection or clock synchronization.

### Standalone Xedge HTTPS

Build BAS in UTC. Standalone Xedge generates its default self-signed
certificate at startup using the BAS compile time as the start of a
20-year validity period. Synchronizing the clock leaves that certificate
unchanged. If automatic certificate management is waiting for the clock,
the platform must send `_XedgeEvent("sntp")` after setting the time.
See the [platform time requirements](https://realtimelogic.com/ba/examples/xedge/readme.html#time).

## Build tools

The [Windows](../tools/windows) and [Linux](../tools/linux) tool folders
include `bin2c` to convert a ZIP to C and [`xlua`](https://realtimelogic.com/ba/doc/en/xlua.html#xlua_start)
to prepare the Lua files. The builders try the bundled 64-bit `xlua`
first, then look on `PATH` for Lua 5.5 with LPeg and BAS file support.
For standalone verification, `xlua` needs `ba.openio` and `ba.mkio`.

**Only need the standalone ZIP?** To inspect the package before
embedding it, set `NO_BIN2C`. Any nonempty value, even `0`, skips
generation of `XedgeZip.c`. Restore C file generation before building
the firmware so it includes the new ZIP.

| Task | Windows Command Prompt | Linux Bash |
| --- | --- | --- |
| Build only the ZIP | `set "NO_BIN2C=1"` then `Xedge.cmd` | `NO_BIN2C=1 bash Xedge.sh` |
| Restore C file generation | `set "NO_BIN2C="` then `Xedge.cmd` | `unset NO_BIN2C` then `bash Xedge.sh` |

To build [`bin2c`](https://github.com/RealTimeLogic/BAS/blob/main/tools/bin2c.c)
with GCC on either system, run `gcc -o bin2c bin2c.c` in its source folder.

### Rebuild the bundled Lua tool

Follow the [xlua build guide](https://github.com/RealTimeLogic/BAS/blob/main/tools/xlua/README.md).
Use [`xlua.mk`](https://github.com/RealTimeLogic/BAS/blob/main/xlua.mk)
with LPeg beside BAS or set `LPEGDIR`. These Make settings apply to both
bundled builds.

```text
BA_ENABLE_LUA_OPCUA=0 NO_SQL=1 PROTOBUFDIR= XLUA_MDNS=0 XLUA_DEBUGGER=0 XLUA_MODULE_INTERFACE=0
```

Use `CFLAGS=/MT` on Windows x64 and a musl toolchain with
`LDFLAGS="-static -s"` on Linux x86-64. With the new tool on `PATH`,
use the same command on either platform to display the Lua and LPeg versions.

```text
xlua -e "print(_VERSION, require('lpeg').version)"
```
