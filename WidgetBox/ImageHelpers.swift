import UIKit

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
