import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MediaKind: String, Codable, CaseIterable, Sendable {
    case photo, video

    var limit: Int { self == .photo ? 10 : 1 }
    var symbol: String { self == .photo ? "photo" : "film" }
}

struct MemoryMedia: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var personID: UUID
    let kind: MediaKind
    let hash: String
    let posterHash: String
    let fileExtension: String
    let date: Date
    let duration: Double?

    var blob: String { hash + "." + fileExtension }
    var thumbnail: String { posterHash + ".poster.jpg" }
    var fingerprint: String { personID.uuidString + ":" + kind.rawValue + ":" + hash }

    var isValid: Bool {
        VaultFiles.isHash(hash) && VaultFiles.isHash(posterHash) && (1...12).contains(fileExtension.count) &&
        fileExtension.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) } &&
        abs(date.timeIntervalSince1970) < 253_402_300_799 &&
        (kind == .photo ? duration == nil : (duration.map { $0.isFinite && $0 > 0 } ?? false))
    }
}

struct MediaDraft: Sendable {
    let url: URL
    let poster: Data
    let item: MemoryMedia

    static let sizeLimit = 1024 * 1024 * 1024

    static func prepare(_ url: URL, kind: MediaKind, person: UUID, sourceDate: Date? = nil,
                        now: Date = .now) async throws -> MediaDraft {
        _ = try VaultFiles.size(url, max: sizeLimit)
        let image: CGImage
        let fileExtension: String
        let duration: Double?
        let date: Date?
        switch kind {
        case .photo:
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let identifier = CGImageSourceGetType(source),
                  let type = UTType(identifier as String), type.conforms(to: .image),
                  let ext = type.preferredFilenameExtension,
                  let poster = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1200
                  ] as CFDictionary) else { throw KeeperError.mediaUnreadable }
            image = poster
            fileExtension = ext.lowercased()
            duration = nil
            date = photoDate(source)
        case .video:
            let asset = AVURLAsset(url: url)
            guard try await asset.load(.isPlayable), !(try await asset.loadTracks(withMediaType: .video)).isEmpty
            else { throw KeeperError.mediaUnreadable }
            let length = try await asset.load(.duration)
            let seconds = length.seconds
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1200, height: 1200)
            let frame = try await generator.image(at: .zero)
            image = frame.image
            let ext = url.pathExtension.lowercased()
            fileExtension = UTType(filenameExtension: ext)?.conforms(to: .movie) == true ? ext : "mov"
            duration = seconds
            if let metadata = try? await asset.load(.creationDate) {
                date = try? await metadata.load(.dateValue)
            } else {
                date = nil
            }
        }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes as CFMutableData,
                                                                UTType.jpeg.identifier as CFString, 1, nil)
        else { throw KeeperError.storage }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw KeeperError.storage }
        let item = MemoryMedia(personID: person, kind: kind, hash: try VaultFiles.hash(url),
                               posterHash: posterHash(bytes as Data), fileExtension: fileExtension,
                               date: sourceDate ?? date ?? now, duration: duration)
        guard item.isValid else { throw KeeperError.invalid }
        return MediaDraft(url: url, poster: bytes as Data, item: item)
    }

    static func verifyPoster(_ data: Data, hash: String) throws {
        guard posterHash(data) == hash, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source),
              (identifier as String) == UTType.jpeg.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
              (1...1200).contains(width), (1...1200).contains(height),
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { throw KeeperError.badPackage }
    }

    static func matches(_ actual: MemoryMedia, _ expected: MemoryMedia) -> Bool {
        actual.kind == expected.kind && actual.hash == expected.hash &&
        actual.fileExtension == expected.fileExtension &&
        abs((actual.duration ?? 0) - (expected.duration ?? 0)) < 0.1
    }

    static func posterHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func photoDate(_ source: CGImageSource) -> Date? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        let exif = properties?[kCGImagePropertyExifDictionary as String] as? [String: Any]
        guard let timestamp = exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if let offset = exif?["OffsetTimeOriginal"] as? String {
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ssXXXXX"
            if let date = formatter.date(from: timestamp + offset) { return date }
        }
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: timestamp)
    }
}
