import SwiftData

enum RuaKeyBaseModels {
    static let all: [any PersistentModel.Type] = [
        KeyboardRecord.self,
        KeystrokeBucket.self,
        DailySummary.self,
        DeviceDailySummary.self,
        MouseDailySummary.self,
        AppDailySummary.self,
        DailyModeSummary.self,
        ModifierComboRecord.self,
        KeyPressCount.self,
        ActivityBucket.self,
        MouseBucket.self,
        MouseClickCell.self,
        AppKeystrokeBucket.self,
        AppForegroundBucket.self,
        BootEvent.self,
    ]
}

enum RuaKeySchemaV1: VersionedSchema {
    static var versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { RuaKeyLegacyModels.base }
}

enum RuaKeySchemaV2: VersionedSchema {
    static var versionIdentifier = Schema.Version(2, 0, 0)
    static var models: [any PersistentModel.Type] {
        RuaKeyLegacyModels.base + [RuaKeyLegacyModels.KeyboardIdentity.self, RuaKeyLegacyModels.KeyboardIdentityMember.self]
    }
}

enum RuaKeySchemaV3: VersionedSchema {
    static var versionIdentifier = Schema.Version(3, 0, 0)
    static var models: [any PersistentModel.Type] {
        RuaKeyBaseModels.all + [KeyboardIdentity.self, KeyboardIdentityMember.self,
            StatisticalDayRecord.self, DayCoverageRecord.self, TimeContextRecord.self,
            TimeMigrationState.self, TimeEpochState.self, TimeTransitionRecord.self,
            ProcessedBatchReceipt.self]
    }
}

extension RuaKeyLegacyModels {
    static let base: [any PersistentModel.Type] = [
        KeyboardRecord.self, KeystrokeBucket.self, DailySummary.self, DeviceDailySummary.self,
        MouseDailySummary.self, AppDailySummary.self, DailyModeSummary.self, ModifierComboRecord.self,
        KeyPressCount.self, ActivityBucket.self, MouseBucket.self, MouseClickCell.self,
        AppKeystrokeBucket.self, AppForegroundBucket.self, BootEvent.self
    ]
}

enum RuaKeyMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [RuaKeySchemaV1.self, RuaKeySchemaV2.self, RuaKeySchemaV3.self] }
    static var stages: [MigrationStage] { [v1ToV2, v2ToV3] }
    static let v2ToV3 = MigrationStage.lightweight(fromVersion: RuaKeySchemaV2.self, toVersion: RuaKeySchemaV3.self)
    static let v1ToV2 = MigrationStage.lightweight(fromVersion: RuaKeySchemaV1.self, toVersion: RuaKeySchemaV2.self)
}
