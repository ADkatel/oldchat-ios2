#ifndef OC_OUTBOX_FILES_H
#define OC_OUTBOX_FILES_H
#import <Foundation/Foundation.h>
#include <sys/stat.h>
#include <errno.h>
#include <time.h>
static inline NSArray *OCPartKeys(void){
    return [NSArray arrayWithObjects:@"voiceData",@"data",@"thumbnail",@"source",nil];
}
// An unreadable, partial or ambiguous index is never proof of an orphan.
static NSSet *OCLivePartIDs(NSArray *index,long long owner){
    if(owner<=0 || ![index isKindOfClass:[NSArray class]])return nil;
    NSMutableSet *ids=[NSMutableSet setWithCapacity:[index count]];
    for(id item in index){
        if(![item isKindOfClass:[NSDictionary class]])return nil;
        id rid=[item objectForKey:@"random_id"];
        if(![[NSNumber numberWithLongLong:owner] isEqual:[item objectForKey:@"uid"]] ||
           ![[item objectForKey:@"chat_id"] isKindOfClass:[NSNumber class]] || [[item objectForKey:@"chat_id"] longLongValue]<=0 ||
           ![rid isKindOfClass:[NSNumber class]] || [rid longLongValue]<=0 || [rid longLongValue]>2147483647 ||
           ![rid isEqual:[NSNumber numberWithLongLong:[rid longLongValue]]] || [ids containsObject:rid])return nil;
        [ids addObject:rid];
    }
    return ids;
}
static BOOL OCOrphanName(NSString *name,NSString *prefix,NSSet *ids){
    if(!ids || ![name hasPrefix:prefix])return NO;
    NSArray *parts=[[name substringFromIndex:[prefix length]] componentsSeparatedByString:@"-"];
    if([parts count]!=2 || ![OCPartKeys() containsObject:[parts objectAtIndex:1]])return NO;
    NSString *digits=[parts objectAtIndex:0];
    if([digits length]>10)return NO;
    long long rid=[digits longLongValue];
    return rid>0 && rid<=2147483647 && [digits isEqual:[NSString stringWithFormat:@"%lld",rid]] &&
           ![ids containsObject:[NSNumber numberWithLongLong:rid]];
}
static BOOL OCExpiredPart(NSString *path,time_t now){
    struct stat info;
    return lstat([path fileSystemRepresentation],&info)==0 && S_ISREG(info.st_mode) && info.st_nlink==1 &&
           info.st_mtime>0 && now>=info.st_mtime && now-info.st_mtime>=86400;
}
#endif
