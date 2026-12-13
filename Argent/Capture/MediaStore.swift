import Foundation
import AVFoundation
import Photos

/// One encoded image, ready to be written to storage.
struct PhotoFile {
    var data: Data
    /// "dng", "heic", "jpg", "jxl" or "tif".
    var fileExtension: String
    var uniformTypeIdentifier: String
    var isRAW: Bool
}

/// Where clips and photos end up: the Photos library, the app's Documents folder or an external drive.
final class MediaStore {
    static let shared = MediaStore()

    private let lock = NSLock()
    /// Security-scoped URLs on external drives that are currently open, keyed by file path.
    private var scopedURLs: [String: URL] = [:]

    // MARK: Names

    private static let nameLock = NSLock()
    private static var lastStamp: Int64 = 0

    private static let nameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        return formatter
    }()

    /// "ARG_20261206_153012_042" style, unique per call.
    static func makeBaseName() -> String {
        nameLock.lock()
        defer { nameLock.unlock() }
        var stamp = Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
        // Two calls inside the same millisecond still get different names.
        if stamp <= lastStamp { stamp = lastStamp + 1 }
        lastStamp = stamp
        // The formatter truncates fractions, so nudge past the millisecond boundary.
        let date = Date(timeIntervalSince1970: Double(stamp) / 1000 + 0.0002)
        return "ARG_" + nameFormatter.string(from: date)
    }

    // MARK: External storage

    /// External drives available for capture. Empty when unsupported or none is connected.
    func externalDrives() -> [ExternalDrive] {
        connectedDevices().map { device in
            ExternalDrive(id: MediaStore.identifier(for: device),
                          name: device.displayName ?? "External Drive",
                          freeBytes: Int64(device.freeSize),
                          totalBytes: Int64(device.totalSize),
                          isRecommendedForCapture: !device.isNotRecommendedForCaptureUse)
        }
    }

    /// Asks for access to external storage if not yet determined. Returns whether access is granted.
    func requestExternalStorageAccess() async -> Bool {
        guard AVExternalStorageDeviceDiscoverySession.isSupported else { return false }
        switch AVExternalStorageDevice.authorizationStatus {
        case .authorized:
            return true
        case .notDetermined:
            return await AVExternalStorageDevice.requestAccess()
        default:
            return false
        }
    }

    private func connectedDevices() -> [AVExternalStorageDevice] {
        guard AVExternalStorageDeviceDiscoverySession.isSupported,
              let session = AVExternalStorageDeviceDiscoverySession.shared else { return [] }
        return session.externalStorageDevices.filter { $0.isConnected }
    }

    private func device(for id: UUID) throws -> AVExternalStorageDevice {
        guard let device = connectedDevices().first(where: { MediaStore.identifier(for: $0) == id }) else {
            throw CaptureError("Drive not connected", "The external drive is no longer connected. Choose another destination.")
        }
        return device
    }

    private static func identifier(for device: AVExternalStorageDevice) -> UUID {
        device.uuid ?? stableIdentifier(for: device.displayName ?? "External Drive")
    }

    /// A UUID that is always the same for the same drive name (for drives that report no UUID).
    private static func stableIdentifier(for name: String) -> UUID {
        func fnv1a(_ seed: UInt64) -> UInt64 {
            var hash = seed
            for byte in name.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
            return hash
        }
        let high = fnv1a(0xcbf2_9ce4_8422_2325)
        let low = fnv1a(0x8422_2325_cbf2_9ce4)
        var b = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            b[i] = UInt8((high >> UInt64(i * 8)) & 0xff)
            b[8 + i] = UInt8((low >> UInt64(i * 8)) & 0xff)
        }
        b[6] = (b[6] & 0x0f) | 0x50
        b[8] = (b[8] & 0x3f) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// Asks the drive for the next DCF-compliant file URLs, one per path extension.
    private func nextURLs(on device: AVExternalStorageDevice, pathExtensions: [String]) throws -> [URL] {
        do {
            let urls = try device.nextAvailableURLs(withPathExtensions: pathExtensions)
            guard urls.count == pathExtensions.count else {
                throw CaptureError("External drive unavailable", "The drive did not provide a place to save the file.")
            }
            return urls
        } catch let error as CaptureError {
            throw error
        } catch {
            throw CaptureError("External drive unavailable", error.localizedDescription)
        }
    }

    private func beginScope(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { return }
        lock.withLock { scopedURLs[url.path] = url }
    }

    private func endScope(_ url: URL) {
        let scoped = lock.withLock { scopedURLs.removeValue(forKey: url.path) }
        scoped?.stopAccessingSecurityScopedResource()
    }

    // MARK: Free space

    /// Free space for a destination, when known.
    func freeBytes(for destination: StorageDestination) -> Int64? {
        switch destination {
        case .external(let id):
            // freeSize is -1 when the drive cannot report it.
            guard let device = connectedDevices().first(where: { MediaStore.identifier(for: $0) == id }),
                  device.freeSize >= 0 else { return nil }
            return Int64(device.freeSize)
        case .photoLibrary, .appDocuments:
            guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
            let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
            guard let values = try? documents.resourceValues(forKeys: keys) else { return nil }
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
            if let plain = values.volumeAvailableCapacity { return Int64(plain) }
            return nil
        }
    }

    // MARK: Documents

    private func documentsDirectory() throws -> URL {
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw CaptureError("Storage unavailable", "The app's Documents folder could not be found.")
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A URL in `directory` that does not exist yet: "name.ext", then "name-2.ext", "name-3.ext"…
    private func uniqueURL(in directory: URL, baseName: String, pathExtension: String, isDirectory: Bool = false) -> URL {
        func candidate(_ name: String) -> URL {
            let url = directory.appendingPathComponent(name, isDirectory: isDirectory)
            return pathExtension.isEmpty ? url : url.appendingPathExtension(pathExtension)
        }
        var url = candidate(baseName)
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = candidate("\(baseName)-\(counter)")
            counter += 1
        }
        return url
    }

    @discardableResult
    private func writeToDocuments(_ file: PhotoFile, baseName: String) throws -> URL {
        let url = uniqueURL(in: try documentsDirectory(), baseName: baseName, pathExtension: file.fileExtension)
        try file.data.write(to: url, options: .atomic)
        return url
    }

    // MARK: Clips

    /// File URL a clip should be written to. `.photoLibrary` → a file in the temporary directory;
    /// `.appDocuments` → Documents/; `.external` → the drive's next free URL, with its security scope
    /// open until `finishClip`.
    func newClipURL(destination: StorageDestination, baseName: String, pathExtension: String) throws -> URL {
        switch destination {
        case .photoLibrary:
            return uniqueURL(in: FileManager.default.temporaryDirectory, baseName: baseName, pathExtension: pathExtension)
        case .appDocuments:
            return uniqueURL(in: try documentsDirectory(), baseName: baseName, pathExtension: pathExtension)
        case .external(let id):
            let drive = try device(for: id)
            // The drive names the file itself (DCIM/…/IMG_0001.MOV); only that URL is inside the security scope.
            let url = try nextURLs(on: drive, pathExtensions: [pathExtension])[0]
            beginScope(url)
            return url
        }
    }

    /// Folder for an image sequence (CinemaDNG): Documents/<baseName>/ or a folder on the external drive.
    /// `.photoLibrary` falls back to Documents, because Photos cannot hold image sequences.
    func newSequenceDirectory(destination: StorageDestination, baseName: String) throws -> URL {
        switch destination {
        case .photoLibrary, .appDocuments:
            let url = uniqueURL(in: try documentsDirectory(), baseName: baseName, pathExtension: "", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        case .external(let id):
            let drive = try device(for: id)
            // The drive hands out one scoped URL; the sequence folder is created at that URL so that
            // every frame written inside it stays within the same security scope.
            let url = try nextURLs(on: drive, pathExtensions: ["cdng"])[0]
            beginScope(url)
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                endScope(url)
                throw CaptureError("External drive unavailable", "A folder for the image sequence could not be created on the drive. \(error.localizedDescription)")
            }
            return url
        }
    }

    /// Call after a clip finished writing. `.photoLibrary` → adds it to Photos and removes the temporary
    /// file; other destinations → releases the security scope.
    func finishClip(at url: URL, destination: StorageDestination) async throws {
        switch destination {
        case .appDocuments:
            return
        case .external:
            endScope(url)
        case .photoLibrary:
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw CaptureError("Clip missing", "The recorded file could not be found.")
            }
            // Image sequences were written to Documents and stay there.
            if isDirectory.boolValue { return }

            guard await requestPhotoLibraryAccess() else {
                try moveClipToDocuments(url)
                throw CaptureError("Saved to Files", "Argent is not allowed to add to Photos, so the clip was saved in the Files app instead. You can allow access in Settings.")
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = true
                    request.addResource(with: .video, fileURL: url, options: options)
                }
            } catch {
                // Photos refused the clip (for example a codec it cannot ingest). Keep the recording.
                try moveClipToDocuments(url)
                throw CaptureError("Saved to Files", "Photos could not import this clip, so it was saved in the Files app instead. \(error.localizedDescription)")
            }
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func moveClipToDocuments(_ url: URL) throws {
        let target = uniqueURL(in: try documentsDirectory(),
                               baseName: url.deletingPathExtension().lastPathComponent,
                               pathExtension: url.pathExtension)
        try FileManager.default.moveItem(at: url, to: target)
    }

    // MARK: Photos

    /// Saves all files of one capture. `.photoLibrary` → one asset: the processed image as the primary
    /// resource and the DNG as its alternate (or the DNG alone). A file Photos refuses goes to Documents.
    /// Other destinations → files named baseName.ext.
    func savePhoto(_ files: [PhotoFile], destination: StorageDestination, baseName: String) async throws {
        guard !files.isEmpty else { return }
        switch destination {
        case .appDocuments:
            for file in files {
                try writeToDocuments(file, baseName: baseName)
            }

        case .external(let id):
            var written = Set<Int>()
            do {
                let drive = try device(for: id)
                // One request, so the RAW and the processed image share the same DCF file number.
                let urls = try nextURLs(on: drive, pathExtensions: files.map { $0.fileExtension })
                for (index, file) in files.enumerated() {
                    let url = urls.first(where: { $0.pathExtension.caseInsensitiveCompare(file.fileExtension) == .orderedSame }) ?? urls[index]
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    // Not atomic: only the URL the drive handed out is inside the security scope.
                    try file.data.write(to: url)
                    written.insert(index)
                }
            } catch {
                // The drive went away or refused the write. The capture is still in memory, so whatever
                // did not reach the drive is kept in Documents instead of being lost.
                let reason = (error as? CaptureError)?.message ?? error.localizedDescription
                for (index, file) in files.enumerated() where !written.contains(index) {
                    try writeToDocuments(file, baseName: baseName)
                }
                throw CaptureError("Saved to Files", "The photo could not be written to the external drive, so it was saved in the Files app instead. \(reason)")
            }

        case .photoLibrary:
            guard await requestPhotoLibraryAccess() else {
                for file in files {
                    try writeToDocuments(file, baseName: baseName)
                }
                throw CaptureError("Saved to Files", "Argent is not allowed to add to Photos, so the photo was saved in the Files app instead. You can allow access in Settings.")
            }
            let primaryIndex = files.firstIndex(where: { !$0.isRAW }) ?? 0
            var ordered = files
            let primary = ordered.remove(at: primaryIndex)
            do {
                try await addAsset(primary: primary, alternates: ordered, baseName: baseName)
            } catch {
                // Photos refused the asset as a whole, usually because of an image type it cannot ingest.
                // Add each file on its own; whatever is still refused is kept in Documents.
                var keptInFiles: [String] = []
                for file in files {
                    do {
                        try await addAsset(primary: file, alternates: [], baseName: baseName)
                    } catch {
                        try writeToDocuments(file, baseName: baseName)
                        keptInFiles.append(file.fileExtension.uppercased())
                    }
                }
                if !keptInFiles.isEmpty {
                    throw CaptureError("Saved to Files", "Photos could not import the \(keptInFiles.joined(separator: " and ")) file, so it was saved in the Files app instead.")
                }
            }
        }
    }

    private func addAsset(primary: PhotoFile, alternates: [PhotoFile], baseName: String) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: primary.data,
                                options: MediaStore.resourceOptions(for: primary, baseName: baseName))
            for file in alternates {
                request.addResource(with: .alternatePhoto, data: file.data,
                                    options: MediaStore.resourceOptions(for: file, baseName: baseName))
            }
        }
    }

    private static func resourceOptions(for file: PhotoFile, baseName: String) -> PHAssetResourceCreationOptions {
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = "\(baseName).\(file.fileExtension)"
        options.uniformTypeIdentifier = file.uniformTypeIdentifier
        return options
    }

    /// Requests add-only Photos access if needed; returns whether saving to Photos is allowed.
    func requestPhotoLibraryAccess() async -> Bool {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited:
            return true
        case .notDetermined:
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            return status == .authorized || status == .limited
        default:
            return false
        }
    }
}
