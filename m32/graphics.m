/* CoreGraphics paths and colours, ImageIO, CoreText lines, the CoreFoundation and Carbon odds and ends, the C++
   runtime's dynamic_cast, for rewritten 32-bit Mac programs: what plug-in editors (VSTGUI and the like) call on
   top of carbon.m and cf.m. In the 32-bit view CGFloat is a float and a CGPoint, CGSize or CGRect passed by value
   is that many floats on the stack; a CGAffineTransform comes back through a hidden pointer. */
#import <Cocoa/Cocoa.h>
#include <Carbon/Carbon.h>
#include <ImageIO/ImageIO.h>
#include <CoreText/CoreText.h>
#include <dlfcn.h>
#include <math.h>
#include "m32.h"

#define O(h) ((id)m32_o(h))
#define H(o) m32_h((void *)(o))
#define CF(h) ((CFTypeRef)m32_o(h))
#define CGC(i) ((CGContextRef)m32_o(a[i]))
static inline float FL(const uint32_t *a, int i) { float f; memcpy(&f, a + i, 4); return f; }
static uint64_t ret_float(float f) { return ret_double(f); }      /* x87, as the 32-bit ABI returns a float */
static uint32_t own(CFTypeRef o) { return o ? H(o) : 0; }   /* a created object: the program owns it and releases it (handles hold no reference) */

/* ---------------------------------------------------------------- paths */
MAC(CGWindowLevelForKey)       { return (uint32_t)CGWindowLevelForKey((CGWindowLevelKey)a[0]); }   /* an int32 level: the same keys and levels */
/* display fades, as around a full-screen switch: a token is a uint32 on both sides */
MAC(CGAcquireDisplayFadeReservation) { CGDisplayFadeReservationToken t = 0; CGError e = CGAcquireDisplayFadeReservation(FL(a, 0), &t); if (a[1]) *(uint32_t *)P(a[1]) = t; return (uint32_t)e; }
MAC(CGReleaseDisplayFadeReservation) { return (uint32_t)CGReleaseDisplayFadeReservation(a[0]); }
MAC(CGDisplayFade) { return (uint32_t)CGDisplayFade(a[0], FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4), FL(a, 5), FL(a, 6), a[7]); }
MAC(CGMainDisplayID)          { return CGMainDisplayID(); }
MAC(CGDisplayPixelsHigh)      { return (uint32_t)CGDisplayPixelsHigh(a[0]); }
MAC(CGContextBeginPath)        { CGContextBeginPath(CGC(0)); return 0; }
MAC(CGContextClosePath)        { CGContextClosePath(CGC(0)); return 0; }
MAC(CGContextMoveToPoint)      { CGContextMoveToPoint(CGC(0), FL(a, 1), FL(a, 2)); return 0; }
MAC(CGContextAddLineToPoint)   { CGContextAddLineToPoint(CGC(0), FL(a, 1), FL(a, 2)); return 0; }
MAC(CGContextAddArc)           { CGContextAddArc(CGC(0), FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4), FL(a, 5), (int)a[6]); return 0; }
MAC(CGContextAddArcToPoint)    { CGContextAddArcToPoint(CGC(0), FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4), FL(a, 5)); return 0; }
MAC(CGContextAddCurveToPoint)  { CGContextAddCurveToPoint(CGC(0), FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4), FL(a, 5), FL(a, 6)); return 0; }
MAC(CGContextAddQuadCurveToPoint) { CGContextAddQuadCurveToPoint(CGC(0), FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4)); return 0; }
MAC(CGContextAddRect)          { CGContextAddRect(CGC(0), CGRectMake(FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4))); return 0; }
MAC(CGContextAddEllipseInRect) { CGContextAddEllipseInRect(CGC(0), CGRectMake(FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4))); return 0; }
MAC(CGContextFillEllipseInRect) { CGContextFillEllipseInRect(CGC(0), CGRectMake(FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4))); return 0; }
MAC(CGContextStrokeEllipseInRect) { CGContextStrokeEllipseInRect(CGC(0), CGRectMake(FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4))); return 0; }
MAC(CGContextDrawPath)         { CGContextDrawPath(CGC(0), (CGPathDrawingMode)a[1]); return 0; }
MAC(CGContextFillPath)         { CGContextFillPath(CGC(0)); return 0; }
MAC(CGContextEOFillPath)       { CGContextEOFillPath(CGC(0)); return 0; }
MAC(CGContextStrokePath)       { CGContextStrokePath(CGC(0)); return 0; }
MAC(CGContextClip)             { CGContextClip(CGC(0)); return 0; }
static CGPoint *points(const float *p, uint32_t n) { CGPoint *q = malloc(sizeof *q * (n ? n : 1)); for (uint32_t i = 0; i < n; i++) q[i] = CGPointMake(p[2 * i], p[2 * i + 1]); return q; }
MAC(CGContextStrokeLineSegments) { CGPoint *q = points(P(a[1]), a[2]); CGContextStrokeLineSegments(CGC(0), q, a[2]); free(q); return 0; }
MAC(CGContextAddLines)         { CGPoint *q = points(P(a[1]), a[2]); CGContextAddLines(CGC(0), q, a[2]); free(q); return 0; }
MAC(CGContextSetLineDash) {    /* (context, phase, const CGFloat *lengths, count) */
    const float *l = P(a[2]); uint32_t n = a[3]; CGFloat *q = malloc(sizeof *q * (n ? n : 1)); for (uint32_t i = 0; i < n; i++) q[i] = l[i];
    CGContextSetLineDash(CGC(0), FL(a, 1), l ? q : NULL, l ? n : 0); free(q); return 0;
}
MAC(CGContextSetLineCap)       { CGContextSetLineCap(CGC(0), (CGLineCap)a[1]); return 0; }
MAC(CGContextSetLineJoin)      { CGContextSetLineJoin(CGC(0), (CGLineJoin)a[1]); return 0; }
MAC(CGContextSetAlpha)         { CGContextSetAlpha(CGC(0), FL(a, 1)); return 0; }
MAC(CGContextRotateCTM)        { CGContextRotateCTM(CGC(0), FL(a, 1)); return 0; }
MAC(CGContextSetBlendMode)     { CGContextSetBlendMode(CGC(0), (CGBlendMode)a[1]); return 0; }
MAC(CGContextSetTextPosition)  { CGContextSetTextPosition(CGC(0), FL(a, 1), FL(a, 2)); return 0; }
MAC(CGContextSetFillColorSpace)   { CGContextSetFillColorSpace(CGC(0), (CGColorSpaceRef)m32_o(a[1])); return 0; }
MAC(CGContextSetStrokeColorSpace) { CGContextSetStrokeColorSpace(CGC(0), (CGColorSpaceRef)m32_o(a[1])); return 0; }
static void colours(const float *c, CGFloat *q, int n) { for (int i = 0; i < n; i++) q[i] = c ? c[i] : 0; }
MAC(CGContextSetFillColor)     { CGFloat q[5]; colours(P(a[1]), q, 5); CGContextSetFillColor(CGC(0), q); return 0; }
MAC(CGContextSetStrokeColor)   { CGFloat q[5]; colours(P(a[1]), q, 5); CGContextSetStrokeColor(CGC(0), q); return 0; }
MAC(CGContextSetFillColorWithColor)   { CGContextSetFillColorWithColor(CGC(0), (CGColorRef)m32_o(a[1])); return 0; }
MAC(CGContextSetStrokeColorWithColor) { CGContextSetStrokeColorWithColor(CGC(0), (CGColorRef)m32_o(a[1])); return 0; }
MAC(CGContextSetGrayFillColor)   { CGContextSetGrayFillColor(CGC(0), FL(a, 1), FL(a, 2)); return 0; }
MAC(CGContextSetGrayStrokeColor) { CGContextSetGrayStrokeColor(CGC(0), FL(a, 1), FL(a, 2)); return 0; }
MAC(CGContextClipToRects)      { const float *r = P(a[1]); CGRect *q = malloc(sizeof *q * (a[2] ? a[2] : 1)); for (uint32_t i = 0; i < a[2]; i++) q[i] = CGRectMake(r[4 * i], r[4 * i + 1], r[4 * i + 2], r[4 * i + 3]); CGContextClipToRects(CGC(0), q, a[2]); free(q); return 0; }
MAC(CGContextClipToMask)       { CGContextClipToMask(CGC(0), CGRectMake(FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4)), (CGImageRef)m32_o(a[5])); return 0; }
static void put_xform(uint32_t p, CGAffineTransform t) { float *o = P(p); o[0] = t.a; o[1] = t.b; o[2] = t.c; o[3] = t.d; o[4] = t.tx; o[5] = t.ty; }
PE2_REG(mac, CGContextGetCTM, 4, 0, 0)      { put_xform(a[0], CGContextGetCTM(CGC(1))); return a[0]; }
PE2_REG(mac, CGContextGetTextMatrix, 4, 0, 0) { put_xform(a[0], CGContextGetTextMatrix(CGC(1))); return a[0]; }
PE2_REG(mac, CGAffineTransformMakeRotation, 4, 0, 0) { put_xform(a[0], CGAffineTransformMakeRotation(FL(a, 1))); return a[0]; }
PE2_REG(mac, CGAffineTransformMakeTranslation, 4, 0, 0) { put_xform(a[0], CGAffineTransformMakeTranslation(FL(a, 1), FL(a, 2))); return a[0]; }
PE2_REG(mac, CGAffineTransformMakeScale, 4, 0, 0) { put_xform(a[0], CGAffineTransformMakeScale(FL(a, 1), FL(a, 2))); return a[0]; }
MAC(CGRectGetMidX)             { return ret_float(FL(a, 0) + FL(a, 2) / 2); }
MAC(CGRectGetMidY)             { return ret_float(FL(a, 1) + FL(a, 3) / 2); }
MAC(CGRectContainsPoint)       { return CGRectContainsPoint(CGRectMake(FL(a, 0), FL(a, 1), FL(a, 2), FL(a, 3)), CGPointMake(FL(a, 4), FL(a, 5))); }
MAC(CGRectIsEmpty)             { return FL(a, 2) <= 0 || FL(a, 3) <= 0; }
MAC(cosf)                      { return ret_float(cosf(FL(a, 0))); }
MAC(sinf)                      { return ret_float(sinf(FL(a, 0))); }
MAC(tanf)                      { return ret_float(tanf(FL(a, 0))); }
MAC(sqrtf)                     { return ret_float(sqrtf(FL(a, 0))); }
MAC(fabsf)                     { return ret_float(fabsf(FL(a, 0))); }
MAC(floorf)                    { return ret_float(floorf(FL(a, 0))); }
MAC(ceilf)                     { return ret_float(ceilf(FL(a, 0))); }
MAC(roundf)                    { return ret_float(roundf(FL(a, 0))); }
MAC(logf)                      { return ret_float(logf(FL(a, 0))); }
MAC(log10f)                    { return ret_float(log10f(FL(a, 0))); }
MAC(expf)                      { return ret_float(expf(FL(a, 0))); }
MAC(atanf)                     { return ret_float(atanf(FL(a, 0))); }

/* ---------------------------------------------------------------- colours, bitmaps and images */
MAC(CGColorCreateGenericRGB)   { return own(CGColorCreateGenericRGB(FL(a, 0), FL(a, 1), FL(a, 2), FL(a, 3))); }
MAC(CGColorCreateGenericGray)  { return own(CGColorCreateGenericGray(FL(a, 0), FL(a, 1))); }
MAC(CGColorCreate)             { CGFloat q[5]; colours(P(a[1]), q, 5); return own(CGColorCreate((CGColorSpaceRef)m32_o(a[0]), q)); }
MAC(CGColorRelease)            { if (a[0]) CFRelease(CF(a[0])); return 0; }
MAC(CGColorSpaceCreateWithName) { return own(CGColorSpaceCreateWithName((CFStringRef)O(a[0]))); }
MAC(CGColorSpaceGetNumberOfComponents) { return (uint32_t)CGColorSpaceGetNumberOfComponents((CGColorSpaceRef)m32_o(a[0])); }
/* a ColorSync profile only ever named the generic RGB space here (CMOpenProfile with the system profile) */
MAC(CMOpenProfile)             { if (a[0]) *(uint32_t *)P(a[0]) = 0x434d5052; return 0; }
MAC(CMCloseProfile)            { return 0; }
MAC(CGColorSpaceCreateWithPlatformColorSpace) { return own(CGColorSpaceCreateWithName(kCGColorSpaceGenericRGB)); }
MAC(CGBitmapContextGetAlphaInfo) { return CGBitmapContextGetAlphaInfo(CGC(0)); }
MAC(CGBitmapContextGetData)    { void *d = CGBitmapContextGetData(CGC(0)); return (uint64_t)(uintptr_t)d < 0x100000000ull ? (uint32_t)(uintptr_t)d : 0; }   /* a program's own buffer (low memory) */
MAC(CGImageGetBitsPerComponent) { return (uint32_t)CGImageGetBitsPerComponent((CGImageRef)m32_o(a[0])); }
MAC(CGImageGetBitsPerPixel)    { return (uint32_t)CGImageGetBitsPerPixel((CGImageRef)m32_o(a[0])); }
MAC(CGImageGetBytesPerRow)     { return (uint32_t)CGImageGetBytesPerRow((CGImageRef)m32_o(a[0])); }
MAC(CGImageGetAlphaInfo)       { return CGImageGetAlphaInfo((CGImageRef)m32_o(a[0])); }
MAC(CGImageRetain)             { if (a[0]) CFRetain(CF(a[0])); return a[0]; }
MAC(CGImageCreateWithMaskingColors) { CGFloat q[8]; colours(P(a[1]), q, 6); return own(CGImageCreateWithMaskingColors((CGImageRef)m32_o(a[0]), q)); }
MAC(CGImageCreateWithImageInRect) { return own(CGImageCreateWithImageInRect((CGImageRef)m32_o(a[0]), CGRectMake(FL(a, 1), FL(a, 2), FL(a, 3), FL(a, 4)))); }
MAC(CGImageCreateCopy)         { return own(CGImageCreateCopy((CGImageRef)m32_o(a[0]))); }
MAC(CGImageCreateWithPNGDataProvider) { return own(CGImageCreateWithPNGDataProvider((CGDataProviderRef)m32_o(a[0]), NULL, a[2] & 0xff, (CGColorRenderingIntent)a[3])); }
MAC(CGImageCreateWithJPEGDataProvider) { return own(CGImageCreateWithJPEGDataProvider((CGDataProviderRef)m32_o(a[0]), NULL, a[2] & 0xff, (CGColorRenderingIntent)a[3])); }
/* a data provider that reads through the program's own callbacks {version, getBytes, skipForward, rewind, releaseInfo} */
typedef struct { uint32_t info, get, skip, rewind, release; } seqcb;
static size_t seq_get(void *i, void *buf, size_t n) {
    seqcb *s = i; uint8_t *lo = lo_alloc((uint32_t)n, 0); uint32_t args[3] = {s->info, A32(lo), (uint32_t)n};
    size_t got = (size_t)(uint32_t)m32_call(s->get, args, 3); if (got > n) got = n; memcpy(buf, lo, got); lo_free(lo); return got;
}
static off_t seq_skip(void *i, off_t n) { seqcb *s = i; if (!s->skip) return 0; uint32_t args[3] = {s->info, (uint32_t)n, (uint32_t)((uint64_t)n >> 32)}; return (off_t)(int64_t)m32_call(s->skip, args, 3); }
static void seq_rewind(void *i) { seqcb *s = i; if (s->rewind) { uint32_t args[1] = {s->info}; m32_call(s->rewind, args, 1); } }
static void seq_release(void *i) { seqcb *s = i; if (s->release) { uint32_t args[1] = {s->info}; m32_call(s->release, args, 1); } free(s); }
MAC(CGDataProviderCreateSequential) {
    const uint32_t *cb = P(a[1]); if (!cb) return 0;
    seqcb *s = calloc(1, sizeof *s); s->info = a[0]; s->get = cb[1]; s->skip = cb[2]; s->rewind = cb[3]; s->release = cb[4];
    CGDataProviderSequentialCallbacks n = {0, seq_get, seq_skip, seq_rewind, seq_release};
    return own(CGDataProviderCreateSequential(s, &n));
}

/* gradients: a CGFunction whose evaluate callback is the program's {version, evaluate, releaseInfo}; CGFloat is a
   float in its view, so each call goes through low float buffers */
typedef struct { uint32_t info, eval, release; size_t nin, nout; } fncb;
static void fn_eval(void *i, const CGFloat *in, CGFloat *out) {
    fncb *f = i; float *lo = lo_alloc((uint32_t)((f->nin + f->nout) * 4), 1);
    for (size_t k = 0; k < f->nin; k++) lo[k] = (float)in[k];
    uint32_t args[3] = {f->info, A32(lo), A32(lo + f->nin)}; m32_call(f->eval, args, 3);
    for (size_t k = 0; k < f->nout; k++) out[k] = lo[f->nin + k];
    lo_free(lo);
}
static void fn_release(void *i) { fncb *f = i; if (f->release) { uint32_t args[1] = {f->info}; m32_call(f->release, args, 1); } free(f); }
MAC(CGFunctionCreate) {   /* (info, domainDimension, domain, rangeDimension, range, callbacks) */
    const uint32_t *cb = P(a[5]); if (!cb || !cb[1]) return 0;
    fncb *f = calloc(1, sizeof *f); f->info = a[0]; f->eval = cb[1]; f->release = cb[2]; f->nin = a[1]; f->nout = a[3];
    CGFloat dom[16], rng[64]; const float *d = P(a[2]), *r = P(a[4]);
    if (f->nin > 8 || f->nout > 32) { free(f); return 0; }
    for (size_t k = 0; d && k < 2 * f->nin; k++) dom[k] = d[k];
    for (size_t k = 0; r && k < 2 * f->nout; k++) rng[k] = r[k];
    CGFunctionCallbacks n = {0, fn_eval, fn_release};
    return own(CGFunctionCreate(f, f->nin, d ? dom : NULL, f->nout, r ? rng : NULL, &n));
}
MAC(CGFunctionRelease)       { if (a[0]) CFRelease(CF(a[0])); return 0; }
MAC(CGShadingCreateAxial)    { return own(CGShadingCreateAxial((CGColorSpaceRef)m32_o(a[0]), CGPointMake(FL(a, 1), FL(a, 2)), CGPointMake(FL(a, 3), FL(a, 4)), (CGFunctionRef)m32_o(a[5]), a[6] & 0xff, a[7] & 0xff)); }
MAC(CGShadingCreateRadial)   { return own(CGShadingCreateRadial((CGColorSpaceRef)m32_o(a[0]), CGPointMake(FL(a, 1), FL(a, 2)), FL(a, 3), CGPointMake(FL(a, 4), FL(a, 5)), FL(a, 6), (CGFunctionRef)m32_o(a[7]), a[8] & 0xff, a[9] & 0xff)); }
MAC(CGShadingRelease)        { if (a[0]) CFRelease(CF(a[0])); return 0; }
MAC(CGContextDrawShading)    { CGContextDrawShading(CGC(0), (CGShadingRef)m32_o(a[1])); return 0; }

/* PDF documents, pages and their dictionaries; a page or dictionary handle is borrowed from its document */
MAC(CGPDFDocumentCreateWithProvider) { return own(CGPDFDocumentCreateWithProvider((CGDataProviderRef)m32_o(a[0]))); }
MAC(CGPDFDocumentRelease)    { if (a[0]) CFRelease(CF(a[0])); return 0; }
MAC(CGPDFDocumentGetNumberOfPages) { return (uint32_t)CGPDFDocumentGetNumberOfPages((CGPDFDocumentRef)m32_o(a[0])); }
MAC(CGPDFDocumentGetPage)    { CGPDFPageRef p = CGPDFDocumentGetPage((CGPDFDocumentRef)m32_o(a[0]), a[1]); return p ? H(p) : 0; }
MAC(CGPDFPageGetDictionary)  { CGPDFDictionaryRef d = CGPDFPageGetDictionary((CGPDFPageRef)m32_o(a[0])); return d ? H(d) : 0; }
MAC(CGPDFDictionaryGetDictionary) {
    CGPDFDictionaryRef d = NULL; bool ok = CGPDFDictionaryGetDictionary((CGPDFDictionaryRef)m32_o(a[0]), P(a[1]), &d);
    if (ok && a[2]) *(uint32_t *)P(a[2]) = d ? H(d) : 0; return ok;
}
MAC(CGPDFDictionaryGetNumber) {
    CGPDFReal v = 0; bool ok = CGPDFDictionaryGetNumber((CGPDFDictionaryRef)m32_o(a[0]), P(a[1]), &v);
    if (ok && a[2]) *(float *)P(a[2]) = (float)v; return ok;
}

/* a screen or window capture: gone from the macOS 15 SDK, so looked up at run time (nil where it is missing
   or screen recording is not allowed, as the call itself answers then) */
MAC(CGWindowListCreateImage) {
    static CGImageRef (*f)(CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption);
    if (!f) f = dlsym(RTLD_DEFAULT, "CGWindowListCreateImage"); if (!f) return 0;
    return own(f(CGRectMake(FL(a, 0), FL(a, 1), FL(a, 2), FL(a, 3)), a[4], a[5], a[6]));
}
MAC(CGDataProviderCreateWithURL) { return own(CGDataProviderCreateWithURL((CFURLRef)O(a[0]))); }
MAC(CGDataProviderCreateWithCFData) { return own(CGDataProviderCreateWithCFData((CFDataRef)O(a[0]))); }
MAC(CGImageSourceCreateWithURL)  { return own(CGImageSourceCreateWithURL((CFURLRef)O(a[0]), (CFDictionaryRef)O(a[1]))); }
MAC(CGImageSourceCreateWithData) { return own(CGImageSourceCreateWithData((CFDataRef)O(a[0]), (CFDictionaryRef)O(a[1]))); }
MAC(CGImageSourceCreateWithDataProvider) { return own(CGImageSourceCreateWithDataProvider((CGDataProviderRef)O(a[0]), (CFDictionaryRef)O(a[1]))); }
MAC(CGImageSourceCreateImageAtIndex) { return own(CGImageSourceCreateImageAtIndex((CGImageSourceRef)O(a[0]), a[1], (CFDictionaryRef)O(a[2]))); }
MAC(CGImageSourceCopyPropertiesAtIndex) { return own(CGImageSourceCopyPropertiesAtIndex((CGImageSourceRef)O(a[0]), a[1], (CFDictionaryRef)O(a[2]))); }
MAC(CGImageSourceGetCount)       { return (uint32_t)CGImageSourceGetCount((CGImageSourceRef)O(a[0])); }
MAC(UTTypeCopyPreferredTagWithClass) { return own(UTTypeCopyPreferredTagWithClass((CFStringRef)O(a[0]), (CFStringRef)O(a[1]))); }

/* ---------------------------------------------------------------- CoreText */
static CGAffineTransform *xform_in(uint32_t p, CGAffineTransform *t) { if (!p) return NULL; const float *m = P(p); *t = CGAffineTransformMake(m[0], m[1], m[2], m[3], m[4], m[5]); return t; }
MAC(CTFontCreateWithName)        { CGAffineTransform t; return own(CTFontCreateWithName((CFStringRef)O(a[0]), FL(a, 1), xform_in(a[2], &t))); }
MAC(CTFontCreateCopyWithSymbolicTraits) { CGAffineTransform t; return own(CTFontCreateCopyWithSymbolicTraits((CTFontRef)O(a[0]), FL(a, 1), xform_in(a[2], &t), a[3], a[4])); }
MAC(CTFontCreateCopyWithAttributes) { CGAffineTransform t; return own(CTFontCreateCopyWithAttributes((CTFontRef)O(a[0]), FL(a, 1), xform_in(a[2], &t), (CTFontDescriptorRef)O(a[3]))); }
MAC(CTFontGetAscent)             { return ret_float((float)CTFontGetAscent((CTFontRef)O(a[0]))); }
MAC(CTFontGetDescent)            { return ret_float((float)CTFontGetDescent((CTFontRef)O(a[0]))); }
MAC(CTFontGetLeading)            { return ret_float((float)CTFontGetLeading((CTFontRef)O(a[0]))); }
MAC(CTFontGetSize)               { return ret_float((float)CTFontGetSize((CTFontRef)O(a[0]))); }
MAC(CTLineCreateWithAttributedString) { return own(CTLineCreateWithAttributedString((CFAttributedStringRef)O(a[0]))); }
MAC(CTLineDraw)                  { CTLineDraw((CTLineRef)O(a[0]), CGC(1)); return 0; }
MAC(CTLineGetTypographicBounds) {  /* (line, CGFloat *ascent, *descent, *leading) -> double */
    CGFloat as = 0, de = 0, le = 0; double w = CTLineGetTypographicBounds((CTLineRef)O(a[0]), &as, &de, &le);
    if (a[1]) *(float *)P(a[1]) = (float)as; if (a[2]) *(float *)P(a[2]) = (float)de; if (a[3]) *(float *)P(a[3]) = (float)le;
    return ret_double(w);
}
PE2_REG(mac, CTLineGetImageBounds, 4, 0, 0) { CGRect r = CTLineGetImageBounds((CTLineRef)O(a[1]), CGC(2)); float *o = P(a[0]); o[0] = r.origin.x; o[1] = r.origin.y; o[2] = r.size.width; o[3] = r.size.height; return a[0]; }
PE2_REG(mac, CGContextGetClipBoundingBox, 4, 0, 0) { CGRect r = CGContextGetClipBoundingBox(CGC(1)); float *o = P(a[0]); o[0] = r.origin.x; o[1] = r.origin.y; o[2] = r.size.width; o[3] = r.size.height; return a[0]; }
MAC(CTLineGetStringIndexForPosition) { return (uint32_t)CTLineGetStringIndexForPosition((CTLineRef)O(a[0]), CGPointMake(FL(a, 1), FL(a, 2))); }
MAC(CTLineGetOffsetForStringIndex) { CGFloat s = 0; double x = CTLineGetOffsetForStringIndex((CTLineRef)O(a[0]), (CFIndex)(int32_t)a[1], &s); if (a[2]) *(float *)P(a[2]) = (float)s; return ret_float((float)x); }

/* ---------------------------------------------------------------- CoreFoundation */
MAC(CFAttributedStringCreate)    { return own(CFAttributedStringCreate(NULL, (CFStringRef)O(a[1]), (CFDictionaryRef)O(a[2]))); }
MAC(CFBundleCreate)              { return own(CFBundleCreate(NULL, (CFURLRef)O(a[1]))); }
MAC(CFBundleCopyResourceURL)     { return own(CFBundleCopyResourceURL((CFBundleRef)O(a[0]), (CFStringRef)O(a[1]), (CFStringRef)O(a[2]), (CFStringRef)O(a[3]))); }
MAC(CFBundleCopyResourcesDirectoryURL) { return own(CFBundleCopyResourcesDirectoryURL((CFBundleRef)O(a[0]))); }
MAC(CFBundleCopyBundleURL)       { return own(CFBundleCopyBundleURL((CFBundleRef)O(a[0]))); }
MAC(CFBundleGetBundleWithIdentifier) { CFBundleRef b = CFBundleGetBundleWithIdentifier((CFStringRef)O(a[0])); return b ? H(b) : 0; }
MAC(CFStringCreateMutable)       { return own(CFStringCreateMutable(NULL, (CFIndex)(int32_t)a[1])); }
MAC(CFStringCreateMutableCopy)   { return own(CFStringCreateMutableCopy(NULL, (CFIndex)(int32_t)a[1], (CFStringRef)O(a[2]))); }
MAC(CFStringAppend)              { CFStringAppend((CFMutableStringRef)O(a[0]), (CFStringRef)O(a[1])); return 0; }
MAC(CFStringAppendCString)       { CFStringAppendCString((CFMutableStringRef)O(a[0]), P(a[1]), a[2]); return 0; }
MAC(CFURLCreateFromFileSystemRepresentation) { return own(CFURLCreateFromFileSystemRepresentation(NULL, P(a[1]), (CFIndex)(int32_t)a[2], a[3] & 0xff)); }
MAC(CFURLCreateWithBytes)        { return own(CFURLCreateWithBytes(NULL, P(a[1]), (CFIndex)(int32_t)a[2], a[3], (CFURLRef)O(a[4]))); }
MAC(CFURLCreateWithFileSystemPath) { return own(CFURLCreateWithFileSystemPath(NULL, (CFStringRef)O(a[1]), (CFURLPathStyle)a[2], a[3] & 0xff)); }
MAC(CFURLCopyFileSystemPath)     { return own(CFURLCopyFileSystemPath((CFURLRef)O(a[0]), (CFURLPathStyle)a[1])); }
/* CFStringCreateWithFormat(alloc, options, format, ...): printf conversions from the 32-bit stack, %@ as the
   object's description */
int m32_format(char *out, size_t cap, const char *fmt, const uint32_t *a);
MAC(CFStringCreateWithFormat) {
    CFStringRef f = (CFStringRef)O(a[2]); if (!f) return 0;
    char fmt[4096]; if (!CFStringGetCString(f, fmt, sizeof fmt, kCFStringEncodingUTF8)) return 0;
    NSMutableString *out = [NSMutableString string]; const uint32_t *arg = a + 3; const char *p = fmt;
    while (*p) {
        const char *pc = strchr(p, '%'); if (!pc) { [out appendString:[NSString stringWithUTF8String:p] ?: @""]; break; }
        if (pc > p) [out appendString:[[[NSString alloc] initWithBytes:p length:pc - p encoding:NSUTF8StringEncoding] autorelease] ?: @""];
        const char *q = pc + 1; while (*q && strchr("-+ #0123456789.*", *q)) q++;
        int ll = 0; while (*q && strchr("hlqLjzt", *q)) { if (*q == 'l' || *q == 'q' || *q == 'L') ll++; q++; }
        if (!*q) break;
        if (*q == '%') { [out appendString:@"%"]; p = q + 1; continue; }
        if (*q == '@') { id o = O(*arg++); [out appendString:o ? [o description] : @"(null)"]; p = q + 1; continue; }
        char spec[64]; size_t n = (size_t)(q - pc + 1) < sizeof spec - 1 ? (size_t)(q - pc + 1) : sizeof spec - 1; memcpy(spec, pc, n); spec[n] = 0;
        char buf[512]; m32_format(buf, sizeof buf, spec, arg);
        [out appendString:[NSString stringWithUTF8String:buf] ?: @""];
        arg += strchr("eEfFgGaA", *q) || ll >= 2 ? 2 : 1;
        p = q + 1;
    }
    return H((CFStringRef)CFBridgingRetain([out copy]));
}

/* ---------------------------------------------------------------- QuickDraw and Carbon odds and ends */
MAC(CopyCStringToPascal)       { const char *s = P(a[0]); uint8_t *d = P(a[1]); size_t n = s ? strlen(s) : 0; if (n > 255) n = 255; if (d) { memmove(d + 1, s, n); d[0] = (uint8_t)n; } return 0; }
MAC(CopyPascalStringToC)       { const uint8_t *s = P(a[0]); char *d = P(a[1]); if (s && d) { uint8_t n = s[0]; memmove(d, s + 1, n); d[n] = 0; } return 0; }
MAC(GetFNum)                   { if (a[1]) *(int16_t *)P(a[1]) = 0; return 0; }   /* the system font */
MAC(UniqueID)                  { static int16_t n = 1000; return (uint32_t)(uint16_t)n++; }
MAC(SetThemeCursor)            { return 0; }   /* the host shows its own pointer over the editor */
MAC(QDSwapPort)                { if (a[1]) *(uint32_t *)P(a[1]) = a[0]; return 1; }
MAC(SyncCGContextOriginWithPort) { return 0; }
MAC(GetPortBitMapForCopyBits)  { static uint32_t bm[4]; return A32(bm); }
/* regions: a Handle to {rgnSize, rgnBBox}; rectangles only */
enum { kQDRegionToRectsMsgInit = 1, kQDRegionToRectsMsgParse = 2, kQDRegionToRectsMsgTerminate = 3 };   /* QuickdrawAPI.h, not in the current SDK */
MAC(NewRgn)                    { uint32_t *h = lo_alloc(8, 1); int16_t *r = lo_alloc(16, 1); r[0] = 10; h[0] = A32(r); return A32(h); }
MAC(DisposeRgn)                { uint32_t *h = P(a[0]); if (h) { lo_free(P(h[0])); lo_free(h); } return 0; }
MAC(SetRectRgn)                { uint32_t *h = P(a[0]); if (h) { int16_t *r = P(h[0]); r[1] = (int16_t)a[2]; r[2] = (int16_t)a[1]; r[3] = (int16_t)a[4]; r[4] = (int16_t)a[3]; } return 0; }
MAC(RectRgn)                   { uint32_t *h = P(a[0]); const int16_t *s = P(a[1]); if (h && s) { int16_t *r = P(h[0]); memcpy(r + 1, s, 8); } return 0; }
MAC(GetRegionBounds)           { uint32_t *h = P(a[0]); if (h && a[1]) memcpy(P(a[1]), (int16_t *)P(h[0]) + 1, 8); return a[1]; }
MAC(NewRegionToRectsUPP)       { return a[0]; }
MAC(DisposeRegionToRectsUPP)   { return 0; }
MAC(QDRegionToRects) {         /* (region, direction, upp(message, region, const Rect *, refcon), refcon) */
    uint32_t *h = P(a[0]); if (!h || !a[2]) return (uint32_t)paramErr;
    int16_t *box = (int16_t *)P(h[0]) + 1; uint32_t r = A32(box);
    uint32_t m1[4] = {kQDRegionToRectsMsgInit, a[0], r, a[3]}; m32_call(a[2], m1, 4);
    if (box[2] > box[0] && box[3] > box[1]) { uint32_t m2[4] = {kQDRegionToRectsMsgParse, a[0], r, a[3]}; m32_call(a[2], m2, 4); }
    uint32_t m3[4] = {kQDRegionToRectsMsgTerminate, a[0], r, a[3]}; m32_call(a[2], m3, 4);
    return 0;
}
/* keyboard layouts: not given; plug-ins then take the key's character as it came */
MAC(KLGetCurrentKeyboardLayout) { return (uint32_t)paramErr; }
MAC(KLGetKeyboardLayoutProperty) { return (uint32_t)paramErr; }
MAC(KeyTranslate)              { return a[1] & 0xff; }
/* drag and drop onto an editor is not passed through */
MAC(PasteboardGetItemCount)    { if (a[1]) *(uint32_t *)P(a[1]) = 0; return 0; }
MAC(PasteboardGetItemIdentifier) { return (uint32_t)paramErr; }
MAC(PasteboardCopyItemFlavors) { return (uint32_t)paramErr; }
MAC(PasteboardCopyItemFlavorData) { return (uint32_t)paramErr; }
MAC(PasteboardGetItemFlavorFlags) { return (uint32_t)paramErr; }

/* the 32-bit Dl_info {fname, fbase, sname, saddr}: an address in the plug-in names the helper, which sits in the
   converted bundle's Contents/Helpers, so a plug-in that finds its bundle three folders up finds the right one */
MAC(dladdr) {
    uint32_t *o = P(a[1]); if (!o) return 0;
    static uint32_t name; if (!name) { char p[2048]; uint32_t n = sizeof p; extern int _NSGetExecutablePath(char *, uint32_t *); if (_NSGetExecutablePath(p, &n)) return 0; char rp[2048]; if (realpath(p, rp)) strcpy(p, rp);   /* the shim starts it as .../MacOS/../Helpers/X-host */
        char *lo = lo_alloc((uint32_t)strlen(p) + 1, 0); strcpy(lo, p); name = A32(lo); }
    uint32_t base = 0; for (const m32_mod *const *mp = m32_modules; *mp; mp++) if ((*mp)->header && (*mp)->header <= a[0] && (!base || (*mp)->header > base)) base = (uint32_t)(*mp)->header;
    o[0] = name; o[1] = base; o[2] = 0; o[3] = 0; return 1;
}

/* ---------------------------------------------------------------- C++ runtime */
MAC(__cxa_atexit)              { return 0; }      /* static destructors of a plug-in that lives until the process ends */
/* __dynamic_cast(const void *obj, const __class_type_info *src, const __class_type_info *dst, ptrdiff_t hint), the
   Itanium C++ ABI's, over the program's own type_info objects (their vtables are the runtime's data, core.c) */
uint32_t m32_data(const char *name, uint32_t size);
static int ti_kind(uint32_t ti) {        /* 0 class, 1 single inheritance, 2 multiple/virtual */
    static uint32_t si, vmi; if (!si) { si = m32_data("__ZTVN10__cxxabiv120__si_class_type_infoE", 256); vmi = m32_data("__ZTVN10__cxxabiv121__vmi_class_type_infoE", 256); }
    uint32_t vp = *(uint32_t *)P(ti);
    return vp - 8 == si || vp == si ? 1 : vp - 8 == vmi || vp == vmi ? 2 : 0;
}
static int ti_same(uint32_t x, uint32_t y) { if (x == y) return 1; const char *a = P(((uint32_t *)P(x))[1]), *b = P(((uint32_t *)P(y))[1]); if (*a == '*') a++; if (*b == '*') b++; return !strcmp(a, b); }
static int find_base(uint32_t type, uint32_t obj, uint32_t dst, uint32_t *out) {
    if (ti_same(type, dst)) { *out = obj; return 1; }
    int k = ti_kind(type); uint32_t *t = P(type);
    if (k == 1) return find_base(t[2], obj, dst, out);
    if (k == 2) {                         /* {vptr, name, flags, count, {base, offset_flags}...} */
        for (uint32_t i = 0; i < t[3]; i++) {
            uint32_t base = t[4 + 2 * i]; int32_t of = (int32_t)t[5 + 2 * i];
            if (!(of & 2)) continue;          /* public bases only */
            int32_t off = of >> 8;
            if (of & 1) { uint32_t vt = *(uint32_t *)P(obj); off = *(int32_t *)P(vt + off); }
            if (find_base(base, obj + off, dst, out)) return 1;
        }
    }
    return 0;
}
MAC(__dynamic_cast) {
    uint32_t obj = a[0]; if (!obj) return 0;
    uint32_t vt = *(uint32_t *)P(obj); int32_t top = *(int32_t *)P(vt - 8); uint32_t whole = obj + top, wtype = *(uint32_t *)P(vt - 4);
    uint32_t r = 0; return find_base(wtype, whole, a[2], &r) ? r : 0;
}

/* libc++'s std::string (i386 layout: byte 0 holds size << 1 for a short string of up to 10 characters at byte 1;
   a long one is {capacity | 1, size, data}), for plug-ins built against libc++ rather than libstdc++ */
static int ls_long(const uint8_t *s) { return s[0] & 1; }
static char *ls_data(uint8_t *s) { return ls_long(s) ? P(((uint32_t *)s)[2]) : (char *)s + 1; }
static uint32_t ls_size(const uint8_t *s) { return ls_long(s) ? ((const uint32_t *)s)[1] : s[0] >> 1; }
static void ls_set_size(uint8_t *s, uint32_t n) { if (ls_long(s)) ((uint32_t *)s)[1] = n; else s[0] = (uint8_t)(n << 1); ls_data(s)[n] = 0; }
MAC(_ZNSt3__112basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEE6assignEPKc) {
    uint8_t *s = P(a[0]); const char *src = P(a[1]); uint32_t n = (uint32_t)strlen(src);
    if (ls_long(s) && (((uint32_t *)s)[0] & ~1u) > n) { memmove(ls_data(s), src, n); ls_set_size(s, n); return a[0]; }
    if (!ls_long(s) && n <= 10) { memmove(s + 1, src, n); ls_set_size(s, n); return a[0]; }
    uint32_t cap = (n + 16) & ~15u; char *d = lo_alloc(cap, 0); memcpy(d, src, n);
    if (ls_long(s)) lo_free(ls_data(s));
    uint32_t *w = (uint32_t *)s; w[0] = cap | 1; w[2] = A32(d); ls_set_size(s, n); return a[0];
}
MAC(_ZNSt3__112basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEE5eraseEmm) {
    uint8_t *s = P(a[0]); uint32_t size = ls_size(s), pos = a[1], n = a[2];
    if (pos > size) return a[0]; if (n > size - pos) n = size - pos;
    char *d = ls_data(s); memmove(d + pos, d + pos + n, size - pos - n); ls_set_size(s, size - n); return a[0];
}

/* ---------------------------------------------------------------- AppKit geometry and simple drawing
   NSRect/NSPoint/NSSize by value are 4/2/2 floats on the stack. An NSRect result goes through a hidden pointer
   (a[0], popped by the callee); an NSPoint, NSSize or NSRange result comes back in edx:eax. */
static inline NSRect NR(const uint32_t *a, int i) { return NSMakeRect(FL(a, i), FL(a, i + 1), FL(a, i + 2), FL(a, i + 3)); }
static inline NSPoint NPT(const uint32_t *a, int i) { return NSMakePoint(FL(a, i), FL(a, i + 1)); }
static inline NSSize NSZ(const uint32_t *a, int i) { return NSMakeSize(FL(a, i), FL(a, i + 1)); }
static void put_rect(uint32_t p, NSRect r) { float *f = P(p); if (f) { f[0] = r.origin.x; f[1] = r.origin.y; f[2] = r.size.width; f[3] = r.size.height; } }
static uint64_t ret_pair(float x, float y) { uint32_t u, v; memcpy(&u, &x, 4); memcpy(&v, &y, 4); return u | (uint64_t)v << 32; }
static uint64_t ret_range(NSRange r) { return (uint32_t)r.location | (uint64_t)(uint32_t)r.length << 32; }

MAC(NSEqualRects)       { return NSEqualRects(NR(a, 0), NR(a, 4)); }
MAC(NSEqualPoints)      { return NSEqualPoints(NPT(a, 0), NPT(a, 2)); }
MAC(NSEqualSizes)       { return NSEqualSizes(NSZ(a, 0), NSZ(a, 2)); }
MAC(NSContainsRect)     { return NSContainsRect(NR(a, 0), NR(a, 4)); }
MAC(NSIntersectsRect)   { return NSIntersectsRect(NR(a, 0), NR(a, 4)); }
MAC(NSPointInRect)      { return NSPointInRect(NPT(a, 0), NR(a, 2)); }
MAC(NSMouseInRect)      { return NSMouseInRect(NPT(a, 0), NR(a, 2), a[6] & 0xff); }
PE2_REG(mac, NSIntersectionRect, 4, 0, 0) { put_rect(a[0], NSIntersectionRect(NR(a, 1), NR(a, 5))); return a[0]; }
PE2_REG(mac, NSUnionRect, 4, 0, 0)        { put_rect(a[0], NSUnionRect(NR(a, 1), NR(a, 5))); return a[0]; }
PE2_REG(mac, NSInsetRect, 4, 0, 0)        { put_rect(a[0], NSInsetRect(NR(a, 1), FL(a, 5), FL(a, 6))); return a[0]; }
PE2_REG(mac, NSOffsetRect, 4, 0, 0)       { put_rect(a[0], NSOffsetRect(NR(a, 1), FL(a, 5), FL(a, 6))); return a[0]; }
PE2_REG(mac, NSIntegralRect, 4, 0, 0)     { put_rect(a[0], NSIntegralRect(NR(a, 1))); return a[0]; }
PE2_REG(mac, NSRectFromString, 4, 0, 0)   { put_rect(a[0], NSRectFromString(O(a[1]))); return a[0]; }
MAC(NSDivideRect) {         /* (rect, NSRect *slice, NSRect *remainder, amount, edge) */
    NSRect s, r; NSDivideRect(NR(a, 0), &s, &r, FL(a, 6), (NSRectEdge)a[7]);
    put_rect(a[4], s); put_rect(a[5], r); return 0;
}
MAC(NSPointFromString)  { NSPoint p = NSPointFromString(O(a[0])); return ret_pair(p.x, p.y); }
MAC(NSSizeFromString)   { NSSize s = NSSizeFromString(O(a[0])); return ret_pair(s.width, s.height); }
MAC(NSStringFromRect)   { return H(NSStringFromRect(NR(a, 0))); }
MAC(NSIntersectionRange) { return ret_range(NSIntersectionRange(NSMakeRange(a[0], a[1]), NSMakeRange(a[2], a[3]))); }
MAC(NSUnionRange)       { return ret_range(NSUnionRange(NSMakeRange(a[0], a[1]), NSMakeRange(a[2], a[3]))); }
MAC(NSRectFill)         { NSRectFill(NR(a, 0)); return 0; }
MAC(NSRectFillUsingOperation) { NSRectFillUsingOperation(NR(a, 0), (NSCompositingOperation)a[4]); return 0; }
MAC(NSFrameRect)        { NSFrameRect(NR(a, 0)); return 0; }
MAC(NSFrameRectWithWidth) { NSFrameRectWithWidth(NR(a, 0), FL(a, 4)); return 0; }
PE2_REG(mac, NSDrawTiledRects, 4, 0, 0) {   /* (NSRect *result, bounds, clip, const NSRectEdge *sides, const CGFloat *grays, count) */
    uint32_t n = a[11]; const int32_t *s32 = P(a[9]); const float *g32 = P(a[10]);
    if (n > 64 || (n && (!s32 || !g32))) { put_rect(a[0], NR(a, 1)); return a[0]; }
    NSRectEdge sides[64]; CGFloat grays[64];
    for (uint32_t i = 0; i < n; i++) sides[i] = (NSRectEdge)s32[i], grays[i] = g32[i];
    put_rect(a[0], NSDrawTiledRects(NR(a, 1), NR(a, 5), sides, grays, n)); return a[0];
}
MAC(NSDrawThreePartImage) { /* (frame, start, fill, end, vertical, op, alpha, flipped) */
    NSDrawThreePartImage(NR(a, 0), O(a[4]), O(a[5]), O(a[6]), a[7] & 0xff, (NSCompositingOperation)a[8], FL(a, 9), a[10] & 0xff);
    return 0;
}
