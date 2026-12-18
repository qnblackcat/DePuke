#import "DePukeAppearance.h"

// DePuke uses 18 pt for Larger (iOS 27's 21 pt is too big on iPhone) and adds
// Small.
static const CGFloat kSmallDotBaseSize  = 9.0;
static const CGFloat kDotBaseSize       = 12.0;
static const CGFloat kLargerDotBaseSize = 18.0;

// Apple's dot (AXMotionCuesServer 0x1b1e4): a backdrop layer that inverts what
// is behind it, then pushes the result to near black or near white. Light
// content gives a dark dot, dark content a light dot. All dots share one
// group, so the system captures the backdrop once for the whole set.
static NSString *const kBackdropGroupName = @"backdropMotionCues";

// Regular: fixed size in points, like Apple's grid code (12 x 12 on every device).
CGFloat DPDotSizeForMode(NSInteger sizeMode) {
    switch (sizeMode) {
        case 0:  return kSmallDotBaseSize;
        case 2:  return kLargerDotBaseSize;
        default: return kDotBaseSize;
    }
}

// Dynamic: iOS 27 sizes its particles in world units under an orthographic
// camera, so they follow the screen (RESEARCH.md section 10.2). Worked out in
// points: about 1.0x on an iPhone 15 Pro (393 pt), 1.09x on a Pro Max, 1.3x on
// an 11" iPad (820 pt) and 1.6x on a 13" one (1032 pt).
CGFloat DPDynamicDotSizeForMode(NSInteger sizeMode) {
    CGSize screen = [UIScreen mainScreen].bounds.size;
    CGFloat shortSide = MIN(screen.width, screen.height);
    CGFloat scale;
    if ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad) {
        scale = MAX(1.15, MIN(1.65, 1.3 + (shortSide - 820.0) * 0.001415));
    } else {
        scale = MAX(1.0, MIN(1.1, shortSide / 393.0));
    }
    return DPDotSizeForMode(sizeMode) * scale;
}

UIColor *DPTintColor(NSInteger tint) {
    switch (tint) {
        case 1: return [UIColor systemRedColor];
        case 2: return [UIColor systemOrangeColor];
        case 3: return [UIColor systemYellowColor];
        case 4: return [UIColor systemGreenColor];
        case 5: return [UIColor systemBlueColor];
        case 6: return [UIColor systemPurpleColor];
        default: return nil;
    }
}

UIColor *DPTintColorWithSaturationScale(UIColor *color, CGFloat scale) {
    CGFloat hue = 0, saturation = 0, brightness = 0, alpha = 1;
    if (![color getHue:&hue saturation:&saturation brightness:&brightness alpha:&alpha]) {
        return color;
    }
    return [UIColor colorWithHue:hue saturation:saturation * scale brightness:brightness alpha:alpha];
}

CGFloat DPEffectiveDotAlpha(CGFloat alpha, NSInteger tint) {
    if (DPTintColor(tint)) {
        alpha *= kDPTintedOpacity / kDPGrayscaleOpacity;
    }
    return alpha;
}

// iOS 27 filter chain (AXMotionCuesServer 0x29714): invert, contrast,
// luminance curve, blur (radius 0). A tint adds colorAdd with the tint color
// and multiplyColor with the tint at a quarter of its saturation: the near
// black / near white result becomes the tint color, still lighter or darker
// depending on the content behind the dot.
NSArray *DPBackdropFiltersForTint(NSInteger tint) {
    CAFilter *invert = [CAFilter filterWithType:@"colorInvert"];
    CAFilter *contrast = [CAFilter filterWithType:@"colorContrast"];
    [contrast setValue:@4 forKey:@"inputAmount"];
    CAFilter *curve = [CAFilter filterWithType:@"luminanceCurveMap"];
    [curve setValue:@[@0.0, @0.497653, @0.915493, @1.0] forKey:@"inputValues"];
    [curve setValue:@1 forKey:@"inputAmount"];
    CAFilter *blur = [CAFilter filterWithType:@"gaussianBlur"];
    [blur setValue:@0 forKey:@"inputRadius"];
    [blur setValue:@NO forKey:@"inputNormalizedEdges"];

    // A filter type the system does not know gives nil: skip it rather than
    // insert nil into the array.
    NSMutableArray *filters = [NSMutableArray arrayWithCapacity:6];
    if (invert) [filters addObject:invert];
    if (contrast) [filters addObject:contrast];
    if (curve) [filters addObject:curve];
    if (blur) [filters addObject:blur];

    UIColor *color = DPTintColor(tint);
    if (color) {
        CAFilter *add = [CAFilter filterWithType:@"colorAdd"];
        CAFilter *multiply = [CAFilter filterWithType:@"multiplyColor"];
        if (add && multiply) {
            [add setValue:(__bridge id)color.CGColor forKey:@"inputColor"];
            [multiply setValue:(__bridge id)DPTintColorWithSaturationScale(color, 0.25).CGColor forKey:@"inputColor"];
            [filters addObject:add];
            [filters addObject:multiply];
        }
    }
    return filters;
}

CABackdropLayer *DPNewAdaptiveBackdropLayer(void) {
    CABackdropLayer *layer = [CABackdropLayer layer];
    layer.groupName = kBackdropGroupName;
    layer.filters = DPBackdropFiltersForTint(0);
    layer.allowsEdgeAntialiasing = YES;
    layer.masksToBounds = YES;
    return layer;
}
