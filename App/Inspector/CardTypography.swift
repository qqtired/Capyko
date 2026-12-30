import SwiftUI

enum CardTypography {
    // A small lexer shared by the cards and the full-size code preview. Never
    // truncate source text, even when a large paste exceeds the styling budget.
    private static let expression = try? NSRegularExpression(
        pattern: ##"(//[^\r\n]*|#[ \t][^\r\n]*|/\*[\s\S]*?\*/)|("(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*'|`[^`\r\n]*`)|(\b(?:actor|as|async|await|break|case|catch|class|const|continue|def|default|do|elif|else|enum|export|extends|false|final|for|from|func|function|guard|if|import|in|init|interface|is|let|mutating|new|nil|null|package|private|protocol|public|return|self|static|struct|switch|throw|throws|true|try|type|var|void|while|with|yield)\b)|(\b(?:0x[\da-fA-F]+|\d+(?:\.\d+)?)\b)"##
    )

    private static func tokenColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    private static let colors: [NSColor] = [
        .secondaryLabelColor,
        tokenColor(light: .init(srgbRed: 0.03, green: 0.42, blue: 0.25, alpha: 1), dark: .systemGreen),
        tokenColor(light: .init(srgbRed: 0.49, green: 0.20, blue: 0.68, alpha: 1), dark: .systemPurple),
        tokenColor(light: .init(srgbRed: 0.64, green: 0.28, blue: 0.04, alpha: 1), dark: .systemOrange)
    ]

    static func highlighted(_ code: String) -> AttributedString {
        let styled = attributedCode(code)
        var result = AttributedString(code)
        styled.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: styled.length)) { color, range, _ in
            if let color = color as? NSColor, let span = Range(range, in: result) {
                result[span].foregroundColor = Color(nsColor: color)
            }
        }
        return result
    }

    static func attributedCode(_ code: String) -> NSAttributedString {
        let result = NSMutableAttributedString(string: code)
        guard result.length <= 48_000, let expression else { return result }
        expression.enumerateMatches(in: code, range: NSRange(location: 0, length: result.length)) { match, _, _ in
            guard let match else { return }
            for index in colors.indices where match.range(at: index + 1).location != NSNotFound {
                result.addAttribute(.foregroundColor, value: colors[index], range: match.range)
                break
            }
        }
        return result
    }
}
