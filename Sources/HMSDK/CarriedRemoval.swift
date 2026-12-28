import Foundation

/// Dropping one app's offline copy from the device (hmobile#467). The copy is what HMC can send
/// again: the snapshot, a half-filled stage and the files. What only this device has stays: changes
/// not sent yet with their files, and how the person wants files kept.
public enum CarriedRemoval {
    static let marker = "removed.json"
    /// Never erased and never counted: identity, choices, access, and the unsent changes.
    static let kept: Set<String> = ["identity.json", "offline.json", "access.json", "outbox.json", "attachments", marker]

    static func directory(_ root: URL, _ identity: CarriedIdentity) -> URL {
        root.appendingPathComponent(identity.storageKey, isDirectory: true)
    }

    /// The person switched this copy off. By presence alone, so it reads while the phone is locked too.
    public static func isRemoved(root: URL, identity: CarriedIdentity) -> Bool {
        FileManager.default.fileExists(atPath: directory(root, identity).appendingPathComponent(marker).path)
    }

    /// Bytes on disk a removal frees. Walks the files: call it off the main thread.
    public static func bytes(root: URL, identity: CarriedIdentity) -> Int {
        contents(directory(root, identity)).reduce(0) { $0 + size($1) }
    }

    /// For a copy too damaged to open. An open one goes through `CarriedStore.remove`, which first
    /// stops its download. The mark is written first: a removal cut short is finished at the next open.
    public static func remove(root: URL, identity: CarriedIdentity, completeProtection: Bool = false) throws {
        try remove(CarriedDisk(directory: directory(root, identity), completeProtection: completeProtection))
    }

    /// The mark keeps the declaration: an unsent change with a file still needs to know where files go.
    static func remove(_ disk: CarriedDisk, declaration: AppContract.Sync? = nil) throws {
        try disk.makeDirectory(disk.directory)
        try disk.write(declaration, marker)
        try erase(disk.directory)
    }

    static func erase(_ directory: URL) throws {
        for file in contents(directory) {
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile { }
            catch { throw CarriedError.storage("Cannot remove carried data") }
        }
    }

    private static func contents(_ directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { !kept.contains($0.lastPathComponent) }
    }

    /// Of a file, or of everything in a folder.
    public static func size(_ url: URL) -> Int {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        func one(_ file: URL) -> Int {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { return 0 }
            return values.fileSize ?? 0
        }
        guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return one(url) }
        var total = one(url)
        for case let file as URL in walk { total += one(file) }
        return total
    }
}
