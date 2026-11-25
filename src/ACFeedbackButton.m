//
//  ACFeedbackButton.m
//  ClearGent
//
//  从 src/main.m 拆出，实现逐字未改。
//

#import "ACFeedbackButton.h"

@implementation ACFeedbackButton

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (self.feedbackArea) [self removeTrackingArea:self.feedbackArea];
    self.feedbackArea = [[NSTrackingArea alloc]
        initWithRect:self.bounds
             options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways |
                      NSTrackingInVisibleRect)
               owner:self
            userInfo:nil];
    [self addTrackingArea:self.feedbackArea];
}

// 用 Core Animation 改 scale，不触发 AppKit 重排，动效更顺
- (void)animateScaleTo:(CGFloat)scale spring:(BOOL)spring {
    if (!self.layer) return;
    CGFloat current = 1.0;
    CALayer *shown = self.layer.presentationLayer;
    if (shown) current = [[shown valueForKeyPath:@"transform.scale"] doubleValue];

    CABasicAnimation *anim;
    if (spring) {
        CASpringAnimation *s = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
        s.mass = 1.0;
        s.stiffness = 340;
        s.damping = 17;
        s.initialVelocity = 0;
        s.duration = s.settlingDuration;
        anim = s;
    } else {
        anim = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        anim.duration = 0.12;
        anim.timingFunction = [CAMediaTimingFunction functionWithName:
                                kCAMediaTimingFunctionEaseOut];
    }
    anim.fromValue = @(current);
    anim.toValue = @(scale);
    [self.layer addAnimation:anim forKey:@"feedback.scale"];
    self.layer.transform = CATransform3DMakeScale(scale, scale, 1);
}

- (void)playRipple {
    if (!self.layer) return;
    CGFloat side = MAX(self.bounds.size.width, self.bounds.size.height) * 0.6;
    CAShapeLayer *ring = [CAShapeLayer layer];
    ring.frame = CGRectMake((self.bounds.size.width - side) / 2.0,
                            (self.bounds.size.height - side) / 2.0, side, side);
    ring.path = CGPathCreateWithEllipseInRect(ring.bounds, NULL);
    ring.fillColor = [NSColor colorWithWhite:1.0 alpha:0.35].CGColor;
    ring.opacity = 0;
    [self.layer addSublayer:ring];

    CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    scale.fromValue = @(0.4);
    scale.toValue = @(2.4);
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(0.5);
    fade.toValue = @(0.0);
    CAAnimationGroup *group = [CAAnimationGroup animation];
    group.animations = @[scale, fade];
    group.duration = 0.45;
    group.timingFunction = [CAMediaTimingFunction functionWithName:
                            kCAMediaTimingFunctionEaseOut];
    [ring addAnimation:group forKey:@"ripple"];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [ring removeFromSuperlayer]; });
}

- (void)mouseEntered:(NSEvent *)event {
    self.hovering = YES;
    [[NSCursor pointingHandCursor] set];
    [self animateScaleTo:1.04 spring:NO];
}

- (void)mouseExited:(NSEvent *)event {
    self.hovering = NO;
    [self animateScaleTo:1.0 spring:NO];
}

- (void)mouseDown:(NSEvent *)event {
    [self animateScaleTo:0.94 spring:NO];
    [self playRipple];
    [super mouseDown:event];
    [self animateScaleTo:self.hovering ? 1.04 : 1.0 spring:YES];
}
@end
