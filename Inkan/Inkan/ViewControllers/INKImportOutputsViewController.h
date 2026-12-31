// INKImportOutputsViewController.h
// Scans outputs from Cake Wallet to update the signer's output set.
#import <UIKit/UIKit.h>

@class INKWallet;

@interface INKImportOutputsViewController : UIViewController

@property (nonatomic, strong) INKWallet *wallet;

/// What to tell the user about the wallet's `error` after a refused import.
+ (NSString *)messageForImportError:(NSString *)error;

@end
