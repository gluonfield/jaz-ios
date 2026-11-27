import Foundation

/// Places drawn on an inline map, as the `show_map` tool presents them and a
/// `jaz-map` Markdown fence embeds them. Mirrors desktop's `lib/maps.ts`: the
/// backend geocodes, so every place it keeps can be pinned, and pin order is
/// place order, numbered from 1.
nonisolated struct PlaceMap: Codable, Hashable, Sendable {
    var title: String
    var places: [Place]

    private static let fenceLanguage = "jaz-map"

    /// The map a fenced code block embeds, or nil when the block is another
    /// language or its JSON holds no place to pin, so it stays a code block.
    init?(fenceLanguage language: String?, code: String) {
        let word = (language ?? "").trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace).first
        guard word?.lowercased() == Self.fenceLanguage,
              let map = try? JSONDecoder().decode(PlaceMap.self, from: Data(code.utf8))
        else { return nil }
        self = map
    }

    init(title: String, places: [Place]) {
        self.title = title
        self.places = places
    }

    /// Keeps the places it can pin and the links it can safely open, and
    /// fails only when no place is left.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let places = (try? container.decode([Lenient<Place>].self, forKey: .places))?.compactMap(\.value) ?? []
        guard !places.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .places, in: container, debugDescription: "A map needs a place it can pin")
        }
        self.places = places
        title = container.text(.title) ?? "Map"
    }
}

nonisolated struct Place: Codable, Hashable, Sendable {
    var name: String
    var latitude: Double
    var longitude: Double
    var address: String?
    var category: String?
    var note: String?
    var rating: Double?
    var reviews: Int?
    var price: String?
    var url: URL?

    init(
        name: String,
        latitude: Double,
        longitude: Double,
        address: String? = nil,
        category: String? = nil,
        note: String? = nil,
        rating: Double? = nil,
        reviews: Int? = nil,
        price: String? = nil,
        url: URL? = nil
    ) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.address = address
        self.category = category
        self.note = note
        self.rating = rating
        self.reviews = reviews
        self.price = price
        self.url = url
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let name = container.text(.name),
              let latitude = container.finite(.latitude), abs(latitude) <= 90,
              let longitude = container.finite(.longitude), abs(longitude) <= 180
        else {
            throw DecodingError.dataCorruptedError(forKey: .name, in: container, debugDescription: "A place needs a name and coordinates")
        }
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        address = container.text(.address)
        category = container.text(.category)
        note = container.text(.note)
        rating = container.finite(.rating).flatMap { $0 > 0 && $0 <= 5 ? $0 : nil }
        reviews = container.finite(.reviews).flatMap { $0 > 0 && $0 < Double(Int.max) ? Int($0.rounded()) : nil }
        price = container.text(.price)
        url = container.text(.url).flatMap(URL.init(string:)).flatMap { url in
            ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host?.isEmpty == false ? url : nil
        }
    }

    /// Google Maps directions to the place, as desktop opens them. On iPhone
    /// the universal link opens the Google Maps app when it is installed.
    var googleDirectionsURL: URL? {
        Self.google("dir", key: "destination", value: destination)
    }

    /// The place's Google Maps listing.
    var googleMapsURL: URL? {
        Self.google("search", key: "query", value: destination)
    }

    /// Google resolves "name, address" to the business listing; without an
    /// address the coordinates are the only unambiguous destination.
    private var destination: String {
        address.map { "\(name), \($0)" } ?? "\(Self.coordinate(latitude)),\(Self.coordinate(longitude))"
    }

    /// A coordinate as JavaScript prints it, so the link matches desktop's.
    private static func coordinate(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }

    /// `URLSearchParams` encoding: a space is `+` and only ASCII letters,
    /// digits and `*-._` stay as they are.
    private static let formAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*-._ ")

    private static func google(_ path: String, key: String, value: String) -> URL? {
        guard let encoded = value.addingPercentEncoding(withAllowedCharacters: formAllowed) else { return nil }
        let query = encoded.replacingOccurrences(of: " ", with: "+")
        return URL(string: "https://www.google.com/maps/\(path)/?api=1&\(key)=\(query)")
    }
}

/// An element of a list that is dropped, rather than failing the list, when
/// it cannot be read.
private nonisolated struct Lenient<Value: Decodable>: Decodable {
    var value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

private extension KeyedDecodingContainer {
    nonisolated func text(_ key: Key) -> String? {
        let value = (try? decodeIfPresent(String.self, forKey: key))??.trimmed
        return value?.isEmpty == false ? value : nil
    }

    nonisolated func finite(_ key: Key) -> Double? {
        guard let value = (try? decodeIfPresent(Double.self, forKey: key)) ?? nil, value.isFinite else { return nil }
        return value
    }
}
