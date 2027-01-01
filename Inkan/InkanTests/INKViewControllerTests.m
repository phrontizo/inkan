#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>
#import "INKURFrames.h"
#import "INKWelcomeViewController.h"
#import "INKMainViewController.h"
#import "INKUnlockViewController.h"
#import "INKSetPassphraseViewController.h"
#import "INKMnemonicBackupViewController.h"
#import "INKExportViewKeyViewController.h"
#import "INKScanTransactionViewController.h"
#import "INKReviewTransactionViewController.h"
#import "INKBroadcastViewController.h"
#import "INKSyncMenuViewController.h"
#import "INKExportKeyImagesViewController.h"
#import "INKImportOutputsViewController.h"
#import "INKSettingsViewController.h"
#import "INKImportMnemonicViewController.h"
#import "INKCreateWalletViewController.h"
#import "INKWalletStore.h"
#import "INKSecureStorage.h"
#import "INKOldFormat.h"
#import "INKBruteForceGuard.h"
#import "INKQRScannerController.h"
#import "INKAnimatedQRView.h"
#import "INKTheme.h"
#import "INKWallet.h"
#import "INKHeldWallet.h"
#import "INKAppDelegate.h"
#import "INKScreenAwake.h"
#import "INKUnsignedTxFixtures.h"
#import "INKSecurityUtils.h"
#import <CoreImage/CoreImage.h>

// Expose internal methods for testing
@interface INKAppDelegate (Testing)
- (void)lockIfIdle;
- (NSTimeInterval)now;
- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)buttonIndex;
@end

/// A touch, as iOS reports it to the application object.
@interface INKTouchEvent : UIEvent
@end
@implementation INKTouchEvent
- (UIEventType)type { return UIEventTypeTouches; }
@end

@interface INKWalletStore (Testing)
+ (NSString *)cachePassphraseFrom:(NSString *)passphrase;
@end

@interface INKUnlockViewController (Testing)
- (void)createWalletOnThread:(NSDictionary *)params;
- (void)performUnlockWithPassphrase:(NSString *)passphrase;
- (void)hideLoadingSpinner;
- (void)performWipe;
- (void)countdownTick;
@end

// Declarations of private methods (confirmed against the production sources)
// so that @selector() resolves under -Wundeclared-selector.
@interface INKSettingsViewController (Testing)
- (void)performWipe;
- (void)showReadOnlyMnemonic:(NSString *)mnemonic;
- (void)clearMnemonicDisplay;
@end
@interface INKSetPassphraseViewController (Testing)
- (void)confirmTapped;
@end
@interface INKCreateWalletViewController (Testing)
- (void)finishGeneration;
@end
@interface INKAnimatedQRView (Testing)
- (void)advanceFrame;
@end
@interface INKExportKeyImagesViewController (Testing)
- (void)doneTapped;
@end
@interface INKBroadcastViewController (Testing)
- (void)doneTapped;
@end
@interface INKExportViewKeyViewController (Testing)
- (void)doneTapped;
@end
@interface INKImportOutputsViewController (Testing)
- (void)doneTapped;
@end
@interface INKScreenAwake (Testing)
+ (NSTimer *)timer;
@end

@interface INKMnemonicBackupViewController (Testing)
- (void)doneTapped;
@end

// A valid 25-word English Monero seed: the Language::English vector of
// test_original_seed in the monero-seed crate (monero-oxide), at
// https://github.com/monero-oxide/monero-wallet-util/blob/011f90d73f79bd96cc29f524e3a55d2cf9a5d7b1/seed/src/tests.rs
// INKGoldenVectorTests checks the keys monero_c derives from it.
static NSString *const kINKTestValidSeed =
    @"washing thirsty occur lectures tuesday fainted toxic adapt "
    @"abnormal memoir nylon mostly building shrugged online ember northern "
    @"ruby woes dauntless boil family illness inroads northern";

// The same 24 seed words with a wrong 25th (checksum) word: every word is in
// the English list, but the Monero checksum fails.
static NSString *const kINKTestBadChecksumSeed =
    @"washing thirsty occur lectures tuesday fainted toxic adapt "
    @"abnormal memoir nylon mostly building shrugged online ember northern "
    @"ruby woes dauntless boil family illness inroads washing";

// Stub for INKWallet initFromMnemonic:password: that returns nil without
// entering monero_c. Used by testUnlockWithFailedWalletCreationDoesNotNavigateToMain.
static id INKWallet_initFromMnemonic_stub(__unused id self_arg, __unused SEL _cmd, __unused NSString *m, __unused NSString *p) {
    return nil;
}

// Spy delegate that records INKQRScannerDelegate calls for test assertions
@interface INKScannerSpyDelegate : NSObject <INKQRScannerDelegate>
@property (nonatomic, strong) NSMutableArray *detectedCodes;
@property (nonatomic, strong) NSMutableArray *progressUpdates;
@property (nonatomic, strong) NSString *completedPayload;
@property (nonatomic, assign) NSUInteger completionCount;
@end

@implementation INKScannerSpyDelegate

- (instancetype)init {
    self = [super init];
    if (self) {
        _detectedCodes = [NSMutableArray array];
        _progressUpdates = [NSMutableArray array];
        _completionCount = 0;
    }
    return self;
}

- (void)scannerDidDetectQRCode:(NSString *)content {
    [self.detectedCodes addObject:content ?: @""];
}

- (void)scannerDidCompleteURPayload:(NSString *)fullPayload {
    self.completedPayload = fullPayload;
    self.completionCount++;
}

- (void)scannerDidUpdateProgress:(float)progress {
    [self.progressUpdates addObject:@(progress)];
}

- (void)scannerDidRefuseTooManyParts {}

@end

// iPhone 4 screen dimensions (points)
static const CGFloat kIPhone4Width  = 320.0;
static const CGFloat kIPhone4Height = 480.0;
static const CGFloat kNavBarHeight  = 44.0;
static const CGFloat kStatusBarHeight = 20.0;

/// The wallet that was opened last, for tests that call -watchOpenedWallets.
static id<INKOpenHandle> sOpened;

/// Stands in for iOS until the test ends: it says what state the app is in, and
/// is asked for time in the background.
@interface INKStandInForIOS : NSObject
@property (nonatomic, assign) UIApplicationState state;
/// Run once, when the app next asks for the state.
@property (nonatomic, copy) void (^whenAsked)(void);
/// "begun" and "ended" for each background task, and with "ended" whether a wallet
/// was open then.
@property (nonatomic, strong) NSMutableArray *tasks;
/// What iOS calls when the time has run out.
@property (nonatomic, copy) void (^expired)(void);
@end

@implementation INKStandInForIOS
@end

// The task of the first stand-in. Each has a number of its own: a test may end while the
// app still has a task of it to end, and the next stand-in must not count that as its own.
static const UIBackgroundTaskIdentifier kFirstStandInTask = 1000000;
static NSString *const kBegun = @"begun";
static NSString *const kEnded = @"ended";
static NSString *const kEndedWithAWalletOpen = @"ended with a wallet open";

@interface INKViewControllerTests : XCTestCase
@end

/// Scroll views add these by themselves, at any time. They are no part of a layout.
/// Before iOS 13 they were image views.
static BOOL INKIsScrollIndicator(UIView *view) {
    return [view isKindOfClass:[UIImageView class]]
        || [NSStringFromClass([view class]) rangeOfString:@"ScrollIndicator"].location != NSNotFound;
}

@implementation INKViewControllerTests

- (void)setUp {
    [super setUp];
    // Tests of another class may have left a screen that keeps the phone awake. The app
    // does not lock itself meanwhile.
    [INKScreenAwake stopAll];
}

- (void)tearDown {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKCakeConnectedKey];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKLastSyncedTimestampKey];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKBackupUnconfirmedKey];
    [INKScreenAwake stopAll];
    [super tearDown];
}

#pragma mark - Welcome Screen

- (void)testWelcomeScreenHasCreateButton {
    INKWelcomeViewController *vc = [[INKWelcomeViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    BOOL foundCreate = NO;
    for (UIView *subview in vc.view.subviews) {
        if ([subview isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)subview;
            if ([[btn titleForState:UIControlStateNormal] rangeOfString:@"Create"].location != NSNotFound) {
                foundCreate = YES;
            }
        }
    }
    XCTAssertTrue(foundCreate, @"Welcome screen should have a Create button");
}

- (void)testWelcomeScreenHasImportButton {
    INKWelcomeViewController *vc = [[INKWelcomeViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    BOOL foundImport = NO;
    for (UIView *subview in vc.view.subviews) {
        if ([subview isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)subview;
            if ([[btn titleForState:UIControlStateNormal] rangeOfString:@"Import"].location != NSNotFound) {
                foundImport = YES;
            }
        }
    }
    XCTAssertTrue(foundImport, @"Welcome screen should have an Import button");
}

#pragma mark - Main Screen

- (void)testMainScreenIsSignerOnly {
    // Main screen should not show address — Inkan is a signer, not a receiver
    INKMainViewController *vc = [[INKMainViewController alloc] init];
    vc.walletAddress = @"4Az9SB8HKdxhNuHvfXKBbyYnKuFrf5ZhmgGe96YRUm39test";
    [vc loadView];
    [vc viewDidLoad];

    for (UIView *subview in vc.view.subviews) {
        if ([subview isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)subview;
            XCTAssertFalse(lbl.text && [lbl.text rangeOfString:@"4Az9"].location != NSNotFound,
                @"Main screen should not show wallet address");
        }
    }
}

- (void)testMainScreenShowsConnectWhenNotConnected {
    [self checkThatTheMainScreenShowsOnly:@"Connect to Cake Wallet" not:@"Sync with Cake Wallet" whenConnected:NO];
}

/// Both buttons are always there, one of them hidden.
- (void)checkThatTheMainScreenShowsOnly:(NSString *)shown not:(NSString *)hidden whenConnected:(BOOL)connected {
    [[NSUserDefaults standardUserDefaults] setBool:connected forKey:INKCakeConnectedKey];
    INKMainViewController *vc = [[INKMainViewController alloc] init];
    XCTAssertNotNil(vc.view);
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:INKCakeConnectedKey];
    XCTAssertNotNil([self buttonTitled:shown in:vc]);
    XCTAssertNotNil([self buttonTitled:hidden in:vc]);
    XCTAssertFalse([self buttonTitled:shown in:vc].hidden);
    XCTAssertTrue([self buttonTitled:hidden in:vc].hidden);
}

- (void)testMainScreenShowsSyncWhenConnected {
    [self checkThatTheMainScreenShowsOnly:@"Sync with Cake Wallet" not:@"Connect to Cake Wallet" whenConnected:YES];
}

- (void)testMainScreenHasNoReceiveButton {
    INKMainViewController *vc = [[INKMainViewController alloc] init];
    vc.walletAddress = @"4test";
    [vc loadView];
    [vc viewDidLoad];

    for (UIView *subview in vc.view.subviews) {
        if ([subview isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)subview;
            XCTAssertFalse([[btn titleForState:UIControlStateNormal] isEqualToString:@"Receive"],
                @"Main screen is a signer — no Receive button");
        }
    }
}

- (void)testMainScreenHasSignButton {
    INKMainViewController *vc = [[INKMainViewController alloc] init];
    vc.walletAddress = @"4test";
    [vc loadView];
    [vc viewDidLoad];

    BOOL found = NO;
    for (UIView *subview in vc.view.subviews) {
        if ([subview isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)subview;
            if ([[btn titleForState:UIControlStateNormal] rangeOfString:@"Sign"].location != NSNotFound) {
                found = YES;
            }
        }
    }
    XCTAssertTrue(found, @"Main screen should have Sign Transaction button");
}

#pragma mark - Set Passphrase

- (void)testSetPassphraseRejectsEmpty {
    INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
    vc.mnemonic = [@"test mnemonic words" mutableCopy];
    [vc loadView];
    [vc viewDidLoad];

    // Trigger confirm with empty fields — error should appear
    [vc performSelector:@selector(confirmTapped)];

    // Find the error label
    BOOL foundError = NO;
    for (UIView *subview in [self allSubviewsOf:vc.view]) {
        if ([subview isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)subview;
            if (lbl.text && [lbl.text rangeOfString:@"empty"].location != NSNotFound) {
                foundError = YES;
            }
        }
    }
    XCTAssertTrue(foundError, @"Should show error for empty passphrase");
}

#pragma mark - Navigation Flow

- (void)testWelcomeCreatePushesNextScreen {
    INKWelcomeViewController *vc = [[INKWelcomeViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];

    // Find and tap Create button
    for (UIView *sub in vc.view.subviews) {
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            if ([[btn titleForState:UIControlStateNormal] rangeOfString:@"Create"].location != NSNotFound) {
                [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
                break;
            }
        }
    }
    // Should have pushed a new VC
    XCTAssertEqual(nav.viewControllers.count, (NSUInteger)2);
    XCTAssertEqual([nav.viewControllers.lastObject class], [INKCreateWalletViewController class]);
}

#pragma mark - Passphrase Validation

- (void)testSetPassphraseRejectsMismatch {
    INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
    vc.mnemonic = [@"test words" mutableCopy];
    [vc loadView];
    [vc viewDidLoad];

    // Find the text fields and set mismatched values
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextField class]]) {
            UITextField *field = (UITextField *)sub;
            if (field.secureTextEntry) {
                if ([field.attributedPlaceholder.string rangeOfString:@"Enter"].location != NSNotFound) {
                    field.text = @"password1";
                } else {
                    field.text = @"password2";
                }
            }
        }
    }

    [vc performSelector:@selector(confirmTapped)];

    BOOL foundMismatchError = NO;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            if (lbl.text && [lbl.text rangeOfString:@"match"].location != NSNotFound) {
                foundMismatchError = YES;
            }
        }
    }
    XCTAssertTrue(foundMismatchError, @"Should show mismatch error");
}

#pragma mark - Address Display

- (void)testMainScreenHasNoAddressQR {
    INKMainViewController *vc = [[INKMainViewController alloc] init];
    vc.walletAddress = @"4test";
    XCTAssertNotNil(vc.view);
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub.superview isKindOfClass:[UIButton class]]) continue; // what UIKit draws a button with
        XCTAssertFalse([sub isKindOfClass:[UIImageView class]], @"Main screen is a signer, so no address QR");
        XCTAssertFalse([sub isKindOfClass:[INKAnimatedQRView class]]);
    }
}

#pragma mark - View Key Export QR Format

/// The pairing screen of a newly created wallet, once it shows its QR code.
- (INKExportViewKeyViewController *)pairingScreenForANewWallet {
    INKExportViewKeyViewController *vc = [[INKExportViewKeyViewController alloc] init];
    vc.wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];
    XCTAssertNotNil([self pairingPayloadIn:vc]);
    return vc;
}

- (void)testExportViewKeyQRContainsInkanJSON {
    INKExportViewKeyViewController *vc = [self pairingScreenForANewWallet];
    NSDictionary *payload = [self pairingPayloadIn:vc];
    XCTAssertEqualObjects(payload[@"primaryAddress"], vc.wallet.primaryAddress);
    XCTAssertEqualObjects(payload[@"privateViewKey"], vc.wallet.secretViewKey);
    XCTAssertNotNil([self labelIn:vc containing:@"In Cake Wallet:\n"
        "1. Tap the wallet icon at the bottom\n"
        "2. Tap 'Restore Wallet'\n"
        "3. Select 'Cupcake App'\n"
        "4. Scan this QR code"], @"Should show Cupcake App instructions");
}

#pragma mark - Theme

- (void)testDarkThemeBackgroundColor {
    UIColor *bg = [INKTheme backgroundColor];
    CGFloat r, g, b, a;
    [bg getRed:&r green:&g blue:&b alpha:&a];
    // #1a1a1a = 26/255 ≈ 0.102
    XCTAssertEqualWithAccuracy(r, 0.102, 0.01);
    XCTAssertEqualWithAccuracy(g, 0.102, 0.01);
    XCTAssertEqualWithAccuracy(b, 0.102, 0.01);
}

- (void)testAccentColorIsOrange {
    UIColor *accent = [INKTheme accentColor];
    CGFloat r, g, b, a;
    [accent getRed:&r green:&g blue:&b alpha:&a];
    // #ff6600 = 1.0, 0.4, 0.0
    XCTAssertEqualWithAccuracy(r, 1.0, 0.01);
    XCTAssertEqualWithAccuracy(g, 0.4, 0.01);
    XCTAssertEqualWithAccuracy(b, 0.0, 0.01);
}

- (void)testAllScreensUseDarkBackground {
    NSArray *vcs = @[
        [[INKWelcomeViewController alloc] init],
        [[INKUnlockViewController alloc] init],
        [[INKSettingsViewController alloc] init],
        [[INKSyncMenuViewController alloc] init],
    ];
    for (UIViewController *vc in vcs) {
        [vc loadView];
        [vc viewDidLoad];
        CGFloat r, g, b, a;
        [vc.view.backgroundColor getRed:&r green:&g blue:&b alpha:&a];
        XCTAssertEqualWithAccuracy(r, 0.102, 0.02,
            @"%@ should use dark background", NSStringFromClass([vc class]));
    }
}

#pragma mark - Keyboard Handling

- (void)testSetPassphraseHasScrollView {
    INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
    vc.mnemonic = [@"test" mutableCopy];
    [vc loadView];
    [vc viewDidLoad];

    BOOL hasScroll = NO;
    for (UIView *sub in vc.view.subviews) {
        if ([sub isKindOfClass:[UIScrollView class]]) {
            hasScroll = YES;
        }
    }
    XCTAssertTrue(hasScroll, @"SetPassphrase should have UIScrollView for keyboard handling");
}

- (void)testUnlockHasScrollView {
    INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    BOOL hasScroll = NO;
    for (UIView *sub in vc.view.subviews) {
        if ([sub isKindOfClass:[UIScrollView class]]) {
            hasScroll = YES;
        }
    }
    XCTAssertTrue(hasScroll, @"Unlock should have UIScrollView for keyboard handling");
}

#pragma mark - Settings

- (void)testSettingsHasFiveRows {
    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    UITableView *table = nil;
    if ([vc.view isKindOfClass:[UITableView class]]) {
        table = (UITableView *)vc.view;
    } else if ([vc.view.subviews.firstObject isKindOfClass:[UITableView class]]) {
        table = (UITableView *)vc.view.subviews.firstObject;
    }
    XCTAssertNotNil(table, @"Settings view should contain a UITableView");
    if (table) {
        NSInteger rows = [table.dataSource tableView:table numberOfRowsInSection:0];
        XCTAssertEqual(rows, 5, @"Settings should have 5 rows");
    }
}

#pragma mark - Import Mnemonic Flow

- (void)testImportMnemonicHasScrollViewForKeyboardHandling {
    INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    // The text view and import button must be inside a dedicated scroll view
    // (not just the UITextView which is itself a UIScrollView subclass)
    // so that keyboard inset adjustments can scroll the button into view.
    BOOL hasScrollView = NO;
    for (UIView *sub in vc.view.subviews) {
        if ([sub isKindOfClass:[UIScrollView class]] && ![sub isKindOfClass:[UITextView class]]) {
            hasScrollView = YES;
        }
    }
    XCTAssertTrue(hasScrollView, @"ImportMnemonic should have a dedicated UIScrollView for keyboard handling");
}

- (void)testImportMnemonicRejectsTooFewWords {
    // A Monero seed is exactly 25 words: 3 words, and a 24-word BIP-39 phrase,
    // are both refused at the word-count check.
    NSString *twentyFour = [[@[@"abandon", @"abandon", @"abandon", @"abandon",
        @"abandon", @"abandon", @"abandon", @"abandon", @"abandon", @"abandon",
        @"abandon", @"abandon", @"abandon", @"abandon", @"abandon", @"abandon",
        @"abandon", @"abandon", @"abandon", @"abandon", @"abandon", @"abandon",
        @"abandon"] arrayByAddingObject:@"art"] componentsJoinedByString:@" "];
    for (NSString *input in @[@"abandon abandon abandon", twentyFour]) {
        INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        [vc loadView];
        [vc viewDidLoad];

        [self enterMnemonic:input height:@"3123456" andTapImportOn:vc];

        // Should show error, not push
        XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1,
            @"Should not push when word count is wrong");

        BOOL foundError = NO;
        for (UIView *sub in [self allSubviewsOf:vc.view]) {
            if ([sub isKindOfClass:[UILabel class]]) {
                UILabel *lbl = (UILabel *)sub;
                if (!lbl.hidden && lbl.text &&
                    [lbl.text rangeOfString:@"Expected 25 words"].location != NSNotFound) {
                    foundError = YES;
                }
            }
        }
        XCTAssertTrue(foundError, @"Should show error about needing 25 words for %lu words",
            (unsigned long)[input componentsSeparatedByString:@" "].count);
    }
}

/// Enters `text` into the import screen's text view and `height` into its
/// height field, and taps Import.
- (void)enterMnemonic:(NSString *)text height:(NSString *)height
       andTapImportOn:(INKImportMnemonicViewController *)vc {
    [self restoreHeightFieldOf:vc].text = height;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextView class]]) {
            ((UITextView *)sub).text = text;
            break;
        }
    }
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            NSString *title = [btn titleForState:UIControlStateNormal];
            if (title && [title rangeOfString:@"Import"].location != NSNotFound) {
                [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
                break;
            }
        }
    }
}

/// The import screen derives keys on a background NSThread and finishes on
/// the main queue by re-enabling the text view, whether the seed was valid or
/// not. Returns NO if that does not happen within the timeout.
- (BOOL)waitForImportDerivation:(INKImportMnemonicViewController *)vc {
    UITextView *textView = nil;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextView class]]) {
            textView = (UITextView *)sub;
            break;
        }
    }
    return [self waitUntil:^BOOL{
        return textView.editable;
    } timeout:30.0];
}

- (void)testImportMnemonicAccepts25WordsAndPushesPassphrase {
    INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];

    [self enterMnemonic:kINKTestValidSeed height:@"3123456" andTapImportOn:vc];

    // Should push to SetPassphraseViewController once the keys are derived
    XCTAssertTrue([self waitUntil:^BOOL{
        return nav.viewControllers.count == 2;
    } timeout:30.0], @"Should push passphrase screen after a valid seed");
    UIViewController *pushed = nav.viewControllers.lastObject;
    XCTAssertTrue([pushed isKindOfClass:[INKSetPassphraseViewController class]],
        @"Should push INKSetPassphraseViewController, got %@",
        NSStringFromClass([pushed class]));
    if (![pushed isKindOfClass:[INKSetPassphraseViewController class]]) return;

    // Verify isImporting is set
    INKSetPassphraseViewController *passVC = (INKSetPassphraseViewController *)pushed;
    XCTAssertTrue(passVC.isImporting, @"isImporting should be YES for import flow");
    XCTAssertEqualObjects(passVC.mnemonic, kINKTestValidSeed,
        @"Mnemonic should be passed through");
    XCTAssertEqual(passVC.restoreHeight, (uint64_t)3123456,
        @"Restore height should be passed through");
}

// Review focus 2: 25 words that fail the Monero checksum must leave the user
// on the import screen with an error, and nothing may be saved.
- (void)testImportMnemonicRejectsInvalidSeedWords {
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"test_import_bad_%@", [[NSUUID UUID] UUIDString]]];
    INKWalletStore *tmpStore = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    INKAppDelegate *appDelegate = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    INKWalletStore *originalStore = appDelegate.walletStore;
    appDelegate.walletStore = tmpStore;

    INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];

    [self enterMnemonic:kINKTestBadChecksumSeed height:@"3123456" andTapImportOn:vc];
    XCTAssertTrue([self waitForImportDerivation:vc],
        @"Background key derivation did not finish");

    XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1,
        @"An invalid seed must not leave the import screen");
    XCTAssertEqual(nav.topViewController, vc, @"The import screen must stay on top");

    NSString *errorText = nil;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            if (!lbl.hidden && [lbl.textColor isEqual:[INKTheme invalidWordColor]] &&
                lbl.text.length > 0) {
                errorText = lbl.text;
            }
        }
    }
    XCTAssertNotNil(errorText, @"An error label must be visible on the import screen");
    XCTAssertTrue([errorText rangeOfString:@"words, found"].location == NSNotFound,
        @"The error must come from the seed check, not the word count: %@", errorText);
    XCTAssertTrue([errorText rangeOfString:@"Invalid mnemonic"].length > 0, @"%@", errorText);
    XCTAssertFalse([tmpStore walletExists], @"Nothing may be saved for an invalid seed");

    appDelegate.walletStore = originalStore;
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

// The directory for wallet files cannot be made (see
// blockOldWalletDirectory). The import does not need it.
- (void)testImportWorksWhenTheOldWalletDirectoryCannotBeMade {
    if (![self blockOldWalletDirectory]) return;
    INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];

    [self enterMnemonic:kINKTestValidSeed height:@"3123456" andTapImportOn:vc];

    XCTAssertTrue([self waitUntil:^BOOL{
        return nav.viewControllers.count == 2;
    } timeout:30.0], @"%@", [self visibleErrorLabelIn:vc].text);
    XCTAssertTrue([nav.topViewController isKindOfClass:[INKSetPassphraseViewController class]]);
}

/// Opening a wallet writes nothing, so a full disk is never the reason.
- (void)assertImportErrorDoesNotSendTheUserToFreeSpaceAndFits:(UILabel *)errorLabel {
    XCTAssertTrue([errorLabel.text rangeOfString:@"space"].location == NSNotFound, @"%@", errorLabel.text);
    XCTAssertTrue([errorLabel.text rangeOfString:@"Try again, or restart Inkan"].length > 0,
        @"%@", errorLabel.text);
    // 280pt wide on the phone: 320pt less a 20pt margin on each side.
    XCTAssertLessThanOrEqual(
        [errorLabel sizeThatFits:CGSizeMake(kIPhone4Width - 40.0, CGFLOAT_MAX)].height,
        errorLabel.bounds.size.height,
        @"The error must fit its label on an iPhone 4: %@", errorLabel.text);
}

/// Until the test ends, monero_c reports a failure of its own for every wallet
/// it could open. What it says about a seed that it refuses stays as it is.
- (void)makeMoneroFailToOpen {
    Method method = class_getInstanceMethod(NSClassFromString(@"INKMoneroHandle"), NSSelectorFromString(@"setOpenStatus:"));
    XCTAssertTrue(method != NULL);
    __block IMP original = NULL;
    IMP failing = imp_implementationWithBlock(^(id handle, int status) {
        ((void (*)(id, SEL, int))original)(handle, NSSelectorFromString(@"setOpenStatus:"),
            status == 0 ? 2 /* Monero::Wallet::Status_Critical */ : status);
    });
    original = method_getImplementation(method);
    method_setImplementation(method, failing);
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];
}

// A valid seed must not be called invalid when monero_c fails for another
// reason: the user would conclude that the seed backup is wrong. An invalid
// seed is still called invalid then.
- (void)testImportBlamesTheSeedOnlyWhenMoneroRefusesIt {
    [self makeMoneroFailToOpen];

    for (NSString *seed in @[kINKTestValidSeed, kINKTestBadChecksumSeed]) {
        INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        [vc loadView];
        [vc viewDidLoad];
        [self enterMnemonic:seed height:@"3123456" andTapImportOn:vc];
        XCTAssertTrue([self waitForImportDerivation:vc]);
        XCTAssertEqual(nav.topViewController, vc);

        UILabel *errorLabel = [self visibleErrorLabelIn:vc];
        BOOL calledInvalid = [errorLabel.text rangeOfString:@"Invalid mnemonic"].location != NSNotFound;
        if (seed == kINKTestBadChecksumSeed) {
            XCTAssertTrue(calledInvalid, @"%@", errorLabel.text);
        } else {
            XCTAssertFalse(calledInvalid, @"%@", errorLabel.text);
            XCTAssertTrue([errorLabel.text hasPrefix:@"Could not open the wallet."], @"%@", errorLabel.text);
            [self assertImportErrorDoesNotSendTheUserToFreeSpaceAndFits:errorLabel];
        }
    }
}

- (void)testFullImportFlowSavesWallet {
    // Use a temporary directory for test isolation — avoids writing to
    // the real Documents directory and contaminating other test runs.
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"test_import_%@", [[NSUUID UUID] UUIDString]]];
    INKWalletStore *tmpStore = [[INKWalletStore alloc] initWithDirectory:tmpDir];

    // Swap the app delegate's wallet store so confirmTapped writes to tmpDir
    INKAppDelegate *appDelegate = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    INKWalletStore *originalStore = appDelegate.walletStore;
    appDelegate.walletStore = tmpStore;

    // Set up the passphrase screen as if we came from import
    INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
    vc.mnemonic = [@"abandon abandon abandon abandon abandon abandon abandon abandon "
        @"abandon abandon abandon abandon abandon abandon abandon abandon "
        @"abandon abandon abandon abandon abandon abandon abandon abandon about" mutableCopy];
    vc.isImporting = YES;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];

    // Enter matching passphrases in both fields
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextField class]]) {
            UITextField *field = (UITextField *)sub;
            if (field.secureTextEntry) {
                field.text = @"testpass123";
            }
        }
    }

    // Tap "Set Passphrase"
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            NSString *title = [btn titleForState:UIControlStateNormal];
            if (title && [title rangeOfString:@"Set Passphrase"].location != NSNotFound) {
                [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
                break;
            }
        }
    }

    // Saving runs on a background thread
    XCTAssertTrue([self waitUntil:^BOOL{ return nav.viewControllers.lastObject != vc; } timeout:30.0]);

    // After import, should navigate to unlock screen (not a placeholder)
    UIViewController *topVC = nav.viewControllers.lastObject;
    XCTAssertTrue([topVC isKindOfClass:[INKUnlockViewController class]],
        @"After import, should navigate to INKUnlockViewController. Got: %@",
        NSStringFromClass([topVC class]));

    // Verify wallet file was saved to the isolated temp directory
    NSString *walletPath = [tmpDir stringByAppendingPathComponent:@"wallet.enc"];
    BOOL walletExists = [[NSFileManager defaultManager] fileExistsAtPath:walletPath];
    XCTAssertTrue(walletExists, @"wallet.enc should exist after import");

    // Verify the saved wallet can be loaded back with the same passphrase
    NSString *loaded = [tmpStore loadMnemonicWithPassphrase:@"testpass123"];
    XCTAssertNotNil(loaded, @"Should be able to load mnemonic with correct passphrase");
    XCTAssertTrue([loaded rangeOfString:@"abandon"].length > 0,
        @"Loaded mnemonic should contain the original words");

    // Verify wrong passphrase fails
    NSString *wrong = [tmpStore loadMnemonicWithPassphrase:@"wrongpass"];
    XCTAssertNil(wrong, @"Wrong passphrase should not load mnemonic");

    // Restore original store and clean up temp directory
    appDelegate.walletStore = originalStore;
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

#pragma mark - Create Wallet Flow

- (void)testCreateWalletFlowPushesToSetPassphrase {
    // Welcome → createTapped pushes INKCreateWalletViewController
    INKWelcomeViewController *welcome = [[INKWelcomeViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:welcome];
    [welcome loadView];
    [welcome viewDidLoad];

    // Find and tap Create button
    for (UIView *sub in welcome.view.subviews) {
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            NSString *title = [btn titleForState:UIControlStateNormal];
            if (title && [title rangeOfString:@"Create"].location != NSNotFound) {
                [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
                break;
            }
        }
    }

    // Should have pushed INKCreateWalletViewController
    XCTAssertEqual(nav.viewControllers.count, (NSUInteger)2,
        @"Tapping Create should push a new view controller");
    UIViewController *pushed = nav.viewControllers.lastObject;
    XCTAssertTrue([pushed isKindOfClass:[INKCreateWalletViewController class]],
        @"Should push INKCreateWalletViewController, got %@",
        NSStringFromClass([pushed class]));

    // INKCreateWalletViewController generates a wallet on a 4MB thread
    // (requires monero_c), so we cannot test the full chain to
    // INKSetPassphraseViewController here. Verify the intermediate VC
    // has a spinner and status label indicating generation is in progress.
    INKCreateWalletViewController *createVC = (INKCreateWalletViewController *)pushed;
    [createVC loadView];
    [createVC viewDidLoad];

    BOOL hasSpinner = NO;
    BOOL hasStatusLabel = NO;
    for (UIView *sub in [self allSubviewsOf:createVC.view]) {
        if ([sub isKindOfClass:[UIActivityIndicatorView class]]) {
            hasSpinner = YES;
        }
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            if (lbl.text && [lbl.text rangeOfString:@"Generating"].location != NSNotFound) {
                hasStatusLabel = YES;
            }
        }
    }
    XCTAssertTrue(hasSpinner, @"CreateWallet screen should have a spinner");
    XCTAssertTrue(hasStatusLabel, @"CreateWallet screen should show 'Generating wallet' status");
}

// The same for a new wallet (see blockOldWalletDirectory).
- (void)testCreateWalletWorksWhenTheOldWalletDirectoryCannotBeMade {
    if (![self blockOldWalletDirectory]) return;
    INKCreateWalletViewController *vc = [[INKCreateWalletViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];

    // What viewDidAppear: schedules: it starts the 4MB thread that creates
    // the wallet, which reports back on the main queue.
    [vc finishGeneration];

    XCTAssertTrue([self waitUntil:^BOOL{
        return nav.viewControllers.count == 2;
    } timeout:30.0], @"%@", [[vc valueForKey:@"statusLabel"] text]);
    XCTAssertTrue([nav.topViewController isKindOfClass:[INKSetPassphraseViewController class]]);
}

- (void)testCreateWalletSaysWhenItFails {
    [self makeMoneroFailToOpen];
    INKCreateWalletViewController *vc = [[INKCreateWalletViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];
    UILabel *status = [vc valueForKey:@"statusLabel"];
    XCTAssertTrue([status.text hasPrefix:@"Generating"], @"Precondition");

    [vc finishGeneration];

    XCTAssertTrue([self waitUntil:^BOOL{
        return ![status.text hasPrefix:@"Generating"];
    } timeout:30.0], @"Background wallet generation did not finish");
    XCTAssertEqualObjects(status.text, @"Error: wallet generation failed");
    XCTAssertEqualObjects(status.textColor, [INKTheme dangerColor]);
    XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1,
        @"Without a wallet the create screen must stay on top");
    // The label is a single line across the phone's 320pt screen.
    XCTAssertLessThanOrEqual(
        [status sizeThatFits:CGSizeMake(CGFLOAT_MAX, 30.0)].width, kIPhone4Width);
}

#pragma mark - Unlock Flow

- (void)testUnlockScreenHasPassphraseFieldAndButton {
    INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    BOOL hasSecureField = NO;
    BOOL hasUnlockButton = NO;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextField class]]) {
            UITextField *field = (UITextField *)sub;
            if (field.secureTextEntry) {
                hasSecureField = YES;
            }
        }
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            NSString *title = [btn titleForState:UIControlStateNormal];
            if (title && [title rangeOfString:@"Unlock"].location != NSNotFound) {
                hasUnlockButton = YES;
            }
        }
    }
    XCTAssertTrue(hasSecureField, @"Unlock screen should have a secure text field for passphrase");
    XCTAssertTrue(hasUnlockButton, @"Unlock screen should have an Unlock button");
}

#pragma mark - Wipe Wallet

- (void)testWipeWalletViaAlertDelegateNavigatesToWelcome {
    // Use a UUID-based temp directory for test isolation — avoids writing to
    // the real Documents directory and leaving leftover wallet.enc on failure.
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"test_wipe_alert_%@", [[NSUUID UUID] UUIDString]]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    [store saveMnemonic:@"test mnemonic" withPassphrase:@"pass"];
    XCTAssertTrue([store walletExists], @"Precondition: wallet should exist");

    // Set up nav stack: Unlock → Main → Settings
    INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
    INKMainViewController *main = [[INKMainViewController alloc] init];
    INKSettingsViewController *settings = [[INKSettingsViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:unlock];
    nav.viewControllers = @[unlock, main, settings];

    [settings loadView];
    [settings viewDidLoad];

    // Inject the temp wallet store so performWipe wipes the isolated directory
    [settings setValue:store forKey:@"walletStore"];

    // Simulate the wipe flow through the alert delegate path.
    // On device, this crashes with infinite recursion in objc_release when
    // performWipe replaces the nav stack from inside UIKit's alert callback.
    // The test can't reproduce the crash (no real UIKit alert stack) but
    // verifies the navigation and cleanup are correct.
    // Tag 300 = wipe confirmation, button index 1 = "Wipe".
    UIAlertView *fakeAlert = [[UIAlertView alloc]
        initWithTitle:@"Wipe Wallet" message:@""
             delegate:settings cancelButtonTitle:@"Cancel"
    otherButtonTitles:@"Wipe", nil];
    fakeAlert.tag = 300;
    id<UIAlertViewDelegate> delegate = (id<UIAlertViewDelegate>)settings;
    [delegate alertView:fakeAlert clickedButtonAtIndex:1];

    // Spin run loop for deferred navigation
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];

    // Should navigate to welcome screen
    UIViewController *topVC = nav.viewControllers.lastObject;
    XCTAssertTrue([topVC isKindOfClass:[INKWelcomeViewController class]],
        @"After wipe, should show WelcomeViewController. Got: %@",
        NSStringFromClass([topVC class]));

    // Wallet should be deleted
    XCTAssertFalse([store walletExists], @"Wallet should not exist after wipe");

    // Clean up temp directory
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

- (void)testBundleIdentifierIsPhrontizoInkan {
    XCTAssertEqualObjects([[NSBundle mainBundle] bundleIdentifier], @"com.phrontizo.inkan");
}

- (void)testAnUndecryptableGuardFileKeepsTheWalletAndCausesADelay {
    // The phone may have written the counter badly. Whoever damages it on purpose
    // could as well delete it, so there is nothing to gain from a wipe.
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"test_undecryptable_guard_%@", [[NSUUID UUID] UUIDString]]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    [store saveMnemonic:@"test mnemonic" withPassphrase:@"pass"];
    XCTAssertTrue([store walletExists], @"Precondition: wallet should exist");

    uint8_t bytes[128];
    XCTAssertEqual(SecRandomCopyBytes(kSecRandomDefault, sizeof(bytes), bytes), 0);
    [[self storedGuardOf:store] reset];
    [[NSData dataWithBytes:bytes length:sizeof(bytes)] writeToFile:[store guardPath] atomically:YES];

    INKAppDelegate *appDelegate = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    INKWalletStore *originalStore = appDelegate.walletStore;
    appDelegate.walletStore = store;

    INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
    XCTAssertNoThrow([vc view], @"Loading the unlock screen over a damaged guard must not throw");

    appDelegate.walletStore = originalStore;

    XCTAssertEqualObjects([store loadMnemonicWithPassphrase:@"pass"], @"test mnemonic");
    UILabel *warning = [vc valueForKey:@"warningLabel"];
    XCTAssertFalse(warning.hidden);
    XCTAssertEqualObjects(warning.text,
        @"The count of wrong passphrases is lost. Wait an hour. Your wallet is unchanged.");
    XCTAssertFalse([[vc valueForKey:@"unlockButton"] isEnabled]);
    XCTAssertGreaterThan([(INKBruteForceGuard *)[vc valueForKey:@"guard"] remainingDelaySeconds], 3500.0);

    [store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

#pragma mark - Settings Rows

- (void)testSettingsHasChangePassphraseRow {
    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    UITableView *table = nil;
    if ([vc.view isKindOfClass:[UITableView class]]) {
        table = (UITableView *)vc.view;
    } else if ([vc.view.subviews.firstObject isKindOfClass:[UITableView class]]) {
        table = (UITableView *)vc.view.subviews.firstObject;
    }
    XCTAssertNotNil(table, @"Settings should have a table view");

    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:3 inSection:0];
    UITableViewCell *cell = [table.dataSource tableView:table cellForRowAtIndexPath:indexPath];
    XCTAssertNotNil(cell, @"Should have a cell at row 3");
    XCTAssertTrue([cell.textLabel.text rangeOfString:@"Change Passphrase"].length > 0,
        @"Row 3 should be 'Change Passphrase', got '%@'", cell.textLabel.text);
}

- (void)testSettingsHasViewMnemonicRow {
    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    UITableView *table = nil;
    if ([vc.view isKindOfClass:[UITableView class]]) {
        table = (UITableView *)vc.view;
    } else if ([vc.view.subviews.firstObject isKindOfClass:[UITableView class]]) {
        table = (UITableView *)vc.view.subviews.firstObject;
    }
    XCTAssertNotNil(table, @"Settings should have a table view");

    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:1 inSection:0];
    UITableViewCell *cell = [table.dataSource tableView:table cellForRowAtIndexPath:indexPath];
    XCTAssertNotNil(cell, @"Should have a cell at row 1");
    XCTAssertTrue([cell.textLabel.text rangeOfString:@"View Mnemonic Seed"].length > 0,
        @"Row 1 should be 'View Mnemonic Seed', got '%@'", cell.textLabel.text);
}

#pragma mark - Export View Key

- (void)testExportViewKeyLabelIncludesTime {
    // Capture HHMM before and after loading the view to handle minute-boundary rolls
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"HHmm";
    NSString *hhmmBefore = [fmt stringFromDate:[NSDate date]];

    INKExportViewKeyViewController *vc = [self pairingScreenForANewWallet];

    NSString *hhmmAfter = [fmt stringFromDate:[NSDate date]];

    // The wallet label in the QR JSON should include time as HHMM (no colon — Cake Wallet forbids it)
    // Label format: Inkan_YYYYMMDD_HHMM
    NSString *label = [self pairingPayloadIn:vc][@"label"];
    XCTAssertTrue([label hasSuffix:[@"_" stringByAppendingString:hhmmBefore]] ||
                  [label hasSuffix:[@"_" stringByAppendingString:hhmmAfter]],
        @"QR label should end with the time as HHMM, e.g. 'Inkan_20260318_1748': %@", label);
}

- (void)testExportViewKeyShowsQRAndInstructions {
    INKExportViewKeyViewController *vc = [self pairingScreenForANewWallet];

    BOOL hasImageView = NO;
    BOOL hasInstructions = NO;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UIImageView class]]) {
            hasImageView = YES;
        }
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            if (lbl.text && [lbl.text rangeOfString:@"Cake Wallet"].location != NSNotFound) {
                hasInstructions = YES;
            }
        }
    }
    XCTAssertTrue(hasImageView, @"Export View Key should have a UIImageView for the QR code");
    XCTAssertTrue(hasInstructions, @"Export View Key should have instructions mentioning Cake Wallet");
}

#pragma mark - Reject Transaction Navigation

- (void)testRejectTransactionPopsToMain {
    // Nav stack: Unlock → Main → Scan → Review
    INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
    INKMainViewController *main = [[INKMainViewController alloc] init];
    INKScanTransactionViewController *scan = [[INKScanTransactionViewController alloc] init];
    INKReviewTransactionViewController *review = [[INKReviewTransactionViewController alloc] init];
    review.urPayload = @"test";
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:unlock];
    nav.viewControllers = @[unlock, main, scan, review];

    [review loadView];
    [review viewDidLoad];

    // Find and tap Reject button
    for (UIView *sub in [self allSubviewsOf:review.view]) {
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            NSString *title = [btn titleForState:UIControlStateNormal];
            if (title && [title rangeOfString:@"Reject"].location != NSNotFound) {
                [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
                break;
            }
        }
    }

    // Spin run loop to let animated pop complete
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];

    // Should land on main screen, not unlock screen
    UIViewController *topVC = nav.viewControllers.lastObject;
    XCTAssertTrue([topVC isKindOfClass:[INKMainViewController class]],
        @"Reject should pop to Main, not Unlock. Got: %@",
        NSStringFromClass([topVC class]));
}

#pragma mark - Navigation (post-action destinations)

- (void)testBroadcastDonePopsToMainNotRoot {
    // Nav stack: Unlock → Main → Scan → Review → Broadcast
    INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
    INKMainViewController *main = [[INKMainViewController alloc] init];
    INKScanTransactionViewController *scan = [[INKScanTransactionViewController alloc] init];
    INKReviewTransactionViewController *review = [[INKReviewTransactionViewController alloc] init];
    INKBroadcastViewController *broadcast = [[INKBroadcastViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:unlock];
    // Set the stack directly (animated pushes don't complete in tests)
    nav.viewControllers = @[unlock, main, scan, review, broadcast];

    [broadcast loadView];
    [broadcast viewDidLoad];

    // Tap Done
    for (UIView *sub in [self allSubviewsOf:broadcast.view]) {
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            NSString *title = [btn titleForState:UIControlStateNormal];
            if (title && [title rangeOfString:@"Done"].location != NSNotFound) {
                [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
                break;
            }
        }
    }

    // Spin run loop to let animated pop complete
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];

    // Should land on main screen, not unlock screen
    UIViewController *topVC = nav.viewControllers.lastObject;
    XCTAssertTrue([topVC isKindOfClass:[INKMainViewController class]],
        @"Done on broadcast should pop to Main, not Unlock. Got: %@",
        NSStringFromClass([topVC class]));
}

#pragma mark - QR Scanner

- (void)testScanTransactionHasChildScanner {
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    BOOL hasScanner = NO;
    for (UIViewController *child in vc.childViewControllers) {
        if ([child isKindOfClass:[INKQRScannerController class]]) {
            hasScanner = YES;
            INKQRScannerController *scanner = (INKQRScannerController *)child;
            XCTAssertNotNil(scanner.delegate, @"Scanner delegate should be set");
        }
    }
    XCTAssertTrue(hasScanner, @"Scan screen should have QR scanner as child VC");
}

- (void)testScannerCompletionIsDeferred {
    // Verify that scannerDidCompleteURPayload defers to next run loop
    // (calling it synchronously during AVFoundation callback caused crashes)
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];

    // Call the delegate method via protocol cast
    id<INKQRScannerDelegate> delegate = (id<INKQRScannerDelegate>)vc;
    NSUInteger vcCountBefore = nav.viewControllers.count;
    [delegate scannerDidCompleteURPayload:@"ur:xmr-txunsigned/1-1/test"];
    NSUInteger vcCountAfter = nav.viewControllers.count;

    XCTAssertEqual(vcCountBefore, vcCountAfter,
        @"scannerDidCompleteURPayload must defer navigation, not push synchronously");
}

- (void)testScanTransactionHasInstructionLabel {
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    BOOL hasInstruction = NO;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            if (lbl.text && [lbl.text rangeOfString:@"Scan"].location != NSNotFound) {
                hasInstruction = YES;
            }
        }
    }
    XCTAssertTrue(hasInstruction, @"Scan screen should have instruction label");
}

- (void)testSignTransactionInitialStateHasScannerAndInstruction {
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    BOOL hasScanner = NO;
    for (UIViewController *child in vc.childViewControllers) {
        if ([child isKindOfClass:[INKQRScannerController class]]) {
            hasScanner = YES;
        }
    }
    XCTAssertTrue(hasScanner, @"Should have QR scanner as child VC");

    BOOL foundInstruction = NO;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            if (lbl.text && [lbl.text rangeOfString:@"first scan Outputs (all) from Cake Wallet"].location != NSNotFound) {
                foundInstruction = YES;
            }
        }
    }
    XCTAssertTrue(foundInstruction, @"After an unlock the outputs come first");
}

- (void)testSignTransactionUnsignedTXPushesReview {
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    XCTAssertNotNil(vc.view);
    [(id<INKQRScannerDelegate>)vc scannerDidCompleteURPayload:@"ur:xmr-txunsigned/1-1/testdata"];
    XCTAssertTrue([self waitUntil:^BOOL{ return nav.viewControllers.count == 2; } timeout:5.0]);
    INKReviewTransactionViewController *review = nav.viewControllers.lastObject;
    XCTAssertEqual([review class], [INKReviewTransactionViewController class]);
    XCTAssertEqualObjects(review.urPayload, @"ur:xmr-txunsigned/1-1/testdata");
}

- (void)testSignTransactionOutputsPayloadShowsActivityIndicator {
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    XCTAssertNotNil(vc.view);
    BOOL (^spins)(void) = ^BOOL{
        for (UIView *sub in [self allSubviewsOf:vc.view]) {
            if ([sub isKindOfClass:[UIActivityIndicatorView class]] && !sub.hidden) {
                return [(UIActivityIndicatorView *)sub isAnimating];
            }
        }
        return NO;
    };
    XCTAssertFalse(spins());
    [(id<INKQRScannerDelegate>)vc scannerDidCompleteURPayload:@"ur:xmr-output/1-1/testdata"];
    __block BOOL looked = NO, spun = NO;
    // Runs right after the screen has started the import, and before the import can end.
    dispatch_async(dispatch_get_main_queue(), ^{ spun = spins(); looked = YES; });
    XCTAssertTrue([self waitUntil:^BOOL{ return looked; } timeout:5.0]);
    XCTAssertTrue(spun, @"Should spin while it imports");
    XCTAssertTrue([self waitUntil:^BOOL{ return !spins(); } timeout:5.0]);
}

- (void)testSignTransactionHasAnimatedQRView {
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    BOOL hasQRView = NO;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:NSClassFromString(@"INKAnimatedQRView")]) {
            hasQRView = YES;
        }
    }
    XCTAssertTrue(hasQRView, @"Should have INKAnimatedQRView for key images display");
}

- (void)testSignTransactionHasContinueButton {
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    BOOL hasContinue = NO;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            NSString *title = [btn titleForState:UIControlStateNormal];
            if (title && [title rangeOfString:@"Continue"].location != NSNotFound) {
                hasContinue = YES;
                XCTAssertTrue(btn.hidden, @"Continue button should be hidden initially");
            }
        }
    }
    XCTAssertTrue(hasContinue, @"Should have Continue button for key images step");
}

- (void)testSignTransactionUnrecognisedQRShowsError {
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];

    id<INKQRScannerDelegate> delegate = (id<INKQRScannerDelegate>)vc;
    [delegate scannerDidCompleteURPayload:@"ur:unknown-type/1-1/garbage"];

    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];

    BOOL foundError = NO;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            if (lbl.text && [lbl.text rangeOfString:@"Unrecognised"].location != NSNotFound) {
                foundError = YES;
            }
        }
    }
    XCTAssertTrue(foundError, @"Unrecognised QR should show error in instruction label");
}

#pragma mark - Layout Validation (iPhone 4)

/// Simulate iPhone 4 screen and check no interactive elements are clipped
- (void)assertLayoutFitsIPhone4:(UIViewController *)vc name:(NSString *)name {
    // Simulate iPhone 4 bounds
    vc.view.frame = CGRectMake(0, 0, kIPhone4Width, kIPhone4Height);
    [vc.view layoutIfNeeded];

    CGFloat visibleBottom = kIPhone4Height - kNavBarHeight - kStatusBarHeight;

    for (UIView *subview in [self allSubviewsOf:vc.view]) {
        if (subview.hidden || subview.alpha < 0.01) continue;

        // Convert frame to the VC's view coordinate space
        CGRect frameInView = [subview.superview convertRect:subview.frame toView:vc.view];

        // Check buttons and text fields are fully visible
        if ([subview isKindOfClass:[UIButton class]] ||
            [subview isKindOfClass:[UITextField class]]) {
            XCTAssertLessThanOrEqual(CGRectGetMaxY(frameInView), visibleBottom,
                @"%@: %@ at y=%.0f+%.0f=%.0f exceeds visible bottom %.0f",
                name, NSStringFromClass([subview class]),
                frameInView.origin.y, frameInView.size.height,
                CGRectGetMaxY(frameInView), visibleBottom);
        }

        // Check nothing extends beyond screen width
        if ([subview isKindOfClass:[UIButton class]] ||
            [subview isKindOfClass:[UILabel class]]) {
            XCTAssertLessThanOrEqual(CGRectGetMaxX(frameInView), kIPhone4Width + 1,
                @"%@: %@ at x=%.0f+%.0f=%.0f exceeds screen width %.0f",
                name, NSStringFromClass([subview class]),
                frameInView.origin.x, frameInView.size.width,
                CGRectGetMaxX(frameInView), kIPhone4Width);
        }
    }
}

- (void)testWelcomeScreenLayoutFitsIPhone4 {
    INKWelcomeViewController *vc = [[INKWelcomeViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];
    [self assertLayoutFitsIPhone4:vc name:@"Welcome"];
}

- (void)testMainScreenLayoutFitsIPhone4 {
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:INKCakeConnectedKey];
    INKMainViewController *vc = [[INKMainViewController alloc] init];
    vc.walletAddress = @"4Az9SB8HKdxhNuHvfXKBbyYnKuFrf5ZhmgGe96YRUm39test";
    [vc loadView];
    [vc viewDidLoad];
    [self assertLayoutFitsIPhone4:vc name:@"Main (not connected)"];
}

- (void)testMainScreenConnectedLayoutFitsIPhone4 {
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:INKCakeConnectedKey];
    INKMainViewController *vc = [[INKMainViewController alloc] init];
    vc.walletAddress = @"4Az9SB8HKdxhNuHvfXKBbyYnKuFrf5ZhmgGe96YRUm39test";
    [vc loadView];
    [vc viewDidLoad];
    [self assertLayoutFitsIPhone4:vc name:@"Main (connected)"];
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:INKCakeConnectedKey];
}

- (void)testUnlockScreenLayoutFitsIPhone4 {
    INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];
    [self assertLayoutFitsIPhone4:vc name:@"Unlock"];
}

- (void)testSetPassphraseLayoutFitsIPhone4 {
    INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
    vc.mnemonic = [@"test words here" mutableCopy];
    [vc loadView];
    [vc viewDidLoad];
    [self assertLayoutFitsIPhone4:vc name:@"SetPassphrase"];
}

- (void)testMnemonicBackupLayoutFitsIPhone4 {
    INKMnemonicBackupViewController *vc = [[INKMnemonicBackupViewController alloc] init];
    vc.mnemonic = [@"abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about" mutableCopy];
    [vc loadView];
    [vc viewDidLoad];
    [self assertLayoutFitsIPhone4:vc name:@"MnemonicBackup"];
}

- (void)testExportViewKeyLayoutFitsIPhone4 {
    INKExportViewKeyViewController *vc = [self pairingScreenForANewWallet];
    [self assertLayoutFitsIPhone4:vc name:@"ExportViewKey"];
}

- (void)testReviewTransactionLayoutFitsIPhone4 {
    INKReviewTransactionViewController *vc = [[INKReviewTransactionViewController alloc] init];
    vc.urPayload = @"test";
    [vc loadView];
    [vc viewDidLoad];
    [self assertLayoutFitsIPhone4:vc name:@"ReviewTransaction"];
}

- (void)testSyncMenuLayoutFitsIPhone4 {
    INKSyncMenuViewController *vc = [[INKSyncMenuViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];
    [self assertLayoutFitsIPhone4:vc name:@"SyncMenu"];
}

- (void)testExportKeyImagesLayoutFitsIPhone4 {
    INKExportKeyImagesViewController *vc = [[INKExportKeyImagesViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];
    [self assertLayoutFitsIPhone4:vc name:@"ExportKeyImages"];
}

- (void)testSettingsLayoutFitsIPhone4 {
    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];
    [self assertLayoutFitsIPhone4:vc name:@"Settings"];
}

#pragma mark - Single-Frame UR Scanner

- (void)testQRScannerCompletesSingleFrameUR {
    // Test that a UR without a sequence header (e.g. "ur:type/payload")
    // completes immediately instead of hanging.
    INKQRScannerController *scanner = [[INKQRScannerController alloc] init];

    INKScannerSpyDelegate *spy = [[INKScannerSpyDelegate alloc] init];
    scanner.delegate = spy;
    [scanner startScanning];

    // Feed a single-frame UR with no sequence header
    NSString *code = [INKURFrames codeOfType:@"xmr-txunsigned" contents:[INKURFrames bytes:50]];
    [scanner processQRContent:code];

    // The scanner should have called scannerDidDetectQRCode:
    XCTAssertEqual(spy.detectedCodes.count, (NSUInteger)1,
                   @"Scanner should detect the QR code");
    XCTAssertEqualObjects(spy.detectedCodes.firstObject,
                          code,
                          @"Detected code should match input");

    // The scanner should have marked itself completed for a single-frame UR
    BOOL completed = [[scanner valueForKey:@"completed"] boolValue];
    XCTAssertTrue(completed,
                  @"Scanner should be completed after single-frame UR");

    // Delegate should have received the completion callback
    XCTAssertEqual(spy.completionCount, (NSUInteger)1,
                   @"Delegate should receive exactly one completion");
    XCTAssertEqualObjects(spy.completedPayload, code);

    // Feeding another QR after completion should be ignored
    [scanner processQRContent:[INKURFrames codeOfType:@"xmr-txunsigned" contents:[INKURFrames bytes:51]]];
    XCTAssertEqual(spy.detectedCodes.count, (NSUInteger)1,
                   @"Second QR should be ignored after completion");
    XCTAssertEqual(spy.completionCount, (NSUInteger)1,
                   @"Completion should not fire again");
}

- (void)testQRScannerStillHandlesMultiFrameUR {
    // Regression: ensure multi-frame URs still work after the single-frame fix.
    INKQRScannerController *scanner = [[INKQRScannerController alloc] init];
    INKScannerSpyDelegate *spy = [[INKScannerSpyDelegate alloc] init];
    scanner.delegate = spy;
    [scanner startScanning];

    // Feed first part of a 2-part UR
    NSArray *frames = [INKURFrames framesOfType:@"xmr-txunsigned" contents:[INKURFrames bytes:200] length:100 count:3];
    [scanner processQRContent:frames[0]];

    // Should have detected the first QR code
    XCTAssertEqual(spy.detectedCodes.count, (NSUInteger)1,
                   @"First part should be detected");
    // Progress should have been reported
    XCTAssertEqual(spy.progressUpdates.count, (NSUInteger)1,
                   @"Progress should be reported after first part");

    // Should NOT be completed yet (1 of 2 parts)
    BOOL completedAfterFirst = [[scanner valueForKey:@"completed"] boolValue];
    XCTAssertFalse(completedAfterFirst,
                   @"Scanner must not be completed after only 1 of 2 parts");
    XCTAssertEqual(spy.completionCount, (NSUInteger)0,
                   @"Delegate should not have received completion yet");

    // Feed the second part
    [scanner processQRContent:frames[1]];

    // Both QR codes should have been detected
    XCTAssertEqual(spy.detectedCodes.count, (NSUInteger)2,
                   @"Both parts should be detected");
    // Progress should have been reported twice
    XCTAssertEqual(spy.progressUpdates.count, (NSUInteger)2,
                   @"Progress should be reported after each part");

    // Now it should be complete
    BOOL completedAfterSecond = [[scanner valueForKey:@"completed"] boolValue];
    XCTAssertTrue(completedAfterSecond,
                  @"Scanner should be completed after all parts received");
    XCTAssertEqual(spy.completionCount, (NSUInteger)1,
                   @"Delegate should receive exactly one completion");

    // Feed another and verify it's ignored
    [scanner processQRContent:frames[2]];
    XCTAssertEqual(spy.detectedCodes.count, (NSUInteger)2,
                   @"Extra QR should be ignored after completion");
}

#pragma mark - Wipe Clears Sync State

- (void)testSettingsWipeClearsSyncTimestamp {
    // Set a fake sync timestamp and cakeConnected flag
    [[NSUserDefaults standardUserDefaults] setObject:[NSDate date] forKey:INKLastSyncedTimestampKey];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:INKCakeConnectedKey];
    [[NSUserDefaults standardUserDefaults] synchronize];

    XCTAssertNotNil([[NSUserDefaults standardUserDefaults] objectForKey:INKLastSyncedTimestampKey],
                    @"Sync timestamp should be set before wipe");

    // Create settings VC with a temp wallet store
    NSString *tempDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"test_wipe_%@", [[NSUUID UUID] UUIDString]]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tempDir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tempDir];
    [store saveMnemonic:@"test" withPassphrase:@"pass"];

    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    // Inject walletStore via KVC since it's a private property
    [vc setValue:store forKey:@"walletStore"];

    // Call performWipe directly (it's a private method but accessible via performSelector)
    [vc performSelector:@selector(performWipe)];

    XCTAssertNil([[NSUserDefaults standardUserDefaults] objectForKey:INKLastSyncedTimestampKey],
                 @"Wipe should clear the sync timestamp from NSUserDefaults");
    XCTAssertFalse([[NSUserDefaults standardUserDefaults] boolForKey:INKCakeConnectedKey],
                   @"Wipe should clear the cakeConnected flag");
}

#pragma mark - Helpers

- (NSArray *)allSubviewsOf:(UIView *)view {
    NSMutableArray *all = [NSMutableArray array];
    for (UIView *sub in view.subviews) {
        [all addObject:sub];
        [all addObjectsFromArray:[self allSubviewsOf:sub]];
    }
    return all;
}

/// Pumps the main run loop until `condition` returns YES or `timeout` seconds
/// pass, and returns the final value of `condition`. Use this rather than a
/// fixed sleep to wait for work that runs on a background NSThread and
/// finishes on the main queue: it ends as soon as the work does and still has
/// a generous bound on a loaded machine.
- (BOOL)waitUntil:(BOOL (^)(void))condition timeout:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!condition() && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    return condition();
}

/// INKSettingsViewController runs PBKDF2 on a background NSThread (issue 529).
/// It adds its loading overlay synchronously before starting the thread, and
/// removes it on the main queue at the start of the same block that then stores
/// the pending passphrase data, pushes the mnemonic screen or reports the
/// result. The attempt has been counted before that. Once the overlay is gone,
/// that block has run. If no work was started (for
/// example because the guard refused the attempt), there is no overlay and
/// this returns at once.
- (BOOL)waitForSettingsBackgroundWork:(INKSettingsViewController *)vc {
    return [self waitUntil:^BOOL{
        return [vc valueForKey:@"loadingOverlay"] == nil;
    } timeout:30.0];
}

#pragma mark - INKAnimatedQRView empty array guard

#pragma mark - Settings: change passphrase clears sensitive data on mismatch

- (void)testAConfirmationThatDiffersDropsThePassphraseChange {
    // Set up a wallet store with a real saved mnemonic
    NSString *tmpDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
        withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    NSString *mnemonic = @"word1 word2 word3 word4 word5 word6 word7 word8 "
        @"word9 word10 word11 word12 word13 word14 word15 word16 word17 "
        @"word18 word19 word20 word21 word22 word23 word24 word25";
    [store saveMnemonic:mnemonic withPassphrase:@"oldpass"];

    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4...test";
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];

    // Inject our test wallet store
    [vc setValue:store forKey:@"walletStore"];
    [vc setValue:[self storedGuardOf:store] forKey:@"guard"];

    id<UIAlertViewDelegate> delegate = (id<UIAlertViewDelegate>)vc;

    // Step 1: enter old passphrase (tag 200)
    UIAlertView *step1 = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
    step1.alertViewStyle = UIAlertViewStyleSecureTextInput;
    step1.tag = 200;
    [[step1 textFieldAtIndex:0] setText:@"oldpass"];
    [delegate alertView:step1 clickedButtonAtIndex:1];
    // The later steps need what the background check finds (issue 529).
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc]);

    // Step 2: enter new passphrase (tag 201)
    UIAlertView *step2 = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
    step2.alertViewStyle = UIAlertViewStyleSecureTextInput;
    step2.tag = 201;
    [[step2 textFieldAtIndex:0] setText:@"newpass12"];
    [delegate alertView:step2 clickedButtonAtIndex:1];

    // Step 3: confirm with WRONG passphrase (tag 202)
    UIAlertView *step3 = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Save", nil];
    step3.alertViewStyle = UIAlertViewStyleSecureTextInput;
    step3.tag = 202;
    [[step3 textFieldAtIndex:0] setText:@"WRONG123"];
    [delegate alertView:step3 clickedButtonAtIndex:1];

    // Answering the last question again, now with the passphrase of step 2, must
    // save nothing: nothing of the change may be left.
    NSString *beforeMnemonic = [store loadMnemonicWithPassphrase:@"oldpass"];
    XCTAssertNotNil(beforeMnemonic, @"Original wallet should still exist");

    UIAlertView *step3retry = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Save", nil];
    step3retry.alertViewStyle = UIAlertViewStyleSecureTextInput;
    step3retry.tag = 202;
    [[step3retry textFieldAtIndex:0] setText:@"newpass12"];
    [delegate alertView:step3retry clickedButtonAtIndex:1];
    // Saving, if there is anything to save, runs on a background thread.
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc]);

    XCTAssertEqualObjects([store loadMnemonicWithPassphrase:@"oldpass"], mnemonic,
        @"Wallet must still open with old passphrase — mismatch should not "
        @"have left stale data enabling an unintended re-encryption");
    XCTAssertNil([store loadMnemonicWithPassphrase:@"newpass12"]);

    // Clean up
    [store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

- (void)testChangePassphrasePreservesCachedKeys {
    // Set up a wallet store with mnemonic + cached keys
    NSString *tmpDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
        withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    NSString *mnemonic = @"abandon abandon abandon abandon abandon abandon abandon abandon "
        @"abandon abandon abandon abandon abandon abandon abandon abandon "
        @"abandon abandon abandon abandon abandon abandon abandon abandon about";
    [store saveMnemonic:mnemonic address:@"4TestAddr" viewKey:@"abc123vk"
               spendKey:@"def456sk" restoreHeight:3123456 withPassphrase:@"oldpass1"];

    // Verify cached keys exist with old passphrase
    NSDictionary *keysBefore = [store loadCachedKeysWithPassphrase:@"oldpass1"];
    XCTAssertNotNil(keysBefore, @"Precondition: cached keys should exist");
    XCTAssertEqualObjects(keysBefore[@"address"], @"4TestAddr");

    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4TestAddr";
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];
    [vc setValue:store forKey:@"walletStore"];
    [vc setValue:[self storedGuardOf:store] forKey:@"guard"];

    id<UIAlertViewDelegate> delegate = (id<UIAlertViewDelegate>)vc;

    // Step 1: enter old passphrase (tag 200)
    UIAlertView *step1 = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
    step1.alertViewStyle = UIAlertViewStyleSecureTextInput;
    step1.tag = 200;
    [[step1 textFieldAtIndex:0] setText:@"oldpass1"];
    [delegate alertView:step1 clickedButtonAtIndex:1];

    // The old passphrase is verified on a background thread (issue 529);
    // the mnemonic and cached keys are only held for step 3 once it is done.
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc],
        @"Background passphrase check did not finish");

    // Step 2: enter new passphrase (tag 201)
    UIAlertView *step2 = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
    step2.alertViewStyle = UIAlertViewStyleSecureTextInput;
    step2.tag = 201;
    [[step2 textFieldAtIndex:0] setText:@"newpass1"];
    [delegate alertView:step2 clickedButtonAtIndex:1];

    // Step 3: confirm new passphrase (tag 202)
    UIAlertView *step3 = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Save", nil];
    step3.alertViewStyle = UIAlertViewStyleSecureTextInput;
    step3.tag = 202;
    [[step3 textFieldAtIndex:0] setText:@"newpass1"];
    [delegate alertView:step3 clickedButtonAtIndex:1];

    // The wallet is re-encrypted on a background thread (issue 529).
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc],
        @"Background re-encryption did not finish");

    // Cached keys should be loadable with the NEW passphrase
    NSDictionary *keysAfter = [store loadCachedKeysWithPassphrase:@"newpass1"];
    XCTAssertNotNil(keysAfter,
        @"Cached keys should be preserved after passphrase change");
    XCTAssertEqualObjects(keysAfter[@"address"], @"4TestAddr",
        @"Cached address should survive passphrase change");
    XCTAssertEqualObjects(keysAfter[@"viewKey"], @"abc123vk",
        @"Cached viewKey should survive passphrase change");
    XCTAssertEqualObjects(keysAfter[@"spendKey"], @"def456sk",
        @"Cached spendKey should survive passphrase change");
    XCTAssertEqualObjects(keysAfter[INKRestoreHeightKey], @3123456,
        @"Restore height should survive passphrase change");

    // Clean up
    [store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

- (void)testExportViewKeyDoneFromSettingsPopsBack {
    // Settings → Export View Key → Done should pop back to Settings, not
    // replace the nav stack with Unlock.
    INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
    INKMainViewController *main = [[INKMainViewController alloc] init];
    INKSettingsViewController *settings = [[INKSettingsViewController alloc] init];
    INKExportViewKeyViewController *exportVC = [self pairingScreenForANewWallet];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:unlock];
    nav.viewControllers = @[unlock, main, settings, exportVC];

    // Tap Done
    for (UIView *sub in [self allSubviewsOf:exportVC.view]) {
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            NSString *title = [btn titleForState:UIControlStateNormal];
            if (title && [title rangeOfString:@"Done"].location != NSNotFound) {
                [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
                break;
            }
        }
    }

    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];

    // Should pop back to Settings, not replace with Unlock
    UIViewController *topVC = nav.viewControllers.lastObject;
    XCTAssertTrue([topVC isKindOfClass:[INKSettingsViewController class]],
        @"From Settings, Done should pop back to Settings. Got: %@",
        NSStringFromClass([topVC class]));
}

- (void)testExportViewKeyDoneFromNewWalletFlowNavigatesToUnlock {
    // New wallet flow: MnemonicBackup → ExportViewKey.
    // There is no wallet yet, only its mnemonic.
    // Done should navigate to Unlock.
    // We can't run the full flow (monero_c derivation), so call doneTapped directly.
    INKMnemonicBackupViewController *backup = [[INKMnemonicBackupViewController alloc] init];
    INKExportViewKeyViewController *exportVC = [[INKExportViewKeyViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:backup];
    nav.viewControllers = @[backup, exportVC];

    // Call doneTapped directly (bypasses viewDidLoad which would start the monero_c thread)
    [exportVC performSelector:@selector(doneTapped)];

    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];

    UIViewController *topVC = nav.viewControllers.lastObject;
    XCTAssertTrue([topVC isKindOfClass:[INKUnlockViewController class]],
        @"After new-wallet connect, Done should go to Unlock. Got: %@",
        NSStringFromClass([topVC class]));
}

- (void)testExportViewKeyShowsBackButtonWhenPushedWithAWallet {
    // When pushed from Settings/Main with the live wallet, the back button
    // should be visible so the user can cancel.
    INKSettingsViewController *settings = [[INKSettingsViewController alloc] init];
    INKExportViewKeyViewController *exportVC = [self pairingScreenForANewWallet];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settings];
    [nav pushViewController:exportVC animated:NO];

    XCTAssertFalse(exportVC.navigationItem.hidesBackButton,
        @"Back button should be visible when pushed with a wallet");
}

/// The strings that an object keeps in its own variables.
- (NSArray *)stringsKeptBy:(id)object {
    NSMutableArray *strings = [NSMutableArray array];
    for (Class cls = [object class]; [NSStringFromClass(cls) hasPrefix:@"INK"]; cls = class_getSuperclass(cls)) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(cls, &count);
        for (unsigned int i = 0; i < count; i++) {
            if (ivar_getTypeEncoding(ivars[i])[0] != '@') continue;
            id value = object_getIvar(object, ivars[i]);
            if ([value isKindOfClass:[NSString class]]) [strings addObject:value];
        }
        free(ivars);
    }
    return strings;
}

- (void)testWalletStorePropertyIsAtomic {
    // walletStore is accessed from a background NSThread in createWalletOnThread:.
    // It must be atomic so the property read itself is thread-safe (issue 486).
    objc_property_t prop = class_getProperty([INKUnlockViewController class], "walletStore");
    XCTAssertTrue(prop != NULL, @"walletStore property should exist");
    const char *attrs = property_getAttributes(prop);
    XCTAssertTrue(attrs != NULL, @"walletStore should have attributes");
    // Nonatomic properties have 'N' in the attribute string; atomic properties do not.
    NSString *attrStr = [NSString stringWithUTF8String:attrs];
    XCTAssertTrue([attrStr rangeOfString:@",N,"].location == NSNotFound
                  && ![attrStr hasPrefix:@"N,"]
                  && ![attrStr hasSuffix:@",N"],
        @"walletStore must be atomic (no 'N' attribute) for thread-safe access from createWalletOnThread:");
}

- (void)testAnimatedQRViewIgnoresEmptyArray {
    INKAnimatedQRView *qrView = [[INKAnimatedQRView alloc]
        initWithFrame:CGRectMake(0, 0, 200, 200)];
    // Must not crash with an empty array
    [qrView startAnimatingWithURParts:@[]];
    XCTAssertFalse(qrView.isAnimating,
        @"Should not start animating with empty array");
    XCTAssertEqual(qrView.totalFrames, 0u,
        @"totalFrames should be 0 for empty array");
}

- (void)testAnimatedQRViewRendersFrameLazily {
    INKAnimatedQRView *qrView = [[INKAnimatedQRView alloc]
        initWithFrame:CGRectMake(0, 0, 200, 200)];
    NSArray *parts = @[@"ur:xmr-output/1-3/part1", @"ur:xmr-output/2-3/part2",
                       @"ur:xmr-output/3-3/part3"];
    [qrView startAnimatingWithURParts:parts];

    // All of them at once would take more memory than the iPhone 4 has to spare.
    NSMutableDictionary *cache = [qrView valueForKey:@"frameCache"];
    XCTAssertNotNil(cache,
        @"Should have frame cache after startAnimating");
    XCTAssertEqualObjects(cache.allKeys, @[@0], @"Only the frame that is shown");

    // The displayed frame (0) should be a UIImage
    UIImageView *imageView = [qrView valueForKey:@"qrImageView"];
    XCTAssertTrue([imageView.image isKindOfClass:[UIImage class]],
        @"Displayed frame should be a UIImage");
}

- (void)testAnimatedQRViewDisplayFrameRendersOnDemand {
    INKAnimatedQRView *qrView = [[INKAnimatedQRView alloc]
        initWithFrame:CGRectMake(0, 0, 200, 200)];
    [qrView startAnimatingWithURParts:@[@"ur:xmr-output/1-2/part1", @"ur:xmr-output/2-2/part2"]];
    UIImageView *imageView = [qrView valueForKey:@"qrImageView"];
    UIImage *first = imageView.image;
    XCTAssertNotNil(first);

    [qrView performSelector:@selector(advanceFrame)];
    UIImage *second = imageView.image;
    XCTAssertNotNil(second);
    XCTAssertNotEqualObjects(UIImagePNGRepresentation(second), UIImagePNGRepresentation(first));
    XCTAssertEqual([[qrView valueForKey:@"frameCache"] count], (NSUInteger)2);

    [qrView performSelector:@selector(advanceFrame)];
    XCTAssertEqual(imageView.image, first, @"The first one again, not drawn again");
    [qrView stopAnimating];
}

- (void)testAnimatedQRViewSingleFrameRenderedLazily {
    INKAnimatedQRView *qrView = [[INKAnimatedQRView alloc]
        initWithFrame:CGRectMake(0, 0, 200, 200)];
    NSArray *parts = @[@"ur:xmr-output/1-1/singlepart"];
    [qrView startAnimatingWithURParts:parts];

    // Single-frame case: should render lazily, no timer
    XCTAssertFalse(qrView.isAnimating,
        @"Single frame should not start timer");

    UIImageView *imageView = [qrView valueForKey:@"qrImageView"];
    XCTAssertNotNil(imageView.image,
        @"Single frame should be rendered and displayed");
    XCTAssertTrue([imageView.image isKindOfClass:[UIImage class]],
        @"Single frame should be a UIImage");

    NSMutableDictionary *cache = [qrView valueForKey:@"frameCache"];
    XCTAssertEqual(cache.count, 1u,
        @"Cache should hold exactly 1 frame for single-frame case");
}

// Issue 390: createCGImage:fromRect: returns NULL (e.g., zero-size bounds on memory pressure).
// Lazy rendering must still produce a placeholder UIImage, not nil.
- (void)testAnimatedQRViewPlaceholderOnCGImageFailure {
    // A zero-size frame causes targetSize=0 -> scale=0 -> createCGImage returns NULL.
    INKAnimatedQRView *qrView = [[INKAnimatedQRView alloc]
        initWithFrame:CGRectZero];
    NSArray *parts = @[@"ur:xmr-output/1-2/part1", @"ur:xmr-output/2-2/part2"];
    [qrView startAnimatingWithURParts:parts];

    // Frame 0 is displayed on start — verify it's a valid placeholder
    UIImageView *imageView = [qrView valueForKey:@"qrImageView"];
    XCTAssertNotNil(imageView.image,
        @"Even with zero-size bounds, displayFrame must show a placeholder UIImage");
    XCTAssertTrue([imageView.image isKindOfClass:[UIImage class]],
        @"Placeholder should be a UIImage, not nil");

    // Advance to frame 1 and verify it also produces a placeholder
    UIImage *first = imageView.image;
    [qrView performSelector:@selector(advanceFrame)];
    XCTAssertNotEqual(imageView.image, first, @"Not what was there before");
    XCTAssertNotNil(imageView.image,
        @"Frame 1 with zero-size bounds must also produce a placeholder UIImage");
    XCTAssertTrue([imageView.image isKindOfClass:[UIImage class]],
        @"Frame 1 placeholder should be a UIImage");
}

- (void)testUnlockDoesNotCrashWhenCachedKeysExistButMnemonicMissing {
    // If keys.enc exists but wallet.enc is deleted, mnemonic is nil. The unlock
    // flow should say so, not crash.
    NSString *testDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:testDir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:testDir];

    // Save wallet with keys, then delete wallet.enc but keep keys.enc
    [store saveMnemonic:@"test mnemonic" address:@"4addr" viewKey:@"vk"
               spendKey:@"sk" restoreHeight:0 withPassphrase:@"pass"];
    NSString *walletPath = [testDir stringByAppendingPathComponent:@"wallet.enc"];
    [[NSFileManager defaultManager] removeItemAtPath:walletPath error:nil];

    // Verify precondition: cached keys exist but mnemonic does not
    XCTAssertNotNil([store loadCachedKeysWithPassphrase:@"pass"],
        @"Precondition: cached keys should exist");
    XCTAssertNil([store loadMnemonicWithPassphrase:@"pass"],
        @"Precondition: mnemonic should be nil (wallet.enc deleted)");

    // Create the unlock VC and inject the rigged store
    INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:vc];
    UIWindow *window = [[UIWindow alloc]
        initWithFrame:CGRectMake(0, 0, kIPhone4Width, kIPhone4Height)];
    window.rootViewController = nav;
    [window makeKeyAndVisible];

    // Inject the rigged store and brute force guard after viewDidLoad
    [vc setValue:store forKey:@"walletStore"];
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc]
        initWithStoragePath:[store guardPath]];
    [guard reset];
    [vc setValue:guard forKey:@"guard"];

    // Call performUnlockWithPassphrase: directly (the PBKDF2 method that
    // normally runs on a background thread). unlockTapped now dispatches to a
    // background NSThread (issue 505 fix), so calling it from the test thread
    // would require synchronisation. Calling the worker method directly and
    // then pumping the run loop exercises the same code path synchronously.
    [vc performUnlockWithPassphrase:@"pass"];

    // Pump the run loop to let dispatch_async(dispatch_get_main_queue(), ...)
    // blocks execute the UI updates.
    [[NSRunLoop currentRunLoop] runUntilDate:
        [NSDate dateWithTimeIntervalSinceNow:0.5]];

    // Should not have navigated to main (mnemonic is nil, so wallet can't be created)
    BOOL foundMain = NO;
    for (UIViewController *child in nav.viewControllers) {
        if ([child isKindOfClass:[INKMainViewController class]]) {
            foundMain = YES;
        }
    }
    XCTAssertFalse(foundMain,
        @"Should not navigate to main when mnemonic is missing");

    [store wipe];
}

- (void)testUnlockWithFailedWalletCreationDoesNotNavigateToMain {
    // Set up a wallet store with a stored mnemonic
    NSString *testDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:testDir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:testDir];
    // Save an invalid mnemonic (24 words but not valid BIP-39/Monero words).
    // Passed as an immutable NSString — createWalletOnThread: makes a
    // mutableCopy internally (issue-477 fix), so the caller no longer needs to.
    NSString *invalidMnemonic = @"aaa bbb ccc ddd eee fff ggg hhh iii jjj "
        "kkk lll mmm nnn ooo ppp qqq rrr sss ttt uuu vvv www xxx";
    [store saveMnemonic:invalidMnemonic withPassphrase:@"test"];

    // Create the unlock VC inside a nav controller
    INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:vc];

    // Set vc's walletStore (it's normally set in viewDidLoad from app delegate)
    // We need to trigger viewDidLoad first, then check behavior
    UIWindow *window = [[UIWindow alloc]
        initWithFrame:CGRectMake(0, 0, kIPhone4Width, kIPhone4Height)];
    window.rootViewController = nav;
    [window makeKeyAndVisible];

    // Swizzle INKWallet's initFromMnemonic:password: to return nil, avoiding
    // the monero_c call which requires a 4MB stack and crashes the test host
    // on the main thread (issue #379). This tests the createWalletOnThread:
    // failure path without entering monero_c.
    Method original = class_getInstanceMethod([INKWallet class],
        @selector(initFromMnemonic:password:));
    IMP originalIMP = method_getImplementation(original);
    method_setImplementation(original, (IMP)INKWallet_initFromMnemonic_stub);

    // Pass immutable NSString values — createWalletOnThread: makes mutableCopy
    // internally (issue-477 fix), so the caller no longer provides mutable copies.
    NSDictionary *params = @{@"mnemonic": invalidMnemonic,
                             @"passphrase": @"test"};
    [vc createWalletOnThread:params];

    // Pump the runloop to let the dispatch_async block execute
    [[NSRunLoop currentRunLoop] runUntilDate:
        [NSDate dateWithTimeIntervalSinceNow:0.5]];

    // Restore original implementation before assertions (in case of failure)
    method_setImplementation(original, originalIMP);

    // The nav controller should NOT have pushed INKMainViewController
    BOOL foundMain = NO;
    for (UIViewController *child in nav.viewControllers) {
        if ([child isKindOfClass:[INKMainViewController class]]) {
            foundMain = YES;
        }
    }
    XCTAssertFalse(foundMain,
        @"Should not navigate to main when wallet creation fails");

    [store wipe];
}

#pragma mark - The directory for wallet files

// There is a directory for wallet files inside the temporary directory. The app
// writes none, so nothing may depend on whether it can be made.

/// Puts a regular file where that directory would be, so that it cannot be made, and
/// removes it when the test ends. Returns NO, failing the test, if that cannot
/// be arranged.
- (BOOL)blockOldWalletDirectory {
    NSString *dir = [INKWallet temporaryWalletDirectory];
    // rmdir never removes a directory that holds files.
    BOOL removed = (rmdir([dir fileSystemRepresentation]) == 0 || errno == ENOENT);
    XCTAssertTrue(removed, @"Precondition: the directory can be removed");
    if (!removed) return NO;
    BOOL blocked = [@"not a directory" writeToFile:dir atomically:NO
        encoding:NSUTF8StringEncoding error:nil];
    XCTAssertTrue(blocked, @"Precondition: a file is in the directory's place");
    [self addTeardownBlock:^{
        unlink([dir fileSystemRepresentation]);
    }];
    return blocked;
}

- (void)testUnlockWorksWhenTheOldWalletDirectoryCannotBeMade {
    if (![self blockOldWalletDirectory]) return;
    [self withTemporaryStore:^(INKWalletStore *store) {
        XCTAssertTrue([store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"]);
        UINavigationController *nav = [[UINavigationController alloc]
            initWithRootViewController:[[INKUnlockViewController alloc] init]];

        INKMainViewController *main = [self unlockWith:@"testpass123" in:nav];

        XCTAssertEqual(main.wallet.primaryAddress.length, (NSUInteger)95);
        [main.wallet close];
    }];
}

#pragma mark - What the unlock screen says when the wallet does not open

/// Types the passphrase, taps Unlock and returns the warning shown in the end.
- (NSString *)warningAfterUnlocking:(INKUnlockViewController *)vc with:(NSString *)passphrase {
    XCTAssertNotNil(vc.view);
    ((UITextField *)[vc valueForKey:@"passphraseField"]).text = passphrase;
    [self tap:@"Unlock" in:vc];
    UIScrollView *form = [vc valueForKey:@"scrollView"];
    XCTAssertTrue(form.hidden, @"Precondition: the spinner replaces the form");
    XCTAssertTrue([self waitUntil:^BOOL{ return !form.hidden; } timeout:30.0]);
    UILabel *warning = [vc valueForKey:@"warningLabel"];
    XCTAssertFalse(warning.hidden);
    XCTAssertLessThanOrEqual(
        [warning sizeThatFits:CGSizeMake(kIPhone4Width - 40.0, CGFLOAT_MAX)].height,
        warning.bounds.size.height, @"The warning is cut off on an iPhone 4: %@", warning.text);
    // Above a keyboard the form is this high, and UIKit's scroll indicator lies over the
    // warning. An earlier test can leave a keyboard, so it is tried here each time.
    CGRect whole = form.frame;
    form.frame = CGRectMake(0.0, 0.0, kIPhone4Width, 251.0);
    [form flashScrollIndicators];
    [form layoutIfNeeded];
    for (UIView *other in warning.superview.subviews) {
        if (other == warning || other.hidden || INKIsScrollIndicator(other)) continue;
        XCTAssertFalse(CGRectIntersectsRect(other.frame, warning.frame), @"Overlaps %@", other);
    }
    form.frame = whole;
    return warning.hidden ? nil : warning.text;
}

- (NSUInteger)failedAttemptsOf:(INKUnlockViewController *)vc {
    return (NSUInteger)[(INKBruteForceGuard *)[vc valueForKey:@"guard"] failedAttemptCount];
}

/// The passphrase was right, or was never checked, and nothing says the wallet
/// data is bad: nothing in the warning may lead the user to destroy it.
- (void)assertWarningLeavesTheWalletAlone:(NSString *)warning {
    NSString *text = [warning lowercaseString];
    for (NSString *part in @[@"your wallet data has not been changed", @"restart inkan"]) {
        XCTAssertTrue([text rangeOfString:part].length > 0, @"'%@' not in: %@", part, warning);
    }
    // Opening the wallet writes nothing, so a full disk is not the reason then.
    BOOL aboutOpening = [text rangeOfString:@"could not open the wallet"].location != NSNotFound;
    XCTAssertEqual([text rangeOfString:@"free up space"].location == NSNotFound, aboutOpening, @"%@", warning);
    for (NSString *part in @[@"wipe", @"corrupt", @"import", @"incorrect"]) {
        XCTAssertTrue([text rangeOfString:part].location == NSNotFound, @"'%@' in: %@", part, warning);
    }
}

// monero_c does not open a wallet from this seed. It decrypted, so the stored
// record is as it was saved, whatever the reason monero_c had.
- (void)testUnlockDoesNotAdviseAWipeWhenTheWalletCannotBeOpened {
    [self withTemporaryStore:^(INKWalletStore *store) {
        for (NSNumber *withKeys in @[@NO, @YES]) {
            [store saveMnemonic:kINKTestBadChecksumSeed address:withKeys.boolValue ? @"4addr" : nil
                viewKey:@"vk" spendKey:@"sk" restoreHeight:1 withPassphrase:@"testpass123"];
            NSData *before = [self walletFileOf:store];
            INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];

            NSString *warning = [self warningAfterUnlocking:vc with:@"testpass123"];

            [self assertWarningLeavesTheWalletAlone:warning];
            XCTAssertTrue([warning rangeOfString:@"Could not open the wallet"].length > 0, @"%@", warning);
            XCTAssertEqualObjects([self walletFileOf:store], before, @"The warning must be true");
            XCTAssertEqual([self failedAttemptsOf:vc], (NSUInteger)0);
            XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1, @"No wallet, no main screen");
        }
    }];
}

- (NSString *)walletFilePathOf:(INKWalletStore *)store {
    return [[[store guardPath] stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"wallet.enc"];
}

- (NSData *)walletFileOf:(INKWalletStore *)store {
    return [NSData dataWithContentsOfFile:[self walletFilePathOf:store]];
}

// A wallet file that cannot be read says nothing about the passphrase. Counting
// it as a wrong one would erase the wallet at the tenth try.
- (void)testUnlockDoesNotCountOrBlameAnythingWhenTheWalletFileCannotBeRead {
    [self withTemporaryStore:^(INKWalletStore *store) {
        for (NSNumber *withKeys in @[@NO, @YES]) {
            [store saveMnemonic:kINKTestValidSeed address:withKeys.boolValue ? @"4addr" : nil
                viewKey:@"vk" spendKey:@"sk" restoreHeight:1 withPassphrase:@"testpass123"];
            const char *path = [[self walletFilePathOf:store] fileSystemRepresentation];
            XCTAssertEqual(chmod(path, 0), 0, @"Precondition");
            INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];

            NSString *warning = [self warningAfterUnlocking:vc with:@"testpass123"];

            [self assertWarningLeavesTheWalletAlone:warning];
            XCTAssertTrue([warning rangeOfString:@"Could not read the wallet file"].length > 0, @"%@", warning);
            XCTAssertEqual([self failedAttemptsOf:vc], (NSUInteger)0);
            XCTAssertEqual(chmod(path, 0600), 0);
        }
    }];
}

// The one case in which a wipe may be advised: the passphrase opens the key
// record, but the wallet file fails its integrity check. It also happens with
// the old passphrase if a change of passphrase was cut short, so the new one
// is to be tried first, and it is not a wrong guess that counts towards
// erasing the wallet.
- (void)testUnlockSaysWhenTheWalletFileFailsItsIntegrityCheck {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
            restoreHeight:1 withPassphrase:@"testpass123"];
        NSMutableData *file = [[self walletFileOf:store] mutableCopy];
        ((uint8_t *)file.mutableBytes)[file.length - 1] ^= 1;
        XCTAssertTrue([file writeToFile:[self walletFilePathOf:store] atomically:YES]);
        INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];

        NSString *warning = [self warningAfterUnlocking:vc with:@"testpass123"];
        for (NSString *part in @[@"failed its integrity check", @"changed your passphrase, try the new one",
                                 @"wipe and import the 25 words again"]) {
            XCTAssertTrue([warning rangeOfString:part].length > 0, @"'%@' not in: %@", part, warning);
        }
        XCTAssertEqual([self failedAttemptsOf:vc], (NSUInteger)0, @"The passphrase was right");

        // A wrong passphrase still counts, and the short warning still fits.
        warning = [self warningAfterUnlocking:vc with:@"wrongpass"];
        XCTAssertTrue([warning hasPrefix:@"Incorrect passphrase (1/10"], @"%@", warning);
        XCTAssertEqual([self failedAttemptsOf:vc], (NSUInteger)1);
        [(INKBruteForceGuard *)[vc valueForKey:@"guard"] reset];
    }];
}

// Wiping deletes the device key that the attempt counter is encrypted with. Nobody
// could read a counter written afterwards with the old key, and the next wallet
// would begin with an hour's delay.
- (void)testAWalletMadeAfterAWipeIsNotErasedByTheUnlockScreen {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        UINavigationController *nav = nil;
        INKSettingsViewController *settings = [self settingsScreenIn:&nav];
        [self answer:100 with:@"testpass123" on:settings];
        [settings performWipe];
        XCTAssertFalse([store walletExists]);

        XCTAssertTrue([store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass456"]);
        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        XCTAssertNotNil(unlock.view);
        XCTAssertTrue([store walletExists], @"The new wallet has been erased");
        XCTAssertEqual([self failedAttemptsOf:unlock], (NSUInteger)0);
        XCTAssertTrue([[unlock valueForKey:@"unlockButton"] isEnabled], @"No delay either");
    }];
}

#pragma mark - What Settings says about the passphrase

/// Records "title: message" of every alert until the test ends, in place of
/// showing it.
- (NSMutableArray *)recordAlerts {
    NSMutableArray *alerts = [NSMutableArray array];
    Method method = class_getInstanceMethod([UIAlertView class], @selector(show));
    IMP original = method_setImplementation(method, imp_implementationWithBlock(^(UIAlertView *alert) {
        [alerts addObject:[NSString stringWithFormat:@"%@: %@", alert.title, alert.message]];
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];
    return alerts;
}

- (INKSettingsViewController *)settingsScreenIn:(UINavigationController **)nav {
    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    XCTAssertNotNil(vc.view);
    return vc;
}

/// Answers the passphrase question with `tag` and waits for the work it starts.
- (void)answer:(NSInteger)tag with:(NSString *)text on:(INKSettingsViewController *)vc {
    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    alert.tag = tag;
    [[alert textFieldAtIndex:0] setText:text];
    [(id<UIAlertViewDelegate>)vc alertView:alert clickedButtonAtIndex:1];
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc]);
}

/// Calls `block` with the salt before each key derivation from a passphrase, until
/// the test ends. Nothing is decrypted without one.
- (void)beforeEachKeyDerivation:(void (^)(NSData *salt))block {
    SEL selector = @selector(deriveKeyFromPassphrase:salt:);
    Method method = class_getClassMethod([INKSecureStorage class], selector);
    typedef NSMutableData *(*Derive)(id, SEL, NSString *, NSData *);
    Derive original = (Derive)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^NSMutableData *(id cls, NSString *pass, NSData *salt) {
        block(salt);
        return original(cls, selector, pass, salt);
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
}

/// Counts key derivations from a passphrase until the test ends.
- (NSUInteger (^)(void))countDerivations {
    __block NSUInteger count = 0;
    [self beforeEachKeyDerivation:^(NSData *salt) {
        (void)salt;
        @synchronized([INKSecureStorage class]) { count++; }
    }];
    return ^{ @synchronized([INKSecureStorage class]) { return count; } };
}

/// Calls `block` on the background thread just before the key for the wallet file
/// of `store` is derived, until the test ends.
- (void)beforeTheWalletFileOf:(INKWalletStore *)store isDecrypted:(void (^)(void))block {
    [self beforeEachKeyDerivation:^(NSData *salt) {
        NSData *file = [self walletFileOf:store];
        if (file.length > 20 && [salt isEqualToData:[file subdataWithRange:NSMakeRange(4, 16)]]) block();
    }];
}

/// Adds to *count until the test ends.
- (void)countKeyDerivationsOnTheMainThread:(NSUInteger *)count {
    SEL selector = NSSelectorFromString(@"deriveKeyFromPassphrase:salt:");
    Method method = class_getClassMethod([INKSecureStorage class], selector);
    typedef NSMutableData *(*Derive)(id, SEL, NSString *, NSData *);
    Derive original = (Derive)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^NSMutableData *(id cls, NSString *pass, NSData *salt) {
        if ([NSThread isMainThread]) (*count)++;
        return original(cls, selector, pass, salt);
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
}

/// What an app started now would find in the attempt counter.
- (INKBruteForceGuard *)storedGuardOf:(INKWalletStore *)store {
    return [[INKBruteForceGuard alloc] initWithStoragePath:[store guardPath]];
}

- (NSString *)keyFilePathOf:(INKWalletStore *)store {
    return [[[store guardPath] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"keys.enc"];
}

- (void)damageTheWalletFileOf:(INKWalletStore *)store {
    NSMutableData *file = [[self walletFileOf:store] mutableCopy];
    ((uint8_t *)file.mutableBytes)[file.length - 1] ^= 1;
    XCTAssertTrue([file writeToFile:[self walletFilePathOf:store] atomically:YES]);
}

// View seed (100) and change passphrase (200). Nine wrong guesses have been
// counted: one more would erase the wallet.
- (void)testSettingsDoesNotCountOrBlameThePassphraseForAProblemWithTheWalletFile {
    for (NSNumber *tag in @[@100, @200]) {
        for (NSNumber *damaged in @[@NO, @YES]) {
            [self withTemporaryStore:^(INKWalletStore *store) {
                NSMutableArray *alerts = [self recordAlerts];
                [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
                      restoreHeight:7 withPassphrase:@"testpass123"];
                if (damaged.boolValue) [self damageTheWalletFileOf:store];
                NSData *file = [self walletFileOf:store];
                const char *path = [[self walletFilePathOf:store] fileSystemRepresentation];
                if (!damaged.boolValue) XCTAssertEqual(chmod(path, 0), 0);
                UINavigationController *nav = nil;
                INKSettingsViewController *vc = [self settingsScreenIn:&nav];
                INKBruteForceGuard *guard = [vc valueForKey:@"guard"];
                for (int i = 0; i < 9; i++) [guard recordFailedAttempt];
                [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:0]];
                XCTAssertTrue([guard isDelayElapsed], @"Precondition");

                [self answer:tag.integerValue with:@"testpass123" on:vc];

                NSString *said = alerts.lastObject;
                NSString *expected = damaged.boolValue ? @"failed its integrity check" : @"Could not read the wallet file";
                XCTAssertTrue([said rangeOfString:expected].length > 0, @"%@: %@", tag, said);
                XCTAssertTrue([[said lowercaseString] rangeOfString:@"incorrect"].location == NSNotFound, @"%@", said);
                XCTAssertEqual([guard failedAttemptCount], (NSInteger)9, @"%@", tag);
                XCTAssertEqual(chmod(path, 0600), 0, @"The wallet is still there");
                XCTAssertEqualObjects([self walletFileOf:store], file);
                XCTAssertEqual(nav.topViewController, vc);
                [guard reset];
            }];
        }
    }
}

- (void)testAWrongPassphraseIsCountedInSettingsWhateverStateTheWalletFileIsIn {
    for (NSNumber *tag in @[@100, @200]) {
        for (NSNumber *damaged in @[@NO, @YES]) {
            [self withTemporaryStore:^(INKWalletStore *store) {
                NSMutableArray *alerts = [self recordAlerts];
                [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
                      restoreHeight:7 withPassphrase:@"testpass123"];
                if (damaged.boolValue) [self damageTheWalletFileOf:store];
                UINavigationController *nav = nil;
                INKSettingsViewController *vc = [self settingsScreenIn:&nav];
                INKBruteForceGuard *guard = [vc valueForKey:@"guard"];
                [self answer:tag.integerValue with:@"wrongpass" on:vc];
                XCTAssertEqual([guard failedAttemptCount], (NSInteger)1, @"%@", tag);
                XCTAssertTrue([alerts.lastObject rangeOfString:@"Incorrect"].length > 0, @"%@", alerts);
                [guard reset];
            }];
        }
    }
}

// If the wallet file cannot be read, a guess is not counted, so the screens
// must not find out anything about it, not even through the time they take.
- (void)testNoScreenTriesAPassphraseItDoesNotCount {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
              restoreHeight:7 withPassphrase:@"testpass123"];
        const char *path = [[self walletFilePathOf:store] fileSystemRepresentation];
        XCTAssertEqual(chmod(path, 0), 0);
        NSUInteger (^derivations)(void) = [self countDerivations];
        UINavigationController *nav = nil;
        INKSettingsViewController *settings = [self settingsScreenIn:&nav];
        for (NSString *passphrase in @[@"testpass123", @"wrongpass"]) {
            [self answer:100 with:passphrase on:settings];
            [self answer:200 with:passphrase on:settings];
            [self warningAfterUnlocking:[[INKUnlockViewController alloc] init] with:passphrase];
        }
        XCTAssertEqual(derivations(), (NSUInteger)0);
        XCTAssertEqual(chmod(path, 0600), 0);
        [self answer:100 with:@"wrongpass" on:settings];
        XCTAssertEqual(derivations(), (NSUInteger)1, @"This one is tried");
        [self warningAfterUnlocking:[[INKUnlockViewController alloc] init] with:@"wrongpass"];
        XCTAssertEqual(derivations(), (NSUInteger)2, @"And this one");
    }];
}

// Changing the passphrase replaces keys.enc. One that is only unreadable at the
// moment is a good copy of the keys and the restore height, so it must stay.
- (void)testThePassphraseIsNotChangedWhileTheKeyFileCannotBeRead {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
              restoreHeight:7 withPassphrase:@"testpass123"];
        const char *path = [[self keyFilePathOf:store] fileSystemRepresentation];
        XCTAssertEqual(chmod(path, 0), 0);
        UINavigationController *nav = nil;
        INKSettingsViewController *vc = [self settingsScreenIn:&nav];
        [self answer:200 with:@"testpass123" on:vc];
        XCTAssertEqual(alerts.count, (NSUInteger)1);
        XCTAssertTrue([alerts.lastObject rangeOfString:@"Could not read the wallet file"].length > 0, @"%@", alerts);
        XCTAssertEqual([(INKBruteForceGuard *)[vc valueForKey:@"guard"] failedAttemptCount], (NSInteger)0);
        XCTAssertEqual(chmod(path, 0600), 0);
        XCTAssertEqualObjects([store loadCachedKeysWithPassphrase:@"testpass123"][INKRestoreHeightKey], @7);
    }];
}

/// Opens the unlock screen (tag 0) or Settings in a new navigation controller,
/// which becomes the app's own until the test ends, and enters `passphrase`.
/// Does not wait for the result.
- (UINavigationController *)enter:(NSString *)passphrase onScreen:(NSInteger)tag {
    UIViewController *vc = nil;
    UINavigationController *nav = nil;
    if (tag == 0) {
        vc = [[INKUnlockViewController alloc] init];
        nav = [[UINavigationController alloc] initWithRootViewController:vc];
        XCTAssertNotNil(vc.view);
        ((UITextField *)[vc valueForKey:@"passphraseField"]).text = passphrase;
    } else {
        vc = [self settingsScreenIn:&nav];
    }
    INKAppDelegate *app = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    UINavigationController *original = app.navigationController;
    app.navigationController = nav;
    [self addTeardownBlock:^{ app.navigationController = original; }];
    if (tag == 0) {
        [self tap:@"Unlock" in:vc];
        return nav;
    }
    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"" message:@"" delegate:nil
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    alert.tag = tag;
    [[alert textFieldAtIndex:0] setText:passphrase];
    [(id<UIAlertViewDelegate>)vc alertView:alert clickedButtonAtIndex:1];
    return nav;
}

// How long a check takes can give a wrong passphrase away before the result is
// shown. Whoever then ends the app must find the attempt counted already.
- (void)testEveryScreenHasCountedTheAttemptOnDiskBeforeItDecryptsAnything {
    for (NSNumber *tag in @[@0, @100, @200]) {
        for (NSString *passphrase in @[@"testpass123", @"wrongpass"]) {
            [self withTemporaryStore:^(INKWalletStore *store) {
                [self recordAlerts];
                // Not a seed monero_c opens: this test ends before that matters.
                [store saveMnemonic:kINKTestBadChecksumSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
                      restoreHeight:7 withPassphrase:@"testpass123"];
                INKBruteForceGuard *guard = [self storedGuardOf:store];
                [guard recordFailedAttempt];
                [guard recordFailedAttempt];
                __block NSInteger counted = -1;
                [self beforeTheWalletFileOf:store isDecrypted:^{
                    if (counted < 0) counted = [[self storedGuardOf:store] failedAttemptCount];
                }];
                UINavigationController *nav = [self enter:passphrase onScreen:tag.integerValue];
                if (tag.integerValue == 0) {
                    UIScrollView *form = [nav.topViewController valueForKey:@"scrollView"];
                    XCTAssertTrue([self waitUntil:^BOOL{ return !form.hidden; } timeout:30.0]);
                } else {
                    INKSettingsViewController *vc = (INKSettingsViewController *)nav.viewControllers[0];
                    XCTAssertTrue([self waitForSettingsBackgroundWork:vc]);
                }
                XCTAssertEqual(counted, (NSInteger)3, @"screen %@, %@", tag, passphrase);
                BOOL right = [passphrase isEqualToString:@"testpass123"];
                XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)(right ? 0 : 3),
                    @"screen %@, %@", tag, passphrase);
            }];
        }
    }
}

// Back, or the unlock screen after coming back to the app, removes the screen
// while the passphrase is checked. The tenth wrong one still erases the wallet.
- (void)testAWrongPassphraseCountsWhenItsScreenIsGone {
    for (NSNumber *tag in @[@0, @100, @200]) {
        for (NSNumber *before in @[@2, @9]) {
            [self withTemporaryStore:^(INKWalletStore *store) {
                NSMutableArray *alerts = [self recordAlerts];
                [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
                      restoreHeight:7 withPassphrase:@"testpass123"];
                INKBruteForceGuard *guard = [self storedGuardOf:store];
                for (int i = 0; i < before.intValue; i++) [guard recordFailedAttempt];
                [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:0]];
                dispatch_semaphore_t reached = dispatch_semaphore_create(0), go = dispatch_semaphore_create(0);
                [self beforeTheWalletFileOf:store isDecrypted:^{
                    dispatch_semaphore_signal(reached);
                    dispatch_semaphore_wait(go, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
                }];
                UINavigationController *nav = nil;
                __weak UIViewController *screen = nil;
                @autoreleasepool {
                    nav = [self enter:@"wrongpass" onScreen:tag.integerValue];
                    screen = nav.viewControllers[0];
                    XCTAssertEqual(dispatch_semaphore_wait(reached, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)), 0);
                    nav.viewControllers = @[[[UIViewController alloc] init]];
                }
                dispatch_semaphore_signal(go);
                // The main thread is busy until the thread has let go of the
                // screen, unless the pending result keeps it.
                NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
                while (screen && deadline.timeIntervalSinceNow > 0) usleep(1000);
                XCTAssertTrue([self waitUntil:^BOOL{ return screen == nil; } timeout:10.0]);

                if (before.intValue == 9) {
                    XCTAssertFalse([store walletExists], @"screen %@: ten wrong ones", tag);
                    XCTAssertTrue([self waitUntil:^BOOL{
                        return [nav.topViewController isKindOfClass:[INKWelcomeViewController class]];
                    } timeout:5.0], @"screen %@", tag);
                    if (tag.integerValue == 0) XCTAssertTrue([alerts.lastObject hasPrefix:@"Wallet Wiped"], @"%@", alerts);
                } else {
                    XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)3, @"screen %@", tag);
                    XCTAssertTrue([store walletExists]);
                }
            }];
        }
    }
}

// iOS stopped the app during the tenth attempt. The passphrase may have been
// right, so the wallet stays; and one more wrong one will erase it.
- (void)testTheUnlockScreenKeepsTheWalletAfterAnInterruptedTenthAttempt {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self recordAlerts];
        [store saveMnemonic:kINKTestBadChecksumSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
              restoreHeight:7 withPassphrase:@"testpass123"];
        INKBruteForceGuard *guard = [self storedGuardOf:store];
        for (int i = 0; i < 9; i++) [guard recordFailedAttempt];
        [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:0]];
        __block NSData *stopped = nil;
        [self beforeTheWalletFileOf:store isDecrypted:^{
            stopped = [NSData dataWithContentsOfFile:[store guardPath]];
        }];
        INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
        [self warningAfterUnlocking:vc with:@"testpass123"];
        XCTAssertTrue([stopped writeToFile:[store guardPath] atomically:YES]);

        vc = [[INKUnlockViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        XCTAssertNotNil(vc.view);
        XCTAssertTrue([store walletExists]);
        XCTAssertEqual(nav.topViewController, vc);
        XCTAssertEqualObjects(((UILabel *)[vc valueForKey:@"warningLabel"]).text, @"1 attempt remaining before wipe");
        XCTAssertFalse(((UIButton *)[vc valueForKey:@"unlockButton"]).enabled, @"After an hour");
        XCTAssertTrue([((UILabel *)[vc valueForKey:@"countdownLabel"]).text hasPrefix:@"Try again in "]);
        [vc viewWillDisappear:NO]; // stops the timer
    }];
}

- (void)testTheUnlockScreenEnforcesTheDelayWhileItStaysOpen {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestBadChecksumSeed withPassphrase:@"testpass123"];
        INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
        for (int i = 1; i <= 4; i++) {
            NSString *warning = [self warningAfterUnlocking:vc with:@"wrongpass"];
            NSString *expected = [NSString stringWithFormat:@"Incorrect passphrase (%d/10", i];
            XCTAssertTrue([warning hasPrefix:expected], @"%@", warning);
            for (NSString *control in @[@"unlockButton", @"passphraseField"]) {
                XCTAssertEqual([(UIControl *)[vc valueForKey:control] isEnabled], i < 4, @"%@ after %d", control, i);
            }
        }
        [vc viewWillDisappear:NO]; // stops the timer
    }];
}

// Coming back to the app replaces the unlock screen while a passphrase is still
// being checked. The new screen finds that attempt counted, as if it had been
// wrong. When it turns out to have been right, the delay must end; when it was
// wrong, the delay is really due.
- (void)testADelayShownDuringACheckForAnEarlierScreenEndsOnlyIfThePassphraseWasRight {
    for (NSString *passphrase in @[@"testpass123", @"wrongpass"]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            [self recordAlerts];
            // Not a seed monero_c opens: this test ends before that matters.
            [store saveMnemonic:kINKTestBadChecksumSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
                  restoreHeight:7 withPassphrase:@"testpass123"];
            INKBruteForceGuard *guard = [self storedGuardOf:store];
            for (int i = 0; i < 8; i++) [guard recordFailedAttempt];
            [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:0]];
            dispatch_semaphore_t reached = dispatch_semaphore_create(0), go = dispatch_semaphore_create(0);
            [self beforeTheWalletFileOf:store isDecrypted:^{
                dispatch_semaphore_signal(reached);
                dispatch_semaphore_wait(go, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC));
            }];
            UINavigationController *nav = [self enter:passphrase onScreen:0];
            XCTAssertEqual(dispatch_semaphore_wait(reached, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)), 0);

            INKUnlockViewController *next = [[INKUnlockViewController alloc] init];
            nav.viewControllers = @[next];
            XCTAssertNotNil(next.view);
            UIButton *unlock = [next valueForKey:@"unlockButton"];
            UILabel *countdown = [next valueForKey:@"countdownLabel"], *warning = [next valueForKey:@"warningLabel"];
            BOOL (^showsTheDelay)(void) = ^BOOL{
                return !unlock.enabled && !countdown.hidden && [countdown.text hasPrefix:@"Try again in 59m"]
                    && !warning.hidden && [warning.text isEqualToString:@"1 attempt remaining before wipe"];
            };
            XCTAssertTrue([self waitUntil:showsTheDelay timeout:3.0], @"%@ / %@", countdown.text, warning.text);
            __block NSUInteger derivationsOnMainThread = 0;
            [self countKeyDerivationsOnTheMainThread:&derivationsOnMainThread];
            XCTAssertFalse([self waitUntil:^BOOL{ return !showsTheDelay(); } timeout:2.5],
                @"The result is not known yet");

            for (int i = 0; i < 4; i++) dispatch_semaphore_signal(go);
            BOOL right = [passphrase isEqualToString:@"testpass123"];
            BOOL ended = [self waitUntil:^BOOL{ return !showsTheDelay(); } timeout:right ? 15.0 : 5.0];
            XCTAssertEqual(ended, right, @"%@: %@ / %@", passphrase, countdown.text, warning.text);
            if (right) {
                XCTAssertTrue(unlock.enabled);
                XCTAssertTrue([[next valueForKey:@"passphraseField"] isEnabled]);
                XCTAssertTrue(countdown.hidden);
                XCTAssertTrue(warning.hidden, @"%@", warning.text);
                XCTAssertNil([next valueForKey:@"countdownTimer"]);
            }
            XCTAssertEqual(nav.topViewController, next);
            XCTAssertEqual(derivationsOnMainThread, (NSUInteger)0, @"It takes seconds on the iPhone 4");
            [next viewWillDisappear:NO]; // stops the timer
        }];
    }
}

/// Runs `block` on the background thread when a screen has found a changed
/// counter, before it uses it, until the test ends.
- (void)whenAScreenHasFoundAChangedCounter:(void (^)(void))block {
    SEL selector = @selector(guardFromChangedFile);
    Method method = class_getInstanceMethod([INKBruteForceGuard class], selector);
    typedef INKBruteForceGuard *(*Find)(id, SEL);
    Find original = (Find)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^INKBruteForceGuard *(id me) {
        INKBruteForceGuard *found = original(me, selector);
        if (found) block();
        return found;
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
}

// Reading a counter takes a while. What was read must not end a delay that has
// begun since, nor replace the guard of a check that has.
- (void)testAChangedCounterThatIsOutOfDateAgainIsNotUsed {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        INKBruteForceGuard *other = [self storedGuardOf:store];
        for (int i = 0; i < 7; i++) [other recordFailedAttempt];
        INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
        XCTAssertNotNil(vc.view);
        UIButton *unlock = [vc valueForKey:@"unlockButton"];
        XCTAssertFalse(unlock.enabled, @"Precondition");

        __block int found = 0;
        dispatch_semaphore_t go = dispatch_semaphore_create(0);
        [self whenAScreenHasFoundAChangedCounter:^{
            if (++found == 1) {
                for (int i = 0; i < 8; i++) [other recordFailedAttempt];
            } else {
                dispatch_semaphore_wait(go, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
            }
        }];
        [other recordSuccessfulUnlock];
        XCTAssertTrue([self waitUntil:^BOOL{ return unlock.enabled || found == 2; } timeout:20.0]);
        XCTAssertFalse(unlock.enabled, @"Eight wrong ones: half an hour");

        INKBruteForceGuard *guard = [vc valueForKey:@"guard"];
        [vc viewWillDisappear:NO]; // stops the timer
        dispatch_semaphore_signal(go);
        XCTAssertTrue([self waitUntil:^BOOL{ return ![[vc valueForKey:@"lookingAtCounter"] boolValue]; } timeout:10.0]);
        XCTAssertEqual([vc valueForKey:@"guard"], guard);
    }];
}

// Another screen has counted wrong ones since this one was opened.
- (void)testScreensOpenedBeforeADelayBeganShowItInsteadOfTryingThePassphrase {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        XCTAssertNotNil(unlock.view);
        UINavigationController *nav = nil;
        INKSettingsViewController *settings = [self settingsScreenIn:&nav];
        INKBruteForceGuard *other = [self storedGuardOf:store];
        for (int i = 0; i < 4; i++) [other recordFailedAttempt];

        ((UITextField *)[unlock valueForKey:@"passphraseField"]).text = @"testpass123";
        [self tap:@"Unlock" in:unlock];
        UIScrollView *form = [unlock valueForKey:@"scrollView"];
        XCTAssertTrue([self waitUntil:^BOOL{ return !form.hidden; } timeout:30.0]);
        XCTAssertFalse(((UILabel *)[unlock valueForKey:@"countdownLabel"]).hidden);
        XCTAssertFalse(((UIButton *)[unlock valueForKey:@"unlockButton"]).enabled);
        [unlock viewWillDisappear:NO]; // stops the timer

        [self answer:100 with:@"testpass123" on:settings];
        XCTAssertEqual(alerts.count, (NSUInteger)1);
        XCTAssertTrue([alerts.lastObject rangeOfString:@"Too many attempts. Try again in "].length > 0, @"%@", alerts);
        XCTAssertEqual(nav.topViewController, settings);
        XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)4);
    }];
}

// The right passphrase, but nobody is there any more to see what it opens.
- (void)testARightPassphraseShowsNothingWhenSettingsIsGone {
    for (NSNumber *tag in @[@100, @200]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            NSMutableArray *alerts = [self recordAlerts];
            [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
            UINavigationController *nav = nil;
            __weak UIViewController *screen = nil;
            @autoreleasepool {
                nav = [self enter:@"testpass123" onScreen:tag.integerValue];
                screen = nav.viewControllers[0];
                nav.viewControllers = @[[[UIViewController alloc] init]];
            }
            XCTAssertTrue([self waitUntil:^BOOL{ return screen == nil; } timeout:30.0],
                @"%@: a screen that is gone must not be kept by what it was about to show", tag);
            XCTAssertEqualObjects(alerts, @[]);
            XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1);
            XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)0);
        }];
    }
}

- (void)testAFailedPassphraseChangeSaysThatTheCurrentOneStillWorksAndItDoes {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
              restoreHeight:7 withPassphrase:@"oldpass12"];
        UINavigationController *nav = nil;
        INKSettingsViewController *vc = [self settingsScreenIn:&nav];
        [self answer:200 with:@"oldpass12" on:vc];
        [self answer:201 with:@"newpass12" on:vc];
        const char *dir = [[[store guardPath] stringByDeletingLastPathComponent] fileSystemRepresentation];
        XCTAssertEqual(chmod(dir, 0500), 0);
        [self answer:202 with:@"newpass12" on:vc];
        XCTAssertEqual(chmod(dir, 0700), 0);

        NSString *said = alerts.lastObject;
        for (NSString *part in @[@"not been changed", @"current passphrase still", @"free space"]) {
            XCTAssertTrue([said rangeOfString:part].length > 0, @"'%@' not in: %@", part, said);
        }
        XCTAssertEqualObjects([store loadMnemonicWithPassphrase:@"oldpass12"], kINKTestValidSeed);
        XCTAssertEqualObjects([store loadCachedKeysWithPassphrase:@"oldpass12"][INKRestoreHeightKey], @7);
        XCTAssertNil([store loadMnemonicWithPassphrase:@"newpass12"]);

        [self answer:200 with:@"oldpass12" on:vc];
        [self answer:201 with:@"newpass12" on:vc];
        [self answer:202 with:@"newpass12" on:vc];
        XCTAssertTrue([alerts.lastObject hasPrefix:@"Passphrase Changed"], @"%@", alerts.lastObject);
        XCTAssertEqualObjects([store loadMnemonicWithPassphrase:@"newpass12"], kINKTestValidSeed);
    }];
}

// Coming back to the app replaces Settings with the unlock screen. Whoever
// changed the passphrase just before must still learn which one is in force.
- (void)testThePassphraseChangeIsReportedEvenWhenSettingsIsGone {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"oldpass12"];
        UINavigationController *nav = nil;
        __weak INKSettingsViewController *weakSettings = nil;
        @autoreleasepool {
            INKSettingsViewController *vc = [self settingsScreenIn:&nav];
            weakSettings = vc;
            [self answer:200 with:@"oldpass12" on:vc];
            [self answer:201 with:@"newpass12" on:vc];
            UIAlertView *confirm = [[UIAlertView alloc] initWithTitle:@"" message:@"" delegate:vc
                cancelButtonTitle:@"Cancel" otherButtonTitles:@"Save", nil];
            confirm.alertViewStyle = UIAlertViewStyleSecureTextInput;
            confirm.tag = 202;
            [[confirm textFieldAtIndex:0] setText:@"newpass12"];
            [(id<UIAlertViewDelegate>)vc alertView:confirm clickedButtonAtIndex:1];
            confirm.delegate = nil;
            nav.viewControllers = @[[[UIViewController alloc] init]];
        }
        // The main thread is busy until the work has ended, and with it the
        // last use of the screen; the result is handled only after that. (Up to
        // three seconds, as the pending result may itself keep the screen.)
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
        while (weakSettings && deadline.timeIntervalSinceNow > 0) usleep(1000);
        XCTAssertTrue([self waitUntil:^BOOL{
            return [alerts.lastObject hasPrefix:@"Passphrase Changed"];
        } timeout:30.0], @"%@", alerts);
        XCTAssertTrue([self waitUntil:^BOOL{ return weakSettings == nil; } timeout:10.0]);
    }];
}

#pragma mark - Alerts of the Settings screen

/// Records every alert until the test ends, in place of showing it.
- (NSMutableArray *)recordAlertViews {
    NSMutableArray *alerts = [NSMutableArray array];
    Method method = class_getInstanceMethod([UIAlertView class], @selector(show));
    IMP original = method_setImplementation(method, imp_implementationWithBlock(^(UIAlertView *alert) {
        [alerts addObject:alert];
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];
    return alerts;
}

/// Records the alerts whose delegate is set to nil, and those dismissed. The
/// present SDK declares the delegate weak; on iOS 7 it is not cleared for us.
/// Only those in `alerts`, which this test has shown: a screen of an earlier test may
/// still be there and close its own.
- (void)recordClearedDelegates:(NSMutableArray *)cleared dismissals:(NSMutableArray *)dismissed of:(NSArray *)alerts {
    Method set = class_getInstanceMethod([UIAlertView class], @selector(setDelegate:));
    typedef void (*Set)(id, SEL, id);
    Set originalSet = (Set)method_getImplementation(set);
    method_setImplementation(set, imp_implementationWithBlock(^(UIAlertView *alert, id delegate) {
        if (!delegate && [alerts containsObject:alert]) [cleared addObject:alert];
        originalSet(alert, @selector(setDelegate:), delegate);
    }));
    Method dismiss = class_getInstanceMethod([UIAlertView class], @selector(dismissWithClickedButtonIndex:animated:));
    IMP originalDismiss = method_setImplementation(dismiss,
        imp_implementationWithBlock(^(UIAlertView *alert, NSInteger index, BOOL animated) {
            XCTAssertEqual(index, alert.cancelButtonIndex);
            XCTAssertFalse(animated);
            if ([alerts containsObject:alert]) [dismissed addObject:alert];
        }));
    [self addTeardownBlock:^{
        method_setImplementation(set, (IMP)originalSet);
        method_setImplementation(dismiss, originalDismiss);
    }];
}

- (void)selectRow:(NSInteger)row of:(INKSettingsViewController *)vc {
    UITableView *table = [vc valueForKey:@"tableView"];
    [table.delegate tableView:table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]];
}

/// Brings Settings to the question that alerts with `tag` ask.
- (void)askQuestion:(NSInteger)tag on:(INKSettingsViewController *)vc {
    if (tag == 300) return [self selectRow:4 of:vc];
    if (tag == 100) return [self selectRow:1 of:vc];
    [self selectRow:3 of:vc];
    if (tag >= 201) [self answer:200 with:@"oldpass12" on:vc];
    if (tag == 202) [self answer:201 with:@"newpass12" on:vc];
}

// The screen is replaced when the app comes back. An alert that is still open
// would send its answer to a screen that no longer exists.
- (void)testAnOpenQuestionIsClosedInTheBackgroundAndNeverOutlivesTheScreen {
    for (NSNumber *tag in @[@100, @200, @201, @202, @300]) {
        for (NSNumber *background in @[@YES, @NO]) {
            [self withTemporaryStore:^(INKWalletStore *store) {
                [store saveMnemonic:kINKTestValidSeed withPassphrase:@"oldpass12"];
                NSMutableArray *alerts = [self recordAlertViews];
                NSMutableArray *cleared = [NSMutableArray array], *dismissed = [NSMutableArray array];
                [self recordClearedDelegates:cleared dismissals:dismissed of:alerts];
                UINavigationController *nav = nil;
                __weak INKSettingsViewController *weakSettings = nil;
                UIAlertView *open = nil;
                @autoreleasepool {
                    INKSettingsViewController *vc = [self settingsScreenIn:&nav];
                    weakSettings = vc;
                    [self askQuestion:tag.integerValue on:vc];
                    open = alerts.lastObject;
                    XCTAssertEqual(open.tag, tag.integerValue, @"Precondition");
                    XCTAssertEqual(open.delegate, (id)vc, @"Precondition");
                    [cleared removeAllObjects];
                    if (background.boolValue) {
                        [[NSNotificationCenter defaultCenter]
                            postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
                        XCTAssertTrue([cleared containsObject:open], @"%@", tag);
                        XCTAssertEqualObjects(dismissed, @[open], @"%@", tag);
                        // Nothing is left of an unfinished change of passphrase.
                        [self answer:202 with:@"newpass12" on:vc];
                        XCTAssertEqualObjects([store loadMnemonicWithPassphrase:@"oldpass12"], kINKTestValidSeed);
                    }
                    nav.viewControllers = @[[[UIViewController alloc] init]];
                }
                XCTAssertTrue([self waitUntil:^BOOL{ return weakSettings == nil; } timeout:10.0], @"%@", tag);
                XCTAssertTrue([cleared containsObject:open], @"%@", tag);
                XCTAssertNil(open.delegate);
            }];
        }
    }
}

- (void)testGoingToTheBackgroundDoesNotDisturbAChangeOfPassphraseBeingSaved {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"oldpass12"];
        UINavigationController *nav = nil;
        INKSettingsViewController *vc = [self settingsScreenIn:&nav];
        [self answer:200 with:@"oldpass12" on:vc];
        [self answer:201 with:@"newpass12" on:vc];
        UIAlertView *confirm = [[UIAlertView alloc] initWithTitle:@"" message:@"" delegate:nil
            cancelButtonTitle:@"Cancel" otherButtonTitles:@"Save", nil];
        confirm.alertViewStyle = UIAlertViewStyleSecureTextInput;
        confirm.tag = 202;
        [[confirm textFieldAtIndex:0] setText:@"newpass12"];
        [(id<UIAlertViewDelegate>)vc alertView:confirm clickedButtonAtIndex:1];
        [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
        XCTAssertTrue([self waitForSettingsBackgroundWork:vc]);
        XCTAssertTrue([alerts.lastObject hasPrefix:@"Passphrase Changed"], @"%@", alerts);
        XCTAssertEqualObjects([store loadMnemonicWithPassphrase:@"newpass12"], kINKTestValidSeed);
    }];
}

// The current passphrase takes seconds to check. If the user has left the app
// meanwhile, the next question would wait for them over the unlock screen.
- (void)testNoNewPassphraseIsAskedForWhileTheAppIsNotActive {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"oldpass12"];
        UINavigationController *nav = nil;
        INKSettingsViewController *vc = [self settingsScreenIn:&nav];
        Method method = class_getInstanceMethod([UIApplication class], @selector(applicationState));
        IMP original = method_setImplementation(method, imp_implementationWithBlock(^UIApplicationState(id app) {
            (void)app;
            return UIApplicationStateBackground;
        }));
        [self answer:200 with:@"oldpass12" on:vc];
        method_setImplementation(method, original);
        XCTAssertEqualObjects(alerts, @[]);
        [self answer:201 with:@"newpass12" on:vc];
        [self answer:202 with:@"newpass12" on:vc];
        XCTAssertEqualObjects([store loadMnemonicWithPassphrase:@"oldpass12"], kINKTestValidSeed, @"Nothing was left pending");
        XCTAssertNil([store loadMnemonicWithPassphrase:@"newpass12"]);
    }];
}

// Nobody should learn of the limit from the wipe.
- (void)testSettingsSaysHowManyAttemptsAreLeftAndThatTheWalletWasWiped {
    for (NSNumber *tag in @[@100, @200]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            NSMutableArray *alerts = [self recordAlerts];
            [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
            INKAppDelegate *app = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
            UINavigationController *originalNav = app.navigationController, *nav = nil;
            INKSettingsViewController *vc = [self settingsScreenIn:&nav];
            app.navigationController = nav;
            INKBruteForceGuard *guard = [vc valueForKey:@"guard"];
            NSDictionary *left = @{@1: @"", @2: @"", @6: @"", @7: @"3 attempts remaining before wipe",
                                   @9: @"1 attempt remaining before wipe"};
            for (NSNumber *n in [left.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                while ([guard failedAttemptCount] < n.integerValue - 1) [guard recordFailedAttempt];
                [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
                [self answer:tag.integerValue with:@"wrongpass" on:vc];
                NSString *said = alerts.lastObject;
                NSString *count = [NSString stringWithFormat:@"(%@/10 attempts)", n];
                XCTAssertTrue([said rangeOfString:count].length > 0, @"%@", said);
                XCTAssertTrue([said rangeOfString:@"passphrase"].length > 0, @"%@", said);
                if ([left[n] length] > 0) {
                    XCTAssertTrue([said rangeOfString:left[n]].length > 0, @"%@", said);
                } else {
                    XCTAssertTrue([said rangeOfString:@"wipe"].location == NSNotFound, @"%@", said);
                }
            }
            [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
            [self answer:tag.integerValue with:@"wrongpass" on:vc];
            XCTAssertFalse([store walletExists]);
            XCTAssertEqualObjects(alerts.lastObject,
                @"Wallet Wiped: Too many failed attempts. The wallet has been erased.");
            XCTAssertTrue([self waitUntil:^BOOL{
                return [nav.topViewController isKindOfClass:[INKWelcomeViewController class]];
            } timeout:5.0]);
            app.navigationController = originalNav;
        }];
    }
}

- (void)testAWipeTheUserAskedForShowsNoWarningAboutAttempts {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        UINavigationController *nav = nil;
        INKSettingsViewController *vc = [self settingsScreenIn:&nav];
        UIAlertView *wipe = [[UIAlertView alloc] initWithTitle:@"" message:@"" delegate:nil
            cancelButtonTitle:@"Cancel" otherButtonTitles:@"Wipe", nil];
        wipe.tag = 300;
        [(id<UIAlertViewDelegate>)vc alertView:wipe clickedButtonAtIndex:1];
        XCTAssertFalse([store walletExists]);
        XCTAssertEqualObjects(alerts, @[]);
        XCTAssertTrue([self waitUntil:^BOOL{
            return [nav.topViewController isKindOfClass:[INKWelcomeViewController class]];
        } timeout:5.0]);
    }];
}

#pragma mark - No slow work on the main thread

// Each key derivation takes seconds on the iPhone 4.
- (void)testNoScreenDerivesAKeyFromAPassphraseOnTheMainThread {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        [[self storedGuardOf:store] recordFailedAttempt];
        __block NSUInteger derivations = 0;
        [self countKeyDerivationsOnTheMainThread:&derivations];

        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        XCTAssertNotNil(unlock.view);
        XCTAssertEqual([self failedAttemptsOf:unlock], (NSUInteger)1, @"The counter has been read");
        UINavigationController *nav = nil;
        INKSettingsViewController *settings = [self settingsScreenIn:&nav];
        XCTAssertEqual([(INKBruteForceGuard *)[settings valueForKey:@"guard"] failedAttemptCount], (NSInteger)1);
        XCTAssertEqual(derivations, (NSUInteger)0);
        [store wipe];

        INKSetPassphraseViewController *set = [[INKSetPassphraseViewController alloc] init];
        set.mnemonic = [kINKTestValidSeed mutableCopy];
        set.isImporting = YES;
        nav = [[UINavigationController alloc] initWithRootViewController:set];
        [self setPassphrase:@"testpass123" in:nav];
        XCTAssertTrue([store walletExists]);
        XCTAssertEqual(derivations, (NSUInteger)0);
    }];
}

- (void)testSetPassphraseShowsThatItIsSavingAndKeepsTheSeedForTheBackup {
    [self withTemporaryStore:^(INKWalletStore *store) {
        INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
        vc.mnemonic = [kINKTestValidSeed mutableCopy];
        vc.cachedAddress = @"4addr";
        vc.cachedViewKey = [@"vk" mutableCopy];
        vc.cachedSpendKey = [@"sk" mutableCopy];
        vc.restoreHeight = 3123456;
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        for (UIView *sub in [self allSubviewsOf:vc.view]) {
            if ([sub isKindOfClass:[UITextField class]]) ((UITextField *)sub).text = @"testpass123";
        }
        const char *dir = [[[store guardPath] stringByDeletingLastPathComponent] fileSystemRepresentation];
        BOOL (^enabled)(void) = ^BOOL{
            return [self buttonTitled:@"Set Passphrase" in:vc].enabled && !vc.navigationItem.hidesBackButton
                && [[vc valueForKey:@"passphraseField"] isEnabled] && [[vc valueForKey:@"confirmField"] isEnabled];
        };
        NSUInteger (^saving)(void) = ^NSUInteger{
            NSUInteger shown = 0;
            for (UIView *sub in [self allSubviewsOf:vc.view]) {
                if ([sub isKindOfClass:[UIActivityIndicatorView class]] && [(UIActivityIndicatorView *)sub isAnimating]) shown++;
                if ([sub isKindOfClass:[UILabel class]] && !sub.hidden && [((UILabel *)sub).text isEqualToString:@"Saving..."]) shown++;
            }
            return shown;
        };

        // A failure brings the form back, with the seed still there.
        XCTAssertEqual(chmod(dir, 0500), 0);
        [self tap:@"Set Passphrase" in:vc];
        XCTAssertEqual(saving(), (NSUInteger)2);
        XCTAssertFalse([self buttonTitled:@"Set Passphrase" in:vc].enabled);
        XCTAssertTrue(vc.navigationItem.hidesBackButton);
        XCTAssertFalse([[vc valueForKey:@"passphraseField"] isEnabled]);
        XCTAssertFalse([[vc valueForKey:@"confirmField"] isEnabled]);
        [self assertLayoutFitsIPhone4:vc name:@"Saving"];
        XCTAssertTrue([self waitUntil:^BOOL{ return enabled(); } timeout:30.0]);
        XCTAssertEqual(saving(), (NSUInteger)0);
        XCTAssertTrue([[self visibleErrorLabelIn:vc].text hasPrefix:@"Failed to save wallet"]);
        XCTAssertEqual(chmod(dir, 0700), 0);

        // The screen may be covered or left while saving, which clears it.
        [self tap:@"Set Passphrase" in:vc];
        [vc confirmTapped];
        [vc viewWillDisappear:NO];
        XCTAssertTrue([self waitUntil:^BOOL{ return nav.topViewController != vc; } timeout:30.0]);
        INKMnemonicBackupViewController *backup = (INKMnemonicBackupViewController *)nav.topViewController;
        XCTAssertTrue([backup isKindOfClass:[INKMnemonicBackupViewController class]]);
        XCTAssertEqualObjects(backup.mnemonic, kINKTestValidSeed);
        XCTAssertEqual(backup.restoreHeight, 3123456ull);
        XCTAssertEqualObjects([store loadMnemonicWithPassphrase:@"testpass123"], kINKTestValidSeed);
        NSDictionary *keys = [store loadCachedKeysWithPassphrase:@"testpass123"];
        XCTAssertEqualObjects(keys, (@{@"address": @"4addr", @"viewKey": @"vk", @"spendKey": @"sk", INKRestoreHeightKey: @3123456}));
    }];
}

// A key derivation, and a rewrite of the only copy of the seed, for nothing.
- (void)testUnlockSavesTheWalletAgainOnlyIfItsKeyRecordIsIncomplete {
    [self withTemporaryStore:^(INKWalletStore *store) {
        for (NSNumber *complete in @[@YES, @NO]) {
            NSString *spendKey = complete.boolValue ? @"sk" : nil;
            [store saveMnemonic:kINKTestValidSeed address:kINKFileAddress viewKey:@"vk" spendKey:spendKey
                  restoreHeight:3123456 withPassphrase:@"testpass123"];
            NSData *before = [self walletFileOf:store];
            UINavigationController *nav = [[UINavigationController alloc] init];
            INKMainViewController *main = [self unlockWith:@"testpass123" in:nav];
            XCTAssertNotNil(main.wallet);
            XCTAssertEqual([[self walletFileOf:store] isEqualToData:before], complete.boolValue, @"%@", complete);
            NSDictionary *keys = [store loadCachedKeysWithPassphrase:@"testpass123"];
            XCTAssertEqualObjects(keys[@"spendKey"], complete.boolValue ? @"sk" : main.wallet.secretSpendKey);
            XCTAssertEqual(main.restoreHeight, complete.boolValue ? 3123456ull : 0ull);
            [main.wallet close];
        }
    }];
}

#pragma mark - The first unlock of a wallet of the older file format

static IMP sOriginalOpen = NULL;
static void (^sBeforeOpening)(void) = nil;
static void (^sAfterOpening)(void) = nil;
typedef id (*INKOpenWallet)(__attribute__((ns_consumed)) id, SEL, NSString *, NSString *) __attribute__((ns_returns_retained));

static id INKOpenWalletWithBlocks(__attribute__((ns_consumed)) id me, SEL cmd, NSString *mnemonic, NSString *password)
    __attribute__((ns_returns_retained));
static id INKOpenWalletWithBlocks(__attribute__((ns_consumed)) id me, SEL cmd, NSString *mnemonic, NSString *password) {
    if (sBeforeOpening) sBeforeOpening();
    id wallet = ((INKOpenWallet)sOriginalOpen)(me, cmd, mnemonic, password);
    if (sAfterOpening) sAfterOpening();
    return wallet;
}

/// Calls the blocks just before and after monero_c opens a wallet, until the test ends.
- (void)beforeOpening:(void (^)(void))before after:(void (^)(void))after {
    Method method = class_getInstanceMethod([INKWallet class], @selector(initFromMnemonic:password:));
    if (!sOriginalOpen) {
        sOriginalOpen = method_setImplementation(method, (IMP)INKOpenWalletWithBlocks);
        [self addTeardownBlock:^{
            method_setImplementation(method, sOriginalOpen);
            sOriginalOpen = NULL;
            sBeforeOpening = nil;
            sAfterOpening = nil;
        }];
    }
    sBeforeOpening = before;
    sAfterOpening = after;
}

- (void)putFilesOfTheOlderFormatIn:(INKWalletStore *)store {
    XCTAssertTrue([INKDataFromHex(kINKOldWalletFile) writeToFile:[self walletFilePathOf:store] atomically:YES]);
    XCTAssertTrue([INKDataFromHex(kINKOldKeysFile) writeToFile:[self keyFilePathOf:store] atomically:YES]);
}

- (void)assertFilesOfTheOlderFormatAreIn:(INKWalletStore *)store {
    XCTAssertEqualObjects([self walletFileOf:store], INKDataFromHex(kINKOldWalletFile));
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self keyFilePathOf:store]], INKDataFromHex(kINKOldKeysFile));
}

/// Everything the wallet of the older file format holds, in the present format.
- (void)assertTheWalletIsConvertedIn:(INKWalletStore *)store {
    XCTAssertFalse([store needsSavingAgain]);
    XCTAssertNotNil([INKSecureStorage saltOfRecord:[self walletFileOf:store]]);
    XCTAssertEqualObjects([store loadMnemonicWithPassphrase:kINKFilePassphrase], kINKFileSeed);
    XCTAssertEqualObjects([store loadCachedKeysWithPassphrase:kINKFilePassphrase],
        (@{@"address": kINKFileAddress, @"viewKey": kINKFileViewKey, @"spendKey": kINKFileSpendKey,
           INKRestoreHeightKey: @3123456}));
}

- (void)testTheFirstUnlockConvertsAWalletOfTheOlderFormat {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self putFilesOfTheOlderFormatIn:store];
        INKBruteForceGuard *guard = [self storedGuardOf:store];
        [guard recordFailedAttempt];
        __block NSUInteger derivationsOnMainThread = 0;
        [self countKeyDerivationsOnTheMainThread:&derivationsOnMainThread];
        NSUInteger (^derivations)(void) = [self countDerivations];
        UINavigationController *nav = [[UINavigationController alloc] init];

        INKMainViewController *main = [self unlockWith:kINKFilePassphrase in:nav];
        XCTAssertNotNil(main.wallet);
        XCTAssertEqualObjects(main.walletAddress, kINKFileAddress);
        XCTAssertEqual(main.restoreHeight, 3123456ull);
        XCTAssertFalse(main.restoreHeightUnknown);
        XCTAssertEqual(derivations(), (NSUInteger)3, @"Two to open it, one to save it");
        NSLog(@"key derivations, first unlock: %lu", (unsigned long)derivations());
        XCTAssertFalse([store needsSavingAgain], @"Saved before the main screen appears");
        XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)0);
        [main.wallet close];

        NSData *wallet = [self walletFileOf:store], *keys = [NSData dataWithContentsOfFile:[self keyFilePathOf:store]];
        NSUInteger before = derivations();
        main = [self unlockWith:kINKFilePassphrase in:nav];
        XCTAssertEqual(derivations() - before, (NSUInteger)1);
        NSLog(@"key derivations, second unlock: %lu", (unsigned long)(derivations() - before));
        XCTAssertNotNil(main.wallet);
        XCTAssertEqual(main.restoreHeight, 3123456ull);
        XCTAssertEqualObjects([self walletFileOf:store], wallet);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self keyFilePathOf:store]], keys);
        [main.wallet close];
        XCTAssertEqual(derivationsOnMainThread, (NSUInteger)0);
        [self assertTheWalletIsConvertedIn:store];
    }];
}

// Two old files of different wallets under one passphrase both open. Only the
// address shows it. A height above the wallet's first block would hide funds.
- (void)testAKeyRecordOfAnotherWalletIsNotUsed {
    [self withTemporaryStore:^(INKWalletStore *store) {
        for (NSNumber *old in @[@YES, @NO]) {
            if (old.boolValue) {
                [self putFilesOfTheOlderFormatIn:store];
                NSData *json = [@"{\"address\":\"4other\",\"viewKey\":\"vk\",\"spendKey\":\"sk\",\"restoreHeight\":7}"
                    dataUsingEncoding:NSUTF8StringEncoding];
                NSData *record = [INKSecureStorage encryptData:json
                    withPassphrase:[INKWalletStore cachePassphraseFrom:kINKFilePassphrase]];
                XCTAssertTrue([record writeToFile:[self keyFilePathOf:store] atomically:YES]);
            } else {
                XCTAssertTrue([store saveMnemonic:kINKFileSeed address:@"4other" viewKey:@"vk" spendKey:@"sk"
                                    restoreHeight:7 withPassphrase:kINKFilePassphrase]);
            }
            XCTAssertEqualObjects([store loadCachedKeysWithPassphrase:kINKFilePassphrase][INKRestoreHeightKey], @7);
            UINavigationController *nav = [[UINavigationController alloc] init];
            INKMainViewController *main = [self unlockWith:kINKFilePassphrase in:nav];
            XCTAssertNotNil(main.wallet);
            XCTAssertEqualObjects(main.walletAddress, kINKFileAddress);
            XCTAssertEqual(main.restoreHeight, 0ull, @"old: %@", old);
            [main.wallet close];
            XCTAssertFalse([store needsSavingAgain]);
            XCTAssertEqualObjects([store loadCachedKeysWithPassphrase:kINKFilePassphrase],
                (@{@"address": kINKFileAddress, @"viewKey": kINKFileViewKey, @"spendKey": kINKFileSpendKey,
                   INKRestoreHeightKey: @0}), @"old: %@", old);
        }
    }];
}

- (void)testUnlockingDoesNotConvertWhileTheKeyFileCannotBeRead {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self putFilesOfTheOlderFormatIn:store];
        const char *path = [[self keyFilePathOf:store] fileSystemRepresentation];
        XCTAssertEqual(chmod(path, 0), 0);
        UINavigationController *nav = [[UINavigationController alloc] init];
        INKMainViewController *main = [self unlockWith:kINKFilePassphrase in:nav];
        XCTAssertNotNil(main.wallet);
        XCTAssertTrue(main.restoreHeightUnknown);
        [main.wallet close];
        XCTAssertEqual(chmod(path, 0600), 0, @"The file is still there");
        [self assertFilesOfTheOlderFormatAreIn:store];

        main = [self unlockWith:kINKFilePassphrase in:nav];
        XCTAssertEqual(main.restoreHeight, 3123456ull);
        XCTAssertFalse(main.restoreHeightUnknown);
        [main.wallet close];
        [self assertTheWalletIsConvertedIn:store];
    }];
}

// monero_c takes seconds. Meanwhile another screen may have erased the wallet.
- (void)testAWipeWhileTheWalletOpensIsNotUndone {
    [self withTemporaryStore:^(INKWalletStore *store) {
        for (NSNumber *withKeys in @[@YES, @NO]) {
            [self putFilesOfTheOlderFormatIn:store];
            if (!withKeys.boolValue) [store clearCachedKeys];
            __block BOOL wiped = NO;
            [self beforeOpening:^{
                XCTAssertTrue([store walletExists], @"Precondition");
                [store wipe];
                wiped = YES;
            } after:nil];
            UINavigationController *nav = [[UINavigationController alloc] init];
            [[[self unlockWith:kINKFilePassphrase in:nav] wallet] close];
            XCTAssertTrue(wiped);
            XCTAssertFalse([store walletExists], @"with keys: %@", withKeys);
            XCTAssertNil([NSData dataWithContentsOfFile:[self keyFilePathOf:store]]);
        }
    }];
}

/// Calls the block each time the spend key of a wallet is read, until the test
/// ends. The unlock screen does that between its two looks at the files.
- (void)beforeTheSpendKeyIsRead:(void (^)(void))block {
    typedef NSString *(*Read)(id, SEL);
    SEL selector = @selector(secretSpendKey);
    Method method = class_getInstanceMethod([INKWallet class], selector);
    Read original = (Read)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^NSString *(id me) {
        block();
        return original(me, selector);
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
}

// Nor may the conversion put the passphrase back that another screen has changed.
- (void)testAPassphraseChangeWhileTheWalletOpensIsNotUndone {
    [self withTemporaryStore:^(INKWalletStore *store) {
        __block NSData *wallet = nil, *keys = nil;
        void (^change)(void) = ^{
            XCTAssertTrue([store saveMnemonic:kINKFileSeed address:kINKFileAddress viewKey:kINKFileViewKey
                spendKey:kINKFileSpendKey restoreHeight:3123456 withPassphrase:@"another passphrase"]);
            wallet = [self walletFileOf:store];
            keys = [NSData dataWithContentsOfFile:[self keyFilePathOf:store]];
        };
        for (NSNumber *afterTheFirstLook in @[@NO, @YES]) {
            [self putFilesOfTheOlderFormatIn:store];
            wallet = keys = nil;
            [self beforeOpening:afterTheFirstLook.boolValue ? nil : change after:nil];
            if (afterTheFirstLook.boolValue) [self beforeTheSpendKeyIsRead:change];
            UINavigationController *nav = [[UINavigationController alloc] init];
            [[[self unlockWith:kINKFilePassphrase in:nav] wallet] close];
            XCTAssertNotNil(wallet);
            XCTAssertNotNil(keys);
            XCTAssertEqualObjects([self walletFileOf:store], wallet, @"after the first look: %@", afterTheFirstLook);
            XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self keyFilePathOf:store]], keys);
            XCTAssertEqualObjects([store loadMnemonicWithPassphrase:@"another passphrase"], kINKFileSeed);
            XCTAssertNil([store loadMnemonicWithPassphrase:kINKFilePassphrase]);
        }
    }];
}

// A wallet whose key record is missing, damaged or that of another wallet is
// saved again whatever its files look like, so they must still be the ones that
// were opened: the wallet file itself has to be the same.
- (void)testAWalletSavedWhileAnotherOneOpensIsNotReplaced {
    [self withTemporaryStore:^(INKWalletStore *store) {
        __block NSData *wallet = nil, *keys = nil;
        void (^remember)(void) = ^{
            wallet = [self walletFileOf:store];
            keys = [NSData dataWithContentsOfFile:[self keyFilePathOf:store]];
        };
        NSDictionary *changes = @{
            @"passphrase changed": ^{
                XCTAssertTrue([store saveMnemonic:kINKFileSeed address:kINKFileAddress viewKey:kINKFileViewKey
                    spendKey:kINKFileSpendKey restoreHeight:3123456 withPassphrase:@"another passphrase"]);
                remember();
            },
            @"wiped, then another wallet": ^{
                [store wipe];
                XCTAssertTrue([store saveMnemonic:@"other seed words" address:@"4other" viewKey:@"vk" spendKey:@"sk"
                                    restoreHeight:7 withPassphrase:@"another passphrase"]);
                remember();
            },
            @"wiped, then another wallet without keys": ^{
                [store wipe];
                XCTAssertTrue([store saveMnemonic:@"other seed words" withPassphrase:kINKFilePassphrase]);
                remember();
            },
            @"wiped": ^{
                [store wipe];
                remember();
            },
        };
        __block void (^whileTheSpendKeyIsRead)(void) = nil;
        [self beforeTheSpendKeyIsRead:^{ if (whileTheSpendKeyIsRead) whileTheSpendKeyIsRead(); }];
        for (NSString *keyRecord in @[@"missing", @"damaged", @"of another wallet"]) {
            for (NSString *change in changes) {
                for (NSNumber *afterTheFirstLook in @[@NO, @YES]) {
                    NSString *what = [NSString stringWithFormat:@"key record %@, %@, after the first look: %@",
                        keyRecord, change, afterTheFirstLook];
                    BOOL stranger = [keyRecord isEqualToString:@"of another wallet"];
                    XCTAssertTrue([store saveMnemonic:kINKFileSeed address:stranger ? @"4other" : kINKFileAddress
                        viewKey:kINKFileViewKey spendKey:kINKFileSpendKey restoreHeight:3123456
                        withPassphrase:kINKFilePassphrase], @"%@", what);
                    if ([keyRecord isEqualToString:@"missing"]) [store clearCachedKeys];
                    if ([keyRecord isEqualToString:@"damaged"]) {
                        NSMutableData *damaged = [NSMutableData dataWithContentsOfFile:[self keyFilePathOf:store]];
                        ((uint8_t *)damaged.mutableBytes)[damaged.length - 1] ^= 1;
                        XCTAssertTrue([damaged writeToFile:[self keyFilePathOf:store] atomically:YES]);
                    }
                    __block BOOL changed = NO;
                    void (^once)(void) = ^{
                        if (!changed) ((void (^)(void))changes[change])();
                        changed = YES;
                    };
                    [self beforeOpening:afterTheFirstLook.boolValue ? nil : once after:nil];
                    whileTheSpendKeyIsRead = afterTheFirstLook.boolValue ? once : nil;
                    UINavigationController *nav = [[UINavigationController alloc] init];
                    [[[self unlockWith:kINKFilePassphrase in:nav] wallet] close];
                    whileTheSpendKeyIsRead = nil;
                    XCTAssertTrue(changed, @"%@", what);
                    XCTAssertEqualObjects([self walletFileOf:store], wallet, @"%@", what);
                    XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self keyFilePathOf:store]], keys, @"%@", what);
                }
            }
        }
    }];
}

// The wallet file is the same, but the key record can no longer be read. It
// holds the only copy of the restore height, so it stays.
- (void)testAKeyFileThatBecomesUnreadableBeforeTheConversionStays {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self putFilesOfTheOlderFormatIn:store];
        const char *path = [[self keyFilePathOf:store] fileSystemRepresentation];
        [self beforeTheSpendKeyIsRead:^{ XCTAssertEqual(chmod(path, 0), 0); }];
        UINavigationController *nav = [[UINavigationController alloc] init];
        INKMainViewController *main = [self unlockWith:kINKFilePassphrase in:nav];
        XCTAssertEqual(main.restoreHeight, 3123456ull);
        [main.wallet close];
        XCTAssertEqual(chmod(path, 0600), 0);
        [self assertFilesOfTheOlderFormatAreIn:store];
    }];
}

- (void)testUnlockWorksWhenTheConversionFails {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self putFilesOfTheOlderFormatIn:store];
        const char *directory = [[[store guardPath] stringByDeletingLastPathComponent] fileSystemRepresentation];
        [self beforeOpening:nil after:^{ XCTAssertEqual(chmod(directory, 0500), 0); }];
        UINavigationController *nav = [[UINavigationController alloc] init];
        INKMainViewController *main = [self unlockWith:kINKFilePassphrase in:nav];
        XCTAssertEqual(chmod(directory, 0700), 0);
        XCTAssertNotNil(main.wallet);
        XCTAssertEqual(main.restoreHeight, 3123456ull);
        XCTAssertFalse(main.restoreHeightUnknown);
        [main.wallet close];
        [self assertFilesOfTheOlderFormatAreIn:store];

        // The next unlock tries again.
        [self beforeOpening:nil after:nil];
        [[[self unlockWith:kINKFilePassphrase in:nav] wallet] close];
        [self assertTheWalletIsConvertedIn:store];
    }];
}

// A save without a spend key has no key record, and the height would be lost.
- (void)testUnlockingDoesNotConvertWithoutASpendKey {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self putFilesOfTheOlderFormatIn:store];
        Method method = class_getInstanceMethod([INKWallet class], @selector(secretSpendKey));
        IMP original = method_setImplementation(method, imp_implementationWithBlock(^NSString *(id me) {
            (void)me;
            return nil;
        }));
        [self addTeardownBlock:^{ method_setImplementation(method, original); }];
        UINavigationController *nav = [[UINavigationController alloc] init];
        INKMainViewController *main = [self unlockWith:kINKFilePassphrase in:nav];
        XCTAssertEqual(main.restoreHeight, 3123456ull);
        [main.wallet close];
        [self assertFilesOfTheOlderFormatAreIn:store];
    }];
}

#pragma mark - The key of the attempt counter is gone

static NSString *const kLostCountText =
    @"The count of wrong passphrases is lost. Wait an hour. Your wallet is unchanged.";

/// Deletes the device key, with nine wrong passphrases counted.
- (void)loseTheDeviceKeyOf:(INKWalletStore *)store {
    INKBruteForceGuard *guard = [self storedGuardOf:store];
    for (int i = 0; i < 9; i++) [guard recordFailedAttempt];
    XCTAssertEqual(SecItemDelete((__bridge CFDictionaryRef)@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"com.phrontizo.inkan",
        (__bridge id)kSecAttrAccount: @"device-key",
    }), (OSStatus)errSecSuccess);
}

- (void)testTheUnlockScreenWaitsAnHourAndSaysWhyWhenTheDeviceKeyIsGone {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        NSData *wallet = [self walletFileOf:store];
        [self loseTheDeviceKeyOf:store];

        // The second screen is that of the app started again.
        for (int i = 0; i < 2; i++) {
            INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
            vc.view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kIPhone4Width, kIPhone4Height)];
            [vc viewDidLoad];
            UILabel *warning = [vc valueForKey:@"warningLabel"], *countdown = [vc valueForKey:@"countdownLabel"];
            XCTAssertEqualObjects([self walletFileOf:store], wallet);
            XCTAssertFalse(warning.hidden);
            XCTAssertEqualObjects(warning.text, kLostCountText);
            XCTAssertLessThanOrEqual([warning sizeThatFits:CGSizeMake(warning.bounds.size.width, CGFLOAT_MAX)].height,
                warning.bounds.size.height, @"It is cut off");
            XCTAssertFalse(CGRectIntersectsRect(warning.frame, countdown.frame));
            XCTAssertFalse(countdown.hidden);
            XCTAssertTrue([countdown.text hasPrefix:@"Try again in 59m"] || [countdown.text hasPrefix:@"Try again in 60m"],
                @"%@", countdown.text);
            XCTAssertLessThanOrEqual(CGRectGetMaxY(((UIView *)[vc valueForKey:@"unlockButton"]).frame),
                kIPhone4Height - kNavBarHeight - kStatusBarHeight);
            XCTAssertFalse([[vc valueForKey:@"unlockButton"] isEnabled]);
            XCTAssertFalse([[vc valueForKey:@"passphraseField"] isEnabled]);
            [vc viewWillDisappear:NO]; // stops the timer
        }

        // The hour ends while the screen is open.
        [[self storedGuardOf:store] setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSinceNow:-3598]];
        INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
        XCTAssertNotNil(vc.view);
        UIButton *unlock = [vc valueForKey:@"unlockButton"];
        XCTAssertFalse(unlock.enabled);
        XCTAssertTrue([self waitUntil:^BOOL{ return unlock.enabled; } timeout:10.0]);
        XCTAssertTrue([[vc valueForKey:@"countdownLabel"] isHidden]);
        XCTAssertTrue([[vc valueForKey:@"warningLabel"] isHidden], @"It no longer waits");
        NSString *warning = [self warningAfterUnlocking:vc with:@"wrongpass"];
        XCTAssertTrue([warning hasPrefix:@"Incorrect passphrase (1/10"], @"%@", warning);
        XCTAssertTrue(unlock.enabled);
        XCTAssertEqualObjects([self walletFileOf:store], wallet);
    }];
}

- (void)testSettingsWaitsAnHourAndSaysWhyWhenTheDeviceKeyIsGone {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        NSData *wallet = [self walletFileOf:store];
        [self loseTheDeviceKeyOf:store];
        NSUInteger (^derivations)(void) = [self countDerivations];
        UINavigationController *nav = nil;
        INKSettingsViewController *vc = [self settingsScreenIn:&nav];
        for (NSNumber *tag in @[@100, @200]) {
            for (NSString *passphrase in @[@"testpass123", @"wrongpass"]) {
                [alerts removeAllObjects];
                [self answer:tag.integerValue with:passphrase on:vc];
                XCTAssertEqual(alerts.count, (NSUInteger)1);
                XCTAssertTrue([alerts.lastObject rangeOfString:kLostCountText].length > 0, @"%@", alerts);
                XCTAssertTrue([alerts.lastObject rangeOfString:@"Try again in "].length > 0, @"%@", alerts);
                XCTAssertTrue([alerts.lastObject rangeOfString:@"Too many"].location == NSNotFound, @"%@", alerts);
            }
        }
        XCTAssertEqual(derivations(), (NSUInteger)0);
        XCTAssertEqual(nav.topViewController, vc);
        XCTAssertEqualObjects([self walletFileOf:store], wallet);
        XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)0);

        [[vc valueForKey:@"guard"] setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSinceNow:-3601]];
        [alerts removeAllObjects];
        [self answer:100 with:@"wrongpass" on:vc];
        XCTAssertTrue([alerts.lastObject rangeOfString:@"(1/10 attempts)"].length > 0, @"%@", alerts);
        XCTAssertGreaterThan(derivations(), (NSUInteger)0, @"This one is tried");
        XCTAssertEqualObjects([self walletFileOf:store], wallet);
    }];
}

#pragma mark - A phone that cannot keep the count

- (void)testTheUnlockScreenSaysWhenThePhoneCannotKeepTheCount {
    NSString *warningText = @"This phone cannot store the count of wrong passphrases. There is no delay and no wipe.";
    for (NSString *name in @[@"loadDeviceKeyFromKeychain:", @"addDeviceKeyToKeychain:"]) {
        Method method = class_getInstanceMethod([INKBruteForceGuard class], NSSelectorFromString(name));
        XCTAssertTrue(method != NULL);
        IMP original = method_setImplementation(method, imp_implementationWithBlock(^OSStatus(id me, void *key) {
            (void)me; (void)key;
            return -34018; // errSecMissingEntitlement
        }));
        [self addTeardownBlock:^{ method_setImplementation(method, original); }];
    }
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
        XCTAssertNotNil(vc.view);
        UILabel *warning = [vc valueForKey:@"warningLabel"];
        XCTAssertFalse(warning.hidden);
        XCTAssertEqualObjects(warning.text, warningText);
        XCTAssertLessThanOrEqual([warning sizeThatFits:CGSizeMake(kIPhone4Width - 40.0, CGFLOAT_MAX)].height,
            warning.bounds.size.height);
        XCTAssertTrue([[self warningAfterUnlocking:vc with:@"wrongpass"] hasPrefix:@"Incorrect passphrase (1/10"],
            @"A wrong passphrase matters more");
    }];
}

// There is a count, but its key is gone and the Keychain takes no new one. Inkan
// then refuses every passphrase, for good if the Keychain never works again.
- (void)testScreensSayWhenTheKeychainKeepsAnyPassphraseFromBeingChecked {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        NSData *wallet = [self walletFileOf:store];
        [self loseTheDeviceKeyOf:store];
        Method method = class_getInstanceMethod([INKBruteForceGuard class], NSSelectorFromString(@"addDeviceKeyToKeychain:"));
        XCTAssertTrue(method != NULL);
        IMP original = method_setImplementation(method, imp_implementationWithBlock(^OSStatus(id me, void *key) {
            (void)me; (void)key;
            return -34018; // errSecMissingEntitlement
        }));
        [self addTeardownBlock:^{ method_setImplementation(method, original); }];

        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        unlock.view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kIPhone4Width, kIPhone4Height)];
        [unlock viewDidLoad];
        UINavigationController *nav = nil;
        INKSettingsViewController *settings = [self settingsScreenIn:&nav];
        NSString *warning = [self warningAfterUnlocking:unlock with:@"testpass123"]; // checks that it fits
        XCTAssertLessThanOrEqual(CGRectGetMaxY(((UIView *)[unlock valueForKey:@"unlockButton"]).frame),
            kIPhone4Height - kNavBarHeight - kStatusBarHeight);
        [self answer:100 with:@"testpass123" on:settings];
        [self answer:200 with:@"testpass123" on:settings];
        XCTAssertEqual(alerts.count, (NSUInteger)2);
        for (NSString *said in @[warning ?: @"", alerts.firstObject ?: @"", alerts.lastObject ?: @""]) {
            for (NSString *part in @[@"Keychain does not work", @"Nothing has been erased", @"Restart the phone",
                                     @"25 words restore the wallet on another device"]) {
                XCTAssertTrue([said rangeOfString:part].length > 0, @"'%@' not in: %@", part, said);
            }
            for (NSString *part in @[@"free up space", @"wipe", @"incorrect", @"Restart Inkan"]) {
                XCTAssertTrue([said rangeOfString:part].location == NSNotFound, @"'%@' in: %@", part, said);
            }
        }
        XCTAssertEqualObjects([self walletFileOf:store], wallet);
    }];
}

// A full disk, or a counter that cannot be replaced. If that never changes, Inkan
// refuses every passphrase, so the screens must say what is left.
- (void)testScreensSayWhatHelpsWhenAnAttemptCannotBeRecorded {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        const char *dir = [[[store guardPath] stringByDeletingLastPathComponent] fileSystemRepresentation];
        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        unlock.view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kIPhone4Width, kIPhone4Height)];
        [unlock viewDidLoad];
        UINavigationController *nav = nil;
        INKSettingsViewController *settings = [self settingsScreenIn:&nav];
        XCTAssertEqual(chmod(dir, 0500), 0);
        NSString *warning = [self warningAfterUnlocking:unlock with:@"testpass123"]; // checks that it fits
        UILabel *label = [unlock valueForKey:@"warningLabel"];
        label.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:label.font.pointSize]; // as on iOS 7
        XCTAssertLessThanOrEqual([label sizeThatFits:CGSizeMake(kIPhone4Width - 40.0, CGFLOAT_MAX)].height,
            label.bounds.size.height);
        [self answer:100 with:@"testpass123" on:settings];
        [self answer:200 with:@"testpass123" on:settings];
        XCTAssertEqual(chmod(dir, 0700), 0);
        XCTAssertEqual(alerts.count, (NSUInteger)2);
        for (NSString *said in @[warning ?: @"", alerts.firstObject ?: @"", alerts.lastObject ?: @""]) {
            for (NSString *part in @[@"Not checked", @"Nothing has been erased", @"Free up space", @"restart the phone",
                                     @"25 words restore the wallet"]) {
                XCTAssertTrue([said rangeOfString:part].length > 0, @"'%@' not in: %@", part, said);
            }
            for (NSString *part in @[@"Keychain", @"wipe", @"corrupt", @"import", @"incorrect"]) {
                XCTAssertTrue([said rangeOfString:part].location == NSNotFound, @"'%@' in: %@", part, said);
            }
        }
    }];
}

// The hour passes on the screen, and ends at once if the counter can be read again.
- (void)testTheUnlockScreenWaitsForACounterThatCannotBeRead {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        for (int i = 0; i < 2; i++) [[self storedGuardOf:store] recordFailedAttempt];
        const char *counter = [[store guardPath] fileSystemRepresentation];
        XCTAssertEqual(chmod(counter, 0), 0);
        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:unlock];
        XCTAssertNotNil(unlock.view);
        UILabel *countdown = [unlock valueForKey:@"countdownLabel"], *warning = [unlock valueForKey:@"warningLabel"];
        UIButton *button = [unlock valueForKey:@"unlockButton"];
        XCTAssertFalse(countdown.hidden);
        XCTAssertFalse(button.enabled);
        XCTAssertTrue([warning.text hasPrefix:@"The count of wrong passphrases is lost."], @"%@", warning.text);

        XCTAssertEqual(chmod(counter, 0600), 0);
        XCTAssertTrue([self waitUntil:^BOOL{ return button.enabled; } timeout:10.0]);
        XCTAssertTrue(countdown.hidden);
        XCTAssertTrue(warning.hidden);
        XCTAssertEqual([[unlock valueForKey:@"guard"] failedAttemptCount], (NSInteger)2);
        XCTAssertEqual(nav.topViewController, unlock);
    }];
}

- (void)testTheUnlockScreenShowsNoWarningWhenTheCountIsKept {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
        XCTAssertNotNil(vc.view);
        XCTAssertTrue([[vc valueForKey:@"warningLabel"] isHidden]);
    }];
}

// Coming back to the app while an operation is still running on the wallet
// that was open: opening the wallet again has to wait for it, off the main
// thread and with the spinner showing.
- (void)testUnlockWaitsForAnotherWalletsCallWithTheSpinnerShowing {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        INKHeldWallet *held = [[INKHeldWallet alloc] initNewWalletWithPassword:@""];
        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:unlock];
        XCTAssertNotNil(unlock.view);
        ((UITextField *)[unlock valueForKey:@"passphraseField"]).text = @"testpass123";

        XCTAssertTrue([held holdACall]);
        [self tap:@"Unlock" in:unlock];
        XCTAssertTrue([self waitUntil:^BOOL{
            return [INKWallet threadsWaitingForMonero] == 1 || nav.topViewController != unlock;
        } timeout:15.0], @"Unlocking should reach the wallet");
        XCTAssertEqual(nav.topViewController, unlock,
            @"The wallet was opened while another wallet's call was in monero_c");
        UIActivityIndicatorView *spinner = [unlock valueForKey:@"loadingSpinner"];
        XCTAssertTrue(spinner.isAnimating && [spinner isDescendantOfView:unlock.view]);

        XCTAssertTrue([held letGo], @"The main thread must not wait for the call");
        XCTAssertTrue([self waitUntil:^BOOL{
            return [nav.topViewController isKindOfClass:[INKMainViewController class]];
        } timeout:30.0], @"The wallet should open once the call has ended");
        [held close];
    }];
}

// Issue 477: INKZeroString no-op on immutable NSString — secrets not zeroed.
// createWalletOnThread: extracts mnemonic and passphrase from an NSDictionary.
// NSDictionary retains values as-is; loadMnemonicWithPassphrase: and
// passphraseField.text both return immutable NSString. INKZeroString skips
// immutable strings, so the secrets were left in heap memory.
// Fix: extract via mutableCopy inside createWalletOnThread: so INKZeroString
// always operates on a mutable buffer it can overwrite.
//
// This test verifies the fix by swizzling -replaceCharactersInRange:withString:
// to detect whether the mnemonic and passphrase buffers were overwritten with
// zeros during the call. Before the fix, immutable strings are passed to
// INKZeroString and nothing is overwritten; after the fix, mutable copies are
// made inside the method and INKZeroString zeroes them, triggering the swizzle.
//
// The hook records an overwrite only when (a) the string being changed holds
// the mnemonic or the passphrase, (b) the whole string is replaced by U+0000
// characters, as INKZeroString does, and (c) the original implementation
// returns normally. (c) matters: INKZeroString also calls this method on an
// immutable string, where it raises and nothing is overwritten, so merely
// seeing the call does not prove the secret was zeroed.
static BOOL gMnemonicZeroed = NO;
static BOOL gPassphraseZeroed = NO;
static NSString *gExpectedMnemonic = nil;
static NSString *gExpectedPassphrase = nil;
static IMP gOriginalReplaceCharsIMP = NULL;
static BOOL INKTest_isZeroFill(NSString *s, NSUInteger length) {
    if (s.length != length) return NO;
    for (NSUInteger i = 0; i < length; i++) {
        if ([s characterAtIndex:i] != 0) return NO;
    }
    return YES;
}
static void INKTest_replaceCharactersInRange_stub(id self_arg, SEL _cmd,
    NSRange range, NSString *aString) {
    __unsafe_unretained NSString *current = self_arg;
    BOOL zeroesWholeString = range.location == 0 && range.length > 0 &&
        range.length == current.length && INKTest_isZeroFill(aString, range.length);
    BOOL isMnemonic = zeroesWholeString && [current isEqualToString:gExpectedMnemonic];
    BOOL isPassphrase = zeroesWholeString && [current isEqualToString:gExpectedPassphrase];
    ((void (*)(id, SEL, NSRange, NSString *))gOriginalReplaceCharsIMP)(
        self_arg, _cmd, range, aString);
    // Only reached if the overwrite succeeded (an immutable string raises).
    if (isMnemonic) gMnemonicZeroed = YES;
    if (isPassphrase) gPassphraseZeroed = YES;
}

- (void)testCreateWalletOnThreadZeroesMnemonicWhenPassedImmutableDictValues {
    // Simulate the production path: NSDictionary values are immutable NSString
    // instances (as returned by loadMnemonicWithPassphrase: and
    // passphraseField.text). Before issue-477 fix, INKZeroString would skip
    // these strings. After the fix, createWalletOnThread: makes mutableCopy
    // of each string, so INKZeroString operates on mutable buffers it can zero.

    // Swizzle INKWallet to avoid monero_c (requires 4 MB stack, crashes on
    // main thread — issue 379).
    Method walletMethod = class_getInstanceMethod([INKWallet class],
        @selector(initFromMnemonic:password:));
    IMP walletOriginalIMP = method_getImplementation(walletMethod);
    method_setImplementation(walletMethod, (IMP)INKWallet_initFromMnemonic_stub);

    // Pass genuinely immutable NSString values — the same type that NSDictionary
    // stores when the caller does NOT use mutableCopy (i.e. production path).
    NSString *immutableMnemonic =
        @"abandon abandon abandon abandon abandon abandon "
         "abandon abandon abandon abandon abandon about";
    NSString *immutablePassphrase = @"test-passphrase";
    gExpectedMnemonic = immutableMnemonic;
    gExpectedPassphrase = immutablePassphrase;
    gMnemonicZeroed = NO;
    gPassphraseZeroed = NO;

    // Swizzle -replaceCharactersInRange:withString: to detect INKZeroString's
    // overwrite. NSMutableString is a class cluster: -mutableCopy returns a
    // private concrete subclass (__NSCFString) that overrides this method, so
    // the swizzle must go on that concrete class — on NSMutableString itself
    // it never fires.
    Class concreteMutableString = object_getClass([@"" mutableCopy]);
    Method replaceMethod = class_getInstanceMethod(concreteMutableString,
        @selector(replaceCharactersInRange:withString:));
    gOriginalReplaceCharsIMP = method_getImplementation(replaceMethod);
    method_setImplementation(replaceMethod,
        (IMP)INKTest_replaceCharactersInRange_stub);

    // Create the unlock VC inside a nav controller so dispatch_async to main
    // queue has somewhere to run.
    INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:vc];
    UIWindow *window = [[UIWindow alloc]
        initWithFrame:CGRectMake(0, 0, kIPhone4Width, kIPhone4Height)];
    window.rootViewController = nav;
    [window makeKeyAndVisible];

    NSDictionary *params = @{@"mnemonic": immutableMnemonic,
                             @"passphrase": immutablePassphrase};
    [vc createWalletOnThread:params];

    // Pump the runloop so the dispatch_async block on the main queue completes.
    [[NSRunLoop currentRunLoop] runUntilDate:
        [NSDate dateWithTimeIntervalSinceNow:0.5]];

    // Restore both swizzles before asserting.
    method_setImplementation(walletMethod, walletOriginalIMP);
    method_setImplementation(replaceMethod, (IMP)gOriginalReplaceCharsIMP);

    gExpectedMnemonic = nil;
    gExpectedPassphrase = nil;

    // Both secrets must have been overwritten with zeros, proving that
    // createWalletOnThread: made mutableCopy of the dict values and zeroed them.
    XCTAssertTrue(gMnemonicZeroed,
        @"INKZeroString must zero the mutable copy of the mnemonic even when "
        @"the dict value is an immutable NSString (issue 477)");
    XCTAssertTrue(gPassphraseZeroed,
        @"INKZeroString must zero the mutable copy of the passphrase even when "
        @"the dict value is an immutable NSString (issue 477)");
}

#pragma mark - Secrets are handed on and overwritten once

/// The strings that wallets give out for their seed, view key and spend key, by the
/// name of the method, until the test ends. Wallets give none that `without` names.
- (NSMutableDictionary *)recordSecretsWithout:(NSString *)without {
    NSMutableDictionary *given = [NSMutableDictionary dictionary];
    for (NSString *name in @[@"mnemonic", @"secretViewKey", @"secretSpendKey"]) {
        SEL selector = NSSelectorFromString(name);
        Method method = class_getInstanceMethod([INKWallet class], selector);
        NSString *(*original)(id, SEL) = (NSString *(*)(id, SEL))method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^NSString *(id me) {
            NSString *secret = [name isEqualToString:without] ? nil : original(me, selector);
            @synchronized(given) {
                if (secret) given[name] = secret;
            }
            return secret;
        }));
        [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
    }
    return given;
}

/// The strings that the store is given as the passphrase of a new wallet, until the
/// test ends.
- (NSMutableArray *)recordPassphrasesOfNewWallets {
    NSMutableArray *given = [NSMutableArray array];
    SEL selector = @selector(saveNewMnemonic:address:viewKey:spendKey:restoreHeight:backedUp:withPassphrase:);
    Method method = class_getInstanceMethod([INKWalletStore class], selector);
    typedef BOOL (*Save)(id, SEL, id, id, id, id, uint64_t, BOOL, id);
    Save original = (Save)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(
        ^BOOL(id me, id seed, id address, id view, id spend, uint64_t height, BOOL backedUp, id passphrase) {
            XCTAssertEqualObjects(passphrase, @"testpass123");
            [given addObject:passphrase];
            return original(me, selector, seed, address, view, spend, height, backedUp, passphrase);
        }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
    return given;
}

/// Whether nothing is left in any of the strings.
- (BOOL)areErased:(NSDictionary *)secrets {
    @synchronized(secrets) {
        for (NSString *name in secrets) {
            if ([(NSString *)secrets[name] length] > 0) return NO;
        }
    }
    return secrets.count > 0;
}

- (void)typePassphraseIn:(UIViewController *)vc {
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextField class]]) ((UITextField *)sub).text = @"testpass123";
    }
}

/// The screen that asks for the passphrase of a wallet that has just been made or
/// imported.
- (INKSetPassphraseViewController *)setPassphraseAfterImporting:(NSString *)seed in:(UINavigationController *)nav {
    UIViewController *first = seed ? [[INKImportMnemonicViewController alloc] init]
                                   : [[INKCreateWalletViewController alloc] init];
    nav.viewControllers = @[first];
    if (seed) {
        [self enterMnemonic:seed height:@"3123456" andTapImportOn:(INKImportMnemonicViewController *)first];
    } else {
        XCTAssertNotNil(first.view);
        [(INKCreateWalletViewController *)first finishGeneration];
    }
    XCTAssertTrue([self waitUntil:^BOOL{ return nav.viewControllers.count == 2; } timeout:30.0]);
    XCTAssertTrue([nav.topViewController isKindOfClass:[INKSetPassphraseViewController class]]);
    return (INKSetPassphraseViewController *)nav.topViewController;
}

- (void)testTheSecretsOfANewOrImportedWalletAreHandedOnWithoutCopiesAndErased {
    for (NSString *seed in @[kINKTestValidSeed, @""]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            BOOL importing = seed.length > 0;
            NSMutableDictionary *given = [self recordSecretsWithout:nil];
            NSMutableArray *passphrases = [self recordPassphrasesOfNewWallets];
            UINavigationController *nav = [[UINavigationController alloc] init];
            INKSetPassphraseViewController *set = [self setPassphraseAfterImporting:importing ? seed : nil in:nav];
            NSDictionary *secrets = [given copy];
            NSString *words = [secrets[@"mnemonic"] copy], *spendKey = [secrets[@"secretSpendKey"] copy];
            XCTAssertEqual(words.length > 0 && spendKey.length == 64, YES);
            XCTAssertTrue((id)set.mnemonic == secrets[@"mnemonic"]);
            XCTAssertTrue((id)set.cachedViewKey == secrets[@"secretViewKey"]);
            XCTAssertTrue((id)set.cachedSpendKey == secrets[@"secretSpendKey"]);

            [self typePassphraseIn:set];
            [self tap:@"Set Passphrase" in:set];
            XCTAssertTrue([self waitUntil:^BOOL{ return nav.topViewController != set; } timeout:30.0]);
            XCTAssertEqualObjects([store loadMnemonicWithPassphrase:@"testpass123"], words);
            XCTAssertEqualObjects([store loadCachedKeysWithPassphrase:@"testpass123"][@"spendKey"], spendKey);
            XCTAssertEqualObjects(passphrases, @[@""], @"Erased after the save");
            if (!importing) {
                INKMnemonicBackupViewController *backup = (INKMnemonicBackupViewController *)nav.topViewController;
                XCTAssertTrue((id)backup.mnemonic == secrets[@"mnemonic"]);
                XCTAssertNotNil(backup.view);
                [self tap:@"I've Written It Down" in:backup];
                XCTAssertNil(backup.mnemonic);
                XCTAssertNotNil(nav.topViewController.view); // starts to read the view key
            }
            XCTAssertTrue([self waitUntil:^BOOL{ return [self areErased:secrets]; } timeout:30.0], @"%@", seed);
        }];
    }
}

- (void)testLeavingTheScreensOfAWalletThatIsNotSavedErasesItsSecrets {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableDictionary *given = [self recordSecretsWithout:nil];
        UINavigationController *nav = [[UINavigationController alloc] init];
        INKSetPassphraseViewController *set = [self setPassphraseAfterImporting:kINKTestValidSeed in:nav];
        XCTAssertFalse([self areErased:given]);
        [set viewWillDisappear:NO];
        XCTAssertTrue([self areErased:given]);
        XCTAssertNil(set.mnemonic);

        // The screen that derived them has been left before the end.
        [given removeAllObjects];
        INKImportMnemonicViewController *import = [[INKImportMnemonicViewController alloc] init];
        nav.viewControllers = @[import];
        [self enterMnemonic:kINKTestValidSeed height:@"0" andTapImportOn:import];
        nav.viewControllers = @[[[UIViewController alloc] init]];
        XCTAssertTrue([self waitForImportDerivation:import]);
        XCTAssertTrue([self waitUntil:^BOOL{ return [self areErased:given]; } timeout:5.0]);
        XCTAssertFalse([store walletExists]);
    }];
}

// The derivation may have to wait for another wallet's call before it reads the seed.
- (void)testLeavingTheImportScreenLeavesTheSeedInUseAlone {
    __block NSString *used = nil, *atTheEnd = nil;
    SEL selector = @selector(initFromMnemonic:password:seedRejected:);
    Method method = class_getInstanceMethod([INKWallet class], selector);
    typedef id (*Open)(__attribute__((ns_consumed)) id, SEL, NSString *, NSString *, BOOL *) __attribute__((ns_returns_retained));
    Open original = (Open)method_getImplementation(method);
    dispatch_semaphore_t reached = dispatch_semaphore_create(0), left = dispatch_semaphore_create(0);
    method_setImplementation(method, imp_implementationWithBlock(
        ^id(__attribute__((ns_consumed)) id me, NSString *seed, NSString *password, BOOL *rejected)
            __attribute__((ns_returns_retained)) {
            used = seed;
            dispatch_semaphore_signal(reached);
            dispatch_semaphore_wait(left, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
            atTheEnd = [NSString stringWithString:seed];
            return original(me, selector, seed, password, rejected);
        }));
    INKImportMnemonicViewController *import = [[INKImportMnemonicViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:import];
    [self enterMnemonic:kINKTestValidSeed height:@"0" andTapImportOn:import];
    XCTAssertEqual(dispatch_semaphore_wait(reached, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)), 0);
    [import viewWillDisappear:NO];
    nav.viewControllers = @[[[UIViewController alloc] init]];
    dispatch_semaphore_signal(left);
    XCTAssertTrue([self waitForImportDerivation:import]);
    method_setImplementation(method, (IMP)original);
    XCTAssertEqualObjects(atTheEnd, kINKTestValidSeed);
    XCTAssertEqual(used.length, (NSUInteger)0, @"Erased by the thread that used it");
}

// monero_c takes a word by its first letters. What is stored is copied by hand one
// day, for another wallet that may be stricter.
- (void)testAnImportedSeedIsStoredAsWholeWords {
    NSMutableArray *shortened = [NSMutableArray array], *misspelt = [NSMutableArray array];
    for (NSString *word in [kINKTestValidSeed componentsSeparatedByString:@" "]) {
        [shortened addObject:word.length > 4 ? [word substringToIndex:4] : word];
        [misspelt addObject:[word stringByAppendingString:@"x"]];
    }
    INKWallet *expected = [[INKWallet alloc] initFromMnemonic:kINKTestValidSeed password:@""];
    NSString *address = expected.primaryAddress;
    [expected close];
    XCTAssertEqual(address.length, (NSUInteger)95);
    for (NSArray *typed in @[shortened, misspelt]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            UINavigationController *nav = [[UINavigationController alloc] init];
            INKSetPassphraseViewController *set =
                [self setPassphraseAfterImporting:[typed componentsJoinedByString:@" "] in:nav];
            XCTAssertEqualObjects(set.cachedAddress, address, @"The wallet of the seed as typed");
            [self typePassphraseIn:set];
            [self tap:@"Set Passphrase" in:set];
            XCTAssertTrue([self waitUntil:^BOOL{ return nav.topViewController != set; } timeout:30.0]);
            NSString *stored = [store loadMnemonicWithPassphrase:@"testpass123"];
            XCTAssertEqualObjects(stored, kINKTestValidSeed);
            INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:stored password:@""];
            XCTAssertEqualObjects(wallet.primaryAddress, address);
            [wallet close];
        }];
    }
}

- (void)testAWalletWithoutItsWordsIsNotImported {
    NSMutableDictionary *given = [self recordSecretsWithout:@"mnemonic"];
    INKImportMnemonicViewController *import = [[INKImportMnemonicViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:import];
    [self enterMnemonic:kINKTestValidSeed height:@"0" andTapImportOn:import];
    XCTAssertTrue([self waitForImportDerivation:import]);
    XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1);
    NSString *error = [self visibleErrorLabelIn:import].text;
    XCTAssertTrue([error hasPrefix:@"Could not open the wallet."], @"%@", error);
    XCTAssertTrue([self areErased:given]);
}

#pragma mark - Mnemonic backup wording

- (void)testMnemonicBackupTellsUserToWriteDown25Words {
    INKMnemonicBackupViewController *vc = [[INKMnemonicBackupViewController alloc] init];
    vc.mnemonic = [kINKTestValidSeed mutableCopy];
    [vc loadView];
    [vc viewDidLoad];

    BOOL found = NO;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            if (!lbl.hidden && [lbl.text isEqualToString:
                    @"Write these 25 words down on paper.\nNever store digitally."]) {
                found = YES;
            }
        }
    }
    XCTAssertTrue(found, @"The backup screen must ask for all 25 words to be written down");
}

#pragma mark - INKZeroCString

// monero_c returns secrets (keys, seed) in C buffers; INKWallet zeroes them
// with INKZeroCString before releasing them.
- (void)testZeroCStringOverwritesAllBytes {
    char buf[] = "secret-material";
    size_t len = strlen(buf);
    INKZeroCString(buf);
    for (size_t i = 0; i < len; i++) {
        XCTAssertEqual(buf[i], 0, @"Byte %zu was not zeroed", i);
    }
    INKZeroCString(NULL);  // must be a no-op, not a crash
}

#pragma mark - Security: Mnemonic cleanup (Finding 3)

- (void)testSetPassphraseNilsMnemonicOnDisappear {
    INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
    vc.mnemonic = [@"test mnemonic words for security" mutableCopy];
    vc.cachedAddress = @"4TestAddr";
    vc.cachedViewKey = [@"abc" mutableCopy];
    vc.cachedSpendKey = [@"def" mutableCopy];
    [vc loadView];
    [vc viewDidLoad];
    XCTAssertNotNil(vc.mnemonic);

    [vc viewWillDisappear:NO];
    XCTAssertNil(vc.mnemonic, @"Mnemonic should be cleared on disappear");
    XCTAssertNil(vc.cachedAddress, @"Cached address should be cleared");
    XCTAssertNil(vc.cachedViewKey, @"Cached view key should be cleared");
    XCTAssertNil(vc.cachedSpendKey, @"Cached spend key should be cleared");
}

- (void)testMnemonicBackupNilsMnemonicOnDisappear {
    INKMnemonicBackupViewController *vc = [[INKMnemonicBackupViewController alloc] init];
    vc.mnemonic = [@"test mnemonic words" mutableCopy];
    [vc loadView];
    [vc viewDidLoad];

    [vc viewWillDisappear:NO];
    XCTAssertNil(vc.mnemonic, @"Mnemonic should be cleared on disappear");
}

- (void)testMnemonicBackupOverwritesTheSeedOnDisappear {
    INKMnemonicBackupViewController *vc = [[INKMnemonicBackupViewController alloc] init];
    NSMutableString *seed = [kINKTestValidSeed mutableCopy];
    vc.mnemonic = seed;
    XCTAssertNotNil(vc.view);
    XCTAssertEqualObjects(seed, kINKTestValidSeed);
    [vc viewWillDisappear:NO];
    XCTAssertEqual(seed.length, (NSUInteger)0);
    XCTAssertNil(vc.mnemonic);
}

- (void)testMnemonicBackupHandsTheSeedOnWhenTheUserIsDone {
    INKMnemonicBackupViewController *vc = [[INKMnemonicBackupViewController alloc] init];
    NSMutableString *seed = [kINKTestValidSeed mutableCopy];
    vc.mnemonic = seed;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    XCTAssertNotNil(vc.view);
    [vc performSelector:@selector(doneTapped)];
    INKExportViewKeyViewController *next = (INKExportViewKeyViewController *)nav.topViewController;
    XCTAssertTrue([next isKindOfClass:[INKExportViewKeyViewController class]]);
    [vc viewWillDisappear:NO];
    XCTAssertTrue(next.mnemonic == seed);
    XCTAssertEqualObjects(seed, kINKTestValidSeed);
    XCTAssertNil(vc.mnemonic);
}

#pragma mark - Security: Same passphrase check (Finding 4)

- (void)testChangePassRejectsSamePassphrase {
    NSString *tmpDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
        withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    [store saveMnemonic:@"test mnemonic" withPassphrase:@"samepass"];

    NSData *encBefore = [NSData dataWithContentsOfFile:
        [tmpDir stringByAppendingPathComponent:@"wallet.enc"]];

    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4test";
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];
    [vc setValue:store forKey:@"walletStore"];
    [vc setValue:[self storedGuardOf:store] forKey:@"guard"];

    id<UIAlertViewDelegate> delegate = (id<UIAlertViewDelegate>)vc;

    // Step 1: enter old passphrase
    UIAlertView *step1 = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
    step1.alertViewStyle = UIAlertViewStyleSecureTextInput;
    step1.tag = 200;
    [[step1 textFieldAtIndex:0] setText:@"samepass"];
    [delegate alertView:step1 clickedButtonAtIndex:1];
    // The later steps need what the background check finds (issue 529).
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc]);

    // Step 2: enter SAME passphrase as new
    UIAlertView *step2 = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
    step2.alertViewStyle = UIAlertViewStyleSecureTextInput;
    step2.tag = 201;
    [[step2 textFieldAtIndex:0] setText:@"samepass"];
    [delegate alertView:step2 clickedButtonAtIndex:1];

    // Step 3: confirm (with fix, state was cleared so this does nothing)
    UIAlertView *step3 = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Save", nil];
    step3.alertViewStyle = UIAlertViewStyleSecureTextInput;
    step3.tag = 202;
    [[step3 textFieldAtIndex:0] setText:@"samepass"];
    [delegate alertView:step3 clickedButtonAtIndex:1];

    // Wallet file should NOT have been re-encrypted
    NSData *encAfter = [NSData dataWithContentsOfFile:
        [tmpDir stringByAppendingPathComponent:@"wallet.enc"]];
    XCTAssertEqualObjects(encBefore, encAfter,
        @"Wallet should not be re-encrypted when same passphrase is entered");

    [store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

#pragma mark - Security: Minimum passphrase length (Finding 5)

- (void)testSetPassphraseRejectsShortPassphrase {
    INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
    vc.mnemonic = [@"test mnemonic words" mutableCopy];
    [vc loadView];
    [vc viewDidLoad];

    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextField class]]) {
            UITextField *field = (UITextField *)sub;
            if (field.secureTextEntry) {
                field.text = @"short";
            }
        }
    }
    [vc performSelector:@selector(confirmTapped)];

    BOOL foundLengthError = NO;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            if (!lbl.hidden && lbl.text &&
                [lbl.text rangeOfString:@"8 characters"].location != NSNotFound) {
                foundLengthError = YES;
            }
        }
    }
    XCTAssertTrue(foundLengthError, @"Should show error for passphrase shorter than 8 characters");
}

#pragma mark - Security: Screenshot protection (Finding 6)

- (void)testAppDelegateAddsPrivacyOverlayOnResignActive {
    INKAppDelegate *appDel = [[INKAppDelegate alloc] init];
    appDel.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];

    [appDel applicationWillResignActive:[UIApplication sharedApplication]];

    BOOL hasPrivacy = NO;
    for (UIView *sub in appDel.window.subviews) {
        if (sub.tag == 9999) {
            hasPrivacy = YES;
        }
    }
    XCTAssertTrue(hasPrivacy, @"Should add privacy overlay when resigning active");
}

- (void)testAppDelegateRemovesPrivacyOverlayOnBecomeActive {
    INKAppDelegate *appDel = [[INKAppDelegate alloc] init];
    appDel.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];

    [appDel applicationWillResignActive:[UIApplication sharedApplication]];
    [appDel applicationDidBecomeActive:[UIApplication sharedApplication]];

    BOOL hasPrivacy = NO;
    for (UIView *sub in appDel.window.subviews) {
        if (sub.tag == 9999) {
            hasPrivacy = YES;
        }
    }
    XCTAssertFalse(hasPrivacy, @"Privacy overlay should be removed when becoming active");
}

#pragma mark - Security: Clipboard clearing (Finding 7)

// Any program on the phone can read the pasteboard, and replace what is in it
// between copying and pasting. An address leaves the phone as a QR code.
- (void)testTheAddressScreenCopiesNothing {
    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4TestMoneroAddress";
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    XCTAssertNotNil(vc.view);
    [self selectRow:0 of:vc];
    UIViewController *shown = nav.viewControllers.lastObject;
    XCTAssertNotEqual(shown, vc);
    XCTAssertNotNil([self labelIn:shown containing:@"4TestMoneroAddress"]);
    for (UIView *view in [self allSubviewsOf:shown.view]) {
        XCTAssertEqual(view.gestureRecognizers.count, (NSUInteger)0, @"%@", view);
        if (![view isKindOfClass:[UILabel class]]) continue;
        XCTAssertEqual([((UILabel *)view).text rangeOfString:@"copy"].location, (NSUInteger)NSNotFound);
    }
}

- (void)testClipboardNotClearedWhenInkanDidNotCopy {
    [UIPasteboard generalPasteboard].string = @"SomeOtherAppContent";

    INKAppDelegate *appDel = [[INKAppDelegate alloc] init];
    appDel.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];
    appDel.navigationController = [[UINavigationController alloc] init];
    [appDel applicationDidEnterBackground:[UIApplication sharedApplication]];

    NSString *clipString = [UIPasteboard generalPasteboard].string;
    XCTAssertTrue([clipString isEqualToString:@"SomeOtherAppContent"],
        @"Clipboard should NOT be cleared when Inkan did not copy anything");
}

#pragma mark - Security: Clear passphrase after capture

- (void)testUnlockClearsPassphraseFieldOnDisappear {
    INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    UITextField *passphraseField = [vc valueForKey:@"passphraseField"];
    XCTAssertNotNil(passphraseField, @"Precondition: field should exist");
    passphraseField.text = @"sensitivepassphrase";

    [vc viewWillDisappear:NO];

    XCTAssertEqualObjects(passphraseField.text, @"",
        @"Passphrase should be cleared when unlock screen disappears");
}

- (void)testSetPassphraseClearsFieldsOnDisappear {
    INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
    vc.mnemonic = [@"test words" mutableCopy];
    [vc loadView];
    [vc viewDidLoad];

    // Enter passphrases into both fields
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextField class]]) {
            UITextField *field = (UITextField *)sub;
            if (field.secureTextEntry) {
                field.text = @"sensitivedata";
            }
        }
    }

    [vc viewWillDisappear:NO];

    // Passphrase fields should be cleared along with the mnemonic
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextField class]]) {
            UITextField *field = (UITextField *)sub;
            if (field.secureTextEntry) {
                XCTAssertEqualObjects(field.text, @"",
                    @"Passphrase field should be cleared on disappear");
            }
        }
    }
}

- (void)testImportMnemonicClearsTextViewOnDisappear {
    INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
    [vc loadView];
    [vc viewDidLoad];

    // Enter mnemonic text
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextView class]]) {
            ((UITextView *)sub).text = @"abandon abandon abandon test mnemonic words";
            [self restoreHeightFieldOf:vc].text = @"3123456";
            break;
        }
    }

    [vc viewWillDisappear:NO];

    XCTAssertEqualObjects([self restoreHeightFieldOf:vc].text, @"",
        @"A height typed for one seed must not be left for the next");

    // Mnemonic text view should be cleared
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextView class]]) {
            UITextView *tv = (UITextView *)sub;
            XCTAssertEqualObjects(tv.text, @"",
                @"Mnemonic text view should be cleared on disappear");
            break;
        }
    }
}

#pragma mark - Restore height

/// The import screen's one text field. (The seed is entered in a text view.)
- (UITextField *)restoreHeightFieldOf:(INKImportMnemonicViewController *)vc {
    UITextField *field = nil;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if (![sub isKindOfClass:[UITextField class]]) continue;
        XCTAssertNil(field, @"The import screen should have one text field");
        field = (UITextField *)sub;
    }
    XCTAssertNotNil(field, @"The import screen should have a restore height field");
    return field;
}

- (UITextView *)seedTextViewOf:(INKImportMnemonicViewController *)vc {
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextView class]]) return (UITextView *)sub;
    }
    return nil;
}

- (UIButton *)buttonTitled:(NSString *)title in:(UIViewController *)vc {
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UIButton class]] &&
            [[(UIButton *)sub titleForState:UIControlStateNormal] isEqualToString:title]) {
            return (UIButton *)sub;
        }
    }
    XCTFail(@"No button titled %@", title);
    return nil;
}

- (void)tap:(NSString *)title in:(UIViewController *)vc {
    [[self buttonTitled:title in:vc] sendActionsForControlEvents:UIControlEventTouchUpInside];
}

/// The visible error label, or nil. Its text is danger-coloured, but on the
/// import screen it has the lighter red of the words that are not in the list.
- (UILabel *)visibleErrorLabelIn:(UIViewController *)vc {
    UIColor *red = [vc isKindOfClass:[INKImportMnemonicViewController class]] ?
        [INKTheme invalidWordColor] : [INKTheme dangerColor];
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if (![sub isKindOfClass:[UILabel class]]) continue;
        UILabel *label = (UILabel *)sub;
        if (!label.hidden && label.text.length > 0 &&
            [label.textColor isEqual:red]) return label;
    }
    return nil;
}

/// Decodes the QR code shown on the pairing screen and parses its JSON.
- (NSDictionary *)pairingPayloadIn:(UIViewController *)vc {
    __block UIImage *image = nil;
    XCTAssertTrue([self waitUntil:^BOOL{
        for (UIView *sub in [self allSubviewsOf:vc.view]) {
            // The spinner that is there before the code draws itself with one too.
            if ([sub.superview isKindOfClass:[UIActivityIndicatorView class]]) continue;
            if ([sub isKindOfClass:[UIImageView class]] && ((UIImageView *)sub).image) {
                image = ((UIImageView *)sub).image;
            }
        }
        return image != nil;
    } timeout:30.0], @"No QR code on the pairing screen");
    if (!image) return nil;
    CIDetector *detector = [CIDetector detectorOfType:CIDetectorTypeQRCode context:nil
        options:@{CIDetectorAccuracy: CIDetectorAccuracyHigh}];
    NSArray *codes = [detector featuresInImage:[CIImage imageWithCGImage:image.CGImage]];
    XCTAssertEqual(codes.count, (NSUInteger)1);
    NSData *json = [[(CIQRCodeFeature *)codes.firstObject messageString]
        dataUsingEncoding:NSUTF8StringEncoding];
    if (!json) return nil;
    return [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
}

/// Checks the height in the QR code and in the caption under it.
- (void)assertPairingScreen:(UIViewController *)vc showsHeight:(NSNumber *)height {
    XCTAssertTrue([vc isKindOfClass:[INKExportViewKeyViewController class]], @"%@", vc);
    NSDictionary *payload = [self pairingPayloadIn:vc];
    XCTAssertTrue([payload[@"restoreHeight"] isKindOfClass:[NSNumber class]]);
    XCTAssertEqualObjects(payload[@"restoreHeight"], height);
    XCTAssertEqualObjects([NSSet setWithArray:payload.allKeys], ([NSSet setWithArray:
        @[@"label", @"version", @"primaryAddress", @"privateViewKey", @"restoreHeight"]]));

    BOOL captionShowsHeight = NO;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if (![sub isKindOfClass:[UILabel class]]) continue;
        NSString *text = ((UILabel *)sub).text;
        XCTAssertFalse([text rangeOfString:@"Created"].length > 0,
            @"The current date is not the wallet's creation date: %@", text);
        if ([text isEqualToString:[NSString stringWithFormat:@"Restore height: %@", height]]) {
            captionShowsHeight = YES;
        }
    }
    XCTAssertTrue(captionShowsHeight, @"The caption should show restore height %@", height);
}

- (NSString *)utcDateDaysFromNow:(NSInteger)days {
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    fmt.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    fmt.dateFormat = @"yyyy-MM-dd";
    return [fmt stringFromDate:[NSDate dateWithTimeIntervalSinceNow:days * 86400.0]];
}

/// Runs `body` with the app using a new, empty wallet store.
- (void)withTemporaryStore:(void (^)(INKWalletStore *store))body {
    NSString *dir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    INKAppDelegate *appDelegate = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    INKWalletStore *original = appDelegate.walletStore;
    appDelegate.walletStore = [[INKWalletStore alloc] initWithDirectory:dir];
    body(appDelegate.walletStore);
    [appDelegate.walletStore wipe];
    appDelegate.walletStore = original;
    [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
}

- (void)testImportWithUnusableHeightShowsItsErrorKeepsTheSeedAndDerivesNothing {
    NSDictionary *cases = @{
        @"": @"date the wallet was created",
        @"   ": @"date the wallet was created",
        @"last spring": @"digits only",
        @"-1": @"digits only",
        @"2026-02-31": @"no such date",
        [self utcDateDaysFromNow:3]: @"in the future",
        @"999999999": @"above the current chain",
        [@"" stringByPaddingToLength:400 withString:@"9" startingAtIndex:0]: @"above the current chain",
    };
    for (NSString *height in cases) {
        INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        [self enterMnemonic:kINKTestValidSeed height:height andTapImportOn:vc];

        NSString *error = [self visibleErrorLabelIn:vc].text;
        XCTAssertTrue([error rangeOfString:cases[height]].length > 0, @"'%@' gave: %@", height, error);
        XCTAssertEqualObjects([self seedTextViewOf:vc].text, kINKTestValidSeed,
            @"The seed must not have to be typed again");
        XCTAssertEqualObjects([self restoreHeightFieldOf:vc].text, height);

        // Starting derivation locks the text view and the button and adds a
        // spinner before importTapped returns.
        XCTAssertTrue([self seedTextViewOf:vc].editable);
        XCTAssertTrue([self buttonTitled:@"Import" in:vc].enabled);
        for (UIView *sub in [self allSubviewsOf:vc.view]) {
            XCTAssertFalse([sub isKindOfClass:[UIActivityIndicatorView class]],
                @"'%@' must not start key derivation", height);
        }
        XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1);
    }
}

- (void)testImportAcceptsZeroAHeightAndADateAfterAHeightError {
    // 2020-01-01 is estimated at block 2002228, less 21600 blocks (30 days).
    NSDictionary *cases = @{@"0": @0, @"3123456": @3123456, @"2020-01-01": @1980628};
    for (NSString *height in cases) {
        INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        [self enterMnemonic:kINKTestValidSeed height:@"" andTapImportOn:vc];
        XCTAssertNotNil([self visibleErrorLabelIn:vc]);

        // Only the height is corrected; the seed is still there.
        [self restoreHeightFieldOf:vc].text = height;
        [self tap:@"Import" in:vc];
        XCTAssertNil([self visibleErrorLabelIn:vc]);
        XCTAssertFalse([self restoreHeightFieldOf:vc].enabled, @"Locked, like the seed, while deriving");
        XCTAssertTrue([self waitUntil:^BOOL{
            return nav.viewControllers.count == 2;
        } timeout:30.0], @"'%@' should be accepted", height);
        XCTAssertTrue([self restoreHeightFieldOf:vc].enabled);
        INKSetPassphraseViewController *next = (INKSetPassphraseViewController *)nav.topViewController;
        if (![next isKindOfClass:[INKSetPassphraseViewController class]]) continue;
        XCTAssertEqual(next.restoreHeight, [cases[height] unsignedLongLongValue], @"%@", height);
        XCTAssertEqualObjects(next.mnemonic, kINKTestValidSeed);
    }
}

/// Fills in both passphrase fields, taps Set Passphrase and waits for the
/// next screen to replace this one.
- (void)setPassphrase:(NSString *)passphrase in:(UINavigationController *)nav {
    UIViewController *vc = nav.topViewController;
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextField class]]) ((UITextField *)sub).text = passphrase;
    }
    [self tap:@"Set Passphrase" in:vc];
    XCTAssertTrue([self waitUntil:^BOOL{
        return nav.topViewController != vc;
    } timeout:30.0], @"Saving should leave the passphrase screen");
}

/// Unlocks through the unlock screen and returns the main screen it opens.
- (INKMainViewController *)unlockWith:(NSString *)passphrase in:(UINavigationController *)nav {
    INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
    [nav setViewControllers:@[unlock] animated:NO];
    for (UIView *sub in [self allSubviewsOf:unlock.view]) {
        if ([sub isKindOfClass:[UITextField class]]) ((UITextField *)sub).text = passphrase;
    }
    [self tap:@"Unlock" in:unlock];
    XCTAssertTrue([self waitUntil:^BOOL{
        return [nav.topViewController isKindOfClass:[INKMainViewController class]];
    } timeout:60.0], @"Unlock should open the main screen");
    if (![nav.topViewController isKindOfClass:[INKMainViewController class]]) return nil;
    return (INKMainViewController *)nav.topViewController;
}

/// Puts `nav` on screen for the rest of the test. Only then does UIKit tell a
/// screen that another one is covering it.
- (void)showInWindow:(UINavigationController *)nav {
    UIWindow *window = [[UIWindow alloc]
        initWithFrame:CGRectMake(0, 0, kIPhone4Width, kIPhone4Height)];
    [UIView setAnimationsEnabled:NO];
    window.rootViewController = nav;
    [window makeKeyAndVisible];
    [self addTeardownBlock:^{
        window.hidden = YES;
        window.rootViewController = nil;
        [UIView setAnimationsEnabled:YES];
    }];
    [self finishTransitionIn:nav];
}

/// Waits until the screen on top of `nav` has fully appeared.
- (void)finishTransitionIn:(UINavigationController *)nav {
    XCTAssertTrue([self waitUntil:^BOOL{
        return nav.topViewController.viewIfLoaded.window != nil && !nav.transitionCoordinator;
    } timeout:5.0], @"%@ did not appear", nav.topViewController);
}

- (void)goBackIn:(UINavigationController *)nav {
    [self finishTransitionIn:nav];
    [nav popViewControllerAnimated:NO];
    [self finishTransitionIn:nav];
}

/// Taps "Export View Key" on the settings screen on top of `nav`.
- (void)exportViewKeyFromSettingsIn:(UINavigationController *)nav {
    INKSettingsViewController *settings = (INKSettingsViewController *)nav.topViewController;
    XCTAssertTrue([settings isKindOfClass:[INKSettingsViewController class]]);
    UITableView *table = nil;
    for (UIView *sub in [self allSubviewsOf:settings.view]) {
        if ([sub isKindOfClass:[UITableView class]]) table = (UITableView *)sub;
    }
    NSIndexPath *exportRow = [NSIndexPath indexPathForRow:2 inSection:0];
    XCTAssertEqualObjects([table.dataSource tableView:table cellForRowAtIndexPath:exportRow].textLabel.text,
        @"Export View Key");
    [table.delegate tableView:table didSelectRowAtIndexPath:exportRow];
    [self finishTransitionIn:nav];
}

- (void)openSettingsFrom:(INKMainViewController *)main in:(UINavigationController *)nav {
    [self tap:@"Settings" in:main];
    [self finishTransitionIn:nav];
}

- (void)connectFrom:(INKMainViewController *)main in:(UINavigationController *)nav {
    [self tap:@"Connect to Cake Wallet" in:main];
    [self finishTransitionIn:nav];
}

/// Opens the pairing screen both ways an unlocked wallet can, twice each, and
/// always with other screens visited in between.
- (void)assertPairingFromMain:(INKMainViewController *)main in:(UINavigationController *)nav
                  showsHeight:(NSNumber *)height {
    NSString *address = main.wallet.primaryAddress;
    NSString *viewKey = main.wallet.secretViewKey;
    XCTAssertTrue(address && viewKey, @"Precondition");
    [self showInWindow:nav];
    for (NSInteger visit = 0; visit < 2; visit++) {
        [self openSettingsFrom:main in:nav];
        for (NSInteger again = 0; again < 2; again++) {
            [self exportViewKeyFromSettingsIn:nav];
            [self assertPairingScreen:nav.topViewController showsHeight:height];
            [self assertPairingScreen:nav.topViewController showsAddress:address viewKey:viewKey];
            [self goBackIn:nav];
        }
        [self goBackIn:nav];
        XCTAssertEqual(nav.topViewController, main);

        [self connectFrom:main in:nav];
        [self assertPairingScreen:nav.topViewController showsHeight:height];
        [self assertPairingScreen:nav.topViewController showsAddress:address viewKey:viewKey];
        [self goBackIn:nav];
    }
}

- (void)assertPairingScreen:(UIViewController *)vc showsAddress:(NSString *)address viewKey:(NSString *)viewKey {
    NSDictionary *payload = [self pairingPayloadIn:vc];
    XCTAssertEqualObjects(payload[@"primaryAddress"], address);
    XCTAssertEqualObjects(payload[@"privateViewKey"], viewKey);
}

/// Waits for the pairing screen to give up, and checks that it says so, shows
/// no QR code and can be left without marking the wallet as connected.
- (void)assertPairingScreen:(UIViewController *)vc showsErrorAndLeavesFor:(Class)next in:(UINavigationController *)nav {
    XCTAssertTrue([vc isKindOfClass:[INKExportViewKeyViewController class]]);
    [self waitUntil:^BOOL{
        return ![[vc valueForKey:@"spinner"] isAnimating];
    } timeout:30.0];
    UILabel *error = [self visibleErrorLabelIn:vc];
    XCTAssertNotNil(error.text, @"The screen must say that it has no key");
    for (NSString *part in @[@"no QR code", @"has not been changed", @"Restart Inkan"]) {
        XCTAssertTrue([error.text rangeOfString:part].length > 0, @"'%@' not in: %@", part, error.text);
    }
    XCTAssertTrue([error.text rangeOfString:@"space"].location == NSNotFound,
        @"Opening a wallet writes nothing: %@", error.text);
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        XCTAssertFalse([sub isKindOfClass:[UIImageView class]] && ((UIImageView *)sub).image.size.width >= 160.0,
            @"There is no key, so there must be no QR code");
    }
    [self assertLayoutFitsIPhone4:vc name:@"Pairing error"];
    [self tap:@"Close" in:vc];
    XCTAssertTrue([self waitUntil:^BOOL{
        return [nav.topViewController isKindOfClass:next];
    } timeout:5.0], @"%@", nav.topViewController);
    [self finishTransitionIn:nav];
    XCTAssertFalse([[NSUserDefaults standardUserDefaults] boolForKey:INKCakeConnectedKey],
        @"Nothing was paired");
}

- (void)testPairingWithoutAViewKeyShowsAnErrorAndNoQRCode {
    // A closed wallet has no keys to give.
    INKMainViewController *main = [[INKMainViewController alloc] init];
    main.wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];
    main.walletAddress = main.wallet.primaryAddress;
    [main.wallet close];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:main];
    [self showInWindow:nav];

    [self connectFrom:main in:nav];
    [self assertPairingScreen:nav.topViewController showsErrorAndLeavesFor:[INKMainViewController class] in:nav];

    [self openSettingsFrom:main in:nav];
    [self exportViewKeyFromSettingsIn:nav];
    [self assertPairingScreen:nav.topViewController showsErrorAndLeavesFor:[INKSettingsViewController class] in:nav];
}

- (void)testPairingANewWalletShowsAnErrorWhenItCannotBeOpened {
    [self makeMoneroFailToOpen];
    INKMnemonicBackupViewController *backup = [[INKMnemonicBackupViewController alloc] init];
    backup.mnemonic = [kINKTestValidSeed mutableCopy];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:backup];
    [self showInWindow:nav];

    [self tap:@"I've Written It Down" in:backup];
    [self finishTransitionIn:nav];
    [self assertPairingScreen:nav.topViewController showsErrorAndLeavesFor:[INKUnlockViewController class] in:nav];
}

- (void)testImportedWalletIsPairedAtItsOwnHeight {
    [self withTemporaryStore:^(INKWalletStore *store) {
        INKImportMnemonicViewController *import = [[INKImportMnemonicViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:import];
        [self enterMnemonic:kINKTestValidSeed height:@"1234567" andTapImportOn:import];
        XCTAssertTrue([self waitUntil:^BOOL{
            return nav.viewControllers.count == 2;
        } timeout:30.0]);
        [self setPassphrase:@"testpass123" in:nav];
        XCTAssertEqualObjects([store loadCachedKeysWithPassphrase:@"testpass123"][INKRestoreHeightKey], @1234567);

        INKMainViewController *main = [self unlockWith:@"testpass123" in:nav];
        // Unlocking saves the record again.
        XCTAssertEqualObjects([store loadCachedKeysWithPassphrase:@"testpass123"][INKRestoreHeightKey], @1234567);
        if (main) [self assertPairingFromMain:main in:nav showsHeight:@1234567];
        [main.wallet close];
    }];
}

- (void)testNewWalletIsPairedAtTheBuildHeightStoredWhenItWasCreated {
    [self withTemporaryStore:^(INKWalletStore *store) {
        INKCreateWalletViewController *create = [[INKCreateWalletViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:create];
        [create.view layoutIfNeeded];
        [create viewDidAppear:NO];
        XCTAssertTrue([self waitUntil:^BOOL{
            return nav.viewControllers.count == 2;
        } timeout:30.0], @"Wallet generation should reach the passphrase screen");
        [self setPassphrase:@"testpass123" in:nav];
        NSDictionary *record = [store loadCachedKeysWithPassphrase:@"testpass123"];
        XCTAssertEqualObjects(record[INKRestoreHeightKey], @(INK_BUILD_RESTORE_HEIGHT));

        // First-time pairing, straight from the backup screen
        UIViewController *backup = nav.topViewController;
        XCTAssertTrue([backup isKindOfClass:[INKMnemonicBackupViewController class]]);
        [self tap:@"I've Written It Down" in:backup];
        [self assertPairingScreen:nav.topViewController showsHeight:@(INK_BUILD_RESTORE_HEIGHT)];

        // A later app version has a higher build height. Stand in for that by
        // giving the record a lower one: pairing must follow the record.
        XCTAssertTrue([store saveMnemonic:[store loadMnemonicWithPassphrase:@"testpass123"]
            address:record[@"address"] viewKey:record[@"viewKey"] spendKey:record[@"spendKey"]
            restoreHeight:INK_BUILD_RESTORE_HEIGHT - 50000 withPassphrase:@"testpass123"]);
        INKMainViewController *main = [self unlockWith:@"testpass123" in:nav];
        if (main) [self assertPairingFromMain:main in:nav showsHeight:@(INK_BUILD_RESTORE_HEIGHT - 50000)];
        [main.wallet close];
    }];
}

- (void)testWalletSavedWithoutAHeightIsPairedAtZero {
    [self withTemporaryStore:^(INKWalletStore *store) {
        // A seed-only save has no key record at all.
        XCTAssertTrue([store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"]);
        UINavigationController *nav = [[UINavigationController alloc] init];
        INKMainViewController *main = [self unlockWith:@"testpass123" in:nav];
        if (main) [self assertPairingFromMain:main in:nav showsHeight:@0];
        [main.wallet close];
    }];
}

/// The height in the QR code is 0, and the caption says that this is not the
/// saved one.
- (void)assertPairingScreenSaysThatTheSavedHeightIsUnknown:(UIViewController *)vc {
    XCTAssertEqualObjects([self pairingPayloadIn:vc][@"restoreHeight"], @0);
    NSString *note = [self visibleErrorLabelIn:vc].text;
    for (NSString *part in @[@"could not be read", @"whole chain", @"restart Inkan"]) {
        XCTAssertTrue([note rangeOfString:part].length > 0, @"'%@' not in: %@", part, note);
    }
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if (![sub isKindOfClass:[UILabel class]]) continue;
        XCTAssertFalse([((UILabel *)sub).text hasPrefix:@"Restore height:"], @"%@", ((UILabel *)sub).text);
    }
    [self assertLayoutFitsIPhone4:vc name:@"Pairing with an unknown height"];
}

// Unlocking saves a wallet that has no key record. One that is only unreadable at the
// moment holds the only copy of the restore height, so that save must not
// replace it.
- (void)testUnlockingWhileTheKeyFileCannotBeReadKeepsItAndDoesNotPassOffZeroAsTheSavedHeight {
    [self withTemporaryStore:^(INKWalletStore *store) {
        XCTAssertTrue([store saveMnemonic:kINKTestValidSeed address:kINKFileAddress viewKey:@"vk" spendKey:@"sk"
                            restoreHeight:3123456 withPassphrase:@"testpass123"]);
        NSData *walletFile = [self walletFileOf:store];
        NSData *keyFile = [NSData dataWithContentsOfFile:[self keyFilePathOf:store]];
        const char *path = [[self keyFilePathOf:store] fileSystemRepresentation];
        XCTAssertEqual(chmod(path, 0), 0);

        UINavigationController *nav = [[UINavigationController alloc] init];
        INKMainViewController *main = [self unlockWith:@"testpass123" in:nav];
        XCTAssertNotNil(main.wallet, @"The seed is all that is needed to open it");
        [self showInWindow:nav];
        [self connectFrom:main in:nav];
        [self assertPairingScreenSaysThatTheSavedHeightIsUnknown:nav.topViewController];
        [self goBackIn:nav];
        [self openSettingsFrom:main in:nav];
        [self exportViewKeyFromSettingsIn:nav];
        [self assertPairingScreenSaysThatTheSavedHeightIsUnknown:nav.topViewController];
        [main.wallet close];

        XCTAssertEqual(chmod(path, 0600), 0, @"The file is still there");
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self keyFilePathOf:store]], keyFile);
        XCTAssertEqualObjects([self walletFileOf:store], walletFile);
        main = [self unlockWith:@"testpass123" in:nav];
        [self finishTransitionIn:nav];
        [self connectFrom:main in:nav];
        [self assertPairingScreen:nav.topViewController showsHeight:@3123456];
        [main.wallet close];
    }];
}

- (void)testImportHeightFieldErrorAndButtonAreInViewAboveTheKeyboardAt480Points {
    // The iPhone 4's geometry: 416pt below the status and navigation bars. A
    // real navigation controller would add the simulated phone's safe areas
    // (notch and home indicator), which iOS 7 does not have.
    CGFloat navBottom = kStatusBarHeight + kNavBarHeight;
    CGFloat keyboardTop = kIPhone4Height - 216.0;
    INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
    vc.view = [[UIView alloc] initWithFrame:
        CGRectMake(0, navBottom, kIPhone4Width, kIPhone4Height - navBottom)];
    [vc viewDidLoad];
    UIViewController *root = [[UIViewController alloc] init];
    UIWindow *window = [[UIWindow alloc]
        initWithFrame:CGRectMake(0, 0, kIPhone4Width, kIPhone4Height)];
    window.rootViewController = root;
    [root.view addSubview:vc.view];
    [window makeKeyAndVisible];

    UITextField *field = [self restoreHeightFieldOf:vc];
    UIButton *button = [self buttonTitled:@"Import" in:vc];
    UIScrollView *scroll = (UIScrollView *)button.superview;
    scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [window layoutIfNeeded];
    BOOL (^inView)(UIView *) = ^BOOL(UIView *view) {
        CGRect frame = [view.superview convertRect:view.frame toView:window];
        return CGRectGetMinY(frame) >= navBottom && CGRectGetMaxY(frame) <= keyboardTop;
    };

    // Without the keyboard the whole screen fits without scrolling.
    XCTAssertLessThanOrEqual(scroll.contentSize.height, scroll.bounds.size.height);

    [[NSNotificationCenter defaultCenter] postNotificationName:UIKeyboardWillShowNotification
        object:nil userInfo:@{UIKeyboardFrameEndUserInfoKey:
            [NSValue valueWithCGRect:CGRectMake(0, keyboardTop, kIPhone4Width, 216.0)]}];

    // Starting to edit the height brings the field and the button into view.
    XCTAssertNotNil(field.delegate);
    if ([field.delegate respondsToSelector:@selector(textFieldDidBeginEditing:)]) {
        [field.delegate textFieldDidBeginEditing:field];
    }
    XCTAssertTrue(inView(field), @"Field hidden while editing it");
    XCTAssertTrue(inView(button), @"Import button hidden while editing the height");

    // An error is in view too, from wherever the screen was scrolled to, and
    // its whole text fits.
    for (NSString *height in @[@"", @"abc", @"2026-02-31", [self utcDateDaysFromNow:3], @"999999999"]) {
        scroll.contentOffset = CGPointZero;
        [self enterMnemonic:kINKTestValidSeed height:height andTapImportOn:vc];
        UILabel *error = [self visibleErrorLabelIn:vc];
        XCTAssertNotNil(error);
        XCTAssertTrue(inView(field) && inView(error) && inView(button), @"'%@'", height);
        XCTAssertLessThanOrEqual([error sizeThatFits:CGSizeMake(error.bounds.size.width, CGFLOAT_MAX)].height,
            error.bounds.size.height, @"Error text is cut off: %@", error.text);
    }
    window.hidden = YES;
}

#pragma mark - Issue 398: Piconero string-based conversion

- (void)testPiconeroToXMRStringBasicConversion {
    // 1 XMR = 1000000000000 piconero
    NSString *result = [INKReviewTransactionViewController
        xmrStringFromPiconeroString:@"1000000000000"];
    XCTAssertEqualObjects(result, @"1.000000000000",
        @"1 XMR should convert exactly");
}

- (void)testPiconeroToXMRStringSubPiconero {
    // 0.123456789012 XMR
    NSString *result = [INKReviewTransactionViewController
        xmrStringFromPiconeroString:@"123456789012"];
    XCTAssertEqualObjects(result, @"0.123456789012",
        @"Sub-XMR amount should have leading zero");
}

- (void)testPiconeroToXMRStringZero {
    NSString *result = [INKReviewTransactionViewController
        xmrStringFromPiconeroString:@"0"];
    XCTAssertEqualObjects(result, @"0.000000000000",
        @"Zero piconero should display as 0.000000000000");
}

- (void)testPiconeroToXMRStringLargeAmount {
    // 123456.789012345678 XMR — this value would lose precision as double
    NSString *result = [INKReviewTransactionViewController
        xmrStringFromPiconeroString:@"123456789012345678"];
    XCTAssertEqualObjects(result, @"123456.789012345678",
        @"Large amounts must not lose precision");
}

- (void)testPiconeroToXMRStringSmallAmount {
    // 1 piconero = 0.000000000001 XMR
    NSString *result = [INKReviewTransactionViewController
        xmrStringFromPiconeroString:@"1"];
    XCTAssertEqualObjects(result, @"0.000000000001",
        @"1 piconero should show as smallest unit");
}

- (void)testPiconeroToXMRStringNilReturnsZero {
    NSString *result = [INKReviewTransactionViewController
        xmrStringFromPiconeroString:nil];
    XCTAssertEqualObjects(result, @"0.000000000000",
        @"nil input should return zero");
}

- (void)testPiconeroToXMRStringEmptyReturnsZero {
    NSString *result = [INKReviewTransactionViewController
        xmrStringFromPiconeroString:@""];
    XCTAssertEqualObjects(result, @"0.000000000000",
        @"Empty string should return zero");
}

- (void)testAddPiconeroStringsBasic {
    NSString *result = [INKReviewTransactionViewController
        addPiconeroString:@"1000000000000" toString:@"500000000000"];
    XCTAssertEqualObjects(result, @"1500000000000",
        @"1 XMR + 0.5 XMR = 1.5 XMR in piconero");
}

- (void)testAddPiconeroStringsLarge {
    // Test with values that would overflow double precision
    NSString *result = [INKReviewTransactionViewController
        addPiconeroString:@"123456789012345678" toString:@"987654321098765432"];
    XCTAssertEqualObjects(result, @"1111111110111111110",
        @"Large piconero addition must be exact");
}

- (void)testReviewTransactionDisplayUseStringConversion {
    // Verify that displayTransactionInfo uses string-based conversion
    // by checking that a value that would round in double is displayed exactly.
    INKReviewTransactionViewController *vc =
        [[INKReviewTransactionViewController alloc] init];
    vc.urPayload = @"test";
    [vc loadView];
    [vc viewDidLoad];

    // 9007199254740993 piconero (2^53 + 1) would round in double
    NSDictionary *info = @{
        @"recipientAddress": @"4TestAddress",
        @"amount": @"9007199254740993",
        @"fee": @"1"
    };
    [vc displayTransactionInfo:info];

    UILabel *amountLabel = [vc valueForKey:@"amountValueLabel"];
    XCTAssertEqualObjects(amountLabel.text, @"9007.199254740993 XMR",
        @"Amount must use string conversion, not doubleValue");

    UILabel *feeLabel = [vc valueForKey:@"feeValueLabel"];
    XCTAssertEqualObjects(feeLabel.text, @"0.000000000001 XMR",
        @"Fee must use string conversion");

    UILabel *totalLabel = [vc valueForKey:@"totalValueLabel"];
    XCTAssertEqualObjects(totalLabel.text, @"9007.199254740994 XMR",
        @"Total must use string-based addition");
}

#pragma mark - Issue 472: Settings brute-force guard

- (void)testViewSeedRecordsFailedAttemptOnWrongPassphrase {
    // Set up a wallet store with a known passphrase
    NSString *tmpDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
        withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    [store saveMnemonic:@"test mnemonic words" withPassphrase:@"correct1"];

    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4test";
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];
    [vc setValue:store forKey:@"walletStore"];

    // Create a guard pointing at the same path
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc]
        initWithStoragePath:[store guardPath]];
    [guard reset]; // start clean
    [vc setValue:guard forKey:@"guard"];

    XCTAssertEqual([guard failedAttemptCount], (NSInteger)0,
        @"Precondition: no failed attempts");

    id<UIAlertViewDelegate> delegate = (id<UIAlertViewDelegate>)vc;

    // Enter wrong passphrase for view seed (tag 100)
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Reveal", nil];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    alert.tag = 100;
    [[alert textFieldAtIndex:0] setText:@"wrongpass"];
    [delegate alertView:alert clickedButtonAtIndex:1];

    // The passphrase is checked on a background thread (issue 529).
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc],
        @"Background passphrase check did not finish");

    XCTAssertEqual([guard failedAttemptCount], (NSInteger)1,
        @"View Seed should record a failed attempt on wrong passphrase");

    // Clean up
    [guard reset];
    [store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

- (void)testViewSeedResetsGuardOnCorrectPassphrase {
    NSString *tmpDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
        withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    [store saveMnemonic:@"test mnemonic words" withPassphrase:@"correct1"];

    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4test";
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];
    [vc setValue:store forKey:@"walletStore"];

    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc]
        initWithStoragePath:[store guardPath]];
    [guard reset];
    // Simulate 2 prior failures
    [guard recordFailedAttempt];
    [guard recordFailedAttempt];
    [vc setValue:guard forKey:@"guard"];

    XCTAssertEqual([guard failedAttemptCount], (NSInteger)2,
        @"Precondition: should have 2 failed attempts");

    id<UIAlertViewDelegate> delegate = (id<UIAlertViewDelegate>)vc;

    // Enter correct passphrase for view seed (tag 100)
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Reveal", nil];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    alert.tag = 100;
    [[alert textFieldAtIndex:0] setText:@"correct1"];
    [delegate alertView:alert clickedButtonAtIndex:1];

    // The passphrase is checked on a background thread (issue 529).
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc],
        @"Background passphrase check did not finish");

    XCTAssertEqual([guard failedAttemptCount], (NSInteger)0,
        @"View Seed should reset guard on correct passphrase");

    // Clean up
    [guard reset];
    [store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

- (void)testChangePassRecordsFailedAttemptOnWrongPassphrase {
    NSString *tmpDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
        withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    [store saveMnemonic:@"test mnemonic words" withPassphrase:@"correct1"];

    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4test";
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];
    [vc setValue:store forKey:@"walletStore"];

    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc]
        initWithStoragePath:[store guardPath]];
    [guard reset];
    [vc setValue:guard forKey:@"guard"];

    XCTAssertEqual([guard failedAttemptCount], (NSInteger)0,
        @"Precondition: no failed attempts");

    id<UIAlertViewDelegate> delegate = (id<UIAlertViewDelegate>)vc;

    // Enter wrong passphrase for change pass step 1 (tag 200)
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    alert.tag = 200;
    [[alert textFieldAtIndex:0] setText:@"wrongpass"];
    [delegate alertView:alert clickedButtonAtIndex:1];

    // The passphrase is checked on a background thread (issue 529).
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc],
        @"Background passphrase check did not finish");

    XCTAssertEqual([guard failedAttemptCount], (NSInteger)1,
        @"Change Passphrase should record a failed attempt on wrong passphrase");

    // Clean up
    [guard reset];
    [store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

- (void)testChangePassResetsGuardOnCorrectPassphrase {
    NSString *tmpDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
        withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    [store saveMnemonic:@"test mnemonic words" withPassphrase:@"correct1"];

    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4test";
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];
    [vc setValue:store forKey:@"walletStore"];

    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc]
        initWithStoragePath:[store guardPath]];
    [guard reset];
    [guard recordFailedAttempt];
    [guard recordFailedAttempt];
    [vc setValue:guard forKey:@"guard"];

    XCTAssertEqual([guard failedAttemptCount], (NSInteger)2,
        @"Precondition: should have 2 failed attempts");

    id<UIAlertViewDelegate> delegate = (id<UIAlertViewDelegate>)vc;

    // Enter correct passphrase for change pass step 1 (tag 200)
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    alert.tag = 200;
    [[alert textFieldAtIndex:0] setText:@"correct1"];
    [delegate alertView:alert clickedButtonAtIndex:1];

    // The passphrase is checked on a background thread (issue 529).
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc],
        @"Background passphrase check did not finish");

    XCTAssertEqual([guard failedAttemptCount], (NSInteger)0,
        @"Change Passphrase should reset guard on correct passphrase");

    // Clean up
    [guard reset];
    [store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

- (void)testViewSeedBlockedWhileDelayActive {
    NSString *tmpDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
        withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    [store saveMnemonic:@"test mnemonic words" withPassphrase:@"correct1"];

    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4test";
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];
    [vc setValue:store forKey:@"walletStore"];

    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc]
        initWithStoragePath:[store guardPath]];
    [guard reset];
    // Record enough failures to trigger a delay: attempts 1-3 carry none,
    // the fourth imposes 30 s (see the delay table in INKBruteForceGuard.m
    // and testFirstThreeAttemptsHaveNoDelay / testFourthAttemptRequires30Seconds).
    for (int i = 0; i < 4; i++) [guard recordFailedAttempt];
    [vc setValue:guard forKey:@"guard"];

    // The guard should have a delay active now
    XCTAssertFalse([guard isDelayElapsed],
        @"Precondition: delay should be active after four failed attempts");

    id<UIAlertViewDelegate> delegate = (id<UIAlertViewDelegate>)vc;

    // Try to view seed with the correct passphrase while delay is active
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Reveal", nil];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    alert.tag = 100;
    [[alert textFieldAtIndex:0] setText:@"correct1"];
    [delegate alertView:alert clickedButtonAtIndex:1];

    // A passphrase check, if one was wrongly started, runs on a background
    // thread (issue 529): let it finish so a push it makes is seen below.
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc],
        @"Background passphrase check did not finish");

    // The mnemonic should NOT have been shown — the nav stack should
    // still only contain our VC (no push happened).
    XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1,
        @"View Seed should be blocked while brute-force delay is active");

    // Clean up
    [guard reset];
    [store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

- (void)testChangePassBlockedWhileDelayActive {
    NSString *tmpDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
        withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    [store saveMnemonic:@"test mnemonic words" withPassphrase:@"correct1"];

    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4test";
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];
    [vc setValue:store forKey:@"walletStore"];

    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc]
        initWithStoragePath:[store guardPath]];
    [guard reset];
    // Record enough failures to trigger a delay: attempts 1-3 carry none,
    // the fourth imposes 30 s (see the delay table in INKBruteForceGuard.m
    // and testFirstThreeAttemptsHaveNoDelay / testFourthAttemptRequires30Seconds).
    for (int i = 0; i < 4; i++) [guard recordFailedAttempt];
    [vc setValue:guard forKey:@"guard"];

    XCTAssertFalse([guard isDelayElapsed],
        @"Precondition: delay should be active after four failed attempts");

    id<UIAlertViewDelegate> delegate = (id<UIAlertViewDelegate>)vc;

    // Try to change pass with the correct passphrase while delay is active
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    alert.tag = 200;
    [[alert textFieldAtIndex:0] setText:@"correct1"];
    [delegate alertView:alert clickedButtonAtIndex:1];

    // A passphrase check, if one was wrongly started, runs on a background
    // thread (issue 529): let it finish so a reset it makes is seen below.
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc],
        @"Background passphrase check did not finish");

    // The attempt count should be unchanged (rate-limited, not verified)
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)4,
        @"Change Pass should not process passphrase while delay is active");

    // Clean up
    [guard reset];
    [store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

#pragma mark - Security: Read-only mnemonic auto-clear (Issue 481)

- (void)testShowReadOnlyMnemonicClearsOnViewDidAppear {
    // When the user navigates back from the mnemonic display VC,
    // viewDidAppear fires on Settings VC — it should clear the label + timer.
    NSString *tmpDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
        withIntermediateDirectories:YES attributes:nil error:nil];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:tmpDir];
    [store saveMnemonic:@"abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"
        withPassphrase:@"testpass"];

    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4test";
    UINavigationController *nav =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];
    [vc setValue:store forKey:@"walletStore"];

    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc]
        initWithStoragePath:[store guardPath]];
    [guard reset];
    [vc setValue:guard forKey:@"guard"];

    // Trigger view seed with correct passphrase (tag 100)
    id<UIAlertViewDelegate> delegate = (id<UIAlertViewDelegate>)vc;
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"" message:@"" delegate:vc
        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Reveal", nil];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    alert.tag = 100;
    [[alert textFieldAtIndex:0] setText:@"testpass"];
    [delegate alertView:alert clickedButtonAtIndex:1];

    // The passphrase is checked on a background thread (issue 529); the
    // mnemonic screen is pushed when that finishes.
    XCTAssertTrue([self waitForSettingsBackgroundWork:vc],
        @"Background passphrase check did not finish");

    // A mnemonic VC should have been pushed
    XCTAssertTrue(nav.viewControllers.count > 1,
        @"Mnemonic display VC should be pushed");

    // Find the mnemonic label (tag 481) on the pushed VC
    UIViewController *mnemonicVC = nav.viewControllers.lastObject;
    UILabel *mnemonicLabel = (UILabel *)[mnemonicVC.view viewWithTag:481];
    XCTAssertNotNil(mnemonicLabel, @"Mnemonic label should exist with tag 481");
    XCTAssertTrue(mnemonicLabel.text.length > 0,
        @"Mnemonic label should contain text before cleanup");

    // A clear timer should be running
    NSTimer *timer = [vc valueForKey:@"mnemonicClearTimer"];
    XCTAssertNotNil(timer, @"Auto-clear timer should be set");
    XCTAssertTrue(timer.isValid, @"Timer should be valid");

    // Simulate navigating back: viewDidAppear fires on the settings VC
    [vc viewDidAppear:NO];

    // Mnemonic label text should be cleared
    XCTAssertTrue(mnemonicLabel.text.length == 0 || mnemonicLabel.text == nil,
        @"Mnemonic label text should be cleared when settings VC reappears");

    // Timer should be invalidated
    XCTAssertFalse(timer.isValid, @"Timer should be invalidated on reappear");

    // Clean up
    [guard reset];
    [store wipe];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

// What leaving the words and going to the background do. The next test has the timer.
- (void)testClearingTheMnemonicDisplayEmptiesTheLabel {
    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4test";
    UINavigationController *nav __attribute__((unused)) =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];

    // Call showReadOnlyMnemonic directly via KVC-accessible method
    [vc performSelector:@selector(showReadOnlyMnemonic:)
             withObject:@"abandon abandon abandon abandon"];

    // Find the mnemonic label
    UIViewController *mnemonicVC = nav.viewControllers.lastObject;
    UILabel *mnemonicLabel = (UILabel *)[mnemonicVC.view viewWithTag:481];
    XCTAssertNotNil(mnemonicLabel, @"Mnemonic label must exist");
    XCTAssertTrue(mnemonicLabel.text.length > 0,
        @"Mnemonic label should have text before it is cleared");

    [vc performSelector:@selector(clearMnemonicDisplay)];

    XCTAssertTrue(mnemonicLabel.text.length == 0 || mnemonicLabel.text == nil,
        @"Mnemonic label should be cleared");
}

- (void)testShowReadOnlyMnemonicAutoClearTimerFiringClearsLabel {
    // Fire the real auto-clear timer (rather than calling the clear method
    // directly) so the timer's target and selector wiring is exercised.
    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = @"4test";
    UINavigationController *nav =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [vc loadView];
    [vc viewDidLoad];

    [vc performSelector:@selector(showReadOnlyMnemonic:)
             withObject:@"abandon abandon abandon abandon"];

    UIViewController *mnemonicVC = nav.viewControllers.lastObject;
    UILabel *mnemonicLabel = (UILabel *)[mnemonicVC.view viewWithTag:481];
    XCTAssertTrue(mnemonicLabel.text.length > 0,
        @"Precondition: mnemonic label should have text before the timer fires");
    XCTAssertTrue([mnemonicLabel.text rangeOfString:@"abandon"].length > 0);
    NSTimer *timer = [vc valueForKey:@"mnemonicClearTimer"];
    XCTAssertTrue(timer.isValid, @"Precondition: auto-clear timer should be scheduled");

    [timer fire];

    XCTAssertTrue([mnemonicLabel.text rangeOfString:@"abandon"].length == 0,
        @"The seed should be gone when the auto-clear timer fires");
    XCTAssertNil([vc valueForKey:@"mnemonicClearTimer"],
        @"Auto-clear timer should be released once it has fired");
}

- (void)testShowReadOnlyMnemonicDeallocInvalidatesTimer {
    // Ensure dealloc invalidates the timer to prevent dangling references.
    NSTimer *timer;
    @autoreleasepool {
        INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
        vc.walletAddress = @"4test";
        UINavigationController *nav __attribute__((unused)) =
            [[UINavigationController alloc] initWithRootViewController:vc];
        [vc loadView];
        [vc viewDidLoad];

        [vc performSelector:@selector(showReadOnlyMnemonic:)
                 withObject:@"test words"];

        timer = [vc valueForKey:@"mnemonicClearTimer"];
        XCTAssertNotNil(timer, @"Timer should exist after showing mnemonic");
    }
    // After dealloc, the timer should have been invalidated
    XCTAssertFalse(timer.isValid,
        @"Timer should be invalidated when settings VC is deallocated");
}

#pragma mark - Issue 540: the view key is not kept

// Issue 540: the main screen kept a copy of the view key for pairing. Neither
// it nor Settings holds one any more; the pairing screen reads the key from
// the wallet and erases it.
- (void)testMainAndSettingsHoldNoViewKey {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self saveACompleteWalletIn:store];
        UINavigationController *nav = [[UINavigationController alloc] init];
        INKMainViewController *main = [self unlockWith:@"oldpass12" in:nav];
        XCTAssertNotNil(main);
        [self tap:@"Settings" in:main];
        INKSettingsViewController *settings = nav.viewControllers.lastObject;
        XCTAssertEqual([settings class], [INKSettingsViewController class]);
        XCTAssertNotNil(settings.view);
        NSString *viewKey = main.wallet.secretViewKey, *spendKey = main.wallet.secretSpendKey;
        XCTAssertGreaterThan(viewKey.length, (NSUInteger)0);
        for (UIViewController *vc in nav.viewControllers) {
            NSArray *strings = [self stringsKeptBy:vc];
            for (NSString *secret in @[viewKey, spendKey, kINKTestValidSeed, @"oldpass12"]) {
                XCTAssertFalse([strings containsObject:secret], @"%@", [vc class]);
            }
        }
        XCTAssertTrue([[self stringsKeptBy:main] containsObject:main.walletAddress], @"The search finds strings");
        [main.wallet close];
    }];
}

- (void)testPairingErasesTheViewKeyItRead {
    INKExportViewKeyViewController *vc = [[INKExportViewKeyViewController alloc] init];
    vc.wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];

    // See testCreateWalletOnThreadZeroesMnemonicWhenPassedImmutableDictValues:
    // this sees a mutable string that equals the key being overwritten.
    gExpectedMnemonic = vc.wallet.secretViewKey;
    gMnemonicZeroed = NO;
    Method replaceMethod = class_getInstanceMethod(object_getClass([@"" mutableCopy]),
        @selector(replaceCharactersInRange:withString:));
    gOriginalReplaceCharsIMP = method_getImplementation(replaceMethod);
    method_setImplementation(replaceMethod, (IMP)INKTest_replaceCharactersInRange_stub);
    NSDictionary *payload = [self pairingPayloadIn:vc];
    XCTAssertTrue([self waitUntil:^BOOL{ return gMnemonicZeroed; } timeout:5.0],
        @"The view key must be overwritten once the QR code is drawn");
    method_setImplementation(replaceMethod, gOriginalReplaceCharsIMP);

    XCTAssertEqualObjects(payload[@"privateViewKey"], gExpectedMnemonic);
    gExpectedMnemonic = nil;
}

#pragma mark - Layout on the iPhone 4

- (UIViewController *)onIPhone4:(UIViewController *)vc {
    vc.view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kIPhone4Width, kIPhone4Height)];
    [vc viewDidLoad];
    [vc viewWillAppear:NO];
    return vc;
}

// A word below the edge, or cut off, is a word that may not be written down.
- (void)testAll25SeedWordsCanBeReadWithoutScrolling {
    // The longest words of the English list, and one of nine letters
    NSArray *longest = @[@"verification", @"demonstrate", @"laboratory", @"industrial", @"knowledge"];
    NSMutableArray *words = [NSMutableArray array];
    for (NSUInteger i = 0; i < 25; i++) [words addObject:longest[i % longest.count]];
    INKMnemonicBackupViewController *vc = [[INKMnemonicBackupViewController alloc] init];
    vc.mnemonic = [[words componentsJoinedByString:@" "] mutableCopy];
    [self onIPhone4:vc];

    NSMutableArray *shown = [NSMutableArray array];
    UILabel *previous = nil;
    for (UIView *view in [self allSubviewsOf:vc.view]) {
        if (![view isKindOfClass:[UILabel class]] || ![view.superview isKindOfClass:[UIScrollView class]]) continue;
        UILabel *label = (UILabel *)view;
        CGRect frame = [label convertRect:label.bounds toView:label.superview];
        XCTAssertLessThanOrEqual(CGRectGetMaxY(frame), label.superview.bounds.size.height, @"%@", label.text);
        XCTAssertGreaterThanOrEqual(frame.origin.x, 0.0);
        XCTAssertLessThanOrEqual(CGRectGetMaxX(frame), kIPhone4Width, @"%@", label.text);
        XCTAssertFalse(previous && CGRectIntersectsRect(frame, previous.frame), @"%@ and %@", previous.text, label.text);
        previous = label;
        if (![words containsObject:label.text]) continue;
        [shown addObject:label.text];
        CGFloat scale = label.adjustsFontSizeToFitWidth ? label.minimumScaleFactor : 1.0;
        XCTAssertGreaterThanOrEqual(label.font.pointSize * scale, 9.9, @"Still readable");
        CGFloat width = [label.text sizeWithAttributes:@{NSFontAttributeName:
            [label.font fontWithSize:label.font.pointSize * scale]}].width;
        XCTAssertLessThanOrEqual(width, label.bounds.size.width, @"%@ is cut off", label.text);
    }
    XCTAssertEqualObjects(shown, words);
}

- (void)testNothingOnTheWelcomeScreenCoversAButton {
    UIViewController *vc = [self onIPhone4:[[INKWelcomeViewController alloc] init]];
    NSArray *views = [self allSubviewsOf:vc.view];
    for (UIView *button in views) {
        if (![button isKindOfClass:[UIButton class]]) continue;
        for (UIView *view in views) {
            if (view == button || [view isDescendantOfView:button]) continue;
            XCTAssertFalse(CGRectIntersectsRect(view.frame, button.frame), @"%@ covers %@", view, button);
        }
    }
}

// The main screen stays on the stack while the user pairs.
- (void)testTheMainScreenOffersToSyncAfterPairing {
    INKMainViewController *vc = [[INKMainViewController alloc] init];
    [self onIPhone4:vc];
    UIButton *connect = [self buttonTitled:@"Connect to Cake Wallet" in:vc];
    UIButton *sync = [self buttonTitled:@"Sync with Cake Wallet" in:vc];
    XCTAssertNotNil(connect);
    XCTAssertNotNil(sync);
    XCTAssertTrue(CGRectEqualToRect(connect.frame, sync.frame));
    XCTAssertGreaterThanOrEqual([self buttonTitled:@"Settings" in:vc].frame.origin.y, CGRectGetMaxY(sync.frame));
    for (NSNumber *connected in @[@NO, @YES, @NO]) {
        [[NSUserDefaults standardUserDefaults] setBool:connected.boolValue forKey:INKCakeConnectedKey];
        [vc viewWillAppear:NO];
        XCTAssertEqual(connect.hidden, connected.boolValue);
        XCTAssertEqual(sync.hidden, !connected.boolValue);
    }
}

- (void)testTheStatusBarIsReadableOnTheDarkNavigationBar {
    UINavigationBar *bar = [[UINavigationBar alloc] init];
    [INKTheme styleNavigationBar:bar];
    XCTAssertEqual(bar.barStyle, UIBarStyleBlack);
    XCTAssertFalse(bar.translucent);
    XCTAssertEqualObjects(bar.barTintColor, [INKTheme navBarColor]);
}

// A swipe from the edge that is broken off leaves a screen that has already been
// told to stop its camera and to erase its secrets.
- (void)testNoSwipeFromTheEdgeGoesBack {
    INKAppDelegate *app = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    UINavigationController *nav = app.navigationController;
    XCTAssertNotNil(nav.interactivePopGestureRecognizer);
    XCTAssertFalse(nav.interactivePopGestureRecognizer.enabled);
    NSArray *before = nav.viewControllers;
    [nav pushViewController:[[UIViewController alloc] init] animated:NO];
    XCTAssertFalse(nav.interactivePopGestureRecognizer.enabled);
    nav.viewControllers = before;
}

#pragma mark - Keeping the screen on

- (BOOL)staysAwake { return [UIApplication sharedApplication].idleTimerDisabled; }

- (void)testTheScreenStaysOnUntilTheLastOwnerIsDoneAndTenMinutesAtTheLatest {
    NSObject *one = [[NSObject alloc] init], *two = [[NSObject alloc] init];
    [INKScreenAwake startFor:one];
    XCTAssertTrue([self staysAwake]);
    XCTAssertEqualWithAccuracy([[INKScreenAwake timer].fireDate timeIntervalSinceNow], 600.0, 5.0);
    // The next screen may appear before the last one disappears.
    [INKScreenAwake startFor:two];
    [INKScreenAwake stopFor:one];
    XCTAssertTrue([self staysAwake]);
    [INKScreenAwake stopFor:two];
    XCTAssertFalse([self staysAwake]);
    XCTAssertNil([INKScreenAwake timer]);

    [INKScreenAwake startFor:one];
    [[INKScreenAwake timer] fire];
    XCTAssertFalse([self staysAwake]);
    XCTAssertNil([INKScreenAwake timer]);

    [INKScreenAwake startFor:one];
    INKAppDelegate *app = [[INKAppDelegate alloc] init];
    [app applicationDidEnterBackground:[UIApplication sharedApplication]];
    XCTAssertFalse([self staysAwake], @"An unlock screen replaces them");
}

// Neither may end what the other still needs.
- (void)testReadingAndWorkingKeepTheScreenOnSeparately {
    NSObject *one = [[NSObject alloc] init];
    [INKScreenAwake startReadingFor:one];
    XCTAssertTrue([self staysAwake]);
    XCTAssertFalse([INKScreenAwake isAwake]);
    XCTAssertEqualWithAccuracy([[INKScreenAwake timer].fireDate timeIntervalSinceNow], 600.0, 5.0);
    [INKScreenAwake startFor:one];
    [INKScreenAwake stopReadingFor:one];
    XCTAssertTrue([self staysAwake]);
    XCTAssertTrue([INKScreenAwake isAwake]);
    [INKScreenAwake startReadingFor:one];
    [INKScreenAwake stopFor:one];
    XCTAssertTrue([self staysAwake]);
    XCTAssertFalse([INKScreenAwake isAwake]);
    [INKScreenAwake stopReadingFor:one];
    XCTAssertFalse([self staysAwake]);
    XCTAssertNil([INKScreenAwake timer]);

    [INKScreenAwake startReadingFor:one];
    [[INKScreenAwake timer] fire];
    XCTAssertFalse([self staysAwake]);
    [INKScreenAwake stopReadingFor:one];
    XCTAssertFalse([self staysAwake]);
}

- (void)testScreensThatTakeLongToReadOrScanKeepTheScreenOn {
    for (NSString *name in @[@"INKMnemonicBackupViewController", @"INKExportViewKeyViewController",
            @"INKScanTransactionViewController", @"INKImportOutputsViewController",
            @"INKExportKeyImagesViewController", @"INKBroadcastViewController"]) {
        UIViewController *vc = [self onIPhone4:[[NSClassFromString(name) alloc] init]];
        XCTAssertTrue([self staysAwake], @"%@", name);
        [vc viewWillDisappear:NO];
        XCTAssertFalse([self staysAwake], @"%@", name);
    }
}

- (void)testTheScreenStaysOnWhileUnlocking {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed address:@"4a" viewKey:@"v" spendKey:@"s"
              restoreHeight:3123456 withPassphrase:@"testpass123"];
        for (NSString *passphrase in @[@"wrongpass", @"testpass123"]) {
            INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:unlock];
            XCTAssertNotNil(unlock.view); // makes the field
            [[unlock valueForKey:@"_passphraseField"] setText:passphrase];
            XCTAssertFalse([self staysAwake]);
            [self tap:@"Unlock" in:unlock];
            XCTAssertTrue([self staysAwake]);
            XCTAssertTrue([self waitUntil:^BOOL{ return ![self staysAwake]; } timeout:60.0], @"%@", passphrase);
            XCTAssertNil([[unlock valueForKey:@"loadingSpinner"] superview], @"Only when the work has ended");
            if (nav.viewControllers.count > 1) [[(INKMainViewController *)nav.topViewController wallet] close];
        }
    }];
}

- (void)testTheScreenStaysOnWhileTheSeedIsShown {
    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [vc view];
    [vc showReadOnlyMnemonic:kINKTestValidSeed];
    XCTAssertTrue([self staysAwake]);
    UILabel *label = (UILabel *)[nav.topViewController.view viewWithTag:481];
    [(NSTimer *)[vc valueForKey:@"mnemonicClearTimer"] fire];
    XCTAssertFalse([self staysAwake]);
    XCTAssertEqualObjects(label.text, @"Hidden after 60 seconds. Go back and open it again.");
    CGSize wanted = [label sizeThatFits:CGSizeMake(label.bounds.size.width, CGFLOAT_MAX)];
    XCTAssertLessThanOrEqual(wanted.height, label.bounds.size.height);

    [vc showReadOnlyMnemonic:kINKTestValidSeed];
    [vc viewDidAppear:NO];
    XCTAssertFalse([self staysAwake]);
}

#pragma mark - A backup that was never confirmed

- (BOOL)backupIsUnconfirmed {
    return [[NSUserDefaults standardUserDefaults] boolForKey:INKBackupUnconfirmedKey];
}

- (void)testANewWalletIsUnconfirmedUntilTheUserHasWrittenItDown {
    [self withTemporaryStore:^(INKWalletStore *store) {
        for (NSNumber *importing in @[@YES, @NO]) {
            INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
            vc.mnemonic = [kINKTestValidSeed mutableCopy];
            vc.isImporting = importing.boolValue;
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
            for (UIView *sub in [self allSubviewsOf:vc.view]) {
                if ([sub isKindOfClass:[UITextField class]]) ((UITextField *)sub).text = @"testpass123";
            }
            XCTAssertFalse([self backupIsUnconfirmed]);
            [self tap:@"Set Passphrase" in:vc];
            XCTAssertTrue([self waitUntil:^BOOL{ return nav.topViewController != vc; } timeout:30.0]);
            XCTAssertEqual([self backupIsUnconfirmed], !importing.boolValue);
            if (importing.boolValue) {
                XCTAssertTrue([store wipe]);
                continue;
            }
            [self tap:@"I've Written It Down" in:nav.topViewController];
            XCTAssertFalse([self backupIsUnconfirmed]);
        }
    }];
}

- (void)testAnUnlockAsksAboutABackupThatWasNotConfirmed {
    NSMutableArray *alerts = [self recordAlertViews];
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed address:@"4a" viewKey:@"v" spendKey:@"s"
              restoreHeight:3123456 withPassphrase:@"testpass123"];
        UINavigationController *nav = [[UINavigationController alloc] init];
        [[[self unlockWith:@"testpass123" in:nav] wallet] close];
        XCTAssertEqual(alerts.count, (NSUInteger)0);

        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:INKBackupUnconfirmedKey];
        for (NSInteger button = 0; button < 2; button++) {
            [alerts removeAllObjects];
            [[[self unlockWith:@"testpass123" in:nav] wallet] close];
            XCTAssertEqual(alerts.count, (NSUInteger)1);
            UIAlertView *alert = alerts.firstObject;
            XCTAssertEqualObjects(alert.message, @"You have not confirmed that you wrote down the 25 words. "
                @"They are under Settings, View Mnemonic Seed.");
            XCTAssertEqualObjects([alert buttonTitleAtIndex:0], @"Later");
            XCTAssertEqualObjects([alert buttonTitleAtIndex:1], @"I have them");
            // The unlock screen may be gone by the time of the answer.
            XCTAssertEqual((id)alert.delegate, (id)[[UIApplication sharedApplication] delegate]);
            [alert.delegate alertView:alert clickedButtonAtIndex:button];
            XCTAssertEqual([self backupIsUnconfirmed], button == 0);
        }
    }];
}

- (void)testAWipeForgetsTheUnconfirmedBackup {
    [self recordAlertViews];
    [self withTemporaryStore:^(INKWalletStore *store) {
        for (Class screen in @[[INKSettingsViewController class], [INKUnlockViewController class]]) {
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:INKBackupUnconfirmedKey];
            UIViewController *vc = [[screen alloc] init];
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
            [vc view];
            [vc setValue:store forKey:@"walletStore"];
            [vc performSelector:@selector(performWipe)];
            XCTAssertFalse([self backupIsUnconfirmed], @"%@", screen);
            XCTAssertNotNil(nav);
        }
    }];
}

/// Sets the passphrase of a wallet that has just been made or imported, up to the
/// end of the save.
- (INKSetPassphraseViewController *)saveANewWallet:(BOOL)importing {
    INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
    vc.mnemonic = [kINKTestValidSeed mutableCopy];
    vc.isImporting = importing;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    for (UIView *sub in [self allSubviewsOf:vc.view]) {
        if ([sub isKindOfClass:[UITextField class]]) ((UITextField *)sub).text = @"testpass123";
    }
    [self tap:@"Set Passphrase" in:vc];
    XCTAssertTrue([self waitUntil:^BOOL{
        return nav.topViewController != vc || [self visibleErrorLabelIn:vc] != nil;
    } timeout:30.0]);
    return vc;
}

/// Calls `block` at the beginning of each save, until the test ends. If it returns
/// NO, the save fails.
- (void)beforeEachSave:(BOOL (^)(void))block {
    SEL selector = @selector(saveMnemonic:address:viewKey:spendKey:restoreHeight:withPassphrase:);
    Method method = class_getInstanceMethod([INKWalletStore class], selector);
    typedef BOOL (*Save)(id, SEL, id, id, id, id, uint64_t, id);
    Save original = (Save)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(
        ^BOOL(id me, id seed, id address, id view, id spend, uint64_t height, id passphrase) {
            return block() && original(me, selector, seed, address, view, spend, height, passphrase);
        }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
}

// If the app ends just after the save, the next unlock must still ask.
- (void)testTheReminderIsStoredBeforeANewWalletIs {
    [self withTemporaryStore:^(INKWalletStore *store) {
        __block BOOL unconfirmed = NO, works = NO;
        [self beforeEachSave:^BOOL{
            unconfirmed = [self backupIsUnconfirmed];
            return works;
        }];
        for (NSNumber *importing in @[@NO, @YES]) {
            for (int i = 0; i < 2; i++) {
                works = (i == 1);
                unconfirmed = importing.boolValue;
                INKSetPassphraseViewController *vc = [self saveANewWallet:importing.boolValue];
                XCTAssertEqual(unconfirmed, !importing.boolValue, @"importing %@", importing);
                XCTAssertEqual([self visibleErrorLabelIn:vc] == nil, works);
                XCTAssertEqual([self backupIsUnconfirmed], works && !importing.boolValue,
                    @"importing %@, works %d", importing, works);
                XCTAssertTrue([store wipe]);
            }
        }
    }];
}

- (void)setTheFlagsOfAWallet {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:YES forKey:INKCakeConnectedKey];
    [defaults setObject:[NSDate date] forKey:INKLastSyncedTimestampKey];
    [defaults setBool:YES forKey:INKBackupUnconfirmedKey];
}

- (NSUInteger)flagsOfAWallet {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    return (NSUInteger)[defaults boolForKey:INKCakeConnectedKey] + ([defaults objectForKey:INKLastSyncedTimestampKey] != nil)
        + [defaults boolForKey:INKBackupUnconfirmedKey];
}

// iOS stopped the app after the wallet file was gone. The next wallet is not paired
// just because the last one was.
- (void)testTheFlagsOfAWalletGoWithIt {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSString *directory = [[store guardPath] stringByDeletingLastPathComponent];
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        [self setTheFlagsOfAWallet];
        (void)[[INKWalletStore alloc] initWithDirectory:directory];
        XCTAssertEqual([self flagsOfAWallet], (NSUInteger)3, @"There is a wallet");
        const char *folder = [directory fileSystemRepresentation];
        XCTAssertEqual(chmod(folder, 0), 0);
        (void)[[INKWalletStore alloc] initWithDirectory:directory];
        XCTAssertEqual(chmod(folder, 0700), 0);
        XCTAssertEqual([self flagsOfAWallet], (NSUInteger)3, @"There may be one");

        XCTAssertEqual(unlink([[self walletFilePathOf:store] fileSystemRepresentation]), 0);
        (void)[[INKWalletStore alloc] initWithDirectory:directory];
        XCTAssertEqual([self flagsOfAWallet], (NSUInteger)0);

        // Whatever may have set them since
        [self setTheFlagsOfAWallet];
        (void)[self saveANewWallet:YES];
        XCTAssertTrue([store walletExists]);
        XCTAssertEqual([self flagsOfAWallet], (NSUInteger)0);
    }];
}

#pragma mark - A wallet that is there already

- (void)testANewWalletDoesNotReplaceOneThatIsThere {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:@"the words of another wallet" withPassphrase:@"otherpass"];
        NSData *file = [self walletFileOf:store];
        for (NSNumber *importing in @[@NO, @YES]) {
            INKSetPassphraseViewController *vc = [self saveANewWallet:importing.boolValue];
            UILabel *error = [self visibleErrorLabelIn:vc];
            XCTAssertEqualObjects(error.text, @"There is a wallet on this phone already. It has not been changed. Restart Inkan.");
            XCTAssertLessThanOrEqual([error sizeThatFits:CGSizeMake(kIPhone4Width - 40.0, CGFLOAT_MAX)].height, error.bounds.size.height);
            XCTAssertEqualObjects([self walletFileOf:store], file);
            XCTAssertFalse([self backupIsUnconfirmed]);
        }
    }];
}

// Somebody with a copy of the files can try passphrases without the delays.
- (void)testTheSetPassphraseScreenAdvisesRandomWords {
    UIViewController *vc = [self onIPhone4:[[INKSetPassphraseViewController alloc] init]];
    [self assertLayoutFitsIPhone4:vc name:@"Set Passphrase"];
    UILabel *label = [self labelIn:vc containing:@"random words"];
    XCTAssertEqualObjects(label.text, @"Use at least 8 characters. Five or more random words are much harder to guess.");
    XCTAssertLessThanOrEqual([label sizeThatFits:CGSizeMake(label.bounds.size.width, CGFLOAT_MAX)].height, label.bounds.size.height);
    XCTAssertLessThanOrEqual(CGRectGetMaxY(label.frame), kIPhone4Height - kNavBarHeight - kStatusBarHeight);
    for (UIView *other in label.superview.subviews) {
        if (other == label || other.hidden || INKIsScrollIndicator(other)) continue;
        XCTAssertFalse(CGRectIntersectsRect(other.frame, label.frame), @"%@", other);
    }
}

#pragma mark - A wipe that fails

- (void)setFlags:(unsigned int)flags ofTheWalletFileOf:(INKWalletStore *)store {
    XCTAssertEqual(chflags([[self walletFilePathOf:store] fileSystemRepresentation], flags), 0);
}

- (void)testTheUnlockScreenSaysIfTheWalletCannotBeErased {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlerts];
        [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
              restoreHeight:7 withPassphrase:@"testpass123"];
        INKBruteForceGuard *guard = [self storedGuardOf:store];
        for (int i = 0; i < 9; i++) [guard recordFailedAttempt];
        [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:0]];
        [self setFlags:UF_IMMUTABLE ofTheWalletFileOf:store];
        [self setTheFlagsOfAWallet];

        INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        NSString *said = @"The wallet could not be erased. Its files, or some of them, are still on this phone. "
                         @"Restart the phone, then try again.";
        // The right passphrase comes too late: the wipe is due.
        for (NSString *passphrase in @[@"wrongpass", @"testpass123"]) {
            XCTAssertEqualObjects([self warningAfterUnlocking:vc with:passphrase], said);
            XCTAssertEqual(nav.topViewController, vc);
            XCTAssertEqualObjects(alerts, @[]);
            XCTAssertTrue([[self storedGuardOf:store] shouldWipe]);
            XCTAssertEqual([self flagsOfAWallet], (NSUInteger)3);
        }
        INKUnlockViewController *next = [[INKUnlockViewController alloc] init];
        XCTAssertNotNil(next.view);
        XCTAssertEqualObjects([[next valueForKey:@"warningLabel"] text], said, @"Tried again at the next start");

        [self setFlags:0 ofTheWalletFileOf:store];
        ((UITextField *)[vc valueForKey:@"passphraseField"]).text = @"testpass123";
        [self tap:@"Unlock" in:vc];
        XCTAssertTrue([self waitUntil:^BOOL{ return ![store walletExists]; } timeout:30.0]);
        XCTAssertTrue([self waitUntil:^BOOL{ return [alerts.lastObject hasPrefix:@"Wallet Wiped"]; } timeout:5.0]);
        XCTAssertEqual([self flagsOfAWallet], (NSUInteger)0);
    }];
}

- (void)testSettingsSaysIfTheWalletCannotBeErased {
    for (NSNumber *tag in @[@300, @100, @200]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            NSMutableArray *alerts = [self recordAlerts];
            [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
                  restoreHeight:7 withPassphrase:@"testpass123"];
            INKBruteForceGuard *guard = [self storedGuardOf:store];
            NSInteger count = tag.integerValue == 300 ? 2 : 9;
            for (int i = 0; i < count; i++) [guard recordFailedAttempt];
            [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:0]];
            [self setFlags:UF_IMMUTABLE ofTheWalletFileOf:store];
            [self setTheFlagsOfAWallet];
            UINavigationController *nav = nil;
            INKSettingsViewController *vc = [self settingsScreenIn:&nav];
            if (tag.integerValue == 300) [vc performWipe]; else [self answer:tag.integerValue with:@"wrongpass" on:vc];
            XCTAssertEqualObjects(alerts, (@[@"Wallet Not Erased: The wallet could not be erased. Its files, or some of them, "
                @"are still on this phone. Restart the phone, then try again."]), @"%@", tag);
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
            XCTAssertEqual(nav.topViewController, vc, @"%@", tag);
            XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], tag.integerValue == 300 ? 2 : 10, @"%@", tag);
            XCTAssertEqual([self flagsOfAWallet], (NSUInteger)3, @"%@", tag);

            [self setFlags:0 ofTheWalletFileOf:store];
            [vc performWipe];
            XCTAssertFalse([store walletExists]);
            XCTAssertTrue([self waitUntil:^BOOL{
                return [nav.topViewController isKindOfClass:[INKWelcomeViewController class]];
            } timeout:5.0], @"%@", tag);
        }];
    }
}

- (void)setFlags:(unsigned int)flags ofTheKeysFileOf:(INKWalletStore *)store {
    NSString *path = [[[store guardPath] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"keys.enc"];
    XCTAssertEqual(chflags([path fileSystemRepresentation], flags), 0);
}

static NSString *const kNotErased = @"The wallet could not be erased. Its files, or some of them, are still on this phone. "
                                    @"Restart the phone, then try again.";

// What an earlier wipe has left may hold the old wallet's keys, so nothing is saved
// beside it. Storage has nothing to do with it.
- (void)testSavingANewWalletSaysThatTheOldOneIsNotErased {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
              restoreHeight:7 withPassphrase:@"testpass123"];
        [self setFlags:UF_IMMUTABLE ofTheKeysFileOf:store];
        XCTAssertFalse([store wipe], @"Precondition");
        for (NSNumber *importing in @[@NO, @YES]) {
            INKSetPassphraseViewController *vc = [self saveANewWallet:importing.boolValue];
            UILabel *error = [self visibleErrorLabelIn:vc];
            XCTAssertEqualObjects(error.text, kNotErased);
            XCTAssertFalse([store walletExists]);
            for (UIFont *font in @[error.font, [UIFont fontWithName:@"HelveticaNeue" size:error.font.pointSize]]) {
                error.font = font;
                XCTAssertLessThanOrEqual([error sizeThatFits:CGSizeMake(kIPhone4Width - 40.0, CGFLOAT_MAX)].height,
                    error.bounds.size.height, @"%@", font);
            }
            XCTAssertLessThanOrEqual(CGRectGetMaxY(error.frame), CGRectGetMinY([[vc valueForKey:@"setButton"] frame]));
        }
        [self setFlags:0 ofTheKeysFileOf:store];
        XCTAssertNil([self visibleErrorLabelIn:[self saveANewWallet:YES]]);
        XCTAssertTrue([store walletExists]);
    }];
}

// Then only the keys are left, and there is no wallet file for a passphrase to be
// checked with.
- (void)testAPassphraseTriesAnUnfinishedWipeAgain {
    for (NSNumber *due in @[@YES, @NO]) { // after ten wrong ones, or because the user asked for it
        [self withADamagedWallet:^(INKWalletStore *store, INKUnlockViewController *vc, UINavigationController *nav,
                                   UIButton *button, NSMutableArray *alerts) {
            (void)button;
            INKBruteForceGuard *guard = [self storedGuardOf:store];
            for (int i = 0; i < (due.boolValue ? 9 : 2); i++) [guard recordFailedAttempt];
            [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:0]];
            [self setFlags:UF_IMMUTABLE ofTheKeysFileOf:store];
            if (due.boolValue) {
                XCTAssertEqualObjects([self warningAfterUnlocking:vc with:@"wrongpass"], kNotErased);
            } else {
                [self warningAfterUnlocking:vc with:@"testpass123"];
                [self tap:@"Wipe and import again" in:vc];
                [((UIAlertView *)alerts.lastObject).delegate alertView:alerts.lastObject clickedButtonAtIndex:1];
                XCTAssertEqualObjects([[vc valueForKey:@"warningLabel"] text], kNotErased);
            }
            XCTAssertFalse([store walletExists], @"Precondition");
            NSUInteger shown = alerts.count;
            for (int i = 0; i < 2; i++) {
                XCTAssertEqualObjects([self warningAfterUnlocking:vc with:@"testpass123"], kNotErased, @"due: %@", due);
                XCTAssertEqual(nav.topViewController, vc);
            }
            XCTAssertEqual(alerts.count, shown);
            XCTAssertEqual([[self storedGuardOf:store] shouldWipe], due.boolValue);

            [self setFlags:0 ofTheKeysFileOf:store];
            ((UITextField *)[vc valueForKey:@"passphraseField"]).text = @"testpass123";
            [self tap:@"Unlock" in:vc];
            XCTAssertTrue([self waitUntil:^BOOL{ return ![store wipeIsUnfinished]; } timeout:30.0]);
            [self waitUntil:^BOOL{ return NO; } timeout:0.2];
            if (due.boolValue) {
                XCTAssertEqualObjects([alerts.lastObject title], @"Wallet Wiped");
                [((UIAlertView *)alerts.lastObject).delegate alertView:alerts.lastObject clickedButtonAtIndex:0];
            } else {
                XCTAssertEqual(alerts.count, shown, @"Nothing about too many attempts");
            }
            XCTAssertTrue([nav.topViewController isKindOfClass:[INKWelcomeViewController class]]);
            XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)0, @"For the next wallet");
        }];
    }
}

// Without wallet.enc the app starts with this screen, and nothing else would tell that
// the encrypted keys are still there.
- (void)testTheWelcomeScreenSaysIfAWipeIsUnfinished {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
              restoreHeight:7 withPassphrase:@"testpass123"];
        XCTAssertFalse([store wipeIsUnfinished]);
        [self setFlags:UF_IMMUTABLE ofTheKeysFileOf:store];
        XCTAssertFalse([store wipe]);
        store = [self startAgainWithTheFilesOf:store];
        XCTAssertFalse([store walletExists], @"Precondition");
        XCTAssertTrue([store wipeIsUnfinished]);

        UIViewController *vc = [self onIPhone4:[[INKWelcomeViewController alloc] init]];
        [self assertLayoutFitsIPhone4:vc name:@"Welcome after a failed wipe"];
        UILabel *label = [self labelIn:vc containing:@"could not be erased"];
        XCTAssertEqualObjects(label.text, kNotErased);
        XCTAssertLessThanOrEqual([label sizeThatFits:CGSizeMake(label.bounds.size.width, CGFLOAT_MAX)].height,
            label.bounds.size.height);
        for (UIView *other in label.superview.subviews) {
            if (other != label && !other.hidden && !INKIsScrollIndicator(other)) XCTAssertFalse(CGRectIntersectsRect(other.frame, label.frame), @"%@", other);
        }

        [self setFlags:0 ofTheKeysFileOf:store];
        store = [self startAgainWithTheFilesOf:store];
        XCTAssertFalse([store wipeIsUnfinished], @"The start has finished it");
        vc = [self onIPhone4:[[INKWelcomeViewController alloc] init]];
        XCTAssertNil([self labelIn:vc containing:@"could not be erased"]);
        XCTAssertNotNil([self labelIn:vc containing:@"Air-gapped Monero signer"]);
    }];
}

#pragma mark - Wipe and import again

- (void)withADamagedWallet:(void (^)(INKWalletStore *store, INKUnlockViewController *vc, UINavigationController *nav,
                                     UIButton *button, NSMutableArray *alerts))body {
    [self withTemporaryStore:^(INKWalletStore *store) {
        NSMutableArray *alerts = [self recordAlertViews];
        [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
              restoreHeight:7 withPassphrase:@"testpass123"];
        [self damageTheWalletFileOf:store];
        INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        XCTAssertNotNil(vc.view);
        body(store, vc, nav, [self buttonTitled:@"Wipe and import again" in:vc], alerts);
    }];
}

- (void)testAWipeIsOfferedOnlyForADamagedWalletAndTheRightPassphrase {
    [self withADamagedWallet:^(INKWalletStore *store, INKUnlockViewController *vc, UINavigationController *nav,
                               UIButton *button, NSMutableArray *alerts) {
        XCTAssertNotNil(button);
        XCTAssertTrue(button.hidden);
        [self warningAfterUnlocking:vc with:@"wrongpass"];
        XCTAssertTrue(button.hidden, @"Not for somebody who does not know the passphrase");
        [self warningAfterUnlocking:vc with:@"testpass123"];
        XCTAssertFalse(button.hidden);
        [self assertLayoutFitsIPhone4:vc name:@"Unlock with a damaged wallet"];
        for (UIView *other in button.superview.subviews) {
            if (other == button || other.hidden || INKIsScrollIndicator(other)) continue;
            XCTAssertFalse(CGRectIntersectsRect(other.frame, button.frame), @"Overlaps %@", other);
        }
        // Another try takes it away again.
        ((UITextField *)[vc valueForKey:@"passphraseField"]).text = @"wrongpass";
        [self tap:@"Unlock" in:vc];
        XCTAssertTrue(button.hidden);
        XCTAssertTrue([self waitUntil:^BOOL{ return ![[vc valueForKey:@"scrollView"] isHidden]; } timeout:30.0]);
        XCTAssertTrue(button.hidden);

        const char *path = [[self walletFilePathOf:store] fileSystemRepresentation];
        XCTAssertEqual(chmod(path, 0), 0);
        [self warningAfterUnlocking:vc with:@"testpass123"];
        XCTAssertEqual(chmod(path, 0600), 0);
        XCTAssertTrue(button.hidden, @"A file that cannot be read may be a good one");
        XCTAssertEqual(alerts.count, (NSUInteger)0);
        XCTAssertNotNil(nav);
    }];
}

- (void)testWipeAndImportAgainAsksFirst {
    [self withADamagedWallet:^(INKWalletStore *store, INKUnlockViewController *vc, UINavigationController *nav,
                               UIButton *button, NSMutableArray *alerts) {
        [self warningAfterUnlocking:vc with:@"testpass123"];
        [self tap:@"Wipe and import again" in:vc];
        UIAlertView *alert = alerts.lastObject;
        XCTAssertEqualObjects(alert.title, @"Wipe and Import Again?");
        XCTAssertEqualObjects(alert.message, @"This erases the wallet on this phone for good. Go on only if you have "
            @"its 25 words on paper. Without them the money is lost.");
        XCTAssertEqualObjects([alert buttonTitleAtIndex:0], @"Cancel");
        XCTAssertEqualObjects([alert buttonTitleAtIndex:1], @"Wipe");
        [alert.delegate alertView:alert clickedButtonAtIndex:0];
        XCTAssertTrue([store walletExists]);
        XCTAssertEqual(nav.topViewController, vc);
        XCTAssertFalse(button.hidden);

        [self setFlags:UF_IMMUTABLE ofTheWalletFileOf:store];
        [self tap:@"Wipe and import again" in:vc];
        alert = alerts.lastObject;
        [alert.delegate alertView:alert clickedButtonAtIndex:1];
        XCTAssertTrue([[[vc valueForKey:@"warningLabel"] text] hasPrefix:@"The wallet could not be erased."]);
        XCTAssertEqual(nav.topViewController, vc);
        XCTAssertFalse(button.hidden, @"To try again");
        [self setFlags:0 ofTheWalletFileOf:store];

        [self tap:@"Wipe and import again" in:vc];
        alert = alerts.lastObject;
        NSUInteger asked = alerts.count;
        [alert.delegate alertView:alert clickedButtonAtIndex:1];
        XCTAssertFalse([store walletExists]);
        XCTAssertTrue([self waitUntil:^BOOL{ return nav.viewControllers.count == 2; } timeout:5.0]);
        XCTAssertTrue([nav.viewControllers[0] isKindOfClass:[INKWelcomeViewController class]]);
        XCTAssertTrue([nav.topViewController isKindOfClass:[INKImportMnemonicViewController class]]);
        XCTAssertEqual(alerts.count, asked, @"The user has just asked for it");
    }];
}

/// The app has been ended and started again.
- (INKWalletStore *)startAgainWithTheFilesOf:(INKWalletStore *)store {
    INKWalletStore *next = [[INKWalletStore alloc] initWithDirectory:[[store guardPath] stringByDeletingLastPathComponent]];
    ((INKAppDelegate *)[[UIApplication sharedApplication] delegate]).walletStore = next;
    return next;
}

// The message says so: restart the phone, then try again.
- (void)testAWipeThatFailedIsOfferedAgainAfterARestart {
    [self withADamagedWallet:^(INKWalletStore *store, INKUnlockViewController *vc, UINavigationController *nav,
                               UIButton *button, NSMutableArray *alerts) {
        NSString *damaged = [self warningAfterUnlocking:vc with:@"testpass123"];
        XCTAssertFalse(button.hidden, @"Precondition");
        [self setFlags:UF_IMMUTABLE ofTheWalletFileOf:store];
        [self tap:@"Wipe and import again" in:vc];
        [((UIAlertView *)alerts.lastObject).delegate alertView:alerts.lastObject clickedButtonAtIndex:1];
        XCTAssertTrue([[[vc valueForKey:@"warningLabel"] text] hasPrefix:@"The wallet could not be erased."]);
        XCTAssertNotNil(nav);

        INKWalletStore *next = [self startAgainWithTheFilesOf:store];
        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        UINavigationController *nextNav = [[UINavigationController alloc] initWithRootViewController:unlock];
        XCTAssertEqualObjects([self warningAfterUnlocking:unlock with:@"testpass123"], damaged);
        XCTAssertFalse([self buttonTitled:@"Wipe and import again" in:unlock].hidden);
        XCTAssertEqual([self failedAttemptsOf:unlock], (NSUInteger)0);
        [self setFlags:0 ofTheWalletFileOf:next];
        [self tap:@"Wipe and import again" in:unlock];
        [((UIAlertView *)alerts.lastObject).delegate alertView:alerts.lastObject clickedButtonAtIndex:1];
        XCTAssertFalse([next walletExists]);
        XCTAssertTrue([self waitUntil:^BOOL{
            return [nextNav.topViewController isKindOfClass:[INKImportMnemonicViewController class]];
        } timeout:5.0]);
    }];
}

// Coming back to the app replaces the screen; whoever comes back may be somebody else.
- (void)testTheQuestionAboutAWipeDoesNotOutliveTheScreen {
    [self withADamagedWallet:^(INKWalletStore *store, INKUnlockViewController *vc, UINavigationController *nav,
                               UIButton *button, NSMutableArray *alerts) {
        (void)button;
        NSMutableArray *cleared = [NSMutableArray array], *dismissed = [NSMutableArray array];
        [self recordClearedDelegates:cleared dismissals:dismissed of:alerts];
        [self warningAfterUnlocking:vc with:@"testpass123"];
        [self tap:@"Wipe and import again" in:vc];
        [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
        XCTAssertEqualObjects(dismissed, alerts);
        XCTAssertTrue([cleared containsObject:alerts.lastObject]);
        // Answered all the same, once the screen has gone
        nav.viewControllers = @[[[UIViewController alloc] init]];
        [(id<UIAlertViewDelegate>)vc alertView:alerts.lastObject clickedButtonAtIndex:1];
        XCTAssertTrue([store walletExists]);
    }];
}

#pragma mark - An empty passphrase

// Nobody can have set one, so it is a slip of the finger and not a guess.
- (void)testAnEmptyPassphraseIsNeitherTriedNorCounted {
    for (NSNumber *tag in @[@0, @100, @200]) {
        for (id nothing in @[@"", [NSNull null]]) {
            [self withTemporaryStore:^(INKWalletStore *store) {
                NSMutableArray *alerts = [self recordAlerts];
                [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
                      restoreHeight:7 withPassphrase:@"testpass123"];
                INKBruteForceGuard *guard = [self storedGuardOf:store];
                for (int i = 0; i < 9; i++) [guard recordFailedAttempt];
                [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:0]];
                NSData *counter = [NSData dataWithContentsOfFile:[store guardPath]];
                NSUInteger (^derivations)(void) = [self countDerivations];
                UINavigationController *nav = [self enter:nothing == [NSNull null] ? nil : nothing onScreen:tag.integerValue];
                UIViewController *vc = nav.viewControllers[0];
                if (tag.integerValue == 0) {
                    XCTAssertFalse([[vc valueForKey:@"scrollView"] isHidden], @"No spinner");
                    [(id<UITextFieldDelegate>)vc textFieldShouldReturn:[vc valueForKey:@"passphraseField"]];
                    XCTAssertFalse([[vc valueForKey:@"scrollView"] isHidden]);
                    XCTAssertTrue([[vc valueForKey:@"unlockButton"] isEnabled]);
                    XCTAssertFalse([self staysAwake]);
                } else {
                    XCTAssertEqualObjects(alerts, @[@"Error: Enter your passphrase."]);
                }
                [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
                XCTAssertEqual(derivations(), (NSUInteger)0, @"screen %@", tag);
                XCTAssertEqualObjects([NSData dataWithContentsOfFile:[store guardPath]], counter, @"screen %@", tag);
                XCTAssertTrue([store walletExists], @"screen %@", tag);
            }];
        }
    }
}

#pragma mark - Wrong passphrases before

// Nobody should learn of the limit from the wipe.
- (void)testTheUnlockScreenWarnsOfTheWipeRightAfterAWrongPassphrase {
    for (NSNumber *before in @[@5, @6, @8]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            [store saveMnemonic:kINKTestValidSeed address:@"4addr" viewKey:@"vk" spendKey:@"sk"
                  restoreHeight:7 withPassphrase:@"testpass123"];
            INKBruteForceGuard *guard = [self storedGuardOf:store];
            for (int i = 0; i < before.intValue; i++) [guard recordFailedAttempt];
            [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:0]];
            INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
            NSString *expected = @{
                @5: @"Incorrect passphrase (6/10 attempts)",
                @6: @"Incorrect passphrase (7/10 attempts)\n3 attempts remaining before wipe",
                @8: @"Incorrect passphrase (9/10 attempts)\n1 attempt remaining before wipe",
            }[before];
            XCTAssertEqualObjects([self warningAfterUnlocking:vc with:@"wrongpass"], expected);
            // It is still there when the delay is over.
            [[vc valueForKey:@"guard"] setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSinceNow:-3601]];
            [vc countdownTick];
            XCTAssertEqualObjects([[vc valueForKey:@"warningLabel"] text], expected);
            XCTAssertFalse([[vc valueForKey:@"warningLabel"] isHidden]);
        }];
    }
}

- (UILabel *)labelIn:(UIViewController *)vc containing:(NSString *)part {
    for (UIView *view in [self allSubviewsOf:vc.view]) {
        if (![view isKindOfClass:[UILabel class]] || view.hidden) continue;
        if ([((UILabel *)view).text rangeOfString:part].length > 0) return (UILabel *)view;
    }
    return nil;
}

// A correct passphrase clears the count, so this is the only time the owner can learn
// that somebody else has had the phone.
- (void)testTheMainScreenSaysHowManyWrongPassphrasesCameBefore {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed address:@"4a" viewKey:@"v" spendKey:@"s"
              restoreHeight:3123456 withPassphrase:@"testpass123"];
        NSDictionary *expected = @{
            @0: @"",
            @1: @"1 wrong or interrupted passphrase attempt before this unlock. If it was not yours, somebody has had this phone.",
            @9: @"9 wrong or interrupted passphrase attempts before this unlock. If they were not yours, somebody has had this phone.",
        };
        for (NSNumber *count in @[@1, @0, @9]) {
            INKBruteForceGuard *guard = [self storedGuardOf:store];
            for (int i = 0; i < count.intValue; i++) [guard recordFailedAttempt];
            if (count.intValue) [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
            UINavigationController *nav = [[UINavigationController alloc] init];
            INKMainViewController *main = [self unlockWith:@"testpass123" in:nav];
            [main.wallet close];
            [self assertLayoutFitsIPhone4:main name:@"Main"];
            UILabel *label = [self labelIn:main containing:@"before this unlock"];
            XCTAssertEqualObjects(label.text ?: @"", expected[count]);
            XCTAssertEqual([[self storedGuardOf:store] attemptsNotShown], count.integerValue);
            [main viewDidAppear:NO];
            XCTAssertEqual([[self storedGuardOf:store] attemptsNotShown], (NSInteger)0, @"Now they have been shown");
            if (!label) continue;
            XCTAssertLessThanOrEqual([label sizeThatFits:CGSizeMake(label.bounds.size.width, CGFLOAT_MAX)].height,
                label.bounds.size.height);
            XCTAssertLessThanOrEqual(CGRectGetMaxY(label.frame), kIPhone4Height - kNavBarHeight - kStatusBarHeight);
            for (UIView *other in label.superview.subviews) {
                if (other != label && !other.hidden && !INKIsScrollIndicator(other)) XCTAssertFalse(CGRectIntersectsRect(other.frame, label.frame), @"%@", other);
            }
        }
    }];
}

// The count is cleared as soon as the passphrase is found right. An unlock takes long
// enough to leave the app during it.
- (void)testAnUnlockThatShowsNoMainScreenKeepsTheAttemptsForTheNext {
    INKStandInForIOS *ios = [self standInForIOS];
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKFileSeed address:kINKFileAddress viewKey:kINKFileViewKey
                   spendKey:kINKFileSpendKey restoreHeight:3123456 withPassphrase:kINKFilePassphrase];
        for (int i = 0; i < 3; i++) [[self storedGuardOf:store] recordFailedAttempt];
        UINavigationController *nav = [self enter:kINKFilePassphrase opening:YES
                                        meanwhile:^(UINavigationController *shown) {
            (void)shown;
            [self goToTheBackground:ios];
        }];
        [self waitForTheEndOfTheTask:ios];
        XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1, @"Precondition");
        XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)0);

        store = [self startAgainWithTheFilesOf:store];
        [self comeBack:ios];
        [self assertCanBeUsed:nav.topViewController];
        INKWallet *wallet = [self unlockOnTheScreenShownIn:nav for:ios];
        [wallet close];
        UILabel *label = [self labelIn:nav.topViewController containing:@"before this unlock"];
        XCTAssertTrue([label.text hasPrefix:@"3 wrong or interrupted passphrase attempts before this unlock."], @"%@", label.text);
        [nav.topViewController viewDidAppear:NO];
        [nav.topViewController viewDidAppear:NO];

        [self comeBack:ios];
        [self assertCanBeUsed:nav.topViewController];
        wallet = [self unlockOnTheScreenShownIn:nav for:ios];
        [wallet close];
        XCTAssertNil([self labelIn:nav.topViewController containing:@"before this unlock"], @"Once is enough");
    }];
    // monero_c does not open this one.
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestBadChecksumSeed withPassphrase:@"testpass123"];
        for (int i = 0; i < 2; i++) [[self storedGuardOf:store] recordFailedAttempt];
        INKUnlockViewController *vc = [[INKUnlockViewController alloc] init];
        XCTAssertTrue([[self warningAfterUnlocking:vc with:@"testpass123"] hasPrefix:@"Could not open the wallet."]);
        [self waitForTheEndOfTheTask:ios];
        XCTAssertEqual([[self storedGuardOf:store] attemptsNotShown], (NSInteger)2);
    }];
}

#pragma mark - The seed and the background

/// The passphrases that the wallet store is given to check or to save with until the
/// test ends.
- (NSMutableArray *)recordPassphrases {
    NSMutableArray *passphrases = [NSMutableArray array];
    SEL check = @selector(checkPassphrase:countedBy:mnemonic:keys:keysUnreadable:);
    Method method = class_getInstanceMethod([INKWalletStore class], check);
    typedef INKPassphraseVerdict (*Check)(id, SEL, id, id, NSMutableString **, NSDictionary **, BOOL *);
    Check original = (Check)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^INKPassphraseVerdict(
            id me, NSString *passphrase, id guard, NSMutableString **seed, NSDictionary **keys, BOOL *unreadable) {
        @synchronized(passphrases) { [passphrases addObject:passphrase]; }
        return original(me, check, passphrase, guard, seed, keys, unreadable);
    }));
    SEL save = @selector(saveMnemonic:address:viewKey:spendKey:restoreHeight:withPassphrase:);
    Method saveMethod = class_getInstanceMethod([INKWalletStore class], save);
    typedef BOOL (*Save)(id, SEL, id, id, id, id, uint64_t, id);
    Save originalSave = (Save)method_getImplementation(saveMethod);
    method_setImplementation(saveMethod, imp_implementationWithBlock(
        ^BOOL(id me, id seed, id address, id view, id spend, uint64_t height, id passphrase) {
            @synchronized(passphrases) { [passphrases addObject:passphrase]; }
            return originalSave(me, save, seed, address, view, spend, height, passphrase);
        }));
    [self addTeardownBlock:^{
        method_setImplementation(method, (IMP)original);
        method_setImplementation(saveMethod, (IMP)originalSave);
    }];
    return passphrases;
}

- (void)saveACompleteWalletIn:(INKWalletStore *)store {
    XCTAssertTrue([store saveMnemonic:kINKTestValidSeed address:@"4a" viewKey:@"the view key" spendKey:@"the spend key"
                        restoreHeight:3123456 withPassphrase:@"oldpass12"]);
}

- (void)testSettingsErasesTheSeedTheKeysAndThePassphrases {
    INKStandInForIOS *ios = [self standInForIOS];
    [self recordAlerts];
    // The answers given one after the other, and what happens then.
    NSArray *cases = @[
        @[@[@100, @"oldpass12"]], @[@[@100, @"wrongpass"]],
        @[@[@200, @"oldpass12"], @[@201, @"newpass12"], @[@202, @"newpass12"]],
        @[@[@200, @"oldpass12"], @[@201, @"newpass12"], @[@202, @"different"]],
        @[@[@200, @"oldpass12"], @[@201, @"short"]],
        @[@[@200, @"oldpass12"], @[@201, @"oldpass12"]],
        @[@[@200, @"wrongpass"]],
        @[@[@200, @"oldpass12"], @"background"],
        @[@[@200, @"oldpass12"], @[@201, @"newpass12"], @"background"],
        @[@[@200, @"oldpass12"], @[@201, @"newpass12"], @"gone"],
        @[@"background", @[@200, @"oldpass12"]], @[@"background", @[@100, @"oldpass12"]],
    ];
    NSMutableArray *passphrases = [self recordPassphrases];
    NSMutableArray *secrets = [self recordDecryptedSecrets];
    for (NSArray *steps in cases) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            [self saveACompleteWalletIn:store];
            [passphrases removeAllObjects];
            [secrets removeAllObjects];
            ios.state = UIApplicationStateActive;
            @autoreleasepool {
                UINavigationController *nav = nil;
                INKSettingsViewController *vc = [self settingsScreenIn:&nav];
                for (id step in steps) {
                    if ([step isEqual:@"background"]) [self goToTheBackground:ios];
                    if ([step isEqual:@"gone"]) nav.viewControllers = @[[[UIViewController alloc] init]];
                    if ([step isKindOfClass:[NSArray class]]) [self answer:[step[0] integerValue] with:step[1] on:vc];
                }
            }
            XCTAssertGreaterThan(passphrases.count, (NSUInteger)0, @"%@", steps);
            BOOL right = [[steps description] rangeOfString:@"wrongpass"].location == NSNotFound;
            XCTAssertEqual(secrets.count > 0, right, @"%@", steps);
            BOOL (^erased)(void) = ^BOOL{
                for (NSString *secret in [passphrases arrayByAddingObjectsFromArray:secrets]) {
                    if (secret.length > 0) return NO;
                }
                return YES;
            };
            XCTAssertTrue([self waitUntil:erased timeout:3.0], @"%@ %@ %@", steps, passphrases, secrets);
        }];
    }
}

/// Whether a word of the seed is in a label of `vc`, or something is still drawn in
/// one of `labels`.
- (BOOL)aWordIsIn:(UIViewController *)vc orDrawnIn:(NSArray *)labels {
    for (NSString *word in [kINKTestValidSeed componentsSeparatedByString:@" "]) {
        if ([self labelIn:vc containing:word]) return YES;
        for (UILabel *label in labels) {
            if ([label.text rangeOfString:word].length > 0 || label.layer.contents) return YES;
        }
    }
    return NO;
}

- (NSArray *)drawnLabelsWithWordsIn:(UIViewController *)vc {
    NSMutableArray *labels = [NSMutableArray array];
    NSArray *words = [kINKTestValidSeed componentsSeparatedByString:@" "];
    for (UIView *view in [self allSubviewsOf:vc.view]) {
        if (![view isKindOfClass:[UILabel class]]) continue;
        NSString *first = [((UILabel *)view).text componentsSeparatedByString:@" "].firstObject;
        if (![words containsObject:first ?: @""]) continue;
        [view.layer setNeedsDisplay];
        [view.layer displayIfNeeded];
        XCTAssertNotNil(view.layer.contents, @"Precondition: it is drawn");
        [labels addObject:view];
    }
    return labels;
}

- (void)testNoWordOfTheSeedStaysInTheBackground {
    INKStandInForIOS *ios = [self standInForIOS];
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self saveACompleteWalletIn:store];
        UINavigationController *nav = nil;
        INKSettingsViewController *settings = [self settingsScreenIn:&nav];
        [self showInWindow:nav];
        [self answer:100 with:@"oldpass12" on:settings];
        [self finishTransitionIn:nav];
        NSArray *labels = [self drawnLabelsWithWordsIn:nav.topViewController];
        XCTAssertEqual(labels.count, (NSUInteger)1);
        [self goToTheBackground:ios];
        XCTAssertFalse([self aWordIsIn:nav.topViewController orDrawnIn:labels]);
        XCTAssertNil([settings valueForKey:@"mnemonicClearTimer"]);
        XCTAssertFalse([self staysAwake]);

        ios.state = UIApplicationStateActive;
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:INKBackupUnconfirmedKey];
        INKMnemonicBackupViewController *backup = [[INKMnemonicBackupViewController alloc] init];
        NSMutableString *seed = [kINKTestValidSeed mutableCopy];
        backup.mnemonic = seed;
        nav.viewControllers = @[backup];
        [self finishTransitionIn:nav];
        labels = [self drawnLabelsWithWordsIn:backup];
        XCTAssertEqual(labels.count, (NSUInteger)25);
        [self goToTheBackground:ios];
        XCTAssertFalse([self aWordIsIn:backup orDrawnIn:labels]);
        XCTAssertNil(backup.mnemonic);
        XCTAssertEqual(seed.length, (NSUInteger)0);
        // Nobody can have read them now.
        [self tap:@"I've Written It Down" in:backup];
        XCTAssertTrue([self backupIsUnconfirmed]);
        XCTAssertEqual(nav.topViewController, backup);
    }];
}

- (void)testASeedDecryptedWhileTheAppIsNotActiveIsNotShown {
    INKStandInForIOS *ios = [self standInForIOS];
    [self recordAlerts];
    for (NSNumber *state in @[@(UIApplicationStateBackground), @(UIApplicationStateInactive)]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            [self saveACompleteWalletIn:store];
            UINavigationController *nav = nil;
            INKSettingsViewController *vc = [self settingsScreenIn:&nav];
            ios.state = state.integerValue;
            [self answer:100 with:@"oldpass12" on:vc];
            XCTAssertEqual(nav.topViewController, vc);
            XCTAssertFalse([self staysAwake]);
            XCTAssertNil([vc valueForKey:@"mnemonicClearTimer"]);
            ios.state = UIApplicationStateActive;
            [self answer:100 with:@"oldpass12" on:vc];
            XCTAssertNotNil([self labelIn:nav.topViewController containing:@"washing"]);
            [vc clearMnemonicDisplay];
        }];
    }
}

// The way back to the words, for an owner who has not written them down.
- (void)testANewWalletWhoseBackupWasInterruptedStillShowsItsWords {
    INKStandInForIOS *ios = [self standInForIOS];
    NSMutableArray *alerts = [self recordAlerts];
    for (NSNumber *duringTheSave in @[@NO, @YES]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            XCTAssertFalse([store walletExists]);
            [alerts removeAllObjects];
            INKAppDelegate *app = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
            UINavigationController *original = app.navigationController;
            UINavigationController *nav = app.navigationController = [[UINavigationController alloc] init];
            INKSetPassphraseViewController *set = [self setPassphraseAfterImporting:nil in:nav];
            NSString *words = [set.mnemonic copy];
            NSMutableString *seed = set.mnemonic;
            [self typePassphraseIn:set];
            [self tap:@"Set Passphrase" in:set];
            if (duringTheSave.boolValue) [self goToTheBackground:ios];
            XCTAssertTrue([self waitUntil:^BOOL{ return nav.topViewController != set; } timeout:30.0]);
            if (!duringTheSave.boolValue) {
                XCTAssertTrue([nav.topViewController isKindOfClass:[INKMnemonicBackupViewController class]]);
                XCTAssertNotNil([self labelIn:nav.topViewController containing:
                    [words componentsSeparatedByString:@" "].firstObject]);
                [self goToTheBackground:ios];
            }
            XCTAssertEqual(seed.length, (NSUInteger)0);
            XCTAssertTrue([self backupIsUnconfirmed]);

            [self comeBack:ios];
            UIViewController *unlock = nav.topViewController;
            [self assertCanBeUsed:unlock];
            ((UITextField *)[unlock valueForKey:@"passphraseField"]).text = @"testpass123";
            [self tap:@"Unlock" in:unlock];
            XCTAssertTrue([self waitUntil:^BOOL{ return nav.viewControllers.count == 2; } timeout:60.0]);
            XCTAssertEqualObjects(alerts, @[@"Backup: You have not confirmed that you wrote down the 25 words. "
                @"They are under Settings, View Mnemonic Seed."]);
            INKMainViewController *main = (INKMainViewController *)nav.topViewController;
            XCTAssertNotNil(main.view);
            [self tap:@"Settings" in:main];
            INKSettingsViewController *settings = (INKSettingsViewController *)nav.topViewController;
            XCTAssertTrue([settings isKindOfClass:[INKSettingsViewController class]]);
            XCTAssertNotNil(settings.view);
            [self answer:100 with:@"testpass123" on:settings];
            XCTAssertNotNil([self labelIn:nav.topViewController containing:words]);
            XCTAssertTrue([self backupIsUnconfirmed], @"Until the user says so");
            [settings clearMnemonicDisplay];
            [main.wallet close];
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKBackupUnconfirmedKey];
            app.navigationController = original;
        }];
    }
}

// Otherwise iOS may suspend the app with the seed, the keys and the passphrases in
// its memory.
- (void)testEveryEndOfWorkWithThePassphraseInSettingsGivesTheTimeBackOnce {
    INKStandInForIOS *ios = [self standInForIOS];
    [self recordAlerts];
    __block BOOL savesWork = YES;
    [self withTemporaryStore:^(INKWalletStore *unused) {
        (void)unused;
        [self beforeEachSave:^BOOL{ return savesWork; }];
        for (NSString *work in @[@"100 right", @"100 wrong", @"100 tenth", @"200 right", @"200 wrong", @"202 right", @"202 fails"]) {
            for (NSString *end in @[@"active", @"background", @"expires", @"gone"]) {
                [self withTemporaryStore:^(INKWalletStore *store) {
                    NSString *name = [NSString stringWithFormat:@"%@, %@", work, end];
                    savesWork = YES;
                    [self saveACompleteWalletIn:store];
                    INKBruteForceGuard *guard = [self storedGuardOf:store];
                    for (int i = 0; i < 9 && [work hasSuffix:@"tenth"]; i++) [guard recordFailedAttempt];
                    [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:0]];
                    UINavigationController *nav = nil;
                    INKSettingsViewController *vc = [self settingsScreenIn:&nav];
                    NSInteger tag = work.integerValue;
                    if (tag == 202) {
                        [self answer:200 with:@"oldpass12" on:vc];
                        [self answer:201 with:@"newpass12" on:vc];
                        savesWork = [work hasSuffix:@"right"];
                    }
                    [self waitUntil:^BOOL{ return NO; } timeout:0.05];
                    [ios.tasks removeAllObjects];

                    BOOL right = [work hasSuffix:@"right"] || [work hasSuffix:@"fails"];
                    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"" message:@"" delegate:nil
                        cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
                    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
                    alert.tag = tag;
                    [alert textFieldAtIndex:0].text = !right ? @"wrongpass" : tag == 202 ? @"newpass12" : @"oldpass12";
                    [(id<UIAlertViewDelegate>)vc alertView:alert clickedButtonAtIndex:1];
                    XCTAssertEqualObjects(ios.tasks, @[kBegun], @"%@", name);
                    if (![end isEqual:@"active"]) [self goToTheBackground:ios];
                    if ([end isEqual:@"gone"]) [self comeBack:ios];
                    if ([end isEqual:@"gone"]) nav.viewControllers = @[[[UIViewController alloc] init]];
                    if ([end isEqual:@"expires"] && ios.expired) ios.expired();
                    XCTAssertTrue([self waitForSettingsBackgroundWork:vc]);
                    [self waitForTheEndOfTheTask:ios];
                    XCTAssertEqualObjects(ios.tasks, (@[kBegun, kEnded]), @"%@", name);
                    ios.state = UIApplicationStateActive;
                    XCTAssertEqualObjects([store loadMnemonicWithPassphrase:
                        [work isEqual:@"202 right"] ? @"newpass12" : @"oldpass12"],
                        [work hasSuffix:@"tenth"] ? nil : kINKTestValidSeed, @"%@", name);
                    [vc clearMnemonicDisplay];
                }];
            }
        }
    }];
}

- (void)testSavingANewOrImportedWalletAsksForTimeAndGivesItBackOnce {
    INKStandInForIOS *ios = [self standInForIOS];
    __block BOOL savesWork = YES;
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self beforeEachSave:^BOOL{ return savesWork; }];
        for (NSNumber *importing in @[@YES, @NO]) {
            for (NSNumber *works in @[@YES, @NO]) {
                for (NSNumber *inBackground in @[@NO, @YES]) {
                    NSString *name = [NSString stringWithFormat:@"%@ %@ %@", importing, works, inBackground];
                    savesWork = works.boolValue;
                    [ios.tasks removeAllObjects];
                    INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
                    NSMutableString *seed = vc.mnemonic = [kINKTestValidSeed mutableCopy];
                    vc.isImporting = importing.boolValue;
                    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
                    [self typePassphraseIn:vc];
                    [self tap:@"Set Passphrase" in:vc];
                    XCTAssertEqualObjects(ios.tasks, @[kBegun], @"%@", name);
                    if (inBackground.boolValue) [self goToTheBackground:ios];
                    [self waitForTheEndOfTheTask:ios];
                    XCTAssertEqualObjects(ios.tasks, (@[kBegun, kEnded]), @"%@", name);
                    ios.state = UIApplicationStateActive;
                    XCTAssertEqual([store walletExists], works.boolValue, @"%@", name);
                    // Not stored anywhere yet: the user can only try again with it.
                    if (!works.boolValue) XCTAssertEqualObjects(vc.mnemonic, kINKTestValidSeed, @"%@", name);
                    BOOL backup = works.boolValue && !importing.boolValue && !inBackground.boolValue;
                    XCTAssertEqual([nav.topViewController isKindOfClass:[INKMnemonicBackupViewController class]], backup, @"%@", name);
                    if (works.boolValue && !backup) XCTAssertEqual(seed.length, (NSUInteger)0, @"%@", name);
                    XCTAssertTrue([store wipe]);
                }
            }
        }
    }];
}

#pragma mark - A screenshot of the seed

- (NSUInteger)alertsAfterAScreenshot:(NSMutableArray *)alerts {
    [alerts removeAllObjects];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationUserDidTakeScreenshotNotification
                                                        object:[UIApplication sharedApplication]];
    for (NSString *alert in alerts) {
        XCTAssertEqualObjects(alert, @"Delete the Screenshot: The phone has saved a picture of your 25 words. Whoever "
            @"finds it can take your money. Delete it in Photos, and also from Recently Deleted if there is such an album.");
    }
    return alerts.count;
}

- (void)testAScreenshotOfTheSeedBringsAWarning {
    NSMutableArray *alerts = [self recordAlerts];
    INKMnemonicBackupViewController *backup = [[INKMnemonicBackupViewController alloc] init];
    backup.mnemonic = [kINKTestValidSeed mutableCopy];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:backup];
    [self showInWindow:nav];
    XCTAssertEqual([self alertsAfterAScreenshot:alerts], (NSUInteger)1);
    [self tap:@"I've Written It Down" in:backup];
    [self finishTransitionIn:nav];
    XCTAssertEqual([self alertsAfterAScreenshot:alerts], (NSUInteger)0, @"The words are gone");
    XCTAssertFalse([self aWordIsIn:backup orDrawnIn:@[]], @"This screen stays below the pairing screen");

    INKSettingsViewController *settings = [[INKSettingsViewController alloc] init];
    nav.viewControllers = @[settings];
    [self finishTransitionIn:nav];
    XCTAssertEqual([self alertsAfterAScreenshot:alerts], (NSUInteger)0);
    [settings showReadOnlyMnemonic:kINKTestValidSeed];
    [self finishTransitionIn:nav];
    XCTAssertEqual([self alertsAfterAScreenshot:alerts], (NSUInteger)1);
    [(NSTimer *)[settings valueForKey:@"mnemonicClearTimer"] fire];
    XCTAssertEqual([self alertsAfterAScreenshot:alerts], (NSUInteger)0);
}

#pragma mark - What an unlock leaves in memory

/// The seeds, view keys and spend keys that the wallet store decrypts until the test
/// ends.
- (NSMutableArray *)recordDecryptedSecrets {
    NSMutableArray *secrets = [NSMutableArray array];
    for (NSString *name in @[@"mnemonicFrom:", @"keysFrom:"]) {
        SEL selector = NSSelectorFromString(name);
        Method method = class_getInstanceMethod([INKWalletStore class], selector);
        typedef id (*From)(id, SEL, id);
        From original = (From)method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^id(id me, id plaintext) {
            id result = original(me, selector, plaintext);
            @synchronized(secrets) {
                if ([result isKindOfClass:[NSString class]]) [secrets addObject:result];
                if ([result isKindOfClass:[NSDictionary class]]) {
                    [secrets addObjectsFromArray:@[result[@"viewKey"], result[@"spendKey"]]];
                }
            }
            return result;
        }));
        [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
    }
    return secrets;
}

- (void)testAnUnlockErasesTheSeedTheKeysAndThePassphrase {
    for (NSString *seed in @[kINKTestValidSeed, kINKTestBadChecksumSeed]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            [store saveMnemonic:seed address:@"4a" viewKey:@"the view key" spendKey:@"the spend key"
                  restoreHeight:3123456 withPassphrase:@"testpass123"];
            NSMutableArray *secrets = [self recordDecryptedSecrets];
            NSMutableDictionary *given = [self recordSecretsWithout:nil];
            SEL check = @selector(performUnlockWithPassphrase:);
            Method method = class_getInstanceMethod([INKUnlockViewController class], check);
            typedef void (*Perform)(id, SEL, id);
            Perform original = (Perform)method_getImplementation(method);
            method_setImplementation(method, imp_implementationWithBlock(^(id me, NSString *passphrase) {
                [secrets addObject:passphrase];
                original(me, check, passphrase);
            }));
            [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];

            for (NSString *passphrase in @[@"testpass123", @"wrongpass"]) {
                [secrets removeAllObjects];
                INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
                UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:unlock];
                XCTAssertNotNil(unlock.view);
                ((UITextField *)[unlock valueForKey:@"passphraseField"]).text = passphrase;
                [self tap:@"Unlock" in:unlock];
                XCTAssertTrue([self waitUntil:^BOOL{ return ![self staysAwake]; } timeout:60.0]);
                XCTAssertEqual(secrets.count, (NSUInteger)([passphrase isEqual:@"testpass123"] ? 4 : 1));
                for (NSString *secret in secrets) XCTAssertEqualObjects(secret, @"");
                // The key record is of another wallet, so the spend key is read to save it again.
                if (nav.viewControllers.count > 1) {
                    XCTAssertEqual(given.count, (NSUInteger)2);
                    XCTAssertTrue([self areErased:given]);
                }
                if (nav.viewControllers.count > 1) [[(INKMainViewController *)nav.topViewController wallet] close];
            }
        }];
    }
}

#pragma mark - The background during an unlock

- (void)watchOpenedWallets {
    SEL selector = NSSelectorFromString(@"setOpenStatus:");
    Method method = class_getInstanceMethod(NSClassFromString(@"INKMoneroHandle"), selector);
    typedef void (*Set)(id, SEL, int);
    Set original = (Set)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^(id handle, int status) {
        sOpened = handle;
        original(handle, selector, status);
    }));
    [self addTeardownBlock:^{
        method_setImplementation(method, (IMP)original);
        sOpened = nil;
    }];
}

- (INKStandInForIOS *)standInForIOS {
    INKStandInForIOS *ios = [[INKStandInForIOS alloc] init];
    ios.tasks = [NSMutableArray array];
    static UIBackgroundTaskIdentifier sStandIns = 0;
    UIBackgroundTaskIdentifier standInTask = kFirstStandInTask + sStandIns++;
    [self watchOpenedWallets];
    SEL endTask = @selector(endBackgroundTask:);
    void (*end)(id, SEL, UIBackgroundTaskIdentifier) = (void (*)(id, SEL, UIBackgroundTaskIdentifier))
        [UIApplication instanceMethodForSelector:endTask];
    NSDictionary *standIns = @{
        @"applicationState": ^UIApplicationState(id app) {
            (void)app;
            void (^asked)(void) = ios.whenAsked;
            ios.whenAsked = nil;
            if (asked) asked();
            return ios.state;
        },
        @"beginBackgroundTaskWithExpirationHandler:": ^UIBackgroundTaskIdentifier(id app, void (^expired)(void)) {
            (void)app;
            [ios.tasks addObject:kBegun];
            ios.expired = expired;
            return standInTask;
        },
        @"endBackgroundTask:": ^(id app, UIBackgroundTaskIdentifier task) {
            if (task != standInTask) {  // begun before this test
                if (task < kFirstStandInTask) end(app, endTask, task);
                return;
            }
            XCTAssertTrue([NSThread isMainThread], @"Where the time runs out too");
            [ios.tasks addObject:sOpened.walletPtr ? kEndedWithAWalletOpen : kEnded];
        },
    };
    for (NSString *name in standIns) {
        Method method = class_getInstanceMethod([UIApplication class], NSSelectorFromString(name));
        IMP original = method_setImplementation(method, imp_implementationWithBlock(standIns[name]));
        [self addTeardownBlock:^{ method_setImplementation(method, original); }];
    }
    return ios;
}

- (void)goToTheBackground:(INKStandInForIOS *)ios {
    UIApplication *app = [UIApplication sharedApplication];
    ios.state = UIApplicationStateBackground;
    [app.delegate applicationDidEnterBackground:app];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidEnterBackgroundNotification object:app];
}

- (void)comeBack:(INKStandInForIOS *)ios {
    UIApplication *app = [UIApplication sharedApplication];
    [app.delegate applicationWillEnterForeground:app];
    ios.state = UIApplicationStateActive;
}

/// Enters the passphrase on a new unlock screen and runs `meanwhile` while the
/// passphrase is being checked or, if `opening`, while the wallet is being opened.
- (UINavigationController *)enter:(NSString *)passphrase
                          opening:(BOOL)opening
                        meanwhile:(void (^)(UINavigationController *nav))meanwhile {
    dispatch_semaphore_t reached = dispatch_semaphore_create(0), go = dispatch_semaphore_create(0);
    __block BOOL held = NO;
    void (^hold)(void) = ^{
        if (held) return;
        held = YES;
        dispatch_semaphore_signal(reached);
        dispatch_semaphore_wait(go, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC));
    };
    if (opening) {
        [self beforeOpening:hold after:nil];
    } else {
        [self beforeEachKeyDerivation:^(NSData *salt) { (void)salt; hold(); }];
    }
    UINavigationController *nav = [self enter:passphrase onScreen:0];
    // The main queue starts the thread that opens the wallet, so it must not wait.
    __block BOOL underWay = NO;
    XCTAssertTrue([self waitUntil:^BOOL{
        return underWay = underWay || dispatch_semaphore_wait(reached, DISPATCH_TIME_NOW) == 0;
    } timeout:30.0]);
    meanwhile(nav);
    dispatch_semaphore_signal(go);
    return nav;
}

/// Waits for the end of the last background task begun, and a little longer.
- (void)waitForTheEndOfTheTask:(INKStandInForIOS *)ios {
    XCTAssertTrue([self waitUntil:^BOOL{
        return ios.tasks.count > 0 && ![ios.tasks.lastObject isEqual:kBegun];
    } timeout:15.0], @"%@", ios.tasks);
    [self waitUntil:^BOOL{ return NO; } timeout:0.2];
}

- (void)assertCanBeUsed:(UIViewController *)unlock {
    XCTAssertTrue([unlock isKindOfClass:[INKUnlockViewController class]], @"%@", unlock);
    if (![unlock isKindOfClass:[INKUnlockViewController class]]) return;
    XCTAssertNotNil(unlock.view);
    XCTAssertFalse([[unlock valueForKey:@"scrollView"] isHidden]);
    XCTAssertTrue([[unlock valueForKey:@"passphraseField"] isEnabled]);
    XCTAssertTrue([[unlock valueForKey:@"unlockButton"] isEnabled]);
    XCTAssertTrue([[unlock valueForKey:@"warningLabel"] isHidden]);
    XCTAssertTrue([[unlock valueForKey:@"countdownLabel"] isHidden]);
    XCTAssertEqualObjects([[unlock valueForKey:@"passphraseField"] text], @"");
    XCTAssertNil([[unlock valueForKey:@"loadingLabel"] superview]);
    XCTAssertNil([[unlock valueForKey:@"loadingSpinner"] superview]);
    XCTAssertFalse([self staysAwake]);
}

- (INKWallet *)unlockOnTheScreenShownIn:(UINavigationController *)nav for:(INKStandInForIOS *)ios {
    UIViewController *unlock = nav.topViewController;
    ((UITextField *)[unlock valueForKey:@"passphraseField"]).text = kINKFilePassphrase;
    [self tap:@"Unlock" in:unlock];
    XCTAssertEqualObjects(ios.tasks.lastObject, kBegun);
    [self waitForTheEndOfTheTask:ios];
    NSArray *expected = @[[INKUnlockViewController class], [INKMainViewController class]];
    XCTAssertEqualObjects([nav.viewControllers valueForKey:@"class"], expected);
    return [nav.topViewController isKindOfClass:[INKMainViewController class]]
        ? ((INKMainViewController *)nav.topViewController).wallet : nil;
}

- (void)testAnUnlockThatEndsInTheBackgroundLeavesNoWalletOpen {
    INKStandInForIOS *ios = [self standInForIOS];
    NSMutableArray *alerts = [self recordAlerts];
    for (NSNumber *opening in @[@NO, @YES]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            [self putFilesOfTheOlderFormatIn:store];
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:INKBackupUnconfirmedKey];
            [ios.tasks removeAllObjects];
            sOpened = nil;
            UINavigationController *nav = [self enter:kINKFilePassphrase opening:opening.boolValue
                                            meanwhile:^(UINavigationController *shown) {
                (void)shown;
                XCTAssertEqualObjects(ios.tasks, @[kBegun], @"As soon as Unlock is tapped");
                [self goToTheBackground:ios];
            }];
            UIViewController *unlock = nav.topViewController;
            [self waitForTheEndOfTheTask:ios];

            XCTAssertEqualObjects(ios.tasks, (@[kBegun, kEnded]), @"opening: %@", opening);
            XCTAssertNotNil(sOpened);
            XCTAssertTrue(sOpened.walletPtr == NULL, @"Its keys stay in memory while the app is suspended");
            XCTAssertEqualObjects(nav.viewControllers, @[unlock]);
            [self assertCanBeUsed:unlock];
            XCTAssertEqualObjects(alerts, @[], @"The next unlock asks about the backup");
            XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)0);
            [self assertTheWalletIsConvertedIn:store];

            [self comeBack:ios];
            XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1);
            [self assertCanBeUsed:nav.topViewController];
            INKWallet *wallet = [self unlockOnTheScreenShownIn:nav for:ios];
            XCTAssertEqualObjects(wallet.primaryAddress, kINKFileAddress);
            XCTAssertEqual(alerts.count, (NSUInteger)1);
            [wallet close];
            [alerts removeAllObjects];
        }];
    }
}

// Control Centre or an incoming call covers the app, which is not in the background then.
- (void)testAnUnlockThatEndsWhileTheAppIsOnlyInactiveOpensTheMainScreen {
    INKStandInForIOS *ios = [self standInForIOS];
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKFileSeed address:kINKFileAddress viewKey:kINKFileViewKey
                   spendKey:kINKFileSpendKey restoreHeight:3123456 withPassphrase:kINKFilePassphrase];
        UINavigationController *nav = [self enter:kINKFilePassphrase opening:YES
                                        meanwhile:^(UINavigationController *shown) {
            (void)shown;
            ios.state = UIApplicationStateInactive;
        }];
        [self waitForTheEndOfTheTask:ios];
        NSArray *expected = @[[INKUnlockViewController class], [INKMainViewController class]];
        XCTAssertEqualObjects([nav.viewControllers valueForKey:@"class"], expected);
        XCTAssertEqualObjects(ios.tasks, (@[kBegun, kEndedWithAWalletOpen]));
        if (![nav.topViewController isKindOfClass:[INKMainViewController class]]) return;
        INKWallet *wallet = ((INKMainViewController *)nav.topViewController).wallet;
        XCTAssertEqualObjects(wallet.primaryAddress, kINKFileAddress);
        [wallet close];
    }];
}

// Nothing secret is shown then, and the user must learn why nothing happens.
- (void)testSettingsSaysThatACheckWasInterruptedWhileTheAppWasInactive {
    INKStandInForIOS *ios = [self standInForIOS];
    NSMutableArray *alerts = [self recordAlerts];
    __block UIApplicationState meanwhile = UIApplicationStateActive;
    [self beforeEachKeyDerivation:^(NSData *salt) { (void)salt; ios.state = meanwhile; }];
    for (NSNumber *state in @[@(UIApplicationStateInactive), @(UIApplicationStateBackground)]) {
        for (NSNumber *tag in @[@100, @200]) {
            [self withTemporaryStore:^(INKWalletStore *store) {
                [self saveACompleteWalletIn:store];
                UINavigationController *nav = nil;
                INKSettingsViewController *settings = [self settingsScreenIn:&nav];
                [alerts removeAllObjects];
                meanwhile = state.integerValue;
                [self answer:tag.integerValue with:@"oldpass12" on:settings];
                XCTAssertEqual(nav.topViewController, settings);
                BOOL inactive = state.integerValue == UIApplicationStateInactive;
                XCTAssertEqualObjects(alerts, inactive ? @[@"Error: Inkan was interrupted. Please try again."] : @[],
                    @"%@ %@", state, tag);
                XCTAssertNil([settings valueForKey:@"change"]);
                XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)0);

                // Trying again works.
                meanwhile = UIApplicationStateActive;
                [alerts removeAllObjects];
                [self answer:tag.integerValue with:@"oldpass12" on:settings];
                if (tag.integerValue == 100) {
                    XCTAssertNotEqual(nav.topViewController, settings);
                    XCTAssertEqualObjects(alerts, @[]);
                    [settings clearMnemonicDisplay];
                } else {
                    XCTAssertTrue([alerts.lastObject hasPrefix:@"New Passphrase"], @"%@", alerts);
                }
            }];
        }
    }
}

// The wallet cannot be closed before a call on another one has ended.
- (void)testTheTimeForAnUnlockIsKeptUntilItsWalletIsClosed {
    INKStandInForIOS *ios = [self standInForIOS];
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKFileSeed address:kINKFileAddress viewKey:kINKFileViewKey
                   spendKey:kINKFileSpendKey restoreHeight:3123456 withPassphrase:kINKFilePassphrase];
        INKHeldWallet *held = [[INKHeldWallet alloc] initNewWalletWithPassword:@""];
        sOpened = nil;
        __block BOOL holding = NO;
        [self enter:kINKFilePassphrase opening:YES meanwhile:^(UINavigationController *shown) {
            (void)shown;
            [self goToTheBackground:ios];
            ios.whenAsked = ^{ holding = [held holdACall]; };
        }];
        XCTAssertTrue([self waitUntil:^BOOL{ return holding; } timeout:15.0]);
        [self waitUntil:^BOOL{ return NO; } timeout:0.2];
        XCTAssertTrue(sOpened.walletPtr != NULL, @"Precondition");
        XCTAssertEqualObjects(ios.tasks, @[kBegun]);
        XCTAssertTrue([held letGo]);
        [self waitForTheEndOfTheTask:ios];
        XCTAssertEqualObjects(ios.tasks, (@[kBegun, kEnded]));
        XCTAssertTrue(sOpened.walletPtr == NULL);
        [held close];
    }];
}

// Coming back to the app replaces the unlock screen. What the earlier one opens
// belongs to nobody then.
- (void)testAnUnlockThatEndsAfterTheReturnLeavesTheNewScreenAlone {
    INKStandInForIOS *ios = [self standInForIOS];
    NSMutableArray *alerts = [self recordAlerts];
    for (NSString *during in @[@"check", @"opening", @"opening, unlocked again"]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            [store saveMnemonic:kINKFileSeed address:kINKFileAddress viewKey:kINKFileViewKey
                       spendKey:kINKFileSpendKey restoreHeight:3123456 withPassphrase:kINKFilePassphrase];
            [ios.tasks removeAllObjects];
            sOpened = nil;
            __block NSArray *screens = nil;
            __block INKWallet *wallet = nil;
            UINavigationController *nav = [self enter:kINKFilePassphrase opening:[during hasPrefix:@"opening"]
                                            meanwhile:^(UINavigationController *shown) {
                UIViewController *earlier = shown.topViewController;
                [self goToTheBackground:ios];
                [self comeBack:ios];
                XCTAssertNotEqual(shown.topViewController, earlier);
                XCTAssertNotNil(shown.topViewController.view);
                XCTAssertEqualObjects(ios.tasks, @[kBegun], @"It has not ended yet");
                if ([during hasSuffix:@"again"]) {
                    wallet = [self unlockOnTheScreenShownIn:shown for:ios];
                    XCTAssertEqualObjects(ios.tasks, (@[kBegun, kBegun, kEndedWithAWalletOpen]));
                    [ios.tasks removeLastObject];
                    [ios.tasks removeLastObject];
                    sOpened = nil;
                }
                [[NSUserDefaults standardUserDefaults] setBool:YES forKey:INKBackupUnconfirmedKey];
                screens = shown.viewControllers;
            }];
            [self waitForTheEndOfTheTask:ios];

            XCTAssertEqualObjects(ios.tasks, (@[kBegun, kEnded]), @"%@", during);
            XCTAssertNotNil(sOpened);
            XCTAssertTrue(sOpened.walletPtr == NULL, @"%@", during);
            XCTAssertEqualObjects(nav.viewControllers, screens, @"%@", during);
            XCTAssertEqualObjects(alerts, @[], @"%@", during);
            XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)0);
            if (wallet) {
                XCTAssertEqualObjects(wallet.primaryAddress, kINKFileAddress, @"The one in use stays open");
                [wallet close];
            } else {
                [self assertCanBeUsed:nav.topViewController];
            }
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKBackupUnconfirmedKey];
        }];
    }
}

- (void)testEveryEndOfAnUnlockGivesTheTimeBackOnce {
    INKStandInForIOS *ios = [self standInForIOS];
    NSMutableArray *alerts = [self recordAlerts];
    // What is wrong, how many wrong ones were counted before, and how many after.
    NSArray *ends = @[@[@"nothing", @0, @0], @[@"passphrase", @0, @1], @[@"passphrase", @9, @0],
                      @[@"delay", @4, @4], @[@"file", @2, @2], @[@"seed", @2, @0]];
    for (NSArray *end in ends) {
        for (NSNumber *inBackground in @[@NO, @YES]) {
            [self withTemporaryStore:^(INKWalletStore *store) {
                NSString *wrong = end[0];
                NSString *name = [NSString stringWithFormat:@"%@, background: %@", end, inBackground];
                [store saveMnemonic:[wrong isEqual:@"seed"] ? kINKTestBadChecksumSeed : kINKTestValidSeed
                     withPassphrase:@"testpass123"];
                INKBruteForceGuard *guard = [self storedGuardOf:store];
                for (int i = 0; i < [end[1] intValue]; i++) [guard recordFailedAttempt];
                if (![wrong isEqual:@"delay"]) {
                    [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:0]];
                }
                const char *path = [[self walletFilePathOf:store] fileSystemRepresentation];
                if ([wrong isEqual:@"file"]) XCTAssertEqual(chmod(path, 0), 0);
                [ios.tasks removeAllObjects];
                [alerts removeAllObjects];
                sOpened = nil;

                UINavigationController *nav = [self enter:[wrong isEqual:@"passphrase"] ? @"wrongpass" : @"testpass123"
                                                 onScreen:0];
                UIViewController *unlock = nav.viewControllers[0];
                XCTAssertEqualObjects(ios.tasks, @[kBegun], @"%@", name);
                if (inBackground.boolValue) [self goToTheBackground:ios];
                [self waitForTheEndOfTheTask:ios];

                BOOL opens = [wrong isEqual:@"nothing"] && !inBackground.boolValue;
                XCTAssertEqualObjects(ios.tasks, (@[kBegun, opens ? kEndedWithAWalletOpen : kEnded]), @"%@", name);
                XCTAssertEqual(nav.viewControllers.count, (NSUInteger)(opens ? 2 : 1), @"%@", name);
                XCTAssertNil([[unlock valueForKey:@"loadingSpinner"] superview], @"%@", name);
                BOOL wiped = [end[1] intValue] == 9;
                XCTAssertEqual([[unlock valueForKey:@"unlockButton"] isEnabled],
                    !opens && !wiped && ![wrong isEqual:@"delay"], @"%@", name);
                XCTAssertEqual([store walletExists], !wiped, @"%@", name);
                XCTAssertEqual([alerts.lastObject hasPrefix:@"Wallet Wiped"], wiped, @"%@", name);
                XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], [end[2] integerValue], @"%@", name);
                [unlock viewWillDisappear:NO]; // stops the timer
                if (opens) [((INKMainViewController *)nav.topViewController).wallet close];
                ios.state = UIApplicationStateActive;
            }];
        }
    }
}

// Nothing keeps a screen that is gone once its thread has ended.
- (void)testAnUnlockWhoseScreenIsGoneGivesTheTimeBackWhateverItOpens {
    INKStandInForIOS *ios = [self standInForIOS];
    for (NSString *seed in @[kINKTestValidSeed, kINKTestBadChecksumSeed]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            [store saveMnemonic:seed withPassphrase:@"testpass123"];
            [ios.tasks removeAllObjects];
            __weak UIViewController *screen = nil;
            @autoreleasepool {
                UINavigationController *nav = [self enter:@"testpass123" opening:YES
                                                meanwhile:^(UINavigationController *shown) { (void)shown; }];
                screen = nav.viewControllers[0];
                nav.viewControllers = @[[[UIViewController alloc] init]];
            }
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
            while (screen && deadline.timeIntervalSinceNow > 0) usleep(1000);
            XCTAssertNil(screen, @"Precondition");
            [self waitForTheEndOfTheTask:ios];
            XCTAssertEqualObjects(ios.tasks, (@[kBegun, kEnded]));
        }];
    }
}

- (void)testTheTimeForAnUnlockIsGivenBackOnceWhenItRunsOut {
    INKStandInForIOS *ios = [self standInForIOS];
    [self withTemporaryStore:^(INKWalletStore *store) {
        [store saveMnemonic:kINKTestValidSeed withPassphrase:@"testpass123"];
        UINavigationController *nav = [self enter:@"testpass123" opening:NO
                                        meanwhile:^(UINavigationController *shown) {
            (void)shown;
            [self goToTheBackground:ios];
            if (ios.expired) ios.expired();
            XCTAssertEqualObjects(ios.tasks, (@[kBegun, kEnded]), @"iOS ends an app that does not give it back");
        }];
        XCTAssertTrue([self waitUntil:^BOOL{
            return sOpened && ![[nav.viewControllers[0] valueForKey:@"scrollView"] isHidden];
        } timeout:30.0]);
        [self waitForTheEndOfTheTask:ios];
        XCTAssertEqualObjects(ios.tasks, (@[kBegun, kEnded]));
        XCTAssertTrue(sOpened.walletPtr == NULL);
        XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1);
        XCTAssertEqual([[self storedGuardOf:store] failedAttemptCount], (NSInteger)0);
    }];
}

// These read the keys and close the wallet at once, on the same thread. But iOS may
// suspend the app before that.
- (void)testTheAppAsksForTimeWhileItOpensTheWalletToBeSavedOrPaired {
    INKStandInForIOS *ios = [self standInForIOS];
    UIViewController *(^create)(void) = ^UIViewController *{
        INKCreateWalletViewController *vc = [[INKCreateWalletViewController alloc] init];
        XCTAssertNotNil(vc.view);
        [vc finishGeneration];
        return vc;
    };
    UIViewController *(^import)(void) = ^UIViewController *{
        INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
        XCTAssertNotNil(vc.view);
        [self enterMnemonic:kINKTestValidSeed height:@"3123456" andTapImportOn:vc];
        return vc;
    };
    UIViewController *(^pair)(void) = ^UIViewController *{
        INKExportViewKeyViewController *vc = [[INKExportViewKeyViewController alloc] init];
        vc.mnemonic = [kINKTestValidSeed mutableCopy];
        XCTAssertNotNil(vc.view);
        return vc;
    };
    for (UIViewController *(^start)(void) in @[create, import, pair]) {
        [ios.tasks removeAllObjects];
        sOpened = nil;
        UIViewController *vc = start();
        XCTAssertEqualObjects(ios.tasks, @[kBegun], @"%@", vc);
        [self goToTheBackground:ios];
        [self waitForTheEndOfTheTask:ios];
        XCTAssertEqualObjects(ios.tasks, (@[kBegun, kEnded]), @"%@", vc);
        XCTAssertNotNil(sOpened, @"%@", vc);
        XCTAssertTrue(sOpened.walletPtr == NULL, @"%@", vc);
        ios.state = UIApplicationStateActive;
    }
}


#pragma mark - The lock after five minutes without a touch

/// The clock that decides how long nobody has touched the screen, until the test ends.
- (void)useAsNow:(NSTimeInterval *)now {
    Method method = class_getInstanceMethod([INKAppDelegate class], @selector(now));
    IMP original = method_setImplementation(method, imp_implementationWithBlock(^NSTimeInterval(id me) {
        (void)me;
        return *now;
    }));
    [self addTeardownBlock:^{
        method_setImplementation(method, original);
        // By the real clock again. Otherwise the app would lock at once, in the next test.
        [(INKAppDelegate *)[[UIApplication sharedApplication] delegate] somebodyIsThere];
    }];
}

/// Lets `seconds` go by as the app sees it: it looks every few seconds.
- (void)let:(NSTimeInterval)seconds passOn:(NSTimeInterval *)now {
    INKAppDelegate *app = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    NSTimeInterval end = *now + seconds;
    while (*now < end) {
        *now = MIN(*now + 5.0, end);
        [app lockIfIdle];
    }
}

/// An unlocked app in a store with a wallet, with `wallet` on its main screen.
- (UINavigationController *)unlockedAppWith:(INKWallet *)wallet store:(INKWalletStore *)store {
    if (![store walletExists]) [self saveACompleteWalletIn:store];
    INKAppDelegate *app = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    UINavigationController *original = app.navigationController;
    INKMainViewController *main = [[INKMainViewController alloc] init];
    main.wallet = wallet;
    UINavigationController *nav = app.navigationController = [[UINavigationController alloc] init];
    nav.viewControllers = @[[[INKUnlockViewController alloc] init], main];
    [self addTeardownBlock:^{ app.navigationController = original; }];
    [app somebodyIsThere]; // by the clock of this test
    return nav;
}

- (INKWallet *)openWallet {
    return [[INKWallet alloc] initFromMnemonic:kINKTestValidSeed password:@""];
}

- (void)assertIsLocked:(UINavigationController *)nav wallet:(INKWallet *)wallet {
    XCTAssertEqual(nav.viewControllers.count, (NSUInteger)1);
    [self assertCanBeUsed:nav.topViewController];
    XCTAssertNil(wallet.primaryAddress, @"Closed");
}

- (void)testTheUnlockedAppLocksAfterFiveMinutesWithoutATouch {
    INKStandInForIOS *ios = [self standInForIOS];
    // The class that iOS calls for each touch, on the keyboard and on questions too.
    Method send = class_getInstanceMethod([UIApplication class], @selector(sendEvent:));
    IMP original = method_setImplementation(send, imp_implementationWithBlock(^(id me, id event) { (void)me; (void)event; }));
    [self addTeardownBlock:^{ method_setImplementation(send, original); }];
    [self withTemporaryStore:^(INKWalletStore *store) {
        __block NSTimeInterval now = 1000.0;
        [self useAsNow:&now];
        INKWallet *wallet = [self openWallet];
        UINavigationController *nav = [self unlockedAppWith:wallet store:store];
        NSArray *unlocked = nav.viewControllers;
        [[UIApplication sharedApplication] sendEvent:[[INKTouchEvent alloc] init]];
        [ios.tasks removeAllObjects];
        [self let:299 passOn:&now];
        XCTAssertEqualObjects(nav.viewControllers, unlocked);
        [[UIApplication sharedApplication] sendEvent:[[INKTouchEvent alloc] init]];
        [self let:299 passOn:&now];
        XCTAssertEqualObjects(nav.viewControllers, unlocked);
        XCTAssertNotNil(wallet.primaryAddress);
        XCTAssertEqualObjects(ios.tasks, @[]);
        [self let:1 passOn:&now];
        [self assertIsLocked:nav wallet:wallet];
        [self waitForTheEndOfTheTask:ios];
        XCTAssertEqualObjects(ios.tasks, (@[kBegun, kEnded]), @"The same way as in the background");

        // There is nothing to lock now.
        UIViewController *unlock = nav.topViewController;
        [self let:2000 passOn:&now];
        XCTAssertEqual(nav.topViewController, unlock);
    }];
}

- (void)testTheAppLooksByItselfWhetherItIsIdle {
    INKAppDelegate *app = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    NSTimer *timer = [app valueForKey:@"idleTimer"];
    XCTAssertTrue(timer.isValid);
    XCTAssertLessThanOrEqual(timer.timeInterval, 5.0);
    [self withTemporaryStore:^(INKWalletStore *store) {
        __block NSTimeInterval now = 1000.0;
        [self useAsNow:&now];
        INKWallet *wallet = [self openWallet];
        UINavigationController *nav = [self unlockedAppWith:wallet store:store];
        [self let:200 passOn:&now];
        [app applicationDidBecomeActive:[UIApplication sharedApplication]];
        [self let:299 passOn:&now];
        XCTAssertEqual(nav.viewControllers.count, (NSUInteger)2, @"The five minutes began again");
        now += 1;
        [timer fire];
        [self assertIsLocked:nav wallet:wallet];
    }];
}

// A wallet that is not saved yet would be lost, and so would typed words.
- (void)testNothingLocksBeforeAWalletIsSaved {
    [self withTemporaryStore:^(INKWalletStore *store) {
        [self saveACompleteWalletIn:store];
        __block NSTimeInterval now = 1000.0;
        [self useAsNow:&now];
        INKAppDelegate *app = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
        UINavigationController *original = app.navigationController;
        for (Class screen in @[[INKUnlockViewController class], [INKWelcomeViewController class],
                [INKCreateWalletViewController class], [INKImportMnemonicViewController class],
                [INKSetPassphraseViewController class]]) {
            UIViewController *vc = [[screen alloc] init];
            app.navigationController = [[UINavigationController alloc] initWithRootViewController:vc];
            [self let:1000 passOn:&now];
            XCTAssertEqual(app.navigationController.topViewController, vc, @"%@", screen);
        }
        app.navigationController = original;
    }];
}

// The wallet is stored by then. Whoever finds the phone would have the seed.
- (void)testTheWordsAndTheFirstPairingCodeOfANewWalletLockToo {
    for (NSNumber *pairing in @[@NO, @YES]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            [self saveACompleteWalletIn:store];
            __block NSTimeInterval now = 1000.0;
            [self useAsNow:&now];
            INKAppDelegate *app = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
            UINavigationController *original = app.navigationController;
            [self addTeardownBlock:^{ app.navigationController = original; }];
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:INKBackupUnconfirmedKey];
            INKMnemonicBackupViewController *backup = [[INKMnemonicBackupViewController alloc] init];
            NSMutableString *seed = [kINKTestValidSeed mutableCopy];
            backup.mnemonic = seed;
            UINavigationController *nav = app.navigationController =
                [[UINavigationController alloc] initWithRootViewController:backup];
            [app somebodyIsThere]; // by the clock of this test
            XCTAssertNotNil(backup.view);
            UIViewController *shown = backup;
            if (pairing.boolValue) {
                [self tap:@"I've Written It Down" in:backup];
                shown = nav.topViewController;
                [self waitForTheCodeOf:shown];
            }
            [shown viewWillAppear:NO];
            NSArray *before = nav.viewControllers;
            [self let:599 passOn:&now];
            XCTAssertEqualObjects(nav.viewControllers, before);
            [[INKScreenAwake timer] fire]; // after 10 minutes
            [self let:299 passOn:&now];
            XCTAssertEqualObjects(nav.viewControllers, before);
            XCTAssertEqual(seed.length > 0, !pairing.boolValue);
            [self let:6 passOn:&now];
            [self assertIsLocked:nav wallet:nil];
            // This stack is in no window, so nothing but the notification reaches the screen.
            XCTAssertEqual(seed.length, (NSUInteger)0);
            if (!pairing.boolValue) XCTAssertNil([self labelIn:backup containing:@"washing"]);
            XCTAssertEqual([self backupIsUnconfirmed], !pairing.boolValue);
        }];
    }
}

// Whoever finds the locked phone could otherwise say that the owner has the words.
- (void)testTheQuestionAboutTheBackupGoesWhenTheAppLocks {
    INKAppDelegate *app = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    NSMutableArray *alerts = [self recordAlertViews];
    NSMutableArray *cleared = [NSMutableArray array], *dismissed = [NSMutableArray array];
    [self recordClearedDelegates:cleared dismissals:dismissed of:alerts];
    INKStandInForIOS *ios = [self standInForIOS];
    for (NSNumber *background in @[@NO, @YES]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            NSTimeInterval now = 1000.0;
            [self useAsNow:&now];
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:INKBackupUnconfirmedKey];
            INKWallet *wallet = [self openWallet];
            UINavigationController *nav = [self unlockedAppWith:wallet store:store];
            [app askAboutUnconfirmedBackup];
            UIAlertView *question = alerts.lastObject;
            XCTAssertEqual(question.delegate, (id)app, @"Precondition");
            [cleared removeAllObjects];
            [dismissed removeAllObjects];
            if (background.boolValue) {
                [self goToTheBackground:ios];
                [self comeBack:ios];
            } else {
                [self let:306 passOn:&now];
            }
            [self assertIsLocked:nav wallet:wallet];
            XCTAssertEqualObjects(dismissed, @[question]);
            XCTAssertTrue([cleared containsObject:question]);
            XCTAssertTrue([self backupIsUnconfirmed]);

            // One that has been answered is gone already.
            wallet = [self openWallet];
            nav = [self unlockedAppWith:wallet store:store];
            [app askAboutUnconfirmedBackup];
            XCTAssertNotEqual(alerts.lastObject, question, @"Asked again");
            [app alertView:alerts.lastObject clickedButtonAtIndex:0];
            [dismissed removeAllObjects];
            if (background.boolValue) {
                [self goToTheBackground:ios];
                [self comeBack:ios];
            } else {
                [self let:306 passOn:&now];
            }
            [self assertIsLocked:nav wallet:wallet];
            XCTAssertEqualObjects(dismissed, @[]);
        }];
    }
}

/// Until the thread that a pairing or export screen starts has shown its result. The
/// lock waits while the wallet works, but the clock of these tests runs through minutes
/// in no time. Looking at +[INKWallet isWorking] would not do: the thread may not have
/// begun yet.
- (void)waitForTheCodeOf:(UIViewController *)vc {
    if ([vc isKindOfClass:[INKExportViewKeyViewController class]]) {
        XCTAssertNotNil([self pairingPayloadIn:vc]);
    } else if ([vc isKindOfClass:NSClassFromString(@"INKExportKeyImagesViewController")]) {
        XCTAssertTrue([self waitUntil:^BOOL{
            return ![[[vc valueForKey:@"frameCounterLabel"] text] isEqual:@"Generating…"];
        } timeout:30.0]);
    }
    XCTAssertTrue([self waitUntil:^BOOL{ return ![INKWallet isWorking]; } timeout:30.0]);
}

- (void)testTheFiveMinutesBeginAfterACameraACodeOrTheWordsAndNoSoonerThanTheirOwnTenMinutes {
    [self withTemporaryStore:^(INKWalletStore *store) {
        __block NSTimeInterval now = 1000.0;
        [self useAsNow:&now];
        NSArray *screens = @[@"INKExportViewKeyViewController", @"INKScanTransactionViewController",
            @"INKImportOutputsViewController", @"INKExportKeyImagesViewController", @"INKBroadcastViewController", @"words"];
        for (NSString *name in screens) {
            for (NSNumber *runsOut in @[@NO, @YES]) {
                INKWallet *wallet = [self openWallet];
                UINavigationController *nav = [self unlockedAppWith:wallet store:store];
                UIViewController *vc = nil;
                INKSettingsViewController *settings = nil;
                if ([name isEqual:@"words"]) {
                    settings = [[INKSettingsViewController alloc] init];
                    [nav pushViewController:settings animated:NO];
                    XCTAssertNotNil(settings.view);
                    [settings showReadOnlyMnemonic:kINKTestValidSeed];
                } else {
                    vc = [[NSClassFromString(name) alloc] init];
                    if ([name hasPrefix:@"INKExport"]) [vc setValue:wallet forKey:@"wallet"];
                    [nav pushViewController:vc animated:NO];
                    XCTAssertNotNil(vc.view);
                    [vc viewWillAppear:NO];
                    [self waitForTheCodeOf:vc];
                }
                NSUInteger screensBefore = nav.viewControllers.count;
                XCTAssertTrue([self staysAwake], @"%@", name);
                [self let:599 passOn:&now];
                XCTAssertEqual(nav.viewControllers.count, screensBefore, @"%@", name);
                XCTAssertNotNil(wallet.primaryAddress, @"%@", name);
                if (runsOut.boolValue) {
                    [[INKScreenAwake timer] fire]; // after 10 minutes
                } else {
                    [vc viewWillDisappear:NO];
                    [settings clearMnemonicDisplay];
                }
                [self let:299 passOn:&now];
                XCTAssertEqual(nav.viewControllers.count, screensBefore, @"%@", name);
                [self let:6 passOn:&now];
                [self assertIsLocked:nav wallet:wallet];
                [vc viewWillDisappear:NO];
                [settings clearMnemonicDisplay];
            }
        }
    }];
}

- (void)testTheAppDoesNotLockWhileTheWalletWorks {
    [self withTemporaryStore:^(INKWalletStore *store) {
        __block NSTimeInterval now = 1000.0;
        [self useAsNow:&now];
        INKHeldWallet *wallet = [[INKHeldWallet alloc] initFromMnemonic:kINKTestValidSeed password:@""];
        UINavigationController *nav = [self unlockedAppWith:wallet store:store];
        XCTAssertTrue([wallet holdACall]);
        [self let:1000 passOn:&now];
        XCTAssertEqual(nav.viewControllers.count, (NSUInteger)2);
        XCTAssertTrue([wallet letGo], @"And looking does not wait");
        [self let:299 passOn:&now];
        XCTAssertEqual(nav.viewControllers.count, (NSUInteger)2);
        [self let:6 passOn:&now];
        [self assertIsLocked:nav wallet:wallet];
    }];
}

- (void)testTheAppDoesNotLockWhileSettingsWorksWithThePassphrase {
    NSMutableArray *alerts = [self recordAlerts];
    for (NSNumber *tag in @[@100, @200, @202]) {
        [self withTemporaryStore:^(INKWalletStore *store) {
            __block NSTimeInterval now = 1000.0;
            [self useAsNow:&now];
            INKWallet *wallet = [self openWallet];
            UINavigationController *nav = [self unlockedAppWith:wallet store:store];
            INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
            [nav pushViewController:vc animated:NO];
            XCTAssertNotNil(vc.view);
            if (tag.integerValue == 202) {
                [self answer:200 with:@"oldpass12" on:vc];
                [self answer:201 with:@"newpass12" on:vc];
            }
            dispatch_semaphore_t go = dispatch_semaphore_create(0);
            __block BOOL hold = YES;
            [self beforeEachKeyDerivation:^(NSData *salt) {
                (void)salt;
                if (hold) dispatch_semaphore_wait(go, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
                hold = NO;
            }];
            UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"" message:@"" delegate:nil
                cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
            alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
            alert.tag = tag.integerValue;
            [alert textFieldAtIndex:0].text = tag.integerValue == 202 ? @"newpass12" : @"oldpass12";
            [(id<UIAlertViewDelegate>)vc alertView:alert clickedButtonAtIndex:1];
            [self let:1000 passOn:&now];
            XCTAssertEqual(nav.topViewController, vc, @"%@", tag);
            dispatch_semaphore_signal(go);
            XCTAssertTrue([self waitForSettingsBackgroundWork:vc]);
            XCTAssertEqual([self labelIn:nav.topViewController containing:@"washing"] != nil, tag.integerValue == 100);
            if (tag.integerValue == 202) XCTAssertTrue([alerts.lastObject hasPrefix:@"Passphrase Changed"], @"%@", alerts);
            [vc clearMnemonicDisplay];
            [self let:306 passOn:&now];
            [self assertIsLocked:nav wallet:wallet];
        }];
    }
}

// Nobody has answered for five minutes, and the decrypted seed waits for the answer.
- (void)testTheLockClosesAQuestionOfSettingsAndDropsAnUnfinishedChange {
    NSMutableArray *alerts = [self recordAlertViews];
    NSMutableArray *cleared = [NSMutableArray array], *dismissed = [NSMutableArray array];
    NSMutableArray *secrets = [self recordDecryptedSecrets];
    [self withTemporaryStore:^(INKWalletStore *store) {
        __block NSTimeInterval now = 1000.0;
        [self useAsNow:&now];
        INKWallet *wallet = [self openWallet];
        UINavigationController *nav = [self unlockedAppWith:wallet store:store];
        INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
        [nav pushViewController:vc animated:NO];
        XCTAssertNotNil(vc.view);
        [secrets removeAllObjects];
        [self askQuestion:202 on:vc];
        UIAlertView *open = alerts.lastObject;
        XCTAssertEqual(open.tag, 202, @"Precondition");
        XCTAssertGreaterThan([secrets.firstObject length], (NSUInteger)0, @"Precondition");
        [self recordClearedDelegates:cleared dismissals:dismissed of:alerts];
        [self let:306 passOn:&now];
        [self assertIsLocked:nav wallet:wallet];
        XCTAssertEqualObjects(dismissed, @[open]);
        XCTAssertTrue([cleared containsObject:open]);
        for (NSString *secret in secrets) XCTAssertEqual(secret.length, (NSUInteger)0);
        XCTAssertEqualObjects([store loadMnemonicWithPassphrase:@"oldpass12"], kINKTestValidSeed);
    }];
}

- (void)testTheLockDropsATransactionUnderReview {
    [self withTemporaryStore:^(INKWalletStore *store) {
        __block NSTimeInterval now = 1000.0;
        [self useAsNow:&now];
        __block NSUInteger disposals = 0;
        SEL dispose = NSSelectorFromString(@"disposeOfUnsignedTx:");
        Method method = class_getClassMethod([INKWallet class], dispose);
        void (*original)(id, SEL, void *) = (void (*)(id, SEL, void *))method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^(id cls, void *tx) {
            disposals++;
            original(cls, dispose, tx);
        }));
        [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
        INKWallet *wallet = [self openWallet];
        UINavigationController *nav = [self unlockedAppWith:wallet store:store];
        INKReviewTransactionViewController *review = [[INKReviewTransactionViewController alloc] init];
        review.wallet = wallet;
        review.urPayload = kINKSignableTxUR;
        [nav pushViewController:review animated:NO];
        XCTAssertNotNil(review.view);
        XCTAssertTrue([self waitUntil:^BOOL{ return [self buttonTitled:@"Sign & Seal" in:review].enabled; } timeout:30.0]);
        XCTAssertEqual(disposals, (NSUInteger)0);
        // Comparing an address takes longer than the minute that README advises for the
        // phone's own lock. Inkan's five minutes count all the same.
        XCTAssertTrue([self staysAwake]);
        XCTAssertFalse([INKScreenAwake isAwake]);
        [self let:299 passOn:&now];
        XCTAssertEqual(nav.topViewController, review);
        [self let:7 passOn:&now];
        [self assertIsLocked:nav wallet:wallet];
        XCTAssertFalse([self staysAwake]);
        XCTAssertEqual(disposals, (NSUInteger)1);
        XCTAssertTrue([self waitUntil:^BOOL{ return [review valueForKey:@"loadedTransaction"] == nil; } timeout:5.0]);
        XCTAssertEqual(disposals, (NSUInteger)1);
    }];
}

@end
