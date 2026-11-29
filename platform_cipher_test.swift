import Foundation

@main
struct PlatformCipherTest {
    private static func bytes(_ hex: String) -> Data {
        let characters = Array(hex.filter { !$0.isWhitespace })
        return Data(stride(from: 0, to: characters.count, by: 2).map { index in
            UInt8(String(characters[index...index + 1]), radix: 16)!
        })
    }

    static func main() throws {
        // NIST SP 800-38A, F.5.1.
        let key = bytes("2b7e151628aed2a6abf7158809cf4f3c")
        let counter = bytes("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")
        let plaintext = bytes("""
            6bc1bee22e409f96e93d7e117393172a
            ae2d8a571e03ac9c9eb76fac45af8e51
            30c81c46a35ce411e5fbc1191a0a52ef
            f69f2445df4f9b17ad2b417be66c3710
            """)
        let ciphertext = bytes("""
            874d6191b620e3261bef6864990db6ce
            9806f66b7970fdff8617187bb9fffdff
            5ae4df3edbd5d35e5b4f09020db03eab
            1e031dda2fbe03d1792170a0f3009cee
            """)
        for length in [0, 1, 15, 16, 17, 33, 64] {
            let encrypted = try MIWBTAESCTR.encrypt(Data(plaintext.prefix(length)), key: key, initialCounter: counter)
            precondition(encrypted == ciphertext.prefix(length), "Unexpected AES-CTR output at \(length) bytes")
        }
        print("Platform AES-CTR matches the NIST vector for complete and partial blocks")
    }
}
