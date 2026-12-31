#import "PrivateAPIHelper.h"
#import <objc/runtime.h>
#import <objc/message.h>

static id AILCall(id target, NSString *selectorName) {
    SEL sel = NSSelectorFromString(selectorName);
    if (!target || ![target respondsToSelector:sel]) return nil;
    id (*msgSend)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return msgSend(target, sel);
}

static NSString *AILString(id target, NSArray<NSString *> *selectorNames) {
    for (NSString *name in selectorNames) {
        id value = nil;
        @try { value = AILCall(target, name); } @catch (__unused NSException *e) { value = nil; }
        if ([value isKindOfClass:[NSString class]] && [(NSString *)value length] > 0) {
            return value;
        }
    }
    return nil;
}

@implementation PrivateAPIHelper

+ (NSArray<NSDictionary<NSString *, NSString *> *> *)installedAppsViaLaunchServicesWithLog:(NSMutableArray<NSString *> *)log {
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *results = [NSMutableArray array];
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!workspaceClass) {
        [log addObject:@"LSApplicationWorkspace 类不存在"];
        return results;
    }
    id workspace = nil;
    @try {
        workspace = AILCall(workspaceClass, @"defaultWorkspace");
    } @catch (NSException *e) {
        [log addObject:[NSString stringWithFormat:@"defaultWorkspace 异常: %@ %@", e.name, e.reason ?: @""]];
        return results;
    }
    if (!workspace) {
        [log addObject:@"defaultWorkspace 返回 nil"];
        return results;
    }

    NSArray *proxies = nil;
    for (NSString *selectorName in @[@"allInstalledApplications", @"allApplications"]) {
        @try {
            id value = AILCall(workspace, selectorName);
            if ([value isKindOfClass:[NSArray class]]) {
                proxies = value;
                [log addObject:[NSString stringWithFormat:@"%@ 返回 %lu 条", selectorName, (unsigned long)proxies.count]];
                if (proxies.count > 0) break;
            } else {
                [log addObject:[NSString stringWithFormat:@"%@ 未返回数组", selectorName]];
            }
        } @catch (NSException *e) {
            [log addObject:[NSString stringWithFormat:@"%@ 异常: %@ %@", selectorName, e.name, e.reason ?: @""]];
        }
    }
    if (!proxies) return results;

    for (id proxy in proxies) {
        @autoreleasepool {
            NSString *bundleID = AILString(proxy, @[@"applicationIdentifier", @"bundleIdentifier"]);
            if (!bundleID) continue;
            NSString *name = AILString(proxy, @[@"localizedName", @"localizedShortName", @"itemName"]) ?: bundleID;
            NSString *type = AILString(proxy, @[@"applicationType"]);
            NSString *category = @"unknown";
            if (type) {
                if ([type isEqualToString:@"System"]) category = @"system";
                else if ([type isEqualToString:@"User"]) category = @"user";
            } else if ([bundleID hasPrefix:@"com.apple."]) {
                category = @"system";
            } else {
                category = @"user";
            }
            NSMutableDictionary *entry = [NSMutableDictionary dictionary];
            entry[@"name"] = name;
            entry[@"bundleID"] = bundleID;
            entry[@"category"] = category;
            NSString *version = AILString(proxy, @[@"shortVersionString", @"bundleShortVersionString"]);
            if (version) entry[@"version"] = version;
            [results addObject:entry];
        }
    }
    [log addObject:[NSString stringWithFormat:@"解析出 %lu 个应用", (unsigned long)results.count]];
    return results;
}

+ (UIImage *)systemIconForBundleID:(NSString *)bundleID scale:(CGFloat)scale {
    SEL sel = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
    if (![UIImage respondsToSelector:sel]) return nil;
    UIImage *image = nil;
    // Format codes vary by iOS version (2 = large/home-screen in most
    // references, 1 and 10 appear in others). Try each, keep the largest.
    for (NSNumber *format in @[@2, @1, @10]) {
        @try {
            UIImage *(*msgSend)(id, SEL, NSString *, NSInteger, CGFloat) =
                (UIImage *(*)(id, SEL, NSString *, NSInteger, CGFloat))objc_msgSend;
            UIImage *candidate = msgSend([UIImage class], sel, bundleID, format.integerValue, scale);
            if (candidate && (!image || candidate.size.width > image.size.width)) {
                image = candidate;
            }
        } @catch (__unused NSException *e) {
            // try next format
        }
    }
    // The API sometimes returns a generic placeholder; a tiny image is not useful.
    if (image && image.size.width < 20) return nil;
    return image;
}

static NSString *gAILLastNameDiagnostic = nil;

+ (NSString *)lastLocalizedNameDiagnostic {
    return gAILLastNameDiagnostic;
}

+ (NSString *)localizedNameForBundleID:(NSString *)bundleID {
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    if (!proxyClass) {
        gAILLastNameDiagnostic = @"LSApplicationProxy 类不存在";
        return nil;
    }
    id proxy = nil;
    @try {
        SEL sel = NSSelectorFromString(@"applicationProxyForIdentifier:");
        if (![proxyClass respondsToSelector:sel]) {
            gAILLastNameDiagnostic = @"applicationProxyForIdentifier: 不可用";
            return nil;
        }
        id (*msgSend)(id, SEL, NSString *) = (id (*)(id, SEL, NSString *))objc_msgSend;
        proxy = msgSend(proxyClass, sel, bundleID);
    } @catch (NSException *e) {
        gAILLastNameDiagnostic = [NSString stringWithFormat:@"applicationProxyForIdentifier: 异常 %@ %@",
                                  e.name, e.reason ?: @""];
        return nil;
    }
    if (!proxy) {
        gAILLastNameDiagnostic = @"applicationProxyForIdentifier: 返回 nil（系统拒绝）";
        return nil;
    }
    NSString *name = AILString(proxy, @[@"localizedName", @"localizedShortName", @"itemName"]);
    if (!name) {
        gAILLastNameDiagnostic = @"proxy 已拿到但 localizedName 为空";
    } else if ([name isEqualToString:bundleID]) {
        gAILLastNameDiagnostic = @"localizedName 只返回 Bundle ID 本身";
        return nil;
    } else {
        gAILLastNameDiagnostic = nil;
    }
    return name;
}

@end
