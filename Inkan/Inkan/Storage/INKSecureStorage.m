#import "INKSecureStorage.h"
#import <CommonCrypto/CommonCrypto.h>
#import <Security/Security.h>

static const NSUInteger kSaltLength = 16;
static const NSUInteger kIVLength = 16;      // AES block size
static const NSUInteger kKeyLength = 32;      // AES-256
static const NSUInteger kMasterKeyLength = 32; // PBKDF2 output (master key)
static const NSUInteger kLegacyDerivedKeyLength = 64; // Old scheme: 32 enc + 32 mac split
static const NSUInteger kHMACLength = 32;     // SHA-256
static const NSUInteger kPBKDF2Iterations = 600000;

// Issue 344: 4-byte magic header of wallet files in the older file format. It lets
// decryptData: distinguish them from the legacy data before that.  If present, HMAC failure means wrong password — no
// need to fall back to the legacy 64-byte PBKDF2 scheme (saves 600K iterations).
static const uint8_t kFormatMagic[4] = { 'I', 'N', 'K', 0x01 };
static const NSUInteger kFormatMagicLength = 4;
// Encrypted with the device key: see encryptData:withDeviceKey:.
static const uint8_t kDeviceKeyMagic[4] = { 'I', 'N', 'K', 0x02 };
// One of the two files of a save: see INKRecordKind.
static const uint8_t kRecordMagic[4] = { 'I', 'N', 'K', 0x03 };

@implementation INKSecureStorage

+ (NSMutableData *)deriveKeyFromPassphrase:(NSString *)passphrase salt:(NSData *)salt {
    NSData *passphraseData = [passphrase dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *masterKey = [NSMutableData dataWithLength:kMasterKeyLength];

    CCStatus status = CCKeyDerivationPBKDF(
        kCCPBKDF2,
        passphraseData.bytes, passphraseData.length,
        salt.bytes, salt.length,
        kCCPRFHmacAlgSHA256,
        kPBKDF2Iterations,
        masterKey.mutableBytes, kMasterKeyLength
    );

    if (status != kCCSuccess) return nil;
    return masterKey;
}

// Issue 287: Derive sub-keys from master key using HMAC with domain-separation context strings.
// This prevents a single compromised key from exposing both encryption and authentication.
//   encryptionKey = HMAC-SHA256(masterKey, "encryption")
//   hmacKey       = HMAC-SHA256(masterKey, "authentication")
// With a name the two strings begin with it and a space. The formats before
// "INK\x03" have none.
+ (void)deriveSubKeysFromMaster:(NSData *)masterKey
                            for:(NSString *)name
                  encryptionKey:(NSMutableData **)outEncKey
                         macKey:(NSMutableData **)outMacKey {
    NSString *prefix = name ? [name stringByAppendingString:@" "] : @"";
    NSData *encContext = [[prefix stringByAppendingString:@"encryption"] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *macContext = [[prefix stringByAppendingString:@"authentication"] dataUsingEncoding:NSUTF8StringEncoding];

    *outEncKey = [NSMutableData dataWithLength:kKeyLength];
    *outMacKey = [NSMutableData dataWithLength:kKeyLength];

    CCHmac(kCCHmacAlgSHA256, masterKey.bytes, masterKey.length,
           encContext.bytes, encContext.length, (*outEncKey).mutableBytes);
    CCHmac(kCCHmacAlgSHA256, masterKey.bytes, masterKey.length,
           macContext.bytes, macContext.length, (*outMacKey).mutableBytes);
}

// Legacy key derivation for backwards compatibility (Issue 287).
// Old scheme: PBKDF2 -> 64 bytes, split into encKey[0:32] + macKey[32:64].
+ (NSMutableData *)deriveLegacyKeyFromPassphrase:(NSString *)passphrase salt:(NSData *)salt {
    NSData *passphraseData = [passphrase dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *derivedKey = [NSMutableData dataWithLength:kLegacyDerivedKeyLength];

    CCStatus status = CCKeyDerivationPBKDF(
        kCCPBKDF2,
        passphraseData.bytes, passphraseData.length,
        salt.bytes, salt.length,
        kCCPRFHmacAlgSHA256,
        kPBKDF2Iterations,
        derivedKey.mutableBytes, kLegacyDerivedKeyLength
    );

    if (status != kCCSuccess) return nil;
    return derivedKey;
}

+ (NSMutableData *)masterKeyFromDeviceKey:(NSString *)deviceKey salt:(NSData *)salt {
    NSData *key = [deviceKey dataUsingEncoding:NSUTF8StringEncoding];
    if (key.length == 0) return nil;
    NSMutableData *masterKey = [NSMutableData dataWithLength:kMasterKeyLength];
    CCHmac(kCCHmacAlgSHA256, key.bytes, key.length, salt.bytes, salt.length, masterKey.mutableBytes);
    return masterKey;
}

+ (NSMutableData *)randomSalt {
    NSMutableData *salt = [NSMutableData dataWithLength:kSaltLength];
    return SecRandomCopyBytes(kSecRandomDefault, kSaltLength, salt.mutableBytes) == errSecSuccess ? salt : nil;
}

+ (NSData *)encryptData:(NSData *)plaintext withDeviceKey:(NSString *)deviceKey {
    NSMutableData *salt = [self randomSalt];
    if (!salt) return nil;
    return [self encryptData:plaintext masterKey:[self masterKeyFromDeviceKey:deviceKey salt:salt]
                        salt:salt mark:kDeviceKeyMagic keysFor:nil];
}

+ (NSString *)nameOfKind:(INKRecordKind)kind {
    return kind == INKRecordWallet ? @"inkan v3 wallet" : @"inkan v3 keys";
}

+ (NSData *)encryptData:(NSData *)plaintext
                     as:(INKRecordKind)kind
              masterKey:(NSData *)masterKey
                   salt:(NSData *)salt {
    if (salt.length != kSaltLength) return nil;
    return [self encryptData:plaintext masterKey:[masterKey mutableCopy] salt:[salt mutableCopy]
                        mark:kRecordMagic keysFor:[self nameOfKind:kind]];
}

+ (NSMutableData *)decryptRecord:(NSData *)record as:(INKRecordKind)kind masterKey:(NSData *)masterKey {
    return [self openRecord:record mark:kRecordMagic keysFor:[self nameOfKind:kind] masterKey:masterKey];
}

+ (NSData *)saltOfRecord:(NSData *)record {
    if (record.length <= kFormatMagicLength + kSaltLength + kIVLength + kHMACLength ||
        memcmp(record.bytes, kRecordMagic, kFormatMagicLength) != 0) return nil;
    return [record subdataWithRange:NSMakeRange(kFormatMagicLength, kSaltLength)];
}

/// Zeroes masterKey and salt. With a name, the keys are derived for it and the
/// HMAC covers the mark too.
+ (NSData *)encryptData:(NSData *)plaintext
              masterKey:(NSMutableData *)masterKey
                   salt:(NSMutableData *)salt
                   mark:(const uint8_t *)mark
                keysFor:(NSString *)name {
    if (!masterKey) return nil;
    NSMutableData *iv = [NSMutableData dataWithLength:kIVLength];
    if (SecRandomCopyBytes(kSecRandomDefault, kIVLength, iv.mutableBytes) != errSecSuccess) {
        [self zeroData:masterKey];
        return nil;
    }

    // Domain-separated sub-keys via HMAC
    NSMutableData *encKey = nil;
    NSMutableData *macKey = nil;
    [self deriveSubKeysFromMaster:masterKey for:name encryptionKey:&encKey macKey:&macKey];

    // Encrypt with AES-256-CBC
    size_t bufferSize = plaintext.length + kCCBlockSizeAES128;
    NSMutableData *ciphertext = [NSMutableData dataWithLength:bufferSize];
    size_t bytesEncrypted = 0;

    CCCryptorStatus status = CCCrypt(
        kCCEncrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding,
        encKey.bytes, kKeyLength,
        iv.bytes,
        plaintext.bytes, plaintext.length,
        ciphertext.mutableBytes, bufferSize,
        &bytesEncrypted
    );

    if (status != kCCSuccess) {
        [self zeroData:masterKey];
        [self zeroData:encKey];
        [self zeroData:macKey];
        [self zeroData:salt];
        [self zeroData:iv];
        return nil;
    }
    ciphertext.length = bytesEncrypted;

    // Compute HMAC-SHA256 over (salt + IV + ciphertext) using separate mac key.
    // Including the salt binds it to the HMAC so salt substitution is detected directly.
    NSMutableData *hmacInput = [NSMutableData dataWithBytes:mark length:name ? kFormatMagicLength : 0];
    [hmacInput appendData:salt];
    [hmacInput appendData:iv];
    [hmacInput appendData:ciphertext];
    NSMutableData *hmac = [NSMutableData dataWithLength:kHMACLength];
    CCHmac(kCCHmacAlgSHA256, macKey.bytes, kKeyLength,
           hmacInput.bytes, hmacInput.length,
           hmac.mutableBytes);

    // Output: magic + salt + IV + HMAC + ciphertext
    // Issue 344: Prepend format magic so decryptData: can skip legacy fallback
    // on wrong password, avoiding a redundant 600K-iteration PBKDF2.
    NSMutableData *output = [NSMutableData data];
    [output appendBytes:mark length:kFormatMagicLength];
    [output appendData:salt];
    [output appendData:iv];
    [output appendData:hmac];
    [output appendData:ciphertext];

    // Zero sensitive intermediates after building output
    [self zeroData:masterKey];
    [self zeroData:encKey];
    [self zeroData:macKey];
    [self zeroData:salt];
    [self zeroData:iv];

    return output;
}

+ (NSMutableData *)decryptData:(NSData *)encrypted withPassphrase:(NSString *)passphrase {
    return [self decryptData:encrypted withPassphrase:passphrase fixedWork:NO];
}

+ (NSMutableData *)decryptData:(NSData *)encrypted
                withPassphrase:(NSString *)passphrase
                     fixedWork:(BOOL)fixedWork {
    // Issue 344: Check for new-format magic header.
    // If present, HMAC failure means wrong password — skip the legacy fallback
    // (saves 600K PBKDF2 iterations on ARMv7).
    BOOL hasNewFormatMagic = NO;
    NSData *payload = encrypted;
    if (encrypted.length >= kFormatMagicLength &&
        memcmp(encrypted.bytes, kFormatMagic, kFormatMagicLength) == 0) {
        hasNewFormatMagic = YES;
        payload = [encrypted subdataWithRange:
            NSMakeRange(kFormatMagicLength, encrypted.length - kFormatMagicLength)];
    }

    NSUInteger headerSize = kSaltLength + kIVLength + kHMACLength;
    if (payload.length < headerSize + 1) return nil;

    // Extract components as mutable copies so they can be zeroed
    NSMutableData *salt = [[payload subdataWithRange:NSMakeRange(0, kSaltLength)] mutableCopy];
    NSMutableData *iv = [[payload subdataWithRange:NSMakeRange(kSaltLength, kIVLength)] mutableCopy];
    NSData *storedHMAC = [payload subdataWithRange:NSMakeRange(kSaltLength + kIVLength, kHMACLength)];
    NSData *ciphertext = [payload subdataWithRange:NSMakeRange(headerSize, payload.length - headerSize)];

    // Build HMAC input (salt + IV + ciphertext) — same for both new and legacy paths
    NSMutableData *hmacInput = [NSMutableData dataWithData:salt];
    [hmacInput appendData:iv];
    [hmacInput appendData:ciphertext];

    // Try new scheme first: 32-byte master key -> HMAC domain-separated sub-keys
    NSMutableData *masterKey = [self deriveKeyFromPassphrase:passphrase salt:salt];
    if (!masterKey) {
        [self zeroData:salt];
        [self zeroData:iv];
        return nil;
    }
    NSMutableData *encKey = nil;
    NSMutableData *macKey = nil;
    [self deriveSubKeysFromMaster:masterKey for:nil encryptionKey:&encKey macKey:&macKey];

    // Verify HMAC with new keys
    NSMutableData *computedHMAC = [NSMutableData dataWithLength:kHMACLength];
    CCHmac(kCCHmacAlgSHA256, macKey.bytes, kKeyLength,
           hmacInput.bytes, hmacInput.length,
           computedHMAC.mutableBytes);

    BOOL hmacValid = [self constantTimeCompare:storedHMAC with:computedHMAC];

    if (!hmacValid) {
        // Issue 344: If data has new-format magic, HMAC failure = wrong password.
        // Don't waste 600K PBKDF2 iterations on the legacy scheme.
        if (hasNewFormatMagic) {
            [self zeroData:masterKey];
            [self zeroData:encKey];
            [self zeroData:macKey];
            [self zeroData:salt];
            [self zeroData:iv];
            return nil;
        }

        // Fall back to legacy scheme: PBKDF2 -> 64 bytes, split enc[0:32] + mac[32:64]
        [self zeroData:masterKey];
        [self zeroData:encKey];
        [self zeroData:macKey];

        NSMutableData *legacyKey = [self deriveLegacyKeyFromPassphrase:passphrase salt:salt];
        if (!legacyKey) {
            [self zeroData:salt];
            [self zeroData:iv];
            return nil;
        }
        encKey = [[legacyKey subdataWithRange:NSMakeRange(0, kKeyLength)] mutableCopy];
        macKey = [[legacyKey subdataWithRange:NSMakeRange(kKeyLength, kKeyLength)] mutableCopy];

        NSMutableData *legacyHMAC = [NSMutableData dataWithLength:kHMACLength];
        CCHmac(kCCHmacAlgSHA256, macKey.bytes, kKeyLength,
               hmacInput.bytes, hmacInput.length,
               legacyHMAC.mutableBytes);

        hmacValid = [self constantTimeCompare:storedHMAC with:legacyHMAC];
        // Point masterKey at legacyKey for zeroing at cleanup
        masterKey = legacyKey;

        if (!hmacValid) {
            [self zeroData:masterKey];
            [self zeroData:encKey];
            [self zeroData:macKey];
            [self zeroData:salt];
            [self zeroData:iv];
            return nil;
        }
    } else if (fixedWork && !hasNewFormatMagic) {
        // A wrong passphrase would have been tried with the legacy scheme too.
        [self zeroData:[self deriveLegacyKeyFromPassphrase:passphrase salt:salt]];
    }

    // Decrypt using enc key (from whichever scheme matched)
    NSMutableData *plaintext = [self decryptCiphertext:ciphertext encryptionKey:encKey iv:iv];
    [self zeroData:masterKey];
    [self zeroData:encKey];
    [self zeroData:macKey];
    [self zeroData:salt];
    [self zeroData:iv];
    return plaintext;
}

+ (NSMutableData *)decryptData:(NSData *)encrypted withDeviceKey:(NSString *)deviceKey {
    if (encrypted.length < kFormatMagicLength + kSaltLength) return nil;
    NSMutableData *masterKey = [self masterKeyFromDeviceKey:deviceKey
        salt:[encrypted subdataWithRange:NSMakeRange(kFormatMagicLength, kSaltLength)]];
    NSMutableData *plaintext = [self openRecord:encrypted mark:kDeviceKeyMagic keysFor:nil masterKey:masterKey];
    [self zeroData:masterKey];
    return plaintext;
}

/// Reads what encryptData:masterKey:salt:mark:keysFor: wrote with the same mark
/// and name. Leaves masterKey as it is.
+ (NSMutableData *)openRecord:(NSData *)record
                         mark:(const uint8_t *)mark
                      keysFor:(NSString *)name
                    masterKey:(NSData *)masterKey {
    NSUInteger ivStart = kFormatMagicLength + kSaltLength, macStart = ivStart + kIVLength;
    NSUInteger textStart = macStart + kHMACLength;
    if (!masterKey || record.length <= textStart || memcmp(record.bytes, mark, kFormatMagicLength) != 0) return nil;
    NSMutableData *encKey = nil;
    NSMutableData *macKey = nil;
    [self deriveSubKeysFromMaster:masterKey for:name encryptionKey:&encKey macKey:&macKey];

    NSData *ciphertext = [record subdataWithRange:NSMakeRange(textStart, record.length - textStart)];
    NSUInteger start = name ? 0 : kFormatMagicLength;
    NSMutableData *hmacInput = [[record subdataWithRange:NSMakeRange(start, macStart - start)] mutableCopy];
    [hmacInput appendData:ciphertext];
    NSMutableData *hmac = [NSMutableData dataWithLength:kHMACLength];
    CCHmac(kCCHmacAlgSHA256, macKey.bytes, kKeyLength, hmacInput.bytes, hmacInput.length, hmac.mutableBytes);

    NSMutableData *plaintext = nil;
    if ([self constantTimeCompare:[record subdataWithRange:NSMakeRange(macStart, kHMACLength)] with:hmac]) {
        plaintext = [self decryptCiphertext:ciphertext encryptionKey:encKey
                                         iv:[record subdataWithRange:NSMakeRange(ivStart, kIVLength)]];
    }
    [self zeroData:encKey];
    [self zeroData:macKey];
    return plaintext;
}

+ (NSMutableData *)decryptCiphertext:(NSData *)ciphertext encryptionKey:(NSData *)encKey iv:(NSData *)iv {
    size_t bufferSize = ciphertext.length + kCCBlockSizeAES128;
    NSMutableData *plaintext = [NSMutableData dataWithLength:bufferSize];
    size_t bytesDecrypted = 0;

    CCCryptorStatus status = CCCrypt(
        kCCDecrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding,
        encKey.bytes, kKeyLength,
        iv.bytes,
        ciphertext.bytes, ciphertext.length,
        plaintext.mutableBytes, bufferSize,
        &bytesDecrypted
    );

    if (status != kCCSuccess) return nil;
    plaintext.length = bytesDecrypted;
    return plaintext;
}

+ (void)zeroData:(NSMutableData *)data {
    if (!data || data.length == 0) return;
    // Use volatile pointer to prevent compiler from optimising away the zeroing
    volatile uint8_t *p = (volatile uint8_t *)data.mutableBytes;
    for (NSUInteger i = 0; i < data.length; i++) {
        p[i] = 0;
    }
}

+ (BOOL)constantTimeCompare:(NSData *)a with:(NSData *)b {
    // Do not early-return on length mismatch — that would create a timing oracle
    // revealing whether the HMAC length is correct.  Instead, XOR all bytes up to
    // the longer length (padding the shorter one with 0x00) and accumulate into
    // diff.  A separate length-inequality flag is ORed in at the end so the result
    // is still NO for different-length inputs, without adding an early branch.
    NSUInteger lenA = a.length;
    NSUInteger lenB = b.length;
    NSUInteger maxLen = lenA > lenB ? lenA : lenB;
    const uint8_t *bytesA = (const uint8_t *)a.bytes;
    const uint8_t *bytesB = (const uint8_t *)b.bytes;
    uint8_t diff = 0;
    for (NSUInteger i = 0; i < maxLen; i++) {
        uint8_t byteA = i < lenA ? bytesA[i] : 0;
        uint8_t byteB = i < lenB ? bytesB[i] : 0;
        diff |= byteA ^ byteB;
    }
    // Force diff non-zero if lengths differ, without branching on the result.
    diff |= (uint8_t)((lenA ^ lenB) != 0);
    return diff == 0;
}

@end
