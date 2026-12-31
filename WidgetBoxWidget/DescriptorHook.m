#import "DescriptorHook.h"
#import <objc/runtime.h>

static BOOL gWBHookInstalled = NO;
static NSString *gWBLastKind = nil;

static void WBApplyStyle(id descriptor) {
    if (!descriptor) return;
    NSString *kind = nil;
    @try {
        id value = [descriptor valueForKey:@"kind"];
        if ([value isKindOfClass:[NSString class]]) kind = value;
    } @catch (__unused NSException *e) {}
    if (!kind) return;
    gWBLastKind = [kind copy];

    BOOL isTransparent = [kind hasSuffix:@".transparent"];
    BOOL isGlass = [kind hasSuffix:@".glass"];
    if (!isTransparent && !isGlass && ![kind hasSuffix:@".color"]) return;

    @try {
        if ([descriptor respondsToSelector:@selector(setBackgroundRemovable:)]) {
            [descriptor setValue:@(isTransparent || isGlass) forKey:@"backgroundRemovable"];
        }
    } @catch (__unused NSException *e) {}
    @try {
        if ([descriptor respondsToSelector:@selector(setTransparent:)]) {
            [descriptor setValue:@(isTransparent) forKey:@"transparent"];
        }
    } @catch (__unused NSException *e) {}
    @try {
        if ([descriptor respondsToSelector:@selector(setPreferredBackgroundStyle:)]) {
            NSInteger style = isTransparent ? 1 : (isGlass ? 2 : 0);
            [descriptor setValue:@(style) forKey:@"preferredBackgroundStyle"];
        }
    } @catch (__unused NSException *e) {}
    // Hide the system label under the widget: blank the descriptor's
    // display name when the field exists (zero-width space, not empty,
    // so the system does not fall back to the app name).
    @try {
        if ([descriptor respondsToSelector:@selector(setDisplayName:)]) {
            [descriptor setValue:@"\u200B" forKey:@"displayName"];
        }
    } @catch (__unused NSException *e) {}
}

@interface NSObject (WBDescriptorHook)
- (instancetype)wb_init;
- (void)wb_setKind:(NSString *)kind;
@end

@implementation NSObject (WBDescriptorHook)
- (instancetype)wb_init {
    id instance = [self wb_init]; // original init after swizzle
    WBApplyStyle(instance);
    return instance;
}
- (void)wb_setKind:(NSString *)kind {
    [self wb_setKind:kind]; // original setKind: after swizzle
    WBApplyStyle(self);
}
@end

static BOOL WBSwizzle(Class cls, SEL original, SEL replacement) {
    Method originalMethod = class_getInstanceMethod(cls, original);
    Method replacementMethod = class_getInstanceMethod([NSObject class], replacement);
    if (!originalMethod || !replacementMethod) return NO;
    // If the original method is inherited (e.g. NSObject's init), first
    // copy it onto the descriptor class itself so exchanging never
    // touches the superclass.
    class_addMethod(cls, original,
                    method_getImplementation(originalMethod),
                    method_getTypeEncoding(originalMethod));
    originalMethod = class_getInstanceMethod(cls, original);
    // Add the replacement implementation onto the descriptor class, then
    // exchange the two implementations on that class only.
    class_addMethod(cls, replacement,
                    method_getImplementation(replacementMethod),
                    method_getTypeEncoding(replacementMethod));
    Method added = class_getInstanceMethod(cls, replacement);
    if (!originalMethod || !added) return NO;
    method_exchangeImplementations(originalMethod, added);
    return YES;
}

@implementation DescriptorHook

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        for (NSString *name in @[@"CHSMutableWidgetDescriptor", @"CHSWidgetDescriptor"]) {
            Class cls = NSClassFromString(name);
            if (!cls) continue;
            BOOL okInit = WBSwizzle(cls, @selector(init), @selector(wb_init));
            BOOL okKind = WBSwizzle(cls, @selector(setKind:), @selector(wb_setKind:));
            if (okInit || okKind) {
                gWBHookInstalled = YES;
                break; // hook one class only; hooking a subclass too can recurse
            }
        }
    });
}

+ (BOOL)descriptorClassFound {
    return NSClassFromString(@"CHSMutableWidgetDescriptor") != nil
        || NSClassFromString(@"CHSWidgetDescriptor") != nil;
}

+ (BOOL)hookInstalled {
    return gWBHookInstalled;
}

+ (NSString *)lastKindSeen {
    return gWBLastKind;
}

@end
