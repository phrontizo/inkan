// INKSetPassphraseViewController.m
#import "INKSetPassphraseViewController.h"
#import "INKMnemonicBackupViewController.h"
#import "INKUnlockViewController.h"
#import "../Theme/INKTheme.h"
#import "../Storage/INKWalletStore.h"
#import "../Utilities/INKBackgroundTime.h"
#import "../Utilities/INKSecurityUtils.h"
#import "../INKAppDelegate.h"

@interface INKSetPassphraseViewController () <UITextFieldDelegate>
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UITextField *passphraseField;
@property (nonatomic, strong) UITextField *confirmField;
@property (nonatomic, strong) UILabel *errorLabel;
@property (nonatomic, strong) UIButton *setButton;
@property (nonatomic, strong) UIActivityIndicatorView *savingSpinner;
@property (nonatomic, strong) UILabel *savingLabel;
@property (nonatomic, assign) BOOL saving;
@end

// What the saving thread needs. The screen hands its secrets over, and gets them
// back if the save fails.
@interface INKWalletToSave : NSObject
@property (nonatomic, strong) NSMutableString *mnemonic, *viewKey, *spendKey, *passphrase;
@property (nonatomic, copy) NSString *address;
@property (nonatomic, assign) uint64_t restoreHeight;
@property (nonatomic, assign) BOOL imported;
@property (nonatomic, strong) INKWalletStore *store;
/// To be called on the main thread once the secrets are erased or handed on.
@property (nonatomic, copy) void (^giveTimeBack)(void);
@end
@implementation INKWalletToSave
@end

@implementation INKSetPassphraseViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Set Passphrase";
    self.view.backgroundColor = [INKTheme backgroundColor];

    CGRect bounds = self.view.bounds;
    CGFloat width = bounds.size.width;
    CGFloat margin = 20.0;
    CGFloat usableW = width - margin * 2.0;
    CGFloat fieldH = 50.0;
    CGFloat topOffset = 30.0;

    // Scroll view so content isn't hidden behind the keyboard
    self.scrollView = [[UIScrollView alloc] initWithFrame:bounds];
    self.scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.scrollView];

    self.passphraseField = [self buildFieldWithPlaceholder:@"Enter Passphrase" secure:YES height:fieldH];
    self.passphraseField.frame = CGRectMake(margin, topOffset, usableW, fieldH);
    self.passphraseField.returnKeyType = UIReturnKeyNext;
    self.passphraseField.delegate = self;
    [self.scrollView addSubview:self.passphraseField];

    self.confirmField = [self buildFieldWithPlaceholder:@"Confirm Passphrase" secure:YES height:fieldH];
    self.confirmField.frame = CGRectMake(margin,
                                         CGRectGetMaxY(self.passphraseField.frame) + 12.0,
                                         usableW, fieldH);
    self.confirmField.returnKeyType = UIReturnKeyDone;
    self.confirmField.delegate = self;
    [self.scrollView addSubview:self.confirmField];

    self.errorLabel = [[UILabel alloc] init];
    self.errorLabel.textColor = [INKTheme dangerColor];
    self.errorLabel.font = [UIFont systemFontOfSize:13.0];
    self.errorLabel.textAlignment = NSTextAlignmentCenter;
    self.errorLabel.numberOfLines = 0;
    self.errorLabel.hidden = YES;
    self.errorLabel.frame = CGRectMake(margin,
                                       CGRectGetMaxY(self.confirmField.frame) + 4.0,
                                       usableW, 48.0); // three lines
    [self.scrollView addSubview:self.errorLabel];

    UIButton *setBtn = [INKTheme primaryButtonWithTitle:@"Set Passphrase"];
    setBtn.frame = CGRectMake(margin,
                              CGRectGetMaxY(self.errorLabel.frame) + 8.0,
                              usableW, 50.0);
    [setBtn addTarget:self
               action:@selector(confirmTapped)
     forControlEvents:UIControlEventTouchUpInside];
    [self.scrollView addSubview:setBtn];
    self.setButton = setBtn;

    UILabel *advice = [[UILabel alloc] init];
    advice.text = @"Use at least 8 characters. Five or more random words are much harder to guess.";
    advice.font = [UIFont systemFontOfSize:13.0];
    advice.textColor = [INKTheme subtitleColor];
    advice.textAlignment = NSTextAlignmentCenter;
    advice.numberOfLines = 0;
    advice.frame = CGRectMake(margin, CGRectGetMaxY(setBtn.frame) + 12.0, usableW, 40.0);
    [self.scrollView addSubview:advice];

    // Shown over the space of the error while the wallet is being saved
    self.savingSpinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite];
    [self.scrollView addSubview:self.savingSpinner];
    self.savingLabel = [[UILabel alloc] init];
    self.savingLabel.text = @"Saving...";
    self.savingLabel.font = [INKTheme bodyFont];
    self.savingLabel.textColor = [INKTheme subtitleColor];
    CGFloat spinnerW = self.savingSpinner.bounds.size.width, gap = 8.0;
    CGFloat labelW = ceil([self.savingLabel sizeThatFits:CGSizeMake(usableW, 40.0)].width);
    CGFloat left = floor((width - spinnerW - gap - labelW) / 2.0);
    self.savingSpinner.center = CGPointMake(left + spinnerW / 2.0, CGRectGetMidY(self.errorLabel.frame));
    self.savingLabel.frame = CGRectMake(left + spinnerW + gap, CGRectGetMinY(self.errorLabel.frame), labelW, 48.0);
    self.savingLabel.hidden = YES;
    [self.scrollView addSubview:self.savingLabel];

    self.scrollView.contentSize = CGSizeMake(width, CGRectGetMaxY(advice.frame) + 20.0);

    // Keyboard notifications to scroll content up
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillShow:) name:UIKeyboardWillShowNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillHide:) name:UIKeyboardWillHideNotification object:nil];

    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)];
    tap.cancelsTouchesInView = NO;
    [self.scrollView addGestureRecognizer:tap];
}

/// Returns a styled, themed UITextField ready to drop into the layout.
- (UITextField *)buildFieldWithPlaceholder:(NSString *)placeholder
                                    secure:(BOOL)secure
                                    height:(CGFloat)height {
    UITextField *f = [[UITextField alloc] init];
    f.secureTextEntry = secure;
    f.backgroundColor = [INKTheme inputBackgroundColor];
    f.textColor = [INKTheme textColor];
    f.font = [INKTheme bodyFont];
    f.layer.cornerRadius = 6.0;
    // Left-side inset for padding
    UIView *pad = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 12.0, height)];
    f.leftView = pad;
    f.leftViewMode = UITextFieldViewModeAlways;
    // Tinted placeholder text
    f.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:placeholder
            attributes:@{NSForegroundColorAttributeName: [INKTheme subtitleColor]}];
    f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.autocapitalizationType = UITextAutocapitalizationTypeNone;
    return f;
}

- (void)dismissKeyboard {
    [self.view endEditing:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField == self.passphraseField) {
        [self.confirmField becomeFirstResponder];
    } else if (textField == self.confirmField) {
        [self confirmTapped];
    }
    return YES;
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

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self eraseSecrets];
    self.cachedAddress = nil;
    self.passphraseField.text = @"";
    self.confirmField.text = @"";
}

/// Not those that are being saved.
- (void)eraseSecrets {
    INKZeroString(_mnemonic);
    INKZeroString(_cachedViewKey);
    INKZeroString(_cachedSpendKey);
    _mnemonic = nil;
    _cachedViewKey = nil;
    _cachedSpendKey = nil;
}

- (void)dealloc {
    [self eraseSecrets]; // a screen that was never shown
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)showSaving:(BOOL)saving {
    self.saving = saving;
    self.setButton.enabled = !saving;
    self.passphraseField.enabled = !saving;
    self.confirmField.enabled = !saving;
    self.navigationItem.hidesBackButton = saving;
    self.savingLabel.hidden = !saving;
    if (saving) {
        [self.savingSpinner startAnimating];
    } else {
        [self.savingSpinner stopAnimating];
    }
}

- (void)confirmTapped {
    if (self.saving) return;
    NSString *pass    = self.passphraseField.text ?: @"";
    NSString *confirm = self.confirmField.text    ?: @"";

    if (pass.length == 0) {
        [self showError:@"Passphrase cannot be empty."];
        return;
    }
    if (pass.length < 8) {
        [self showError:@"Passphrase must be at least 8 characters."];
        return;
    }
    if (![pass isEqualToString:confirm]) {
        [self showError:@"Passphrases do not match."];
        return;
    }

    self.errorLabel.hidden = YES;

    [self dismissKeyboard];
    [self showSaving:YES];

    INKWalletToSave *wallet = [[INKWalletToSave alloc] init];
    wallet.mnemonic = self.mnemonic;
    wallet.address = self.cachedAddress;
    wallet.viewKey = self.cachedViewKey;
    wallet.spendKey = self.cachedSpendKey;
    wallet.passphrase = [pass mutableCopy]; // UIKit's own are out of reach
    self.mnemonic = self.cachedViewKey = self.cachedSpendKey = nil;
    wallet.restoreHeight = self.restoreHeight;
    wallet.imported = self.isImporting;
    // The app delegate's shared store instance
    wallet.store = ((INKAppDelegate *)[[UIApplication sharedApplication] delegate]).walletStore;

    wallet.giveTimeBack = [INKBackgroundTime beginIn:[UIApplication sharedApplication]];

    // A key derivation with 600,000 iterations: seconds on the iPhone 4.
    NSThread *t = [[NSThread alloc] initWithTarget:self selector:@selector(save:) object:wallet];
    t.stackSize = 4 * 1024 * 1024;
    [t start];
}

/// Runs on a background NSThread with 4MB stack.
- (void)save:(INKWalletToSave *)wallet {
    @autoreleasepool {
        // Until the user confirms the backup of a new wallet, each unlock asks about it.
        BOOL saved = [wallet.store saveNewMnemonic:wallet.mnemonic
                                           address:wallet.address
                                           viewKey:wallet.viewKey
                                          spendKey:wallet.spendKey
                                     restoreHeight:wallet.restoreHeight
                                          backedUp:wallet.imported
                                    withPassphrase:wallet.passphrase];
        NSString *problem = nil;
        if (!saved) {
            problem = [wallet.store walletExists]
                ? @"There is a wallet on this phone already. It has not been changed. Restart Inkan."
                : [wallet.store wipeIsUnfinished] ? INKWipeFailedMessage
                : @"Failed to save wallet. Check available storage.";
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showSaving:NO];
            INKZeroString(wallet.passphrase);
            if (saved) {
                INKZeroString(wallet.viewKey);
                INKZeroString(wallet.spendKey);
                [self showNextScreenFor:wallet];
            } else {
                // For another try, or for the end of this screen.
                self.mnemonic = wallet.mnemonic;
                self.cachedAddress = wallet.address;
                self.cachedViewKey = wallet.viewKey;
                self.cachedSpendKey = wallet.spendKey;
                [self showError:problem];
            }
            wallet.giveTimeBack();
        });
    }
}

- (void)showNextScreenFor:(INKWalletToSave *)wallet {
    // The words of a new wallet are not shown to nobody. They are stored now, and each
    // unlock says where to find them until the user has confirmed the backup.
    BOOL inBackground = [UIApplication sharedApplication].applicationState == UIApplicationStateBackground;
    if (self.isImporting || inBackground) {
        // Go straight to unlock so the user can open the wallet.
        // Replace the entire nav stack so there's no back into setup.
        INKZeroString(wallet.mnemonic);
        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        [self.navigationController setViewControllers:@[unlock] animated:YES];
    } else {
        // New wallet — advance to mnemonic backup.
        // Replace stack so user can't go back into passphrase setup.
        INKMnemonicBackupViewController *vc = [[INKMnemonicBackupViewController alloc] init];
        vc.mnemonic = wallet.mnemonic;
        vc.restoreHeight = wallet.restoreHeight;
        [self.navigationController setViewControllers:@[vc] animated:YES];
    }
}

- (void)showError:(NSString *)message {
    self.errorLabel.text = message;
    self.errorLabel.hidden = NO;
}

@end
