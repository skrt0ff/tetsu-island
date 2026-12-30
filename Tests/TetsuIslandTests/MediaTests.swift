import XCTest
@testable import TetsuIsland

final class MediaTests: XCTestCase {
    func testParsesMinimalBoundedMetadata() {
        let song = IslandPlayer.decode(["Player State":"Playing", "Name":"  Тест\n  второй  ",
                                        "Artist":String(repeating:"я", count:180), "Album":"Лишнее"])
        XCTAssertEqual(song?.title, "Тест второй")
        XCTAssertEqual(song?.artist.count, 80)
    }

    func testEmptyStoppedPausedAndMalformedPacketsAreNotTracks() {
        XCTAssertNil(IslandPlayer.decode(nil))
        for state in ["Paused", "Stopped", "Unknown"] {
            XCTAssertNil(IslandPlayer.decode(["Player State":state,"Name":"Тест"]))
        }
        XCTAssertNil(IslandPlayer.decode(["Player State":"Playing", "Name":" \n "]))
        XCTAssertNil(IslandPlayer.decode(["Name":"Нет подтверждения воспроизведения"]))
        XCTAssertNil(IslandPlayer.decode(["Player State":"Playing", "Name":1337]))
    }

    @MainActor func testDefaultLifecyclePauseAndSourceIsolation() {
        let m = MediaModel(subscribeToPlayers: false)
        let track = MediaSnapshot(title:"Проверка", artist:"Тест", isPlaying:true)
        var events = 0
        m.onEvent = { _, _ in events += 1 }
        m.accept(.music, track)
        XCTAssertNil(m.nowPlaying)
        m.start()
        m.accept(.music, track); m.accept(.music, track)
        XCTAssertEqual(events, 1)
        m.accept(.spotify, nil)
        XCTAssertEqual(m.nowPlaying, track)
        m.accept(.music, nil)
        XCTAssertNil(m.nowPlaying)
        m.accept(.spotify, track)
        m.setSuspended(true); m.accept(.spotify, track)
        XCTAssertNil(m.nowPlaying)
        m.setSuspended(false)
        XCTAssertNil(m.nowPlaying)
        m.accept(.music, track); m.stop(); m.accept(.music, track)
        XCTAssertNil(m.nowPlaying)
    }
    @MainActor func testStartWhileSuspendedAndRestart() {
        let m = MediaModel(subscribeToPlayers: false)
        let track = MediaSnapshot(title:"Пример", artist:"Тест", isPlaying:true)
        m.start(suspended: true)
        m.accept(.music, track)
        XCTAssertNil(m.nowPlaying)
        m.setSuspended(false)
        m.accept(.music, track)
        XCTAssertEqual(m.nowPlaying, track)
        m.stop()
        XCTAssertNil(m.nowPlaying)
        m.start()
        XCTAssertNil(m.nowPlaying)
        m.accept(.spotify, track)
        XCTAssertEqual(m.nowPlaying, track)
        m.stop()
    }

    @MainActor func testMissingStopExpires() async throws {
        let m = MediaModel(subscribeToPlayers: false, expiryDuration: .milliseconds(5))
        let track = MediaSnapshot(title:"Пример", artist:"Тест", isPlaying:true)
        m.start()
        m.accept(.music, track)
        XCTAssertEqual(m.nowPlaying, track)
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while m.nowPlaying != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(m.nowPlaying)
        m.stop()
    }

}
