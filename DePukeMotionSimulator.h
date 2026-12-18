// Debug only (DEPUKE_DEBUG=1): synthetic CoreMotion samples of a phone upright
// in a car mount, to test the dots without driving.
#import <CoreMotion/CoreMotion.h>

#if DEPUKE_DEBUG

@interface DePukeMotionSimulator : NSObject
@property (nonatomic, assign, readonly) BOOL active;
- (void)start;
- (void)stop;
// One sample at the given time (display link timestamp). Nil when not active.
- (CMDeviceMotion *)motionAtTime:(NSTimeInterval)time;
@end

// Appends a line to /var/mobile/Library/Caches/DePuke.log
void DPDebugLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

#endif
