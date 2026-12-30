- (NSDictionary *)uploadDraft:(NSString *)method params:(NSDictionary *)params ticket:(NSString *)ticket {
    NSMutableArray *media=[NSMutableArray array];
    BOOL reporting=[method isEqual:@"local.groupReport"];
    NSMutableArray *refs=reporting?nil:[NSMutableArray array];
    if([[params objectForKey:@"photos"] count]>9)[NSException raise:@"OldChat" format:@"%@",OCT(@"最多选择九张图片",@"Choose up to nine images")];
    for(NSDictionary *photo in [params objectForKey:@"photos"]) {
        NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
        @try {
            NSString *ref=nil;
            NSNumber *mid=[self uploadPhotoMedia:photo ticket:ticket reference:reporting?NULL:&ref];
            [media addObject:mid];
            if(!reporting)[refs addObject:ref];
        } @catch(NSException *error) { @throw uploadFailure(error,pool); }
        [pool drain];
    }
    NSDictionary *out=draftPayload(params,media,refs,reporting);
    if(!out)[NSException raise:@"OldChat" format:@"%@",OCT(@"配图数据不完整，未提交",@"Incomplete media. Nothing was posted.")];
    if(reporting)return [wire call:@"report.submit" params:out token:ticket];
    NSDictionary *response=[wire call:@"moments.create" params:out token:ticket];
    NSDictionary *created=momentEntity(record([response objectForKey:@"moment"]) ?: response,NO);
    if(!created)[NSException raise:@"OldChat" format:OCT(@"服务器未确认动态编号。请先刷新个人朋友圈核对，避免重复发布。",@"No post ID. Refresh your posts before trying again.")];
    NSArray *confirmed=momentPictures(created);
    for(id mid in media)if(![confirmed containsObject:momentNumber(mid)])
        [NSException raise:@"OldChat" format:OCT(@"服务器未确认全部配图。请刷新个人朋友圈核对，避免重复发布。",@"Missing photo confirmation. Refresh your posts before retrying.")];
    return pair(@"moment",created);
}
