import Foundation

/// Tiny DOM built on XMLParser. Element names and attribute keys are lower-cased;
/// attributes are stored under both their qualified name ("epub:type") and local name ("type").
final class XNode {
    let name: String
    var attrs: [String: String]
    var children: [XNode] = []
    var text: String = ""
    weak var parent: XNode?

    init(name: String, attrs: [String: String] = [:]) {
        self.name = name
        self.attrs = attrs
    }

    var isText: Bool { name == "#text" }

    func attr(_ key: String) -> String? { attrs[key.lowercased()] }

    var elementChildren: [XNode] { children.filter { !$0.isText } }

    func children(named n: String) -> [XNode] { children.filter { $0.name == n } }

    func child(named n: String) -> XNode? { children.first { $0.name == n } }

    func all(_ n: String) -> [XNode] {
        var out: [XNode] = []
        for c in children where !c.isText {
            if c.name == n { out.append(c) }
            out.append(contentsOf: c.all(n))
        }
        return out
    }

    func first(_ n: String) -> XNode? {
        for c in children where !c.isText {
            if c.name == n { return c }
            if let f = c.first(n) { return f }
        }
        return nil
    }

    var allText: String {
        if isText { return text }
        return children.map { $0.allText }.joined()
    }

    var cleanText: String {
        allText.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class XMLTreeBuilder: NSObject, XMLParserDelegate {
    private let root = XNode(name: "#document")
    private var stack: [XNode] = []

    static func parse(_ data: Data) -> XNode {
        let builder = XMLTreeBuilder()
        builder.stack = [builder.root]
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        _ = parser.parse()
        return builder.root
    }

    /// Parses HTML-ish XML (nav documents), replacing common HTML entities first.
    static func parseLenient(_ data: Data) -> XNode {
        guard var s = String(data: data, encoding: .utf8) else { return parse(data) }
        let entities = ["&nbsp;": "&#160;", "&mdash;": "&#8212;", "&ndash;": "&#8211;", "&hellip;": "&#8230;",
                        "&rsquo;": "&#8217;", "&lsquo;": "&#8216;", "&rdquo;": "&#8221;", "&ldquo;": "&#8220;",
                        "&copy;": "&#169;", "&eacute;": "&#233;", "&egrave;": "&#232;", "&euml;": "&#235;"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        return parse(Data(s.utf8))
    }

    private static func local(_ n: String) -> String {
        let lower = n.lowercased()
        if let i = lower.lastIndex(of: ":") { return String(lower[lower.index(after: i)...]) }
        return lower
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        var attrs: [String: String] = [:]
        for (k, v) in attributeDict {
            attrs[k.lowercased()] = v
            let l = Self.local(k)
            if attrs[l] == nil { attrs[l] = v }
        }
        let node = XNode(name: Self.local(elementName), attrs: attrs)
        node.parent = stack.last
        stack.last?.children.append(node)
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if stack.count > 1 { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let cur = stack.last else { return }
        if let last = cur.children.last, last.isText {
            last.text += string
        } else {
            let t = XNode(name: "#text")
            t.text = string
            t.parent = cur
            cur.children.append(t)
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let s = String(data: CDATABlock, encoding: .utf8) {
            self.parser(parser, foundCharacters: s)
        }
    }
}
