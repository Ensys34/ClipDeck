import AppKit
import ApplicationServices

final class MacInput {
    private var enabled = false
    private var lease: TimeInterval?
    private var keys: Set<UInt16> = []
    private var buttons: Set<UInt8> = []
    private var point = CGPoint.zero
    private let source = CGEventSource(stateID: .privateState)
    private let now: () -> TimeInterval
    private let permitted: () -> Bool
    private let emit: (CGEvent) -> Void
    var state: ((String) -> Void)?

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         permitted: @escaping () -> Bool = { CGPreflightPostEventAccess() },
         emit: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.now = now; self.permitted = permitted; self.emit = emit
    }

    func allow() {
        enabled = true
        if permitted() { state?("Готово. Подведи курсор к краю второго экрана.") }
        else { state?("Для мыши и клавиатуры добавь ClipDeck Link в «Универсальный доступ».") }
    }

    func consume(_ data: [UInt8]) -> UInt8? {
        guard data.count == 5 else { return nil }
        expire()
        switch data[0] {
        case 1:
            guard enabled, permitted() else { return 8 }
            if lease == nil {
                let b = CGDisplayBounds(CGMainDisplayID())
                point = CGEvent(source: nil)?.location ?? CGPoint(x:b.midX,y:b.midY)
                state?("Управление передано с другого компьютера.")
            }
            lease = now() + 1.8
            return 7
        case 2:
            release()
        case 3...6:
            guard enabled, lease != nil, permitted() else { return nil }
            let a = UInt16(data[1]) << 8 | UInt16(data[2])
            let b = UInt16(data[3]) << 8 | UInt16(data[4])
            switch data[0] {
            case 3:
                let rect = CGDisplayBounds(CGMainDisplayID())
                point = CGPoint(x:rect.minX + CGFloat(a)/65535 * max(0,rect.width-1),
                                y:rect.minY + CGFloat(b)/65535 * max(0,rect.height-1))
                if buttons.contains(0) { mouse(.leftMouseDragged, .left) }
                else if buttons.contains(1) { mouse(.rightMouseDragged, .right) }
                else if buttons.contains(2) { mouse(.otherMouseDragged, .center) }
                else { mouse(.mouseMoved, .left) }
            case 4:
                guard data[1] < 3, data[2] <= 1, data[3] <= 2 else { return nil }
                button(data[1], down:data[2] == 1, count: max(1,Int(data[3])))
            case 5:
                let delta = max(-20,min(20,Int32(Int16(bitPattern:a))))
                if delta != 0, let e = CGEvent(scrollWheelEvent2Source:source,units:.line,wheelCount:1,
                                               wheel1:delta,wheel2:0,wheel3:0) {
                    e.location = point; e.flags = flags; emit(e)
                }
            case 6:
                guard a < 128, data[3] <= 1 else { return nil }
                key(a, down:data[3] == 1)
            default: break
            }
        default: break
        }
        return nil
    }

    private var flags: CGEventFlags {
        var result: CGEventFlags = []
        if keys.contains(56) || keys.contains(60) { result.insert(.maskShift) }
        if keys.contains(59) || keys.contains(62) { result.insert(.maskControl) }
        if keys.contains(58) || keys.contains(61) { result.insert(.maskAlternate) }
        if keys.contains(55) || keys.contains(54) { result.insert(.maskCommand) }
        return result
    }
    private func key(_ k: UInt16, down: Bool) {
        let repeated = keys.contains(k)
        if down { keys.insert(k) } else if keys.remove(k) == nil { return }
        guard let e = CGEvent(keyboardEventSource:source,virtualKey:k,keyDown:down) else { return }
        if [54,55,56,58,59,60,61,62].contains(k) { e.type = .flagsChanged }
        e.flags = flags
        if down && repeated { e.setIntegerValueField(.keyboardEventAutorepeat,value:1) }
        emit(e)
    }
    private func mouse(_ type: CGEventType, _ button: CGMouseButton, count: Int = 1) {
        guard let e = CGEvent(mouseEventSource:source,mouseType:type,mouseCursorPosition:point,mouseButton:button) else { return }
        e.flags = flags
        e.setIntegerValueField(.mouseEventClickState,value:Int64(count))
        emit(e)
    }
    private func button(_ which: UInt8, down: Bool, count: Int = 1) {
        if down { guard buttons.insert(which).inserted else { return } }
        else { guard buttons.remove(which) != nil else { return } }
        switch which {
        case 0: mouse(down ? .leftMouseDown : .leftMouseUp,.left,count:count)
        case 1: mouse(down ? .rightMouseDown : .rightMouseUp,.right,count:count)
        default: mouse(down ? .otherMouseDown : .otherMouseUp,.center,count:count)
        }
    }
    func expire() { if let lease, now() >= lease { release() } }
    private func release() {
        guard lease != nil else { return }
        for k in Array(keys) { key(k,down:false) }
        for b in Array(buttons) { button(b,down:false) }
        lease = nil
        state?("Готово. Подведи курсор к краю второго экрана.")
    }
    func stop() { release(); enabled = false }
}
