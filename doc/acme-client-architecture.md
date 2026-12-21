# ACME Client Architecture

This client obtains, installs, and renews Transport Layer Security (TLS) certificates using the Automatic Certificate Management Environment (ACME) protocol. Mako Server and Xedge supply configuration, writable storage, and host lifecycle hooks. The shared Lua implementation manages certificate issuance and renewal.

This specification defines the six-module implementation in `src/core/.lua/acme`, its control flow, persistent state, and lifecycle responsibilities. See the BAS ACME reference for public contracts and [HTTP trust configuration](acme-http.md) for private CA imports.

See also [ACME Token Generator Design](acme-tokengen.md)

## Module responsibilities

| Module | Responsibility |
| --- | --- |
| [http.lua](../src/core/.lua/acme/http.lua) | Shared HTTP factory and certificate-store selection. Supplies the same trust defaults to ACME, SharkTrust requests and reverse connections; explicit connection contexts override the default. |
| [runtime.lua](../src/core/.lua/acme/runtime.lua) | Composes the client through `create()`. Also contains the certificate manager exposed by `createManager()`: configuration, stored service profiles, certificate installation, renewal dates, timers, retries, and service switching. The runtime owns startup retry; the manager owns scheduled renewal retry. |
| [engine.lua](../src/core/.lua/acme/engine.lua) | Executes ACME transactions: directory discovery, account registration, signed requests, orders, challenge validation, certificate requests/downloads, revocation, and ACME Renewal Information (ARI). Serializes certificate jobs and manages software or Trusted Platform Module (TPM) keys. Contains the HTTP-01 challenge adapter. |
| [dns.lua](../src/core/.lua/acme/dns.lua) | Contains three related components. `createClient()` implements authenticated SharkTrust portal operations and optional reverse connections. `createSharkTrust()` adds persisted registration and automatic DNS-01 challenge handling. `createManual()` waits for an operator to publish a DNS record. `identity()` obtains the portal identity/proof configuration. |
| [_util.lua](../src/core/.lua/acme/_util.lua) | Private shared functions for trusted HTTP requests, error classification, protected callback invocation, service identity, table copying, and JSON file replacement/recovery. It reports transport errors; it does not schedule retries itself. |
| [_server.lua](../src/core/.lua/acme/_server.lua) | Private default certificate installer. Converts certificate/key records into SharkSSL certificates, builds a server TLS context, and updates existing IPv4/IPv6 HTTPS listeners. Resolves named TPM keys before installation. Custom hosts can supply their own installer. |

## Module Interactions

Arrows indicate calls or dependency use. The two objects inside `runtime.lua` have different lifecycle responsibilities.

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
    DNS --> Portal["SharkTrust portal"]
    DNS --> Operator["Manual DNS operator"]
    Engine --> CA["ACME certificate authority"]
    Installer --> TLS["BAS HTTPS listeners"]
    Manager --> Util["_util.lua"]
    Runtime --> Util
    DNS --> Util
    Engine --> Util
    Util --> Storage["Writable JSON state"]
    Util --> Transport["httpc: trusted HTTPS"]
```

The engine knows the narrow challenge interface: a type plus `present()` and `cleanup()` callbacks. It does not need to know whether a DNS record is installed through SharkTrust or by a person. HTTP-01 temporarily serves the challenge token under `/.well-known/acme-challenge/`.

Each configured domain has its own certificate record and issuance job. This code creates a single-domain order for each job, rather than combining the configured domains into one multi-domain order. In the normal SharkTrust runtime path, the portal-assigned name becomes the manager's domain list.

## Startup and saved state

Mako's startup adapter requires `ba.createmdns` for named SharkCA configurations.
On registration event 13, it creates a responder using the assigned `.local`
name without the suffix. Repeated notifications reuse the responder; a changed
assignment replaces it. Mako closes it on shutdown. IP-only SharkCA and public-CA
configurations do not create a responder. This ownership stays in `src/mako/.config`;
the shared ACME runtime does not depend on mDNS. Local setup failures are logged.

`Runtime.create()` constructs the engine, selected challenge adapter, and manager. It does not start certificate work. `runtime:start()` activates the startup flow.

Without SharkTrust, the runtime configures and loads the manager directly. With SharkTrust, it first loads the device registration, enrolls if necessary, or confirms the saved registration. Confirmation also refreshes the device's local IP address, obtained from a connection to the portal, not the browser connection. An optional reverse connection is configured before manager startup.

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

The diagram shows the main successful paths and registration recovery. Other failures return through `startAttempt()`'s `done()` callback, which schedules another attempt while the runtime remains open. Error classification selects the retry delay; see [Life Cycle Management](#life-cycle-management).

The manager loads and installs a saved active profile before preparing replacements. Valid certificates can be reused. Certificates whose renewal date has arrived but which have not expired are picked up by the scheduler after startup. A different ACME directory uses a separate profile and requires an explicit rebuild through the service-switching path.

Default state is stored beneath the selected writable I/O root:

| Path | Contents |
| --- | --- |
| `acme/active.json` | Identifies the active service profile and ACME directory. |
| `acme/services/<serviceId>.json` | Account, certificate records, keys or TPM descriptors, and renewal metadata. The service ID is a hash of the ACME directory URL, separating production and staging profiles. |
| `acme/sharktrust.json` | Default registration store: portal identity, assigned name, device identifier, and credential. A supplied store can replace this; Xedge uses its configuration store. |

`_util.writeJson()` writes a temporary file and replaces the main file using a backup. `_util.readJson()` can recover from that backup. This is file replacement/recovery logic, not a database transaction across all state files and listener updates.

Software keys are stored with the profile. TPM descriptors retain a key name
and creation options, not private-key material. softTPM can recreate its key
from the original secrets, name, and options. PSA instead locates a randomly
generated persistent key in the provider; the descriptor cannot recover an
erased key. The engine currently calls `createkey` when restoring a descriptor
whose key is absent. With PSA, this can create a different identity, requiring
explicit recovery or re-enrollment rather than transparent account restoration.
Retain provider storage together with profiles and registration state.

New accounts and elliptic curve certificates default to P-384. The client
uses a separate key for each purpose. See [why BAS uses two keys](https://realtimelogic.com/ba/doc/en/lua/acme.html#account-and-certificate-keys).
The client signs with ES384 for P-384 accounts and ES256 for existing
P-256 accounts. It uses SHA-256 for the ACME key thumbprint on either curve.
Update SharkCA before deploying clients that create P-384 accounts.

Certificate keys support ECC, or software RSA when
the native PEM key APIs are enabled. PSA builds must use ECC (P-256 or P-384).
Existing certificate keys are reused on renewal. See the
[TPM integration guide](https://realtimelogic.com/ba/doc/en/C/reference/html/PSAIntegration.html#psa-persistence).

Standalone Xedge stores registration and settings in AES-GCM-encrypted
`xcfg.bin`. Its configuration key remains global by design: softTPM uses
`SHA256(gpkey)`, while PSA uses
`SHA256(ba.tpm.globalkey("xedge.config",64))`. Sharing the file between PSA
devices requires the same OEM-provisioned global root value and matching
derivation settings. Provisioning two independent device-specific roots keeps
the same Lua code but makes configuration device-specific. An OEM can also
choose `uniquekey`; Xedge hosted in Mako already uses that policy. Switching
backends or moving from the older PSA PBKDF2 profile to SP 800-108 requires
configuration migration or reset; there is no
software-decryption fallback. A copied configuration does not transfer PSA
signing keys.

## Issuing or renewing a certificate

The manager's `issue()` calls `engine:certificate()`. The engine returns a job handle, queues the job if another certificate job is active, and reports completion through a callback. Accepting a job does not mean a certificate has been obtained.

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

A Certificate Signing Request (CSR) binds the requested name to the certificate key. ACME requests are signed with the account key and a server nonce. The engine retries a bad nonce once within the signed request. If an order reports that the account no longer exists, it registers again and retries that order once.

The low-level engine also accepts an optional `request.identifiers` array of `{type="dns"|"ip", value=string}` tables and generates matching typed CSR SANs. Without it, the existing single-DNS-name behavior is unchanged. It visits every authorization; already-valid authorizations skip the challenge exchange. `request.domain` remains the stable key/job label when explicit identifiers are supplied.

`engine:prepareAccount(account)` creates a P-384 account key or restores the existing P-384 or P-256 account key in the caller's table and returns its public JWK thumbprint synchronously. A custom integration must save that table before enrollment; the method performs no networking or persistence.

## SharkCA private enrollment

SharkTrust Private CA issues private ECC certificates for a device's `.local` name, local IPv4 address, or both. It uses the existing enrollment proof and standard ACME account signatures without publishing DNS records. Mako selects it with `acme.sharkca`; direct runtime callers use `config.sharkca`. Neither email nor terms acceptance is used or sent. The Mako and Lua ACME references in BAS document the configuration.

The runtime derives the ACME directory from the selected portal, persists a distinct account key, and verifies `sharkca-v1` capabilities before enrolling or resuming. Registration binds the account thumbprint and directory to the permitted identifiers. Returned profile, account association and identifiers are checked before persistence/issuance. The engine requires already-valid authorizations covering exactly those identifiers; it does not fall back to DNS or HTTP challenges. Missing explicit credentials use the compiled identity, with an optional portal-address override.

The manager uses one stable `$device` record and its saved key for named and IP-only certificates. `setIpAddress()` and `isRegistered()` persist the portal's current identifiers and queue replacement when they change. Manager jobs remain serialized; a result whose identifiers were superseded cannot replace the current record. Queued updates resume after the active operation completes. Replacement failures retain the installed certificate and schedule retry. The host must retry a portal update rejected as busy or failed before acknowledgement. An old IP certificate does not validate a new address.

Mako's optional `caFile` imports PEM roots from home I/O through `acme/http.setCertStore()`. Omission retains normal bundled trust, suitable for a portal with a publicly trusted HTTPS certificate. Supplied roots replace shared ACME trust. This trust setting is independent of the private root that browsers need for device certificates. Xedge's Use SharkCA option is exposed only when ba.createmdns is present. The administrator selects the mode independently of embedded or custom credentials. Its optional PEM root is saved in Xedge configuration and passed as a per-runtime HTTP context, without changing global ACME trust or other HTTP clients. Xedge owns its named registration's mDNS responder and closes it when reconfiguring or unloading; IP-only registration does not create one.

Certificate jobs use coroutines so challenge adapters can complete asynchronously. The automatic DNS adapter sets the TXT record through the portal, waits for its propagation delay (30 seconds by default), then completes `present()`. The manual adapter waits until the operator calls `continue()`; there is no automatic publication or deadline for that wait.

The engine cleans up challenges after validation and on failure/cancellation paths. An individual job can fail. The manager or runtime, rather than the engine's job queue, decides whether to attempt issuance again later.

## Renewal scheduling

When ARI provides a suggested window ending no later than certificate expiration, the manager chooses a random renewal time within it. The saved selection stays unchanged across checks and restarts until the CA changes the window. A selected time in the past is due immediately. Another ARI check uses the server's retry interval, clamped to 60 seconds through one day.

Without usable ARI, the manager calculates a lifetime-aware fallback with a small random offset, as described below. It saves that fallback once per certificate. An ARI failure selects the earlier of the existing renewal time and the fallback, then schedules another ARI check six hours later. Expired certificates, or certificates whose expiry cannot be determined, are due immediately and are not sent to ARI.

The certificate record retains optional numeric `fallbackAt`, `windowStart` and `windowEnd` fields in Unix seconds. Older records acquire these fields when needed; no state version change is required. Replacement certificates start with new scheduling metadata.

One timer covers the active profile. It selects the earliest renewal, expiration or ARI check unless a retry delay is already pending. Long delays are split by capping the timer duration and checking the due dates again when it fires. Each scheduled pass processes due renewals before background ARI refreshes; a failed domain does not prevent another due domain from proceeding.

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

The last installed certificate set remains in service while an issuance attempt fails. The default installer does not replace it with a self-signed default merely because the managed certificate has expired or because the record list is empty. Successful replacement records are converted into a new TLS context before listeners are updated. Serving an existing certificate does not guarantee that it is still valid or trusted by clients.

## Life Cycle Management

The runtime retries reported operational failures without an attempt limit while it remains open. Error classification determines the delay between attempts. Successful certificate issuance requires valid configuration, writable storage, and completion of the required network and callback operations.

### Startup and enrollment recovery

The runtime schedules another startup attempt after every reported
failure while it remains open. Temporary, retryable failures use exponential
backoff from 30 seconds to five minutes. Other failures, including an occupied
exact name, retry once per hour. There is no attempt limit. The initial callback
reports the failed attempt; `retryPending` shows that recovery remains
scheduled. Xedge uses that flag when reporting pending activation.

The DNS adapter saves a pending credential and registration request before
contacting SharkTrustX. On retry or restart, it reuses that credential. The
portal looks up the credential hash under its enrollment lock before allocating
a name. A match in the authenticated zone returns the existing registration;
otherwise it creates the device. The client verifies the returned credential
and saves completed registration. The portal stores only the credential hash; the client retains the credential in its registration store.

Reusing the saved credential recovers a lost enrollment response without allocating duplicate devices.
The portal must support credential-based recovery before the client is deployed. The lower-level client also supports
legacy enrollment without a supplied credential, for which a lost write/read
response remains `enrollment_state_unknown` with `retryable=false`.

If storage is formatted, corrupted beyond recovery, or removed by a factory
reset, a client may no longer possess its old credential. A new credential
requesting an occupied exact name receives `name_unavailable`. It retries hourly;
the old registration is never overwritten automatically. Each authenticated
exact-name conflict triggers an immediate email attempt to the portal's
configured log recipient. The email includes requested and registered device
metadata, reported local IP, and observed peer IP. Same-credential recovery is
not a conflict. Credentials, request proofs, and zone secrets are excluded.
An administrator can investigate and resolve the name conflict. Email delivery
depends on the configured SMTP service; delivery failure is logged.

Scheduled renewal uses these retry intervals: 30 seconds increasing
to five minutes for temporary, retryable errors; six hours for other reported
errors; one hour when renewal policy defers issuance. A failed domain does not
end the scheduled pass: other due domains are processed before installation
and rescheduling. ARI failure uses expiry-based renewal only when it is earlier
than the already selected time.

### Lifecycle Boundaries

Persistent retry means retrying completed failures. It does not guarantee a
certificate regardless of configuration, policy, or an operation that never
completes:

- Explicit stop/close and process exit stop the relevant work.
- Incorrect settings, lost credentials, or unreadable storage may require
  operator correction even though startup continues retrying.
- Manual DNS waits for the operator's `continue()` call.
- A challenge adapter or installer that never calls its completion callback can
  leave work pending. There is no general callback watchdog.
- The engine's default 600-second polling budget counts polling sleep intervals,
  not the entire issuance job or its HTTP/callback waits.
- Scheduling requires a retry date or certificate renewal/ARI date. It is not
  an unconditional scan of all configured names.

## Source References

- [runtime.lua](../src/core/.lua/acme/runtime.lua): `create()`, `createManager()`, `startAttempt()`, `prepare()`, `issue()`, `refreshRenewal()`, `scheduleTimer()`, `scheduledCheck()`.
- [engine.lua](../src/core/.lua/acme/engine.lua): `certificateMain()`, `certificateFlow()`, `waitFor()`, `poll()`, `session:signed()`, `finishJob()`.
- [dns.lua](../src/core/.lua/acme/dns.lua): `enrollmentError()`, `networkAddress()`, registration persistence, `present()`, and the manual adapter.
- [_util.lua](../src/core/.lua/acme/_util.lua): `transportError()`, HTTP request lifecycle, and JSON persistence.
- [_server.lua](../src/core/.lua/acme/_server.lua): certificate conversion and listener replacement.
- [Mako startup](../src/mako/.config) and [Xedge lifecycle](../src/xedge/.lua/xedge.lua): runtime construction, startup, and shutdown.
- [Integration architecture guide](../doc/acme-client-architecture.md): additional packaging and integration context.

## Certificate lifetime and account recovery

### Short-lived certificate renewal

When server renewal information is unavailable, the fallback lead time is the
smaller of the configured `fallbackRenewBefore` (22 days by default) and one
third of the certificate validity period. Random variation uses the capped
lead time and is selected once. The saved fallback uses the original
certificate validity dates and stays stable across checks and restarts.
A six-day certificate renews at roughly
four days; a 90-day certificate retains the ordinary 22-day lead time.

### Account recovery after certificate-cache deletion

SharkTrustX and SharkCA use the same registration-store wrapper in the shared
runtime. It retains account keys or TPM descriptors by service ID before
contacting the portal. The DNS adapter still owns device-registration updates;
the wrapper carries the accounts table through those writes. Public staging
and production identities remain separate. Xedge's existing store callbacks
persist the complete state in encrypted `xcfg.bin`; Mako's default store uses
`acme/sharktrust.json`. No new Xedge-specific persistence branch is required.

An existing service profile supplies the identity on the first updated startup.
Subsequent deletion of that profile restores its account key from registration
storage, then obtains a new certificate. The portal's account-binding check is
unchanged. An account descriptor lost before this migration still requires
separate recovery. Keep the registration store when clearing certificate state.
