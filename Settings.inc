// Included in OldChat. All export reads run off the UI thread.
- (void)profileTap:(UIButton *)sender {
    if(number(detailUser)!=uid || !token || busy || mediaNavigation || photoPicker)return;
    if(sender.tag==1103){[self openContactForm:[NSNumber numberWithInt:11]];return;}
    profileImageMode=sender.tag==1102?1:2;emojiMode=3;[self openFreshAlbum];
}
- (void)renderGeneral {
    detailPage.title=OCT(@"通用",@"General");[detailRows removeAllObjects];
    detailPage.tableView.tableFooterView=nil;
    [self profileSetting:OCT(@"关闭动画",@"Disable animations") key:@"disableMotion" identifier:[NSNumber numberWithInt:1] enabled:!ocMotion];
    [self detailRow:OCT(@"管理存储空间",@"Manage storage") value:nil action:@"storage" identifier:nil];
    [self detailRow:OCT(@"导出聊天记录",@"Export chats") value:OCT(@"按会话导出本机记录为 TXT",@"Save local chats as TXT") action:@"exportList" identifier:nil];
    [detailPage.tableView reloadData];
}
- (void)backGeneral {
    if(transitioningPage)return;
    [exportTicket release];exportTicket=nil;
    [self returnToSettings];
}
- (void)generalChild:(NSString *)title {
    [self prepareSettingsChild:title];[detailRows removeAllObjects];
    detailPage.returnAction=@selector(backGeneral);
}
- (NSString *)retentionPath {
    return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"retention-%lld.plist",uid]];
}
static int cacheClass(NSString *name,long long account) {
    NSString *img=[NSString stringWithFormat:@"image-%lld-",account],*media=[NSString stringWithFormat:@"media-%lld-",account];
    BOOL image=[name hasPrefix:img];if(!image && ![name hasPrefix:media])return -1;
    NSString *rest=[name substringFromIndex:[image?img:media length]];
    NSScanner *scanner=[NSScanner scannerWithString:rest];long long mid=0;
    if(![scanner scanLongLong:&mid] || mid<=0 || ![scanner scanString:@"-" intoString:NULL])return -1;
    NSString *suffix=[rest substringFromIndex:[scanner scanLocation]];
    if(image)return ([suffix isEqual:@"orig"] || [suffix isEqual:@"thumb"])?2:-1;
    if([suffix hasPrefix:@"file-"])return 0;
    if([suffix isEqual:@"orig.wav"] || [suffix isEqual:@"orig.m4a"] || [suffix isEqual:@"orig.aac"])return 1;
    return -1;
}
- (void)scheduleCleanup {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(beginAutoCleanup) object:nil];
    [self performSelector:@selector(beginAutoCleanup) withObject:nil afterDelay:6];
}
- (void)beginAutoCleanup {
    if(uid<=0 || !token)return;
    NSDictionary *prefs=[NSDictionary dictionaryWithContentsOfFile:[self retentionPath]];
    int days=number([prefs objectForKey:@"days"]);
    if(days!=7 && days!=30)return;
    NSString *folder=[OCDataRoot() stringByAppendingPathComponent:@"Documents"];
    [NSThread detachNewThreadSelector:@selector(scanExpired:) toTarget:self withObject:[NSArray arrayWithObjects:[self serviceAccountID],folder,prefs,nil]];
}
- (void)scanExpired:(NSArray *)args {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    long long account=number([args objectAtIndex:0]);NSString *folder=[args objectAtIndex:1];
    NSDictionary *prefs=[args objectAtIndex:2];int mask=number([prefs objectForKey:@"mask"]);
    long long cutoff=(long long)[[NSDate date] timeIntervalSince1970]-86400LL*number([prefs objectForKey:@"days"]);
    NSMutableArray *expired=[NSMutableArray array];
    for(NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:NULL]){
        NSAutoreleasePool *one=[[NSAutoreleasePool alloc] init];
        int kind=cacheClass(name,account);
        if(kind>=0 && (mask&(1<<kind))){
            NSString *path=[folder stringByAppendingPathComponent:name];struct stat st;
            if(!lstat([path fileSystemRepresentation],&st) && S_ISREG(st.st_mode) && st.st_mtime<cutoff)[expired addObject:path];
        }
        [one drain];
    }
    if([expired count])[self performSelectorOnMainThread:@selector(cleanBatch:) withObject:[NSArray arrayWithObjects:args,expired,[NSNumber numberWithLongLong:cutoff],nil] waitUntilDone:NO];
    [pool drain];
}
- (void)cleanBatch:(NSArray *)job {
    NSArray *args=[job objectAtIndex:0];NSMutableArray *paths=[job objectAtIndex:1];
    if(!token || uid!=number([args objectAtIndex:0]))return;
    if(transfer || moviePlayer || avatarLoading || bitmapLoading || detailNavigation || mediaNavigation || chat || table.dragging || table.decelerating){
        [self performSelector:@selector(cleanBatch:) withObject:job afterDelay:3];return;
    }
    if(![[args objectAtIndex:2] isEqual:[NSDictionary dictionaryWithContentsOfFile:[self retentionPath]]])return;
    NSArray *keep=[NSArray arrayWithContentsOfFile:[self stickerPath]];
    for(int n=0;n<20 && [paths count];n++){
        NSString *path=[paths lastObject];struct stat st;
        if(![keep containsObject:[path lastPathComponent]] && !lstat([path fileSystemRepresentation],&st) && S_ISREG(st.st_mode) && st.st_mtime<number([job objectAtIndex:2])){
            if(unlink([path fileSystemRepresentation])==0)[self evictBitmap:path];
        }
        [paths removeLastObject];
    }
    if([paths count])[self performSelector:@selector(cleanBatch:) withObject:job afterDelay:.15];
    else [avatarAttempted removeAllObjects];
}
- (void)renderStorage {
    [detailRows removeAllObjects];
    NSDictionary *prefs=[NSDictionary dictionaryWithContentsOfFile:[self retentionPath]];
    int days=number([prefs objectForKey:@"days"]);
    [self detailRow:OCT(@"已下载文件",@"Downloads") value:OCT(@"查看原图、音视频和文件",@"Photos, audio, video and files") action:@"localDownloads" identifier:nil];
    [self detailRow:OCT(@"自动清理保留时长",@"Auto-clean cache") value:days?[NSString stringWithFormat:OCT(@"%d 天",@"%d days"),days]:OCT(@"永不",@"Never") action:@"retention" identifier:nil];
    [self detailRow:OCT(@"聊天记录",@"Chat history") value:OCT(@"清理本机历史记录",@"Clear local chat history") action:@"clearTextStorage" identifier:nil];
    [self detailRow:OCT(@"媒体缓存",@"Media cache") value:OCT(@"清理图片、语音与文件缓存",@"Clear photos, voice and files") action:@"clearMediaStorage" identifier:nil];
    [detailPage.tableView reloadData];
}
- (void)retentionPrompt {
    NSDictionary *prefs=[NSDictionary dictionaryWithContentsOfFile:[self retentionPath]];
    int days=number([prefs objectForKey:@"days"]),mask=prefs?number([prefs objectForKey:@"mask"]):7;
    UIAlertView *box=[[[UIAlertView alloc] initWithTitle:OCT(@"自动清理保留时长",@"Auto-clean cache") message:@"\n\n\n\n\n\n\n\n\n\n" delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:OCT(@"保存",@"Save"),nil] autorelease];
    box.tag=67;
    retentionControl=[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:OCT(@"7 天",@"7 days"),OCT(@"30 天",@"30 days"),OCT(@"永不",@"Never"),nil]];
    retentionControl.frame=CGRectMake(16,46,252,34);retentionControl.selectedSegmentIndex=days==7?0:(days==30?1:2);
    [box addSubview:retentionControl];
    NSMutableArray *controls=[NSMutableArray array];
    NSArray *names=[NSArray arrayWithObjects:OCT(@"文件缓存",@"Files"),OCT(@"语音缓存",@"Voice"),OCT(@"图片缓存",@"Images"),nil];
    for(int i=0;i<3;i++){
        UILabel *title=label(CGRectMake(20,87+36*i,144,30),15);title.text=[names objectAtIndex:i];title.textColor=[UIColor whiteColor];[box addSubview:title];
        UISwitch *sw=[[[UISwitch alloc] initWithFrame:CGRectZero] autorelease];sw.center=CGPointMake(218,102+36*i);sw.on=(mask&(1<<i))!=0;
        [box addSubview:sw];[controls addObject:sw];
    }
    retentionSwitches=[controls copy];[box show];
}
- (void)finishRetention:(BOOL)save {
    if(save && [detailPage.title isEqual:OCT(@"管理存储空间",@"Manage storage")]){
        NSInteger choice=retentionControl.selectedSegmentIndex;int mask=0;
        for(int i=0;i<3;i++)if([(UISwitch *)[retentionSwitches objectAtIndex:i] isOn])mask|=1<<i;
        int days=!mask?0:(choice==0?7:choice==1?30:0);
        if(saveCache([NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:days],@"days",[NSNumber numberWithInt:mask],@"mask",nil],[self retentionPath])){
            [self renderStorage];[self scheduleCleanup];
        }else [self notify:OCT(@"设置保存失败",@"Cannot save settings") message:nil];
    }
    [retentionControl release];retentionControl=nil;[retentionSwitches release];retentionSwitches=nil;
}
- (BOOL)chooseSetting:(NSString *)action identifier:(NSNumber *)identifier {
    if([action isEqual:@"editBio"] && number(detailUser)==uid)[self openContactForm:[NSNumber numberWithInt:12]];
    else if([action isEqual:@"general"]){[self prepareSettingsChild:OCT(@"通用",@"General")];[self renderGeneral];[self pushDetailChild];}
    else if([action isEqual:@"storage"]){[self generalChild:OCT(@"管理存储空间",@"Manage storage")];[self renderStorage];[self pushDetailChild];}
    else if([action isEqual:@"retention"])[self retentionPrompt];
    else if([action isEqual:@"language"]){
        UIActionSheet *sheet=[[[UIActionSheet alloc] initWithTitle:@"语言 / Language" delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") destructiveButtonTitle:nil otherButtonTitles:@"简体中文",@"English",nil] autorelease];
        sheet.tag=67;[self showDismissibleChatSheet:sheet];
    }else if([action isEqual:@"exportList"]){
        if(exporting)return YES;
        [self generalChild:OCT(@"导出聊天记录",@"Export chats")];[detailPage.tableView reloadData];[self pushDetailChild];[self exportChats:nil];
    }else if([action isEqual:@"exportChat"] && number(identifier)>0)[self exportChats:identifier];
    else return NO;
    return YES;
}

- (void)confirmExportAll {
    if(exporting)return;
    UIAlertView *alert=[[[UIAlertView alloc] initWithTitle:OCT(@"导出全部本地聊天记录",@"Export all local chats") message:OCT(@"生成本账号的明文 TXT，不包含附件原件。请妥善保管。",@"Creates a plain text file for this account without attachments. Keep it private.") delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:OCT(@"导出",@"Export"),nil] autorelease];
    alert.tag=68;[alert show];
}
static BOOL writeUTF8(FILE *out,NSString *value){
    NSData *data=[value dataUsingEncoding:NSUTF8StringEncoding];return data && fwrite([data bytes],1,[data length],out)==[data length];
}
static NSString *transcriptLine(NSDictionary *part){
    if(!field(part,@"quoted"))return field(part,@"body");
    return [NSString stringWithFormat:@"「%@ · %@」 %@",field(part,@"author"),field(part,@"quoted"),field(part,@"body")];
}
static NSString *exportVisibleLine(NSDictionary *row,NSDictionary *people,NSDateFormatter *fmt,NSSet *removed,long long cid) {
    long long when=number([row objectForKey:@"created_at"] ?: [row objectForKey:@"timestamp"]);
    if(when>100000000000LL)when/=1000;
    NSString *date=when>0?[fmt stringFromDate:[NSDate dateWithTimeIntervalSince1970:(uint32_t)when]]:@"—";
    id sender=messageSender(row);
    NSString *name=field(row,@"sender_name") ?: field(record([row objectForKey:@"sender"]),@"nickname") ?: (sender?field(record([people objectForKey:[sender description]]),@"nickname"):nil);
    NSString *content=nil;
    if(number([row objectForKey:@"deleted"]))content=OCT(@"[已删除]",@"[Deleted]");
    else if(isRecalled(row))content=OCT(@"[已撤回]",@"[Recalled]");
    else if(isImage(row))content=OCT(@"[图片]",@"[Photo]");
    else if(number([row objectForKey:@"type"])==3)content=OCT(@"[语音]",@"[Voice]");
    else if(isFileMessage(row))content=[NSString stringWithFormat:OCT(@"[文件] %@",@"[File] %@"),attachmentName(row)];
    else if(movieExtension(row))content=OCT(@"[视频]",@"[Video]");
    else {
        NSString *raw=field(row,@"body") ?: field(row,@"text");
        long long type=number([row objectForKey:@"type"]);
        if(type==1 && [raw hasPrefix:@"[[OC_FWD_V1]]"]){
            cJSON *bundle=cJSON_Parse([[raw substringFromIndex:[@"[[OC_FWD_V1]]" length]] UTF8String]);
            NSMutableString *lines=[NSMutableString stringWithString:OCT(@"[聊天记录]",@"[Chat history]")];
            cJSON *items=cJSON_GetObjectItemCaseSensitive(bundle,"items"),*item;
            if(!cJSON_IsArray(items))items=cJSON_GetObjectItemCaseSensitive(bundle,"messages");
            if(cJSON_IsArray(items))cJSON_ArrayForEach(item,items){
                cJSON *obj=cJSON_GetObjectItemCaseSensitive(item,"body");
                NSDictionary *part=transcriptPart(jsonLabel(item,"body") ?: jsonLabel(item,"text"),jsonLabel(item,"type") ?: [NSString stringWithFormat:@"%lld",jsonInteger(item,"type")],cJSON_IsObject(obj)?obj:NULL);
                [lines appendFormat:@"\\r\\n%@ · %@",jsonLabel(item,"sender") ?: OCT(@"成员",@"Member"),transcriptLine(part)];
            }
            cJSON_Delete(bundle);content=lines;
        }else if(raw && (type==1 || type==7 || type==8 || type==5)){
            NSDictionary *part=transcriptPart(raw,[NSString stringWithFormat:@"%lld",type],NULL);
            if([removed count] && [part objectForKey:@"quoted"] && [removed containsObject:sidNumber([messageQuote(row,cid) objectForKey:@"seq"])]){
                NSMutableDictionary *masked=[NSMutableDictionary dictionaryWithDictionary:part];
                [masked setObject:OCT(@"原消息已删除",@"Original message deleted") forKey:@"quoted"];
                part=masked;
            }
            content=transcriptLine(part);
        }
    }
    if(!content)content=bodyText(row);
    return [NSString stringWithFormat:@"[%@] %@ (%@)\r\n%@\r\n\r\n",date,name ?: @"—",sender ?: @"—",content ?: @""];
}
- (void)exportChats:(NSNumber *)cid {
    if(exporting || !token || ![detailPage.title isEqual:OCT(@"导出聊天记录",@"Export chats")])return;
    exporting=YES;
    [exportTicket release];exportTicket=[[NSNumber alloc] initWithLongLong:uid];
    if(!cid)listPending(detailPage.tableView);else [spinner startAnimating];
    [NSThread detachNewThreadSelector:@selector(exportWorker:) toTarget:self withObject:[NSArray arrayWithObjects:exportTicket,[self historyDBPath],[self dialogsPath],[self profilesPath],cid ?: [NSNumber numberWithInt:-1],nil]];
}
- (void)exportWorker:(NSArray *)args {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSNumber *account=[args objectAtIndex:0];NSString *dbPath=[args objectAtIndex:1], *dir=[dbPath stringByDeletingLastPathComponent];
    long long target=number([args objectAtIndex:4]);
    NSMutableDictionary *counts=[NSMutableDictionary dictionary],*names=[NSMutableDictionary dictionary],*legacy=[NSMutableDictionary dictionary];
    NSFileManager *fm=[NSFileManager defaultManager];sqlite3 *db=NULL;sqlite3_stmt *stmt=NULL;
    FILE *out=NULL;NSString *temp=nil,*saved=nil;BOOL ok=YES;long long total=0;
    BOOL hasRemoved=NO;
    @try {
        for(NSDictionary *dialog in [NSArray arrayWithContentsOfFile:[args objectAtIndex:2]]){
            NSNumber *cid=sidNumber([dialog objectForKey:@"chat_id"]);NSString *title=field(dialog,@"title") ?: groupName(dialog);
            if(title)[names setObject:title forKey:cid];
        }
        if([fm fileExistsAtPath:dbPath]){
            if(sqlite3_open([dbPath fileSystemRepresentation],&db)!=SQLITE_OK || sqlite3_busy_timeout(db,3000)!=SQLITE_OK || sqlite3_exec(db,"BEGIN",NULL,NULL,NULL)!=SQLITE_OK)ok=NO;
            if(ok && sqlite3_prepare_v2(db,"SELECT 1 FROM sqlite_master WHERE type='table' AND name='local_removed'",-1,&stmt,NULL)==SQLITE_OK){
                int probe=sqlite3_step(stmt);
                ok=(probe==SQLITE_ROW || probe==SQLITE_DONE);
                hasRemoved=probe==SQLITE_ROW;sqlite3_finalize(stmt);stmt=NULL;
            }else ok=NO;
            const char *countSQL=hasRemoved?"SELECT m.chat_id,sum(CASE WHEN r.seq IS NULL THEN 1 ELSE 0 END) FROM messages m LEFT JOIN local_removed r ON m.chat_id=r.chat_id AND m.seq=r.seq GROUP BY m.chat_id":"SELECT chat_id,count(*) FROM messages GROUP BY chat_id";
            if(ok && sqlite3_prepare_v2(db,countSQL,-1,&stmt,NULL)!=SQLITE_OK)ok=NO;
            if(ok){
                int rc;
                while((rc=sqlite3_step(stmt))==SQLITE_ROW)[counts setObject:[NSNumber numberWithLongLong:sqlite3_column_int64(stmt,1)] forKey:[NSNumber numberWithLongLong:sqlite3_column_int64(stmt,0)]];
                ok=rc==SQLITE_DONE;sqlite3_finalize(stmt);stmt=NULL;
            }
        }
        NSString *prefix=[NSString stringWithFormat:@"history-%@-",account];
        for(NSString *file in [fm contentsOfDirectoryAtPath:dir error:NULL]){
            if(![file hasPrefix:prefix] || ![file hasSuffix:@".plist"])continue;
            NSNumber *cid=sidNumber([[file substringFromIndex:[prefix length]] stringByDeletingPathExtension]);
            if(number(cid)<=0 || [counts objectForKey:cid])continue;
            NSAutoreleasePool *one=[[NSAutoreleasePool alloc] init];
            NSString *path=[dir stringByAppendingPathComponent:file];NSUInteger count=[[NSArray arrayWithContentsOfFile:path] count];
            if(count){[counts setObject:[NSNumber numberWithUnsignedInteger:count] forKey:cid];[legacy setObject:path forKey:cid];}
            [one drain];
        }
        // Retain zero counts through the legacy scan so a stale plist cannot resurrect a cleared chat.
        for(NSNumber *key in [counts allKeys])if(!number([counts objectForKey:key]))[counts removeObjectForKey:key];
        if(target>=0 && ok){
            NSString *folder=[[[dir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Documents/Exports"] stringByAppendingPathComponent:[account description]];
            [fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];chmod([folder fileSystemRepresentation],0700);
            NSDateFormatter *fmt=[[[NSDateFormatter alloc] init] autorelease];[fmt setDateFormat:@"yyyyMMdd-HHmmss"];
            NSString *filename=[NSString stringWithFormat:@"%@-%@-%u.txt",target?[NSString stringWithFormat:@"chat-%lld",target]:@"all",[fmt stringFromDate:[NSDate date]],arc4random()%10000];
            saved=[folder stringByAppendingPathComponent:filename];temp=[saved stringByAppendingString:@".part"];
            out=fopen([temp fileSystemRepresentation],"wb");ok=out!=NULL;
            if(out){chmod([temp fileSystemRepresentation],0600);ok=writeUTF8(out,@"\uFEFF");}
            [fmt setDateFormat:@"yyyy-MM-dd HH:mm:ss"];
            NSDictionary *people=[NSDictionary dictionaryWithContentsOfFile:[args objectAtIndex:3]];
            for(NSNumber *cid in [[counts allKeys] sortedArrayUsingSelector:@selector(compare:)]){
                if(!ok || (target && number(cid)!=target))continue;
                ok=writeUTF8(out,[NSString stringWithFormat:@"===== %@ (#%@) =====\r\n",[names objectForKey:cid] ?: OCT(@"会话",@"Conversation"),cid]);
                if(!ok)break;
                if([legacy objectForKey:cid]){
                    NSArray *items=[NSArray arrayWithContentsOfFile:[legacy objectForKey:cid]];
                    for(NSDictionary *row in items){if(!(ok=writeUTF8(out,exportVisibleLine(row,people,fmt,nil,number(cid)))))break;total++;}
                }else{
                    NSMutableSet *removed=[NSMutableSet set];
                    if(hasRemoved){
                        if(sqlite3_prepare_v2(db,"SELECT seq FROM local_removed WHERE chat_id=?",-1,&stmt,NULL)!=SQLITE_OK){ok=NO;break;}
                        sqlite3_bind_int64(stmt,1,number(cid));int probeRC;
                        while((probeRC=sqlite3_step(stmt))==SQLITE_ROW)[removed addObject:[NSNumber numberWithLongLong:sqlite3_column_int64(stmt,0)]];
                        sqlite3_finalize(stmt);stmt=NULL;
                        if(probeRC!=SQLITE_DONE){ok=NO;break;}
                    }
                    if(sqlite3_prepare_v2(db,hasRemoved?"SELECT payload FROM messages m WHERE chat_id=? AND NOT EXISTS (SELECT 1 FROM local_removed r WHERE r.chat_id=m.chat_id AND r.seq=m.seq) ORDER BY seq":"SELECT payload FROM messages WHERE chat_id=? ORDER BY seq",-1,&stmt,NULL)!=SQLITE_OK){ok=NO;break;}
                    sqlite3_bind_int64(stmt,1,number(cid));int rc;
                    while((rc=sqlite3_step(stmt))==SQLITE_ROW){
                        NSAutoreleasePool *one=[[NSAutoreleasePool alloc] init];
                        NSData *data=[NSData dataWithBytes:sqlite3_column_blob(stmt,0) length:sqlite3_column_bytes(stmt,0)];
                        NSDictionary *row=record([NSPropertyListSerialization propertyListFromData:data mutabilityOption:NSPropertyListImmutable format:NULL errorDescription:NULL]);
                        ok=row && writeUTF8(out,exportVisibleLine(row,people,fmt,removed,number(cid)));[one drain];if(!ok)break;total++;
                    }
                    sqlite3_finalize(stmt);stmt=NULL;if(rc!=SQLITE_DONE)ok=NO;
                }
            }
        }
    }@catch(NSException *e){ok=NO;}
    if(stmt)sqlite3_finalize(stmt);
    if(db){sqlite3_exec(db,"ROLLBACK",NULL,NULL,NULL);sqlite3_close(db);}
    if(out && fclose(out)!=0)ok=NO;
    if(target>=0){
        if(!total || !ok || ![fm moveItemAtPath:temp toPath:saved error:NULL]){if(temp)unlink([temp fileSystemRepresentation]);ok=NO;saved=nil;}
    }
    [self performSelectorOnMainThread:@selector(exportReady:) withObject:[NSArray arrayWithObjects:account,counts,names,[NSNumber numberWithBool:ok],saved ?: @"",[NSNumber numberWithLongLong:total],nil] waitUntilDone:YES];
    [pool drain];
}
- (void)exportReady:(NSArray *)result {
    if(!busy)[spinner stopAnimating];exporting=NO;
    if(exportTicket!=[result objectAtIndex:0] || number(exportTicket)!=uid || ![detailPage.title isEqual:OCT(@"导出聊天记录",@"Export chats")])return;
    listHint(detailPage.tableView,nil);
    if(!number([result objectAtIndex:3])){[self notify:OCT(@"读取或导出失败",@"Read or export failed") message:OCT(@"请检查可用空间并重试",@"Check free space and retry")];return;}
    NSString *file=[result objectAtIndex:4];
    if([file length]){
        [self notify:[NSString stringWithFormat:OCT(@"已导出 %@ 条消息",@"Exported %@ messages"),[result objectAtIndex:5]] message:[NSString stringWithFormat:@"Documents/Exports/%lld/%@",uid,[file lastPathComponent]]];return;
    }
    NSDictionary *counts=[result objectAtIndex:1],*names=[result objectAtIndex:2];
    [detailRows removeAllObjects];
    for(NSNumber *cid in [[counts allKeys] sortedArrayUsingSelector:@selector(compare:)]){
        [self detailRow:[names objectForKey:cid] ?: [NSString stringWithFormat:OCT(@"会话 %@",@"Chat %@"),cid] value:[NSString stringWithFormat:OCT(@"已缓存 %@ 条消息",@"%@ cached messages"),[counts objectForKey:cid]] action:@"exportChat" identifier:cid];
    }
    if([counts count]){
        UIView *footer=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,110)] autorelease];
        UISegmentedControl *all=[self profileButton:OCT(@"导出全部本地聊天记录",@"Export all local chats") tint:[UIColor colorWithWhite:.95 alpha:1] text:[UIColor darkGrayColor] action:@selector(confirmExportAll)];
        all.frame=CGRectMake(13,8,294,42);[footer addSubview:all];
        UILabel *note=label(CGRectMake(12,53,296,45),13);note.numberOfLines=2;note.textColor=[UIColor darkGrayColor];note.textAlignment=UITextAlignmentCenter;
        note.text=OCT(@"点按会话导出明文 TXT，仅含本机记录。\n请妥善保管导出文件。",@"Tap a chat to export local text only.\nKeep the TXT file private.");[footer addSubview:note];
        detailPage.tableView.tableFooterView=centeredPanel(footer);
    }else listHint(detailPage.tableView,OCT(@"暂无本地聊天记录",@"No local history"));
    [detailPage.tableView reloadData];
}
