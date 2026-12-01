import Foundation
import Testing
@testable import Couchjet

struct InstallCountTests {
    private let today = "2026-11-29"

    @Test func firstLaunchOwesInstallThenActive() {
        let state = InstallCount.State(enabled: true, installSent: false, lastActiveDay: nil)
        #expect(InstallCount.events(for: state, today: today) == [.install, .active])
    }

    @Test func oneActivePerUTCDay() {
        let same = InstallCount.State(enabled: true, installSent: true, lastActiveDay: today)
        #expect(InstallCount.events(for: same, today: today).isEmpty)
        let older = InstallCount.State(enabled: true, installSent: true, lastActiveDay: "2026-11-28")
        #expect(InstallCount.events(for: older, today: today) == [.active])
    }

    @Test func aRefusedInstallIsOwedAgain() {
        let state = InstallCount.State(enabled: true, installSent: false, lastActiveDay: today)
        #expect(InstallCount.events(for: state, today: today) == [.install])
    }

    @Test func nothingWhenSwitchedOff() {
        let state = InstallCount.State(enabled: false, installSent: false, lastActiveDay: nil)
        #expect(InstallCount.events(for: state, today: today).isEmpty)
    }

    @Test func dayIsUTC() {
        #expect(InstallCount.day(Date(timeIntervalSince1970: 0)) == "1970-01-01")
        #expect(InstallCount.day(Date(timeIntervalSince1970: 86_399)) == "1970-01-01")
        #expect(InstallCount.day(Date(timeIntervalSince1970: 86_400)) == "1970-01-02")
    }

    @Test func onlyHTTPSEndpointsCount() {
        #expect(InstallCount.endpoint(nil) == nil)
        #expect(InstallCount.endpoint("") == nil)
        #expect(InstallCount.endpoint("  ") == nil)
        #expect(InstallCount.endpoint("http://count.example/v1") == nil)
        #expect(InstallCount.endpoint("https://count.example/v1")?.absoluteString == "https://count.example/v1")
    }

    @Test func bodyHasExactlyThreeFields() throws {
        let data = InstallCount.body(.active, platform: "macos", version: "0.1.0")
        #expect(String(decoding: data, as: UTF8.self) == #"{"event":"active","platform":"macos","version":"0.1.0"}"#)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(Set(object.keys) == ["event", "platform", "version"])
    }
}
