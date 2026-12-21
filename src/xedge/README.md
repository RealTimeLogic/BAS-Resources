# Run Lua applications with Xedge

Start your Lua app in the Xedge browser editor on Mako Server.
When your board is ready, [move the same pages to the device](https://realtimelogic.com/ba/doc/en/FirstEmbedded.html#deploy)
and keep using the same editor. [Compare the two versions](https://realtimelogic.com/ba/doc/en/Xedge.html#versions).

## Choose how to run Xedge

| Where you run Xedge | What starts it | Guide |
| --- | --- | --- |
| On a device | [`.config`](.config) opens the network ports and starts Xedge. | [Build standalone Xedge](https://realtimelogic.com/ba/examples/xedge/readme.html#compiling) |
| On Mako Server | Mako runs [`.preload`](.preload) and supplies the shared Lua libraries. | [Run Xedge on Mako](https://realtimelogic.com/ba/doc/en/Mako.html#ide) |

Use the [Windows and Linux build instructions](../../build/README.md#choose-a-package)
if you want to customize either package.

## Register an existing directory

[Select an existing folder](https://realtimelogic.com/ba/doc/en/Xedge.html#creating)
to edit the files in place. When the app is ready to ship, you can
[run it from a ZIP](https://realtimelogic.com/ba/doc/en/Xedge.html#product).

The following example uses internal helpers in [`xedge.lua`](.lua/xedge.lua).
For the public functions, see the [Xedge Lua API](https://realtimelogic.com/ba/doc/en/Xedge.html#api).

On a host that can save settings, `xedge.registerapp(cfg)` registers a
folder without replacing another app. Here it starts a pump controller
at `/pump/`. If the folder is in Mako's home directory, use
`home/PumpController` for `url`.

```lua
-- Start a tested directory app at /pump/ and restore it at the next boot.
local ok,err=xedge.registerapp{
   name="PumpController",url="disk/PumpController",dirname="pump",
   running=true,autostart=true
}
if not ok then trace(err) end
```

On success, the call returns `true`. You can open `/pump/` on the server,
and Xedge starts the app again at the next boot.

### Choose the settings for your app

| Field | What to put in `cfg` |
| --- | --- |
| `name` | Required. Start with a letter or digit. You can also use underscores and hyphens after the first character. |
| `url` | Required. Give the file system and one existing folder, separated by `/`. Both parts can contain letters, digits, underscores and hyphens. |
| `dirname` | One web path segment using the same characters as a folder name. Use `""` for the server root or omit it for a background app. |
| `running` | Defaults to `true`. Set to `false` to register the app without starting it. |
| `autostart` | Defaults to `true`. Set to `false` for manual startup after a reboot. A stopped app stays stopped either way. |

Use strings for the first three fields and Boolean values for the last
two. An invalid type or format raises a Lua error. A conflict or a
failure to open the folder, start the app or save the settings returns
`nil` and an error message. Xedge leaves your files and existing
registrations in place.

### Check whether a name or path is available

Even a stopped app keeps its name, folder and web path. To find out
which app has reserved one of them, call `xedge.appowner(name,url,dirname)`.
Use `nil` to skip a check.
For example, `xedge.appowner(nil,nil,"pump")` returns no values if
`/pump/` is available. After registration it returns `"PumpController"`
and `"dirname"`.

The second value tells you what matched. It can be `"name"`, `"url"`,
`"dirname"` or `"io"` for a file system name. Xedge reserves `/rtl/`
for the editor. Checks ignore case and include registrations in progress.

## What runs when you open a page?

Use [`.preload`](https://realtimelogic.com/ba/doc/en/LuaApplications.html#startup)
to set up data that several pages share. Xedge runs it once when the app
starts. A Lua Server Page (LSP) runs each time you request it. Try the light
switch in [How BAS Runs Lua](https://realtimelogic.com/ba/doc/en/HowLuaRuns.html#boot)
to see why a refresh leaves the light on. The [Xedge example](https://realtimelogic.com/ba/doc/en/Xedge.html#apps)
shows how an app shares variables with its `.xlua` files.

## Securing Xedge (standalone and Mako Server versions)

An operator may need to check the pump without being able to edit its
control software. [Set up editor sign-in](https://realtimelogic.com/ba/doc/en/Xedge.html#auth)
and [control access to your apps separately](https://realtimelogic.com/ba/doc/en/Xedge.html#security).
Before deploying firmware, see [how to verify signed packages](https://realtimelogic.com/ba/examples/xedge/readme.html#signed-zip).

### Standalone configuration

Xedge encrypts its settings in `xcfg.bin`. To share this file, devices
must derive the same key. Before changing keys, recover the settings
you need with the original setup. Keep signing keys separately.
See [which devices can read a copy](https://realtimelogic.com/ba/doc/en/Xedge.html#config-encryption).

### Set up PSA in your firmware

Xedge uses a software Trusted Platform Module (TPM) by default.
To use your platform's key store with Platform Security Architecture
(PSA) Crypto, follow the [firmware setup guide](https://realtimelogic.com/ba/doc/en/C/reference/html/PSAHowItWorks.html#psa-xedge-init)
and [build the matching resources](../../build/README.md#psa-resources).

### Xedge hosted in Mako

Xedge uses [Mako's key store](https://realtimelogic.com/ba/doc/en/Mako.html#psa).
Keep the device's root key and the `secret` label in `.preload` unchanged
across updates so Xedge can still [read its encrypted settings](https://realtimelogic.com/ba/doc/en/C/reference/html/PSAHowItWorks.html#psa-xedge-storage).

## Xedge internal data structure

In [`xedge.lua`](.lua/xedge.lua), `xinit` loads the settings and
`appsInit` restores apps in order of startup priority. For the pump
controller, `xcfg.apps.PumpController` holds the saved registration.
While the app runs, `apps.PumpController` gives it a file system, a
shared Lua environment and an `envs` table with one environment per
`.xlua` file. See [what happens when an app starts and stops](https://realtimelogic.com/ba/doc/en/LuaApplications.html#lifecycle).
