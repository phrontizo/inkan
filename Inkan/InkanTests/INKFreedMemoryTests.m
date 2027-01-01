#import <XCTest/XCTest.h>
#import <CommonCrypto/CommonCrypto.h>
#import "INKFreedMemory.h"
#import "INKBruteForceGuard.h"
#import "INKOldFormat.h"
#import "INKSecureStorage.h"
#import "INKSecurityUtils.h"
#import "INKWalletStore.h"
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "INKAppDelegate.h"
#import "INKCreateWalletViewController.h"
#import "INKExportViewKeyViewController.h"
#import "INKImportMnemonicViewController.h"
#import "INKMainViewController.h"
#import "INKMnemonicBackupViewController.h"
#import "INKSeedWords.h"
#import "INKSettingsViewController.h"
#import "INKUnlockViewController.h"
#import "INKWallet.h"
#endif

@interface INKWalletStore (FreedMemoryTests)
+ (NSString *)cachePassphraseFrom:(NSString *)passphrase;
@end

/// The seed, the keys and the passphrases while the app works with them: no block of
/// memory that the app has made is given back with one of them in it.
@interface INKFreedMemoryTests : XCTestCase
@property (nonatomic, copy) NSString *directory;
@end

static NSString *const kOther = @"quite another one";

@implementation INKFreedMemoryTests

- (void)setUp {
    [super setUp];
    self.directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"test_freed_memory_" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
}

- (void)tearDown {
    [[[INKWalletStore alloc] initWithDirectory:self.directory] wipe];
    [[NSFileManager defaultManager] removeItemAtPath:self.directory error:nil];
    [super tearDown];
}

- (NSArray *)secrets {
    return @[kINKFileSeed, kINKFileViewKey, kINKFileSpendKey, kINKFilePassphrase, kOther];
}

- (INKWalletStore *)storeWithWallet:(NSData *)wallet keys:(NSData *)keys {
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:self.directory];
    NSString *path = [self.directory stringByAppendingPathComponent:@"wallet.enc"];
    XCTAssertTrue([wallet writeToFile:path atomically:YES]);
    path = [self.directory stringByAppendingPathComponent:@"keys.enc"];
    XCTAssertTrue([keys writeToFile:path atomically:YES]);
    return store;
}

- (BOOL)saveIn:(INKWalletStore *)store with:(NSString *)passphrase {
    return [store saveMnemonic:kINKFileSeed address:kINKFileAddress viewKey:kINKFileViewKey spendKey:kINKFileSpendKey
                 restoreHeight:3123456 withPassphrase:passphrase];
}

#pragma mark - The watch itself

- (void)testTheWatchSeesASecretInABlockThatIsGivenBack {
    const char *seed = kINKFileSeed.UTF8String;
    size_t length = strlen(seed);
    NSDictionary *ways = @{
        @"data": ^{ (void)[kINKFileSeed dataUsingEncoding:NSUTF8StringEncoding]; },
        @"16 bits": ^{ (void)[kINKFileSeed dataUsingEncoding:NSUTF16LittleEndianStringEncoding]; },
        @"one word": ^{ free(strdup("northern")); },
        @"another thread": ^{
            dispatch_sync(dispatch_get_global_queue(0, 0), ^{ free(strdup(seed)); });
        },
        @"moved": ^{
            char *block = strdup(seed), *other = malloc(length);
            block = realloc(block, 1 << 20);
            free(other);
            memset(block, 0, length + 1);
            free(block);
        },
    };
    for (NSString *way in ways) {
        XCTAssertEqual(INKFreedWith([self secrets], ways[way]).count, (NSUInteger)1, @"%@", way);
    }
    XCTAssertEqualObjects(INKFreedWith([self secrets], ^{
        char *block = strdup(seed);
        INKZeroCString(block);
        free(block);
        free(strdup("norther"));
    }), @[]);
}

// New memory can hold what somebody left there before the watch began. Whoever gets it
// next is not to blame. The system clears only small blocks when they are given back.
- (void)testTheWatchBlamesNobodyForWhatWasInTheMemoryBefore {
    enum { kBlocks = 200, kSize = 4096 };
    static char *blocks[kBlocks];
    const char *seed = kINKFileSeed.UTF8String;
    for (int i = 0; i < kBlocks; i++) {
        blocks[i] = calloc(1, kSize);
        strlcpy(blocks[i] + kSize / 2, seed, kSize / 2);
    }
    // Every other one, so that the system keeps the memory between them.
    for (int i = 0; i < kBlocks; i += 2) free(blocks[i]);
    XCTAssertEqualObjects(INKFreedWith([self secrets], ^{
        for (int i = 0; i < kBlocks; i += 2) {
            blocks[i] = malloc(kSize);
            blocks[i][0] = 'a';
        }
        for (int i = 0; i < kBlocks; i += 2) free(blocks[i]);
    }), @[]);
    for (int i = 1; i < kBlocks; i += 2) {
        INKZeroBytes(blocks[i], kSize);
        free(blocks[i]);
    }
}

#pragma mark - The wallet files

- (void)testASaveLeavesNoSecretInFreedMemory {
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:self.directory];
    XCTAssertEqualObjects(INKFreedWith([self secrets], ^{
        XCTAssertTrue([store saveNewMnemonic:kINKFileSeed address:kINKFileAddress viewKey:kINKFileViewKey
            spendKey:kINKFileSpendKey restoreHeight:3123456 backedUp:YES withPassphrase:kINKFilePassphrase]);
    }), @[]);
    XCTAssertEqualObjects(INKFreedWith([self secrets], ^{ XCTAssertTrue([self saveIn:store with:kOther]); }), @[]);
    XCTAssertEqualObjects([store loadMnemonicWithPassphrase:kOther], kINKFileSeed);
    NSDictionary *keys = [store loadCachedKeysWithPassphrase:kOther];
    XCTAssertEqualObjects(keys, (@{@"address": kINKFileAddress, @"viewKey": kINKFileViewKey,
                                   @"spendKey": kINKFileSpendKey, INKRestoreHeightKey: @3123456}));
}

- (void)testOpeningAWalletLeavesNoSecretInFreedMemory {
    NSDictionary *files = @{
        @"installed": @[kINKInstalledWalletFile, kINKInstalledKeysFile],
        @"present": @[kINKV3WalletFile, kINKV3KeysFile],
        @"older": @[kINKOldWalletFile, kINKOldKeysFile],
        @"not a pair": @[kINKV3WalletFile, kINKInstalledKeysFile],
    };
    NSArray *secrets = [[self secrets] arrayByAddingObject:[INKWalletStore cachePassphraseFrom:kINKFilePassphrase]];
    for (NSString *name in files) {
        INKWalletStore *store = [self storeWithWallet:INKDataFromHex(files[name][0]) keys:INKDataFromHex(files[name][1])];
        INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:[store guardPath]];
        for (NSString *passphrase in @[kINKFilePassphrase, kOther]) {
            BOOL right = passphrase == kINKFilePassphrase;
            XCTAssertEqualObjects(INKFreedWith(secrets, ^{
                NSMutableString *seed = nil;
                NSDictionary *keys = nil;
                INKPassphraseVerdict verdict = [store checkPassphrase:passphrase countedBy:guard mnemonic:&seed
                                                                 keys:&keys keysUnreadable:NULL];
                XCTAssertEqual(verdict, right ? INKPassphraseCorrect : INKPassphraseWrong);
                XCTAssertEqual([seed isEqualToString:kINKFileSeed], right);
                XCTAssertEqual([keys[@"spendKey"] isEqualToString:kINKFileSpendKey], right && ![name hasPrefix:@"not"]);
                INKZeroString(seed);
                [INKWalletStore eraseKeys:keys];
            }), @[], @"%@, %@", name, passphrase);
        }
        [guard reset];
        XCTAssertEqualObjects(INKFreedWith(secrets, ^{
            NSString *seed = [store loadMnemonicWithPassphrase:kINKFilePassphrase];
            NSDictionary *keys = [store loadCachedKeysWithPassphrase:kINKFilePassphrase];
            XCTAssertTrue([seed isEqualToString:kINKFileSeed]);
            XCTAssertTrue([keys[@"viewKey"] isEqualToString:kINKFileViewKey]);
            INKZeroString(seed);
            [INKWalletStore eraseKeys:keys];
        }), @[], @"%@", name);
    }
}

#if TARGET_OS_IPHONE

#pragma mark - The wallet

- (void)testAWalletLeavesNoSecretInFreedMemory {
    NSArray *lines = INKFreedWith([self secrets], ^{
        NSMutableString *seed = nil, *viewKey = nil, *spendKey = nil;
        INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:kINKFileSeed password:@""];
        seed = wallet.mnemonic;
        viewKey = wallet.secretViewKey;
        spendKey = wallet.secretSpendKey;
        [wallet close];
        XCTAssertTrue([seed isEqualToString:kINKFileSeed]);
        XCTAssertTrue([viewKey isEqualToString:kINKFileViewKey]);
        XCTAssertTrue([spendKey isEqualToString:kINKFileSpendKey]);
        wallet = [[INKWallet alloc] initFromKeys:kINKFileAddress viewKey:viewKey spendKey:spendKey];
        XCTAssertTrue([wallet.primaryAddress isEqualToString:kINKFileAddress]);
        [wallet close];
        for (NSString *secret in @[seed, viewKey, spendKey]) INKZeroString(secret);
    });
    XCTAssertEqualObjects(lines, @[]);
}

#pragma mark - The screens

- (NSArray *)viewsIn:(UIView *)view of:(Class)class {
    NSMutableArray *found = [NSMutableArray array];
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:class]) [found addObject:sub];
        [found addObjectsFromArray:[self viewsIn:sub of:class]];
    }
    return found;
}

- (void)tap:(NSString *)title in:(UIViewController *)vc {
    for (UIButton *button in [self viewsIn:vc.view of:[UIButton class]]) {
        if ([[button titleForState:UIControlStateNormal] isEqualToString:title]) {
            [button sendActionsForControlEvents:UIControlEventTouchUpInside];
            return;
        }
    }
    XCTFail(@"No button %@", title);
}

- (BOOL)waitUntil:(BOOL (^)(void))condition {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:60.0];
    while (!condition() && deadline.timeIntervalSinceNow > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    return condition();
}

- (BOOL)waitIn:(UINavigationController *)nav for:(Class)class {
    BOOL there = [self waitUntil:^BOOL{ return [nav.topViewController isKindOfClass:class]; }];
    XCTAssertTrue(there, @"%@ instead of %@", nav.topViewController, class);
    return there && nav.topViewController.view;
}

/// A store for the app until the test ends.
- (INKWalletStore *)storeOfTheApp {
    INKAppDelegate *app = (INKAppDelegate *)[UIApplication sharedApplication].delegate;
    INKWalletStore *original = app.walletStore;
    app.walletStore = [[INKWalletStore alloc] initWithDirectory:self.directory];
    [self addTeardownBlock:^{ app.walletStore = original; }];
    return app.walletStore;
}

/// Makes the app's new wallets ones with the published seed until the test ends.
- (void)giveNewWalletsTheTestSeed {
    Method method = class_getInstanceMethod([INKWallet class], @selector(initNewWalletWithPassword:));
    IMP original = method_setImplementation(method, imp_implementationWithBlock(
        ^id(__attribute__((ns_consumed)) INKWallet *me, NSString *password) __attribute__((ns_returns_retained)) {
            return [me initFromMnemonic:kINKFileSeed password:password];
        }));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];
}

/// Another test may leave such a view to be released during one of these.
- (void)testTheWatchLeavesOutWhatUIKitKeepsOfAText {
    XCTAssertEqualObjects(INKFreedWith([self secrets], ^{
        UITextView *words = [[UITextView alloc] init];
        words.text = kINKFileSeed;
        (void)[words.tokenizer rangeEnclosingPosition:words.beginningOfDocument withGranularity:UITextGranularityWord
                                          inDirection:(UITextDirection)UITextStorageDirectionForward];
    }), @[]);
}

- (void)testMakingAWalletLeavesNoSecretInFreedMemory {
    [self giveNewWalletsTheTestSeed];
    for (NSNumber *importing in @[@YES, @NO]) {
        INKWalletStore *store = [self storeOfTheApp];
        NSArray *lines = INKFreedWith([self secrets], ^{
            UIViewController *first = importing.boolValue ? [[INKImportMnemonicViewController alloc] init]
                                                          : [[INKCreateWalletViewController alloc] init];
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:first];
            if (importing.boolValue) {
                for (UITextView *words in [self viewsIn:first.view of:[UITextView class]]) words.text = kINKFileSeed;
                for (UITextField *height in [self viewsIn:first.view of:[UITextField class]]) height.text = @"3123456";
                [self tap:@"Import" in:first];
            } else {
                [first viewDidAppear:NO];
            }
            if (![self waitIn:nav for:NSClassFromString(@"INKSetPassphraseViewController")]) return;
            [first viewWillDisappear:NO];
            UIViewController *set = nav.topViewController;
            for (UITextField *field in [self viewsIn:set.view of:[UITextField class]]) field.text = kINKFilePassphrase;
            [self tap:@"Set Passphrase" in:set];
            if (importing.boolValue) {
                (void)[self waitIn:nav for:[INKUnlockViewController class]];
                return;
            }
            if (![self waitIn:nav for:[INKMnemonicBackupViewController class]]) return;
            [self tap:@"I've Written It Down" in:nav.topViewController];
            if (![self waitIn:nav for:[INKExportViewKeyViewController class]]) return;
            XCTAssertTrue([self waitUntil:^BOOL{
                return [self viewsIn:nav.topViewController.view of:[UIButton class]].count > 0;
            }]);
        });
        XCTAssertTrue([[store loadMnemonicWithPassphrase:kINKFilePassphrase] isEqualToString:kINKFileSeed]);
        XCTAssertEqualObjects(lines, @[], @"importing: %@", importing);
        XCTAssertTrue([store wipe]);
    }
}

- (void)testTheWordsOfASeed {
    NSArray *expected = @[@"one", @"caf\u00e9", @"three"];
    for (NSString *text in @[@"one caf\u00e9 three", @"  one\n\ncaf\u00e9\t three \n", @"one\u00a0caf\u00e9\u2028three"]) {
        NSUInteger count = 0;
        XCTAssertEqualObjects(INKSeedWithSingleSpaces(text, &count), @"one caf\u00e9 three");
        XCTAssertEqual(count, (NSUInteger)3);
        XCTAssertEqualObjects(INKWordsOfSeed(text), expected);
    }
    for (NSString *text in @[@"", @" \n ", [NSNull null]]) {
        NSUInteger count = 7;
        NSString *given = [text isKindOfClass:[NSString class]] ? text : nil;
        XCTAssertEqualObjects(INKSeedWithSingleSpaces(given, &count), @"");
        XCTAssertEqual(count, (NSUInteger)0);
        XCTAssertEqualObjects(INKWordsOfSeed(given), @[]);
    }
    XCTAssertEqualObjects(INKFreedWith([self secrets], ^{
        NSUInteger count = 0;
        INKZeroString(INKSeedWithSingleSpaces(kINKFileSeed, &count));
        for (NSString *word in INKWordsOfSeed(kINKFileSeed)) INKZeroString(word);
        XCTAssertEqual(count, (NSUInteger)25);
    }), @[]);
}

/// UIKit makes its own copy of a word that a label is given. The one from the app must not
/// stay. The watch does not see words this short: the simulator keeps them in pointers.
- (void)testTheBackupScreenOverwritesTheWordsItGaveToTheLabels {
    NSMutableArray *given = [NSMutableArray array];
    Method method = class_getInstanceMethod([UILabel class], @selector(setText:));
    void (*original)(id, SEL, NSString *) = (void (*)(id, SEL, NSString *))method_getImplementation(method);
    IMP watching = imp_implementationWithBlock(^(UILabel *label, NSString *text) {
        if (text) [given addObject:text];
        original(label, @selector(setText:), text);
    });
    method_setImplementation(method, watching);
    [self addTeardownBlock:^{ method_setImplementation(method, (IMP)original); }];
    INKMnemonicBackupViewController *backup = [[INKMnemonicBackupViewController alloc] init];
    backup.mnemonic = [kINKFileSeed mutableCopy];
    NSMutableArray *shown = [NSMutableArray array];
    for (UILabel *label in [self viewsIn:backup.view of:[UILabel class]]) [shown addObject:label.text ?: @""];
    for (NSString *word in [kINKFileSeed componentsSeparatedByString:@" "]) {
        XCTAssertTrue([shown containsObject:word], @"%@", word);
        XCTAssertFalse([given containsObject:word], @"%@", word);
    }
}

- (void)testAnUnlockLeavesNoSecretInFreedMemory {
    // The second is saved again in the present format.
    for (NSArray *files in @[@[kINKInstalledWalletFile, kINKInstalledKeysFile], @[kINKOldWalletFile, kINKOldKeysFile]]) {
        INKWalletStore *store = [self storeOfTheApp];
        (void)[self storeWithWallet:INKDataFromHex(files[0]) keys:INKDataFromHex(files[1])];
        NSArray *lines = INKFreedWith([self secrets], ^{
            INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:unlock];
            [[self viewsIn:unlock.view of:[UITextField class]].firstObject setText:kINKFilePassphrase];
            [self tap:@"Unlock" in:unlock];
            if ([self waitIn:nav for:[INKMainViewController class]]) {
                [[(INKMainViewController *)nav.topViewController wallet] close];
            }
        });
        XCTAssertFalse([store needsSavingAgain]);
        XCTAssertEqualObjects(lines, @[]);
        XCTAssertTrue([store wipe]);
    }
}

- (void)testSettingsLeavesNoSecretInFreedMemory {
    INKWalletStore *store = [self storeOfTheApp];
    XCTAssertTrue([self saveIn:store with:kINKFilePassphrase]);
    Method show = class_getInstanceMethod([UIAlertView class], @selector(show));
    IMP original = method_setImplementation(show, imp_implementationWithBlock(^(UIAlertView *alert) { (void)alert; }));
    [self addTeardownBlock:^{ method_setImplementation(show, original); }];
    NSArray *lines = INKFreedWith([self secrets], ^{
        INKSettingsViewController *settings = [[INKSettingsViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settings];
        XCTAssertNotNil(settings.view);
        // The answers to the questions, by the tags of these.
        for (NSArray *answer in @[@[@100, kINKFilePassphrase], @[@200, kINKFilePassphrase], @[@201, kOther], @[@202, kOther]]) {
            UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"" message:@"" delegate:settings
                cancelButtonTitle:@"Cancel" otherButtonTitles:@"Next", nil];
            alert.alertViewStyle = UIAlertViewStyleSecureTextInput;
            alert.tag = [answer[0] integerValue];
            [[alert textFieldAtIndex:0] setText:answer[1]];
            [(id<UIAlertViewDelegate>)settings alertView:alert clickedButtonAtIndex:1];
            XCTAssertTrue([self waitUntil:^BOOL{ return [settings valueForKey:@"loadingOverlay"] == nil; }]);
            if ([answer[0] integerValue] == 100) {
                XCTAssertEqual(nav.viewControllers.count, (NSUInteger)2);
                [settings viewDidAppear:NO];
                [nav popToRootViewControllerAnimated:NO];
            }
        }
    });
    XCTAssertTrue([[store loadMnemonicWithPassphrase:kOther] isEqualToString:kINKFileSeed]);
    XCTAssertEqualObjects(lines, @[]);
}

#endif

@end
