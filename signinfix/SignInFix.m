// SignInFix: keeps Apple ID sign-in working in the SideStore built into LiveContainer.
// Loaded by SideStore through one extra load command (see build.py).
//
//  1. Apple answers 503 to a client string that says "<macOS;". It is rewritten to "<Mac OS X;".
//  2. Apple answers -20970 to a password exchange that names no app. SideStore's name is added.
//  3. Apple answers -29004 to most anisette identities. When SideStore is signed out and has no
//     checked identity, IdentitySearch.m finds an accepted one on the phone.

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#include <TargetConditionals.h>
#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
#endif

#import "IdentitySearch.h"

static void (*gOriginalSetValue)(id, SEL, NSString *, NSString *);

static NSString *FixedClientInfo(NSString *value) {
    if ([value isEqualToString:@"<MacBookPro18,3> <macOS;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"]) {
        return SFClientInfo;
    }
    return [value stringByReplacingOccurrencesOfString:@"<macOS;" withString:@"<Mac OS X;"];
}

static BOOL IsPasswordExchange(NSData *body) {
    if (body.length == 0) return NO;
    id plist = [NSPropertyListSerialization propertyListWithData:body options:0 format:NULL error:NULL];
    if (![plist isKindOfClass:NSDictionary.class]) return NO;
    id request = ((NSDictionary *)plist)[@"Request"];
    if (![request isKindOfClass:NSDictionary.class]) return NO;
    id operation = ((NSDictionary *)request)[@"o"];
    return [operation isEqual:@"init"] || [operation isEqual:@"complete"];
}

static void FixedSetValue(NSMutableURLRequest *self, SEL _cmd, NSString *value, NSString *field) {
    BOOL isClientInfo = value && [field caseInsensitiveCompare:@"X-MMe-Client-Info"] == NSOrderedSame;
    gOriginalSetValue(self, _cmd, isClientInfo ? FixedClientInfo(value) : value, field);
    // SideSign sets the body first and then the headers, so both are known here.
    if (!isClientInfo || ![self.URL.host isEqualToString:@"gsa.apple.com"] || !IsPasswordExchange(self.HTTPBody)) return;
    gOriginalSetValue(self, _cmd, @"com.SideStore.SideStore", @"X-Apple-I-Client-Bundle-Id");
    gOriginalSetValue(self, _cmd, @"SideStore", @"X-Apple-Client-App-Name");
}

#pragma mark - SideStore's keychain

/// SideStore stores its items under its bundle id. Built into LiveContainer that method is
/// swizzled to "com.kdt.livecontainer" (SideStoreSupport/SideStoreHooks.m), so ask it at runtime,
/// after the app has finished launching.
static NSString *SideStoreService(void) {
    SEL selector = NSSelectorFromString(@"appbundleIdentifier");
    if ([NSBundle respondsToSelector:selector]) {
        NSString *value = ((NSString * (*)(id, SEL))[NSBundle methodForSelector:selector])(NSBundle.class, selector);
        if (value.length) return value;
    }
    return @"com.SideStore.SideStore";
}

static NSMutableDictionary *Query(NSString *account) {
    return [@{
        (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService : SideStoreService(),
        (__bridge id)kSecAttrAccount : account,
        (__bridge id)kSecAttrSynchronizable : (__bridge id)kSecAttrSynchronizableAny,
    } mutableCopy];
}

static NSString *Read(NSString *account) {
    NSMutableDictionary *query = Query(account);
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef data = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &data) != errSecSuccess) return nil;
    return [[NSString alloc] initWithData:CFBridgingRelease(data) encoding:NSUTF8StringEncoding];
}

static BOOL Store(NSString *account, NSString *value) {
    SecItemDelete((__bridge CFDictionaryRef)Query(account));
    NSMutableDictionary *item = Query(account);
    item[(__bridge id)kSecAttrSynchronizable] = @YES;
    item[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
    item[(__bridge id)kSecValueData] = [value dataUsingEncoding:NSUTF8StringEncoding];
    return SecItemAdd((__bridge CFDictionaryRef)item, NULL) == errSecSuccess && [Read(account) isEqualToString:value];
}

static NSString *const kCheckedIdentity = @"SignInFixCheckedIdentity";

/// A search is needed only while signed out: with no identity at all (new install, "Reset
/// adi.pb"), or with one SideStore made itself, which Apple will most likely refuse.
BOOL SFNeedsIdentity(void) {
    if (Read(@"appleIDEmailAddress").length) return NO;
    if (!Read(@"adiPb").length) return YES;
    NSString *checked = [NSUserDefaults.standardUserDefaults stringForKey:kCheckedIdentity];
    return !checked || ![checked isEqualToString:Read(@"identifier")];
}

BOOL SFStoreIdentity(NSString *identifier, NSString *adiPb) {
    if (!Store(@"identifier", identifier) || !Store(@"adiPb", adiPb)) return NO;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    // The identity only works with the kind of server that made it, and on-device anisette is broken.
    [defaults setObject:SFAnisetteServer forKey:@"menuAnisetteURL"];
    [defaults setBool:YES forKey:@"disableAnisetteRotation"];
    [defaults setBool:NO forKey:@"useOnDeviceAnisette"];
    [defaults setObject:identifier forKey:kCheckedIdentity];
    return YES;
}

#pragma mark - Start

#if TARGET_OS_IOS
static void Show(NSString *message) {
    NSLog(@"[SignInFix] %@", message);
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                if (window.isKeyWindow) top = window.rootViewController;
            }
        }
        while (top.presentedViewController && ![top.presentedViewController isKindOfClass:UIAlertController.class]) {
            top = top.presentedViewController;
        }
        void (^present)(void) = ^{
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Sign-in fix"
                                                                           message:message
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [top presentViewController:alert animated:YES completion:nil];
        };
        if ([top.presentedViewController isKindOfClass:UIAlertController.class]) {
            [top dismissViewControllerAnimated:NO completion:present];
        } else {
            present();
        }
    });
}

static void SearchIfNeeded(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!SFNeedsIdentity()) return;
        Show(@"Looking for a sign-in identity Apple accepts. This usually takes 1 to 5 minutes. Keep SideStore open and wait for the next message before you sign in.");
        UIApplication.sharedApplication.idleTimerDisabled = YES;
        SFFindIdentity(40, ^(NSString *identifier, NSString *adiPb, NSString *failure) {
            dispatch_async(dispatch_get_main_queue(), ^{
                UIApplication.sharedApplication.idleTimerDisabled = NO;
                if (identifier && SFStoreIdentity(identifier, adiPb)) {
                    Show(@"Found one. You can sign in now. Don't tap Reset adi.pb unless sign-in fails with -29004.");
                } else {
                    Show([NSString stringWithFormat:@"No identity found (%@). Close LiveContainer and open SideStore again later.",
                                                    failure ?: @"could not save it"]);
                }
            });
        });
    });
}
#endif

__attribute__((constructor)) static void SignInFixInit(void) {
    Method method = class_getInstanceMethod(NSMutableURLRequest.class, @selector(setValue:forHTTPHeaderField:));
    if (method) gOriginalSetValue = (void *)method_setImplementation(method, (IMP)FixedSetValue);
#if TARGET_OS_IOS
    // Wait until LiveContainer's hooks are in place and SideStore's window exists.
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *note) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            SearchIfNeeded();
        });
    }];
#endif
}
