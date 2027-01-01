#import <Foundation/Foundation.h>

/// What a payment has in common with those signed before it. Fee and payment ID may
/// differ in each case.
typedef NS_ENUM(NSInteger, INKEarlierPayment) {
    INKEarlierPaymentNone,
    INKEarlierPaymentToSameAddress, // with another amount
    INKEarlierPaymentOfSameAmount,  // and to the same address
};

@interface INKWallet : NSObject

// Creation
//
// The wallet exists in memory only: monero_c writes no file for it, whichever
// initialiser is used. The password is ignored, as there is nothing to encrypt.
- (instancetype)initNewWalletWithPassword:(NSString *)password;
- (instancetype)initFromMnemonic:(NSString *)mnemonic password:(NSString *)password;
// The same, and says why there is no wallet: *seedRejected is YES when monero_c
// refused the seed itself (an unknown word or a wrong checksum), and NO when
// the wallet could not be opened for any other reason.
- (instancetype)initFromMnemonic:(NSString *)mnemonic
                        password:(NSString *)password
                    seedRejected:(BOOL *)seedRejected;
- (instancetype)initFromKeys:(NSString *)address
                     viewKey:(NSString *)viewKey
                    spendKey:(NSString *)spendKey;

// Keys (hex-encoded strings) — read from the wallet handle on each call, not cached.
// The secret ones and the seed are mutable, so that the caller can overwrite them
// with INKZeroString when it is done. Hand them on without copying them.
@property (nonatomic, readonly) NSString *primaryAddress;
@property (nonatomic, readonly) NSMutableString *secretSpendKey;
@property (nonatomic, readonly) NSMutableString *secretViewKey;
@property (nonatomic, readonly) NSString *publicSpendKey;
@property (nonatomic, readonly) NSString *publicViewKey;
/// All words in full, whatever the wallet was opened from.
@property (nonatomic, readonly) NSMutableString *mnemonic;

// Transaction signing (UR-encoded strings). Only a set of exactly one
// transaction to exactly one destination is shown or signed; anything else
// returns nil with lastSignError saying why.
//
// The details are strings under "recipientAddress" (95 characters, or 106 for an
// integrated address), "amount" and "fee" (piconero), the number "txCount", and,
// only when the transaction has one, "paymentId": 16 hex digits for a short
// payment ID or 64 for a long one. A payment ID that only looks short, or a
// short one for a subaddress, is refused.
- (NSDictionary *)parseUnsignedTransactionUR:(NSString *)urString;
// Signs the transaction -parseUnsignedTransactionUR: loaded. `shown` is what the
// user was shown: the details that method returned. Nothing is signed unless the
// loaded transaction still has exactly these details. Whatever the result, the
// transaction is dropped and must be loaded again to be signed.
- (NSString *)signLoadedUnsignedTransactionShownAs:(NSDictionary *)shown;
// Whether a payment like this one has been signed since the wallet was opened. This is
// remembered in memory only, and forgotten when the wallet is closed. It may wait for
// a call under way.
- (INKEarlierPayment)earlierPaymentLike:(NSDictionary *)details;
// Drops the parsed transaction these details describe, when it will not be
// signed. `details` is the very object -parseUnsignedTransactionUR: returned;
// if that transaction has been signed or replaced since, nothing happens.
- (void)discardUnsignedTransaction:(NSDictionary *)details;

// Key image sync (UR-encoded strings)
- (NSString *)exportKeyImagesUR:(NSUInteger)maxFragmentLength;
- (BOOL)importKeyImagesUR:(NSString *)urString;

// Output sync (UR-encoded strings)
- (NSString *)exportOutputsUR:(NSUInteger)maxFragmentLength;
- (BOOL)importOutputsUR:(NSString *)urString;
// YES once -importOutputsUR: has succeeded. The wallet is made anew from the seed
// at every unlock and knows no outputs then. Never waits for a call under way.
@property (atomic, readonly) BOOL outputsImported;

// Error info from last failed operation
- (NSString *)lastError;

/// NO when scanning the same outputs or transaction again would end with the same `error`.
+ (BOOL)scanningAgainMayHelpAfter:(NSString *)error;

// Error from last failed sign/parse operation (transaction-level error)
// Atomic: it is read without the lock that is held while it is set.
@property (atomic, readonly, copy) NSString *lastSignError;

// Threads
//
// Only one thread at a time is ever inside monero_c, whichever wallets are
// involved: every method above, and every initialiser, waits for a call under
// way on any other thread to finish. That can take many seconds, so call them
// on a background thread, with a 4MB stack. A call made from inside another on
// the same thread does not wait.
//
// The main thread may call +isWorking, +loadWordListsInBackground,
// -completeSubaddressTableInBackground, -requestClose, -requestCloseThen: and
// -discardUnsignedTransaction:, and may release an INKWallet. All of these return
// at once.

// The first wallet that a process opens from a seed has monero_c read its word
// lists, which takes the phone more than two seconds. This has them read ahead of
// need, on a thread of its own with a low priority. No secret is involved, and
// nothing is left but the lists. Opening a wallet meanwhile waits for it, as for
// any call. Only the first call in a process does anything.
+ (void)loadWordListsInBackground;

// A wallet opens without the table in which monero_c looks up its subaddresses.
// Making it takes the phone about ten seconds. This has it made ahead of need, on a
// thread of its own that lets every other call go first. It stops when the wallet
// is closed or released. Only the first call for a wallet does anything.
//
// Nothing depends on it: importing outputs, loading or signing a transaction and
// exporting key images make whatever is still missing before they do anything else.
// If that fails, the method fails, and lastError or lastSignError says so. It also
// fails, without such an error, when the wallet is asked to close meanwhile.
- (void)completeSubaddressTableInBackground;

// Whether a call into monero_c is under way, on any wallet. Never waits.
+ (BOOL)isWorking;

// Closes the wallet now if no call is under way on any wallet. Otherwise the
// thread making that call closes it as soon as the call ends. Closing erases the
// wallet's secret keys. This is for the main thread, which must not wait: iOS ends
// an app whose main thread takes too long, also on the way to the background.
- (void)requestClose;

// The same, and calls `closed` once the wallet is closed, on whichever thread
// closed it.
- (void)requestCloseThen:(void (^)(void))closed;

// Closes the wallet, waiting for a call under way to finish first. The wallet's
// secret keys are erased.
- (void)close;

// Wallet files left in the temporary directory
//
// The app has monero_c write no wallet files. This directory is the place for
// them if a version ever does (a file named by a random UUID, its .keys and
// sometimes .address.txt): a subdirectory of NSTemporaryDirectory(). On the phone
// the app is not sandboxed, so NSTemporaryDirectory() itself is shared with other
// programs. Nothing is written there, and nothing needs the directory.
+ (NSString *)temporaryWalletDirectory;

// Removes everything left in +temporaryWalletDirectory by a process
// that died with a wallet open. Regular files are overwritten and
// unlinked. Nothing outside the directory is touched and no symbolic link is
// followed. A leftover that cannot be removed is logged by name and skipped.
//
// The app calls this once, first thing in
// application:didFinishLaunchingWithOptions:.
+ (void)removeLeftoverTemporaryWalletFiles;

@end
