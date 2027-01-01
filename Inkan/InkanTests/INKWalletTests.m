#import <XCTest/XCTest.h>
#import <objc/runtime.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/event.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#import <UIKit/UIKit.h>
#import "INKWallet.h"
#import "INKHeldWallet.h"
#import "INKAppDelegate.h"
#import "INKUnsignedTxFixtures.h"
#import "INKOutputFixtures.h"
#import "INKOldFormat.h"
// monero_c's header declares its no-argument functions as f() rather than
// f(void); silence -Wstrict-prototypes for that header alone.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wstrict-prototypes"
#include "monero_wallet2_api_c.h"
#pragma clang diagnostic pop

// Expose private properties for testing
@interface INKWallet (Testing)
@property (nonatomic, assign) void *walletManagerPtr;
@property (nonatomic, assign) void *walletPtr;
+ (BOOL)isOwnDirectoryWithMode:(mode_t)mode owner:(uid_t)owner user:(uid_t)user;
+ (NSDictionary *)unsignedTransactionDetailsForTxCount:(uint64_t)txCount
                                             recipient:(NSString *(^)(void))recipient
                                                amount:(NSString *(^)(void))amount
                                                   fee:(NSString *(^)(void))fee
                                             paymentId:(NSString *(^)(void))paymentId
                                          confirmation:(NSString *(^)(void))confirmation
                                                 error:(NSString **)error;
@end

/// Notices every file that is created, renamed or removed in the app's
/// container, also one that is gone again before anyone could list it: the
/// kernel reports each change to a directory's entries.
@interface INKContainerWatch : NSObject
- (NSSet *)directoriesChangedSinceStart;
@end

@implementation INKContainerWatch {
    int _queue;
    NSMutableDictionary *_paths; // by file descriptor
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    // One descriptor for each directory; tests leave many behind.
    struct rlimit limit;
    if (getrlimit(RLIMIT_NOFILE, &limit) == 0 && limit.rlim_cur < 10240) {
        limit.rlim_cur = MIN((rlim_t)10240, limit.rlim_max);
        setrlimit(RLIMIT_NOFILE, &limit);
    }
    _queue = kqueue();
    _paths = [NSMutableDictionary dictionary];
    NSString *home = NSHomeDirectory();
    [self watch:home];
    NSDirectoryEnumerator *items = [[NSFileManager defaultManager] enumeratorAtPath:home];
    for (NSString *item in items) {
        if ([items.fileAttributes[NSFileType] isEqual:NSFileTypeDirectory]) {
            [self watch:[home stringByAppendingPathComponent:item]];
        }
    }
    return self;
}

- (void)watch:(NSString *)path {
    int fd = open([path fileSystemRepresentation], O_EVTONLY);
    // Another program may have removed it since it was listed, or closed it to us.
    if (fd < 0) {
        XCTAssertTrue(errno == ENOENT || errno == EACCES || errno == EPERM, @"%@: %s", path, strerror(errno));
        return;
    }
    struct kevent change;
    EV_SET(&change, fd, EVFILT_VNODE, EV_ADD | EV_CLEAR, NOTE_WRITE, 0, NULL);
    XCTAssertEqual(kevent(_queue, &change, 1, NULL, 0, NULL), 0, @"%@: %s", path, strerror(errno));
    _paths[@(fd)] = path;
}

- (NSSet *)directoriesChangedSinceStart {
    NSMutableSet *changed = [NSMutableSet set];
    struct kevent event;
    struct timespec now = {0, 0};
    while (kevent(_queue, NULL, 0, &event, 1, &now) == 1) {
        [changed addObject:_paths[@((int)event.ident)]];
    }
    return changed;
}

- (void)dealloc {
    for (NSNumber *fd in _paths) close(fd.intValue);
    close(_queue);
}

@end

@interface INKWalletTests : XCTestCase
@end

@implementation INKWalletTests

- (void)testCreateNewWalletGeneratesKeys {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet);
    XCTAssertNotNil(wallet.primaryAddress);
    XCTAssertTrue(wallet.primaryAddress.length > 90, @"Monero address should be 95 chars");
    XCTAssertNotNil(wallet.secretSpendKey);
    XCTAssertEqual(wallet.secretSpendKey.length, 64, @"Hex key is 64 chars");
    XCTAssertNotNil(wallet.secretViewKey);
    XCTAssertEqual(wallet.secretViewKey.length, 64);
    XCTAssertNotNil(wallet.publicSpendKey);
    XCTAssertNotNil(wallet.publicViewKey);
    [wallet close];
}

- (void)testCreateWalletGeneratesMnemonic {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    NSString *mnemonic = wallet.mnemonic;
    XCTAssertNotNil(mnemonic);
    NSArray *words = [mnemonic componentsSeparatedByString:@" "];
    XCTAssertEqual(words.count, 25, @"A Monero seed is 25 words");
    [wallet close];
}

- (void)testRestoreFromMnemonicProducesSameKeys {
    INKWallet *wallet1 = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    NSString *mnemonic = wallet1.mnemonic;
    NSString *address1 = wallet1.primaryAddress;
    NSString *spendKey1 = wallet1.secretSpendKey;
    NSString *viewKey1 = wallet1.secretViewKey;

    INKWallet *wallet2 = [[INKWallet alloc] initFromMnemonic:mnemonic password:@"test"];
    XCTAssertNotNil(wallet2);
    XCTAssertEqualObjects(wallet2.primaryAddress, address1);
    XCTAssertEqualObjects(wallet2.secretSpendKey, spendKey1);
    XCTAssertEqualObjects(wallet2.secretViewKey, viewKey1);
    [wallet1 close];
    [wallet2 close];
}

// The rest of what opening it takes is in INKWalletStoreTests.
- (void)testTheWalletOfTheInstalledBuildIsTheSameInMonero {
    INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:kINKFileSeed password:@""];
    XCTAssertEqualObjects(wallet.primaryAddress, kINKFileAddress);
    XCTAssertEqualObjects(wallet.secretViewKey, kINKFileViewKey);
    XCTAssertEqualObjects(wallet.secretSpendKey, kINKFileSpendKey);
    [wallet close];
}

// Otherwise monero_c asks a daemon for the height of the chain when it makes a new
// wallet. Only the empty address of that daemon kept it from connecting.
- (void)testEveryWalletIsOffline {
    INKWallet *created = [[INKWallet alloc] initNewWalletWithPassword:@""];
    INKWallet *restored = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    INKWallet *fromKeys = [[INKWallet alloc] initFromKeys:restored.primaryAddress
        viewKey:restored.secretViewKey spendKey:restored.secretSpendKey];
    for (INKWallet *wallet in @[created, restored, fromKeys]) {
        XCTAssertTrue(MONERO_Wallet_isOffline(wallet.walletPtr));
        XCTAssertNil([wallet lastError]);
        [wallet close];
    }
}

// monero_c reads every string it is given, so NULL crashes it.
- (void)testAMissingSeedOrKeyGivesNoWallet {
    NSString *some = @"abc";
    XCTAssertNil([[INKWallet alloc] initFromMnemonic:nil password:@""]);
    XCTAssertNil([[INKWallet alloc] initFromKeys:nil viewKey:some spendKey:some]);
    XCTAssertNil([[INKWallet alloc] initFromKeys:some viewKey:nil spendKey:some]);
    XCTAssertNil([[INKWallet alloc] initFromKeys:some viewKey:some spendKey:nil]);
}

- (void)testCloseZerosWalletPointer {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet.primaryAddress);
    [wallet close];
    XCTAssertNil(wallet.primaryAddress, @"After close, all key accessors should return nil");
}

- (void)testCloseFreesWalletManagerPtr {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet);
    // walletManagerPtr is set during init
    XCTAssertTrue(wallet.walletManagerPtr != NULL, @"walletManagerPtr should be non-NULL after init");

    [wallet close];

    XCTAssertTrue(wallet.walletManagerPtr == NULL,
                  @"walletManagerPtr must be NULL after close to avoid memory leak");
}

- (void)testDoubleCloseDoesNotCrash {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet);
    [wallet close];
    // Second close must not crash (double-free) — walletManagerPtr should be NULL
    XCTAssertNoThrow([wallet close], @"Double close must not crash");
    XCTAssertTrue(wallet.walletManagerPtr == NULL,
                  @"walletManagerPtr must remain NULL after double close");
}

- (void)testParseInvalidURReturnsNilAndSetsLastSignError {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet);

    // Pass a garbage UR string — there must be nothing to show
    NSDictionary *result = [wallet parseUnsignedTransactionUR:@"ur:xmr-txunsigned/not-valid-data"];
    XCTAssertNil(result, @"Parsing an invalid UR must return nil");

    // The error from the failed load must be captured in lastSignError
    NSString *err = wallet.lastSignError;
    XCTAssertNotNil(err, @"lastSignError must capture the transaction error");
    XCTAssertTrue(err.length > 0, @"Error message should not be empty");
    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:@{}], @"Nor anything to sign");

    [wallet close];
}

#pragma mark - Wrong-type and garbage QR input (Review focus 1)

// A scanned QR of the wrong UR type, or not a UR at all, must be rejected
// before it reaches wallet2.
- (void)testParseWrongTypeURReturnsNil {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet);

    NSDictionary *signedTx = [wallet parseUnsignedTransactionUR:
        @"ur:xmr-txsigned/1-1/lpadaxcsencylobemohsgmoyadhdeynteelblrcygldwvarflojtcywyjydmylgdsa"];
    XCTAssertNil(signedTx, @"A signed-transaction UR is not an unsigned transaction");
    XCTAssertEqualObjects(wallet.lastSignError, @"Not an unsigned transaction QR");

    NSDictionary *json = [wallet parseUnsignedTransactionUR:@"{\"inputs\":[]}"];
    XCTAssertNil(json, @"An Inkan-era JSON payload is not an unsigned transaction");
    XCTAssertEqualObjects(wallet.lastSignError, @"Not an unsigned transaction QR");

    [wallet close];
}

// Input of the right UR type whose body is not valid bytewords reaches
// monero_c, which must fail cleanly rather than crash.
- (void)testParseGarbageURReturnsNilAndSetsLastSignError {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet);

    NSDictionary *result = [wallet parseUnsignedTransactionUR:@"ur:xmr-txunsigned/1-1/zzzz"];
    XCTAssertNil(result, @"Parsing a garbage UR must return nil");
    XCTAssertTrue(wallet.lastSignError.length > 0,
        @"lastSignError must explain the failure, got %@", wallet.lastSignError);
    XCTAssertNil([wallet signLoadedUnsignedTransactionShownAs:@{}]);

    [wallet close];
}

#pragma mark - Unreadable transaction QR codes, given to monero_c directly

// These call monero_c's C functions, not INKWallet, because they cover the
// patches in Scripts/patches/. Each QR below is a complete, correctly
// checksummed UR; only its contents are not a transaction. {description: body}
+ (NSDictionary *)unreadableBodiesWithHeaderOnly:(NSString *)headerOnly {
    return @{
        @"a number, not a byte string": @"aetdaowslg",
        @"a byte string that ends early": @"fehsidhfgesfpy",
        @"text": @"feisihjzjzjlckihjevd",
        @"a transaction header with nothing after it": headerOnly,
    };
}

- (void)testUnreadableUnsignedTxURGivesAnErrorStatusAndCanBeDisposedOf {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet);

    NSDictionary *bodies = [INKWalletTests unreadableBodiesWithHeaderOnly:
        @"hfgtjljtihjpjlcxkpjtjkiniojtihiecxjykscxjkihjynyjkfrwl"];
    for (NSString *what in bodies) {
        NSString *ur = [@"ur:xmr-txunsigned/" stringByAppendingString:bodies[what]];
        void *tx = MONERO_Wallet_loadUnsignedTxUR(wallet.walletPtr, [ur UTF8String]);
        XCTAssertTrue(tx != NULL, @"%@", what);
        if (!tx) continue;

        XCTAssertEqual(MONERO_UnsignedTransaction_status(tx),
                       MONERO_UnsignedTransactionStatus_Error, @"%@", what);
        const char *error = MONERO_UnsignedTransaction_errorString(tx);
        XCTAssertTrue(strlen(error) > 0, @"%@", what);
        MONERO_free((void *)error);

        // No transaction was read, so both lists are empty.
        const char *amount = MONERO_UnsignedTransaction_amount(tx, ";");
        XCTAssertEqual(strcmp(amount, ""), 0, @"%@", what);
        MONERO_free((void *)amount);
        const char *fee = MONERO_UnsignedTransaction_fee(tx, ";");
        XCTAssertEqual(strcmp(fee, ""), 0, @"%@", what);
        MONERO_free((void *)fee);

        MONERO_UnsignedTransaction_dispose(tx);
    }

    [wallet close];
}

- (void)testDisposingOfNoUnsignedTxDoesNothing {
    MONERO_UnsignedTransaction_dispose(NULL);
}

- (void)testUnreadableSignedTxURIsNotSubmittedAndGivesAnErrorStatus {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet);

    NSDictionary *bodies = [INKWalletTests unreadableBodiesWithHeaderOnly:
        @"ghgtjljtihjpjlcxjkiniojtihiecxjykscxjkihjytyhsdehg"];
    for (NSString *what in bodies) {
        NSString *ur = [@"ur:xmr-txsigned/" stringByAppendingString:bodies[what]];
        XCTAssertFalse(MONERO_Wallet_submitTransactionUR(wallet.walletPtr, [ur UTF8String]), @"%@", what);
        XCTAssertNotEqual(MONERO_Wallet_status(wallet.walletPtr), 0, @"%@", what);
    }

    [wallet close];
}

#pragma mark - A wallet without a file, given to monero_c directly

// These cover the local patch that lets such a wallet open without a slow hash.

/// The least processor time that `work` takes in a few runs.
- (double)leastSecondsFor:(void (^)(void))work {
    double least = INFINITY;
    for (int i = 0; i < 6; i++) {
        struct timespec start, end;
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &start);
        work();
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &end);
        least = MIN(least, (double)(end.tv_sec - start.tv_sec) + (double)(end.tv_nsec - start.tv_nsec) / 1e9);
    }
    return least;
}

- (NSString *)unusedPath {
    return [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
}

// An export of outputs encrypts them with a key that takes one slow hash.
// Opening a wallet took three, and made 9,999 subaddresses.
- (void)testOpeningAWalletWithoutAFileTakesLessThanHalfASlowHash {
    INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    NSString *address = wallet.primaryAddress, *spendKey = wallet.secretSpendKey, *viewKey = wallet.secretViewKey;
    double oneHash = [self leastSecondsFor:^{ XCTAssertNotNil([wallet exportOutputsUR:130]); }];
    [wallet close];

    NSDictionary *openings = @{
        @"from the seed": ^{ return [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""]; },
        @"from the keys": ^{ return [[INKWallet alloc] initFromKeys:address viewKey:viewKey spendKey:spendKey]; },
        @"new": ^{ return [[INKWallet alloc] initNewWalletWithPassword:@""]; },
    };
    for (NSString *how in openings) {
        INKWallet *(^open)(void) = openings[how];
        double seconds = [self leastSecondsFor:^{
            INKWallet *opened = open();
            XCTAssertNotNil(opened);
            [opened close];
        }];
        XCTAssertLessThan(seconds, oneHash / 2, @"%@", how);
    }
}

// It has no key to encrypt a file with, whatever password it is given later.
- (void)testAWalletWithoutAFileCannotBeStored {
    INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    NSFileManager *files = [NSFileManager defaultManager];
    for (NSString *password in @[@"", @"another"]) {
        XCTAssertTrue(MONERO_Wallet_setPassword(wallet.walletPtr, [password UTF8String]));
        NSString *directory = [self unusedPath];
        NSString *inIt = [directory stringByAppendingPathComponent:@"wallet"];
        XCTAssertFalse(MONERO_Wallet_store(wallet.walletPtr, [inIt fileSystemRepresentation]));
        XCTAssertNotEqual(MONERO_Wallet_status(wallet.walletPtr), 0);
        XCTAssertTrue([[wallet lastError] rangeOfString:@"without a file"].length > 0, @"%@", [wallet lastError]);
        XCTAssertFalse([files fileExistsAtPath:directory], @"Not even the directory is made");

        NSString *path = [self unusedPath];
        XCTAssertFalse(MONERO_Wallet_store(wallet.walletPtr, [path fileSystemRepresentation]));
        for (NSString *suffix in @[@"", @".keys", @".new", @".address.txt"]) {
            XCTAssertFalse([files fileExistsAtPath:[path stringByAppendingString:suffix]], @"%@", suffix);
        }
    }
    NSDictionary *details = [wallet parseUnsignedTransactionUR:kINKSignableTxUR];
    XCTAssertNotNil([wallet signLoadedUnsignedTransactionShownAs:details], @"%@", wallet.lastSignError);
    [wallet close];
}

// Inkan makes none, but monero_c must treat it as it always did.
- (void)testAWalletWithAFileIsStoredAndOpensWithItsPassword {
    void *manager = MONERO_WalletManagerFactory_getWalletManager();
    NSString *path = [self unusedPath];
    const char *file = [path fileSystemRepresentation];
    void *wallet = MONERO_WalletManager_recoveryWallet(manager, file, "right", [kINKFixtureSeed UTF8String], 0, 0, 1, "");
    XCTAssertEqual(MONERO_Wallet_status(wallet), 0);
    XCTAssertTrue(MONERO_Wallet_importOutputsUR(wallet, [kINKOutput0_200UR UTF8String]), @"Its table is full from the start");
    XCTAssertTrue(MONERO_Wallet_store(wallet, ""));
    XCTAssertTrue(MONERO_Wallet_setPassword(wallet, "changed"));
    MONERO_WalletManager_closeWallet(manager, wallet, true);

    wallet = MONERO_WalletManager_openWallet(manager, file, "right", 0);
    XCTAssertNotEqual(MONERO_Wallet_status(wallet), 0, @"No longer its password");
    MONERO_WalletManager_closeWallet(manager, wallet, false);

    wallet = MONERO_WalletManager_openWallet(manager, file, "changed", 0);
    XCTAssertEqual(MONERO_Wallet_status(wallet), 0);
    XCTAssertEqual(MONERO_Wallet_balance(wallet, 0), 1000000000000ull);
    MONERO_WalletManager_closeWallet(manager, wallet, false);

    for (NSString *suffix in @[@"", @".keys", @".address.txt"]) {
        [[NSFileManager defaultManager] removeItemAtPath:[path stringByAppendingString:suffix] error:nil];
    }
}

// A failure to enlarge the table of subaddresses must not end the app, and must
// not pass for a success the next time.
- (void)testAFailureToEnlargeTheSubaddressTableGivesAnErrorStatus {
    INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    MONERO_Wallet_setSubaddressLookahead(wallet.walletPtr, 0, 200);
    XCTAssertNotEqual(MONERO_Wallet_status(wallet.walletPtr), 0);
    XCTAssertTrue([wallet lastError].length > 0);
    MONERO_Wallet_setSubaddressLookahead(wallet.walletPtr, 1, 200);
    XCTAssertEqual(MONERO_Wallet_status(wallet.walletPtr), 0, @"%@", [wallet lastError]);
    [wallet close];
}

#pragma mark - Which unsigned-transaction sets may be shown and signed

// These tests drive the check that parse and sign both run on a loaded set, for
// sets that are awkward to build (INKUnsignedTxTests.m uses genuine ones). It is
// given the values monero_c returned for that set. Each value is read only once
// every earlier check has passed: monero_c's amount and fee buffers are not
// NUL-terminated when their list is empty, so they must not be read for a set
// with no transaction or no recipient.

/// Runs the check with fixed values and records, in order, which of the
/// recipient, amount, fee, payment ID and confirmation message values it read. An
/// empty payment ID means there is none; nil means that it could not be read.
- (NSDictionary *)checkTxCount:(uint64_t)txCount
                     recipient:(NSString *)recipient
                        amount:(NSString *)amount
                           fee:(NSString *)fee
                     paymentId:(NSString *)paymentId
                  confirmation:(NSString *)confirmation
                         error:(NSString **)error
                         reads:(NSMutableArray *)reads {
    return [INKWallet unsignedTransactionDetailsForTxCount:txCount
        recipient:^NSString *{ [reads addObject:@"recipient"]; return recipient; }
        amount:^NSString *{ [reads addObject:@"amount"]; return amount; }
        fee:^NSString *{ [reads addObject:@"fee"]; return fee; }
        paymentId:^NSString *{ [reads addObject:@"paymentId"]; return paymentId; }
        confirmation:^NSString *{ [reads addObject:@"confirmation"]; return confirmation; }
        error:error];
}

- (NSDictionary *)checkTxCount:(uint64_t)txCount
                     recipient:(NSString *)recipient
                        amount:(NSString *)amount
                           fee:(NSString *)fee
                     paymentId:(NSString *)paymentId
                         error:(NSString **)error
                         reads:(NSMutableArray *)reads {
    return [self checkTxCount:txCount recipient:recipient amount:amount fee:fee
                    paymentId:paymentId confirmation:nil error:error reads:reads];
}

- (NSString *)paddedToALongID:(NSString *)paymentId {
    return [paymentId stringByPaddingToLength:64 withString:@"0" startingAtIndex:0];
}

/// The part of monero_c's confirmation message about a payment with a short ID.
- (NSString *)confirmationFor:(NSString *)address paymentId:(NSString *)paymentId {
    return [NSString stringWithFormat:@"sending 1.000000000000 to 4integrated (%@ with encrypted payment id %@), no change",
        address, paymentId];
}

- (NSDictionary *)checkTxCount:(uint64_t)txCount
                     recipient:(NSString *)recipient
                        amount:(NSString *)amount
                           fee:(NSString *)fee
                         error:(NSString **)error
                         reads:(NSMutableArray *)reads {
    return [self checkTxCount:txCount recipient:recipient amount:amount fee:fee
                    paymentId:@"" error:error reads:reads];
}

- (void)testUnsignedTxCheckRefusesZeroTransactions {
    NSMutableArray *reads = [NSMutableArray array];
    NSString *error = nil;
    NSDictionary *details = [self checkTxCount:0 recipient:kINKFixtureRecipient
        amount:@"1" fee:@"1" error:&error reads:reads];
    XCTAssertNil(details, @"A set with no transaction must be refused");
    XCTAssertEqualObjects(error, @"Empty transaction QR");
    XCTAssertEqualObjects(reads, @[], @"Nothing may be read from an empty set");
}

- (void)testUnsignedTxCheckRefusesSplitTransactions {
    NSMutableArray *reads = [NSMutableArray array];
    NSString *error = nil;
    NSDictionary *details = [self checkTxCount:2 recipient:kINKFixtureRecipient
        amount:@"1" fee:@"1" error:&error reads:reads];
    XCTAssertNil(details, @"A set of several transactions must be refused");
    XCTAssertEqualObjects(error, @"Split transactions are not supported");
    XCTAssertEqualObjects(reads, @[], @"Nothing may be read from a split set");
}

- (void)testUnsignedTxCheckRefusesMissingRecipient {
    NSMutableArray *reads = [NSMutableArray array];
    NSString *error = nil;
    NSDictionary *details = [self checkTxCount:1 recipient:nil
        amount:@"1" fee:@"1" error:&error reads:reads];
    XCTAssertNil(details, @"A transaction with no destination must be refused");
    XCTAssertEqualObjects(error, @"Transaction has no recipient");
    XCTAssertEqualObjects(reads, @[@"recipient"],
        @"Amount and fee must not be read when there is no destination");
}

// The amount list has one entry per destination: an empty one means there is
// no destination, whatever the recipient list said.
- (void)testUnsignedTxCheckRefusesMissingAmount {
    NSMutableArray *reads = [NSMutableArray array];
    NSString *error = nil;
    NSDictionary *details = [self checkTxCount:1 recipient:kINKFixtureRecipient
        amount:nil fee:@"1" error:&error reads:reads];
    XCTAssertNil(details, @"A transaction with no destination amount must be refused");
    XCTAssertEqualObjects(error, @"Transaction has no recipient");
    XCTAssertEqualObjects(reads, (@[@"recipient", @"amount"]),
        @"Fee must not be read when there is no destination amount");
}

// A hot wallet could pay 1 piconero to the expected address and 0.5 XMR to
// another. Only the first destination's address is reported, so the set must
// be refused rather than shown as one payment.
- (void)testUnsignedTxCheckRefusesSeveralRecipients {
    NSMutableArray *reads = [NSMutableArray array];
    NSString *error = nil;
    NSDictionary *details = [self checkTxCount:1 recipient:kINKFixtureRecipient
        amount:@"1;500000000000" fee:@"30000000" error:&error reads:reads];
    XCTAssertNil(details, @"A transaction to several destinations must be refused");
    XCTAssertEqualObjects(error, @"Transactions with several recipients are not supported");
    XCTAssertEqualObjects(reads, (@[@"recipient", @"amount"]),
        @"Fee must not be read for a refused set");
}

// The fee list has one entry per transaction: an empty one means there is no
// transaction, whatever the count said.
- (void)testUnsignedTxCheckRefusesMissingFee {
    NSMutableArray *reads = [NSMutableArray array];
    NSString *error = nil;
    NSDictionary *details = [self checkTxCount:1 recipient:kINKFixtureRecipient
        amount:@"1500000000000" fee:nil error:&error reads:reads];
    XCTAssertNil(details, @"A transaction with no fee entry must be refused");
    XCTAssertEqualObjects(error, @"Empty transaction QR");
    XCTAssertEqualObjects(reads, (@[@"recipient", @"amount", @"fee"]));
}

- (void)testUnsignedTxCheckAcceptsOneTransactionToOneRecipient {
    NSMutableArray *reads = [NSMutableArray array];
    NSString *error = nil;
    NSDictionary *details = [self checkTxCount:1 recipient:kINKFixtureRecipient
        amount:@"1500000000000" fee:@"30000000" error:&error reads:reads];
    XCTAssertNil(error, @"A single payment must be accepted, got %@", error);
    XCTAssertEqualObjects(details[@"recipientAddress"], kINKFixtureRecipient);
    XCTAssertEqualObjects(details[@"amount"], @"1500000000000");
    XCTAssertEqualObjects(details[@"fee"], @"30000000");
    XCTAssertEqualObjects(details[@"txCount"], @1);
    XCTAssertEqual(details.count, (NSUInteger)4, @"Unexpected keys: %@", details);
    XCTAssertEqualObjects(reads, (@[@"recipient", @"amount", @"fee", @"paymentId"]),
        @"Values must be read in this order");
}

- (void)testUnsignedTxCheckAcceptsEveryKindOfAddress {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    const char *subaddress = MONERO_Wallet_address(wallet.walletPtr, 0, 1);
    const char *integrated = MONERO_Wallet_integratedAddress(wallet.walletPtr, "1a2b3c4d5e6f7000");
    for (NSString *address in @[wallet.primaryAddress, @(subaddress), @(integrated)]) {
        NSString *error = nil;
        NSDictionary *details = [self checkTxCount:1 recipient:address
            amount:@"1" fee:@"1" error:&error reads:nil];
        XCTAssertEqualObjects(details[@"recipientAddress"], address, @"%@", error);
    }
    XCTAssertEqual(strlen(subaddress), (size_t)95);
    XCTAssertEqual(strlen(integrated), (size_t)106);
    MONERO_free((void *)subaddress);
    MONERO_free((void *)integrated);
    [wallet close];
}

- (void)testUnsignedTxCheckRefusesAMalformedAddress {
    NSString *address = kINKFixtureRecipient;
    NSString *start = [address substringToIndex:94];
    NSMutableArray *malformed = [@[
        start,
        [address stringByAppendingString:@"1"],
        [address stringByAppendingString:@"1234567891"],
        [address stringByAppendingString:@"123456789123"],
        [NSString stringWithFormat:@"%@;%@", address, address],
    ] mutableCopy];
    for (NSString *last in @[@"0", @"O", @"I", @"l", @" ", @"\n", @";", @"é"]) {
        [malformed addObject:[start stringByAppendingString:last]];
    }
    for (NSString *recipient in malformed) {
        NSMutableArray *reads = [NSMutableArray array];
        NSString *error = nil;
        XCTAssertNil([self checkTxCount:1 recipient:recipient
            amount:@"1" fee:@"1" error:&error reads:reads], @"'%@'", recipient);
        XCTAssertEqualObjects(error, @"The recipient address could not be read", @"'%@'", recipient);
        XCTAssertEqualObjects(reads, @[@"recipient"]);
    }
}

// monero_c gives a short payment ID as its 16 digits followed by 48 zeros, and
// a long one that ends in 48 zeros in the same way. Only its confirmation
// message tells them apart.
- (void)testUnsignedTxCheckShortensOnlyAShortPaymentID {
    for (NSString *paymentId in @[@"1a2b3c4d5e6f7081", @"1a2b3c4d00000000", @"0000000000000001"]) {
        NSMutableArray *reads = [NSMutableArray array];
        NSString *error = nil;
        NSDictionary *details = [self checkTxCount:1 recipient:kINKFixtureRecipient
            amount:@"1" fee:@"1" paymentId:[self paddedToALongID:paymentId]
            confirmation:[self confirmationFor:kINKFixtureRecipient paymentId:paymentId] error:&error reads:reads];
        XCTAssertEqualObjects(details[@"paymentId"], paymentId, @"%@", error);
        XCTAssertEqualObjects([reads lastObject], @"confirmation");
    }
    // Long ones, however they end, keep every digit.
    for (NSString *paymentId in @[
        [self paddedToALongID:@"1a2b3c4d5e6f70001"],
        kINKFixtureLongId,
        [[self paddedToALongID:@""] stringByReplacingCharactersInRange:NSMakeRange(63, 1) withString:@"1"],
    ]) {
        NSString *error = nil;
        NSDictionary *details = [self checkTxCount:1 recipient:kINKFixtureRecipient
            amount:@"1" fee:@"1" paymentId:paymentId error:&error reads:nil];
        XCTAssertEqualObjects(details[@"paymentId"], paymentId, @"%@", error);
    }
}

- (void)testUnsignedTxCheckRefusesAShortPaymentIDThatIsNotConfirmed {
    NSString *paymentId = kINKFixtureShortId, *recipient = kINKFixtureRecipient;
    NSString *confirmed = [self confirmationFor:recipient paymentId:paymentId];
    for (id confirmation in @[
        [NSNull null],
        @"",
        [NSString stringWithFormat:@"sending 1.000000000000 to %@, no change", recipient],
        [self confirmationFor:recipient paymentId:@"1a2b3c4d5e6f7001"],
        [self confirmationFor:[self confirmationFor:recipient paymentId:@"1a2b3c4d5e6f7001"] paymentId:paymentId],
        [self confirmationFor:kINKFixtureSubaddress paymentId:paymentId],
        [confirmed substringToIndex:[confirmed rangeOfString:@")"].location],
    ]) {
        NSString *error = nil;
        XCTAssertNil([self checkTxCount:1 recipient:recipient amount:@"1" fee:@"1"
            paymentId:[self paddedToALongID:paymentId]
            confirmation:(confirmation == [NSNull null] ? nil : confirmation) error:&error reads:nil], @"%@", confirmation);
        XCTAssertEqualObjects(error,
            @"The payment ID looks like a short one, but the payee might not receive it", @"%@", confirmation);
    }
}

- (void)testUnsignedTxCheckRefusesAShortPaymentIDForASubaddress {
    NSString *error = nil;
    XCTAssertNil([self checkTxCount:1 recipient:kINKFixtureSubaddress amount:@"1" fee:@"1"
        paymentId:[self paddedToALongID:kINKFixtureShortId]
        confirmation:[self confirmationFor:kINKFixtureSubaddress paymentId:kINKFixtureShortId]
        error:&error reads:nil]);
    XCTAssertEqualObjects(error, @"A subaddress cannot be combined with this payment ID");
}

- (void)testUnsignedTxCheckRefusesAnUnreadablePaymentID {
    NSString *digits63 = [kINKFixtureLongId substringToIndex:63];
    NSArray *unreadable = @[
        [NSNull null],
        kINKFixtureShortId,
        digits63,
        [kINKFixtureLongId stringByAppendingString:@"0"],
        [digits63 stringByAppendingString:@"g"],
        [digits63 stringByAppendingString:@" "],
        [digits63 stringByAppendingString:@"\uff11"],
        [NSString stringWithFormat:@"%@;%@", kINKFixtureLongId, kINKFixtureLongId],
        @";",
    ];
    for (id paymentId in unreadable) {
        NSString *error = nil;
        XCTAssertNil([self checkTxCount:1 recipient:kINKFixtureRecipient amount:@"1" fee:@"1"
            paymentId:(paymentId == [NSNull null] ? nil : paymentId) error:&error reads:nil], @"'%@'", paymentId);
        XCTAssertEqualObjects(error, @"The payment ID could not be read", @"'%@'", paymentId);
    }
}

#pragma mark - Cupcake UR types for output and key-image export

// Splits a monero_c multi-part UR on newlines. monero_c starts the string with
// a newline, so the empty first part is dropped, as the export screens do.
+ (NSArray *)urPartsOf:(NSString *)ur {
    NSArray *parts = [ur componentsSeparatedByString:@"\n"];
    return [parts filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"length > 0"]];
}

- (void)testExportOutputsURHasCupcakeType {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet);

    NSString *ur = [wallet exportOutputsUR:130];
    XCTAssertTrue(ur.length > 0, @"exportOutputsUR must return a UR for a new wallet");
    NSArray *parts = [INKWalletTests urPartsOf:ur];
    XCTAssertTrue(parts.count > 0, @"exportOutputsUR returned no parts");
    for (NSString *part in parts) {
        XCTAssertTrue([part hasPrefix:@"ur:xmr-output/"],
            @"Every part must be ur:xmr-output/, got %@", part);
        XCTAssertEqualObjects(part, [part lowercaseString],
            @"Cupcake expects lower-case UR parts");
    }

    [wallet close];
}

- (void)testExportKeyImagesURHasCupcakeType {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet);

    NSString *ur = [wallet exportKeyImagesUR:130];
    XCTAssertTrue(ur.length > 0, @"exportKeyImagesUR must return a UR for a new wallet");
    NSArray *parts = [INKWalletTests urPartsOf:ur];
    XCTAssertTrue(parts.count > 0, @"exportKeyImagesUR returned no parts");
    for (NSString *part in parts) {
        XCTAssertTrue([part hasPrefix:@"ur:xmr-keyimage/"],
            @"Every part must be ur:xmr-keyimage/, got %@", part);
        XCTAssertEqualObjects(part, [part lowercaseString],
            @"Cupcake expects lower-case UR parts");
    }

    [wallet close];
}

#pragma mark - No wallet file is written

/// The directories of the app's container whose entries `body` changes. The
/// system writes in some of them too, but not in the temporary directory and
/// Documents: there one change is enough. Elsewhere only a change that comes
/// with every one of several runs counts.
- (NSSet *)directoriesChangedBy:(void (^)(void))body {
    NSMutableSet *ours = [NSMutableSet set], *always = nil;
    for (int run = 0; run < 5 && (!always || always.count > 0); run++) {
        INKContainerWatch *watch = [[INKContainerWatch alloc] init];
        @autoreleasepool { body(); }
        NSSet *changed = [watch directoriesChangedSinceStart];
        for (NSString *path in changed) {
            NSString *inside = [path substringFromIndex:NSHomeDirectory().length];
            if ([inside hasPrefix:@"/tmp"] || [inside hasPrefix:@"/Documents"]) [ours addObject:path];
        }
        if (always) [always intersectSet:changed];
        else always = [changed mutableCopy];
    }
    [ours unionSet:always];
    return ours;
}

- (void)testTheWatchSeesAFileThatIsGoneAtOnce {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ink-gone-at-once"];
    NSSet *changed = [self directoriesChangedBy:^{
        int fd = open([path fileSystemRepresentation], O_CREAT | O_WRONLY, 0600);
        XCTAssertTrue(fd >= 0);
        close(fd);
        XCTAssertEqual(unlink([path fileSystemRepresentation]), 0);
    }];
    XCTAssertEqual(changed.count, (NSUInteger)1, @"%@", changed);
    XCTAssertEqualObjects([[changed anyObject] lastPathComponent],
        [[NSTemporaryDirectory() stringByStandardizingPath] lastPathComponent]);
}

/// Uses a wallet for everything the app does with one.
- (void)useWallet:(INKWallet *)wallet ofFixtureSeed:(BOOL)fixture {
    XCTAssertEqual(wallet.primaryAddress.length, (NSUInteger)95);
    XCTAssertEqual(wallet.secretViewKey.length, (NSUInteger)64);
    XCTAssertEqual(wallet.secretSpendKey.length, (NSUInteger)64);
    [wallet mnemonic];
    NSString *outputs = [wallet exportOutputsUR:100000];
    XCTAssertTrue([wallet importOutputsUR:outputs], @"%@", [wallet lastError]);
    XCTAssertFalse([wallet importOutputsUR:@"not a UR"]);
    XCTAssertTrue([wallet exportKeyImagesUR:130].length > 0);
    XCTAssertFalse([wallet importKeyImagesUR:@"not a UR"]);
    NSDictionary *shown = [wallet parseUnsignedTransactionUR:kINKSignableTxUR];
    if (fixture) {
        XCTAssertEqualObjects(shown[@"recipientAddress"], kINKFixtureRecipient);
        XCTAssertTrue([wallet signLoadedUnsignedTransactionShownAs:shown].length > 0, @"%@", wallet.lastSignError);
    } else {
        XCTAssertNil(shown, @"It is encrypted for another wallet");
    }
}

/// Opens, uses and closes the wallet `makeWallet` returns.
- (void)assertNoFileIsWrittenFor:(INKWallet *(^)(void))makeWallet ofFixtureSeed:(BOOL)fixture {
    // A relative path would lead to the current directory. On the phone that is
    // the root of the disk; here it is made one that is watched.
    char before[PATH_MAX];
    XCTAssertTrue(getcwd(before, sizeof(before)) != NULL);
    XCTAssertEqual(chdir([NSTemporaryDirectory() fileSystemRepresentation]), 0);
    NSSet *changed = [self directoriesChangedBy:^{
        INKWallet *wallet = makeWallet();
        XCTAssertNotNil(wallet);
        [self useWallet:wallet ofFixtureSeed:fixture];
        [wallet close];
    }];
    XCTAssertEqual(chdir(before), 0);
    XCTAssertEqualObjects(changed, [NSSet set], @"Files appeared in these directories");
}

- (void)testANewWalletWritesNoFile {
    [self assertNoFileIsWrittenFor:^INKWallet *{
        return [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    } ofFixtureSeed:NO];
}

- (void)testAWalletFromTheSeedWritesNoFile {
    [self assertNoFileIsWrittenFor:^INKWallet *{
        return [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@"test"];
    } ofFixtureSeed:YES];
}

- (void)testAWalletFromKeysWritesNoFile {
    INKWallet *source = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@"test"];
    NSString *address = source.primaryAddress;
    NSString *viewKey = source.secretViewKey;
    NSString *spendKey = source.secretSpendKey;
    [source close];
    XCTAssertNotNil(address);

    [self assertNoFileIsWrittenFor:^INKWallet *{
        return [[INKWallet alloc] initFromKeys:address viewKey:viewKey spendKey:spendKey];
    } ofFixtureSeed:YES];
}

// The last word stands for the first 24, so changing it breaks the checksum.
- (void)testARefusedSeedWritesNoFileAndIsStillCalledRefused {
    NSMutableArray *words = [[kINKFixtureSeed componentsSeparatedByString:@" "] mutableCopy];
    words[24] = @"washing";
    NSString *wrongChecksum = [words componentsJoinedByString:@" "];
    NSSet *changed = [self directoriesChangedBy:^{
        for (NSString *seed in @[wrongChecksum, @"not a seed", @""]) {
            BOOL rejected = NO;
            XCTAssertNil([[INKWallet alloc] initFromMnemonic:seed password:@"" seedRejected:&rejected]);
            XCTAssertTrue(rejected, @"'%@'", seed);
        }
        BOOL rejected = YES;
        INKWallet *good = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@"" seedRejected:&rejected];
        XCTAssertNotNil(good);
        XCTAssertFalse(rejected);
        [good close];
    }];
    XCTAssertEqualObjects(changed, [NSSet set]);
}

// A wallet needs no directory for files. Whatever is at the path of that
// directory, a wallet opens, and that is left alone.
- (void)testEveryWalletOpensWhenTheOldDirectoryCannotBeMade {
    if (![self startWithEmptyWalletDirectory]) return;
    if (![self removeEmptyWalletDirectory]) return;
    NSString *dir = [INKWallet temporaryWalletDirectory];
    XCTAssertTrue([@"not a directory" writeToFile:dir atomically:NO
        encoding:NSUTF8StringEncoding error:nil], @"Precondition");
    [self addTeardownBlock:^{
        unlink([dir fileSystemRepresentation]);
    }];

    INKWallet *created = [[INKWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertEqual(created.primaryAddress.length, (NSUInteger)95);
    INKWallet *restored = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@"test"];
    XCTAssertEqual(restored.primaryAddress.length, (NSUInteger)95);
    INKWallet *fromKeys = [[INKWallet alloc] initFromKeys:restored.primaryAddress
        viewKey:restored.secretViewKey spendKey:restored.secretSpendKey];
    XCTAssertEqualObjects(fromKeys.primaryAddress, restored.primaryAddress);
    for (INKWallet *wallet in @[created, restored, fromKeys]) [wallet close];

    XCTAssertEqualObjects([NSString stringWithContentsOfFile:dir
        encoding:NSUTF8StringEncoding error:nil], @"not a directory");
}

// When a close is requested during an operation (backgrounding while signing),
// it is deferred until the operation finishes.
- (void)testCloseRequestedDuringAnOperationHappensWhenItEnds {
    INKHeldWallet *wallet = [[INKHeldWallet alloc] initNewWalletWithPassword:@"test"];
    XCTAssertNotNil(wallet.primaryAddress);

    XCTAssertTrue([wallet holdACall]);
    [wallet requestClose];
    XCTAssertTrue(wallet.walletPtr != NULL,
        @"The close is deferred while the operation is under way");
    XCTAssertTrue([wallet letGo], @"requestClose must not wait for the operation");

    XCTAssertTrue(wallet.walletPtr == NULL);
    XCTAssertNil(wallet.primaryAddress, @"The deferred close must have closed the wallet");
}

#pragma mark - The directory for wallet files

// Wallet files have a directory of their own, one level below the temporary
// directory, which on the phone is shared with the rest of the system. The
// sweep must always look in that same place.
- (void)testTemporaryWalletDirectoryIsASubdirectoryOfTheTemporaryDirectory {
    NSString *dir = [INKWallet temporaryWalletDirectory];
    XCTAssertTrue(dir.length > 0);
    XCTAssertEqualObjects([[dir stringByDeletingLastPathComponent] stringByStandardizingPath],
        [NSTemporaryDirectory() stringByStandardizingPath],
        @"The dedicated directory must sit directly inside the temporary directory");
    XCTAssertTrue([dir lastPathComponent].length > 0
        && ![[dir stringByStandardizingPath]
            isEqualToString:[NSTemporaryDirectory() stringByStandardizingPath]],
        @"The dedicated directory must not be the temporary directory itself");
    XCTAssertEqualObjects([dir lastPathComponent], @"com.phrontizo.inkan.wallets",
        @"The name must not change");
    NSLog(@"[INKWalletTests] NSTemporaryDirectory() = %@", NSTemporaryDirectory());
    NSLog(@"[INKWalletTests] temporary wallet directory = %@", dir);
}

+ (NSSet *)entriesOfDirectory:(NSString *)directory {
    NSArray *entries = [[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:directory error:nil];
    return [NSSet setWithArray:entries ?: @[]];
}

/// Names in the directory that held the wallet files. Empty when
/// the directory does not exist.
+ (NSSet *)walletDirectoryEntries {
    return [self entriesOfDirectory:[INKWallet temporaryWalletDirectory]];
}

/// Removes the wallet directory so that a test can put something else at its
/// path. Uses rmdir, which never removes a directory that holds files.
- (BOOL)removeEmptyWalletDirectory {
    const char *path = [[INKWallet temporaryWalletDirectory] fileSystemRepresentation];
    BOOL removed = (rmdir(path) == 0 || errno == ENOENT);
    XCTAssertTrue(removed, @"Precondition: the wallet directory is empty, found %@",
        [INKWalletTests walletDirectoryEntries]);
    return removed;
}

// On the phone the wallet directory's parent is shared, so another user's
// program could create a directory at the path first. Such a directory is not
// ours: its owner could replace it with a symbolic link at any moment. That
// cannot be staged in a test (it takes a second user), so these two tests
// drive the check that the launch sweep applies to what lstat reports for the
// path.
- (void)testWalletDirectoryCheckAcceptsOnlyARealDirectory {
    uid_t user = geteuid();
    XCTAssertTrue([INKWallet isOwnDirectoryWithMode:(S_IFDIR | 0700) owner:user user:user]);
    XCTAssertFalse([INKWallet isOwnDirectoryWithMode:(S_IFLNK | 0777) owner:user user:user],
        @"A symbolic link is not a directory, wherever it points");
    XCTAssertFalse([INKWallet isOwnDirectoryWithMode:(S_IFREG | 0600) owner:user user:user]);
}

- (void)testWalletDirectoryCheckRefusesADirectoryOwnedBySomeoneElse {
    uid_t user = geteuid();
    XCTAssertFalse([INKWallet isOwnDirectoryWithMode:(S_IFDIR | 0700) owner:user + 1 user:user]);
    XCTAssertFalse([INKWallet isOwnDirectoryWithMode:(S_IFDIR | 0777) owner:user + 1 user:user]);
}

#pragma mark - Leftover wallet files are removed at launch

// A process that writes wallet files and dies with a wallet open (a crash inside
// monero_c, a kill by the system, power loss) leaves them behind. The app
// removes whatever is in the wallet directory when it launches. These
// tests run the app delegate's launch method, as UIKit does.

/// Makes sure that the wallet directory exists and is empty. Returns NO, failing
/// the test, if there are files in it.
- (BOOL)startWithEmptyWalletDirectory {
    NSSet *found = [INKWalletTests walletDirectoryEntries];
    XCTAssertEqualObjects(found, [NSSet set], @"Precondition");
    mkdir([[INKWallet temporaryWalletDirectory] fileSystemRepresentation], 0700);
    return found.count == 0;
}

/// Writes a file of that name into the wallet directory and returns its path.
/// Whatever the test does not remove is removed when the test ends, so that a
/// failing test does not disturb the next one.
- (NSString *)leaveFileNamed:(NSString *)name {
    NSString *path = [[INKWallet temporaryWalletDirectory] stringByAppendingPathComponent:name];
    XCTAssertTrue([[@"leftover " stringByAppendingString:name] writeToFile:path
        atomically:NO encoding:NSUTF8StringEncoding error:nil], @"Precondition: wrote %@", name);
    [self addTeardownBlock:^{
        unlink([path fileSystemRepresentation]);
    }];
    return path;
}

/// Creates a directory of that name in the wallet directory and returns its
/// path. Like the files, it is removed when the test ends.
- (NSString *)leaveDirectoryNamed:(NSString *)name {
    NSString *path = [[INKWallet temporaryWalletDirectory] stringByAppendingPathComponent:name];
    XCTAssertEqual(mkdir([path fileSystemRepresentation], 0700), 0,
        @"Precondition: created %@", name);
    // Teardown blocks run last-in, first-out: files left inside afterwards
    // are removed before this runs.
    [self addTeardownBlock:^{
        chmod([path fileSystemRepresentation], 0700);
        rmdir([path fileSystemRepresentation]);
    }];
    return path;
}

/// Runs the app's launch method on a new app delegate, then hands the key
/// window back to the test host's own delegate.
- (void)launchApp {
    UIApplication *application = [UIApplication sharedApplication];
    UIWindow *hostWindow = [(INKAppDelegate *)application.delegate window];
    INKAppDelegate *appDelegate = [[INKAppDelegate alloc] init];
    XCTAssertTrue([appDelegate application:application didFinishLaunchingWithOptions:nil]);
    appDelegate.window.hidden = YES;
    [hostWindow makeKeyAndVisible];
}

- (void)testLaunchRemovesLeftoverTempWalletFiles {
    if (![self startWithEmptyWalletDirectory]) return;
    NSString *uuid = [[NSUUID UUID] UUIDString];
    [self leaveFileNamed:uuid];
    [self leaveFileNamed:[uuid stringByAppendingString:@".keys"]];
    [self leaveFileNamed:[uuid stringByAppendingString:@".address.txt"]];
    [self leaveFileNamed:@"unexpected.bin"];
    XCTAssertEqual([INKWalletTests walletDirectoryEntries].count, (NSUInteger)4, @"Precondition");

    [self launchApp];

    XCTAssertEqualObjects([INKWalletTests walletDirectoryEntries], [NSSet set],
        @"Leftover files must be gone after launch");
}

// On the phone the temporary directory is shared with other programs, whose
// files may have names like ours. Only the wallet directory is swept.
- (void)testLaunchLeavesFilesOutsideWalletDirectoryAlone {
    if (![self startWithEmptyWalletDirectory]) return;
    NSString *uuid = [[NSUUID UUID] UUIDString];
    [self leaveFileNamed:[uuid stringByAppendingString:@".keys"]];
    // Named exactly as a wallet's files are, but loose in the shared directory.
    NSString *outside = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    NSString *outsideKeys = [outside stringByAppendingString:@".keys"];
    for (NSString *path in @[outside, outsideKeys]) {
        XCTAssertTrue([@"someone else's" writeToFile:path atomically:NO
            encoding:NSUTF8StringEncoding error:nil], @"Precondition");
        [self addTeardownBlock:^{
            unlink([path fileSystemRepresentation]);
        }];
    }

    [self launchApp];

    XCTAssertEqualObjects([INKWalletTests walletDirectoryEntries], [NSSet set],
        @"The sweep must have run");
    for (NSString *path in @[outside, outsideKeys]) {
        XCTAssertEqualObjects([NSString stringWithContentsOfFile:path
            encoding:NSUTF8StringEncoding error:nil], @"someone else's",
            @"A file outside the wallet directory must be untouched");
    }
}

- (void)testLaunchWithoutWalletDirectoryDoesNothing {
    if (![self startWithEmptyWalletDirectory]) return;
    if (![self removeEmptyWalletDirectory]) return;

    XCTAssertNoThrow([self launchApp]);

    XCTAssertFalse([[NSFileManager defaultManager]
        fileExistsAtPath:[INKWallet temporaryWalletDirectory]],
        @"The sweep has nothing to do and must not create the directory");
}

// monero_c never created a directory there, but whatever is found goes.
- (void)testLaunchRemovesADirectoryLeftInWalletDirectory {
    if (![self startWithEmptyWalletDirectory]) return;
    [self leaveDirectoryNamed:@"nested"];
    [self leaveFileNamed:@"nested/inner.keys"];

    [self launchApp];

    XCTAssertEqualObjects([INKWalletTests walletDirectoryEntries], [NSSet set]);
}

/// Creates a file outside the wallet directory, directly in the temporary
/// directory, and returns its path. It is removed when the test ends.
- (NSString *)makeOutsideFileWithContents:(NSString *)contents {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"ink-outside-%@", [[NSUUID UUID] UUIDString]]];
    XCTAssertTrue([contents writeToFile:path atomically:NO
        encoding:NSUTF8StringEncoding error:nil], @"Precondition");
    [self addTeardownBlock:^{
        unlink([path fileSystemRepresentation]);
    }];
    return path;
}

// The deletion overwrites a file before unlinking it. Done through a
// symbolic link, that would destroy a file outside the wallet directory.
- (void)testLaunchRemovesASymlinkLeftInWalletDirectoryWithoutFollowingIt {
    if (![self startWithEmptyWalletDirectory]) return;
    NSString *outside = [self makeOutsideFileWithContents:@"someone else's"];
    NSString *link = [[INKWallet temporaryWalletDirectory]
        stringByAppendingPathComponent:@"link.keys"];
    XCTAssertEqual(symlink([outside fileSystemRepresentation],
        [link fileSystemRepresentation]), 0, @"Precondition");
    [self addTeardownBlock:^{
        unlink([link fileSystemRepresentation]);
    }];

    [self launchApp];

    XCTAssertEqualObjects([INKWalletTests walletDirectoryEntries], [NSSet set],
        @"The link itself must be gone");
    XCTAssertEqualObjects([NSString stringWithContentsOfFile:outside
        encoding:NSUTF8StringEncoding error:nil], @"someone else's",
        @"The file the link pointed at must be untouched");
}

- (void)testLaunchRemovesADanglingSymlinkLeftInWalletDirectory {
    if (![self startWithEmptyWalletDirectory]) return;
    NSString *link = [[INKWallet temporaryWalletDirectory]
        stringByAppendingPathComponent:@"dangling.keys"];
    XCTAssertEqual(symlink("/nonexistent/ink-nothing-here",
        [link fileSystemRepresentation]), 0, @"Precondition");
    [self addTeardownBlock:^{
        unlink([link fileSystemRepresentation]);
    }];

    [self launchApp];

    XCTAssertEqualObjects([INKWalletTests walletDirectoryEntries], [NSSet set]);
}

// If the wallet directory's path is a symbolic link, what it points at is not
// the wallet directory: nothing there may be deleted.
- (void)testLaunchDoesNotSweepThroughASymlinkedWalletDirectory {
    if (![self startWithEmptyWalletDirectory]) return;
    if (![self removeEmptyWalletDirectory]) return;
    NSString *dir = [INKWallet temporaryWalletDirectory];
    NSString *elsewhere = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"ink-elsewhere-%@", [[NSUUID UUID] UUIDString]]];
    XCTAssertEqual(mkdir([elsewhere fileSystemRepresentation], 0700), 0, @"Precondition");
    NSString *victim = [elsewhere stringByAppendingPathComponent:@"wallet.enc"];
    XCTAssertTrue([@"someone else's" writeToFile:victim atomically:NO
        encoding:NSUTF8StringEncoding error:nil], @"Precondition");
    XCTAssertEqual(symlink([elsewhere fileSystemRepresentation],
        [dir fileSystemRepresentation]), 0, @"Precondition");
    [self addTeardownBlock:^{
        unlink([dir fileSystemRepresentation]);
        [[NSFileManager defaultManager] removeItemAtPath:elsewhere error:nil];
    }];

    [self launchApp];

    XCTAssertEqualObjects([NSString stringWithContentsOfFile:victim
        encoding:NSUTF8StringEncoding error:nil], @"someone else's",
        @"Nothing may be deleted through the link");
}

// A leftover that cannot be deleted must not stop the launch, nor the
// removal of the others.
- (void)testLaunchSurvivesALeftoverThatCannotBeDeleted {
    if (![self startWithEmptyWalletDirectory]) return;
    NSString *locked = [self leaveDirectoryNamed:@"locked"];
    [self leaveFileNamed:@"locked/stuck.keys"];
    // Nothing can be removed from a directory that is not writable.
    XCTAssertEqual(chmod([locked fileSystemRepresentation], 0500), 0, @"Precondition");
    [self addTeardownBlock:^{
        chmod([locked fileSystemRepresentation], 0700);
    }];
    NSString *uuid = [[NSUUID UUID] UUIDString];
    [self leaveFileNamed:uuid];
    [self leaveFileNamed:[uuid stringByAppendingString:@".keys"]];

    XCTAssertNoThrow([self launchApp]);

    XCTAssertEqualObjects([INKWalletTests walletDirectoryEntries], [NSSet setWithObject:@"locked"],
        @"Everything that can be deleted must be gone");
}

// The app sweeps before any wallet exists. A wallet has no files, so nothing
// would happen to one that is open.
- (void)testTheSweepDoesNotDisturbAnOpenWallet {
    if (![self startWithEmptyWalletDirectory]) return;
    INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@"test"];
    [self leaveFileNamed:@"leftover.keys"];

    [self launchApp];

    XCTAssertEqualObjects([INKWalletTests walletDirectoryEntries], [NSSet set]);
    [self useWallet:wallet ofFixtureSeed:YES];
    [wallet close];
}

@end
