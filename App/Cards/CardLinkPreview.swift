import Foundation
import CoreGraphics

/// Opt-in only. Fetch a bounded HTML header and at most one same-host image.
/// A provider which follows redirects or loads third-party subresources on its own
/// cannot enforce those limits for copied links.
enum CardLinkPreview {
    static func allowedURL(_ raw: String) -> URL? {
        guard var parts = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", parts.port == nil || parts.port == 443,
              parts.user == nil, parts.password == nil, parts.query == nil,
              let host = parts.host?.lowercased(), host.contains("."),
              host.last?.isLetter == true,
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }),
              !["localhost", "local", "localdomain", "internal", "home", "lan", "arpa", "onion"]
                .contains(host.components(separatedBy: ".").last ?? "")
        else { return nil }
        parts.fragment = nil
        return parts.url
    }

    static func fetch(_ url: URL, pixels: Int) async -> (title: String?, image: CGImage?) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 7
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let data = try? await read(url, session: session, image: false) else { return (nil, nil) }
        let info = metadata(String(decoding: data, as: UTF8.self), base: url)
        guard !Task.isCancelled, let imageURL = info.image,
              let bytes = try? await read(imageURL, session: session, image: true)
        else { return (info.title, nil) }
        return (info.title, await CardArtwork.thumbnail(bytes, pixels: pixels))
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func read(_ url: URL, session: URLSession, image: Bool) async throws -> Data? {
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url), delegate: NoRedirect())
        defer { bytes.task.cancel() }
        let limit = image ? 2_097_152 : 131_072
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let type = response.mimeType,
              image ? (["image/png", "image/jpeg", "image/webp", "image/gif"].contains(type)
                       && response.expectedContentLength <= limit) : type == "text/html"
        else { return nil }
        var data = Data()
        for try await byte in bytes {
            if data.count == limit { return image ? nil : data }
            data.append(byte)
        }
        return data
    }

    static func metadata(_ html: String, base: URL) -> (title: String?, image: URL?) {
        func capture(_ pattern: String, _ text: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
        }
        let title = capture(#"<title\b[^>]*>([^<]{1,1024})</title>"#, html)
        let tag = capture(#"(<meta\b[^<>]{0,2048}\sproperty\s*=\s*["']og:image["'][^<>]{0,2048}>)"#, html)
        guard let tag, let src = capture(#"\scontent\s*=\s*["']([^"']+)["']"#, tag),
              let resolved = URL(string: src, relativeTo: base)?.absoluteString,
              let url = allowedURL(resolved), url.host?.lowercased() == base.host?.lowercased()
        else { return (title, nil) }
        return (title, url)
    }
}
