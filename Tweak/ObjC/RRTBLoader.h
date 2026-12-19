#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Thread-local reentrancy guard so programmatic translation updates never trigger infinite loops.
FOUNDATION_EXPORT BOOL RRTBIsApplyingTranslation(void);
FOUNDATION_EXPORT void RRTBPerformApplyingTranslation(void (^block)(void));

/// Associated-object metadata stored on UIView instances for safe cell recycling & original toggle.
FOUNDATION_EXPORT void RRTBSetOriginalText(UIView *view, NSString * _Nullable text);
FOUNDATION_EXPORT NSString * _Nullable RRTBGetOriginalText(UIView *view);
FOUNDATION_EXPORT void RRTBSetTranslatedText(UIView *view, NSString * _Nullable text);
FOUNDATION_EXPORT NSString * _Nullable RRTBGetTranslatedText(UIView *view);

/// Safely invokes setAttributedText: / setText: on custom Reddit text views (e.g., RedditTextKit.RichTextView).
FOUNDATION_EXPORT BOOL RRTBApplyTextToCustomView(UIView *view, NSString *text, NSAttributedString * _Nullable baseAttributed);
FOUNDATION_EXPORT NSString * _Nullable RRTBReadTextFromCustomView(UIView *view);
FOUNDATION_EXPORT NSAttributedString * _Nullable RRTBReadAttributedFromCustomView(UIView *view);

/// Installs all UIKit, RedditTextKit, NSURLSession, and settings gesture hooks once.
FOUNDATION_EXPORT void RRTBInstallRuntimeHooks(void);

NS_ASSUME_NONNULL_END
