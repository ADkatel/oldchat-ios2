#import "OCPlatform.h"
#import "OCRecords.h"
#include <assert.h>
#include <stdio.h>

int main(void){
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    OCImagePolicy old=OCImagePolicyForScreen(NO,NO), pad=OCImagePolicyForScreen(YES,NO), retina=OCImagePolicyForScreen(YES,YES);
    assert(old.bitmapBudget==2*1024*1024 && pad.bitmapBudget==3*1024*1024 && retina.bitmapBudget==5*1024*1024);
    assert(old.thumbEdge==192 && pad.thumbEdge==192 && retina.thumbEdge==320);
    assert(OCScanDelay(-1)==0 && OCScanDelay(.096)==0 && OCScanDelay(0)==.095);
    assert(OCScanDelay(.080)>.0149 && OCScanDelay(.080)<.0151);
    puts("PASS density policy and media scheduler");
    NSString *classic=@"/Applications/OldChat.app";
    NSString *home=@"/var/mobile/Applications/TEST";
    assert([OCStorageBase(classic,@"/var/mobile") isEqual:classic]);
    assert([OCStorageBase([home stringByAppendingPathComponent:@"OldChat.app"],home) isEqual:home]);
    assert([OCStorageBase(@"/private/var/mobile/Applications/TEST/OldChat.app",home)
        isEqual:@"/private/var/mobile/Applications/TEST"]);
    assert([OCStorageBase(@"/private/var/mobile/Applications/TEST/OldChat.app",@"/var/mobile")
        isEqual:@"/private/var/mobile/Applications/TEST"]);
    puts("PASS bundle links / sandbox / private prefix");

    NSArray *media=[NSArray arrayWithObjects:@"13",pair(@"media_id",@"14"),@"ocmedia://pub/15/orig",
        pair(@"url",@"ocmedia://pub/16/thumb"),@"13",[NSNull null],nil];
    NSArray *comments=[NSArray arrayWithObjects:pair(@"id",@"7"),pair(@"comment_id",@"8"),
        pair(@"comment_id",@"8"),pair(@"id",@"9"),nil];
    NSDictionary *source=[NSDictionary dictionaryWithObjectsAndKeys:@"21",@"moment_id",media,@"attachments",
        comments,@"comments",@"1",@"comment_count",@"true",@"is_liked",@"4",@"likes",pair(@"uid",@"7"),@"user",nil];
    NSDictionary *feed=momentPage(pair(@"feed",[NSArray arrayWithObject:source]));
    NSDictionary *post=postWithID(feed,21);
    assert(post && [momentPictures(post) count]==4 && number([post objectForKey:@"comment_count"])==3);
    assert(number([[post objectForKey:@"author"] objectForKey:@"user_id"])==7);
    assert(!momentPage(pair(@"items",[NSArray arrayWithObject:[NSNull null]])));
    NSMutableDictionary *changed=[NSMutableDictionary dictionaryWithDictionary:post];
    assert(applyLike(changed,pair(@"liked",@"false")) && number(likeField(changed,NO))==3);
    assert(applyLike(changed,pair(@"liked",@"0")) && number(likeField(changed,NO))==3);
    assert(!applyLike(changed,pair(@"moment",pair(@"id",@"22"))));
    NSDictionary *merged=mergeKnownPosts(feed,[NSArray arrayWithObjects:changed,pair(@"id",@"22"),nil]);
    assert(postWithID(merged,21)==changed && !postWithID(merged,22));
    assert(mergeKnownPosts(merged,[NSArray arrayWithObject:changed])==merged);
    assert(!applyLike(changed,pair(@"likes",[NSNull null])));
    puts("PASS four photos, three comments, like idempotence and scope isolation");

    NSArray *input=[NSArray arrayWithObjects:pair(@"seq",@"10"),pair(@"seq",@"2"),@"invalid",pair(@"seq",@"2"),nil];
    NSArray *sorted=orderedMessages(input);
    assert([sorted count]==2 && [sorted objectAtIndex:0]==[input lastObject]);
    assert(orderedMessages(sorted)==sorted && messageAtSequence(sorted,10)==[input objectAtIndex:0]);
    assert(!messageAtSequence(sorted,7));
    assert(messageMinute(pair(@"created_at",@"1700000000000"))==messageMinute(pair(@"created_at",@"1700000000")));
    puts("PASS ordered input reuse / duplicate and mixed rows / timestamps");
    assert(OCValidCursor(@"0") && OCValidCursor([NSNumber numberWithInt:0]) && OCValidCursor(@"9223372036854775807"));
    assert(!OCValidCursor(@"") && !OCValidCursor(@"x") && !OCValidCursor([NSNull null]) && !OCValidCursor(@"9223372036854775808"));
    assert(!OCValidCursor([NSNumber numberWithInt:-1]) && !OCValidCursor([NSNumber numberWithDouble:1.5]));
    NSNumber *cid=[NSNumber numberWithInt:7];
    NSDictionary *nested=pair(@"chat_id",cid);
    assert(OCEventChat(nil,nested)==7 && OCEventChat(pair(@"chat_id",@"9"),nested)==0);
    NSMutableDictionary *dialogs=[NSMutableDictionary dictionaryWithObject:
        [NSDictionary dictionaryWithObjectsAndKeys:@"3",@"read_seq",@"5",@"top_seq",@"2",@"unread",@"1",@"muted",nil] forKey:cid];
    OCApplyDialogChange(dialogs,cid,2,pair(@"read_seq",@"2"));
    assert(number([[dialogs objectForKey:cid] objectForKey:@"read_seq"])==3);
    OCApplyDialogChange(dialogs,cid,3,pair(@"outbox_read_seq",@"5"));
    assert(number([[dialogs objectForKey:cid] objectForKey:@"unread"])==2);
    OCApplyDialogChange(dialogs,cid,2,pair(@"read_seq",@"5"));
    OCApplyDialogChange(dialogs,cid,7,pair(@"muted",[NSNumber numberWithBool:NO]));
    assert(!number([[dialogs objectForKey:cid] objectForKey:@"unread"]));
    assert(!number([[dialogs objectForKey:cid] objectForKey:@"muted"]));
    NSMutableSet *left=[NSMutableSet set];
    OCRecordMembership(left,6,7);OCRecordMembership(left,6,8);OCRecordMembership(left,5,7);
    assert([left count]==1 && ![left containsObject:cid]);
    puts("PASS dialog read receipts / mute / leave and rejoin");
    [pool drain]; return 0;
}
