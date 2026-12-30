import Foundation
import Testing
@testable import TetsuIsland

// Synthetic pasteboard. This test suite never opens the macOS pasteboard, a file, or a panel.
@MainActor private final class FakeShelfPasteboard: ShelfPasteboard {
    var generation = 0, counters = 0, payloadReads = 0, permissionChecks = 0
    var granted = true, canAsk = true, grantOnRequest = false
    var promptAttempts = 0, writeSucceeds = true
    var onRead: (() -> Void)?
    var text = "предыдущий фрагмент"
    var written: [String] = []
    var changeCount: Int { counters += 1; return generation }
    var permitsBackgroundRead: Bool { permissionChecks += 1; return granted }
    var mayRequestAccess: Bool { permissionChecks += 1; return canAsk }
    func eligiblePlainText(allowSinglePrompt: Bool) -> String? {
        payloadReads += 1
        if allowSinglePrompt { promptAttempts += 1; if grantOnRequest { granted = true } }
        onRead?()
        return text
    }
    func copy(_ text: String) -> Bool {
        generation += 1
        if writeSucceeds { written.append(text); self.text = text }
        return writeSucceeds
    }
    func simulate(_ string: String) { text = string; generation += 1 }
}

// A single in-memory bool simulates preference persistence across model launches.
@MainActor private final class FakeHistoryPreference: ShelfHistoryPreference {
    var saved: Bool?
    var writes: [Bool] = []
    var desired: Bool { saved ?? true }
    func save(_ desired: Bool) { saved = desired; writes.append(desired) }
}

@MainActor struct ShelfTests {
    @Test func startupAndManualModeNeverInspectClipboard() {
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, schedulesChecks: false)
        m.poll(); m.setSuspended(true); m.poll(); m.setSuspended(false); m.poll()
        m.draft = "  первая\n\tвторая  "; #expect(m.saveDraft())
        #expect(m.snippets.first?.text == "  первая\n\tвторая  ")
        m.copySnippet(m.snippets[0].id)
        #expect(board.written == ["  первая\n\tвторая  "])
        #expect(board.counters == 0 && board.permissionChecks == 0 && board.payloadReads == 0)
    }
    @Test func draftsAreBoundedExactAndDeduplicated() {
        let m = ShelfModel(board: FakeShelfPasteboard(), schedulesChecks: false)
        m.draft = "\n \t"; #expect(!m.saveDraft())
        m.draft = String(repeating: "а", count: 4001); #expect(!m.saveDraft())
        for i in 0...21 { m.draft = "образец \(i)"; _ = m.saveDraft() }
        #expect(m.snippets.count == 20 && m.snippets.last?.text == "образец 2")
        let old = m.snippets[7]
        m.draft = old.text; _ = m.saveDraft()
        #expect(m.snippets.first == old && m.snippets.count == 20)
        m.removeSnippet(old.id); #expect(m.canUndo && m.snippets.count == 19)
        m.undo(); #expect(!m.canUndo && m.snippets.first == old)
        m.removeSnippet(old.id); m.clearText(); m.undo()
        #expect(m.snippets.isEmpty && !m.canUndo)
    }
    @Test func skipsExistingOwnAndSuspendedCopies() {
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, schedulesChecks: false)
        var events: [String] = []; m.onEvent = { _, title in events.append(title) }
        m.setHistoryEnabled(true); m.poll()
        #expect(board.payloadReads == 0 && m.snippets.isEmpty)
        board.simulate("новый"); m.poll(); m.poll()
        #expect(board.payloadReads == 1 && m.snippets.map(\.text) == ["новый"])
        m.copySnippet(m.snippets[0].id); m.poll(); #expect(board.payloadReads == 1)
        m.setSuspended(true); let count = board.counters
        board.simulate("приватный во время паузы"); m.poll()
        #expect(board.counters == count)
        m.setSuspended(false); m.poll()
        #expect(board.payloadReads == 1 && m.snippets.count == 1)
        board.simulate("после паузы"); m.poll()
        #expect(m.snippets.map(\.text) == ["после паузы", "новый"])
        m.setHistoryEnabled(false); let previous = board.counters; board.simulate("после выключения"); m.poll()
        #expect(board.counters == previous && board.payloadReads == 2 && events.count == 3)
    }
    @Test func changedPermissionsDisableHistoryWithoutReading() {
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, schedulesChecks: false)
        m.setHistoryEnabled(true); board.granted = false; board.simulate("не читать"); m.poll()
        #expect(board.payloadReads == 0 && !m.historyEnabled && m.snippets.isEmpty)
    }
    @Test func systemPromptRequiresSeparateConsentAndNewCopy() {
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, schedulesChecks: false)
        board.granted = false
        m.setHistoryEnabled(true); m.poll()
        #expect(m.mayOfferAccess && !m.historyEnabled && board.counters == 0 && board.payloadReads == 0)
        m.requestAccessOnNextCopy(); m.poll(); #expect(board.payloadReads == 0)
        board.simulate("пример"); m.poll(); m.poll()
        #expect(board.promptAttempts == 1 && !m.historyEnabled && m.snippets.isEmpty)
        m.setHistoryEnabled(true); m.requestAccessOnNextCopy()
        board.grantOnRequest = true; board.simulate("пример после согласия"); m.poll()
        #expect(board.promptAttempts == 2 && m.snippets.map(\.text) == ["пример после согласия"])
        board.simulate("обычный"); m.poll(); #expect(board.promptAttempts == 2 && m.snippets.count == 2)
    }
    @Test func hardDenialAndCancellationNeverAttemptRead() {
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, schedulesChecks: false)
        board.granted = false; board.canAsk = false
        m.setHistoryEnabled(true); m.requestAccessOnNextCopy(); m.poll()
        #expect(!m.mayOfferAccess && !m.historyEnabled && board.payloadReads == 0)
        board.canAsk = true; m.setHistoryEnabled(true); m.requestAccessOnNextCopy()
        m.setSuspended(true); m.setSuspended(false); board.simulate("после игры"); m.poll()
        #expect(!m.historyEnabled && board.payloadReads == 0)
    }
    @Test func sensitiveTypesAndContentAreExcludedFromAutoHistory() {
        for tag in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
                    "com.agilebits.onepassword", "public.file-url", "com.apple.is-remote-clipboard"] {
            #expect(!ShelfPrivacy.allows(types: ["public.utf8-plain-text", tag]))
        }
        #expect(ShelfPrivacy.allows(types: ["public.utf8-plain-text"]))
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, schedulesChecks: false)
        m.setHistoryEnabled(true)
        for sample in ["123456", "пароль: вымышленный", "-----BEGIN PRIVATE KEY-----", "Bearer example", ""] {
            board.simulate(sample); m.poll()
        }
        #expect(m.snippets.isEmpty)
    }
    @Test func filesAreOnlyBoundedLocalReferencesWithUndo() {
        let m = ShelfModel(board: FakeShelfPasteboard(), schedulesChecks: false)
        m.addFiles([URL(string:"https://example.invalid/a.txt")!, URL(string:"file://external.invalid/a.txt")!])
        #expect(m.files.isEmpty)
        let fake = URL(fileURLWithPath:"/nonexistent-island-example/one.txt")
        m.addFiles([fake,fake]); #expect(m.files.count == 1 && m.files[0].name == "one.txt")
        m.removeFile(fake); #expect(m.files.isEmpty); m.undo(); #expect(m.files.count == 1)
        m.addFiles((0...22).map { URL(fileURLWithPath:"/nonexistent-island-example/\($0)") })
        #expect(m.files.count == 20 && m.files.contains { $0.url == fake })
    }
    @Test func clearDuringHistoryDoesNotRepopulateFromPendingCopy() {
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, schedulesChecks: false)
        m.setHistoryEnabled(true)
        board.simulate("saved"); m.poll()
        board.simulate("copied before clear"); let reads = board.payloadReads
        m.clearText(); m.poll()
        #expect(m.snippets.isEmpty && board.payloadReads == reads && m.historyEnabled)
        board.simulate("copied after clear"); m.poll()
        #expect(m.snippets.map(\.text) == ["copied after clear"])
    }
    @Test func disablingOfferAndExpiredConsentNeverReadNewContent() {
        let board = FakeShelfPasteboard()
        var instant = ContinuousClock.now
        let m = ShelfModel(board: board, schedulesChecks: false, now: { instant })
        board.granted = false
        m.setHistoryEnabled(true); #expect(m.mayOfferAccess)
        m.setHistoryEnabled(false); #expect(!m.mayOfferAccess && !m.historyEnabled)
        m.requestAccessOnNextCopy(); board.simulate("ignored"); m.poll()
        #expect(board.payloadReads == 0)
        m.setHistoryEnabled(true); m.requestAccessOnNextCopy()
        instant = instant.advanced(by: .seconds(46))
        board.simulate("too late"); m.poll()
        #expect(board.payloadReads == 0 && !m.historyEnabled && !m.awaitingOneCopy)
    }
    @Test func ownCopyCancelsFirstUseRequestAndFailureIsNotCollected() {
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, schedulesChecks: false)
        m.draft = "ручной"; #expect(m.saveDraft())
        board.granted = false; m.setHistoryEnabled(true); m.requestAccessOnNextCopy()
        m.copySnippet(m.snippets[0].id)
        board.simulate("копия после отмены"); m.poll()
        #expect(!m.historyEnabled && board.payloadReads == 0)
        board.granted = true; m.setHistoryEnabled(true)
        board.writeSucceeds = false; m.copySnippet(m.snippets[0].id); m.poll()
        #expect(board.payloadReads == 0 && m.snippets.count == 1)
    }
    @Test func hardDenialAfterConsentStillNeverReads() {
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, schedulesChecks: false)
        board.granted = false; m.setHistoryEnabled(true); m.requestAccessOnNextCopy()
        board.canAsk = false; board.simulate("не читать"); m.poll()
        #expect(!m.historyEnabled && board.payloadReads == 0)
    }
    @Test func clearAndSuspensionDiscardInFlightRead() {
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, schedulesChecks: false)
        m.setHistoryEnabled(true); board.simulate("перед очисткой")
        board.onRead = { m.clearText() }; m.poll()
        #expect(m.snippets.isEmpty && m.historyEnabled)
        board.simulate("перед паузой"); board.onRead = { m.setSuspended(true) }; m.poll()
        m.setSuspended(false); board.onRead = nil; m.poll()
        #expect(m.snippets.isEmpty)
        board.simulate("после паузы"); m.poll()
        #expect(m.snippets.map(\.text) == ["после паузы"])
    }
    @Test func byteExactFormattingAndCanonicalUnicodeAreNotSilentlyMerged() {
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, schedulesChecks: false)
        let composed = "\u{E9}", decomposed = "e\u{301}"
        m.draft = composed; #expect(m.saveDraft())
        m.draft = decomposed; #expect(m.saveDraft())
        #expect(m.snippets.count == 2)
        m.copySnippet(m.snippets[0].id)
        #expect(Array(board.written[0].utf8) == Array(decomposed.utf8))
        m.draft = "line\n\t  whitespace  \n"; #expect(m.saveDraft())
        m.copySnippet(m.snippets[0].id)
        #expect(Array(board.written[1].utf8) == Array("line\n\t  whitespace  \n".utf8))
    }
    @Test func undoAtCapacityPreservesEveryOtherRecord() {
        let m = ShelfModel(board: FakeShelfPasteboard(), schedulesChecks: false)
        for i in 0..<20 { m.draft = "тест \(i)"; _ = m.saveDraft() }
        m.removeSnippet(m.snippets[8].id)
        m.draft = "new"; _ = m.saveDraft()
        let current = m.snippets
        m.undo()
        #expect(m.snippets == current && !m.canUndo)
        let files = (0..<21).map { URL(fileURLWithPath: "/nonexistent-example/\($0)", isDirectory: false) }
        m.addFiles(Array(files.prefix(20)))
        m.removeFile(files[8]); m.addFiles([files[20]])
        let fileSnapshot = m.files; m.undo()
        #expect(m.files == fileSnapshot && !m.canUndo)
    }
    @Test func batchedDropProducesOrderedFileReferencesAndSingleEvent() {
        let m = ShelfModel(board: FakeShelfPasteboard(), schedulesChecks: false)
        var events: [String] = []; m.onEvent = { _, title in events.append(title) }
        let a = URL(fileURLWithPath: "/nonexistent-example/a.txt", isDirectory: false)
        let b = URL(fileURLWithPath: "/nonexistent-example/b.txt", isDirectory: false)
        let batch = ShelfDropBatch(count: 3, model: m, wasTruncated: false)
        batch.finish(index: 2, url: b); batch.finish(index: 2, url: a)
        batch.finish(index: 1, url: nil); #expect(m.files.isEmpty && events.isEmpty)
        batch.finish(index: 0, url: a)
        #expect(m.files.map(\.url) == [a,b] && events == ["2 файла"])
        #expect(m.status.contains("Некоторые ссылки недоступны"))
        #expect(shelfDropURL(a.absoluteString as NSString) == a)
        #expect(shelfDropURL(a.dataRepresentation as NSData) == a)
        #expect(shelfDropURL("https://example.invalid/a" as NSString) == nil)
        m.addFiles([URL(string:"file://localhost/nonexistent-example/a.txt")!])
        #expect(m.files.count == 2)
        #expect(ShelfModel.fileCountLabel(1) == "1 файл" && ShelfModel.fileCountLabel(5) == "5 файлов")
        #expect(ShelfModel.fileCountLabel(11) == "11 файлов")
    }
    @Test func defaultOnWithAlreadyAllowedSystemEstablishesOnlyBaseline() {
        let board = FakeShelfPasteboard(), pref = FakeHistoryPreference()
        let m = ShelfModel(board: board, historyPreference: pref, schedulesChecks: false)
        #expect(m.historyDesired && !m.historyEnabled && board.permissionChecks == 0 && board.counters == 0)
        m.activateHistoryPreference(suspended: false)
        #expect(m.historyDesired && m.historyEnabled && board.counters == 1 && board.payloadReads == 0)
        m.poll(); #expect(m.snippets.isEmpty && board.payloadReads == 0 && board.promptAttempts == 0)
        board.simulate("new allowed text"); m.poll()
        #expect(m.snippets.map(\.text) == ["new allowed text"] && pref.writes.isEmpty)
    }
    @Test func defaultOnWhenSystemAsksOrDeniesNeverPromptsAtStartup() {
        for mayAsk in [true, false] {
            let board = FakeShelfPasteboard(), pref = FakeHistoryPreference()
            board.granted = false; board.canAsk = mayAsk
            let m = ShelfModel(board: board, historyPreference: pref, schedulesChecks: false)
            m.activateHistoryPreference(suspended: false)
            board.simulate("no read"); m.poll()
            #expect(m.historyDesired && !m.historyEnabled && m.mayOfferAccess == mayAsk)
            #expect(board.counters == 0 && board.payloadReads == 0 && board.promptAttempts == 0 && pref.writes.isEmpty)
            if !mayAsk {
                m.requestAccessOnNextCopy(); m.retryHistoryPermission(); m.poll()
                #expect(board.counters == 0 && board.payloadReads == 0 && board.promptAttempts == 0)
            }
        }
    }
    @Test func manuallyDisabledDefaultPersistsAcrossFreshLaunchAndResume() {
        let board = FakeShelfPasteboard(), pref = FakeHistoryPreference()
        let m = ShelfModel(board: board, historyPreference: pref, schedulesChecks: false)
        m.activateHistoryPreference(suspended: false)
        m.setHistoryEnabled(false)
        #expect(!m.historyDesired && !m.historyEnabled && pref.writes == [false])
        let secondBoard = FakeShelfPasteboard()
        let fresh = ShelfModel(board: secondBoard, historyPreference: pref, schedulesChecks: false)
        fresh.activateHistoryPreference(suspended: false)
        secondBoard.simulate("not captured"); fresh.poll()
        fresh.setSuspended(true); fresh.setSuspended(false); fresh.poll()
        #expect(!fresh.historyDesired && !fresh.historyEnabled && fresh.snippets.isEmpty)
        #expect(secondBoard.permissionChecks == 0 && secondBoard.counters == 0 && secondBoard.payloadReads == 0)
        fresh.setHistoryEnabled(true); fresh.poll()
        #expect(pref.writes == [false,true] && fresh.historyEnabled && fresh.snippets.isEmpty)
    }
    @Test func startupWhileSuspendedMakesNoClipboardContactUntilResume() {
        let board = FakeShelfPasteboard(), m = ShelfModel(board: board, historyPreference: FakeHistoryPreference(), schedulesChecks: false)
        m.activateHistoryPreference(suspended: true)
        board.simulate("in game"); m.poll()
        #expect(m.historyDesired && !m.historyEnabled)
        #expect(board.permissionChecks == 0 && board.counters == 0 && board.payloadReads == 0)
        m.setSuspended(false); m.poll()
        #expect(m.historyEnabled && m.snippets.isEmpty && board.payloadReads == 0)
        board.simulate("out of game"); m.poll()
        #expect(m.snippets.map(\.text) == ["out of game"])
    }
    @Test func revokedAccessStopsHistoryAndDoesNotPersistAsDisable() {
        let board = FakeShelfPasteboard(), pref = FakeHistoryPreference()
        let m = ShelfModel(board: board, historyPreference: pref, schedulesChecks: false)
        m.activateHistoryPreference(suspended: false)
        board.granted = false; board.canAsk = false; board.simulate("revoked"); m.poll()
        #expect(m.historyDesired && !m.historyEnabled && pref.writes.isEmpty)
        board.simulate("another after revocation"); m.poll()
        #expect(board.payloadReads == 0 && board.promptAttempts == 0 && m.snippets.isEmpty)
        board.granted = true; m.poll()
        #expect(!m.historyEnabled && board.payloadReads == 0)
        m.retryHistoryPermission(); m.poll()
        #expect(m.historyEnabled && board.payloadReads == 0)
        board.simulate("new after explicit retry"); m.poll()
        #expect(m.snippets.map(\.text) == ["new after explicit retry"])
    }
    @Test func defaultAskExplicitNextCopyPermissionAndClearDoNotPersistAccess() {
        let board = FakeShelfPasteboard(), pref = FakeHistoryPreference()
        board.granted = false
        let m = ShelfModel(board: board, historyPreference: pref, schedulesChecks: false)
        m.activateHistoryPreference(suspended: false)
        m.requestAccessOnNextCopy(); m.poll()
        #expect(board.payloadReads == 0)
        m.clearText(); board.simulate("after clear"); m.poll()
        #expect(!m.historyEnabled && m.historyDesired && board.payloadReads == 0 && pref.writes.isEmpty)
        m.requestAccessOnNextCopy(); board.grantOnRequest = true
        board.simulate("explicit next copy"); m.poll()
        #expect(board.promptAttempts == 1 && m.historyEnabled && m.snippets.count == 1 && pref.writes.isEmpty)
        let restarted = ShelfModel(board: FakeShelfPasteboard(), historyPreference: pref, schedulesChecks: false)
        #expect(restarted.historyDesired && restarted.snippets.isEmpty && restarted.files.isEmpty && !restarted.canUndo)
    }
}
