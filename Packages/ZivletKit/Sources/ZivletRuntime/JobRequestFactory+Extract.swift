import Foundation
import ZivletCore

extension JobRequestFactory {
    /// EXTRACT's requests: one job for each archive, and one for the parts of a RAR set that were dropped
    /// together, in the order of their numbers. Whether a set is whole is the engine's to say: names can lie.
    public func extractRequests(for urls: [URL]) -> RequestPlan {
        var requests: [JobRequest] = []
        var rejections: [RequestRejection] = []
        for archive in Self.archives(among: urls) {
            var items: [InputItem] = []
            for url in archive {
                do throws(JobError) {
                    items.append(try archiveInput(for: url))
                } catch {
                    rejections.append(RequestRejection(url: url, error: error))
                }
            }
            // Without one of its parts a set would only fail later, with a less useful reason.
            guard let first = items.first, items.count == archive.count else { continue }
            do throws(JobError) {
                let spec = ExtractSpec(volumes: Array(items.dropFirst()))
                requests.append(
                    try JobRequest(input: first, operation: .extract(spec), destination: destination(for: first.url)))
            } catch {
                rejections.append(RequestRejection(url: first.url, error: error))
            }
        }
        return RequestPlan(requests: requests, rejections: rejections)
    }

    private struct SetKey: Hashable {
        let folder: String
        let base: String
    }

    /// The files of each archive, where the first of them was in the drop.
    static func archives(among urls: [URL]) -> [[URL]] {
        let parts = urls.map { url in RARVolumeName(fileName: url.lastPathComponent).map { (url: url, name: $0) } }
        let sets = Dictionary(grouping: parts.compactMap { $0 }) { key(of: $0.url, $0.name) }
        var seen: Set<SetKey> = []
        return zip(urls, parts).compactMap { url, part in
            guard let part else { return [url] }
            let key = key(of: url, part.name)
            guard seen.insert(key).inserted else { return nil }
            return sets[key]?.sorted { $0.name.part < $1.name.part }.map(\.url)
        }
    }

    private static func key(of url: URL, _ name: RARVolumeName) -> SetKey {
        SetKey(folder: url.deletingLastPathComponent().standardizedFileURL.path, base: name.base.lowercased())
    }

    private func archiveInput(for url: URL) throws(JobError) -> InputItem {
        let header = try InputHeader.read(url)
        guard let format = registry.formatID(fileName: url.lastPathComponent) else {
            throw .unsupportedInput(.unknownFormat)
        }
        guard ExtractSpec.formats.contains(format) else { throw .pairNotSupported(format, format) }
        return try InputItem(
            url: url, format: format, byteCount: header.byteCount, quarantine: Publisher.quarantine(of: url))
    }
}
