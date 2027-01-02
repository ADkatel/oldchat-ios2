#ifndef OC_MESSAGE_POLICY_H
#define OC_MESSAGE_POLICY_H
#import <Foundation/Foundation.h>
#include <limits.h>

static inline long long OCMessageInteger(id v) {
    return [v respondsToSelector:@selector(longLongValue)]?[v longLongValue]:0;
}
static inline BOOL OCMessageRecalled(NSDictionary *row) {
    id deleted=[row objectForKey:@"deleted"], ext=[row objectForKey:@"ext"];
    return ([deleted respondsToSelector:@selector(boolValue)] && [deleted boolValue]) ||
        ([ext isKindOfClass:[NSDictionary class]] && OCMessageInteger([ext objectForKey:@"recalled_by"])>0);
}
// Same account, chat and seq only. Ties accept the incoming representation.
static inline BOOL OCKeepStoredMessage(NSDictionary *old,NSDictionary *fresh) {
    if(!old)return NO;
    if(OCMessageInteger([old objectForKey:@"local_removed"]))return YES;
    if(OCMessageInteger([fresh objectForKey:@"local_removed"]))return NO;
    BOOL gone=OCMessageRecalled(old);
    if(gone!=OCMessageRecalled(fresh))return gone;
    return OCMessageInteger([old objectForKey:@"edit_ver"])>OCMessageInteger([fresh objectForKey:@"edit_ver"]);
}
// An after page proves only the uninterrupted prefix. Keep payloads beyond it.
static inline long long OCConfirmedPrefix(long long anchor,NSSet *ids) {
    while(anchor<LLONG_MAX && [ids containsObject:[NSNumber numberWithLongLong:anchor+1]])anchor++;
    return anchor;
}
#endif
