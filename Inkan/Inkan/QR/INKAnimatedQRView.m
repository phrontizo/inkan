// Inkan/Inkan/QR/INKAnimatedQRView.m
#import "INKAnimatedQRView.h"
#import <CoreImage/CoreImage.h>

static const NSTimeInterval kFrameInterval = 0.286;  // ~3.5 fps — standard animated QR frame rate
static const NSUInteger kMaxCachedFrames = 32;

@interface INKAnimatedQRView ()
@property (nonatomic, strong) NSArray *urParts;
@property (nonatomic, assign) NSUInteger currentFrame;
@property (nonatomic, assign) NSUInteger totalFrames;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, strong) UIImageView *qrImageView;
@property (nonatomic, strong) CIFilter *qrFilter;
@property (nonatomic, strong) CIContext *ciContext;
@property (nonatomic, strong) NSMutableDictionary *frameCache;  // index -> UIImage
@property (nonatomic, strong) NSMutableArray *cacheOrder;       // LRU eviction order
@end

@implementation INKAnimatedQRView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor whiteColor];
        self.qrImageView = [[UIImageView alloc] initWithFrame:self.bounds];
        self.qrImageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.qrImageView.contentMode = UIViewContentModeScaleAspectFit;
        [self addSubview:self.qrImageView];
    }
    return self;
}

- (void)startAnimatingWithURParts:(NSArray *)urParts {
    [self stopAnimating];
    self.urParts = urParts;
    self.totalFrames = urParts.count;
    self.currentFrame = 0;
    [self clearCache];

    if (self.totalFrames == 0) {
        return;
    }

    self.qrFilter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    self.ciContext = [CIContext contextWithOptions:nil];

    if (self.totalFrames == 1) {
        [self displayFrame:0];
        return;
    }

    [self displayFrame:0];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:kFrameInterval
                                                  target:self
                                                selector:@selector(advanceFrame)
                                                userInfo:nil
                                                 repeats:YES];
}

- (void)stopAnimating {
    [self.timer invalidate];
    self.timer = nil;
}

- (BOOL)isAnimating {
    return self.timer != nil;
}

- (void)advanceFrame {
    self.currentFrame = (self.currentFrame + 1) % self.totalFrames;
    [self displayFrame:self.currentFrame];
}

- (void)clearCache {
    self.frameCache = nil;
    self.cacheOrder = nil;
    self.qrFilter = nil;
    self.ciContext = nil;
}

- (UIImage *)renderFrameAtIndex:(NSUInteger)index {
    if (index >= self.totalFrames) {
        return nil;
    }

    // Check cache first
    NSNumber *key = @(index);
    UIImage *cached = self.frameCache[key];
    if (cached) {
        // Move to end of LRU order (most recently used)
        [self.cacheOrder removeObject:key];
        [self.cacheOrder addObject:key];
        return cached;
    }

    // Render the frame
    CGFloat targetSize = self.bounds.size.width;  // 1x: QR modules are binary, nearest-neighbour scales perfectly
    NSString *urPart = self.urParts[index];
    NSData *data = [urPart dataUsingEncoding:NSUTF8StringEncoding];

    [self.qrFilter setValue:data forKey:@"inputMessage"];
    [self.qrFilter setValue:@"L" forKey:@"inputCorrectionLevel"];

    CIImage *ciImage = self.qrFilter.outputImage;
    UIImage *result = nil;

    if (!ciImage) {
        // Placeholder: blank white image for failed QR generation
        CGFloat placeholderSize = targetSize > 0 ? targetSize : 1;
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(placeholderSize, placeholderSize), YES, 1.0);
        [[UIColor whiteColor] setFill];
        UIRectFill(CGRectMake(0, 0, placeholderSize, placeholderSize));
        result = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
    } else {
        CGFloat scale = targetSize / ciImage.extent.size.width;
        CIImage *scaled = [ciImage imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];

        CGImageRef cgImage = [self.ciContext createCGImage:scaled fromRect:scaled.extent];
        if (cgImage) {
            // Use kCGInterpolationNone for pixel-perfect QR rendering
            UIGraphicsBeginImageContextWithOptions(CGSizeMake(targetSize, targetSize), YES, 1.0);
            CGContextRef bitmapCtx = UIGraphicsGetCurrentContext();
            CGContextSetInterpolationQuality(bitmapCtx, kCGInterpolationNone);
            CGContextDrawImage(bitmapCtx, CGRectMake(0, 0, targetSize, targetSize), cgImage);
            result = UIGraphicsGetImageFromCurrentImageContext();
            UIGraphicsEndImageContext();
            CGImageRelease(cgImage);
        } else {
            // Placeholder: blank white image when createCGImage fails (e.g. memory pressure)
            CGFloat placeholderSize = targetSize > 0 ? targetSize : 1;
            UIGraphicsBeginImageContextWithOptions(CGSizeMake(placeholderSize, placeholderSize), YES, 1.0);
            [[UIColor whiteColor] setFill];
            UIRectFill(CGRectMake(0, 0, placeholderSize, placeholderSize));
            result = UIGraphicsGetImageFromCurrentImageContext();
            UIGraphicsEndImageContext();
        }
    }

    if (result) {
        // Lazily initialize cache structures
        if (!self.frameCache) {
            self.frameCache = [NSMutableDictionary dictionaryWithCapacity:kMaxCachedFrames];
            self.cacheOrder = [NSMutableArray arrayWithCapacity:kMaxCachedFrames];
        }

        // Evict oldest if at capacity
        while (self.cacheOrder.count >= kMaxCachedFrames) {
            NSNumber *evictKey = self.cacheOrder[0];
            [self.frameCache removeObjectForKey:evictKey];
            [self.cacheOrder removeObjectAtIndex:0];
        }

        self.frameCache[key] = result;
        [self.cacheOrder addObject:key];
    }

    return result;
}

- (void)displayFrame:(NSUInteger)index {
    if (index < self.totalFrames) {
        UIImage *frame = [self renderFrameAtIndex:index];
        if (frame) {
            self.qrImageView.image = frame;
        }
    }
}

- (void)willMoveToWindow:(UIWindow *)newWindow {
    [super willMoveToWindow:newWindow];
    if (!newWindow) {
        [self stopAnimating];
        [self clearCache];
    }
}

- (void)dealloc {
    [self stopAnimating];
    [self clearCache];
}

@end
