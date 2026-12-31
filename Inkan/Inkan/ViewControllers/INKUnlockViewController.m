// INKUnlockViewController.m
#import "INKUnlockViewController.h"
#import "INKMainViewController.h"
#import "INKWelcomeViewController.h"
#import "../Crypto/INKWallet.h"
#import "../Theme/INKTheme.h"
#import "../Utilities/INKBackgroundTime.h"
#import "../Utilities/INKScreenAwake.h"
#import "../Logo/INKSealView.h"
#import "../Storage/INKBruteForceGuard.h"
#import "../Storage/INKWalletStore.h"
#import "../Storage/INKSecureStorage.h"
#import "../Utilities/INKSecurityUtils.h"
#import "../INKAppDelegate.h"

// The warning label is two lines high, and four when it may use the space of
// the countdown below it.
static CGFloat const kWarningHeight    = 36.0;
static CGFloat const kCountdownGap     = 4.0;
static CGFloat const kCountdownHeight  = 28.0;

// Shown when the wallet does not open although the passphrase is right. The
// stored wallet has not been found to be bad, so this must not suggest a wipe: it
// would destroy an intact wallet. See also +[INKWalletStore warningForVerdict:].
static NSString *const kCannotOpenWarning =
    @"Could not open the wallet. Your wallet data has not been changed. "
    @"Restart Inkan and try again.";

// In the parameters of createWalletOnThread:, when the key record is there but
// could not be read.
static NSString *const kKeysUnreadable = @"keysUnreadable";
// And when it holds everything that saving the wallet again would put there.
static NSString *const kKeysComplete = @"keysComplete";
// The address in the key record.
static NSString *const kCachedAddress = @"cachedAddress";
// The wallet file that was opened, encrypted.
static NSString *const kWalletFile = @"walletFile";

// Not about the passphrase, so anything else to say comes before it.
static NSString *const kCannotKeepCountWarning =
    @"This phone cannot store the count of wrong passphrases. There is no delay and no wipe.";

@interface INKUnlockViewController () <UITextFieldDelegate, UIAlertViewDelegate>
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UITextField  *passphraseField;
@property (nonatomic, strong) UIButton     *unlockButton;
@property (nonatomic, strong) UILabel      *countdownLabel;
@property (nonatomic, strong) UILabel      *warningLabel;
@property (nonatomic, strong) NSTimer      *countdownTimer;
@property (nonatomic, strong) INKBruteForceGuard *guard;
@property (nonatomic, assign) BOOL           lookingAtCounter;
@property (atomic, strong) INKWalletStore     *walletStore;
@property (nonatomic, strong) UIActivityIndicatorView *loadingSpinner;
@property (nonatomic, strong) UILabel            *loadingLabel;
/// Call this once when an unlock has ended, in whichever way.
@property (atomic, copy) void (^giveTimeBack)(void);
@end

@implementation INKUnlockViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"";
    self.view.backgroundColor = [INKTheme backgroundColor];

    // Resolve dependencies from app delegate
    INKAppDelegate *appDelegate = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    self.walletStore = appDelegate.walletStore;

    self.guard = [[INKBruteForceGuard alloc] initWithStoragePath:[self.walletStore guardPath]];

    CGRect bounds = self.view.bounds;
    CGFloat width  = bounds.size.width;
    CGFloat margin = 20.0;
    CGFloat usableW = width - margin * 2.0;

    self.scrollView = [[UIScrollView alloc] initWithFrame:bounds];
    self.scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.scrollView];

    // Compact seal
    INKSealView *seal = [[INKSealView alloc] initWithSize:INKSealSizeLarge];
    CGFloat sealDim = 80.0;
    seal.frame = CGRectMake((width - sealDim) / 2.0, 20.0, sealDim, sealDim);
    [self.scrollView addSubview:seal];

    // "INKAN" wordmark
    UILabel *titleLabel = [[UILabel alloc] init];
    NSMutableAttributedString *attrTitle =
        [[NSMutableAttributedString alloc] initWithString:@"INKAN"];
    // Kern all but last char (trailing kern shifts text off-center)
    if (attrTitle.length > 1) {
        [attrTitle addAttribute:NSKernAttributeName
                          value:@8.0
                          range:NSMakeRange(0, attrTitle.length - 1)];
    }
    [attrTitle addAttribute:NSFontAttributeName
                      value:[UIFont boldSystemFontOfSize:24.0]
                      range:NSMakeRange(0, attrTitle.length)];
    [attrTitle addAttribute:NSForegroundColorAttributeName
                      value:[INKTheme textColor]
                      range:NSMakeRange(0, attrTitle.length)];
    titleLabel.attributedText = attrTitle;
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.frame = CGRectMake(0.0, CGRectGetMaxY(seal.frame) + 10.0, width, 34.0);
    [self.scrollView addSubview:titleLabel];

    // Passphrase field
    CGFloat fieldY = CGRectGetMaxY(titleLabel.frame) + 20.0;
    self.passphraseField = [self buildSecureField:@"Passphrase" height:50.0];
    self.passphraseField.frame = CGRectMake(margin, fieldY, usableW, 50.0);
    self.passphraseField.returnKeyType = UIReturnKeyDone;
    self.passphraseField.delegate = self;
    [self.scrollView addSubview:self.passphraseField];

    // Warning label (attempts remaining)
    self.warningLabel = [[UILabel alloc] init];
    self.warningLabel.textColor = [INKTheme dangerColor];
    self.warningLabel.font = [UIFont boldSystemFontOfSize:13.0];
    self.warningLabel.textAlignment = NSTextAlignmentCenter;
    self.warningLabel.numberOfLines = 0;
    self.warningLabel.hidden = YES;
    self.warningLabel.frame = CGRectMake(margin,
                                         CGRectGetMaxY(self.passphraseField.frame) + 8.0,
                                         usableW, kWarningHeight);
    [self.scrollView addSubview:self.warningLabel];

    // Countdown label (brute-force delay)
    self.countdownLabel = [[UILabel alloc] init];
    self.countdownLabel.textColor = [INKTheme subtitleColor];
    self.countdownLabel.font = [UIFont systemFontOfSize:14.0];
    self.countdownLabel.textAlignment = NSTextAlignmentCenter;
    self.countdownLabel.hidden = YES;
    self.countdownLabel.frame = CGRectMake(margin,
                                            CGRectGetMaxY(self.warningLabel.frame) + kCountdownGap,
                                            usableW, kCountdownHeight);
    [self.scrollView addSubview:self.countdownLabel];

    // Unlock button
    self.unlockButton = [INKTheme primaryButtonWithTitle:@"Unlock"];
    self.unlockButton.frame = CGRectMake(margin,
                                          CGRectGetMaxY(self.countdownLabel.frame) + 16.0,
                                          usableW, 50.0);
    [self.unlockButton addTarget:self
                          action:@selector(unlockTapped)
                forControlEvents:UIControlEventTouchUpInside];
    [self.scrollView addSubview:self.unlockButton];

    self.scrollView.contentSize = CGSizeMake(width, CGRectGetMaxY(self.unlockButton.frame) + 20.0);

    // Keyboard notifications
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillShow:) name:UIKeyboardWillShowNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillHide:) name:UIKeyboardWillHideNotification object:nil];

    // Dismiss keyboard on background tap
    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)];
    tap.cancelsTouchesInView = NO;
    [self.scrollView addGestureRecognizer:tap];

    [self refreshGuardState];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // While the user types. Opening the wallet would have to do it otherwise.
    [INKWallet loadWordListsInBackground];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [INKScreenAwake stopFor:self];
    [self stopCountdown];
    self.passphraseField.text = @"";
}

#pragma mark - Guard state

- (void)refreshGuardState {
    [self setWarningHeight:kWarningHeight];

    // Check wipe threshold first
    if ([self.guard shouldWipe]) {
        [self performWipe];
        return;
    }

    // Show remaining-attempts warning, or why there is a delay without any
    NSString *warning = [self.guard wipeWarning] ?: [self.guard lostCountWarning];
    self.warningLabel.text = warning;
    self.warningLabel.hidden = (warning == nil);

    // If delay is active, disable input and start countdown
    if (![self.guard isDelayElapsed]) {
        [self startCountdown];
    } else {
        [self stopCountdown];
        self.passphraseField.enabled  = YES;
        self.unlockButton.enabled     = YES;
        self.countdownLabel.hidden    = YES;
        if (!warning && [self.guard cannotKeepCount]) {
            [self setWarningHeight:kWarningHeight + kCountdownGap + kCountdownHeight];
            self.warningLabel.text = kCannotKeepCountWarning;
            self.warningLabel.hidden = NO;
        }
    }
}

- (void)setWarningHeight:(CGFloat)height {
    CGRect frame = self.warningLabel.frame;
    frame.size.height = height;
    self.warningLabel.frame = frame;
}

/// Brings the form back with a warning that is not about a wrong passphrase.
/// There is then no delay to count down, so the warning may use that space.
- (void)showProblem:(NSString *)warning {
    [self hideLoadingSpinner];
    self.scrollView.hidden = NO;
    self.passphraseField.enabled = YES;
    self.unlockButton.enabled = YES;
    [self setWarningHeight:kWarningHeight + kCountdownGap + kCountdownHeight];
    self.warningLabel.text = warning;
    self.warningLabel.hidden = NO;
}

#pragma mark - Countdown timer

- (void)startCountdown {
    self.passphraseField.enabled  = NO;
    self.unlockButton.enabled     = NO;
    self.countdownLabel.hidden    = NO;
    [self updateCountdownLabel];

    [self stopCountdown]; // cancel any existing timer
    self.countdownTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                           target:self
                                                         selector:@selector(countdownTick)
                                                         userInfo:nil
                                                          repeats:YES];
}

- (void)stopCountdown {
    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
}

- (void)countdownTick {
    if ([self.guard isDelayElapsed]) {
        [self stopCountdown];
        self.passphraseField.enabled = YES;
        self.unlockButton.enabled    = YES;
        self.countdownLabel.hidden   = YES;
        // The warning was then about the delay itself: see lostCountWarning.
        if ([self.guard failedAttemptCount] == 0) self.warningLabel.hidden = YES;
    } else {
        [self updateCountdownLabel];
        [self lookForAChangedCounter];
    }
}

/// If this screen replaced another one while that was still checking a
/// passphrase, it found that attempt counted, and shows a delay for it. Should
/// the passphrase turn out to have been right, there is no delay any more.
/// Entering a passphrase looks at the counter again in any case (see
/// beginAttempt), so this decides only what is shown.
- (void)lookForAChangedCounter {
    if (self.lookingAtCounter) return;
    self.lookingAtCounter = YES;
    INKBruteForceGuard *guard = self.guard;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        INKBruteForceGuard *changed = [guard guardFromChangedFile];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            strongSelf.lookingAtCounter = NO;
            // Only while the delay is still shown: once it is over, a check may
            // be using the present guard. And only if no attempt has been
            // counted since, whose delay this would not know of.
            if (!changed || !strongSelf.countdownTimer || ![changed isUpToDate]) return;
            strongSelf.guard = changed;
            [strongSelf refreshGuardState];
        });
    });
}

- (void)updateCountdownLabel {
    NSTimeInterval remaining = [self.guard remainingDelaySeconds];
    NSInteger secs = (NSInteger)ceil(remaining);
    if (secs >= 60) {
        NSInteger mins = secs / 60;
        NSInteger secsLeft = secs % 60;
        self.countdownLabel.text = [NSString stringWithFormat:@"Try again in %ldm %02lds", (long)mins, (long)secsLeft];
    } else {
        self.countdownLabel.text = [NSString stringWithFormat:@"Try again in %lds", (long)secs];
    }
}

#pragma mark - Unlock action

- (void)unlockTapped {
    NSString *passphrase = self.passphraseField.text ?: @"";

    // Disable UI immediately and show spinner while PBKDF2 runs on background thread.
    // PBKDF2-SHA256 with 600K iterations takes 3-10s on the iPhone 4's A4 chip;
    // running it on the main thread would freeze the UI (issue 505).
    self.unlockButton.enabled = NO;
    self.passphraseField.enabled = NO;
    [self.passphraseField resignFirstResponder];
    [INKScreenAwake startFor:self]; // until hideLoadingSpinner
    // If iOS suspended the app during the unlock, the seed, and soon the wallet with
    // its secret keys, would stay in memory until somebody comes back to it.
    self.giveTimeBack = [INKBackgroundTime beginIn:[UIApplication sharedApplication]];

    self.scrollView.hidden = YES;
    CGFloat midX = self.view.bounds.size.width / 2.0;
    CGFloat midY = self.view.bounds.size.height / 2.0;
    self.loadingSpinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    self.loadingSpinner.center = CGPointMake(midX, midY - 15);
    [self.view addSubview:self.loadingSpinner];
    [self.loadingSpinner startAnimating];

    self.loadingLabel = [[UILabel alloc] init];
    self.loadingLabel.text = @"Decrypting...";
    self.loadingLabel.font = [INKTheme bodyFont];
    self.loadingLabel.textColor = [INKTheme subtitleColor];
    self.loadingLabel.textAlignment = NSTextAlignmentCenter;
    self.loadingLabel.frame = CGRectMake(0, midY + 15, self.view.bounds.size.width, 24);
    [self.view addSubview:self.loadingLabel];

    // Dispatch PBKDF2 decryption to a background thread with 4MB stack.
    // Uses initWithTarget:selector:object: (not initWithBlock:, which is iOS 10+).
    NSThread *t = [[NSThread alloc] initWithTarget:self
                                          selector:@selector(performUnlockWithPassphrase:)
                                            object:passphrase];
    t.stackSize = 4 * 1024 * 1024;
    [t start];
}

/// Runs on a background NSThread with 4MB stack. Checks and counts the attempt
/// there (see checkPassphrase:countedBy:...), then dispatches UI updates and
/// wallet creation back to the main thread.
- (void)performUnlockWithPassphrase:(NSString *)passphrase {
    @autoreleasepool {
        // The mnemonic is needed for the full wallet. Only the restore height
        // is needed from the cached keys, and the address to check whose it is.
        NSString *mnemonic = nil;
        NSDictionary *keys = nil;
        BOOL keysUnreadable = NO;
        NSData *walletFile = nil;
        INKPassphraseVerdict verdict = [self.walletStore checkPassphrase:passphrase
                                                               countedBy:self.guard
                                                                mnemonic:&mnemonic
                                                                    keys:&keys
                                                          keysUnreadable:&keysUnreadable
                                                              walletFile:&walletFile];
        NSNumber *restoreHeight = keys[INKRestoreHeightKey];
        BOOL keysComplete = keys[@"address"] && keys[@"viewKey"] && keys[@"spendKey"];
        NSString *cachedAddress = keys[@"address"];
        keys = nil;
        void (^giveTimeBack)(void) = self.giveTimeBack ?: ^{};

        dispatch_async(dispatch_get_main_queue(), ^{
            // Keeps self on purpose: too many wrong ones erase the wallet even
            // if another unlock screen has replaced this one meanwhile.
            if (verdict == INKPassphraseCorrect) {
                self.warningLabel.hidden = YES;
                // Without cached keys this is a legacy wallet: they are derived now.
                self.loadingLabel.text = (restoreHeight || keysUnreadable)
                    ? @"Opening wallet..." : @"Deriving keys (first unlock)...";

                NSMutableDictionary *threadParams = [NSMutableDictionary dictionary];
                threadParams[@"mnemonic"] = mnemonic;
                threadParams[@"passphrase"] = passphrase;
                if (restoreHeight) threadParams[INKRestoreHeightKey] = restoreHeight;
                threadParams[kKeysUnreadable] = @(keysUnreadable);
                threadParams[kKeysComplete] = @(keysComplete);
                if (cachedAddress) threadParams[kCachedAddress] = cachedAddress;
                if (walletFile) threadParams[kWalletFile] = walletFile;
                NSThread *walletThread = [[NSThread alloc] initWithTarget:self
                                                                selector:@selector(createWalletOnThread:)
                                                                  object:threadParams];
                walletThread.stackSize = 4 * 1024 * 1024;
                [walletThread start]; // ends the unlock
                return;
            }
            [self refuse:verdict];
            giveTimeBack();
        });
    }
}

/// Shows why the passphrase has not opened the wallet, or wipes it.
- (void)refuse:(INKPassphraseVerdict)verdict {
    if (verdict == INKPassphraseTooSoon) {
        [self showForm]; // with the countdown
        return;
    }

    // Not a wrong guess, so it has not been counted as one.
    if (verdict != INKPassphraseWrong) {
        [self showProblem:[INKWalletStore warningForVerdict:verdict]];
        return;
    }

    // Failed attempt — wrong passphrase, already counted
    if ([self.guard shouldWipe]) {
        [self performWipe];
        return;
    }

    [self showForm]; // stays disabled during a delay

    [self setWarningHeight:kWarningHeight];
    self.warningLabel.text = [NSString stringWithFormat:
        @"Incorrect passphrase (%ld/%ld attempts)",
        (long)[self.guard failedAttemptCount], (long)INKWipeThreshold];
    self.warningLabel.hidden = NO;

    [self shakeView:self.passphraseField];
    self.passphraseField.text = @"";
}

/// Brings the form back as the attempt counter has it.
- (void)showForm {
    [self hideLoadingSpinner];
    self.scrollView.hidden = NO;
    [self refreshGuardState];
}

- (void)createWalletOnThread:(NSDictionary *)params {
    @autoreleasepool {
        // mutableCopy ensures INKZeroString can overwrite the backing buffer.
        // loadMnemonicWithPassphrase: and passphraseField.text both return
        // immutable NSString; NSDictionary retains values as-is. Without
        // mutableCopy here, INKZeroString would be a no-op on those immutable
        // strings (issue 477).
        NSMutableString *mnemonic = [params[@"mnemonic"] mutableCopy];
        NSMutableString *passphrase = [params[@"passphrase"] mutableCopy];
        // Absent when there was no key record to load; the height is then 0.
        uint64_t restoreHeight = [params[INKRestoreHeightKey] unsignedLongLongValue];
        BOOL keysUnreadable = [params[kKeysUnreadable] boolValue];
        BOOL keysComplete = [params[kKeysComplete] boolValue];
        NSString *cachedAddress = params[kCachedAddress];
        NSData *walletFile = params[kWalletFile];

        __weak typeof(self) weakSelf = self;
        void (^giveTimeBack)(void) = self.giveTimeBack ?: ^{};

        INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:mnemonic password:@""];

        if (!wallet) {
            // Zero sensitive strings before returning
            INKZeroString(mnemonic);
            INKZeroString(passphrase);
            mnemonic = nil;
            passphrase = nil;
            params = nil;

            // The seed was decrypted, so the stored wallet is as it was saved,
            // and nothing has been written since. Whatever kept monero_c from
            // opening it, it is not the wallet data.
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf showProblem:kCannotOpenWarning];
                giveTimeBack();
            });
            return;
        }

        NSString *address = wallet.primaryAddress;
        NSString *viewKey = wallet.secretViewKey;

        // A key record of another wallet, which files in the older format do
        // not show. Its height could hide funds. Before the save, which would
        // make the two files look like a pair.
        if (cachedAddress && address && ![cachedAddress isEqual:address]) {
            restoreHeight = 0;
            keysComplete = NO;
        }

        // Give a wallet that has no complete key record one, and one in the
        // older format the present one, which takes one key
        // derivation less at each unlock. The others are not saved again: a key
        // derivation, for nothing. Never over a record that is there but could
        // not be read: it may well be good, and it holds the only copy of the
        // restore height. If the save fails, the next unlock tries again.
        INKWalletStore *store = self.walletStore;
        if (passphrase && address && viewKey && !keysUnreadable && (!keysComplete || [store needsSavingAgain])) {
            // Not under the lock of the store, as it can wait for monero_c.
            NSString *spendKey = wallet.secretSpendKey;
            @synchronized(store) { // the store's own lock
                // Another screen may have saved or erased the wallet meanwhile,
                // and changed the passphrase. What the key record was like at the
                // check says nothing about that, so the wallet file must be the
                // one that was opened then.
                // Without the spend key, the save would drop the key record.
                if (spendKey && [store walletFileIsStill:walletFile] && (!keysComplete || [store needsSavingAgain])) {
                    [store saveMnemonic:mnemonic
                                address:address
                                viewKey:viewKey
                               spendKey:spendKey
                          restoreHeight:restoreHeight
                         withPassphrase:passphrase];
                }
            }
        }

        // Zero sensitive strings — mnemonic and passphrase must not linger in heap
        INKZeroString(mnemonic);
        INKZeroString(passphrase);
        mnemonic = nil;
        passphrase = nil;
        params = nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;

            // Nobody is there to use the wallet: the app is in the background, or was,
            // and coming back to it has replaced this screen. The user has to enter the
            // passphrase again. Main screens opened before the app goes to the
            // background are up to applicationDidEnterBackground:.
            BOOL inBackground = [UIApplication sharedApplication].applicationState == UIApplicationStateBackground;
            if (inBackground || !strongSelf.navigationController) {
                [strongSelf showForm];
                strongSelf.passphraseField.text = @"";
                [wallet requestCloseThen:giveTimeBack];
                return;
            }
            [strongSelf hideLoadingSpinner];

            INKMainViewController *main = [[INKMainViewController alloc] init];
            main.walletAddress = address;
            main.wallet = wallet;
            main.restoreHeight = restoreHeight;
            main.restoreHeightUnknown = keysUnreadable;
            [strongSelf.navigationController pushViewController:main animated:YES];
            [(INKAppDelegate *)[[UIApplication sharedApplication] delegate] askAboutUnconfirmedBackup];
            giveTimeBack();
        });
    }
}

- (void)hideLoadingSpinner {
    [INKScreenAwake stopFor:self];
    [self.loadingSpinner stopAnimating];
    [self.loadingSpinner removeFromSuperview];
    [self.loadingLabel removeFromSuperview];
}

- (void)performWipe {
    [self hideLoadingSpinner];
    self.scrollView.hidden = NO;
    [self.walletStore wipe];
    [self.guard reset];
    [self stopCountdown];
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:INKCakeConnectedKey];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKLastSyncedTimestampKey];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKBackupUnconfirmedKey];
    [[NSUserDefaults standardUserDefaults] synchronize];

    // If another screen has replaced this one, nothing keeps it until the alert
    // is dismissed (iOS 7 does not clear the delegate of an alert).
    BOOL gone = (self.navigationController == nil);
    if (gone) [self showWelcome];
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"Wallet Wiped"
              message:@"Too many failed attempts. The wallet has been erased."
             delegate:gone ? nil : self
    cancelButtonTitle:@"OK"
    otherButtonTitles:nil];
    [alert show];
}

- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)buttonIndex {
    (void)alertView; (void)buttonIndex;
    [self showWelcome];
}

- (void)showWelcome {
    INKAppDelegate *appDelegate = (INKAppDelegate *)[[UIApplication sharedApplication] delegate];
    UINavigationController *nav = self.navigationController ?: appDelegate.navigationController;
    nav.viewControllers = @[[[INKWelcomeViewController alloc] init]];
}

#pragma mark - UITextFieldDelegate

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    if (textField == self.passphraseField) {
        [self unlockTapped];
    }
    return YES;
}

#pragma mark - Helpers

- (void)dismissKeyboard {
    [self.view endEditing:YES];
}

- (UITextField *)buildSecureField:(NSString *)placeholder height:(CGFloat)height {
    UITextField *f = [[UITextField alloc] init];
    f.secureTextEntry = YES;
    f.backgroundColor = [INKTheme inputBackgroundColor];
    f.textColor = [INKTheme textColor];
    f.font = [INKTheme bodyFont];
    f.layer.cornerRadius = 6.0;
    UIView *pad = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 12.0, height)];
    f.leftView = pad;
    f.leftViewMode = UITextFieldViewModeAlways;
    f.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:placeholder
            attributes:@{NSForegroundColorAttributeName: [INKTheme subtitleColor]}];
    f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.autocapitalizationType = UITextAutocapitalizationTypeNone;
    return f;
}

- (void)keyboardWillShow:(NSNotification *)notif {
    CGRect kbFrame = [notif.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    UIEdgeInsets insets = UIEdgeInsetsMake(0, 0, kbFrame.size.height, 0);
    self.scrollView.contentInset = insets;
    self.scrollView.scrollIndicatorInsets = insets;
}

- (void)keyboardWillHide:(NSNotification *)notif {
    self.scrollView.contentInset = UIEdgeInsetsZero;
    self.scrollView.scrollIndicatorInsets = UIEdgeInsetsZero;
}

- (void)dealloc {
    [self.countdownTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)shakeView:(UIView *)view {
    CAKeyframeAnimation *anim = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
    anim.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    anim.duration = 0.4;
    anim.values = @[@(-8), @8, @(-6), @6, @(-3), @3, @0];
    [view.layer addAnimation:anim forKey:@"shake"];
}

@end
