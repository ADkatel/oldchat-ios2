#ifndef OC_MEDIA_REQUESTS_H
#define OC_MEDIA_REQUESTS_H
#import "OCSharedWork.h"

// Preserve batches. Resolve the keys owned by this caller before joining
// another batch so overlapping calls cannot form a wait cycle.
static NSDictionary *OCResolveMedia(id channel,NSDictionary *params,NSString *token){
    NSArray *items=[params objectForKey:@"items"];
    id scope=[params objectForKey:@"chat_id"] ?: [NSNumber numberWithInt:0];
    if(![items isKindOfClass:[NSArray class]] || ![items count] || [items count]>20)
        [NSException raise:@"OldChat" format:@"INVALID_MEDIA_BATCH"];
    NSMutableArray *keys=[NSMutableArray array];
    for(id item in items){
        if(![item isKindOfClass:[NSDictionary class]])[NSException raise:@"OldChat" format:@"INVALID_MEDIA_ITEM"];
        id raw=[item objectForKey:@"media_id"],kind=[item objectForKey:@"kind"];
        if(![raw respondsToSelector:@selector(longLongValue)] || [raw longLongValue]<=0 ||
           (![kind isEqual:@"orig"] && ![kind isEqual:@"thumb"]))
            [NSException raise:@"OldChat" format:@"INVALID_MEDIA_ITEM"];
        NSArray *key=[NSArray arrayWithObjects:token ?: @"",scope,[NSNumber numberWithLongLong:[raw longLongValue]],kind,nil];
        if(![keys containsObject:key])[keys addObject:key];
    }
    NSMutableDictionary *jobs=[NSMutableDictionary dictionary];
    NSMutableArray *owned=[NSMutableArray array],*batch=[NSMutableArray array];
    for(NSArray *key in keys){
        BOOL owner;
        [jobs setObject:OCJoinFlight(key,&owner) forKey:key];
        if(owner){
            [owned addObject:key];
            [batch addObject:[NSDictionary dictionaryWithObjectsAndKeys:[key objectAtIndex:2],@"media_id",[key lastObject],@"kind",nil]];
        }
    }
    if([batch count]){
        NSException *failure=nil;
        NSMutableDictionary *matched=[NSMutableDictionary dictionary];
        @try{
            NSDictionary *request=[NSDictionary dictionaryWithObjectsAndKeys:scope,@"chat_id",batch,@"items",nil];
            NSDictionary *reply=[channel ocRawCall:@"media.getUrls" params:request token:token];
            id links=[reply objectForKey:@"urls"] ?: [reply objectForKey:@"items"];
            if([links isKindOfClass:[NSArray class]])for(id link in links){
                if(![link isKindOfClass:[NSDictionary class]])continue;
                id raw=[link objectForKey:@"media_id"],kind=[link objectForKey:@"kind"];
                if(![raw respondsToSelector:@selector(longLongValue)])continue;
                NSArray *match=nil;
                for(NSArray *key in owned){
                    if([[key objectAtIndex:2] longLongValue]!=[raw longLongValue])continue;
                    if(kind && ![kind isEqual:[key lastObject]])continue;
                    if(match){match=nil;break;} // ambiguous legacy reply without kind
                    match=key;
                }
                if(match && ![matched objectForKey:match])[matched setObject:link forKey:match];
            }
        }@catch(NSException *e){failure=[[e retain] autorelease];}
        @finally{
            for(NSArray *key in owned)OCFinishFlight(key,[jobs objectForKey:key],[matched objectForKey:key],failure);
        }
    }
    NSMutableArray *urls=[NSMutableArray array];
    for(NSArray *key in keys){
        id result=OCWaitFlight([jobs objectForKey:key]);
        if(result)[urls addObject:result];
    }
    return [NSDictionary dictionaryWithObject:urls forKey:@"urls"];
}
#endif
