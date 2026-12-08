/* Carbon for rewritten 32-bit Mac programs.

   What still exists in 64-bit HIToolbox is used as it is: the Carbon Event Manager (queues, handlers, the event
   loop), the Menu Manager (menus built from the program's own Interface Builder nib) and ATSUI. Its references are
   passed to the program as 32-bit stand-ins (m32_ph). Each handler the program installs on a native target is a C
   function here that calls the program's handler with the stand-ins.

   What 64-bit Carbon never had is implemented here over Cocoa: windows (an NSWindow with a view that shows a bitmap
   the program draws into), the QuickDraw port of a window (QDBeginCGContext hands out that bitmap's CGContext),
   cursors and screen globals, alerts. Window events (click, close, activate, resize, keys) are made as real Carbon
   events and sent to the handlers the program installed on that window, then to the application target.

   CoreGraphics objects are CF objects, so they are handles like any id (objc.m); CGFloat and CGRect values arrive
   as 32-bit floats and are widened here. */
#import <Cocoa/Cocoa.h>
#include <Carbon/Carbon.h>
#include "m32.h"

#define O(h) ((id)m32_o(h))
#define H(o) m32_h((void *)(o))
#define PH(p) m32_ph((void *)(p))
#define HP(h) m32_hp(h)
#define CGC(i) ((CGContextRef)m32_o(a[i]))
static inline float FL(const uint32_t *a, int i) { float f; memcpy(&f, a + i, 4); return f; }
static inline CGRect RECT(const uint32_t *a, int i) { return CGRectMake(FL(a, i), FL(a, i + 1), FL(a, i + 2), FL(a, i + 3)); }
static inline CGAffineTransform XFORM(const uint32_t *a, int i) { return CGAffineTransformMake(FL(a, i), FL(a, i + 1), FL(a, i + 2), FL(a, i + 3), FL(a, i + 4), FL(a, i + 5)); }
static int g_ctrace;
enum { kEventWindowHandleContentClick_ = 85 };    /* not in the current SDK's headers; HIToolbox still sends it */
#define kEventWindowHandleContentClick kEventWindowHandleContentClick_
#define CT(...) do { if (g_ctrace) fprintf(stderr, "m32 carbon: " __VA_ARGS__); } while (0)

/* ---- 64-bit HIToolbox functions whose declarations the current SDK no longer carries ---- */
typedef struct OpaqueIBNibRef *IBNibRef_;
extern OSStatus x_CreateNibReference(CFStringRef, IBNibRef_ *) __asm("_CreateNibReference");
extern OSStatus x_SetMenuBarFromNib(IBNibRef_, CFStringRef) __asm("_SetMenuBarFromNib");
extern void     x_DisposeNibReference(IBNibRef_) __asm("_DisposeNibReference");
extern MenuRef  x_GetMenuHandle(SInt16) __asm("_GetMenuHandle");
extern UInt16   x_CountMenuItems(MenuRef) __asm("_CountMenuItems");
extern SInt16   x_GetMenuID(MenuRef) __asm("_GetMenuID");
extern OSStatus x_GetMenuItemHierarchicalMenu(MenuRef, UInt16, MenuRef *) __asm("_GetMenuItemHierarchicalMenu");
extern OSStatus x_SetMenuItemRefCon(MenuRef, UInt16, uintptr_t) __asm("_SetMenuItemRefCon");
extern OSStatus x_GetMenuItemRefCon(MenuRef, UInt16, uintptr_t *) __asm("_GetMenuItemRefCon");
extern void     x_EnableMenuItem(MenuRef, UInt16) __asm("_EnableMenuItem");
extern void     x_DisableMenuItem(MenuRef, UInt16) __asm("_DisableMenuItem");
extern void     x_CheckMenuItem(MenuRef, UInt16, Boolean) __asm("_CheckMenuItem");
extern OSStatus x_SetMenuItemTextWithCFString(MenuRef, UInt16, CFStringRef) __asm("_SetMenuItemTextWithCFString");
extern OSStatus x_AppendMenuItemTextWithCFString(MenuRef, CFStringRef, UInt32, UInt32, UInt16 *) __asm("_AppendMenuItemTextWithCFString");
extern OSStatus x_DeleteMenuItems(MenuRef, UInt16, unsigned long) __asm("_DeleteMenuItems");
extern OSStatus x_SetMenuItemCommandKey(MenuRef, UInt16, Boolean, UInt16) __asm("_SetMenuItemCommandKey");
extern OSStatus x_SetMenuItemModifiers(MenuRef, UInt16, UInt8) __asm("_SetMenuItemModifiers");
extern EventTargetRef x_GetMenuEventTarget(MenuRef) __asm("_GetMenuEventTarget");
extern MenuRef  x_AcquireRootMenu(void) __asm("_AcquireRootMenu");
extern OSStatus x_CopyMenuItemTextAsCFString(MenuRef, UInt16, CFStringRef *) __asm("_CopyMenuItemTextAsCFString");
extern OSStatus x_CopyMenuTitleAsCFString(MenuRef, CFStringRef *) __asm("_CopyMenuTitleAsCFString");
extern Boolean  x_IsMenuItemEnabled(MenuRef, UInt16) __asm("_IsMenuItemEnabled");
extern void     x_GetItemMark(MenuRef, short, UInt16 *) __asm("_GetItemMark");
extern OSStatus x_GetMenuItemCommandID(MenuRef, UInt16, UInt32 *) __asm("_GetMenuItemCommandID");
extern OSStatus x_GetMenuItemCommandKey(MenuRef, UInt16, Boolean, UInt16 *) __asm("_GetMenuItemCommandKey");
extern OSStatus x_GetMenuItemModifiers(MenuRef, UInt16, UInt8 *) __asm("_GetMenuItemModifiers");
extern OSStatus x_GetMenuItemAttributes(MenuRef, UInt16, UInt32 *) __asm("_GetMenuItemAttributes");
extern void     x_RunApplicationEventLoop(void) __asm("_RunApplicationEventLoop");
extern void     x_QuitApplicationEventLoop(void) __asm("_QuitApplicationEventLoop");
extern OSStatus x_InstallStandardEventHandler(EventTargetRef) __asm("_InstallStandardEventHandler");

/* ---------------------------------------------------------------- windows */
#define WIN_MAGIC 0x6d33325755u      /* low 32 bits used */
enum { MAXH = 64 };
typedef struct { uint32_t cls, kind, upp, user; int live; } whandler;
typedef struct cwin {
    uint32_t magic, self;            /* the WindowRef (and its port) is this block's own low address */
    uint32_t target[2];              /* {magic, window}: the window's event target */
    uint32_t refcon, wclass, visible;
    NSWindow *win; NSView *view; CGContextRef ctx; int w, h, bw, bh;    /* port size; bitmap size (the port is its top left) */
    whandler hs[MAXH]; int nh;
} cwin;
static cwin *g_wins[256]; static int g_nwins;
static cwin *win_of(uint32_t h) { cwin *c = P(h); return h && c->magic == (uint32_t)WIN_MAGIC && c->self == h ? c : NULL; }
static cwin *target_win(uint32_t t) { uint32_t *p = P(t); if (!t || ((uintptr_t)HP(t) >> 32)) return NULL; return p[0] == (uint32_t)WIN_MAGIC + 1 ? win_of(p[1]) : NULL; }
/* the plug-in editor's views and window (plugview.h, included at the end) */
#define VIEW_MAGIC 0x6d333256u
enum { VMAXH = 32 };
typedef struct hview {
    uint32_t magic, self;            /* the HIViewRef / ControlRef: this block's own low address */
    uint32_t target[2];              /* {WIN_MAGIC + 2, view}: the view's event target */
    struct hview *parent, *kid, *next;
    cwin *win;                       /* set for a root view */
    float x, y, w, h, bx, by;        /* frame in the parent, bounds origin */
    int visible, refs;
    uint32_t sig, id, refcon, features;
    whandler hs[VMAXH]; int nh;
    NSMutableString *text; int edit;  /* a text field (CreateEditUnicodeTextControl) */
} hview;
static cwin *g_pwin;                      /* the plug-in editor's window, when this process is a plug-in helper */
static int g_dirty_present; static int32_t g_sx, g_sy;
static hview *target_view(uint32_t t); static int pwin(uint32_t h);
static void dirty_rect(cwin *c, float x, float y, float w, float h); static void pwin_resize(int w, int h); static void plug_present(int force);
static CGFloat screen_h(void) { return NSScreen.screens.count ? NSScreen.screens[0].frame.size.height : 1080; }

/* The program keeps the context QDBeginCGContext gave it (often for its whole run), so the context must never be
   replaced: the bitmap is made once, as large as the screen, and the port is its top-left part. A port's origin is
   its bottom left, so each QDBeginCGContext moves the origin to the port's bottom edge inside the bitmap.
   (Replacing the bitmap on a resize left a program drawing into the old one: measured with Angband 3.0.9b.) */
static void make_backing(cwin *c, int w, int h) {
    if (w < 1) w = 1; if (h < 1) h = 1;
    if (c->ctx && w <= c->bw && h <= c->bh) { c->w = w; c->h = h; return; }
    NSRect sf = NSScreen.screens.count ? NSScreen.screens[0].frame : NSMakeRect(0, 0, 1920, 1080);
    int bw = MAX(w, (int)sf.size.width), bh = MAX(h, (int)sf.size.height);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef n = CGBitmapContextCreate(NULL, bw, bh, 8, 0, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
    CGColorSpaceRelease(cs);
    CGContextSetRGBFillColor(n, 1, 1, 1, 1); CGContextFillRect(n, CGRectMake(0, 0, bw, bh));     /* a new window is white */
    if (c->ctx) {               /* a port larger than the screen: what was drawn moves to the new bitmap's top left */
        CGImageRef old = CGBitmapContextCreateImage(c->ctx);
        CGContextDrawImage(n, CGRectMake(0, bh - c->bh, c->bw, c->bh), old); CGImageRelease(old);
    }
    c->ctx = n; c->w = w; c->h = h; c->bw = bw; c->bh = bh;
}

static void send_window_event(cwin *c, UInt32 kind, void (^fill)(EventRef));
static cwin *cwin_of_nswindow(NSWindow *w);
@interface M32CarbonView : NSView { @public cwin *cw; } @end
@implementation M32CarbonView
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)r {
    if (!cw || !cw->ctx) return;
    CGImageRef all = CGBitmapContextCreateImage(cw->ctx), img = CGImageCreateWithImageInRect(all, CGRectMake(0, 0, cw->w, cw->h));
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    CGContextDrawImage(g, CGRectMake(0, self.bounds.size.height - cw->h, cw->w, cw->h), img);
    CGImageRelease(img); CGImageRelease(all);
}
static UInt32 carbon_mods(NSEventModifierFlags f) {
    UInt32 m = 0;
    if (f & NSEventModifierFlagCommand) m |= cmdKey; if (f & NSEventModifierFlagShift) m |= shiftKey;
    if (f & NSEventModifierFlagCapsLock) m |= alphaLock; if (f & NSEventModifierFlagOption) m |= optionKey;
    if (f & NSEventModifierFlagControl) m |= controlKey;
    return m;
}
- (void)keyDown:(NSEvent *)e {
    /* a raw key event as Carbon made it: Mac character code, virtual key code, modifiers, Unicode text */
    NSString *s = e.characters; unichar u = s.length ? [s characterAtIndex:0] : 0;
    char mc = 0;
    switch (u) {
    case NSUpArrowFunctionKey: mc = 0x1e; break; case NSDownArrowFunctionKey: mc = 0x1f; break;
    case NSLeftArrowFunctionKey: mc = 0x1c; break; case NSRightArrowFunctionKey: mc = 0x1d; break;
    case NSDeleteFunctionKey: mc = 0x7f; break; case NSHomeFunctionKey: mc = 0x01; break; case NSEndFunctionKey: mc = 0x04; break;
    case NSPageUpFunctionKey: mc = 0x0b; break; case NSPageDownFunctionKey: mc = 0x0c; break; case 0x7f: mc = 0x08; break;
    default: if (u < 0x80) mc = (char)u; else { CFIndex used; UInt8 b = 0; CFStringGetBytes((CFStringRef)s, CFRangeMake(0, 1), kCFStringEncodingMacRoman, '?', false, &b, 1, &used); mc = (char)b; }
    }
    UInt32 code = e.keyCode, mods = carbon_mods(e.modifierFlags);
    EventRef ev = NULL;
    CreateEvent(NULL, kEventClassKeyboard, e.isARepeat ? kEventRawKeyRepeat : kEventRawKeyDown, GetCurrentEventTime(), 0, &ev);
    SetEventParameter(ev, kEventParamKeyMacCharCodes, typeChar, 1, &mc);
    SetEventParameter(ev, kEventParamKeyCode, typeUInt32, 4, &code);
    SetEventParameter(ev, kEventParamKeyModifiers, typeUInt32, 4, &mods);
    if (u) SetEventParameter(ev, kEventParamKeyUnicodes, typeUnicodeText, 2, &u);
    void *w = (void *)(uintptr_t)cw->self; SetEventParameter(ev, kEventParamWindowRef, typeWindowRef, sizeof w, &w);
    CT("key %#x code %u mods %#x\n", (unsigned)(unsigned char)mc, (unsigned)code, (unsigned)mods);
    extern OSStatus m32_dispatch(cwin *c, EventRef ev);
    m32_dispatch(cw, ev);
    ReleaseEvent(ev);
}
- (void)keyUp:(NSEvent *)e { }
- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [NSEvent mouseLocation]; HIPoint hp = CGPointMake(p.x, screen_h() - p.y);
    UInt16 btn = kEventMouseButtonPrimary; UInt32 mods = carbon_mods(e.modifierFlags), clicks = (UInt32)e.clickCount;
    send_window_event(cw, kEventWindowHandleContentClick, ^(EventRef ev) {
        SetEventParameter(ev, kEventParamMouseLocation, typeHIPoint, sizeof hp, &hp);
        SetEventParameter(ev, kEventParamMouseButton, typeMouseButton, 2, &btn);
        SetEventParameter(ev, kEventParamKeyModifiers, typeUInt32, 4, &mods);
        SetEventParameter(ev, kEventParamClickCount, typeUInt32, 4, &clicks);
    });
}
- (void)rightMouseDown:(NSEvent *)e { [self mouseDown:e]; }
@end

@interface M32WinDelegate : NSObject <NSWindowDelegate> { @public cwin *cw; } @end
@implementation M32WinDelegate
- (BOOL)windowShouldClose:(NSWindow *)w { send_window_event(cw, kEventWindowClose, nil); return NO; }   /* the program decides */
- (void)windowDidBecomeKey:(NSNotification *)n { send_window_event(cw, kEventWindowActivated, nil); }
- (void)windowDidResignKey:(NSNotification *)n { send_window_event(cw, kEventWindowDeactivated, nil); }
- (void)windowDidResize:(NSNotification *)n {
    NSSize s = cw->view.bounds.size;
    if ((int)s.width != cw->w || (int)s.height != cw->h) make_backing(cw, (int)s.width, (int)s.height);
    if (!cw->win.inLiveResize) send_window_event(cw, kEventWindowResizeCompleted, nil);
}
- (void)windowDidEndLiveResize:(NSNotification *)n { send_window_event(cw, kEventWindowResizeCompleted, nil); }
- (void)windowDidMove:(NSNotification *)n { send_window_event(cw, kEventWindowDragCompleted, nil); }
@end

/* ---------------------------------------------------------------- events */
typedef struct { uint32_t upp, user; } hctx;
#define OUR_CALLREF 0x7fff0001u
static OSStatus call_program_handler(uint32_t upp, uint32_t callref, EventRef ev, uint32_t user) {
    uint32_t w[3] = {callref, PH(ev), user};
    return (OSStatus)(int32_t)m32_call(upp, w, 3);
}
static OSStatus native_handler(EventHandlerCallRef cr, EventRef ev, void *ud) {
    hctx *h = ud;
    @autoreleasepool { return call_program_handler(h->upp, PH(cr), ev, h->user); }
}
/* a Carbon event for one of our windows: the handlers the program installed on the window, then the application */
OSStatus m32_dispatch(cwin *c, EventRef ev) {
    UInt32 cl = GetEventClass(ev), k = GetEventKind(ev);
    for (int i = 0; c && i < c->nh; i++) {
        whandler *h = &c->hs[i];
        if (!h->live || h->cls != cl || h->kind != k) continue;
        OSStatus r = call_program_handler(h->upp, OUR_CALLREF, ev, h->user);
        if (r != eventNotHandledErr) return r;
    }
    return SendEventToEventTarget(ev, GetApplicationEventTarget());
}
static void send_window_event(cwin *c, UInt32 kind, void (^fill)(EventRef)) {
    if (!c) return;
    EventRef ev = NULL;
    if (CreateEvent(NULL, kEventClassWindow, kind, GetCurrentEventTime(), 0, &ev)) return;
    void *w = (void *)(uintptr_t)c->self;
    SetEventParameter(ev, kEventParamDirectObject, typeWindowRef, sizeof w, &w);
    if (fill) fill(ev);
    CT("window event %u\n", (unsigned)kind);
    m32_dispatch(c, ev); ReleaseEvent(ev);
}

/* an event the program pulled that is really a Cocoa event (keys, clicks, window moves): it stays a Cocoa event and
   is handed to AppKit when the program sends it on */
#define NSEV_CLASS 'm32e'
static NSEvent *g_nsev;
static EventRef wrap_nsevent(NSEvent *e) {
    EventRef ev = NULL;
    CreateEvent(NULL, NSEV_CLASS, 1, GetCurrentEventTime(), 0, &ev);
    [g_nsev release]; g_nsev = [e retain];
    return ev;
}
static int list_wants_input(uint32_t n, const uint32_t *list) {
    if (!n || !list) return 1;
    for (uint32_t i = 0; i < n; i++) if (list[2 * i] == kEventClassKeyboard || list[2 * i] == kEventClassMouse || list[2 * i] == kEventClassWindow) return 1;
    return 0;
}

MAC(NewEventHandlerUPP)     { return a[0]; }
MAC(DisposeEventHandlerUPP) { return 0; }
MAC(GetApplicationEventTarget) { return PH(GetApplicationEventTarget()); }
MAC(GetEventDispatcherTarget)  { return PH(GetEventDispatcherTarget()); }
MAC(GetMenuEventTarget)     { return PH(x_GetMenuEventTarget(HP(a[0]))); }
MAC(GetWindowEventTarget)   { cwin *c = win_of(a[0]); return c ? A32(c->target) : 0; }
MAC(GetMainEventQueue)      { return PH(GetMainEventQueue()); }
MAC(GetCurrentEventQueue)   { return PH(GetCurrentEventQueue()); }
MAC(GetCurrentEventTime)    { return ret_double(GetCurrentEventTime()); }
MAC(InstallEventHandler) {   /* (target, upp, count, specs, userData, EventHandlerRef *out) */
    cwin *c = target_win(a[0]); const uint32_t *sp = P(a[3]);
    hview *tv = target_view(a[0]);
    if (tv) {                       /* a view's handlers (plugview.h) */
        for (uint32_t i = 0; i < a[2] && tv->nh < VMAXH; i++) tv->hs[tv->nh++] = (whandler){sp[2 * i], sp[2 * i + 1], a[1], a[4], 1};
        if (a[5]) *(uint32_t *)P(a[5]) = 0x7d000000u | (A32(tv) & 0xffffff);
        return 0;
    }
    if (c) {
        uint32_t first = c->nh;
        for (uint32_t i = 0; i < a[2] && c->nh < MAXH; i++) c->hs[c->nh++] = (whandler){sp[2 * i], sp[2 * i + 1], a[1], a[4], 1};
        if (a[5]) *(uint32_t *)P(a[5]) = 0x7e000000u | (A32(c) & 0xfffff) << 4 | (first & 0xf);   /* not used for window handlers */
        CT("window handler %#x for %u types\n", a[1], a[2]);
        return 0;
    }
    hctx *h = calloc(1, sizeof *h); h->upp = a[1]; h->user = a[4];
    EventHandlerRef ref = NULL;
    OSStatus r = InstallEventHandler(HP(a[0]), native_handler, a[2], (const EventTypeSpec *)sp, h, &ref);
    if (a[5]) *(uint32_t *)P(a[5]) = PH(ref);
    CT("handler %#x on target %#x for %u types: %d\n", a[1], a[0], a[2], (int)r);
    return (uint32_t)r;
}
MAC(AddEventTypesToHandler) { return (uint32_t)AddEventTypesToHandler(HP(a[0]), a[1], P(a[2])); }
MAC(RemoveEventHandler)     { return 0; }
/* global hot keys: (keyCode, modifiers, EventHotKeyID {signature, id} by value, target, options, EventHotKeyRef *out);
   the hot key's event reaches the program's handler on the target like any other Carbon event */
MAC(RegisterEventHotKey) {
    EventHotKeyRef r = NULL; EventHotKeyID id = {a[2], a[3]};
    OSStatus e = RegisterEventHotKey(a[0], a[1], id, HP(a[4]), a[5], &r);
    if (a[6]) *(uint32_t *)P(a[6]) = e ? 0 : PH(r);
    return (uint32_t)e;
}
MAC(UnregisterEventHotKey)  { return a[0] ? (uint32_t)UnregisterEventHotKey(HP(a[0])) : (uint32_t)paramErr; }
MAC(InstallStandardEventHandler) { if (target_win(a[0])) return 0; return (uint32_t)x_InstallStandardEventHandler(HP(a[0])); }
MAC(CallNextEventHandler)   { if (a[0] == OUR_CALLREF) return (uint32_t)eventNotHandledErr; return (uint32_t)CallNextEventHandler(HP(a[0]), HP(a[1])); }
MAC(CreateEvent) {          /* (allocator, class, kind, EventTime when, attributes, EventRef *out) */
    EventRef ev = NULL; double when; memcpy(&when, a + 3, 8);
    OSStatus r = CreateEvent(NULL, a[1], a[2], when, a[5], &ev);
    if (a[6]) *(uint32_t *)P(a[6]) = PH(ev); return (uint32_t)r;
}
MAC(ReleaseEvent)           { EventRef e = HP(a[0]); if (e) ReleaseEvent(e); return 0; }
MAC(RetainEvent)            { EventRef e = HP(a[0]); if (e) RetainEvent(e); return a[0]; }
MAC(GetEventClass)          { return GetEventClass(HP(a[0])); }
MAC(GetEventKind)           { return GetEventKind(HP(a[0])); }
MAC(PostEventToQueue)       { return (uint32_t)PostEventToQueue(HP(a[0]), HP(a[1]), (EventPriority)(int16_t)a[2]); }
MAC(FlushEventQueue)        { [NSApp discardEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskLeftMouseDown beforeEvent:nil]; return (uint32_t)FlushEventQueue(HP(a[0])); }
MAC(FlushEventsMatchingListFromQueue) {
    if (list_wants_input(a[1], P(a[2]))) [NSApp discardEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskLeftMouseDown beforeEvent:nil];
    return (uint32_t)FlushEventsMatchingListFromQueue(HP(a[0]), a[1], P(a[2]));
}
MAC(ReceiveNextEvent) {     /* (count, list, EventTimeout seconds, pull, EventRef *out) */
    double timeout; memcpy(&timeout, a + 2, 8);
    uint32_t n = a[0]; const uint32_t *list = P(a[2 - 1]);
    NSDate *until = timeout < 0 || timeout > 1e9 ? [NSDate distantFuture] : [NSDate dateWithTimeIntervalSinceNow:timeout];
    for (;;) {
        @autoreleasepool {
            EventRef ev = NULL;
            if (!ReceiveNextEvent(n, (const EventTypeSpec *)list, 0, a[4] & 0xff, &ev)) { if (a[5]) *(uint32_t *)P(a[5]) = PH(ev); return 0; }
            if (list_wants_input(n, list)) {
                NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.01] inMode:NSDefaultRunLoopMode dequeue:a[4] & 0xff];
                if (e) { if (a[5]) *(uint32_t *)P(a[5]) = PH(wrap_nsevent(e)); return 0; }
            } else [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
            if ([until timeIntervalSinceNow] <= 0) return (uint32_t)eventLoopTimedOutErr;
        }
    }
}
MAC(SendEventToEventTarget) {
    EventRef ev = HP(a[0]);
    if (ev && GetEventClass(ev) == NSEV_CLASS) {
        NSEvent *e = g_nsev; g_nsev = nil;
        if (e) {
            /* a key for one of the program's windows that is not the key window (the app is in the background, as
               when it is driven by a script) goes to that window, as Carbon delivered keys to the focused window */
            NSWindow *w = e.type == NSEventTypeKeyDown || e.type == NSEventTypeKeyUp ? [NSApp windowWithWindowNumber:e.windowNumber] : nil;
            if (w && !NSApp.keyWindow && cwin_of_nswindow(w)) [w sendEvent:e]; else [NSApp sendEvent:e];
            [NSApp updateWindows]; [e release];
        }
        return 0;
    }
    cwin *c = target_win(a[1]);
    hview *tv = target_view(a[1]);
    if (tv) { extern OSStatus m32_view_send(hview *v, EventRef ev); return (uint32_t)m32_view_send(tv, ev); }   /* plugview.h */
    if (c && c == g_pwin) { extern OSStatus m32_pwin_send(cwin *c, EventRef ev); return (uint32_t)m32_pwin_send(c, ev); }
    if (c) return (uint32_t)m32_dispatch(c, ev);
    return (uint32_t)SendEventToEventTarget(ev, HP(a[1]));
}
MAC(WaitNextEvent) {        /* (mask, EventRecord *, sleep ticks, mouse region): used to wait; Cocoa events are handled meanwhile */
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:a[2] / 60.0];
    do { @autoreleasepool {
        NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES];
        if (e) [NSApp sendEvent:e];
    } } while ([until timeIntervalSinceNow] > 0);
    if (a[1]) memset(P(a[1]), 0, 16);
    return 0;
}
/* the classic EventRecord {what, message, when, where, modifiers}, packed: keys carry (key code << 8) | character */
MAC(ConvertEventRefToEventRecord) {
    uint8_t *r = P(a[1]); EventRef ev = HP(a[0]); if (!r) return 0;
    memset(r, 0, 16);
    if (!ev || GetEventClass(ev) != kEventClassKeyboard) return 0;
    UInt32 k = GetEventKind(ev), code = 0, mods = 0; char ch = 0;
    if (k != kEventRawKeyDown && k != kEventRawKeyRepeat && k != kEventRawKeyUp) return 0;
    GetEventParameter(ev, kEventParamKeyMacCharCodes, typeChar, NULL, 1, NULL, &ch);
    GetEventParameter(ev, kEventParamKeyCode, typeUInt32, NULL, 4, NULL, &code);
    GetEventParameter(ev, kEventParamKeyModifiers, typeUInt32, NULL, 4, NULL, &mods);
    *(uint16_t *)r = k == kEventRawKeyDown ? keyDown : k == kEventRawKeyRepeat ? autoKey : keyUp;
    *(uint32_t *)(r + 2) = (code & 0xff) << 8 | (uint8_t)ch;
    *(uint32_t *)(r + 6) = (uint32_t)(GetEventTime(ev) * 60);
    *(uint16_t *)(r + 14) = (uint16_t)mods;
    return 1;
}
MAC(RunApplicationEventLoop) {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular]; [NSApp activateIgnoringOtherApps:YES];
    for (;;) {      /* an uncaught exception is reported and the loop goes on (see NSApplicationMain in cf.m) */
        @try { x_RunApplicationEventLoop(); return 0; }
        @catch (NSException *e) { fprintf(stderr, "m32: exception in the event loop: %s: %s (the app goes on)\n", e.name.UTF8String, e.reason.UTF8String); }
    }
}
MAC(QuitApplicationEventLoop) { x_QuitApplicationEventLoop(); return 0; }

/* event parameters: the types whose layout differs between the two views are converted */
MAC(GetEventParameter) {    /* (event, name, type, EventParamType *actualType, ByteCount size, ByteCount *actualSize, void *data) */
    EventRef ev = HP(a[0]); uint32_t type = a[2];
    uint8_t buf[256] = {0}; ByteCount got = 0; EventParamType at = 0;
    OSStatus r = GetEventParameter(ev, a[1], type, &at, sizeof buf, &got, buf);
    if (a[3]) *(uint32_t *)P(a[3]) = at;
    if (r) return (uint32_t)r;
    uint8_t out[256] = {0}; uint32_t n = (uint32_t)got;
    void *p; memcpy(&p, buf, 8);
    switch (type) {
    case typeWindowRef: case typeMenuRef: case typeControlRef: case typeEventRef: case 'etgt':
        *(uint32_t *)out = PH(p); n = 4; break;
    case typeCFStringRef: case typeCFTypeRef: case 'cntx':
        *(uint32_t *)out = H(p); n = 4; break;
    case typeHICommand: {    /* {attributes, commandID, {MenuRef, index}} */
        HICommand *hc = (HICommand *)buf; uint32_t *o = (uint32_t *)out;
        o[0] = hc->attributes; o[1] = hc->commandID; o[2] = PH(hc->menu.menuRef); *(uint16_t *)(o + 3) = hc->menu.menuItemIndex; n = 16; break; }
    case typeHIPoint: case typeHISize: { CGFloat *d = (CGFloat *)buf; ((float *)out)[0] = d[0]; ((float *)out)[1] = d[1]; n = 8; break; }
    case typeHIRect: { CGFloat *d = (CGFloat *)buf; for (int i = 0; i < 4; i++) ((float *)out)[i] = d[i]; n = 16; break; }
    default: memcpy(out, buf, n > sizeof out ? sizeof out : n); break;
    }
    if (a[6]) memcpy(P(a[6]), out, n < a[4] ? n : a[4]);
    if (a[5]) *(uint32_t *)P(a[5]) = n;
    return 0;
}
MAC(SetEventParameter) {    /* (event, name, type, ByteCount size, const void *data): handles go back to native values */
    EventRef ev = HP(a[0]); uint32_t type = a[2]; const void *d = P(a[4]);
    void *p;
    switch (type) {
    case typeWindowRef: p = (void *)(uintptr_t)*(uint32_t *)d; if (!win_of((uint32_t)(uintptr_t)p)) p = HP(*(uint32_t *)d); return (uint32_t)SetEventParameter(ev, a[1], type, sizeof p, &p);
    case typeMenuRef: case typeControlRef: case typeEventRef: p = HP(*(uint32_t *)d); return (uint32_t)SetEventParameter(ev, a[1], type, sizeof p, &p);
    case typeCFStringRef: case typeCFTypeRef: p = O(*(uint32_t *)d); return (uint32_t)SetEventParameter(ev, a[1], type, sizeof p, &p);
    default: return (uint32_t)SetEventParameter(ev, a[1], type, a[3], d);
    }
}

/* ---------------------------------------------------------------- menus (native Menu Manager) and nibs */
MAC(CreateNibReference)     { IBNibRef_ n = NULL; OSStatus r = x_CreateNibReference(O(a[0]), &n); if (a[1]) *(uint32_t *)P(a[1]) = PH(n); CT("nib: %d\n", (int)r); return (uint32_t)r; }
MAC(DisposeNibReference)    { x_DisposeNibReference(HP(a[0])); return 0; }
static void mirror_menubar(void);
MAC(SetMenuBarFromNib)      { OSStatus r = x_SetMenuBarFromNib(HP(a[0]), O(a[1])); CT("menu bar from nib: %d\n", (int)r); if (!r) mirror_menubar(); return (uint32_t)r; }
MAC(CreateWindowFromNib)    { if (a[2]) *(uint32_t *)P(a[2]) = 0; CT("window from nib not made: %s\n", [O(a[1]) UTF8String]); return (uint32_t)-1; }
MAC(GetMenuHandle)          { return PH(x_GetMenuHandle((SInt16)a[0])); }
MAC(CountMenuItems)         { return x_CountMenuItems(HP(a[0])); }
MAC(GetMenuID)              { return (uint32_t)(int32_t)x_GetMenuID(HP(a[0])); }
MAC(GetMenuItemHierarchicalMenu) { MenuRef m = NULL; OSStatus r = x_GetMenuItemHierarchicalMenu(HP(a[0]), (UInt16)a[1], &m); if (a[2]) *(uint32_t *)P(a[2]) = PH(m); return (uint32_t)r; }
MAC(SetMenuItemRefCon)      { return (uint32_t)x_SetMenuItemRefCon(HP(a[0]), (UInt16)a[1], a[2]); }
MAC(GetMenuItemRefCon)      { uintptr_t v = 0; OSStatus r = x_GetMenuItemRefCon(HP(a[0]), (UInt16)a[1], &v); if (a[2]) *(uint32_t *)P(a[2]) = (uint32_t)v; return (uint32_t)r; }
MAC(EnableMenuItem)         { x_EnableMenuItem(HP(a[0]), (UInt16)a[1]); return 0; }
MAC(DisableMenuItem)        { x_DisableMenuItem(HP(a[0]), (UInt16)a[1]); return 0; }
/* the "all items" forms are not in 64-bit HIToolbox: item by item */
MAC(EnableAllMenuItems)     { MenuRef m = HP(a[0]); for (UInt16 i = 1, n = x_CountMenuItems(m); i <= n; i++) x_EnableMenuItem(m, i); return 0; }
MAC(DisableAllMenuItems)    { MenuRef m = HP(a[0]); for (UInt16 i = 1, n = x_CountMenuItems(m); i <= n; i++) x_DisableMenuItem(m, i); return 0; }
MAC(CheckMenuItem)          { x_CheckMenuItem(HP(a[0]), (UInt16)a[1], a[2] & 0xff); return 0; }
MAC(SetMenuItemTextWithCFString) { return (uint32_t)x_SetMenuItemTextWithCFString(HP(a[0]), (UInt16)a[1], O(a[2])); }
MAC(AppendMenuItemTextWithCFString) { UInt16 i = 0; OSStatus r = x_AppendMenuItemTextWithCFString(HP(a[0]), O(a[1]), a[2], a[3], &i); if (a[4]) *(uint16_t *)P(a[4]) = i; return (uint32_t)r; }
MAC(DeleteMenuItems)        { return (uint32_t)x_DeleteMenuItems(HP(a[0]), (UInt16)a[1], a[2]); }
MAC(SetMenuItemCommandKey)  { return (uint32_t)x_SetMenuItemCommandKey(HP(a[0]), (UInt16)a[1], a[2] & 0xff, (UInt16)a[3]); }
MAC(SetMenuItemModifiers)   { return (uint32_t)x_SetMenuItemModifiers(HP(a[0]), (UInt16)a[1], (UInt8)a[2]); }
MAC(GetMBarHeight)          { NSScreen *s = NSScreen.screens.firstObject; return s ? (uint32_t)(s.frame.size.height - s.visibleFrame.size.height - s.visibleFrame.origin.y + s.frame.origin.y) : 24; }

/* ---------------------------------------------------------------- the menu bar
   64-bit HIToolbox keeps the program's menus (built from its nib) but does not show them: the visible menu bar is
   AppKit's. So each Carbon menu gets an NSMenu that is rebuilt from it whenever it opens (after the program's
   kEventMenuEnableItems handler has enabled, checked and renamed items), and choosing an item sends the Carbon
   command event the item would have sent: to the menu, then the focused window, then the application. */
@interface M32MenuMirror : NSObject <NSMenuDelegate> { @public MenuRef m; } @end
static void fill_mirror(NSMenu *nm, MenuRef m);
static void send_command(MenuRef m, UInt16 index, UInt32 cmd) {
    EventRef ev = NULL;
    CreateEvent(NULL, kEventClassCommand, kEventCommandProcess, GetCurrentEventTime(), 0, &ev);
    HICommand hc = {kHICommandFromMenu, cmd, {m, index}}; UInt32 mods = carbon_mods(NSApp.currentEvent.modifierFlags);
    SetEventParameter(ev, kEventParamDirectObject, typeHICommand, sizeof hc, &hc);
    SetEventParameter(ev, kEventParamKeyModifiers, typeUInt32, 4, &mods);
    CT("command '%.4s' from menu item %u\n", (char *)&(UInt32){CFSwapInt32HostToBig(cmd)}, index);
    OSStatus r = m ? SendEventToEventTarget(ev, x_GetMenuEventTarget(m)) : (OSStatus)eventNotHandledErr;
    if (r == eventNotHandledErr) { cwin *c = cwin_of_nswindow(NSApp.keyWindow); r = c ? m32_dispatch(c, ev) : SendEventToEventTarget(ev, GetApplicationEventTarget()); }
    ReleaseEvent(ev);
    if (r == eventNotHandledErr && cmd == kHICommandQuit) {        /* the standard handler would turn it into a quit */
        CreateEvent(NULL, kEventClassApplication, kEventAppQuit, GetCurrentEventTime(), 0, &ev);
        r = SendEventToEventTarget(ev, GetApplicationEventTarget()); ReleaseEvent(ev);
        if (r == eventNotHandledErr) [NSApp terminate:nil];
    }
}
@implementation M32MenuMirror
- (void)menuNeedsUpdate:(NSMenu *)nm {
    EventRef ev = NULL;                       /* the program enables and checks its items for this opening */
    CreateEvent(NULL, kEventClassMenu, kEventMenuEnableItems, GetCurrentEventTime(), 0, &ev);
    Boolean forKey = false; UInt32 ctx = kMenuContextMenuBar;
    SetEventParameter(ev, kEventParamDirectObject, typeMenuRef, sizeof m, &m);
    SetEventParameter(ev, kEventParamEnableMenuForKeyEvent, typeBoolean, 1, &forKey);
    SetEventParameter(ev, kEventParamMenuContext, typeUInt32, 4, &ctx);
    if (SendEventToEventTarget(ev, x_GetMenuEventTarget(m)) == eventNotHandledErr) SendEventToEventTarget(ev, GetApplicationEventTarget());
    ReleaseEvent(ev);
    fill_mirror(nm, m);
}
- (void)choose:(NSMenuItem *)it {
    UInt32 cmd = kHICommandQuit; if (it.tag) x_GetMenuItemCommandID(m, (UInt16)it.tag, &cmd);
    CT("menu item %ld '%s' chosen\n", (long)it.tag, it.title.UTF8String);
    send_command(it.tag ? m : NULL, (UInt16)it.tag, cmd);
}
@end
static NSMutableArray *g_mirrors;
static NSMenu *mirror_of(MenuRef m) {
    CFStringRef t = NULL; x_CopyMenuTitleAsCFString(m, &t);
    NSMenu *nm = [[NSMenu alloc] initWithTitle:t ? (__bridge NSString *)t : @""]; if (t) CFRelease(t);
    M32MenuMirror *d = [M32MenuMirror new]; d->m = m; nm.delegate = d; nm.autoenablesItems = NO;
    if (!g_mirrors) g_mirrors = [NSMutableArray new]; [g_mirrors addObject:d]; [d release];
    fill_mirror(nm, m);
    return nm;
}
static void fill_mirror(NSMenu *nm, MenuRef m) {
    [nm removeAllItems];
    M32MenuMirror *d = (M32MenuMirror *)nm.delegate;
    for (UInt16 i = 1, n = x_CountMenuItems(m); i <= n; i++) {
        UInt32 at = 0; x_GetMenuItemAttributes(m, i, &at);
        if (at & kMenuItemAttrSeparator) { [nm addItem:[NSMenuItem separatorItem]]; continue; }
        if (at & kMenuItemAttrHidden) continue;
        CFStringRef t = NULL; x_CopyMenuItemTextAsCFString(m, i, &t);
        UInt16 key = 0; x_GetMenuItemCommandKey(m, i, false, &key); UInt8 mods = 0; x_GetMenuItemModifiers(m, i, &mods);
        NSString *ke = key && key < 0x7f && key >= 0x20 ? [[NSString stringWithFormat:@"%c", (char)key] lowercaseString] : @"";
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:t ? (__bridge NSString *)t : @"" action:@selector(choose:) keyEquivalent:(mods & kMenuNoCommandModifier) ? @"" : ke];
        if (t) CFRelease(t);
        NSEventModifierFlags f = NSEventModifierFlagCommand;
        if (mods & kMenuShiftModifier) f |= NSEventModifierFlagShift; if (mods & kMenuOptionModifier) f |= NSEventModifierFlagOption; if (mods & kMenuControlModifier) f |= NSEventModifierFlagControl;
        it.keyEquivalentModifierMask = f; it.target = d; it.tag = i; it.enabled = x_IsMenuItemEnabled(m, i);
        UInt16 mark = 0; x_GetItemMark(m, i, &mark); it.state = mark ? NSControlStateValueOn : NSControlStateValueOff;
        MenuRef sub = NULL;
        if (!x_GetMenuItemHierarchicalMenu(m, i, &sub) && sub) { it.submenu = mirror_of(sub); it.action = NULL; }
        [nm addItem:it]; [it release];
    }
}
static void app_ready(void) {    /* a pure Carbon program never starts Cocoa itself: the menu bar and windows need it */
    if (NSApp) return;
    NSApplicationLoad(); [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
}
static void mirror_menubar(void) {
    app_ready();
    MenuRef root = x_AcquireRootMenu(); if (!root) return;
    NSMenu *bar = [[NSMenu alloc] initWithTitle:@"Main"];
    for (UInt16 i = 1, n = x_CountMenuItems(root); i <= n; i++) {
        MenuRef sub = NULL; if (x_GetMenuItemHierarchicalMenu(root, i, &sub) || !sub) continue;
        NSMenu *nm = mirror_of(sub);
        if (bar.numberOfItems == 0) {          /* the first menu is the application menu: it also gets Hide and Quit */
            [nm addItem:[NSMenuItem separatorItem]];
            [nm addItemWithTitle:@"Hide" action:@selector(hide:) keyEquivalent:@"h"].target = NSApp;
            NSMenuItem *q = [[NSMenuItem alloc] initWithTitle:@"Quit" action:@selector(choose:) keyEquivalent:@"q"]; q.target = nm.delegate; q.tag = 0; [nm addItem:q]; [q release];
        }
        NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:nm.title action:NULL keyEquivalent:@""]; top.submenu = nm; [bar addItem:top]; [top release];
        CT("menu '%s', %ld items\n", nm.title.UTF8String, (long)nm.numberOfItems);
    }
    NSApp.mainMenu = bar;
    CT("menu bar: %ld menus\n", (long)bar.numberOfItems);
}

/* ---------------------------------------------------------------- windows (Cocoa) */
static NSRect ns_content(const int16_t *r) {     /* a QuickDraw rectangle {top, left, bottom, right} in global coordinates */
    /* an empty or inverted rectangle (a program that sizes the window afterwards) becomes 1x1 at its top left */
    int w = r[3] - r[1], h = r[2] - r[0]; if (w < 1) w = 1; if (h < 1) h = 1;
    return NSMakeRect(r[1], screen_h() - r[0] - h, w, h);
}
/* show a window: also when the app is not (yet) frontmost, as a Carbon window was shown */
static void show(cwin *c) {
    [c->win orderFrontRegardless]; [c->win makeKeyWindow]; c->visible = 1; [NSApp activateIgnoringOtherApps:YES];
    CT("show window %#x: visible %d, frame %s, app hidden %d, active space %d, occlusion %#lx, level %ld, alpha %g\n", c->self, c->win.visible, NSStringFromRect(c->win.frame).UTF8String,
       NSApp.hidden, c->win.onActiveSpace, (unsigned long)c->win.occlusionState, (long)c->win.level, c->win.alphaValue);
}
MAC(CreateNewWindow) {      /* (class, attributes, const Rect *content, WindowRef *out) */
    app_ready();
    cwin *c = lo_alloc(sizeof *c, 1);
    c->magic = (uint32_t)WIN_MAGIC; c->self = A32(c); c->target[0] = (uint32_t)WIN_MAGIC + 1; c->target[1] = A32(c); c->wclass = a[0];
    NSWindowStyleMask st = NSWindowStyleMaskTitled;
    if (a[1] & kWindowCloseBoxAttribute) st |= NSWindowStyleMaskClosable;
    if (a[1] & kWindowCollapseBoxAttribute) st |= NSWindowStyleMaskMiniaturizable;
    if (a[1] & kWindowResizableAttribute) st |= NSWindowStyleMaskResizable;
    NSRect fr = ns_content(P(a[2]));
    NSWindow *w = [[NSWindow alloc] initWithContentRect:fr styleMask:st backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    M32CarbonView *v = [[M32CarbonView alloc] initWithFrame:NSMakeRect(0, 0, fr.size.width, fr.size.height)]; v->cw = c;
    w.contentView = v; [w makeFirstResponder:v];
    M32WinDelegate *d = [M32WinDelegate new]; d->cw = c; w.delegate = d;     /* kept for the window's life */
    c->win = w; c->view = v;
    make_backing(c, (int)fr.size.width, (int)fr.size.height);
    if (g_nwins < 256) g_wins[g_nwins++] = c;
    if (a[3]) *(uint32_t *)P(a[3]) = c->self;
    CT("window %#x %gx%g at %g,%g\n", c->self, fr.size.width, fr.size.height, fr.origin.x, fr.origin.y);
    return 0;
}
MAC(DisposeWindow)          { cwin *c = win_of(a[0]); if (c) { [c->win orderOut:nil]; c->visible = 0; } return 0; }
MAC(ShowWindow)             { cwin *c = win_of(a[0]); if (c) show(c); return 0; }
MAC(HideWindow)             { cwin *c = win_of(a[0]); if (c) { [c->win orderOut:nil]; c->visible = 0; } return 0; }
MAC(TransitionWindow)       { cwin *c = win_of(a[0]); if (!c) return 0; if (a[2] == kWindowShowTransitionAction) show(c); else if (a[2] == kWindowHideTransitionAction) { [c->win orderOut:nil]; c->visible = 0; } return 0; }
MAC(SelectWindow)           { cwin *c = win_of(a[0]); if (c) show(c); return 0; }
MAC(IsWindowVisible)        { cwin *c = win_of(a[0]); return c && (c->win.visible || pwin(a[0])); }
MAC(SetWRefCon)             { cwin *c = win_of(a[0]); if (c) c->refcon = a[1]; return 0; }
MAC(GetWRefCon)             { cwin *c = win_of(a[0]); return c ? c->refcon : 0; }
MAC(GetWindowClass)         { cwin *c = win_of(a[0]); if (a[1]) *(uint32_t *)P(a[1]) = c ? c->wclass : 0; return c ? 0 : (uint32_t)errInvalidWindowRef; }
MAC(ChangeWindowAttributes) { return 0; }
MAC(RepositionWindow)       { return 0; }
MAC(ValidWindowRect)        { return 0; }
MAC(InvalWindowRect)        { cwin *c = win_of(a[0]); const int16_t *r = P(a[1]); if (pwin(a[0])) { if (r) dirty_rect(c, r[1], r[0], r[3] - r[1], r[2] - r[0]); else dirty_rect(c, 0, 0, c->w, c->h); } else if (c) c->view.needsDisplay = YES; return 0; }
MAC(BeginUpdate)            { return 0; }
MAC(EndUpdate)              { return 0; }
MAC(SetPort)                { return 0; }
MAC(GetWindowPort)          { return a[0]; }
MAC(GetWindowFromPort)      { return a[0]; }
MAC(SetWindowTitleWithCFString) { cwin *c = win_of(a[0]); if (c) c->win.title = O(a[1]) ?: @""; return 0; }
MAC(SetWTitle)              { cwin *c = win_of(a[0]); const uint8_t *s = P(a[1]); if (c && s) c->win.title = [[[NSString alloc] initWithBytes:s + 1 length:s[0] encoding:NSMacOSRomanStringEncoding] autorelease] ?: @""; return 0; }
static cwin *cwin_of_nswindow(NSWindow *w) { for (int i = 0; i < g_nwins; i++) if (g_wins[i]->win == w) return g_wins[i]; return NULL; }
MAC(FrontWindow)            { for (NSWindow *w in [NSApp orderedWindows]) { cwin *c = cwin_of_nswindow(w); if (c && w.visible) return c->self; } return 0; }
MAC(GetFrontWindowOfClass)  { for (NSWindow *w in [NSApp orderedWindows]) { cwin *c = cwin_of_nswindow(w); if (c && c->wclass == a[0] && (!(a[1] & 0xff) || w.visible)) return c->self; } return 0; }
MAC(GetUserFocusWindow)     { cwin *c = cwin_of_nswindow(NSApp.keyWindow); return c ? c->self : 0; }
MAC(GetWindowBounds) {      /* (window, region, Rect *out) in global coordinates */
    cwin *c = win_of(a[0]); int16_t *r = P(a[2]); if (!c || !r) return (uint32_t)errInvalidWindowRef;
    if (pwin(a[0])) { r[0] = (int16_t)g_sy; r[1] = (int16_t)g_sx; r[2] = (int16_t)(g_sy + c->h); r[3] = (int16_t)(g_sx + c->w); return 0; }   /* the editor: where the host's view is */
    CGFloat sh = screen_h(); NSRect fr = c->win.frame, cr = [c->win contentRectForFrameRect:fr];
    NSRect use = a[1] == kWindowContentRgn || a[1] == kWindowGlobalPortRgn ? cr : fr;
    if (a[1] == kWindowTitleBarRgn) use = NSMakeRect(fr.origin.x, NSMaxY(cr), fr.size.width, NSMaxY(fr) - NSMaxY(cr));
    r[0] = (int16_t)(sh - NSMaxY(use)); r[1] = (int16_t)use.origin.x; r[2] = (int16_t)(sh - use.origin.y); r[3] = (int16_t)NSMaxX(use);
    return 0;
}
MAC(SetWindowBounds) {
    cwin *c = win_of(a[0]); int16_t *r = P(a[2]); if (!c || !r) return (uint32_t)errInvalidWindowRef;
    NSRect cr = ns_content(r);
    if (a[1] == kWindowContentRgn) [c->win setFrame:[c->win frameRectForContentRect:cr] display:YES]; else [c->win setFrame:cr display:YES];
    return 0;
}
MAC(MoveWindowStructure)    { cwin *c = win_of(a[0]); if (c) [c->win setFrameTopLeftPoint:NSMakePoint((int16_t)a[1], screen_h() - (int16_t)a[2])]; return 0; }
MAC(MoveWindow)             { cwin *c = win_of(a[0]); if (c) { NSRect cr = [c->win contentRectForFrameRect:c->win.frame]; cr.origin = NSMakePoint((int16_t)a[1], screen_h() - (int16_t)a[2] - cr.size.height); [c->win setFrame:[c->win frameRectForContentRect:cr] display:YES]; } return 0; }
MAC(SizeWindow)             { cwin *c = win_of(a[0]); if (pwin(a[0])) { pwin_resize((int16_t)a[1], (int16_t)a[2]); return 0; } if (c) { NSPoint tl = NSMakePoint(NSMinX(c->win.frame), NSMaxY(c->win.frame)); [c->win setContentSize:NSMakeSize((int16_t)a[1], (int16_t)a[2])]; [c->win setFrameTopLeftPoint:tl]; make_backing(c, (int16_t)a[1], (int16_t)a[2]); } return 0; }
MAC(GetPortBounds)          { cwin *c = win_of(a[0]); int16_t *r = P(a[1]); if (r) { r[0] = r[1] = 0; r[2] = c ? c->h : 0; r[3] = c ? c->w : 0; } return a[1]; }
/* the port's drawing context: the window's bitmap, origin at the bottom left like a Carbon port's CG context */
static cwin *cwin_of_ctx(CGContextRef g) { for (int i = 0; i < g_nwins; i++) if (g_wins[i]->ctx == g) return g_wins[i]; return NULL; }
MAC(QDBeginCGContext) {
    cwin *c = win_of(a[0]); if (!c) return (uint32_t)paramErr;
    CGContextSaveGState(c->ctx); CGContextTranslateCTM(c->ctx, 0, c->bh - c->h); CGContextClipToRect(c->ctx, CGRectMake(0, 0, c->w, c->h));
    *(uint32_t *)P(a[1]) = H(c->ctx); return 0;
}
MAC(QDEndCGContext)         { cwin *c = win_of(a[0]); CGContextRef g = a[1] ? O(*(uint32_t *)P(a[1])) : NULL; if (g) CGContextRestoreGState(g); if (c) c->view.needsDisplay = YES; if (c && c == g_pwin) g_dirty_present = 1; return 0; }
MAC(CGContextSynchronize)   { CGContextRef g = CGC(0); cwin *c = cwin_of_ctx(g); if (c && c == g_pwin) g_dirty_present = 1; if (c) c->view.needsDisplay = YES; else CGContextSynchronize(g); return 0; }
MAC(CGContextFlush)         { CGContextRef g = CGC(0); cwin *c = cwin_of_ctx(g); if (c && c == g_pwin) { g_dirty_present = 1; plug_present(0); } if (c) [c->view display]; else CGContextFlush(g); return 0; }
MAC(HIViewDrawCGImage) {    /* (context, const HIRect *, image): drawn upright in a flipped context */
    CGContextRef g = CGC(0); const float *r = P(a[1]); CGImageRef img = O(a[2]); if (!g || !r || !img) return (uint32_t)paramErr;
    CGContextSaveGState(g); CGContextTranslateCTM(g, r[0], r[1] + r[3]); CGContextScaleCTM(g, 1, -1);
    CGContextDrawImage(g, CGRectMake(0, 0, r[2], r[3]), img); CGContextRestoreGState(g); return 0;
}
/* the about box and other nib-made dialogs are not built: their views are absent */
MAC(HITextViewGetTXNObject) { return 0; }
MAC(TXNSetTypeAttributes)   { return (uint32_t)paramErr; }

/* ---------------------------------------------------------------- cursors, screen, alerts, files */
static uint32_t low_handle(uint32_t size) { uint32_t *h = lo_alloc(8, 1); h[0] = A32(lo_alloc(size, 1)); h[1] = size; return A32(h); }
MAC(InitCursor)             { [[NSCursor arrowCursor] set]; return 0; }
MAC(SetCursor)              { return 0; }
MAC(GetCursor)              { static uint32_t c[8]; uint32_t i = (int16_t)a[0] & 7; if (!c[i]) c[i] = low_handle(68); return c[i]; }
MAC(GetQDGlobalsArrow)      { if (a[0]) memset(P(a[0]), 0, 68); return a[0]; }
MAC(ObscureCursor)          { [NSCursor setHiddenUntilMouseMoves:YES]; return 0; }
MAC(GetQDGlobalsScreenBits) {   /* BitMap {baseAddr, rowBytes, bounds}: the main screen's size */
    uint8_t *b = P(a[0]); if (!b) return 0; memset(b, 0, 14);
    NSRect f = NSScreen.screens.count ? NSScreen.screens[0].frame : NSMakeRect(0, 0, 1920, 1080);
    int16_t *r = (int16_t *)(b + 6); r[2] = (int16_t)f.size.height; r[3] = (int16_t)f.size.width; return a[0];
}
MAC(ExitToShell)            { fflush(0); exit(0); }
MAC(CreateStandardAlert) {  /* (type, CFString error, CFString explanation, param, DialogRef *out) */
    NSAlert *al = [NSAlert new]; al.messageText = O(a[1]) ?: @""; if (a[2]) al.informativeText = O(a[2]);
    CT("alert: %s / %s\n", [O(a[1]) UTF8String], a[2] ? [O(a[2]) UTF8String] : "");
    al.alertStyle = a[0] == kAlertStopAlert ? NSAlertStyleCritical : NSAlertStyleWarning;
    if (a[4]) *(uint32_t *)P(a[4]) = H(al);
    return 0;
}
MAC(RunStandardAlert)       { NSAlert *al = O(a[0]); NSModalResponse r = al ? [al runModal] : NSAlertFirstButtonReturn; if (a[2]) *(int16_t *)P(a[2]) = r == NSAlertSecondButtonReturn ? 2 : 1; [al release]; return 0; }
MAC(FPShowHideFontPanel)    { NSFontPanel *p = [NSFontPanel sharedFontPanel]; if (p.visible) [p orderOut:nil]; else [p orderFront:nil]; return 0; }
MAC(FPIsFontPanelVisible)   { return [NSFontPanel sharedFontPanelExists] && [NSFontPanel sharedFontPanel].visible; }
MAC(SetFontInfoForSelection){ return 0; }
MAC(GetProcessBundleLocation) { CFURLRef u = CFBundleCopyBundleURL(CFBundleGetMainBundle()); Boolean ok = u && CFURLGetFSRef(u, P(a[1])); if (u) CFRelease(u); return ok ? 0 : (uint32_t)fnfErr; }
MAC(GetIconRefFromFile)     { if (a[1]) *(uint32_t *)P(a[1]) = 0; return (uint32_t)fnfErr; }
/* (ref, name length, name, which info, info, usage, IconRef *, SInt16 *label): no icon, as above (Growl, in
   Scrivener, asks for the app's own icon and goes on without one) */
MAC(GetIconRefFromFileInfo) { if (a[6]) *(uint32_t *)P(a[6]) = 0; if (a[7]) *(int16_t *)P(a[7]) = 0; return (uint32_t)fnfErr; }
MAC(ReleaseIconRef)     { return 0; }   /* GetIconRefFromFileInfo hands out none */

/* keyboard layouts, for naming a key code (ShortcutRecorder): the layout data reaches the program as a low copy
   (CFDataGetBytePtr), which UCKeyTranslate reads in place: a 'uchr' layout is offsets, the same in both views */
MAC(TISCopyCurrentKeyboardInputSource)                   { return H(TISCopyCurrentKeyboardInputSource()); }
MAC(TISCopyCurrentKeyboardLayoutInputSource)             { return H(TISCopyCurrentKeyboardLayoutInputSource()); }
MAC(TISCopyCurrentASCIICapableKeyboardLayoutInputSource) { return H(TISCopyCurrentASCIICapableKeyboardLayoutInputSource()); }
MAC(TISGetInputSourceProperty) {
    if (!a[0]) return 0;
    return H(TISGetInputSourceProperty((TISInputSourceRef)m32_o(a[0]), (CFStringRef)m32_o(a[1])));
}
MAC(LMGetKbdType) { return LMGetKbdType(); }
MAC(UCKeyTranslate) {   /* UniCharCount is 4 bytes here, 8 natively */
    UniCharCount n = 0;
    OSStatus r = UCKeyTranslate(P(a[0]), (UInt16)a[1], (UInt16)a[2], a[3], a[4], a[5], P(a[6]), a[7], &n, P(a[9]));
    if (a[8]) *(uint32_t *)P(a[8]) = (uint32_t)n;
    return (uint32_t)r;
}
MAC(FSNewAlias)             { if (a[2]) *(uint32_t *)P(a[2]) = 0; return (uint32_t)paramErr; }
MAC(FSResolveAlias)         { return (uint32_t)fnfErr; }
MAC(CloseComponent)         { return 0; }
/* QuickTime movies and the Sound Manager do not exist in 64-bit: the program is told sound files cannot be opened
   and that there is no sound channel, which programs of the time handled as "no sound" */
MAC(EnterMovies)            { return 0; }
MAC(ExitMovies)             { return 0; }
MAC(OpenMovieFile)          { if (a[1]) *(int16_t *)P(a[1]) = 0; return (uint32_t)fnfErr; }
MAC(CloseMovieFile)         { return 0; }
MAC(NewMovieFromFile)       { if (a[0]) *(uint32_t *)P(a[0]) = 0; return (uint32_t)fnfErr; }
MAC(DisposeMovie)           { return 0; }
MAC(DisposeMovieTrack)      { return 0; }
MAC(GetMovieIndTrackType)   { return 0; }
MAC(GetTrackDuration)       { return 0; }
MAC(PutMovieIntoTypedHandle){ return (uint32_t)paramErr; }
MAC(SndNewChannel)          { if (a[0]) *(uint32_t *)P(a[0]) = 0; return (uint32_t)notEnoughHardwareErr; }
MAC(SndDisposeChannel)      { return 0; }
MAC(SndDoImmediate)         { return (uint32_t)badChannel; }
MAC(SndPlay)                { return (uint32_t)badChannel; }
MAC(SndChannelStatus)       { return (uint32_t)badChannel; }
/* QuickTime graphics importers do not exist in 64-bit: images are not imported (tile graphics stay off) */
MAC(GetGraphicsImporterForFile) { if (a[1]) *(uint32_t *)P(a[1]) = 0; return (uint32_t)-2003; }   /* cantFindHandler */
MAC(GraphicsImportCreateCGImage) { return (uint32_t)-2003; }
MAC(GraphicsImportGetNaturalBounds) { return (uint32_t)-2003; }

/* ---------------------------------------------------------------- CoreGraphics */
MAC(CGColorSpaceCreateDeviceRGB)    { return H(CGColorSpaceCreateDeviceRGB()); }
MAC(CGColorSpaceRelease)            { if (a[0]) CGColorSpaceRelease(O(a[0])); return 0; }
MAC(CGBitmapContextCreate)          { return H(CGBitmapContextCreate(P(a[0]), a[1], a[2], a[3], a[4], O(a[5]), a[6])); }
MAC(CGBitmapContextGetBitsPerComponent) { return (uint32_t)CGBitmapContextGetBitsPerComponent(CGC(0)); }
MAC(CGBitmapContextGetBitsPerPixel) { return (uint32_t)CGBitmapContextGetBitsPerPixel(CGC(0)); }
MAC(CGBitmapContextGetBytesPerRow)  { return (uint32_t)CGBitmapContextGetBytesPerRow(CGC(0)); }
MAC(CGBitmapContextGetColorSpace)   { return H(CGBitmapContextGetColorSpace(CGC(0))); }
MAC(CGBitmapContextGetHeight)       { return (uint32_t)CGBitmapContextGetHeight(CGC(0)); }
MAC(CGBitmapContextGetWidth)        { return (uint32_t)CGBitmapContextGetWidth(CGC(0)); }
MAC(CGBitmapContextCreateImage)     { return H(CGBitmapContextCreateImage(CGC(0))); }
MAC(CGContextRelease)               { if (a[0] && !cwin_of_ctx(CGC(0))) CGContextRelease(CGC(0)); return 0; }
MAC(CGContextRetain)                { if (a[0]) CGContextRetain(CGC(0)); return a[0]; }
MAC(CGContextSaveGState)            { CGContextSaveGState(CGC(0)); return 0; }
MAC(CGContextRestoreGState)         { CGContextRestoreGState(CGC(0)); return 0; }
MAC(CGContextClipToRect)            { CGContextClipToRect(CGC(0), RECT(a, 1)); return 0; }
MAC(CGContextConcatCTM)             { CGContextConcatCTM(CGC(0), XFORM(a, 1)); return 0; }
MAC(CGContextTranslateCTM)          { CGContextTranslateCTM(CGC(0), FL(a, 1), FL(a, 2)); return 0; }
MAC(CGContextScaleCTM)              { CGContextScaleCTM(CGC(0), FL(a, 1), FL(a, 2)); return 0; }
MAC(CGContextFillRect)              { CGContextFillRect(CGC(0), RECT(a, 1)); return 0; }
MAC(CGContextStrokeRect)            { CGContextStrokeRect(CGC(0), RECT(a, 1)); return 0; }
MAC(CGContextStrokeRectWithWidth)   { CGContextStrokeRectWithWidth(CGC(0), RECT(a, 1), FL(a, 5)); return 0; }
MAC(CGContextClearRect)             { CGContextClearRect(CGC(0), RECT(a, 1)); return 0; }
MAC(CGContextSetRGBFillColor)       { CGContextSetRGBFillColor(CGC(0), FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4)); return 0; }
MAC(CGContextSetRGBStrokeColor)     { CGContextSetRGBStrokeColor(CGC(0), FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4)); return 0; }
MAC(CGContextSetLineWidth)          { CGContextSetLineWidth(CGC(0), FL(a, 1)); return 0; }
MAC(CGContextSetShouldAntialias)    { CGContextSetShouldAntialias(CGC(0), a[1] & 0xff); return 0; }
MAC(CGContextSetInterpolationQuality) { CGContextSetInterpolationQuality(CGC(0), (CGInterpolationQuality)a[1]); return 0; }
MAC(CGContextSetTextMatrix)         { CGContextSetTextMatrix(CGC(0), XFORM(a, 1)); return 0; }
MAC(CGContextSetCharacterSpacing)   { CGContextSetCharacterSpacing(CGC(0), FL(a, 1)); return 0; }
MAC(CGContextSetFont)               { CGContextSetFont(CGC(0), O(a[1])); return 0; }
MAC(CGContextSetFontSize)           { CGContextSetFontSize(CGC(0), FL(a, 1)); return 0; }
MAC(CGContextSetTextDrawingMode)    { CGContextSetTextDrawingMode(CGC(0), (CGTextDrawingMode)a[1]); return 0; }
MAC(CGContextSelectFont)            { CGContextSelectFont(CGC(0), S(1), FL(a, 2), (CGTextEncoding)a[3]); return 0; }
MAC(CGContextShowTextAtPoint)       { CGContextShowTextAtPoint(CGC(0), FL(a, 1), FL(a, 2), S(3), a[4]); return 0; }
MAC(CGContextShowGlyphsAtPoint)     { CGContextShowGlyphsAtPoint(CGC(0), FL(a, 1), FL(a, 2), P(a[3]), a[4]); return 0; }
MAC(CGContextDrawImage)             { CGContextDrawImage(CGC(0), RECT(a, 1), O(a[5])); return 0; }
MAC(CGDataProviderCreateWithData)   { return H(CGDataProviderCreateWithData(NULL, P(a[1]), a[2], NULL)); }   /* the program's release callback is not called */
MAC(CGDataProviderRelease)          { if (a[0]) CGDataProviderRelease(O(a[0])); return 0; }
MAC(CGFontCreateWithFontName)       { return H(CGFontCreateWithFontName(O(a[0]))); }
MAC(CGFontRelease)                  { if (a[0]) CGFontRelease(O(a[0])); return 0; }
MAC(CGImageCreate) {        /* (w, h, bpc, bpp, bpr, space, info, provider, const CGFloat *decode, interpolate, intent) */
    CGFloat dec[16]; const float *d32 = P(a[8]);
    if (d32) for (int i = 0; i < 16; i++) dec[i] = d32[i];
    return H(CGImageCreate(a[0], a[1], a[2], a[3], a[4], O(a[5]), a[6], O(a[7]), d32 ? dec : NULL, a[9] & 0xff, (CGColorRenderingIntent)a[10]));
}
MAC(CGImageGetWidth)                { return (uint32_t)CGImageGetWidth(O(a[0])); }
MAC(CGImageGetHeight)               { return (uint32_t)CGImageGetHeight(O(a[0])); }
MAC(CGImageRelease)                 { if (a[0]) CGImageRelease(O(a[0])); return 0; }
MAC(CGRectEqualToRect)              { return CGRectEqualToRect(RECT(a, 0), RECT(a, 4)); }
MAC(CGRectGetHeight)                { return ret_double(CGRectGetHeight(RECT(a, 0))); }
MAC(CGRectGetWidth)                 { return ret_double(CGRectGetWidth(RECT(a, 0))); }
MAC(CGRectGetMinX)                  { return ret_double(CGRectGetMinX(RECT(a, 0))); }
MAC(CGRectGetMinY)                  { return ret_double(CGRectGetMinY(RECT(a, 0))); }
MAC(CGRectGetMaxX)                  { return ret_double(CGRectGetMaxX(RECT(a, 0))); }
MAC(CGRectGetMaxY)                  { return ret_double(CGRectGetMaxY(RECT(a, 0))); }
MAC(CTFontCreateWithGraphicsFont) { /* (CGFont, size, const CGAffineTransform *, attributes) */
    CGAffineTransform t; const uint32_t *m = P(a[2]); if (m) t = XFORM(m, 0);
    return H(CTFontCreateWithGraphicsFont(O(a[0]), FL(a, 1), m ? &t : NULL, O(a[3])));
}
MAC(CTFontGetGlyphsForCharacters)   { return CTFontGetGlyphsForCharacters(O(a[0]), P(a[1]), P(a[2]), (int32_t)a[3]); }

/* ---------------------------------------------------------------- ATSUI, over CoreText
   ATSUI's font-ID functions still exist in 64-bit but now stop the process with a "file a report" notice (measured
   on macOS 26: ATSUFindFontFromName blocks in CFUserNotificationReceiveResponse). The subset programs used for
   simple text (find a font by name, style it, measure, draw) is made here with CoreText. A font ID is an index into
   a table of PostScript names; styles and layouts are small records in low memory. */
enum { kATSUInvalidFontErr_ = -8796, kATSUNotSetErr_ = -8775, kATSUNoFontNameErr_ = -8803 };
static CFStringRef g_fontname[512]; static int g_nfont;
typedef struct { uint32_t magic, font, size, bold, italic, impose; CGContextRef ctx; } astyle;      /* size: Fixed */
typedef struct { uint32_t magic, text, off, len, total, style; CGContextRef ctx; } alayout;
#define ASTYLE 0x41545331u
#define ALAYOUT 0x41544c31u
static astyle *st_of(uint32_t h) { astyle *s = P(h); return h && s->magic == ASTYLE ? s : NULL; }
static alayout *lay_of(uint32_t h) { alayout *l = P(h); return h && l->magic == ALAYOUT ? l : NULL; }
static CTFontRef style_font(const astyle *s) {
    double sz = s && s->size ? s->size / 65536.0 : 12.0;
    CFStringRef n = s && s->font && s->font <= (uint32_t)g_nfont ? g_fontname[s->font - 1] : CFSTR("Monaco");
    return CTFontCreateWithName(n, sz, NULL);
}
MAC(ATSUFindFontFromName) {   /* (name, length, name code, platform, script, language, ATSUFontID *) */
    CFStringRef want = CFStringCreateWithBytes(NULL, P(a[0]), a[1], kCFStringEncodingMacRoman, false);
    if (!want) return (uint32_t)kATSUInvalidFontErr_;
    CTFontRef f = CTFontCreateWithName(want, 12, NULL);
    CFStringRef ps = CTFontCopyPostScriptName(f), full = CTFontCopyFullName(f), fam = CTFontCopyFamilyName(f);
    int ok = CFStringCompare(ps, want, kCFCompareCaseInsensitive) == 0 || CFStringCompare(full, want, kCFCompareCaseInsensitive) == 0
          || CFStringCompare(fam, want, kCFCompareCaseInsensitive) == 0;     /* CoreText substitutes unknown names */
    uint32_t id = 0;
    if (ok) {
        for (int i = 0; i < g_nfont; i++) if (CFEqual(g_fontname[i], ps)) id = i + 1;
        if (!id && g_nfont < 512) { g_fontname[g_nfont++] = CFRetain(ps); id = g_nfont; }
    }
    CFRelease(ps); CFRelease(full); CFRelease(fam); CFRelease(f); CFRelease(want);
    if (a[6]) *(uint32_t *)P(a[6]) = id;
    CT("font %.*s -> %u\n", (int)a[1], (const char *)P(a[0]), id);
    return id ? 0 : (uint32_t)kATSUInvalidFontErr_;
}
MAC(ATSUGetIndFontName) {     /* (id, index, max, buffer, ByteCount *len, code *, platform *, script *, language *) */
    if (!a[0] || a[0] > (uint32_t)g_nfont) return (uint32_t)kATSUInvalidFontErr_;
    CTFontRef f = CTFontCreateWithName(g_fontname[a[0] - 1], 12, NULL);
    /* the index chooses a name the way the name codes do: 1 family, 4 full name, 6 PostScript name */
    CFStringRef n = a[1] == 1 ? CTFontCopyFamilyName(f) : a[1] == 4 ? CTFontCopyFullName(f) : CTFontCopyPostScriptName(f);
    uint32_t code = a[1] == 1 || a[1] == 4 ? a[1] : 6;
    char buf[256] = {0}; CFStringGetCString(n, buf, sizeof buf, kCFStringEncodingMacRoman); CFRelease(n); CFRelease(f);
    uint32_t len = (uint32_t)strlen(buf);
    if (a[3] && a[2]) memcpy(P(a[3]), buf, len < a[2] ? len : a[2]);
    if (a[4]) *(uint32_t *)P(a[4]) = len;
    if (a[5]) *(uint32_t *)P(a[5]) = code; if (a[6]) *(uint32_t *)P(a[6]) = 1; if (a[7]) *(uint32_t *)P(a[7]) = 0; if (a[8]) *(uint32_t *)P(a[8]) = 0;
    return 0;
}
MAC(ATSUCreateStyle)        { astyle *s = lo_alloc(sizeof *s, 1); s->magic = ASTYLE; s->size = 12 << 16; *(uint32_t *)P(a[0]) = A32(s); return 0; }
MAC(ATSUCreateTextLayout)   { alayout *l = lo_alloc(sizeof *l, 1); l->magic = ALAYOUT; *(uint32_t *)P(a[0]) = A32(l); return 0; }
MAC(ATSUDisposeStyle)       { astyle *s = st_of(a[0]); if (s) { s->magic = 0; lo_free(s); } return 0; }
MAC(ATSUDisposeTextLayout)  { alayout *l = lay_of(a[0]); if (l) { l->magic = 0; lo_free(l); } return 0; }
static void set_attr(astyle *s, alayout *l, uint32_t tag, const void *v) {
    switch (tag) {
    case kATSUFontTag: if (s) s->font = *(const uint32_t *)v; break;
    case kATSUSizeTag: if (s) s->size = *(const uint32_t *)v; break;
    case kATSUQDBoldfaceTag: if (s) s->bold = *(const uint8_t *)v; break;
    case kATSUQDItalicTag: if (s) s->italic = *(const uint8_t *)v; break;
    case kATSUImposeWidthTag: if (s) s->impose = *(const uint32_t *)v; break;
    case kATSUCGContextTag: { CGContextRef g = O(*(const uint32_t *)v); if (s) s->ctx = g; if (l) l->ctx = g; break; }
    default: break;
    }
}
static uint32_t atsu_attrs(int layout, const uint32_t *a) {
    astyle *s = layout ? NULL : st_of(a[0]); alayout *l = layout ? lay_of(a[0]) : NULL;
    if (!s && !l) return (uint32_t)paramErr;
    const uint32_t *tags = P(a[2]), *vals = P(a[4]);
    for (uint32_t i = 0; i < a[1] && i < 64; i++) set_attr(s, l, tags[i], P(vals[i]));
    return 0;
}
MAC(ATSUSetAttributes)      { return atsu_attrs(0, a); }
MAC(ATSUSetLayoutControls)  { return atsu_attrs(1, a); }
MAC(ATSUGetAttribute) {       /* (style, tag, size, value *, ByteCount *actual) */
    astyle *s = st_of(a[0]); if (!s) return (uint32_t)paramErr;
    uint32_t v = a[1] == kATSUFontTag ? s->font : a[1] == kATSUSizeTag ? s->size : a[1] == kATSUImposeWidthTag ? s->impose : a[1] == kATSUQDBoldfaceTag ? s->bold : s->italic;
    if (a[3]) memcpy(P(a[3]), &v, a[2] < 4 ? a[2] : 4);
    if (a[4]) *(uint32_t *)P(a[4]) = a[1] == kATSUQDBoldfaceTag || a[1] == kATSUQDItalicTag ? 1 : 4;
    return 0;
}
MAC(ATSUSetRunStyle)        { alayout *l = lay_of(a[0]); if (l) l->style = a[1]; return 0; }
MAC(ATSUSetTextPointerLocation) { alayout *l = lay_of(a[0]); if (l) { l->text = a[1]; l->off = a[2]; l->len = a[3]; l->total = a[4]; } return 0; }
static int layout_glyphs(alayout *l, uint32_t start, uint32_t n, CTFontRef f, CGGlyph *g) {
    if (!l->text || n > 4096) return 0;
    const UniChar *u = (const UniChar *)P(l->text) + l->off + start;
    CTFontGetGlyphsForCharacters(f, u, g, n);
    return 1;
}
MAC(ATSUGetUnjustifiedBounds) {   /* (layout, start, length, Fixed *before, *after, *ascent, *descent) */
    alayout *l = lay_of(a[0]); if (!l) return (uint32_t)paramErr;
    uint32_t start = a[1] == 0xffffffffu ? 0 : a[1], n = a[2] == 0xffffffffu ? l->len : a[2];
    CTFontRef f = style_font(st_of(l->style));
    CGGlyph g[4096]; CGSize adv[64]; double w = 0;
    if (n && layout_glyphs(l, start, n, f, g))
        for (uint32_t i = 0; i < n; i += 64) { uint32_t k = n - i < 64 ? n - i : 64; w += CTFontGetAdvancesForGlyphs(f, kCTFontOrientationHorizontal, g + i, adv, k); }
    int32_t v[4] = {0, (int32_t)(w * 65536), (int32_t)(CTFontGetAscent(f) * 65536), (int32_t)(CTFontGetDescent(f) * 65536)};
    for (int i = 0; i < 4; i++) if (a[3 + i]) *(int32_t *)P(a[3 + i]) = v[i];
    CFRelease(f); return 0;
}
MAC(ATSUDrawText) {           /* (layout, start, length, Fixed x, Fixed y) in the style's (or layout's) CG context */
    alayout *l = lay_of(a[0]); if (!l) return (uint32_t)paramErr;
    astyle *s = st_of(l->style); CGContextRef g = l->ctx ?: (s ? s->ctx : NULL);
    if (!g) return (uint32_t)kATSUNotSetErr_;
    uint32_t start = a[1] == 0xffffffffu ? 0 : a[1], n = a[2] == 0xffffffffu ? l->len : a[2];
    CTFontRef f = style_font(s); CGGlyph gl[4096];
    if (n && layout_glyphs(l, start, n, f, gl)) {
        CGFontRef cg = CTFontCopyGraphicsFont(f, NULL);
        CGContextSetFont(g, cg); CGContextSetFontSize(g, CTFontGetSize(f));
        CGContextShowGlyphsAtPoint(g, (int32_t)a[3] / 65536.0, (int32_t)a[4] / 65536.0, gl, n);
        CGFontRelease(cg);
    }
    CFRelease(f); return 0;
}

/* test switch (M32_SCRIPT "shot <file>"): the first window's own bitmap as a PNG, which is what the program drew even
   when the window is covered and AppKit has not shown it yet */
#include <ImageIO/ImageIO.h>
int m32_carbon_shot(const char *path) {
    for (int i = 0; i < g_nwins; i++) {
        cwin *c = g_wins[i]; if (!c->visible || !c->ctx) continue;
        CGImageRef all = CGBitmapContextCreateImage(c->ctx), img = CGImageCreateWithImageInRect(all, CGRectMake(0, 0, c->w, c->h));
        CFURLRef u = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), false);
        CGImageDestinationRef d = CGImageDestinationCreateWithURL(u, CFSTR("public.png"), 1, NULL);
        int ok = 0; if (d) { CGImageDestinationAddImage(d, img, NULL); ok = CGImageDestinationFinalize(d); CFRelease(d); }
        CFRelease(u); CGImageRelease(img); CGImageRelease(all);
        return ok;
    }
    return 0;
}
__attribute__((constructor)) static void carbon_trace_init(void) { g_ctrace = getenv("M32_TRACE") != NULL; }

#include "plugview.h"
