// INKScanTransactionViewController.h
// Scans an animated QR code containing an unsigned Monero transaction.
#import <UIKit/UIKit.h>

@class INKWallet;

@interface INKScanTransactionViewController : UIViewController

@property (nonatomic, strong) INKWallet *wallet;

@end
