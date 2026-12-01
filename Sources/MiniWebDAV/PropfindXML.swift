import Foundation

/// Builds WebDAV XML bodies from escaped strings.
enum PropfindXML {
    struct Entry {
        let href: String
        let name: String
        let info: FileInfo
    }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.append(ch)
            }
        }
        return out
    }

    static func multistatus(_ entries: [Entry]) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<D:multistatus xmlns:D=\"DAV:\">\n"
        for e in entries {
            xml += "<D:response><D:href>\(escape(e.href))</D:href><D:propstat><D:prop>"
            xml += "<D:displayname>\(escape(e.name))</D:displayname>"
            if e.info.isDirectory {
                xml += "<D:resourcetype><D:collection/></D:resourcetype>"
            } else {
                xml += "<D:resourcetype/>"
                xml += "<D:getcontentlength>\(e.info.size)</D:getcontentlength>"
            }
            xml += "<D:getlastmodified>\(HTTPDate.rfc1123(e.info.modified))</D:getlastmodified>"
            xml += "<D:creationdate>\(HTTPDate.iso8601(e.info.created))</D:creationdate>"
            xml += "<D:getcontenttype>\(escape(e.info.contentType))</D:getcontenttype>"
            xml += "<D:getetag>\(escape(e.info.etag))</D:getetag>"
            xml += "<D:supportedlock><D:lockentry><D:lockscope><D:exclusive/></D:lockscope>"
            xml += "<D:locktype><D:write/></D:locktype></D:lockentry></D:supportedlock>"
            xml += "</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>\n"
        }
        xml += "</D:multistatus>\n"
        return xml
    }

    /// Echoes every property named in the PROPPATCH body back as `200 OK` without changing anything.
    static func proppatchResponse(href: String, body: Data) -> String {
        let collector = PropNameCollector()
        let parser = XMLParser(data: body)
        parser.shouldProcessNamespaces = true
        parser.delegate = collector
        parser.parse()

        var namespaces: [String: String] = ["DAV:": "D"]
        var props = ""
        for (ns, name) in collector.names {
            let prefix: String
            if let existing = namespaces[ns] {
                prefix = existing
            } else {
                prefix = "ns\(namespaces.count)"
                namespaces[ns] = prefix
            }
            props += "<\(prefix):\(name)/>"
        }
        let nsDecls = namespaces.map { " xmlns:\($0.value)=\"\(escape($0.key))\"" }.sorted().joined()
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<D:multistatus\(nsDecls)>"
            + "<D:response><D:href>\(escape(href))</D:href><D:propstat><D:prop>\(props)</D:prop>"
            + "<D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>\n"
    }

    static func lockResponse(token: String, href: String, timeout: String?, body: Data) -> String {
        let owner = OwnerExtractor.owner(from: body)
        let timeoutValue = (timeout?.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) })
            .flatMap { $0.isEmpty ? nil : $0 } ?? "Second-3600"
        var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<D:prop xmlns:D=\"DAV:\"><D:lockdiscovery><D:activelock>"
        xml += "<D:locktype><D:write/></D:locktype><D:lockscope><D:exclusive/></D:lockscope>"
        xml += "<D:depth>infinity</D:depth>"
        if let owner { xml += "<D:owner>\(escape(owner))</D:owner>" }
        xml += "<D:timeout>\(escape(timeoutValue))</D:timeout>"
        xml += "<D:locktoken><D:href>\(escape(token))</D:href></D:locktoken>"
        xml += "<D:lockroot><D:href>\(escape(href))</D:href></D:lockroot>"
        xml += "</D:activelock></D:lockdiscovery></D:prop>\n"
        return xml
    }
}

/// Collects (namespace, localName) of elements directly inside `<prop>`.
private final class PropNameCollector: NSObject, XMLParserDelegate {
    var names: [(String, String)] = []
    private var depthInProp = 0
    private var inProp = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if inProp {
            depthInProp += 1
            if depthInProp == 1 { names.append((namespaceURI ?? "", elementName)) }
        } else if elementName == "prop" {
            inProp = true
            depthInProp = 0
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        guard inProp else { return }
        if depthInProp == 0 { inProp = false } else { depthInProp -= 1 }
    }
}

/// Extracts the text content of `<owner>` from a LOCK body.
private final class OwnerExtractor: NSObject, XMLParserDelegate {
    private var inOwner = false
    private var text = ""

    static func owner(from body: Data) -> String? {
        guard !body.isEmpty else { return nil }
        let extractor = OwnerExtractor()
        let parser = XMLParser(data: body)
        parser.shouldProcessNamespaces = true
        parser.delegate = extractor
        parser.parse()
        let trimmed = extractor.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "owner" { inOwner = true }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        if elementName == "owner" { inOwner = false }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inOwner { text += string }
    }
}
