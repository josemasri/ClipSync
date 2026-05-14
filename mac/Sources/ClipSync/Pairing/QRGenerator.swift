import Foundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

enum QRGenerator {
    static func image(from url: URL, size: CGFloat = 240) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let outImage = filter.outputImage else { return nil }
        let extent = outImage.extent
        let scale = size / max(extent.width, 1)
        let scaled = outImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}
