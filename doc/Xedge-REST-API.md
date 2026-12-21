# Xedge REST and browser plugin API

Use the [Xedge REST and browser plugin API](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html)
to deploy an app from your own tools or add a settings panel to the editor.
Start with a [read-only check of a running app](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#check-an-app).

<a id="common-request-conventions"></a><a id="xedge-file-api"></a><a id="resource-paths"></a><a id="http-methods"></a><a id="directory-commands"></a><a id="wfs-errors"></a>
<a id="head-rtlappsiopath"></a><a id="get-rtlappsiofile"></a><a id="get-rtlappsiodirectory"></a><a id="put-rtlappsiofile"></a><a id="post-rtlappsiopath"></a><a id="delete-rtlappsiopath"></a>

- [Sign in and send requests](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#common-request-conventions).
- [List folders, read files and save changes](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#xedge-file-api).

<a id="application-configuration-resources"></a><a id="xlua-hot-reload"></a><a id="xedge-command-api"></a><a id="endpoint"></a><a id="built-in-commands"></a><a id="startapp"></a><a id="getconfig"></a><a id="getionames"></a><a id="getappsstat"></a><a id="gethost"></a><a id="getintro"></a><a id="getmac"></a><a id="gettemplate"></a><a id="pn2info"></a><a id="pn2url"></a><a id="run"></a><a id="execlua"></a>

- [Install a ZIP](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#startapp), [change app settings](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#application-configuration-resources)
  or [reload one Lua program](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#xlua-hot-reload).

<a id="acme"></a><a id="credentials"></a><a id="smtp"></a><a id="mailauth"></a><a id="openid"></a><a id="logout"></a><a id="elog"></a>

- [Find a command by task](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#built-in-commands), including
  [certificates](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#acme), [email](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#smtp) and
  [sign-in](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#openid).

<a id="lsplugins"></a><a id="getplugin"></a><a id="plugin-defined-commands"></a><a id="browser-plugin-api"></a><a id="browser-function-contracts"></a>

- [Add a browser plugin](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#browser-plugin-api) or
  [handle a command in Lua](https://realtimelogic.com/ba/doc/en/Xedge-REST-API.html#plugin-defined-commands).

For calls from an app on the device, see the [Xedge Lua API](https://realtimelogic.com/ba/doc/en/Xedge.html#api).
