import AppKit

enum ClipClassifier {
    static func classify(_ text: String) -> ClipType {
        if color(text) != nil { return .color }
        if link(text) != nil { return .link }
        // A bounded sample keeps classification cheap for very large selections.
        let sample = String(decoding: text.utf8.prefix(8192), as: UTF8.self)
        let range = NSRange(sample.startIndex..., in: sample)
        return code.firstMatch(in: sample, range: range) == nil ? .text : .code
    }

    static func link(_ text: String) -> URL? {
        guard text.utf8.count <= 65_536 else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func color(_ text: String) -> NSColor? {
        guard text.utf8.count <= 128 else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefixed = value.hasPrefix("#")
        if prefixed || ([3, 6].contains(value.count) && value.contains(where: \.isLetter)) {
            var hex = prefixed ? String(value.dropFirst()) : value
            guard [3, 4, 6, 8].contains(hex.count), hex.allSatisfy(\.isHexDigit) else { return nil }
            if hex.count <= 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            if hex.count == 6 { hex += "ff" }
            guard let raw = UInt32(hex, radix: 16) else { return nil }
            func channel(_ shift: Int) -> CGFloat { CGFloat((raw >> shift) & 255) / 255 }
            return NSColor(srgbRed: channel(24), green: channel(16), blue: channel(8), alpha: channel(0))
        }
        guard value.hasPrefix("rgb(") || value.hasPrefix("rgba("), value.hasSuffix(")") else { return nil }
        let body = value.drop(while: { $0 != "(" }).dropFirst().dropLast()
        let components: [String]
        if body.contains(",") {
            components = body.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        } else {
            let parts = body.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return nil }
            let rgb = parts[0].split(whereSeparator: \.isWhitespace)
            guard rgb.count == 3 else { return nil }
            components = rgb.map(String.init) + parts.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
        }
        guard (3...4).contains(components.count) else { return nil }
        var channels: [CGFloat] = []
        for (index, component) in components.enumerated() {
            let percent = component.hasSuffix("%")
            let unit: Double = percent ? 100 : (index == 3 ? 1 : 255)
            guard let n = Double(percent ? String(component.dropLast()) : component),
                  (0...unit).contains(n) else { return nil }
            channels.append(CGFloat(n / unit))
        }
        return NSColor(srgbRed: channels[0], green: channels[1], blue: channels[2],
                       alpha: channels.count == 4 ? channels[3] : 1)
    }

    private static let code = try! NSRegularExpression(pattern: ##"""
        (?mx)
        ^[\t\x20]*(?:
          \#!\/ | (?:let|var|const)\s+[\w$]+\s*[:=] |
          (?:(?:public|private|static|async|export|final)\s+)*(?:func|function|def|fn)\s+\w+\s*[(<] |
          (?:class|struct|enum|interface|protocol|type|actor)\s+\w+[^\n]{0,80}[{:=] |
          (?:import\s++[\w.]+|from\s+[\w.]+\s+import\s+\w+)\s*(?:$|;) |
          import\s++[^\n]{1,180}\s++from\s+['"] |
          (?:print|println|console\.\w+|printf|alert|if|while|for)\s*\( |
          (?:git|npm|pnpm|yarn|curl|brew|pip3?|docker|swift)\s+[-\w]+ |
          (?:\{\s*"[\w. -]+"\s*:|\[\s*\{\s*") |
          (?i:select\s++[^\n]{1,256}\s++from\s+|insert\s+into\s+|update\s+\w+\s+set\s+|create\s+table\s+) |
          <(?:!DOCTYPE\s+html|[a-zA-Z][^>]*>.*</\w+>) |
          [\w.\#-]+\s*\{\s*[\w-]+\s*:
        ) | =>\s*[{(] | ^[\t\x20]*[\w.]+\s*\([^\n]*\);\s*$
        """##)
}
