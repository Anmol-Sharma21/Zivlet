/// What the person reads when a new file or folder could not be made.
public enum NewItemCopy {
    public static func message(_ error: NewItemError) -> String {
        switch error {
        case .invalidName: "That name can't be used. Names can't be empty or contain “/” or “:”."
        case .missingTemplate: "Zivlet's blank document is missing. Reinstall Zivlet and try again."
        case .notWritable: "You don't have permission to add items to this folder."
        case .noFreeName: "This folder already has too many items with that name."
        case .failed: "Zivlet couldn't create the item here."
        }
    }
}
