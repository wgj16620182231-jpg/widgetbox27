#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Types adapted from kolbicz/WQFiles WQHotdog.h (GPL-3.0).
typedef NS_ENUM(NSInteger, AILHotdogCheckResult) {
    AILHotdogCheckNone = 0,
    AILHotdogCheckWorks,
    AILHotdogCheckNoConnection,
    AILHotdogCheckNoAccess,
};

typedef NS_ENUM(NSInteger, AILHotdogCarrierState) {
    AILHotdogCarrierMissing = 0,
    AILHotdogCarrierUnchecked,
    AILHotdogCarrierReady,
};

static inline AILHotdogCarrierState AILHotdogCarrierStateFrom(BOOL validated, BOOL fullSearchFailed, BOOL mobileDocumentsHasEntries)
{
    if (validated) return AILHotdogCarrierReady;
    if (fullSearchFailed) return AILHotdogCarrierMissing;
    return mobileDocumentsHasEntries ? AILHotdogCarrierUnchecked : AILHotdogCarrierMissing;
}

typedef NS_ENUM(NSInteger, AILHotdogServiceState) {
    AILHotdogServiceAnswering,
    AILHotdogServiceNotRunning,
    AILHotdogServiceNotAnswering,
    AILHotdogServiceRefusing,
    AILHotdogServiceUnknown,
};

static inline BOOL AILHotdogPlainBookmarkAvailableForVersion(NSInteger major)
{
    return major < 18;
}

/// Minimal, read-only app enumeration based on the hotd0g sandbox technique
/// (lostfnm/hotd0g, GPL-3.0-or-later) as used by kolbicz/WQFiles (GPL-3.0).
/// Only application-list metadata (name / bundle ID / category) is read.
/// No other app's data contents are accessed.
@interface HotdogCore : NSObject

/// Enumerate installed apps. Returns dictionaries with keys
/// name, bundleID, category (@"user"/@"system"/@"unknown"), version (optional).
/// Progress and failure lines are appended to `log`.
/// `carrierFolderPath` may be nil; on iOS 18+ a FileProvider-visible folder
/// bookmark is needed in some cases (the app's own Documents is tried first).
+ (NSArray<NSDictionary<NSString *, NSString *> *> *)enumerateInstalledAppsWithLog:(NSMutableArray<NSString *> *)log
                                                              carrierFolderPath:(nullable NSString *)carrierFolderPath;

@end

NS_ASSUME_NONNULL_END
