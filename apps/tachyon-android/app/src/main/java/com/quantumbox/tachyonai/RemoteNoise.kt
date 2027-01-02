package com.quantumbox.tachyonai

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.modes.ChaCha20Poly1305
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.HKDFParameters
import org.bouncycastle.crypto.params.KeyParameter
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.bouncycastle.crypto.params.X25519PublicKeyParameters
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * The digits of a phone that comes without a QR code. See PROTOCOL.md of pi-remote.
 *
 * This phone commits to a number, and shows it only after it has the computer's. Whoever
 * stands between the two then can't make both show the same digits.
 */
internal object RemoteJoin {
    private val tag = "pi-remote-join-v1".encodeToByteArray()
    val greeting = """{"join":1}""".encodeToByteArray()

    private fun sha256(vararg parts: ByteArray): ByteArray {
        val sha = MessageDigest.getInstance("SHA-256")
        sha.update(tag)
        parts.forEach(sha::update)
        return sha.digest()
    }

    fun number() = ByteArray(32).also(SecureRandom()::nextBytes)
    fun commitment(number: ByteArray) = sha256(number)
    fun digits(hash: ByteArray, phone: ByteArray, computer: ByteArray) = sixDigits(sha256(hash, phone, computer))
}

internal fun sixDigits(hash: ByteArray) =
    (ByteBuffer.wrap(hash).int.toUInt() % 1_000_000u).toString().padStart(6, '0')

internal class RemoteNoise(
    val hash: ByteArray,
    val sending: Cipher,
    val receiving: Cipher,
) {
    val digits: String
        get() = sixDigits(hash)

    class Cipher(key: ByteArray) {
        private val secret = KeyParameter(key)
        private var counter = 0uL

        fun seal(plain: ByteArray, aad: ByteArray = byteArrayOf()) = transform(true, plain, aad)
        fun open(sealed: ByteArray, aad: ByteArray = byteArrayOf()) = transform(false, sealed, aad)

        private fun transform(encrypt: Boolean, input: ByteArray, aad: ByteArray): ByteArray {
            check(counter < ULong.MAX_VALUE)
            require(encrypt || input.size >= 16)
            val nonce = ByteBuffer.allocate(12).order(ByteOrder.LITTLE_ENDIAN).putLong(4, counter.toLong()).array()
            val aead = ChaCha20Poly1305()
            aead.init(encrypt, AEADParameters(secret, 128, nonce, aad))
            val output = ByteArray(aead.getOutputSize(input.size))
            val offset = aead.processBytes(input, 0, input.size, output, 0)
            check(offset + aead.doFinal(output, offset) == output.size)
            counter++
            return output
        }
    }

    companion object {
        fun newPrivateKey(): ByteArray = X25519PrivateKeyParameters(SecureRandom()).encoded

        fun publicKey(key: ByteArray): ByteArray {
            require(key.size == 32)
            return X25519PrivateKeyParameters(key, 0).generatePublicKey().encoded
        }

        // The phone is always the initiator. Its first payload is empty in pi-remote-v1.
        suspend fun handshake(
            privateKey: ByteArray,
            macKey: ByteArray,
            pairingSecret: ByteArray?,
            send: (ByteArray) -> Unit,
            receive: suspend () -> ByteArray,
            introduction: ByteArray,
            ephemeral: ByteArray = newPrivateKey(),
            prologue: ByteArray = "pi-remote-v1".encodeToByteArray(),
            firstPayload: ByteArray = byteArrayOf(),
            /** Sees what a Mac says while pairing, before it learns who this phone is. */
            greeted: (ByteArray) -> Unit = {},
        ): RemoteNoise {
            require(macKey.size == 32 && (pairingSecret == null || pairingSecret.size == 32))
            val phone = publicKey(privateKey)
            val e = publicKey(ephemeral)
            val state = Symmetric(if (pairingSecret == null) "KK" else "XXpsk3")
            state.mixHash(prologue)
            if (pairingSecret == null) {
                state.mixHash(phone)
                state.mixHash(macKey)
            }

            state.mixHash(e)
            if (pairingSecret != null) {
                state.mixKey(e)
            } else {
                state.agree(ephemeral, macKey)
                state.agree(privateKey, macKey)
            }
            currentCoroutineContext().ensureActive()
            send(e + state.seal(firstPayload))

            val response = receive()
            require(response.size in (if (pairingSecret == null) 48 else 96)..65_535)
            val peerEphemeral = response.copyOfRange(0, 32)
            state.mixHash(peerEphemeral)
            if (pairingSecret != null) state.mixKey(peerEphemeral)
            state.agree(ephemeral, peerEphemeral)
            if (pairingSecret == null) {
                state.agree(privateKey, peerEphemeral)
                state.open(response.copyOfRange(32, response.size))
            } else {
                // Verify the QR key before disclosing the phone's identity and label.
                val learned = state.open(response.copyOfRange(32, 80))
                require(MessageDigest.isEqual(learned, macKey)) { "登録しようとしたコンピュータと接続先が異なります。" }
                state.agree(ephemeral, macKey)
                greeted(state.open(response.copyOfRange(80, response.size)))

                val identity = state.seal(phone)
                state.agree(privateKey, peerEphemeral)
                state.mixKey(pairingSecret, includeInHash = true)
                currentCoroutineContext().ensureActive()
                send(identity + state.seal(introduction))
            }
            return state.split()
        }
    }

    private class Symmetric(pattern: String) {
        private val sha = MessageDigest.getInstance("SHA-256")
        private var hash = "Noise_${pattern}_25519_ChaChaPoly_SHA256".encodeToByteArray().let {
            if (it.size <= 32) it.copyOf(32) else sha.digest(it)
        }
        private var chaining = hash
        private lateinit var cipher: Cipher

        fun mixHash(data: ByteArray) {
            sha.update(hash)
            hash = sha.digest(data)
        }

        fun agree(privateKey: ByteArray, publicKey: ByteArray) {
            val shared = ByteArray(32)
            X25519PrivateKeyParameters(privateKey, 0).generateSecret(X25519PublicKeyParameters(publicKey, 0), shared, 0)
            mixKey(shared)
            shared.fill(0)
        }

        private fun derive(input: ByteArray) = HKDFBytesGenerator(SHA256Digest()).apply {
            init(HKDFParameters(input, chaining, byteArrayOf()))
        }

        private fun HKDFBytesGenerator.next() = ByteArray(32).also { generateBytes(it, 0, it.size) }

        fun mixKey(input: ByteArray, includeInHash: Boolean = false) {
            val keys = derive(input)
            chaining = keys.next()
            if (includeInHash) mixHash(keys.next())
            cipher = Cipher(keys.next())
        }

        fun seal(data: ByteArray) = cipher.seal(data, hash).also(::mixHash)
        fun open(data: ByteArray) = cipher.open(data, hash).also { mixHash(data) }

        fun split(): RemoteNoise {
            val keys = derive(byteArrayOf())
            return RemoteNoise(hash, Cipher(keys.next()), Cipher(keys.next()))
        }
    }
}
