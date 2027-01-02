import ZivletCore

/// Where results go and how they are told, for the commands that save files.
struct OutputOptions: Sendable, Equatable {
    var outDir: String?
    var json = false
    var streamsProgress = false
    var passwordFromStdin = false
}

/// What `lock` makes.
enum LockShape: Sendable, Equatable {
    /// Each file in its own format when all have a lock of their own, else one ZIP of everything, as in the app.
    case asFits
    case oneZIP, zipEach
}

/// A command line that was understood: nothing in it has touched a file yet, and it holds no password.
enum CommandRequest: Sendable, Equatable {
    case help(Verb?)
    case version
    case convert([String], to: FormatID, OutputOptions)
    case merge([String], OutputOptions)
    case split([String], SplitMode, OutputOptions)
    /// Without a level, the app's own choice for each file.
    case compress([String], CompressLevel?, OutputOptions)
    case extract([String], OutputOptions)
    case lock([String], LockShape, OutputOptions)
    case unlock([String], OutputOptions)
    case text([String], json: Bool, passwordFromStdin: Bool)
    case qr([String], json: Bool, passwordFromStdin: Bool)
    case info(String, json: Bool)
    case formats(from: FormatID?, json: Bool)
    case tools(for: FormatID?, json: Bool)
}
