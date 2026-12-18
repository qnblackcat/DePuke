#import "DePukeDynamicRenderer.h"
#import "DePukeAppearance.h"
#import "DePukeDotView.h"

// Emulation of iOS 27's "Dynamic" pattern (RESEARCH.md sections 9.5, 9.9).
//
// Known from AXMotionCuesVFXManager (0x2b518): particle counts and life per
// device / orientation / More Dots, and from particleUpdate: positions ease to
// their target (0.96...1.0 per frame), alpha moves 2 per second, size stays in
// 0.32...0.4. Particles live 1.3...2.0 s and are born again, so the cue is
// never a fixed dot. At rest 3 (iPhone) or 4 (iPad) particles stay on each
// edge, motion brings in more, up to particleCount per edge.
//
// Not known (emitter shape lives in scene.vfxbin): the exact meaning of the
// counts, so the slots below are DePuke's own layout.

// Apple eases 0.96...1.0 per frame and fades at 2 per second; DePuke grows
// quicker, because its cue arrives later than Apple's (see advanceBy). The
// shrink comes after the life, so a dot keeps its full size for its whole life.
static const CGFloat kEaseKeepPerFrame   = 0.92;  // at 60 fps
static const CGFloat kGrowSeconds        = 0.3;
static const CGFloat kShrinkSeconds      = 1.2;
// Dots shrink over this much of the screen width before the inner end of the
// slide strip. The outer end (screen edge) stays short: rest dots sit 6% in.
static const CGFloat kStripInnerRamp     = 0.13;
static const CGFloat kStripOuterRamp     = 0.05;
// Dot velocity (pt/s) per G, as DePukeManager's kDotSpeedPerGPhone.
static const CGFloat kSpeedPerG          = 720.0;
static const CGFloat kMinSizeRatio       = 0.8;   // 0.32 / 0.4
// Same gain as the Regular band (DePukeGridRenderer): the band reaches its
// widest at |cue| * kBandPerG * width = maxBand, i.e. about 0.07 G on a phone.
static const CGFloat kBandPerG           = 2.2;
static const CGFloat kReturnDelay        = 1.5;   // s at rest before the dots go back to their places
static const CGFloat kStillIntensity     = 0.05;  // below this the cue counts as rest
static const CGFloat kSlidePeriodFraction = 0.36;  // x screen width: dots slide along this strip and wrap
static const CGFloat kSlidePeriodMore     = 0.44;
static const CGFloat kMinVerticalInset   = 20.0;
static const CGFloat kMaxSpawnDelay      = 0.5;   // s, extra particles wait up to this before a new life
static const CGFloat kGolden             = 0.6180339887;

typedef struct {
    BOOL     right;
    NSInteger rank;       // slot is in use while rank < active count
    CGFloat  baseY;       // 0...1 down the usable height
    CGFloat  jitterY;     // per life, in usable-height fractions
    CGFloat  jitterX;     // per life, 0...1 of half a dot
    CGFloat  wanderY;     // rest particles: where they reappear while moving, usable-height fractions
    CGFloat  wanderX;     // rest particles: how far in they reappear while moving, x screen width
    CGFloat  depth;       // extra particles: 0...1 across the band, new every life
    CGFloat  sizeRatio;
    CGFloat  age, life;
    CGFloat  alpha;
    CGPoint  position;
} DPSlot;

// count: particleCount, center: particleCountCenter, rest: particleCountTopBottom.
// pool: slots per edge, particleCount plus a third of the centre particles (those
// appear scattered further in, so they are shared by the two edges).
typedef struct { NSInteger count, center, pool, rest, columns; CGFloat life; } DPDynamicSpec;

// particleCount / particleCountTopBottom / particleLife, iOS 27.3.
static DPDynamicSpec DPDynamicSpecFor(BOOL isPad, BOOL landscape, BOOL more) {
    DPDynamicSpec s;
    if (isPad) {
        s.count = more ? (landscape ? 14 : 16) : (landscape ? 12 : 14);
        s.center = more ? (landscape ? 34 : 24) : (landscape ? 24 : 12);
        s.rest  = more ? (landscape ? 10 : 5) : (landscape ? 8 : 4);
        s.life  = more ? (landscape ? 2.0 : 1.7) : (landscape ? 1.8 : 1.5);
    } else {
        s.count = more ? (landscape ? 10 : 13) : (landscape ? 9 : 11);
        s.center = more ? (landscape ? 30 : 20) : (landscape ? 15 : 10);
        s.rest  = more ? (landscape ? 10 : 5) : (landscape ? 8 : 4); // portrait 4 per edge: set by the user (decoded value is 3), rest as Apple
        s.life  = more ? (landscape ? 1.5 : 1.4) : (landscape ? 1.4 : 1.3);
    }
    // Same lattice columns as Regular, so the rest column lines up with it.
    s.columns = isPad ? (landscape ? 9 : 7) : (landscape ? 7 : 5);
    if (s.rest > s.count) s.count = s.rest;
    s.pool = s.count + s.center / 3;
    return s;
}

static inline CGFloat DPRand(void) { return (CGFloat)drand48(); }

@implementation DePukeDynamicRenderer {
    NSMutableArray<DePukeDotView *> *_views;
    DPSlot *_slots;
    NSInteger _slotCount;        // 2 * per-edge count
    DPDynamicSpec _spec;

    CGFloat _dotSize, _dotAlpha;
    BOOL _moreDots;
    NSInteger _tint;

    CGSize _size;
    CGFloat _topLimit, _bottomLimit;
    CGFloat _scrollY;            // wrapped, fraction of usable height
    CGFloat _drift;              // sideways slide of all particles, points
    CGFloat _wanderMix;          // 0 when still, 1 when moving: rest particles reappear elsewhere
    CGFloat _stillTime;          // s the cue has been at rest
    CGFloat _intensity;          // 0...1 from the cue
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _views = [NSMutableArray array];
        _dotSize = DPDynamicDotSizeForMode(1);
        _dotAlpha = kDPGrayscaleOpacity;
        srand48(0xDE9C);
    }
    return self;
}

- (void)dealloc { free(_slots); }

- (void)configureWithSizeMode:(NSInteger)sizeMode moreDots:(BOOL)moreDots alpha:(CGFloat)alpha tint:(NSInteger)tint {
    _dotSize = DPDynamicDotSizeForMode(sizeMode);
    _moreDots = moreDots;
    _dotAlpha = alpha;
    _tint = tint;
    for (DePukeDotView *view in _views) [view applyTintColor:tint];
    _size = CGSizeZero; // rebuild at the next layout
}

#pragma mark - Layout

- (void)respawnSlot:(DPSlot *)s staggerAge:(BOOL)stagger {
    // Small jitter: a respawn stays close to its old spot, so a dot at rest
    // does not hop over different content (the adaptive color would flip).
    s->jitterY = (DPRand() - 0.5) * 0.12 / MAX(1, _spec.rest);
    s->jitterX = DPRand() * 0.4;
    s->sizeRatio = kMinSizeRatio + (1.0 - kMinSizeRatio) * DPRand();
    s->depth = DPRand();
    // Rest particles keep their slot when still. While the device moves each
    // life they reappear somewhere else along the edge (like Apple's
    // particles, which are born again every life), and return when it stops.
    s->wanderY = (DPRand() - 0.5) * 1.6 / MAX(1, _spec.rest);
    s->wanderX = DPRand() * 0.05;
    // Every particle, rest ones included, has its own life span and waits a
    // random moment before it is born again, so while moving they all come
    // and go unevenly. (At rest nothing ages, the rest particles stay.)
    s->life = _spec.life * (0.6 + 0.8 * DPRand());
    s->age = stagger ? DPRand() * s->life : -DPRand() * kMaxSpawnDelay;
    // Extra particles also pick a new place along the edge every life.
    if (s->rank >= _spec.rest) s->baseY = DPRand();
}

- (void)layoutInCanvas:(UIView *)canvas safeRect:(CGRect)safeRect isPad:(BOOL)isPad {
    CGSize size = canvas.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;

    DPDynamicSpec spec = DPDynamicSpecFor(isPad, size.width > size.height, _moreDots);
    BOOL rebuild = _slotCount != spec.pool * 2 || (NSInteger)_views.count != spec.pool * 2;
    _spec = spec;
    _size = size;
    CGFloat safeTop = MAX(0.0, CGRectGetMinY(safeRect));
    CGFloat safeBottom = MAX(0.0, size.height - CGRectGetMaxY(safeRect));
    _topLimit = MAX(safeTop, kMinVerticalInset) + _dotSize * 0.5;
    _bottomLimit = size.height - MAX(safeBottom, kMinVerticalInset) - _dotSize * 0.5;

    if (rebuild) {
        [self removeFromCanvas];
        free(_slots);
        _slotCount = spec.pool * 2;
        _slots = calloc(_slotCount, sizeof(DPSlot));
        for (NSInteger side = 0; side < 2; side++) {
            for (NSInteger j = 0; j < spec.pool; j++) {
                DPSlot *s = &_slots[side * spec.pool + j];
                s->right = side == 1;
                s->rank = j;
                if (j < spec.rest) {
                    // Rest particles: one column per edge, evenly spaced, the
                    // right edge level with the left one (Apple's learn-more
                    // video: 2 + 2 dots at 26% and 79% of the height).
                    s->baseY = (j + 0.5) / spec.rest;
                } else {
                    // Extra particles: low-discrepancy sequence between them.
                    s->baseY = fmod(0.5 / spec.pool + (j - spec.rest + side * 0.5) * kGolden, 1.0);
                }
                [self respawnSlot:s staggerAge:YES];
                DePukeDotView *dot = [[DePukeDotView alloc] initWithFrame:CGRectMake(0, 0, _dotSize, _dotSize)];
                [dot applyTintColor:_tint];
                dot.hidden = YES;
                [canvas addSubview:dot];
                [_views addObject:dot];
            }
        }
    }
    for (DePukeDotView *dot in _views) {
        [dot setDotSize:_dotSize];
    }
    [self snapToTargets];
}

// Target of a slot: the edge, its row, leaning against the force.
- (CGPoint)targetForSlot:(DPSlot *)s {
    CGFloat width = _size.width;
    CGFloat half = _dotSize * 0.5;
    CGFloat fromEdge = half + s->jitterX * half;
    if (s->rank < _spec.rest) {
        // Rest column where Regular's rest dots sit: its lattice (origin
        // -0.05 W, width 1.1 W) puts the column nearest the edge at
        // 0.5 * column spacing - 0.05 W (6% on an iPhone in portrait).
        CGFloat inset = width * (0.55 / _spec.columns - 0.05);
        fromEdge = MAX(fromEdge, inset + s->jitterX * half);
    }
    if (s->rank < _spec.rest) fromEdge += s->wanderX * width * _wanderMix;
    if (s->rank >= _spec.rest) {
        // Extra particles sit further in, the band widens with the cue.
        CGFloat t = s->depth;
        CGFloat band = width * (_moreDots ? 0.30 : 0.20);
        fromEdge += t * band * MAX(_intensity, 0.35);
    }
    CGFloat x = s->right ? width - fromEdge : fromEdge;

    CGFloat usable = _bottomLimit - _topLimit;
    CGFloat wander = s->rank < _spec.rest ? s->wanderY * _wanderMix : 0.0;
    CGFloat t = fmod(s->baseY + s->jitterY + wander + _scrollY, 1.0);
    if (t < 0) t += 1.0;
    CGFloat y = _topLimit + t * usable;

    return CGPointMake(x, y);
}

- (void)snapToTargets {
    for (NSInteger i = 0; i < _slotCount; i++) {
        _slots[i].position = [self targetForSlot:&_slots[i]];
    }
    [self applyViews];
}

#pragma mark - Frame

- (void)advanceBy:(CGPoint)delta motion:(CGPoint)motion interval:(CFTimeInterval)dt {
    if (_slotCount == 0 || _size.width <= 0 || dt <= 0) return;
    // The band cue only starts after 0.5 s of steady acceleration over 0.05 G
    // (Apple's rule, DePukeMotionModel), so a short push or a shake never
    // reaches it. The dot velocity has no such gate: use whichever is larger.
    CGPoint velocityG = CGPointMake(delta.x / dt / kSpeedPerG, delta.y / dt / kSpeedPerG);
    motion.x = fabs(velocityG.x) > fabs(motion.x) ? velocityG.x : motion.x;
    motion.y = fabs(velocityG.y) > fabs(motion.y) ? velocityG.y : motion.y;
    CGFloat usable = MAX(1.0, _bottomLimit - _topLimit);
    _scrollY = fmod(_scrollY + delta.y / usable, 1.0);
    CGFloat maxBand = _moreDots ? 0.25 : 0.15;
    // The Regular gain, minus a dead zone so that a small leftover of the
    // filters (velocity tail, band bias) counts as rest: the dots must come
    // back to their default places once the motion stops.
    CGFloat raw = MAX(fabs(motion.x), fabs(motion.y)) * kBandPerG / maxBand;
    _intensity = MIN(1.0, MAX(0.0, (raw - 0.12) / 0.88));

    // Apple's per-frame ease, converted to the frame time.
    CGFloat ease = 1.0 - pow(kEaseKeepPerFrame, dt * 60.0);
    NSInteger active = _spec.rest + (NSInteger)lround((_spec.pool - _spec.rest) * _intensity);
    CGFloat growRate = 1.0 / kGrowSeconds;
    CGFloat shrinkRate = 1.0 / kShrinkSeconds;
    BOOL still = _intensity < kStillIntensity;
    _stillTime = still ? _stillTime + dt : 0.0;
    // The dots hold where they are for a moment before they go back.
    BOOL returning = still && _stillTime > kReturnDelay;
    _wanderMix += ((returning ? 0.0 : 1.0) - _wanderMix) * MIN(1.0, dt * 6.0);

    // Sideways, the particles slide at the same speed as the Regular dots
    // (delta is their velocity integrated, DePukeManager). Down the edge they
    // already do through _scrollY. The slide is limited, and unwinds at rest.
    // They slide along a strip next to the edge and wrap around (a dot leaving
    // the strip has shrunk to nothing, one entering it grows), so a long curve
    // keeps them moving instead of stopping at a limit.
    CGFloat period = _size.width * (_moreDots ? kSlidePeriodMore : kSlidePeriodFraction);
    _drift = fmod(_drift + delta.x, period);
    if (_drift > period * 0.5) _drift -= period;
    if (_drift < -period * 0.5) _drift += period;
    if (returning) {
        _drift *= pow(0.94, dt * 60.0);
        // Back to the default rows: unwind the accumulated scroll.
        CGFloat offset = _scrollY > 0.5 ? _scrollY - 1.0 : _scrollY;
        offset *= pow(0.94, dt * 60.0);
        _scrollY = fmod(offset + 1.0, 1.0);
    }

    for (NSInteger i = 0; i < _slotCount; i++) {
        DPSlot *s = &_slots[i];
        BOOL inUse = s->rank < active;
        if (inUse) {
            CGFloat envelope = 1.0;
            // Like Apple's particleUpdate, alpha only moves while the cue is
            // above its threshold. At rest the particles stay put at full
            // alpha: a fading adaptive dot blends with the content behind it
            // and would keep changing color.
            if (!still) {
                s->age += dt;
                if (s->age >= s->life + kShrinkSeconds) {
                    [self respawnSlot:s staggerAge:NO];
                    s->position = [self targetForSlot:s]; // invisible at this point
                }
                envelope = s->age < s->life
                    ? MIN(1.0, s->age * growRate)
                    : 1.0 - (s->age - s->life) * shrinkRate;
            }
            s->alpha = MIN(MAX(envelope, 0.0), s->alpha + dt * growRate);
        } else {
            s->alpha = MAX(0.0, s->alpha - dt * shrinkRate);
            if (s->alpha <= 0.0) s->age = 0.0;   // fades in again when called back
        }

        CGPoint target = [self targetForSlot:s];
        CGPoint p = s->position;
        if (fabs(target.y - p.y) > usable * 0.5) p.y = target.y; // wrapped over an end
        p.x += (target.x - p.x) * ease;
        p.y += (target.y - p.y) * ease;
        s->position = p;
    }
    [self applyViews];
}

- (void)applyViews {
    CGFloat alpha = DPEffectiveDotAlpha(_dotAlpha, _tint);
    for (NSInteger i = 0; i < _slotCount; i++) {
        DPSlot *s = &_slots[i];
        DePukeDotView *dot = _views[i];
        if (s->alpha < 0.01) { [dot hideDot]; continue; }
        // Drift follows the cue directly (same direction the Regular dots
        // slide). It is added after the easing: easing it as well would put a
        // second lag on top of the cue's own 1.5 Hz filter.
        CGFloat width = _size.width;
        CGFloat period = width * (_moreDots ? kSlidePeriodMore : kSlidePeriodFraction);
        CGFloat fromEdge = s->right ? width - s->position.x : s->position.x;
        // Dots on both edges move the same way on screen.
        fromEdge = fmod(fromEdge + (s->right ? -_drift : _drift), period);
        if (fromEdge < 0) fromEdge += period;
        CGPoint center = CGPointMake(s->right ? width - fromEdge : fromEdge, s->position.y);
        // Shrink away towards both ends of the strip.
        CGFloat inEnd = MIN(1.0, fromEdge / (width * kStripOuterRamp));
        CGFloat outEnd = MIN(1.0, (period - fromEdge) / (width * kStripInnerRamp));
        CGFloat strip = MIN(inEnd, outEnd);
        strip = strip * strip * (3.0 - 2.0 * strip);
        // Extra particles shrink the further in they are, like the lattice ramp.
        CGFloat scale = s->sizeRatio;
        if (s->rank >= _spec.rest) {
            CGFloat t = s->depth;
            scale *= 1.0 - 0.45 * t;
        }
        // Like Regular, a dot grows from nothing and shrinks away instead of
        // fading: a half transparent adaptive dot also changes color.
        CGFloat grow = s->alpha * s->alpha * (3.0 - 2.0 * s->alpha);   // smoothstep
        if (grow * strip < 0.03) { [dot hideDot]; continue; }
        scale *= grow * strip;
        [dot showAtCenter:center scale:scale alpha:alpha];
    }
}

- (void)reset {
    _intensity = 0;
    _drift = 0;
    _wanderMix = 0;
    _stillTime = 0;
    _scrollY = 0;
    for (NSInteger i = 0; i < _slotCount; i++) {
        [self respawnSlot:&_slots[i] staggerAge:YES];
        _slots[i].alpha = _slots[i].rank < _spec.rest ? 1.0 : 0.0;
    }
    if (_slotCount) [self snapToTargets];
}

- (void)removeFromCanvas {
    for (DePukeDotView *view in _views) [view removeFromSuperview];
    [_views removeAllObjects];
    _slotCount = 0;
}

@end
