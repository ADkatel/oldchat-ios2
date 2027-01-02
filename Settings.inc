// Included in OldChat. All export reads run off the UI thread.
// Release tags are parsed as numeric core + dot-separated prerelease ids.
// Invalid tags are ignored by the update check; cached prices are not quotes.
#include "OCSettingsAudit.h"
static NSString *ocDisplayVersion(void) {
    NSBundle *bundle=[NSBundle mainBundle];
    return [bundle objectForInfoDictionaryKey:@"OCDisplayVersion"] ?:
        [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?";
}
// Update check request/read state. Only one check runs at a time.
static NSUInteger ocUpdateSerial=0;
static NSUInteger ocUpdateUID=0;
static UIViewController *ocUpdatePage=nil;
static NSURLConnection *ocUpdateConnection=nil;
static NSMutableData *ocUpdateFetchData=nil;
static BOOL ocUpdateFetchDone=NO,ocUpdateFetchFailed=NO,ocUpdateFetchOverLimit=NO;
static NSInteger ocUpdateFetchStatus=0;
static NSUInteger ocUpdateFetchLimit=0;
// Diagnostic export request state and last explicitly saved path.
static NSUInteger ocDiagnosticSerial=0;
static NSUInteger ocDiagnosticUID=0;
static UIViewController *ocDiagnosticPage=nil;
static NSString *ocLastDiagnosticPath=nil;
static NSUInteger ocLastDiagnosticUID=0;
- (void)copyTextToClipboard:(NSString *)value {
    if(![value length])return;
    Class pasteboard=NSClassFromString(@"UIPasteboard");
    id board=pasteboard?[pasteboard performSelector:@selector(generalPasteboard)]:nil;
    if([board respondsToSelector:@selector(setString:)]) [board performSelector:@selector(setString:) withObject:value];
    [localClipboard release]; localClipboard=[value copy];
}
- (void)openProjectHome {
    NSString *urlString=@"https://github.com/ADkatel/oldchat-ios2";
    [self copyTextToClipboard:urlString];
    if(![[UIApplication sharedApplication] openURL:[NSURL URLWithString:urlString]])
        [self notify:OCT(@"无法打开浏览器",@"Cannot open browser") message:[NSString stringWithFormat:OCT(@"地址已复制：%@",@"Address copied: %@"),urlString]];
}
- (void)renderAbout {
    detailPage.title=OCT(@"关于旧聊",@"About OldChat");
    [detailRows removeAllObjects];
    detailPage.tableView.tableFooterView=nil;
    NSString *version=ocDisplayVersion();
    [self detailRow:OCT(@"版本",@"Version") value:version action:nil identifier:nil];
    [self detailRow:OCT(@"项目主页",@"Project home") value:@"github.com/ADkatel/oldchat-ios2" action:@"openGitHub" identifier:nil];
    [self detailRow:OCT(@"检查更新",@"Check for updates")
              value:updateChecking?OCT(@"正在检查…",@"Checking…"):OCT(@"仅提示新版本，不下载安装",@"Notifies only; no download/install")
             action:updateChecking?nil:@"checkUpdate" identifier:nil];
    [self detailRow:OCT(@"导出诊断日志",@"Export diagnostic logs")
              value:exportingLogs?OCT(@"正在导出…",@"Exporting…"):OCT(@"保存到 Documents/Logs",@"Saved to Documents/Logs")
             action:exportingLogs?nil:@"exportLogs" identifier:nil];
    if([ocLastDiagnosticPath length] && ocLastDiagnosticUID==uid)
        [self detailRow:OCT(@"复制最近导出的日志路径",@"Copy last diagnostic path")
                  value:ocLastDiagnosticPath action:@"copyDiagnosticPath" identifier:nil];
    [self detailRow:OCT(@"开源许可",@"Open-source licenses") value:@"MIT / Monocypher / cJSON / Lua" action:nil identifier:nil];
    CGFloat width=[self detailWidth];
    CGFloat span=MAX(120,OCContentMeasure(width,24,OCReadingWidth));
    OCHintPanel *footer=[[[OCHintPanel alloc] initWithFrame:CGRectMake(0,0,width,140)] autorelease];
    footer.tag=2911;
    footer.autoresizingMask=UIViewAutoresizingFlexibleWidth;
    UILabel *note=label(CGRectMake(0,0,span,110),13);
    note.tag=2912;
    note.numberOfLines=0;
    note.textColor=[UIColor darkGrayColor];
    note.textAlignment=UITextAlignmentCenter;
    note.text=OCT(@"旧聊 iOS2 客户端以 MIT 许可证发布。\n第三方组件：Monocypher（BSD-2-Clause / CC0）、cJSON（MIT）、Lua 5.4（MIT）。完整声明见项目仓库 LICENSE 与 vendor 目录。\n本客户端为社区非官方移植，不代表旧聊官网或旧聊社区。",
                  @"OldChat iOS2 client is released under the MIT License.\nThird-party components: Monocypher (BSD-2-Clause / CC0), cJSON (MIT), Lua 5.4 (MIT). Full notices are in the repository LICENSE and vendor directory.\nThis is an unofficial community port, not affiliated with the official OldChat site or community.");
    CGSize size=[note.text sizeWithFont:note.font constrainedToSize:CGSizeMake(span,400) lineBreakMode:UILineBreakModeWordWrap];
    footer.frame=CGRectMake(0,0,width,MAX(52,ceil(size.height)+24));
    [footer addSubview:note];
    [footer layoutIfNeeded];
    detailPage.tableView.tableFooterView=footer;
    [detailPage.tableView reloadData];
}
- (void)checkForUpdates {
    if(updateChecking)return;
    ++ocUpdateSerial;
    ocUpdateUID=uid;
    [ocUpdatePage release];ocUpdatePage=[detailPage retain];
    updateChecking=YES;
    if([detailPage.title isEqual:OCT(@"关于旧聊",@"About OldChat")])[self renderAbout];
    NSString *current=[[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
    NSArray *args=[NSArray arrayWithObjects:current,[NSNumber numberWithUnsignedInteger:ocUpdateSerial],nil];
    [NSThread detachNewThreadSelector:@selector(checkUpdateWorker:) toTarget:self withObject:args];
}
static void ocUpdateConnectionResponse(NSURLConnection *connection,NSURLResponse *response) {
    ocUpdateFetchStatus=([response isKindOfClass:[NSHTTPURLResponse class]])?
        (NSInteger)[(NSHTTPURLResponse *)response statusCode]:0;
    if(ocUpdateFetchStatus!=200){
        ocUpdateFetchFailed=YES;
        ocUpdateFetchDone=YES;
        [connection cancel];
    }
}
static void ocUpdateConnectionData(NSData *data) {
    if(ocUpdateFetchDone)return;
    if([ocUpdateFetchData length]+[data length]>ocUpdateFetchLimit){
        ocUpdateFetchOverLimit=YES;
        ocUpdateFetchDone=YES;
        [ocUpdateConnection cancel];
        return;
    }
    [ocUpdateFetchData appendData:data];
}
static void ocUpdateConnectionFailed(void) {
    if(!ocUpdateFetchDone){ocUpdateFetchFailed=YES;ocUpdateFetchDone=YES;}
}
static void ocUpdateConnectionFinished(void) {
    ocUpdateFetchDone=YES;
}
- (void)checkUpdateWorker:(NSArray *)args {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    NSString *current=[args objectAtIndex:0];
    NSNumber *requestID=[args objectAtIndex:1];
    [result setObject:current forKey:@"current"];
    [result setObject:requestID forKey:@"request"];
    @try {
        long long currentParts[4];NSArray *currentPre=nil;
        if(!ocClientVersionParse(current,currentParts,&currentPre)){
            [result setObject:@"error" forKey:@"status"];
            [result setObject:@"invalid-current" forKey:@"detail"];
        }else{
        NSURL *url=[NSURL URLWithString:@"https://api.github.com/repos/ADkatel/oldchat-ios2/releases/latest"];
        NSMutableURLRequest *httpRequest=[NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:8];
        [httpRequest setValue:@"OldChat-iOS2" forHTTPHeaderField:@"User-Agent"];
        [httpRequest setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
        [ocUpdateFetchData release];ocUpdateFetchData=[[NSMutableData alloc] init];
        ocUpdateFetchDone=NO;ocUpdateFetchFailed=NO;ocUpdateFetchOverLimit=NO;
        ocUpdateFetchStatus=0;ocUpdateFetchLimit=512*1024;
        NSURLConnection *connection=[[NSURLConnection alloc] initWithRequest:httpRequest delegate:self startImmediately:NO];
        ocUpdateConnection=connection;
        [connection scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
        [connection start];
        NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:8];
        while(!ocUpdateFetchDone && [deadline timeIntervalSinceNow]>0){
            NSAutoreleasePool *inner=[[NSAutoreleasePool alloc] init];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
            [inner drain];
        }
        if(!ocUpdateFetchDone){
            ocUpdateFetchFailed=YES;
            [connection cancel];
        }
        if(ocUpdateConnection==connection)ocUpdateConnection=nil;
        [connection release];
        if(ocUpdateFetchOverLimit){
            [result setObject:@"incomplete" forKey:@"status"];
            [result setObject:@"size" forKey:@"detail"];
        }else if(ocUpdateFetchFailed || ocUpdateFetchStatus!=200 || !ocUpdateFetchData ||
                 [ocUpdateFetchData length]==0){
            [result setObject:@"error" forKey:@"status"];
        }else{
            cJSON *root=cJSON_ParseWithLength([ocUpdateFetchData bytes],[ocUpdateFetchData length]);
            // An invalid or non-stable response must never report an available update.
            BOOL published=cJSON_IsObject(root) &&
                cJSON_IsFalse(cJSON_GetObjectItemCaseSensitive(root,"draft")) &&
                cJSON_IsFalse(cJSON_GetObjectItemCaseSensitive(root,"prerelease"));
            NSString *tag=published?jsonLabel(root,"tag_name"):nil;
            BOOL valid=NO;
            int order=ocStableReleaseTag(tag)?ocClientCompareVersion(tag,current,&valid):0;
            if(valid){
                [result setObject:tag forKey:@"latest"];
                [result setObject:(order>0?@"update":@"current") forKey:@"status"];
                if(order>0)[result setObject:@"https://github.com/ADkatel/oldchat-ios2/releases/latest" forKey:@"url"];
            }else{
                [result setObject:@"error" forKey:@"status"];
            }
            if(root)cJSON_Delete(root);
        }
        [ocUpdateFetchData release];ocUpdateFetchData=nil;
        }
    }@catch(NSException *exception){
        [result setObject:@"error" forKey:@"status"];
    }
    [self performSelectorOnMainThread:@selector(updateCheckFinished:) withObject:result waitUntilDone:NO];
    [pool drain];
}
- (void)updateCheckFinished:(NSDictionary *)result {
    NSUInteger request=number([result objectForKey:@"request"]);
    if(request!=ocUpdateSerial)return;
    updateChecking=NO;
    BOOL sameAccount=(uid==ocUpdateUID);
    BOOL samePage=sameAccount && detailNavigation && detailNavigation.topViewController==ocUpdatePage;
    BOOL onAbout=detailNavigation && [detailPage.title isEqual:OCT(@"关于旧聊",@"About OldChat")];
    [ocUpdatePage release];ocUpdatePage=nil;
    if(onAbout)[self renderAbout];
    if(!samePage)return;
    NSString *checkStatus=field(result,@"status");
    if([checkStatus isEqual:@"error"]){
        [self notify:OCT(@"检查更新失败",@"Update check failed") message:OCT(@"无法连接 GitHub 或响应格式异常，请稍后重试。",@"Could not reach GitHub or the response was invalid. Try again later.")];
        return;
    }
    if([checkStatus isEqual:@"incomplete"]){
        NSString *why=OCT(@"响应超过 512 KiB，已中止读取。",@"The response exceeded 512 KiB and reading was stopped.");
        [self notify:OCT(@"检查结果不完整",@"Update check incomplete")
               message:[NSString stringWithFormat:OCT(@"%@ 无法确认当前版本是否最新，请前往 GitHub 发布页查看。",@"%@ Could not confirm whether this is the latest version. See the GitHub release page."),why]];
        return;
    }
    NSString *current=ocDisplayVersion();
    NSString *latest=field(result,@"latest") ?: current;
    if([checkStatus isEqual:@"update"]){
        NSString *url=field(result,@"url");
        [self notify:[NSString stringWithFormat:OCT(@"发现新版本 %@",@"New version %@"),latest]
               message:[NSString stringWithFormat:OCT(@"当前版本 %@。\n请前往 GitHub 发布页查看；旧聊不会自动下载或安装更新。%@",@"Current version %@.\nSee the GitHub release page; OldChat will not download or install updates automatically.%@"),current,url?[NSString stringWithFormat:@"\n%@",url]:@""]];
    }else{
        [self notify:OCT(@"已是最新版本",@"You're up to date") message:[NSString stringWithFormat:OCT(@"当前版本 %@。",@"Current version %@."),current]];
    }
}
- (void)exportDiagnosticLogs {
    if(exportingLogs)return;
    ++ocDiagnosticSerial;
    ocDiagnosticUID=uid;
    [ocDiagnosticPage release];ocDiagnosticPage=[detailPage retain];
    exportingLogs=YES;
    if([detailPage.title isEqual:OCT(@"关于旧聊",@"About OldChat")])[self renderAbout];
    UIDevice *device=[UIDevice currentDevice];
    CGSize size=screen.bounds.size;
    NSString *model=[device model] ?: @"";
    NSString *system=[device systemVersion] ?: @"";
    NSArray *args=[NSArray arrayWithObjects:OCDataRoot(),cacheRoot ?: @"",
        ocDisplayVersion(),
        model,system,
        [NSString stringWithFormat:@"%.0fx%.0f",size.width,size.height],
        [NSNumber numberWithUnsignedInteger:ocDiagnosticSerial],nil];
    [NSThread detachNewThreadSelector:@selector(exportDiagnosticsWorker:) toTarget:self withObject:args];
}
- (void)exportDiagnosticsWorker:(NSArray *)args {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSString *root=[args objectAtIndex:0],*library=[args objectAtIndex:1];
    NSMutableString *report=[NSMutableString string];
    NSDateFormatter *fmt=[[[NSDateFormatter alloc] init] autorelease];
    [fmt setDateFormat:@"yyyy-MM-dd HH:mm:ss"];
    [report appendFormat:@"OldChat iOS2 diagnostic logs\nVersion: %@\nDevice: %@\nSystem: %@\nScreen: %@\nTier: %u\nGenerated: %@\n\n",
        [args objectAtIndex:2],[args objectAtIndex:3],[args objectAtIndex:4],[args objectAtIndex:5],devicePolicy.tier,[fmt stringFromDate:[NSDate date]]];
    NSArray *names=[NSArray arrayWithObjects:@"device-policy.txt",@"startup-state.txt",@"navigation-timing.txt",@"scroll-timing.txt",@"list-timing.txt",
        @"emoji-probe.txt",@"session-health.txt",@"session-save.txt",@"audio-health.txt",@"sync-health.txt",@"presence-health.txt",@"mini-health.txt",
        @"moments-health.txt",@"member-count.txt",@"pad-detail.txt",@"pad-coins.txt",@"pad-viewer.txt",@"pad-photo.txt",@"tablet-layout.txt",
        @"draft-picker.txt",@"sheet-touch.txt",@"exception.txt",nil];
    NSFileManager *fm=[NSFileManager defaultManager];
    NSUInteger remaining=512*1024;
    for(NSString *name in names){
        if(!remaining)break;
        NSString *path=[root stringByAppendingPathComponent:[NSString stringWithFormat:@"tmp/%@",name]];
        if(![fm fileExistsAtPath:path] && [library length])
            path=[library stringByAppendingPathComponent:name];
        if(![fm fileExistsAtPath:path])continue;
        NSUInteger cap=MIN((NSUInteger)131072,remaining);
        BOOL truncated=NO;
        NSData *data=ocDiagnosticReadCapped(path,cap,&truncated);
        if(!data)continue;
        remaining-=MIN(remaining,[data length]);
        NSString *content=nil;
        if([name isEqual:@"exception.txt"]){
            content=ocSanitizedExceptionText(data);
            truncated=NO;
        }else{
            content=[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
        }
        if(!content)continue;
        [report appendFormat:@"\n===== %@ =====\n%@%@\n",name,content,truncated?@"\n[truncated]\n":@""];
    }
    NSString *folder=[root stringByAppendingPathComponent:@"Documents/Logs"];
    if(![fm fileExistsAtPath:folder])[fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    chmod([folder fileSystemRepresentation],0700);
    NSDateFormatter *stamp=[[[NSDateFormatter alloc] init] autorelease];
    [stamp setDateFormat:@"yyyyMMdd-HHmmss"];
    NSString *filename=[NSString stringWithFormat:@"diagnostics-%@-%@.txt",[args objectAtIndex:2],[stamp stringFromDate:[NSDate date]]];
    NSString *path=[folder stringByAppendingPathComponent:filename];
    BOOL ok=[report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    if(ok)chmod([path fileSystemRepresentation],0600);
    NSArray *result=[NSArray arrayWithObjects:[NSNumber numberWithBool:ok],filename,[args objectAtIndex:6],nil];
    [self performSelectorOnMainThread:@selector(exportDiagnosticsFinished:) withObject:result waitUntilDone:NO];
    [pool drain];
}
- (void)exportDiagnosticsFinished:(NSArray *)result {
    NSUInteger request=number([result objectAtIndex:2]);
    if(request!=ocDiagnosticSerial)return;
    exportingLogs=NO;
    BOOL ok=[[result objectAtIndex:0] boolValue];
    BOOL sameAccount=(uid==ocDiagnosticUID);
    BOOL samePage=sameAccount && detailNavigation && detailNavigation.topViewController==ocDiagnosticPage;
    BOOL onAbout=detailNavigation && [detailPage.title isEqual:OCT(@"关于旧聊",@"About OldChat")];
    [ocDiagnosticPage release];ocDiagnosticPage=nil;
    if(onAbout)[self renderAbout];
    if(!samePage)return;
    if(!ok){
        [self notify:OCT(@"日志导出失败",@"Log export failed") message:OCT(@"请检查可用空间后重试。",@"Check free space and try again.")];
        return;
    }
    NSString *relative=[NSString stringWithFormat:@"Documents/Logs/%@",[result objectAtIndex:1]];
    [ocLastDiagnosticPath release];ocLastDiagnosticPath=[relative copy];
    ocLastDiagnosticUID=uid;
    if(onAbout)[self renderAbout];
    [self notify:OCT(@"诊断日志已导出",@"Diagnostic logs saved")
           message:[NSString stringWithFormat:OCT(@"文件：%@\n如需复制路径，请点击“复制最近导出的日志路径”。请先检查内容再分享。",@"File: %@\nTo copy the path, tap “Copy last diagnostic path”. Review before sharing."),relative]];
}
- (void)profileTap:(UIButton *)sender {
    if(number(detailUser)!=uid || !token || busy || mediaNavigation || photoPicker)return;
    if(sender.tag==1103){[self openContactForm:[NSNumber numberWithInt:11]];return;}
    profileImageMode=sender.tag==1102?1:2;emojiMode=3;[self openFreshAlbum];
}
- (void)renderGeneral {
#if OC_MODERN_SDK
    detailPage.editsPadSplit=tabletLayout;
#endif
    detailPage.title=OCT(@"通用",@"General");[detailRows removeAllObjects];
    detailPage.tableView.tableFooterView=nil;
    [self profileSetting:OCT(@"关闭动画",@"Disable animations") key:@"disableMotion" identifier:[NSNumber numberWithInt:1] enabled:!ocMotion];
    if(tabletLayout)[self profileSetting:OCT(@"竖屏保留侧栏",@"Keep sidebar in portrait") key:@"keepPadPortraitSidebar" identifier:[NSNumber numberWithInt:1]
        enabled:OCPadKeepPortraitSidebar];
    [self detailRow:OCT(@"管理存储空间",@"Manage storage") value:nil action:@"storage" identifier:nil];
    [self detailRow:OCT(@"导出聊天记录",@"Export chats") value:OCT(@"按会话导出本机记录为 TXT",@"Save local chats as TXT") action:@"exportList" identifier:nil];
    [self detailRow:OCT(@"关于旧聊",@"About OldChat") value:nil action:@"about" identifier:nil];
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
    else if([action isEqual:@"about"]){[self generalChild:OCT(@"关于旧聊",@"About OldChat")];[self renderAbout];[self pushDetailChild];}
    else if([action isEqual:@"openGitHub"])[self openProjectHome];
    else if([action isEqual:@"checkUpdate"])[self checkForUpdates];
    else if([action isEqual:@"exportLogs"])[self exportDiagnosticLogs];
    else if([action isEqual:@"copyDiagnosticPath"] && [ocLastDiagnosticPath length] && ocLastDiagnosticUID==uid){
        [self copyTextToClipboard:ocLastDiagnosticPath];
        [self notify:OCT(@"路径已复制",@"Path copied") message:ocLastDiagnosticPath];
    }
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
                [lines appendFormat:@"\r\n%@ · %@",jsonLabel(item,"sender") ?: OCT(@"成员",@"Member"),transcriptLine(part)];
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
