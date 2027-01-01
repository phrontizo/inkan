// INKReviewTransactionTests.m — the review screen shows everything the user
// signs for, in full, and only what it showed can be signed.
#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "INKWallet.h"
#import "INKUnsignedTxFixtures.h"
#import "INKOutputFixtures.h"
#import "INKBroadcastViewController.h"
#import "INKReviewTransactionViewController.h"
#import "INKScreenAwake.h"

@interface INKWallet (ReviewTesting)
+ (NSDictionary *)unsignedTransactionDetailsForTxCount:(uint64_t)txCount
                                             recipient:(NSString *(^)(void))recipient
                                                amount:(NSString *(^)(void))amount
                                                   fee:(NSString *(^)(void))fee
                                             paymentId:(NSString *(^)(void))paymentId
                                          confirmation:(NSString *(^)(void))confirmation
                                                 error:(NSString **)error;
@end

static NSString *const kSubaddress =
    @"888tNkZrPN6JsEgekjMnABU4TBzc2Dt29EPAvkRxbANsAnjyPbb3iQ1YBRk1UXcdRsiKc9dhwMVgN5S9cQUiyoogDavup3H";
static NSString *const kIntegratedAddress =
    @"4LL9oSLmtpccfufTMvppY6JwXNouMBzSkbLYfpAV5Usx3skxNgYeYTRj5UzqtReoS44qo9mtmXCqY45DJ852K5Jv2bYXZKKQePHES9khPK";
// The most Monero can express in either field.
static NSString *const kLargestAmount = @"18446744073709551615";

static NSString *INKWithoutSpaces(NSString *text) {
    return [[text componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsJoinedByString:@""];
}

@interface INKReviewTransactionViewController (RepeatTesting)
@property (nonatomic, assign) INKEarlierPayment earlierPayment;
@end

static NSString *const kRepeatWarning =
    @"You have already signed this amount to this address. If that one was sent, this pays again.";
static NSString *const kSameAddressNote =
    @"You have already signed a payment of another amount to this address. Both can be sent.";

/// Reads a transaction, but fails to sign it.
@interface INKWalletThatDoesNotSign : INKWallet
@property (atomic, copy) NSString *reason;
@end
@implementation INKWalletThatDoesNotSign
- (NSString *)signLoadedUnsignedTransactionShownAs:(NSDictionary *)details {
    [self discardUnsignedTransaction:details];
    return nil;
}
- (NSString *)lastSignError { return self.reason; }
@end

@interface INKReviewTransactionTests : XCTestCase
@end

@implementation INKReviewTransactionTests

- (void)setUp {
    [super setUp];
    // Another test may have left a screen that keeps the phone awake.
    [INKScreenAwake stopAll];
}

#pragma mark - Helpers

/// What the wallet returns for a transaction with these values. A 16-digit
/// payment ID is a genuine short one.
- (NSDictionary *)detailsFor:(NSString *)address paymentId:(NSString *)paymentId amount:(NSString *)amount {
    NSString *error = nil;
    NSDictionary *details = [INKWallet unsignedTransactionDetailsForTxCount:1
        recipient:^NSString *{ return address; }
        amount:^NSString *{ return amount; }
        fee:^NSString *{ return amount; }
        paymentId:^NSString *{
            return paymentId.length == 0 ? @"" :
                [paymentId stringByPaddingToLength:64 withString:@"0" startingAtIndex:0];
        }
        confirmation:^NSString *{
            return [NSString stringWithFormat:@"(%@ with encrypted payment id %@)", address, paymentId];
        }
        error:&error];
    XCTAssertNotNil(details, @"%@", error);
    return details;
}

- (NSDictionary *)detailsFor:(NSString *)address paymentId:(NSString *)paymentId {
    return [self detailsFor:address paymentId:paymentId amount:@"1500000000000"];
}

/// The screen at the iPhone 4's size, showing `details`.
- (INKReviewTransactionViewController *)screenShowing:(NSDictionary *)details {
    return [self screenShowing:details after:INKEarlierPaymentNone];
}

- (INKReviewTransactionViewController *)screenShowing:(NSDictionary *)details after:(INKEarlierPayment)earlier {
    INKReviewTransactionViewController *vc = [[INKReviewTransactionViewController alloc] init];
    vc.urPayload = kINKNoIdTxUR;
    vc.view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];
    [vc viewDidLoad];
    vc.earlierPayment = earlier;
    [vc displayTransactionInfo:details];
    return vc;
}

- (void)addVisibleViewsIn:(UIView *)view to:(NSMutableArray *)views {
    if (view.hidden || view.alpha < 0.01) return;
    if ([view isKindOfClass:[UIButton class]]) {
        [views addObject:view];
        return;
    }
    if ([view isKindOfClass:[UILabel class]] && [(UILabel *)view text].length > 0) [views addObject:view];
    for (UIView *subview in view.subviews) [self addVisibleViewsIn:subview to:views];
}

/// The labels with text and the buttons that can be seen.
- (NSArray *)visibleViewsIn:(UIViewController *)vc {
    NSMutableArray *views = [NSMutableArray array];
    [self addVisibleViewsIn:vc.view to:views];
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

/// The visible label that has exactly these characters, spacing aside.
- (UILabel *)labelIn:(UIViewController *)vc with:(NSString *)characters {
    for (UIView *view in [self visibleViewsIn:vc]) {
        if ([view isKindOfClass:[UILabel class]]
                && [INKWithoutSpaces([(UILabel *)view text]) isEqualToString:characters]) return (UILabel *)view;
    }
    return nil;
}

- (UIButton *)button:(NSString *)title in:(UIViewController *)vc {
    for (UIView *view in [self visibleViewsIn:vc]) {
        if ([view isKindOfClass:[UIButton class]]
                && [[(UIButton *)view titleForState:UIControlStateNormal] isEqualToString:title]) return (UIButton *)view;
    }
    return nil;
}

- (void)tapSignIn:(UIViewController *)vc {
    UIButton *sign = [self button:@"Sign & Seal" in:vc];
    XCTAssertTrue(sign.enabled);
    [sign sendActionsForControlEvents:UIControlEventTouchUpInside];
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

/// The screen on a navigation stack, as the scanner opens it.
- (INKReviewTransactionViewController *)openScreenFor:(NSString *)ur wallet:(INKWallet *)wallet
                                                   in:(UINavigationController **)outNav {
    INKReviewTransactionViewController *review = [[INKReviewTransactionViewController alloc] init];
    review.wallet = wallet;
    review.urPayload = ur;
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:[[UIViewController alloc] init]];
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];
    window.rootViewController = nav;
    [window makeKeyAndVisible];
    [self addTeardownBlock:^{
        window.hidden = YES;
        window.rootViewController = nil;
    }];
    [nav pushViewController:review animated:NO];
    if (outNav) *outNav = nav;
    return review;
}

- (void)assertGroupsOf:(NSUInteger)size in:(NSString *)text {
    NSArray *groups = [text componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    for (NSUInteger i = 0; i + 1 < groups.count; i++) {
        XCTAssertEqual([groups[i] length], size, @"%@", text);
    }
    XCTAssertTrue([[groups lastObject] length] > 0 && [[groups lastObject] length] <= size, @"%@", text);
}

/// Large enough to compare by eye, every character the same width, and never
/// shrunk or cut short.
- (void)assertLabelIsComparable:(UILabel *)label {
    XCTAssertGreaterThanOrEqual(label.font.pointSize, 17.0);
    XCTAssertFalse(label.adjustsFontSizeToFitWidth);
    NSDictionary *font = @{ NSFontAttributeName: label.font };
    XCTAssertEqual([@"i" sizeWithAttributes:font].width, [@"W" sizeWithAttributes:font].width);
}

#pragma mark - The address

- (void)testTheWholeAddressIsShownInGroups {
    for (NSString *address in @[kINKFixtureRecipient, kSubaddress, kIntegratedAddress]) {
        INKReviewTransactionViewController *vc = [self screenShowing:[self detailsFor:address paymentId:nil]];
        UILabel *label = [self labelIn:vc with:address];
        XCTAssertNotNil(label, @"%@", [self visibleTextIn:vc]);
        [self assertGroupsOf:5 in:label.text];
        [self assertLabelIsComparable:label];
        XCTAssertEqualObjects(label.accessibilityLabel, address, @"VoiceOver reads it without the grouping");
        XCTAssertTrue([self button:@"Sign & Seal" in:vc].enabled);
    }
}

#pragma mark - The payment ID

- (void)testNoPaymentIDRowWithoutAPaymentID {
    INKReviewTransactionViewController *vc =
        [self screenShowing:[self detailsFor:kINKFixtureRecipient paymentId:kINKFixtureShortId]];
    [vc displayTransactionInfo:[self detailsFor:kINKFixtureRecipient paymentId:nil]];
    XCTAssertNotNil([self labelIn:vc with:kINKFixtureRecipient]);
    XCTAssertFalse([self screen:vc shows:@"ayment ID"], @"%@", [self visibleTextIn:vc]);
    XCTAssertFalse([self screen:vc shows:@"ntegrated"], @"%@", [self visibleTextIn:vc]);
}

- (void)testAPaymentIDIsShownInFull {
    for (NSString *paymentId in @[kINKFixtureShortId, @"0000000000000001", kINKFixtureLongId]) {
        INKReviewTransactionViewController *vc =
            [self screenShowing:[self detailsFor:kINKFixtureRecipient paymentId:paymentId]];
        XCTAssertTrue([self screen:vc shows:@"Payment ID:"]);
        XCTAssertTrue([self screen:vc shows:@"Compare this ID with the one you were given."]);
        UILabel *label = [self labelIn:vc with:paymentId];
        XCTAssertNotNil(label, @"%@", [self visibleTextIn:vc]);
        [self assertGroupsOf:4 in:label.text];
        [self assertLabelIsComparable:label];
        XCTAssertEqualObjects(label.accessibilityLabel, paymentId);
        XCTAssertNotNil([self labelIn:vc with:kINKFixtureRecipient]);
    }
}

- (void)testAPaymentIDComesWithAWordAboutIntegratedAddresses {
    NSString *askForStandard = @"An integrated address looks different. If you were given one, "
        @"ask the payee for the standard address and compare all of it.";
    NSString *neverThisLong = @"An integrated address never has an ID this long.";
    NSString *ignored = @"Current wallets ignore IDs this long.";
    INKReviewTransactionViewController *vc =
        [self screenShowing:[self detailsFor:kINKFixtureRecipient paymentId:kINKFixtureShortId]];
    XCTAssertTrue([self screen:vc shows:askForStandard], @"%@", [self visibleTextIn:vc]);
    XCTAssertFalse([self screen:vc shows:@"ignore"], @"Wallets do read a short one");
    // Comparing part of an address is no check: a hostile sender can match it.
    XCTAssertFalse([self screen:vc shows:@"characters"], @"%@", [self visibleTextIn:vc]);

    vc = [self screenShowing:[self detailsFor:kINKFixtureRecipient paymentId:kINKFixtureLongId]];
    XCTAssertTrue([self screen:vc shows:neverThisLong], @"%@", [self visibleTextIn:vc]);
    XCTAssertTrue([self screen:vc shows:ignored], @"%@", [self visibleTextIn:vc]);
    XCTAssertFalse([self screen:vc shows:@"looks different"]);

    vc = [self screenShowing:[self detailsFor:kIntegratedAddress paymentId:kINKFixtureShortId]];
    XCTAssertFalse([self screen:vc shows:@"looks different"], @"The integrated address itself is above");

    // The wallet refuses this one. No integrated address stands for a subaddress.
    vc = [self screenShowing:@{
        @"txCount": @1, @"recipientAddress": kSubaddress, @"paymentId": kINKFixtureShortId,
        @"amount": @"1", @"fee": @"1",
    }];
    XCTAssertFalse([self screen:vc shows:@"ntegrated"], @"%@", [self visibleTextIn:vc]);
}

#pragma mark - Layout

/// iOS 7's system font is Helvetica Neue, which is wider than today's.
- (void)useTheFontsOfIOS7 {
    NSDictionary *fonts = @{@"systemFontOfSize:": @"HelveticaNeue", @"boldSystemFontOfSize:": @"HelveticaNeue-Medium"};
    for (NSString *name in fonts) {
        NSString *font = fonts[name];
        Method method = class_getClassMethod([UIFont class], NSSelectorFromString(name));
        IMP original = method_setImplementation(method, imp_implementationWithBlock(^(__unused id me, CGFloat size) {
            return [UIFont fontWithName:font size:size];
        }));
        [self addTeardownBlock:^{ method_setImplementation(method, original); }];
    }
}

- (void)testEverythingFitsAboveTheButtonsOnAnIPhone4 {
    NSArray *all = @[@(INKEarlierPaymentNone), @(INKEarlierPaymentToSameAddress), @(INKEarlierPaymentOfSameAmount)];
    for (NSNumber *earlier in all) [self checkThatEverythingFitsAfter:earlier.integerValue];
    [self useTheFontsOfIOS7];
    for (NSNumber *earlier in all) [self checkThatEverythingFitsAfter:earlier.integerValue];
}

- (void)checkThatEverythingFitsAfter:(INKEarlierPayment)earlier {
    for (NSString *address in @[kINKFixtureRecipient, kSubaddress, kIntegratedAddress]) {
        for (NSString *paymentId in @[@"", kINKFixtureShortId, kINKFixtureLongId]) {
            if (address == kSubaddress && paymentId == kINKFixtureShortId) continue;  // refused
            NSDictionary *details = [self detailsFor:address paymentId:paymentId amount:kLargestAmount];
            INKReviewTransactionViewController *vc = [self screenShowing:details after:earlier];
            NSArray *views = [self visibleViewsIn:vc];
            XCTAssertEqual([self screen:vc shows:kRepeatWarning], earlier == INKEarlierPaymentOfSameAmount);
            XCTAssertEqual([self screen:vc shows:kSameAddressNote], earlier == INKEarlierPaymentToSameAddress);
            XCTAssertTrue([self button:@"Sign & Seal" in:vc].enabled, @"An honest repeat takes no more taps");
            XCTAssertNotNil([self labelIn:vc with:address]);
            XCTAssertTrue(paymentId.length == 0 || [self labelIn:vc with:paymentId]);
            XCTAssertTrue([self screen:vc shows:@"18446744.073709551615 XMR"]);
            XCTAssertTrue([self screen:vc shows:@"36893488.147419103230 XMR"]);

            // The status and navigation bars take 64 of the 480 points.
            CGRect screen = CGRectMake(0, 0, 320, 416);
            for (UIView *view in views) {
                CGRect frame = [view convertRect:view.bounds toView:vc.view];
                XCTAssertTrue(CGRectContainsRect(screen, frame), @"%@ is off the screen", view);
                for (UIView *other in views) {
                    XCTAssertFalse(view != other && CGRectIntersectsRect(frame,
                        [other convertRect:other.bounds toView:vc.view]), @"%@ covers %@", view, other);
                }
                if (![view isKindOfClass:[UILabel class]]) continue;
                UILabel *label = (UILabel *)view;
                CGSize wanted = [label.text boundingRectWithSize:CGSizeMake(
                        label.numberOfLines == 1 ? CGFLOAT_MAX : label.bounds.size.width, CGFLOAT_MAX)
                    options:NSStringDrawingUsesLineFragmentOrigin
                    attributes:@{ NSFontAttributeName: label.font } context:nil].size;
                XCTAssertLessThanOrEqual(ceil(wanted.width), label.bounds.size.width, @"%@ is cut off", label.text);
                XCTAssertLessThanOrEqual(floor(wanted.height), label.bounds.size.height, @"%@ is cut off", label.text);
                // No row of the address or payment ID is wrapped a second time.
                CGFloat rows = [label.text componentsSeparatedByString:@"\n"].count;
                if ([label.accessibilityLabel isEqualToString:address]
                        || [label.accessibilityLabel isEqualToString:paymentId]) {
                    XCTAssertEqual(round(wanted.height / label.font.lineHeight), rows);
                }
            }
        }
    }
}

- (void)testTheButtonsDoNotMove {
    CGRect sign = CGRectZero, reject = CGRectZero;
    for (NSDictionary *details in @[
        [self detailsFor:kINKFixtureRecipient paymentId:nil],
        [self detailsFor:kIntegratedAddress paymentId:kINKFixtureLongId],
    ]) {
        INKReviewTransactionViewController *vc = [self screenShowing:details];
        CGRect signNow = [self button:@"Sign & Seal" in:vc].frame, rejectNow = [self button:@"Reject" in:vc].frame;
        XCTAssertTrue(CGRectIsEmpty(sign) || (CGRectEqualToRect(sign, signNow) && CGRectEqualToRect(reject, rejectNow)));
        XCTAssertGreaterThanOrEqual(CGRectGetMaxY(rejectNow), 400.0);
        sign = signNow;
        reject = rejectNow;
    }
}

#pragma mark - Refusals

- (void)testARefusedTransactionShowsTheWalletsReason {
    INKWallet *wallet = [self wallet];
    NSDictionary *reasons = @{
        kINKNoTxUR: @"Empty transaction QR",
        @"not a UR": @"Not an unsigned transaction QR",
        kINKTwoRecipientsTxUR: @"Transactions with several recipients are not supported",
        kINKTxWithChangeTo0_7UR: @"The change would not go to the main address of one of the wallet's first 50 accounts. "
            @"A wallet restored from the 25 words might not find it.",
        @"ur:xmr-txunsigned/not-valid-data": [NSNull null],  // monero_c's own words
    };
    for (NSString *ur in reasons) {
        INKReviewTransactionViewController *vc = [self openScreenFor:ur wallet:wallet in:NULL];
        XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"This transaction cannot be signed."]; }],
            @"%@: %@", ur, [self visibleTextIn:vc]);
        NSString *reason = reasons[ur] == [NSNull null] ? wallet.lastSignError : reasons[ur];
        XCTAssertTrue(reason.length > 0);
        XCTAssertTrue([self screen:vc shows:reason], @"%@: %@", ur, [self visibleTextIn:vc]);
        UILabel *message = [vc valueForKey:@"messageLabel"];
        XCTAssertLessThanOrEqual([message sizeThatFits:CGSizeMake(300, CGFLOAT_MAX)].height, 416 - 122 - 20.0, @"%@", reason);
        XCTAssertFalse([self button:@"Sign & Seal" in:vc].enabled);
        XCTAssertFalse([self screen:vc shows:@"XMR"]);
        XCTAssertNil([self labelIn:vc with:kINKFixtureRecipient]);
    }
    [wallet close];
}

// Shown as 16 digits, either would match the ID the user was given.
- (void)testAShortPaymentIDThePayeeWouldNotReceiveIsNeverShown {
    INKWallet *wallet = [self wallet];
    for (NSString *ur in @[kINKForgedShortIdTxUR, kINKSubaddressShortIdTxUR]) {
        INKReviewTransactionViewController *vc = [self openScreenFor:ur wallet:wallet in:NULL];
        XCTAssertTrue([self waitUntil:^BOOL{ return ![self screen:vc shows:@"Reading the transaction"]; }]);
        XCTAssertNil([self labelIn:vc with:kINKFixtureShortId]);
        XCTAssertTrue([self screen:vc shows:@"This transaction cannot be signed."], @"%@", [self visibleTextIn:vc]);
        XCTAssertTrue(wallet.lastSignError.length > 0
            && [self screen:vc shows:wallet.lastSignError], @"%@", [self visibleTextIn:vc]);
        XCTAssertFalse([self button:@"Sign & Seal" in:vc].enabled);
    }
    [wallet close];
}

- (void)testOutputDataIsSentToTheSyncScreen {
    INKWallet *wallet = [self wallet];
    INKReviewTransactionViewController *vc = [self openScreenFor:@"UR:XMR-OUTPUT/1-1/aa" wallet:wallet in:NULL];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"This is output data"]; }]);
    XCTAssertTrue([self screen:vc shows:@"Use Sync → Import Outputs instead."], @"%@", [self visibleTextIn:vc]);
    XCTAssertFalse([self button:@"Sign & Seal" in:vc].enabled);
    [wallet close];
}

- (void)testAFailedSigningShowsTheReasonAndCannotBeRepeated {
    INKWallet *wallet = [self wallet];
    UINavigationController *nav = nil;
    INKReviewTransactionViewController *vc = [self openScreenFor:kINKUnsignableTxUR wallet:wallet in:&nav];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self button:@"Sign & Seal" in:vc].enabled; }]);
    [self tapSignIn:vc];
    XCTAssertTrue([UIApplication sharedApplication].idleTimerDisabled, @"The phone must not lock while it signs");
    XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"The transaction was not signed."]; }]);
    XCTAssertFalse([UIApplication sharedApplication].idleTimerDisabled);
    XCTAssertTrue([wallet.lastSignError hasPrefix:@"Failed to sign transaction"]);
    XCTAssertTrue([self screen:vc shows:wallet.lastSignError], @"%@", [self visibleTextIn:vc]);
    XCTAssertFalse([self button:@"Sign & Seal" in:vc].enabled, @"The wallet has dropped the transaction");
    XCTAssertEqualObjects(vc.title, @"Review Transaction");
    XCTAssertEqual(nav.topViewController, vc);
    [wallet close];
}

- (void)testScanningAgainIsAdvisedOnlyWhereItCanHelp {
    NSString *restart = @"The wallet could not prepare its addresses. Restart Inkan and unlock it again.";
    for (NSString *reason in @[restart, @"Failed to sign transaction"]) {
        INKWalletThatDoesNotSign *wallet = [[INKWalletThatDoesNotSign alloc] initFromMnemonic:kINKFixtureSeed password:@""];
        wallet.reason = reason;
        INKReviewTransactionViewController *vc = [self openScreenFor:kINKSignableTxUR wallet:wallet in:NULL];
        XCTAssertTrue([self waitUntil:^BOOL{ return [self button:@"Sign & Seal" in:vc].enabled; }]);
        XCTAssertTrue([UIApplication sharedApplication].idleTimerDisabled, @"The user is comparing");
        [self tapSignIn:vc];
        XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"The transaction was not signed."]; }]);
        XCTAssertTrue([self screen:vc shows:reason], @"%@", [self visibleTextIn:vc]);
        XCTAssertEqual([self screen:vc shows:@"To try again, scan it again."], reason != restart, @"%@", [self visibleTextIn:vc]);
        XCTAssertFalse([UIApplication sharedApplication].idleTimerDisabled, @"Nothing is left to compare");
        [wallet close];
    }
}

// Inkan forgets the outputs when it is locked, and Cake Wallet leaves out of a
// transaction those it has key images of.
- (void)testSigningWithoutTheOutputsSaysHowToScanThem {
    INKWallet *wallet = [self wallet];
    UINavigationController *nav = nil;
    INKReviewTransactionViewController *vc = [self openScreenFor:kINKWithoutOutputTxUR wallet:wallet in:&nav];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self button:@"Sign & Seal" in:vc].enabled; }]);
    [self tapSignIn:vc];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"Inkan needs the outputs again after every unlock."]; }],
        @"%@", [self visibleTextIn:vc]);
    XCTAssertTrue([self screen:vc shows:@"Inkan needs the outputs again after every unlock. In Cake Wallet, open Settings, "
        @"then Resync device, and choose Outputs (all). Go back, scan that code, tap Continue, then scan the transaction again."]);
    XCTAssertFalse([self screen:vc shows:@"To try again, scan it again."], @"That alone would not help");
    XCTAssertFalse([self screen:vc shows:@"export_outputs"]);
    UILabel *message = [vc valueForKey:@"messageLabel"];
    XCTAssertLessThanOrEqual([message sizeThatFits:CGSizeMake(300, CGFLOAT_MAX)].height, 416 - 122 - 20.0);

    // Following that advice works. The other wallet gets the output from a
    // transaction that carries it, before it refuses to sign that one.
    INKWallet *other = [self wallet];
    XCTAssertNil([other signLoadedUnsignedTransactionShownAs:[other parseUnsignedTransactionUR:kINKOtherRecipientTxUR]]);
    XCTAssertTrue([wallet importOutputsUR:[other exportOutputsUR:100000]], @"%@", [wallet lastError]);
    [other close];
    vc = [self openScreenFor:kINKWithoutOutputTxUR wallet:wallet in:&nav];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self button:@"Sign & Seal" in:vc].enabled; }]);
    [self tapSignIn:vc];
    XCTAssertTrue([self waitUntil:^BOOL{
        return [nav.topViewController isKindOfClass:[INKBroadcastViewController class]];
    }], @"%@", wallet.lastSignError);
    [wallet close];
}

#pragma mark - The same payment again

// The first transaction stays valid. If the hot wallet says that sending it failed, and
// then sends both, the recipient is paid twice.
- (void)testAPaymentLikeOneSignedSinceTheUnlockIsPointedOut {
    INKWallet *wallet = [self wallet];
    UINavigationController *nav = nil;
    // Another transaction, with a payment ID, but the same recipient and amount.
    NSArray *urs = @[kINKNoIdTxUR, kINKShortIdTxUR, kINKNoIdTxUR];
    for (NSUInteger i = 0; i < urs.count; i++) {
        INKReviewTransactionViewController *vc = [self openScreenFor:urs[i] wallet:wallet in:&nav];
        XCTAssertTrue([self waitUntil:^BOOL{ return [self button:@"Sign & Seal" in:vc].enabled; }]);
        XCTAssertEqual([self screen:vc shows:kRepeatWarning], i > 0, @"%lu", (unsigned long)i);
        [self tapSignIn:vc];
        XCTAssertTrue([self waitUntil:^BOOL{
            return [nav.topViewController isKindOfClass:[INKBroadcastViewController class]];
        }], @"%@", wallet.lastSignError);
    }
    [wallet close];
    wallet = [self wallet];
    INKReviewTransactionViewController *vc = [self openScreenFor:kINKNoIdTxUR wallet:wallet in:&nav];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self button:@"Sign & Seal" in:vc].enabled; }]);
    XCTAssertFalse([self screen:vc shows:kRepeatWarning], @"Nothing is remembered longer than the wallet is open");
    [wallet close];
}

// A dishonest hot wallet can ask for the same payment again with an amount that differs
// by next to nothing.
- (void)testAnotherAmountToAnAddressPaidSinceTheUnlockIsPointedOut {
    INKWallet *wallet = [self wallet];
    XCTAssertNotNil([wallet signLoadedUnsignedTransactionShownAs:[wallet parseUnsignedTransactionUR:kINKNoIdTxUR]]);
    // No two transactions of the fixtures have the same recipient and another amount.
    SEL selector = NSSelectorFromString(@"checkedDetailsOfUnsignedTx:");
    Method method = class_getInstanceMethod([INKWallet class], selector);
    NSDictionary *(*original)(id, SEL, void *) = (NSDictionary *(*)(id, SEL, void *))method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^NSDictionary *(id me, void *tx) {
        NSMutableDictionary *details = [original(me, selector, tx) mutableCopy];
        details[@"amount"] = @"900000000001";
        return details;
    }));
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
    INKReviewTransactionViewController *vc = [self openScreenFor:kINKNoIdTxUR wallet:wallet in:NULL];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self button:@"Sign & Seal" in:vc].enabled; }]);
    XCTAssertTrue([self screen:vc shows:kSameAddressNote], @"%@", [self visibleTextIn:vc]);
    XCTAssertFalse([self screen:vc shows:kRepeatWarning]);
    XCTAssertTrue([self screen:vc shows:@"0.900000000001 XMR"], @"Precondition");
    [wallet close];
}

- (void)testOnlySignedPaymentsToTheSameRecipientCount {
    INKWallet *wallet = [self wallet];
    NSDictionary *details = [wallet parseUnsignedTransactionUR:kINKUnsignableTxUR];
    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:details]);
    XCTAssertEqual([wallet earlierPaymentLike:details], INKEarlierPaymentNone, @"It was not signed");
    details = [wallet parseUnsignedTransactionUR:kINKNoIdTxUR];
    XCTAssertEqual([wallet earlierPaymentLike:details], INKEarlierPaymentNone, @"Only shown so far");
    XCTAssertNotNil([wallet signLoadedUnsignedTransactionShownAs:details]);
    XCTAssertEqual([wallet earlierPaymentLike:details], INKEarlierPaymentOfSameAmount);
    NSDictionary *expected = @{
        @"fee": @(INKEarlierPaymentOfSameAmount), @"paymentId": @(INKEarlierPaymentOfSameAmount),
        @"amount": @(INKEarlierPaymentToSameAddress), @"recipientAddress": @(INKEarlierPaymentNone),
    };
    for (NSString *key in expected) {
        NSMutableDictionary *other = [details mutableCopy];
        other[key] = @"1";
        XCTAssertEqual([wallet earlierPaymentLike:other], [expected[key] integerValue], @"%@", key);
    }
    XCTAssertEqual([wallet earlierPaymentLike:nil], INKEarlierPaymentNone);
    [wallet requestClose];
    XCTAssertEqual([wallet earlierPaymentLike:details], INKEarlierPaymentNone);
}

#pragma mark - What is shown is what is signed

- (void)testATransactionThatChangedSinceItWasShownIsNotSigned {
    INKWallet *wallet = [self wallet];
    UINavigationController *nav = nil;
    INKReviewTransactionViewController *vc = [self openScreenFor:kINKNoIdTxUR wallet:wallet in:&nav];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self button:@"Sign & Seal" in:vc].enabled; }]);
    XCTAssertNotNil([self labelIn:vc with:kINKFixtureRecipient]);

    // Only its payment ID differs from the one on the screen.
    XCTAssertNotNil([wallet parseUnsignedTransactionUR:kINKShortIdTxUR]);
    [self tapSignIn:vc];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self screen:vc shows:@"The transaction was not signed."]; }]);
    XCTAssertTrue([self screen:vc shows:@"This is not the transaction that was shown"], @"%@", [self visibleTextIn:vc]);
    XCTAssertEqual(nav.topViewController, vc);
    [wallet close];
}

- (void)testSigningChecksAgainstWhatTheScreenDisplayed {
    INKWallet *wallet = [self wallet];
    UINavigationController *nav = nil;
    INKReviewTransactionViewController *vc = [self openScreenFor:kINKShortIdTxUR wallet:wallet in:&nav];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self labelIn:vc with:kINKFixtureShortId] != nil; }]);

    [vc displayTransactionInfo:[self detailsFor:kIntegratedAddress paymentId:kINKFixtureShortId]];
    [self tapSignIn:vc];
    XCTAssertTrue([self waitUntil:^BOOL{
        return [self screen:vc shows:@"This is not the transaction that was shown"];
    }], @"%@", [self visibleTextIn:vc]);
    XCTAssertEqual(nav.topViewController, vc);
    [wallet close];
}

- (void)testATransactionWithAPaymentIDIsShownAndSigned {
    INKWallet *wallet = [self wallet];
    UINavigationController *nav = nil;
    INKReviewTransactionViewController *vc = [self openScreenFor:kINKShortIdTxUR wallet:wallet in:&nav];
    XCTAssertTrue([self waitUntil:^BOOL{ return [self labelIn:vc with:kINKFixtureShortId] != nil; }]);
    [self tapSignIn:vc];
    XCTAssertTrue([self waitUntil:^BOOL{
        return [nav.topViewController isKindOfClass:[INKBroadcastViewController class]];
    }], @"%@", wallet.lastSignError);
    [wallet close];
}

@end
