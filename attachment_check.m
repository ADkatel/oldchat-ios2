#define main ocOriginalMain
#include "main.m"
#undef main
#include <assert.h>
@interface TestOffline:OldChat
- (void)runOffline;
@end
@implementation TestOffline
- (void)runOffline {
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"oc-offline-%d",getpid()]];
    NSFileManager *fm=[NSFileManager defaultManager];
    assert(![fm fileExistsAtPath:dir]);
    assert([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]);
    cacheRoot=[dir copy];uid=712;chat=[[NSNumber alloc] initWithInt:91];token=@"test";
    rows=[[NSMutableArray alloc] init];networkUnavailable=YES;liveTop=500;
    NSNumber *rid=pendingID();
    NSDictionary *entry=[NSDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",rid,@"random_id",
        @"hello",@"body",[NSNumber numberWithInt:1],@"type",nil];
    assert([self queueChatItem:entry]);
    assert(![self queueChatItem:entry] && ![pendingFIFO count] && [outbox count]==1);
    uid=713;[self loadPending];assert(![outbox count]);
    uid=712;[self loadPending];assert([outbox count]==1 && ![pendingFIFO count]);
    pendingChoice=[[outbox lastObject] retain];[self resolvePending:1];
    assert([pendingFIFO count]==1 && [rid isEqual:[[pendingFIFO lastObject] objectForKey:@"random_id"]]);
    assert(!outboxAck([NSDictionary dictionary],entry));
    assert(!outboxAck(pair(@"message",pair(@"chat_id",[NSNumber numberWithInt:9])),entry));
    assert(outboxAck(pair(@"seq",[NSNumber numberWithInt:33]),entry));
    [self discardPendingFor:chat];assert(![pendingFIFO count] && ![outbox count]);
    NSDictionary *voice=[NSDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",pendingID(),@"random_id",
        [NSMutableData dataWithLength:16044],@"voiceData",[NSNumber numberWithInt:3],@"type",nil];
    assert([self queueChatItem:voice]);
    NSString *part=pendingPart(cacheRoot,[outbox lastObject],@"voiceData");
    assert([fm fileExistsAtPath:part]);
    [self discardPendingFor:chat];assert(![fm fileExistsAtPath:part]);
    NSString *err=nil;
    HistoryStore *store=[[HistoryStore alloc] initWithPath:[self historyDBPath] error:&err];
    NSArray *items=[NSArray arrayWithObject:pair(@"seq",[NSNumber numberWithInt:14])];
    assert([store mergeMessages:items chat:91 error:&err]);
    [store release];
    NSArray *args=[NSArray arrayWithObjects:[self pageCache],[NSNumber numberWithInt:0],[self historyDBPath],chat,nil];
    busy=YES;
    [self readHistoryWork:args];
    assert([rows count]==1 && number([[rows lastObject] objectForKey:@"seq"])==14 && historyAnchor==0 && needsLatestCoverage);
    [rows removeAllObjects];
    store=[[HistoryStore alloc] initWithPath:[self historyDBPath] error:&err];
    assert([store storePage:items chat:91 direction:@"before" anchor:0 hasMore:NO error:&err]);[store release];
    networkUnavailable=NO;
    [self readHistoryWork:args];
    assert([rows count]==1 && historyAnchor==14 && needsLatestCoverage);
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [fm removeItemAtPath:dir error:NULL];
    puts("offline cache: sparse + stale during request, outbox isolation, retry ID, audio cleanup PASS");
}
@end
@interface TestTitles : OldChat
- (void)runTitles;
@end
@implementation TestTitles
- (void)runTitles {
 NSNumber *peer=[NSNumber numberWithInt:77],*cid=[NSNumber numberWithInt:733];
 contactRows=[[NSMutableArray alloc] init];contactsLoaded=YES;
 NSMutableDictionary *person=[NSMutableDictionary dictionaryWithObjectsAndKeys:peer,@"peer_user_id",cid,@"chat_id",@"alias",@"remark",@"raw",@"title",nil];
 [contactRows addObject:person];
 NSMutableDictionary *d=[NSMutableDictionary dictionaryWithObjectsAndKeys:cid,@"chat_id",@"server",@"title",nil];
 assert([[self displayDialog:d] isEqual:@"alias"]);
 [d setObject:peer forKey:@"peer_user_id"];
 assert([[self displayDialog:d] isEqual:@"alias"]);
 [d setObject:[NSNumber numberWithInt:2] forKey:@"type"];
 assert([[self displayDialog:d] isEqual:@"server"]);
 [d removeObjectForKey:@"type"];[person setObject:@"" forKey:@"remark"];[self invalidateContactOrder];
 assert([[self displayDialog:d] isEqual:@"raw"]);
 [contactRows removeAllObjects];[self invalidateContactOrder];
 assert([[self displayDialog:d] isEqual:@"server"]);
 puts("dialog-title PASS");
 NSNumber *one=[NSNumber numberWithInt:1],*seven=[NSNumber numberWithInt:7];
 NSDictionary *contact=[self directoryItem:peer action:@"inviteToGroup" title:@"Alice" person:pair(@"username",@"abc") source:nil group:NO note:nil];
 assert(!field(contact,@"preview") && matchesDirectory(contact,@"77") && matchesDirectory(contact,@"ABC"));
 assert(reviewsGroup(nil,pair(@"role",one),77) && !reviewsGroup(nil,pair(@"role",seven),77));
 assert(!number(approvalFlag(pair(@"ext",pair(@"join_approval",[NSNumber numberWithInt:0])))));
 assert(!reportList(nil,1) && !reportList(pair(@"items",@"bad"),0));
 assert(reportList(pair(@"items",[NSArray array]),1)!=nil);
 assert([reportList(pair(@"penalties",[NSArray arrayWithObject:one]),1) count]==1);
 puts("report empty vs pending + directory + inbox permissions PASS");
 NSDictionary *card=[NSDictionary dictionaryWithObjectsAndKeys:seven,@"type",@"{\"card\":{\"kind\":\"group\",\"name\":\"Test Group\",\"id\":\"11994\"}}",@"body",one,@"seq",nil];
 NSDictionary *reply=[NSDictionary dictionaryWithObjectsAndKeys:one,@"type",@"{\"text\":\"Answer\",\"quote\":{\"name\":\"Ada\",\"text\":\"Question\",\"id\":\"1:4\"}}",@"body",peer,@"seq",nil];
 forwardBundleRows=[[NSArray alloc] initWithObjects:card,reply,nil];
 NSString *packed=[self encodedForward];assert(packed && [packed rangeOfString:@"11994"].location==NSNotFound);
 NSDictionary *merged=[NSDictionary dictionaryWithObjectsAndKeys:packed,@"body",one,@"type",nil];
 NSArray *parts=[[self decodeTranscript:packed] objectForKey:@"items"];assert([parts count]==2);
 assert([field([[parts objectAtIndex:0] objectForKey:@"part"],@"art") isEqual:@"Group"]);
 assert([field([[parts objectAtIndex:1] objectForKey:@"part"],@"quoted") isEqual:@"Question"]);
 NSString *txt=exportVisibleLine(merged,nil,nil,nil,0);
 assert([txt rangeOfString:@"Question"].location!=NSNotFound && [txt rangeOfString:@"Test Group"].location!=NSNotFound && [txt rangeOfString:@"OC_FWD"].location==NSNotFound);
 puts("forward card + quote + TXT round trip PASS");
 NSMutableDictionary *liked=[NSMutableDictionary dictionaryWithObjectsAndKeys:one,@"id",@"0",@"liked",@"0",@"like_count",nil];
 NSDictionary *aliases=[NSDictionary dictionaryWithObjectsAndKeys:@"true",@"is_liked",@"1",@"likes",nil];
 assert(applyLike(liked,aliases) && number(likeField(liked,YES))==1 && number(likeField(liked,NO))==1);
 assert(applyLike(liked,aliases) && number(likeField(liked,NO))==1);
 assert(applyLike(liked,pair(@"moment",pair(@"liked",@"0"))) && number(likeField(liked,NO))==0);
 assert(!applyLike(liked,pair(@"likes",[NSArray array])) && !number(likeField(liked,YES)));
 assert(applyLike(liked,pair(@"liked",one)) && number(likeField(liked,NO))==1);
 assert(applyLike(liked,pair(@"liked",one)) && number(likeField(liked,NO))==1);
 assert(!validFeed(pair(@"moments",@"invalid")) && !validFeed(pair(@"moments",[NSArray arrayWithObject:@"bad"])));
 assert(validFeed(pair(@"moments",[NSArray arrayWithObject:liked])));
 assert(applicationIcon(pair(@"icon_ref",@"ocmedia://pub/902/thumb"))==902);
 assert(applicationIcon(pair(@"icon",pair(@"media_id",seven)))==7 && !applicationIcon(@"bad"));
 puts("like aliases, toggle idempotence, invalid feed, app icon PASS");
 measureCache=[[NSMutableDictionary alloc] init];
 // No UIApplication in this executable. Use media for layout tests; font
 // initialization requires a foreground graphical process on OS 2.
 NSMutableDictionary *photo=[NSMutableDictionary dictionaryWithDictionary:reply];
 [photo setObject:@"2" forKey:@"type"];
 OCMessageLayout *layout=[self layoutForMessage:photo];
 assert(layout==[self layoutForMessage:photo] && [field(layout->quote,@"preview") isEqual:@"Question"]);
 NSDictionary *reloaded=[NSDictionary dictionaryWithDictionary:photo];
 assert(layout==[self layoutForMessage:reloaded] && layout->source==reloaded);
 NSDictionary *changed=[NSDictionary dictionaryWithObjectsAndKeys:@"3",@"type",@"Edited",@"body",peer,@"seq",nil];
 OCMessageLayout *edit=[self layoutForMessage:changed];
 assert(edit!=layout && !edit->quote && edit->kind==3 && !edit->photo);
 assert(voiceMilliseconds(pair(@"body",@"{\"duration_ms\":3100}"))==3100);
 assert(voiceMilliseconds(pair(@"ext",pair(@"extra",pair(@"duration_ms",@"1812"))))==1812);
 assert(voiceMilliseconds(pair(@"extra",pair(@"duration_ms",@"4765")))==4765);
 assert(voiceMilliseconds(pair(@"duration_ms",@"-1"))==0);
 [self discardPresentationForSequences:[NSArray arrayWithObject:peer]];
 assert(![measureCache objectForKey:peer]);
 NSArray *sorted=[[NSArray arrayWithObjects:pair(@"seq",@"10"),pair(@"seq",@"2"),pair(@"seq",@"99"),nil] sortedArrayUsingFunction:compareSequence context:NULL];
 assert(number([[sorted objectAtIndex:0] objectForKey:@"seq"])==2 && [sorted objectAtIndex:1]==messageAtSequence(sorted,10) && !messageAtSequence(sorted,9));
 assert(messageMinute(pair(@"created_at",@"1700000000000"))==messageMinute(pair(@"created_at",@"1700000000")));
 assert(sorted==orderedMessages(sorted));
 NSArray *bad=[NSArray arrayWithObjects:pair(@"seq",@"10"),pair(@"seq",@"2"),@"bad",pair(@"seq",@"2"),nil];
 assert([orderedMessages(bad) count]==2 && [orderedMessages(bad) objectAtIndex:0]==[bad lastObject]);
 puts("layout reuse + invalidation, numeric ordering, quote lookup, timestamps PASS");
 // Use two temporary, isolated cache scopes. Exercise the same mutation handler
 // after the originating page has gone away, with no network or account token.
 cacheRoot=[@"/tmp" copy];uid=-(long long)getpid();
 NSString *feed=[self detailPath:@"moments" identifier:[NSNumber numberWithInt:0]];
 NSString *author=[self detailPath:@"moments" identifier:peer];
 NSDictionary *post=[NSDictionary dictionaryWithObjectsAndKeys:one,@"id",pair(@"user_id",peer),@"author",nil];
 NSDictionary *snapshot=pair(@"moments",[NSArray arrayWithObject:post]);
 assert(saveCache(snapshot,feed) && saveCache(snapshot,author));
 [self setFeedSnapshot:snapshot path:feed];
 NSDictionary *params=[self momentParams:one];
 assert([self handleMoments:@"moments.like" result:aliases params:params]);
 assert(number(likeField([[momentSnapshot objectForKey:@"moments"] lastObject],YES))==1);
 assert(number(likeField([[[NSDictionary dictionaryWithContentsOfFile:author] objectForKey:@"moments"] lastObject],NO))==1);
 assert([self handleMoments:@"moments.like" result:pair(@"liked",@"false") params:params]);
 for(NSString *file in [NSArray arrayWithObjects:feed,author,nil]){
    NSDictionary *item=[[[NSDictionary dictionaryWithContentsOfFile:file] objectForKey:@"moments"] lastObject];
    assert(item && likeField(item,YES) && !number(likeField(item,YES)) && !number(likeField(item,NO)));
    // Keep these isolated fixtures until both scopes have also received a page refresh.
 }
 puts("actual moments.like -> memory, feed and author disk scopes PASS");
 NSArray *images=[NSArray arrayWithObjects:@"104",@"ocmedia://pub/105/orig",pair(@"media_id",@"106"),pair(@"id",@"107"),@"104",nil];
 NSArray *comments=[NSArray arrayWithObjects:pair(@"id",@"20"),pair(@"comment_id",@"21"),pair(@"id",@"22"),nil];
 NSDictionary *remote=[NSDictionary dictionaryWithObjectsAndKeys:@"1",@"moment_id",pair(@"uid",peer),@"user",images,@"attachments",comments,@"comments",@"4",@"likes",@"1",@"comment_count",nil];
 NSDictionary *read=pair(@"items",[NSArray arrayWithObject:remote]);
 NSDictionary *first=[NSDictionary dictionaryWithObjectsAndKeys:peer,@"user_id",@"2",@"before_id",one,@"limit",nil];
 assert([self handleMoments:@"moments.user" result:read params:first]);
 NSDictionary *refreshed=postWithID(momentSnapshot,1);
 assert([momentPictures(refreshed) count]==4 && number([refreshed objectForKey:@"comment_count"])==3);
 assert(number([[refreshed objectForKey:@"author"] objectForKey:@"user_id"])==77);
 NSDictionary *direct=[NSDictionary dictionaryWithObjectsAndKeys:@"23",@"comment_id",one,@"moment_id",@"ok",@"text",nil];
 assert([self handleMoments:@"moments.comment" result:direct params:params]);
 assert([self handleMoments:@"moments.comment" result:pair(@"comment",direct) params:params]);
 assert([self handleMoments:@"moments.comment" result:pair(@"ok",one) params:params]);
 assert([self handleMoments:@"moments.user" result:pair(@"moments",[NSArray array]) params:first]);
 assert([self handleMoments:@"moments.user" result:pair(@"moments",[NSArray arrayWithObject:pair(@"id",seven)]) params:first]);
 for(NSString *file in [NSArray arrayWithObjects:feed,author,nil]){
    NSDictionary *item=postWithID([NSDictionary dictionaryWithContentsOfFile:file],1);
    assert(item && [momentPictures(item) count]==4 && number([item objectForKey:@"comment_count"])==4);
    assert([[item objectForKey:@"comments"] count]==4 && [field([[item objectForKey:@"comments"] lastObject],@"body") isEqual:@"ok"]);
    unlink([file fileSystemRepresentation]);
 }
 puts("4 photos / 3 comments, scoped refresh, missing and duplicate replies PASS");
}
@end
@interface ExportProbe : OldChat
@end
@implementation ExportProbe
- (void)exportReady:(NSArray *)event {
    assert(number([event objectAtIndex:3]) && number([event objectAtIndex:5])==2);
    NSString *path=[event objectAtIndex:4];
    NSString *body=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    assert([body rangeOfString:@"first"].location<[body rangeOfString:@"second"].location);
    assert([body rangeOfString:@"second"].location!=NSNotFound);
    assert([body rangeOfString:@"PRIVATE_REMOVED"].location==NSNotFound);
    unlink([path fileSystemRepresentation]);puts("TXT export order + count PASS");
}
@end
static void settingsTests(void) {
    assert(cacheClass(@"image-12-4-orig",12)==2);
    assert(cacheClass(@"media-12-19-orig.wav",12)==1);
    assert(cacheClass(@"media-12-19-file-user.wav",12)==0);
    assert(cacheClass(@"media-12-19-orig.mp4",12)<0);
    assert(cacheClass(@"image-120-4-orig",12)<0 && cacheClass(@"emoji-12-demo.jpg",12)<0);
    assert(cacheClass(@"image-12-test",12)<0);
    OCEnglish=YES;assert([myMode(nil) isEqual:@"Online"]);
    assert([exportVisibleLine(pair(@"deleted",[NSNumber numberWithInt:1]),nil,nil,nil,0) rangeOfString:@"[Deleted]"].location!=NSNotFound);
    OCEnglish=NO;assert([myMode(nil) isEqual:@"在线"]);
    assert([quoteExcerpt(pair(@"type",[NSNumber numberWithInt:2])) isEqual:@"[图片]"]);
    assert(number(messageSender(pair(@"sender",pair(@"user_id",[NSNumber numberWithInt:42]))))==42);
    NSDictionary *marker=recallMarker([NSDictionary dictionaryWithObjectsAndKeys:@"secret",@"body",@"999",@"created_at",nil],[NSNumber numberWithInt:2],42);
    assert(isRecalled(marker) && !field(marker,@"body") && number([marker objectForKey:@"created_at"])==999);
    puts("retention classes + bilingual text PASS");
    NSString *dir=[NSString stringWithFormat:@"/tmp/oc-export-%d",getpid()];
    NSString *lib=[dir stringByAppendingPathComponent:@"Library"];
    NSFileManager *fm=[NSFileManager defaultManager];
    assert([fm createDirectoryAtPath:lib withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSString *db=[lib stringByAppendingPathComponent:@"history-9.sqlite"];
    HistoryStore *store=[[HistoryStore alloc] initWithPath:db error:NULL];assert(store);
    for(int i=1;i<=2;i++){
        NSDictionary *r=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:i],@"seq",[NSNumber numberWithInt:1],@"type",i==1?@"first":@"second",@"body",nil];
        assert([store mergeMessages:[NSArray arrayWithObject:r] chat:123 error:NULL]);
    }
    NSNumber *third=[NSNumber numberWithInt:3];
    NSDictionary *secret=[NSDictionary dictionaryWithObjectsAndKeys:third,@"seq",@"PRIVATE_REMOVED",@"body",nil];
    assert([store mergeMessages:[NSArray arrayWithObject:secret] chat:123 error:NULL]);
    assert([store deleteLocalSequences:[NSArray arrayWithObject:third] chat:123 error:NULL]);
    [store release];
    ExportProbe *probe=[[[ExportProbe alloc] init] autorelease];
    for(int i=0;i<=1;i++){
        [probe exportWorker:[NSArray arrayWithObjects:[NSNumber numberWithInt:9],db,@"none",@"none",[NSNumber numberWithInt:i?123:0],nil]];
    }
    [fm removeItemAtPath:dir error:NULL];
}
int main() {
 setbuf(stdout,NULL);
 NSAutoreleasePool *pool=[[NSAutoreleasePool alloc]init];
 // This tool has no UIApplication delegate. Supply the same budgets as
 // applicationDidFinishLaunching before any message or feed measurements.
 devicePolicy=OCPolicyForMachine(OC_TARGET==200?@"iPhone1,2":@"iPhone2,1",
      OC_TARGET==200?128:256,OC_MODERN_SDK,NO);
 assert(devicePolicy.measurements && devicePolicy.read.feedModels);
 settingsTests();
 TestOffline *offline=[[TestOffline alloc] init];[offline runOffline];[offline release];
 assert([navigationName(@"X\u202e\u200dY") isEqual:@"XY"]);
 assert([navigationName(@"X😀") length]>1);
 assert(tapStyle(YES)==UITableViewCellSelectionStyleGray && tapStyle(NO)==UITableViewCellSelectionStyleNone);
 OCFoilGrid g={0};
 assert(!advanceFoil(&g,CGPointMake(12,12)) && !advanceFoil(&g,CGPointMake(14,18)) && !g.started && !g.exposed);
 g.tracing=NO;
 assert(!advanceFoil(&g,CGPointMake(20,25)));
 assert(advanceFoil(&g,CGPointMake(52,25))&OCPlay);
 assert(g.exposed>0 && !(advanceFoil(&g,CGPointMake(277,25))&OCPlay));
 assert(!(advanceFoil(&g,CGPointMake(277,67))&OCPlay));
 int outcome=advanceFoil(&g,CGPointMake(12,67));
 assert((outcome&OCReveal) && !(outcome&OCPlay) && !advanceFoil(&g,CGPointMake(277,67)));
 assert(availableTickets(pair(@"can_play",@"true"))==1 && availableTickets(pair(@"remaining",@"2"))==2);
 assert(availableTickets(pair(@"remaining",@"0"))==0 && availableTickets(nil)<0);
 assert(!canOpenPacket(nil) && canOpenPacket(pair(@"can_claim",@"1")));
 assert(!canOpenPacket([NSDictionary dictionaryWithObjectsAndKeys:@"done",@"status",@"1",@"can_claim",nil]));
 assert(!canOpenPacket([NSDictionary dictionaryWithObjectsAndKeys:@"5",@"my_claim_amount",@"1",@"can_claim",nil]));
 NSString *raw=@"旧聊😂👍🏽";
  assert([readableEmojiLegacy(raw) isEqual:@"旧聊[笑哭][赞]"] && [raw length]==8);
  NSString *emojiShown=readableEmoji(raw);
  assert([emojiShown isEqual:@"旧聊😂[赞]"] || [emojiShown isEqual:@"旧聊[笑哭][赞]"]);
 assert([clipLabel(raw,3) isEqual:@"旧聊…"]);
 assert([readableEmoji(@"𠀀") isEqual:@"𠀀"]);
  NSString *familyShown=readableEmoji(@"👨‍👩‍👧");
  assert([familyShown isEqual:@"[表情]"] || [familyShown isEqual:@"👨‍👩‍👧"]);
  NSDictionary *sticker=[NSDictionary dictionaryWithObjectsAndKeys:@"2",@"type",@"{\"emoji\":1,\"w\":45}",@"body",nil];
  assert(stickerImage(sticker) && [bodyText(sticker) isEqual:@"[表情]"] && !stickerImage(pair(@"type",@"2")));
  assert(stickerImage(pair(@"ext",pair(@"extra",pair(@"emoji",@"1")))));
  assert([readableEmoji(@"A\u202e表情") isEqual:@"A表情"]);
 NSArray *sampleRows=[NSArray arrayWithObjects:pair(@"title",@"Zulu"),pair(@"title",@"Alpha"),@"invalid",nil];
 NSArray *directory=preparedDirectory(sampleRows,nil);
 assert([directory count]==2 && [field([directory objectAtIndex:0],@"title") isEqual:@"Alpha"]);
 assert([preparedDirectory(directory,nil) isEqual:directory]);
 puts("scratch tap/drag/replay, packet eligibility, emoji, directory PASS");
 NSDictionary *clip=[NSDictionary dictionaryWithObjectsAndKeys:@"9",@"type",@"{\"video\":{\"media_id\":78,\"thumb_media_id\":79,\"duration_ms\":41300,\"size\":7777,\"file_name\":\"test.mov\"}}",@"body",nil];
 assert(videoMessage(clip) && !isFileMessage(clip) && videoPosterID(clip)==79 && videoBytes(clip)==7777);
 assert(movieValue(clip,@"duration_ms")==41300 && [movieExtension(clip) isEqual:@"mov"]);
 assert(videoMessage(pair(@"type",@"9")) && videoPosterID(pair(@"type",@"9"))==0);
 assert(videoMessage([NSDictionary dictionaryWithObjectsAndKeys:@"4",@"type",@"file.qt",@"body",nil]));
 assert(isFileMessage([NSDictionary dictionaryWithObjectsAndKeys:@"4",@"type",@"report.pdf",@"body",nil]));
 assert(!videoMessage(pair(@"type",@"3")) && !videoMessage(pair(@"type",@"2")));
 assert(terminalMediaError(@"FILE_EXPIRED") && !terminalMediaError(@"RATE_LIMITED"));
 assert(!showInviteSegment(pair(@"auto_accept_group_invite",@"1")) && showInviteSegment(pair(@"auto_accept_group_invite",@"0")));
 puts("video, poster, media and invite policy PASS");
 [[[TestTitles alloc]init] runTitles];
 for(int actor=0;actor<=2;actor++)for(int target=0;target<=2;target++){
    NSDictionary *member=pair(@"role",[NSNumber numberWithInt:target]);
    assert(!canManageMember(7,7,actor,member));
    assert(canManageMember(7,8,actor,member)==(actor>target));
 }
 assert(!canManageMember(7,8,2,nil));
 assert([groupName(pair(@"ext",pair(@"title",@"Test"))) isEqual:@"Test"]);
 assert([groupName(pair(@"name",@"Preview")) isEqual:@"Preview"]);
 puts("group access + names PASS");
 NSData *sample=[@"sample" dataUsingEncoding:NSUTF8StringEncoding];
 assert([localEmojiName(sample,17) isEqual:localEmojiName(sample,17)]);
 assert(![localEmojiName(sample,17) isEqual:localEmojiName(sample,18)]);
 NSDictionary *req=emojiRequest([NSNumber numberWithInt:42],@"你好");
 assert([req count]==4 && [[req objectForKey:@"name"] isEqual:@"你好"] && number([req objectForKey:@"media_id"])==42 && !number([req objectForKey:@"is_gif"]));
 NSArray *fixtures=[NSArray arrayWithObject:req];
 NSDictionary *wrapped=[NSDictionary dictionaryWithObjectsAndKeys:[NSArray array],@"items",fixtures,@"emojis",nil];
 assert(plazaItems(wrapped)==fixtures && plazaItems(pair(@"plaza",fixtures))==fixtures && plazaItems(pair(@"items",fixtures))==fixtures);
 puts("emoji identity + publish fields + plaza formats PASS");

 OldChat *test=[[[OldChat alloc]init]autorelease];
 NSNumber *who=[NSNumber numberWithInt:101],*typ=[NSNumber numberWithInt:8];
 NSDictionary *message=[NSDictionary dictionaryWithObjectsAndKeys:who,@"sender_id",typ,@"type",@"{\"miniapp\":{\"app_id\":\"oc.demo\",\"title\":\"Demo\"}}",@"body",[NSNumber numberWithInt:1750000000],@"created_at",nil];
 NSDictionary *filter=[NSDictionary dictionaryWithObjectsAndKeys:who,@"sender_id",[NSArray arrayWithObject:typ],@"types",[NSNumber numberWithLongLong:1750000000000LL],@"from_ms",[NSNumber numberWithLongLong:1750000000999LL],@"to_ms",nil];
 assert([test matchesFilter:filter row:message]);
 assert(![test matchesFilter:pair(@"sender_id",typ) row:message]);
 assert(![test matchesFilter:pair(@"link_only",typ) row:message]);
 assert([test matchesFilter:pair(@"link_only",typ) row:pair(@"body",@"HTTPS://example.com")]);
 assert([field([test presentationForCard:message],@"app_id") isEqual:@"oc.demo"]);
 NSDictionary *invite=[NSDictionary dictionaryWithObjectsAndKeys:@"7",@"type",@"{\"card\":{\"kind\":\"group_invite\",\"chat_id\":321}}",@"body",nil];
 assert(number([[test presentationForCard:invite] objectForKey:@"id"])==321);
 assert(number([[test presentationForCard:invite] objectForKey:@"group"]));
 assert([test matchesFilter:pair(@"types",[NSArray arrayWithObject:[NSNumber numberWithInt:9]]) row:clip]);
 assert([test sizeFor:clip].width==164);
 puts("group card numeric ID, video geometry and filter PASS");
 assert(CGSizeEqualToSize([test sizeFor:message],[test sizeFor:invite]));
 assert([test sizeFor:sticker].width<[test sizeFor:pair(@"type",@"2")].width);
 puts("filter + mini card + sticker geometry PASS");
 assert(attachmentCategory(@"Demo.PDF",nil)==1 && attachmentCategory(@"Movie.tar.gz",nil)==2);
 assert(attachmentCategory(@"program.ipa",@"application/zip")==3 && attachmentCategory(@"memo",@"audio/amr")==4);
 assert(attachmentCategory(@"other.bin",nil)==0);
 puts("file categories PASS");
 NSData *zip=[NSData dataWithContentsOfFile:@"/tmp/oc95fixture.zip"];
 NSMutableDictionary *palette=[NSMutableDictionary dictionary];
 assert(zip && readThemeJSON([zip bytes],[zip length],palette,readPalette));
 assert([field(palette,@"bubble_in_bg") isEqual:@"#123456"] && [palette count]==2);
 assert(!readThemeJSON([zip bytes],[zip length]-9,palette,readPalette));
 puts("theme archive PASS");
 OCVoice v={0};
 for(int i=0;i<4;i++){
 v.bytes=i==0?15998:i==1?16000:i==2?960000:32000;v.samples=calloc(v.bytes+44,1);
 NSData *d=voiceStop(&v,i!=3);
 assert(!v.samples);
 if(i==0 || i==3)assert(!d);else {
 assert([d length]==v.bytes+44);
 const UInt32 *p=[d bytes];assert(p[1]==v.bytes+36 && p[6]==8000 && p[7]==16000 && p[10]==v.bytes);
 }
 }
 v.stopping=1;voiceInput(&v,NULL,NULL,NULL,0,NULL);assert(!v.failed);
 assert(voiceCancelZone(100,55) && !voiceCancelZone(100,85));
 OCVoice continuous={0};
 assert(!pthread_mutex_init(&continuous.lock,NULL));continuous.lockReady=YES;
 continuous.samples=calloc(1,VoiceLimit+44);continuous.bytes=VoiceLimit-4;
 int seconds=0;BOOL failed=NO;
 assert(!voiceDrain(&continuous,NO,&seconds,&failed) && continuous.spare);
 unsigned char pcm[16004];memset(pcm,42,sizeof pcm);
 voiceAppend(&continuous,pcm,sizeof pcm);
 assert(continuous.bytes==16000 && !voiceDrain(&continuous,YES,&seconds,&failed));
 NSData *part=voiceDrain(&continuous,NO,&seconds,&failed);
 assert([part length]==VoiceLimit+44 && ((const unsigned char *)[part bytes])[VoiceLimit+43]==42);
 NSData *tail=voiceEnd(&continuous,YES,NULL);
 assert([tail length]==16044 && ((const unsigned char *)[tail bytes])[44]==42);
 puts("Voice short/1s/60s/cancel + reversible drag + exact split OK");[pool drain];return 0;
}
