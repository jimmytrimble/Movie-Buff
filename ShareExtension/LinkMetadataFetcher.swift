import Foundation

/// Fetches a shared link's social-preview metadata (OpenGraph / Twitter card
/// tags) so the extension has the post's actual caption even when the host app
/// only hands us a URL — which is what Threads, X, and Instagram usually share.
/// Those platforms embed the post text in `og:description` for link previews.
struct LinkMetadataFetcher {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 15
        config.httpAdditionalHeaders = [
            // Social platforms serve their OpenGraph tags to link-preview agents;
            // a plain in-app UA often gets a JS shell with no meta tags instead.
            "User-Agent": "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)",
            "Accept": "text/html,application/xhtml+xml"
        ]
        return URLSession(configuration: config)
    }()

    /// What a shared link's social preview exposes: the caption text and, for
    /// video posts, the `og:image` — which platforms set to a frame of the
    /// video. That still is what lets the server identify an unnamed show.
    struct LinkPreview {
        let text: String?
        let imageURL: URL?
    }

    /// The page's preview metadata, or nil when unreachable or the page
    /// exposes nothing useful.
    func preview(for url: URL) async -> LinkPreview? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }
        guard let (data, response) = try? await Self.session.data(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return nil
        }

        // Meta tags live in <head>; half a megabyte is more than enough.
        let html = String(decoding: data.prefix(512_000), as: UTF8.self)

        var pieces: [String] = []
        if let title = Self.firstMeta(["og:title", "twitter:title"], in: html) {
            pieces.append(title)
        }
        if let description = Self.firstMeta(["og:description", "twitter:description", "description"], in: html) {
            pieces.append(description)
        }
        if pieces.isEmpty, let title = Self.titleTag(in: html) {
            pieces.append(title)
        }

        let joined = pieces
            .map(Self.decodeEntities)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let imageURL = Self.firstMeta(["og:image", "og:image:url", "twitter:image"], in: html)
            .map(Self.decodeEntities)
            .flatMap(URL.init(string:))
            .flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }

        if joined.isEmpty && imageURL == nil { return nil }
        return LinkPreview(text: joined.isEmpty ? nil : joined, imageURL: imageURL)
    }

    /// Downloads a preview image (the post's video still), capped at 8 MB so a
    /// hostile page can't balloon the extension's memory.
    func imageData(from url: URL) async -> Data? {
        guard url.scheme?.lowercased() == "https",
              let (data, response) = try? await Self.session.data(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty, data.count <= 8_000_000 else {
            return nil
        }
        return data
    }

    // MARK: - HTML scraping

    private static func firstMeta(_ keys: [String], in html: String) -> String? {
        for key in keys {
            if let value = metaContent(key, in: html), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// Matches `<meta property="og:x" content="…">` with the attributes in
    /// either order, single or double quotes.
    private static func metaContent(_ key: String, in html: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: key)
        let patterns = [
            "<meta[^>]+(?:property|name)\\s*=\\s*[\"']\(escaped)[\"'][^>]*?content\\s*=\\s*[\"'](.*?)[\"']",
            "<meta[^>]+content\\s*=\\s*[\"'](.*?)[\"'][^>]*?(?:property|name)\\s*=\\s*[\"']\(escaped)[\"']"
        ]
        for pattern in patterns {
            if let value = firstCapture(pattern, in: html) {
                return value
            }
        }
        return nil
    }

    private static func titleTag(in html: String) -> String? {
        firstCapture("<title[^>]*>(.*?)</title>", in: html)
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let captured = Range(match.range(at: 1), in: text) else { return nil }
        let value = String(text[captured]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Decodes the entities social sites actually emit in meta content:
    /// any numeric form (`&#064;`, `&#x2022;`) plus the common named ones.
    /// Threads encodes "@" and "•" numerically, so generic decoding matters
    /// for the grounding check downstream.
    private static func decodeEntities(_ string: String) -> String {
        var out = string

        if let regex = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]{1,6}|[0-9]{1,7});") {
            let matches = regex.matches(in: out, range: NSRange(out.startIndex..., in: out))
            for match in matches.reversed() {
                guard let whole = Range(match.range, in: out),
                      let digits = Range(match.range(at: 1), in: out) else { continue }
                let token = String(out[digits])
                let value = token.hasPrefix("x") || token.hasPrefix("X")
                    ? UInt32(token.dropFirst(), radix: 16)
                    : UInt32(token)
                if let value, value >= 0x20, let scalar = Unicode.Scalar(value) {
                    out.replaceSubrange(whole, with: String(Character(scalar)))
                }
            }
        }

        let replacements: [(String, String)] = [
            ("&quot;", "\""), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"),
            ("&nbsp;", " "), ("&mldr;", "…"), ("&hellip;", "…"), ("&amp;", "&")
        ]
        for (entity, plain) in replacements {
            out = out.replacingOccurrences(of: entity, with: plain)
        }
        return out
    }
}
