import CommonCrypto
import Foundation

enum MIWBTAESCTRError: Error {
    case invalidKeyLength
    case invalidCounterLength
    case cryptorUnavailable
    case unexpectedOutput
}

enum MIWBTAESCTR {
    static func encrypt(_ plaintext: Data, key: Data, initialCounter: Data) throws -> Data {
        guard key.count == kCCKeySizeAES128 else { throw MIWBTAESCTRError.invalidKeyLength }
        guard initialCounter.count == kCCBlockSizeAES128 else { throw MIWBTAESCTRError.invalidCounterLength }
        guard !plaintext.isEmpty else { return Data() }

        var cryptor: CCCryptorRef?
        let created = key.withUnsafeBytes { keyBytes in
            initialCounter.withUnsafeBytes { counter in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding), counter.baseAddress, keyBytes.baseAddress, key.count,
                    nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor
                )
            }
        }
        guard created == kCCSuccess, let cryptor else { throw MIWBTAESCTRError.cryptorUnavailable }
        defer { CCCryptorRelease(cryptor) }

        let length = plaintext.count
        var output = Data(count: length)
        var written = 0
        let updated = output.withUnsafeMutableBytes { destination in
            plaintext.withUnsafeBytes { source in
                CCCryptorUpdate(cryptor, source.baseAddress, length, destination.baseAddress, length, &written)
            }
        }
        guard updated == kCCSuccess, written == length else { throw MIWBTAESCTRError.unexpectedOutput }
        return output
    }
}
