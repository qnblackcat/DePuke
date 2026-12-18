#import "DePukeOverlayWindow.h"
#import "DePukeGridRenderer.h"
#import "DePukeDynamicRenderer.h"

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
    // Active pattern. Gets the settings and draws into the canvas.
    id<DePukeRenderer> _renderer;
    NSInteger _pattern;
    
    // The dots live in a canvas rotated to the orientation of the app on
    // screen. UIKit autorotation of this window stops following the app when
    // rotation lock is on (an app forcing landscape), so the window may stay
    // portrait while the app is landscape; the canvas makes up the difference.
    UIView *_canvasView;
    UIInterfaceOrientation _contentOrientation;
    UIInterfaceOrientation _canvasRootOrientation;
    CGSize _canvasRootSize;
}
@property (nonatomic, strong) DePukeOverlayViewController *overlayRootVC;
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
        _renderer = [[DePukeGridRenderer alloc] init];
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

- (void)setPattern:(NSInteger)pattern {
    pattern = pattern == 1 ? 1 : 0;
    if (pattern == _pattern && _renderer) return;
    _pattern = pattern;
    [_renderer removeFromCanvas];
    _renderer = pattern == 1 ? [[DePukeDynamicRenderer alloc] init] : [[DePukeGridRenderer alloc] init];
}

- (void)configureDotsWithSizeMode:(NSInteger)sizeMode
                        moreDots:(BOOL)moreDots
                           alpha:(CGFloat)alpha
                         dotTint:(NSInteger)dotTint {
    [_renderer configureWithSizeMode:sizeMode moreDots:moreDots alpha:alpha tint:dotTint];
    [self relayoutDots];
}

- (void)relayoutDots {
    if (!self.rootViewController.view) return;
    [self updateCanvasGeometry];
    UIView *canvas = [self canvasView];
    CGSize size = canvas.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;
    
    // Apple 0x1c2e8: iPad idiom, or regular width and height.
    UITraitCollection *traits = self.traitCollection;
    BOOL isPad = [UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad ||
        (traits.horizontalSizeClass == UIUserInterfaceSizeClassRegular &&
         traits.verticalSizeClass == UIUserInterfaceSizeClassRegular);
    
    // Window safe area expressed in canvas space.
    CGRect safeRect = [canvas convertRect:UIEdgeInsetsInsetRect(self.bounds, self.safeAreaInsets) fromView:self];
    [_renderer layoutInCanvas:canvas safeRect:safeRect isPad:isPad];
}

- (void)advanceDotsBy:(CGPoint)delta motion:(CGPoint)motion interval:(CFTimeInterval)dt {
    [_renderer advanceBy:delta motion:motion interval:dt];
}

- (void)resetDotPhase {
    [_renderer reset];
}

#pragma mark - Canvas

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

@end
