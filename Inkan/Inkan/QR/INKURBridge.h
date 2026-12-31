//
//  INKURBridge.h
//  Inkan
//
//  Bridge to the bc-ur C++ code built into monero_c, for fountain code
//  encoding/decoding. Device builds use INKURBridge.mm; simulator builds use
//  INKURBridgeStub.m.
//

#import <Foundation/Foundation.h>

@interface INKURBridge : NSObject

// Encoding: split a UR string into fountain-coded QR frame strings.
// Input: a UR string like "ur:xmr-txsigned/..."
// Output: array of UR part strings, each displayable as one QR code.
// Emits 3 x seqLen parts (the encoder stream is unbounded; the bridge stops
// after three times the number of pure fragments).
+ (NSArray *)splitURString:(NSString *)urString maxFragmentLength:(NSUInteger)maxLength;

// Decoding: stateful reassembly of scanned UR fragments
- (instancetype)init;
- (BOOL)receivePart:(NSString *)urPart;  // Feed one scanned QR string
- (BOOL)isComplete;
- (NSString *)resultURString;            // The reassembled UR string
- (float)progress;                       // 0.0 to 1.0

@end
