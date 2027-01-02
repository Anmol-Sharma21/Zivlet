extension ArchiveEntry {
    /// A `._` file, or something in `__MACOSX`: the policy leaves it out, so it is no item of the archive.
    public var isMacMetadata: Bool {
        guard let parts = try? ArchiveNames.components(path) else { return false }
        return ArchiveNames.isMacMetadata(parts)
    }
}
