import Foundation

/// On-device smart/fuzzy Arabic + Franco-Arabic + English song search assistant.
/// Fixes literal-matching weaknesses via:
/// - Arabic character & typo normalization (hamza, ta marbuta, ya, stretched letters, filler words)
/// - Popular Arabic <-> English/Franco singer name dictionary
/// - Damerau-Levenshtein edit similarity + consonant-skeleton phonetic similarity
/// - Smart query expansion for Albumaty's literal `search.php` endpoint
enum SmartSongSearch {
    /// Bidirectional Egyptian/Arabic singer aliases (Arabic <-> Latin/Franco).
    private static let artistAliases: [(arabic: String, latin: [String])] = [
        ("عمرو دياب", ["amr diab", "amro diab", "amr dyab", "amrdiab"]),
        ("ويجز", ["wegz", "wigz", "wegez"]),
        ("تامر حسني", ["tamer hosny", "tamer hosni", "tamerhusny"]),
        ("شيرين", ["sherine", "shereen", "shirin", "sherine abdel wahab"]),
        ("كايروكي", ["cairokee", "cairoki", "kairoki"]),
        ("حماقي", ["hamaki", "mohamed hamaki", "hamaky"]),
        ("أحمد سعد", ["ahmed saad", "ahmad saad", "ahmed sa3d"]),
        ("مروان بابلو", ["marwan pablo", "pablo"]),
        ("عفروتو", ["afroto", "afrotto"]),
        ("توليت", ["tul8te", "toul8te", "toolete", "tul8t"]),
        ("تامر عاشور", ["tamer ashour", "tamer ashor"]),
        ("رامي صبري", ["ramy sabry", "rami sabri"]),
        ("بهاء سلطان", ["bahaa sultan", "baha sultan"]),
        ("محمد رمضان", ["mohamed ramadan", "muhammad ramadan"]),
        ("إليسا", ["elissa", "elisa"]),
        ("نانسي عجرم", ["nancy ajram", "nancy"]),
        ("حسين الجسمي", ["hussain al jassmi", "hussein el gassmy", "al jassmi", "el gasmy"]),
        ("أنغام", ["angham"]),
        ("أصالة", ["assala", "asala"]),
        ("محمد منير", ["mohamed mounir", "mounir", "munir"]),
        ("فيروز", ["fairouz", "fayrouz", "fairuz"]),
        ("ام كلثوم", ["umm kulthum", "om kalthoum", "om kolthoum"]),
        ("عبد الحليم حافظ", ["abdel halim", "abdel halim hafez"]),
        ("حسن شاكوش", ["hassan shakosh", "shakosh"]),
        ("عمر كمال", ["omar kamal"]),
        ("عصام صاصا", ["essam sasa", "esam sasa"]),
        ("مسلم", ["muslim", "moslem"]),
        ("أحمد كامل", ["ahmed kamel", "ahmad kamel"]),
        ("محمود العسيلي", ["mahmoud el esseily", "el esseily", "esseily"]),
        ("رامي جمال", ["ramy gamal", "rami jamal"]),
        ("روبي", ["ruby", "roby"]),
        ("شارموفرز", ["sharmoofers"]),
        ("ليجي سي", ["legy-cy", "legy cy", "lege cy"]),
        ("رضا البحراوي", ["reda el bahrawy", "redha el bahrawy"]),
        ("حمو بيكا", ["hamo bika", "hama beka"]),
        ("دنيا سمير غانم", ["donia samir ghanem", "dunia samir"]),
        ("حمادة هلال", ["hamada helal", "hamada hilal"]),
        ("سميرة سعيد", ["samira said", "samira saeed"]),
        ("راغب علامة", ["ragheb alama"]),
        ("وائل كفوري", ["wael kfoury"]),
        ("جورج وسوف", ["george wassouf"]),
        ("مصطفى قمر", ["mostafa amar", "mustafa amar"]),
        ("هشام عباس", ["hisham abbas"]),
        ("حكيم", ["hakim"]),
        ("أوكا", ["oka"]),
        ("أورتيجا", ["ortega"]),
        ("زاب ثروت", ["zap tharwat"]),
        ("مروان موسى", ["marwan moussa", "marwan mosa"]),
        ("أبيوسف", ["abyusif", "abiyusuf"]),
        ("شاهين", ["shaheen"]),
        ("الشامي", ["al shami", "el shami", "shami"]),
        ("بيسان إسماعيل", ["bessan ismail"]),
        ("سيلاوي", ["siilawy", "silawy"]),
        ("سانت ليفانت", ["saint levant"]),
        ("فريد", ["farid"]),
        ("عزيز مرقة", ["aziz maraka"]),
        ("جورج خباز", ["george khabbaz"]),
        ("حمزة نمرة", ["hamza namira"]),
        ("وائل جسار", ["wael jassar"]),
        ("فضل شاكر", ["fadl shaker", "fadel chaker"]),
        ("إيهاب توفيق", ["ehab tawfik"]),
        ("محمد حماقي", ["mohamed hamaki"]),
        ("كارمن سليمان", ["carmen soliman"]),
        ("بوسي", ["bousi", "bosi"]),
        ("أحمد شيبة", ["ahmed sheba", "ahmed shaiba"]),
        ("كاظم الساهر", ["kadim al sahir", "kazem el saher"]),
        ("ماجد المهندس", ["majid al mohandis", "majed el mohandes"]),
        ("دياب", ["diab", "dyab"])
    ]

    /// Normalizes Arabic/English text for resilient matching (hamza, ta marbuta, repeated chars, filler words).
    static func normalize(_ raw: String) -> String {
        var s = raw.lowercased()
            .replacingOccurrences(of: "ـ", with: "") // tatweel
            .replacingOccurrences(of: "أ", with: "ا")
            .replacingOccurrences(of: "إ", with: "ا")
            .replacingOccurrences(of: "آ", with: "ا")
            .replacingOccurrences(of: "ٱ", with: "ا")
            .replacingOccurrences(of: "ة", with: "ه")
            .replacingOccurrences(of: "ى", with: "ي")
            .replacingOccurrences(of: "ئ", with: "ي")
            .replacingOccurrences(of: "ؤ", with: "و")

        // Strip Arabic diacritics (tashkeel)
        let scalars = s.unicodeScalars.filter { !($0.value >= 0x064B && $0.value <= 0x065F) }
        s = String(String.UnicodeScalarView(scalars))

        // Strip common filler words users type conversationally
        let fillers = [
            "(?i)\\b(song|audio|official|video|lyrics?|mp3|download|full|hd|hq|by|feat|ft)\\b",
            "(?:^|\\s)(اغنيه|أغنية|اغاني|أغاني|تحميل|مهرجان|عايز|شغل|هات|بتاعه|بتاعت|بتاع|لي|ل)(?=\\s|$)"
        ]
        for pat in fillers {
            s = s.replacingOccurrences(of: pat, with: " ", options: .regularExpression)
        }

        // Collapse 3+ stretched letters (e.g. "بحببببك" -> "بحبك", "wayaaa" -> "waya")
        s = s.replacingOccurrences(of: "(.)\\1{2,}", with: "$1", options: .regularExpression)

        // Replace punctuation with spaces and collapse whitespace
        s = s.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Maps a Latin/English/Franco artist name to its Arabic Albumaty equivalent (if known).
    static func arabicArtistName(for text: String) -> String? {
        let norm = normalize(text)
        guard !norm.isEmpty else { return nil }
        for entry in artistAliases {
            if norm.contains(normalize(entry.arabic)) {
                return entry.arabic
            }
            for alias in entry.latin {
                let normAlias = normalize(alias)
                if norm == normAlias || norm.contains(normAlias) || levenshteinSimilarity(norm, normAlias) >= 0.80 {
                    return entry.arabic
                }
            }
        }
        return nil
    }

    /// Extracts `(detectedArabicArtist, remainingSongQuery)` if the user typed Artist + Song together.
    static func splitArtistAndSong(from query: String) -> (arabicArtist: String?, songPart: String) {
        let norm = normalize(query)
        guard !norm.isEmpty else { return (nil, "") }

        for entry in artistAliases {
            let arNorm = normalize(entry.arabic)
            if norm.contains(arNorm) {
                let rest = norm.replacingOccurrences(of: arNorm, with: " ")
                    .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (entry.arabic, rest)
            }
            for alias in entry.latin {
                let latNorm = normalize(alias)
                if norm.contains(latNorm) {
                    let rest = norm.replacingOccurrences(of: latNorm, with: " ")
                        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return (entry.arabic, rest)
                }
            }
        }

        return (nil, norm)
    }

    /// Generates ranked Albumaty search queries from a raw (possibly misspelled/mixed) user query
    /// plus any canonical Arabic titles discovered via Deezer/iTunes!
    static func buildAlbumatyQueries(rawQuery: String, catalogHits: [SongSearchResult]) -> [String] {
        var queries: [String] = []
        func add(_ q: String) {
            let clean = q.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count >= 2 else { return }
            if !queries.contains(clean) { queries.append(clean) }
        }

        let norm = normalize(rawQuery)
        let split = splitArtistAndSong(from: rawQuery)

        // 1. Original raw query (best when already clean Arabic)
        add(rawQuery)
        // 2. Normalized query (fixes hamza, ta marbuta, filler words, repeated letters)
        add(norm)
        // 3. Song part without artist name (fixes "عمرو دياب تملي معاك" / "ويجز البخت"!)
        if split.arabicArtist != nil && !split.songPart.isEmpty {
            add(split.songPart)
        }

        // 4. Arabic canonical titles returned by typo-tolerant Deezer/iTunes!
        for hit in catalogHits.prefix(6) {
            if iTunesMetadataService.containsArabic(hit.title) {
                let stripped = stripParentheticals(hit.title)
                let cleaned = iTunesMetadataService.cleanTitleAndArtist(rawTitle: stripped).title
                add(cleaned)
                add(normalize(cleaned))
            }
        }

        // 5. Fallback individual distinctive tokens (>= 3 chars) so 1-letter typos still surface the right song!
        let sourceForTokens = !split.songPart.isEmpty ? split.songPart : norm
        let tokens = sourceForTokens
            .components(separatedBy: " ")
            .filter { $0.count >= 3 }
            .sorted { $0.count > $1.count }
        for tok in tokens.prefix(2) {
            if iTunesMetadataService.containsArabic(tok) {
                add(tok)
            }
        }

        return Array(queries.prefix(7))
    }

    static func stripParentheticals(_ text: String) -> String {
        text.replacingOccurrences(of: "\\([^)]*\\)|\\[[^\\]]*\\]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Computes a 0...1 fuzzy similarity score combining:
    /// - Full-string & token-level Levenshtein edit distance (typo tolerant!)
    /// - Arabic/English consonant-skeleton phonetic similarity
    /// - Substring/prefix match bonus
    static func fuzzyScore(query: String, title: String, artist: String? = nil) -> Double {
        let q = normalize(query)
        let t = normalize(title)
        let a = artist.map { normalize($0) } ?? ""
        guard !q.isEmpty, !t.isEmpty else { return 0.0 }

        let combined = a.isEmpty ? t : "\(t) \(a)"

        // Exact / substring bonuses
        if t == q { return 1.0 }
        var score: Double = 0.0
        if t.contains(q) {
            let ratio = Double(q.count) / Double(max(1, t.count))
            score = max(score, 0.78 + 0.18 * ratio)
        } else if q.contains(t) && t.count >= 3 {
            score = max(score, 0.75)
        }

        // Full Levenshtein edit similarity (handles missing/swapped letters like "تملي معك" vs "تملي معاك")
        score = max(score, levenshteinSimilarity(q, t))
        if !a.isEmpty {
            score = max(score, levenshteinSimilarity(q, combined) * 0.96)
            score = max(score, levenshteinSimilarity(q, "\(a) \(t)") * 0.96)
        }

        // Token-wise best fuzzy match (handles extra words & typos per word!)
        let qTokens = q.components(separatedBy: " ").filter { $0.count >= 2 }
        let cTokens = combined.components(separatedBy: " ").filter { $0.count >= 2 }
        if !qTokens.isEmpty && !cTokens.isEmpty {
            var sum = 0.0
            for qt in qTokens {
                var best = 0.0
                for ct in cTokens {
                    if ct == qt {
                        best = 1.0; break
                    }
                    let lv = levenshteinSimilarity(qt, ct)
                    if lv > best { best = lv }
                    if iTunesMetadataService.containsArabic(qt) != iTunesMetadataService.containsArabic(ct) {
                        let ph = iTunesMetadataService.phoneticSimilarity(qt, ct)
                        if ph > best { best = ph }
                    }
                }
                sum += best
            }
            let avgTokenScore = sum / Double(qTokens.count)
            score = max(score, avgTokenScore * 0.95)
        }

        // Cross-script phonetic boost (Arabic <-> English/Franco)
        if iTunesMetadataService.containsArabic(q) != iTunesMetadataService.containsArabic(t) {
            score = max(score, iTunesMetadataService.phoneticSimilarity(q, t) * 0.92)
            if !a.isEmpty {
                score = max(score, iTunesMetadataService.phoneticSimilarity(q, combined) * 0.90)
            }
        }

        return min(1.0, max(0.0, score))
    }

    /// Standard normalized Levenshtein similarity in `0...1`.
    static func levenshteinSimilarity(_ a: String, _ b: String) -> Double {
        let s1 = Array(a)
        let s2 = Array(b)
        if s1 == s2 { return 1.0 }
        let m = s1.count
        let n = s2.count
        if m == 0 || n == 0 { return 0.0 }

        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)

        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                let cost = (s1[i - 1] == s2[j - 1]) ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,      // deletion
                    curr[j - 1] + 1,  // insertion
                    prev[j - 1] + cost // substitution
                )
            }
            prev = curr
        }
        let dist = prev[n]
        return max(0.0, 1.0 - (Double(dist) / Double(max(m, n))))
    }
}
