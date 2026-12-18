import Foundation
import Testing

@testable import WACZSwift

@Suite("WACZCreator Integration")
struct WACZCreatorTests {
    func fixtureURL() throws -> URL {
        guard let url = Bundle.module.url(forResource: "sample", withExtension: "warc.gz", subdirectory: "Fixtures") else {
            throw WACZError.fileNotFound("Fixtures/sample.warc.gz")
        }
        return url
    }

    func tempOutput() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wacz")
    }

    @Test("Create WACZ from fixture")
    func createWACZ() throws {
        let input = try fixtureURL()
        let output = tempOutput()
        defer { try? FileManager.default.removeItem(at: output) }

        let options = WACZCreatorOptions(
            inputs: [input],
            output: output,
            title: "Test Archive",
            description: "A test WACZ file"
        )

        let creator = WACZCreator()
        try creator.create(options: options)

        #expect(FileManager.default.fileExists(atPath: output.path))
    }

    @Test("Created WACZ contains required files")
    func containsRequiredFiles() throws {
        let input = try fixtureURL()
        let output = tempOutput()
        defer { try? FileManager.default.removeItem(at: output) }

        let options = WACZCreatorOptions(inputs: [input], output: output)
        try WACZCreator().create(options: options)

        let archive = ZIPFoundation.Archive(url: output, accessMode: .read)!
        let paths = Set(archive.map { $0.path })

        #expect(paths.contains("datapackage.json"))
        #expect(paths.contains("datapackage-digest.json"))
        #expect(paths.contains("indexes/index.cdx"))
        #expect(paths.contains("pages/pages.jsonl"))
        #expect(paths.contains("archive/sample.warc.gz"))
    }

    @Test("Created WACZ validates successfully")
    func createdWACZValidates() throws {
        let input = try fixtureURL()
        let output = tempOutput()
        defer { try? FileManager.default.removeItem(at: output) }

        let options = WACZCreatorOptions(inputs: [input], output: output)
        try WACZCreator().create(options: options)

        let validator = WACZValidator()
        let result = try validator.validate(at: output)

        #expect(result.isValid, "Validation errors: \(result.errors)")
    }

    @Test("Create with text extraction")
    func withTextExtraction() throws {
        let input = try fixtureURL()
        let output = tempOutput()
        defer { try? FileManager.default.removeItem(at: output) }

        let options = WACZCreatorOptions(
            inputs: [input],
            output: output,
            extractText: true
        )
        try WACZCreator().create(options: options)

        // Read pages.jsonl from the WACZ
        let archive = ZIPFoundation.Archive(url: output, accessMode: .read)!
        let pagesEntry = archive.first { $0.path == "pages/pages.jsonl" }!
        var pagesData = Data()
        _ = try archive.extract(pagesEntry) { data in
            pagesData.append(data)
        }

        let text = String(data: pagesData, encoding: .utf8)!
        #expect(text.contains("hasText"))
    }

    @Test("Create with MD5 hash type")
    func withMD5() throws {
        let input = try fixtureURL()
        let output = tempOutput()
        defer { try? FileManager.default.removeItem(at: output) }

        let options = WACZCreatorOptions(
            inputs: [input],
            output: output,
            hashType: .md5
        )
        try WACZCreator().create(options: options)

        // Read datapackage.json and check hash prefix
        let archive = ZIPFoundation.Archive(url: output, accessMode: .read)!
        let dpEntry = archive.first { $0.path == "datapackage.json" }!
        var dpData = Data()
        _ = try archive.extract(dpEntry) { data in
            dpData.append(data)
        }

        let dp = try JSONDecoder().decode(Datapackage.self, from: dpData)
        let firstHash = dp.resources.first!.hash
        #expect(firstHash.hasPrefix("md5:"))
    }

    @Test("Datapackage has correct metadata")
    func datapackageMetadata() throws {
        let input = try fixtureURL()
        let output = tempOutput()
        defer { try? FileManager.default.removeItem(at: output) }

        let options = WACZCreatorOptions(
            inputs: [input],
            output: output,
            title: "My Archive",
            description: "Test description",
            mainPageURL: "http://example.com/",
            mainPageDate: "2024-01-15T10:30:00Z"
        )
        try WACZCreator().create(options: options)

        let archive = ZIPFoundation.Archive(url: output, accessMode: .read)!
        let dpEntry = archive.first { $0.path == "datapackage.json" }!
        var dpData = Data()
        _ = try archive.extract(dpEntry) { data in
            dpData.append(data)
        }

        let dp = try JSONDecoder().decode(Datapackage.self, from: dpData)
        #expect(dp.title == "My Archive")
        #expect(dp.description == "Test description")
        #expect(dp.mainPageURL == "http://example.com/")
        #expect(dp.wacz_version == "1.1.1")
    }

    // MARK: - Diagnostic: Response record pipeline

    @Test("WACZ from response records has correct CDX, pages, and offsets")
    func createWACZWithResponseRecords() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wacz-diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let warcFile = tmpDir.appendingPathComponent("data.warc.gz")
        let output = tmpDir.appendingPathComponent("output.wacz")
        let articleURL = "https://test.example/article"
        let imageURL = "https://test.example/article/image-1.jpg"
        let dateStr = "2025-06-15T12:00:00Z"

        // --- Build a .warc.gz identical to AppleNewsExtractor's output ---
        let writer = try WARCWriter(path: warcFile, compress: true)

        // 1. warcinfo
        let infoBody = "software: TestSuite\r\n".data(using: .utf8)!
        try writer.write(WARCRecord(
            headers: [
                "WARC-Type": "warcinfo",
                "WARC-Record-ID": WARCRecord.generateRecordID(),
                "WARC-Date": dateStr,
                "Content-Length": "\(infoBody.count)",
                "Content-Type": "application/warc-fields",
            ],
            contentBlock: infoBody
        ))

        // 2. HTML response
        let htmlBody = "<html><head><title>Test Article</title></head><body><p>Hello world</p></body></html>".data(using: .utf8)!
        let htmlHTTP = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(htmlBody.count)\r\n\r\n"
        var htmlBlock = htmlHTTP.data(using: .utf8)!
        htmlBlock.append(htmlBody)
        try writer.write(WARCRecord(
            headers: [
                "WARC-Type": "response",
                "WARC-Record-ID": WARCRecord.generateRecordID(),
                "WARC-Date": dateStr,
                "WARC-Target-URI": articleURL,
                "Content-Length": "\(htmlBlock.count)",
                "Content-Type": "application/http;msgtype=response",
            ],
            contentBlock: htmlBlock
        ))

        // 3. Image response (small synthetic JPEG-like payload)
        let imageBody = Data(repeating: 0xFF, count: 64)
        let imgHTTP = "HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: \(imageBody.count)\r\n\r\n"
        var imgBlock = imgHTTP.data(using: .utf8)!
        imgBlock.append(imageBody)
        try writer.write(WARCRecord(
            headers: [
                "WARC-Type": "response",
                "WARC-Record-ID": WARCRecord.generateRecordID(),
                "WARC-Date": dateStr,
                "WARC-Target-URI": imageURL,
                "Content-Length": "\(imgBlock.count)",
                "Content-Type": "application/http;msgtype=response",
            ],
            contentBlock: imgBlock
        ))

        try writer.close()

        // --- Create WACZ ---
        let options = WACZCreatorOptions(
            inputs: [warcFile],
            output: output,
            title: "Diagnostic Test",
            mainPageURL: articleURL,
            mainPageDate: dateStr
        )
        try WACZCreator().create(options: options)

        let archive = ZIPFoundation.Archive(url: output, accessMode: .read)!

        // === CDX assertions ===
        let cdxEntry = archive.first { $0.path == "indexes/index.cdx" }
        #expect(cdxEntry != nil, "indexes/index.cdx must exist")

        var cdxData = Data()
        _ = try archive.extract(cdxEntry!) { cdxData.append($0) }
        let cdxText = String(data: cdxData, encoding: .utf8)!
        let cdxLines = cdxText.components(separatedBy: "\n").filter { !$0.isEmpty }

        #expect(cdxLines.count == 2, "CDX should have 2 entries (warcinfo skipped), got \(cdxLines.count):\n\(cdxText)")

        // Parse each CDX line: "{surt} {timestamp} {json}"
        for line in cdxLines {
            let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
            #expect(parts.count == 3, "CDX line should have 3 parts: \(line)")

            let json = try JSONSerialization.jsonObject(with: Data(parts[2].utf8)) as! [String: String]
            #expect(json["status"] == "200", "Status should be 200: \(line)")
            #expect(json["filename"] == "data.warc.gz", "Filename should be bare WARC name (no archive/ prefix): \(line)")

            let offset = Int(json["offset"]!)!
            let length = Int(json["length"]!)!
            #expect(offset >= 0, "Offset must be non-negative")
            #expect(length > 0, "Length must be positive")

            // Verify we can actually decompress the gzip member at the recorded offset
            let warcData = try Data(contentsOf: warcFile)
            #expect(offset + length <= warcData.count,
                    "offset(\(offset)) + length(\(length)) exceeds file size(\(warcData.count))")
            let (decompressed, consumed) = try Gzip.decompressMember(from: warcData, offset: offset)
            #expect(consumed == length,
                    "Gzip consumed \(consumed) bytes but CDX says length=\(length)")
            #expect(!decompressed.isEmpty, "Decompressed data should not be empty")

            // Verify the decompressed data contains the expected URL in WARC headers
            // Search for the URL as raw bytes (body may contain non-text data)
            let url = json["url"]!
            let urlBytes = Data(url.utf8)
            #expect(decompressed.range(of: urlBytes) != nil,
                    "Decompressed record should contain URL \(url)")
        }

        // Check that one entry is for the article and one for the image
        let cdxURLs = cdxLines.compactMap { line -> String? in
            let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count == 3,
                  let json = try? JSONSerialization.jsonObject(with: Data(parts[2].utf8)) as? [String: String] else { return nil }
            return json["url"]
        }
        #expect(cdxURLs.contains(articleURL), "CDX should contain article URL")
        #expect(cdxURLs.contains(imageURL), "CDX should contain image URL")

        // === Pages assertions ===
        let pagesEntry = archive.first { $0.path == "pages/pages.jsonl" }
        #expect(pagesEntry != nil, "pages/pages.jsonl must exist")

        var pagesData = Data()
        _ = try archive.extract(pagesEntry!) { pagesData.append($0) }
        let pagesText = String(data: pagesData, encoding: .utf8)!
        let pagesLines = pagesText.components(separatedBy: "\n").filter { !$0.isEmpty }

        // First line is the header, remaining lines are pages
        #expect(pagesLines.count >= 2, "pages.jsonl should have header + at least 1 page, got \(pagesLines.count):\n\(pagesText)")

        let pageEntries = pagesLines.dropFirst()
        #expect(pageEntries.count == 1, "Should have exactly 1 page (HTML only, not image), got \(pageEntries.count)")

        if let firstPage = pageEntries.first,
           let pageJSON = try? JSONSerialization.jsonObject(with: Data(firstPage.utf8)) as? [String: Any] {
            #expect(pageJSON["url"] as? String == articleURL,
                    "Page URL should be \(articleURL), got \(pageJSON["url"] ?? "nil")")
        }

        // === Datapackage assertions ===
        let dpEntry = archive.first { $0.path == "datapackage.json" }!
        var dpData = Data()
        _ = try archive.extract(dpEntry) { dpData.append($0) }
        let dp = try JSONDecoder().decode(Datapackage.self, from: dpData)

        #expect(dp.mainPageURL == articleURL, "mainPageUrl should match article URL")
        #expect(dp.title == "Diagnostic Test")

        // Every resource path must exist in the ZIP
        let zipPaths = Set(archive.map { $0.path })
        for resource in dp.resources {
            #expect(zipPaths.contains(resource.path),
                    "Resource path \(resource.path) not found in ZIP")
        }

        // === ZIP compression assertions ===
        for entry in archive {
            if entry.path.hasSuffix(".warc.gz") {
                #expect(!entry.isCompressed, "WARC should use STORE, not DEFLATE: \(entry.path)")
            }
        }
    }

    // MARK: - --copy-pages (F1, upstream py-wacz v0.5.0 wacz/main.py semantics)

    static let validPagesJSONL = """
    {"format": "json-pages-1.0", "id": "pages", "title": "All Pages"}
    {"id": "3e01410a-e0a8-4b6f-8a6a-fca6302d9916", "url": "https://example.com/", "title": "Example", "loadState": 4, "status": 200, "seed": true, "customUnknownField": "keep-me", "ts": "2024-03-20T20:41:17Z"}
    """

    static let validExtraPagesJSONL = """
    {"format": "json-pages-1.0", "id": "extra-pages", "title": "Extra Pages"}
    {"id": "e33b4ca5-ce1d-46b2-83ea-405c43b949c5", "url": "https://example.com/extra", "title": "Extra", "loadState": 4, "status": 200, "extraUnknownField": "keep-me-too", "ts": "2024-03-20T20:41:22Z"}
    """

    func makeScratchDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wacz-copy-pages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func writeScratchFile(in dir: URL, name: String, contents: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    func zipEntryData(_ output: URL, path: String) throws -> Data? {
        let archive = ZIPFoundation.Archive(url: output, accessMode: .read)!
        guard let entry = archive.first(where: { $0.path == path }) else { return nil }
        var data = Data()
        _ = try archive.extract(entry) { data.append($0) }
        return data
    }

    @Test("copy-pages copies pages and extra-pages byte-as-is")
    func copyPagesCopiesByteAsIs() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pagesURL = try writeScratchFile(in: dir, name: "pages.jsonl", contents: Self.validPagesJSONL)
        let extraURL = try writeScratchFile(in: dir, name: "extraPages.jsonl", contents: Self.validExtraPagesJSONL)
        let output = dir.appendingPathComponent("copy.wacz")

        // splitSeeds is passed only to exercise the combination. Note: this
        // does NOT cover the step-4 `!options.copyPages` split-seeds guard —
        // under copy paths `pages == []`, so the guard is not load-bearing
        // there (see PORTED_FROM.md).
        let options = WACZCreatorOptions(
            inputs: [try fixtureURL()],
            output: output,
            customPages: pagesURL,
            copyPages: true,
            extraPages: extraURL,
            splitSeeds: ["https://unrelated.example/"]
        )
        try WACZCreator().create(options: options)

        let pagesData = try zipEntryData(output, path: "pages/pages.jsonl")
        #expect(pagesData == Data(Self.validPagesJSONL.utf8), "pages/pages.jsonl must be byte-identical to the --pages file (unknown fields preserved)")
        #expect(pagesData != nil && String(data: pagesData!, encoding: .utf8)!.contains("customUnknownField"))

        let extraData = try zipEntryData(output, path: "pages/extraPages.jsonl")
        #expect(extraData == Data(Self.validExtraPagesJSONL.utf8), "pages/extraPages.jsonl must be byte-identical to the --extra-pages file")

        // Round-trip: copy-pages output (valid --pages + extra) must pass
        // Swift's own validator, datapackage resources included.
        let result = try WACZValidator().validate(at: output)
        #expect(result.isValid, "copy-pages output must validate: \(result.errors)")
    }

    @Test("copy-pages with invalid pages aborts and writes no archive")
    func copyPagesInvalidPagesAborts() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cases: [(name: String, contents: String)] = [
            // Mirrors upstream fixtures/pages/invalid.jsonl (malformed header line)
            ("invalid.jsonl", "{id\": \"pages\", \"title\": \"All Pages\"}\n{\"id\": \"x\", \"url\": \"https://example.com/\", \"ts\": \"2024-03-20T20:41:17Z\"}\n"),
            // Mirrors upstream fixtures/pages/invalid.txt (not .jsonl)
            ("invalid.txt", "Not a JSONL file\n"),
        ]

        for (index, testCase) in cases.enumerated() {
            let pagesURL = try writeScratchFile(in: dir, name: testCase.name, contents: testCase.contents)
            let output = dir.appendingPathComponent("invalid-\(index).wacz")
            let options = WACZCreatorOptions(
                inputs: [try fixtureURL()],
                output: output,
                customPages: pagesURL,
                copyPages: true
            )

            var threwInvalidPages = false
            do {
                try WACZCreator().create(options: options)
            } catch let error as WACZError {
                if case .invalidPagesFile = error {
                    threwInvalidPages = true
                }
            } catch {
                threwInvalidPages = false
            }
            #expect(threwInvalidPages, "invalid --pages with --copy-pages must abort with invalidPagesFile (\(testCase.name))")
            #expect(!FileManager.default.fileExists(atPath: output.path), "no archive may be written on abort (\(testCase.name))")
        }

        // Invalid-pages abort leaves a pre-existing output file untouched:
        // validation runs before the existing output is removed.
        let badPagesURL = try writeScratchFile(in: dir, name: "preexisting-invalid.jsonl", contents: "{broken\n")
        let preexistingOutput = dir.appendingPathComponent("preexisting.wacz")
        let sentinel = Data("pre-existing archive bytes".utf8)
        try sentinel.write(to: preexistingOutput)
        let preexistingOptions = WACZCreatorOptions(
            inputs: [try fixtureURL()],
            output: preexistingOutput,
            customPages: badPagesURL,
            copyPages: true
        )
        var threw = false
        do {
            try WACZCreator().create(options: preexistingOptions)
        } catch {
            threw = true
        }
        #expect(threw, "invalid --pages must abort even when output pre-exists")
        #expect(try Data(contentsOf: preexistingOutput) == sentinel, "pre-existing output must be untouched on abort")
    }

    @Test("copy-pages with invalid extra-pages ignores it and still creates")
    func copyPagesInvalidExtraIgnored() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pagesURL = try writeScratchFile(in: dir, name: "pages.jsonl", contents: Self.validPagesJSONL)

        let cases: [(name: String, contents: String)] = [
            ("invalid.txt", "Not a JSONL file\n"),
            ("invalid.jsonl", "{broken json\n"),
            // Page line is a JSON array, not an object.
            ("array-line.jsonl", "{\"format\": \"json-pages-1.0\", \"id\": \"extra-pages\"}\n[1,2]\n"),
            // Page line missing `ts`.
            ("no-ts.jsonl", "{\"format\": \"json-pages-1.0\", \"id\": \"extra-pages\"}\n{\"url\": \"https://example.com/\"}\n"),
        ]

        for (index, testCase) in cases.enumerated() {
            let extraURL = try writeScratchFile(in: dir, name: testCase.name, contents: testCase.contents)
            let output = dir.appendingPathComponent("extra-\(index).wacz")
            let options = WACZCreatorOptions(
                inputs: [try fixtureURL()],
                output: output,
                customPages: pagesURL,
                copyPages: true,
                extraPages: extraURL
            )

            try WACZCreator().create(options: options)

            let pagesData = try zipEntryData(output, path: "pages/pages.jsonl")
            #expect(pagesData == Data(Self.validPagesJSONL.utf8), "valid --pages still copied byte-as-is (\(testCase.name))")
            let extraData = try zipEntryData(output, path: "pages/extraPages.jsonl")
            #expect(extraData == nil, "invalid --extra-pages must be ignored, no entry written (\(testCase.name))")
        }

        // Non-UTF-8 extra-pages bytes are invalid: ignored, creation succeeds.
        let nonUTF8URL = dir.appendingPathComponent("nonutf8.jsonl")
        try Data([0xFF, 0xD8, 0xFF, 0x00]).write(to: nonUTF8URL)
        let nonUTF8Output = dir.appendingPathComponent("extra-nonutf8.wacz")
        let nonUTF8Options = WACZCreatorOptions(
            inputs: [try fixtureURL()],
            output: nonUTF8Output,
            customPages: pagesURL,
            copyPages: true,
            extraPages: nonUTF8URL
        )
        try WACZCreator().create(options: nonUTF8Options)
        #expect(try zipEntryData(nonUTF8Output, path: "pages/extraPages.jsonl") == nil, "non-UTF-8 --extra-pages must be ignored")
        #expect(try zipEntryData(nonUTF8Output, path: "pages/pages.jsonl") == Data(Self.validPagesJSONL.utf8), "valid --pages still copied byte-as-is (nonutf8.jsonl)")
    }

    @Test("default path re-serializes custom pages (unknown fields dropped)")
    func defaultPathReserializesCustomPages() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pagesURL = try writeScratchFile(in: dir, name: "pages.jsonl", contents: Self.validPagesJSONL)
        let extraURL = try writeScratchFile(in: dir, name: "extraPages.jsonl", contents: Self.validExtraPagesJSONL)
        let output = dir.appendingPathComponent("default.wacz")

        let options = WACZCreatorOptions(
            inputs: [try fixtureURL()],
            output: output,
            customPages: pagesURL,
            copyPages: false,
            extraPages: extraURL
        )
        try WACZCreator().create(options: options)

        let pagesData = try zipEntryData(output, path: "pages/pages.jsonl")
        // Default-path pin: exact bytes equal
        // serialize(deserialize(input).pages, hasText: false).
        let deserialized = try PageSerializer().deserialize(from: Data(Self.validPagesJSONL.utf8))
        let expected = try PageSerializer().serialize(pages: deserialized.pages, hasText: false)
        #expect(pagesData == expected, "default path must equal serialize(deserialize(pages).pages, hasText: false)")

        let pagesText = pagesData.flatMap { String(data: $0, encoding: .utf8) }
        #expect(pagesText?.contains("https://example.com/") == true)
        #expect(pagesText?.contains("json-pages-1.0") == true)
        #expect(pagesText?.contains("customUnknownField") == false, "default path re-serializes and drops unknown fields")

        // Default extra-pages handling is unchanged: file copied as-is.
        let extraData = try zipEntryData(output, path: "pages/extraPages.jsonl")
        #expect(extraData == Data(Self.validExtraPagesJSONL.utf8))
    }

    @Test("copy-pages without --pages generates no pages list (upstream suppression)")
    func copyPagesWithoutPages() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let extraURL = try writeScratchFile(in: dir, name: "extraPages.jsonl", contents: Self.validExtraPagesJSONL)
        let output = dir.appendingPathComponent("no-pages.wacz")

        let options = WACZCreatorOptions(
            inputs: [try fixtureURL()],
            output: output,
            copyPages: true,
            extraPages: extraURL
        )
        try WACZCreator().create(options: options)

        // Upstream generates the detected pages list only when
        // `pages == None and not copy_pages`; under --copy-pages with no
        // --pages file there is no pages/pages.jsonl entry at all.
        let generatedPages = try zipEntryData(output, path: "pages/pages.jsonl")
        #expect(generatedPages == nil)
        let copiedExtra = try zipEntryData(output, path: "pages/extraPages.jsonl")
        #expect(copiedExtra == Data(Self.validExtraPagesJSONL.utf8))

        // Chosen outcome (upstream parity, option (a) in the pre-merge
        // review): the pageless archive fails Swift validation.
        let result = try WACZValidator().validate(at: output)
        #expect(!result.isValid, "copy-pages without --pages archive must fail validation")
        #expect(result.errors.contains("Missing required file: pages/pages.jsonl"), "Validation errors: \(result.errors)")
    }

    @Test("pages JSONL validator mirrors upstream key checks")
    func pagesJSONLValidatorKeys() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let serializer = PageSerializer()

        let cases: [(name: String, contents: String, valid: Bool)] = [
            ("valid.jsonl", Self.validPagesJSONL + "\n", true),
            // Header-only file: no page lines to fail.
            ("header-only.jsonl", "{\"format\": \"json-pages-1.0\", \"id\": \"pages\"}\n", true),
            // Empty .jsonl: upstream loop never runs, file is valid.
            ("empty.jsonl", "", true),
            // Header missing `format`.
            ("no-format.jsonl", "{\"id\": \"pages\"}\n{\"url\": \"https://example.com/\", \"ts\": \"2024-03-20T20:41:17Z\"}\n", false),
            // Page line missing `ts`.
            ("no-ts.jsonl", "{\"format\": \"json-pages-1.0\", \"id\": \"pages\"}\n{\"url\": \"https://example.com/\"}\n", false),
            // Page line missing `url`.
            ("no-url.jsonl", "{\"format\": \"json-pages-1.0\", \"id\": \"pages\"}\n{\"ts\": \"2024-03-20T20:41:17Z\"}\n", false),
            // Blank interior line is not valid JSON.
            ("blank-line.jsonl", "{\"format\": \"json-pages-1.0\", \"id\": \"pages\"}\n\n{\"url\": \"https://example.com/\", \"ts\": \"2024-03-20T20:41:17Z\"}\n", false),
            // Wrong extension even with valid content.
            ("valid.txt", Self.validPagesJSONL + "\n", false),
            // Upstream lowercases before the extension check
            // (`filename.lower().endswith(".jsonl")`, wacz/util.py:115).
            ("PAGES.JSONL", Self.validPagesJSONL + "\n", true),
            ("Mixed.Jsonl", Self.validPagesJSONL + "\n", true),
            // First line is a JSON array, not an object.
            ("array-first.jsonl", "[1,2]\n", false),
        ]

        for testCase in cases {
            let url = try writeScratchFile(in: dir, name: testCase.name, contents: testCase.contents)
            #expect(serializer.validatePagesJSONLFile(at: url) == testCase.valid, "\(testCase.name) expected valid=\(testCase.valid)")
        }
    }

}

import ZIPFoundation
