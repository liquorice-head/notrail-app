import Foundation
import libxml2

extension SharedArticle {
    /// Extracts article blocks from a downloaded HTML document. Parsing performs no network I/O.
    public static func parse(html: Data, sourceURL: URL, encoding: String? = nil) -> Self? {
        guard !html.isEmpty, html.count <= 4_000_000,
              webURL(sourceURL.absoluteString, relativeTo: sourceURL) != nil else { return nil }
        let options = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NONET.rawValue | HTML_PARSE_NODEFDTD.rawValue
            | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        // libxml's HTML default for an undeclared document is Latin-1.
        let charset = encoding ?? (String(data: html, encoding: .utf8) != nil ? "UTF-8" : nil)
        let doc = html.withUnsafeBytes { bytes in
            htmlReadMemory(bytes.bindMemory(to: CChar.self).baseAddress, Int32(bytes.count), nil, charset, Int32(options))
        }
        guard let doc else { return nil }
        defer { xmlFreeDoc(doc) }
        guard let root = xmlDocGetRootElement(doc) else { return nil }
        var selector = ArticleSelector()
        _ = selector.scan(root)
        guard let content = selector.best, !selector.tooLarge else { return nil }
        var renderer = ArticleRenderer(base: selector.base.flatMap { webURL($0, relativeTo: sourceURL) } ?? sourceURL)
        renderer.visit(content)
        renderer.flush()
        let title = [renderer.heading, selector.pageTitle, sourceURL.host].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        guard !renderer.blocks.isEmpty else { return nil }
        return Self(title: title, sourceURL: sourceURL, blocks: renderer.blocks)
    }
}

private typealias HTMLNode = UnsafeMutablePointer<xmlNode>

private let omittedTags: Set<String> = ["script", "style", "noscript", "template", "nav", "footer", "aside", "form", "button", "iframe", "svg", "canvas", "input", "select", "textarea", "dialog"]
private let omittedRoles: Set<String> = ["navigation", "banner", "contentinfo", "complementary", "dialog"]
private let noise: Set<Substring> = ["advert", "advertisement", "advertising", "ads", "ad", "related", "recommendations", "newsletter", "subscribe", "paywall", "cookie", "comments", "sidebar", "social", "sharetools"]

private extension UnsafeMutablePointer where Pointee == xmlNode {
    var tag: String { String(cString: pointee.name) }
    var text: String { pointee.content.map { String(cString: $0) } ?? "" }
    var children: [HTMLNode] {
        var nodes: [HTMLNode] = []
        var child = pointee.children
        while let current = child {
            if current.pointee.type == XML_ELEMENT_NODE || current.pointee.type == XML_TEXT_NODE
                || current.pointee.type == XML_CDATA_SECTION_NODE { nodes.append(current) }
            child = current.pointee.next
        }
        return nodes
    }
    var isText: Bool { pointee.type == XML_TEXT_NODE || pointee.type == XML_CDATA_SECTION_NODE }

    func attribute(_ key: String) -> String? {
        guard let attribute = xmlHasProp(self, key) else { return nil }
        return attribute.pointee.children?.pointee.content.map { String(cString: $0) } ?? ""
    }

    var omitted: Bool {
        if isText { return false }
        if omittedTags.contains(tag) || xmlHasProp(self, "hidden") != nil
            || attribute("aria-hidden")?.lowercased() == "true" { return true }
        if let role = attribute("role"), omittedRoles.contains(role.lowercased()) { return true }
        if let style = attribute("style")?.lowercased().filter({ !$0.isWhitespace }),
           style.contains("display:none") || style.contains("visibility:hidden") { return true }
        let markers = [attribute("id"), attribute("class")].compactMap { $0 }.joined(separator: " ")
        return markers.lowercased().split { !$0.isLetter && !$0.isNumber }.contains { noise.contains($0) }
    }

    /// Avoid turning a linked or emphasized illustration into an empty text label.
    var containsImage: Bool {
        !isText && !omitted && (tag == "img" || children.contains(where: \.containsImage))
    }

    func inlineMarkdown(base: URL) -> String {
        if isText { return WebClipNote.markdownLiteral(text.replacing(/\s+/, with: " ")) }
        if omitted { return "" }
        let content = children.map { $0.inlineMarkdown(base: base) }.joined()
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return content }
        let formatted: String
        switch tag {
        case "a":
            guard let href = attribute("href"), let url = SharedArticle.webURL(href, relativeTo: base) else { return content }
            formatted = "[\(trimmed)](<\(url.absoluteString)>)"
        case "strong", "b": formatted = "**" + trimmed + "**"
        case "em", "i": formatted = "*" + trimmed + "*"
        default: return content
        }
        return (content.first?.isWhitespace == true ? " " : "") + formatted + (content.last?.isWhitespace == true ? " " : "")
    }

    var responsiveSource: String? {
        let srcset = attribute("data-srcset") ?? attribute("srcset") ?? ""
        guard !srcset.localizedCaseInsensitiveContains("data:") else { return nil }
        return srcset.split(separator: ",").last?.split(whereSeparator: \.isWhitespace).first.map(String.init)
    }

    var pictureSource: String? {
        // The HTML4 parser can nest the fallback img inside HTML5's void source elements.
        var ancestor = pointee.parent
        while let current = ancestor, current.tag == "source" {
            if let address = current.responsiveSource { return address }
            ancestor = current.pointee.parent
        }
        guard let ancestor, ancestor.tag == "picture" else { return nil }
        return ancestor.children.first { $0.tag == "source" && $0.responsiveSource != nil }?.responsiveSource
    }

    var plainText: String {
        if isText { return text }
        if omitted { return "" }
        return children.map(\.plainText).joined()
    }
}

private func compact(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

private struct ArticleSelector {
    struct Metrics {
        var characters = 0
        var linked = 0
        var paragraphs = 0
    }

    var best: HTMLNode?
    var pageTitle: String?
    var base: String?
    private var score = 0
    private var visited = 0
    var tooLarge: Bool { visited > 80_000 }

    mutating func scan(_ node: HTMLNode) -> Metrics {
        visited += 1
        guard !tooLarge else { return Metrics() }
        if node.isText { return Metrics(characters: compact(node.text).count) }
        let tag = node.tag
        if tag == "title" { pageTitle = pageTitle ?? compact(node.plainText); return Metrics() }
        if tag == "base" { base = base ?? node.attribute("href"); return Metrics() }
        if tag == "meta", node.attribute("property") == "og:title", let value = node.attribute("content") {
            pageTitle = compact(value)
        }
        guard !node.omitted else { return Metrics() }
        var metrics = Metrics()
        for child in node.children {
            let childMetrics = scan(child)
            metrics.characters += childMetrics.characters
            metrics.linked += childMetrics.linked
            metrics.paragraphs += childMetrics.paragraphs
        }
        if tag == "a" { metrics.linked = metrics.characters }
        if tag == "p", metrics.characters > metrics.linked { metrics.paragraphs += 1 }
        let articleBody = node.attribute("itemprop")?.split(separator: " ").contains("articleBody") == true
        let weight: Int
        if articleBody { weight = 8 }
        else if tag == "article" { weight = 6 }
        else if tag == "main" || node.attribute("role") == "main" { weight = 4 }
        else if ["section", "div"].contains(tag) { weight = 2 }
        else if tag == "body" { weight = 1 }
        else { return metrics }
        let prose = metrics.characters - metrics.linked
        if prose > 0, metrics.linked <= prose, weight >= 4 || metrics.paragraphs > 0 || prose >= 160 {
            let candidate = (prose + min(metrics.paragraphs * 30, prose)) * weight
            if candidate > score { best = node; score = candidate }
        }
        return metrics
    }
}

private struct ArticleRenderer {
    let base: URL
    var blocks: [SharedArticle.Block] = []
    var heading: String?
    private var inline = ""
    private var linePrefix = ""

    init(base: URL) { self.base = base }

    mutating func flush() {
        let content = compact(inline)
        if !content.isEmpty { blocks.append(.markdown(linePrefix + content)) }
        inline = ""
        linePrefix = ""
    }

    mutating func visit(_ node: HTMLNode, prefix: String = "", listDepth: Int = 0, caption: String = "") {
        if node.isText {
            if inline.isEmpty { linePrefix = prefix }
            inline += WebClipNote.markdownLiteral(node.text.replacing(/\s+/, with: " "))
            return
        }
        guard !node.omitted else { return }
        let tag = node.tag
        let children = node.children
        switch tag {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            flush()
            if tag == "h1", heading == nil {
                let title = compact(node.plainText)
                if !title.isEmpty { heading = title; return }
            }
            let level = Int(tag.suffix(1)) ?? 2
            for child in children { visit(child, prefix: String(repeating: "#", count: level) + " ") }
            flush()
        case "td", "th":
            // Keep cells on the same row even when compact HTML has no inter-tag whitespace.
            if !inline.isEmpty { inline += " " }
            for child in children { visit(child, prefix: prefix, listDepth: listDepth, caption: caption) }
        case "p", "div", "section", "article", "main", "header", "body", "blockquote",
             "table", "caption", "tr", "dl", "dt", "dd":
            flush()
            let nextPrefix = prefix + (tag == "blockquote" ? "> " : "")
            for child in children { visit(child, prefix: nextPrefix, listDepth: listDepth, caption: caption) }
            flush()
        case "ul", "ol":
            flush()
            var ordinal = Int(node.attribute("start") ?? "") ?? 1
            for child in children where !child.isText && child.tag == "li" && !child.omitted {
                let marker = tag == "ol" ? "\(ordinal). " : "- "
                let indent = String(repeating: "  ", count: listDepth)
                for part in child.children {
                    visit(part, prefix: indent + marker, listDepth: listDepth + 1)
                }
                flush()
                if ordinal < Int.max { ordinal += 1 }
            }
        case "figure":
            flush()
            let label = children.first { !$0.isText && $0.tag == "figcaption" }.map { compact($0.plainText) } ?? ""
            let start = blocks.count
            for child in children where child.tag != "figcaption" {
                visit(child, prefix: prefix, listDepth: listDepth, caption: label)
            }
            flush()
            if !label.isEmpty, !blocks[start...].contains(where: { if case .image = $0 { true } else { false } }) {
                blocks.append(.markdown(WebClipNote.markdownLiteral(label)))
            }
        case "img":
            flush()
            guard !["width", "height"].contains(where: { key in
                guard let value = node.attribute(key), let pixels = Int(value) else { return false }
                return pixels >= 0 && pixels <= 2
            }) else { return }
            let alt = compact(node.attribute("alt") ?? "")
            let lazySource = node.attribute("data-src") ?? node.attribute("data-original")
            let urls = [lazySource, node.responsiveSource, node.pictureSource, node.attribute("src")].compactMap { $0 }
            if let resource = urls.compactMap({ SharedArticle.webURL($0, relativeTo: base) }).first {
                blocks.append(.image(resource, alt: alt, caption: caption))
            } else if !alt.isEmpty { blocks.append(.markdown(WebClipNote.markdownLiteral(alt))) }
        case "pre":
            flush()
            let code = node.plainText.trimmingCharacters(in: .newlines)
            if !code.isEmpty {
                let fence = String(repeating: "`", count: max(3, (code.matches(of: /`+/).map { $0.0.count }.max() ?? 0) + 1))
                blocks.append(.markdown(fence + "\n" + code + "\n" + fence))
            }
        case "br":
            flush()
        case "a", "strong", "b", "em", "i":
            if node.containsImage {
                for child in children { visit(child, prefix: prefix, listDepth: listDepth, caption: caption) }
            } else {
                if inline.isEmpty { linePrefix = prefix }
                inline += node.inlineMarkdown(base: base)
            }
        default:
            for child in children { visit(child, prefix: prefix, listDepth: listDepth, caption: caption) }
        }
    }
}
