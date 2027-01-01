import CryptoKit
import Foundation
import Observation
import zlib

nonisolated struct TinyASRAsset: Sendable, Equatable {
    let path: String
    let filename: String
    let bytes: Int
    let sha256: String
}

nonisolated struct TinyASRPack: Identifiable, Sendable, Equatable {
    let id: String
    let label: String
    let languages: [String]
    let defaultLang: String
    let asset: TinyASRAsset

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(asset.bytes), countStyle: .file)
    }

    var languageList: String {
        languages.map(TinyASRCatalog.languageName).joined(separator: ", ")
    }
}

nonisolated struct TranscriptionLanguage: Identifiable, Sendable {
    let id: String
    let pack: TinyASRPack
    var name: String { TinyASRCatalog.languageName(id) }

    func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedStandardContains(query) || id.localizedCaseInsensitiveCompare(query) == .orderedSame
    }
}

nonisolated enum TinyASRCatalog {
    static let commit = "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239"
    static let baseURLString = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/\(commit)"
    static let defaultPackID = "en-es-it-pt"
    static let defaultLang = "en"
    static let contextScore: Float = 1.2

    static let vadAsset = TinyASRAsset(
        path: "models/silero_vad.onnx.gz",
        filename: "silero_vad.onnx",
        bytes: 1_936_861,
        sha256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"
    )

    // Capped at tinyasr's MAX_PHRASES (32) and kept to distinct technical terms
    // so everyday English words are not distorted by prefix boosting.
    static let techVocabulary: [String] = [
        "Tauri", "OpenCode", "Cloudflare", "Cloudflare Tunnel",
        "Kubernetes", "kubectl", "gVisor", "PostgreSQL",
        "SQLite", "WebSocket", "OAuth", "Tailwind",
        "Vite", "TypeScript", "JavaScript",
        "Electron", "SwiftUI", "Next.js", "Anthropic",
        "OpenAI", "Codex", "Antigravity", "TinyASR",
        "SpeechAnalyzer", "DictationTranscriber", "GraphQL", "Docker",
        "Terraform", "GitHub", "macOS", "iOS",
    ]

    // Short single-piece homophones skipped by tinyasr's BPE filter (ids.len() < 2) plus exact casing.
    static let canonicalTerms: [String: String] = [
        "jazz": "Jaz",
        "jaz": "Jaz",
        "gvisor": "gVisor",
        "kubectl": "kubectl",
        "opencode": "OpenCode",
        "websocket": "WebSocket",
        "oauth": "OAuth",
        "postgresql": "PostgreSQL",
        "sqlite": "SQLite",
        "typescript": "TypeScript",
        "javascript": "JavaScript",
        "cloudflare": "Cloudflare",
        "kubernetes": "Kubernetes",
        "tauri": "Tauri",
        "tailwind": "Tailwind",
        "vite": "Vite",
        "swiftui": "SwiftUI",
        "tinyasr": "TinyASR",
        "speechanalyzer": "SpeechAnalyzer",
        "dictationtranscriber": "DictationTranscriber",
        "github": "GitHub",
        "macos": "macOS",
        "ios": "iOS",
        "nextjs": "Next.js",
        "graphql": "GraphQL",
    ]

    static let languageNames: [String: String] = [
        "af": "Afrikaans", "am": "Amharic", "ar": "Arabic", "as": "Assamese", "az": "Azerbaijani",
        "ba": "Bashkir", "be": "Belarusian", "bg": "Bulgarian", "bn": "Bengali", "bs": "Bosnian",
        "cs": "Czech", "da": "Danish", "de": "German", "el": "Greek", "en": "English", "es": "Spanish",
        "et": "Estonian", "fa": "Persian", "fi": "Finnish", "fr": "French", "gu": "Gujarati",
        "he": "Hebrew", "hi": "Hindi", "hr": "Croatian", "hu": "Hungarian", "hy": "Armenian",
        "id": "Indonesian", "is": "Icelandic", "it": "Italian", "ja": "Japanese", "ka": "Georgian",
        "kk": "Kazakh", "km": "Khmer", "kn": "Kannada", "ko": "Korean", "ku": "Kurdish",
        "ky": "Kyrgyz", "lo": "Lao", "lt": "Lithuanian", "lv": "Latvian", "mk": "Macedonian",
        "ml": "Malayalam", "mn": "Mongolian", "mr": "Marathi", "ms": "Malay", "my": "Burmese",
        "nl": "Dutch", "no": "Norwegian", "or": "Odia", "pa": "Punjabi", "pl": "Polish",
        "pt": "Portuguese", "ro": "Romanian", "ru": "Russian", "si": "Sinhala", "sk": "Slovak",
        "sl": "Slovenian", "sq": "Albanian", "sr": "Serbian", "sv": "Swedish", "ta": "Tamil",
        "te": "Telugu", "tg": "Tajik", "th": "Thai", "tk": "Turkmen", "tr": "Turkish",
        "tt": "Tatar", "uk": "Ukrainian", "ur": "Urdu", "uz": "Uzbek", "vi": "Vietnamese",
        "yue": "Cantonese", "zh": "Chinese (Simplified)",
    ]

    static func languageName(_ code: String) -> String {
        languageNames[code] ?? code.uppercased()
    }

    private static func make(
        _ id: String,
        _ label: String,
        _ languages: [String],
        _ bytes: Int,
        _ sha256: String,
        defaultLang: String? = nil
    ) -> TinyASRPack {
        TinyASRPack(
            id: id,
            label: label,
            languages: languages,
            defaultLang: defaultLang ?? languages[0],
            asset: TinyASRAsset(
                path: "models/\(id).tzf.gz",
                filename: "\(id).tzf",
                bytes: bytes,
                sha256: sha256
            )
        )
    }

    static let packs: [TinyASRPack] = [
        make("en-es-it-pt", "English · Spanish · Italian · Portuguese", ["en", "es", "it", "pt"], 32_201_841, "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20", defaultLang: "en"),
        make("en-ru-uk", "English · Russian · Ukrainian", ["en", "ru", "uk"], 33_400_935, "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53", defaultLang: "en"),
        make("en-fa", "English · Persian", ["en", "fa"], 30_111_631, "026ec5da9f9eede7619f2c18e1fe2766a389dd6368f998572d2edc7cb9e36411", defaultLang: "en"),
        make("en-km", "English · Khmer", ["en", "km"], 30_127_841, "3c967ecf85208ef859f8610084df306b844f01a82f072aeda1413f960774d590", defaultLang: "en"),
        make("fr-de", "French · German", ["fr", "de"], 32_274_593, "bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226"),
        make("nl-sv-no-da-is-af", "Dutch · Nordic · Afrikaans", ["nl", "sv", "no", "da", "is", "af"], 38_278_216, "f3953e13b986071c11fc333ae6d9ca973fc0a67e9364fb5203e4ac7082e8d234"),
        make("pl-cs-sk", "Polish · Czech · Slovak", ["pl", "cs", "sk"], 31_813_763, "66ecf9a7b787e9dc77e8b1eb56357e38f309101ea8c531825b34961f8da891fd"),
        make("lt-lv", "Lithuanian · Latvian", ["lt", "lv"], 36_807_639, "908d833e27a77289c20ff114b9567e45836d33eb7b79af037df649906b7d6991"),
        make("hu-fi-et", "Hungarian · Finnish · Estonian", ["hu", "fi", "et"], 37_774_766, "1a9748a89206e1dd0d34111d36e9c26e6ce81118da9258287601adcaaebca353"),
        make("ro-sq", "Romanian · Albanian", ["ro", "sq"], 36_809_390, "3ded1e7a2330cf38ebabbf1521d90f91ab6f3c32fbf01be009910fc190546d91"),
        make("bg-sr-hr-bs-sl-mk", "South Slavic", ["bg", "sr", "hr", "bs", "sl", "mk"], 36_792_910, "5a0818f88129b4ca15a6e5684901329a056661d9b8b8025d69ac8bb242d9d189"),
        make("el", "Greek", ["el"], 35_845_004, "d3f8672c1908d2bcc34c92ee33b32ea89deea0c0e94559b923d5b4a7f3cc2361"),
        make("tr-az", "Turkish · Azerbaijani", ["tr", "az"], 31_313_496, "8c24de3262e4615cb0734a32be7ebf9e48eaddf60d9a9bfd4f95d16bb0691a78"),
        make("ar", "Arabic", ["ar"], 31_288_180, "ab77dcb6a17fd2b4b0d0ecf1534f6b1147ab28dbabcd6e5a4c4340bdd5eeb4e3"),
        make("he", "Hebrew", ["he"], 37_799_563, "dcda824d137c690816796803af6dfccaab82beb3a1d9387e446803b12aa2d365"),
        make("fa", "Persian", ["fa"], 35_815_690, "88dce8f9af55e337f325834222808017fe5764a35e5a8ac52375b4779808e71f"),
        make("zh", "Chinese (Simplified)", ["zh"], 37_248_428, "533cd1ccf30fc6f4e0308dfa81f80f0323bacc51a927c1850a24e7a8e176bb59"),
        make("yue", "Cantonese", ["yue"], 39_728_127, "8e7cce5aed5c546930259bb7f0eb5073b72194c2a403775b5b30e00c32fec29e"),
        make("ja", "Japanese", ["ja"], 38_764_152, "a45ae9ceefd835f445129186d305162ee40a2c7603b2c8bd762e4a51cbb303d7"),
        make("ko", "Korean", ["ko"], 37_771_646, "90628502ceb88b0d06f7d47a0d01f2a2c5be7ff5df940050c8a58837396a24f0"),
        make("hi-mr-ur", "Hindi · Marathi · Urdu", ["hi", "mr", "ur"], 31_845_582, "e3e961db0dfb0fc7508b70015280a1e7aae97d5a458840ca08b7d475e59a94ed"),
        make("bn", "Bengali", ["bn"], 35_834_382, "acf676cdf33b97072f83224a5af7af105f1a4d86d7e448b6a4afc5d387cba791"),
        make("gu-bn-pa-si-or-as", "Indic (Gujarati · Punjabi · Sinhala)", ["gu", "bn", "pa", "si", "or", "as"], 38_290_793, "5199fb8981ed019731d7baa1b078043607814b9c10ee76f0ef741a4583d9c83d"),
        make("ta-te-kn-ml", "Tamil · Telugu · Kannada · Malayalam", ["ta", "te", "kn", "ml"], 38_749_394, "650a602c38c3472f0edc7aed79419fa059dc1b8887dc2e49e2333503add04853"),
        make("vi", "Vietnamese", ["vi"], 36_794_068, "57435cb0ccc03aabd571b15fe550dcb5474f7abc75d4e7f541aaa7d5cf6d25fe"),
        make("th-lo", "Thai · Lao", ["th", "lo"], 36_804_870, "0293cfe94a3a344c308365e348570427d6436f7bcc737da961d69eedc4c2b7d8"),
        make("id-ms", "Indonesian · Malay", ["id", "ms"], 31_307_736, "5f4dc3a9a59b4ffbac3dfcef3cbd487c1859cb3967f38c1400e7a85230ae7eac"),
        make("my", "Burmese", ["my"], 35_838_550, "d0deec7b8c745e5f66424c3b98e745d300b0c5f881372a040216dfcbdffda7ce"),
        make("am", "Amharic", ["am"], 36_730_123, "51a75b6df8bdc1b1d220015c5a9849499dfe63b8e1c59b7e9d4fa5777f6bb827"),
        make("be", "Belarusian", ["be"], 36_771_925, "550c75a2e67f7d9a8f9a294a30d174ea3d4e6823035ce7905581f034c406f744"),
        make("ka-hy", "Georgian · Armenian", ["ka", "hy"], 36_813_389, "28977ea8f4dae34968e1bc8f717dc8c34773fdbad97e5991c4fa369e22e5d73b"),
        make("kk-ky", "Kazakh · Kyrgyz", ["kk", "ky"], 37_766_858, "9af0bc3bb49824d7c5e02a9f81118b19d5d8984af75479a8ab18e8e0ccc7bd12"),
        make("ku", "Kurdish", ["ku"], 36_787_158, "142e1985f19571e75761fecd7d40d27d67f6c21090e4245cdebbb28205b08ae8"),
        make("mn", "Mongolian", ["mn"], 36_715_471, "4ad0c074a4996f2e7de27a96504b5967fb53dc218b1c701c7c7b34d87f50f295"),
        make("tg", "Tajik", ["tg"], 36_742_394, "362f72d70df36b7c7dfeb78b440165d2c3035468dcb39eed0997aa371ebe2f69"),
        make("tk", "Turkmen", ["tk"], 36_778_359, "17c8a03f92f6a80f3d20536fea81b685b8fe801f7b2226c767cf0f27fb27c967"),
        make("tt-ba", "Tatar · Bashkir", ["tt", "ba"], 37_754_681, "3417ec872ce7cd9fff0935534a01d788d05b66d5c3e1b6c84f2b46d020442052"),
        make("uz", "Uzbek", ["uz"], 34_192_838, "28593eb4d94907077162a508c3953913e25ee1ae7e1c49888812e86e4a955546"),
    ]

    static func pack(id: String) -> TinyASRPack? {
        packs.first { $0.id == id }
    }

    static let packsByLanguage: [String: [TinyASRPack]] = packs.reduce(into: [:]) { options, pack in
        for code in pack.languages { options[code, default: []].append(pack) }
    }

    static let languageCodes = packsByLanguage.keys.sorted {
        languageName($0).localizedStandardCompare(languageName($1)) == .orderedAscending
    }

    static func canonicalize(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count)
        var index = input.startIndex
        while index < input.endIndex {
            let ch = input[index]
            if ch.isLetter || ch.isNumber || ch == "_" {
                let start = index
                while index < input.endIndex && (input[index].isLetter || input[index].isNumber || input[index] == "_") {
                    index = input.index(after: index)
                }
                let word = String(input[start..<index])
                result.append(canonicalTerms[word.lowercased()] ?? word)
            } else {
                result.append(ch)
                index = input.index(after: index)
            }
        }
        return result
    }
}

nonisolated enum TinyASRModelError: LocalizedError {
    case unknownPack(String)
    case packNotInstalled(String)
    case downloadFailed(String)
    case checksumMismatch(String)
    case decompressionFailed(String)

    var errorDescription: String? {
        switch self {
        case .unknownPack: return "This language is unavailable."
        case .packNotInstalled: return "Download this language first."
        case .downloadFailed: return "Download failed. Try again."
        case .checksumMismatch, .decompressionFailed: return "The download was damaged. Try again."
        }
    }
}

@MainActor
@Observable
final class TinyASRModelStore {
    static let shared = TinyASRModelStore()

    private(set) var selectedPackID: String
    private(set) var selectedLang: String
    private(set) var installedPackIDs: Set<String> = []
    private(set) var downloading: TranscriptionLanguage?
    private(set) var downloadProgress: Double = 0
    private(set) var downloadState = TinyASRDownload.State.downloading

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var inflight: Task<Void, Error>?

    private static let packKey = "tinyasr.selectedPackID"
    private static let langKey = "tinyasr.selectedLang"

    init(
        directory: URL? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        if let directory {
            self.directory = directory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directory = support.appendingPathComponent("JazDictationModels", isDirectory: true)
        }
        let savedPack = defaults.string(forKey: Self.packKey).flatMap(TinyASRCatalog.pack(id:))
        let pack = savedPack ?? TinyASRCatalog.pack(id: TinyASRCatalog.defaultPackID) ?? TinyASRCatalog.packs[0]
        let savedLang = defaults.string(forKey: Self.langKey)
        self.selectedPackID = pack.id
        if let savedLang, pack.languages.contains(savedLang) {
            self.selectedLang = savedLang
        } else {
            self.selectedLang = pack.defaultLang
        }
        refreshInstalled()
    }

    var selectedPack: TinyASRPack {
        TinyASRCatalog.pack(id: selectedPackID) ?? TinyASRCatalog.packs[0]
    }

    var installedPacks: [TinyASRPack] {
        TinyASRCatalog.packs.filter { installedPackIDs.contains($0.id) }
    }

    /// A language can ship in several downloads. Prefer the active one, then any local copy.
    var languages: [TranscriptionLanguage] {
        TinyASRCatalog.languageCodes.compactMap { code in
            guard let options = TinyASRCatalog.packsByLanguage[code] else { return nil }
            let local = options.filter { installedPackIDs.contains($0.id) }
            let preferred = local.first { $0.id == selectedPackID } ?? local.first ?? options.first
            return preferred.map { TranscriptionLanguage(id: code, pack: $0) }
        }
    }

    func assetURL(_ asset: TinyASRAsset) -> URL {
        directory.appendingPathComponent(asset.filename)
    }

    var vadInstalled: Bool {
        FileManager.default.fileExists(atPath: assetURL(TinyASRCatalog.vadAsset).path)
    }

    func refreshInstalled() {
        installedPackIDs = Set(
            TinyASRCatalog.packs
                .filter { FileManager.default.fileExists(atPath: assetURL($0.asset).path) }
                .map(\.id)
        )
    }

    func selectedPaths() -> (modelURL: URL, vadURL: URL, lang: String, ready: Bool) {
        let pack = selectedPack
        let modelURL = assetURL(pack.asset)
        let vadURL = assetURL(TinyASRCatalog.vadAsset)
        let lang = pack.languages.contains(selectedLang) ? selectedLang : pack.defaultLang
        let ready = FileManager.default.fileExists(atPath: modelURL.path)
            && FileManager.default.fileExists(atPath: vadURL.path)
        return (modelURL, vadURL, lang, ready)
    }

    func ensureSelectedReady(onDownloading: @escaping @MainActor () -> Void) async throws -> (modelURL: URL, vadURL: URL, lang: String) {
        let current = selectedPaths()
        if current.ready {
            return (current.modelURL, current.vadURL, current.lang)
        }
        onDownloading()
        // A first download in Settings may establish a new selection while we wait.
        if let inflight {
            try await inflight.value
            try Task.checkCancellation()
        }
        if !selectedPaths().ready {
            try await download(TranscriptionLanguage(id: selectedLang, pack: selectedPack))
        }
        let ready = selectedPaths()
        guard ready.ready else {
            throw TinyASRModelError.downloadFailed(selectedPack.asset.filename)
        }
        return (ready.modelURL, ready.vadURL, ready.lang)
    }

    func download(_ language: TranscriptionLanguage) async throws {
        while let inflight {
            try await inflight.value
            try Task.checkCancellation()
            if installedPackIDs.contains(language.pack.id) && vadInstalled { return }
        }
        try Task.checkCancellation()
        let task = Task { @MainActor in
            defer { self.inflight = nil }
            try await performDownload(language)
        }
        inflight = task
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func cancelDownload() {
        inflight?.cancel()
    }

    func selectPack(_ packID: String, lang: String? = nil) throws {
        guard let pack = TinyASRCatalog.pack(id: packID) else {
            throw TinyASRModelError.unknownPack(packID)
        }
        refreshInstalled()
        guard installedPackIDs.contains(pack.id) else {
            throw TinyASRModelError.packNotInstalled(pack.label)
        }
        persistSelection(pack, lang: lang)
    }

    private func persistSelection(_ pack: TinyASRPack, lang: String?) {
        let nextLang = lang.flatMap { pack.languages.contains($0) ? $0 : nil } ?? pack.defaultLang
        selectedPackID = pack.id
        selectedLang = nextLang
        defaults.set(pack.id, forKey: Self.packKey)
        defaults.set(nextLang, forKey: Self.langKey)
    }

    func removePack(_ packID: String) throws {
        guard let pack = TinyASRCatalog.pack(id: packID) else {
            throw TinyASRModelError.unknownPack(packID)
        }
        if downloading?.pack.id == packID {
            throw TinyASRModelError.downloadFailed("Cannot remove \(pack.label) while it is downloading.")
        }
        try FileManager.default.removeItem(at: assetURL(pack.asset))
        refreshInstalled()
        if selectedPackID == pack.id {
            let local = installedPacks
            let fallback = local.first { $0.languages.contains(selectedLang) } ?? local.first ?? TinyASRCatalog.packs[0]
            persistSelection(fallback, lang: selectedLang)
        }
    }

    private func performDownload(_ language: TranscriptionLanguage) async throws {
        let pack = language.pack
        downloading = language
        defer { downloading = nil }
        downloadProgress = 0
        downloadState = .downloading
        var assets: [TinyASRAsset] = []
        if !vadInstalled {
            assets.append(TinyASRCatalog.vadAsset)
        }
        if !FileManager.default.fileExists(atPath: assetURL(pack.asset).path) {
            assets.append(pack.asset)
        }
        let total = Double(max(1, assets.reduce(0) { $0 + $1.bytes }))
        var doneBytes = 0
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let baseURL = URL(string: TinyASRCatalog.baseURLString) else {
                throw TinyASRModelError.downloadFailed(pack.label)
            }
            for asset in assets {
                let download = TinyASRDownload(
                    asset: asset, source: baseURL.appendingPathComponent(asset.path), target: assetURL(asset)
                )
                try await download.install { [doneBytes] received, state in
                    self.downloadState = state
                    self.downloadProgress = min(0.99, Double(doneBytes + received) / total)
                }
                doneBytes += asset.bytes
            }
            let needsSelection = !installedPackIDs.contains(selectedPackID)
            refreshInstalled()
            if needsSelection && installedPackIDs.contains(pack.id) { persistSelection(pack, lang: language.id) }
            downloadProgress = 1
        } catch {
            try Task.checkCancellation()
            if error is TinyASRModelError || error is CancellationError { throw error }
            throw TinyASRModelError.downloadFailed(pack.id)
        }
    }

    nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func gunzip(_ data: Data, name: String) throws -> Data {
        try data.withUnsafeBytes { raw in
            guard !raw.isEmpty, let ptr = raw.bindMemory(to: Bytef.self).baseAddress else {
                throw TinyASRModelError.decompressionFailed(name)
            }
            var stream = z_stream()
            stream.next_in = UnsafeMutablePointer(mutating: ptr)
            stream.avail_in = uInt(raw.count)
            return try inflateModel(&stream, name: name)
        }
    }

    private nonisolated static func inflateModel(_ stream: inout z_stream, name: String) throws -> Data {
        guard inflateInit2_(&stream, 16 + MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw TinyASRModelError.decompressionFailed(name)
        }
        defer { inflateEnd(&stream) }
        var output = Data()
        output.reserveCapacity(Int(stream.avail_in) * 2)
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let status: Int32 = chunk.withUnsafeMutableBufferPointer { buf in
                stream.next_out = buf.baseAddress
                stream.avail_out = uInt(buf.count)
                return inflate(&stream, Z_NO_FLUSH)
            }
            let produced = chunk.count - Int(stream.avail_out)
            if produced > 0 {
                output.append(contentsOf: chunk[0..<produced])
            }
            if status == Z_STREAM_END {
                return output
            }
            if status != Z_OK {
                throw TinyASRModelError.decompressionFailed(name)
            }
        }
    }
}
