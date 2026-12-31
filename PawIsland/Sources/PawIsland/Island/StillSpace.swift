import AppKit

/// A window server space of our own. Its windows belong to no desktop, so swiping between Spaces,
/// full screen and Mission Control do not carry them along. Private SkyLight calls, looked up at run
/// time: without them the panel keeps the public collection behaviour only.
final class StillSpace {
    static let shared = StillSpace()

    private typealias Connection = @convention(c) () -> Int32
    private typealias Create = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias Spaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias Windows = @convention(c) (Int32, CFArray, CFArray) -> Int32
    private typealias Destroy = @convention(c) (Int32, UInt64) -> Int32

    private var connection: Int32 = 0
    private var space: UInt64 = 0
    private var addWindows: Windows?
    private var hideSpaces: Spaces?
    private var destroySpace: Destroy?

    var available: Bool { space != 0 }

    private init() {
        guard ProcessInfo.processInfo.environment["PAWISLAND_NO_SPACE"] == nil,
              let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW) else { return }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? { dlsym(handle, name).map { unsafeBitCast($0, to: T.self) } }
        guard let main = symbol("SLSMainConnectionID", Connection.self), let create = symbol("SLSSpaceCreate", Create.self),
              let setLevel = symbol("SLSSpaceSetAbsoluteLevel", SetLevel.self), let show = symbol("SLSShowSpaces", Spaces.self),
              let add = symbol("SLSAddWindowsToSpaces", Windows.self), let hide = symbol("SLSHideSpaces", Spaces.self),
              let destroy = symbol("SLSSpaceDestroy", Destroy.self) else { return }
        connection = main()
        space = create(connection, 1, nil)
        guard space != 0 else { return }
        // Level 0 is the desktops' own level: window levels still decide the order, so our menus stay above the island.
        _ = setLevel(connection, space, 0)
        _ = show(connection, [space] as CFArray)
        addWindows = add
        hideSpaces = hide
        destroySpace = destroy
    }

    func add(_ window: NSWindow) {
        guard space != 0, window.windowNumber > 0 else { return }
        _ = addWindows?(connection, [window.windowNumber] as CFArray, [space] as CFArray)
    }

    func destroy() {
        guard space != 0 else { return }
        _ = hideSpaces?(connection, [space] as CFArray)
        _ = destroySpace?(connection, space)
        space = 0
    }

    static var screenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
