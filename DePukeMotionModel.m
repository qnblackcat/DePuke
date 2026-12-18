#import "DePukeMotionModel.h"

#pragma mark - Tuning
// Values taken from (or close to) the constants found in iOS 18.4
// AXMotionCuesServer; see RESEARCH.md section 3.

static const double kMinDt                 = 0.008;  // Apple clamps dt to >= 8 ms
static const double kMaxDt                 = 0.25;   // larger gap => reset filters
static const double kGravityCutoffHz       = 0.5;    // stabilizes the horizontal frame
static const double kBiasCutoffHz          = 0.02;   // ~8 s time constant (drift / sustained offset);
                                                     // stands in for Apple's DriftMitigation
static const double kStandardGravity       = 9.81;
static const double kAccelClampG           = 0.3;    // Apple 0x15934
static const double kYawClamp              = 0.5;    // rad/s
static const double kDeadzoneG             = 0.025;
static const double kOutputCutoffHz        = 1.5;    // dot velocity
static const double kViewCutoffHz          = 0.1;    // edge band (slow peak hold)
static const double kSustainG              = 0.05;   // "real" acceleration threshold
static const double kSustainOnTime         = 0.5;    // s above kSustainG to count as sustained
static const double kSustainOffTime        = 0.1;    // s below kSustainG to drop it
static const double kYawSustainOffTime     = 0.05;
static const double kYawTurnTime           = 0.4;    // s of steady turning
static const double kBandGateTime          = 0.5;    // s above kSustainG before the band widens
static const double kTimerCap              = 10.0;
static const double kRotationLeakGain      = 20.0;   // x omega^2 / g, phone rotated in hand
static const double kTurnLeakGainPositive  = 10.0;   // x yaw^2 / g, turn leaking into longitudinal
static const double kTurnLeakGainNegative  = 9.0;
static const double kDominanceMin          = 0.001;
enum { kStaticWindow = 24 };                         // samples (enum: used as an array size)
static const double kStaticVariance        = 1e-5;   // sum of per-axis variances
static const double kMinBasisLength        = 0.2;

#pragma mark - Vector helpers

typedef struct {
    double x, y, z;
} DPVec3;

static inline DPVec3 DPV(double x, double y, double z) {
    DPVec3 v = {x, y, z};
    return v;
}

static inline DPVec3 DPAdd(DPVec3 a, DPVec3 b) { return DPV(a.x + b.x, a.y + b.y, a.z + b.z); }
static inline DPVec3 DPSub(DPVec3 a, DPVec3 b) { return DPV(a.x - b.x, a.y - b.y, a.z - b.z); }
static inline DPVec3 DPScale(DPVec3 a, double s) { return DPV(a.x * s, a.y * s, a.z * s); }
static inline double DPDot(DPVec3 a, DPVec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static inline double DPLength(DPVec3 a) { return sqrt(DPDot(a, a)); }

static inline DPVec3 DPCross(DPVec3 a, DPVec3 b) {
    return DPV(a.y * b.z - a.z * b.y,
               a.z * b.x - a.x * b.z,
               a.x * b.y - a.y * b.x);
}

static inline double DPClamp(double v, double lo, double hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

// One-pole low-pass coefficient for a cutoff in Hz: alpha = dt / (dt + RC), RC = 1 / (2*pi*fc).
// Same form as Apple's LowPassFilter.
static inline double DPAlpha(double dt, double cutoffHz) {
    if (cutoffHz <= 0.0) return 1.0;
    double rc = 1.0 / (2.0 * M_PI * cutoffHz);
    return dt / (dt + rc);
}

static inline double DPSoftDeadzone(double v, double zone) {
    double mag = fabs(v) - zone;
    if (mag <= 0.0) return 0.0;
    return v > 0.0 ? mag : -mag;
}

// Screen axes (right / up) expressed in the CoreMotion device frame
// (x = right edge, y = top edge, z = out of the screen, portrait).
static void DPScreenAxes(UIInterfaceOrientation orientation, DPVec3 *right, DPVec3 *up) {
    switch (orientation) {
        case UIInterfaceOrientationPortraitUpsideDown:
            *right = DPV(-1, 0, 0);
            *up    = DPV(0, -1, 0);
            break;
        case UIInterfaceOrientationLandscapeLeft:
            // Home button on the left: device top points to screen right.
            *right = DPV(0, 1, 0);
            *up    = DPV(-1, 0, 0);
            break;
        case UIInterfaceOrientationLandscapeRight:
            // Home button on the right: device top points to screen left.
            *right = DPV(0, -1, 0);
            *up    = DPV(1, 0, 0);
            break;
        case UIInterfaceOrientationPortrait:
        default:
            *right = DPV(1, 0, 0);
            *up    = DPV(0, 1, 0);
            break;
    }
}

#pragma mark - Model

static inline double DPLowPass(double previous, double value, double dt, double cutoffHz) {
    return previous + (value - previous) * DPAlpha(dt, cutoffHz);
}

// Pulls v towards 0 by amount, never past it.
static inline double DPShrinkTowardsZero(double v, double amount) {
    if (v > 0.0) return MAX(0.0, v - amount);
    return MIN(0.0, v + amount);
}

// Removes the slow bias from a signal, but only where it shrinks it: the bias
// can cancel a steady offset while the signal is on, but it must never turn a
// stopped signal (0) into the opposite value. Otherwise the bias that built up
// while moving would push the dots the other way for ~8 s after stopping.
static inline double DPRemoveBias(double v, double bias) {
    return (v * bias > 0.0) ? DPShrinkTowardsZero(v, fabs(bias)) : v;
}

// Sustained flag (Apple flagAccelX/Y): on after |v| >= 0.05 for onTime,
// off after |v| < 0.05 for offTime.
typedef struct {
    double onTimer, offTimer;
    BOOL on;
} DPSustain;

static void DPSustainUpdate(DPSustain *s, double v, double dt, double onTime, double offTime) {
    if (fabs(v) >= kSustainG) {
        s->offTimer = 0;
        s->onTimer += dt;
        if (s->onTimer >= onTime) s->on = YES;
    } else {
        s->onTimer = 0;
        s->offTimer += dt;
        if (s->offTimer >= offTime) s->on = NO;
    }
}

// Band channel of one axis (Apple 0x15934 tail): only after |v| > 0.05 for
// 0.5 s; magnitude = max(|v|, slow peak-hold filter).
static double DPBandValue(double v, double view, double dt, double *timer) {
    double magnitude = fabs(v);
    if (magnitude <= kSustainG) {
        *timer = 0;
        return 0;
    }
    *timer = MIN(kTimerCap, *timer + dt);
    if (*timer < kBandGateTime || fabs(view) < kDominanceMin) return 0;
    double value = MAX(magnitude, fabs(view));
    return v > 0 ? value : -value;
}

@implementation DePukeMotionModel {
    NSTimeInterval _lastTimestamp;
    BOOL _primed;

    DPVec3 _gravity;        // filtered gravity (device frame, points down)
    DPVec3 _forward;        // last valid horizontal forward axis (device frame)
    BOOL _hasForward;

    // Static detection window (raw user acceleration).
    DPVec3 _staticWindow[kStaticWindow];
    int _staticCount, _staticIndex;

    // Input low-pass (inputCutoffHz, Apple 4 Hz).
    double _latFiltered, _longFiltered;
    double _yawFiltered, _rollFiltered, _pitchFiltered;
    double _latBias, _longBias;           // slow average removed from the signal

    DPSustain _latSustain, _longSustain, _longYawSustain;
    double _turnTimer, _prevYaw;

    double _latOut, _longOut;             // dot velocity (1.5 Hz)
    double _latView, _longView;           // band peak hold (0.1 Hz)
    double _latBandTimer, _longBandTimer;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _inputCutoffHz = 4.0;
        _sensitivity = 1.0;
        [self reset];
    }
    return self;
}

- (void)reset {
    _lastTimestamp = 0;
    _primed = NO;
    _gravity = DPV(0, 0, -1);
    _forward = DPV(0, 1, 0);
    _hasForward = NO;
    [self resetFilters];
}

- (void)resetFilters {
    _staticCount = _staticIndex = 0;
    _latFiltered = _longFiltered = 0;
    _yawFiltered = _rollFiltered = _pitchFiltered = 0;
    _latBias = _longBias = 0;
    _latSustain = _longSustain = _longYawSustain = (DPSustain){0, 0, NO};
    _turnTimer = _prevYaw = 0;
    _latOut = _longOut = 0;
    _latView = _longView = 0;
    _latBandTimer = _longBandTimer = 0;
    _output = CGPointZero;
    _bandCue = CGPointZero;
}

// Apple StaticDetection (0x185dc): a phone lying perfectly still (desk, not
// a car) reads no acceleration at all.
- (BOOL)pushStaticSample:(DPVec3)sample {
    _staticWindow[_staticIndex] = sample;
    _staticIndex = (_staticIndex + 1) % kStaticWindow;
    if (_staticCount < kStaticWindow) _staticCount++;
    if (_staticCount < kStaticWindow) return NO;

    DPVec3 mean = DPV(0, 0, 0);
    for (int i = 0; i < kStaticWindow; i++) mean = DPAdd(mean, _staticWindow[i]);
    mean = DPScale(mean, 1.0 / kStaticWindow);
    double variance = 0;
    for (int i = 0; i < kStaticWindow; i++) {
        DPVec3 d = DPSub(_staticWindow[i], mean);
        variance += DPDot(d, d);
    }
    return variance / kStaticWindow < kStaticVariance;
}

- (CGPoint)updateWithMotion:(CMDeviceMotion *)motion orientation:(UIInterfaceOrientation)orientation {
    if (!motion) return _output;

    NSTimeInterval timestamp = motion.timestamp;
    if (_primed && timestamp <= _lastTimestamp) {
        // Same sample as last tick (display link runs faster than CoreMotion).
        return _output;
    }

    CMAcceleration g = motion.gravity;
    DPVec3 gravityNow = DPV(g.x, g.y, g.z);
    if (DPLength(gravityNow) < 0.1) {
        // No usable gravity estimate (free fall / invalid sample).
        _lastTimestamp = timestamp;
        return _output;
    }

    double dt = timestamp - _lastTimestamp;
    if (!_primed || dt > kMaxDt) {
        // First sample or a long gap (sensor paused): start clean.
        [self resetFilters];
        _gravity = gravityNow;
        _primed = YES;
        dt = kMinDt;
    }
    dt = MAX(dt, kMinDt);
    _lastTimestamp = timestamp;

    // 1. Horizontal frame from filtered gravity. Unlike Apple (pitch only)
    //    this also compensates roll.
    _gravity = DPAdd(_gravity, DPScale(DPSub(gravityNow, _gravity), DPAlpha(dt, kGravityCutoffHz)));
    double gravityLength = DPLength(_gravity);
    if (gravityLength < 0.1) return _output;
    DPVec3 worldUp = DPScale(_gravity, -1.0 / gravityLength);

    DPVec3 screenRight, screenUp;
    DPScreenAxes(orientation, &screenRight, &screenUp);
    DPVec3 screenNormal = DPV(0, 0, 1);

    // "Forward" = where the top of the screen points when the phone lies flat,
    // or where the back of the phone points when it is held upright.
    DPVec3 forwardRaw = DPSub(screenUp, screenNormal);
    DPVec3 forwardHorizontal = DPSub(forwardRaw, DPScale(worldUp, DPDot(forwardRaw, worldUp)));
    double forwardLength = DPLength(forwardHorizontal);
    DPVec3 forward;
    if (forwardLength >= kMinBasisLength) {
        forward = DPScale(forwardHorizontal, 1.0 / forwardLength);
        _forward = forward;
        _hasForward = YES;
    } else if (_hasForward) {
        // Degenerate pose: keep the previous axis, re-flattened against current gravity.
        DPVec3 previous = DPSub(_forward, DPScale(worldUp, DPDot(_forward, worldUp)));
        double previousLength = DPLength(previous);
        if (previousLength < kMinBasisLength) return _output;
        forward = DPScale(previous, 1.0 / previousLength);
    } else {
        return _output;
    }
    // right = forward x up (x = y x z), unit length because forward is perpendicular to up.
    DPVec3 right = DPCross(forward, worldUp);

    // 2. Acceleration (G) and rotation (rad/s) in the vehicle frame.
    CMAcceleration ua = motion.userAcceleration;
    DPVec3 accel = DPV(ua.x, ua.y, ua.z);
    double lateral = DPDot(accel, right);
    double longitudinal = DPDot(accel, forward);
    if ([self pushStaticSample:accel]) {
        lateral = 0;
        longitudinal = 0;
    }

    CMRotationRate rr = motion.rotationRate;
    DPVec3 rotation = DPV(rr.x, rr.y, rr.z);
    double yawRate = DPDot(rotation, worldUp);
    double rollRate = DPDot(rotation, forward);   // tips the phone sideways
    double pitchRate = DPDot(rotation, right);    // tips it forward / back

    // 3. Input low-pass (road vibration), then remove the slow bias (drift,
    //    tilt estimation error, very long curves), then clamp like Apple.
    double cutoff = self.inputCutoffHz;
    _latFiltered = DPLowPass(_latFiltered, lateral, dt, cutoff);
    _longFiltered = DPLowPass(_longFiltered, longitudinal, dt, cutoff);
    _yawFiltered = DPLowPass(_yawFiltered, yawRate, dt, cutoff);
    _rollFiltered = DPLowPass(_rollFiltered, rollRate, dt, cutoff);
    _pitchFiltered = DPLowPass(_pitchFiltered, pitchRate, dt, cutoff);

    _latBias = DPLowPass(_latBias, _latFiltered, dt, kBiasCutoffHz);
    _longBias = DPLowPass(_longBias, _longFiltered, dt, kBiasCutoffHz);

    double lat = DPClamp(DPRemoveBias(_latFiltered, _latBias), -kAccelClampG, kAccelClampG);
    double lon = DPClamp(DPRemoveBias(_longFiltered, _longBias), -kAccelClampG, kAccelClampG);
    double yaw = DPClamp(_yawFiltered, -kYawClamp, kYawClamp);

    // 4. Phone rotated in the hand reads as a short acceleration: until the
    //    signal has lasted 0.5 s, pull it towards 0 by 20 omega^2 / g.
    DPSustainUpdate(&_latSustain, lat, dt, kSustainOnTime, kSustainOffTime);
    if (!_latSustain.on) {
        lat = DPShrinkTowardsZero(lat, kRotationLeakGain * _rollFiltered * _rollFiltered / kStandardGravity);
    }

    // 5. While turning, part of the cornering force leaks into the
    //    longitudinal axis: unless it is a real (sustained, not during a
    //    steady turn) acceleration, remove a yaw^2 term.
    if (yaw * _prevYaw > 0) {
        _turnTimer += dt;
    } else {
        _turnTimer = 0;
    }
    _prevYaw = yaw;
    if (fabs(lon) >= kSustainG) {
        _longYawSustain.offTimer = 0;
        _longYawSustain.onTimer += dt;
        if (_longYawSustain.onTimer >= kSustainOnTime && _turnTimer < kYawTurnTime) _longYawSustain.on = YES;
    } else {
        _longYawSustain.onTimer = 0;
        _longYawSustain.offTimer += dt;
        if (_longYawSustain.offTimer >= kYawSustainOffTime) _longYawSustain.on = NO;
    }
    if (!_longYawSustain.on) {
        double yaw2 = yaw * yaw / kStandardGravity;
        lon = DPShrinkTowardsZero(lon, (lon > 0 ? kTurnLeakGainPositive : kTurnLeakGainNegative) * yaw2);
    }

    DPSustainUpdate(&_longSustain, lon, dt, kSustainOnTime, kSustainOffTime);
    if (!_longSustain.on) {
        lon = DPShrinkTowardsZero(lon, kRotationLeakGain * _pitchFiltered * _pitchFiltered / kStandardGravity);
    }

    // 6. Deadzone, then let the dominant axis suppress the minor one
    //    (minor^3 / major^2) so dots move along one direction.
    lat = DPSoftDeadzone(lat, kDeadzoneG);
    lon = DPSoftDeadzone(lon, kDeadzoneG);
    double latMag = fabs(lat), lonMag = fabs(lon);
    if (lonMag < latMag) {
        if (latMag > kDominanceMin) lon = lon * (lon / lat) * (lon / lat);
    } else if (lonMag > kDominanceMin) {
        lat = lat * (lat / lon) * (lat / lon);
    }

    // 7. Two outputs: velocity (1.5 Hz) and the edge band (0.1 Hz peak hold,
    //    only after 0.5 s of real acceleration).
    _latOut = DPLowPass(_latOut, lat, dt, kOutputCutoffHz);
    _longOut = DPLowPass(_longOut, lon, dt, kOutputCutoffHz);
    _latView = DPLowPass(_latView, lat, dt, kViewCutoffHz);
    _longView = DPLowPass(_longView, lon, dt, kViewCutoffHz);

    double latVelocity = (isfinite(_latOut) && fabs(_latOut) <= 1.0) ? _latOut : 0;
    double longVelocity = (isfinite(_longOut) && fabs(_longOut) <= 1.0) ? _longOut : 0;
    double latBand = DPBandValue(lat, _latView, dt, &_latBandTimer);
    double longBand = DPBandValue(lon, _longView, dt, &_longBandTimer);

    // Screen space. Horizontal sign checked side by side against Vehicle
    // Motion Cues on iPadOS 27 (portrait): dots follow the acceleration.
    //  - vehicle accelerates (longitudinal > 0) -> dots move down (+y), not verified yet
    //  - vehicle turns left (lateral < 0)       -> dots move left (-x)
    double gain = self.sensitivity;
    _output = CGPointMake(latVelocity * gain, longVelocity * gain);
    _bandCue = CGPointMake(latBand * gain, longBand * gain);
    return _output;
}

@end
