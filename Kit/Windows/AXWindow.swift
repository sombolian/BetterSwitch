import AppKit
import ApplicationServices

extension AXUIElement {
    /// Never wait longer than this for one answer from another app.
    static let patience: Float = 0.5

    @discardableResult func limited(_ seconds: Float = patience) -> AXUIElement {
        AXUIElementSetMessagingTimeout(self, seconds)
        return self
    }

    func value(_ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, name as CFString, &result) == .success ? result : nil
    }

    func element(_ name: String) -> AXUIElement? {
        guard let value = value(name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement).limited()
    }

    func flag(_ name: String) -> Bool? { value(name) as? Bool }

    @discardableResult func set(_ name: String, _ on: Bool) -> Bool {
        AXUIElementSetAttributeValue(self, name as CFString, on as CFBoolean) == .success
    }

    @discardableResult func act(_ name: String) -> Bool {
        AXUIElementPerformAction(self, name as CFString) == .success
    }

    var frame: CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let p = value(kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = value(kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    func canSet(_ name: String) -> Bool {
        var result: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(self, name as CFString, &result) == .success && result.boolValue
    }

    /// Zero when the element is not a window or macOS will not tell.
    var windowID: CGWindowID {
        var id: CGWindowID = 0
        guard let call = SystemCalls.windowOf, call(self, &id) == .success else { return 0 }
        return id
    }
}

/// One window as its own app describes it. Commands go to `element`, so they
/// can never land on whichever window happens to be in front.
struct AXWindow {
    var element: AXUIElement
    var id: CGWindowID
    var frame: CGRect
    var facts: WindowRules.Facts
    var isFullscreen: Bool
    var isOnCurrentSpace = true
    var isResizable = true

    private static let names = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute,
        kAXMinimizedAttribute, "AXFullScreen", kAXModalAttribute,
        kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute
    ]

    enum Answer { case window(AXWindow), gone, silent }

    static func read(_ element: AXUIElement) -> Answer {
        var result: CFArray?
        switch AXUIElementCopyMultipleAttributeValues(element.limited(), names as CFArray, [], &result) {
        case .success: break
        case .invalidUIElement: return .gone
        default: return .silent
        }
        guard let v = result as? [AnyObject], v.count == names.count else { return .silent }
        func point() -> CGPoint {
            var p = CGPoint.zero
            if CFGetTypeID(v[3]) == AXValueGetTypeID() { AXValueGetValue(v[3] as! AXValue, .cgPoint, &p) }
            return p
        }
        func size() -> CGSize {
            var s = CGSize.zero
            if CFGetTypeID(v[4]) == AXValueGetTypeID() { AXValueGetValue(v[4] as! AXValue, .cgSize, &s) }
            return s
        }
        func isButton(_ i: Int) -> Bool { CFGetTypeID(v[i]) == AXUIElementGetTypeID() }
        var facts = WindowRules.Facts()
        facts.role = v[0] as? String
        facts.subrole = v[1] as? String
        facts.title = (v[2] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        facts.size = size()
        facts.isMinimized = v[5] as? Bool ?? false
        facts.isModal = v[7] as? Bool ?? false
        facts.hasMinimizeButton = isButton(9)
        facts.hasButtons = isButton(8) || isButton(9) || isButton(10)
        return .window(AXWindow(element: element, id: element.windowID,
                                frame: CGRect(origin: point(), size: facts.size),
                                facts: facts, isFullscreen: v[6] as? Bool ?? false))
    }

    /// Accessibility only lists windows on the visible Spaces. A window that was
    /// already elsewhere when we started has to be found by trying element
    /// numbers, which macOS hands out in order.
    static func search(pid: pid_t, for wanted: Set<CGWindowID>) -> [CGWindowID: AXUIElement] {
        guard let make = SystemCalls.elementFromToken, SystemCalls.windowOf != nil else { return [:] }
        var found: [CGWindowID: AXUIElement] = [:]
        var token = Data(count: 20)
        withUnsafeBytes(of: pid) { token.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: UInt32(0x636f_636f)) { token.replaceSubrange(8..<12, with: $0) }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.4
        for number in UInt64(0)..<4000 {
            withUnsafeBytes(of: number) { token.replaceSubrange(12..<20, with: $0) }
            guard let element = make(token as CFData)?.takeRetainedValue() else { continue }
            element.limited(0.1)
            if element.value(kAXRoleAttribute) as? String == kAXWindowRole {
                let id = element.windowID
                if wanted.contains(id) { found[id] = element.limited() }
            }
            if found.count == wanted.count || ProcessInfo.processInfo.systemUptime > deadline { break }
        }
        return found
    }
}
