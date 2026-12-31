import AppKit
import CoreImage
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

struct ShelfError: Error {
    let message: String
    /// Results that were written before something failed.
    var written: [URL] = []
}

enum ShelfOps {
    static let formats: [(String, UTType, String)] = [("PNG", .png, "png"), ("JPEG", .jpeg, "jpg"), ("HEIC", .heic, "heic"), ("TIFF", .tiff, "tiff")]

    static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    private static func sibling(of url: URL, name: String? = nil, ext: String) -> URL {
        freeURL(url.deletingLastPathComponent().appendingPathComponent(name ?? url.deletingPathExtension().lastPathComponent).appendingPathExtension(ext))
    }

    private static func write(_ image: CGImage, to url: URL, type: UTType, properties: [CFString: Any] = [:]) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ShelfError(message: "Cannot write \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        if !CGImageDestinationFinalize(dest) { throw ShelfError(message: "Cannot write \(url.lastPathComponent)") }
    }

    /// Runs `work` on every image; one failure does not lose the others.
    private static func each(_ images: [URL], failing verb: String, _ work: (URL) throws -> URL) throws -> [URL] {
        var done: [URL] = []
        var failures: [(URL, String?)] = []
        for url in images {
            autoreleasepool {
                do { done.append(try work(url)) }
                catch { failures.append((url, (error as? ShelfError)?.message)) }
            }
        }
        if let first = failures.first {
            var message = first.1 ?? "Could not \(verb) \(first.0.lastPathComponent)"
            if failures.count > 1 { message += " (+\(failures.count - 1) more)" }
            throw ShelfError(message: message, written: done)
        }
        return done
    }

    static func convert(_ urls: [URL], to type: UTType, ext: String) throws -> [URL] {
        let images = urls.filter(isImage)
        if images.isEmpty { throw ShelfError(message: "Select an image to convert") }
        return try each(images, failing: "convert") { url in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ShelfError(message: "Cannot read \(url.lastPathComponent)")
            }
            var properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
            properties[kCGImageDestinationLossyCompressionQuality] = 0.9
            let out = sibling(of: url, ext: ext)
            do { try write(image, to: out, type: type, properties: properties) }
            catch { try? FileManager.default.removeItem(at: out); throw error }
            return out
        }
    }

    private static func requireExisting(_ urls: [URL]) throws {
        for url in urls where (try? FileManager.default.attributesOfItem(atPath: url.path)) == nil {
            throw ShelfError(message: "\(url.lastPathComponent) is missing")
        }
    }

    /// One PDF from the selected images, PDFs and text files.
    static func makePDF(_ urls: [URL]) throws -> [URL] {
        try requireExisting(urls)
        let document = PDFDocument()
        for url in urls {
            autoreleasepool {
                if url.pathExtension.lowercased() == "pdf", let other = PDFDocument(url: url) {
                    for i in 0..<other.pageCount { if let page = other.page(at: i) { document.insert(page, at: document.pageCount) } }
                } else if isImage(url), let image = NSImage(contentsOf: url), let page = PDFPage(image: image) {
                    document.insert(page, at: document.pageCount)
                } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .text) == true,
                          let text = try? String(contentsOf: url, encoding: .utf8), let pages = textPages(text) {
                    for i in 0..<pages.pageCount { if let page = pages.page(at: i) { document.insert(page, at: document.pageCount) } }
                }
            }
        }
        guard document.pageCount > 0, let first = urls.first else { throw ShelfError(message: "Select images, PDFs or text files") }
        let out = sibling(of: first, ext: "pdf")
        guard document.write(to: out) else { throw ShelfError(message: "Cannot write the PDF") }
        return [out]
    }

    private static func textPages(_ text: String) -> PDFDocument? {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let inner = page.insetBy(dx: 48, dy: 48)
        let attributed = NSAttributedString(string: String(text.prefix(400_000)), attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.black])
        let data = NSMutableData()
        var box = page
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        let setter = CTFramesetterCreateWithAttributedString(attributed)
        var start = 0
        repeat {
            ctx.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), CGPath(rect: inner, transform: nil), nil)
            CTFrameDraw(frame, ctx)
            let visible = CTFrameGetVisibleStringRange(frame).length
            ctx.endPDFPage()
            if visible == 0 { break }
            start += visible
        } while start < attributed.length
        ctx.closePDF()
        return PDFDocument(data: data as Data)
    }

    /// Zips copies staged under unique names, so equal names from different folders all survive.
    static func compress(_ urls: [URL]) throws -> [URL] {
        guard let first = urls.first else { throw ShelfError(message: "Nothing to compress") }
        try requireExisting(urls)
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("pawisland-zip-\(UUID().uuidString)", isDirectory: true)
        let content = stage.appendingPathComponent("content", isDirectory: true)
        let archive = stage.appendingPathComponent("archive.zip")
        defer { try? fm.removeItem(at: stage) }
        try fm.createDirectory(at: content, withIntermediateDirectories: true)
        var used = Set<String>()
        var names: [String] = []
        for url in urls {
            let ext = url.pathExtension, base = url.deletingPathExtension().lastPathComponent
            var name = url.lastPathComponent, n = 2
            while !used.insert(name.lowercased()).inserted {
                name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
                n += 1
            }
            // A clone on APFS, so staging costs no space or time.
            try fm.copyItem(at: url, to: content.appendingPathComponent(name))
            names.append(name)
        }
        let result = runTool("/usr/bin/zip", ["-r", "-q", "-y", archive.path, "--"] + names, cwd: content)
        if result.status != 0 { throw ShelfError(message: "Compression failed") }
        let out = sibling(of: first, name: urls.count == 1 ? nil : "Archive", ext: "zip")
        do { try fm.moveItem(at: archive, to: out) }
        catch { try? fm.removeItem(at: out); throw error }
        return [out]
    }

    static func removeBackground(_ urls: [URL]) throws -> [URL] {
        let images = urls.filter(isImage)
        if images.isEmpty { throw ShelfError(message: "Select an image") }
        return try each(images, failing: "remove the background of") { url in
                let request = VNGenerateForegroundInstanceMaskRequest()
                // Decode first: some formats give Vision an empty image when handed the file URL.
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                kCGImageSourceCreateThumbnailWithTransform: true,
                                                kCGImageSourceThumbnailMaxPixelSize: 4096]
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let input = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                    throw ShelfError(message: "Cannot read \(url.lastPathComponent)")
                }
                let handler = VNImageRequestHandler(cgImage: input)
                try handler.perform([request])
                guard let mask = request.results?.first else { throw ShelfError(message: "No subject found in \(url.lastPathComponent)") }
                let buffer = try mask.generateMaskedImage(ofInstances: mask.allInstances, from: handler, croppedToInstancesExtent: false)
                let ci = CIImage(cvPixelBuffer: buffer)
                guard let cg = CIContext(options: [.cacheIntermediates: false]).createCGImage(ci, from: ci.extent) else {
                    throw ShelfError(message: "Could not remove the background")
                }
                let out = sibling(of: url, name: url.deletingPathExtension().lastPathComponent + " no background", ext: "png")
                try write(cg, to: out, type: .png)
            return out
        }
    }
}
