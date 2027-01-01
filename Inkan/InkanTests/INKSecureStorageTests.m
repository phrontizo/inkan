#import <XCTest/XCTest.h>
#import <CommonCrypto/CommonCrypto.h>
#import <objc/runtime.h>
#import "INKSecureStorage.h"
#import "INKSecurityUtils.h"
#import "INKOldFormat.h"
#import "INKFreedMemory.h"

// Expose private deriveSubKeysFromMaster: for testing (Issue 405)
@interface INKSecureStorage (Testing)
+ (void)deriveSubKeysFromMaster:(NSData *)masterKey
                            for:(NSString *)name
                  encryptionKey:(NSMutableData **)outEncKey
                         macKey:(NSMutableData **)outMacKey;
+ (NSMutableData *)deriveLegacyKeyFromPassphrase:(NSString *)passphrase salt:(NSData *)salt;
@end

// Swizzle helper: capture the derived key returned by deriveKeyFromPassphrase:salt:
// so we can verify it was zeroed after a failed decryption.
static NSMutableData *s_capturedDerivedKey = nil;
static IMP s_originalDeriveKeyIMP = NULL;

static NSMutableData *swizzled_deriveKeyFromPassphrase(id self, SEL _cmd, NSString *passphrase, NSData *salt) {
    NSMutableData *(*original)(id, SEL, NSString *, NSData *) =
        (NSMutableData *(*)(id, SEL, NSString *, NSData *))s_originalDeriveKeyIMP;
    NSMutableData *result = original(self, _cmd, passphrase, salt);
    if ([result isKindOfClass:[NSMutableData class]]) {
        s_capturedDerivedKey = result;
    }
    return result;
}

// Swizzle helper: count calls to deriveLegacyKeyFromPassphrase:salt:
static NSUInteger s_legacyDeriveCallCount = 0;
static IMP s_originalLegacyDeriveKeyIMP = NULL;

static NSMutableData *swizzled_deriveLegacyKeyFromPassphrase(id self, SEL _cmd, NSString *passphrase, NSData *salt) {
    s_legacyDeriveCallCount++;
    NSMutableData *(*original)(id, SEL, NSString *, NSData *) =
        (NSMutableData *(*)(id, SEL, NSString *, NSData *))s_originalLegacyDeriveKeyIMP;
    return original(self, _cmd, passphrase, salt);
}

// Swizzle helper: record lengths of all NSMutableData objects passed to zeroData:
static NSMutableArray *s_zeroDataLengths = nil;
static IMP s_originalZeroDataIMP = NULL;

static void swizzled_zeroData(id self, SEL _cmd, NSMutableData *data) {
    if (s_zeroDataLengths && data) {
        [s_zeroDataLengths addObject:@(data.length)];
    }
    void (*original)(id, SEL, NSMutableData *) =
        (void (*)(id, SEL, NSMutableData *))s_originalZeroDataIMP;
    original(self, _cmd, data);
}

@interface INKSecureStorageTests : XCTestCase
@end

@implementation INKSecureStorageTests

- (void)tearDown {
    // Restore swizzled deriveKeyFromPassphrase:salt: if still active
    if (s_originalDeriveKeyIMP != NULL) {
        Method m = class_getClassMethod([INKSecureStorage class],
            @selector(deriveKeyFromPassphrase:salt:));
        method_setImplementation(m, s_originalDeriveKeyIMP);
        s_originalDeriveKeyIMP = NULL;
    }
    s_capturedDerivedKey = nil;

    // Restore swizzled deriveLegacyKeyFromPassphrase:salt: if still active
    if (s_originalLegacyDeriveKeyIMP != NULL) {
        Method m = class_getClassMethod([INKSecureStorage class],
            @selector(deriveLegacyKeyFromPassphrase:salt:));
        method_setImplementation(m, s_originalLegacyDeriveKeyIMP);
        s_originalLegacyDeriveKeyIMP = NULL;
    }
    s_legacyDeriveCallCount = 0;

    // Restore swizzled zeroData: if still active
    if (s_originalZeroDataIMP != NULL) {
        Method m = class_getClassMethod([INKSecureStorage class], @selector(zeroData:));
        method_setImplementation(m, s_originalZeroDataIMP);
        s_originalZeroDataIMP = NULL;
    }
    s_zeroDataLengths = nil;

    [super tearDown];
}

- (void)testEncryptDecryptRoundTrip {
    NSData *plaintext = [@"secret spend key data here" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *encrypted = [INKSecureStorage encryptData:plaintext withPassphrase:@"mypassphrase"];
    XCTAssertNotNil(encrypted);
    XCTAssertFalse([encrypted isEqualToData:plaintext]);

    NSData *decrypted = [INKSecureStorage decryptData:encrypted withPassphrase:@"mypassphrase"];
    XCTAssertEqualObjects(decrypted, plaintext);
}

- (void)testWrongPassphraseReturnsNil {
    NSData *plaintext = [@"secret" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *encrypted = [INKSecureStorage encryptData:plaintext withPassphrase:@"correct"];
    NSData *decrypted = [INKSecureStorage decryptData:encrypted withPassphrase:@"wrong"];
    XCTAssertNil(decrypted, @"Wrong passphrase should fail HMAC verification");
}

- (void)testDifferentPassphrasesProduceDifferentCiphertext {
    NSData *plaintext = [@"same data" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *enc1 = [INKSecureStorage encryptData:plaintext withPassphrase:@"pass1"];
    NSData *enc2 = [INKSecureStorage encryptData:plaintext withPassphrase:@"pass2"];
    XCTAssertFalse([enc1 isEqualToData:enc2]);
}

- (void)testDeriveKeyIsConsistent {
    NSData *salt = [@"fixed_salt_16byte" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *key1 = [INKSecureStorage deriveKeyFromPassphrase:@"test" salt:salt];
    NSData *key2 = [INKSecureStorage deriveKeyFromPassphrase:@"test" salt:salt];
    XCTAssertEqualObjects(key1, key2);
    XCTAssertEqual(key1.length, (NSUInteger)32, @"Derived key is 32-byte master key");
}

- (void)testDerivedSubKeysAreDomainSeparated {
    NSData *salt = [@"fixed_salt_16byte" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *masterKey = [INKSecureStorage deriveKeyFromPassphrase:@"test" salt:salt];
    XCTAssertEqual(masterKey.length, (NSUInteger)32, @"Master key must be 32 bytes");

    // Derive sub-keys the same way the implementation does
    NSData *encContext = [@"encryption" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *macContext = [@"authentication" dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t encBytes[32], macBytes[32];
    CCHmac(kCCHmacAlgSHA256, masterKey.bytes, masterKey.length,
           encContext.bytes, encContext.length, encBytes);
    CCHmac(kCCHmacAlgSHA256, masterKey.bytes, masterKey.length,
           macContext.bytes, macContext.length, macBytes);
    NSData *encKey = [NSData dataWithBytes:encBytes length:32];
    NSData *macKey = [NSData dataWithBytes:macBytes length:32];
    XCTAssertFalse([encKey isEqualToData:macKey],
        @"HMAC-derived encryption and MAC sub-keys must differ");
    // Neither sub-key should equal the master key
    XCTAssertFalse([encKey isEqualToData:masterKey],
        @"Encryption sub-key must differ from master key");
    XCTAssertFalse([macKey isEqualToData:masterKey],
        @"MAC sub-key must differ from master key");
}

- (void)testDifferentSaltsProduceDifferentKeys {
    NSData *salt1 = [@"salt_one_16bytes" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *salt2 = [@"salt_two_16bytes" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *key1 = [INKSecureStorage deriveKeyFromPassphrase:@"same" salt:salt1];
    NSData *key2 = [INKSecureStorage deriveKeyFromPassphrase:@"same" salt:salt2];
    XCTAssertFalse([key1 isEqualToData:key2]);
}

- (void)testEncryptSameDataTwiceProducesDifferentCiphertext {
    // Random salt + IV should ensure different output each time
    NSData *plaintext = [@"deterministic input" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *enc1 = [INKSecureStorage encryptData:plaintext withPassphrase:@"pass"];
    NSData *enc2 = [INKSecureStorage encryptData:plaintext withPassphrase:@"pass"];
    XCTAssertFalse([enc1 isEqualToData:enc2], @"Random salt/IV should differ each time");
    // But both should decrypt to the same plaintext
    NSData *dec1 = [INKSecureStorage decryptData:enc1 withPassphrase:@"pass"];
    NSData *dec2 = [INKSecureStorage decryptData:enc2 withPassphrase:@"pass"];
    XCTAssertEqualObjects(dec1, dec2);
}

- (void)testTamperedCiphertextReturnsNil {
    NSData *plaintext = [@"secret" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *encrypted = [INKSecureStorage encryptData:plaintext withPassphrase:@"pass"];
    // Flip a byte in the ciphertext (after the header: salt=16 + IV=16 + HMAC=32 = 64)
    NSMutableData *tampered = [encrypted mutableCopy];
    uint8_t *bytes = tampered.mutableBytes;
    if (tampered.length > 65) {
        bytes[65] ^= 0xFF;
    }
    NSData *result = [INKSecureStorage decryptData:tampered withPassphrase:@"pass"];
    XCTAssertNil(result, @"Tampered ciphertext should fail HMAC check");
}

- (void)testTruncatedDataReturnsNil {
    NSData *encrypted = [INKSecureStorage encryptData:[@"x" dataUsingEncoding:NSUTF8StringEncoding]
                                       withPassphrase:@"p"];
    // Truncate to less than header size (salt + IV + HMAC = 64 bytes)
    NSData *truncated = [encrypted subdataWithRange:NSMakeRange(0, 32)];
    XCTAssertNil([INKSecureStorage decryptData:truncated withPassphrase:@"p"]);
}

- (void)testEmptyDataEncryption {
    NSData *empty = [NSData data];
    NSData *encrypted = [INKSecureStorage encryptData:empty withPassphrase:@"pass"];
    XCTAssertNotNil(encrypted);
    NSData *decrypted = [INKSecureStorage decryptData:encrypted withPassphrase:@"pass"];
    XCTAssertEqualObjects(decrypted, empty);
}

- (void)testZeroDataClearsAllBytes {
    NSMutableData *data = [NSMutableData dataWithLength:32];
    memset(data.mutableBytes, 0xAB, 32);
    [INKSecureStorage zeroData:data];
    const uint8_t *bytes = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) {
        XCTAssertEqual(bytes[i], 0, @"Byte %lu should be zeroed", (unsigned long)i);
    }
}

- (void)testDecryptWithWrongPassphraseZerosDerivedKey {
    // Swizzle deriveKeyFromPassphrase:salt: to capture the returned key object
    Method m = class_getClassMethod([INKSecureStorage class],
        @selector(deriveKeyFromPassphrase:salt:));
    s_originalDeriveKeyIMP = method_getImplementation(m);
    method_setImplementation(m, (IMP)swizzled_deriveKeyFromPassphrase);

    NSData *plaintext = [@"secret" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *encrypted = [INKSecureStorage encryptData:plaintext withPassphrase:@"correct"];

    // Reset capture before the decrypt call we're testing
    s_capturedDerivedKey = nil;

    // Decrypt with wrong passphrase — HMAC check fails
    NSData *result = [INKSecureStorage decryptData:encrypted withPassphrase:@"wrong"];
    XCTAssertNil(result, @"Wrong passphrase should return nil");

    // The captured key should have been zeroed by decryptData
    XCTAssertNotNil(s_capturedDerivedKey, @"Should have captured the derived key");
    const uint8_t *bytes = s_capturedDerivedKey.bytes;
    BOOL allZero = YES;
    for (NSUInteger i = 0; i < s_capturedDerivedKey.length; i++) {
        if (bytes[i] != 0) { allZero = NO; break; }
    }
    XCTAssertTrue(allZero,
        @"Derived key must be zeroed after HMAC failure (wrong passphrase)");

    // Restore original implementation
    method_setImplementation(m, s_originalDeriveKeyIMP);
    s_originalDeriveKeyIMP = NULL;
    s_capturedDerivedKey = nil;
}

- (void)testEncryptZerosSaltAndIV {
    // Swizzle zeroData: to record the lengths of all zeroed buffers
    Method m = class_getClassMethod([INKSecureStorage class], @selector(zeroData:));
    s_originalZeroDataIMP = method_getImplementation(m);
    method_setImplementation(m, (IMP)swizzled_zeroData);
    s_zeroDataLengths = [NSMutableArray array];

    NSData *plaintext = [@"secret" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *encrypted = [INKSecureStorage encryptData:plaintext withPassphrase:@"pass"];
    XCTAssertNotNil(encrypted);

    // Expect zeroData: to be called for salt (16), IV (16), masterKey (32), encKey (32), macKey (32)
    NSCountedSet *lengths = [[NSCountedSet alloc] initWithArray:s_zeroDataLengths];
    XCTAssertTrue([lengths countForObject:@16] >= 2,
        @"Both salt (16) and IV (16) must be zeroed; got lengths: %@", s_zeroDataLengths);
    XCTAssertTrue([lengths countForObject:@32] >= 3,
        @"masterKey (32), encKey (32), macKey (32) must be zeroed; got lengths: %@", s_zeroDataLengths);

    // Restore
    method_setImplementation(m, s_originalZeroDataIMP);
    s_originalZeroDataIMP = NULL;
    s_zeroDataLengths = nil;
}

- (void)testDeriveKeyReturnsMutableData {
    NSData *salt = [@"fixed_salt_16byte" dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *key = [INKSecureStorage deriveKeyFromPassphrase:@"test" salt:salt];
    XCTAssertTrue([key isKindOfClass:[NSMutableData class]],
        @"deriveKeyFromPassphrase: must return NSMutableData so callers can safely zero it");
}

// Issue 245: HMAC must cover the salt — replacing the salt bytes must be detected.
- (void)testTamperedSaltReturnsNil {
    NSData *plaintext = [@"secret" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *encrypted = [INKSecureStorage encryptData:plaintext withPassphrase:@"pass"];
    XCTAssertNotNil(encrypted);

    // Replace the salt (first 16 bytes) with all-zero bytes.
    // If the HMAC covers the salt this will be detected; if not, decryption
    // silently uses a wrong key and returns garbage (or nil from PKCS7 failure)
    // but crucially the HMAC check itself must catch it.
    NSMutableData *tampered = [encrypted mutableCopy];
    uint8_t *bytes = tampered.mutableBytes;
    memset(bytes, 0, 16); // zero out salt region
    NSData *result = [INKSecureStorage decryptData:tampered withPassphrase:@"pass"];
    XCTAssertNil(result, @"Tampered salt should fail HMAC check (salt must be in HMAC input)");
}

// Issue 246: constantTimeCompare: must not early-return on length mismatch.
// Comparing two buffers of different lengths must return NO without branching
// on the length difference earlier than comparing all bytes.
- (void)testConstantTimeCompareDifferentLengthsReturnNO {
    // Same leading bytes, different lengths — must return NO
    NSData *a = [NSData dataWithBytes:"\x01\x02\x03" length:3];
    NSData *b = [NSData dataWithBytes:"\x01\x02\x03\x04" length:4];
    XCTAssertFalse([INKSecureStorage constantTimeCompare:a with:b],
        @"Different-length data must not be considered equal");
    XCTAssertFalse([INKSecureStorage constantTimeCompare:b with:a],
        @"Different-length data must not be considered equal (reversed)");
}

- (void)testConstantTimeCompareEqualDataReturnsYES {
    uint8_t buf[32];
    memset(buf, 0xAA, 32);
    NSData *a = [NSData dataWithBytes:buf length:32];
    NSData *b = [NSData dataWithBytes:buf length:32];
    XCTAssertTrue([INKSecureStorage constantTimeCompare:a with:b],
        @"Identical data must compare equal");
}

- (void)testConstantTimeCompareDiffersInLastByte {
    uint8_t bufA[32], bufB[32];
    memset(bufA, 0xAA, 32);
    memset(bufB, 0xAA, 32);
    bufB[31] ^= 0x01;
    NSData *a = [NSData dataWithBytes:bufA length:32];
    NSData *b = [NSData dataWithBytes:bufB length:32];
    XCTAssertFalse([INKSecureStorage constantTimeCompare:a with:b],
        @"Data differing in last byte must not compare equal");
}

// Issue 287 + 405: Sub-keys must be derived via HMAC domain separation, not PBKDF2 output split.
// Verify that deriveSubKeysFromMaster: returns the same sub-keys as manual HMAC computation.
// The old test only did an encrypt/decrypt round-trip which would pass even if the implementation
// used a completely different sub-key derivation scheme.
- (void)testSubKeysUseDomainSeparatedHMAC {
    NSData *salt = [@"fixed_salt_16byte" dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *masterKey = [INKSecureStorage deriveKeyFromPassphrase:@"test" salt:salt];
    XCTAssertNotNil(masterKey);
    XCTAssertEqual(masterKey.length, (NSUInteger)32,
        @"Master key must be 32 bytes (PBKDF2 derives master, HMAC derives sub-keys)");

    // Manually compute expected sub-keys
    NSData *encContext = [@"encryption" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *macContext = [@"authentication" dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t expectedEncKey[32], expectedMacKey[32];
    CCHmac(kCCHmacAlgSHA256, masterKey.bytes, masterKey.length,
           encContext.bytes, encContext.length, expectedEncKey);
    CCHmac(kCCHmacAlgSHA256, masterKey.bytes, masterKey.length,
           macContext.bytes, macContext.length, expectedMacKey);

    NSData *expectedEncKeyData = [NSData dataWithBytes:expectedEncKey length:32];
    NSData *expectedMacKeyData = [NSData dataWithBytes:expectedMacKey length:32];

    // The two sub-keys must differ
    XCTAssertFalse([expectedEncKeyData isEqualToData:expectedMacKeyData],
        @"Encryption and MAC sub-keys must differ");

    // Issue 405: Call the implementation's deriveSubKeysFromMaster: and verify its output
    // matches our manual HMAC computation byte-for-byte. This proves the implementation
    // uses the same domain-separated HMAC scheme, not some other derivation.
    NSMutableData *actualEncKey = nil;
    NSMutableData *actualMacKey = nil;
    [INKSecureStorage deriveSubKeysFromMaster:masterKey
                                         for:nil
                               encryptionKey:&actualEncKey
                                      macKey:&actualMacKey];
    XCTAssertEqualObjects(actualEncKey, expectedEncKeyData,
        @"Implementation encryption sub-key must equal HMAC-SHA256(masterKey, \"encryption\")");
    XCTAssertEqualObjects(actualMacKey, expectedMacKeyData,
        @"Implementation MAC sub-key must equal HMAC-SHA256(masterKey, \"authentication\")");
}

// Issue 287: Data encrypted with the old 64-byte PBKDF2 split scheme must still decrypt.
// This tests backwards compatibility by creating data in the old format manually.
- (void)testBackwardsCompatibilityWithLegacy64ByteKeyScheme {
    // Simulate the old scheme: derive 64 bytes from PBKDF2, split into enc[0:32] + mac[32:64]
    NSData *salt = [@"legacy_salt_16by" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *passphraseData = [@"legacypass" dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *oldKeyMaterial = [NSMutableData dataWithLength:64];
    CCKeyDerivationPBKDF(
        kCCPBKDF2,
        passphraseData.bytes, passphraseData.length,
        salt.bytes, salt.length,
        kCCPRFHmacAlgSHA256,
        600000,
        oldKeyMaterial.mutableBytes, 64
    );
    NSData *oldEncKey = [oldKeyMaterial subdataWithRange:NSMakeRange(0, 32)];
    NSData *oldMacKey = [oldKeyMaterial subdataWithRange:NSMakeRange(32, 32)];

    // Encrypt a known plaintext with the old key scheme
    NSData *plaintext = [@"legacy encrypted data" dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t ivBytes[16];
    memset(ivBytes, 0x42, 16); // deterministic IV for test
    NSData *iv = [NSData dataWithBytes:ivBytes length:16];

    size_t bufferSize = plaintext.length + kCCBlockSizeAES128;
    NSMutableData *ciphertext = [NSMutableData dataWithLength:bufferSize];
    size_t bytesEncrypted = 0;
    CCCrypt(kCCEncrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding,
            oldEncKey.bytes, 32, iv.bytes,
            plaintext.bytes, plaintext.length,
            ciphertext.mutableBytes, bufferSize, &bytesEncrypted);
    ciphertext.length = bytesEncrypted;

    // Compute HMAC with old mac key over (salt + IV + ciphertext)
    NSMutableData *hmacInput = [NSMutableData dataWithData:salt];
    [hmacInput appendData:iv];
    [hmacInput appendData:ciphertext];
    uint8_t hmacBytes[32];
    CCHmac(kCCHmacAlgSHA256, oldMacKey.bytes, 32,
           hmacInput.bytes, hmacInput.length, hmacBytes);

    // Assemble in the storage format: salt + IV + HMAC + ciphertext
    NSMutableData *legacyEncrypted = [NSMutableData data];
    [legacyEncrypted appendData:salt];
    [legacyEncrypted appendData:iv];
    [legacyEncrypted appendBytes:hmacBytes length:32];
    [legacyEncrypted appendData:ciphertext];

    // The new code must be able to decrypt this legacy blob
    NSData *decrypted = [INKSecureStorage decryptData:legacyEncrypted withPassphrase:@"legacypass"];
    XCTAssertEqualObjects(decrypted, plaintext,
        @"Must be able to decrypt data encrypted with the old 64-byte PBKDF2 split scheme");
}

// Issue 344: Wrong passphrase on new-format data must NOT fall back to legacy PBKDF2.
// Data encrypted with the current encryptData: has a format marker; on HMAC failure
// we know it's wrong-password (not legacy format) and can skip the 600K-iteration
// legacy derivation.
- (void)testWrongPassphraseOnNewFormatDoesNotAttemptLegacyDerivation {
    // Swizzle deriveLegacyKeyFromPassphrase:salt: to count calls
    Method m = class_getClassMethod([INKSecureStorage class],
        @selector(deriveLegacyKeyFromPassphrase:salt:));
    s_originalLegacyDeriveKeyIMP = method_getImplementation(m);
    method_setImplementation(m, (IMP)swizzled_deriveLegacyKeyFromPassphrase);
    s_legacyDeriveCallCount = 0;

    // Encrypt with the current (new) scheme
    NSData *plaintext = [@"new format data" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *encrypted = [INKSecureStorage encryptData:plaintext withPassphrase:@"correct"];
    XCTAssertNotNil(encrypted);

    // Attempt to decrypt with wrong passphrase
    NSData *result = [INKSecureStorage decryptData:encrypted withPassphrase:@"wrong"];
    XCTAssertNil(result, @"Wrong passphrase must return nil");

    // The legacy derivation should NOT have been called — the new format marker
    // tells decryptData: that HMAC failure means wrong password, not legacy data.
    XCTAssertEqual(s_legacyDeriveCallCount, (NSUInteger)0,
        @"Must not attempt legacy PBKDF2 derivation when data is new format (Issue 344)");

    // Restore
    method_setImplementation(m, s_originalLegacyDeriveKeyIMP);
    s_originalLegacyDeriveKeyIMP = NULL;
    s_legacyDeriveCallCount = 0;
}

// Issue 344: Legacy-format data must still fall back to legacy derivation.
- (void)testLegacyFormatDataStillFallsBackToLegacyDerivation {
    // Swizzle deriveLegacyKeyFromPassphrase:salt: to count calls
    Method m = class_getClassMethod([INKSecureStorage class],
        @selector(deriveLegacyKeyFromPassphrase:salt:));
    s_originalLegacyDeriveKeyIMP = method_getImplementation(m);
    method_setImplementation(m, (IMP)swizzled_deriveLegacyKeyFromPassphrase);
    s_legacyDeriveCallCount = 0;

    // Build legacy-format data manually (same as testBackwardsCompatibility above)
    NSData *salt = [@"legacy_salt_16by" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *passphraseData = [@"legacypass" dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *oldKeyMaterial = [NSMutableData dataWithLength:64];
    CCKeyDerivationPBKDF(
        kCCPBKDF2,
        passphraseData.bytes, passphraseData.length,
        salt.bytes, salt.length,
        kCCPRFHmacAlgSHA256,
        600000,
        oldKeyMaterial.mutableBytes, 64
    );
    NSData *oldEncKey = [oldKeyMaterial subdataWithRange:NSMakeRange(0, 32)];
    NSData *oldMacKey = [oldKeyMaterial subdataWithRange:NSMakeRange(32, 32)];

    NSData *plaintext = [@"legacy data" dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t ivBytes[16];
    memset(ivBytes, 0x42, 16);
    NSData *iv = [NSData dataWithBytes:ivBytes length:16];

    size_t bufferSize = plaintext.length + kCCBlockSizeAES128;
    NSMutableData *ciphertext = [NSMutableData dataWithLength:bufferSize];
    size_t bytesEncrypted = 0;
    CCCrypt(kCCEncrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding,
            oldEncKey.bytes, 32, iv.bytes,
            plaintext.bytes, plaintext.length,
            ciphertext.mutableBytes, bufferSize, &bytesEncrypted);
    ciphertext.length = bytesEncrypted;

    NSMutableData *hmacInput = [NSMutableData dataWithData:salt];
    [hmacInput appendData:iv];
    [hmacInput appendData:ciphertext];
    uint8_t hmacBytes[32];
    CCHmac(kCCHmacAlgSHA256, oldMacKey.bytes, 32,
           hmacInput.bytes, hmacInput.length, hmacBytes);

    NSMutableData *legacyEncrypted = [NSMutableData data];
    [legacyEncrypted appendData:salt];
    [legacyEncrypted appendData:iv];
    [legacyEncrypted appendBytes:hmacBytes length:32];
    [legacyEncrypted appendData:ciphertext];

    // Decrypt legacy data — must succeed and must call legacy derivation
    NSData *decrypted = [INKSecureStorage decryptData:legacyEncrypted withPassphrase:@"legacypass"];
    XCTAssertEqualObjects(decrypted, plaintext,
        @"Legacy data must still decrypt correctly");
    XCTAssertEqual(s_legacyDeriveCallCount, (NSUInteger)1,
        @"Legacy format data must trigger legacy PBKDF2 fallback");

    // Restore
    method_setImplementation(m, s_originalLegacyDeriveKeyIMP);
    s_originalLegacyDeriveKeyIMP = NULL;
    s_legacyDeriveCallCount = 0;
}

// Issue 365: decryptData:withPassphrase: must declare NSMutableData * return type
// so the zeroing contract is explicit in the header and callers can call zeroData:
// without an unsafe cast.
- (void)testDecryptDataReturnsMutableData {
    NSData *plaintext = [@"zeroing contract" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *encrypted = [INKSecureStorage encryptData:plaintext withPassphrase:@"pass"];
    NSMutableData *decrypted = [INKSecureStorage decryptData:encrypted withPassphrase:@"pass"];
    XCTAssertNotNil(decrypted, @"Decryption must succeed");
    XCTAssertTrue([decrypted isKindOfClass:[NSMutableData class]],
        @"decryptData:withPassphrase: must return NSMutableData so callers can zero it (Issue 365)");
    // Verify that zeroData: works on the returned value (no cast required by caller)
    [INKSecureStorage zeroData:decrypted];
    const uint8_t *bytes = decrypted.bytes;
    BOOL allZero = YES;
    for (NSUInteger i = 0; i < decrypted.length; i++) {
        if (bytes[i] != 0) { allZero = NO; break; }
    }
    XCTAssertTrue(allZero, @"zeroData: must clear all bytes of the returned mutable data");
}

#pragma mark - Encryption with the device key

- (void)testDeviceKeyEncryptionRoundTripAndTampering {
    NSData *plain = [@"five wrong ones" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *sealed = [INKSecureStorage encryptData:plain withDeviceKey:@"0123abcd"];
    XCTAssertEqualObjects([INKSecureStorage decryptData:sealed withDeviceKey:@"0123abcd"], plain);
    XCTAssertEqualObjects([sealed subdataWithRange:NSMakeRange(0, 4)], [NSData dataWithBytes:"INK\x02" length:4]);
    XCTAssertNotEqualObjects([INKSecureStorage encryptData:plain withDeviceKey:@"0123abcd"], sealed, @"Salt and IV are new");
    XCTAssertNil([INKSecureStorage decryptData:sealed withDeviceKey:@"0123abce"]);
    for (NSUInteger i = 0; i < sealed.length; i++) {
        NSMutableData *altered = [sealed mutableCopy];
        ((uint8_t *)altered.mutableBytes)[i] ^= 1;
        XCTAssertNil([INKSecureStorage decryptData:altered withDeviceKey:@"0123abcd"], @"byte %lu", (unsigned long)i);
        XCTAssertNil([INKSecureStorage decryptData:[sealed subdataWithRange:NSMakeRange(0, i)] withDeviceKey:@"0123abcd"]);
    }
    XCTAssertNil([INKSecureStorage encryptData:plain withDeviceKey:nil]);
    XCTAssertNil([INKSecureStorage decryptData:sealed withDeviceKey:nil]);
    XCTAssertNil([INKSecureStorage decryptData:nil withDeviceKey:@"0123abcd"]);
}

// A fast key derivation is only good enough for a random key. Neither kind of
// record may be opened as the other.
- (void)testPassphraseAndDeviceKeyRecordsAreNotInterchangeable {
    NSData *plain = [@"text" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertNil([INKSecureStorage decryptData:[INKSecureStorage encryptData:plain withPassphrase:@"same"] withDeviceKey:@"same"]);
    XCTAssertNil([INKSecureStorage decryptData:[INKSecureStorage encryptData:plain withDeviceKey:@"same"] withPassphrase:@"same"]);
}

#pragma mark - The two files of a save

static NSData *INKTextData(NSString *text) {
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}

/// `data` with another byte at `index`.
static NSData *INKFlip(NSData *data, NSUInteger index, uint8_t bits) {
    NSMutableData *altered = [data mutableCopy];
    ((uint8_t *)altered.mutableBytes)[index] ^= bits;
    return altered;
}

static NSData *INKWithMark(NSData *data, uint8_t mark) {
    NSMutableData *marked = [data mutableCopy];
    ((uint8_t *)marked.mutableBytes)[3] = mark;
    return marked;
}

// The files were not written by this code, so this checks the format itself.
- (void)testARecordIsInTheDocumentedFormat {
    NSData *wallet = INKDataFromHex(kINKV3WalletFile), *keys = INKDataFromHex(kINKV3KeysFile);
    NSData *salt = [INKSecureStorage saltOfRecord:wallet];
    XCTAssertEqualObjects(salt, INKDataFromHex(@"101112131415161718191a1b1c1d1e1f"));
    NSData *masterKey = [INKSecureStorage deriveKeyFromPassphrase:kINKFilePassphrase salt:salt];
    XCTAssertEqualObjects([INKSecureStorage decryptRecord:wallet as:INKRecordWallet masterKey:masterKey],
                          INKTextData(kINKFileSeed));
    NSData *json = [INKSecureStorage decryptRecord:keys as:INKRecordKeys masterKey:masterKey];
    XCTAssertEqualObjects(json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil,
        (@{@"address": kINKFileAddress, @"viewKey": kINKFileViewKey, @"spendKey": kINKFileSpendKey,
           @"restoreHeight": @3123456}));

    // And what this code writes has the same layout.
    NSData *written = [INKSecureStorage encryptData:INKTextData(kINKFileSeed) as:INKRecordWallet
                                          masterKey:masterKey salt:salt];
    XCTAssertEqual(written.length, wallet.length);
    XCTAssertEqualObjects([written subdataWithRange:NSMakeRange(0, 20)], [wallet subdataWithRange:NSMakeRange(0, 20)]);
    XCTAssertNotEqualObjects([written subdataWithRange:NSMakeRange(20, 16)], [wallet subdataWithRange:NSMakeRange(20, 16)],
        @"The IV is random");
    XCTAssertEqualObjects([INKSecureStorage decryptRecord:written as:INKRecordWallet masterKey:masterKey],
                          INKTextData(kINKFileSeed));
}

/// 32 random bytes in place of 600,000 rounds.
- (NSMutableData *)anyMasterKey {
    NSMutableData *key = [NSMutableData dataWithLength:32];
    arc4random_buf(key.mutableBytes, key.length);
    return key;
}

- (void)testARecordOpensOnlyAsItsOwnKind {
    NSData *plain = INKTextData(@"text"), *salt = [INKSecureStorage randomSalt];
    NSMutableData *masterKey = [self anyMasterKey];
    NSData *before = [masterKey copy];
    for (NSNumber *kind in @[@(INKRecordWallet), @(INKRecordKeys)]) {
        INKRecordKind other = kind.integerValue == INKRecordWallet ? INKRecordKeys : INKRecordWallet;
        NSData *record = [INKSecureStorage encryptData:plain as:kind.integerValue masterKey:masterKey salt:salt];
        XCTAssertEqualObjects([INKSecureStorage decryptRecord:record as:kind.integerValue masterKey:masterKey], plain);
        XCTAssertNil([INKSecureStorage decryptRecord:record as:other masterKey:masterKey]);
        XCTAssertNil([INKSecureStorage decryptRecord:record as:kind.integerValue masterKey:[self anyMasterKey]]);
    }
    XCTAssertEqualObjects(masterKey, before, @"It is left for the other file: the caller zeroes it");
}

- (void)testEveryByteOfARecordIsAuthenticated {
    NSData *masterKey = [self anyMasterKey];
    for (NSNumber *kind in @[@(INKRecordWallet), @(INKRecordKeys)]) {
        NSData *record = [INKSecureStorage encryptData:INKTextData(kINKFileSeed) as:kind.integerValue
                                             masterKey:masterKey salt:[INKSecureStorage randomSalt]];
        XCTAssertNotNil([INKSecureStorage decryptRecord:record as:kind.integerValue masterKey:masterKey]);
        for (NSUInteger i = 0; i < record.length; i++) {
            XCTAssertNil([INKSecureStorage decryptRecord:INKFlip(record, i, 1) as:kind.integerValue masterKey:masterKey],
                @"byte %lu", (unsigned long)i);
            XCTAssertNil([INKSecureStorage decryptRecord:[record subdataWithRange:NSMakeRange(0, i)]
                                                      as:kind.integerValue masterKey:masterKey], @"length %lu", (unsigned long)i);
        }
    }
    XCTAssertNil([INKSecureStorage decryptRecord:nil as:INKRecordWallet masterKey:masterKey]);
    XCTAssertNil([INKSecureStorage decryptRecord:INKDataFromHex(kINKV3WalletFile) as:INKRecordWallet masterKey:nil]);
    XCTAssertNil([INKSecureStorage encryptData:[NSData data] as:INKRecordWallet masterKey:nil salt:[INKSecureStorage randomSalt]]);
    XCTAssertNil([INKSecureStorage encryptData:[NSData data] as:INKRecordWallet masterKey:masterKey salt:nil],
        @"Without a salt it could never be opened");
}

- (void)testARecordDoesNotOpenUnderAnotherMark {
    NSData *record = INKDataFromHex(kINKV3WalletFile), *old = INKDataFromHex(kINKOldWalletFile);
    NSData *masterKey = [INKSecureStorage deriveKeyFromPassphrase:kINKFilePassphrase
                                                             salt:[record subdataWithRange:NSMakeRange(4, 16)]];
    XCTAssertNotNil([INKSecureStorage decryptRecord:record as:INKRecordWallet masterKey:masterKey]);
    NSData *unmarked = [record subdataWithRange:NSMakeRange(4, record.length - 4)];
    for (NSData *altered in @[INKWithMark(record, 1), INKWithMark(record, 2), unmarked]) {
        XCTAssertNil([INKSecureStorage decryptRecord:altered as:INKRecordWallet masterKey:masterKey]);
        XCTAssertNil([INKSecureStorage decryptData:altered withPassphrase:kINKFilePassphrase]);
    }
    XCTAssertNil([INKSecureStorage decryptData:record withPassphrase:kINKFilePassphrase]);

    NSData *oldMasterKey = [INKSecureStorage deriveKeyFromPassphrase:kINKFilePassphrase
                                                                salt:[old subdataWithRange:NSMakeRange(4, 16)]];
    XCTAssertEqualObjects([INKSecureStorage decryptData:old withPassphrase:kINKFilePassphrase], INKTextData(kINKFileSeed));
    for (NSNumber *kind in @[@(INKRecordWallet), @(INKRecordKeys)]) {
        XCTAssertNil([INKSecureStorage decryptRecord:INKWithMark(old, 3) as:kind.integerValue masterKey:oldMasterKey]);
        XCTAssertNil([INKSecureStorage decryptRecord:old as:kind.integerValue masterKey:oldMasterKey]);
    }
}

- (void)testSaltOfRecordIsOnlyForTheNewFormat {
    NSData *record = INKDataFromHex(kINKV3KeysFile);
    NSData *salt = [record subdataWithRange:NSMakeRange(4, 16)];
    XCTAssertEqualObjects([INKSecureStorage saltOfRecord:record], salt);
    XCTAssertEqualObjects([INKSecureStorage saltOfRecord:[record subdataWithRange:NSMakeRange(0, 69)]], salt);
    XCTAssertNil([INKSecureStorage saltOfRecord:[record subdataWithRange:NSMakeRange(0, 68)]]);
    XCTAssertNil([INKSecureStorage saltOfRecord:nil]);
    XCTAssertNil([INKSecureStorage saltOfRecord:[NSData data]]);
    XCTAssertNil([INKSecureStorage saltOfRecord:INKDataFromHex(kINKOldKeysFile)]);
    XCTAssertNil([INKSecureStorage saltOfRecord:[INKSecureStorage encryptData:INKTextData(@"text") withDeviceKey:@"key"]]);
}

#pragma mark - INKZeroString

/// Strings that Foundation keeps with 8 bits to a character, and with 16.
- (NSArray *)variousSecrets {
    return @[kINKFileSeed, @"caf\u00e9 au lait", @"\u043f\u0430\u0440\u043e\u043b\u044c 2026", @"horse \U0001F40E battery"];
}

// A string that is empty afterwards proves nothing: its characters may still be in a
// buffer that has been given back.
- (void)testZeroStringLeavesTheSecretInNoBuffer {
    // The ways in which the app makes a string that holds a secret.
    NSDictionary *ways = @{
        @"copy": ^NSMutableString *(NSString *text, NSData *bytes) { (void)bytes; return [text mutableCopy]; },
        @"bytes": ^NSMutableString *(NSString *text, NSData *bytes) { (void)text; return INKSecretString(bytes.bytes, bytes.length); },
    };
    for (NSString *secret in [self variousSecrets]) {
        NSData *bytes = INKTextData(secret);
        for (NSString *way in ways) {
            NSMutableString *(^make)(NSString *, NSData *) = ways[way];
            XCTAssertEqualObjects(INKFreedWith(@[secret], ^{
                NSMutableString *text = make(secret, bytes);
                XCTAssertTrue([text isEqualToString:secret]);
                INKZeroString(text);
                XCTAssertEqual(text.length, (NSUInteger)0);
            }), @[], @"%@, %@", way, secret);
            // The watch would have seen it.
            XCTAssertGreaterThan(INKFreedWith(@[secret], ^{ (void)make(secret, bytes); }).count, (NSUInteger)0,
                                 @"%@, %@", way, secret);
        }
    }
}

- (void)testSecretStringFromBytes {
    for (NSString *text in [[self variousSecrets] arrayByAddingObject:@""]) {
        NSData *bytes = INKTextData(text);
        XCTAssertEqualObjects(INKSecretString(bytes.bytes, bytes.length), text);
    }
    XCTAssertEqualObjects(INKSecretString("abcdef", 3), @"abc");
    XCTAssertEqualObjects(INKSecretString("abc\0def", 7), @"abc");
    XCTAssertEqualObjects(INKSecretString(NULL, 0), @"");
    XCTAssertNil(INKSecretString("\xff\xfe", 2));
    XCTAssertNil(INKSecretString("caf\xc3", 4)); // half a character at the end
}

// The key of the wallet on a phone was made from the bytes that dataUsingEncoding: gave.
- (void)testSecretBytesAreThoseOfTheEncoding {
    for (NSString *text in [[self variousSecrets] arrayByAddingObjectsFromArray:@[@"", @"a\0b", @"e\u0301"]]) {
        NSData *expected = [text dataUsingEncoding:NSUTF8StringEncoding];
        XCTAssertEqualObjects(INKSecretBytes(text, NO), expected, @"%@", text);
        XCTAssertEqualObjects(INKSecretBytes([text mutableCopy], NO), expected, @"%@", text);
        NSMutableData *terminated = [expected mutableCopy];
        [terminated increaseLengthBy:1];
        XCTAssertEqualObjects(INKSecretBytes(text, YES), terminated, @"%@", text);
    }
    unichar half = 0xD83D;
    NSString *broken = [NSString stringWithCharacters:&half length:1];
    XCTAssertNil([broken dataUsingEncoding:NSUTF8StringEncoding]);
    XCTAssertNil(INKSecretBytes(broken, NO));
    XCTAssertNil(INKSecretBytes(broken, YES));
    XCTAssertNil(INKSecretBytes(nil, NO));
}

#pragma mark - Secrets in JSON

- (void)testJSONWithSecretsIsWhatFoundationWrites {
    NSString *capitals = kINKFileViewKey.uppercaseString;
    for (NSDictionary *object in @[
        @{@"viewKey": kINKFileViewKey, @"spendKey": kINKFileSpendKey, @"address": kINKFileAddress, @"height": @3123456},
        @{@"viewKey": kINKFileViewKey, @"spendKey": kINKFileViewKey},   // the same twice
        @{@"viewKey": capitals, @"note": kINKFileSpendKey},             // one that is not named
        @{@"viewKey": [kINKFileViewKey substringFromIndex:1], @"spendKey": [kINKFileViewKey stringByAppendingString:@"0"]},
        @{@"viewKey": @"\"quoted\" / caf\u00e9", @"spendKey": @7},
        @{@"spendKey": @{@"viewKey": kINKFileViewKey}},
        @{},
    ]) {
        for (NSNumber *options in @[@0, @(NSJSONWritingPrettyPrinted)]) {
            NSData *expected = [NSJSONSerialization dataWithJSONObject:object options:options.unsignedIntegerValue error:nil];
            NSMutableData *json = INKJSONWithSecrets(object, @[@"viewKey", @"spendKey"], options.unsignedIntegerValue);
            // The order of the names may differ from one dictionary to another.
            XCTAssertEqual(json.length, expected.length);
            XCTAssertEqualObjects([NSJSONSerialization JSONObjectWithData:json options:0 error:nil], object);
            // Read by the app: also what Foundation wrote, as in the files of older versions.
            XCTAssertEqualObjects(INKObjectFromJSONWithSecrets(json, @[@"viewKey", @"spendKey"]), object);
            XCTAssertEqualObjects(json, [NSMutableData dataWithLength:json.length]);
            XCTAssertEqualObjects(INKObjectFromJSONWithSecrets([expected mutableCopy], @[@"viewKey", @"spendKey"]), object);
        }
    }
}

- (void)testSecretsFromJSONCanBeOverwritten {
    for (NSString *key in @[kINKFileViewKey, @"short"]) {
        NSMutableData *json = INKJSONWithSecrets(@{@"viewKey": key}, @[@"viewKey"], 0);
        NSString *read = INKObjectFromJSONWithSecrets(json, @[@"viewKey"])[@"viewKey"];
        XCTAssertEqualObjects(read, key);
        INKZeroString(read);
        XCTAssertEqualObjects(read, @"");
    }
}

// The store adds a height to a record that has none. That must not depend on Foundation
// giving a dictionary that can be changed: nobody has looked whether iOS 7 always does.
- (void)testWhatIsReadFromJSONCanBeChanged {
    Method method = class_getClassMethod([NSJSONSerialization class], @selector(JSONObjectWithData:options:error:));
    id (*original)(id, SEL, NSData *, NSJSONReadingOptions, NSError **) =
        (id (*)(id, SEL, NSData *, NSJSONReadingOptions, NSError **))method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^id(id me, NSData *data, NSJSONReadingOptions options, NSError **error) {
        (void)options;
        return original(me, @selector(JSONObjectWithData:options:error:), data, 0, error);
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
    for (NSDictionary *object in @[@{}, @{@"viewKey": kINKFileViewKey}, @{@"viewKey": @"short"}]) {
        NSMutableData *json = [[NSJSONSerialization dataWithJSONObject:object options:0 error:nil] mutableCopy];
        NSMutableDictionary *read = INKObjectFromJSONWithSecrets(json, @[@"viewKey"]);
        XCTAssertEqualObjects(read, object);
        XCTAssertNoThrow(read[@"restoreHeight"] = @0);
    }
}

- (void)testJSONThatIsNoDictionaryGivesNothing {
    NSString *start = [NSString stringWithFormat:@"{\"viewKey\":\"%@\"", kINKFileViewKey];
    for (NSString *text in @[@"", @"{", start, [start stringByAppendingString:@"}}"], @"[1]", @"\"text\"",
                             [NSString stringWithFormat:@"[%@}]", start]]) {
        NSMutableData *json = [INKTextData(text) mutableCopy];
        XCTAssertNil(INKObjectFromJSONWithSecrets(json, @[@"viewKey"]), @"%@", text);
        XCTAssertEqualObjects(json, [NSMutableData dataWithLength:json.length]);
    }
}

- (void)testZeroStringLeavesAStringThatCannotBeChangedAlone {
    NSString *constant = @"constant";
    INKZeroString(constant);
    XCTAssertEqualObjects(constant, @"constant");
    INKZeroString([NSMutableString string]);
    INKZeroString(nil);
}

@end
