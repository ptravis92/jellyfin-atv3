#import "JFClient.h"
#import <AVFoundation/AVFoundation.h>
#import "PXSettings.h"
#import "PXLog.h"
#import <Security/Security.h>

static NSString *const kJFClientName = @"JellyfinATV3";
static NSString *const kJFDeviceName = @"AppleTV3,2";
static NSString *const kJFVersion = @"0.1.0";

static NSString *jfEncode(NSString *s) {
    return (__bridge_transfer NSString *)CFURLCreateStringByAddingPercentEscapes(
        NULL, (__bridge CFStringRef)(s ?: @""), NULL, CFSTR("!*'();:@&=+$,/?%#[] "), kCFStringEncodingUTF8);
}

// Extra trust anchors (Resources/certs/*.der) for servers whose CA is newer
// than the iOS 8 root store (e.g. Let's Encrypt ISRG Root X1).
static NSArray *jfExtraAnchors(void) {
    static NSArray *anchors;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *a = [NSMutableArray array];
        NSString *dir = [[[NSBundle bundleForClass:[JFClient class]] bundlePath] stringByAppendingPathComponent:@"certs"];
        for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL]) {
            if (![f.pathExtension isEqualToString:@"der"]) continue;
            NSData *d = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:f]];
            SecCertificateRef c = d ? SecCertificateCreateWithData(NULL, (__bridge CFDataRef)d) : NULL;
            if (c) [a addObject:(__bridge_transfer id)c];
        }
        anchors = a;
        PXLog(@"jellyfin: %lu extra TLS anchors loaded", (unsigned long)a.count);
    });
    return anchors;
}

@interface JFClient () <NSURLSessionDelegate>
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSMutableArray *views;
@property (nonatomic, strong) NSMutableArray *viewWaiters;
@end

@implementation JFClient

+ (instancetype)shared {
    static JFClient *c;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [JFClient new]; });
    return c;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest = 20;
        cfg.HTTPMaximumConnectionsPerHost = 4;
        NSOperationQueue *q = [NSOperationQueue new];
        q.maxConcurrentOperationCount = 2;
        _session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:q];
    }
    return self;
}

#pragma mark - Settings

- (NSString *)serverURL { return PXSettingGet(@"jf.serverURL"); }
- (NSString *)token { return PXSettingGet(@"jf.token"); }
- (NSString *)userId { return PXSettingGet(@"jf.userId"); }
- (NSString *)userName { return PXSettingGet(@"jf.userName"); }
- (NSString *)serverId { return PXSettingGet(@"jf.serverId"); }
- (NSString *)serverName { return PXSettingGet(@"jf.serverName"); }
- (NSString *)deviceId { return PXSettingGet(@"jf.deviceId") ?: PXClientId(); }
- (BOOL)configured { return self.serverURL.length > 0; }
- (BOOL)authenticated { return self.configured && self.token.length > 0 && self.userId.length > 0; }

- (void)setServerURL:(NSString *)url {
    NSString *s = [url stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([s hasSuffix:@"/"]) s = [s substringToIndex:s.length - 1];
    if (![s hasPrefix:@"http://"] && ![s hasPrefix:@"https://"] && s.length)
        s = [@"http://" stringByAppendingString:s];
    if (s.length) PXSettingSet(@"jf.serverURL", s);
    else PXSettingSet(@"jf.serverURL", nil);
    self.views = nil;
}

- (void)clearServer {
    for (NSString *k in @[ @"jf.serverURL", @"jf.token", @"jf.userId", @"jf.userName", @"jf.serverId", @"jf.serverName" ])
        PXSettingSet(k, nil);
    self.views = nil;
}

- (void)signOut {
    for (NSString *k in @[ @"jf.token", @"jf.userId", @"jf.userName", @"jf.accountProfile", @"jf.views" ])
        PXSettingSet(k, nil);
    self.views = nil;
}

- (void)applyAuthResult:(NSDictionary *)result {
    if (![result isKindOfClass:[NSDictionary class]]) return;
    NSString *token = result[@"AccessToken"];
    NSDictionary *user = [result[@"User"] isKindOfClass:[NSDictionary class]] ? result[@"User"] : nil;
    if (!token.length) return;
    PXSettingSet(@"jf.token", token);
    NSString *uid = user[@"Id"];
    NSString *name = user[@"Name"];
    if (uid.length) PXSettingSet(@"jf.userId", uid);
    if (name.length) PXSettingSet(@"jf.userName", name);
    NSString *sid = result[@"ServerId"];
    if (sid.length) PXSettingSet(@"jf.serverId", sid);
    self.views = nil;
    PXLog(@"jellyfin: authenticated as %@ (%@)", name, uid);
}

#pragma mark - HTTP

- (NSString *)authHeader {
    NSMutableString *s = [NSMutableString stringWithFormat:
        @"MediaBrowser Client=\"%@\", Device=\"%@\", DeviceId=\"%@\", Version=\"%@\"",
        kJFClientName, kJFDeviceName, self.deviceId ?: @"", kJFVersion];
    if (self.token.length) [s appendFormat:@", Token=\"%@\"", self.token];
    return s;
}

- (NSString *)absoluteURL:(NSString *)path query:(NSDictionary *)query {
    NSString *base = path;
    if (![base hasPrefix:@"http://"] && ![base hasPrefix:@"https://"]) {
        NSString *server = self.serverURL ?: @"";
        if (![base hasPrefix:@"/"]) base = [@"/" stringByAppendingString:base];
        base = [server stringByAppendingString:base];
    }
    NSMutableArray *parts = [NSMutableArray array];
    [query enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
        if (!v || v == [NSNull null]) return;
        [parts addObject:[NSString stringWithFormat:@"%@=%@", k, jfEncode([v description])]];
    }];
    if (!parts.count) return base;
    return [base stringByAppendingFormat:@"%@%@", [base rangeOfString:@"?"].location == NSNotFound ? @"?" : @"&",
            [parts componentsJoinedByString:@"&"]];
}

- (void)get:(NSString *)path query:(NSDictionary *)query done:(JFBlock)done {
    [self request:@"GET" path:path query:query body:nil timeout:20 done:done];
}

- (void)post:(NSString *)path query:(NSDictionary *)query body:(id)body done:(JFBlock)done {
    [self request:@"POST" path:path query:query body:body timeout:30 done:done];
}

- (void)delete:(NSString *)path query:(NSDictionary *)query done:(JFBlock)done {
    [self request:@"DELETE" path:path query:query body:nil timeout:20 done:done];
}

- (void)request:(NSString *)method path:(NSString *)path query:(NSDictionary *)query
           body:(id)body timeout:(NSTimeInterval)timeout done:(JFBlock)done {
    NSString *url = [self absoluteURL:path query:query];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    req.HTTPMethod = method;
    req.timeoutInterval = timeout;
    [req setValue:[self authHeader] forHTTPHeaderField:@"Authorization"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    NSData *data = nil;
    if (body) {
        if ([body isKindOfClass:[NSData class]]) data = body;
        else if ([body isKindOfClass:[NSString class]]) data = [(NSString *)body dataUsingEncoding:NSUTF8StringEncoding];
        else data = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
        req.HTTPBody = data;
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }
    [[self.session dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *resp, NSError *err) {
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        id json = nil;
        if (d.length) json = [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:NULL];
        if (!err && (code < 200 || code >= 300)) {
            NSString *why = nil;
            if ([json isKindOfClass:[NSDictionary class]]) {
                why = json[@"Message"] ?: json[@"message"] ?: json[@"title"];
            }
            if (![why isKindOfClass:[NSString class]] || !why.length) why = [NSString stringWithFormat:@"HTTP %ld", (long)code];
            err = [NSError errorWithDomain:@"Jellyfin" code:code userInfo:@{ NSLocalizedDescriptionKey: why }];
        }
        if (err) PXLog(@"jellyfin: %@ %@ -> %@", method, [url componentsSeparatedByString:@"?"].firstObject, err.localizedDescription);
        if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(json, err); });
    }] resume];
}

- (NSURL *)imageURLForPath:(NSString *)path width:(int)w height:(int)h blur:(int)blur {
    if (!path.length || !self.serverURL.length) return nil;
    NSString *base = [path hasPrefix:@"http"] ? path : [self.serverURL stringByAppendingString:path];
    NSMutableArray *q = [NSMutableArray array];
    if (w > 0) [q addObject:[NSString stringWithFormat:@"maxWidth=%d", w]];
    if (h > 0) [q addObject:[NSString stringWithFormat:@"maxHeight=%d", h]];
    [q addObject:@"quality=90"];
    if (blur > 0) [q addObject:[NSString stringWithFormat:@"blur=%d", blur]];
    if (self.token.length) [q addObject:[@"api_key=" stringByAppendingString:jfEncode(self.token)]];
    return [NSURL URLWithString:[base stringByAppendingFormat:@"%@%@", [base rangeOfString:@"?"].location == NSNotFound ? @"?" : @"&",
                                [q componentsJoinedByString:@"&"]]];
}

#pragma mark - Playback

- (id)playerItemForURL:(NSURL *)url {
    if (!url) return nil;
    NSURL *server = self.serverURL.length ? [NSURL URLWithString:self.serverURL] : nil;
    BOOL ours = server && [url.host isEqualToString:server.host] &&
                [(url.port ?: @0) isEqual:(server.port ?: @0)];
    if (!ours || !self.token.length) return [AVPlayerItem playerItemWithURL:url];
    // "AVURLAssetHTTPHeaderFieldsKey" is honoured by AVFoundation on iOS 7+ (not in the
    // public headers before iOS 16); the headers go on the playlist and every segment.
    NSDictionary *opts = @{ @"AVURLAssetHTTPHeaderFieldsKey": @{ @"Authorization": [self authHeader] } };
    return [AVPlayerItem playerItemWithAsset:[AVURLAsset URLAssetWithURL:url options:opts]];
}

#pragma mark - TLS

- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
 completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completion {
    if (![challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust]) {
        completion(NSURLSessionAuthChallengePerformDefaultHandling, nil);
        return;
    }
    SecTrustRef trust = challenge.protectionSpace.serverTrust;
    SecTrustResultType result = kSecTrustResultInvalid;
    SecTrustEvaluate(trust, &result);
    if (result == kSecTrustResultUnspecified || result == kSecTrustResultProceed) {
        completion(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:trust]);
        return;
    }
    SecTrustSetAnchorCertificates(trust, (__bridge CFArrayRef)jfExtraAnchors());
    SecTrustSetAnchorCertificatesOnly(trust, false);
    SecTrustEvaluate(trust, &result);
    BOOL ok = (result == kSecTrustResultUnspecified || result == kSecTrustResultProceed);
    PXLog(@"jellyfin: tls %@ default trust failed, with extra anchors: %@", challenge.protectionSpace.host, ok ? @"OK" : @"FAILED");
    if (ok) completion(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:trust]);
    else completion(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
}

#pragma mark - Discovery / authentication

- (void)fetchPublicInfo:(JFBlock)done {
    [self get:@"/System/Info/Public" query:nil done:^(id json, NSError *err) {
        if ([json isKindOfClass:[NSDictionary class]]) {
            NSString *sid = json[@"Id"], *name = json[@"ServerName"];
            if (sid.length) PXSettingSet(@"jf.serverId", sid);
            if (name.length) PXSettingSet(@"jf.serverName", name);
        }
        if (done) done(json, err);
    }];
}

- (void)quickConnectInitiate:(JFBlock)done {
    [self post:@"/QuickConnect/Initiate" query:nil body:nil done:done];
}

- (void)quickConnectCheck:(NSString *)secret done:(JFBlock)done {
    if (!secret.length) { if (done) done(nil, [NSError errorWithDomain:@"Jellyfin" code:400 userInfo:@{ NSLocalizedDescriptionKey: @"Code absent" }]); return; }
    [self get:@"/QuickConnect/Connect" query:@{ @"secret": secret } done:done];
}

- (void)authenticateWithQuickConnect:(NSString *)secret done:(JFBlock)done {
    if (!secret.length) { if (done) done(nil, [NSError errorWithDomain:@"Jellyfin" code:400 userInfo:@{ NSLocalizedDescriptionKey: @"Code absent" }]); return; }
    [self post:@"/Users/AuthenticateWithQuickConnect" query:nil body:@{ @"Secret": secret } done:^(id json, NSError *err) {
        if (!err) [self applyAuthResult:json];
        if (done) done(json, err);
    }];
}

- (void)authenticateByName:(NSString *)username password:(NSString *)password done:(JFBlock)done {
    NSDictionary *body = @{ @"Username": username ?: @"", @"Pw": password ?: @"" };
    [self post:@"/Users/AuthenticateByName" query:nil body:body done:^(id json, NSError *err) {
        if (!err) [self applyAuthResult:json];
        if (done) done(json, err);
    }];
}

- (void)fetchCurrentUser:(JFBlock)done {
    [self get:@"/Users/Me" query:nil done:^(id json, NSError *err) {
        if ([json isKindOfClass:[NSDictionary class]]) {
            NSString *uid = json[@"Id"], *name = json[@"Name"];
            if (uid.length) PXSettingSet(@"jf.userId", uid);
            if (name.length) PXSettingSet(@"jf.userName", name);
        }
        if (done) done(json, err);
    }];
}

#pragma mark - Views

- (NSArray *)cachedViews { return self.views; }

- (NSString *)sectionTypeForId:(NSString *)sectionId {
    for (NSDictionary *v in self.views)
        if ([[v[@"Id"] description] isEqual:sectionId]) return v[@"CollectionType"];
    return nil;
}

- (NSString *)sectionNameForId:(NSString *)sectionId {
    for (NSDictionary *v in self.views)
        if ([[v[@"Id"] description] isEqual:sectionId]) return v[@"Name"];
    return nil;
}

- (void)ensureViews:(void (^)(void))done {
    if (self.views.count) { if (done) done(); return; }
    if (self.viewWaiters) { if (done) [self.viewWaiters addObject:[done copy]]; return; }
    self.viewWaiters = [NSMutableArray array];
    if (done) [self.viewWaiters addObject:[done copy]];
    [self fetchViews:^(id json, NSError *err) {
        self.views = [json isKindOfClass:[NSArray class]] ? [json mutableCopy] : [NSMutableArray array];
        NSArray *waiters = self.viewWaiters;
        self.viewWaiters = nil;
        for (void (^b)(void) in waiters) b();
    }];
}

- (void)fetchViews:(JFBlock)done {
    if (!self.userId.length) {
        if (done) done(nil, [NSError errorWithDomain:@"Jellyfin" code:401 userInfo:@{ NSLocalizedDescriptionKey: @"Non connecté" }]);
        return;
    }
    NSString *path = [NSString stringWithFormat:@"/Users/%@/Views", self.userId];
    [self get:path query:nil done:^(id json, NSError *err) {
        id items = [json isKindOfClass:[NSDictionary class]] ? json[@"Items"] : nil;
        if (!err) self.views = [items isKindOfClass:[NSArray class]] ? [items mutableCopy] : [NSMutableArray array];
        if (done) done(items ?: @[], err);
    }];
}

@end
