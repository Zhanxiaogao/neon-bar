import AppKit
import Darwin
import ObjectiveC

@MainActor
final class TouchBarBridge {
    static let shared = TouchBarBridge()

    private typealias ShowCloseBoxFn = @convention(c) (Bool) -> Void
    private typealias SetPresenceFn = @convention(c) (NSString, Bool) -> Void
    private typealias AddTrayItemFn = @convention(c) (AnyClass, Selector, NSTouchBarItem) -> Void
    private typealias RemoveTrayItemFn = @convention(c) (AnyClass, Selector, NSTouchBarItem) -> Void
    private typealias PresentModalFn = @convention(c) (AnyClass, Selector, NSTouchBar, NSString?) -> Void
    private typealias DismissModalFn = @convention(c) (AnyClass, Selector, NSTouchBar) -> Void

    private let showCloseBoxFn: ShowCloseBoxFn?
    private let setPresenceFn: SetPresenceFn?
    private let addTrayItemFn: AddTrayItemFn?
    private let removeTrayItemFn: RemoveTrayItemFn?
    private let presentModalFn: PresentModalFn?
    private let dismissModalFn: DismissModalFn?

    private let addTraySel = NSSelectorFromString("addSystemTrayItem:")
    private let removeTraySel = NSSelectorFromString("removeSystemTrayItem:")
    private let presentModalSel = NSSelectorFromString("presentSystemModalTouchBar:systemTrayItemIdentifier:")
    private let dismissModalSel = NSSelectorFromString("dismissSystemModalTouchBar:")

    let isAvailable: Bool
    let diagnosticsSummary: String

    private init() {
        let appKitHandle = dlopen("/System/Library/Frameworks/AppKit.framework/AppKit", RTLD_LAZY)
        let dfrHandle = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY)

        func loadSym<T>(_ name: String, as type: T.Type) -> T? {
            if let h = appKitHandle, let p = dlsym(h, name) {
                return unsafeBitCast(p, to: type)
            }
            if let h = dfrHandle, let p = dlsym(h, name) {
                return unsafeBitCast(p, to: type)
            }
            if let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) {
                return unsafeBitCast(p, to: type)
            }
            return nil
        }

        self.showCloseBoxFn = loadSym("DFRSystemModalShowsCloseBoxWhenFrontMost", as: ShowCloseBoxFn.self)
        self.setPresenceFn = loadSym("DFRElementSetControlStripPresenceForIdentifier", as: SetPresenceFn.self)

        if let m = class_getClassMethod(NSTouchBarItem.self, addTraySel) {
            self.addTrayItemFn = unsafeBitCast(method_getImplementation(m), to: AddTrayItemFn.self)
        } else {
            self.addTrayItemFn = nil
        }

        if let m = class_getClassMethod(NSTouchBarItem.self, removeTraySel) {
            self.removeTrayItemFn = unsafeBitCast(method_getImplementation(m), to: RemoveTrayItemFn.self)
        } else {
            self.removeTrayItemFn = nil
        }

        if let m = class_getClassMethod(NSTouchBar.self, presentModalSel) {
            self.presentModalFn = unsafeBitCast(method_getImplementation(m), to: PresentModalFn.self)
        } else {
            self.presentModalFn = nil
        }

        if let m = class_getClassMethod(NSTouchBar.self, dismissModalSel) {
            self.dismissModalFn = unsafeBitCast(method_getImplementation(m), to: DismissModalFn.self)
        } else {
            self.dismissModalFn = nil
        }

        let checks: [(String, Bool)] = [
            ("DFRSystemModalShowsCloseBoxWhenFrontMost", showCloseBoxFn != nil),
            ("DFRElementSetControlStripPresenceForIdentifier", setPresenceFn != nil),
            ("NSTouchBarItem.addSystemTrayItem:", addTrayItemFn != nil),
            ("NSTouchBarItem.removeSystemTrayItem:", removeTrayItemFn != nil),
            ("NSTouchBar.presentSystemModalTouchBar:systemTrayItemIdentifier:", presentModalFn != nil),
            ("NSTouchBar.dismissSystemModalTouchBar:", dismissModalFn != nil)
        ]

        self.isAvailable = checks.allSatisfy { $0.1 }
        self.diagnosticsSummary = checks.map { "\($0.0)=\($0.1 ? "OK" : "MISSING")" }.joined(separator: ", ")
        AppLogger.shared.info("TouchBarBridge symbol check: \(diagnosticsSummary)")
    }

    func setModalShowsCloseBoxWhenFrontMost(_ show: Bool) {
        showCloseBoxFn?(show)
    }

    func setControlStripPresence(_ present: Bool, for identifier: NSTouchBarItem.Identifier) {
        setPresenceFn?(identifier.rawValue as NSString, present)
    }

    func addSystemTrayItem(_ item: NSTouchBarItem) {
        addTrayItemFn?(NSTouchBarItem.self, addTraySel, item)
    }

    func removeSystemTrayItem(_ item: NSTouchBarItem) {
        removeTrayItemFn?(NSTouchBarItem.self, removeTraySel, item)
    }

    func presentSystemModal(_ touchBar: NSTouchBar, systemTrayItemIdentifier: NSTouchBarItem.Identifier) {
        presentModalFn?(NSTouchBar.self, presentModalSel, touchBar, systemTrayItemIdentifier.rawValue as NSString)
    }

    func dismissSystemModal(_ touchBar: NSTouchBar) {
        dismissModalFn?(NSTouchBar.self, dismissModalSel, touchBar)
    }
}
