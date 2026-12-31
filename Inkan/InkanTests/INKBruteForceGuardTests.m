#import <XCTest/XCTest.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <unistd.h>
#import <fcntl.h>
#import <sys/stat.h>
#import "INKBruteForceGuard.h"
#import "INKSecureStorage.h"
#import "INKOldFormat.h"

// Expose private methods for testing
@interface INKBruteForceGuard (Testing)
- (NSString *)deviceKey;
- (void)secureDeleteLegacyKeyFile:(NSString *)path;
- (OSStatus)loadDeviceKeyFromKeychain:(NSString **)key;
- (OSStatus)addDeviceKeyToKeychain:(NSString *)key;
@end

typedef OSStatus (*INKLoadKey)(id, SEL, NSString **);
typedef OSStatus (*INKAddKey)(id, SEL, NSString *);
static const OSStatus kMissingEntitlement = -34018;

static void deleteTestKeychainEntry(void) {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"com.phrontizo.inkan",
        (__bridge id)kSecAttrAccount: @"device-key"
    };
    SecItemDelete((__bridge CFDictionaryRef)query);
}

@interface INKBruteForceGuardTests : XCTestCase
@property (nonatomic, strong) INKBruteForceGuard *guard;
@end

@implementation INKBruteForceGuardTests

- (void)setUp {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_guard"];
    NSString *persistPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_guard_persist"];
    NSString *dkPath = [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:@".ink_dk"];
    [[NSFileManager defaultManager] removeItemAtPath:persistPath error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:dkPath error:nil];
    deleteTestKeychainEntry();
    self.guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    [self.guard reset];
}

#pragma mark - A Keychain that fails

/// Replaces a method of INKBruteForceGuard until the test ends.
- (void)replace:(SEL)selector with:(id (^)(IMP original))makeBlock {
    Method method = class_getInstanceMethod([INKBruteForceGuard class], selector);
    IMP original = method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(makeBlock(original)));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];
}

/// The next `count` reads of the device key fail with `status`.
- (void)failTheNextReads:(NSInteger)count with:(OSStatus)status {
    __block NSInteger left = count;
    SEL selector = @selector(loadDeviceKeyFromKeychain:);
    [self replace:selector with:^id(IMP original) {
        return ^OSStatus(id me, NSString **key) {
            return left-- > 0 ? status : ((INKLoadKey)original)(me, selector, key);
        };
    }];
}

- (NSString *)keychainKey {
    CFTypeRef found = NULL;
    SecItemCopyMatching((__bridge CFDictionaryRef)@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"com.phrontizo.inkan",
        (__bridge id)kSecAttrAccount: @"device-key",
        (__bridge id)kSecReturnData: @YES,
    }, &found);
    NSData *data = (__bridge_transfer NSData *)found;
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

/// A counter file that says five wrong ones, the last of them long ago.
- (NSString *)counterFileWithFiveWrongOnes {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"test_guard_" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    for (int i = 0; i < 5; i++) [guard recordFailedAttempt];
    [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
    [self addTeardownBlock:^{ [[NSFileManager defaultManager] removeItemAtPath:path error:nil]; }];
    return path;
}

// Any error but "not found" says nothing about whether there is a key. A new one
// would make the counter file look tampered with, and the wallet would be wiped.
- (void)testAKeychainErrorNeitherWipesNorReplacesTheDeviceKey {
    for (NSNumber *status in @[@(kMissingEntitlement), @(errSecInteractionNotAllowed), @(errSecDecode)]) {
        NSString *path = [self counterFileWithFiveWrongOnes];
        NSString *key = [self keychainKey];
        NSData *file = [NSData dataWithContentsOfFile:path];
        XCTAssertNotNil(key, @"Precondition");

        [self failTheNextReads:1 with:status.intValue];
        INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        XCTAssertFalse([guard shouldWipe], @"%@", status);
        XCTAssertEqualObjects([self keychainKey], key, @"%@", status);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file, @"%@", status);

        // The next attempt starts from the saved count.
        XCTAssertEqual([guard beginAttempt], INKAttemptRecorded, @"%@", status);
        XCTAssertEqual([guard failedAttemptCount], (NSInteger)6, @"%@", status);
        [guard attemptDoesNotCount];
        XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] failedAttemptCount], (NSInteger)5, @"%@", status);
    }
}

- (void)testNoAttemptIsAllowedWhileTheSavedCountCannotBeRead {
    NSString *path = [self counterFileWithFiveWrongOnes];
    NSData *file = [NSData dataWithContentsOfFile:path];
    [self failTheNextReads:4 with:kMissingEntitlement];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    for (int i = 0; i < 3; i++) XCTAssertEqual([guard beginAttempt], INKAttemptNotRecorded);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file);
    XCTAssertEqual([guard beginAttempt], INKAttemptRecorded, @"The Keychain works again");
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)6);
}

- (void)testAKeychainErrorLeavesTheLegacyKeyFileAlone {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_guard_legacy_error"];
    NSString *legacy = [NSTemporaryDirectory() stringByAppendingPathComponent:@".ink_dk"];
    NSString *key = [self keychainKey];
    XCTAssertTrue([@"legacy key" writeToFile:legacy atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    [self failTheNextReads:1 with:kMissingEntitlement];
    XCTAssertNil([[[INKBruteForceGuard alloc] initWithStoragePath:path] deviceKey]);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:legacy]);
    XCTAssertEqualObjects([self keychainKey], key);
    [[NSFileManager defaultManager] removeItemAtPath:legacy error:nil];
}

// Another guard has made the key since this one looked.
- (void)testAKeyThatAnotherGuardHasMadeIsUsedAndNotReplaced {
    NSString *path = [self counterFileWithFiveWrongOnes];
    NSString *key = [self keychainKey];
    [self failTheNextReads:1 with:errSecItemNotFound];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqualObjects([self keychainKey], key);
    XCTAssertEqualObjects([guard deviceKey], key);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)5);
}

- (void)testCannotKeepCountOnlyWithoutADeviceKeyAndACounter {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"test_guard_" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    XCTAssertFalse([[[INKBruteForceGuard alloc] initWithStoragePath:path] cannotKeepCount], @"The Keychain works");
    NSString *counter = [self counterFileWithFiveWrongOnes];
    [self failTheNextReads:NSIntegerMax with:kMissingEntitlement];
    XCTAssertTrue([[[INKBruteForceGuard alloc] initWithStoragePath:path] cannotKeepCount]);
    XCTAssertFalse([[[INKBruteForceGuard alloc] initWithStoragePath:counter] cannotKeepCount],
        @"There is a count, and no attempt is allowed without it");
}

#pragma mark - The device key is gone

static const NSTimeInterval kHour = 3600;

/// Where the new counter waits until its key is in the Keychain.
- (NSString *)waitingFileFor:(NSString *)path {
    return [path stringByAppendingString:@".new"];
}

- (void)assertAnHourWithoutACount:(INKBruteForceGuard *)guard what:(NSString *)what {
    XCTAssertFalse([guard shouldWipe], @"%@", what);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)0, @"%@", what);
    XCTAssertFalse([guard isDelayElapsed], @"%@", what);
    XCTAssertGreaterThan([guard remainingDelaySeconds], kHour - 60, @"%@", what);
    XCTAssertLessThanOrEqual([guard remainingDelaySeconds], kHour, @"%@", what);
    XCTAssertNotNil([guard lostCountWarning], @"%@", what);
    XCTAssertNil([guard wipeWarning], @"%@", what);
    XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon, @"%@", what);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)0, @"%@", what);
}

// Nobody has touched the counter file, so this is not tampering.
- (void)testAMissingDeviceKeyCausesAnHoursDelayAndNoWipe {
    for (NSNumber *count in @[@0, @5, @9, @10]) {
        NSString *path = [self counterFileWithFiveWrongOnes];
        INKBruteForceGuard *before = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        [before setValue:count forKey:@"attempts"];
        [before setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
        XCTAssertNil([before lostCountWarning]);
        NSString *oldKey = [self keychainKey];
        deleteTestKeychainEntry();

        INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        [self assertAnHourWithoutACount:guard what:count.description];
        NSString *key = [self keychainKey];
        XCTAssertEqual(key.length, (NSUInteger)64);
        XCTAssertNotEqualObjects(key, oldKey);

        // It is on the disk: ending the app neither ends the hour nor starts it again.
        NSDate *began = [guard valueForKey:@"lastAttempt"];
        NSData *file = [NSData dataWithContentsOfFile:path];
        usleep(20000);
        for (int i = 0; i < 2; i++) {
            INKBruteForceGuard *next = [[INKBruteForceGuard alloc] initWithStoragePath:path];
            [self assertAnHourWithoutACount:next what:@"after a restart"];
            XCTAssertEqualWithAccuracy([[next valueForKey:@"lastAttempt"] timeIntervalSinceDate:began], 0, 0.001);
        }
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file, @"Nothing is counted");
        XCTAssertEqualObjects([self keychainKey], key);
        XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:[self waitingFileFor:path]]);
    }
}

/// A guard whose hour began so long ago.
- (NSString *)counterFileWithoutAKeySince:(NSTimeInterval)ago {
    NSString *path = [self counterFileWithFiveWrongOnes];
    deleteTestKeychainEntry();
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSinceNow:-ago]];
    return path;
}

- (void)testAfterTheHourTheCountStartsFromZero {
    NSString *path = [self counterFileWithoutAKeySince:kHour - 30];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon);
    XCTAssertLessThanOrEqual([guard remainingDelaySeconds], 30);

    // Three wrong ones without a delay, and the fourth costs 30 seconds.
    path = [self counterFileWithoutAKeySince:kHour + 1];
    for (NSInteger i = 1; i <= 4; i++) {
        guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        XCTAssertNil([guard lostCountWarning]);
        XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
        XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] failedAttemptCount], i, @"Counted at once");
        [guard attemptWasWrong];
        XCTAssertEqual([guard failedAttemptCount], i);
        XCTAssertFalse([guard shouldWipe]);
        XCTAssertEqual([guard requiredDelaySeconds], i < 4 ? 0 : 30);
        XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] requiredDelaySeconds], i < 4 ? 0 : 30);
    }

    // Whatever else comes of the first attempt, the hour does not come back.
    for (NSNumber *correct in @[@YES, @NO]) {
        path = [self counterFileWithoutAKeySince:kHour + 1];
        guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
        if (correct.boolValue) [guard attemptWasCorrect]; else [guard attemptDoesNotCount];
        for (INKBruteForceGuard *each in @[guard, [[INKBruteForceGuard alloc] initWithStoragePath:path]]) {
            XCTAssertEqual([each failedAttemptCount], (NSInteger)0);
            XCTAssertEqual([each requiredDelaySeconds], 0, @"%@", correct);
        }
    }
}

// The same rules as for the delays after wrong passphrases.
- (void)testTheHourStartsAgainOnceIfTheClockWasSetBackAndEnds {
    NSString *path = [self counterFileWithoutAKeySince:-86400.0 * 365];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    [self assertAnHourWithoutACount:guard what:@"set back by a year"];
    NSDate *began = [guard valueForKey:@"lastAttempt"];
    XCTAssertLessThanOrEqual([began timeIntervalSinceNow], 0);
    usleep(20000);
    INKBruteForceGuard *next = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqualWithAccuracy([[next valueForKey:@"lastAttempt"] timeIntervalSinceDate:began], 0, 0.001);

    [next setValue:[NSDate dateWithTimeIntervalSinceNow:60] forKey:@"lastAttempt"];
    XCTAssertFalse([next isDelayElapsed], @"Nor does it end while the app runs");
    XCTAssertEqual([next remainingDelaySeconds], kHour);
}

- (void)testAKeyInTheLegacyFileIsNotGone {
    NSString *legacy = [NSTemporaryDirectory() stringByAppendingPathComponent:@".ink_dk"];
    [self addTeardownBlock:^{ [[NSFileManager defaultManager] removeItemAtPath:legacy error:nil]; }];
    for (NSNumber *readable in @[@YES, @NO]) {
        NSString *path = [self counterFileWithFiveWrongOnes];
        NSData *file = [NSData dataWithContentsOfFile:path];
        NSString *key = [self keychainKey];
        XCTAssertTrue([key writeToFile:legacy atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        deleteTestKeychainEntry();
        if (!readable.boolValue) XCTAssertEqual(chmod([legacy fileSystemRepresentation], 0), 0);
        INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        XCTAssertNil([guard lostCountWarning]);
        XCTAssertFalse([guard shouldWipe]);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file);
        if (!readable.boolValue) {
            XCTAssertEqual([guard beginAttempt], INKAttemptNotRecorded);
            XCTAssertNil([self keychainKey], @"A new one would hide the one in the file");
            XCTAssertEqual(chmod([legacy fileSystemRepresentation], 0600), 0);
            XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
            [guard attemptDoesNotCount];
        }
        XCTAssertEqual([guard failedAttemptCount], (NSInteger)5);
        XCTAssertEqualObjects([self keychainKey], key);
    }
}

// Without the new key the old counter must stay as it is: its key may come back,
// for example when the app is signed properly again.
- (void)testNothingChangesIfTheNewKeyCannotBeStored {
    NSString *path = [self counterFileWithFiveWrongOnes];
    NSData *file = [NSData dataWithContentsOfFile:path];
    deleteTestKeychainEntry();
    __block BOOL fails = YES;
    SEL selector = @selector(addDeviceKeyToKeychain:);
    [self replace:selector with:^id(IMP original) {
        return ^OSStatus(id me, NSString *key) {
            return fails ? kMissingEntitlement : ((INKAddKey)original)(me, selector, key);
        };
    }];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    for (int i = 0; i < 3; i++) {
        XCTAssertFalse([guard shouldWipe]);
        XCTAssertFalse([guard cannotKeepCount], @"That would allow any number of attempts");
        XCTAssertEqual([guard beginAttempt], INKAttemptNotRecorded);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file);
        XCTAssertNil([self keychainKey]);
    }
    fails = NO;
    XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon, @"The Keychain works again");
    [self assertAnHourWithoutACount:guard what:@"the hour begins now"];
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"on the disk"];
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:[self waitingFileFor:path]]);
}

// The Keychain service can be interrupted after it has saved the key and before
// it answers, and a second try then finds the key there. The new counter is the
// only one that this key opens.
- (void)testAKeyThatIsStoredInSpiteOfAnErrorDoesNotWipe {
    __block OSStatus answer = errSecSuccess;
    SEL selector = @selector(addDeviceKeyToKeychain:);
    [self replace:selector with:^id(IMP original) {
        return ^OSStatus(id me, NSString *key) {
            OSStatus status = ((INKAddKey)original)(me, selector, key);
            return answer == errSecSuccess ? status : answer;
        };
    }];
    for (NSNumber *error in @[@(errSecNotAvailable), @(errSecDuplicateItem)]) {
        for (NSNumber *restarts in @[@NO, @YES]) {
            NSString *what = [NSString stringWithFormat:@"%@, restarts %@", error, restarts];
            NSString *path = [self counterFileWithFiveWrongOnes];
            deleteTestKeychainEntry();
            answer = error.intValue;
            INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
            answer = errSecSuccess;
            NSDate *loaded = [NSDate date];
            NSString *key = [self keychainKey];
            XCTAssertNotNil(key, @"Precondition");
            XCTAssertFalse([guard shouldWipe], @"%@", what);
            // The key is known to be there: no need to wait for the next attempt.
            if (error.intValue == errSecDuplicateItem) [self assertAnHourWithoutACount:guard what:what];
            usleep(20000);

            if (restarts.boolValue) guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
            XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon, @"%@", what);
            [self assertAnHourWithoutACount:guard what:what];
            XCTAssertEqual([[guard valueForKey:@"lastAttempt"] compare:loaded], NSOrderedAscending, @"%@", what);
            [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:what];
            XCTAssertEqualObjects([self keychainKey], key, @"%@", what);
            XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:[self waitingFileFor:path]], @"%@", what);
        }
    }
}

- (void)testNoKeyIsMadeIfTheNewCounterCannotBeWritten {
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES
                                                             attributes:nil error:nil]);
    [self addTeardownBlock:^{ [[NSFileManager defaultManager] removeItemAtPath:directory error:nil]; }];
    NSString *path = [directory stringByAppendingPathComponent:@"counter"];
    NSData *file = [NSData dataWithContentsOfFile:[self counterFileWithFiveWrongOnes]];
    XCTAssertTrue([file writeToFile:path atomically:YES]);
    deleteTestKeychainEntry();
    XCTAssertEqual(chmod([directory fileSystemRepresentation], 0500), 0);
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertFalse([guard shouldWipe]);
    XCTAssertEqual([guard beginAttempt], INKAttemptNotRecorded);
    XCTAssertNil([self keychainKey], @"The old counter would look tampered with under a new key");
    XCTAssertEqual(chmod([directory fileSystemRepresentation], 0), 0);
    XCTAssertFalse([guard cannotKeepCount], @"The counter may be there");
    XCTAssertEqual(chmod([directory fileSystemRepresentation], 0700), 0);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file);
    XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon);
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"on the disk"];
}

// The new key and the new counter cannot be stored in one step. A key without
// its counter would make the old counter look tampered with.
- (void)testStoppingTheAppWhileTheKeyIsReplacedDoesNotWipe {
    for (NSNumber *stored in @[@NO, @YES]) {
        NSString *path = [self counterFileWithFiveWrongOnes];
        deleteTestKeychainEntry();
        __block BOOL stops = YES;
        SEL selector = @selector(addDeviceKeyToKeychain:);
        [self replace:selector with:^id(IMP original) {
            return ^OSStatus(id me, NSString *key) {
                if (stops && !stored.boolValue) [NSException raise:@"INKStopped" format:@"before"];
                OSStatus status = ((INKAddKey)original)(me, selector, key);
                if (stops) [NSException raise:@"INKStopped" format:@"after"];
                return status;
            };
        }];
        XCTAssertThrowsSpecificNamed((void)[[INKBruteForceGuard alloc] initWithStoragePath:path], NSException, @"INKStopped");
        stops = NO;
        NSDate *stopped = [NSDate date];
        XCTAssertEqual([self keychainKey] != nil, stored.boolValue, @"Precondition");
        usleep(20000);

        INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        [self assertAnHourWithoutACount:guard what:stored.description];
        // Once the key was stored, so was the hour.
        NSDate *began = [guard valueForKey:@"lastAttempt"];
        XCTAssertEqual([began compare:stopped] == NSOrderedAscending, stored.boolValue);
        [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"again"];
        XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:[self waitingFileFor:path]]);
    }
}

// The key is stored, but the old counter cannot be replaced for now.
- (void)testTheNewCounterWaitsUntilItCanReplaceTheOldOne {
    NSString *path = [self counterFileWithFiveWrongOnes];
    deleteTestKeychainEntry();
    XCTAssertEqual(chflags([path fileSystemRepresentation], UF_IMMUTABLE), 0);
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    NSString *key = [self keychainKey];
    XCTAssertNotNil(key, @"Precondition");
    for (int i = 0; i < 2; i++) {
        XCTAssertFalse([guard shouldWipe]);
        XCTAssertEqual([guard beginAttempt], INKAttemptNotRecorded);
        guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    }
    XCTAssertEqual(chflags([path fileSystemRepresentation], 0), 0);
    XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon);
    [self assertAnHourWithoutACount:guard what:@"replaced"];
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"on the disk"];
    XCTAssertEqualObjects([self keychainKey], key);
}

// A file next to the counter must not become a way round the tampering check.
- (void)testAWaitingCounterIsUsedOnlyIfItSaysThatTheKeyWasGone {
    NSString *path = [self counterFileWithFiveWrongOnes];
    NSData *ordinary = [NSData dataWithContentsOfFile:path];
    NSMutableData *altered = [ordinary mutableCopy];
    ((uint8_t *)altered.mutableBytes)[altered.length - 1] ^= 1;
    for (NSData *waiting in @[ordinary, altered, [NSData data]]) {
        XCTAssertTrue([altered writeToFile:path atomically:YES]);
        XCTAssertTrue([waiting writeToFile:[self waitingFileFor:path] atomically:YES]);
        XCTAssertTrue([[[INKBruteForceGuard alloc] initWithStoragePath:path] shouldWipe]);
    }
    [[NSFileManager defaultManager] removeItemAtPath:[self waitingFileFor:path] error:nil];
}

// The first answer of the Keychain is an error; the next one is that there is
// no key. A key made then, without a counter, would lead to the wipe.
- (void)testNoKeyIsMadeForACounterThatHasNotBeenReplaced {
    NSString *path = [self counterFileWithFiveWrongOnes];
    deleteTestKeychainEntry();
    [self failTheNextReads:1 with:kMissingEntitlement];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertFalse([guard cannotKeepCount]);
    XCTAssertNil([self keychainKey]);
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"next"];
}

- (void)testSeveralGuardsThatFindNoKeyAtTheSameTimeAgree {
    for (int round = 0; round < 20; round++) {
        NSString *path = [self counterFileWithFiveWrongOnes];
        deleteTestKeychainEntry();
        NSMutableArray *guards = [NSMutableArray array];
        dispatch_group_t group = dispatch_group_create();
        for (int i = 0; i < 4; i++) {
            dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
                @synchronized(guards) { [guards addObject:guard]; }
            });
        }
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        [guards addObject:[[INKBruteForceGuard alloc] initWithStoragePath:path]];
        for (INKBruteForceGuard *guard in guards) [self assertAnHourWithoutACount:guard what:@"one of several"];
    }
}

// An older counter file holds these three values and no others.
- (void)testAnOlderCounterFileKeepsItsCount {
    NSString *path = [self counterFileWithFiveWrongOnes];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSData *state = [NSKeyedArchiver archivedDataWithRootObject:
        @{@"attempts": @8, @"lastAttempt": @1000.5, @"undecided": @YES}];
#pragma clang diagnostic pop
    XCTAssertTrue([[INKSecureStorage encryptData:state withDeviceKey:[self keychainKey]] writeToFile:path atomically:YES]);
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)8);
    XCTAssertEqual([guard requiredDelaySeconds], 1800);
    XCTAssertTrue([guard isDelayElapsed]);
    XCTAssertNil([guard lostCountWarning]);
    XCTAssertEqualObjects([guard valueForKey:@"undecided"], @YES);
}

#pragma mark - Counting and delays

- (void)testFirstThreeAttemptsHaveNoDelay {
    for (int i = 0; i < 3; i++) {
        [self.guard recordFailedAttempt];
        XCTAssertEqual([self.guard requiredDelaySeconds], 0);
    }
}

- (void)testFourthAttemptRequires30Seconds {
    for (int i = 0; i < 4; i++) [self.guard recordFailedAttempt];
    XCTAssertEqual([self.guard requiredDelaySeconds], 30);
}

- (void)testTenthAttemptTriggersWipe {
    for (int i = 0; i < 10; i++) [self.guard recordFailedAttempt];
    XCTAssertTrue([self.guard shouldWipe]);
}

- (void)testSuccessfulUnlockResetsCounter {
    for (int i = 0; i < 5; i++) [self.guard recordFailedAttempt];
    [self.guard recordSuccessfulUnlock];
    XCTAssertEqual([self.guard failedAttemptCount], 0);
    XCTAssertEqual([self.guard requiredDelaySeconds], 0);
}

- (void)testClockRewindDoesNotAdvanceTimer {
    for (int i = 0; i < 4; i++) [self.guard recordFailedAttempt];
    [self.guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSinceNow:3600]];
    XCTAssertFalse([self.guard isDelayElapsed],
                   @"Clock went backwards — delay should NOT be considered elapsed");
}

- (INKBruteForceGuard *)guardAt:(NSString *)path after:(int)count at:(NSDate *)last {
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    [guard reset];
    for (int i = 0; i < count; i++) [guard recordFailedAttempt];
    [guard setLastAttemptTimestamp:last];
    return [[INKBruteForceGuard alloc] initWithStoragePath:path];
}

// The phone has no way to set its clock but by hand, so it is wrong at times.
- (void)testAnAttemptInTheFutureWithoutADelayBlocksNothing {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_guard_persist"];
    INKBruteForceGuard *guard = [self guardAt:path after:1 at:[NSDate dateWithTimeIntervalSinceNow:86400 * 365]];
    XCTAssertTrue([guard isDelayElapsed]);
    XCTAssertEqual([guard remainingDelaySeconds], 0);
    XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);

    [self.guard recordFailedAttempt];
    [self.guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSinceNow:3600]];
    XCTAssertTrue([self.guard isDelayElapsed], @"Not even before the file is loaded again");
}

- (void)testADelayFromTheFutureStartsAgainOnceAndEnds {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_guard_persist"];
    INKBruteForceGuard *guard = [self guardAt:path after:4 at:[NSDate dateWithTimeIntervalSinceNow:86400 * 365]];
    XCTAssertFalse([guard isDelayElapsed]);
    XCTAssertLessThanOrEqual([guard remainingDelaySeconds], 30);
    XCTAssertGreaterThan([guard remainingDelaySeconds], 25);
    NSDate *last = [guard valueForKey:@"lastAttempt"];
    XCTAssertLessThanOrEqual([last timeIntervalSinceNow], 0);

    usleep(300000);
    INKBruteForceGuard *next = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqualWithAccuracy([[next valueForKey:@"lastAttempt"] timeIntervalSinceDate:last], 0, 0.001,
        @"It does not start again");
    XCTAssertLessThan([next remainingDelaySeconds], 29.8);
    XCTAssertEqual([next failedAttemptCount], (NSInteger)4);
}

- (void)testNinthAttemptDoesNotWipe {
    for (int i = 0; i < 9; i++) [self.guard recordFailedAttempt];
    XCTAssertFalse([self.guard shouldWipe], @"Wipe only at 10, not 9");
    XCTAssertEqual([self.guard requiredDelaySeconds], 3600, @"9th attempt = 1 hour delay");
}

- (void)testEscalatingDelayValues {
    NSTimeInterval expected[] = {0, 0, 0, 30, 60, 300, 900, 1800, 3600, 0};
    for (int i = 0; i < 10; i++) {
        [self.guard recordFailedAttempt];
        XCTAssertEqual([self.guard requiredDelaySeconds], expected[i],
                       @"Delay mismatch at attempt %d", i + 1);
    }
}

- (void)testResetAfterPartialAttemptsAllowsFreshStart {
    for (int i = 0; i < 7; i++) [self.guard recordFailedAttempt];
    [self.guard reset];
    XCTAssertEqual([self.guard failedAttemptCount], 0);
    XCTAssertFalse([self.guard shouldWipe]);
    // Can do 3 more without delay
    for (int i = 0; i < 3; i++) {
        [self.guard recordFailedAttempt];
        XCTAssertEqual([self.guard requiredDelaySeconds], 0);
    }
}

- (void)testPersistenceAcrossInstances {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_guard_persist"];
    INKBruteForceGuard *guard1 = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    [guard1 reset];
    for (int i = 0; i < 5; i++) [guard1 recordFailedAttempt];
    XCTAssertEqual([guard1 failedAttemptCount], 5);

    // New instance from same path should load persisted state
    INKBruteForceGuard *guard2 = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard2 failedAttemptCount], 5, @"State should persist across instances");
}

- (void)testDeviceKeyIsNotBundleIdentifier {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_guard_key"];
    INKBruteForceGuard *g = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    NSString *key = [g deviceKey];
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"com.phrontizo.inkan";
    XCTAssertFalse([key isEqualToString:bundleId],
        @"Device key should use Keychain, not bare bundle identifier");
    // Key should be consistent across calls
    NSString *key2 = [g deviceKey];
    XCTAssertEqualObjects(key, key2, @"Device key should be stable");
}

- (void)testDeviceKeyNeverFallsBackToBundleIdentifier {
    // Verify that deviceKey can only return a random hex string or nil,
    // never the predictable bundle identifier. This guards against
    // entropy exhaustion attacks (issue #94).
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_guard_no_fallback"];
    // Clean up any pre-existing device key from Keychain
    deleteTestKeychainEntry();

    INKBruteForceGuard *g = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    NSString *key = [g deviceKey];

    // The key must either be nil (secure failure) or a 64-char hex string
    // (32 random bytes). It must NEVER be the bundle identifier.
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"com.phrontizo.inkan";
    NSString *hardcoded = @"com.phrontizo.inkan";
    if (key != nil) {
        XCTAssertFalse([key isEqualToString:bundleId],
            @"Device key must not fall back to bundle identifier");
        XCTAssertFalse([key isEqualToString:hardcoded],
            @"Device key must not fall back to hardcoded bundle identifier");
        XCTAssertEqual(key.length, 64u,
            @"Device key must be 64-char hex (32 random bytes), got length %lu",
            (unsigned long)key.length);
    }
    // nil is acceptable — it means secure random failed and code refused
    // to use a predictable fallback

    // Clean up
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    deleteTestKeychainEntry();
}

- (void)testAttemptsAboveTableSizeReturnMaxDelay {
    // Issue #140: when attempts exceed kDelayTableSize, requiredDelaySeconds
    // returned 0, effectively disabling brute-force protection.
    // It should return the maximum delay (3600s = 1 hour) instead.
    for (int i = 0; i < 15; i++) [self.guard recordFailedAttempt];
    XCTAssertEqual([self.guard requiredDelaySeconds], 3600,
                   @"Attempts beyond table size must return max delay, not 0");
}

- (void)testBundleIdEncryptedFileTriggersMaxAttemptsNotMigration {
    // Issue 346: An attacker who can write to the guard file path could craft
    // a ciphertext encrypted with the known bundle identifier and inject an
    // arbitrary attempt count (e.g., zero), resetting the brute-force counter.
    // The legacy fallback that attempted decryption with the bundle ID must be
    // removed. Files encrypted with the bundle ID should be treated as tampered.
    NSString *path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"test_guard_bundle_id_attack"];

    // Clean slate. There is a device key: without one it would not be tampering.
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    XCTAssertNotNil([self.guard deviceKey]);

    // Simulate an attacker crafting a guard file encrypted with the predictable
    // bundle identifier, setting attempts to 0 (counter reset attack).
    NSString *bundleKey = [[NSBundle mainBundle] bundleIdentifier] ?: @"com.phrontizo.inkan";
    NSDictionary *attackerState = @{@"attempts": @(0),
                                     @"lastAttempt": [NSNull null]};
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSData *plaintext = [NSKeyedArchiver archivedDataWithRootObject:attackerState];
#pragma clang diagnostic pop
    NSData *attackerEncrypted = [INKSecureStorage encryptData:plaintext withDeviceKey:bundleKey];
    [attackerEncrypted writeToFile:path atomically:YES];

    // Load the guard. It must NOT decrypt with the bundle ID and must treat
    // the file as tampered (max attempts = wipe threshold).
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];

    XCTAssertTrue([guard shouldWipe],
        @"Bundle-ID-encrypted file must trigger tamper detection, not reset counter to 0");
    XCTAssertEqual([guard failedAttemptCount], 10,
        @"Tampered guard file must set attempts to max (wipe threshold)");

    // Clean up
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    deleteTestKeychainEntry();
}

- (void)testLegacyKeyEncryptedFileTriggersTamperDetection {
    // Updated from Issue 242 migration test. After Issue 346, the legacy
    // bundle-ID fallback was removed because it allowed a brute-force counter
    // reset attack. Files encrypted with the legacy key are now treated as
    // tampered (max attempts) rather than migrated.
    NSString *path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"test_guard_legacy_tamper"];

    // Clean slate. There is a device key: without one it would not be tampering.
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    XCTAssertNotNil([self.guard deviceKey]);

    // Write a guard file encrypted with the legacy bundle-id key (simulates
    // a file written by an older version of the app before Keychain migration).
    NSString *legacyKey = [[NSBundle mainBundle] bundleIdentifier] ?: @"com.phrontizo.inkan";
    NSDictionary *state = @{@"attempts": @(3),
                             @"lastAttempt": @([[NSDate date] timeIntervalSince1970])};
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSData *plaintext = [NSKeyedArchiver archivedDataWithRootObject:state];
#pragma clang diagnostic pop
    NSData *legacyEncrypted = [INKSecureStorage encryptData:plaintext withPassphrase:legacyKey];
    [legacyEncrypted writeToFile:path atomically:YES];

    // Load the guard. Since Issue 346 removed the legacy-key fallback,
    // this must fail to decrypt and trigger tamper detection (max attempts).
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];

    XCTAssertTrue([guard shouldWipe],
        @"Legacy-key file must trigger tamper detection (no fallback to bundle ID)");
    XCTAssertEqual([guard failedAttemptCount], 10,
        @"Legacy-key file must set attempts to max (wipe threshold)");

    // Clean up
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    deleteTestKeychainEntry();
}

- (void)testCorruptedArchiveDataDoesNotCrash {
    // Write a valid encrypted file that contains non-archive data.
    // When decrypted, NSKeyedUnarchiver should not crash the app.
    NSString *path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"test_guard_corrupt_archive"];

    // Create a guard first to generate the device key in Keychain
    INKBruteForceGuard *setupGuard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    [setupGuard reset];
    NSString *deviceKey = [setupGuard deviceKey];

    // Now encrypt garbage data (not a valid NSKeyedArchiver archive) with the device key
    NSData *garbage = [@"this is not a valid archive" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *encrypted = [INKSecureStorage encryptData:garbage withDeviceKey:deviceKey];
    [encrypted writeToFile:path atomically:YES];

    // Loading this corrupted guard file should not crash and should treat
    // the data as tampered (max attempts) to prevent brute-force counter reset.
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertTrue([guard shouldWipe],
        @"Corrupted archive data must trigger wipe (treat as tampered), not reset to 0");

    // Clean up
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    deleteTestKeychainEntry();
}

- (void)testDeviceKeyStoredUnderPhrontizoService {
    // The device key must live under the com.phrontizo.inkan Keychain
    // service (account device-key). Under another name an update would not
    // find it.
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_guard_service"];
    deleteTestKeychainEntry();

    INKBruteForceGuard *g = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    [g recordFailedAttempt];
    XCTAssertNotNil([g deviceKey], @"Precondition: guard must have a device key");

    NSString *stored = [self keychainKey];

    // Clean up before asserting
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    deleteTestKeychainEntry();

    XCTAssertEqualObjects(stored, [g deviceKey],
        @"Device key must be stored under service com.phrontizo.inkan");
}

- (void)testSecureDeleteLegacyKeyFileOverwritesContentBeforeUnlink {
    // Issue 391: secureDeleteLegacyKeyFile: must overwrite file content AND
    // fsync before unlink so the overwrite reaches disk.
    // We create a hard-link to the same inode so we can read the inode's
    // content after the original path is unlinked — the data should be random,
    // not the original sensitive content.
    NSString *dir = NSTemporaryDirectory();
    NSString *path = [dir stringByAppendingPathComponent:@"test_legacy_key_overwrite"];
    NSString *linkPath = [dir stringByAppendingPathComponent:@"test_legacy_key_overwrite_link"];

    // Remove any leftovers
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:linkPath error:nil];

    // Write known content
    NSString *sensitive = @"sensitive key material AAAA";
    NSData *original = [sensitive dataUsingEncoding:NSUTF8StringEncoding];
    BOOL wrote = [original writeToFile:path atomically:NO];
    XCTAssertTrue(wrote, @"Precondition: must be able to write test file");

    // Create a hard link so we can read the inode after unlink
    int linked = link([path fileSystemRepresentation], [linkPath fileSystemRepresentation]);
    XCTAssertEqual(linked, 0, @"Precondition: hard link must succeed");

    // Call the method under test
    [self.guard secureDeleteLegacyKeyFile:path];

    // Original path must be gone
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:path],
                   @"secureDeleteLegacyKeyFile: must remove the file");

    // Read through the hard link — if the overwrite happened, the data must
    // differ from the original sensitive content
    NSData *afterData = [NSData dataWithContentsOfFile:linkPath];
    XCTAssertNotNil(afterData, @"Hard link must be readable (inode still alive)");
    if (afterData) {
        NSString *afterString = [[NSString alloc] initWithData:afterData encoding:NSUTF8StringEncoding];
        XCTAssertFalse([sensitive isEqualToString:afterString ?: @""],
                       @"File content must be overwritten with random data before unlink");
    }

    // Cleanup
    [[NSFileManager defaultManager] removeItemAtPath:linkPath error:nil];
}

@end
