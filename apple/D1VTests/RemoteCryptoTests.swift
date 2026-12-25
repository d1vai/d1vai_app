import CryptoKit
import XCTest
@testable import D1V

/// `remote-vectors.json` is a copy of `d1v-cli/docs/local-daemon/remote-vectors.json`.
final class RemoteCryptoTests: XCTestCase {
    private struct Vectors: Decodable {
        struct Pairing: Decodable {
            var device_key, host_key, device_nonce, host_nonce, commit, code, device_id: String
        }
        struct Session: Decodable {
            struct Message: Decodable { var from, plaintext, ciphertext: String }
            var initiator_static_private, initiator_static_public, responder_static_private, responder_static_public: String
            var initiator_ephemeral_private, responder_ephemeral_private, prologue, handshake_1, handshake_2: String
            var transport: [Message]
        }
        var pairing: Pairing
        var noise: Session
    }

    private func vectors() throws -> Vectors {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "remote-vectors", withExtension: "json"))
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }

    private func data(_ base64: String) throws -> Data { try XCTUnwrap(Data(base64Encoded: base64)) }

    private func key(_ base64: String) throws -> Curve25519.KeyAgreement.PrivateKey {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data(base64))
    }

    func testPairingVector() throws {
        let v = try vectors().pairing
        let device = try data(v.device_key), host = try data(v.host_key)
        let deviceNonce = try data(v.device_nonce), hostNonce = try data(v.host_nonce)
        XCTAssertEqual(RemoteCrypto.hex(RemoteCrypto.commit(deviceKey: device, deviceNonce: deviceNonce)), v.commit)
        XCTAssertEqual(RemoteCrypto.code(deviceKey: device, hostKey: host, deviceNonce: deviceNonce, hostNonce: hostNonce), v.code)
        XCTAssertEqual(RemoteCrypto.id(ofPublicKey: device), v.device_id)
        XCTAssertEqual(RemoteCrypto.formatted(code: v.code), "601 963")
    }

    private func handshakes(_ v: Vectors.Session) throws -> (NoiseKKHandshake, NoiseKKHandshake) {
        let prologue = Data(v.prologue.utf8)
        return (try NoiseKKHandshake(role: .initiator, localStatic: key(v.initiator_static_private),
                                     remoteStatic: data(v.responder_static_public), prologue: prologue,
                                     testEphemeral: key(v.initiator_ephemeral_private)),
                try NoiseKKHandshake(role: .responder, localStatic: key(v.responder_static_private),
                                     remoteStatic: data(v.initiator_static_public), prologue: prologue,
                                     testEphemeral: key(v.responder_ephemeral_private)))
    }

    func testNoiseSessionVector() throws {
        let v = try vectors().noise
        XCTAssertEqual(try key(v.initiator_static_private).publicKey.rawRepresentation, try data(v.initiator_static_public))
        var (initiator, responder) = try handshakes(v)
        let first = try initiator.writeMessage()
        XCTAssertEqual(first.base64EncodedString(), v.handshake_1)
        XCTAssertEqual(try responder.readMessage(first), Data())
        let second = try responder.writeMessage()
        XCTAssertEqual(second.base64EncodedString(), v.handshake_2)
        XCTAssertEqual(try initiator.readMessage(second), Data())
        var phone = try initiator.split()
        var computer = try responder.split()
        for message in v.transport {
            let plaintext = try data(message.plaintext)
            let ciphertext: Data
            let read: Data
            if message.from == "initiator" {
                ciphertext = try phone.send.encrypt(plaintext)
                read = try computer.receive.decrypt(ciphertext)
            } else {
                ciphertext = try computer.send.encrypt(plaintext)
                read = try phone.receive.decrypt(ciphertext)
            }
            XCTAssertEqual(ciphertext.base64EncodedString(), message.ciphertext)
            XCTAssertEqual(read, plaintext)
        }
    }

    func testTamperingIsRefused() throws {
        let v = try vectors().noise
        var (initiator, responder) = try handshakes(v)
        var first = try initiator.writeMessage()
        first[first.count - 1] ^= 1
        XCTAssertThrowsError(try responder.readMessage(first))

        (initiator, responder) = try handshakes(v)
        _ = try responder.readMessage(try initiator.writeMessage())
        var second = try responder.writeMessage()
        second[0] ^= 1
        XCTAssertThrowsError(try initiator.readMessage(second))
    }

    func testWrongKeyOrPrologueFails() throws {
        let v = try vectors().noise
        let stranger = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        for (remote, prologue) in [(stranger, v.prologue), (try data(v.responder_static_public), v.prologue + "x")] {
            var initiator = try NoiseKKHandshake(role: .initiator, localStatic: key(v.initiator_static_private),
                                                 remoteStatic: remote, prologue: Data(prologue.utf8))
            var (_, responder) = try handshakes(v)
            XCTAssertThrowsError(try responder.readMessage(try initiator.writeMessage()))
        }
    }

    func testAllZeroSharedSecretAndBadKeysAreRefused() throws {
        let mine = Curve25519.KeyAgreement.PrivateKey()
        XCTAssertThrowsError(try NoiseKKHandshake(role: .initiator, localStatic: mine, remoteStatic: Data(count: 31), prologue: Data()))
        XCTAssertThrowsError(try Noise.dh(mine, try Noise.publicKey(Data(count: 32)))) {
            XCTAssertEqual($0 as? NoiseError, .zeroSharedSecret)
        }
    }

    func testMessagesMustComeInOrder() throws {
        var sender = NoiseCipher(key: Data(repeating: 7, count: 32))
        var receiver = NoiseCipher(key: Data(repeating: 7, count: 32))
        let one = try sender.encrypt(Data("one".utf8))
        let two = try sender.encrypt(Data("two".utf8))
        XCTAssertThrowsError(try receiver.decrypt(two))
        XCTAssertEqual(receiver.counter, 0, "a failure does not use up a nonce")
        XCTAssertEqual(try receiver.decrypt(one), Data("one".utf8))
        XCTAssertThrowsError(try receiver.decrypt(one), "a replay")
        XCTAssertEqual(try receiver.decrypt(two), Data("two".utf8))
    }

    func testHandshakeOrderAndLimits() throws {
        let v = try vectors().noise
        var (initiator, responder) = try handshakes(v)
        XCTAssertThrowsError(try responder.writeMessage())
        XCTAssertThrowsError(try initiator.split())
        _ = try initiator.writeMessage()
        XCTAssertThrowsError(try initiator.writeMessage())
        var cipher = NoiseCipher(key: Data(count: 32))
        XCTAssertThrowsError(try cipher.encrypt(Data(count: Noise.maxMessage)))
    }

    func testIdentityIsKeptAndSaysWhoItIs() throws {
        let keychain = InMemoryKeychain()
        let device = RemoteDeviceInfo(name: "iPhone", platform: "ios", model: "iPhone 17")
        let first = try RemoteIdentityStore(keychain: keychain).identity(device: device)
        let second = try RemoteIdentityStore(keychain: keychain).identity(device: device)
        XCTAssertEqual(first.publicKey, second.publicKey)
        XCTAssertEqual(first.deviceId.count, 32)
    }
}
