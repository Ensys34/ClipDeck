import AppKit

@main struct LinkedSessionSmoke {
    static func main() {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        guard CommandLine.arguments.count == 3 else { exit(64) }
        var events: [CGEvent] = []
        let spy = MacInput(permitted:{ true },emit:{ events.append($0) })
        let denied = MacInput(permitted:{ false },emit:{ _ in fatalError("Input before permission") })
        denied.allow()
        guard denied.consume([1,0,0,0,0]) == 8,
              denied.consume([3,0,1,0,1]) == nil else { exit(9) }
        let host = LinkHost(board: board, helper: URL(fileURLWithPath:CommandLine.arguments[1]), makeInput:{ spy })
        func die(_ message: String) -> Never {
            host.stop(notify:false); board.releaseGlobally()
            print(message); fflush(stdout); exit(1)
        }
        let until = Date().addingTimeInterval(68)
        var step = 0
        let panel = LinkPanel(host:host)
        panel.show(activate:false)
        let uiState = host.state
        host.state = { msg, code in
            uiState?(msg,code)
            if let code { print("SMOKE_CODE \(code)"); fflush(stdout) }
            if msg.hasPrefix("Подключено") {
                print("mac stage 1: paired"); fflush(stdout)
                step = 1
                panel.hideFromWindowControl()
                guard !panel.isVisible, host.connected else { die("Closing the panel stopped the session") }
                print("PASS closing the visible panel kept the session alive"); fflush(stdout)
                spy.state = { msg in
                    guard msg.hasPrefix("Готово") else { return }
                    guard events.contains(where: { $0.type == .mouseMoved }),
                          events.contains(where: { $0.type == .leftMouseDown }),
                          events.contains(where: { $0.type == .leftMouseUp }),
                          events.contains(where: { $0.type == .keyDown && $0.flags.contains(.maskShift) }),
                          events.contains(where: { $0.type == .keyUp }) else { die("Input event or release missing") }
                    print("PASS input moved, clicked, sent Shift+A and released on timeout (test sink)"); fflush(stdout)
                    board.clearContents()
                    let local = NSPasteboardItem(); local.setString("input lease released", forType: .string); board.writeObjects([local])
                }
            } else if msg.hasPrefix("Связь закрыта") && step < 3 { die("Smoke disconnected at \(step)") }
        }
        host.start(on:CommandLine.arguments[2])
        while Date() < until {
            RunLoop.main.run(until:Date().addingTimeInterval(0.03))
            if step == 1, board.string(forType:.string) == "Windows → Mac ✓" {
                guard board.string(forType:LinkedClipboard.importedType) == "1" else { die("Missing loop marker") }
                let w = 2600, h = 2200
                guard let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                              space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
                else { die("Cannot make fixture") }
                context.setFillColor(red:0,green:0,blue:1,alpha:1)
                context.fill(CGRect(x:0,y:0,width:w,height:h))
                guard let cg = context.makeImage(), let tiff = NSBitmapImageRep(cgImage:cg).tiffRepresentation,
                      tiff.count > LinkedClipboard.maxPNG else { die("Expected a TIFF larger than the wire limit") }
                board.clearContents()
                let local = NSPasteboardItem(); local.setData(tiff,forType:.tiff); board.writeObjects([local])
                print("mac stage 2: copied full-size TIFF"); fflush(stdout)
                step = 2
            } else if step == 2, let png = board.data(forType:.png),
                      board.string(forType:LinkedClipboard.importedType) == "1" {
                guard (try? LinkedClipboard(kind:.png,bytes:png)) != nil else { die("Invalid incoming PNG") }
                // Signal completion through the same still-open session.
                board.clearContents()
                let local = NSPasteboardItem(); local.setString("Mac received PNG",forType:.string); board.writeObjects([local])
                print("mac stage 3: got PNG"); fflush(stdout)
                step = 3
            } else if step == 3, board.string(forType:.string) == "Windows received PNG" {
                print("PASS macOS named clipboard: outgoing and incoming UTF-8/PNG; loop marker preserved")
                fflush(stdout)
                host.stop(notify:false)
                board.releaseGlobally()
                exit(0)
            }
        }
        die("Smoke timed out at step \(step)")
    }
}
