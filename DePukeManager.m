#import "DePukeManager.h"
#import "DePukeMotionModel.h"
#import "Tweak.h"
#import "DePukeMotionSimulator.h"

// Dot speed per G of processed cue. Apple: position += 60 * dt * 12 * value
// (15 instead of 12 on iPad), see RESEARCH.md section 4.
static const CGFloat kDotSpeedPerGPhone = 60.0 * 12.0;
static const CGFloat kDotSpeedPerGPad   = 60.0 * 15.0;
static const CFTimeInterval kMaxFrameDt = 0.1;
// Posted by SpringBoard when the display turns off / on (state 1 / 0).
static const char *const kScreenBlankedNotification = "com.apple.springboard.hasBlankedScreen";

@interface UIApplication (DePukeSpringBoard)
- (long long)activeInterfaceOrientation;
@end

@interface DePukeManager () {
    CFTimeInterval _lastFrameTimestamp;
    int _screenBlankedToken;
#if DEPUKE_DEBUG
    DePukeMotionSimulator *_simulator;
    CFTimeInterval _lastTriggerCheck;
#endif
}

@property (nonatomic, strong, readwrite) DePukeOverlayWindow *overlayWindow;
@property (nonatomic, strong) CMMotionManager *motionManager;
@property (nonatomic, strong) DePukeMotionModel *motionModel;
@property (nonatomic, strong) CMMotionActivityManager *activityManager;
@property (nonatomic, strong) NSOperationQueue *activityQueue;
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, assign) BOOL isAutomotive;
@property (nonatomic, assign) BOOL isUpdatingMotion;
@property (nonatomic, assign) BOOL screenBlanked;

@end

@implementation DePukeManager

+ (instancetype)sharedInstance {
    static DePukeManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[DePukeManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _enabled = YES;
        _sensitivity = 1.0;
        _dotSizeMode = 1;
        _moreDots = NO;
        _dotAlpha = 0.85;
        _dotTint = 0;
        _smoothingAlpha = 0.4;
        _maxSpeed = 300.0;
        _autoDetect = NO;
        _isAutomotive = NO;
        _lastFrameTimestamp = 0;
        
        _motionManager = [[CMMotionManager alloc] init];
        // Apple processes samples down to dt = 8 ms; 100 Hz keeps us close.
        _motionManager.deviceMotionUpdateInterval = 1.0 / 100.0;
        
        _motionModel = [[DePukeMotionModel alloc] init];
        [self applyModelSettings];
        
        if ([CMMotionActivityManager isActivityAvailable]) {
            _activityManager = [[CMMotionActivityManager alloc] init];
            _activityQueue = [[NSOperationQueue alloc] init];
            _activityQueue.maxConcurrentOperationCount = 1;
            _activityQueue.qualityOfService = NSQualityOfServiceBackground;
        }
        
        [self observeScreenBlanking];
    }
    return self;
}

// Battery: CoreMotion at 100 Hz and the display link stop while the display
// is off, and start again (from rest) when it comes back on.
- (void)observeScreenBlanking {
    _screenBlankedToken = NOTIFY_TOKEN_INVALID;
    __weak typeof(self) weakSelf = self;
    uint32_t status = notify_register_dispatch(kScreenBlankedNotification, &_screenBlankedToken, dispatch_get_main_queue(), ^(int token) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        uint64_t state = 0;
        notify_get_state(token, &state);
        BOOL blanked = state != 0;
        if (blanked == strongSelf.screenBlanked) return;
        strongSelf.screenBlanked = blanked;
        // Before setupOverlay there is nothing to start or stop yet.
        if (strongSelf.overlayWindow) {
            [strongSelf updateOverlayVisibility];
        }
    });
    if (status == NOTIFY_STATUS_OK) {
        uint64_t state = 0;
        notify_get_state(_screenBlankedToken, &state);
        _screenBlanked = state != 0;
    }
}

- (void)setupOverlay {
    if (self.overlayWindow) return;
    
    UIWindowScene *activeScene = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] && scene.activationState == UISceneActivationStateForegroundActive) {
            activeScene = (UIWindowScene *)scene;
            break;
        }
    }
    if (!activeScene) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                activeScene = (UIWindowScene *)scene;
                break;
            }
        }
    }
    
    self.overlayWindow = [[DePukeOverlayWindow alloc] initWithWindowScene:activeScene];
    [self applyAppearance];
    
    [self updateOverlayVisibility];
}

- (void)applyAppearance {
    [self.overlayWindow setPattern:self.pattern];
    [self.overlayWindow configureDotsWithSizeMode:self.dotSizeMode
                                         moreDots:self.moreDots
                                            alpha:self.dotAlpha
                                          dotTint:self.dotTint];
}

- (void)loadPreferences {
    // A reload notification can arrive before SpringBoard finished launching;
    // setupOverlay is followed by loadPreferences, so just wait for that.
    if (!self.overlayWindow) return;
    
    NSDictionary *prefs = DePukeCopyPreferences();
    
    id enabledVal = prefs[kDePukeEnabledKey];
    self.enabled = enabledVal ? [enabledVal boolValue] : YES;
    
    id sensVal = prefs[kDePukeSensitivityKey];
    self.sensitivity = sensVal ? [sensVal doubleValue] : 1.0;
    
    // kDotSizeMode replaced the Larger Dots switch; fall back to it if set.
    id sizeModeVal = prefs[kDePukeDotSizeModeKey];
    if (sizeModeVal) {
        self.dotSizeMode = MAX(0, MIN(2, [sizeModeVal integerValue]));
    } else {
        self.dotSizeMode = [prefs[kDePukeLargerDotsKey] boolValue] ? 2 : 1;
    }
    self.moreDots = [prefs[kDePukeMoreDotsKey] boolValue];
    self.pattern = [prefs[kDePukePatternKey] integerValue] == 1 ? 1 : 0;
    
    id tintVal = prefs[kDePukeDotTintKey];
    self.dotTint = tintVal ? MAX(0, MIN(6, [tintVal integerValue])) : 0;
    
    id alphaVal = prefs[kDePukeDotAlphaKey];
    self.dotAlpha = alphaVal ? [alphaVal doubleValue] : 0.85;
    
    id smoothVal = prefs[kDePukeSmoothingKey];
    self.smoothingAlpha = smoothVal ? [smoothVal doubleValue] : 0.4;
    
    id autoVal = prefs[kDePukeAutoDetectKey];
    self.autoDetect = autoVal ? [autoVal boolValue] : NO;
    
    id maxSpeedVal = prefs[kDePukeMaxSpeedKey];
    self.maxSpeed = maxSpeedVal ? [maxSpeedVal doubleValue] : 300.0;
    
    if (self.overlayWindow) {
        [self applyAppearance];
    }
    
    [self applyModelSettings];
    [self updateOverlayVisibility];
    [self configureActivityTracking];
}

- (void)applyModelSettings {
    // kSmoothing keeps its old direction: higher value = more responsive.
    // 0.02 .. 0.50 maps to a 0.2 .. 5 Hz input cutoff (default 0.4 -> 4 Hz, as iOS 18).
    CGFloat smoothing = MAX(0.02, MIN(0.5, self.smoothingAlpha));
    self.motionModel.inputCutoffHz = smoothing * 10.0;
    self.motionModel.sensitivity = self.sensitivity;
}

- (void)configureActivityTracking {
    if (!self.activityManager) return;
    
    if (self.enabled && self.autoDetect) {
        [self.activityManager startActivityUpdatesToQueue:self.activityQueue withHandler:^(CMMotionActivity *activity) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self.isAutomotive = activity.automotive;
                [self updateOverlayVisibility];
            });
        }];
    } else {
        [self.activityManager stopActivityUpdates];
        self.isAutomotive = NO;
    }
}

- (void)updateOverlayVisibility {
    BOOL shouldBeActive = self.enabled;
    if (self.autoDetect) {
        shouldBeActive = self.enabled && self.isAutomotive;
    }
    if (self.screenBlanked) {
        shouldBeActive = NO;
    }
    
    if (shouldBeActive) {
        if (!self.isUpdatingMotion) {
            [self startMotionUpdates];
        }
        if (self.overlayWindow) {
            self.overlayWindow.hidden = NO;
        }
    } else {
        if (self.isUpdatingMotion) {
            [self stopMotionUpdates];
        }
        if (self.overlayWindow) {
            self.overlayWindow.hidden = YES;
            [self.overlayWindow resetDotPhase];
        }
        [self.motionModel reset];
    }
}

- (void)startMotionUpdates {
    if (self.isUpdatingMotion) return;
    
    if (self.motionManager.isDeviceMotionAvailable) {
        [self.motionModel reset];
        _lastFrameTimestamp = 0;
        [self.motionManager startDeviceMotionUpdatesUsingReferenceFrame:CMAttitudeReferenceFrameXArbitraryZVertical];
        
        if (!self.displayLink) {
            self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(onDisplayLinkTick:)];
            self.displayLink.preferredFrameRateRange = CAFrameRateRangeMake(60.0, 120.0, 60.0);
            [self.displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
        self.isUpdatingMotion = YES;
    }
}

- (void)stopMotionUpdates {
    if (!self.isUpdatingMotion) return;
    
    [self.motionManager stopDeviceMotionUpdates];
    if (self.displayLink) {
        [self.displayLink invalidate];
        self.displayLink = nil;
    }
    self.isUpdatingMotion = NO;
}

// Orientation of the app on screen. SpringBoard keeps following it even with
// rotation lock on, unlike UIKit autorotation of our window.
- (UIInterfaceOrientation)activeAppOrientation {
    static BOOL hasActiveOrientation;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        hasActiveOrientation = [UIApplication instancesRespondToSelector:@selector(activeInterfaceOrientation)];
    });
    if (hasActiveOrientation) {
        return (UIInterfaceOrientation)[[UIApplication sharedApplication] activeInterfaceOrientation];
    }
    UIWindowScene *scene = self.overlayWindow.windowScene;
    return scene ? scene.interfaceOrientation : UIInterfaceOrientationPortrait;
}

- (void)onDisplayLinkTick:(CADisplayLink *)link {
    CFTimeInterval now = link.timestamp;
    CFTimeInterval frameDt = _lastFrameTimestamp > 0 ? now - _lastFrameTimestamp : 0;
    _lastFrameTimestamp = now;
    if (frameDt <= 0 || frameDt > kMaxFrameDt) {
        // First frame or the link was stalled: do not jump the dots.
        frameDt = 0;
    }
    
    // Follow the app on screen, then read back the orientation the dots are
    // really drawn in so motion and drawing always agree.
    [self.overlayWindow setContentOrientation:[self activeAppOrientation]];
    UIInterfaceOrientation orientation = [self.overlayWindow dotSpaceOrientation];
    
    // The model ignores repeated samples, so ticking faster than CoreMotion is fine.
    CMDeviceMotion *motion = self.motionManager.deviceMotion;
#if DEPUKE_DEBUG
    // Debug: `touch /var/mobile/Library/Caches/DePuke.simulate` runs a 40 s
    // synthetic drive in a loop, removing the file stops it.
    if (now - _lastTriggerCheck > 0.5) {
        _lastTriggerCheck = now;
        BOOL wanted = [[NSFileManager defaultManager] fileExistsAtPath:@"/var/mobile/Library/Caches/DePuke.simulate"];
        if (!_simulator) _simulator = [[DePukeMotionSimulator alloc] init];
        if (wanted && !_simulator.active) { [_simulator start]; [self.motionModel reset]; }
        if (!wanted && _simulator.active) { [_simulator stop]; [self.motionModel reset]; }
    }
    if (_simulator.active) motion = [_simulator motionAtTime:now];
#endif
    CGPoint cue = [self.motionModel updateWithMotion:motion orientation:orientation];
    
    if (frameDt <= 0) return;
    
    // Apple style: the processed cue is a dot *velocity*; dots scroll and wrap
    // inside their edge grid instead of being offset and clamped.
    BOOL isPad = [UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad;
    CGFloat speedPerG = isPad ? kDotSpeedPerGPad : kDotSpeedPerGPhone;
    CGFloat maxSpeed = MAX(1.0, self.maxSpeed);
    CGFloat vx = MAX(-maxSpeed, MIN(maxSpeed, cue.x * speedPerG));
    CGFloat vy = MAX(-maxSpeed, MIN(maxSpeed, cue.y * speedPerG));
    
    [self.overlayWindow advanceDotsBy:CGPointMake(vx * frameDt, vy * frameDt) motion:self.motionModel.bandCue interval:frameDt];
}

- (void)dealloc {
    if (_screenBlankedToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_screenBlankedToken);
    }
    [self stopMotionUpdates];
    if (_activityManager) {
        [_activityManager stopActivityUpdates];
    }
}

@end
