import Foundation
import Testing
@testable import OpenLens

@MainActor
struct ServerAppearanceTests {
    private func store() -> SavedConnectionsStore {
        let store = SavedConnectionsStore(initialConnections: [
            SavedConnection(id: "a", serverURL: "192.168.1.50:4096", username: "me", password: "secret-a", lastConnectedAt: Date(timeIntervalSince1970: 200)),
            SavedConnection(id: "b", serverURL: "192.168.1.51:4096", username: "me", password: "secret-b", lastConnectedAt: Date(timeIntervalSince1970: 100)),
        ])
        return store
    }

    @Test func aliasChangesOnlyTheLabel() {
        let store = store()
        store.setAppearance(connectionID: "a", alias: "  Work Mac ", colorTag: .blue)
        let a = store.connections.first { $0.id == "a" }!
        #expect(a.displayName == "Work Mac")
        #expect(a.serverURL == "192.168.1.50:4096")
        #expect(a.id == "a")
        #expect(a.password == "secret-a")
        #expect(a.username == "me")
        #expect(a.serverColor == .blue)
    }

    @Test func emptyAliasFallsBackToNameThenAddress() {
        let store = store()
        store.setAppearance(connectionID: "a", alias: "X", colorTag: nil)
        store.setAppearance(connectionID: "a", alias: "   ", colorTag: nil)
        #expect(store.connections.first { $0.id == "a" }!.displayName == "192.168.1.50:4096")
    }

    @Test func similarServersCanBeToldApartWithoutColour() {
        let store = store()
        store.setAppearance(connectionID: "a", alias: "Laptop", colorTag: nil)
        store.setAppearance(connectionID: "b", alias: "Desktop", colorTag: nil)
        let names = store.connections.map(\.displayName)
        #expect(Set(names).count == 2)
    }

    @Test func publicSnapshotKeepsAliasAndColourButNotThePassword() {
        let store = store()
        store.setAppearance(connectionID: "b", alias: "Desktop", colorTag: .green)
        let connection = store.connections.first { $0.id == "b" }!
        let restored = SavedConnectionPublicSnapshot(connection: connection).savedConnectionWithoutPassword()
        #expect(restored.alias == "Desktop")
        #expect(restored.serverColor == .green)
        #expect(restored.password.isEmpty)
    }

    @Test func preparingASwitchOnlyReordersAndTouchesTime() {
        let store = store()
        store.prepareSwitch(to: "b")
        #expect(store.mostRecent?.id == "b")
        #expect(store.mostRecent?.password == "secret-b")
        #expect(store.connections.count == 2)
    }
}
