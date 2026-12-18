import Foundation
import AppKit
import ImageIO

struct PetMetadata: Codable {
    let id: String
    let displayName: String
    let description: String
    let spritesheetPath: String
}

struct PetOption {
    let folderName: String
    let directoryURL: URL
    let metadata: PetMetadata
}

final class SpriteSheet {
    let metadata: PetMetadata
    let directoryURL: URL
    let rows: [[CGImage]]
    let frameWidth: Int
    let frameHeight: Int

    init?(directoryURL: URL) {
        self.directoryURL = directoryURL
        let metaURL = directoryURL.appendingPathComponent("pet.json")
        guard let metaData = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(PetMetadata.self, from: metaData) else {
            return nil
        }
        self.metadata = meta

        let sheetURL = directoryURL.appendingPathComponent(meta.spritesheetPath)
        guard let src = CGImageSourceCreateWithURL(sheetURL as CFURL, nil),
              let fullImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }

        let cols = 8
        let rowCount = 9
        let fw = fullImage.width / cols
        let fh = fullImage.height / rowCount
        guard fw > 0, fh > 0 else { return nil }
        self.frameWidth = fw
        self.frameHeight = fh

        // Render into a standard RGBA8 buffer once to check alpha per cell reliably
        let width = fullImage.width
        let height = fullImage.height
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        if let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) {
            ctx.draw(fullImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        var parsedRows: [[CGImage]] = []
        for r in 0..<rowCount {
            var rowFrames: [CGImage] = []
            for c in 0..<cols {
                let rect = CGRect(x: c * fw, y: r * fh, width: fw, height: fh)
                if SpriteSheet.cellHasContent(rgba: rgba, imgWidth: width, rect: rect) {
                    if let cropped = fullImage.cropping(to: rect) {
                        rowFrames.append(cropped)
                    }
                }
            }
            parsedRows.append(rowFrames)
        }
        self.rows = parsedRows
    }

    private static func cellHasContent(rgba: [UInt8], imgWidth: Int, rect: CGRect) -> Bool {
        let x0 = Int(rect.origin.x)
        let y0 = Int(rect.origin.y)
        let x1 = x0 + Int(rect.size.width)
        let y1 = y0 + Int(rect.size.height)
        // Sample every 2nd pixel for speed
        for y in stride(from: y0, to: y1, by: 2) {
            let rowOffset = y * imgWidth * 4
            for x in stride(from: x0, to: x1, by: 2) {
                let alpha = rgba[rowOffset + x * 4 + 3]
                if alpha > 16 {
                    return true
                }
            }
        }
        return false
    }

    func frames(for row: Int) -> [CGImage] {
        guard row >= 0 && row < rows.count else { return rows.first ?? [] }
        return rows[row].isEmpty ? (rows.first ?? []) : rows[row]
    }

    static func discoverPets() -> [PetOption] {
        let basePath = NSString(string: "~/.codex/pets").expandingTildeInPath
        let baseURL = URL(fileURLWithPath: basePath)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: baseURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [PetOption] = []
        for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let metaURL = url.appendingPathComponent("pet.json")
            if let data = try? Data(contentsOf: metaURL),
               let meta = try? JSONDecoder().decode(PetMetadata.self, from: data) {
                results.append(PetOption(folderName: url.lastPathComponent, directoryURL: url, metadata: meta))
            }
        }
        return results
    }
}
