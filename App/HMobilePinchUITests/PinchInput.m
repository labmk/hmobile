#import "PinchInput.h"
#import <UIKit/UIKit.h>

// Private XCTest selectors used by Appium/WebDriverAgent. Runtime checks turn SDK drift
// into an invalid probe. No private API is linked into the application under test.
@interface NSObject (HMPinchEventSelectors)
- (instancetype)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (instancetype)initWithName:(NSString *)name interfaceOrientation:(long long)orientation;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
- (void)addPointerEventPath:(id)path;
- (BOOL)synthesizeWithError:(NSError **)error;
@end

static BOOL HMTouchClassesAvailable(Class pathClass, Class recordClass) {
    return  [pathClass instancesRespondToSelector:@selector(initForTouchAtPoint:offset:)] &&
        [pathClass instancesRespondToSelector:@selector(moveToPoint:atOffset:)] &&
        [pathClass instancesRespondToSelector:@selector(liftUpAtOffset:)] &&
        [recordClass instancesRespondToSelector:@selector(initWithName:interfaceOrientation:)] &&
        [recordClass instancesRespondToSelector:@selector(addPointerEventPath:)] &&
        [recordClass instancesRespondToSelector:@selector(synthesizeWithError:)];
}

BOOL HMPinchAt(CGPoint center, CGFloat radius, CGFloat scale, NSError **error) {
    @try {
        Class pathClass = NSClassFromString(@"XCPointerEventPath");
        Class recordClass = NSClassFromString(@"XCSynthesizedEventRecord");
        if (HMTouchClassesAvailable(pathClass, recordClass) && radius > 0 && scale > 0) {
            id record = [[recordClass alloc] initWithName:@"hm-pinch" interfaceOrientation:UIInterfaceOrientationPortrait];
            for (NSInteger side = -1; side <= 1; side += 2) {
                id path = [[pathClass alloc] initForTouchAtPoint:CGPointMake(center.x + side * radius, center.y) offset:0];
                for (NSInteger i = 1; i <= 40; i++) {
                    CGFloat amount = 1 + (scale - 1) * i / 40.0;
                    [path moveToPoint:CGPointMake(center.x + side * radius * amount, center.y) atOffset:0.08 + i * 0.02];
                }
                [path liftUpAtOffset:0.94];
                [record addPointerEventPath:path];
            }
            NSError *nativeError = nil;
            if ([record synthesizeWithError:&nativeError]) { return YES; }
        }
    } @catch (NSException *exception) {
        // Export a controlled error, never exception text or application data.
    }
    if (error) {
        *error = [NSError errorWithDomain:@"HMPinchInput" code:1
                                userInfo:@{NSLocalizedDescriptionKey: @"XCTest touch synthesis unavailable or failed"}];
    }
    return NO;
}

BOOL HMDragPath(NSArray<NSValue *> *points, double holdAtEnd, NSError **error) {
    @try {
        Class pathClass = NSClassFromString(@"XCPointerEventPath");
        Class recordClass = NSClassFromString(@"XCSynthesizedEventRecord");
        if (HMTouchClassesAvailable(pathClass, recordClass) && points.count >= 2 && holdAtEnd >= 0) {
            id record = [[recordClass alloc] initWithName:@"hm-slide" interfaceOrientation:UIInterfaceOrientationPortrait];
            id path = [[pathClass alloc] initForTouchAtPoint:points.firstObject.CGPointValue offset:0];
            double offset = 0.06;
            for (NSUInteger index = 1; index < points.count; index++) {
                CGPoint from = points[index - 1].CGPointValue;
                CGPoint to = points[index].CGPointValue;
                for (NSUInteger step = 1; step <= 12; step++) {
                    CGFloat fraction = step / 12.0;
                    CGPoint point = CGPointMake(from.x + (to.x - from.x) * fraction, from.y + (to.y - from.y) * fraction);
                    [path moveToPoint:point atOffset:offset];
                    offset += 0.02;
                }
            }
            [path liftUpAtOffset:offset + holdAtEnd];
            [record addPointerEventPath:path];
            NSError *nativeError = nil;
            if ([record synthesizeWithError:&nativeError]) { return YES; }
        }
    } @catch (NSException *exception) {
        // Keep native exception contents local to XCTest.
    }
    if (error) {
        *error = [NSError errorWithDomain:@"HMPinchInput" code:2
                                userInfo:@{NSLocalizedDescriptionKey: @"XCTest drag synthesis unavailable or failed"}];
    }
    return NO;
}
