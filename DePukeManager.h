#pragma once

#import <UIKit/UIKit.h>
#import <CoreMotion/CoreMotion.h>
#import <QuartzCore/QuartzCore.h>
#import "DePukeOverlayWindow.h"

@interface DePukeManager : NSObject

@property (nonatomic, strong, readonly) DePukeOverlayWindow *overlayWindow;

// Preferences
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) CGFloat sensitivity;
// 0 Small (8 pt), 1 Default (12 pt), 2 Larger (16 pt).
@property (nonatomic, assign) NSInteger dotSizeMode;
// iOS 27 Pattern: 0 Regular (lattice), 1 Dynamic (particles).
@property (nonatomic, assign) NSInteger pattern;
@property (nonatomic, assign) BOOL moreDots;
@property (nonatomic, assign) CGFloat dotAlpha;
// iOS 27 Color: 0 grayscale, 1 red, 2 orange, 3 yellow, 4 green, 5 blue, 6 purple.
@property (nonatomic, assign) NSInteger dotTint;
@property (nonatomic, assign) CGFloat smoothingAlpha;   // input LPF cutoff = smoothingAlpha * 10 Hz
@property (nonatomic, assign) CGFloat maxSpeed;         // max dot speed (pt/s)
@property (nonatomic, assign) BOOL autoDetect;

+ (instancetype)sharedInstance;

- (void)setupOverlay;
- (void)loadPreferences;
- (void)startMotionUpdates;
- (void)stopMotionUpdates;
- (void)updateOverlayVisibility;

@end
