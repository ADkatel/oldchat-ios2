#import <Foundation/Foundation.h>
#import "HistoryStore.h"
#include <unistd.h>
#include "SyncPolicy.h"
static NSDictionary *row(int seq) { return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:seq],@"seq",@"test",@"body",nil]; }
int main(void) {
 NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
 NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"oc-history-check-%d.sqlite",getpid()]]; unlink([path fileSystemRepresentation]);
 NSString *error=nil; HistoryStore *store=[[HistoryStore alloc] initWithPath:path error:&error];
 BOOL ok=store!=nil, initialized=YES;
 ok=ok && [store committedPTS:&error initialized:&initialized]==0 && !initialized;
 ok=ok && [store commitEvents:[NSArray array] pts:0 error:&error];
 [store release];store=[[HistoryStore alloc] initWithPath:path error:&error];
 ok=ok && store && [store committedPTS:&error initialized:&initialized]==0 && initialized;
 printf("zero cursor after reopen: %s\n",ok?"PASS":"FAIL");
 ok=ok && ocPollSeconds(1,1)==6 && ocPollSeconds(1,45)==12 && ocPollSeconds(1,91)==25 && ocPollSeconds(0,1)==25;
 ok=ok && ocRetrySeconds(1,0)==2 && ocRetrySeconds(2,0)==4 && ocRetrySeconds(3,0)==8 && ocRetrySeconds(4,0)==30 && ocRetrySeconds(2,90)==90;
 ok=ok && ocDirectStep(20,21,1) && !ocDirectStep(20,22,1) && !ocDirectStep(20,20,1) && !ocDirectStep(20,21,0);
 for(int gap=1;gap<=10000;gap++) ok=ok && ocFetchTail(1000+gap,1000,0,50)==(gap>50);
 ok=ok && ocFetchTail(-1,42,0,50) && ocFetchTail(10,0,0,50) && ocFetchTail(10,10,1,50);
 ok=ok && ocNeedsAfter(32,21,0) && !ocNeedsAfter(32,32,0) && ocNeedsAfter(32,32,1);
 printf("sync-policy: %s\n",ok?"PASS":"FAIL");
 ok=ok && [store mergeMessages:[NSArray arrayWithObjects:row(10),row(11),row(12),nil] chat:1 error:&error];
 ok=ok && [store confirmedPageBefore:30 chat:1 error:&error]==nil;
 ok=ok && [store storePage:[NSArray arrayWithObjects:row(12),row(20),row(21),nil] chat:1 direction:@"before" anchor:30 hasMore:YES error:&error];
 NSDictionary *page=[store confirmedPageBefore:30 chat:1 error:&error];
 ok=ok && [[page objectForKey:@"messages"] count]==3 && [[page objectForKey:@"has_more"] boolValue];
 NSArray *all=[store messagesBefore:0 chat:1 limit:20 error:&error]; ok=ok && [all count]==5;
 // Two disconnected local segments cannot establish coverage across the gap.
 NSMutableArray *old=[NSMutableArray array], *fresh=[NSMutableArray array], *bridge=[NSMutableArray array];
 for(int i=1;i<=20;i++) [old addObject:row(i)];
 for(int i=31;i<=50;i++) [fresh addObject:row(i)];
 for(int i=11;i<=30;i++) [bridge addObject:row(i)];
 error=nil;
 ok=ok && [store importLegacy:old chat:2 error:&error] && [store storePage:fresh chat:2 direction:@"before" anchor:0 hasMore:YES error:&error];
 ok=ok && [store confirmedPageBefore:31 chat:2 error:&error]==nil;
 ok=ok && [store storePage:bridge chat:2 direction:@"before" anchor:31 hasMore:YES error:&error];
 NSDictionary *bridgePage=[store confirmedPageBefore:31 chat:2 error:&error];
 NSArray *merged=[store messagesBefore:0 chat:2 limit:100 error:&error];
 ok=ok && [[bridgePage objectForKey:@"messages"] count]==20 && [merged count]==50;
 // Re-import must not overwrite a newer server copy.
 NSDictionary *updated=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:12],@"seq",@"server",@"body",nil];
 ok=ok && [store mergeMessages:[NSArray arrayWithObject:updated] chat:2 error:&error] && [store importLegacy:old chat:2 error:&error];
 NSArray *check=[store messagesBefore:13 chat:2 limit:1 error:&error];
 ok=ok && [check count]==1 && [[[[check objectAtIndex:0] objectForKey:@"body"] description] isEqual:@"server"];
 NSDictionary *ev1=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:41],@"pts",[NSNumber numberWithInt:1],@"kind",[NSNumber numberWithInt:3],@"chat_id",row(51),@"payload",nil];
 NSDictionary *ev2=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:42],@"pts",[NSNumber numberWithInt:2],@"kind",nil];
 error=nil; BOOL committed=[store commitEvents:[NSArray arrayWithObjects:ev1,ev2,nil] pts:42 delivery:[NSDictionary dictionaryWithObject:@"recover" forKey:@"marker"] error:&error];
 ok=ok && committed && [store committedPTS:&error]==42;
 BOOL failed=[store commitEvents:[NSArray arrayWithObject:ev2] pts:41 error:NULL];
 ok=ok && !failed && [store committedPTS:NULL]==42;
 [store release]; store=[[HistoryStore alloc] initWithPath:path error:&error];
 ok=ok && store && [store committedPTS:&error]==42 && [[store messagesBefore:0 chat:3 limit:10 error:&error] count]==1 && [[[store confirmedPageBefore:30 chat:1 error:&error] objectForKey:@"messages"] count]==3;
 ok=ok && [[[store pendingDelivery:&error] objectForKey:@"marker"] isEqual:@"recover"];
 ok=ok && [store acknowledgeDelivery:42 error:&error] && [store pendingDelivery:&error]==nil;
 error=nil;
 ok=ok && [store commitEvents:[NSArray array] pts:42 delivery:[NSDictionary dictionaryWithObject:@"group" forKey:@"marker"] error:&error];
 ok=ok && [[[store pendingDelivery:&error] objectForKey:@"marker"] isEqual:@"group"];
 ok=ok && [store acknowledgeDelivery:42 error:&error] && ![store pendingDelivery:&error];
 ok=ok && ![store commitEvents:[NSArray arrayWithObject:ev1] pts:43 error:NULL] && [store committedPTS:NULL]==42;
 printf("before invalid: ok=%d error=%s\n",ok,[error UTF8String] ?: "none");
 error=nil; BOOL bad=[store storePage:[NSArray arrayWithObject:row(31)] chat:1 direction:@"before" anchor:30 hasMore:YES error:&error];
 page=[store confirmedPageBefore:30 chat:1 error:NULL]; ok=ok && !bad && [[page objectForKey:@"messages"] count]==3;
 printf("error=%s count=%lu page=%lu bad=%d\n",[error UTF8String] ?: "none",(unsigned long)[all count],(unsigned long)[[page objectForKey:@"messages"] count],bad);
 NSDictionary *other=[NSDictionary dictionaryWithObjectsAndKeys:@"5",@"seq",@"17",@"chat_id",nil];
 NSArray *mixed=[NSArray arrayWithObjects:row(1),other,nil];
 ok=ok && ![store mergeMessages:mixed chat:16 error:NULL] && ![store highestSeqForChat:16 error:NULL];
 ok=ok && ![store mergeMessages:[NSArray arrayWithObjects:row(4),row(4),nil] chat:16 error:NULL];
 ok=ok && ![store storePage:nil chat:16 direction:@"before" anchor:0 hasMore:NO error:NULL];
 ok=ok && ![store storePage:mixed chat:16 direction:@"before" anchor:0 hasMore:NO error:NULL];
 ok=ok && [store highestSeqForChat:16 error:NULL]==0;
 NSArray *textSeq=[NSArray arrayWithObjects:[NSDictionary dictionaryWithObject:@"10" forKey:@"seq"],[NSDictionary dictionaryWithObject:@"2" forKey:@"seq"],nil];
 ok=ok && [store storePage:textSeq chat:16 direction:@"before" anchor:12 hasMore:NO error:NULL];
 NSArray *ordered=[[store confirmedPageBefore:12 chat:16 error:NULL] objectForKey:@"messages"];
 ok=ok && [ordered count]==2 && [[[ordered objectAtIndex:0] objectForKey:@"seq"] intValue]==2;
 NSDictionary *malformed=[NSDictionary dictionaryWithObjectsAndKeys:@"43",@"pts",[NSNull null],@"kind",nil];
 ok=ok && ![store commitEvents:[NSArray arrayWithObject:malformed] pts:43 error:NULL] && [store committedPTS:NULL]==42;
 ok=ok && [store clearMessagesForChat:16 error:NULL] && [store highestSeqForChat:16 error:NULL]==0 && [store highestSeqForChat:3 error:NULL]==51;
 printf("history-store-check: %s\n",ok?"PASS":"FAIL");
 [store release]; unlink([path fileSystemRepresentation]); [pool drain]; return ok?0:1;
}
