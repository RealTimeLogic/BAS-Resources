# ACME HTTP trust configuration

The Automatic Certificate Management Environment (ACME) client
[checks the portal's certificate](https://realtimelogic.com/ba/doc/en/lua/acme.html#http_trust)
before requesting or renewing a device certificate. If your device
already trusts the portal, keep the defaults.

## Import a private CA

For a private certificate authority (CA), follow the
[Mako Server](https://realtimelogic.com/ba/doc/en/Mako.html#opsharkca) or
[Xedge](https://realtimelogic.com/ba/doc/en/Xedge.html#sharkca) instructions.
For a custom host, [load the CA certificate before startup](https://realtimelogic.com/ba/doc/en/lua/acme.html#import-a-private-ca).
The new store replaces the bundled roots.

## Connection factories

See [how to choose connection settings](https://realtimelogic.com/ba/doc/en/lua/acme.html#connection-factories)
for individual clients and reverse connections, or open
[the HTTP module](../src/core/.lua/acme/http.lua).
