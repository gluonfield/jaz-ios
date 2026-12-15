import CoreText
import MapKit
import SwiftUI

private let placeMapHeight: CGFloat = 240
/// How much room a fitted map leaves around its outermost pins.
private let placeMapPadding = 1.5
/// One place shows at street level.
private let placeStreetMeters: CLLocationDistance = 800
/// Focusing a place zooms in at least this far, as desktop's zoom 14.
private let placeFocusMeters: CLLocationDistance = 1_600

/// Places on a map with marked pins and a strip of their cards, as desktop's
/// `MapBlock`. Selecting a pin brings its card into view, and tapping a card
/// centres its pin.
struct PlaceMapView: View {
    var map: PlaceMap
    var findHighlight: TextFindHighlight?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var camera: MapCameraPosition
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var selected: Int?
    @State private var shownCard: Int?

    init(map: PlaceMap, findHighlight: TextFindHighlight? = nil) {
        self.map = map
        self.findHighlight = findHighlight
        _camera = State(initialValue: .region(map.fittingRegion))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            caption
            canvas
            cards
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // A reloaded document can put another map in this view.
        .onChange(of: map) { _, map in
            camera = .region(map.fittingRegion)
            selected = nil
            shownCard = nil
        }
    }

    private var caption: some View {
        HStack(spacing: 8) {
            Text(highlightedInlineText(
                map.title,
                font: JazFont.ui(13, weight: .medium),
                color: JazTheme.ink2,
                findHighlight: findHighlight
            ))
            .lineLimit(1)
            Spacer(minLength: 8)
            if map.places.count > 1 {
                Text("\(map.places.count) places")
                    .font(JazFont.ui(12))
                    .monospacedDigit()
                    .foregroundStyle(JazTheme.ink3)
            }
        }
    }

    private var canvas: some View {
        Map(position: $camera, interactionModes: [.pan, .zoom], selection: pinSelection) {
            ForEach(map.places.indices, id: \.self) { index in
                let place = map.places[index]
                let label = map.markerLabel(at: index)
                Annotation(place.name, coordinate: place.coordinate, anchor: .center) {
                    PlacePin(label: label, active: selected == index)
                        .accessibilityLabel("\(label). \(place.name)")
                }
                .annotationTitles(.hidden)
                .tag(index)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .onMapCameraChange(frequency: .onEnd) { context in
            visibleRegion = context.region
        }
        .frame(height: placeMapHeight)
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var cards: some View {
        if map.places.count == 1 {
            card(0)
        } else {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(map.places.indices, id: \.self) { index in
                        card(index)
                            .containerRelativeFrame(.horizontal) { width, _ in min(width * 0.84, 320) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $shownCard, anchor: .leading)
        }
    }

    private func card(_ index: Int) -> some View {
        PlaceCard(
            place: map.places[index],
            label: map.markerLabel(at: index),
            active: selected == index,
            findHighlight: findHighlight
        ) {
            select(index)
        }
        .id(index)
    }

    /// Tapping a pin selects it as a card does; tapping the map clears it.
    private var pinSelection: Binding<Int?> {
        Binding {
            selected
        } set: { index in
            if let index {
                select(index)
            } else {
                selected = nil
            }
        }
    }

    /// Centres a place's pin and brings its card into view. Selecting it
    /// again centres it again after the map moved.
    private func select(_ index: Int) {
        selected = index
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.45)) {
            camera = .region(map.focusRegion(on: map.places[index], from: visibleRegion))
            shownCard = index
        }
    }
}

private struct PlacePin: View {
    var label: String
    var active: Bool

    var body: some View {
        PlaceMarker(label: label, diameter: 24)
            .padding(2)
            .background(Circle().fill(JazTheme.bg))
            .compositingGroup()
            .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
            .scaleEffect(active ? 1.25 : 1)
            .animation(.easeOut(duration: 0.15), value: active)
            .padding(8)
            .contentShape(Circle())
    }
}

/// A place's marker as its pin and its card show it, centred by its ink,
/// where a line box leaves a "g" low.
private struct PlaceMarker: View {
    var label: String
    var diameter: CGFloat

    var body: some View {
        Text(label)
            .font(JazFont.ui(diameter / 2, weight: .semibold))
            .foregroundStyle(JazTheme.onPrimary)
            .offset(y: inkOffset)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(JazTheme.primary))
    }

    /// How far down the label moves to centre its ink in place of its line box.
    private var inkOffset: CGFloat {
        let font = JazFont.uiFont(diameter / 2, weight: .semibold)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [.font: font]))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        return CTLineGetImageBounds(line, nil).midY - (ascent - descent) / 2
    }
}

private struct PlaceCard: View {
    var place: Place
    var label: String
    var active: Bool
    var findHighlight: TextFindHighlight?
    var onSelect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onSelect) {
                details
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label). \(place.name)")
            .accessibilityValue(spokenDetails)
            .accessibilityHint("Shows this place on the map")

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                openInMaps
                if let url = place.url {
                    Link(destination: url) {
                        actionLabel("Website", symbol: "arrow.up.right")
                    }
                    .accessibilityLabel("\(place.name) website")
                }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .jazPanelBackground()
        .overlay {
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.ink.opacity(0.5), lineWidth: 1)
                .opacity(active ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: active)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
    }

    private var ratingText: String? {
        place.rating?.formatted(.number.precision(.fractionLength(1)))
    }

    private var reviewsText: String? {
        place.reviews?.formatted(.number.notation(.compactName))
    }

    private var spokenDetails: String {
        [ratingText.map { "Rated \($0)" }, reviewsText.map { "\($0) reviews" }, place.price, place.address, place.note]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    PlaceMarker(label: label, diameter: 20)
                    Text(highlightedInlineText(
                        place.name,
                        font: JazFont.ui(14, weight: .semibold),
                        color: JazTheme.ink,
                        findHighlight: findHighlight
                    ))
                    .lineLimit(1)
                }
                facts
            }
            if let address = place.address {
                Text(highlightedInlineText(address, font: JazFont.ui(12), color: JazTheme.ink3, findHighlight: findHighlight))
                    .lineLimit(2)
            }
            if let note = place.note {
                Text(highlightedInlineText(note, font: JazFont.ui(12.5), color: JazTheme.ink2, findHighlight: findHighlight))
                    .lineLimit(2)
            }
        }
    }

    @ViewBuilder
    private var facts: some View {
        if ratingText != nil || place.price != nil {
            HStack(spacing: 4) {
                if let ratingText {
                    Image(systemName: "star.fill")
                        .font(.jazSystem(9.5))
                        .foregroundStyle(JazTheme.accent)
                        .accessibilityHidden(true)
                    Text(ratingText)
                        .foregroundStyle(JazTheme.ink)
                    if let reviewsText {
                        Text("(\(reviewsText))")
                            .foregroundStyle(JazTheme.ink3)
                    }
                    if place.price != nil {
                        Text("·")
                            .foregroundStyle(JazTheme.ink3)
                            .accessibilityHidden(true)
                    }
                }
                if let price = place.price {
                    Text(highlightedInlineText(price, font: JazFont.ui(12), color: JazTheme.ink2, findHighlight: findHighlight))
                        .lineLimit(1)
                }
            }
            .font(JazFont.ui(12))
            .monospacedDigit()
            .lineLimit(1)
        }
    }

    /// One action, since both apps show the place and offer directions to it.
    private var openInMaps: some View {
        Menu {
            Button("Apple Maps") {
                place.mapItem.openInMaps()
            }
            if let url = place.googleMapsURL {
                Button("Google Maps") {
                    UIApplication.shared.open(url)
                }
            }
        } label: {
            actionLabel("Maps", symbol: "chevron.down")
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Open \(place.name) in Maps")
    }

    private func actionLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(JazFont.ui(12.5, weight: .medium))
            Image(systemName: symbol)
                .font(.jazSystem(10, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
        }
        .foregroundStyle(JazTheme.ink)
        .padding(.horizontal, 11)
        .frame(height: 30)
        .background(Capsule().fill(JazTheme.surface2))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

extension Place {
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// The place as Apple Maps opens it: its name at its coordinates, with
    /// its address when the agent gave one.
    var mapItem: MKMapItem {
        let item = MKMapItem(
            location: CLLocation(latitude: latitude, longitude: longitude),
            address: address.flatMap { MKAddress(fullAddress: $0, shortAddress: nil) }
        )
        item.name = name
        return item
    }
}

extension PlaceMap {
    /// One place at street level; several fitted with room around their pins.
    var fittingRegion: MKCoordinateRegion {
        let latitudes = places.map(\.latitude)
        var longitudes = places.map(\.longitude)
        // Places either side of the antimeridian fit across it, not around the world.
        if (longitudes.max() ?? 0) - (longitudes.min() ?? 0) > 180 {
            longitudes = longitudes.map { $0 < 0 ? $0 + 360 : $0 }
        }
        let south = latitudes.min() ?? 0
        let north = latitudes.max() ?? 0
        let west = longitudes.min() ?? 0
        let east = longitudes.max() ?? 0
        var centerLongitude = (west + east) / 2
        if centerLongitude > 180 { centerLongitude -= 360 }
        let center = CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: centerLongitude)
        let street = Self.region(around: center, meters: placeStreetMeters).span
        return MKCoordinateRegion(center: center, span: MKCoordinateSpan(
            latitudeDelta: min(max((north - south) * placeMapPadding, street.latitudeDelta), 170),
            longitudeDelta: min(max((east - west) * placeMapPadding, street.longitudeDelta), 360)
        ))
    }

    /// Centres a place, zooming in to at least street level as desktop does.
    func focusRegion(on place: Place, from visible: MKCoordinateRegion?) -> MKCoordinateRegion {
        let span = visible?.span ?? fittingRegion.span
        let focus = Self.region(around: place.coordinate, meters: placeFocusMeters).span
        return MKCoordinateRegion(center: place.coordinate, span: MKCoordinateSpan(
            latitudeDelta: min(span.latitudeDelta, focus.latitudeDelta),
            longitudeDelta: min(span.longitudeDelta, focus.longitudeDelta)
        ))
    }

    private static func region(around center: CLLocationCoordinate2D, meters: CLLocationDistance) -> MKCoordinateRegion {
        MKCoordinateRegion(center: center, latitudinalMeters: meters, longitudinalMeters: meters)
    }
}
