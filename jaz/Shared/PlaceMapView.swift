import MapKit
import SwiftUI

private let placeMapHeight: CGFloat = 240
/// How much room a fitted map leaves around its outermost pins.
private let placeMapPadding = 1.5
/// One place shows at street level.
private let placeStreetMeters: CLLocationDistance = 800
/// Focusing a place zooms in at least this far, as desktop's zoom 14.
private let placeFocusMeters: CLLocationDistance = 1_600

/// Places on a map with numbered pins and a strip of their cards, as desktop's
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
                Annotation(place.name, coordinate: place.coordinate, anchor: .center) {
                    PlacePin(number: index + 1, active: selected == index)
                        .accessibilityLabel("\(index + 1). \(place.name)")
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
            number: index + 1,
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
    var number: Int
    var active: Bool

    var body: some View {
        PlaceNumber(number: number, diameter: 24)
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

/// A place's number as its pin and its card show it.
private struct PlaceNumber: View {
    var number: Int
    var diameter: CGFloat

    var body: some View {
        Text("\(number)")
            .font(JazFont.ui(diameter / 2, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(JazTheme.onPrimary)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(JazTheme.primary))
    }
}

private struct PlaceCard: View {
    var place: Place
    var number: Int
    var active: Bool
    var findHighlight: TextFindHighlight?
    var onSelect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                Button(action: onSelect) {
                    HStack(alignment: .top, spacing: 10) {
                        PlaceNumber(number: number, diameter: 20)
                            .padding(.top, 1)
                        details
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(number). \(place.name)")
                .accessibilityValue(spokenDetails)
                .accessibilityHint("Shows this place on the map")

                if let url = place.url {
                    Button {
                        UIApplication.shared.open(url)
                    } label: {
                        Image(systemName: "globe")
                            .font(.jazSystem(13))
                            .foregroundStyle(JazTheme.ink3)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .padding(.top, -12)
                    .padding(.trailing, -12)
                    .accessibilityLabel("\(place.name) website")
                }
            }

            Spacer(minLength: 0)

            actions
                .padding(.leading, 26)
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
        [ratingText.map { "Rated \($0)" }, reviewsText.map { "\($0) reviews" }, place.category, place.price, place.address, place.note]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(highlightedInlineText(
                    place.name,
                    font: JazFont.ui(14, weight: .semibold),
                    color: JazTheme.ink,
                    findHighlight: findHighlight
                ))
                .lineLimit(1)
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
        let details = [place.category, place.price].compactMap { $0 }.joined(separator: " · ")
        if ratingText != nil || !details.isEmpty {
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
                    if !details.isEmpty {
                        Text("·")
                            .foregroundStyle(JazTheme.ink3)
                            .accessibilityHidden(true)
                    }
                }
                if !details.isEmpty {
                    Text(highlightedInlineText(details, font: JazFont.ui(12), color: JazTheme.ink2, findHighlight: findHighlight))
                        .lineLimit(1)
                }
            }
            .font(JazFont.ui(12))
            .monospacedDigit()
            .lineLimit(1)
        }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            Menu {
                Button("Apple Maps", systemImage: "map") {
                    place.mapItem.openInMaps(launchOptions: [
                        MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault,
                    ])
                }
                if let url = place.googleDirectionsURL {
                    Button("Google Maps", systemImage: "globe") {
                        UIApplication.shared.open(url)
                    }
                }
            } label: {
                PlaceActionLabel(title: "Directions", systemImage: "arrow.triangle.turn.up.right.diamond", prominent: true)
            }
            .accessibilityHint("Opens directions in Apple Maps or Google Maps")

            if let url = place.googleMapsURL {
                Button {
                    UIApplication.shared.open(url)
                } label: {
                    PlaceActionLabel(title: "Google Maps", systemImage: "arrow.up.right", prominent: false)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }
}

private struct PlaceActionLabel: View {
    var title: String
    var systemImage: String
    var prominent: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.jazSystem(11.5, weight: .medium))
            Text(title)
                .font(JazFont.ui(12.5, weight: .medium))
        }
        .foregroundStyle(prominent ? JazTheme.ink : JazTheme.ink2)
        .padding(.horizontal, 11)
        .frame(height: 30)
        .background(Capsule().fill(prominent ? JazTheme.surface2 : Color.clear))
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
