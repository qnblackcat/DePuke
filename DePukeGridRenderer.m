#import "DePukeGridRenderer.h"
#import "DePukeAppearance.h"
#import "DePukeDotView.h"

#pragma mark - Layout constants
// Apple's lattice, decoded from AXMotionCuesServer (iOS 18.4), see RESEARCH.md section 4.
//  - The lattice covers 110% of the screen (origin -5%) and every odd row is
//    shifted by half a column.
//  - A dot is only shown while it is inside the edge band of the left/right
//    edge. At rest the band is narrow, so only full-size dots near the edge
//    show. Strong motion widens the band: more dots appear further in, and
//    those are smaller (size ramps down from the rest band inwards).
//  - Dots never grow past their base size (DPDotSizeForMode). Under lateral
//    motion the band of each dot is widened instead, depending on which way
//    the dots slide and whether that dot is showing (RESEARCH.md, 0x149e0).
//  - The edge band is padded by half the dot size.

static const CGFloat kLatticeScale        = 1.1;
static const CGFloat kLatticeOrigin       = -0.05;
// Ramped dots never go below this many points, so small dots stay visible.
// Equal to Apple's 0.25 ramp floor at 12 pt.
static const CGFloat kMinRampDotPoints    = 3.0;
static const CGFloat kRampFraction        = 0.2;   // ramp width, fraction of screen width
static const CGFloat kRampMinScale        = 0.25;
// Apple (0x11dec) never fades a dot: each dot's size follows its target size
// through a one-pole low-pass filter, faster when growing than when shrinking.
// A dot that leaves the band gets target size 0 and shrinks away.
static const CGFloat kScaleGrowRC         = 0.1989436788648692; // 1 / (2 pi 0.8 Hz)
static const CGFloat kScaleShrinkRC       = 0.3978873577297384; // 1 / (2 pi 0.4 Hz)
static const CGFloat kScaleHiddenBelow    = 0.02;
static const CGFloat kMinVerticalInset    = 20.0;
static const CGFloat kBandGrowthPerG      = 2.2;   // band width per G of cue, x screen width
static const CGFloat kLongitudinalBoost   = 1.3;
static const CGFloat kLateralOnsetG       = 0.05;  // above this the lateral cue drives the band
// Per-dot band growth g = clamp(0.5 + |lateral| * perG, 1, max):
//  - trailing edge (dots slide away from it), dot showing: perG 0.5/0.05, max 3
//  - leading edge (dots slide towards it), dot hidden:     perG 0.25/0.05, max 2
static const CGFloat kGrowthBase          = 0.5;
static const CGFloat kTrailingGrowthPerG  = 10.0;
static const CGFloat kTrailingGrowthMax   = 3.0;
static const CGFloat kLeadingGrowthPerG   = 5.0;
static const CGFloat kLeadingGrowthMax    = 2.0;
static const CGFloat kHiddenBandInset     = 1.2;   // hysteresis: a hidden dot needs 1.2 pt more to show

typedef struct {
    NSInteger columns;
    NSInteger rows;
    CGFloat restBand;   // edge band at rest, fraction of width
    CGFloat maxBand;    // widest band under strong motion, fraction of width
} DPLatticeSpec;

// iOS 27.3 tables (RESEARCH.md section 9.4). More Dots does not add dots to
// the lattice, it widens the edge bands so more of them show at once.
static DPLatticeSpec DPLatticeSpecFor(BOOL isPad, BOOL isLandscape, BOOL moreDots) {
    DPLatticeSpec spec;
    if (isPad) {
        spec.columns = isLandscape ? 9 : 7;
        spec.rows = isLandscape ? 6 : 10;
    } else {
        spec.columns = isLandscape ? 7 : 5;
        spec.rows = isLandscape ? 4 : 8;
    }
    if (moreDots) {
        spec.restBand = (!isPad && isLandscape) ? 0.23 : 0.18;
        if (isPad) {
            spec.maxBand = isLandscape ? 0.35 : 0.30;
        } else {
            spec.maxBand = isLandscape ? 0.30 : 0.25;
        }
    } else {
        spec.restBand = isPad ? 0.12 : (isLandscape ? 0.145 : 0.09);
        spec.maxBand = isLandscape ? 0.20 : 0.15;
    }
    return spec;
}

static inline CGFloat DPWrap(CGFloat value, CGFloat origin, CGFloat period) {
    if (period <= 0) return value;
    CGFloat r = fmod(value - origin, period);
    if (r < 0) r += period;
    return origin + r;
}

// Band growth for one dot (Apple 0x149e0). Positive lateral = dots slide
// right, so the left edge is trailing and the right edge leading.
static CGFloat DPBandGrowth(CGFloat lateral, BOOL leftHalf, CGFloat visibleState) {
    CGFloat magnitude = fabs(lateral);
    BOOL slidingRight = lateral > kLateralOnsetG;
    BOOL trailing = slidingRight ? leftHalf : !leftHalf;

    if (trailing && visibleState == 1.0) {
        return MAX(1.0, MIN(kTrailingGrowthMax, kGrowthBase + magnitude * kTrailingGrowthPerG));
    }
    if (!trailing && visibleState == 0.0) {
        return MAX(1.0, MIN(kLeadingGrowthMax, kGrowthBase + magnitude * kLeadingGrowthPerG));
    }
    return 1.0;
}

#pragma mark - DePukeGridRenderer

@implementation DePukeGridRenderer {
    NSMutableArray<DePukeDotView *> *_dotViews;

    // Settings
    CGFloat _dotSize;
    CGFloat _dotAlpha;
    BOOL _moreDots;
    NSInteger _dotTint;

    // Layout
    DPLatticeSpec _spec;
    CGSize _viewSize;
    CGRect _lattice;       // wrap area: 110% of the screen, origin at -5%
    CGPoint _phase;        // accumulated scroll, wrapped to one lattice period
    CGPoint _motion;       // band cue (G, Apple view output): widens the band of visible dots
    CGFloat _topLimit;     // dots shrink away above / below these lines
    CGFloat _bottomLimit;
    CGFloat _bandPadding;  // half the dot size
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _dotViews = [NSMutableArray array];
        _dotSize = DPDotSizeForMode(1);
        _dotAlpha = kDPGrayscaleOpacity;
        _bandPadding = _dotSize * 0.5;
    }
    return self;
}

- (void)configureWithSizeMode:(NSInteger)sizeMode
                     moreDots:(BOOL)moreDots
                        alpha:(CGFloat)alpha
                         tint:(NSInteger)tint {
    _moreDots = moreDots;
    _dotAlpha = alpha;
    _dotTint = tint;
    _dotSize = DPDotSizeForMode(sizeMode);
    _bandPadding = _dotSize * 0.5;

    for (DePukeDotView *dot in _dotViews) {
        [dot applyTintColor:tint];
    }
    // Forces the lattice to be rebuilt with the new size at the next layout.
    _viewSize = CGSizeZero;
}

- (void)layoutInCanvas:(UIView *)canvas safeRect:(CGRect)safeRect isPad:(BOOL)isPad {
    CGSize size = canvas.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;

    BOOL isLandscape = size.width > size.height;
    DPLatticeSpec spec = DPLatticeSpecFor(isPad, isLandscape, _moreDots);

    BOOL sizeChanged = !CGSizeEqualToSize(size, _viewSize);
    BOOL countChanged = (NSInteger)_dotViews.count != spec.columns * spec.rows;
    _spec = spec;
    _viewSize = size;
    _lattice = CGRectMake(size.width * kLatticeOrigin, size.height * kLatticeOrigin,
                          size.width * kLatticeScale, size.height * kLatticeScale);
    if (sizeChanged) {
        _phase = CGPointZero;
        [self snapDotScales];
    }

    if (countChanged) {
        [self removeFromCanvas];
        for (NSInteger i = 0; i < spec.columns * spec.rows; i++) {
            DePukeDotView *dot = [[DePukeDotView alloc] initWithFrame:CGRectMake(0, 0, _dotSize, _dotSize)];
            [dot applyTintColor:_dotTint];
            [canvas addSubview:dot];
            [_dotViews addObject:dot];
        }
    }

    // safeRect is in canvas space (top/bottom of the canvas can be the
    // window's left/right when the canvas is rotated).
    CGFloat safeTop = MAX(0.0, CGRectGetMinY(safeRect));
    CGFloat safeBottom = MAX(0.0, size.height - CGRectGetMaxY(safeRect));
    _topLimit = MAX(safeTop, kMinVerticalInset);
    _bottomLimit = size.height - MAX(safeBottom, kMinVerticalInset);

    // Apple's updateLayout (0x13fc0): odd rows shifted by half a column, first
    // row at H/2 - (rows/2 + 0.5) * rowSpacing, so the vertical center falls
    // between two rows. Rows outside the lattice wrap back in (DPWrap); rows
    // past the top/bottom limits shrink away.
    CGFloat columnSpacing = _lattice.size.width / (CGFloat)spec.columns;
    CGFloat rowSpacing = _lattice.size.height / (CGFloat)spec.rows;
    CGFloat firstRowY = size.height * 0.5 - ((CGFloat)(spec.rows / 2) + 0.5) * rowSpacing;
    // Not in Apple's code: on an iPhone in portrait only every other row has
    // dots near the edges, and Apple's top one sits under the status bar, so
    // the top limit hides it (3 dots per edge instead of 4). Shifting the
    // lattice down by half a row centers those rows between the limits.
    // Keep whichever placement shows more dots at rest (Apple's on a tie).
    CGFloat shiftedFirstRowY = firstRowY + rowSpacing * 0.5;
    if ([self restDotCountWithFirstRowY:shiftedFirstRowY spec:spec
                          columnSpacing:columnSpacing rowSpacing:rowSpacing] >
        [self restDotCountWithFirstRowY:firstRowY spec:spec
                          columnSpacing:columnSpacing rowSpacing:rowSpacing]) {
        firstRowY = shiftedFirstRowY;
    }

    NSInteger index = 0;
    for (NSInteger row = 0; row < spec.rows; row++) {
        CGFloat rowStart = _lattice.origin.x + ((row % 2 == 0) ? columnSpacing : columnSpacing * 0.5);
        CGFloat y = firstRowY + row * rowSpacing;
        for (NSInteger column = 1; column <= spec.columns; column++) {
            DePukeDotView *dot = _dotViews[index++];
            dot.latticePoint = CGPointMake(rowStart + column * columnSpacing, y);
            dot.transform = CGAffineTransformIdentity;
            dot.bounds = CGRectMake(0, 0, _dotSize, _dotSize);
            [dot layoutIfNeeded];
        }
    }

    [self layoutDotPositionsWithInterval:0];
}

// Dots shown at rest (no scroll, no motion) for a given first row: on screen,
// inside the rest band of an edge and between the top/bottom limits.
- (NSInteger)restDotCountWithFirstRowY:(CGFloat)firstRowY
                                  spec:(DPLatticeSpec)spec
                         columnSpacing:(CGFloat)columnSpacing
                            rowSpacing:(CGFloat)rowSpacing {
    CGFloat width = _viewSize.width;
    CGFloat restBand = width * spec.restBand + _bandPadding;
    NSInteger count = 0;
    for (NSInteger row = 0; row < spec.rows; row++) {
        CGFloat y = DPWrap(firstRowY + row * rowSpacing, _lattice.origin.y, _lattice.size.height);
        if (y < _topLimit || y > _bottomLimit) continue;
        CGFloat rowStart = _lattice.origin.x + ((row % 2 == 0) ? columnSpacing : columnSpacing * 0.5);
        for (NSInteger column = 1; column <= spec.columns; column++) {
            CGFloat x = DPWrap(rowStart + column * columnSpacing, _lattice.origin.x, _lattice.size.width);
            if (x < 0.0 || x > width) continue;
            if (MIN(x, width - x) <= restBand) count++;
        }
    }
    return count;
}

- (void)advanceBy:(CGPoint)delta motion:(CGPoint)motion interval:(CFTimeInterval)dt {
    if (_lattice.size.width <= 0 || _lattice.size.height <= 0) return;
    _phase.x = fmod(_phase.x + delta.x, _lattice.size.width);
    _phase.y = fmod(_phase.y + delta.y, _lattice.size.height);
    _motion = motion;
    [self layoutDotPositionsWithInterval:dt];
}

- (void)reset {
    _phase = CGPointZero;
    _motion = CGPointZero;
    [self snapDotScales];
    [self layoutDotPositionsWithInterval:0];
}

- (void)removeFromCanvas {
    for (DePukeDotView *dot in _dotViews) {
        [dot removeFromSuperview];
    }
    [_dotViews removeAllObjects];
}

// Next layout jumps straight to the target sizes (Apple: size -1 = unset).
- (void)snapDotScales {
    for (DePukeDotView *dot in _dotViews) {
        dot.currentScale = -1.0;
        dot.visibleState = -1.0;
    }
}

- (void)layoutDotPositionsWithInterval:(CFTimeInterval)dt {
    if (_dotViews.count == 0 || _viewSize.width <= 0) return;

    CGFloat width = _viewSize.width;
    CGFloat restWidth = width * _spec.restBand;
    CGFloat maxBand = width * _spec.maxBand;
    // Size ramp uses the plain rest band (not widened): full size near the
    // edge, down to 0.25 over 0.2 W further in.
    CGFloat restBand = restWidth + _bandPadding;
    CGFloat alpha = DPEffectiveDotAlpha(_dotAlpha, _dotTint);
    CGFloat minRampScale = MAX(kRampMinScale, MIN(1.0, kMinRampDotPoints / _dotSize));
    CGFloat ramp = width * kRampFraction;

    // Motion part of the band: lateral cue when significant, otherwise the
    // longitudinal one with a 1.3x boost on value and cap.
    CGFloat lateral = _motion.x;
    BOOL useLateral = fabs(lateral) > kLateralOnsetG;
    CGFloat motionBand = useLateral
        ? MIN(fabs(lateral) * kBandGrowthPerG * width, maxBand)
        : MIN(fabs(_motion.y) * kBandGrowthPerG * kLongitudinalBoost * width, maxBand * kLongitudinalBoost);

    for (DePukeDotView *dot in _dotViews) {
        CGFloat x = DPWrap(dot.latticePoint.x + _phase.x, _lattice.origin.x, _lattice.size.width);
        CGFloat y = DPWrap(dot.latticePoint.y + _phase.y, _lattice.origin.y, _lattice.size.height);

        // Apple clamps x to the screen, so a dot slid past the edge counts as
        // sitting on it.
        CGFloat clampedX = MAX(0.0, MIN(width, x));
        CGFloat edgeDistance = MIN(clampedX, width - clampedX);

        // Band of this dot: the rest band widened by its own growth, minus
        // the hysteresis inset while it is hidden, or the motion band.
        CGFloat state = dot.visibleState;
        CGFloat growth = DPBandGrowth(lateral, clampedX <= width * 0.5, state);
        CGFloat baseBand = restWidth * growth - (state < 1.0 ? kHiddenBandInset : 0.0);
        CGFloat band = MAX(baseBand, motionBand);

        BOOL visible = edgeDistance <= band + _bandPadding;
        dot.visibleState = visible ? 1.0 : 0.0;

        // Not in Apple's code: dots also shrink away past the top/bottom limits.
        CGFloat target = 0.0;
        if (visible && y >= _topLimit && y <= _bottomLimit) {
            CGFloat scale = 1.0;
            if (edgeDistance > restBand) {
                CGFloat t = MIN(1.0, (edgeDistance - restBand) / ramp);
                scale = MAX(minRampScale, 1.0 - (1.0 - kRampMinScale) * t);
            }
            target = scale;
        }

        CGFloat current = dot.currentScale;
        if (current < 0.0) {
            current = target;
        } else if (dt > 0.0) {
            CGFloat rc = target < current ? kScaleShrinkRC : kScaleGrowRC;
            CGFloat a = dt / (dt + rc);
            current = a * target + (1.0 - a) * current;
        }
        dot.currentScale = current;

        if (current < kScaleHiddenBelow) {
            dot.hidden = YES;
            continue;
        }
        dot.hidden = NO;
        dot.center = CGPointMake(x, y);
        dot.transform = CGAffineTransformMakeScale(current, current);
        dot.alpha = alpha;
    }
}

@end
