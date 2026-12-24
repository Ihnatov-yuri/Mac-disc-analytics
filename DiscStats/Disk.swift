import SwiftUI
import AppKit

/// Capacity of one mounted drive, as macOS reports it.
struct DiskInfo: Identifiable, Equatable {
    let url: URL
    let name: String
    let total: Int64
    let free: Int64
    /// Space macOS can reclaim by itself (caches, local snapshots). It counts
    /// as used until then, which is why Finder may show more available space.
    let purgeable: Int64
    let isStartup: Bool
    let isLocal: Bool
    let isInternal: Bool

    var id: String { url.path }
    var used: Int64 { max(0, total - free) }

    var symbol: String {
        if !isLocal { return "server.rack" }
        return isInternal ? "internaldrive" : "externaldrive"
    }

    private static let keys: Set<URLResourceKey> = [
        .isVolumeKey, .volumeNameKey, .volumeTotalCapacityKey,
        .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        .volumeIsRootFileSystemKey, .volumeIsLocalKey, .volumeIsInternalKey,
    ]

    /// Nil unless `url` is the top folder of a drive.
    init?(volumeAt url: URL) {
        // A fresh URL, because URL caches the values it has already read.
        let url = URL(fileURLWithPath: url.path, isDirectory: true)
        guard let v = try? url.resourceValues(forKeys: Self.keys),
              v.isVolume == true,
              let total = v.volumeTotalCapacity, total > 0,
              let free = v.volumeAvailableCapacity else { return nil }
        self.url = url
        self.name = v.volumeName ?? url.lastPathComponent
        self.total = Int64(total)
        self.free = Int64(free)
        self.purgeable = max(0, (v.volumeAvailableCapacityForImportantUsage ?? 0) - Int64(free))
        self.isStartup = v.volumeIsRootFileSystem == true
        self.isLocal = v.volumeIsLocal ?? true
        self.isInternal = v.volumeIsInternal ?? false
    }

    /// Every drive the user can see, the startup disk first.
    static func mounted() -> [DiskInfo] {
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        let disks = urls.compactMap { DiskInfo(volumeAt: $0) }
        return disks.filter(\.isStartup) + disks.filter { !$0.isStartup }
    }
}

/// The mounted drives, kept current as drives come and go. Reads happen off
/// the main thread because an unreachable server can take a while to answer.
final class DiskList: ObservableObject {
    @Published private(set) var disks: [DiskInfo] = []
    private var observers: [NSObjectProtocol] = []

    var startup: DiskInfo? { disks.first(where: \.isStartup) }

    init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification,
                     NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            })
        }
        refresh()
    }

    deinit {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    func refresh() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = DiskInfo.mounted()
            DispatchQueue.main.async { self?.disks = found }
        }
    }

    func disk(at url: URL) -> DiskInfo? {
        disks.first { $0.url.path == url.path }
    }
}

// MARK: - Views

/// Total, used and free, with a bar. Given the scanned size, the used part
/// is split into what the map shows and what the scan couldn't see.
struct DiskSummary: View {
    let disk: DiskInfo
    var mapped: Int64? = nil

    private static let mappedFill = FileCategory.folder.fill
    private static let usedFill = AppColor.ink2

    /// Never more than the used space: files that share storage (APFS clones)
    /// can add up to more than they take on disk.
    private var mappedShown: Int64 { min(mapped ?? 0, disk.used) }
    private var unmapped: Int64 { disk.used - mappedShown }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: AppMetric.l) {
                Label(disk.name, systemImage: disk.symbol)
                    .font(AppFont.display(15, weight: .bold))
                    .foregroundStyle(AppColor.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                figure("Total", disk.total)
                figure("Used", disk.used)
                figure("Free", disk.free)
            }
            bar
            HStack(spacing: AppMetric.l) {
                if mapped != nil {
                    legend(Self.mappedFill, "Shown in the map", mappedShown)
                    legend(Self.usedFill, "Not in the map", unmapped)
                        .help("System data, snapshots and folders DiscStats isn't allowed to read. Full Disk Access in System Settings lets it see more.")
                }
                if disk.purgeable > 1_000_000_000 {
                    Text("macOS can free up \(disk.purgeable.formattedSize) more when needed")
                        .font(AppFont.text(12))
                        .foregroundStyle(AppColor.ink3)
                }
            }
            .lineLimit(1)
        }
    }

    private func figure(_ title: String, _ bytes: Int64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(title)
                .font(AppFont.text(13))
                .foregroundStyle(AppColor.ink3)
            Text(bytes.formattedSize)
                .font(AppFont.display(15, weight: .bold).monospacedDigit())
                .foregroundStyle(AppColor.ink)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func legend(_ fill: Color, _ title: String, _ bytes: Int64) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(fill)
                .frame(width: 10, height: 10)
            Text("\(title) \(bytes.formattedSize)")
                .font(AppFont.text(12))
                .foregroundStyle(AppColor.ink3)
        }
        .accessibilityElement(children: .combine)
    }

    private var bar: some View {
        GeometryReader { geo in
            let scale = geo.size.width / CGFloat(disk.total)
            ZStack(alignment: .leading) {
                Rectangle().fill(AppColor.hair)
                HStack(spacing: 0) {
                    Rectangle().fill(Self.mappedFill)
                        .frame(width: CGFloat(mappedShown) * scale)
                    Rectangle().fill(Self.usedFill)
                        .frame(width: CGFloat(unmapped) * scale)
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }
}
