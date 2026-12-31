#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Own implementation of the private widget-descriptor route that makes a
/// single home-screen widget truly transparent (system draws no card
/// behind it) or blurred, per widget kind. Installed from +load.
@interface DescriptorHook : NSObject
+ (BOOL)descriptorClassFound;
+ (BOOL)hookInstalled;
+ (nullable NSString *)lastKindSeen;
@end

NS_ASSUME_NONNULL_END
