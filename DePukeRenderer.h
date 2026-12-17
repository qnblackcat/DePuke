#pragma once

#import <UIKit/UIKit.h>

// A cue pattern drawn into the overlay's canvas. The window owns the canvas
// (sized and rotated to the app's orientation) and drives the renderer; the
// renderer owns its views and the motion response.
@protocol DePukeRenderer <NSObject>

// Appearance settings (iOS 27 Customize Appearance). sizeMode: 0 Small,
// 1 Default, 2 Larger. tint: 0 grayscale, 1...6 red...purple. Takes effect at
// the next -layoutInCanvas:safeRect:isPad:.
- (void)configureWithSizeMode:(NSInteger)sizeMode
                     moreDots:(BOOL)moreDots
                        alpha:(CGFloat)alpha
                         tint:(NSInteger)tint;

// (Re)builds the views for the canvas size. safeRect is the window's safe area
// in canvas space. Called on setup, rotation and settings change.
- (void)layoutInCanvas:(UIView *)canvas safeRect:(CGRect)safeRect isPad:(BOOL)isPad;

// One frame. delta: scroll in canvas points. motion: processed cue in G.
- (void)advanceBy:(CGPoint)delta motion:(CGPoint)motion interval:(CFTimeInterval)dt;

// Back to rest (overlay hidden or motion restarted).
- (void)reset;

// Removes every view from the canvas, before switching to another renderer.
- (void)removeFromCanvas;

@end
