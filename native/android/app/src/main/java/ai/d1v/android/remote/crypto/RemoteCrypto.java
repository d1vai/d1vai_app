package ai.d1v.android.remote.crypto;

import com.southernstorm.noise.protocol.CipherStatePair;
import com.southernstorm.noise.protocol.DHState;
import com.southernstorm.noise.protocol.HandshakeState;
import com.southernstorm.noise.protocol.Noise;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.InvalidKeyException;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;
import java.util.Locale;

/** D1V's v1 pairing format and initiator-side adapter for the established Noise implementation. */
public final class RemoteCrypto {
    static final String PROTOCOL = "Noise_KK_25519_ChaChaPoly_SHA256";
    private static final byte[] EMPTY = new byte[0];
    private static final int KEY_BYTES = 32;
    private static final int TAG_BYTES = 16;

    private RemoteCrypto() {}

    public static byte[] newPrivateKey() throws NoSuchAlgorithmException {
        DHState dh = Noise.createDH("25519");
        try {
            dh.generateKeyPair();
            byte[] key = new byte[KEY_BYTES];
            dh.getPrivateKey(key, 0);
            return key;
        } finally { dh.destroy(); }
    }

    public static byte[] publicKey(byte[] rawPrivate) throws NoSuchAlgorithmException {
        check32(rawPrivate);
        DHState dh = Noise.createDH("25519");
        try {
            dh.setPrivateKey(rawPrivate, 0);
            byte[] key = new byte[KEY_BYTES];
            dh.getPublicKey(key, 0);
            return key;
        } finally { dh.destroy(); }
    }

    public static byte[] randomNonce() {
        byte[] nonce = new byte[KEY_BYTES];
        Noise.random(nonce);
        return nonce;
    }

    public static String id(byte[] publicKey) {
        check32(publicKey);
        byte[] bytes = digest("", publicKey);
        char[] digits = "0123456789abcdef".toCharArray();
        char[] id = new char[32];
        for (int i = 0; i < 16; i++) {
            id[2*i] = digits[(bytes[i] & 255) >>> 4];
            id[2*i+1] = digits[bytes[i] & 15];
        }
        return new String(id);
    }

    public static byte[] commit(byte[] devicePublic, byte[] deviceNonce) {
        check32(devicePublic); check32(deviceNonce);
        return digest("d1v-commit-v1", devicePublic, deviceNonce);
    }

    public static String code(byte[] devicePublic, byte[] hostPublic, byte[] deviceNonce, byte[] hostNonce) {
        check32(devicePublic); check32(hostPublic); check32(deviceNonce); check32(hostNonce);
        byte[] bytes = digest("d1v-code-v1", devicePublic, hostPublic, deviceNonce, hostNonce);
        long number = 0;
        for (int i = 0; i < 4; i++) number = (number << 8) | (bytes[i] & 255);
        return String.format(Locale.ROOT, "%06d", number % 1_000_000L);
    }

    private static byte[] digest(String prefix, byte[]... parts) {
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            digest.update(prefix.getBytes(StandardCharsets.UTF_8));
            for (byte[] part : parts) digest.update(part);
            return digest.digest();
        } catch (NoSuchAlgorithmException e) { throw new IllegalStateException("SHA-256 required", e); }
    }

    private static void check32(byte[] key) {
        if (key == null || key.length != KEY_BYTES) throw new IllegalArgumentException("Expected 32 bytes");
    }

    // Per RFC 7748, reject a non-contributory public key. Do this for both peer inputs
    // before handing the frame to the Noise library; the pairing ID alone is not validation.
    private static void checkPeer(DHState local, byte[] publicKey) throws GeneralSecurityException {
        DHState peer = Noise.createDH("25519");
        byte[] shared = new byte[KEY_BYTES];
        try {
            peer.setPublicKey(publicKey, 0);
            local.calculate(shared, 0, peer);
            int any = 0;
            for (byte b : shared) any |= b;
            if (any == 0) throw new InvalidKeyException("Unusable peer key");
        } finally {
            Arrays.fill(shared, (byte) 0);
            peer.destroy();
        }
    }

    public static Handshake initiator(byte[] devicePrivate, byte[] hostPublic, String hostId, String deviceId)
            throws GeneralSecurityException {
        check32(devicePrivate); check32(hostPublic);
        if (!id(hostPublic).equals(hostId) || !id(publicKey(devicePrivate)).equals(deviceId))
            throw new InvalidKeyException("Paired device identity does not match");
        HandshakeState state = new HandshakeState(PROTOCOL, HandshakeState.INITIATOR);
        try {
            state.getLocalKeyPair().setPrivateKey(devicePrivate, 0);
            checkPeer(state.getLocalKeyPair(), hostPublic);
            state.getRemotePublicKey().setPublicKey(hostPublic, 0);
            byte[] bytes = ("d1v-remote-v1|" + hostId + "|" + deviceId).getBytes(StandardCharsets.UTF_8);
            state.setPrologue(bytes, 0, bytes.length);
            state.start();
            return new Handshake(state);
        } catch (RuntimeException | GeneralSecurityException e) { state.destroy(); throw e; }
    }

    public static final class Handshake implements AutoCloseable {
        private HandshakeState state;
        Handshake(HandshakeState startedState) { state = startedState; }

        public synchronized byte[] firstMessage() throws GeneralSecurityException {
            if (state == null || state.getAction() != HandshakeState.WRITE_MESSAGE)
                throw new IllegalStateException("Handshake is not ready to send");
            try {
                byte[] out = new byte[KEY_BYTES + TAG_BYTES];
                int n = state.writeMessage(out, 0, EMPTY, 0, 0);
                if (n != out.length) throw new GeneralSecurityException("Invalid handshake");
                return out;
            } catch (GeneralSecurityException | RuntimeException e) { close(); throw e; }
        }

        public synchronized Session finish(byte[] reply) throws GeneralSecurityException {
            if (state == null || state.getAction() != HandshakeState.READ_MESSAGE)
                throw new IllegalStateException("Handshake is not ready to receive");
            try {
                // Both handshake messages in the daemon's v1 format have an empty payload.
                if (reply == null || reply.length != KEY_BYTES + TAG_BYTES)
                    throw new GeneralSecurityException("Invalid handshake length");
                checkPeer(state.getLocalKeyPair(), Arrays.copyOf(reply, KEY_BYTES));
                if (state.readMessage(reply, 0, reply.length, EMPTY, 0) != 0 ||
                    state.getAction() != HandshakeState.SPLIT)
                    throw new GeneralSecurityException("Incomplete Noise handshake");
                return new Session(state.split());
            } finally { close(); }
        }

        @Override public synchronized void close() {
            if (state != null) { state.destroy(); state = null; }
        }
    }

    /** One session per connection. The caller must also serialize writes to the WebSocket. */
    public static final class Session implements AutoCloseable {
        private CipherStatePair pair;
        Session(CipherStatePair pair) { this.pair = pair; }

        public synchronized byte[] encrypt(byte[] plain) throws GeneralSecurityException {
            if (pair == null) throw new IllegalStateException("Closed session");
            if (plain.length > Noise.MAX_PACKET_LEN - TAG_BYTES)
                throw new IllegalArgumentException("Frame exceeds Noise packet limit");
            byte[] out = new byte[plain.length + TAG_BYTES];
            try {
                int n = pair.getSender().encryptWithAd(null, plain, 0, out, 0, plain.length);
                if (n != out.length) throw new GeneralSecurityException("Invalid frame");
                return out;
            } catch (GeneralSecurityException | RuntimeException e) { close(); throw e; }
        }

        public synchronized byte[] decrypt(byte[] frame) throws GeneralSecurityException {
            if (pair == null) throw new IllegalStateException("Closed session");
            try {
                if (frame.length < TAG_BYTES || frame.length > Noise.MAX_PACKET_LEN)
                    throw new GeneralSecurityException("Invalid Noise frame length");
                byte[] out = new byte[frame.length - TAG_BYTES];
                int n = pair.getReceiver().decryptWithAd(null, frame, 0, out, 0, frame.length);
                if (n != out.length) throw new GeneralSecurityException("Invalid frame");
                return out;
            } catch (GeneralSecurityException | RuntimeException e) { close(); throw e; }
        }

        @Override public synchronized void close() {
            if (pair != null) { pair.destroy(); pair = null; }
        }
    }
}
