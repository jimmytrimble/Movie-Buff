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
    /// Some platforms (TikTok especially) also expose the video file itself
    /// via `og:video`, which unlocks full-clip analysis.
    struct LinkPreview {
        let text: String?
        let imageURL: URL?
        /// A direct URL to the post's video file, when the page exposes one.
        /// Best-effort: many platforms only expose an embed page here, which
        /// the downloader's content sniffing rejects.
        let videoURL: URL?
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
        // Platforms write their own description of the image here (Threads/IG
        // generate alt text like "may be an image of 2 people and text that
        // says …") — free, often decisive signal for the extractor.
        if let alt = Self.firstMeta(["og:image:alt", "twitter:image:alt"], in: html) {
            pieces.append("Image description: " + alt)
        }

        let joined = pieces
            .map(Self.decodeEntities)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let imageURL = Self.firstMeta(["og:image", "og:image:url", "twitter:image"], in: html)
            .map(Self.decodeEntities)
            .flatMap(URL.init(string:))
            .flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }

        // When `og:video:type` is present and says the URL is an embed page
        // (text/html), there is no file to download — skip it.
        let videoType = Self.firstMeta(["og:video:type"], in: html)?.lowercased()
        let videoURL = (videoType == nil || videoType?.hasPrefix("video/") == true)
            ? Self.firstMeta(["og:video:secure_url", "og:video:url", "og:video", "twitter:player:stream"], in: html)
                .map(Self.decodeEntities)
                .flatMap(URL.init(string:))
                .flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
            : nil

        if joined.isEmpty && imageURL == nil && videoURL == nil { return nil }
        return LinkPreview(text: joined.isEmpty ? nil : joined, imageURL: imageURL, videoURL: videoURL)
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

    // MARK: - Video download

    /// Separate session for video files: same crawler UA, but a resource
    /// timeout sized for a clip rather than an HTML page — and a hard bound
    /// on how long the user can be kept waiting.
    private static let videoSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpAdditionalHeaders = [
            "User-Agent": "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)"
        ]
        return URLSession(configuration: config)
    }()

    /// Hard cap on a downloaded clip — short social videos fit easily; anything
    /// bigger isn't worth the user's data or the extension's memory budget.
    private static let maxVideoBytes = 25_000_000

    /// Downloads the post's video to a temp file so the whole clip can be
    /// analyzed (frame OCR, subtitles) — size-checked up front via HEAD,
    /// streamed to disk by URLSession itself (no per-byte work that could
    /// occupy the calling thread), and content-sniffed so an embed page
    /// served as "video" is rejected instead of handed to AVFoundation.
    func downloadVideo(from url: URL) async -> URL? {
        guard url.scheme?.lowercased() == "https" else { return nil }

        // Cheap HEAD first: bail before pulling a single body byte when the
        // file is missing, oversized, of unknown size, or not a media file.
        var head = URLRequest(url: url)
        head.httpMethod = "HEAD"
        guard let (_, headResponse) = try? await Self.videoSession.data(for: head),
              let headHTTP = headResponse as? HTTPURLResponse,
              (200..<300).contains(headHTTP.statusCode),
              headHTTP.expectedContentLength > 0,
              headHTTP.expectedContentLength <= Int64(Self.maxVideoBytes) else { return nil }
        if let type = headHTTP.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
           type.hasPrefix("text/") || type.contains("json") || type.contains("mpegurl") {
            return nil
        }

        guard let (tempFile, response) = try? await Self.videoSession.download(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }

        // Re-verify what actually arrived: size within the cap, and a real
        // MP4/QuickTime container at the front.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: tempFile.path),
              let size = attributes[.size] as? Int,
              size > 12, size <= Self.maxVideoBytes,
              let handle = try? FileHandle(forReadingFrom: tempFile) else {
            try? FileManager.default.removeItem(at: tempFile)
            return nil
        }
        let header = (try? handle.read(upToCount: 12)) ?? Data()
        try? handle.close()
        guard Self.looksLikeMP4(header) else {
            try? FileManager.default.removeItem(at: tempFile)
            return nil
        }

        // URLSession deletes its temp file when this call returns; move it
        // somewhere ours.
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        guard (try? FileManager.default.moveItem(at: tempFile, to: dest)) != nil else {
            try? FileManager.default.removeItem(at: tempFile)
            return nil
        }
        return dest
    }

    /// MP4/QuickTime files start with a box whose type sits at bytes 4–7.
    private static func looksLikeMP4(_ header: Data) -> Bool {
        guard header.count >= 12 else { return false }
        let marker = header.subdata(in: 4..<8)
        let knownBoxes: Set<Data> = [
            Data("ftyp".utf8), Data("moov".utf8), Data("mdat".utf8),
            Data("wide".utf8), Data("free".utf8)
        ]
        return knownBoxes.contains(marker)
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
    /// for the grounding check downstream. Shared with CharacterClueResolver
    /// (Wikipedia snippets use the same entities).
    static func decodeEntities(_ string: String) -> String {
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
