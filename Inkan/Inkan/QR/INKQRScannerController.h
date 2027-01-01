// Inkan/Inkan/QR/INKQRScannerController.h
#import <UIKit/UIKit.h>

/// What the screens say to a code of too many parts.
extern NSString *const INKTooManyPartsMessage;

@protocol INKQRScannerDelegate <NSObject>
- (void)scannerDidDetectQRCode:(NSString *)content;
- (void)scannerDidCompleteURPayload:(NSString *)fullPayload;
/// A frame was taken. Says nothing of a frame that was refused, or that may be a
/// stray of another code.
- (void)scannerDidUpdateProgress:(float)progress;
/// A frame of a code of more than INKURMaximumParts parts. Scanning goes on, and
/// each such frame is reported.
- (void)scannerDidRefuseTooManyParts;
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
