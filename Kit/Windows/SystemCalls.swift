import AppKit
import ApplicationServices

/// The few undocumented macOS calls a window switcher cannot do without. Each is
/// looked up at run time and optional, and every caller has a public fallback.
enum SystemCalls {
    private static let skyLight = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static func load<T>(_ name: String, as type: T.Type) -> T? {
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let symbol = dlsym(everywhere, name) ?? skyLight.flatMap({ dlsym($0, name) }) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    typealias WindowOf = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    typealias ElementFromToken = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    typealias Connection = @convention(c) () -> Int32
    typealias ProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    typealias PostEvent = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    typealias DisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    typealias Capture = @convention(c) (Int32, UnsafePointer<CGWindowID>, Int32, UInt32) -> Unmanaged<CFArray>?

    static let windowOf = load("_AXUIElementGetWindow", as: WindowOf.self)
    static let elementFromToken = load("_AXUIElementCreateWithRemoteToken", as: ElementFromToken.self)
    static let processForPID = load("GetProcessForPID", as: ProcessForPID.self)
    static let setFront = load("_SLPSSetFrontProcessWithOptions", as: SetFront.self)
    static let postEvent = load("SLPSPostEventRecordTo", as: PostEvent.self)
    static let spacesForWindows = load("SLSCopySpacesForWindows", as: SpacesForWindows.self)
    static let displaySpaces = load("SLSCopyManagedDisplaySpaces", as: DisplaySpaces.self)
    static let capture = load("CGSHWCaptureWindowList", as: Capture.self)
    static let connection: Int32 = load("CGSMainConnectionID", as: Connection.self)?() ?? 0
}
