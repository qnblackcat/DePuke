#import "DePukeDotView.h"
#import "DePukeAppearance.h"

// Changes smaller than this are not sent to Core Animation: 0.02 pt is well
// under a pixel and 0.001 of a 12 pt dot is about 0.01 pt. The comparison is
// against the last value applied, so slow motion still adds up.
static const CGFloat kCenterEpsilon = 0.02;
static const CGFloat kScaleEpsilon = 0.001;

@implementation DePukeDotView {
    CABackdropLayer *_backdropLayer;
    NSInteger _dotTint;
    CGPoint _shownCenter;
    CGFloat _shownScale;   // NAN = transform not set by showAtCenter yet
    CGFloat _shownAlpha;   // NAN = alpha not set yet
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        _currentScale = -1.0;
        _visibleState = -1.0;
        _dotTint = 0;
        _shownCenter = CGPointMake(NAN, NAN);
        _shownScale = NAN;
        _shownAlpha = NAN;

        // No fill, no shadow, no rasterization: rasterizing would freeze
        // the backdrop instead of following the content behind the dot.
        self.backgroundColor = [UIColor clearColor];
        _backdropLayer = DPNewAdaptiveBackdropLayer();
        [self.layer addSublayer:_backdropLayer];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat radius = self.bounds.size.width / 2.0;
    self.layer.cornerRadius = radius;
    // Apple's backdrop layer class turns implicit animations off.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _backdropLayer.frame = self.bounds;
    _backdropLayer.cornerRadius = radius;
    [CATransaction commit];
}

- (void)applyTintColor:(NSInteger)tint {
    if (tint == _dotTint) return;
    _dotTint = tint;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _backdropLayer.filters = DPBackdropFiltersForTint(tint);
    [CATransaction commit];
}

- (void)setDotSize:(CGFloat)size {
    self.transform = CGAffineTransformIdentity;
    _shownScale = NAN;
    self.bounds = CGRectMake(0, 0, size, size);
    [self layoutIfNeeded];
}

- (void)showAtCenter:(CGPoint)center scale:(CGFloat)scale alpha:(CGFloat)alpha {
    if (self.hidden) self.hidden = NO;
    // NAN never compares as close, so the first call always applies.
    if (!(fabs(center.x - _shownCenter.x) < kCenterEpsilon &&
          fabs(center.y - _shownCenter.y) < kCenterEpsilon)) {
        _shownCenter = center;
        self.center = center;
    }
    if (!(fabs(scale - _shownScale) < kScaleEpsilon)) {
        _shownScale = scale;
        self.transform = CGAffineTransformMakeScale(scale, scale);
    }
    if (alpha != _shownAlpha) {
        _shownAlpha = alpha;
        self.alpha = alpha;
    }
}

- (void)hideDot {
    if (!self.hidden) self.hidden = YES;
}

@end
