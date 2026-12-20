import Foundation

/// Only the root and its direct children (plus one level for listing records) are consumed.
struct Document {
    let root: String
    let fields: [String: String]
    let objects: [[String: String]]
    let folders: [String]

    init(_ data: Data, expected: String? = nil) throws {
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8),
            !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY")
        else { throw S3Error.invalidResponse }
        let parser = XMLParser(data: data)
        let reader = Reader()
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), let root = reader.root else { throw S3Error.invalidResponse }
        if expected != nil && root == "Error" { throw S3Error.service(200, reader.fields["Code"] ?? "") }
        guard expected == nil || root == expected else { throw S3Error.invalidResponse }
        self.root = root
        fields = reader.fields
        objects = reader.objects
        folders = reader.folders
    }

    static func escape(_ input: String) -> String {
        input.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var root: String?
        var fields = [String: String]()
        var objects = [[String: String]]()
        var folders = [String]()
        private var stack = [String]()
        private var record = [String: String]()
        private var value = ""

        func parser(
            _ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String]
        ) {
            guard stack.count < 16 else {
                parser.abortParsing()
                return
            }
            if stack.isEmpty { root = element }
            if stack.count == 1 { record.removeAll(keepingCapacity: true) }
            stack.append(element)
            value = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { value += string }
        func parser(_ parser: XMLParser, foundCDATA block: Data) { value += String(decoding: block, as: UTF8.self) }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?)
        {
            if stack.count == 3 { record[element] = value }
            if stack.count == 2 {
                switch element {
                case "Contents": objects.append(record)
                case "CommonPrefixes":
                    guard let prefix = record["Prefix"] else {
                        parser.abortParsing()
                        return
                    }
                    folders.append(prefix)
                default: fields[element] = value
                }
            }
            stack.removeLast()
            value = ""
        }
    }
}
