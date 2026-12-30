static NSNumber *pendingID(void){
    return [NSNumber numberWithUnsignedInt:1+arc4random()%2147483647];
}
// Pending items never participate in server seq, read cursors or history pages.
// Only explicit sends enter the volatile FIFO. On relaunch, require a retry.
static BOOL outboxAck(NSDictionary *result,NSDictionary *entry){
    if(![result isKindOfClass:[NSDictionary class]] || ([result objectForKey:@"ok"] && !number([result objectForKey:@"ok"])))return NO;
    NSDictionary *message=record([result objectForKey:@"message"]);
    if([message objectForKey:@"chat_id"] && number([message objectForKey:@"chat_id"])!=number([entry objectForKey:@"chat_id"]))return NO;
    return number([message objectForKey:@"seq"])>0 || number([result objectForKey:@"seq"])>0;
}
static NSString *pendingPart(NSString *root,NSDictionary *entry,NSString *key){
    return [root stringByAppendingPathComponent:[NSString stringWithFormat:@"out-%lld-%lld-%@",
        number([entry objectForKey:@"uid"]),number([entry objectForKey:@"random_id"]),key]];
}
static void removeParts(NSString *root,NSDictionary *entry){
    for(NSString *key in [NSArray arrayWithObjects:@"data",@"thumbnail",@"voiceData",@"source",nil])
        if([entry objectForKey:key]) unlink([pendingPart(root,entry,key) fileSystemRepresentation]);
}
- (NSString *)pendingIndex {
    return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"pending-%lld.plist",uid]];
}
- (void)loadPending {
    if(outbox && outboxOwner==uid)return;
    [outbox release];outbox=[[NSMutableArray alloc] init];
    [pendingFIFO release];pendingFIFO=[[NSMutableArray alloc] init];
    outboxOwner=uid;
    if(uid<=0)return;
    for(id item in [NSArray arrayWithContentsOfFile:[self pendingIndex]]){
        if(!record(item) || number([item objectForKey:@"uid"])!=uid || number([item objectForKey:@"random_id"])<=0 ||
           number([item objectForKey:@"chat_id"])<=0)continue;
        [outbox addObject:item];
    }
}
- (void)forgetPending:(NSDictionary *)item {
    [pendingFIFO removeObject:item];
    [outbox removeObject:item];
    if(!saveCache(outbox,[self pendingIndex]))[self setStatus:OCT(@"待发列表保存失败",@"Cannot save outbox")];
    removeParts(cacheRoot,item);
}
- (void)discardPendingFor:(NSNumber *)cid {
    [self loadPending];
    for(NSDictionary *item in [[outbox copy] autorelease])
        if(!cid || [cid isEqual:[item objectForKey:@"chat_id"]])[self forgetPending:item];
    if(chat && (!cid || [cid isEqual:chat]))table.tableFooterView=nil;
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
        UIFont *font=[UIFont systemFontOfSize:16];
        CGSize size=[value sizeWithFont:font constrainedToSize:CGSizeMake(182,2000) lineBreakMode:UILineBreakModeCharacterWrap];
        CGFloat bw=MAX(62,ceil(size.width)+34),bh=MAX(36,ceil(size.height)+18);
        Bubble *bubble=[[[Bubble alloc] initWithFrame:CGRectMake(w-50-bw,y+5,bw,bh)] autorelease];
        bubble.outgoing=YES;bubble.backgroundColor=[UIColor clearColor];bubble.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;
        UILabel *body=label(CGRectMake(13,5,bw-29,bh-10),16);
        body.text=value;body.numberOfLines=0;body.lineBreakMode=UILineBreakModeCharacterWrap;
        [bubble addSubview:body];[footer addSubview:bubble];
        UIButton *state=[UIButton buttonWithType:UIButtonTypeCustom];
        state.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;
        state.frame=CGRectMake(w-265,y+bh,218,44);
        state.contentHorizontalAlignment=UIControlContentHorizontalAlignmentRight;
        state.font=[UIFont boldSystemFontOfSize:13];
        state.tag=(NSInteger)number([item objectForKey:@"random_id"]);
        [state setTitle:waiting?OCT(@"发送中…",@"Sending…"):OCT(@"未发送 · 点此重发",@"Not sent · Tap to retry") forState:UIControlStateNormal];
        [state setTitleColor:waiting?[UIColor darkGrayColor]:[UIColor redColor] forState:UIControlStateNormal];
        [state setTitleColor:[UIColor grayColor] forState:UIControlStateHighlighted];
        state.enabled=!waiting;
        [state addTarget:self action:@selector(pendingChoice:) forControlEvents:UIControlEventTouchUpInside];
        [footer addSubview:state];y+=bh+44;
    }
    footer.frame=CGRectMake(0,0,w,y);
    table.tableFooterView=footer;
}
- (void)drainPending {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(drainPending) object:nil];
    if(!active || !token || outboxOwner!=uid || ![pendingFIFO count] || busy)return;
    [self request:@"local.outbox" params:[pendingFIFO objectAtIndex:0]];
}
- (void)pendingChoice:(UIButton *)sender {
    for(NSDictionary *item in outbox){
        if(![chat isEqual:[item objectForKey:@"chat_id"]] || number([item objectForKey:@"random_id"])!=sender.tag || [pendingFIFO containsObject:item])continue;
        [pendingChoice release];pendingChoice=[item retain];
        UIAlertView *alert=[[UIAlertView alloc] initWithTitle:OCT(@"消息未发送",@"Message not sent") message:nil delegate:self
            cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:OCT(@"重新发送",@"Retry"),OCT(@"删除本地消息",@"Discard"),nil];
        alert.tag=774;[alert show];[alert release];break;
    }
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
    if([outbox count]>=32){[self setStatus:OCT(@"请先处理未发送的消息",@"Retry or discard unsent messages first")];return NO;}
    NSMutableDictionary *entry=[NSMutableDictionary dictionaryWithDictionary:params];
    [entry setObject:[NSNumber numberWithLongLong:uid] forKey:@"uid"];
    [entry removeObjectForKey:@"folder"];
    for(NSDictionary *old in outbox)if([[old objectForKey:@"random_id"] isEqual:[entry objectForKey:@"random_id"]])return NO;
    for(NSString *key in [NSArray arrayWithObjects:@"voiceData",@"data",@"thumbnail",@"source",nil]){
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
    for(NSString *key in [NSArray arrayWithObjects:@"voiceData",@"data",@"thumbnail",@"source",nil]){
        if(![entry objectForKey:key])continue;
        NSString *path=pendingPart(cacheRoot,entry,key);
        NSData *data=[NSData dataWithContentsOfMappedFile:path];
        if(!data || [data length]!=number([entry objectForKey:key]))[NSException raise:@"OldChat" format:OCT(@"本地附件不可用",@"Local attachment unavailable")];
        [media setObject:[key isEqual:@"source"]?(id)path:(id)data forKey:key];
    }
    return [self uploadChatPhoto:media ticket:ticket];
}
