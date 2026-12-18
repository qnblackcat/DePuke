#pragma once

#import <UIKit/UIKit.h>
// QuartzCore private API (theos vendor headers), present on iOS 15 - 17.
#import <QuartzCore/CABackdropLayer.h>
#import <QuartzCore/CAFilter.h>

// Shared look of the cues (iOS 27 Customize Appearance, RESEARCH.md section 9):
// dot size, color tint, opacity and the adaptive backdrop filters. Used by
// every renderer, so a new pattern looks the same as the grid.

// Layer opacity (section 9.2): 0.85 for grayscale dots, 0.63 for tinted dots.
// The Opacity setting defaults to 0.85, tinted dots are scaled to match.
static const CGFloat kDPGrayscaleOpacity = 0.85;
static const CGFloat kDPTintedOpacity    = 0.63;

// Base dot size in points for the Dot Size setting: 0 Small, 1 Default,
// 2 Larger. iOS 27 uses 12 pt, or 21 pt with Larger Dots (section 9.3).
FOUNDATION_EXTERN CGFloat DPDotSizeForMode(NSInteger sizeMode);
// Same, scaled to the screen like iOS 27's Dynamic particles.
FOUNDATION_EXTERN CGFloat DPDynamicDotSizeForMode(NSInteger sizeMode);

// Tint values match _AXSMotionCuesTintColor: 0 grayscale (nil), then red,
// orange, yellow, green, blue, purple.
FOUNDATION_EXTERN UIColor *DPTintColor(NSInteger tint);

// Apple 0x2952c: the tint color with its saturation scaled.
FOUNDATION_EXTERN UIColor *DPTintColorWithSaturationScale(UIColor *color, CGFloat scale);

// Opacity setting applied to a dot of the given tint (Apple: 0.85 grayscale,
// 0.63 tinted; the setting scales both).
FOUNDATION_EXTERN CGFloat DPEffectiveDotAlpha(CGFloat alpha, NSInteger tint);

// iOS 27 backdrop filter chain for a tint, nil when CAFilter is missing.
FOUNDATION_EXTERN NSArray *DPBackdropFiltersForTint(NSInteger tint);

// A grayscale adaptive backdrop layer in the shared group, nil when
// CABackdropLayer or its filters are missing.
FOUNDATION_EXTERN CABackdropLayer *DPNewAdaptiveBackdropLayer(void);
