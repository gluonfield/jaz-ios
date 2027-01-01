import Foundation

/// A bot's identity files: who it is, and what it knows.
nonisolated enum BotFileName: CaseIterable, Identifiable, Sendable {
    case instructions
    case memory

    var id: Self { self }

    var label: String {
        switch self {
        case .instructions: "Instructions"
        case .memory: "Memory"
        }
    }

    var about: String {
        switch self {
        case .instructions: "Who it is"
        case .memory: "What it knows"
        }
    }
}

/// One identity file; `version` is empty before it is first written.
nonisolated struct BotFile: Hashable, Sendable {
    enum Filename: String, CaseIterable, Sendable {
        case bots = "BOTS.md"
        case agents = "AGENTS.md"
        case memory = "MEMORY.md"
        case instructions = "instructions"
        case cloudBots = "bots"
        case cloudMemory = "memory"

        init?(wireName: String) {
            let needle = wireName.trimmed.lowercased()
            guard let match = Self.allCases.first(where: { $0.rawValue.lowercased() == needle }) else {
                return nil
            }
            self = match
        }

        var name: BotFileName {
            switch self {
            case .bots, .agents, .instructions, .cloudBots: .instructions
            case .memory, .cloudMemory: .memory
            }
        }
    }

    let filename: Filename
    let content: String
    let version: String
    let updatedAt: String?

    var name: BotFileName { filename.name }

    var updatedDate: Date? {
        ISODate.time(updatedAt)
    }
}
