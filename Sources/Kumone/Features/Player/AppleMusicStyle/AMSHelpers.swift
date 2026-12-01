#if os(iOS)
//
//  AMSHelpers.swift
//  AppleMusicStylePlayer
//
//  原项目 Helpers/ 与 UI/Extensions/ 里被视图依赖的工具方法。
//  统一加 ams 前缀，避免和 kumone 已有的 package 级扩展（如 clamped）重名。
//

import SwiftUI
import UIKit

// MARK: - ClosedRange

extension ClosedRange where Bound: AdditiveArithmetic {
    var amsDistance: Bound { upperBound - lowerBound }
}

// MARK: - Comparable

extension Comparable {
    func amsClamped(to limits: ClosedRange<Self>) -> Self {
        min(max(self, limits.lowerBound), limits.upperBound)
    }
}

// MARK: - Time

/// 延时执行（原项目 Helpers/Time.swift 的 `delay`）。
func amsDelay(_ seconds: Double, closure: @escaping @Sendable () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: closure)
}

extension BinaryFloatingPoint {
    /// 秒数格式化成 0:00（原项目 TimingIndicator 文件末尾的扩展）。
    func asTimeString(style: DateComponentsFormatter.UnitsStyle) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.minute, .second]
        formatter.unitsStyle = style
        formatter.zeroFormattingBehavior = .pad
        return formatter.string(from: TimeInterval(self)) ?? ""
    }
}

// MARK: - UIImage

extension UIImage {
    func amsConvertToRGBColorspace() -> UIImage? {
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: UInt32(bitmapInfo.rawValue)
        )
        guard let context, let cgImage else { return nil }
        context.draw(cgImage, in: CGRect(origin: .zero, size: size))
        guard let converted = context.makeImage() else { return nil }
        return UIImage(cgImage: converted)
    }

    var amsResolution: CGSize {
        CGSize(width: size.width * scale, height: size.height * scale)
    }

    func amsResize(to targetSize: CGSize) -> UIImage {
        guard targetSize != amsResolution else { return self }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}

// MARK: - CGBitmapInfo

extension CGBitmapInfo {
    enum AMSComponentLayout {
        case bgra
        case abgr
        case argb
        case rgba
        case bgr
        case rgb

        var count: Int {
            switch self {
            case .bgr, .rgb: return 3
            default: return 4
            }
        }
    }

    var amsComponentLayout: AMSComponentLayout? {
        guard let alphaInfo = CGImageAlphaInfo(rawValue: rawValue & Self.alphaInfoMask.rawValue) else {
            return nil
        }
        let isLittleEndian = contains(.byteOrder32Little)

        if alphaInfo == .none {
            return isLittleEndian ? .bgr : .rgb
        }
        let alphaIsFirst = alphaInfo == .premultipliedFirst || alphaInfo == .first || alphaInfo == .noneSkipFirst

        if isLittleEndian {
            return alphaIsFirst ? .bgra : .abgr
        } else {
            return alphaIsFirst ? .argb : .rgba
        }
    }

    var amsChromaIsPremultipliedByAlpha: Bool {
        let alphaInfo = CGImageAlphaInfo(rawValue: rawValue & Self.alphaInfoMask.rawValue)
        return alphaInfo == .premultipliedFirst || alphaInfo == .premultipliedLast
    }
}
#endif
