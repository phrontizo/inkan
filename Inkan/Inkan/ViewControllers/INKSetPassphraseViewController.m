// INKSetPassphraseViewController.m
#import "INKSetPassphraseViewController.h"
#import "INKMnemonicBackupViewController.h"
#import "INKUnlockViewController.h"
#import "../Theme/INKTheme.h"
#import "../Storage/INKWalletStore.h"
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

// What the saving thread needs. The screen clears its own copies as soon as it
// is left.
@interface INKWalletToSave : NSObject
@property (nonatomic, strong) NSMutableString *mnemonic, *address, *viewKey, *spendKey, *passphrase;
@property (nonatomic, assign) uint64_t restoreHeight;
@property (nonatomic, assign) BOOL imported;
@property (nonatomic, strong) INKWalletStore *store;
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
                                       CGRectGetMaxY(self.confirmField.frame) + 8.0,
                                       usableW, 40.0);
    [self.scrollView addSubview:self.errorLabel];

    UIButton *setBtn = [INKTheme primaryButtonWithTitle:@"Set Passphrase"];
    setBtn.frame = CGRectMake(margin,
                              CGRectGetMaxY(self.errorLabel.frame) + 12.0,
                              usableW, 50.0);
    [setBtn addTarget:self
               action:@selector(confirmTapped)
     forControlEvents:UIControlEventTouchUpInside];
    [self.scrollView addSubview:setBtn];
    self.setButton = setBtn;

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
    self.savingLabel.frame = CGRectMake(left + spinnerW + gap, CGRectGetMinY(self.errorLabel.frame), labelW, 40.0);
    self.savingLabel.hidden = YES;
    [self.scrollView addSubview:self.savingLabel];

    self.scrollView.contentSize = CGSizeMake(width, CGRectGetMaxY(setBtn.frame) + 20.0);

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
    // Clear sensitive data from memory as soon as the screen is no longer visible
    self.mnemonic = nil;
    self.cachedAddress = nil;
    self.cachedViewKey = nil;
    self.cachedSpendKey = nil;
    self.passphraseField.text = @"";
    self.confirmField.text = @"";
}

- (void)dealloc {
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
    wallet.mnemonic = [self.mnemonic mutableCopy];
    wallet.address = [self.cachedAddress mutableCopy];
    wallet.viewKey = [self.cachedViewKey mutableCopy];
    wallet.spendKey = [self.cachedSpendKey mutableCopy];
    wallet.passphrase = [pass mutableCopy];
    wallet.restoreHeight = self.restoreHeight;
    wallet.imported = self.isImporting;
    // The app delegate's shared store instance
    wallet.store = ((INKAppDelegate *)[[UIApplication sharedApplication] delegate]).walletStore;

    // A key derivation with 600,000 iterations: seconds on the iPhone 4.
    NSThread *t = [[NSThread alloc] initWithTarget:self selector:@selector(save:) object:wallet];
    t.stackSize = 4 * 1024 * 1024;
    [t start];
}

/// Runs on a background NSThread with 4MB stack.
- (void)save:(INKWalletToSave *)wallet {
    @autoreleasepool {
        BOOL saved = [wallet.store saveMnemonic:wallet.mnemonic
                                        address:wallet.address
                                        viewKey:wallet.viewKey
                                       spendKey:wallet.spendKey
                                  restoreHeight:wallet.restoreHeight
                                 withPassphrase:wallet.passphrase];
        if (saved) {
            // Until the user confirms the backup, each unlock asks about it.
            [[NSUserDefaults standardUserDefaults] setBool:!wallet.imported forKey:INKBackupUnconfirmedKey];
            [[NSUserDefaults standardUserDefaults] synchronize];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showSaving:NO];
            if (saved) {
                [self showNextScreenFor:wallet];
            } else {
                [self showError:@"Failed to save wallet. Check available storage."];
            }
            for (NSString *secret in @[wallet.mnemonic ?: @"", wallet.viewKey ?: @"",
                                       wallet.spendKey ?: @"", wallet.passphrase ?: @""]) {
                INKZeroString(secret);
            }
        });
    }
}

- (void)showNextScreenFor:(INKWalletToSave *)wallet {
    if (self.isImporting) {
        // Import complete — go straight to unlock so the user can open the wallet.
        // Replace the entire nav stack so there's no back into setup.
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
