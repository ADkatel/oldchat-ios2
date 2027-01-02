#ifndef OC_RECORDS_H
#define OC_RECORDS_H
#import "OCMessagePolicy.h"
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
    return mid>0?mid:0;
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
static BOOL isRecalled(NSDictionary *row) { return OCMessageRecalled(row); }
// The database and live window are ordered by sequence. A late read must
// not undo a recall or local deletion. Otherwise keep the live object and
// its presentation caches. The high-water mark still comes from storage.
static NSArray *OCMergeOpeningRows(NSArray *saved,NSArray *live,BOOL *needsLatest){
    if(![live count])return saved;
    NSUInteger i=0,j=0,n=[saved count],m=[live count];
    NSMutableArray *merged=[NSMutableArray arrayWithCapacity:n+m];
    while(i<n && j<m){
        NSDictionary *a=[saved objectAtIndex:i],*b=[live objectAtIndex:j];
        long long x=number([a objectForKey:@"seq"]),y=number([b objectForKey:@"seq"]);
        if(x<y){[merged addObject:a];i++;}
        else if(y<x){
            [merged addObject:b];j++;
            if(y>0)*needsLatest=YES;
        }else{
            BOOL preserve=OCKeepStoredMessage(a,b);
            [merged addObject:preserve?a:b];i++;j++;
        }
    }
    while(i<n)[merged addObject:[saved objectAtIndex:i++]];
    while(j<m){
        NSDictionary *b=[live objectAtIndex:j++];
        if(number([b objectForKey:@"seq"])>0)*needsLatest=YES;
        [merged addObject:b];
    }
    return merged;
}
// The latest server slice may be much shorter than the requested window.
// Keep adjacent predecessors only, never stitch two disconnected islands.
// Missing payloads are different from explicit, empty terminal pages.
typedef enum {
    OCPageMalformed, OCPageRows, OCPageEmptyLatest, OCPageEndOlder,
    OCPageEmptyAfter, OCPageMissingTarget
} OCPageMode;
static OCPageMode OCHistoryPageMode(NSDictionary *reply,NSString *dir,long long anchor){
    id items=[reply objectForKey:@"messages"] ?: [reply objectForKey:@"items"];
    if(![items isKindOfClass:[NSArray class]])return OCPageMalformed;
    BOOL before=[dir isEqual:@"before"];
    id more=[reply objectForKey:before?@"has_more_before":@"has_more_after"];
    if(more && ![more isKindOfClass:[NSNumber class]])return OCPageMalformed;
    if([items count])return OCPageRows;
    if([dir isEqual:@"around"])return OCPageMissingTarget;
    if(![more isKindOfClass:[NSNumber class]] || [more boolValue])return OCPageMalformed;
    if(!before)return OCPageEmptyAfter;
    return anchor>0?OCPageEndOlder:OCPageEmptyLatest;
}
static BOOL OCEmptyNeedsRetry(OCPageMode mode,long long top,long long cursor,BOOL pending){
    return (mode==OCPageEmptyLatest || mode==OCPageEmptyAfter) && (top>cursor || pending);
}
static BOOL OCBeforeTouchesAnchor(NSArray *items,long long anchor){
    if(anchor<=1 || ![items count])return YES;
    for(NSDictionary *item in items)
        if(number([record(item) objectForKey:@"seq"])==anchor-1)return YES;
    return NO;
}
static NSMutableArray *OCLatestWindow(NSArray *priorRows,NSArray *incoming,NSUInteger limit,
                              BOOL more,BOOL *preservedNewer) {
    *preservedNewer=NO;
    if(!limit)return [NSMutableArray array];
    if(![incoming count]){
        NSUInteger count=MIN([priorRows count],limit);
        return count?[NSMutableArray arrayWithArray:[priorRows subarrayWithRange:NSMakeRange([priorRows count]-count,count)]]:[NSMutableArray array];
    }
    long long first=[incoming count]?number([[incoming objectAtIndex:0] objectForKey:@"seq"]):0;
    long long last=number([[incoming lastObject] objectForKey:@"seq"]);
    NSMutableDictionary *bySeq=[NSMutableDictionary dictionaryWithCapacity:[priorRows count]];
    for(NSDictionary *row in priorRows){
        long long seq=number([row objectForKey:@"seq"]);
        if(seq>0)[bySeq setObject:row forKey:[NSNumber numberWithLongLong:seq]];
    }
    long long start=first;
    NSUInteger spare=[incoming count]<limit?limit-[incoming count]:0;
    while(more && spare && start>1 && [bySeq objectForKey:[NSNumber numberWithLongLong:start-1]]){
        start--;spare--;
    }
    NSMutableArray *fresh=[NSMutableArray arrayWithCapacity:limit];
    for(long long seq=start;seq<first;seq++)
        [fresh addObject:[bySeq objectForKey:[NSNumber numberWithLongLong:seq]]];
    for(NSDictionary *row in incoming){
        id old=[bySeq objectForKey:[NSNumber numberWithLongLong:number([row objectForKey:@"seq"])]];
        [fresh addObject:(old && (OCKeepStoredMessage(old,row) || [old isEqual:row]))?old:row];
    }
    for(NSDictionary *row in priorRows){
        if(number([row objectForKey:@"seq"])<=last)continue;
        [fresh addObject:row];*preservedNewer=YES;
    }
    if([fresh count]>limit)[fresh removeObjectsInRange:NSMakeRange(0,[fresh count]-limit)];
    return fresh;
}
// Only fill a missing part of the initial window. Older browsing stays explicit.
static NSUInteger OCOpeningFillLimit(NSUInteger count,long long first,NSUInteger target,BOOL more,BOOL attempted){
    if(attempted || !more || !count || count>=target || first<=1)return 0;
    return (NSUInteger)MIN((long long)(target-count),first-1);
}
static id messageSender(NSDictionary *row) {
    id value=[row objectForKey:@"sender_id"];
    if(number(value)>0)return value;
    value=[row objectForKey:@"from_uid"];if(number(value)>0)return value;
    value=[row objectForKey:@"sender_user_id"];if(number(value)>0)return value;
    NSDictionary *sender=record([row objectForKey:@"sender"]);
    value=[sender objectForKey:@"user_id"];
    return number(value)>0?value:[sender objectForKey:@"id"];
}
static BOOL OCSystemMessage(NSDictionary *row) {
    if(isRecalled(row) || number([row objectForKey:@"type"])==6)return YES;
    NSString *kind=field(row,@"msg_type") ?: field(row,@"message_type") ?: field(row,@"type");
    return [kind isEqual:@"system"] || [kind isEqual:@"service"];
}
// A selection owns positive sequence numbers for exactly one conversation.
// Cached plist strings and numeric live updates must identify the same row.
static inline NSNumber *OCSelectionID(NSDictionary *row,long long cid){
    if(cid<=0 || !record(row) || number([row objectForKey:@"local_removed"]) || OCSystemMessage(row))return nil;
    if([row objectForKey:@"chat_id"] && number([row objectForKey:@"chat_id"])!=cid)return nil;
    long long seq=number([row objectForKey:@"seq"]);
    return seq>0?[NSNumber numberWithLongLong:seq]:nil;
}
static inline BOOL OCToggleMessage(NSMutableSet *ids,NSDictionary *row,long long cid,BOOL hidden){
    if(!ids || hidden)return NO;
    NSNumber *seq=OCSelectionID(row,cid);
    if(!seq)return NO;
    if([ids containsObject:seq])[ids removeObject:seq];
    else if([ids count]<20)[ids addObject:seq];
    else return NO;
    return YES;
}
// Evidence and report targets are different sets. Use the first selected message
// from each eligible sender, in display order, independent of NSSet ordering.
static NSArray *OCReportCandidates(NSArray *rows,NSSet *selection,long long mine,long long cid){
    if(mine<=0 || cid<=0 || ![selection count] || [selection count]>20)return [NSArray array];
    NSMutableArray *ids=[NSMutableArray array],*targets=[NSMutableArray array];
    NSMutableSet *seen=[NSMutableSet set];
    for(NSDictionary *row in rows){
        if(!record(row))continue;
        id raw=[row objectForKey:@"seq"];
        NSNumber *seq=[NSNumber numberWithLongLong:number(raw)];
        if(number(seq)<=0 || (![selection containsObject:raw] && ![selection containsObject:seq]))continue;
        if([row objectForKey:@"chat_id"] && number([row objectForKey:@"chat_id"])!=cid)continue;
        if(OCSystemMessage(row) || number([row objectForKey:@"local_removed"]) || [ids containsObject:seq])continue;
        [ids addObject:seq];
        NSNumber *from=[NSNumber numberWithLongLong:number(messageSender(row))];
        if(number(from)<=0 || number(from)==mine || [seen containsObject:from])continue;
        [seen addObject:from];
        [targets addObject:[NSDictionary dictionaryWithObjectsAndKeys:from,@"sender",seq,@"target_id",nil]];
    }
    NSMutableArray *result=[NSMutableArray array];
    for(NSDictionary *target in targets){
        [result addObject:[NSDictionary dictionaryWithObjectsAndKeys:[target objectForKey:@"sender"],@"sender",
            [target objectForKey:@"target_id"],@"target_id",[NSNumber numberWithLongLong:cid],@"chat_id",ids,@"message_seqs",nil]];
    }
    return result;
}
static NSDictionary *OCReportRequest(NSDictionary *choice,NSString *reason) {
    return [NSDictionary dictionaryWithObjectsAndKeys:@"message",@"target_type",[choice objectForKey:@"target_id"],@"target_id",
        [choice objectForKey:@"chat_id"],@"chat_id",[choice objectForKey:@"message_seqs"],@"message_seqs",
        @"other",@"category",reason,@"reason",[NSArray array],@"screenshots",[NSNumber numberWithBool:NO],@"submit_to_court",nil];
}
static NSDictionary *messageAtSequence(NSArray *list,long long seq){
    NSUInteger lo=0,hi=[list count];
    while(lo<hi){
        NSUInteger index=lo+(hi-lo)/2;
        NSDictionary *item=[list objectAtIndex:index];
        long long key=number([item objectForKey:@"seq"]);
        if(key==seq)return [item objectForKey:@"local_removed"]?nil:item;
        if(key<seq)lo=index+1;else hi=index;
    }
    return nil;
}
static long long messageMinute(NSDictionary *item){
    long long stamp=number([item objectForKey:@"created_at"]);
    return stamp>100000000000LL?stamp/60000:stamp/60;
}
static inline long long OCMilliseconds(long long stamp){
    return stamp>0 && stamp<100000000000LL?stamp*1000:stamp;
}
// -1 is a collapsed row, 0 means a visible row without a time label.
static inline long long OCNextStamp(long long *last,long long minute,BOOL hidden){
    if(hidden)return -1;
    long long result=minute>0 && minute!=*last?minute:0;
    *last=minute;
    return result;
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
        return strcmp([value objCType],@encode(BOOL))!=0 && number(value)>=0 && [value isEqualToNumber:[NSNumber numberWithLongLong:number(value)]];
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
// A delta can describe a more recent state than a page of replayed events.
// Reads remain monotone. A delayed leave/mute must not undo newer state.
static BOOL OCReplayDialogChange(int kind,BOOL stale,BOOL moreEvents,BOOL inSnapshot){
    if(kind!=5 && kind!=6 && kind!=7)return YES;
    if(stale || (moreEvents && inSnapshot))return NO;
    return YES;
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
