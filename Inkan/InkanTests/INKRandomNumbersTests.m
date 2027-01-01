// INKRandomNumbersTests.m — what is left of the random numbers once a wallet is closed.
//
// Monero draws all its random numbers, new seeds and the secrets of a signature among
// them, from one state of 200 bytes. Each draw changes the state in a way that can be
// undone, so whoever read it later could work out the earlier numbers. Closing a wallet
// therefore mixes random numbers of the system into it.
#import <XCTest/XCTest.h>
#import <dlfcn.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <objc/runtime.h>
#import "INKHeldWallet.h"
#import "INKUnsignedTxFixtures.h"
// monero_c's header declares its no-argument functions as f() rather than
// f(void); silence -Wstrict-prototypes for that header alone.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wstrict-prototypes"
#include "monero_wallet2_api_c.h"
#pragma clang diagnostic pop

@interface INKWallet (RandomNumbersTesting)
@property (nonatomic, assign) void *walletPtr;
+ (void)closeWallet:(void *)walletPtr manager:(void *)walletManagerPtr;
+ (BOOL)mixInSystemEntropy;
+ (void)endProcess;
@end

/// Monero's state, and the step it takes at each draw. Neither is exported.
static const size_t kStateSize = 200, kMixedIn = 32;
static uint8_t *sState;
static void (*sKeccak)(uint64_t state[25], int rounds);

/// The address of a function or variable of monero_c's library that is not exported,
/// from the library's own list of symbols. NULL unless exactly one has that name.
static void *INKSymbolInLibrary(const char *name) {
    Dl_info info;
    if (!dladdr((const void *)MONERO_free, &info)) return NULL;
    const struct mach_header_64 *header = info.dli_fbase;
    const struct load_command *command = (const void *)(header + 1);
    const struct symtab_command *table = NULL;
    uint64_t text = 0, linkedit = 0;
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (command->cmd == LC_SYMTAB) table = (const void *)command;
        if (command->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *segment = (const void *)command;
            if (strcmp(segment->segname, SEG_TEXT) == 0) text = segment->vmaddr;
            if (strcmp(segment->segname, SEG_LINKEDIT) == 0) linkedit = segment->vmaddr - segment->fileoff;
        }
        command = (const void *)((const char *)command + command->cmdsize);
    }
    if (!table) return NULL;
    const char *base = (const char *)header - text;
    const struct nlist_64 *symbols = (const void *)(base + linkedit + table->symoff);
    const char *names = base + linkedit + table->stroff;
    void *found = NULL;
    for (uint32_t i = 0; i < table->nsyms; i++) {
        if ((symbols[i].n_type & N_STAB) || (symbols[i].n_type & N_TYPE) != N_SECT) continue;
        if (strcmp(names + symbols[i].n_un.n_strx, name) != 0) continue;
        if (found) return NULL;
        found = (void *)(base + symbols[i].n_value);
    }
    return found;
}

static NSData *INKStateNow(void) {
    return [NSData dataWithBytes:sState length:kStateSize];
}

/// `state` after `draws` draws from it.
static NSData *INKStateAfter(NSData *state, int draws) {
    uint64_t words[25];
    [state getBytes:words length:kStateSize];
    for (int i = 0; i < draws; i++) sKeccak(words, 24);
    return [NSData dataWithBytes:words length:kStateSize];
}

/// What closing did, in order: "close" and "mix".
static NSMutableArray *sSteps;
static BOOL sEntropyFails;
static void (^sOnMix)(void);
static IMP sClose, sMix, sEnd;

static void INKRecordingClose(id self, SEL _cmd, void *wallet, void *manager) {
    [sSteps addObject:@"close"];
    ((void (*)(id, SEL, void *, void *))sClose)(self, _cmd, wallet, manager);
}

static BOOL INKRecordingMix(id self, SEL _cmd) {
    [sSteps addObject:@"mix"];
    if (sOnMix) sOnMix();
    return sEntropyFails ? NO : ((BOOL (*)(id, SEL))sMix)(self, _cmd);
}

static void INKRecordedEnd(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    [sSteps addObject:@"end"];
}

@interface INKRandomNumbersTests : XCTestCase
@end

@implementation INKRandomNumbersTests

+ (IMP)replace:(SEL)selector with:(IMP)standIn {
    return method_setImplementation(class_getClassMethod([INKWallet class], selector), standIn);
}

- (void)setUp {
    [super setUp];
    self.continueAfterFailure = NO;
    sState = INKSymbolInLibrary("_state");
    sKeccak = (void (*)(uint64_t *, int))INKSymbolInLibrary("_keccakf");
    XCTAssertTrue(sState != NULL && sKeccak != NULL, @"Not in the library, or not only once");
    self.continueAfterFailure = YES;
    sSteps = [NSMutableArray array];
    sEntropyFails = NO;
    sOnMix = nil;
    sClose = [INKRandomNumbersTests replace:@selector(closeWallet:manager:) with:(IMP)INKRecordingClose];
    sMix = [INKRandomNumbersTests replace:@selector(mixInSystemEntropy) with:(IMP)INKRecordingMix];
    sEnd = [INKRandomNumbersTests replace:@selector(endProcess) with:(IMP)INKRecordedEnd];
}

- (void)tearDown {
    [INKRandomNumbersTests replace:@selector(closeWallet:manager:) with:sClose];
    [INKRandomNumbersTests replace:@selector(mixInSystemEntropy) with:sMix];
    [INKRandomNumbersTests replace:@selector(endProcess) with:sEnd];
    sOnMix = nil;
    [super tearDown];
}

- (NSArray *)stepsSinceLastCall {
    NSArray *steps = [sSteps copy];
    [sSteps removeAllObjects];
    return steps;
}

- (INKWallet *)wallet {
    INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    XCTAssertNotNil(wallet);
    return wallet;
}

/// `later` comes from `earlier` by drawing alone, so it leads back there.
- (BOOL)onlyDrawsLieBetween:(NSData *)earlier and:(NSData *)later {
    for (int draws = 0; draws <= 1000; draws++) {
        if ([INKStateAfter(earlier, draws) isEqualToData:later]) return YES;
    }
    return NO;
}

// The state that the library draws from is the one these tests look at.
- (void)testANewWalletDrawsFromTheState {
    NSData *before = INKStateNow();
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];
    NSData *after = INKStateNow();
    XCTAssertNotEqualObjects(after, before);
    XCTAssertTrue([self onlyDrawsLieBetween:before and:after]);
    [wallet close];
}

- (void)testClosingAWalletLeavesNoWayBack {
    NSDictionary *ways = @{
        @"close": ^(INKWallet *__strong *wallet) { [*wallet close]; },
        @"requestClose": ^(INKWallet *__strong *wallet) { [*wallet requestClose]; },
        @"release": ^(INKWallet *__strong *wallet) { *wallet = nil; },
    };
    for (NSString *way in ways) {
        INKWallet *wallet = nil;
        @autoreleasepool {
            wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];
            XCTAssertNotNil(wallet.mnemonic);
        }
        NSData *before = INKStateNow();
        void (^leave)(INKWallet *__strong *) = ways[way];
        leave(&wallet);
        XCTAssertFalse([self onlyDrawsLieBetween:before and:INKStateNow()], @"%@", way);
    }
}

// The step before the numbers go in is that of any draw, and they are added to 32 of
// the 200 bytes. So the state is never worse than after a draw, whatever they are.
- (void)testTheSystemsNumbersAreAddedToTheStateAndNothingIsTakenAway {
    NSData *before = INKStateNow(), *drawn = INKStateAfter(before, 1);
    NSRange mixed = NSMakeRange(0, kMixedIn), rest = NSMakeRange(kMixedIn, kStateSize - kMixedIn);
    NSMutableSet *results = [NSMutableSet set];
    for (int i = 0; i < 4; i++) {
        memcpy(sState, before.bytes, kStateSize);
        XCTAssertTrue(MONERO_addSystemEntropy());
        NSData *after = INKStateNow();
        XCTAssertEqualObjects([after subdataWithRange:rest], [drawn subdataWithRange:rest]);
        XCTAssertNotEqualObjects([after subdataWithRange:mixed], [drawn subdataWithRange:mixed]);
        [results addObject:[after subdataWithRange:mixed]];
    }
    XCTAssertEqual(results.count, 4, @"Other numbers each time");
}

- (void)readAnAddressOf:(INKWallet *)wallet {
    @autoreleasepool { [wallet primaryAddress]; }
}

- (void)testTheNumbersAreMixedInLastAndInsideTheLock {
    INKWallet *wallet = [self wallet], *other = [self wallet];
    __block NSUInteger waiting = 0;
    sOnMix = ^{
        NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(readAnAddressOf:) object:other];
        thread.stackSize = 4 * 1024 * 1024;
        [thread start];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
        while ([INKWallet threadsWaitingForMonero] == 0 && [deadline timeIntervalSinceNow] > 0) {
            [NSThread sleepForTimeInterval:0.001];
        }
        waiting = [INKWallet threadsWaitingForMonero];
    };
    [wallet close];
    sOnMix = nil;
    XCTAssertEqual(waiting, 1);
    XCTAssertEqualObjects([self stepsSinceLastCall], (@[@"close", @"mix"]));
    [wallet close];
    [wallet requestClose];
    XCTAssertEqualObjects([self stepsSinceLastCall], @[], @"Once for each wallet");
    [other close];
    XCTAssertEqualObjects([self stepsSinceLastCall], (@[@"close", @"mix"]));

    // monero_c makes a wallet also for words that it refuses.
    XCTAssertNil([[INKWallet alloc] initFromMnemonic:@"no such words" password:@""]);
    XCTAssertEqualObjects([self stepsSinceLastCall], (@[@"close", @"mix"]));
}

// The alternative would be to go on with the secrets in memory. There is nothing to
// lose: the wallet is closed, and a save replaces both files or neither.
- (void)testTheAppEndsWhenTheSystemHasNoNumbers {
    INKWallet *wallet = [self wallet];
    sEntropyFails = YES;
    [wallet close];
    XCTAssertEqualObjects([self stepsSinceLastCall], (@[@"close", @"mix", @"end"]));
}

- (void)testNewWalletsAndSignaturesAreSoundAfterwards {
    NSMutableSet *seeds = [NSMutableSet set];
    for (int i = 0; i < 3; i++) {
        INKWallet *created = [[INKWallet alloc] initNewWalletWithPassword:@""];
        NSString *words = created.mnemonic, *address = created.primaryAddress;
        XCTAssertEqual([words componentsSeparatedByString:@" "].count, 25);
        [seeds addObject:words];
        [created close];
        INKWallet *restored = [[INKWallet alloc] initFromMnemonic:words password:@""];
        XCTAssertEqualObjects(restored.primaryAddress, address);
        [restored close];
    }
    XCTAssertEqual(seeds.count, 3);

    // monero_c checks what it has signed before it returns it.
    NSMutableSet *signatures = [NSMutableSet set];
    for (int i = 0; i < 2; i++) {
        INKWallet *wallet = [self wallet];
        NSString *signedUR = [wallet signLoadedUnsignedTransactionShownAs:
            [wallet parseUnsignedTransactionUR:kINKSignableTxUR]];
        XCTAssertNotNil(signedUR, @"%@", wallet.lastSignError);
        if (signedUR) [signatures addObject:signedUR];
        [wallet close];
    }
    XCTAssertEqual(signatures.count, 2);
}

@end
