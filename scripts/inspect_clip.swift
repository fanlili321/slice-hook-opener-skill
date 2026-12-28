import Foundation
import AVFoundation
import AppKit

// 用法: swift inspect_clip.swift <vertical_mp4> <out_dir>
// 输出: 视频分辨率/帧率/时长、前 5 帧封面检查图、10 秒间隔缩略图拼图（定位纯人脸 vs PPT 区间）

guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: swift inspect_clip.swift <vertical.mp4> <out_dir>\n", stderr)
    exit(1)
}
let src = CommandLine.arguments[1]
let outDir = CommandLine.arguments[2]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

let asset = AVURLAsset(url: URL(fileURLWithPath: src))
let dur = CMTimeGetSeconds(asset.duration)
guard let vTrack = asset.tracks(withMediaType: .video).first else { fatalError("no video track") }
let w = Int(vTrack.naturalSize.width), h = Int(vTrack.naturalSize.height)
print("Video: \(w)x\(h) @ \(String(format: "%.2f", vTrack.nominalFrameRate))fps, dur=\(String(format: "%.2f", dur))s")

let gen = AVAssetImageGenerator(asset: asset)
gen.appliesPreferredTrackTransform = true
gen.requestedTimeToleranceBefore = .zero
gen.requestedTimeToleranceAfter = .zero

// 1. 导出前 5 帧确认封面帧数与原标题文字
for i in 0..<5 {
    let t = Double(i) / 30.0
    if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
        let rep = NSBitmapImageRep(cgImage: cg)
        try? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.78])?
            .write(to: URL(fileURLWithPath: String(format: "%@/start_%02d_%.3fs.jpg", outDir, i, t)))
    }
}

// 2. 导出 10 秒间隔缩略图拼图（快速确认纯人脸窗口 vs 全屏 PPT 区间）
let times: [Double] = stride(from: 10.0, through: max(10.0, dur - 2.0), by: 10.0).map { $0 }
let cols = 6, rows = max(1, (times.count + cols - 1) / cols)
let tw = 270, th = 152
let cw = cols * tw, ch = rows * (th + 24)
let dev = CGColorSpaceCreateDeviceRGB()
let c = CGContext(data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: 0,
                  space: dev, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
c.setFillColor(CGColor(colorSpace: dev, components: [0.1, 0.1, 0.1, 1])!)
c.fill(CGRect(x: 0, y: 0, width: cw, height: ch))
let font = NSFont.boldSystemFont(ofSize: 16)
let cropRect = (w == 1080 && h == 1920) ? CGRect(x: 0, y: 656, width: 1080, height: 608) : CGRect(x: 0, y: 0, width: w, height: h)

for (i, t) in times.enumerated() {
    let col = i % cols, row = i / cols
    let x = col * tw, y = ch - (row + 1) * (th + 24)
    if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil),
       let band = cg.cropping(to: cropRect) {
        c.draw(band, in: CGRect(x: x, y: y + 24, width: tw, height: th))
    }
    let ct = CTLineCreateWithAttributedString(NSAttributedString(string: String(format: "%.0fs", t), attributes: [.font: font, .foregroundColor: NSColor.yellow]))
    c.textPosition = CGPoint(x: CGFloat(x + 8), y: CGFloat(y + 5))
    CTLineDraw(ct, c)
}
try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.8])?
    .write(to: URL(fileURLWithPath: "\(outDir)/timeline_sheet.jpg"))
print("OK \(outDir)/timeline_sheet.jpg")
