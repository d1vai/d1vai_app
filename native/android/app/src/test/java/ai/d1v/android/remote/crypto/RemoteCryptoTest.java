package ai.d1v.android.remote.crypto;

import com.southernstorm.noise.protocol.HandshakeState;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.InvalidKeyException;
import java.util.Base64;
import org.junit.Test;
import static org.junit.Assert.*;

/**
 * Public interoperability vectors copied from apple/D1VTests/remote-vectors.json, shared
 * with d1v-cli. No account, production key, relay or writable device is used.
 */
public class RemoteCryptoTest {
    private static byte[] b(String data) { return Base64.getDecoder().decode(data); }
    private static byte[] dev() { return b("QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl8="); }
    private static byte[] host() { return b("Z13VdO13iTELPS52gfN5C0ZsdzsVIf7PNld5WDcepS8="); }
    private static final String H = "16786d4e5ef744112f1ac45c977dffe5";
    private static final String D = "67ca2ffd6fe9efab3d76e37c34990a5a";
    private static final byte[] FIRST = b("ST6C/HRGSlkmiBdiPSBTxeuOLMSpiLT+4XnsawENUx2b6Tpm/0MWuDRQRl3iSIMP");
    private static final byte[] SECOND = b("YFpyXSpK3+6xop4X7dYhwbdZPujNvESsbEq24vgF0jxIlFFPsAcaL+dbcfzBDMpS");

    @Test public void pairingMatchesDaemon() throws Exception {
        byte[] device = b("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="), host = b("ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8=");
        byte[] dn = b("AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="), hn = b("AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=");
        assertEquals("630dcd2966c4336691125448bbb25b4f", RemoteCrypto.id(device));
        assertEquals("601963", RemoteCrypto.code(device, host, dn, hn));
        byte[] commit = new byte[32];
        String hex = "5a9842006a4354c15b1c89d747ba52e018b197eec6c3a3f5ab3d6106b566e631";
        for (int i=0; i<32; i++) commit[i]=(byte)Integer.parseInt(hex.substring(i*2,i*2+2),16);
        assertArrayEquals(commit, RemoteCrypto.commit(device, dn));
        assertArrayEquals(b("eaYx7t4b+cmPEgMs3q3Q56B5OY/HhriMyEbsia+FpRo="), RemoteCrypto.publicKey(dev()));
    }

    // Test-only fixture: never select or inject an ephemeral into the production factory.
    private static RemoteCrypto.Handshake fixture() throws Exception {
        HandshakeState state = new HandshakeState(RemoteCrypto.PROTOCOL, HandshakeState.INITIATOR);
        state.getLocalKeyPair().setPrivateKey(dev(), 0);
        state.getRemotePublicKey().setPublicKey(host(), 0);
        state.getFixedEphemeralKey().setPrivateKey(b("gIGCg4SFhoeIiYqLjI2Oj5CRkpOUlZaXmJmam5ydnp8="), 0);
        byte[] prologue = "d1v-remote-v1|16786d4e5ef744112f1ac45c977dffe5|67ca2ffd6fe9efab3d76e37c34990a5a".getBytes(StandardCharsets.UTF_8);
        state.setPrologue(prologue, 0, prologue.length);
        state.start();
        return new RemoteCrypto.Handshake(state);
    }

    @Test public void knownHandshakeAndOrderedFramesMatchTheDaemon() throws Exception {
        try (RemoteCrypto.Handshake h = fixture()) {
            assertArrayEquals(FIRST, h.firstMessage());
            try (RemoteCrypto.Session session = h.finish(SECOND)) {
                assertArrayEquals(b("CXdBLEDy6nhp5tXrfEE/l8RIZ0Jpg9xUD/K965l7v6Vgba4lkpIWFEbNsjgFo8yDUKIsNAjC++ieX3GQqiCVhFJYpvBkK7cU7WFDFa/JeLlM4V1EJG4ljd7yDPJlvTv/PKhzumhIC8fBu6LOwGxe7YCYT/cgpw=="),
                    session.encrypt(b("eyJqc29ucnBjIjoiMi4wIiwiaWQiOjEsIm1ldGhvZCI6ImhlbGxvIiwicGFyYW1zIjp7InByb3RvY29sIjoxLCJjbGllbnQiOiJpb3MiLCJjbGllbnRfdmVyc2lvbiI6IjEifX0K")));
                assertArrayEquals(b("eyJqc29ucnBjIjoiMi4wIiwiaWQiOjEsInJlc3VsdCI6e319Cg=="),
                    session.decrypt(b("M8MJMtjcAW/ziXjdJRKTucfZtAJv8yePGn3vIgWF02ZA3+TSjsTClLS//AT9w/ubyYY0Erk=")));
                assertArrayEquals(b("eyJqc29ucnBjIjoiMi4wIiwibWV0aG9kIjoic2Vzc2lvbi5jaGFuZ2VkIg=="),
                    session.decrypt(b("FsGvY8JGCI5gfNc4GU4Az+wMMwrJ3ia59vT6jN2hgmlf+vlq/plKjUr9APK6UjGsU83u57C+1oDTMGs=")));
                assertArrayEquals(b("bdSIbApuhPAPaao25eY8RtINdi838Idr7FimjY7onCQGctXjPzAVQkToW/Gg1qJgejlAhELt+EG1fW9v+yl/1w=="),
                    session.encrypt(b("eyJqc29ucnBjIjoiMi4wIiwiaWQiOjIsIm1ldGhvZCI6InJlbW90ZS5zZWxmIn0K")));
                assertArrayEquals(b("LCJwYXJhbXMiOnt9fQo="),
                    session.decrypt(b("xUxO9vbcyiAP1CTnaX/+GLpWwupDy9tXZqo1vORJ")));
            }
        }
    }

    @Test public void pinChecksAndEmptyKeysFailClosed() throws Exception {
        assertThrows(InvalidKeyException.class, () -> RemoteCrypto.initiator(dev(), host(), D, D));
        assertThrows(InvalidKeyException.class, () -> RemoteCrypto.initiator(dev(), host(), H, H));
        byte[] zero = new byte[32];
        assertThrows(GeneralSecurityException.class,
            () -> RemoteCrypto.initiator(dev(), zero, RemoteCrypto.id(zero), D));
        try (RemoteCrypto.Handshake h = RemoteCrypto.initiator(dev(), host(), H, D)) {
            assertEquals(48, h.firstMessage().length);
            assertThrows(GeneralSecurityException.class, () -> h.finish(new byte[48]));
        }
    }

    @Test public void badFrameEndsSession() throws Exception {
        try (RemoteCrypto.Handshake h = fixture()) {
            h.firstMessage();
            try (RemoteCrypto.Session session = h.finish(SECOND)) {
                byte[] frame = b("M8MJMtjcAW/ziXjdJRKTucfZtAJv8yePGn3vIgWF02ZA3+TSjsTClLS//AT9w/ubyYY0Erk=");
                frame[frame.length - 1] ^= 1;
                assertThrows(GeneralSecurityException.class, () -> session.decrypt(frame));
                assertThrows(IllegalStateException.class, () -> session.encrypt(new byte[0]));
            }
        }
    }

    @Test public void freshIdentityCanConnectToFreshReferenceResponder() throws Exception {
        byte[] device = RemoteCrypto.newPrivateKey(), computer = RemoteCrypto.newPrivateKey();
        byte[] dp = RemoteCrypto.publicKey(device), cp = RemoteCrypto.publicKey(computer);
        String hid = RemoteCrypto.id(cp), did = RemoteCrypto.id(dp);
        HandshakeState responder = new HandshakeState(RemoteCrypto.PROTOCOL, HandshakeState.RESPONDER);
        try (RemoteCrypto.Handshake hello = RemoteCrypto.initiator(device, cp, hid, did)) {
            responder.getLocalKeyPair().setPrivateKey(computer,0);
            responder.getRemotePublicKey().setPublicKey(dp,0);
            byte[] context = ("d1v-remote-v1|" + hid + "|" + did).getBytes(StandardCharsets.UTF_8);
            responder.setPrologue(context,0,context.length);
            responder.start();
            byte[] first = hello.firstMessage(), empty = new byte[0], reply = new byte[48];
            assertEquals(0, responder.readMessage(first,0,first.length,empty,0));
            assertEquals(48,responder.writeMessage(reply,0,empty,0,0));
            try (RemoteCrypto.Session phone = hello.finish(reply)) {
                com.southernstorm.noise.protocol.CipherStatePair other = responder.split();
                try {
                    byte[] encrypted = phone.encrypt(new byte[]{42});
                    byte[] plain = new byte[1];
                    assertEquals(1,other.getReceiver().decryptWithAd(null,encrypted,0,plain,0,encrypted.length));
                    assertArrayEquals(new byte[]{42},plain);
                } finally { other.destroy(); }
            }
        } finally { responder.destroy(); }
    }
}
