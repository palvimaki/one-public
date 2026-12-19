import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Keep this alive even when the last writing window closes.
@MainActor
final class OneShortcut {
    private let open: (String?) -> Void
    private var handler: EventHandlerRef?
    private var shortcut: EventHotKeyRef?
    private static let identifier = EventHotKeyID(signature: 0x4F507542, id: 1) // OPuB

    init(open: @escaping (String?) -> Void) {
        self.open = open
    }

    func register() throws {
        guard shortcut == nil else { return }
        let target = GetApplicationEventTarget()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(target, { _, event, context in
            var id = EventHotKeyID()
            guard let context,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr
            else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated {
                guard id.signature == OneShortcut.identifier.signature, id.id == OneShortcut.identifier.id else {
                    return OSStatus(eventNotHandledErr)
                }
                let owner = Unmanaged<OneShortcut>.fromOpaque(context).takeUnretainedValue()
                let text = OneShortcut.selectedText()
                owner.open(text)
                return noErr
            }
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { throw registrationError(installed) }

        let registered = RegisterEventHotKey(UInt32(kVK_ANSI_B), UInt32(cmdKey | shiftKey),
                                             Self.identifier, target, 0, &shortcut)
        guard registered == noErr else {
            if let handler { RemoveEventHandler(handler) }
            handler = nil
            throw registrationError(registered)
        }
    }

    private func registrationError(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
            NSLocalizedDescriptionKey: "One could not register Command Shift B (\(status))."
        ])
    }

    deinit {
        if let shortcut { UnregisterEventHotKey(shortcut) }
        if let handler { RemoveEventHandler(handler) }
    }

    // Read before activating One. Never simulate Copy or touch the pasteboard.
    private static func selectedText() -> String? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        guard front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(app, 0.15) == .success,
              AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let focused = value, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let field = focused as! AXUIElement
        guard AXUIElementSetMessagingTimeout(field, 0.15) == .success else { return nil }
        let role = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &value)
        guard role == .success || role == .attributeUnsupported || role == .noValue,
              value as? String != kAXSecureTextFieldSubrole,
              AXUIElementCopyAttributeValue(field, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = value as? String, !text.isEmpty,
              NSWorkspace.shared.frontmostApplication == front else { return nil }
        return text
    }
}
