import Foundation
import UIKit

struct VoiceCommandOutcome {
    let handled: Bool
    let replyText: String
}

enum VoiceCommandEngine {

    private struct ResolvedVideo {
        let videoId: String
        let title: String
    }

    static func tryExecute(text: String, musicTarget: MusicAppTarget) async -> VoiceCommandOutcome? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // 1. Direct PlayBg Browser / YouTube launch
        if lower == "mở playbg" || lower == "mở playbg browser" || lower == "mở trình duyệt playbg" {
            let opened = await openURLString("playbg://open?url=https%3A%2F%2Fm.youtube.com&autoplay=0")
            return VoiceCommandOutcome(
                handled: true,
                replyText: opened
                    ? "Đã mở PlayBg Browser cho bạn."
                    : "Chưa thấy ứng dụng PlayBg Browser trên iPhone. Hãy cài PlayBg Browser để mở phát nhạc nền tắt màn hình nhé."
            )
        }

        // 2. Maps / Directions command
        let mapPrefixes = ["chỉ đường đến ", "chỉ đường tới ", "đường đi đến ", "đường đi ", "tìm đường đến ", "tìm đường "]
        for prefix in mapPrefixes {
            if lower.hasPrefix(prefix) {
                let place = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !place.isEmpty {
                    let encoded = place.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? place
                    let gmaps = await openURLString("comgooglemaps://?daddr=\(encoded)&directionsmode=driving")
                    if !gmaps {
                        _ = await openURLString("https://maps.apple.com/?daddr=\(encoded)")
                    }
                    return VoiceCommandOutcome(handled: true, replyText: "Đang mở bản đồ chỉ đường tới \(place).")
                }
            }
        }

        // 3. Web search command
        let searchPrefixes = ["tìm kiếm trên google ", "tìm google ", "tra google ", "tìm kiếm ", "search "]
        for prefix in searchPrefixes {
            if lower.hasPrefix(prefix) {
                let query = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !query.isEmpty {
                    let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
                    let targetURL = "https://www.google.com/search?q=\(encoded)"
                    let openedPlayBg = await openInPlayBg(targetURL: targetURL, autoPlay: false)
                    if !openedPlayBg {
                        _ = await openURLString(targetURL)
                    }
                    return VoiceCommandOutcome(handled: true, replyText: "Đang tìm kiếm \"\(query)\" cho bạn.")
                }
            }
        }

        // 4. Music / Lyric Video / Karaoke command
        guard let parsed = parseMusicRequest(trimmed) else {
            return nil
        }

        return await executeMusicCommand(
            query: parsed.query,
            wantsLyrics: parsed.wantsLyrics,
            wantsKaraoke: parsed.wantsKaraoke,
            musicTarget: musicTarget
        )
    }

    private struct ParsedMusic {
        let query: String
        let wantsLyrics: Bool
        let wantsKaraoke: Bool
    }

    private static func parseMusicRequest(_ raw: String) -> ParsedMusic? {
        let lower = raw.lowercased()
            .replacingOccurrences(of: "làm ơn ", with: "")
            .replacingOccurrences(of: "giúp tôi ", with: "")
            .replacingOccurrences(of: "giúp mình ", with: "")
            .replacingOccurrences(of: "cho tôi ", with: "")
            .replacingOccurrences(of: "cho mình ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let triggers = [
            "mở nhạc ", "phát nhạc ", "bật nhạc ", "nghe nhạc ",
            "mở bài hát ", "phát bài hát ", "bật bài hát ", "nghe bài hát ",
            "mở bài ", "phát bài ", "bật bài ", "nghe bài ",
            "mở video ", "phát video ", "xem video ", "bật video ",
            "mở mv ", "xem mv ", "phát mv ",
            "hát karaoke bài ", "hát karaoke ", "mở karaoke ", "karaoke ",
            "play song ", "play music ", "play video ", "play "
        ]

        var extracted: String?
        var isKaraokeTrigger = false
        for trigger in triggers {
            if lower.hasPrefix(trigger) {
                extracted = String(lower.dropFirst(trigger.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if trigger.contains("karaoke") { isKaraokeTrigger = true }
                break
            }
        }

        // Also catch phrases like "mở ... trên youtube" or "phát ... có lời"
        if extracted == nil {
            if (lower.hasPrefix("mở ") || lower.hasPrefix("phát ") || lower.hasPrefix("bật ")) &&
                (lower.contains("có lời") || lower.contains("kèm lời") || lower.contains("lyric") || lower.contains("karaoke") || lower.contains("nhạc") || lower.contains("youtube") || lower.contains("playbg")) {
                if let firstSpace = lower.firstIndex(of: " ") {
                    extracted = String(lower[lower.index(after: firstSpace)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        guard var query = extracted, !query.isEmpty else { return nil }

        let wantsKaraoke = isKaraokeTrigger || query.contains("karaoke")
        let wantsLyrics = query.contains("có lời") || query.contains("kèm lời") || query.contains("lời bài hát") || query.contains("lyric")

        let cleanupPhrases = [
            "trên playbg browser", "trên playbg", "bằng playbg browser", "bằng playbg",
            "trên youtube", "ở youtube", "bằng youtube", "trên spotify", "trên zing mp3",
            "có lời bài hát", "kèm lời bài hát", "có lời", "kèm lời", "lyrics", "lyric",
            "nhé", "nha", "đi", "giúp mình", "giúp tôi"
        ]
        for phrase in cleanupPhrases {
            query = query.replacingOccurrences(of: phrase, with: " ")
        }
        while query.contains("  ") {
            query = query.replacingOccurrences(of: "  ", with: " ")
        }
        query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }

        return ParsedMusic(query: query, wantsLyrics: wantsLyrics, wantsKaraoke: wantsKaraoke)
    }

    private static func executeMusicCommand(
        query: String,
        wantsLyrics: Bool,
        wantsKaraoke: Bool,
        musicTarget: MusicAppTarget
    ) async -> VoiceCommandOutcome {
        var searchQuery = query
        if wantsKaraoke && !searchQuery.lowercased().contains("karaoke") {
            searchQuery += " karaoke"
        } else if wantsLyrics && !searchQuery.lowercased().contains("lyric") {
            searchQuery += " lyrics lời bài hát"
        }

        let resolved = await resolveTopYouTubeVideo(query: searchQuery)
        let encodedQuery = searchQuery.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? searchQuery
        let webWatchURL: String
        let displayTitle: String

        if let video = resolved {
            webWatchURL = "https://m.youtube.com/watch?v=\(video.videoId)"
            displayTitle = video.title
        } else {
            webWatchURL = "https://m.youtube.com/results?search_query=\(encodedQuery)"
            displayTitle = query
        }

        let kindLabel: String
        if wantsKaraoke {
            kindLabel = "Karaoke"
        } else if wantsLyrics {
            kindLabel = "video có lời"
        } else {
            kindLabel = "nhạc"
        }

        switch musicTarget {
        case .playbgBrowser, .auto:
            if await openInPlayBg(targetURL: webWatchURL, autoPlay: true) {
                return VoiceCommandOutcome(
                    handled: true,
                    replyText: "Đang mở \(kindLabel) \"\(displayTitle)\" trong PlayBg Browser để bạn nghe nền kể cả khi tắt màn hình."
                )
            }
            // Fallback to YouTube app or Safari if PlayBg Browser isn't installed
            if let video = resolved, await openURLString("youtube://watch?v=\(video.videoId)") {
                return VoiceCommandOutcome(
                    handled: true,
                    replyText: "Chưa thấy PlayBg Browser trên máy nên mình đã mở \"\(displayTitle)\" trên YouTube."
                )
            }
            _ = await openURLString(webWatchURL)
            return VoiceCommandOutcome(
                handled: true,
                replyText: "Đang mở \"\(displayTitle)\" trên trình duyệt."
            )

        case .youtube:
            if let video = resolved {
                if await openURLString("youtube://watch?v=\(video.videoId)") {
                    return VoiceCommandOutcome(handled: true, replyText: "Đang mở \"\(displayTitle)\" trên YouTube.")
                }
            }
            _ = await openURLString(webWatchURL)
            return VoiceCommandOutcome(handled: true, replyText: "Đang mở \"\(displayTitle)\" trên YouTube.")

        case .youtubeMusic:
            let ytmURL = "https://music.youtube.com/search?q=\(encodedQuery)"
            if let video = resolved, await openURLString("youtubemusic://watch?v=\(video.videoId)") {
                return VoiceCommandOutcome(handled: true, replyText: "Đang mở \"\(displayTitle)\" trên YouTube Music.")
            }
            _ = await openURLString(ytmURL)
            return VoiceCommandOutcome(handled: true, replyText: "Đang mở \"\(query)\" trên YouTube Music.")

        case .spotify:
            let spotQuery = query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? query
            if await openURLString("spotify:search:\(spotQuery)") {
                return VoiceCommandOutcome(handled: true, replyText: "Đang tìm và mở \"\(query)\" trên Spotify.")
            }
            _ = await openURLString("https://open.spotify.com/search/\(spotQuery)")
            return VoiceCommandOutcome(handled: true, replyText: "Đang mở \"\(query)\" trên Spotify.")

        case .zingMp3:
            let zingURL = "https://zingmp3.vn/tim-kiem/tat-ca?q=\(encodedQuery)"
            _ = await openURLString(zingURL)
            return VoiceCommandOutcome(handled: true, replyText: "Đang tìm \"\(query)\" trên Zing MP3.")
        }
    }

    private static func openInPlayBg(targetURL: String, autoPlay: Bool) async -> Bool {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=?+#")
        let encoded = targetURL.addingPercentEncoding(withAllowedCharacters: allowed) ?? targetURL
        let deepLink = "playbg://open?url=\(encoded)&autoplay=\(autoPlay ? "1" : "0")"
        return await openURLString(deepLink)
    }

    @MainActor
    private static func openURLString(_ urlString: String) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        if url.scheme == "playbg" || url.scheme == "youtube" || url.scheme == "youtubemusic" || url.scheme == "spotify" || url.scheme == "comgooglemaps" {
            guard UIApplication.shared.canOpenURL(url) else { return false }
        }
        return await withCheckedContinuation { continuation in
            UIApplication.shared.open(url, options: [:]) { success in
                continuation.resume(returning: success)
            }
        }
    }

    private static func resolveTopYouTubeVideo(query: String) async -> ResolvedVideo? {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/search?prettyPrint=false") else {
            return nil
        }

        let payload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB",
                    "clientVersion": "2.20260101.00.00",
                    "hl": "vi",
                    "gl": "VN"
                ]
            ],
            "query": query
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        guard let result = try? await URLSession.shared.data(for: request),
              let http = result.1 as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: result.0) else {
            return nil
        }

        return findFirstVideoRenderer(in: json)
    }

    private static func findFirstVideoRenderer(in node: Any) -> ResolvedVideo? {
        if let dict = node as? [String: Any] {
            if let vr = dict["videoRenderer"] as? [String: Any],
               let videoId = vr["videoId"] as? String,
               videoId.count == 11 {
                var title = ""
                if let titleObj = vr["title"] as? [String: Any],
                   let runs = titleObj["runs"] as? [[String: Any]] {
                    title = runs.compactMap { $0["text"] as? String }.joined()
                }
                return ResolvedVideo(videoId: videoId, title: title.isEmpty ? "Video YouTube" : title)
            }
            for value in dict.values {
                if let found = findFirstVideoRenderer(in: value) {
                    return found
                }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findFirstVideoRenderer(in: item) {
                    return found
                }
            }
        }
        return nil
    }
}
