// Service pages use the existing navigation stack, search bar, avatar pipeline and RPC codec.
// Route names are local. Only the methods assigned below can be submitted.
#include "Scratch.inc"
#include "OCScratchStatus.h"
@protocol ServiceHost
- (void)addContact;
- (void)showPlazaFavorites:(UIView *)container;
- (void)chooseEmojiPhotos:(BOOL)batch;
- (UITableViewCell *)portraitCell:(UITableView *)table entry:(NSDictionary *)entry;
- (NSNumber *)serviceAccountID;
- (NSString *)serviceToken;
- (NSDictionary *)serviceAccount;
- (NSArray *)localAttachments:(BOOL)files;
- (void)finishService:(NSString *)method result:(NSDictionary *)result params:(NSDictionary *)params;
- (void)networkChanged:(BOOL)offline;
- (void)notify:(NSString *)title message:(NSString *)message;
- (void)bindAvatarIn:(UIView *)view name:(NSString *)name media:(NSNumber *)mid;
- (UISegmentedControl *)profileButton:(NSString *)title tint:(UIColor *)tint text:(UIColor *)ink action:(SEL)action;
- (void)closeServices;
@end
static NSNumber *sidNumber(id value) { return [NSNumber numberWithLongLong:number(value)]; }
static NSArray *plazaItems(NSDictionary *result){
    NSArray *empty=nil;
    for(NSString *key in [NSArray arrayWithObjects:@"items",@"emojis",@"plaza",nil]){
        id values=[result objectForKey:key];
        if([values isKindOfClass:[NSArray class]]){if([values count])return values;empty=values;}
    }
    return empty;
}
static NSDictionary *emojiRequest(NSNumber *mid,NSString *name){
    return [NSDictionary dictionaryWithObjectsAndKeys:mid,@"media_id",name,@"name",@"",@"category",[NSNumber numberWithBool:NO],@"is_gif",nil];
}
static NSString *groupName(NSDictionary *group){
    NSDictionary *ext=record([group objectForKey:@"ext"]);
    return field(ext,@"title") ?: field(group,@"title") ?: field(group,@"group_name") ?: field(group,@"chat_title") ?: field(group,@"name");
}
static NSString *plainValue(id v) {
    if([v isKindOfClass:[NSNumber class]]) return [v description];
    return [v isKindOfClass:[NSString class]] && [v length]?v:nil;
}
static NSString *firstText(NSDictionary *item, NSString *keys) {
    for(NSString *k in [keys componentsSeparatedByString:@" "]) {
        NSString *v=plainValue([item objectForKey:k]);
        if(v) return v;
    }
    return nil;
}
static NSInteger availableTickets(NSDictionary *status) {
    return ocCoinStatusAvailableTickets(status);
}
static NSString *serviceDate(id value) {
    long long seconds=number(value);
    if(seconds>100000000000LL) seconds/=1000;
    if(seconds<100000000 || seconds>2147483647LL) return nil;
    static NSDateFormatter *format;
    if(!format) { format=[[NSDateFormatter alloc] init]; [format setDateFormat:@"yyyy-MM-dd HH:mm"]; }
    return [format stringFromDate:[NSDate dateWithTimeIntervalSince1970:(int)seconds]];
}
static NSString *myMode(NSDictionary *person) {
    NSString *mode=field(person,@"presence_mode");
    return [mode isEqual:@"busy"]?OCT(@"忙碌",@"Busy"):([mode isEqual:@"invisible"]?OCT(@"隐身",@"Invisible"):OCT(@"在线",@"Online"));
}
static NSString *myStatus(NSDictionary *person) {
    NSString *custom=field(person,@"presence_text");
    return custom?[NSString stringWithFormat:@"%@ · %@",myMode(person),custom]:myMode(person);
}
static NSString *serviceState(NSString *state) {
    static NSDictionary *names=nil;
    if(!names) names=[[NSDictionary alloc] initWithObjectsAndKeys:OCT(@"待处理",@"Pending"),@"pending",OCT(@"已认领",@"Assigned"),@"processing",OCT(@"已处理",@"Resolved"),@"resolved",OCT(@"已驳回",@"Rejected"),@"rejected",OCT(@"已通过",@"Approved"),@"approved",OCT(@"待认领",@"Open"),@"open",OCT(@"已结案",@"Closed"),@"handled",
        OCT(@"私聊消息",@"Direct chats"),@"direct",OCT(@"聊天消息",@"Chat message"),@"message",OCT(@"用户",@"User"),@"user",OCT(@"群聊",@"Groups"),@"group",OCT(@"动态",@"Post"),@"moment",
        OCT(@"骚扰辱骂",@"Harassment"),@"abuse",OCT(@"色情低俗",@"Explicit content"),@"porn",OCT(@"广告刷屏",@"Spam"),@"spam",OCT(@"涉嫌诈骗",@"Scam"),@"fraud",OCT(@"侵犯隐私",@"Privacy violation"),@"privacy",
        OCT(@"违法违规",@"Illegal content"),@"illegal",OCT(@"未成年人",@"Minors"),@"minor",OCT(@"机器人滥用",@"Bot abuse"),@"bot_abuse",OCT(@"其他",@"Other"),@"other",
        OCT(@"警告",@"Warning"),@"warn",OCT(@"禁言",@"Mute"),@"mute",OCT(@"封禁",@"Ban"),@"ban",OCT(@"删除内容",@"Delete content"),@"delete_content",OCT(@"移出群聊",@"Remove from group"),@"kick_member",
        OCT(@"解散群聊",@"Disband group"),@"dissolve_group",OCT(@"限制文件",@"Restrict files"),@"restrict_file",OCT(@"限制头像",@"Restrict avatar"),@"restrict_avatar",
        OCT(@"限制动态",@"Restrict posts"),@"restrict_moment",OCT(@"限制图片",@"Restrict photos"),@"restrict_image",OCT(@"限制红包",@"Restrict packets"),@"restrict_red_packet",
        OCT(@"认领",@"Claim"),@"claim",OCT(@"释放认领",@"Release"),@"release",OCT(@"通过",@"Approve"),@"approve",OCT(@"不成立",@"Unfounded"),@"reject",OCT(@"成立",@"Upheld"),@"resolve",
        OCT(@"在线",@"Online"),@"default",OCT(@"忙碌",@"Busy"),@"busy",OCT(@"隐身",@"Invisible"),@"invisible",OCT(@"浅色",@"Light"),@"light",OCT(@"深色",@"Dark"),@"dark",
        OCT(@"待认领",@"Open"),@"open_count",OCT(@"已处理",@"Resolved"),@"handled_count",OCT(@"处理中",@"Processing"),@"processing_count",OCT(@"待处理",@"Pending"),@"pending_count",
        OCT(@"累计举报",@"Total reports"),@"total",OCT(@"我的认领",@"My cases"),@"mine",OCT(@"已受理",@"Accepted"),@"accepted",OCT(@"已拒绝",@"Declined"),@"declined",nil];
    return state?([names objectForKey:state] ?: state):nil;
}
static long long applicationIcon(id item){
    if(!record(item))return 0;
    long long mid=mediaID(item,@"icon_media_id",@"icon_ref");
    if(mid<=0)mid=mediaID(item,@"icon_id",@"icon_url");
    if(mid<=0)mid=mediaID(record([item objectForKey:@"icon"]),@"media_id",@"url");
    if(mid<=0)mid=mediaID(item,@"icon_media_id",@"icon");
    return MAX(0,mid);
}
#include "MiniHost.inc"
static int attachmentCategory(NSString *name,NSString *mime) {
    static NSDictionary *types;
    if(!types){
        NSArray *classes=[NSArray arrayWithObjects:@"pdf txt rtf md doc docx xls xlsx ppt pptx csv epub pages numbers key odt html log",
          @"zip rar 7z tar tgz gz bz2 xz zst lz4 cab",@"ipa apk deb exe msi dmg pkg cip jar sis sisx appx apks",
          @"mp3 mp4 m4a wav flac aac amr ogg opus mov m4v avi mkv webm 3gp wma wmv",nil];
        NSMutableDictionary *index=[NSMutableDictionary dictionary];
        int category=0;
        for(NSString *group in classes){
            NSNumber *key=[NSNumber numberWithInt:++category];
            for(NSString *ext in [group componentsSeparatedByString:@" "])[index setObject:key forKey:ext];
        }
        types=[index copy];
    }
    int category=number([types objectForKey:[[name pathExtension] lowercaseString] ?: @""]);
    if(category)return category;
    mime=[mime lowercaseString];
    if([mime hasPrefix:@"audio/"] || [mime hasPrefix:@"video/"])return 4;
    if([mime hasPrefix:@"text/"] || [mime isEqual:@"application/pdf"])return 1;
    if([mime isEqual:@"application/zip"] || [mime isEqual:@"application/gzip"])return 2;
    if([mime isEqual:@"application/vnd.android.package-archive"])return 3;
    return 0;
}
static int readPalette(void *ctx,const char *name,const unsigned char *data,size_t length){
    NSMutableDictionary *colors=(NSMutableDictionary *)ctx;
    if([colors count])return 0;
    cJSON *root=cJSON_Parse((const char *)data);
    cJSON *values=cJSON_GetObjectItemCaseSensitive(root,"colors");
    for(NSString *key in supportedColors()){
        NSString *hex=jsonLabel(values,[key UTF8String]);
        if(themeHex(hex,NULL))
            [colors setObject:hex forKey:key];
    }
    cJSON_Delete(root);
    return [colors count]>0;
}
static id themePalette(Wire *wire,NSDictionary *reply,NSNumber *ident,NSString *ticket,NSNumber *account){
    NSDictionary *item=record([reply objectForKey:@"item"]) ?: reply;
    NSString *ref=field(item,@"zip_ref"),*sha=[firstText(item,@"sha256 zip_sha256") lowercaseString];
    if(number([item objectForKey:@"id"]) && number([item objectForKey:@"id"])!=number(ident))return OCT(@"主题编号不一致",@"Theme ID mismatch");
    if(number([item objectForKey:@"zip_size"])>2097152)return OCT(@"本机仅支持 2 MB 以内的主题包",@"Theme limit is 2 MB");
    if([sha length]!=64)return OCT(@"缺少有效的主题校验信息",@"Missing verification data");
    NSData *data=nil;
    long long expected=number([item objectForKey:@"zip_size"]);
    if([ref hasPrefix:@"ocmedia://pub/"]){
        long long mid=mediaID(item,@"unused",@"zip_ref");
        if(mid<=0 || number(account)<=0)return OCT(@"无效的主题包地址",@"Invalid theme URL");
        data=OCArchiveBytes(wire,miniFolder(account),mid,sha,expected,ticket);
    }else if(ref){
        data=[[[[CIPTransfer alloc] init] autorelease] get:ref];
        if(data && !OCArchiveValid(data,sha,expected))return OCT(@"主题包校验失败",@"Theme verification failed");
    }
    if(!data)return OCT(@"无法下载或校验主题包",@"Cannot download or verify theme");
    NSMutableDictionary *palette=[NSMutableDictionary dictionary];
    if(!readThemeJSON([data bytes],[data length],palette,readPalette) || ![palette count])return OCT(@"此主题不包含本机支持的配色",@"No supported colors");
    return palette;
}
static BOOL showInviteSegment(NSDictionary *account){
    id setting=[record([account objectForKey:@"user"]) objectForKey:@"auto_accept_group_invite"] ?: [account objectForKey:@"auto_accept_group_invite"];
    return plainValue(setting)!=nil && number(setting)==0;
}
static NSInteger requestKind(NSInteger index,NSInteger count){
    if(index<0 || index>=count || (count!=2 && count!=3))return -1;
    // Segments are ordered Friends, Join requests, [Invites].
    if(count==2)return index==0?0:2;
    return index==0?0:(index==1?2:1);
}
@interface OCServicePage : OldChatDetailPage <UITableViewDataSource,UITableViewDelegate,UITextFieldDelegate,UIAlertViewDelegate,UIActionSheetDelegate> {
    CGFloat serviceLastWidth;
    UISegmentedControl *emojiTabs,*passwordTabs,*requestTabs;
    NSMutableDictionary *inboxCache,*marketPages;
    UIView *favoritesView;
    id<ServiceHost> owner;
    NSString *route,*readMethod,*writeMethod,*purpose,*ticket;
    NSDictionary *context,*fixed,*baseline;
    NSMutableArray *entries,*fields,*starts,*headings;
    NSMutableDictionary *toggles;
    UIView *panel;
    UITextField *search;
    UISegmentedControl *submit;
    UIActivityIndicatorView *spinner;
    Wire *serviceWire;
    NSNumber *pendingFriend,*miniAccount;
    NSDictionary *miniInfo,*heldMini;
    UISegmentedControl *miniTabs,*marketSort,*courtTabs;
    BOOL themeHub,marketHot;
    UIActionSheet *miniSheet;
    UITouch *miniOutside;
    BOOL miniClosing,reportedInbox;
    UISegmentedControl *fileKind,*fileOrder;
    UISwitch *hideExpired;
    UILabel *fileExpiredLabel;
    NSMutableDictionary *fileIndex;
    BOOL filesMore;
    UITouch *miniFinger;
    CGPoint miniStart;
    BOOL miniConsumed;
    BOOL working,needsRefresh,more,loaded,inboxInitialFetch;
    NSInteger offset;
    NSNumber *before;
    NSString *query;
    CGFloat y;
}
- (id)initFor:(id<ServiceHost>)host route:(NSString *)name data:(NSDictionary *)data title:(NSString *)title;
- (void)fetch;
- (BOOL)isRequestInbox;
- (void)reflowServiceRows;
- (BOOL)canRefreshInbox;
- (void)configure;
- (void)layoutPanelInHost:(UIView *)host;
- (void)miniTouch:(UITouch *)touch;
- (BOOL)isEmojiPlaza;
- (void)fileSaved:(NSString *)name;
- (void)render:(NSDictionary *)result;
- (void)perform:(NSString *)method params:(NSDictionary *)params;
@end

@implementation OCServicePage
- (BOOL)canRefreshInbox {return [route isEqual:@"momentInbox"] && !working;}
- (id)initFor:(id<ServiceHost>)host route:(NSString *)name data:(NSDictionary *)data title:(NSString *)title {
    if((self=[super init])) {
        miniAccount=[[host serviceAccountID] retain]; owner=host; route=[name copy]; context=[data copy]; ticket=[[host serviceToken] copy];
        self.title=readableEmoji(title);
        starts=[[NSMutableArray alloc] init]; headings=[[NSMutableArray alloc] init];
        entries=[[NSMutableArray alloc] init]; fields=[[NSMutableArray alloc] init];
        toggles=[[NSMutableDictionary alloc] init]; serviceWire=[[Wire alloc] init];
    }
    return self;
}
- (void)dealloc {
    tableView.dataSource=nil; tableView.delegate=nil;
    [requestTabs release];[inboxCache release];[marketPages release];[emojiTabs release];[fileIndex release];
    [pendingFriend release];[miniAccount release]; [miniInfo release]; [heldMini release]; [miniTabs release]; miniSheet.delegate=nil; [miniSheet release];
    [starts release]; [headings release];
    [route release]; [context release]; [ticket release]; [fixed release]; [baseline release];
    [serviceWire release]; [entries release]; [fields release]; [toggles release]; [panel release];
    [before release]; [query release]; [spinner release];
    [super dealloc];
}
- (void)row:(NSString *)name detail:(NSString *)detail to:(NSString *)next data:(NSDictionary *)data {
    // Retain raw values for actions. Measure the same display string used by the label.
    NSMutableDictionary *row=[NSMutableDictionary dictionaryWithObjectsAndKeys:name ?: OCT(@"详情",@"Details"),@"name",detail ?: @"",@"detail",next ?: @"",@"next",data ?: [NSDictionary dictionary],@"data",nil];
    if(![next length] && [detail length])[row setObject:readableEmoji(detail) forKey:@"display"];
    [entries addObject:row];
}
- (void)reflowServiceRows {
    if(!tableView || tableView.bounds.size.width<300)return;
    CGFloat width=tableView.bounds.size.width;
    CGFloat old=serviceLastWidth;serviceLastWidth=width;
    if(old<300 || old==width || ![entries count])return;
    BOOL grouped=tableView.style==UITableViewStyleGrouped;
    if(OCServiceLineWidth(old,grouped,NO,YES)==OCServiceLineWidth(width,grouped,NO,YES) &&
       OCServiceLineWidth(old,grouped,NO,NO)==OCServiceLineWidth(width,grouped,NO,NO))return;
    for(NSDictionary *row in entries)if([row objectForKey:@"rowHeight"]){
        [tableView beginUpdates];[tableView endUpdates];break;
    }
}
- (void)link:(NSString *)title to:(NSString *)next data:(NSDictionary *)data { [self row:title detail:nil to:next data:data]; }
- (void)push:(NSString *)name data:(NSDictionary *)data title:(NSString *)title {
    OCServicePage *page=[[OCServicePage alloc] initFor:owner route:name data:data title:title];
    [self.navigationController pushViewController:page animated:ocMotion]; [page release];
}
- (void)hint:(NSString *)message {
    UILabel *l=label(CGRectMake(18,y,284,38),14);
    l.tag=9640;
    l.numberOfLines=2; l.text=message; l.textColor=[UIColor colorWithRed:.23 green:.30 blue:.40 alpha:1];
    [panel addSubview:l]; y+=41;
}
- (void)edit:(NSString *)key hint:(NSString *)hint optional:(BOOL)optional {
    BOOL secure=[key hasSuffix:@"password"];
    UITextField *v=input(CGRectMake(13,y,294,38),hint);
    v.delegate=self; v.secureTextEntry=secure; v.returnKeyType=UIReturnKeyDone;
    if([key isEqual:@"email"]) v.keyboardType=UIKeyboardTypeEmailAddress;
    if(!secure && ![key isEqual:@"email_code"]) v.text=field(baseline,key);
    [fields addObject:[NSArray arrayWithObjects:key,v,[NSNumber numberWithBool:optional],nil]];
    [self row:hint detail:nil to:nil data:pair(@"editor",v)];
}
- (void)toggle:(NSString *)key title:(NSString *)title {
    UISwitch *v=[[[UISwitch alloc] initWithFrame:CGRectZero] autorelease];
    CGRect r=v.frame; r.origin=CGPointMake(306-r.size.width,y+4); v.frame=r;
    v.on=number([baseline objectForKey:key])!=0;
    [toggles setObject:v forKey:key];
    if([key isEqual:@"mute"] || [key isEqual:@"ban"]){
        NSString *hours=[key stringByAppendingString:@"_hours"];
        UITextField *duration=input(CGRectZero,OCT(@"小时",@"Hours"));duration.delegate=self;duration.enabled=NO;duration.keyboardType=UIKeyboardTypeNumberPad;
        [fields addObject:[NSArray arrayWithObjects:hours,duration,[NSNumber numberWithBool:YES],nil]];
        [self row:title detail:nil to:nil data:[NSDictionary dictionaryWithObjectsAndKeys:v,@"toggle",duration,@"editor",nil]];
    }else [self row:title detail:nil to:nil data:pair(@"toggle",v)];
    if([key isEqual:@"mute"] || [key isEqual:@"ban"] || [key hasPrefix:@"restrict_"])
        [v addTarget:self action:@selector(durationChanged) forControlEvents:UIControlEventValueChanged];
}
- (UISegmentedControl *)control:(NSString *)title action:(SEL)selector red:(BOOL)red {
    UIColor *tint=red?[UIColor colorWithRed:.75 green:.14 blue:.18 alpha:1]:[UIColor colorWithWhite:.93 alpha:1];
    UISegmentedControl *c=[owner profileButton:title tint:tint text:red?[UIColor whiteColor]:[UIColor colorWithRed:.22 green:.32 blue:.48 alpha:1] action:selector];
    [c removeTarget:owner action:selector forControlEvents:UIControlEventValueChanged];
    [c addTarget:self action:selector forControlEvents:UIControlEventValueChanged];
    UIView *footer=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,68)] autorelease];
    c.frame=CGRectMake(13,9,294,42); [footer addSubview:c]; self.tableView.tableFooterView=centeredPanel(footer);
    return c;
}
- (void)form:(NSString *)method params:(NSDictionary *)params button:(NSString *)button destructive:(BOOL)red {
    writeMethod=method; fixed=[params copy];
    submit=[self control:button action:@selector(prepare) red:red];
}
- (void)mail:(NSString *)why {
    purpose=why;
    [self section:OCT(@"邮箱验证",@"Email verification")];
    [self edit:@"email" hint:OCT(@"邮箱地址",@"Email address") optional:NO];
    [self link:OCT(@"发送邮箱验证码",@"Send code") to:@"code" data:nil];
    [self edit:@"email_code" hint:OCT(@"邮箱验证码",@"Email code") optional:NO];
}
- (void)searchFor:(NSString *)text {
    UIView *bar=searchStrip(&search,text,self,@selector(fetch)); search.delegate=self;
    [self setTopStrip:bar];
}
- (void)resign {
    [search resignFirstResponder];
    for(NSArray *f in fields) [[f objectAtIndex:1] resignFirstResponder];
}
- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder]; if(textField==search) [self fetch]; return YES;
}
- (void)textFieldDidBeginEditing:(UITextField *)v {
    self.tableView.contentInset=UIEdgeInsetsMake(0,0,216,0);
    [self.tableView scrollRectToVisible:[v convertRect:v.bounds toView:self.tableView] animated:ocMotion];
}
- (void)textFieldDidEndEditing:(UITextField *)v { self.tableView.contentInset=UIEdgeInsetsMake(0,0,0,0); }
- (void)scrollViewWillBeginDragging:(UIScrollView *)scroll { [self resign]; }
- (void)viewDidLoad {
    [super viewDidLoad];
    panel=[[UIView alloc] initWithFrame:CGRectMake(0,0,320,1)]; y=10;
    [self resetEntries];
    [self configure];

    self.tableView.dataSource=self; self.tableView.delegate=self;
    if(y>10) {
        panel.frame=CGRectMake(0,0,320,y);
#if OC_MODERN_SDK
        if(UI_USER_INTERFACE_IDIOM()==UIUserInterfaceIdiomPad){
            SEL layout=[route isEqual:@"files"]?@selector(layoutFileHeaderInHost:):@selector(layoutPanelInHost:);
            OCAdaptiveHost *host=[[[OCAdaptiveHost alloc] initWithFrame:CGRectMake(0,0,320,y) content:panel target:self action:layout] autorelease];
            self.tableView.tableHeaderView=host;
        }else
#endif
        self.tableView.tableHeaderView=centeredPanel(panel);
    }
    serviceLastWidth=tableView.bounds.size.width;
    [self.tableView reloadData];
    if(readMethod) {
        spinner=[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite];
        if(requestTabs) inboxInitialFetch=YES;
        else [self fetch];
    }
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self reflowServiceRows];
    if(inboxInitialFetch){
        inboxInitialFetch=NO;
        if(!working && readMethod)[self fetch];
    }
}
- (void)reloadStatus {
    if([route isEqual:@"security"]){
        NSDictionary *account=[owner serviceAccount];
        for(NSUInteger i=0;i<[entries count];i++){
            NSDictionary *e=[entries objectAtIndex:i];
            if([field(e,@"next") isEqual:@"!status"]){
                NSString *state=myStatus(record([account objectForKey:@"user"]) ?: account);
                if([field(e,@"detail") isEqual:state])return;
                NSMutableDictionary *copy=[NSMutableDictionary dictionaryWithDictionary:e];
                [copy setObject:state ?: @"" forKey:@"detail"];
                [entries replaceObjectAtIndex:i withObject:copy];[tableView reloadData];break;
            }
        }
    }
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadStatus];
    if([route isEqual:@"miniHub"] && loaded && !working && miniTabs.selectedSegmentIndex==0) [self miniHome];
    if([route isEqual:@"myThemes"] && loaded && !working)[self myThemes];
    if(needsRefresh && !working && readMethod) { needsRefresh=NO; [self fetch]; }
}
- (void)emojiButtons {
    BOOL local=emojiTabs.selectedSegmentIndex==1;
    if(!local && working)return;
    self.pageAction=[[[UIBarButtonItem alloc] initWithTitle:local?OCT(@"批量添加",@"Add Photos"):OCT(@"投稿",@"Publish") style:UIBarButtonItemStyleBordered target:self action:@selector(emojiAction)] autorelease];
}
- (void)emojiAction {
    BOOL local=emojiTabs.selectedSegmentIndex==1;
    if((working && !local) || ![self currentAccount])return;
    [self resign];[owner chooseEmojiPhotos:local];
}
- (void)emojiSection {
    [self resign];
    BOOL local=emojiTabs.selectedSegmentIndex==1;
    if(local && !favoritesView){
        favoritesView=[[[UIView alloc] initWithFrame:self.view.bounds] autorelease];
        favoritesView.autoresizingMask=UIViewAutoresizingFlexibleHeight|UIViewAutoresizingFlexibleWidth;
        favoritesView.backgroundColor=[UIColor groupTableViewBackgroundColor];
        [self.view addSubview:favoritesView];
    }
    favoritesView.hidden=!local;
    tableView.hidden=local;topStrip.hidden=local;
    [owner showPlazaFavorites:local?favoritesView:nil];
    if(!local && working) self.pageAction=[[[UIBarButtonItem alloc] initWithCustomView:spinner] autorelease];
    else [self emojiButtons];
}
- (BOOL)isEmojiPlaza { return [route isEqual:@"plaza"]; }
- (void)downloadsReady:(NSArray *)items {
    if(![self currentAccount]) return;
    [self resetEntries];
    listHint(tableView,[items count]?nil:OCT(@"暂无已下载文件",@"No downloads"));
    for(NSDictionary *file in items)
        [self row:field(file,@"name") detail:field(file,@"detail") to:@"localPreview" data:file];
    [self.tableView reloadData];
}
- (void)scanDownloads:(NSNumber *)account {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSString *dir=[OCDataRoot() stringByAppendingPathComponent:@"Documents"];
    NSString *media=[NSString stringWithFormat:@"media-%@-",account], *image=[NSString stringWithFormat:@"image-%@-",account];
    NSFileManager *fm=[[[NSFileManager alloc] init] autorelease];
    NSMutableArray *found=[NSMutableArray array];
    NSDateFormatter *stamp=[[[NSDateFormatter alloc] init] autorelease]; [stamp setDateFormat:@"yyyy-MM-dd HH:mm"];
    for(NSString *file in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
        BOOL photo=[file hasPrefix:image] && [file hasSuffix:@"-orig"];
        if(!photo && ![file hasPrefix:media]) continue;
        NSString *path=[dir stringByAppendingPathComponent:file];
        NSDictionary *attrs=[fm attributesOfItemAtPath:path error:NULL];
        if(![[attrs fileType] isEqual:NSFileTypeRegular] || ![attrs fileSize]) continue;
        NSRange cut=[file rangeOfString:@"-file-"];
        NSString *name=cut.location!=NSNotFound?[file substringFromIndex:NSMaxRange(cut)]:nil;
        NSString *mid=[[[file substringFromIndex:[media length]] componentsSeparatedByString:@"-"] objectAtIndex:0];
        if(!name) name=[NSString stringWithFormat:@"%@  %@",photo?OCT(@"原图",@"Original"):[[file pathExtension] uppercaseString],mid];
        NSDate *date=[attrs fileModificationDate] ?: [NSDate distantPast];
        NSString *detail=[NSString stringWithFormat:@"%@ · %@",fileSize([attrs fileSize]),[stamp stringFromDate:date] ?: @""];
        [found addObject:[NSDictionary dictionaryWithObjectsAndKeys:name,@"name",path,@"path",detail,@"detail",date,@"date",nil]];
    }
    [found sortUsingDescriptors:[NSArray arrayWithObject:[[[NSSortDescriptor alloc] initWithKey:@"date" ascending:NO] autorelease]]];
    [self performSelectorOnMainThread:@selector(downloadsReady:) withObject:found waitUntilDone:NO];
    [pool drain];
}
- (void)previewLocal:(NSDictionary *)file {
    NSString *path=field(file,@"path"), *ext=[[path pathExtension] lowercaseString];
    NSDictionary *attrs=[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    if(![[attrs fileType] isEqual:NSFileTypeRegular]) { [owner notify:OCT(@"文件已移除",@"File removed") message:nil]; return; }
    if([[@"mp4 mov m4v mp3 m4a aac wav" componentsSeparatedByString:@" "] containsObject:ext]) {
        [owner finishService:@"!localMovie" result:file params:nil]; return;
    }
    UIViewController *page=[[[OCContentPage alloc] init] autorelease];
    page.title=readableEmoji(field(file,@"name"));
    CGRect area=CGRectMake(0,0,320,416);
    UIImage *pic=previewPicture(path);
    if(pic) {
        UIImageView *v=[[[UIImageView alloc] initWithFrame:area] autorelease]; v.backgroundColor=[UIColor blackColor];
        v.contentMode=UIViewContentModeScaleAspectFit; v.image=pic; page.view=v;
    } else {
        UITextView *v=[[[UITextView alloc] initWithFrame:area] autorelease]; v.editable=NO; v.font=[UIFont systemFontOfSize:15];
        NSString *body=nil;
        if([attrs fileSize]<=65536 && [[@"txt md log json csv xml" componentsSeparatedByString:@" "] containsObject:ext])
            body=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        v.text=body ?: [NSString stringWithFormat:OCT(@"%@\n%@\n\nDocuments/%@\n\n此文件暂不支持预览。",@"%@\n%@\n\nDocuments/%@\n\nPreview unavailable."),page.title,field(file,@"detail"),[path lastPathComponent]];
        page.view=v;
    }
    page.view.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    [self.navigationController pushViewController:page animated:ocMotion];
}
- (void)miniHome {
    [self resetEntries]; loaded=YES;
    self.pageAction=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(miniImportPage)] autorelease];

    NSString *dir=miniFolder(miniAccount);
    for(NSString *file in [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL] sortedArrayUsingSelector:@selector(compare:)]) {
        if(![file hasSuffix:@".plist.index"]) continue;
        NSDictionary *d=[NSDictionary dictionaryWithContentsOfFile:[dir stringByAppendingPathComponent:file]];
        NSNumber *ident=[d objectForKey:@"id"];
        if(!number(ident) || ![[miniIndex(miniAccount,ident) lastPathComponent] isEqual:file])continue;
        NSString *sub=[NSString stringWithFormat:@"%@  ·  %@",number(ident)<0?OCT(@"本地调试",@"Local testing"):OCT(@"商店",@"Store"),field(d,@"version") ?: field(d,@"app_id")];
        NSMutableDictionary *row=[NSMutableDictionary dictionaryWithDictionary:d];
        [row setObject:[NSNumber numberWithLongLong:applicationIcon(d)] forKey:@"_avatar"];
        [self row:field(d,@"name") ?: field(d,@"app_id") detail:sub to:@"miniInstalled" data:row];
    }
    [self section:nil];
    tableView.tableHeaderView=[entries count]?nil:backgroundHint(OCT(@"从商店下载小程序，或导入本机 .cip 文件",@"Download from the store or import a .cip"));
    [self control:OCT(@"导入 .cip",@"Import .cip") action:@selector(miniImportPage) red:NO];

    [tableView reloadData];
}
- (void)newOpenApp { if(!working)[self push:@"create" data:nil title:OCT(@"创建应用",@"Create app")]; }
- (void)miniInstallAction { if(!working)[self perform:@"miniapp.download" params:pair(@"id",[miniInfo objectForKey:@"id"] ?: [context objectForKey:@"id"])]; }
- (void)miniOpenAction { if(!working)[self perform:@"!miniRead" params:pair(@"id",[miniInfo objectForKey:@"id"] ?: [context objectForKey:@"id"])]; }
- (void)miniImportPage { [self push:@"miniImport" data:nil title:OCT(@"导入小程序",@"Import app")]; }
- (NSString *)themesPath {
    return [OCDataRoot() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/themes-%@.plist",miniAccount]];
}
- (void)myThemes {
    [self resetEntries];loaded=YES;
    NSString *activePath=[OCDataRoot() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/palette-%@.plist",miniAccount]];
    NSDictionary *current=[NSDictionary dictionaryWithContentsOfFile:activePath];
    NSDictionary *all=[NSDictionary dictionaryWithContentsOfFile:[self themesPath]];
    [self row:OCT(@"系统默认",@"System default") detail:[current count]?OCT(@"恢复原生配色",@"Restore colors"):OCT(@"正在使用",@"In use") to:[current count]?@"resetTheme":nil data:nil];
    for(NSString *key in [[all allKeys] sortedArrayUsingSelector:@selector(compare:)]){
        NSDictionary *palette=record([all objectForKey:key]);if(!palette)continue;
        BOOL active=[current isEqual:palette];
        [self row:field(palette,@"_name") ?: key detail:active?OCT(@"正在使用",@"In use"):OCT(@"点按应用本机配色",@"Tap to apply") to:active?nil:@"!palette" data:palette];
    }
    listHint(tableView,[all count]?nil:OCT(@"从商店下载的主题配色会保存在这里",@"Downloaded colors appear here"));
    [tableView reloadData];
}
- (void)showMarketPage {
    NSString *term=search.text ?: @"";
    NSDictionary *cached=[marketPages objectForKey:[NSNumber numberWithBool:marketHot]];
    if(cached && ![term length]){
        [query release];query=[term copy];offset=0;more=NO;
        [self render:cached];[tableView reloadData];
        self.pageAction=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(fetch)] autorelease];
    }else{[tableView reloadData];[self fetch];}
    tableView.contentOffset=CGPointZero;
}
- (void)sortMarket:(UISegmentedControl *)tabs {
    if(working){tabs.selectedSegmentIndex=marketHot?1:0;return;}
    marketHot=tabs.selectedSegmentIndex==1;
    [self resetEntries];loaded=NO;tableView.tableHeaderView=nil;listHint(tableView,nil);
    [self showMarketPage];
}
- (void)marketControls {
    UIView *strip=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,82)] autorelease];
    strip.backgroundColor=[UIColor colorWithWhite:.87 alpha:1];
    UIView *bar=searchStrip(&search,themeHub?OCT(@"搜索主题",@"Find themes"):OCT(@"搜索小程序",@"Find mini apps"),self,@selector(fetch));search.delegate=self;
    [strip addSubview:bar];
    marketSort=[[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:OCT(@"最新",@"Latest"),OCT(@"最热",@"Popular"),nil]] autorelease];
    marketSort.segmentedControlStyle=UISegmentedControlStyleBar;
    marketSort.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin|UIViewAutoresizingFlexibleRightMargin;
    marketSort.frame=CGRectMake(7,45,306,30);marketSort.selectedSegmentIndex=marketHot?1:0;
    [marketSort addTarget:self action:@selector(sortMarket:) forControlEvents:UIControlEventValueChanged];
    [strip addSubview:marketSort];[self setTopStrip:strip];
}
- (void)changeMini {
    if(working) { miniTabs.selectedSegmentIndex=readMethod?1:0;return; }
    [self resign];[self resetEntries];[route release];
    route=themeHub?(miniTabs.selectedSegmentIndex?@"themes":@"myThemes"):(miniTabs.selectedSegmentIndex?@"apps":@"miniHub");
    loaded=NO;more=NO;miniFinger=nil;miniConsumed=NO;
    self.pageAction=nil;tableView.tableHeaderView=nil;tableView.tableFooterView=nil;
    if(miniTabs.selectedSegmentIndex){
        readMethod=themeHub?@"theme.market":@"miniapp.store";
        [self marketControls];[self showMarketPage];
    } else {
        readMethod=nil;search=nil;marketSort=nil;[self setTopStrip:nil];
        if(themeHub)[self myThemes];else [self miniHome];
    }
    [tableView setContentOffset:CGPointZero animated:NO];
}
- (void)showMini:(NSDictionary *)meta {
    OCMiniPage *page=[[OCMiniPage alloc] init];
    if([page launch:meta account:miniAccount host:owner]) [self.navigationController pushViewController:page animated:ocMotion];
    else [owner notify:miniUnsupported message:nil];
    [page release];
}
- (void)miniTouch:(UITouch *)t {
    if(!miniTabs || working || ![route isEqual:@"miniHub"])return;
    if(miniSheet) {
        if(!miniClosing && OCOutsideTap(miniSheet,t,&miniOutside))
            [self performSelector:@selector(cancelMiniSheet:) withObject:miniSheet afterDelay:0];
        return;
    }
    if(!t){miniFinger=nil;return;}
    CGPoint pt=[t locationInView:tableView];
    if(t.phase==UITouchPhaseBegan) {
        miniConsumed=NO; miniFinger=nil;
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(miniHeld) object:nil];
        UIView *v=t.view; while(v && v!=tableView)v=v.superview;
        if(!v)return;
        miniStart=pt;miniFinger=t;[self performSelector:@selector(miniHeld) withObject:nil afterDelay:.55];
    } else if(t==miniFinger && (t.phase!=UITouchPhaseMoved || fabs(pt.y-miniStart.y)>8 || fabs(pt.x-miniStart.x)>8)) miniFinger=nil;
}
- (void)miniHeld {
    if(!miniFinger || working || tableView.dragging || tableView.decelerating || self.navigationController.topViewController!=self)return;
    miniFinger=nil;
    NSIndexPath *p=[tableView indexPathForRowAtPoint:miniStart]; if(!p)return;
    NSDictionary *e=[self itemAt:p]; if(![field(e,@"next") isEqual:@"miniInstalled"])return;
    miniConsumed=YES; finishTap(tableView,p,NO);
    [heldMini release];heldMini=[[e objectForKey:@"data"] retain];
    miniSheet=[[UIActionSheet alloc] initWithTitle:field(e,@"name") delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") destructiveButtonTitle:OCT(@"卸载",@"Uninstall") otherButtonTitles:OCT(@"打开",@"Open"),OCT(@"导出 .cip",@"Export .cip"),OCT(@"上传到商店",@"Publish to store"),number([heldMini objectForKey:@"id"])>0?OCT(@"分享给朋友",@"Share"):nil,nil];
    miniOutside=nil;miniClosing=NO;
    [miniSheet showInView:self.view];
}
- (void)cancelMiniSheet:(UIActionSheet *)sheet {
    if(sheet==miniSheet && !miniClosing)OCCancelVisibleSheet(sheet);
}
- (void)actionSheet:(UIActionSheet *)sheet willDismissWithButtonIndex:(NSInteger)i {
    if(sheet==miniSheet)miniClosing=YES;
}
- (void)actionSheet:(UIActionSheet *)sheet didDismissWithButtonIndex:(NSInteger)i {
    if(sheet!=miniSheet)return;
    miniOutside=nil;miniSheet=nil; [sheet autorelease];
    if(!OCSheetChoice(i,sheet.numberOfButtons,sheet.cancelButtonIndex) || i>4 || ![self currentAccount])return;
    if(i==4){[owner finishService:@"!shareMini" result:heldMini params:nil];return;}
    NSNumber *ident=[heldMini objectForKey:@"id"];
    if(i==1 || i==2) { [self perform:i==1?@"!miniRead":@"!miniExport" params:pair(@"id",ident)];return; }
    NSString *prompt=i?OCT(@"将公开发布此安装包。请确认拥有发布权限，且包内没有密钥。",@"This package will be public. Check permissions and remove secrets."):OCT(@"将移除本机安装包和本机数据，商店版本不受影响。",@"Remove local package and data? The store version will remain.");
    UIAlertView *a=[[[UIAlertView alloc] initWithTitle:field(heldMini,@"name") message:prompt delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:i?OCT(@"发布",@"Post"):OCT(@"卸载",@"Uninstall"),nil] autorelease];
    a.tag=i?992:991;[a show];
}
- (void)resetPalette {
    if(!working && [self currentAccount]) [owner finishService:@"!palette" result:[NSDictionary dictionary] params:nil];
}
- (void)applyPalette {
    if(!working && number([context objectForKey:@"id"])>0)[self perform:@"theme.download" params:pair(@"theme_id",[context objectForKey:@"id"])];
}
- (void)fileFilters {
    fileIndex=[[NSMutableDictionary alloc] init];
    fileKind=[[[UISegmentedControl alloc] initWithItems:[OCT(@"全部 文档 压缩包 安装包 音视频 已下载",@"All Docs ZIP Apps Media Saved") componentsSeparatedByString:@" "]] autorelease];
    fileOrder=[[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:OCT(@"最新",@"Latest"),OCT(@"按大小",@"Size"),nil]] autorelease];
    fileKind.frame=CGRectMake(5,7,310,32);
    for(int i=0;i<6;i++)[fileKind setWidth:i<2?41:57 forSegmentAtIndex:i];
    fileOrder.frame=CGRectMake(7,47,122,30);
    for(UISegmentedControl *bar in [NSArray arrayWithObjects:fileKind,fileOrder,nil]){
        bar.segmentedControlStyle=UISegmentedControlStyleBar;bar.selectedSegmentIndex=0;
        [bar addTarget:self action:@selector(relistFiles) forControlEvents:UIControlEventValueChanged];
        [panel addSubview:bar];
    }
    fileExpiredLabel=label(CGRectMake(142,47,76,30),14);fileExpiredLabel.text=OCT(@"隐藏已过期",@"Hide expired");
    [panel addSubview:fileExpiredLabel];
    hideExpired=[[[UISwitch alloc] initWithFrame:CGRectMake(218,48,94,27)] autorelease];
    [hideExpired addTarget:self action:@selector(relistFiles) forControlEvents:UIControlEventValueChanged];
    [panel addSubview:hideExpired];y=82;
}
- (void)layoutFileHeaderInHost:(UIView *)host {
    if(!panel || !fileKind || !fileOrder || !hideExpired)return;
    CGFloat width=host.bounds.size.width;
    if(width<1)width=320;
    CGRect panelFrame=panel.frame;
    panelFrame.origin.x=0;panelFrame.size.width=width;
    panel.frame=panelFrame;
    if(width>480){
        // iPad: a full-width six-way filter on the first row and the two
        // remaining controls on opposite sides of the second row.
        CGFloat margin=12, avail=width-2*margin;
        CGFloat base=floor(avail/6);
        fileKind.frame=CGRectMake(margin,8,avail,32);
        for(int i=0;i<6;i++)[fileKind setWidth:(i==5?avail-base*5:base) forSegmentAtIndex:i];
        fileOrder.frame=CGRectMake(margin,48,MIN(180,floor(avail*.35f)),30);
        hideExpired.frame=CGRectMake(width-margin-94,48,94,27);
        fileExpiredLabel.textAlignment=UITextAlignmentRight;
        fileExpiredLabel.frame=CGRectMake(hideExpired.frame.origin.x-6-120,47,120,30);
    }else{
        fileKind.frame=CGRectMake(5,7,310,32);
        for(int i=0;i<6;i++)[fileKind setWidth:i<2?41:57 forSegmentAtIndex:i];
        fileOrder.frame=CGRectMake(7,47,122,30);
        fileExpiredLabel.textAlignment=UITextAlignmentLeft;
        fileExpiredLabel.frame=CGRectMake(142,47,76,30);
        hideExpired.frame=CGRectMake(218,48,94,27);
    }
}
- (void)layoutPanelInHost:(UIView *)host {
    if(!panel)return;
    CGFloat width=host.bounds.size.width;
    if(width<320)width=320;
    CGRect panelFrame=panel.frame;
    panelFrame.origin.x=0;panelFrame.size.width=width;
    panel.frame=panelFrame;
    CGFloat textWidth=OCContentMeasure(width,18,OCReadingWidth);
    for(UIView *view in panel.subviews){
        if([view isKindOfClass:[UILabel class]] && view.tag==9640){
            CGRect r=view.frame;
            // iPad prose stays centred, but at a full readable measure
            // instead of the old 284pt phone column.
            r.origin.x=floor((width-textWidth)/2);r.size.width=textWidth;
            if(!CGRectEqualToRect(view.frame,r))view.frame=r;
            UILabel *label=(UILabel *)view;
            if(label.textAlignment!=UITextAlignmentCenter)label.textAlignment=UITextAlignmentCenter;
        }
    }
    if(passwordTabs){
        CGRect r=passwordTabs.frame;
        r.origin.x=12;r.size.width=MIN(width-24,480);
        if(!CGRectEqualToRect(passwordTabs.frame,r))passwordTabs.frame=r;
    }
}
- (void)uploadFile {
    if(!working && [self currentAccount]) [self push:@"fileUpload" data:context title:OCT(@"上传文件",@"Upload file")];
}
- (void)relistFiles {
    [self resign];[self showFiles];
    [tableView setContentOffset:CGPointZero animated:NO];[tableView reloadData];
}
- (void)fileSaved:(NSString *)name {
    if(!fileIndex)return;
    for(NSMutableDictionary *entry in [fileIndex allValues]) {
        if([name hasPrefix:attachmentPrefix(number(miniAccount),number([entry objectForKey:@"media_id"]))])
            [entry setObject:[NSNumber numberWithBool:YES] forKey:@"saved"];
    }
    [self showFiles];[tableView reloadData];
}
- (void)showFiles {
    if(!loaded)return;
    [self resetEntries];
    NSInteger kind=fileKind.selectedSegmentIndex;
    BOOL bySize=fileOrder.selectedSegmentIndex==1;
    NSArray *sort=[NSArray arrayWithObjects:[[[NSSortDescriptor alloc] initWithKey:bySize?@"size":@"seq" ascending:NO] autorelease],[[[NSSortDescriptor alloc] initWithKey:@"seq" ascending:NO] autorelease],nil];
    if(bySize)[self section:OCT(@"已加载的文件 · 从大到小",@"Loaded files · Largest first")];
    NSUInteger count=0;
    for(NSDictionary *file in [[fileIndex allValues] sortedArrayUsingDescriptors:sort]) {
        BOOL saved=number([file objectForKey:@"saved"]),expired=number([file objectForKey:@"expired"]);
        if((hideExpired.on && expired) || (kind==5?!saved:(kind && kind!=number([file objectForKey:@"category"]))))continue;
        NSString *size=fileSize(number([file objectForKey:@"size"]));
        NSString *state=saved?(expired?OCT(@"本地副本 · 已过期",@"Local copy · Expired"):OCT(@"已下载",@"Saved")):(expired?OCT(@"已过期",@"Expired"):field(file,@"sender_name"));
        [self row:field(file,@"filename") detail:[state length]?[NSString stringWithFormat:@"%@ · %@",size,state]:size to:expired && !saved?nil:@"!file" data:file];
        count++;
    }
    if(filesMore)[self link:OCT(@"加载更多文件",@"Load more files") to:@"+" data:nil];
    listHint(tableView,count?nil:(filesMore?OCT(@"本页没有匹配文件，可加载更多",@"No matches on this page. Load more."):OCT(@"暂无匹配文件",@"No files found")));
}
- (void)indexFiles:(NSDictionary *)result {
    NSArray *items=[result objectForKey:@"files"] ?: [result objectForKey:@"items"] ?: [result objectForKey:@"messages"];
    if(![items isKindOfClass:[NSArray class]]){listHint(tableView,OCT(@"服务器未提供文件列表",@"Missing file list"));return;}
    if(!more)[fileIndex removeAllObjects];
    long long oldest=LLONG_MAX;
    NSString *dir=[OCDataRoot() stringByAppendingPathComponent:@"Documents"];
    // Index the directory once per page, never once per row.
    NSMutableSet *savedIDs=[NSMutableSet set];
    NSString *prefix=[NSString stringWithFormat:@"media-%lld-",number(miniAccount)];
    for(NSString *candidate in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL]){
        if(![candidate hasPrefix:prefix])continue;
        long long mid=number([candidate substringFromIndex:[prefix length]]);
        if(mid>0 && [candidate hasPrefix:attachmentPrefix(number(miniAccount),mid)] &&
           regularAttachment([dir stringByAppendingPathComponent:candidate]))
            [savedIDs addObject:[NSNumber numberWithLongLong:mid]];
    }
    for(id raw in items){
        if(!record(raw))continue;
        long long seq=number([raw objectForKey:@"seq"] ?: [raw objectForKey:@"message_id"]);
        long long mid=number([raw objectForKey:@"media_id"]);
        if(seq>0)oldest=MIN(seq,oldest);
        if(mid<=0)continue;
        NSMutableDictionary *file=[NSMutableDictionary dictionaryWithDictionary:raw];
        [file setObject:[context objectForKey:@"chat_id"] forKey:@"chat_id"];
        long long expiry=number([raw objectForKey:@"expires_at"]);
        if(expiry>100000000000LL)expiry/=1000;
        if(![raw objectForKey:@"expired"] && expiry>0 && expiry<=(long long)(uint32_t)[NSDate timeIntervalSinceReferenceDate]+978307200LL)
            [file setObject:[NSNumber numberWithBool:YES] forKey:@"expired"];
        [file setObject:[NSNumber numberWithLongLong:seq] forKey:@"seq"];
        [file setObject:[NSNumber numberWithLongLong:number([raw objectForKey:@"size"] ?: [raw objectForKey:@"file_size"])] forKey:@"size"];
        NSString *name=firstText(raw,@"filename name file_name");
        if(name)[file setObject:name forKey:@"filename"];
        name=attachmentName(file);
        [file setObject:name forKey:@"filename"];
        int cat=attachmentCategory(name,field(raw,@"mime"));
        [file setObject:[NSNumber numberWithInt:cat] forKey:@"category"];
        [file setObject:[NSNumber numberWithBool:[savedIDs containsObject:[NSNumber numberWithLongLong:mid]]] forKey:@"saved"];
        [fileIndex setObject:file forKey:[NSString stringWithFormat:@"%lld:%lld",seq,mid]];
    }
    filesMore=oldest!=LLONG_MAX && (!before || oldest<number(before)) && ([result objectForKey:@"has_more"]?number([result objectForKey:@"has_more"]):[items count]>=20);
    if(filesMore){[before release];before=[[NSNumber alloc] initWithLongLong:oldest];}
    [self showFiles];
}
- (void)configure {
    if([route isEqual:@"miniHub"] || [route isEqual:@"themes"]) {
        themeHub=[route isEqual:@"themes"];
        if(themeHub){[route release];route=@"myThemes";}
        miniTabs=[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:OCT(@"我的",@"Me"),OCT(@"商店",@"Store"),nil]];
        miniTabs.segmentedControlStyle=UISegmentedControlStyleBar;
        miniTabs.frame=CGRectMake(0,0,142,30); miniTabs.selectedSegmentIndex=0;
        [miniTabs addTarget:self action:@selector(changeMini) forControlEvents:UIControlEventValueChanged];
        self.navigationItem.titleView=miniTabs;
        if(themeHub)[self myThemes];else [self miniHome];return;
    }
    if([route isEqual:@"fileUpload"]) {
        self.tableView.tableHeaderView=backgroundHint(OCT(@"点按文件发送到当前会话\nDocuments/Files · 单个文件最大 8 MB",@"Tap to send to this chat\nDocuments/Files · Max 8 MB"));
        for(NSDictionary *entry in [owner localAttachments:YES])
            [self row:field(entry,@"title") detail:field(entry,@"preview") to:@"!fileUpload" data:entry];
        return;
    }
    if([route isEqual:@"miniImport"]) {
        NSString *dir=miniFiles(miniAccount);
        self.tableView.tableHeaderView=backgroundHint([NSString stringWithFormat:OCT(@"将 .cip 存入 Documents/%@\n或从聊天下载，单个安装包最大 2 MB",@"Save .cip to Documents/%@\nor download in chat · Max 2 MB"),[dir lastPathComponent]]);
        for(NSString *folder in [NSArray arrayWithObjects:dir,[dir stringByDeletingLastPathComponent],nil]) {
            for(NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:NULL]) {
                if(![folder isEqual:dir] && ![file hasPrefix:[NSString stringWithFormat:@"media-%@-",miniAccount]])continue;
                if([[[file pathExtension] lowercaseString] isEqual:@"cip"]) [self link:file to:@"miniFile" data:pair(@"path",[folder stringByAppendingPathComponent:file])];
            }
        }
        return;
    }
    if([route isEqual:@"downloads"]) {
        listPending(tableView);
        [NSThread detachNewThreadSelector:@selector(scanDownloads:) toTarget:self withObject:[context objectForKey:@"account"]];
        return;
    }
    NSDictionary *info=[owner serviceAccount], *person=record([info objectForKey:@"user"]) ?: info;

    if([route isEqual:@"recover"]) {
        [self link:OCT(@"找回账号",@"Find account") to:@"auth.recoverAccount" data:nil];
        [self link:OCT(@"重置密码",@"Reset password") to:@"auth.resetPassword" data:nil];
    } else if([route isEqual:@"security"]) {
        [self section:OCT(@"账号状态",@"Account status")];
        id reputation=[person objectForKey:@"reputation_score"] ?: [info objectForKey:@"reputation_score"];
        [self row:OCT(@"信誉分",@"Reputation") detail:plainValue(reputation) ?: OCT(@"查看变动记录",@"View history") to:@"scoreHistory" data:nil];
        if(plainValue(reputation)){
            long long delta=number([info objectForKey:@"score_delta"]);
            if(delta)[self row:OCT(@"最近一次变动（本机）",@"Last change on this device") detail:[NSString stringWithFormat:@"%+lld",delta] to:nil data:nil];
        }
        id until=[info objectForKey:@"muted_until"] ?: [person objectForKey:@"muted_until"];
        if(plainValue(until)){
            long long seconds=number(until);if(seconds>100000000000LL)seconds/=1000;
            BOOL muted=seconds<0 || seconds>(long long)[[NSDate date] timeIntervalSince1970];
            NSString *status=muted?OCT(@"已禁言",@"Muted"):OCT(@"未禁言",@"Not muted");
            if(muted && seconds>0 && seconds<4102444800LL){
                NSDateFormatter *fmt=[[[NSDateFormatter alloc] init] autorelease];fmt.dateFormat=@"yyyy-MM-dd HH:mm";
                status=[NSString stringWithFormat:OCT(@"禁言至 %@",@"Muted until %@"),[fmt stringFromDate:[NSDate dateWithTimeIntervalSince1970:(uint32_t)seconds]]];
            }
            [self row:OCT(@"禁言状态",@"Mute status") detail:status to:nil data:nil];
            NSString *reason=field(info,@"mute_reason") ?: field(person,@"mute_reason");
            if(muted && reason)[self row:OCT(@"原因",@"Reason") detail:reason to:nil data:nil];
        }
        [self section:nil];
        [self link:OCT(@"黑名单",@"Blocked users") to:@"blocks.list" data:nil];
        [self row:OCT(@"在线状态",@"Status") detail:myStatus(person) to:@"!status" data:nil];
        NSMutableDictionary *state=[NSMutableDictionary dictionaryWithDictionary:info ?: [NSDictionary dictionary]];
        for(NSString *key in [NSArray arrayWithObjects:@"auto_accept_group_invite",@"show_checkin_streak",nil]){
            if([person objectForKey:key])[state setObject:[person objectForKey:key] forKey:key];
        }
        [baseline release];baseline=[state copy];
        [self privacyRows:state];
        if(!plainValue([state objectForKey:@"auto_accept_group_invite"]) || !plainValue([state objectForKey:@"show_checkin_streak"])) readMethod=@"users.me";
        [self section:OCT(@"登录保护",@"Sign-in security")];
        [self link:OCT(@"绑定邮箱",@"Link email") to:@"users.bindEmail" data:nil];
        [self link:OCT(@"修改密码",@"Change password") to:@"auth.changePassword" data:nil];
        [self section:nil];
        [self link:OCT(@"注销账号",@"Delete account") to:@"users.deleteAccount" data:nil];
    } else if([route isEqual:@"auth.register"]) {
        [self section:OCT(@"账号信息",@"Account info")];
        [self edit:@"username" hint:OCT(@"用户名",@"Username") optional:NO];
        [self edit:@"nickname" hint:OCT(@"昵称（选填）",@"Nickname (optional)") optional:YES];
        [self edit:@"password" hint:OCT(@"密码",@"Password") optional:NO];
        [self edit:@"repeat_password" hint:OCT(@"确认密码",@"Confirm password") optional:NO];
        [self mail:@"register"];
        [self form:@"auth.register" params:[NSDictionary dictionaryWithObjectsAndKeys:[[UIDevice currentDevice] model],@"model",[[UIDevice currentDevice] systemVersion],@"os_version",@"1.0.0-ocnext",@"client_version",nil] button:OCT(@"注册并登录",@"Sign up and sign in") destructive:NO];
    } else if([route isEqual:@"auth.changePassword"] || [route isEqual:@"emailChange"] || [route isEqual:@"auth.resetPassword"]) {
        BOOL reset=[route isEqual:@"auth.resetPassword"], old=[route isEqual:@"auth.changePassword"];
        if(!reset && !passwordTabs){
            passwordTabs=[[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:OCT(@"当前密码",@"Current password"),OCT(@"邮箱验证码",@"Email code"),nil]] autorelease];
            passwordTabs.frame=CGRectMake(12,y,296,34);y+=42;passwordTabs.selectedSegmentIndex=0;
            [passwordTabs addTarget:self action:@selector(passwordMethod:) forControlEvents:UIControlEventValueChanged];[panel addSubview:passwordTabs];
        }
        if(old) [self edit:@"old_password" hint:OCT(@"当前密码",@"Current password") optional:NO]; else [self mail:@"reset_password"];
        [self section:OCT(@"设置新密码",@"Set new password")];
        [self edit:@"new_password" hint:OCT(@"新密码",@"New password") optional:NO];
        [self edit:@"repeat_password" hint:OCT(@"确认新密码",@"Confirm new password") optional:NO];
        [self form:reset?@"auth.resetPassword":@"auth.changePassword" params:reset?nil:pair(@"mode",old?@"old_password":@"email_code") button:self.title destructive:NO];
    } else if([route isEqual:@"users.bindEmail"] || [route isEqual:@"auth.recoverAccount"]) {
        BOOL bind=[route isEqual:@"users.bindEmail"];
        [self mail:bind?@"bind_email":@"recover_account"];
        [self form:bind?@"users.bindEmail":@"auth.recoverAccount" params:nil button:self.title destructive:NO];
    } else if([route isEqual:@"users.deleteAccount"]) {
        [self hint:OCT(@"注销可能永久删除账号及云端数据。仅希望切换账号时，请返回设置退出登录。",@"Deleting your account may erase cloud data forever. To switch accounts, sign out instead.")];
        [self edit:@"password" hint:OCT(@"输入当前密码以确认身份",@"Enter current password") optional:NO];
        [self form:@"users.deleteAccount" params:nil button:OCT(@"永久注销账号",@"Delete permanently") destructive:YES];
    } else if([route isEqual:@"blocks.list"]) {
        readMethod=@"blocks.list";
        UISegmentedControl *add=[self control:OCT(@"按旧号添加",@"Block by ID") action:@selector(addBlock) red:NO];
        add.tintColor=[UIColor colorWithWhite:.22 alpha:1]; [(UILabel *)[add viewWithTag:708] setTextColor:[UIColor whiteColor]];
    } else if([route isEqual:@"blocks.add"] || [route isEqual:@"blocks.remove"]) {
        BOOL add=[route isEqual:@"blocks.add"];
        if(!number([context objectForKey:@"user_id"])) [self edit:@"uid_code" hint:OCT(@"对方的旧号",@"OldChat ID") optional:NO];
        else [self hint:[NSString stringWithFormat:@"%@ · UID %@",self.title,[context objectForKey:@"user_id"]]];
        [self form:add?@"blocks.add":@"blocks.remove" params:context button:add?OCT(@"加入黑名单",@"Block"):OCT(@"移出黑名单",@"Unblock") destructive:add];
    } else if([route isEqual:@"workbench"]) {
        readMethod=@"report.stats";
    } else if([route isEqual:@"court"]){
        readMethod=@"court.cases";
        courtTabs=[[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:OCT(@"公审",@"Open"),OCT(@"待复审",@"Review"),OCT(@"已结案",@"Closed"),nil]] autorelease];
        courtTabs.segmentedControlStyle=UISegmentedControlStyleBar;
        courtTabs.frame=CGRectMake(0,0,170,30);courtTabs.selectedSegmentIndex=0;
        [courtTabs addTarget:self action:@selector(showCourtTab:) forControlEvents:UIControlEventValueChanged];
        self.navigationItem.titleView=courtTabs;
    } else if([route isEqual:@"courtCase"])readMethod=@"court.detail";
    else if([route isEqual:@"coinHistory"])readMethod=@"me.coinLedger";
    else if([route isEqual:@"scoreHistory"])readMethod=@"me.reputation";
    else if([route isEqual:@"momentInbox"])readMethod=@"moments.notifications";
    else if([route isEqual:@"queue"]) readMethod=@"report.queue";
    else if([route isEqual:@"logs"]) readMethod=@"report.logs";
    else if([route isEqual:@"audit"]) readMethod=@"report.audit.queue";
    else if([route isEqual:@"appeals"]) readMethod=@"report.appeal.queue";
    else if([route isEqual:@"clients"]) readMethod=@"clients.review.queue";
    else if([route isEqual:@"auditDetail"]) readMethod=@"report.audit.detail";
    else if([route isEqual:@"review"] || [route isEqual:@"receipt"]) readMethod=@"report.detail";
    else if([route isEqual:@"appealDetail"] || [route isEqual:@"clientDetail"]) {
        BOOL appeal=[route isEqual:@"appealDetail"];
        NSString *key=appeal?@"appeal_id":@"client_id";
        [self describeItem:context];
        id identifier=[context objectForKey:key] ?: [context objectForKey:@"id"];
        if(!number(identifier)) return;
        NSString *status=field(context,@"status") ?: field(context,@"queueStatus");
        BOOL live=[status isEqual:@"approved"] && !appeal;
        if(status && ![status isEqual:@"pending"] && !live) return;
        NSString *page=appeal?@"appealDecision":@"clientDecision";
        for(NSString *decision in (live? [NSArray arrayWithObject:@"takedown"]:[NSArray arrayWithObjects:@"approve",@"reject",nil])) {
            [self link:live?OCT(@"下架客户端",@"Delist client"):([decision isEqual:@"approve"]?OCT(@"通过",@"Approve"):OCT(@"驳回",@"Reject")) to:page data:[NSDictionary dictionaryWithObjectsAndKeys:sidNumber(identifier),key,decision,@"decision",nil]];
        }
    } else if([route isEqual:@"appealDecision"] || [route isEqual:@"clientDecision"]) {
        BOOL appeal=[route isEqual:@"appealDecision"];
        [self edit:appeal?@"reply":@"note" hint:appeal?OCT(@"申诉答复",@"Appeal response"):OCT(@"审核说明",@"Review notes") optional:NO];
        [self form:appeal?@"report.appeal.decide":@"clients.review.decide" params:context button:self.title destructive:YES];
    } else if([route isEqual:@"claim"] || [route isEqual:@"release"]) {
        [self hint:[NSString stringWithFormat:OCT(@"举报编号 %@",@"Report %@"),[context objectForKey:@"report_id"]]];
        [self form:[route isEqual:@"claim"]?@"report.claim":@"report.release" params:context button:self.title destructive:NO];
    } else if([route isEqual:@"decision"] || [route isEqual:@"auditDecision"]) {
        BOOL audit=[route isEqual:@"auditDecision"];
        [self edit:@"note" hint:OCT(@"处理说明",@"Decision notes") optional:NO];
        if([field(context,@"action") isEqual:@"override"] || [field(context,@"result") isEqual:@"resolve"]) {
            NSArray *keys=[@"warn mute ban delete_content kick_member dissolve_group restrict_file restrict_avatar restrict_moment restrict_image restrict_red_packet" componentsSeparatedByString:@" "];
            NSArray *labels=[OCT(@"警告 禁言 封禁 删除内容 移出群聊 解散群聊 限制文件 限制头像 限制动态 限制图片 限制红包",@"Warn Mute Ban Delete Kick Disband Files Avatar Posts Images Packets") componentsSeparatedByString:@" "];
            [self section:OCT(@"处理措施",@"Actions")];
            for(NSUInteger i=0;i<[keys count];i++) [self toggle:[keys objectAtIndex:i] title:[labels objectAtIndex:i]];

            [self edit:@"restrict_hours" hint:OCT(@"限制时长（小时）",@"Restriction (hours)") optional:YES];[self durationChanged];
        }
        [self form:audit?@"report.audit.decide":@"report.decide" params:context button:self.title destructive:YES];
    } else if([route isEqual:@"groups"]) { readMethod=@"chats.discover"; [self searchFor:OCT(@"搜索公开群聊",@"Search public groups")]; }
    else if([route isEqual:@"friendRequests"]){
        inboxCache=[[NSMutableDictionary alloc] init];
        NSMutableArray *names=[NSMutableArray arrayWithObject:OCT(@"好友",@"Friends")];
        [names addObject:OCT(@"入群",@"Join")];
        if(showInviteSegment(info))[names addObject:OCT(@"群邀请",@"Invites")];
        requestTabs=[[UISegmentedControl alloc] initWithItems:names];
        requestTabs.segmentedControlStyle=UISegmentedControlStyleBar;
        requestTabs.frame=CGRectMake(0,0,[names count]==3?186:132,30);requestTabs.selectedSegmentIndex=0;
        [requestTabs addTarget:self action:@selector(switchInbox) forControlEvents:UIControlEventValueChanged];
        self.navigationItem.titleView=requestTabs;
        tableView.alwaysBounceVertical=YES;
        self.pageAction=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:owner action:@selector(addContact)] autorelease];
        readMethod=@"friends.requests";
    }
    else if([route isEqual:@"invite"] || [route isEqual:@"request"]) {
        BOOL invite=[route isEqual:@"invite"];
        [self describeItem:context];
        NSString *key=invite?@"invite_id":@"request_id";
        id value=[context objectForKey:key] ?: [context objectForKey:@"id"];
        NSString *status=plainValue([context objectForKey:@"status"]);
        if(number(value)>0 && (!status || [status isEqual:@"pending"] || [status isEqual:@"0"])) {
            for(int i=1;i>=0;i--) [self link:i?OCT(@"接受",@"Accept"):OCT(@"拒绝",@"Decline") to:invite?@"respond":@"reviewRequest"
              data:[NSDictionary dictionaryWithObjectsAndKeys:sidNumber(value),key,[NSNumber numberWithBool:i],@"accept",nil]];
        }
    } else if([route isEqual:@"respond"] || [route isEqual:@"reviewRequest"]) {
        [self hint:[NSString stringWithFormat:OCT(@"%@ · 编号 %@",@"%@ · ID %@"),self.title,firstText(context,@"request_id invite_id")]];
        [self form:[route isEqual:@"respond"]?@"chats.invites.respond":@"chats.reviewJoinRequest" params:context button:self.title destructive:NO];
    } else if([route isEqual:@"files"]) { readMethod=@"messages.listFiles"; [self searchFor:OCT(@"搜索会话文件",@"Search files")];[self fileFilters]; }
    else if([route isEqual:@"plaza"]) {
        readMethod=@"emoji.plaza"; [self searchFor:OCT(@"搜索表情",@"Find stickers")];
        emojiTabs=[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:OCT(@"广场",@"Explore"),OCT(@"我的收藏",@"Favorites"),nil]];
        emojiTabs.frame=CGRectMake(0,0,146,30);emojiTabs.segmentedControlStyle=UISegmentedControlStyleBar;emojiTabs.selectedSegmentIndex=0;
        [emojiTabs addTarget:self action:@selector(emojiSection) forControlEvents:UIControlEventValueChanged];
        self.navigationItem.titleView=emojiTabs;
    }
    else if([route isEqual:@"themeDetail"]) {
        [self describeItem:context];
        [self hint:OCT(@"支持导航栏、聊天背景和气泡配色。主题包需通过校验且不超过 2 MB。",@"Bar, chat and bubble colors. Verified packages up to 2 MB.")];
        submit=[self control:OCT(@"下载并应用配色",@"Download and apply") action:@selector(applyPalette) red:NO];
    }
    else if([route isEqual:@"apps"]) { readMethod=@"miniapp.store"; [self searchFor:OCT(@"搜索小程序",@"Find mini apps")]; }
    else if([route isEqual:@"app"]) readMethod=@"miniapp.get";
    else if([route isEqual:@"detail"]) [self describeItem:context];
    else if([route isEqual:@"open"]) {
        readMethod=@"open.my_apps";
        [self hint:OCT(@"应用 ID 可关联小程序。密钥仅供服务端使用，请勿写入安装包。",@"Link a mini app by ID. Keep secrets on your server.")];
    }
    else if([route isEqual:@"create"]) {
        [self edit:@"name" hint:OCT(@"应用名称",@"App name") optional:NO];
        [self edit:@"app_id" hint:OCT(@"小程序应用 ID",@"Mini app ID") optional:NO];
        [self edit:@"redirect_uri" hint:OCT(@"HTTPS 回调地址（选填）",@"HTTPS callback (optional)") optional:YES];
        [self form:@"open.create_app" params:nil button:OCT(@"创建应用",@"Create app") destructive:NO];
    } else if([route isEqual:@"developer"]) {
        [self describeItem:context];
        NSDictionary *client=pair(@"client_id",field(context,@"client_id"));
        if([client count]) {
            [self link:OCT(@"重置应用密钥",@"Reset secret") to:@"rotate" data:client];
            [self link:OCT(@"删除应用",@"Delete app") to:@"deleteApp" data:client];
        }
    } else if([route isEqual:@"rotate"] || [route isEqual:@"deleteApp"]) {
        [self hint:field(context,@"client_id")];
        [self form:[route isEqual:@"rotate"]?@"open.reset_secret":@"open.delete_app" params:context button:self.title destructive:YES];
    }
}
#include "ServiceDetails.inc"
- (void)render:(NSDictionary *)result {
    if(!more) {
        [self resetEntries];
        if(tableView.tableHeaderView.tag==2911)tableView.tableHeaderView=nil;
        listHint(tableView,nil);
    }
    loaded=YES;
    if([route isEqual:@"courtCase"]){[self renderCourtCase:result];return;}
    if(courtTabs || [route isEqual:@"momentInbox"] || [route isEqual:@"coinHistory"] || [route isEqual:@"scoreHistory"]){[self renderAccountList:result];return;}
    if(fileIndex){[self indexFiles:result];return;}
    if([route isEqual:@"app"]) {
        NSDictionary *item=record([result objectForKey:@"item"]) ?: result;
        [miniInfo release];miniInfo=[item copy];
        NSNumber *ident=sidNumber([item objectForKey:@"id"] ?: [context objectForKey:@"id"]);
        NSDictionary *cached=[NSDictionary dictionaryWithContentsOfFile:miniIndex(miniAccount,ident)];
        NSString *sha=firstText(item,@"pkg_sha256 sha256");
        BOOL update=!cached || (sha?![[sha lowercaseString] isEqual:field(cached,@"sha256")]:![field(cached,@"version") isEqual:plainValue([item objectForKey:@"version"])]);
        if(update && cached) [self link:OCT(@"打开本机版本",@"Open installed") to:@"miniInstalled" data:pair(@"id",ident)];
        submit=[self control:update?(cached?OCT(@"更新并打开",@"Update and open"):OCT(@"下载并打开",@"Get and open")):OCT(@"打开",@"Open") action:update?@selector(miniInstallAction):@selector(miniOpenAction) red:NO];
        if([field(item,@"app_id") length]) [self link:OCT(@"分享给朋友",@"Share") to:@"!shareMini" data:item];
        [self describeItem:item];
    }
    else if([route isEqual:@"review"] || [route isEqual:@"receipt"] || [route isEqual:@"auditDetail"]) {
        NSDictionary *item=record([result objectForKey:@"report"]) ?: result;
        [self describeItem:item];
        NSNumber *rid=[context objectForKey:@"report_id"];
        if(![item count] || !number(rid) || (number([item objectForKey:@"report_id"]) && number([item objectForKey:@"report_id"])!=number(rid))) return;
        if([route isEqual:@"review"] && !number([item objectForKey:@"locked"])) {
            NSString *state=field(item,@"status");
            if([state isEqual:@"processing"]) {
                [self link:OCT(@"释放认领",@"Release") to:@"release" data:context];
                [self link:OCT(@"举报成立",@"Uphold report") to:@"decision" data:[NSDictionary dictionaryWithObjectsAndKeys:rid,@"report_id",@"resolve",@"result",nil]];
                [self link:OCT(@"驳回举报",@"Reject report") to:@"decision" data:[NSDictionary dictionaryWithObjectsAndKeys:rid,@"report_id",@"reject",@"result",nil]];
            } else if(![state isEqual:@"resolved"] && ![state isEqual:@"rejected"]) [self link:OCT(@"认领举报",@"Claim report") to:@"claim" data:context];
        }
        if([route isEqual:@"auditDetail"] && ![field(item,@"audit_status") isEqual:@"done"]) {
            for(NSString *action in [NSArray arrayWithObjects:@"approve",@"revoke",@"override",nil])
                [self link:[action isEqual:@"approve"]?OCT(@"维持原决定",@"Uphold decision"):([action isEqual:@"revoke"]?OCT(@"撤销原决定",@"Reverse decision"):OCT(@"变更处罚",@"Change penalty")) to:@"auditDecision" data:[NSDictionary dictionaryWithObjectsAndKeys:rid,@"report_id",action,@"action",nil]];
        }
    } else {
        NSArray *list=nil;
        for(NSString *key in [@"items invites requests users files apps reports logs appeals clients themes" componentsSeparatedByString:@" "]) {
            id value=[result objectForKey:key]; if([value isKindOfClass:[NSArray class]]) { list=value; break; }
        }


        if(emojiTabs)list=plazaItems(result);
        if([route isEqual:@"open"]) {
            [self row:OCT(@"小程序开发文档",@"Developer docs") detail:@"oc.mcl0.cn/miniapp · Safari" to:@"miniWeb" data:nil];
            [self section:OCT(@"我的应用",@"My apps")];
            [self control:OCT(@"创建应用",@"Create app") action:@selector(newOpenApp) red:NO];
        }
        if(![list isKindOfClass:[NSArray class]]) {
            if([route isEqual:@"invites"] && ![result count]) list=[NSArray array];
            else { listHint(tableView,OCT(@"服务器未提供列表",@"List unavailable"));return; }
        }
        if(more && [[[entries lastObject] objectForKey:@"next"] isEqual:@"+"]) [entries removeLastObject];

        for(NSDictionary *row in list) {
            if(!record(row)) continue;
            NSDictionary *item=[route isEqual:@"apps"]?row:(record([row objectForKey:@"user"]) ?: row);
            NSString *title=firstText(item,@"nickname display_name group_name name client_name title username target_user_name summary action app_id") ?: OCT(@"详情",@"Details");
            NSString *detail=firstText(item,@"uid_code reason summary description detail inviter_name owner_name bio announcement");
            NSString *next=@"detail";
            NSMutableDictionary *data=[NSMutableDictionary dictionaryWithDictionary:item];
            [data removeObjectForKey:@"client_secret"];
            long long mid=mediaID(item,@"avatar_media_id",@"avatar_url");
            id ident=[item objectForKey:@"user_id"] ?: [item objectForKey:@"uid"];
            if([route isEqual:@"friendRequests"]) {
                NSNumber *identifier=sidNumber([row objectForKey:@"id"] ?: [row objectForKey:@"request_id"]);
                NSString *state=plainValue([row objectForKey:@"status"]);
                if(number(identifier)<=0 || (state && ![state isEqual:@"0"] && ![state isEqual:@"pending"])) continue;
                NSDictionary *person=record([row objectForKey:@"from_user"]) ?: item;
                title=firstText(person,@"nickname username") ?: OCT(@"用户",@"User");
                detail=firstText(row,@"message reason note") ?: OCT(@"申请添加你为好友",@"Wants to add you");
                data=[NSMutableDictionary dictionaryWithDictionary:pair(@"request_id",identifier)];
                mid=mediaID(person,@"avatar_media_id",@"avatar_url");
                [data setObject:[NSNumber numberWithLongLong:mid] forKey:@"_avatar"];
                next=@"friendReply";
            } else if([route isEqual:@"blocks.list"]) {
                next=number(ident)>0?@"blocks.remove":nil;
                [data setObject:sidNumber(ident) forKey:@"user_id"];
            } else if([route isEqual:@"groups"]) {
                if(!number([item objectForKey:@"chat_id"])) continue;
                next=@"!group";
            } else if([route isEqual:@"invites"]) {
                NSDictionary *group=record([row objectForKey:@"chat"]) ?: record([row objectForKey:@"group"]);
                title=groupName(group) ?: field(row,@"group_name") ?: groupName(row) ?: OCT(@"群邀请",@"Invites");
                [data addEntriesFromDictionary:row];[data setObject:title forKey:@"group_name"];
                mid=mediaID(group ?: row,@"avatar_media_id",@"avatar_url");
                [data setObject:[NSNumber numberWithLongLong:mid] forKey:@"_avatar"];
                next=@"invite";
            }
            else if([route isEqual:@"requests"]){
                next=@"request";[data addEntriesFromDictionary:row];
                title=firstText(item,@"nickname display_name username") ?: OCT(@"申请人",@"Applicant");
                NSString *reason=field(row,@"reason");
                detail=reason?[NSString stringWithFormat:@"%@ · %@",field(row,@"group_name"),reason]:field(row,@"group_name");
            }
            else if([route isEqual:@"queue"] || [route isEqual:@"audit"]) {
                id rid=[item objectForKey:@"report_id"] ?: [item objectForKey:@"id"];
                if(!number(rid)) continue;
                [data setObject:sidNumber(rid) forKey:@"report_id"];
                next=[route isEqual:@"queue"]?@"review":@"auditDetail";
                title=[NSString stringWithFormat:@"#%@  %@",rid,title];
                detail=[NSString stringWithFormat:@"%@  %@",number([item objectForKey:@"locked"])?OCT(@"他人处理中",@"In review"):serviceState(field(item,@"status")) ?: @"",detail ?: @""];
            } else if([route isEqual:@"appeals"] || [route isEqual:@"clients"]) {
                next=[route isEqual:@"appeals"]?@"appealDetail":@"clientDetail";
                [data setObject:field(context,@"status") ?: @"" forKey:@"queueStatus"];
            } else if([route isEqual:@"plaza"]) {
                title=firstText(item,@"name text") ?: OCT(@"表情",@"Stickers");
                detail=firstText(item,@"owner_name nickname");
                mid=mediaID(item,@"media_id",@"media_url");
                if(mid<=0)mid=mediaID(item,@"media_id",@"url");
                if(mid<=0)mid=mediaID(item,@"media_id",@"image_url");
                if(mid>0) { next=@"!image"; [data setObject:[NSNumber numberWithLongLong:mid] forKey:@"media_id"]; }
            } else if([route isEqual:@"themes"]) {
                next=@"themeDetail";
                detail=[NSString stringWithFormat:@"%@ · %@",field(item,@"owner_name") ?: OCT(@"主题",@"Theme"),fileSize(number([item objectForKey:@"zip_size"]))];
            } else if([route isEqual:@"open"]) next=@"developer";
            else if([route isEqual:@"apps"]){
                mid=applicationIcon(row);
                if(number([row objectForKey:@"id"]) || field(row,@"app_id"))next=@"app";
                [data setObject:[NSNumber numberWithLongLong:mid] forKey:@"_avatar"];
            }
            if(mid>0 || [route isEqual:@"blocks.list"] || [route isEqual:@"groups"] || [route isEqual:@"requests"]) [data setObject:[NSNumber numberWithLongLong:mid] forKey:@"_avatar"];
            [self row:title detail:detail to:next data:data];
        }
        offset+=[list count];
        BOOL canPage=([readMethod hasSuffix:@".queue"] || [route isEqual:@"themes"] || [route isEqual:@"apps"]);
        if(canPage && [list count] && ([result objectForKey:@"has_more"]?number([result objectForKey:@"has_more"]):[list count]>=20))
            [self link:OCT(@"加载更多",@"Load more") to:@"+" data:nil];
    }
    if(requestTabs && number([result objectForKey:@"partial"]))listHint(tableView,OCT(@"部分群聊未刷新",@"Some groups could not refresh"));
    if(![entries count]) {
        NSString *empty=[route isEqual:@"requests"]?OCT(@"暂无入群申请",@"No join requests"):[route isEqual:@"invites"]?OCT(@"暂无群邀请",@"No invitations"):([route isEqual:@"friendRequests"]?OCT(@"暂无好友申请",@"No friend requests"):([query length]?OCT(@"没有匹配的结果",@"No results"):OCT(@"暂无记录",@"No records")));
        if(!tableView.tableFooterView)listHint(tableView,empty);
    }
}
- (BOOL)isRequestInbox {return requestTabs!=nil;}
- (void)scrollViewDidEndDragging:(UIScrollView *)scroll willDecelerate:(BOOL)decelerate {
    if(requestTabs && scroll==tableView && !working &&
       OCFeedPull(scroll.contentOffset.y,scroll.contentSize.height,scroll.bounds.size.height,scroll.contentInset.top,scroll.contentInset.bottom))[self fetch];
}
- (void)switchInbox {
    NSInteger index=requestKind(requestTabs.selectedSegmentIndex,requestTabs.numberOfSegments);
    if(index<0 || index>2)return;
    NSString *tab=index==0?@"friendRequests":(index==1?@"invites":@"requests");
    if([route isEqual:tab])return;
    [route release];route=[tab copy];
    readMethod=index==0?@"friends.requests":(index==1?@"chats.invites.list":@"!joinInbox");
    [self resetEntries];loaded=more=NO;offset=0;
    tableView.tableHeaderView=nil;tableView.tableFooterView=nil;
    NSDictionary *cached=[inboxCache objectForKey:readMethod];
    if(cached)[self render:cached];
    [tableView reloadData];tableView.contentOffset=CGPointZero;
    if(!cached && !working)[self fetch];
}
- (void)loadList {
    if(courtTabs){
        NSInteger selected=courtTabs.selectedSegmentIndex;
        courtTabs.enabled=NO;
        [self perform:readMethod params:[NSDictionary dictionaryWithObjectsAndKeys:selected==0?@"open":(selected==1?@"pending_review":@"closed"),@"status",[NSNumber numberWithInteger:offset],@"offset",[NSNumber numberWithInt:20],@"limit",nil]];
        return;
    }
    if([route isEqual:@"momentInbox"] || [route isEqual:@"coinHistory"] || [route isEqual:@"scoreHistory"]){
        NSMutableDictionary *params=[NSMutableDictionary dictionaryWithObject:[NSNumber numberWithInt:30] forKey:@"limit"];
        if(before)[params setObject:before forKey:@"before_id"];
        [self perform:readMethod params:params];return;
    }
    if(emojiTabs){[self perform:readMethod params:pair(@"q",query ?: @"")];return;}
    NSMutableDictionary *p=[NSMutableDictionary dictionaryWithDictionary:context ?: [NSDictionary dictionary]];
    if([readMethod hasSuffix:@".queue"] || search) {
        [p setObject:[NSNumber numberWithInt:20] forKey:@"limit"];
        if(![route isEqual:@"groups"] && ![route isEqual:@"files"]) [p setObject:[NSNumber numberWithInteger:offset] forKey:@"offset"];
    }
    if(fileIndex)[p setObject:[NSNumber numberWithBool:YES] forKey:@"include_expired"];
    if([route isEqual:@"files"] && before) [p setObject:before forKey:@"before_seq"];
    if([query length]) [p setObject:query forKey:[route isEqual:@"files"]?@"keyword":@"q"];
    if(marketSort)[p setObject:marketHot?@"hot":@"new" forKey:@"sort"];
    if([route isEqual:@"apps"])[p removeObjectForKey:@"account"];
    [self perform:readMethod params:p];
}
- (void)addBlock { if(!working) [self push:@"blocks.add" data:nil title:OCT(@"按旧号添加",@"Block by ID")]; }
- (void)durationChanged {
    BOOL restricted=NO;
    for(NSString *key in toggles)if([key hasPrefix:@"restrict_"] && [[toggles objectForKey:key] isOn])restricted=YES;
    for(NSArray *item in fields){
        NSString *key=[item objectAtIndex:0];if(![key hasSuffix:@"_hours"])continue;
        UITextField *f=[item objectAtIndex:1];
        BOOL enabled=[key isEqual:@"restrict_hours"]?restricted:[[toggles objectForKey:[key substringToIndex:[key length]-6]] isOn];
        if(!enabled){[f resignFirstResponder];f.text=@"";}
        f.enabled=enabled;f.alpha=enabled?1:.5;
    }
}
- (void)passwordMethod:(UISegmentedControl *)control {
    if(working){control.selectedSegmentIndex=[route isEqual:@"emailChange"]?1:0;return;}
    [self resign];
    NSMutableDictionary *keep=[NSMutableDictionary dictionary];
    for(NSArray *item in fields){
        NSString *key=[item objectAtIndex:0];UITextField *f=[item objectAtIndex:1];
        if([key isEqual:@"new_password"] || [key isEqual:@"repeat_password"])[keep setObject:f.text ?: @"" forKey:key];
    }
    [route release];route=[(control.selectedSegmentIndex?@"emailChange":@"auth.changePassword") copy];
    [fields removeAllObjects];[self resetEntries];purpose=nil;writeMethod=nil;[fixed release];fixed=nil;
    [self configure];
    for(NSArray *item in fields)((UITextField *)[item objectAtIndex:1]).text=[keep objectForKey:[item objectAtIndex:0]];
    [tableView reloadData];
}
- (void)privacyRows:(NSDictionary *)state {
    for(NSString *key in [NSArray arrayWithObjects:@"auto_accept_group_invite",@"show_checkin_streak",nil]){
        NSString *title=[key isEqual:@"auto_accept_group_invite"]?OCT(@"自动接受群邀请",@"Auto-accept invites"):OCT(@"展示连续签到天数",@"Show check-in streak");
        [self toggle:key title:title];
        UISwitch *v=[toggles objectForKey:key];v.enabled=plainValue([state objectForKey:key])!=nil;
        [v addTarget:self action:@selector(privacyChanged:) forControlEvents:UIControlEventValueChanged];
    }
}
- (void)privacyChanged:(UISwitch *)sender {
    if(working){[sender setOn:!sender.on animated:ocMotion];return;}
    for(NSString *key in toggles) if([toggles objectForKey:key]==sender) {
        for(UISwitch *v in [toggles allValues]) v.enabled=NO;
        [self perform:[key isEqual:@"show_checkin_streak"]?@"user.update_profile":@"users.updateProfile" params:pair(key,[NSNumber numberWithBool:sender.on])]; return;
    }
}
- (void)fetch {
    if(working || !readMethod) return;
    [inboxCache removeObjectForKey:readMethod];
    [self resign]; if(search && ![(query ?: @"") isEqual:(search.text ?: @"")]) [self.tableView setContentOffset:CGPointZero animated:NO]; more=NO; offset=0;
    [before release]; before=nil; [query release]; query=[search.text copy];
    [self loadList];
}
- (BOOL)currentAccount {
    return ticket?[ticket isEqual:[owner serviceToken]]:[owner serviceToken]==nil;
}
- (void)perform:(NSString *)method params:(NSDictionary *)params {
    if(working || ![self currentAccount]) return;
    working=YES;
    if([method isEqual:@"emoji.publish"])emojiTabs.enabled=NO;
    if(requestTabs && ![method isEqual:readMethod])requestTabs.enabled=NO;
    if(!spinner) spinner=[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite];
    [spinner startAnimating];
    if(!requestTabs)self.pageAction=[[[UIBarButtonItem alloc] initWithCustomView:spinner] autorelease];
    else if(![method isEqual:readMethod])self.pageAction.enabled=NO;
    submit.enabled=NO;
    if(![method isEqual:readMethod] && ![method isEqual:@"auth.sendEmailCode"]) {
        self.navigationItem.hidesBackButton=YES; self.navigationItem.leftBarButtonItem.enabled=NO;
    }
    [NSThread detachNewThreadSelector:@selector(worker:) toTarget:self withObject:[NSArray arrayWithObjects:method,params,nil]];
}
- (void)previewLocalFiles:(NSArray *)files {
    if(!working || more || !self.navigationController || ![self currentAccount])return;
    [self render:[NSDictionary dictionaryWithObjectsAndKeys:files,@"files",[NSNumber numberWithBool:NO],@"has_more",nil]];
    [tableView reloadData];
}
- (void)readLocalFiles:(NSDictionary *)params {
    NSString *path=[OCDataRoot() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/history-%lld.sqlite",number(miniAccount)]];
    if(![[NSFileManager defaultManager] fileExistsAtPath:path])return;
    HistoryStore *store=[[HistoryStore alloc] initWithPath:path error:NULL];
    NSString *word=field(params,@"keyword");
    NSMutableArray *files=[NSMutableArray array];
    long long cursor=0;
    for(int page=0;page<3 && [files count]<20;page++){
        NSAutoreleasePool *batch=[[NSAutoreleasePool alloc] init];
        NSArray *items=[store messagesBefore:cursor chat:number([params objectForKey:@"chat_id"]) limit:100 error:NULL];
        long long next=LLONG_MAX;
        for(NSDictionary *row in [items reverseObjectEnumerator]){
            long long seq=number([row objectForKey:@"seq"]);
            if(seq<=0)continue;
            next=MIN(next,seq);
            if(number([row objectForKey:@"type"])!=4 || isRecalled(row) || number([row objectForKey:@"media_id"])<=0)continue;
            if([word length] && [attachmentName(row) rangeOfString:word options:NSCaseInsensitiveSearch].location==NSNotFound)continue;
            [files addObject:row];if([files count]==20)break;
        }
        BOOL last=[items count]<100 || next==LLONG_MAX || next==cursor;cursor=next;
        [batch drain];if(last)break;
    }
    [store release];
    if([files count]) [self performSelectorOnMainThread:@selector(previewLocalFiles:) withObject:files waitUntilDone:YES];
}
static id approvalFlag(NSDictionary *group){
    return [record([group objectForKey:@"ext"]) objectForKey:@"join_approval"] ?: [group objectForKey:@"join_approval"];
}
static BOOL reviewsGroup(NSDictionary *info,NSDictionary *dialog,long long account){
    NSDictionary *group=record([info objectForKey:@"chat"]) ?: dialog;
    id role=[info objectForKey:@"my_role"] ?: [record([info objectForKey:@"my_member"]) objectForKey:@"role"] ?: [dialog objectForKey:@"role"];
    long long ownerID=number([record([group objectForKey:@"ext"]) objectForKey:@"owner_id"] ?: [group objectForKey:@"owner_user_id"] ?: [group objectForKey:@"owner_id"]);
    if(number([info objectForKey:@"dissolved"]) || number([group objectForKey:@"dissolved"]) || number([dialog objectForKey:@"dissolved"]))return NO;
    return role?(number(role)==1 || number(role)==2):(account>0 && account==ownerID);
}
- (id)joinInbox {
    NSString *dir=[OCDataRoot() stringByAppendingPathComponent:@"Library"];
    NSArray *groups=[NSArray arrayWithContentsOfFile:[dir stringByAppendingPathComponent:[NSString stringWithFormat:@"page-%@-0.plist",miniAccount]]];
    NSMutableArray *all=[NSMutableArray array];NSMutableSet *seen=[NSMutableSet set];
    id failure=nil;
    for(NSDictionary *dialog in groups){
        if(!record(dialog) || number([dialog objectForKey:@"type"])!=2)continue;
        NSNumber *cid=sidNumber([dialog objectForKey:@"chat_id"]);
        if(number(cid)<=0 || [seen containsObject:cid])continue;
        [seen addObject:cid];
        NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[dir stringByAppendingPathComponent:[NSString stringWithFormat:@"detail-%@-group-%@.plist",miniAccount,cid]]];
        if(!reviewsGroup(info,dialog,number(miniAccount)))continue;
        NSDictionary *group=record([info objectForKey:@"chat"]);
        id flag=approvalFlag(group) ?: approvalFlag(info) ?: approvalFlag(dialog);
        @try {
            if(!flag){
                id current=[serviceWire call:@"chats.getInfo" params:pair(@"chat_id",cid) token:ticket];
                if(!record(current)){failure=current;continue;}
                if(!reviewsGroup(current,dialog,number(miniAccount)))continue;
                group=record([current objectForKey:@"chat"]);flag=approvalFlag(group) ?: approvalFlag(current);
            }
            if(!number(flag))continue;
            id reply=[serviceWire call:@"chats.joinRequests" params:pair(@"chat_id",cid) token:ticket];
            NSArray *list=[record(reply) objectForKey:@"requests"];
            if(![list isKindOfClass:[NSArray class]]){failure=reply ?: @"error";continue;}
            for(NSDictionary *row in list){
                if(!record(row))continue;
                NSMutableDictionary *entry=[NSMutableDictionary dictionaryWithDictionary:row];
                [entry setObject:cid forKey:@"chat_id"];
                [entry setObject:groupName(group) ?: groupName(dialog) ?: OCT(@"群聊",@"Group") forKey:@"group_name"];
                [all addObject:entry];
            }
        } @catch(NSException *error){
            failure=[error reason];
            // Permission changes are per group. Transport errors and rate limits affect all groups.
            if(![failure isEqual:@"FORBIDDEN"] && ![failure isEqual:@"CHAT_NOT_FOUND"] &&
               ![failure isEqual:@"NOT_MEMBER"] && ![failure isEqual:@"NOT_ADMIN"])break;
        }
    }
    if(failure && ![all count])return [failure isKindOfClass:[NSString class]]?failure:OCT(@"入群申请未能刷新",@"Could not refresh requests");
    return [NSDictionary dictionaryWithObjectsAndKeys:all,@"requests",[NSNumber numberWithBool:failure!=nil],@"partial",nil];
}
- (void)worker:(NSArray *)work {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSString *method=[work objectAtIndex:0]; NSDictionary *params=[work objectAtIndex:1];
    id result=nil;
    @try {
        if([method isEqual:@"messages.listFiles"] && ![params objectForKey:@"before_seq"])[self readLocalFiles:params];
        if([method isEqual:@"!joinInbox"])result=[self joinInbox];
        else if([method isEqual:@"emoji.publish"]){
            NSNumber *mid=uploadMediaBytes(serviceWire,ticket,[params objectForKey:@"data"],params,YES);
            NSDictionary *submission=emojiRequest(mid,[params objectForKey:@"name"]);
            result=[serviceWire call:method params:submission token:ticket];
        }
        else if([method isEqual:@"!miniImport"]) result=importMini(field(params,@"path"),miniAccount);
        else if([method isEqual:@"!miniRead"] || [method isEqual:@"!miniExport"] || [method isEqual:@"miniapp.publish"]) {
            NSNumber *ident=[params objectForKey:@"id"];
            NSDictionary *pkg=[NSDictionary dictionaryWithContentsOfFile:miniPackage(miniAccount,ident)];
            NSData *bytes=[pkg objectForKey:@"data"];
            if(![bytes isKindOfClass:[NSData class]] || [bytes length]>2097152 || ![miniHash(bytes) isEqual:field(pkg,@"sha256")] || ![ident isEqual:[pkg objectForKey:@"id"]])result=OCT(@"本机安装包损坏，请重新安装",@"Damaged package. Reinstall.");
            else if([method isEqual:@"!miniRead"])result=pkg;
            else if([method isEqual:@"!miniExport"]) {
                NSString *name=[NSString stringWithFormat:@"mini-%@-%@.cip",ident,[field(pkg,@"sha256") substringToIndex:8]];
                NSString *path=[miniFiles(miniAccount) stringByAppendingPathComponent:name];
                if([bytes writeToFile:path atomically:YES])result=pair(@"path",path); else result=OCT(@"导出失败",@"Export failed");
            } else {
                NSNumber *mid=uploadMediaBytes(serviceWire,ticket,bytes,[NSDictionary dictionaryWithObjectsAndKeys:@"application/zip",@"mime",@"miniapp.cip",@"filename",nil],NO);
                result=[serviceWire call:method params:pair(@"pkg_media_id",mid) token:ticket];
            }
        } else result=[serviceWire call:method params:params token:ticket];
        if(record(result) && [result objectForKey:@"ok"] && !number([result objectForKey:@"ok"])) result=field(result,@"error") ?: OCT(@"服务器未确认操作",@"Server did not confirm");
        if([method isEqual:@"theme.download"] && record(result))result=themePalette(serviceWire,result,[params objectForKey:@"theme_id"],ticket,miniAccount);
        if([method isEqual:@"miniapp.download"] && record(result)) {
            NSMutableDictionary *item=[NSMutableDictionary dictionaryWithDictionary:miniInfo];
            NSDictionary *response=record([result objectForKey:@"item"]) ?: result;
            NSString *sha=firstText(response,@"pkg_sha256 sha256") ?: firstText(result,@"pkg_sha256 sha256");
            if(sha) { [item removeObjectForKey:@"pkg_sha256"]; [item setObject:sha forKey:@"sha256"]; }
            [item addEntriesFromDictionary:response];
            NSString *diag=[NSString stringWithFormat:@"hash=%lu ref=%d app=%d bytes=%lld media=%d",(unsigned long)[firstText(item,@"pkg_sha256 sha256") length],field(item,@"pkg_ref")!=nil,field(item,@"app_id")!=nil,number([item objectForKey:@"pkg_size"]),mediaID(item,@"pkg_media_id",@"pkg_ref")>0];
            [diag writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/mini-health.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            result=miniDownload(serviceWire,item,miniAccount,[params objectForKey:@"id"],ticket);
            [[diag stringByAppendingString:record(result)?@" installed":@" failed"] writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/mini-health.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }
    } @catch(NSException *e) { result=[e reason] ?: OCT(@"请求失败",@"Request failed"); }
    NSDictionary *safe=([method isEqual:@"moments.get"] || [method isEqual:@"users.updateProfile"] || [method hasPrefix:@"chats."] || [method isEqual:@"user.update_profile"])?params:[NSDictionary dictionary];
    [self performSelectorOnMainThread:@selector(receive:) withObject:[NSArray arrayWithObjects:method,result ?: OCT(@"服务器未返回结果",@"No response"),safe,nil] waitUntilDone:YES];
    [pool drain];
}
- (void)receive:(NSArray *)envelope {
    courtTabs.enabled=YES;
    NSString *method=[envelope objectAtIndex:0]; id result=[envelope objectAtIndex:1];
    working=NO;
    if(![self currentAccount] || !self.navigationController)return;
    submit.enabled=YES;
    [spinner stopAnimating]; self.navigationItem.hidesBackButton=NO; self.navigationItem.leftBarButtonItem.enabled=YES;
    BOOL customAction=requestTabs || emojiTabs || fileIndex || (miniTabs && miniTabs.selectedSegmentIndex==0 && [route isEqual:@"miniHub"]);
    if(!customAction)self.pageAction=readMethod?[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(fetch)] autorelease]:nil;
    if(emojiTabs){
        emojiTabs.enabled=YES;[self emojiButtons];
        if([method isEqual:@"emoji.publish"] && record(result)){
            if([self currentAccount] && self.navigationController){[owner notify:OCT(@"投稿已提交",@"Submitted") message:nil];search.text=@"";[self fetch];}
            return;
        }
    }
    if(fileIndex) self.pageAction=[[[UIBarButtonItem alloc] initWithTitle:OCT(@"上传",@"Upload") style:UIBarButtonItemStyleBordered target:self action:@selector(uploadFile)] autorelease];
    if(requestTabs){
        requestTabs.enabled=YES;self.pageAction.enabled=YES;
        if([method isEqual:@"friends.requests"] || [method isEqual:@"chats.invites.list"] || [method isEqual:@"!joinInbox"]){
            if(record(result) && !number([result objectForKey:@"partial"]))[inboxCache setObject:result forKey:method];
            else [inboxCache removeObjectForKey:method];
            if(![method isEqual:readMethod]){if(!loaded)[self fetch];return;}
        }
    }
    if(miniTabs && miniTabs.selectedSegmentIndex==0 && [route isEqual:@"miniHub"])[self miniHome];
    if([route isEqual:@"security"] && [method isEqual:@"users.me"] && record(result)){
        NSDictionary *person=record([result objectForKey:@"user"]);
        NSMutableDictionary *changes=[NSMutableDictionary dictionary];
        for(NSString *key in toggles){
            id value=[result objectForKey:key] ?: [person objectForKey:key];
            if(plainValue(value)){
                [changes setObject:value forKey:key];UISwitch *v=[toggles objectForKey:key];
                v.on=number(value)!=0;v.enabled=YES;
            }
        }
        if([changes count]){
            NSMutableDictionary *state=[NSMutableDictionary dictionaryWithDictionary:baseline];
            [state addEntriesFromDictionary:changes];[baseline release];baseline=[state copy];
            [owner finishService:@"users.updateProfile" result:[NSDictionary dictionary] params:changes];
        }
        return;
    }
    if([route isEqual:@"security"] && ([method isEqual:@"user.update_profile"] || [method isEqual:@"users.updateProfile"])) {
        NSDictionary *changes=[envelope objectAtIndex:2];
        for(NSString *key in toggles) {
            UISwitch *v=[toggles objectForKey:key]; v.enabled=plainValue([baseline objectForKey:key])!=nil;
            if(!record(result)) v.on=number([baseline objectForKey:key])!=0;
        }
        if(record(result)) {
            NSMutableDictionary *state=[NSMutableDictionary dictionaryWithDictionary:baseline];
            [state addEntriesFromDictionary:changes]; [baseline release]; baseline=[state copy];
            [owner networkChanged:NO]; [owner finishService:method result:result params:changes]; return;
        }
    }
    if(!record(result)) {
        if([result isEqual:miniUnsupported]) { [owner notify:miniUnsupported message:nil];return; }
        BOOL offline=ocOffline(result);
        if(offline) { [owner networkChanged:YES]; ocNetworkTitle(self.navigationItem,YES); }
        if([method isEqual:readMethod] && !loaded && (![entries count] || [field([entries objectAtIndex:0],@"next") isEqual:@"retry"])) {
            [self resetEntries];
            [self row:OCT(@"点按重试",@"Tap to retry") detail:ocReason(result) to:@"retry" data:nil];
            [self.tableView reloadData]; return;
        }
        if(!offline && self.navigationController.topViewController==self) [owner notify:OCT(@"操作未完成",@"Action incomplete") message:result];
        return;
    }
    if([method isEqual:@"moments.notifications"] && !reportedInbox && !before &&
       self.navigationController.topViewController==self && [[result objectForKey:@"items"] isKindOfClass:[NSArray class]]){
        reportedInbox=YES;[owner finishService:@"!inboxVisible" result:nil params:nil];
    }
    if([method isEqual:@"moments.get"] && [route isEqual:@"momentInbox"]){
        if(self.navigationController.topViewController==self)
            [owner finishService:@"!notificationDetail" result:result params:[envelope objectAtIndex:2]];
        return;
    }
    if([method isEqual:@"theme.download"]){
        NSMutableDictionary *palette=[NSMutableDictionary dictionaryWithDictionary:result];
        NSString *key=[[context objectForKey:@"id"] description];
        if(![key length])return;
        [palette setObject:key forKey:@"_id"];[palette setObject:field(context,@"name") ?: self.title ?: key forKey:@"_name"];
        NSMutableDictionary *all=[NSMutableDictionary dictionaryWithDictionary:[NSDictionary dictionaryWithContentsOfFile:[self themesPath]] ?: [NSDictionary dictionary]];
        [all setObject:palette forKey:key];
        if(!saveCache(all,[self themesPath])){[owner notify:OCT(@"主题保存失败",@"Cannot save theme") message:nil];return;}
        [owner finishService:@"!palette" result:palette params:nil];return;
    }
    if([method isEqual:@"report.stats"]){
        NSDictionary *stats=record([result objectForKey:@"stats"]) ?: result;
        [self resetEntries];
        [self section:OCT(@"举报处理",@"Reports")];
        [self link:OCT(@"待认领举报",@"Open reports") to:@"queue" data:pair(@"scope",@"open")];
        [self link:OCT(@"我的认领",@"My cases") to:@"queue" data:pair(@"scope",@"mine")];
        [self link:OCT(@"已处理举报",@"Resolved reports") to:@"queue" data:pair(@"scope",@"handled")];
        if(reportAccess(result,@"is_super_auditor")) {
        [self section:OCT(@"复审",@"Review")];
        [self link:OCT(@"待复审",@"Awaiting review") to:@"audit" data:pair(@"scope",@"pending")];
        [self link:OCT(@"已复审",@"Reviewed") to:@"audit" data:pair(@"scope",@"done")];
        }
        if(reportAccess(result,@"can_review_appeals")){
        [self section:OCT(@"申诉",@"Appeals")];
        [self link:OCT(@"待处理申诉",@"Pending appeals") to:@"appeals" data:pair(@"status",@"pending")];
        [self link:OCT(@"全部申诉",@"All appeals") to:@"appeals" data:pair(@"status",@"")];
        }
        [self section:OCT(@"客户端上架",@"Client review")];
        [self link:OCT(@"客户端待审核",@"Pending clients") to:@"clients" data:pair(@"status",@"pending")];
        [self link:OCT(@"已上架客户端",@"Listed clients") to:@"clients" data:pair(@"status",@"approved")];
        [self link:OCT(@"已驳回客户端",@"Rejected clients") to:@"clients" data:pair(@"status",@"rejected")];
        [self section:@""];
        [self link:OCT(@"操作日志",@"Activity log") to:@"logs" data:nil];
        [tableView reloadData];
        NSMutableArray *lines=[NSMutableArray array];
        for(NSString *key in [[stats allKeys] sortedArrayUsingSelector:@selector(compare:)]){
            NSString *v=plainValue([stats objectForKey:key]);if(v)[lines addObject:[NSString stringWithFormat:@"%@  %@",serviceState(key),v]];
        }
        tableView.tableHeaderView=[lines count]?backgroundHint([lines componentsJoinedByString:@"  ·  "]):nil;loaded=YES;return;
    }
    if([method isEqual:@"friends.respond"]) { [owner finishService:method result:result params:nil];[self fetch];return; }
    if([method isEqual:@"!miniExport"]) { [owner notify:OCT(@"已导出",@"Exported") message:field(result,@"path")];return; }
    if([method isEqual:@"miniapp.publish"]) { [owner notify:OCT(@"提交成功",@"Submitted") message:number([result objectForKey:@"updated"])?OCT(@"商店版本已更新",@"Store version updated"):OCT(@"请在商店查看发布状态",@"Check status in the store")];return; }
    if([method isEqual:@"miniapp.download"] || [method isEqual:@"!miniImport"] || [method isEqual:@"!miniRead"]) {
        if([method isEqual:@"miniapp.download"]) { [self render:pair(@"item",miniInfo)]; [tableView reloadData]; }
        if(self.navigationController.topViewController==self)[self showMini:result]; return;
    }
    ocNetworkTitle(self.navigationItem,NO);
    [owner networkChanged:NO];
    if([method isEqual:readMethod]) {
        if(marketSort && !more && ![query length]){
            if(!marketPages)marketPages=[[NSMutableDictionary alloc] init];
            [marketPages setObject:result forKey:[NSNumber numberWithBool:marketHot]];
        }
        [self render:result]; [self.tableView reloadData];
        if([method isEqual:@"friends.requests"] && [[result objectForKey:@"requests"] isKindOfClass:[NSArray class]]) [owner finishService:method result:result params:nil];
        if(!more && loaded && self.tableView.contentOffset.y<0) [self.tableView setContentOffset:CGPointZero animated:NO];
        return;
    }
    if([method isEqual:@"auth.sendEmailCode"]) { [owner notify:OCT(@"验证码已发送",@"Code sent") message:OCT(@"请检查邮箱。",@"Check your email.")]; return; }
    if([method isEqual:@"auth.register"] || [method isEqual:@"users.deleteAccount"]) {
        [owner finishService:method result:result params:nil]; return;
    }
    NSString *message=nil;
    if([method isEqual:@"auth.recoverAccount"]) {
        NSDictionary *u=record([result objectForKey:@"user"]) ?: result;
        NSString *name=field(u,@"username"), *code=firstText(u,@"uid_code ncuid");
        if(!name && !code) { [owner notify:OCT(@"未返回账号信息",@"Account unavailable") message:nil]; return; }
        message=[NSString stringWithFormat:OCT(@"用户名  %@\n旧号  %@",@"Username  %@\nID  %@"),name ?: @"—",code ?: @"—"];
    }
    if([method isEqual:@"open.create_app"] || [method isEqual:@"open.reset_secret"])
        message=[NSString stringWithFormat:OCT(@"应用标识  %@\n请妥善保管密钥，本机不保存。\n%@",@"App ID  %@\nSave this secret. It is not stored here.\n%@"),field(result,@"client_id") ?: field(context,@"client_id") ?: @"",field(result,@"client_secret") ?: OCT(@"未返回密钥",@"Missing secret")];
    [owner finishService:method result:result params:[envelope objectAtIndex:2]];
    UIViewController *target=nil;
    for(id page in self.navigationController.viewControllers) {
        if(page==self) break;
        if([page isKindOfClass:[OCServicePage class]] && ((OCServicePage *)page)->readMethod) {
            ((OCServicePage *)page)->needsRefresh=YES; target=page;
        }
    }
    if(target) [self.navigationController popToViewController:target animated:ocMotion];
    else if([self.navigationController.viewControllers count]>1) [self.navigationController popViewControllerAnimated:ocMotion];
    else [owner closeServices];
    [owner notify:OCT(@"操作完成",@"Done") message:message];
}
- (void)code {
    [self resign];
    for(NSArray *entry in fields) if([[entry objectAtIndex:0] isEqual:@"email"]) {
        NSString *email=[[(UITextField *)[entry objectAtIndex:1] text] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if(![email length] || [email rangeOfString:@"@"].location==NSNotFound) { [owner notify:OCT(@"请输入邮箱地址",@"Enter email address") message:nil]; return; }
        [self perform:@"auth.sendEmailCode" params:[NSDictionary dictionaryWithObjectsAndKeys:email,@"email",purpose,@"purpose",nil]];
    }
}
- (NSDictionary *)values {
    NSMutableDictionary *p=[NSMutableDictionary dictionaryWithDictionary:fixed ?: [NSDictionary dictionary]];
    for(NSArray *entry in fields) {
        NSString *key=[entry objectAtIndex:0]; UITextField *v=[entry objectAtIndex:1];
        NSString *value=v.secureTextEntry?(v.text ?: @""):[(v.text ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if(![value length] && ![[entry objectAtIndex:2] boolValue]) { [owner notify:v.placeholder message:nil]; return nil; }
        if([key isEqual:@"repeat_password"]) {
            if(![value isEqual:field(p,@"new_password") ?: field(p,@"password")]) { [owner notify:OCT(@"两次密码不一致",@"Passwords do not match") message:nil]; return nil; }
            continue;
        }
        if([key isEqual:@"email"] && [route isEqual:@"emailChange"]) continue;
        if([key isEqual:@"presence_text"] && [value length]>16) { [owner notify:OCT(@"状态不能超过 16 字",@"Limit 16 characters") message:nil]; return nil; }
        if(baseline && [value isEqual:[plainValue([baseline objectForKey:key]) description] ?: @""]) continue;
        if(![value length] && ![key isEqual:@"bio"] && ![key isEqual:@"presence_text"] && ![key isEqual:@"announcement"]) continue;
        if([key hasSuffix:@"_hours"] || [key isEqual:@"minutes"] || [key isEqual:@"user_id"] || [key isEqual:@"new_owner_id"]) {
            if([value rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location!=NSNotFound ||
               number(value)<([key isEqual:@"minutes"]?0:1) || [value length]>15) { [owner notify:OCT(@"请检查数字",@"Check the number") message:v.placeholder]; return nil; }
            [p setObject:sidNumber(value) forKey:key];
        } else [p setObject:value forKey:key];
    }
    BOOL decision=[writeMethod hasSuffix:@".decide"];
    NSMutableArray *actions=[NSMutableArray array];
    for(NSString *key in toggles) {
        BOOL enabled=[(UISwitch *)[toggles objectForKey:key] isOn];
        if(decision) {
            if(!enabled) continue;
            [actions addObject:key];
            NSString *time=[key hasPrefix:@"restrict_"]?@"restrict_hours":([key isEqual:@"mute"]?@"mute_hours":([key isEqual:@"ban"]?@"ban_hours":nil));
            if(time && ![p objectForKey:time]) { [owner notify:OCT(@"请填写相应的处理时长",@"Enter duration") message:nil]; return nil; }
        } else if(enabled!=(number([baseline objectForKey:key])!=0)) [p setObject:[NSNumber numberWithBool:enabled] forKey:key];
    }
    if(decision && [toggles count]) {
        if(![actions count]) { [owner notify:OCT(@"请至少选择一项处理措施",@"Select an action") message:nil]; return nil; }
        [p setObject:actions forKey:@"actions"];
    }
    if(baseline && [p count]==[fixed count] && ![route isEqual:@"presence"]) { [owner notify:OCT(@"没有修改",@"No changes") message:nil]; return nil; }
    return p;
}
- (void)prepare {
    [self resign];
    if(working) return;
    NSDictionary *p=[self values]; if(!p) return;

    NSString *title=[(UILabel *)[submit viewWithTag:708] text];
    NSString *message=firstText(p,@"report_id appeal_id client_id user_id new_owner_id uid_code chat_id invite_id request_id");
    if(message) message=[NSString stringWithFormat:OCT(@"编号 %@\n%@",@"ID %@\n%@"),message,[[p objectForKey:@"actions"] componentsJoinedByString:@"、"] ?: @""];
    if([writeMethod isEqual:@"users.deleteAccount"]) message=OCT(@"账号及云端资料可能无法恢复。确定永久注销？",@"Account and cloud data may be lost. Delete permanently?");
    UIAlertView *v=[[UIAlertView alloc] initWithTitle:title message:message delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:OCT(@"确认",@"Confirm"),nil];
    [v show]; [v release];
}
- (void)alertView:(UIAlertView *)alert clickedButtonAtIndex:(NSInteger)index {
    if(index==alert.cancelButtonIndex || working) return;
    if(alert.tag==993 && pendingFriend) {
        [self perform:@"friends.respond" params:[NSDictionary dictionaryWithObjectsAndKeys:pendingFriend,@"request_id",[NSNumber numberWithBool:index==1],@"accept",nil]];
        return;
    }
    if(alert.tag==991 || alert.tag==992) {
        if(![self currentAccount])return;
        NSNumber *ident=[heldMini objectForKey:@"id"];
        if(alert.tag==992) { [self perform:@"miniapp.publish" params:pair(@"id",ident)];return; }
        NSFileManager *fm=[NSFileManager defaultManager];
        NSString *state=[miniFolder(miniAccount) stringByAppendingPathComponent:[NSString stringWithFormat:@"state-%lld.plist",number(ident)]];
        for(NSString *p in [NSArray arrayWithObjects:state,miniPackage(miniAccount,ident),miniIndex(miniAccount,ident),nil]) {
            if([fm fileExistsAtPath:p] && ![fm removeItemAtPath:p error:NULL]) { [owner notify:OCT(@"无法卸载",@"Cannot uninstall") message:OCT(@"请检查本机文件权限",@"Check file permissions")];return; }
        }
        [self miniHome];return;
    }
    NSDictionary *p=[self values]; if(p) [self perform:writeMethod params:p];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)table {
    NSUInteger n=[starts count]; if(n && number([starts lastObject])==[entries count]) n--; return n?n:1;
}
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    if(section<0 || section>=[starts count]) return 0;
    NSUInteger first=number([starts objectAtIndex:section]);
    NSUInteger end=section+1<[starts count]?number([starts objectAtIndex:section+1]):[entries count];
    return first<end && end<=[entries count]?end-first:0;
}
- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section {
    if(section<0 || section>=[headings count]) return nil;
    NSString *name=[headings objectAtIndex:section]; return [name length]?name:nil;
}
- (CGFloat)tableView:(UITableView *)table heightForRowAtIndexPath:(NSIndexPath *)path {
    NSDictionary *entry=[self itemAt:path]; NSString *detail=field(entry,@"display") ?: field(entry,@"detail");
    NSDictionary *data=[entry objectForKey:@"data"];
    if([data objectForKey:@"portrait"]) return number([[data objectForKey:@"portrait"] objectForKey:@"cover"])?139:64;
    if([data objectForKey:@"notice"])return 83;
    if([data objectForKey:@"editor"]) return 66;
    if([data objectForKey:@"emphasis"]) return 83;
    if([route isEqual:@"myThemes"])return 60;
    if(OCServiceInline(NO,field(entry,@"next")!=nil,[data objectForKey:@"_avatar"]!=nil,
                       [readableEmoji(field(entry,@"name")) length],[detail length]))return 46;
    if(field(entry,@"next")) return detail || [[entry objectForKey:@"data"] objectForKey:@"_avatar"]?60:46;
    if(!detail) return 46;
    CGFloat width=OCServiceLineWidth(table.bounds.size.width,table.style==UITableViewStyleGrouped,NO,[data objectForKey:@"_avatar"]!=nil);
    if(number([entry objectForKey:@"rowWidth"])==(long long)width)return [[entry objectForKey:@"rowHeight"] floatValue];
    CGSize size=[detail sizeWithFont:[UIFont systemFontOfSize:14] constrainedToSize:CGSizeMake(width,1200) lineBreakMode:UILineBreakModeCharacterWrap];
    CGFloat h=MAX(60,37+ceil(size.height));
    if([entry isKindOfClass:[NSMutableDictionary class]]){
        [(NSMutableDictionary *)entry setObject:[NSNumber numberWithFloat:width] forKey:@"rowWidth"];
        [(NSMutableDictionary *)entry setObject:[NSNumber numberWithFloat:h] forKey:@"rowHeight"];
    }
    return h;
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    NSDictionary *model=[self itemAt:path], *props=[model objectForKey:@"data"];
    NSDictionary *portrait=[props objectForKey:@"portrait"];
    if(portrait) return [owner portraitCell:table entry:portrait];
    UITextField *editor=[props objectForKey:@"editor"];
    UISwitch *toggle=[props objectForKey:@"toggle"];
    if(editor || toggle) {
        UITableViewCell *cell=detailCell(nil);
        cell.selectionStyle=UITableViewCellSelectionStyleNone;
        UILabel *caption=label(editor?CGRectMake(12,5,265,20):CGRectMake(12,10,176,24),editor?13:16);
        caption.font=[UIFont boldSystemFontOfSize:editor?13:16];
        if(editor) caption.textColor=[UIColor colorWithRed:.25 green:.34 blue:.48 alpha:1];
        caption.adjustsFontSizeToFitWidth=YES;caption.minimumFontSize=11;
        caption.tag=603;caption.text=readableEmoji(field(model,@"name")); [cell.contentView addSubview:caption];
        if(toggle) cell.accessoryView=toggle;
        if(editor) {
            CGFloat width=OCRowExtra(table.bounds.size.width,table.style==UITableViewStyleGrouped);
            editor.tag=604;editor.borderStyle=UITextBorderStyleNone; editor.frame=CGRectMake(12,25,(toggle?152:266)+width,35);
            editor.font=[UIFont systemFontOfSize:17]; editor.clearButtonMode=UITextFieldViewModeWhileEditing;
            [cell.contentView addSubview:editor];
        }
        return cell;
    }
    UITableViewCell *cell=[table dequeueReusableCellWithIdentifier:@"service"];
    if(!cell) {
        cell=detailCell(@"service");
        UILabel *name=label(CGRectZero,16), *detail=label(CGRectZero,14);
        name.tag=601; detail.tag=602; name.font=[UIFont boldSystemFontOfSize:16];
        detail.textColor=[UIColor colorWithRed:.30 green:.37 blue:.48 alpha:1];
        [cell.contentView addSubview:name]; [cell.contentView addSubview:detail];
    }
    NSDictionary *entry=model;
    BOOL miniRow=[field(entry,@"next") isEqual:@"miniInstalled"] || [field(entry,@"next") isEqual:@"app"] || ([route isEqual:@"apps"] && [props objectForKey:@"_avatar"]);
    BOOL link=field(entry,@"next")!=nil;
    BOOL theme=[route isEqual:@"myThemes"];
    NSNumber *avatar=[[entry objectForKey:@"data"] objectForKey:@"_avatar"];
    UILabel *name=(UILabel *)[cell.contentView viewWithTag:601], *line=(UILabel *)[cell.contentView viewWithTag:602];
    name.text=readableEmoji(field(entry,@"name")); line.text=field(entry,@"display") ?: readableEmoji(field(entry,@"detail"));
    BOOL grouped=table.style==UITableViewStyleGrouped;
    CGFloat extra=OCRowExtra(table.bounds.size.width,grouped);
    CGFloat x=avatar?59:11,w=OCServiceLineWidth(table.bounds.size.width,grouped,link || theme,avatar!=nil);
    [cell setNeedsLayout];
    name.frame=CGRectMake(x,line.text?6:(avatar?16:10),w,24);
    line.frame=CGRectMake(x,31,w,MAX(20,[self tableView:table heightForRowAtIndexPath:path]-35));
    line.numberOfLines=(link || theme)?1:0;
    line.lineBreakMode=(link || theme)?UILineBreakModeTailTruncation:UILineBreakModeCharacterWrap;
    BOOL emphasis=[props objectForKey:@"emphasis"]!=nil;
    name.font=[UIFont boldSystemFontOfSize:emphasis?23:16];
    name.textAlignment=line.textAlignment=emphasis?UITextAlignmentCenter:UITextAlignmentLeft;
    name.textColor=emphasis || [field(model,@"next") isEqual:@"code"]?[UIColor colorWithRed:.15 green:.30 blue:.50 alpha:1]:[UIColor blackColor];
    if([props objectForKey:@"notice"]){
        name.frame=CGRectMake(x,7,w,22);
        line.frame=CGRectMake(x,30,w,44);
        line.numberOfLines=2;line.lineBreakMode=UILineBreakModeTailTruncation;
    }else if(emphasis) { name.frame=CGRectMake(9,10,276+extra,33); line.frame=CGRectMake(9,45,276+extra,25); }
    else if(OCServiceInline(theme,link,avatar!=nil,[name.text length],[line.text length])) {
        line.numberOfLines=1;line.lineBreakMode=UILineBreakModeTailTruncation;
        name.frame=CGRectMake(11,10,105,24);
        line.frame=CGRectMake(118,10,162+extra,24); line.textAlignment=UITextAlignmentRight;
    }
    if(avatar || [cell.contentView viewWithTag:306])[owner bindAvatarIn:cell.contentView name:avatar?name.text:nil media:avatar];
    UIImageView *fallback=(UIImageView *)[cell.contentView viewWithTag:1115];
    if(miniRow){
        if(!fallback){
            fallback=[[[UIImageView alloc] initWithFrame:CGRectMake(8,8,42,42)] autorelease];
            fallback.tag=1115;[cell.contentView insertSubview:fallback atIndex:0];
        }
        fallback.image=componentArt(@"MiniSeal.png");
        [cell.contentView viewWithTag:306].hidden=YES;
    }
    fallback.hidden=!miniRow || (miniRow && [(UIImageView *)[cell.contentView viewWithTag:212] image]!=nil);
    cell.accessoryType=link?UITableViewCellAccessoryDisclosureIndicator:
                       (theme?UITableViewCellAccessoryCheckmark:UITableViewCellAccessoryNone);
    cell.selectionStyle=tapStyle(link);
    return cell;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    finishTap(table,path,!miniConsumed); [self resign];
    if(working || ![self currentAccount] || path.row>=[entries count]) return;
    NSDictionary *entry=[self itemAt:path]; NSString *next=field(entry,@"next");
    NSDictionary *data=[entry objectForKey:@"data"]; if(!next) return;
    if(![next length])return;
    if([next isEqual:@"noticePost"]){
        if(number([data objectForKey:@"moment_id"])>0)[self perform:@"moments.get" params:pair(@"moment_id",[data objectForKey:@"moment_id"])];
        return;
    }
    if([next isEqual:@"resetTheme"]){[self resetPalette];[self myThemes];return;}
    if([next isEqual:@"!palette"]){[owner finishService:next result:data params:nil];[self myThemes];return;}
    if([next isEqual:@"friendReply"]) {
        [pendingFriend release];pendingFriend=[[data objectForKey:@"request_id"] retain];
        UIAlertView *a=[[[UIAlertView alloc] initWithTitle:field(entry,@"name") message:field(entry,@"detail") delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:OCT(@"接受",@"Accept"),OCT(@"拒绝",@"Decline"),nil] autorelease];
        a.tag=993;[a show];return;
    }
    if(miniConsumed){miniConsumed=NO;return;}
    if([next isEqual:@"miniWeb"]) {
        if(![[UIApplication sharedApplication] openURL:[NSURL URLWithString:@"https://oc.mcl0.cn/miniapp"]]) [owner notify:OCT(@"开发文档",@"Documentation") message:@"https://oc.mcl0.cn/miniapp"];
        return;
    }
    if([next isEqual:@"miniFile"]) { [self perform:@"!miniImport" params:data];return; }
    if([next isEqual:@"miniInstalled"]) { [self perform:@"!miniRead" params:pair(@"id",[data objectForKey:@"id"])];return; }

    if([next isEqual:@"localPreview"]) { [self previewLocal:data]; return; }
    if([next isEqual:@"retry"]) { [self fetch]; return; }
    if([next isEqual:@"code"]) { [self code]; return; }
    if([next isEqual:@"+"]) { more=YES; [self loadList]; return; }
    if([next hasPrefix:@"!"]) { [owner finishService:next result:data params:nil]; return; }
    if([next isEqual:@"blocks.remove"]) data=pair(@"user_id",[data objectForKey:@"user_id"]);
    if([next isEqual:@"review"] || [next isEqual:@"auditDetail"]) data=pair(@"report_id",[data objectForKey:@"report_id"]);
    if([next isEqual:@"app"]) data=pair(@"id",sidNumber([data objectForKey:@"id"]));
    [self push:next data:data title:[next isEqual:@"review"]?OCT(@"举报详情",@"Report details"):([next isEqual:@"auditDetail"]?OCT(@"复审详情",@"Review details"):field(entry,@"name"))];
}
@end
