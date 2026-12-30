import Compression
import Foundation

enum ZipExtractorError: LocalizedError {
    case invalidArchive
    case unsupportedCompression(UInt16)
    case decompressionFailed(String)
    case unsafePath(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "File nén không đúng định dạng ZIP hợp lệ."
        case .unsupportedCompression(let method):
            return "Không hỗ trợ phương thức nén ZIP mã \(method)."
        case .decompressionFailed(let name):
            return "Giải nén thất bại ở mục: \(name)"
        case .unsafePath(let path):
            return "Đường dẫn trong file ZIP không an toàn: \(path)"
        }
    }
}

/// Pure Swift ZIP extractor using Apple's Compression framework (raw DEFLATE + STORE)
/// with Unix symlink preservation for the Android 11 system image.
enum ZipExtractor {
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let cdSignature: UInt32 = 0x02014b50
    private static let lfhSignature: UInt32 = 0x04034b50

    static func extract(
        zipURL: URL,
        to destinationURL: URL,
        onProgress: ((Double) -> Void)? = nil
    ) throws {
        let data = try Data(contentsOf: zipURL, options: .mappedIfSafe)
        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        guard let eocdOffset = findEOCD(in: data) else {
            throw ZipExtractorError.invalidArchive
        }

        let entryCount = Int(readU16(data, at: eocdOffset + 10))
        let cdOffset = Int(readU32(data, at: eocdOffset + 16))
        guard cdOffset >= 0, cdOffset < data.count else {
            throw ZipExtractorError.invalidArchive
        }

        let destStandard = destinationURL.standardizedFileURL.path
        var cursor = cdOffset

        for index in 0..<entryCount {
            guard cursor + 46 <= data.count, readU32(data, at: cursor) == cdSignature else {
                throw ZipExtractorError.invalidArchive
            }

            let method = readU16(data, at: cursor + 10)
            let compSize = Int(readU32(data, at: cursor + 20))
            let uncompSize = Int(readU32(data, at: cursor + 24))
            let nameLen = Int(readU16(data, at: cursor + 28))
            let extraLen = Int(readU16(data, at: cursor + 30))
            let commentLen = Int(readU16(data, at: cursor + 32))
            let extAttr = readU32(data, at: cursor + 38)
            let localHeaderOffset = Int(readU32(data, at: cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLen <= data.count else {
                throw ZipExtractorError.invalidArchive
            }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let rawName = String(data: nameData, encoding: .utf8) ?? ""
            cursor = nameStart + nameLen + extraLen + commentLen

            if rawName.isEmpty || rawName.hasPrefix("__MACOSX/") {
                continue
            }

            let cleanName = rawName.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if cleanName.isEmpty { continue }

            let targetURL = destinationURL.appendingPathComponent(cleanName).standardizedFileURL
            guard targetURL.path == destStandard || targetURL.path.hasPrefix(destStandard + "/") else {
                throw ZipExtractorError.unsafePath(rawName)
            }

            let unixMode = (extAttr >> 16) & 0o170000
            let isSymlink = unixMode == 0o120000
            let isDirectory = rawName.hasSuffix("/") || unixMode == 0o040000

            if isDirectory {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
            } else {
                let payload = try readLocalPayload(
                    in: data,
                    localHeaderOffset: localHeaderOffset,
                    compSize: compSize,
                    uncompSize: uncompSize,
                    method: method,
                    name: rawName
                )
                try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: targetURL.path) {
                    try fm.removeItem(at: targetURL)
                }
                if isSymlink, let targetPath = String(data: payload, encoding: .utf8), !targetPath.isEmpty {
                    try fm.createSymbolicLink(atPath: targetURL.path, withDestinationPath: targetPath)
                } else {
                    try payload.write(to: targetURL, options: .atomic)
                }
            }

            if entryCount > 0 && (index % 32 == 0 || index == entryCount - 1) {
                onProgress?(Double(index + 1) / Double(entryCount))
            }
        }
    }

    private static func findEOCD(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let minOffset = max(0, data.count - 65557)
        for i in stride(from: data.count - 22, through: minOffset, by: -1) {
            if readU32(data, at: i) == eocdSignature {
                return i
            }
        }
        return nil
    }

    private static func readLocalPayload(
        in data: Data,
        localHeaderOffset: Int,
        compSize: Int,
        uncompSize: Int,
        method: UInt16,
        name: String
    ) throws -> Data {
        guard localHeaderOffset + 30 <= data.count,
              readU32(data, at: localHeaderOffset) == lfhSignature else {
            throw ZipExtractorError.invalidArchive
        }
        let lfhNameLen = Int(readU16(data, at: localHeaderOffset + 26))
        let lfhExtraLen = Int(readU16(data, at: localHeaderOffset + 28))
        let dataStart = localHeaderOffset + 30 + lfhNameLen + lfhExtraLen
        let dataEnd = dataStart + compSize
        guard dataStart >= 0, dataEnd <= data.count else {
            throw ZipExtractorError.invalidArchive
        }

        if method == 0 {
            return data.subdata(in: dataStart..<dataEnd)
        } else if method == 8 {
            if uncompSize == 0 { return Data() }
            let compressed = data.subdata(in: dataStart..<dataEnd)
            return try inflateRawDeflate(compressed, expectedSize: uncompSize, name: name)
        } else {
            throw ZipExtractorError.unsupportedCompression(method)
        }
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int, name: String) throws -> Data {
        let capacity = max(expectedSize, 1024)
        var output = Data(count: capacity)
        let decodedSize: Int = output.withUnsafeMutableBytes { dstRaw in
            compressed.withUnsafeBytes { srcRaw in
                guard let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress,
                      let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(
                    dstPtr,
                    capacity,
                    srcPtr,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        if decodedSize == 0 && expectedSize > 0 {
            throw ZipExtractorError.decompressionFailed(name)
        }
        output.count = decodedSize
        return output
    }

    private static func readU16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
