#include "MiniNotes/runner.h"
static NSString *miniText(lua_State *L,int index) {
    size_t n=0;const char *p=lua_tolstring(L,index,&n);
    return p?[[[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] autorelease]:nil;
}
#define miniUnsupported OCT(@"此小程序与当前设备不兼容",@"Mini app incompatible with this device")
static NSString *miniFolder(NSNumber *account) {
    return [OCDataRoot() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/MiniApps-%lld",number(account)]];
}
static NSString *miniPackage(NSNumber *account,NSNumber *identifier) {
    return [miniFolder(account) stringByAppendingPathComponent:[NSString stringWithFormat:@"%lld.plist",number(identifier)]];
}
static NSString *miniHash(NSData *bytes) {
    unsigned char sha[CC_SHA256_DIGEST_LENGTH]; char hex[65];
    CC_SHA256([bytes bytes],(CC_LONG)[bytes length],sha);
    for(int i=0;i<32;i++) snprintf(hex+i*2,3,"%02x",sha[i]); return [NSString stringWithUTF8String:hex];
}
typedef struct { Mini *vm; NSString *identifier,*entry; BOOL seen; NSString *name,*version; } CIPContext;
static int miniRead(void *arg,const char *name,const unsigned char *src,size_t length) {
    CIPContext *ctx=arg;
    if(!strcmp(name,"manifest.json")) {
        if(ctx->seen || length>16384) return 0;
        cJSON *manifest=cJSON_Parse((const char *)src);
        if(!manifest)return 0;
        NSString *key=jsonLabel(manifest,"id") ?: jsonLabel(manifest,"app_id");
        NSString *entry=jsonLabel(manifest,"entry") ?: @"main.lua";
        ctx->name=jsonLabel(manifest,"name") ?: key;
        ctx->version=jsonLabel(manifest,"version_name") ?: @"";
        if(!ctx->identifier) ctx->identifier=key;
        ctx->seen=[key length]>0 && [key length]<=100 && [key isEqual:ctx->identifier] && [entry hasSuffix:@".lua"];
        ctx->entry=[entry stringByDeletingPathExtension];
        cJSON_Delete(manifest);
        return ctx->seen;
    }
    char module[201]; strcpy(module,name); module[strlen(module)-4]=0;
    return miniCall(ctx->vm,"install",module,(const char *)src,NULL,length,0);
}
static BOOL miniLoad(Mini *vm,NSData *package,NSString *key,NSString **entry) {
    CIPContext ctx={.vm=vm,.identifier=key};
    if(!miniOpen(vm) || !readCIP([package bytes],[package length],&ctx,miniRead) || !ctx.seen) return NO;
    *entry=ctx.entry; return YES;
}
@interface CIPTransfer : NSObject {
    NSMutableData *buffer;
    BOOL ended,valid;
}
- (NSData *)get:(NSString *)url;
@end
@implementation CIPTransfer
- (NSURLRequest *)connection:(NSURLConnection *)c willSendRequest:(NSURLRequest *)r redirectResponse:(NSURLResponse *)response {
    return response?nil:r;
}
- (void)connection:(NSURLConnection *)c didReceiveResponse:(NSURLResponse *)r {
    if([(NSHTTPURLResponse *)r statusCode]!=200 || [r expectedContentLength]>2097152) { ended=YES; [c cancel]; }
}
- (void)connection:(NSURLConnection *)c didReceiveData:(NSData *)d {
    if([d length]>2097152-[buffer length]) { ended=YES; [c cancel]; return; }
    [buffer appendData:d];
}
- (void)connection:(NSURLConnection *)c didFailWithError:(NSError *)e { ended=YES; }
- (void)connectionDidFinishLoading:(NSURLConnection *)c { if(!ended)valid=YES; ended=YES; }
- (NSData *)get:(NSString *)address {
    if([address hasPrefix:@"/"] && ![address hasPrefix:@"//"]) address=[@"http://39.106.204.155" stringByAppendingString:address];
    if(![address length])return nil;
    NSURL *url=[NSURL URLWithString:address]; NSString *host=[[url host] lowercaseString];
    if(!([host isEqual:@"39.106.204.155"] || [host hasSuffix:@".mcl0.cn"] || [host isEqual:@"oldchat.cn-nb2.rains3.com"]) ||
       !([[url scheme] isEqual:@"http"] || [[url scheme] isEqual:@"https"]) || [url user] || [url password]) return nil;
    NSMutableURLRequest *req=[NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:18];
    [req setHTTPShouldHandleCookies:NO];
    buffer=[NSMutableData data];
    NSURLConnection *c=[[NSURLConnection alloc] initWithRequest:req delegate:self]; if(!c)return nil;
    OCNetAdd(OCNetStoreGET,1);
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:24];
    while(!ended && [end timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.15]];
    [c cancel]; [c release]; return valid?buffer:nil;
}
@end
static NSString *miniIndex(NSNumber *account,NSNumber *ident) {
    return [miniPackage(account,ident) stringByAppendingString:@".index"];
}
static id saveMini(NSDictionary *package,NSNumber *account) {
    NSNumber *ident=[package objectForKey:@"id"];
    NSString *path=miniPackage(account,ident);
    [[NSFileManager defaultManager] createDirectoryAtPath:miniFolder(account) withIntermediateDirectories:YES attributes:nil error:NULL];
    BOOL fresh=![[NSFileManager defaultManager] fileExistsAtPath:path];
    if(![package writeToFile:path atomically:YES])return OCT(@"无法保存安装包，请检查本机空间",@"Check available space");
    chmod([path fileSystemRepresentation],0600);
    NSMutableDictionary *index=[NSMutableDictionary dictionaryWithDictionary:package]; [index removeObjectForKey:@"data"];
    if(![index writeToFile:miniIndex(account,ident) atomically:YES]){
        if(fresh)unlink([path fileSystemRepresentation]);
        return OCT(@"无法写入小程序目录",@"Cannot write app folder");
    }
    return package;
}
static NSString *miniFiles(NSNumber *account) {
    NSString *folder=[OCDataRoot() stringByAppendingPathComponent:[NSString stringWithFormat:@"Documents/MiniApps-%@",account]];
    [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    return folder;
}
static id importMini(NSString *path,NSNumber *account) {
    NSDictionary *attrs=[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    if(![[attrs fileType] isEqual:NSFileTypeRegular] || ![attrs fileSize] || [attrs fileSize]>2097152)return OCT(@"请选择 2 MB 以内的 .cip 文件",@"Choose a .cip up to 2 MB");
    NSData *data=[NSData dataWithContentsOfFile:path];
    Mini vm={0}; CIPContext ctx={.vm=&vm};
    BOOL valid=miniOpen(&vm) && readCIP([data bytes],[data length],&ctx,miniRead) && ctx.seen && miniCall(&vm,"start",[ctx.entry UTF8String],NULL,NULL,0,0);
    miniClose(&vm);
    if(!valid)return miniUnsupported;
    NSString *digest=miniHash(data);
    NSNumber *ident=[NSNumber numberWithLongLong:-(long long)strtoul([[digest substringToIndex:7] UTF8String],NULL,16)-1];
    NSDictionary *prev=[NSDictionary dictionaryWithContentsOfFile:miniIndex(account,ident)];
    if(prev && ![field(prev,@"sha256") isEqual:digest])return OCT(@"本地编号冲突",@"Local ID conflict");
    return saveMini([NSDictionary dictionaryWithObjectsAndKeys:ident,@"id",ctx.identifier,@"app_id",ctx.name,@"name",ctx.version,@"version",digest,@"sha256",data,@"data",nil],account);
}
#import "OCArchiveMedia.h"
static id miniDownload(Wire *wire,NSDictionary *info,NSNumber *account,NSNumber *identifier,NSString *token) {
    NSDictionary *item=record([info objectForKey:@"item"]) ?: info;
    NSString *key=field(item,@"app_id"), *digest=[firstText(item,@"pkg_sha256 sha256") lowercaseString], *ref=field(item,@"pkg_ref");
    if(![key length])return OCT(@"商店未提供应用 ID",@"Missing app ID");
    if([digest length] && [digest length]!=64)return OCT(@"商店返回的摘要格式错误",@"Invalid store digest");
    if(!ref)return OCT(@"商店未提供下载地址",@"Missing download URL");
    if(number(identifier)<=0 || number(account)<=0 || ([item objectForKey:@"id"] && number([item objectForKey:@"id"])!=number(identifier)))return OCT(@"商店编号不匹配",@"Store ID mismatch");
    if(number([item objectForKey:@"pkg_size"])>2097152) return OCT(@"本机仅支持 2 MB 以内的小程序包",@"App limit is 2 MB");
    NSString *path=miniPackage(account,identifier);
    NSDictionary *existing=[NSDictionary dictionaryWithContentsOfFile:path];
    if(existing && ![field(existing,@"app_id") isEqual:key])return OCT(@"小程序标识不一致",@"App ID mismatch");
    NSString *address=ref,*backup=nil;
    long long mid=mediaID(item,@"pkg_media_id",@"pkg_ref"), expected=number([item objectForKey:@"pkg_size"]);
    BOOL publicPackage=[ref hasPrefix:@"ocmedia://pub/"];
    if(publicPackage && (mid<=0 || mid!=mediaID(item,@"unused",@"pkg_ref")))return OCT(@"无效的小程序包编号",@"Invalid package ID");
    NSString *localDigest=digest;
    if(![digest length] && publicPackage && mid==number([existing objectForKey:@"pkg_media_id"]))
        localDigest=field(existing,@"sha256");
    if([[existing objectForKey:@"data"] isKindOfClass:[NSData class]] && [field(existing,@"sha256") isEqual:localDigest] &&
       OCArchiveValid([existing objectForKey:@"data"],localDigest,expected))return existing;
    NSString *cachedPath=mid>0?OCArchivePath(miniFolder(account),mid):nil;
    NSData *data=nil;
    if(publicPackage && [digest length]==64){
        data=OCArchiveBytes(wire,miniFolder(account),mid,digest,expected,token);
        if(!data)return OCT(@"无法获取已校验的安装包",@"Could not verify package");
    }else if(cachedPath){
        struct stat st;
        if(!lstat([cachedPath fileSystemRepresentation],&st) && S_ISREG(st.st_mode) &&
           st.st_size>0 && st.st_size<=2097152)data=[NSData dataWithContentsOfFile:cachedPath];
        if(data && [digest length] && !OCArchiveValid(data,digest,expected))data=nil;
    }
    if(!data && publicPackage) {
        NSDictionary *spec=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithLongLong:mid],@"media_id",@"orig",@"kind",nil];
        NSDictionary *links=[wire call:@"media.getUrls" params:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:0],@"chat_id",[NSArray arrayWithObject:spec],@"items",nil] token:token];
        NSDictionary *link=record([[links objectForKey:@"urls"] lastObject]);
        address=field(link,@"url"); backup=field(link,@"fallback_url");
        if(!digest)digest=[firstText(link,@"sha256 pkg_sha256") lowercaseString];
    }
    if(!data)data=[[[[CIPTransfer alloc] init] autorelease] get:address];
    if(!data && backup)data=[[[[CIPTransfer alloc] init] autorelease] get:backup];
    if(!data)return OCT(@"下载失败，请检查网络或下载地址",@"Check network or download URL");
    if(number([item objectForKey:@"pkg_size"])>0 && number([item objectForKey:@"pkg_size"])!=[data length])return OCT(@"安装包长度不一致",@"Package size mismatch");
    NSString *actual=miniHash(data);
    if(![digest length] && mid>0) {
        NSDictionary *match=[wire call:@"media.check" params:[NSDictionary dictionaryWithObjectsAndKeys:actual,@"sha256",[NSNumber numberWithUnsignedInteger:[data length]],@"size",nil] token:token];
        if(number([match objectForKey:@"exists"]) && number([match objectForKey:@"media_id"])==mid)digest=actual;
    }
    if(![actual isEqual:digest])return OCT(@"服务器未确认安装包摘要与媒体编号一致，未替换本机版本",@"Digest not confirmed. Local version kept.");
    Mini check={0}; NSString *entry=nil;
    BOOL loaded=miniLoad(&check,data,key,&entry);
    BOOL ok=loaded && miniCall(&check,"start",[entry UTF8String],NULL,NULL,0,0);
    miniClose(&check);
    if(!ok) {
        if(cachedPath) {
            [[NSFileManager defaultManager] createDirectoryAtPath:miniFolder(account) withIntermediateDirectories:YES attributes:nil error:NULL];
            if([data writeToFile:cachedPath atomically:YES])chmod([cachedPath fileSystemRepresentation],0600);
        }
        return miniUnsupported;
    }
    NSDictionary *package=[NSDictionary dictionaryWithObjectsAndKeys:data,@"data",digest,@"sha256",[NSNumber numberWithLongLong:publicPackage?mid:0],@"pkg_media_id",key,@"app_id",identifier,@"id",field(item,@"name") ?: key,@"name",plainValue([item objectForKey:@"version"]) ?: @"",@"version",[NSNumber numberWithLongLong:applicationIcon(item)],@"icon_media_id",nil];
    id saved=saveMini(package,account);
    if(record(saved) && cachedPath)unlink([cachedPath fileSystemRepresentation]);
    return saved;
}
static NSString *miniValue(lua_State *L,int n) {
    lua_rawgeti(L,-1,n);
    NSString *s=lua_type(L,-1)==LUA_TSTRING?miniText(L,-1):nil;
    lua_pop(L,1);return s ?: @"";
}
@interface OCMiniPage : OldChatDetailPage <UITableViewDelegate,UITableViewDataSource,UITextFieldDelegate> {
    Mini vm;
    NSArray *widgets,*stored;
    NSString *statePath;
    id<ServiceHost> owner;
    BOOL updating;
}
- (BOOL)launch:(NSDictionary *)meta account:(NSNumber *)account host:(id<ServiceHost>)host;
@end
@implementation OCMiniPage
- (void)dealloc {
    tableView.delegate=nil; tableView.dataSource=nil; miniClose(&vm);
    [statePath release];[stored release];[widgets release];[super dealloc];
}
- (NSArray *)readRows:(int)key {
    lua_State *L=vm.L;
    lua_rawgeti(L,1,key);
    NSMutableArray *rows=[NSMutableArray array];
    int n=(int)lua_rawlen(L,-1);
    for(int i=1;i<=n;i++) {
        lua_rawgeti(L,-1,i);
        [rows addObject:[NSArray arrayWithObjects:miniValue(L,1),miniValue(L,2),miniValue(L,3),nil]];
        lua_pop(L,1);
    }
    lua_pop(L,1);return rows;
}
- (void)renderPage {
    self.title=miniValue(vm.L,1);
    NSArray *list=[self readRows:2], *values=[self readRows:3];
    if(![list count]) list=[NSArray arrayWithObject:[NSArray arrayWithObjects:@"text",OCT(@"此页面暂不支持显示",@"Page not supported"),@"",nil]];
    [widgets release];widgets=[list copy];
    if(![stored isEqual:values] && ([values count] || [stored count])) {
        if(saveCache(values,statePath)) { [stored release];stored=[values copy]; }
        else [owner notify:OCT(@"本机存储失败",@"Local storage failed") message:nil];
    }
    NSString *message=miniValue(vm.L,4);
    if([message length]) [owner notify:OCT(@"小程序",@"Mini apps") message:message];
    [tableView reloadData];
}
- (BOOL)launch:(NSDictionary *)meta account:(NSNumber *)account host:(id<ServiceHost>)host {
    owner=host;
    long long ident=number([meta objectForKey:@"id"]);
    NSData *data=[meta objectForKey:@"data"];
    if(![data isKindOfClass:[NSData class]] || ![miniHash(data) isEqual:field(meta,@"sha256")])return NO;
    NSString *entry=nil;
    if(!miniLoad(&vm,data,field(meta,@"app_id"),&entry))return NO;
    [[NSFileManager defaultManager] createDirectoryAtPath:miniFolder(account) withIntermediateDirectories:YES attributes:nil error:NULL];
    statePath=[[miniFolder(account) stringByAppendingPathComponent:[NSString stringWithFormat:@"state-%lld.plist",ident]] copy];
    stored=[[NSArray arrayWithContentsOfFile:statePath] retain];
    for(id r in stored){
        if(![r isKindOfClass:[NSArray class]] || [r count]!=3)continue;
        BOOL valid=YES;
        for(id v in r)if(![v isKindOfClass:[NSString class]])valid=NO;
        if(valid && !miniCall(&vm,"restore",[[r objectAtIndex:0] UTF8String],[[r objectAtIndex:1] UTF8String],[[r objectAtIndex:2] UTF8String],0,0))return NO;
    }
    if(!miniCall(&vm,"start",[entry UTF8String],NULL,NULL,0,0))return NO;
    [self renderPage];return YES;
}
- (void)viewDidLoad {
    [super viewDidLoad]; tableView.dataSource=self;tableView.delegate=self;
}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)section {return [widgets count];}
- (CGFloat)tableView:(UITableView *)t heightForRowAtIndexPath:(NSIndexPath *)p {
    NSArray *row=[widgets objectAtIndex:p.row];
    if([[row objectAtIndex:0] isEqual:@"text"])
        return MAX(42,16+[[row objectAtIndex:1] sizeWithFont:[UIFont systemFontOfSize:15] constrainedToSize:CGSizeMake(265,480) lineBreakMode:UILineBreakModeCharacterWrap].height);
    return 48;
}
- (void)dispatch:(NSArray *)params {
    updating=NO;
    if(!vm.L || self.navigationController.topViewController!=self) return;
    int idx=[[params objectAtIndex:0] intValue];
    if(!miniCall(&vm,"event",[[params objectAtIndex:1] UTF8String],NULL,NULL,0,idx)) {
        // A failed draw may already have invalidated Lua's widget handles.
        updating=YES;tableView.userInteractionEnabled=NO;
        [owner notify:OCT(@"请退出并重新打开小程序",@"Reopen this mini app") message:OCT(@"脚本需要其他接口，或超出本机运行限制。",@"Script requires other APIs or exceeds device limits.")];
        [tableView reloadData]; return;
    }
    [self renderPage];
}
- (void)send:(NSInteger)i text:(NSString *)text {
    if(updating)return;
    updating=YES;
    [self performSelector:@selector(dispatch:) withObject:[NSArray arrayWithObjects:[NSNumber numberWithInteger:i],text ?: @"",nil] afterDelay:0];
}
- (BOOL)textFieldShouldReturn:(UITextField *)input {
    [input resignFirstResponder];[self send:input.tag text:input.text];return YES;
}
- (void)switchValue:(UISwitch *)v { [self send:v.tag text:v.on?@"1":@"0"]; }
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p {
    finishTap(t,p,YES);
    if(p.row>=[widgets count])return;
    if([[[widgets objectAtIndex:p.row] objectAtIndex:0] isEqual:@"button"]) [self send:p.row+1 text:@""];
}
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p {
    NSArray *row=[widgets objectAtIndex:p.row];NSString *kind=[row objectAtIndex:0],*text=[row objectAtIndex:1],*detail=[row objectAtIndex:2];
    UITableViewCell *cell=[t dequeueReusableCellWithIdentifier:kind];
    if(!cell)cell=[[[UITableViewCell alloc] initWithFrame:CGRectZero reuseIdentifier:kind] autorelease];
    BOOL tap=[kind isEqual:@"button"],toggle=[kind isEqual:@"switch"];
    cell.selectionStyle=tapStyle(tap);
    if([kind isEqual:@"input"]) {
        UITextField *v=[cell.contentView.subviews count]?(UITextField *)[cell.contentView.subviews lastObject]:nil;
        if(!v){v=input(CGRectMake(10,5,267,36),detail);v.delegate=self;v.returnKeyType=UIReturnKeyDone;[cell.contentView addSubview:v];}
        v.tag=p.row+1; v.placeholder=detail; v.text=text;
        return cell;
    }
    UILabel *v=(UILabel *)[cell.contentView viewWithTag:800];
    if(!v){v=label(CGRectZero,15);v.tag=800;v.numberOfLines=0;[cell.contentView addSubview:v];}
    v.text=tap && [detail length]?[NSString stringWithFormat:@"%@ · %@",text,detail]:text;
    v.frame=CGRectMake(11,3,toggle?160:265,[self tableView:t heightForRowAtIndexPath:p]-6);
    v.textColor=tap?[UIColor colorWithRed:.17 green:.32 blue:.60 alpha:1]:[UIColor blackColor];
    if(toggle){
        UISwitch *sw=(UISwitch *)cell.accessoryView;
        if(!sw){sw=[[[UISwitch alloc] initWithFrame:CGRectZero] autorelease];[sw addTarget:self action:@selector(switchValue:) forControlEvents:UIControlEventValueChanged];cell.accessoryView=sw;}
        sw.tag=p.row+1;sw.on=[detail isEqual:@"1"];
    }
    return cell;
}
@end

