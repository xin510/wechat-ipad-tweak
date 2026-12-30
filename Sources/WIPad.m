// WIPad.m
// WeChat iPad-mode tweak for TrollStore + TrollFools injection (non-jailbreak).
//
// Design goals (see README.md):
//  1. Let an iPhone present itself as an iPad during WeChat QR-code login.
//  2. Keep voice/video calls working (microphone) after iPad-mode login.
//  3. Keep video / Channels (视频号) UI fully visible on the iPhone screen.
//  4. Stay version-agnostic across WeChat 8.0.33 - 8.0.81: only public
//     system APIs are hooked, no WeChat private class names or offsets.
//
// Core idea: spoof selectively, by phase.
//  - Login phase: UIDevice reports iPad, so WeChat offers QR login.
//  - After the main UI appears: UIDevice / trait collection report iPhone /
//    compact again, so UIKit lays out for the real screen and the call UI
//    takes the iPhone path. `model` keeps reporting iPad so the device
//    identity seen by the server does not flip mid-session.
//
// This is a v0.1 diagnostic prototype. It logs to Documents/WIPad.log so the
// exact behaviour on a given WeChat version can be checked and refined.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>

#pragma mark - State

static BOOL gLoggedInPhase = NO;          // NO = login phase, YES = main UI seen
static BOOL gInstalled = NO;
static NSInteger gDecisionLogCount = 0;   // throttle sampled decision logs
static dispatch_queue_t gLogQueue = NULL;

static BOOL WIPadEnabled(void) {
    NSNumber *v = [[NSUserDefaults standardUserDefaults] objectForKey:@"WIPadEnabled"];
    return v ? v.boolValue : YES;
}

#pragma mark - Logging

static void WIPadLog(NSString *format, ...) {
    if (!gLogQueue) return;
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    dispatch_async(gLogQueue, ^{
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (!docs) return;
        NSString *path = [docs stringByAppendingPathComponent:@"WIPad.log"];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        if ([attrs fileSize] > 2 * 1024 * 1024) {
            [fm removeItemAtPath:path error:nil];
        }
        if (![fm fileExistsAtPath:path]) {
            [fm createFileAtPath:path contents:nil attributes:nil];
        }
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!fh) return;
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
        @try {
            [fh seekToEndOfFile];
            [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        } @catch (__unused NSException *e) {
        }
        [fh closeFile];
    });
    NSLog(@"[WIPad] %@", msg);
}

#pragma mark - Caller / phase heuristics

static BOOL WIStackContainsAny(NSArray<NSString *> *keywords) {
    // Sampled, guarded: callStackSymbols is not free, and our own logging
    // must never re-enter the hooks below.
    static __thread BOOL inCheck = NO;
    if (inCheck) return NO;
    inCheck = YES;
    BOOL found = NO;
    NSArray<NSString *> *symbols = [NSThread callStackSymbols];
    NSUInteger limit = MIN(symbols.count, (NSUInteger)24);
    for (NSUInteger i = 3; i < limit && !found; i++) {
        NSString *s = symbols[i].lowercaseString;
        for (NSString *k in keywords) {
            if ([s containsString:k]) { found = YES; break; }
        }
    }
    inCheck = NO;
    return found;
}

static BOOL WICallerLooksLikeLoginOrDeviceReport(void) {
    return WIStackContainsAny(@[@"login", @"qrcode", @"qrlogin", @"auth",
                                @"deviceinfo", @"register", @"sync",
                                @"account", @"session"]);
}

static BOOL WICallerLooksLikeUIOrMedia(void) {
    return WIStackContainsAny(@[@"viewcontroller", @"layout", @"video",
                                @"voip", @"player", @"webview", @"trait",
                                @"window", @"finder", @"channel"]);
}

// YES = present as iPad right now, NO = present as iPhone right now.
static BOOL WIShouldPresentAsPad(NSString *api) {
    if (!WIPadEnabled()) return NO;
    BOOL pad;
    if (!gLoggedInPhase) {
        pad = YES; // login phase: offer iPad QR login
    } else if (WICallerLooksLikeUIOrMedia()) {
        pad = NO;  // layout / video / call UI: real iPhone behaviour
    } else {
        pad = WICallerLooksLikeLoginOrDeviceReport();
    }
    if (gDecisionLogCount < 200) {
        gDecisionLogCount++;
        WIPadLog(@"decision api=%@ pad=%d loggedInPhase=%d", api, pad, gLoggedInPhase);
    }
    return pad;
}

#pragma mark - Swizzling helper

static void WISwizzle(Class cls, SEL original, SEL replacement) {
    Method origMethod = class_getInstanceMethod(cls, original);
    Method replMethod = class_getInstanceMethod(cls, replacement);
    if (!origMethod || !replMethod) {
        WIPadLog(@"swizzle missing %@ %@ / %@", cls, NSStringFromSelector(original),
                 NSStringFromSelector(replacement));
        return;
    }
    BOOL added = class_addMethod(cls, original,
                                 method_getImplementation(replMethod),
                                 method_getTypeEncoding(replMethod));
    if (added) {
        class_replaceMethod(cls, replacement,
                            method_getImplementation(origMethod),
                            method_getTypeEncoding(origMethod));
    } else {
        method_exchangeImplementations(origMethod, replMethod);
    }
}

#pragma mark - UIDevice: iPad identity for login, iPhone identity for UI

@interface UIDevice (WIPad)
@end

@implementation UIDevice (WIPad)

- (UIUserInterfaceIdiom)wipad_userInterfaceIdiom {
    if (WIShouldPresentAsPad(@"UIDevice.userInterfaceIdiom")) {
        return UIUserInterfaceIdiomPad;
    }
    UIUserInterfaceIdiom orig = [self wipad_userInterfaceIdiom];
    return orig == UIUserInterfaceIdiomPad ? UIUserInterfaceIdiomPhone : orig;
}

- (NSString *)wipad_model {
    // Model string does not drive UIKit layout, so keep it stable as iPad
    // for the whole session; flipping it after login risks the server
    // seeing a different device on reconnect.
    if (WIPadEnabled()) return @"iPad";
    return [self wipad_model];
}

- (NSString *)wipad_localizedModel {
    if (WIPadEnabled()) return @"iPad";
    return [self wipad_localizedModel];
}

@end

#pragma mark - UITraitCollection: never let layout think it has an iPad screen

@interface UITraitCollection (WIPad)
@end

@implementation UITraitCollection (WIPad)

- (UIUserInterfaceIdiom)wipad_userInterfaceIdiom {
    if (WIShouldPresentAsPad(@"UITraitCollection.userInterfaceIdiom")) {
        return UIUserInterfaceIdiomPad;
    }
    UIUserInterfaceIdiom orig = [self wipad_userInterfaceIdiom];
    return orig == UIUserInterfaceIdiomPad ? UIUserInterfaceIdiomPhone : orig;
}

- (UIUserInterfaceSizeClass)wipad_horizontalSizeClass {
    // Compact width is what keeps split-view / iPad layouts (and cropped
    // video) off the iPhone screen. The real iPhone value is compact anyway.
    if (WIPadEnabled() && gLoggedInPhase) return UIUserInterfaceSizeClassCompact;
    return [self wipad_horizontalSizeClass];
}

@end

#pragma mark - AVAudioSession: keep the microphone path on the iPhone route

@interface AVAudioSession (WIPad)
@end

@implementation AVAudioSession (WIPad)

- (BOOL)wipad_setCategory:(AVAudioSessionCategory)category
                     mode:(AVAudioSessionMode)mode
                  options:(AVAudioSessionCategoryOptions)options
                    error:(NSError **)outError {
    if (WIPadEnabled() && [category isEqualToString:AVAudioSessionCategoryPlayAndRecord]) {
        // Allow Bluetooth headsets to provide the mic; do not force speaker,
        // voice calls should stay on the earpiece unless the user picks it.
        options |= AVAudioSessionCategoryOptionAllowBluetooth;
        if ([mode isEqualToString:AVAudioSessionModeDefault]) {
            mode = AVAudioSessionModeVoiceChat;
        }
        WIPadLog(@"audio setCategory PlayAndRecord mode=%@ options=%lu recordPermission=%ld",
                 mode, (unsigned long)options, (long)self.recordPermission);
    }
    BOOL ok = [self wipad_setCategory:category mode:mode options:options error:outError];
    if (!ok) {
        WIPadLog(@"audio setCategory FAILED category=%@ error=%@", category,
                 outError ? *outError : nil);
    }
    return ok;
}

- (BOOL)wipad_setCategory:(AVAudioSessionCategory)category
              withOptions:(AVAudioSessionCategoryOptions)options
                    error:(NSError **)outError {
    if (WIPadEnabled() && [category isEqualToString:AVAudioSessionCategoryPlayAndRecord]) {
        options |= AVAudioSessionCategoryOptionAllowBluetooth;
        WIPadLog(@"audio setCategory(withOptions) PlayAndRecord options=%lu recordPermission=%ld",
                 (unsigned long)options, (long)self.recordPermission);
    }
    BOOL ok = [self wipad_setCategory:category withOptions:options error:outError];
    if (!ok) {
        WIPadLog(@"audio setCategory(withOptions) FAILED category=%@ error=%@", category,
                 outError ? *outError : nil);
    }
    return ok;
}

- (BOOL)wipad_setActive:(BOOL)active
            withOptions:(AVAudioSessionSetActiveOptions)options
                  error:(NSError **)outError {
    BOOL ok = [self wipad_setActive:active withOptions:options error:outError];
    WIPadLog(@"audio setActive=%d ok=%d category=%@ mode=%@ routeIn=%@ routeOut=%@ error=%@",
             active, ok, self.category, self.mode,
             self.currentRoute.inputs, self.currentRoute.outputs,
             (!ok && outError) ? *outError : nil);
    return ok;
}

- (void)wipad_requestRecordPermission:(void (^)(BOOL granted))response {
    WIPadLog(@"audio requestRecordPermission current=%ld", (long)self.recordPermission);
    [self wipad_requestRecordPermission:^(BOOL granted) {
        WIPadLog(@"audio requestRecordPermission granted=%d", granted);
        if (response) response(granted);
    }];
}

@end

#pragma mark - UIViewController: phase detection + video/call frame fix

static BOOL WIClassNameContainsAny(NSString *name, NSArray<NSString *> *keywords) {
    NSString *lower = name.lowercaseString;
    for (NSString *k in keywords) {
        if ([lower containsString:k]) return YES;
    }
    return NO;
}

static void WIFixOversizedView(UIViewController *vc) {
    UIView *view = vc.viewIfLoaded;
    UIView *parent = view.superview;
    if (!view || !parent) return;
    CGRect bounds = parent.bounds;
    if (CGRectIsEmpty(bounds)) return;
    CGRect frame = view.frame;
    if (frame.size.width > bounds.size.width + 0.5 ||
        frame.size.height > bounds.size.height + 0.5 ||
        frame.origin.x < -0.5 || frame.origin.y < -0.5) {
        WIPadLog(@"ui fix oversized %@ frame=%@ parentBounds=%@",
                 NSStringFromClass(vc.class),
                 NSStringFromCGRect(frame), NSStringFromCGRect(bounds));
        view.frame = bounds;
        view.autoresizingMask |= UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [view setNeedsLayout];
    }
    // Clamp direct subviews that spill off the real screen (iPad-sized
    // player / call controls are the usual suspects).
    for (UIView *sub in view.subviews) {
        CGRect f = sub.frame;
        BOOL changed = NO;
        if (f.size.width > view.bounds.size.width + 0.5) { f.size.width = view.bounds.size.width; changed = YES; }
        if (f.size.height > view.bounds.size.height + 0.5) { f.size.height = view.bounds.size.height; changed = YES; }
        if (f.origin.x < 0) { f.origin.x = 0; changed = YES; }
        if (f.origin.y < 0) { f.origin.y = 0; changed = YES; }
        if (changed) {
            WIPadLog(@"ui clamp subview %@ in %@ to %@",
                     NSStringFromClass(sub.class), NSStringFromClass(vc.class),
                     NSStringFromCGRect(f));
            sub.frame = f;
            [sub setNeedsLayout];
        }
    }
}

@interface UIViewController (WIPad)
@end

@implementation UIViewController (WIPad)

- (void)wipad_viewWillAppear:(BOOL)animated {
    NSString *name = NSStringFromClass(self.class);
    if (WIClassNameContainsAny(name, @[@"login", @"qrcode", @"qrlogin", @"auth"])) {
        if (gLoggedInPhase) {
            gLoggedInPhase = NO;
            WIPadLog(@"phase -> login (%@)", name);
        }
    } else if (WIClassNameContainsAny(name, @[@"mainframe", @"tabbar", @"maintab",
                                              @"homeviewcontroller", @"mmmain"])) {
        if (!gLoggedInPhase) {
            gLoggedInPhase = YES;
            WIPadLog(@"phase -> logged-in main UI (%@)", name);
        }
    }
    if (WIClassNameContainsAny(name, @[@"video", @"player", @"finder", @"channel",
                                       @"voip", @"multitalk", @"videochat",
                                       @"audiochat", @"call"])) {
        WIPadLog(@"ui media/call VC %@ frame=%@ micPermission=%ld cameraAuth=%ld",
                 name, NSStringFromCGRect(self.viewIfLoaded.frame),
                 (long)[AVAudioSession sharedInstance].recordPermission,
                 (long)[AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]);
        WIFixOversizedView(self);
    }
    [self wipad_viewWillAppear:animated];
}

- (void)wipad_viewDidLayoutSubviews {
    [self wipad_viewDidLayoutSubviews];
    NSString *name = NSStringFromClass(self.class);
    if (WIClassNameContainsAny(name, @[@"video", @"player", @"finder", @"channel",
                                       @"voip", @"multitalk", @"videochat",
                                       @"audiochat", @"call"])) {
        WIFixOversizedView(self);
    }
}

@end

#pragma mark - Install

static NSComparisonResult WICompareVersions(NSString *a, NSString *b) {
    NSArray<NSString *> *pa = [a componentsSeparatedByString:@"."];
    NSArray<NSString *> *pb = [b componentsSeparatedByString:@"."];
    NSUInteger n = MAX(pa.count, pb.count);
    for (NSUInteger i = 0; i < n; i++) {
        NSInteger va = i < pa.count ? pa[i].integerValue : 0;
        NSInteger vb = i < pb.count ? pb[i].integerValue : 0;
        if (va != vb) return va < vb ? NSOrderedAscending : NSOrderedDescending;
    }
    return NSOrderedSame;
}

__attribute__((constructor))
static void WIPadInit(void) {
    if (gInstalled) return;
    gInstalled = YES;
    gLogQueue = dispatch_queue_create("com.wipad.log", DISPATCH_QUEUE_SERIAL);

    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier ?: @"";
    NSString *version = [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"?";
    WIPadLog(@"init bundle=%@ wechatVersion=%@ ios=%@ model(orig)=%@ idiom(orig)=%ld",
             bundleID, version, [UIDevice currentDevice].systemVersion,
             [UIDevice currentDevice].model,
             (long)[UIDevice currentDevice].userInterfaceIdiom);

    if (![bundleID containsString:@"tencent.xin"] && ![bundleID.lowercaseString containsString:@"wechat"]) {
        WIPadLog(@"not WeChat, hooks not installed");
        return;
    }
    if (WICompareVersions(version, @"8.0.33") == NSOrderedAscending ||
        WICompareVersions(version, @"8.0.81") == NSOrderedDescending) {
        WIPadLog(@"WARNING version %@ outside target range 8.0.33-8.0.81, generic hooks still installed", version);
    }

    WISwizzle([UIDevice class], @selector(userInterfaceIdiom), @selector(wipad_userInterfaceIdiom));
    WISwizzle([UIDevice class], @selector(model), @selector(wipad_model));
    WISwizzle([UIDevice class], @selector(localizedModel), @selector(wipad_localizedModel));

    WISwizzle([UITraitCollection class], @selector(userInterfaceIdiom), @selector(wipad_userInterfaceIdiom));
    WISwizzle([UITraitCollection class], @selector(horizontalSizeClass), @selector(wipad_horizontalSizeClass));

    WISwizzle([AVAudioSession class], @selector(setCategory:mode:options:error:),
              @selector(wipad_setCategory:mode:options:error:));
    WISwizzle([AVAudioSession class], @selector(setCategory:withOptions:error:),
              @selector(wipad_setCategory:withOptions:error:));
    WISwizzle([AVAudioSession class], @selector(setActive:withOptions:error:),
              @selector(wipad_setActive:withOptions:error:));
    WISwizzle([AVAudioSession class], @selector(requestRecordPermission:),
              @selector(wipad_requestRecordPermission:));

    WISwizzle([UIViewController class], @selector(viewWillAppear:), @selector(wipad_viewWillAppear:));
    WISwizzle([UIViewController class], @selector(viewDidLayoutSubviews), @selector(wipad_viewDidLayoutSubviews));

    [[NSNotificationCenter defaultCenter]
        addObserverForName:AVAudioSessionInterruptionNotification
                    object:nil queue:nil
                usingBlock:^(NSNotification *note) {
                    WIPadLog(@"audio interruption %@", note.userInfo);
                }];
    [[NSNotificationCenter defaultCenter]
        addObserverForName:AVAudioSessionRouteChangeNotification
                    object:nil queue:nil
                usingBlock:^(NSNotification *note) {
                    AVAudioSession *s = [AVAudioSession sharedInstance];
                    WIPadLog(@"audio routeChange reason=%@ in=%@ out=%@",
                             note.userInfo[AVAudioSessionRouteChangeReasonKey],
                             s.currentRoute.inputs, s.currentRoute.outputs);
                }];

    WIPadLog(@"hooks installed");
}
