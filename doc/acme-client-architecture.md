# ACME client architecture

Mako Server and Xedge can renew a device's Transport Layer Security
(TLS) certificate without a technician visiting the site. Both use the
same Lua client for the Automatic Certificate Management Environment
(ACME) protocol.

| If you want to | Start here |
| --- | --- |
| Set up certificates on a server | [Mako Server settings and examples](https://realtimelogic.com/ba/doc/en/Mako.html#opacme) |
| Set up certificates from a browser | [Xedge certificate settings](https://realtimelogic.com/ba/doc/en/Xedge.html#cert) |
| Add certificate management to your own Barracuda App Server (BAS) application | [Choose an ACME example](https://realtimelogic.com/ba/doc/en/lua/acme.html#examples) |

<a id="source-references"></a>

## Module responsibilities

To trace a renewal through the source, start in `runtime.lua`. For the
public interfaces, see the [module guide](https://realtimelogic.com/ba/doc/en/lua/acme.html#modules).
The four public modules and two private helpers live in
[`src/core/.lua/acme`](../src/core/.lua/acme/).

| File | What to look for |
| --- | --- |
| [`runtime.lua`](../src/core/.lua/acme/runtime.lua) | `create()` sets up the runtime, which handles startup and retries. Its manager takes care of saved profiles, installation and renewal. Use `createManager()` for the manager alone. |
| [`engine.lua`](../src/core/.lua/acme/engine.lua) | Account setup, signed orders, certificate requests, revocation, renewal information and HTTP-01 validation. |
| [`dns.lua`](../src/core/.lua/acme/dns.lua) | SharkTrust registration, reverse connections and automatic or manual validation through the Domain Name System (DNS). See [how the device proves its identity](acme-tokengen.md). |
| [`http.lua`](../src/core/.lua/acme/http.lua) | Outgoing requests, connection errors and [trust settings for a private certificate authority](https://realtimelogic.com/ba/doc/en/lua/acme.html#import-a-private-ca). |
| [`_util.lua`](../src/core/.lua/acme/_util.lua) | Shared key, identity, error and callback helpers. |
| [`_server.lua`](../src/core/.lua/acme/_server.lua) | Builds a SharkSSL server context and updates the existing HTTPS listeners. You can [supply your own installer](https://realtimelogic.com/ba/doc/en/lua/acme.html#installer_callback). |

## Module interactions

The host supplies the settings and writable storage. This lets the client
reuse its registration and certificates after a restart. The engine calls
[the selected challenge adapter](https://realtimelogic.com/ba/doc/en/lua/acme.html#engine_challenge)
to prove that you control the domain and remove the temporary proof afterward.

<details>
<summary>See how the six Lua modules work together</summary>

```mermaid
flowchart TD
    Host["Mako / Xedge / custom host"] --> Runtime["runtime.lua: runtime object"]
    Runtime --> Manager["runtime.lua: certificate manager"]
    Runtime --> DNS["dns.lua: registration and challenge adapters"]
    Manager --> Engine["engine.lua: ACME engine"]
    Manager --> Installer["_server.lua or supplied installer"]
    Engine --> Challenge["Selected challenge adapter"]
    Challenge --> HTTP01["HTTP-01: engine.lua"]
    Challenge --> DNS
    DNS --> HTTP["http.lua"]
    DNS --> Operator["Manual DNS operator"]
    Engine --> HTTP
    Installer --> TLS["BAS HTTPS listeners"]
    Manager --> Util["_util.lua"]
    Runtime --> Util
    DNS --> Util
    Engine --> Util
    Runtime --> Storage["Writable JSON state"]
    Manager --> Storage
    HTTP --> Util
    HTTP --> Transport["httpc: trusted HTTPS"]
    Transport --> Portal["SharkTrust portal"]
    Transport --> CA["ACME certificate authority"]
```

</details>

## Startup and saved state

[Mako](../src/mako/.config) and [Xedge](../src/xedge/.lua/xedge.lua) load the
protocol and storage code when they need it. In a custom host,
[`Runtime.create()`](https://realtimelogic.com/ba/doc/en/lua/acme.html#runtime_create)
sets up the client. Call [`runtime:start()`](https://realtimelogic.com/ba/doc/en/lua/acme.html#runtime_start)
once storage, networking, name resolution and the clock are ready.
The client needs the correct time to check certificate validity.

With SharkTrust, the client registers the device or confirms its saved
registration. It gets the device's local address from the connection
to the portal. The manager installs saved certificates first, replaces
missing or expired ones and schedules the next renewal.

<details>
<summary>Follow startup for HTTP-01 or DNS-01 with and without SharkTrust</summary>

```mermaid
flowchart TD
    A["Host: Runtime.create(options)"] --> B["runtime:start()"]
    B --> C["startAttempt()"]
    C --> D{"SharkTrust configured?"}
    D -->|No| M["manager:configure() then manager:load()"]
    D -->|Yes| E["challenge:load()"]
    E --> F{"Completed registration saved?"}
    F -->|No| G["challenge:enroll(): save or reuse pending credential"]
    G --> H["client:enroll(): portal Register"]
    H --> I["Save assigned name and credential"]
    I --> J["activateReverse()"]
    J --> M
    F -->|Yes| K["Configure manager; load certificates; activateReverse()"]
    K --> L["challenge:resume(): client:isRegistered()"]
    L -->|Registration accepted or usable warning| N["manager:start()"]
    L -->|Unauthorized or missing device| G
    L -->|Retryable failure| R["Startup retry timer"]
    M --> N
    N --> O["prepare(): issue missing or expired certificates"]
    O --> P["Install profile / commit service selection"]
    P --> Q["scheduleTimer(); mark runtime started"]
    R --> C
```

</details>

### Where the client saves your settings

| Default path | What it holds |
| --- | --- |
| `acme/active.json` | The selected service and its ACME directory address. |
| `acme/services/<serviceId>.json` | The account, certificates, keys or key references and renewal dates. A hash of the directory address keeps staging and production profiles separate. |
| `acme/sharktrust.json` | Mako's device registration and account recovery data. Xedge uses its encrypted configuration store instead. |

`writeJson()` writes a temporary copy before replacing each file. If
the main file is missing or corrupt, `readJson()` tries the backup.
Keep this storage private.
See [persistent state and upgrades](https://realtimelogic.com/ba/doc/en/lua/acme.html#storage)
before moving a device to a new installation.

To restore a key, a software Trusted Platform Module (TPM) needs the
original secrets, name and options. With Platform Security Architecture
(PSA) Crypto, preserve the provider's keys too. A saved name alone
can't restore a deleted key. See [keeping keys across restarts](https://realtimelogic.com/ba/doc/en/C/reference/html/PSAIntegration.html#psa-persistence)
and [Xedge configuration encryption](https://realtimelogic.com/ba/doc/en/Xedge.html#config-encryption).

## Issuing or renewing a certificate

The manager calls `engine:certificate()` and gets a [job handle](https://realtimelogic.com/ba/doc/en/lua/acme.html#engine_job)
right away. The engine processes jobs one at a time and reports the
result through a callback. With HTTP-01 or DNS-01, each domain gets its
[own certificate](https://realtimelogic.com/ba/doc/en/lua/acme.html#limits).

How can the certificate authority (CA) verify that you control the domain?

- [HTTP-01](https://realtimelogic.com/ba/doc/en/lua/acme.html#http-example) works when the CA can reach the device on port 80 to read a temporary proof.
- [Automatic DNS-01](https://realtimelogic.com/ba/doc/en/lua/acme.html#dns-example) works behind a firewall without opening an inbound port. SharkTrust publishes a text record and the client waits 30 seconds by default for the change to spread.
- [Manual DNS-01](https://realtimelogic.com/ba/doc/en/lua/acme.html#dns_manual) lets you use your own DNS provider. Publish the record yourself and call `continue()` when it's available.

The sequence below shows where the engine creates a certificate
signing request (CSR) and checks for ACME Renewal Information (ARI).

<details>
<summary>Trace an order from the first request through installation</summary>

```mermaid
sequenceDiagram
    participant M as runtime.lua manager
    participant E as engine.lua
    participant C as ACME authority
    participant A as Challenge adapter
    participant S as Writable storage
    participant I as Certificate installer
    M->>E: issue() calls engine:certificate()
    E->>E: Queue job, resume coroutine, certificateFlow()
    E->>C: Fetch directory, register or reuse account
    E->>C: Signed newOrder, fetch authorization
    E->>A: present(context, callback)
    A-->>E: Challenge ready
    E->>C: Trigger challenge, poll validation
    E->>A: cleanup(context, callback)
    A-->>E: Cleanup result
    E->>E: Create or reuse key, create CSR
    E->>C: Finalize order, poll order, download certificate
    E-->>M: Certificate, key, account, ARI identifier
    M->>E: refreshRenewal() calls renewalInfo()
    E->>C: Fetch ARI when available
    E-->>M: Suggested window or error
    M->>M: Select renewal date or fallback
    M->>S: saveProfile()
    M->>I: installProfile()
    I-->>M: Installation result
    M->>M: Schedule next check
```

</details>

## SharkCA private enrollment

SharkCA can issue one certificate for a device's `.local` name, its
local IPv4 address or both, without publishing a public DNS record.
Choose [Mako's SharkCA settings](https://realtimelogic.com/ba/doc/en/Mako.html#opsharkca),
[Xedge's Use SharkCA option](https://realtimelogic.com/ba/doc/en/Xedge.html#sharkca)
or the [Lua configuration](https://realtimelogic.com/ba/doc/en/lua/acme.html#sharkca_configuration).

If the device moves to a new address, the manager queues a replacement
for its `$device` certificate. The old certificate stays installed while
the client retries, but it won't cover the new address. If the portal
didn't confirm the [address update](https://realtimelogic.com/ba/doc/en/lua/acme.html#runtime_setipaddress),
your application must retry that update.

For a named device, the host uses multicast DNS (mDNS) to answer local
name lookups. Mako creates the responder on [registration event 13](https://realtimelogic.com/ba/doc/en/lua/acme.html#notifications).
Xedge shows **Use SharkCA** when the host provides `ba.createmdns`.

## Renewal scheduling

If the CA suggests a renewal window that ends by the expiration date,
the manager picks a time within it and saves it across restarts until
the window changes. Otherwise it uses the [certificate lifetime](#short-lived-certificate-renewal)
to pick a date.

One timer tracks the active profile. The manager processes due renewals
before checking for new windows. If one renewal fails, the manager
continues with the other domains. The existing certificate stays in
place, although clients may reject it after it expires.

<details>
<summary>See how the manager schedules its next check</summary>

```mermaid
flowchart TD
    T["Timer fires"] --> C["scheduledCheck()"]
    C --> B{"Manager busy or inactive?"}
    B -->|Yes| S["scheduleTimer()"]
    B -->|No| D["Collect due renewals and ARI refreshes"]
    D --> R["Due renewals: renewAllowed() then issue()"]
    R --> A["Background checks: refreshRenewal()"]
    A --> F["finish(): installProfile()"]
    F --> E{"Outcome"}
    E -->|Temporary and retryable| X["retryAt: 30s doubling to 300s"]
    E -->|Other reported error| Y["retryAt: 6 hours"]
    E -->|Policy deferred renewal| Z["retryAt: 1 hour"]
    E -->|Success| N["Reset backoff; use certificate due dates"]
    X --> S
    Y --> S
    Z --> S
    N --> S
    S -->|A date exists and manager is started| T
```

</details>

## Life cycle management

If the network drops during startup, the runtime retries while it stays
open, so the device can recover without a reboot.
Check `retryPending` in [`runtime:status()`](https://realtimelogic.com/ba/doc/en/lua/acme.html#runtime_status)
to see whether another attempt is scheduled.

| What happened | When the client tries again |
| --- | --- |
| Temporary, retryable startup or renewal error | After 30 seconds, doubling the delay up to five minutes. |
| Other startup error, including a name already in use | After one hour. |
| Other scheduled renewal error | After six hours. |
| Your renewal policy deferred a certificate | After one hour. |

### Startup and enrollment recovery

Before deployment, check that the SharkTrustX portal supports
[enrollment recovery](https://realtimelogic.com/ba/doc/en/lua/acme.html#sharktrust_enrollment).
The client saves a credential before it registers. If the reply gets
lost, it reuses that credential to recover the same registration.

If a factory reset removes the credential, a request for the same
name can return `name_unavailable`. The original registration stays
intact. Ask the portal administrator to check who owns the name.

### Lifecycle boundaries

Retries start after an operation reports a failure. A manual challenge
or a callback that hasn't finished can keep the operation waiting.
A custom installer or challenge adapter must call its completion
callback. Follow the [application lifecycle guide](https://realtimelogic.com/ba/doc/en/lua/acme.html#lifecycle)
to close the runtime when the application stops.

## Certificate lifetime and account recovery

### Short-lived certificate renewal

Without a usable renewal window, the manager renews about one third
of a certificate's lifetime before it expires, up to the configured
lead time (22 days by default). For example, a six-day certificate is
due around day four. A 90-day certificate is due around day 68.

The manager saves a small random adjustment once per certificate.
If a renewal information request fails, it keeps the earlier of the
saved date and the fallback date and checks again in six hours.
See [renewal settings](https://realtimelogic.com/ba/doc/en/lua/acme.html#manager_configure)
and [certificate records](https://realtimelogic.com/ba/doc/en/lua/acme.html#certificate_record).

### Account recovery after certificate-cache deletion

New accounts and elliptic curve certificates default to P-384. The client
uses a separate key for each purpose. See [why BAS uses two keys](https://realtimelogic.com/ba/doc/en/lua/acme.html#account-and-certificate-keys).
The client signs with ES384 for P-384 accounts and ES256 for existing
P-256 accounts. It uses SHA-256 for the ACME key thumbprint on either curve.
Update SharkCA before deploying clients that create P-384 accounts.

Keep the [registration store](https://realtimelogic.com/ba/doc/en/lua/acme.html#dns-store)
when clearing a certificate cache. SharkTrustX and SharkCA save the
account key or its TPM reference there for each service. If the service
profile is missing, the runtime can use that saved identity to request
a new certificate. It still needs access to the original key.
