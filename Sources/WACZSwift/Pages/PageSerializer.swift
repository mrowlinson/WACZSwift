import Foundation

public struct PageSerializer: Sendable {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    private static let decoder = JSONDecoder()

    public init() {}

    /// Serialize pages to JSONL format (header line + page lines).
    public func serialize(pages: [Page], hasText: Bool = false) throws -> Data {
        let header = PageListHeader(hasText: hasText)
        let headerData = try Self.encoder.encode(header)

        var lines: [Data] = [headerData]
        for page in pages {
            let pageData = try Self.encoder.encode(page)
            lines.append(pageData)
        }

        let joined = lines.map { String(data: $0, encoding: .utf8)! }.joined(separator: "\n")
        return Data((joined + "\n").utf8)
    }

    /// Validate pages JSONL bytes the way upstream py-wacz does
    /// (`validate_pages_jsonl_file` in wacz/util.py): the filename must end
    /// in `.jsonl`, line 1 must be a JSON object with `format` and `id` keys,
    /// and every later line must be a JSON object with `url` and `ts` keys.
    /// On the first bad line the upstream reason is printed and false is
    /// returned. An empty `.jsonl` file has no lines to fail and is valid,
    /// matching upstream. Unknown fields are irrelevant to validation.
    ///
    /// Internal: `WACZCreator` reads the file `Data` once and passes those
    /// same bytes here and to the archive writer, so the bytes copied are
    /// the bytes validated. The extension check lowercases the filename,
    /// as upstream does (`filename.lower().endswith(".jsonl")`,
    /// wacz/util.py:115), so `.JSONL` is accepted.
    func validatePagesJSONL(data: Data, filename: String) -> Bool {
        guard filename.lowercased().hasSuffix(".jsonl") else {
            print("File \(filename) is invalid JSONL")
            return false
        }

        guard let text = String(data: data, encoding: .utf8) else {
            print("File \(filename) is invalid JSONL")
            return false
        }
        guard !text.isEmpty else { return true }

        // Upstream text-mode line iteration yields no phantom line after a
        // trailing newline; drop the split artifact so a file ending in
        // "\n" is not mistaken for a final empty (invalid) line.
        var lines = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") { lines.removeLast() }

        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
                  let dict = object as? [String: Any] else {
                print("File \(filename) is invalid JSONL")
                return false
            }
            let validKeys = index == 0
                ? dict["format"] != nil && dict["id"] != nil
                : dict["url"] != nil && dict["ts"] != nil
            guard validKeys else {
                print("File \(filename) missing required fields")
                return false
            }
        }
        return true
    }

    /// File-based convenience wrapper over `validatePagesJSONL(data:filename:)`.
    /// Internal: no external callers need it; `WACZCreator` validates from
    /// the single `Data` read it copies into the archive.
    func validatePagesJSONLFile(at url: URL) -> Bool {
        let filename = url.lastPathComponent
        guard let data = try? Data(contentsOf: url) else {
            print("File \(filename) is invalid JSONL")
            return false
        }
        return validatePagesJSONL(data: data, filename: filename)
    }

    /// Deserialize pages from JSONL data.
    public func deserialize(from data: Data) throws -> (header: PageListHeader, pages: [Page]) {
        guard let text = String(data: data, encoding: .utf8) else {
            throw WACZError.invalidWACZ("Invalid page list encoding")
        }

        let lines = text.components(separatedBy: "\n").filter { !$0.isEmpty }
        guard !lines.isEmpty else {
            throw WACZError.invalidWACZ("Empty page list")
        }

        let headerData = Data(lines[0].utf8)
        let header = try Self.decoder.decode(PageListHeader.self, from: headerData)

        var pages: [Page] = []
        for i in 1..<lines.count {
            let pageData = Data(lines[i].utf8)
            let page = try Self.decoder.decode(Page.self, from: pageData)
            pages.append(page)
        }

        return (header, pages)
    }
}
