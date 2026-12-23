import Foundation
import SwiftData
import os.log

enum KeyboardIdentityStoreError: Error, Equatable {
    case emptyName
    case nameTooLong
    case duplicateName
    case identityNotFound
    case deviceNotFound
    case saveFailed
}

@MainActor
final class KeyboardIdentityStore {
    static let scopedDevicesKey = "typingSoundScopedDevices"
    static let pendingSoundMutationKey = "keyboardIdentity.pendingSoundMutation.v1"

    enum SoundMutationExpectedState: Codable, Equatable {
        case identityExists(id: String)
        case identityDeleted(id: String)
        case membership(deviceKey: String, identityID: String?)
        case identitySound(id: String, updatedAt: Date)
        case soundTokens(tokens: [String])
        case identityTablesEmpty
    }

    struct SoundMutationJournal: Codable, Equatable {
        let beforeTokens: [String]
        let afterTokens: [String]
        let expectedState: SoundMutationExpectedState
    }

    private static let identityPrefix = "identity:"

    private let context: ModelContext
    private let defaults: UserDefaults
    private let isolatedPreferencesSuite: String?
    var usesIsolatedPreferences: Bool { isolatedPreferencesSuite != nil }
    private let saveOperation: (ModelContext) throws -> Void
    private let synchronizeOperation: (UserDefaults) -> Bool
    private var pendingJournalNeedsDurableClear = false
    private let log = Logger(subsystem: "com.ryekee.RuaKey", category: "KeyboardIdentityStore")

    init(
        container: ModelContainer,
        defaults: UserDefaults = .standard,
        isolatePreferences: Bool = false,
        saveOperation: @escaping (ModelContext) throws -> Void = { try $0.save() },
        synchronizeOperation: @escaping (UserDefaults) -> Bool = { $0.synchronize() }
    ) {
        context = ModelContext(container)
        context.autosaveEnabled = false
        if isolatePreferences {
            let suite = "com.ryekee.RuaKey.IsolatedIdentity.\(UUID().uuidString)"
            isolatedPreferencesSuite = suite
            self.defaults = UserDefaults(suiteName: suite)!
        } else {
            isolatedPreferencesSuite = nil
            self.defaults = defaults
        }
        self.saveOperation = saveOperation
        self.synchronizeOperation = synchronizeOperation
        do {
            if try !recoverPendingSoundMutationIfNeeded() {
                log.error("Pending Sound mutation recovery is not durably cleared")
            }
        } catch {
            log.error("Pending Sound mutation recovery deferred: \(error.localizedDescription, privacy: .private)")
        }
    }

    deinit {
        if let suite = isolatedPreferencesSuite {
            defaults.removePersistentDomain(forName: suite)
        }
    }

    func snapshot() throws -> KeyboardIdentitySnapshot {
        guard try recoverPendingSoundMutationIfNeeded() else {
            throw KeyboardIdentityStoreError.saveFailed
        }
        try reconcileSoundTokens()

        let identities = try context.fetch(FetchDescriptor<KeyboardIdentity>())
        let members = try context.fetch(FetchDescriptor<KeyboardIdentityMember>())
        let devices = try context.fetch(FetchDescriptor<KeyboardRecord>())
        let identitiesByID = Dictionary(uniqueKeysWithValues: identities.map {
            ($0.identityID, KeyboardIdentityValue(
                id: $0.identityID,
                displayName: $0.displayName,
                createdAt: $0.createdAt,
                updatedAt: $0.updatedAt
            ))
        })

        var identityIDByDeviceKey: [String: String] = [:]
        var memberKeysByIdentityID: [String: Set<String>] = [:]
        for member in members {
            guard identitiesByID[member.identityID] != nil else {
                log.error(
                    "Ignoring orphan Identity membership for device \(member.deviceKey, privacy: .private), identity \(member.identityID, privacy: .private)"
                )
                continue
            }
            identityIDByDeviceKey[member.deviceKey] = member.identityID
            memberKeysByIdentityID[member.identityID, default: []].insert(member.deviceKey)
        }

        let devicesByKey = Dictionary(uniqueKeysWithValues: devices.map {
            ($0.deviceKey, KeyboardDeviceMetadata(
                deviceKey: $0.deviceKey,
                displayName: $0.displayName,
                transport: $0.transport,
                vendorID: $0.vendorID,
                productID: $0.productID,
                serialNumber: $0.serialNumber,
                locationID: $0.locationID,
                firstSeenAt: $0.firstSeenAt,
                lastSeenAt: $0.lastSeenAt
            ))
        })

        return KeyboardIdentitySnapshot(
            identitiesByID: identitiesByID,
            identityIDByDeviceKey: identityIDByDeviceKey,
            memberKeysByIdentityID: memberKeysByIdentityID,
            devicesByKey: devicesByKey
        )
    }

    @discardableResult
    func createIdentity(name: String, assigning deviceKey: String?) throws -> String {
        try createIdentity(name: name, deviceKeys: deviceKey.map { [$0] } ?? [])
    }

    @discardableResult
    func createIdentity(name: String, deviceKeys: Set<String>) throws -> String {
        do {
            try prepareForWrite()
            let normalizedName = try validatedName(name, excludingIdentityID: nil)
            for deviceKey in deviceKeys where try fetchDevice(deviceKey) == nil {
                throw KeyboardIdentityStoreError.deviceNotFound
            }

            let beforeTokens = materializedTokens()
            var afterTokens = beforeTokens
            let now = Date.now
            let identity = KeyboardIdentity(displayName: normalizedName, createdAt: now, updatedAt: now)
            context.insert(identity)

            var groupSelected = false
            for deviceKey in deviceKeys {
                if let member = try fetchMember(deviceKey) {
                    let restoredState = member.soundScopeSelectedBeforeGrouping
                    member.identityID = identity.identityID
                    member.assignedAt = now
                    member.soundScopeSelectedBeforeGrouping = restoredState
                    setRawToken(deviceKey, selected: restoredState, in: &afterTokens)
                } else {
                    let wasSelected = beforeTokens.contains(deviceKey)
                    context.insert(KeyboardIdentityMember(
                        deviceKey: deviceKey,
                        identityID: identity.identityID,
                        assignedAt: now,
                        soundScopeSelectedBeforeGrouping: wasSelected
                    ))
                    setRawToken(deviceKey, selected: wasSelected, in: &afterTokens)
                }
                groupSelected = groupSelected || afterTokens.contains(deviceKey)
                afterTokens.remove(deviceKey)
            }
            setIdentityToken(identity.identityID, selected: groupSelected, in: &afterTokens)

            try cleanOrphanMemberships(tokens: &afterTokens)
            try saveChanges(
                beforeTokens: beforeTokens,
                afterTokens: afterTokens,
                expectedState: .identityExists(id: identity.identityID)
            )
            return identity.identityID
        } catch let error as KeyboardIdentityStoreError {
            context.rollback()
            throw error
        } catch {
            context.rollback()
            throw KeyboardIdentityStoreError.saveFailed
        }
    }

    func renameIdentity(id: String, name: String) throws {
        do {
            try prepareForWrite()
            guard let identity = try fetchIdentity(id) else { throw KeyboardIdentityStoreError.identityNotFound }
            let normalizedName = try validatedName(name, excludingIdentityID: id)
            let beforeTokens = materializedTokens()
            var afterTokens = beforeTokens
            let marker = nextUpdateMarker(after: identity.updatedAt)
            identity.displayName = normalizedName
            identity.updatedAt = marker
            try cleanOrphanMemberships(tokens: &afterTokens)
            try saveChanges(
                beforeTokens: beforeTokens,
                afterTokens: afterTokens,
                expectedState: .identitySound(id: id, updatedAt: marker)
            )
        } catch let error as KeyboardIdentityStoreError {
            throw error
        } catch {
            context.rollback()
            throw KeyboardIdentityStoreError.saveFailed
        }
    }

    func assign(deviceKey: String, to identityID: String) throws {
        do {
            try prepareForWrite()
            guard let target = try fetchIdentity(identityID) else { throw KeyboardIdentityStoreError.identityNotFound }
            guard try fetchDevice(deviceKey) != nil else { throw KeyboardIdentityStoreError.deviceNotFound }
            if try fetchMember(deviceKey)?.identityID == identityID { return }

            let beforeTokens = materializedTokens()
            var afterTokens = beforeTokens
            let now = Date.now
            if let member = try fetchMember(deviceKey) {
                let restoredState = member.soundScopeSelectedBeforeGrouping
                setRawToken(deviceKey, selected: restoredState, in: &afterTokens)
                member.identityID = identityID
                member.assignedAt = now
                member.soundScopeSelectedBeforeGrouping = restoredState
            } else {
                let wasSelected = beforeTokens.contains(deviceKey)
                context.insert(KeyboardIdentityMember(
                    deviceKey: deviceKey,
                    identityID: identityID,
                    assignedAt: now,
                    soundScopeSelectedBeforeGrouping: wasSelected
                ))
            }
            afterTokens.remove(deviceKey)
            target.updatedAt = now
            try cleanOrphanMemberships(tokens: &afterTokens)
            try saveChanges(
                beforeTokens: beforeTokens,
                afterTokens: afterTokens,
                expectedState: .membership(deviceKey: deviceKey, identityID: identityID)
            )
        } catch let error as KeyboardIdentityStoreError {
            throw error
        } catch {
            context.rollback()
            throw KeyboardIdentityStoreError.saveFailed
        }
    }

    func unassign(deviceKey: String) throws {
        do {
            try prepareForWrite()
            guard try fetchDevice(deviceKey) != nil else { throw KeyboardIdentityStoreError.deviceNotFound }
            guard let member = try fetchMember(deviceKey) else { return }

            let beforeTokens = materializedTokens()
            var afterTokens = beforeTokens
            setRawToken(
                deviceKey,
                selected: member.soundScopeSelectedBeforeGrouping,
                in: &afterTokens
            )
            context.delete(member)
            try cleanOrphanMemberships(tokens: &afterTokens)
            try saveChanges(
                beforeTokens: beforeTokens,
                afterTokens: afterTokens,
                expectedState: .membership(deviceKey: deviceKey, identityID: nil)
            )
        } catch let error as KeyboardIdentityStoreError {
            throw error
        } catch {
            context.rollback()
            throw KeyboardIdentityStoreError.saveFailed
        }
    }

    func deleteIdentity(id: String) throws {
        do {
            try prepareForWrite()
            guard let identity = try fetchIdentity(id) else { throw KeyboardIdentityStoreError.identityNotFound }
            let beforeTokens = materializedTokens()
            var afterTokens = beforeTokens
            let members = try fetchMembers().filter { $0.identityID == id }
            for member in members {
                setRawToken(
                    member.deviceKey,
                    selected: member.soundScopeSelectedBeforeGrouping,
                    in: &afterTokens
                )
                context.delete(member)
            }
            afterTokens.remove(identityToken(id))
            context.delete(identity)
            try cleanOrphanMemberships(tokens: &afterTokens)
            try saveChanges(
                beforeTokens: beforeTokens,
                afterTokens: afterTokens,
                expectedState: .identityDeleted(id: id)
            )
        } catch let error as KeyboardIdentityStoreError {
            throw error
        } catch {
            context.rollback()
            throw KeyboardIdentityStoreError.saveFailed
        }
    }

    func selectedSoundTokens() -> Set<String> {
        do {
            guard try recoverPendingSoundMutationIfNeeded() else {
                throw KeyboardIdentityStoreError.saveFailed
            }
            try reconcileSoundTokens()
        } catch {
            log.error("Sound token reconciliation failed: \(error.localizedDescription, privacy: .private)")
        }
        return materializedTokens()
    }

    @discardableResult
    func setIdentitySoundSelected(id: String, selected: Bool) throws -> Set<String> {
        do {
            try prepareForWrite()
            guard let identity = try fetchIdentity(id) else { throw KeyboardIdentityStoreError.identityNotFound }
            let beforeTokens = materializedTokens()
            var afterTokens = beforeTokens
            setIdentityToken(id, selected: selected, in: &afterTokens)
            for member in try fetchMembers() where member.identityID == id {
                member.soundScopeSelectedBeforeGrouping = selected
            }
            let marker = nextUpdateMarker(after: identity.updatedAt)
            identity.updatedAt = marker
            try cleanOrphanMemberships(tokens: &afterTokens)
            try saveChanges(
                beforeTokens: beforeTokens,
                afterTokens: afterTokens,
                expectedState: .identitySound(id: id, updatedAt: marker)
            )
            return selectedSoundTokens()
        } catch let error as KeyboardIdentityStoreError {
            throw error
        } catch {
            context.rollback()
            throw KeyboardIdentityStoreError.saveFailed
        }
    }

    /// raw / orphan Sound token 没有 SwiftData 行可充当提交标记，因此用完整 after token 集合
    /// 判断中断前是否已落盘。所有写入仍先恢复既有 journal，避免与 Identity mutation 交错。
    @discardableResult
    func setSoundTokenSelected(_ token: String, selected: Bool) throws -> Set<String> {
        do {
            try prepareForWrite()
            if token.hasPrefix(Self.identityPrefix) {
                let identityID = String(token.dropFirst(Self.identityPrefix.count))
                if try fetchIdentity(identityID) != nil {
                    return try setIdentitySoundSelected(id: identityID, selected: selected)
                }
            }

            let beforeTokens = materializedTokens()
            var afterTokens = beforeTokens
            setRawToken(token, selected: selected, in: &afterTokens)
            guard beforeTokens != afterTokens else { return beforeTokens }

            let sortedAfterTokens = Array(afterTokens).sorted()
            let journal = SoundMutationJournal(
                beforeTokens: Array(beforeTokens).sorted(),
                afterTokens: sortedAfterTokens,
                expectedState: .soundTokens(tokens: sortedAfterTokens)
            )
            let journalData = try JSONEncoder().encode(journal)
            defaults.set(journalData, forKey: Self.pendingSoundMutationKey)
            guard synchronizeOperation(defaults) else {
                throw KeyboardIdentityStoreError.saveFailed
            }

            persistTokens(afterTokens)
            guard synchronizeOperation(defaults) else {
                throw KeyboardIdentityStoreError.saveFailed
            }

            defaults.removeObject(forKey: Self.pendingSoundMutationKey)
            guard synchronizeOperation(defaults) else {
                defaults.set(journalData, forKey: Self.pendingSoundMutationKey)
                _ = synchronizeOperation(defaults)
                throw KeyboardIdentityStoreError.saveFailed
            }
            pendingJournalNeedsDurableClear = false
            return afterTokens
        } catch let error as KeyboardIdentityStoreError {
            throw error
        } catch {
            throw KeyboardIdentityStoreError.saveFailed
        }
    }

    @discardableResult
    static func removeIdentitySoundTokens(from defaults: UserDefaults) -> Set<String> {
        var tokens = Set(defaults.stringArray(forKey: scopedDevicesKey) ?? [])
        tokens = Set(tokens.filter { !$0.hasPrefix(identityPrefix) })
        defaults.set(Array(tokens).sorted(), forKey: scopedDevicesKey)
        return tokens
    }

    static func performJournaledErase(
        context: ModelContext,
        defaults: UserDefaults,
        saveOperation: (ModelContext) throws -> Void,
        synchronizeOperation: @escaping (UserDefaults) -> Bool,
        mutation: () -> Bool
    ) -> DataStore.EraseResult {
        let coordinator = KeyboardIdentityStore(
            container: context.container,
            defaults: defaults,
            synchronizeOperation: synchronizeOperation
        )
        do {
            try coordinator.prepareForWrite()
        } catch {
            return .unchanged
        }

        let beforeTokens = Set(defaults.stringArray(forKey: scopedDevicesKey) ?? [])
        let afterTokens = Set(beforeTokens.filter { !$0.hasPrefix(identityPrefix) })
        context.autosaveEnabled = false
        guard mutation() else {
            context.rollback()
            return .unchanged
        }

        let journal = SoundMutationJournal(
            beforeTokens: Array(beforeTokens).sorted(),
            afterTokens: Array(afterTokens).sorted(),
            expectedState: .identityTablesEmpty
        )
        do {
            let journalData = try JSONEncoder().encode(journal)
            defaults.set(journalData, forKey: pendingSoundMutationKey)
            guard synchronizeOperation(defaults) else {
                context.rollback()
                return .unchanged
            }
            try saveOperation(context)
            defaults.set(Array(afterTokens).sorted(), forKey: scopedDevicesKey)
            guard synchronizeOperation(defaults) else { return .cleanupPending }
            defaults.removeObject(forKey: pendingSoundMutationKey)
            guard synchronizeOperation(defaults) else {
                defaults.set(journalData, forKey: pendingSoundMutationKey)
                _ = synchronizeOperation(defaults)
                return .cleanupPending
            }
            return .erased
        } catch {
            context.rollback()
            defaults.set(Array(beforeTokens).sorted(), forKey: scopedDevicesKey)
            _ = synchronizeOperation(defaults)
            return .unchanged
        }
    }

    private func validatedName(_ name: String, excludingIdentityID: String?) throws -> String {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { throw KeyboardIdentityStoreError.emptyName }
        guard normalized.count <= 80 else { throw KeyboardIdentityStoreError.nameTooLong }
        let identities = try context.fetch(FetchDescriptor<KeyboardIdentity>())
        guard !identities.contains(where: {
            $0.identityID != excludingIdentityID
                && $0.displayName.localizedCaseInsensitiveCompare(normalized) == .orderedSame
        }) else {
            throw KeyboardIdentityStoreError.duplicateName
        }
        return normalized
    }

    private func fetchIdentity(_ id: String) throws -> KeyboardIdentity? {
        try context.fetch(FetchDescriptor<KeyboardIdentity>()).first { $0.identityID == id }
    }

    private func fetchDevice(_ deviceKey: String) throws -> KeyboardRecord? {
        try context.fetch(FetchDescriptor<KeyboardRecord>()).first { $0.deviceKey == deviceKey }
    }

    private func fetchMember(_ deviceKey: String) throws -> KeyboardIdentityMember? {
        try fetchMembers().first { $0.deviceKey == deviceKey }
    }

    private func fetchMembers() throws -> [KeyboardIdentityMember] {
        try context.fetch(FetchDescriptor<KeyboardIdentityMember>())
    }

    private func materializedTokens() -> Set<String> {
        Set(defaults.stringArray(forKey: Self.scopedDevicesKey) ?? [])
    }

    private func persistTokens(_ tokens: Set<String>) {
        defaults.set(Array(tokens).sorted(), forKey: Self.scopedDevicesKey)
    }

    private func identityToken(_ id: String) -> String {
        Self.identityPrefix + id
    }

    private func nextUpdateMarker(after previous: Date) -> Date {
        let now = Date.now
        return now > previous ? now : previous.addingTimeInterval(0.000_001)
    }

    private func setRawToken(_ deviceKey: String, selected: Bool, in tokens: inout Set<String>) {
        if selected { tokens.insert(deviceKey) } else { tokens.remove(deviceKey) }
    }

    private func setIdentityToken(_ id: String, selected: Bool, in tokens: inout Set<String>) {
        let token = identityToken(id)
        if selected { tokens.insert(token) } else { tokens.remove(token) }
    }

    private func cleanOrphanMemberships(tokens: inout Set<String>) throws {
        let validIdentityIDs = Set(
            try context.fetch(FetchDescriptor<KeyboardIdentity>()).map(\.identityID)
        )
        for member in try fetchMembers() where !validIdentityIDs.contains(member.identityID) {
            log.error(
                "Cleaning orphan Identity membership for device \(member.deviceKey, privacy: .private), identity \(member.identityID, privacy: .private)"
            )
            setRawToken(
                member.deviceKey,
                selected: member.soundScopeSelectedBeforeGrouping,
                in: &tokens
            )
            context.delete(member)
        }
    }

    private func reconcileSoundTokens() throws {
        let identities = try context.fetch(FetchDescriptor<KeyboardIdentity>())
        let validIdentityIDs = Set(identities.map(\.identityID))
        let allMembers = try fetchMembers()
        let members = allMembers.filter { validIdentityIDs.contains($0.identityID) }
        var tokens = materializedTokens()

        tokens = Set(tokens.filter { token in
            guard token.hasPrefix(Self.identityPrefix) else { return true }
            return validIdentityIDs.contains(String(token.dropFirst(Self.identityPrefix.count)))
        })

        // Identity 行缺失时，membership 不再参与逻辑聚合，但它保存的 grouping 前 Sound 状态
        // 仍是唯一可逆事实源。先恢复 raw token；membership 本身留给下一次成功 mutation 清理。
        for member in allMembers where !validIdentityIDs.contains(member.identityID) {
            setRawToken(
                member.deviceKey,
                selected: member.soundScopeSelectedBeforeGrouping,
                in: &tokens
            )
        }

        let grouped = Dictionary(grouping: members, by: \.identityID)
        for identity in identities {
            guard let identityMembers = grouped[identity.identityID], !identityMembers.isEmpty else { continue }
            let token = identityToken(identity.identityID)
            let selected = tokens.contains(token)
                || identityMembers.contains(where: { tokens.contains($0.deviceKey) })
            for member in identityMembers { tokens.remove(member.deviceKey) }
            setIdentityToken(identity.identityID, selected: selected, in: &tokens)
        }
        persistTokens(tokens)
    }

    private func saveChanges(
        beforeTokens: Set<String>,
        afterTokens: Set<String>,
        expectedState: SoundMutationExpectedState
    ) throws {
        let needsJournal = beforeTokens != afterTokens
        if needsJournal {
            let journal = SoundMutationJournal(
                beforeTokens: Array(beforeTokens).sorted(),
                afterTokens: Array(afterTokens).sorted(),
                expectedState: expectedState
            )
            do {
                defaults.set(try JSONEncoder().encode(journal), forKey: Self.pendingSoundMutationKey)
                guard synchronizeOperation(defaults) else {
                    pendingJournalNeedsDurableClear = true
                    context.rollback()
                    throw KeyboardIdentityStoreError.saveFailed
                }
            } catch {
                context.rollback()
                throw KeyboardIdentityStoreError.saveFailed
            }
        }

        do {
            try saveOperation(context)
            persistTokens(afterTokens)
            if needsJournal, synchronizeOperation(defaults) {
                defaults.removeObject(forKey: Self.pendingSoundMutationKey)
                pendingJournalNeedsDurableClear = !synchronizeOperation(defaults)
            } else if needsJournal {
                pendingJournalNeedsDurableClear = true
            }
        } catch {
            context.rollback()
            persistTokens(beforeTokens)
            if needsJournal { pendingJournalNeedsDurableClear = true }
            log.error("Identity save failed: \(error.localizedDescription, privacy: .private)")
            throw KeyboardIdentityStoreError.saveFailed
        }
    }

    private func prepareForWrite() throws {
        guard try recoverPendingSoundMutationIfNeeded() else {
            throw KeyboardIdentityStoreError.saveFailed
        }
    }

    private func recoverPendingSoundMutationIfNeeded() throws -> Bool {
        guard let data = defaults.data(forKey: Self.pendingSoundMutationKey) else {
            if pendingJournalNeedsDurableClear {
                guard synchronizeOperation(defaults) else { return false }
                pendingJournalNeedsDurableClear = false
            }
            return true
        }
        let journal: SoundMutationJournal
        do {
            journal = try JSONDecoder().decode(SoundMutationJournal.self, from: data)
        } catch {
            log.error("Discarding malformed pending Sound mutation journal")
            defaults.removeObject(forKey: Self.pendingSoundMutationKey)
            let cleared = synchronizeOperation(defaults)
            pendingJournalNeedsDurableClear = !cleared
            return cleared
        }

        let committed = try isExpectedStateCommitted(journal.expectedState)
        persistTokens(Set(committed ? journal.afterTokens : journal.beforeTokens))
        guard synchronizeOperation(defaults) else {
            pendingJournalNeedsDurableClear = true
            return false
        }
        defaults.removeObject(forKey: Self.pendingSoundMutationKey)
        let cleared = synchronizeOperation(defaults)
        pendingJournalNeedsDurableClear = !cleared
        return cleared
    }

    private func isExpectedStateCommitted(_ expected: SoundMutationExpectedState) throws -> Bool {
        switch expected {
        case let .identityExists(id):
            return try fetchIdentity(id) != nil
        case let .identityDeleted(id):
            return try fetchIdentity(id) == nil
        case let .membership(deviceKey, identityID):
            return try fetchMember(deviceKey)?.identityID == identityID
        case let .identitySound(id, updatedAt):
            return try fetchIdentity(id)?.updatedAt == updatedAt
        case let .soundTokens(tokens):
            return materializedTokens() == Set(tokens)
        case .identityTablesEmpty:
            return try context.fetchCount(FetchDescriptor<KeyboardIdentity>()) == 0
                && context.fetchCount(FetchDescriptor<KeyboardIdentityMember>()) == 0
        }
    }
}
