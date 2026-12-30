#import "platform.h"
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreImage/CoreImage.h>
#import <CoreMedia/CoreMedia.h>
#import <MetalKit/MetalKit.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <os/lock.h>
#include <math.h>

// Private selectors are resolved at runtime. Everything outside this adapter
// uses the system's public capture, display arrangement and windowing APIs.
@interface DKVirtualDescriptor : NSObject
@property (copy) NSString *name;
@property NSUInteger maxPixelsWide, maxPixelsHigh;
@property CGSize sizeInMillimeters;
@property uint32_t vendorID, productID, serialNum;
- (void)setDispatchQueue:(dispatch_queue_t)queue;
@end

@interface DKVirtualMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)refreshRate;
@end

@interface DKVirtualSettings : NSObject
@property uint32_t hiDPI;
@property (copy) NSArray *modes;
@end

@interface DKVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(DKVirtualDescriptor *)descriptor;
- (BOOL)applySettings:(DKVirtualSettings *)settings;
@property (readonly) CGDirectDisplayID displayID;
@end

static DKVirtualDisplay *DKCreateDisplay(DKLayout layout, NSString **error) {
    Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    if (!descriptorClass || !modeClass || !settingsClass || !displayClass ||
        ![descriptorClass instancesRespondToSelector:@selector(setDispatchQueue:)] ||
        ![modeClass instancesRespondToSelector:@selector(initWithWidth:height:refreshRate:)] ||
        ![displayClass instancesRespondToSelector:@selector(initWithDescriptor:)] ||
        ![displayClass instancesRespondToSelector:@selector(applySettings:)]) {
        *error = @"macOS ini tidak menyediakan API layar virtual yang diperlukan.";
        return nil;
    }

    @try {
        DKVirtualDescriptor *descriptor = [descriptorClass new];
        [descriptor setDispatchQueue:dispatch_get_main_queue()];
        descriptor.name = @"ScreenInset Virtual";
        descriptor.maxPixelsWide = layout.pixel_width;
        descriptor.maxPixelsHigh = layout.pixel_height;
        descriptor.sizeInMillimeters = CGSizeMake(layout.width * 25.4 / 110.0,
                                                 layout.height * 25.4 / 110.0);
        descriptor.vendorID = 0x444B;
        descriptor.productID = 0x0101;
        descriptor.serialNum = 0x444B0001;

        DKVirtualDisplay *display = [[displayClass alloc] initWithDescriptor:descriptor];
        DKVirtualMode *mode = [[modeClass alloc] initWithWidth:layout.width
                                                      height:layout.height refreshRate:60.0];
        DKVirtualSettings *settings = [settingsClass new];
        settings.hiDPI = layout.pixel_width != layout.width;
        if (mode) settings.modes = @[mode];
        if (display && mode && display.displayID && [display applySettings:settings]) {
            return display;
        }
        *error = @"macOS menolak mode layar virtual ini. Coba ukuran lain.";
    } @catch (NSException *exception) {
        NSLog(@"ScreenInset virtual display: %@", exception.reason);
        *error = @"API layar virtual berubah di macOS ini.";
    }
    return nil;
}

static NSArray<NSNumber *> *DKActiveDisplays(void) {
    uint32_t count = 0;
    if (CGGetActiveDisplayList(0, NULL, &count) != kCGErrorSuccess || !count) return @[];
    NSMutableData *storage = [NSMutableData dataWithLength:count * sizeof(CGDirectDisplayID)];
    CGDirectDisplayID *ids = storage.mutableBytes;
    if (CGGetActiveDisplayList(count, ids, &count) != kCGErrorSuccess) return @[];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:count];
    for (uint32_t i = 0; i < count; ++i) [result addObject:@(ids[i])];
    return result;
}

static CGDirectDisplayID DKScreenID(NSScreen *screen) {
    return [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
}

static NSScreen *DKScreenForID(CGDirectDisplayID display) {
    for (NSScreen *screen in NSScreen.screens) {
        if (DKScreenID(screen) == display) return screen;
    }
    return nil;
}

uint8_t dk_find_panel(DKPanel *out) {
    if (!out) return 0;
    *out = (DKPanel){0};
    @autoreleasepool {
        for (NSScreen *screen in NSScreen.screens) {
            CGDirectDisplayID id = DKScreenID(screen);
            if (!id || !CGDisplayIsBuiltin(id)) continue;
            CGSize logical = screen.frame.size;
            *out = (DKPanel){id, (uint32_t)llround(logical.width), (uint32_t)llround(logical.height),
                            screen.backingScaleFactor, CGDisplayScreenSize(id).width};
            return 1;
        }
    }
    return 0;
}

static BOOL DKModeMatches(CGDirectDisplayID id, DKLayout layout) {
    CGRect bounds = CGDisplayBounds(id);
    if (llround(bounds.size.width) != layout.width || llround(bounds.size.height) != layout.height) {
        return NO;
    }
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(id);
    if (!mode) {
        NSScreen *screen = DKScreenForID(id);
        return screen && llround(screen.frame.size.width * screen.backingScaleFactor) == layout.pixel_width &&
               llround(screen.frame.size.height * screen.backingScaleFactor) == layout.pixel_height;
    }
    BOOL matches = CGDisplayModeGetPixelWidth(mode) == layout.pixel_width &&
                   CGDisplayModeGetPixelHeight(mode) == layout.pixel_height;
    CGDisplayModeRelease(mode);
    return matches;
}

static NSArray *DKModes(CGDirectDisplayID displayID) {
    NSDictionary *options = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES};
    return CFBridgingRelease(CGDisplayCopyAllDisplayModes(displayID, (__bridge CFDictionaryRef)options));
}

static BOOL DKSelectMode(CGDirectDisplayID displayID, DKLayout layout) {
    if (DKModeMatches(displayID, layout)) return YES;
    for (id entry in DKModes(displayID)) {
        CGDisplayModeRef mode = (__bridge CGDisplayModeRef)entry;
        if (CGDisplayModeGetWidth(mode) == layout.width &&
            CGDisplayModeGetHeight(mode) == layout.height &&
            CGDisplayModeGetPixelWidth(mode) == layout.pixel_width &&
            CGDisplayModeGetPixelHeight(mode) == layout.pixel_height &&
            CGDisplaySetDisplayMode(displayID, mode, NULL) == kCGErrorSuccess) {
            return DKModeMatches(displayID, layout);
        }
    }
    return NO;
}

static NSDictionary<NSNumber *, NSValue *> *DKOrigins(void) {
    NSMutableDictionary *origins = [NSMutableDictionary dictionary];
    for (NSNumber *number in DKActiveDisplays()) {
        CGDirectDisplayID id = number.unsignedIntValue;
        if (!CGDisplayIsInMirrorSet(id)) {
            origins[number] = [NSValue valueWithPoint:CGDisplayBounds(id).origin];
        }
    }
    return origins;
}

static BOOL DKApplyOrigins(NSDictionary<NSNumber *, NSValue *> *origins, CGDirectDisplayID main) {
    NSArray *active = DKActiveDisplays();
    if (![active containsObject:@(main)] || CGDisplayIsInMirrorSet(main)) return NO;
    CGDisplayConfigRef config = NULL;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess || !config) return NO;
    // Set the new main origin first. Configure the remaining screens in the same transaction.
    CGError result = CGConfigureDisplayOrigin(config, main, 0, 0);
    for (NSNumber *number in active) {
        if (result != kCGErrorSuccess) break;
        CGDirectDisplayID id = number.unsignedIntValue;
        NSValue *position = origins[number];
        if (id == main || !position || CGDisplayIsInMirrorSet(id)) continue;
        CGPoint point = position.pointValue;
        result = CGConfigureDisplayOrigin(config, id, (int32_t)llround(point.x), (int32_t)llround(point.y));
    }
    if (result != kCGErrorSuccess) {
        CGCancelDisplayConfiguration(config);
        return NO;
    }
    return CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly) == kCGErrorSuccess;
}

static BOOL DKMakeMain(CGDirectDisplayID display) {
    CGPoint origin = CGDisplayBounds(display).origin;
    NSMutableDictionary *translated = [NSMutableDictionary dictionary];
    [DKOrigins() enumerateKeysAndObjectsUsingBlock:^(NSNumber *key, NSValue *value, BOOL *stop) {
        (void)stop;
        CGPoint point = value.pointValue;
        translated[key] = [NSValue valueWithPoint:CGPointMake(point.x - origin.x, point.y - origin.y)];
    }];
    return DKApplyOrigins(translated, display);
}

@interface DKOverlay : NSPanel
@property CGDirectDisplayID sourceID;
@property DKLayout desktopLayout;
@end

@implementation DKOverlay
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
- (void)sendEvent:(NSEvent *)event {
    if (event.type == NSEventTypeLeftMouseDown) {
        [self mouseDown:event];
    } else {
        [super sendEvent:event];
    }
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint point = event.locationInWindow;
    DKLayout layout = self.desktopLayout;
    NSRect view = NSMakeRect(layout.x, layout.y, layout.view_width, layout.view_height);
    if (NSPointInRect(point, view)) {
        CGRect source = CGDisplayBounds(self.sourceID);
        CGFloat x = (point.x - layout.x) / layout.view_width * source.size.width;
        CGFloat y = (NSMaxY(view) - point.y) / layout.view_height * source.size.height;
        CGWarpMouseCursorPosition(CGPointMake(source.origin.x + fmin(source.size.width - 1, x),
                                              source.origin.y + fmin(source.size.height - 1, y)));
    }
}
@end

@interface DKPreview : NSView
@property DKPanel panel;
@property DKLayout desktopLayout;
@property BOOL valid;
@end

@implementation DKPreview
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [NSColor.controlBackgroundColor setFill];
    NSRectFill(self.bounds);
    if (!self.valid) return;
    CGFloat scale = fmin((self.bounds.size.width - 20) / self.panel.width,
                         (self.bounds.size.height - 12) / self.panel.height);
    NSSize size = NSMakeSize(self.panel.width * scale, self.panel.height * scale);
    NSPoint origin = NSMakePoint(NSMidX(self.bounds) - size.width / 2,
                                 NSMidY(self.bounds) - size.height / 2);
    [NSColor.blackColor setFill];
    NSRectFill((NSRect){origin, size});
    DKLayout layout = self.desktopLayout;
    NSRect usable = NSMakeRect(origin.x + layout.x * scale, origin.y + layout.y * scale,
                               layout.view_width * scale, layout.view_height * scale);
    [NSColor.controlAccentColor setFill];
    NSRectFill(usable);
}
@end

@interface DKApp : NSObject <NSApplicationDelegate, NSControlTextEditingDelegate, SCStreamDelegate,
                             SCStreamOutput, MTKViewDelegate> {
    os_unfair_lock _captureLock;
    CVPixelBufferRef _pendingFrame;
    CVPixelBufferRef _renderFrame;
    BOOL _deliveryPending;
    uint64_t _pendingToken;
    SCStream *_ingressStream;
    uint64_t _ingressToken;
}
@property NSWindow *window;
@property NSTextField *panelLabel, *previewLabel, *statusLabel, *margin, *width, *height;
@property NSPopUpButton *unit;
@property NSButton *custom, *hidpi, *activate, *stopButton;
@property DKPreview *preview;
@property NSStatusItem *menuItem;
@property NSMenuItem *menuStop;
@property BOOL running;
@property EventHotKeyRef hotKey;
@property EventHandlerRef hotKeyHandler;
@property NSMutableArray *observers;
@property dispatch_queue_t captureQueue;
@property SCStream *stream;
@property DKVirtualDisplay *virtualDisplay;
@property DKOverlay *overlay;
@property MTKView *metalView;
@property CIContext *imageContext;
@property id<MTLCommandQueue> commandQueue;
@property NSDictionary<NSNumber *, NSValue *> *originalOrigins;
@property CGDirectDisplayID originalMain;
@property BOOL didPromote, firstFrame, receivedFrame, knownLocked;
@property uint64_t token;
@property DKPanel panel;
@property DKLayout layout;
@property NSTimer *pointerTimer;
@property CGPoint lastSourcePointer;
- (void)refreshPreview;
- (void)updateStatus:(NSString *)message running:(BOOL)running;
- (void)startWithToken:(uint64_t)token panel:(DKPanel)panel layout:(DKLayout)layout;
- (void)present:(uint64_t)token;
- (void)tearDownKeepingVirtual:(BOOL)keep;
- (void)fail:(uint64_t)token text:(NSString *)text;
@end

static DKApp *app;

enum {
    DKSystemSleep = 1,
    DKScreenSleep = 2,
    DKScreenLock = 4,
    DKInactiveSession = 8,
};

static OSStatus DKHotKey(EventHandlerCallRef handler, EventRef event, void *context) {
    (void)handler;
    (void)context;
    EventHotKeyID id = {0};
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL,
                          sizeof(id), NULL, &id) != noErr || id.signature != 0x444B5354) {
        return eventNotHandledErr;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ dk_rust_stop(); });
    return noErr;
}

static NSTextField *DKLabel(NSString *text) {
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.lineBreakMode = NSLineBreakByWordWrapping;
    [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
    return label;
}

static NSTextField *DKField(NSString *title, NSString *initial, id delegate) {
    NSTextField *field = [NSTextField textFieldWithString:initial];
    field.delegate = delegate;
    field.accessibilityLabel = title;
    [field.widthAnchor constraintEqualToConstant:94].active = YES;
    return field;
}

static NSStackView *DKRow(NSArray<NSView *> *views) {
    NSStackView *stack = [NSStackView stackViewWithViews:views];
    stack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    stack.alignment = NSLayoutAttributeCenterY;
    stack.spacing = 8;
    return stack;
}

@implementation DKApp
- (instancetype)init {
    self = [super init];
    if (self) {
        _captureLock = OS_UNFAIR_LOCK_INIT;
        _captureQueue = dispatch_queue_create("screen-inset.capture", DISPATCH_QUEUE_SERIAL);
        _observers = [NSMutableArray array];
    }
    return self;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [self buildWindow];
    [self installMenu];
    [self observeSession];
    [self refreshPreview];
    [self showWindow:nil];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    dk_rust_stop();
    [self tearDownKeepingVirtual:NO];
    if (self.hotKey) UnregisterEventHotKey(self.hotKey);
    if (self.hotKeyHandler) RemoveEventHandler(self.hotKeyHandler);
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    (void)sender;
    (void)visible;
    [self showWindow:nil];
    return YES;
}

- (void)showWindow:(id)sender {
    (void)sender;
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeKeyAndOrderFront:nil];
}

- (void)buildWindow {
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 540, 480)
                                             styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                       NSWindowStyleMaskMiniaturizable
                                               backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"ScreenInset";
    self.window.releasedWhenClosed = NO;
    [self.window center];

    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    DKPanel panel = {0};
    dk_find_panel(&panel);
    double defaultMargin = panel.width_mm > 0 ? round(panel.width * 27.0 / panel.width_mm)
                                              : round(panel.width * 136.0 / 1440.0);
    if (panel.width == 1440 && panel.height == 900 && fabs(panel.width_mm - 286.5) < 4) defaultMargin = 136;
    NSNumber *savedMargin = [defaults objectForKey:@"margin"];
    self.margin = DKField(@"Margin kiri", (savedMargin ?: @(defaultMargin)).stringValue, self);
    self.unit = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.unit addItemsWithTitles:@[@"poin", @"cm (perkiraan)"]];
    [self.unit selectItemAtIndex:[defaults boolForKey:@"marginInCm"] ? 1 : 0];
    self.unit.target = self;
    self.unit.action = @selector(previewChanged:);

    self.panelLabel = DKLabel(@"");
    self.custom = [NSButton checkboxWithTitle:@"Resolusi kustom" target:self action:@selector(previewChanged:)];
    self.custom.state = [defaults boolForKey:@"custom"] ? NSControlStateValueOn : NSControlStateValueOff;
    uint32_t fallbackWidth = panel.width > defaultMargin ? (uint32_t)(panel.width - defaultMargin) : 1304;
    NSNumber *savedWidth = [defaults objectForKey:@"modeWidth"];
    NSNumber *savedHeight = [defaults objectForKey:@"modeHeight"];
    self.width = DKField(@"Lebar resolusi", (savedWidth ?: @(fallbackWidth)).stringValue, self);
    self.height = DKField(@"Tinggi resolusi", (savedHeight ?: @(panel.height ?: 900)).stringValue, self);
    self.hidpi = [NSButton checkboxWithTitle:@"HiDPI" target:self action:@selector(previewChanged:)];
    self.hidpi.state = (![defaults objectForKey:@"hidpi"] || [defaults boolForKey:@"hidpi"])
        ? NSControlStateValueOn : NSControlStateValueOff;

    self.preview = [[DKPreview alloc] initWithFrame:NSZeroRect];
    [self.preview.heightAnchor constraintEqualToConstant:150].active = YES;
    self.preview.accessibilityLabel = @"Pratinjau area desktop. Bagian hitam tidak menampilkan desktop.";
    self.previewLabel = DKLabel(@"");
    self.statusLabel = DKLabel(@"Siap. Atur margin kiri, lalu klik Aktifkan.");
    self.statusLabel.textColor = NSColor.secondaryLabelColor;

    self.activate = [NSButton buttonWithTitle:@"Aktifkan" target:self action:@selector(activateClicked:)];
    self.activate.keyEquivalent = @"\r";
    self.stopButton = [NSButton buttonWithTitle:@"Stop" target:self action:@selector(stopClicked:)];
    self.stopButton.enabled = NO;
    NSTextField *hotKey = DKLabel(@"Pintasan darurat ⌃⌥⌘K");
    hotKey.textColor = NSColor.secondaryLabelColor;

    NSStackView *content = [NSStackView stackViewWithViews:@[
        self.panelLabel,
        DKRow(@[DKLabel(@"Margin kiri"), self.margin, self.unit]),
        DKRow(@[self.custom, self.width, DKLabel(@"×"), self.height, self.hidpi]),
        self.preview, self.previewLabel, self.statusLabel,
        DKRow(@[self.activate, self.stopButton, hotKey]),
    ]];
    content.orientation = NSUserInterfaceLayoutOrientationVertical;
    content.alignment = NSLayoutAttributeLeading;
    content.spacing = 14;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [self.window.contentView addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:self.window.contentView.topAnchor constant:24],
        [content.leadingAnchor constraintEqualToAnchor:self.window.contentView.leadingAnchor constant:24],
        [content.trailingAnchor constraintEqualToAnchor:self.window.contentView.trailingAnchor constant:-24],
        [self.preview.widthAnchor constraintEqualToAnchor:content.widthAnchor],
        [self.previewLabel.widthAnchor constraintEqualToAnchor:content.widthAnchor],
        [self.statusLabel.widthAnchor constraintEqualToAnchor:content.widthAnchor],
    ]];
}

- (void)installMenu {
    NSMenu *applicationMenu = [NSMenu new];
    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"Keluar dari ScreenInset"
                                                 action:@selector(terminate:) keyEquivalent:@"q"];
    quit.target = NSApp;
    [applicationMenu addItem:quit];
    NSMenuItem *applicationItem = [NSMenuItem new];
    applicationItem.submenu = applicationMenu;
    NSApp.mainMenu = [NSMenu new];
    [NSApp.mainMenu addItem:applicationItem];

    self.menuItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    self.menuItem.button.image = [NSImage imageWithSystemSymbolName:@"display" accessibilityDescription:@"ScreenInset"];
    NSMenu *menu = [NSMenu new];
    NSMenuItem *open = [[NSMenuItem alloc] initWithTitle:@"Buka ScreenInset"
                                                 action:@selector(showWindow:) keyEquivalent:@""];
    open.target = self;
    [menu addItem:open];
    self.menuStop = [[NSMenuItem alloc] initWithTitle:@"Stop" action:@selector(stopClicked:) keyEquivalent:@""];
    self.menuStop.target = self;
    self.menuStop.enabled = NO;
    [menu addItem:self.menuStop];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *quitStatus = [[NSMenuItem alloc] initWithTitle:@"Keluar" action:@selector(terminate:) keyEquivalent:@""];
    quitStatus.target = NSApp;
    [menu addItem:quitStatus];
    menu.autoenablesItems = NO;
    self.menuItem.menu = menu;

    EventTypeSpec event = {kEventClassKeyboard, kEventHotKeyPressed};
    EventHandlerRef handler = NULL;
    if (InstallApplicationEventHandler(DKHotKey, 1, &event, NULL, &handler) == noErr) {
        self.hotKeyHandler = handler;
        EventHotKeyRef ref = NULL;
        EventHotKeyID hotKeyID = {0x444B5354, 1};
        if (RegisterEventHotKey(kVK_ANSI_K, controlKey | optionKey | cmdKey, hotKeyID,
                                GetApplicationEventTarget(), 0, &ref) == noErr) {
            self.hotKey = ref;
        }
    }
    if (!self.hotKey) {
        [self updateStatus:@"Pintasan darurat ⌃⌥⌘K tidak tersedia. Bebaskan pintasan tersebut dan buka ulang app." running:NO];
    }
}

- (DKSettings)readSettings {
    NSNumberFormatter *formatter = [NSNumberFormatter new];
    formatter.numberStyle = NSNumberFormatterDecimalStyle;
    NSNumber *margin = [formatter numberFromString:self.margin.stringValue];
    if (!margin) {
        NSScanner *scanner = [NSScanner scannerWithString:self.margin.stringValue];
        scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        double value = 0;
        if ([scanner scanDouble:&value] && scanner.isAtEnd) margin = @(value);
    }
    NSInteger width = self.width.integerValue, height = self.height.integerValue;
    return (DKSettings){margin ? margin.doubleValue : NAN, self.unit.indexOfSelectedItem == 1,
                       self.custom.state == NSControlStateValueOn, self.hidpi.state == NSControlStateValueOn,
                       width > 0 && width <= UINT32_MAX ? (uint32_t)width : 0,
                       height > 0 && height <= UINT32_MAX ? (uint32_t)height : 0};
}

- (void)refreshPreview {
    DKPanel panel = {0};
    DKLayout layout = {0};
    dk_find_panel(&panel);
    DKSettings settings = [self readSettings];
    uint32_t result = dk_rust_layout(panel, settings, &layout);
    self.preview.panel = panel;
    self.preview.desktopLayout = layout;
    self.preview.valid = result == 0;
    self.preview.needsDisplay = YES;
    NSString *physical = panel.width_mm > 0 ? [NSString stringWithFormat:@" · perkiraan lebar %.1f cm", panel.width_mm / 10] : @"";
    self.panelLabel.stringValue = panel.id ? [NSString stringWithFormat:@"Panel bawaan %u × %u poin · skala %g×%@",
                                                                        panel.width, panel.height, panel.scale, physical]
                                         : @"Panel bawaan tidak tersedia.";
    if (result == 0) {
        NSString *mode = settings.hidpi ? @" HiDPI" : @"";
        self.previewLabel.stringValue = [NSString stringWithFormat:
            @"Desktop %u × %u%@ · area tayang %.0f × %.0f poin · batas hitam kiri %.0f poin",
            layout.width, layout.height, mode, layout.view_width, layout.view_height, layout.x];
    } else {
        NSArray *messages = @[@"", @"Panel bawaan tidak tersedia.", @"Periksa margin kiri.",
                              @"Ukuran fisik tidak terbaca. Gunakan poin.", @"Periksa resolusi kustom."];
        self.previewLabel.stringValue = result < messages.count ? messages[result] : @"Pengaturan tidak valid.";
    }
    self.activate.enabled = result == 0 && !self.running && self.hotKey != NULL;
    self.stopButton.enabled = self.running;
    self.menuStop.enabled = self.running;
    self.margin.enabled = self.unit.enabled = self.custom.enabled = self.hidpi.enabled = !self.running;
    self.width.enabled = self.height.enabled = !self.running && settings.custom_mode;
}

- (void)previewChanged:(id)sender {
    (void)sender;
    [self refreshPreview];
}

- (void)controlTextDidChange:(NSNotification *)note {
    (void)note;
    [self refreshPreview];
}

- (void)updateStatus:(NSString *)message running:(BOOL)running {
    self.running = running;
    self.statusLabel.stringValue = message;
    [self refreshPreview];
    NSLog(@"ScreenInset: %@", message);
}

- (void)activateClicked:(id)sender {
    (void)sender;
    if (!self.hotKey || self.running) return;
    if (!CGPreflightScreenCaptureAccess()) {
        [self updateStatus:@"Izinkan ScreenInset di Privacy & Security → Screen & System Audio Recording. Buka ulang app bila diminta." running:NO];
        CGRequestScreenCaptureAccess();
        return;
    }
    DKSettings settings = [self readSettings];
    DKPanel panel = {0};
    DKLayout layout = {0};
    if (!dk_find_panel(&panel) || dk_rust_layout(panel, settings, &layout) != 0) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setDouble:settings.margin_value forKey:@"margin"];
    [defaults setBool:settings.margin_in_cm forKey:@"marginInCm"];
    [defaults setBool:settings.custom_mode forKey:@"custom"];
    [defaults setBool:settings.hidpi forKey:@"hidpi"];
    if (settings.width && settings.height) {
        [defaults setInteger:settings.width forKey:@"modeWidth"];
        [defaults setInteger:settings.height forKey:@"modeHeight"];
    }
    dk_rust_activate(settings);
}

- (void)stopClicked:(id)sender {
    (void)sender;
    dk_rust_stop();
}

- (void)observeSession {
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    NSArray *names = @[NSWorkspaceWillSleepNotification, NSWorkspaceDidWakeNotification,
                       NSWorkspaceScreensDidSleepNotification, NSWorkspaceScreensDidWakeNotification,
                       NSWorkspaceSessionDidResignActiveNotification, NSWorkspaceSessionDidBecomeActiveNotification];
    const uint8_t masks[] = {DKSystemSleep, DKSystemSleep, DKScreenSleep, DKScreenSleep,
                              DKInactiveSession, DKInactiveSession};
    for (NSUInteger i = 0; i < names.count; ++i) {
        uint8_t mask = masks[i], blocked = i % 2 == 0;
        [self.observers addObject:[workspace addObserverForName:names[i] object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(NSNotification *notification) {
                (void)notification;
                dk_rust_blocker(mask, blocked);
            }]];
    }
    // AppKit has no public lock/unlock notification for the current GUI session.
    NSDistributedNotificationCenter *distributed = NSDistributedNotificationCenter.defaultCenter;
    [distributed addObserver:self selector:@selector(screenLocked:) name:@"com.apple.screenIsLocked" object:nil
          suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    [distributed addObserver:self selector:@selector(screenUnlocked:) name:@"com.apple.screenIsUnlocked" object:nil
          suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];

    __weak DKApp *weakSelf = self;
    [self.observers addObject:[NSNotificationCenter.defaultCenter
        addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *notification) {
            (void)notification;
            DKApp *app = weakSelf;
            if (!app) return;
            [app refreshPreview];
            if (!app.didPromote || !app.token || !app.overlay) return;
            DKPanel panel = {0};
            if (!dk_find_panel(&panel) || panel.id != app.panel.id || panel.width != app.panel.width ||
                panel.height != app.panel.height || !DKModeMatches(app.virtualDisplay.displayID, app.layout)) {
                [app fail:app.token text:@"Susunan layar berubah. Cek pengaturan, lalu klik Aktifkan lagi."];
            } else {
                NSScreen *target = DKScreenForID(panel.id);
                if (target) [app.overlay setFrame:target.frame display:YES];
            }
        }]];
}

- (void)screenLocked:(NSNotification *)notification {
    (void)notification;
    self.knownLocked = YES;
    dk_rust_blocker(DKScreenLock, 1);
}

- (void)screenUnlocked:(NSNotification *)notification {
    (void)notification;
    self.knownLocked = NO;
    dk_rust_blocker(DKScreenLock, 0);
}

- (void)startWithToken:(uint64_t)token panel:(DKPanel)panel layout:(DKLayout)layout {
    self.token = token;
    if (!CGPreflightScreenCaptureAccess()) {
        [self fail:token text:@"Izin tangkap layar belum aktif. Izinkan ScreenInset di pengaturan macOS."];
        return;
    }
    if (!DKScreenForID(panel.id) || CGDisplayIsInMirrorSet(panel.id)) {
        [self fail:token text:@"Panel bawaan harus tersedia sebagai layar tersendiri. Periksa pengaturan Displays."];
        return;
    }
    if (!self.originalOrigins) {
        self.originalOrigins = DKOrigins();
        self.originalMain = CGMainDisplayID();
    }
    self.panel = panel;
    self.layout = layout;
    self.firstFrame = YES;
    self.receivedFrame = NO;

    if (self.virtualDisplay && !DKModeMatches(self.virtualDisplay.displayID, layout)) {
        self.virtualDisplay = nil;
    }
    if (!self.virtualDisplay) {
        NSString *error = nil;
        self.virtualDisplay = DKCreateDisplay(layout, &error);
        if (!self.virtualDisplay) {
            [self fail:token text:error];
            return;
        }
    }
    [self waitForMode:token attempt:0];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self.token == token && !self.receivedFrame && dk_rust_current(token)) {
            [self fail:token text:@"Tangkapan layar tidak menghasilkan gambar dalam 12 detik. Coba Aktifkan lagi."];
        }
    });
}

- (void)waitForMode:(uint64_t)token attempt:(NSUInteger)attempt {
    if (self.token != token || !dk_rust_current(token)) return;
    CGDirectDisplayID source = self.virtualDisplay.displayID;
    if (source && DKScreenForID(source) && DKSelectMode(source, self.layout)) {
        [self findShareableDisplay:token attempt:0];
    } else if (attempt < 12) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_MSEC * 200), dispatch_get_main_queue(), ^{
            [self waitForMode:token attempt:attempt + 1];
        });
    } else {
        [self fail:token text:@"Resolusi virtual yang diminta tidak tersedia. Coba matikan HiDPI atau pilih ukuran lain."];
    }
}

- (void)findShareableDisplay:(uint64_t)token attempt:(NSUInteger)attempt {
    if (self.token != token || !dk_rust_current(token)) return;
    [SCShareableContent getShareableContentWithCompletionHandler:^(SCShareableContent *content, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.token != token || !dk_rust_current(token)) return;
            for (SCDisplay *display in content.displays) {
                if (display.displayID == self.virtualDisplay.displayID) {
                    [self captureDisplay:display token:token];
                    return;
                }
            }
            if (attempt < 8 && !error) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_MSEC * 250), dispatch_get_main_queue(), ^{
                    [self findShareableDisplay:token attempt:attempt + 1];
                });
            } else {
                if (error) NSLog(@"ScreenInset SCShareableContent: %@", error);
                [self fail:token text:@"ScreenCaptureKit tidak menemukan layar virtual. Periksa izin tangkap layar."];
            }
        });
    }];
}

- (void)captureDisplay:(SCDisplay *)display token:(uint64_t)token {
    if (!display.displayID || display.displayID == self.panel.id) {
        [self fail:token text:@"Sumber tangkapan layar harus layar virtual."];
        return;
    }
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:@[]];
    SCStreamConfiguration *config = [SCStreamConfiguration new];
    config.width = self.layout.pixel_width;
    config.height = self.layout.pixel_height;
    config.pixelFormat = kCVPixelFormatType_32BGRA;
    config.minimumFrameInterval = CMTimeMake(1, 60);
    config.queueDepth = 3;
    config.showsCursor = YES;
    config.capturesAudio = NO;
    SCStream *stream = [[SCStream alloc] initWithFilter:filter configuration:config delegate:self];
    NSError *error = nil;
    if (![stream addStreamOutput:self type:SCStreamOutputTypeScreen sampleHandlerQueue:self.captureQueue error:&error]) {
        NSLog(@"ScreenInset addStreamOutput: %@", error);
        [self fail:token text:@"Stream tidak bisa menyiapkan tangkapan layar."];
        return;
    }
    self.stream = stream;
    os_unfair_lock_lock(&_captureLock);
    _ingressStream = stream;
    _ingressToken = token;
    os_unfair_lock_unlock(&_captureLock);
    [stream startCaptureWithCompletionHandler:^(NSError *startError) {
        if (!startError) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.token != token || self.stream != stream) return;
            NSLog(@"ScreenInset startCapture: %@", startError);
            [self fail:token text:@"Stream tidak bisa dimulai. Periksa izin tangkap layar dan coba lagi."];
        });
    }];
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.stream != stream || !self.token) return;
        NSLog(@"ScreenInset capture stopped: %@", error);
        [self fail:self.token text:@"Stream terhenti. Desktop bawaan dipulihkan. Klik Aktifkan untuk mencoba lagi."];
    });
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample
        ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen || !CMSampleBufferDataIsReady(sample)) return;
    NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, NO);
    NSNumber *status = [attachments.firstObject objectForKey:SCStreamFrameInfoStatus];
    if (!status || status.integerValue != SCFrameStatusComplete) return;
    CVPixelBufferRef frame = CMSampleBufferGetImageBuffer(sample);
    if (!frame) return;

    os_unfair_lock_lock(&_captureLock);
    if (stream != _ingressStream || !_ingressToken) {
        os_unfair_lock_unlock(&_captureLock);
        return;
    }
    if (_pendingFrame) CVPixelBufferRelease(_pendingFrame);
    _pendingFrame = CVPixelBufferRetain(frame);
    _pendingToken = _ingressToken;
    BOOL queueDelivery = !_deliveryPending;
    _deliveryPending = YES;
    os_unfair_lock_unlock(&_captureLock);
    if (queueDelivery) dispatch_async(dispatch_get_main_queue(), ^{ [self deliverFrame]; });
}

- (void)deliverFrame {
    os_unfair_lock_lock(&_captureLock);
    CVPixelBufferRef frame = _pendingFrame;
    uint64_t token = _pendingToken;
    _pendingFrame = NULL;
    _pendingToken = 0;
    _deliveryPending = NO;
    os_unfair_lock_unlock(&_captureLock);
    if (!frame) return;
    if (self.token != token || !dk_rust_current(token)) {
        CVPixelBufferRelease(frame);
        return;
    }
    if (CVPixelBufferGetWidth(frame) != self.layout.pixel_width ||
        CVPixelBufferGetHeight(frame) != self.layout.pixel_height) {
        CVPixelBufferRelease(frame);
        [self fail:token text:@"Ukuran gambar berbeda dari mode virtual. Pilih resolusi lain dan coba lagi."];
        return;
    }
    if (_renderFrame) CVPixelBufferRelease(_renderFrame);
    _renderFrame = frame;
    self.receivedFrame = YES;
    if (self.firstFrame) {
        self.firstFrame = NO;
        NSLog(@"ScreenInset capture ready: %u × %u px", self.layout.pixel_width, self.layout.pixel_height);
        dk_rust_first_frame(token);
    } else {
        [self.metalView draw];
    }
}

- (void)present:(uint64_t)token {
    if (self.token != token || !_renderFrame || !dk_rust_current(token)) return;
    NSScreen *target = DKScreenForID(self.panel.id);
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!target || !device) {
        [self fail:token text:@"Panel atau renderer Metal tidak tersedia."];
        return;
    }
    self.commandQueue = [device newCommandQueue];
    self.imageContext = [CIContext contextWithMTLDevice:device options:@{kCIContextCacheIntermediates: @NO}];
    if (!self.commandQueue || !self.imageContext) {
        [self fail:token text:@"Renderer belum siap menampilkan stream."];
        return;
    }
    CGDirectDisplayID sourceID = self.virtualDisplay.displayID;
    if (!DKMakeMain(sourceID)) {
        [self fail:token text:@"macOS menolak menjadikan layar virtual sebagai layar utama."];
        return;
    }
    self.didPromote = YES;
    [self showOverlay:token device:device attempt:0];
}

- (void)showOverlay:(uint64_t)token device:(id<MTLDevice>)device attempt:(NSUInteger)attempt {
    if (self.token != token || !dk_rust_current(token)) return;
    CGDirectDisplayID sourceID = self.virtualDisplay.displayID;
    NSScreen *target = DKScreenForID(self.panel.id);
    if (!target || CGMainDisplayID() != sourceID) {
        if (attempt < 8) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_MSEC * 125), dispatch_get_main_queue(), ^{
                [self showOverlay:token device:device attempt:attempt + 1];
            });
        } else {
            [self fail:token text:@"Perpindahan layar utama belum berhasil. Desktop bawaan dipulihkan."];
        }
        return;
    }

    DKOverlay *overlay = [[DKOverlay alloc] initWithContentRect:target.frame
                         styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                           backing:NSBackingStoreBuffered defer:NO screen:target];
    overlay.sourceID = sourceID;
    overlay.desktopLayout = self.layout;
    overlay.opaque = YES;
    overlay.backgroundColor = NSColor.blackColor;
    overlay.level = CGWindowLevelForKey(kCGPopUpMenuWindowLevelKey);
    overlay.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                 NSWindowCollectionBehaviorFullScreenAuxiliary |
                                 NSWindowCollectionBehaviorStationary |
                                 NSWindowCollectionBehaviorIgnoresCycle;
    overlay.hidesOnDeactivate = NO;
    overlay.hasShadow = NO;
    overlay.movable = NO;
    overlay.releasedWhenClosed = NO;
    [overlay setFrame:target.frame display:NO];

    DKLayout layout = self.layout;
    NSRect view = NSMakeRect(layout.x, layout.y, layout.view_width, layout.view_height);
    // Hit-testing belongs to the outer overlay. Normal mouse events are
    // handled by the original applications on the virtual main display.
    MTKView *video = [[MTKView alloc] initWithFrame:view device:device];
    video.framebufferOnly = NO;
    video.paused = YES;
    video.enableSetNeedsDisplay = NO;
    video.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
    video.delegate = self;
    [overlay.contentView addSubview:video];
    self.overlay = overlay;
    self.metalView = video;
    [overlay orderFrontRegardless];
    [video draw];

    CGRect source = CGDisplayBounds(sourceID);
    self.lastSourcePointer = CGPointMake(CGRectGetMidX(source), CGRectGetMidY(source));
    CGWarpMouseCursorPosition(self.lastSourcePointer);
    self.pointerTimer = [NSTimer timerWithTimeInterval:1.0 / 60.0 target:self
                                              selector:@selector(keepPointerOnSource:) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:self.pointerTimer forMode:NSRunLoopCommonModes];
    [self updateStatus:@"Aktif. Tekan Stop atau ⌃⌥⌘K untuk kembali." running:YES];
}

- (void)keepPointerOnSource:(NSTimer *)timer {
    (void)timer;
    if (!self.overlay || self.knownLocked) return;
    CGEventRef event = CGEventCreate(NULL);
    if (!event) return;
    CGPoint mouse = CGEventGetLocation(event);
    CFRelease(event);
    CGRect source = CGDisplayBounds(self.virtualDisplay.displayID);
    if (CGRectContainsPoint(source, mouse)) {
        self.lastSourcePointer = mouse;
    } else if (CGRectContainsPoint(CGDisplayBounds(self.panel.id), mouse) &&
               CGRectContainsPoint(source, self.lastSourcePointer)) {
        CGWarpMouseCursorPosition(self.lastSourcePointer);
    }
}

- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {
    (void)view;
    (void)size;
}

- (void)drawInMTKView:(MTKView *)view {
    if (!_renderFrame || view != self.metalView) return;
    id<CAMetalDrawable> drawable = view.currentDrawable;
    id<MTLCommandBuffer> buffer = [self.commandQueue commandBuffer];
    if (!drawable || !buffer) return;
    CIImage *image = [CIImage imageWithCVPixelBuffer:_renderFrame];
    CGRect extent = image.extent;
    size_t w = drawable.texture.width, h = drawable.texture.height;
    if (CGRectIsEmpty(extent) || !w || !h) return;
    image = [image imageByApplyingTransform:CGAffineTransformMakeTranslation(-extent.origin.x, -extent.origin.y)];
    image = [image imageByApplyingTransform:CGAffineTransformMakeScale(w / extent.size.width, h / extent.size.height)];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    [self.imageContext render:image toMTLTexture:drawable.texture commandBuffer:buffer
                        bounds:CGRectMake(0, 0, w, h) colorSpace:space];
    CGColorSpaceRelease(space);
    [buffer presentDrawable:drawable];
    [buffer commit];
}

- (void)fail:(uint64_t)token text:(NSString *)text {
    if (self.token != token) return;
    const char *message = (text ?: @"Mode layar virtual belum bisa dipakai.").UTF8String;
    dk_rust_failed(token, message);
}

- (void)tearDownKeepingVirtual:(BOOL)keep {
    self.token = 0;
    [self.pointerTimer invalidate];
    self.pointerTimer = nil;
    [self.overlay orderOut:nil];
    self.metalView.delegate = nil;
    self.metalView = nil;
    self.overlay = nil;

    os_unfair_lock_lock(&_captureLock);
    _ingressStream = nil;
    _ingressToken = 0;
    _pendingToken = 0;
    if (_pendingFrame) CVPixelBufferRelease(_pendingFrame);
    _pendingFrame = NULL;
    os_unfair_lock_unlock(&_captureLock);
    if (_renderFrame) CVPixelBufferRelease(_renderFrame);
    _renderFrame = NULL;
    self.imageContext = nil;
    self.commandQueue = nil;
    SCStream *stream = self.stream;
    self.stream = nil;
    if (stream) [stream stopCaptureWithCompletionHandler:^(NSError *error) {
        if (error) NSLog(@"ScreenInset stopCapture: %@", error);
    }];

    if (self.didPromote || (self.virtualDisplay && CGMainDisplayID() == self.virtualDisplay.displayID)) {
        CGDirectDisplayID preferred = self.originalMain;
        if (!DKApplyOrigins(self.originalOrigins, preferred)) DKMakeMain(self.panel.id);
        CGRect panel = CGDisplayBounds(self.panel.id);
        if (!CGRectIsEmpty(panel) && !self.knownLocked) {
            CGWarpMouseCursorPosition(CGPointMake(CGRectGetMidX(panel), CGRectGetMidY(panel)));
        }
    }
    self.didPromote = NO;
    if (!keep) {
        self.virtualDisplay = nil;
        self.originalOrigins = nil;
        self.originalMain = 0;
    }
}
@end

int dk_run_app(void) {
    @autoreleasepool {
        NSApplication *application = NSApplication.sharedApplication;
        [application setActivationPolicy:NSApplicationActivationPolicyRegular];
        app = [DKApp new];
        application.delegate = app;
        [application run];
    }
    return 0;
}

static void DKCheckProbeCleanup(CGDirectDisplayID displayID, CGDirectDisplayID previous,
                                NSDictionary *origins, unsigned attempt, void (^done)(BOOL)) {
    BOOL removed = ![DKActiveDisplays() containsObject:@(displayID)] && !DKScreenForID(displayID);
    if (!removed && attempt < 15) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_MSEC * 150), dispatch_get_main_queue(), ^{
            DKCheckProbeCleanup(displayID, previous, origins, attempt + 1, done);
        });
        return;
    }
    if (CGMainDisplayID() != previous) DKApplyOrigins(origins, previous);
    BOOL restored = CGMainDisplayID() == previous;
    printf("virtual_removed=%s main_restored=%s\n", removed ? "yes" : "no", restored ? "yes" : "no");
    done(removed && restored);
}

int dk_probe_display(uint32_t width, uint32_t height, uint8_t hidpi) {
    @autoreleasepool {
        NSApplication *application = NSApplication.sharedApplication;
        [application setActivationPolicy:NSApplicationActivationPolicyAccessory];
        unsigned scale = hidpi ? 2 : 1;
        DKLayout layout = {.width = width, .height = height, .pixel_width = width * scale, .pixel_height = height * scale};
        __block int result = 1;
        void (^finish)(void) = ^{
            [application stop:nil];
            [application postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
                location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                subtype:0 data1:0 data2:0] atStart:NO];
        };
        dispatch_async(dispatch_get_main_queue(), ^{
            DKPanel panel = {0};
            if (!dk_find_panel(&panel)) {
                fprintf(stderr, "panel bawaan tidak tersedia\n");
                finish();
                return;
            }
            CGDirectDisplayID previous = CGMainDisplayID();
            NSDictionary *origins = DKOrigins();
            NSString *error = nil;
            __block DKVirtualDisplay *display = nil;
            @autoreleasepool {
                display = DKCreateDisplay(layout, &error);
            }
            if (!display) {
                fprintf(stderr, "%s\n", error.UTF8String);
                finish();
                return;
            }
            CGDirectDisplayID displayID = display.displayID;
            __block unsigned attempts = 0;
            [NSTimer scheduledTimerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *timer) {
                BOOL matched = DKSelectMode(displayID, layout);
                if (!matched && ++attempts < 24) return;
                [timer invalidate];
                printf("virtual_id=%u wanted_logical=%ux%u wanted_backing=%ux%u matched=%s\n",
                       displayID, width, height, layout.pixel_width, layout.pixel_height, matched ? "yes" : "no");
                if (!matched) {
                    CGRect bounds = CGDisplayBounds(displayID);
                    printf("virtual_visible_to_appkit=%s online=%u active=%u bounds=%.0fx%.0f\n",
                           DKScreenForID(displayID) ? "yes" : "no", CGDisplayIsOnline(displayID),
                           CGDisplayIsActive(displayID), bounds.size.width, bounds.size.height);
                }
                display = nil;
                DKCheckProbeCleanup(displayID, previous, origins, 0, ^(BOOL restored) {
                    result = matched && restored ? 0 : 1;
                    finish();
                });
            }];
        });
        [application run];
        return result;
    }
}

void dk_status(const char *text, uint8_t running) {
    [app updateStatus:[NSString stringWithUTF8String:text] ?: @"ScreenInset" running:running != 0];
}

void dk_start(uint64_t token, DKPanel panel, DKLayout layout) {
    [app startWithToken:token panel:panel layout:layout];
}

void dk_present(uint64_t token) { [app present:token]; }
void dk_pause(void) { [app tearDownKeepingVirtual:YES]; }
void dk_stop(void) { [app tearDownKeepingVirtual:NO]; }
