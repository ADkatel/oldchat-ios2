#ifndef OC_DIALOG_PAGE_H
#define OC_DIALOG_PAGE_H
#import "OCRecords.h"
#import "OCSharedWork.h"

// A bookmark belongs to the account's sync metadata. Only the three public
// fields below cross the wire. Keep the first page's high water mark.
static NSDictionary *OCDialogRequest(NSDictionary *state){
    id since=[state objectForKey:@"since_ms"];
    if(!OCValidCursor(since))since=[NSNumber numberWithInt:0];
    NSMutableDictionary *params=[NSMutableDictionary dictionaryWithObjectsAndKeys:since,@"since_ms",
        [NSNumber numberWithInt:200],@"limit",nil];
    NSDictionary *page=record([state objectForKey:@"dialog_page"]);
    if(page && number([page objectForKey:@"base"])==number(since))
        [params setObject:page forKey:@"_page"];
    return params;
}

static NSDictionary *OCReadDialogSlice(id channel,NSDictionary *params,NSString *ticket,NSTimeInterval now){
    NSDictionary *page=record([params objectForKey:@"_page"]);
    long long base=number([params objectForKey:@"since_ms"]);
    long long start=number([page objectForKey:@"before"]), cursor=start;
    long long high=number([page objectForKey:@"head"]);
    double wait=[[page objectForKey:@"retry"] doubleValue]-now;
    NSMutableDictionary *out=[NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithLongLong:base],@"_base",[NSNumber numberWithLongLong:start],@"_start",
        [NSNumber numberWithLongLong:high],@"_head",nil];
    if(wait>0 && wait<=61){
        [out setObject:[NSArray array] forKey:@"dialogs"];
        [out setObject:[NSNumber numberWithBool:YES] forKey:@"_deferred"];
        return out;
    }
    // A timestamp-only API cannot enumerate >limit peers at the same
    // boundary. After a cooldown restart at the head without skipping a tie.
    if(number([page objectForKey:@"stalled"])){cursor=0;high=0;}
    NSMutableDictionary *rows=[NSMutableDictionary dictionary];
    int budget=base>0?3:1;
    BOOL more=NO,stalled=NO;
    for(int n=0;n<budget;n++){
        NSMutableDictionary *p=[NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithLongLong:base],@"since_ms",[NSNumber numberWithInt:200],@"limit",nil];
        if(cursor>0)[p setObject:[NSNumber numberWithLongLong:cursor] forKey:@"before_ms"];
        NSDictionary *reply=record([channel call:@"dialogs.get" params:p token:ticket]);
        if(!reply)return nil;
        id list=[reply objectForKey:@"dialogs"] ?: [reply objectForKey:@"items"];
        long long ms=number([reply objectForKey:@"server_ms"]);
        id flag=[reply objectForKey:@"has_more"];
        if(flag && ![flag isKindOfClass:[NSNumber class]])return nil;
        more=number(flag)!=0;
        if(![list isKindOfClass:[NSArray class]]){
            if(!cursor && base>0 && ms>0 && !more && (!list || list==[NSNull null]))list=[NSArray array];
            else return nil;
        }
        if([list count]>200 || (ms>0 && (ms<base || ms<high)))return nil;
        // A full legacy page without a terminal flag does not prove EOF.
        if(!flag && [list count]==200)more=YES;
        if(!high)high=ms;
        long long oldest=0;
        for(id raw in list){
            NSDictionary *row=record(raw);
            long long cid=number([row objectForKey:@"chat_id"] ?: [row objectForKey:@"id"]);
            if(cid<=0)return nil;
            long long time=number([row objectForKey:@"activity_ms"]);
            if(time>0 && (!oldest || time<oldest))oldest=time;
            NSNumber *key=[NSNumber numberWithLongLong:cid];
            NSDictionary *prior=[rows objectForKey:key];
            if(!prior || time>=number([prior objectForKey:@"activity_ms"]))[rows setObject:row forKey:key];
        }
        if(!more)break;
        // Re-read the boundary millisecond. Do not skip any rows tied
        // with the last item and never mark a stationary cursor complete.
        if(high<=0 || oldest<=0 || oldest>=9007199254740991LL || (cursor && oldest+1>=cursor)){
            stalled=YES;break;
        }
        cursor=oldest+1;
    }
    [out setObject:[rows allValues] forKey:@"dialogs"];
    [out setObject:[NSNumber numberWithLongLong:high] forKey:@"server_ms"];
    if(more){
        NSDictionary *next=[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithLongLong:base],@"base",[NSNumber numberWithLongLong:high],@"head",
            [NSNumber numberWithLongLong:cursor],@"before",[NSNumber numberWithBool:stalled],@"stalled",
            [NSNumber numberWithDouble:now+(stalled?60:(base?0:11))],@"retry",nil];
        [out setObject:next forKey:@"_next"];
        [out setObject:[NSNumber numberWithBool:YES] forKey:@"has_more"];
    }
    return out;
}
// A manual refresh can race the foreground poll. Join identical requests,
// including the same bookmark. Never persist the ticket as part of a page.
static NSDictionary *OCDialogSlice(id channel,NSDictionary *params,NSString *ticket,NSTimeInterval now){
    NSArray *key=[NSArray arrayWithObjects:@"dialogs.get",ticket ?: @"",params,nil];
    BOOL owner;
    NSArray *job=OCJoinFlight(key,&owner);
    if(owner){
        NSDictionary *result=nil;
        NSException *failure=nil;
        @try{result=OCReadDialogSlice(channel,params,ticket,now);}
        @catch(NSException *ex){failure=[[ex retain] autorelease];}
        @finally{OCFinishFlight(key,job,result,failure);}
    }
    return OCWaitFlight(job);
}
static BOOL OCDialogMatches(NSDictionary *state,NSDictionary *slice){
    if(![slice objectForKey:@"_base"])return YES; // legacy durable delivery
    NSDictionary *page=record([OCDialogRequest(state) objectForKey:@"_page"]);
    return number([slice objectForKey:@"_base"])==number([state objectForKey:@"since_ms"]) &&
           number([slice objectForKey:@"_start"])==number([page objectForKey:@"before"]) &&
           number([slice objectForKey:@"_head"])==number([page objectForKey:@"head"]);
}
// Call only after the dialog snapshot has been saved. A failed metadata
// write leaves the original checkpoint untouched and the slice replayable.
static NSDictionary *OCDialogCheckpoint(NSDictionary *state,NSDictionary *slice){
    if(!OCDialogMatches(state,slice) || number([slice objectForKey:@"_deferred"]))return nil;
    NSDictionary *next=record([slice objectForKey:@"_next"]);
    if(number([slice objectForKey:@"has_more"]) && !next)return nil;
    NSMutableDictionary *updated=[NSMutableDictionary dictionaryWithDictionary:state];
    if(next)[updated setObject:next forKey:@"dialog_page"];
    else {
        [updated removeObjectForKey:@"dialog_page"];
        long long ms=number([slice objectForKey:@"server_ms"]);
        if(!number([slice objectForKey:@"more_events"]) && ms>number([state objectForKey:@"since_ms"]))
            [updated setObject:[NSNumber numberWithLongLong:ms] forKey:@"since_ms"];
    }
    return [updated isEqual:state]?nil:updated;
}
#endif
