// INKGoldenVectorTests.m
// Generates and verifies Inkan protocol golden test vectors.
// Run on iOS Simulator to capture UR format for each message type.
// Each run also saves them in InkanTests/Fixtures, which is not committed. Nothing
// reads those files.

#import <XCTest/XCTest.h>
#import <CoreImage/CoreImage.h>
#import <UIKit/UIKit.h>
#import "INKExportViewKeyViewController.h"
#import "INKWallet.h"
// monero_c's header declares its no-argument functions as f() rather than
// f(void); silence -Wstrict-prototypes for that header alone.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wstrict-prototypes"
#include "monero_wallet2_api_c.h"
#pragma clang diagnostic pop

// Stringify the SOURCE_ROOT preprocessor define into an NSString
#define _INK_STR(x) #x
#define _INK_XSTR(x) _INK_STR(x)

@interface INKGoldenVectorTests : XCTestCase
@property (nonatomic, assign) void *wm;
@end

// Copies a string returned by monero_c and releases monero_c's copy.
static NSString *INKTest_takeString(const char *cstr) {
    if (!cstr) return nil;
    NSString *result = [NSString stringWithUTF8String:cstr];
    MONERO_free((void *)cstr);
    return result;
}

@implementation INKGoldenVectorTests

- (void)setUp {
    self.wm = MONERO_WalletManagerFactory_getWalletManager();
    XCTAssertTrue(self.wm != NULL);
}

- (NSString *)tempPath {
    return [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
}

- (void)cleanupWalletAt:(NSString *)path {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *ext in @[@"", @".keys", @".address.txt"]) {
        [fm removeItemAtPath:[path stringByAppendingString:ext] error:nil];
    }
}

- (NSString *)fixturesPath {
    NSString *srcRoot = @_INK_XSTR(SOURCE_ROOT);
    NSString *path = [srcRoot stringByAppendingPathComponent:@"InkanTests/Fixtures"];
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return path;
}

// Create a fresh wallet and return its mnemonic, address, viewKey, spendKey.
// monero_c generates a random 25-word Monero seed each time.
- (NSDictionary *)createFreshWalletKeys {
    NSString *path = [self tempPath];
    void *wallet = MONERO_WalletManager_createWallet(
        self.wm, [path UTF8String], "test", "English", 0);
    if (!wallet || MONERO_Wallet_status(wallet) != 0) return nil;

    NSDictionary *keys = @{
        @"mnemonic": INKTest_takeString(MONERO_Wallet_seed(wallet, "")),
        @"primaryAddress": INKTest_takeString(MONERO_Wallet_address(wallet, 0, 0)),
        @"secretViewKey": INKTest_takeString(MONERO_Wallet_secretViewKey(wallet)),
        @"secretSpendKey": INKTest_takeString(MONERO_Wallet_secretSpendKey(wallet)),
        @"path": path,
    };
    MONERO_WalletManager_closeWallet(self.wm, wallet, false);
    return keys;
}

#pragma mark - Golden vector: wallet key format verification

- (void)testGoldenKeys {
    NSDictionary *keys = [self createFreshWalletKeys];
    XCTAssertNotNil(keys, @"Wallet creation failed");

    NSString *address = keys[@"primaryAddress"];
    NSString *viewKey = keys[@"secretViewKey"];
    NSString *spendKey = keys[@"secretSpendKey"];
    NSString *mnemonic = keys[@"mnemonic"];

    // Verify key format
    XCTAssertEqual(address.length, 95, @"Monero mainnet address is 95 chars");
    XCTAssertEqual(viewKey.length, 64, @"View key is 64 hex chars");
    XCTAssertEqual(spendKey.length, 64, @"Spend key is 64 hex chars");

    // Verify mnemonic is a 25-word Monero seed
    NSArray *words = [mnemonic componentsSeparatedByString:@" "];
    XCTAssertEqual(words.count, 25, @"A Monero seed is 25 words");

    // Verify address starts with '4' (mainnet)
    XCTAssertTrue([address hasPrefix:@"4"], @"Mainnet address starts with 4");

    NSLog(@"=== GOLDEN KEYS ===");
    NSLog(@"Address: %@", address);

    // Save keys fixture
    NSDictionary *fixture = @{
        @"mnemonic": mnemonic,
        @"primaryAddress": address,
        @"secretViewKey": viewKey,
        @"secretSpendKey": spendKey,
    };
    NSData *json = [NSJSONSerialization dataWithJSONObject:fixture
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:nil];
    NSString *fixturePath = [[self fixturesPath]
        stringByAppendingPathComponent:@"golden_keys.json"];
    [json writeToFile:fixturePath atomically:YES];

    [self cleanupWalletAt:keys[@"path"]];
}

#pragma mark - Golden vector: connect QR (view key export, Cupcake format)

- (void)testGoldenCupcakeConnect {
    NSDictionary *keys = [self createFreshWalletKeys];
    XCTAssertNotNil(keys);

    NSString *address = keys[@"primaryAddress"];
    NSString *viewKey = keys[@"secretViewKey"];

    // Render the real export screen and read the QR code back out of its image.
    INKExportViewKeyViewController *vc = [[INKExportViewKeyViewController alloc] init];
    vc.wallet = [[INKWallet alloc] initFromMnemonic:keys[@"mnemonic"] password:@""];
    vc.restoreHeight = 3123456;

    // The screen reads the keys on a thread of its own, then draws the code.
    UIImage *qrImage = nil;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:vc.view];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
    while (!qrImage && [deadline timeIntervalSinceNow] > 0) {
        if (stack.count == 0) {
            [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode
                                  beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            [stack addObject:vc.view];
        }
        UIView *v = [stack lastObject];
        [stack removeLastObject];
        if ([v isKindOfClass:[UIImageView class]]) {
            qrImage = ((UIImageView *)v).image;
        }
        [stack addObjectsFromArray:v.subviews];
    }
    XCTAssertNotNil(qrImage, @"Export screen should render a QR image");

    CIDetector *detector = [CIDetector detectorOfType:CIDetectorTypeQRCode
                                              context:nil
                                              options:@{CIDetectorAccuracy: CIDetectorAccuracyHigh}];
    CIImage *ciImage = qrImage.CIImage ?: [CIImage imageWithCGImage:qrImage.CGImage];
    NSArray *features = [detector featuresInImage:ciImage];
    XCTAssertEqual(features.count, (NSUInteger)1, @"Should decode exactly one QR code");
    NSString *qrContent = [(CIQRCodeFeature *)features.firstObject messageString];
    XCTAssertNotNil(qrContent);

    NSData *json = [qrContent dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
    XCTAssertTrue([payload isKindOfClass:[NSDictionary class]]);

    NSSet *expectedKeys = [NSSet setWithArray:
        @[@"label", @"version", @"primaryAddress", @"privateViewKey", @"restoreHeight"]];
    XCTAssertEqualObjects([NSSet setWithArray:payload.allKeys], expectedKeys);
    XCTAssertTrue([payload[@"version"] isKindOfClass:[NSNumber class]]);
    XCTAssertEqualObjects(payload[@"version"], @0);
    XCTAssertTrue([payload[@"restoreHeight"] isKindOfClass:[NSNumber class]]);
    XCTAssertEqualObjects(payload[@"restoreHeight"], @3123456);
    XCTAssertEqualObjects(payload[@"primaryAddress"], address);
    XCTAssertEqualObjects(payload[@"privateViewKey"], viewKey);

    NSRegularExpression *labelRe = [NSRegularExpression
        regularExpressionWithPattern:@"^Inkan_\\d{8}_\\d{4}$" options:0 error:nil];
    NSString *label = payload[@"label"];
    XCTAssertTrue([label isKindOfClass:[NSString class]] &&
                  [labelRe numberOfMatchesInString:label options:0
                                             range:NSMakeRange(0, label.length)] == 1,
                  @"Label should match Inkan_YYYYMMDD_HHmm");

    NSString *fixturePath = [[self fixturesPath]
        stringByAppendingPathComponent:@"golden_cupcake_connect.json"];
    [json writeToFile:fixturePath atomically:YES];

    [self cleanupWalletAt:keys[@"path"]];
}

#pragma mark - Golden vector: empty-output round-trip (ur:xmr-output + ur:xmr-keyimage)

/// Tests UR encoding/decoding round-trip with empty output and key-image arrays.
/// Neither wallet has synced with a daemon, so the exported arrays are empty ([]).
/// This deliberately covers the empty-array edge case: verifying that the UR
/// wrapper (ur:xmr-output / ur:xmr-keyimage) encodes, transmits, and decodes
/// correctly even when there is no payload data.
/// A separate test with real (non-empty) outputs would be needed to verify
/// data fidelity of the round-trip, but that requires a funded wallet and
/// daemon sync which is outside the scope of golden-vector unit tests.
- (void)testGoldenEmptyOutputRoundTrip {
    // Create full wallet (signer/cold side)
    NSString *coldPath = [self tempPath];
    void *cold = MONERO_WalletManager_createWallet(
        self.wm, [coldPath UTF8String], "test", "English", 0);
    XCTAssertTrue(cold != NULL && MONERO_Wallet_status(cold) == 0,
        @"Cold wallet: %@", INKTest_takeString(MONERO_Wallet_errorString(cold)));

    NSString *address = INKTest_takeString(MONERO_Wallet_address(cold, 0, 0));
    NSString *viewKey = INKTest_takeString(MONERO_Wallet_secretViewKey(cold));

    // Create view-only wallet (hot side): no spend key
    NSString *hotPath = [self tempPath];
    void *hot = MONERO_WalletManager_createWalletFromKeys(
        self.wm, [hotPath UTF8String], "test", "English", 0, 0,
        [address UTF8String], [viewKey UTF8String], "", 1);
    XCTAssertTrue(hot != NULL && MONERO_Wallet_status(hot) == 0,
        @"Hot wallet: %@", INKTest_takeString(MONERO_Wallet_errorString(hot)));

    // Step 1: Hot exports outputs (ur:xmr-output)
    NSString *outputsStr = INKTest_takeString(MONERO_Wallet_exportOutputsUR(hot, 200, true));
    XCTAssertTrue(outputsStr.length > 0, @"exportOutputsUR returned nothing: %@",
        INKTest_takeString(MONERO_Wallet_errorString(hot)));

    NSLog(@"=== GOLDEN ur:xmr-output (%lu bytes) ===",
        (unsigned long)outputsStr.length);

    // Verify UR format — output must contain ur:xmr-output
    NSString *lower = [outputsStr lowercaseString];
    XCTAssertTrue([lower rangeOfString:@"ur:xmr-output"].location != NSNotFound,
        @"Expected ur:xmr-output in output, got: %.80s", outputsStr.UTF8String);

    // Save fixture
    [outputsStr writeToFile:[[self fixturesPath]
        stringByAppendingPathComponent:@"golden_xmr_output.txt"]
        atomically:YES encoding:NSUTF8StringEncoding error:nil];

    // Step 2: Cold imports outputs
    BOOL imported = MONERO_Wallet_importOutputsUR(cold, [outputsStr UTF8String]);
    XCTAssertTrue(imported, @"importOutputsUR failed: %@",
        INKTest_takeString(MONERO_Wallet_errorString(cold)));

    // Step 3: Cold exports key images (ur:xmr-keyimage)
    NSString *kiStr = INKTest_takeString(MONERO_Wallet_exportKeyImagesUR(cold, 200, true));
    XCTAssertTrue(kiStr.length > 0, @"exportKeyImagesUR returned nothing: %@",
        INKTest_takeString(MONERO_Wallet_errorString(cold)));

    NSLog(@"=== GOLDEN ur:xmr-keyimage (%lu bytes) ===",
        (unsigned long)kiStr.length);

    // Verify UR format — output must contain ur:xmr-keyimage
    NSString *kiLower = [kiStr lowercaseString];
    XCTAssertTrue([kiLower rangeOfString:@"ur:xmr-keyimage"].location != NSNotFound,
        @"Expected ur:xmr-keyimage in output, got: %.80s", kiStr.UTF8String);

    // Save fixture
    [kiStr writeToFile:[[self fixturesPath]
        stringByAppendingPathComponent:@"golden_xmr_keyimage.txt"]
        atomically:YES encoding:NSUTF8StringEncoding error:nil];

    // Step 4: Verify round-trip by importing key images back. monero_c only
    // imports key images into a wallet that trusts its daemon (Cake Wallet
    // does this against its node); with no key images to check, no daemon
    // call is made.
    MONERO_Wallet_setTrustedDaemon(hot, true);
    BOOL kiImported = MONERO_Wallet_importKeyImagesUR(hot, [kiStr UTF8String]);
    XCTAssertTrue(kiImported, @"importKeyImagesUR failed: %@",
        INKTest_takeString(MONERO_Wallet_errorString(hot)));

    // Cleanup
    MONERO_WalletManager_closeWallet(self.wm, cold, false);
    MONERO_WalletManager_closeWallet(self.wm, hot, false);
    [self cleanupWalletAt:coldPath];
    [self cleanupWalletAt:hotPath];
}

#pragma mark - Golden vector: deterministic key derivation (issue 535)

/// Restores a published 25-word English Monero seed and checks the keys
/// against the values published with it, then checks that a second,
/// independent restore gives the same address.
///
/// Vector: the Language::English entry of test_original_seed in the monero-seed
/// crate's tests (monero-oxide; formerly wallet/seed/src/tests.rs in
/// monero-oxide/monero-oxide, now in monero-oxide/monero-wallet-util):
/// https://github.com/monero-oxide/monero-wallet-util/blob/011f90d73f79bd96cc29f524e3a55d2cf9a5d7b1/seed/src/tests.rs
/// (fetched 2026-12-29 at commit 011f90d73f79bd96cc29f524e3a55d2cf9a5d7b1;
/// the file last changed in 420570cf6dfa9c1cd1c6c8230eb6dbe9b8569a0f).
- (void)testDeterministicGoldenKeys {
    NSString *mnemonic = @"washing thirsty occur lectures tuesday fainted toxic adapt "
        @"abnormal memoir nylon mostly building shrugged online ember northern "
        @"ruby woes dauntless boil family illness inroads northern";
    NSString *expectedSpendKey =
        @"c0af65c0dd837e666b9d0dfed62745f4df35aed7ea619b2798a709f0fe545403";
    NSString *expectedViewKey =
        @"513ba91c538a5a9069e0094de90e927c0cd147fa10428ce3ac1afd49f63e3b01";

    // --- First restoration ---
    NSString *path1 = [self tempPath];
    void *wallet1 = MONERO_WalletManager_recoveryWallet(
        self.wm, [path1 UTF8String], "test",
        [mnemonic UTF8String], 0, 0, 1, "");
    XCTAssertTrue(wallet1 != NULL && MONERO_Wallet_status(wallet1) == 0,
        @"First restore failed: %@", INKTest_takeString(MONERO_Wallet_errorString(wallet1)));

    NSString *address1 = INKTest_takeString(MONERO_Wallet_address(wallet1, 0, 0));
    NSString *viewKey1 = INKTest_takeString(MONERO_Wallet_secretViewKey(wallet1));
    NSString *spendKey1 = INKTest_takeString(MONERO_Wallet_secretSpendKey(wallet1));
    NSString *seed1 = INKTest_takeString(MONERO_Wallet_seed(wallet1, ""));

    MONERO_WalletManager_closeWallet(self.wm, wallet1, false);

    // --- Second restoration (independent wallet from the same mnemonic) ---
    NSString *path2 = [self tempPath];
    void *wallet2 = MONERO_WalletManager_recoveryWallet(
        self.wm, [path2 UTF8String], "test",
        [mnemonic UTF8String], 0, 0, 1, "");
    XCTAssertTrue(wallet2 != NULL && MONERO_Wallet_status(wallet2) == 0,
        @"Second restore failed: %@", INKTest_takeString(MONERO_Wallet_errorString(wallet2)));

    NSString *address2 = INKTest_takeString(MONERO_Wallet_address(wallet2, 0, 0));

    MONERO_WalletManager_closeWallet(self.wm, wallet2, false);

    // --- The published keys ---
    XCTAssertEqualObjects(spendKey1, expectedSpendKey, @"Spend key must match the vector");
    XCTAssertEqualObjects(viewKey1, expectedViewKey, @"View key must match the vector");

    // --- Determinism and format ---
    XCTAssertEqualObjects(address1, address2, @"Address must be deterministic");
    XCTAssertEqual(address1.length, 95, @"Monero mainnet address is 95 chars");
    XCTAssertTrue([address1 hasPrefix:@"4"], @"Mainnet address starts with 4");
    XCTAssertEqualObjects(seed1, mnemonic, @"Mnemonic must survive round-trip");

    NSLog(@"=== DETERMINISTIC GOLDEN KEYS ===");
    NSLog(@"Address:   %@", address1);

    // Save deterministic fixture
    NSDictionary *fixture = @{
        @"mnemonic": mnemonic,
        @"primaryAddress": address1,
        @"secretViewKey": viewKey1,
        @"secretSpendKey": spendKey1,
    };
    NSData *json = [NSJSONSerialization dataWithJSONObject:fixture
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:nil];
    NSString *fixturePath = [[self fixturesPath]
        stringByAppendingPathComponent:@"golden_deterministic_keys.json"];
    [json writeToFile:fixturePath atomically:YES];

    [self cleanupWalletAt:path1];
    [self cleanupWalletAt:path2];
}

#pragma mark - Golden vector: signed transaction format verification

- (void)testGoldenTransactionURFormat {
    // This test verifies the API handles invalid input gracefully. Real unsigned
    // transactions are in INKUnsignedTxFixtures.h, and INKUnsignedTxTests signs them.
    NSString *path = [self tempPath];
    void *wallet = MONERO_WalletManager_createWallet(
        self.wm, [path UTF8String], "test", "English", 0);
    XCTAssertTrue(wallet != NULL && MONERO_Wallet_status(wallet) == 0);

    // Attempt to load a bogus UR string — should fail gracefully (not crash)
    void *unsignedTx = MONERO_Wallet_loadUnsignedTxUR(wallet, "ur:xmr-txunsigned/invalid");
    XCTAssertTrue(unsignedTx == NULL || MONERO_UnsignedTransaction_status(unsignedTx) != 0,
        @"Bogus TX should be NULL or have non-zero status");
    MONERO_UnsignedTransaction_dispose(unsignedTx);

    MONERO_WalletManager_closeWallet(self.wm, wallet, false);
    [self cleanupWalletAt:path];
}

@end
