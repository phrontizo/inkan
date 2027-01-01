// INKOutputsTests.m — which outputs the wallet knows as its own, and what is left
// of an import that is refused.
//
// monero_c finds the wallet's subaddresses in a table. The outputs of an import,
// the change of a transaction and the key images of both depend on it.
#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <malloc/malloc.h>
#import "INKHeldWallet.h"
#import "INKAppDelegate.h"
#import "INKMainViewController.h"
#import "INKImportOutputsViewController.h"
#import "INKReviewTransactionViewController.h"
#import "INKUnsignedTxFixtures.h"
#import "INKOutputFixtures.h"
// monero_c's header declares its no-argument functions as f() rather than
// f(void); silence -Wstrict-prototypes for that header alone.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wstrict-prototypes"
#include "monero_wallet2_api_c.h"
#pragma clang diagnostic pop

@interface INKWallet (OutputsTesting)
@property (nonatomic, readonly) void *walletPtr;
+ (BOOL)enlargeSubaddressTableOfWallet:(void *)walletPtr toAccounts:(uint32_t)accounts;
+ (void *)loadUnsignedTxUR:(NSString *)urString wallet:(void *)walletPtr;
+ (void)closeWallet:(void *)walletPtr manager:(void *)walletManagerPtr;
@end

/// The reason for refusing an output on a subaddress beyond the end of the table.
static NSString *const kUnknownOutput =
    @"Inkan does not recognise one of the outputs. Its subaddress may be too far beyond those used so far.";

/// The steps in which the table was enlarged, by the number of accounts, "load"
/// for each transaction loaded and "close" for each wallet closed, in order. Real
/// monero_c does the work.
static NSMutableArray *sSteps;
/// The threads that did them.
static NSMutableArray *sThreads;
/// The step that fails without doing anything, or 0.
static uint32_t sFailingStep;
static void (^sOnStep)(uint32_t accounts);
static IMP sEnlarge, sLoad, sClose;

static void INKRecordStep(id step) {
    @synchronized([INKWallet class]) {
        [sSteps addObject:step];
        [sThreads addObject:[NSThread currentThread]];
    }
}

static BOOL INKEnlargeStandIn(id self, SEL _cmd, void *wallet, uint32_t accounts) {
    INKRecordStep(@(accounts));
    if (sOnStep) sOnStep(accounts);
    if (accounts == sFailingStep) return NO;
    return ((BOOL (*)(id, SEL, void *, uint32_t))sEnlarge)(self, _cmd, wallet, accounts);
}

static void *INKRecordingLoad(id self, SEL _cmd, NSString *ur, void *wallet) {
    INKRecordStep(@"load");
    return ((void *(*)(id, SEL, NSString *, void *))sLoad)(self, _cmd, ur, wallet);
}

static void INKRecordingClose(id self, SEL _cmd, void *wallet, void *manager) {
    INKRecordStep(@"close");
    ((void (*)(id, SEL, void *, void *))sClose)(self, _cmd, wallet, manager);
}

/// The thread on which a wallet completes its table ahead of need.
static BOOL INKIsFill(NSThread *thread) {
    return [thread.name isEqualToString:@"INKWallet.subaddresses"];
}

/// How long to wait for that thread. On a busy Mac its low priority leaves it so
/// little that a single step can take a second.
static const int64_t kLongestWait = 180;  // seconds

static BOOL INKWaitAtMost(int64_t seconds, dispatch_semaphore_t semaphore) {
    return dispatch_semaphore_wait(semaphore,
        dispatch_time(DISPATCH_TIME_NOW, seconds * (int64_t)NSEC_PER_SEC)) == 0;
}

@interface INKOutputsTests : XCTestCase
@end

@implementation INKOutputsTests

+ (IMP)replace:(SEL)selector with:(IMP)standIn {
    return method_setImplementation(class_getClassMethod([INKWallet class], selector), standIn);
}

- (void)setUp {
    [super setUp];
    sSteps = [NSMutableArray array];
    sThreads = [NSMutableArray array];
    sFailingStep = 0;
    sOnStep = nil;
    sEnlarge = [INKOutputsTests replace:@selector(enlargeSubaddressTableOfWallet:toAccounts:) with:(IMP)INKEnlargeStandIn];
    sLoad = [INKOutputsTests replace:@selector(loadUnsignedTxUR:wallet:) with:(IMP)INKRecordingLoad];
    sClose = NULL;
}

- (void)tearDown {
    [INKOutputsTests replace:@selector(enlargeSubaddressTableOfWallet:toAccounts:) with:sEnlarge];
    [INKOutputsTests replace:@selector(loadUnsignedTxUR:wallet:) with:sLoad];
    if (sClose) [INKOutputsTests replace:@selector(closeWallet:manager:) with:sClose];
    sOnStep = nil;
    [super tearDown];
}

/// Until the end of the test, closes are steps too.
- (void)recordCloses {
    sClose = [INKOutputsTests replace:@selector(closeWallet:manager:) with:(IMP)INKRecordingClose];
}

- (NSUInteger)stepCount {
    @synchronized([INKWallet class]) { return sSteps.count; }
}

- (NSArray *)stepsSinceLastCall {
    @synchronized([INKWallet class]) {
        NSArray *steps = [sSteps copy];
        [sSteps removeAllObjects];
        [sThreads removeAllObjects];
        return steps;
    }
}

- (NSArray *)stepsFrom:(uint32_t)first to:(uint32_t)last {
    NSMutableArray *steps = [NSMutableArray array];
    for (uint32_t i = first; i <= last; i++) [steps addObject:@(i)];
    return steps;
}

- (NSArray *)stepsFrom:(uint32_t)first {
    return [self stepsFrom:first to:50];
}

/// How many of the steps so far were made ahead of need, once all of them are
/// known to come before any other.
- (NSUInteger)stepsOfTheFill {
    @synchronized([INKWallet class]) {
        NSUInteger count = 0;
        for (NSThread *thread in sThreads) if (INKIsFill(thread)) count++;
        for (NSUInteger i = 0; i < count; i++) XCTAssertTrue(INKIsFill(sThreads[i]), @"%lu", (unsigned long)i);
        return count;
    }
}

- (INKWallet *)wallet {
    INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    XCTAssertNotNil(wallet);
    return wallet;
}

- (NSString *)taken:(const char *)string {
    NSString *result = [NSString stringWithUTF8String:string];
    MONERO_free((void *)string);
    return result;
}

/// The wallet's outputs, one line each: subaddress, amount, key image, whether it
/// is known, and whether the output is spent.
- (NSArray *)outputsOf:(INKWallet *)wallet {
    void *coins = MONERO_Wallet_coins(wallet.walletPtr);
    MONERO_Coins_refresh(coins);
    NSMutableArray *lines = [NSMutableArray array];
    for (int i = 0; i < MONERO_Coins_count(coins); i++) {
        void *coin = MONERO_Coins_coin(coins, i);
        [lines addObject:[NSString stringWithFormat:@"(%u,%u) %llu %@ %@ %@",
            MONERO_CoinsInfo_subaddrAccount(coin), MONERO_CoinsInfo_subaddrIndex(coin),
            MONERO_CoinsInfo_amount(coin), [self taken:MONERO_CoinsInfo_keyImage(coin)],
            MONERO_CoinsInfo_keyImageKnown(coin) ? @"known" : @"unknown",
            MONERO_CoinsInfo_spent(coin) ? @"spent" : @"unspent"]];
    }
    return lines;
}

/// The outputs, and the accounts and subaddresses the wallet counts as used.
- (NSArray *)stateOf:(INKWallet *)wallet {
    NSMutableArray *state = [[self outputsOf:wallet] mutableCopy];
    size_t accounts = MONERO_Wallet_numSubaddressAccounts(wallet.walletPtr);
    for (uint32_t i = 0; i < accounts; i++) {
        [state addObject:[NSString stringWithFormat:@"account %u: %zu subaddresses, balance %llu", i,
            MONERO_Wallet_numSubaddresses(wallet.walletPtr, i), MONERO_Wallet_balance(wallet.walletPtr, i)]];
    }
    return state;
}

/// What -outputsOf: gives once kINKGoodOutputsUR has been imported.
- (NSArray *)goodOutputs {
    return @[
        [NSString stringWithFormat:@"(0,0) 1000000000000 %@ known unspent", kINKGoodKeyImages[0]],
        [NSString stringWithFormat:@"(3,7) 2000000000000 %@ known unspent", kINKGoodKeyImages[1]],
        [NSString stringWithFormat:@"(0,150) 3000000000000 %@ known unspent", kINKGoodKeyImages[2]],
    ];
}

/// Every QR with an output on (0,201) among good ones.
- (NSDictionary *)badOutputs {
    return @{
        @"first": kINKBadFirstUR,
        @"in the middle": kINKBadMiddleUR,
        @"last": kINKBadLastUR,
        @"last, older format": kINKBadLastOldFormatUR,
        @"first, key images known": kINKBadFirstKnownUR,
        @"in the middle, key images known": kINKBadMiddleKnownUR,
        @"last, key images known": kINKBadLastKnownUR,
        @"last, key images known, older format": kINKBadLastKnownOldFormatUR,
        @"last, key images known, one spent": kINKSpentAndBadLastUR,
    };
}

- (BOOL)signs:(NSString *)ur with:(INKWallet *)wallet {
    NSDictionary *details = [wallet parseUnsignedTransactionUR:ur];
    if (!details) return NO;
    // Not .location: it is 0, and not NSNotFound, when there is no string at all.
    return [[wallet signLoadedUnsignedTransactionShownAs:details] rangeOfString:@"ur:xmr-txsigned/"].length > 0;
}

#pragma mark - The table of subaddresses

- (void)testOutputsOfEverySubaddressInTheTableAreAccepted {
    for (NSString *ur in @[kINKGoodOutputsUR, kINKGoodOutputsOldFormatUR]) {
        INKWallet *wallet = [self wallet];
        XCTAssertTrue([wallet importOutputsUR:ur], @"%@", [wallet lastError]);
        XCTAssertEqualObjects([self outputsOf:wallet], [self goodOutputs]);
        XCTAssertTrue([[wallet exportKeyImagesUR:130] rangeOfString:@"ur:xmr-keyimage/"].length > 0);
        [wallet close];
    }
}

- (void)testTheTableEndsWhereItAlwaysDid {
    NSArray *accepted = @[kINKOutput0_200UR, kINKOutput3_7UR, kINKOutput3_200UR, kINKOutput50_0UR];
    for (NSString *ur in accepted) {
        INKWallet *wallet = [self wallet];
        XCTAssertTrue([wallet importOutputsUR:ur], @"%lu: %@", (unsigned long)[accepted indexOfObject:ur], [wallet lastError]);
        [wallet close];
    }
    // An account that has received nothing yet is no exception: monero_c used to
    // accept any index there, and made every subaddress up to it.
    NSArray *refused = @[kINKOutput0_201UR, kINKOutput3_201UR, kINKOutput51_0UR];
    for (NSString *ur in refused) {
        INKWallet *wallet = [self wallet];
        XCTAssertFalse([wallet importOutputsUR:ur], @"%lu", (unsigned long)[refused indexOfObject:ur]);
        XCTAssertEqualObjects([wallet lastError], kUnknownOutput);
        XCTAssertFalse([INKWallet scanningAgainMayHelpAfter:[wallet lastError]]);
        [wallet close];
    }
}

- (void)testTransactionsOfEverySubaddressInTheTableAreSigned {
    INKWallet *wallet = [self wallet];
    XCTAssertTrue([self signs:kINKTxFrom0_150UR with:wallet], @"Output on (0,150): %@", wallet.lastSignError);
    [wallet close];

    wallet = [self wallet];
    XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR]);
    XCTAssertTrue([self signs:kINKTxFrom3_7UR with:wallet], @"Output on (3,7): %@", wallet.lastSignError);
    [wallet close];
}

// The end of the table moves with what the wallet receives: 200 subaddresses beyond the
// last one used. A payment that arrived there since the last import is therefore known
// to be the wallet's, and the review screen can ask for the outputs.
- (void)testAnImportEnlargesTheTable {
    for (NSString *outputs in @[kINKGoodOutputsUR, kINKGoodOutputsOldFormatUR]) {
        INKWallet *wallet = [self wallet];
        XCTAssertFalse([self signs:kINKTxFrom0_300UR with:wallet]);
        XCTAssertTrue([wallet.lastSignError rangeOfString:@"transaction was not constructed"].length > 0,
            @"(0,300) is not in the table yet: %@", wallet.lastSignError);
        XCTAssertTrue([wallet importOutputsUR:outputs], @"%@", [wallet lastError]);
        XCTAssertFalse([self signs:kINKTxFrom0_300UR with:wallet]);
        XCTAssertTrue([wallet.lastSignError rangeOfString:@"No record of output 3 "].length > 0, @"%@", wallet.lastSignError);
        [wallet close];
    }
}

#pragma mark - Where the change goes

// Wallets send change to the main address of the account that pays, and a wallet
// restored from its words looks at the first 50 accounts. The review screen does not
// show the change, so nobody would notice if it went anywhere else.
- (void)testChangeToTheMainAddressOfAnAccountIsSigned {
    NSDictionary *accepted = @{ @"(1,0)": kINKTxWithChangeTo1_0UR, @"(49,0)": kINKTxWithChangeTo49_0UR };
    for (NSString *where in accepted) {
        INKWallet *wallet = [self wallet];
        XCTAssertTrue([self signs:accepted[where] with:wallet], @"%@: %@", where, wallet.lastSignError);
        [wallet close];
    }
}

- (void)testChangeThatARestoredWalletMightNotFindIsRefused {
    NSDictionary *refused = @{ @"(0,7)": kINKTxWithChangeTo0_7UR, @"(50,0)": kINKTxWithChangeTo50_0UR };
    for (NSString *where in refused) {
        // With an output on (50,0) the wallet knows both addresses as its own.
        for (NSString *outputs in @[@"", kINKOutput50_0UR]) {
            INKWallet *wallet = [self wallet];
            if (outputs.length > 0) XCTAssertTrue([wallet importOutputsUR:outputs], @"%@", [wallet lastError]);
            NSArray *before = [self stateOf:wallet];
            XCTAssertNil([wallet parseUnsignedTransactionUR:refused[where]], @"%@", where);
            XCTAssertEqualObjects(wallet.lastSignError, @"The change would not go to the main address of one of the "
                @"wallet's first 50 accounts. A wallet restored from the 25 words might not find it.", @"%@", where);
            XCTAssertEqualObjects([self stateOf:wallet], before);
            XCTAssertTrue([self signs:kINKTxWithChangeTo1_0UR with:wallet], @"The next one is signed: %@", wallet.lastSignError);
            [wallet close];
        }
    }
}

#pragma mark - The table is complete before it is used

/// The operations that look something up in the table. Each block returns whether
/// the operation succeeded; it needs a wallet that knows no outputs.
- (NSDictionary *)operations {
    return @{
        @"import": ^BOOL(INKWallet *wallet) { return [wallet importOutputsUR:kINKGoodOutputsUR]; },
        @"load": ^BOOL(INKWallet *wallet) { return [wallet parseUnsignedTransactionUR:kINKTxFrom0_150UR] != nil; },
        @"export": ^BOOL(INKWallet *wallet) { return [wallet exportKeyImagesUR:130] != nil; },
    };
}

// The wallet opens with a table of one subaddress.
- (void)testTheFirstUseCompletesTheTable {
    NSDictionary *operations = [self operations];
    for (NSString *name in operations) {
        BOOL (^operation)(INKWallet *) = operations[name];
        INKWallet *wallet = [self wallet];
        XCTAssertNotNil(wallet.primaryAddress);
        XCTAssertNotNil(wallet.mnemonic);
        XCTAssertEqualObjects([self stepsSinceLastCall], @[], @"Opening does not wait for the table");

        XCTAssertTrue(operation(wallet), @"%@", name);
        NSArray *expected = [self stepsFrom:1];
        if ([name isEqualToString:@"load"]) expected = [expected arrayByAddingObject:@"load"];
        XCTAssertEqualObjects([self stepsSinceLastCall], expected, @"%@", name);

        XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR], @"%@", name);
        XCTAssertNotNil([wallet exportKeyImagesUR:130], @"%@", name);
        XCTAssertTrue([self signs:kINKTxFrom3_7UR with:wallet], @"%@", name);
        XCTAssertEqualObjects([self stepsSinceLastCall], @[@"load"], @"%@: it is completed only once", name);
        [wallet close];
    }
}

- (void)testAQRThatIsNoTransactionDoesNotWaitForTheTable {
    INKWallet *wallet = [self wallet];
    XCTAssertNil([wallet parseUnsignedTransactionUR:kINKGoodOutputsUR]);
    XCTAssertFalse([wallet importOutputsUR:nil]);
    XCTAssertEqualObjects([self stepsSinceLastCall], @[]);
    [wallet close];
    XCTAssertFalse([wallet importOutputsUR:kINKGoodOutputsUR]);
    XCTAssertNil([wallet exportKeyImagesUR:130]);
    XCTAssertNil([wallet parseUnsignedTransactionUR:kINKTxFrom0_150UR]);
    XCTAssertEqualObjects([self stepsSinceLastCall], @[], @"Nor does anything on a closed wallet");
}

- (void)testNothingIsDoneWithATableThatCouldNotBeCompleted {
    NSDictionary *operations = [self operations];
    for (NSString *name in operations) {
        BOOL (^operation)(INKWallet *) = operations[name];
        for (NSNumber *step in @[@1, @17, @50]) {
            INKWallet *wallet = [self wallet];
            NSArray *before = [self stateOf:wallet];
            [self stepsSinceLastCall];
            sFailingStep = [step unsignedIntValue];
            for (int attempt = 1; attempt <= 2; attempt++) {
                XCTAssertFalse(operation(wallet), @"%@, step %@", name, step);
                NSString *error = [name isEqualToString:@"load"] ? wallet.lastSignError : [wallet lastError];
                XCTAssertTrue([error rangeOfString:@"addresses"].length > 0, @"%@, step %@: %@", name, step, error);
                XCTAssertEqualObjects([[self stepsSinceLastCall] lastObject], step, @"%@: monero_c was not asked", name);
            }
            XCTAssertFalse(wallet.outputsImported);
            XCTAssertEqualObjects([self stateOf:wallet], before);

            sFailingStep = 0;
            XCTAssertTrue(operation(wallet), @"%@, step %@: it goes on where it stopped", name, step);
            XCTAssertNil([wallet lastError]);
            NSMutableArray *steps = [[self stepsSinceLastCall] mutableCopy];
            [steps removeObject:@"load"];
            XCTAssertEqualObjects(steps, [self stepsFrom:[step unsignedIntValue]], @"%@", name);
            XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR], @"%@, step %@: %@", name, step, [wallet lastError]);
            XCTAssertEqualObjects([self outputsOf:wallet], [self goodOutputs]);
            [wallet close];
        }
    }
}

// Loading has completed the table by then, so this takes a wallet that has
// forgotten it. Signing must not rely on what was done before it.
- (void)testSigningChecksTheTableItself {
    INKWallet *wallet = [self wallet];
    NSDictionary *details = [wallet parseUnsignedTransactionUR:kINKTxFrom0_150UR];
    XCTAssertNotNil(details, @"%@", wallet.lastSignError);
    [self stepsSinceLastCall];
    [[wallet valueForKey:@"handle"] setValue:@49 forKey:@"accountsInTable"];
    sFailingStep = 50;
    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:details]);
    XCTAssertTrue([wallet.lastSignError rangeOfString:@"addresses"].length > 0, @"%@", wallet.lastSignError);
    XCTAssertEqualObjects([self stepsSinceLastCall], @[@50]);
    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:details], @"It was dropped");
    XCTAssertEqualObjects(wallet.lastSignError, @"There is no transaction to sign");

    sFailingStep = 0;
    XCTAssertTrue([self signs:kINKTxFrom0_150UR with:wallet], @"%@", wallet.lastSignError);
    [wallet close];
}

- (void)readAnAddressOf:(INKWallet *)wallet {
    @autoreleasepool { [wallet primaryAddress]; }
}

- (void)testTheTableIsCompletedInsideTheLock {
    INKWallet *wallet = [self wallet], *other = [self wallet];
    __block NSUInteger waiting = 0;
    sOnStep = ^(uint32_t accounts) {
        if (accounts != 1 && accounts != 50) return;
        NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(readAnAddressOf:) object:other];
        thread.stackSize = 4 * 1024 * 1024;
        [thread start];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
        NSUInteger expected = (accounts == 1) ? 1 : 2;
        while ([INKWallet threadsWaitingForMonero] < expected && [deadline timeIntervalSinceNow] > 0) {
            [NSThread sleepForTimeInterval:0.001];
        }
        waiting = [INKWallet threadsWaitingForMonero];
    };
    XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR]);
    XCTAssertEqual(waiting, 2, @"The first thread was still waiting at the last step");
    sOnStep = nil;
    [other close];
    [wallet close];
}

#pragma mark - The table is completed ahead of need

- (BOOL)waitUntil:(BOOL (^)(void))condition {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:kLongestWait];
    while (!condition() && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    }
    return condition();
}

- (void)run:(void (^)(void))body {
    @autoreleasepool { body(); }
}

/// Runs `body` on a thread of its own. The result says whether it has ended.
- (BOOL (^)(void))start:(void (^)(void))body {
    NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(run:) object:[body copy]];
    thread.stackSize = 4 * 1024 * 1024;
    [thread start];
    return ^BOOL{ return thread.finished; };
}

/// Calls `start` and holds the thread that makes `step`, with the lock around
/// monero_c taken: the one that completes the table ahead of need, or any other. The
/// result lets it go on. It returns NO if that came too late: whatever the test did
/// meanwhile then waited for the lock.
- (BOOL (^)(void))holdStep:(uint32_t)step ofTheFill:(BOOL)ofTheFill after:(void (^)(void))start {
    dispatch_semaphore_t there = dispatch_semaphore_create(0), goOn = dispatch_semaphore_create(0);
    __block BOOL held = NO, wentOnByItself = NO;
    sOnStep = ^(uint32_t accounts) {
        if (held || accounts != step || INKIsFill([NSThread currentThread]) != ofTheFill) return;
        held = YES;
        dispatch_semaphore_signal(there);
        wentOnByItself = !INKWaitAtMost(20, goOn);
    };
    start();
    XCTAssertTrue(INKWaitAtMost(kLongestWait, there), @"Step %u never came", step);
    return ^BOOL{
        dispatch_semaphore_signal(goOn);
        return !wentOnByItself;
    };
}

/// Has `wallet` complete its table in the background and holds that at `step`.
- (BOOL (^)(void))holdTheFillOf:(INKWallet *)wallet at:(uint32_t)step {
    return [self holdStep:step ofTheFill:YES after:^{ [wallet completeSubaddressTableInBackground]; }];
}

/// Waits long enough for a thread that should do nothing more to do something.
- (void)giveTheFillTime {
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
}

- (void)testTheTableIsCompletedAheadOfNeed {
    __block NSUInteger stack = 0;
    __block double priority = 1.0;
    sOnStep = ^(uint32_t accounts) {
        if (accounts != 1) return;
        stack = [NSThread currentThread].stackSize;
        priority = [NSThread threadPriority];
    };
    INKWallet *wallet = [self wallet];
    [wallet completeSubaddressTableInBackground];
    [wallet completeSubaddressTableInBackground];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self stepCount] >= 50; }]);
    [self giveTheFillTime];
    XCTAssertEqual([self stepsOfTheFill], 50);
    XCTAssertEqual([NSSet setWithArray:sThreads].count, 1, @"One thread, however often it is asked for");
    XCTAssertTrue([[sThreads firstObject] isFinished]);
    XCTAssertFalse([[sThreads firstObject] isMainThread]);
    XCTAssertEqual(stack, 4 * 1024 * 1024);
    XCTAssertLessThan(priority, 0.3);
    XCTAssertEqualObjects([self stepsSinceLastCall], [self stepsFrom:1]);

    XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR], @"%@", [wallet lastError]);
    XCTAssertEqualObjects([self outputsOf:wallet], [self goodOutputs]);
    XCTAssertEqualObjects([self stepsSinceLastCall], @[], @"Nothing is left to do");
    [wallet close];
}

- (void)testTheTableIsTheSameHoweverMuchOfItWasMadeAheadOfNeed {
    NSArray *accepted = @[kINKGoodOutputsUR, kINKOutput0_200UR, kINKOutput3_7UR, kINKOutput3_200UR, kINKOutput50_0UR];
    NSArray *refused = @[kINKOutput0_201UR, kINKOutput3_201UR, kINKOutput51_0UR];
    for (NSNumber *ahead in @[@0, @25, @50]) {
        for (NSString *ur in [accepted arrayByAddingObjectsFromArray:refused]) {
            NSString *which = [NSString stringWithFormat:@"%@ accounts, code %lu", ahead,
                (unsigned long)[[accepted arrayByAddingObjectsFromArray:refused] indexOfObject:ur]];
            INKWallet *wallet = [self wallet];
            BOOL (^letGo)(void) = nil;
            if ([ahead isEqual:@25]) letGo = [self holdTheFillOf:wallet at:25];
            if ([ahead isEqual:@50]) {
                [wallet completeSubaddressTableInBackground];
                XCTAssertTrue([self waitUntil:^BOOL{ return [self stepCount] == 50; }], @"%@", which);
            }
            __block BOOL imported = NO;
            BOOL (^ended)(void) = [self start:^{ imported = [wallet importOutputsUR:ur]; }];
            if (letGo) {
                XCTAssertTrue([self waitUntil:^BOOL{ return [INKWallet threadsWaitingForMonero] == 1; }], @"%@", which);
                XCTAssertTrue(letGo());
            }
            XCTAssertTrue([self waitUntil:ended], @"%@", which);
            XCTAssertEqual(imported, [accepted containsObject:ur], @"%@: %@", which, [wallet lastError]);
            if (ur == kINKGoodOutputsUR) XCTAssertEqualObjects([self outputsOf:wallet], [self goodOutputs], @"%@", which);
            XCTAssertEqual([self stepsOfTheFill], [ahead unsignedIntegerValue], @"%@", which);
            XCTAssertEqualObjects([self stepsSinceLastCall], [self stepsFrom:1], @"%@", which);
            [wallet close];
        }
    }
}

// Whoever waits gets the lock after the step under way, and does the rest itself.
- (void)testAnOperationDuringTheFillGetsInAfterOneStepAndFinishesTheTable {
    NSDictionary *operations = [self operations];
    for (NSString *name in operations) {
        BOOL (^operation)(INKWallet *) = operations[name];
        INKWallet *wallet = [self wallet];
        BOOL (^letGo)(void) = [self holdTheFillOf:wallet at:10];
        __block BOOL worked = NO;
        BOOL (^ended)(void) = [self start:^{ worked = operation(wallet); }];
        XCTAssertTrue([self waitUntil:^BOOL{ return [INKWallet threadsWaitingForMonero] == 1; }], @"%@", name);
        XCTAssertTrue(letGo(), @"%@", name);
        XCTAssertTrue([self waitUntil:ended], @"%@", name);
        XCTAssertTrue(worked, @"%@: %@ %@", name, [wallet lastError], wallet.lastSignError);
        [self giveTheFillTime];
        XCTAssertEqual([self stepsOfTheFill], 10, @"%@", name);
        NSMutableArray *steps = [[self stepsSinceLastCall] mutableCopy];
        if ([name isEqualToString:@"load"]) {
            XCTAssertEqualObjects(steps.lastObject, @"load");
            [steps removeLastObject];
        }
        XCTAssertEqualObjects(steps, [self stepsFrom:1], @"%@", name);

        XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR], @"%@: %@", name, [wallet lastError]);
        XCTAssertEqualObjects([self outputsOf:wallet], [self goodOutputs], @"%@", name);
        XCTAssertTrue([self signs:kINKTxFrom3_7UR with:wallet], @"%@: %@", name, wallet.lastSignError);
        XCTAssertEqualObjects([self stepsSinceLastCall], @[@"load"], @"%@", name);
        [wallet close];
    }
}

// Loading has completed the table, so as above this takes one that has forgotten it.
- (void)testSigningDuringTheFillFinishesTheTableToo {
    INKWallet *wallet = [self wallet];
    NSDictionary *details = [wallet parseUnsignedTransactionUR:kINKTxFrom0_150UR];
    [self stepsSinceLastCall];
    [[wallet valueForKey:@"handle"] setValue:@20 forKey:@"accountsInTable"];
    BOOL (^letGo)(void) = [self holdTheFillOf:wallet at:30];
    __block NSString *signedUR = nil;
    BOOL (^ended)(void) = [self start:^{ signedUR = [wallet signLoadedUnsignedTransactionShownAs:details]; }];
    XCTAssertTrue([self waitUntil:^BOOL{ return [INKWallet threadsWaitingForMonero] == 1; }]);
    XCTAssertTrue(letGo());
    XCTAssertTrue([self waitUntil:ended]);
    XCTAssertTrue([signedUR rangeOfString:@"ur:xmr-txsigned/"].length > 0, @"%@", wallet.lastSignError);
    XCTAssertEqual([self stepsOfTheFill], 10);
    XCTAssertEqualObjects([self stepsSinceLastCall], [self stepsFrom:21]);
    [wallet close];
}

// The app goes to the background while an operation makes the table itself. That can
// take ten seconds on the phone, and until it ends the wallet's keys are in memory.
- (void)testAnOperationGivesUpOnTheTableWhenItsWalletIsToClose {
    [self recordCloses];
    NSMutableDictionary *operations = [[self operations] mutableCopy];
    __block NSDictionary *details = nil;
    operations[@"sign"] = ^BOOL(INKWallet *wallet) {
        return [wallet signLoadedUnsignedTransactionShownAs:details] != nil;
    };
    for (NSString *name in operations) {
        BOOL (^operation)(INKWallet *) = operations[name];
        for (NSNumber *step in @[@10, @50]) {
            INKWallet *wallet = [self wallet];
            id<INKOpenHandle> handle = [wallet valueForKey:@"handle"];
            if ([name isEqualToString:@"sign"]) {
                // Loading has completed the table, so as above this forgets it.
                details = [wallet parseUnsignedTransactionUR:kINKTxFrom0_150UR];
                XCTAssertNotNil(details, @"%@", wallet.lastSignError);
                [(NSObject *)handle setValue:@0 forKey:@"accountsInTable"];
                [self stepsSinceLastCall];
            }
            __block BOOL worked = NO;
            __block BOOL (^ended)(void) = nil;
            BOOL (^letGo)(void) = [self holdStep:[step unsignedIntValue] ofTheFill:NO after:^{
                ended = [self start:^{ worked = operation(wallet); }];
            }];
            [wallet requestClose];
            XCTAssertTrue(handle.walletPtr != NULL, @"%@, step %@: not closed under the step", name, step);
            XCTAssertTrue(letGo(), @"%@, step %@: the main thread does not wait", name, step);
            XCTAssertTrue([self waitUntil:ended], @"%@, step %@", name, step);

            XCTAssertFalse(worked, @"%@, step %@", name, step);
            XCTAssertTrue(handle.walletPtr == NULL, @"%@, step %@", name, step);
            NSArray *steps = [[self stepsFrom:1 to:[step unsignedIntValue]] arrayByAddingObject:@"close"];
            XCTAssertEqualObjects([self stepsSinceLastCall], steps, @"%@, step %@: nothing else is done", name, step);
            // The same as for any other call on a closed wallet: the table is not to blame.
            XCTAssertNil(wallet.lastSignError, @"%@, step %@", name, step);
            XCTAssertEqualObjects([wallet lastError], @"wallet is nil", @"%@, step %@", name, step);
            XCTAssertFalse(wallet.outputsImported, @"%@, step %@", name, step);
        }
    }
}

- (void)testTheFillLetsCallsOnOtherWalletsInAfterEachStep {
    INKWallet *wallet = [self wallet], *other = [self wallet];
    __block BOOL (^ended)(void) = nil;
    __block NSUInteger letIn = 0;
    sOnStep = ^(uint32_t accounts) {
        // This has the lock. The call started at the last step has ended, or never
        // got in.
        if (ended) {
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1.0];
            while (!ended() && [deadline timeIntervalSinceNow] > 0) [NSThread sleepForTimeInterval:0.001];
            if (ended()) letIn++;
        }
        if (accounts > 10) {
            ended = nil;
            return;
        }
        ended = [self start:^{ [other primaryAddress]; }];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
        while ([INKWallet threadsWaitingForMonero] == 0 && [deadline timeIntervalSinceNow] > 0) {
            [NSThread sleepForTimeInterval:0.001];
        }
    };
    [wallet completeSubaddressTableInBackground];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self stepCount] == 50; }]);
    XCTAssertEqual(letIn, 10);
    [other close];
    [wallet close];
}

/// The ways in which a wallet goes. Each block is given the only reference to it.
- (NSDictionary *)waysToEnd {
    return @{
        @"requestClose": ^(INKWallet *__strong *wallet) { [*wallet requestClose]; },
        @"release": ^(INKWallet *__strong *wallet) { *wallet = nil; },
        @"background": ^(INKWallet *__strong *wallet) {
            INKMainViewController *main = [[INKMainViewController alloc] init];
            main.wallet = *wallet;
            INKAppDelegate *delegate = [[INKAppDelegate alloc] init];
            delegate.navigationController = [[UINavigationController alloc] initWithRootViewController:main];
            [delegate applicationDidEnterBackground:[UIApplication sharedApplication]];
        },
        @"close": ^(INKWallet *__strong *wallet) {
            INKWallet *closing = *wallet;
            BOOL (^ended)(void) = [self start:^{ [closing close]; }];
            XCTAssertTrue([self waitUntil:^BOOL{ return ended() || [INKWallet threadsWaitingForMonero] == 1; }]);
        },
    };
}

- (void)testTheFillStopsWhenItsWalletGoes {
    [self recordCloses];
    NSDictionary *ways = [self waysToEnd];
    for (NSString *name in ways) {
        void (^end)(INKWallet *__strong *) = ways[name];
        for (NSString *when in @[@"before", @"during", @"after"]) {
            __weak INKWallet *weakWallet = nil;
            id<INKOpenHandle> handle = nil;
            BOOL (^letGo)(void) = nil;
            @autoreleasepool {
                INKWallet *wallet = [self wallet];
                weakWallet = wallet;
                handle = [wallet valueForKey:@"handle"];
                if ([when isEqualToString:@"during"]) letGo = [self holdTheFillOf:wallet at:10];
                if ([when isEqualToString:@"after"]) {
                    [wallet completeSubaddressTableInBackground];
                    XCTAssertTrue([self waitUntil:^BOOL{ return [self stepCount] == 50; }]);
                }
                end(&wallet);
                if (letGo) {
                    XCTAssertEqual([self stepCount], 10, @"%@: not closed under the step", name);
                }
                // The main screen can still appear.
                if ([when isEqualToString:@"before"]) [wallet completeSubaddressTableInBackground];
            }
            XCTAssertTrue(!letGo || letGo(), @"%@: the main thread does not wait", name);
            XCTAssertTrue([self waitUntil:^BOOL{
                // The step is recorded before the wallet is closed.
                return [[self lastStep] isEqual:@"close"] && weakWallet == nil && handle.walletPtr == NULL;
            }], @"%@ %@", name, when);
            [self giveTheFillTime];
            XCTAssertNil(weakWallet, @"%@ %@: the fill does not keep it", name, when);
            NSUInteger expected = [@{@"before": @0, @"during": @10, @"after": @50}[when] unsignedIntegerValue];
            NSArray *steps = [[self stepsFrom:1 to:(uint32_t)expected] arrayByAddingObject:@"close"];
            XCTAssertEqualObjects([self stepsSinceLastCall], steps, @"%@ %@", name, when);
        }
    }
}

- (id)lastStep {
    @synchronized([INKWallet class]) { return sSteps.lastObject; }
}

// Coming back to the app soon after an unlock.
- (void)testAWalletOpensWhileTheOldOnesFillRuns {
    [self recordCloses];
    for (NSNumber *closed in @[@YES, @NO]) {
        INKWallet *old = [self wallet];
        BOOL (^letGo)(void) = [self holdTheFillOf:old at:10];
        __block INKWallet *wallet = nil;
        BOOL (^ended)(void) = [self start:^{ wallet = [self wallet]; }];
        XCTAssertTrue([self waitUntil:^BOOL{ return [INKWallet threadsWaitingForMonero] == 1; }]);
        if ([closed boolValue]) [old requestClose];
        XCTAssertTrue(letGo());
        XCTAssertTrue([self waitUntil:ended]);
        [wallet completeSubaddressTableInBackground];
        NSArray *expected = [[self stepsFrom:1] arrayByAddingObjectsFromArray:[self stepsFrom:1]];
        if ([closed boolValue]) {
            expected = [[[self stepsFrom:1 to:10] arrayByAddingObject:@"close"] arrayByAddingObjectsFromArray:[self stepsFrom:1]];
        }
        XCTAssertTrue([self waitUntil:^BOOL{ return [self stepCount] == expected.count; }]);
        [self giveTheFillTime];
        XCTAssertEqual([NSSet setWithArray:sThreads].count, 2);
        NSCountedSet *steps = [NSCountedSet setWithArray:[self stepsSinceLastCall]];
        XCTAssertEqualObjects(steps, [NSCountedSet setWithArray:expected], @"closed: %@", closed);

        XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR], @"%@", [wallet lastError]);
        XCTAssertEqualObjects([self outputsOf:wallet], [self goodOutputs]);
        XCTAssertEqualObjects([self stepsSinceLastCall], @[]);
        [old close];
        [wallet close];
        [self stepsSinceLastCall];
    }
}

- (void)testAStepThatFailsEndsTheFillAndTheNextOperationGoesOnThere {
    INKWallet *wallet = [self wallet];
    sFailingStep = 17;
    [wallet completeSubaddressTableInBackground];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self stepCount] == 17; }]);
    [self giveTheFillTime];
    XCTAssertEqual([self stepsOfTheFill], 17);
    XCTAssertEqualObjects([self stepsSinceLastCall], [self stepsFrom:1 to:17]);

    XCTAssertFalse([wallet importOutputsUR:kINKGoodOutputsUR]);
    XCTAssertTrue([[wallet lastError] rangeOfString:@"addresses"].length > 0, @"%@", [wallet lastError]);
    XCTAssertFalse(wallet.outputsImported);
    XCTAssertEqualObjects([self stepsSinceLastCall], @[@17]);
    sFailingStep = 0;
    XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR], @"%@", [wallet lastError]);
    XCTAssertEqualObjects([self stepsSinceLastCall], [self stepsFrom:17]);
    XCTAssertEqualObjects([self outputsOf:wallet], [self goodOutputs]);
    [wallet close];
}

// monero_c forgets its last error at every step.
- (void)testTheFillLeavesAnErrorForWhoeverAsks {
    INKWallet *wallet = [self wallet];
    BOOL (^letGo)(void) = [self holdTheFillOf:wallet at:10];
    __block BOOL imported = YES;
    BOOL (^ended)(void) = [self start:^{ imported = [wallet importKeyImagesUR:@"ur:xmr-keyimage/none"]; }];
    XCTAssertTrue([self waitUntil:^BOOL{ return [INKWallet threadsWaitingForMonero] == 1; }]);
    XCTAssertTrue(letGo());
    XCTAssertTrue([self waitUntil:ended]);
    [self giveTheFillTime];
    XCTAssertFalse(imported);
    XCTAssertTrue([wallet lastError].length > 0);
    XCTAssertEqualObjects([self stepsSinceLastCall], [self stepsFrom:1 to:10]);
    XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR], @"%@", [wallet lastError]);
    XCTAssertEqualObjects([self stepsSinceLastCall], [self stepsFrom:11]);
    [wallet close];
}

/// `vc` in a navigation controller on screen, at the iPhone 4's size.
- (UINavigationController *)show:(UIViewController *)vc {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];
    [UIView setAnimationsEnabled:NO];
    window.rootViewController = nav;
    [window makeKeyAndVisible];
    [self addTeardownBlock:^{
        window.hidden = YES;
        window.rootViewController = nil;
        [UIView setAnimationsEnabled:YES];
    }];
    return nav;
}

- (void)testTheMainScreenHasTheTableCompletedOnceItIsShown {
    INKWallet *wallet = [self wallet];
    INKMainViewController *main = [[INKMainViewController alloc] init];
    main.wallet = wallet;
    XCTAssertNotNil(main.view);
    [self giveTheFillTime];
    XCTAssertEqualObjects([self stepsSinceLastCall], @[], @"Not before it is on the screen");

    // Another wallet's call can still be under way then.
    INKHeldWallet *held = [[INKHeldWallet alloc] initNewWalletWithPassword:@""];
    XCTAssertTrue([held holdACall]);
    UINavigationController *nav = [self show:main];
    XCTAssertTrue([self waitUntil:^BOOL{ return main.view.window && !nav.transitionCoordinator; }]);
    [self giveTheFillTime];
    XCTAssertEqual([self stepCount], 0);
    XCTAssertEqual([INKWallet threadsWaitingForMonero], 0, @"The fill does not queue with those who need the lock");
    XCTAssertTrue([held letGo], @"The main thread does not wait");
    XCTAssertTrue([self waitUntil:^BOOL{ return [self stepCount] == 50; }]);
    XCTAssertEqual([self stepsOfTheFill], 50);

    // Coming back to the main screen starts nothing more.
    [self stepsSinceLastCall];
    [nav pushViewController:[[UIViewController alloc] init] animated:NO];
    XCTAssertTrue([self waitUntil:^BOOL{ return nav.topViewController.viewIfLoaded.window && !nav.transitionCoordinator; }]);
    [nav popViewControllerAnimated:NO];
    XCTAssertTrue([self waitUntil:^BOOL{ return main.view.window && !nav.transitionCoordinator; }]);
    [self giveTheFillTime];
    XCTAssertEqualObjects([self stepsSinceLastCall], @[]);
    [wallet close];
    [held close];
}

- (UIActivityIndicatorView *)spinnerIn:(UIView *)view {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:[UIActivityIndicatorView class]]) return (UIActivityIndicatorView *)subview;
    }
    return nil;
}

// Reading a transaction right after an unlock waits for the table. That can take
// ten seconds on the phone, too long for a screen on which nothing moves.
- (void)testTheReviewScreenShowsThatItIsWorkingWhileItWaits {
    for (NSString *ur in @[kINKTxFrom0_150UR, @"ur:xmr-txunsigned/unreadable"]) {
        INKWallet *wallet = [self wallet];
        BOOL (^letGo)(void) = [self holdTheFillOf:wallet at:10];
        INKReviewTransactionViewController *review = [[INKReviewTransactionViewController alloc] init];
        review.wallet = wallet;
        review.urPayload = ur;
        [self show:review];
        XCTAssertTrue([self waitUntil:^BOOL{ return [INKWallet threadsWaitingForMonero] == 1; }]);
        [self giveTheFillTime];
        UILabel *message = [review valueForKey:@"messageLabel"];
        UIActivityIndicatorView *spinner = [self spinnerIn:review.view];
        XCTAssertEqualObjects(message.text, @"Reading the transaction…");
        XCTAssertTrue(spinner.isAnimating && !spinner.hidden);
        CGFloat textHeight = [message sizeThatFits:message.bounds.size].height;
        XCTAssertLessThanOrEqual(CGRectGetMaxY(spinner.frame), message.center.y - textHeight / 2.0, @"Above the text");

        XCTAssertTrue(letGo(), @"The main thread does not wait");
        XCTAssertTrue([self waitUntil:^BOOL{ return !spinner.isAnimating; }]);
        XCTAssertNotEqualObjects(message.hidden ? nil : message.text, @"Reading the transaction…");
        XCTAssertEqual([[review valueForKey:@"signBtn"] isEnabled], ur == kINKTxFrom0_150UR);
        [wallet close];
    }
}

#pragma mark - A refused import

- (void)testARefusedImportIsRefusedAgainAndLeavesTheWalletAsItWas {
    NSDictionary *bad = [self badOutputs];
    for (NSString *where in bad) {
        INKWallet *wallet = [self wallet];
        NSArray *before = [self stateOf:wallet];
        XCTAssertEqual(before.count, 1, @"One account and no outputs");
        for (int attempt = 1; attempt <= 3; attempt++) {
            XCTAssertFalse([wallet importOutputsUR:bad[where]], @"Bad output %@, attempt %d", where, attempt);
            XCTAssertEqualObjects([wallet lastError], kUnknownOutput, @"Bad output %@, attempt %d", where, attempt);
            XCTAssertFalse(wallet.outputsImported);
            XCTAssertEqualObjects([self stateOf:wallet], before, @"Bad output %@, attempt %d", where, attempt);
        }
        // The good outputs read before the bad one have not moved the end of the table.
        XCTAssertFalse([wallet importOutputsUR:kINKOutput51_0UR], @"Bad output %@", where);

        XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR], @"Bad output %@: %@", where, [wallet lastError]);
        XCTAssertEqualObjects([self outputsOf:wallet], [self goodOutputs], @"Bad output %@", where);
        XCTAssertTrue([self signs:kINKTxFrom3_7UR with:wallet], @"Bad output %@: %@", where, wallet.lastSignError);
        [wallet close];
    }
}

- (void)testARefusedImportLeavesEarlierOutputsAsTheyWere {
    NSDictionary *bad = @{
        @"first": kINKLaterBadFirstUR,
        @"in the middle": kINKLaterBadMiddleUR,
        @"last, one spent": kINKLaterBadLastUR,
        @"added": kINKLaterBadAddedUR,
        @"added, key image known": kINKLaterBadAddedKnownUR,
        @"added, older format": kINKLaterBadAddedOldFormatUR,
        @"alone": kINKLaterBadAloneUR,
    };
    for (NSString *where in bad) {
        INKWallet *wallet = [self wallet];
        XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR]);
        NSArray *before = [self stateOf:wallet];
        for (int attempt = 1; attempt <= 3; attempt++) {
            XCTAssertFalse([wallet importOutputsUR:bad[where]], @"Bad output %@, attempt %d", where, attempt);
            XCTAssertEqualObjects([wallet lastError], kUnknownOutput, @"Bad output %@, attempt %d", where, attempt);
            XCTAssertEqualObjects([self stateOf:wallet], before, @"Bad output %@, attempt %d", where, attempt);
        }
        XCTAssertTrue([self signs:kINKTxFrom3_7UR with:wallet], @"Bad output %@: %@", where, wallet.lastSignError);
        XCTAssertTrue([wallet importOutputsUR:kINKLaterGoodAddedUR], @"Bad output %@: %@", where, [wallet lastError]);
        XCTAssertEqualObjects([[self outputsOf:wallet] subarrayWithRange:NSMakeRange(0, 3)], [self goodOutputs]);
        XCTAssertEqual([self outputsOf:wallet].count, 4);
        [wallet close];
    }
}

#pragma mark - How much one import may ask for

- (NSUInteger)subaddressesIn:(INKWallet *)wallet {
    NSUInteger count = 0;
    size_t accounts = MONERO_Wallet_numSubaddressAccounts(wallet.walletPtr);
    for (uint32_t i = 0; i < accounts; i++) count += MONERO_Wallet_numSubaddresses(wallet.walletPtr, i);
    return count;
}

// An import cannot be interrupted, and each new subaddress takes the phone about a
// thousandth of a second.
- (void)testAnImportAddsNoMoreThan40000Subaddresses {
    NSString *tooMany = @"The outputs need more new subaddresses than Inkan can prepare at once.";
    NSDictionary *codes = @{ kINK40000SubaddressesUR: kINK40001SubaddressesUR,
                             kINK40000SubaddressesOldFormatUR: kINK40001SubaddressesOldFormatUR };
    for (NSString *enough in codes) {
        INKWallet *wallet = [self wallet];
        NSArray *before = [self stateOf:wallet];
        for (int attempt = 1; attempt <= 2; attempt++) {
            XCTAssertFalse([wallet importOutputsUR:codes[enough]], @"Attempt %d", attempt);
            XCTAssertEqualObjects([wallet lastError], tooMany);
            XCTAssertFalse(wallet.outputsImported);
            XCTAssertEqualObjects([self stateOf:wallet], before);
        }
        XCTAssertTrue([wallet importOutputsUR:enough], @"%@", [wallet lastError]);
        XCTAssertEqual([self subaddressesIn:wallet], 201, @"One for each account that is used or before one that is");
        XCTAssertEqual([self outputsOf:wallet].count, 5);
        // The limit is for each import, and the other code now asks for one more only.
        XCTAssertTrue([wallet importOutputsUR:codes[enough]], @"%@", [wallet lastError]);
        XCTAssertEqual([self subaddressesIn:wallet], 202);
        [wallet close];
    }
}

- (void)testATransactionCannotAskForMoreEither {
    INKWallet *wallet = [self wallet];
    NSArray *before = [self stateOf:wallet];
    NSDictionary *details = [wallet parseUnsignedTransactionUR:kINKTxWith40001SubaddressesUR];
    XCTAssertNotNil(details, @"%@", wallet.lastSignError);
    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:details]);
    XCTAssertEqualObjects(wallet.lastSignError, @"The outputs need more new subaddresses than Inkan can prepare at once.");
    XCTAssertEqualObjects([self stateOf:wallet], before);
    XCTAssertTrue([self signs:kINKTxFrom0_150UR with:wallet], @"%@", wallet.lastSignError);
    [wallet close];
}

- (void)testAWalletThatUsesEveryAccountAndSubaddressIsImported {
    INKWallet *wallet = [self wallet];
    XCTAssertTrue([wallet importOutputsUR:kINKEveryAccountUsedUR], @"%@", [wallet lastError]);
    NSArray *outputs = [self outputsOf:wallet];
    XCTAssertEqual(outputs.count, 50);
    XCTAssertTrue([outputs.lastObject hasPrefix:@"(49,199) "] && [outputs.lastObject hasSuffix:@" known unspent"], @"%@", outputs.lastObject);
    XCTAssertEqual([self subaddressesIn:wallet], 50 * 200);
    XCTAssertEqual(MONERO_Wallet_numSubaddresses(wallet.walletPtr, 3), 200);
    [wallet close];
}

// monero_c keeps an empty output for each one before the wallet's own in the same
// transaction: 48 bytes each on the phone.
- (void)testAnImportStandsForNoMoreThanAMillionOtherOutputs {
    INKWallet *wallet = [self wallet];
    NSArray *before = [self stateOf:wallet];
    XCTAssertFalse([wallet importOutputsUR:kINK1000001PlaceholdersUR]);
    XCTAssertEqualObjects([wallet lastError], @"The outputs would need too much of the phone's memory.");
    XCTAssertEqualObjects([self stateOf:wallet], before);
    XCTAssertTrue([wallet importOutputsUR:kINK1000000PlaceholdersUR], @"%@", [wallet lastError]);
    XCTAssertEqual([self outputsOf:wallet].count, 16);
    [wallet close];
}

// The limit was chosen for what one empty output takes. A vector that has grown keeps
// room for as many again.
- (void)testAnImportKeepsNoMoreThanTheOutputsItStandsFor {
    size_t (^inUse)(void) = ^size_t{
        malloc_statistics_t statistics;
        malloc_zone_statistics(NULL, &statistics);
        return statistics.size_in_use;
    };
    INKWallet *wallet = [self wallet];
    XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR], @"%@", [wallet lastError]);
    size_t before = inUse();
    for (int import = 1; import <= 2; import++) {
        XCTAssertTrue([wallet importOutputsUR:kINK1000000PlaceholdersUR], @"%@", [wallet lastError]);
        long growth = (long)inUse() - (long)before;
        // 64 bytes each here, 48 on the phone. The rest of the app may have freed a
        // little meanwhile.
        XCTAssertGreaterThan(growth, 1000000L * 63);
        XCTAssertLessThan(growth, 1000000L * 70, @"Import %d", import);
    }
    [wallet close];
}

#pragma mark - Contents that cannot be read

- (void)testOutputsInAnUnknownFormatAreNotCalledImported {
    INKWallet *wallet = [self wallet];
    for (NSString *outputs in @[@"", kINKGoodOutputsUR]) {
        if (outputs.length > 0) XCTAssertTrue([wallet importOutputsUR:outputs]);
        NSArray *before = [self stateOf:wallet];
        XCTAssertFalse([wallet importOutputsUR:kINKUnknownFormatUR]);
        XCTAssertEqualObjects([wallet lastError], @"The outputs are in a format that Inkan does not know. "
            @"Cake Wallet may be newer than this version of Inkan.");
        XCTAssertEqual(wallet.outputsImported, outputs.length > 0);
        XCTAssertEqualObjects([self stateOf:wallet], before);
    }
    [wallet close];
}

- (void)testAWalletThatHasReceivedNothingIsImported {
    INKWallet *wallet = [self wallet];
    XCTAssertTrue([wallet importOutputsUR:kINKNoOutputsUR], @"%@", [wallet lastError]);
    XCTAssertTrue(wallet.outputsImported);
    XCTAssertEqualObjects([self outputsOf:wallet], @[]);
    [wallet close];
}

// Any choice but Outputs (all) leaves out what the hot wallet has key images for. When it
// has them all, the list is empty, and a wallet that was just unlocked learns nothing.
- (void)testAnEmptyListThatLeavesOutputsOutIsNotCalledImported {
    INKWallet *wallet = [self wallet];
    NSArray *before = [self stateOf:wallet];
    XCTAssertFalse([wallet importOutputsUR:kINKNothingNewUR]);
    XCTAssertEqualObjects([INKImportOutputsViewController messageForImportError:[wallet lastError]],
        @"In Cake Wallet, choose Outputs (all), then scan again.", @"%@", [wallet lastError]);
    XCTAssertFalse(wallet.outputsImported);
    XCTAssertEqualObjects([self stateOf:wallet], before);

    // With all three outputs the wallet lacks nothing, and there is nothing to refuse.
    XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR], @"%@", [wallet lastError]);
    XCTAssertTrue([wallet importOutputsUR:kINKNothingNewUR], @"%@", [wallet lastError]);
    XCTAssertEqualObjects([self outputsOf:wallet], [self goodOutputs]);
    [wallet close];
}

#pragma mark - Outputs in a transaction's code

// A transaction's QR code can bring outputs too. Signing imports them.
- (void)testATransactionWithABadOutputIsNeverSigned {
    for (NSString *ur in @[kINKTxWithBadOutputsUR, kINKTxWithKnownBadOutputsUR]) {
        INKWallet *wallet = [self wallet];
        NSArray *before = [self stateOf:wallet];
        for (int attempt = 1; attempt <= 3; attempt++) {
            NSDictionary *details = [wallet parseUnsignedTransactionUR:ur];
            XCTAssertNotNil(details, @"%@", wallet.lastSignError);
            XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:details], @"Attempt %d", attempt);
            XCTAssertEqualObjects(wallet.lastSignError, kUnknownOutput, @"Attempt %d", attempt);
            XCTAssertEqualObjects([self stateOf:wallet], before, @"Attempt %d", attempt);
        }
        XCTAssertTrue([wallet importOutputsUR:kINKGoodOutputsUR], @"%@", [wallet lastError]);
        XCTAssertTrue([self signs:kINKTxFrom3_7UR with:wallet], @"%@", wallet.lastSignError);
        [wallet close];
    }
}

@end
