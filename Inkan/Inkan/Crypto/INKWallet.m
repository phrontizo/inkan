#import "INKWallet.h"
// monero_c's header declares its no-argument functions as f() rather than
// f(void); silence -Wstrict-prototypes for that header alone.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wstrict-prototypes"
#include "monero_wallet2_api_c.h"
#pragma clang diagnostic pop
#import "../Utilities/INKSecurityUtils.h"
#import <libkern/OSAtomic.h>
#include <errno.h>
#include <pthread.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// Error reported when a scanned payload is not an unsigned-transaction UR.
static NSString *const kINKNotUnsignedTxError = @"Not an unsigned transaction QR";

// Errors for unsigned-transaction sets Inkan refuses to show or sign. Inkan
// signs only a set of exactly one transaction to exactly one destination.
static NSString *const kINKEmptyTxError = @"Empty transaction QR";
static NSString *const kINKSplitTxError = @"Split transactions are not supported";
static NSString *const kINKNoRecipientError = @"Transaction has no recipient";
static NSString *const kINKSeveralRecipientsError =
    @"Transactions with several recipients are not supported";
static NSString *const kINKAddressError = @"The recipient address could not be read";
static NSString *const kINKPaymentIdError = @"The payment ID could not be read";
static NSString *const kINKUnconfirmedPaymentIdError =
    @"The payment ID looks like a short one, but the payee might not receive it";
static NSString *const kINKSubaddressPaymentIdError =
    @"A subaddress cannot be combined with this payment ID";

// Errors for signing something other than what the user was shown.
static NSString *const kINKNothingToSignError = @"There is no transaction to sign";
static NSString *const kINKNotTheShownTxError = @"This is not the transaction that was shown";

// What monero_c says when it refuses something, and what the user is told instead. All
// but the last come from the local patches (Scripts/patches/monero/0004 and 0005).
static NSString *const kINKMoneroChangeError = @"change does not go to the main address";
static NSString *const kINKChangeError = @"The change would not go to the main address of one of the wallet's "
    @"first 50 accounts. A wallet restored from the 25 words might not find it.";
static NSString *const kINKMoneroFormatError = @"Unknown format of outputs";
static NSString *const kINKFormatError = @"The outputs are in a format that Inkan does not know. "
    @"Cake Wallet may be newer than this version of Inkan.";
static NSString *const kINKMoneroSubaddressesError = @"Too many new subaddresses in one import";
static NSString *const kINKSubaddressesError =
    @"The outputs need more new subaddresses than Inkan can prepare at once.";
static NSString *const kINKMoneroPlaceholdersError = @"Too many placeholder outputs in one import";
static NSString *const kINKPlaceholdersError = @"The outputs would need too much of the phone's memory.";
// When an output is on none of the subaddresses in the table, or its keys are wrong.
static NSString *const kINKMoneroUnknownOutputError = @"Failed to generate key image";
static NSString *const kINKUnknownOutputError =
    @"Inkan does not recognise one of the outputs. Its subaddress may be too far beyond those used so far.";

static NSString *const kINKBase58Digits =
    @"123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";
static NSString *const kINKHexDigits = @"0123456789abcdefABCDEF";

// Every subaddress on the main network, the only one Inkan uses, starts with this.
static NSString *const kINKSubaddressPrefix = @"8";

static const NSUInteger kINKAddressLength = 95;
static const NSUInteger kINKIntegratedAddressLength = 106;
static const NSUInteger kINKLongPaymentIdLength = 64;
static const NSUInteger kINKShortPaymentIdLength = 16;

// The separator monero_c is asked to put between the entries of a list.
static NSString *const kINKListSeparator = @";";

// Name of the directory, inside NSTemporaryDirectory(), for wallet files,
// of which the app writes none. See +temporaryWalletDirectory.
static NSString *const kINKTemporaryWalletDirectoryName = @"com.phrontizo.inkan.wallets";

// The path monero_c is given for every wallet. Without one it writes no file:
// the wallet exists in memory only, and nothing of it reaches the flash.
static const char *const kINKNoWalletFile = "";
// The password would encrypt the wallet's file, and there is none.
static const char *const kINKNoFilePassword = "";

// monero_c finds out which outputs and which change are the wallet's by looking
// them up in a table of its subaddresses. It must cover this many accounts, with
// this many subaddresses each, before anything is looked up: with a smaller one
// monero_c refuses outputs that belong to the wallet. These are Monero's own
// defaults. A wallet without a file opens with a table of one subaddress, because
// the rest takes the phone about ten seconds (Scripts/patches/monero/0003).
static const uint32_t kINKSubaddressAccounts = 50;
static const uint32_t kINKSubaddressesPerAccount = 200;
static NSString *const kINKSubaddressTableError =
    @"The wallet could not prepare its addresses. Restart Inkan and unlock it again.";

// The threads that prepare something ahead of need. monero_c overflows the 512KB
// a thread gets by default. The phone has one core: the interface, the camera and
// what the user has asked for come first (the default priority is 0.5).
static const NSUInteger kINKMoneroStackSize = 4 * 1024 * 1024;
static const double kINKAheadOfNeedPriority = 0.1;
// How long such a thread sleeps before it looks again whether the lock is free.
static const useconds_t kINKLookAgainMicroseconds = 10 * 1000;

// How often +loadWordListsInBackground has been called in this process. Not
// static, so that the tests can start over.
volatile int32_t INKWordListRequests = 0;

// What MONERO_Wallet_status returns (Monero::Wallet::Status). Restoring from a
// seed gives Error only when the seed is refused, which is decided first; every
// failure after that gives Critical.
static const int kINKMoneroStatusOk = 0;
static const int kINKMoneroStatusError = 1;

static NSDictionary *INKRefuseUnsignedTx(NSString *reason, NSString **error) {
    if (error) *error = reason;
    return nil;
}

static BOOL INKHasOnly(NSString *characters, NSString *string) {
    NSCharacterSet *others = [[NSCharacterSet characterSetWithCharactersInString:characters] invertedSet];
    return [string rangeOfCharacterFromSet:others].location == NSNotFound;
}

// Copies a string returned by monero_c into a string that can be overwritten, and
// releases the C buffer with MONERO_free. With zeroFirst the buffer is overwritten with
// INKZeroCString before it is released (secret keys, seed).
//
// What monero_c returns:
// - Keys, seed, address, errorString, confirmationMessage, signUR and the UR
//   exports: a NUL-terminated heap copy for the caller to free. signUR and the
//   exports return an empty copy on failure.
// - UnsignedTransaction_amount (one entry per destination) and _fee (one per
//   transaction): the numbers joined by the separator in a NUL-terminated heap
//   copy, empty for an empty list.
// - UnsignedTransaction_recipientAddress and _paymentId (one entry per
//   transaction: its first destination's address, and its payment ID or an empty
//   string): joined by the separator in a heap copy. For an empty list, though,
//   they return the literal "", because at this pin monero_c's
//   vectorToString still does for a list of strings (the local patch changes
//   only the lists of numbers). Freeing a literal would crash.
// An empty string may therefore be a literal, which cannot be told from a copy,
// so it is never freed (at most a one-byte leak). It is returned as nil, which
// is also how the empty failures of signUR and the exports reach callers.
static NSMutableString *INKTakeMoneroString(const char *cstr, BOOL zeroFirst) {
    if (!cstr || cstr[0] == '\0') return nil;
    NSMutableString *result = INKSecretString(cstr, strlen(cstr));
    if (zeroFirst) INKZeroCString((char *)cstr);
    MONERO_free((void *)cstr);
    return result;
}

// monero_c's `error` as the user is to read it.
static NSString *INKReadableError(NSString *error) {
    NSString *const pairs[][2] = {
        { kINKMoneroChangeError, kINKChangeError },
        { kINKMoneroFormatError, kINKFormatError },
        { kINKMoneroSubaddressesError, kINKSubaddressesError },
        { kINKMoneroPlaceholdersError, kINKPlaceholdersError },
        { kINKMoneroUnknownOutputError, kINKUnknownOutputError },
    };
    for (size_t i = 0; error && i < sizeof(pairs) / sizeof(pairs[0]); i++) {
        if ([error rangeOfString:pairs[i][0]].location != NSNotFound) return pairs[i][1];
    }
    return error;
}

// YES when the first line of urString is an unsigned-transaction UR part
// (any case). Anything else is rejected before it reaches wallet2.
static BOOL INKIsUnsignedTransactionUR(NSString *urString) {
    NSRange newline = [urString rangeOfString:@"\n"];
    NSString *firstLine = (newline.location == NSNotFound)
        ? urString : [urString substringToIndex:newline.location];
    return [firstLine rangeOfString:@"ur:xmr-txunsigned/"
                            options:(NSCaseInsensitiveSearch | NSAnchoredSearch)].location
        != NSNotFound;
}

// Removes one item found in the temporary wallet directory at launch, without
// ever following a symbolic link. A regular file is overwritten, then unlinked.
// A directory (monero_c created none) is emptied in the same way and removed.
// Anything else, such as a symbolic link, is only unlinked: overwriting
// through a link would destroy a file outside the directory. Returns NO when
// something could not be removed.
static BOOL INKRemoveLeftoverItem(NSString *path) {
    const char *fsPath = [path fileSystemRepresentation];
    struct stat info;
    if (lstat(fsPath, &info) != 0) return errno == ENOENT;
    if (S_ISREG(info.st_mode)) {
        NSError *err = nil;
        return INKSecureDeleteFileAtPath(path, &err);
    }
    if (S_ISDIR(info.st_mode)) {
        BOOL emptied = YES;
        NSArray *names = [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:path error:nil];
        for (NSString *name in names) {
            if (!INKRemoveLeftoverItem([path stringByAppendingPathComponent:name])) {
                emptied = NO;
            }
        }
        return rmdir(fsPath) == 0 && emptied;
    }
    return unlink(fsPath) == 0;
}

// What one INKWallet has open: the monero_c wallet. It is an object of its own so
// that it can still be closed after the INKWallet has been released (see
// INKRequestClose).
@interface INKMoneroHandle : NSObject
@property (nonatomic, assign) void *walletPtr;
@property (nonatomic, assign) void *walletManagerPtr;
// The parsed transaction waiting to be signed or discarded, and what
// -parseUnsignedTransactionUR: returned for it. Both are set, or neither.
@property (nonatomic, assign, readonly) void *unsignedTxPtr;
@property (nonatomic, strong, readonly) NSDictionary *unsignedTxDetails;
// monero_c's status after opening; only meaningful once walletPtr was set.
@property (nonatomic, assign) int openStatus;
// How many accounts the table of subaddresses covers so far. See
// -completeSubaddressTable.
@property (nonatomic, assign) uint32_t accountsInTable;
// YES when the last operation that needed the whole table did not get it.
@property (nonatomic, assign) BOOL subaddressTableFailed;
// The amounts signed for since the wallet was opened, a set for each address.
@property (nonatomic, strong) NSMutableDictionary *signedPayments;
// YES once the wallet is to be closed, which happens as soon as no call is under
// way. Atomic: it is set without the lock.
@property (atomic, assign) BOOL closeRequested;
- (BOOL)completeSubaddressTable;
- (BOOL)completeSubaddressTableFurther;
- (BOOL)isFirstRequestToFill;
- (void)keepUnsignedTx:(void *)unsignedTx details:(NSDictionary *)details;
- (void)disposeOfKeptUnsignedTx;
- (void)rememberPayment:(NSDictionary *)details;
- (INKEarlierPayment)earlierPaymentLike:(NSDictionary *)details;
- (BOOL)openWith:(void *(^)(void *manager))open;
- (void)close;
@end

@interface INKWallet () {
    INKMoneroHandle *_handle;
}
@property (nonatomic, readonly) void *walletPtr;
@property (nonatomic, readonly) void *walletManagerPtr;
@property (atomic, copy, readwrite) NSString *lastSignError;
@property (atomic, assign, readwrite) BOOL outputsImported;
+ (NSUInteger)threadsWaitingForMonero;
+ (NSDictionary *)unsignedTransactionDetailsForTxCount:(uint64_t)txCount
                                             recipient:(NSString *(^)(void))recipient
                                                amount:(NSString *(^)(void))amount
                                                   fee:(NSString *(^)(void))fee
                                             paymentId:(NSString *(^)(void))paymentId
                                          confirmation:(NSString *(^)(void))confirmation
                                                 error:(NSString **)error;
+ (BOOL)isOwnDirectoryWithMode:(mode_t)mode owner:(uid_t)owner user:(uid_t)user;
+ (BOOL)enlargeSubaddressTableOfWallet:(void *)walletPtr toAccounts:(uint32_t)accounts;
+ (void *)loadUnsignedTxUR:(NSString *)urString wallet:(void *)walletPtr;
+ (void)disposeOfUnsignedTx:(void *)unsignedTx;
+ (void)closeWallet:(void *)walletPtr manager:(void *)walletManagerPtr;
+ (BOOL)mixInSystemEntropy;
+ (void)endProcess;
@end

#pragma mark - The one lock around monero_c

// Monero has state shared by all wallets that is not safe to use from two
// threads in the armv7 build. So there is one lock for the whole process, not
// one for each wallet: every call into monero_c, on any INKWallet, is made
// between INKLockMonero and INKUnlockMonero. The lock is recursive, so a call
// made from inside another on the same thread does not deadlock.
//
// Lock order. There are two locks:
//   1. sINKMoneroLock, held for as long as a monero_c call takes;
//   2. sINKPendingWorkMutex, held only to read or change that list.
// 2 may be taken while 1 is held. Never take 1 while holding 2.
//
// The main thread must never wait for 1: signing takes many seconds on the
// phone and the system kills an app that blocks for that long. What the main
// thread does with a wallet is to close it, by -requestClose or by releasing
// it, and to discard a transaction. None of these waits (see INKDoWhenFree).
// Everything else, including opening a wallet and -close, belongs on a
// background thread.
static NSRecursiveLock *sINKMoneroLock;
// How many times the thread holding sINKMoneroLock has taken it. Read and
// written only with that lock held.
static NSUInteger sINKMoneroLockDepth = 0;
static volatile int32_t sINKThreadsWaitingForMonero = 0;

// What to do as soon as no call is under way: closes and discards, as blocks,
// oldest first.
static pthread_mutex_t sINKPendingWorkMutex = PTHREAD_MUTEX_INITIALIZER;
static NSMutableArray *sINKPendingWork;

static void INKLockMonero(void) {
    if (![sINKMoneroLock tryLock]) {
        OSAtomicIncrement32Barrier(&sINKThreadsWaitingForMonero);
        [sINKMoneroLock lock];
        OSAtomicDecrement32Barrier(&sINKThreadsWaitingForMonero);
    }
    sINKMoneroLockDepth++;
}

static void (^INKTakePendingWork(void))(void) {
    pthread_mutex_lock(&sINKPendingWorkMutex);
    void (^work)(void) = [sINKPendingWork firstObject];
    if (work) [sINKPendingWork removeObjectAtIndex:0];
    pthread_mutex_unlock(&sINKPendingWorkMutex);
    return work;
}

static BOOL INKHasPendingWork(void) {
    pthread_mutex_lock(&sINKPendingWorkMutex);
    BOOL any = sINKPendingWork.count > 0;
    pthread_mutex_unlock(&sINKPendingWorkMutex);
    return any;
}

// Releases the lock once. At the end of the outermost call it first does the
// pending work, before another thread can start a call.
static void INKReleaseMonero(void) {
    if (sINKMoneroLockDepth == 1) {
        void (^work)(void) = nil;
        while ((work = INKTakePendingWork())) work();
    }
    sINKMoneroLockDepth--;
    [sINKMoneroLock unlock];
}

// Does the pending work now if no call is under way; never waits. If one is
// under way, its thread does it: the work was in the list before tryLock
// failed, and that thread looks at the list again after unlocking.
static void INKDoPendingWorkIfFree(void) {
    while (INKHasPendingWork() && [sINKMoneroLock tryLock]) {
        BOOL insideACall = sINKMoneroLockDepth > 0;
        sINKMoneroLockDepth++;
        INKReleaseMonero();
        // This thread is itself inside a call; the end of that call does it.
        if (insideACall) return;
    }
}

// For a thread that prepares something ahead of need: takes the lock once it is
// free and nobody else waits for it. The lock alone does not see to that. A thread
// that unlocks and locks again at once can get in before one that waits.
static void INKLockMoneroWhenNobodyWaits(void) {
    while (sINKThreadsWaitingForMonero > 0 || ![sINKMoneroLock tryLock]) {
        usleep(kINKLookAgainMicroseconds);
    }
    sINKMoneroLockDepth++;
}

static void INKUnlockMonero(void) {
    BOOL outermost = (sINKMoneroLockDepth == 1);
    INKReleaseMonero();
    // For work added after the list was emptied but before the unlock.
    if (outermost) INKDoPendingWorkIfFree();
}

// Does `work`, with the lock held, now or at the end of the call under way.
static void INKDoWhenFree(void (^work)(void)) {
    pthread_mutex_lock(&sINKPendingWorkMutex);
    [sINKPendingWork addObject:[work copy]];
    pthread_mutex_unlock(&sINKPendingWorkMutex);
    INKDoPendingWorkIfFree();
}

static void INKRequestClose(INKMoneroHandle *handle) {
    if (!handle) return;
    handle.closeRequested = YES;  // before the lock can become free
    INKDoWhenFree(^{ [handle close]; });
}

@implementation INKMoneroHandle {
    volatile int32_t _fillRequests;
}

// Every method is called with sINKMoneroLock held, except -isFirstRequestToFill.

// Opens a wallet with one of monero_c's functions. Returns NO on failure; the
// caller must then call -close, which disposes of whatever was made.
- (BOOL)openWith:(void *(^)(void *manager))open {
    self.walletManagerPtr = MONERO_WalletManagerFactory_getWalletManager();
    if (!self.walletManagerPtr) return NO;
    self.walletPtr = open(self.walletManagerPtr);
    if (!self.walletPtr) return NO;
    self.openStatus = MONERO_Wallet_status(self.walletPtr);
    return self.openStatus == kINKMoneroStatusOk;
}

// Enlarges the table of subaddresses, one account at a time, until it covers all
// it must. Every method that has monero_c look something up in the table calls
// this first and stops if it returns NO. Once the table is complete this does
// nothing. After a failure the next call goes on where this one stopped.
//
// It also returns NO, without a failure, when the wallet is to be closed. The rest
// can take ten seconds, and the wallet's secret keys must not stay in memory for
// that long after the app has gone to the background.
- (BOOL)completeSubaddressTable {
    self.subaddressTableFailed = NO;
    for (;;) {
        if (self.closeRequested) return NO;
        if (self.accountsInTable >= kINKSubaddressAccounts) return YES;
        if (![self addAccountToSubaddressTable]) {
            self.subaddressTableFailed = YES;
            return NO;
        }
    }
}

- (BOOL)addAccountToSubaddressTable {
    uint32_t accounts = self.accountsInTable + 1;
    if (![INKWallet enlargeSubaddressTableOfWallet:self.walletPtr toAccounts:accounts]) return NO;
    self.accountsInTable = accounts;
    return YES;
}

// One step of the same, ahead of need. Returns NO when there is no other to
// make: the table is complete, the wallet has been closed, or a step failed. The
// next operation that needs the table then makes the rest, or reports the failure.
- (BOOL)completeSubaddressTableFurther {
    if (!self.walletPtr || self.accountsInTable >= kINKSubaddressAccounts) return NO;
    // An operation has failed, and a step would clear the error before -lastError
    // has been asked for it.
    if (MONERO_Wallet_status(self.walletPtr) != kINKMoneroStatusOk) return NO;
    return [self addAccountToSubaddressTable] && self.accountsInTable < kINKSubaddressAccounts;
}

- (BOOL)isFirstRequestToFill {
    return OSAtomicIncrement32Barrier(&_fillRequests) == 1;
}

// Takes over a loaded transaction until -disposeOfKeptUnsignedTx.
- (void)keepUnsignedTx:(void *)unsignedTx details:(NSDictionary *)details {
    [self disposeOfKeptUnsignedTx];
    _unsignedTxPtr = unsignedTx;
    _unsignedTxDetails = details;
}

// Does nothing when no transaction is kept.
- (void)disposeOfKeptUnsignedTx {
    void *unsignedTx = _unsignedTxPtr;
    _unsignedTxPtr = NULL;
    _unsignedTxDetails = nil;
    if (unsignedTx) [INKWallet disposeOfUnsignedTx:unsignedTx];
}

// `details` always has both: see +unsignedTransactionDetailsForTxCount:....
- (void)rememberPayment:(NSDictionary *)details {
    if (!self.signedPayments) self.signedPayments = [NSMutableDictionary dictionary];
    NSString *address = details[@"recipientAddress"];
    NSMutableSet *amounts = self.signedPayments[address] ?: [NSMutableSet set];
    [amounts addObject:[details[@"amount"] copy]];
    self.signedPayments[address] = amounts;
}

- (INKEarlierPayment)earlierPaymentLike:(NSDictionary *)details {
    NSSet *amounts = self.signedPayments[details[@"recipientAddress"]];
    if (!amounts) return INKEarlierPaymentNone;
    return [amounts containsObject:details[@"amount"]] ? INKEarlierPaymentOfSameAmount : INKEarlierPaymentToSameAddress;
}

// Does nothing the second time.
- (void)close {
    // The transaction refers to the wallet, so it goes first.
    [self disposeOfKeptUnsignedTx];
    if (self.walletPtr) {
        // Close without storing: there is no file. monero_c then deletes the
        // wallet object, whose secret keys are scrubbed types in wallet2.
        [INKWallet closeWallet:self.walletPtr manager:self.walletManagerPtr];
        self.walletPtr = NULL;
        self.signedPayments = nil;
        // The state of Monero's random number generator outlives the wallet, and
        // leads back to every number drawn from it: the seed of a wallet made here,
        // and the secrets of each signature, from which the spend key follows.
        if (![INKWallet mixInSystemEntropy]) [INKWallet endProcess];
    }
    // The wallet manager is a process-wide singleton owned by monero_c; it is
    // not freed, only forgotten.
    self.walletManagerPtr = NULL;
}

@end

@implementation INKWallet

+ (void)initialize {
    if (self != [INKWallet class]) return;
    sINKMoneroLock = [[NSRecursiveLock alloc] init];
    sINKMoneroLock.name = @"INKWallet.monero";
    sINKPendingWork = [[NSMutableArray alloc] init];
}

+ (BOOL)isWorking {
    if (![sINKMoneroLock tryLock]) return YES;
    sINKMoneroLockDepth++;
    INKUnlockMonero(); // with the work that another thread could not do meanwhile
    return NO;
}

// Lets the tests see that a call is waiting rather than guess from its delay.
+ (NSUInteger)threadsWaitingForMonero {
    return (NSUInteger)sINKThreadsWaitingForMonero;
}

- (void *)walletPtr { return _handle.walletPtr; }
- (void *)walletManagerPtr { return _handle.walletManagerPtr; }

#pragma mark - Wallet files left in the temporary directory

+ (NSString *)temporaryWalletDirectory {
    return [NSTemporaryDirectory()
        stringByAppendingPathComponent:kINKTemporaryWalletDirectoryName];
}

// Decides from what lstat reports for the path of the temporary wallet
// directory (st_mode, st_uid) whether this process, running as `user`, may
// treat it as its own. Only a real directory that the user owns qualifies. A
// symbolic link could lead anywhere. A directory that someone else created at
// the path (on the phone its parent is shared) could be replaced with a symbolic
// link by its owner at any moment; one of ours cannot, while the parent is a
// sticky directory or writable by this user only.
+ (BOOL)isOwnDirectoryWithMode:(mode_t)mode owner:(uid_t)owner user:(uid_t)user {
    return S_ISDIR(mode) && owner == user;
}

+ (void)removeLeftoverTemporaryWalletFiles {
    NSString *directory = [self temporaryWalletDirectory];
    // Sweep only a directory of ours. A symbolic link at the path could point
    // anywhere, and what it points at is not ours to empty.
    struct stat info;
    if (lstat([directory fileSystemRepresentation], &info) != 0) {
        return;  // No directory yet: nothing was left.
    }
    if (![self isOwnDirectoryWithMode:info.st_mode owner:info.st_uid user:geteuid()]) {
        NSLog(@"[INKWallet] %@ is not a directory of ours; left alone", directory);
        return;
    }
    NSArray *names = [[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:directory error:nil];
    for (NSString *name in names) {
        // A leftover that cannot be removed is reported by name and skipped.
        if (!INKRemoveLeftoverItem([directory stringByAppendingPathComponent:name])) {
            NSLog(@"[INKWallet] could not remove leftover %@", name);
        }
    }
}

#pragma mark - Creation

// Opens the wallet with everything monero_c does for it under the one lock.
// When monero_c makes a wallet that did not open, `failed` is told its status.
- (instancetype)initReportingFailure:(void (^)(int status))failed
                              opener:(void *(^)(void *manager))open {
    self = [super init];
    if (self) {
        _handle = [[INKMoneroHandle alloc] init];
        INKLockMonero();
        BOOL opened = [_handle openWith:open];
        if (!opened) {
            if (failed && _handle.walletPtr) failed(_handle.openStatus);
            [_handle close];
        }
        INKUnlockMonero();
        if (!opened) return nil;
    }
    return self;
}

- (instancetype)initNewWalletWithPassword:(NSString *)password {
    (void)password;
    return [self initReportingFailure:nil opener:^void *(void *manager) {
        return MONERO_WalletManager_createWallet(manager, kINKNoWalletFile, kINKNoFilePassword,
            "English",
            0  // MAINNET
        );
    }];
}

- (instancetype)initFromMnemonic:(NSString *)mnemonic password:(NSString *)password {
    return [self initFromMnemonic:mnemonic password:password seedRejected:NULL];
}

- (instancetype)initFromMnemonic:(NSString *)mnemonic
                        password:(NSString *)password
                    seedRejected:(BOOL *)seedRejected {
    (void)password;
    if (seedRejected) *seedRejected = (mnemonic == nil);
    if (!mnemonic) return nil;  // monero_c crashes on NULL
    NSMutableData *seed = INKSecretBytes(mnemonic, YES);
    self = [self initReportingFailure:^(int status) {
        if (seedRejected) *seedRejected = (status == kINKMoneroStatusError);
    } opener:^void *(void *manager) {
        return MONERO_WalletManager_recoveryWallet(manager, kINKNoWalletFile, kINKNoFilePassword,
            seed.bytes ?: "",  // no bytes at all: refused, as no seed can be like that
            0,  // MAINNET
            0,  // restoreHeight
            1,  // kdfRounds
            ""  // seedOffset
        );
    }];
    INKZeroBytes(seed.mutableBytes, seed.length);
    return self;
}

- (instancetype)initFromKeys:(NSString *)address
                     viewKey:(NSString *)viewKey
                    spendKey:(NSString *)spendKey {
    if (!address || !viewKey || !spendKey) return nil;  // monero_c crashes on NULL
    NSMutableData *view = INKSecretBytes(viewKey, YES), *spend = INKSecretBytes(spendKey, YES);
    self = [self initReportingFailure:nil opener:^void *(void *manager) {
        return MONERO_WalletManager_createWalletFromKeys(manager, kINKNoWalletFile, kINKNoFilePassword,
            "English",
            0,  // MAINNET
            0,  // restoreHeight
            [address UTF8String],
            view.bytes ?: "",
            spend.bytes ?: "",
            1   // kdfRounds
        );
    }];
    INKZeroBytes(view.mutableBytes, view.length);
    INKZeroBytes(spend.mutableBytes, spend.length);
    return self;
}

#pragma mark - Key accessors (thread-safe)

- (NSString *)primaryAddress {
    INKLockMonero();
    NSString *result = nil;
    if (self.walletPtr) {
        result = INKTakeMoneroString(MONERO_Wallet_address(self.walletPtr, 0, 0), NO);
    }
    INKUnlockMonero();
    return result;
}

- (NSMutableString *)secretSpendKey {
    INKLockMonero();
    NSMutableString *result = nil;
    if (self.walletPtr) {
        result = INKTakeMoneroString(MONERO_Wallet_secretSpendKey(self.walletPtr), YES);
    }
    INKUnlockMonero();
    return result;
}

- (NSMutableString *)secretViewKey {
    INKLockMonero();
    NSMutableString *result = nil;
    if (self.walletPtr) {
        result = INKTakeMoneroString(MONERO_Wallet_secretViewKey(self.walletPtr), YES);
    }
    INKUnlockMonero();
    return result;
}

- (NSString *)publicSpendKey {
    INKLockMonero();
    NSString *result = nil;
    if (self.walletPtr) {
        result = INKTakeMoneroString(MONERO_Wallet_publicSpendKey(self.walletPtr), NO);
    }
    INKUnlockMonero();
    return result;
}

- (NSString *)publicViewKey {
    INKLockMonero();
    NSString *result = nil;
    if (self.walletPtr) {
        result = INKTakeMoneroString(MONERO_Wallet_publicViewKey(self.walletPtr), NO);
    }
    INKUnlockMonero();
    return result;
}

- (NSMutableString *)mnemonic {
    INKLockMonero();
    NSMutableString *result = nil;
    if (self.walletPtr) {
        result = INKTakeMoneroString(MONERO_Wallet_seed(self.walletPtr, ""), YES);
    }
    INKUnlockMonero();
    return result;
}

#pragma mark - Threads that prepare something ahead of need

+ (void)startAheadOfNeed:(SEL)selector with:(id)object name:(NSString *)name {
    NSThread *thread = [[NSThread alloc] initWithTarget:[INKWallet class] selector:selector object:object];
    thread.name = name;
    thread.stackSize = kINKMoneroStackSize;
    [thread start];
}

#pragma mark - The table of subaddresses

// Every enlargement goes through this method, so that the tests can replace it.
// Called with sINKMoneroLock held. monero_c clears its error status first, and
// sets it if it runs out of memory, for example (Scripts/patches/monero/0003).
+ (BOOL)enlargeSubaddressTableOfWallet:(void *)walletPtr toAccounts:(uint32_t)accounts {
    MONERO_Wallet_setSubaddressLookahead(walletPtr, accounts, kINKSubaddressesPerAccount);
    return MONERO_Wallet_status(walletPtr) == kINKMoneroStatusOk;
}

- (void)completeSubaddressTableInBackground {
    INKMoneroHandle *handle = _handle;
    if (!handle || ![handle isFirstRequestToFill]) return;
    // The thread has the handle and not this object, which can therefore be
    // released, and closes its wallet then.
    [INKWallet startAheadOfNeed:@selector(completeSubaddressTableOf:) with:handle name:@"INKWallet.subaddresses"];
}

// Takes the lock anew for each account, about a fifth of a second on the phone.
+ (void)completeSubaddressTableOf:(INKMoneroHandle *)handle {
    [NSThread setThreadPriority:kINKAheadOfNeedPriority];
    BOOL more = YES;
    while (more) {
        @autoreleasepool {
            INKLockMoneroWhenNobodyWaits();
            more = [handle completeSubaddressTableFurther];
            INKUnlockMonero();  // closes the wallet, if that was asked for meanwhile
        }
    }
}

#pragma mark - The word lists

+ (void)loadWordListsInBackground {
    if (OSAtomicIncrement32Barrier(&INKWordListRequests) != 1) return;
    [self startAheadOfNeed:@selector(loadWordLists) with:nil name:@"INKWallet.wordlists"];
}

// monero_c looks for the words of a seed in the lists of all languages, and reads
// them the first time. A "0" is in none, so it refuses these 25 as a seed before it
// makes anything of them, and the wallet it returns all the same is closed at once.
+ (void)loadWordLists {
    @autoreleasepool {
        [NSThread setThreadPriority:kINKAheadOfNeedPriority];
        NSString *words = [@"0" stringByPaddingToLength:25 * 2 - 1 withString:@" 0" startingAtIndex:0];
        (void)[[INKWallet alloc] initFromMnemonic:words password:@""];
    }
}

#pragma mark - Loading and disposing of unsigned transactions

// Who disposes of a loaded transaction. monero_c allocates one for every load,
// even when the QR could not be read, and it must be disposed of exactly once,
// before its wallet is closed. -parseUnsignedTransactionUR:, the only method that
// loads one, does so before it returns, unless it accepts the transaction and
// hands it to the INKMoneroHandle. The handle keeps at most one, and disposes of
// it when it is signed (whether or not that works), discarded or replaced, or
// when the wallet closes. It forgets the pointer first, so nothing can use it
// afterwards.
//
// Every load, disposal and close goes through these three methods, so that the
// tests can replace them to see each one and their order. All are called with
// sINKMoneroLock held.

+ (void *)loadUnsignedTxUR:(NSString *)urString wallet:(void *)walletPtr {
    return MONERO_Wallet_loadUnsignedTxUR(walletPtr, [urString UTF8String]);
}

+ (void)disposeOfUnsignedTx:(void *)unsignedTx {
    MONERO_UnsignedTransaction_dispose(unsignedTx);
}

+ (void)closeWallet:(void *)walletPtr manager:(void *)walletManagerPtr {
    MONERO_WalletManager_closeWallet(walletManagerPtr, walletPtr, false);
}

+ (BOOL)mixInSystemEntropy {
    return MONERO_addSystemEntropy();
}

// Nothing is lost by it: the wallet is closed, and a save that is under way
// replaces both files or neither. Monero does the same when it cannot be seeded.
+ (void)endProcess {
    NSLog(@"INKWallet: no random numbers from the system");
    _exit(1);
}

#pragma mark - Which unsigned-transaction sets may be shown and signed

// Decides from the values monero_c reports for a loaded set whether it may be
// shown and signed: only one transaction to one destination is accepted.
// Returns the details for the review screen, or nil with *error set.
//
// The recipient, amount, fee and payment ID are read in that order, each only
// once every earlier check has passed. `paymentId` returns @"" when there is
// none and nil when it could not be read. `confirmation` is monero_c's
// confirmation message, read only for a payment ID that looks short.
//
// A short (8-byte) payment ID reaches us in the clear: wallet2::dump_tx_to_str
// decrypts it for the unsigned set, and signing encrypts that same value for the
// recipient. The dummy that wallets add when there is no ID is all zeros there,
// which monero_c reports as no ID.
//
// monero_c pads a short ID with zeros to 32 bytes, so its digits are also those
// of a long ID that ends in 24 zero bytes. A hostile sender can make one: it
// would match the ID the user was given, but it is signed as a long ID, which
// the payee's wallet ignores. What tells them apart is the confirmation message,
// where monero_c writes "(<address> with encrypted payment id <16 digits>)" only
// for a short ID paid to an address that is not a subaddress. Nothing in that
// message is text the sender can choose. Without these words the set is refused.
//
// Not covered: monero_c looks only at the first nonce in the transaction. If
// that is not a payment ID, one in a later nonce is reported as no ID, and
// nothing else that monero_c returns tells the two apart. The payee's wallet
// looks only at the first one too, so it does not see that ID either.
//
// A short ID always comes from an integrated address, which cannot stand for a
// subaddress. A set with both was tampered with: it has the recipient's keys but
// pays them in a way the recipient's wallet does not find.
+ (NSDictionary *)unsignedTransactionDetailsForTxCount:(uint64_t)txCount
                                             recipient:(NSString *(^)(void))recipient
                                                amount:(NSString *(^)(void))amount
                                                   fee:(NSString *(^)(void))fee
                                             paymentId:(NSString *(^)(void))paymentId
                                          confirmation:(NSString *(^)(void))confirmation
                                                 error:(NSString **)error {
    if (error) *error = nil;
    if (txCount == 0) return INKRefuseUnsignedTx(kINKEmptyTxError, error);
    if (txCount > 1) return INKRefuseUnsignedTx(kINKSplitTxError, error);

    // One address per transaction: that transaction's first destination.
    NSString *recipientAddress = recipient();
    if (recipientAddress.length == 0) return INKRefuseUnsignedTx(kINKNoRecipientError, error);
    if ((recipientAddress.length != kINKAddressLength
            && recipientAddress.length != kINKIntegratedAddressLength)
            || !INKHasOnly(kINKBase58Digits, recipientAddress)) {
        return INKRefuseUnsignedTx(kINKAddressError, error);
    }

    // One amount per destination, so a separator means several destinations.
    NSString *amountPico = amount();
    if (amountPico.length == 0) return INKRefuseUnsignedTx(kINKNoRecipientError, error);
    if ([amountPico rangeOfString:kINKListSeparator].location != NSNotFound) {
        return INKRefuseUnsignedTx(kINKSeveralRecipientsError, error);
    }

    // One fee per transaction.
    NSString *feePico = fee();
    if (feePico.length == 0) return INKRefuseUnsignedTx(kINKEmptyTxError, error);

    NSString *fullPaymentId = paymentId();
    if (!fullPaymentId || (fullPaymentId.length > 0
            && (fullPaymentId.length != kINKLongPaymentIdLength
                || !INKHasOnly(kINKHexDigits, fullPaymentId)))) {
        return INKRefuseUnsignedTx(kINKPaymentIdError, error);
    }

    NSMutableDictionary *details = [@{
        @"amount": amountPico,
        @"fee": feePico,
        @"txCount": @(txCount),
        @"recipientAddress": recipientAddress
    } mutableCopy];
    if (fullPaymentId.length > 0) {
        details[@"paymentId"] = fullPaymentId;
        if (INKHasOnly(@"0", [fullPaymentId substringFromIndex:kINKShortPaymentIdLength])) {
            if ([recipientAddress hasPrefix:kINKSubaddressPrefix]) {
                return INKRefuseUnsignedTx(kINKSubaddressPaymentIdError, error);
            }
            NSString *shortPaymentId = [fullPaymentId substringToIndex:kINKShortPaymentIdLength];
            NSString *confirmed = [NSString stringWithFormat:@"(%@ with encrypted payment id %@)",
                recipientAddress, shortPaymentId];
            NSString *message = confirmation();
            if (!message || [message rangeOfString:confirmed].location == NSNotFound) {
                return INKRefuseUnsignedTx(kINKUnconfirmedPaymentIdError, error);
            }
            details[@"paymentId"] = shortPaymentId;
        }
    }
    return [details copy];
}

// Runs the check above on a loaded set, reading the values from monero_c
// only as the check asks for them. Returns the details, or nil with
// lastSignError set. Parsing calls this before anything is shown and signing
// again before it signs, so signing can never accept a set that parse refuses.
// Called with sINKMoneroLock held.
- (NSDictionary *)checkedDetailsOfUnsignedTx:(void *)unsignedTx {
    NSString *error = nil;
    NSDictionary *details = [INKWallet
        unsignedTransactionDetailsForTxCount:MONERO_UnsignedTransaction_txCount(unsignedTx)
        recipient:^NSString *{
            return INKTakeMoneroString(MONERO_UnsignedTransaction_recipientAddress(
                unsignedTx, [kINKListSeparator UTF8String]), NO);
        }
        amount:^NSString *{
            return INKTakeMoneroString(MONERO_UnsignedTransaction_amount(
                unsignedTx, [kINKListSeparator UTF8String]), NO);
        }
        fee:^NSString *{
            return INKTakeMoneroString(MONERO_UnsignedTransaction_fee(
                unsignedTx, [kINKListSeparator UTF8String]), NO);
        }
        paymentId:^NSString *{
            const char *cstr = MONERO_UnsignedTransaction_paymentId(
                unsignedTx, [kINKListSeparator UTF8String]);
            if (cstr && cstr[0] == '\0') return @"";
            return INKTakeMoneroString(cstr, NO);
        }
        confirmation:^NSString *{
            return INKTakeMoneroString(MONERO_UnsignedTransaction_confirmationMessage(unsignedTx), NO);
        }
        error:&error];
    if (!details) self.lastSignError = error;
    return details;
}

#pragma mark - Transaction operations (thread-safe)

- (NSString *)signLoadedUnsignedTransactionShownAs:(NSDictionary *)shown {
    INKLockMonero();
    NSString *result = nil;
    self.lastSignError = nil;
    void *unsignedTx = _handle.unsignedTxPtr;
    if (unsignedTx) {
        // Read the details again: only what the user was shown may be signed.
        NSDictionary *details = [self checkedDetailsOfUnsignedTx:unsignedTx];
        if (details && ![details isEqualToDictionary:shown]) {
            self.lastSignError = kINKNotTheShownTxError;
        } else if (details && ![_handle completeSubaddressTable]) {
            if (_handle.subaddressTableFailed) self.lastSignError = kINKSubaddressTableError;
        } else if (details) {
            result = INKTakeMoneroString(MONERO_UnsignedTransaction_signUR(unsignedTx, 130), NO);
            if (result) {
                [_handle rememberPayment:details];
            }
        }
        if (!result && !self.lastSignError) {
            NSString *err = INKTakeMoneroString(MONERO_UnsignedTransaction_errorString(unsignedTx), NO);
            if (err) {
                self.lastSignError = INKReadableError(err);
                NSLog(@"signLoadedUnsignedTransaction failed: %@", self.lastSignError);
            }
        }
        [_handle disposeOfKeptUnsignedTx];
    } else {
        self.lastSignError = kINKNothingToSignError;
    }
    INKUnlockMonero();
    return result;
}

- (NSDictionary *)parseUnsignedTransactionUR:(NSString *)urString {
    INKLockMonero();
    NSDictionary *result = nil;
    self.lastSignError = nil;
    if (self.walletPtr && urString) {
        // Whatever this QR turns out to be, it replaces the transaction kept.
        [_handle disposeOfKeptUnsignedTx];
        if (!INKIsUnsignedTransactionUR(urString)) {
            self.lastSignError = kINKNotUnsignedTxError;
        } else if (![_handle completeSubaddressTable]) {
            if (_handle.subaddressTableFailed) self.lastSignError = kINKSubaddressTableError;
        } else {
            void *unsignedTx = [INKWallet loadUnsignedTxUR:urString wallet:self.walletPtr];
            if (unsignedTx && MONERO_UnsignedTransaction_status(unsignedTx) == 0) {
                // When the set is refused, lastSignError says why.
                result = [self checkedDetailsOfUnsignedTx:unsignedTx];
            } else if (unsignedTx) {
                self.lastSignError = INKReadableError(INKTakeMoneroString(
                    MONERO_UnsignedTransaction_errorString(unsignedTx), NO));
            }
            if (result) {
                // For -signLoadedUnsignedTransactionShownAs:.
                [_handle keepUnsignedTx:unsignedTx details:result];
            } else if (unsignedTx) {
                [INKWallet disposeOfUnsignedTx:unsignedTx];
            }
        }
    }
    INKUnlockMonero();
    return result;
}

- (INKEarlierPayment)earlierPaymentLike:(NSDictionary *)details {
    if (!details) return INKEarlierPaymentNone;
    INKLockMonero();
    INKEarlierPayment result = [_handle earlierPaymentLike:details];
    INKUnlockMonero();
    return result;
}

- (void)discardUnsignedTransaction:(NSDictionary *)details {
    INKMoneroHandle *handle = _handle;
    if (!details) return;
    INKDoWhenFree(^{
        if (handle.unsignedTxDetails == details) [handle disposeOfKeptUnsignedTx];
    });
}

#pragma mark - Key image / output sync (thread-safe)

- (NSString *)exportKeyImagesUR:(NSUInteger)maxFragmentLength {
    INKLockMonero();
    NSString *result = nil;
    if (self.walletPtr && [_handle completeSubaddressTable]) {
        result = INKTakeMoneroString(
            MONERO_Wallet_exportKeyImagesUR(self.walletPtr, (size_t)maxFragmentLength, true), NO);
    }
    INKUnlockMonero();
    return result;
}

- (BOOL)importKeyImagesUR:(NSString *)urString {
    INKLockMonero();
    BOOL result = NO;
    if (self.walletPtr && urString) {
        result = MONERO_Wallet_importKeyImagesUR(self.walletPtr, [urString UTF8String]);
    }
    INKUnlockMonero();
    return result;
}

- (NSString *)exportOutputsUR:(NSUInteger)maxFragmentLength {
    INKLockMonero();
    NSString *result = nil;
    if (self.walletPtr) {
        result = INKTakeMoneroString(
            MONERO_Wallet_exportOutputsUR(self.walletPtr, (size_t)maxFragmentLength, true), NO);
    }
    INKUnlockMonero();
    return result;
}

- (BOOL)importOutputsUR:(NSString *)urString {
    INKLockMonero();
    BOOL result = NO;
    if (self.walletPtr && urString && [_handle completeSubaddressTable]) {
        result = MONERO_Wallet_importOutputsUR(self.walletPtr, [urString UTF8String]);
        if (result) self.outputsImported = YES;
    }
    INKUnlockMonero();
    return result;
}

#pragma mark - Error info (thread-safe)

- (NSString *)lastError {
    INKLockMonero();
    NSString *result = nil;
    if (!self.walletPtr) {
        result = @"wallet is nil";
    } else if (_handle.subaddressTableFailed) {
        result = kINKSubaddressTableError;
    } else {
        int status = MONERO_Wallet_status(self.walletPtr);
        if (status != 0) {
            NSString *err = INKTakeMoneroString(MONERO_Wallet_errorString(self.walletPtr), NO);
            result = INKReadableError(err) ?: [NSString stringWithFormat:@"status=%d", status];
        }
    }
    INKUnlockMonero();
    return result;
}

+ (BOOL)scanningAgainMayHelpAfter:(NSString *)error {
    return ![@[kINKFormatError, kINKSubaddressesError, kINKPlaceholdersError, kINKUnknownOutputError,
               kINKSubaddressTableError]
        containsObject:error ?: @""];
}

#pragma mark - Cleanup

- (void)close {
    INKLockMonero();
    [_handle close];
    INKUnlockMonero();
}

- (void)requestClose {
    INKRequestClose(_handle);
}

- (void)requestCloseThen:(void (^)(void))closed {
    INKRequestClose(_handle);
    INKDoWhenFree(closed);  // after the close, as the oldest goes first
}

// Often on the main thread, so this must not wait for another wallet's call.
- (void)dealloc {
    INKRequestClose(_handle);
}

@end
