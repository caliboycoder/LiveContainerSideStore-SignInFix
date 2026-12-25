// Tests on macOS with a fake keychain (dyld interpose), so nothing on this Mac is touched.
//   tests/run.sh        offline: header rewriting and when a search is needed
//   tests/run.sh live   also finds a real identity through Apple and the anisette server
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import "../IdentitySearch.h"

extern BOOL SFNeedsIdentity(void);
extern BOOL SFStoreIdentity(NSString *identifier, NSString *adiPb);

static NSMutableDictionary *store;
static NSString *Key(CFDictionaryRef q) {
    NSDictionary *d = (__bridge NSDictionary *)q;
    return [NSString stringWithFormat:@"%@/%@", d[(__bridge id)kSecAttrService], d[(__bridge id)kSecAttrAccount]];
}
static OSStatus fakeAdd(CFDictionaryRef q, CFTypeRef *r) {
    if (store[Key(q)]) return errSecDuplicateItem;
    store[Key(q)] = ((__bridge NSDictionary *)q)[(__bridge id)kSecValueData];
    return errSecSuccess;
}
static OSStatus fakeDelete(CFDictionaryRef q) { [store removeObjectForKey:Key(q)]; return errSecSuccess; }
static OSStatus fakeCopy(CFDictionaryRef q, CFTypeRef *r) {
    NSData *d = store[Key(q)];
    if (!d) return errSecItemNotFound;
    if (r) *r = CFBridgingRetain(d);
    return errSecSuccess;
}
__attribute__((used)) static struct { const void *n, *o; } I[] __attribute__((section("__DATA,__interpose"))) = {
    {(const void *)fakeAdd, (const void *)SecItemAdd},
    {(const void *)fakeDelete, (const void *)SecItemDelete},
    {(const void *)fakeCopy, (const void *)SecItemCopyMatching},
};

// What LiveContainer's hook makes SideStore's method return.
@implementation NSBundle (Test)
+ (NSString *)appbundleIdentifier { return @"com.kdt.livecontainer"; }
@end

static int failures;
#define CHECK(c, what) do { BOOL ok = (c); failures += !ok; printf("%s %s\n", ok ? "ok  " : "FAIL", what); } while (0)

static NSMutableURLRequest *Request(NSString *url, NSString *operation, NSString *clientInfo) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    if (operation) {
        r.HTTPBody = [NSPropertyListSerialization dataWithPropertyList:@{@"Request" : @{@"o" : operation}}
                                                                format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    }
    [r setValue:clientInfo forHTTPHeaderField:@"X-MMe-Client-Info"];
    return r;
}

int run_tests(int argc, char **argv) {
    @autoreleasepool {
        store = [NSMutableDictionary new];
        NSString *gsa = @"https://gsa.apple.com/grandslam/GsService2";
        NSString *upstream = @"<MacBookPro18,3> <macOS;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>";
        NSString *name = @"X-Apple-Client-App-Name";

        CHECK([[Request(gsa, @"init", upstream) valueForHTTPHeaderField:@"X-MMe-Client-Info"] isEqualToString:SFClientInfo],
              "upstream's client string becomes the confirmed one");
        CHECK([[Request(gsa, nil, @"<Mac1,1> <macOS;30.0;X> <a>") valueForHTTPHeaderField:@"X-MMe-Client-Info"]
                  isEqualToString:@"<Mac1,1> <Mac OS X;30.0;X> <a>"], "any other macOS label is rewritten");
        CHECK([[Request(gsa, @"init", upstream) valueForHTTPHeaderField:name] isEqualToString:@"SideStore"], "init names the app");
        CHECK([[Request(gsa, @"complete", upstream) valueForHTTPHeaderField:name] isEqualToString:@"SideStore"], "complete names the app");
        CHECK(![Request(gsa, @"apptokens", upstream) valueForHTTPHeaderField:name], "apptokens untouched");
        CHECK(![Request(@"https://example.com/x", @"init", upstream) valueForHTTPHeaderField:name], "other hosts untouched");

        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SignInFixCheckedIdentity"];
        CHECK(SFNeedsIdentity(), "new install: search");
        store[@"com.kdt.livecontainer/identifier"] = [@"RANDOM" dataUsingEncoding:4];
        store[@"com.kdt.livecontainer/adiPb"] = [@"RANDOM" dataUsingEncoding:4];
        CHECK(SFNeedsIdentity(), "identity SideStore made itself: search");
        store[@"com.kdt.livecontainer/appleIDEmailAddress"] = [@"a@b.c" dataUsingEncoding:4];
        CHECK(!SFNeedsIdentity(), "signed in: never touch the identity");
        [store removeObjectForKey:@"com.kdt.livecontainer/appleIDEmailAddress"];
        CHECK(SFStoreIdentity(@"ID-1", @"QURJ"), "identity stored under SideStore's name");
        CHECK(!SFNeedsIdentity(), "checked identity: no search");
        CHECK([store[@"com.kdt.livecontainer/adiPb"] isEqualToData:[@"QURJ" dataUsingEncoding:4]], "old copy replaced");
        [store removeObjectForKey:@"com.kdt.livecontainer/adiPb"];
        CHECK(SFNeedsIdentity(), "after Reset adi.pb: search");
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SignInFixCheckedIdentity"];

        if (argc > 1 && !strcmp(argv[1], "live")) {
            dispatch_semaphore_t wait = dispatch_semaphore_create(0);
            __block NSString *identifier = nil, *adiPb = nil, *failure = nil;
            NSDate *start = NSDate.date;
            SFFindIdentity(40, ^(NSString *i, NSString *a, NSString *f) {
                identifier = i; adiPb = a; failure = f;
                dispatch_semaphore_signal(wait);
            });
            dispatch_semaphore_wait(wait, DISPATCH_TIME_FOREVER);
            printf("search took %.0f s\n", -start.timeIntervalSinceNow);
            CHECK(identifier && adiPb, failure ? failure.UTF8String : "found an identity");
            if (identifier) {
                // The server is shared and sometimes busy (no answer), so look at several tries.
                // What matters: Apple never says -29004 for this identity again.
                int accepted = 0, refused = 0;
                for (int k = 0; k < 6; k++) {
                    [NSThread sleepForTimeInterval:5];
                    NSInteger answer = SFAppleAnswer(identifier, adiPb, @"icloud.com");
                    printf("     recheck %d: %s\n", k + 1, answer == NSNotFound ? "no answer" : [@(answer) stringValue].UTF8String);
                    accepted += answer == -20970;
                    refused += answer == -29004;
                }
                CHECK(accepted >= 2 && !refused, "Apple still accepts it");
            }
        }
    }
    printf("%d failures\n", failures);
    return failures;
}
