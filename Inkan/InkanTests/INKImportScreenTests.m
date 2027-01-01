// INKImportScreenTests.m — typing the 25 words on the iPhone 4: the colour of
// each word, the space above the keyboard, the Return key, and the titles.
#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import "INKAppDelegate.h"
#import "INKBroadcastViewController.h"
#import "INKCreateWalletViewController.h"
#import "INKEnglishWords.h"
#import "INKExportKeyImagesViewController.h"
#import "INKExportViewKeyViewController.h"
#import "INKImportMnemonicViewController.h"
#import "INKImportOutputsViewController.h"
#import "INKMainViewController.h"
#import "INKMnemonicBackupViewController.h"
#import "INKReviewTransactionViewController.h"
#import "INKScanTransactionViewController.h"
#import "INKSeedWords.h"
#import "INKSetPassphraseViewController.h"
#import "INKSettingsViewController.h"
#import "INKSyncMenuViewController.h"
#import "INKUnlockViewController.h"
#import "INKWelcomeViewController.h"
#import "INKRestoreHeight.h"
#import "INKTheme.h"
#import <objc/runtime.h>

static const CGFloat kWidth = 320.0, kHeight = 480.0, kBarsHeight = 64.0, kKeyboardHeight = 216.0;

// The seed of INKViewControllerTests (kINKTestValidSeed), and the same cut to
// four letters a word, which monero_c accepts too.
static NSString *const kSeed =
    @"washing thirsty occur lectures tuesday fainted toxic adapt "
    @"abnormal memoir nylon mostly building shrugged online ember northern "
    @"ruby woes dauntless boil family illness inroads northern";
static NSString *const kShortenedSeed =
    @"wash thir occu lect tues fain toxi adap abno memo nylo most buil shru onli embe nort "
    @"ruby woes daun boil fami illn inro nort";

typedef NS_ENUM(NSInteger, INKWordLook) { INKWordPlain, INKWordGreen, INKWordRed, INKWordMixed };

@interface INKImportMnemonicViewController (Testing)
- (void)showError:(NSString *)message;
@end
@interface INKSettingsViewController (Testing)
- (void)showReadOnlyMnemonic:(NSString *)mnemonic;
@end
@interface INKSetPassphraseViewController (Testing)
- (void)showSaving:(BOOL)saving;
@end

/// A touch on `view`.
@interface INKTouchOn : UITouch
@property (nonatomic, strong) UIView *target;
@end
@implementation INKTouchOn
- (UIView *)view { return self.target; }
@end

@interface INKImportScreenTests : XCTestCase
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) UIViewController *vc;
@end

@implementation INKImportScreenTests

- (void)tearDown {
    [self.window endEditing:YES];
    self.window.hidden = YES;
    self.window.rootViewController = nil;
    self.window = nil;
    self.vc = nil;
    [super tearDown];
}

#pragma mark - Helpers

- (BOOL)waitUntil:(BOOL (^)(void))condition {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
    while (!condition() && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return condition();
}

- (NSArray *)viewsIn:(UIView *)view ofClass:(Class)class {
    NSMutableArray *found = [NSMutableArray array];
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:class]) [found addObject:sub];
        [found addObjectsFromArray:[self viewsIn:sub ofClass:class]];
    }
    return found;
}

/// Puts `vc` where an iPhone 4 has it: 416 points below the status and
/// navigation bars. (A navigation controller would add the simulated phone's
/// safe areas, which iOS 7 does not have.)
- (void)show:(UIViewController *)vc {
    vc.view = [[UIView alloc] initWithFrame:CGRectMake(0, kBarsHeight, kWidth, kHeight - kBarsHeight)];
    [vc viewDidLoad];
    self.vc = vc;
    self.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, kWidth, kHeight)];
    self.window.rootViewController = [[UIViewController alloc] init];
    [self.window.rootViewController.view addSubview:vc.view];
    [self.window makeKeyAndVisible];
    for (UIScrollView *scroll in vc.view.subviews) {
        if ([scroll isKindOfClass:[UIScrollView class]]) {
            scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        }
    }
    [self.window layoutIfNeeded];
}

- (UITextView *)showImportScreen {
    [self show:[[INKImportMnemonicViewController alloc] init]];
    UITextView *words = self.words;
    XCTAssertTrue([words becomeFirstResponder]);
    return words;
}

- (UITextView *)words { return [self viewsIn:self.vc.view ofClass:[UITextView class]].firstObject; }
- (UITextField *)heightField { return [self viewsIn:self.vc.view ofClass:[UITextField class]].firstObject; }

/// What the keyboard and Paste do: ask the delegate, then insert.
/// (insertText: alone tells the delegate about the change but does not ask.)
- (BOOL)type:(NSString *)text {
    UITextView *words = self.words;
    if ([words.delegate respondsToSelector:@selector(textView:shouldChangeTextInRange:replacementText:)] &&
        ![words.delegate textView:words shouldChangeTextInRange:words.selectedRange replacementText:text]) {
        return NO;
    }
    [words insertText:text];
    return YES;
}

- (void)typeLetters:(NSString *)text {
    for (NSUInteger i = 0; i < text.length; i++) [self type:[text substringWithRange:NSMakeRange(i, 1)]];
}

- (INKWordLook)lookOf:(NSRange)range {
    NSTextStorage *text = self.words.textStorage;
    NSMutableSet *looks = [NSMutableSet set];
    [text enumerateAttributesInRange:range options:0
                          usingBlock:^(NSDictionary *attributes, __unused NSRange part, __unused BOOL *stop) {
        UIColor *colour = attributes[NSForegroundColorAttributeName];
        BOOL underlined = [attributes[NSUnderlineStyleAttributeName] integerValue] != 0;
        XCTAssertEqualObjects(attributes[NSFontAttributeName], [INKTheme monoFont]);
        INKWordLook look = INKWordMixed;
        if ([colour isEqual:[INKTheme textColor]] && !underlined) look = INKWordPlain;
        if ([colour isEqual:[INKTheme validWordColor]] && !underlined) look = INKWordGreen;
        if ([colour isEqual:[INKTheme invalidWordColor]] && underlined) look = INKWordRed;
        [looks addObject:@(look)];
    }];
    return looks.count == 1 ? [looks.anyObject integerValue] : INKWordMixed;
}

/// One letter for each word (. plain, G green, R red, ? anything else). The
/// spaces between words must be plain.
- (NSString *)looks {
    NSString *text = self.words.textStorage.string;
    NSMutableString *looks = [NSMutableString string];
    NSRegularExpression *parts = [NSRegularExpression regularExpressionWithPattern:@"\\S+|\\s+" options:0 error:nil];
    for (NSTextCheckingResult *part in [parts matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        INKWordLook look = [self lookOf:part.range];
        if ([[NSCharacterSet whitespaceAndNewlineCharacterSet]
                characterIsMember:[text characterAtIndex:part.range.location]]) {
            XCTAssertEqual(look, INKWordPlain, @"The space at %lu", (unsigned long)part.range.location);
            continue;
        }
        [looks appendString:@[@".", @"G", @"R", @"?"][(NSUInteger)look]];
    }
    return looks;
}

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

- (void)raiseKeyboard:(BOOL)up {
    [[NSNotificationCenter defaultCenter]
        postNotificationName:up ? UIKeyboardWillShowNotification : UIKeyboardWillHideNotification object:nil
        userInfo:@{UIKeyboardFrameEndUserInfoKey: [NSValue valueWithCGRect:
            CGRectMake(0, up ? kHeight - kKeyboardHeight : kHeight, kWidth, kKeyboardHeight)]}];
}

- (UIButton *)importButton { return [self viewsIn:self.vc.view ofClass:[UIButton class]].firstObject; }

- (UILabel *)labelStarting:(NSString *)start {
    for (UILabel *label in [self viewsIn:self.vc.view ofClass:[UILabel class]]) {
        if (!label.hidden && [label.text hasPrefix:start]) return label;
    }
    return nil;
}

- (CGRect)frameOnScreen:(UIView *)view {
    return [view.superview convertRect:view.frame toView:self.window];
}

/// The words, the height, the error if there is one and the button, one below
/// the other in the 200 points between the navigation bar and the keyboard.
- (void)assertFormIsVisibleAboveTheKeyboardWithError:(NSString *)message {
    UILabel *error = message ? [self labelStarting:message] : nil;
    XCTAssertEqual(error != nil, message != nil);
    NSMutableArray *form = [NSMutableArray arrayWithObjects:self.words, self.heightField, nil];
    if (error) [form addObject:error];
    [form addObject:self.importButton];
    CGFloat bottom = kBarsHeight;
    for (UIView *view in form) {
        CGRect frame = [self frameOnScreen:view];
        XCTAssertFalse(view.hidden);
        XCTAssertGreaterThanOrEqual(CGRectGetMinY(frame), bottom, @"%@ overlaps (%@)", view.class, message);
        bottom = CGRectGetMaxY(frame);
    }
    XCTAssertLessThanOrEqual(bottom, kHeight - kKeyboardHeight, @"%@", message);
    XCTAssertGreaterThanOrEqual(self.importButton.bounds.size.height, 40.0);
    XCTAssertGreaterThanOrEqual(self.heightField.bounds.size.height, 40.0);
    // Three lines of words at the least, five when there is no error.
    XCTAssertGreaterThanOrEqual(self.words.bounds.size.height, message ? 48.0 : 84.0, @"%@", message);
    if (error) {
        XCTAssertGreaterThanOrEqual(error.bounds.size.height,
            [error sizeThatFits:CGSizeMake(error.bounds.size.width, CGFLOAT_MAX)].height, @"Cut off: %@", message);
    }
    for (UILabel *label in [self viewsIn:self.vc.view ofClass:[UILabel class]]) {
        if (label == error || label.hidden || label.superview != self.words.superview) continue;
        XCTFail(@"In the way: %@", label.text);
    }
    UIScrollView *scroll = (UIScrollView *)self.words.superview;
    XCTAssertEqual(scroll.contentOffset.y, 0.0);
    XCTAssertLessThanOrEqual(scroll.contentSize.height + scroll.contentInset.bottom, scroll.bounds.size.height,
        @"There is nothing to scroll to");
}

/// The line the cursor is on is inside the words box.
- (void)assertCursorIsVisible {
    UITextView *words = self.words;
    CGRect cursor = [words caretRectForPosition:words.selectedTextRange.end];
    XCTAssertGreaterThanOrEqual(CGRectGetMinY(cursor), CGRectGetMinY(words.bounds));
    XCTAssertLessThanOrEqual(CGRectGetMaxY(cursor), CGRectGetMaxY(words.bounds));
}

#pragma mark - Above the keyboard

- (void)testEverythingIsVisibleAboveTheKeyboardForEitherFieldAndEveryError {
    [self useTheFontsOfIOS7];
    [self showImportScreen];
    [self raiseKeyboard:YES];
    [self assertFormIsVisibleAboveTheKeyboardWithError:nil];
    [self.heightField becomeFirstResponder];
    [self raiseKeyboard:YES];
    [self assertFormIsVisibleAboveTheKeyboardWithError:nil];

    [self.importButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    [self assertFormIsVisibleAboveTheKeyboardWithError:@"Expected 25 words, found 0."];
    self.words.text = kSeed;
    for (NSString *height in @[@"", @"last spring", @"2026-02-31", @"9999-01-01", @"999999999"]) {
        self.heightField.text = height;
        [self.importButton sendActionsForControlEvents:UIControlEventTouchUpInside];
        uint64_t unused = 0;
        [self assertFormIsVisibleAboveTheKeyboardWithError:INKRestoreHeightErrorMessage(
            INKParseRestoreHeight(height, 3700000, [NSDate date], &unused))];
    }

    // These come when the keyboard is down, and stay when it is raised again.
    for (NSString *problem in @[
            @"Invalid mnemonic — could not derive keys.",
            @"Could not open the wallet. The recovery phrase was not found to be wrong. Try again, or restart Inkan."]) {
        [self raiseKeyboard:NO];
        [(INKImportMnemonicViewController *)self.vc showError:problem];
        [self raiseKeyboard:YES];
        [self assertFormIsVisibleAboveTheKeyboardWithError:problem];
    }
}

// On iOS 7 the first tap on the words is measured before the keyboard comes and
// used after it. If the text moved inside the box in between, the cursor would
// go to the line below.
- (void)testTheTextDoesNotMoveInsideTheWordsBoxWhenTheKeyboardComesOrGoes {
    [self useTheFontsOfIOS7];
    UITextView *words = [self showImportScreen];
    [self type:kSeed];
    [self raiseKeyboard:NO];
    UIEdgeInsets inset = words.textContainerInset;
    NSArray *ends = @[@0, @(kSeed.length / 2), @(kSeed.length)];
    NSMutableArray *places = [NSMutableArray array];
    CGRect (^place)(NSNumber *) = ^CGRect(NSNumber *end) {
        [words.layoutManager ensureLayoutForTextContainer:words.textContainer];
        return [words caretRectForPosition:[words positionFromPosition:words.beginningOfDocument
                                                                offset:end.integerValue]];
    };
    for (NSNumber *end in ends) [places addObject:[NSValue valueWithCGRect:place(end)]];
    for (NSNumber *up in @[@YES, @NO, @YES]) {
        [self raiseKeyboard:up.boolValue];
        XCTAssertTrue(UIEdgeInsetsEqualToEdgeInsets(words.textContainerInset, inset), @"Keyboard up: %@", up);
        for (NSUInteger i = 0; i < ends.count; i++) {
            XCTAssertTrue(CGRectEqualToRect(place(ends[i]), [places[i] CGRectValue]), @"Keyboard up: %@", up);
        }
        // The whole seed fits in the box, with the inset below it too.
        XCTAssertEqual(words.contentOffset.y, 0.0);
        XCTAssertLessThanOrEqual(CGRectGetMaxY(place(ends.lastObject)) + inset.bottom, words.bounds.size.height);
    }
}

- (void)testWithoutTheKeyboardTheInstructionsAreBack {
    [self showImportScreen];
    CGRect before[3];
    NSArray *views = @[self.words, self.heightField, self.importButton];
    for (int i = 0; i < 3; i++) before[i] = [views[(NSUInteger)i] frame];
    for (int round = 0; round < 2; round++) {
        XCTAssertNotNil([self labelStarting:@"Enter your recovery phrase"]);
        XCTAssertNotNil([self labelStarting:@"Restore height, or date created"]);
        XCTAssertEqualObjects(self.heightField.placeholder, @"3123456 or 2024-01-15");
        for (int i = 0; i < 3; i++) XCTAssertTrue(CGRectEqualToRect([views[(NSUInteger)i] frame], before[i]));
        [self raiseKeyboard:YES];
        [self raiseKeyboard:NO];
    }
}

- (void)testThePlaceholderSaysWhatTheFieldIsForWhileTheLabelIsHidden {
    [self useTheFontsOfIOS7];
    [self showImportScreen];
    [self raiseKeyboard:YES];
    UITextField *field = self.heightField;
    XCTAssertEqualObjects(field.placeholder, @"Restore height, or date (YYYY-MM-DD)");
    CGFloat needed = [field.placeholder sizeWithAttributes:@{NSFontAttributeName: field.font}].width;
    XCTAssertLessThanOrEqual(needed, field.bounds.size.width - field.leftView.bounds.size.width - 4.0);
}

- (void)testTheWordsBoxFollowsTheCursor {
    UITextView *words = [self showImportScreen];
    [self raiseKeyboard:YES];
    NSString *more = [kSeed stringByAppendingFormat:@"\n%@", kSeed];
    for (NSUInteger i = 0; i < more.length; i += 7) {
        [self type:[more substringWithRange:NSMakeRange(i, MIN((NSUInteger)7, more.length - i))]];
        [self assertCursorIsVisible];
    }
    [self.importButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    XCTAssertNotNil([self labelStarting:@"Expected 25 words, found"]);
    [self assertCursorIsVisible];

    words.selectedRange = NSMakeRange(0, 0);
    [self type:@"zoom "];
    [self assertCursorIsVisible];

    // Everything erased: nothing is left scrolled out of sight.
    [words selectAll:nil];
    [self type:@"a"];
    [self assertCursorIsVisible];
    XCTAssertLessThanOrEqual(words.contentOffset.y, 0.5);
}

- (void)testTouchesOnTheFormKeepTheKeyboardAndTouchesBesideItDoNot {
    [self showImportScreen];
    UIScrollView *scroll = (UIScrollView *)self.words.superview;
    UITapGestureRecognizer *dismiss = nil;
    for (UIGestureRecognizer *recogniser in scroll.gestureRecognizers) {
        if ([recogniser isMemberOfClass:[UITapGestureRecognizer class]]) dismiss = (UITapGestureRecognizer *)recogniser;
    }
    XCTAssertNotNil(dismiss);
    INKTouchOn *touch = [[INKTouchOn alloc] init];
    BOOL (^received)(UIView *) = ^BOOL(UIView *view) {
        touch.target = view;
        return ![dismiss.delegate respondsToSelector:@selector(gestureRecognizer:shouldReceiveTouch:)] ||
            [dismiss.delegate gestureRecognizer:dismiss shouldReceiveTouch:touch];
    };
    for (UIView *view in @[self.words, self.words.subviews.firstObject, self.heightField, self.importButton]) {
        XCTAssertFalse(received(view), @"%@", view);
    }
    XCTAssertTrue(received(scroll));
}

#pragma mark - Return

- (void)testReturnGoesFromTheWordsToTheHeightAndAddsNothing {
    UITextView *words = [self showImportScreen];
    XCTAssertEqual(words.returnKeyType, UIReturnKeyNext);
    [self type:@"abbey abb"];
    XCTAssertFalse([self type:@"\n"]);
    XCTAssertEqualObjects(words.text, @"abbey abb");
    XCTAssertTrue(self.heightField.isFirstResponder);
    XCTAssertEqualObjects([self looks], @"GR");
}

- (void)testReturnInTheHeightImports {
    [self showImportScreen];
    UITextField *field = self.heightField;
    [field becomeFirstResponder];
    XCTAssertEqual(field.returnKeyType, UIReturnKeyGo);
    [field.delegate textFieldShouldReturn:field];
    XCTAssertNotNil([self labelStarting:@"Expected 25 words, found 0."]);
    XCTAssertTrue(field.isFirstResponder, @"There is something to correct");

    [self.words becomeFirstResponder];
    [self type:[kSeed stringByReplacingOccurrencesOfString:@" " withString:@"\n"]];
    field.text = @"3123456";
    [field becomeFirstResponder];
    [field.delegate textFieldShouldReturn:field];
    XCTAssertNil([self labelStarting:@"Expected"]);
    XCTAssertFalse(field.isFirstResponder);
    XCTAssertFalse(field.enabled, @"The keys are being derived");
    XCTAssertTrue([self waitUntil:^BOOL{ return field.enabled; }]);
}

#pragma mark - The colour of each word

- (void)testAWordTurnsGreenWhenItIsInTheListAndRedWhenItCannotBe {
    [self showImportScreen];
    NSArray *steps = @[@[@"a", @"."], @[@"b", @"."], @[@"b", @"."], @[@"e", @"."], @[@"y", @"G"], @[@"s", @"R"]];
    for (NSArray *step in steps) {
        [self type:step[0]];
        XCTAssertEqualObjects([self looks], step[1], @"after %@", self.words.text);
    }
    [self.words deleteBackward];
    XCTAssertEqualObjects([self looks], @"G");
    [self.words deleteBackward];
    XCTAssertEqualObjects([self looks], @".", @"It could become abbey again");

    // Finished, it is not a word.
    [self type:@" "];
    XCTAssertEqualObjects([self looks], @"R");
    [self typeLetters:@"zoo"];
    XCTAssertEqualObjects([self looks], @"R.");
    [self type:@"m"];
    XCTAssertEqualObjects([self looks], @"RG");
    [self typeLetters:@" x"];
    XCTAssertEqualObjects([self looks], @"RGR", @"No word starts with x");
    XCTAssertEqualObjects(self.words.text, @"abbe zoom x");
}

- (void)testCaseIsIgnoredAndNothingButLettersIsAccepted {
    [self showImportScreen];
    [self type:@"ABBEY Abbey aBBey abbey, abb3y abbéy abbey. ünfit 'abbey'  zoom "];
    XCTAssertEqualObjects([self looks], @"GGGRRRRRRG");
}

- (void)testEveryWordInTheListIsFoundAndSoIsEveryBeginning {
    for (NSUInteger i = 0; i < sizeof(kINKEnglishWords) / sizeof(kINKEnglishWords[0]); i++) {
        NSString *word = @(kINKEnglishWords[i]);
        for (NSUInteger length = 1; length <= word.length; length++) {
            NSTextStorage *text = [[NSTextStorage alloc] initWithString:[word substringToIndex:length]];
            INKColourSeedWords(text, length);
            // No word in the list begins with another one.
            UIColor *expected = length == word.length ? [INKTheme validWordColor] : [INKTheme textColor];
            XCTAssertEqualObjects([text attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL],
                                  expected, @"%@", text.string);
        }
        NSTextStorage *longer = [[NSTextStorage alloc] initWithString:[word stringByAppendingString:@"q"]];
        INKColourSeedWords(longer, longer.length);
        XCTAssertEqualObjects([longer attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL],
                              [INKTheme invalidWordColor], @"%@", longer.string);
    }
}

// Pasted text can contain NUL, which is also what ends each word of the list in
// memory. Taking one for the other would read on past the end of the word.
- (void)testAWordWithANULInItIsRed {
    [self showImportScreen];
    for (NSString *word in @[@"abbey", @"northern", @"zoom"]) { // the first, one inside, the last
        for (NSNumber *count in @[@1, @12]) {
            NSString *nuls = [@"" stringByPaddingToLength:count.unsignedIntegerValue
                                               withString:[NSString stringWithFormat:@"%C", (unichar)0]
                                          startingAtIndex:0];
            NSString *half = [word substringToIndex:3];
            for (NSString *text in @[[word stringByAppendingString:nuls], [nuls stringByAppendingString:word],
                                     [half stringByAppendingString:nuls], nuls,
                                     [NSString stringWithFormat:@"%@%@%@", half, nuls, [word substringFromIndex:3]]]) {
                [self.words selectAll:nil];
                [self type:text];
                XCTAssertEqualObjects(self.words.textStorage.string, text, @"Precondition");
                XCTAssertEqualObjects([self looks], @"R", @"%@ with %@ NULs, being typed", word, count);
                [self type:@" "];
                XCTAssertEqualObjects([self looks], @"R", @"%@ with %@ NULs", word, count);
            }
        }
    }
}

- (void)testPastedLinesAreColouredWordByWord {
    [self showImportScreen];
    NSString *pasted = [kSeed stringByReplacingOccurrencesOfString:@" " withString:@"\n"];
    XCTAssertTrue([self type:[pasted stringByAppendingString:@"\r\n\tmistake\n"]]);
    XCTAssertEqualObjects([self looks], @"GGGGGGGGGGGGGGGGGGGGGGGGGR");
    XCTAssertEqual(self.words.selectedRange.location, self.words.text.length);
}

- (void)testEditingInTheMiddleColoursThatWordAndLeavesTheCursorAndTheTextAlone {
    UITextView *words = [self showImportScreen];
    [self type:@"abbey abducts zoom "];
    words.selectedRange = NSMakeRange(9, 0);
    XCTAssertEqualObjects([self looks], @"GGG");
    [self type:@"x"];
    XCTAssertEqualObjects([self looks], @"GRG");
    XCTAssertEqualObjects(words.text, @"abbey abdxucts zoom ");
    XCTAssertTrue(NSEqualRanges(words.selectedRange, NSMakeRange(10, 0)));
    [words deleteBackward];
    XCTAssertEqualObjects([self looks], @"GGG");
    XCTAssertTrue(NSEqualRanges(words.selectedRange, NSMakeRange(9, 0)));

    // A space splits the word: the half before the cursor is finished.
    [self type:@" "];
    XCTAssertEqualObjects([self looks], @"GRRG");
    XCTAssertTrue(NSEqualRanges(words.selectedRange, NSMakeRange(10, 0)));

    // A selection stays selected.
    words.selectedRange = NSMakeRange(6, 3);
    XCTAssertEqualObjects([self looks], @"GRRG");
    XCTAssertTrue(NSEqualRanges(words.selectedRange, NSMakeRange(6, 3)));
}

- (void)testAnUnfinishedWordTurnsRedWhenTheCursorLeavesIt {
    UITextView *words = [self showImportScreen];
    [self type:@"zoom abb"];
    XCTAssertEqualObjects([self looks], @"G.");
    words.selectedRange = NSMakeRange(2, 0);
    XCTAssertEqualObjects([self looks], @"GR");
    words.selectedRange = NSMakeRange(8, 0);
    XCTAssertEqualObjects([self looks], @"G.", @"Back at its end, it can still become a word");
    [self.heightField becomeFirstResponder];
    XCTAssertEqualObjects([self looks], @"GR", @"The user has gone on to the height");
    [words becomeFirstResponder];
    words.selectedRange = NSMakeRange(8, 0);
    XCTAssertEqualObjects([self looks], @"G.");
}

- (void)testTheLastWordIsFinishedWhenTheUserGoesOn {
    NSString *unfinished = [kSeed substringToIndex:kSeed.length - 3]; // north, of northern
    NSString *before = [@"" stringByPaddingToLength:24 withString:@"G" startingAtIndex:0];
    NSString *typing = [before stringByAppendingString:@"."], *red = [before stringByAppendingString:@"R"];
    void (^import)(void) = ^{
        [self.importButton sendActionsForControlEvents:UIControlEventTouchUpInside];
        XCTAssertNotNil([self labelStarting:@"Enter the block height"], @"%@", [self.vc valueForKeyPath:@"errorLabel.text"]);
    };
    NSDictionary *ways = @{
        @"Return": ^{ XCTAssertFalse([self type:@"\n"]); },
        @"the height field": ^{ XCTAssertTrue([self.heightField becomeFirstResponder]); },
        @"beside the form": ^{ [self.vc.view endEditing:YES]; },
        @"Import": import,
    };
    for (NSString *way in ways) {
        UITextView *words = [self showImportScreen];
        [self raiseKeyboard:YES];
        [self type:unfinished];
        XCTAssertEqualObjects([self looks], typing);
        ((void (^)(void))ways[way])();
        XCTAssertEqualObjects([self looks], red, @"%@", way);
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        XCTAssertEqualObjects([self looks], red, @"%@, a little later", way);

        // Back at its end.
        [words becomeFirstResponder];
        words.selectedRange = NSMakeRange(3, 0);
        words.selectedRange = NSMakeRange(unfinished.length, 0);
        XCTAssertEqualObjects([self looks], typing, @"%@", way);
        import();
        XCTAssertEqualObjects([self looks], red, @"%@, then Import", way);
        [self type:@"e"];
        XCTAssertEqualObjects([self looks], typing, @"%@", way);
        [self typeLetters:@"rn"];
        XCTAssertEqualObjects([self looks], [before stringByAppendingString:@"G"], @"%@", way);
    }
}

- (void)testWhatIsTypedNextHasTheNormalColour {
    UITextView *words = [self showImportScreen];
    for (NSString *text in @[@"abbey", @" ", @"xyz", @" ", @"abb"]) {
        [self type:text];
        XCTAssertEqualObjects(words.typingAttributes[NSForegroundColorAttributeName], [INKTheme textColor]);
        XCTAssertEqual([words.typingAttributes[NSUnderlineStyleAttributeName] integerValue], 0);
        XCTAssertEqualObjects(words.typingAttributes[NSFontAttributeName], [INKTheme monoFont]);
    }
    for (NSNumber *place in @[@3, @8, @0]) {
        words.selectedRange = NSMakeRange(place.unsignedIntegerValue, 0);
        XCTAssertEqualObjects(words.typingAttributes[NSForegroundColorAttributeName], [INKTheme textColor]);
        XCTAssertEqual([words.typingAttributes[NSUnderlineStyleAttributeName] integerValue], 0);
    }
}

- (void)testOnlyWordsWhoseColourChangesAreTouched {
    UITextView *words = [self showImportScreen];
    [self type:kSeed];
    NSMutableArray *changed = [NSMutableArray array];
    id observer = [[NSNotificationCenter defaultCenter]
        addObserverForName:NSTextStorageDidProcessEditingNotification object:words.textStorage queue:nil
                usingBlock:^(NSNotification *note) {
        NSTextStorage *text = note.object;
        if (!(text.editedMask & NSTextStorageEditedCharacters)) {
            [changed addObject:[text.string substringWithRange:text.editedRange]];
        }
    }];
    [self typeLetters:@" zoom"];
    XCTAssertEqualObjects(changed, @[@"zoom"], @"Only when it is complete");
    [changed removeAllObjects];
    words.selectedRange = NSMakeRange(3, 0);
    words.selectedRange = NSMakeRange(20, 0);
    XCTAssertEqualObjects(changed, @[], @"Moving the cursor between words changes nothing");
    [[NSNotificationCenter defaultCenter] removeObserver:observer];
}

- (void)testTextStillBeingComposedIsLeftAloneUntilItIsFinished {
    UITextView *words = [self showImportScreen];
    [words setMarkedText:@"xyz" selectedRange:NSMakeRange(3, 0)];
    XCTAssertNotNil(words.markedTextRange, @"Precondition");
    XCTAssertFalse([words.textStorage attribute:NSUnderlineStyleAttributeName atIndex:0 effectiveRange:NULL] &&
                   [[words.textStorage attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL]
                       isEqual:[INKTheme invalidWordColor]]);
    [words unmarkText];
    [self type:@" "];
    XCTAssertEqualObjects([self looks], @"R");
}

- (void)testLeavingTheScreenErasesTheWordsTheirColoursAndUndo {
    UITextView *words = [self showImportScreen];
    [self type:@"abbey "];
    [self typeLetters:@"xyz"];
    XCTAssertTrue(words.undoManager.canUndo, @"Precondition: shaking the phone would offer to undo");
    [self.vc viewWillDisappear:NO];
    XCTAssertEqual(words.textStorage.length, (NSUInteger)0);
    XCTAssertEqual(words.attributedText.length, (NSUInteger)0);
    XCTAssertFalse(words.undoManager.canUndo, @"Undo would bring the words back");
    XCTAssertFalse(words.undoManager.canRedo);

    // Back on the screen, the next word starts afresh.
    [words becomeFirstResponder];
    [self type:@"a"];
    XCTAssertEqualObjects([self looks], @".");
}

/// Relative luminance and contrast as WCAG 2 defines them.
static CGFloat INKLuminance(UIColor *colour) {
    CGFloat c[4];
    [colour getRed:&c[0] green:&c[1] blue:&c[2] alpha:&c[3]];
    for (int i = 0; i < 3; i++) c[i] = c[i] <= 0.03928 ? c[i] / 12.92 : pow((c[i] + 0.055) / 1.055, 2.4);
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}

- (void)testBothColoursAreReadableAndDifferInBrightness {
    CGFloat box = INKLuminance([INKTheme inputBackgroundColor]);
    CGFloat green = (INKLuminance([INKTheme validWordColor]) + 0.05) / (box + 0.05);
    CGFloat red = (INKLuminance([INKTheme invalidWordColor]) + 0.05) / (box + 0.05);
    XCTAssertGreaterThanOrEqual(green, 4.5);
    XCTAssertGreaterThanOrEqual(red, 4.5);
    XCTAssertGreaterThanOrEqual(green / red, 1.4, @"For people who cannot tell red from green");
}

- (void)testTheErrorIsReadable {
    [self showImportScreen];
    [self.importButton sendActionsForControlEvents:UIControlEventTouchUpInside];
    UIColor *colour = [self labelStarting:@"Expected 25 words, found 0."].textColor;
    XCTAssertEqualObjects(colour, [INKTheme invalidWordColor]);
    XCTAssertGreaterThanOrEqual((INKLuminance(colour) + 0.05) / (INKLuminance(self.vc.view.backgroundColor) + 0.05), 4.5);
}

// monero_c recognises a word by its first letters. Red must not stop that.
- (void)testRedWordsCanStillBeImported {
    UIViewController *import = [[INKImportMnemonicViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:import];
    [self show:import];
    [self.words becomeFirstResponder];
    [self type:kShortenedSeed];
    XCTAssertTrue([[self looks] rangeOfString:@"RRRR"].length > 0, @"%@", [self looks]);
    self.heightField.text = @"3123456";
    [[self viewsIn:import.view ofClass:[UIButton class]].firstObject
        sendActionsForControlEvents:UIControlEventTouchUpInside];
    XCTAssertTrue([self waitUntil:^BOOL{ return nav.viewControllers.count == 2; }]);
    XCTAssertTrue([nav.topViewController isKindOfClass:[INKSetPassphraseViewController class]]);
}

#pragma mark - Titles and the Back button

/// The navigation controller the app makes at launch, or another like it.
- (UINavigationController *)navigationControllerWithRoot:(UIViewController *)root {
    INKAppDelegate *app = (INKAppDelegate *)[UIApplication sharedApplication].delegate;
    return [[[app.navigationController class] alloc] initWithRootViewController:root];
}

- (void)finishTransitionIn:(UINavigationController *)nav {
    XCTAssertTrue([self waitUntil:^BOOL{
        return nav.topViewController.viewIfLoaded.window != nil && !nav.transitionCoordinator;
    }]);
}

- (void)putInWindow:(UINavigationController *)nav {
    self.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, kWidth, kHeight)];
    self.window.rootViewController = nav;
    [self.window makeKeyAndVisible];
    [self finishTransitionIn:nav];
}

- (NSArray *)screens {
    NSMutableArray *screens = [NSMutableArray array];
    for (Class class in @[[INKWelcomeViewController class], [INKUnlockViewController class],
            [INKCreateWalletViewController class], [INKImportMnemonicViewController class],
            [INKSetPassphraseViewController class], [INKMnemonicBackupViewController class],
            [INKExportViewKeyViewController class], [INKMainViewController class],
            [INKScanTransactionViewController class], [INKReviewTransactionViewController class],
            [INKBroadcastViewController class], [INKSyncMenuViewController class],
            [INKImportOutputsViewController class], [INKExportKeyImagesViewController class]]) {
        [screens addObject:[[class alloc] init]];
    }
    // The two screens that Settings makes itself
    INKSettingsViewController *settings = nil;
    for (int row = 0; row < 2; row++) {
        settings = [[INKSettingsViewController alloc] init];
        settings.walletAddress = @"4addr";
        UINavigationController *nav = [self navigationControllerWithRoot:settings];
        [self putInWindow:nav];
        UITableView *table = [self viewsIn:settings.view ofClass:[UITableView class]].firstObject;
        if (row == 0) {
            [table.delegate tableView:table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
        } else {
            [settings showReadOnlyMnemonic:@"abbey"];
        }
        XCTAssertTrue([self waitUntil:^BOOL{ return nav.topViewController != settings; }]);
        [self finishTransitionIn:nav];
        [screens addObject:nav.topViewController];
        nav.viewControllers = @[];
    }
    [screens addObject:settings];
    return screens;
}

// iOS 7 draws titles in 17-point Helvetica Neue Medium, and beside the arrow the
// title of the screen before, in 17-point Helvetica Neue from about 27 points on.
// A title that does not fit between that and the same space on the right is
// pushed off centre. Later systems drop the back title instead, so this cannot
// be seen in the simulator.
- (void)testEveryTitleFitsInTheCentreOnIOS7 {
    NSDictionary *titleFont = @{NSFontAttributeName: [UIFont fontWithName:@"HelveticaNeue-Medium" size:17.0]};
    NSDictionary *backFont = @{NSFontAttributeName: [UIFont fontWithName:@"HelveticaNeue" size:17.0]};
    NSMutableSet *titles = [NSMutableSet set];
    NSArray *screens = [self screens];
    for (UIViewController *screen in screens) {
        XCTAssertNotNil(screen.view);
        XCTAssertEqual(screen.navigationItem.rightBarButtonItems.count, (NSUInteger)0, @"%@", screen);
        XCTAssertNil(screen.navigationItem.titleView);
        if (screen.navigationItem.title.length > 0) [titles addObject:screen.navigationItem.title];
    }
    XCTAssertTrue([titles containsObject:@"Connect to Cake Wallet"] && [titles containsObject:@"Address"]);
    XCTAssertEqual(titles.count, (NSUInteger)14, @"%@", titles);

    for (UIViewController *previous in screens) {
        UINavigationController *nav = [self navigationControllerWithRoot:previous];
        [nav pushViewController:[[UIViewController alloc] init] animated:NO];
        UIBarButtonItem *back = previous.navigationItem.backBarButtonItem;
        CGFloat backEnd = 27.0 + [(back ? back.title : previous.title) sizeWithAttributes:backFont].width;
        // 44 points at the least, for the finger.
        CGFloat side = MAX(44.0, backEnd + 6.0);
        for (NSString *title in titles) {
            XCTAssertLessThanOrEqual([title sizeWithAttributes:titleFont].width, kWidth - side * 2.0,
                @"'%@' after '%@'", title, previous.title);
        }
        XCTAssertEqualObjects(back.title, @"", @"Only the arrow, after '%@'", previous.title);
        XCTAssertEqualObjects(back.accessibilityLabel, @"Back");
        nav.viewControllers = @[];
    }
}

/// What a finger on the arrow touches.
- (UIControl *)backButtonIn:(UINavigationController *)nav {
    UIView *view = [nav.navigationBar hitTest:CGPointMake(24.0, 22.0) withEvent:nil];
    while (view && ![view isKindOfClass:[UIControl class]]) view = view.superview;
    return (UIControl *)view;
}

- (void)testBackStillGoesBack {
    INKWelcomeViewController *welcome = [[INKWelcomeViewController alloc] init];
    UINavigationController *nav = [self navigationControllerWithRoot:welcome];
    [self putInWindow:nav];
    for (UIButton *button in [self viewsIn:welcome.view ofClass:[UIButton class]]) {
        if ([[button titleForState:UIControlStateNormal] isEqualToString:@"Import from Mnemonic"]) {
            [button sendActionsForControlEvents:UIControlEventTouchUpInside];
        }
    }
    [self finishTransitionIn:nav];
    XCTAssertTrue([nav.topViewController isKindOfClass:[INKImportMnemonicViewController class]]);
    UIControl *back = [self backButtonIn:nav];
    XCTAssertNotNil(back);
    [back sendActionsForControlEvents:UIControlEventTouchUpInside];
    XCTAssertTrue([self waitUntil:^BOOL{ return nav.topViewController == welcome; }]);
}

- (void)testTheAppsOwnBarHasTheArrowAndNoSwipe {
    INKAppDelegate *app = (INKAppDelegate *)[UIApplication sharedApplication].delegate;
    UINavigationController *nav = app.navigationController;
    UIViewController *top = nav.topViewController;
    [nav pushViewController:[[UIViewController alloc] init] animated:NO];
    XCTAssertEqualObjects(nav.navigationBar.backItem.backBarButtonItem.title, @"");
    XCTAssertFalse(nav.interactivePopGestureRecognizer.enabled);
    [nav popToViewController:top animated:NO];
}

#pragma mark - Set Passphrase

- (void)testSetPassphraseIsCentred {
    [self useTheFontsOfIOS7];
    [self show:[[INKSetPassphraseViewController alloc] init]];
    INKSetPassphraseViewController *vc = (INKSetPassphraseViewController *)self.vc;
    [vc showSaving:YES];

    UIActivityIndicatorView *spinner = [self viewsIn:vc.view ofClass:[UIActivityIndicatorView class]].firstObject;
    UILabel *saving = [self labelStarting:@"Saving"];
    CGRect group = CGRectUnion([self frameOnScreen:spinner],
        [saving convertRect:[saving textRectForBounds:saving.bounds limitedToNumberOfLines:1] toView:self.window]);
    XCTAssertFalse(CGRectIntersectsRect(spinner.frame, saving.frame));
    XCTAssertEqualWithAccuracy(CGRectGetMidX(group), kWidth / 2.0, 1.0);

    for (UIView *view in [self viewsIn:self.vc.view ofClass:[UIControl class]]) {
        if (view.superview == spinner.superview) {
            XCTAssertEqualWithAccuracy(CGRectGetMidX([self frameOnScreen:view]), kWidth / 2.0, 0.5);
        }
    }
    UIButton *button = self.importButton; // the only button here, too
    XCTAssertEqual(button.contentHorizontalAlignment, UIControlContentHorizontalAlignmentCenter);
    [button layoutIfNeeded];
    XCTAssertEqualWithAccuracy(CGRectGetMidX([self frameOnScreen:button.titleLabel]), kWidth / 2.0, 1.0);
}


#pragma mark - The pasteboard

// Every program on the phone can read it, and iOS keeps it when Inkan is gone.
- (void)testTheWordsCannotBeCopiedCutOrShared {
    UITextView *words = [self showImportScreen];
    UIPasteboard *pasteboard = [UIPasteboard generalPasteboard];
    pasteboard.string = @"something else";
    [self type:kSeed];
    words.selectedRange = NSMakeRange(0, 7);
    // The names with an underline are those of iOS 7's own menu.
    for (NSString *action in @[@"copy:", @"cut:", @"delete:", @"undo:", @"redo:", @"_share:", @"_define:", @"_promptForReplace:",
                               @"_addShortcut:", @"_accessibilitySpeak:", @"_accessibilitySpeakLanguageSelection:",
                               @"_transliterateChinese:", @"_showTextStyleOptions:", @"_translate:", @"_lookup:",
                               @"toggleBoldface:", @"somethingNew:"]) {
        XCTAssertFalse([words canPerformAction:NSSelectorFromString(action) withSender:nil], @"%@", action);
    }
    [words copy:nil];
    [words cut:nil];
    XCTAssertEqualObjects(words.text, kSeed);
    XCTAssertEqualObjects(pasteboard.string, @"something else");
    XCTAssertTrue([words canPerformAction:@selector(paste:) withSender:nil]);
    words.selectedRange = NSMakeRange(3, 0);
    XCTAssertTrue([words canPerformAction:@selector(selectAll:) withSender:nil]);
    XCTAssertTrue([words canPerformAction:@selector(select:) withSender:nil]);
    XCTAssertFalse([UIApplication sharedApplication].applicationSupportsShakeToEdit);
    XCTAssertEqualObjects([words valueForKeyPath:@"textDragInteraction.enabled"], @NO);
    pasteboard.items = @[];
}

- (void)testPastedWordsAreRemovedFromThePasteboard {
    UITextView *words = [self showImportScreen];
    UIPasteboard *pasteboard = [UIPasteboard generalPasteboard];
    pasteboard.string = kSeed;
    [words paste:nil];
    XCTAssertTrue([self waitUntil:^BOOL{ return words.text.length > 0; }]);
    XCTAssertEqualObjects(words.text, kSeed);
    XCTAssertEqual(words.selectedRange.location, kSeed.length);
    XCTAssertEqualObjects([self looks], @"GGGGGGGGGGGGGGGGGGGGGGGGG");
    XCTAssertEqual(pasteboard.items.count, (NSUInteger)0);
    XCTAssertNil(pasteboard.string);
    [self type:@" more"];
    XCTAssertTrue([words.text hasSuffix:@"northern more"]);
}

// Newer versions of iOS read the pasteboard after paste: has returned. The user may
// leave before that.
- (void)testLeavingBeforePastedTextArrivesEmptiesThePasteboardToo {
    UITextView *words = [self showImportScreen];
    UIPasteboard *pasteboard = [UIPasteboard generalPasteboard];
    Method method = class_getInstanceMethod([UITextView class], @selector(paste:));
    IMP original = method_setImplementation(method, imp_implementationWithBlock(^(id me, id sender) { (void)me; (void)sender; }));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];
    pasteboard.string = kSeed;
    [self.vc viewWillDisappear:NO];
    XCTAssertEqualObjects(pasteboard.string, kSeed, @"Nothing was pasted here, so it is not ours to empty");
    [words paste:nil];
    XCTAssertEqualObjects(words.text, @"", @"Precondition");
    XCTAssertEqualObjects(pasteboard.string, kSeed, @"Precondition");
    [self.vc viewWillDisappear:NO];
    XCTAssertEqual(pasteboard.items.count, (NSUInteger)0);
}

@end
