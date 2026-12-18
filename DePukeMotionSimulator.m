#import "DePukeMotionSimulator.h"

#if DEPUKE_DEBUG

static const double kG = 9.81;
static const double kSpeed = 15.0;          // m/s, for the yaw rate of a curve
static const double kSmoothSeconds = 0.25;  // ramps between commands

void DPDebugLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.dateFormat = @"HH:mm:ss.SSS";
    });
    NSString *text = [NSString stringWithFormat:@"%@ %@\n", [formatter stringFromDate:[NSDate date]], line];
    NSString *path = @"/var/mobile/Library/Caches/DePuke.log";
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!handle) {
        [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [handle seekToEndOfFile];
    [handle writeData:[text dataUsingEncoding:NSUTF8StringEncoding]];
    [handle closeFile];
}

// CMDeviceMotion has read-only properties: a subclass supplies the values.
@interface DPSimMotion : CMDeviceMotion
@property (nonatomic, assign) NSTimeInterval simTimestamp;
@property (nonatomic, assign) CMAcceleration simGravity;
@property (nonatomic, assign) CMAcceleration simUserAcceleration;
@property (nonatomic, assign) CMRotationRate simRotationRate;
@end

@implementation DPSimMotion
- (NSTimeInterval)timestamp { return _simTimestamp; }
- (CMAcceleration)gravity { return _simGravity; }
- (CMAcceleration)userAcceleration { return _simUserAcceleration; }
- (CMRotationRate)rotationRate { return _simRotationRate; }
@end

typedef struct { const char *name; double seconds; } DPPhase;
static const DPPhase kPhases[] = {
    {"fast forward", 5}, {"slow forward", 5}, {"curve left", 10}, {"curve right", 10}, {"cruise", 10},
};
static const int kPhaseCount = sizeof(kPhases) / sizeof(kPhases[0]);

static double Rand(double lo, double hi) { return lo + (hi - lo) * drand48(); }

@implementation DePukeMotionSimulator {
    BOOL _active;
    NSTimeInterval _startTime;
    int _phase;
    NSTimeInterval _lastTime;
    double _longG, _latG;                    // smoothed commands
    double _curveTarget, _curveNextChange;   // random curve strength, G
    NSTimeInterval _lastLog;
}

@synthesize active = _active;

- (void)start {
    srand48((long)time(NULL));
    _active = YES;
    _startTime = 0;
    _phase = -1;
    _lastTime = 0;
    _longG = _latG = 0;
    _lastLog = 0;
    DPDebugLog(@"simulator start");
}

- (void)stop {
    if (!_active) return;
    _active = NO;
    DPDebugLog(@"simulator stop");
}

- (CMDeviceMotion *)motionAtTime:(NSTimeInterval)time {
    if (!_active) return nil;
    if (_startTime == 0) _startTime = time;
    double t = time - _startTime;
    double cycle = 0;
    for (int i = 0; i < kPhaseCount; i++) cycle += kPhases[i].seconds;
    double local = fmod(t, cycle);
    int phase = 0;
    double acc = 0;
    for (; phase < kPhaseCount - 1; phase++) {
        if (local < acc + kPhases[phase].seconds) break;
        acc += kPhases[phase].seconds;
    }
    double inPhase = local - acc;
    if (phase != _phase) {
        _phase = phase;
        _curveNextChange = 0;
        DPDebugLog(@"phase: %s (%.0f s)", kPhases[phase].name, kPhases[phase].seconds);
    }

    // Commanded accelerations in the vehicle frame, in G.
    double longCmd = 0, latCmd = 0;   // longitudinal (+ forward), lateral (+ right)
    switch (phase) {
        case 0: longCmd = 0.30; break;
        case 1: longCmd = 0.08; break;
        case 2:
        case 3:
            // Random curve strength, new target every 1.2 - 2.2 s.
            if (inPhase >= _curveNextChange) {
                _curveTarget = Rand(0.08, 0.30);
                _curveNextChange = inPhase + Rand(1.2, 2.2);
                DPDebugLog(@"curve strength %.2f G", _curveTarget);
            }
            latCmd = (phase == 2 ? -1.0 : 1.0) * _curveTarget;
            break;
        default: break;   // cruise: only road vibration
    }

    double dt = _lastTime > 0 ? MIN(time - _lastTime, 0.1) : 0.01;
    _lastTime = time;
    double a = dt / (dt + kSmoothSeconds);
    _longG += (longCmd - _longG) * a;
    _latG += (latCmd - _latG) * a;

    // Phone upright in portrait, back towards the front of the car: device x is
    // the car's right, device -z the car's forward, gravity along -y.
    // A left curve turns counter-clockwise about the up axis (+y): positive.
    double yaw = -_latG * kG / kSpeed;
    double vib = 0.012;   // road vibration, G
    DPSimMotion *motion = [[DPSimMotion alloc] init];
    motion.simTimestamp = time;
    motion.simGravity = (CMAcceleration){Rand(-0.002, 0.002), -1.0, Rand(-0.002, 0.002)};
    motion.simUserAcceleration = (CMAcceleration){_latG + Rand(-vib, vib), Rand(-vib, vib), -_longG + Rand(-vib, vib)};
    motion.simRotationRate = (CMRotationRate){Rand(-0.01, 0.01), yaw + Rand(-0.01, 0.01), Rand(-0.01, 0.01)};

    if (time - _lastLog >= 1.0) {
        _lastLog = time;
        DPDebugLog(@"t=%.0f %s long=%.2f lat=%.2f G", t, kPhases[phase].name, _longG, _latG);
    }
    return motion;
}

@end

#endif
