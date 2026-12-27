#ifndef OC_RECORDS_H
#define OC_RECORDS_H
#import <Foundation/Foundation.h>
static NSString *field(id obj, NSString *key) {
    if(![obj isKindOfClass:[NSDictionary class]]) return nil;
    id v=[obj objectForKey:key];
    return [v isKindOfClass:[NSString class]] && [v length] ? v : nil;
}
static long long number(id value) {
    return [value respondsToSelector:@selector(longLongValue)] ? [value longLongValue] : 0;
}
static long long mediaID(id item, NSString *idKey, NSString *urlKey) {
    if(![item isKindOfClass:[NSDictionary class]]) return 0;
    long long mid=number([item objectForKey:idKey]);
    NSString *ref=field(item,urlKey);
    if(mid<=0 && [ref hasPrefix:@"ocmedia://"]) {
        NSArray *parts=[ref componentsSeparatedByString:@"/"];
        if([parts count]>3) mid=number([parts objectAtIndex:3]);
    }
    return mid;
}
static NSDictionary *pair(NSString *key,id value) {
    return value?[NSDictionary dictionaryWithObject:value forKey:key]:[NSDictionary dictionary];
}
static NSDictionary *record(id obj) { return [obj isKindOfClass:[NSDictionary class]]?obj:nil; }
static NSInteger compareSequence(id left,id right,void *context){
    long long a=number([left objectForKey:@"seq"]),b=number([right objectForKey:@"seq"]);
    return a==b?NSOrderedSame:(a<b?NSOrderedAscending:NSOrderedDescending);
}
static NSArray *orderedMessages(NSArray *items){
    // Avoid a second array and a hash table for ordered history and single live events.
    long long previous=0;
    for(id item in items){
        long long seq=number([record(item) objectForKey:@"seq"]);
        if(seq<=previous){
            NSMutableDictionary *unique=[NSMutableDictionary dictionaryWithCapacity:[items count]];
            for(id entry in items){
                long long key=number([record(entry) objectForKey:@"seq"]);
                if(key>0)[unique setObject:entry forKey:[NSNumber numberWithLongLong:key]];
            }
            return [[unique allValues] sortedArrayUsingFunction:compareSequence context:NULL];
        }
        previous=seq;
    }
    return items;
}
static NSDictionary *messageAtSequence(NSArray *list,long long seq){
    NSUInteger lo=0,hi=[list count];
    while(lo<hi){
        NSUInteger index=lo+(hi-lo)/2;
        NSDictionary *item=[list objectAtIndex:index];
        long long key=number([item objectForKey:@"seq"]);
        if(key==seq)return item;
        if(key<seq)lo=index+1;else hi=index;
    }
    return nil;
}
static long long messageMinute(NSDictionary *item){
    long long stamp=number([item objectForKey:@"created_at"]);
    return stamp>100000000000LL?stamp/60000:stamp/60;
}
// RPC responses and old feed snapshots use both sets of field names. A false
// flag and zero likes are authoritative; missing fields are not zero.
static NSNumber *likeField(NSDictionary *item, BOOL flag) {
    id v=[item objectForKey:flag?@"liked":@"like_count"];
    if(!v || v==[NSNull null])v=[item objectForKey:flag?@"is_liked":@"likes"];
    if([v isKindOfClass:[NSString class]]){
        if(flag && [v caseInsensitiveCompare:@"true"]==NSOrderedSame)return [NSNumber numberWithBool:YES];
        if(flag && [v caseInsensitiveCompare:@"false"]==NSOrderedSame)return [NSNumber numberWithBool:NO];
        if(![v length] || [v rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location!=NSNotFound)return nil;
    }else if(![v isKindOfClass:[NSNumber class]])return nil;
    if(number(v)<0 || (flag && number(v)>1))return nil;
    return [NSNumber numberWithLongLong:number(v)];
}
static BOOL applyLike(NSMutableDictionary *item, NSDictionary *response){
    NSDictionary *nested=record([response objectForKey:@"moment"]);
    if(nested && number([nested objectForKey:@"id"]) && number([nested objectForKey:@"id"])!=number([item objectForKey:@"id"]))return NO;
    NSNumber *state=likeField(response,YES) ?: likeField(nested,YES);
    NSNumber *count=likeField(response,NO) ?: likeField(nested,NO);
    if(!state && !count)return NO;
    if(state && !count){
        long long delta=number(state)-number(likeField(item,YES));
        count=[NSNumber numberWithLongLong:MAX(0LL,number(likeField(item,NO))+delta)];
    }
    if(state)[item setObject:state forKey:@"liked"];
    if(count)[item setObject:count forKey:@"like_count"];
    return YES;
}
// Canonicalize legacy fields at the cache/RPC boundary, not in table cells.
static NSNumber *momentNumber(id value) {
    return number(value)>0?[NSNumber numberWithLongLong:number(value)]:nil;
}
static NSArray *momentPictures(NSDictionary *post) {
    NSMutableArray *pictures=[NSMutableArray arrayWithCapacity:4];
    static NSArray *keys;
    if(!keys)@synchronized([NSArray class]){
        if(!keys)keys=[[@"media_ids image_ids medias images media_urls urls media attachments files" componentsSeparatedByString:@" "] retain];
    }
    for(NSString *key in keys){
        NSArray *list=[post objectForKey:key];
        if(![list isKindOfClass:[NSArray class]])continue;
        for(id raw in list){
            NSDictionary *obj=record(raw);
            NSNumber *identifier=momentNumber([obj objectForKey:@"media_id"]) ?: momentNumber([obj objectForKey:@"id"]);
            if(!identifier){
                id ref=obj?(field(obj,@"url") ?: field(obj,@"original_url") ?: field(obj,@"src") ?: field(obj,@"thumb_url")):raw;
                if([ref isKindOfClass:[NSString class]] && [ref hasPrefix:@"ocmedia://"])
                    identifier=momentNumber([NSNumber numberWithLongLong:mediaID(pair(@"ref",ref),@"id",@"ref")]);
                else identifier=momentNumber(ref);
            }
            if(identifier && ![pictures containsObject:identifier])[pictures addObject:identifier];
            if([pictures count]==9)return pictures;
        }
    }
    return pictures;
}
static NSDictionary *momentEntity(id raw,BOOL isComment){
    NSDictionary *item=record(raw);
    NSNumber *identifier=momentNumber([item objectForKey:isComment?@"comment_id":@"moment_id"]) ?: momentNumber([item objectForKey:@"id"]);
    if(!identifier)return nil;
    NSMutableDictionary *out=[NSMutableDictionary dictionaryWithDictionary:item];
    [out setObject:identifier forKey:@"id"];
    NSDictionary *author=record([item objectForKey:@"author"]) ?: record([item objectForKey:@"user"]);
    NSNumber *person=momentNumber([author objectForKey:@"user_id"]) ?: momentNumber([author objectForKey:@"uid"]) ?: momentNumber([item objectForKey:@"user_id"]) ?: momentNumber([item objectForKey:@"uid"]);
    if(!author)[out removeObjectForKey:@"author"];
    if(author || person){
        NSMutableDictionary *profile=[NSMutableDictionary dictionaryWithDictionary:author ?: [NSDictionary dictionary]];
        if(person)[profile setObject:person forKey:@"user_id"];
        NSString *name=field(author,@"nickname") ?: field(author,@"display_name") ?: field(author,@"username");
        if(name)[profile setObject:name forKey:@"nickname"];
        [out setObject:profile forKey:@"author"];
    }
    NSString *text=field(item,@"body") ?: field(item,@"text") ?: field(item,@"content");
    if(text)[out setObject:text forKey:@"body"];
    if(![out objectForKey:@"created_at"] && [item objectForKey:@"ts"])[out setObject:[item objectForKey:@"ts"] forKey:@"created_at"];
    if(isComment)return out;
    if(![[out objectForKey:@"comments"] isKindOfClass:[NSArray class]])[out removeObjectForKey:@"comments"];
    NSArray *pictures=momentPictures(item);
    if([pictures count])[out setObject:pictures forKey:@"media_ids"];
    NSArray *comments=[item objectForKey:@"comments"];
    if([comments isKindOfClass:[NSArray class]]){
        NSMutableArray *clean=[NSMutableArray arrayWithCapacity:[comments count]];
        NSMutableSet *seen=[NSMutableSet set];
        for(id row in comments){
            NSDictionary *comment=momentEntity(row,YES);
            NSNumber *key=[comment objectForKey:@"id"];
            if(!key || [seen containsObject:key])continue;
            [seen addObject:key];[clean addObject:comment];
        }
        [out setObject:clean forKey:@"comments"];
        [out setObject:[NSNumber numberWithLongLong:MAX((long long)[clean count],number([item objectForKey:@"comment_count"]))] forKey:@"comment_count"];
    }
    if(!likeField(item,NO) && [[item objectForKey:@"likes"] isKindOfClass:[NSArray class]])
        [out setObject:[NSNumber numberWithUnsignedInteger:[[item objectForKey:@"likes"] count]] forKey:@"like_count"];
    return out;
}
static NSDictionary *momentPage(NSDictionary *raw) {
    if(!record(raw))return nil;
    NSArray *list=[raw objectForKey:@"moments"];
    if(![list isKindOfClass:[NSArray class]])list=[raw objectForKey:@"items"];
    if(![list isKindOfClass:[NSArray class]])list=[raw objectForKey:@"feed"];
    if(![list isKindOfClass:[NSArray class]])return nil;
    NSMutableArray *posts=[NSMutableArray arrayWithCapacity:[list count]];
    NSMutableSet *keys=[NSMutableSet set];
    for(id obj in list){
        NSDictionary *post=momentEntity(obj,NO);
        NSNumber *key=[post objectForKey:@"id"];
        if(!key)return nil; // a broken response cannot erase a valid local page
        if([keys containsObject:key])continue;
        [keys addObject:key];[posts addObject:post];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:posts,@"moments",[NSNumber numberWithBool:number([raw objectForKey:@"has_more"])!=0],@"has_more",nil];
}
static NSDictionary *postWithID(NSDictionary *page,long long identifier){
    for(NSDictionary *post in [page objectForKey:@"moments"])
        if(number([post objectForKey:@"id"])==identifier)return post;
    return nil;
}
// Replace only records already known to the other scope. Never inject an
// unrelated user's public posts into the friends timeline.
static NSDictionary *mergeKnownPosts(NSDictionary *cache,NSArray *fresh){
    if(!cache || ![fresh count])return cache;
    NSMutableDictionary *updates=[NSMutableDictionary dictionaryWithCapacity:[fresh count]];
    for(NSDictionary *post in fresh)[updates setObject:post forKey:momentNumber([post objectForKey:@"id"])];
    NSArray *list=[cache objectForKey:@"moments"];
    NSMutableArray *copy=nil;
    for(NSUInteger i=0;i<[list count];i++){
        NSDictionary *old=[list objectAtIndex:i];
        NSDictionary *post=[updates objectForKey:momentNumber([old objectForKey:@"id"])];
        if(!post || [old isEqual:post])continue;
        if(!copy)copy=[NSMutableArray arrayWithArray:list];
        [copy replaceObjectAtIndex:i withObject:post];
    }
    if(!copy)return cache;
    NSMutableDictionary *result=[NSMutableDictionary dictionaryWithDictionary:cache];
    [result setObject:copy forKey:@"moments"];
    return result;
}
static BOOL OCValidCursor(id value) {
    // Accept decimal strings from older cached metadata, but never coerce
    // invalid values or overflows to a valid sync position.
    if([value isKindOfClass:[NSNumber class]])
        return number(value)>=0 && [value isEqualToNumber:[NSNumber numberWithLongLong:number(value)]];
    if(![value isKindOfClass:[NSString class]] || ![value length] || [value length]>19)return NO;
    for(NSUInteger i=0;i<[value length];i++) {
        unichar c=[value characterAtIndex:i]; if(c<'0' || c>'9')return NO;
    }
    return [value length]<19 || [value compare:@"9223372036854775807"]!=NSOrderedDescending;
}
static long long OCEventChat(NSDictionary *event,NSDictionary *payload) {
    long long outer=number([event objectForKey:@"chat_id"]), inner=number([payload objectForKey:@"chat_id"]);
    if(outer>0 && inner>0 && outer!=inner)return 0;
    return outer>0?outer:inner;
}
static void OCRecordMembership(NSMutableSet *left,int kind,long long cid) {
    if(!left || cid<=0)return;
    NSNumber *key=[NSNumber numberWithLongLong:cid];
    if(kind==6)[left addObject:key];
    else if(kind==5)[left removeObject:key];
}
static void OCApplyDialogChange(NSMutableDictionary *dialogs,NSNumber *key,int kind,NSDictionary *payload) {
    NSDictionary *entry=[dialogs objectForKey:key];
    if(!entry)return;
    NSMutableDictionary *updated=nil;
    if(kind==7){
        for(NSString *name in [NSArray arrayWithObjects:@"muted",@"mute_until",@"muted_until",@"folded",nil]){
            id value=[payload objectForKey:name];
            if(!value || value==[NSNull null] || [value isEqual:[entry objectForKey:name]]) continue;
            if(!updated)updated=[NSMutableDictionary dictionaryWithDictionary:entry];
            [updated setObject:value forKey:name];
        }
    } else if(kind==2 || kind==3){
        NSString *name=kind==2?@"read_seq":@"outbox_read_seq";
        long long seq=number([payload objectForKey:name]), top=number([entry objectForKey:@"top_seq"]);
        if(seq<=0 || seq<number([entry objectForKey:name]))return;
        BOOL clear=kind==2 && top>0 && seq>=top && number([entry objectForKey:@"unread"])>0;
        if(!clear && seq==number([entry objectForKey:name]))return;
        updated=[NSMutableDictionary dictionaryWithDictionary:entry];
        [updated setObject:[NSNumber numberWithLongLong:seq] forKey:name];
        if(clear)[updated setObject:[NSNumber numberWithInt:0] forKey:@"unread"];
    }
    if(updated)[dialogs setObject:updated forKey:key];
}
#endif
