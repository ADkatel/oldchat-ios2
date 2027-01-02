#import <Foundation/Foundation.h>
#import "vendor/cJSON.h"

// Process counters only. No user identifiers, session keys, URLs or payloads.
typedef enum {
    OCNetDialogs, OCNetMediaWanted, OCNetMediaRPC, OCNetMediaItems,
    OCNetThumbGET, OCNetOrigGET, OCNetStoreGET, OCNetEmptyPage, OCNetInvalidPage, OCNetCount
} OCNetCounter;
void OCNetAdd(OCNetCounter which,unsigned amount);
NSString *OCNetSummary(void);

@interface Wire : NSObject {
    unsigned char tx[32], rx[32], sid[16];
    uint64_t counter, received;
    NSTimeInterval until;
}
+ (BOOL)canLoadThumbnails:(NSUInteger)count;
- (NSData *)liveFrame:(NSDictionary *)payload;
- (NSDictionary *)liveEvent:(NSData *)frame;
- (NSDictionary *)call:(NSString *)method params:(NSDictionary *)params token:(NSString *)token;
@end
