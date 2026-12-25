import CryptoKit
import Foundation

/// Ids, the pairing commitment and code, and the Noise session of Cloud Computer. See
/// `d1v-cli/docs/local-daemon/remote-control.md` sections 1 and 3; `remote-vectors.json` holds
/// what this and the computer's implementation must both produce.
public enum RemoteCrypto {
    /// `host_id` / `device_id`: the first 32 hex characters of SHA-256(public key).
    public static func id(ofPublicKey key: Data) -> String {
        String(hex(Data(SHA256.hash(data: key))).prefix(32))
    }

    public static func commit(deviceKey: Data, deviceNonce: Data) -> Data {
        hash([Data("d1v-commit-v1".utf8), deviceKey, deviceNonce])
    }

    /// The six digits both screens show.
    public static func code(deviceKey: Data, hostKey: Data, deviceNonce: Data, hostNonce: Data) -> String {
        let digest = hash([Data("d1v-code-v1".utf8), deviceKey, hostKey, deviceNonce, hostNonce])
        let number = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return String(format: "%06u", number % 1_000_000)
    }

    /// "601963" shown as "601 963".
    public static func formatted(code: String) -> String {
        code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
    }

    static func prologue(hostId: String, deviceId: String) -> Data {
        Data("d1v-remote-v1|\(hostId)|\(deviceId)".utf8)
    }

    static func randomKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func hash(_ parts: [Data]) -> Data {
        var hasher = SHA256()
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }
}

// MARK: - Noise (revision 34)

enum NoiseError: Error, Equatable {
    case badKey
    /// The other side's key made an all-zero Diffie-Hellman output.
    case zeroSharedSecret
    case badMessage
    case outOfOrder
    case messageTooLong
    case nonceExhausted
}

enum Noise {
    static let protocolName = "Noise_KK_25519_ChaChaPoly_SHA256"
    static let maxMessage = 65535
    static let tagLength = 16

    static func publicKey(_ raw: Data) throws -> Curve25519.KeyAgreement.PublicKey {
        guard raw.count == 32, let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw) else { throw NoiseError.badKey }
        return key
    }

    static func dh(_ mine: Curve25519.KeyAgreement.PrivateKey, _ theirs: Curve25519.KeyAgreement.PublicKey) throws -> Data {
        guard let secret = try? mine.sharedSecretFromKeyAgreement(with: theirs) else { throw NoiseError.zeroSharedSecret }
        let bytes = secret.withUnsafeBytes { Data($0) }
        guard bytes.contains(where: { $0 != 0 }) else { throw NoiseError.zeroSharedSecret }
        return bytes
    }

    /// HKDF with two outputs, as Noise defines it.
    static func hkdf(chainingKey: Data, input: Data) -> (Data, Data) {
        func hmac(_ key: Data, _ data: Data) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
        }
        let temp = hmac(chainingKey, input)
        let first = hmac(temp, Data([1]))
        return (first, hmac(temp, first + Data([2])))
    }
}

/// `CipherState`: a key and its message counter. A failed decryption leaves the counter alone.
struct NoiseCipher {
    private let key: SymmetricKey
    private(set) var counter: UInt64 = 0

    init(key: Data) {
        self.key = SymmetricKey(data: key)
    }

    /// 4 zero bytes, then the counter, little endian.
    static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.littleEndian) { bytes.append(contentsOf: $0) }
        return try! ChaChaPoly.Nonce(data: bytes) // always 12 bytes
    }

    mutating func encrypt(_ plaintext: Data, ad: Data = Data()) throws -> Data {
        guard counter < UInt64.max else { throw NoiseError.nonceExhausted }
        guard plaintext.count <= Noise.maxMessage - Noise.tagLength else { throw NoiseError.messageTooLong }
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: Self.nonce(counter), authenticating: ad)
        counter += 1
        return box.ciphertext + box.tag
    }

    mutating func decrypt(_ message: Data, ad: Data = Data()) throws -> Data {
        guard counter < UInt64.max else { throw NoiseError.nonceExhausted }
        guard message.count >= Noise.tagLength, message.count <= Noise.maxMessage else { throw NoiseError.badMessage }
        do {
            let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(counter), ciphertext: message.dropLast(Noise.tagLength),
                                               tag: message.suffix(Noise.tagLength))
            let plaintext = try ChaChaPoly.open(box, using: key, authenticating: ad)
            counter += 1
            return plaintext
        } catch {
            throw NoiseError.badMessage
        }
    }
}

/// `SymmetricState`.
struct NoiseSymmetricState {
    private(set) var chainingKey: Data
    private(set) var h: Data
    private var cipher: NoiseCipher?

    init(protocolName: String) {
        let name = Data(protocolName.utf8)
        h = name.count <= 32 ? name + Data(count: 32 - name.count) : RemoteCrypto.hash([name])
        chainingKey = h
    }

    mutating func mixHash(_ data: Data) {
        h = RemoteCrypto.hash([h, data])
    }

    mutating func mixKey(_ input: Data) {
        let (ck, k) = Noise.hkdf(chainingKey: chainingKey, input: input)
        chainingKey = ck
        cipher = NoiseCipher(key: k)
    }

    mutating func encryptAndHash(_ plaintext: Data) throws -> Data {
        let out = try cipher?.encrypt(plaintext, ad: h) ?? plaintext
        mixHash(out)
        return out
    }

    mutating func decryptAndHash(_ data: Data) throws -> Data {
        let out = try cipher?.decrypt(data, ad: h) ?? data
        mixHash(data)
        return out
    }

    func split() -> (NoiseCipher, NoiseCipher) {
        let (first, second) = Noise.hkdf(chainingKey: chainingKey, input: Data())
        return (NoiseCipher(key: first), NoiseCipher(key: second))
    }
}

/// `HandshakeState` for the KK pattern:
/// pre-messages `-> s`, `<- s`; then `-> e, es, ss` and `<- e, ee, se`.
struct NoiseKKHandshake {
    enum Role { case initiator, responder }

    private let role: Role
    private let localStatic: Curve25519.KeyAgreement.PrivateKey
    private let remoteStatic: Curve25519.KeyAgreement.PublicKey
    private var localEphemeral: Curve25519.KeyAgreement.PrivateKey?
    private var remoteEphemeral: Curve25519.KeyAgreement.PublicKey?
    private var symmetric = NoiseSymmetricState(protocolName: Noise.protocolName)
    private let fixedEphemeral: Curve25519.KeyAgreement.PrivateKey?
    /// Messages processed: 0, 1 or 2.
    private var step = 0

    /// `testEphemeral` is for test vectors only; a real handshake draws its own.
    init(role: Role, localStatic: Curve25519.KeyAgreement.PrivateKey, remoteStatic: Data, prologue: Data,
         testEphemeral: Curve25519.KeyAgreement.PrivateKey? = nil) throws {
        self.role = role
        self.localStatic = localStatic
        self.remoteStatic = try Noise.publicKey(remoteStatic)
        fixedEphemeral = testEphemeral
        symmetric.mixHash(prologue)
        let mine = localStatic.publicKey.rawRepresentation
        symmetric.mixHash(role == .initiator ? mine : remoteStatic)
        symmetric.mixHash(role == .initiator ? remoteStatic : mine)
    }

    mutating func writeMessage(_ payload: Data = Data()) throws -> Data {
        guard step == (role == .initiator ? 0 : 1) else { throw NoiseError.outOfOrder }
        let e = fixedEphemeral ?? Curve25519.KeyAgreement.PrivateKey()
        localEphemeral = e
        let ePublic = e.publicKey.rawRepresentation
        symmetric.mixHash(ePublic)
        try mixTokens()
        let message = ePublic + (try symmetric.encryptAndHash(payload))
        guard message.count <= Noise.maxMessage else { throw NoiseError.messageTooLong }
        step += 1
        return message
    }

    mutating func readMessage(_ message: Data) throws -> Data {
        guard step == (role == .initiator ? 1 : 0) else { throw NoiseError.outOfOrder }
        guard message.count >= 32, message.count <= Noise.maxMessage else { throw NoiseError.badMessage }
        let message = Data(message)
        let ePublic = Data(message.prefix(32))
        remoteEphemeral = try Noise.publicKey(ePublic)
        symmetric.mixHash(ePublic)
        try mixTokens()
        let payload = try symmetric.decryptAndHash(Data(message.dropFirst(32)))
        step += 1
        return payload
    }

    /// The DH tokens of the message at `step`: `es, ss` for the first, `ee, se` for the second.
    private mutating func mixTokens() throws {
        let initiator = role == .initiator
        if step == 0 {
            guard let e = initiator ? localEphemeral?.publicKey : remoteEphemeral else { throw NoiseError.outOfOrder }
            // es: the initiator's ephemeral with the responder's static key.
            symmetric.mixKey(initiator ? try Noise.dh(localEphemeral!, remoteStatic) : try Noise.dh(localStatic, e))
            symmetric.mixKey(try Noise.dh(localStatic, remoteStatic))
        } else {
            guard let mine = localEphemeral, let theirs = remoteEphemeral else { throw NoiseError.outOfOrder }
            symmetric.mixKey(try Noise.dh(mine, theirs)) // ee
            // se: the initiator's static with the responder's ephemeral key.
            symmetric.mixKey(initiator ? try Noise.dh(localStatic, theirs) : try Noise.dh(mine, remoteStatic))
        }
    }

    /// The transport ciphers, once both messages are through.
    func split() throws -> (send: NoiseCipher, receive: NoiseCipher) {
        guard step == 2 else { throw NoiseError.outOfOrder }
        let (first, second) = symmetric.split()
        return role == .initiator ? (first, second) : (second, first)
    }
}
