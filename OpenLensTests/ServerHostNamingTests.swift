import Foundation
import Testing
@testable import OpenLens

struct ServerHostNamingTests {

    @Test func serverInfoDecodesHostname() throws {
        let json = Data(#"{"version":"2.4.6","hostname":"Martyns-MacBook-Pro.lan","urls":[]}"#.utf8)

        let info = try JSONDecoder().decode(OCV2ServerInfo.self, from: json)

        #expect(info.hostname == "Martyns-MacBook-Pro.lan")
    }

    @Test func serverInfoWithoutHostnameStillDecodes() throws {
        let json = Data(#"{"version":"2.3.0","urls":[]}"#.utf8)

        let info = try JSONDecoder().decode(OCV2ServerInfo.self, from: json)

        #expect(info.version == "2.3.0")
        #expect(info.hostname == nil)
    }

    @Test func newConnectionIsNamedAfterItsHostWithoutNetworkSuffix() {
        let store = SavedConnectionsStore(initialConnections: [])
        let saved = store.saveConnection(serverURL: "http://192.168.1.50:4096", username: "opencode", password: "")

        store.nameAfterHost(connectionID: saved.id, hostname: "Martyns-MacBook-Pro.lan")

        #expect(store.connections.first?.displayName == "Martyns-MacBook-Pro")
    }

    @Test func existingSavedServerIsNotRenamedOnReconnect() {
        let store = SavedConnectionsStore(initialConnections: [
            SavedConnection(id: "old", serverURL: "http://192.168.1.50:4096", username: "opencode", password: ""),
        ])
        let saved = store.saveConnection(serverURL: "http://192.168.1.50:4096", username: "opencode", password: "")

        store.nameAfterHost(connectionID: saved.id, hostname: "Martyns-MacBook-Pro.lan")

        #expect(store.connections.first?.displayName == "192.168.1.50:4096")
    }

    @Test func secondServerOnSameHostIsToldApartByPort() {
        let store = SavedConnectionsStore(initialConnections: [])
        let first = store.saveConnection(serverURL: "http://192.168.1.50:4096", username: "opencode", password: "")
        store.nameAfterHost(connectionID: first.id, hostname: "studio.local")
        let second = store.saveConnection(serverURL: "http://192.168.1.50:4097", username: "opencode", password: "")

        store.nameAfterHost(connectionID: second.id, hostname: "studio.local")

        let names = Dictionary(uniqueKeysWithValues: store.connections.map { ($0.id, $0.displayName) })
        #expect(names[first.id] == "studio")
        #expect(names[second.id] == "studio (port 4097)")
    }

    @Test func hostNameSurvivesPublicSnapshotRestore() throws {
        let store = SavedConnectionsStore(initialConnections: [])
        let saved = store.saveConnection(serverURL: "http://192.168.1.50:4096", username: "opencode", password: "")
        store.nameAfterHost(connectionID: saved.id, hostname: "studio.local")
        let named = try #require(store.connections.first)

        let restored = SavedConnectionsStore.mergeKeychainConnections(
            [],
            withPublicSnapshots: [SavedConnectionPublicSnapshot(connection: named)]
        )

        #expect(restored.first?.displayName == "studio")
    }

    @Test func sameHostWithoutExplicitPortIsToldApartByDefaultPort() {
        let store = SavedConnectionsStore(initialConnections: [])
        let first = store.saveConnection(serverURL: "http://192.168.1.50:4096", username: "opencode", password: "")
        store.nameAfterHost(connectionID: first.id, hostname: "Studio.local")
        let second = store.saveConnection(serverURL: "https://studio.example.ts.net", username: "opencode", password: "")

        store.nameAfterHost(connectionID: second.id, hostname: "studio.LOCAL")

        #expect(store.connections.first { $0.id == second.id }?.displayName == "studio (port 443)")
    }

    @Test @MainActor func connectedServerLabelUsesHostName() throws {
        let client = OpenCodeClient(baseURL: try #require(URL(string: "https://abc.opentunnel.xyz")))
        let connection = ConnectionManager(
            testClient: client,
            capabilities: .v2(OCV2ServerInfo(version: "2.4.6", hostname: "MBP-Martyn.lan"))
        )

        #expect(connection.serverHostDisplay == "MBP-Martyn")
    }

    @Test func userSetNameIsNeverReplacedByHostName() {
        let store = SavedConnectionsStore(initialConnections: [])
        let saved = store.saveConnection(serverURL: "http://192.168.1.50:4096", username: "opencode", password: "")

        store.renameConnection(connectionID: saved.id, to: "  Work Mac ")
        store.nameAfterHost(connectionID: saved.id, hostname: "studio.local")

        #expect(store.connections.first?.displayName == "Work Mac")
    }

    @Test func clearingTheNameReturnsToTheHostName() {
        let store = SavedConnectionsStore(initialConnections: [
            SavedConnection(id: "old", serverURL: "http://192.168.1.50:4096", username: "opencode", password: ""),
        ])
        store.renameConnection(connectionID: "old", to: "Work Mac")

        store.renameConnection(connectionID: "old", to: " ")
        store.nameAfterHost(connectionID: "old", hostname: "studio.local")

        #expect(store.connections.first?.displayName == "studio")
    }

    @Test @MainActor func renamingTheConnectedServerUpdatesItsLabels() throws {
        let store = SavedConnectionsStore(initialConnections: [])
        let saved = store.saveConnection(serverURL: "http://192.168.1.50:4096", username: "opencode", password: "")
        let client = OpenCodeClient(baseURL: try #require(URL(string: "http://192.168.1.50:4096")))
        let connection = ConnectionManager(
            testClient: client,
            capabilities: .v2(OCV2ServerInfo(version: "2.4.6", hostname: "studio.local"))
        )
        connection.savedConnectionsStore = store

        connection.renameActiveServer(to: "Work Mac")
        #expect(connection.serverHostDisplay == "Work Mac")
        #expect(store.connections.first { $0.id == saved.id }?.displayName == "Work Mac")

        connection.renameActiveServer(to: "")
        #expect(connection.serverHostDisplay == "studio")
        #expect(store.connections.first { $0.id == saved.id }?.displayName == "studio")
    }
}
