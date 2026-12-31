#import "DescriptorHook.h"
#import <objc/message.h>
#import <objc/runtime.h>

// Blank-but-not-empty name: braille pattern blank (U+2800) survives the
// trimming that made the system ignore the zero-width space in v1.0.0
// and fall back to the host app name under the widget.
static NSString *const WBBlankName = @"\u2800";

static BOOL gWBHookInstalled = NO;
static NSString *gWBLastKind = nil;
static NSInteger gWBTransformCount = 0;
static NSString *gWBLastError = nil;

static void WBNoteError(NSString *message) {
    gWBLastError = [message copy];
}

static BOOL WBIsOurKind(NSString *kind) {
    return [kind hasSuffix:@".transparent"]
        || [kind hasSuffix:@".glass"]
        || [kind hasSuffix:@".color"];
}

static void WBCallBool(id target, SEL selector, BOOL value) {
    if ([target respondsToSelector:selector]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(target, selector, value);
    }
}

static void WBCallUInt(id target, SEL selector, NSUInteger value) {
    if ([target respondsToSelector:selector]) {
        ((void (*)(id, SEL, NSUInteger))objc_msgSend)(target, selector, value);
    }
}

/// Returns a rewritten copy of one widget descriptor, or the original
/// when it is not one of ours / cannot be copied.
static id WBTransformDescriptor(id descriptor) {
    NSString *kind = nil;
    @try {
        id value = ((id (*)(id, SEL))objc_msgSend)(descriptor, sel_registerName("kind"));
        if ([value isKindOfClass:[NSString class]]) kind = value;
    } @catch (__unused NSException *e) {}
    if (!kind || !WBIsOurKind(kind)) return descriptor;

    gWBLastKind = [kind copy];
    id mutableDescriptor = nil;
    @try {
        mutableDescriptor = [descriptor mutableCopy];
    } @catch (__unused NSException *e) {}
    if (!mutableDescriptor) {
        WBNoteError([NSString stringWithFormat:@"descriptor mutableCopy 失败: %@", kind]);
        return descriptor;
    }

    BOOL isTransparent = [kind hasSuffix:@".transparent"];
    BOOL isGlass = [kind hasSuffix:@".glass"];
    if (isTransparent || isGlass) {
        WBCallBool(mutableDescriptor, sel_registerName("setBackgroundRemovable:"), YES);
        WBCallBool(mutableDescriptor, sel_registerName("setTransparent:"), YES);
        if (isGlass) {
            WBCallBool(mutableDescriptor, sel_registerName("setSupportsVibrantContent:"), YES);
        }
        WBCallUInt(mutableDescriptor, sel_registerName("setPreferredBackgroundStyle:"),
                   isTransparent ? 1 : 2);
    }
    // No system label under the widget.
    if ([mutableDescriptor respondsToSelector:sel_registerName("setDisplayName:")]) {
        ((void (*)(id, SEL, id))objc_msgSend)(mutableDescriptor,
                                              sel_registerName("setDisplayName:"),
                                              WBBlankName);
    }
    gWBTransformCount += 1;
    return mutableDescriptor;
}

/// Mirror of WidgetKit's DescriptorFetchResult archive layout, used to
/// decode the system object, rewrite widget descriptors, and re-encode
/// into the real class.
@interface WBDescriptorFetchResult : NSObject <NSSecureCoding>
@property (nonatomic, strong) NSArray *activityDescriptors;
@property (nonatomic, strong) NSArray *controlDescriptors;
@property (nonatomic, strong) NSArray *widgetDescriptors;
@end

@implementation WBDescriptorFetchResult

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if (self = [super init]) {
        Class base = objc_lookUpClass("CHSBaseDescriptor");
        Class control = objc_lookUpClass("CHSControlDescriptor");
        Class widget = objc_lookUpClass("CHSWidgetDescriptor");
        NSMutableSet *activityClasses = [NSMutableSet setWithObject:[NSArray class]];
        if (base) [activityClasses addObject:base];
        NSMutableSet *controlClasses = [NSMutableSet setWithObject:[NSArray class]];
        if (control) [controlClasses addObject:control];
        NSMutableSet *widgetClasses = [NSMutableSet setWithObject:[NSArray class]];
        if (widget) [widgetClasses addObject:widget];

        _activityDescriptors = [coder decodeObjectOfClasses:activityClasses
                                                     forKey:@"activityDescriptors"];
        _controlDescriptors = [coder decodeObjectOfClasses:controlClasses
                                                    forKey:@"controlDescriptors"];
        NSArray *widgets = [coder decodeObjectOfClasses:widgetClasses
                                                 forKey:@"widgetDescriptors"];
        NSMutableArray *rewritten = [NSMutableArray arrayWithCapacity:widgets.count];
        for (id descriptor in widgets) {
            [rewritten addObject:WBTransformDescriptor(descriptor)];
        }
        _widgetDescriptors = [rewritten copy];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:self.activityDescriptors forKey:@"activityDescriptors"];
    [coder encodeObject:self.controlDescriptors forKey:@"controlDescriptors"];
    [coder encodeObject:self.widgetDescriptors forKey:@"widgetDescriptors"];
}

@end

/// Archive -> decode as our mirror (rewrites descriptors) -> archive ->
/// decode as the real DescriptorFetchResult. Any failure returns nil so
/// the caller can pass the original result through untouched.
static id WBRewriteFetchResult(id fetchResult) {
    Class realClass = objc_lookUpClass("_TtC9WidgetKit21DescriptorFetchResult");
    if (!realClass) {
        WBNoteError(@"找不到 DescriptorFetchResult 类");
        return nil;
    }
    @try {
        NSKeyedArchiver *archiver = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
        [fetchResult encodeWithCoder:archiver];
        NSData *data = archiver.encodedData;
        if (!data) return nil;

        NSError *error = nil;
        NSKeyedUnarchiver *unarchiver =
            [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:&error];
        if (error || !unarchiver) {
            WBNoteError([NSString stringWithFormat:@"descriptor 解码失败: %@",
                         error.localizedDescription ?: @"未知"]);
            return nil;
        }
        WBDescriptorFetchResult *mirror =
            [[WBDescriptorFetchResult alloc] initWithCoder:unarchiver];
        [unarchiver finishDecoding];
        if (!mirror) return nil;

        NSKeyedArchiver *archiver2 = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
        [mirror encodeWithCoder:archiver2];
        NSData *data2 = archiver2.encodedData;
        if (!data2) return nil;

        NSKeyedUnarchiver *unarchiver2 =
            [[NSKeyedUnarchiver alloc] initForReadingFromData:data2 error:&error];
        if (error || !unarchiver2) {
            WBNoteError([NSString stringWithFormat:@"descriptor 回编码失败: %@",
                         error.localizedDescription ?: @"未知"]);
            return nil;
        }
        id result = [[realClass alloc] initWithCoder:unarchiver2];
        [unarchiver2 finishDecoding];
        return result;
    } @catch (NSException *e) {
        WBNoteError([NSString stringWithFormat:@"descriptor 改写异常: %@", e.reason ?: e.name]);
        return nil;
    }
}

typedef void (*WBGetDescriptorsIMP)(id, SEL, void (^)(id));
static WBGetDescriptorsIMP gWBOriginalGetDescriptors = NULL;

static void WBGetDescriptors(id self, SEL _cmd, void (^completion)(id)) {
    if (!gWBOriginalGetDescriptors) {
        if (completion) completion(nil);
        return;
    }
    gWBOriginalGetDescriptors(self, _cmd, ^(id fetchResult) {
        id rewritten = fetchResult ? WBRewriteFetchResult(fetchResult) : nil;
        if (completion) completion(rewritten ?: fetchResult);
    });
}

@implementation DescriptorHook

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class exported = objc_lookUpClass(
            "_TtCC9WidgetKit24WidgetExtensionXPCServer14ExportedObject");
        if (!exported) {
            WBNoteError(@"找不到 WidgetExtensionXPCServer.ExportedObject 类");
            return;
        }
        SEL selector = sel_registerName("getAllCurrentDescriptorsWithCompletion:");
        Method method = class_getInstanceMethod(exported, selector);
        if (!method) {
            WBNoteError(@"找不到 getAllCurrentDescriptorsWithCompletion: 方法");
            return;
        }
        gWBOriginalGetDescriptors = (WBGetDescriptorsIMP)method_getImplementation(method);
        method_setImplementation(method, (IMP)WBGetDescriptors);
        gWBHookInstalled = YES;
    });
}

+ (BOOL)descriptorClassFound {
    return objc_lookUpClass("CHSWidgetDescriptor") != nil
        || objc_lookUpClass("CHSMutableWidgetDescriptor") != nil;
}

+ (BOOL)exportedObjectClassFound {
    return objc_lookUpClass(
        "_TtCC9WidgetKit24WidgetExtensionXPCServer14ExportedObject") != nil;
}

+ (BOOL)hookInstalled {
    return gWBHookInstalled;
}

+ (NSString *)lastKindSeen {
    return gWBLastKind;
}

+ (NSInteger)transformCount {
    return gWBTransformCount;
}

+ (NSString *)lastError {
    return gWBLastError;
}

@end
