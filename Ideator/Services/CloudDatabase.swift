import Foundation
import CloudKit
import CryptoKit

struct CloudDelta {
    let records: [String: Data]
    let token: Data
}

protocol CloudDatabase {
    func account() async throws -> String
    func changes(since token: Data?) async throws -> CloudDelta
    func save(_ records: [String: Data], expecting: [String: Data], account: String) async throws
}

actor PrivateCloudDatabase: CloudDatabase {
    private lazy var container = CKContainer(identifier: "iCloud.net.shadowpuppet.ideator")
    private let zone = CKRecordZone(zoneName: "IdeaLoomV1")

    func account() async throws -> String {
        guard try await container.accountStatus() == .available else { throw CloudFailure.signedOut }
        let identifier = try await container.userRecordID().recordName
        return Data(SHA256.hash(data: Data(identifier.utf8))).base64EncodedString()
    }

    func changes(since token: Data?) async throws -> CloudDelta {
        let database = container.privateCloudDatabase
        if token == nil {
            do { _ = try await database.recordZone(for: zone.zoneID) }
            catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem {
                _ = try await database.save(zone)
            }
        }
        var cursor: CKServerChangeToken?
        if let token {
            cursor = try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: token)
        }
        var records: [String: Data] = [:]
        while true {
            try Task.checkCancellation()
            do {
                let page = try await database.recordZoneChanges(inZoneWith: zone.zoneID, since: cursor)
                guard page.deletions.isEmpty else { throw CloudFailure.invalidRecord }
                for (id, result) in page.modificationResultsByID {
                    let record = try result.get().record
                    guard record.recordType == "IdeaItem", let bytes = record["payload"] as? Data
                    else { throw CloudFailure.invalidRecord }
                    records[id.recordName] = bytes
                }
                cursor = page.changeToken
                if !page.moreComing {
                    let next = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
                    return CloudDelta(records: records, token: next)
                }
            } catch let error as CKError where error.code == .changeTokenExpired && cursor != nil {
                cursor = nil
                records.removeAll()
            }
        }
    }

    func save(_ records: [String: Data], expecting: [String: Data], account owner: String) async throws {
        let database = container.privateCloudDatabase
        let ids = records.keys.map { CKRecord.ID(recordName: $0, zoneID: zone.zoneID) }
        let existing = ids.filter { expecting[$0.recordName] != nil }
        let current = existing.isEmpty ? [:] : try await database.records(for: existing)
        var updates: [CKRecord] = []
        for id in ids {
            let record: CKRecord
            let key = id.recordName
            if let digest = expecting[key] {
                guard let prior = try current[id]?.get(), let bytes = prior["payload"] as? Data,
                      try CloudItem.digest(bytes, key: key) == digest else { throw CloudFailure.stale }
                record = prior
            } else {
                record = CKRecord(recordType: "IdeaItem", recordID: id)
            }
            record["payload"] = records[key]
            updates.append(record)
        }
        guard try await account() == owner else { throw CloudFailure.accountChanged }
        try Task.checkCancellation()
        let result = try await database.modifyRecords(saving: updates, deleting: [],
                                                       savePolicy: .ifServerRecordUnchanged, atomically: true)
        for id in ids {
            guard let saved = result.saveResults[id] else { throw CloudFailure.unavailable }
            _ = try saved.get()
        }
    }
}
