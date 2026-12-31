#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Private widget-descriptor route that makes a single home-screen widget
/// truly transparent (system draws no card behind it) or blurred, per
/// widget kind, and blanks the system label under the widget.
///
/// Mechanism (verified against the public ClearAndBlurredWidgets demo,
/// reimplemented here): WidgetKit builds CHSWidgetDescriptor objects in
/// the extension process and hands them to the system through the XPC
/// exported object's getAllCurrentDescriptorsWithCompletion:. Hooking
/// descriptor init/setKind does nothing because the system never sees
/// those instances. The descriptors must be rewritten in the fetch
/// result on its way back to the system: mutableCopy each descriptor of
/// our kinds, set backgroundRemovable / transparent /
/// preferredBackgroundStyle (1 = clear, 2 = blur), then re-encode.
@interface DescriptorHook : NSObject
+ (BOOL)descriptorClassFound;
+ (BOOL)exportedObjectClassFound;
+ (BOOL)hookInstalled;
+ (nullable NSString *)lastKindSeen;
+ (NSInteger)transformCount;
+ (nullable NSString *)lastError;
@end

NS_ASSUME_NONNULL_END
