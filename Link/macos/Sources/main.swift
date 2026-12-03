import AppKit
import SwiftUI
import Carbon.HIToolbox
import CryptoKit
import ImageIO

private enum AppInfo {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "ClipDeck"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
}

struct Shortcut: Codable, Equatable {
    let key: UInt32
    let mods: UInt32
    let caption: String

    static let standard = Shortcut(key: UInt32(kVK_ANSI_V), mods: UInt32(optionKey), caption: "⌥V")
    static let fallback = Shortcut(key: UInt32(kVK_ANSI_V), mods: UInt32(controlKey | shiftKey), caption: "⌃⇧V")

    static func from(_ e: NSEvent) -> Shortcut? {
        let f = e.modifierFlags
        guard f.contains(.command) || f.contains(.control) || f.contains(.option) else { return nil }
        // Keep native Paste and other unmodified or Command-only shortcuts available.
        guard !(f.contains(.command) && !f.contains(.control) && !f.contains(.option) && !f.contains(.shift)) else { return nil }
        let label: String
        switch Int(e.keyCode) {
        case kVK_Space: label = "Пробел"
        case kVK_Return, kVK_ANSI_KeypadEnter: label = "↩"
        case kVK_Tab: label = "⇥"
        case kVK_Delete: label = "⌫"
        case kVK_LeftArrow: label = "←"
        case kVK_RightArrow: label = "→"
        case kVK_UpArrow: label = "↑"
        case kVK_DownArrow: label = "↓"
        default:
            guard let char = e.charactersIgnoringModifiers?.uppercased(), char.count == 1,
                  char.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 })
            else { return nil }
            label = char
        }
        var mask: UInt32 = 0
        var glyphs = ""
        for (flag, carbon, glyph) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
                                      (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")] {
            if f.contains(flag) { mask |= UInt32(carbon); glyphs += glyph }
        }
        return Shortcut(key: UInt32(e.keyCode), mods: mask, caption: glyphs + label)
    }
}

private let deckWidth: CGFloat = 410
private let deckHeight: CGFloat = 490
private let accent = Color(red: 0.42, green: 0.89, blue: 0.76)
private let ink = Color(red: 0.059, green: 0.084, blue: 0.110)
private let surface = Color(red: 0.103, green: 0.135, blue: 0.177)
private let muted = Color(red: 0.64, green: 0.72, blue: 0.79)

enum PasteCheck: Equatable {
    case wait, send, noPermission, newClipboard, targetClosed, noFocus
}

struct PasteHandoff {
    private var focusedSamples = 0
    private var remaining = 16

    mutating func sample(focused: Bool, permission: Bool, clipboardUnchanged: Bool, targetAlive: Bool) -> PasteCheck {
        guard permission else { return .noPermission }
        guard clipboardUnchanged else { return .newClipboard }
        guard targetAlive else { return .targetClosed }
        if focused { focusedSamples += 1 } else { focusedSamples = 0 }
        if focusedSamples >= 2 { return .send }
        remaining -= 1
        return remaining > 0 ? .wait : .noFocus
    }
}

enum DismissMode: String, CaseIterable {
    case outsideClick, pointerExit

    var title: String {
        switch self {
        case .outsideClick: return "По клику снаружи"
        case .pointerExit: return "При выходе курсора"
        }
    }
}

struct PointerExit {
    private var entered = false
    private var leftAt: TimeInterval?
    mutating func update(inside: Bool, now: TimeInterval) -> Bool {
        if inside { entered = true; leftAt = nil; return false }
        guard entered else { return false }
        guard let since = leftAt else { leftAt = now; return false }
        return now - since >= 0.22
    }
}

enum Kind: String, CaseIterable {
    case text = "Текст", image = "Фото", files = "Файлы", link = "Ссылка"
    var symbol: String {
        switch self {
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .files: return "doc.on.doc"
        case .link: return "link"
        }
    }
}

struct Flavor {
    let type: NSPasteboard.PasteboardType
    let data: Data
}

struct Clip: Identifiable {
    let id = UUID()
    let time = Date()
    let kind: Kind
    let title: String
    let detail: String
    let groups: [[Flavor]]
    let preview: NSImage?
    let size: Int
    let digest: SHA256.Digest

    static let maxEntry = 24 * 1024 * 1024
    static let types: [NSPasteboard.PasteboardType] = [
        .string, .URL, .fileURL, .rtf, .html, .png, .tiff,
        .init("public.jpeg"), .init("public.heic"), .init("org.webmproject.webp"), .init("com.compuserve.gif")
    ]
    static let imageTypes = Set(types.dropFirst(5))
    static let ignored = Set(["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                              "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
                              "com.typeit4me.clipping"])

    static func read(_ board: NSPasteboard) -> Clip? {
        guard let items = board.pasteboardItems, !items.isEmpty, items.count <= 100,
              !items.contains(where: { $0.types.contains(where: { ignored.contains($0.rawValue) }) })
        else { return nil }
        var size = 0
        var groups: [[Flavor]] = []
        let hasFiles = items.contains { $0.types.contains(.fileURL) }
        for item in items {
            var group: [Flavor] = []
            var hasImage = false
            for type in types where item.types.contains(type) {
                if hasFiles && type != .fileURL { continue }
                if !hasFiles && hasImage && imageTypes.contains(type) { continue }
                guard let data = item.data(forType: type), !data.isEmpty else { continue }
                guard data.count <= maxEntry - size else { continue }
                size += data.count
                group.append(Flavor(type: type, data: data))
                if imageTypes.contains(type) { hasImage = true }
            }
            if !group.isEmpty { groups.append(group) }
        }
        guard !groups.isEmpty else { return nil }
        let all = groups.flatMap { $0 }
        let plain = decoded(all.first { $0.type == .string })
        let link = decoded(all.first { $0.type == .URL })
        let fileNames = all.filter { $0.type == .fileURL }.compactMap { flavor -> String? in
            guard let raw = decoded(flavor), let fileURL = URL(string: raw), fileURL.isFileURL else { return nil }
            return fileURL.lastPathComponent
        }
        var kind: Kind
        var label: String
        var detail = ""
        var preview: NSImage?
        if !fileNames.isEmpty {
            kind = .files
            label = fileNames.prefix(4).joined(separator: ", ")
            detail = fileNames.count == 1 ? "Файл из Finder" : "Файлов: \(fileNames.count)"
        } else if let image = all.first(where: { imageTypes.contains($0.type) }),
                  let source = CGImageSourceCreateWithData(image.data as CFData, nil),
                  let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 320
                  ] as CFDictionary) {
            kind = .image
            label = "Скопированное изображение"
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
                detail = "\(w) × \(h) px"
            }
            preview = NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
        } else if let url = link ?? plain, let parsed = URL(string: url), ["https", "http"].contains(parsed.scheme?.lowercased() ?? ""), parsed.host != nil {
            kind = .link
            label = url
            detail = parsed.host ?? ""
        } else if let plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            kind = .text
            label = plain
            detail = all.contains(where: { $0.type == .rtf || $0.type == .html }) ? "С форматированием" : ""
        } else if all.contains(where: { $0.type == .rtf || $0.type == .html }) {
            kind = .text
            label = "Форматированный текст"
        } else { return nil }
        var sha = SHA256()
        for group in groups {
            sha.update(data: Data("item\0".utf8))
            for flavor in group {
                sha.update(data: Data("\(flavor.type.rawValue):\(flavor.data.count)\0".utf8))
                sha.update(data: flavor.data)
            }
        }
        return Clip(kind: kind, title: label, detail: detail, groups: groups, preview: preview, size: size, digest: sha.finalize())
    }

    private static func decoded(_ flavor: Flavor?) -> String? {
        flavor.flatMap { String(data: $0.data, encoding: .utf8) }
    }

    @discardableResult func write(_ board: NSPasteboard) -> Bool {
        let items = groups.map { group -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for flavor in group { item.setData(flavor.data, forType: flavor.type) }
            return item
        }
        board.clearContents()
        return board.writeObjects(items)
    }
}

final class History: ObservableObject {
    @Published var clips: [Clip] = []
    @Published private(set) var pinned: Set<UUID> = []
    @Published private(set) var historyLimit = 40
    @Published var limitHint: String?
    static let limits = [10, 20, 40, 80]
    var changeHistoryLimit: (Int) -> Void = { _ in }
    @Published var query = ""
    @Published var filter: Kind?
    @Published var selected: UUID?
    @Published var recording = false
    @Published var hotkey = ""
    @Published var denied = false
    @Published var feedback: String?
    @Published var confirmClear = false
    @Published var settingsOpen = false
    @Published var capturingKey = false
    @Published var keyHint: String?
    @Published var dismissMode: DismissMode = .outsideClick
    var changeDismissMode: (DismissMode) -> Void = { _ in }
    @Published var autoPaste = false
    @Published var canAutoPaste = false
    var changeAutoPaste: (Bool) -> Void = { _ in }
    var authorizeAutoPaste: () -> Void = {}
    var resetKey: () -> Void = {}
    var about: () -> Void = {}
    var selectEntry: (Clip) -> Void = { _ in }
    private let board: NSPasteboard
    private var lastChange: Int
    private var timer: Timer?
    var close: () -> Void = {}

    init(board: NSPasteboard = .general) { self.board = board; lastChange = board.changeCount }

    var visible: [Clip] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let ordered = clips.filter { pinned.contains($0.id) } + clips.filter { !pinned.contains($0.id) }
        return ordered.filter {
            (filter == nil || $0.kind == filter) &&
            (q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) || $0.detail.localizedCaseInsensitiveContains(q))
        }
    }

    func start() {
        guard !recording else { return }
        lastChange = board.changeCount
        recording = true
        let timer = Timer(timeInterval: 0.45, repeats: true) { [weak self] _ in self?.poll() }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        recording = false
        denied = false
    }

    func togglePinned(_ id: UUID) {
        guard clips.contains(where: { $0.id == id }) else { return }
        if pinned.contains(id) { pinned.remove(id) }
        else { pinned.insert(id) }
        limitHint = nil
    }

    @discardableResult func setLimit(_ value: Int) -> Bool {
        guard Self.limits.contains(value) else { return false }
        guard value >= pinned.count else {
            limitHint = "Сначала открепи часть записей. Закреплённых: \(pinned.count)."
            return false
        }
        limitHint = nil
        historyLimit = value
        trim()
        return true
    }

    private func trim() {
        let fixed = clips.filter { pinned.contains($0.id) }
        var budget = 64 * 1024 * 1024 - fixed.reduce(0) { $0 + $1.size }
        var slots = historyLimit - fixed.count
        var kept = Set(fixed.map(\.id))
        for entry in clips where !pinned.contains(entry.id) {
            guard slots > 0 else { break }
            if entry.size <= budget {
                kept.insert(entry.id)
                budget -= entry.size
                slots -= 1
            }
        }
        clips.removeAll { !kept.contains($0.id) }
        if !visible.contains(where: { $0.id == selected }) { resetSelection() }
    }

    func poll() {
        guard recording else { return }
        if #available(macOS 15.4, *) {
            let blocked = board.name == .general && board.accessBehavior == .alwaysDeny
            if blocked != denied { denied = blocked }
            if blocked { return }
        }
        let before = board.changeCount
        guard before != lastChange else { return }
        let clip = Clip.read(board)
        guard before == board.changeCount else { return }
        lastChange = before
        guard let clip else { return }
        if clips.contains(where: { $0.digest == clip.digest && pinned.contains($0.id) }) { return }
        clips.removeAll { $0.digest == clip.digest }
        clips.insert(clip, at: 0)
        trim()
    }

    func resetSelection() { selected = visible.first?.id }
    func move(_ direction: Int) {
        let list = visible
        guard !list.isEmpty else { return }
        guard let index = list.firstIndex(where: { $0.id == selected }) else {
            selected = direction < 0 ? list.last?.id : list.first?.id
            return
        }
        selected = list[max(0, min(list.count - 1, index + direction))].id
    }
    @discardableResult func restore(_ entry: Clip, dismiss: Bool = true) -> Bool {
        let success = entry.write(board)
        lastChange = board.changeCount
        if success {
            if dismiss { close() }
        } else { feedback = "Не получилось вернуть запись в буфер." }
        return success
    }
    func remove(_ id: UUID) {
        pinned.remove(id); limitHint = nil
        clips.removeAll { $0.id == id }; if selected == id { resetSelection() }
    }
    func clear() { pinned.removeAll(); limitHint = nil; clips.removeAll(); selected = nil; lastChange = board.changeCount }
}

private final class FirstClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class CardTargets: NSView {
    let selectButton = FirstClickButton()
    let pinButton = FirstClickButton()
    var select: () -> Void = {}
    var togglePin: () -> Void = {}
    var copy: () -> Void = {}
    var remove: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        for button in [selectButton, pinButton] {
            button.title = ""
            button.isBordered = false
            button.isTransparent = true
            button.target = self
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
        }
        selectButton.action = #selector(selectEntry)
        pinButton.action = #selector(pinEntry)
        NSLayoutConstraint.activate([
            selectButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            selectButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            selectButton.topAnchor.constraint(equalTo: topAnchor),
            selectButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            pinButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            pinButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            pinButton.widthAnchor.constraint(equalToConstant: 40),
            pinButton.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    required init?(coder: NSCoder) { nil }
    @objc func selectEntry() { select() }
    @objc func pinEntry() { togglePin() }
    @objc func copyEntry() { copy() }
    @objc func removeEntry() { remove() }

    func labels(entry: String, pin: String, help: String) {
        selectButton.setAccessibilityLabel(entry)
        selectButton.setAccessibilityHelp(help)
        pinButton.setAccessibilityLabel(pin)
        pinButton.toolTip = pin
        let menu = NSMenu()
        for (title, action) in [("Скопировать без вставки", #selector(copyEntry)),
                                 (pin, #selector(pinEntry)), ("Удалить из истории", #selector(removeEntry))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        selectButton.menu = menu
        pinButton.menu = menu
    }
}

private struct CardHitLayer: NSViewRepresentable {
    let title: String
    let pin: String
    let help: String
    let onSelect: () -> Void
    let onPin: () -> Void
    let onCopy: () -> Void
    let onRemove: () -> Void

    func makeNSView(context: Context) -> CardTargets { CardTargets(frame: .zero) }
    func updateNSView(_ view: CardTargets, context: Context) {
        view.select = onSelect
        view.togglePin = onPin
        view.copy = onCopy
        view.remove = onRemove
        view.labels(entry: title, pin: pin, help: help)
    }
}

struct DeckView: View {
    @ObservedObject var state: History
    @ObservedObject var updates: UpdateChecker
    @FocusState private var searchFocused: Bool
    private let clock = Date.FormatStyle(date: .omitted, time: .shortened)

    var body: some View {
        VStack(spacing: 0) {
            header
            if state.settingsOpen {
                settings
            } else {
                tools
                content
                footer
            }
        }
        .frame(width: deckWidth, height: deckHeight)
        .background(ink)
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .onChange(of: state.query) { _ in state.resetSelection() }
        .onChange(of: state.filter) { _ in state.resetSelection() }
        .alert("Очистить историю?", isPresented: $state.confirmClear) {
            Button("Отмена", role: .cancel) {}
            Button("Очистить", role: .destructive) { state.clear() }
        } message: { Text("Текущий системный буфер останется без изменений.") }
    }

    private var header: some View {
        HStack(spacing: 13) {
            Image(systemName: "clipboard.fill").font(.system(size: 20, weight: .semibold))
                .foregroundStyle(ink).frame(width: 42, height: 42)
                .background(accent, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("ClipDeck").font(.system(size: 23, weight: .bold))
                Text("История буфера обмена").font(.system(size: 12)).foregroundStyle(muted)
            }
            Spacer()
            Button {
                state.settingsOpen.toggle()
                state.capturingKey = false
            } label: {
                HStack(spacing: 5) {
                    if !state.hotkey.isEmpty { key(state.hotkey) }
                    Image(systemName: "gearshape").font(.system(size: 15, weight: .medium))
                }.frame(minWidth: 34, minHeight: 32)
            }.buttonStyle(.plain).foregroundStyle(muted).accessibilityLabel("Настройки").help("Настройки")
            Button { state.close() } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 30, height: 32)
            }.buttonStyle(.plain).foregroundStyle(muted).accessibilityLabel("Закрыть окно")
        }.padding(.horizontal, 21).padding(.vertical, 17)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Настройки").font(.system(size: 19, weight: .semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Скрывать окно истории").font(.system(size: 14, weight: .semibold))
                Picker("Скрывать окно истории", selection: Binding(get: { state.dismissMode }, set: state.changeDismissMode)) {
                    ForEach(DismissMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                }.labelsHidden().pickerStyle(.segmented)
                Text(state.dismissMode == .outsideClick
                     ? "Окно останется открытым, пока ты не кликнешь за его пределами."
                     : "После того как курсор побывает в окне, отведи его за край.")
                    .font(.system(size: 12)).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(surface, in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 10) {
                Text("Сочетание для истории").font(.system(size: 14, weight: .semibold))
                HStack(spacing: 12) {
                    Button {
                        state.capturingKey.toggle()
                        state.keyHint = nil
                    } label: {
                        Text(state.capturingKey ? "Нажми сочетание…" : (state.hotkey.isEmpty ? "Назначить" : state.hotkey))
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(ink).padding(.horizontal, 12).frame(height: 34)
                            .background(accent, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).accessibilityLabel("Записать новое сочетание")
                    Button("По умолчанию") { state.resetKey() }.buttonStyle(.plain).foregroundStyle(accent)
                }
                Text(state.keyHint ?? "Кликни по сочетанию и нажми новые клавиши. Esc отменяет запись; ⌘V остаётся обычной вставкой.")
                    .font(.system(size: 12)).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(surface, in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Вставлять автоматически", isOn: Binding(get: { state.autoPaste }, set: state.changeAutoPaste))
                    .toggleStyle(.switch).tint(accent).font(.system(size: 14, weight: .semibold))
                Text(state.autoPaste && !state.canAutoPaste
                     ? "Для автовставки разреши ClipDeck в настройках Универсального доступа. Пока можно выбрать запись и нажать ⌘V вручную."
                     : "Клик или Enter вставит выбранную запись в предыдущее приложение. Без автовставки запись возвращается в буфер для ⌘V.")
                    .font(.system(size: 12)).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                if state.autoPaste && !state.canAutoPaste {
                    Button("Открыть Универсальный доступ") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }.buttonStyle(.plain).foregroundStyle(accent)
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(surface, in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 8) {
                Text("История").font(.system(size: 14, weight: .semibold))
                Picker("Лимит записей", selection: Binding(get: { state.historyLimit }, set: state.changeHistoryLimit)) {
                    ForEach(History.limits, id: \.self) { limit in Text("\(limit)").tag(limit) }
                }.pickerStyle(.menu)
                Text(state.limitHint ?? "Закреплённые записи входят в лимит и хранятся до выхода из ClipDeck.")
                    .font(.system(size: 12)).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(surface, in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 8) {
                Text("Обновления").font(.system(size: 14, weight: .semibold))
                Toggle("Проверять автоматически", isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
                    .toggleStyle(.switch).tint(accent)
                Text(updates.status).font(.system(size: 12)).foregroundStyle(muted)
                HStack {
                    Button("Проверить сейчас") { updates.check() }
                        .buttonStyle(.plain).foregroundStyle(accent).disabled(updates.isChecking)
                    Spacer()
                    if let url = updates.url { Link("Открыть GitHub", destination: url).foregroundStyle(accent) }
                }.font(.system(size: 12, weight: .semibold))
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(surface, in: RoundedRectangle(cornerRadius: 11))
                }
            }
            HStack {
                Button("Назад к истории") {
                    state.capturingKey = false
                    state.settingsOpen = false
                }.buttonStyle(.plain).foregroundStyle(accent)
                Spacer()
                Button("О ClipDeck · \(AppInfo.version)") { state.about() }
                    .buttonStyle(.plain).foregroundStyle(muted)
            }
        }.padding(.horizontal, 21).padding(.bottom, 19).frame(maxHeight: .infinity)
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(muted).accessibilityHidden(true)
                TextField("Найти в истории", text: $state.query).textFieldStyle(.plain)
                    .focused($searchFocused).font(.system(size: 14))
                if !state.query.isEmpty {
                    Button { state.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Сбросить поиск")
                }
            }
            .padding(.horizontal, 12).frame(height: 39)
            .background(surface, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(searchFocused ? accent : .white.opacity(0.10)))
            HStack(spacing: 7) {
                chip("Всё", nil)
                ForEach(Kind.allCases, id: \.self) { item in chip(item.rawValue, item) }
                Spacer()
                Text("\(state.visible.count)").font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(muted).accessibilityLabel("Записей: \(state.visible.count)")
            }
        }.padding(.horizontal, 21).padding(.bottom, 13)
    }

    private func chip(_ title: String, _ kind: Kind?) -> some View {
        let active = state.filter == kind
        return Button { state.filter = kind } label: {
            Text(title).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 11).frame(height: 28)
                .foregroundStyle(active ? ink : muted)
                .background(active ? accent : surface, in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder private var content: some View {
        if state.visible.isEmpty {
            VStack(spacing: 11) {
                Image(systemName: state.denied ? "lock.shield" : (state.clips.isEmpty ? "square.on.square" : "magnifyingglass"))
                    .font(.system(size: 25, weight: .medium)).foregroundStyle(accent)
                    .frame(width: 58, height: 58).background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
                Text(emptyTitle).font(.system(size: 17, weight: .semibold))
                Text(emptyDetail).font(.system(size: 13)).foregroundStyle(muted)
                    .multilineTextAlignment(.center).lineSpacing(4).frame(maxWidth: 326)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 21)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(state.visible) { entry in row(entry).id(entry.id) }
                    }.padding(.horizontal, 21).padding(.vertical, 2)
                }
                .onChange(of: state.selected) { id in if let id { proxy.scrollTo(id) } }
            }
        }
    }

    private var emptyTitle: String {
        if state.denied { return "Доступ к буферу отключён" }
        if !state.clips.isEmpty { return "Ничего не найдено" }
        return "Здесь появятся копии"
    }
    private var emptyDetail: String {
        if state.denied { return "Разреши ClipDeck читать буфер в системных настройках macOS." }
        if !state.clips.isEmpty { return "Попробуй другой запрос или переключи фильтр на «Всё»." }
        return "Скопируй текст, фото, ссылку или файл в другом приложении. Новая запись появится здесь."
    }

    private func row(_ entry: Clip) -> some View {
        let active = entry.id == state.selected
        let pinned = state.pinned.contains(entry.id)
        let pinLabel = pinned ? "Открепить" : "Закрепить"
        return HStack(alignment: .center, spacing: 11) {
            Group {
                if let preview = entry.preview {
                    Image(nsImage: preview).resizable().scaledToFill()
                } else {
                    Image(systemName: entry.kind.symbol).font(.system(size: 17)).foregroundStyle(accent)
                }
            }
            .frame(width: entry.kind == .image ? 76 : 42, height: entry.kind == .image ? 60 : 42)
            .background(accent.opacity(0.10)).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 5) {
                Text("\(entry.kind.rawValue.uppercased())  ·  \(entry.time.formatted(clock))")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .tracking(0.6).foregroundStyle(active ? accent : muted)
                Text(entry.title).font(.system(size: 13, weight: .medium))
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if !entry.detail.isEmpty {
                    Text(entry.detail).font(.system(size: 11)).foregroundStyle(muted).lineLimit(1)
                }
            }
            if active { Image(systemName: "return").font(.system(size: 12)).foregroundStyle(accent) }
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 14, weight: .medium)).foregroundStyle(pinned ? accent : muted)
                .frame(width: 22)
        }
        .padding(9).frame(minHeight: 64)
        .background(active ? accent.opacity(0.11) : surface, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(active ? accent.opacity(0.7) : .white.opacity(0.08)))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .overlay {
            CardHitLayer(title: entry.title, pin: pinLabel,
                         help: state.autoPaste && state.canAutoPaste ? "Вставить запись" : "Вернуть в буфер для ⌘V",
                         onSelect: { state.selectEntry(entry) },
                         onPin: { state.togglePinned(entry.id) },
                         onCopy: { state.restore(entry) },
                         onRemove: { state.remove(entry.id) })
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let feedback = state.feedback { Text(feedback).font(.caption).foregroundStyle(.orange) }
            if state.autoPaste && !state.canAutoPaste {
                Button("Разрешить автовставку") { state.authorizeAutoPaste() }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(accent)
            }
            if state.hotkey.isEmpty {
                Text("Сочетание занято. Открой историю из меню ClipDeck.").font(.caption).foregroundStyle(.orange)
            }
            HStack(spacing: 8) {
                Circle().fill(state.recording && !state.denied ? accent : muted)
                    .frame(width: 6, height: 6).accessibilityHidden(true)
                Text(state.denied ? "Нет доступа" : "\(state.clips.count)/\(state.historyLimit) записей")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(muted)
                Spacer()
                if !state.clips.isEmpty {
                    Button("Очистить") { state.confirmClear = true }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(muted)
                }
                if !state.visible.isEmpty { key("↑ ↓"); key("↩"); if !state.autoPaste || !state.canAutoPaste { key("затем ⌘V") } }
            }
        }
        .padding(.horizontal, 21).frame(minHeight: 44)
        .background(alignment: .top) { Rectangle().fill(.white.opacity(0.09)).frame(height: 1) }
    }
    private func key(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(muted).padding(.horizontal, 6).padding(.vertical, 4)
            .background(surface, in: RoundedRectangle(cornerRadius: 5))
    }
}

struct UpdatePanelView: View {
    @ObservedObject var updates: UpdateChecker

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Обновления ClipDeck", systemImage: "arrow.triangle.2.circlepath")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
            Text("Установлена версия \(AppInfo.version)")
                .font(.system(size: 12)).foregroundStyle(muted)
            HStack(spacing: 9) {
                if updates.isChecking { ProgressView().controlSize(.small) }
                Text(updates.status).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            HStack {
                Button("Проверить снова") { updates.check() }
                    .disabled(updates.isChecking)
                Spacer()
                if let url = updates.url { Link("Открыть на GitHub", destination: url).foregroundStyle(accent) }
            }
        }
        .padding(19)
        .frame(width: 355, height: 175)
        .background(ink)
        .preferredColorScheme(.dark)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = History()
    let updates = UpdateChecker(current: AppInfo.version)
    var updateMenuItem: NSMenuItem?
    private var linkPanel: LinkPanel?
    var window: NSWindow!
    weak var aboutPanel: NSWindow?
    var updatePanel: NSPanel?
    var appActivationObserver: NSObjectProtocol?
    var status: NSStatusItem!
    var hotKey: EventHotKeyRef?
    var activeShortcut: Shortcut?
    var generation: UInt32 = 0
    var pasteAttempt = UUID()
    var pendingPasteHint: String?
    let defaults = UserDefaults.standard
    let keyPref = "ClipDeck.shortcut.v2"
    let pastePref = "ClipDeck.autoPaste.v1"
    var hook: EventHandlerRef?
    var localMonitor: Any?
    var outsideClickMonitor: Any?
    var pointerTimer: Timer?
    var pointerExit = PointerExit()
    let dismissPref = "ClipDeck.dismissMode.v1"
    let historyLimitPref = "ClipDeck.historyLimit.v1"
    var previous: NSRunningApplication?
    var lastExternalApp: NSRunningApplication?
    let rowHitTest = CommandLine.arguments.contains("--row-hit-test")
    let dismissTest = CommandLine.arguments.contains("--dismiss-test")
    let updateTest = CommandLine.arguments.contains("--update-panel-test")
    let aboutTest = CommandLine.arguments.contains("--about-test")
    var isSmoke: Bool { rowHitTest || updateTest || dismissTest || aboutTest || CommandLine.arguments.contains("--smoke-test") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.close = { [weak self] in self?.hide() }
        model.selectEntry = { [weak self] in self?.choose($0) }
        model.changeAutoPaste = { [weak self] in self?.setAutoPaste($0) }
        model.authorizeAutoPaste = { [weak self] in self?.authorizeAutoPaste() }
        model.resetKey = { [weak self] in self?.setShortcut(.standard) }
        model.about = { [weak self] in self?.showAbout() }
        model.changeDismissMode = { [weak self] in self?.setDismissMode($0) }
        model.changeHistoryLimit = { [weak self] value in
            guard let self, self.model.setLimit(value), !self.isSmoke else { return }
            self.defaults.set(value, forKey: self.historyLimitPref)
        }
        if !isSmoke { model.setLimit(defaults.integer(forKey: historyLimitPref)) }
        if !isSmoke, let saved = defaults.string(forKey: dismissPref), let mode = DismissMode(rawValue: saved) {
            model.dismissMode = mode
        }
        model.autoPaste = !isSmoke && defaults.bool(forKey: pastePref)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: "ClipDeck")
        let menu = NSMenu()
        menu.addItem(withTitle: "Открыть ClipDeck", action: #selector(show), keyEquivalent: "")
        menu.addItem(withTitle: "Настройки ClipDeck…", action: #selector(showSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "О ClipDeck", action: #selector(showAbout), keyEquivalent: "")
        updateMenuItem = menu.addItem(withTitle: "Проверить обновления…", action: #selector(AppDelegate.openUpdates), keyEquivalent: "")
        menu.addItem(withTitle: "Выйти из ClipDeck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.items.forEach { if $0.action != #selector(NSApplication.terminate(_:)) { $0.target = self } }
        if let helper = Bundle.main.url(forAuxiliaryExecutable: "linkwire") {
            linkPanel = LinkPanel(helper: helper)
            status.button?.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: "ClipDeck Link")
            status.button?.toolTip = "ClipDeck Link"

            let item = menu.insertItem(withTitle: "Открыть ClipDeck Link…", action: #selector(openLink), keyEquivalent: "", at: 1)
            item.target = self
            if let updateMenuItem { menu.removeItem(updateMenuItem); self.updateMenuItem = nil }
        }
        status.menu = menu
        if linkPanel != nil && !isSmoke && !CommandLine.arguments.contains("--no-auto-pair") {
            DispatchQueue.main.async { [weak self] in
                self?.openLink()
                self?.linkPanel?.startPairingIfIdle()
            }
        } else if CommandLine.arguments.contains("--link-panel") {
            DispatchQueue.main.async { [weak self] in self?.openLink() }
        }

        let controller = NSHostingController(rootView: DeckView(state: model, updates: updates))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: deckWidth, height: deckHeight),
                          styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.delegate = self
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            if let front = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                if front.bundleIdentifier != Bundle.main.bundleIdentifier {
                    self?.lastExternalApp = front
                }
                self?.dismissForOutsideInteraction()
            }
        }
        window.title = "ClipDeck"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.059, green: 0.084, blue: 0.110, alpha: 1)
        window.contentViewController = controller
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.center()
        if linkPanel == nil || NSRunningApplication.runningApplications(withBundleIdentifier: "local.danild.clipdeck").isEmpty {
            registerHotkey()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, self.window.isKeyWindow else { return event }
            if self.model.capturingKey {
                if Int(event.keyCode) == kVK_Escape {
                    self.model.capturingKey = false
                    self.model.keyHint = nil
                } else if !event.isARepeat, let next = Shortcut.from(event) {
                    self.setShortcut(next)
                } else if !event.isARepeat {
                    self.model.keyHint = "Добавь Control, Option или Command с другим модификатором."
                }
                return nil
            }
            guard event.modifierFlags.intersection([.control, .command, .shift, .option]).isEmpty else { return event }
            if self.model.settingsOpen {
                if Int(event.keyCode) == kVK_Escape { self.model.settingsOpen = false; return nil }
                return event
            }
            switch Int(event.keyCode) {
            case kVK_Escape: self.hide()
            case kVK_UpArrow where !self.model.visible.isEmpty: self.model.move(-1)
            case kVK_DownArrow where !self.model.visible.isEmpty: self.model.move(1)
            case kVK_Return, kVK_ANSI_KeypadEnter:
                guard let entry = self.model.visible.first(where: { $0.id == self.model.selected }) else { return event }
                self.choose(entry)
            default: return event
            }
            return nil
        }
        if rowHitTest {
            let path = CommandLine.arguments.last!
            let dir = URL(fileURLWithPath: path, isDirectory: true)
            let fixture = NSPasteboard.withUniqueName()
            fixture.setString("Тестовая запись ClipDeck", forType: .string)
            if let clip = Clip.read(fixture) { model.clips = [clip] }
            fixture.releaseGlobally()
            var selected = 0
            model.selectEntry = { _ in selected += 1 }
            show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                func findTargets(in view: NSView) -> CardTargets? {
                    if let controls = view as? CardTargets { return controls }
                    return view.subviews.lazy.compactMap { findTargets(in: $0) }.first
                }
                var passed = false
                var hits: [Bool] = []
                if let content = self.window.contentView, let row = findTargets(in: content) {
                    row.layoutSubtreeIfNeeded()
                    let w = row.bounds.width, h = row.bounds.height
                    let points = [NSPoint(x: 8, y: h/2), NSPoint(x: 86, y: h - 15),
                                  NSPoint(x: 104, y: h/2), NSPoint(x: w - 61, y: h - 11)]
                    hits = points.map { point in
                        (row.hitTest(row.convert(point, to: row.superview)) === row.selectButton)
                    }
                    let right = NSPoint(x: w - 17, y: h/2)
                    let pinHit = row.hitTest(row.convert(right, to: row.superview)) === row.pinButton
                    row.selectButton.performClick(nil)
                    row.pinButton.performClick(nil)
                    passed = w > 300 && hits.allSatisfy { $0 } && pinHit && selected == 1 && self.model.pinned.count == 1
                    if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                        content.cacheDisplay(in: content.bounds, to: bitmap)
                        try? bitmap.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("row.png"))
                    }
                }
                let report = passed ? "OK | preview, timestamp, title, padding, separate pin" : "FAIL \(hits), selected=\(selected)"
                try? Data(report.utf8).write(to: dir.appendingPathComponent("result.txt"))
                NSApp.terminate(nil)
            }
        } else if updateTest {
            if let path = CommandLine.arguments.last, path != "--update-panel-test" {
                let dir = URL(fileURLWithPath: path, isDirectory: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    if let item = menu.items.firstIndex(where: { $0.action == #selector(AppDelegate.openUpdates) }) { menu.performActionForItem(at: item) }
                    let started = self.updates.isChecking
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        let passed = started && !self.model.settingsOpen && self.updatePanel?.isVisible == true
                        if let view = self.updatePanel?.contentView,
                           let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            try? bitmap.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("updates.png"))
                        }
                        let result = passed ? "OK | menu starts check, independent panel visible, settings closed" : "FAIL"
                        try? Data(result.utf8).write(to: dir.appendingPathComponent("result.txt"))
                        NSApp.terminate(nil)
                    }
                }
            } else { NSApp.terminate(nil) }
        } else if dismissTest {
            if let path = CommandLine.arguments.last, path != "--dismiss-test" {
                let dir = URL(fileURLWithPath: path, isDirectory: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    self.showSettings()
                    let bounds = self.window.frame
                    let inside = NSPoint(x: bounds.midX, y: bounds.midY)
                    let outside = NSPoint(x: bounds.minX - 20, y: bounds.midY)
                    self.model.settingsOpen = false
                    let ignoresInside = self.window.isVisible
                    let monitorInstalled = self.outsideClickMonitor != nil
                    self.model.settingsOpen = true
                    let view = self.window.contentView
                    if let view, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try? bitmap.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("settings.png"))
                    }
                    self.dismissForOutsideInteraction()
                    let settingsProtected = self.window.isVisible
                    self.model.settingsOpen = false
                    self.considerPointer(at: outside, now: 0)
                    let clickIgnoresHover = self.window.isVisible
                    self.dismissForOutsideInteraction()
                    let clickHides = !self.window.isVisible
                    let monitorsDisabled = self.outsideClickMonitor == nil
                    self.setDismissMode(.pointerExit)
                    self.show()
                    self.dismissForOutsideInteraction()
                    self.considerPointer(at: outside, now: 0)
                    let waitsForEntry = self.window.isVisible
                    self.considerPointer(at: inside, now: 1)
                    self.considerPointer(at: outside, now: 2)
                    let allowsBriefExit = self.window.isVisible
                    self.considerPointer(at: outside, now: 2.5)
                    let hoverHides = !self.window.isVisible && self.pointerTimer == nil
                    self.setDismissMode(.outsideClick)
                    self.show()
                    let focusFixture = NSWindow(contentRect: NSRect(x: bounds.maxX, y: bounds.minY, width: 120, height: 80),
                                                styleMask: [.titled], backing: .buffered, defer: false)
                    focusFixture.title = "ClipDeck focus test"
                    focusFixture.isReleasedWhenClosed = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        let wasKey = self.window.isKeyWindow
                        focusFixture.level = .floating
                        focusFixture.makeKeyAndOrderFront(nil)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            let focusHides = !self.window.isVisible
                            let passed = ignoresInside && monitorInstalled && settingsProtected && clickIgnoresHover &&
                                clickHides && monitorsDisabled && waitsForEntry && allowsBriefExit && hoverHides && focusHides
                            let detail = "monitor=\(monitorInstalled), settings=\(settingsProtected), click=\(clickHides), hover=\(hoverHides), native focus loss=\(focusHides), wasKey=\(wasKey), fixtureKey=\(focusFixture.isKeyWindow)"
                            try? Data((passed ? "OK \(detail)" : "FAIL \(detail)").utf8).write(to: dir.appendingPathComponent("result.txt"))
                            focusFixture.close()
                            NSApp.terminate(nil)
                        }
                    }
                }
            } else { NSApp.terminate(nil) }
        } else if aboutTest {
            if let path = CommandLine.arguments.last, path != "--about-test" {
                let dir = URL(fileURLWithPath: path, isDirectory: true)
                if let item = menu.items.firstIndex(where: { $0.action == #selector(showAbout) }) { menu.performActionForItem(at: item) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if let visibleAbout = self.aboutPanel, visibleAbout.isVisible, let view = visibleAbout.contentView {
                        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            try? bitmap.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("about.png"))
                        }
                        let report = "OK | \(AppInfo.name) | \(AppInfo.version) | \(AppInfo.build)"
                        try? Data(report.utf8).write(to: dir.appendingPathComponent("result.txt"))
                    }
                    NSApp.terminate(nil)
                }
            } else { NSApp.terminate(nil) }
        } else if isSmoke {
            if let path = CommandLine.arguments.last, path != "--smoke-test" {
                let dir = URL(fileURLWithPath: path, isDirectory: true)
                let testBoard = NSPasteboard.withUniqueName()
                let item = NSPasteboardItem()
                item.setString("Пример заметки: эскиз на согласование", forType: .string)
                testBoard.writeObjects([item])
                if let sample = Clip.read(testBoard) { model.clips = [sample] }
                testBoard.releaseGlobally()
                let initialOK = activeShortcut == .standard && model.hotkey == "⌥V"
                let dispatched = smokePressHotkey() && window.isVisible
                let smokeShortcut = Shortcut(key: UInt32(kVK_ANSI_P), mods: UInt32(controlKey | optionKey | shiftKey), caption: "⌃⌥⇧P")
                let switched = applyShortcut(smokeShortcut) && activeShortcut == smokeShortcut
                let returned = applyShortcut(.standard) && activeShortcut == .standard
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    let original = self.activeShortcut
                    let duplicate = self.registerCandidate(.standard, id: self.generation &+ 1)
                    if let duplicate { UnregisterEventHotKey(duplicate) }
                    let dimensions = self.window.contentView?.bounds.size ?? .zero
                    let passed = initialOK && dispatched && switched && returned && duplicate == nil &&
                        original == .standard && dimensions.width == deckWidth && !self.model.recording
                    if let view = self.window.contentView,
                       let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try? bitmap.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("window.png"))
                    }
                    try? Data((passed ? "OK \(self.model.hotkey) width=\(Int(dimensions.width)); Carbon dispatch opens window\n" : "FAIL shortcut=\(self.model.hotkey) initial=\(initialOK) dispatch=\(dispatched) switch=\(switched) return=\(returned) width=\(Int(dimensions.width))\n").utf8)
                        .write(to: dir.appendingPathComponent("result.txt"))
                    NSApp.terminate(nil)
                }
            } else { NSApp.terminate(nil) }
        } else {
            model.start()
            updates.changed = { [weak self] in self?.reflectUpdate() }
            updates.start()
            show()
        }
    }

    @objc func openUpdates() {
        let panel: NSPanel
        if let existing = updatePanel { panel = existing }
        else {
            panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 355, height: 175),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
            panel.title = "Обновления ClipDeck"
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.contentViewController = NSHostingController(rootView: UpdatePanelView(updates: updates))
            updatePanel = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        if !panel.isVisible { panel.center() }
        panel.makeKeyAndOrderFront(nil)
        updates.check()
    }

    private func reflectUpdate() {
        updateMenuItem?.title = updates.isAvailable ? updates.status + "…" : "Проверить обновления…"
        status.length = updates.isAvailable ? NSStatusItem.variableLength : NSStatusItem.squareLength
        status.button?.title = updates.isAvailable ? "↑" : ""
        status.button?.imagePosition = updates.isAvailable ? .imageLeft : .imageOnly
        status.button?.toolTip = updates.isAvailable ? "ClipDeck: " + updates.status : "ClipDeck"
    }

    func applicationDidResignActive(_ notification: Notification) {
        dismissForOutsideInteraction()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        // Defer until AppKit finishes changing the key window.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.window.isKeyWindow else { return }
            self.dismissForOutsideInteraction()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.canAutoPaste = model.autoPaste && CGPreflightPostEventAccess()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if linkPanel != nil { openLink(); return false }
        show(); return true
    }
    @objc func showAbout() {
        model.capturingKey = false
        NSApp.activate(ignoringOtherApps: true)
        let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: AppInfo.name,
            .applicationVersion: AppInfo.version,
            .version: AppInfo.build,
            .credits: NSAttributedString(string: "История буфера обмена для macOS")
        ])
        if aboutPanel == nil {
            aboutPanel = NSApp.windows.first { $0 !== window && $0.isVisible && !before.contains(ObjectIdentifier($0)) }
        }
        if let aboutPanel {
            aboutPanel.level = .floating
            aboutPanel.makeKeyAndOrderFront(nil)
        }
    }

    @objc func showSettings() {
        show()
        model.settingsOpen = true
        model.capturingKey = false
        model.keyHint = nil
    }
    @objc func show() {
        guard window != nil else { return }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previous = front
            lastExternalApp = front
        } else if previous == nil, let lastExternalApp, !lastExternalApp.isTerminated {
            previous = lastExternalApp
        }
        model.feedback = pendingPasteHint
        pendingPasteHint = nil
        pasteAttempt = UUID()
        model.poll()
        if !window.isVisible || !window.isKeyWindow {
            model.query = ""; model.filter = nil; model.resetSelection()
            model.settingsOpen = false; model.capturingKey = false
        }
        model.canAutoPaste = model.autoPaste && CGPreflightPostEventAccess()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if outsideClickMonitor == nil && pointerTimer == nil { beginDismissMonitoring() }
    }
    func hide(returnToPrevious: Bool = true) {
        stopDismissMonitoring()
        model.settingsOpen = false
        model.capturingKey = false
        window.orderOut(nil)
        if returnToPrevious, let previous { yieldFocus(to: previous) }
        previous = nil
    }
    private func yieldFocus(to target: NSRunningApplication) {
        guard !target.isTerminated && target.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        if #available(macOS 14.0, *) { NSApp.yieldActivation(to: target) }
        _ = target.activate(options: [])
    }

    private var canDismissHistory: Bool {
        window.isVisible && !model.settingsOpen && !model.confirmClear &&
            window.attachedSheet == nil && aboutPanel?.isVisible != true
    }

    private func setDismissMode(_ mode: DismissMode) {
        model.dismissMode = mode
        if !isSmoke { defaults.set(mode.rawValue, forKey: dismissPref) }
        if window.isVisible { beginDismissMonitoring() }
    }

    private func beginDismissMonitoring() {
        stopDismissMonitoring()
        switch model.dismissMode {
        case .outsideClick:
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                guard let self, !self.window.frame.contains(NSEvent.mouseLocation) else { return }
                self.dismissForOutsideInteraction()
            }
        case .pointerExit:
            let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
                self?.considerPointer(at: NSEvent.mouseLocation, now: ProcessInfo.processInfo.systemUptime)
            }
            pointerTimer = timer
            RunLoop.main.add(timer, forMode: .default)
        }
    }

    private func stopDismissMonitoring() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor); self.outsideClickMonitor = nil }
        pointerTimer?.invalidate()
        pointerTimer = nil
        pointerExit = PointerExit()
    }

    private func dismissForOutsideInteraction() {
        guard model.dismissMode == .outsideClick, canDismissHistory else { return }
        if NSEvent.pressedMouseButtons != 0 && window.frame.contains(NSEvent.mouseLocation) { return }
        // The original click still goes to its target; don't steal focus back.
        hide(returnToPrevious: false)
    }

    private func considerPointer(at point: NSPoint, now: TimeInterval) {
        guard model.dismissMode == .pointerExit, canDismissHistory else { pointerExit = PointerExit(); return }
        if pointerExit.update(inside: window.frame.contains(point), now: now) { hide() }
    }

    func toggleWindow() {
        if model.capturingKey && window.isKeyWindow { return }
        if window.isVisible && window.isKeyWindow { hide() } else { show() }
    }
    private func smokePressHotkey() -> Bool {
        var event: EventRef?
        guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                          GetCurrentEventTime(), 0, &event) == noErr, let event
        else { return false }
        defer { ReleaseEvent(event) }
        var id = EventHotKeyID(signature: 0x434C5044, id: generation)
        return SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                 MemoryLayout<EventHotKeyID>.size, &id) == noErr &&
            SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr
    }

    private func registerHotkey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return OSStatus(eventNotHandledErr) }
            let app = Unmanaged<AppDelegate>.fromOpaque(data).takeUnretainedValue()
            var pressed = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed) == noErr,
                  pressed.signature == 0x434C5044, pressed.id == app.generation
            else { return OSStatus(eventNotHandledErr) }
            app.toggleWindow()
            return noErr
        }, 1, &spec, ptr, &hook)
        guard result == noErr else { return }
        if !isSmoke, let data = defaults.data(forKey: keyPref),
           let saved = try? JSONDecoder().decode(Shortcut.self, from: data), applyShortcut(saved) { return }
        if !applyShortcut(.standard) { _ = applyShortcut(.fallback) }
    }

    private func registerCandidate(_ key: Shortcut, id: UInt32) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let identifier = EventHotKeyID(signature: 0x434C5044, id: id)
        let result = RegisterEventHotKey(key.key, key.mods, identifier, GetApplicationEventTarget(),
                                         UInt32(kEventHotKeyExclusive), &ref)
        return result == noErr ? ref : nil
    }

    @discardableResult private func applyShortcut(_ key: Shortcut) -> Bool {
        if let current = activeShortcut, current.key == key.key && current.mods == key.mods { return true }
        let next = generation &+ 1
        guard hook != nil, let ref = registerCandidate(key, id: next) else { return false }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = ref
        generation = next
        activeShortcut = key
        model.hotkey = key.caption
        return true
    }

    private func setShortcut(_ key: Shortcut) {
        model.capturingKey = false
        guard applyShortcut(key) else {
            model.keyHint = "macOS не приняла сочетание. Прежнее сохранилось, попробуй другое."
            return
        }
        if !isSmoke, let data = try? JSONEncoder().encode(key) { defaults.set(data, forKey: keyPref) }
        model.keyHint = "Новое сочетание сохранено."
    }

    private func setAutoPaste(_ on: Bool) {
        model.autoPaste = on
        if !isSmoke { defaults.set(on, forKey: pastePref) }
        if on && !isSmoke && !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
        model.canAutoPaste = on && CGPreflightPostEventAccess()
        model.feedback = nil
    }

    private func authorizeAutoPaste() {
        guard model.autoPaste, !isSmoke else { return }
        if CGPreflightPostEventAccess() || CGRequestPostEventAccess() {
            model.canAutoPaste = true
            model.feedback = nil
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func choose(_ clip: Clip) {
        let destination = previous ?? lastExternalApp
        let permitted = model.autoPaste && CGPreflightPostEventAccess()
        model.canAutoPaste = permitted
        model.feedback = nil
        guard model.restore(clip, dismiss: false) else { return }
        if model.autoPaste && !permitted {
            model.feedback = "Запись в буфере, но macOS не разрешила автовставку. Вручную: Esc, затем ⌘V."
            return
        }
        if permitted && (destination == nil || destination?.isTerminated == true) {
            model.feedback = "Запись в буфере. Открой поле ввода и вставь через ⌘V."
            return
        }
        let change = NSPasteboard.general.changeCount
        let token = UUID()
        pasteAttempt = token
        if permitted, let destination {
            // Yield while ClipDeck is still the active app, before ordering its window out.
            yieldFocus(to: destination)
            hide(returnToPrevious: false)
            postPaste(to: destination, change: change, token: token, state: PasteHandoff())
        } else {
            hide()
        }
    }

    private func showPasteProblem(_ message: String, target: NSRunningApplication) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        pendingPasteHint = message
        // Don't steal focus if the user has already moved on to some other app.
        if front == nil || front == ownPID || front == target.processIdentifier { show() }
    }

    private func postPaste(to target: NSRunningApplication, change: Int, token: UUID, state: PasteHandoff) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(75)) { [weak self] in
            guard let self, self.pasteAttempt == token, !self.window.isVisible else { return }
            let hasFocus = NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
            var next = state
            switch next.sample(focused: hasFocus, permission: CGPreflightPostEventAccess(),
                               clipboardUnchanged: NSPasteboard.general.changeCount == change, targetAlive: !target.isTerminated) {
            case .wait:
                self.postPaste(to: target, change: change, token: token, state: next)
            case .noPermission:
                self.model.canAutoPaste = false
                self.showPasteProblem("Автовставка недоступна. Запись в буфере: Esc, затем ⌘V.", target: target)
            case .newClipboard:
                self.showPasteProblem("Буфер изменился до вставки. Выбери запись ещё раз.", target: target)
            case .targetClosed, .noFocus:
                self.showPasteProblem("Не удалось вернуться в поле ввода. Запись в буфере: вставь через ⌘V.", target: target)
            case .send:
                guard let source = CGEventSource(stateID: .combinedSessionState),
                      let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
                else {
                    self.showPasteProblem("Не удалось отправить ⌘V. Запись в буфере, её можно вставить вручную.", target: target)
                    return
                }
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.postToPid(target.processIdentifier)
                up.postToPid(target.processIdentifier)
            }
        }
    }
    @objc private func openLink() { linkPanel?.show() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        linkPanel?.disconnect()
        model.stop()
        updates.stop()
        if let appActivationObserver { NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver) }
        stopDismissMonitoring()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let hook { RemoveEventHandler(hook) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }
}

func selfTest() {
    testUpdateVersion()
    var handoff = PasteHandoff()
    precondition(handoff.sample(focused: true, permission: true, clipboardUnchanged: true, targetAlive: true) == .wait)
    precondition(handoff.sample(focused: false, permission: true, clipboardUnchanged: true, targetAlive: true) == .wait)
    precondition(handoff.sample(focused: true, permission: true, clipboardUnchanged: true, targetAlive: true) == .wait)
    precondition(handoff.sample(focused: true, permission: true, clipboardUnchanged: true, targetAlive: true) == .send)
    precondition(handoff.sample(focused: true, permission: true, clipboardUnchanged: false, targetAlive: true) == .newClipboard)
    precondition(handoff.sample(focused: true, permission: false, clipboardUnchanged: true, targetAlive: true) == .noPermission)
    precondition(handoff.sample(focused: false, permission: true, clipboardUnchanged: true, targetAlive: false) == .targetClosed)
    var timeout = PasteHandoff()
    for _ in 1...15 { precondition(timeout.sample(focused: false, permission: true, clipboardUnchanged: true, targetAlive: true) == .wait) }
    precondition(timeout.sample(focused: false, permission: true, clipboardUnchanged: true, targetAlive: true) == .noFocus)
    let clipBoard = NSPasteboard.withUniqueName()
    defer { clipBoard.releaseGlobally() }
    let history = History(board: clipBoard)
    func set(_ values: [(NSPasteboard.PasteboardType, String)]) {
        let item = NSPasteboardItem()
        for (type, value) in values { item.setString(value, forType: type) }
        clipBoard.clearContents()
        precondition(clipBoard.writeObjects([item]))
    }
    set([(.string, "Не читать старый буфер")])
    history.start()
    history.poll()
    precondition(history.clips.isEmpty)
    set([(.string, "Тест архива"), (.rtf, "{\\rtf1 test}")])
    history.poll()
    guard let text = history.clips.first else { fatalError("missing text") }
    precondition(text.kind == .text)
    set([(.string, "placeholder"), (.init("org.nspasteboard.ConcealedType"), "1")])
    history.poll()
    precondition(history.clips.count == 1)
    set([(.string, "https://example.com/path")])
    history.poll()
    precondition(history.clips.first?.kind == .link)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.setColor(.red, atX: 0, y: 0)
    let png = bitmap.representation(using: .png, properties: [:])!
    clipBoard.clearContents()
    precondition(clipBoard.setData(png, forType: .png))
    history.poll()
    guard let image = history.clips.first else { fatalError("missing image") }
    precondition(image.kind == .image && image.preview != nil && image.detail == "3 × 2 px")
    let one = NSPasteboardItem()
    let two = NSPasteboardItem()
    one.setString("file:///tmp/example.txt", forType: .fileURL)
    two.setString("file:///tmp/example2.txt", forType: .fileURL)
    clipBoard.clearContents()
    precondition(clipBoard.writeObjects([one, two]))
    history.poll()
    precondition(history.clips.first?.kind == .files && history.clips.first?.groups.count == 2)
    precondition(history.restore(history.clips.first!, dismiss: false))
    precondition(clipBoard.pasteboardItems?.count == 2)
    precondition(history.restore(image, dismiss: false))
    precondition(clipBoard.data(forType: .png) == png)
    set([(.string, "Последняя скопированная запись")])
    precondition(history.restore(text, dismiss: false))
    precondition(clipBoard.string(forType: .string) == "Тест архива" && clipBoard.data(forType: .rtf) != nil)
    history.poll()
    precondition(history.clips.count == 4)
    set([(.string, "Тест архива"), (.rtf, "{\\rtf1 test}")])
    history.poll()
    precondition(history.clips.count == 4 && history.clips.first?.kind == .text)
    history.query = "АРХИВА"
    precondition(history.visible.count == 1)
    history.filter = .image
    precondition(history.visible.isEmpty)
    history.stop()
    set([(.string, "Пауза")])
    history.poll()
    precondition(history.clips.count == 4)
    history.clear()
    precondition(history.clips.isEmpty && clipBoard.string(forType: .string) == "Пауза")
    history.query = ""
    history.filter = nil
    precondition(history.setLimit(10))
    history.start()
    set([(.string, "Important pinned fixture")]); history.poll()
    let pin = history.clips.first!.id
    history.togglePinned(pin)
    for index in 1...14 { set([(.string, "Fixture \(index)")]); history.poll() }
    precondition(history.clips.count == 10 && history.visible.first?.id == pin)
    set([(.string, "Important pinned fixture")]); history.poll()
    precondition(history.visible.first?.id == pin && history.pinned == Set([pin]))
    history.togglePinned(pin)
    set([(.string, "One more fixture")]); history.poll()
    precondition(!history.clips.contains(where: { $0.id == pin }))
    let nextSession = History(board: clipBoard)
    precondition(nextSession.clips.isEmpty && nextSession.pinned.isEmpty)
    print("PASS: default-session startup policy, private-type skip, text+RTF, URL, image/file restore, dedup, search, clear, history limit, pin retention, reset on restart")
}

if CommandLine.arguments.contains("--self-test") {
    selfTest()
} else if let flag = CommandLine.arguments.firstIndex(of: "--paste-permission-test"),
          CommandLine.arguments.indices.contains(flag + 1) {
    let output = CGPreflightPostEventAccess() ? "granted" : "not-granted"
    try Data(output.utf8).write(to: URL(fileURLWithPath: CommandLine.arguments[flag + 1]), options: .atomic)
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(delegate.dismissTest ? .regular : .accessory)
    app.run()
    withExtendedLifetime(delegate) {}
}
