// INKWordListTests.m — monero_c reads its word lists while the unlock screen waits
// for the passphrase, and nobody notices.
#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "INKHeldWallet.h"
#import "INKUnsignedTxFixtures.h"
#import "INKAppDelegate.h"
#import "INKBruteForceGuard.h"
#import "INKWalletStore.h"
#import "INKMainViewController.h"
#import "INKUnlockViewController.h"

static NSString *const kThreadName = @"INKWallet.wordlists";
static NSString *const kPassphrase = @"testpass123";

/// How often the lists have been asked for in this process.
extern volatile int32_t INKWordListRequests;

@interface INKWallet (WordListTesting)
+ (void)closeWallet:(void *)walletPtr manager:(void *)walletManagerPtr;
@end

/// What the thread that reads the lists did: the status of each wallet it opened
/// (1 is a refused seed), and "close" for each it closed.
static NSMutableArray *sEvents;
/// Run by that thread at the close, when it has the lock around monero_c.
static void (^sOnClose)(void);
static IMP sClose, sSetOpenStatus, sInit;
/// The words of the last seed it tried.
static NSArray *sWords;

static void INKRecordIfReading(id event) {
    if (![[NSThread currentThread].name isEqualToString:kThreadName]) return;
    @synchronized([INKWallet class]) { [sEvents addObject:event]; }
}

static void INKRecordingClose(id self, SEL _cmd, void *wallet, void *manager) {
    INKRecordIfReading(@"close");
    if (sOnClose && [[NSThread currentThread].name isEqualToString:kThreadName]) sOnClose();
    ((void (*)(id, SEL, void *, void *))sClose)(self, _cmd, wallet, manager);
}

static void INKRecordingStatus(id self, SEL _cmd, int status) {
    INKRecordIfReading(@(status));
    ((void (*)(id, SEL, int))sSetOpenStatus)(self, _cmd, status);
}

// An initialiser takes over the object it is sent to and returns one to keep.
typedef id (*INKInit)(__attribute__((ns_consumed)) id, SEL, NSString *, NSString *) __attribute__((ns_returns_retained));

static id INKRecordingInit(__attribute__((ns_consumed)) id me, SEL _cmd, NSString *mnemonic, NSString *password)
    __attribute__((ns_returns_retained));
static id INKRecordingInit(__attribute__((ns_consumed)) id me, SEL _cmd, NSString *mnemonic, NSString *password) {
    if ([[NSThread currentThread].name isEqualToString:kThreadName]) {
        sWords = [mnemonic componentsSeparatedByString:@" "];
    }
    return ((INKInit)sInit)(me, _cmd, mnemonic, password);
}

@interface INKWordListTests : XCTestCase
@property (nonatomic, strong) INKWalletStore *store;
@property (nonatomic, strong) UINavigationController *nav;
@end

@implementation INKWordListTests

+ (Method)closeMethod {
    return class_getClassMethod([INKWallet class], @selector(closeWallet:manager:));
}

+ (Method)statusMethod {
    return class_getInstanceMethod(NSClassFromString(@"INKMoneroHandle"), NSSelectorFromString(@"setOpenStatus:"));
}

+ (Method)initMethod {
    return class_getInstanceMethod([INKWallet class], @selector(initFromMnemonic:password:));
}

- (void)setUp {
    [super setUp];
    sWords = nil;
    sEvents = [NSMutableArray array];
    sOnClose = nil;
    INKWordListRequests = 0;
    sClose = method_setImplementation([INKWordListTests closeMethod], (IMP)INKRecordingClose);
    sSetOpenStatus = method_setImplementation([INKWordListTests statusMethod], (IMP)INKRecordingStatus);
    sInit = method_setImplementation([INKWordListTests initMethod], (IMP)INKRecordingInit);

    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    INKAppDelegate *delegate = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    INKWalletStore *original = delegate.walletStore;
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:directory];
    self.store = delegate.walletStore = store;
    XCTAssertTrue([store saveMnemonic:kINKFixtureSeed withPassphrase:kPassphrase]);
    [self addTeardownBlock:^{
        [store wipe];
        delegate.walletStore = original;
        [[NSFileManager defaultManager] removeItemAtPath:directory error:nil];
    }];
}

- (void)tearDown {
    method_setImplementation([INKWordListTests closeMethod], sClose);
    method_setImplementation([INKWordListTests statusMethod], sSetOpenStatus);
    method_setImplementation([INKWordListTests initMethod], sInit);
    sOnClose = nil;
    INKWordListRequests = 1;  // no other test expects this thread
    [super tearDown];
}

- (NSArray *)events {
    @synchronized([INKWallet class]) { return [sEvents copy]; }
}

/// The limit is generous because the thread's low priority leaves it little on a
/// busy Mac.
- (BOOL)waitUntil:(BOOL (^)(void))condition {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:180.0];
    while (!condition() && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return condition();
}

/// Shows a new unlock screen in a window and returns it once it has appeared.
- (INKUnlockViewController *)showUnlockScreen {
    INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
    XCTAssertNotNil(unlock.view);
    XCTAssertEqual((int)INKWordListRequests, self.nav ? 1 : 0, @"Not before the screen is shown");
    if (!self.nav) {
        self.nav = [[UINavigationController alloc] init];
        UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];
        [UIView setAnimationsEnabled:NO];
        window.rootViewController = self.nav;
        [window makeKeyAndVisible];
        [self addTeardownBlock:^{
            window.hidden = YES;
            window.rootViewController = nil;
            [UIView setAnimationsEnabled:YES];
        }];
    }
    self.nav.viewControllers = @[unlock];
    XCTAssertTrue([self waitUntil:^BOOL{ return unlock.view.window && !self.nav.transitionCoordinator; }]);
    return unlock;
}

/// Holds the thread at its close, with the lock taken, once it gets there. The
/// result lets it go on, and returns NO if it had already gone on by itself.
- (BOOL (^)(void))holdTheThread {
    dispatch_semaphore_t goOn = dispatch_semaphore_create(0);
    __block BOOL wentOnByItself = NO;
    sOnClose = ^{
        wentOnByItself = dispatch_semaphore_wait(goOn,
            dispatch_time(DISPATCH_TIME_NOW, 20 * (int64_t)NSEC_PER_SEC)) != 0;
    };
    return ^BOOL{
        dispatch_semaphore_signal(goOn);
        return !wentOnByItself;
    };
}

- (void)enter:(NSString *)passphrase in:(INKUnlockViewController *)unlock {
    ((UITextField *)[unlock valueForKey:@"passphraseField"]).text = passphrase;
    [(UIButton *)[unlock valueForKey:@"unlockButton"] sendActionsForControlEvents:UIControlEventTouchUpInside];
}

- (void)assertWaitingForThePassphrase:(INKUnlockViewController *)unlock {
    XCTAssertTrue([[unlock valueForKey:@"passphraseField"] isEnabled]);
    XCTAssertTrue([[unlock valueForKey:@"unlockButton"] isEnabled]);
    XCTAssertFalse([[unlock valueForKey:@"scrollView"] isHidden]);
    XCTAssertTrue([[unlock valueForKey:@"warningLabel"] isHidden]);
    XCTAssertTrue([[unlock valueForKey:@"countdownLabel"] isHidden]);
    XCTAssertFalse([[unlock valueForKey:@"loadingSpinner"] isAnimating]);
}

- (void)testTheListsAreReadOnceWhileTheUnlockScreenWaits {
    __block NSThread *thread = nil;
    __block double priority = 1.0;
    __block NSUInteger stack = 0;
    sOnClose = ^{
        thread = [NSThread currentThread];
        stack = thread.stackSize;
        priority = [NSThread threadPriority];
    };
    // Another wallet's call can still be under way when the app comes back.
    INKHeldWallet *held = [[INKHeldWallet alloc] initNewWalletWithPassword:@""];
    XCTAssertTrue([held holdACall]);
    [self assertWaitingForThePassphrase:[self showUnlockScreen]];
    XCTAssertTrue([self waitUntil:^BOOL{ return [INKWallet threadsWaitingForMonero] == 1; }]);
    XCTAssertEqualObjects([self events], @[]);
    XCTAssertTrue([held letGo], @"The main thread does not wait");
    [held close];

    XCTAssertTrue([self waitUntil:^BOOL{ return thread.finished; }]);
    XCTAssertFalse(thread.isMainThread);
    XCTAssertEqual(stack, 4 * 1024 * 1024);
    XCTAssertLessThan(priority, 0.3);

    [self showUnlockScreen];
    [INKWallet loadWordListsInBackground];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
    XCTAssertEqualObjects([self events], (@[@1, @"close"]),
        @"One seed, refused, and what was opened for it is gone");
    // With another number of words monero_c refuses it without reading any list.
    XCTAssertEqual(sWords.count, 25);
    XCTAssertEqualObjects([NSSet setWithArray:sWords], [NSSet setWithObject:@"0"], @"In no list, and no secret");
}

- (void)testReadingTheListsIsNoAttemptAndShowsNothing {
    BOOL (^letGo)(void) = [self holdTheThread];
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *directory = [[self.store guardPath] stringByDeletingLastPathComponent];
    NSArray *before = [files contentsOfDirectoryAtPath:directory error:nil];
    INKUnlockViewController *unlock = [self showUnlockScreen];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self events].count == 2; }]);
    [self assertWaitingForThePassphrase:unlock];
    XCTAssertTrue(letGo());
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
    [self assertWaitingForThePassphrase:unlock];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:[self.store guardPath]];
    XCTAssertEqual([guard failedAttemptCount], 0);
    XCTAssertEqualObjects([NSSet setWithArray:[files contentsOfDirectoryAtPath:directory error:nil]],
                          [NSSet setWithArray:before]);
}

- (void)testAnUnlockWaitsForTheListsAndThenOpensTheWallet {
    BOOL (^letGo)(void) = [self holdTheThread];
    INKUnlockViewController *unlock = [self showUnlockScreen];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self events].count == 2; }]);
    [self enter:kPassphrase in:unlock];
    XCTAssertTrue([self waitUntil:^BOOL{ return [INKWallet threadsWaitingForMonero] == 1; }]);
    XCTAssertEqual(self.nav.topViewController, unlock);
    XCTAssertTrue([[unlock valueForKey:@"loadingSpinner"] isAnimating]);
    XCTAssertTrue([[unlock valueForKey:@"warningLabel"] isHidden]);

    XCTAssertTrue(letGo(), @"The main thread does not wait");
    XCTAssertTrue([self waitUntil:^BOOL{
        return [self.nav.topViewController isKindOfClass:[INKMainViewController class]];
    }]);
    INKMainViewController *main = (INKMainViewController *)self.nav.topViewController;
    INKWallet *expected = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    XCTAssertEqualObjects(main.walletAddress, expected.primaryAddress);
    XCTAssertEqualObjects(main.wallet.primaryAddress, expected.primaryAddress);
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:[self.store guardPath]];
    XCTAssertEqual([guard failedAttemptCount], 0);
    XCTAssertEqualObjects([self events], (@[@1, @"close"]));
    [expected close];
    [main.wallet close];
}

- (void)testAWrongPassphraseIsCountedOnceAndAtOnceWhileTheListsAreRead {
    BOOL (^letGo)(void) = [self holdTheThread];
    INKUnlockViewController *unlock = [self showUnlockScreen];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self events].count == 2; }]);
    [self enter:@"not the passphrase" in:unlock];
    UILabel *warning = [unlock valueForKey:@"warningLabel"];
    XCTAssertTrue([self waitUntil:^BOOL{ return !warning.hidden; }]);
    XCTAssertEqualObjects(warning.text, @"Incorrect passphrase (1/10 attempts)");
    XCTAssertTrue(letGo(), @"A check needs no word list");
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
    XCTAssertEqualObjects(warning.text, @"Incorrect passphrase (1/10 attempts)");
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:[self.store guardPath]];
    XCTAssertEqual([guard failedAttemptCount], 1);
}

@end
