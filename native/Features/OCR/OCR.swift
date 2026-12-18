import Foundation
import CoreGraphics
import ImageIO
import Darwin
#if QILAN_OCR_WORKER
import Vision
#endif

struct RecognizedTextBlock: Codable {
    let text: String
    let bounds: CGRect
    var sensitiveBounds: [CGRect]?

    #if QILAN_OCR_WORKER
    private static let sensitiveText = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+-]+\s*[@＠]\s*[A-Za-z0-9.-]+|(?<!\d)(?:\+?86[\s.-]?)?1[3-9](?:[\s.-]?\d){9}(?!\d)|(?<!\d)\+?\d(?:[\s().-]*\d){9,14}(?!\d)"#)

    private static func sensitiveRegions(_ candidate: VNRecognizedText, line: CGRect) -> [CGRect] {
        let text = candidate.string
        let matches = sensitiveText.matches(in: text, range: NSRange(text.startIndex..., in: text))
        // Vision may split an address at punctuation or only return a box for the entire line.
        if matches.isEmpty, text.contains("@") || text.contains("＠") { return [line] }
        var regions = [CGRect]()
        for match in matches {
            guard let range = Range(match.range, in: text),
                  let region = try? candidate.boundingBox(for: range), !region.boundingBox.isEmpty
            else { return [line] }
            let box = region.boundingBox
            if let last = regions.last, last.intersects(box) {
                regions[regions.count - 1] = last.union(box)
            } else {
                regions.append(box)
            }
        }
        return regions
    }

    static func recognize(in image: CGImage, locateSensitiveText: Bool = false) throws -> [RecognizedTextBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = try request.supportedRecognitionLanguages()
        let languages = ["zh-Hans", "en-US"].filter(supported.contains)
        if !languages.isEmpty { request.recognitionLanguages = languages }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let results = (request.results ?? []).compactMap { observation -> RecognizedTextBlock? in
            guard let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty else { return nil }
            let box = observation.boundingBox
            return RecognizedTextBlock(text: candidate.string, bounds: box,
                                       sensitiveBounds: locateSensitiveText ? sensitiveRegions(candidate, line: box) : nil)
        }.sorted { $0.bounds.midY > $1.bounds.midY }
        var rows: [[RecognizedTextBlock]] = []
        for result in results {
            let box = result.bounds
            if let last = rows.last?.first?.bounds,
               abs(last.midY - box.midY) < min(last.height, box.height) / 2 {
                rows[rows.count - 1].append(result)
            } else {
                rows.append([result])
            }
        }
        return rows.flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }
    }
    #else
    static func recognize(in image: CGImage, locateSensitiveText: Bool = false) throws -> [RecognizedTextBlock] {
        try OCRClient.shared.recognize(image, locateSensitiveText: locateSensitiveText)
    }
    #endif
}

private enum OCRInput: UInt8 {
    case screenshot, clipboardData, clipboardFile, selection
}

// Raw screenshots have two big-endian dimensions followed by tightly packed sRGB pixels.
private enum OCRBitmap {
    static let headerSize = 16
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        .union(.byteOrder32Big)

    static func size(width: Int, height: Int) throws -> Int {
        guard width > 0, height > 0, width <= (Int.max - headerSize) / 4 / height else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return width * height * 4 + headerSize
    }

    #if QILAN_OCR_WORKER
    static func decode(_ data: Data) throws -> CGImage {
        guard data.count >= headerSize else { throw CocoaError(.fileReadCorruptFile) }
        let (w, h) = data.withUnsafeBytes {
            (UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self)),
             UInt64(bigEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self)))
        }
        guard let width = Int(exactly: w), let height = Int(exactly: h),
              try size(width: width, height: height) == data.count,
              let provider = CGDataProvider(data: data.dropFirst(headerSize) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space, bitmapInfo: format, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }
    #else
    static func encode(_ image: CGImage) throws -> Data {
        let width = image.width, height = image.height
        let length = try size(width: width, height: height)
        // Unmapping returns the transport buffer to the OS even for repeated full-screen images.
        guard let memory = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
              memory != MAP_FAILED else { throw CocoaError(.fileWriteOutOfSpace) }
        let data = Data(bytesNoCopy: memory, count: length, deallocator: .unmap)
        memory.storeBytes(of: UInt64(width).bigEndian, as: UInt64.self)
        memory.storeBytes(of: UInt64(height).bigEndian, toByteOffset: 8, as: UInt64.self)
        guard let context = CGContext(data: memory.advanced(by: headerSize), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: format.rawValue) else { throw CocoaError(.fileWriteUnknown) }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return data
    }
    #endif
}

private struct OCRResponse: Codable {
    let blocks: [RecognizedTextBlock]
    let error: String?
}

// Each pipe carries a byte count followed by exactly one image or reply.
private func writeFrame(_ data: Data, to handle: FileHandle) throws {
    var size = UInt64(data.count).bigEndian
    try withUnsafeBytes(of: &size) { try handle.write(contentsOf: Data($0)) }
    try handle.write(contentsOf: data)
}

private func readFrame(from handle: FileHandle) throws -> Data? {
    func read(_ count: Int) throws -> Data? {
        var result = Data(capacity: min(count, 32 * 1024 * 1024))
        while result.count < count {
            guard let chunk = try handle.read(upToCount: min(256 * 1024, count - result.count)), !chunk.isEmpty else {
                if result.isEmpty { return nil }
                throw CocoaError(.fileReadCorruptFile)
            }
            result.append(chunk)
        }
        return result
    }
    guard let header = try read(8) else { return nil }
    let length = header.withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self)) }
    guard let count = Int(exactly: length), let data = try read(count) else { throw CocoaError(.fileReadCorruptFile) }
    return data
}

#if QILAN_OCR_WORKER
@main private struct OCRWorker {
    static func main() throws {
        while try autoreleasepool(invoking: processRequest) {}
    }

    private static func processRequest() throws -> Bool {
        guard let type = try FileHandle.standardInput.read(upToCount: 1)?.first else { return false }
        guard let input = OCRInput(rawValue: type), let data = try readFrame(from: .standardInput) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let response: OCRResponse
        do {
            let image: CGImage
            if input == .screenshot || input == .selection {
                image = try OCRBitmap.decode(data)
            } else {
                let source: CGImageSource?
                if input == .clipboardFile {
                    let url = URL(fileURLWithPath: String(decoding: data, as: UTF8.self))
                    guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    source = CGImageSourceCreateWithURL(url as CFURL, nil)
                } else {
                    source = CGImageSourceCreateWithData(data as CFData, nil)
                }
                guard let source, let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 4096
                ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
                image = thumbnail
            }
            let blocks = try RecognizedTextBlock.recognize(in: image, locateSensitiveText: input == .selection)
            response = OCRResponse(blocks: blocks, error: nil)
        } catch {
            response = OCRResponse(blocks: [], error: error.localizedDescription)
        }
        try writeFrame(PropertyListEncoder().encode(response), to: .standardOutput)
        return true
    }
}
#else
final class OCRClient {
    static let shared = OCRClient()
    private let queue = DispatchQueue(label: "local.study.qilan.ocr")
    private var session: Session?
    private var idleClose: DispatchWorkItem?

    private final class Session {
        let process = Process()
        let input = Pipe()
        let output = Pipe()

        init() throws {
            guard let url = Bundle.main.url(forAuxiliaryExecutable: "QilanOCR") else { throw CocoaError(.fileNoSuchFile) }
            process.executableURL = url
            process.standardInput = input
            process.standardOutput = output
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try process.run()
        }

        deinit {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }

        func request(_ data: Data, type: OCRInput) throws -> OCRResponse {
            try input.fileHandleForWriting.write(contentsOf: Data([type.rawValue]))
            try writeFrame(data, to: input.fileHandleForWriting)
            guard let reply = try readFrame(from: output.fileHandleForReading) else { throw CocoaError(.fileReadUnknown) }
            return try PropertyListDecoder().decode(OCRResponse.self, from: reply)
        }
    }

    func recognize(_ image: CGImage, locateSensitiveText: Bool) throws -> [RecognizedTextBlock] {
        try request(OCRBitmap.encode(image), type: locateSensitiveText ? .selection : .screenshot)
    }

    func recognizeClipboard(file: URL) throws -> [RecognizedTextBlock] {
        try request(Data(file.path.utf8), type: .clipboardFile)
    }

    func recognizeClipboard(data: Data) throws -> [RecognizedTextBlock] {
        try request(data, type: .clipboardData)
    }

    private func request(_ data: @autoclosure () throws -> Data, type: OCRInput) throws -> [RecognizedTextBlock] {
        try queue.sync {
            idleClose?.cancel()
            defer {
                // Keep Vision warm across consecutive images, then close stdin so the helper exits.
                let close = DispatchWorkItem { [weak self] in self?.session = nil }
                idleClose = close
                queue.asyncAfter(deadline: .now() + 5, execute: close)
            }
            let response: OCRResponse
            do {
                if session?.process.isRunning != true { session = try Session() }
                guard let session else { throw CocoaError(.executableLoad) }
                response = try session.request(data(), type: type)
            } catch {
                session = nil
                throw error
            }
            if let message = response.error {
                throw NSError(domain: "local.study.qilan.ocr", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            }
            return response.blocks
        }
    }
}
#endif
