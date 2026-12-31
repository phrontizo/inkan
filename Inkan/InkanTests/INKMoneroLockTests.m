// INKMoneroLockTests.m — only one thread at a time is ever inside monero_c,
// whichever wallets are involved. Monero has state shared by all wallets that
// is not safe to use from two threads in the armv7 build.
#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "INKHeldWallet.h"
#import "INKAppDelegate.h"
#import "INKMainViewController.h"

/// One call made on a thread of its own, with the 4MB stack monero_c needs.
@interface INKThreadedCall : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) id (^body)(void);
@property (atomic, strong) id result;
@property (atomic, assign) BOOL finished;
@end

@implementation INKThreadedCall
- (void)start {
    NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(run) object:nil];
    thread.stackSize = 4 * 1024 * 1024;
    [thread start];
}
- (void)run {
    @autoreleasepool {
        self.result = self.body();
        self.body = nil;
    }
    self.finished = YES;
}
@end

/// Run once, on the thread that is about to unlock the lock around monero_c for
/// the last time: everything waiting has been closed, and the lock is still held.
static void (^sBeforeUnlock)(void);
static IMP sUnlock;

static void INKUnlockStandIn(NSRecursiveLock *self, SEL _cmd) {
    void (^before)(void) = sBeforeUnlock;
    if (before && [self.name isEqualToString:@"INKWallet.monero"]) {
        sBeforeUnlock = nil;
        before();
    }
    ((void (*)(id, SEL))sUnlock)(self, _cmd);
}

/// Stands in for the UIApplication that an app delegate tells what it needs time for
/// after the app has gone to the background.
@interface INKStandInApplication : NSObject
@property (nonatomic, strong) id<INKOpenHandle> handle;
/// For each task begun, whether the wallet was open then, and the same for each ended.
@property (nonatomic, strong) NSMutableArray *begun, *ended;
@property (nonatomic, copy) void (^expired)(void);
/// The last task ended, or 0 if that was not done on the main thread.
@property (nonatomic, assign) UIBackgroundTaskIdentifier endedTask;
@end

static const UIBackgroundTaskIdentifier kTask = 7;

@implementation INKStandInApplication
- (instancetype)init {
    self = [super init];
    if (self) {
        _begun = [NSMutableArray array];
        _ended = [NSMutableArray array];
    }
    return self;
}
- (UIBackgroundTaskIdentifier)beginBackgroundTaskWithExpirationHandler:(void (^)(void))handler {
    [self.begun addObject:@(self.handle.walletPtr != NULL)];
    self.expired = handler;
    return kTask;
}
- (void)endBackgroundTask:(UIBackgroundTaskIdentifier)task {
    self.endedTask = [NSThread isMainThread] ? task : 0;
    [self.ended addObject:@(self.handle.walletPtr != NULL)];
}
@end

@interface INKMoneroLockTests : XCTestCase
@end

@implementation INKMoneroLockTests

- (BOOL)waitUntil:(BOOL (^)(void))condition {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
    while (!condition() && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return condition();
}

- (INKThreadedCall *)call:(NSString *)name body:(id (^)(void))body {
    INKThreadedCall *call = [[INKThreadedCall alloc] init];
    call.name = name;
    call.body = body;
    return call;
}

- (id<INKOpenHandle>)handleOf:(INKWallet *)wallet {
    id<INKOpenHandle> handle = [wallet valueForKey:@"handle"];
    XCTAssertTrue(handle.walletPtr != NULL, @"Precondition: the wallet is open");
    return handle;
}

- (INKHeldWallet *)heldWallet {
    INKHeldWallet *held = [[INKHeldWallet alloc] initNewWalletWithPassword:@""];
    XCTAssertNotNil(held);
    return held;
}

- (void)testEveryCallOnAnyWalletWaitsForTheOneUnderWay {
    INKHeldWallet *held = [self heldWallet];
    INKWallet *other = [[INKWallet alloc] initNewWalletWithPassword:@""];
    INKWallet *toClose = [[INKWallet alloc] initNewWalletWithPassword:@""];
    NSString *address = other.primaryAddress;
    NSString *seed = other.mnemonic;
    NSString *viewKey = other.secretViewKey;
    NSString *spendKey = other.secretSpendKey;
    XCTAssertTrue(address && seed && viewKey && spendKey && toClose, @"Precondition");

    id (^addressOfOpened)(INKWallet *) = ^id(INKWallet *wallet) {
        NSString *opened = wallet.primaryAddress;
        [wallet close];
        return opened;
    };
    NSString *notAUR = @"not a UR";
    NSArray *calls = @[
        [self call:@"new wallet" body:^id{
            return addressOfOpened([[INKWallet alloc] initNewWalletWithPassword:@""]); }],
        [self call:@"from mnemonic" body:^id{
            return addressOfOpened([[INKWallet alloc] initFromMnemonic:seed password:@""]); }],
        [self call:@"from keys" body:^id{
            return addressOfOpened([[INKWallet alloc] initFromKeys:address viewKey:viewKey spendKey:spendKey]); }],
        [self call:@"address" body:^id{ return other.primaryAddress; }],
        [self call:@"secret spend key" body:^id{ return other.secretSpendKey; }],
        [self call:@"secret view key" body:^id{ return other.secretViewKey; }],
        [self call:@"public spend key" body:^id{ return other.publicSpendKey; }],
        [self call:@"public view key" body:^id{ return other.publicViewKey; }],
        [self call:@"mnemonic" body:^id{ return other.mnemonic; }],
        [self call:@"parse" body:^id{ return [other parseUnsignedTransactionUR:notAUR]; }],
        [self call:@"sign loaded" body:^id{ return [other signLoadedUnsignedTransactionShownAs:nil]; }],
        [self call:@"export key images" body:^id{ return [other exportKeyImagesUR:100]; }],
        [self call:@"import key images" body:^id{ return @([other importKeyImagesUR:notAUR]); }],
        [self call:@"export outputs" body:^id{ return [other exportOutputsUR:100]; }],
        [self call:@"import outputs" body:^id{ return @([other importOutputsUR:notAUR]); }],
        [self call:@"last error" body:^id{ return [other lastError]; }],
        [self call:@"close" body:^id{ [toClose close]; return nil; }],
    ];
    NSArray *(^namesOfFinished)(void) = ^NSArray *{
        NSMutableArray *names = [NSMutableArray array];
        for (INKThreadedCall *call in calls) if (call.finished) [names addObject:call.name];
        return names;
    };

    XCTAssertTrue([held holdACall]);
    for (INKThreadedCall *call in calls) [call start];
    XCTAssertTrue([self waitUntil:^BOOL{
        return namesOfFinished().count + [INKWallet threadsWaitingForMonero] == calls.count;
    }], @"Every call should finish or be waiting");
    XCTAssertEqualObjects(namesOfFinished(), @[],
        @"These calls went into monero_c while another wallet's call was in it");

    XCTAssertTrue([held letGo]);
    XCTAssertTrue([self waitUntil:^BOOL{
        return namesOfFinished().count == calls.count;
    }], @"Only these finished: %@", namesOfFinished());
    XCTAssertEqual([INKWallet threadsWaitingForMonero], (NSUInteger)0);

    // They worked, only later.
    XCTAssertEqual([[calls[0] result] length], (NSUInteger)95);
    XCTAssertEqualObjects([calls[1] result], address);
    XCTAssertEqualObjects([calls[2] result], address);
    XCTAssertEqualObjects([calls[3] result], address);
    XCTAssertEqualObjects([calls[5] result], viewKey);
    XCTAssertNil(toClose.primaryAddress);
    [other close];
    [held close];
}

// The main thread asks for this close when the app goes to the background.
// The wallet on the main screen need not be the one that is busy.
- (void)testBackgroundingLeavesTheCloseToTheWalletThatIsBusy {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];
    id<INKOpenHandle> handle = [self handleOf:wallet];
    INKHeldWallet *held = [self heldWallet];
    INKAppDelegate *delegate = [self delegateWithWallet:wallet];

    XCTAssertTrue([held holdACall]);
    [delegate applicationDidEnterBackground:[UIApplication sharedApplication]];
    XCTAssertTrue(handle.walletPtr != NULL,
        @"The wallet was closed while another wallet's call was in monero_c");

    XCTAssertTrue([held letGo], @"Backgrounding must not wait for the call");
    XCTAssertTrue(handle.walletPtr == NULL,
        @"The end of the busy call must close the wallet, with no further call");
    XCTAssertNil(wallet.primaryAddress);
    XCTAssertNotNil(held.primaryAddress, @"The busy wallet was not asked to close");
    [held close];
}

- (INKAppDelegate *)delegateWithWallet:(INKWallet *)wallet {
    INKMainViewController *main = [[INKMainViewController alloc] init];
    main.wallet = wallet;
    INKAppDelegate *delegate = [[INKAppDelegate alloc] init];
    delegate.navigationController = [[UINavigationController alloc] initWithRootViewController:main];
    return delegate;
}

// Once told, the app gives back the time it has asked iOS for, and may be suspended.
- (void)testWhoeverAsksForACloseIsToldOnlyOnceTheWalletIsClosed {
    for (NSNumber *busy in @[@NO, @YES]) {
        INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];
        id<INKOpenHandle> handle = [self handleOf:wallet];
        INKHeldWallet *held = [self heldWallet];
        if ([busy boolValue]) XCTAssertTrue([held holdACall]);
        NSMutableArray *openWhenTold = [NSMutableArray array];
        [wallet requestCloseThen:^{ [openWhenTold addObject:@(handle.walletPtr != NULL)]; }];
        if ([busy boolValue]) {
            XCTAssertEqualObjects(openWhenTold, @[], @"The call on the other wallet has not ended");
            XCTAssertTrue([held letGo]);
        }
        XCTAssertEqualObjects(openWhenTold, @[@NO], @"busy: %@", busy);
        [held close];
    }
}

- (void)letTheMainThreadGoOn {
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
}

// iOS suspends an app soon after it has gone to the background. The keys of a
// wallet that is still open then stay in memory until somebody comes back to it.
- (void)testTheAppAsksForTimeUntilItsWalletIsClosed {
    for (NSNumber *busy in @[@NO, @YES]) {
        INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];
        INKStandInApplication *application = [[INKStandInApplication alloc] init];
        application.handle = [self handleOf:wallet];
        INKHeldWallet *held = [self heldWallet];
        if ([busy boolValue]) XCTAssertTrue([held holdACall]);
        [[self delegateWithWallet:wallet] applicationDidEnterBackground:(UIApplication *)application];
        XCTAssertEqualObjects(application.begun, @[@YES], @"Before the wallet is asked to close");
        if ([busy boolValue]) {
            [self letTheMainThreadGoOn];
            XCTAssertEqualObjects(application.ended, @[], @"The wallet is still open");
            XCTAssertTrue([held letGo]);
        }
        XCTAssertTrue([self waitUntil:^BOOL{ return application.ended.count > 0; }], @"busy: %@", busy);
        [self letTheMainThreadGoOn];
        XCTAssertEqualObjects(application.ended, @[@NO], @"Once, after the wallet was closed");
        XCTAssertEqual(application.endedTask, kTask, @"On the main thread, where the time runs out too");
        [held close];
    }
}

- (void)testTheTimeAskedForIsGivenBackOnceWhenItRunsOut {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];
    INKStandInApplication *application = [[INKStandInApplication alloc] init];
    application.handle = [self handleOf:wallet];
    INKHeldWallet *held = [self heldWallet];
    XCTAssertTrue([held holdACall]);
    [[self delegateWithWallet:wallet] applicationDidEnterBackground:(UIApplication *)application];
    XCTAssertNotNil(application.expired);
    if (application.expired) application.expired();
    XCTAssertEqualObjects(application.ended, @[@YES], @"iOS ends an app that does not give it back");
    XCTAssertTrue([held letGo]);
    XCTAssertTrue([self waitUntil:^BOOL{ return application.handle.walletPtr == NULL; }]);
    [self letTheMainThreadGoOn];
    XCTAssertEqual(application.ended.count, 1);
    [held close];
}

- (void)testTheAppAsksForNoTimeWithoutAWallet {
    INKStandInApplication *application = [[INKStandInApplication alloc] init];
    [[self delegateWithWallet:nil] applicationDidEnterBackground:(UIApplication *)application];
    XCTAssertEqualObjects(application.begun, @[]);
}

// Returning to the app replaces the main screen, which releases its wallet on
// the main thread.
- (void)testReleasingAWalletDoesNotWaitForAnotherWalletsCall {
    INKHeldWallet *held = [self heldWallet];
    INKWallet *wallet = nil;
    id<INKOpenHandle> handle = nil;
    @autoreleasepool {
        wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];
        handle = [self handleOf:wallet];
    }
    __weak INKWallet *released = wallet;

    XCTAssertTrue([held holdACall]);
    wallet = nil;
    XCTAssertNil(released, @"Precondition: that was the last reference");
    XCTAssertTrue(handle.walletPtr != NULL,
        @"The wallet was closed while another wallet's call was in monero_c");

    XCTAssertTrue([held letGo], @"Releasing a wallet must not wait for the call");
    XCTAssertTrue(handle.walletPtr == NULL,
        @"The end of the call must close the released wallet");
    [held close];
}

// The thread making a call closes the waiting wallets and then unlocks. A close
// asked for between the two finds the lock taken and leaves; unless that thread
// looks again after unlocking, the wallet stays open.
- (void)testACloseRequestedJustBeforeTheUnlockIsNotLost {
    INKWallet *busy = [[INKWallet alloc] initNewWalletWithPassword:@""];
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];
    id<INKOpenHandle> handle = [self handleOf:wallet];

    __block BOOL requested = NO, stillOpen = NO;
    dispatch_semaphore_t returned = dispatch_semaphore_create(0);
    INKThreadedCall *request = [self call:@"requestClose" body:^id{
        [wallet requestClose];
        dispatch_semaphore_signal(returned);
        return nil;
    }];
    sBeforeUnlock = ^{
        [request start];
        requested = dispatch_semaphore_wait(returned,
            dispatch_time(DISPATCH_TIME_NOW, 10 * (int64_t)NSEC_PER_SEC)) == 0;
        stillOpen = handle.walletPtr != NULL;
    };
    sUnlock = method_setImplementation(
        class_getInstanceMethod([NSRecursiveLock class], @selector(unlock)), (IMP)INKUnlockStandIn);
    NSString *address = busy.primaryAddress;
    method_setImplementation(class_getInstanceMethod([NSRecursiveLock class], @selector(unlock)), sUnlock);
    sBeforeUnlock = nil;

    XCTAssertNotNil(address);
    XCTAssertTrue(requested, @"The request must return without waiting");
    XCTAssertTrue(stillOpen, @"Precondition: the lock was held when the request came");
    XCTAssertTrue(handle.walletPtr == NULL,
        @"The request was lost: no call is under way and the wallet is still open");
    XCTAssertNil(wallet.primaryAddress);
    [busy close];
}

- (void)testCallsFromInsideACallDoNotDeadlockAndDoNotCloseItsWallet {
    INKHeldWallet *held = [self heldWallet];
    NSString *address = held.primaryAddress;
    __block NSString *addressInside = nil, *otherAddress = nil, *addressAfterRequest = nil;
    __weak INKHeldWallet *weakHeld = held;
    held.insideCall = ^{
        addressInside = weakHeld.primaryAddress;
        INKWallet *other = [[INKWallet alloc] initNewWalletWithPassword:@""];
        otherAddress = other.primaryAddress;
        [other close];
        [weakHeld requestClose];
        addressAfterRequest = weakHeld.primaryAddress;
    };

    XCTAssertTrue([held holdACall], @"A call from inside a call deadlocked");
    XCTAssertEqualObjects(addressInside, address);
    XCTAssertEqual(otherAddress.length, (NSUInteger)95);
    XCTAssertEqualObjects(addressAfterRequest, address,
        @"The wallet must stay open until the call that is using it ends");
    XCTAssertTrue([held letGo]);
    XCTAssertNil(held.primaryAddress, @"The close must follow the end of the outer call");
}

@end
