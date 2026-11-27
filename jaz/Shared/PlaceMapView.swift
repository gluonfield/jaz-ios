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
        if !map.places.isEmpty {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            caption
            canvas
            cards
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: selected) { _, index in
            if let index { focus(on: index) }
        }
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
        Map(position: $camera, interactionModes: [.pan, .zoom], selection: $selected) {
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
            // A card already selected centres its pin again after the map moved.
            if selected == index { focus(on: index) } else { selected = index }
        }
        .id(index)
    }

    private func focus(on index: Int) {
        guard map.places.indices.contains(index) else { return }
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
        ZStack {
            Circle().fill(JazTheme.bg)
            Circle().fill(JazTheme.primary).padding(2)
            Text("\(number)")
                .font(JazFont.ui(11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(JazTheme.onPrimary)
        }
        .frame(width: 28, height: 28)
        .compositingGroup()
        .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
        .scaleEffect(active ? 1.25 : 1)
        .animation(.easeOut(duration: 0.15), value: active)
        .padding(8)
        .contentShape(Circle())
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
                        Text("\(number)")
                            .font(JazFont.ui(10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(JazTheme.onPrimary)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(JazTheme.primary))
                            .padding(.top, 1)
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
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(number). \(place.name)")
                .accessibilityValue(spokenFacts)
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

            VStack(alignment: .leading, spacing: 4) {
                if let address = place.address {
                    Text(highlightedInlineText(address, font: JazFont.ui(12), color: JazTheme.ink3, findHighlight: findHighlight))
                        .lineLimit(2)
                }
                if let note = place.note {
                    Text(highlightedInlineText(note, font: JazFont.ui(12.5), color: JazTheme.ink2, findHighlight: findHighlight))
                        .lineLimit(2)
                }
            }
            .padding(.leading, 30)
            .padding(.top, place.address == nil && place.note == nil ? 0 : 6)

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
        .contentShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous))
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .contain)
    }

    private var ratingText: String? {
        place.rating?.formatted(.number.precision(.fractionLength(1)))
    }

    private var reviewsText: String? {
        place.reviews?.formatted(.number.notation(.compactName))
    }

    private var spokenFacts: String {
        [ratingText.map { "Rated \($0)" }, reviewsText.map { "\($0) reviews" }, place.category, place.price]
            .compactMap { $0 }
            .joined(separator: ", ")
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
        guard places.count > 1, let first = places.first else {
            return Self.region(around: places.first?.coordinate ?? CLLocationCoordinate2D(), meters: placeStreetMeters)
        }
        let latitudes = places.map(\.latitude)
        var longitudes = places.map(\.longitude)
        // Places either side of the antimeridian fit across it, not around the world.
        if (longitudes.max() ?? 0) - (longitudes.min() ?? 0) > 180 {
            longitudes = longitudes.map { $0 < 0 ? $0 + 360 : $0 }
        }
        let south = latitudes.min() ?? first.latitude
        let north = latitudes.max() ?? first.latitude
        let west = longitudes.min() ?? first.longitude
        let east = longitudes.max() ?? first.longitude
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
