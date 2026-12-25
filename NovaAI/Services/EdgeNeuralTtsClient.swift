import Foundation

/// Trình tổng hợp giọng nói Neural tự nhiên (Microsoft Edge Read Aloud):
/// - Tiếng Việt: vi-VN-HoaiMyNeural (Giọng nữ miền Bắc chuẩn Hà Nội, ấm áp, truyền cảm)
/// - Tiếng Anh: en-US-AriaNeural (Giọng nữ tự nhiên)
actor EdgeNeuralTtsClient {
    static let shared = EdgeNeuralTtsClient()

    private let trustedClientToken = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
    private let chromiumFullVersion = "143.0.3650.75"
    private let chromiumMajorVersion = "143"
    private var secMsGecVersion: String { "2-\(chromiumFullVersion)" }
    private var wssBase: String {
        "wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1?TrustedClientToken=\(trustedClientToken)"
    }

    static let voiceViNorthFemale = "Microsoft Server Speech Text to Speech Voice (vi-VN, HoaiMyNeural)"
    static let voiceEnFemale = "Microsoft Server Speech Text to Speech Voice (en-US, AriaNeural)"

    private let winEpochSeconds: Double = 11644473600.0
    private var clockSkewSeconds: Double = 0.0

    private let sha256Initial: [UInt32] = [
        0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
        0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19
    ]

    private let sha256State: [UInt32] = [
        0xFD9FBEA2, 0x91243CE7, 0xBE499094, 0xCD2E1E0A,
        0x6C006F49, 0x04BD35AB, 0xFEB0A7E4, 0x03EFFBD2
    ]

    private let sha256Schedule: [UInt32] = [
        0xEB24BF9E, 0x1558691F, 0xA0C09EE2, 0x0CFA32BA,
        0xA622EE8C, 0xD1DD9491, 0xC0DD25A0, 0xF9E70AB6,
        0xF0C31573, 0x7058CE4E, 0x7188E606, 0x00E5AB33,
        0xD258B060, 0x72766564
    ]

    private let sha256K: [UInt32] = [
        0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5,
        0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
        0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3,
        0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
        0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC,
        0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
        0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7,
        0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
        0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13,
        0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
        0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3,
        0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
        0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5,
        0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
        0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208,
        0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2
    ]

    private let sha256Adjustment: UInt32 = 0xC9DC06A7
    private let sha256Sigma0Adj: UInt32 = 0x059C0B80
    private let sha256Sigma1Adj: UInt32 = 0x000B92C0

    private let cs64Coeffs: [(UInt32, UInt32)] = [
        (0xE82E91B1, 0xB32700D0),
        (0x44DE24C6, 0x88DFF51D),
        (0x3BEB65BC, 0x29514038),
        (0xC89C5933, 0xB328CBDF),
        (0x8D1EC211, 0xD405B4D5),
        (0x314EF5D5, 0x26E55F3C),
        (0xE92491B1, 0x607801C6),
        (0xF0A5B9D5, 0x82B2C1FB),
        (0x06064CF3, 0xFA51A3DA),
        (0xDA79FA60, 0x207CC464),
        (0xBED20560, 0x3C3C74F3),
        (0x89F9C9F8, 0xD2D14B61),
        (0x35FA38C6, 0xBB04A2C1),
        (0xCB49E3C6, 0xC5626167)
    ]
    private let cs64Factor: UInt32 = 0x82893933
    private let cs64Adj0: UInt32 = 0xF2F90B1A
    private let cs64Adj1: UInt32 = 0x0B1A0000

    func synthesize(
        text: String,
        isVietnamese: Bool,
        rate: Float,
        pitch: Float
    ) async -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let voice = isVietnamese ? Self.voiceViNorthFemale : Self.voiceEnFemale
        if let first = await synthesizeOnce(text: trimmed, voice: voice, rate: rate, pitch: pitch) {
            return first
        }
        if Task.isCancelled { return nil }
        return await synthesizeOnce(text: trimmed, voice: voice, rate: rate, pitch: pitch)
    }

    private func synthesizeOnce(
        text: String,
        voice: String,
        rate: Float,
        pitch: Float
    ) async -> Data? {
        let connId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let reqId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let gec = generateSecMsGecV2()
        let urlStr = "\(wssBase)&ConnectionId=\(connId)&Sec-MS-GEC=\(gec)&Sec-MS-GEC-Version=\(secMsGecVersion)"
        guard let url = URL(string: urlStr) else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("no-cache", forHTTPHeaderField: "Pragma")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.setValue("chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold", forHTTPHeaderField: "Origin")
        req.setValue(
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(chromiumMajorVersion).0.0.0 Safari/537.36 Edg/\(chromiumMajorVersion).0.0.0",
            forHTTPHeaderField: "User-Agent"
        )
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("muid=\(generateMuid());", forHTTPHeaderField: "Cookie")

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 15
        let session = URLSession(configuration: cfg)
        let ws = session.webSocketTask(with: req)
        ws.resume()

        defer {
            ws.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }

        let ts = jsDateString()
        let configMsg = "X-Timestamp:\(ts)\r\n" +
            "Content-Type:application/json; charset=utf-8\r\n" +
            "Path:speech.config\r\n\r\n" +
            "{\"context\":{\"synthesis\":{\"audio\":{\"metadataoptions\":{" +
            "\"sentenceBoundaryEnabled\":\"true\",\"wordBoundaryEnabled\":\"false\"" +
            "},\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"}}}}\r\n"

        let clampedRate = max(0.65, min(1.8, rate))
        let ratePct = Int(((clampedRate - 1.0) * 100.0).rounded())
        let rateStr = ratePct >= 0 ? "+\(ratePct)%" : "\(ratePct)%"
        let clampedPitch = max(0.75, min(1.35, pitch))
        let pitchHz = Int(((clampedPitch - 1.0) * 30.0).rounded())
        let pitchStr = pitchHz >= 0 ? "+\(pitchHz)Hz" : "\(pitchHz)Hz"

        let escaped = escapeXml(text)
        let ssml = "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'>" +
            "<voice name='\(voice)'>" +
            "<prosody pitch='\(pitchStr)' rate='\(rateStr)' volume='+0%'>\(escaped)</prosody>" +
            "</voice></speak>"

        let ssmlMsg = "X-RequestId:\(reqId)\r\n" +
            "Content-Type:application/ssml+xml\r\n" +
            "X-Timestamp:\(ts)Z\r\n" +
            "Path:ssml\r\n\r\n" +
            ssml

        do {
            try await ws.send(.string(configMsg))
            try await ws.send(.string(ssmlMsg))

            var audioData = Data()
            while !Task.isCancelled {
                let msg = try await ws.receive()
                switch msg {
                case .string(let txt):
                    if txt.contains("Path:turn.end") {
                        return audioData.count > 256 ? audioData : nil
                    }
                case .data(let raw):
                    if raw.count >= 2 {
                        let headerLen = (Int(raw[0]) << 8) | Int(raw[1])
                        let payloadStart = 2 + headerLen
                        if payloadStart <= raw.count {
                            let headerSlice = raw.subdata(in: 2..<payloadStart)
                            if let headerStr = String(data: headerSlice, encoding: .utf8),
                               headerStr.contains("Path:audio"),
                               payloadStart < raw.count {
                                audioData.append(raw.subdata(in: payloadStart..<raw.count))
                            }
                        }
                    }
                @unknown default:
                    break
                }
            }
            return nil
        } catch {
            if let http = ws.response as? HTTPURLResponse,
               let dateHeader = http.value(forHTTPHeaderField: "Date") {
                adjustClockSkewFromHttpDate(dateHeader)
            }
            return nil
        }
    }

    private func adjustClockSkewFromHttpDate(_ dateHeader: String) {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(abbreviation: "GMT")
        fmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let serverDate = fmt.date(from: dateHeader) {
            clockSkewSeconds = serverDate.timeIntervalSince1970 - Date().timeIntervalSince1970
        }
    }

    private func generateMuid() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { bytes[i] = UInt8.random(in: 0...255) }
        return bytes.map { String(format: "%02X", $0) }.joined()
    }

    private func jsDateString() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(abbreviation: "UTC")
        fmt.dateFormat = "EEE MMM dd yyyy HH:mm:ss"
        return "\(fmt.string(from: Date())) GMT+0000 (Coordinated Universal Time)"
    }

    private func escapeXml(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count + 16)
        for ch in input {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.append(ch)
            }
        }
        return out
    }

    // MARK: - Sec-MS-GEC v2 Token Generator

    private func generateSecMsGecV2() -> String {
        var ticks = floor(Date().timeIntervalSince1970 + clockSkewSeconds) + winEpochSeconds
        ticks -= ticks.truncatingRemainder(dividingBy: 300.0)
        let ticksInt = UInt64(ticks) * 10_000_000
        let rawStr = "\(ticksInt)\(trustedClientToken)"
        let data = Array(rawStr.utf8)
        let digest = sha256Digest(data)
        let (cs0, cs1) = cs64Digest(data, digest)
        var csBytes = [UInt8](repeating: 0, count: 8)
        csBytes[0] = UInt8(cs0 & 0xFF)
        csBytes[1] = UInt8((cs0 >> 8) & 0xFF)
        csBytes[2] = UInt8((cs0 >> 16) & 0xFF)
        csBytes[3] = UInt8((cs0 >> 24) & 0xFF)
        csBytes[4] = UInt8(cs1 & 0xFF)
        csBytes[5] = UInt8((cs1 >> 8) & 0xFF)
        csBytes[6] = UInt8((cs1 >> 16) & 0xFF)
        csBytes[7] = UInt8((cs1 >> 24) & 0xFF)
        let csHex = csBytes.map { String(format: "%02X", $0) }.joined()
        let shaHex = digest.map { String(format: "%02X", $0) }.joined()
        return "\(csHex)-\(shaHex)"
    }

    private func rol16(_ v: UInt32) -> UInt32 { (v << 16) | (v >> 16) }
    private func rotr(_ v: UInt32, _ n: UInt32) -> UInt32 { (v >> n) | (v << (32 - n)) }
    private func sigma0(_ v: UInt32) -> UInt32 { rotr(v, 7) ^ rotr(v, 18) ^ (v >> 3) }
    private func sigma1(_ v: UInt32) -> UInt32 { rotr(v, 17) ^ rotr(v, 19) ^ (v >> 10) }

    private func sha256Rounds(_ state: [UInt32], _ w: [UInt32], firstRound: Int = 0) -> [UInt32] {
        var a = state[0], b = state[1], c = state[2], d = state[3]
        var e = state[4], f = state[5], g = state[6], h = state[7]
        for i in firstRound..<64 {
            let kVal = (firstRound == 14 && i == 14) ? sha256Adjustment : sha256K[i]
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = g ^ (e & (f ^ g))
            let t1 = h &+ s1 &+ ch &+ kVal &+ w[i]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) | (c & (a | b))
            let t2 = s0 &+ maj
            h = g; g = f; f = e; e = d &+ t1
            d = c; c = b; b = a; a = t1 &+ t2
        }
        return [a, b, c, d, e, f, g, h]
    }

    private func expandSchedule(_ w: inout [UInt32], firstWord: Int = 16) {
        for i in firstWord..<64 {
            w[i] = sigma1(w[i - 2]) &+ w[i - 7] &+ sigma0(w[i - 15]) &+ w[i - 16]
        }
    }

    private func sha256Init(_ data7: [UInt8]) -> [UInt32] {
        var w = [UInt32](repeating: 0, count: 64)
        w[14] = (UInt32(data7[0]) << 16) | (UInt32(data7[1]) << 8) | UInt32(data7[2])
        w[15] = (UInt32(data7[3]) << 24) | (UInt32(data7[4]) << 16) | (UInt32(data7[5]) << 8) | UInt32(data7[6])
        for i in 16..<30 {
            var v = sha256Schedule[i - 16]
            if i - 2 >= 14 {
                v = v &+ (i == 16 ? (sigma1(w[i - 2]) ^ sha256Sigma1Adj) : sigma1(w[i - 2]))
            }
            if i - 7 >= 14 { v = v &+ w[i - 7] }
            if i - 15 >= 14 {
                v = v &+ (i == 29 ? (sigma0(w[i - 15]) ^ sha256Sigma0Adj) : sigma0(w[i - 15]))
            }
            w[i] = v
        }
        w[30] = sigma1(w[28]) &+ w[23] &+ sigma0(w[15]) &+ w[14] &+ sha256Adjustment &- sha256K[14]
        expandSchedule(&w, firstWord: 31)
        let working = sha256Rounds(sha256State, w, firstRound: 14)
        return (0..<8).map { sha256Initial[$0] &+ working[$0] }
    }

    private func sha256Digest(_ data: [UInt8]) -> [UInt8] {
        let totalLen = 57 + data.count
        let padZeros = ((55 - totalLen) % 64 + 64) % 64
        var padded = Array(data[7...])
        padded.append(0x80)
        if padZeros > 0 { padded.append(contentsOf: repeatElement(UInt8(0), count: padZeros)) }
        let bitLen = UInt64(totalLen) * 8
        for shift in stride(from: 56, through: 0, by: -8) {
            padded.append(UInt8((bitLen >> shift) & 0xFF))
        }

        var state = sha256Init(Array(data[0..<7]))
        var w = [UInt32](repeating: 0, count: 64)
        var offset = 0
        while offset < padded.count {
            for i in 0..<16 {
                let b = offset + i * 4
                w[i] = (UInt32(padded[b]) << 24) |
                    (UInt32(padded[b + 1]) << 16) |
                    (UInt32(padded[b + 2]) << 8) |
                    UInt32(padded[b + 3])
            }
            expandSchedule(&w, firstWord: 16)
            let working = sha256Rounds(state, w, firstRound: 0)
            state = (0..<8).map { state[$0] &+ working[$0] }
            offset += 64
        }

        var out = [UInt8]()
        out.reserveCapacity(32)
        for v in state {
            out.append(UInt8((v >> 24) & 0xFF))
            out.append(UInt8((v >> 16) & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8(v & 0xFF))
        }
        return out
    }

    private func cs64Digest(_ data: [UInt8], _ digest: [UInt8]) -> (UInt32, UInt32) {
        let keyA = (UInt32(digest[0]) | (UInt32(digest[1]) << 8) | (UInt32(digest[2]) << 16) | (UInt32(digest[3]) << 24)) | 1
        let keyB = (UInt32(digest[4]) | (UInt32(digest[5]) << 8) | (UInt32(digest[6]) << 16) | (UInt32(digest[7]) << 24)) | 1
        let f0 = keyA &* cs64Factor
        let f1 = keyB &* cs64Factor

        var terms = [UInt32]()
        var offsets = [UInt32]()
        for (idx, pair) in cs64Coeffs.enumerated() {
            terms.append(pair.0 &* (idx % 2 == 0 ? f0 : f1))
            offsets.append(pair.1)
        }

        var prefixed = [UInt8(0)] + data
        let padLen = (4 - (prefixed.count % 4)) % 4
        if padLen > 0 { prefixed.append(contentsOf: repeatElement(UInt8(0), count: padLen)) }
        let wordCount = prefixed.count / 4
        let evenWords = wordCount % 2 == 1 ? wordCount + 1 : wordCount
        for idx in 0..<evenWords {
            let word: UInt32
            if idx < wordCount {
                let b = idx * 4
                word = UInt32(prefixed[b]) | (UInt32(prefixed[b + 1]) << 8) | (UInt32(prefixed[b + 2]) << 16) | (UInt32(prefixed[b + 3]) << 24)
            } else {
                word = 0
            }
            var term = word &* (idx % 2 == 0 ? keyA : keyB)
            var offset = rol16(word) &* (idx % 2 == 0 ? 0xEF0569FB : 0xC31713DB)
            if idx == 0 {
                term = term &+ (cs64Adj0 &* f0)
                offset = offset &+ cs64Adj1
            }
            terms.append(term)
            offsets.append(offset)
        }

        var swapAcc: UInt32 = 0
        var swapLast: UInt32 = 0
        var state: UInt32 = 0
        var acc: UInt32 = 0
        var i = 0
        while i < terms.count {
            let x = terms[i]
            let y = terms[i + 1]
            var t = rol16(offsets[i] &+ x)
            var q = t &* 0x76F50F34
            swapAcc = swapAcc &+ (rol16(q) &* 0xC3EFEA97 &+ q)
            t = rol16(offsets[i + 1] &+ y)
            q = t &* 0x1881CE3C
            swapLast = rol16(q) &* 0x35BD1EC9 &+ q
            swapAcc = swapAcc &+ swapLast

            state = state &* keyA &+ x
            state = rol16(state) &* 0xCF98B111
            state = rol16(state) &* 0x87085B9F
            state = rol16(state) &* 0x12CEB96D
            state = rol16(state) &* 0x257E1D83
            acc = acc &+ state
            t = state &* keyB &+ y
            t = rol16(t) &* 0xA27416F5
            t = rol16(t) &* 0xD38396FF
            state = rol16(rol16(t) &* 0x7C932B89) &* 0xBFA49F69
            acc = acc &+ state
            i += 2
        }
        return (swapLast ^ state, swapAcc ^ acc)
    }
}
