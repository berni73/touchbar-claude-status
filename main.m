// ClaudeTouchBar — wskaźnik stanu Claude Code na Touch Barze (Control Strip).
//
// Stan bierze z plików ~/.claude/touchbar/sessions/<session_id>, które zapisuje
// hook.sh (wiersz 1: thinking | writing | tool | waiting | done, wiersz 2: ścieżka
// zapisu sesji). Przy jasności stoi jeden przycisk z iskrą w stanie najpilniejszej
// konwersacji; jego stuknięcie rozwija nakładkę z dużym przyciskiem dla każdej aktywnej
// konwersacji (tytuł i stan), a wybranie którejś otwiera ją w aplikacji Claude. Nakładka
// zostaje po wyborze; chowa ją ponowne stuknięcie, krzyżyk albo 30 s bez stuknięć.
//
// Control Strip przyjmuje tylko jeden dodatkowy przycisk naraz (kolejne się
// nadpisują) i ma stałą szerokość ~55 pt, stąd nakładka w lewej części paska.
//
// Nakładkę pokazuje osobny proces pomocniczy (ten sam program z `--overlay`,
// uruchamiany przez proces główny). Tak jest sprawdzone: przycisk i nakładka widoczne
// naraz razem z jasnością i głośnością. Czy jeden proces też by wystarczył, nie zostało
// rozstrzygnięte — zrzuty z tamtych prób wypadły na wygaszony pasek.

#import <Cocoa/Cocoa.h>
#import <dlfcn.h>
#import <string.h>
#import <sys/file.h>
#import <unistd.h>

static NSString *const kItemID = @"local.claude-touchbar.status";
static NSString *const kClaudeBundleID = @"com.anthropic.claudefordesktop";
static const NSInteger kMaxSlots = 4;
static const CGFloat kImageW = 50, kImageH = 28;
static const CGFloat kBigW = 132;   // szerokość obrazu dużego przycisku w nakładce
static NSString *const kBigPrefix = @"local.claude-touchbar.conv.";
// Po tylu sekundach bez stuknięcia nakładka z dużymi przyciskami chowa się sama.
static const NSTimeInterval kOverlayIdleSeconds = 30;

// Prywatne API Touch Bara (to samo, z którego korzystają MTMR i Pock).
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

// Kolejność = priorytet.
typedef NS_ENUM(NSInteger, CState) {
    CIdle = 0,
    CDone,
    CThinking,
    CWriting,
    CTool,
    CWaiting,
};

// Napisy na pasku: po polsku na Macu z polskim systemem, w pozostałych po angielsku.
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

// Jedna aktywna konwersacja na pasku.
@interface Slot : NSObject
@property (nonatomic, copy) NSString *sid;      // session_id z hooka
@property (nonatomic, copy) NSString *localID;  // local_… w aplikacji Claude; nil = sesja spoza aplikacji
@property (nonatomic, copy) NSString *title;    // tytuł konwersacji z aplikacji
@property (nonatomic) CState state;
@property (nonatomic) NSInteger seed;           // żeby iskry nie animowały się równo
@end
@implementation Slot
@end

// Sesja z magazynu aplikacji Claude (claude-code-sessions/…/local_*.json).
@interface DeskSession : NSObject
@property (nonatomic, strong) NSDate *mtime;
@property (nonatomic, copy) NSString *localID;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSArray<NSString *> *cliIDs;
@property (nonatomic) double lastFocusedAt;     // sekundy od 1970
@end
@implementation DeskSession
@end

// Ostatni wpis user/assistant z zapisu sesji.
@interface TailInfo : NSObject
@property (nonatomic) unsigned long long size;
@property (nonatomic, strong) NSDate *mtime;
@property (nonatomic, strong) NSDate *entryTime;   // nil = nie znaleziono
@property (nonatomic) BOOL interrupted;
@end
@implementation TailInfo
@end

#pragma mark - Rysowanie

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
            case CThinking: {  // spokojny „oddech”, promienie na zmianę
                double ph = t * 2 * M_PI / 1.5 + (i % 2) * M_PI;
                len = 0.45 + 0.55 * (0.5 + 0.5 * sin(ph));
                break;
            }
            case CWriting: {   // szybka fala biegnąca dookoła
                double ph = t * 2 * M_PI / 0.8 - i * 2 * M_PI / n;
                len = 0.35 + 0.65 * (0.5 + 0.5 * sin(ph));
                break;
            }
            case CTool:        // stały kształt, obrót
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

// Najdłuższy początek tekstu, który mieści się w danej szerokości.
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

// Obraz małego przycisku przy jasności: zawsze jedna iskra w stanie najpilniejszej
// konwersacji i słowo stanu. Przy kilku konwersacjach dochodzi licznik „×N”, a
// zielona kropka mówi, że któraś już skończyła.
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

// Obraz dużego przycisku w nakładce: iskra, tytuł konwersacji i słowo stanu.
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

#pragma mark - Przycisk

// Duży przycisk jednej konwersacji w nakładce.
@interface ConvButton : NSButton
@property (nonatomic, copy) NSString *sid;
@end
@implementation ConvButton
@end

#pragma mark - Aplikacja

@interface AppDelegate : NSObject <NSApplicationDelegate, NSTouchBarDelegate>
@property (nonatomic, strong) NSCustomTouchBarItem *item;
@property (nonatomic, strong) NSButton *button;
@property (nonatomic, strong) NSTimer *pollTimer;
@property (nonatomic, strong) NSTimer *animTimer;
@property (nonatomic, strong) NSMutableDictionary<NSString *, TailInfo *> *tails;
@property (nonatomic, strong) NSMutableDictionary<NSString *, DeskSession *> *deskByPath;
@property (nonatomic, strong) NSMutableDictionary<NSString *, DeskSession *> *deskByCli;
@property (nonatomic, copy) NSString *focusedLocalID;   // konwersacja ostatnio oglądana w aplikacji
@property (nonatomic, strong) NSMutableArray<NSString *> *order;  // kolejność pojawiania się sesji
@property (nonatomic, strong) NSISO8601DateFormatter *iso;
@property (nonatomic, copy) NSString *baseDir;
@property (nonatomic, copy) NSString *sessionsDir;
@property (nonatomic, copy) NSArray<Slot *> *slots;
@property (nonatomic, copy) NSString *signature;
@property (nonatomic) NSTimeInterval t0;
@property (nonatomic) NSInteger tick;
// Nakładka z dużymi przyciskami (gdy aktywne są co najmniej dwie konwersacje).
@property (nonatomic, strong) NSTouchBar *bigBar;
@property (nonatomic, strong) NSMutableDictionary<NSString *, ConvButton *> *bigButtons;
@property (nonatomic) BOOL overlayShown;      // pokazana i nie schowana przez nas
@property (nonatomic) NSTimeInterval overlayTouchedAt;   // ostatnie pokazanie albo stuknięcie
@property (nonatomic) BOOL overlayWanted;
@property (nonatomic) BOOL overlayMode;       // YES w procesie pomocniczym
@property (nonatomic, strong) NSTask *helper; // proces pomocniczy (tylko w głównym)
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
    // CLAUDE_TOUCHBAR_DIR pozwala testować na osobnym zestawie plików stanu.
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
        // Proces od nakładki startuje chwilę po zarejestrowaniu przycisku.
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
    if (self.overlayMode && self.overlayShown) [self showOverlay:@"wybudzenie"];
}

// Uruchamia proces pomocniczy od nakładki i podnosi go ponownie, gdyby padł.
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

// Wstawia przycisk do Control Stripa. Pasek potrafi go zgubić (uśpienie, restart
// ControlStrip), więc obecność jest co jakiś czas potwierdzana.
- (void)present:(BOOL)readd {
    if (self.overlayMode) return;
    if (![NSTouchBarItem respondsToSelector:@selector(addSystemTrayItem:)] || !gSetPresence) return;
    if (readd) {
        [NSTouchBarItem removeSystemTrayItem:self.item];
        [NSTouchBarItem addSystemTrayItem:self.item];
    }
    gSetPresence(kItemID, YES);
}

#pragma mark Dotyk

// Mały przycisk: przy kilku konwersacjach rozwija (albo zwija) nakładkę z dużymi
// przyciskami, przy jednej od razu ją otwiera, bez żadnej — otwiera aplikację.
- (void)tapped:(id)sender {
    [self smallTap:@"dotyk"];
}

- (void)smallTap:(NSString *)source {
    NSArray<Slot *> *slots = self.slots;
    if (slots.count >= 2) {
        [self appendLog:[NSString stringWithFormat:@"%@ %@ sesji=%lu -> nakładka\n",
                         [self.iso stringFromDate:[NSDate date]], source, (unsigned long)slots.count]];
        [@"1" writeToFile:[self.baseDir stringByAppendingPathComponent:@"overlay-toggle"]
               atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [self openSlot:slots.firstObject source:source];
}

- (void)convTapped:(ConvButton *)sender {
    for (Slot *s in self.slots) {
        if ([s.sid isEqualToString:sender.sid]) { [self openSlot:s source:@"duży przycisk"]; break; }
    }
    // Nakładka zostaje, żeby dało się skakać między konwersacjami; chowa ją użytkownik
    // (mały przycisk, krzyżyk) albo upływ czasu bez stuknięć.
    self.overlayTouchedAt = [NSDate timeIntervalSinceReferenceDate];
}

// Otwiera konwersację w aplikacji Claude (albo samą aplikację, gdy sesja jest spoza niej).
- (void)openSlot:(Slot *)hit source:(NSString *)source {
    [self appendLog:[NSString stringWithFormat:@"%@ %@ sesji=%lu -> %@ %@\n",
                     [self.iso stringFromDate:[NSDate date]], source, (unsigned long)self.slots.count,
                     hit ? [hit.sid substringToIndex:MIN((NSUInteger)8, hit.sid.length)] : @"aplikacja",
                     hit.localID ? @"(konwersacja)" : @"(tylko aplikacja)"]];

    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    if (hit.localID) {
        NSURL *u = [NSURL URLWithString:[@"claude://code/continue?session=" stringByAppendingString:hit.localID]];
        if (u) [ws openURL:u];
    } else {
        NSURL *app = [ws URLForApplicationWithBundleIdentifier:kClaudeBundleID];
        if (app) [ws openApplicationAtURL:app configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
    }
    if (hit && hit.state == CDone) {  // obejrzane — ptaszek znika
        [[NSFileManager defaultManager] removeItemAtPath:[self.sessionsDir stringByAppendingPathComponent:hit.sid] error:nil];
    }
}

#pragma mark Nakładka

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
    // Zawsze od zera: ponowne pokazanie już pokazanej nakładki nic nie odświeża.
    [NSTouchBar dismissSystemModalTouchBar:self.bigBar];
    [NSTouchBar presentSystemModalTouchBar:self.bigBar systemTrayItemIdentifier:nil];
    self.overlayShown = YES;
    self.overlayTouchedAt = [NSDate timeIntervalSinceReferenceDate];
    [self frame];
    [self appendLog:[NSString stringWithFormat:@"%@ nakładka: pokazana (%@)\n", [self.iso stringFromDate:[NSDate date]], why]];
}

- (void)hideOverlay:(NSString *)why {
    if (!self.overlayShown) return;
    [NSTouchBar dismissSystemModalTouchBar:self.bigBar];
    self.overlayShown = NO;
    [self appendLog:[NSString stringWithFormat:@"%@ nakładka: schowana (%@)\n", [self.iso stringFromDate:[NSDate date]], why]];
}

// Utrzymuje listę dużych przycisków zgodną z aktywnymi konwersacjami. Sama nakładka
// pojawia się tylko po stuknięciu małego przycisku; znika, gdy zostaje mniej niż dwie.
- (void)updateOverlay {
    NSArray<Slot *> *slots = self.slots;
    self.overlayWanted = slots.count >= 2;
    if (!self.overlayWanted) {
        [self hideOverlay:@"mniej niż 2 konwersacje"];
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

// Stuknięcie „z pliku” (do testów i skryptów): `echo 1 > ~/.claude/touchbar/tap`
// działa jak dotknięcie małego przycisku, a `echo sid:<początek id> > …/tap`
// jak wybranie tej konwersacji.
- (void)checkScriptedTap {
    NSString *p = [self.baseDir stringByAppendingPathComponent:@"tap"];
    NSString *s = [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil];
    if (!s) return;
    [[NSFileManager defaultManager] removeItemAtPath:p error:nil];
    if ([s hasPrefix:@"sid:"]) {
        // Przekazane procesowi od nakładki, który „naciska” swój duży przycisk.
        [[s substringFromIndex:4] writeToFile:[self.baseDir stringByAppendingPathComponent:@"overlay-pick"]
                                   atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [self smallTap:@"plik"];
}

#pragma mark Sesje aplikacji Claude

// Odświeża powiązanie session_id z hooka -> konwersacja w aplikacji (id, tytuł,
// kiedy ostatnio oglądana). Czyta tylko pliki zmienione od poprzedniego razu.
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

#pragma mark Stan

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
        if (s == 0 && off > 0) break;  // urwany początek wiersza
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
    if (self.tick % 5 == 0) [self refreshDesk];          // co ~2 s
    if (++self.tick % 75 == 0) [self present:NO];        // co ~30 s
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
            // Ptaszek zostaje, dopóki użytkownik nie zajrzy do tej konwersacji
            // (albo 15 min). Dla sesji spoza aplikacji nie wiadomo, kiedy zajrzał: 5 s.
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
        else if (age > 6 * 3600) st = CIdle;  // sesja pewnie padła w trakcie pracy
        else if ([s isEqualToString:@"waiting"]) st = CWaiting;
        else if ([s isEqualToString:@"tool"]) st = CTool;
        else if ([s isEqualToString:@"writing"]) st = CWriting;
        else if ([s isEqualToString:@"thinking"]) st = CThinking;

        if (st == CThinking || st == CWriting || st == CTool) {
            TailInfo *ti = [self tailOf:transcript];
            // Liczą się tylko wpisy nowsze niż ostatni sygnał z hooka.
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

    // Stała kolejność: sesje stoją w takiej, w jakiej się pojawiły.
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
    while (slots.count > kMaxSlots) {  // za dużo: odpada najmniej pilna, najnowsza
        Slot *drop = nil;
        for (Slot *s in slots) if (!drop || s.state <= drop.state) drop = s;
        [slots removeObject:drop];
    }

    [self apply:slots];
    if (self.overlayMode) {
        if (getppid() == 1) {  // proces główny zniknął
            [NSTouchBar dismissSystemModalTouchBar:self.bigBar];
            exit(0);
        }
        if (self.overlayShown && [NSDate timeIntervalSinceReferenceDate] - self.overlayTouchedAt > kOverlayIdleSeconds) {
            [self hideOverlay:@"bezczynność"];
        }
        NSString *req = [self.baseDir stringByAppendingPathComponent:@"overlay-toggle"];
        if ([fm fileExistsAtPath:req]) {
            [fm removeItemAtPath:req error:nil];
            // isVisible mówi też o schowaniu krzyżykiem, o którym inaczej byśmy nie wiedzieli.
            if (self.overlayShown && self.bigBar.isVisible) [self hideOverlay:@"ponowne stuknięcie"];
            else if (self.overlayWanted) [self showOverlay:@"stuknięcie w przycisk"];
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
    NSMutableString *detail = [NSMutableString string];   // po wierszu na strefę, od lewej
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
            // Bieżący stan także do pliku — do podglądu i dla innych narzędzi.
            NSString *cur = words.count ? [words componentsJoinedByString:@" "] : L("spoczynek", "idle");
            [[cur stringByAppendingString:detail] writeToFile:[self.baseDir stringByAppendingPathComponent:@"current"]
                                                   atomically:YES encoding:NSUTF8StringEncoding error:nil];
            BOOL anyWaiting = NO;   // któraś konwersacja czeka na użytkownika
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

// `ClaudeTouchBar --render plik.png [pl|en]`: rysuje przykładowe wyglądy do pliku —
// po lewej mały przycisk w różnych stanach, po prawej duże przyciski nakładki.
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
        if (!overlay) {  // tylko jeden proces główny naraz
            NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@".claude/touchbar"];
            [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            int fd = open([[dir stringByAppendingPathComponent:@"main.lock"] fileSystemRepresentation], O_CREAT | O_RDWR | O_CLOEXEC, 0644);
            if (fd < 0 || flock(fd, LOCK_EX | LOCK_NB) != 0) return 0;
        }

        void *h = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY);
        if (h) gSetPresence = (DFRPresenceFn)dlsym(h, "DFRElementSetControlStripPresenceForIdentifier");
        if (h) gShowsCloseBox = (void (*)(BOOL))dlsym(h, "DFRSystemModalShowsCloseBoxWhenFrontMost");
        if (!gSetPresence || ![NSTouchBarItem respondsToSelector:@selector(addSystemTrayItem:)]) {
            fprintf(stderr, "ClaudeTouchBar: brak API Touch Bara w tym systemie\n");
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
