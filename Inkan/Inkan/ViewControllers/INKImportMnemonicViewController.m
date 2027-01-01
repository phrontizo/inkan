// INKImportMnemonicViewController.m
#import "INKImportMnemonicViewController.h"
#import "INKSetPassphraseViewController.h"
#import "../Theme/INKTheme.h"
#import "../Crypto/INKWallet.h"
#import "../Crypto/INKSeedWords.h"
#import "../Utilities/INKRestoreHeight.h"
#import "../Utilities/INKBackgroundTime.h"
#import "../Utilities/INKSecurityUtils.h"
// Written by build-app.sh. An Xcode build defines the same macros itself (project.yml).
#if __has_include("../Crypto/INKBuildConfig.h")
#import "../Crypto/INKBuildConfig.h"
#endif

/// The box for the words of a seed. They can be typed, pasted and selected, but not
/// get from here to the pasteboard, which every program on the phone can read and
/// which iOS keeps when the app has ended.
@interface INKSeedTextView : UITextView
/// Call this when the text has changed: words that have just been pasted are then no
/// longer needed on the pasteboard.
- (void)emptyPasteboardAfterPaste;
@end

@interface INKSeedTextView ()
@property (nonatomic, assign) BOOL pasting;
@end

@implementation INKSeedTextView

/// The menu of iOS has more entries than UIResponderStandardEditActions names, and
/// not the same ones in each version. So only what is known to be harmless is there.
- (BOOL)canPerformAction:(SEL)action withSender:(id)sender {
    if (action != @selector(paste:) && action != @selector(select:) && action != @selector(selectAll:)) return NO;
    return [super canPerformAction:action withSender:sender];
}

// Should anything call these without asking first.
- (void)copy:(id)sender { (void)sender; }
- (void)cut:(id)sender { (void)sender; }

- (void)paste:(id)sender {
    self.pasting = YES;
    [super paste:sender]; // newer versions of iOS read the pasteboard after this
}

- (void)emptyPasteboardAfterPaste {
    if (!self.pasting) return;
    self.pasting = NO;
    [UIPasteboard generalPasteboard].items = @[];
}

@end

@interface INKImportMnemonicViewController () <UITextViewDelegate, UITextFieldDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UILabel *instructionLabel;
@property (nonatomic, strong) UILabel *heightLabel;
@property (nonatomic, strong) INKSeedTextView *mnemonicTextView;
/// A block height or a YYYY-MM-DD date.
@property (nonatomic, strong) UITextField *heightField;
@property (nonatomic, strong) UILabel *errorLabel;
@property (nonatomic, strong) UIButton *importBtn;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *statusLabel;
/// To be called once the wallet the keys are derived with is closed.
@property (atomic, copy) void (^giveTimeBack)(void);
@property (nonatomic, assign) uint64_t validatedHeight;
/// 0 while it is down.
@property (nonatomic, assign) CGFloat keyboardHeight;
@end

@implementation INKImportMnemonicViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Import Wallet";
    self.view.backgroundColor = [INKTheme backgroundColor];

    self.scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    self.scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.scrollView];

    // layOutForm gives everything its place.

    // Instruction label
    UILabel *instruction = [[UILabel alloc] init];
    instruction.text = @"Enter your recovery phrase, separated by spaces";
    instruction.font = [INKTheme bodyFont];
    instruction.textColor = [INKTheme subtitleColor];
    instruction.numberOfLines = 0;
    instruction.textAlignment = NSTextAlignmentCenter;
    [self.scrollView addSubview:instruction];
    self.instructionLabel = instruction;

    // Mnemonic text view
    self.mnemonicTextView = [[INKSeedTextView alloc] init];
    // Dragging the words out, on versions of iOS that have it. iOS 7 does not.
    if ([self.mnemonicTextView respondsToSelector:NSSelectorFromString(@"textDragInteraction")]) {
        [self.mnemonicTextView setValue:@NO forKeyPath:@"textDragInteraction.enabled"];
    }
    self.mnemonicTextView.font = [INKTheme monoFont];
    self.mnemonicTextView.textColor = [INKTheme textColor];
    self.mnemonicTextView.backgroundColor = [INKTheme inputBackgroundColor];
    self.mnemonicTextView.keyboardType = UIKeyboardTypeASCIICapable;
    self.mnemonicTextView.autocorrectionType = UITextAutocorrectionTypeNo;
    self.mnemonicTextView.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.mnemonicTextView.spellCheckingType = UITextSpellCheckingTypeNo;
    self.mnemonicTextView.returnKeyType = UIReturnKeyNext;
    // The same with and without the keyboard. If it changed when the keyboard
    // comes, the first tap on iOS 7 could put the cursor on the line below.
    self.mnemonicTextView.textContainerInset = UIEdgeInsetsMake(6.0, 10.0, 6.0, 10.0);
    self.mnemonicTextView.layer.cornerRadius = 6.0;
    self.mnemonicTextView.delegate = self;
    [self.scrollView addSubview:self.mnemonicTextView];

    // Restore height or creation date
    UILabel *heightLabel = [[UILabel alloc] init];
    heightLabel.text = @"Restore height, or date created (YYYY-MM-DD)";
    heightLabel.font = [UIFont systemFontOfSize:12.0];
    heightLabel.textColor = [INKTheme subtitleColor];
    heightLabel.textAlignment = NSTextAlignmentCenter;
    [self.scrollView addSubview:heightLabel];
    self.heightLabel = heightLabel;

    self.heightField = [[UITextField alloc] init];
    self.heightField.font = [INKTheme bodyFont];
    self.heightField.textColor = [INKTheme textColor];
    self.heightField.backgroundColor = [INKTheme inputBackgroundColor];
    self.heightField.layer.cornerRadius = 6.0;
    self.heightField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 12.0, 40.0)];
    self.heightField.leftViewMode = UITextFieldViewModeAlways;
    self.heightField.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    self.heightField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.heightField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.heightField.returnKeyType = UIReturnKeyGo;
    self.heightField.delegate = self;
    [self.scrollView addSubview:self.heightField];

    // Error label (hidden by default)
    self.errorLabel = [[UILabel alloc] init];
    self.errorLabel.textColor = [INKTheme invalidWordColor]; // dangerColor is too dark for small text
    self.errorLabel.font = [UIFont systemFontOfSize:13.0];
    self.errorLabel.textAlignment = NSTextAlignmentCenter;
    self.errorLabel.numberOfLines = 0;
    self.errorLabel.hidden = YES;
    [self.scrollView addSubview:self.errorLabel];

    // Import button
    self.importBtn = [INKTheme primaryButtonWithTitle:@"Import"];
    [self.importBtn addTarget:self
                       action:@selector(importTapped)
             forControlEvents:UIControlEventTouchUpInside];
    [self.scrollView addSubview:self.importBtn];

    [self layOutForm];

    // Keyboard notifications
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillShow:) name:UIKeyboardWillShowNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillHide:) name:UIKeyboardWillHideNotification object:nil];

    // Dismiss keyboard on background tap
    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)];
    tap.cancelsTouchesInView = NO;
    tap.delegate = self;
    [self.scrollView addGestureRecognizer:tap];
}

- (void)dismissKeyboard {
    [self.view endEditing:YES];
}

#pragma mark - The colour of each word

- (void)colourWordsWithCursorAt:(NSUInteger)cursor {
    UITextView *words = self.mnemonicTextView;
    // Changing text that is still being composed would end the composition. This
    // is called again when it is finished.
    if (words.markedTextRange) return;
    INKColourSeedWords(words.textStorage, cursor);
    // Otherwise the next letter takes the look of the one before it. UIKit
    // resets this whenever the cursor moves, and only takes it while editing.
    if (words.isFirstResponder) words.typingAttributes = [self plainAttributes];
}

- (NSDictionary *)plainAttributes {
    return @{NSFontAttributeName: [INKTheme monoFont], NSForegroundColorAttributeName: [INKTheme textColor]};
}

- (void)colourWordsWhileEditing:(BOOL)editing {
    NSRange selected = self.mnemonicTextView.selectedRange;
    [self colourWordsWithCursorAt:editing && selected.length == 0 ? selected.location : NSNotFound];
}

- (void)textViewDidChange:(UITextView *)textView {
    [self.mnemonicTextView emptyPasteboardAfterPaste];
    [self colourWordsWhileEditing:textView.isFirstResponder];
    [self showCursor];
}

- (void)textViewDidChangeSelection:(UITextView *)textView {
    [self colourWordsWhileEditing:textView.isFirstResponder];
}

- (void)textViewDidBeginEditing:(UITextView *)textView {
    (void)textView;
    [self colourWordsWhileEditing:YES];
}

- (void)textViewDidEndEditing:(UITextView *)textView {
    (void)textView;
    [self colourWordsWhileEditing:NO];
}

/// Leaves no word on the screen, in the attributed text or for undo to restore.
- (void)eraseWords {
    INKSeedTextView *words = self.mnemonicTextView;
    [words emptyPasteboardAfterPaste];
    [words.textStorage setAttributes:[self plainAttributes] range:NSMakeRange(0, words.textStorage.length)];
    words.text = @"";
    [words.undoManager removeAllActions];
}

#pragma mark - Keyboard

- (void)keyboardWillShow:(NSNotification *)notif {
    self.keyboardHeight = [notif.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue].size.height;
    [self layOutForm];
}

- (void)keyboardWillHide:(NSNotification *)notif {
    (void)notif;
    self.keyboardHeight = 0.0;
    [self layOutForm];
}

// A touch on the words moves the cursor. If it dismissed the keyboard too,
// everything would move away under the finger.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    (void)gestureRecognizer;
    for (UIView *view in @[self.mnemonicTextView, self.heightField, self.importBtn]) {
        if ([touch.view isDescendantOfView:view]) return NO;
    }
    return YES;
}

- (BOOL)textView:(UITextView *)textView shouldChangeTextInRange:(NSRange)range
 replacementText:(NSString *)text {
    (void)textView;
    (void)range;
    // The Return key. A line break in pasted text separates words as a space does.
    if (![text isEqualToString:@"\n"]) return YES;
    [self.heightField becomeFirstResponder];
    return NO;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    (void)textField;
    [self importTapped];
    return NO;
}

#pragma mark - Layout

/// On an iPhone 4 the navigation bar leaves 416 points, and the keyboard 200 of
/// them. The words, the height, an error and the button all fit in both.
- (void)layOutForm {
    BOOL typing = self.keyboardHeight > 0.0;
    CGFloat width = self.view.bounds.size.width;
    CGFloat margin = 20.0;
    CGFloat usableW = width - margin * 2.0;

    self.instructionLabel.hidden = typing;
    self.heightLabel.hidden = typing;
    self.heightField.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:typing ? @"Restore height, or date (YYYY-MM-DD)" : @"3123456 or 2024-01-15"
            attributes:@{NSForegroundColorAttributeName: [INKTheme subtitleColor]}];

    if (typing) {
        CGFloat gap = 4.0, controlH = 40.0;
        CGFloat errorH = 0.0, belowField = 8.0;
        if (!self.errorLabel.hidden) {
            errorH = ceil([self.errorLabel sizeThatFits:CGSizeMake(usableW, CGFLOAT_MAX)].height);
            belowField = errorH + gap;
        }
        // The words get what is left: 100 points, 57 with an error of three lines.
        CGFloat space = self.view.bounds.size.height - self.keyboardHeight;
        CGFloat wordsH = MIN(120.0, MAX(48.0, space - gap * 3.0 - controlH * 2.0 - belowField));
        self.mnemonicTextView.frame = CGRectMake(margin, gap, usableW, wordsH);
        self.heightField.frame = CGRectMake(margin, CGRectGetMaxY(self.mnemonicTextView.frame) + gap,
                                            usableW, controlH);
        self.errorLabel.frame = CGRectMake(margin, CGRectGetMaxY(self.heightField.frame) + gap / 2.0,
                                           usableW, errorH);
        self.importBtn.frame = CGRectMake(margin, CGRectGetMaxY(self.heightField.frame) + belowField,
                                          usableW, controlH);
        self.scrollView.contentSize = CGSizeMake(width, CGRectGetMaxY(self.importBtn.frame) + gap);
    } else {
        self.instructionLabel.frame = CGRectMake(margin, 10.0, usableW, 36.0);
        self.mnemonicTextView.frame = CGRectMake(margin, 52.0, usableW, 120.0);
        self.heightLabel.frame = CGRectMake(margin, 182.0, usableW, 16.0);
        self.heightField.frame = CGRectMake(margin, 202.0, usableW, 44.0);
        self.errorLabel.frame = CGRectMake(margin, 250.0, usableW, 50.0);
        self.importBtn.frame = CGRectMake(margin, 306.0, usableW, 50.0);
        self.scrollView.contentSize = CGSizeMake(width, 376.0);
    }
    UIEdgeInsets insets = UIEdgeInsetsMake(0.0, 0.0, self.keyboardHeight, 0.0);
    self.scrollView.contentInset = insets;
    self.scrollView.scrollIndicatorInsets = insets;
    self.scrollView.contentOffset = CGPointZero;
    [self showCursor];
}

/// Scrolls the words box to the line the cursor is on. UITextView on iOS 7 lets
/// the last line slip out of sight.
- (void)showCursor {
    UITextView *words = self.mnemonicTextView;
    UITextPosition *position = words.selectedTextRange.end;
    if (!position) return;
    [words.layoutManager ensureLayoutForTextContainer:words.textContainer];
    CGRect cursor = [words caretRectForPosition:position];
    if (!(CGRectGetMaxY(cursor) < 100000.0)) return; // no such place: infinite or not a number
    CGFloat inset = words.textContainerInset.bottom;
    CGFloat top = CGRectGetMinY(cursor) - inset, bottom = CGRectGetMaxY(cursor) + inset;
    CGFloat textBottom = MAX(bottom, CGRectGetMaxY([words.layoutManager
        usedRectForTextContainer:words.textContainer]) + inset * 2.0);
    CGFloat height = words.bounds.size.height;
    CGFloat y = MIN(words.contentOffset.y, textBottom - height); // no empty space below
    y = MAX(y, bottom - height);
    y = MAX(0.0, MIN(y, top));
    if (y != words.contentOffset.y) words.contentOffset = CGPointMake(0.0, y);
}

- (void)showError:(NSString *)message {
    self.errorLabel.text = message;
    self.errorLabel.hidden = NO;
    [self layOutForm];
}

- (void)importTapped {
    // With an error the words box may stay in use, but its last word is no longer
    // being typed until the user types or moves the cursor again.
    [self colourWordsWhileEditing:NO];

    // Read where the text view keeps it: its text property would be one more copy.
    NSUInteger count = 0;
    NSMutableString *typed = INKSeedWithSingleSpaces(self.mnemonicTextView.textStorage.string, &count);

    // A Monero seed is exactly 25 words (24 data words and a checksum word).
    if (count != 25) {
        INKZeroString(typed);
        [self showError:[NSString stringWithFormat:
                         @"Expected 25 words, found %lu.",
                         (unsigned long)count]];
        return;
    }

    // Required: without it a paired wallet would show too low a balance or
    // have to scan the whole chain. The seed stays on screen if it is wrong.
    uint64_t height = 0;
    INKRestoreHeightError heightError = INKParseRestoreHeight(
        self.heightField.text, INK_BUILD_RESTORE_HEIGHT, [NSDate date], &height);
    if (heightError != INKRestoreHeightErrorNone) {
        INKZeroString(typed);
        [self showError:INKRestoreHeightErrorMessage(heightError)];
        return;
    }

    self.errorLabel.hidden = YES;
    self.validatedHeight = height;

    // Show spinner while deriving keys
    [self.view endEditing:YES];
    self.importBtn.enabled = NO;
    self.mnemonicTextView.editable = NO;
    self.heightField.enabled = NO;

    self.spinner = [[UIActivityIndicatorView alloc]
                    initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    self.spinner.center = CGPointMake(self.view.bounds.size.width / 2.0,
                                      self.view.bounds.size.height / 2.0);
    [self.view addSubview:self.spinner];
    [self.spinner startAnimating];

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.text = @"Deriving keys\u2026";
    self.statusLabel.font = [INKTheme bodyFont];
    self.statusLabel.textColor = [INKTheme subtitleColor];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.frame = CGRectMake(0.0,
                                         self.spinner.center.y + 30.0,
                                         self.view.bounds.size.width, 30.0);
    [self.view addSubview:self.statusLabel];

    // Derive keys on a thread with 4MB stack — monero_c's crypto
    // operations overflow the default 512KB stack on iPhone 4.
    // The seed belongs to that thread alone, which may still have to wait for another
    // wallet's call after this screen has been left. UIKit's copies of what was typed are
    // out of reach.
    self.giveTimeBack = [INKBackgroundTime beginIn:[UIApplication sharedApplication]];
    NSThread *deriveThread = [[NSThread alloc] initWithTarget:self
                                                     selector:@selector(deriveKeysOnThread:)
                                                       object:typed];
    deriveThread.stackSize = 4 * 1024 * 1024;  // 4MB
    [deriveThread start];
}

/// Overwrites `typed`.
- (void)deriveKeysOnThread:(NSMutableString *)typed {
    @autoreleasepool {
    BOOL seedRejected = NO;
    INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:typed
                                                   password:@""
                                               seedRejected:&seedRejected];
    INKZeroString(typed);
    // Only a seed that monero_c refused may be called invalid. Otherwise the
    // user would doubt a good backup.
    NSString *problem = seedRejected
        ? @"Invalid mnemonic — could not derive keys."
        : @"Could not open the wallet. The recovery phrase was not found to be wrong. "
          @"Try again, or restart Inkan.";
    NSString *address = wallet.primaryAddress;
    // Not what was typed: monero_c takes a word by its first letters, and these words
    // are copied by hand one day, perhaps for a wallet that wants them in full.
    // The next screen takes the three over and overwrites them.
    NSMutableString *mnemonic = wallet.mnemonic;
    NSMutableString *viewKey = wallet.secretViewKey;
    NSMutableString *spendKey = wallet.secretSpendKey;
    [wallet close];
    self.giveTimeBack();

    dispatch_async(dispatch_get_main_queue(), ^{
        [self.spinner stopAnimating];
        [self.spinner removeFromSuperview];
        [self.statusLabel removeFromSuperview];
        self.importBtn.enabled = YES;
        self.mnemonicTextView.editable = YES;
        self.heightField.enabled = YES;

        if (address.length == 0 || mnemonic.length == 0) {
            [self showError:problem];
            INKZeroString(mnemonic);
            INKZeroString(viewKey);
            INKZeroString(spendKey);
            return;
        }

        INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
        vc.mnemonic = mnemonic;
        vc.cachedAddress = address;
        vc.cachedViewKey = viewKey;
        vc.cachedSpendKey = spendKey;
        vc.restoreHeight = self.validatedHeight;
        vc.isImporting = YES;
        [self.navigationController pushViewController:vc animated:YES];
    });
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self eraseWords];
    // The height belongs to that seed; left behind, it could be wrong for the next.
    self.heightField.text = @"";
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end
