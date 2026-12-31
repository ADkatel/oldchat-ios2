- (void)section:(NSString *)title {
    NSNumber *index=[NSNumber numberWithUnsignedInteger:[entries count]];
    if([[starts lastObject] isEqual:index]) [headings replaceObjectAtIndex:[headings count]-1 withObject:title ?: @""];
    else { [starts addObject:index]; [headings addObject:title ?: @""]; }
}
- (void)resetEntries {
    [entries removeAllObjects]; [starts removeAllObjects]; [headings removeAllObjects];
    [self section:nil];
}
- (NSDictionary *)itemAt:(NSIndexPath *)path {
    if(!path || path.section>=[starts count] || path.row>=[self tableView:tableView numberOfRowsInSection:path.section])return nil;
    NSUInteger index=number([starts objectAtIndex:path.section])+path.row;
    return index<[entries count]?[entries objectAtIndex:index]:nil;
}
- (void)identity:(NSString *)title subtitle:(NSString *)subtitle media:(long long)mid cover:(long long)cover {
    NSDictionary *p=[NSDictionary dictionaryWithObjectsAndKeys:title ?: OCT(@"用户",@"User"),@"title",subtitle ?: @"",@"preview",[NSNumber numberWithLongLong:mid],@"avatar",[NSNumber numberWithLongLong:cover],@"cover",nil];
    [self row:title detail:nil to:nil data:pair(@"portrait",p)];
}
- (void)fieldName:(NSString *)name value:(NSString *)value {
    if([value length]) [self row:name detail:value to:nil data:nil];
}
- (void)describeItem:(NSDictionary *)item {
    BOOL review=[route isEqual:@"review"] || [route isEqual:@"receipt"] || [route isEqual:@"auditDetail"] || [route isEqual:@"appealDetail"] || [route isEqual:@"penalty"];
    BOOL group=[route isEqual:@"invite"] || [route isEqual:@"request"];
    NSString *status=serviceState(firstText(item,@"status result"));
    NSString *created=serviceDate([item objectForKey:@"created_at"] ?: [item objectForKey:@"created_ms"]);
    if(review) {
        NSString *kind=serviceState(field(item,@"target_type")) ?: @"";
        NSString *category=serviceState(field(item,@"category")) ?: @"";
        NSString *target=firstText(item,@"target_user_name target_name group_name respondent_name");
        NSString *summary=firstText(item,@"summary content message text");
        NSString *ref=firstText(item,@"report_id appeal_id id") ?: firstText(context,@"report_id");
        NSString *line=[NSString stringWithFormat:@"%@%@%@",kind,[category length] && [kind length]?@" · ":@"",category];
        NSString *heading=firstText(item,@"type action") ?: status;
        [self row:serviceState(heading) ?: OCT(@"举报记录",@"Reports") detail:created ?: line to:nil data:pair(@"emphasis",@"status")];
        if(ref) [self fieldName:OCT(@"编号",@"ID") value:ref];
        if(created) [self fieldName:OCT(@"类别",@"Category") value:line];
        if(target) [self identity:target subtitle:firstText(item,@"target_uid_code target_user_id") ?: kind media:mediaID(item,@"target_avatar_id",@"target_user_avatar") cover:0];
        [self section:OCT(@"举报内容",@"Report")];
        [self fieldName:OCT(@"内容摘要",@"Summary") value:summary];
        [self fieldName:OCT(@"举报人",@"Reporter") value:field(item,@"reporter_name")];
        [self fieldName:[route isEqual:@"appealDetail"]?OCT(@"申诉理由",@"Appeal reason"):OCT(@"原因说明",@"Notes") value:firstText(item,@"reason appeal_reason description")];
        id pictures=[item objectForKey:@"screenshots"];
        if([pictures isKindOfClass:[NSArray class]]) {
            int index=0;
            for(id picture in pictures) {
                long long mid=record(picture)?mediaID(picture,@"media_id",@"url"):([picture isKindOfClass:[NSString class]] && [picture hasPrefix:@"ocmedia://"]?mediaID(pair(@"url",picture),@"media_id",@"url"):number(picture));
                if(mid>0) {
                    NSNumber *media=[NSNumber numberWithLongLong:mid];
                    [self row:[NSString stringWithFormat:OCT(@"附件 %d",@"Attachment %d"),++index] detail:OCT(@"查看截图",@"View screenshot") to:@"!image" data:[NSDictionary dictionaryWithObjectsAndKeys:media,@"media_id",media,@"_avatar",nil]];
                }
            }
        }
        [self section:OCT(@"处理进度",@"Progress")];
        [self fieldName:OCT(@"处理时间",@"Decision date") value:serviceDate([item objectForKey:@"handled_at"] ?: [item objectForKey:@"updated_at"])];
        [self fieldName:OCT(@"审核员",@"Reviewer") value:firstText(item,@"reviewer_name handler_name")];
        [self fieldName:OCT(@"处理结果",@"Decision") value:serviceState(firstText(item,@"result decision action"))];
        [self fieldName:OCT(@"处理说明",@"Decision notes") value:firstText(item,@"note detail reply result_note")];
        [self fieldName:OCT(@"截止时间",@"Until") value:serviceDate([item objectForKey:@"expires_at"] ?: [item objectForKey:@"until"])];
        NSArray *actions=[item objectForKey:@"actions"];
        if([actions isKindOfClass:[NSArray class]]) {
            NSMutableArray *labels=[NSMutableArray array];
            for(id a in actions) if(plainValue(a)) [labels addObject:serviceState(plainValue(a))];
            [self fieldName:OCT(@"处理措施",@"Actions") value:[labels componentsJoinedByString:@"、"]];
        }
        if(number([item objectForKey:@"locked"])) [self link:OCT(@"其他审核员正在处理",@"Another reviewer is handling this") to:nil data:nil];
    } else if(group) {
        BOOL invite=[route isEqual:@"invite"];
        NSString *name=invite?firstText(item,@"group_name title name"):firstText(item,@"display_name nickname username");
        NSString *intro=invite?[NSString stringWithFormat:OCT(@"群号 %@",@"Group %@"),firstText(item,@"chat_id") ?: @"—"]:firstText(item,@"uid_code username");
        long long avatar=mediaID(item,@"avatar_media_id",invite?@"group_avatar":@"avatar_url");
        [self identity:name subtitle:intro media:avatar cover:0];
        if(invite) {
            [self fieldName:OCT(@"成员人数",@"Members") value:firstText(item,@"member_count")];
            if(field(item,@"inviter_name")) [self identity:field(item,@"inviter_name") subtitle:OCT(@"邀请你加入该群",@"Invited you to join") media:mediaID(item,@"inviter_avatar_id",@"inviter_avatar") cover:0];
        } else {
            [self fieldName:OCT(@"群聊",@"Groups") value:firstText(item,@"group_name chat_id")];
            [self fieldName:OCT(@"称号",@"Title") value:field(item,@"user_title")];
            [self fieldName:OCT(@"验证消息",@"Request") value:field(item,@"reason")];
        }
        [self fieldName:invite?OCT(@"邀请时间",@"Invited"):OCT(@"申请时间",@"Requested") value:created];
        [self fieldName:OCT(@"状态",@"State") value:[status isEqual:@"0"]?OCT(@"等待确认",@"Awaiting confirmation"):status];
    } else {
        NSString *name=firstText(item,@"name client_name title app_name");
        NSString *author=firstText(item,@"author owner_name uploader_name developer_name");
        long long icon=mediaID(item,@"icon_media_id",@"icon_ref");
        if(!icon) icon=mediaID(item,@"avatar_media_id",@"icon_url");
        if(name) [self identity:name subtitle:author ?: firstText(item,@"app_id version_name client_id") media:icon cover:0];
        [self fieldName:OCT(@"简介",@"About") value:firstText(item,@"description intro summary")];
        [self fieldName:OCT(@"状态",@"State") value:status];
        [self fieldName:OCT(@"操作",@"Action") value:serviceState(field(item,@"action"))];
        [self fieldName:OCT(@"处理说明",@"Decision notes") value:firstText(item,@"detail note reason")];
        [self section:OCT(@"详细信息",@"Details")];
        [self fieldName:OCT(@"版本",@"Version") value:firstText(item,@"version_name version")];
        [self fieldName:OCT(@"下载次数",@"Downloads") value:firstText(item,@"downloads download_count")];
        [self fieldName:OCT(@"资源数量",@"Assets") value:firstText(item,@"asset_count item_count")];
        long long size=number([item objectForKey:@"zip_size"] ?: [item objectForKey:@"pkg_size"]);
        if(size>0) [self fieldName:OCT(@"文件大小",@"File size") value:fileSize(size)];
        [self fieldName:OCT(@"主题风格",@"Style") value:serviceState(field(item,@"style"))];
        [self fieldName:OCT(@"应用 ID",@"App ID") value:field(item,@"app_id")];
        [self fieldName:OCT(@"客户端 ID",@"Client ID") value:firstText(item,@"client_id")];
        [self fieldName:OCT(@"举报编号",@"Report ID") value:firstText(item,@"report_id")];
        [self fieldName:OCT(@"创建时间",@"Created") value:created];
        [self fieldName:OCT(@"更新时间",@"Updated") value:serviceDate([item objectForKey:@"updated_at"])];
        NSArray *urls=[item objectForKey:@"redirect_uris"];
        if([urls isKindOfClass:[NSArray class]]) for(id uri in urls) if(plainValue(uri)) [self fieldName:OCT(@"回调地址",@"Callback URL") value:plainValue(uri)];
    }
    [self section:nil];
}

- (void)showCourtTab:(UISegmentedControl *)control {
    if(working || control.selectedSegmentIndex<0 || control.selectedSegmentIndex>2)return;
    [self resetEntries]; loaded=NO; [tableView reloadData]; [self fetch];
}
- (void)renderCourtCase:(NSDictionary *)result {
    NSDictionary *item=record([result objectForKey:@"case"]);
    if(!item || number([item objectForKey:@"id"])!=number([context objectForKey:@"case_id"])){
        listHint(tableView,OCT(@"无法核对案件编号",@"Case ID mismatch"));return;
    }
    [self section:OCT(@"案件信息",@"Case")];
    [self fieldName:OCT(@"类别",@"Category") value:firstText(item,@"category_label category")];
    [self fieldName:OCT(@"立案时间",@"Opened") value:serviceDate([item objectForKey:@"created_at"])];
    [self fieldName:OCT(@"原告",@"Claimant") value:field(item,@"reporter_name")];
    [self fieldName:OCT(@"被告",@"Respondent") value:field(item,@"defendant_name")];
    [self fieldName:OCT(@"情况说明",@"Statement") value:field(item,@"report_reason")];
    [self fieldName:OCT(@"答辩",@"Response") value:field(item,@"defense_reason")];
    [self fieldName:OCT(@"参与人数",@"Jurors") value:plainValue([item objectForKey:@"total_vote_count"])];
    if(!number([item objectForKey:@"blind"])){
        [self fieldName:OCT(@"支持封禁",@"Ban") value:plainValue([item objectForKey:@"ban_vote_count"])];
        [self fieldName:OCT(@"支持保留",@"Keep") value:plainValue([item objectForKey:@"keep_vote_count"])];
    }
    NSArray *opinions=[result objectForKey:@"final_votes"];
    if([opinions isKindOfClass:[NSArray class]] && [opinions count]){
        [self section:OCT(@"公开复审意见",@"Public review")];
        for(id vote in opinions){
            if(!record(vote))continue;
            NSString *choice=field(vote,@"verdict");
            NSString *decision=[choice isEqual:@"ban"]?OCT(@"封禁",@"Ban"):([choice isEqual:@"keep"]?OCT(@"保留",@"Keep"):OCT(@"复审",@"Review"));
            NSString *note=field(vote,@"note");
            [self fieldName:field(vote,@"reviewer_name") ?: OCT(@"审核员",@"Reviewer") value:note?[NSString stringWithFormat:@"%@ · %@",decision,note]:decision];
        }
    }
    if(field(item,@"final_note") || [item objectForKey:@"closed_at"]){
        [self section:OCT(@"结案",@"Outcome")];
        [self fieldName:OCT(@"说明",@"Decision") value:field(item,@"final_note")];
        [self fieldName:OCT(@"时间",@"Closed") value:serviceDate([item objectForKey:@"closed_at"])];
    }
}
- (void)renderAccountList:(NSDictionary *)result {
    BOOL court=[route isEqual:@"court"], notices=[route isEqual:@"momentInbox"], coins=[route isEqual:@"coinHistory"];
    NSArray *items=[result objectForKey:(court || notices)?@"items":@"ledger"];
    if(![items isKindOfClass:[NSArray class]]){
        listHint(tableView,OCT(@"服务器没有返回列表",@"List unavailable"));return;
    }
    if(more && [field([entries lastObject],@"next") isEqual:@"+"])[entries removeLastObject];
    if(!more && !court && !notices){
        [self fieldName:coins?OCT(@"旧币余额",@"Balance"):OCT(@"当前信誉分",@"Reputation") value:plainValue([result objectForKey:coins?@"coin_balance":@"reputation_score"])];
        [self section:OCT(@"变动记录",@"History")];
    }
    long long last=0;
    for(id row in items){
        if(!record(row))continue;
        long long key=number([row objectForKey:@"id"]);
        if(key>0 && (!last || key<last))last=key;
        if(court) {
            if(key<=0)continue;
            NSString *title=firstText(row,@"category_label category") ?: OCT(@"案件",@"Case");
            NSString *label=[NSString stringWithFormat:@"#%lld  %@",key,title];
            [self row:label detail:field(row,@"report_reason") ?: serviceDate([row objectForKey:@"created_at"]) to:@"courtCase" data:pair(@"case_id",sidNumber([row objectForKey:@"id"]))];
        } else if(notices) {
            NSDictionary *actor=record([row objectForKey:@"actor"]);
            NSString *kind=field(row,@"kind");
            NSString *verb=[kind isEqual:@"like"]?OCT(@"赞了动态",@"liked your post"):([kind isEqual:@"reply"]?OCT(@"回复了评论",@"replied"):OCT(@"评论了动态",@"commented"));
            NSString *name=firstText(actor,@"nickname username") ?: OCT(@"用户",@"User");
            NSNumber *post=sidNumber([row objectForKey:@"moment_id"]);
            BOOL deleted=number([row objectForKey:@"moment_deleted"]) || number(post)<=0;
            long long mid=mediaID(actor,@"avatar_media_id",@"avatar_url");
            NSString *date=serviceDate([row objectForKey:@"created_at"] ?: [row objectForKey:@"time"]);
            NSString *excerpt=deleted?OCT(@"动态已删除",@"Post deleted"):(firstText(row,@"snippet moment_preview") ?: OCT(@"查看动态",@"Open post"));
            NSString *summary=date?[NSString stringWithFormat:@"%@\n%@",excerpt,date]:excerpt;
            NSDictionary *info=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"notice",[NSNumber numberWithLongLong:mid],@"_avatar",post,@"moment_id",nil];
            [self row:[NSString stringWithFormat:@"%@ · %@",name,verb] detail:summary to:deleted?nil:@"noticePost" data:info];
        } else {
            if(!plainValue([row objectForKey:@"delta"]))continue;
            NSString *reason=firstText(row,@"reason_label reason") ?: OCT(@"变动",@"Change");
            NSString *balance=firstText(row,@"balance_after after_score");
            NSString *date=serviceDate([row objectForKey:@"created_at"]) ?: @"";
            [self row:[NSString stringWithFormat:@"%+lld  %@",number([row objectForKey:@"delta"]),reason]
                detail:balance?[NSString stringWithFormat:OCT(@"%@   变动后 %@",@"%@   After %@"),date,balance]:date to:nil data:nil];
        }
    }
    offset+=[items count];
    BOOL next=NO;
    if(court)next=[result objectForKey:@"has_more"]?number([result objectForKey:@"has_more"])!=0:[items count]>=20;
    else if((notices || coins) && [items count]){
        long long cursor=serviceCursor(result,number(before),notices?last:0);
        if(cursor){[before release];before=[[NSNumber alloc] initWithLongLong:cursor];next=YES;}
    }
    if(next && [items count])[self link:OCT(@"加载更多",@"Load more") to:@"+" data:nil];
    if(![items count])listHint(tableView,more?OCT(@"已到末尾",@"End of list"):OCT(@"暂无记录",@"No records"));
}
