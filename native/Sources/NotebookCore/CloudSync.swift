import Foundation
import CloudKit
import CryptoKit
#if os(macOS)
import Security
#endif

/// The same engine runs inside iOS and the bundled macOS helper. CloudKit only
/// receives authenticated ciphertext. Immutable revisions make retries idempotent.
public actor CloudSync: CKSyncEngineDelegate {
    public static let defaultContainer = "iCloud.com.ram.notebook"
    private let store: RecordStore
    public let containerID: String
    private var engine: CKSyncEngine?
    private var database: CKDatabase?
    private var notebook: String?
    private var key: Data?
    private var halted = false
    private var active = false
    private var assetURLs: [String:URL] = [:]
    private var invite: PairingInvitation?
    private var invitationPrivateKey: Curve25519.KeyAgreement.PrivateKey?
    private var pendingRequest: PairingRequest?
    /// A notebook made up for an invitation from a device not yet linked. It's
    /// saved only when a device is approved, so showing a code and cancelling
    /// leaves this device free to join another device's notebook instead.
    private var newNotebook: (id: String, key: Data)?
    private var joinInvitation: PairingInvitation?
    private var joinPrivateKey: Curve25519.KeyAgreement.PrivateKey?
    public init(store: RecordStore, container: String = defaultContainer) { self.store = store; self.containerID = container }

    public static func provisioned(container: String) -> Bool {
        #if os(macOS)
        var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue:kSecCSSigningInformation), &info) == errSecSuccess,
              let entitlements = (info as? [String:Any])?[kSecCodeInfoEntitlementsDict as String] as? [String:Any],
              let containers = entitlements["com.apple.developer.icloud-container-identifiers"] as? [String] else { return false }
        return containers.contains(container)
        #elseif targetEnvironment(simulator)
        // This build deliberately validates live CloudKit only on provisioned
        // hardware; simulator builds remain useful for independent offline use.
        return false
        #else
        return Bundle.main.object(forInfoDictionaryKey:"NotebookCloudEnabled") as? String == "YES"
        #endif
    }
    private var retryGate: CloudRetryGate { CloudRetryGate(store:store,container:containerID) }
    private func cloudRequest<T>(_ operation: () async throws -> T) async throws -> T {
        try retryGate.check()
        do { return try await operation() }
        catch {
            if try retryGate.record(error), let message = try retryGate.message() {
                throw CloudCooldownError(message:message)
            }
            throw error
        }
    }
    private func cloud() throws -> CKDatabase {
        guard Self.provisioned(container:containerID) else { throw NotebookError.message("iCloud sync needs a signed build with the Notebook CloudKit container. Your notes are saved on this device.") }
        if let database { return database }
        let db = CKContainer(identifier:containerID).privateCloudDatabase
        database = db; return db
    }
    private func account() async throws -> String {
        _ = try cloud()
        let container = CKContainer(identifier:containerID)
        guard try await cloudRequest({ try await container.accountStatus() }) == .available else { throw NotebookError.message("Sign in to iCloud in Settings to connect Notebook.") }
        return try await cloudRequest { try await container.userRecordID().recordName }
    }
    private func checkAccount() async throws {
        let current = try await account()
        if let bound = try store.metadata("cloud-account"), bound != current {
            halted = true; engine = nil
            throw NotebookError.message("The iCloud account changed. Sync is paused to keep this notebook separate. Sign back into the original account.")
        }
    }
    public func status() throws -> [String:Any] {
        let configured = Self.provisioned(container:containerID)
        let notebook = try store.metadata("notebook")
        let linked = notebook != nil
        let pending = try store.pendingCount()
        let keyMissing = try notebook.map { try NotebookKeychain.read("notebook:" + $0) == nil } ?? false
        return ["available":configured,"linked":linked,"pending":pending,"syncing":active,"keyMissing":keyMissing,
                "retryAfterSeconds":try retryGate.remaining(),
                "message":try retryGate.message() ?? store.metadata("sync-error") ?? (!configured ? "iCloud setup required" : !linked ? "Saved on this device" : pending > 0 ? "Changes waiting to sync" : "Up to date"),
                "lastSynced":try store.metadata("last-sync") ?? ""]
    }
    public func start() async throws {
        try retryGate.check()
        guard !halted else { throw NotebookError.message(try store.metadata("sync-error") ?? "Sync is paused. Restart Notebook to retry.") }
        guard let notebook = try store.metadata("notebook") else { return }
        try await checkAccount()
        guard let key = try NotebookKeychain.read("notebook:" + notebook), key.count == 32 else { throw NotebookError.message("This device can't find its notebook key, here or in iCloud Keychain. Pair with another device, or start a new iCloud notebook in iCloud settings.") }
        self.notebook = notebook; self.key = key
        if engine == nil {
            let state = try store.metadata("cloud-state").map { try JSONDecoder().decode(CKSyncEngine.State.Serialization.self,from:Data($0.utf8)) }
            var config = CKSyncEngine.Configuration(database:try cloud(),stateSerialization:state,delegate:self)
            config.automaticallySync = true
            engine = CKSyncEngine(config)
            if state == nil { engine!.state.add(pendingDatabaseChanges:[.saveZone(CKRecordZone(zoneID:zoneID))]) }
        }
        queuePending()
    }
    /// What a device with no notebook yet should do, given the notebook zones in
    /// this Apple Account's iCloud and which of them it has keys for.
    public enum Setup: Equatable { case join(String), create, wait(String) }
    public static func setupChoice(zones: [String], keyed: Set<String>) -> Setup {
        let notebooks = zones.filter { $0.hasPrefix("Notebook-") }.map { String($0.dropFirst("Notebook-".count)) }.filter { UUID(uuidString:$0) != nil }
        let usable = notebooks.filter(keyed.contains)
        if usable.count == 1 { return .join(usable[0]) }
        if usable.count > 1 { return .wait("Your iCloud has more than one notebook. Pair with the device whose notebook you want to use.") }
        if notebooks.isEmpty { return .create }
        return .wait("Your notebook is in iCloud, but its key hasn't arrived through iCloud Keychain yet. Make sure iCloud Keychain is on, or pair with another device.")
    }
    private var lastSetupCheck: Date?
    private var lastSetupReason: String?
    /// A device with no notebook: join the one this Apple Account already keeps
    /// in iCloud once its key arrives through iCloud Keychain, or start one if
    /// there's none, so even a single device has an encrypted copy in iCloud.
    /// Returns why it's waiting, or nil once linked.
    public func setUp() async throws -> String? {
        guard try store.metadata("notebook") == nil else { return nil }
        // Waiting for a key is checked every couple of minutes, not on every sync.
        if let last = lastSetupCheck, let reason = lastSetupReason, Date().timeIntervalSince(last) < 120 { return reason }
        lastSetupCheck = Date(); lastSetupReason = nil
        let accountID = try await account()
        let zones = try await cloudRequest { try await cloud().allRecordZones() }.map(\.zoneID.zoneName)
        var keyed: Set<String> = []
        for zone in zones where zone.hasPrefix("Notebook-") {
            let id = String(zone.dropFirst("Notebook-".count))
            if try NotebookKeychain.read("notebook:" + id)?.count == 32 { keyed.insert(id) }
        }
        switch Self.setupChoice(zones:zones, keyed:keyed) {
        case .wait(let reason): lastSetupReason = reason; return reason
        case .join(let id): try link(id, key:try NotebookKeychain.read("notebook:" + id)!, account:accountID)
        case .create: try link(UUID().uuidString.lowercased(), key:SyncCrypto.randomKey(), account:accountID)
        }
        try await start()
        return nil
    }
    private func link(_ id: String, key: Data, account: String) throws {
        guard try store.metadata("notebook") == nil else { return }
        try NotebookKeychain.write(key, account:"notebook:" + id)
        try store.setMetadata("cloud-account", account)
        try store.setMetadata("notebook", id)
    }
    /// When the notebook's key can't be found (a device restored from a backup,
    /// iCloud Keychain off) and no device can pair: start a new iCloud notebook
    /// holding everything on this device. The old iCloud copy is left as it is.
    public func startNewNotebook() async throws {
        let accountID = try await account()
        if let current = try store.metadata("notebook"), try NotebookKeychain.read("notebook:" + current) != nil {
            throw NotebookError.message("This device can still read its iCloud notebook, so there's nothing to recover.")
        }
        let id = UUID().uuidString.lowercased()
        try NotebookKeychain.write(SyncCrypto.randomKey(), account:"notebook:" + id)
        try store.transaction {
            try store.setMetadata("cloud-account", accountID)
            try store.setMetadata("notebook", id)
            try store.setMetadata("cloud-state", nil)
            try store.setMetadata("sync-error", nil)
            try store.markAllPending()
        }
        engine = nil; halted = false; notebook = nil; key = nil; lastSetupCheck = nil; lastSetupReason = nil
        try await start()
    }
    private var zoneID: CKRecordZone.ID { CKRecordZone.ID(zoneName:"Notebook-" + (notebook ?? "unpaired")) }
    private func queuePending() {
        guard !halted, let engine else { return }
        do { engine.state.add(pendingRecordZoneChanges:try store.revisions(pending:true).map { .saveRecord(CKRecord.ID(recordName:$0.id,zoneID:zoneID)) }) }
        catch { fail(error) }
    }
    public func sync() async throws {
        if active { return }
        active = true; defer { active = false }
        do {
            try await start()
            guard let engine else { return }
            // Fetch first so existing remote revisions are integrated before uploading.
            try await cloudRequest { try await engine.fetchChanges() }
            guard !halted else { throw NotebookError.message("Sync stopped to protect local data.") }
            queuePending()
            try await cloudRequest { try await engine.sendChanges() }
            try retryGate.check()
            if !halted {
                try store.setMetadata("last-sync",ISO8601DateFormatter().string(from:Date()))
                try store.setMetadata("sync-error",nil)
            }
        } catch {
            // A cooldown is shown dynamically from its durable deadline, rather
            // than persisting a stale "30 minutes" message after it expires.
            if (try? retryGate.remaining()) == 0 { try? store.setMetadata("sync-error",error.localizedDescription) }
            throw error
        }
    }
    private func fail(_ error: Error) {
        if error is CloudCooldownError || (try? retryGate.record(error)) == true { return }
        halted = true
        try? store.setMetadata("sync-error",error.localizedDescription)
        // Do not checkpoint a fetch that we could not persist/decrypt. Restart retries
        // from the previous durable token; local data is never erased on cloud errors.
    }
    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard !halted else { return }
        do {
            switch event {
            case .stateUpdate(let update):
                try store.setMetadata("cloud-state",String(decoding:try JSONEncoder().encode(update.stateSerialization),as:UTF8.self))
            case .accountChange(let change):
                if case .signIn = change.changeType {
                    // CKSyncEngine emits initial sign-in for a fresh state. It is
                    // safe only when it matches this notebook's bound account.
                    try await checkAccount()
                    queuePending()
                } else {
                    halted = true; engine = nil
                    try store.setMetadata("sync-error","iCloud account changed. Restart Notebook after signing into the original account. Local notes are safe.")
                }
            case .fetchedRecordZoneChanges(let changes):
                guard let key, let notebook else { throw NotebookError.message("Sync key unavailable.") }
                var revisions: [Revision] = []
                for modification in changes.modifications where modification.record.recordID.zoneID == zoneID {
                    let record = modification.record
                    // Newer versions may add record types; skip them rather than pausing sync.
                    guard record.recordType == "NotebookChange" else { continue }
                    guard let asset = record["payload"] as? CKAsset, let url = asset.fileURL else { throw NotebookError.message("An iCloud record is incomplete. Sync paused.") }
                    let bytes = try SyncCrypto.open(Data(contentsOf:url),key:key,context:notebook + ":" + record.recordID.recordName)
                    let revision = try JSONDecoder().decode(Revision.self,from:bytes)
                    guard revision.id == record.recordID.recordName else { throw NotebookError.message("Invalid encrypted record identity.") }
                    revisions.append(revision)
                }
                try store.receive(revisions)
                if changes.deletions.contains(where: { $0.recordID.zoneID == zoneID }) { throw NotebookError.message("Cloud history was removed. Sync is paused; local data has been kept.") }
            case .fetchedDatabaseChanges(let changes):
                if changes.deletions.contains(where: { $0.zoneID == zoneID }) { throw NotebookError.message("The iCloud notebook was removed. Local data has been kept. Restore from an authorized device before resuming sync.") }
            case .didFetchRecordZoneChanges(let fetched):
                if let error = fetched.error { try retryGate.record(error) }
            case .sentDatabaseChanges(let sent):
                for failed in sent.failedZoneSaves { try retryGate.record(failed.error) }
            case .sentRecordZoneChanges(let sent):
                try store.markUploaded(sent.savedRecords.map { $0.recordID.recordName })
                for saved in sent.savedRecords { removeAsset(saved.recordID.recordName) }
                for failed in sent.failedRecordSaves {
                    if failed.error.code == .serverRecordChanged, let server = failed.error.serverRecord {
                        // A crash can happen after CloudKit saves but before the local ACK.
                        // Only acknowledge a retry when its authenticated contents match.
                        guard let key, let notebook, let asset = server["payload"] as? CKAsset, let url = asset.fileURL else { throw failed.error }
                        let remote = try JSONDecoder().decode(Revision.self,from:SyncCrypto.open(Data(contentsOf:url),key:key,context:notebook + ":" + server.recordID.recordName))
                        try store.receive([remote])
                        syncEngine.state.remove(pendingRecordZoneChanges:[.saveRecord(server.recordID)])
                        removeAsset(server.recordID.recordName)
                    } else if failed.error.code == .zoneNotFound {
                        throw NotebookError.message("The iCloud notebook is unavailable. Local changes remain queued.")
                    } else if try !retryGate.record(failed.error) { try store.setMetadata("sync-error",failed.error.localizedDescription) }
                }
            default: break
            }
        } catch { fail(error) }
    }
    private func removeAsset(_ id: String) { if let url = assetURLs.removeValue(forKey:id) { try? FileManager.default.removeItem(at:url) } }
    public func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard !halted, (try? retryGate.remaining()) == 0, let key, let notebook else { return nil }
        do {
            let pending = try store.revisions(pending:true)
            let byID = Dictionary(uniqueKeysWithValues:pending.map { ($0.id,$0) })
            let changes = Array(syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }.prefix(100))
            var records: [CKRecord.ID:CKRecord] = [:]
            for change in changes {
                guard case .saveRecord(let id) = change else { continue }
                guard let revision = byID[id.recordName] else { syncEngine.state.remove(pendingRecordZoneChanges:[change]); continue }
                let encrypted = try SyncCrypto.seal(JSONEncoder().encode(revision),key:key,context:notebook + ":" + id.recordName)
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("notebook-sync-" + revision.id + ".bin")
                try encrypted.write(to:url,options:.atomic)
                assetURLs[revision.id] = url
                let record = CKRecord(recordType:"NotebookChange",recordID:id)
                record["payload"] = CKAsset(fileURL:url)
                records[id] = record
            }
            let batchRecords = records
            return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges:changes) { batchRecords[$0] }
        } catch { fail(error); return nil }
    }

    // Pairing stays in a separate private zone. The QR secret authenticates a request;
    // ECDH encrypts approval specifically to the phone whose code the user confirms.
    private let pairZone = CKRecordZone.ID(zoneName:"NotebookPairing")
    private func pairID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName:id,zoneID:pairZone) }
    public func beginPairing() async throws -> String {
        try await checkAccount()
        await cancelPairing()
        let notebookID: String
        if try store.metadata("notebook") == nil {
            let made = newNotebook ?? (UUID().uuidString.lowercased(), SyncCrypto.randomKey())
            newNotebook = made; notebookID = made.id
        } else {
            try await start()
            notebookID = notebook!
        }
        _ = try await cloudRequest { try await cloud().save(CKRecordZone(zoneID:pairZone)) }
        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        let invitation = PairingInvitation(version:1,container:containerID,notebook:notebookID,invitation:UUID().uuidString.lowercased(),secret:SyncCrypto.randomKey(),publicKey:privateKey.publicKey.rawRepresentation,expires:Date().addingTimeInterval(600))
        self.invite = invitation; invitationPrivateKey = privateKey; pendingRequest = nil
        return try invitation.code()
    }
    public func pendingPairing() async throws -> [String:Any]? {
        guard let invite, invite.expires > Date() else { return nil }
        do {
            let record = try await cloudRequest { try await cloud().record(for:pairID(invite.invitation)) }
            guard let data = record["request"] as? Data else { return nil }
            let request = try JSONDecoder().decode(PairingRequest.self,from:SyncCrypto.open(data,key:invite.secret,context:invite.invitation))
            guard request.publicKey.count == 32, !request.name.isEmpty, request.name.count <= 100 else { throw NotebookError.message("Invalid pairing request.") }
            pendingRequest = request
            return ["name":request.name,"confirmation":SyncCrypto.confirmation(request.publicKey)]
        } catch let error as CKError where error.code == .unknownItem { return nil }
    }
    public func approvePairing(confirmation: String) async throws {
        guard let invite, invite.expires > Date(), let privateKey = invitationPrivateKey, let request = pendingRequest,
              confirmation == SyncCrypto.confirmation(request.publicKey) else { throw NotebookError.message("Pairing expired or the confirmation code changed. Try again.") }
        try await checkAccount()
        if let made = newNotebook, made.id == invite.notebook {
            // The first device approved: this one's notebook starts now.
            let accountID = try await account()
            guard try store.metadata("notebook") == nil else { throw NotebookError.message("This Mac joined another notebook. Show a new pairing code.") }
            try NotebookKeychain.write(made.key,account:"notebook:" + made.id)
            try store.setMetadata("cloud-account",accountID)
            try store.setMetadata("notebook",made.id)
            newNotebook = nil
            try await start()
        }
        guard let key, notebook == invite.notebook else { throw NotebookError.message("Pairing expired or the confirmation code changed. Try again.") }
        let record = try await cloudRequest { try await cloud().record(for:pairID(invite.invitation)) }
        let responseKey = try SyncCrypto.pairingKey(privateKey:privateKey,publicKey:request.publicKey,secret:invite.secret)
        let approval = PairingApproval(notebook:invite.notebook,key:key,devicePublicKey:request.publicKey)
        record["approval"] = try SyncCrypto.seal(JSONEncoder().encode(approval),key:responseKey,context:invite.invitation) as CKRecordValue
        _ = try await cloudRequest { try await cloud().save(record) }
        self.invite = nil; invitationPrivateKey = nil; pendingRequest = nil
    }
    public func cancelPairing() async {
        if let invite { _ = try? await cloudRequest { try await cloud().deleteRecord(withID:pairID(invite.invitation)) } }
        invite = nil; invitationPrivateKey = nil; pendingRequest = nil
    }
    public func requestPairing(code: String, name: String) async throws -> String {
        try retryGate.check()
        let invite = try PairingInvitation.parse(code,container:containerID,currentNotebook:store.metadata("notebook"))
        try await checkAccount()
        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        let request = PairingRequest(name:String(name.prefix(100)),publicKey:privateKey.publicKey.rawRepresentation)
        let record = CKRecord(recordType:"NotebookPairing",recordID:pairID(invite.invitation))
        record["request"] = try SyncCrypto.seal(JSONEncoder().encode(request),key:invite.secret,context:invite.invitation) as CKRecordValue
        _ = try await cloudRequest { try await cloud().save(record) }
        joinInvitation = invite; joinPrivateKey = privateKey
        return SyncCrypto.confirmation(request.publicKey)
    }
    public func finishPairing() async throws -> Bool {
        guard let invite = joinInvitation, invite.expires > Date(), let privateKey = joinPrivateKey else { throw NotebookError.message("Pairing expired. Scan a new code from your Mac.") }
        let accountID = try await account()
        let record = try await cloudRequest { try await cloud().record(for:pairID(invite.invitation)) }
        guard let encrypted = record["approval"] as? Data else { return false }
        let responseKey = try SyncCrypto.pairingKey(privateKey:privateKey,publicKey:invite.publicKey,secret:invite.secret)
        let approval = try JSONDecoder().decode(PairingApproval.self,from:SyncCrypto.open(encrypted,key:responseKey,context:invite.invitation))
        guard approval.notebook == invite.notebook, approval.devicePublicKey == privateKey.publicKey.rawRepresentation, approval.key.count == 32 else { throw NotebookError.message("The approval belongs to a different device.") }
        if let existing = try store.metadata("notebook") {
            guard existing == approval.notebook else { throw NotebookError.message("The connected notebook changed. Scan a fresh code from your original Mac.") }
            if let existingKey = try NotebookKeychain.read("notebook:" + existing), existingKey != approval.key {
                throw NotebookError.message("This approval has a different notebook key. Your existing connection and notes have been kept.")
            }
        }
        try NotebookKeychain.write(approval.key,account:"notebook:" + approval.notebook)
        try store.setMetadata("cloud-account",accountID)
        try store.setMetadata("notebook",approval.notebook)
        joinInvitation = nil; joinPrivateKey = nil
        _ = try? await cloudRequest { try await cloud().deleteRecord(withID:pairID(invite.invitation)) }
        // The first download can take minutes; callers start it once they've
        // shown that pairing worked.
        return true
    }
}
