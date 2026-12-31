// Inkan/Inkan/QR/INKQRScannerController.h
#import <UIKit/UIKit.h>

@protocol INKQRScannerDelegate <NSObject>
- (void)scannerDidDetectQRCode:(NSString *)content;
- (void)scannerDidCompleteURPayload:(NSString *)fullPayload;
- (void)scannerDidUpdateProgress:(float)progress;
@end

@interface INKQRScannerController : UIViewController

@property (nonatomic, weak) id<INKQRScannerDelegate> delegate;

- (void)startScanning;
- (void)stopScanning;

// Process a QR code string (extracted for testability).
// Called internally from AVCaptureMetadataOutput callback. Ignores anything that
// is not a UR.
- (void)processQRContent:(NSString *)content;

@end
