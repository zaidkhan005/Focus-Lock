import Foundation

/// Builds the local block page served by the daemon on the loopback
/// interface only (127.0.0.1). Pure string logic so it is tested on Linux.
///
/// The page has no scripts, no forms and no remote resources. All dynamic
/// values are HTML-escaped. The page is read-only: it never changes the
/// session or the profile. Actions such as a temporary exception must be
/// taken in the app, where the daemon applies its normal checks and logs.
public enum BlockPageHTML {

    /// Content-Security-Policy sent with the page: no scripts, no remote
    /// resources; only inline style is allowed.
    public static let contentSecurityPolicy = "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"

    /// Escapes text for use in HTML element content and attribute values.
    public static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Human-readable remaining time, for example `1h 05m 09s` or `05m 09s`.
    public static func remainingText(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded(.up))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%dh %02dm %02ds", hours, minutes, secs) }
        return String(format: "%02dm %02ds", minutes, secs)
    }

    /// Renders the block page for one host. `info` is the active session's
    /// blocked-page information, or nil when the host is allowed or no
    /// strict session is active.
    public static func render(host: String, info: BlockedPageInfo?) -> String {
        let safeHost = escape(host.isEmpty ? "(unknown host)" : host)
        let body: String
        if let info = info {
            let safeDomain = escape(info.domain.isEmpty ? host : info.domain)
            let exceptionLine: String
            if info.temporaryExceptionAllowed {
                exceptionLine = "<li>If this site is needed for study, open FOCUS LOCK, go to Dashboard → “Temporary exception…”, and grant an exception for this exact host. It ends at the session deadline at the latest and is logged.</li>"
            } else {
                exceptionLine = "<li>This profile does not allow temporary exceptions. The site stays blocked until the session ends.</li>"
            }
            body = """
            <p class="big">This site is blocked.</p>
            <dl>
              <dt>Host</dt><dd>\(safeDomain)</dd>
              <dt>Profile</dt><dd>\(escape(info.profileName))</dd>
              <dt>Rule</dt><dd>\(escape(info.ruleDescription))</dd>
              <dt>Remaining in this strict session</dt><dd>\(escape(remainingText(info.remainingSeconds)))</dd>
            </dl>
            <p>\(escape(info.message))</p>
            <h2>What you can do</h2>
            <ul>
              <li>Write down what you wanted to look up in the FOCUS LOCK app (Curiosity Inbox).</li>
              \(exceptionLine)
            </ul>
            <p class="note">A temporary exception never shortens the session, never unlocks the rest of the profile, and never outlives the deadline.</p>
            """
        } else {
            body = """
            <p class="big">This site is not blocked.</p>
            <p>No active strict session blocks <strong>\(safeHost)</strong>. If the site does not open, the reason is outside FOCUS LOCK (for example, no internet connection, or a DNS or network problem).</p>
            <p class="note">This page is served by FOCUS LOCK on your Mac at 127.0.0.1. It makes no network requests.</p>
            """
        }
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Blocked by FOCUS LOCK</title>
        <style>
        body { font-family: -apple-system, "Helvetica Neue", Arial, sans-serif; margin: 0; padding: 2rem; background: #f5f5f7; color: #1d1d1f; line-height: 1.5; }
        main { max-width: 42rem; margin: 0 auto; background: #ffffff; border-radius: 12px; padding: 2rem; box-shadow: 0 1px 4px rgba(0,0,0,0.12); }
        h1 { font-size: 1.1rem; letter-spacing: 0.08em; text-transform: uppercase; color: #6e6e73; margin-top: 0; }
        h2 { font-size: 1.1rem; margin-top: 1.6rem; }
        .big { font-size: 1.6rem; font-weight: 700; }
        dl { display: grid; grid-template-columns: max-content 1fr; gap: 0.3rem 1rem; margin: 1rem 0; }
        dt { color: #6e6e73; }
        dd { margin: 0; font-weight: 600; word-break: break-word; }
        .note { color: #6e6e73; font-size: 0.9rem; }
        </style>
        </head>
        <body>
        <main>
        <h1>FOCUS LOCK</h1>
        \(body)
        </main>
        </body>
        </html>
        """
    }
}
