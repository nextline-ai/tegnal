import Foundation
import GRDB
import Observation

/// What the Automatic Backups screen shows and does. Every vault is merged into one list.
@MainActor @Observable
final class AutomaticBackups {
    /// One backup, wherever it is kept.
    struct Item: Identifiable, Equatable, Sendable {
        /// The file name; the same backup in two vaults is one item.
        let id: String
        let kind: BackupKind
        let createdAt: Date
        /// The version that last wrote the data; nil when unknown (the update from a version without backups).
        let dataVersion: String?
        let dataBuild: String?
        /// The version that made the backup; read from the file once it is on this device, else nil.
        let appVersion: String?
        let appBuild: String?
        let size: Int64
        let deviceID: String
        /// The making device's name; read from the file once it is on this device, else nil.
        let deviceName: String?
        let isThisDevice: Bool
        /// How it is kept now: always (outside the limit), longer, or ordinary.
        let keep: BackupKeep
        /// What the person chose for it, on any device; `automatic` leaves it to the rules.
        let choice: BackupKeepChoice
        let places: Set<BackupPlace>
        let download: Download
    }
    enum Download: Equatable, Sendable {
        /// The file is on this device.
        case onDevice
        case downloading
        /// Only in iCloud; restoring or exporting downloads it first.
        case inCloud
    }

    /// Every backup, newest first.
    private(set) var items: [Item] = []
    /// All backups that count toward the limit, each counted once. Always-kept backups do not.
    var totalSize: Int64 { items.filter { $0.keep != .always }.reduce(0) { $0 + $1.size } }
    /// The backups kept always, outside the limit.
    var alwaysKeptSize: Int64 { items.filter { $0.keep == .always }.reduce(0) { $0 + $1.size } }
    /// The size retention keeps all backups under.
    let limit = BackupRetention.limit
    /// Whether iCloud Drive can hold backups now.
    private(set) var iCloudAvailable = false
    /// Copies new backups to iCloud when on (the default). Independent of library sync. Every backup
    /// also stays on this device either way.
    var keepInICloud: Bool {
        didSet {
            setup.markerDefaults.set(keepInICloud, forKey: UpdateBackup.keepInICloudKey)
            if keepInICloud { Task { try? await serial { await self.syncWithCloud(); await self.reload() } } }
        }
    }
    /// Backs up every few days while the app is used (the default), as well as before updates.
    var backsUpPeriodically: Bool {
        didSet {
            setup.markerDefaults.set(backsUpPeriodically, forKey: UpdateBackup.periodicKey)
            if backsUpPeriodically { Task { await backUpIfDue() } }
        }
    }
    /// The last backup that failed on its own (before an update, or a restore that rolled back).
    private(set) var lastFailure: BackupFailure?
    /// How the last restore went, from the launch that applied it, until dismissed. A restore that rolled
    /// back is reported here only, not in `lastFailure`.
    private(set) var lastRestore: BackupRestoreReport?
    /// A restore waiting for the app to be closed and opened again.
    private(set) var pendingRestore: PendingBackupRestore?
    /// Whether an action or background pass is running.
    var isWorking: Bool { running > 0 }

    @ObservationIgnored let setup: BackupSetup
    @ObservationIgnored private let local: LocalBackupVault
    @ObservationIgnored private let cloud: (any BackupVault)?
    @ObservationIgnored private let databases: () -> UpdateBackup.OpenDatabases
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var details: [String: BackupManifest] = [:]
    /// The newest keep choice of any device for each backup; `automatic` left out.
    @ObservationIgnored private var choices: [String: BackupKeepChoice] = [:]
    /// Whether every device's keep list in iCloud could be read in the last pass. Without them, a backup
    /// another device keeps always could look ordinary here, so nothing is deleted from iCloud.
    @ObservationIgnored private var cloudChoicesKnown = false
    @ObservationIgnored private var reloadScheduled = false
    /// Set once the launch pass has packed what the launch step staged: an automatic backup
    /// before that would sit beside the update backup of the same moment.
    @ObservationIgnored private var launched = false
    private var running = 0

    init(setup: BackupSetup, databases: @escaping () -> UpdateBackup.OpenDatabases, cloud: (any BackupVault)?) {
        self.setup = setup
        self.databases = databases
        self.local = LocalBackupVault(folder: setup.vault)
        self.cloud = cloud
        keepInICloud = setup.markerDefaults.object(forKey: UpdateBackup.keepInICloudKey) as? Bool ?? true
        backsUpPeriodically = setup.markerDefaults.object(forKey: UpdateBackup.periodicKey) as? Bool ?? true
        lastFailure = UpdateBackup.lastFailure(setup)
        lastRestore = UpdateBackup.lastRestore(setup)
        pendingRestore = UpdateBackup.pendingRestore(setup)
        if let cloud = cloud as? CloudBackupVault {
            cloud.onChange = { [weak self] in self?.scheduleReload() }
        }
    }

    // MARK: Actions

    /// Packs what the launch step staged, syncs backups with iCloud and applies retention. Runs after launch.
    func afterLaunch() async {
        try? await serial {
            let setup = self.setup
            let packed = await Task.detached(priority: .utility) { () -> [String] in
                var names: [String] = []
                for snapshot in UpdateBackup.stagedSnapshots(setup) {
                    do { names.append(try UpdateBackup.pack(snapshot, setup: setup).manifest.fileName) }
                    catch {
                        UpdateBackup.recordFailure(setup, message: error.localizedDescription)
                        // A snapshot that can never be packed would fail on every launch.
                        if error as? BackupError == .tooLarge { try? FileManager.default.removeItem(at: snapshot) }
                    }
                }
                // Files of a pass cut off earlier; a staged restore stays.
                try? FileManager.default.removeItem(at: setup.work)
                for folder in (try? FileManager.default.contentsOfDirectory(at: setup.restore, includingPropertiesForKeys: nil)) ?? []
                    where folder.lastPathComponent.hasPrefix("incoming-") { try? FileManager.default.removeItem(at: folder) }
                return names
            }.value
            self.lastFailure = UpdateBackup.lastFailure(setup)
            self.launched = true
            // After a fresh start, the taste history in iCloud goes too, once iCloud can be reached.
            if setup.markerDefaults.bool(forKey: UpdateBackup.cloudTasteResetKey), let cloud = self.cloud, await cloud.available(),
               (try? await cloud.eraseAppData(folder: "TasteSync")) != nil {
                setup.markerDefaults.removeObject(forKey: UpdateBackup.cloudTasteResetKey)
            }
            let periodic = await self.periodicBackupIfDue()
            await self.syncWithCloud()
            await self.applyRetention(keeping: Set(packed + [periodic].compactMap { $0 }))
            await self.reload()
        }
    }

    /// Makes the automatic backup when the last one from this device is `periodicInterval` old,
    /// as when the app comes back after days in the background.
    func backUpIfDue() async {
        try? await serial {
            guard let name = await self.periodicBackupIfDue() else { return }
            await self.syncWithCloud()
            await self.applyRetention(keeping: [name])
            await self.reload()
        }
    }

    /// Reads the list again and applies retention, as when the screen opens.
    func refresh() async {
        try? await serial {
            await self.syncWithCloud()
            await self.applyRetention(keeping: [])
            await self.reload()
        }
    }

    /// Backs up the open databases now (kind `manual`).
    func backUpNow() async throws {
        try await serial {
            let name = try await self.backUp(.manual)
            await self.syncWithCloud()
            await self.applyRetention(keeping: [name])
            await self.reload()
        }
    }

    /// Checks the backup, backs up the current data (kind `safety`) and stages the restore for the
    /// next launch. Nothing changes until then.
    func restore(_ item: Item) async throws {
        try await serial {
            let setup = self.setup
            let file = try await self.fetch(item)
            defer { try? FileManager.default.removeItem(at: file) }
            let (folder, manifest) = try await Task.detached(priority: .userInitiated) { try UpdateBackup.prepareRestore(file, setup: setup) }.value
            let safety: String
            do { safety = try await self.backUp(.safety) }
            catch {
                try? FileManager.default.removeItem(at: folder)
                throw BackupError.safetyBackupFailed
            }
            try await Task.detached(priority: .userInitiated) { try UpdateBackup.stageRestore(folder, manifest: manifest, setup: setup) }.value
            self.pendingRestore = UpdateBackup.pendingRestore(setup)
            await self.syncWithCloud()
            await self.applyRetention(keeping: [safety, item.id])
            await self.reload()
        }
    }

    /// Drops the staged restore; the data stays as it is.
    func cancelPendingRestore() throws {
        try UpdateBackup.cancelPendingRestore(setup)
        pendingRestore = nil
    }

    /// Deletes the backup from every vault holding it, protected or not.
    func delete(_ item: Item) async throws {
        try await serial {
            try await self.local.delete(item.id)
            if item.places.contains(.iCloud) { try await self.cloud?.delete(item.id) }
            await self.reload()
        }
    }

    /// Sets how a backup is kept. The choice goes to this device's keep list, here and in iCloud, so
    /// every device keeps the backup the same way; the newest choice of any device wins.
    func setKeep(_ item: Item, _ choice: BackupKeepChoice) async throws {
        try await serial {
            try await self.mark(item.id, choice)
            await self.applyRetention(keeping: [])
            await self.reload()
        }
    }

    /// Starts over with empty libraries and settings, applied at the next launch like a restore. The data
    /// as it is now is backed up first and kept longer, so it can always be restored. With library sync on,
    /// the first sync afterwards sends the empty library as the newest state, so the other devices follow,
    /// and the taste history in iCloud is removed. Backups in iCloud stay.
    func startFresh() async throws {
        try await serial {
            let setup = self.setup
            let name = try await self.backUp(.manual)
            try await self.mark(name, .long)
            try await Task.detached(priority: .userInitiated) { try UpdateBackup.stageFreshStart(setup) }.value
            self.pendingRestore = UpdateBackup.pendingRestore(setup)
            await self.syncWithCloud()
            await self.applyRetention(keeping: [name])
            await self.reload()
        }
    }

    /// Removes everything TEGNAL keeps in iCloud, for every device of the account: the synced library, taste
    /// history and every backup. New backups stay on this device (Keep in iCloud goes off); the backups and
    /// data on this device are not touched. The caller turns library sync off first.
    func eraseICloud() async throws {
        try await serial {
            guard let cloud = self.cloud, await cloud.available() else { throw BackupError.unavailable }
            self.keepInICloud = false
            try await cloud.eraseAppData(folder: nil)
            // The sync record describes what iCloud held. With Google Drive still carrying it, it stays; otherwise
            // a later start joins from what this device holds (docs/features/library-data-safety.md, rule 2).
            if !UserDefaults.standard.bool(forKey: LibraryDriveSync.enabledKey) {
                LibrarySyncEngine.resetRecord(in: AppStorage.sharedContainerURL)
            } else {
                LibrarySyncEngine.removeLegacyLedgers(in: AppStorage.sharedContainerURL, except: [])
            }
            await self.reload()
        }
    }

    /// Writes a keep choice to this device's list, here and in iCloud. Runs inside `serial`.
    private func mark(_ name: String, _ choice: BackupKeepChoice) async throws {
        var own = await ownKeepList()
        own.marks[name] = .init(keep: choice, at: setup.now())
        own.updatedAt = setup.now()
        try await local.writeKeepList(own)
        if keepInICloud, let cloud, await cloud.available() { try? await cloud.writeKeepList(own) }
        await syncKeepLists()
    }

    /// A local copy of the backup to share, downloading it first if needed.
    func export(_ item: Item) async throws -> URL {
        try await serial {
            let exports = FileManager.default.temporaryDirectory.appendingPathComponent("Backup Export", isDirectory: true)
            try? FileManager.default.removeItem(at: exports)
            let copy = try await self.fetch(item)
            let target = exports.appendingPathComponent(item.id)
            try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: copy, to: target)
            return target
        }
    }

    /// Checks a backup file chosen by the person and adds it to the list.
    @discardableResult
    func importFile(_ url: URL) async throws -> Item? {
        try await serial {
            let setup = self.setup
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let (copy, manifest) = try await Task.detached(priority: .userInitiated) { () -> (URL, BackupManifest) in
                // Checked before copying: the file may be anything, of any size.
                let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                guard size <= BackupContainer.fileLimit else { throw BackupError.tooLarge }
                let folder = setup.work.appendingPathComponent("import-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let copy = folder.appendingPathComponent("import." + BackupName.fileExtension)
                try FileManager.default.copyItem(at: url, to: copy)
                do {
                    let archive = try BackupArchive.open(copy)
                    guard archive.manifest.platform == setup.platform else { throw BackupError.otherPlatform }
                    try archive.checkHoldsLibraries()
                    // A date far ahead would make it the newest of its kind and take protection from real backups.
                    guard archive.manifest.createdAt <= setup.now().addingTimeInterval(24 * 3600) else { throw BackupError.damaged }
                    try archive.extract(to: nil)
                    return (copy, archive.manifest)
                } catch {
                    try? FileManager.default.removeItem(at: folder)
                    throw error
                }
            }.value
            let name = manifest.fileName
            if !self.items.contains(where: { $0.id == name }) {
                try await self.local.add(copy, name: name)
                self.details[name] = manifest
            }
            try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
            await self.syncWithCloud()
            await self.applyRetention(keeping: [name])
            await self.reload()
            return self.items.first { $0.id == name }
        }
    }

    /// Hides the note about the last restore.
    func dismissRestoreReport() {
        setup.markerDefaults.removeObject(forKey: UpdateBackup.restoreReportKey)
        lastRestore = nil
    }

    /// Hides the failure note.
    func dismissFailure() {
        setup.markerDefaults.removeObject(forKey: UpdateBackup.failureKey)
        lastFailure = nil
    }

    // MARK: Work

    /// iCloud reports changes in bursts; one reload waits behind them instead of one per report,
    /// so they cannot pile up ahead of what the person asked for.
    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            reloadScheduled = false
            // A download that finished is copied to this device now.
            try? await serial { await self.syncWithCloud(); await self.reload() }
        }
    }

    /// One action at a time; each waits for the one before it.
    private func serial<T>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = queue
        let task = Task { @MainActor () async throws -> T in
            await previous?.value
            self.running += 1
            defer { self.running -= 1 }
            return try await work()
        }
        queue = Task { _ = try? await task.value }
        return try await task.value
    }

    /// The automatic backup, when it is on and due: the newest backup this device made, of any
    /// kind, is at least `periodicInterval` old, and the libraries changed since then. Runs inside `serial`.
    private func periodicBackupIfDue() async -> String? {
        guard launched, backsUpPeriodically, UpdateBackup.pendingRestore(setup) == nil else { return nil }
        let now = setup.now()
        let newest = await files().compactMap { BackupName(fileName: $0.name) }.filter { $0.deviceID == setup.device.id }.map(\.createdAt).max()
        if let newest {
            guard now.timeIntervalSince(newest) >= BackupRetention.periodicInterval else { return nil }
            // Nothing new to keep: the newest backup already holds the libraries as they are.
            guard let changed = Self.librariesChanged(in: setup.dataFolder), changed > newest else { return nil }
        } else {
            // A device with no backup yet is backed up once it holds a library.
            guard Self.librariesChanged(in: setup.dataFolder) != nil else { return nil }
        }
        do { return try await backUp(.periodic, priority: .utility) }
        catch {
            UpdateBackup.recordFailure(setup, message: error.localizedDescription)
            lastFailure = UpdateBackup.lastFailure(setup)
            return nil
        }
    }

    /// When either library was last written, from its database files; nil when there is none.
    nonisolated static func librariesChanged(in folder: URL) -> Date? {
        BackupEntry.databases.flatMap { name in ["", "-wal"].map { folder.appendingPathComponent(name + $0) } }
            .compactMap { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
            .max()
    }

    private func backUp(_ kind: BackupKind, priority: TaskPriority = .userInitiated) async throws -> String {
        let setup = self.setup, databases = databases()
        return try await Task.detached(priority: priority) {
            let folder = try UpdateBackup.takeSnapshot(setup, kind: kind, dataVersion: setup.appVersion, dataBuild: setup.appBuild, databases: databases)
            let packed = try UpdateBackup.pack(folder, setup: setup)
            return packed.manifest.fileName
        }.value
    }

    private func fetch(_ item: Item) async throws -> URL {
        let folder = setup.work.appendingPathComponent("fetch-" + UUID().uuidString, isDirectory: true)
        if item.places.contains(.local) { return try await local.fetch(item.id, into: folder) }
        guard let cloud else { throw BackupError.unavailable }
        return try await cloud.fetch(item.id, into: folder)
    }

    /// Every backup is kept on this device, and in iCloud too when Keep in iCloud is on. iCloud only
    /// caches its files on a device and the system drops them when it needs room, so a backup kept
    /// only there may be gone from the device when it is needed. So: a backup in iCloud that this
    /// device lacks (from another device, from before a reinstall, or moved there by older versions)
    /// is copied here once it has downloaded, and its iCloud copy is then released from the device so
    /// it does not take room twice; a backup made here is copied to iCloud and stays here. A backup
    /// this device once saw in iCloud is not sent back after it was deleted there.
    private func syncWithCloud() async {
        guard let cloud, await cloud.available(), let cloudFiles = try? await cloud.list() else {
            await syncKeepLists()
            return
        }
        let defaults = setup.markerDefaults
        var seen = Set(defaults.stringArray(forKey: UpdateBackup.inCloudKey) ?? []).union(cloudFiles.map(\.name))
        var localNames = Set(((try? await local.list()) ?? []).map(\.name))
        for file in cloudFiles where !localNames.contains(file.name) {
            let folder = setup.work.appendingPathComponent("pull-" + UUID().uuidString, isDirectory: true)
            if let copy = try? await cloud.copyIfOnDevice(file.name, into: folder), (try? await local.add(copy, name: file.name)) != nil {
                localNames.insert(file.name)
            }
            try? FileManager.default.removeItem(at: folder)
        }
        for file in cloudFiles where localNames.contains(file.name) && file.downloaded {
            await cloud.releaseFromDevice(file.name)
        }
        if keepInICloud {
            for name in localNames where !seen.contains(name) {
                let folder = setup.work.appendingPathComponent("push-" + UUID().uuidString, isDirectory: true)
                let copy = try? await local.fetch(name, into: folder)
                if let copy, (try? await cloud.add(copy, name: name)) != nil { seen.insert(name) }
                try? FileManager.default.removeItem(at: folder)
            }
        }
        // Names that are gone from both places need no memory.
        let present = localNames.union(cloudFiles.map(\.name))
        defaults.set(Array(seen.intersection(present)).sorted(), forKey: UpdateBackup.inCloudKey)
        await syncKeepLists(present: present)
    }

    /// This device's keep list as it was last written here.
    private func ownKeepList() async -> BackupKeepList {
        await local.keepLists().lists.first { $0.device == setup.device.id }
            ?? BackupKeepList(device: setup.device.id, updatedAt: .distantPast, marks: [:])
    }

    /// Every device's keep list is kept here and in iCloud, the newer of the two copies winning, and the
    /// choices are merged from them. With `present` (every backup in either place), this device's choices
    /// for backups that are gone are dropped.
    private func syncKeepLists(present: Set<String>? = nil) async {
        var lists = Dictionary(await local.keepLists().lists.map { ($0.device, $0) }, uniquingKeysWith: { $0.updatedAt >= $1.updatedAt ? $0 : $1 })
        if let present, var own = lists[setup.device.id] {
            let kept = own.marks.filter { present.contains($0.key) }
            if kept.count != own.marks.count {
                own.marks = kept; own.updatedAt = setup.now()
                try? await local.writeKeepList(own)
                lists[own.device] = own
            }
        }
        cloudChoicesKnown = false
        if let cloud, await cloud.available() {
            let remote = await cloud.keepLists()
            var remoteByDevice: [String: BackupKeepList] = [:]
            for list in remote.lists where remoteByDevice[list.device].map({ list.updatedAt > $0.updatedAt }) ?? true { remoteByDevice[list.device] = list }
            for (device, list) in remoteByDevice where lists[device].map({ list.updatedAt > $0.updatedAt }) ?? true {
                try? await local.writeKeepList(list)
                lists[device] = list
            }
            var sent = true
            // With Keep in iCloud off nothing new goes to iCloud, keep lists included.
            for (device, list) in lists where keepInICloud && (remoteByDevice[device].map({ list.updatedAt > $0.updatedAt }) ?? true) {
                if (try? await cloud.writeKeepList(list)) == nil { sent = false }
            }
            cloudChoicesKnown = remote.complete && sent
        }
        choices = BackupKeepList.merged(Array(lists.values))
    }

    private func files() async -> [BackupVaultFile] {
        let localFiles = (try? await local.list()) ?? []
        let cloudFiles = (try? await cloud?.list()) ?? []
        return localFiles + cloudFiles
    }

    /// Thins the automatic backups as they age, then removes backups while all together are over the limit.
    private func applyRetention(keeping: Set<String>) async {
        let files = await files()
        let now = setup.now()
        var candidates = files.compactMap { file in
            BackupName(fileName: file.name).map { BackupRetention.Item(name: file.name, size: file.size, device: $0.deviceID, kind: $0.kind, date: $0.createdAt) }
        }
        let thinned = BackupRetention.thinned(candidates, now: now, keeping: keeping, choices: choices)
        candidates.removeAll { thinned.contains($0.name) }
        for name in thinned + BackupRetention.expired(candidates, keeping: keeping, now: now, choices: choices) {
            for file in files where file.name == name && (file.place == .local || cloudChoicesKnown) {
                let vault: (any BackupVault)? = file.place == .local ? local : cloud
                try? await vault?.delete(name)
            }
        }
    }

    private func reload() async {
        iCloudAvailable = await cloud?.available() ?? false
        let files = await files()
        // Version and device name come from the file's head, read once for each file on this device.
        for file in files where file.downloaded && details[file.name] == nil {
            let vault: (any BackupVault)? = file.place == .local ? local : cloud
            details[file.name] = await vault?.manifest(file.name)
        }
        let byName = Dictionary(grouping: files, by: \.name)
        let keep = BackupRetention.keep(files.compactMap { file in
            BackupName(fileName: file.name).map { BackupRetention.Item(name: file.name, size: file.size, device: $0.deviceID, kind: $0.kind, date: $0.createdAt) }
        }, choices: choices, now: setup.now())
        items = byName.compactMap { name, copies -> Item? in
            guard let parsed = BackupName(fileName: name) else { return nil }
            let detail = details[name]
            let download: Download = copies.contains(where: \.downloaded) ? .onDevice : copies.contains(where: \.downloading) ? .downloading : .inCloud
            return Item(id: name, kind: parsed.kind, createdAt: parsed.createdAt, dataVersion: parsed.dataVersion, dataBuild: parsed.dataBuild,
                        appVersion: detail?.appVersion, appBuild: detail?.appBuild, size: copies.map(\.size).max() ?? 0,
                        deviceID: parsed.deviceID, deviceName: detail?.device.name, isThisDevice: parsed.deviceID == setup.device.id,
                        keep: keep[name] ?? .ordinary, choice: choices[name] ?? .automatic, places: Set(copies.map(\.place)), download: download)
        }.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
        lastFailure = UpdateBackup.lastFailure(setup)
        lastRestore = UpdateBackup.lastRestore(setup)
        pendingRestore = UpdateBackup.pendingRestore(setup)
    }
}
