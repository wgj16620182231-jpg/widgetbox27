#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Runtime-reflection helpers for private LaunchServices APIs.
/// No private headers are used; every call is guarded and logged.
/// These are fallback routes only — on iOS 27 they may be refused,
/// in which case the log explains what happened.
@interface PrivateAPIHelper : NSObject

/// Try LSApplicationWorkspace reflection enumeration.
/// Returns an array of dictionaries with keys:
///   name, bundleID, category (@"user"/@"system"/@"unknown"), version (optional)
/// Human-readable progress/failure lines are appended to `log`.
+ (NSArray<NSDictionary<NSString *, NSString *> *> *)installedAppsViaLaunchServicesWithLog:(NSMutableArray<NSString *> *)log;

/// Try the private system icon API for a bundle ID. Returns nil when refused.
+ (nullable UIImage *)systemIconForBundleID:(NSString *)bundleID scale:(CGFloat)scale;

/// Try LSApplicationProxy for one known bundle ID to get its localized name.
/// Per-app lookup may work even when full enumeration is refused.
+ (nullable NSString *)localizedNameForBundleID:(NSString *)bundleID;

/// Why the most recent localizedName lookup failed (nil if it succeeded or
/// was never called). For the diagnostics page: on iOS 27 this route is
/// expected to be refused, and the log should say so explicitly.
+ (nullable NSString *)lastLocalizedNameDiagnostic;

@end

NS_ASSUME_NONNULL_END
