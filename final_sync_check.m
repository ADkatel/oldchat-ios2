// GNUstep-only regression runner, uses no real accounts or network.
#import "OCPlatform.h"
#import "OCRecords.h"
#import "HistoryStore.h"
#include <assert.h>
#include <stdio.h>
#include <unistd.h>
#include <pthread.h>
@interface Fixture : NSObject {
@public int count,group,calls,mediaCalls,mediaItems; BOOL fail,oversize;
}
- (NSDictionary *)call:(NSString *)method params:(NSDictionary *)p token:(NSString *)token;
- (NSDictionary *)ocRawCall:(NSString *)method params:(NSDictionary *)p token:(NSString *)token;
@end
#import "OCDialogPage.h"
#import "OCMediaRequests.h"

static int httpCount;
static NSData *sample(void){return [@"test-only-archive" dataUsingEncoding:NSUTF8StringEncoding];}
// The production hasher is separate. Stub only the equality predicate.
static NSString *miniHash(NSData *d){return [[d isEqual:sample()]?@"a":@"b" stringByPaddingToLength:64 withString:@"0" startingAtIndex:0];}
@interface CIPTransfer : NSObject
@end
@implementation CIPTransfer
- (NSData *)get:(NSString *)url {
    assert([url isEqual:@"fixture"]);
    @synchronized([CIPTransfer class]){httpCount++;}
    usleep(30000);
    return sample();
}
@end
#import "OCArchiveMedia.h"
@implementation Fixture
- (NSDictionary *)call:(NSString *)method params:(NSDictionary *)p token:(NSString *)token {
    if([method isEqual:@"media.getUrls"])return OCResolveMedia(self,p,token);
    assert([method isEqual:@"dialogs.get"]);
    assert([p count]<=3 && ![p objectForKey:@"_page"] && [p objectForKey:@"since_ms"] && number([p objectForKey:@"limit"])==200);
    calls++;
    if(fail)[NSException raise:@"Fixture" format:@"NETWORK_UNAVAILABLE"];
    long long before=number([p objectForKey:@"before_ms"]);
    NSMutableArray *a=[NSMutableArray array];
    BOOL more=NO;
    for(int i=0;i<count;i++){
        int stamp=900000-i/group;
        if(before && stamp>=before)continue;
        if([a count]==200 && !oversize){more=YES;break;}
        [a addObject:@{@"chat_id":@(i+1),@"activity_ms":@(stamp),@"top_seq":@1}];
    }
    return @{@"items":a,@"server_ms":@(1000000+calls),@"has_more":@(more)};
}
- (NSDictionary *)ocRawCall:(NSString *)method params:(NSDictionary *)p token:(NSString *)token {
    NSArray *spec=[p objectForKey:@"items"];
    assert([spec count] && [spec count]<=20 && [method isEqual:@"media.getUrls"]);
    @synchronized(self){mediaCalls++;mediaItems+=[spec count];}
    usleep(70000);
    if(fail)[NSException raise:@"Fixture" format:@"RATE_LIMITED"];
    NSMutableArray *a=[NSMutableArray array];
    [a addObject:@{@"media_id":@777,@"kind":@"orig",@"url":@"wrong"}];
    for(NSDictionary *row in [spec reverseObjectEnumerator]){
        NSMutableDictionary *out=[NSMutableDictionary dictionaryWithDictionary:row];
        [out setObject:@"fixture" forKey:@"url"];
        [a addObject:out];
    }
    return @{@"urls":a};
}
@end

static void pages(NSString *root,int total,int tie,long long base){
    Fixture *rpc=[[[Fixture alloc] init] autorelease];
    rpc->count=total;rpc->group=tie;
    NSMutableSet *ids=[NSMutableSet set];
    NSString *path=[root stringByAppendingPathComponent:@"cursor.plist"];
    assert([@{@"since_ms":@(base)} writeToFile:path atomically:YES]);
    int slices=0,largest=0;
    while(++slices<100){
        NSAutoreleasePool *pagePool=[NSAutoreleasePool new];
        NSDictionary *state=[NSDictionary dictionaryWithContentsOfFile:path];
        NSDictionary *params=OCDialogRequest(state);
        assert(number([params objectForKey:@"since_ms"])==base);
        if(slices==2){
            rpc->fail=YES;
            @try{OCDialogSlice(rpc,params,@"fake",slices*15);assert(0);}@catch(NSException *e){assert([[e reason] isEqual:@"NETWORK_UNAVAILABLE"]);}
            rpc->fail=NO;
            assert([state isEqual:[NSDictionary dictionaryWithContentsOfFile:path]]);
        }
        NSDictionary *slice=OCDialogSlice(rpc,params,@"fake",slices*15);
        assert(slice);
        int rows=(int)[[slice objectForKey:@"dialogs"] count];
        largest=MAX(largest,rows);
        assert(rows<=(base?600:200));
        for(NSDictionary *item in [slice objectForKey:@"dialogs"])[ids addObject:[item objectForKey:@"chat_id"]];
        NSDictionary *next=OCDialogCheckpoint(state,slice);
        assert(next && [next writeToFile:path atomically:YES]);
        assert(!OCDialogMatches(next,slice));
        if(![next objectForKey:@"dialog_page"]){
            assert(number([next objectForKey:@"since_ms"])==1000001);
            [pagePool drain];break;
        }
        if(!base){
            int calls=rpc->calls;
            NSDictionary *deferred=OCDialogSlice(rpc,OCDialogRequest(next),@"fake",slices*15+1);
            assert(rpc->calls==calls && !OCDialogCheckpoint(next,deferred));
        }
        [pagePool drain];
    }
    assert(slices<100 && [ids count]==(NSUInteger)total);
    printf("PASS dialogs %d/%d tie=%d base=%lld slices=%d maxSlice=%d, disk restart, interrupted retry, stale delivery\n",(int)[ids count],total,tie,base,slices,largest);
}
static void ties(void){
    Fixture *rpc=[[[Fixture alloc] init] autorelease];
    rpc->count=401;rpc->group=401;
    NSDictionary *state=@{@"since_ms":@20};
    NSDictionary *slice=OCDialogSlice(rpc,OCDialogRequest(state),@"fake",100);
    NSDictionary *next=OCDialogCheckpoint(state,slice);
    assert(number([[next objectForKey:@"dialog_page"] objectForKey:@"stalled"]) && number([next objectForKey:@"since_ms"])==20);
    assert(rpc->calls==2);
    assert(!OCDialogCheckpoint(next,OCDialogSlice(rpc,OCDialogRequest(next),@"fake",130)));
    assert(rpc->calls==2);
    rpc->oversize=YES;
    assert(!OCDialogSlice(rpc,OCDialogRequest(state),@"fake",200));
    puts("PASS 401 identical timestamps: stop after two requests, no cursor skip, no retry during cooldown, oversize rejected");
}

typedef struct {Fixture *rpc; NSString *dir; int variant; BOOL failed;} Task;
static void *worker(void *ctx){
    Task *t=ctx;
    NSAutoreleasePool *p=[NSAutoreleasePool new];
    @try{
        if(t->dir){
            assert([OCArchiveBytes(t->rpc,t->dir,14,miniHash(sample()),[sample() length],@"store") isEqual:sample()]);
        }else{
            NSString *account=t->variant==2?@"other":@"session";
            NSNumber *scope=t->variant==3?@8:@7;
            NSDictionary *one=@{@"media_id":@10,@"kind":@"thumb"};
            NSDictionary *two=@{@"media_id":@11,@"kind":@"thumb"};
            NSDictionary *three=@{@"media_id":@10,@"kind":@"orig"};
            NSArray *items=t->variant==1?@[one,three]:@[one,two,one];
            NSDictionary *result=OCResolveMedia(t->rpc,@{@"chat_id":scope,@"items":items},account);
            NSArray *urls=[result objectForKey:@"urls"];
            assert([urls count]==2);
            for(int i=0;i<2;i++){
                NSDictionary *link=[urls objectAtIndex:i];
                assert([field(link,@"url") isEqual:@"fixture"]);
                assert([field(link,@"kind") isEqual:field([items objectAtIndex:i],@"kind")]);
                assert([[link objectForKey:@"media_id"] isEqual:[[items objectAtIndex:i] objectForKey:@"media_id"]]);
            }
        }
    }@catch(NSException *e){t->failed=YES;}
    [p drain];return NULL;
}
static void workers(Task *tasks,int n){
    pthread_t threads[10];
    for(int i=0;i<n;i++)assert(!pthread_create(&threads[i],NULL,worker,&tasks[i]));
    for(int i=0;i<n;i++)assert(!pthread_join(threads[i],NULL));
    assert(![ocFlights count]);
}
static void media(NSString *root){
    Fixture *rpc=[[[Fixture alloc] init] autorelease];
    Task set[8]={0};
    for(int i=0;i<8;i++){set[i].rpc=rpc;set[i].variant=i%2;}
    workers(set,8);
    for(int i=0;i<8;i++)assert(!set[i].failed);
    assert(rpc->mediaCalls==2 && rpc->mediaItems==3);
    printf("PASS 8 concurrent mixed batches, 3 distinct keys, %d RPCs, %d URL items, reversed reply and foreign item\n",rpc->mediaCalls,rpc->mediaItems);
    set[1].variant=2;set[2].variant=3;
    int count=rpc->mediaItems;
    workers(set,3);
    assert(rpc->mediaItems-count==6);
    rpc->fail=YES;set[1].variant=0;
    count=rpc->mediaCalls;workers(set,2);
    assert(set[0].failed && set[1].failed && rpc->mediaCalls==count+1);
    rpc->fail=NO;set[0].failed=NO;worker(&set[0]);assert(!set[0].failed);
    puts("PASS session and scope isolation, shared exception and retry");
    NSString *path=[root stringByAppendingPathComponent:@"acct1"];
    for(int i=0;i<8;i++){set[i].dir=path;set[i].failed=NO;}
    count=rpc->mediaCalls;
    workers(set,8);
    for(int i=0;i<8;i++)assert(!set[i].failed);
    worker(&set[0]);assert(httpCount==1 && rpc->mediaCalls==count+1);
    puts("PASS 8 store readers plus warm reopen: 1 URL item and 1 GET");
    assert([[@"damaged" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:OCArchivePath(path,14) atomically:YES]);
    worker(&set[0]);assert(httpCount==2);
    set[0].dir=[root stringByAppendingPathComponent:@"acct2"];
    worker(&set[0]);assert(httpCount==3);
    puts("PASS damaged file fetched again and account folders isolated");
}
static void empty(NSString *root){
    NSString *path=[root stringByAppendingPathComponent:@"history.sqlite"];
    NSString *err=nil;
    HistoryStore *db=[[HistoryStore alloc] initWithPath:path error:&err];
    NSArray *prior=@[@{@"seq":@15,@"type":@1},@{@"seq":@16,@"type":@1}];
    assert([db storePage:prior chat:8 direction:@"before" anchor:0 hasMore:YES error:&err]);
    NSDictionary *blank=@{@"messages":@[],@"has_more_before":@(NO)};
    assert(OCHistoryPageMode(blank,@"before",0)==OCPageEmptyLatest);
    assert(OCHistoryPageMode(blank,@"before",15)==OCPageEndOlder);
    assert(OCHistoryPageMode(blank,@"around",20)==OCPageMissingTarget);
    assert((OCHistoryPageMode(@{@"messages":@[],@"has_more_after":@(NO)},@"after",16)==OCPageEmptyAfter));
    assert((OCHistoryPageMode(@{@"messages":@[],@"has_more_before":@(YES)},@"before",0)==OCPageMalformed));
    assert(OCHistoryPageMode(@{@"has_more_before":@(NO)},@"before",0)==OCPageMalformed);
    assert(OCHistoryPageMode(@{@"messages":@[]},@"before",0)==OCPageMalformed);
    assert((OCHistoryPageMode(@{@"messages":prior,@"has_more_before":@"unknown"},@"before",0)==OCPageMalformed));
    assert(!OCEmptyNeedsRetry(OCPageEmptyLatest,0,0,NO));
    assert(OCEmptyNeedsRetry(OCPageEmptyAfter,19,16,NO));
    assert(OCEmptyNeedsRetry(OCPageEmptyLatest,16,16,YES));
    BOOL newer=YES;
    assert([OCLatestWindow(prior,@[],100,NO,&newer) isEqual:prior] && !newer);
    assert([db storePage:@[] chat:8 direction:@"before" anchor:15 hasMore:NO error:&err]);
    [db release];db=[[HistoryStore alloc] initWithPath:path error:&err];
    assert([db isHistoryStart:15 chat:8 error:&err]);
    assert(![db isHistoryStart:16 chat:8 error:&err]);
    assert([[db coveredMessagesThrough:16 chat:8 limit:100 error:&err] isEqual:prior]);
    assert(!err);[db release];
    puts("PASS history empty/latest/older/around/after, malformed shapes, concurrent rows retained, SQLite end and reopen");
}
int main(int argc,char **argv){
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    assert(argc==2);NSString *root=[NSString stringWithUTF8String:argv[1]];
    pages(root,5203,23,125);
    pages(root,4215,11,0);
    ties();empty(root);media(root);
    [pool drain];return 0;
}
