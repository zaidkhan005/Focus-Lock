# FOCUS LOCK — Research

Research date: 2026-12-24. Current macOS release at that date: macOS 26
(Tahoe). Sources are Apple documentation, Apple Developer Technical Support
(DTS) posts, the WWDC 2025 session on NetworkExtension, project repositories
and product pages. All OS-level statements below are **documented**, not
**tested**: this milestone ran on a Linux VM without macOS hardware or an
Apple Developer account. Nothing in this file claims a capability was tested.

## 1. Method

1. Read Apple's current documentation for Network Extension providers,
   System Extensions, Endpoint Security, entitlements and device management.
2. Read Apple DTS posts on Developer ID distribution of Network Extensions and
   on entitlement approval.
3. Check the WWDC 2025 "Filter and tunnel network traffic with NetworkExtension"
   session for the new URL filter API.
4. Compare open-source and commercial tools in the same problem space.
5. Turn every finding into a feasibility question in MACOS_FEASIBILITY.md.

## 2. macOS enforcement mechanisms

### 2.1 Network Extension content filter (NEFilterDataProvider)

Sources:
- Apple, *Content filter providers*,
  https://developer.apple.com/documentation/networkextension/content-filter-providers
- Apple, *NEFilterDataProvider*,
  https://developer.apple.com/documentation/networkextension/nefilterdataprovider
- Apple, *TN3134: Network Extension provider deployment* (updated 2025-08-19),
  https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment
- Apple DTS, *Exporting a Developer ID Network Extension* (Sep 2023),
  https://developer.apple.com/forums/thread/737894
- Apple Developer Forums 816877 (DTS: no approval process for most NE
  entitlements; available to all paid developers),
  https://developer.apple.com/forums/thread/816877
- WWDC25 session 234, *Filter and tunnel network traffic with NetworkExtension*
  (2025-06-09), https://developer.apple.com/videos/play/wwdc2025/234
- Fleet, *Monitor DNS traffic on macOS*,
  https://fleetdm.com/guides/monitor-dns-traffic-on-macos
- Objective-See, *LuLu* product page,
  https://objective-see.org/products/lulu.html

Findings:

- On macOS, a content filter provider is packaged as a **system extension**
  (minimum macOS 10.15). TN3134 lists no managed/supervised restriction for
  the macOS row. System extensions run in a global context and are independent
  of the logged-in user; app extension providers stop at logout.
- With **Developer ID** distribution, the provider and its container app need
  the Network Extension entitlement with the `-systemextension` variants
  (`content-filter-provider-systemextension`). Apple DTS documents that Xcode
  does not do this re-signing automatically; it is done manually before
  notarization. The entitlement requires a paid Apple Developer account. DTS
  states there is no approval process for NE entitlements.
- Installing or unloading a system extension on an unmanaged Mac shows an
  **interactive authentication dialog that requires administrator
  authorization** (Apple Support, *System extensions in macOS*,
  https://support.apple.com/guide/deployment/system-extensions-in-macos-depa5fb8376f/web).
  On macOS 15 and later the approval lives in System Settings → General →
  Login Items & Extensions.
- The content filter data provider receives **flows** (TCP, UDP, other IP
  protocols). QUIC/HTTP-3 appears as UDP. The provider returns allow or drop
  verdicts; it cannot modify traffic.
- **Hostname coverage is partial.** `NEFilterSocketFlow.remoteHostname` is only
  populated for connections created through Network.framework or
  NSURLSession (Safari/WebKit, Firefox, many native apps). Chromium-based
  browsers often connect by IP address, so only an IP is visible. LuLu's own
  documentation states the same limit: host-name blocking only works for
  Network.framework/NSURLSession connections; Chrome gets IP-based blocking
  only. Some traffic is not routed through Network Extensions at all.
- For WebKit flows the system can show a built-in block page when the provider
  drops the flow. A custom per-site link is mentioned by Apple; how to add a
  custom block-page link is not documented here and needs verification.
- The filter data provider runs in a restricted sandbox that prevents user
  network content from leaving the provider. The standard pattern is: a control
  provider (or the owning app) writes rules to a shared location; the data
  provider reads them read-only. FOCUS LOCK uses a root-owned policy file for
  the same purpose. The control provider is optional on macOS (iOS requires
  both providers).
- **Ambiguity:** NEFilterManager's documentation says content filter
  configurations in product builds can be created only on supervised devices
  unless signed with `get-task-allow`. This text matches Apple's iOS rules.
  TN3134 lists no such restriction for macOS system extensions, and LuLu
  ships a Developer ID content filter used on personally owned Macs. This
  must be confirmed on real hardware before release (open question Q1).
- Content filter filtering is **per host or IP, never per URL path**, unless
  TLS is intercepted. FOCUS LOCK will not install certificates or intercept
  TLS.

### 2.2 Network Extension DNS proxy (NEDNSProxyProvider)

Sources: NEDNSProxyProvider documentation
(https://developer.apple.com/documentation/networkextension/nednsproxyprovider),
TN3134, Fleet DNS monitoring guide.

- macOS: system extension, minimum 10.15, no managed-device restriction listed.
  Entitlement value for Developer ID: `dns-proxy-systemextension`.
- It intercepts DNS traffic; mDNSResponder routes queries through the provider.
- It does not see DNS-over-HTTPS or DNS-over-TLS sent by an app to its own
  resolver, nor direct-IP connections. It is a complement to the content
  filter, not a replacement.

### 2.3 URL filter (new in macOS 26 / iOS 26)

Sources: Apple, *URL filters*,
https://developer.apple.com/documentation/networkextension/url-filters; WWDC25
session 234; TN3134 (2025-08-19 revision adds URL filter); Apple Developer
Forums 815498 (DTS, Feb 2026); Apple Support, *Filter content for Apple
devices*, https://support.apple.com/guide/deployment/filter-content-dep1129ff8d2/web

- App extension, minimum macOS 26.0. No deployment restriction. DTS: "URL
  filters have strong privacy fundamentals and thus have no deployment
  limitations."
- Decisions are made by the system from a URL data set (Bloom filter on
  device, Private Information Retrieval if a remote lookup is needed). The
  developer's code sets up the filter state and does not run on the per-URL
  path.
- It blocks URLs sent via WebKit and URLSession. It is a **deny-list** of
  specific URLs/resources, not an allowlist of domains. It also needs a data
  set (and for large sets, possibly a PIR server), which conflicts with
  offline-only operation for anything beyond a small local set.
- Decision: not used as the primary mechanism. Revisit later as an optional
  extra for blocking specific pages inside an allowed domain on macOS 26+.

### 2.4 Endpoint Security (application control)

Sources: Apple, *Endpoint Security*,
https://developer.apple.com/documentation/endpointsecurity; entitlement page
https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.endpoint-security.client;
Trail of Bits, *Sinter* (2020-08-12),
https://blog.trailofbits.com/2020/08/12/sinter-new-user-mode-security-enforcement-for-macos/

- The `com.apple.developer.endpoint-security.client` entitlement is
  **restricted**: it must be requested from and granted by Apple. Trail of
  Bits reported a six-week approval time for a security vendor. The client
  must also run as root and have Full Disk Access.
- ES can authorize pending events (for example process execution) and is the
  supported way to prevent an application from launching.
- Because the entitlement is granted case by case and is intended for security
  vendors, FOCUS LOCK cannot depend on it. Official builds will use launch
  monitoring plus termination, and will state that launch prevention is not
  available without ES.
- `eslogger` (shipped with macOS) can provide ES event notifications when run
  as root with Full Disk Access, but it is a notification client, not an
  authorization gate. It is not used.

### 2.5 System extensions, LaunchDaemons and privileged helpers

Sources: Apple Support (system extensions in macOS), TN3134, NEFilterManager
documentation, WWDC25 session 234.

- A root **LaunchDaemon** is the documented way to run a privileged background
  service for all users (plist in `/Library/LaunchDaemons`, `UserName root`,
  `MachServices`). Uninstalling or stopping it requires administrator rights.
- Admin authorization is required to load/unload an unmanaged system extension
  and to change LaunchDaemon plists. A **standard (non-administrator) user**
  cannot do these things. This is the basis of Maximum Lock: the daily account
  is a standard user; administrator credentials live in a separate account.
- MDM can pre-approve system extensions and prevent users from approving
  others (`NonRemovableFromUISystemExtensions`, `Allow User Overrides`,
  `Allowed Team Identifiers`, etc. — Apple, *SystemExtensions* device
  management payload, https://developer.apple.com/documentation/devicemanagement/systemextensions).
  These keys require a managed device (MDM enrolment) and are an optional
  strength increase, not a requirement. A root user can still remove
  extensions with `systemextensionsctl`.
- FOCUS LOCK will not use hidden persistence, credential theft or deceptive
  installers. Everything is visible in System Settings and removable by an
  administrator.

### 2.6 Screen Time APIs (FamilyControls / DeviceActivity / ManagedSettings)

Source: TN3134 (content filter with Screen Time APIs), Apple entitlement page
`com.apple.developer.family-controls`.

- Content filtering through Screen Time APIs is documented for iOS **child**
  devices and requires the Family Controls entitlement (requested from Apple
  before distribution).
- Third-party self-control use of Screen Time APIs on macOS for an adult's own
  account is not established in the sources reviewed. Treat as **unresolved**
  (Q2) and do not depend on it.

### 2.7 Configuration profiles and managed preferences

Sources: Apple, *Configuration Profile Reference* (parental controls,
webcontent-filter payload; the web content filter payload is described for
supervised devices; `com.apple.familycontrols.contentfilter` for macOS
parental controls).

- Profiles can restrict web content and applications, but installing or
  removing a profile on an unmanaged Mac requires administrator approval in
  System Settings. Some restrictions (non-removable profiles, web content
  filter on macOS) are documented as requiring supervision/MDM.
- Usable only as an optional extra for Maximum Lock on a supervised or
  MDM-managed Mac, installed by the owner with administrator rights. Not
  required for Standard Strict.

### 2.8 Time

- macOS provides a monotonic clock (`CLOCK_MONOTONIC`) that continues while
  the system sleeps, and `kern.bootsessionuuid` changes at each boot. Neither
  survives a reboot or is trusted across one.
- Changing the system clock in System Settings requires administrator
  authentication; an administrator can also run `sudo date`. Admin-level clock
  changes are inside the Standard Strict trust boundary for offline recovery
  (documented in THREAT_MODEL.md and ADR-0003).

## 3. Network filtering capability matrix

What FOCUS LOCK can and cannot control. "Host" means the host name of a
connection; "URL" means the path or query inside an HTTPS request.

| Target | Control | How | Limits |
| --- | --- | --- | --- |
| HTTPS websites | Yes, by host | Content filter (WebKit/NSURLSession hostnames) + default deny | Chromium hostnames usually unavailable; IP-only connections blocked unless an IP allow rule matches |
| Plain HTTP websites | Yes, by host | Same | Same |
| Domain names / subdomains / wildcards | Yes | Core rule engine | Wildcard `*.example.com` excludes the apex by design |
| Redirects to other domains | Yes | Every new flow is decided again | A redirect to an allowed domain is allowed (as configured) |
| CDN dependencies | Yes, explicitly | Dependency discovery suggests; user approves | No automatic approval; CDN hostnames not reported by Chromium are only seen as IPs |
| Video streaming | Yes, by host | Content filter + DNS proxy | Same hostname limits; DRM/streaming protocols are not inspected |
| Authentication services / OAuth | Yes, by host | Same | Third-party login domains must be approved after dependency discovery |
| APIs / WebSockets | Yes, by host | Flow-level decisions | WebSocket upgrade is a normal TCP flow |
| QUIC / HTTP-3 | Yes, at flow level | UDP flow decision; hostname often unavailable | Without hostname default deny blocks QUIC; browser falls back to TCP/HTTPS |
| DNS over HTTPS / DNS over TLS by apps | No | — | DNS proxy sees only system DNS. Content filter still sees the resulting flow (with hostname only for NSURLSession/Network.framework apps) |
| IPv4 / IPv6 | Yes | Flows include both | Hostname coverage as above |
| Direct IP connections | Only by IP rule | Exact IP allow/deny rules | No host-based decision when the hostname is unknown |
| VPNs | Not blockable | — | A user who can create a VPN can route traffic around local filters unless the VPN itself is prevented (admin/MDM) |
| Proxies | Not blockable | — | Same: a local proxy app or system proxy configured by an admin changes what the filter sees; NOTE: system proxy traffic still passes the filter as flows, but an allowed proxy app could carry arbitrary destinations |
| Alternate browsers | Yes, partially | App allowlist terminates/block; filter decision by host where available | Without hostname, default deny blocks Chromium; Safari/Firefox (Network.framework) report hostnames |
| Localhost services | Always allowed | Loopback exempt | Local apps are controlled by the application allowlist, not the network filter |

Rule of thumb: FOCUS LOCK is a **host-level allowlist**. Exact URL-path control
requires TLS interception, which FOCUS LOCK deliberately does not do.

## 4. Open-source and existing projects

| Project | Licence | Model | Strengths | Weaknesses / relevance |
| --- | --- | --- | --- | --- |
| SelfControl | GPL-3.0 (GitHub) | Open-source Mac blocker; the project site says blocking survives restart or deleting the app | Well known, simple | Hosts-file style blocking is documented as its approach; an administrator can edit the hosts file. Reference for UX; not for enforcement |
| LuLu | GPL-3.0 | Open-source macOS firewall as a Network Extension content filter (system extension, `content-filter-provider-systemextension`) | Actively maintained; proves Developer ID content filter on personal Macs; current code is a reference for entitlement and filter setup | Firewall (per-process prompts), not allowlist/scheduling; hostname limits documented by the vendor |
| Little Snitch | Proprietary | Commercial firewall (v7 released 2026-12-07; one-time 59 EUR/USD) | Strong UX, deep network view | Proprietary, paid; cannot reuse. Confirms demand |
| NextDNS | Proprietary service | Cloud DNS filtering with client profiles | Easy, cross-device | Cloud dependency, free tier limited (300k queries/month per third-party source), paid Pro; conflicts with offline-first and privacy principles |
| Pi-hole | EUPL-1.2 (third-party comparison) | Self-hosted DNS sinkhole on Linux | Free, network-wide | Separate hardware; DNS-only; not an app control; EUPL is not compatible with GPL-3.0 for direct code reuse |
| AdGuard Home | GPL-3.0 | Self-hosted DNS server/filter | Free, local | Network-level DNS only; separate server; no strict-session or app control |
| macOS Screen Time (built in) | Proprietary OS feature | Parental controls / downtime | Built in | Not third-party controllable on macOS for adults (Q2); not auditable or scriptable in the way FOCUS LOCK needs |
| OpenSnitch / Portmaster | GPL-3.0 | App firewalls (Linux; Portmaster also Windows) | Reference for UX | Not macOS |

Reuse decision: no third-party code is reused. LuLu informs the entitlement
and filter approach; SQLite (public domain) is vendored. All other code is new
under GPL-3.0-or-later.

## 5. Unresolved questions

- **Q1.** Does `NEFilterManager` create a content filter configuration without
  supervision on a personally owned Mac when signed with Developer ID and
  `content-filter-provider-systemextension`? (TN3134 says the macOS row has no
  restriction; NEFilterManager docs contain a supervised-only sentence that
  reads as iOS-specific. Must be tested on hardware.)
- **Q2.** Is the Family Controls entitlement usable for third-party
  self-control on macOS? Not pursued.
- **Q3.** Does a root LaunchDaemon have access to `NSWorkspace.shared` for
  application termination in all configurations (including FileVault boot and
  fast user switching)? Must be tested.
- **Q4.** Can a custom block-page link be added in WebKit through
  NEFilterDataProvider? Apple's doc says a link can be added; the exact API
  path must be verified.
- **Q5.** Does `CLOCK_MONOTONIC` include sleep time on Apple Silicon macOS 26?
  Documented behavior on macOS: yes; verify with a measurement on an M2.
- **Q6.** Will Apple grant the Endpoint Security entitlement to an open-source
  self-control project? Assume no for official builds.
- **Q7.** How does a standard-account user disable a content filter from
  System Settings → Network → Filters (if listed)? Needs hardware testing; the
  daemon will report filter health every few seconds and log changes.

## 6. Performance expectations (to be measured)

No performance numbers have been measured yet. Targets for the MacBook Air M2
(8 GB RAM) are in ROADMAP.md section M7. Measurement must state hardware, macOS
version and method; fabricated numbers are not acceptable.
