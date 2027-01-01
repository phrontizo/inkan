// Inkan/Inkan/QR/INKQRScannerController.m
#import "INKQRScannerController.h"
#import "INKURBridge.h"
#import <AVFoundation/AVFoundation.h>

NSString *const INKTooManyPartsMessage = @"This code is too long for Inkan:\nit has more than 5000 parts.";

@interface INKQRScannerController () <AVCaptureMetadataOutputObjectsDelegate>
@property (nonatomic, strong) AVCaptureSession *captureSession;
@property (nonatomic, strong) AVCaptureVideoPreviewLayer *previewLayer;
@property (nonatomic, strong) INKURBridge *urDecoder;
/// A decoder keeps to the type and the number of parts of the first frame it
/// got. This one holds the frames of another code that urDecoder has refused,
/// in case the user has moved on to that code.
@property (nonatomic, strong) INKURBridge *candidate;
@property (nonatomic, copy)   NSString *candidateFrame;
@property (nonatomic, assign) BOOL completed;
@end

@implementation INKQRScannerController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];

    AVCaptureDevice *device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
    if (!device) return [self showNoCamera];

    NSError *error = nil;
    AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&error];
    if (!input) return [self showNoCamera];

    self.captureSession = [[AVCaptureSession alloc] init];
    [self.captureSession addInput:input];

    AVCaptureMetadataOutput *output = [[AVCaptureMetadataOutput alloc] init];
    [self.captureSession addOutput:output];
    [output setMetadataObjectsDelegate:self queue:dispatch_get_main_queue()];
    output.metadataObjectTypes = @[AVMetadataObjectTypeQRCode];

    self.previewLayer = [AVCaptureVideoPreviewLayer layerWithSession:self.captureSession];
    self.previewLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
    self.previewLayer.frame = self.view.bounds;
    [self.view.layer addSublayer:self.previewLayer];
}

- (void)showNoCamera {
    UILabel *label = [[UILabel alloc] init];
    label.text = @"The camera is not available. Check Settings, General, Restrictions.";
    label.font = [UIFont systemFontOfSize:14.0];
    label.textColor = [UIColor whiteColor];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    // The middle of the targeting frame that the screens lay over this view
    CGRect bounds = self.view.bounds;
    label.frame = CGRectMake(CGRectGetMidX(bounds) - 90.0, CGRectGetMidY(bounds) - 70.0, 180.0, 80.0);
    [self.view addSubview:label];
}

- (void)startScanning {
    self.urDecoder = [[INKURBridge alloc] init];
    self.candidate = nil;
    self.completed = NO;
    [self.captureSession startRunning];
}

- (void)stopScanning {
    [self.captureSession stopRunning];
}

- (void)captureOutput:(AVCaptureOutput *)captureOutput
    didOutputMetadataObjects:(NSArray *)metadataObjects
              fromConnection:(AVCaptureConnection *)connection {

    @try {
    for (AVMetadataMachineReadableCodeObject *obj in metadataObjects) {
        if (![obj.type isEqualToString:AVMetadataObjectTypeQRCode]) continue;
        NSString *content = obj.stringValue;
        if (!content || content.length == 0) continue;
        [self processQRContent:content];
        if (self.completed) return;
    }
    } @catch (NSException *e) {
        // Swallow exception to prevent crash during QR scanning callback.
        // AVFoundation metadata callbacks can throw on malformed QR data.
        (void)e;
    }
}

- (void)processQRContent:(NSString *)content {
    if (!content || content.length == 0) return;
    if (self.completed) return;
    if (!self.urDecoder) self.urDecoder = [[INKURBridge alloc] init];

    [self.delegate scannerDidDetectQRCode:content];

    BOOL isUR = (content.length >= 3 &&
                 [content rangeOfString:@"ur:"
                                options:NSCaseInsensitiveSearch
                                  range:NSMakeRange(0, 3)].location == 0);
    if (!isUR) return;

    if ([INKURBridge hasTooManyParts:content]) {
        self.candidate = nil;
        [self.delegate scannerDidRefuseTooManyParts];
        return;
    }

    if ([self.urDecoder receivePart:content]) {
        self.candidate = nil;
    } else if (![self offerToCandidate:content]) {
        return;
    }

    if (![self.urDecoder isComplete]) {
        [self.delegate scannerDidUpdateProgress:[self.urDecoder progress]];
        return;
    }
    NSString *result = [self.urDecoder resultURString];
    if (!result) {
        // The parts do not make a whole. Start again.
        self.urDecoder = [[INKURBridge alloc] init];
        [self.delegate scannerDidUpdateProgress:0.0f];
        return;
    }
    self.completed = YES;
    [self.delegate scannerDidUpdateProgress:[self.urDecoder progress]];
    [self stopScanning];
    [self.delegate scannerDidCompleteURPayload:result];
}

/// Two frames of the same other code in a row, and it takes the place of the
/// present one. A single one may be a stray. YES if the code has changed over.
///
/// The same happens when urDecoder has taken all the mixtures it can: the next
/// two make a new start.
- (BOOL)offerToCandidate:(NSString *)frame {
    BOOL second = (self.candidate != nil);
    if (!second) self.candidate = [[INKURBridge alloc] init];
    // Once it is complete, a decoder refuses even the frame that completed it.
    BOOL accepted = [self.candidate receivePart:frame]
        || ([self.candidate isComplete] && [frame isEqualToString:self.candidateFrame]);
    self.candidateFrame = frame;
    BOOL changed = accepted && second;
    if (changed) self.urDecoder = self.candidate;
    if (!accepted || second) self.candidate = nil;
    return changed;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.previewLayer.frame = self.view.bounds;
}

- (void)dealloc {
    [self stopScanning];
}

@end
