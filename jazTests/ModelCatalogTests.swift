import XCTest
@testable import jaz

final class ModelCatalogTests: XCTestCase {
    func testDecodesNestedBackendReasoningCapabilities() throws {
        let data = Data(
            """
            {
              "value": "gpt-5.6-sol",
              "label": "GPT-5.6 Sol",
              "aliases": ["sol"],
              "description": "Most capable for the hardest tasks",
              "context_length": 400000,
              "openrouter_id": "openai/gpt-5.6-sol",
              "reasoning": {
                "status": "ready",
                "scope": "provider",
                "efforts": ["low", "high", "xhigh"],
                "default_effort": "high",
                "mandatory": true
              }
            }
            """.utf8
        )

        let model = try JSONDecoder().decode(ModelCatalogEntry.self, from: data)

        XCTAssertEqual(model.value, "gpt-5.6-sol")
        XCTAssertEqual(model.contextLength, 400_000)
        XCTAssertEqual(model.reasoning.status, .ready)
        XCTAssertEqual(model.reasoning.scope, .provider)
        XCTAssertEqual(model.reasoning.efforts, ["low", "high", "xhigh"])
        XCTAssertEqual(model.reasoning.defaultEffort, "high")
        XCTAssertEqual(model.reasoning.mandatory, true)
    }

    func testCatalogUsesAliasesAndBackendReasoningOptions() {
        let model = ModelCatalogEntry(
            value: "gpt-5.6-sol",
            label: "GPT-5.6 Sol",
            aliases: ["sol"],
            contextLength: nil,
            openRouterID: nil,
            reasoning: ModelReasoningCapabilities(
                status: .ready,
                scope: .provider,
                efforts: ["low", "xhigh"],
                defaultEffort: "xhigh",
                mandatory: nil
            )
        )

        XCTAssertEqual(NewChatModelCatalog.model(for: "sol", models: [model])?.value, model.value)
        XCTAssertEqual(
            NewChatModelCatalog.reasoningAvailability(
                agentOptions: [ReasoningEffortOption(value: "medium", label: "Medium")],
                model: "sol",
                models: [model]
            ).options.map(\.value),
            ["low", "xhigh"]
        )
    }

    func testPendingReasoningCapabilityRemainsTypedInsteadOfLookingUnsupported() {
        let model = ModelCatalogEntry(
            value: "pending-model",
            label: "Pending",
            aliases: nil,
            contextLength: nil,
            openRouterID: nil,
            reasoning: ModelReasoningCapabilities(
                status: .pending,
                scope: .agent,
                efforts: nil,
                defaultEffort: nil,
                mandatory: nil
            )
        )

        let availability = NewChatModelCatalog.reasoningAvailability(
            agentOptions: [ReasoningEffortOption(value: "high", label: "High")],
            model: model.value,
            models: [model]
        )

        XCTAssertEqual(availability, .pending)
        XCTAssertTrue(availability.options.isEmpty)
    }

    @MainActor
    func testNewChatResolvesEffortAcrossSavedSettingsModelChangesAndSelection() throws {
        var settings = try JSONDecoder().decode(
            AgentSettings.self,
            from: Data(
                """
                {
                  "agents": ["codex"],
                  "acp": {
                    "codex": {"enabled": true, "model": "sol", "reasoning_effort": "high"}
                  },
                  "acp_options": {
                    "codex": {
                      "models": [
                        {
                          "value": "gpt-6.1-sol", "label": "GPT-6.1 Sol", "aliases": ["sol"],
                          "reasoning": {
                            "status": "ready", "efforts": ["low", "medium", "high", "xhigh"],
                            "default_effort": "low"
                          }
                        },
                        {
                          "value": "gpt-6.3-astra", "label": "GPT-6.3 Astra",
                          "reasoning": {
                            "status": "ready", "efforts": ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"],
                            "default_effort": "medium"
                          }
                        }
                      ]
                    }
                  }
                }
                """.utf8
            )
        )
        let suite = "ModelCatalogTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferences(defaults: defaults)
        let configuration = NewChatConfiguration(initialProjectPath: nil)

        configuration.reconcile(settings: settings, projects: [], preferences: preferences)
        XCTAssertEqual(configuration.effectiveReasoningEffort, "high")
        XCTAssertEqual(configuration.reasoningEffortLabel, "High")
        XCTAssertEqual(configuration.reasoningEffortToSend, "")
        XCTAssertEqual(configuration.reasoningEffortOptions.map(\.value), ["low", "medium", "high", "xhigh"])

        configuration.selectedModel = "gpt-6.3-astra"
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.reasoningEffortLabel, "High")
        XCTAssertEqual(configuration.reasoningEffortToSend, "")
        configuration.selectedModel = ""

        configuration.selectedReasoningEffort = "low"
        XCTAssertEqual(configuration.reasoningEffortLabel, "Low")
        XCTAssertEqual(configuration.reasoningEffortToSend, "low")
        configuration.selectedReasoningEffort = ""
        settings.acp["codex"]?.reasoningEffort = ""
        configuration.reconcile(settings: settings, projects: [], preferences: preferences)
        XCTAssertEqual(configuration.effectiveReasoningEffort, "low")
        XCTAssertEqual(configuration.reasoningEffortLabel, "Low")
        XCTAssertEqual(configuration.reasoningEffortToSend, "")

        configuration.selectedModel = "gpt-6.3-astra"
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.effectiveReasoningEffort, "medium")
        XCTAssertEqual(configuration.reasoningEffortLabel, "Medium")
        XCTAssertEqual(configuration.reasoningEffortToSend, "")

        configuration.selectedReasoningEffort = "max"
        XCTAssertEqual(configuration.reasoningEffortLabel, "Max")
        XCTAssertEqual(configuration.reasoningEffortToSend, "max")
        configuration.selectedReasoningEffort = "ultra"
        XCTAssertEqual(configuration.reasoningEffortLabel, "Ultra")
        XCTAssertEqual(configuration.reasoningEffortToSend, "ultra")
        configuration.selectedReasoningEffort = "persistent"
        XCTAssertEqual(configuration.reasoningEffortLabel, "Persistent")
        XCTAssertEqual(configuration.reasoningEffortToSend, "persistent")
        configuration.selectedReasoningEffort = ""
        settings.acpOptions?["codex"]?.models?[1].reasoning.defaultEffort = nil
        configuration.reconcile(settings: settings, projects: [], preferences: preferences)
        XCTAssertEqual(configuration.effectiveReasoningEffort, "")
        XCTAssertEqual(configuration.reasoningEffortLabel, "")
        XCTAssertEqual(configuration.reasoningEffortToSend, "")

        settings.acpOptions?["codex"]?.models?[1].reasoning.automatic = true
        configuration.reconcile(settings: settings, projects: [], preferences: preferences)
        XCTAssertEqual(configuration.effectiveReasoningEffort, "none")
        XCTAssertEqual(configuration.reasoningEffortLabel, "Automatic")
        XCTAssertEqual(configuration.reasoningEffortToSend, "")

        settings.acpOptions?["codex"]?.models?[1].reasoning.automatic = false
        settings.acpOptions?["codex"]?.models?[1].reasoning.efforts = ["high"]
        configuration.reconcile(settings: settings, projects: [], preferences: preferences)
        XCTAssertEqual(configuration.effectiveReasoningEffort, "")
        XCTAssertEqual(configuration.reasoningEffortLabel, "")
        XCTAssertEqual(configuration.reasoningEffortToSend, "")
    }

    @MainActor
    func testPendingReasoningPreservesRequestedEffortAndBlocksLaunch() throws {
        let settings = try JSONDecoder().decode(
            AgentSettings.self,
            from: Data(
                """
                {
                  "agents": ["codex"],
                  "acp": {
                    "codex": {
                      "enabled": true,
                      "model": "pending-model",
                      "reasoning_effort": "high"
                    }
                  },
                  "acp_options": {
                    "codex": {
                      "reasoning_efforts": [{"value": "high", "label": "High"}],
                      "models": [{
                        "value": "pending-model",
                        "label": "Pending",
                        "reasoning": {"status": "pending"}
                      }]
                    }
                  }
                }
                """.utf8
            )
        )
        let suite = "ModelCatalogTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferences(defaults: defaults)
        let configuration = NewChatConfiguration(initialProjectPath: nil)

        configuration.reconcile(settings: settings, projects: [], preferences: preferences)
        XCTAssertTrue(configuration.reasoningLaunchBlocked)
        XCTAssertEqual(configuration.effectiveReasoningEffort, "high")
        XCTAssertEqual(configuration.reasoningEffortToSend, "high")

        configuration.selectedReasoningEffort = "xhigh"
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.selectedReasoningEffort, "xhigh")
        XCTAssertTrue(configuration.reasoningLaunchBlocked)
    }
}
