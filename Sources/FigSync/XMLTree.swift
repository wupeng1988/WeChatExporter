import Foundation

final class XMLNode {
    var name: String
    var attributes: [String: String]
    var children: [XMLNode] = []
    var text: String = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    func child(_ name: String) -> XMLNode? {
        children.first { $0.name == name }
    }

    func descendants(_ name: String) -> [XMLNode] {
        var result: [XMLNode] = []
        if self.name == name { result.append(self) }
        for child in children {
            result.append(contentsOf: child.descendants(name))
        }
        return result
    }

    func firstDescendant(_ name: String) -> XMLNode? {
        if self.name == name { return self }
        for child in children {
            if let found = child.firstDescendant(name) { return found }
        }
        return nil
    }

    func allText() -> String {
        var parts: [String] = []
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        for child in children {
            parts.append(child.allText())
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

enum XMLTree {
    static func parse(_ string: String) -> XMLNode? {
        var trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.hasPrefix("<") {
            // 群聊媒体消息形如 "wxid_xxx:\n<?xml ..."，需要剥离发送者前缀
            if let range = trimmed.range(of: "<?xml") {
                trimmed = String(trimmed[range.lowerBound...])
            } else if let range = trimmed.range(of: "<msg") {
                trimmed = String(trimmed[range.lowerBound...])
            }
        }
        guard trimmed.hasPrefix("<") else { return nil }
        let parser = XMLParser(data: Data(trimmed.utf8))
        let delegate = Delegate()
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        _ = parser.parse()
        return delegate.root
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var root: XMLNode?
        var stack: [XMLNode] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let node = XMLNode(name: elementName, attributes: attributeDict)
            if let parent = stack.last {
                parent.children.append(node)
            } else if root == nil {
                root = node
            }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if !stack.isEmpty {
                stack.removeLast()
            }
        }
    }
}
