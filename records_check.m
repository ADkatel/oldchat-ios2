#import "OCPlatform.h"
#import "OCRecords.h"
#import "OCOutboxFiles.h"
#include <unistd.h>
#define OCT(c,e) (c)
#include "OCDisplayText.h"
#include <assert.h>
#include <stdio.h>

int main(void){
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    {
        NSMutableSet *ids=[NSMutableSet setWithCapacity:20];
        NSMutableDictionary *row=[NSMutableDictionary dictionaryWithObjectsAndKeys:@"7",@"chat_id",@"4294967297",@"seq",@"1",@"type",nil];
        assert(OCToggleMessage(ids,row,7,NO) && [ids count]==1);
        [row setObject:[NSNumber numberWithInt:1] forKey:@"seq"];
        assert(OCToggleMessage(ids,row,7,NO) && [ids count]==2);
        [row setObject:[NSNumber numberWithLongLong:4294967297LL] forKey:@"seq"];
        assert(OCToggleMessage(ids,row,7,NO) && [ids count]==1);
        assert([ids containsObject:[NSNumber numberWithInt:1]]);
        assert(!OCToggleMessage(ids,row,8,NO) && !OCToggleMessage(ids,row,7,YES));
        [row setObject:@"1" forKey:@"deleted"];assert(!OCToggleMessage(ids,row,7,NO));
        [row removeObjectForKey:@"deleted"];
        [row setObject:@"6" forKey:@"type"];assert(!OCToggleMessage(ids,row,7,NO));
        [row setObject:@"1" forKey:@"type"];
        [row setObject:@"0" forKey:@"seq"];assert(!OCToggleMessage(ids,row,7,NO));
        [row setObject:@"2" forKey:@"seq"];
        [row setObject:@"1" forKey:@"local_removed"];assert(!OCToggleMessage(ids,row,7,NO));
        [row removeObjectForKey:@"local_removed"];
        for(int i=2;i<=21;i++){
            [row setObject:[NSNumber numberWithInt:i] forKey:@"seq"];
            assert(!!OCToggleMessage(ids,row,7,NO)==(i<=20));
        }
        assert([ids count]==20 && !OCToggleMessage(ids,nil,7,NO));
        puts("PASS multi-select 1 -> 2 -> 1, 64-bit IDs, hidden/recall, limit and chat isolation");
    }
    {
        for(int n=0;n<12;n++){
            BOOL landscape=n%2==0;
            double w=landscape?1024:768,h=landscape?748:1004;
            BOOL split=OCUsesDetailPane(YES,YES,w,h);
            assert(split==landscape && !OCUsesDetailPane(NO,YES,w,h) && !OCUsesDetailPane(YES,NO,w,h));
            OCDetailFrame f=OCDetailFrames(w,h,split);
            assert(f.left==(split?321:0) && f.left+f.width==w);
            assert(OCMasterWidth(split,w)==(split?320:768));
        }
        assert(!OCServiceInline(YES,NO,NO,2,4) && !OCServiceInline(YES,NO,NO,15,6));
        assert(OCServiceInline(NO,NO,NO,4,3) && !OCServiceInline(NO,NO,YES,4,3));
        puts("PASS split viewport, full-width portrait master and theme subtitle policy");
    }
    {
        long long last=0;
        assert(OCNextStamp(&last,81,NO)==81);
        for(int j=0;j<10000;j++)assert(OCNextStamp(&last,82,YES)==-1);
        assert(last==81 && OCNextStamp(&last,81,NO)==0 && OCNextStamp(&last,82,NO)==82);
        assert(OCServiceLineWidth(320,YES,NO,NO)==262 && OCServiceLineWidth(320,YES,YES,NO)==258);
        assert(OCServiceLineWidth(703,YES,NO,YES)==517 && OCServiceLineWidth(768,YES,NO,NO)==560);
        assert(OCTitleSpan(288,56,16,64,30)==30 && OCTitleSpan(288,56,16,64,400)==142);
        assert(OCTitleSpan(16,58,16,64,8)==1 && OCTitleSpan(288,56,0,0,0)==232);
        puts("PASS hidden timestamps, service widths and ranked contact realignment");
    }
    {
        NSDictionary *entry=[NSDictionary dictionaryWithObjectsAndKeys:@9,@"uid",@8,@"chat_id",@42,@"random_id",nil];
        NSArray *saved=[NSArray arrayWithObject:entry];
        NSSet *live=OCLivePartIDs(saved,9);
        assert(live && !OCLivePartIDs(nil,9) && !OCLivePartIDs(saved,8));
        assert(!OCLivePartIDs([saved arrayByAddingObject:entry],9));
        assert(!OCLivePartIDs([saved arrayByAddingObject:@"corrupt"],9));
        for(NSString *name in [NSArray arrayWithObjects:@"out-9-42-data",@"out-91-41-source",@"out-9-41-unknown",
             @"out-9-00041-data",@"out-9-00-thumbnail",@"out-9--9-voiceData",@"out-9-2147483648-data",nil])
            assert(!OCOrphanName(name,@"out-9-",live));
        assert(!OCOrphanName(@"out-9-41-source",@"out-9-",nil));
        NSDictionary *wide=@{@"uid":@9,@"chat_id":@8,@"random_id":@281474976710655LL};
        NSSet *mixed=OCLivePartIDs([saved arrayByAddingObject:wide],9);
        assert(mixed && !OCOrphanName(@"out-9-r281474976710655-data",@"out-9-",mixed));
        assert(!OCOrphanName(@"out-9-r42-data",@"out-9-",mixed));
        assert(OCOrphanName(@"out-9-r281474976710655-data",@"out-9-",live));
        for(NSString *key in OCPartKeys())assert(OCOrphanName([@"out-9-41-" stringByAppendingString:key],@"out-9-",live));
        char tmp[]="/tmp/oc-out-XXXXXX";int fd=mkstemp(tmp);assert(fd>=0);close(fd);
        NSString *path=[NSString stringWithUTF8String:tmp],*alias=[path stringByAppendingString:@".link"];
        time_t stamp=time(NULL);
        assert(!OCExpiredPart(path,stamp) && OCExpiredPart(path,stamp+86401));
        assert(!symlink(tmp,[alias fileSystemRepresentation]) && !OCExpiredPart(alias,stamp+86401));
        unlink([alias fileSystemRepresentation]);
        assert(!link(tmp,[alias fileSystemRepresentation]) && !OCExpiredPart(path,stamp+86401));
        unlink([alias fileSystemRepresentation]);unlink(tmp);
        puts("PASS outbox index consistency, live parts, owner isolation, age, symlink and hardlink guards");
    }
    {
        NSString *plain=@"A\u200bB\u200cC\u200dD\u2028E\u2029𠀀";
        assert(readableEmojiLegacy(plain)==plain);
        assert([readableEmojiLegacy(@"a\u202eb\u200ec\u2067d\u2069\u061c") isEqual:@"abcd"]);
        assert([readableEmojiLegacy(@"1️⃣#⃣") isEqual:@"[1][#]"]);
        assert([readableEmojiLegacy(@"🇨🇳👍🏽👨‍👩‍👧") isEqual:@"[表情][赞][表情]"]);
        assert([readableEmojiLegacy(@"🏴\U000e0067\U000e0062\U000e007f!") isEqual:@"[表情]!"]);
        assert([clipLabel(@"A👨‍👩‍👧B",4) isEqual:@"A…"]);
        assert([clipLabel(@"x1️⃣y",2) isEqual:@"x…"]);
        assert([clipLabel(@"A🇨🇳B",3) isEqual:@"A…"]);
        assert([clipLabel(@"a\u0301b",1) isEqual:@"…"]);
        assert([clipLabel(@"abc",0) isEqual:@""]);
        puts("PASS bidi controls, joiners, supplementary characters, keycaps, flags and cluster clipping");
    }
    {
        NSMutableArray *messages=[NSMutableArray array];
        NSMutableSet *selection=[NSMutableSet set];
        for(int i=1;i<=10;i++){
            NSNumber *seq=[NSNumber numberWithInt:i];[selection addObject:seq];
            NSMutableDictionary *r=[NSMutableDictionary dictionaryWithObjectsAndKeys:seq,@"seq",
                [NSNumber numberWithInt:i==1?99:i==4?21:20],@"sender_id",@"18",@"chat_id",nil];
            if(i==4){[r removeObjectForKey:@"sender_id"];[r setObject:pair(@"id",@"21") forKey:@"sender"];}
            if(i==5)[r setObject:@"1" forKey:@"deleted"];
            if(i==6)[r setObject:@"1" forKey:@"local_removed"];
            if(i==7)[r setObject:@"system" forKey:@"msg_type"];
            if(i==8)[r setObject:@"19" forKey:@"chat_id"];
            if(i==9)[r setObject:@"5" forKey:@"type"];
            if(i==10)[r removeObjectForKey:@"sender_id"];
            [messages addObject:r];
        }
        assert(![OCReportCandidates(messages,[NSSet setWithObject:[NSNumber numberWithInt:1]],99,18) count]);
        NSArray *choices=OCReportCandidates(messages,selection,99,18);
        assert([choices count]==2 && number([[choices objectAtIndex:0] objectForKey:@"target_id"])==2);
        NSDictionary *payload=OCReportRequest([choices lastObject],@"test");
        assert([payload count]==8 && number([payload objectForKey:@"target_id"])==4 && [[payload objectForKey:@"message_seqs"] count]==6);
        assert([[[payload objectForKey:@"message_seqs"] componentsJoinedByString:@","] isEqual:@"1,2,3,4,9,10"]);
        assert(![OCReportCandidates(messages,[NSSet setWithObject:[NSNumber numberWithInt:10]],99,18) count]);
        assert([OCReportCandidates(messages,[NSSet setWithObject:[NSNumber numberWithInt:9]],99,18) count]==1);
        assert(![payload objectForKey:@"sender"] && !number([payload objectForKey:@"submit_to_court"]));
        puts("PASS report sender eligibility, evidence order, single-target payload");
    }
    {
        BOOL gap=NO;
        NSDictionary *oldRow=pair(@"seq",@"2");
        NSDictionary *liveRow=pair(@"seq",@"2");
        NSDictionary *recall=[NSDictionary dictionaryWithObjectsAndKeys:@"3",@"seq",@"1",@"deleted",nil];
        NSDictionary *deleted=[NSDictionary dictionaryWithObjectsAndKeys:@"4",@"seq",@"1",@"local_removed",nil];
        NSArray *cache=[NSArray arrayWithObjects:oldRow,recall,deleted,pair(@"seq",@"6"),nil];
        assert(OCMergeOpeningRows(cache,nil,&gap)==cache && !gap);
        NSArray *live=[NSArray arrayWithObjects:liveRow,pair(@"seq",@"3"),pair(@"seq",@"4"),nil];
        NSArray *same=OCMergeOpeningRows(cache,live,&gap);
        assert(!gap && [same count]==4 && [same objectAtIndex:0]==liveRow);
        assert([same objectAtIndex:1]==recall && [same objectAtIndex:2]==deleted);
        NSArray *extra=[NSArray arrayWithObjects:pair(@"seq",@"1"),liveRow,pair(@"seq",@"5"),pair(@"seq",@"7"),nil];
        NSArray *merged=OCMergeOpeningRows(cache,extra,&gap);
        assert(gap && [merged count]==7);
        for(int i=0;i<7;i++)assert(number([[merged objectAtIndex:i] objectForKey:@"seq"])==i+1);
        gap=NO;
        NSArray *reverse=OCMergeOpeningRows(live,cache,&gap);
        assert(gap && [reverse objectAtIndex:1]==recall && [reverse objectAtIndex:2]==deleted);
        puts("PASS opening cache/live merge, identity, missing ranges, recall and local tombstones");
    }
    OCDevicePolicy old=OCPolicyForMachine(@"iPhone1,2",128,NO,NO);
    OCDevicePolicy pad=OCPolicyForMachine(@"iPad1,1",247,YES,NO);
    OCDevicePolicy retina=OCPolicyForMachine(@"iPhone3,1",503,YES,YES);
    OCDevicePolicy a5=OCPolicyForMachine(@"iPhone4,1",512,YES,YES);
    OCDevicePolicy hd=OCPolicyForMachine(@"iPad3,3",1024,YES,YES);
    OCDevicePolicy touch2=OCPolicyForMachine(@"iPod2,1",128,NO,NO);
    assert(old.tier==0 && OCPolicyForMachine(@"iPhone1,1",128,NO,NO).tier==0 && OCPolicyForMachine(@"iPod1,1",128,NO,NO).tier==0);
    assert(touch2.tier==1 && touch2.movingDecode==1 && old.movingDecode==0);
    assert(OCPolicyForMachine(@"iPod4,1",256,YES,YES).thumbEdge==256);
    assert(pad.tier==1 && retina.tier==2 && a5.tier==3 && hd.tier==4);
    assert(OCPolicyForMachine(@"iPad2,2",512,YES,NO).tier==3);
    assert(OCPolicyForMachine(@"iPad3,1",256,YES,YES).tier==1);
    assert(OCPolicyForMachine(@"iPad3,1",1024,NO,YES).tier==0);
    assert(OCPolicyForMachine(@"unknown",0,YES,NO).tier==1);
    assert(old.bitmapBudget==2*1024*1024 && pad.bitmapBudget==3*1024*1024 && retina.bitmapBudget==5*1024*1024);
    assert(a5.movingDecode==2 && hd.residentRows==250 && old.residentRows==100);
    NSDictionary *direct=[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:8] forKey:@"chat_id"];
    NSDictionary *newPeer=[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:12] forKey:@"peer_user_id"];
    NSDictionary *group=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:2],@"type",[NSNumber numberWithInt:4],@"chat_id",nil];
    NSDictionary *available=[NSDictionary dictionaryWithObject:@"在线" forKey:@"presence"];
    assert(OCDialogLamp(YES,newPeer,nil,NO)==0 && OCDialogLamp(YES,direct,nil,NO)==0);
    assert(OCDialogLamp(YES,group,available,NO)==-1 && OCDialogLamp(NO,newPeer,nil,NO)==-1);
    assert(OCDialogLamp(YES,direct,available,NO)==1 && OCDialogLamp(YES,direct,available,YES)==0);
    assert(OCDialogLamp(YES,direct,[NSDictionary dictionaryWithObject:@"Busy" forKey:@"presence"],NO)==2);
    assert(OCDialogLamp(YES,direct,[NSDictionary dictionaryWithObject:@"invisible" forKey:@"presence_mode"],NO)==0);
    assert(OCPreviewPixels(old.tier)==2000000 && OCPreviewPixels(pad.tier)==5100000);
    assert(OCPreviewPixels(retina.tier)==6500000 && OCPreviewPixels(hd.tier)==8500000);
    assert(OCPreviewPixels(pad.tier)>=2592*1936);
    assert(OCPhotoFocus(700,400,0)==.5 && OCPhotoOffset(700,400,.9)==0);
    assert(OCPhotoOffset(600,1600,OCPhotoFocus(400,1200,700))==900);
    assert(OCPhotoOffset(600,1600,0)==0 && OCPhotoOffset(600,1600,1)==1000);
    puts("PASS direct lamp fallback, group exclusion, presence, photo budgets, zoom focus");
    assert(old.thumbEdge==192 && pad.thumbEdge==192 && retina.thumbEdge==320);
    OCDevicePolicy a6=OCPolicyForMachine(@"iPhone5,1",1024,YES,YES);
    assert(a6.tier==5 && OCPolicyForMachine(@"iPad3,6",1024,YES,YES).tier==5);
    assert(OCPolicyForMachine(@"iPad2,5",512,YES,NO).tier==3);
    assert(OCPolicyForMachine(@"iPhone2,1",256,YES,NO).tier==1);
    assert(OCPolicyForMachine(@"iPhone5,2",512,YES,YES).tier==3);
    for(unsigned i=0;i<sizeof(OCModels)/sizeof(*OCModels);i++){
        OCDevicePolicy policy=OCPolicyForMachine(OCModels[i].model,1024,YES,YES);
        unsigned expected=[OCModels[i].model isEqual:@"iPod2,1"]?1:OCModels[i].tier;
        assert(policy.tier==expected);
    }
    OCDevicePolicy models[]={old,pad,retina,a5,hd,a6};
    unsigned history[]={50,50,75,100,100,100},members[]={40,80,150,200,200,200};
    for(unsigned level=0;level<6;level++){
        OCReadPolicy p=models[level].read;
        assert(p.historyPage==history[level] && p.memberPage==members[level]);
        assert(p.historyPage<=100 && p.memberPage<=200 && p.historyGuard<p.historyPage);
        NSUInteger keep=models[level].residentRows;
        for(NSUInteger n=0;n<1200;n++){
            NSUInteger removed=OCTrimCount(n,keep,p.historyPage);
            assert(removed<=n && !(removed%p.historyPage));
            if(n<keep)assert(!removed);
            else assert(n-removed>=keep && n-removed<keep+p.historyPage);
        }
    }
    assert(OCMemberDeltaLimit(YES,YES,59,1483,40,150,150)==110);
    assert(OCMemberDeltaLimit(YES,YES,59,1483,40,80,80)==40);
    assert(OCMemberDeltaLimit(YES,YES,59,1483,40,40,40)==0);
    assert(OCMemberDeltaLimit(YES,YES,169,1483,136,150,150)==14);
    assert(OCMemberDeltaLimit(YES,YES,179,1483,150,150,150)==0);
    assert(OCMemberDeltaLimit(YES,NO,61,61,51,150,150)==0);
    assert(OCMemberDeltaLimit(YES,NO,61,62,51,150,150)==150);
    assert(OCMemberDeltaLimit(NO,NO,0,0,0,150,150)==150);
    puts("PASS member cursors, 40-row legacy cache, partial, stale and complete");
    assert(OCTrimCount(224,150,75)==0 && OCTrimCount(225,150,75)==75);
    assert(OCTrimCount(300,150,75)==150 && OCTrimCount(300,150,0)==0);
    puts("PASS six read tiers, 7200 trim cases, page limits and guard bands");
    assert(OCScanDelay(-1,95)==0 && OCScanDelay(.096,95)==0 && OCScanDelay(0,95)==.095);
    assert(OCScanDelay(.080,95)>.0149 && OCScanDelay(.080,95)<.0151);
    puts("PASS ARMv6, 256MB, A4, A5, A5X, unknown model, RAM caps and scan scheduling");
    assert(OCActivityLeft(320,NO)==288 && OCActivityLeft(320,YES)==250);
    assert(OCActivityLeft(703,NO)+20==703-12);
    assert(OCActivityLeft(768,YES)+20==768-50);
    assert(OCContentMeasure(703,18,640)==640 && OCContentMeasure(320,18,640)==284);
    assert(OCContentMeasure(768,24,560)==560 && OCContentMeasure(400,24,560)==352);
    OCMainLayout phone=OCMainFrames(320,460,NO,YES,NO,216,34);
    assert(phone.left==0 && phone.composerY==200 && phone.width==320 && phone.tableHeight==122);
    OCMainLayout list=OCMainFrames(768,1004,YES,NO,YES,0,0);
    assert(list.tableY==88 && list.tableHeight==867 && list.width==768);
    OCMainLayout tablet=OCMainFrames(768,1004,YES,YES,NO,264,34);
    assert(tablet.left==0 && tablet.width==768 && tablet.composerY==696 && tablet.tableHeight==618);
    assert(tablet.tableY+tablet.tableHeight+34+44+264==1004);
    OCMainLayout landscape=OCMainFrames(1024,748,YES,YES,NO,352,34);
    assert(landscape.left==321 && landscape.width==703 && landscape.tableHeight==274);
    assert(landscape.tableY+landscape.tableHeight+34+44+352==748);
    OCMainLayout master=OCMainFrames(1024,748,YES,NO,YES,0,0);
    assert(master.width==320 && master.left==0 && master.tableHeight==611);
    assert(!OCSplitPad(NO,1024,748) && !OCSplitPad(YES,768,1004));
    assert(OCSplitPad(YES,1024,748));
    puts("PASS phone and tablet portrait, landscape split, keyboard and reply strip");
    assert(OCDetailFrames(768,1004,YES).width==768);
    assert(OCDetailFrames(1024,748,YES).width==703);
    assert(OCDetailFrames(1024,748,YES).left==321);
    assert(OCDetailFrames(1024,748,NO).left==0);
    OCPadKeepPortraitSidebar=YES;
    assert(OCSplitPad(YES,768,1004));
    assert(OCUsesDetailPane(YES,YES,768,1004));
    OCDetailFrame portraitSplit=OCDetailFrames(768,1004,YES);
    assert(portraitSplit.left==321 && portraitSplit.width==447);
    OCMainLayout portraitChat=OCMainFrames(768,1004,YES,YES,NO,264,34);
    assert(portraitChat.left==321 && portraitChat.width==447);
    OCMainLayout portraitList=OCMainFrames(768,1004,YES,NO,YES,0,0);
    assert(portraitList.left==0 && portraitList.width==320);
    OCPadKeepPortraitSidebar=NO;
    assert(!OCSplitPad(YES,768,1004));
    int panes[]={320,703,768,1024,703,768};
    for(unsigned i=0;i<sizeof(panes)/sizeof(*panes);i++){
        int w=panes[i], x=OCPanelInset(w,320);
        assert(x>=0 && x+320<=w && abs(2*x+320-w)<=1);
        assert(x+13+294/2==x+8+304/2);
        for(int margin=20;margin<=100;margin+=20){
            int inside=w-margin;
            assert(OCAlignedRight(inside,84)+8==inside-96);
            assert(OCAlignedRight(inside,94)+8+94<=inside);
        }
    }
    assert(OCRefreshOnOpen(NO) && !OCRefreshOnOpen(YES));
    assert(!OCFeedPull(40,100,400,0,0) && OCFeedPull(48,100,400,0,0));
    assert(!OCFeedPull(449,800,400,0,10) && OCFeedPull(458,800,400,0,10));
    assert(OCFeedPull(-58,800,400,10,0) && !OCFeedPull(-50,800,400,10,0));
    assert(!OCSheetChoice(-1,5,4) && !OCSheetChoice(4,5,4) && !OCSheetChoice(5,5,4));
    assert(OCSheetChoice(0,5,4) && OCSheetChoice(4,5,-1));
    for(int i=0;i<80;i++){
        BOOL split=i%2==0;
        int w=OCDetailFrames(split?1024:768,split?748:1004,YES).width;
        int step=OCPhotoStep(w);
        assert(step>92 && 60+3*step<=w && (split?321:0)+w==(split?1024:768));
    }
    assert(OCPhotoStep(320)==92);
    assert(OCPhotoFits(2592,1936,retina.photoPixels) && OCPhotoFits(2592,1936,pad.photoPixels));
    assert(!OCPhotoFits(2592,1936,old.photoPixels) && !OCPhotoFits(0,800,retina.photoPixels) && !OCPhotoFits(4096,4096,pad.photoPixels));
    puts("PASS repeated iPad detail geometry, three-column photos, camera sizes");
    NSDictionary *owned=[NSDictionary dictionaryWithObjectsAndKeys:@"37",@"id",pair(@"user_id",@"10"),@"author",nil];
    assert(ownMoment(owned,10) && !ownMoment(owned,11) && !ownMoment(nil,0));
    assert(momentAudience(nil)==-1 && momentAudience(@"public")==-1 && momentAudience([NSNull null])==-1);
    for(int i=0;i<=2;i++){
        NSNumber *choice=[NSNumber numberWithInt:i];
        assert(momentAudience(choice)==i && confirmMomentAudience(pair(@"visibility",choice),37,i));
        assert(!confirmMomentAudience(pair(@"visibility",choice),37,(i+1)%3));
    }
    assert(!confirmMomentAudience(pair(@"moment_id",@"38"),37,1));
    assert(!confirmMomentAudience(pair(@"ok",@"0"),37,0));
    assert(!confirmMomentAudience(pair(@"success",@"0"),37,2));
    assert(!confirmMomentAudience(nil,37,1));
    puts("PASS owner-only post audience, all three values, invalid and stale confirmations");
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
    assert(!OCValidCursor([NSNumber numberWithBool:YES]));
    assert(!mediaID(pair(@"url",@"ocmedia://pub/-1/orig"),@"id",@"url"));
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
    NSArray *ids=[NSArray arrayWithObjects:[NSNumber numberWithInt:802],[NSNumber numberWithInt:803],nil];
    NSString *first=@"ocmedia://pub/802/orig",*second=@"ocmedia://pub/803/orig";
    NSArray *refs=[NSArray arrayWithObjects:first,second,nil];
    assert([publicImageRef([ids objectAtIndex:0],pair(@"media_ref",first)) isEqual:first]);
    assert([publicImageRef([ids objectAtIndex:1],pair(@"media_ref",first)) isEqual:second]);
    assert([publicImageRef([ids objectAtIndex:1],pair(@"url",@"https://example.invalid/?private")) isEqual:second]);
    NSDictionary *draft=pair(@"photos",ids);
    NSDictionary *postBody=draftPayload(draft,ids,refs,NO);
    assert([[postBody objectForKey:@"media_ids"] isEqual:ids] && [[postBody objectForKey:@"media_urls"] isEqual:refs]);
    assert(![postBody objectForKey:@"photos"] && !draftPayload(draft,ids,[NSArray arrayWithObject:first],NO));
    assert(!draftPayload(draft,ids,[[refs reverseObjectEnumerator] allObjects],NO));
    assert([momentPictures(pair(@"media_urls",refs)) isEqual:ids] && [momentPictures(pair(@"media_ids",ids)) isEqual:ids]);
    NSDictionary *report=draftPayload(draft,ids,nil,YES);
    assert([[report objectForKey:@"screenshots"] isEqual:ids] && ![report objectForKey:@"media_urls"]);
    assert([draftPayload(pair(@"body",@"hello"),nil,nil,NO) isEqual:pair(@"body",@"hello")]);
    assert(!singleMomentPage(pair(@"id",@"41"),42) && singleMomentPage(pair(@"moment",pair(@"id",@"42")),42));
    puts("PASS moments media IDs + public refs, ordering, no URLs in reports, exact detail ID");
    NSDictionary *mixed=[NSDictionary dictionaryWithObjectsAndKeys:
        [NSArray arrayWithObjects:[NSNull null],pair(@"id",@"802"),nil],@"media_ids",refs,@"media_urls",nil];
    assert([momentPictures(mixed) isEqual:ids]);
    NSDictionary *paged=[NSDictionary dictionaryWithObjectsAndKeys:@"1",@"has_more",@"21",@"next_before_id",nil];
    assert(serviceCursor(paged,22,0)==21 && !serviceCursor(paged,21,0) && !serviceCursor(paged,12,0));
    assert(serviceCursor(pair(@"has_more",@"1"),24,11)==11 && !serviceCursor(pair(@"has_more",@"0"),24,11));
    assert(!serviceCursor(pair(@"has_more",@"1"),24,0));
    NSDictionary *roles=pair(@"stats",pair(@"can_review_appeals",@"1"));
    assert(reportAccess(roles,@"can_review_appeals") && !reportAccess(roles,@"is_super_auditor"));
    NSMutableDictionary *revoked=[NSMutableDictionary dictionaryWithDictionary:roles];
    [revoked setObject:@"0" forKey:@"can_review_appeals"];
    assert(!reportAccess(revoked,@"can_review_appeals"));
    puts("PASS mixed cached pictures, descending cursors, review flags and explicit revocation");
    NSDictionary *onePost=[NSDictionary dictionaryWithObjectsAndKeys:@"6",@"id",@"12",@"user_id",@"short",@"body",nil];
    NSDictionary *postEvent=[NSDictionary dictionaryWithObjectsAndKeys:@"moment.created",@"event",onePost,@"moment",nil];
    NSDictionary *blank=pair(@"moments",[NSArray array]);
    NSDictionary *live=OCApplyPostEvent(blank,postEvent,0);
    assert(postWithID(live,6) && OCApplyPostEvent(blank,postEvent,13)==blank);
    assert(OCApplyPostEvent(live,postEvent,0)==live);
    NSDictionary *revokedPost=[NSDictionary dictionaryWithObjectsAndKeys:@"moment.deleted",@"event",@"6",@"moment_id",nil];
    assert(!postWithID(OCApplyPostEvent(live,revokedPost,0),6));
    assert(OCApplyPostEvent(live,pair(@"event",@"unknown"),0)==live);
    assert(OCApplyPostEvent(live,pair(@"event",@"moment.deleted"),0)==live);
    puts("PASS feed event scope, idempotence, invalid events and removal");
    [pool drain]; return 0;
}
