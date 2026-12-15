import MapKit
import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// Maps the agent shows with `show_map`, and `jaz-map` fences, read and drawn
/// as desktop's `lib/maps.ts` and `MapBlock` do.
@MainActor
final class PlaceMapTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    // MARK: Reading

    func testTheShowMapEventReadsAsNumberedPlaces() throws {
        let event = try JSONDecoder().decode(SessionEvent.self, from: Data(#"""
        {"seq":3,"session_id":"thread","type":"artifact","at":"2026-11-27T12:00:03Z","artifact":{"kind":"map","presented":true,"map":{
         "title":"Around King's Cross",
         "places":[{"name":"Unresolved","latitude":null,"longitude":null},
          {"name":"Caravan King's Cross","latitude":51.5357,"longitude":-0.125,
          "address":"1 Granary Square, London N1C 4AA","marker":"☕️","note":"Roastery with a terrace",
          "rating":4.4,"reviews":3100,"price":"££","url":" https://caravanandco.com/kings-cross "},
          {"name":"Placeholder","latitude":0,"longitude":0,"address":"5 Stable Street, London"},
          {"name":"Dishoom","latitude":51.5362,"longitude":-0.1258}]}}}
        """#.utf8))

        guard case let .map(map) = event.presentation?.surface else {
            return XCTFail("A map presentation draws a map, not \(String(describing: event.presentation?.surface))")
        }
        XCTAssertEqual(map.title, "Around King's Cross")
        XCTAssertEqual(map.places.map(\.name), ["Caravan King's Cross", "Dishoom"], "Place order is pin order")
        XCTAssertEqual(map.places[0], Place(
            name: "Caravan King's Cross",
            latitude: 51.5357,
            longitude: -0.125,
            address: "1 Granary Square, London N1C 4AA",
            marker: "☕️",
            note: "Roastery with a terrace",
            rating: 4.4,
            reviews: 3100,
            price: "££",
            url: URL(string: "https://caravanandco.com/kings-cross")
        ))
        XCTAssertEqual(map.places[1], Place(name: "Dishoom", latitude: 51.5362, longitude: -0.1258))
    }

    func testOnlyPinnablePlacesAreKept() throws {
        let map = try XCTUnwrap(fencedMap("jaz-map", code: #"""
        {"title":"  ","places":[
          {"name":"  ","latitude":1,"longitude":1},
          {"name":"No coordinates","address":"Somewhere"},
          {"name":"Null pair","latitude":null,"longitude":null},
          {"name":"Half a pair","latitude":51.5},
          {"name":"Placeholder","latitude":0,"longitude":0,"address":"1 Test Road, London"},
          {"name":"Equator","latitude":0,"longitude":30,"address":"Equator Road"},
          {"name":"Meridian","latitude":51.5,"longitude":0,"address":"Greenwich"},
          {"name":"Off the globe","latitude":91,"longitude":0},
          {"name":"Wrong way round","latitude":0,"longitude":-181},
          {"name":"Text for numbers","latitude":"51.5","longitude":"-0.1"},
          "not a place",
          {"name":" Kept ","latitude":-33.8568,"longitude":151.2153,"address":"  ","rating":5.2,"reviews":12.6,"price":""},
          {"name":"Unrated","latitude":0,"longitude":0,"rating":0,"reviews":-3},
          {"name":"Rated","latitude":0,"longitude":0,"rating":5,"reviews":12.4}
        ]}
        """#))

        XCTAssertEqual(map.title, "Map", "An untitled map is called Map")
        XCTAssertEqual(map.places, [
            Place(name: "Equator", latitude: 0, longitude: 30, address: "Equator Road"),
            Place(name: "Meridian", latitude: 51.5, longitude: 0, address: "Greenwich"),
            Place(name: "Kept", latitude: -33.8568, longitude: 151.2153, reviews: 13),
            Place(name: "Unrated", latitude: 0, longitude: 0),
            Place(name: "Rated", latitude: 0, longitude: 0, rating: 5, reviews: 12),
        ])
    }

    /// As desktop's `lib/maps.ts`: a marker is one digit, letter or emoji.
    func testAPinShowsItsOneCharacterMarkerOrItsNumber() throws {
        let markers = [#"" A ""#, #""é""#, #""7""#, #""☕️""#, #""🇬🇧""#, #""👨‍👩‍👧""#, #""1️⃣""#, #""AB""#, #""10""#, #""☕☕""#, #""-""#, #""\u200d""#, #""""#, "5"]
        let places = markers.map { #"{"name":"Stop","latitude":1,"longitude":1,"marker":\#($0)}"# }.joined(separator: ",")
        let map = try XCTUnwrap(fencedMap("jaz-map", code: #"{"title":"Stops","places":[\#(places)]}"#))
        XCTAssertEqual(map.places.indices.map(map.markerLabel), ["A", "é", "7", "☕️", "🇬🇧", "👨‍👩‍👧", "1️⃣", "8", "9", "10", "11", "12", "13", "14"])
    }

    /// A map with nothing to pin, or a kind this build does not know, costs
    /// only its own row, whatever it carries.
    func testUnknownKindsAndEmptyMapsAreSkippedAndTheirNeighboursDraw() throws {
        let page = try JSONDecoder().decode(SessionMessagesPayload.self, from: Data(#"""
        {"session":{"id":"thread","slug":"thread","status":"idle","runtime":"acp","created_at":"2026-11-27T12:00:00Z","updated_at":"2026-11-27T12:00:00Z","last_attention_at":"2026-11-27T12:00:00Z"},
         "messages":[],
         "events":[
          {"seq":1,"session_id":"thread","type":"artifact","at":"2026-11-27T12:00:01Z","artifact":{"kind":"globe","presented":true,"artifact":"spinning","view":7,"map":{"title":"Not this one"}}},
          {"seq":2,"session_id":"thread","type":"artifact","at":"2026-11-27T12:00:02Z","artifact":{"kind":"map","map":{"title":"Nowhere","places":[{"name":"Lost"}]}}},
          {"seq":3,"session_id":"thread","type":"artifact","at":"2026-11-27T12:00:03Z","artifact":{"kind":"map","map":"garbled"}},
          {"seq":4,"session_id":"thread","type":"artifact","at":"2026-11-27T12:00:04Z","artifact":{"kind":"artifact","artifact":{"title":"Delivery flow","widget_code":"<svg/>"}}},
          {"seq":5,"session_id":"thread","type":"artifact","at":"2026-11-27T12:00:05Z","artifact":{"kind":"map","map":{"title":"Somewhere","places":[{"name":"Found","latitude":1,"longitude":2}]}}}
         ]}
        """#.utf8))
        let events = try XCTUnwrap(page.events)
        XCTAssertEqual(events.map(\.seq), [1, 2, 3, 4, 5], "Every event is read")

        let timeline = TimelineBuilder.build(messages: [], events: events, sessionID: "thread")
        let drawn = timeline.items.compactMap { item -> String? in
            guard case let .event(event, _) = item else { return nil }
            switch event.presentation?.surface {
            case let .artifact(artifact): return "artifact \(artifact.title)"
            case let .map(map): return "map \(map.title) \(map.places.map(\.name))"
            default: return "row \(event.seq ?? 0)"
            }
        }
        XCTAssertEqual(drawn, ["artifact Delivery flow", #"map Somewhere ["Found"]"#])
    }

    /// A stored thread keeps its map exactly as it was shown.
    func testAMapSurvivesTheThreadCache() throws {
        let original = try JSONDecoder().decode(SessionEvent.self, from: Data(#"""
        {"seq":3,"session_id":"thread","type":"artifact","at":"2026-11-27T12:00:03Z","artifact":{"kind":"map","map":{"title":"Coffee","places":[
         {"name":"Caravan","latitude":51.5357,"longitude":-0.125,"address":"1 Granary Square, London","marker":"C","rating":4.4,"reviews":3100}]}}}
        """#.utf8))
        let stored = try JSONEncoder().encode(original)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: stored) as? [String: Any])
        let presentation = try XCTUnwrap(object["artifact"] as? [String: Any])
        let place = try XCTUnwrap(((presentation["map"] as? [String: Any])?["places"] as? [[String: Any]])?.first)
        XCTAssertEqual(presentation["kind"] as? String, "map")
        XCTAssertEqual(Set(place.keys), ["name", "latitude", "longitude", "address", "marker", "rating", "reviews"], "Empty fields are left out, as the backend writes them")

        XCTAssertEqual(try JSONDecoder().decode(SessionEvent.self, from: stored), original)
    }

    // MARK: Links

    func testExternalMapsOpenTheDisplayedPinEvenWithAnAddress() {
        let place = Place(name: "Caravan", latitude: 51.5357, longitude: -0.1253, address: "1 Granary Square, London")
        XCTAssertEqual(place.googleMapsURL?.absoluteString, "https://www.google.com/maps/search/?api=1&query=51.5357%2C-0.1253")
        let origin = Place(name: "Null Island", latitude: 0, longitude: 0)
        XCTAssertEqual(origin.googleMapsURL?.absoluteString, "https://www.google.com/maps/search/?api=1&query=0%2C0")

        let nearMeridian = Place(name: "Crossing", latitude: -0.0, longitude: -0.0000001)
        XCTAssertEqual(nearMeridian.googleMapsURL?.absoluteString, "https://www.google.com/maps/search/?api=1&query=0%2C-0.0000001")

        let item = place.mapItem
        XCTAssertEqual(item.name, "Caravan")
        XCTAssertEqual(item.location.coordinate.latitude, 51.5357, accuracy: 1e-9)
        XCTAssertEqual(item.location.coordinate.longitude, -0.1253, accuracy: 1e-9)
        XCTAssertEqual(item.address?.fullAddress, "1 Granary Square, London")
    }

    // MARK: Camera

    func testOnePlaceShowsAtStreetLevelAndSeveralFitWithRoom() {
        let one = PlaceMap(title: "One", places: [Place(name: "Caravan", latitude: 51.5357, longitude: -0.125)]).fittingRegion
        XCTAssertEqual(one.center.latitude, 51.5357, accuracy: 1e-9)
        XCTAssertEqual(one.span.latitudeDelta * 111_000, 800, accuracy: 20, "One place is framed street by street")

        let places = [
            Place(name: "West", latitude: 51.50, longitude: -0.20),
            Place(name: "East", latitude: 51.52, longitude: -0.10),
            Place(name: "North", latitude: 51.56, longitude: -0.15),
        ]
        let several = PlaceMap(title: "Several", places: places).fittingRegion
        for place in places {
            XCTAssertLessThan(abs(place.latitude - several.center.latitude), several.span.latitudeDelta / 2 * 0.8, place.name)
            XCTAssertLessThan(abs(place.longitude - several.center.longitude), several.span.longitudeDelta / 2 * 0.8, place.name)
        }

        let pacific = PlaceMap(title: "Pacific", places: [
            Place(name: "Fiji", latitude: -17.7, longitude: 178.0),
            Place(name: "Samoa", latitude: -13.8, longitude: -172.1),
        ]).fittingRegion
        XCTAssertLessThan(pacific.span.longitudeDelta, 20, "Places either side of the date line fit across it")
        XCTAssertGreaterThan(abs(pacific.center.longitude), 170)
    }

    // MARK: Markdown

    func testAPlaceLinksOnlyToAPageOnTheWeb() throws {
        let map = try XCTUnwrap(fencedMap("jaz-map", code: #"""
        {"title":"Links","places":[
          {"name":"Website","latitude":1,"longitude":1,"url":" https://caravanandco.com/kings-cross "},
          {"name":"Menu","latitude":1,"longitude":1,"url":"http://example.com/menu"},
          {"name":"Script","latitude":1,"longitude":1,"url":"javascript:alert(1)"},
          {"name":"File transfer","latitude":1,"longitude":1,"url":"ftp://example.com/menu"},
          {"name":"No scheme","latitude":1,"longitude":1,"url":"caravan.co.uk"},
          {"name":"Number","latitude":1,"longitude":1,"url":7}]}
        """#))
        XCTAssertEqual(map.places.map(\.url?.absoluteString), ["https://caravanandco.com/kings-cross", "http://example.com/menu", nil, nil, nil, nil])
    }

    func testAJazMapFenceReadsOnlyAWholeMap() {
        let body = #"{"title":"Coffee","places":[{"name":"Caravan","latitude":51.5357,"longitude":-0.125}]}"#
        XCTAssertEqual(fencedMap("jaz-map", code: body)?.places.map(\.name), ["Caravan"])
        XCTAssertEqual(fencedMap(" JAZ-MAP  Coffee ", code: body)?.title, "Coffee")
        XCTAssertNil(fencedMap("json", code: body))
        XCTAssertNil(fencedMap(nil, code: body))
        XCTAssertNil(fencedMap("jaz-map", code: String(body.dropLast(4))), "Half-streamed JSON stays code")
        XCTAssertNil(fencedMap("jaz-map", code: #"{"title":"Nowhere","places":[]}"#))
        XCTAssertNil(fencedMap("jaz-artifact Coffee", code: body), "An artifact fence is not read as a map")
    }

    func testAFenceDrawsTheMapLiveAndNamesItInACompactPreview() async throws {
        let message = "Here are the cafés.\n\n```jaz-map\n{\"title\":\"Coffee near King's Cross\",\"places\":[{\"name\":\"Caravan\",\"latitude\":51.5357,\"longitude\":-0.125}]}\n```"
        for mode in [MarkdownArtifactMode.source, .live] {
            try show(markdown: message, mode: mode)
            let drawn = await layoutSettles(try XCTUnwrap(window)) { self.mapView != nil }
            XCTAssertTrue(drawn, "A \(mode) message draws its map")
        }

        try show(markdown: message, mode: .preview)
        // Text recognition reads the middle dot as a bullet.
        let previewText = { (try? recognizedText(in: self.window!))?.replacingOccurrences(of: "•", with: "·") ?? "" }
        let named = await layoutSettles(try XCTUnwrap(window)) { previewText().contains("Coffee near King's Cross · Map") }
        XCTAssertTrue(named, "A preview names the map: \(previewText())")
        XCTAssertNil(mapView, "A compact preview starts no map")
    }

    // MARK: Interaction

    /// Selecting a pin centres it and brings its card into the strip's view.
    func testSelectingAPinCentresItAndBringsItsCardIntoView() async throws {
        let map = PlaceMap(title: "Around King's Cross", places: Self.kingsCross)
        try show(PlaceMapView(map: map).padding(16), size: CGSize(width: 390, height: 520))
        let ready = await layoutSettles(try XCTUnwrap(window)) { (self.mapView?.annotations.count ?? 0) == map.places.count }
        XCTAssertTrue(ready, "Every place has a pin")
        let mapView = try XCTUnwrap(self.mapView)
        let strip = try XCTUnwrap(window?.descendants(of: UIScrollView.self).first { $0.contentSize.width > $0.bounds.width + 1 })
        XCTAssertEqual(strip.contentOffset.x, 0, accuracy: 1)
        try await Task.sleep(for: .seconds(2))
        attachPicture(of: window, named: "Map · three places")

        let pin = try XCTUnwrap(mapView.annotations.first { $0.coordinate.latitude == Self.kingsCross[2].latitude })
        mapView.selectAnnotation(pin, animated: false)
        let revealed = await layoutSettles(try XCTUnwrap(window), within: .seconds(4)) {
            strip.contentOffset.x > strip.bounds.width * 0.5 && self.isCentred(mapView, on: Self.kingsCross[2])
        }
        XCTAssertTrue(revealed, "Pin 3 scrolls its card into view and centres: offset \(strip.contentOffset.x), centre \(mapView.region.center)")
        try await Task.sleep(for: .seconds(2))
        attachPicture(of: window, named: "Map · pin 3 selected")

        window?.overrideUserInterfaceStyle = .dark
        try await Task.sleep(for: .seconds(3))
        attachPicture(of: window, named: "Map · pin 3 selected · dark")
    }

    /// Each card opens its place in a maps app from one menu, and a place
    /// with a link has a Website button beside it that opens that link.
    func testEachCardOffersMapsAndItsWebsiteWhereItHasOne() async throws {
        var opened: [URL] = []
        let map = PlaceMap(title: "Around King's Cross", places: Self.kingsCross)
        try show(
            PlaceMapView(map: map)
                .padding(16)
                .environment(\.openURL, OpenURLAction { url in
                    opened.append(url)
                    return .handled
                }),
            size: CGSize(width: 390, height: 520)
        )
        let window = try XCTUnwrap(self.window)
        let pressed = await window.activate("Caravan King's Cross website")
        XCTAssertTrue(pressed, "Caravan has a Website button")
        XCTAssertEqual(opened, [try XCTUnwrap(Self.kingsCross[0].url)])
        for place in Self.kingsCross {
            XCTAssertTrue(window.containsAccessibilityElement("Open \(place.name) in Maps"), "\(place.name) has a Maps menu")
            XCTAssertEqual(window.containsAccessibilityElement("\(place.name) website"), place.url != nil, "\(place.name) shows Website only with a link")
        }
        try await Task.sleep(for: .seconds(2))
        attachPicture(of: window, named: "Map cards · Maps and Website · light")
        window.overrideUserInterfaceStyle = .dark
        try await Task.sleep(for: .seconds(3))
        attachPicture(of: window, named: "Map cards · Maps and Website · dark")
    }

    // MARK: Transcript

    /// The map stays with the answer and the tool that located the places
    /// folds into "Worked for", along with a map the agent went on to redraw.
    func testAChatShowsOneMapWithTheAnswerOutsideTheWorkFold() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/threads/thread/queue" {
                return (200, Data(ThreadWireFixture.queue().utf8))
            }
            return request.url?.path == "/v1/threads/thread/messages" ? (200, Data(Self.coffeeThread.utf8)) : (200, Data("{}".utf8))
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PlaceMapTests.\(UUID().uuidString)"))
        let connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).maps.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let toasts = ToastStore()
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        defer {
            streams.clear()
            sessions.reset()
            connection.signOut()
            transport.invalidateAndCancel()
            StubBackendURLProtocol.handler = nil
        }

        let page = try JSONDecoder().decode(SessionMessagesPayload.self, from: Data(Self.coffeeThread.utf8))
        let timeline = TimelineBuilder.build(messages: page.messages ?? [], events: try XCTUnwrap(page.events), sessionID: "thread")
        let turn = try XCTUnwrap(timeline.turns.last)
        let sections = TranscriptTurnSections.inactiveSections(for: turn, timeline: timeline)
        let shapes = sections.map { section -> String in
            switch section {
            case let .work(items, _, _): return "work \(items.compactMap(Self.mapTitle))"
            case let .item(.message(message)): return "message \(message.role)"
            case let .item(item): return Self.mapTitle(item).map { "map \($0)" } ?? "text"
            }
        }
        XCTAssertEqual(
            shapes,
            ["message user", #"work ["Coffee"]"#, "map Coffee near King's Cross", "text"],
            "One fold for the work and the map it corrected, then the map and the answer"
        )

        for style in [UIUserInterfaceStyle.light, .dark] {
            let shown = try showInWindow(
                chatView(sessionID: "thread", connection: connection, sessions: sessions, streams: streams, toasts: toasts, defaults: defaults),
                size: CGSize(width: 402, height: 874)
            )
            window = shown.window
            shown.window.overrideUserInterfaceStyle = style
            let drawn = await layoutSettles(shown.window, within: .seconds(8)) {
                (self.mapView?.bounds.height ?? 0) > 200 && ((try? recognizedText(in: shown.window)) ?? "").contains("Maps")
            }
            XCTAssertTrue(drawn, "The map and its card draw in the thread")
            try await Task.sleep(for: .seconds(3))
            XCTAssertEqual(shown.window.descendants(of: MKMapView.self).count, 1, "The corrected map alone is drawn")
            let words = try recognizedText(in: shown.window)
            XCTAssertFalse(words.contains("Directions"), "Each card has one action: \(words)")
            XCTAssertTrue(words.contains("Worked for"), words)
            XCTAssertFalse(words.contains("Locating"), "The tool folds away: \(words)")
            XCTAssertTrue(words.contains("Caravan is the pick"), words)
            attachPicture(of: shown.window, named: "Thread with a map · \(style == .dark ? "dark" : "light")")
            shown.window.isHidden = true
        }
    }

    /// Only a map the agent redrew in the same turn gives way to the later one.
    func testEachTurnKeepsItsOwnMap() throws {
        let page = try JSONDecoder().decode(SessionMessagesPayload.self, from: Data(#"""
        {"session":{"id":"thread","slug":"thread","status":"idle","runtime":"acp","created_at":"2026-11-27T12:00:00Z","updated_at":"2026-11-27T12:00:00Z","last_attention_at":"2026-11-27T12:00:00Z"},
         "messages":[
          {"seq":1,"role":"user","content":"Lunch?","blocks":[],"created_at":"2026-11-27T12:00:01Z"},
          {"seq":2,"role":"user","content":"And dinner?","blocks":[],"created_at":"2026-11-27T12:00:03Z"}],
         "events":[
          {"seq":1,"session_id":"thread","type":"artifact","at":"2026-11-27T12:00:02Z","artifact":{"kind":"map","map":{"title":"Lunch","places":[{"name":"Caravan","latitude":51.5357,"longitude":-0.1253}]}}},
          {"seq":2,"session_id":"thread","type":"artifact","at":"2026-11-27T12:00:04Z","artifact":{"kind":"map","map":{"title":"Dinner","places":[{"name":"Dishoom","latitude":51.5362,"longitude":-0.1259}]}}}
         ]}
        """#.utf8))
        let timeline = TimelineBuilder.build(messages: try XCTUnwrap(page.messages), events: try XCTUnwrap(page.events), sessionID: "thread")
        let shown = timeline.turns.map { turn in
            TranscriptTurnSections.inactiveSections(for: turn, timeline: timeline).compactMap { section -> String? in
                guard case let .item(item) = section else { return nil }
                return Self.mapTitle(item)
            }
        }
        XCTAssertEqual(shown, [["Lunch"], ["Dinner"]])
    }

    // MARK: Support

    private static let kingsCross = [
        Place(name: "Caravan King's Cross", latitude: 51.5357, longitude: -0.1253, address: "1 Granary Square, London N1C 4AA", marker: "☕️", note: "Roastery in the old granary, with a terrace on the square.", rating: 4.4, reviews: 3100, price: "££", url: URL(string: "https://caravanandco.com/kings-cross")),
        Place(name: "Dishoom King's Cross", latitude: 51.5362, longitude: -0.1259, address: "5 Stable Street, London N1C 4AB", marker: "g", rating: 4.7, reviews: 18_400, price: "££"),
        Place(name: "Coal Drops Yard", latitude: 51.5355, longitude: -0.1262, address: "Stable Street, London N1C 4DQ", note: "Victorian coal stores, now shops under a kissing roof."),
    ]

    private static let coffeeThread = #"""
    {"session":{"id":"thread","slug":"coffee","title":"Coffee near King's Cross","status":"idle","runtime":"acp","agent":"claude","created_at":"2026-11-27T12:00:00Z","updated_at":"2026-11-27T12:00:10Z","last_attention_at":"2026-11-27T12:00:10Z"},
     "messages":[{"seq":1,"role":"user","content":"Coffee near King's Cross?","blocks":[],"created_at":"2026-11-27T12:00:01Z"}],
     "events":[
      {"seq":2,"session_id":"thread","type":"artifact","at":"2026-11-27T12:00:02Z","artifact":{"kind":"map","presented":true,"map":{"title":"Coffee","places":[
       {"name":"Caravan","latitude":51.5101,"longitude":-0.1340,"address":"Granary Square, London"}]}}},
      {"seq":3,"session_id":"thread","type":"acp_tool","at":"2026-11-27T12:00:02Z","acp":{"id":"thread","slug":"coffee","agent":"claude","session_id":"native","state":"running","tool_calls":[{"id":"map","tool_name":"mcp__jaztools__show_map","title":"Locating cafés","status":"completed"}]}},
      {"seq":4,"session_id":"thread","type":"artifact","at":"2026-11-27T12:00:03Z","artifact":{"kind":"map","presented":true,"map":{"title":"Coffee near King's Cross","places":[
       {"name":"Caravan King's Cross","latitude":51.5357,"longitude":-0.1253,"address":"1 Granary Square, London N1C 4AA","note":"Roastery in the old granary, with a terrace on the square.","rating":4.4,"reviews":3100,"price":"££"},
       {"name":"Dishoom King's Cross","latitude":51.5362,"longitude":-0.1259,"address":"5 Stable Street, London N1C 4AB","rating":4.7,"reviews":18400,"price":"££"},
       {"name":"Coal Drops Yard","latitude":51.5355,"longitude":-0.1262,"address":"Stable Street, London N1C 4DQ"}]}}},
      {"seq":5,"session_id":"thread","type":"acp_tool","at":"2026-11-27T12:00:03Z","acp":{"id":"thread","slug":"coffee","agent":"claude","session_id":"native","state":"running","tool_calls":[{"id":"corrected","tool_name":"mcp__jaztools__show_map","title":"Locating cafés","status":"completed"}]}},
      {"seq":6,"session_id":"thread","type":"acp_message","content":"Caravan is the pick: good coffee and room to sit.","at":"2026-11-27T12:00:04Z","acp":{"id":"thread","slug":"coffee","agent":"claude","session_id":"native","state":"completed"}}
     ],
     "latest_event_seq":6,"history_revision":1,"has_earlier":false,"oldest_seq":0}
    """#

    private static func mapTitle(_ item: TimelineItem) -> String? {
        guard case let .event(event, _) = item, case let .map(map) = event.presentation?.surface else { return nil }
        return map.title
    }

    private func fencedMap(_ language: String?, code: String) -> PlaceMap? {
        guard case let .map(map)? = DocumentFileResolver.embed(language: language, code: code) else { return nil }
        return map
    }

    private var mapView: MKMapView? {
        window?.descendants(of: MKMapView.self).first
    }

    private func isCentred(_ mapView: MKMapView, on place: Place) -> Bool {
        abs(mapView.region.center.latitude - place.latitude) < 0.0004 && abs(mapView.region.center.longitude - place.longitude) < 0.0004
    }

    private func show(markdown: String, mode: MarkdownArtifactMode) throws {
        window?.isHidden = true
        let connection = ConnectionStore(
            settings: BackendSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: "PlaceMapTests.\(UUID().uuidString)"))),
            session: .shared
        )
        try show(
            MarkdownText(text: markdown)
                .environment(\.markdownArtifactMode, mode)
                .environment(SkillCatalogStore(connection: connection))
                .padding(16),
            size: CGSize(width: 390, height: 600)
        )
    }

    private func show(_ view: some View, size: CGSize) throws {
        window?.isHidden = true
        window = try showInWindow(view.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(JazTheme.bg), size: size).window
        window?.overrideUserInterfaceStyle = .light
    }
}
