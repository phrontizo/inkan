// INKUnsignedTxTests.m — every unsigned transaction monero_c loads is disposed
// of exactly once, inside the one lock and before its wallet is closed.
#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <malloc/malloc.h>
#import "INKHeldWallet.h"
#import "INKUnsignedTxFixtures.h"
#import "INKMainViewController.h"
#import "INKReviewTransactionViewController.h"
#import "INKBroadcastViewController.h"

@interface INKWallet (UnsignedTxTesting)
+ (void *)loadUnsignedTxUR:(NSString *)urString wallet:(void *)walletPtr;
+ (void)disposeOfUnsignedTx:(void *)unsignedTx;
+ (void)closeWallet:(void *)walletPtr manager:(void *)walletManagerPtr;
@end

@interface INKReviewTransactionViewController (UnsignedTxTesting)
- (void)rejectTapped;
- (void)signAndSealTapped;
@end

/// What passed through the three methods above, in order: "load", "dispose" and
/// "close" for the wallet the test has not excluded. Real monero_c does the work.
static NSMutableArray *sEvents;
/// Loaded and not yet disposed of. A transaction disposed of twice, or never
/// loaded, is recorded as the event "bad dispose" and not passed on.
static NSMutableSet *sLoaded;
static void (^sOnDispose)(void);
static IMP sLoad, sDispose, sClose;

static void INKRecord(NSString *event) {
    @synchronized([INKWallet class]) { [sEvents addObject:event]; }
}

static void *INKLoadStandIn(id self, SEL _cmd, NSString *ur, void *wallet) {
    void *tx = ((void *(*)(id, SEL, NSString *, void *))sLoad)(self, _cmd, ur, wallet);
    INKRecord(@"load");
    if (tx) @synchronized([INKWallet class]) { [sLoaded addObject:[NSValue valueWithPointer:tx]]; }
    return tx;
}

static void INKDisposeStandIn(id self, SEL _cmd, void *tx) {
    NSValue *value = [NSValue valueWithPointer:tx];
    BOOL loaded = NO;
    @synchronized([INKWallet class]) {
        loaded = [sLoaded containsObject:value];
        [sLoaded removeObject:value];
    }
    INKRecord(loaded ? @"dispose" : @"bad dispose");
    if (!loaded) return;
    if (sOnDispose) sOnDispose();
    ((void (*)(id, SEL, void *))sDispose)(self, _cmd, tx);
}

static void INKCloseStandIn(id self, SEL _cmd, void *wallet, void *manager) {
    INKRecord(@"close");
    ((void (*)(id, SEL, void *, void *))sClose)(self, _cmd, wallet, manager);
}

@interface INKUnsignedTxTests : XCTestCase
@end

@implementation INKUnsignedTxTests

+ (IMP)replace:(SEL)selector with:(IMP)standIn {
    return method_setImplementation(class_getClassMethod([INKWallet class], selector), standIn);
}

- (void)setUp {
    [super setUp];
    sEvents = [NSMutableArray array];
    sLoaded = [NSMutableSet set];
    sLoad = [INKUnsignedTxTests replace:@selector(loadUnsignedTxUR:wallet:) with:(IMP)INKLoadStandIn];
    sDispose = [INKUnsignedTxTests replace:@selector(disposeOfUnsignedTx:) with:(IMP)INKDisposeStandIn];
    sClose = [INKUnsignedTxTests replace:@selector(closeWallet:manager:) with:(IMP)INKCloseStandIn];
}

- (void)tearDown {
    [INKUnsignedTxTests replace:@selector(loadUnsignedTxUR:wallet:) with:sLoad];
    [INKUnsignedTxTests replace:@selector(disposeOfUnsignedTx:) with:sDispose];
    [INKUnsignedTxTests replace:@selector(closeWallet:manager:) with:sClose];
    sOnDispose = nil;
    [super tearDown];
}

/// The events since the last call.
- (NSArray *)events {
    @synchronized([INKWallet class]) {
        NSArray *events = [sEvents copy];
        [sEvents removeAllObjects];
        return events;
    }
}

- (BOOL)waitUntil:(BOOL (^)(void))condition {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
    while (!condition() && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return condition();
}

- (INKWallet *)wallet {
    INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    XCTAssertNotNil(wallet);
    return wallet;
}

- (INKHeldWallet *)heldWallet {
    INKHeldWallet *held = [[INKHeldWallet alloc] initNewWalletWithPassword:@""];
    XCTAssertNotNil(held);
    return held;
}

#pragma mark - INKWallet

- (void)testARefusedOrUnreadableTransactionIsDisposedOfAtOnce {
    INKWallet *wallet = [self wallet];
    NSDictionary *errors = @{
        @"ur:xmr-txunsigned/not-valid-data": [NSNull null],
        kINKNoTxUR: @"Empty transaction QR",
    };
    for (NSString *ur in errors) {
        XCTAssertNil([wallet parseUnsignedTransactionUR:ur]);
        XCTAssertEqualObjects([self events], (@[@"load", @"dispose"]), @"Parsing %@", ur);
        XCTAssertTrue(wallet.lastSignError.length > 0);
        if (errors[ur] != [NSNull null]) XCTAssertEqualObjects(wallet.lastSignError, errors[ur]);

        for (NSDictionary *shown in @[@{}, @{ @"txCount": @0 }]) {
            XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:shown]);
            XCTAssertEqualObjects(wallet.lastSignError, @"There is no transaction to sign", @"%@", ur);
        }
        XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:nil]);
        XCTAssertEqualObjects([self events], @[], @"Nothing was kept to sign: %@", ur);
    }
    [wallet close];
    XCTAssertEqualObjects([self events], @[@"close"]);
}

- (void)testATransactionIsDisposedOfOnceItHasBeenSigned {
    INKWallet *wallet = [self wallet];
    NSDictionary *details = [wallet parseUnsignedTransactionUR:kINKSignableTxUR];
    XCTAssertEqualObjects(details[@"recipientAddress"], kINKFixtureRecipient);
    XCTAssertEqualObjects(details[@"amount"], @"900000000000");
    XCTAssertEqualObjects(details[@"fee"], @"100000000000");
    XCTAssertEqualObjects([self events], @[@"load"], @"It is kept for signing");

    NSString *signedTx = [wallet signLoadedUnsignedTransactionShownAs:details];
    XCTAssertTrue([signedTx rangeOfString:@"ur:xmr-txsigned/"].location != NSNotFound,
        @"%@", wallet.lastSignError);
    XCTAssertEqualObjects([self events], @[@"dispose"]);

    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:details], @"Nothing is loaded any more");

    details = [wallet parseUnsignedTransactionUR:kINKSignableTxUR];
    signedTx = [wallet signLoadedUnsignedTransactionShownAs:details];
    XCTAssertTrue([signedTx rangeOfString:@"ur:xmr-txsigned/"].location != NSNotFound,
        @"%@", wallet.lastSignError);
    XCTAssertEqualObjects([self events], (@[@"load", @"dispose"]));
    [wallet close];
    XCTAssertEqualObjects([self events], @[@"close"]);
}

- (void)testATransactionIsDisposedOfWhenSigningFails {
    INKWallet *wallet = [self wallet];
    NSDictionary *details = [wallet parseUnsignedTransactionUR:kINKUnsignableTxUR];
    XCTAssertEqualObjects([self events], @[@"load"]);

    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:details]);
    XCTAssertTrue([wallet.lastSignError hasPrefix:@"Failed to sign transaction"],
        @"monero_c's error must be read before the transaction goes: %@", wallet.lastSignError);
    XCTAssertEqualObjects([self events], @[@"dispose"]);

    details = [wallet parseUnsignedTransactionUR:kINKUnsignableTxUR];
    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:details], @"The same again");
    XCTAssertTrue([wallet.lastSignError hasPrefix:@"Failed to sign transaction"], @"%@", wallet.lastSignError);
    XCTAssertEqualObjects([self events], (@[@"load", @"dispose"]));
    [wallet close];
    XCTAssertEqualObjects([self events], @[@"close"]);
}

- (void)testATransactionIsDisposedOfWhenAnotherQRReplacesIt {
    INKWallet *wallet = [self wallet];
    XCTAssertNotNil([wallet parseUnsignedTransactionUR:kINKUnsignableTxUR]);
    NSDictionary *details = [wallet parseUnsignedTransactionUR:kINKSignableTxUR];
    XCTAssertEqualObjects([self events], (@[@"load", @"dispose", @"load"]));

    XCTAssertNotNil([wallet signLoadedUnsignedTransactionShownAs:details], @"The second one is the one loaded");
    XCTAssertEqualObjects([self events], @[@"dispose"]);

    XCTAssertNotNil([wallet parseUnsignedTransactionUR:kINKSignableTxUR]);
    XCTAssertNil([wallet parseUnsignedTransactionUR:@"not a UR"]);
    XCTAssertEqualObjects([self events], (@[@"load", @"dispose"]));
    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:details], @"The replaced transaction must not be signed");
    [wallet close];
    XCTAssertEqualObjects([self events], @[@"close"]);
}

- (void)testATransactionIsDisposedOfBeforeItsWalletIsClosed {
    NSDictionary *ways = @{
        @"close": ^(INKWallet *__strong *wallet) { [*wallet close]; },
        @"requestClose": ^(INKWallet *__strong *wallet) { [*wallet requestClose]; },
        @"release": ^(INKWallet *__strong *wallet) { *wallet = nil; },
    };
    for (NSString *way in ways) {
        INKWallet *wallet = nil;
        @autoreleasepool {
            wallet = [self wallet];
            XCTAssertNotNil([wallet parseUnsignedTransactionUR:kINKSignableTxUR]);
        }
        XCTAssertEqualObjects([self events], @[@"load"]);
        void (^leave)(INKWallet *__strong *) = ways[way];
        leave(&wallet);
        XCTAssertEqualObjects([self events], (@[@"dispose", @"close"]), @"%@", way);
        [wallet close];
        XCTAssertEqualObjects([self events], @[], @"%@: once is enough", way);
    }
}

- (void)testADeferredCloseDisposesOfTheTransactionFirst {
    INKHeldWallet *held = [self heldWallet];
    for (NSString *way in @[@"requestClose", @"release"]) {
        INKWallet *wallet = nil;
        @autoreleasepool {
            wallet = [self wallet];
            XCTAssertNotNil([wallet parseUnsignedTransactionUR:kINKSignableTxUR]);
        }
        [self events];

        XCTAssertTrue([held holdACall]);
        if ([way isEqualToString:@"release"]) wallet = nil;
        else [wallet requestClose];
        XCTAssertEqualObjects([self events], @[], @"%@: another wallet's call is in monero_c", way);
        XCTAssertTrue([held letGo]);
        XCTAssertEqualObjects([self events], (@[@"dispose", @"close"]), @"%@", way);
    }
    [held close];
}

// While a transaction is disposed of its wallet is open, and no other thread
// can get into monero_c.
- (void)testDisposalHoldsTheLockWithTheWalletOpen {
    INKWallet *wallet = [self wallet];
    INKWallet *other = [self wallet];
    NSString *address = other.primaryAddress;
    XCTAssertNotNil([wallet parseUnsignedTransactionUR:kINKSignableTxUR]);

    __block NSString *addressDuringDisposal = nil;
    __block BOOL otherThreadWaited = NO;
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    __weak INKWallet *weakWallet = wallet;
    sOnDispose = ^{
        addressDuringDisposal = weakWallet.primaryAddress;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            (void)other.publicViewKey;
            dispatch_semaphore_signal(finished);
        });
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
        while (!otherThreadWaited && [deadline timeIntervalSinceNow] > 0) {
            otherThreadWaited = [INKWallet threadsWaitingForMonero] > 0;
            if (dispatch_semaphore_wait(finished, DISPATCH_TIME_NOW) == 0) break;
        }
    };
    [wallet close];
    XCTAssertEqualObjects(addressDuringDisposal, address, @"Both are the same wallet");
    XCTAssertTrue(otherThreadWaited, @"Another thread got into monero_c during the disposal");
    XCTAssertEqual(dispatch_semaphore_wait(finished,
        dispatch_time(DISPATCH_TIME_NOW, 10 * (int64_t)NSEC_PER_SEC)), 0);
    [other close];
}

- (void)testDiscardingDisposesOnlyOfTheTransactionItNames {
    INKWallet *wallet = [self wallet];
    NSDictionary *first = [wallet parseUnsignedTransactionUR:kINKSignableTxUR];
    NSDictionary *second = [wallet parseUnsignedTransactionUR:kINKSignableTxUR];
    XCTAssertEqualObjects(first, second, @"Precondition: the same QR scanned twice");
    [self events];

    [wallet discardUnsignedTransaction:first];
    [wallet discardUnsignedTransaction:nil];
    XCTAssertEqualObjects([self events], @[], @"The first was replaced; the second is in use");
    [wallet discardUnsignedTransaction:second];
    [wallet discardUnsignedTransaction:second];
    XCTAssertEqualObjects([self events], @[@"dispose"]);
    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:second]);
    [wallet close];
    [wallet discardUnsignedTransaction:second];
    XCTAssertEqualObjects([self events], @[@"close"]);
}

// The main thread discards a transaction when the user leaves the screen.
- (void)testDiscardingDoesNotWaitForAnotherWalletsCall {
    INKWallet *wallet = [self wallet];
    INKHeldWallet *held = [self heldWallet];
    NSDictionary *details = [wallet parseUnsignedTransactionUR:kINKSignableTxUR];
    [self events];

    XCTAssertTrue([held holdACall]);
    [wallet discardUnsignedTransaction:details];
    XCTAssertEqualObjects([self events], @[], @"Another wallet's call is in monero_c");
    XCTAssertTrue([held letGo], @"Discarding must not wait for the call");
    XCTAssertEqualObjects([self events], @[@"dispose"]);
    XCTAssertNotNil(wallet.primaryAddress, @"The wallet stays open");
    [wallet close];
    [held close];
}

- (void)testMemoryDoesNotGrowOverRepeatedLoads {
    INKWallet *wallet = [self wallet];
    void (^useEveryPath)(void) = ^{
        @autoreleasepool {
            [wallet parseUnsignedTransactionUR:kINKNoTxUR];
            [wallet parseUnsignedTransactionUR:@"ur:xmr-txunsigned/not-valid-data"];
            [wallet parseUnsignedTransactionUR:kINKUnsignableTxUR];
            [wallet discardUnsignedTransaction:[wallet parseUnsignedTransactionUR:kINKUnsignableTxUR]];
            [wallet signLoadedUnsignedTransactionShownAs:
                [wallet parseUnsignedTransactionUR:kINKUnsignableTxUR]];
            XCTAssertNotNil([wallet signLoadedUnsignedTransactionShownAs:
                [wallet parseUnsignedTransactionUR:kINKSignableTxUR]]);
        }
        [self events];
    };
    size_t (^inUse)(void) = ^size_t{
        malloc_statistics_t statistics;
        malloc_zone_statistics(NULL, &statistics);
        return statistics.size_in_use;
    };
    for (int i = 0; i < 20; i++) useEveryPath();
    size_t before = inUse();
    for (int i = 0; i < 100; i++) useEveryPath();
    long growth = (long)inUse() - (long)before;
    NSLog(@"100 rounds of 6 loads: %ld bytes", growth);
    // Undisposed, each accepted transaction keeps more than 2,500 bytes.
    XCTAssertLessThan(growth, 100 * 1024);
    [wallet close];
}

#pragma mark - What is shown is what is signed

// A method that signs a QR code directly would sign what nobody has seen.
- (void)testTheOnlyWayToSignNeedsWhatWasShown {
    unsigned int count = 0;
    Method *methods = class_copyMethodList([INKWallet class], &count);
    NSMutableArray *names = [NSMutableArray array];
    for (unsigned int i = 0; i < count; i++) {
        NSString *name = NSStringFromSelector(method_getName(methods[i]));
        if ([name hasPrefix:@"sign"]) [names addObject:name];
    }
    free(methods);
    XCTAssertEqualObjects(names, @[@"signLoadedUnsignedTransactionShownAs:"]);
}

- (void)testThePaymentIDIsReadFromTheTransaction {
    INKWallet *wallet = [self wallet];
    XCTAssertEqualObjects([wallet parseUnsignedTransactionUR:kINKNoIdTxUR], (@{
        @"txCount": @1, @"recipientAddress": kINKFixtureRecipient,
        @"amount": @"900000000000", @"fee": @"100000000000",
    }), @"A dummy payment ID is not one: %@", wallet.lastSignError);
    XCTAssertEqualObjects([wallet parseUnsignedTransactionUR:kINKShortIdTxUR][@"paymentId"],
        kINKFixtureShortId, @"%@", wallet.lastSignError);
    XCTAssertEqualObjects([wallet parseUnsignedTransactionUR:kINKLongIdTxUR][@"paymentId"],
        kINKFixtureLongId, @"%@", wallet.lastSignError);
    [wallet close];
}

- (void)testAShortPaymentIDThePayeeWouldNotReceiveIsRefused {
    INKWallet *wallet = [self wallet];
    NSDictionary *errors = @{
        kINKForgedShortIdTxUR: @"The payment ID looks like a short one, but the payee might not receive it",
        kINKSubaddressShortIdTxUR: @"A subaddress cannot be combined with this payment ID",
    };
    for (NSString *ur in errors) {
        XCTAssertNil([wallet parseUnsignedTransactionUR:ur]);
        XCTAssertEqualObjects(wallet.lastSignError, errors[ur]);
        NSDictionary *hoped = @{
            @"txCount": @1, @"amount": @"900000000000", @"fee": @"100000000000", @"paymentId": kINKFixtureShortId,
            @"recipientAddress": (ur == kINKForgedShortIdTxUR ? kINKFixtureRecipient : kINKFixtureSubaddress),
        };
        XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:hoped], @"Nothing may be kept for signing");
        XCTAssertEqualObjects(wallet.lastSignError, @"There is no transaction to sign");
    }
    [wallet close];
}

- (void)testATransactionWithAPaymentIDIsSigned {
    INKWallet *wallet = [self wallet];
    for (NSString *ur in @[kINKNoIdTxUR, kINKShortIdTxUR, kINKLongIdTxUR]) {
        NSDictionary *shown = [wallet parseUnsignedTransactionUR:ur];
        XCTAssertNotNil([wallet signLoadedUnsignedTransactionShownAs:shown], @"%@", wallet.lastSignError);
    }
    [wallet close];
}

// Monero 0.18.5.3 made wallet2 compare the recipients it shows with the ones it
// pays, when it signs. This is why the pin must not go below that.
- (void)testATransactionThatPaysSomebodyElseThanItShowsIsNotSigned {
    INKWallet *wallet = [self wallet];
    NSDictionary *shown = [wallet parseUnsignedTransactionUR:kINKOtherRecipientTxUR];
    XCTAssertEqualObjects(shown[@"recipientAddress"], kINKFixtureRecipient, @"%@", wallet.lastSignError);
    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:shown]);
    XCTAssertTrue([wallet.lastSignError rangeOfString:@"failed checking splitted_dsts consistency"].length > 0,
        @"%@", wallet.lastSignError);
    [wallet close];
}

- (void)testOnlyTheTransactionThatWasShownIsSigned {
    INKWallet *wallet = [self wallet];
    NSDictionary *shown = [wallet parseUnsignedTransactionUR:kINKShortIdTxUR];
    NSMutableArray *others = [NSMutableArray arrayWithObject:[NSNull null]];
    for (NSString *key in @[@"recipientAddress", @"amount", @"fee", @"paymentId"]) {
        NSMutableDictionary *other = [shown mutableCopy];
        other[key] = @"1";
        [others addObject:[other copy]];
        [other removeObjectForKey:key];
        [others addObject:other];
    }
    for (id other in others) {
        XCTAssertNotNil([wallet parseUnsignedTransactionUR:kINKShortIdTxUR]);
        [self events];
        XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:(other == [NSNull null] ? nil : other)],
            @"%@", other);
        XCTAssertEqualObjects(wallet.lastSignError, @"This is not the transaction that was shown", @"%@", other);
        XCTAssertEqualObjects([self events], @[@"dispose"], @"It cannot be signed later either");
    }

    // The same recipient, amount and fee; only the payment ID differs.
    shown = [wallet parseUnsignedTransactionUR:kINKNoIdTxUR];
    XCTAssertNotNil([wallet parseUnsignedTransactionUR:kINKShortIdTxUR]);
    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:shown]);
    XCTAssertEqualObjects(wallet.lastSignError, @"This is not the transaction that was shown");

    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:shown]);
    XCTAssertEqualObjects(wallet.lastSignError, @"There is no transaction to sign");
    [wallet close];
}

#pragma mark - The review screen

/// Main screen, a screen standing for the scanner, and the review screen, in a
/// window: UIKit completes transitions only there.
- (INKReviewTransactionViewController *)reviewScreenFor:(NSString *)ur wallet:(INKWallet *)wallet
                                                     in:(UINavigationController **)outNav {
    INKMainViewController *main = [[INKMainViewController alloc] init];
    main.wallet = wallet;
    INKReviewTransactionViewController *review = [[INKReviewTransactionViewController alloc] init];
    review.wallet = wallet;
    review.urPayload = ur;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:main];
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];
    [UIView setAnimationsEnabled:NO];
    window.rootViewController = nav;
    [window makeKeyAndVisible];
    [self addTeardownBlock:^{
        window.hidden = YES;
        window.rootViewController = nil;
        [UIView setAnimationsEnabled:YES];
    }];
    [nav pushViewController:[[UIViewController alloc] init] animated:NO];
    [nav pushViewController:review animated:NO];
    [self finishTransitionIn:nav];
    *outNav = nav;
    return review;
}

- (void)finishTransitionIn:(UINavigationController *)nav {
    XCTAssertTrue([self waitUntil:^BOOL{
        return nav.topViewController.viewIfLoaded.window != nil && !nav.transitionCoordinator;
    }], @"%@ did not appear", nav.topViewController);
}

- (BOOL)waitUntilShown:(INKReviewTransactionViewController *)review {
    return [self waitUntil:^BOOL{
        return [[review valueForKey:@"signBtn"] isEnabled];
    }];
}

- (void)testLeavingTheReviewScreenDisposesOfItsTransaction {
    INKWallet *wallet = [self wallet];
    NSDictionary *ways = @{
        @"back": ^(UINavigationController *nav, INKReviewTransactionViewController *review) {
            (void)review;
            [nav popViewControllerAnimated:NO];
        },
        @"reject": ^(UINavigationController *nav, INKReviewTransactionViewController *review) {
            (void)nav;
            [review rejectTapped];
        },
        @"another screen takes over": ^(UINavigationController *nav, INKReviewTransactionViewController *review) {
            (void)review;
            nav.viewControllers = @[[[UIViewController alloc] init]];
        },
    };
    for (NSString *way in ways) {
        UINavigationController *nav = nil;
        INKReviewTransactionViewController *review =
            [self reviewScreenFor:kINKSignableTxUR wallet:wallet in:&nav];
        XCTAssertTrue([self waitUntilShown:review], @"%@", way);
        XCTAssertEqualObjects([self events], @[@"load"], @"%@", way);

        void (^leave)(UINavigationController *, INKReviewTransactionViewController *) = ways[way];
        leave(nav, review);
        // `review` is still referenced here, as it can be by a thread.
        XCTAssertTrue([self waitUntil:^BOOL{ return sLoaded.count == 0; }], @"%@", way);
        XCTAssertEqualObjects([self events], @[@"dispose"], @"%@", way);
        [self finishTransitionIn:nav];
    }
    [wallet close];
    XCTAssertEqualObjects([self events], @[@"close"]);
}

- (void)testLeavingTheReviewScreenBeforeTheTransactionHasLoaded {
    INKWallet *wallet = [self wallet];
    INKHeldWallet *held = [self heldWallet];
    XCTAssertTrue([held holdACall]);
    UINavigationController *nav = nil;
    [self reviewScreenFor:kINKSignableTxUR wallet:wallet in:&nav];
    XCTAssertTrue([self waitUntil:^BOOL{ return [INKWallet threadsWaitingForMonero] == 1; }]);
    [nav popViewControllerAnimated:NO];
    XCTAssertEqualObjects([self events], @[]);

    XCTAssertTrue([held letGo], @"Going back must not wait for the call");
    XCTAssertTrue([self waitUntil:^BOOL{
        @synchronized([INKWallet class]) { return sEvents.count == 2; }
    }]);
    XCTAssertEqualObjects([self events], (@[@"load", @"dispose"]));
    [wallet close];
    [held close];
}

- (void)testSigningFromTheReviewScreenDisposesOfTheTransactionOnce {
    INKWallet *wallet = [self wallet];
    for (NSString *ur in @[kINKSignableTxUR, kINKUnsignableTxUR]) {
        BOOL signs = (ur == kINKSignableTxUR);
        UINavigationController *nav = nil;
        INKReviewTransactionViewController *review = [self reviewScreenFor:ur wallet:wallet in:&nav];
        XCTAssertTrue([self waitUntilShown:review]);
        [review signAndSealTapped];
        XCTAssertTrue([self waitUntil:^BOOL{
            return signs ? [nav.topViewController isKindOfClass:[INKBroadcastViewController class]]
                         : [review.title isEqualToString:@"Review Transaction"];
        }]);
        XCTAssertEqualObjects([self events], (@[@"load", @"dispose"]), @"signs: %d", signs);
        [self finishTransitionIn:nav];
        [nav popToRootViewControllerAnimated:NO];
        [self finishTransitionIn:nav];
        XCTAssertEqualObjects([self events], @[], @"Leaving afterwards disposes of nothing more");
    }
    [wallet close];
}

@end
