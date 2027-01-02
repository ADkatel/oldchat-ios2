// Red packet detail. All amounts and claim permission come from the server.
static BOOL canOpenPacket(NSDictionary *model){
    NSString *status=[field(model,@"status") lowercaseString];
    NSString *left=plainValue([model objectForKey:@"remaining_count"]);
    return [plainValue([model objectForKey:@"can_claim"]) boolValue] &&
        number([model objectForKey:@"my_claim_amount"])<=0 && (!left || [left integerValue]>0) &&
        ![status isEqual:@"done"] && ![status isEqual:@"expired"];
}
static UILabel *packetLabel(UIView *box,CGRect r,NSString *text,CGFloat font,UIColor *ink,BOOL emphasis){
    UILabel *v=label(r,font);
    if(emphasis)v.font=[UIFont boldSystemFontOfSize:font];
    v.textAlignment=UITextAlignmentCenter;v.text=text;v.textColor=ink;
    v.adjustsFontSizeToFitWidth=YES;v.minimumFontSize=MIN(font,11);
    [box addSubview:v];return v;
}
- (void)readPacket {
    if(!busy && [claimPacketID length])[self request:@"redpacket.detail" params:pair(@"packet_id",claimPacketID)];
}
- (void)showPacket:(NSString *)key {
    if(busy || detailNavigation || ![key length])return;
    [claimPacketID release];claimPacketID=[key copy];
    [self presentDetail];
    detailPage.title=OCT(@"红包详情",@"Red packet");
    detailNavigation.navigationBar.tintColor=ticketTint;
    detailPage.pageAction=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(readPacket)] autorelease];
    listHint(detailPage.tableView,OCT(@"正在查看红包…",@"Loading red packet…"));
    if(tabletLayout)[self commitConversationTransition];
    [self readPacket];
}
- (void)renderPacket:(NSDictionary *)packet {
    UITableView *view=detailPage.tableView;
    [detailRows removeAllObjects];
    BOOL available=canOpenPacket(packet);
    NSString *total=plainValue([packet objectForKey:@"total_amount"]);
    NSString *count=plainValue([packet objectForKey:@"total_count"]);
    NSString *left=plainValue([packet objectForKey:@"remaining_count"]);
    NSString *rest=plainValue([packet objectForKey:@"remaining_amount"]);
    NSString *mine=plainValue([packet objectForKey:@"my_claim_amount"]);
    NSString *state=[field(packet,@"status") lowercaseString];
    NSString *packetState=[state isEqual:@"expired"]?OCT(@"已过期",@"Expired"):([state isEqual:@"done"] || (left && ![left integerValue])?OCT(@"已领完",@"All claimed"):(available?OCT(@"等待领取",@"Ready to open"):OCT(@"旧聊红包",@"OldChat red packet")));
    if([mine longLongValue]>0)packetState=[NSString stringWithFormat:OCT(@"我领到了 %@ 旧币",@"You received %@ coins"),mine];
    NSString *sender=field(packet,@"creator_name") ?: field([profiles objectForKey:plainValue([packet objectForKey:@"creator_uid"]) ?: @""],@"nickname");
    NSString *creator=sender?[NSString stringWithFormat:OCT(@"%@ 的红包",@"From %@"),sender]:OCT(@"旧聊红包",@"OldChat red packet");
    CGFloat end=available?286:235;
    UIView *header=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,end+26)] autorelease];
    UIImageView *art=[[[UIImageView alloc] initWithImage:componentArt(@"PacketHeader.png")] autorelease];
    art.frame=CGRectMake(10,8,300,162);[header addSubview:art];
    if(!art.image)art.backgroundColor=ticketTint;
    packetLabel(art,CGRectMake(21,13,258,20),readableEmoji(creator),14,ticketInk,NO);
    UILabel *greeting=packetLabel(art,CGRectMake(28,39,244,29),readableEmoji(field(packet,@"title") ?: OCT(@"恭喜发财，大吉大利！",@"Good luck!")),20,[UIColor whiteColor],YES);
    greeting.shadowColor=[UIColor colorWithWhite:0 alpha:.42];greeting.shadowOffset=CGSizeMake(0,1);
    UILabel *claim=packetLabel(art,CGRectMake(20,126,260,26),packetState,16,ticketInk,YES);
    claim.tag=9810;claim.shadowColor=greeting.shadowColor;claim.shadowOffset=greeting.shadowOffset;
    UIColor *brown=[UIColor colorWithRed:.44 green:.18 blue:.09 alpha:1];
    NSString *paid=count && left?[NSString stringWithFormat:@"%lld / %@",MAX(0,[count longLongValue]-[left longLongValue]),count]:@"—";
    NSString *sum=total?[NSString stringWithFormat:OCT(@"%@ 旧币",@"%@ coins"),total]:@"—";
    packetLabel(header,CGRectMake(10,181,150,24),sum,19,ticketTint,YES);
    packetLabel(header,CGRectMake(160,181,150,24),paid,19,brown,YES);
    packetLabel(header,CGRectMake(10,205,150,20),OCT(@"红包总额",@"Total"),13,brown,NO);
    packetLabel(header,CGRectMake(160,205,150,20),OCT(@"已领取份数",@"Shares claimed"),13,brown,NO);
    if(available){
        UISegmentedControl *button=[self profileButton:OCT(@"拆红包",@"Open packet") tint:ticketTint text:ticketInk action:@selector(claimOpenPacket)];
        button.tag=9811;button.frame=CGRectMake(13,235,294,42);[header addSubview:button];
    }
    UILabel *title=packetLabel(header,CGRectMake(20,end,280,22),OCT(@"领取记录",@"Claim history"),14,brown,YES);
    title.textAlignment=UITextAlignmentLeft;
    if(rest){
        UILabel *remaining=packetLabel(header,CGRectMake(136,end,164,22),[NSString stringWithFormat:OCT(@"剩余 %@ 旧币",@"%@ coins left"),rest],13,brown,NO);
        remaining.textAlignment=UITextAlignmentRight;
    }
    view.tableHeaderView=centeredPanel(header);
    id claims=[packet objectForKey:@"claims"];
    if([claims isKindOfClass:[NSArray class]])for(id receipt in claims){
        if(!record(receipt))continue;
        NSString *key=firstText(receipt,@"uid user_id");
        if(number(key)<=0)continue;
        NSDictionary *person=record([profiles objectForKey:key]);
        NSString *name=firstText(receipt,@"display_name nickname") ?: field(person,@"nickname") ?: [NSString stringWithFormat:OCT(@"用户%@",@"User %@"),key];
        long long mid=mediaID(receipt,@"avatar_media_id",@"avatar_url") ?: mediaID(person,@"avatar_media_id",@"avatar_url");
        NSString *amount=plainValue([receipt objectForKey:@"amount"]);
        [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"packetReceipt",@"action",key,@"id",readableEmoji(name),@"title",
            [NSNumber numberWithLongLong:mid],@"avatar",amount?[NSString stringWithFormat:OCT(@"%@ 旧币",@"%@ coins"),amount]:@"—",@"preview",nil]];
    }
    listHint(view,[detailRows count]?nil:OCT(@"暂无领取记录",@"No claims yet"));
    [view reloadData];
}
- (UITableViewCell *)packetReceipt:(UITableView *)tableView model:(NSDictionary *)model {
    UITableViewCell *cell=[tableView dequeueReusableCellWithIdentifier:@"packetReceipt"];
    if(!cell){
        cell=[[[UITableViewCell alloc] initWithFrame:CGRectZero reuseIdentifier:@"packetReceipt"] autorelease];
        cell.selectionStyle=UITableViewCellSelectionStyleNone;
        UILabel *who=label(CGRectMake(58,12,123,34),15);who.tag=9812;[cell.contentView addSubview:who];
        UILabel *amount=packetLabel(cell.contentView,CGRectMake(182,12,105,34),nil,16,ticketTint,YES);
        amount.tag=9813;amount.textAlignment=UITextAlignmentRight;
    }
    UILabel *who=(UILabel *)[cell.contentView viewWithTag:9812];
    who.text=field(model,@"title");
    who.textColor=number([model objectForKey:@"id"])==uid?ticketTint:[UIColor blackColor];
    ((UILabel *)[cell.contentView viewWithTag:9813]).text=field(model,@"preview");
    [self bindAvatarIn:cell.contentView name:who.text media:[model objectForKey:@"avatar"]];
    return cell;
}
- (void)claimOpenPacket {
    UIControl *button=(UIControl *)[detailPage.tableView.tableHeaderView viewWithTag:9811];
    if(!busy && [claimPacketID length] && button.enabled){
        button.enabled=NO;
        [self request:@"redpacket.claim" params:pair(@"packet_id",claimPacketID)];
    }
}
