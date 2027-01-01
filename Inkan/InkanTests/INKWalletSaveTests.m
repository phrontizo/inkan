// INKWalletSaveTests.m — wallet.enc and keys.enc change together or not at all,
// whatever fails while they are saved and wherever the app is stopped.
#import <XCTest/XCTest.h>
#import <objc/runtime.h>
#include <signal.h>
#include <sys/resource.h>
#include <sys/stat.h>
#import "INKBruteForceGuard.h"
#import "INKOldFormat.h"
#import "INKSecurityUtils.h"
#import "INKWalletStore.h"

@interface INKWalletStore (SaveTesting)
- (BOOL)writeNewFile:(NSData *)data at:(NSString *)path;
- (BOOL)moveFile:(NSString *)from to:(NSString *)to;
- (BOOL)removeFile:(NSString *)path;
@end

static NSString *const kOldSeed = @"old seed words";
static NSString *const kNewSeed = @"new seed words";
static NSString *const kOldPass = @"old passphrase";
static NSString *const kNewPass = @"new passphrase";
static NSString *const kStopped = @"INKStopped";

/// The step at which a store fails or stops, counted from 1; 0 for never.
static NSInteger sFaultyStep;
/// NO: that step fails and the store carries on, as after a disk error. YES: the
/// step is half done and nothing runs after it, as when iOS kills the app.
static BOOL sStops;
static NSInteger sStepsTaken;
static void (^sAfterStep)(void);

/// Every change this store makes to its files can be made to fail or to be the
/// last thing it does.
@interface INKFaultyStore : INKWalletStore
@end

@implementation INKFaultyStore

- (BOOL)take:(BOOL (^)(void))step or:(void (^)(void))half {
    sStepsTaken++;
    if (sStepsTaken == sFaultyStep) {
        if (half) half();
        if (sStops) [NSException raise:kStopped format:@"step %ld", (long)sStepsTaken];
        return NO;
    }
    BOOL done = step();
    if (sAfterStep) sAfterStep();
    return done;
}

- (BOOL)writeNewFile:(NSData *)data at:(NSString *)path {
    return [self take:^BOOL{ return [super writeNewFile:data at:path]; } or:^{
        [[data subdataWithRange:NSMakeRange(0, data.length / 2)] writeToFile:path atomically:NO];
    }];
}

- (BOOL)moveFile:(NSString *)from to:(NSString *)to {
    return [self take:^BOOL{ return [super moveFile:from to:to]; } or:nil];
}

// Stopped half way, a deletion has overwritten the file but not removed it.
- (BOOL)removeFile:(NSString *)path {
    return [self take:^BOOL{ return [super removeFile:path]; } or:^{
        NSUInteger length = [NSData dataWithContentsOfFile:path].length;
        if (!sStops || length == 0) return;
        NSMutableData *overwritten = [NSMutableData dataWithLength:length];
        arc4random_buf(overwritten.mutableBytes, length);
        [overwritten writeToFile:path atomically:NO];
    }];
}

@end

@interface INKWalletSaveTests : XCTestCase
@property (nonatomic, copy) NSString *directory;
@end

@implementation INKWalletSaveTests

- (void)setUp {
    [super setUp];
    sFaultyStep = 0;
    sStops = NO;
    sStepsTaken = 0;
    sAfterStep = nil;
    self.directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"test_wallet_save_" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
}

- (void)tearDown {
    sFaultyStep = 0;
    sAfterStep = nil;
    chmod([self.directory fileSystemRepresentation], 0700);
    [[NSFileManager defaultManager] removeItemAtPath:self.directory error:nil];
    [super tearDown];
}

#pragma mark - Helpers

- (NSString *)path:(NSString *)name {
    return [self.directory stringByAppendingPathComponent:name];
}

- (INKWalletStore *)store {
    return [[INKWalletStore alloc] initWithDirectory:self.directory];
}

- (BOOL)save:(NSString *)seed keys:(BOOL)withKeys passphrase:(NSString *)passphrase in:(INKWalletStore *)store {
    BOOL old = [passphrase isEqualToString:kOldPass];
    return [store saveMnemonic:seed
                       address:withKeys ? (old ? @"4old" : @"4new") : nil
                       viewKey:old ? @"old view key" : @"new view key"
                      spendKey:old ? @"old spend key" : @"new spend key"
                 restoreHeight:old ? 111 : 222
                withPassphrase:passphrase];
}

/// {file name: contents} of the wallet's directory.
- (NSDictionary *)files {
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    for (NSString *name in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:self.directory error:nil]) {
        files[name] = [NSData dataWithContentsOfFile:[self path:name]] ?: [NSData data];
    }
    return files;
}

- (void)setFiles:(NSDictionary *)files {
    [[NSFileManager defaultManager] removeItemAtPath:self.directory error:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:self.directory
        withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *name in files) {
        XCTAssertTrue([files[name] writeToFile:[self path:name] atomically:NO]);
    }
}

/// The files of a wallet saved with nothing going wrong.
- (NSDictionary *)filesWithSeed:(NSString *)seed keys:(BOOL)withKeys passphrase:(NSString *)passphrase {
    [self setFiles:@{}];
    XCTAssertTrue([self save:seed keys:withKeys passphrase:passphrase in:[self store]]);
    NSDictionary *files = [self files];
    XCTAssertEqual(files.count, (NSUInteger)(withKeys ? 2 : 1), @"%@", files.allKeys);
    return files;
}

- (NSData *)firstHalfOf:(NSData *)data {
    return [data subdataWithRange:NSMakeRange(0, data.length / 2)];
}

- (NSData *)randomLike:(NSData *)data {
    NSMutableData *random = [NSMutableData dataWithLength:data.length];
    arc4random_buf(random.mutableBytes, random.length);
    return random;
}

/// Opens the wallet with `store` and checks that exactly one passphrase does:
/// for the seed, and for the key record if there is one.
- (void)assertStore:(INKWalletStore *)store opensWith:(NSString *)passphrase keys:(BOOL)withKeys
               what:(NSString *)what {
    BOOL old = [passphrase isEqualToString:kOldPass];
    NSString *other = old ? kNewPass : kOldPass;
    XCTAssertEqualObjects([store loadMnemonicWithPassphrase:passphrase], old ? kOldSeed : kNewSeed, @"%@", what);
    NSDictionary *keys = [store loadCachedKeysWithPassphrase:passphrase];
    if (withKeys) {
        XCTAssertEqualObjects(keys[@"address"], old ? @"4old" : @"4new", @"%@", what);
        XCTAssertEqualObjects(keys[@"spendKey"], old ? @"old spend key" : @"new spend key", @"%@", what);
        XCTAssertEqualObjects(keys[INKRestoreHeightKey], old ? @111 : @222, @"%@", what);
    } else {
        XCTAssertNil(keys, @"%@", what);
    }
    XCTAssertNil([store loadMnemonicWithPassphrase:other], @"%@", what);
    XCTAssertNil([store loadCachedKeysWithPassphrase:other], @"%@", what);
}

- (void)assertNoPlaintextIn:(NSDictionary *)files what:(NSString *)what {
    for (NSString *name in files) {
        for (NSString *secret in @[@"seed", @"4old", @"4new", @"view", @"spend", @"passphrase"]) {
            NSData *data = files[name];
            XCTAssertEqual([data rangeOfData:[secret dataUsingEncoding:NSUTF8StringEncoding] options:0
                                       range:NSMakeRange(0, data.length)].location,
                           (NSUInteger)NSNotFound, @"%@: '%@' is readable in %@", what, secret, name);
        }
    }
}

#pragma mark - What really goes wrong: no space

// The seed record still fits; the key record, which is written after it, does not.
- (void)testAPassphraseChangeThatRunsOutOfSpaceChangesNothing {
    NSDictionary *before = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    rlim_t limit = [before[@"wallet.enc"] length] + 16;
    XCTAssertLessThan(limit, (rlim_t)[before[@"keys.enc"] length], @"Precondition");
    INKWalletStore *store = [self store];

    struct rlimit original;
    XCTAssertEqual(getrlimit(RLIMIT_FSIZE, &original), 0);
    struct rlimit small = { limit, original.rlim_max };
    void (*handler)(int) = signal(SIGXFSZ, SIG_IGN);
    XCTAssertEqual(setrlimit(RLIMIT_FSIZE, &small), 0);
    BOOL saved = [self save:kNewSeed keys:YES passphrase:kNewPass in:store];
    setrlimit(RLIMIT_FSIZE, &original);
    signal(SIGXFSZ, handler);

    XCTAssertFalse(saved);
    XCTAssertEqualObjects([self files], before);
    [self assertStore:store opensWith:kOldPass keys:YES what:@"no space"];
    XCTAssertTrue([self save:kNewSeed keys:YES passphrase:kNewPass in:store], @"With space again it works");
    [self assertStore:store opensWith:kNewPass keys:YES what:@"space again"];
}

#pragma mark - A failure at every step

/// Saves the new wallet over `before`: see saveOver:with:stopping:check:.
- (NSInteger)saveOver:(NSDictionary *)before keys:(BOOL)withKeys stopping:(BOOL)stops
                check:(void (^)(NSInteger step, INKWalletStore *store, BOOL saved, BOOL stopped))check {
    return [self saveOver:before with:^BOOL(INKWalletStore *store) {
        return [self save:kNewSeed keys:withKeys passphrase:kNewPass in:store];
    } stopping:stops check:check];
}

/// Saves over `before` with the fault at step 1, 2, ... until a save is not hit
/// by it. `check` gets the step, what the save returned, and whether the store
/// was stopped. Returns the number of steps.
- (NSInteger)saveOver:(NSDictionary *)before with:(BOOL (^)(INKWalletStore *store))save stopping:(BOOL)stops
                check:(void (^)(NSInteger step, INKWalletStore *store, BOOL saved, BOOL stopped))check {
    for (NSInteger step = 1; step < 20; step++) {
        [self setFiles:before];
        INKFaultyStore *store = [[INKFaultyStore alloc] initWithDirectory:self.directory];
        sStepsTaken = 0;
        sFaultyStep = step;
        sStops = stops;
        BOOL saved = NO, stopped = NO;
        @try {
            saved = save(store);
        } @catch (NSException *exception) {
            XCTAssertEqualObjects(exception.name, kStopped);
            stopped = YES;
        }
        BOOL hit = sStepsTaken >= step;
        sFaultyStep = 0;
        if (!hit) {
            XCTAssertTrue(saved);
            return step - 1;
        }
        check(step, store, saved, stopped);
    }
    XCTFail(@"The save never ended");
    return 0;
}

- (void)testAFailureAtAnyStepLeavesOneWalletWithOnePassphrase {
    for (NSNumber *keysBefore in @[@YES, @NO]) {
        for (NSNumber *keysAfter in @[@YES, @NO]) {
            NSDictionary *before = [self filesWithSeed:kOldSeed keys:keysBefore.boolValue passphrase:kOldPass];
            __block NSInteger failures = 0;
            NSInteger steps = [self saveOver:before keys:keysAfter.boolValue stopping:NO
                check:^(NSInteger step, INKWalletStore *store, BOOL saved, BOOL stopped) {
                NSString *what = [NSString stringWithFormat:@"keys %@ -> %@, step %ld of the save",
                    keysBefore, keysAfter, (long)step];
                XCTAssertFalse(stopped);
                if (saved) {
                    // Only the clean-up after the save took effect may fail without failing the save.
                    [self assertStore:store opensWith:kNewPass keys:keysAfter.boolValue what:what];
                    XCTAssertEqual([self files].count, (NSUInteger)(keysAfter.boolValue ? 2 : 1), @"%@", what);
                } else {
                    failures++;
                    XCTAssertEqualObjects([self files], before, @"%@: nothing changed, nothing left", what);
                    [self assertStore:store opensWith:kOldPass keys:keysBefore.boolValue what:what];
                }
            }];
            XCTAssertGreaterThanOrEqual(failures, steps - 1, @"All but the clean-up fail the save");
        }
    }
}

- (void)testAFailedFirstSaveLeavesNoWallet {
    [self saveOver:@{} keys:YES stopping:NO check:^(NSInteger step, INKWalletStore *store, BOOL saved, BOOL stopped) {
        (void)stopped;
        XCTAssertEqual([store walletExists], saved, @"step %ld", (long)step);
        if (!saved) XCTAssertEqualObjects([self files], @{}, @"step %ld", (long)step);
    }];
}

#pragma mark - The app is stopped at every step

- (void)testStoppingAtAnyStepIsPutRightByTheNextStore {
    for (NSNumber *keysBefore in @[@YES, @NO]) {
        for (NSNumber *keysAfter in @[@YES, @NO]) {
            NSDictionary *before = [self filesWithSeed:kOldSeed keys:keysBefore.boolValue passphrase:kOldPass];
            [self saveOver:before keys:keysAfter.boolValue stopping:YES
                check:^(NSInteger step, INKWalletStore *store, BOOL saved, BOOL stopped) {
                (void)store; (void)saved;
                NSString *what = [NSString stringWithFormat:@"keys %@ -> %@, stopped at step %ld",
                    keysBefore, keysAfter, (long)step];
                XCTAssertTrue(stopped);
                BOOL tookEffect = ![[self files][@"wallet.enc"] isEqual:before[@"wallet.enc"]];
                BOOL withKeys = tookEffect ? keysAfter.boolValue : keysBefore.boolValue;
                [self assertStore:[self store] opensWith:tookEffect ? kNewPass : kOldPass keys:withKeys what:what];
                XCTAssertEqual([self files].count, (NSUInteger)(withKeys ? 2 : 1), @"%@: %@", what, [self files].allKeys);
                if (!tookEffect) XCTAssertEqualObjects([self files], before, @"%@", what);
            }];
        }
    }
}

- (void)testStoppingTheRepairAtAnyStepIsPutRightToo {
    for (NSNumber *keysBefore in @[@YES, @NO]) {
        NSDictionary *before = [self filesWithSeed:kOldSeed keys:keysBefore.boolValue passphrase:kOldPass];
        __block NSInteger repairsStopped = 0;
        [self saveOver:before keys:YES stopping:YES
            check:^(NSInteger step, INKWalletStore *store, BOOL saved, BOOL stopped) {
            (void)store; (void)saved; (void)stopped;
            NSDictionary *left = [self files];
            BOOL tookEffect = ![left[@"wallet.enc"] isEqual:before[@"wallet.enc"]];
            NSDictionary *expected = tookEffect
                ? @{@"wallet.enc": left[@"wallet.enc"], @"keys.enc": left[@"keys.enc"]} : before;
            for (NSNumber *stops in @[@YES, @NO]) {
                for (NSInteger repairStep = 1; repairStep < 10; repairStep++) {
                    [self setFiles:left];
                    sStepsTaken = 0;
                    sFaultyStep = repairStep;
                    sStops = stops.boolValue;
                    @try {
                        (void)[[INKFaultyStore alloc] initWithDirectory:self.directory];
                    } @catch (NSException *exception) {
                        XCTAssertEqualObjects(exception.name, kStopped);
                        repairsStopped++;
                    }
                    BOOL hit = sStepsTaken >= repairStep;
                    sFaultyStep = 0;
                    (void)[self store];
                    XCTAssertEqualObjects([self files], expected, @"save stopped at %ld, repair %@ at %ld",
                        (long)step, stops.boolValue ? @"stopped" : @"failed", (long)repairStep);
                    if (!hit) break;
                }
            }
        }];
        XCTAssertGreaterThan(repairsStopped, 5);
    }
}

// The first unlock with this version saves the wallet of the older file format
// again. Whatever happens then, it opens with everything it had.
- (void)testAConversionStoppedOrFailingAtAnyStepLosesNothing {
    NSDictionary *old = @{@"wallet.enc": INKDataFromHex(kINKOldWalletFile), @"keys.enc": INKDataFromHex(kINKOldKeysFile)};
    __block NSInteger kept = 0, converted = 0;
    void (^assertNothingLost)(NSString *) = ^(NSString *what) {
        INKWalletStore *next = [self store];
        XCTAssertEqualObjects([next loadMnemonicWithPassphrase:kINKFilePassphrase], kINKFileSeed, @"%@", what);
        XCTAssertEqualObjects([next loadCachedKeysWithPassphrase:kINKFilePassphrase],
            (@{@"address": kINKFileAddress, @"viewKey": kINKFileViewKey, @"spendKey": kINKFileSpendKey,
               INKRestoreHeightKey: @3123456}), @"%@", what);
        XCTAssertEqual([self files].count, (NSUInteger)2, @"%@: %@", what, [self files].allKeys);
        if ([[self files] isEqual:old]) {
            kept++;
            XCTAssertTrue([next needsSavingAgain], @"%@: the next unlock tries again", what);
        } else {
            converted++;
            XCTAssertFalse([next needsSavingAgain], @"%@: neither the old pair nor a new one", what);
        }
    };
    for (NSNumber *stops in @[@NO, @YES]) {
        [self saveOver:old with:^BOOL(INKWalletStore *store) {
            return [store saveMnemonic:kINKFileSeed address:kINKFileAddress viewKey:kINKFileViewKey
                              spendKey:kINKFileSpendKey restoreHeight:3123456 withPassphrase:kINKFilePassphrase];
        } stopping:stops.boolValue check:^(NSInteger step, INKWalletStore *store, BOOL saved, BOOL stopped) {
            (void)store; (void)saved;
            XCTAssertEqual(stopped, stops.boolValue);
            assertNothingLost([NSString stringWithFormat:@"step %ld, stopped: %@", (long)step, stops]);
        }];
        assertNothingLost(@"complete");
    }
    XCTAssertGreaterThan(kept, 5);
    XCTAssertGreaterThan(converted, 2);
}

// The states a save can be stopped in, written down one by one. The first load
// repairs each, without a restart. The file names are explained in INKWalletStore.m.
- (void)testEachStateASaveCanStopInIsRepairedByTheNextLoad {
    NSDictionary *old = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    NSDictionary *oldSeedOnly = [self filesWithSeed:kOldSeed keys:NO passphrase:kOldPass];
    NSDictionary *new = [self filesWithSeed:kNewSeed keys:YES passphrase:kNewPass];
    NSData *oldWallet = old[@"wallet.enc"], *oldKeys = old[@"keys.enc"];
    NSData *newWallet = new[@"wallet.enc"], *newKeys = new[@"keys.enc"];
    NSData *none = [NSData data];
    // Each: what is on disk, the passphrase in force, and what should remain.
    NSArray *states = @[
        @[@{@"wallet.enc": oldWallet, @"keys.enc": oldKeys, @"wallet.enc.new": none}, kOldPass, old],
        @[@{@"wallet.enc": oldWallet, @"keys.enc": oldKeys, @"wallet.enc.new": [self firstHalfOf:newWallet]}, kOldPass, old],
        @[@{@"wallet.enc": oldWallet, @"keys.enc": oldKeys, @"wallet.enc.new": newWallet}, kOldPass, old],
        @[@{@"wallet.enc": oldWallet, @"keys.enc.old": oldKeys, @"wallet.enc.new": newWallet}, kOldPass, old],
        @[@{@"wallet.enc": oldWallet, @"keys.enc.old": oldKeys, @"wallet.enc.new": newWallet,
            @"keys.enc": [self firstHalfOf:newKeys]}, kOldPass, old],
        @[@{@"wallet.enc": oldWallet, @"keys.enc.old": oldKeys, @"wallet.enc.new": newWallet,
            @"keys.enc": newKeys}, kOldPass, old],
        @[@{@"wallet.enc": oldWallet, @"keys.enc.old": oldKeys, @"wallet.enc.new": newWallet,
            @"keys.enc": [self randomLike:newKeys]}, kOldPass, old],
        @[@{@"wallet.enc": oldWallet, @"keys.enc": oldKeys, @"wallet.enc.new": [self randomLike:newWallet]}, kOldPass, old],
        // There was no key record before.
        @[@{@"wallet.enc": oldWallet, @"keys.enc.old": none, @"wallet.enc.new": newWallet}, kOldPass, oldSeedOnly],
        @[@{@"wallet.enc": oldWallet, @"keys.enc.old": none, @"wallet.enc.new": newWallet,
            @"keys.enc": newKeys}, kOldPass, oldSeedOnly],
        // The save took effect; only the old key record is left to delete.
        @[@{@"wallet.enc": newWallet, @"keys.enc": newKeys, @"keys.enc.old": oldKeys}, kNewPass, new],
        @[@{@"wallet.enc": newWallet, @"keys.enc": newKeys, @"keys.enc.old": none}, kNewPass, new],
        @[@{@"wallet.enc": newWallet, @"keys.enc": newKeys, @"keys.enc.old": [self randomLike:oldKeys]}, kNewPass, new],
    ];
    for (NSArray *state in states) {
        [self setFiles:@{}];
        INKWalletStore *store = [self store];
        [self setFiles:state[0]];
        NSUInteger number = [states indexOfObjectIdenticalTo:state];
        NSString *what = [NSString stringWithFormat:@"state %lu", (unsigned long)number];
        XCTAssertTrue([store walletExists], @"%@", what);
        NSDictionary *remaining = state[2];
        // Whichever is read first.
        if (number % 2) (void)[store loadCachedKeysWithPassphrase:state[1]];
        [self assertStore:store opensWith:state[1] keys:remaining[@"keys.enc"] != nil what:what];
        NSArray *names = [[self files].allKeys sortedArrayUsingSelector:@selector(compare:)];
        XCTAssertEqualObjects(names, [remaining.allKeys sortedArrayUsingSelector:@selector(compare:)], @"%@", what);
        XCTAssertEqualObjects([self files][@"wallet.enc"], state[0][@"wallet.enc"], @"%@", what);
    }
}

- (void)testAFirstSaveThatWasStoppedLeavesNoWalletBehind {
    NSDictionary *new = [self filesWithSeed:kNewSeed keys:YES passphrase:kNewPass];
    NSArray *states = @[
        @{@"wallet.enc.new": new[@"wallet.enc"]},
        @{@"wallet.enc.new": new[@"wallet.enc"], @"keys.enc.old": [NSData data]},
        @{@"wallet.enc.new": new[@"wallet.enc"], @"keys.enc.old": [NSData data], @"keys.enc": new[@"keys.enc"]},
    ];
    for (NSDictionary *state in states) {
        [self setFiles:state];
        INKWalletStore *store = [self store];
        XCTAssertFalse([store walletExists]);
        XCTAssertEqualObjects([self files], @{}, @"%@", state.allKeys);
        XCTAssertTrue([self save:kNewSeed keys:YES passphrase:kNewPass in:store]);
    }
}

#pragma mark - When even the repair fails

// Nothing can be renamed or removed. The passphrase in force still opens both
// records, and a save is refused rather than started on top of the leftovers.
- (void)testTheWalletOpensEvenWhenTheRepairIsImpossible {
    NSDictionary *old = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    NSDictionary *new = [self filesWithSeed:kNewSeed keys:YES passphrase:kNewPass];
    NSDictionary *notInEffect = @{@"wallet.enc": old[@"wallet.enc"], @"keys.enc.old": old[@"keys.enc"],
        @"wallet.enc.new": new[@"wallet.enc"], @"keys.enc": new[@"keys.enc"]};
    NSDictionary *inEffect = @{@"wallet.enc": new[@"wallet.enc"], @"keys.enc": new[@"keys.enc"],
        @"keys.enc.old": old[@"keys.enc"]};
    for (NSDictionary *state in @[notInEffect, inEffect]) {
        NSString *passphrase = (state == inEffect) ? kNewPass : kOldPass;
        [self setFiles:state];
        XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0500), 0);
        INKWalletStore *store = [self store];
        [self assertStore:store opensWith:passphrase keys:YES what:@"read-only"];
        XCTAssertFalse([self save:kNewSeed keys:YES passphrase:@"a third passphrase" in:store]);
        XCTAssertEqual([self files].count, state.count);
        [self assertStore:store opensWith:passphrase keys:YES what:@"after the refused save"];

        XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0700), 0);
        [self assertStore:store opensWith:passphrase keys:YES what:@"writable again"];
        XCTAssertEqual([self files].count, (NSUInteger)2);
    }
}

#pragma mark - What is on disk meanwhile

- (void)testNoPlaintextIsEverOnDiskAndTheWalletIsAlwaysThere {
    NSDictionary *before = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    INKFaultyStore *store = [[INKFaultyStore alloc] initWithDirectory:self.directory];
    NSMutableArray *walletFiles = [NSMutableArray array];
    sStepsTaken = 0;
    sAfterStep = ^{
        NSDictionary *files = [self files];
        [self assertNoPlaintextIn:files what:[NSString stringWithFormat:@"after step %ld", (long)sStepsTaken]];
        XCTAssertNotNil(files[@"wallet.enc"]);
        if (![walletFiles.lastObject isEqual:files[@"wallet.enc"]]) [walletFiles addObject:files[@"wallet.enc"] ?: [NSData data]];
    };
    XCTAssertTrue([self save:kNewSeed keys:YES passphrase:kNewPass in:store]);
    sAfterStep = nil;
    XCTAssertGreaterThan(sStepsTaken, 3);
    XCTAssertEqualObjects(walletFiles, (@[before[@"wallet.enc"], [self files][@"wallet.enc"]]),
        @"wallet.enc goes from the old record to the new one with nothing in between");
}

- (void)testWipeRemovesTheFilesOfAnInterruptedSave {
    NSData *data = [@"encrypted" dataUsingEncoding:NSUTF8StringEncoding];
    INKWalletStore *store = [self store];
    [self setFiles:@{@"wallet.enc": data, @"wallet.enc.new": data, @"keys.enc": data, @"keys.enc.old": data}];
    [store wipe];
    XCTAssertEqualObjects([self files], @{});
}

// Overwriting a leftover that is a link would destroy the wallet it leads to.
- (void)testALeftoverThatIsALinkToTheWalletIsRemovedWithoutTouchingIt {
    NSDictionary *before = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    const char *wallet = [[self path:@"wallet.enc"] fileSystemRepresentation];
    for (NSString *name in @[@"wallet.enc.new", @"keys.enc.old"]) {
        const char *leftover = [[self path:name] fileSystemRepresentation];
        XCTAssertEqual(symlink(wallet, leftover), 0);
        (void)[self store];
        XCTAssertEqualObjects([self files], before, @"symbolic link %@", name);
        XCTAssertEqual(link(wallet, leftover), 0);
        (void)[self store];
        XCTAssertEqualObjects([self files], before, @"hard link %@", name);
        [self setFiles:before];
    }
}

#pragma mark - Protection by the phone's passcode, and backups

/// Records what NSFileManager is asked for until the test ends: [file name, protection
/// class, size of the file at that moment]. With `fails` it does nothing and says NO.
- (NSMutableArray *)recordProtection:(BOOL)fails {
    NSMutableArray *asked = [NSMutableArray array];
    SEL selector = @selector(setAttributes:ofItemAtPath:error:);
    Method method = class_getInstanceMethod([NSFileManager class], selector);
    typedef BOOL (*Set)(id, SEL, NSDictionary *, NSString *, NSError **);
    Set original = (Set)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(
        ^BOOL(id me, NSDictionary *attributes, NSString *path, NSError **error) {
            if (attributes[NSFileProtectionKey]) {
                [asked addObject:@[path.lastPathComponent, attributes[NSFileProtectionKey],
                                   @([NSData dataWithContentsOfFile:path].length)]];
            }
            return fails ? NO : original(me, selector, attributes, path, error);
        }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
    return asked;
}

/// Has every file seem to have this class until the test ends: a Mac gives new files
/// one, and the simulator says nothing about it.
- (void)giveEveryFileTheClass:(NSString *)class {
    SEL selector = @selector(attributesOfItemAtPath:error:);
    Method method = class_getInstanceMethod([NSFileManager class], selector);
    typedef NSDictionary *(*Get)(id, SEL, NSString *, NSError **);
    Get original = (Get)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^NSDictionary *(id me, NSString *path, NSError **error) {
        NSMutableDictionary *attributes = [original(me, selector, path, error) mutableCopy];
        attributes[NSFileProtectionKey] = class;
        return attributes;
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
}

- (BOOL)isLeftOutOfBackups:(NSString *)name {
    NSNumber *excluded = nil;
    XCTAssertTrue([[NSURL fileURLWithPath:[self path:name]] getResourceValue:&excluded
                                                                      forKey:NSURLIsExcludedFromBackupKey error:nil]);
    return excluded.boolValue;
}

// Before anything is in them. A rename keeps both settings.
- (void)testNewWalletFilesAreProtectedBeforeTheyAreWritten {
    (void)[self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    [self giveEveryFileTheClass:NSFileProtectionNone];
    NSMutableArray *asked = [self recordProtection:NO];
    XCTAssertTrue([self save:kNewSeed keys:YES passphrase:kNewPass in:[self store]]);
    NSString *class = NSFileProtectionCompleteUntilFirstUserAuthentication;
    for (NSString *name in @[@"wallet.enc.new", @"keys.enc"]) {
        XCTAssertTrue([asked containsObject:(@[name, class, @0])], @"%@: %@", name, asked);
    }
    for (NSString *name in @[@"wallet.enc", @"keys.enc"]) XCTAssertTrue([self isLeftOutOfBackups:name], @"%@", name);
    [self assertStore:[self store] opensWith:kNewPass keys:YES what:@"protected"];
}

// Such as those of a build that did not ask for it.
- (void)testTheFilesThatAreThereAreProtectedAtLaunch {
    NSDictionary *files = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    NSString *class = NSFileProtectionCompleteUntilFirstUserAuthentication;
    for (NSString *current in @[NSFileProtectionNone, NSFileProtectionComplete]) {
        [self setFiles:files];
        for (NSString *name in files) XCTAssertFalse([self isLeftOutOfBackups:name], @"Precondition");
        [self giveEveryFileTheClass:current];
        BOOL stronger = [current isEqual:NSFileProtectionComplete];
        NSMutableArray *asked = [self recordProtection:NO];
        INKWalletStore *store = [self store];
        for (NSString *name in files) {
            NSArray *expected = @[name, class, @([files[name] length])];
            XCTAssertEqual([asked containsObject:expected], !stronger, @"%@, %@: %@", current, name, asked);
            XCTAssertTrue([self isLeftOutOfBackups:name], @"%@", name);
        }
        XCTAssertEqualObjects([self files], files);
        [asked removeAllObjects];
        [self assertStore:store opensWith:kOldPass keys:YES what:current];
        XCTAssertEqualObjects(asked, @[], @"Only at launch");
    }
}

// A link may lead to a file that is not ours, and no file at all is no reason to fail.
- (void)testOnlyTheWalletsOwnFilesAreProtected {
    NSDictionary *files = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    XCTAssertEqual(unlink([[self path:@"wallet.enc"] fileSystemRepresentation]), 0);
    XCTAssertTrue([files[@"wallet.enc"] writeToFile:[self path:@"other"] atomically:NO]);
    [self giveEveryFileTheClass:NSFileProtectionNone];
    XCTAssertEqual(symlink([[self path:@"other"] fileSystemRepresentation],
                           [[self path:@"wallet.enc"] fileSystemRepresentation]), 0);
    XCTAssertTrue([files[@"keys.enc"] writeToFile:[self path:@".ink_s0"] atomically:NO]);
    NSMutableArray *asked = [self recordProtection:NO];
    (void)[self store];
    for (NSArray *each in asked) XCTAssertEqualObjects(each[0], @"keys.enc");
    XCTAssertFalse([self isLeftOutOfBackups:@"other"]);
    XCTAssertFalse([self isLeftOutOfBackups:@".ink_s0"]);
}

// The class is a second barrier. Without it, or before the first unlock of the phone,
// the wallet must stay as it is.
- (void)testAWalletIsSavedAndOpensWhenItsFilesCannotBeProtected {
    NSDictionary *files = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    [self giveEveryFileTheClass:NSFileProtectionNone];
    NSMutableArray *asked = [self recordProtection:YES];
    SEL selector = @selector(setResourceValue:forKey:error:);
    Method method = class_getInstanceMethod([NSURL class], selector);
    IMP original = method_setImplementation(method, imp_implementationWithBlock(
        ^BOOL(id __unused url, id __unused value, id __unused key, NSError **__unused error) { return NO; }));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];

    INKWalletStore *store = [self store];
    [self assertStore:store opensWith:kOldPass keys:YES what:@"at launch"];
    XCTAssertTrue([self save:kNewSeed keys:YES passphrase:kNewPass in:store]);
    [self assertStore:[self store] opensWith:kNewPass keys:YES what:@"after a save"];
    XCTAssertGreaterThan(asked.count, (NSUInteger)0, @"Precondition");

    [self setFiles:files];
    for (NSString *name in files) XCTAssertEqual(chmod([[self path:name] fileSystemRepresentation], 0), 0);
    store = [self store];
    XCTAssertTrue([store walletExists]);
    XCTAssertNil([store loadMnemonicWithPassphrase:kOldPass]);
    for (NSString *name in files) XCTAssertEqual(chmod([[self path:name] fileSystemRepresentation], 0600), 0);
    XCTAssertEqualObjects([self files], files);
    [self assertStore:store opensWith:kOldPass keys:YES what:@"readable again"];
}

#pragma mark - Loading while saving

// A load repairs an interrupted save, so it must not take the files of a save
// still under way on another thread for one.
- (void)testLoadingDuringASaveDoesNotDisturbIt {
    [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    INKFaultyStore *store = [[INKFaultyStore alloc] initWithDirectory:self.directory];
    dispatch_group_t loads = dispatch_group_create();
    NSMutableArray *seeds = [NSMutableArray array];
    sStepsTaken = 0;
    NSThread *saving = [NSThread currentThread];
    sAfterStep = ^{
        if ([NSThread currentThread] != saving) return;
        dispatch_semaphore_t started = dispatch_semaphore_create(0);
        dispatch_group_async(loads, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
            dispatch_semaphore_signal(started);
            NSString *seed = [store loadMnemonicWithPassphrase:kNewPass];
            @synchronized(seeds) { [seeds addObject:seed ?: [NSNull null]]; }
        });
        dispatch_semaphore_wait(started, DISPATCH_TIME_FOREVER);
    };
    BOOL saved = [self save:kNewSeed keys:YES passphrase:kNewPass in:store];
    XCTAssertEqual(dispatch_group_wait(loads,
        dispatch_time(DISPATCH_TIME_NOW, 60 * (int64_t)NSEC_PER_SEC)), 0);
    sAfterStep = nil;
    XCTAssertTrue(saved);
    XCTAssertGreaterThan(seeds.count, (NSUInteger)3);
    for (id seed in seeds) XCTAssertEqualObjects(seed, kNewSeed, @"Every load waited for the save");
    [self assertStore:store opensWith:kNewPass keys:YES what:@"after the save"];
}

#pragma mark - The app is stopped during a wipe

- (BOOL)deviceKeyExists {
    return SecItemCopyMatching((__bridge CFDictionaryRef)@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"com.phrontizo.inkan",
        (__bridge id)kSecAttrAccount: @"device-key",
    }, NULL) == errSecSuccess;
}

- (INKBruteForceGuard *)guardOf:(INKWalletStore *)store {
    return [[INKBruteForceGuard alloc] initWithStoragePath:[store guardPath]];
}

/// A wallet, and a counter that says that ten wrong passphrases have been
/// entered. With what a write of the counter leaves if it is stopped.
- (void)setFilesWithAWipeDue:(NSDictionary *)wallet {
    [self setFiles:wallet];
    INKBruteForceGuard *guard = [self guardOf:[self store]];
    [guard setValue:@9 forKey:@"attempts"];
    [guard recordFailedAttempt];
    XCTAssertTrue([guard shouldWipe]);
    XCTAssertTrue([@"left" writeToFile:[self path:@".ink_s0.tmp"] atomically:NO
                              encoding:NSUTF8StringEncoding error:nil]);
    XCTAssertTrue([self deviceKeyExists]);
}

// A wipe deletes wallet.enc first and the counter later. Stopped in between, it
// leaves a counter that says that a wipe is due, with no wallet to erase: the
// next one made or imported would be erased instead.
- (void)testAWipeThatWasStoppedDoesNotEraseTheNextWallet {
    NSDictionary *wallet = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    NSInteger step = 1;
    for (BOOL stopped = YES; stopped && step < 20; step++) {
        [self setFilesWithAWipeDue:wallet];
        INKFaultyStore *store = [[INKFaultyStore alloc] initWithDirectory:self.directory];
        sStepsTaken = 0;
        sFaultyStep = step;
        sStops = YES;
        stopped = NO;
        @try {
            [store wipe];
        } @catch (NSException *exception) {
            XCTAssertEqualObjects(exception.name, kStopped);
            stopped = YES;
        }
        sFaultyStep = 0;

        INKWalletStore *next = [self store];
        if ([next walletExists]) {
            // At most overwritten. The unlock screen wipes the rest.
            XCTAssertEqual(step, 1);
            XCTAssertTrue([[self guardOf:next] shouldWipe]);
            continue;
        }
        NSString *what = [NSString stringWithFormat:@"stopped at step %ld", (long)step];
        XCTAssertEqualObjects([self files].allKeys, @[], @"%@", what);
        XCTAssertFalse([self deviceKeyExists], @"%@", what);
        XCTAssertTrue([self save:kNewSeed keys:YES passphrase:kNewPass in:next]);
        INKBruteForceGuard *guard = [self guardOf:next];
        XCTAssertFalse([guard shouldWipe], @"%@: the new wallet would be erased", what);
        XCTAssertEqual([guard failedAttemptCount], (NSInteger)0, @"%@", what);
        [self assertStore:next opensWith:kNewPass keys:YES what:what];
    }
    XCTAssertGreaterThan(step, 5);
}

// The same, stopped again while the rest of the wipe is made up for.
- (void)testFinishingAWipeCanItselfBeStopped {
    NSDictionary *wallet = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    NSInteger step = 1;
    for (BOOL stopped = YES; stopped && step < 20; step++) {
        [self setFilesWithAWipeDue:@{@"keys.enc": wallet[@"keys.enc"], @"wallet.enc": wallet[@"wallet.enc"]}];
        XCTAssertEqual(unlink([[self path:@"wallet.enc"] fileSystemRepresentation]), 0);
        sStepsTaken = 0;
        sFaultyStep = step;
        sStops = YES;
        stopped = NO;
        @try {
            (void)[[INKFaultyStore alloc] initWithDirectory:self.directory];
        } @catch (NSException *exception) {
            XCTAssertEqualObjects(exception.name, kStopped);
            stopped = YES;
        }
        sFaultyStep = 0;
        (void)[self store];
        XCTAssertEqualObjects([self files].allKeys, @[], @"stopped at step %ld", (long)step);
        XCTAssertFalse([self deviceKeyExists]);
    }
    XCTAssertGreaterThan(step, 3);
}

// Only the certain absence of wallet.enc says that a wipe was stopped. In each
// of these states there is a wallet, or it cannot be told that there is none.
- (void)testNothingIsWipedWhileAWalletExistsOrMightExist {
    NSDictionary *wallet = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    const char *directory = [self.directory fileSystemRepresentation];
    const char *file = [[self path:@"wallet.enc"] fileSystemRepresentation];
    NSString *elsewhere = [self.directory stringByAppendingString:@"_elsewhere"];
    [self addTeardownBlock:^{ [[NSFileManager defaultManager] removeItemAtPath:elsewhere error:nil]; }];
    void (^nothing)(void) = ^{};
    // Each: what is the matter, how it comes about, and how to end it.
    NSArray *states = @[
        @[@"a wallet", nothing, nothing],
        @[@"empty", ^{ truncate(file, 0); }, nothing],
        @[@"unreadable", ^{ chmod(file, 0); }, ^{ chmod(file, 0600); }],
        @[@"the directory cannot be searched", ^{ chmod(directory, 0600); }, ^{ chmod(directory, 0700); }],
        @[@"the directory cannot be used at all", ^{ chmod(directory, 0); }, ^{ chmod(directory, 0700); }],
        @[@"a link to nowhere", ^{ unlink(file); symlink("/nonexistent/wallet", file); }, nothing],
        @[@"the directory is not there", ^{ rename(directory, [elsewhere fileSystemRepresentation]);
                                            symlink("/nonexistent/directory", directory); },
          ^{ unlink(directory); rename([elsewhere fileSystemRepresentation], directory); }],
        // A save that was stopped, and whose repair cannot delete what is left.
        @[@"an interrupted save", ^{ rename(file, [[self path:@"wallet.enc.new"] fileSystemRepresentation]);
                                     chmod(directory, 0500); }, ^{ chmod(directory, 0700); }],
    ];
    for (NSArray *state in states) {
        [self setFilesWithAWipeDue:wallet];
        void (^begin)(void) = state[1], (^end)(void) = state[2];
        NSDictionary *before = [self files];
        begin();
        if ([state[0] isEqual:@"an interrupted save"] || [state[0] isEqual:@"empty"]) before = [self files];
        (void)[self store];
        end();
        NSMutableDictionary *after = [[self files] mutableCopy];
        XCTAssertEqual(after.count, before.count, @"%@: %@", state[0], after.allKeys);
        for (NSString *name in after) {
            if ([name isEqual:@"wallet.enc"] && [state[0] isEqual:@"a link to nowhere"]) continue;
            if ([name isEqual:@"wallet.enc.new"]) continue; // overwritten by the repair
            XCTAssertEqualObjects(after[name], before[name], @"%@: %@", state[0], name);
        }
        XCTAssertTrue([self deviceKeyExists], @"%@", state[0]);
    }
}

#pragma mark - A wipe that fails

- (void)makeDeletable:(NSString *)name {
    XCTAssertEqual(chflags([[self path:name] fileSystemRepresentation], 0), 0);
}

- (void)makeUndeletable:(NSString *)name {
    XCTAssertEqual(chflags([[self path:name] fileSystemRepresentation], UF_IMMUTABLE), 0);
    NSString *path = [self path:name];
    [self addTeardownBlock:^{ chflags([path fileSystemRepresentation], 0); }];
}

// While a file of the wallet is there, so must be the count: otherwise ten more
// passphrases could be tried on it.
- (void)testAWipeThatLeavesAFileSaysSoAndKeepsTheCount {
    NSDictionary *wallet = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    for (NSString *name in @[@"wallet.enc", @"keys.enc", @"wallet.enc.new", @"keys.enc.old"]) {
        [self setFilesWithAWipeDue:wallet];
        INKWalletStore *store = [self store];
        if (!wallet[name]) XCTAssertTrue([wallet[@"wallet.enc"] writeToFile:[self path:name] atomically:NO]);
        NSData *counter = [NSData dataWithContentsOfFile:[store guardPath]];
        [self makeUndeletable:name];

        for (int i = 0; i < 2; i++) {
            XCTAssertFalse([store wipe], @"%@", name);
            XCTAssertNotNil([self files][name], @"Precondition");
            XCTAssertEqualObjects([NSData dataWithContentsOfFile:[store guardPath]], counter, @"%@", name);
            XCTAssertTrue([self deviceKeyExists], @"%@", name);
            XCTAssertTrue([[self guardOf:store] shouldWipe], @"%@", name);
        }
        [self makeDeletable:name];
        XCTAssertTrue([store wipe], @"%@", name);
        XCTAssertEqualObjects([self files].allKeys, @[], @"%@", name);
        XCTAssertFalse([self deviceKeyExists], @"%@", name);
    }
}

// keys.enc is all that shows that the passphrase of a damaged wallet is right. Without it
// the owner would be told that it is wrong, and be offered no way on after a restart.
- (void)testAWipeThatLeavesTheWalletLeavesItsKeys {
    NSDictionary *intact = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    NSMutableDictionary *damaged = [intact mutableCopy];
    NSMutableData *file = [intact[@"wallet.enc"] mutableCopy];
    ((uint8_t *)file.mutableBytes)[file.length - 1] ^= 1;
    damaged[@"wallet.enc"] = file;
    const char *directory = [self.directory fileSystemRepresentation];
    for (NSDictionary *files in @[intact, damaged]) {
        for (NSNumber *overwritten in @[@NO, @YES]) {
            NSString *what = [NSString stringWithFormat:@"%@, overwritten: %@", files == intact ? @"intact" : @"damaged", overwritten];
            [self setFiles:files];
            [[self guardOf:[self store]] recordFailedAttempt];
            // In a folder that cannot be changed, a file can still be overwritten.
            if (overwritten.boolValue) XCTAssertEqual(chmod(directory, 0500), 0); else [self makeUndeletable:@"wallet.enc"];
            XCTAssertFalse([[self store] wipe], @"%@", what);
            if (overwritten.boolValue) XCTAssertEqual(chmod(directory, 0700), 0); else [self makeDeletable:@"wallet.enc"];
            XCTAssertEqualObjects([self files][@"keys.enc"], files[@"keys.enc"], @"%@", what);

            // After a restart
            INKWalletStore *store = [self store];
            INKBruteForceGuard *guard = [self guardOf:store];
            NSDictionary *keys = nil;
            BOOL opens = files == intact && !overwritten.boolValue;
            XCTAssertEqual([store checkPassphrase:kOldPass countedBy:guard mnemonic:NULL keys:&keys keysUnreadable:NULL],
                           opens ? INKPassphraseCorrect : INKPassphraseCorrectButWalletDamaged, @"%@", what);
            XCTAssertEqualObjects(keys[INKRestoreHeightKey], opens ? @111 : nil, @"%@", what);
            XCTAssertEqual([guard failedAttemptCount], (NSInteger)(opens ? 0 : 1), @"%@", what);
            XCTAssertTrue([store wipe], @"%@", what);
            XCTAssertEqualObjects([self files].allKeys, @[], @"%@", what);
        }
    }
}

- (void)testAWipeWithNothingToEraseSucceeds {
    XCTAssertTrue([[self store] wipe]);
}

// The rest of the wipe can be made up for only once the file can be deleted. By
// then somebody may be making the next wallet.
- (void)testANewWalletBeginsWithoutTheCountOfTheOldOne {
    NSDictionary *wallet = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    [self setFilesWithAWipeDue:wallet];
    XCTAssertEqual(unlink([[self path:@"wallet.enc"] fileSystemRepresentation]), 0);
    [self makeUndeletable:@"keys.enc"];
    INKWalletStore *store = [self store];
    XCTAssertFalse([store walletExists]);
    XCTAssertTrue([[self guardOf:store] shouldWipe], @"The key record is still there");
    XCTAssertFalse([self saveNew:store backedUp:YES], @"Nor could it be replaced");
    XCTAssertFalse([store walletExists]);

    [self makeDeletable:@"keys.enc"];
    XCTAssertTrue([self saveNew:store backedUp:YES]);
    INKBruteForceGuard *guard = [self guardOf:store];
    XCTAssertFalse([guard shouldWipe], @"The new wallet would be erased");
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)0);
    XCTAssertTrue([guard isDelayElapsed]);
    [self assertStore:[self store] opensWith:kNewPass keys:YES what:@"the new one"];
}

#pragma mark - A new wallet and one that is there

- (BOOL)saveNew:(INKWalletStore *)store backedUp:(BOOL)backedUp {
    return [store saveNewMnemonic:kNewSeed address:@"4new" viewKey:@"new view key" spendKey:@"new spend key"
                    restoreHeight:222 backedUp:backedUp withPassphrase:kNewPass];
}

- (void)testAWalletThatCannotBeLookedAtExists {
    (void)[self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    INKWalletStore *store = [self store];
    XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0), 0);
    XCTAssertTrue([store walletExists]);
    XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0700), 0);
    XCTAssertTrue([store walletExists]);
    XCTAssertTrue([store wipe]);
    XCTAssertFalse([store walletExists]);
}

- (void)testANewWalletIsNeverSavedOverOneThatIsThere {
    NSDictionary *files = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    INKWalletStore *store = [self store];
    XCTAssertFalse([self saveNew:store backedUp:YES]);
    XCTAssertEqualObjects([self files], files);

    XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0), 0);
    XCTAssertFalse([self saveNew:store backedUp:YES]);
    XCTAssertEqual(chmod([self.directory fileSystemRepresentation], 0700), 0);
    XCTAssertEqualObjects([self files], files);

    // One that has been damaged may still be repaired from a copy of the phone.
    XCTAssertTrue([[NSData data] writeToFile:[self path:@"wallet.enc"] atomically:NO]);
    XCTAssertFalse([self saveNew:store backedUp:YES]);
    XCTAssertEqualObjects([self files][@"keys.enc"], files[@"keys.enc"]);

    XCTAssertTrue([store wipe]);
    XCTAssertTrue([self saveNew:store backedUp:YES]);
    [self assertStore:[self store] opensWith:kNewPass keys:YES what:@"after a wipe"];
}

#pragma mark - What is decrypted can be erased

/// Everything that these two methods of the store return until the test ends.
- (NSMutableArray *)recordWhatIsDecrypted {
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *name in @[@"mnemonicFrom:", @"keysFrom:"]) {
        SEL selector = NSSelectorFromString(name);
        Method method = class_getInstanceMethod([INKWalletStore class], selector);
        typedef id (*From)(id, SEL, id);
        From original = (From)method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^id(id me, id plaintext) {
            id result = original(me, selector, plaintext);
            if (result) [found addObject:result];
            return result;
        }));
        [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
    }
    return found;
}

- (void)testTheSeedAndTheKeysCanBeErased {
    (void)[self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    NSMutableArray *found = [self recordWhatIsDecrypted];
    INKWalletStore *store = [self store];
    INKBruteForceGuard *guard = [self guardOf:store];
    NSMutableString *mnemonic = nil;
    NSDictionary *keys = nil;
    XCTAssertEqual([store checkPassphrase:kOldPass countedBy:guard mnemonic:&mnemonic keys:&keys keysUnreadable:NULL],
                   INKPassphraseCorrect);
    XCTAssertEqualObjects(mnemonic, kOldSeed);
    XCTAssertEqualObjects(keys[@"viewKey"], @"old view key");
    XCTAssertTrue([found containsObject:mnemonic] && [found containsObject:keys], @"The same objects, not copies");
    NSString *viewKey = keys[@"viewKey"], *spendKey = keys[@"spendKey"];
    INKZeroString(mnemonic);
    [INKWalletStore eraseKeys:keys];
    XCTAssertEqualObjects(mnemonic, @"");
    XCTAssertEqualObjects(viewKey, @"");
    XCTAssertEqualObjects(spendKey, @"");
    XCTAssertEqualObjects(keys[@"address"], @"4old", @"No secret, and others go on using it");
    XCTAssertEqualObjects(keys[INKRestoreHeightKey], @111);
}

// A caller cannot erase what it has not been given.
- (void)testWhatACheckDoesNotHandOutIsErased {
    NSDictionary *files = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    NSMutableArray *found = [self recordWhatIsDecrypted];
    INKWalletStore *store = [self store];
    INKBruteForceGuard *guard = [self guardOf:store];
    XCTAssertEqual([store checkPassphrase:kOldPass countedBy:guard mnemonic:NULL keys:NULL keysUnreadable:NULL],
                   INKPassphraseCorrect);
    // The key record of another save opens, but is not used.
    NSMutableDictionary *mixed = [files mutableCopy];
    mixed[@"wallet.enc"] = [self filesWithSeed:kOldSeed keys:NO passphrase:kOldPass][@"wallet.enc"];
    [self setFiles:mixed];
    NSDictionary *keys = nil;
    for (int i = 0; i < 9; i++) [guard recordFailedAttempt]; // the tenth tries both files
    [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
    XCTAssertEqual([store checkPassphrase:kOldPass countedBy:guard mnemonic:NULL keys:&keys keysUnreadable:NULL],
                   INKPassphraseCorrect);
    XCTAssertNil(keys);
    // The wallet file is damaged.
    mixed[@"wallet.enc"] = [NSData data];
    [self setFiles:mixed];
    XCTAssertEqual([store checkPassphrase:kOldPass countedBy:guard mnemonic:NULL keys:&keys keysUnreadable:NULL],
                   INKPassphraseCorrectButWalletDamaged);
    XCTAssertNil(keys);

    XCTAssertEqual(found.count, (NSUInteger)5);
    for (id each in found) {
        if ([each isKindOfClass:[NSString class]]) {
            XCTAssertEqualObjects(each, @"");
        } else {
            XCTAssertEqualObjects(each[@"viewKey"], @"");
            XCTAssertEqualObjects(each[@"spendKey"], @"");
        }
    }
}

#pragma mark - Nothing to save

- (void)testSavingWithoutASeedIsRefused {
    NSDictionary *before = [self filesWithSeed:kOldSeed keys:YES passphrase:kOldPass];
    INKWalletStore *store = [self store];
    NSString *missing = nil;
    XCTAssertFalse([self save:missing keys:YES passphrase:kNewPass in:store]);
    XCTAssertFalse([self save:@"" keys:YES passphrase:kNewPass in:store]);
    XCTAssertEqualObjects([self files], before);
}

@end
