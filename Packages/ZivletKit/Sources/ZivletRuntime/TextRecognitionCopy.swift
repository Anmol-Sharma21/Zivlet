/// What Zivlet says about text recognition, the same for Copy Text and for a PDF converted to text.
public enum TextRecognitionCopy {
    public static let preparing = "Preparing text recognition (one time)…"
    public static let recognising = "Recognising text…"
    public static let noText = "No text found"
    /// "No text found" when the choice would read Hindi but this Mac's Vision has none (only English was read).
    public static let noTextWithoutHindi = "No text found. Hindi isn't available on this Mac."
    public static let unavailable = "Text recognition isn't available right now."
    public static let failed = "Zivlet couldn't read the text in this file."
}
