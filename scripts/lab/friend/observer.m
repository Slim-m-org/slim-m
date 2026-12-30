// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Loaded into a copy of the Mac app by mac_copy.py. It writes down who hides the app's windows and who ends the app.
/// With LAB_STAYS=1 it is also a crutch: the app is not ended because no window is open, nor by itself in its first seconds.
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>

static const NSTimeInterval kFirstSeconds = 15;
static NSDate *begun;
static IMP plainTerminate, plainOrderOut;

static BOOL stays(void) {
  return [NSProcessInfo.processInfo.environment[@"LAB_STAYS"] isEqualToString:@"1"];
}

static void told(NSString *what) {
  fprintf(stderr, "[lab] %.3f s %s\n", -begun.timeIntervalSinceNow, what.UTF8String);
}

static void terminate(id app, SEL name, id sender) {
  BOOL ignored = stays() && -begun.timeIntervalSinceNow < kFirstSeconds;
  told([NSString stringWithFormat:@"terminate:%@ called by\n%@", ignored ? @" (ignored)" : @"", [NSThread.callStackSymbols componentsJoinedByString:@"\n"]]);
  if (!ignored) ((void (*)(id, SEL, id))plainTerminate)(app, name, sender);
}

static void orderOut(NSWindow *window, SEL name, id sender) {
  told([NSString stringWithFormat:@"orderOut: %@ %@", window.className, NSStringFromRect(window.frame)]);
  ((void (*)(id, SEL, id))plainOrderOut)(window, name, sender);
}

static BOOL no(id delegate, SEL name, id app) {
  return NO;
}

__attribute__((constructor)) static void begin(void) {
  begun = [[NSDate alloc] init];
  plainTerminate = method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(terminate:)), (IMP)terminate);
  plainOrderOut = method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderOut:)), (IMP)orderOut);
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
    SEL asked = @selector(applicationShouldTerminateAfterLastWindowClosed:);
    Method answer = class_getInstanceMethod([NSApp.delegate class], asked);
    told([NSString stringWithFormat:@"delegate %@, ends with its last window: %@, crutch: %@", NSApp.delegate.class,
        answer && [NSApp.delegate applicationShouldTerminateAfterLastWindowClosed:NSApp] ? @"yes" : @"no", stays() ? @"yes" : @"no"]);
    if (stays() && answer) method_setImplementation(answer, (IMP)no);
  }];
}
