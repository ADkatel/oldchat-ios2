// Local acceptance tests for the same storage, merge and layout code used on device.
#import "OCPlatform.h"
#import "OCRecords.h"
#import "HistoryStore.h"
#include "SyncPolicy.h"
#include <stdio.h>
#include <assert.h>
static NSArray *series(int a,int b){
    NSMutableArray *rows=[NSMutableArray array];
    for(int i=a;i<=b;i++)[rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:i],@"seq",[NSNumber numberWithInt:1],@"type",nil]];
    return rows;
}
static void expectRange(NSArray *items,int first,int last){
    assert([items count]==(NSUInteger)(last-first+1));
    int n=first;
    for(NSDictionary *m in items)assert(number([m objectForKey:@"seq"])==n++);
}
static void checkFrames(void){
    const int widths[]={320,375,480,540,600,703,768,1024};
    for(int i=0;i<8;i++){
        int w=widths[i];
        OCPhotoGridMetrics f=OCPhotoGridLayout(w,24,YES);
        assert(f.columns>=4 && f.columns<=10);
        assert(fabs(2*f.buttonLeft+f.buttonWidth-w)<=1);
        assert(fabs(2*f.inset+(f.columns*78-8)-w)<=1);
        assert(f.moreY>=8+(23/f.columns)*78+70 && f.height>=f.moreY+44);
    }
    puts("PASS album and sticker layout, eight widths");
}
int main(int argc,char **argv){
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    assert(argc==2);
    checkFrames();
    BOOL newer=NO,need=NO;
    expectRange(OCLatestWindow(series(1,100),series(101,102),100,YES,&newer),3,102);
    assert(!newer);
    expectRange(OCLatestWindow(series(1,100),series(99,100),100,YES,&newer),1,100);
    expectRange(OCLatestWindow(series(1,40),series(52,53),100,YES,&newer),52,53);
    expectRange(OCLatestWindow(series(1,100),series(99,100),100,NO,&newer),99,100);
    expectRange(OCLatestWindow(series(1,102),series(1,100),100,YES,&newer),3,102);
    assert(newer);
    expectRange(OCMergeOpeningRows(series(1,98),series(99,100),&need),1,100);
    assert(need);
    assert(OCHistoryReadMatches(9,2,9,2));
    assert(!OCHistoryReadMatches(9,2,8,2) && !OCHistoryReadMatches(9,2,9,1));
    assert(OCOpeningFillLimit(2,1,100,YES,NO)==0);
    assert(OCOpeningFillLimit(2,52,100,NO,NO)==0);
    assert(OCOpeningFillLimit(2,52,100,YES,YES)==0);
    assert(OCOpeningFillLimit(2,550,100,YES,NO)==98);
    assert(OCOpeningFillLimit(100,501,100,YES,NO)==0);
    for(int i=1;i<=100;i++){
        NSAutoreleasePool *batch=[[NSAutoreleasePool alloc] init];
        expectRange(OCLatestWindow(series(1,100),series(101,100+i),100,YES,&newer),i+1,100+i);
        assert(!newer);
        [batch drain];
    }
    puts("PASS 100 tail lengths, real short chats, overlap, late sends, stale conversation and clear epochs");
    NSString *path=[NSString stringWithUTF8String:argv[1]];
    NSString *error=nil;
    HistoryStore *db=[[HistoryStore alloc] initWithPath:path error:&error];
    assert([db storePage:series(1,40) chat:7 direction:@"before" anchor:0 hasMore:NO error:&error]);
    assert([db storePage:series(52,53) chat:7 direction:@"before" anchor:0 hasMore:YES error:&error]);
    [db release];db=[[HistoryStore alloc] initWithPath:path error:&error];
    long long top=[db highestCoveredSeqForChat:7 error:&error];
    assert(top==53);
    NSArray *tail=[db coveredMessagesThrough:top chat:7 limit:100 error:&error];
    expectRange(tail,52,53);
    assert(![db confirmedMessagesBefore:52 chat:7 limit:98 error:&error]);
    int request=(int)OCOpeningFillLimit([tail count],52,100,YES,NO);
    assert(request==51 && [db missingBefore:52 chat:7 limit:request]==11);
    assert([db missingBefore:52 chat:9 limit:request]==51);
    assert([db storePage:series(41,51) chat:7 direction:@"before" anchor:52 hasMore:YES error:&error]);
    NSDictionary *prefix=[db confirmedMessagesBefore:41 chat:7 limit:40 error:&error];
    expectRange([prefix objectForKey:@"messages"],1,40);
    assert(!number([prefix objectForKey:@"has_more"]));
    [db release];db=[[HistoryStore alloc] initWithPath:path error:&error];
    expectRange([db coveredMessagesThrough:53 chat:7 limit:100 error:&error],1,53);
    assert([db isHistoryStart:1 chat:7 error:&error]);
    assert([db storePage:series(1,40) chat:8 direction:@"before" anchor:0 hasMore:NO error:&error]);
    assert([db storePage:series(52,53) chat:8 direction:@"before" anchor:0 hasMore:YES error:&error]);
    assert([db storePage:series(41,48) chat:8 direction:@"before" anchor:52 hasMore:YES error:&error]);
    assert(!OCBeforeTouchesAnchor(series(41,48),52));
    assert([db storePage:series(1,100) chat:9 direction:@"before" anchor:0 hasMore:NO error:&error]);
    assert([db storePage:series(99,100) chat:9 direction:@"before" anchor:0 hasMore:NO error:&error]);
    [db release];db=[[HistoryStore alloc] initWithPath:path error:&error];
    expectRange([db coveredMessagesThrough:53 chat:8 limit:100 error:&error],52,53);
    assert(![db confirmedMessagesBefore:52 chat:8 limit:50 error:&error]);
    assert([db missingBefore:52 chat:8 limit:50]==3);
    assert(OCBeforeTouchesAnchor(series(49,51),52));
    assert([db storePage:series(49,51) chat:8 direction:@"before" anchor:52 hasMore:YES error:&error]);
    expectRange([db coveredMessagesThrough:53 chat:8 limit:100 error:&error],1,53);
    expectRange([db coveredMessagesThrough:100 chat:9 limit:100 error:&error],99,100);
    assert(![db confirmedMessagesBefore:99 chat:9 limit:100 error:&error]);
    assert(!OCReplayDialogChange(6,NO,YES,YES));
    assert(!OCReplayDialogChange(7,YES,NO,NO));
    assert(OCReplayDialogChange(6,NO,NO,YES));
    assert(OCReplayDialogChange(2,YES,YES,YES));
    puts("PASS partial before, narrow retry, authoritative beginning, replay policy");
    assert(!error);
    [db release];
    puts("PASS SQLite reopen 1..40 + 52..53, only 11 requested, reuse 40 cached, offline reopen 53, chat isolation");
    [pool drain];return 0;
}
