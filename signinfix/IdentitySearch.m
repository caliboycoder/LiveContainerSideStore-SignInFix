// The steps and headers follow AnisetteKit's remote (v3) provisioning, which SideStore uses, so
// an identity made here behaves like one SideStore made itself.
//
// Apple's verdict belongs to the identity. Measured with made-up accounts: a refused identity gets
// -29004 for an @icloud.com address; an accepted one gets -20970 ("no such account") or, for an
// empty address, -80002.
#import "IdentitySearch.h"

NSString *const SFClientInfo = @"<Mac15,10> <Mac OS X;27.0;26A5378j> <com.apple.AuthKit/1 (com.apple.akd/1.0)>";
NSString *const SFAnisetteServer = @"https://new.ani.sidestore.io";

static NSString *const kUserAgent = @"AuthKit/1 (Macintosh; OS X 26.6) (com.apple.akd/1.0)";
static const NSTimeInterval kTimeout = 20;

static NSData *Random(NSUInteger length) {
    NSMutableData *data = [NSMutableData dataWithLength:length];
    arc4random_buf(data.mutableBytes, length);
    return data;
}

static NSString *HexOfUUID(NSString *uuidString) {
    uuid_t bytes;
    [[[NSUUID alloc] initWithUUIDString:uuidString] getUUIDBytes:bytes];
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < 16; i++) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}

/// Synchronous request; only used on the search's own background queue.
static NSData *Send(NSURLRequest *request) {
    __block NSData *result = nil;
    dispatch_semaphore_t wait = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [NSURLSession.sharedSession
        dataTaskWithRequest:request
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
              if (!error && ((NSHTTPURLResponse *)response).statusCode == 200) result = data;
              dispatch_semaphore_signal(wait);
          }];
    [task resume];
    dispatch_semaphore_wait(wait, DISPATCH_TIME_FOREVER);
    return result;
}

static NSDictionary *Plist(NSData *data) {
    id value = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static NSDictionary *Json(NSData *data) {
    id value = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static NSMutableURLRequest *AppleRequest(NSString *url, NSString *identifier, NSString *routing) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    request.timeoutInterval = kTimeout;
    NSDictionary *headers = @{
        @"X-Mme-Client-Info" : SFClientInfo,
        @"User-Agent" : kUserAgent,
        @"X-Apple-I-MD-LU" : @"0000000000000000000000000000000000000000000000000000000000000001",
        @"X-Apple-I-MD-RINFO" : routing,
        @"X-Apple-I-SRL-NO" : @"0",
        @"X-Apple-Locale" : @"en_US",
        @"X-Apple-I-TimeZone" : @"UTC",
        @"X-Mme-Device-Id" : identifier.uppercaseString,
        @"X-Apple-I-Client-Time" : [[NSISO8601DateFormatter new] stringFromDate:NSDate.date],
        @"Content-Type" : @"text/x-xml-plist",
        @"Accept" : @"*/*",
    };
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        [request setValue:value forHTTPHeaderField:key];
    }];
    return request;
}

static NSDictionary *ApplePost(NSString *url, NSString *identifier, NSString *routing, NSDictionary *body) {
    NSMutableURLRequest *request = AppleRequest(url, identifier, routing);
    request.HTTPMethod = @"POST";
    request.HTTPBody = [NSPropertyListSerialization dataWithPropertyList:@{@"Header" : @{}, @"Request" : body}
                                                                  format:NSPropertyListXMLFormat_v1_0
                                                                 options:0
                                                                   error:NULL];
    NSDictionary *response = Plist(Send(request))[@"Response"];
    return [response isKindOfClass:NSDictionary.class] ? response : nil;
}

static NSDictionary *Receive(NSURLSessionWebSocketTask *socket) {
    __block NSDictionary *result = nil;
    dispatch_semaphore_t wait = dispatch_semaphore_create(0);
    [socket receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *message, NSError *error) {
        NSData *data = message.type == NSURLSessionWebSocketMessageTypeData
                           ? message.data
                           : [message.string dataUsingEncoding:NSUTF8StringEncoding];
        result = Json(data);
        dispatch_semaphore_signal(wait);
    }];
    if (dispatch_semaphore_wait(wait, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kTimeout * NSEC_PER_SEC)))) return nil;
    return result;
}

static void Reply(NSURLSessionWebSocketTask *socket, NSDictionary *body) {
    NSString *text = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:body options:0 error:NULL]
                                           encoding:NSUTF8StringEncoding];
    [socket sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithString:text]
        completionHandler:^(NSError *error) {}];
}

/// Makes a new identity through the server. Returns adi.pb (base64), or nil.
static NSString *Provision(NSString *identifier, NSString **routing) {
    NSDictionary *urls = Plist(Send(AppleRequest(@"https://gsa.apple.com/grandslam/GsService2/lookup", identifier, *routing)))[@"urls"];
    NSString *start = urls[@"midStartProvisioning"], *finish = urls[@"midFinishProvisioning"];
    if (!start || !finish) return nil;

    NSString *address = [[SFAnisetteServer stringByReplacingOccurrencesOfString:@"https://" withString:@"wss://"]
        stringByAppendingString:@"/v3/provisioning_session"];
    NSURLSessionWebSocketTask *socket = [NSURLSession.sharedSession webSocketTaskWithURL:[NSURL URLWithString:address]];
    [socket resume];
    NSString *adiPb = nil;
    for (int step = 0; step < 8 && !adiPb; step++) {
        NSDictionary *message = Receive(socket);
        NSString *result = message[@"result"];
        if ([result isEqualToString:@"GiveIdentifier"]) {
            Reply(socket, @{@"identifier" : HexOfUUID(identifier)});
        } else if ([result isEqualToString:@"GiveStartProvisioningData"]) {
            NSDictionary *response = ApplePost(start, identifier, *routing, @{});
            if (!response[@"spim"]) break;
            if (response[@"routing-info"]) *routing = [response[@"routing-info"] description];
            Reply(socket, @{@"spim" : response[@"spim"]});
        } else if ([result isEqualToString:@"GiveEndProvisioningData"] && message[@"cpim"]) {
            NSDictionary *response = ApplePost(finish, identifier, *routing, @{@"cpim" : message[@"cpim"]});
            if (!response[@"ptm"] || !response[@"tk"]) break;
            if (response[@"routing-info"]) *routing = [response[@"routing-info"] description];
            Reply(socket, @{@"ptm" : response[@"ptm"], @"tk" : response[@"tk"]});
        } else if ([result isEqualToString:@"ProvisioningSuccess"]) {
            adiPb = message[@"adi_pb"];
        } else {
            break;
        }
    }
    [socket cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
    return adiPb;
}

static NSInteger Answer(NSString *identifier, NSString *adiPb, NSString *routing, NSString *domain) {
    NSMutableURLRequest *headersRequest =
        [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[SFAnisetteServer stringByAppendingString:@"/v3/get_headers"]]];
    headersRequest.HTTPMethod = @"POST";
    headersRequest.timeoutInterval = kTimeout;
    [headersRequest setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    headersRequest.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"identifier" : HexOfUUID(identifier), @"adi_pb" : adiPb}
                                                              options:0
                                                                error:NULL];
    NSDictionary *anisette = Json(Send(headersRequest));
    NSString *otp = anisette[@"X-Apple-I-MD"], *machine = anisette[@"X-Apple-I-MD-M"];
    if (!otp || !machine) return NSNotFound;

    NSString *now = [[NSISO8601DateFormatter new] stringFromDate:NSDate.date];
    NSDictionary *cpd = @{
        @"bootstrap" : @YES, @"icscrec" : @YES, @"pbe" : @NO, @"prkgen" : @YES, @"svct" : @"iCloud",
        @"loc" : @"en_US", @"X-Apple-Locale" : @"en_US", @"X-Apple-I-MD" : otp, @"X-Apple-I-MD-M" : machine,
        @"X-Mme-Device-Id" : identifier.uppercaseString,
        @"X-Apple-I-MD-LU" : @"0000000000000000000000000000000000000000000000000000000000000001",
        @"X-Apple-I-MD-RINFO" : routing, @"X-Apple-I-SRL-NO" : @"0", @"X-Apple-I-Client-Time" : now,
        @"X-Apple-I-TimeZone" : @"UTC",
    };
    NSString *name = [[NSUUID UUID].UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""].lowercaseString;
    NSString *user = domain.length ? [NSString stringWithFormat:@"zz%@@%@", [name substringToIndex:22], domain] : @"";
    NSDictionary *body = @{
        @"Header" : @{@"Version" : @"1.0.1"},
        @"Request" : @{@"A2k" : Random(256), @"cpd" : cpd, @"ps" : @[ @"s2k", @"s2k_fo" ], @"o" : @"init", @"u" : user},
    };
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://gsa.apple.com/grandslam/GsService2"]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = kTimeout;
    request.HTTPBody = [NSPropertyListSerialization dataWithPropertyList:body format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    NSDictionary *headers = @{
        @"Content-Type" : @"text/x-xml-plist", @"Accept" : @"*/*", @"X-MMe-Client-Info" : SFClientInfo,
        @"User-Agent" : @"AuthKit/1 (Macintosh; OS X 26.6) (com.apple.dt.Xcode/26.0)",
        @"X-Apple-I-Client-Bundle-Id" : @"com.SideStore.SideStore", @"X-Apple-Client-App-Name" : @"SideStore",
    };
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        [request setValue:value forHTTPHeaderField:key];
    }];
    NSDictionary *response = Plist(Send(request))[@"Response"];
    NSDictionary *status = [response isKindOfClass:NSDictionary.class] ? response[@"Status"] : nil;
    return status[@"ec"] ? [status[@"ec"] integerValue] : NSNotFound;
}

NSInteger SFAppleAnswer(NSString *identifier, NSString *adiPb, NSString *domain) {
    return Answer(identifier, adiPb, @"17106176", domain);
}

void SFFindIdentity(int attempts, void (^done)(NSString *, NSString *, NSString *)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int refused = 0, errors = 0;
        for (int attempt = 1; attempt <= attempts; attempt++) {
            @autoreleasepool {
                NSString *identifier = NSUUID.UUID.UUIDString, *routing = @"17106176";
                NSString *adiPb = Provision(identifier, &routing);
                NSInteger answer = adiPb ? Answer(identifier, adiPb, routing, @"icloud.com") : NSNotFound;
                NSLog(@"[SignInFix] identity %d of %d: Apple answered %ld", attempt, attempts, (long)answer);
                if (answer == -29004) {
                    refused++;
                } else if (answer != -20970) {
                    errors++;
                } else {
                    // The verdict must hold, also with the default routing SideStore will send.
                    BOOL holds = YES;
                    for (NSString *domain in @[ @"", @"icloud.com" ]) {
                        [NSThread sleepForTimeInterval:2];
                        NSInteger again = SFAppleAnswer(identifier, adiPb, domain);
                        holds = holds && (again == -20970 || again == -80002);
                    }
                    if (holds) {
                        done(identifier, adiPb, nil);
                        return;
                    }
                    errors++;
                }
            }
            // Community-run servers: go slowly, and give up if nothing gets through.
            if (errors >= 10 && refused == 0) break;
            [NSThread sleepForTimeInterval:1];
        }
        done(nil, nil, [NSString stringWithFormat:@"%d refused, %d server or network errors", refused, errors]);
    });
}
