// INKSyncScreenTests.m — scanning, importing outputs and exporting key images:
// what the user is told, and that nothing is lost or left running.
#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "INKWallet.h"
#import "INKWalletStore.h"
#import "INKUnsignedTxFixtures.h"
#import "INKQRScannerController.h"
#import "INKURBridge.h"
#import "INKBroadcastViewController.h"
#import "INKExportKeyImagesViewController.h"
#import "INKImportOutputsViewController.h"
#import "INKScanTransactionViewController.h"
#import "INKSyncMenuViewController.h"

static NSString *const kOutputsUR = @"ur:xmr-output/payload";
static NSString *const kNeedsAllError =
    @"Failed to import outputs: Imported outputs omit more outputs that we know of. Try using export_outputs all.";
static NSString *const kNeedsAllText = @"In Cake Wallet, choose Outputs (all), then scan again.";
static NSString *const kAfterUnlockText =
    @"After an unlock, first scan Outputs (all) from Cake Wallet (Settings, Resync device).";

/// A wallet whose answers a test sets. It never calls monero_c.
@interface INKScriptedWallet : INKWallet
@property (atomic, assign) BOOL imports;
@property (atomic, copy) NSString *keyImages, *error;
/// Run on the calling thread before each answer.
@property (atomic, copy) void (^beforeAnswer)(void);
@property (atomic, assign) BOOL imported;
@end

@implementation INKScriptedWallet
- (BOOL)importOutputsUR:(NSString *)urString {
    (void)urString;
    if (self.beforeAnswer) self.beforeAnswer();
    if (self.imports) self.imported = YES;
    return self.imports;
}
- (NSString *)exportKeyImagesUR:(NSUInteger)maxFragmentLength {
    (void)maxFragmentLength;
    if (self.beforeAnswer) self.beforeAnswer();
    return self.keyImages;
}
- (NSString *)lastError { return self.error; }
- (BOOL)outputsImported { return self.imported; }
@end

/// Records what a scanner reports.
@interface INKRecordingDelegate : NSObject <INKQRScannerDelegate>
@property (nonatomic, strong) NSMutableArray *payloads, *progress;
@end
@implementation INKRecordingDelegate
- (instancetype)init {
    self = [super init];
    if (self) {
        self.payloads = [NSMutableArray array];
        self.progress = [NSMutableArray array];
    }
    return self;
}
- (void)scannerDidDetectQRCode:(NSString *)content { (void)content; }
- (void)scannerDidCompleteURPayload:(NSString *)fullPayload { [self.payloads addObject:fullPayload]; }
- (void)scannerDidUpdateProgress:(float)progress { [self.progress addObject:@(progress)]; }
@end

@interface INKSyncScreenTests : XCTestCase
/// Whether the last scanner told to do anything was told to scan.
@property (nonatomic, assign) BOOL scanning;
@end

@implementation INKSyncScreenTests

- (void)setUp {
    [super setUp];
    __weak typeof(self) weakSelf = self;
    for (NSNumber *start in @[@YES, @NO]) {
        SEL selector = start.boolValue ? @selector(startScanning) : @selector(stopScanning);
        Method method = class_getInstanceMethod([INKQRScannerController class], selector);
        typedef void (*Call)(id, SEL);
        Call original = (Call)method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^(INKQRScannerController *me) {
            weakSelf.scanning = start.boolValue;
            original(me, selector);
        }));
        [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
    }
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKLastSyncedTimestampKey];
}

- (void)tearDown {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKLastSyncedTimestampKey];
    [super tearDown];
}

#pragma mark - Helpers

- (BOOL)waitUntil:(BOOL (^)(void))condition {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
    while (!condition() && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return condition();
}

/// Opens a screen on a navigation stack, at the size of the iPhone 4.
- (UINavigationController *)open:(UIViewController *)vc {
    vc.view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:[[UIViewController alloc] init]];
    nav.viewControllers = @[nav.topViewController, vc];
    [vc viewDidLoad];
    [vc viewWillAppear:NO];
    return nav;
}

- (void)addVisibleViewsIn:(UIView *)view to:(NSMutableArray *)views {
    if (view.hidden || view.alpha < 0.01) return;
    if ([view isKindOfClass:[UIButton class]]) {
        [views addObject:view];
        return;
    }
    if ([view isKindOfClass:[UILabel class]] && [(UILabel *)view text].length > 0) [views addObject:view];
    if ([view isKindOfClass:[UIProgressView class]]) [views addObject:view];
    for (UIView *subview in view.subviews) [self addVisibleViewsIn:subview to:views];
}

/// The labels with text, progress bars and buttons that can be seen.
- (NSArray *)visibleViewsIn:(UIViewController *)vc {
    // A result covers everything else
    UIView *top = vc.view.subviews.lastObject;
    BOOL covered = CGRectEqualToRect(top.frame, vc.view.bounds) && top.backgroundColor && !top.hidden;
    NSMutableArray *views = [NSMutableArray array];
    [self addVisibleViewsIn:covered ? top : vc.view to:views];
    return views;
}

- (NSString *)visibleTextIn:(UIViewController *)vc {
    NSMutableArray *texts = [NSMutableArray array];
    for (UIView *view in [self visibleViewsIn:vc]) {
        if ([view isKindOfClass:[UILabel class]]) [texts addObject:[(UILabel *)view text]];
    }
    return [texts componentsJoinedByString:@"\n"];
}

- (BOOL)screen:(UIViewController *)vc shows:(NSString *)text {
    return [[self visibleTextIn:vc] rangeOfString:text].location != NSNotFound;
}

- (UIButton *)button:(NSString *)title in:(UIViewController *)vc {
    for (UIView *view in [self visibleViewsIn:vc]) {
        if ([view isKindOfClass:[UIButton class]]
                && [[(UIButton *)view titleForState:UIControlStateNormal] isEqualToString:title]) return (UIButton *)view;
    }
    return nil;
}

- (void)tap:(NSString *)title in:(UIViewController *)vc {
    UIButton *button = [self button:title in:vc];
    XCTAssertTrue(button.enabled, @"%@", title);
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
}

- (BOOL)spinnerRunsIn:(UIViewController *)vc {
    for (UIView *view in vc.view.subviews) {
        if ([view isKindOfClass:[UIActivityIndicatorView class]] && [(UIActivityIndicatorView *)view isAnimating]) return YES;
    }
    return NO;
}

/// Everything that can be seen is above the bottom of an iPhone 4 screen, whole,
/// and not covered by anything else.
- (void)assertFitsIPhone4:(UIViewController *)vc {
    NSArray *views = [self visibleViewsIn:vc];
    // The status and navigation bars take 64 of the 480 points.
    CGRect screen = CGRectMake(0, 0, 320, 416);
    for (UIView *view in views) {
        CGRect frame = [view convertRect:view.bounds toView:vc.view];
        XCTAssertTrue(CGRectContainsRect(screen, frame), @"%@ is off the screen", view);
        for (UIView *other in views) {
            XCTAssertFalse(view != other && CGRectIntersectsRect(frame, [other convertRect:other.bounds toView:vc.view]),
                @"%@ covers %@", view, other);
        }
        if (![view isKindOfClass:[UILabel class]]) continue;
        UILabel *label = (UILabel *)view;
        CGSize wanted = [label sizeThatFits:CGSizeMake(
            label.numberOfLines == 1 ? CGFLOAT_MAX : label.bounds.size.width, CGFLOAT_MAX)];
        XCTAssertLessThanOrEqual(floor(wanted.width), label.bounds.size.width, @"%@ is cut off", label.text);
        XCTAssertLessThanOrEqual(floor(wanted.height), label.bounds.size.height, @"%@ is cut off", label.text);
    }
}

- (void)scan:(NSString *)payload on:(UIViewController *)vc {
    [(id<INKQRScannerDelegate>)vc scannerDidCompleteURPayload:payload];
}

- (INKScriptedWallet *)refusingWallet:(NSString *)error {
    INKScriptedWallet *wallet = [[INKScriptedWallet alloc] init];
    wallet.error = error;
    return wallet;
}

/// The size of the view below the bars, as after the first layout.
- (void)layOut:(UIViewController *)vc {
    vc.view.frame = CGRectMake(0, 64, 320, 416);
    [vc.view layoutIfNeeded];
}

#pragma mark - The outputs are needed again after every unlock

- (void)testOutputsImportedIsSetByASuccessfulImportOnly {
    INKWallet *other = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    // The transaction carries the output, so this wallet knows it from here on.
    NSDictionary *shown = [other parseUnsignedTransactionUR:kINKSignableTxUR];
    XCTAssertNotNil([other signLoadedUnsignedTransactionShownAs:shown], @"%@", other.lastSignError);
    NSString *outputs = [other exportOutputsUR:100000];
    XCTAssertTrue(outputs.length > 0);
    [other close];

    INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    XCTAssertFalse(wallet.outputsImported);
    XCTAssertFalse([wallet importOutputsUR:@"not a UR"]);
    XCTAssertFalse(wallet.outputsImported);
    XCTAssertTrue([wallet importOutputsUR:outputs], @"%@", [wallet lastError]);
    XCTAssertTrue(wallet.outputsImported);
    XCTAssertFalse([wallet importOutputsUR:@"not a UR"]);
    XCTAssertTrue(wallet.outputsImported, @"The wallet still has them");
    [wallet close];
}

- (void)testTheSignScreenAsksForTheOutputsFirstAfterAnUnlock {
    INKScriptedWallet *wallet = [self refusingWallet:nil];
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    vc.wallet = wallet;
    UINavigationController *nav = [self open:vc];
    XCTAssertTrue([self screen:vc shows:kAfterUnlockText], @"%@", [self visibleTextIn:vc]);
    [self assertFitsIPhone4:vc];

    wallet.imported = YES;
    [vc viewWillAppear:NO];
    XCTAssertFalse([self screen:vc shows:@"After an unlock"]);
    XCTAssertTrue([self screen:vc shows:@"Scan QR from Cake Wallet"]);
    [self assertFitsIPhone4:vc];
    XCTAssertEqual(nav.topViewController, vc);
}

- (void)testKeyImagesCanBeExportedOnlyAfterTheOutputsWereImported {
    INKScriptedWallet *wallet = [self refusingWallet:nil];
    INKSyncMenuViewController *vc = [[INKSyncMenuViewController alloc] init];
    vc.wallet = wallet;
    UINavigationController *nav = [self open:vc];
    UIButton *export = [self button:@"Export Key Images" in:vc], *import = [self button:@"Import Outputs" in:vc];
    XCTAssertFalse(export.enabled);
    XCTAssertLessThan(export.alpha, 1.0);
    XCTAssertTrue(import.enabled);
    XCTAssertLessThan(import.frame.origin.y, export.frame.origin.y, @"In the order they are used");
    XCTAssertFalse([import.backgroundColor isEqual:[UIColor clearColor]], @"The primary button");
    XCTAssertEqualObjects(export.backgroundColor, [UIColor clearColor], @"The secondary button");
    XCTAssertTrue([self screen:vc shows:@"2. Export Key Images back to Cake Wallet (after step 1)"]);
    [self assertFitsIPhone4:vc];

    wallet.imported = YES;
    [vc viewWillAppear:NO];
    XCTAssertTrue(export.enabled);
    XCTAssertEqual(export.alpha, 1.0);
    [self tap:@"Import Outputs" in:vc];
    XCTAssertTrue([nav.topViewController isKindOfClass:[INKImportOutputsViewController class]]);
}

#pragma mark - Outputs that are refused

- (void)testTheSignScreenKeepsTheReasonAfterARefusedImport {
    for (NSString *error in @[kNeedsAllError, @"Failed to parse the outputs"]) {
        INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
        vc.wallet = [self refusingWallet:error];
        [self open:vc];
        XCTAssertTrue(self.scanning, @"Precondition");
        [self scan:kOutputsUR on:vc];
        BOOL needsAll = (error == kNeedsAllError);
        XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:needsAll ? kNeedsAllText : error]; }],
            @"%@", [self visibleTextIn:vc]);
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
        XCTAssertTrue([self screen:vc shows:needsAll ? kNeedsAllText : error], @"%@", [self visibleTextIn:vc]);
        XCTAssertFalse(self.scanning, @"Another code would replace the message at once");
        XCTAssertFalse([self spinnerRunsIn:vc]);
        XCTAssertFalse([self screen:vc shows:@"Scan QR from Cake Wallet"]);
        [self assertFitsIPhone4:vc];

        [self tap:@"Scan again" in:vc];
        XCTAssertTrue(self.scanning);
        XCTAssertNil([self button:@"Scan again" in:vc]);
        XCTAssertTrue([self screen:vc shows:kAfterUnlockText], @"%@", [self visibleTextIn:vc]);
        [self assertFitsIPhone4:vc];
    }
}

- (void)testTheImportScreenSaysWhyTheOutputsWereRefused {
    for (NSString *error in @[kNeedsAllError, @"Failed to parse the outputs"]) {
        INKImportOutputsViewController *vc = [[INKImportOutputsViewController alloc] init];
        vc.wallet = [self refusingWallet:error];
        [self open:vc];
        [self scan:kOutputsUR on:vc];
        // The first layout has been long ago by the time there is a result.
        [self layOut:vc];
        XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"Import Failed"]; }]);
        BOOL needsAll = (error == kNeedsAllError);
        XCTAssertTrue([self screen:vc shows:needsAll ? kNeedsAllText : error], @"%@", [self visibleTextIn:vc]);
        XCTAssertFalse(self.scanning);
        XCTAssertFalse([self spinnerRunsIn:vc]);
        [self assertFitsIPhone4:vc];
        XCTAssertNil([[NSUserDefaults standardUserDefaults] objectForKey:INKLastSyncedTimestampKey]);

        [self tap:@"Try Again" in:vc];
        XCTAssertTrue(self.scanning);
        XCTAssertTrue([self screen:vc shows:@"Scanning…"]);
    }
}

#pragma mark - Layout while scanning and importing

- (void)testTheSignScreenFitsInEveryState {
    INKScriptedWallet *wallet = [self refusingWallet:nil];
    dispatch_semaphore_t go = dispatch_semaphore_create(0);
    wallet.beforeAnswer = ^{ dispatch_semaphore_wait(go, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)); };
    wallet.imports = YES;
    wallet.keyImages = @"ur:xmr-keyimage/1-2/aa\nur:xmr-keyimage/2-2/bb\n";
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    vc.wallet = wallet;
    [self open:vc];
    [(id<INKQRScannerDelegate>)vc scannerDidUpdateProgress:0.5];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"50%"]; }]);
    [self assertFitsIPhone4:vc];

    [self scan:kOutputsUR on:vc];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"Importing outputs"]; }]);
    XCTAssertTrue([self spinnerRunsIn:vc]);
    [self assertFitsIPhone4:vc];

    dispatch_semaphore_signal(go);
    dispatch_semaphore_signal(go);
    XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"frame "]; }]);
    XCTAssertTrue([self screen:vc shows:@"Let Cake Wallet scan this QR"]);
    XCTAssertNotNil([self button:@"Continue" in:vc]);
    [self assertFitsIPhone4:vc];
    UIView *qr = [vc valueForKey:@"keyImagesQRView"];
    XCTAssertFalse(qr.hidden);
    XCTAssertGreaterThanOrEqual(qr.frame.size.width, 240.0);
    for (UIView *view in [self visibleViewsIn:vc]) XCTAssertFalse(CGRectIntersectsRect(view.frame, qr.frame), @"%@", view);
    XCTAssertNotNil([[NSUserDefaults standardUserDefaults] objectForKey:INKLastSyncedTimestampKey]);

    [self tap:@"Continue" in:vc];
    XCTAssertTrue(self.scanning);
    XCTAssertTrue([self screen:vc shows:@"Now scan unsigned TX"]);
    [self assertFitsIPhone4:vc];
    [vc viewWillDisappear:NO];
}

// The wallet can ask for the outputs again after Continue: the review screen then
// tells the user to go back and scan them.
- (void)testTheSignScreenImportsOutputsAfterContinueToo {
    INKScriptedWallet *wallet = [self refusingWallet:nil];
    wallet.imports = YES;
    wallet.keyImages = @"ur:xmr-keyimage/1-1/aa";
    __block NSUInteger answers = 0;
    wallet.beforeAnswer = ^{ answers++; };
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    vc.wallet = wallet;
    UINavigationController *nav = [self open:vc];
    for (NSUInteger round = 1; round <= 2; round++) {
        [self scan:kOutputsUR on:vc];
        XCTAssertTrue([self waitUntil:^BOOL{ return [self button:@"Continue" in:vc] != nil; }],
            @"%lu: %@", (unsigned long)round, [self visibleTextIn:vc]);
        XCTAssertEqual(answers, round * 2, @"Imported, and the key images made anew");
        [self tap:@"Continue" in:vc];
        // As after coming back from the review screen
        [vc viewWillDisappear:NO];
        [vc viewWillAppear:NO];
        XCTAssertTrue([self screen:vc shows:@"Now scan unsigned TX"]);
    }

    wallet.imports = NO;
    wallet.error = kNeedsAllError;
    [self scan:kOutputsUR on:vc];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:kNeedsAllText]; }], @"%@", [self visibleTextIn:vc]);

    // Anything else is still refused there, and a transaction accepted.
    [vc setValue:@3 forKey:@"currentState"];
    [vc viewWillAppear:NO];
    XCTAssertTrue([self screen:vc shows:@"Now scan unsigned TX"], @"Precondition");
    [self scan:@"ur:xmr-keyimage/payload" on:vc];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"This is not an unsigned TX"]; }]);
    [self scan:@"ur:xmr-txunsigned/payload" on:vc];
    XCTAssertTrue([self waitUntil:^BOOL{ return nav.topViewController != vc; }]);
}

- (void)testTheImportScreenFitsAndShowsThatItIsImporting {
    INKScriptedWallet *wallet = [self refusingWallet:nil];
    dispatch_semaphore_t go = dispatch_semaphore_create(0);
    wallet.beforeAnswer = ^{ dispatch_semaphore_wait(go, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)); };
    wallet.imports = YES;
    INKImportOutputsViewController *vc = [[INKImportOutputsViewController alloc] init];
    vc.wallet = wallet;
    [self open:vc];
    XCTAssertTrue([self screen:vc shows:@"Scanning…"]);
    XCTAssertFalse([self spinnerRunsIn:vc]);
    [self assertFitsIPhone4:vc];

    [self scan:kOutputsUR on:vc];
    XCTAssertTrue([self screen:vc shows:@"Importing outputs…"], @"%@", [self visibleTextIn:vc]);
    XCTAssertTrue([self spinnerRunsIn:vc]);
    [self assertFitsIPhone4:vc];
    [self layOut:vc];
    dispatch_semaphore_signal(go);
    XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"Outputs Imported"]; }]);
    XCTAssertFalse([self spinnerRunsIn:vc]);
    [self assertFitsIPhone4:vc];
}

#pragma mark - No key images, or no signed transaction

- (void)testNoKeyImagesIsAFailureAndNotAQRCode {
    INKWallet *closed = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    [closed close];
    INKExportKeyImagesViewController *export = [[INKExportKeyImagesViewController alloc] init];
    export.wallet = closed;
    [self open:export];
    XCTAssertTrue([self waitUntil:^BOOL{
        return [self screen:export shows:@"Could not export key images. Go back and try again."];
    }], @"%@", [self visibleTextIn:export]);
    XCTAssertTrue([[export valueForKey:@"qrView"] isHidden]);
    XCTAssertNil([export valueForKey:@"frameUpdateTimer"]);
    [self assertFitsIPhone4:export];

    for (NSString *keyImages in @[@"", @"\n"]) {
        INKScriptedWallet *wallet = [self refusingWallet:@"wallet is nil"];
        wallet.imports = YES;
        wallet.keyImages = keyImages.length ? keyImages : nil;
        INKScanTransactionViewController *sign = [[INKScanTransactionViewController alloc] init];
        sign.wallet = wallet;
        [self open:sign];
        [self scan:kOutputsUR on:sign];
        XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:sign shows:@"Could not export key images."]; }],
            @"%@", [self visibleTextIn:sign]);
        XCTAssertTrue([self screen:sign shows:@"wallet is nil"]);
        XCTAssertNotNil([self button:@"Scan again" in:sign]);
        XCTAssertTrue([[sign valueForKey:@"keyImagesQRView"] isHidden]);
        XCTAssertNil([[NSUserDefaults standardUserDefaults] objectForKey:INKLastSyncedTimestampKey]);
        [self assertFitsIPhone4:sign];
    }
}

- (void)testTheBroadcastScreenDrawsNoQRCodeWithoutASignedTransaction {
    for (NSString *payload in @[@"", @"\n", @"ur:xmr-txsigned/1-1/aa"]) {
        INKBroadcastViewController *vc = [[INKBroadcastViewController alloc] init];
        vc.signedPayload = payload;
        [self open:vc];
        BOOL empty = payload.length < 2;
        XCTAssertEqual([[vc valueForKey:@"qrView"] isHidden], empty);
        XCTAssertEqual([self screen:vc shows:@"There is no signed transaction to show. Go back and try again."], empty,
            @"%@", [self visibleTextIn:vc]);
        XCTAssertEqual([vc valueForKey:@"frameUpdateTimer"] == nil, empty);
        XCTAssertNotNil([self button:@"Done" in:vc]);
        [self assertFitsIPhone4:vc];
        [vc viewWillDisappear:NO];
    }
}

#pragma mark - Leaving before the work ends

- (void)testScreensThatWereLeftAreReleasedWhenTheirWorkEnds {
    for (Class screenClass in @[[INKExportKeyImagesViewController class], [INKScanTransactionViewController class]]) {
        for (NSString *keyImages in @[@"ur:xmr-keyimage/1-2/aa\nur:xmr-keyimage/2-2/bb", @""]) {
            INKScriptedWallet *wallet = [self refusingWallet:nil];
            dispatch_semaphore_t reached = dispatch_semaphore_create(0), go = dispatch_semaphore_create(0);
            wallet.beforeAnswer = ^{
                dispatch_semaphore_signal(reached);
                dispatch_semaphore_wait(go, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
            };
            wallet.imports = YES;
            wallet.keyImages = keyImages;
            __weak UIViewController *weakScreen = nil;
            UINavigationController *nav = nil;
            @autoreleasepool {
                UIViewController *vc = [[screenClass alloc] init];
                weakScreen = vc;
                [vc setValue:wallet forKey:@"wallet"];
                nav = [self open:vc];
                if (screenClass == [INKScanTransactionViewController class]) {
                    [self scan:kOutputsUR on:vc];
                    XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"Importing outputs"]; }]);
                }
                XCTAssertEqual(dispatch_semaphore_wait(reached, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)), 0);
                [vc viewWillDisappear:NO];
                nav.viewControllers = @[nav.viewControllers[0]];
            }
            dispatch_semaphore_signal(go);
            dispatch_semaphore_signal(go);
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
            while (weakScreen && deadline.timeIntervalSinceNow > 0) {
                [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            }
            XCTAssertNil(weakScreen, @"%@ with '%@'", screenClass, keyImages);
        }
    }
}

#pragma mark - The scanner

/// A scanner that has started, with its delegate.
- (INKQRScannerController *)scannerFor:(INKRecordingDelegate *)delegate {
    INKQRScannerController *scanner = [[INKQRScannerController alloc] init];
    scanner.delegate = delegate;
    [scanner startScanning];
    return scanner;
}

- (void)feed:(NSArray *)frames to:(INKQRScannerController *)scanner {
    for (NSString *frame in frames) [scanner processQRContent:frame];
}

// The decoder keeps to the first code it sees. Cake Wallet shows one code after
// the other, so a glimpse of the last one must not lock out the next.
- (void)testTheScannerChangesOverToAnotherCode {
    NSDictionary *others = @{
        @"another type": @[@"ur:xmr-txunsigned/1-3/a", @"ur:xmr-txunsigned/2-3/b", @"ur:xmr-txunsigned/3-3/c"],
        @"the same type, another number of parts": @[@"ur:xmr-output/1-3/a", @"ur:xmr-output/2-3/b", @"ur:xmr-output/3-3/c"],
    };
    for (NSString *what in others) {
        INKRecordingDelegate *delegate = [[INKRecordingDelegate alloc] init];
        INKQRScannerController *scanner = [self scannerFor:delegate];
        [self feed:@[@"ur:xmr-output/1-4/x"] to:scanner];
        NSArray *frames = others[what];
        [self feed:@[frames[0]] to:scanner];
        XCTAssertEqualObjects(delegate.progress.lastObject, @0.25f, @"One frame of another code may be a stray");
        [self feed:@[frames[1]] to:scanner];
        XCTAssertEqualWithAccuracy([delegate.progress.lastObject floatValue], 2.0f / 3.0f, 0.001f,
            @"%@: neither of the two is lost", what);
        [self feed:@[frames[2]] to:scanner];
        XCTAssertEqualObjects(delegate.payloads, @[frames[2]], @"%@", what);
    }
}

- (void)testAStrayCodeDoesNotDisturbTheOneBeingScanned {
    INKRecordingDelegate *delegate = [[INKRecordingDelegate alloc] init];
    INKQRScannerController *scanner = [self scannerFor:delegate];
    [self feed:@[@"ur:xmr-output/1-3/x", @"ur:xmr-txunsigned/1-3/a", @"ur:xmr-output/2-3/y",
                 @"ur:xmr-txunsigned/2-3/b", @"ur:not-a-valid-code", @"ur:xmr-txunsigned/3-3/c"] to:scanner];
    XCTAssertEqualWithAccuracy([delegate.progress.lastObject floatValue], 2.0f / 3.0f, 0.001f);
    XCTAssertEqualObjects(delegate.payloads, @[]);
    [self feed:@[@"ur:xmr-output/3-3/z"] to:scanner];
    XCTAssertEqualObjects(delegate.payloads, @[@"ur:xmr-output/3-3/z"]);
}

// A decoder takes nothing more once it is complete, so the second look at a code
// with a single part is refused by the candidate too.
- (void)testTheScannerChangesOverToACodeWithASinglePart {
    INKRecordingDelegate *delegate = [[INKRecordingDelegate alloc] init];
    INKQRScannerController *scanner = [self scannerFor:delegate];
    [self feed:@[@"ur:xmr-output/1-4/x", @"ur:xmr-txunsigned/whole"] to:scanner];
    XCTAssertEqualObjects(delegate.payloads, @[], @"One look may be a stray");
    [self feed:@[@"ur:xmr-txunsigned/whole"] to:scanner];
    XCTAssertEqualObjects(delegate.payloads, @[@"ur:xmr-txunsigned/whole"]);
}

- (void)testStartingAgainForgetsTheOtherCode {
    INKRecordingDelegate *delegate = [[INKRecordingDelegate alloc] init];
    INKQRScannerController *scanner = [self scannerFor:delegate];
    [self feed:@[@"ur:xmr-output/1-4/x", @"ur:xmr-txunsigned/1-2/a"] to:scanner];
    [scanner startScanning];
    [self feed:@[@"ur:xmr-output/1-4/x", @"ur:xmr-txunsigned/2-2/b"] to:scanner];
    XCTAssertEqualObjects(delegate.payloads, @[]);
    XCTAssertEqualObjects(delegate.progress.lastObject, @0.25f);
}

- (void)testAPlainQRCodeIsIgnored {
    INKRecordingDelegate *delegate = [[INKRecordingDelegate alloc] init];
    INKQRScannerController *scanner = [self scannerFor:delegate];
    [self feed:@[@"https://example.com", @"ur:xmr-output/1-2/a", @"some text", @"ur:xmr-output/2-2/b"] to:scanner];
    XCTAssertEqualObjects(delegate.payloads, @[@"ur:xmr-output/2-2/b"]);
}

- (void)testACompleteCodeThatCannotBeReadStartsAgain {
    Method method = class_getInstanceMethod([INKURBridge class], @selector(resultURString));
    typedef NSString *(*Result)(id, SEL);
    Result original = (Result)method_getImplementation(method);
    __block int refusals = 1;
    method_setImplementation(method, imp_implementationWithBlock(^NSString *(id me) {
        return refusals-- > 0 ? nil : original(me, @selector(resultURString));
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];

    INKRecordingDelegate *delegate = [[INKRecordingDelegate alloc] init];
    INKQRScannerController *scanner = [self scannerFor:delegate];
    [self feed:@[@"ur:xmr-output/1-2/a", @"ur:xmr-output/2-2/b"] to:scanner];
    XCTAssertEqualObjects(delegate.payloads, @[]);
    XCTAssertEqualObjects(delegate.progress.lastObject, @0.0f);
    XCTAssertTrue(self.scanning);
    [self feed:@[@"ur:xmr-output/1-2/a", @"ur:xmr-output/2-2/b"] to:scanner];
    XCTAssertEqualObjects(delegate.payloads, @[@"ur:xmr-output/2-2/b"]);
}

// The simulator has no camera.
- (void)testTheScannerSaysWhenThereIsNoCamera {
    INKQRScannerController *scanner = [[INKQRScannerController alloc] init];
    scanner.view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];
    [scanner viewDidLoad];
    XCTAssertEqualObjects([self visibleTextIn:scanner],
        @"The camera is not available. Check Settings, General, Restrictions.");
    UILabel *label = (UILabel *)[self visibleViewsIn:scanner].firstObject;
    XCTAssertEqualObjects(label.textColor, [UIColor whiteColor]);
    XCTAssertEqual(label.textAlignment, NSTextAlignmentCenter);
    [self assertFitsIPhone4:scanner];
}

@end
