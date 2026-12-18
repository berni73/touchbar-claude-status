// ClaudeTouchBar — a status indicator for Claude Code on the Touch Bar (Control Strip).
//
// State comes from the files ~/.claude/touchbar/sessions/<session_id> written by
// hook.sh (line 1: thinking | writing | tool | waiting | done, line 2: the transcript
// path). One button with a spark sits next to the brightness control and shows the state
// of the most urgent conversation. Tapping it opens an overlay with a large button for
// every active conversation (title and state); picking one opens it in the Claude
// desktop app. The overlay stays after a pick; it is hidden by another tap on the small
// button, by the close box, or after 30 s without a tap.
//
// The Control Strip accepts only one extra button at a time (later ones replace earlier
// ones) and its width is fixed at about 55 pt, hence the overlay in the left part of
// the bar.
//
// The overlay is presented by a separate helper process (the same program run with
// `--overlay`, started by the main process). That arrangement is the verified one: the
// button and the overlay are visible together with brightness and volume. Whether a
// single process would do as well was not settled — the screenshots from those attempts
// were taken while the bar had switched itself off.

#import <Cocoa/Cocoa.h>
#import <dlfcn.h>
#import <string.h>
#import <sys/file.h>
#import <unistd.h>

static NSString *const kItemID = @"local.claude-touchbar.status";
static NSString *const kClaudeBundleID = @"com.anthropic.claudefordesktop";
static const NSInteger kMaxSlots = 4;
static const CGFloat kImageW = 50, kImageH = 28;
static const CGFloat kBigW = 132;   // width of a large button's image in the overlay
static NSString *const kBigPrefix = @"local.claude-touchbar.conv.";
// After this many seconds without a tap the overlay with the large buttons hides itself.
static const NSTimeInterval kOverlayIdleSeconds = 30;

// Private Touch Bar API (the same one MTMR and Pock use).
@interface NSTouchBarItem (ClaudeTray)
+ (void)addSystemTrayItem:(NSTouchBarItem *)item;
+ (void)removeSystemTrayItem:(NSTouchBarItem *)item;
@end

@interface NSTouchBar (ClaudeModal)
+ (void)presentSystemModalTouchBar:(NSTouchBar *)touchBar systemTrayItemIdentifier:(NSTouchBarItemIdentifier)identifier;
+ (void)dismissSystemModalTouchBar:(NSTouchBar *)touchBar;
@end

typedef void (*DFRPresenceFn)(NSString *, BOOL);
static DFRPresenceFn gSetPresence = NULL;
static void (*gShowsCloseBox)(BOOL) = NULL;

// Order = priority.
typedef NS_ENUM(NSInteger, CState) {
    CIdle = 0,
    CDone,
    CThinking,
    CWriting,
    CTool,
    CWaiting,
};

// Captions on the bar: Polish on a Mac whose system language is Polish, English elsewhere.
static BOOL gPolish = NO;
#define L(pl, en) (gPolish ? @pl : @en)

static NSString *StateWord(CState st) {
    switch (st) {
        case CThinking: return L("myślę", "thinking");
        case CWriting:  return L("piszę", "writing");
        case CTool:     return L("pracuję", "working");
        case CWaiting:  return L("czekam", "waiting");
        case CDone:     return L("gotowe", "done");
        default:        return @"";
    }
}

static NSColor *ClaudeOrange(CGFloat alpha) {
    return [NSColor colorWithSRGBRed:0.851 green:0.467 blue:0.341 alpha:alpha];
}

#pragma mark - Model

// One active conversation on the bar.
@interface Slot : NSObject
@property (nonatomic, copy) NSString *sid;      // session_id from the hook
@property (nonatomic, copy) NSString *localID;  // local_… in the Claude desktop app; nil = a session outside the app
@property (nonatomic, copy) NSString *title;    // conversation title from the app
@property (nonatomic) CState state;
@property (nonatomic) NSInteger seed;           // so the sparks do not animate in step
@end
@implementation Slot
@end

// A session from the Claude desktop app's store (claude-code-sessions/…/local_*.json).
@interface DeskSession : NSObject
@property (nonatomic, strong) NSDate *mtime;
@property (nonatomic, copy) NSString *localID;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSArray<NSString *> *cliIDs;
@property (nonatomic) double lastFocusedAt;     // seconds since 1970
@end
@implementation DeskSession
@end

// The last user/assistant entry of a session transcript.
@interface TailInfo : NSObject
@property (nonatomic) unsigned long long size;
@property (nonatomic, strong) NSDate *mtime;
@property (nonatomic, strong) NSDate *entryTime;   // nil = not found
@property (nonatomic) BOOL interrupted;
@end
@implementation TailInfo
@end

#pragma mark - Drawing

static void DrawSpark(CState st, double t, CGFloat cx, CGFloat cy, CGFloat outer, CGFloat inner, CGFloat lw, BOOL onChip) {
    if (st == CDone) {
        CGFloat k = outer / 7.5;
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(cx - 6 * k, cy)];
        [p lineToPoint:NSMakePoint(cx - 2 * k, cy - 4.5 * k)];
        [p lineToPoint:NSMakePoint(cx + 6 * k, cy + 5 * k)];
        p.lineWidth = lw + 0.4;
        p.lineCapStyle = NSLineCapStyleRound;
        p.lineJoinStyle = NSLineJoinStyleRound;
        [[NSColor colorWithSRGBRed:0.30 green:0.85 blue:0.45 alpha:1] setStroke];
        [p stroke];
        return;
    }

    const int n = 8;
    double rot = M_PI / 8;
    NSColor *col = ClaudeOrange(1);
    if (st == CIdle) col = ClaudeOrange(0.6);
    if (st == CWaiting || onChip) col = [NSColor colorWithWhite:1 alpha:0.75 + 0.25 * sin(t * 2 * M_PI / 1.2)];
    if (st == CTool) rot += t * 2.2;

    NSBezierPath *p = [NSBezierPath bezierPath];
    for (int i = 0; i < n; i++) {
        double len = 1.0;
        switch (st) {
            case CThinking: {  // calm “breathing”, rays alternating
                double ph = t * 2 * M_PI / 1.5 + (i % 2) * M_PI;
                len = 0.45 + 0.55 * (0.5 + 0.5 * sin(ph));
                break;
            }
            case CWriting: {   // a fast wave running around
                double ph = t * 2 * M_PI / 0.8 - i * 2 * M_PI / n;
                len = 0.35 + 0.65 * (0.5 + 0.5 * sin(ph));
                break;
            }
            case CTool:        // fixed shape, rotating
            case CIdle:
                len = (i % 2) ? 0.62 : 1.0;
                break;
            default:
                len = 1.0;
        }
        double a = rot + i * 2 * M_PI / n;
        CGFloat r2 = inner + len * (outer - inner);
        [p moveToPoint:NSMakePoint(cx + cos(a) * inner, cy + sin(a) * inner)];
        [p lineToPoint:NSMakePoint(cx + cos(a) * r2, cy + sin(a) * r2)];
    }
    p.lineWidth = lw;
    p.lineCapStyle = NSLineCapStyleRound;
    [col setStroke];
    [p stroke];
}

// The longest prefix of the text that fits the given width.
static NSString *FitPrefix(NSString *s, NSDictionary *attrs, CGFloat maxWidth) {
    NSString *best = @"";
    NSUInteger i = 0;
    while (i < s.length) {
        NSRange r = [s rangeOfComposedCharacterSequenceAtIndex:i];
        NSString *cand = [s substringToIndex:NSMaxRange(r)];
        if ([cand sizeWithAttributes:attrs].width > maxWidth) break;
        best = cand;
        i = NSMaxRange(r);
    }
    return [best stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

// Image of the small button next to brightness: always a single spark in the state of
// the most urgent conversation, plus the state word. With several conversations a “×N”
// counter is added, and a green dot says that one of them has already finished.
static NSImage *StatusImage(NSArray<Slot *> *slots, double t) {
    return [NSImage imageWithSize:NSMakeSize(kImageW, kImageH) flipped:NO drawingHandler:^BOOL(NSRect r) {
        CState st = CIdle;
        BOOL anyDone = NO;
        for (Slot *s in slots) {
            if (s.state > st) st = s.state;
            if (s.state == CDone) anyDone = YES;
        }
        NSString *label = StateWord(st);
        BOOL hasLabel = label.length > 0;
        CGFloat cx = kImageW / 2, cy = hasLabel ? 18.5 : kImageH / 2;
        DrawSpark(st, t, cx, cy, hasLabel ? 7.5 : 9.0, hasLabel ? 1.4 : 1.6, hasLabel ? 1.8 : 2.0, NO);

        NSColor *white = [NSColor colorWithWhite:1 alpha:0.92];
        if (hasLabel) {
            NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
            ps.alignment = NSTextAlignmentCenter;
            NSDictionary *at = @{ NSFontAttributeName: [NSFont systemFontOfSize:9.5 weight:NSFontWeightMedium],
                                  NSForegroundColorAttributeName: white, NSParagraphStyleAttributeName: ps };
            [label drawInRect:NSMakeRect(-4, -1.5, kImageW + 8, 12) withAttributes:at];
        }
        if (slots.count > 1) {
            NSDictionary *at = @{ NSFontAttributeName: [NSFont systemFontOfSize:9 weight:NSFontWeightSemibold],
                                  NSForegroundColorAttributeName: white };
            [[NSString stringWithFormat:@"×%lu", (unsigned long)slots.count] drawAtPoint:NSMakePoint(cx + 10, kImageH - 12) withAttributes:at];
            if (anyDone && st != CDone) {
                [[NSColor colorWithSRGBRed:0.30 green:0.85 blue:0.45 alpha:1] setFill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 15, kImageH - 9.5, 5, 5)] fill];
            }
        }
        return YES;
    }];
}

// Image of a large overlay button: spark, conversation title and state word.
static NSImage *BigImage(Slot *s, double t) {
    return [NSImage imageWithSize:NSMakeSize(kBigW, kImageH) flipped:NO drawingHandler:^BOOL(NSRect r) {
        BOOL waiting = (s.state == CWaiting);
        DrawSpark(s.state, t + s.seed * 0.37, 13, kImageH / 2, 9.0, 1.6, 2.0, waiting);

        NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
        ps.lineBreakMode = NSLineBreakByClipping;
        NSDictionary *titleAt = @{ NSFontAttributeName: [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium],
                                   NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:0.95],
                                   NSParagraphStyleAttributeName: ps };
        NSDictionary *stateAt = @{ NSFontAttributeName: [NSFont systemFontOfSize:9.5 weight:NSFontWeightRegular],
                                   NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:waiting ? 0.95 : 0.6],
                                   NSParagraphStyleAttributeName: ps };
        NSString *title = s.title.length ? s.title : (s.localID ? L("Nowa konwersacja", "New conversation") : L("Sesja w terminalu", "Terminal session"));
        const CGFloat tx = 28, tw = kBigW - tx - 2;
        NSString *fit = FitPrefix(title, titleAt, tw);
        if (fit.length < [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].length) {
            fit = [FitPrefix(title, titleAt, tw - 9) stringByAppendingString:@"…"];
        }
        [fit drawInRect:NSMakeRect(tx, 12, tw, 15) withAttributes:titleAt];
        [StateWord(s.state) drawInRect:NSMakeRect(tx, 0.5, tw, 12) withAttributes:stateAt];
        return YES;
    }];
}

#pragma mark - Buttons

// The large button of one conversation in the overlay.
@interface ConvButton : NSButton
@property (nonatomic, copy) NSString *sid;
@end
@implementation ConvButton
@end

#pragma mark - App

@interface AppDelegate : NSObject <NSApplicationDelegate, NSTouchBarDelegate>
@property (nonatomic, strong) NSCustomTouchBarItem *item;
@property (nonatomic, strong) NSButton *button;
@property (nonatomic, strong) NSTimer *pollTimer;
@property (nonatomic, strong) NSTimer *animTimer;
@property (nonatomic, strong) NSMutableDictionary<NSString *, TailInfo *> *tails;
@property (nonatomic, strong) NSMutableDictionary<NSString *, DeskSession *> *deskByPath;
@property (nonatomic, strong) NSMutableDictionary<NSString *, DeskSession *> *deskByCli;
@property (nonatomic, copy) NSString *focusedLocalID;   // the conversation last looked at in the app
@property (nonatomic, strong) NSMutableArray<NSString *> *order;  // the order in which sessions appeared
@property (nonatomic, strong) NSISO8601DateFormatter *iso;
@property (nonatomic, copy) NSString *baseDir;
@property (nonatomic, copy) NSString *sessionsDir;
@property (nonatomic, copy) NSArray<Slot *> *slots;
@property (nonatomic, copy) NSString *signature;
@property (nonatomic) NSTimeInterval t0;
@property (nonatomic) NSInteger tick;
// The overlay with large buttons (when at least two conversations are active).
@property (nonatomic, strong) NSTouchBar *bigBar;
@property (nonatomic, strong) NSMutableDictionary<NSString *, ConvButton *> *bigButtons;
@property (nonatomic) BOOL overlayShown;      // presented and not hidden by us
@property (nonatomic) NSTimeInterval overlayTouchedAt;   // last time it was presented or tapped
@property (nonatomic) BOOL overlayWanted;
@property (nonatomic) BOOL overlayMode;       // YES in the helper process
@property (nonatomic, strong) NSTask *helper; // the helper process (main process only)
@end

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    self.tails = [NSMutableDictionary dictionary];
    self.deskByPath = [NSMutableDictionary dictionary];
    self.deskByCli = [NSMutableDictionary dictionary];
    self.order = [NSMutableArray array];
    self.slots = @[];
    self.bigButtons = [NSMutableDictionary dictionary];
    self.bigBar = [NSTouchBar new];
    self.bigBar.delegate = self;
    self.bigBar.defaultItemIdentifiers = @[];
    self.iso = [NSISO8601DateFormatter new];
    self.iso.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    // CLAUDE_TOUCHBAR_DIR lets tests run on a separate set of state files.
    const char *dirOverride = getenv("CLAUDE_TOUCHBAR_DIR");
    self.baseDir = dirOverride ? @(dirOverride) : [NSHomeDirectory() stringByAppendingPathComponent:@".claude/touchbar"];
    self.sessionsDir = [self.baseDir stringByAppendingPathComponent:@"sessions"];
    [[NSFileManager defaultManager] createDirectoryAtPath:self.sessionsDir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    self.t0 = [NSDate timeIntervalSinceReferenceDate];

    if (!self.overlayMode) {
        self.button = [NSButton buttonWithImage:StatusImage(@[], 0) target:self action:@selector(tapped:)];
        self.button.imagePosition = NSImageOnly;
        self.item = [[NSCustomTouchBarItem alloc] initWithIdentifier:kItemID];
        self.item.view = self.button;
        [self present:YES];
        // The overlay process starts a moment after the button has been registered.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self startHelper];
        });
    }
    [self poll];

    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:0.4 target:self selector:@selector(poll)
                                                    userInfo:nil repeats:YES];
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self selector:@selector(didWake:)
                                                               name:NSWorkspaceDidWakeNotification object:nil];
}

- (void)didWake:(NSNotification *)n {
    [self present:YES];
    if (self.overlayMode && self.overlayShown) [self showOverlay:@"wake"];
}

// Starts the overlay helper process and brings it back if it dies.
- (void)startHelper {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:[[NSBundle mainBundle] executablePath]];
    t.arguments = @[@"--overlay"];
    __weak typeof(self) weakSelf = self;
    t.terminationHandler = ^(NSTask *task) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [weakSelf startHelper];
        });
    };
    if ([t launchAndReturnError:nil]) self.helper = t;
}

- (void)applicationWillTerminate:(NSNotification *)n {
    self.helper.terminationHandler = nil;
    [self.helper terminate];
}

// Puts the button into the Control Strip. The bar can lose it (sleep, a ControlStrip
// restart), so its presence is re-asserted from time to time.
- (void)present:(BOOL)readd {
    if (self.overlayMode) return;
    if (![NSTouchBarItem respondsToSelector:@selector(addSystemTrayItem:)] || !gSetPresence) return;
    if (readd) {
        [NSTouchBarItem removeSystemTrayItem:self.item];
        [NSTouchBarItem addSystemTrayItem:self.item];
    }
    gSetPresence(kItemID, YES);
}

#pragma mark Taps

// Small button: with several conversations it opens (or closes) the overlay with the
// large buttons, with one it opens that conversation, with none it opens the app.
- (void)tapped:(id)sender {
    [self smallTap:@"touch"];
}

- (void)smallTap:(NSString *)source {
    NSArray<Slot *> *slots = self.slots;
    if (slots.count >= 2) {
        [self appendLog:[NSString stringWithFormat:@"%@ %@ sessions=%lu -> overlay\n",
                         [self.iso stringFromDate:[NSDate date]], source, (unsigned long)slots.count]];
        [@"1" writeToFile:[self.baseDir stringByAppendingPathComponent:@"overlay-toggle"]
               atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [self openSlot:slots.firstObject source:source];
}

- (void)convTapped:(ConvButton *)sender {
    for (Slot *s in self.slots) {
        if ([s.sid isEqualToString:sender.sid]) { [self openSlot:s source:@"large button"]; break; }
    }
    // The overlay stays so the user can hop between conversations; it is hidden by the
    // user (small button, close box) or by time passing without a tap.
    self.overlayTouchedAt = [NSDate timeIntervalSinceReferenceDate];
}

// Opens the conversation in the Claude desktop app (or just the app for a session outside it).
- (void)openSlot:(Slot *)hit source:(NSString *)source {
    [self appendLog:[NSString stringWithFormat:@"%@ %@ sessions=%lu -> %@ %@\n",
                     [self.iso stringFromDate:[NSDate date]], source, (unsigned long)self.slots.count,
                     hit ? [hit.sid substringToIndex:MIN((NSUInteger)8, hit.sid.length)] : @"app",
                     hit.localID ? @"(conversation)" : @"(app only)"]];

    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    if (hit.localID) {
        NSURL *u = [NSURL URLWithString:[@"claude://code/continue?session=" stringByAppendingString:hit.localID]];
        if (u) [ws openURL:u];
    } else {
        NSURL *app = [ws URLForApplicationWithBundleIdentifier:kClaudeBundleID];
        if (app) [ws openApplicationAtURL:app configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
    }
    if (hit && hit.state == CDone) {  // seen — the check mark goes away
        [[NSFileManager defaultManager] removeItemAtPath:[self.sessionsDir stringByAppendingPathComponent:hit.sid] error:nil];
    }
}

#pragma mark Overlay

- (NSTouchBarItem *)touchBar:(NSTouchBar *)touchBar makeItemForIdentifier:(NSTouchBarItemIdentifier)identifier {
    if (![identifier hasPrefix:kBigPrefix]) return nil;
    NSString *sid = [identifier substringFromIndex:kBigPrefix.length];
    ConvButton *b = [ConvButton buttonWithImage:[NSImage imageWithSize:NSMakeSize(kBigW, kImageH) flipped:NO
                                                         drawingHandler:^BOOL(NSRect r) { return YES; }]
                                         target:self action:@selector(convTapped:)];
    b.imagePosition = NSImageOnly;
    b.sid = sid;
    self.bigButtons[sid] = b;
    NSCustomTouchBarItem *item = [[NSCustomTouchBarItem alloc] initWithIdentifier:identifier];
    item.view = b;
    return item;
}

- (void)showOverlay:(NSString *)why {
    if (![NSTouchBar respondsToSelector:@selector(presentSystemModalTouchBar:systemTrayItemIdentifier:)]) return;
    if (gShowsCloseBox) gShowsCloseBox(YES);
    // Always from scratch: presenting an already presented overlay refreshes nothing.
    [NSTouchBar dismissSystemModalTouchBar:self.bigBar];
    [NSTouchBar presentSystemModalTouchBar:self.bigBar systemTrayItemIdentifier:nil];
    self.overlayShown = YES;
    self.overlayTouchedAt = [NSDate timeIntervalSinceReferenceDate];
    [self frame];
    [self appendLog:[NSString stringWithFormat:@"%@ overlay: shown (%@)\n", [self.iso stringFromDate:[NSDate date]], why]];
}

- (void)hideOverlay:(NSString *)why {
    if (!self.overlayShown) return;
    [NSTouchBar dismissSystemModalTouchBar:self.bigBar];
    self.overlayShown = NO;
    [self appendLog:[NSString stringWithFormat:@"%@ overlay: hidden (%@)\n", [self.iso stringFromDate:[NSDate date]], why]];
}

// Keeps the list of large buttons in line with the active conversations. The overlay itself
// appears only after a tap on the small button; it goes away when fewer than two are left.
- (void)updateOverlay {
    NSArray<Slot *> *slots = self.slots;
    self.overlayWanted = slots.count >= 2;
    if (!self.overlayWanted) {
        [self hideOverlay:@"fewer than 2 conversations"];
        self.bigBar.defaultItemIdentifiers = @[];
        [self.bigButtons removeAllObjects];
        return;
    }
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    for (Slot *s in slots) [ids addObject:[kBigPrefix stringByAppendingString:s.sid]];
    if (![self.bigBar.defaultItemIdentifiers isEqualToArray:ids]) self.bigBar.defaultItemIdentifiers = ids;
}

- (void)appendLog:(NSString *)line {
    NSString *p = [self.baseDir stringByAppendingPathComponent:@"tap.log"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm attributesOfItemAtPath:p error:nil].fileSize > 50000) [fm removeItemAtPath:p error:nil];
    if (![fm fileExistsAtPath:p]) [fm createFileAtPath:p contents:nil attributes:nil];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:p];
    [h seekToEndOfFile];
    [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [h closeFile];
}

// A tap “from a file” (for tests and scripts): `echo 1 > ~/.claude/touchbar/tap` acts
// like a tap on the small button, and `echo sid:<start of id> > …/tap` like picking
// that conversation.
- (void)checkScriptedTap {
    NSString *p = [self.baseDir stringByAppendingPathComponent:@"tap"];
    NSString *s = [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil];
    if (!s) return;
    [[NSFileManager defaultManager] removeItemAtPath:p error:nil];
    if ([s hasPrefix:@"sid:"]) {
        // Passed on to the overlay process, which “presses” its own large button.
        [[s substringFromIndex:4] writeToFile:[self.baseDir stringByAppendingPathComponent:@"overlay-pick"]
                                   atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [self smallTap:@"file"];
}

#pragma mark Claude desktop sessions

// Refreshes the mapping from the hook's session_id to a conversation in the app (id,
// title, when it was last looked at). Reads only files changed since the last time.
- (void)refreshDesk {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Claude/claude-code-sessions"];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    BOOL changed = NO;
    for (NSString *a in [fm contentsOfDirectoryAtPath:root error:nil]) {
        NSString *pa = [root stringByAppendingPathComponent:a];
        for (NSString *b in [fm contentsOfDirectoryAtPath:pa error:nil]) {
            NSString *pb = [pa stringByAppendingPathComponent:b];
            for (NSString *f in [fm contentsOfDirectoryAtPath:pb error:nil]) {
                if (![f hasPrefix:@"local_"] || ![f hasSuffix:@".json"]) continue;
                NSString *p = [pb stringByAppendingPathComponent:f];
                [seen addObject:p];
                NSDate *mt = [fm attributesOfItemAtPath:p error:nil].fileModificationDate;
                DeskSession *old = self.deskByPath[p];
                if (!mt || (old && [old.mtime isEqualToDate:mt])) continue;
                NSData *data = [NSData dataWithContentsOfFile:p];
                id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                if (![obj isKindOfClass:[NSDictionary class]]) continue;
                DeskSession *d = [DeskSession new];
                d.mtime = mt;
                id sid = obj[@"sessionId"], title = obj[@"title"], lf = obj[@"lastFocusedAt"];
                d.localID = [sid isKindOfClass:[NSString class]] ? sid : nil;
                d.title = [title isKindOfClass:[NSString class]] ? title : nil;
                d.lastFocusedAt = [lf isKindOfClass:[NSNumber class]] ? [lf doubleValue] / 1000.0 : 0;
                NSMutableArray *ids = [NSMutableArray array];
                for (NSString *k in @[@"cliSessionId", @"lastAssistantCliSessionId"]) {
                    id v = obj[k];
                    if ([v isKindOfClass:[NSString class]] && [v length]) [ids addObject:v];
                }
                d.cliIDs = ids;
                if ([obj[@"isArchived"] isKindOfClass:[NSNumber class]] && [obj[@"isArchived"] boolValue]) d.lastFocusedAt = 0;
                self.deskByPath[p] = d;
                changed = YES;
            }
        }
    }
    for (NSString *p in self.deskByPath.allKeys) {
        if (![seen containsObject:p]) { [self.deskByPath removeObjectForKey:p]; changed = YES; }
    }
    if (!changed) return;

    [self.deskByCli removeAllObjects];
    DeskSession *top = nil;
    for (DeskSession *d in self.deskByPath.allValues) {
        if (!d.localID) continue;
        for (NSString *c in d.cliIDs) self.deskByCli[c] = d;
        if (!top || d.lastFocusedAt > top.lastFocusedAt) top = d;
    }
    self.focusedLocalID = top.localID;
}

#pragma mark State

- (TailInfo *)tailOf:(NSString *)path {
    if (path.length == 0) return nil;
    NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    if (!attr) return nil;
    unsigned long long size = attr.fileSize;
    NSDate *mtime = attr.fileModificationDate;
    TailInfo *c = self.tails[path];
    if (c && c.size == size && [c.mtime isEqualToDate:mtime]) return c;

    TailInfo *info = [TailInfo new];
    info.size = size;
    info.mtime = mtime;
    self.tails[path] = info;

    NSFileHandle *h = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!h) return info;
    const unsigned long long kMax = 600000;
    unsigned long long off = size > kMax ? size - kMax : 0;
    [h seekToFileOffset:off];
    NSData *d = [h readDataToEndOfFile];
    [h closeFile];

    const char *b = d.bytes;
    NSInteger end = (NSInteger)d.length;
    while (end > 0) {
        NSInteger e = end;
        if (b[e - 1] == '\n') e--;
        NSInteger s = e;
        while (s > 0 && b[s - 1] != '\n') s--;
        if (s == 0 && off > 0) break;  // the start of the line is cut off
        end = s;
        if (e <= s) continue;
        size_t len = (size_t)(e - s);
        if (!memmem(b + s, len, "\"type\":\"assistant\"", 18) && !memmem(b + s, len, "\"type\":\"user\"", 13)) continue;
        id obj = [NSJSONSerialization JSONObjectWithData:[d subdataWithRange:NSMakeRange(s, len)] options:0 error:nil];
        if (![obj isKindOfClass:[NSDictionary class]]) continue;
        NSString *type = obj[@"type"];
        if (![type isKindOfClass:[NSString class]]) continue;
        BOOL isA = [type isEqualToString:@"assistant"], isU = [type isEqualToString:@"user"];
        if (!isA && !isU) continue;

        NSString *ts = obj[@"timestamp"];
        info.entryTime = [ts isKindOfClass:[NSString class]] ? [self.iso dateFromString:ts] : nil;
        if (!info.entryTime) info.entryTime = mtime;

        id msg = obj[@"message"];
        id content = [msg isKindOfClass:[NSDictionary class]] ? msg[@"content"] : nil;
        if (isU && [content isKindOfClass:[NSArray class]]) {
            for (id blk in content) {
                if (![blk isKindOfClass:[NSDictionary class]]) continue;
                id txt = [blk[@"type"] isEqual:@"text"] ? blk[@"text"] : blk[@"content"];
                if ([txt isKindOfClass:[NSString class]] && [txt hasPrefix:@"[Request interrupted by user"]) info.interrupted = YES;
            }
        }
        break;
    }
    return info;
}

- (void)poll {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDate *now = [NSDate date];
    if (self.tick % 5 == 0) [self refreshDesk];          // about every 2 s
    if (++self.tick % 75 == 0) [self present:NO];        // about every 30 s
    BOOL claudeInFront = [[[NSWorkspace sharedWorkspace] frontmostApplication].bundleIdentifier isEqualToString:kClaudeBundleID];

    NSMutableDictionary<NSString *, Slot *> *active = [NSMutableDictionary dictionary];
    for (NSString *f in [fm contentsOfDirectoryAtPath:self.sessionsDir error:nil]) {
        if ([f hasPrefix:@"."] || [f hasSuffix:@".tmp"]) continue;
        NSString *p = [self.sessionsDir stringByAppendingPathComponent:f];
        NSDate *mt = [fm attributesOfItemAtPath:p error:nil].fileModificationDate;
        if (!mt) continue;
        NSTimeInterval age = [now timeIntervalSinceDate:mt];
        if (age > 86400) { [fm removeItemAtPath:p error:nil]; continue; }

        NSString *body = [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil];
        NSArray<NSString *> *lines = [body componentsSeparatedByString:@"\n"];
        NSString *s = lines.count > 0 ? lines[0] : @"";
        NSString *transcript = lines.count > 1 ? lines[1] : @"";
        DeskSession *desk = self.deskByCli[f];

        CState st = CIdle;
        if ([s isEqualToString:@"done"]) {
            // The check mark stays until the user looks at that conversation (or 15 min).
            // For a session outside the app there is no way to tell when they looked: 5 s.
            BOOL seen;
            if (!desk) {
                seen = age >= 5;
            } else {
                BOOL lookedAfter = desk.lastFocusedAt > mt.timeIntervalSince1970;
                BOOL lookingNow = claudeInFront && [desk.localID isEqualToString:self.focusedLocalID] && age >= 5;
                seen = lookedAfter || lookingNow || age > 900;
            }
            if (seen) [fm removeItemAtPath:p error:nil];
            else st = CDone;
        }
        else if (age > 6 * 3600) st = CIdle;  // the session probably died mid-work
        else if ([s isEqualToString:@"waiting"]) st = CWaiting;
        else if ([s isEqualToString:@"tool"]) st = CTool;
        else if ([s isEqualToString:@"writing"]) st = CWriting;
        else if ([s isEqualToString:@"thinking"]) st = CThinking;

        if (st == CThinking || st == CWriting || st == CTool) {
            TailInfo *ti = [self tailOf:transcript];
            // Only entries newer than the last hook signal count.
            if (ti.interrupted && ti.entryTime && [ti.entryTime timeIntervalSinceDate:mt] > -0.5) {
                [fm removeItemAtPath:p error:nil];
                st = CIdle;
            }
        }
        if (st == CIdle) continue;

        Slot *slot = [Slot new];
        slot.sid = f;
        slot.state = st;
        slot.localID = desk.localID;
        slot.title = desk.title;
        active[f] = slot;
    }
    if (self.tails.count > 40) [self.tails removeAllObjects];

    // Stable order: sessions stand in the order in which they appeared.
    for (NSString *sid in [self.order copy]) if (!active[sid]) [self.order removeObject:sid];
    for (NSString *sid in [active.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (![self.order containsObject:sid]) [self.order addObject:sid];
    }
    NSMutableArray<Slot *> *slots = [NSMutableArray array];
    for (NSString *sid in self.order) {
        Slot *s = active[sid];
        s.seed = (NSInteger)(sid.hash % 7);
        [slots addObject:s];
    }
    while (slots.count > kMaxSlots) {  // too many: the least urgent, newest one is dropped
        Slot *drop = nil;
        for (Slot *s in slots) if (!drop || s.state <= drop.state) drop = s;
        [slots removeObject:drop];
    }

    [self apply:slots];
    if (self.overlayMode) {
        if (getppid() == 1) {  // the main process is gone
            [NSTouchBar dismissSystemModalTouchBar:self.bigBar];
            exit(0);
        }
        if (self.overlayShown && [NSDate timeIntervalSinceReferenceDate] - self.overlayTouchedAt > kOverlayIdleSeconds) {
            [self hideOverlay:@"idle"];
        }
        NSString *req = [self.baseDir stringByAppendingPathComponent:@"overlay-toggle"];
        if ([fm fileExistsAtPath:req]) {
            [fm removeItemAtPath:req error:nil];
            // isVisible also reveals a dismissal by the close box, which we would not know about otherwise.
            if (self.overlayShown && self.bigBar.isVisible) [self hideOverlay:@"tapped again"];
            else if (self.overlayWanted) [self showOverlay:@"button tapped"];
        }
        NSString *pick = [self.baseDir stringByAppendingPathComponent:@"overlay-pick"];
        NSString *pre = [[NSString stringWithContentsOfFile:pick encoding:NSUTF8StringEncoding error:nil]
                         stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (pre) {
            [fm removeItemAtPath:pick error:nil];
            for (NSString *sid in self.bigButtons.allKeys) {
                if (pre.length && [sid hasPrefix:pre]) { [self.bigButtons[sid] performClick:nil]; break; }
            }
        }
    } else {
        [self checkScriptedTap];
    }
}

- (void)apply:(NSArray<Slot *> *)slots {
    NSMutableArray<NSString *> *parts = [NSMutableArray array], *words = [NSMutableArray array];
    NSMutableString *detail = [NSMutableString string];   // one line per conversation, left to right
    BOOL animate = NO;
    for (Slot *s in slots) {
        [parts addObject:[NSString stringWithFormat:@"%@:%ld:%@:%@", s.sid, (long)s.state, s.localID ?: @"", s.title ?: @""]];
        [words addObject:StateWord(s.state)];
        [detail appendFormat:@"\n%@ %@ %@", [s.sid substringToIndex:MIN((NSUInteger)8, s.sid.length)], StateWord(s.state),
                             s.localID ? @"in-app" : @"cli"];
        if (s.state >= CThinking) animate = YES;
    }
    NSString *sig = [parts componentsJoinedByString:@"|"];
    self.slots = slots;
    if (![sig isEqualToString:self.signature]) {
        self.signature = sig;
        if (self.overlayMode) {
            [self updateOverlay];
        } else {
            // The current state also goes to a file — for inspection and for other tools.
            NSString *cur = words.count ? [words componentsJoinedByString:@" "] : L("spoczynek", "idle");
            [[cur stringByAppendingString:detail] writeToFile:[self.baseDir stringByAppendingPathComponent:@"current"]
                                                   atomically:YES encoding:NSUTF8StringEncoding error:nil];
            BOOL anyWaiting = NO;   // some conversation is waiting for the user
            for (Slot *w in slots) if (w.state == CWaiting) anyWaiting = YES;
            self.button.bezelColor = anyWaiting ? ClaudeOrange(1) : nil;
        }
        [self frame];
    }
    if (animate && !self.animTimer) {
        self.animTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 15 target:self selector:@selector(frame)
                                                        userInfo:nil repeats:YES];
    } else if (!animate && self.animTimer) {
        [self.animTimer invalidate];
        self.animTimer = nil;
    }
}

- (void)frame {
    double t = [NSDate timeIntervalSinceReferenceDate] - self.t0;
    if (!self.overlayMode) {
        self.button.image = StatusImage(self.slots, t);
        return;
    }
    if (!self.overlayShown) return;
    for (Slot *s in self.slots) {
        ConvButton *b = self.bigButtons[s.sid];
        if (!b) continue;
        b.image = BigImage(s, t);
        NSColor *bezel = (s.state == CWaiting) ? ClaudeOrange(1) : nil;
        if (b.bezelColor != bezel && ![b.bezelColor isEqual:bezel]) b.bezelColor = bezel;
    }
}

@end

// `ClaudeTouchBar --render file.png [pl|en]`: draws sample looks to a file — the small
// button in various states on the left, the overlay's large buttons on the right.
static int RenderSamples(NSString *path) {
    NSArray<NSArray<NSNumber *> *> *rows = @[
        @[],
        @[@(CThinking)],
        @[@(CTool)],
        @[@(CWaiting)],
        @[@(CTool), @(CDone)],
        @[@(CThinking), @(CWaiting), @(CDone)],
    ];
    NSArray<NSArray *> *big = @[
        @[@(CTool), L("Poprawka logowania", "Fix login redirect")],
        @[@(CThinking), L("Strona główna", "Landing page copy")],
        @[@(CWaiting), L("Migracja bazy", "Database migration")],
        @[@(CDone), L("Porządki w API", "Refactor API client")],
    ];
    const CGFloat scale = 4, bw = 56, bh = 30, gap = 6, bigBW = kBigW + 12;
    NSInteger w = (NSInteger)((bw + bigBW + 3 * gap) * scale), h = (NSInteger)(((bh + gap) * rows.count + gap) * scale);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
    [[NSColor blackColor] setFill];
    NSRectFill(NSMakeRect(0, 0, w, h));
    NSAffineTransform *tr = [NSAffineTransform transform];
    [tr scaleBy:scale];
    [tr concat];
    NSColor *gray = [NSColor colorWithWhite:0.23 alpha:1];
    for (NSUInteger i = 0; i < rows.count; i++) {
        CGFloat y = gap + (rows.count - 1 - i) * (bh + gap);
        NSMutableArray<Slot *> *slots = [NSMutableArray array];
        BOOL orange = NO;
        for (NSNumber *st in rows[i]) {
            Slot *s = [Slot new];
            s.state = st.integerValue;
            if (s.state == CWaiting) orange = YES;
            [slots addObject:s];
        }
        [(orange ? ClaudeOrange(1) : gray) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(gap, y, bw, bh) xRadius:6 yRadius:6] fill];
        [StatusImage(slots, 0.55) drawInRect:NSMakeRect(gap + (bw - kImageW) / 2, y + (bh - kImageH) / 2, kImageW, kImageH)];

        if (i >= big.count) continue;
        Slot *b = [Slot new];
        b.state = [big[i][0] integerValue];
        b.title = big[i][1];
        b.localID = @"x";
        b.seed = i;
        CGFloat x = 2 * gap + bw;
        [(b.state == CWaiting ? ClaudeOrange(1) : gray) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, y, bigBW, bh) xRadius:6 yRadius:6] fill];
        [BigImage(b, 0.55) drawInRect:NSMakeRect(x + 6, y + (bh - kImageH) / 2, kBigW, kImageH)];
    }
    return [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES] ? 0 : 1;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        gPolish = [[[NSLocale preferredLanguages] firstObject] hasPrefix:@"pl"];
        if (argc >= 3 && strcmp(argv[1], "--render") == 0) {
            if (argc >= 4) gPolish = (strcmp(argv[3], "pl") == 0);
            return RenderSamples(@(argv[2]));
        }

        BOOL overlay = (argc == 2 && strcmp(argv[1], "--overlay") == 0);
        if (!overlay) {  // only one main process at a time
            NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@".claude/touchbar"];
            [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            int fd = open([[dir stringByAppendingPathComponent:@"main.lock"] fileSystemRepresentation], O_CREAT | O_RDWR | O_CLOEXEC, 0644);
            if (fd < 0 || flock(fd, LOCK_EX | LOCK_NB) != 0) return 0;
        }

        void *h = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY);
        if (h) gSetPresence = (DFRPresenceFn)dlsym(h, "DFRElementSetControlStripPresenceForIdentifier");
        if (h) gShowsCloseBox = (void (*)(BOOL))dlsym(h, "DFRSystemModalShowsCloseBoxWhenFrontMost");
        if (!gSetPresence || ![NSTouchBarItem respondsToSelector:@selector(addSystemTrayItem:)]) {
            fprintf(stderr, "ClaudeTouchBar: the Touch Bar API is not available on this system\n");
            return 1;
        }

        NSApplication *app = [NSApplication sharedApplication];
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        AppDelegate *delegate = [AppDelegate new];
        delegate.overlayMode = overlay;
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
