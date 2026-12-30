import Foundation
import AVFoundation
import AppKit
import CoreText

// hook_render --src <orig.mp4> --out <sample.mp4> --mode <h|v>
//   --cover-end <sec> --hook-start <sec> --hook-end <sec>
//   --transition <flash|zoom> [--trans-dur 0.30] [--zoom-scale 1.08]
//   [--headline "文本"] [--id-text "银行螺丝钉｜钉大"] [--question "观众提问文本"]
//   [--chime-db -15] [--preview-dir <dir>]

func argv(_ k: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: k), i + 1 < a.count else { return nil }
    return a[i + 1]
}
func need(_ k: String) -> String {
    guard let v = argv(k) else { fatalError("missing \(k)") }
    return v
}

let srcPath = need("--src")
let outPath = need("--out")
let mode = need("--mode") // "h" or "v"
let coverEnd = Double(need("--cover-end"))!
let hookRangesSpec = argv("--hook-ranges") ?? ""
let hookStart = Double(argv("--hook-start") ?? "0")!
let hookEnd = Double(argv("--hook-end") ?? "0")!
let bodyStart = Double(argv("--body-start") ?? "\(coverEnd)")!
let transitionType = argv("--transition") ?? "flash" // "flash" or "zoom"
let transDur = Double(argv("--trans-dur") ?? "0.30")!
let zoomScale = CGFloat(Double(argv("--zoom-scale") ?? (mode == "v" ? "1.08" : "1.06"))!)
let headline = argv("--headline") ?? ""
let idText = argv("--id-text") ?? "银行螺丝钉｜钉大"
let questionText = argv("--question") ?? ""
let chimeDB = Float(argv("--chime-db") ?? "-15")!
let previewDir = argv("--preview-dir")
// Optional: override burned-in subtitle during a local hook time range, e.g. "0.0-1.10:利率之于资产"
let subOverrideSpec = argv("--sub-override") ?? ""
// Optional: clean 16:9 band source (vertical clip) to replace burned-in horizontal subs during override window
let cleanBandSrcPath = argv("--clean-band-src")
let autoTrimStart = CommandLine.arguments.contains("--auto-trim-start")
let cardThenHeadline = CommandLine.arguments.contains("--card-then-headline")
let idAfterCard = CommandLine.arguments.contains("--id-after-card")
let recMode = CommandLine.arguments.contains("--rec")
let dualColorHeadline = CommandLine.arguments.contains("--dual-color")
let recNoReplayLabel = CommandLine.arguments.contains("--rec-no-replay")
let keepOrigTitle = CommandLine.arguments.contains("--keep-orig-title")
let bodyOnlyMode = CommandLine.arguments.contains("--body-only")
let navyTheme = CommandLine.arguments.contains("--navy-theme")
let lowerRightTitle = argv("--lower-right-title") ?? ""
let transCleanHookSec = argv("--trans-clean-hook").flatMap(Double.init)
let transCleanBodySec = argv("--trans-clean-body").flatMap(Double.init)
let qcDir = argv("--qc-dir")

let dev = CGColorSpaceCreateDeviceRGB()

// ---------- Helpers ----------
func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }
func easeOutCubic(_ x: Double) -> Double {
    let t = clamp(x, 0.0, 1.0)
    return 1.0 - pow(1.0 - t, 3.0)
}
func smoothstep(_ x: Double) -> Double {
    let t = clamp(x, 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)
}

func savePNG(_ img: CGImage, to path: String) {
    let rep = NSBitmapImageRep(cgImage: img)
    if let data = rep.representation(using: .png, properties: [:]) {
        try? data.write(to: URL(fileURLWithPath: path))
    }
}

func makeCGImage(from pb: CVPixelBuffer) -> CGImage {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
    let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h,
                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                        space: dev,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                    CGBitmapInfo.byteOrder32Little.rawValue)!
    let img = ctx.makeImage()!
    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
    return img
}

func wrapHeadline(_ text: String, maxCharsPerLine: Int) -> [String] {
    if text.contains("|") {
        return text.split(separator: "|").map(String.init)
    }
    if text.count <= maxCharsPerLine {
        return [text]
    }
    // Try splitting at Chinese comma/colon/pause
    let seps: [Character] = ["，", "：", "、", "？", "！", " "]
    let chars = Array(text)
    let mid = chars.count / 2
    var bestIdx: Int? = nil
    var bestDist = 999
    for (i, ch) in chars.enumerated() {
        if seps.contains(ch) && i >= 2 && i <= chars.count - 3 {
            let d = abs(i - mid)
            if d < bestDist { bestDist = d; bestIdx = i }
        }
    }
    if let idx = bestIdx {
        let l1 = String(chars[0..<idx])
        let l2 = String(chars[(idx + 1)...])
        if !l1.isEmpty && !l2.isEmpty { return [l1, l2] }
    }
    return [String(chars[0..<mid]), String(chars[mid...])]
}

func drawRoundedRect(_ c: CGContext, rect: CGRect, radius: CGFloat) {
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    c.addPath(path)
}

// ---------- Pre-render Overlays ----------
// 1. Vertical headline (top black bar, RGB(250,244,198), SourceHanSansCN-Bold)
struct LayerImg { let img: CGImage; let rect: CGRect }

func makeVerticalHeadline(_ text: String, outW: Int, outH: Int, bandTopY: CGFloat) -> [LayerImg] {
    guard !text.isEmpty else { return [] }
    let lines = wrapHeadline(text, maxCharsPerLine: 8)
    let maxW = CGFloat(outW) - 100.0
    var em: CGFloat = lines.count == 1 ? 116.0 : 108.0
    let tcolor = NSColor(cgColor: CGColor(colorSpace: dev, components: [250.0/255, 244.0/255, 198.0/255, 1])!)!
    // Auto-shrink em so widest line fits maxW
    while em > 56 {
        let tf = NSFont(name: "SourceHanSansCN-Bold", size: em) ?? NSFont.boldSystemFont(ofSize: em)
        var widest: CGFloat = 0
        for l in lines {
            let ct = CTLineCreateWithAttributedString(NSAttributedString(string: l, attributes: [.font: tf, .foregroundColor: tcolor]))
            widest = max(widest, CTLineGetBoundsWithOptions(ct, .useGlyphPathBounds).width)
        }
        if widest <= maxW { break }
        em -= 4
    }
    let tf = NSFont(name: "SourceHanSansCN-Bold", size: em) ?? NSFont.boldSystemFont(ofSize: em)
    let pitch = em * 1.28
    let inkBottomAnchor: CGFloat = recMode ? (bandTopY - 135.0) : (bandTopY - 28.0) // leave clean room for REC bar when recMode
    let whiteCol = NSColor(cgColor: CGColor(colorSpace: dev, components: [1, 1, 1, 1])!)!
    let goldCol = NSColor(cgColor: CGColor(colorSpace: dev, components: [250.0/255, 214.0/255, 106.0/255, 1])!)!
    var res: [LayerImg] = []
    let n = lines.count
    for (i, l) in lines.enumerated() {
        let lineColor: NSColor
        if dualColorHeadline && n >= 2 {
            lineColor = (i == 0) ? whiteCol : goldCol
        } else {
            lineColor = tcolor
        }
        let ct = CTLineCreateWithAttributedString(NSAttributedString(string: l, attributes: [.font: tf, .foregroundColor: lineColor]))
        let ink = CTLineGetBoundsWithOptions(ct, .useGlyphPathBounds)
        let inkBottomTop = inkBottomAnchor - CGFloat(n - 1 - i) * pitch
        let inkTopTop = inkBottomTop - ink.height
        let iw = ceil(ink.width) + 8, ih = ceil(ink.height) + 8
        let c = CGContext(data: nil, width: Int(iw), height: Int(ih), bitsPerComponent: 8,
                          bytesPerRow: 0, space: dev,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setAllowsAntialiasing(true)
        c.textPosition = CGPoint(x: 4 - ink.origin.x, y: 4 - ink.origin.y)
        CTLineDraw(ct, c)
        let img = c.makeImage()!
        let rect = CGRect(x: (CGFloat(outW) - iw) / 2.0,
                          y: CGFloat(outH) - inkTopTop - ih + 4,
                          width: iw, height: ih)
        res.append(LayerImg(img: img, rect: rect))
    }
    return res
}

// 2. Horizontal headline banner (top-center pill, ultra-sleek & high so it NEVER touches hair)
func makeHorizontalHeadline(_ text: String, outW: Int, outH: Int) -> LayerImg? {
    guard !text.isEmpty else { return nil }
    let clean = text.replacingOccurrences(of: "|", with: " ")
    let em: CGFloat = 38.0
    let tf = NSFont(name: "SourceHanSansCN-Bold", size: em) ?? NSFont.boldSystemFont(ofSize: em)
    let tcolor = NSColor(cgColor: CGColor(colorSpace: dev, components: [250.0/255, 244.0/255, 198.0/255, 1])!)!
    let ct = CTLineCreateWithAttributedString(NSAttributedString(string: clean, attributes: [.font: tf, .foregroundColor: tcolor]))
    let ink = CTLineGetBoundsWithOptions(ct, .useGlyphPathBounds)
    let padX: CGFloat = 28, padY: CGFloat = 10
    let accentW: CGFloat = 7
    let iw = ceil(ink.width + padX * 2 + accentW + 10)
    let ih = ceil(ink.height + padY * 2)
    let c = CGContext(data: nil, width: Int(iw), height: Int(ih), bitsPerComponent: 8,
                      bytesPerRow: 0, space: dev,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setAllowsAntialiasing(true)
    drawRoundedRect(c, rect: CGRect(x: 0, y: 0, width: iw, height: ih), radius: 12)
    c.setFillColor(CGColor(colorSpace: dev, components: [16.0/255, 18.0/255, 24.0/255, 0.78])!)
    c.fillPath()
    drawRoundedRect(c, rect: CGRect(x: 12, y: 10, width: accentW, height: ih - 20), radius: 3.5)
    c.setFillColor(CGColor(colorSpace: dev, components: [235.0/255, 188.0/255, 96.0/255, 1.0])!)
    c.fillPath()
    c.textPosition = CGPoint(x: 12 + accentW + 14 - ink.origin.x, y: padY - ink.origin.y)
    CTLineDraw(ct, c)
    let img = c.makeImage()!
    let topY: CGFloat = 14.0
    let rect = CGRect(x: (CGFloat(outW) - iw) / 2.0,
                      y: CGFloat(outH) - topY - ih,
                      width: iw, height: ih)
    return LayerImg(img: img, rect: rect)
}

// 3. Identity badge ("银行螺丝钉｜钉大")
func makeIdentityBadge(_ text: String, mode: String, outW: Int, outH: Int, bandTopY: CGFloat) -> LayerImg? {
    guard !text.isEmpty else { return nil }
    let em: CGFloat = (mode == "v") ? 28.0 : 34.0
    let tf = NSFont(name: "SourceHanSansCN-Medium", size: em) ?? NSFont.systemFont(ofSize: em, weight: .medium)
    let tcolor = NSColor(cgColor: CGColor(colorSpace: dev, components: [1, 1, 1, 0.96])!)!
    let ct = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: tf, .foregroundColor: tcolor]))
    let ink = CTLineGetBoundsWithOptions(ct, .useGlyphPathBounds)
    let padX: CGFloat = (mode == "v") ? 18 : 22
    let padY: CGFloat = (mode == "v") ? 11 : 13
    let barW: CGFloat = (mode == "v") ? 5 : 6
    let iw = ceil(ink.width + padX * 2 + barW + 10)
    let ih = ceil(ink.height + padY * 2)
    let c = CGContext(data: nil, width: Int(iw), height: Int(ih), bitsPerComponent: 8,
                      bytesPerRow: 0, space: dev,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setAllowsAntialiasing(true)
    drawRoundedRect(c, rect: CGRect(x: 0, y: 0, width: iw, height: ih), radius: ih / 2.0)
    c.setFillColor(CGColor(colorSpace: dev, components: [0, 0, 0, 0.56])!)
    c.fillPath()
    drawRoundedRect(c, rect: CGRect(x: 14, y: padY * 0.75, width: barW, height: ih - padY * 1.5), radius: barW / 2.0)
    c.setFillColor(CGColor(colorSpace: dev, components: [235.0/255, 188.0/255, 96.0/255, 1.0])!)
    c.fillPath()
    c.textPosition = CGPoint(x: 14 + barW + 10 - ink.origin.x, y: padY - ink.origin.y)
    CTLineDraw(ct, c)
    let img = c.makeImage()!
    let rect: CGRect
    if mode == "v" {
        // Inside detected middle video band, top-left corner
        let topY: CGFloat = bandTopY + 18.0
        rect = CGRect(x: 22.0, y: CGFloat(outH) - topY - ih, width: iw, height: ih)
    } else {
        // Horizontal top-left corner
        let topY: CGFloat = 24.0
        rect = CGRect(x: 36.0, y: CGFloat(outH) - topY - ih, width: iw, height: ih)
    }
    return LayerImg(img: img, rect: rect)
}

// 3b. Clean lower-right two-line speaker title (v6 enlarged: 46/32px vertical, 60/40px horizontal, soft borderless vignette, no pill)
func makeLowerRightCredit(_ spec: String, mode: String, outW: Int, outH: Int, bandTopY: CGFloat, bandBotY: CGFloat) -> LayerImg? {
    guard !spec.isEmpty else { return nil }
    let parts = spec.split(separator: "|").map(String.init)
    let line1 = parts[0]
    let line2 = parts.count > 1 ? parts[1] : ""
    let em1: CGFloat = (mode == "v") ? 46.0 : 60.0
    let em2: CGFloat = (mode == "v") ? 32.0 : 40.0
    let f1 = NSFont(name: "SourceHanSansCN-Bold", size: em1) ?? NSFont.boldSystemFont(ofSize: em1)
    let f2 = NSFont(name: "SourceHanSansCN-Regular", size: em2) ?? NSFont.systemFont(ofSize: em2, weight: .regular)
    let c1 = NSColor(cgColor: CGColor(colorSpace: dev, components: [1, 1, 1, 0.98])!)!
    let c2 = NSColor(cgColor: CGColor(colorSpace: dev, components: [246.0/255, 232.0/255, 196.0/255, 0.96])!)!
    let ct1 = CTLineCreateWithAttributedString(NSAttributedString(string: line1, attributes: [.font: f1, .foregroundColor: c1]))
    let ink1 = CTLineGetBoundsWithOptions(ct1, .useGlyphPathBounds)
    let ct2 = line2.isEmpty ? nil : CTLineCreateWithAttributedString(NSAttributedString(string: line2, attributes: [.font: f2, .foregroundColor: c2]))
    let ink2 = ct2.map { CTLineGetBoundsWithOptions($0, .useGlyphPathBounds) } ?? .zero
    let gap: CGFloat = (mode == "v") ? 12.0 : 16.0
    let barW: CGFloat = (mode == "v") ? 5.0 : 6.0
    let barGap: CGFloat = (mode == "v") ? 16.0 : 20.0
    let textW = max(ink1.width, ink2.width)
    let textH = ink1.height + (line2.isEmpty ? 0 : (gap + ink2.height))
    let contentW = textW + barGap + barW
    let fadeX: CGFloat = (mode == "v") ? 130.0 : 175.0
    let fadeY: CGFloat = (mode == "v") ? 68.0 : 92.0
    let iw = ceil(contentW + fadeX * 2.0)
    let ih = ceil(textH + fadeY * 2.0)
    let c = CGContext(data: nil, width: Int(iw), height: Int(ih), bitsPerComponent: 8,
                      bytesPerRow: 0, space: dev,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setAllowsAntialiasing(true)
    // Soft borderless elliptical radial vignette (startRadius=0, fades to alpha=0 strictly inside all 4 canvas edges)
    c.saveGState()
    let vigColors = [
        CGColor(colorSpace: dev, components: [0, 0, 0, 0.64])!,
        CGColor(colorSpace: dev, components: [0, 0, 0, 0.50])!,
        CGColor(colorSpace: dev, components: [0, 0, 0, 0.22])!,
        CGColor(colorSpace: dev, components: [0, 0, 0, 0.05])!,
        CGColor(colorSpace: dev, components: [0, 0, 0, 0.0])!
    ] as CFArray
    let vig = CGGradient(colorsSpace: dev, colors: vigColors, locations: [0.0, 0.42, 0.70, 0.88, 1.0])!
    let rx = iw * 0.48
    let ry = ih * 0.48
    c.translateBy(x: iw * 0.5, y: ih * 0.5)
    c.scaleBy(x: rx, y: ry)
    c.drawRadialGradient(vig, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1.0, options: [])
    c.restoreGState()

    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -2), blur: 10,
                color: CGColor(colorSpace: dev, components: [0, 0, 0, 0.90])!)
    let barX = fadeX + textW + barGap
    c.setFillColor(CGColor(colorSpace: dev, components: [238.0/255, 198.0/255, 114.0/255, 0.96])!)
    c.fill(CGRect(x: barX, y: fadeY + 2, width: barW, height: textH - 4))
    let y1 = fadeY + (line2.isEmpty ? 0 : (ink2.height + gap)) - ink1.origin.y
    c.textPosition = CGPoint(x: barX - barGap - ink1.width - ink1.origin.x, y: y1)
    CTLineDraw(ct1, c)
    if let ct2 = ct2 {
        let y2 = fadeY - ink2.origin.y
        c.textPosition = CGPoint(x: barX - barGap - ink2.width - ink2.origin.x, y: y2)
        CTLineDraw(ct2, c)
    }
    c.restoreGState()
    let img = c.makeImage()!
    let rect: CGRect
    if mode == "v" {
        // Inside 16:9 video band, lower-right corner (bar right at outW - 28, text base at bandBotCG + 26)
        rect = CGRect(x: CGFloat(outW) - 28.0 - (fadeX + contentW),
                      y: CGFloat(outH) - bandBotY + 26.0 - fadeY,
                      width: iw, height: ih)
    } else {
        // Horizontal: lower-right, clearly above bottom subtitles (bar right at outW - 48, text base at 279)
        rect = CGRect(x: CGFloat(outW) - 48.0 - (fadeX + contentW),
                      y: 279.0 - fadeY,
                      width: iw, height: ih)
    }
    return LayerImg(img: img, rect: rect)
}

// 4. Viewer Question Card (enlarged: vertical near headline width ~920px; horizontal on left empty curtain, no face/book overlap)
func makeQuestionCard(_ text: String, mode: String, outW: Int, outH: Int) -> LayerImg? {
    guard !text.isEmpty else { return nil }
    let maxChars = (mode == "v") ? 14 : 9
    let lines = wrapHeadline(text, maxCharsPerLine: maxChars)
    let tagEm: CGFloat = (mode == "v") ? 36.0 : 30.0
    let bodyEm: CGFloat = (mode == "v") ? 54.0 : 44.0
    let tagFont = NSFont(name: "SourceHanSansCN-Bold", size: tagEm) ?? NSFont.boldSystemFont(ofSize: tagEm)
    let bodyFont = NSFont(name: "SourceHanSansCN-Bold", size: bodyEm) ?? NSFont.boldSystemFont(ofSize: bodyEm)
    let tagColor = NSColor(cgColor: CGColor(colorSpace: dev, components: [168.0/255, 102.0/255, 16.0/255, 1])!)!
    let bodyColor = NSColor(cgColor: CGColor(colorSpace: dev, components: [28.0/255, 32.0/255, 38.0/255, 1])!)!

    let tagCT = CTLineCreateWithAttributedString(NSAttributedString(string: "观众提问", attributes: [.font: tagFont, .foregroundColor: tagColor]))
    let tagInk = CTLineGetBoundsWithOptions(tagCT, .useGlyphPathBounds)
    var bodyCTs: [CTLine] = [], bodyInks: [CGRect] = []
    var maxLineW: CGFloat = tagInk.width + 36
    for l in lines {
        let ct = CTLineCreateWithAttributedString(NSAttributedString(string: l, attributes: [.font: bodyFont, .foregroundColor: bodyColor]))
        let ink = CTLineGetBoundsWithOptions(ct, .useGlyphPathBounds)
        bodyCTs.append(ct); bodyInks.append(ink)
        maxLineW = max(maxLineW, ink.width)
    }
    let padX: CGFloat = (mode == "v") ? 46 : 36
    let padY: CGFloat = (mode == "v") ? 34 : 28
    let tagH: CGFloat = tagInk.height + 18
    let linePitch: CGFloat = bodyEm * 1.38
    let bodyTotalH: CGFloat = CGFloat(lines.count) * linePitch
    let shadowPad: CGFloat = 20
    let minBoxW: CGFloat = (mode == "v") ? 900.0 : 460.0
    let maxBoxW: CGFloat = (mode == "v") ? 960.0 : 560.0
    let boxW = min(maxBoxW, max(minBoxW, ceil(maxLineW + padX * 2)))
    let boxH = ceil(padY + tagH + 20 + bodyTotalH + padY - (linePitch - bodyEm))
    let iw = boxW + shadowPad * 2
    let ih = boxH + shadowPad * 2

    let c = CGContext(data: nil, width: Int(iw), height: Int(ih), bitsPerComponent: 8,
                      bytesPerRow: 0, space: dev,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setAllowsAntialiasing(true)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -5), blur: 16,
                color: CGColor(colorSpace: dev, components: [0, 0, 0, 0.36])!)
    drawRoundedRect(c, rect: CGRect(x: shadowPad, y: shadowPad, width: boxW, height: boxH), radius: 24)
    c.setFillColor(CGColor(colorSpace: dev, components: [1, 1, 1, 0.96])!)
    c.fillPath()
    c.restoreGState()

    let tagPillW = tagInk.width + 30
    let tagPillX = shadowPad + padX
    let tagPillY = shadowPad + boxH - padY - tagH
    drawRoundedRect(c, rect: CGRect(x: tagPillX, y: tagPillY, width: tagPillW, height: tagH), radius: 10)
    c.setFillColor(CGColor(colorSpace: dev, components: [252.0/255, 240.0/255, 214.0/255, 1])!)
    c.fillPath()
    c.textPosition = CGPoint(x: tagPillX + 15 - tagInk.origin.x,
                             y: tagPillY + (tagH - tagInk.height) / 2.0 - tagInk.origin.y)
    CTLineDraw(tagCT, c)

    var curTopY = tagPillY - 20
    for (i, ct) in bodyCTs.enumerated() {
        let ink = bodyInks[i]
        let baseY = curTopY - ink.height - ink.origin.y
        c.textPosition = CGPoint(x: shadowPad + padX - ink.origin.x, y: baseY)
        CTLineDraw(ct, c)
        curTopY -= linePitch
    }
    let img = c.makeImage()!
    let rect: CGRect
    if mode == "v" {
        // Centered cleanly in upper black space, near headline width (~920px)
        let topY: CGFloat = 210.0
        rect = CGRect(x: (CGFloat(outW) - iw) / 2.0,
                      y: CGFloat(outH) - topY - ih,
                      width: iw, height: ih)
    } else {
        // Horizontal: left empty curtain area (never blocks face or right-side books!)
        let topY: CGFloat = 170.0
        rect = CGRect(x: 36.0,
                      y: CGFloat(outH) - topY - ih,
                      width: iw, height: ih)
    }
    return LayerImg(img: img, rect: rect)
}

// ---------- Load Source Asset ----------
let srcAsset = AVURLAsset(url: URL(fileURLWithPath: srcPath))
guard let vTrack = srcAsset.tracks(withMediaType: .video).first else { fatalError("no video track") }
let natSize = vTrack.naturalSize
let OUTW = Int(natSize.width)
let OUTH = Int(natSize.height)
let fps = Double(vTrack.nominalFrameRate > 0 ? vTrack.nominalFrameRate : 30.0)
let srcDur = CMTimeGetSeconds(srcAsset.duration)
var rawRanges: [(Double, Double)] = []
if !hookRangesSpec.isEmpty {
    for part in hookRangesSpec.split(separator: ",") {
        let ab = part.split(separator: "-").map { Double($0)! }
        if ab.count == 2 && ab[1] > ab[0] { rawRanges.append((ab[0], ab[1])) }
    }
} else {
    rawRanges.append((hookStart, hookEnd))
}
let hookDur = rawRanges.reduce(0.0) { $0 + ($1.1 - $1.0) }
guard bodyOnlyMode || (!rawRanges.isEmpty && hookDur > 0.5) else { fatalError("invalid hook ranges") }

FileHandle.standardError.write("源片: \(OUTW)x\(OUTH) @\(String(format: "%.2f", fps))fps  时长=\(String(format: "%.2f", srcDur))s  封面止=\(coverEnd)s  正文起=\(bodyStart)s  开头段=\(rawRanges) (\(String(format: "%.2f", hookDur))s)  过渡=\(transitionType) \(transDur)s  REC=\(recMode)\n".data(using: .utf8)!)

// ---------- Extract PCM Audio ----------
func extractPCM(asset: AVAsset, start: Double, end: Double) -> [Float] {
    guard let aTrack = asset.tracks(withMediaType: .audio).first else { return [] }
    let reader = try! AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 44100),
                                   duration: CMTime(seconds: max(0, end - start), preferredTimescale: 44100))
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 44100,
        AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false
    ]
    let out = AVAssetReaderTrackOutput(track: aTrack, outputSettings: settings)
    reader.add(out)
    reader.startReading()
    var samples: [Float] = []
    while let sb = out.copyNextSampleBuffer() {
        if let bb = CMSampleBufferGetDataBuffer(sb) {
            var length = 0
            var ptr: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &ptr)
            if let p = ptr, length > 0 {
                let count = length / MemoryLayout<Float>.size
                p.withMemoryRebound(to: Float.self, capacity: count) { fp in
                    samples.append(contentsOf: UnsafeBufferPointer(start: fp, count: count))
                }
            }
        }
        CMSampleBufferInvalidate(sb)
    }
    return samples
}

func rmsLevel(_ samples: [Float]) -> Float {
    guard !samples.isEmpty else { return 0.1 }
    var sum: Double = 0
    for s in samples { sum += Double(s * s) }
    return max(Float(sqrt(sum / Double(samples.count))), 0.01)
}

func applyFade(_ samples: inout [Float], fadeInSec: Double, fadeOutSec: Double, sr: Double = 44100) {
    let frames = samples.count / 2
    let fin = min(Int(fadeInSec * sr), frames)
    let fout = min(Int(fadeOutSec * sr), frames)
    for i in 0..<fin {
        let g = Float(i) / Float(max(fin, 1))
        samples[i * 2] *= g; samples[i * 2 + 1] *= g
    }
    for i in 0..<fout {
        let idx = frames - 1 - i
        let g = Float(i) / Float(max(fout, 1))
        samples[idx * 2] *= g; samples[idx * 2 + 1] *= g
    }
}

// Synthesize soft, pleasant transition chime (stereo Float32 @44100Hz)
func makeSoftChime(dur: Double, amp: Float, softMode: Bool, sr: Double = 44100) -> [Float] {
    let frames = Int(dur * sr)
    var buf = [Float](repeating: 0, count: frames * 2)
    for i in 0..<frames {
        let t = Double(i) / sr
        let p = t / dur
        let env = sin(Double.pi * min(p * 1.15, 1.0)) * exp(-t * (softMode ? 12.0 : 9.0))
        let s: Double
        if softMode {
            // Very gentle warm low-mid whoosh/tick for scheme B or question pop
            let f1 = 523.25 // C5
            let f2 = 659.25 // E5
            s = (0.65 * sin(2 * .pi * f1 * t) + 0.35 * sin(2 * .pi * f2 * t)) * env
        } else {
            // Clean bright-warm 2-tone chime for scheme A flash
            let f1 = 783.99 // G5
            let f2 = 1046.50 // C6
            let env2 = t > 0.045 ? sin(Double.pi * min((t - 0.045) / (dur - 0.045), 1.0)) * exp(-(t - 0.045) * 10.0) : 0.0
            s = (0.55 * sin(2 * .pi * f1 * t) * env + 0.65 * sin(2 * .pi * f2 * max(0, t - 0.045)) * env2)
        }
        let v = Float(s) * amp
        buf[i * 2] = v
        buf[i * 2 + 1] = v
    }
    return buf
}

let sr = 44100.0
var effRanges = rawRanges
var hookPCM: [Float] = []
if !bodyOnlyMode {
for (idxR, rg) in effRanges.enumerated() {
    var segPCM = extractPCM(asset: srcAsset, start: rg.0, end: rg.1)
    if idxR == 0 && autoTrimStart && segPCM.count > 4410 {
        let vRMS = rmsLevel(segPCM)
        let winFrames = 441
        let thresh = vRMS * 0.12
        var onsetFrame = 0
        let maxScanFrames = min(segPCM.count / 2, Int(0.60 * sr))
        var f = 0
        while f + winFrames <= maxScanFrames {
            var sum: Double = 0
            for i in (f * 2)..<((f + winFrames) * 2) {
                let s = Double(segPCM[i]); sum += s * s
            }
            let wRms = Float(sqrt(sum / Double(winFrames * 2)))
            if wRms >= thresh { onsetFrame = f; break }
            f += winFrames
        }
        let trimSec = max(0.0, Double(onsetFrame) / sr - 0.03)
        if trimSec > 0.02 {
            effRanges[0] = (rg.0 + trimSec, rg.1)
            segPCM = extractPCM(asset: srcAsset, start: effRanges[0].0, end: effRanges[0].1)
            FileHandle.standardError.write("自动裁去开口前空白: +\(String(format: "%.3f", trimSec))s -> 新起点 \(String(format: "%.3f", effRanges[0].0))s\n".data(using: .utf8)!)
        }
    }
    applyFade(&segPCM, fadeInSec: 0.008, fadeOutSec: 0.012, sr: sr)
    hookPCM.append(contentsOf: segPCM)
}
}
let voiceRMS = rmsLevel(hookPCM)
let effHookDur = effRanges.reduce(0.0) { $0 + ($1.1 - $1.0) }

var bodyPCM = extractPCM(asset: srcAsset, start: bodyStart, end: srcDur)
applyFade(&bodyPCM, fadeInSec: 0.010, fadeOutSec: 0.010, sr: sr)

func normalizeChime(_ raw: [Float], targetRMS: Float) -> [Float] {
    let cur = rmsLevel(raw)
    guard cur > 1e-6 else { return raw }
    let gain = targetRMS / cur
    return raw.map { clamp($0 * gain, -0.95, 0.95) }
}

if !questionText.isEmpty {
    let targetPopRMS = voiceRMS * pow(10.0, (chimeDB - 2.0) / 20.0)
    let pop = normalizeChime(makeSoftChime(dur: 0.16, amp: 1.0, softMode: true, sr: sr), targetRMS: targetPopRMS)
    let offset = Int(0.02 * sr) * 2
    for i in 0..<pop.count {
        if offset + i < hookPCM.count {
            hookPCM[offset + i] = clamp(hookPCM[offset + i] + pop[i], -0.98, 0.98)
        }
    }
}

let coverFramesPCM = Int((coverEnd * sr).rounded())
let transFramesPCM = Int((transDur * sr).rounded())
var transPCM = [Float](repeating: 0, count: transFramesPCM * 2)
if transitionType == "flash" {
    let targetRMS = voiceRMS * pow(10.0, chimeDB / 20.0)
    let chime = normalizeChime(makeSoftChime(dur: min(0.22, transDur - 0.04), amp: 1.0, softMode: false, sr: sr), targetRMS: targetRMS)
    let actualRMS = rmsLevel(chime)
    let deltaDB = 20.0 * log10(actualRMS / voiceRMS)
    FileHandle.standardError.write("方案A提示音校准: voiceRMS=\(String(format: "%.1f", 20*log10(voiceRMS)))dBFS  chimeRMS=\(String(format: "%.1f", 20*log10(actualRMS)))dBFS  差值=\(String(format: "%.1f", deltaDB))dB\n".data(using: .utf8)!)
    let startOff = Int(0.03 * sr) * 2
    for i in 0..<chime.count {
        if startOff + i < transPCM.count { transPCM[startOff + i] = chime[i] }
    }
} else {
    let targetRMS = voiceRMS * pow(10.0, (chimeDB - 5.0) / 20.0)
    let chime = normalizeChime(makeSoftChime(dur: min(0.16, transDur - 0.06), amp: 1.0, softMode: true, sr: sr), targetRMS: targetRMS)
    let startOff = Int(0.05 * sr) * 2
    for i in 0..<chime.count {
        if startOff + i < transPCM.count { transPCM[startOff + i] = chime[i] }
    }
}

var fullPCM: [Float] = []
if bodyOnlyMode {
    fullPCM = extractPCM(asset: srcAsset, start: 0, end: srcDur)
} else {
    fullPCM.reserveCapacity((coverFramesPCM + transFramesPCM) * 2 + hookPCM.count + bodyPCM.count)
    fullPCM.append(contentsOf: [Float](repeating: 0, count: coverFramesPCM * 2))
    fullPCM.append(contentsOf: hookPCM)
    fullPCM.append(contentsOf: transPCM)
    fullPCM.append(contentsOf: bodyPCM)
}

// ---------- Frame Reader Helper (exact frame-aligned pts filter!) ----------
func readFrames(asset: AVAsset, track: AVAssetTrack, start: Double, end: Double) -> [(Double, CGImage)] {
    let reader = try! AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, start), preferredTimescale: 600),
                                   duration: CMTime(seconds: max(0.01, end - start), preferredTimescale: 600))
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
    ])
    out.alwaysCopiesSampleData = false
    reader.add(out)
    reader.startReading()
    var frames: [(Double, CGImage)] = []
    while let sb = out.copyNextSampleBuffer() {
        let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
        if pts >= start - 0.002 && pts < end - 0.004, let pb = CMSampleBufferGetImageBuffer(sb) {
            frames.append((pts, makeCGImage(from: pb)))
        }
        CMSampleBufferInvalidate(sb)
    }
    return frames
}

let coverImgs = readFrames(asset: srcAsset, track: vTrack, start: 0, end: coverEnd)
var hookImgs: [(Double, CGImage)] = []
if !bodyOnlyMode {
    for rg in effRanges {
        hookImgs.append(contentsOf: readFrames(asset: srcAsset, track: vTrack, start: rg.0, end: rg.1))
    }
    guard !hookImgs.isEmpty else { fatalError("no hook frames read") }
}
FileHandle.standardError.write("整帧对齐: cover=\(coverImgs.count)帧(\(String(format: "%.3f", Double(coverImgs.count)/fps))s)  hook=\(hookImgs.count)帧\n".data(using: .utf8)!)

// Grab first body frame for transition blending & band detection
let firstBodyImgs = readFrames(asset: srcAsset, track: vTrack, start: bodyStart, end: bodyStart + 0.15)
let firstBodyImg = firstBodyImgs.first?.1 ?? (hookImgs.last?.1 ?? coverImgs.first!.1)

// Auto-detect exact vertical video band (top-origin) so we never have a shirt/edge seam
func detectVerticalBand(_ img: CGImage) -> (Int, Int) {
    let w = img.width, h = img.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let c = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: dev, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    // Scan rows from y=400..1500 along left edge x=15..65 (clean of titles & subs)
    var topY = 656, botY = 1264
    var foundTop = false
    for y in 400..<1500 {
        var sum = 0
        for x in 15..<65 {
            let off = (y * w + x) * 4
            sum += Int(bytes[off]) + Int(bytes[off+1]) + Int(bytes[off+2])
        }
        let avg = sum / (50 * 3)
        if avg > 10 {
            if !foundTop { topY = y; foundTop = true }
            botY = y + 1
        }
    }
    return (topY, botY)
}

let (detBandTop, detBandBot) = (mode == "v") ? detectVerticalBand(firstBodyImg) : (0, OUTH)
if mode == "v" {
    FileHandle.standardError.write("自动检测竖版视频带: y=\(detBandTop)..\(detBandBot) (h=\(detBandBot - detBandTop))\n".data(using: .utf8)!)
}
let vHeadlines = (mode == "v") ? makeVerticalHeadline(headline, outW: OUTW, outH: OUTH, bandTopY: CGFloat(detBandTop)) : []
let hHeadline = (mode == "h") ? makeHorizontalHeadline(headline, outW: OUTW, outH: OUTH) : nil
let idBadge = lowerRightTitle.isEmpty ? makeIdentityBadge(idText, mode: mode, outW: OUTW, outH: OUTH, bandTopY: CGFloat(detBandTop)) : nil
let lrCredit = makeLowerRightCredit(lowerRightTitle, mode: mode, outW: OUTW, outH: OUTH, bandTopY: CGFloat(detBandTop), bandBotY: CGFloat(detBandBot))
let qCard = makeQuestionCard(questionText, mode: mode, outW: OUTW, outH: OUTH)

// Optional subtitle override (exact match to 视觉规格标定: SourceHanSansCN-Medium, black fill + white round outer stroke)
struct SubOverride { let start: Double; let end: Double; let img: CGImage; let rect: CGRect }
var subOverrides: [SubOverride] = []
if !subOverrideSpec.isEmpty {
    let subEm: CGFloat = (mode == "v") ? 75.0 : 133.5
    let subStroke: CGFloat = (mode == "v") ? 5.6 : 10.0
    let sf = NSFont(name: "SourceHanSansCN-Medium", size: subEm) ?? NSFont.systemFont(ofSize: subEm, weight: .medium)
    for item in subOverrideSpec.split(separator: "|") {
        let p = item.split(separator: ":", maxSplits: 1).map(String.init)
        guard p.count == 2 else { continue }
        let rg = p[0].split(separator: "-").map { Double($0)! }
        let text = p[1]
        let ctFill = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: sf, .foregroundColor: NSColor.black]))
        let ctStroke = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: sf, .foregroundColor: NSColor.white]))
        let ink = CTLineGetBoundsWithOptions(ctFill, .useGlyphPathBounds)
        let pad = subStroke + 2
        let iw = ceil(ink.width + 2 * pad), ih = ceil(ink.height + 2 * pad)
        let c = CGContext(data: nil, width: Int(iw), height: Int(ih), bitsPerComponent: 8, bytesPerRow: 0,
                          space: dev, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setAllowsAntialiasing(true); c.setLineJoin(.round); c.setLineCap(.round)
        let bx = pad - ink.origin.x, by = pad - ink.origin.y
        c.saveGState(); c.setTextDrawingMode(.stroke); c.setLineWidth(subStroke * 2)
        c.setStrokeColor(CGColor(colorSpace: dev, components: [1, 1, 1, 1])!)
        c.textPosition = CGPoint(x: bx, y: by); CTLineDraw(ctStroke, c); c.restoreGState()
        c.saveGState(); c.setTextDrawingMode(.fill)
        c.setFillColor(CGColor(colorSpace: dev, components: [0, 0, 0, 1])!)
        c.textPosition = CGPoint(x: bx, y: by); CTLineDraw(ctFill, c); c.restoreGState()
        let img = c.makeImage()!
        let yBottom: CGFloat
        if mode == "v" {
            // Match original vertical subtitle position: top edge ~ detBandBot + 10px
            let topY = CGFloat(detBandBot) + 10.0
            yBottom = CGFloat(OUTH) - topY - ih
        } else {
            // Horizontal: bottomGap=75 + strokeOuter=10
            yBottom = 75.0 + subStroke - pad
        }
        let rect = CGRect(x: (CGFloat(OUTW) - iw) / 2.0, y: yBottom, width: iw, height: ih)
        subOverrides.append(SubOverride(start: rg[0], end: rg[1], img: img, rect: rect))
    }
}

var cleanHookImgs: [(Double, CGImage)] = []
var cleanFirstBodyBand: CGImage? = nil
var cleanLastHookBand: CGImage? = nil
var cleanBandRect = CGRect(x: 0, y: 656, width: 1080, height: 608)
if mode == "h", let cpath = cleanBandSrcPath {
    let cAsset = AVURLAsset(url: URL(fileURLWithPath: cpath))
    if let cvTrack = cAsset.tracks(withMediaType: .video).first {
        let cBody = readFrames(asset: cAsset, track: cvTrack, start: bodyStart, end: bodyStart + 0.15)
        if let firstClean = cBody.first?.1 {
            let (ct, cb) = detectVerticalBand(firstClean)
            let cw = CGFloat(firstClean.width)
            let exactH = (cw * CGFloat(OUTH) / CGFloat(OUTW)).rounded()
            let midY = CGFloat(ct + cb) / 2.0
            let exactTop = (midY - exactH / 2.0).rounded()
            cleanBandRect = CGRect(x: 0, y: exactTop, width: cw, height: exactH)
            FileHandle.standardError.write("横版纯净带严格16:9裁切: y=\(Int(exactTop))..\(Int(exactTop + exactH)) (\(Int(cw))x\(Int(exactH)))\n".data(using: .utf8)!)
            cleanFirstBodyBand = firstClean.cropping(to: cleanBandRect)
        }
        for rg in effRanges {
            cleanHookImgs.append(contentsOf: readFrames(asset: cAsset, track: cvTrack, start: rg.0, end: rg.1))
        }
        if let lastClean = cleanHookImgs.last?.1 {
            cleanLastHookBand = lastClean.cropping(to: cleanBandRect)
        }
    }
}

// Patch only the horizontal bottom subtitle zone (top-origin y=830..1045) from a subtitle-free frame of the same video
func patchCleanSubZone(base: CGImage, cleanSrc: CGImage) -> CGImage {
    let w = base.width, h = base.height
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                      space: dev, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
    // Top-origin subtitle band y=820..1050 -> CG bottom-origin y=30..260 (with 24px soft top feather)
    let bandTopOriginY = 820
    let bandH = min(240, h - bandTopOriginY)
    guard bandH > 40, let patch = cleanSrc.cropping(to: CGRect(x: 0, y: bandTopOriginY, width: w, height: bandH)) else { return base }
    let cgY = h - bandTopOriginY - bandH
    // Draw main lower solid region (excluding top 24px feather)
    let feather = 24
    if let solidPatch = cleanSrc.cropping(to: CGRect(x: 0, y: bandTopOriginY + feather, width: w, height: bandH - feather)) {
        c.draw(solidPatch, in: CGRect(x: 0, y: cgY, width: w, height: bandH - feather))
    }
    // Soft 24px vertical blend at top edge of patch
    for dy in 0..<feather {
        let a = CGFloat(dy + 1) / CGFloat(feather + 1)
        if let rowImg = patch.cropping(to: CGRect(x: 0, y: dy, width: w, height: 1)) {
            c.saveGState()
            c.setAlpha(a)
            c.draw(rowImg, in: CGRect(x: 0, y: cgY + (bandH - 1 - dy), width: w, height: 1))
            c.restoreGState()
        }
    }
    return c.makeImage() ?? base
}

if mode == "h", let tHook = transCleanHookSec, let lastHook = hookImgs.last?.1 {
    if let cleanImg = readFrames(asset: srcAsset, track: vTrack, start: tHook, end: tHook + 0.10).first?.1 {
        cleanLastHookBand = patchCleanSubZone(base: lastHook, cleanSrc: cleanImg)
        FileHandle.standardError.write("横版过渡淡出清字幕: 已用 \(tHook)s 干净底条修补\n".data(using: .utf8)!)
    }
}
if mode == "h", let tBody = transCleanBodySec {
    if let cleanImg = readFrames(asset: srcAsset, track: vTrack, start: tBody, end: tBody + 0.10).first?.1 {
        cleanFirstBodyBand = patchCleanSubZone(base: firstBodyImg, cleanSrc: cleanImg)
        FileHandle.standardError.write("横版过渡淡入清字幕: 已用 \(tBody)s 干净底条修补\n".data(using: .utf8)!)
    }
}

// ---------- Drawing Helper for Hook / Transition / Navy Theme ----------
let vBandTop = CGRect(x: 0, y: CGFloat(detBandTop), width: CGFloat(OUTW), height: CGFloat(detBandBot - detBandTop))
let vBandCG = CGRect(x: 0, y: CGFloat(OUTH - detBandBot), width: CGFloat(OUTW), height: CGFloat(detBandBot - detBandTop))

// Pre-render Scheme A Navy Theme background (gradient + video band shadow + unified 94px white/gold title, NO eyebrow header)
func makeNavyBgImage() -> CGImage {
    let c = CGContext(data: nil, width: OUTW, height: OUTH, bitsPerComponent: 8, bytesPerRow: 0,
                      space: dev, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setAllowsAntialiasing(true)
    let gradColors = [
        CGColor(colorSpace: dev, components: [16.0/255, 34.0/255, 64.0/255, 1])!,
        CGColor(colorSpace: dev, components: [30.0/255, 58.0/255, 102.0/255, 1])!,
        CGColor(colorSpace: dev, components: [14.0/255, 30.0/255, 58.0/255, 1])!
    ] as CFArray
    let grad = CGGradient(colorsSpace: dev, colors: gradColors, locations: [0.0, 0.52, 1.0])!
    c.drawLinearGradient(grad, start: CGPoint(x: CGFloat(OUTW)/2, y: CGFloat(OUTH)), end: CGPoint(x: CGFloat(OUTW)/2, y: 0), options: [])
    // Soft drop shadow behind 16:9 video band
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -6), blur: 28, color: CGColor(colorSpace: dev, components: [0, 0, 0, 0.55])!)
    c.setFillColor(CGColor(colorSpace: dev, components: [0, 0, 0, 1])!)
    c.fill(vBandCG)
    c.restoreGState()
    // Unified refined title (94px auto-shrink, line 1 white, line 2 warm gold, NO eyebrow header)
    if !headline.isEmpty {
        let lines = wrapHeadline(headline, maxCharsPerLine: 9)
        let maxW = CGFloat(OUTW) - 100.0
        var em: CGFloat = 94.0
        let wCol = NSColor(cgColor: CGColor(colorSpace: dev, components: [248.0/255, 250.0/255, 252.0/255, 0.98])!)!
        let warmG = NSColor(cgColor: CGColor(colorSpace: dev, components: [246.0/255, 212.0/255, 126.0/255, 1])!)!
        while em > 56 {
            let tf = NSFont(name: "SourceHanSansCN-Bold", size: em) ?? NSFont.boldSystemFont(ofSize: em)
            var widest: CGFloat = 0
            for l in lines {
                let ct = CTLineCreateWithAttributedString(NSAttributedString(string: l, attributes: [.font: tf, .foregroundColor: wCol]))
                widest = max(widest, CTLineGetBoundsWithOptions(ct, .useGlyphPathBounds).width)
            }
            if widest <= maxW { break }
            em -= 4
        }
        let tf = NSFont(name: "SourceHanSansCN-Bold", size: em) ?? NSFont.boldSystemFont(ofSize: em)
        let baselines: [CGFloat] = (lines.count == 1) ? [vBandCG.maxY + 160.0] : [vBandCG.maxY + 231.0, vBandCG.maxY + 101.0]
        for (i, l) in lines.prefix(2).enumerated() {
            let col = (lines.count >= 2 && i == 1) ? warmG : wCol
            let ct = CTLineCreateWithAttributedString(NSAttributedString(string: l, attributes: [.font: tf, .foregroundColor: col]))
            let ink = CTLineGetBoundsWithOptions(ct, .useGlyphPathBounds)
            c.saveGState()
            c.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: CGColor(colorSpace: dev, components: [0, 0, 0, 0.65])!)
            c.textPosition = CGPoint(x: CGFloat(OUTW)/2.0 - ink.width/2.0 - ink.origin.x, y: baselines[i] - ink.origin.y)
            CTLineDraw(ct, c)
            c.restoreGState()
        }
    }
    return c.makeImage()!
}

let navyBgImg: CGImage? = (navyTheme && mode == "v") ? makeNavyBgImage() : nil

func drawNavyHairlines(_ c: CGContext) {
    c.setFillColor(CGColor(colorSpace: dev, components: [218.0/255, 188.0/255, 124.0/255, 0.50])!)
    c.fill(CGRect(x: 0, y: vBandCG.maxY, width: CGFloat(OUTW), height: 2))
    c.fill(CGRect(x: 0, y: vBandCG.minY - 2, width: CGFloat(OUTW), height: 2))
}

// Extract burned-in vertical bottom subtitle strip (white-stroked black glyphs on #000000) with border flood-fill alpha keying
func extractTransparentSubStrip(from srcImg: CGImage) -> (CGImage, CGRect)? {
    let subH = min(220, OUTH - detBandBot)
    guard subH > 20 else { return nil }
    let subTop = CGRect(x: 0, y: CGFloat(detBandBot), width: CGFloat(OUTW), height: CGFloat(subH))
    guard let subCrop = srcImg.cropping(to: subTop) else { return nil }
    let w = OUTW, h = subH
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    guard let sc = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                             space: dev, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    sc.draw(subCrop, in: CGRect(x: 0, y: 0, width: w, height: h))

    // Quick check if strip has any non-black pixels at all
    var hasInk = false
    var yCheck = 4
    while yCheck < h && !hasInk {
        var xCheck = 40
        while xCheck < w - 40 {
            let o = (yCheck * w + xCheck) * 4
            if buf[o] > 30 || buf[o+1] > 30 || buf[o+2] > 30 { hasInk = true; break }
            xCheck += 6
        }
        yCheck += 4
    }
    if !hasInk { return nil }

    // BFS flood-fill pure-black background from all 4 borders (threshold <= 24)
    let total = w * h
    var visited = [UInt8](repeating: 0, count: total)
    var queue = [Int]()
    queue.reserveCapacity(total / 2)
    @inline(__always) func isBg(_ idx: Int) -> Bool {
        let o = idx * 4
        return buf[o] < 26 && buf[o+1] < 26 && buf[o+2] < 26
    }
    func tryEnqueue(_ idx: Int) {
        if visited[idx] == 0 && isBg(idx) {
            visited[idx] = 1
            queue.append(idx)
        }
    }
    for x in 0..<w { tryEnqueue(x); tryEnqueue((h - 1) * w + x) }
    for y in 0..<h { tryEnqueue(y * w); tryEnqueue(y * w + (w - 1)) }

    var head = 0
    while head < queue.count {
        let cur = queue[head]; head += 1
        let x = cur % w, y = cur / w
        if x > 0 { tryEnqueue(cur - 1) }
        if x + 1 < w { tryEnqueue(cur + 1) }
        if y > 0 { tryEnqueue(cur - w) }
        if y + 1 < h { tryEnqueue(cur + w) }
    }

    // Clear visited background to transparent, and soften 1px dark anti-alias rim on white stroke
    for idx in 0..<total {
        let o = idx * 4
        if visited[idx] == 1 {
            buf[o] = 0; buf[o+1] = 0; buf[o+2] = 0; buf[o+3] = 0
        } else {
            let x = idx % w, y = idx / w
            let nearBg = (x > 0 && visited[idx - 1] == 1) || (x + 1 < w && visited[idx + 1] == 1) ||
                         (y > 0 && visited[idx - w] == 1) || (y + 1 < h && visited[idx + w] == 1)
            if nearBg {
                let lum = max(Int(buf[o]), max(Int(buf[o+1]), Int(buf[o+2])))
                if lum < 210 {
                    let a = UInt8(min(255, lum * 255 / 200))
                    buf[o] = a; buf[o+1] = a; buf[o+2] = a; buf[o+3] = a
                }
            }
        }
    }

    guard let outImg = sc.makeImage() else { return nil }
    let subCG = CGRect(x: 0, y: CGFloat(OUTH - detBandBot - subH), width: CGFloat(OUTW), height: CGFloat(subH))
    return (outImg, subCG)
}

func drawZoomedVideo(_ c: CGContext, srcImg: CGImage, scale: CGFloat, copyVerticalSubs: Bool) {
    c.interpolationQuality = .high
    if let bg = navyBgImg {
        c.draw(bg, in: CGRect(x: 0, y: 0, width: OUTW, height: OUTH))
    } else {
        c.setFillColor(CGColor(colorSpace: dev, components: [0, 0, 0, 1])!)
        c.fill(CGRect(x: 0, y: 0, width: OUTW, height: OUTH))
    }
    if mode == "v" {
        let bandCrop = srcImg.cropping(to: vBandTop)!
        c.saveGState()
        c.clip(to: vBandCG)
        let dw = vBandCG.width * scale
        let dh = vBandCG.height * scale
        // Anchor horizontally centered, vertically downward (0.62) to protect head top
        let dx = vBandCG.minX + (vBandCG.width - dw) * 0.5
        let dy = vBandCG.minY + (vBandCG.height - dh) * 0.62
        c.draw(bandCrop, in: CGRect(x: dx, y: dy, width: dw, height: dh))
        c.restoreGState()
        if navyTheme { drawNavyHairlines(c) }
        if copyVerticalSubs {
            if navyTheme {
                if let (subImg, subCG) = extractTransparentSubStrip(from: srcImg) {
                    c.draw(subImg, in: subCG)
                }
            } else {
                // Copy original bottom subtitle strip strictly BELOW detBandBot!
                let subH = min(260, OUTH - detBandBot)
                let subTop = CGRect(x: 0, y: CGFloat(detBandBot), width: CGFloat(OUTW), height: CGFloat(subH))
                if let subCrop = srcImg.cropping(to: subTop) {
                    let subCG = CGRect(x: 0, y: CGFloat(OUTH - detBandBot - subH), width: CGFloat(OUTW), height: CGFloat(subH))
                    c.draw(subCrop, in: subCG)
                }
            }
        }
    } else {
        // Horizontal 1920x1080: anchor near top (0.92 -> minimal crop at top, pushes head DOWN away from top headline!)
        let dw = CGFloat(OUTW) * scale
        let dh = CGFloat(OUTH) * scale
        let dx = (CGFloat(OUTW) - dw) * 0.5
        let dy = (CGFloat(OUTH) - dh) * 0.92
        c.draw(srcImg, in: CGRect(x: dx, y: dy, width: dw, height: dh))
    }
}

func drawRecOverlay(_ c: CGContext, localT: Double, alpha: CGFloat) {
    guard recMode && alpha > 0.001 else { return }
    c.saveGState()
    c.setAlpha(alpha)
    let box = (mode == "v") ? vBandCG : CGRect(x: 0, y: 0, width: CGFloat(OUTW), height: CGFloat(OUTH))
    let inset: CGFloat = (mode == "v") ? 28.0 : 42.0
    let arm: CGFloat = (mode == "v") ? 64.0 : 84.0
    let lw: CGFloat = (mode == "v") ? 6.0 : 7.0
    let l = box.minX + inset, r = box.maxX - inset, b = box.minY + inset, t = box.maxY - inset
    c.setStrokeColor(CGColor(colorSpace: dev, components: [1, 1, 1, 0.92])!)
    c.setLineWidth(lw)
    c.setLineCap(.square)
    // 4 L-shaped viewfinder corners
    // Top-left
    c.move(to: CGPoint(x: l, y: t - arm)); c.addLine(to: CGPoint(x: l, y: t)); c.addLine(to: CGPoint(x: l + arm, y: t))
    // Top-right
    c.move(to: CGPoint(x: r - arm, y: t)); c.addLine(to: CGPoint(x: r, y: t)); c.addLine(to: CGPoint(x: r, y: t - arm))
    // Bottom-left
    c.move(to: CGPoint(x: l, y: b + arm)); c.addLine(to: CGPoint(x: l, y: b)); c.addLine(to: CGPoint(x: l + arm, y: b))
    // Bottom-right
    c.move(to: CGPoint(x: r - arm, y: b)); c.addLine(to: CGPoint(x: r, y: b)); c.addLine(to: CGPoint(x: r, y: b + arm))
    c.strokePath()

    // Horizontal mode: add an inner blinking white focus frame around the center subject (per Tang's feedback)
    if mode == "h" {
        let pulse = 0.25 + 0.75 * (0.5 + 0.5 * cos(2.0 * .pi * localT * 1.25))
        let il: CGFloat = 310.0, ir: CGFloat = 1610.0
        let ib: CGFloat = 245.0, it: CGFloat = 900.0
        let armH: CGFloat = 165.0, armV: CGFloat = 135.0
        c.saveGState()
        c.setAlpha(alpha * CGFloat(pulse))
        c.setShadow(offset: CGSize(width: 0, height: 0), blur: 8, color: CGColor(colorSpace: dev, components: [0, 0, 0, 0.55])!)
        c.setStrokeColor(CGColor(colorSpace: dev, components: [1, 1, 1, 0.98])!)
        c.setLineWidth(9.0)
        c.setLineCap(.square)
        // Top-left
        c.move(to: CGPoint(x: il, y: it - armV)); c.addLine(to: CGPoint(x: il, y: it)); c.addLine(to: CGPoint(x: il + armH, y: it))
        // Top-right
        c.move(to: CGPoint(x: ir - armH, y: it)); c.addLine(to: CGPoint(x: ir, y: it)); c.addLine(to: CGPoint(x: ir, y: it - armV))
        // Bottom-left
        c.move(to: CGPoint(x: il, y: ib + armV)); c.addLine(to: CGPoint(x: il, y: ib)); c.addLine(to: CGPoint(x: il + armH, y: ib))
        // Bottom-right
        c.move(to: CGPoint(x: ir - armH, y: ib)); c.addLine(to: CGPoint(x: ir, y: ib)); c.addLine(to: CGPoint(x: ir, y: ib + armV))
        c.strokePath()
        c.restoreGState()
    }

    // REC dot (1Hz blink: 0.5s on, 0.5s off) + "REC" + "精彩回放"
    let dotOn = Int(floor(localT * 2.0)) % 2 == 0
    let recFont = NSFont(name: "HelveticaNeue-Bold", size: mode == "v" ? 36.0 : 38.0) ?? NSFont.boldSystemFont(ofSize: 36)
    let cnFont = NSFont(name: "SourceHanSansCN-Medium", size: mode == "v" ? 36.0 : 38.0) ?? NSFont.systemFont(ofSize: 36, weight: .medium)
    let wColor = NSColor(cgColor: CGColor(colorSpace: dev, components: [1, 1, 1, 0.96])!)!
    let recCT = CTLineCreateWithAttributedString(NSAttributedString(string: "REC", attributes: [.font: recFont, .foregroundColor: wColor]))
    let cnCT = CTLineCreateWithAttributedString(NSAttributedString(string: "精彩回放", attributes: [.font: cnFont, .foregroundColor: wColor]))
    let recInk = CTLineGetBoundsWithOptions(recCT, .useGlyphPathBounds)
    let cnInk = CTLineGetBoundsWithOptions(cnCT, .useGlyphPathBounds)

    if mode == "v" {
        // Put REC bar cleanly inside top-left of video band (when keepOrigTitle) or above band
        let dotD: CGFloat = 26.0
        if keepOrigTitle {
            let pillH: CGFloat = 50.0
            let pillY = t - 16.0 - pillH
            let leftPillW = 16.0 + dotD + 12.0 + recInk.width + 20.0
            let leftPillX = l + 18.0
            drawRoundedRect(c, rect: CGRect(x: leftPillX, y: pillY, width: leftPillW, height: pillH), radius: pillH / 2.0)
            c.setFillColor(CGColor(colorSpace: dev, components: [0, 0, 0, 0.56])!)
            c.fillPath()
            if dotOn {
                c.setFillColor(CGColor(colorSpace: dev, components: [242.0/255, 68.0/255, 56.0/255, 1])!)
                c.fillEllipse(in: CGRect(x: leftPillX + 16.0, y: pillY + (pillH - dotD) / 2.0, width: dotD, height: dotD))
            }
            c.textPosition = CGPoint(x: leftPillX + 16.0 + dotD + 12.0 - recInk.origin.x,
                                     y: pillY + (pillH - recInk.height) / 2.0 - recInk.origin.y)
            CTLineDraw(recCT, c)
        } else {
            let barY = box.maxY + 42.0
            let leftX: CGFloat = 56.0
            if dotOn {
                c.setFillColor(CGColor(colorSpace: dev, components: [242.0/255, 68.0/255, 56.0/255, 1])!)
                c.fillEllipse(in: CGRect(x: leftX, y: barY + (recInk.height - dotD) / 2.0, width: dotD, height: dotD))
            }
            c.textPosition = CGPoint(x: leftX + dotD + 16.0 - recInk.origin.x, y: barY - recInk.origin.y)
            CTLineDraw(recCT, c)
            if !recNoReplayLabel {
                c.textPosition = CGPoint(x: CGFloat(OUTW) - 56.0 - cnInk.width - cnInk.origin.x, y: barY - cnInk.origin.y)
                CTLineDraw(cnCT, c)
            }
        }
    } else {
        // Horizontal: inside top-left of viewfinder with subtle dark pill for legibility
        let pillH: CGFloat = 56.0
        let pillY = t - 18.0 - pillH
        let dotD: CGFloat = 26.0
        let leftPillW = 18.0 + dotD + 14.0 + recInk.width + 22.0
        let leftPillX = l + 22.0
        drawRoundedRect(c, rect: CGRect(x: leftPillX, y: pillY, width: leftPillW, height: pillH), radius: pillH / 2.0)
        c.setFillColor(CGColor(colorSpace: dev, components: [0, 0, 0, 0.52])!)
        c.fillPath()
        if dotOn {
            c.setFillColor(CGColor(colorSpace: dev, components: [242.0/255, 68.0/255, 56.0/255, 1])!)
            c.fillEllipse(in: CGRect(x: leftPillX + 18.0, y: pillY + (pillH - dotD) / 2.0, width: dotD, height: dotD))
        }
        c.textPosition = CGPoint(x: leftPillX + 18.0 + dotD + 14.0 - recInk.origin.x,
                                 y: pillY + (pillH - recInk.height) / 2.0 - recInk.origin.y)
        CTLineDraw(recCT, c)

        if !recNoReplayLabel {
            let rightPillW = cnInk.width + 40.0
            let rightPillX = r - 22.0 - rightPillW
            drawRoundedRect(c, rect: CGRect(x: rightPillX, y: pillY, width: rightPillW, height: pillH), radius: pillH / 2.0)
            c.setFillColor(CGColor(colorSpace: dev, components: [0, 0, 0, 0.52])!)
            c.fillPath()
            c.textPosition = CGPoint(x: rightPillX + 20.0 - cnInk.origin.x,
                                     y: pillY + (pillH - cnInk.height) / 2.0 - cnInk.origin.y)
            CTLineDraw(cnCT, c)
        }
    }
    c.restoreGState()
}

func drawOverlays(_ c: CGContext, localT: Double, hookDur: Double, headlineAlpha: CGFloat) {
    drawRecOverlay(c, localT: localT, alpha: headlineAlpha)
    let qDur = min(2.8, max(1.8, hookDur - 0.1))
    var effHeadAlpha = headlineAlpha
    if cardThenHeadline && qCard != nil && mode == "v" {
        if localT < qDur - 0.05 {
            effHeadAlpha = 0.0
        } else if localT < qDur + 0.25 {
            effHeadAlpha = headlineAlpha * CGFloat(smoothstep((localT - (qDur - 0.05)) / 0.30))
        }
    }
    if effHeadAlpha > 0.001 {
        c.saveGState()
        c.setAlpha(effHeadAlpha)
        if mode == "v" {
            for h in vHeadlines { c.draw(h.img, in: h.rect) }
        } else if let hh = hHeadline {
            c.draw(hh.img, in: hh.rect)
        }
        c.restoreGState()
    }
    if let badge = idBadge, !recMode {
        let badgeStart = (idAfterCard && qCard != nil) ? (qDur + 0.05) : 0.0
        let badgeEnd = min(badgeStart + 4.0, hookDur)
        if localT >= badgeStart && localT < badgeEnd {
            var a: Double = 1.0
            if localT < badgeStart + 0.2 { a = smoothstep((localT - badgeStart) / 0.2) }
            else if localT > badgeEnd - 0.3 { a = smoothstep((badgeEnd - localT) / 0.3) }
            if a > 0.001 {
                c.saveGState(); c.setAlpha(CGFloat(a))
                c.draw(badge.img, in: badge.rect)
                c.restoreGState()
            }
        }
    }
    if let qc = qCard {
        if localT >= 0 && localT < qDur {
            var a: Double = 1.0
            if localT < 0.18 { a = smoothstep(localT / 0.18) }
            else if localT > qDur - 0.22 { a = smoothstep((qDur - localT) / 0.22) }
            if a > 0.001 {
                c.saveGState(); c.setAlpha(CGFloat(a))
                c.draw(qc.img, in: qc.rect)
                c.restoreGState()
            }
        }
    }
}

// ---------- Setup AVAssetWriter ----------
try? FileManager.default.removeItem(atPath: outPath)
let writer = try! AVAssetWriter(outputURL: URL(fileURLWithPath: outPath), fileType: .mp4)
writer.shouldOptimizeForNetworkUse = true

let bitrate = (mode == "v") ? 8000000 : 9500000
let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264,
    AVVideoWidthKey: OUTW, AVVideoHeightKey: OUTH,
    AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: bitrate,
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        AVVideoMaxKeyFrameIntervalKey: Int(fps * 2),
        AVVideoAllowFrameReorderingKey: true,
    ],
])
vIn.expectsMediaDataInRealTime = false
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
    kCVPixelBufferWidthKey as String: OUTW,
    kCVPixelBufferHeightKey as String: OUTH,
])
writer.add(vIn)

let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
    AVFormatIDKey: kAudioFormatMPEG4AAC,
    AVNumberOfChannelsKey: 2,
    AVSampleRateKey: 44100,
    AVEncoderBitRateKey: 192000,
])
aIn.expectsMediaDataInRealTime = false
writer.add(aIn)

// Body video reader (streaming, low memory!)
let bodyReader = try! AVAssetReader(asset: srcAsset)
bodyReader.timeRange = CMTimeRange(start: CMTime(seconds: bodyStart, preferredTimescale: 600),
                                   duration: CMTime(seconds: max(0.01, srcDur - bodyStart), preferredTimescale: 600))
let bodyOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
])
bodyOut.alwaysCopiesSampleData = false
bodyReader.add(bodyOut)

writer.startWriting()
writer.startSession(atSourceTime: .zero)
bodyReader.startReading()

func newBuffer() -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
    return pb!
}
func makeCtx(_ pb: CVPixelBuffer) -> CGContext {
    CVPixelBufferLockBaseAddress(pb, [])
    return CGContext(data: CVPixelBufferGetBaseAddress(pb), width: OUTW, height: OUTH,
                     bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                     space: dev,
                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                 CGBitmapInfo.byteOrder32Little.rawValue)!
}

if let pd = previewDir {
    try? FileManager.default.createDirectory(atPath: pd, withIntermediateDirectories: true)
}
if let qd = qcDir {
    try? FileManager.default.createDirectory(atPath: qd, withIntermediateDirectories: true)
}

let frameDur = 1.0 / fps
let transFramesCount = max(1, Int((transDur * fps).rounded()))
let group = DispatchGroup()

// --- Video Writing Thread ---
group.enter()
let vq = DispatchQueue(label: "v")
var stage = 0 // 0=cover, 1=hook, 2=trans, 3=body
var idx = 0
var outFrame = 0
var savedHook1 = false, savedTransMid = false, savedBody1 = false

vIn.requestMediaDataWhenReady(on: vq) {
    while vIn.isReadyForMoreMediaData {
        if stage == 0 {
            if idx < coverImgs.count {
                let pb = newBuffer()
                let c = makeCtx(pb)
                c.draw(coverImgs[idx].1, in: CGRect(x: 0, y: 0, width: OUTW, height: OUTH))
                if idx == 0, let pd = previewDir { savePNG(c.makeImage()!, to: "\(pd)/01_cover.png") }
                if let qd = qcDir, outFrame < 16 {
                    savePNG(c.makeImage()!, to: "\(qd)/start_\(String(format: "%02d", outFrame))_\(String(format: "%.3f", Double(outFrame)*frameDur))s.png")
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                adaptor.append(pb, withPresentationTime: CMTime(seconds: Double(outFrame) * frameDur, preferredTimescale: 90000))
                outFrame += 1; idx += 1
            } else {
                stage = bodyOnlyMode ? 3 : 1; idx = 0
            }
        } else if stage == 1 {
            if idx < hookImgs.count {
                let localT = Double(idx) * frameDur
                let activeSub = subOverrides.first(where: { localT >= $0.start && localT < $0.end })
                let pb = newBuffer()
                let c = makeCtx(pb)
                if let ov = activeSub, mode == "h", idx < cleanHookImgs.count,
                   let cleanBand = cleanHookImgs[idx].1.cropping(to: cleanBandRect) {
                    drawZoomedVideo(c, srcImg: cleanBand, scale: zoomScale, copyVerticalSubs: false)
                    c.draw(ov.img, in: ov.rect)
                } else {
                    drawZoomedVideo(c, srcImg: hookImgs[idx].1, scale: zoomScale, copyVerticalSubs: (activeSub == nil))
                    if let ov = activeSub { c.draw(ov.img, in: ov.rect) }
                }
                if keepOrigTitle && !navyTheme && mode == "v" {
                    if let titleCrop = firstBodyImg.cropping(to: CGRect(x: 0, y: 0, width: OUTW, height: detBandTop)) {
                        c.draw(titleCrop, in: CGRect(x: 0, y: CGFloat(OUTH - detBandTop), width: CGFloat(OUTW), height: CGFloat(detBandTop)))
                    }
                }
                drawOverlays(c, localT: localT, hookDur: effHookDur, headlineAlpha: (keepOrigTitle || navyTheme) ? 0.0 : 1.0)
                if keepOrigTitle || navyTheme { drawRecOverlay(c, localT: localT, alpha: 1.0) }
                if let qd = qcDir {
                    if outFrame < 16 {
                        savePNG(c.makeImage()!, to: "\(qd)/start_\(String(format: "%02d", outFrame))_\(String(format: "%.3f", Double(outFrame)*frameDur))s.png")
                    }
                    if idx >= hookImgs.count - 15 {
                        savePNG(c.makeImage()!, to: "\(qd)/pretrans_\(String(format: "%02d", idx - (hookImgs.count - 15)))_\(String(format: "%.3f", Double(outFrame)*frameDur))s.png")
                    }
                }
                if !savedHook1 && localT >= min(0.8, effHookDur * 0.3), let pd = previewDir {
                    savePNG(c.makeImage()!, to: "\(pd)/02_hook_1s.png")
                    savedHook1 = true
                }
                if cardThenHeadline && idx == Int(fps * 3.5), let pd = previewDir {
                    savePNG(c.makeImage()!, to: "\(pd)/02b_hook_after_card.png")
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                adaptor.append(pb, withPresentationTime: CMTime(seconds: Double(outFrame) * frameDur, preferredTimescale: 90000))
                outFrame += 1; idx += 1
            } else {
                stage = 2; idx = 0
            }
        } else if stage == 2 {
            if idx < transFramesCount {
                let p = Double(idx) / Double(max(transFramesCount - 1, 1))
                let pb = newBuffer()
                let c = makeCtx(pb)
                let transHookImg = (mode == "h" && cleanLastHookBand != nil) ? cleanLastHookBand! : hookImgs.last!.1
                let transBodyImg = (mode == "h" && cleanFirstBodyBand != nil) ? cleanFirstBodyBand! : firstBodyImg
                if transitionType == "black" {
                    // 0.35-0.45s crisp fade-to-black + hold + fade-in to body (Mike's feedback)
                    let blackAlpha: CGFloat
                    if p < 0.38 {
                        drawZoomedVideo(c, srcImg: transHookImg, scale: zoomScale, copyVerticalSubs: false)
                        if keepOrigTitle && !navyTheme && mode == "v" {
                            if let titleCrop = firstBodyImg.cropping(to: CGRect(x: 0, y: 0, width: OUTW, height: detBandTop)) {
                                c.draw(titleCrop, in: CGRect(x: 0, y: CGFloat(OUTH - detBandTop), width: CGFloat(OUTW), height: CGFloat(detBandTop)))
                            }
                        }
                        drawRecOverlay(c, localT: effHookDur, alpha: CGFloat(1.0 - p / 0.38))
                        blackAlpha = CGFloat(smoothstep(p / 0.38))
                    } else if p < 0.62 {
                        if let bg = navyBgImg {
                            c.draw(bg, in: CGRect(x: 0, y: 0, width: OUTW, height: OUTH))
                            drawNavyHairlines(c)
                        } else {
                            c.setFillColor(CGColor(colorSpace: dev, components: [0, 0, 0, 1])!)
                            c.fill(CGRect(x: 0, y: 0, width: OUTW, height: OUTH))
                            if keepOrigTitle && mode == "v" {
                                if let titleCrop = firstBodyImg.cropping(to: CGRect(x: 0, y: 0, width: OUTW, height: detBandTop)) {
                                    c.draw(titleCrop, in: CGRect(x: 0, y: CGFloat(OUTH - detBandTop), width: CGFloat(OUTW), height: CGFloat(detBandTop)))
                                }
                            }
                        }
                        blackAlpha = 1.0
                    } else {
                        if mode == "v" {
                            drawZoomedVideo(c, srcImg: firstBodyImg, scale: 1.0, copyVerticalSubs: false)
                            if !navyTheme {
                                if let titleCrop = firstBodyImg.cropping(to: CGRect(x: 0, y: 0, width: OUTW, height: detBandTop)) {
                                    c.draw(titleCrop, in: CGRect(x: 0, y: CGFloat(OUTH - detBandTop), width: CGFloat(OUTW), height: CGFloat(detBandTop)))
                                }
                            }
                        } else {
                            c.draw(transBodyImg, in: CGRect(x: 0, y: 0, width: OUTW, height: OUTH))
                        }
                        blackAlpha = CGFloat(smoothstep((1.0 - p) / 0.38))
                    }
                    c.setFillColor(CGColor(colorSpace: dev, components: [0, 0, 0, blackAlpha])!)
                    c.fill(mode == "v" ? vBandCG : CGRect(x: 0, y: 0, width: OUTW, height: OUTH))
                    if navyTheme && mode == "v" { drawNavyHairlines(c) }
                } else if transitionType == "flash" {
                    let whiteAlpha: CGFloat
                    if p < 0.45 {
                        drawZoomedVideo(c, srcImg: transHookImg, scale: zoomScale, copyVerticalSubs: false)
                        drawOverlays(c, localT: effHookDur, hookDur: effHookDur, headlineAlpha: CGFloat(1.0 - p / 0.45))
                        whiteAlpha = CGFloat(smoothstep(p / 0.45) * 0.88)
                    } else {
                        if mode == "v" {
                            drawZoomedVideo(c, srcImg: firstBodyImg, scale: 1.0, copyVerticalSubs: false)
                            if let titleCrop = firstBodyImg.cropping(to: CGRect(x: 0, y: 0, width: OUTW, height: detBandTop)) {
                                c.draw(titleCrop, in: CGRect(x: 0, y: CGFloat(OUTH - detBandTop), width: CGFloat(OUTW), height: CGFloat(detBandTop)))
                            }
                        } else {
                            c.draw(transBodyImg, in: CGRect(x: 0, y: 0, width: OUTW, height: OUTH))
                        }
                        whiteAlpha = CGFloat(smoothstep((1.0 - p) / 0.55) * 0.88)
                    }
                    c.setFillColor(CGColor(colorSpace: dev, components: [1, 1, 1, whiteAlpha])!)
                    c.fill(mode == "v" ? vBandCG : CGRect(x: 0, y: 0, width: OUTW, height: OUTH))
                } else {
                    let ep = easeOutCubic(p)
                    let curScale = 1.0 + (zoomScale - 1.0) * CGFloat(1.0 - ep)
                    if p < 0.5 {
                        drawZoomedVideo(c, srcImg: transHookImg, scale: curScale, copyVerticalSubs: false)
                        drawOverlays(c, localT: effHookDur, hookDur: effHookDur, headlineAlpha: CGFloat(1.0 - p * 2.0))
                    } else {
                        drawZoomedVideo(c, srcImg: transBodyImg, scale: curScale, copyVerticalSubs: false)
                        if mode == "v" {
                            if let titleCrop = firstBodyImg.cropping(to: CGRect(x: 0, y: 0, width: OUTW, height: detBandTop)) {
                                c.saveGState(); c.setAlpha(CGFloat((p - 0.5) * 2.0))
                                c.draw(titleCrop, in: CGRect(x: 0, y: CGFloat(OUTH - detBandTop), width: CGFloat(OUTW), height: CGFloat(detBandTop)))
                                c.restoreGState()
                            }
                        }
                    }
                }
                if let qd = qcDir {
                    savePNG(c.makeImage()!, to: "\(qd)/trans_\(String(format: "%02d", idx)).png")
                }
                if !savedTransMid && idx == transFramesCount / 2, let pd = previewDir {
                    savePNG(c.makeImage()!, to: "\(pd)/03_trans_mid.png")
                    savedTransMid = true
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                adaptor.append(pb, withPresentationTime: CMTime(seconds: Double(outFrame) * frameDur, preferredTimescale: 90000))
                outFrame += 1; idx += 1
            } else {
                stage = 3; idx = 0
            }
        } else {
            guard let sb = bodyOut.copyNextSampleBuffer(), let srcPB = CMSampleBufferGetImageBuffer(sb) else {
                vIn.markAsFinished(); group.leave(); return
            }
            let srcImg = makeCGImage(from: srcPB)
            let pb = newBuffer()
            let c = makeCtx(pb)
            if navyTheme && mode == "v" {
                drawZoomedVideo(c, srcImg: srcImg, scale: 1.0, copyVerticalSubs: true)
            } else {
                c.draw(srcImg, in: CGRect(x: 0, y: 0, width: OUTW, height: OUTH))
            }
            if recMode, let badge = idBadge {
                let bodyT = Double(idx) * frameDur
                if bodyT < 4.0 {
                    var a = 1.0
                    if bodyT < 0.2 { a = smoothstep(bodyT / 0.2) }
                    else if bodyT > 3.7 { a = smoothstep((4.0 - bodyT) / 0.3) }
                    if a > 0.001 {
                        c.saveGState(); c.setAlpha(CGFloat(a))
                        c.draw(badge.img, in: badge.rect)
                        c.restoreGState()
                    }
                }
            }
            if let credit = lrCredit {
                let bodyT = Double(idx) * frameDur
                if bodyT >= 0.3 && bodyT < 5.3 {
                    var a = 1.0
                    if bodyT < 0.6 { a = smoothstep((bodyT - 0.3) / 0.3) }
                    else if bodyT > 4.9 { a = smoothstep((5.3 - bodyT) / 0.4) }
                    if a > 0.001 {
                        c.saveGState()
                        if mode == "v" { c.clip(to: vBandCG) }
                        c.setAlpha(CGFloat(a))
                        c.draw(credit.img, in: credit.rect)
                        c.restoreGState()
                    }
                }
            }
            if let qd = qcDir {
                if outFrame < 16 {
                    savePNG(c.makeImage()!, to: "\(qd)/start_\(String(format: "%02d", outFrame))_\(String(format: "%.3f", Double(outFrame)*frameDur))s.png")
                }
                if !bodyOnlyMode && idx < 15 {
                    savePNG(c.makeImage()!, to: "\(qd)/posttrans_\(String(format: "%02d", idx))_\(String(format: "%.3f", Double(outFrame)*frameDur))s.png")
                }
            }
            if !savedBody1 && idx == Int(fps * 1.5), let pd = previewDir {
                savePNG(c.makeImage()!, to: "\(pd)/04_body_1.5s.png")
                savedBody1 = true
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(seconds: Double(outFrame) * frameDur, preferredTimescale: 90000))
            outFrame += 1; idx += 1
            CMSampleBufferInvalidate(sb)
        }
    }
}

// --- Audio Writing Thread ---
group.enter()
let aq = DispatchQueue(label: "a")
var asbd = AudioStreamBasicDescription(
    mSampleRate: sr,
    mFormatID: kAudioFormatLinearPCM,
    mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
    mBytesPerPacket: 8,
    mFramesPerPacket: 1,
    mBytesPerFrame: 8,
    mChannelsPerFrame: 2,
    mBitsPerChannel: 32,
    mReserved: 0
)
var formatDesc: CMAudioFormatDescription?
CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &formatDesc)

let totalAudioFrames = fullPCM.count / 2
var audioCursor = 0
let chunkFrames = 4096

aIn.requestMediaDataWhenReady(on: aq) {
    while aIn.isReadyForMoreMediaData {
        if audioCursor >= totalAudioFrames {
            aIn.markAsFinished(); group.leave(); return
        }
        let n = min(chunkFrames, totalAudioFrames - audioCursor)
        let byteCount = n * 8
        var blockBuf: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: byteCount, flags: 0, blockBufferOut: &blockBuf)
        fullPCM.withUnsafeBytes { raw in
            let srcPtr = raw.baseAddress!.advanced(by: audioCursor * 8)
            CMBlockBufferReplaceDataBytes(with: srcPtr, blockBuffer: blockBuf!, offsetIntoDestination: 0, dataLength: byteCount)
        }
        var sampleBuf: CMSampleBuffer?
        let pts = CMTime(value: CMTimeValue(audioCursor), timescale: CMTimeScale(sr))
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: blockBuf!, formatDescription: formatDesc!,
            sampleCount: n, presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sampleBuf)
        if let sb = sampleBuf { aIn.append(sb) }
        audioCursor += n
    }
}

group.wait()
let sem = DispatchSemaphore(value: 0)
writer.finishWriting { sem.signal() }
sem.wait()
if writer.status != .completed {
    FileHandle.standardError.write("FAILED: \(String(describing: writer.error))\n".data(using: .utf8)!)
    exit(1)
}
let totalSec = Double(outFrame) * frameDur
print("OK \(outPath)  frames=\(outFrame)  dur=\(String(format: "%.2f", totalSec))s")
