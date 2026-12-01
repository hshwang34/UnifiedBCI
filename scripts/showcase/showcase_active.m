// Capture-only companion to showcase_clock.c, loaded into the Debug app with
// DYLD_INSERT_LIBRARIES when SHOWCASE_ACTIVE=1. macOS doesn't let an app launched in the
// background come forward while someone is using another app, so its windows would draw
// inactive. This makes AppKit draw them active; nothing is activated, so the person's own
// keystrokes and clicks never reach the app. Never part of a shipped build.
#import <objc/runtime.h>
#import <Foundation/Foundation.h>

static BOOL yes(id self, SEL _cmd) { return YES; }

static void replace(const char *cls, const char *sel) {
    Class c = objc_getClass(cls);
    Method m = c ? class_getInstanceMethod(c, sel_registerName(sel)) : NULL;
    if (m) class_replaceMethod(c, sel_registerName(sel), (IMP)yes, method_getTypeEncoding(m));
}

__attribute__((constructor)) static void install(void) {
    const char *on = getenv("SHOWCASE_ACTIVE");
    if (!on || on[0] != '1') return;
    replace("NSApplication", "isActive");
    replace("NSWindow", "_hasActiveAppearance");
    replace("NSWindow", "_hasKeyAppearance");
    replace("NSWindow", "_hasMainAppearance");
    replace("NSWindow", "isKeyWindow");       // SwiftUI dims prominent buttons otherwise
    replace("NSWindow", "isMainWindow");
}
