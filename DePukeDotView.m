#import "DePukeDotView.h"
#import "DePukeAppearance.h"

@implementation DePukeDotView {
    CABackdropLayer *_backdropLayer;
    NSInteger _dotTint;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        _currentScale = -1.0;
        _visibleState = -1.0;
        _dotTint = 0;

        _backdropLayer = DPNewAdaptiveBackdropLayer();
        _adaptive = _backdropLayer != nil;

        if (_adaptive) {
            // No fill, no shadow, no rasterization: rasterizing would freeze
            // the backdrop instead of following the content behind the dot.
            self.backgroundColor = [UIColor clearColor];
            [self.layer addSublayer:_backdropLayer];
        } else {
            self.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
            self.layer.masksToBounds = NO;
            self.layer.shadowColor = [UIColor blackColor].CGColor;
            self.layer.shadowOffset = CGSizeMake(0, 1.5);
            self.layer.shadowRadius = 3.0;
            self.layer.shadowOpacity = 0.35;
            self.layer.shouldRasterize = YES;
            // Dots never scale past 1x (see DePukeGridRenderer).
            self.layer.rasterizationScale = [UIScreen mainScreen].scale;
        }
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat radius = self.bounds.size.width / 2.0;
    self.layer.cornerRadius = radius;
    if (_backdropLayer) {
        // Apple's backdrop layer class turns implicit animations off.
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _backdropLayer.frame = self.bounds;
        _backdropLayer.cornerRadius = radius;
        [CATransaction commit];
    }
}

- (void)applyTintColor:(NSInteger)tint {
    if (tint == _dotTint) return;
    _dotTint = tint;
    if (_adaptive) {
        NSArray *filters = DPBackdropFiltersForTint(tint);
        if (filters) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            _backdropLayer.filters = filters;
            [CATransaction commit];
        }
        return;
    }
    // Solid fallback: the tint itself, or the old dark dot for grayscale.
    // Opacity is driven by view.alpha, so the color itself is opaque.
    self.backgroundColor = DPTintColor(tint) ?: [UIColor colorWithWhite:0.12 alpha:1.0];
}

@end
