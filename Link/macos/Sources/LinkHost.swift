import AppKit
import Darwin
import ApplicationServices

final class LinkHost {
    let board: NSPasteboard
    let helper: URL
    var state: ((String, String?) -> Void)?
    private var child: Process?
    private var channels: [Pipe] = []
    private var timer: Timer?
    private var generation = UUID()
    private var incoming = Data()
    private var diagnostic = ""
    private var handled = 0
    private var paired = false
    private var pending: Data?
    private var controlReply: Data?
    private var input: MacInput?
    private let makeInput: () -> MacInput
    var controlStatus: ((String) -> Void)?
    var connected: Bool { paired }

    func allowControl(_ enabled: Bool) {
        if enabled && paired {
            if input == nil {
                let bridge = makeInput()
                bridge.state = { [weak self] in self?.controlStatus?($0) }
                input = bridge
            }
            input?.allow()
        } else {
            input?.stop()
            input = nil
            controlStatus?("Управление выключено.")
        }
    }
    private var writing = false
    private let writer = DispatchQueue(label: "clipdeck.link.writer")

    init(board: NSPasteboard = .general, helper: URL, makeInput: @escaping () -> MacInput = { MacInput() }) {
        self.makeInput = makeInput
        self.board = board
        self.helper = helper
    }

    static func localIPv4() -> String {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return "127.0.0.1" }
        defer { freeifaddrs(list) }
        var node = list
        var other: String?
        while let entry = node {
            defer { node = entry.pointee.ifa_next }
            guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  Int32(entry.pointee.ifa_flags) & IFF_UP != 0,
                  Int32(entry.pointee.ifa_flags) & IFF_LOOPBACK == 0 else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &name, socklen_t(name.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let value = String(cString: name)
            guard value.hasPrefix("192.168.") || value.hasPrefix("10.") ||
                (value.hasPrefix("172.") && value.split(separator: ".").dropFirst().first.flatMap({Int($0)}).map({ (16...31).contains($0) }) == true)
            else { continue }
            if String(cString: entry.pointee.ifa_name) == "en0" { return value }
            if other == nil { other = value }
        }
        return other ?? "127.0.0.1"
    }

    func start(on ip: String) {
        precondition(Thread.isMainThread)
        stop(notify: false)
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            state?("Не найден модуль ClipDeck Link.", nil); return
        }
        let run = generation
        let p = Process()
        let input = Pipe(), output = Pipe(), stderr = Pipe()
        p.executableURL = helper
        p.arguments = ["session-pin","host","\(ip):0"]
        // Do not pass unrelated environment secrets through to the helper.
        p.environment = [:]
        p.standardInput = input
        p.standardOutput = output
        p.standardError = stderr
        channels = [input, output, stderr]
        child = p
        for (fh, isError) in [(output.fileHandleForReading,false),(stderr.fileHandleForReading,true)] {
            fh.readabilityHandler = { [weak self] handle in
                let d = handle.availableData
                if d.isEmpty { handle.readabilityHandler = nil; return }
                DispatchQueue.main.async {
                    guard let self, self.generation == run else { return }
                    if isError { self.consumeStatus(d) } else { self.consumeFrames(d) }
                }
            }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == run else { return }
                self.stop(notify: false)
                self.state?("Связь закрыта. Для нового подключения создай новый код.", nil)
            }
        }
        do {
            try p.run()
            state?("Подготовка соединения…", nil)
        } catch {
            stop(notify: false)
            state?("Не удалось запустить соединение.", nil)
        }
    }

    private func consumeStatus(_ data: Data) {
        diagnostic += String(decoding: data, as: UTF8.self)
        guard diagnostic.utf8.count < 8192 else { stop(); return }
        while let newline = diagnostic.firstIndex(of: "\n") {
            let line = String(diagnostic[..<newline])
            diagnostic.removeSubrange(...newline)
            if line.hasPrefix("READY ") {
                let words = line.split(separator: " ")
                if words.count == 3, words[2].hasPrefix("PIN=") {
                    let code = String(words[2].dropFirst(4))
                    state?("Выбери этот компьютер на втором устройстве и введи код. Он действует минуту.", code)
                }
            } else if line == "PAIRED" {
                paired = true
                handled = board.changeCount // Never sync the pre-existing item.
                timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in self?.poll(); self?.input?.expire() }
                state?("Подключено. Новые копирования передаются по локальной сети.", nil)
            }
        }
    }

    private func consumeFrames(_ data: Data) {
        incoming.append(data)
        while incoming.count >= 10 {
            let h = Array(incoming.prefix(10))
            let len = h[6...9].reduce(0) { ($0 << 8) | Int($1) }
            guard h.prefix(5).elementsEqual([67,68,76,75,1]) else { stop(); return }
            if h[5] == 3 {
                guard len == 5 else { stop(); return }
                if incoming.count < 15 { return }
                let message = Array(incoming.dropFirst(10).prefix(5))
                incoming = Data(incoming.dropFirst(15))
                if paired {
                    let result = input?.consume(message) ?? (message[0] == 1 ? 8 : nil)
                    if let result {
                        controlReply = Data([67,68,76,75,1,3,0,0,0,5,result,0,0,0,0])
                        flush()
                    }
                }
                continue
            }
            guard let kind = LinkedClipboard.Kind(rawValue:h[5]),
                  len > 0, len <= (kind == .text ? LinkedClipboard.maxText : LinkedClipboard.maxPNG)
            else { stop(); return }
            if incoming.count < 10 + len { return }
            let frame = Data(incoming.prefix(10+len))
            incoming = Data(incoming.dropFirst(10+len))
            guard let packet = try? LinkedClipboard.decode(frame) else { stop(); return }
            if packet.kind == .text && packet.bytes.starts(with: Data("CLD1|".utf8)) { continue }
            if packet.write(board) { handled = board.changeCount }
        }
    }

    private func poll() {
        guard paired, handled != board.changeCount else { return }
        handled = board.changeCount
        guard let packet = LinkedClipboard.from(board) else { return }
        if packet.kind == .text && packet.bytes.starts(with: Data("CLD1|".utf8)) { return }
        pending = packet.encode() // At most one unsent update.
        flush()
    }

    private func flush() {
        guard !writing, let p = controlReply ?? pending, let pipe = channels.first else { return }
        let run = generation
        if controlReply != nil { controlReply = nil } else { pending = nil }
        writing = true
        writer.async { [weak self] in
            let ok: Bool
            do { try pipe.fileHandleForWriting.write(contentsOf: p); ok = true }
            catch { ok = false }
            DispatchQueue.main.async {
                guard let self, self.generation == run else { return }
                self.writing = false
                if ok { self.flush() } else { self.stop() }
            }
        }
    }

    func stop(notify: Bool = true) {
        generation = UUID()
        paired = false
        allowControl(false)
        controlReply = nil
        incoming = Data()
        diagnostic = ""
        pending = nil
        writing = false
        timer?.invalidate()
        timer = nil
        if let child, child.isRunning { child.terminate() }
        child = nil
        if !channels.isEmpty {
            let old = channels
            for pipe in old.dropFirst() { pipe.fileHandleForReading.readabilityHandler = nil }
            writer.async { try? old.first?.fileHandleForWriting.close() }
        }
        channels = []
        if notify { state?("Отключено.", nil) }
    }
}

final class LinkPanel: NSObject, NSWindowDelegate {
    private let host: LinkHost
    private var panel: NSPanel?
    private let indicator = NSTextField(wrappingLabelWithString: "Начни сопряжение и введи код на втором компьютере.")
    private let code = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "○  Нет связи")
    private let controlHint = NSTextField(wrappingLabelWithString: "После подключения переход через край включается автоматически.")
    private let paper = NSColor(srgbRed:0.97,green:0.96,blue:0.94,alpha:1)
    private let muted = NSColor(srgbRed:0.64,green:0.72,blue:0.79,alpha:1)
    private let accent = NSColor(srgbRed:0.42,green:0.89,blue:0.76,alpha:1)
    private let jade = NSColor(srgbRed:0.57,green:0.84,blue:0.70,alpha:1)
    private lazy var permissionButton = NSButton(title:"Открыть универсальный доступ", target:self, action:#selector(openAccessibility))
    private lazy var beginButton = NSButton(title:"Начать сопряжение", target:self, action:#selector(begin))
    private lazy var stopButton = NSButton(title:"Отключить", target:self, action:#selector(disconnect))

    convenience init(helper: URL) { self.init(host: LinkHost(helper: helper)) }

    init(host: LinkHost) {
        self.host = host
        super.init()
        host.state = { [weak self] message, pair in
            guard let self else { return }
            let connected = self.host.connected
            self.badge.stringValue = connected ? "●  На связи" : (pair == nil ? "○  Нет связи" : "○  Ожидание")
            self.badge.textColor = connected ? self.jade : self.muted
            self.beginButton.isEnabled = !connected
            self.stopButton.isEnabled = connected || pair != nil || message.hasPrefix("Подготовка")
            self.indicator.stringValue = message
            self.code.stringValue = pair ?? ""
            self.beginButton.title = pair == nil ? "Начать сопряжение" : "Новый код"
            self.beginButton.isHidden = connected
            self.stopButton.isHidden = !connected && pair == nil && !message.hasPrefix("Подготовка")
            self.code.isHidden = pair == nil
            if connected { self.host.allowControl(true) }
            else {
                self.permissionButton.isHidden = CGPreflightPostEventAccess()
                self.controlHint.stringValue = "Переход включается после сопряжения."
            }
        }
        host.controlStatus = { [weak self] message in
            guard let self, self.host.connected else { return }
            let needsAccess = !CGPreflightPostEventAccess()
            self.permissionButton.isHidden = !needsAccess
            if message.hasPrefix("Готово") {
                self.controlHint.stringValue = "Переход через край готов. Сторону экрана можно изменить на втором компьютере."
            } else {
                self.controlHint.stringValue = message
            }
        }
    }

    private func card(views: [NSView], horizontal: Bool = false) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(srgbRed:0.103,green:0.135,blue:0.177,alpha:1).cgColor
        v.layer?.borderColor = NSColor(srgbRed:0.17,green:0.22,blue:0.28,alpha:1).cgColor
        v.layer?.borderWidth = 1
        v.layer?.cornerRadius = 14
        let stack = NSStackView(views:views)
        stack.orientation = horizontal ? .horizontal : .vertical
        stack.alignment = horizontal ? .centerY : .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo:v.topAnchor,constant:17),
            stack.bottomAnchor.constraint(equalTo:v.bottomAnchor,constant:-17),
            stack.leadingAnchor.constraint(equalTo:v.leadingAnchor,constant:18),
            stack.trailingAnchor.constraint(equalTo:v.trailingAnchor,constant:-18)
        ])
        return v
    }

    func show(activate: Bool = true) {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x:0,y:0,width:486,height:348),
                            styleMask:[.titled,.closable,.utilityWindow], backing:.buffered,defer:false)
            p.title = "ClipDeck Link"
            p.delegate = self
            p.isReleasedWhenClosed = false
            p.appearance = NSAppearance(named:.darkAqua)
            p.backgroundColor = NSColor(srgbRed:0.059,green:0.084,blue:0.110,alpha:1)
            let title = NSTextField(labelWithString: "ClipDeck Link")
            title.font = .systemFont(ofSize:23,weight:.semibold)
            title.textColor = paper
            let intro = NSTextField(labelWithString: "Связь между компьютерами")
            intro.font = .systemFont(ofSize:12)
            intro.textColor = muted
            let names = NSStackView(views:[title,intro])
            names.orientation = .vertical
            names.alignment = .leading
            names.spacing = 2
            let emblem = NSView()
            emblem.wantsLayer = true
            emblem.layer?.backgroundColor = accent.withAlphaComponent(0.13).cgColor
            emblem.layer?.borderColor = accent.withAlphaComponent(0.52).cgColor
            emblem.layer?.borderWidth = 1
            emblem.layer?.cornerRadius = 9
            let symbol = NSImageView(image: NSImage(systemSymbolName:"rectangle.on.rectangle", accessibilityDescription:nil) ?? NSImage())
            symbol.contentTintColor = accent
            symbol.translatesAutoresizingMaskIntoConstraints = false
            emblem.addSubview(symbol)
            NSLayoutConstraint.activate([
                emblem.widthAnchor.constraint(equalToConstant:34),
                emblem.heightAnchor.constraint(equalToConstant:34),
                symbol.centerXAnchor.constraint(equalTo:emblem.centerXAnchor),
                symbol.centerYAnchor.constraint(equalTo:emblem.centerYAnchor),
                symbol.widthAnchor.constraint(equalToConstant:19),
                symbol.heightAnchor.constraint(equalToConstant:19)
            ])
            let header = NSStackView(views:[emblem,names,NSView(),badge])
            header.orientation = .horizontal
            header.alignment = .centerY
            header.spacing = 10
            badge.font = .systemFont(ofSize:12,weight:.semibold)
            badge.textColor = muted
            indicator.font = .systemFont(ofSize:13)
            indicator.textColor = paper
            code.isSelectable = false
            code.isHidden = true
            code.font = .monospacedDigitSystemFont(ofSize:31,weight:.semibold)
            code.textColor = accent
            beginButton.bezelStyle = .rounded
            beginButton.contentTintColor = accent
            stopButton.bezelStyle = .rounded
            stopButton.isEnabled = host.connected
            stopButton.isHidden = !host.connected
            let row = NSStackView(views:[beginButton, stopButton])
            row.orientation = .horizontal
            row.spacing = 10
            let heading = NSTextField(labelWithString:"Подключение")
            heading.font = .systemFont(ofSize:17,weight:.semibold)
            heading.textColor = paper
            let connection = card(views:[heading, code, indicator, row])
            let flow = NSTextField(labelWithString:"Управление через край")
            flow.font = .systemFont(ofSize:15,weight:.semibold)
            flow.textColor = paper
            controlHint.font = .systemFont(ofSize:13)
            controlHint.textColor = muted
            permissionButton.bezelStyle = .rounded
            permissionButton.contentTintColor = accent
            permissionButton.isHidden = CGPreflightPostEventAccess()
            let access = card(views:[flow,controlHint,permissionButton])
            let stack = NSStackView(views:[header,connection,access])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 13
            stack.translatesAutoresizingMaskIntoConstraints = false
            let content = NSView()
            content.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo:content.topAnchor,constant:22),
                stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:24),
                stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-24)
            ])
            for item in [header as NSView, connection, access] {
                item.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive = true
            }
            p.contentView = content
            p.center()
            panel = p
        }
        if activate {
            NSApp.activate(ignoringOtherApps:true)
            panel?.makeKeyAndOrderFront(nil)
        } else {
            panel?.orderFront(nil)
        }
    }

    @objc private func openAccessibility() {
        guard let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    func startPairingIfIdle() { if !host.connected { begin() } }

    @objc private func begin() { host.start(on:LinkHost.localIPv4()) }
    @objc func disconnect() { host.stop() }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    var isVisible: Bool { panel?.isVisible == true }
    func hideFromWindowControl() { panel?.performClose(nil) }
}
