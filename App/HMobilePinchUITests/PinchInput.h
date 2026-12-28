#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN
/// XCTest runner only. Sends two horizontal paths with a fixed centroid in screen points.
BOOL HMPinchAt(CGPoint center, CGFloat radius, CGFloat scale, NSError **error);
BOOL HMDragPath(NSArray<NSValue *> *points, double holdAtEnd, NSError **error);
NS_ASSUME_NONNULL_END
