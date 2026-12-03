import AppKit
import Foundation

@main
struct LinkedClipboardSmoke {
    @MainActor static func main() throws {
        typealias Packet = LinkedClipboard
        let text = "ClipDeck: Русский, emoji 🐈\nmacOS ↔ Windows"
        let p = try Packet(kind: .text, bytes: Data(text.utf8))
        let roundTrip = try Packet.decode(p.encode())
        precondition(roundTrip == p)
        precondition((try? Packet.decode(Data(p.encode().dropLast()))) == nil)
        precondition((try? Packet(kind: .text, bytes: Data([255]))) == nil)
        precondition((try? Packet(kind: .text, bytes: Data(repeating: 65, count: Packet.maxText + 1))) == nil)
        precondition((try? Packet(kind: .png, bytes: Data(text.utf8))) == nil)

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func load(_ item: NSPasteboardItem) {
            board.clearContents()
            precondition(board.writeObjects([item]))
        }
        let source = NSPasteboardItem()
        source.setString(text, forType: .string)
        load(source)
        precondition(Packet.from(board) == p)
        precondition(p.write(board))
        precondition(board.string(forType: .string) == text)
        precondition(Packet.from(board) == nil, "received items must not be sent back")
        let concealed = NSPasteboardItem()
        concealed.setString("synthetic private item", forType: .string)
        concealed.setString("1", forType: .init("org.nspasteboard.ConcealedType"))
        load(concealed)
        precondition(Packet.from(board) == nil)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 9,
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<12 { for y in 0..<9 { bitmap.setColor(.systemBlue, atX: x, y: y) } }
        let tiff = bitmap.tiffRepresentation!
        let photo = NSPasteboardItem()
        photo.setData(tiff, forType: .tiff)
        load(photo)
        let png = Packet.from(board)!
        precondition(png.kind == .png)
        let received = try Packet.decode(png.encode())
        precondition(received.write(board))
        precondition(board.data(forType: .png) == png.bytes)
        precondition(Packet.from(board) == nil)
        print("PASS: text, TIFF-to-PNG, pasteboard round-trip, private markers, loop guard, invalid frames and size bounds")
    }
}
