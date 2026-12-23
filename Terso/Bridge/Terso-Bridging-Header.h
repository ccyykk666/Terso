#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface UIResponder (Private)
@property (nonatomic, readonly, copy, nullable) NSArray<NSLocale *> *_additionalTextInputLocales;
@end

@interface UIKeyboardInputModeController : NSObject
@property (class, nonatomic, readonly) UIKeyboardInputModeController *sharedInputModeController;
- (NSArray<UITextInputMode *> *)suggestedInputModesForLocales:(NSArray<NSLocale *> *)locales;
@end

NS_ASSUME_NONNULL_END
