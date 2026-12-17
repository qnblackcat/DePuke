#import "DePukeOverlayWindow.h"

#pragma mark - Layout constants
// Apple's lattice, decoded from AXMotionCuesServer (iOS 18.4), see RESEARCH.md section 4.
//  - The lattice covers 110% of the screen (origin -5%) and every odd row is
//    shifted by half a column.
//  - A dot is only shown while it is inside the edge band of the left/right
//    edge. At rest the band is narrow, so only full-size dots near the edge
//    show. Strong motion widens the band: more dots appear further in, and
//    those are smaller (size ramps down from the rest band inwards).
//  - Dots never grow (Apple clamps every dot to 12 pt). Under lateral motion
//    the band of each dot is widened instead, depending on which way the dots
//    slide and whether that dot is showing (RESEARCH.md, 0x149e0).

static const CGFloat kLatticeScale        = 1.1;
static const CGFloat kLatticeOrigin       = -0.05;
static const CGFloat kBandPadding         = 6.0;   // half of the 12 pt dot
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

static DPLatticeSpec DPLatticeSpecFor(BOOL isPad, BOOL isLandscape) {
    DPLatticeSpec spec;
    spec.columns = isLandscape ? 7 : 5;
    if (isPad) {
        spec.rows = isLandscape ? 6 : 10;
        spec.restBand = isLandscape ? 0.23 : 0.21;
        spec.maxBand = isLandscape ? 0.35 : 0.30;
    } else {
        spec.rows = isLandscape ? 4 : 8;
        spec.restBand = isLandscape ? 0.145 : 0.09;
        spec.maxBand = isLandscape ? 0.25 : 0.20;
    }
    return spec;
}

static inline CGFloat DPWrap(CGFloat value, CGFloat origin, CGFloat period) {
    if (period <= 0) return value;
    CGFloat r = fmod(value - origin, period);
    if (r < 0) r += period;
    return origin + r;
}

#pragma mark - DePukeDotView Implementation

@implementation DePukeDotView {
    CABackdropLayer *_backdropLayer;
}

// Apple's dot (AXMotionCuesServer 0x1b1e4): a backdrop layer that inverts what
// is behind it, then pushes the result to near black or near white. Light
// content gives a dark dot, dark content a light dot. All dots share one
// group, so the system captures the backdrop once for the whole set.
static NSString *const kBackdropGroupName = @"backdropMotionCues";

+ (CABackdropLayer *)newAdaptiveBackdropLayer {
    // Looked up at runtime and filter types passed as plain strings, so a
    // missing class or constant on an older iOS falls back instead of
    // failing to load in SpringBoard.
    Class backdropClass = NSClassFromString(@"CABackdropLayer");
    Class filterClass = NSClassFromString(@"CAFilter");
    if (!backdropClass || !filterClass) return nil;
    
    @try {
        CAFilter *invert = [filterClass filterWithType:@"colorInvert"];
        CAFilter *blur = [filterClass filterWithType:@"gaussianBlur"];
        CAFilter *contrast = [filterClass filterWithType:@"colorContrast"];
        CAFilter *curve = [filterClass filterWithType:@"luminanceCurveMap"];
        if (!invert || !blur || !contrast || !curve) return nil;
        
        [blur setValue:@0 forKey:@"inputRadius"];
        [blur setValue:@NO forKey:@"inputNormalizedEdges"];
        [contrast setValue:@4 forKey:@"inputAmount"];
        [curve setValue:@[@0.0, @0.497653, @0.915493, @1.0] forKey:@"inputValues"];
        [curve setValue:@1 forKey:@"inputAmount"];
        
        CABackdropLayer *layer = [backdropClass layer];
        layer.groupName = kBackdropGroupName;
        layer.filters = @[invert, blur, contrast, curve];
        layer.allowsEdgeAntialiasing = YES;
        layer.masksToBounds = YES;
        return layer;
    } @catch (NSException *exception) {
        return nil;
    }
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        _currentScale = -1.0;
        _visibleState = -1.0;
        
        _backdropLayer = [DePukeDotView newAdaptiveBackdropLayer];
        _adaptive = _backdropLayer != nil;
        
        if (_adaptive) {
            // No fill, no shadow, no rasterization: rasterizing would freeze
            // the backdrop instead of following the content behind the dot.
            self.backgroundColor = [UIColor clearColor];
            [self.layer addSublayer:_backdropLayer];
        } else {
            self.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.85];
            self.layer.masksToBounds = NO;
            self.layer.shadowColor = [UIColor blackColor].CGColor;
            self.layer.shadowOffset = CGSizeMake(0, 1.5);
            self.layer.shadowRadius = 3.0;
            self.layer.shadowOpacity = 0.35;
            self.layer.shouldRasterize = YES;
            // Dots never scale past 1x (see layoutDotPositions).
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

- (void)applyTheme:(NSInteger)themeMode {
    // Adaptive dots take their color from the backdrop; themes only apply to
    // the solid-color fallback.
    if (_adaptive) return;
    // Opacity is driven by the window (view.alpha), so the color itself is opaque.
    switch (themeMode) {
        case 1: // Light
            self.backgroundColor = [UIColor colorWithWhite:0.95 alpha:1.0];
            self.layer.shadowColor = [UIColor blackColor].CGColor;
            self.layer.shadowOpacity = 0.25;
            break;
        case 2: // Dynamic Accent (Cyan / Blue)
            self.backgroundColor = [UIColor colorWithRed:0.20 green:0.60 blue:1.0 alpha:1.0];
            self.layer.shadowColor = [UIColor colorWithRed:0.10 green:0.40 blue:0.9 alpha:0.5].CGColor;
            self.layer.shadowOpacity = 0.6;
            break;
        case 0: // Dark / Default iOS 18 style
        default:
            self.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
            self.layer.shadowColor = [UIColor blackColor].CGColor;
            self.layer.shadowOpacity = 0.35;
            break;
    }
}

@end

#pragma mark - DePukeOverlayViewController Implementation

@interface DePukeOverlayViewController ()
@property (nonatomic, weak) DePukeOverlayWindow *overlayWindow;
@end

@implementation DePukeOverlayViewController

- (instancetype)initWithOverlayWindow:(DePukeOverlayWindow *)window {
    self = [super init];
    if (self) {
        _overlayWindow = window;
    }
    return self;
}

- (void)loadView {
    UIView *view = [[UIView alloc] initWithFrame:[UIScreen mainScreen].bounds];
    view.backgroundColor = [UIColor clearColor];
    view.userInteractionEnabled = NO;
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.view = view;
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext>  _Nonnull context) {
        [self.overlayWindow relayoutDots];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext>  _Nonnull context) {
        [self.overlayWindow relayoutDots];
    }];
}

@end

#pragma mark - DePukeOverlayWindow Implementation

@interface DePukeOverlayWindow () {
    DPLatticeSpec _spec;
    CGSize _viewSize;
    CGRect _lattice;       // wrap area: 110% of the screen, origin at -5%
    CGPoint _phase;        // accumulated scroll, wrapped to one lattice period
    CGPoint _motion;       // band cue (G, Apple view output): widens the band of visible dots
    CGFloat _topLimit;     // dots shrink away above / below these lines
    CGFloat _bottomLimit;
    
    // The dots live in a canvas rotated to the orientation of the app on
    // screen. UIKit autorotation of this window stops following the app when
    // rotation lock is on (an app forcing landscape), so the window may stay
    // portrait while the app is landscape; the canvas makes up the difference.
    UIView *_canvasView;
    UIInterfaceOrientation _contentOrientation;
    UIInterfaceOrientation _canvasRootOrientation;
    CGSize _canvasRootSize;
}
@property (nonatomic, strong, readwrite) NSMutableArray<DePukeDotView *> *dotViews;
@property (nonatomic, strong) DePukeOverlayViewController *overlayRootVC;
@property (nonatomic, assign) NSInteger currentThemeMode;
@end

// Angle of a view's +x axis in the screen's fixed (portrait) space for each
// interface orientation. Landscape left (home button left): screen right is
// the device top, i.e. up in the fixed space. Matches DPScreenAxes.
static CGFloat DPAngleForOrientation(UIInterfaceOrientation orientation) {
    switch (orientation) {
        case UIInterfaceOrientationLandscapeRight:     return M_PI_2;
        case UIInterfaceOrientationPortraitUpsideDown: return M_PI;
        case UIInterfaceOrientationLandscapeLeft:      return -M_PI_2;
        case UIInterfaceOrientationPortrait:
        default:                                       return 0.0;
    }
}

// Orientation a view is actually drawn in, from where its +x axis points in
// the fixed space. This includes every window and view transform.
static UIInterfaceOrientation DPOrientationOfView(UIView *view, UIScreen *screen) {
    id<UICoordinateSpace> fixedSpace = screen.fixedCoordinateSpace;
    CGPoint origin = [view convertPoint:CGPointZero toCoordinateSpace:fixedSpace];
    CGPoint unitX = [view convertPoint:CGPointMake(1.0, 0.0) toCoordinateSpace:fixedSpace];
    CGFloat dx = unitX.x - origin.x;
    CGFloat dy = unitX.y - origin.y;
    if (fabs(dx) >= fabs(dy)) {
        return dx >= 0 ? UIInterfaceOrientationPortrait : UIInterfaceOrientationPortraitUpsideDown;
    }
    return dy < 0 ? UIInterfaceOrientationLandscapeLeft : UIInterfaceOrientationLandscapeRight;
}

@implementation DePukeOverlayWindow

- (instancetype)initWithWindowScene:(UIWindowScene *)windowScene {
    if (windowScene) {
        self = [super initWithWindowScene:windowScene];
    } else {
        self = [super initWithFrame:[UIScreen mainScreen].bounds];
    }
    
    if (self) {
        _dotViews = [NSMutableArray array];
        _dotSize = 12.0;
        _dotAlpha = 0.8;
        _currentThemeMode = 0;
        _contentOrientation = UIInterfaceOrientationPortrait;
        
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        self.windowLevel = UIWindowLevelStatusBar + 1000.0;
        self.hidden = YES;
        
        _overlayRootVC = [[DePukeOverlayViewController alloc] initWithOverlayWindow:self];
        self.rootViewController = _overlayRootVC;
        
        [self _setSecure:YES];
    }
    return self;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    // Crucial requirement: complete pass-through so underlying views receive all touch events
    return nil;
}

- (BOOL)_canBecomeKeyWindow {
    return NO;
}

- (BOOL)canBecomeKeyWindow {
    return NO;
}

- (BOOL)_canAffectStatusBarAppearance {
    return NO;
}

- (void)configureDotsWithSize:(CGFloat)size alpha:(CGFloat)alpha themeMode:(NSInteger)themeMode {
    self.dotSize = size;
    self.dotAlpha = alpha;
    self.currentThemeMode = themeMode;
    
    for (DePukeDotView *dot in self.dotViews) {
        [dot applyTheme:themeMode];
    }
    // Forces the lattice to be rebuilt with the new size.
    _viewSize = CGSizeZero;
    [self relayoutDots];
}

- (void)relayoutDots {
    if (!self.rootViewController.view) return;
    [self updateCanvasGeometry];
    UIView *canvas = [self canvasView];
    CGRect bounds = canvas.bounds;
    CGSize size = bounds.size;
    if (size.width <= 0 || size.height <= 0) return;
    
    BOOL isPad = [UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad;
    BOOL isLandscape = size.width > size.height;
    DPLatticeSpec spec = DPLatticeSpecFor(isPad, isLandscape);
    
    BOOL sizeChanged = !CGSizeEqualToSize(size, _viewSize);
    BOOL countChanged = (NSInteger)self.dotViews.count != spec.columns * spec.rows;
    _spec = spec;
    _viewSize = size;
    _lattice = CGRectMake(size.width * kLatticeOrigin, size.height * kLatticeOrigin,
                          size.width * kLatticeScale, size.height * kLatticeScale);
    if (sizeChanged) {
        _phase = CGPointZero;
        [self snapDotScales];
    }
    
    if (countChanged) {
        for (DePukeDotView *dot in self.dotViews) {
            [dot removeFromSuperview];
        }
        [self.dotViews removeAllObjects];
        
        for (NSInteger i = 0; i < spec.columns * spec.rows; i++) {
            DePukeDotView *dot = [[DePukeDotView alloc] initWithFrame:CGRectMake(0, 0, self.dotSize, self.dotSize)];
            [dot applyTheme:self.currentThemeMode];
            [canvas addSubview:dot];
            [self.dotViews addObject:dot];
        }
    }
    
    // Window safe area expressed in canvas space (top/bottom of the canvas
    // can be the window's left/right when the canvas is rotated).
    CGRect safeRect = [canvas convertRect:UIEdgeInsetsInsetRect(self.bounds, self.safeAreaInsets) fromView:self];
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
    
    NSInteger index = 0;
    for (NSInteger row = 0; row < spec.rows; row++) {
        CGFloat rowStart = _lattice.origin.x + ((row % 2 == 0) ? columnSpacing : columnSpacing * 0.5);
        CGFloat y = firstRowY + row * rowSpacing;
        for (NSInteger column = 1; column <= spec.columns; column++) {
            DePukeDotView *dot = self.dotViews[index++];
            dot.latticePoint = CGPointMake(rowStart + column * columnSpacing, y);
            dot.transform = CGAffineTransformIdentity;
            dot.bounds = CGRectMake(0, 0, self.dotSize, self.dotSize);
            [dot layoutIfNeeded];
        }
    }
    
    [self layoutDotPositions];
}

- (UIScreen *)overlayScreen {
    return self.windowScene.screen ?: [UIScreen mainScreen];
}

- (UIView *)canvasView {
    if (!_canvasView) {
        _canvasView = [[UIView alloc] initWithFrame:self.rootViewController.view.bounds];
        _canvasView.backgroundColor = [UIColor clearColor];
        _canvasView.userInteractionEnabled = NO;
        [self.rootViewController.view addSubview:_canvasView];
    }
    return _canvasView;
}

// Sizes and rotates the canvas so its own orientation is _contentOrientation,
// whatever orientation the window ended up in.
- (void)updateCanvasGeometry {
    UIView *root = self.rootViewController.view;
    UIView *canvas = [self canvasView];
    CGRect rootBounds = root.bounds;
    if (CGRectIsEmpty(rootBounds)) {
        rootBounds = [self overlayScreen].bounds;
    }
    UIInterfaceOrientation rootOrientation = DPOrientationOfView(root, [self overlayScreen]);
    
    // Quarter turns from the window's orientation to the app's, 0...3.
    CGFloat delta = DPAngleForOrientation(_contentOrientation) - DPAngleForOrientation(rootOrientation);
    NSInteger quarters = ((NSInteger)lround(delta / M_PI_2) % 4 + 4) % 4;
    CGSize size = rootBounds.size;
    if (quarters % 2 == 1) {
        size = CGSizeMake(size.height, size.width);
    }
    
    canvas.transform = CGAffineTransformIdentity;
    canvas.bounds = CGRectMake(0, 0, size.width, size.height);
    canvas.center = CGPointMake(CGRectGetMidX(rootBounds), CGRectGetMidY(rootBounds));
    canvas.transform = CGAffineTransformMakeRotation(quarters * M_PI_2);
    
    _canvasRootOrientation = rootOrientation;
    _canvasRootSize = rootBounds.size;
}

- (void)setContentOrientation:(UIInterfaceOrientation)orientation {
    if (orientation == UIInterfaceOrientationUnknown) {
        orientation = UIInterfaceOrientationPortrait;
    }
    UIView *root = self.rootViewController.view;
    if (!root) return;
    
    // Cheap check every frame; rebuild only when something changed.
    UIInterfaceOrientation rootOrientation = DPOrientationOfView(root, [self overlayScreen]);
    if (orientation == _contentOrientation &&
        rootOrientation == _canvasRootOrientation &&
        CGSizeEqualToSize(root.bounds.size, _canvasRootSize) &&
        _canvasView) {
        return;
    }
    _contentOrientation = orientation;
    [self relayoutDots];
}

- (UIInterfaceOrientation)dotSpaceOrientation {
    if (!_canvasView) return _contentOrientation;
    return DPOrientationOfView(_canvasView, [self overlayScreen]);
}

- (void)advanceDotsBy:(CGPoint)delta motion:(CGPoint)motion interval:(CFTimeInterval)dt {
    if (_lattice.size.width <= 0 || _lattice.size.height <= 0) return;
    _phase.x = fmod(_phase.x + delta.x, _lattice.size.width);
    _phase.y = fmod(_phase.y + delta.y, _lattice.size.height);
    _motion = motion;
    [self layoutDotPositionsWithInterval:dt];
}

- (void)resetDotPhase {
    _phase = CGPointZero;
    _motion = CGPointZero;
    [self snapDotScales];
    [self layoutDotPositions];
}

// Next layout jumps straight to the target sizes (Apple: size -1 = unset).
- (void)snapDotScales {
    for (DePukeDotView *dot in self.dotViews) {
        dot.currentScale = -1.0;
        dot.visibleState = -1.0;
    }
}

- (void)layoutDotPositions {
    [self layoutDotPositionsWithInterval:0];
}

// Edge band width in points: rest width, widened by the current motion.
// Apple uses the lateral cue when it is significant, otherwise the
// longitudinal one (with a 1.3x boost on both value and cap).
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

- (void)layoutDotPositionsWithInterval:(CFTimeInterval)dt {
    if (self.dotViews.count == 0 || _viewSize.width <= 0) return;
    
    CGFloat width = _viewSize.width;
    CGFloat restWidth = width * _spec.restBand;
    CGFloat maxBand = width * _spec.maxBand;
    // Size ramp uses the plain rest band (not widened): full size near the
    // edge, down to 0.25 over 0.2 W further in.
    CGFloat restBand = restWidth + kBandPadding;
    CGFloat ramp = width * kRampFraction;
    
    // Motion part of the band: lateral cue when significant, otherwise the
    // longitudinal one with a 1.3x boost on value and cap.
    CGFloat lateral = _motion.x;
    BOOL useLateral = fabs(lateral) > kLateralOnsetG;
    CGFloat motionBand = useLateral
        ? MIN(fabs(lateral) * kBandGrowthPerG * width, maxBand)
        : MIN(fabs(_motion.y) * kBandGrowthPerG * kLongitudinalBoost * width, maxBand * kLongitudinalBoost);
    
    for (DePukeDotView *dot in self.dotViews) {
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
        
        BOOL visible = edgeDistance <= band + kBandPadding;
        dot.visibleState = visible ? 1.0 : 0.0;
        
        // Not in Apple's code: dots also shrink away past the top/bottom limits.
        CGFloat target = 0.0;
        if (visible && y >= _topLimit && y <= _bottomLimit) {
            CGFloat scale = 1.0;
            if (edgeDistance > restBand) {
                CGFloat t = MIN(1.0, (edgeDistance - restBand) / ramp);
                scale = 1.0 - (1.0 - kRampMinScale) * t;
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
        dot.alpha = self.dotAlpha;
    }
}

@end
