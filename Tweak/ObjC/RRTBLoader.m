#import "RRTBLoader.h"
#import <objc/runtime.h>
#import <objc/message.h>

// Forward declaration of Swift bridge class (`@objc(RRTBBridge)`).
@interface RRTBBridge : NSObject
+ (instancetype)shared;
- (void)bootstrap;
- (void)handleLabel:(UILabel *)label text:(NSString * _Nullable)text attributed:(NSAttributedString * _Nullable)attributed;
- (void)handleTextView:(UITextView *)textView text:(NSString * _Nullable)text attributed:(NSAttributedString * _Nullable)attributed;
- (void)handleCustomView:(UIView *)view text:(NSString * _Nullable)text attributed:(NSAttributedString * _Nullable)attributed;
- (void)handleNetworkResponseData:(NSData *)data url:(NSURL * _Nullable)url;
- (void)presentSettingsFromWindow:(UIWindow * _Nullable)window;
- (void)toggleOriginalOnView:(UIView *)view;
@end

static NSString * const kRRTBApplyingTLSKey = @"com.klanva.redditru.applying";
static const void *kRRTBOriginalTextKey = &kRRTBOriginalTextKey;
static const void *kRRTBTranslatedTextKey = &kRRTBTranslatedTextKey;
static const void *kRRTBGestureInstalledKey = &kRRTBGestureInstalledKey;
static const void *kRRTBTaskBufferKey = &kRRTBTaskBufferKey;

static BOOL sHooksInstalled = NO;
static BOOL sDynamicHooksInstalled = NO;

static IMP sOrigUILabelSetText = NULL;
static IMP sOrigUILabelSetAttributedText = NULL;
static IMP sOrigUITextViewSetText = NULL;
static IMP sOrigUITextViewSetAttributedText = NULL;
static IMP sOrigURLSessionDataTaskWithRequestCompletion = NULL;
static IMP sOrigRichTextSetAttributedText = NULL;
static IMP sOrigRichTextSetText = NULL;
static IMP sOrigAttrLabelSetAttributedText = NULL;
static IMP sOrigAttrLabelSetText = NULL;
static IMP sOrigSessionDelegateDidReceiveData = NULL;
static IMP sOrigSessionDelegateDidComplete = NULL;

BOOL RRTBIsApplyingTranslation(void) {
    NSNumber *flag = NSThread.currentThread.threadDictionary[kRRTBApplyingTLSKey];
    return flag.boolValue;
}

void RRTBPerformApplyingTranslation(void (^block)(void)) {
    if (!block) return;
    NSMutableDictionary *dict = NSThread.currentThread.threadDictionary;
    BOOL prev = [dict[kRRTBApplyingTLSKey] boolValue];
    dict[kRRTBApplyingTLSKey] = @YES;
    @try {
        block();
    } @finally {
        dict[kRRTBApplyingTLSKey] = @(prev);
    }
}

void RRTBSetOriginalText(UIView *view, NSString * _Nullable text) {
    if (!view) return;
    objc_setAssociatedObject(view, kRRTBOriginalTextKey, text, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

NSString * _Nullable RRTBGetOriginalText(UIView *view) {
    if (!view) return nil;
    return objc_getAssociatedObject(view, kRRTBOriginalTextKey);
}

void RRTBSetTranslatedText(UIView *view, NSString * _Nullable text) {
    if (!view) return;
    objc_setAssociatedObject(view, kRRTBTranslatedTextKey, text, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

NSString * _Nullable RRTBGetTranslatedText(UIView *view) {
    if (!view) return nil;
    return objc_getAssociatedObject(view, kRRTBTranslatedTextKey);
}

static BOOL RRTBSwizzleMethod(Class cls, SEL sel, IMP newImp, IMP *outOrigImp) {
    if (!cls || !sel || !newImp || !outOrigImp) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    // Ensure we swizzle on `cls` directly, not a superclass, when targeting Reddit subclasses
    const char *types = method_getTypeEncoding(m);
    IMP orig = method_getImplementation(m);
    if (orig == newImp) return NO;
    if (class_addMethod(cls, sel, newImp, types)) {
        *outOrigImp = orig;
        return YES;
    }
    *outOrigImp = method_setImplementation(m, newImp);
    return YES;
}

static NSAttributedString *RRTBBuildPreservedAttributed(NSString *text, NSAttributedString * _Nullable base) {
    if (!base || base.length == 0) {
        return [[NSAttributedString alloc] initWithString:text];
    }
    NSDictionary<NSAttributedStringKey, id> *attrs = [base attributesAtIndex:0 effectiveRange:NULL];
    NSMutableDictionary *clean = [attrs mutableCopy] ?: [NSMutableDictionary dictionary];
    // Strip stale link/attachment attributes that belonged to specific English character offsets
    [clean removeObjectForKey:NSLinkAttributeName];
    [clean removeObjectForKey:NSAttachmentAttributeName];
    return [[NSAttributedString alloc] initWithString:text attributes:clean];
}

NSString * _Nullable RRTBReadTextFromCustomView(UIView *view) {
    if (!view) return nil;
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *l = (UILabel *)view;
        return l.attributedText.string ?: l.text;
    }
    if ([view isKindOfClass:[UITextView class]]) {
        UITextView *tv = (UITextView *)view;
        return tv.attributedText.string ?: tv.text;
    }
    SEL attrSel = @selector(attributedText);
    if ([view respondsToSelector:attrSel]) {
        id val = ((id (*)(id, SEL))objc_msgSend)(view, attrSel);
        if ([val isKindOfClass:[NSAttributedString class]]) {
            return ((NSAttributedString *)val).string;
        }
    }
    SEL txtSel = @selector(text);
    if ([view respondsToSelector:txtSel]) {
        id val = ((id (*)(id, SEL))objc_msgSend)(view, txtSel);
        if ([val isKindOfClass:[NSString class]]) {
            return (NSString *)val;
        }
    }
    return nil;
}

NSAttributedString * _Nullable RRTBReadAttributedFromCustomView(UIView *view) {
    if (!view) return nil;
    if ([view isKindOfClass:[UILabel class]]) {
        return ((UILabel *)view).attributedText;
    }
    if ([view isKindOfClass:[UITextView class]]) {
        return ((UITextView *)view).attributedText;
    }
    SEL attrSel = @selector(attributedText);
    if ([view respondsToSelector:attrSel]) {
        id val = ((id (*)(id, SEL))objc_msgSend)(view, attrSel);
        if ([val isKindOfClass:[NSAttributedString class]]) {
            return (NSAttributedString *)val;
        }
    }
    return nil;
}

BOOL RRTBApplyTextToCustomView(UIView *view, NSString *text, NSAttributedString * _Nullable baseAttributed) {
    if (!view || !text) return NO;
    __block BOOL applied = NO;
    RRTBPerformApplyingTranslation(^{
        if ([view isKindOfClass:[UILabel class]]) {
            UILabel *label = (UILabel *)view;
            NSAttributedString *ref = baseAttributed ?: label.attributedText;
            if (ref && ref.length > 0) {
                label.attributedText = RRTBBuildPreservedAttributed(text, ref);
            } else {
                label.text = text;
            }
            [label invalidateIntrinsicContentSize];
            [label setNeedsLayout];
            applied = YES;
            return;
        }
        if ([view isKindOfClass:[UITextView class]]) {
            UITextView *tv = (UITextView *)view;
            NSAttributedString *ref = baseAttributed ?: tv.attributedText;
            if (ref && ref.length > 0) {
                tv.attributedText = RRTBBuildPreservedAttributed(text, ref);
            } else {
                tv.text = text;
            }
            [tv invalidateIntrinsicContentSize];
            [tv setNeedsLayout];
            applied = YES;
            return;
        }
        SEL setAttrSel = @selector(setAttributedText:);
        if ([view respondsToSelector:setAttrSel]) {
            NSAttributedString *ref = baseAttributed ?: RRTBReadAttributedFromCustomView(view);
            NSAttributedString *out = RRTBBuildPreservedAttributed(text, ref);
            ((void (*)(id, SEL, NSAttributedString *))objc_msgSend)(view, setAttrSel, out);
            [view invalidateIntrinsicContentSize];
            [view setNeedsLayout];
            applied = YES;
            return;
        }
        SEL setTextSel = @selector(setText:);
        if ([view respondsToSelector:setTextSel]) {
            ((void (*)(id, SEL, NSString *))objc_msgSend)(view, setTextSel, text);
            [view invalidateIntrinsicContentSize];
            [view setNeedsLayout];
            applied = YES;
            return;
        }
    });
    return applied;
}

// MARK: - Swizzled UILabel / UITextView / RedditTextKit setters

static void RRTB_UILabel_setText(id self, SEL _cmd, NSString *text) {
    ((void (*)(id, SEL, NSString *))sOrigUILabelSetText)(self, _cmd, text);
    if (!RRTBIsApplyingTranslation() && text.length > 0) {
        [[RRTBBridge shared] handleLabel:(UILabel *)self text:text attributed:nil];
    }
}

static void RRTB_UILabel_setAttributedText(id self, SEL _cmd, NSAttributedString *attr) {
    ((void (*)(id, SEL, NSAttributedString *))sOrigUILabelSetAttributedText)(self, _cmd, attr);
    if (!RRTBIsApplyingTranslation() && attr.length > 0) {
        [[RRTBBridge shared] handleLabel:(UILabel *)self text:attr.string attributed:attr];
    }
}

static void RRTB_UITextView_setText(id self, SEL _cmd, NSString *text) {
    ((void (*)(id, SEL, NSString *))sOrigUITextViewSetText)(self, _cmd, text);
    if (!RRTBIsApplyingTranslation() && text.length > 0) {
        [[RRTBBridge shared] handleTextView:(UITextView *)self text:text attributed:nil];
    }
}

static void RRTB_UITextView_setAttributedText(id self, SEL _cmd, NSAttributedString *attr) {
    ((void (*)(id, SEL, NSAttributedString *))sOrigUITextViewSetAttributedText)(self, _cmd, attr);
    if (!RRTBIsApplyingTranslation() && attr.length > 0) {
        [[RRTBBridge shared] handleTextView:(UITextView *)self text:attr.string attributed:attr];
    }
}

static void RRTB_RichText_setAttributedText(id self, SEL _cmd, NSAttributedString *attr) {
    ((void (*)(id, SEL, NSAttributedString *))sOrigRichTextSetAttributedText)(self, _cmd, attr);
    if (!RRTBIsApplyingTranslation() && attr.length > 0) {
        [[RRTBBridge shared] handleCustomView:(UIView *)self text:attr.string attributed:attr];
    }
}

static void RRTB_RichText_setText(id self, SEL _cmd, NSString *text) {
    ((void (*)(id, SEL, NSString *))sOrigRichTextSetText)(self, _cmd, text);
    if (!RRTBIsApplyingTranslation() && text.length > 0) {
        [[RRTBBridge shared] handleCustomView:(UIView *)self text:text attributed:nil];
    }
}

static void RRTB_AttrLabel_setAttributedText(id self, SEL _cmd, NSAttributedString *attr) {
    ((void (*)(id, SEL, NSAttributedString *))sOrigAttrLabelSetAttributedText)(self, _cmd, attr);
    if (!RRTBIsApplyingTranslation() && attr.length > 0) {
        [[RRTBBridge shared] handleCustomView:(UIView *)self text:attr.string attributed:attr];
    }
}

static void RRTB_AttrLabel_setText(id self, SEL _cmd, NSString *text) {
    ((void (*)(id, SEL, NSString *))sOrigAttrLabelSetText)(self, _cmd, text);
    if (!RRTBIsApplyingTranslation() && text.length > 0) {
        [[RRTBBridge shared] handleCustomView:(UIView *)self text:text attributed:nil];
    }
}

// MARK: - NSURLSession Inbox -> Bark Sniffer

static BOOL RRTBIsCandidateInboxURL(NSURL * _Nullable url) {
    if (!url) return NO;
    NSString *host = url.host.lowercaseString ?: @"";
    if (![host containsString:@"reddit.com"] && ![host containsString:@"redditspace.com"]) {
        return NO;
    }
    NSString *abs = url.absoluteString.lowercaseString ?: @"";
    return [abs containsString:@"gql"]
        || [abs containsString:@"graphql"]
        || [abs containsString:@"inbox"]
        || [abs containsString:@"notification"]
        || [abs containsString:@"message/unread"];
}

static NSURLSessionDataTask *RRTB_URLSession_dataTaskWithRequest(
    id self,
    SEL _cmd,
    NSURLRequest *request,
    void (^completionHandler)(NSData * _Nullable, NSURLResponse * _Nullable, NSError * _Nullable)
) {
    NSURL *reqURL = request.URL;
    if (completionHandler && RRTBIsCandidateInboxURL(reqURL)) {
        void (^wrapped)(NSData *, NSURLResponse *, NSError *) = ^(NSData *data, NSURLResponse *response, NSError *error) {
            if (!error && data.length > 16 && data.length < 2500000) {
                [[RRTBBridge shared] handleNetworkResponseData:data url:response.URL ?: reqURL];
            }
            completionHandler(data, response, error);
        };
        return ((NSURLSessionDataTask * (*)(id, SEL, NSURLRequest *, id))sOrigURLSessionDataTaskWithRequestCompletion)(
            self, _cmd, request, wrapped
        );
    }
    return ((NSURLSessionDataTask * (*)(id, SEL, NSURLRequest *, id))sOrigURLSessionDataTaskWithRequestCompletion)(
        self, _cmd, request, completionHandler
    );
}

static void RRTB_SessionDelegate_didReceiveData(id self, SEL _cmd, NSURLSession *session, NSURLSessionDataTask *task, NSData *data) {
    ((void (*)(id, SEL, NSURLSession *, NSURLSessionDataTask *, NSData *))sOrigSessionDelegateDidReceiveData)(self, _cmd, session, task, data);
    if (!data.length) return;
    NSURL *url = task.currentRequest.URL ?: task.originalRequest.URL;
    if (!RRTBIsCandidateInboxURL(url)) return;
    NSMutableData *buf = objc_getAssociatedObject(task, kRRTBTaskBufferKey);
    if (!buf) {
        buf = [NSMutableData dataWithCapacity:MIN(data.length, (NSUInteger)65536)];
        objc_setAssociatedObject(task, kRRTBTaskBufferKey, buf, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (buf.length + data.length <= 2500000) {
        [buf appendData:data];
    }
}

static void RRTB_SessionDelegate_didComplete(id self, SEL _cmd, NSURLSession *session, NSURLSessionTask *task, NSError *error) {
    ((void (*)(id, SEL, NSURLSession *, NSURLSessionTask *, NSError *))sOrigSessionDelegateDidComplete)(self, _cmd, session, task, error);
    NSMutableData *buf = objc_getAssociatedObject(task, kRRTBTaskBufferKey);
    if (buf) {
        objc_setAssociatedObject(task, kRRTBTaskBufferKey, nil, OBJC_ASSOCIATION_ASSIGN);
        if (!error && buf.length > 16) {
            NSURL *url = task.currentRequest.URL ?: task.originalRequest.URL;
            [[RRTBBridge shared] handleNetworkResponseData:[buf copy] url:url];
        }
    }
}

// MARK: - 3-Finger Long-Press Settings Gesture

@interface RRTBGestureTarget : NSObject
+ (instancetype)shared;
- (void)handleSettingsGesture:(UILongPressGestureRecognizer *)gr;
@end

@implementation RRTBGestureTarget
+ (instancetype)shared {
    static RRTBGestureTarget *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [RRTBGestureTarget new]; });
    return inst;
}
- (void)handleSettingsGesture:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    UIWindow *win = [gr.view isKindOfClass:[UIWindow class]] ? (UIWindow *)gr.view : gr.view.window;
    [[RRTBBridge shared] presentSettingsFromWindow:win];
}
@end

static void RRTBAttachGestureToWindow(UIWindow *window) {
    if (!window) return;
    if ([objc_getAssociatedObject(window, kRRTBGestureInstalledKey) boolValue]) return;
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
        initWithTarget:[RRTBGestureTarget shared]
                action:@selector(handleSettingsGesture:)];
    lp.numberOfTouchesRequired = 3;
    lp.minimumPressDuration = 0.55;
    lp.cancelsTouchesInView = NO;
    [window addGestureRecognizer:lp];
    objc_setAssociatedObject(window, kRRTBGestureInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void RRTBInstallDynamicRedditHooks(void) {
    if (sDynamicHooksInstalled) return;
    sDynamicHooksInstalled = YES;

    Class richTextCls = NSClassFromString(@"_TtC13RedditTextKit12RichTextView");
    if (richTextCls && ![richTextCls isSubclassOfClass:[UITextView class]] && ![richTextCls isSubclassOfClass:[UILabel class]]) {
        RRTBSwizzleMethod(richTextCls, @selector(setAttributedText:), (IMP)RRTB_RichText_setAttributedText, &sOrigRichTextSetAttributedText);
        RRTBSwizzleMethod(richTextCls, @selector(setText:), (IMP)RRTB_RichText_setText, &sOrigRichTextSetText);
    }

    Class attrLabelCls = NSClassFromString(@"AttributedLabelRegular");
    if (attrLabelCls && ![attrLabelCls isSubclassOfClass:[UILabel class]] && ![attrLabelCls isSubclassOfClass:[UITextView class]]) {
        RRTBSwizzleMethod(attrLabelCls, @selector(setAttributedText:), (IMP)RRTB_AttrLabel_setAttributedText, &sOrigAttrLabelSetAttributedText);
        RRTBSwizzleMethod(attrLabelCls, @selector(setText:), (IMP)RRTB_AttrLabel_setText, &sOrigAttrLabelSetText);
    }

    Class sessionDelCls = NSClassFromString(@"_TtC18RedditCore_Service28RedditServiceSessionDelegate");
    if (sessionDelCls) {
        RRTBSwizzleMethod(sessionDelCls, @selector(URLSession:dataTask:didReceiveData:), (IMP)RRTB_SessionDelegate_didReceiveData, &sOrigSessionDelegateDidReceiveData);
        RRTBSwizzleMethod(sessionDelCls, @selector(URLSession:task:didCompleteWithError:), (IMP)RRTB_SessionDelegate_didComplete, &sOrigSessionDelegateDidComplete);
    }
}

void RRTBInstallRuntimeHooks(void) {
    if (sHooksInstalled) return;
    sHooksInstalled = YES;

    RRTBSwizzleMethod([UILabel class], @selector(setText:), (IMP)RRTB_UILabel_setText, &sOrigUILabelSetText);
    RRTBSwizzleMethod([UILabel class], @selector(setAttributedText:), (IMP)RRTB_UILabel_setAttributedText, &sOrigUILabelSetAttributedText);
    RRTBSwizzleMethod([UITextView class], @selector(setText:), (IMP)RRTB_UITextView_setText, &sOrigUITextViewSetText);
    RRTBSwizzleMethod([UITextView class], @selector(setAttributedText:), (IMP)RRTB_UITextView_setAttributedText, &sOrigUITextViewSetAttributedText);
    RRTBSwizzleMethod([NSURLSession class], @selector(dataTaskWithRequest:completionHandler:), (IMP)RRTB_URLSession_dataTaskWithRequest, &sOrigURLSessionDataTaskWithRequestCompletion);

    RRTBInstallDynamicRedditHooks();

    [[NSNotificationCenter defaultCenter] addObserverForName:UIWindowDidBecomeKeyNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        if ([note.object isKindOfClass:[UIWindow class]]) {
            RRTBAttachGestureToWindow((UIWindow *)note.object);
        }
        RRTBInstallDynamicRedditHooks();
    }];

    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                RRTBAttachGestureToWindow(w);
            }
        }
    }
}

__attribute__((constructor))
static void RRTBDylibEntry(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[RRTBBridge shared] bootstrap];
            });
        }];
        // Also schedule fallback bootstrap in case dylib loaded after DidFinishLaunching
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[RRTBBridge shared] bootstrap];
        });
    });
}
