# FOCUS LOCK — Threat Model

Date: 2026-12-24. This model covers the **Standard Strict** design on a
personally owned Mac and the **Maximum Lock** setup. It is deliberately honest:
FOCUS LOCK is a commitment-enforcement tool for the computer owner, not a
defence against a determined administrator or physical attacker.

## 1. Assets

- The active strict session deadline and frozen policy (profile name, website
  rules, application rules, temporary exceptions).
- The profile database: website rules, application rules, schedules,
  holidays, overrides, settings.
- The local logs (what was allowed/blocked, recovery events).
- Curiosity captures (personal ideas).
- Integrity and availability of enforcement: daemon, content filter, DNS
  proxy, policy file.

## 2. Trust boundaries

| Boundary | Trusted? | Notes |
| --- | --- | --- |
| root daemon (`FocusLockDaemon`) | Yes | Owns DB, session state, policy file, health checks |
| Network Extension system extensions | Yes | Read policy file, append decision records; sandboxed, no network export |
| Unprivileged app (SwiftUI) | No | Talks to daemon via XPC; has no stop/pause/shorten XPC methods (edit methods are refused by the core during a strict session). The daemon requires callers to be `com.focuslock.app` signed by the daemon's Team ID (`setConnectionCodeSigningRequirement`; compiled in CI, runtime unverified) |
| Daily user (standard account in Maximum Lock) | Untrusted during a session | Cannot signal root processes, edit root-owned files, change DNS, clock, extensions or daemon |
| Administrator account | **Trusted to recover** | Can stop the daemon, remove extensions, change the clock, edit the database. Standard Strict accepts this; Maximum Lock separates the accounts but the administrator can still end a session |
| The machine owner with physical access + Recovery | Out of scope | No malware-like persistence or anti-tamper against the owner |
| Apple (OS, code signing, notarization) | Trusted | Updates are manual and transparent; no cloud service |

## 3. Attack table

"Actual result" is filled only where something was actually run. Core results
are from `swift test` on Linux (Swift 6.1, 2026-12-24). OS-level results are
"not tested" until a macOS run is recorded in DEVELOPMENT_LOG.md.

| # | Threat | Required privileges | Expected behaviour | Actual result | Succeeds? | Mitigation | Remaining limitation |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | Close the dashboard | User | Session continues, restrictions stay | Core: closing the UI is not an operation on session state; session state lives in the store (tests: `testPolicySnapshotIsFrozenDuringSession`). macOS: not tested | No (design) | UI is an unprivileged client; daemon owns state | None expected |
| 2 | Force-quit the dashboard | User | Same as 1 | Core-verified; macOS app not tested | No (design) | Same | None expected |
| 3 | Kill daemon process | Standard user / admin | Standard user cannot signal root process; launchd restarts it. Admin can stop it | Not tested on macOS | Standard user: no; admin: **yes** | LaunchDaemon `KeepAlive`; health reports daemon missing | Admin can `bootout` the daemon; Standard Strict accepts, Maximum Lock removes admin from daily account |
| 4 | Log out | User | Session persists with the same deadline | Core: remaining time comes from monotonic anchor (same boot) or checkpoint; logout is not an operation. Tests: `testRestartRecoveryThroughService` | No (design) | System extensions are global; daemon is a system LaunchDaemon | Not tested on macOS |
| 5 | Restart / shut down | User | Session does not reset; resumes from checkpoint; deadline stays | Core: `SessionEngineTests.testRestartAfterOfflineTimeReducesRemainingByWallDelta`, `ServiceTests.testRestartRecoveryThroughService` | No for honest time | Persisted checkpoint + boot id rebase; launchd + system extension load at boot | Gap between boot and extension activation; administrator clock change while off (row 7) |
| 6 | Change system time zone | User (needs admin for system setting) | Session timing unaffected (monotonic clock, absolute instants) | Core: scheduler uses IANA zones (tests); session engine uses absolute times | No | Monotonic clock; timestamps stored as UTC instants | None expected |
| 7 | Change system clock backwards | Admin | Session is not shortened; remaining time never shrinks from a backwards jump | Core: `testWallClockBackwardJumpDoesNotExtendOrShortenWhileBooted`, `testRestartWithBackwardsClockDoesNotShortenOrExtend` | No | Monotonic anchor while booted; negative offline delta clamped to zero | — |
| 7b | Change system clock forwards | Admin | While booted: ignored by monotonic anchor. While off: **shortens the session** | Core: `testWallClockForwardJumpDoesNotShortenSessionWhileBooted` passes; `testRestartWithForwardClockReducesRemainingDocumentedLimitation` shows the offline gap; `testRestartGapThatConsumesSessionIsLoggedAsPossibleClockAnomaly` shows the restart is logged as a possible forward-clock change. macOS: not tested | While booted: no. While off: **yes (admin)** | Monotonic clock; offline detection of forward jumps impossible without trusted time; restart gaps are logged, and gaps that consume the remaining time are flagged for review | Documented Standard Strict limitation. Admin credential required |
| 8 | Edit configuration files | Standard user | Database and policy file are root-owned; standard user cannot write | Core: in-session profile edit rejected and snapshot frozen (`testStrictSessionRejectsAllPolicyAndControlChanges`, `testPolicySnapshotIsFrozenDuringSession`) | Standard user: no. Admin: **yes** | Root-owned files, daemon-owned DB | Admin can edit DB (Standard Strict); out of scope for Maximum Lock daily user |
| 9 | Change DNS settings | Admin | DNS proxy intercepts system DNS; system DNS change needs admin | Not tested on macOS | Standard user: no. Admin: can change upstream; filter still enforces | DNS proxy; content filter primary | Admin changes; apps using DoH/DoT bypass DNS proxy (filter still sees flows with hostname limits) |
| 10 | Use another browser | User | Any browser's flows pass through the content filter; blocked apps are denied at launch when ES is active, otherwise terminated after launch; hostname-less flows denied. macOS shell/login processes (Finder, Dock, loginwindow, …) and FOCUS LOCK's own processes are never terminated or denied, so application control cannot make the Mac unusable | No macOS test; core application policy and default-deny verified (`testApplicationControlDecisions`, `testUnknownHostnameIsBlockedAndLoggedAsUncertain`); ES guard and `ApplicationBundle` helpers compile in CI with core tests for bundle path/id (`testOnlyApplicationsFolderBundlesAreLaunchPreventionTargets`) and protected processes (`testShellAndFocusLockProcessesAreNeverTargeted`) | Partially: allowed browser works; prohibited browser terminated after launch without ES, denied at launch with ES; Chromium flows denied; shell processes always keep running | Content filter + app allowlist + optional ES launch prevention; protected-process list and executable-path rules in `ApplicationControlPolicy` | Launch prevention is inactive without the Apple-granted ES entitlement (log and health say so); Chromium IP-only flows may be blocked even for allowed sites (usability, not bypass). No browser can reach a blocked host through the filter. Ordinary apps under /System/Applications (for example Safari) can still be blocked by an application rule; only the shell and login processes are protected |
| 11 | Use a VPN | Admin (to install/config) or existing | VPN app can be prohibited by app allowlist; once running, traffic bypasses host-based filtering | Not tested on macOS | **Yes** if a VPN is available | Application allowlist blocks known VPN apps; admin needed to configure most VPNs | Cannot inspect inside an allowed VPN tunnel; documented limitation |
| 12 | Use a proxy | User (in allowed app) / admin | A proxy app is subject to app allowlist; system proxy needs admin | Not tested on macOS | **Yes** if an allowed app is a proxy | App allowlist; default deny app policy | Not detectable at host level. Documented |
| 13 | Direct IP address | User | Denied by default unless an IP allow rule matches | Core: `testIPAddressesAndPorts`; unknown host denied | No unless IP allow rule exists | Default deny; unknown host blocked | An admin may add IP allow rules |
| 14 | Disable browser extensions | User | FOCUS LOCK does not depend on browser extensions | n/a | No effect | Enforcement is OS-level | Internet Explorer-style extension bypasses do not apply |
| 15 | Change network settings | Admin | Wi-Fi off/on, Ethernet; filtering stays | Core: timer unaffected by network; tests simulate no network | No | Local enforcement | — |
| 16 | Disable the system extension | Admin (interactive auth / System Settings) | Blocked for standard user; admin can disable | Not tested on macOS | Standard user: no (documented). Admin: **yes** | Health check reports filter unavailable; fail-safe policy file | Admin can disable. Verify System Settings → Network → Filters for standard users (Q7) |
| 17 | Remove permissions / revoke Full Disk Access | Admin | Without FDA the ES client may not start; launch prevention turns off, polling + termination keep running and health reports it | ES guard not run on macOS; failure path logs the reason and stays inactive (by design) | Only launch prevention degrades; filtering and termination continue | ES client reports inactive, health row shows degraded | ES entitlement is optional and restricted; NE entitlement is part of the signed app |
| 27 | Application allowlist breaks the Mac itself (bug or misconfiguration) | User (profile) or software fault | Application control must never stop the desktop shell or login. Protected bundle ids and system executable paths are skipped by both polling termination and ES launch prevention; ES decisions have a bounded wait so launches never hang; the content filter and DNS proxy fail closed only for network traffic | Core: `testShellAndFocusLockProcessesAreNeverTargeted` passes. macOS runtime: not tested | No by design | `ApplicationControlPolicy` (core), bounded ES decision (1.5 s, then allow + log + polling termination), ES cache clear on its own queue, daemon never crashed by log-write failure (POSIX write ignores errors) | An extreme local administrator can still edit the database or stop the daemon (rows 8, 18). Not yet observed on a Mac |
| 18 | Stop services | Admin | launchd restarts daemon; extensions blocked for standard user | Not tested on macOS | Admin: **yes** | `KeepAlive`; health panel | Admin |
| 19 | Uninstall the software | Admin | App removal alone leaves running root daemon + extension until reboot; admin can remove with `systemextensionsctl`/launchctl | Not tested on macOS | Admin: **yes** | Documented uninstall steps; no hidden reinstall | Owner/administrator can always remove software. No malware-like persistence |
| 20 | Modify local policies during session | User | Rejected by core and daemon; session uses a frozen snapshot | Core verified by tests | No | Snapshot + guards; daemon owns DB | Admin DB edit (Standard Strict) |
| 21 | Corrupt local session state | User (needs write access: admin) or disk fault | Fail closed: damaged primary falls back to mirror; both damaged → state reports corrupt, no new session, no "not enforced" claim, admin recovery required | Core: `testCorruptPrimaryCopyRecoversFromMirror`, `testCorruptBothCopiesFailsClosed`, `testCorruptChainAlsoBlocksDecideApplication` | No | Dual copy with CRC32; fail-closed state; recovery logged | If the DB is deleted entirely while the filter is enabled, the filter sees no policy file and **drops all non-loopback traffic** (fail closed); daemon recreates state. Needs macOS verification |
| 22 | Disconnect the internet | User | No crash, no release, timer continues | Core: timer independent of network | No | Local state | Allowed sites unreachable (expected) |
| 23 | Replay / copy old session file | Admin | Restoring an older checkpoint could extend time (never shorten if older had more remaining? an older record has *more* remaining, so it extends, not shortens) | Not tested | Can extend, not bypass | Checkpoint monotonic; restoring a *completed* file over active? finish clears active; an admin could copy an old DB with a later deadline | Admin-level tampering out of scope for Standard Strict; Maximum Lock daily user cannot write DB |
| 24 | Emergency recovery abuse | User | Only admin credentials unlock early exit; every use is logged with reason | Core: `testEmergencyRecoveryEndsSessionAndIsLogged`; Authorization Services call not tested on macOS | Yes with admin password | macOS Authorization (`system.privilege.admin`), mandatory reason, local log entry | Whoever holds the admin password can end a session. That is the intended emergency path |
| 25 | Uninstall daemon but keep filter enabled | Admin | Filter fails closed (missing policy file) → no internet for non-loopback; health unavailable | Not tested on macOS | No bypass (denial of service) | Fail-safe policy handling; documented uninstall order | User sees blocked network; uninstall guide must deactivate extensions |
| 26 | Clock-manipulation by writing DB directly | Admin | Direct remaining values are invariant-checked; out-of-range → fail closed | Core: `testInvariantProblemsDetectTamperedRecord`; service throws `sessionStateCorrupt` | Admin can craft a record passing invariants (e.g. completed) | Root-owned DB; admin out of scope for Standard Strict | Admin |

## 4. What FOCUS LOCK does not do

- No TLS interception or certificate installation.
- No hidden processes, fake system dialogs, credential capture, stealth
  persistence, self-healing beyond launchd's `KeepAlive`, or ransomware-like
  behaviour.
- No remote control, telemetry, analytics or cloud requirement.
- No attempt to defeat an administrator, Recovery Mode, or physical access.
- No claim of being unbreakable. It raises the cost of an impulse bypass to
  "log in as an administrator and deliberately take an action that is logged
  or requires credentials".

## 5. Testing status summary

- **Tested (Linux, Swift 6.1):** rules, allowlists, snapshots, guards, logs,
  dependency discovery, curiosity, schedule, deadline arithmetic including
  restart and wall-clock jumps, corrupt state handling, health evaluation,
  export/import, SQLite persistence.
- **Implemented but not tested on macOS:** XPC caller code-signing check,
  app editors, global hotkey, study launcher, break reminder box, install/
  uninstall/packaging scripts, release verification script.
- **Not tested (no macOS host):** everything marked "not tested on macOS"
  above, all permission prompts, system extension activation, Network
  Extension behaviour per browser, daemon access to NSWorkspace, Authorization
  Services dialog, FileVault/fast-user-switch behaviour, performance numbers.
