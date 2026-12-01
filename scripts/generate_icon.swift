#!/usr/bin/env swift
import AppKit
import CoreGraphics

// 生成 1024x1024 macOS 风格的 Keypulse 默认图标
let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Assets/AppIcon.png"

let size: CGFloat = 1024
let width = Int(size)
let height = Int(size)

guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else {
    fputs("无法创建图形上下文\n", stderr)
    exit(1)
}

context.setAllowsAntialiasing(true)
context.setShouldAntialias(true)

// 1. macOS 标准留白与圆角矩形（约 824x824 居中，圆角 ~185）
let inset: CGFloat = 100
let iconRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let cornerRadius: CGFloat = 186
let bgPath = CGPath(roundedRect: iconRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

// 外阴影
context.saveGState()
context.setShadow(
    offset: CGSize(width: 0, height: -18),
    blur: 36,
    color: CGColor(red: 0.04, green: 0.08, blue: 0.22, alpha: 0.35)
)
context.addPath(bgPath)
context.setFillColor(CGColor(red: 0.12, green: 0.24, blue: 0.62, alpha: 1.0))
context.fillPath()
context.restoreGState()

// 背景渐变（顶部亮蓝 -> 底部深靛蓝）
context.saveGState()
context.addPath(bgPath)
context.clip()

let gradientColors = [
    CGColor(red: 0.17, green: 0.52, blue: 0.98, alpha: 1.0),
    CGColor(red: 0.14, green: 0.27, blue: 0.78, alpha: 1.0),
    CGColor(red: 0.10, green: 0.14, blue: 0.48, alpha: 1.0)
] as CFArray
let locations: [CGFloat] = [0.0, 0.55, 1.0]

if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: locations) {
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: size / 2, y: size - inset),
        end: CGPoint(x: size / 2, y: inset),
        options: []
    )
}

// 顶部柔和光泽
let glowCenter = CGPoint(x: size * 0.5, y: size * 0.82)
let glowColors = [
    CGColor(red: 1, green: 1, blue: 1, alpha: 0.26),
    CGColor(red: 1, green: 1, blue: 1, alpha: 0.0)
] as CFArray
if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
    context.drawRadialGradient(
        glow,
        startCenter: glowCenter,
        startRadius: 0,
        endCenter: glowCenter,
        endRadius: 420,
        options: [.drawsBeforeStartLocation]
    )
}
context.restoreGState()

// 内描边高光
context.saveGState()
context.addPath(bgPath)
context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.24))
context.setLineWidth(6)
context.strokePath()
context.restoreGState()

// 2. 中心 TOTP 倒计时圆环装饰
let center = CGPoint(x: size / 2, y: size / 2)
let ringRadius: CGFloat = 285

context.saveGState()
context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
context.setLineWidth(28)
context.addArc(center: center, radius: ringRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
context.strokePath()

// 进度弧（约 72%）
context.setStrokeColor(CGColor(red: 0.42, green: 0.92, blue: 0.98, alpha: 0.95))
context.setLineWidth(28)
context.setLineCap(.round)
let startAngle = CGFloat.pi / 2
let endAngle = startAngle - CGFloat.pi * 2 * 0.72
context.addArc(center: center, radius: ringRadius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
context.strokePath()
context.restoreGState()

// 3. 中心白色盾牌 + 钥匙孔
let shieldPath = CGMutablePath()
shieldPath.move(to: CGPoint(x: center.x, y: center.y + 195))
shieldPath.addCurve(
    to: CGPoint(x: center.x + 155, y: center.y + 125),
    control1: CGPoint(x: center.x + 65, y: center.y + 185),
    control2: CGPoint(x: center.x + 125, y: center.y + 155)
)
shieldPath.addLine(to: CGPoint(x: center.x + 155, y: center.y + 10))
shieldPath.addCurve(
    to: CGPoint(x: center.x, y: center.y - 190),
    control1: CGPoint(x: center.x + 155, y: center.y - 95),
    control2: CGPoint(x: center.x + 70, y: center.y - 165)
)
shieldPath.addCurve(
    to: CGPoint(x: center.x - 155, y: center.y + 10),
    control1: CGPoint(x: center.x - 70, y: center.y - 165),
    control2: CGPoint(x: center.x - 155, y: center.y - 95)
)
shieldPath.addLine(to: CGPoint(x: center.x - 155, y: center.y + 125))
shieldPath.addCurve(
    to: CGPoint(x: center.x, y: center.y + 195),
    control1: CGPoint(x: center.x - 125, y: center.y + 155),
    control2: CGPoint(x: center.x - 65, y: center.y + 185)
)
shieldPath.closeSubpath()

context.saveGState()
context.setShadow(
    offset: CGSize(width: 0, height: -12),
    blur: 24,
    color: CGColor(red: 0.03, green: 0.08, blue: 0.25, alpha: 0.35)
)
context.addPath(shieldPath)
context.setFillColor(CGColor(red: 0.98, green: 0.99, blue: 1.0, alpha: 0.98))
context.fillPath()
context.restoreGState()

// 盾牌内部钥匙孔（蓝紫色）
context.saveGState()
let keyholeColor = CGColor(red: 0.13, green: 0.28, blue: 0.76, alpha: 1.0)
context.setFillColor(keyholeColor)
let holeCircleRect = CGRect(x: center.x - 36, y: center.y + 8, width: 72, height: 72)
context.fillEllipse(in: holeCircleRect)

let slotPath = CGMutablePath()
slotPath.move(to: CGPoint(x: center.x - 16, y: center.y + 26))
slotPath.addLine(to: CGPoint(x: center.x + 16, y: center.y + 26))
slotPath.addLine(to: CGPoint(x: center.x + 26, y: center.y - 82))
slotPath.addQuadCurve(to: CGPoint(x: center.x, y: center.y - 96), control: CGPoint(x: center.x + 18, y: center.y - 96))
slotPath.addQuadCurve(to: CGPoint(x: center.x - 26, y: center.y - 82), control: CGPoint(x: center.x - 18, y: center.y - 96))
slotPath.closeSubpath()
context.addPath(slotPath)
context.fillPath()
context.restoreGState()

// 导出 PNG
guard let cgImage = context.makeImage() else {
    fputs("无法生成图像\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: outputPath)
try FileManager.default.createDirectory(
    at: outputURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
    fputs("无法编码 PNG\n", stderr)
    exit(1)
}
try pngData.write(to: outputURL)
print("✅ 已生成默认图标：\(outputURL.path)")
