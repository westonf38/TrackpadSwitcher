// Trackpad input: private MultitouchSupport bindings and the three-finger
// swipe detector that drives the window switcher.

import Foundation

enum SwitcherGesture {
    /// `steps` is how many windows the fingers have travelled from where the
    /// swipe started: positive = right, negative = left.
    case began(steps: Int)
    case moved(steps: Int)
    case ended       // fingers lifted: switch to the highlighted window
    case cancelled   // a fourth finger landed: close without switching
}

// MARK: - Private MultitouchSupport bindings (loaded at runtime)
//
// macOS has no public API for raw trackpad touches from a background app,
// so this uses Apple's private MultitouchSupport framework (the same approach
// BetterTouchTool and Jitouch use). It only listens; it doesn't block or alter
// the touches the system sees.

typealias MTDeviceRef = UnsafeMutableRawPointer
typealias MTContactCallback = @convention(c) (MTDeviceRef?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

private typealias MTDeviceCreateListFn = @convention(c) () -> UnsafeMutableRawPointer?
private typealias MTRegisterCallbackFn = @convention(c) (MTDeviceRef, MTContactCallback) -> Void
private typealias MTDeviceStartFn = @convention(c) (MTDeviceRef, Int32) -> Void
private typealias MTDeviceStopFn = @convention(c) (MTDeviceRef) -> Void

/// Layout of one touch record (96 bytes) as delivered by MultitouchSupport.
private enum TouchLayout {
    static let stride = 96
    static let stateOffset = 20      // Int32
    static let normXOffset = 32      // Float, 0 (left) ... 1 (right)
    static let normYOffset = 36      // Float, 0 (bottom) ... 1 (top)
    // Touch states: 3 = making contact, 4 = touching
    static let touchingStates: ClosedRange<Int32> = 3...4
}

/// C callback, called on a private framework thread for every touch frame.
let contactCallback: MTContactCallback = { _, touches, count, _, _ in
    GestureDetector.shared.process(touches: touches, count: Int(count))
    return 0
}

final class Multitouch {
    private static let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"

    private let createList: MTDeviceCreateListFn
    private let register: MTRegisterCallbackFn
    private let unregister: MTRegisterCallbackFn
    private let startDevice: MTDeviceStartFn
    private let stopDevice: MTDeviceStopFn
    private var devices: CFArray?

    init?() {
        guard let h = dlopen(Multitouch.path, RTLD_NOW),
              let c = dlsym(h, "MTDeviceCreateList"),
              let r = dlsym(h, "MTRegisterContactFrameCallback"),
              let u = dlsym(h, "MTUnregisterContactFrameCallback"),
              let s = dlsym(h, "MTDeviceStart"),
              let st = dlsym(h, "MTDeviceStop")
        else { return nil }
        createList = unsafeBitCast(c, to: MTDeviceCreateListFn.self)
        register = unsafeBitCast(r, to: MTRegisterCallbackFn.self)
        unregister = unsafeBitCast(u, to: MTRegisterCallbackFn.self)
        startDevice = unsafeBitCast(s, to: MTDeviceStartFn.self)
        stopDevice = unsafeBitCast(st, to: MTDeviceStopFn.self)
    }

    /// Starts listening on every trackpad currently connected
    /// (built-in and Magic Trackpad).
    func start() {
        stop()
        guard let raw = createList() else { return }
        let list = Unmanaged<CFArray>.fromOpaque(raw).takeUnretainedValue()
        devices = list
        forEachDevice(list) { dev in
            register(dev, contactCallback)
            startDevice(dev, 0)
        }
    }

    func stop() {
        guard let list = devices else { return }
        forEachDevice(list) { dev in
            unregister(dev, contactCallback)
            stopDevice(dev)
        }
        devices = nil
    }

    private func forEachDevice(_ list: CFArray, _ body: (MTDeviceRef) -> Void) {
        for i in 0..<CFArrayGetCount(list) {
            if let p = CFArrayGetValueAtIndex(list, i) {
                body(UnsafeMutableRawPointer(mutating: p))
            }
        }
    }
}

// MARK: - Gesture detection

/// Turns raw touch frames into switcher gestures: a three-finger horizontal
/// swipe begins it, sliding moves the highlight, lifting ends it.
/// Any touch sequence that reaches four fingers before the switcher opens is
/// ignored entirely, so desktop-switching swipes never open the switcher.
final class GestureDetector {
    static let shared = GestureDetector()

    /// Called on the main thread.
    var onGesture: ((SwitcherGesture) -> Void)?

    // Only touched from the framework's callback thread.
    private var ignoring = false    // ignore everything until all fingers lift
    private var tracking = false    // three fingers down, not yet a swipe
    private var active = false      // switcher is open
    private var step: Float = 0.06  // AppSettings.stepWidth, read once per gesture
    private var startX: Float = 0
    private var startY: Float = 0
    private var lastSteps = 0

    func process(touches: UnsafeMutableRawPointer?, count: Int) {
        var fingers = 0
        var sumX: Float = 0, sumY: Float = 0

        if let base = touches {
            for i in 0..<count {
                let t = base.advanced(by: i * TouchLayout.stride)
                let state = t.load(fromByteOffset: TouchLayout.stateOffset, as: Int32.self)
                guard TouchLayout.touchingStates.contains(state) else { continue }
                fingers += 1
                sumX += t.load(fromByteOffset: TouchLayout.normXOffset, as: Float.self)
                sumY += t.load(fromByteOffset: TouchLayout.normYOffset, as: Float.self)
            }
        }

        if active {
            if fingers == 3 {
                let steps = Int((sumX / 3 - startX) / step)
                if steps != lastSteps {
                    lastSteps = steps
                    emit(.moved(steps: steps))
                }
                return
            }
            // Fingers lifted (or a fourth landed): close the switcher and
            // wait for every finger to leave before starting again.
            active = false
            ignoring = fingers > 0
            emit(fingers >= 4 ? .cancelled : .ended)
            return
        }

        // All fingers lifted: re-arm for the next gesture.
        if fingers == 0 {
            ignoring = false
            tracking = false
            return
        }

        if fingers >= 4 {
            ignoring = true
            tracking = false
            return
        }

        if ignoring { return }

        guard fingers == 3 else {
            tracking = false
            return
        }

        let x = sumX / 3, y = sumY / 3
        if !tracking {
            tracking = true
            step = AppSettings.stepWidth
            startX = x
            startY = y
            return
        }

        let dx = x - startX, dy = y - startY
        let steps = Int(dx / step)
        if steps != 0 && abs(dx) > 2 * abs(dy) {
            active = true
            tracking = false
            lastSteps = steps
            emit(.began(steps: steps))
        } else if abs(dy) > step {
            ignoring = true   // vertical three-finger gesture; leave it alone
        }
    }

    private func emit(_ gesture: SwitcherGesture) {
        DispatchQueue.main.async { self.onGesture?(gesture) }
    }
}
