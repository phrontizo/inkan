#import "INKBruteForceGuard.h"
#import "INKSecureStorage.h"
#import "../Utilities/INKSecurityUtils.h"
#import <Security/Security.h>
#include <fcntl.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <unistd.h>

static const NSTimeInterval kDelayTable[] = {
    0, 0, 0,       // attempts 1-3
    30,             // attempt 4
    60,             // attempt 5
    300,            // attempt 6 (5 min)
    900,            // attempt 7 (15 min)
    1800,           // attempt 8 (30 min)
    3600,           // attempt 9 (1 hour)
    -1              // attempt 10 = wipe
};
static const int kDelayTableSize = 10;
NSInteger const INKWipeThreshold = sizeof(kDelayTable) / sizeof(kDelayTable[0]);
static NSInteger const kWarningThreshold = 7;

@interface INKBruteForceGuard ()
@property (nonatomic, copy) NSString *storagePath;
// Atomic: an attempt changes these on a background thread while the screen may
// show a countdown.
@property (atomic, assign) NSInteger attempts;
@property (atomic, strong) NSDate *lastAttempt;
// +uptime at that moment, which the delays go by. nil if it was not known. Less
// than zero if the attempt was made before the phone was last started, by a build
// that stored only the time of the clock.
@property (atomic, strong) NSNumber *lastUptime;
// Such a build wrote the state, and nothing has been worked out from its clock yet.
@property (atomic, assign) BOOL knowsOnlyTheClock;
// +timeAwake when this guard read the state or recorded the attempt. For delays while
// +uptime is unknown.
@property (atomic, assign) NSTimeInterval awakeSince;
// The last attempt has been counted but was not found wrong: it is still being
// checked, or the app was stopped before it had been.
@property (atomic, assign) BOOL undecided;
@property (atomic, copy) NSString *cachedDeviceKey;
// There is a counter file, but it could not be read or replaced, or the device key
// could not be read. So the count here is not the real one and must not be saved in
// its place.
@property (atomic, assign) BOOL notLoaded;
// The contents of the file as this guard last read or wrote it. Each screen has
// a guard of its own, so another one may have changed the file since.
@property (atomic, copy) NSData *knownFile;
// The counter file was there, but its key was gone or did not open it, or it cannot be
// read. No passphrase is tried until an hour after lastAttempt, and the count then
// starts from zero.
@property (atomic, assign) BOOL countLost;
// Set by -deviceKey: the Keychain has no key, there is none to migrate, and none
// was made because there is a counter file.
@property (atomic, assign) BOOL deviceKeyIsGone;
// Set by -deviceKey and startAgainWithANewKey: the Keychain answered with an error.
@property (atomic, assign) BOOL keychainFails;
// What guardFromChangedFile last found in the file and could not use, so that it
// does not decrypt it again and again.
@property (atomic, copy) NSData *refusedFile;
// The state before the attempt under way.
@property (nonatomic, copy) NSDictionary *stateBeforeAttempt;
@property (atomic, assign) NSInteger attemptsNotShown;
@end

@implementation INKBruteForceGuard

- (instancetype)initWithStoragePath:(NSString *)path {
    self = [super init];
    if (self) {
        self.storagePath = path;
        [self load];
    }
    return self;
}

#pragma mark - Attempts

- (INKAttemptStart)beginAttempt {
    [self loadIfChanged];
    if (self.notLoaded) return INKAttemptNotRecorded;
    if ([self shouldWipe]) return INKAttemptWipeDue;
    if (![self isDelayElapsed]) return INKAttemptTooSoon;
    if (self.countLost) [self clearState]; // the hour is over, for good

    self.stateBeforeAttempt = [self state];
    self.undecided = YES;
    self.attempts++;
    [self setLastAttemptToNow];
    if ([self saveUnlessChanged] || [self cannotKeepCount]) return INKAttemptRecorded;
    [self setState:self.stateBeforeAttempt];
    return INKAttemptNotRecorded;
}

- (BOOL)attemptIsLast {
    return self.undecided && self.attempts >= kDelayTableSize;
}

- (void)attemptWasWrong {
    self.undecided = NO;
    // Below the wipe threshold it makes no difference, so the file, in which
    // the attempt is counted already, can stay as it is.
    if (self.attempts < kDelayTableSize) return;
    if (![self saveUnlessChanged] && ![self isUpToDate]) {
        // The wallet was wiped meanwhile; there may even be a new one. The
        // count for the old one must not erase that.
        [self clearState];
        [self loadIfChanged];
    }
}

- (void)attemptWasCorrect {
    NSInteger before = self.attemptsNotShown + [self.stateBeforeAttempt[@"attempts"] integerValue];
    [self clearState];
    self.attemptsNotShown = before;
    [self saveUnlessChanged];
}

- (void)attemptsWereShown {
    if (self.attemptsNotShown == 0) return;
    self.attemptsNotShown = 0;
    // Not over what another guard has written since, nor after a wipe. Those attempts
    // are then shown once more.
    [self saveUnlessChanged];
}

- (void)attemptDoesNotCount {
    [self setState:self.stateBeforeAttempt];
    [self saveUnlessChanged];
}

/// Without a device key there never was a file, and there never will be one:
/// attempts can only be counted in memory. Refusing them all would lock the
/// owner out for good. A file that is there but cannot be read is another
/// matter: the key was there once, and may be again. If it is certainly gone,
/// see startAgainWithANewKey.
- (BOOL)cannotKeepCount {
    return ![self deviceKey] && !INKFileIsPresent(self.storagePath);
}

- (void)clearState {
    self.attempts = 0;
    self.lastAttempt = nil;
    self.lastUptime = nil;
    self.knowsOnlyTheClock = NO;
    self.undecided = NO;
    self.countLost = NO;
    self.attemptsNotShown = 0;
}

- (NSDictionary *)state {
    NSMutableDictionary *state = [@{
        @"attempts": @(self.attempts),
        @"lastAttempt": self.lastAttempt ? @([self.lastAttempt timeIntervalSince1970]) : [NSNull null],
        @"lastUptime": self.lastUptime ?: [NSNull null],
        @"undecided": @(self.undecided),
        @"countLost": @(self.countLost),
        @"attemptsNotShown": @(self.attemptsNotShown)
    } mutableCopy];
    if (self.knowsOnlyTheClock) [state removeObjectForKey:@"lastUptime"];
    return state;
}

- (void)setState:(NSDictionary *)state {
    self.attempts = [state[@"attempts"] integerValue];
    id ts = state[@"lastAttempt"];
    self.lastAttempt = [ts isKindOfClass:[NSNumber class]]
        ? [NSDate dateWithTimeIntervalSince1970:[ts doubleValue]] : nil;
    id uptime = state[@"lastUptime"];
    self.lastUptime = [uptime isKindOfClass:[NSNumber class]] ? uptime : nil;
    // Absent in older counter files. NSNull is another matter: this version wrote it,
    // at a moment when the uptime was unknown.
    self.knowsOnlyTheClock = !uptime;
    self.awakeSince = [INKBruteForceGuard timeAwake];
    // Absent in older counter files: there an attempt was counted only once it
    // had been found wrong.
    self.undecided = [INKBruteForceGuard is:@"undecided" setIn:state];
    self.countLost = [INKBruteForceGuard is:@"countLost" setIn:state];
    id notShown = state[@"attemptsNotShown"]; // absent in older counter files
    self.attemptsNotShown = [notShown isKindOfClass:[NSNumber class]] ? MAX([notShown integerValue], 0) : 0;
}

+ (BOOL)is:(NSString *)name setIn:(NSDictionary *)state {
    id value = state[name];
    return [value isKindOfClass:[NSNumber class]] && [value boolValue];
}

- (void)recordFailedAttempt {
    self.undecided = NO;
    self.countLost = NO;
    self.attempts++;
    [self setLastAttemptToNow];
    [self save];
}

- (void)recordSuccessfulUnlock {
    [self clearState];
    [self save];
}

- (NSInteger)failedAttemptCount {
    return self.attempts;
}

- (NSString *)wipeWarning {
    if (self.attempts < kWarningThreshold) return nil;
    // At least one: attempts that were interrupted count too, but only one that
    // is wrong causes the wipe.
    NSInteger remaining = MAX(INKWipeThreshold - self.attempts, 1);
    return [NSString stringWithFormat:@"%ld attempt%@ remaining before wipe",
        (long)remaining, remaining == 1 ? @"" : @"s"];
}

- (NSString *)lostCountWarning {
    if (!self.countLost || [self isDelayElapsed]) return nil;
    return @"The count of wrong passphrases is lost. Wait an hour. Your wallet is unchanged.";
}

- (NSTimeInterval)requiredDelaySeconds {
    if (self.countLost) return kDelayTable[kDelayTableSize - 2]; // an hour
    if (self.attempts <= 0) return 0;
    if (self.attempts > kDelayTableSize || [self attemptIsLast]) return kDelayTable[kDelayTableSize - 2]; // max delay (last entry before wipe)
    NSTimeInterval delay = kDelayTable[self.attempts - 1];
    return (delay < 0) ? 0 : delay;
}

- (NSTimeInterval)remainingDelaySeconds {
    if (!self.lastAttempt) return 0;
    NSTimeInterval required = [self requiredDelaySeconds];
    return MIN(required, MAX(required - [self secondsSinceLastAttempt], 0));
}

- (BOOL)isDelayElapsed {
    return [self remainingDelaySeconds] <= 0;
}

#pragma mark - Time

/// The seconds since the phone was started, with those it was asleep; negative if
/// unknown. The clock can be set by anybody who holds the phone, so that a delay
/// that went by it could be ended at once. The kernel moves the time of the start
/// along with the clock whenever that is set, and the difference stays the same.
///
/// That is so for every clock. One set to shortly after 1970 puts the start before it,
/// and in 2038 the seconds of the phone, which has 32 bits for them, become negative.
/// So the difference is taken in 32 bits, where it comes out right all the same.
+ (NSTimeInterval)uptime {
    for (int i = 0; i < 3; i++) {
        struct timeval start = {0}, now = {0}, again = {0}, later = {0};
        if (![self readStart:&start time:&now] || ![self readStart:&again time:&later]) return -1;
        if (start.tv_sec != again.tv_sec || start.tv_usec != again.tv_usec) continue; // set just now
        int32_t seconds = (int32_t)((uint32_t)now.tv_sec - (uint32_t)start.tv_sec);
        return MAX(seconds + (now.tv_usec - start.tv_usec) / 1e6, 0);
    }
    return -1;
}

/// What the clock says now, and said when the phone was started.
+ (BOOL)readStart:(struct timeval *)start time:(struct timeval *)now {
    int name[] = {CTL_KERN, KERN_BOOTTIME};
    size_t size = sizeof(*start);
    return sysctl(name, 2, start, &size, NULL, 0) == 0 && size == sizeof(*start) && gettimeofday(now, NULL) == 0;
}

/// The seconds since the phone was started, without those it was asleep. Always known,
/// and nobody can set it.
+ (NSTimeInterval)timeAwake {
    return [[NSProcessInfo processInfo] systemUptime];
}

- (void)setLastAttemptToNow {
    self.lastAttempt = [NSDate date];
    NSTimeInterval uptime = [INKBruteForceGuard uptime];
    self.lastUptime = uptime < 0 ? nil : @(uptime);
    self.knowsOnlyTheClock = NO;
    self.awakeSince = [INKBruteForceGuard timeAwake];
}

/// Never by the clock. If the uptime is unknown, now or at the attempt, at least the
/// time that this guard has seen pass: so a delay ends in any case, though it may take
/// longer.
- (NSTimeInterval)secondsSinceLastAttempt {
    NSTimeInterval uptime = [INKBruteForceGuard uptime];
    if (self.lastUptime && uptime >= 0) return uptime - self.lastUptime.doubleValue;
    return [INKBruteForceGuard timeAwake] - self.awakeSince;
}

/// For a state that has just been read from the file. Afterwards the last attempt
/// is not in the future.
///
/// If the phone has been started since, only its clock could say how long ago that
/// attempt was. So the delay starts again, once: from then on it goes by the new
/// uptime. The same if the uptime was unknown at the attempt. A restart that is not
/// noticed, because the phone has been on for longer than at the attempt, makes the
/// delay no shorter than it should be either.
- (void)adjustTheTimeOfTheLastAttempt {
    NSTimeInterval uptime = [INKBruteForceGuard uptime];
    if (!self.lastAttempt || uptime < 0) return; // the state stays as it is until it is known
    BOOL changed = NO;
    if (self.knowsOnlyTheClock) {
        // Written by a build that went by the clock. This does so once more.
        self.lastUptime = @(uptime - [[NSDate date] timeIntervalSinceDate:self.lastAttempt]);
        self.knowsOnlyTheClock = NO;
        changed = YES;
    }
    if (![self lastUptimeIsOfUseAt:uptime]) {
        [self setLastAttemptToNow];
        changed = YES;
    }
    // Without a delay there is nothing to protect, and no need to write.
    if (changed && ![self isDelayElapsed]) [self saveUnlessChanged];
}

/// NO if the phone has been started since, or if the uptime was unknown then.
- (BOOL)lastUptimeIsOfUseAt:(NSTimeInterval)uptime {
    // The kernel may keep the start in whole seconds, so that setting the clock
    // moves the uptime a little.
    return self.lastUptime && uptime - self.lastUptime.doubleValue >= -2;
}

#pragma mark - Wiping

- (BOOL)shouldWipe {
    return self.attempts >= kDelayTableSize && !self.undecided;
}

- (void)reset {
    // The caller has usually just wiped the wallet, and the device key with it.
    // Saved under the old key, this file could not be read by the next guard, and
    // the next wallet would begin with an hour's delay. A key is made even if the
    // old file could not be deleted: it is about to be replaced.
    self.cachedDeviceKey = nil;
    self.notLoaded = NO;
    [self clearState];
    self.cachedDeviceKey = [self deviceKeyMadeIfMissing:YES];
    [self save];
}

- (void)setLastAttemptTimestamp:(NSDate *)date {
    NSTimeInterval uptime = [INKBruteForceGuard uptime];
    self.lastAttempt = date;
    self.lastUptime = uptime < 0 ? nil : @(uptime + [date timeIntervalSinceDate:[NSDate date]]);
    self.knowsOnlyTheClock = NO;
    [self save];
}

#pragma mark - The file

- (void)save {
    [self writeFile:[self encryptedState] onlyOverKnownFile:NO];
}

/// Saves, unless another guard has written the file since, or a wipe has
/// deleted it. YES means that the state is on the disk.
- (BOOL)saveUnlessChanged {
    return [self writeFile:[self encryptedState] onlyOverKnownFile:YES];
}

- (BOOL)isUpToDate {
    NSData *file = [NSData dataWithContentsOfFile:self.storagePath];
    // One that is there but cannot be read is not the one this guard knows.
    if (!file) return !self.knownFile && !INKFileIsPresent(self.storagePath);
    return [file isEqualToData:self.knownFile];
}

- (INKBruteForceGuard *)guardFromChangedFile {
    // Only the key this guard has used already: looking it up could create one,
    // in the middle of a wipe that has just deleted it.
    NSString *key = self.cachedDeviceKey;
    NSData *file = [NSData dataWithContentsOfFile:self.storagePath];
    if (!key || !file || [file isEqualToData:self.knownFile] || [file isEqualToData:self.refusedFile]) return nil;

    NSDictionary *state = [INKBruteForceGuard stateInFile:file deviceKey:key];
    INKBruteForceGuard *guard = nil;
    if (state) {
        // As in -load. One with another key belongs to startAgainWithANewKey.
        NSData *waiting = [NSData dataWithContentsOfFile:[self waitingPath]];
        if ([INKBruteForceGuard stateInFile:waiting deviceKey:key]) unlink([[self waitingPath] fileSystemRepresentation]);
        guard = [[INKBruteForceGuard alloc] init];
        guard.storagePath = self.storagePath;
        guard.cachedDeviceKey = key;
        guard.knownFile = file;
        [guard setState:state];
    }
    if (!guard || [guard shouldWipe]) {
        self.refusedFile = file;
        return nil;
    }
    return guard;
}

- (void)loadIfChanged {
    if (!self.notLoaded && [self isUpToDate]) return;
    // The device key may have changed too: a wipe deletes it.
    self.cachedDeviceKey = nil;
    [self load];
}

- (NSData *)encryptedState {
    // Encrypt state to prevent attacker from resetting counter via filesystem access.
    // Uses a fixed device-derived key (not the user's passphrase) since we need to
    // read this BEFORE the user unlocks.
    NSString *key = [self deviceKey];
    return key ? [self encryptedStateWithKey:key] : nil; // Without a secure device key, skip persistence
}

- (NSData *)encryptedStateWithKey:(NSString *)key {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSData *plaintext = [NSKeyedArchiver archivedDataWithRootObject:[self state]];
#pragma clang diagnostic pop
    return [INKSecureStorage encryptData:plaintext withDeviceKey:key];
}

- (BOOL)writeFile:(NSData *)encrypted onlyOverKnownFile:(BOOL)onlyOverKnownFile {
    if (!encrypted) return NO;
    // Write to a temporary file first, then atomically replace the original
    // using rename(2).  rename(2) is a single syscall that either completes
    // or doesn't — there is no window where the original is absent.  This is
    // critical: without a counter file the count starts from zero.  Both the contents and the rename are flushed to the disk, so that
    // switching the phone off does not undo them.
    NSString *tmpPath = [self.storagePath stringByAppendingString:@".tmp"];
    // All guards share the file and the temporary one. Held for the writing only,
    // not for the encryption, as the main thread may be waiting.
    @synchronized([INKBruteForceGuard class]) {
        if (onlyOverKnownFile && ![self isUpToDate]) return NO;
        if (![self createFile:tmpPath with:encrypted]) return NO;
        if (![self moveOverCounter:tmpPath]) {
            unlink([tmpPath fileSystemRepresentation]);
            return NO;
        }
        self.knownFile = encrypted;
        return YES;
    }
}

/// Replaces what is at `path`. YES means that the contents are on the disk.
- (BOOL)createFile:(NSString *)path with:(NSData *)contents {
    const char *file = [path fileSystemRepresentation];
    unlink(file);
    int fd = open(file, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) return NO;
    BOOL written = INKWriteAndFlush(fd, contents);
    if (close(fd) != 0) written = NO;
    if (!written) unlink(file);
    return written;
}

- (BOOL)moveOverCounter:(NSString *)path {
    if (rename([path fileSystemRepresentation], [self.storagePath fileSystemRepresentation]) != 0) return NO;
    INKFlushDirectory([self.storagePath stringByDeletingLastPathComponent]);
    return YES;
}

- (void)load {
    // The file and its key are read, and if need be replaced, as one: a guard
    // that read the old file and then found the key another one has just made
    // would take the file for a damaged one. INKWalletStore holds the same lock
    // while it deletes both.
    @synchronized([INKBruteForceGuard class]) {
        [self loadWithLockHeld];
    }
}

- (void)loadWithLockHeld {
    NSData *encrypted = [NSData dataWithContentsOfFile:self.storagePath];
    self.knownFile = encrypted;
    self.notLoaded = NO;
    // Only a file that is certainly missing says that nothing has been counted.
    if (!encrypted && !INKFileIsPresent(self.storagePath)) {
        self.keychainFails = NO;
        return;
    }

    NSString *key = [self deviceKey];
    if (!key && self.deviceKeyIsGone) {
        if ([self startAgainWithANewKey]) return;
        key = self.cachedDeviceKey;
    }
    if (!key) {
        // The Keychain may work again at the next attempt, which loads the file
        // first.
        self.notLoaded = YES;
        return;
    }
    if (!encrypted) {
        [self waitForTheCounterWithKey:key];
        return;
    }

    NSDictionary *state = [INKBruteForceGuard stateInFile:encrypted deviceKey:key];
    if (state) {
        // Of use only to a counter that is lost: see waitForTheCounterWithKey:.
        unlink([[self waitingPath] fileSystemRepresentation]);
    } else {
        NSData *waiting = [NSData dataWithContentsOfFile:[self waitingPath]];
        NSDictionary *begun = [INKBruteForceGuard stateInFile:waiting deviceKey:key];
        if ([INKBruteForceGuard is:@"countLost" setIn:begun]) {
            // The app was stopped in startAgainWithANewKey.
            if (![self moveOverCounter:[self waitingPath]]) {
                self.notLoaded = YES;
                return;
            }
            self.knownFile = waiting;
            state = begun;
        }
    }
    if (state) {
        [self setState:state];
        [self adjustTheTimeOfTheLastAttempt];
    } else {
        [self startAgainWithTheSameKey];
    }
}

- (NSString *)waitingPath {
    return [self.storagePath stringByAppendingString:@".new"];
}

/// The key of the counter file is gone, so nobody can read the count any more.
/// That is no reason to erase the wallet, but starting from zero at once would
/// make deleting the key a way to go on guessing: hence the hour.
///
/// iOS can stop the app between any two steps. So the new counter is on the disk,
/// in a file of its own, before its key is stored, and replaces the old one
/// after. An older version of this app needs that order: it takes a new key with
/// the old counter for tampering and wipes the wallet.
///   Stopped before the key is stored: there is still none, and this runs again.
///   Stopped after it: -load finds the new counter waiting.
/// An error from the Keychain does not prove that the key was not stored, so the
/// new counter stays then too. Without its key it is of no use to anyone, and the
/// next try replaces it.
///
/// NO if another guard has stored a key meanwhile (it is then in
/// cachedDeviceKey), or if the new key or counter cannot be stored. The old
/// counter is then left alone, and no attempt is allowed: see notLoaded.
- (BOOL)startAgainWithANewKey {
    NSString *key = [INKBruteForceGuard newDeviceKey];
    if (!key) return NO;
    [self beginTheHour];
    NSData *file = [self encryptedStateWithKey:key];
    NSString *path = [self waitingPath];
    if (file && [self createFile:path with:file]) {
        INKFlushDirectory([path stringByDeletingLastPathComponent]);
        OSStatus status = [self addDeviceKeyToKeychain:key];
        if (status == errSecSuccess && [self moveOverCounter:path]) {
            self.cachedDeviceKey = key;
            self.knownFile = file;
            return YES;
        }
        if (status == errSecDuplicateItem) [self deviceKeyAddedMeanwhile];
        self.keychainFails = (status != errSecSuccess && !self.cachedDeviceKey);
    }
    [self clearState];
    return NO;
}

/// The key is there, but the counter does not decrypt or parse. That is no reason
/// to erase the wallet either: the phone may have written it badly, or the key may
/// be another one. Nor does the hour make it worth damaging the file on purpose:
/// whoever can do that can also delete it, and then has a count of zero at once.
///
/// The new counter replaces the old one in one step. If that fails, the old one
/// stays, and no attempt is allowed until it works.
- (void)startAgainWithTheSameKey {
    [self beginTheHour];
    if ([self saveUnlessChanged]) return;
    [self clearState];
    self.notLoaded = YES;
}

/// The counter is there, but cannot be read: for a moment, or for good, because of a
/// bad block or because it belongs to root since somebody copied files back. So it
/// stays where it is for an hour, in which no passphrase is tried, and counts again as
/// soon as it can be read. Then a new one that starts from zero replaces it.
/// Otherwise the owner could never open the wallet again. It gives nobody anything:
/// whoever can make the file unreadable can also delete it.
///
/// The new one waits in the same file as that of startAgainWithANewKey, and says when
/// the hour began. It must be on the disk, or ending the app would start it again.
- (void)waitForTheCounterWithKey:(NSString *)key {
    NSData *waiting = [NSData dataWithContentsOfFile:[self waitingPath]];
    NSDictionary *begun = [INKBruteForceGuard stateInFile:waiting deviceKey:key];
    BOOL goesOn = [INKBruteForceGuard is:@"countLost" setIn:begun];
    if (goesOn) [self setState:begun];
    NSTimeInterval uptime = [INKBruteForceGuard uptime];
    if (!goesOn || (uptime >= 0 && ![self lastUptimeIsOfUseAt:uptime])) {
        [self beginTheHour];
        waiting = [self encryptedStateWithKey:key];
        if (!waiting || ![self createFile:[self waitingPath] with:waiting]) {
            [self clearState];
            self.notLoaded = YES;
            return;
        }
        INKFlushDirectory([self.storagePath stringByDeletingLastPathComponent]);
    }
    if (![self isDelayElapsed]) return;
    if ([self moveOverCounter:[self waitingPath]]) {
        self.knownFile = waiting;
    } else {
        [self clearState];
        self.notLoaded = YES;
    }
}

- (void)beginTheHour {
    [self clearState];
    self.countLost = YES;
    [self setLastAttemptToNow];
}

/// The state in the contents of a counter file, or nil if they cannot be
/// decrypted with the device key or do not hold one.
+ (NSDictionary *)stateInFile:(NSData *)encrypted deviceKey:(NSString *)key {
    // NOTE: Never fall back to decryption with a key that others can know, such
    // as the bundle identifier (Issue 346). An attacker who can write to the
    // guard file path could then craft a ciphertext with attempts=0 and reset
    // the brute-force counter.
    NSData *plaintext = [INKSecureStorage decryptData:encrypted withDeviceKey:key];
    if (!plaintext) return nil;

    id rawObject = nil;
    @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        rawObject = [NSKeyedUnarchiver unarchiveObjectWithData:plaintext];
#pragma clang diagnostic pop
    } @catch (NSException *e) {
        // NSKeyedUnarchiver can throw NSInvalidArchiveOperationException on
        // corrupted data (especially on iOS 7).
        (void)e;
    }

    // Post-unarchival type validation: the insecure unarchiver (the only
    // API available on iOS 7) instantiates arbitrary classes.  Verify the
    // result is exactly the shape we serialised — an NSDictionary with
    // NSString keys and NSNumber / NSNull values — to mitigate object-
    // injection attacks (Issue 184).
    if (![rawObject isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *dict = (NSDictionary *)rawObject;
    for (id dictKey in dict) {
        if (![dictKey isKindOfClass:[NSString class]]) return nil;
        id value = dict[dictKey];
        if (![value isKindOfClass:[NSNumber class]] &&
            ![value isKindOfClass:[NSNull class]]) return nil;
    }
    // Require the two expected keys to be present
    return ([dict[@"attempts"] isKindOfClass:[NSNumber class]] && dict[@"lastAttempt"]) ? dict : nil;
}

static NSString *const kKeychainService = @"com.phrontizo.inkan";
static NSString *const kKeychainAccount = @"device-key";

// Device-bound key stored in Keychain for hardware-backed protection.
// Falls back to legacy .ink_dk file for migration, then deletes the file.
//
// Only errSecItemNotFound says that there is no key. After any other error there
// may be one, which must stay: with another key nobody could read the counter
// file any more. For the same reason no key is made here while there is a
// counter file: see startAgainWithANewKey.
- (NSString *)deviceKey {
    return [self deviceKeyMadeIfMissing:!INKFileIsPresent(self.storagePath)];
}

- (NSString *)deviceKeyMadeIfMissing:(BOOL)makesKey {
    self.deviceKeyIsGone = NO;
    self.keychainFails = NO;
    if (self.cachedDeviceKey) return self.cachedDeviceKey;

    // Try Keychain first
    NSString *keychainKey = nil;
    OSStatus status = [self loadDeviceKeyFromKeychain:&keychainKey];
    if (status == errSecSuccess) {
        self.cachedDeviceKey = keychainKey;
        return self.cachedDeviceKey;
    }
    if (status != errSecItemNotFound) {
        self.keychainFails = YES;
        return nil;
    }

    // Migrate from legacy .ink_dk file if present
    NSString *legacyPath = [self deviceKeyPath];
    NSData *legacyData = [NSData dataWithContentsOfFile:legacyPath];
    if (legacyData.length > 0) {
        NSString *legacyKey = [[NSString alloc] initWithData:legacyData encoding:NSUTF8StringEncoding];
        if (legacyKey.length > 0) {
            status = [self addDeviceKeyToKeychain:legacyKey];
            if (status == errSecDuplicateItem) return [self deviceKeyAddedMeanwhile];
            if (status == errSecSuccess) {
                // Securely delete the legacy file after successful migration
                [self secureDeleteLegacyKeyFile:legacyPath];
                self.cachedDeviceKey = legacyKey;
                return self.cachedDeviceKey;
            }
            // Keychain write failed but file key is usable — use it
            self.cachedDeviceKey = legacyKey;
            return self.cachedDeviceKey;
        }
    }

    if (!makesKey) {
        // A file that is there but cannot be read may hold the key.
        self.deviceKeyIsGone = legacyData || !INKFileIsPresent(legacyPath);
        return nil;
    }

    NSString *key = [INKBruteForceGuard newDeviceKey];
    if (!key) return nil;
    status = [self addDeviceKeyToKeychain:key];
    if (status == errSecDuplicateItem) return [self deviceKeyAddedMeanwhile];
    if (status == errSecSuccess) {
        self.cachedDeviceKey = key;
        return self.cachedDeviceKey;
    }

    // Keychain write failed — refuse to use an unprotected key
    return nil;
}

/// A random key, or nil. It is not stored.
+ (NSString *)newDeviceKey {
    // Generate new random key. Retry up to 3 times since entropy
    // exhaustion is usually transient.
    NSMutableData *random = [NSMutableData dataWithLength:32];
    BOOL gotRandom = NO;
    for (int attempt = 0; attempt < 3; attempt++) {
        if (SecRandomCopyBytes(kSecRandomDefault, 32, random.mutableBytes) == errSecSuccess) {
            gotRandom = YES;
            break;
        }
    }
    if (!gotRandom) {
        return nil; // Refuse to create a weak key
    }

    NSMutableString *hex = [NSMutableString stringWithCapacity:64];
    const uint8_t *bytes = random.bytes;
    for (NSUInteger i = 0; i < random.length; i++) {
        [hex appendFormat:@"%02x", bytes[i]];
    }
    return [hex copy];
}

/// The key that another guard has made since this one found none.
- (NSString *)deviceKeyAddedMeanwhile {
    NSString *key = nil;
    if ([self loadDeviceKeyFromKeychain:&key] == errSecSuccess) self.cachedDeviceKey = key;
    return self.cachedDeviceKey;
}

- (OSStatus)loadDeviceKeyFromKeychain:(NSString **)key {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: kKeychainAccount,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne
    };
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    NSData *data = (__bridge_transfer NSData *)result;
    if (status != errSecSuccess) return status;
    NSString *found = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    if (found.length == 0) return errSecDecode;
    *key = found;
    return errSecSuccess;
}

- (OSStatus)addDeviceKeyToKeychain:(NSString *)key {
    NSData *keyData = [key dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: kKeychainAccount,
        (__bridge id)kSecValueData: keyData,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    };
    // Never deletes an existing key: see -deviceKey.
    return SecItemAdd((__bridge CFDictionaryRef)query, NULL);
}

- (void)secureDeleteLegacyKeyFile:(NSString *)path {
    NSError *err = nil;
    if (!INKSecureDeleteFileAtPath(path, &err) && err) {
        NSLog(@"[INKBruteForceGuard] %@", [err localizedDescription]);
    }
}

- (NSString *)deviceKeyPath {
    NSString *dir = [self.storagePath stringByDeletingLastPathComponent];
    return [dir stringByAppendingPathComponent:@".ink_dk"];
}

@end
