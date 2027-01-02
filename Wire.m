#import "Wire.h"
#include "SyncPolicy.h"
#include <math.h>
#import "OCPlatform.h"
#define OCT(c,e) (OCStoredEnglish()?(e):(c))
#include "vendor/monocypher.h"
#include <CommonCrypto/CommonDigest.h>
#include <CommonCrypto/CommonHMAC.h>
#include <stdio.h>

typedef unsigned char Byte8;
static unsigned ocNetStats[OCNetCount];
void OCNetAdd(OCNetCounter which,unsigned amount){
    @synchronized([Wire class]){ocNetStats[which]+=amount;}
}
NSString *OCNetSummary(void){
    unsigned stats[OCNetCount];
    @synchronized([Wire class]){memcpy(stats,ocNetStats,sizeof(stats));}
    return [NSString stringWithFormat:@"pages=%u want=%u urlRPC=%u urlItems=%u thumbGET=%u origGET=%u storeGET=%u emptyPage=%u badPage=%u",
        stats[OCNetDialogs],stats[OCNetMediaWanted],stats[OCNetMediaRPC],stats[OCNetMediaItems],
        stats[OCNetThumbGET],stats[OCNetOrigGET],stats[OCNetStoreGET],stats[OCNetEmptyPage],stats[OCNetInvalidPage]];
}
static void require(BOOL ok, NSString *message) {
    if (!ok) [NSException raise:@"OldChat" format:@"%@",message];
}
static void mix(Byte8 *hash, const void *bytes, size_t length) {
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    CC_SHA256_Update(&ctx,hash,32);
    CC_SHA256_Update(&ctx,bytes,length);
    CC_SHA256_Final(hash,&ctx);
}
static void derive(const Byte8 *salt,const Byte8 *input,size_t length,Byte8 *first,Byte8 *second) {
    Byte8 prk[32],buf[33];
    CCHmac(kCCHmacAlgSHA256,salt,32,input,length,prk);
    CCHmac(kCCHmacAlgSHA256,prk,32,"\1",1,buf);
    memcpy(first,buf,32);
    buf[32]=2;
    CCHmac(kCCHmacAlgSHA256,prk,32,buf,33,second);
    crypto_wipe(prk,sizeof prk);
    crypto_wipe(buf,sizeof buf);
}
static void exchange(Byte8 *chain,Byte8 *key,Byte8 *secret,const Byte8 *peer) {
    Byte8 shared[32],zero[32]={0};
    crypto_x25519(shared,secret,peer);
    require(crypto_verify32(shared,zero)!=0,OCT(@"服务器密钥无效",@"Invalid server key"));
    derive(chain,shared,32,chain,key);
    crypto_wipe(shared,32);
}
static NSData *cryptFrame(BOOL seal,const Byte8 *key,uint64_t n,const Byte8 *ad,size_t adlen,const Byte8 *input,size_t len) {
    Byte8 nonce[12]={0};
    for(int i=0;i<8;i++) nonce[4+i]=n>>(8*i);
    crypto_aead_ctx ctx;
    crypto_aead_init_ietf(&ctx,key,nonce);
    require(seal || len>=16,OCT(@"响应不完整",@"Incomplete reply"));
    NSMutableData *data=[NSMutableData dataWithLength:seal?len+16:len-16];
    Byte8 *out=[data mutableBytes];
    int result=0;
    if(seal) crypto_aead_write(&ctx,out,out+len,ad,adlen,input,len);
    else result=crypto_aead_read(&ctx,out,input+len-16,ad,adlen,input,len-16);
    crypto_wipe(&ctx,sizeof ctx);
    require(result==0,OCT(@"消息认证失败",@"Message authentication failed"));
    return data;
}
static NSData *post(NSData *body) {
    NSURL *url=[NSURL URLWithString:@"http://39.106.204.155/v3/rpc"];
    NSMutableURLRequest *req=[NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:35];
    [req setHTTPMethod:@"POST"];
    [req setValue:@"application/octet-stream" forHTTPHeaderField:@"Content-Type"];
    [req setHTTPBody:body];
    NSURLResponse *response=nil;
    NSError *error=nil;
    NSData *data=[NSURLConnection sendSynchronousRequest:req returningResponse:&response error:&error];
    if(!data && [[error domain] isEqual:NSURLErrorDomain]) {
        NSInteger code=[error code];
        if(code==NSURLErrorNotConnectedToInternet || code==NSURLErrorCannotFindHost || code==NSURLErrorCannotConnectToHost || code==NSURLErrorNetworkConnectionLost || code==NSURLErrorTimedOut)
            require(NO,@"NETWORK_UNAVAILABLE");
    }
    require(data!=nil,[error localizedDescription] ?: OCT(@"网络不可用",@"Network unavailable"));
    NSInteger status=[(NSHTTPURLResponse *)response statusCode];
    if(status==429) {
        NSString *bodyText=[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
        NSString *retry=[[(NSHTTPURLResponse *)response allHeaderFields] objectForKey:@"Retry-After"];
        long wait=[retry longLongValue];
        if([bodyText hasPrefix:@"FLOOD_WAIT_"]) wait=MAX(wait,[[bodyText substringFromIndex:11] longLongValue]);
        [NSException raise:@"OldChat" format:@"FLOOD_WAIT_%ld",MAX(2,MIN(wait,86400))];
    }
    require(status==200,[NSString stringWithFormat:OCT(@"服务器返回 %d",@"Server returned %d"),(int)status]);
    require([data length]<=512*1024,OCT(@"响应过大",@"Reply too large"));
    return data;
}
static id object(cJSON *node) {
    if(cJSON_IsString(node)) return [NSString stringWithUTF8String:node->valuestring];
    if(cJSON_IsNumber(node)) return [NSNumber numberWithDouble:node->valuedouble];
    if(cJSON_IsBool(node)) return [NSNumber numberWithBool:cJSON_IsTrue(node)];
    if(cJSON_IsObject(node)) {
        NSMutableDictionary *dict=[NSMutableDictionary dictionary];
        for(cJSON *p=node->child;p;p=p->next) {
            id value=object(p);
            NSString *name=[NSString stringWithUTF8String:p->string];
            if(value && name) [dict setObject:value forKey:name];
        }
        return dict;
    }
    if(cJSON_IsArray(node)) {
        NSMutableArray *array=[NSMutableArray array];
        for(cJSON *p=node->child;p;p=p->next) {
            id value=object(p);
            if(value) [array addObject:value];
        }
        return array;
    }
    return nil;
}
static cJSON *encodeValue(id value) {
    if([value isKindOfClass:[NSString class]]) return cJSON_CreateString([value UTF8String]);
    if(value==(id)kCFBooleanTrue || value==(id)kCFBooleanFalse) return cJSON_CreateBool(value==(id)kCFBooleanTrue);
    if([value isKindOfClass:[NSNumber class]]) return cJSON_CreateNumber([value doubleValue]);
    if([value isKindOfClass:[NSArray class]]) {
        cJSON *list=cJSON_CreateArray();
        for(id item in value) cJSON_AddItemToArray(list,encodeValue(item));
        return list;
    }
    cJSON *dict=cJSON_CreateObject();
    for(NSString *key in value)
        cJSON_AddItemToObject(dict,[key UTF8String],encodeValue([value objectForKey:key]));
    return dict;
}

// One process-wide minute window including public, conversation and foreground requests.
static NSMutableArray *mediaWindow;
static BOOL admitMedia(NSArray *items,NSUInteger count,BOOL preview,NSTimeInterval now){
    if(count==0 || count>20)return NO;
    @synchronized([Wire class]){
        if(!mediaWindow)mediaWindow=[[NSMutableArray alloc] init];
        while([mediaWindow count]){
            NSTimeInterval elapsed=now-[[[mediaWindow objectAtIndex:0] objectAtIndex:0] doubleValue];
            if(elapsed>=0 && elapsed<60.1)break;
            [mediaWindow removeObjectAtIndex:0];
        }
        if([mediaWindow count]>=(preview?17:20))return NO;
        NSUInteger total=count;
        for(NSArray *entry in mediaWindow)total+=[[entry objectAtIndex:1] count];
        if(total>(preview?72:80))return NO;
        if(preview)return YES;
        NSMutableSet *keys=[NSMutableSet set];
        for(NSDictionary *item in items){
            NSString *key=[NSString stringWithFormat:@"%@/%@",[item objectForKey:@"media_id"],[item objectForKey:@"kind"]];
            if([keys containsObject:key])return NO;
            [keys addObject:key];
            int hits=0;
            for(NSArray *entry in mediaWindow)if([[entry objectAtIndex:1] containsObject:key] && ++hits>=2)return NO;
        }
        [mediaWindow addObject:[NSArray arrayWithObjects:[NSNumber numberWithDouble:now],keys,nil]];
        return YES;
    }
}
// Shared deadline across UI, poll and media channels. Retain no credentials.
// Called with nil to check, empty string on success or the RPC error on failure.
static NSMutableDictionary *methodWaits;
static void methodGate(NSString *method,NSString *outcome){
    NSString *key=[method isEqual:@"moments.user"]?@"moments.feed":method;
    @synchronized([Wire class]){
        NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
        NSArray *old=[methodWaits objectForKey:key];
        double left=[[old objectAtIndex:0] doubleValue]-now;
        if(left>86400)left=0;
        if(!outcome){
            if(left>0)[NSException raise:@"OldChat" format:@"FLOOD_WAIT_%d",(int)ceil(left)];
            return;
        }
        if(![outcome length]){
            if(old && left<=0)[methodWaits removeObjectForKey:key];
            return;
        }
        BOOL flood=[outcome hasPrefix:@"FLOOD_WAIT_"];
        if(!flood && ![outcome isEqual:@"RATE_LIMITED"] && ![outcome isEqual:@"CACHE_REUSE_REQUIRED"])return;
        unsigned count=MIN(4U,[[old objectAtIndex:1] unsignedIntValue]+1);
        int minimum=flood?(int)MIN(86400,MAX(0,[[outcome substringFromIndex:11] longLongValue])):0;
        double deadline=now+MAX(left,ocRetrySeconds(count,minimum));
        if(!methodWaits)methodWaits=[[NSMutableDictionary alloc] init];
        [methodWaits setObject:[NSArray arrayWithObjects:[NSNumber numberWithDouble:deadline],[NSNumber numberWithUnsignedInt:count],nil] forKey:key];
    }
}
@interface Wire (InternalRPC)
- (NSDictionary *)ocRawCall:(NSString *)method params:(NSDictionary *)params token:(NSString *)token;
@end
#import "OCMediaRequests.h"
@implementation Wire
+ (BOOL)canLoadThumbnails:(NSUInteger)count {
    return admitMedia(nil,count,YES,[NSDate timeIntervalSinceReferenceDate]);
}
- (void)handshake {
    // Pin key 1 from upstream docs/API.md. Never replace it via plaintext HTTP.
    const char *hex="e31a2df4e006db86b706753eb2713f971f504914e50a8b89733352700770a241";
    Byte8 peer[32],secret[32],key[32],chain[32],hash[32]={0};
    for(int i=0;i<32;i++) {
        unsigned int x;
        sscanf(hex+2*i,"%2x",&x);
        peer[i]=x;
    }
    const char *name="Noise_NK_25519_ChaChaPoly_SHA256";
    if(strlen(name)>32) CC_SHA256(name,strlen(name),hash);
    else memcpy(hash,name,strlen(name));
    memcpy(chain,hash,32);
    mix(hash,"ocnext-v3",9);
    mix(hash,peer,32);
    FILE *rng=fopen("/dev/urandom","rb");
    require(rng!=NULL,OCT(@"随机源不可用",@"Random source unavailable"));
    size_t count=fread(secret,1,32,rng);
    fclose(rng);
    require(count==32,OCT(@"随机源读取失败",@"Cannot read random source"));
    @try {
        Byte8 head[58]={1,65};
        crypto_x25519_public_key(head+26,secret);
        mix(hash,head+26,32);
        exchange(chain,key,secret,peer);
        const char *hello="{\"client\":\"ocnext-android\"}";
        NSData *sealed=cryptFrame(YES,key,0,hash,32,(const Byte8 *)hello,strlen(hello));
        mix(hash,[sealed bytes],[sealed length]);
        NSMutableData *frame=[NSMutableData dataWithBytes:head length:58];
        [frame appendData:sealed];
        NSData *resp=post(frame);
        const Byte8 *p=[resp bytes];
        require([resp length]>74 && p[0]==1 && (p[1]>>6)==2,OCT(@"握手失败",@"Handshake failed"));
        mix(hash,p+26,32);
        exchange(chain,key,secret,p+26);
        cryptFrame(NO,key,0,hash,32,p+58,[resp length]-58);
        memcpy(sid,p+2,16);
        derive(chain,(const Byte8 *)"",0,tx,rx);
        counter=((uint64_t)([[NSDate date] timeIntervalSince1970]*1000)*1000)<<16;
        received=0;
        until=[NSDate timeIntervalSinceReferenceDate]+300;
    } @finally {
        crypto_wipe(secret,32);
        crypto_wipe(key,32);
        crypto_wipe(chain,32);
    }
}
- (NSData *)sealRoot:(cJSON *)root {
    char *json=cJSON_PrintUnformatted(root);
    cJSON_Delete(root);
    require(json!=NULL,OCT(@"内存不足",@"Out of memory"));
    Byte8 head[26]={1,1};
    memcpy(head+2,sid,16);
    counter++;
    for(int i=0;i<8;i++) head[25-i]=counter>>(8*i);
    NSMutableData *frame=[NSMutableData dataWithBytes:head length:26];
    [frame appendData:cryptFrame(YES,tx,counter,head,26,(Byte8 *)json,strlen(json))];
    crypto_wipe(json,strlen(json));
    free(json);
    return frame;
}
- (NSData *)liveFrame:(NSDictionary *)payload {
    if(!counter) [self handshake];
    return [self sealRoot:encodeValue(payload)];
}
- (NSDictionary *)liveEvent:(NSData *)resp {
    cJSON *root=NULL;
    const Byte8 *p=[resp bytes];
    NSTimeInterval expires=until;
    until=0;
    require([resp length]>42 && p[0]==1 && (p[1]>>6)==0 && !memcmp(sid,p+2,16),OCT(@"会话过期，请刷新",@"Session expired. Refresh."));
    uint64_t seq=0;
    for(int i=18;i<26;i++) seq=(seq<<8)|p[i];
    require(!received || seq>received,OCT(@"响应序号异常",@"Invalid response sequence"));
    NSData *plain=cryptFrame(NO,rx,seq,p,26,p+26,[resp length]-26);
    received=seq;
    until=expires;
    root=cJSON_ParseWithLength([plain bytes],[plain length]);
    id dict=object(root);
    cJSON_Delete(root);
    require([dict isKindOfClass:[NSDictionary class]],OCT(@"响应格式错误",@"Invalid response"));
    return dict;
}
- (NSDictionary *)call:(NSString *)method params:(NSDictionary *)params token:(NSString *)token {
    if([method isEqual:@"media.getUrls"]){
        id items=[params objectForKey:@"items"];
        if([items isKindOfClass:[NSArray class]])OCNetAdd(OCNetMediaWanted,(unsigned)[items count]);
        return OCResolveMedia(self,params,token);
    }
    return [self ocRawCall:method params:params token:token];
}
- (NSDictionary *)ocRawCall:(NSString *)method params:(NSDictionary *)params token:(NSString *)token {
    @synchronized(self) {
        methodGate(method,nil);
        @try {
            if([method isEqual:@"media.getUrls"]){
                NSArray *items=[params objectForKey:@"items"];
                require(admitMedia(items,[items count],NO,[NSDate timeIntervalSinceReferenceDate]),OCT(@"媒体请求频繁，请稍后重试",@"Media limit reached. Try again shortly."));
            }
            if([NSDate timeIntervalSinceReferenceDate]>=until) [self handshake];
            cJSON *root=cJSON_CreateObject();
            cJSON *calls=cJSON_AddArrayToObject(root,"calls");
            cJSON *call=cJSON_CreateObject();
            cJSON_AddItemToArray(calls,call);
            cJSON_AddNumberToObject(call,"id",1);
            cJSON_AddStringToObject(call,"m",[method UTF8String]);
            cJSON_AddItemToObject(call,"p",encodeValue(params));
            if([token length]) cJSON_AddStringToObject(root,"token",[token UTF8String]);
            if([method isEqual:@"dialogs.get"])OCNetAdd(OCNetDialogs,1);
            if([method isEqual:@"media.getUrls"]){
                OCNetAdd(OCNetMediaRPC,1);
                OCNetAdd(OCNetMediaItems,(unsigned)[[params objectForKey:@"items"] count]);
            }
            NSDictionary *dict=[self liveEvent:post([self sealRoot:root])];
            id results=[dict objectForKey:@"results"];
            id result=[results isKindOfClass:[NSArray class]] && [results count] ? [results objectAtIndex:0] : dict;
            require([result isKindOfClass:[NSDictionary class]],OCT(@"响应格式错误",@"Invalid response"));
            require([[result objectForKey:@"ok"] boolValue],[[result objectForKey:@"err"] description] ?: OCT(@"请求失败",@"Request failed"));
            methodGate(method,@"");
            id value=[result objectForKey:@"r"];
            if([value isKindOfClass:[NSArray class]]) return [NSDictionary dictionaryWithObject:value forKey:@"items"];
            return [value isKindOfClass:[NSDictionary class]] ? value : [NSDictionary dictionary];
        } @catch(NSException *exception){
            methodGate(method,[exception reason] ?: @"RPC_ERROR");
            @throw;
        }
    }
}
- (void)dealloc {
    crypto_wipe(tx,32);
    crypto_wipe(rx,32);
    [super dealloc];
}
@end
