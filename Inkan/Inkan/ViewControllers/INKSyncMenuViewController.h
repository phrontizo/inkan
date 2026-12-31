// INKSyncMenuViewController.h
// Menu for syncing the air-gapped signer with Cake Wallet.
#import <UIKit/UIKit.h>

@class INKWallet;

@interface INKSyncMenuViewController : UIViewController

@property (nonatomic, strong) INKWallet *wallet;

@end
