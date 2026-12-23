import XCTest
import SwiftData
@testable import RuaKey

@MainActor
final class KeyboardIdentityTests: XCTestCase {
    func testIdentitySoundTokenExpandsToAllRawMembers() {
        let snapshot = makeIdentitySnapshot(id: "i1", name: "Desk", members: ["a", "b"])

        XCTAssertEqual(
            AppState.expandedSoundScope(
                tokens: ["identity:i1", "raw-c"],
                snapshot: snapshot
            ),
            SoundScopeExpansion(
                rawDeviceKeys: ["a", "b", "raw-c"],
                unresolvedIdentityTokens: []
            )
        )
    }

    func testUnknownIdentitySoundTokenIsReportedWhileRawTokenRemainsValid() {
        let snapshot = makeIdentitySnapshot(id: "i1", name: "Desk", members: ["a"])

        XCTAssertEqual(
            AppState.expandedSoundScope(
                tokens: ["identity:missing", "raw-c"],
                snapshot: snapshot
            ),
            SoundScopeExpansion(
                rawDeviceKeys: ["raw-c"],
                unresolvedIdentityTokens: ["identity:missing"]
            )
        )
    }

    func testMonitorOnlyScopeUsesResolvedRawKeysAndFailsClosedForUnresolvedIdentity() {
        let monitor = KeyboardMonitor.shared
        defer { monitor.setSoundScope(allowlist: false, devices: []) }

        monitor.setSoundScope(allowlist: true, devices: ["member-a"])
        XCTAssertTrue(monitor.soundScopeAllowsDevice("member-a"))
        XCTAssertFalse(monitor.soundScopeAllowsDevice("other"))

        monitor.setSoundScope(
            allowlist: true,
            devices: ["raw-selected"],
            hasUnresolvedIdentityTokens: true
        )
        XCTAssertFalse(monitor.soundScopeAllowsDevice("raw-selected"))
        XCTAssertFalse(monitor.soundScopeAllowsDevice("other"))
    }

    func testMonitorExceptScopeUsesResolvedRawKeysAndFailsClosedForUnresolvedIdentity() {
        let monitor = KeyboardMonitor.shared
        defer { monitor.setSoundScope(allowlist: false, devices: []) }

        monitor.setSoundScope(allowlist: false, devices: ["member-a"])
        XCTAssertFalse(monitor.soundScopeAllowsDevice("member-a"))
        XCTAssertTrue(monitor.soundScopeAllowsDevice("other"))

        monitor.setSoundScope(
            allowlist: false,
            devices: ["raw-excluded"],
            hasUnresolvedIdentityTokens: true
        )
        XCTAssertFalse(monitor.soundScopeAllowsDevice("raw-excluded"))
        XCTAssertFalse(monitor.soundScopeAllowsDevice("other"))
    }

    func testOrphanMembershipRestoresRawSoundTokenForOnlyScope() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["identity:missing"])
        defer { harness.cleanup() }
        try harness.seedMembership(deviceKey: "a", identityID: "missing", soundSelected: true)

        let snapshot = try harness.store.snapshot()
        let tokens = harness.selectedTokens
        let expansion = AppState.expandedSoundScope(tokens: tokens, snapshot: snapshot)

        XCTAssertEqual(tokens, ["a"])
        XCTAssertEqual(
            expansion,
            SoundScopeExpansion(rawDeviceKeys: ["a"], unresolvedIdentityTokens: [])
        )
        let monitor = KeyboardMonitor.shared
        defer { monitor.setSoundScope(allowlist: false, devices: []) }
        monitor.setSoundScope(
            allowlist: true,
            devices: expansion.rawDeviceKeys,
            hasUnresolvedIdentityTokens: expansion.hasUnresolvedIdentityTokens
        )
        XCTAssertTrue(monitor.soundScopeAllowsDevice("a"))
        XCTAssertFalse(monitor.soundScopeAllowsDevice("other"))
    }

    func testOrphanMembershipRestoresRawExclusionForExceptScopeWithoutFailingOpen() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["identity:missing"])
        defer { harness.cleanup() }
        try harness.seedMembership(deviceKey: "a", identityID: "missing", soundSelected: true)

        let snapshot = try harness.store.snapshot()
        let tokens = harness.selectedTokens
        let expansion = AppState.expandedSoundScope(tokens: tokens, snapshot: snapshot)

        XCTAssertEqual(tokens, ["a"])
        XCTAssertEqual(
            expansion,
            SoundScopeExpansion(rawDeviceKeys: ["a"], unresolvedIdentityTokens: [])
        )
        let monitor = KeyboardMonitor.shared
        defer { monitor.setSoundScope(allowlist: false, devices: []) }
        monitor.setSoundScope(
            allowlist: false,
            devices: expansion.rawDeviceKeys,
            hasUnresolvedIdentityTokens: expansion.hasUnresolvedIdentityTokens
        )
        XCTAssertFalse(monitor.soundScopeAllowsDevice("a"))
        XCTAssertTrue(monitor.soundScopeAllowsDevice("other"))
    }

    func testSoundRowsShowIdentityOnceAndExcludeItsRawMembers() {
        let snapshot = makeIdentitySnapshot(
            id: "i1", name: "Desk", members: ["a", "b"],
            devices: [
                "a": makeDeviceMetadata(key: "a", name: "Cable", transport: "USB"),
                "b": makeDeviceMetadata(key: "b", name: "Radio", transport: "Bluetooth"),
                "raw": makeDeviceMetadata(key: "raw", name: "Portable", transport: "USB")
            ]
        )
        let live = [
            makeHIDDevice(key: "a", name: "Cable", transport: "USB", connected: true),
            makeHIDDevice(key: "raw", name: "Portable", transport: "USB", connected: false)
        ]

        let rows = SoundSettingsTab.makeRows(
            snapshot: snapshot,
            liveDevices: live,
            scopedTokens: ["identity:i1", "a", "raw"]
        )

        XCTAssertEqual(rows.map(\.token), ["identity:i1", "raw"])
        XCTAssertEqual(rows.first?.displayName, "Desk")
        XCTAssertEqual(rows.first?.memberCount, 2)
        XCTAssertTrue(rows.first?.connected == true)
        XCTAssertTrue(rows.first?.selected == true)
        XCTAssertEqual(rows.last?.displayName, "Portable")
        XCTAssertTrue(rows.last?.selected == true)
    }

    func testLiveBreakdownCanonicalizesMemberDeltaIntoExistingIdentity() {
        let snapshot = makeIdentitySnapshot(id: "i1", name: "Desk", members: ["a", "b"])
        let current = [KeyboardBreakdown(
            id: "identity:i1", displayName: "Desk", transport: "usb",
            keystrokes: 10, share: 1
        )]
        let buckets = [EventAggregator.BucketSnapshot(
            deviceKey: "b", bucketStart: .now,
            total: 5, backspaces: 0, modifiers: 0,
            letters: 5, digits: 0, space: 0, other: 0
        )]

        let result = AppState.addBreakdown(
            current, buckets: buckets, devices: [], identitySnapshot: snapshot
        )

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.id, "identity:i1")
        XCTAssertEqual(result.first?.displayName, "Desk")
        XCTAssertEqual(result.first?.keystrokes, 15)
        XCTAssertEqual(result.first?.share, 1)
    }

    func testSourcesIdentityRowUsesMembersForConnectionAndPresentation() {
        let snapshot = makeIdentitySnapshot(
            id: "i1", name: "Desk", members: ["a", "b"],
            devices: [
                "a": makeDeviceMetadata(key: "a", name: "Cable", transport: "USB"),
                "b": makeDeviceMetadata(key: "b", name: "Radio", transport: "Bluetooth")
            ]
        )
        let breakdown = [KeyboardBreakdown(
            id: "identity:i1", displayName: "Desk", transport: "multiple",
            keystrokes: 15, share: 1
        )]
        let devices = [
            makeHIDDevice(key: "a", name: "Cable", transport: "USB", connected: false),
            makeHIDDevice(key: "b", name: "Radio", transport: "Bluetooth", connected: true)
        ]

        let rows = SourcesView.makeRows(
            breakdown: breakdown, devices: devices, identitySnapshot: snapshot
        )

        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.id, "identity:i1")
        XCTAssertEqual(rows.first?.name, "Desk")
        XCTAssertTrue(rows.first?.subtitle.contains("2") == true)
        XCTAssertFalse(rows.first?.subtitle.localizedCaseInsensitiveContains("VID") == true)
        XCTAssertEqual(rows.first?.transportLabel, "Multiple")
        XCTAssertTrue(rows.first?.isConnected == true)
    }

    func testHistoricalRowsExcludeCurrentlyConnectedKeyboardsWithoutActivity() {
        let snapshot = makeIdentitySnapshot(id: "i1", name: "Desk", members: ["a", "b"])
        let devices = [makeHIDDevice(key: "a", name: "Cable", transport: "USB", connected: true)]
        XCTAssertEqual(SourcesView.makeRows(breakdown: [], devices: devices, identitySnapshot: snapshot).count, 1)
        XCTAssertTrue(SourcesView.makeRows(breakdown: [], includeConnected: false,
                                           devices: devices, identitySnapshot: snapshot).isEmpty)
    }

    func testSourcesIdentityTransportUsesLiveFirstMemberTransportSet() {
        let snapshot = makeIdentitySnapshot(
            id: "i1", name: "Desk", members: ["a", "b"],
            devices: [
                "a": makeDeviceMetadata(key: "a", name: "Cable", transport: "USB"),
                "b": makeDeviceMetadata(key: "b", name: "Radio", transport: "Bluetooth")
            ]
        )
        let breakdown = [KeyboardBreakdown(
            id: "identity:i1", displayName: "Desk", transport: "multiple",
            keystrokes: 15, share: 1
        )]
        let devices = [
            makeHIDDevice(key: "a", name: "Cable", transport: "USB", connected: true),
            makeHIDDevice(key: "b", name: "Radio", transport: "USB", connected: true)
        ]

        let rows = SourcesView.makeRows(
            breakdown: breakdown, devices: devices, identitySnapshot: snapshot
        )

        XCTAssertEqual(rows.first?.transport, "USB")
        XCTAssertEqual(rows.first?.transportLabel, "Wired")
    }

    func testSourcesUnassignedRowKeepsVIDPIDMetadataAndRealConnectionState() {
        let snapshot = KeyboardIdentitySnapshot(devicesByKey: [
            "raw": makeDeviceMetadata(
                key: "raw", name: "Portable", transport: "USB",
                vendorID: 0x1234, productID: 0xABCD
            )
        ])
        let breakdown = [KeyboardBreakdown(
            id: "raw", displayName: "Portable", transport: "USB",
            keystrokes: 9, share: 1
        )]

        let rows = SourcesView.makeRows(
            breakdown: breakdown, devices: [], identitySnapshot: snapshot
        )

        XCTAssertEqual(rows.first?.subtitle, "VID 0x1234 · PID 0xABCD")
        XCTAssertFalse(rows.first?.isConnected == true)
    }

    func testDayContextCanonicalizesIdentityMembers() throws {
        let harness = try IdentityHarness(deviceKeys: ["a", "b"])
        defer { harness.cleanup() }
        let context = ModelContext(harness.container)
        context.insert(DeviceDailySummary(day: day(offset: 0), deviceKey: "a", total: 10))
        context.insert(DeviceDailySummary(day: day(offset: 0), deviceKey: "b", total: 5))
        try context.save()
        let keyboards = try context.fetch(FetchDescriptor<KeyboardRecord>())
        let snapshot = makeIdentitySnapshot(id: "i1", name: "Desk", members: ["a", "b"])

        let result = StatsQueries.dayContext(
            context: context, day: day(offset: 0), keyboards: keyboards,
            identitySnapshot: snapshot
        )

        XCTAssertEqual(result.keyboards, [
            DayContext.KbUse(name: "Desk", transport: "usb", keys: 15)
        ])
    }

    func testReloadWaitsForPendingKeyboardRecordBeforeLoadingSnapshot() async throws {
        let harness = try IdentityHarness()
        defer { harness.cleanup() }
        let gate = AsyncTestGate()
        let writer = RuntimeStoreWriter(modelContainer: harness.container)
        let pendingWrite = Task {
            await gate.wait()
            _ = await writer.upsertKeyboard(
                makeHIDDevice(key: "late", name: "Just Connected", transport: "USB", connected: true)
            )
        }
        let reload = Task { @MainActor in
            try await AppState.loadKeyboardIdentitySnapshot(
                after: pendingWrite,
                from: harness.store
            )
        }

        try await Task.sleep(for: .milliseconds(20))
        await gate.open()
        let snapshot = try await reload.value

        XCTAssertEqual(snapshot.devicesByKey["late"]?.displayName, "Just Connected")
    }

    func testReloadRawLifetimeMergePreservesFlushThatArrivedDuringQuery() {
        let queriedBeforeFlush = ["a": 10, "c": 7]
        let currentAfterFlush = ["a": 15, "b": 2]

        let result = AppState.mergeReloadedRawKeyboardLifetimeTotals(
            current: currentAfterFlush,
            queried: queriedBeforeFlush
        )

        XCTAssertEqual(result, ["a": 15, "b": 2, "c": 7])
    }

    func testResolverCanonicalizesMembersAndIgnoresOrphanMembership() {
        let snapshot = KeyboardIdentitySnapshot(
            identitiesByID: ["i1": .init(id: "i1", displayName: "Desk", createdAt: .distantPast, updatedAt: .distantPast)],
            identityIDByDeviceKey: ["a": "i1", "b": "i1", "orphan": "missing"],
            memberKeysByIdentityID: ["i1": ["a", "b"]],
            devicesByKey: [
                "a": makeDeviceMetadata(key: "a", name: "A", transport: "usb"),
                "b": makeDeviceMetadata(key: "b", name: "B", transport: "bluetooth"),
                "orphan": makeDeviceMetadata(key: "orphan", name: "O", transport: "usb")
            ]
        )
        let resolver = KeyboardIdentityResolver(snapshot: snapshot)

        XCTAssertEqual(resolver.canonicalID(for: "a"), "identity:i1")
        XCTAssertEqual(resolver.canonicalID(for: "b"), "identity:i1")
        XCTAssertEqual(resolver.canonicalID(for: "orphan"), "orphan")
        XCTAssertEqual(resolver.displayName(for: "a"), "Desk")
        XCTAssertEqual(resolver.transport(forCanonicalID: "identity:i1"), "multiple")
        XCTAssertEqual(resolver.memberKeys(for: "identity:i1"), ["a", "b"])
    }

    func testResolverUsesRawMetadataForAnUnassignedDevice() {
        let snapshot = KeyboardIdentitySnapshot(
            devicesByKey: ["raw": makeDeviceMetadata(key: "raw", name: "Portable", transport: "USB")]
        )
        let resolver = KeyboardIdentityResolver(snapshot: snapshot)

        XCTAssertEqual(resolver.canonicalID(for: "raw"), "raw")
        XCTAssertEqual(resolver.displayName(for: "raw"), "Portable")
        XCTAssertEqual(resolver.transport(forCanonicalID: "raw"), "usb")
        XCTAssertEqual(resolver.memberKeys(for: "raw"), ["raw"])
    }

    func testResolverReturnsEmptyTransportForAnIdentityWithoutMembers() {
        let snapshot = KeyboardIdentitySnapshot(
            identitiesByID: ["empty": .init(id: "empty", displayName: "Travel", createdAt: .distantPast, updatedAt: .distantPast)]
        )
        let resolver = KeyboardIdentityResolver(snapshot: snapshot)

        XCTAssertEqual(resolver.transport(forCanonicalID: "identity:empty"), "")
        XCTAssertEqual(resolver.memberKeys(for: "identity:empty"), [])
    }

    func testCreateTrimsNameAndRejectsCaseInsensitiveDuplicate() throws {
        let harness = try IdentityHarness()
        defer { harness.cleanup() }

        let first = try harness.store.createIdentity(name: "  Desk  ", assigning: nil)

        XCTAssertEqual(try harness.store.snapshot().identitiesByID[first]?.displayName, "Desk")
        XCTAssertThrowsError(try harness.store.createIdentity(name: "desk", assigning: nil)) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .duplicateName)
        }
    }

    func testCreateAndRenameValidateNameBoundaries() throws {
        let harness = try IdentityHarness()
        defer { harness.cleanup() }

        XCTAssertThrowsError(try harness.store.createIdentity(name: " \n ", assigning: nil)) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .emptyName)
        }
        XCTAssertThrowsError(try harness.store.createIdentity(name: String(repeating: "a", count: 81), assigning: nil)) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .nameTooLong)
        }

        let first = try harness.store.createIdentity(name: "Desk", assigning: nil)
        let second = try harness.store.createIdentity(name: "Travel", assigning: nil)
        XCTAssertThrowsError(try harness.store.renameIdentity(id: second, name: " DESK ")) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .duplicateName)
        }
        try harness.store.renameIdentity(id: first, name: "  Main Desk  ")
        XCTAssertEqual(try harness.store.snapshot().identitiesByID[first]?.displayName, "Main Desk")
    }

    func testAssignMovesSingleMembershipAndUnassignRestoresRawDevice() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"])
        defer { harness.cleanup() }

        let first = try harness.store.createIdentity(name: "First", assigning: "a")
        let second = try harness.store.createIdentity(name: "Second", assigning: nil)
        try harness.store.assign(deviceKey: "a", to: second)
        XCTAssertEqual(try harness.store.snapshot().identityIDByDeviceKey["a"], second)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try harness.memberCount(deviceKey: "a"), 1)

        try harness.store.unassign(deviceKey: "a")
        let snapshot = try harness.store.snapshot()
        XCTAssertNil(snapshot.identityIDByDeviceKey["a"])
        XCTAssertEqual(snapshot.devicesByKey["a"]?.displayName, "A")
    }

    func testMissingIdentityOrDeviceFailsWithoutPartialWrite() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"])
        defer { harness.cleanup() }

        let id = try harness.store.createIdentity(name: "Desk", assigning: nil)
        XCTAssertThrowsError(try harness.store.assign(deviceKey: "missing", to: id)) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .deviceNotFound)
        }
        XCTAssertThrowsError(try harness.store.assign(deviceKey: "a", to: "missing")) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .identityNotFound)
        }
        XCTAssertThrowsError(try harness.store.createIdentity(name: "Invalid", assigning: "missing")) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .deviceNotFound)
        }
        XCTAssertNil(try harness.store.snapshot().identitiesByID.values.first { $0.displayName == "Invalid" })
    }

    func testSaveFailureRollsBackModelsAndSoundTokens() throws {
        enum InjectedFailure: Error { case save }
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }
        let failingStore = KeyboardIdentityStore(
            container: harness.container,
            defaults: harness.defaults,
            saveOperation: { _ in throw InjectedFailure.save }
        )

        XCTAssertThrowsError(try failingStore.createIdentity(name: "Desk", assigning: "a")) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .saveFailed)
        }
        XCTAssertTrue(try failingStore.snapshot().identitiesByID.isEmpty)
        XCTAssertEqual(harness.selectedTokens, ["a"])
    }

    func testDeleteIdentityRestoresMembersWithoutDeletingRawOrStatistics() throws {
        let harness = try IdentityHarness(deviceKeys: ["a", "b"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }
        try harness.seedBucket(deviceKey: "a", total: 7)
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        try harness.store.assign(deviceKey: "b", to: id)

        try harness.store.deleteIdentity(id: id)

        XCTAssertTrue(try harness.store.snapshot().identitiesByID.isEmpty)
        XCTAssertEqual(try harness.rawDeviceCount(), 2)
        XCTAssertEqual(try harness.bucketTotal(deviceKey: "a"), 7)
        XCTAssertEqual(harness.selectedTokens, ["a"])
    }

    func testAddingToExistingIdentityKeepsTargetSoundStateAndPreservesIncomingSnapshot() throws {
        let harness = try IdentityHarness(deviceKeys: ["a", "b"], selectedRawKeys: ["b"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        _ = try harness.store.setIdentitySoundSelected(id: id, selected: false)

        try harness.store.assign(deviceKey: "b", to: id)

        XCTAssertFalse(harness.selectedTokens.contains("identity:\(id)"))
        try harness.store.unassign(deviceKey: "b")
        XCTAssertTrue(harness.selectedTokens.contains("b"))
    }

    func testCreatingIdentityConvertsSelectedRawTokenToIdentityToken() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }

        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")

        XCTAssertEqual(harness.selectedTokens, ["identity:\(id)"])
        XCTAssertTrue(try harness.memberSnapshot(deviceKey: "a"))
    }

    func testExplicitIdentitySoundChangeRewritesAllMemberSnapshots() throws {
        let harness = try IdentityHarness(deviceKeys: ["a", "b"], selectedRawKeys: ["b"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        try harness.store.assign(deviceKey: "b", to: id)

        let selected = try harness.store.setIdentitySoundSelected(id: id, selected: true)
        XCTAssertEqual(selected, ["identity:\(id)"])
        try harness.store.unassign(deviceKey: "a")
        try harness.store.unassign(deviceKey: "b")

        XCTAssertTrue(harness.selectedTokens.isSuperset(of: ["a", "b"]))
        XCTAssertTrue(harness.selectedTokens.contains("identity:\(id)"))
    }

    func testTransferUsesSourceSnapshotButTargetCurrentState() throws {
        let harness = try IdentityHarness(deviceKeys: ["a", "b"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }
        let source = try harness.store.createIdentity(name: "Source", assigning: "a")
        let target = try harness.store.createIdentity(name: "Target", assigning: "b")
        XCTAssertTrue(harness.selectedTokens.contains("identity:\(source)"))
        XCTAssertFalse(harness.selectedTokens.contains("identity:\(target)"))

        try harness.store.assign(deviceKey: "a", to: target)

        XCTAssertFalse(harness.selectedTokens.contains("identity:\(target)"))
        try harness.store.unassign(deviceKey: "a")
        XCTAssertTrue(harness.selectedTokens.contains("a"))
    }

    func testSnapshotReconcileAfterRestartDoesNotRecaptureMemberState() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        harness.defaults.set(["a"], forKey: KeyboardIdentityStore.scopedDevicesKey)

        let restarted = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)
        _ = try restarted.snapshot()

        XCTAssertEqual(harness.selectedTokens, ["identity:\(id)"])
        try restarted.unassign(deviceKey: "a")
        XCTAssertTrue(harness.selectedTokens.contains("a"))
        XCTAssertTrue(harness.selectedTokens.contains("identity:\(id)"))
    }

    func testPendingAssignmentJournalUsesAfterTokensWhenDatabaseCommitted() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        let before: Set<String> = ["a"]
        let after: Set<String> = ["identity:\(id)"]
        harness.defaults.set(Array(before), forKey: KeyboardIdentityStore.scopedDevicesKey)
        try harness.seedJournal(before: before, after: after, expected: .membership(deviceKey: "a", identityID: id))

        _ = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)

        XCTAssertEqual(harness.selectedTokens, after)
        XCTAssertNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))
    }

    func testPendingCreateJournalUsesBeforeTokensWhenDatabaseNotCommitted() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }
        let before: Set<String> = ["a"]
        let after: Set<String> = ["identity:new"]
        try harness.seedJournal(before: before, after: after, expected: .identityExists(id: "new"))

        _ = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)

        XCTAssertEqual(harness.selectedTokens, before)
        XCTAssertNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))
    }

    func testPendingDeleteJournalUsesAfterTokensWhenDatabaseCommitted() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        try harness.deleteIdentityRowsDirectly(id: id)
        let before: Set<String> = ["identity:\(id)"]
        let after: Set<String> = ["a"]
        harness.defaults.set(Array(before), forKey: KeyboardIdentityStore.scopedDevicesKey)
        try harness.seedJournal(before: before, after: after, expected: .identityDeleted(id: id))

        _ = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)

        XCTAssertEqual(harness.selectedTokens, after)
    }

    func testPendingUnassignJournalUsesBeforeTokensWhenDatabaseNotCommitted() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        let before: Set<String> = ["identity:\(id)"]
        let after: Set<String> = ["a"]
        try harness.seedJournal(before: before, after: after, expected: .membership(deviceKey: "a", identityID: nil))

        _ = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)

        XCTAssertEqual(harness.selectedTokens, before)
    }

    func testPendingSoundToggleJournalUsesAfterTokensWhenDatabaseCommitted() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        let marker = Date(timeIntervalSince1970: 1_800_000_000)
        try harness.setSoundSnapshotDirectly(id: id, selected: true, updatedAt: marker)
        let before: Set<String> = []
        let after: Set<String> = ["identity:\(id)"]
        try harness.seedJournal(before: before, after: after, expected: .identitySound(id: id, updatedAt: marker))

        _ = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)

        XCTAssertEqual(harness.selectedTokens, after)
    }

    func testPendingSoundToggleJournalUsesBeforeTokensWhenDatabaseNotCommitted() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        let before: Set<String> = []
        let after: Set<String> = ["identity:\(id)"]
        let uncommittedMarker = Date(timeIntervalSince1970: 1_800_000_000)
        try harness.seedJournal(
            before: before,
            after: after,
            expected: .identitySound(id: id, updatedAt: uncommittedMarker)
        )

        _ = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)

        XCTAssertEqual(harness.selectedTokens, before)
    }

    func testUnresolvedCommittedToggleJournalBlocksRenameAndLaterRecoversAfterTokens() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        let sync = SynchronizationSequence([true, false, false])
        let interrupted = KeyboardIdentityStore(
            container: harness.container,
            defaults: harness.defaults,
            synchronizeOperation: { _ in sync.next() }
        )
        _ = try interrupted.setIdentitySoundSelected(id: id, selected: true)

        XCTAssertThrowsError(try interrupted.renameIdentity(id: id, name: "Renamed")) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .saveFailed)
        }
        XCTAssertEqual(try harness.identityName(id: id), "Desk")
        XCTAssertEqual(harness.selectedTokens, ["identity:\(id)"])
        XCTAssertNotNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))

        let restarted = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)
        XCTAssertEqual(restarted.selectedSoundTokens(), ["identity:\(id)"])
        try restarted.renameIdentity(id: id, name: "Renamed")
        XCTAssertEqual(try harness.identityName(id: id), "Renamed")
    }

    func testInterruptedRawSoundToggleRecoversBeforeNextToggleAfterRestart() throws {
        let harness = try IdentityHarness()
        defer { harness.cleanup() }
        let sync = SynchronizationSequence([true, false])
        let interrupted = KeyboardIdentityStore(
            container: harness.container,
            defaults: harness.defaults,
            synchronizeOperation: { _ in sync.next() }
        )

        XCTAssertThrowsError(try interrupted.setSoundTokenSelected("raw-a", selected: true)) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .saveFailed)
        }
        XCTAssertNotNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))

        let restarted = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)
        XCTAssertEqual(restarted.selectedSoundTokens(), ["raw-a"])
        XCTAssertNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))
        XCTAssertEqual(
            try restarted.setSoundTokenSelected("raw-b", selected: true),
            ["raw-a", "raw-b"]
        )
    }

    func testRawSoundToggleRecoversOlderPendingJournalBeforeSavingAndRestarting() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["raw-old"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        let marker = Date(timeIntervalSince1970: 1_800_000_100)
        try harness.setSoundSnapshotDirectly(id: id, selected: true, updatedAt: marker)
        let before: Set<String> = ["raw-old"]
        let after: Set<String> = ["raw-old", "identity:\(id)"]
        harness.defaults.set(Array(before), forKey: KeyboardIdentityStore.scopedDevicesKey)
        try harness.seedJournal(
            before: before,
            after: after,
            expected: .identitySound(id: id, updatedAt: marker)
        )

        XCTAssertEqual(
            try harness.store.setSoundTokenSelected("raw-new", selected: true),
            ["raw-old", "raw-new", "identity:\(id)"]
        )

        let restarted = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)
        XCTAssertEqual(
            restarted.selectedSoundTokens(),
            ["raw-old", "raw-new", "identity:\(id)"]
        )
        XCTAssertNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))
    }

    func testFailedSoundRowToggleDoesNotApplyTokensToUIState() throws {
        let harness = try IdentityHarness()
        defer { harness.cleanup() }
        let failingStore = KeyboardIdentityStore(
            container: harness.container,
            defaults: harness.defaults,
            synchronizeOperation: { _ in false }
        )
        let row = SoundKeyboardRow(
            token: "raw-a",
            displayName: "A",
            memberCount: nil,
            connected: true,
            transport: "USB",
            selected: false,
            kind: .raw("raw-a")
        )
        var appliedTokens: Set<String>?

        XCTAssertThrowsError(
            try SoundSettingsTab.commitToggle(row: row, store: failingStore) {
                appliedTokens = $0
            }
        ) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .saveFailed)
        }
        XCTAssertNil(appliedTokens)
    }

    func testPendingEraseJournalUsesAfterTokensWhenDatabaseCommitted() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        try harness.deleteIdentityRowsDirectly(id: id)
        let before: Set<String> = ["raw", "identity:\(id)"]
        let after: Set<String> = ["raw"]
        harness.defaults.set(Array(before), forKey: KeyboardIdentityStore.scopedDevicesKey)
        try harness.seedJournal(before: before, after: after, expected: .identityTablesEmpty)

        _ = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)

        XCTAssertEqual(harness.selectedTokens, after)
        XCTAssertNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))
    }

    func testPendingEraseJournalUsesBeforeTokensWhenDatabaseNotCommitted() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        let before: Set<String> = ["raw", "identity:\(id)"]
        let after: Set<String> = ["raw"]
        harness.defaults.set(Array(before), forKey: KeyboardIdentityStore.scopedDevicesKey)
        try harness.seedJournal(before: before, after: after, expected: .identityTablesEmpty)

        _ = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)

        XCTAssertEqual(harness.selectedTokens, before)
        XCTAssertNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))
    }

    func testBatchMergeIsAtomicAndRestoresPerDeviceSoundOnSplit() throws {
        let harness = try IdentityHarness(deviceKeys: ["a", "b"], selectedRawKeys: ["a"])
        defer { harness.cleanup() }
        XCTAssertThrowsError(try harness.store.createIdentity(name: "Desk", deviceKeys: ["a", "missing"]))
        XCTAssertEqual(try harness.identityRowCount(), 0)
        XCTAssertEqual(try harness.membershipRowCount(), 0)
        let id = try harness.store.createIdentity(name: "Desk", deviceKeys: ["a", "b"])
        XCTAssertEqual(try harness.membershipRowCount(), 2)
        XCTAssertEqual(harness.selectedTokens, ["identity:\(id)"])
        try harness.store.deleteIdentity(id: id)
        XCTAssertEqual(harness.selectedTokens, ["a"])
    }

    func testEraseAllCommitsIdentityRowsAndTokenCleanupTogether() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a", "raw"])
        defer { harness.cleanup() }
        _ = try harness.store.createIdentity(name: "Desk", assigning: "a")
        try harness.seedBucket(deviceKey: "a", total: 7)

        let ok = DataStore.eraseAll(
            context: ModelContext(harness.container),
            defaults: harness.defaults
        )

        XCTAssertEqual(ok, .erased)
        XCTAssertEqual(harness.selectedTokens, ["raw"])
        XCTAssertEqual(try harness.identityRowCount(), 0)
        XCTAssertEqual(try harness.membershipRowCount(), 0)
        XCTAssertEqual(try harness.rawDeviceCount(), 0)
        XCTAssertEqual(try harness.bucketTotal(deviceKey: "a"), 0)
        XCTAssertNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))
    }

    func testEraseAllSaveFailureKeepsTokensAndRecoveryJournal() throws {
        enum InjectedFailure: Error { case save }
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a", "raw"])
        defer { harness.cleanup() }
        let id = try harness.store.createIdentity(name: "Desk", assigning: "a")
        let before = harness.selectedTokens

        let ok = DataStore.eraseAll(
            context: ModelContext(harness.container),
            defaults: harness.defaults,
            saveOperation: { _ in throw InjectedFailure.save }
        )

        XCTAssertEqual(ok, .unchanged)
        XCTAssertEqual(harness.selectedTokens, before)
        XCTAssertNotNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))
        XCTAssertEqual(try harness.identityRowCount(), 1)
        XCTAssertEqual(try harness.membershipRowCount(), 1)

        _ = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)
        XCTAssertEqual(harness.selectedTokens, ["raw", "identity:\(id)"])
        XCTAssertNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))
    }

    func testEraseJournalRemovalSyncFailureStaysRecoverableAndBlocksWrites() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"], selectedRawKeys: ["a", "raw"])
        defer { harness.cleanup() }
        _ = try harness.store.createIdentity(name: "Desk", assigning: "a")
        let sync = SynchronizationSequence([true, true, false, false])

        let ok = DataStore.eraseAll(
            context: ModelContext(harness.container),
            defaults: harness.defaults,
            synchronizeOperation: { _ in sync.next() }
        )

        XCTAssertEqual(ok, .cleanupPending)
        XCTAssertEqual(try harness.rawDeviceCount(), 0)
        XCTAssertEqual(harness.selectedTokens, ["raw"])
        XCTAssertNotNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))

        let blockedStore = KeyboardIdentityStore(
            container: harness.container,
            defaults: harness.defaults,
            synchronizeOperation: { _ in false }
        )
        XCTAssertThrowsError(try blockedStore.createIdentity(name: "Blocked", assigning: nil)) {
            XCTAssertEqual($0 as? KeyboardIdentityStoreError, .saveFailed)
        }

        let recoveredStore = KeyboardIdentityStore(container: harness.container, defaults: harness.defaults)
        XCTAssertEqual(recoveredStore.selectedSoundTokens(), ["raw"])
        XCTAssertNil(harness.defaults.data(forKey: KeyboardIdentityStore.pendingSoundMutationKey))
    }

    func testOrphanFallsBackThenNextSuccessfulWriteRestoresSoundAndCleansMembership() throws {
        let harness = try IdentityHarness(deviceKeys: ["a"])
        defer { harness.cleanup() }
        try harness.seedMembership(deviceKey: "a", identityID: "missing", soundSelected: true)

        let before = try harness.store.snapshot()
        XCTAssertNil(before.identityIDByDeviceKey["a"])
        XCTAssertEqual(KeyboardIdentityResolver(snapshot: before).canonicalID(for: "a"), "a")
        XCTAssertEqual(harness.selectedTokens, ["a"])
        XCTAssertEqual(try harness.memberCount(deviceKey: "a"), 1)

        _ = try harness.store.createIdentity(name: "Desk", assigning: nil)

        XCTAssertTrue(harness.selectedTokens.contains("a"))
        XCTAssertEqual(try harness.memberCount(deviceKey: "a"), 0)
        XCTAssertEqual(try harness.rawDeviceCount(), 1)
    }

    func testEraseSoundTokensRemovesOnlyIdentityTokens() throws {
        let harness = try IdentityHarness(selectedRawKeys: ["raw", "identity:old"])
        defer { harness.cleanup() }

        let remaining = KeyboardIdentityStore.removeIdentitySoundTokens(from: harness.defaults)

        XCTAssertEqual(remaining, ["raw"])
        XCTAssertEqual(harness.selectedTokens, ["raw"])
    }
}

private func makeHIDDevice(
    key: String,
    name: String,
    transport: String,
    connected: Bool
) -> HIDDeviceInfo {
    HIDDeviceInfo(
        id: key, vendorID: 1, productID: 1, displayName: name,
        transport: transport, serialNumber: nil, locationID: nil,
        connected: connected, kind: .keyboard
    )
}

@MainActor
private final class IdentityHarness {
    let suiteName = "KeyboardIdentityTests.\(UUID().uuidString)"
    let container: ModelContainer
    let defaults: UserDefaults
    let store: KeyboardIdentityStore

    init(deviceKeys: [String] = [], selectedRawKeys: Set<String> = []) throws {
        container = try TestDB.container()
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.set(Array(selectedRawKeys), forKey: KeyboardIdentityStore.scopedDevicesKey)
        let context = ModelContext(container)
        for key in deviceKeys {
            context.insert(KeyboardRecord(deviceKey: key, displayName: key.uppercased(),
                                          transport: "usb", vendorID: 1, productID: 1))
        }
        try context.save()
        store = KeyboardIdentityStore(container: container, defaults: defaults)
    }

    var selectedTokens: Set<String> {
        Set(defaults.stringArray(forKey: KeyboardIdentityStore.scopedDevicesKey) ?? [])
    }

    func cleanup() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func seedMembership(deviceKey: String, identityID: String, soundSelected: Bool) throws {
        let context = ModelContext(container)
        context.insert(KeyboardIdentityMember(
            deviceKey: deviceKey,
            identityID: identityID,
            soundScopeSelectedBeforeGrouping: soundSelected
        ))
        try context.save()
    }

    func seedBucket(deviceKey: String, total: Int) throws {
        let context = ModelContext(container)
        context.insert(KeystrokeBucket(
            deviceKey: deviceKey,
            timestamp: .now,
            total: total,
            backspaces: 0,
            modifiers: 0,
            letters: total,
            digits: 0,
            space: 0,
            other: 0
        ))
        try context.save()
    }

    func seedJournal(
        before: Set<String>,
        after: Set<String>,
        expected: KeyboardIdentityStore.SoundMutationExpectedState
    ) throws {
        let journal = KeyboardIdentityStore.SoundMutationJournal(
            beforeTokens: Array(before).sorted(),
            afterTokens: Array(after).sorted(),
            expectedState: expected
        )
        defaults.set(
            try JSONEncoder().encode(journal),
            forKey: KeyboardIdentityStore.pendingSoundMutationKey
        )
    }

    func deleteIdentityRowsDirectly(id: String) throws {
        let context = ModelContext(container)
        for member in try context.fetch(FetchDescriptor<KeyboardIdentityMember>()) where member.identityID == id {
            context.delete(member)
        }
        if let identity = try context.fetch(FetchDescriptor<KeyboardIdentity>()).first(where: { $0.identityID == id }) {
            context.delete(identity)
        }
        try context.save()
    }

    func setSoundSnapshotDirectly(id: String, selected: Bool, updatedAt: Date) throws {
        let context = ModelContext(container)
        for member in try context.fetch(FetchDescriptor<KeyboardIdentityMember>()) where member.identityID == id {
            member.soundScopeSelectedBeforeGrouping = selected
        }
        try XCTUnwrap(
            context.fetch(FetchDescriptor<KeyboardIdentity>()).first(where: { $0.identityID == id })
        ).updatedAt = updatedAt
        try context.save()
    }

    func memberCount(deviceKey: String) throws -> Int {
        try ModelContext(container).fetch(FetchDescriptor<KeyboardIdentityMember>())
            .filter { $0.deviceKey == deviceKey }.count
    }

    func memberSnapshot(deviceKey: String) throws -> Bool {
        try XCTUnwrap(
            ModelContext(container).fetch(FetchDescriptor<KeyboardIdentityMember>())
                .first { $0.deviceKey == deviceKey }
        ).soundScopeSelectedBeforeGrouping
    }

    func rawDeviceCount() throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<KeyboardRecord>())
    }

    func bucketTotal(deviceKey: String) throws -> Int {
        try ModelContext(container).fetch(FetchDescriptor<KeystrokeBucket>())
            .filter { $0.deviceKey == deviceKey }.reduce(0) { $0 + $1.total }
    }

    func identityName(id: String) throws -> String {
        try XCTUnwrap(
            ModelContext(container).fetch(FetchDescriptor<KeyboardIdentity>())
                .first { $0.identityID == id }
        ).displayName
    }

    func identityRowCount() throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<KeyboardIdentity>())
    }

    func membershipRowCount() throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<KeyboardIdentityMember>())
    }
}

private final class SynchronizationSequence {
    private var values: [Bool]

    init(_ values: [Bool]) {
        self.values = values
    }

    func next() -> Bool {
        values.isEmpty ? false : values.removeFirst()
    }
}

private actor AsyncTestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}
