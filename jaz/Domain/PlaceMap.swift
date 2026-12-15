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
    var url: URL?

    var googleMapsURL: URL? {
        URL(string: "https://www.google.com/maps/search/?api=1&query=\(Self.coordinate(latitude))%2C\(Self.coordinate(longitude))")
    }

    private static func coordinate(_ value: Double) -> String {
        if value.isZero { return "0" }
        return value.formatted(.number
            .locale(Locale(identifier: "en_US_POSIX"))
            .grouping(.never)
            .precision(.significantDigits(1...17)))
    }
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
    /// (0, 5] is left off, as is a marker that is not one digit, letter or emoji
    /// and a url that is not an http or https page.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let address = container.text(.address)
        guard let name = container.text(.name),
              let latitude = container.finite(.latitude), abs(latitude) <= 90,
              let longitude = container.finite(.longitude), abs(longitude) <= 180,
              address == nil || latitude != 0 || longitude != 0
        else {
            throw DecodingError.dataCorruptedError(forKey: .name, in: container, debugDescription: "A place needs a name and coordinates")
        }
        self.init(
            name: name,
            latitude: latitude,
            longitude: longitude,
            address: address,
            marker: container.text(.marker).flatMap { text in
                text.count == 1 && text.allSatisfy { $0.isLetter || $0.isNumber || $0.isSymbol } ? text : nil
            },
            note: container.text(.note),
            rating: container.finite(.rating).flatMap { $0 > 0 && $0 <= 5 ? $0 : nil },
            reviews: container.finite(.reviews).flatMap { $0 > 0 && $0 < Double(Int.max) ? Int($0.rounded()) : nil },
            price: container.text(.price),
            url: container.text(.url).flatMap(URL.init(string:)).flatMap { url in
                url.host() != nil && ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? url : nil
            }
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
