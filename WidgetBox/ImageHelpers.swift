import UIKit
import UniformTypeIdentifiers

enum ImageHelpers {
    static func resizedPNGData(_ image: UIImage, maxSide: CGFloat = 240) -> Data? {
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        // Never flatten onto a background: transparent PNG icons must
        // keep their alpha exactly as the user picked them.
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.pngData()
    }

    /// Whether any pixel actually uses the alpha channel. An image
    /// can carry an alpha channel yet be fully opaque (most PNG
    /// photos); only real transparency must be preserved.
    static func hasTransparency(_ image: UIImage) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }
        // Sample a small rendering and look for a non-opaque pixel.
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels, width: side, height: side,
            bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return true }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        var index = 3
        while index < pixels.count {
            if pixels[index] < 250 { return true }
            index += 4
        }
        return false
    }

    /// Photo (center / background) data at a widget-appropriate
    /// size. Opaque photos become JPEG (a 900px PNG photo can be
    /// megabytes; multiplied across sets in one JSON file it blows
    /// the widget extension's memory budget when decoded, leaving
    /// the redacted placeholder). Images with real transparency
    /// stay PNG: JPEG has no alpha, so flattening a transparent
    /// center image onto an opaque canvas turns its clear areas
    /// black on the home screen.
    static func photoData(_ image: UIImage, maxSide: CGFloat = 640) -> Data? {
        if hasTransparency(image) {
            return resizedPNGData(image, maxSide: maxSide)
        }
        return photoJPEGData(image, maxSide: maxSide)
    }

    static func photoJPEGData(_ image: UIImage, maxSide: CGFloat = 640) -> Data? {
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale,
                          height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.82)
    }

    /// Re-encode already-stored image data if it is oversized.
    /// Icons keep PNG (transparent alpha); photos go through
    /// photoData, so a stored transparent center image slims to a
    /// smaller PNG instead of being flattened to black JPEG.
    static func slimmedIconData(_ data: Data) -> Data {
        guard data.count > 60_000, let image = UIImage(data: data),
              let slim = resizedPNGData(image, maxSide: 192),
              slim.count < data.count else { return data }
        return slim
    }

    static func slimmedPhotoData(_ data: Data) -> Data {
        guard data.count > 150_000, let image = UIImage(data: data),
              let slim = photoData(image),
              slim.count < data.count else { return data }
        return slim
    }

    static func placeholderImage(name: String, bundleID: String) -> UIImage {
        let size = CGSize(width: 256, height: 256)
        let renderer = UIGraphicsImageRenderer(size: size)
        var hash = 0
        for scalar in bundleID.unicodeScalars { hash = (hash &* 31 &+ Int(scalar.value)) & 0xFFFFFF }
        let hue = CGFloat(hash % 360) / 360
        let color = UIColor(hue: hue, saturation: 0.45, brightness: 0.78, alpha: 1)
        let letterSource = name == bundleID
            ? (bundleID.split(separator: ".").last.map(String.init) ?? name)
            : name
        let letter = String(letterSource.prefix(1)).uppercased()
        return renderer.image { ctx in
            color.setFill()
            let rect = CGRect(origin: .zero, size: size)
            UIBezierPath(roundedRect: rect, cornerRadius: 58).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 120, weight: .semibold),
                .foregroundColor: UIColor.white
            ]
            let textSize = (letter as NSString).size(withAttributes: attrs)
            (letter as NSString).draw(
                at: CGPoint(x: (size.width - textSize.width) / 2,
                            y: (size.height - textSize.height) / 2),
                withAttributes: attrs)
            _ = ctx
        }
    }
}


/// Presents the system document picker directly through UIKit from
/// the topmost view controller.
///
/// SwiftUI's fileImporter chained after a confirmationDialog inside a
/// sheet is unreliable: the dialog dismisses, the importer presents
/// (or half-presents), and tapping a file does nothing / the result
/// callback is lost with the sheet. Presenting through UIKit avoids
/// SwiftUI presentation-state conflicts entirely, from any entry.
enum ImageFilePicker {
    private final class Delegate: NSObject, UIDocumentPickerDelegate {
        var completion: (UIImage?) -> Void
        init(completion: @escaping (UIImage?) -> Void) {
            self.completion = completion
        }
        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { completion(nil); return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                completion(image)
            } else {
                completion(nil)
            }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            completion(nil)
        }
    }

    private static var retainedDelegate: Delegate?

    static func present(completion: @escaping (UIImage?) -> Void) {
        guard let presenter = topViewController() else {
            completion(nil)
            return
        }
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.image, .png, .jpeg, .heic, .heif,
                                     .gif, .tiff, .bmp, .webP, .data],
            asCopy: true)
        let delegate = Delegate { image in
            retainedDelegate = nil
            completion(image)
        }
        retainedDelegate = delegate
        picker.delegate = delegate
        picker.allowsMultipleSelection = false
        presenter.present(picker, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
            ?? scenes.flatMap { $0.windows }.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
