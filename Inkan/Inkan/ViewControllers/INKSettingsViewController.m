// INKSettingsViewController.m
#import "INKSettingsViewController.h"
#import "INKExportViewKeyViewController.h"
#import "INKWelcomeViewController.h"
#import <CoreImage/CoreImage.h>
#import "../Theme/INKTheme.h"
#import "../Utilities/INKScreenAwake.h"
#import "../Logo/INKSealView.h"
#import "../Storage/INKWalletStore.h"
#import "../Storage/INKBruteForceGuard.h"
#import "../INKAppDelegate.h"
#import <objc/runtime.h>

// Associated object keys for passphrase change flow
static const void *kPendingMnemonicKey   = &kPendingMnemonicKey;
static const void *kPendingNewPassKey    = &kPendingNewPassKey;
static const void *kPendingCachedKeysKey = &kPendingCachedKeysKey;
static const void *kPendingOldPassKey    = &kPendingOldPassKey;

// Row indices
typedef NS_ENUM(NSInteger, INKSettingsRow) {
    INKSettingsRowViewAddress    = 0,
    INKSettingsRowViewSeed       = 1,
    INKSettingsRowExportViewKey  = 2,
    INKSettingsRowChangePass     = 3,
    INKSettingsRowWipe           = 4,
    INKSettingsRowCount          = 5
};

@interface INKSettingsViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView   *tableView;
@property (nonatomic, strong) INKWalletStore *walletStore;
@property (nonatomic, strong) INKBruteForceGuard *guard;
@property (nonatomic, assign) BOOL           wiping;
/// YES while a new passphrase is being saved, from the pending data below.
@property (nonatomic, assign) BOOL           saving;
/// The alert that will send its answer here. iOS 7 does not clear the delegate
/// of an alert when the delegate goes.
@property (nonatomic, strong) UIAlertView   *openAlert;
/// Timer to auto-clear the mnemonic label after 60 seconds.
@property (nonatomic, strong) NSTimer *mnemonicClearTimer;
/// Weak reference to the mnemonic label in the pushed read-only VC.
@property (nonatomic, weak)   UILabel *mnemonicDisplayLabel;
/// Loading overlay shown while PBKDF2 runs on a background thread.
@property (nonatomic, strong) UIView *loadingOverlay;
@property (nonatomic, strong) UIActivityIndicatorView *loadingSpinner;
@property (nonatomic, strong) UILabel *loadingLabel;
- (void)clearMnemonicDisplay;
- (void)hideMnemonicAfterTimeout;
@end

// NSTimer keeps a strong reference to its target until it is invalidated.
// With the settings screen as the target, the auto-clear timer kept the
// screen alive for up to 60 seconds after it was dismissed, so the timer
// invalidation in -dealloc could never run. The timer targets this object
// instead, which holds the screen weakly.
@interface INKMnemonicClearTimerTarget : NSObject
@property (nonatomic, weak) INKSettingsViewController *owner;
- (void)timerFired:(NSTimer *)timer;
@end

@implementation INKMnemonicClearTimerTarget
- (void)timerFired:(NSTimer *)timer {
    (void)timer;
    [self.owner hideMnemonicAfterTimeout];
}
@end

@implementation INKSettingsViewController

- (void)dealloc {
    [_mnemonicClearTimer invalidate];
    _mnemonicClearTimer = nil;
    // Not dismissed: this can run on another thread than the main one.
    _openAlert.delegate = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self clearPendingPassphraseData];
}

/// The unlock screen replaces this one when the app comes back.
- (void)didEnterBackground {
    UIAlertView *alert = self.openAlert;
    self.openAlert = nil;
    alert.delegate = nil;
    [alert dismissWithClickedButtonIndex:alert.cancelButtonIndex animated:NO];
    if (!self.saving) [self clearPendingPassphraseData];
}

/// Shows an alert whose answer comes to this screen.
- (void)ask:(UIAlertView *)alert {
    self.openAlert = alert;
    [alert show];
}

/// Nil out all sensitive associated objects used during passphrase change.
- (void)clearPendingPassphraseData {
    objc_setAssociatedObject(self, kPendingMnemonicKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, kPendingNewPassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, kPendingCachedKeysKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, kPendingOldPassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // When user navigates back from the mnemonic display VC, clear the label.
    [self clearMnemonicDisplay];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Settings";
    self.view.backgroundColor = [INKTheme backgroundColor];

    INKAppDelegate *appDelegate = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    self.walletStore = appDelegate.walletStore;
    self.guard = [[INKBruteForceGuard alloc] initWithStoragePath:[self.walletStore guardPath]];

    self.tableView = [[UITableView alloc] initWithFrame:self.view.bounds
                                                  style:UITableViewStyleGrouped];
    self.tableView.dataSource = self;
    self.tableView.delegate   = self;
    self.tableView.backgroundColor = [INKTheme backgroundColor];
    self.tableView.separatorColor = [[UIColor whiteColor] colorWithAlphaComponent:0.1];
    [self.view addSubview:self.tableView];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(didEnterBackground)
                                                 name:UIApplicationDidEnterBackgroundNotification
                                               object:nil];
}

#pragma mark - UITableViewDataSource

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return INKSettingsRowCount;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"SettingsCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                      reuseIdentifier:@"SettingsCell"];
    }

    cell.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.05];
    cell.textLabel.font = [INKTheme bodyFont];
    cell.accessoryType  = UITableViewCellAccessoryDisclosureIndicator;

    switch ((INKSettingsRow)indexPath.row) {
        case INKSettingsRowViewAddress:
            cell.textLabel.text  = @"View Address";
            cell.textLabel.textColor = [INKTheme textColor];
            break;
        case INKSettingsRowViewSeed:
            cell.textLabel.text  = @"View Mnemonic Seed";
            cell.textLabel.textColor = [INKTheme textColor];
            break;
        case INKSettingsRowExportViewKey:
            cell.textLabel.text  = @"Export View Key";
            cell.textLabel.textColor = [INKTheme textColor];
            break;
        case INKSettingsRowChangePass:
            cell.textLabel.text  = @"Change Passphrase";
            cell.textLabel.textColor = [INKTheme textColor];
            break;
        case INKSettingsRowWipe:
            cell.textLabel.text  = @"Wipe Wallet";
            cell.textLabel.textColor = [INKTheme dangerColor];
            cell.accessoryType = UITableViewCellAccessoryNone;
            break;
        case INKSettingsRowCount:
            break;
    }

    return cell;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    return 52.0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return @"WALLET";
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    switch ((INKSettingsRow)indexPath.row) {
        case INKSettingsRowViewAddress:    [self showAddress];         break;
        case INKSettingsRowViewSeed:       [self promptViewSeed];      break;
        case INKSettingsRowExportViewKey:  [self pushExportViewKey];   break;
        case INKSettingsRowChangePass:     [self promptChangePass];    break;
        case INKSettingsRowWipe:           [self confirmWipe];         break;
        case INKSettingsRowCount:          break;
    }
}

#pragma mark - View Address

- (void)showAddress {
    UIViewController *vc = [[UIViewController alloc] init];
    vc.title = @"Address";
    vc.view.backgroundColor = [INKTheme backgroundColor];

    CGFloat width = self.view.bounds.size.width;
    CGFloat margin = 20;
    CGFloat y = 10;

    // QR code
    CGFloat qrSize = 160;
    UIImage *qrImage = [self sharpQRForString:self.walletAddress size:qrSize * 2];
    UIImageView *qrView = [[UIImageView alloc] initWithImage:qrImage];
    qrView.frame = CGRectMake((width - qrSize) / 2.0, y, qrSize, qrSize);
    qrView.backgroundColor = [UIColor whiteColor];
    [vc.view addSubview:qrView];
    y += qrSize + 12;

    // Full address
    UILabel *addrLabel = [[UILabel alloc] init];
    addrLabel.text = self.walletAddress ?: @"(no address)";
    addrLabel.font = [UIFont fontWithName:@"Courier" size:9];
    addrLabel.textColor = [INKTheme textColor];
    addrLabel.numberOfLines = 0;
    addrLabel.textAlignment = NSTextAlignmentCenter;
    CGSize sz = [addrLabel sizeThatFits:CGSizeMake(width - margin * 2, CGFLOAT_MAX)];
    addrLabel.frame = CGRectMake(margin, y, width - margin * 2, sz.height);
    [vc.view addSubview:addrLabel];
    y += sz.height + 12;

    // Tap to copy
    UILabel *hint = [[UILabel alloc] init];
    hint.text = @"Tap address to copy";
    hint.font = [UIFont systemFontOfSize:11];
    hint.textColor = [INKTheme subtitleColor];
    hint.textAlignment = NSTextAlignmentCenter;
    hint.frame = CGRectMake(0, y, width, 16);
    [vc.view addSubview:hint];

    // Copy on tap (attach to label, not entire view)
    addrLabel.userInteractionEnabled = YES;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(copyAddress)];
    [addrLabel addGestureRecognizer:tap];

    [self.navigationController pushViewController:vc animated:YES];
}

- (void)copyAddress {
    [UIPasteboard generalPasteboard].string = self.walletAddress;
    [INKAppDelegate setDidCopyToClipboard];
}

- (UIImage *)sharpQRForString:(NSString *)string size:(CGFloat)size {
    if (!string) return nil;
    NSData *data = [string dataUsingEncoding:NSUTF8StringEncoding];
    CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [filter setValue:data forKey:@"inputMessage"];
    [filter setValue:@"M" forKey:@"inputCorrectionLevel"];
    CIImage *ci = filter.outputImage;
    if (!ci) return nil;
    CGFloat scale = size / ci.extent.size.width;
    ci = [ci imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
    static CIContext *ctx = nil;
    if (!ctx) {
        ctx = [CIContext contextWithOptions:nil];
    }
    CGImageRef cg = [ctx createCGImage:ci fromRect:ci.extent];
    if (!cg) return nil;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), YES, 1.0);
    CGContextRef bctx = UIGraphicsGetCurrentContext();
    CGContextSetInterpolationQuality(bctx, kCGInterpolationNone);
    CGContextDrawImage(bctx, CGRectMake(0, 0, size, size), cg);
    UIImage *result = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    CGImageRelease(cg);
    return result;
}

#pragma mark - View Seed


- (void)promptViewSeed {
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"Enter Passphrase"
              message:@"Enter your passphrase to reveal the mnemonic seed."
             delegate:self
    cancelButtonTitle:@"Cancel"
    otherButtonTitles:@"Reveal", nil];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    alert.tag = 100; // view seed
    [self ask:alert];
}

#pragma mark - Export View Key

- (void)pushExportViewKey {
    INKExportViewKeyViewController *vc = [[INKExportViewKeyViewController alloc] init];
    vc.wallet = self.wallet;
    vc.restoreHeight = self.restoreHeight;
    vc.restoreHeightUnknown = self.restoreHeightUnknown;
    [self.navigationController pushViewController:vc animated:YES];
}

#pragma mark - Change Passphrase

- (void)promptChangePass {
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"Current Passphrase"
              message:@"Enter your current passphrase."
             delegate:self
    cancelButtonTitle:@"Cancel"
    otherButtonTitles:@"Next", nil];
    alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
    alert.tag = 200; // change pass: step 1
    [self ask:alert];
}

#pragma mark - Wipe

- (void)confirmWipe {
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"Wipe Wallet"
              message:@"This will permanently erase all wallet data from this device. "
                       @"Make sure you have your mnemonic backed up."
             delegate:self
    cancelButtonTitle:@"Cancel"
    otherButtonTitles:@"Wipe", nil];
    alert.tag = 300; // wipe
    [self ask:alert];
}

- (void)performWipe {
    self.wiping = YES;
    [self.walletStore wipe];
    [self.guard reset];
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:INKCakeConnectedKey];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKLastSyncedTimestampKey];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKBackupUnconfirmedKey];
    [[NSUserDefaults standardUserDefaults] synchronize];

    // Defer nav stack replacement so we're not inside the alert callback.
    INKAppDelegate *appDelegate = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    UINavigationController *nav = self.navigationController ?: appDelegate.navigationController;
    dispatch_async(dispatch_get_main_queue(), ^{
        INKWelcomeViewController *welcome = [[INKWelcomeViewController alloc] init];
        nav.viewControllers = @[welcome];
    });
}

#pragma mark - UIAlertViewDelegate

- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)buttonIndex {
    // Answered. It is still on the screen for a moment and may outlive this one.
    alertView.delegate = nil;
    if (alertView == self.openAlert) self.openAlert = nil;

    // Guard: if VC is no longer in the nav stack (e.g. app foregrounded
    // and nav was replaced while alert was showing), clean up and bail.
    if (!self.navigationController || self.wiping) {
        [self clearPendingPassphraseData];
        return;
    }

    NSString *cancelTitle = [alertView buttonTitleAtIndex:alertView.cancelButtonIndex];
    BOOL isCancelled = [[alertView buttonTitleAtIndex:buttonIndex] isEqualToString:cancelTitle];

    // View seed
    if (alertView.tag == 100) {
        if (isCancelled) return;
        if (![self.guard isDelayElapsed]) {
            [self showDelay];
            return;
        }
        NSString *passphrase = [[alertView textFieldAtIndex:0] text] ?: @"";

        // Dispatch PBKDF2 to a background thread with 4MB stack (issue 529).
        [self showLoadingOverlayWithMessage:@"Decrypting..."];
        NSThread *t = [[NSThread alloc] initWithTarget:self
                                              selector:@selector(performViewSeedWithPassphrase:)
                                                object:passphrase];
        t.stackSize = 4 * 1024 * 1024;
        [t start];
        return;
    }

    // Change pass: step 1 — verify old pass
    if (alertView.tag == 200) {
        if (isCancelled) return;
        if (![self.guard isDelayElapsed]) {
            [self showDelay];
            return;
        }
        NSString *oldPass = [[alertView textFieldAtIndex:0] text] ?: @"";

        // Dispatch PBKDF2 to a background thread with 4MB stack (issue 529).
        // UI resumes on main when done.
        [self showLoadingOverlayWithMessage:@"Verifying..."];
        NSThread *t = [[NSThread alloc] initWithTarget:self
                                              selector:@selector(performChangePassVerifyWithOldPass:)
                                                object:oldPass];
        t.stackSize = 4 * 1024 * 1024;
        [t start];
        return;
    }

    // Change pass: step 2 — new passphrase
    if (alertView.tag == 201) {
        if (isCancelled) {
            [self clearPendingPassphraseData];
            return;
        }
        NSString *newPass = [[alertView textFieldAtIndex:0] text] ?: @"";
        if (newPass.length == 0) {
            [self clearPendingPassphraseData];
            [self showError:@"New passphrase cannot be empty."];
            return;
        }
        if (newPass.length < 8) {
            [self clearPendingPassphraseData];
            [self showError:@"New passphrase must be at least 8 characters."];
            return;
        }
        NSString *oldPass = objc_getAssociatedObject(self, kPendingOldPassKey);
        if ([newPass isEqualToString:oldPass]) {
            [self clearPendingPassphraseData];
            [self showError:@"New passphrase must be different from the current one."];
            return;
        }
        objc_setAssociatedObject(self, kPendingNewPassKey, newPass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        UIAlertView *confirmAlert = [[UIAlertView alloc]
            initWithTitle:@"Confirm New Passphrase"
                  message:@"Re-enter your new passphrase."
                 delegate:self
        cancelButtonTitle:@"Cancel"
        otherButtonTitles:@"Save", nil];
        confirmAlert.alertViewStyle = UIAlertViewStyleSecureTextInput;
        confirmAlert.tag = 202;
        [self ask:confirmAlert];
        return;
    }

    // Change pass: step 3 — confirm
    if (alertView.tag == 202) {
        if (isCancelled) {
            [self clearPendingPassphraseData];
            return;
        }
        NSString *confirm   = [[alertView textFieldAtIndex:0] text] ?: @"";
        NSString *newPass   = objc_getAssociatedObject(self, kPendingNewPassKey);

        if (![confirm isEqualToString:newPass]) {
            [self clearPendingPassphraseData];
            [self showError:@"Passphrases do not match."];
            return;
        }

        // Dispatch PBKDF2 save to a background thread with 4MB stack (issue 529).
        self.saving = YES;
        [self showLoadingOverlayWithMessage:@"Saving..."];
        NSThread *t = [[NSThread alloc] initWithTarget:self
                                              selector:@selector(performChangePassSave)
                                                object:nil];
        t.stackSize = 4 * 1024 * 1024;
        [t start];
        return;
    }

    // Wipe confirmation
    if (alertView.tag == 300) {
        if (isCancelled) return;
        [self performWipe];
        return;
    }

}

#pragma mark - Background PBKDF2 threads (issue 529)

/// Runs on a background NSThread with 4MB stack. Decrypts the mnemonic
/// via PBKDF2, then dispatches the result back to the main thread.
- (void)performViewSeedWithPassphrase:(NSString *)passphrase {
    @autoreleasepool {
        NSString *mnemonic = nil;
        INKPassphraseVerdict verdict = [self.walletStore checkPassphrase:passphrase
                                                               countedBy:self.guard
                                                                mnemonic:&mnemonic
                                                                    keys:NULL
                                                          keysUnreadable:NULL];

        dispatch_async(dispatch_get_main_queue(), ^{
            // Keeps self on purpose: see acceptVerdict:.
            [self hideLoadingOverlay];
            if (![self acceptVerdict:verdict wrongMessage:@"Incorrect passphrase"]) return;
            [self showReadOnlyMnemonic:mnemonic];
        });
    }
}

/// Acts on what an entered passphrase turned out to be. It has been counted
/// already. Returns YES if it was correct and this screen is still there to go
/// on. Otherwise says why not, or erases the wallet after too many wrong ones,
/// even if the user has left this screen or the unlock screen has replaced it.
- (BOOL)acceptVerdict:(INKPassphraseVerdict)verdict wrongMessage:(NSString *)wrongMessage {
    if (verdict == INKPassphraseCorrect) return self.navigationController != nil;
    if (verdict == INKPassphraseTooSoon) {
        [self showDelay];
    } else if (verdict != INKPassphraseWrong) {
        [self showError:[INKWalletStore warningForVerdict:verdict]];
    } else if ([self.guard shouldWipe]) {
        [self performWipe];
        UIAlertView *alert = [[UIAlertView alloc]
            initWithTitle:@"Wallet Wiped"
                  message:@"Too many failed attempts. The wallet has been erased."
                 delegate:nil
        cancelButtonTitle:@"OK"
        otherButtonTitles:nil];
        [alert show];
    } else {
        NSString *warning = [self.guard wipeWarning];
        [self showError:[NSString stringWithFormat:@"%@ (%ld/%ld attempts).%@", wrongMessage,
            (long)[self.guard failedAttemptCount], (long)INKWipeThreshold,
            warning ? [NSString stringWithFormat:@" %@.", warning] : @""]];
    }
    return NO;
}

- (void)showDelay {
    NSInteger secs = (NSInteger)ceil([self.guard remainingDelaySeconds]);
    [self showError:[NSString stringWithFormat:@"%@ Try again in %lds.",
        [self.guard lostCountWarning] ?: @"Too many attempts.", (long)secs]];
}

/// Runs on a background NSThread with 4MB stack. Verifies the old passphrase
/// by loading the mnemonic and cached keys (one PBKDF2 call), then prompts
/// for the new passphrase on the main thread.
- (void)performChangePassVerifyWithOldPass:(NSString *)oldPass {
    @autoreleasepool {
        NSString *mnemonic = nil;
        NSDictionary *cachedKeys = nil;
        BOOL keysUnreadable = NO;
        INKPassphraseVerdict verdict = [self.walletStore checkPassphrase:oldPass
                                                               countedBy:self.guard
                                                                mnemonic:&mnemonic
                                                                    keys:&cachedKeys
                                                          keysUnreadable:&keysUnreadable];

        dispatch_async(dispatch_get_main_queue(), ^{
            // Keeps self on purpose: see acceptVerdict:.
            [self hideLoadingOverlay];
            if (![self acceptVerdict:verdict wrongMessage:@"Incorrect current passphrase"]) return;
            // The user has left the app. The unlock screen will replace this one,
            // and nothing may be left of the change.
            if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
                [self clearPendingPassphraseData];
                return;
            }
            if (keysUnreadable) {
                // Saving would replace the key record, which may well be good,
                // with none, and the restore height would be lost.
                [self showError:[INKWalletStore warningForVerdict:INKPassphraseNotChecked]];
                return;
            }

            // Store mnemonic and cached keys temporarily via associated objects.
            objc_setAssociatedObject(self, kPendingMnemonicKey, mnemonic, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(self, kPendingOldPassKey, oldPass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(self, kPendingCachedKeysKey, cachedKeys, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

            UIAlertView *newPassAlert = [[UIAlertView alloc]
                initWithTitle:@"New Passphrase"
                      message:@"Enter your new passphrase."
                     delegate:self
            cancelButtonTitle:@"Cancel"
            otherButtonTitles:@"Next", nil];
            newPassAlert.alertViewStyle = UIAlertViewStyleSecureTextInput;
            newPassAlert.tag = 201;
            [self ask:newPassAlert];
        });
    }
}

/// Runs on a background NSThread with 4MB stack. Re-encrypts the mnemonic
/// and cached keys with the new passphrase (PBKDF2 in saveMnemonic:...),
/// then shows a success/failure alert on the main thread.
- (void)performChangePassSave {
    @autoreleasepool {
        NSString *newPass       = objc_getAssociatedObject(self, kPendingNewPassKey);
        NSString *mnemonic      = objc_getAssociatedObject(self, kPendingMnemonicKey);
        NSDictionary *cachedKeys = objc_getAssociatedObject(self, kPendingCachedKeysKey);

        BOOL saved = [self.walletStore saveMnemonic:mnemonic
                                            address:cachedKeys[@"address"]
                                            viewKey:cachedKeys[@"viewKey"]
                                           spendKey:cachedKeys[@"spendKey"]
                                      restoreHeight:[cachedKeys[INKRestoreHeightKey] unsignedLongLongValue]
                                     withPassphrase:newPass];

        dispatch_async(dispatch_get_main_queue(), ^{
            // Keeps self on purpose: the unlock screen may have replaced this
            // one, and the user must still learn which passphrase is in force.
            [self hideLoadingOverlay];
            self.saving = NO;

            // Clear sensitive data from associated objects immediately
            [self clearPendingPassphraseData];

            if (!saved) {
                [self showError:@"Your passphrase has not been changed. The current passphrase still "
                                @"opens the wallet. Check free space, then try again."];
                return;
            }

            UIAlertView *successAlert = [[UIAlertView alloc]
                initWithTitle:@"Passphrase Changed"
                      message:@"Your passphrase has been updated."
                     delegate:nil
            cancelButtonTitle:@"OK"
            otherButtonTitles:nil];
            [successAlert show];
        });
    }
}

#pragma mark - Helpers

- (void)showReadOnlyMnemonic:(NSString *)mnemonic {
    // Reuse a simple fullscreen display
    UIViewController *vc = [[UIViewController alloc] init];
    vc.title = @"Mnemonic Seed";
    vc.view.backgroundColor = [INKTheme backgroundColor];

    CGFloat margin = 20.0;
    CGFloat width  = vc.view.bounds.size.width;
    CGFloat usableW = width - margin * 2.0;

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:vc.view.bounds];
    scroll.backgroundColor = [UIColor clearColor];
    [vc.view addSubview:scroll];

    UILabel *warningLabel = [[UILabel alloc] init];
    warningLabel.text = @"Never share your mnemonic with anyone.";
    warningLabel.font = [UIFont boldSystemFontOfSize:13.0];
    warningLabel.textColor = [INKTheme dangerColor];
    warningLabel.textAlignment = NSTextAlignmentCenter;
    warningLabel.numberOfLines = 0;
    CGSize warnSize = [warningLabel sizeThatFits:CGSizeMake(usableW, CGFLOAT_MAX)];
    warningLabel.frame = CGRectMake(margin, 80.0, usableW, warnSize.height);
    [scroll addSubview:warningLabel];

    UILabel *mnemonicLabel = [[UILabel alloc] init];
    mnemonicLabel.text = mnemonic;
    mnemonicLabel.font = [INKTheme monoFont];
    mnemonicLabel.textColor = [INKTheme textColor];
    mnemonicLabel.numberOfLines = 0;
    mnemonicLabel.textAlignment = NSTextAlignmentCenter;
    mnemonicLabel.tag = 481;  // Tag for test access + cleanup
    CGSize mnemonicSize = [mnemonicLabel sizeThatFits:CGSizeMake(usableW, CGFLOAT_MAX)];
    mnemonicLabel.frame = CGRectMake(margin,
                                      CGRectGetMaxY(warningLabel.frame) + 24.0,
                                      usableW, mnemonicSize.height);
    [scroll addSubview:mnemonicLabel];
    scroll.contentSize = CGSizeMake(width, CGRectGetMaxY(mnemonicLabel.frame) + 40.0);

    // Store weak ref so we can clear it on dismiss / timeout
    self.mnemonicDisplayLabel = mnemonicLabel;

    // Auto-clear after 60 seconds (target/selector — no blocks for iOS 7).
    // The timer's target holds this screen weakly so the timer does not keep
    // it alive (see INKMnemonicClearTimerTarget).
    [self.mnemonicClearTimer invalidate];
    INKMnemonicClearTimerTarget *timerTarget = [[INKMnemonicClearTimerTarget alloc] init];
    timerTarget.owner = self;
    self.mnemonicClearTimer = [NSTimer scheduledTimerWithTimeInterval:60.0
                                                              target:timerTarget
                                                            selector:@selector(timerFired:)
                                                            userInfo:nil
                                                             repeats:NO];
    [INKScreenAwake startFor:self];

    [self.navigationController pushViewController:vc animated:YES];
}

/// Called by the 60-second timer.
- (void)hideMnemonicAfterTimeout {
    UILabel *label = self.mnemonicDisplayLabel;
    [self clearMnemonicDisplay];
    label.text = @"Hidden after 60 seconds. Go back and open it again.";
}

/// Clear the mnemonic label text and invalidate the auto-clear timer.
/// Called by: (a) the 60-second timer, (b) viewDidAppear (user navigated back).
- (void)clearMnemonicDisplay {
    [INKScreenAwake stopFor:self];
    self.mnemonicDisplayLabel.text = @"";
    self.mnemonicDisplayLabel = nil;
    [self.mnemonicClearTimer invalidate];
    self.mnemonicClearTimer = nil;
}

- (void)showLoadingOverlayWithMessage:(NSString *)message {
    if (self.loadingOverlay) return;  // already showing

    UIView *overlay = [[UIView alloc] initWithFrame:self.view.bounds];
    overlay.backgroundColor = [INKTheme backgroundColor];
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:overlay];
    self.loadingOverlay = overlay;

    CGFloat midX = overlay.bounds.size.width / 2.0;
    CGFloat midY = overlay.bounds.size.height / 2.0;

    self.loadingSpinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    self.loadingSpinner.center = CGPointMake(midX, midY - 15);
    [overlay addSubview:self.loadingSpinner];
    [self.loadingSpinner startAnimating];

    self.loadingLabel = [[UILabel alloc] init];
    self.loadingLabel.text = message ?: @"Decrypting...";
    self.loadingLabel.font = [INKTheme bodyFont];
    self.loadingLabel.textColor = [INKTheme subtitleColor];
    self.loadingLabel.textAlignment = NSTextAlignmentCenter;
    self.loadingLabel.frame = CGRectMake(0, midY + 15, overlay.bounds.size.width, 24);
    [overlay addSubview:self.loadingLabel];
}

- (void)hideLoadingOverlay {
    [self.loadingSpinner stopAnimating];
    [self.loadingOverlay removeFromSuperview];
    self.loadingOverlay = nil;
    self.loadingSpinner = nil;
    self.loadingLabel = nil;
}

- (void)showError:(NSString *)message {
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"Error"
              message:message
             delegate:nil
    cancelButtonTitle:@"OK"
    otherButtonTitles:nil];
    [alert show];
}

@end
