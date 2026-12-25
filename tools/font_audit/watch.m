// Notes every (font, text) CoreText is asked to set, once each: FONTWATCH=<file>.
#import <Foundation/Foundation.h>
#import <CoreText/CoreText.h>
static NSMutableSet *seen; static FILE *out; static NSLock *lock;
__attribute__((constructor)) static void start(void) {
    const char *p = getenv("FONTWATCH"); if (!p) return;
    out = fopen(p, "a"); seen = [NSMutableSet new]; lock = [NSLock new];
}
static void note(CFAttributedStringRef cf, const char *how) {
    if (!out || !cf) return;
    NSAttributedString *s = (__bridge NSAttributedString *)cf;
    [s enumerateAttribute:(id)kCTFontAttributeName inRange:NSMakeRange(0, s.length) options:0 usingBlock:^(id v, NSRange r, BOOL *stop) {
        NSString *name = v ? CFBridgingRelease(CTFontCopyPostScriptName((__bridge CTFontRef)v)) : @"(none)";
        double size = v ? CTFontGetSize((__bridge CTFontRef)v) : 0;
        NSString *t = [[s.string substringWithRange:r] stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"];
        if (t.length > 90) t = [t substringToIndex:90];
        NSString *line = [NSString stringWithFormat:@"%@\t%.2f\t%@", name, size, t];
        [lock lock];
        if (![seen containsObject:line]) { [seen addObject:line]; fprintf(out, "%s\n", line.UTF8String); fflush(out); }
        [lock unlock];
    }];
}
#define HOOK(ret, fn, sig, args, str) static ret my_##fn sig { note(str, #fn); return fn args; } \
 __attribute__((used, section("__DATA,__interpose"))) static struct { const void *a, *b; } i_##fn = { (const void *)my_##fn, (const void *)fn };
HOOK(CTLineRef, CTLineCreateWithAttributedString, (CFAttributedStringRef s), (s), s)
HOOK(CTTypesetterRef, CTTypesetterCreateWithAttributedString, (CFAttributedStringRef s), (s), s)
HOOK(CTTypesetterRef, CTTypesetterCreateWithAttributedStringAndOptions, (CFAttributedStringRef s, CFDictionaryRef o), (s, o), s)
HOOK(CTFramesetterRef, CTFramesetterCreateWithAttributedString, (CFAttributedStringRef s), (s), s)

// What is drawn, by glyphs: catches text set inside CoreText's callers that never hand over an attributed string.
static NSMutableDictionary *maps;
static NSString *spell(CTFontRef f, const CGGlyph *g, size_t n) {
    NSString *name = CFBridgingRelease(CTFontCopyPostScriptName(f));
    NSDictionary *m = maps[name];
    if (!m) {
        NSMutableDictionary *d = [NSMutableDictionary new];
        for (UniChar c = 0x20; c < 0x2700; c++) { CGGlyph q = 0; if (CTFontGetGlyphsForCharacters(f, &c, &q, 1) && q && !d[@(q)]) d[@(q)] = [NSString stringWithCharacters:&c length:1]; }
        if (!maps) maps = [NSMutableDictionary new];
        maps[name] = m = d;
    }
    NSMutableString *t = [NSMutableString new];
    for (size_t i = 0; i < n && i < 90; i++) [t appendString:m[@(g[i])] ?: @"?"];
    return t;
}
static void drawn(CTFontRef f, const CGGlyph *g, size_t n) {
    if (!out || !f || !n) return;
    [lock lock];
    NSString *line = [NSString stringWithFormat:@"DRAWN %@\t%.2f\t%@", CFBridgingRelease(CTFontCopyPostScriptName(f)), CTFontGetSize(f), spell(f, g, n)];
    if (![seen containsObject:line]) { [seen addObject:line]; fprintf(out, "%s\n", line.UTF8String); fflush(out); }
    [lock unlock];
}
static void run(CTRunRef r) {
    CFIndex n = CTRunGetGlyphCount(r); if (n <= 0 || !out) return;
    CGGlyph *g = malloc(n * sizeof *g); CTRunGetGlyphs(r, CFRangeMake(0, 0), g);
    drawn(CFDictionaryGetValue(CTRunGetAttributes(r), kCTFontAttributeName), g, n); free(g);
}
static void my_CTRunDraw(CTRunRef r, CGContextRef c, CFRange a) { run(r); CTRunDraw(r, c, a); }
static void my_CTLineDraw(CTLineRef l, CGContextRef c) { for (id r in (__bridge NSArray *)CTLineGetGlyphRuns(l)) run((__bridge CTRunRef)r); CTLineDraw(l, c); }
static void my_CTFontDrawGlyphs(CTFontRef f, const CGGlyph g[], const CGPoint p[], size_t n, CGContextRef c) { drawn(f, g, n); CTFontDrawGlyphs(f, g, p, n, c); }
#define SWAP(fn) __attribute__((used, section("__DATA,__interpose"))) static struct { const void *a, *b; } i_##fn = { (const void *)my_##fn, (const void *)fn };
SWAP(CTRunDraw) SWAP(CTLineDraw) SWAP(CTFontDrawGlyphs)
