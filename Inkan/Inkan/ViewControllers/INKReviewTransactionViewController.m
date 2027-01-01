// INKReviewTransactionViewController.m
#import "INKReviewTransactionViewController.h"
#import "INKBroadcastViewController.h"
#import "INKMainViewController.h"
#import "../Theme/INKTheme.h"
#import "../Utilities/INKScreenAwake.h"
#import "../Crypto/INKWallet.h"

static const CGFloat kMargin = 10.0;
static const CGFloat kDetailsMargin = 4.0;   // above and below the transaction
static const CGFloat kLineHeight = 15.0;     // of headings and notes
static const CGFloat kAmountRowHeight = 18.0;

// Four digits of a payment ID or five characters of an address to a group, in
// rows that come to the same width, 29 characters with the gaps.
static const NSUInteger kAddressGroup = 5, kAddressGroupsPerRow = 5;
static const NSUInteger kPaymentIdGroup = 4, kPaymentIdGroupsPerRow = 6;

static const NSUInteger kShortPaymentIdLength = 16;
static const NSUInteger kStandardAddressLength = 95;
static NSString *const kStandardAddressPrefix = @"4";  // a subaddress starts with 8

// The first one stays valid, whatever the hot wallet says about sending it. A dishonest
// one can ask again with an amount that differs by next to nothing.
static NSString *const kRepeatNote =
    @"You have already signed this amount to this address. If that one was sent, this pays again.";
static NSString *const kSameAddressNote =
    @"You have already signed a payment of another amount to this address. Both can be sent.";

static NSString *const kOutputsNeeded =
    @"Inkan needs the outputs again after every unlock. In Cake Wallet, open Settings, then Resync device, "
    @"and choose Outputs (all). Go back, scan that code, tap Continue, then scan the transaction again.";

@interface INKReviewTransactionViewController ()
/// Holds everything about the transaction; hidden while there is none to show.
@property (nonatomic, strong) UIView   *detailsView;
@property (nonatomic, strong) UILabel  *addressLabel;
@property (nonatomic, strong) UILabel  *paymentIdHeading;
@property (nonatomic, strong) UILabel  *paymentIdLabel;
@property (nonatomic, strong) UILabel  *paymentIdNote;
@property (nonatomic, strong) UILabel  *repeatNote;
@property (nonatomic, strong) UILabel  *amountValueLabel;
@property (nonatomic, strong) UILabel  *feeValueLabel;
@property (nonatomic, strong) UILabel  *totalValueLabel;
/// Takes the place of detailsView to say why there is nothing to sign.
@property (nonatomic, strong) UILabel  *messageLabel;
/// Above messageLabel's text while the transaction is read.
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UIButton *signBtn;
/// What the wallet returned for the transaction it has loaded for this screen,
/// and what the user was shown.
@property (nonatomic, strong) NSDictionary *loadedTransaction;
@property (nonatomic, assign) BOOL removed;
/// Whether a payment like this one has been signed since the unlock.
@property (nonatomic, assign) INKEarlierPayment earlierPayment;
@end

@implementation INKReviewTransactionViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Review Transaction";
    self.view.backgroundColor = [INKTheme backgroundColor];

    CGFloat width = self.view.bounds.size.width;
    CGFloat navAndStatus = 64.0;
    CGFloat usableH = self.view.bounds.size.height - navAndStatus;

    // Buttons anchored at bottom
    CGFloat buttonW = width - 40.0;
    CGFloat buttonH = 44.0;
    CGFloat rejectY = usableH - 10.0 - buttonH;
    CGFloat signY = rejectY - 12.0 - buttonH;

    UIButton *rejectBtn = [INKTheme dangerButtonWithTitle:@"Reject"];
    rejectBtn.frame = CGRectMake(20.0, rejectY, buttonW, buttonH);
    [rejectBtn addTarget:self action:@selector(rejectTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:rejectBtn];

    self.signBtn = [INKTheme primaryButtonWithTitle:@"Sign & Seal"];
    self.signBtn.frame = CGRectMake(20.0, signY, buttonW, buttonH);
    [self.signBtn addTarget:self action:@selector(signAndSealTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.signBtn];

    CGRect content = CGRectMake(kMargin, kMargin, width - kMargin * 2.0, signY - kMargin * 2.0);
    self.messageLabel = [self labelWithFont:[UIFont systemFontOfSize:15.0] in:self.view];
    self.messageLabel.frame = content;
    self.messageLabel.numberOfLines = 0;
    self.messageLabel.textAlignment = NSTextAlignmentCenter;

    self.detailsView = [[UIView alloc] initWithFrame:
        CGRectMake(kMargin, kDetailsMargin, content.size.width, signY - kDetailsMargin * 2.0)];
    [self.view addSubview:self.detailsView];
    [self addDetailLabels];

    [self showMessage:@"Reading the transaction…"];
    // Soon after an unlock this takes seconds: the wallet's table comes first.
    self.spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    self.spinner.center = CGPointMake(self.messageLabel.center.x, self.messageLabel.center.y - 40.0);
    [self.view addSubview:self.spinner];
    [self.spinner startAnimating];

    // Parse transaction on a 4MB-stack thread (monero_c overflows the 512KB default)
    NSThread *t = [[NSThread alloc] initWithTarget:self
                                          selector:@selector(parseTransactionWork)
                                            object:nil];
    t.stackSize = 4 * 1024 * 1024;
    [t start];
}

- (UILabel *)labelWithFont:(UIFont *)font in:(UIView *)view {
    UILabel *label = [[UILabel alloc] init];
    label.font = font;
    label.textColor = [INKTheme textColor];
    [view addSubview:label];
    return label;
}

- (UILabel *)headingWithText:(NSString *)text {
    UILabel *label = [self labelWithFont:[UIFont boldSystemFontOfSize:12.0] in:self.detailsView];
    label.textColor = [INKTheme subtitleColor];
    label.text = text;
    return label;
}

/// The address and payment ID run down from the top; the amounts stay just
/// above the buttons.
- (void)addDetailLabels {
    CGSize size = self.detailsView.bounds.size;
    UIFont *comparable = [UIFont fontWithName:@"Courier" size:17.0];

    [self headingWithText:@"To:"].frame = CGRectMake(0, 0, size.width, kLineHeight);
    self.addressLabel = [self labelWithFont:comparable in:self.detailsView];
    self.addressLabel.numberOfLines = 0;

    self.paymentIdHeading = [self headingWithText:@"Payment ID:"];
    self.paymentIdLabel = [self labelWithFont:comparable in:self.detailsView];
    self.paymentIdLabel.numberOfLines = 0;
    self.paymentIdNote = [self labelWithFont:[UIFont systemFontOfSize:12.0] in:self.detailsView];
    self.paymentIdNote.numberOfLines = 0;

    self.repeatNote = [self labelWithFont:[UIFont systemFontOfSize:12.0] in:self.detailsView];
    self.repeatNote.numberOfLines = 0;

    NSArray *titles = @[@"Amount:", @"Fee:", @"Total:"];
    NSMutableArray *values = [NSMutableArray array];
    CGFloat y = size.height - kAmountRowHeight * titles.count;
    for (NSString *title in titles) {
        [self headingWithText:title].frame = CGRectMake(0, y, 56.0, kAmountRowHeight);
        UILabel *value = [self labelWithFont:[UIFont fontWithName:@"Courier" size:15.0] in:self.detailsView];
        value.frame = CGRectMake(60.0, y, size.width - 60.0, kAmountRowHeight);
        [values addObject:value];
        y += kAmountRowHeight;
    }
    self.amountValueLabel = values[0];
    self.feeValueLabel    = values[1];
    self.totalValueLabel  = values[2];
}

- (void)setSigningAllowed:(BOOL)allowed {
    self.signBtn.enabled = allowed;
    self.signBtn.alpha = allowed ? 1.0 : 0.4;
}

/// Shows `message` instead of a transaction. Nothing can be signed.
- (void)showMessage:(NSString *)message {
    [INKScreenAwake stopReadingFor:self];
    [self setSigningAllowed:NO];
    self.detailsView.hidden = YES;
    self.messageLabel.hidden = NO;
    self.messageLabel.text = message;
}

- (void)parseTransactionWork {
    @autoreleasepool {
        NSDictionary *info = [self.wallet parseUnsignedTransactionUR:self.urPayload];
        NSString *reason = info ? nil : self.wallet.lastSignError;
        INKEarlierPayment earlier = [self.wallet earlierPaymentLike:info];

        dispatch_async(dispatch_get_main_queue(), ^{
            [self.spinner stopAnimating];
            if (self.removed) {
                self.loadedTransaction = info;
                [self discardTransaction];
            } else if (info) {
                self.earlierPayment = earlier;
                [self displayTransactionInfo:info];
            } else {
                [self displayRefusal:reason];
            }
        });
    }
}

/// Has the wallet drop the transaction, unless it has signed or replaced it
/// already. Does not wait for a call under way, such as signing.
- (void)discardTransaction {
    [self.wallet discardUnsignedTransaction:self.loadedTransaction];
    self.loadedTransaction = nil;
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [INKScreenAwake stopReadingFor:self];
}

/// Called with nil once this screen has left the navigation stack in whatever
/// way: Back, Reject, or another screen taking over. Not called when a swipe
/// back is abandoned, nor when the next screen is pushed on top.
- (void)didMoveToParentViewController:(UIViewController *)parent {
    [super didMoveToParentViewController:parent];
    if (parent) return;
    self.removed = YES;
    [INKScreenAwake stopReadingFor:self];
    [self discardTransaction];
}

/// `reason` is the wallet's.
- (void)displayRefusal:(NSString *)reason {
    if ([self.urPayload rangeOfString:@"xmr-output" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        [self showMessage:@"This is output data, not a transaction.\n\nUse Sync → Import Outputs instead."];
        return;
    }
    [self showMessage:[NSString stringWithFormat:@"This transaction cannot be signed.\n\n%@",
        reason ?: @"The wallet gave no reason."]];
}

/// `text` in groups of `size` characters, `perRow` of them to a line.
+ (NSString *)group:(NSString *)text by:(NSUInteger)size perRow:(NSUInteger)perRow {
    NSMutableString *grouped = [NSMutableString string];
    for (NSUInteger i = 0; i < text.length; i += size) {
        if (i > 0) [grouped appendString:(i % (size * perRow) == 0) ? @"\n" : @" "];
        [grouped appendString:[text substringWithRange:NSMakeRange(i, MIN(size, text.length - i))]];
    }
    return grouped;
}

/// Fits the label's height to its text at `y`. Returns where the label ends.
- (CGFloat)place:(UILabel *)label at:(CGFloat)y {
    CGFloat width = self.detailsView.bounds.size.width;
    CGFloat height = ceil([label sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height);
    label.frame = CGRectMake(0, y, width, height);
    return y + height;
}

- (void)displayTransactionInfo:(NSDictionary *)info {
    self.loadedTransaction = info;

    NSString *address = info[@"recipientAddress"];
    self.addressLabel.text = [[self class] group:address by:kAddressGroup perRow:kAddressGroupsPerRow];
    self.addressLabel.accessibilityLabel = address;
    CGFloat y = [self place:self.addressLabel at:kLineHeight] + 5.0;

    NSString *paymentId = info[@"paymentId"];
    self.paymentIdHeading.hidden = self.paymentIdLabel.hidden = self.paymentIdNote.hidden = !paymentId;
    if (paymentId) {
        self.paymentIdHeading.frame = CGRectMake(0, y, self.detailsView.bounds.size.width, kLineHeight);
        self.paymentIdLabel.text = [[self class] group:paymentId by:kPaymentIdGroup perRow:kPaymentIdGroupsPerRow];
        self.paymentIdLabel.accessibilityLabel = paymentId;
        y = [self place:self.paymentIdLabel at:y + kLineHeight];

        // monero_c gives the standard address even when the sender was given an
        // integrated one, which encodes the same keys and a short payment ID.
        // Part of the two is the same, but comparing only that part would let a
        // changed key through, so the user needs the standard address.
        NSString *note = @"Compare this ID with the one you were given.";
        if (paymentId.length != kShortPaymentIdLength) {
            // On receipt, wallet2 ignores them from block version 12 on.
            note = [note stringByAppendingString:@" Current wallets ignore IDs this long. "
                @"An integrated address never has an ID this long."];
        } else if (address.length == kStandardAddressLength && [address hasPrefix:kStandardAddressPrefix]) {
            note = [note stringByAppendingString:@" An integrated address looks different. If you were given one, "
                @"ask the payee for the standard address and compare all of it."];
        }
        self.paymentIdNote.text = note;
        [self place:self.paymentIdNote at:y];
    }

    // Just above the amount.
    BOOL sameAmount = self.earlierPayment == INKEarlierPaymentOfSameAmount;
    self.repeatNote.hidden = self.earlierPayment == INKEarlierPaymentNone;
    self.repeatNote.text = sameAmount ? kRepeatNote : kSameAddressNote;
    // dangerColor is too dark for small text
    self.repeatNote.textColor = sameAmount ? [INKTheme invalidWordColor] : [INKTheme textColor];
    [self place:self.repeatNote at:0];
    CGRect note = self.repeatNote.frame;
    note.origin.y = CGRectGetMinY(self.amountValueLabel.frame) - note.size.height;
    self.repeatNote.frame = note;

    // Amount and fee come as piconero strings; use string-based decimal shifting
    // to avoid IEEE 754 rounding artifacts (Issue 398).
    NSString *amountPico = info[@"amount"] ?: @"0";
    NSString *feePico    = info[@"fee"]    ?: @"0";
    NSString *totalPico  = [[self class] addPiconeroString:amountPico toString:feePico];

    self.amountValueLabel.text = [NSString stringWithFormat:@"%@ XMR",
        [[self class] xmrStringFromPiconeroString:amountPico]];
    self.feeValueLabel.text    = [NSString stringWithFormat:@"%@ XMR",
        [[self class] xmrStringFromPiconeroString:feePico]];
    self.totalValueLabel.text  = [NSString stringWithFormat:@"%@ XMR",
        [[self class] xmrStringFromPiconeroString:totalPico]];

    self.messageLabel.hidden = YES;
    self.detailsView.hidden = NO;
    [self setSigningAllowed:YES];
    // If the phone locked while the user compares the address, the transaction and the
    // outputs would have to be scanned again.
    [INKScreenAwake startReadingFor:self];
}

#pragma mark - Actions

- (void)signAndSealTapped {
    [self setSigningAllowed:NO];
    [self setTitle:@"Signing…"];
    [INKScreenAwake startFor:self]; // until the work ends

    NSThread *t = [[NSThread alloc] initWithTarget:self
                                          selector:@selector(signTransactionWork:)
                                            object:self.loadedTransaction];
    t.stackSize = 4 * 1024 * 1024;
    [t start];
}

- (void)signTransactionWork:(NSDictionary *)shown {
    @autoreleasepool {
    NSString *signedUR = [self.wallet signLoadedUnsignedTransactionShownAs:shown];
    NSString *reason = signedUR ? nil : self.wallet.lastSignError;

    dispatch_async(dispatch_get_main_queue(), ^{
        [INKScreenAwake stopFor:self];
        [self setTitle:@"Review Transaction"];
        if (!signedUR) {
            if ([[self class] isOutputsNeededError:reason]) {
                [self showMessage:kOutputsNeeded];
                return;
            }
            // The wallet has dropped the transaction, so it cannot be tried again here.
            NSString *message = [NSString stringWithFormat:@"The transaction was not signed.\n\n%@",
                reason ?: @"The wallet gave no reason."];
            if ([INKWallet scanningAgainMayHelpAfter:reason]) {
                message = [message stringByAppendingString:@"\n\nTo try again, scan it again."];
            }
            [self showMessage:message];
            return;
        }
        INKBroadcastViewController *vc = [[INKBroadcastViewController alloc] init];
        vc.signedPayload = signedUR;
        [self.navigationController pushViewController:vc animated:YES];
    });
    }
}

/// Whether wallet2 refused to sign because this wallet, made anew at the last
/// unlock, does not know the outputs the transaction spends.
+ (BOOL)isOutputsNeededError:(NSString *)reason {
    return [reason rangeOfString:@"No record of output"].length > 0
        || [reason rangeOfString:@"export_outputs all"].length > 0;
}

- (void)rejectTapped {
    // Pop back to main screen (2 levels: scan → review)
    NSArray *vcs = self.navigationController.viewControllers;
    for (NSInteger i = vcs.count - 1; i >= 0; i--) {
        if ([vcs[i] isKindOfClass:[INKMainViewController class]]) {
            [self.navigationController popToViewController:vcs[i] animated:YES];
            return;
        }
    }
    // Fallback: just pop
    [self.navigationController popViewControllerAnimated:YES];
}

#pragma mark - String-based piconero conversion (Issue 398)

+ (NSString *)xmrStringFromPiconeroString:(NSString *)piconero {
    // Convert piconero string to XMR by inserting a decimal point 12 places
    // from the right.  Pure string manipulation — no floating-point involved.
    static const NSUInteger kDecimals = 12;

    if (!piconero || piconero.length == 0) {
        piconero = @"0";
    }

    // Strip leading zeros (but keep at least one digit)
    NSUInteger firstNonZero = 0;
    for (NSUInteger i = 0; i < piconero.length - 1; i++) {
        if ([piconero characterAtIndex:i] != '0') break;
        firstNonZero = i + 1;
    }
    if (firstNonZero > 0) {
        piconero = [piconero substringFromIndex:firstNonZero];
    }

    // Pad with leading zeros so the string has at least kDecimals + 1 characters
    while (piconero.length <= kDecimals) {
        piconero = [@"0" stringByAppendingString:piconero];
    }

    NSUInteger insertPos = piconero.length - kDecimals;
    NSString *wholePart    = [piconero substringToIndex:insertPos];
    NSString *decimalPart  = [piconero substringFromIndex:insertPos];

    return [NSString stringWithFormat:@"%@.%@", wholePart, decimalPart];
}

+ (NSString *)addPiconeroString:(NSString *)a toString:(NSString *)b {
    // Digit-by-digit addition of two non-negative integer strings.
    // No floating-point, no overflow for arbitrary-length values.
    if (!a || a.length == 0) a = @"0";
    if (!b || b.length == 0) b = @"0";

    NSUInteger lenA = a.length;
    NSUInteger lenB = b.length;
    NSUInteger maxLen = (lenA > lenB) ? lenA : lenB;

    // Build result right-to-left
    char *result = (char *)calloc(maxLen + 2, sizeof(char));  // +1 carry, +1 null
    int carry = 0;
    for (NSUInteger i = 0; i < maxLen; i++) {
        int digitA = (i < lenA)
            ? ([a characterAtIndex:(lenA - 1 - i)] - '0') : 0;
        int digitB = (i < lenB)
            ? ([b characterAtIndex:(lenB - 1 - i)] - '0') : 0;
        int sum = digitA + digitB + carry;
        carry = sum / 10;
        result[maxLen - i] = (char)('0' + (sum % 10));
    }
    NSUInteger start = 0;
    if (carry) {
        result[0] = (char)('0' + carry);
    } else {
        start = 1;
    }

    NSString *output = [[NSString alloc]
        initWithBytes:result + start
               length:(maxLen + 1 - start)
             encoding:NSASCIIStringEncoding];
    free(result);
    return output;
}

@end
