// Inkan/Inkan/QR/INKAnimatedQRView.h
#import <UIKit/UIKit.h>

@interface INKAnimatedQRView : UIView

// Start animating a UR-encoded payload. Accepts pre-split UR fragments
// and cycles through them as QR codes at ~3.5 fps (standard animated QR frame rate).
- (void)startAnimatingWithURParts:(NSArray *)urParts;
- (void)stopAnimating;

@property (nonatomic, readonly) NSUInteger currentFrame;
@property (nonatomic, readonly) NSUInteger totalFrames;
@property (nonatomic, readonly, getter=isAnimating) BOOL animating;

@end
