import AVFoundation
import Foundation

typealias EmbeddedVideoMetadata = [String: [String]]

enum EmbeddedVideoMetadataReader {
    private enum Field: String {
        case title, description, keywords, comment, artist, album, genre
    }

    private static let fieldsByIdentifier: [AVMetadataIdentifier: Field] = [
        .quickTimeMetadataTitle: .title, .quickTimeMetadataDisplayName: .title,
        .quickTimeUserDataFullName: .title, .quickTimeUserDataTrackName: .title,
        .iTunesMetadataSongName: .title, .commonIdentifierTitle: .title,
        .quickTimeMetadataDescription: .description, .quickTimeUserDataDescription: .description,
        .iTunesMetadataDescription: .description, .commonIdentifierDescription: .description,
        AVMetadataIdentifier(rawValue: "itsk/desc"): .description,
        AVMetadataIdentifier(rawValue: "itsk/ldes"): .description,
        .quickTimeMetadataKeywords: .keywords, .quickTimeUserDataKeywords: .keywords,
        AVMetadataIdentifier(rawValue: "itsk/keyw"): .keywords,
        .quickTimeMetadataComment: .comment, .quickTimeUserDataComment: .comment,
        .iTunesMetadataUserComment: .comment,
        .quickTimeMetadataArtist: .artist, .quickTimeUserDataArtist: .artist,
        .iTunesMetadataArtist: .artist, .commonIdentifierArtist: .artist,
        .quickTimeMetadataAlbum: .album, .quickTimeUserDataAlbum: .album,
        .iTunesMetadataAlbum: .album, .commonIdentifierAlbumName: .album,
        .quickTimeMetadataGenre: .genre, .quickTimeUserDataGenre: .genre,
        .iTunesMetadataUserGenre: .genre
    ]

    /// An empty result records a successful scan of a video with no supported tags.
    static func read(from asset: AVURLAsset) async throws -> EmbeddedVideoMetadata {
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let items = try await asset.load(.metadata)
        var metadata: EmbeddedVideoMetadata = [:]
        var keyNames: [UInt32: String]?
        for item in items {
            try Task.checkCancellation()
            guard let identifier = item.identifier else { continue }
            let field: Field?
            if let knownField = fieldsByIdentifier[identifier] {
                field = knownField
            } else if item.keySpace == .quickTimeMetadata, let key = item.key as? String {
                field = Self.field(forKey: key)
            } else if item.keySpace == .iTunes, identifier.rawValue.hasPrefix("itsk/%00"),
                      let index = item.key as? NSNumber {
                // Some encoders write mdta keys in an MP4-style meta box. AVFoundation
                // loads the values as iTunes items, exposing only their numeric key indexes.
                if keyNames == nil { keyNames = try readKeyNames(from: asset.url) }
                field = keyNames?[index.uint32Value].flatMap { Self.field(forKey: $0) }
            } else {
                field = nil
            }
            guard let field, let value = try await item.load(.stringValue),
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if metadata[field.rawValue]?.contains(where: { $0.utf8.elementsEqual(value.utf8) }) != true {
                metadata[field.rawValue, default: []].append(value)
            }
        }
        return metadata
    }

    private static func field(forKey key: String) -> Field? {
        let name = key.lowercased()
        let prefix = "com.apple.quicktime."
        return Field(rawValue: name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name)
    }

    /// Reads only the key table. AVFoundation still decodes the text values.
    private static func readKeyNames(from url: URL) throws -> [UInt32: String] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let wholeFile: Range<UInt64> = 0..<(try file.seekToEnd())
        guard let movie = try payload(of: "moov", in: wholeFile, file: file) else { return [:] }
        let userData = try payload(of: "udta", in: movie, file: file)
        let containers = [userData, movie].compactMap { $0 }
        for container in containers {
            guard let meta = try payload(of: "meta", in: container, file: file), meta.count >= 4,
                  let keys = try payload(of: "keys", in: (meta.lowerBound + 4)..<meta.upperBound, file: file),
                  (8...1_048_576).contains(keys.count) else { continue }
            return try readKeyNames(in: keys, file: file)
        }
        return [:]
    }

    private static func readKeyNames(in keys: Range<UInt64>, file: FileHandle) throws -> [UInt32: String] {
        try file.seek(toOffset: keys.lowerBound)
        guard let data = try file.read(upToCount: keys.count), data.count == keys.count else { return [:] }

        let count = data.integer(at: 4, length: 4)
        guard count > 0, count <= UInt64((data.count - 8) / 8) else { return [:] }
        var offset = 8
        var names: [UInt32: String] = [:]
        for index in 1...UInt32(count) {
            guard data.count - offset >= 8 else { return [:] }
            let size = Int(data.integer(at: offset, length: 4))
            guard size >= 8, size <= data.count - offset else { return [:] }
            let end = offset + size
            if data[(offset + 4)..<(offset + 8)].elementsEqual("mdta".utf8),
               let name = String(bytes: data[(offset + 8)..<end], encoding: .utf8),
               field(forKey: name) != nil {
                names[index] = name
            }
            offset = end
        }
        return names
    }

    private static func payload(of type: String, in bounds: Range<UInt64>, file: FileHandle) throws -> Range<UInt64>? {
        var offset = bounds.lowerBound
        while bounds.upperBound - offset >= 8 {
            try file.seek(toOffset: offset)
            guard let header = try file.read(upToCount: 8), header.count == 8 else { return nil }
            var size = header.integer(at: 0, length: 4)
            var headerSize: UInt64 = 8
            if size == 1 {
                guard bounds.upperBound - offset >= 16,
                      let extended = try file.read(upToCount: 8), extended.count == 8 else { return nil }
                size = extended.integer(at: 0, length: 8)
                headerSize = 16
            } else if size == 0 {
                size = bounds.upperBound - offset
            }
            guard size >= headerSize, size <= bounds.upperBound - offset else { return nil }
            if header[4..<8].elementsEqual(type.utf8) {
                return (offset + headerSize)..<(offset + size)
            }
            offset += size
        }
        return nil
    }
}

private extension Data {
    func integer(at offset: Int, length: Int) -> UInt64 {
        self[offset..<(offset + length)].reduce(0) { ($0 << 8) | UInt64($1) }
    }
}
