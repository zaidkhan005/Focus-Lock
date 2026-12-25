# FOCUS LOCK — macOS Feasibility

Date: 2026-12-24. Status of evidence: **documented from Apple sources**, not
tested on macOS hardware. The core enforcement logic (rules, sessions,
scheduler, deadline recovery) is tested on Linux; see DEVELOPMENT_LOG.md.

Legend for the ten questions from the directive:
Cols = (1) third-party usable, (2) special entitlement, (3) Apple approval,
(4) works on personally owned Mac, (5) supervision/MDM required, (6) admin
credentials needed, (7) survives app closure, (8) survives reboot,
(9) admin can disable, (10) on failure.

## 1. Mechanism matrix

| Mechanism | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| NE content filter (NEFilterDataProvider), sysext | Yes | Yes: `com.apple.developer.networking.networkextension` = `content-filter-provider-systemextension` | No approval per DTS; needs paid developer account for the entitlement | Expected yes (TN3134; LuLu); verify Q1 | No | Yes: admin auth to install/approve; changes need admin | Yes (global context) | Yes: loaded at boot, independent of login | Yes (admin; `systemextensionsctl`, System Settings) | Fail closed on missing policy; health reports unavailable |
| NE DNS proxy (NEDNSProxyProvider), sysext | Yes | Yes: `dns-proxy-systemextension` | No approval per DTS; paid account | Expected yes | No | Admin auth for activation | Yes | Yes | Yes | Health reports unavailable; filter remains |
| NE URL filter (macOS 26+) | Yes | NE entitlement | No approval per DTS | Yes | No | Per app extension install | No: app extension stops at logout | Only after login | Yes | Not used as primary |
| Endpoint Security (prevent launch) | Yes | Yes, **restricted**, requested from Apple | **Yes, manual grant** | Yes if granted | No | Root + Full Disk Access + admin | Yes | Yes | Yes | Not used; approval not guaranteed |
| Process monitor + terminate (LaunchDaemon) | Yes | No | No | Yes | No | Admin auth to install daemon | Yes (root daemon) | Yes (RunAtLoad/KeepAlive) | Yes (admin) | Health degrades; termination only after launch |
| LaunchDaemon (root) | Yes | No | No | Yes | No | Admin to install | Yes | Yes | Yes | `KeepAlive` restarts it; health reports missing service |
| DNS via `/etc/hosts` | Yes | No | No | Yes | No | Admin to edit | Yes | Yes | Yes (admin) | Not used: easily bypassed and not per-app |
| Configuration profile (web content filter / app restrictions) | Yes | No | No | Yes with admin | Some payloads need supervision/MDM | Yes | Yes | Yes | Yes (admin; unmanaged profiles removable by admin) | Optional Maximum Lock extra; not required |
| Screen Time APIs (FamilyControls) | Unclear on macOS for self-use (Q2) | Yes: Family Controls | Yes (request before distribution) | iOS child devices documented | Child/family setup | Yes | n/a | n/a | n/a | Not used |
| Application firewall (NEFilterManager grade `.firewall`) | Yes | NE entitlement | No | Yes | No | Admin | Yes | Yes | Yes | Alternative grade; default deny per-connection requires user prompting; not suited to silent allowlist |

## 2. What can genuinely be enforced on an ordinary personally owned Mac (Standard Strict)

Without device supervision, MDM or a separate account, the strongest
legitimate stack is:

1. **Root LaunchDaemon** (`com.focuslock.daemon`) owns the SQLite database,
   session state, scheduler and policy file. It is started by launchd at boot
   and kept alive. The app (unprivileged) talks to it over XPC and has no
   method to stop, pause, shorten or edit during a strict session.
2. **Network Extension content filter** system extension decides every new
   flow against the frozen session policy with default deny.
3. **Network Extension DNS proxy** system extension answers blocked names with
   NXDOMAIN and forwards allowed names upstream.
4. **Application control** terminates prohibited applications detected by the
   daemon. Launch prevention is **not** available without the Endpoint
   Security entitlement, and FOCUS LOCK says so in the health panel.
5. **Persistent deadline**: dual-copy session state in SQLite with CRC and a
   monotonic-clock anchor; restart rebase from the last checkpoint.

Resistance against an ordinary user on a **standard account** (not an
administrator):

| Attack | Standard Strict result |
| --- | --- |
| Close or force-quit the dashboard | Session continues (daemon + extensions are separate processes) |
| Kill daemon processes | Standard user cannot signal root processes; launchd restarts the daemon |
| Change whitelist/profile/schedule | Database is root-owned and locked; daemon XPC has no such method during a session; core rejects edits in tests |
| Change DNS settings | System DNS editing needs admin; DNS proxy intercepts |
| Switch browsers | Browser flows still pass the content filter; blocked applications are terminated; Chromium flows without a hostname are denied |
| Proxy / VPN | Not blocked by design; creating a VPN needs admin. A pre-installed VPN or proxy app can hide destinations from host-based filtering. Documented limitation |
| Direct IP connection | Default deny unless an IP allow rule matches |
| Edit policy files | Policy file is root-owned; verified by the daemon each second |
| Change system clock | Needs admin. While booted, the monotonic clock ignores wall changes. After reboot, a backwards clock cannot shorten; a forward change while off cannot be detected (limitation) |
| Disconnect network | Restrictions stay; timer continues |
| Log out / restart | Session state persists; daemon and extensions reload; remaining time rebased |
| Disable system extension / stop daemon / uninstall | Needs admin authorization |

Attacks that **succeed** for an administrator (Standard Strict): stop daemon
(`sudo launchctl bootout`), uninstall system extension
(`systemextensionsctl uninstall`), edit database, change clock, delete app.
This is documented, not hidden.

## 3. Maximum Lock (requires setup)

Maximum Lock makes the above hold against the *daily-use* account even when
that person would otherwise reach for administrator rights, by **removing
administrator rights from the daily account**:

Setup (the wizard and the manual steps are documented in docs/BUILDING_MACOS.md):

1. Create a separate administrator account (recovery account) with a password
   the daily user does not keep at hand.
2. Convert the daily account to a standard (non-admin) account.
3. Install FOCUS LOCK (app, daemon, two system extensions) while logged in as
   the administrator, approving the system extensions once.
4. Run the setup check. The daemon reports in health whether the console user
   is a standard user and an admin recovery account exists.

Result on a standard daily account: the user cannot stop the daemon, remove
the extensions, change the database, edit system DNS, change the clock, install
or remove configuration profiles, or uninstall the app without administrator
credentials. Emergency recovery requires those credentials (macOS
Authorization dialog, `system.privilege.admin`).

What Maximum Lock still does **not** guarantee:

- The administrator (or anyone with the administrator password or physical
  access plus recovery) can end the session. Emergency recovery exists for
  this reason and is logged.
- Without MDM/supervision, nothing prevents an administrator from booting into
  Recovery and modifying the system. FOCUS LOCK does not and will not attempt
  to resist the machine owner with malware-like persistence.
- A pre-existing VPN/proxy configuration is not removed by FOCUS LOCK.
- Browser traffic without hostnames is blocked, which can reduce usability and
  push users toward allowed browsers (Safari/Firefox use Network.framework and
  report hostnames).

Optional stronger setups (documented, not required): configuration profiles
installed by an administrator (web content filter / application restrictions),
MDM-supervised Mac with pre-approved extensions. These add defence for a
managed Mac but are outside the core product promise.

## 4. Application control honesty

- **Terminating** a running application: supported by polling running apps
  from the root daemon and calling `forceTerminate()` (standard POSIX
  signalling). It is reactive: a prohibited app can run briefly.
- **Preventing launch**: needs Endpoint Security (restricted entitlement,
  Apple approval). Not guaranteed. Never claim launch prevention.
- **Restricting installation**: configuration profiles / MDM; admin-level.
- Hiding an icon or disabling a button is not enforcement and is not used.

## 5. Block-page realism

- WebKit-based browsers (Safari and WKWebView apps) get the system block page
  when a flow is dropped. FOCUS LOCK cannot yet add a custom link to that page
  (Q4).
- The detailed blocked page (domain, profile, rule, remaining time, temporary
  exception availability, curiosity capture) is implemented as
  `FocusLockService.blockedPageInfo(forHost:)` and shown in the app in the
  Dashboard **Why is a site blocked?…** sheet (via the daemon XPC
  `blockedPageInfo`; compiled in macOS CI, not yet run on a Mac). The system
  block page itself still cannot show a custom link; a local page
  (127.0.0.1) for it is planned in M3.

## 6. Offline behaviour

All enforcement is local. No online service is used for policy, session state,
time synchronization, licensing or updates. Internet loss only means the
content filter and DNS proxy cannot reach destinations: blocked destinations
remain blocked; allowed destinations are unreachable. The timer uses local
clocks. The health system distinguishes "network unavailable" (not an
enforcement failure) from "enforcement unavailable" (a failure).

## 7. Activation flow (implemented in the app, not yet tested on hardware)

The first-run setup wizard and `ExtensionActivationController` are now written
in `Platforms/macOS/App`: they request activation of both system extensions,
wait for administrator approval, create and enable the content filter and DNS
proxy configurations, report the real enabled state, and offer a deactivation
path. The daemon does not read the app's Network Extension configurations; it
checks extension liveness through heartbeat files written every 2 seconds and
verifies that the heartbeat process is alive. Missing or old heartbeats make
the component unavailable in health.

What still needs hardware verification: that activation succeeds on a
personally owned Mac signed with Developer ID and the `-systemextension`
entitlements (Q1), that `NEFilterProviderConfiguration(filterSockets: true,
filterBrowsers: true, filterPackets: false)` delivers all browser and app
flows, and that the heartbeat files are written and readable in the expected
configuration.

## 8. Open hardware verification list

These must be tested on a real Mac (ideally the M2 Air target) before any
release claim. They are listed in ROADMAP.md M3/M4 and in THREAT_MODEL.md:

1. Filter activation without supervision (Q1); system extension approval
   flow; filter/DNS configuration enablement from the setup wizard; filter
   persistence across reboot; heartbeat checks in the daemon.
2. `remoteHostname` coverage per browser on macOS 26 (Safari, Firefox, Chrome,
   Edge, Arc) and for native apps.
3. DNS proxy activation, UDP forwarding, NXDOMAIN behaviour, DoH/DoT bypass.
4. Standard-account attempts to disable the filter from System Settings →
   Network → Filters.
5. Daemon `NSWorkspace` access and termination of prohibited apps.
6. Restart recovery with FileVault, fast user switching and logout.
7. Clock changes while booted and while shut down.
8. Idle and active memory/CPU/battery of the daemon, app and extensions.
