import Foundation
import WidgetKit

nonisolated struct ArtifactSnapshot: Codable, Sendable {
    let id: String
    let title: String
    let bundle: String
    let revision: Int
    let widget: ArtifactLayout
    var state: [String: Int]?
    var readOnly: Bool?

    var isSupported: Bool {
        let fields = widget.fields ?? [:]
        guard widget.format == "jaz-widget/2", revision >= 0, !bundle.isEmpty,
              fields.count <= 16, fields.count == (state?.count ?? 0) else { return false }
        for (key, field) in fields {
            guard key.wholeMatch(of: /[a-z][a-z0-9_]{0,31}/) != nil,
                  let value = state?[key], field.accepts(value) else { return false }
        }
        return widget.roots.allSatisfy {
            var budget = 32
            return $0.fits(depth: 6, budget: &budget)
        }
    }

    func value(_ node: ArtifactNode) -> Int? {
        if let key = node.field { return state?[key] }
        return node.value
    }

    func permits(_ action: ArtifactAction, field: String) -> Bool {
        guard readOnly != true, let definition = widget.fields?[field],
              widget.declares(action, field: field) else { return false }
        switch (definition.kind, action) {
        case (.counter, .increment), (.counter, .decrement), (.toggle, .toggle), (.cycle, .cycle): return true
        default: return false
        }
    }

    func canTap(_ action: ArtifactAction, field: String) -> Bool {
        guard permits(action, field: field), let value = state?[field], let definition = widget.fields?[field] else { return false }
        guard definition.kind == .counter else { return true }
        let step = definition.step ?? 1
        guard let limit = definition.max, limit >= 0, step > 0 else { return false }
        return action == .increment ? value <= limit - step : value >= step
    }

    func reviewLink(from link: URL?) -> URL? {
        guard let link, widget.tool != nil, readOnly != true, widget.declares(.review, field: nil) else { return nil }
        return link.appending(queryItems: [URLQueryItem(name: "widgetReview", value: bundle)])
    }
}

nonisolated struct ArtifactLayout: Codable, Sendable {
    struct Field: Codable {
        enum Kind: String, Codable { case counter, toggle, cycle }
        let kind: Kind
        let initial: Int
        let max: Int?
        let step: Int?
        let choices: [String]?

        func accepts(_ value: Int) -> Bool {
            switch kind {
            case .counter:
                guard let max, (1...999_999).contains(max), (1...max).contains(step ?? 1) else { return false }
                return (0...max).contains(value)
            case .toggle:
                return value == 0 || value == 1
            case .cycle:
                guard let choices, (2...8).contains(choices.count) else { return false }
                return choices.indices.contains(value)
            }
        }
    }

    let format: String
    let small: ArtifactNode
    var medium: ArtifactNode?
    var large: ArtifactNode?
    var fields: [String: Field]?
    var tool: String?

    fileprivate var roots: [ArtifactNode] { [small, medium, large].compactMap { $0 } }

    fileprivate func declares(_ action: ArtifactAction, field: String?) -> Bool {
        roots.contains { $0.declares(action, field: field) }
    }

    func root(for family: WidgetFamily) -> ArtifactNode {
        switch family {
        case .systemLarge: large ?? medium ?? small
        case .systemMedium: medium ?? small
        default: small
        }
    }
}

nonisolated enum ArtifactAction: String, Codable {
    case increment, decrement, toggle, cycle, open, review
}

nonisolated struct ArtifactNode: Codable, Sendable {
    enum Kind: String, Codable {
        case vstack, hstack, list, text, metric, progress, chart, sparkline
        case checkbox, toggle, button, spacer, divider, symbol
    }
    enum Style: String, Codable { case title, headline, body, caption }

    let type: Kind
    var children: [ArtifactNode]?
    var spacing: Int?
    var text: String?
    var style: Style?
    var value: Int?
    var field: String?
    var unit: String?
    var goal: Int?
    var values: [Int]?
    var name: String?
    var action: ArtifactAction?
    var privacySensitive: Bool?

    fileprivate func declares(_ requested: ArtifactAction, field key: String?) -> Bool {
        switch type {
        case .vstack, .hstack, .list:
            children?.contains { $0.declares(requested, field: key) } == true
        case .toggle, .checkbox:
            field == key && requested == .toggle
        case .button:
            field == key && action == requested
        default:
            false
        }
    }

    fileprivate func fits(depth: Int, budget: inout Int) -> Bool {
        guard depth > 0, budget > 0, (0...16).contains(spacing ?? 0) else { return false }
        if let values {
            guard (2...30).contains(values.count), values.allSatisfy({ (0...999_999).contains($0) }) else { return false }
        }
        budget -= 1
        let children = children ?? []
        return children.count <= 8 && children.allSatisfy { $0.fits(depth: depth - 1, budget: &budget) }
    }
}
