import Foundation
import Testing
@testable import Couchjet

struct LocalPairingSecurityTests {
    @Test func normalizesAccountIDs() {
        #expect(Pairing.normalizedAccountID("42") == "KgAAAAAAAAA=")
        #expect(Pairing.normalizedAccountID("KgAAAAAAAAA=") == "KgAAAAAAAAA=")
        #expect(Pairing.normalizedAccountID("0") == nil)
        #expect(Pairing.normalizedAccountID("18446744073709551616") == nil)
        #expect(Pairing.normalizedAccountID("username") == nil)
        #expect(Pairing.normalizedAccountID("AAAAAAAAAAA=") == nil)
    }

    @Test func noUpdaterOrTelemetryConfiguration() {
        for key in ["SUFeedURL", "SUPublicEDKey", "CouchjetPostHogKey", "CouchjetCountURL", "CouchjetUpdateFeed"] {
            #expect(Bundle.main.object(forInfoDictionaryKey: key) == nil)
        }
    }

    @Test func validatesConsoleIdentity() {
        #expect(PairingCredentialStore.canonicalMAC("AABBCCDDEEFF") == "aabbccddeeff")
        #expect(PairingCredentialStore.canonicalMAC("192.168.50.6") == nil)
        #expect(PairingCredentialStore.canonicalMAC("aabbccddeefg") == nil)
    }

    @Test func acceptsOnlyPrivateOrLinkLocalIPv4() {
        for address in ["192.168.50.6", "10.0.0.1", "172.16.0.1", "172.31.255.254", "169.254.1.2"] {
            #expect(LANEngine.isLocalAddress(address))
        }
        for address in ["8.8.8.8", "172.32.0.1", "127.0.0.1", "192.168.1.256", "192.168.1.1.example", "::1", "192.168..1", "192.168.+1.1"] {
            #expect(!LANEngine.isLocalAddress(address))
        }
    }
}
