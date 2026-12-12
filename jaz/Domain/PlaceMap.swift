import Foundation

/// Places drawn on an inline map, as the `show_map` tool presents them and a
/// `jaz-map` Markdown fence embeds them. Mirrors desktop's `lib/maps.ts`: the
/// backend geocodes, so every place it keeps can be pinned, and pin order is
/// place order, numbered from 1.
nonisolated struct PlaceMap: Codable, Hashable, Sendable {
    var title: String
    var places: [Place]

    /// What a place's pin and card show: its marker, or its number in the list.
    func markerLabel(at index: Int) -> String {
        places[index].marker ?? "\(index + 1)"
    }
}

nonisolated struct Place: Codable, Hashable, Sendable {
    var name: String
    var latitude: Double
    var longitude: Double
    var address: String?
    var marker: String?
    var note: String?
    var rating: Double?
    var reviews: Int?
    var price: String?

    /// The place's Google Maps listing, as desktop opens it. On iPhone the
    /// universal link opens the Google Maps app when it is installed.
    var googleMapsURL: URL? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: Self.formAllowed) else { return nil }
        return URL(string: "https://www.google.com/maps/search/?api=1&query=\(encoded.replacingOccurrences(of: " ", with: "+"))")
    }

    /// Google resolves "name, address" to the business listing; without an
    /// address the coordinates are the only unambiguous place.
    private var query: String {
        address.map { "\(name), \($0)" } ?? "\(Self.coordinate(latitude)),\(Self.coordinate(longitude))"
    }

    /// A coordinate as JavaScript prints it, so the link matches desktop's.
    private static func coordinate(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }

    /// `URLSearchParams` encoding: a space is `+` and only ASCII letters,
    /// digits and `*-._` stay as they are.
    private static let formAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*-._ ")
}

// Reading lives in extensions so both types keep their memberwise
// initializers.

nonisolated extension PlaceMap {
    /// Keeps the places it can pin, and fails only when none is left.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let places = (try? container.decode(ReadableElements<Place>.self, forKey: .places))?.wrappedValue ?? []
        guard !places.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .places, in: container, debugDescription: "A map needs a place it can pin")
        }
        self.init(title: container.text(.title) ?? "Map", places: places)
    }
}

nonisolated extension Place {
    /// A place needs a name and coordinates on the globe. A rating outside
    /// (0, 5] is left off, as is a marker that is not one digit, letter or emoji.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let name = container.text(.name),
              let latitude = container.finite(.latitude), abs(latitude) <= 90,
              let longitude = container.finite(.longitude), abs(longitude) <= 180
        else {
            throw DecodingError.dataCorruptedError(forKey: .name, in: container, debugDescription: "A place needs a name and coordinates")
        }
        self.init(
            name: name,
            latitude: latitude,
            longitude: longitude,
            address: container.text(.address),
            marker: container.text(.marker).flatMap { text in
                text.count == 1 && text.allSatisfy { $0.isLetter || $0.isNumber || $0.isSymbol } ? text : nil
            },
            note: container.text(.note),
            rating: container.finite(.rating).flatMap { $0 > 0 && $0 <= 5 ? $0 : nil },
            reviews: container.finite(.reviews).flatMap { $0 > 0 && $0 < Double(Int.max) ? Int($0.rounded()) : nil },
            price: container.text(.price)
        )
    }
}

private extension KeyedDecodingContainer {
    /// Trimmed text, or nil when the field is missing, blank or not text.
    nonisolated func text(_ key: Key) -> String? {
        let value = (try? decodeIfPresent(String.self, forKey: key))??.trimmed
        return value?.isEmpty == false ? value : nil
    }

    /// A finite number, or nil when the field is missing or not a number.
    nonisolated func finite(_ key: Key) -> Double? {
        guard let value = (try? decodeIfPresent(Double.self, forKey: key)) ?? nil, value.isFinite else { return nil }
        return value
    }
}
