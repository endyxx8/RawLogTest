#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// AVFoundation hlásí špatné nastavení výjimkou Objective-C, kterou Swift neumí zachytit
/// a aplikace by spadla. Tady se z ní stane běžná chyba, která se zapíše do reportu.
@interface ObjCTry : NSObject
+ (BOOL)run:(void (NS_NOESCAPE ^)(void))block error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
