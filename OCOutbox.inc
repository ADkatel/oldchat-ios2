static NSNumber *pendingID(void){
    // A 64-bit NSNumber with 48 random bits. At most 15 decimal digits:
    // exact in the legacy JSON double codec, including its %.15g formatter.
    long long rid;
    do {rid=((long long)(arc4random() & 0xffffU)<<32) | (long long)arc4random();} while(!rid);
    return [NSNumber numberWithLongLong:rid];
}
// Pending items never participate in server seq, read cursors or history pages.
// Only explicit sends enter the volatile FIFO. On relaunch, require a retry.
static BOOL outboxAck(NSDictionary *result,NSDictionary *entry){
    if(![result isKindOfClass:[NSDictionary class]] || ([result objectForKey:@"ok"] && !number([result objectForKey:@"ok"])))return NO;
    NSDictionary *message=record([result objectForKey:@"message"]);
    if([result objectForKey:@"chat_id"] && number([result objectForKey:@"chat_id"])!=number([entry objectForKey:@"chat_id"]))return NO;
    if([result objectForKey:@"message"] && (!message || number([message objectForKey:@"seq"])<=0))return NO;
    if(message && [result objectForKey:@"seq"] && number([result objectForKey:@"seq"])!=number([message objectForKey:@"seq"]))return NO;
    if([message objectForKey:@"chat_id"] && number([message objectForKey:@"chat_id"])!=number([entry objectForKey:@"chat_id"]))return NO;
    id expected=[entry objectForKey:@"random_id"];
    id echoed=[message objectForKey:@"random_id"], outer=[result objectForKey:@"random_id"];
    if((echoed && number(echoed)!=number(expected)) || (outer && number(outer)!=number(expected)))return NO;
    return number([message objectForKey:@"seq"])>0 || number([result objectForKey:@"seq"])>0;
}
static NSString *pendingPart(NSString *root,NSDictionary *entry,NSString *key){
    long long rid=number([entry objectForKey:@"random_id"]);
    return [root stringByAppendingPathComponent:[NSString stringWithFormat:@"out-%lld-%@%lld-%@",
        number([entry objectForKey:@"uid"]),rid>2147483647LL?@"r":@"",rid,key]];
}
static void removeParts(NSString *root,NSDictionary *entry){
    for(NSString *key in OCPartKeys())
        if([entry objectForKey:key]) unlink([pendingPart(root,entry,key) fileSystemRepresentation]);
}
- (NSString *)pendingIndex {
    return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"pending-%lld.plist",uid]];
}
// These entries have an authoritative ACK. Only retry the local checkpoint,
// never the upload. A later snapshot may also have committed the same removal.
- (void)flushRetiredPending {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flushRetiredPending) object:nil];
    if(![retiredPending count] || !outbox || outboxOwner!=uid || uid<=0 || outboxIndexInvalid)return;
    if(!saveCache(outbox,[self pendingIndex]))return;
    for(NSDictionary *entry in retiredPending)removeParts(cacheRoot,entry);
    [retiredPending removeAllObjects];
}
- (void)loadPending {
    if(outbox && outboxOwner==uid)return;
    [retiredPending release];retiredPending=nil;
    [outbox release];outbox=[[NSMutableArray alloc] init];
    [pendingFIFO release];pendingFIFO=[[NSMutableArray alloc] init];
    outboxOwner=uid;outboxIndexInvalid=NO;
    if(uid<=0)return;
    NSString *path=[self pendingIndex];
    struct stat info;
    if(lstat([path fileSystemRepresentation],&info)!=0){outboxIndexInvalid=errno!=ENOENT;return;}
    NSArray *saved=S_ISREG(info.st_mode)?[NSArray arrayWithContentsOfFile:path]:nil;
    outboxIndexInvalid=OCLivePartIDs(saved,uid)==nil;
    if(!outboxIndexInvalid)[outbox addObjectsFromArray:saved];
}
- (void)forgetPending:(NSDictionary *)item {
    NSMutableArray *next=[NSMutableArray arrayWithArray:outbox];
    [next removeObject:item];
    if(!saveCache(next,[self pendingIndex])){
        [self setStatus:OCT(@"待发列表保存失败",@"Cannot save outbox")];return;
    }
    [pendingFIFO removeObject:item];
    [outbox setArray:next];
    removeParts(cacheRoot,item);
}
- (void)acknowledgePending:(NSDictionary *)entry {
    [pendingFIFO removeObject:entry];
    if(![outbox containsObject:entry])return;
    [self forgetPending:entry];
    if(![outbox containsObject:entry])return;
    // Index write failed. Keep the parts until a successful checkpoint, but
    // never offer an acknowledged entry for manual or automatic retry.
    if(!retiredPending)retiredPending=[[NSMutableArray alloc] init];
    [retiredPending addObject:entry];
    [outbox removeObject:entry];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flushRetiredPending) object:nil];
    [self performSelector:@selector(flushRetiredPending) withObject:nil afterDelay:2.0];
}
- (BOOL)discardPendingFor:(NSNumber *)cid {
    [self loadPending];
    if(outboxIndexInvalid)return NO;
    NSMutableArray *removed=[NSMutableArray array],*kept=[NSMutableArray array];
    for(NSDictionary *item in outbox){
        if(!cid || [cid isEqual:[item objectForKey:@"chat_id"]])[removed addObject:item];
        else [kept addObject:item];
    }
    if(![removed count])return YES;
    if(!saveCache(kept,[self pendingIndex])){
        [self setStatus:OCT(@"待发列表保存失败",@"Cannot save outbox")];return NO;
    }
    [pendingFIFO removeObjectsInArray:removed];
    [outbox setArray:kept];
    for(NSDictionary *item in removed)removeParts(cacheRoot,item);
    if(chat && (!cid || [cid isEqual:chat]))[self renderPending];
    return YES;
}
// The footer is independent of the server rows. A failed send has no seq.
- (void)renderPending {
    if(!chat || !table)return;
    [self loadPending];
    CGFloat w=MAX(320,table.bounds.size.width),y=0;
    UIView *footer=nil;
    for(NSDictionary *item in outbox){
        if(![chat isEqual:[item objectForKey:@"chat_id"]])continue;
        if(!footer){
            footer=[[[UIView alloc] initWithFrame:CGRectMake(0,0,w,1)] autorelease];
            footer.autoresizingMask=UIViewAutoresizingFlexibleWidth;
        }
        BOOL waiting=[pendingFIFO containsObject:item];
        NSString *value=field(item,@"local_draft") ?: field(item,@"body") ?: field(item,@"filename") ?: OCT(@"[图片]",@"[Photo]");
        if([item objectForKey:@"voiceData"])value=[NSString stringWithFormat:OCT(@"语音 %lld″",@"Voice %lld″"),number([item objectForKey:@"duration_ms"])/1000];
        else if([item objectForKey:@"reply_seq"])value=[@"↪ " stringByAppendingString:value];
        value=readableEmoji(value);
        UIFont *font=[UIFont systemFontOfSize:16];
        CGSize size=[value sizeWithFont:font constrainedToSize:CGSizeMake(182,2000) lineBreakMode:UILineBreakModeCharacterWrap];
        CGFloat bw=MAX(62,ceil(size.width)+34),bh=MAX(36,ceil(size.height)+18);
        Bubble *bubble=[[[Bubble alloc] initWithFrame:CGRectMake(w-50-bw,y+5,bw,bh)] autorelease];
        bubble.outgoing=YES;bubble.backgroundColor=[UIColor clearColor];bubble.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;
        UILabel *body=label(CGRectMake(13,5,bw-29,bh-10),16);
        body.text=value;body.numberOfLines=0;body.lineBreakMode=UILineBreakModeCharacterWrap;
        [bubble addSubview:body];[footer addSubview:bubble];
        bubble.pendingIdentifier=number([item objectForKey:@"random_id"]);
        // Use the ordinary sent bubble. Reserve a finger-sized hit area
        // outside the tail, without adding a second line of text.
        CGFloat cx=CGRectGetMinX(bubble.frame)-17,cy=y+5+floor(bh/2);
        UIView *marker;
        if(waiting){
            UIActivityIndicatorView *wheel=[[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray] autorelease];
            [wheel startAnimating];marker=wheel;
        }else{
            UILabel *warning=label(CGRectMake(0,0,32,32),21);
            warning.text=@"!";warning.font=[UIFont boldSystemFontOfSize:21];
            warning.textColor=[UIColor colorWithRed:.82 green:.09 blue:.05 alpha:1];
            warning.shadowColor=[UIColor whiteColor];warning.shadowOffset=CGSizeMake(0,1);
            warning.textAlignment=UITextAlignmentCenter;marker=warning;
        }
        marker.center=CGPointMake(cx,cy);marker.userInteractionEnabled=NO;
        marker.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;
        [footer addSubview:marker];y+=MAX(52,bh+10);
    }
    footer.frame=CGRectMake(0,0,w,y);
    table.tableFooterView=footer;
}
- (void)drainPending {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(drainPending) object:nil];
    if(!active || !token || outboxOwner!=uid || ![pendingFIFO count] || busy)return;
    [self request:@"local.outbox" params:[pendingFIFO objectAtIndex:0]];
}
- (BOOL)openPendingAt:(CGPoint)point {
    UIView *footer=table.tableFooterView;
    if(!footer || !CGRectContainsPoint(footer.frame,point))return NO;
    CGPoint local=[footer convertPoint:point fromView:table];
    for(Bubble *bubble in footer.subviews){
        if(![bubble isKindOfClass:[Bubble class]])continue;
        CGRect hit=bubble.frame;hit.origin.x-=36;hit.size.width+=36;
        if(!CGRectContainsPoint(hit,local))continue;
        for(NSDictionary *item in outbox){
            if(![chat isEqual:[item objectForKey:@"chat_id"]] || number([item objectForKey:@"random_id"])!=bubble.pendingIdentifier)continue;
            if([pendingFIFO containsObject:item]){[self setStatus:OCT(@"发送中…",@"Sending…")];return YES;}
            if(dismissibleChatSheet)return YES;
            [pendingChoice release];pendingChoice=[item retain];
            [self endMessagePress];outlinedBubble=[bubble retain];outlinedBubble.outlined=YES;
            [self dismissComposerKeyboard];
            UIActionSheet *sheet=[[UIActionSheet alloc] initWithTitle:OCT(@"未发送",@"Not sent") delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
            [sheet addButtonWithTitle:OCT(@"重新发送",@"Retry")];
            sheet.destructiveButtonIndex=[sheet addButtonWithTitle:OCT(@"删除",@"Delete")];
            sheet.cancelButtonIndex=[sheet addButtonWithTitle:OCT(@"取消",@"Cancel")];
            sheet.tag=775;[self showDismissibleChatSheet:sheet];[sheet release];return YES;
        }
    }
    return NO;
}
- (void)resolvePending:(NSInteger)index {
    NSDictionary *item=[pendingChoice autorelease];pendingChoice=nil;
    if(!item || outboxOwner!=uid || ![outbox containsObject:item] || ![chat isEqual:[item objectForKey:@"chat_id"]] || [pendingFIFO containsObject:item])return;
    if(index==1)[pendingFIFO addObject:item];
    else if(index==2)[self forgetPending:item];
    else return;
    [self renderPending];[self drainPending];
}
- (BOOL)queueChatItem:(NSDictionary *)params {
    if(!chat || !token || uid<=0 || ![chat isEqual:[params objectForKey:@"chat_id"]])return NO;
    [self loadPending];
    if(outboxIndexInvalid){
        [self setStatus:OCT(@"待发列表无法读取，未发送",@"Outbox unreadable. Not sent.")];return NO;
    }
    if([outbox count]>=32){[self setStatus:OCT(@"请先处理未发送的消息",@"Retry or discard unsent messages first")];return NO;}
    NSMutableDictionary *entry=[NSMutableDictionary dictionaryWithDictionary:params];
    [entry setObject:[NSNumber numberWithLongLong:uid] forKey:@"uid"];
    [entry removeObjectForKey:@"folder"];
    if(!OCLivePartIDs([NSArray arrayWithObject:entry],uid))return NO;
    for(NSDictionary *old in retiredPending)if([[old objectForKey:@"random_id"] isEqual:[entry objectForKey:@"random_id"]])return NO;
    for(NSDictionary *old in outbox)if([[old objectForKey:@"random_id"] isEqual:[entry objectForKey:@"random_id"]])return NO;
    NSArray *keys=OCPartKeys();
    for(NSString *key in keys)if([entry objectForKey:key]){
        struct stat info;
        if(lstat([pendingPart(cacheRoot,entry,key) fileSystemRepresentation],&info)==0 || errno!=ENOENT){
            [self setStatus:OCT(@"附件路径不可用，请重试",@"Attachment unavailable. Try again.")];return NO;
        }
    }
    for(NSString *key in keys){
        id value=[entry objectForKey:key];if(!value)continue;
        NSData *bytes=[key isEqual:@"source"]?[NSData dataWithContentsOfMappedFile:value]:value;
        NSString *path=pendingPart(cacheRoot,entry,key);
        if(![bytes length] || [bytes length]>8*1024*1024 || ![bytes writeToFile:path atomically:YES]){
            removeParts(cacheRoot,entry);[self setStatus:OCT(@"附件保存失败，未发送",@"Attachment not saved or sent")];return NO;
        }
        chmod([path fileSystemRepresentation],0600);
        [entry setObject:[NSNumber numberWithUnsignedInteger:[bytes length]] forKey:key];
    }
    [outbox addObject:entry];
    if(!saveCache(outbox,[self pendingIndex])){
        [outbox removeLastObject];removeParts(cacheRoot,entry);
        [self setStatus:OCT(@"本机保存失败，未发送",@"Not saved or sent")];return NO;
    }
    if(!networkUnavailable)[pendingFIFO addObject:entry];
    [self renderPending];[self scrollToLatest];[self drainPending];
    return YES;
}
- (NSDictionary *)sendPending:(NSDictionary *)entry ticket:(NSString *)ticket {
    if(number([entry objectForKey:@"type"])==1){
        NSMutableDictionary *rpc=[NSMutableDictionary dictionary];
        for(NSString *key in [NSArray arrayWithObjects:@"chat_id",@"type",@"body",@"random_id",@"reply_seq",nil])
            if([entry objectForKey:key])[rpc setObject:[entry objectForKey:key] forKey:key];
        return [wire call:@"messages.send" params:rpc token:ticket];
    }
    NSMutableDictionary *media=[NSMutableDictionary dictionaryWithDictionary:entry];
    [media setObject:[OCDataRoot() stringByAppendingPathComponent:@"Documents"] forKey:@"folder"];
    for(NSString *key in OCPartKeys()){
        if(![entry objectForKey:key])continue;
        NSString *path=pendingPart(cacheRoot,entry,key);
        NSData *data=[NSData dataWithContentsOfMappedFile:path];
        if(!data || [data length]!=number([entry objectForKey:key]))[NSException raise:@"OldChat" format:OCT(@"本地附件不可用",@"Local attachment unavailable")];
        [media setObject:[key isEqual:@"source"]?(id)path:(id)data forKey:key];
    }
    return [self uploadChatPhoto:media ticket:ticket];
}
