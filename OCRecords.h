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
// -1 is a non-person row. An unknown or hidden status still gets a gray dot.
static int OCDialogLamp(BOOL messages,NSDictionary *row,NSDictionary *contact,BOOL offline) {
    if(!messages || number([row objectForKey:@"type"])==2 ||
       (number([row objectForKey:@"chat_id"])<=0 && number([row objectForKey:@"peer_user_id"])<=0))return -1;
    if(offline)return 0;
    NSString *mode=field(contact,@"presence_mode") ?: field(row,@"presence_mode");
    NSString *status=field(contact,@"presence_status") ?: field(contact,@"presence") ?: field(row,@"presence_status");
    if([mode isEqual:@"invisible"] || [status isEqual:@"invisible"])return 0;
    if([status isEqual:@"busy"] || [status isEqual:@"Busy"] || [status isEqual:@"忙碌"])return 2;
    BOOL online=[status isEqual:@"online"] || [status isEqual:@"Online"] || [status isEqual:@"在线"];
    if(!status)online=number([contact objectForKey:@"is_online"] ?: [row objectForKey:@"is_online"])!=0;
    return online?([mode isEqual:@"busy"]?2:1):0;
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
// Cursors are exclusive, monotonically decreasing IDs. Notifications may
// omit next_before_id, in which case Android uses the last notification ID.
static long long serviceCursor(NSDictionary *result,long long prior,long long fallback){
    if(!number([result objectForKey:@"has_more"]))return 0;
    id supplied=[result objectForKey:@"next_before_id"];
    long long next=supplied?number(supplied):fallback;
    return next>0 && (!prior || next<prior)?next:0;
}
static BOOL reportAccess(NSDictionary *result,NSString *capability){
    id flag=[result objectForKey:capability];
    if(!flag && [capability isEqual:@"can_review_appeals"])flag=[record([result objectForKey:@"stats"]) objectForKey:capability];
    return number(flag)==1;
}
static NSNumber *momentNumber(id value) {
    return number(value)>0?[NSNumber numberWithLongLong:number(value)]:nil;
}
// Only publish a stable public media reference. The short-lived download
// URL (including query credentials) is never part of a social post.
static NSString *publicImageRef(NSNumber *mid,NSDictionary *response) {
    if(number(mid)<=0)return nil;
    NSString *canonical=[NSString stringWithFormat:@"ocmedia://pub/%lld/orig",number(mid)];
    NSString *ref=field(response,@"media_ref");
    return [ref isEqual:canonical]?ref:canonical;
}
static NSDictionary *draftPayload(NSDictionary *draft,NSArray *ids,NSArray *refs,BOOL report){
    if([ids count]>9 || [ids count]!=[[draft objectForKey:@"photos"] count])return nil;
    if(!report && [ids count]!=[refs count])return nil;
    NSMutableDictionary *params=[NSMutableDictionary dictionaryWithDictionary:draft];
    [params removeObjectForKey:@"photos"];
    [params removeObjectForKey:@"media_urls"];
    [params removeObjectForKey:@"media_ids"];
    for(NSUInteger i=0;i<[ids count];i++){
        id mid=[ids objectAtIndex:i];
        if(number(mid)<=0 || (!report && ![[refs objectAtIndex:i] isEqual:publicImageRef(mid,nil)]))return nil;
    }
    if([ids count]){
        [params setObject:ids forKey:report?@"screenshots":@"media_ids"];
        if(!report)[params setObject:refs forKey:@"media_urls"];
    }
    return params;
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
                id ref=obj?(field(obj,@"media_ref") ?: field(obj,@"url") ?: field(obj,@"original_url") ?: field(obj,@"src") ?: field(obj,@"thumb_url")):raw;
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
    else [out removeObjectForKey:@"media_ids"];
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
static NSDictionary *singleMomentPage(NSDictionary *raw,long long expected) {
    NSDictionary *post=record([record(raw) objectForKey:@"moment"]) ?: record(raw);
    long long found=number([post objectForKey:@"moment_id"] ?: [post objectForKey:@"id"]);
    if(expected<=0 || found!=expected)return nil;
    return pair(@"moments",[NSArray arrayWithObject:post]);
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
static int momentAudience(id raw) {
    if(![raw isKindOfClass:[NSNumber class]] && ![raw isKindOfClass:[NSString class]])return -1;
    NSString *s=[raw description];
    return [s isEqual:@"0"]?0:([s isEqual:@"1"]?1:([s isEqual:@"2"]?2:-1));
}
static BOOL ownMoment(NSDictionary *item,long long user){
    return user>0 && number([item objectForKey:@"id"])>0 &&
           number([record([item objectForKey:@"author"]) objectForKey:@"user_id"])==user;
}
static BOOL confirmMomentAudience(NSDictionary *reply,long long target,int requested){
    if(!record(reply) || target<=0 || requested<0 || requested>2)return NO;
    if(([reply objectForKey:@"ok"] && !number([reply objectForKey:@"ok"])) ||
       ([reply objectForKey:@"success"] && !number([reply objectForKey:@"success"])))return NO;
    NSDictionary *item=record([reply objectForKey:@"moment"]) ?: reply;
    id mid=[item objectForKey:@"moment_id"] ?: [item objectForKey:@"id"];
    id visibility=[item objectForKey:@"visibility"];
    return (!mid || number(mid)==target) && (!visibility || momentAudience(visibility)==requested);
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
// Only merge complete, authenticated post events. Never treat a comment's id
// or a preview snippet as a post. Unknown events cannot insert into a feed.
static NSDictionary *OCApplyPostEvent(NSDictionary *cache,NSDictionary *payload,long long authorScope){
    NSString *type=field(payload,@"event");
    if(!cache || !([type hasPrefix:@"moment."] || [type hasPrefix:@"moment_"] || [type hasPrefix:@"moments."]))return cache;
    NSDictionary *post=momentEntity([payload objectForKey:@"moment"],NO);
    long long explicitID=number([payload objectForKey:@"moment_id"]);
    long long mid=number([post objectForKey:@"id"]);
    if(mid && explicitID && mid!=explicitID)return cache;
    if(!mid)mid=explicitID;
    if(mid<=0)return cache;
    BOOL remove=[type hasSuffix:@"deleted"] && [type rangeOfString:@"comment"].location==NSNotFound;
    NSArray *old=[cache objectForKey:@"moments"];
    NSDictionary *existing=postWithID(cache,mid);
    if(remove){
        if(!existing)return cache;
    }else{
        long long author=number([[post objectForKey:@"author"] objectForKey:@"user_id"]);
        if(!author || (authorScope && authorScope!=author) || (![post objectForKey:@"body"] && ![post objectForKey:@"media_ids"]))return cache;
        if(existing){
            NSMutableDictionary *updated=[NSMutableDictionary dictionaryWithDictionary:existing];
            [updated addEntriesFromDictionary:post];
            return mergeKnownPosts(cache,[NSArray arrayWithObject:updated]);
        }
        if(![type hasSuffix:@"created"] || [type rangeOfString:@"comment"].location!=NSNotFound || ([old count] && mid<=number([[old objectAtIndex:0] objectForKey:@"id"])))return cache;
    }
    NSMutableArray *items=[NSMutableArray arrayWithArray:old];
    if(remove)[items removeObjectIdenticalTo:existing];else [items insertObject:post atIndex:0];
    NSMutableDictionary *updated=[NSMutableDictionary dictionaryWithDictionary:cache];
    if([items count]>100){[items removeLastObject];[updated setObject:[NSNumber numberWithBool:YES] forKey:@"has_more"];}
    [updated setObject:items forKey:@"moments"];
    return updated;
}
#endif
