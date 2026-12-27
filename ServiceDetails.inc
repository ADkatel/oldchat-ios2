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
