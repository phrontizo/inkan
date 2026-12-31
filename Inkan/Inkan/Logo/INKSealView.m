// Inkan/Inkan/Logo/INKSealView.m
#import "INKSealView.h"
#import "INKTheme.h"

@implementation INKSealView {
    INKSealSize _sealSize;
}

- (instancetype)initWithSize:(INKSealSize)size {
    CGFloat dim = (CGFloat)size;
    self = [super initWithFrame:CGRectMake(0, 0, dim, dim)];
    if (self) {
        _sealSize = size;
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
    }
    return self;
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGFloat w = rect.size.width;
    CGFloat h = rect.size.height;
    UIColor *sealColor = [INKTheme sealColor];

    // Outer ring
    CGFloat outerInset = w * 0.04;
    CGFloat outerLineWidth = w * 0.04;
    CGContextSetStrokeColorWithColor(ctx, sealColor.CGColor);
    CGContextSetLineWidth(ctx, outerLineWidth);
    CGRect outerRect = CGRectInset(rect, outerInset, outerInset);
    CGContextStrokeEllipseInRect(ctx, outerRect);

    // Inner ring
    CGFloat innerInset = w * 0.12;
    CGFloat innerLineWidth = w * 0.02;
    CGContextSetLineWidth(ctx, innerLineWidth);
    CGRect innerRect = CGRectInset(rect, innerInset, innerInset);
    CGContextStrokeEllipseInRect(ctx, innerRect);

    // Kanji 印
    NSString *kanji = @"\u5370";
    CGFloat fontSize = w * 0.45;
    UIFont *font = [UIFont fontWithName:@"HiraMinProN-W6" size:fontSize];
    if (!font) font = [UIFont boldSystemFontOfSize:fontSize];
    NSDictionary *attrs = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: sealColor
    };
    CGSize textSize = [kanji sizeWithAttributes:attrs];
    CGPoint textOrigin = CGPointMake(
        (w - textSize.width) / 2,
        (h - textSize.height) / 2
    );
    [kanji drawAtPoint:textOrigin withAttributes:attrs];
}

@end
