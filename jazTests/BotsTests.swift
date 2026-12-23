import XCTest
@testable import jaz

/// The bot list as `GET /v1/bots` sends it: a pinned bot, a working bot whose
/// face a newer backend drew as an unknown shape, and a group.
private let botsFixture = #"""
{"bots":[
 {"id":"bot-a","kind":"bot","name":"Planner","avatar":{"shape":"blob","color":"teal"},"pinned":1,"unread":true,"status":"idle","preview":"Two emails need you today","updated_at":"2026-10-11T09:30:00Z","agent":"codex","model":"gpt-5","reasoning_effort":"medium"},
 {"id":"bot-b","kind":"bot","name":"Researcher","avatar":{"shape":"star","color":"purple"},"unread":false,"status":"running","updated_at":"2026-10-11T10:00:00Z","agent":"claude"},
 {"id":"group-1","kind":"group","name":"Discovery","avatar":{"shape":"hex","color":"purple"},"unread":false,"status":"idle","preview":"Planner: Done, see [@Researcher](bot:bot-b)","updated_at":"2026-10-11T10:05:00Z","members":["bot-a","bot-b"],"working":["bot-b"]}
]}
"""#

@MainActor
final class BotChatTests: XCTestCase {
    func testBotListDecodesTheServerShapeAndOrdersPinsBeforeActivity() throws {
        let bots = try XCTUnwrap(JSONDecoder().decode(BotsResponse.self, from: Data(botsFixture.utf8)).bots)

        XCTAssertEqual(bots.map(\.id), ["bot-a", "bot-b", "group-1"])
        XCTAssertEqual(bots[0].avatar, BotAvatar(shape: .blob, color: .teal))
        XCTAssertEqual(bots[0].reasoningEffort, "medium")
        XCTAssertEqual(bots[1].avatar.shape, .circle, "An unknown shape still draws a face")
        XCTAssertTrue(bots[1].isWorking)
        XCTAssertTrue(bots[2].isGroup)
        XCTAssertTrue(bots[2].isWorking, "A group works while any member does")

        XCTAssertEqual(BotDirectory.pinned(bots).map(\.id), ["bot-a"])
        XCTAssertEqual(BotDirectory.unpinned(bots).map(\.id), ["group-1", "bot-b"])
        XCTAssertEqual(BotDirectory.pinOrder(bots, setting: "group-1", pinned: true), ["bot-a", "group-1"])
        XCTAssertEqual(BotDirectory.pinOrder(bots, setting: "bot-a", pinned: false), [])
        XCTAssertEqual(
            BotDirectory.avatars(for: bots[2], in: bots),
            [bots[0].avatar, bots[1].avatar],
            "A group wears its first two members' faces"
        )
        XCTAssertEqual(BotDirectory.plainPreview(try XCTUnwrap(bots[2].preview)), "Planner: Done, see @Researcher")
        XCTAssertEqual(BotDirectory.mentionCandidates(for: bots[2], in: bots).map(\.id), ["bot-a", "bot-b"], "A group mentions its members")
        XCTAssertEqual(BotDirectory.mentionCandidates(for: bots[0], in: bots).map(\.id), ["bot-b"], "A bot mentions the other bots")
        XCTAssertEqual(BotDirectory.groupCandidates(bots).map(\.id), ["bot-b", "bot-a"], "A pinned bot can join a group")
        XCTAssertEqual(BotDirectory.groupCandidates(bots, excluding: ["bot-b"]).map(\.id), ["bot-a"])
        XCTAssertEqual(bots.map { $0.indicator(faceMoves: true) }, [.unread, nil, nil], "A moving face shows its own work")
        XCTAssertEqual(bots.map { $0.indicator(faceMoves: false) }, [.unread, .working, .working], "A still face leaves work to a dot")
    }

    func testAQuestionWaitingWinsOverWorkAndTheMainBotIsMarked() throws {
        let json = #"""
        {"bots":[
         {"id":"prime","kind":"bot","name":"Prime","avatar":{"shape":"squircle","color":"amber"},"main":true,"unread":false,"status":"running","waiting":true,"created_at":"2026-10-18T08:00:00Z","updated_at":"2026-10-18T10:00:00Z"},
         {"id":"sleeper","kind":"bot","name":"Sleeper","avatar":{"shape":"cloud","color":"blue"},"unread":true,"status":"idle","away":true,"updated_at":"2026-10-18T10:00:00Z"},
         {"id":"busy","kind":"bot","name":"Busy","avatar":{"shape":"cloud","color":"blue"},"unread":false,"status":"running","away":true,"updated_at":"2026-10-18T10:00:00Z"},
         {"id":"broken","kind":"bot","name":"Broken","avatar":{"shape":"drop","color":"red"},"unread":false,"status":"error","updated_at":"2026-10-18T10:00:00Z"}
        ]}
        """#
        let bots = try XCTUnwrap(JSONDecoder().decode(BotsResponse.self, from: Data(json.utf8)).bots)

        XCTAssertEqual(bots.map(\.mood), [.waiting, .away, .working, .failed], "A working bot shows its work even while away")
        XCTAssertEqual(bots.map { $0.indicator(faceMoves: true) }, [.waiting, .unread, nil, .failed])
        XCTAssertEqual(bots.map(\.isMain), [true, false, false, false])
        XCTAssertEqual(bots[0].bornAt, ISODate.parse("2026-10-18T08:00:00Z"), "A bot's hello dates from its creation")
        XCTAssertEqual(bots[1].bornAt, ISODate.parse("2026-10-18T10:00:00Z"), "Older servers date it by its last update")
    }

    func testTheHelloOpensTheChatAndChangesToTheBotsFilesStartNoWork() throws {
        let bot = try XCTUnwrap(JSONDecoder().decode(BotsResponse.self, from: Data(botsFixture.utf8)).bots?.first)
        let events = try decodeEvents(#"""
        [
         {"seq":1,"session_id":"bot-a","type":"bot_activity","at":"2026-10-11T09:00:00Z","bot_activity":{"kind":"routine","label":"Morning inbox"}},
         {"seq":2,"session_id":"bot-a","type":"permission_request","at":"2026-10-11T09:00:01Z","permission":{"id":"q1","title":"Which one first?","options":[{"id":"a","name":"Invoice"}]}},
         {"seq":3,"session_id":"bot-a","type":"permission_response","at":"2026-10-11T09:00:02Z","permission":{"id":"q1","status":"selected","selected_option_id":"a"}},
         {"seq":4,"session_id":"bot-a","type":"bot_activity","at":"2026-10-11T09:00:03Z","bot_activity":{"kind":"file_changed","label":"MEMORY.md"}},
         {"seq":5,"session_id":"bot-a","type":"bot_activity","at":"2026-10-11T09:00:04Z","bot_activity":{"kind":"file_edited","label":"Agents"}},
         {"seq":6,"session_id":"bot-a","type":"bot_activity","at":"2026-10-11T09:00:05Z","bot_activity":{"kind":"file_changed","label":"Instructions"}}
        ]
        """#)
        let hello = BotChatBuilder.hello(bot: bot, at: try XCTUnwrap(ISODate.parse("2026-10-11T08:00:00Z")))

        let log = BotChatBuilder.build(messages: [], events: events, hello: hello)

        XCTAssertEqual(log.entries.prefix(2).map(\.id), ["hello", "question:q1"])
        XCTAssertEqual(log.entries.dropFirst(2).map(\.content), [
            .activity(.document("Updated Memory")), .activity(.document("You edited Instructions")),
            .activity(.document("Updated Instructions")),
        ])
        XCTAssertEqual(log.entries[0].content, .bot(botID: "bot-a", name: "Planner", text: "Hi, I'm Planner. Tell me what you need, or pick something to start with."))
        guard case let .question(_, answer) = log.entries[1].content else {
            return XCTFail("The question keeps its card after the hello")
        }
        XCTAssertEqual(answer?.selectedOptionID, "a", "The answer still reaches its question")
        XCTAssertEqual(log.doing, "running Morning inbox", "A change to the bot's files starts no work")
    }

    func testRunningSideChatsNameWhatABotAtRestIsWorkingOn() throws {
        let children = try JSONDecoder().decode([ACPJobSnapshot].self, from: Data(#"""
        [
         {"id":"c1","slug":"inbox-sweep","title":"Inbox sweep","parent_id":"bot-a","acp_agent":"codex","acp_session":"s1","state":"running","updated_at":"2026-10-11T09:00:00Z"},
         {"id":"c2","slug":"market-scan","parent_id":"bot-a","acp_agent":"codex","acp_session":"s2","state":"running","updated_at":"2026-10-11T09:00:00Z"},
         {"id":"c3","slug":"old","title":"Old work","parent_id":"bot-a","acp_agent":"codex","acp_session":"s3","state":"idle","updated_at":"2026-10-11T08:00:00Z"}
        ]
        """#.utf8))
        let events = try decodeEvents(#"""
        [
         {"seq":9,"session_id":"bot-a","type":"acp","at":"2026-10-11T09:05:00Z","acp":{"id":"c1","slug":"inbox-sweep","title":"Inbox sweep","parent_id":"bot-a","agent":"codex","session_id":"s1","state":"idle"}}
        ]
        """#)

        XCTAssertEqual(BotChatBuilder.runningSideChats(of: "bot-a", sideChats: [], children: children, events: events), ["market-scan"], "A side chat that finished stops counting")
    }

    func testABotIsWorkingOnAThreadThatStartedBeforeItsChatPage() throws {
        // The thread list knows the thread runs; the chat's page reaches back
        // only to an earlier stop of the same thread, and the server leaves a
        // bot's own threads out of its child snapshots.
        let threads = try JSONDecoder().decode([JazSession].self, from: Data(#"""
        [
         {"id":"w1","slug":"background-wakes","title":"Background follow-up","parent_id":"bot-a","status":"running","runtime":"acp","created_at":"2026-10-11T08:00:00Z","updated_at":"2026-10-11T15:08:00Z","last_attention_at":"2026-10-11T15:08:00Z","source_type":"bot_worker"},
         {"id":"w2","slug":"restart-fix","title":"Restart fix","parent_id":"bot-a","status":"running","runtime":"acp","created_at":"2026-10-11T08:00:00Z","updated_at":"2026-10-11T15:00:00Z","last_attention_at":"2026-10-11T15:00:00Z","source_type":"bot_worker"}
        ]
        """#.utf8))
        let children = try JSONDecoder().decode([ACPJobSnapshot].self, from: Data(#"""
        [
         {"id":"w3","slug":"memory-search","title":"Memory search","parent_id":"bot-a","acp_agent":"claude","acp_session":"s3","state":"running","updated_at":"2026-10-11T15:10:00Z"}
        ]
        """#.utf8))
        let events = try decodeEvents(#"""
        [
         {"seq":7,"session_id":"bot-a","type":"acp","at":"2026-10-11T13:10:00Z","acp":{"id":"w1","slug":"background-wakes","parent_id":"bot-a","agent":"claude","session_id":"s1","state":"idle"}},
         {"seq":8,"session_id":"bot-a","type":"acp","at":"2026-10-11T14:00:00Z","acp":{"id":"w3","slug":"memory-search","parent_id":"bot-a","agent":"claude","session_id":"s3","state":"idle"}},
         {"seq":9,"session_id":"bot-a","type":"acp","at":"2026-10-11T15:20:00Z","acp":{"id":"w2","slug":"restart-fix","parent_id":"bot-a","agent":"claude","session_id":"s2","state":"idle"}}
        ]
        """#)

        XCTAssertEqual(
            BotChatBuilder.runningSideChats(of: "bot-a", sideChats: threads, children: children, events: events),
            ["Background follow-up", "Memory search"],
            "The newest report on each thread counts: the list or a snapshot over an older stop, a newer stop over the list"
        )

        let titled = try decodeEvents(#"""
        [
         {"seq":10,"session_id":"bot-a","type":"acp","at":"2026-10-11T15:30:00Z","acp":{"id":"w1","slug":"background-wakes","parent_id":"bot-a","agent":"claude","session_id":"s1","state":"running"}}
        ]
        """#)
        XCTAssertEqual(
            BotChatBuilder.runningSideChats(of: "bot-a", sideChats: Array(threads.prefix(1)), children: [], events: titled),
            ["Background follow-up"],
            "A newer report without a title keeps the thread's title"
        )
    }

    func testChatShowsWhatPeopleTypedAndWhatBotsSentButNotTheirWork() throws {
        let messages = [
            ChatMessage(seq: 1, role: "user", content: "", blocks: [
                MessageBlock(type: "text", text: "Check my inbox"),
                MessageBlock(type: "attachment", id: "att-1", name: "notes.pdf", mimeType: "application/pdf", size: 12),
            ], createdAt: "2026-10-11T09:00:00Z"),
            ChatMessage(seq: 2, role: "assistant", content: "Private scratchpad", blocks: [], createdAt: "2026-10-11T09:00:05Z"),
        ]
        let events = try decodeEvents(#"""
        [
         {"seq":1,"session_id":"bot-a","type":"acp_message","at":"2026-10-11T09:00:02Z","content":"Looking at Gmail…"},
         {"seq":2,"session_id":"bot-a","type":"room_message","at":"2026-10-11T09:00:04Z","room_message":{"speaker":"bot","bot_id":"bot-a","name":"Planner","text":"Two emails need you"}},
         {"seq":3,"session_id":"bot-a","type":"bot_activity","at":"2026-10-11T09:00:06Z","bot_activity":{"kind":"message_sent","label":"Researcher"}},
         {"seq":4,"session_id":"bot-a","type":"permission_request","at":"2026-10-11T09:00:07Z","permission":{"id":"q1","title":"Which one first?","options":[{"id":"a","name":"Invoice"}]}},
         {"seq":5,"session_id":"bot-a","type":"permission_response","at":"2026-10-11T09:00:08Z","permission":{"id":"q1","status":"selected","selected_option_id":"a"}},
         {"seq":6,"session_id":"bot-a","type":"loop_created","at":"2026-10-11T09:00:09Z","loop_created":{"loop_name":"Morning inbox"}},
         {"seq":7,"session_id":"bot-a","type":"agent_switch","at":"2026-10-11T09:00:10Z","content":"claude"},
         {"seq":8,"session_id":"bot-a","type":"bot_activity","at":"2026-10-11T09:30:00Z","bot_activity":{"kind":"routine","label":"Morning inbox"}}
        ]
        """#)

        let log = BotChatBuilder.build(messages: messages, events: events)

        XCTAssertEqual(log.entries.count, 6)
        guard case let .user(text, attachments) = log.entries[0].content else {
            return XCTFail("The person's message comes first")
        }
        XCTAssertEqual(text, "Check my inbox")
        XCTAssertEqual(attachments.map(\.name), ["notes.pdf"])
        XCTAssertEqual(log.entries[1].content, .bot(botID: "bot-a", name: "Planner", text: "Two emails need you"))
        XCTAssertEqual(log.entries[2].content, .activity(.messaged("Researcher")))
        guard case let .question(_, answer) = log.entries[3].content else {
            return XCTFail("The bot's question shows as a card")
        }
        XCTAssertEqual(answer?.selectedOptionID, "a")
        XCTAssertEqual(log.entries[4].content, .activity(.createdRoutine("Morning inbox")))
        XCTAssertEqual(log.entries[5].content, .activity(.switchedAgent("claude")))
        XCTAssertFalse(log.waiting, "An answered question does not hold the bot")
        XCTAssertEqual(log.doing, "running Morning inbox", "A routine opened the latest turn")
    }

    func testUnansweredQuestionHoldsTheBotAndAnotherBotsMessageNamesItsWork() throws {
        let events = try decodeEvents(#"""
        [
         {"seq":1,"session_id":"bot-b","type":"bot_activity","at":"2026-10-11T09:00:00Z","bot_activity":{"kind":"message_received","label":"Planner"}},
         {"seq":2,"session_id":"bot-b","type":"permission_request","at":"2026-10-11T09:00:01Z","permission":{"id":"q2","questions":[{"id":"x","question":"Which market?"}]}}
        ]
        """#)

        let log = BotChatBuilder.build(messages: [], events: events)

        XCTAssertEqual(log.entries.first?.content, .activity(.messageFrom("Planner")))
        XCTAssertTrue(log.waiting)
        XCTAssertEqual(log.doing, "working on Planner's message")
    }

    func testGroupMessagesRunBySpeakerAndATimeMarkFollowsAPause() throws {
        let events = try decodeEvents(#"""
        [
         {"seq":1,"session_id":"g","type":"room_message","at":"2026-10-11T09:00:00Z","room_message":{"speaker":"user","name":"You","text":"Plan the launch"}},
         {"seq":2,"session_id":"g","type":"room_message","at":"2026-10-11T09:01:00Z","room_message":{"speaker":"bot","bot_id":"a","name":"Planner","text":"On it"}},
         {"seq":3,"session_id":"g","type":"room_message","at":"2026-10-11T09:02:00Z","room_message":{"speaker":"bot","bot_id":"a","name":"Planner","text":"Draft ready"}},
         {"seq":4,"session_id":"g","type":"room_message","at":"2026-10-11T09:03:00Z","room_message":{"speaker":"bot","bot_id":"b","name":"Research","text":"Numbers attached"}},
         {"seq":5,"session_id":"g","type":"room_message","at":"2026-10-11T10:00:00Z","room_message":{"speaker":"bot","bot_id":"b","name":"Research","text":"Updated"}}
        ]
        """#)

        let entries = BotChatBuilder.build(messages: [], events: events).entries

        XCTAssertEqual(entries.map { $0.time != nil }, [true, false, false, false, true])
        XCTAssertEqual(entries.map(\.startsRun), [true, true, false, true, true])
        XCTAssertEqual(entries.map(\.endsRun), [true, false, true, true, true], "A time mark ends a speaker's run")
    }

    func testAMessageToABotShowsAsItsThreadWillShowItSoNothingMovesWhenItArrives() throws {
        let messages = [
            ChatMessage(seq: 3, role: "user", content: "Morning", blocks: [], createdAt: "2026-10-11T08:00:00Z"),
        ]
        let sentAt = try XCTUnwrap(ISODate.parse("2026-10-11T09:00:00.750Z"))
        let live = LiveTurn(sessionID: "bot-a", user: "Anything new?", persistedThroughSequence: 3, at: sentAt)
        let kept = messages + [
            ChatMessage(seq: 4, role: "user", content: "Anything new?", blocks: [], createdAt: "2026-10-11T09:00:00Z"),
        ]

        let sending = BotChatBuilder.build(messages: messages, events: [], sends: [live]).entries
        let takenOver = BotChatBuilder.build(messages: kept, events: [], sends: [live]).entries
        let stored = BotChatBuilder.build(messages: kept, events: []).entries

        XCTAssertEqual(sending.map(\.origin), [nil, .local], "The message rises in from the composer")
        XCTAssertEqual(sending.map { $0.time != nil }, stored.map { $0.time != nil }, "An hour's pause marks the time above both")
        XCTAssertEqual(sending.map(\.startsRun), stored.map(\.startsRun))
        XCTAssertEqual(sending.map(\.content), stored.map(\.content))
        XCTAssertEqual(takenOver.map(\.id), sending.map(\.id), "While it is being sent, the stored copy keeps the message's entry")
        XCTAssertEqual(takenOver.map(\.origin), sending.map(\.origin), "A copy saved before first paint still enters as a local send")
        XCTAssertEqual(takenOver.map(\.date), stored.map(\.date), "Acknowledgement uses the server's conversation timestamps")
    }

    func testAGroupPostShowsOnceAndItsCopyFromTheRoomTakesItsPlace() throws {
        let events = try decodeEvents(#"""
        [
         {"seq":5,"session_id":"g","type":"room_message","at":"2026-10-11T09:00:00Z","room_message":{"speaker":"user","name":"You","text":"Ship it"}},
         {"seq":8,"session_id":"g","type":"room_message","at":"2026-10-11T09:05:00Z","room_message":{"speaker":"user","name":"You","text":"Ship it"}},
         {"seq":9,"session_id":"g","type":"room_message","at":"2026-10-11T09:05:01Z","room_message":{"speaker":"user","name":"You","text":"","attachments":[{"id":"att-1","name":"plan.png"}]}}
        ]
        """#)
        let photo = AttachmentUpload(name: "plan.png", mimeType: "image/png", size: 4, data: Data([1, 2, 3, 4]))
        let sentAt = try XCTUnwrap(ISODate.parse("2026-10-11T09:04:59Z"))
        let words = PendingGroupPost(text: "Ship it", attachments: [], sentAt: sentAt, uploaded: [], afterSeq: 6)
        let firstPhoto = PendingGroupPost(text: "", attachments: [photo], sentAt: sentAt, uploaded: [Attachment(id: "att-1", name: "plan.png")], afterSeq: 6)
        // Sent before the copies above were dated, while its file uploads.
        let secondPhoto = PendingGroupPost(text: "", attachments: [photo], sentAt: sentAt, afterSeq: 6)

        let entries = BotChatBuilder.build(messages: [], events: events, pending: [words, firstPhoto, secondPhoto]).entries

        XCTAssertEqual(
            entries.map(\.id),
            ["g:5", words.entryID, firstPhoto.entryID, secondPhoto.entryID],
            "Each copy back from the room takes its own post's entry; a photo still uploading waits as itself"
        )
        XCTAssertEqual(entries.map(\.origin), [.event(5), .local, .local, .local], "A saved copy keeps its local post entrance until the post hands it over")

        let before = BotChatBuilder.build(messages: [], events: Array(events.prefix(1)), pending: [words]).entries
        XCTAssertEqual(before.map(\.id), ["g:5", words.entryID], "The same words said before the post are not its copy")
    }

    func testRoomOrderSurvivesClockCorrectionsAndAnUnrelatedAssistantRecord() throws {
        let events = try decodeEvents(#"""
        [
         {"seq":8,"session_id":"g","type":"room_message","at":"2026-10-12T09:00:00Z","room_message":{"speaker":"user","name":"You","text":"Ship it"}},
         {"seq":9,"session_id":"g","type":"room_message","at":"2026-10-11T09:00:00Z","room_message":{"speaker":"bot","bot_id":"b","name":"Planner","text":"Done"}}
        ]
        """#)
        let record = ChatMessage(seq: 1, role: "assistant", content: "Working", blocks: [], createdAt: events[0].at)
        let log = BotChatBuilder.build(messages: [record], events: events)
        XCTAssertEqual(log.entries.map(\.id), ["g:8", "g:9"])
    }

    func testPendingGroupCopiesKeepTheirSavedTimesAsLaterMessagesArrive() throws {
        let events = try decodeEvents(#"""
        [
         {"seq":8,"session_id":"g","type":"room_message","at":"2026-10-11T09:05:00Z","room_message":{"speaker":"user","name":"You","text":"Ship it"}},
         {"seq":9,"session_id":"g","type":"room_message","at":"2026-10-11T10:00:00Z","room_message":{"speaker":"bot","bot_id":"b","name":"Planner","text":"Done"}}
        ]
        """#)
        let sentAt = try XCTUnwrap(ISODate.parse("2026-10-11T09:04:59Z"))
        let post = PendingGroupPost(text: "Ship it", attachments: [], sentAt: sentAt, uploaded: [], afterSeq: 6)

        let pending = BotChatBuilder.build(messages: [], events: events, pending: [post]).entries
        let stored = BotChatBuilder.build(messages: [], events: events).entries

        XCTAssertEqual(pending.map(\.date), stored.map(\.date), "Animation metadata must preserve the room's saved timestamps")
        XCTAssertEqual(pending.map(\.time), stored.map(\.time), "A later message must keep its time mark while a post's request is still pending")
    }

    /// The send is over and gone, and its stored copy is the same row: an
    /// entry that changed id here would be drawn as one message leaving
    /// and another arriving.
    func testAStoredMessageStaysTheRowThatWasSentAfterItsSendIsOver() throws {
        let sentAt = try XCTUnwrap(ISODate.parse("2026-10-11T09:00:00.750Z"))
        let live = LiveTurn(sessionID: "bot-a", user: "Anything new?", persistedThroughSequence: 3, at: sentAt)
        let stored = [
            ChatMessage(seq: 4, role: "user", content: "Anything new?", blocks: [], createdAt: "2026-10-11T09:00:00Z"),
        ]

        let sending = BotChatBuilder.build(messages: [], events: [], sends: [live]).entries
        let takenOver = BotChatBuilder.build(messages: stored, events: [], sends: [live]).entries
        let settled = BotChatBuilder.build(messages: stored, events: [], sentIdentities: [4: live.sendID]).entries

        XCTAssertEqual(sending.map(\.id), [BotChatBuilder.sentEntryID(live.sendID)])
        XCTAssertEqual(takenOver.map(\.id), sending.map(\.id))
        XCTAssertEqual(settled.map(\.id), sending.map(\.id), "One row from the tap on Send to the stored message")

        let repeatSend = LiveTurn(sessionID: live.sessionID, user: live.user, persistedThroughSequence: 3, at: sentAt)
        let repeated = BotChatBuilder.build(
            messages: stored, events: [], sends: [repeatSend], sentIdentities: [4: live.sendID]
        ).entries
        XCTAssertEqual(repeated.map(\.id), [live, repeatSend].map { BotChatBuilder.sentEntryID($0.sendID) })
    }

    func testEveryMessageOnItsWayShowsWithItsOwnMark() throws {
        let sentAt = try XCTUnwrap(ISODate.parse("2026-10-11T09:00:00Z"))
        let stored = [
            ChatMessage(seq: 4, role: "user", content: "First", blocks: [], createdAt: "2026-10-11T09:00:00Z"),
        ]
        var first = LiveTurn(sessionID: "bot-a", user: "First", persistedThroughSequence: 3, at: sentAt)
        first.accept()
        var second = LiveTurn(sessionID: "bot-a", user: "Second", persistedThroughSequence: 3, at: sentAt.addingTimeInterval(1))
        second.end(failure: "Backend unavailable")
        let third = LiveTurn(sessionID: "bot-a", user: "Third", persistedThroughSequence: 3, at: sentAt.addingTimeInterval(2))

        let entries = BotChatBuilder.build(messages: stored, events: [], sends: [first, second, third]).entries

        XCTAssertEqual(entries.map(\.content), [
            .user(text: "First", attachments: []),
            .user(text: "Second", attachments: []),
            .user(text: "Third", attachments: []),
        ])
        XCTAssertEqual(entries.map(\.delivery?.state), [nil, .failed("Backend unavailable"), .sending])
        XCTAssertEqual(entries[1].delivery?.target, .device(second.sendID), "Retry and Delete act on this send")
    }

    /// The room writes a mention as a link to its bot, and Jaz Cloud keeps
    /// a group's posts as the thread's own messages.
    func testAGroupPostIsItsCopyWhenTheRoomLinksItsMentionsOrStoresItAsAMessage() throws {
        let events = try decodeEvents(#"""
        [
         {"seq":8,"session_id":"g","type":"room_message","at":"2026-10-11T09:05:00Z","room_message":{"speaker":"user","name":"You","text":"[@Planner](bot:bot-a) look"}}
        ]
        """#)
        let sentAt = try XCTUnwrap(ISODate.parse("2026-10-11T09:04:59Z"))
        let post = PendingGroupPost(text: "[@Planner] look", attachments: [], sentAt: sentAt, delivery: .accepted, uploaded: [], afterSeq: 6)

        let local = BotChatBuilder.build(messages: [], events: events, pending: [post]).entries
        XCTAssertEqual(local.map(\.id), [post.entryID], "The linked copy is the post, not a second message")

        let message = ChatMessage(seq: 8, role: "user", content: "[@Planner] look", blocks: [], createdAt: "2026-10-11T09:05:00Z")
        let cloud = BotChatBuilder.build(messages: [message], events: [], pending: [post]).entries
        XCTAssertEqual(cloud.map(\.id), [post.entryID])
    }

    private func decodeEvents(_ json: String) throws -> [SessionEvent] {
        try JSONDecoder().decode([SessionEvent].self, from: Data(json.utf8))
    }
}

@MainActor
final class BotMentionTests: XCTestCase {
    func testBareDollarOffersCloudSkillAndPreservesItsResource() throws {
        let trigger = try XCTUnwrap(MentionCodec.activeTrigger(atEndOf: "$"))
        let skill = SkillInfo(name: "pptx", path: "skill://cloud/pptx/SKILL.md")
        let suggestions = ComposerMentionSuggester.skillSuggestions(skills: [skill], trigger: trigger)
        let token = try XCTUnwrap(suggestions.first?.token)
        let text = MentionCodec.insert(token, into: "$", replacing: trigger)
        let sent = MentionCodec.expandMentions(in: text, insertedTokens: [token.display: token], fileIndex: nil)
        XCTAssertEqual(sent.trimmed, "[$pptx](skill://cloud/pptx/SKILL.md)")
    }

    func testMentioningABotSendsALinkTheRoomRoutesAndTheAppOpens() throws {
        let bots = try XCTUnwrap(JSONDecoder().decode(BotsResponse.self, from: Data(botsFixture.utf8)).bots)
        var renamed = bots[1]
        renamed.name = "Re[search]  Bot"
        let trigger = try XCTUnwrap(MentionCodec.activeTrigger(atEndOf: "ask @re", allowedSigils: ["@"]))

        let suggestions = ComposerMentionSuggester.botSuggestions(bots: [bots[0], renamed], trigger: trigger)

        XCTAssertEqual(suggestions.map(\.label), ["Research Bot"])
        let token = try XCTUnwrap(suggestions.first?.token)
        let text = MentionCodec.insert(token, into: "ask @re", replacing: trigger)
        let sent = MentionCodec.expandMentions(in: text, insertedTokens: [token.display: token], fileIndex: nil)
        XCTAssertEqual(sent.trimmed, "ask [@Research Bot](bot:bot-b)")

        let link = try XCTUnwrap(URL(string: "bot:bot-b"))
        let navigation = NavigationStore(defaults: try XCTUnwrap(UserDefaults(suiteName: "BotMentionTests.\(UUID().uuidString)")))
        navigation.open(try XCTUnwrap(JazDeepLink.parse(link)))
        XCTAssertEqual(navigation.route, .bot("bot-b"))
        navigation.open(try XCTUnwrap(JazDeepLink.parse(try XCTUnwrap(URL(string: "jaz://bots")))))
        XCTAssertEqual(navigation.home, .bots, "The Bots link opens Bots as the root")
        XCTAssertNil(navigation.route)
    }
}

@MainActor
final class HomeTests: XCTestCase {
    func testTheChosenRootStaysAcrossLaunchesAndClosesWhatWasOpen() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "HomeTests.\(UUID().uuidString)"))
        let navigation = NavigationStore(defaults: defaults)
        XCTAssertEqual(navigation.home, .chats, "A first launch opens on Chats")
        navigation.selectSession("thread-1")

        navigation.showHome(.bots)

        XCTAssertEqual(navigation.home, .bots)
        XCTAssertNil(navigation.route, "Switching closes the thread that was open")
        XCTAssertEqual(NavigationStore(defaults: defaults).home, .bots, "A relaunch keeps Bots")

        navigation.showHome(.chats)

        XCTAssertEqual(NavigationStore(defaults: defaults).home, .chats)
    }
}

@MainActor
final class BotStoreTests: XCTestCase {
    private var connection: ConnectionStore!
    private var sessions: SessionStore!
    private var toasts: ToastStore!
    private var store: BotStore!
    private var transport: URLSession!
    private var server: BotTestServer!

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        server = BotTestServer()
        StubBackendURLProtocol.handler = { [server] request in
            try await server!.respond(to: request)
        }
        let defaults = UserDefaults(suiteName: "BotStoreTests.\(UUID().uuidString)")!
        connection = ConnectionStore(
            settings: BackendSettings(defaults: defaults),
            session: transport
        )
        let target = "https://\(UUID().uuidString.lowercased()).bots.invalid"
        let error = await connection.connect(rawURL: target + "/#/connect?key=test-root")
        XCTAssertNil(error)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        toasts = ToastStore()
        store = BotStore(connection: connection, sessions: sessions, toasts: toasts)
        await store.refresh()
        XCTAssertEqual(store.bots.count, 3)
        server.requests = []
    }

    override func tearDown() async throws {
        store.reset()
        sessions.reset()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testPinningSendsTheWholeOrderAndAcceptsNoContent() async throws {
        await store.setPinned("group-1", pinned: true)

        XCTAssertEqual(server.requests.map(\.line), ["PUT /v1/bots/pins"])
        XCTAssertEqual(try server.requests[0].json()["ids"] as? [String], ["bot-a", "group-1"])
        XCTAssertEqual(store.pinned.map(\.id), ["bot-a", "group-1"])
        XCTAssertEqual(toasts.toasts.map(\.message), [])
    }

    func testDeletingABotDropsItFromItsGroups() async throws {
        let deleted = await store.delete("bot-b")

        XCTAssertTrue(deleted)
        XCTAssertEqual(server.requests.map(\.line), ["DELETE /v1/bots/bot-b"])
        XCTAssertNil(store.bot("bot-b"))
        XCTAssertEqual(store.bot("group-1")?.members, ["bot-a"])
        XCTAssertEqual(toasts.toasts.map(\.message), [])
    }

    func testRenamingPatchesOnlyTheName() async throws {
        await store.rename("bot-a", to: "  Inbox Helper ")

        XCTAssertEqual(server.requests.map(\.line), ["PATCH /v1/bots/bot-a"])
        XCTAssertEqual(try server.requests[0].json() as NSDictionary, ["name": "Inbox Helper"])
        XCTAssertEqual(store.bot("bot-a")?.name, "Inbox Helper")
    }

    func testOptimisticAvatarAndSettingsApplyImmediatelyBeforeServerResponds() async throws {
        let patchStarted = expectation(description: "PATCH in flight")
        var releasePatch: CheckedContinuation<Void, Never>?
        server.onPatch = { _ in
            await withCheckedContinuation { continuation in
                releasePatch = continuation
                patchStarted.fulfill()
            }
        }

        let newAvatar = BotAvatar(shape: .hex, color: .pink)
        let avatarTask = store.startUpdate("bot-a", BotPatch(avatar: newAvatar))
        XCTAssertEqual(store.bot("bot-a")?.avatar, newAvatar, "Avatar must update synchronously on tap")
        XCTAssertEqual(
            store.avatars(for: try XCTUnwrap(store.bot("group-1"))).first,
            newAvatar,
            "Group member avatar cache must reflect the optimistic avatar immediately"
        )

        await fulfillment(of: [patchStarted], timeout: 3)
        releasePatch?.resume()
        let saved = await avatarTask.value
        XCTAssertTrue(saved)
        XCTAssertEqual(store.bot("bot-a")?.avatar, newAvatar)
        XCTAssertEqual(toasts.toasts.map(\.message), [])

        server.onPatch = nil
        let agentTask = store.startUpdate("bot-a", BotPatch(agent: "claude"))
        XCTAssertEqual(store.bot("bot-a")?.agent, "claude")
        XCTAssertNil(store.bot("bot-a")?.model, "Switching agent clears stale model optimistically")
        XCTAssertNil(store.bot("bot-a")?.reasoningEffort, "Switching agent clears stale reasoning effort optimistically")
        let agentSaved = await agentTask.value
        XCTAssertTrue(agentSaved)
    }

    func testFailedOptimisticUpdateRollsBackCleanlyWithErrorToast() async throws {
        let patchStarted = expectation(description: "Failing PATCH in flight")
        var releasePatch: CheckedContinuation<Void, Never>?
        server.patchStatus = 500
        server.onPatch = { _ in
            await withCheckedContinuation { continuation in
                releasePatch = continuation
                patchStarted.fulfill()
            }
        }

        let original = try XCTUnwrap(store.bot("bot-a"))
        let failedTask = store.startUpdate(
            "bot-a",
            BotPatch(
                name: "Broken Name",
                avatar: BotAvatar(shape: .drop, color: .red),
                model: "gpt-99"
            )
        )
        XCTAssertEqual(store.bot("bot-a")?.name, "Broken Name")
        XCTAssertEqual(store.bot("bot-a")?.avatar, BotAvatar(shape: .drop, color: .red))
        XCTAssertEqual(store.bot("bot-a")?.model, "gpt-99")

        await fulfillment(of: [patchStarted], timeout: 3)
        releasePatch?.resume()
        let saved = await failedTask.value
        XCTAssertFalse(saved)
        XCTAssertEqual(store.bot("bot-a"), original, "Failed optimistic edit must roll back to the exact committed bot")
        XCTAssertEqual(toasts.toasts.count, 1)
        XCTAssertTrue(try XCTUnwrap(toasts.toasts.first?.message).contains("Couldn't update Planner"))
    }

    func testRapidOverlappingEditsStayOrderedAndSurviveStaleRefresh() async throws {
        let firstPatchStarted = expectation(description: "First PATCH in flight")
        var releaseFirst: CheckedContinuation<Void, Never>?
        var patchCount = 0
        server.onPatch = { _ in
            patchCount += 1
            if patchCount == 1 {
                await withCheckedContinuation { continuation in
                    releaseFirst = continuation
                    firstPatchStarted.fulfill()
                }
            }
        }

        let firstAvatar = BotAvatar(shape: .hex, color: .teal)
        let secondAvatar = BotAvatar(shape: .hex, color: .pink)
        let firstTask = store.startUpdate("bot-a", BotPatch(avatar: firstAvatar))
        let secondTask = store.startUpdate("bot-a", BotPatch(avatar: secondAvatar))

        XCTAssertEqual(store.bot("bot-a")?.avatar, secondAvatar)
        await fulfillment(of: [firstPatchStarted], timeout: 3)

        // A background poll returning the old server avatar must not flicker over pending edits.
        await store.refresh()
        XCTAssertEqual(store.bot("bot-a")?.avatar, secondAvatar, "Background refresh must preserve pending optimistic edits")

        releaseFirst?.resume()
        let firstOK = await firstTask.value
        let secondOK = await secondTask.value
        XCTAssertTrue(firstOK)
        XCTAssertTrue(secondOK)
        XCTAssertEqual(store.bot("bot-a")?.avatar, secondAvatar)

        let patchBodies = try server.requests
            .filter { $0.line == "PATCH /v1/bots/bot-a" }
            .map { try $0.json()["avatar"] as? [String: String] }
        XCTAssertEqual(patchBodies, [
            ["shape": "hex", "color": "teal"],
            ["shape": "hex", "color": "pink"],
        ], "Per-bot patches must arrive at the server in tap order")
    }

    func testFailedPinUpdateRollsBackImmediatelyWithoutRefresh() async throws {
        server.pinsStatus = 500
        let originalPinned = store.pinned.map(\.id)

        await store.setPinned("group-1", pinned: true)

        XCTAssertEqual(store.pinned.map(\.id), originalPinned)
        XCTAssertEqual(server.requests.map(\.line), ["PUT /v1/bots/pins"], "Rollback uses local snapshot without extra GET")
        XCTAssertEqual(toasts.toasts.count, 1)
    }

    func testStaleRefreshPreservesEditedBotWhileUpdatingSiblingBots() async throws {
        let refreshStarted = expectation(description: "Stale GET /v1/bots in flight")
        var releaseRefresh: CheckedContinuation<Void, Never>?
        server.onListBots = {
            await withCheckedContinuation { continuation in
                releaseRefresh = continuation
                refreshStarted.fulfill()
            }
        }

        let refreshTask = Task { await store.refresh() }
        await fulfillment(of: [refreshStarted], timeout: 3)

        // While GET /v1/bots is in flight, mutate bot-a optimistically and also
        // update sibling bot-b's server payload returned by the poll.
        server.botBStatus = "idle"
        let editAvatar = BotAvatar(shape: .drop, color: .green)
        let editTask = store.startUpdate("bot-a", BotPatch(avatar: editAvatar))
        XCTAssertEqual(store.bot("bot-a")?.avatar, editAvatar)

        releaseRefresh?.resume()
        await refreshTask.value

        XCTAssertEqual(store.bot("bot-a")?.avatar, editAvatar, "Stale refresh must not overwrite bot-a's optimistic edit")
        XCTAssertEqual(store.bot("bot-b")?.status, "idle", "Untouched sibling bot still receives fresh server updates")

        let saved = await editTask.value
        XCTAssertTrue(saved)
        XCTAssertEqual(store.bot("bot-a")?.avatar, editAvatar)
    }

    func testResetCancelsAllQueuedOptimisticEditsIncludingHeadTask() async throws {
        let firstPatchStarted = expectation(description: "Head PATCH in flight")
        var releaseFirst: CheckedContinuation<Void, Never>?
        server.patchStatus = 500
        server.onPatch = { _ in
            await withCheckedContinuation { continuation in
                releaseFirst = continuation
                firstPatchStarted.fulfill()
            }
        }

        let firstTask = store.startUpdate("bot-a", BotPatch(avatar: BotAvatar(shape: .hex, color: .teal)))
        let secondTask = store.startUpdate("bot-a", BotPatch(avatar: BotAvatar(shape: .hex, color: .pink)))
        await fulfillment(of: [firstPatchStarted], timeout: 3)

        // Resetting while both head and tail edits are queued must cancel BOTH
        // so the head task does not emit a stale failure toast when it finishes.
        store.reset()
        releaseFirst?.resume()
        let firstOK = await firstTask.value
        let secondOK = await secondTask.value
        XCTAssertFalse(firstOK)
        XCTAssertFalse(secondOK)
        XCTAssertTrue(toasts.toasts.isEmpty, "Cancelled head task after reset must not show a stale error toast")
    }

    func testCloudViewerBlocksOptimisticBotEditsWithoutMutatingLocalState() async throws {
        let baseURL = "https://\(UUID().uuidString.lowercased()).viewer-bots.invalid"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BotViewerTests.\(UUID().uuidString)"))
        let settings = BackendSettings(defaults: defaults)
        settings.setToken("viewer-jwt", for: baseURL)
        settings.upsertEndpoint(url: baseURL, label: "Cloud", mode: .cloud)
        var writeRequests: [String] = []
        StubBackendURLProtocol.handler = { request in
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            if method != "GET" {
                writeRequests.append("\(method) \(path)")
            }
            switch (method, path) {
            case ("GET", "/v1/auth/me"):
                return (200, Data(#"{"user_id":"u1","org_id":"o1","org_name":"CAS","email":"v@example.invalid","role":"viewer"}"#.utf8))
            case ("GET", "/v1/bots"):
                return (200, Data(botsFixture.utf8))
            default:
                throw URLError(.badURL)
            }
        }
        let viewerConnection = ConnectionStore(settings: settings, session: transport)
        let connectError = await viewerConnection.connect(rawURL: baseURL)
        XCTAssertNil(connectError)
        XCTAssertFalse(viewerConnection.canWriteWorkspace)

        let viewerToasts = ToastStore()
        let viewerStore = BotStore(
            connection: viewerConnection,
            sessions: SessionStore(connection: viewerConnection, cache: InMemoryThreadCache()),
            toasts: viewerToasts
        )
        await viewerStore.refresh()
        let original = try XCTUnwrap(viewerStore.bot("bot-a"))
        let originalPinned = viewerStore.pinned.map(\.id)

        let avatarTask = viewerStore.startUpdate("bot-a", BotPatch(avatar: BotAvatar(shape: .drop, color: .red)))
        XCTAssertEqual(viewerStore.bot("bot-a"), original, "Cloud Viewer must never apply optimistic avatar edits")
        let updated = await avatarTask.value
        XCTAssertFalse(updated)

        let renamed = await viewerStore.rename("bot-a", to: "Blocked")
        XCTAssertFalse(renamed)
        XCTAssertEqual(viewerStore.bot("bot-a")?.name, original.name)

        await viewerStore.setPinned("group-1", pinned: true)
        XCTAssertEqual(viewerStore.pinned.map(\.id), originalPinned)

        XCTAssertTrue(writeRequests.isEmpty, "Cloud Viewer must not send write requests: \(writeRequests)")
        XCTAssertTrue(viewerToasts.toasts.allSatisfy { $0.message == ConnectionStore.viewerReadOnlyMessage })
        viewerConnection.signOut()
    }

    func testGroupPostUploadsFilesThenPostsToTheRoomAndShowsItsThread() async throws {
        let image = AttachmentUpload(name: "plan.png", mimeType: "image/png", size: 4, data: Data([1, 2, 3, 4]))

        await store.postToGroup("group-1", text: "[@Planner](bot:bot-a) look", attachments: [image])

        XCTAssertEqual(server.requests.map(\.line), [
            "POST /v1/sessions/group-1/attachments",
            "POST /v1/bots/group-1/messages",
            "GET /v1/threads/group-1/messages",
        ])
        XCTAssertEqual(try server.requests[1].json() as NSDictionary, [
            "text": "[@Planner](bot:bot-a) look",
            "attachment_ids": ["att-1"],
        ])
        XCTAssertEqual(toasts.toasts.map(\.message), [])
        XCTAssertEqual(store.pendingPosts["group-1"] ?? [], [])
        let log = BotChatBuilder.build(messages: [], events: sessions.details["group-1"]?.events ?? [])
        guard case let .user(text, attachments) = log.entries.first?.content else {
            return XCTFail("The group shows the post")
        }
        XCTAssertEqual(text, "[@Planner](bot:bot-a) look")
        XCTAssertEqual(attachments.map(\.id), ["att-1"])
        XCTAssertFalse(sessions.sessions.contains { $0.id == "group-1" }, "A bot's thread stays out of Chats")
    }

    /// A post the room refused used to leave the chat with only a notice.
    func testAGroupPostTheRoomRefusesStaysToBePostedAgainOrDeleted() async throws {
        server.postStatus = 503
        await store.postToGroup("group-1", text: "Ship it", attachments: [])
        await store.postToGroup("group-1", text: "And the docs", attachments: [])

        let refused = try XCTUnwrap(store.pendingPosts["group-1"])
        XCTAssertEqual(refused.map(\.text), ["Ship it", "And the docs"])
        XCTAssertEqual(refused.map(\.delivery), [.failed("post refused"), .failed("post refused")])
        XCTAssertEqual(toasts.toasts.map(\.message), [], "The post says so itself")

        let log = BotChatBuilder.build(messages: [], events: [], pending: refused)
        XCTAssertEqual(log.entries.map(\.delivery?.target), refused.map { .groupPost($0.id) })
        store.discardPost(refused[1].id, in: "group-1")
        XCTAssertEqual(store.pendingPosts["group-1"]?.map(\.text), ["Ship it"])

        server.postStatus = 202
        await store.retryPost(refused[0].id, in: "group-1")
        XCTAssertEqual(store.pendingPosts["group-1"] ?? [], [], "The room's copy has taken its place")
        XCTAssertEqual(sessions.details["group-1"]?.events.count, 1)
    }

    /// The room took the post and the chat could not be read: the post
    /// used to go regardless, leaving nothing until a later load.
    func testAGroupPostStaysUntilTheChatLoadsTheRoomsCopy() async throws {
        server.messagesStatus = 503
        let posting = Task {
            await store.postToGroup("group-1", text: "Ship it", attachments: [])
        }
        try await waitUntil { self.server.requests.map(\.line).contains("GET /v1/threads/group-1/messages") }
        try await Task.sleep(for: .milliseconds(50))

        let waiting = try XCTUnwrap(store.pendingPosts["group-1"]?.first)
        XCTAssertEqual(waiting.delivery, .accepted)
        XCTAssertNil(SentMessageDelivery(.groupPost(waiting.id), waiting.delivery), "The room has it, so it carries no mark")
        XCTAssertNil(sessions.details["group-1"])

        server.messagesStatus = 200
        await posting.value
        XCTAssertEqual(store.pendingPosts["group-1"] ?? [], [])
        XCTAssertEqual(sessions.details["group-1"]?.events.count, 1)
        XCTAssertEqual(server.requests.map(\.line).filter { $0 == "POST /v1/bots/group-1/messages" }.count, 1, "Posted once")
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting")
    }
}

private struct RecordedRequest {
    var line: String
    var body: Data

    func json() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
}

@MainActor
private final class BotTestServer {
    var requests: [RecordedRequest] = []
    var patchStatus = 200
    var pinsStatus = 204
    var postStatus = 202
    var messagesStatus = 200
    var botBStatus = "running"
    var onPatch: ((URLRequest) async -> Void)?
    var onListBots: (() async -> Void)?
    private var currentBotA = Bot(
        id: "bot-a",
        kind: "bot",
        name: "Planner",
        avatar: BotAvatar(shape: .blob, color: .teal),
        pinned: 1,
        unread: true,
        status: "idle",
        preview: "Two emails need you today",
        updatedAt: "2026-10-11T09:30:00Z",
        agent: "codex",
        model: "gpt-5",
        reasoningEffort: "medium"
    )

    func respond(to request: URLRequest) async throws -> (Int, Data) {
        let path = request.url!.path
        let method = request.httpMethod ?? "GET"
        let body = try request.bodyData()
        requests.append(RecordedRequest(line: "\(method) \(path)", body: body))
        switch (method, path) {
        case ("GET", "/v1/bots"):
            await onListBots?()
            let json = botsFixture.replacingOccurrences(
                of: #""id":"bot-b","kind":"bot","name":"Researcher","avatar":{"shape":"star","color":"purple"},"unread":false,"status":"running""#,
                with: #""id":"bot-b","kind":"bot","name":"Researcher","avatar":{"shape":"star","color":"purple"},"unread":false,"status":"\#(botBStatus)""#
            )
            return (200, Data(json.utf8))
        case ("PUT", "/v1/bots/pins"):
            if pinsStatus != 204 {
                return (pinsStatus, Data(#"{"error":"pin update failed"}"#.utf8))
            }
            return (204, Data())
        case ("DELETE", "/v1/bots/bot-b"):
            return (204, Data())
        case ("PATCH", "/v1/bots/bot-a"):
            await onPatch?(request)
            if patchStatus != 200 {
                return (patchStatus, Data(#"{"error":"update rejected"}"#.utf8))
            }
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            if let name = payload["name"] as? String {
                currentBotA.name = name
            }
            if let avatar = payload["avatar"] as? [String: String],
               let shapeRaw = avatar["shape"],
               let colorRaw = avatar["color"],
               let shape = BotShape(rawValue: shapeRaw),
               let color = BotColor(rawValue: colorRaw)
            {
                currentBotA.avatar = BotAvatar(shape: shape, color: color)
            }
            if let agent = payload["agent"] as? String {
                if currentBotA.agent != agent {
                    currentBotA.model = nil
                    currentBotA.reasoningEffort = nil
                }
                currentBotA.agent = agent
            }
            if let model = payload["model"] as? String {
                currentBotA.model = model
            }
            if let effort = payload["reasoning_effort"] as? String {
                currentBotA.reasoningEffort = effort
            }
            currentBotA.unread = false
            currentBotA.updatedAt = "2026-10-11T09:31:00Z"
            return (200, try JSONEncoder().encode(currentBotA))
        case ("POST", "/v1/sessions/group-1/attachments"):
            XCTAssertTrue(String(decoding: body, as: UTF8.self).contains(#"filename="plan.png""#))
            return (200, Data(#"{"id":"att-1","name":"plan.png","mime_type":"image/png","size":4}"#.utf8))
        case ("POST", "/v1/bots/group-1/messages"):
            if postStatus != 202 {
                return (postStatus, Data(#"{"error":"post refused"}"#.utf8))
            }
            return (202, Data())
        case ("GET", "/v1/threads/group-1/messages"):
            if messagesStatus != 200 {
                return (messagesStatus, Data(#"{"error":"unavailable"}"#.utf8))
            }
            return (200, Data(#"""
            {"session":{"id":"group-1","slug":"discovery","title":"Discovery","status":"idle","runtime":"acp","source_type":"bot","created_at":"2026-10-11T08:00:00Z","updated_at":"2026-10-11T10:06:00Z","last_attention_at":"2026-10-11T10:06:00Z"},
             "messages":[],
             "events":[{"seq":7,"session_id":"group-1","type":"room_message","at":"2026-10-11T10:06:00Z","room_message":{"speaker":"user","name":"You","text":"[@Planner](bot:bot-a) look","attachments":[{"id":"att-1","name":"plan.png","mime_type":"image/png","size":4}]}}],
             "latest_event_seq":7}
            """#.utf8))
        default:
            throw URLError(.badURL)
        }
    }
}
