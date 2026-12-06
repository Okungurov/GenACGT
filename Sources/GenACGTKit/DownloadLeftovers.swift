import Foundation

/// What a download that was given up leaves in the temporary folder. URLSession keeps the part that came
/// (CFNetworkDownload_….tmp) for a resume, and names it in the resume data; when no resume follows, nobody removes it.
public enum DownloadLeftovers {
    /// The partial file a resume data blob names, in `tempFolder`: a file name of URLSession's own pattern, never a
    /// path, so nothing outside the temporary folder can be named. nil when the data names none.
    public static func partialFile(inResumeData data: Data?, tempFolder: URL) -> URL? {
        guard let data, let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return nil }
        var name: String?
        func search(_ value: Any) {
            guard name == nil else { return }
            if let text = value as? String {
                // The name alone, or (older systems) a path ending in it.
                let last = (text as NSString).lastPathComponent
                if last.hasPrefix("CFNetworkDownload_"), last.hasSuffix(".tmp"), last.count < 64 { name = last }
            } else if let dictionary = value as? [String: Any] {
                dictionary.values.forEach(search)
            } else if let array = value as? [Any] {
                array.forEach(search)
            }
        }
        search(plist)
        return name.map { tempFolder.appending(path: $0) }
    }
}
