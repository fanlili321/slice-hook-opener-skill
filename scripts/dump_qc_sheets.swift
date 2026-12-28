import Foundation
import AVFoundation
import AppKit

// 用法: swift dump_qc_sheets.swift <rendered.mp4> <mode:v|h> <trans_start_sec> <out_dir>
// 输出:
//   1. trans_sheet.jpg        — 过渡前后逐帧拼图 (trans_start-0.10s .. trans_start+0.55s)
//   2. credit_7s_closeup.png  — 第 7 秒右下角名片放大特写（自查无灰点、无方块硬边、文字清晰）

guard CommandLine.arguments.count >= 5 else {
    fputs("Usage: swift dump_qc_sheets.swift <rendered.mp4> <v|h> <trans_start_sec> <out_dir>\n", stderr)
    exit(1)
}
let src = CommandLine.arguments[1]
let mode = CommandLine.arguments[2]
let transStart = Double(CommandLine.arguments[3])!
let outDir = CommandLine.arguments[4]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

let asset = AVURLAsset(url: URL(fileURLWithPath: src))
let gen = AVAssetImageGenerator(asset: asset)
gen.appliesPreferredTrackTransform = true
gen.requestedTimeToleranceBefore = .zero
gen.requestedTimeToleranceAfter = .zero

// 1. 过渡段逐帧拼图
let fStart = max(0, Int(((transStart - 0.10) * 30.0).rounded()))
let fEnd = Int(((transStart + 0.55) * 30.0).rounded())
var imgs: [(Double, Int, CGImage)] = []
for f in fStart...fEnd {
    let t = Double(f) / 30.0
    if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
        imgs.append((t, f, cg))
    }
}
let cols = 4, rows = max(1, (imgs.count + cols - 1) / cols)
let tw = (mode == "h") ? 480 : 270
let th = (mode == "h") ? 270 : 480
let cw = cols * tw, ch = rows * (th + 24)
let dev = CGColorSpaceCreateDeviceRGB()
let c = CGContext(data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: 0,
                  space: dev, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
c.setFillColor(CGColor(colorSpace: dev, components: [0.12, 0.12, 0.12, 1])!)
c.fill(CGRect(x: 0, y: 0, width: cw, height: ch))
let font = NSFont.boldSystemFont(ofSize: 16)
for (i, item) in imgs.enumerated() {
    let col = i % cols, row = i / cols
    let x = col * tw, y = ch - (row + 1) * (th + 24)
    c.draw(item.2, in: CGRect(x: x, y: y + 24, width: tw, height: th))
    let ct = CTLineCreateWithAttributedString(NSAttributedString(string: String(format: "%.3fs (f%d)", item.0, item.1), attributes: [.font: font, .foregroundColor: NSColor.yellow]))
    c.textPosition = CGPoint(x: CGFloat(x + 8), y: CGFloat(y + 4))
    CTLineDraw(ct, c)
}
try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.85])?
    .write(to: URL(fileURLWithPath: "\(outDir)/trans_sheet_\(mode).jpg"))

// 2. 第 7 秒右下角名片特写
let creditT = transStart + 2.0
if let cg = try? gen.copyCGImage(at: CMTime(seconds: creditT, preferredTimescale: 600), actualTime: nil) {
    let cropRect = (mode == "h") ? CGRect(x: 1050, y: 520, width: 870, height: 420) : CGRect(x: 420, y: 980, width: 660, height: 320)
    if let crop = cg.cropping(to: cropRect) {
        try? NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: "\(outDir)/credit_closeup_\(mode).png"))
    }
}
print("OK QC sheets in \(outDir)")
