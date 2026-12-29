import AppKit

extension NSAttributedString.Key {
    /// Marks the lines of one fenced block, for its background.
    nonisolated static let codeBlock = NSAttributedString.Key("hark.codeBlock")
}

/// Styles Markdown one line at a time, so text that is still arriving never
/// has to be parsed again from the start. Whatever isn't Markdown comes out
/// as it went in.
struct MarkdownStyle {
    static let size: CGFloat = 14
    static let body = NSFont.systemFont(ofSize: size)
    static let mono = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)

    static let blank: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = 9
        p.maximumLineHeight = 9
        return p
    }()

    /// The fence the current line is inside, if any.
    struct Fence: Equatable {
        var id: Int
        var marker: String
    }

    static func fenceMarker(_ line: String) -> String? {
        let t = line.drop { $0 == " " }
        guard let c = t.first, c == "`" || c == "~" else { return nil }
        let run = t.prefix { $0 == c }
        guard run.count >= 3, !t.dropFirst(run.count).contains(c) else { return nil }
        return String(run)
    }

    static func closes(_ line: String, _ fence: Fence) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.count >= fence.marker.count && t.allSatisfy { $0 == fence.marker.first }
    }

    static func code(_ line: String, _ fence: Fence) -> NSAttributedString {
        NSAttributedString(string: line, attributes: codeAttributes(fence))
    }

    static func codeAttributes(_ fence: Fence) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = 12
        p.headIndent = 12
        p.tailIndent = -12
        p.lineSpacing = 3
        return [.font: mono, .foregroundColor: NSColor.labelColor, .paragraphStyle: p, .codeBlock: fence.id]
    }

    static func line(_ line: String) -> NSAttributedString {
        let indentation = line.prefix { $0 == " " || $0 == "\t" }
        let rest = line.dropFirst(indentation.count)
        let depth = CGFloat(indentation.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2)

        if let (level, title) = heading(rest) {
            let size: CGFloat = level == 1 ? 18 : level == 2 ? 16 : 14
            return inline(title, font: .systemFont(ofSize: size, weight: .semibold), paragraph: paragraph(before: 6))
        }
        if let (marker, item) = listItem(rest) {
            let indent = 18 + depth * 18
            let p = paragraph()
            p.firstLineHeadIndent = indent - 18
            p.headIndent = indent
            p.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            let out = NSMutableAttributedString(
                string: marker + "\t",
                attributes: [.font: body, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p]
            )
            out.append(inline(item, font: body, paragraph: p))
            return out
        }
        if rest.hasPrefix(">") {
            let p = paragraph()
            p.firstLineHeadIndent = 14
            p.headIndent = 14
            return inline(String(rest.dropFirst().drop { $0 == " " }), font: body, color: .secondaryLabelColor, paragraph: p)
        }
        if rest.hasPrefix("|") {
            return NSAttributedString(string: line, attributes: [.font: mono, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph()])
        }
        return inline(line, font: body, paragraph: paragraph())
    }

    /// The start of a text without its markup or blank lines, for where there's
    /// little room.
    static func summary(_ text: String) -> String {
        text.prefix(600).split(whereSeparator: \.isNewline)
            .filter { fenceMarker(String($0)) == nil }
            .map { line(String($0)).string.replacingOccurrences(of: "\t", with: " ").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    static func plain(_ s: String) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph()])
    }

    private static func heading(_ s: Substring) -> (Int, String)? {
        let level = s.prefix { $0 == "#" }.count
        guard (1...6).contains(level), s.dropFirst(level).first == " " else { return nil }
        return (level, s.dropFirst(level).trimmingCharacters(in: .whitespaces))
    }

    private static func listItem(_ s: Substring) -> (String, String)? {
        if let c = s.first, "-*+".contains(c), s.dropFirst().first == " " {
            return ("•", String(s.dropFirst(2)))
        }
        let digits = s.prefix { $0.isASCII && $0.isNumber }
        guard (1...3).contains(digits.count) else { return nil }
        let after = s.dropFirst(digits.count)
        guard let dot = after.first, dot == "." || dot == ")", after.dropFirst().first == " " else { return nil }
        return ("\(digits)\(dot)", String(after.dropFirst(2)))
    }

    private static func paragraph(before: CGFloat = 0) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 4
        p.paragraphSpacingBefore = before
        return p
    }

    private static func inline(_ s: String, font: NSFont, color: NSColor = .labelColor, paragraph: NSParagraphStyle) -> NSAttributedString {
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        // Most lines have no markup, and parsing isn't free.
        guard s.contains(where: { "*_`[~<\\&".contains($0) }),
              let parsed = try? AttributedString(
                  markdown: s,
                  options: .init(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace)
              )
        else { return NSAttributedString(string: s, attributes: base) }

        let out = NSMutableAttributedString()
        for run in parsed.runs {
            var a = base
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                a[.font] = NSFont.monospacedSystemFont(ofSize: font.pointSize - 1.5, weight: .regular)
                a[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.07)
            } else {
                var traits: NSFontTraitMask = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.boldFontMask) }
                if intent.contains(.emphasized) { traits.insert(.italicFontMask) }
                if !traits.isEmpty { a[.font] = NSFontManager.shared.convert(font, toHaveTrait: traits) }
            }
            if intent.contains(.strikethrough) { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            // Only to the web: a link can call itself anything, and others
            // could open files and apps. The tooltip has the real address.
            if let link = run.link, ["http", "https", "mailto"].contains(link.scheme?.lowercased()) {
                a[.link] = link
                a[.toolTip] = link.absoluteString
            }
            out.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: a))
        }
        return out
    }
}

/// Draws one rounded background behind each fenced block.
nonisolated final class CodeBlockLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let storage = textStorage, let container = textContainers.first {
            let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            storage.enumerateAttribute(.codeBlock, in: chars) { value, range, _ in
                guard value != nil else { return }
                var whole = NSRange()
                storage.attribute(.codeBlock, at: range.location, longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length))
                let r = boundingRect(forGlyphRange: glyphRange(forCharacterRange: whole, actualCharacterRange: nil), in: container)
                let box = NSRect(x: origin.x, y: origin.y + r.minY - 5, width: container.size.width, height: r.height + 8)
                NSColor.labelColor.withAlphaComponent(0.05).setFill()
                NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}
