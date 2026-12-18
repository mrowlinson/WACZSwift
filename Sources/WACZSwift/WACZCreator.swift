import CryptoKit
import Foundation
import ZIPFoundation

public struct WACZCreatorOptions: Sendable {
    public var inputs: [URL]
    public var output: URL
    public var hashType: HashType
    public var title: String?
    public var description: String?
    public var mainPageURL: String?
    public var mainPageDate: String?
    public var customPages: URL?
    public var copyPages: Bool
    public var extraPages: URL?
    public var logDirectory: URL?
    public var extractText: Bool
    public var splitSeeds: [String]?
    public var signingURL: URL?
    public var signingToken: String?

    public init(
        inputs: [URL],
        output: URL,
        hashType: HashType = .sha256,
        title: String? = nil,
        description: String? = nil,
        mainPageURL: String? = nil,
        mainPageDate: String? = nil,
        customPages: URL? = nil,
        copyPages: Bool = false,
        extraPages: URL? = nil,
        logDirectory: URL? = nil,
        extractText: Bool = false,
        splitSeeds: [String]? = nil,
        signingURL: URL? = nil,
        signingToken: String? = nil
    ) {
        self.inputs = inputs
        self.output = output
        self.hashType = hashType
        self.title = title
        self.description = description
        self.mainPageURL = mainPageURL
        self.mainPageDate = mainPageDate
        self.customPages = customPages
        self.copyPages = copyPages
        self.extraPages = extraPages
        self.logDirectory = logDirectory
        self.extractText = extractText
        self.splitSeeds = splitSeeds
        self.signingURL = signingURL
        self.signingToken = signingToken
    }
}

public struct WACZCreator: Sendable {
    public init() {}

    public func create(options: WACZCreatorOptions) throws {
        let fm = FileManager.default

        // Options silently dropped under --copy-pages: warn instead of
        // dropping them without a message (upstream is silent here).
        if options.copyPages {
            if options.splitSeeds?.isEmpty == false {
                print("Warning: --split-seeds is ignored when --copy-pages is set")
            }
            if options.extractText {
                print("Warning: --extract-text has no effect when --copy-pages is set")
            }
        }

        // --copy-pages (upstream py-wacz wacz/main.py): validate the passed
        // pages file before any output is written and keep its bytes to copy
        // as-is. Invalid pages aborts creation with no archive written.
        // The file is read once: the validated bytes are the copied bytes.
        var copiedPagesData: Data?
        if options.copyPages, let customPagesURL = options.customPages {
            let pagesData = try? Data(contentsOf: customPagesURL)
            guard let pagesData,
                  PageSerializer().validatePagesJSONL(data: pagesData, filename: customPagesURL.lastPathComponent) else {
                throw WACZError.invalidPagesFile("Unable to create WACZ without valid pages.jsonl file: \(customPagesURL.lastPathComponent)")
            }
            copiedPagesData = pagesData
        }

        // Remove existing output file
        if fm.fileExists(atPath: options.output.path) {
            try fm.removeItem(at: options.output)
        }

        let archive = try Archive(url: options.output, accessMode: .create)

        // 1. Index all WARCs → CDX entries + detect pages
        // CDX filename is the bare WARC filename (no "archive/" prefix).
        // wabac.js prepends "archive/" itself when loading records from WACZ.
        let indexer = CDXIndexer()
        let cdxj = try indexer.generateCDXJ(from: options.inputs)
        let cdxData = Data(cdxj.utf8)

        let detector = PageDetector(extractText: options.extractText)
        var pages: [Page]

        if copiedPagesData != nil {
            // Validated raw bytes are written at step 5; no deserialize,
            // no detection, no generated page list under --copy-pages.
            pages = []
        } else if let customPagesURL = options.customPages {
            // Load custom pages
            let customData = try Data(contentsOf: customPagesURL)
            let serializer = PageSerializer()
            let (_, customPages) = try serializer.deserialize(from: customData)
            pages = customPages
        } else if !options.copyPages {
            pages = try detector.detectPages(from: options.inputs)
        } else {
            // --copy-pages without --pages: upstream writes no
            // pages/pages.jsonl at all in this case (wacz/main.py gates
            // both the copy and every generation block on copy_pages /
            // pages presence). Parity: keep the pageless archive, but warn
            // — it will fail validation (missing pages/pages.jsonl).
            print("Warning: --copy-pages without --pages: no pages file copied; archive will fail validation")
            pages = []
        }

        // 2. Write CDX index (DEFLATE — plain text, discoverable by wabac.js)
        try addDeflateEntry(to: archive, path: "indexes/index.cdx", data: cdxData)

        // 3. Copy WARC files to archive/ (STORE)
        for input in options.inputs {
            let warcData = try Data(contentsOf: input)
            let entryPath = "archive/\(input.lastPathComponent)"
            try archive.addEntry(
                with: entryPath,
                type: .file,
                uncompressedSize: Int64(warcData.count),
                compressionMethod: .none,
                provider: { position, size in
                    warcData[Int(position)..<Int(position) + size]
                }
            )
        }

        // 4. Handle page splitting if seeds provided (generated extra lists
        // are suppressed under --copy-pages, as upstream suppresses its
        // generated extra page lists when copy_pages is set)
        var extraPagesList: [Page]?
        if !options.copyPages, let seeds = options.splitSeeds, !seeds.isEmpty {
            let (seedPages, secondaryPages) = detector.splitSeeds(pages: pages, seeds: seeds)
            pages = seedPages
            if !secondaryPages.isEmpty {
                extraPagesList = secondaryPages
            }
        }

        // 5. Write pages JSONL (DEFLATE). Under --copy-pages the validated
        // --pages bytes are copied as-is; with no --pages file upstream
        // generates no pages list at all when copy_pages is set.
        let serializer = PageSerializer()
        if let copiedPagesData {
            print("Copying passed pages.jsonl file to WACZ")
            try addDeflateEntry(to: archive, path: pageIndex, data: copiedPagesData)
        } else if !options.copyPages {
            let pagesData = try serializer.serialize(pages: pages, hasText: options.extractText)
            try addDeflateEntry(to: archive, path: pageIndex, data: pagesData)
        }

        // 5b. Write extra pages if present
        if let extraPages = extraPagesList {
            let extraData = try serializer.serialize(pages: extraPages, hasText: options.extractText)
            try addDeflateEntry(to: archive, path: extraPagesIndex, data: extraData)
        }

        // 5c. Copy extra pages file if provided. Under --copy-pages it is
        // copied as-is only when valid; invalid input is ignored with a
        // warning and creation continues (upstream wacz/main.py).
        if let extraPagesURL = options.extraPages {
            if options.copyPages {
                // Read once: the validated bytes are the copied bytes.
                let extraData = try? Data(contentsOf: extraPagesURL)
                if let extraData,
                   PageSerializer().validatePagesJSONL(data: extraData, filename: extraPagesURL.lastPathComponent) {
                    print("Copying passed extraPages.jsonl file to WACZ")
                    try addDeflateEntry(to: archive, path: extraPagesIndex, data: extraData)
                } else {
                    print("Ignoring invalid extraPages.jsonl file")
                }
            } else {
                let extraData = try Data(contentsOf: extraPagesURL)
                try addDeflateEntry(to: archive, path: extraPagesIndex, data: extraData)
            }
        }

        // 6. Write log files if log directory specified
        if let logDir = options.logDirectory {
            let logFiles = try fm.contentsOfDirectory(at: logDir, includingPropertiesForKeys: nil)
            for logFile in logFiles {
                let logData = try Data(contentsOf: logFile)
                let entryPath = "logs/\(logFile.lastPathComponent)"
                try archive.addEntry(
                    with: entryPath,
                    type: .file,
                    uncompressedSize: Int64(logData.count),
                    compressionMethod: .none,
                    provider: { position, size in
                        logData[Int(position)..<Int(position) + size]
                    }
                )
            }
        }

        // 7. Generate datapackage.json — hash every ZIP entry
        var datapackage = Datapackage()
        datapackage.title = options.title
        datapackage.description = options.description
        datapackage.mainPageURL = options.mainPageURL
        datapackage.mainPageDate = options.mainPageDate

        // We need to re-read the archive to hash each entry
        // Close and re-open to ensure all entries are flushed
        let readArchive = try Archive(url: options.output, accessMode: .read)

        for entry in readArchive {
            guard entry.type == .file else { continue }
            var entryData = Data()
            _ = try readArchive.extract(entry) { data in
                entryData.append(data)
            }

            let hash = hashData(entryData, using: options.hashType)
            let name = (entry.path as NSString).lastPathComponent.lowercased()

            datapackage.resources.append(DatapackageResource(
                name: name,
                path: entry.path,
                hash: hash,
                bytes: entryData.count
            ))
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let datapackageData = try encoder.encode(datapackage)

        // Append datapackage.json to the archive
        let writeArchive = try Archive(url: options.output, accessMode: .update)
        try addDeflateEntry(to: writeArchive, path: "datapackage.json", data: datapackageData)

        // 8. Generate datapackage-digest.json
        // Always use SHA-256 for the digest hash regardless of hashType
        let digestHash = hashData(datapackageData, using: .sha256)
        var digest = DatapackageDigest(path: "datapackage.json", hash: digestHash)

        // Handle signing if configured
        if let signingURL = options.signingURL {
            let signedData = try signDatapackage(
                hash: digestHash,
                created: datapackage.created,
                signingURL: signingURL,
                signingToken: options.signingToken
            )
            digest.signedData = signedData
        }

        let digestData = try encoder.encode(digest)
        try addDeflateEntry(to: writeArchive, path: "datapackage-digest.json", data: digestData)
    }

    private func addDeflateEntry(to archive: Archive, path: String, data: Data) throws {
        try archive.addEntry(
            with: path,
            type: .file,
            uncompressedSize: Int64(data.count),
            compressionMethod: .deflate,
            provider: { position, size in
                data[Int(position)..<Int(position) + size]
            }
        )
    }

    private func signDatapackage(
        hash: String,
        created: String,
        signingURL: URL,
        signingToken: String?
    ) throws -> DatapackageDigest.SignedData {
        var request = URLRequest(url: signingURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = signingToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let body: [String: String] = ["hash": hash, "created": created]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        var responseData: Data?
        var responseError: Error?
        let semaphore = DispatchSemaphore(value: 0)

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            responseData = data
            responseError = error
            semaphore.signal()
        }
        task.resume()
        semaphore.wait()

        if let error = responseError {
            throw WACZError.signingFailed(error.localizedDescription)
        }

        guard let data = responseData else {
            throw WACZError.signingFailed("No response from signing server")
        }

        let signedData = try JSONDecoder().decode(DatapackageDigest.SignedData.self, from: data)

        // Verify the response matches what we sent
        guard signedData.hash == hash, signedData.created == created else {
            throw WACZError.signingFailed("Signing response hash/created mismatch")
        }

        return signedData
    }
}
