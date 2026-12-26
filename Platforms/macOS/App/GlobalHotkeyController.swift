import AppKit
import Carbon.HIToolbox
import FocusLockCore

/// Global curiosity capture hotkey (⌥⌘I).
///
/// The hotkey works while FOCUS LOCK is running, in front of another
/// application or with no FOCUS LOCK window open. It uses the Carbon hotkey
/// API, which does not need the Accessibility permission. The small panel
/// only saves the idea through the daemon. It never opens a browser and never
/// changes a session. When FOCUS LOCK is not running, the hotkey is inactive;
/// the capture bar inside the window still works.
final class GlobalHotkeyController: NSObject, ObservableObject {
    var onCapture: ((String, CuriosityPriority) -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var panel: NSPanel?
    private var textField: NSTextField?
    private var priorityPopup: NSPopUpButton?
    private var statusLabel: NSTextField?

    // MARK: Registration

    func register() {
        guard hotKeyRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData = userData else { return OSStatus(eventNotHandledErr) }
                let controller = Unmanaged<GlobalHotkeyController>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async { controller.showPanel() }
                return OSStatus(noErr)
            },
            1,
            &eventType,
            pointer,
            &handlerRef
        )
        let hotKeyID = EventHotKeyID(signature: OSType(0x464C4F43), id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_I),
            UInt32(cmdKey | optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    deinit {
        unregister()
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = handlerRef {
            RemoveEventHandler(handler)
            handlerRef = nil
        }
    }

    // MARK: Panel

    func showPanel() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        if let field = textField {
            field.stringValue = ""
            panel.makeFirstResponder(field)
        }
        statusLabel?.stringValue = ""
    }

    private func makePanel() -> NSPanel {
        let width: CGFloat = 460
        let height: CGFloat = 150
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "FOCUS LOCK — capture an idea"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let label = NSTextField(labelWithString: "Write the idea. Do not chase it. It is saved locally for after the session.")
        label.frame = NSRect(x: 16, y: 116, width: 428, height: 18)
        content.addSubview(label)
        let field = NSTextField(frame: NSRect(x: 16, y: 78, width: 428, height: 24))
        field.placeholderString = "What do you want to look up after the session?"
        field.target = self
        field.action = #selector(captureFromPanel)
        content.addSubview(field)
        textField = field
        let popup = NSPopUpButton(frame: NSRect(x: 16, y: 40, width: 120, height: 26), pullsDown: false)
        popup.addItems(withTitles: ["Low", "Normal", "High"])
        popup.selectItem(at: 1)
        content.addSubview(popup)
        priorityPopup = popup
        let status = NSTextField(labelWithString: "")
        status.frame = NSRect(x: 148, y: 44, width: 190, height: 18)
        status.textColor = .secondaryLabelColor
        content.addSubview(status)
        statusLabel = status
        let save = NSButton(title: "Capture", target: self, action: #selector(captureFromPanel))
        save.frame = NSRect(x: 344, y: 38, width: 100, height: 30)
        save.keyEquivalent = "\r"
        content.addSubview(save)
        panel.contentView = content
        return panel
    }

    @objc private func captureFromPanel() {
        guard let field = textField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            statusLabel?.stringValue = "Write something first."
            return
        }
        let priority: CuriosityPriority
        switch priorityPopup?.indexOfSelectedItem ?? 1 {
        case 0: priority = .low
        case 2: priority = .high
        default: priority = .normal
        }
        onCapture?(text, priority)
        field.stringValue = ""
        panel?.orderOut(nil)
    }
}
