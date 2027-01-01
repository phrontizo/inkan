// INKPassphraseAttemptTests.m — a wrong passphrase is counted whatever happens
// while it is checked, and a right one never costs the user the wallet.
#import <XCTest/XCTest.h>
#import <CommonCrypto/CommonCrypto.h>
#import <objc/runtime.h>
#include <sys/stat.h>
#import "INKBruteForceGuard.h"
#import "INKOldFormat.h"
#import "INKSecureStorage.h"
#import "INKWalletStore.h"

@interface INKBruteForceGuard (AttemptTesting)
- (NSString *)deviceKey;
- (OSStatus)loadDeviceKeyFromKeychain:(NSString **)key;
- (OSStatus)addDeviceKeyToKeychain:(NSString *)key;
@end

@interface INKSecureStorage (AttemptTesting)
+ (NSMutableData *)deriveLegacyKeyFromPassphrase:(NSString *)passphrase salt:(NSData *)salt;
+ (void)deriveSubKeysFromMaster:(NSData *)masterKey
                            for:(NSString *)name
                  encryptionKey:(NSMutableData **)outEncKey
                         macKey:(NSMutableData **)outMacKey;
@end

@interface INKWalletStore (AttemptTesting)
+ (NSString *)cachePassphraseFrom:(NSString *)passphrase;
@end

static NSString *const kPass = @"right passphrase";
static NSString *const kWrong = @"wrong passphrase";
static NSString *const kStopped = @"INKStopped";

@interface INKPassphraseAttemptTests : XCTestCase
@property (nonatomic, copy) NSString *directory;
@property (nonatomic, strong) INKWalletStore *store;
/// Key derivations so far. They are what takes the time.
@property (atomic, assign) NSUInteger derivations;
/// Keeps every key that has been derived, if set.
@property (atomic, strong) NSMutableArray *derivedKeys;
/// How often a counter file has been decrypted.
@property (atomic, assign) NSUInteger counterReads;
@end

@implementation INKPassphraseAttemptTests

- (void)setUp {
    [super setUp];
    [self makeKeyDerivationQuick];
    [self countCounterReads];
    self.directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"test_attempt_" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    self.store = [[INKWalletStore alloc] initWithDirectory:self.directory];
    XCTAssertTrue([self saveWallet]);
}

- (void)tearDown {
    chmod([self.directory fileSystemRepresentation], 0700);
    [self.store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:self.directory error:nil];
    [super tearDown];
}

#pragma mark - Helpers

- (BOOL)saveWallet {
    return [self.store saveMnemonic:@"seed words" address:@"4addr" viewKey:@"vk" spendKey:@"sk"
                      restoreHeight:7 withPassphrase:kPass];
}

- (NSString *)path:(NSString *)name {
    return [self.directory stringByAppendingPathComponent:name];
}

/// What an app started now would find.
- (INKBruteForceGuard *)storedGuard {
    return [[INKBruteForceGuard alloc] initWithStoragePath:[self.store guardPath]];
}

/// A guard after `count` wrong passphrases, the last of them long ago.
- (INKBruteForceGuard *)guardAfter:(NSInteger)count {
    INKBruteForceGuard *guard = [self storedGuard];
    [guard reset];
    for (NSInteger i = 0; i < count; i++) [guard recordFailedAttempt];
    if (count > 0) [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
    XCTAssertTrue([guard isDelayElapsed], @"Precondition");
    return guard;
}

- (INKPassphraseVerdict)check:(NSString *)passphrase with:(INKBruteForceGuard *)guard {
    NSDictionary *keys = nil;
    return [self.store checkPassphrase:passphrase countedBy:guard mnemonic:NULL keys:&keys keysUnreadable:NULL];
}

/// Replaces a class method of INKSecureStorage until the test ends.
- (void)replace:(SEL)selector with:(id (^)(IMP original))makeBlock {
    Method method = class_getClassMethod([INKSecureStorage class], selector);
    IMP original = method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(makeBlock(original)));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];
}

/// Calls `block` before the key for the present wallet file is derived, which
/// comes before anything is decrypted.
- (void)beforeTheWalletIsDecrypted:(void (^)(void))block {
    typedef NSMutableData *(*Derive)(id, SEL, NSString *, NSData *);
    SEL selector = @selector(deriveKeyFromPassphrase:salt:);
    NSData *walletSalt = [[NSData dataWithContentsOfFile:[self path:@"wallet.enc"]] subdataWithRange:NSMakeRange(4, 16)];
    XCTAssertNotNil(walletSalt);
    [self replace:selector with:^id(IMP original) {
        return ^NSMutableData *(id cls, NSString *passphrase, NSData *salt) {
            if ([salt isEqualToData:walletSalt]) block();
            return ((Derive)original)(cls, selector, passphrase, salt);
        };
    }];
}

/// Counts key derivations, and replaces 600,000 rounds of PBKDF2 with one HMAC:
/// these tests are about when keys are derived and how often, not how.
- (void)makeKeyDerivationQuick {
    NSDictionary *lengths = @{@"deriveKeyFromPassphrase:salt:": @32, @"deriveLegacyKeyFromPassphrase:salt:": @64};
    for (NSString *name in lengths) {
        NSUInteger length = [lengths[name] unsignedIntegerValue];
        __weak typeof(self) weakSelf = self;
        [self replace:NSSelectorFromString(name) with:^id(IMP original) {
            (void)original;
            return ^NSMutableData *(id cls, NSString *passphrase, NSData *salt) {
                (void)cls;
                typeof(self) me = weakSelf;
                @synchronized(me) { me.derivations++; }
                NSData *pass = [passphrase dataUsingEncoding:NSUTF8StringEncoding];
                NSMutableData *key = [NSMutableData dataWithLength:64];
                CCHmac(kCCHmacAlgSHA512, pass.bytes, pass.length, salt.bytes, salt.length, key.mutableBytes);
                key.length = length;
                [me.derivedKeys addObject:key];
                return key;
            };
        }];
    }
}

- (void)countCounterReads {
    typedef NSMutableData *(*Decrypt)(id, SEL, NSData *, NSString *);
    SEL selector = @selector(decryptData:withDeviceKey:);
    __weak typeof(self) weakSelf = self;
    [self replace:selector with:^id(IMP original) {
        return ^NSMutableData *(id cls, NSData *data, NSString *key) {
            typeof(self) me = weakSelf;
            @synchronized(me) { me.counterReads++; }
            return ((Decrypt)original)(cls, selector, data, key);
        };
    }];
}

/// Checks a passphrase, but the app is stopped as the first decryption starts.
- (void)stopTheAppWhileChecking:(NSString *)passphrase with:(INKBruteForceGuard *)guard {
    __block BOOL running = YES;
    [self beforeTheWalletIsDecrypted:^{
        if (running) [NSException raise:kStopped format:@"stopped"];
    }];
    XCTAssertThrowsSpecificNamed([self check:passphrase with:guard], NSException, kStopped);
    running = NO;
}

#pragma mark - Counted before it is tried

// Each 600,000 rounds take seconds on the iPhone 4, and the counter is read on
// the main thread. Its key is random, so they would add nothing.
- (void)testTheCounterNeedsNoSlowKeyDerivation {
    NSUInteger start = self.derivations;
    INKBruteForceGuard *guard = [self guardAfter:3];
    XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
    [guard attemptDoesNotCount];
    XCTAssertEqual([[self storedGuard] failedAttemptCount], (NSInteger)3);
    XCTAssertEqual(self.derivations, start);

    start = self.derivations;
    [self check:kPass with:guard];
    XCTAssertGreaterThan(self.derivations, start, @"The wallet still does");
}

- (void)testAnAttemptIsOnTheDiskBeforeAnythingIsDecrypted {
    __block NSMutableArray *counts = nil;
    [self beforeTheWalletIsDecrypted:^{
        [counts addObject:@([[self storedGuard] failedAttemptCount])];
    }];
    for (NSNumber *before in @[@0, @2, @9]) {
        for (NSString *passphrase in @[kPass, kWrong]) {
            INKBruteForceGuard *guard = [self guardAfter:before.integerValue];
            counts = [NSMutableArray array];
            [self check:passphrase with:guard];
            XCTAssertEqualObjects(counts, @[@(before.integerValue + 1)], @"%@", passphrase);
        }
    }
}

- (void)testAnAttemptThatIsNeverFinishedStaysCounted {
    for (NSString *passphrase in @[kPass, kWrong]) {
        [self stopTheAppWhileChecking:passphrase with:[self guardAfter:3]];
        INKBruteForceGuard *next = [self storedGuard];
        XCTAssertEqual([next failedAttemptCount], (NSInteger)4);
        XCTAssertGreaterThan([next remainingDelaySeconds], 20.0, @"The fourth costs 30 seconds");
        XCTAssertEqual([self check:kPass with:next], INKPassphraseTooSoon);
    }
}

- (void)testOnlyAWrongPassphraseStaysCounted {
    INKBruteForceGuard *guard = [self guardAfter:5];
    XCTAssertEqual([self check:kWrong with:guard], INKPassphraseWrong);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)6);
    XCTAssertEqual([[self storedGuard] failedAttemptCount], (NSInteger)6);
    XCTAssertFalse([[self storedGuard] isDelayElapsed]);

    guard = [self guardAfter:5];
    XCTAssertEqual([self check:kPass with:guard], INKPassphraseCorrect);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)0);
    XCTAssertEqual([[self storedGuard] failedAttemptCount], (NSInteger)0);

    NSString *path = [self path:@"wallet.enc"];
    guard = [self guardAfter:5];
    NSData *file = [NSData dataWithContentsOfFile:[self.store guardPath]];
    XCTAssertEqual(chmod([path fileSystemRepresentation], 0), 0);
    XCTAssertEqual([self check:kWrong with:guard], INKPassphraseNotChecked);
    XCTAssertEqual(chmod([path fileSystemRepresentation], 0600), 0);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)5);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self.store guardPath]], file, @"Not even written");

    NSMutableData *damaged = [NSMutableData dataWithContentsOfFile:path];
    ((uint8_t *)damaged.mutableBytes)[damaged.length - 1] ^= 1;
    XCTAssertTrue([damaged writeToFile:path atomically:YES]);
    for (NSNumber *before in @[@5, @9]) {
        guard = [self guardAfter:before.integerValue];
        XCTAssertEqual([self check:kPass with:guard], INKPassphraseCorrectButWalletDamaged);
        for (INKBruteForceGuard *each in @[guard, [self storedGuard]]) {
            XCTAssertEqual([each failedAttemptCount], before.integerValue);
            XCTAssertEqualObjects([each valueForKey:@"lastAttempt"], [NSDate dateWithTimeIntervalSince1970:1000],
                @"The delay does not start again");
            XCTAssertFalse([each shouldWipe]);
        }
    }
}

#pragma mark - The tenth

- (void)testAnInterruptedTenthAttemptDoesNotEraseTheWallet {
    [self stopTheAppWhileChecking:kPass with:[self guardAfter:9]];
    for (int again = 0; again < 3; again++) {
        INKBruteForceGuard *next = [self storedGuard];
        XCTAssertFalse([next shouldWipe], @"Nothing says that the passphrase was wrong");
        XCTAssertGreaterThan([next remainingDelaySeconds], 3500.0, @"It must not be free either");
        XCTAssertEqual([self check:kPass with:next], INKPassphraseTooSoon);
        [next setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
        [self stopTheAppWhileChecking:kPass with:next];
    }

    INKBruteForceGuard *next = [self storedGuard];
    [next setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
    XCTAssertEqual([self check:kWrong with:next], INKPassphraseWrong);
    XCTAssertTrue([next shouldWipe], @"The next wrong one does");
    XCTAssertTrue([[self storedGuard] shouldWipe], @"Even if the app is ended before the wallet is erased");
    XCTAssertEqual([self check:kPass with:[self storedGuard]], INKPassphraseWrong, @"Too late");
    XCTAssertTrue([[self storedGuard] shouldWipe]);
}

- (void)testTheRightPassphraseAfterAnInterruptedTenthAttemptClearsTheCount {
    [self stopTheAppWhileChecking:kPass with:[self guardAfter:9]];
    INKBruteForceGuard *next = [self storedGuard];
    [next setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
    XCTAssertEqual([self check:kPass with:next], INKPassphraseCorrect);
    XCTAssertEqual([[self storedGuard] failedAttemptCount], (NSInteger)0);
}

/// A record as the oldest files have it: without the magic number, and with
/// the first key scheme (64 bytes of PBKDF2) or the present one.
- (NSData *)oldRecordOf:(NSString *)text passphrase:(NSString *)passphrase firstScheme:(BOOL)firstScheme {
    if (!firstScheme) {
        NSData *record = [INKSecureStorage encryptData:[text dataUsingEncoding:NSUTF8StringEncoding]
                                        withPassphrase:passphrase];
        return [record subdataWithRange:NSMakeRange(4, record.length - 4)];
    }
    NSMutableData *head = [NSMutableData dataWithLength:32]; // salt and IV
    arc4random_buf(head.mutableBytes, head.length);
    NSData *plain = [text dataUsingEncoding:NSUTF8StringEncoding];
    NSData *keys = [INKSecureStorage deriveLegacyKeyFromPassphrase:passphrase
                                                              salt:[head subdataWithRange:NSMakeRange(0, 16)]];
    uint8_t mac[32];
    NSMutableData *cipher = [NSMutableData dataWithLength:plain.length + 16];
    size_t length = 0;
    XCTAssertEqual(CCCrypt(kCCEncrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding, keys.bytes, 32,
        (const uint8_t *)head.bytes + 16, plain.bytes, plain.length, cipher.mutableBytes, cipher.length, &length),
        kCCSuccess);
    cipher.length = length;
    NSMutableData *signedPart = [head mutableCopy];
    [signedPart appendData:cipher];
    CCHmac(kCCHmacAlgSHA256, (const uint8_t *)keys.bytes + 32, 32, signedPart.bytes, signedPart.length, mac);
    [head appendBytes:mac length:sizeof(mac)];
    [head appendData:cipher];
    return head;
}

/// wallet.enc and keys.enc of kPass in the older file format.
- (NSData *)olderFormatWallet {
    return [INKSecureStorage encryptData:[@"seed words" dataUsingEncoding:NSUTF8StringEncoding] withPassphrase:kPass];
}

- (NSData *)olderFormatKeys {
    return [INKSecureStorage encryptData:[@"{\"address\":\"4addr\",\"viewKey\":\"vk\",\"spendKey\":\"sk\"}"
        dataUsingEncoding:NSUTF8StringEncoding] withPassphrase:[INKWalletStore cachePassphraseFrom:kPass]];
}

/// The key derivations in one check after `before` wrong ones.
- (NSUInteger)derivationsToCheck:(NSString *)passphrase after:(NSInteger)before keys:(BOOL)withKeys {
    INKBruteForceGuard *guard = [self guardAfter:before];
    NSUInteger start = self.derivations;
    NSDictionary *keys = nil;
    INKPassphraseVerdict verdict = [self.store checkPassphrase:passphrase countedBy:guard mnemonic:NULL
                                                          keys:withKeys ? &keys : NULL keysUnreadable:NULL];
    XCTAssertEqual(verdict, [passphrase isEqual:kPass] ? INKPassphraseCorrect : INKPassphraseWrong);
    return self.derivations - start;
}

// Each takes seconds on the iPhone 4.
- (void)testEachUseOfThePassphraseDerivesAsFewKeysAsPossible {
    NSUInteger start = self.derivations;
    XCTAssertTrue([self saveWallet]);
    XCTAssertEqual(self.derivations - start, (NSUInteger)1, @"a save");
    NSData *wallet = [NSData dataWithContentsOfFile:[self path:@"wallet.enc"]];
    NSData *keys = [NSData dataWithContentsOfFile:[self path:@"keys.enc"]];
    XCTAssertTrue([self saveWallet]);
    NSData *otherKeys = [NSData dataWithContentsOfFile:[self path:@"keys.enc"]];

    // What: unlock right, wrong; on the last attempt right, wrong; View Seed right, wrong.
    NSArray *pairs = @[
        @[@"a new pair", wallet, keys, @[@1, @1, @1, @1, @1, @1]],
        @[@"an old pair", [self olderFormatWallet], [self olderFormatKeys], @[@2, @3, @3, @3, @1, @3]],
        @[@"two new files of different saves", wallet, otherKeys, @[@1, @2, @2, @2, @1, @2]],
    ];
    for (NSArray *pair in pairs) {
        XCTAssertTrue([pair[1] writeToFile:[self path:@"wallet.enc"] atomically:YES]);
        XCTAssertTrue([pair[2] writeToFile:[self path:@"keys.enc"] atomically:YES]);
        NSMutableArray *measured = [NSMutableArray array];
        for (NSArray *use in @[@[@0, @YES], @[@9, @YES], @[@0, @NO]]) {
            for (NSString *passphrase in @[kPass, kWrong]) {
                [measured addObject:@([self derivationsToCheck:passphrase after:[use[0] integerValue]
                                                          keys:[use[1] boolValue]])];
            }
        }
        NSLog(@"key derivations, %@: %@", pair[0], [measured componentsJoinedByString:@" "]);
        XCTAssertEqualObjects(measured, pair[3], @"%@", pair[0]);
    }

    // Changing the passphrase, or the first unlock of an old pair: a check and a save.
    for (NSNumber *old in @[@NO, @YES]) {
        XCTAssertTrue([(old.boolValue ? [self olderFormatWallet] : wallet) writeToFile:[self path:@"wallet.enc"] atomically:YES]);
        XCTAssertTrue([(old.boolValue ? [self olderFormatKeys] : keys) writeToFile:[self path:@"keys.enc"] atomically:YES]);
        INKBruteForceGuard *guard = [self guardAfter:0];
        start = self.derivations;
        XCTAssertEqual([self check:kPass with:guard], INKPassphraseCorrect);
        XCTAssertTrue([self saveWallet]);
        NSLog(@"key derivations, check and save, old %@: %lu", old, (unsigned long)(self.derivations - start));
        XCTAssertEqual(self.derivations - start, (NSUInteger)(old.boolValue ? 3 : 2));
    }
}

/// Keeps the encryption and authentication keys that are made from a master key,
/// under the name they are made for ("" for the formats without names).
- (NSMutableDictionary *)keepSubKeys {
    typedef void (*Derive)(id, SEL, NSData *, NSString *, NSMutableData **, NSMutableData **);
    SEL selector = @selector(deriveSubKeysFromMaster:for:encryptionKey:macKey:);
    NSMutableDictionary *kept = [NSMutableDictionary dictionary];
    [self replace:selector with:^id(IMP original) {
        return ^(id cls, NSData *masterKey, NSString *name, NSMutableData **encKey, NSMutableData **macKey) {
            ((Derive)original)(cls, selector, masterKey, name, encKey, macKey);
            XCTAssertNotEqualObjects(*encKey, [NSMutableData dataWithLength:32], @"Precondition");
            XCTAssertNotEqualObjects(*macKey, [NSMutableData dataWithLength:32], @"Precondition");
            NSMutableArray *keys = kept[name ?: @""] ?: [NSMutableArray array];
            [keys addObject:*encKey];
            [keys addObject:*macKey];
            kept[name ?: @""] = keys;
        };
    }];
    return kept;
}

- (void)testTheMasterKeyIsZeroedAfterACheckAndAfterASave {
    NSMutableDictionary *subKeys = [self keepSubKeys];
    void (^assertZeroed)(NSString *, BOOL) = ^(NSString *what, BOOL keyRecordUsed) {
        XCTAssertGreaterThan(self.derivedKeys.count, (NSUInteger)0, @"%@", what);
        for (NSData *key in self.derivedKeys) {
            XCTAssertEqualObjects(key, [NSMutableData dataWithLength:key.length], @"%@", what);
        }
        XCTAssertEqual([subKeys[@"inkan v3 wallet"] count], (NSUInteger)2, @"%@", what);
        XCTAssertEqual([subKeys[@"inkan v3 keys"] count], (NSUInteger)(keyRecordUsed ? 2 : 0), @"%@", what);
        for (NSString *name in subKeys) {
            for (NSData *key in subKeys[name]) {
                XCTAssertEqualObjects(key, [NSMutableData dataWithLength:32], @"%@, %@", what, name);
            }
        }
        [subKeys removeAllObjects];
    };
    self.derivedKeys = [NSMutableArray array];
    XCTAssertTrue([self saveWallet]);
    XCTAssertEqual(self.derivedKeys.count, (NSUInteger)1);
    assertZeroed(@"save", YES);
    NSData *otherKeys = [NSData dataWithContentsOfFile:[self path:@"keys.enc"]];
    XCTAssertTrue([self saveWallet]);
    [subKeys removeAllObjects];
    for (NSNumber *pair in @[@YES, @NO]) {
        if (!pair.boolValue) XCTAssertTrue([otherKeys writeToFile:[self path:@"keys.enc"] atomically:YES]);
        for (NSString *passphrase in @[kPass, kWrong]) {
            INKBruteForceGuard *guard = [self guardAfter:0];
            self.derivedKeys = [NSMutableArray array];
            [self check:passphrase with:guard];
            // The key record of another save is not opened if the wallet file has been.
            assertZeroed([NSString stringWithFormat:@"%@, pair: %@", passphrase, pair],
                         pair.boolValue || [passphrase isEqualToString:kWrong]);
        }
    }
    self.derivedKeys = nil;
}

// An interrupted tenth attempt does not erase the wallet, so nothing may be
// learnt from one: a wrong passphrase must take as long as a right one, until
// the result is on the disk.
- (void)testTheTenthAttemptTakesAsLongWhetherThePassphraseIsRightOrWrong {
    NSString *json = @"{\"address\":\"4addr\",\"viewKey\":\"vk\",\"spendKey\":\"sk\"}";
    NSString *derived = [INKWalletStore cachePassphraseFrom:kPass];
    NSData *wallet = [NSData dataWithContentsOfFile:[self path:@"wallet.enc"]];
    NSData *keys = [NSData dataWithContentsOfFile:[self path:@"keys.enc"]];
    NSMutableData *damaged = [wallet mutableCopy];
    ((uint8_t *)damaged.mutableBytes)[damaged.length - 1] ^= 1;
    // The same with a damaged salt, so that the two files do not look like a pair.
    NSMutableData *damagedSalt = [wallet mutableCopy], *keysWithDamagedSalt = [keys mutableCopy];
    ((uint8_t *)damagedSalt.mutableBytes)[4] ^= 1;
    ((uint8_t *)keysWithDamagedSalt.mutableBytes)[4] ^= 1;
    XCTAssertTrue([self saveWallet]);
    NSMutableArray *wallets = [NSMutableArray arrayWithObjects:wallet, damaged, damagedSalt,
        [NSData dataWithContentsOfFile:[self path:@"wallet.enc"]], // of another save
        [self olderFormatWallet], nil];
    NSMutableArray *keyFiles = [NSMutableArray arrayWithObjects:[NSNull null], keys, keysWithDamagedSalt,
        [NSData dataWithContentsOfFile:[self path:@"keys.enc"]], [self olderFormatKeys],
        [INKSecureStorage encryptData:[json dataUsingEncoding:NSUTF8StringEncoding] withPassphrase:kPass], nil];
    for (NSNumber *first in @[@YES, @NO]) {
        [wallets addObject:[self oldRecordOf:@"seed words" passphrase:kPass firstScheme:first.boolValue]];
        [keyFiles addObject:[self oldRecordOf:json passphrase:kPass firstScheme:first.boolValue]];
        [keyFiles addObject:[self oldRecordOf:json passphrase:derived firstScheme:first.boolValue]];
    }
    for (NSData *walletFile in wallets) {
        for (id keyFile in keyFiles) {
            for (NSNumber *wantKeys in @[@YES, @NO]) {
                NSMutableArray *work = [NSMutableArray array];
                NSMutableArray *verdicts = [NSMutableArray array];
                for (NSString *passphrase in @[kPass, kWrong]) {
                    XCTAssertTrue([walletFile writeToFile:[self path:@"wallet.enc"] atomically:YES]);
                    if (keyFile == [NSNull null]) {
                        [[NSFileManager defaultManager] removeItemAtPath:[self path:@"keys.enc"] error:nil];
                    } else {
                        XCTAssertTrue([keyFile writeToFile:[self path:@"keys.enc"] atomically:YES]);
                    }
                    INKBruteForceGuard *guard = [self guardAfter:9];
                    NSUInteger start = self.derivations;
                    NSDictionary *loaded = nil;
                    [verdicts addObject:@([self.store checkPassphrase:passphrase countedBy:guard mnemonic:NULL
                        keys:wantKeys.boolValue ? &loaded : NULL keysUnreadable:NULL])];
                    [work addObject:@(self.derivations - start)];
                }
                NSString *what = [NSString stringWithFormat:@"wallet %lu, keys %lu, wanted %@: %@",
                    (unsigned long)[wallets indexOfObjectIdenticalTo:walletFile],
                    (unsigned long)[keyFiles indexOfObjectIdenticalTo:keyFile], wantKeys, verdicts];
                XCTAssertEqualObjects(work[0], work[1], @"%@", what);
                XCTAssertEqualObjects(verdicts[1], @(INKPassphraseWrong), @"%@", what);
                if (walletFile != damaged && walletFile != damagedSalt) XCTAssertEqualObjects(verdicts[0], @(INKPassphraseCorrect), @"%@", what);
            }
        }
    }
}

#pragma mark - When the attempt cannot be counted

- (void)testAPassphraseIsNotTriedIfTheAttemptCannotBeRecorded {
    INKBruteForceGuard *guard = [self guardAfter:2];
    __block NSUInteger decryptions = 0;
    [self beforeTheWalletIsDecrypted:^{ decryptions++; }];
    XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0500), 0);
    XCTAssertEqual([self check:kPass with:guard], INKPassphraseNotRecorded);
    XCTAssertEqual([self check:kWrong with:guard], INKPassphraseNotRecorded);
    XCTAssertEqual([self check:kPass with:nil], INKPassphraseNotRecorded, @"No guard, no attempt");
    XCTAssertEqual(decryptions, (NSUInteger)0);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)2);
    XCTAssertTrue([guard isDelayElapsed]);
    XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0700), 0);
    XCTAssertEqual([self check:kPass with:guard], INKPassphraseCorrect);
    XCTAssertEqual(decryptions, (NSUInteger)1, @"This one is tried");
}

// It is not known whether the Keychain works for an app signed with bare ldid.
// Without it there never was a counter file, and refusing would lock the owner
// out for good: attempts are then counted in memory only, as before.
- (void)testWithoutADeviceKeyTheWalletOpensUnlessThereIsACounterItCannotRead {
    INKBruteForceGuard *stored = [self guardAfter:2];
    Method method = class_getInstanceMethod([INKBruteForceGuard class], @selector(deviceKey));
    IMP original = method_setImplementation(method, imp_implementationWithBlock(^NSString *(id me) {
        (void)me;
        return nil;
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];

    XCTAssertEqual([self check:kPass with:stored], INKPassphraseNotRecorded);
    XCTAssertEqual([self check:kPass with:[self storedGuard]], INKPassphraseNotRecorded);

    XCTAssertTrue([[NSFileManager defaultManager] removeItemAtPath:[self.store guardPath] error:nil]);
    INKBruteForceGuard *guard = [self storedGuard];
    for (NSInteger i = 1; i <= 3; i++) {
        XCTAssertEqual([self check:kWrong with:guard], INKPassphraseWrong);
        XCTAssertEqual([guard failedAttemptCount], i);
    }
    XCTAssertEqual([self check:kPass with:guard], INKPassphraseCorrect);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)0);
}

// The Keychain refuses everything, as it does for an app signed without the
// entitlements it wants.
- (void)testAKeychainThatAlwaysFailsLeavesTheWalletUsable {
    [[NSFileManager defaultManager] removeItemAtPath:[self.store guardPath] error:nil];
    __block NSUInteger calls = 0;
    id refuse = ^OSStatus(id me, void *key) {
        (void)me; (void)key;
        calls++;
        return -34018; // errSecMissingEntitlement
    };
    for (NSString *name in @[@"loadDeviceKeyFromKeychain:", @"addDeviceKeyToKeychain:"]) {
        Method method = class_getInstanceMethod([INKBruteForceGuard class], NSSelectorFromString(name));
        IMP original = method_setImplementation(method, imp_implementationWithBlock(refuse));
        [self addTeardownBlock:^{ method_setImplementation(method, original); }];
    }

    INKBruteForceGuard *guard = [self storedGuard];
    XCTAssertFalse([guard shouldWipe]);
    XCTAssertTrue([guard cannotKeepCount]);
    XCTAssertGreaterThan(calls, (NSUInteger)0);
    for (NSInteger i = 1; i <= 2; i++) {
        XCTAssertEqual([self check:kWrong with:guard], INKPassphraseWrong);
        XCTAssertEqual([guard failedAttemptCount], i);
    }
    XCTAssertEqual([self check:kPass with:guard], INKPassphraseCorrect);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)0);
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:[self.store guardPath]]);
    XCTAssertTrue([self.store walletExists]);
}

// There is a counter, but the Keychain will not give its key, or will not take a
// new one. That is another matter than a full disk, and needs other advice.
- (void)testTheVerdictSaysWhenTheKeychainIsTheReason {
    for (NSNumber *gone in @[@NO, @YES]) {
        INKBruteForceGuard *guard = [self guardAfter:2];
        NSData *counter = [NSData dataWithContentsOfFile:[self.store guardPath]];
        NSData *wallet = [NSData dataWithContentsOfFile:[self path:@"wallet.enc"]];
        if (gone.boolValue) [self deleteTheDeviceKey];
        __block BOOL fails = YES;
        SEL selector = NSSelectorFromString(gone.boolValue ? @"addDeviceKeyToKeychain:" : @"loadDeviceKeyFromKeychain:");
        Method method = class_getInstanceMethod([INKBruteForceGuard class], selector);
        typedef OSStatus (*Call)(id, SEL, void *);
        Call original = (Call)method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^OSStatus(id me, void *key) {
            return fails ? -34018 : original(me, selector, key); // errSecMissingEntitlement
        }));
        guard = [self storedGuard];
        for (NSString *passphrase in @[kPass, kWrong]) {
            XCTAssertEqual([self check:passphrase with:guard], INKPassphraseKeychainFails, @"gone: %@", gone);
        }
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self.store guardPath]], counter);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self path:@"wallet.enc"]], wallet);

        // The Keychain is no longer the reason once it works.
        fails = NO;
        XCTAssertEqual([self check:kPass with:guard], gone.boolValue ? INKPassphraseTooSoon : INKPassphraseCorrect);
        // What fails next is the disk, and the same guard must say so.
        [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
        XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0500), 0);
        XCTAssertEqual([self check:kPass with:guard], INKPassphraseNotRecorded, @"gone: %@", gone);
        XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0700), 0);
        method_setImplementation(method, (IMP)original);
    }

    // The disk is: the new counter cannot be written, so its key is not even offered.
    INKBruteForceGuard *guard = [self guardAfter:2];
    [self deleteTheDeviceKey];
    XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0500), 0);
    guard = [self storedGuard];
    XCTAssertEqual([self check:kPass with:guard], INKPassphraseNotRecorded);
    XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0700), 0);
}

#pragma mark - More than one screen

// Each screen has a guard of its own, and can outlive another one.
- (void)testAGuardThatWasLoadedEarlierDoesNotForgetWhatAnotherOneCounted {
    INKBruteForceGuard *early = [self guardAfter:2];
    INKBruteForceGuard *other = [self storedGuard];
    XCTAssertEqual([self check:kWrong with:other], INKPassphraseWrong);
    XCTAssertEqual([self check:kWrong with:early], INKPassphraseWrong);
    XCTAssertEqual([early failedAttemptCount], (NSInteger)4);
    XCTAssertEqual([[self storedGuard] failedAttemptCount], (NSInteger)4);
    // The fourth has a delay, which the other one did not know of.
    XCTAssertEqual([self check:kPass with:other], INKPassphraseTooSoon);
    XCTAssertFalse([other isDelayElapsed]);
    XCTAssertEqual([[self storedGuard] failedAttemptCount], (NSInteger)4);
}

- (void)testTwoAttemptsAtTheSameTimeAreBothCounted {
    (void)[self guardAfter:0];
    dispatch_group_t group = dispatch_group_create();
    for (int i = 0; i < 2; i++) {
        INKBruteForceGuard *guard = [self storedGuard];
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            XCTAssertEqual([self check:kWrong with:guard], INKPassphraseWrong);
        });
    }
    XCTAssertEqual(dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC)), 0);
    XCTAssertEqual([[self storedGuard] failedAttemptCount], (NSInteger)2);
}

// The user may erase the wallet and make a new one while a passphrase is still
// being checked for a screen that is gone. The result is about the old wallet.
- (void)testTheResultOfACheckDoesNotCountAgainstAWalletMadeMeanwhile {
    for (NSNumber *before in @[@2, @9]) {
        for (NSNumber *made in @[@NO, @YES]) {
            XCTAssertTrue([self saveWallet]);
            INKBruteForceGuard *guard = [self guardAfter:before.integerValue];
            __block BOOL done = NO;
            [self beforeTheWalletIsDecrypted:^{
                if (done) return;
                done = YES;
                [self.store wipe];
                if (!made.boolValue) return;
                [[self storedGuard] reset];
                XCTAssertTrue([self saveWallet]);
            }];
            [self check:kWrong with:guard];
            XCTAssertTrue(done);
            XCTAssertFalse([guard shouldWipe], @"after %@", before);
            XCTAssertEqual([[self storedGuard] failedAttemptCount], (NSInteger)0, @"after %@", before);
        }
    }
}

// A screen that shows a delay asks its guard now and then whether the attempt
// that caused it has turned out not to count.
- (void)testAGuardFindsWhatAnotherOneWroteSince {
    INKBruteForceGuard *shown = [self guardAfter:8];
    XCTAssertTrue([shown isUpToDate]);
    NSUInteger start = self.counterReads;
    XCTAssertNil([shown guardFromChangedFile], @"Nothing has changed");
    XCTAssertEqual(self.counterReads, start, @"Asked every second, so that must cost nothing");

    // Counted as the check begins: the delay gets longer.
    INKBruteForceGuard *checking = [self storedGuard];
    XCTAssertEqual([checking beginAttempt], INKAttemptRecorded);
    XCTAssertFalse([shown isUpToDate]);
    INKBruteForceGuard *counted = [shown guardFromChangedFile];
    XCTAssertEqual([counted failedAttemptCount], (NSInteger)9);
    XCTAssertGreaterThan([counted remainingDelaySeconds], 3500.0);
    XCTAssertTrue([counted isUpToDate]);
    XCTAssertEqual([shown failedAttemptCount], (NSInteger)8, @"It does not change under the screen using it");

    // What was read is out of date as soon as the file has changed again.
    [checking attemptDoesNotCount];
    XCTAssertFalse([counted isUpToDate]);
    INKBruteForceGuard *restored = [counted guardFromChangedFile];
    XCTAssertEqual([restored failedAttemptCount], (NSInteger)8);
    XCTAssertTrue([restored isDelayElapsed], @"The eighth was long ago");

    XCTAssertEqual([checking beginAttempt], INKAttemptRecorded);
    counted = [restored guardFromChangedFile];
    [checking attemptWasCorrect];
    INKBruteForceGuard *cleared = [counted guardFromChangedFile];
    XCTAssertNotNil(cleared);
    XCTAssertEqual([cleared failedAttemptCount], (NSInteger)0);
    XCTAssertTrue([cleared isDelayElapsed]);

    // It is a guard like any other.
    XCTAssertEqual([self check:kWrong with:cleared], INKPassphraseWrong);
    XCTAssertEqual([[self storedGuard] failedAttemptCount], (NSInteger)1);
}

// Nothing but a state that another guard wrote may shorten a delay.
- (void)testAFileThatCannotBeUnderstoodLeavesTheDelayAsItIs {
    INKBruteForceGuard *shown = [self guardAfter:8];
    [shown setLastAttemptTimestamp:[NSDate date]];
    NSString *path = [self.store guardPath];
    NSData *file = [NSData dataWithContentsOfFile:path];

    XCTAssertTrue([[NSFileManager defaultManager] removeItemAtPath:path error:nil]);
    XCTAssertNil([shown guardFromChangedFile], @"missing");
    XCTAssertFalse([shown isUpToDate]);

    INKBruteForceGuard *other = [self storedGuard];
    [other reset];
    XCTAssertEqual(chmod([path fileSystemRepresentation], 0), 0);
    XCTAssertNil([shown guardFromChangedFile], @"unreadable");
    XCTAssertEqual(chmod([path fileSystemRepresentation], 0600), 0);
    XCTAssertNotNil([shown guardFromChangedFile], @"It is looked at again once it can be read");

    // Asked every second for up to an hour, so each file is tried only once.
    NSMutableData *altered = [file mutableCopy];
    ((uint8_t *)altered.mutableBytes)[altered.length - 1] ^= 1;
    NSData *notAState = [INKSecureStorage encryptData:[@"text" dataUsingEncoding:NSUTF8StringEncoding]
                                        withDeviceKey:[shown deviceKey]];
    for (NSData *bad in @[altered, notAState, [NSData data]]) {
        XCTAssertTrue([bad writeToFile:path atomically:YES]);
        XCTAssertNil([shown guardFromChangedFile]);
        NSUInteger start = self.counterReads;
        XCTAssertNil([shown guardFromChangedFile]);
        XCTAssertEqual(self.counterReads, start);
    }

    // Erasing the wallet is left to the screen whose passphrase was wrong.
    for (int i = 0; i < 10; i++) [other recordFailedAttempt];
    XCTAssertNil([shown guardFromChangedFile], @"a wipe is due");

    XCTAssertEqual([shown failedAttemptCount], (NSInteger)8);
    XCTAssertGreaterThan([shown remainingDelaySeconds], 1700.0);
}

// A wipe deletes the device key, and the next counter gets a new one. Making
// one here could put it in the place of that, and nobody could read the new
// counter: the next wallet would begin with an hour's delay.
- (void)testLookingAtTheFileDuringAWipeMakesNoDeviceKey {
    INKBruteForceGuard *shown = [self guardAfter:8];
    NSData *file = [NSData dataWithContentsOfFile:[self.store guardPath]];
    INKBruteForceGuard *other = [self storedGuard];
    [other recordFailedAttempt];
    NSData *changed = [NSData dataWithContentsOfFile:[self.store guardPath]];
    XCTAssertNotEqualObjects(changed, file, @"Precondition");
    [self.store wipe];
    XCTAssertTrue([changed writeToFile:[self.store guardPath] atomically:YES], @"As if read just before");
    [shown guardFromChangedFile];
    XCTAssertEqual(SecItemCopyMatching((__bridge CFDictionaryRef)@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"com.phrontizo.inkan",
        (__bridge id)kSecAttrAccount: @"device-key",
    }, NULL), (OSStatus)errSecItemNotFound);

    // Nor is the counter of the next wallet understood by a guard of the old one.
    [[self storedGuard] reset];
    XCTAssertNil([shown guardFromChangedFile]);
}

#pragma mark - The device key is gone

- (void)deleteTheDeviceKey {
    XCTAssertEqual(SecItemDelete((__bridge CFDictionaryRef)@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"com.phrontizo.inkan",
        (__bridge id)kSecAttrAccount: @"device-key",
    }), (OSStatus)errSecSuccess);
}

- (void)testDuringTheHourWithoutADeviceKeyNoPassphraseIsTriedOrCounted {
    (void)[self guardAfter:9];
    NSData *wallet = [NSData dataWithContentsOfFile:[self path:@"wallet.enc"]];
    NSData *keys = [NSData dataWithContentsOfFile:[self path:@"keys.enc"]];
    [self deleteTheDeviceKey];
    __block NSUInteger decryptions = 0;
    [self beforeTheWalletIsDecrypted:^{ decryptions++; }];
    NSUInteger derivations = self.derivations;
    INKBruteForceGuard *guard = [self storedGuard];
    NSData *file = [NSData dataWithContentsOfFile:[self.store guardPath]];
    for (int i = 0; i < 12; i++) {
        for (NSString *passphrase in @[kPass, kWrong]) {
            XCTAssertEqual([self check:passphrase with:guard], INKPassphraseTooSoon);
            XCTAssertEqual([self check:passphrase with:[self storedGuard]], INKPassphraseTooSoon);
        }
    }
    XCTAssertEqual(decryptions, (NSUInteger)0);
    XCTAssertEqual(self.derivations, derivations);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self.store guardPath]], file);

    // One typing error after the hour, and then the right one.
    [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSinceNow:-3601]];
    guard = [self storedGuard];
    XCTAssertEqual([self check:kWrong with:guard], INKPassphraseWrong);
    XCTAssertEqual(decryptions, (NSUInteger)1, @"This one is tried");
    XCTAssertGreaterThan(self.derivations, derivations);
    XCTAssertFalse([guard shouldWipe]);
    XCTAssertEqual([[self storedGuard] failedAttemptCount], (NSInteger)1);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self path:@"wallet.enc"]], wallet);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self path:@"keys.enc"]], keys);
    XCTAssertEqual([self check:kPass with:guard], INKPassphraseCorrect);
    XCTAssertEqual([[self storedGuard] failedAttemptCount], (NSInteger)0);

    // The tenth wrong one still erases the wallet.
    guard = [self guardAfter:9];
    XCTAssertEqual([self check:kWrong with:guard], INKPassphraseWrong);
    XCTAssertTrue([guard shouldWipe]);
}

// A wipe deletes the counter and then its key. A guard that has read the counter
// just before must not find the key gone, and leave a new counter behind: the
// next wallet would start with an hour's delay.
- (void)testAWipeWhileACounterIsReadLeavesNothingBehind {
    (void)[self guardAfter:3];
    SEL selector = @selector(loadDeviceKeyFromKeychain:);
    Method method = class_getInstanceMethod([INKBruteForceGuard class], selector);
    typedef OSStatus (*Load)(id, SEL, NSString **);
    Load original = (Load)method_getImplementation(method);
    dispatch_group_t wipe = dispatch_group_create();
    method_setImplementation(method, imp_implementationWithBlock(^OSStatus(id me, NSString **key) {
        dispatch_group_async(wipe, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ [self.store wipe]; });
        // Time enough for the whole wipe, unless it waits.
        dispatch_group_wait(wipe, dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC));
        return original(me, selector, key);
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
    (void)[self storedGuard];
    XCTAssertEqual(dispatch_group_wait(wipe, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)), 0);
    XCTAssertEqualObjects([[NSFileManager defaultManager] contentsOfDirectoryAtPath:self.directory error:nil], @[]);
}

- (void)testAWipeRemovesAHalfWrittenCounterToo {
    NSString *left = [[self.store guardPath] stringByAppendingString:@".tmp"];
    XCTAssertTrue([@"left" writeToFile:left atomically:NO encoding:NSUTF8StringEncoding error:nil]);
    left = [[self.store guardPath] stringByAppendingString:@".new"];
    XCTAssertTrue([@"left" writeToFile:left atomically:NO encoding:NSUTF8StringEncoding error:nil]);
    [self.store wipe];
    XCTAssertEqualObjects([[NSFileManager defaultManager] contentsOfDirectoryAtPath:self.directory error:nil], @[]);
}

@end
