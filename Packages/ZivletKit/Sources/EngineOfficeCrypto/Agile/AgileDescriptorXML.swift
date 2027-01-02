import Foundation

/// The `<encryption>` element of an Agile file ([MS-OFFCRYPTO] 2.3.4.10).
enum AgileDescriptorXML {
    enum Namespace {
        static let encryption = "http://schemas.microsoft.com/office/2006/encryption"
        static let password = "http://schemas.microsoft.com/office/2006/keyEncryptor/password"
        static let certificate = "http://schemas.microsoft.com/office/2006/keyEncryptor/certificate"
    }

    static let cipher = "AES"
    static let chaining = "ChainingModeCBC"

    /// Every value is a number, a name of ours or base64, so nothing needs escaping.
    static func encode(_ descriptor: AgileDescriptor) -> [UInt8] {
        let password = descriptor.password
        let passwordKey =
            [("spinCount", String(password.spinCount))] + attributes(password.parameters) + [
                ("encryptedVerifierHashInput", base64(password.encryptedVerifierInput)),
                ("encryptedVerifierHashValue", base64(password.encryptedVerifierHash)),
                ("encryptedKeyValue", base64(password.encryptedPackageKey)),
            ]
        let integrity = [
            ("encryptedHmacKey", base64(descriptor.integrity.encryptedKey)),
            ("encryptedHmacValue", base64(descriptor.integrity.encryptedValue)),
        ]
        let root = [
            ("xmlns", Namespace.encryption), ("xmlns:p", Namespace.password), ("xmlns:c", Namespace.certificate),
        ]
        let xml =
            #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\r\n"
            + "<encryption\(text(root))>"
            + "<keyData\(text(attributes(descriptor.keyData)))/>"
            + "<dataIntegrity\(text(integrity))/>"
            + "<keyEncryptors><keyEncryptor\(text([("uri", Namespace.password)]))>"
            + "<p:encryptedKey\(text(passwordKey))/>"
            + "</keyEncryptor></keyEncryptors></encryption>"
        return Array(xml.utf8)
    }

    private static func attributes(_ parameters: AgileParameters) -> [(String, String)] {
        [
            ("saltSize", String(parameters.salt.count)), ("blockSize", String(AESCipher.blockBytes)),
            ("keyBits", String(parameters.keyBits)), ("hashSize", String(parameters.hash.byteCount)),
            ("cipherAlgorithm", cipher), ("cipherChaining", chaining),
            ("hashAlgorithm", parameters.hash.rawValue), ("saltValue", base64(parameters.salt)),
        ]
    }

    private static func text(_ attributes: [(String, String)]) -> String {
        attributes.map { #" \#($0)="\#($1)""# }.joined()
    }

    private static func base64(_ bytes: [UInt8]) -> String { Data(bytes).base64EncodedString() }

    /// Reads the element. The bytes come from a file, so anything but plain UTF-8 XML without a document type is
    /// refused before the parser sees it.
    static func decode(_ bytes: [UInt8]) throws(OfficeCryptoError) -> AgileDescriptor {
        guard isPlain(bytes) else { throw .damaged }
        let elements = AgileXMLElements()
        let parser = XMLParser(data: Data(bytes))
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = elements
        guard parser.parse(), !elements.isBroken else { throw .damaged }
        return try descriptor(elements)
    }

    /// UTF-8 without NUL bytes (UTF-16 would hide markup from the search), not declared as anything else, and with no
    /// `<!DOCTYPE` or `<!ENTITY` in any case.
    private static func isPlain(_ bytes: [UInt8]) -> Bool {
        guard !bytes.contains(0), let text = String(bytes: bytes, encoding: .utf8)?.lowercased() else { return false }
        guard !text.contains("<!doctype"), !text.contains("<!entity") else { return false }
        guard let end = text.range(of: "?>"), let declared = text[..<end.lowerBound].range(of: "encoding") else {
            return true
        }
        return text[declared.upperBound..<end.lowerBound].contains("utf-8")
    }

    private static func descriptor(_ elements: AgileXMLElements) throws(OfficeCryptoError) -> AgileDescriptor {
        guard let keyData = elements.keyData else { throw .damaged }
        guard let passwordKey = elements.passwordKey else {
            throw elements.hasCertificateKey ? .certificateOnly : .damaged
        }
        guard let integrity = elements.integrity else { throw .damaged }

        let package = try keyData.parameters()
        let parameters = try passwordKey.parameters()
        let spins = try passwordKey.number("spinCount")
        guard spins <= OfficeLimits.maximumSpins else { throw .unsupported }
        return AgileDescriptor(
            keyData: package,
            integrity: AgileIntegrity(
                // Writers differ on this key's length, so any but none will do.
                encryptedKey: try integrity.cipherText("encryptedHmacKey", of: 1),
                encryptedValue: try integrity.cipherText("encryptedHmacValue", of: package.hash.byteCount)),
            password: AgilePasswordEncryptor(
                spinCount: spins, parameters: parameters,
                encryptedVerifierInput: try passwordKey.cipherText(
                    "encryptedVerifierHashInput", of: parameters.salt.count),
                encryptedVerifierHash: try passwordKey.cipherText(
                    "encryptedVerifierHashValue", of: parameters.hash.byteCount),
                encryptedPackageKey: try passwordKey.cipherText("encryptedKeyValue", of: package.keyBytes)))
    }
}

/// One element's attributes, read with the checks each kind of value needs.
struct AgileXMLAttributes {
    let values: [String: String]

    private func text(_ name: String) throws(OfficeCryptoError) -> String {
        guard let value = values[name] else { throw .damaged }
        return value
    }

    func number(_ name: String) throws(OfficeCryptoError) -> Int {
        guard let number = Int(try text(name)), number >= 0 else { throw .damaged }
        return number
    }

    private func bytes(_ name: String) throws(OfficeCryptoError) -> [UInt8] {
        guard let data = Data(base64Encoded: try text(name)) else { throw .damaged }
        return [UInt8](data)
    }

    /// Whole blocks that hold at least `count` bytes.
    func cipherText(_ name: String, of count: Int) throws(OfficeCryptoError) -> [UInt8] {
        let bytes = try bytes(name)
        guard bytes.count.isMultiple(of: AESCipher.blockBytes), bytes.count >= count else { throw .damaged }
        return bytes
    }

    func parameters() throws(OfficeCryptoError) -> AgileParameters {
        guard try text("cipherAlgorithm") == AgileDescriptorXML.cipher,
            try text("cipherChaining") == AgileDescriptorXML.chaining,
            let hash = OfficeHash(descriptorName: try text("hashAlgorithm"))
        else { throw .unsupported }
        let keyBits = try number("keyBits")
        guard [128, 192, 256].contains(keyBits) else { throw .unsupported }
        let salt = try bytes("saltValue")
        guard try number("hashSize") == hash.byteCount, try number("blockSize") == AESCipher.blockBytes,
            try number("saltSize") == salt.count, OfficeLimits.saltBytes.contains(salt.count)
        else { throw .damaged }
        return AgileParameters(salt: salt, keyBits: keyBits, hash: hash)
    }
}

/// Collects the elements that matter. Any declaration a document type could bring stops the parser.
private final class AgileXMLElements: NSObject, XMLParserDelegate {
    private(set) var keyData: AgileXMLAttributes?
    private(set) var integrity: AgileXMLAttributes?
    /// The first password encryptor; a file needs only one.
    private(set) var passwordKey: AgileXMLAttributes?
    private(set) var hasCertificateKey = false
    /// The root is something else, an element that must be alone came twice, or a declaration was found.
    private(set) var isBroken = false
    private var hasRoot = false

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        let found = AgileXMLAttributes(values: attributes)
        switch (namespaceURI, name) {
        case (AgileDescriptorXML.Namespace.encryption, "encryption") where !hasRoot: hasRoot = true
        case _ where !hasRoot: refuse(parser)
        case (AgileDescriptorXML.Namespace.encryption, "keyData"):
            keyData == nil ? keyData = found : refuse(parser)
        case (AgileDescriptorXML.Namespace.encryption, "dataIntegrity"):
            integrity == nil ? integrity = found : refuse(parser)
        case (AgileDescriptorXML.Namespace.password, "encryptedKey"): passwordKey = passwordKey ?? found
        case (AgileDescriptorXML.Namespace.certificate, "encryptedKey"): hasCertificateKey = true
        default: break
        }
    }

    private func refuse(_ parser: XMLParser) {
        isBroken = true
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        refuse(parser)
    }

    func parser(
        _ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?
    ) {
        refuse(parser)
    }

    func parser(
        _ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?,
        systemID: String?, notationName: String?
    ) {
        refuse(parser)
    }

    func parser(_ parser: XMLParser, foundElementDeclarationWithName elementName: String, model: String) {
        refuse(parser)
    }
}
