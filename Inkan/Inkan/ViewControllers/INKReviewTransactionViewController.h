// INKReviewTransactionViewController.h
// Displays transaction details for user review before signing.
#import <UIKit/UIKit.h>

@class INKWallet;

@interface INKReviewTransactionViewController : UIViewController

/// Raw UR payload received from the scanner.
@property (nonatomic, copy) NSString *urPayload;

@property (nonatomic, strong) INKWallet *wallet;

/// Convert a piconero string to XMR using string-based decimal shifting (no floating-point).
/// Returns a string with 12 decimal places (e.g. "1.000000000000").
+ (NSString *)xmrStringFromPiconeroString:(NSString *)piconero;

/// Add two piconero strings using digit-by-digit addition (no floating-point).
+ (NSString *)addPiconeroString:(NSString *)a toString:(NSString *)b;

/// Shows a transaction, given the details the wallet returned for it, and allows
/// it to be signed. Only a transaction with these details is then signed.
- (void)displayTransactionInfo:(NSDictionary *)info;

@end
