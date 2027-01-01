#import <XCTest/XCTest.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <unistd.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <time.h>
#import "INKBruteForceGuard.h"
#import "INKSecureStorage.h"
#import "INKOldFormat.h"

// Expose private methods for testing
@interface INKBruteForceGuard (Testing)
- (NSString *)deviceKey;
- (void)secureDeleteLegacyKeyFile:(NSString *)path;
- (OSStatus)loadDeviceKeyFromKeychain:(NSString **)key;
- (OSStatus)addDeviceKeyToKeychain:(NSString *)key;
+ (NSTimeInterval)uptime;
+ (BOOL)readStart:(struct timeval *)start time:(struct timeval *)now;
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
    [self addTeardownBlock:^{
        chflags([path fileSystemRepresentation], 0);
        for (NSString *file in @[path, [path stringByAppendingString:@".new"]]) {
            [[NSFileManager defaultManager] removeItemAtPath:file error:nil];
        }
    }];
    return path;
}

// Any error but "not found" says nothing about whether there is a key. A new one
// would make the counter file unreadable for good, and the count would be lost.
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

#pragma mark - A counter file that cannot be read

- (void)makeUnreadable:(NSString *)path {
    XCTAssertEqual(chmod([path fileSystemRepresentation], 0), 0);
}

- (void)makeReadable:(NSString *)path {
    XCTAssertEqual(chmod([path fileSystemRepresentation], 0600), 0);
}

// It may be readable again a moment later, and then its count must still be there.
- (void)testAnUnreadableCounterIsNotTakenForNoCounter {
    NSString *path = [self counterFileWithFiveWrongOnes];
    NSData *contents = [NSData dataWithContentsOfFile:path];
    NSString *key = [self keychainKey];
    [self makeUnreadable:path];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    for (int i = 0; i < 3; i++) {
        [self assertAnHourWithoutACount:guard what:@"unreadable"];
        XCTAssertFalse([guard cannotKeepCount], @"That would allow any number of attempts");
        XCTAssertFalse([guard keychainFails]);
    }
    [self makeReadable:path];
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], contents);
    XCTAssertEqual([[guard guardFromChangedFile] failedAttemptCount], (NSInteger)5, @"An open screen finds it too");
    XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)6);
    XCTAssertEqualObjects([self keychainKey], key);
}

// This guard was made when there was no counter yet.
- (void)testACounterThatAppearsAndCannotBeReadIsNotOverwritten {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"test_guard_" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    [self addTeardownBlock:^{
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        [[NSFileManager defaultManager] removeItemAtPath:[path stringByAppendingString:@".new"] error:nil];
    }];
    INKBruteForceGuard *early = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertTrue([early isUpToDate], @"There is none, and it knows of none");
    INKBruteForceGuard *other = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    [other recordFailedAttempt];
    [other recordFailedAttempt];
    [self makeUnreadable:path];
    XCTAssertFalse([early isUpToDate]);
    XCTAssertEqual([early beginAttempt], INKAttemptTooSoon);
    [self makeReadable:path];
    XCTAssertEqual([early beginAttempt], INKAttemptRecorded);
    XCTAssertEqual([early failedAttemptCount], (NSInteger)3);
}

// A bad block, or a file that belongs to root since somebody copied files back. The
// owner could never open the wallet again. Whoever can do this can also delete the
// file, so it gives nobody anything.
- (void)testACounterThatStaysUnreadableIsReplacedAfterAnHour {
    __block NSTimeInterval uptime = 5000;
    [self setTheUptimeTo:^NSTimeInterval { return uptime; }];
    NSString *path = [self counterFileWithFiveWrongOnes];
    NSString *key = [self keychainKey];
    [self makeUnreadable:path];
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"at once"];

    // Neither ending the app nor trying again and again starts the hour anew.
    uptime += kHour - 10;
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard remainingDelaySeconds], 10);
    for (int i = 0; i < 2; i++) XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon);
    XCTAssertNil([NSData dataWithContentsOfFile:path], @"Still the old one");

    uptime += 10;
    XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)1);
    [guard attemptWasWrong];
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] failedAttemptCount], (NSInteger)1, @"On the disk");
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:[self waitingFileFor:path]]);
    XCTAssertEqualObjects([self keychainKey], key);
}

- (void)testARestartStartsTheHourOfAnUnreadableCounterAgainOnce {
    __block NSTimeInterval uptime = 5000;
    [self setTheUptimeTo:^NSTimeInterval { return uptime; }];
    NSString *path = [self counterFileWithFiveWrongOnes];
    [self makeUnreadable:path];
    (void)[[INKBruteForceGuard alloc] initWithStoragePath:path];
    uptime = 100;
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"restarted"];
    uptime = 200;
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], kHour - 100, @"On the disk");
    uptime = 100 + kHour;
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] beginAttempt], INKAttemptRecorded);
}

// The hour that began then has nothing to say about the next time.
- (void)testAnHourThatWasNotNeededIsForgotten {
    __block NSTimeInterval uptime = 5000;
    [self setTheUptimeTo:^NSTimeInterval { return uptime; }];
    NSString *path = [self counterFileWithFiveWrongOnes];
    [self makeUnreadable:path];
    (void)[[INKBruteForceGuard alloc] initWithStoragePath:path];
    [self makeReadable:path];
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] failedAttemptCount], (NSInteger)5);
    uptime += 2 * kHour;
    [self makeUnreadable:path];
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"the second time"];
    [self makeReadable:path];
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] failedAttemptCount], (NSInteger)5);
}

// The same on an unlock screen that stays open and finds the counter by itself.
- (void)testAnHourThatAnOpenScreenDidNotNeedIsForgotten {
    __block NSTimeInterval uptime = 5000;
    [self setTheUptimeTo:^NSTimeInterval { return uptime; }];
    NSString *path = [self counterFileWithFiveWrongOnes];
    [self makeUnreadable:path];
    INKBruteForceGuard *open = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    [self assertAnHourWithoutACount:open what:@"the first time"];
    [self makeReadable:path];
    XCTAssertEqual([[open guardFromChangedFile] failedAttemptCount], (NSInteger)5);
    uptime += 2 * kHour;
    [self makeUnreadable:path];
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"the second time"];
    [self makeReadable:path];
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] failedAttemptCount], (NSInteger)5);
}

// Nobody can read the count again in any case.
- (void)testAnUnreadableCounterWithoutItsKeyIsReplacedAtOnce {
    __block NSTimeInterval uptime = 5000;
    [self setTheUptimeTo:^NSTimeInterval { return uptime; }];
    NSString *path = [self counterFileWithFiveWrongOnes];
    deleteTestKeychainEntry();
    [self makeUnreadable:path];
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"no key"];
    XCTAssertNotNil([NSData dataWithContentsOfFile:path]);
    XCTAssertNotNil([self keychainKey]);
    uptime += kHour;
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] beginAttempt], INKAttemptRecorded);
}

- (void)testNoAttemptIsAllowedWhileAnUnreadableCounterCannotBeReplaced {
    __block NSTimeInterval uptime = 5000;
    [self setTheUptimeTo:^NSTimeInterval { return uptime; }];
    // The Keychain may give the key again.
    NSString *path = [self counterFileWithFiveWrongOnes];
    [self makeUnreadable:path];
    [self failTheNextReads:2 with:kMissingEntitlement];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard beginAttempt], INKAttemptNotRecorded);
    XCTAssertTrue([guard keychainFails]);
    XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon, @"It looks again");
    [self assertAnHourWithoutACount:guard what:@"the Keychain works"];

    // The hour is over, but the old counter stays where it is.
    uptime += kHour;
    XCTAssertEqual(chflags([path fileSystemRepresentation], UF_IMMUTABLE), 0);
    for (int i = 0; i < 2; i++) {
        guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        XCTAssertEqual([guard beginAttempt], INKAttemptNotRecorded);
        XCTAssertFalse([guard shouldWipe]);
        XCTAssertFalse([guard keychainFails]);
    }
    XCTAssertEqual(chflags([path fileSystemRepresentation], 0), 0);
    XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
}

// Without the hour on the disk, ending the app would start it again for ever, or end it.
- (void)testTheHourOfAnUnreadableCounterMustBeOnTheDisk {
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil]);
    [self addTeardownBlock:^{
        chmod([directory fileSystemRepresentation], 0700);
        [[NSFileManager defaultManager] removeItemAtPath:directory error:nil];
    }];
    NSString *path = [directory stringByAppendingPathComponent:@".ink_s0"];
    [[[INKBruteForceGuard alloc] initWithStoragePath:path] recordFailedAttempt];
    [self makeUnreadable:path];
    XCTAssertEqual(chmod([directory fileSystemRepresentation], 0500), 0);
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard beginAttempt], INKAttemptNotRecorded);
    XCTAssertEqual(chmod([directory fileSystemRepresentation], 0700), 0);
    XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon, @"It looks again");
    [self assertAnHourWithoutACount:guard what:@"now it can be written"];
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

    [next setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSinceNow:60]];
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
    XCTAssertNil([self keychainKey], @"The old counter could not be read under a new key");
    XCTAssertEqual(chmod([directory fileSystemRepresentation], 0), 0);
    XCTAssertFalse([guard cannotKeepCount], @"The counter may be there");
    XCTAssertEqual(chmod([directory fileSystemRepresentation], 0700), 0);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file);
    XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon);
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"on the disk"];
}

// The new key and the new counter cannot be stored in one step.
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

// A file next to the counter must not become a way round the hour.
- (void)testAWaitingCounterIsUsedOnlyIfItSaysThatTheKeyWasGone {
    NSString *path = [self counterFileWithFiveWrongOnes];
    NSData *ordinary = [NSData dataWithContentsOfFile:path];
    NSData *altered = [self damaged:ordinary];
    for (NSData *waiting in @[ordinary, altered, [NSData data]]) {
        XCTAssertTrue([altered writeToFile:path atomically:YES]);
        XCTAssertTrue([waiting writeToFile:[self waitingFileFor:path] atomically:YES]);
        [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"at once"];
        [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"on the disk"];
    }
    [[NSFileManager defaultManager] removeItemAtPath:[self waitingFileFor:path] error:nil];
}

#pragma mark - A damaged counter file

- (NSData *)damaged:(NSData *)file {
    NSMutableData *altered = [file mutableCopy];
    ((uint8_t *)altered.mutableBytes)[altered.length - 1] ^= 1;
    return altered;
}

- (NSData *)counterFileHolding:(id)object {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSData *plaintext = [NSKeyedArchiver archivedDataWithRootObject:object];
#pragma clang diagnostic pop
    return [INKSecureStorage encryptData:plaintext withDeviceKey:[self keychainKey]];
}

// Whoever can damage the file can also delete it, and then has a count of zero at
// once. So a wipe would only punish an owner whose phone wrote the file badly.
- (void)testADamagedCounterCausesAnHoursDelayAndNoWipe {
    NSString *path = [self counterFileWithFiveWrongOnes];
    NSData *intact = [NSData dataWithContentsOfFile:path];
    NSString *key = [self keychainKey];
    NSDictionary *files = @{
        @"altered": [self damaged:intact],
        @"cut short": [intact subdataWithRange:NSMakeRange(0, intact.length / 2)],
        @"empty": [NSData data],
        @"not an archive": [INKSecureStorage encryptData:[@"no archive" dataUsingEncoding:NSUTF8StringEncoding]
                                           withDeviceKey:key],
        @"not a dictionary": [self counterFileHolding:@[@1]],
        @"without a time": [self counterFileHolding:@{@"attempts": @0}],
        @"without a number": [self counterFileHolding:@{@"attempts": [NSNull null], @"lastAttempt": [NSNull null]}],
        @"with a text": [self counterFileHolding:@{@"attempts": @0, @"lastAttempt": @"now"}],
    };
    for (NSString *what in files) {
        XCTAssertTrue([files[what] writeToFile:path atomically:YES]);
        INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        [self assertAnHourWithoutACount:guard what:what];
        NSDate *began = [guard valueForKey:@"lastAttempt"];
        NSData *file = [NSData dataWithContentsOfFile:path];
        usleep(20000);
        // Ending the app neither ends the hour nor starts it again.
        guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        [self assertAnHourWithoutACount:guard what:what];
        XCTAssertEqualWithAccuracy([[guard valueForKey:@"lastAttempt"] timeIntervalSinceDate:began], 0, 0.001, @"%@", what);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file, @"%@", what);
        XCTAssertEqualObjects([self keychainKey], key, @"%@", what);

        [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSinceNow:-kHour - 1]];
        guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        XCTAssertNil([guard lostCountWarning], @"%@", what);
        XCTAssertEqual([guard beginAttempt], INKAttemptRecorded, @"%@", what);
        XCTAssertEqual([guard failedAttemptCount], (NSInteger)1, @"%@", what);
    }
}

// Another screen's guard may find it first.
- (void)testACounterDamagedWhileTheAppRunsCausesTheHourToo {
    NSString *path = [self counterFileWithFiveWrongOnes];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertTrue([[self damaged:[NSData dataWithContentsOfFile:path]] writeToFile:path atomically:YES]);
    XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon);
    [self assertAnHourWithoutACount:guard what:@"the one that was there"];
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"a new one"];
}

// Nothing may be tried while the hour is not on the disk: ending the app would end it.
- (void)testNoAttemptIsAllowedWhileADamagedCounterCannotBeReplaced {
    NSString *path = [self counterFileWithFiveWrongOnes];
    NSData *file = [self damaged:[NSData dataWithContentsOfFile:path]];
    XCTAssertTrue([file writeToFile:path atomically:YES]);
    XCTAssertEqual(chflags([path fileSystemRepresentation], UF_IMMUTABLE), 0);
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    for (int i = 0; i < 3; i++) {
        XCTAssertFalse([guard shouldWipe]);
        XCTAssertFalse([guard keychainFails]);
        XCTAssertEqual([guard beginAttempt], INKAttemptNotRecorded);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file);
    }
    XCTAssertEqual(chflags([path fileSystemRepresentation], 0), 0);
    XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon);
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"on the disk"];
}

- (void)testStoppingTheAppWhileADamagedCounterIsReplacedDoesNotWipe {
    SEL selector = NSSelectorFromString(@"moveOverCounter:");
    for (NSNumber *moved in @[@NO, @YES]) {
        NSString *path = [self counterFileWithFiveWrongOnes];
        XCTAssertTrue([[self damaged:[NSData dataWithContentsOfFile:path]] writeToFile:path atomically:YES]);
        __block BOOL stops = YES;
        [self replace:selector with:^id(IMP original) {
            return ^BOOL(id me, NSString *from) {
                BOOL done = (stops && !moved.boolValue) ? NO : ((BOOL (*)(id, SEL, NSString *))original)(me, selector, from);
                if (stops) [NSException raise:@"INKStopped" format:@"here"];
                return done;
            };
        }];
        XCTAssertThrowsSpecificNamed((void)[[INKBruteForceGuard alloc] initWithStoragePath:path], NSException, @"INKStopped");
        stops = NO;
        for (int i = 0; i < 2; i++) {
            [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:moved.description];
        }
        [[NSFileManager defaultManager] removeItemAtPath:[path stringByAppendingString:@".tmp"] error:nil];
    }
}

- (void)testTenWrongPassphrasesAfterADamagedCounterStillWipe {
    NSString *path = [self counterFileWithFiveWrongOnes];
    XCTAssertTrue([[NSData data] writeToFile:path atomically:YES]);
    NSDate *longAgo = [NSDate dateWithTimeIntervalSince1970:1000];
    for (int i = 1; i <= 10; i++) {
        INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        [guard setLastAttemptTimestamp:longAgo];
        XCTAssertEqual([guard beginAttempt], INKAttemptRecorded, @"%d", i);
        [guard attemptWasWrong];
        XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] shouldWipe], i == 10, @"%d", i);
    }
}

#pragma mark - The phone's clock and restarts

/// Moves the clock, as somebody can in the phone's settings, until the test ends.
- (void)setTheClockAheadBy:(NSTimeInterval)seconds {
    Method method = class_getClassMethod([NSDate class], @selector(date));
    typedef NSDate *(*Now)(id, SEL);
    Now original = (Now)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^NSDate *(id me) {
        return [original(me, @selector(date)) dateByAddingTimeInterval:seconds];
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
}

/// The seconds since the phone was started, until the test ends; negative if unknown.
- (void)setTheUptimeTo:(NSTimeInterval (^)(void))uptime {
    Method method = class_getClassMethod([INKBruteForceGuard class], @selector(uptime));
    XCTAssertTrue(method != NULL);
    if (!method) return;
    IMP original = method_setImplementation(method, imp_implementationWithBlock(^NSTimeInterval(id __unused me) {
        return uptime();
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];
}

/// What the kernel of the phone says until the test ends, for a phone that has been on
/// for `uptime` and whose clock is set to `clock`, in seconds since 1970. Setting the
/// clock moves the start too. Both are 32 bits wide there. It says nothing if `uptime`
/// is negative.
- (void)setTheUptimeTo:(NSTimeInterval (^)(void))uptime andTheClockTo:(long long (^)(void))clock {
    Method read = class_getClassMethod([INKBruteForceGuard class], @selector(readStart:time:));
    IMP oldRead = method_setImplementation(read, imp_implementationWithBlock(
        ^BOOL(id __unused me, struct timeval *start, struct timeval *now) {
        if (uptime() < 0) return NO;
        *start = (struct timeval){(int32_t)(uint32_t)(clock() - (long long)uptime()), 0};
        *now = (struct timeval){(int32_t)(uint32_t)clock(), 0};
        return YES;
    }));
    Method date = class_getClassMethod([NSDate class], @selector(date));
    IMP oldDate = method_setImplementation(date, imp_implementationWithBlock(^NSDate *(id __unused me) {
        return [NSDate dateWithTimeIntervalSince1970:(int32_t)(uint32_t)clock()];
    }));
    [self addTeardownBlock:^{
        method_setImplementation(read, oldRead);
        method_setImplementation(date, oldDate);
    }];
}

/// The time the phone has been awake since it was started, until the test ends.
- (void)setTheTimeAwakeTo:(NSTimeInterval (^)(void))awake {
    Method method = class_getInstanceMethod([[NSProcessInfo processInfo] class], @selector(systemUptime));
    IMP original = method_setImplementation(method, imp_implementationWithBlock(^NSTimeInterval(id __unused me) {
        return awake();
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];
}

- (NSString *)counterFileWith:(int)count {
    NSString *path = [self counterFileWithFiveWrongOnes];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    [guard reset];
    for (int i = 0; i < count; i++) [guard recordFailedAttempt];
    return path;
}

- (void)testTheUptimeIncludesTheTimeAsleep {
    XCTAssertTrue([INKBruteForceGuard respondsToSelector:@selector(uptime)]);
    if (![INKBruteForceGuard respondsToSelector:@selector(uptime)]) return;
    struct timespec now;
    XCTAssertEqual(clock_gettime(CLOCK_MONOTONIC, &now), 0);
    XCTAssertEqualWithAccuracy([INKBruteForceGuard uptime], now.tv_sec + now.tv_nsec / 1e9, 2);
}

- (void)testSettingTheClockDoesNotShortenADelay {
    for (NSNumber *ahead in @[@31, @(86400 * 365), @-60, @(-86400.0 * 365)]) {
        NSString *path = [self counterFileWith:4];
        INKBruteForceGuard *open = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        [self setTheClockAheadBy:ahead.doubleValue];
        for (INKBruteForceGuard *guard in @[open, [[INKBruteForceGuard alloc] initWithStoragePath:path]]) {
            XCTAssertFalse([guard isDelayElapsed], @"%@", ahead);
            XCTAssertGreaterThan([guard remainingDelaySeconds], 25, @"%@", ahead);
            XCTAssertLessThanOrEqual([guard remainingDelaySeconds], 30, @"%@", ahead);
            XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon, @"%@", ahead);
        }
        [self setTheClockAheadBy:-ahead.doubleValue];
    }
}

static const long long kNewYear2027 = 1798761600, kEndOf32Bits = 1LL << 31; // the latter in 2038

/// Clocks that somebody can set and that the phone was not made for. Its start is then
/// at or before 1970, or it and the present time are on different sides of 2038.
- (NSArray *)clocksAtTheLimitsWithAnUptimeOf:(long long)uptime {
    return @[@0, @60, @(uptime - 1), @(uptime), @(uptime + 1), @(kEndOf32Bits - 1), @(kEndOf32Bits),
             @(kEndOf32Bits + uptime - 1), @(kEndOf32Bits + uptime), @(kEndOf32Bits + uptime + 1)];
}

- (void)testTheUptimeIsRightWhateverTheClockSays {
    __block long long clock = 0;
    [self setTheUptimeTo:^NSTimeInterval { return 5000; } andTheClockTo:^long long { return clock; }];
    for (NSNumber *set in [@[@(kNewYear2027)] arrayByAddingObjectsFromArray:[self clocksAtTheLimitsWithAnUptimeOf:5000]]) {
        clock = set.longLongValue;
        XCTAssertEqual([INKBruteForceGuard uptime], 5000, @"%@", set);
    }
}

// Set to such a time and back, the clock must not end a delay: anybody who holds the
// unlocked phone can do that.
- (void)testSettingTheClockToALimitAndBackDoesNotEndADelay {
    __block long long clock = kNewYear2027;
    __block NSTimeInterval uptime = 5000;
    [self setTheUptimeTo:^NSTimeInterval { return uptime; } andTheClockTo:^long long { return clock; }];
    for (NSNumber *set in [self clocksAtTheLimitsWithAnUptimeOf:5010]) {
        for (NSNumber *count in @[@4, @9, @0]) { // none: the hour after a damaged counter
            uptime = 5000;
            NSString *path = [self counterFileWith:count.intValue];
            if (!count.intValue) XCTAssertTrue([[NSData data] writeToFile:path atomically:YES]);
            INKBruteForceGuard *open = [[INKBruteForceGuard alloc] initWithStoragePath:path];
            NSTimeInterval delay = count.intValue == 4 ? 30 : kHour;
            XCTAssertEqual([open remainingDelaySeconds], delay, @"Precondition");
            NSData *file = [NSData dataWithContentsOfFile:path];
            NSString *what = [NSString stringWithFormat:@"clock at %@ after %@", set, count];

            uptime = 5010;
            clock = set.longLongValue;
            XCTAssertEqual([open remainingDelaySeconds], delay - 10, @"%@", what);
            XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] beginAttempt], INKAttemptTooSoon, @"%@", what);
            uptime = 5020;
            clock = kNewYear2027 + 20;
            INKBruteForceGuard *next = [[INKBruteForceGuard alloc] initWithStoragePath:path];
            XCTAssertEqual([next remainingDelaySeconds], delay - 20, @"%@", what);
            XCTAssertEqual([next beginAttempt], INKAttemptTooSoon, @"%@", what);
            XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file, @"%@", what);

            // Nor is it any longer.
            clock = set.longLongValue;
            uptime = 5000 + delay;
            XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] beginAttempt], INKAttemptRecorded, @"%@", what);
            clock = kNewYear2027;
        }
    }
}

- (void)testADelayEndsWhateverTheClockSays {
    __block NSTimeInterval uptime = 5000;
    [self setTheUptimeTo:^NSTimeInterval { return uptime; }];
    for (NSNumber *ahead in @[@0, @(-86400.0 * 365), @(86400.0 * 365)]) {
        NSString *path = [self counterFileWith:4];
        [self setTheClockAheadBy:ahead.doubleValue];
        uptime += 29;
        XCTAssertEqualWithAccuracy([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 1, 0.001);
        uptime += 1;
        XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] beginAttempt], INKAttemptRecorded, @"%@", ahead);
        [self setTheClockAheadBy:-ahead.doubleValue];
    }
}

// Nobody can say how long the phone was off without believing its clock.
- (void)testARestartOfThePhoneStartsADelayAgainOnce {
    __block NSTimeInterval uptime = 5000;
    [self setTheUptimeTo:^NSTimeInterval { return uptime; }];
    NSString *path = [self counterFileWith:4];
    uptime = 5031;
    XCTAssertTrue([[[INKBruteForceGuard alloc] initWithStoragePath:path] isDelayElapsed], @"Precondition");

    uptime = 100;
    [self setTheClockAheadBy:86400];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard remainingDelaySeconds], 30);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)4);
    uptime = 110;
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 20, @"It is on the disk");
    uptime = 130;
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] beginAttempt], INKAttemptRecorded);

    // An hour for a lost count is no different.
    path = [self counterFileWithFiveWrongOnes];
    XCTAssertTrue([[NSData data] writeToFile:path atomically:YES]);
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"damaged"];
    uptime = 20;
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"restarted"];
    uptime = 20 + kHour;
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] beginAttempt], INKAttemptRecorded);
}

// The kernel may keep the start in whole seconds, so setting the clock can move
// this by up to a second.
- (void)testASmallStepBackIsNoRestart {
    __block NSTimeInterval uptime = 5000;
    [self setTheUptimeTo:^NSTimeInterval { return uptime; }];
    NSString *path = [self counterFileWith:4];
    NSData *file = [NSData dataWithContentsOfFile:path];
    uptime = 4999;
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard remainingDelaySeconds], 30);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file);
    uptime = 5030;
    XCTAssertTrue([guard isDelayElapsed]);
}

- (void)testAnAttemptThatDoesNotCountLeavesTheTimeOfTheOneBefore {
    __block NSTimeInterval uptime = 5000;
    [self setTheUptimeTo:^NSTimeInterval { return uptime; }];
    NSString *path = [self counterFileWith:4];
    uptime = 5040;
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
    XCTAssertEqual([guard remainingDelaySeconds], 60);
    [guard attemptDoesNotCount];
    XCTAssertTrue([guard isDelayElapsed]);
    XCTAssertTrue([[[INKBruteForceGuard alloc] initWithStoragePath:path] isDelayElapsed]);
}

/// What a build that knows only the clock writes.
- (void)write:(NSInteger)attempts secondsAgo:(NSTimeInterval)ago to:(NSString *)path {
    NSTimeInterval last = [[NSDate dateWithTimeIntervalSinceNow:-ago] timeIntervalSince1970];
    NSDictionary *state = @{@"attempts": @(attempts), @"lastAttempt": @(last), @"undecided": @NO, @"countLost": @NO};
    XCTAssertTrue([[self counterFileHolding:state] writeToFile:path atomically:YES]);
}

- (void)testACounterThatKnowsOnlyTheClockGoesOnFromThere {
    NSString *path = [self counterFileWithFiveWrongOnes];
    [self write:6 secondsAgo:100 to:path];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)6);
    XCTAssertEqualWithAccuracy([guard remainingDelaySeconds], 200, 2);
    // From now on the clock makes no difference to it.
    [self setTheClockAheadBy:86400];
    XCTAssertEqualWithAccuracy([guard remainingDelaySeconds], 200, 2);
    XCTAssertEqualWithAccuracy([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 200, 2);
    [self setTheClockAheadBy:-86400];

    // Its delay is over, also if that was before the phone was last started.
    [self setTheUptimeTo:^NSTimeInterval { return 50; }];
    [self write:9 secondsAgo:3601 to:path];
    NSData *file = [NSData dataWithContentsOfFile:path];
    guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertTrue([guard isDelayElapsed]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file, @"Nothing to write yet");
    XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)10);

    // The clock was ahead then, or has been set back since.
    [self write:4 secondsAgo:-86400 to:path];
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 30);
}

// Earlier builds accept more values than they know, but only numbers and nulls.
- (void)testAnEarlierBuildCanReadTheCounter {
    NSString *path = [self counterFileWith:4];
    NSData *plaintext = [INKSecureStorage decryptData:[NSData dataWithContentsOfFile:path] withDeviceKey:[self keychainKey]];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSDictionary *state = [NSKeyedUnarchiver unarchiveObjectWithData:plaintext];
#pragma clang diagnostic pop
    XCTAssertEqualObjects(state[@"attempts"], @4);
    XCTAssertEqualWithAccuracy([state[@"lastAttempt"] doubleValue], [[NSDate date] timeIntervalSince1970], 5);
    XCTAssertEqualObjects(state[@"undecided"], @NO);
    XCTAssertEqualObjects(state[@"countLost"], @NO);
    XCTAssertEqualWithAccuracy([state[@"lastUptime"] doubleValue], [INKBruteForceGuard uptime], 5);
    for (id value in state.allValues) {
        XCTAssertTrue([value isKindOfClass:[NSNumber class]] || value == [NSNull null], @"%@", value);
    }
}

// Should the kernel not answer for once, the clock is still not to be believed.
- (void)testADelayIsNotOverWhileTheUptimeIsUnknown {
    __block long long clock = kNewYear2027;
    __block NSTimeInterval uptime = 5000;
    [self setTheTimeAwakeTo:^NSTimeInterval { return 700; }];
    [self setTheUptimeTo:^NSTimeInterval { return uptime; } andTheClockTo:^long long { return clock; }];
    NSString *path = [self counterFileWith:4];
    INKBruteForceGuard *open = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    NSData *file = [NSData dataWithContentsOfFile:path];
    uptime = -1;
    for (NSNumber *set in @[@60, @(kNewYear2027 + 86400)]) {
        clock = set.longLongValue;
        for (INKBruteForceGuard *guard in @[open, [[INKBruteForceGuard alloc] initWithStoragePath:path]]) {
            XCTAssertEqual([guard remainingDelaySeconds], 30, @"%@", set);
            XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon, @"%@", set);
        }
    }
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file, @"The time of the attempt is kept");
    uptime = 5012;
    XCTAssertEqual([open remainingDelaySeconds], 18);
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 18);
}

// It was unknown at the attempt. That is not the counter of an earlier build, which
// goes by the clock once more.
- (void)testAnAttemptWithoutAnUptimeStartsItsDelayAgainOnce {
    __block long long clock = kNewYear2027;
    __block NSTimeInterval uptime = -1;
    [self setTheTimeAwakeTo:^NSTimeInterval { return 700; }];
    [self setTheUptimeTo:^NSTimeInterval { return uptime; } andTheClockTo:^long long { return clock; }];
    NSString *path = [self counterFileWith:4];
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 30);
    clock += 86400;
    uptime = 5000;
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 30);
    clock += 86400;
    uptime = 5010;
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 20, @"It is on the disk");
    uptime = 5030;
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)5);
}

- (void)testACounterThatKnowsOnlyTheClockWaitsForTheUptime {
    __block long long clock = (long long)[[NSDate date] timeIntervalSince1970];
    __block NSTimeInterval uptime = -1;
    [self setTheTimeAwakeTo:^NSTimeInterval { return 700; }];
    [self setTheUptimeTo:^NSTimeInterval { return uptime; } andTheClockTo:^long long { return clock; }];
    NSString *path = [self counterFileWithFiveWrongOnes];
    [self write:6 secondsAgo:100 to:path];
    NSData *file = [NSData dataWithContentsOfFile:path];
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 300);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file);
    uptime = 50;
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqualWithAccuracy([guard remainingDelaySeconds], 200, 3, @"By the clock, this once");
    clock += 86400;
    XCTAssertEqualWithAccuracy([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 200, 3);

    // Looked at while the clock is before the attempt, it starts again instead.
    [self write:6 secondsAgo:100 to:path];
    clock = 60;
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 300);
    clock = kNewYear2027 + 86400;
    uptime = 60;
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] remainingDelaySeconds], 290);
}

// A kernel that never answers must not lock the owner out for good.
- (void)testADelayEndsAlsoIfTheUptimeStaysUnknown {
    __block NSTimeInterval awake = 700;
    [self setTheTimeAwakeTo:^NSTimeInterval { return awake; }];
    [self setTheUptimeTo:^NSTimeInterval { return -1; } andTheClockTo:^long long { return kNewYear2027; }];
    NSString *path = [self counterFileWith:4];
    awake = 720;
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([guard remainingDelaySeconds], 30, @"Only what this guard has seen for itself");
    awake = 749;
    XCTAssertEqual([guard beginAttempt], INKAttemptTooSoon);
    XCTAssertEqual([guard remainingDelaySeconds], 1);
    awake = 750;
    XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
    XCTAssertEqual([guard remainingDelaySeconds], 60);
}

/// The next attempt, which was right, with a guard of its own as on a new screen.
- (INKBruteForceGuard *)correctAttemptAt:(NSString *)path {
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
    XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
    [guard attemptWasCorrect];
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)0);
    return guard;
}

// A correct passphrase clears the count, but an unlock can end before anybody has been
// told of it.
- (void)testTheAttemptsBeforeACorrectOneAreKeptUntilTheyHaveBeenShown {
    for (NSNumber *count in @[@0, @1, @5]) {
        NSString *path = [self counterFileWith:count.intValue];
        XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] attemptsNotShown], (NSInteger)0);
        XCTAssertEqual([[self correctAttemptAt:path] attemptsNotShown], count.integerValue);
        // Interrupted attempts and wrong ones since are added.
        INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:path];
        XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
        [guard attemptDoesNotCount];
        XCTAssertEqual([guard attemptsNotShown], count.integerValue);
        XCTAssertEqual([guard beginAttempt], INKAttemptRecorded);
        [guard attemptWasWrong];
        guard = [self correctAttemptAt:path];
        XCTAssertEqual([guard attemptsNotShown], count.integerValue + 1);
        XCTAssertEqual([guard requiredDelaySeconds], 0, @"They count for nothing else");
        XCTAssertFalse([guard shouldWipe]);

        [guard attemptsWereShown];
        XCTAssertEqual([guard attemptsNotShown], (NSInteger)0);
        XCTAssertEqual([[self correctAttemptAt:path] attemptsNotShown], (NSInteger)0);
    }
}

- (void)testShowingTheAttemptsWritesOnlyWhatIsNew {
    NSString *path = [self counterFileWith:0];
    INKBruteForceGuard *guard = [self correctAttemptAt:path];
    NSData *file = [NSData dataWithContentsOfFile:path];
    [guard attemptsWereShown];
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], file, @"There were none");

    // Another guard has counted one since: that must not be lost.
    path = [self counterFileWith:2];
    guard = [self correctAttemptAt:path];
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] beginAttempt], INKAttemptRecorded);
    [guard attemptsWereShown];
    INKBruteForceGuard *next = [[INKBruteForceGuard alloc] initWithStoragePath:path];
    XCTAssertEqual([next failedAttemptCount], (NSInteger)1);
    XCTAssertEqual([next attemptsNotShown], (NSInteger)2, @"Shown once more");

    // A wipe has deleted the file: none may be made for a wallet that is not there.
    path = [self counterFileWith:2];
    guard = [self correctAttemptAt:path];
    XCTAssertEqual(unlink([path fileSystemRepresentation]), 0);
    [guard attemptsWereShown];
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:path]);

    // A wallet that is made after that begins with nothing to show.
    path = [self counterFileWith:2];
    guard = [self correctAttemptAt:path];
    [guard reset];
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:path] attemptsNotShown], (NSInteger)0);
}

#pragma mark - Several guards and older files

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

// Never the bundle identifier or anything else that can be guessed.
- (void)testDeviceKeyNeverFallsBackToBundleIdentifier {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_guard_no_fallback"];
    NSMutableSet *keys = [NSMutableSet set];
    for (int i = 0; i < 2; i++) {
        deleteTestKeychainEntry();
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        NSString *key = [[[INKBruteForceGuard alloc] initWithStoragePath:path] deviceKey];
        XCTAssertNotNil(key);
        if (!key) return;
        // 32 random bytes in hex
        XCTAssertNotEqual([key rangeOfString:@"^[0-9a-f]{64}$" options:NSRegularExpressionSearch].location,
                          (NSUInteger)NSNotFound);
        [keys addObject:key];
    }
    XCTAssertEqual(keys.count, (NSUInteger)2, @"Another one each time");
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

- (void)testAFileEncryptedWithTheBundleIdIsNotRead {
    // Issue 346: An attacker who can write to the guard file path could craft
    // a ciphertext encrypted with the known bundle identifier and inject an
    // arbitrary attempt count (e.g., zero), resetting the brute-force counter.
    // The legacy fallback that attempted decryption with the bundle ID must be
    // removed. Files encrypted with the bundle ID are damaged ones.
    NSString *path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"test_guard_bundle_id_attack"];

    // Clean slate, with a device key.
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

    // It must NOT decrypt with the bundle ID: that count of zero would let
    // somebody go on at once.
    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"bundle ID"];

    // Clean up
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    deleteTestKeychainEntry();
}

- (void)testAFileInTheLegacyFormatIsNotRead {
    // Updated from Issue 242 migration test. After Issue 346, the legacy
    // bundle-ID fallback was removed because it allowed a brute-force counter
    // reset attack. Files encrypted with the legacy key are not migrated.
    NSString *path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"test_guard_legacy"];

    // Clean slate, with a device key.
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

    [self assertAnHourWithoutACount:[[INKBruteForceGuard alloc] initWithStoragePath:path] what:@"legacy"];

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
