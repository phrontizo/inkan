// INKExportKeyImagesViewController.h
// Exports key images to Cake Wallet via animated QR code.
#import <UIKit/UIKit.h>

@class INKWallet;

@interface INKExportKeyImagesViewController : UIViewController

@property (nonatomic, strong) INKWallet *wallet;

@end
