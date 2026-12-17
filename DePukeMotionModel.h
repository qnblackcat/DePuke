#pragma once

#import <UIKit/UIKit.h>
#import <CoreMotion/CoreMotion.h>

// Motion pipeline ported from iOS 18.4 AXMotionCuesServer (RESEARCH.md
// section 3, function 0x15934):
//  1. Project user acceleration onto the horizontal (vehicle) plane using the
//     filtered gravity vector; zero it when the phone lies perfectly still.
//  2. Input low-pass (Apple 4 Hz), slow bias removal, clamp to +/-0.3 G.
//  3. Short spikes from rotating the phone, and cornering leaking into the
//     longitudinal axis, are pulled towards 0 (omega^2 / g terms).
//  4. Deadzone 0.025 G, dominant axis suppresses the minor one.
//  5. Velocity output (1.5 Hz) and a separate edge-band output (0.1 Hz peak
//     hold, only after 0.5 s of real acceleration).
//
// Outputs are in screen space (x right, y down), in G, already multiplied by
// sensitivity.
@interface DePukeMotionModel : NSObject

// Cutoff of the input low-pass filter in Hz (higher = more responsive).
@property (nonatomic, assign) double inputCutoffHz;
// Gain applied to both outputs.
@property (nonatomic, assign) double sensitivity;

// Dot velocity cue (Apple filterX/YOutput).
@property (nonatomic, assign, readonly) CGPoint output;
// Edge band cue (Apple view output): widens the band of visible dots.
@property (nonatomic, assign, readonly) CGPoint bandCue;

- (void)reset;

// Feeds one CoreMotion sample. Samples with a timestamp that was already
// processed are ignored. Returns the current velocity output.
- (CGPoint)updateWithMotion:(CMDeviceMotion *)motion orientation:(UIInterfaceOrientation)orientation;

@end
