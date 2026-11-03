// The page's picture for its comeback after being freed to save memory (DewBrowser+Picture.h).
#import <DewEngine/DewBrowser+Picture.h>

#import <ImageIO/ImageIO.h>
#import <objc/runtime.h>

// A capture Chromium still holds for this page (until its answer or the DevTools call's own 20 s limit, past the
// caller's timeout): no other is asked meanwhile, so they never pile up and land together.
static const char kPictureOutstanding = 0;

@implementation DewBrowser (Picture)

- (void)capturePictureWithQuality:(NSInteger)quality
                          timeout:(NSTimeInterval)timeout
                       completion:(void (^)(NSData*, NSSize, NSDictionary<NSString*, NSNumber*>*))completion {
  // Never a private page's (nothing of it is kept), nor the engine's own helper browsers'.
  if (self.profileKind == DewProfileKindIncognito || self.isInternal) {
    completion(nil, NSZeroSize, @{});
    return;
  }
  // Nor while it has protected video: a capture takes it off its own layer on screen for that frame (a blink; see
  // -sampleTopColorFromSurface:).
  if (self.hasProtectedVideo) {
    completion(nil, NSZeroSize, @{@"protectedVideo" : @YES});
    return;
  }
  if ([objc_getAssociatedObject(self, &kPictureOutstanding) boolValue]) {
    completion(nil, NSZeroSize, @{@"outstanding" : @YES});
    return;
  }
  objc_setAssociatedObject(self, &kPictureOutstanding, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  const CFAbsoluteTime asked = CFAbsoluteTimeGetCurrent();
  __block BOOL done = NO;
  void (^finish)(NSData*, NSSize, NSDictionary*) = ^(NSData* jpeg, NSSize size, NSDictionary* timings) {
    if (done) {
      return;
    }
    done = YES;
    completion(jpeg, size, timings);
  };
  // A hidden page draws no frames: its capture would wait for one (the DevTools call's own limit is 20 s).
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.1, timeout) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    finish(nil, NSZeroSize, @{@"total" : @((CFAbsoluteTimeGetCurrent() - asked) * 1000), @"timedOut" : @YES});
  });
  NSString* params = [NSString stringWithFormat:@"{\"format\":\"jpeg\",\"quality\":%ld,\"fromSurface\":true}",
                                                (long)MAX(1, MIN(100, quality))];
  __weak DewBrowser* weakSelf = self;
  [self executeDevToolsMethod:@"Page.captureScreenshot"
                   paramsJSON:params
                   completion:^(NSString* json, NSString* error) {
                     // Chromium has let go of it (answered, failed, or the DevTools call's limit).
                     if (DewBrowser* s = weakSelf) {
                       objc_setAssociatedObject(s, &kPictureOutstanding, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                     }
                     const CFAbsoluteTime came = CFAbsoluteTimeGetCurrent();
                     if (!json || done) {
                       finish(nil, NSZeroSize, @{@"total" : @((came - asked) * 1000)});
                       return;
                     }
                     const NSUInteger jsonLength = json.length;
                     const double main = (CFAbsoluteTimeGetCurrent() - came) * 1000;
                     dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                       const CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
                       NSData* jpeg = nil;
                       NSSize size = NSZeroSize;
                       NSData* body = [json dataUsingEncoding:NSUTF8StringEncoding];
                       NSDictionary* d = body ? [NSJSONSerialization JSONObjectWithData:body options:0 error:nil] : nil;
                       NSString* base64 = [d isKindOfClass:NSDictionary.class] ? d[@"data"] : nil;
                       if ([base64 isKindOfClass:NSString.class]) {
                         jpeg = [[NSData alloc] initWithBase64EncodedString:base64 options:0];
                       }
                       // Its size from the JPEG's header (nothing decoded).
                       if (jpeg.length) {
                         CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)jpeg, nullptr);
                         if (source) {
                           NSDictionary* props =
                               (__bridge_transfer NSDictionary*)CGImageSourceCopyPropertiesAtIndex(source, 0, nullptr);
                           size = NSMakeSize([props[(__bridge NSString*)kCGImagePropertyPixelWidth] doubleValue],
                                             [props[(__bridge NSString*)kCGImagePropertyPixelHeight] doubleValue]);
                           CFRelease(source);
                         }
                       }
                       const double decode = (CFAbsoluteTimeGetCurrent() - started) * 1000;
                       dispatch_async(dispatch_get_main_queue(), ^{
                         const BOOL ok = jpeg.length > 0 && size.width > 0 && size.height > 0;
                         finish(ok ? jpeg : nil, ok ? size : NSZeroSize, @{
                           @"total" : @((CFAbsoluteTimeGetCurrent() - asked) * 1000),
                           @"main" : @(main),
                           @"decode" : @(decode),
                           @"bytes" : @(jpeg.length),
                           @"json" : @(jsonLength),
                         });
                       });
                     });
                   }];
}

@end
