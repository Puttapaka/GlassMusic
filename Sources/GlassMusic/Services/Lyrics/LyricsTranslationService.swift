import Foundation

struct LyricsLanguageOption: Identifiable, Hashable, Sendable {
    let code: String
    let name: String

    var id: String { self.code }

    static let supported: [LyricsLanguageOption] = [
        LyricsLanguageOption(code: "en", name: "English"),
        LyricsLanguageOption(code: "es", name: "Spanish"),
        LyricsLanguageOption(code: "fr", name: "French"),
        LyricsLanguageOption(code: "de", name: "German"),
        LyricsLanguageOption(code: "it", name: "Italian"),
        LyricsLanguageOption(code: "pt", name: "Portuguese"),
        LyricsLanguageOption(code: "ja", name: "Japanese"),
        LyricsLanguageOption(code: "ko", name: "Korean"),
        LyricsLanguageOption(code: "zh-CN", name: "Chinese (Simplified)"),
        LyricsLanguageOption(code: "zh-TW", name: "Chinese (Traditional)"),
        LyricsLanguageOption(code: "hi", name: "Hindi"),
        LyricsLanguageOption(code: "te", name: "Telugu"),
        LyricsLanguageOption(code: "ta", name: "Tamil"),
        LyricsLanguageOption(code: "ar", name: "Arabic"),
        LyricsLanguageOption(code: "ru", name: "Russian"),
        LyricsLanguageOption(code: "tr", name: "Turkish"),
        LyricsLanguageOption(code: "vi", name: "Vietnamese"),
        LyricsLanguageOption(code: "th", name: "Thai"),
        LyricsLanguageOption(code: "id", name: "Indonesian"),
    ]
}

struct LyricsEnhancementResult: Sendable {
    let translatedLines: [String]?
    let romanizedLines: [String]?
}

actor LyricsTranslationService {
    static let shared = LyricsTranslationService()

    private var translationCache: [String: [String]] = [:]
    private var romanizationCache: [String: [String]] = [:]

    func translateLines(
        _ lines: [String],
        cacheKey: String,
        targetLanguage: String
    ) async throws -> (translated: [String], romanized: [String]?) {
        let fullKey = "\(cacheKey)|\(targetLanguage)"
        if let cached = self.translationCache[fullKey], cached.count == lines.count {
            return (cached, self.romanizationCache[cacheKey])
        }

        let cleanLines = lines.map { $0.trimmingCharacters(in: .newlines) }
        guard !cleanLines.isEmpty else { return ([], nil) }

        var allTranslated: [String] = []
        var allRomanized: [String] = []
        let batches = Self.makeBatches(cleanLines, maxChars: 1200)

        for batch in batches {
            let markers = (0 ..< max(0, batch.count - 1)).map { "__GLASSMUSIC_LINE_\($0 + 1)__" }
            var combined = ""
            for (idx, line) in batch.enumerated() {
                combined += line
                if idx < markers.count {
                    combined += "\n\(markers[idx])\n"
                }
            }

            let (translatedText, romanizedText) = try await Self.requestGoogleTranslate(
                text: combined,
                targetLanguage: targetLanguage,
                includeTranslation: true,
                includeRomanization: true
            )

            if let splitTranslated = Self.splitByMarkers(translatedText, markers: markers),
               splitTranslated.count == batch.count
            {
                allTranslated.append(contentsOf: splitTranslated)
            } else {
                for line in batch {
                    if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        allTranslated.append("")
                    } else {
                        let single = try await Self.requestGoogleTranslate(
                            text: line,
                            targetLanguage: targetLanguage,
                            includeTranslation: true,
                            includeRomanization: false
                        )
                        allTranslated.append(single.translated)
                    }
                }
            }

            if let romanizedText,
               let splitRomanized = Self.splitByMarkers(romanizedText, markers: markers),
               splitRomanized.count == batch.count
            {
                allRomanized.append(contentsOf: splitRomanized)
            }
        }

        self.translationCache[fullKey] = allTranslated
        let romanizedResult = allRomanized.count == cleanLines.count ? allRomanized : nil
        if let romanizedResult {
            self.romanizationCache[cacheKey] = romanizedResult
        }
        return (allTranslated, romanizedResult)
    }

    func romanizeLines(_ lines: [String], cacheKey: String) async -> [String] {
        if let cached = self.romanizationCache[cacheKey], cached.count == lines.count {
            return cached
        }

        var results = lines
        var nonLatinIndices: [Int] = []
        var nonLatinTexts: [String] = []

        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !Self.isPurelyLatinScript(trimmed) {
                nonLatinIndices.append(index)
                nonLatinTexts.append(trimmed)
            }
        }

        if nonLatinTexts.isEmpty {
            self.romanizationCache[cacheKey] = results
            return results
        }

        let batchSize = 40
        var offset = 0
        while offset < nonLatinTexts.count {
            let end = min(offset + batchSize, nonLatinTexts.count)
            let batch = Array(nonLatinTexts[offset ..< end])
            let joined = batch.joined(separator: "|")

            if let romanizedBatch = try? await Self.requestGoogleRomanization(joined: joined, expectedCount: batch.count) {
                for (i, value) in romanizedBatch.enumerated() {
                    results[nonLatinIndices[offset + i]] = value
                }
            } else {
                for (i, original) in batch.enumerated() {
                    results[nonLatinIndices[offset + i]] = Self.offlineRomanize(original)
                }
            }
            offset = end
        }

        self.romanizationCache[cacheKey] = results
        return results
    }

    // MARK: - Google Translate & Romanization

    private static func requestGoogleTranslate(
        text: String,
        targetLanguage: String,
        includeTranslation: Bool,
        includeRomanization: Bool
    ) async throws -> (translated: String, romanized: String?) {
        guard let url = URL(string: "https://translate.googleapis.com/translate_a/single") else {
            throw URLError(.badURL)
        }

        var params: [URLQueryItem] = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: targetLanguage),
        ]
        if includeTranslation {
            params.append(URLQueryItem(name: "dt", value: "t"))
        }
        if includeRomanization {
            params.append(URLQueryItem(name: "dt", value: "rm"))
        }
        params.append(URLQueryItem(name: "q", value: text))

        var components = URLComponents()
        components.queryItems = params
        let bodyString = components.percentEncodedQuery ?? ""

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = bodyString.data(using: .utf8)
        request.timeoutInterval = 12

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any],
              let segments = root.first as? [Any]
        else {
            throw URLError(.cannotParseResponse)
        }

        var translatedParts: [String] = []
        var romanizedParts: [String] = []

        for item in segments {
            guard let arr = item as? [Any] else { continue }
            if let t = arr.first as? String {
                translatedParts.append(t)
            } else if arr.count >= 3 {
                if let rm = (arr.count > 3 ? arr[3] as? String : nil) ?? (arr[2] as? String), !rm.isEmpty {
                    romanizedParts.append(rm)
                }
            }
        }

        let translated = translatedParts.joined()
        let romanized = romanizedParts.isEmpty ? nil : romanizedParts.joined()
        return (translated, romanized)
    }

    private static func requestGoogleRomanization(joined: String, expectedCount: Int) async throws -> [String] {
        guard let url = URL(string: "https://translate.googleapis.com/translate_a/single") else {
            throw URLError(.badURL)
        }

        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: "la"),
            URLQueryItem(name: "dt", value: "rm"),
            URLQueryItem(name: "q", value: joined),
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = (components.percentEncodedQuery ?? "").data(using: .utf8)
        request.timeoutInterval = 12

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any],
              let segments = root.first as? [Any]
        else {
            throw URLError(.cannotParseResponse)
        }

        let combined = segments.compactMap { item -> String? in
            guard let arr = item as? [Any] else { return nil }
            return (arr.count > 3 ? arr[3] as? String : nil)
                ?? (arr.count > 2 ? arr[2] as? String : nil)
                ?? (arr.first as? String)
        }.joined()

        let normalized = combined.replacingOccurrences(of: #"\s*\|\s*"#, with: "|", options: .regularExpression)
        let parts = normalized.split(separator: "|", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }

        guard parts.count == expectedCount, !parts.contains(where: { $0.isEmpty }) else {
            throw URLError(.cannotParseResponse)
        }
        return parts
    }

    // MARK: - Offline Fallback & Helpers

    static func offlineRomanize(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        if Self.containsCJK(text) && !Self.containsKana(text) {
            CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false)
        } else {
            CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        }
        return String(mutable)
    }

    static func isPurelyLatinScript(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.punctuationCharacters.contains(scalar) {
                continue
            }
            if scalar.value > 0x024F {
                return false
            }
        }
        return true
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00 ... 0x9FFF).contains($0.value) }
    }

    private static func containsKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3040 ... 0x30FF).contains($0.value) }
    }

    private static func makeBatches(_ lines: [String], maxChars: Int) -> [[String]] {
        var batches: [[String]] = []
        var current: [String] = []
        var currentLen = 0
        for line in lines {
            if !current.isEmpty, currentLen + line.count + 32 > maxChars {
                batches.append(current)
                current = []
                currentLen = 0
            }
            current.append(line)
            currentLen += line.count + 32
        }
        if !current.isEmpty {
            batches.append(current)
        }
        return batches
    }

    private static func splitByMarkers(_ text: String, markers: [String]) -> [String]? {
        guard !markers.isEmpty else { return [text.trimmingCharacters(in: .whitespacesAndNewlines)] }
        var remaining = text
        var result: [String] = []
        for marker in markers {
            guard let range = remaining.range(of: marker, options: .caseInsensitive) else {
                return nil
            }
            let part = String(remaining[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(part)
            remaining = String(remaining[range.upperBound...])
        }
        result.append(remaining.trimmingCharacters(in: .whitespacesAndNewlines))
        return result
    }
}
