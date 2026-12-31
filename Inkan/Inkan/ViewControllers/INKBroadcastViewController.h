// INKBroadcastViewController.h
// Displays the signed transaction as an animated QR code for broadcast.
#import <UIKit/UIKit.h>

@interface INKBroadcastViewController : UIViewController

/// Signed transaction data (UR string or placeholder).
@property (nonatomic, copy) NSString *signedPayload;

@end
