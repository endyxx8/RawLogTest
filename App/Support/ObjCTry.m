#import "ObjCTry.h"

@implementation ObjCTry

+ (BOOL)run:(void (NS_NOESCAPE ^)(void))block error:(NSError **)error {
    @try {
        block();
        return YES;
    } @catch (NSException *exception) {
        if (error) {
            NSString *reason = exception.reason ?: @"(bez popisu)";
            NSString *text = [NSString stringWithFormat:@"%@: %@", exception.name, reason];
            *error = [NSError errorWithDomain:@"ObjCException"
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey: text}];
        }
        return NO;
    }
}

@end
