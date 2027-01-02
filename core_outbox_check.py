"""Extract production queue methods into a GNUstep-only fault-injection test."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parent
outbox = (root / "OCOutbox.inc").read_text(encoding="utf8")
main = (root / "main.m").read_text(encoding="utf8")
assert "if(ok)[self acknowledgePending:entry]" in main

def method(signature):
    start = outbox.index(signature)
    return outbox[start:outbox.index("\n}",start)+2] + "\n"

src = r'''
#import <Foundation/Foundation.h>
#include <assert.h>
#define OCT(c,e) e
static BOOL canWrite;
static int deleted;
static BOOL saveCache(id data,id path){return canWrite;}
static void removeParts(id root,id item){deleted++;}
static long long number(id x){return [x longLongValue];}
static id record(id x){return [x isKindOfClass:[NSDictionary class]]?x:nil;}
''' + method("static BOOL outboxAck") + r'''
@interface QueueCheck : NSObject {
    NSMutableArray *outbox,*pendingFIFO,*retiredPending;
    long long uid,outboxOwner;
    BOOL outboxIndexInvalid,active,busy;
    id token,cacheRoot,chat;
    int sent;
}
@end
@implementation QueueCheck
- (NSString *)pendingIndex{return @"fixture";}
- (void)setStatus:(id)x{}
- (void)renderPending{}
- (void)loadPending{}
- (void)request:(id)m params:(id)entry{
    assert([m isEqual:@"local.outbox"]);
    sent++;
    assert(number([entry objectForKey:@"random_id"])==54+sent);
}
'''
for name in ("- (void)flushRetiredPending", "- (void)forgetPending:", "- (void)acknowledgePending:",
             "- (BOOL)discardPendingFor:", "- (void)drainPending"):
    src += method(name)
src += r'''
- (void)check {
    uid=outboxOwner=1; active=YES; token=@1;
    NSDictionary *first=@{@"chat_id":@12,@"random_id":@55};
    NSDictionary *next=@{@"chat_id":@12,@"random_id":@56};
    assert(outboxAck(@{@"seq":@99},first));
    assert(!outboxAck((@{@"seq":@99,@"chat_id":@13}),first));
    assert(!outboxAck((@{@"seq":@99,@"message":@{@"seq":@98}}),first));
    assert(!outboxAck((@{@"seq":@99,@"message":@{}}),first));
    assert(!outboxAck((@{@"message":@{@"chat_id":@12,@"random_id":@77,@"seq":@99}}),first));
    assert(!outboxAck((@{@"seq":@99,@"random_id":@77}),first));
    outbox=[NSMutableArray arrayWithObjects:first,next,nil];
    pendingFIFO=[NSMutableArray arrayWithArray:outbox];
    canWrite=NO;
    assert(![self discardPendingFor:nil] && [pendingFIFO count]==2 && [outbox count]==2);
    for(int i=0;i<5;i++){
        [self drainPending];
        if([pendingFIFO count])[self acknowledgePending:[outbox objectAtIndex:0]];
    }
    assert(sent==2 && !pendingFIFO.count && !outbox.count && retiredPending.count==2 && deleted==0);
    [self flushRetiredPending];
    assert(deleted==0);
    canWrite=YES;outboxOwner=2;
    [self flushRetiredPending];assert(deleted==0);
    outboxOwner=1;
    [self flushRetiredPending];[self flushRetiredPending];
    assert(deleted==2 && retiredPending.count==0 && sent==2);
    [retiredPending release];
    puts("PASS two queued messages, five drains, one attempt each, failed discard, stale ACK and local recovery");
}
@end
int main(void){
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    [[[QueueCheck alloc] init] check];
    [pool drain];return 0;
}
'''
Path(sys.argv[1]).write_text(src,encoding="utf8")
