// Link this Apple TV to a Jellyfin server: the address (prefilled, editable
// with a URL keyboard) then a Quick Connect code entered in Jellyfin's web
// interface. The code is polled every two seconds until the user approves it.

#import "PXRouter.h"
#import "PXUI.h"
#import "PXPlex.h"
#import "PXLog.h"
#import "PXAmbientPlex.h"
#import "JFClient.h"

static const CGFloat kKbX = 110, kKey = 76, kKeyGap = 10;

@interface PXLinkScreen : PXScreen
@property (nonatomic, copy) void (^completion)(void);
@end

@implementation PXLinkScreen {
    CATextLayer *_title, *_label, *_urlText, *_status, *_help;
    CALayer *_cursor, *_keyboard, *_spinner;
    NSMutableString *_url;
    NSMutableArray *_keys;          // rows of {layer, text, value}
    NSInteger _kr, _kc;
    NSMutableArray *_boxes;         // Quick Connect code digits
    NSString *_secret;
    NSString *_code;            // Quick Connect code to show (not the secret)
    NSDate *_codeTime;
    NSInteger _step;                // 0 = address, 1 = Quick Connect
    BOOL _busy, _done, _gone;
}

- (instancetype)init {
    if ((self = [super init])) {
        [self.layer addSublayer:[[PXAmbientLayer alloc] initWithFrame:self.layer.bounds style:PXAmbientBlurOnly]];
        _title = PXText(PXFontHeavy(64), PXColorText());
        _title.alignmentMode = kCAAlignmentCenter;
        _title.string = PXL(@"Connecter Jellyfin");
        _title.frame = CGRectMake(160, 90, 1600, 80);
        [self.layer addSublayer:_title];

        _label = PXText(PXFontMedium(30), PXColorTextDim());
        _label.alignmentMode = kCAAlignmentCenter;
        _label.string = PXL(@"Adresse du serveur Jellyfin");
        _label.frame = CGRectMake(160, 200, 1600, 40);
        [self.layer addSublayer:_label];

        _urlText = PXText(PXFont(40), PXColorText());
        _urlText.alignmentMode = kCAAlignmentCenter;
        _urlText.frame = CGRectMake(160, 250, 1600, 50);
        [self.layer addSublayer:_urlText];

        _cursor = [CALayer layer];
        _cursor.bounds = CGRectMake(0, 0, 4, 44);
        _cursor.backgroundColor = PXColorAccent();
        _cursor.cornerRadius = 2;
        CABasicAnimation *blink = [CABasicAnimation animationWithKeyPath:@"opacity"];
        blink.fromValue = @1; blink.toValue = @0; blink.duration = 0.6;
        blink.autoreverses = YES; blink.repeatCount = HUGE_VALF; blink.removedOnCompletion = NO;
        [_cursor addAnimation:blink forKey:@"blink"];
        [self.layer addSublayer:_cursor];

        _status = PXText(PXFont(28), PXColorTextDim());
        _status.alignmentMode = kCAAlignmentCenter;
        _status.frame = CGRectMake(160, 320, 1600, 40);
        [self.layer addSublayer:_status];

        _help = PXText(PXFont(24), PXColorTextFaint());
        _help.alignmentMode = kCAAlignmentCenter;
        _help.wrapped = YES;
        _help.frame = CGRectMake(260, 700, 1400, 100);
        [self.layer addSublayer:_help];

        NSString *saved = [JFClient shared].serverURL;
        _url = [NSMutableString stringWithString:saved.length ? saved : @""];
        [self updateURL];

        // Six digit boxes for the Quick Connect code, hidden until step 2.
        _boxes = [NSMutableArray array];
        CGFloat bw = 120, gap = 20, x0 = (1920 - (6 * bw + 5 * gap)) / 2;
        for (int i = 0; i < 6; i++) {
            CALayer *box = [CALayer layer];
            box.frame = CGRectMake(x0 + i * (bw + gap), 420, bw, 170);
            box.cornerRadius = 18;
            box.backgroundColor = PXColorWhite(0.1);
            box.borderColor = PXColorWhite(0.25);
            box.borderWidth = 2;
            box.opacity = 0;
            box.hidden = YES;
            CATextLayer *ch = PXText(PXFontHeavy(96), PXColorText());
            ch.alignmentMode = kCAAlignmentCenter;
            ch.frame = CGRectMake(0, (170 - PXFontHeavy(96).lineHeight) / 2, bw, PXFontHeavy(96).lineHeight + 4);
            [box addSublayer:ch];
            [self.layer addSublayer:box];
            [_boxes addObject:@[ box, ch ]];
        }

        _spinner = PXSpinner(44);
        _spinner.position = CGPointMake(960, 650);
        _spinner.opacity = 0;
        [self.layer addSublayer:_spinner];

        [self buildKeyboard];
        _step = 0;
        [self applyStep];
    }
    return self;
}

- (void)didAppear {
    [super didAppear];
    if (_step == 1 && !_secret && !_done && !_busy) [self requestCode];
}

- (void)didPop { _gone = YES; [super didPop]; }

#pragma mark - Address step

- (void)updateURL {
    PXNoAnim(^{
        PXSetText(self->_urlText, self->_url);
        CGFloat w = MIN(PXTextWidth(self->_url, PXFont(40)), 1400);
        self->_cursor.position = CGPointMake(960 + w / 2 + 8, 250 + 26);
        self->_cursor.hidden = self->_step != 0;
    });
}

- (void)buildKeyboard {
    _keyboard = [CALayer layer];
    _keyboard.frame = CGRectMake(kKbX, 390, 1700, 5 * (kKey + kKeyGap));
    [self.layer addSublayer:_keyboard];
    _keys = [NSMutableArray array];
    UIFont *f = PXFontSemi(34);
    NSArray *rows = @[ @"azertyuiop", @"qsdfghjklm", @"wxcvbn.:/-", @"1234567890" ];
    for (NSString *line in rows) {
        NSMutableArray *row = [NSMutableArray array];
        CGFloat x = 0;
        for (NSUInteger i = 0; i < line.length; i++) {
            NSString *v = [line substringWithRange:NSMakeRange(i, 1)];
            CALayer *k = [CALayer layer];
            k.frame = CGRectMake(x, _keys.count * (kKey + kKeyGap), kKey, kKey);
            k.cornerRadius = 14;
            k.backgroundColor = PXColorWhite(0.08);
            CATextLayer *t = PXText(f, PXColorTextDim());
            t.alignmentMode = kCAAlignmentCenter;
            t.string = [v uppercaseString];
            t.frame = CGRectMake(0, (kKey - f.lineHeight) / 2 - 1, kKey, f.lineHeight + 2);
            [k addSublayer:t];
            [_keyboard addSublayer:k];
            [row addObject:@{ @"layer": k, @"text": t, @"value": v }];
            x += kKey + kKeyGap;
        }
        [_keys addObject:row];
    }
    // Actions row: http:// · effacer · tout effacer · Connexion.
    NSMutableArray *row = [NSMutableArray array];
    CGFloat x = 0;
    for (NSString *v in @[ @"http://", @"effacer", @"tout effacer", @"Connexion" ]) {
        UIFont *tf = PXFontSemi(26);
        CGFloat w = MAX(150, PXTextWidth(PXL(v), tf) + 60);
        CALayer *k = [CALayer layer];
        k.frame = CGRectMake(x, _keys.count * (kKey + kKeyGap), w, kKey);
        k.cornerRadius = 14;
        k.backgroundColor = [v isEqual:@"Connexion"] ? PXColorAccent() : PXColorWhite(0.08);
        CATextLayer *t = PXText(tf, [v isEqual:@"Connexion"] ? PXColorBlack(0.9) : PXColorTextDim());
        t.alignmentMode = kCAAlignmentCenter;
        t.string = PXL(v);
        t.frame = CGRectMake(0, (kKey - tf.lineHeight) / 2 - 1, w, tf.lineHeight + 2);
        [k addSublayer:t];
        [_keyboard addSublayer:k];
        [row addObject:@{ @"layer": k, @"text": t, @"value": v }];
        x += w + kKeyGap;
    }
    [_keys addObject:row];
    _kr = (NSInteger)_keys.count - 1;
    _kc = (NSInteger)[_keys[_kr] count] - 1;
    [self updateKeys];
}

- (void)updateKeys {
    for (NSInteger r = 0; r < (NSInteger)_keys.count; r++) {
        for (NSInteger c = 0; c < (NSInteger)[_keys[r] count]; c++) {
            NSDictionary *k = _keys[r][c];
            BOOL f = _step == 0 && self.hasFocus && r == _kr && c == _kc;
            CALayer *l = k[@"layer"];
            BOOL was = [[l valueForKey:@"pxFocused"] boolValue];
            [l setValue:@(f) forKey:@"pxFocused"];
            BOOL action = [[k[@"value"] description] isEqual:@"Connexion"];
            PXAnim(0.15, ^{
                l.backgroundColor = f ? PXColorText() : (action ? PXColorAccent() : PXColorWhite(0.08));
                [k[@"text"] setForegroundColor:f ? PXColorBlack(0.9) : (action ? PXColorBlack(0.9) : PXColorTextDim())];
            });
            if (f != was) PXSpringScale(l, f ? 1.12 : 1.0);
        }
    }
}

- (void)pressKey {
    if (_busy) return;
    NSString *v = _keys[_kr][_kc][@"value"];
    PXSetText(_status, @"");
    if ([v isEqual:@"Connexion"]) { [self connect]; return; }
    if ([v isEqual:@"http://"]) {
        if (![_url hasPrefix:@"http://"]) [_url insertString:@"http://" atIndex:0];
    } else if ([v isEqual:@"effacer"]) {
        if (_url.length) [_url deleteCharactersInRange:NSMakeRange(_url.length - 1, 1)];
    } else if ([v isEqual:@"tout effacer"]) {
        [_url setString:@""];
    } else {
        [_url appendString:v];
    }
    [self updateURL];
}

- (void)connect {
    NSString *u = [_url stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!u.length) { PXSetText(_status, PXL(@"Saisissez l'adresse du serveur.")); return; }
    if (![u hasPrefix:@"http://"] && ![u hasPrefix:@"https://"]) u = [@"http://" stringByAppendingString:u];
    [[JFClient shared] setServerURL:u];
    _busy = YES;
    PXSetText(_status, PXL(@"Connexion au serveur…"));
    __weak PXLinkScreen *weak = self;
    [[JFClient shared] fetchPublicInfo:^(id json, NSError *err) {
        PXLinkScreen *me = weak;
        if (!me || me->_gone) return;
        me->_busy = NO;
        if (err || ![json isKindOfClass:[NSDictionary class]]) {
            PXSetText(me->_status, PXLF(@"Serveur injoignable : %@", err.localizedDescription ?: @""));
            return;
        }
        NSString *name = [json[@"ServerName"] isKindOfClass:[NSString class]] ? json[@"ServerName"] : @"Jellyfin";
        PXSetText(me->_status, PXLF(@"%@ : saisissez le code ci-dessous dans Jellyfin.", name));
        me->_secret = nil;   // never reuse a code from another server address
        me->_step = 1;
        [me applyStep];
        [me requestCode];
    }];
}

#pragma mark - Quick Connect step

- (void)applyStep {
    BOOL link = _step == 1;
    _keyboard.hidden = link;
    _urlText.hidden = link;
    _cursor.hidden = link || !self.hasFocus;
    _label.hidden = link;
    PXNoAnim(^{
        for (NSArray *b in self->_boxes) ((CALayer *)b[0]).hidden = !link;
    });
    if (link) {
        _status.frame = CGRectMake(260, 630, 1400, 50);
        _help.string = PXL(@"Jellyfin, Tableau de bord → Quick Connect : saisissez ce code, puis validez.");
        _help.frame = CGRectMake(260, 720, 1400, 100);
        _help.hidden = NO;
        _spinner.opacity = 1;
    } else {
        _status.frame = CGRectMake(160, 320, 1600, 40);
        _help.string = PXL(@"Exemple : http://192.168.1.20:8096");
        _help.frame = CGRectMake(260, 700, 1400, 60);
        _help.hidden = NO;
        _spinner.opacity = 0;
    }
    [self updateKeys];
    [self updateURL];
}

- (void)updateCode {
    for (NSUInteger i = 0; i < _boxes.count; i++)
        PXSetText(_boxes[i][1], i < _code.length ? [_code substringWithRange:NSMakeRange(i, 1)] : @"");
}

- (void)showCode {
    for (NSUInteger i = 0; i < _boxes.count; i++) {
        CALayer *box = _boxes[i][0];
        PXAnim(0.2, ^{ box.opacity = 1; });
        PXSpringScale(box, 1.0);
    }
    [self updateCode];
}

- (void)requestCode {
    if (_done || _gone || _busy) return;
    if (_secret.length && [_codeTime timeIntervalSinceNow] > -480) { [self poll]; return; }
    _busy = YES;
    PXSetText(_status, PXL(@"Demande du code…"));
    __weak PXLinkScreen *weak = self;
    [[JFClient shared] quickConnectInitiate:^(id json, NSError *err) {
        PXLinkScreen *me = weak;
        if (!me || me->_gone) return;
        me->_busy = NO;
        NSString *code = [json isKindOfClass:[NSDictionary class]] && [json[@"Code"] isKindOfClass:[NSString class]] ? json[@"Code"] : nil;
        NSString *secret = [json isKindOfClass:[NSDictionary class]] && [json[@"Secret"] isKindOfClass:[NSString class]] ? json[@"Secret"] : nil;
        if (!code.length || !secret.length) {
            PXSetText(me->_status, PXLF(@"Quick Connect indisponible : %@", err.localizedDescription ?: @""));
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [weak requestCode]; });
            return;
        }
        me->_secret = secret;
        me->_code = code;
        me->_codeTime = [NSDate date];
        PXLog(@"link: Quick Connect code %@", code);
        PXSetText(me->_status, PXL(@"En attente de la validation dans Jellyfin…"));
        [me showCode];
        [me poll];
    }];
}

- (void)poll {
    if (_done || _gone || _step != 1 || !_secret.length) return;
    if ([_codeTime timeIntervalSinceNow] < -480) { _secret = nil; [self requestCode]; return; }
    __weak PXLinkScreen *weak = self;
    [[JFClient shared] quickConnectCheck:_secret done:^(id json, NSError *err) {
        PXLinkScreen *me = weak;
        if (!me || me->_done || me->_gone) return;
        BOOL ok = [json isKindOfClass:[NSDictionary class]] && [json[@"Authenticated"] boolValue];
        if (!ok) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [weak poll]; });
            return;
        }
        me->_busy = YES;
        PXSetText(me->_status, PXL(@"Code accepté, connexion…"));
        [[JFClient shared] authenticateWithQuickConnect:me->_secret done:^(id result, NSError *authErr) {
            PXLinkScreen *me2 = weak;
            if (!me2 || me2->_gone) return;
            NSString *token = [result isKindOfClass:[NSDictionary class]] ? result[@"AccessToken"] : nil;
            if (!token.length) {
                me2->_busy = NO;
                PXSetText(me2->_status, PXLF(@"Connexion refusée : %@", authErr.localizedDescription ?: @""));
                me2->_secret = nil;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [weak requestCode]; });
                return;
            }
            PXLog(@"link: Jellyfin linked as %@", [JFClient shared].userName);
            [[JFClient shared] fetchPublicInfo:^(id info, NSError *e) {
                [[JFClient shared] fetchCurrentUser:^(id user, NSError *e2) {
                    PXLinkScreen *me3 = weak;
                    if (!me3 || me3->_gone) return;
                    me3->_done = YES;
                    me3->_busy = NO;
                    PXSetText(me3->_status, PXL(@"Connecté."));
                    [[PXPlex shared] refreshAccountProfile];
                    void (^completion)(void) = me3.completion;
                    [me3 pop];
                    if (completion) completion();
                }];
            }];
        }];
    }];
}

#pragma mark - Keys

- (BOOL)handleKey:(PXKey)key {
    if (_step == 1) {
        if (key == PXKeyMenu) {   // back to the address, to fix a typo
            _secret = nil;
            _step = 0;
            _done = NO;
            _busy = NO;
            PXSetText(_status, @"");
            [self applyStep];
            return YES;
        }
        return NO;
    }
    NSInteger rows = _keys.count;
    switch (key) {
        case PXKeyLeft:
            if (_kc > 0) _kc--;
            [self updateKeys];
            return YES;
        case PXKeyRight:
            if (_kc < (NSInteger)[_keys[_kr] count] - 1) _kc++;
            [self updateKeys];
            return YES;
        case PXKeyUp:
            if (_kr > 0) { _kr--; _kc = MIN(_kc, (NSInteger)[_keys[_kr] count] - 1); }
            [self updateKeys];
            return YES;
        case PXKeyDown:
            if (_kr < rows - 1) { _kr++; _kc = MIN(_kc, (NSInteger)[_keys[_kr] count] - 1); }
            [self updateKeys];
            return YES;
        case PXKeySelect:
            [self pressKey];
            return YES;
        case PXKeyPlayPause:
            if (_url.length) { [_url deleteCharactersInRange:NSMakeRange(_url.length - 1, 1)]; [self updateURL]; }
            return YES;
        default:
            return NO;
    }
}

- (void)focusChanged {
    _cursor.hidden = _step != 0 || !self.hasFocus;
    [self updateKeys];
}

@end

PXScreen *PXLinkScreenNew(void (^completion)(void)) {
    PXLinkScreen *s = [PXLinkScreen new];
    s.completion = completion;
    return s;
}
