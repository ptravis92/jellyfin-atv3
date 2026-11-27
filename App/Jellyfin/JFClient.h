// Jellyfin connection: server address, authentication and the HTTP helpers
// every other Jellyfin class uses. Settings live in the same plist as the rest
// of the app (jf.serverURL, jf.token, jf.userId, ...).

#import <Foundation/Foundation.h>

typedef void (^JFBlock)(id json, NSError *error);

@interface JFClient : NSObject

+ (instancetype)shared;

// AVPlayerItem for a Jellyfin stream URL that also sends the Authorization header.
// Jellyfin 12 rejects `api_key` in the URL unless EnableLegacyAuthorization is on, and HLS
// segment URLs carry no key at all, so AVPlayer has to send the header on every request.
// Other URLs get a plain item.
- (id)playerItemForURL:(NSURL *)url;

@property (nonatomic, readonly) NSString *serverURL;   // http://host:8096, no trailing slash
@property (nonatomic, readonly) NSString *token;
@property (nonatomic, readonly) NSString *userId;
@property (nonatomic, readonly) NSString *userName;
@property (nonatomic, readonly) NSString *serverId;
@property (nonatomic, readonly) NSString *serverName;
@property (nonatomic, readonly) NSString *deviceId;    // stable, sent with every request
@property (nonatomic, readonly) BOOL configured;       // a server address is saved
@property (nonatomic, readonly) BOOL authenticated;    // address + token + user

- (void)setServerURL:(NSString *)url;                  // normalised and saved
- (void)clearServer;
- (void)signOut;
- (void)applyAuthResult:(NSDictionary *)result;        // AuthenticationResult DTO

// HTTP (completion blocks are called on the main queue)
- (void)get:(NSString *)path query:(NSDictionary *)query done:(JFBlock)done;
- (void)post:(NSString *)path query:(NSDictionary *)query body:(id)body done:(JFBlock)done;
- (void)delete:(NSString *)path query:(NSDictionary *)query done:(JFBlock)done;
- (void)request:(NSString *)method path:(NSString *)path query:(NSDictionary *)query
           body:(id)body timeout:(NSTimeInterval)timeout done:(JFBlock)done;
- (NSString *)absoluteURL:(NSString *)path query:(NSDictionary *)query;
- (NSURL *)imageURLForPath:(NSString *)path width:(int)w height:(int)h blur:(int)blur;

// Discovery / authentication
- (void)fetchPublicInfo:(JFBlock)done;                 // /System/Info/Public
- (void)quickConnectInitiate:(JFBlock)done;            // {Secret, Code, ...}
- (void)quickConnectCheck:(NSString *)secret done:(JFBlock)done;
- (void)authenticateWithQuickConnect:(NSString *)secret done:(JFBlock)done;
- (void)authenticateByName:(NSString *)username password:(NSString *)password done:(JFBlock)done;
- (void)fetchCurrentUser:(JFBlock)done;
- (void)fetchViews:(JFBlock)done;                      // array of views
- (NSArray *)cachedViews;
- (NSString *)sectionTypeForId:(NSString *)sectionId;  // CollectionType ("movies", "tvshows"…)
- (NSString *)sectionNameForId:(NSString *)sectionId;
- (void)ensureViews:(void (^)(void))done;              // fetch once, then call done

@end
