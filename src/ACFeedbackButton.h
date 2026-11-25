//
//  ACFeedbackButton.h
//  ClearGent
//
//  从 src/main.m 拆出，声明与实现未改动。
//

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>


@interface ACFeedbackButton : NSButton
@property (nonatomic, strong) NSTrackingArea *feedbackArea;
@property (nonatomic, assign) BOOL hovering;
@end
