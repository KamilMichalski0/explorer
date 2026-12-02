// Files, folders and file operations.
import AppKit

func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }

/// Small diagnostic log in ~/Library/Logs/Explorer.log (launches, navigation, window closes,
/// how the app ended). Trimmed to the last ~200 KB on launch.
enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Explorer.log")
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func trim() {
        guard let data = try? Data(contentsOf: url), data.count > 400_000 else { return }
        try? data.suffix(200_000).write(to: url)
    }

    static func write(_ text: String) {
        let line = "\(stamp.string(from: Date())) [\(getpid())] \(text)\n"
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        try? h.close()
    }
}

extension Notification.Name {
    static let showHiddenChanged = Notification.Name("ExplorerShowHiddenChanged")
}

enum Settings {
    static var showHidden: Bool {
        get { UserDefaults.standard.bool(forKey: "showHidden") }
        set {
            UserDefaults.standard.set(newValue, forKey: "showHidden")
            NotificationCenter.default.post(name: .showHiddenChanged, object: nil)
        }
    }
    static var lastFolder: URL? {
        get { UserDefaults.standard.string(forKey: "lastFolder").map { URL(fileURLWithPath: $0) } }
        set { UserDefaults.standard.set(newValue?.path, forKey: "lastFolder") }
    }
    static var terminalApp: URL {
        let custom = UserDefaults.standard.string(forKey: "terminalApp")
        return URL(fileURLWithPath: custom ?? "/System/Applications/Utilities/Terminal.app")
    }
}

// MARK: - Items

final class FileItem {
    let url: URL
    /// The real name on disk.
    let name: String
    /// What the list shows: folders use the system's localized name ("Dokumenty" for
    /// Documents), files keep their real name with the extension, like Explorer.
    let displayName: String
    /// System folders shown under a localized name must keep their real name on disk.
    var isLocalizedSystemFolder: Bool { displayName != name }
    /// A real folder; packages such as .app bundles count as files, like in Finder.
    let isDirectory: Bool
    let size: Int64?
    let modified: Date?
    let kind: String
    let isHidden: Bool
    private var cachedIcon: NSImage?

    static let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey,
                                         .contentModificationDateKey, .localizedTypeDescriptionKey, .isHiddenKey]

    init(url: URL) {
        self.url = url
        let v = try? url.resourceValues(forKeys: Set(Self.keys))
        let dir = (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
        isDirectory = dir
        name = url.lastPathComponent
        displayName = dir ? FS.displayName(url) : name
        size = dir ? nil : v?.fileSize.map(Int64.init)
        modified = v?.contentModificationDate
        kind = v?.localizedTypeDescription ?? ""
        isHidden = v?.isHidden ?? name.hasPrefix(".")
    }

    var icon: NSImage {
        if let cachedIcon { return cachedIcon }
        if isDirectory {                                   // yellow folders, like Explorer
            cachedIcon = FolderArt.icon(for: url)
            return cachedIcon!
        }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        i.size = NSSize(width: 16, height: 16)
        cachedIcon = i
        return i
    }
}

// MARK: - File system

enum FS {
    static func list(_ dir: URL, hidden: Bool) throws -> [FileItem] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: FileItem.keys, options: hidden ? [] : [.skipsHiddenFiles])
        return urls.map(FileItem.init)
    }

    static func subfolders(_ dir: URL, hidden: Bool) -> [URL] {
        ((try? list(dir, hidden: hidden)) ?? [])
            .filter(\.isDirectory)
            .map(\.url)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func isDirectory(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }

    static func displayName(_ url: URL) -> String {
        FileManager.default.displayName(atPath: url.path)
    }

    /// "name.txt", then "name (2).txt", "name (3).txt"... - the first one that does not exist.
    static func uniqueURL(for name: String, in dir: URL) -> URL {
        let first = dir.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: first.path) else { return first }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let ka = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let kb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let ka, let kb else { return false }
        return ka.isEqual(kb)
    }

    /// True when `url` is `folder` itself or lies somewhere inside it.
    static func contains(_ folder: URL, _ url: URL) -> Bool {
        let f = folder.standardizedFileURL.path, p = url.standardizedFileURL.path
        return p == f || p.hasPrefix(f == "/" ? "/" : f + "/")
    }

    /// Copies or moves files into `dir` in the background; name clashes get " (2)", " (3)"...
    static func transfer(_ sources: [URL], to dir: URL, move: Bool, done: @escaping ([URL], Error?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var created: [URL] = []
            var lastError: Error?
            for src in sources {
                if contains(src, dir) { continue }                                  // folder into itself
                if move && src.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL { continue }
                let dest = uniqueURL(for: src.lastPathComponent, in: dir)
                do {
                    if move { try FileManager.default.moveItem(at: src, to: dest) }
                    else { try FileManager.default.copyItem(at: src, to: dest) }
                    created.append(dest)
                } catch { lastError = error }
            }
            DispatchQueue.main.async { done(created, lastError) }
        }
    }

    static func trash(_ urls: [URL]) -> Error? {
        var lastError: Error?
        for u in urls {
            do { try FileManager.default.trashItem(at: u, resultingItemURL: nil) } catch { lastError = error }
        }
        return lastError
    }
}

// MARK: - Clipboard with cut

enum Clipboard {
    /// The pasteboard change count of our last Cut; a later copy anywhere makes it stale.
    private static var cutChangeCount: Int?

    static func put(_ urls: [URL], cut: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        cutChangeCount = cut ? pb.changeCount : nil
    }

    static var urls: [URL] {
        (NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    static var isCut: Bool { cutChangeCount == NSPasteboard.general.changeCount }
    static func clearCut() { cutChangeCount = nil }

    static func putText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        cutChangeCount = nil
    }
}

// MARK: - Folder watching

/// Calls back (debounced) when the folder's contents change, e.g. a file is added elsewhere.
final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    func watch(_ url: URL, onChange: @escaping () -> Void) {
        stop()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                          queue: .main)
        s.setEventHandler { [weak self] in
            self?.pending?.cancel()
            let work = DispatchWorkItem(block: onChange)
            self?.pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    func stop() {
        source?.cancel()
        source = nil
    }

    deinit { stop() }
}
