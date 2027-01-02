#import <UIKit/UIKit.h>
static BOOL OCEnglish;
#define OCT(c,e) (OCEnglish?(e):(c))
#import <QuartzCore/QuartzCore.h>
#import <MediaPlayer/MPMoviePlayerController.h>
#import "Wire.h"
#import "OCPlatform.h"
#import "OCRecords.h"
#import "OCDialogPage.h"
#import "OCOutboxFiles.h"
enum { OCOpenChat=1, OCViewProfile, OCGroupInfo, OCEditNote, OCRemoveFriend, OCMute, OCUnmute, OCPin, OCUnpin, OCDeleteChat };
#import "HistoryStore.h"
#import <Security/Security.h>
#include <unistd.h>
#include <errno.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <dirent.h>
#include <stdio.h>
#include <string.h>
#include <limits.h>
#include <float.h>
#include <CommonCrypto/CommonDigest.h>
#include <pthread.h>
#include <mach/mach_time.h>
#include <dlfcn.h>

enum { RecentChatCount=100 }; // messages.getHistory ceiling
static BOOL matchesDirectory(NSDictionary *entry,NSString *query);
static NSString *directoryCount(NSDictionary *entry);
static BOOL touchingScreen;
static BOOL ocMotion=YES;
static BOOL saveInterface(NSString *key,id value){
    NSString *path=ocSettingsPath();
    NSMutableDictionary *prefs=[NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
    [prefs setObject:value forKey:key];return [prefs writeToFile:path atomically:YES];
}
static NSTimeInterval lastTouchEvent;
@interface NSObject (ChatTouchRouting)
- (void)chatTouch:(UITouch *)touch;
@end
@interface OldChatApplication : UIApplication
@end
@implementation OldChatApplication
- (void)sendEvent:(UIEvent *)event {
    NSSet *touches=[event allTouches];
    if([touches count]) {
        touchingScreen=NO;
        for(UITouch *touch in touches) {
            if(touch.phase!=UITouchPhaseEnded && touch.phase!=UITouchPhaseCancelled) { touchingScreen=YES; break; }
        }
        lastTouchEvent=[NSDate timeIntervalSinceReferenceDate];
    }
    UITouch *single=[touches count]==1 ? [touches anyObject] : nil;
    if(!single && [touches count]>1){
        // A finishing finger can share the event with the next Began. Keep the
        // active touch visible to the outside-sheet dismissal path.
        for(UITouch *candidate in touches) if(candidate.phase==UITouchPhaseBegan){single=candidate;break;}
    }
    id delegate=[self delegate];
    if([delegate respondsToSelector:@selector(chatTouch:)]) [delegate chatTouch:single];
    [super sendEvent:event];
}
@end


#if OC_MODERN_SDK
// Optional when launching the universal ARMv7 binary on 3.0/3.1.
extern NSString *const UIKeyboardFrameEndUserInfoKey __attribute__((weak_import));
extern void UIGraphicsBeginImageContextWithOptions(CGSize,BOOL,CGFloat) __attribute__((weak_import));
#endif
static OCDevicePolicy devicePolicy;
static CFAbsoluteTime startTime;
static double sessionMS,cacheMS,directoryMS,applyMS;
static void startupNote(NSString *stage) {
    NSBundle *bundle=[NSBundle mainBundle];
    NSString *path=[OCDataRoot() stringByAppendingPathComponent:@"tmp/startup-state.txt"];
    NSString *line=[NSString stringWithFormat:@"%@ pid=%d %@ %@\n",[[bundle infoDictionary] objectForKey:@"CFBundleVersion"],getpid(),[NSDate date],stage];
    if([stage isEqual:@"initial page ready"])
        line=[line stringByAppendingFormat:@"ready_ms=%.1f session_ms=%.1f cache_ms=%.1f directory_in_cache_ms=%.1f apply_ms=%.1f\n",
              (CFAbsoluteTimeGetCurrent()-startTime)*1000,sessionMS,cacheMS,directoryMS,applyMS];
    [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
static void crashNote(NSException *e) {
    NSString *path=[OCDataRoot() stringByAppendingPathComponent:@"tmp/exception.txt"];
    NSString *report=[NSString stringWithFormat:@"%@ pid=%d %@\n%@\n%@",
        [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleVersion"],getpid(),[NSDate date],[e name],[e reason]];
    [report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
#include "OCSession.inc"

static NSString *indexName(NSString *name) {
    if(![name length]) return @"~";
    if([name canBeConvertedToEncoding:NSASCIIStringEncoding]){
        NSString *key=[name uppercaseString];
        unichar first=[key characterAtIndex:0];
        return first>='A' && first<='Z'?key:[@"~" stringByAppendingString:key];
    }
    NSMutableString *value=[[name mutableCopy] autorelease];
    CFStringTransform((CFMutableStringRef)value,NULL,kCFStringTransformMandarinLatin,false);
    CFStringTransform((CFMutableStringRef)value,NULL,kCFStringTransformStripCombiningMarks,false);
    NSString *key=[value uppercaseString];
    if(![key length] || [key characterAtIndex:0]<'A' || [key characterAtIndex:0]>'Z') key=[@"~" stringByAppendingString:key];
    return key;
}
static NSString *cachedIndexName(NSString *title,NSMutableDictionary *cache){
    if(![title length])return @"~";
    NSString *key=[cache objectForKey:title];
    if(key)return key;
    key=indexName(title);
    if([cache count]>=768)[cache removeAllObjects];
    [cache setObject:key forKey:title];return key;
}
static NSArray *preparedDirectory(NSArray *source,NSMutableDictionary *cache) {
    BOOL sorted=YES; NSString *previous=nil;
    for(id item in source){
        NSString *key=field(item,@"alphabet");
        if(!key || (previous && [previous compare:key]==NSOrderedDescending)){sorted=NO;break;}
        previous=key;
    }
    if(sorted)return [[source copy] autorelease];
    NSMutableArray *ordered=[NSMutableArray arrayWithCapacity:[source count]];
    for(id entry in source) {
        if(![entry isKindOfClass:[NSDictionary class]]) continue;
        if(field(entry,@"alphabet")) { [ordered addObject:entry]; continue; }
        NSMutableDictionary *model=[NSMutableDictionary dictionaryWithDictionary:entry];
        [model setObject:cachedIndexName(field(entry,@"title"),cache) forKey:@"alphabet"];
        [ordered addObject:model];
    }
    [ordered sortUsingDescriptors:[NSArray arrayWithObject:[[[NSSortDescriptor alloc] initWithKey:@"alphabet" ascending:YES] autorelease]]];
    return ordered;
}
static NSString *titleIDString(id value) {
    if([value isKindOfClass:[NSString class]]) return [value length]?value:nil;
    if([value isKindOfClass:[NSNumber class]]) return [NSString stringWithFormat:@"%lld",[value longLongValue]];
    return nil;
}
static UIColor *titleColorFromHex(NSString *value, UIColor *fallback) {
    if(![value isKindOfClass:[NSString class]]) return fallback;
    NSString *trimmed=[value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    const char *hex=[trimmed UTF8String];
    if(!hex) return fallback;
    if(hex[0]=='#') hex++;
    if(strlen(hex)!=6) return fallback;
    unsigned int rgb=0;
    for(int i=0;i<6;i++) {
        char c=hex[i]; int digit=-1;
        if(c>='0' && c<='9') digit=c-'0';
        else if(c>='a' && c<='f') digit=c-'a'+10;
        else if(c>='A' && c<='F') digit=c-'A'+10;
        if(digit<0) return fallback;
        rgb=(rgb<<4)|(unsigned int)digit;
    }
    return [UIColor colorWithRed:((rgb>>16)&255)/255.0 green:((rgb>>8)&255)/255.0 blue:(rgb&255)/255.0 alpha:1];
}
static NSArray *titleColorValues(void) {
    static NSArray *colors=nil;
    if(!colors) colors=[[NSArray alloc] initWithObjects:@"#4A90E2",@"#2E9E5B",@"#E67E22",@"#8E44AD",@"#D64541",nil];
    return colors;
}
static NSArray *titleColorNames(void) {
    static NSArray *names=nil;
    if(!names) names=[[NSArray alloc] initWithObjects:OCT(@"蓝",@"Blue"),OCT(@"绿",@"Green"),OCT(@"橙",@"Orange"),OCT(@"紫",@"Purple"),OCT(@"红",@"Red"),nil];
    return names;
}
static NSDictionary *normalizedTitleRecord(NSDictionary *raw,BOOL ownedDefault) {
    if(![raw isKindOfClass:[NSDictionary class]]) return nil;
    NSString *titleID=titleIDString([raw objectForKey:@"title_id"] ?: [raw objectForKey:@"id"]);
    if(![titleID length]) return nil;
    NSString *name=field(raw,@"name") ?: field(raw,@"text") ?: field(raw,@"title") ?: OCT(@"称号",@"Title");
    NSString *color=field(raw,@"color") ?: field(raw,@"hex") ?: @"#4A90E2";
    BOOL owned=ownedDefault || [[raw objectForKey:@"owned"] boolValue] || [[raw objectForKey:@"unlocked"] boolValue] || [[raw objectForKey:@"equipped"] boolValue] || [[raw objectForKey:@"wearing"] boolValue];
    BOOL equipped=[[raw objectForKey:@"equipped"] boolValue] || [[raw objectForKey:@"wearing"] boolValue];
    BOOL custom=[[raw objectForKey:@"custom"] boolValue];
    long long price=number([raw objectForKey:@"price"] ?: [raw objectForKey:@"coin_price"] ?: [raw objectForKey:@"cost"]);
    NSString *summary=field(raw,@"description") ?: field(raw,@"desc") ?: @"";
    return [NSDictionary dictionaryWithObjectsAndKeys:
        titleID,@"title_id",name,@"title",color,@"color",summary,@"summary",
        [NSNumber numberWithBool:owned],@"owned",[NSNumber numberWithBool:equipped],@"equipped",
        [NSNumber numberWithBool:custom],@"custom",[NSNumber numberWithLongLong:price],@"price",nil];
}
static BOOL isImage(NSDictionary *row) {
    if(isRecalled(row)) return NO;
    return number([row objectForKey:@"type"])==2 || [field(row,@"msg_type") isEqual:@"image"] ||
           [field(row,@"message_type") isEqual:@"image"] || [field(row,@"type") isEqual:@"image"];
}
static NSString *jsonLabel(cJSON *root,const char *key);
static long long jsonInteger(cJSON *root,const char *key);
// The height pass, visible cells, search and download all see the same metadata.
// Cache immutable JSON bodies per thread; exports never touch the UI cache.
static NSDictionary *richInfo(NSDictionary *row){
    id direct=[row objectForKey:@"video"];
    if([direct isKindOfClass:[NSDictionary class]])return direct;
    NSString *body=field(row,@"body");
    if(![body hasPrefix:@"{"])return nil;
    NSMutableDictionary *local=[[NSThread currentThread] threadDictionary];
    NSMutableDictionary *cache=[local objectForKey:@"OCRichInfo"];
    NSDictionary *hit=[cache objectForKey:body];
    if(hit)return hit;
    cJSON *root=cJSON_Parse([body UTF8String]);
    cJSON *video=cJSON_GetObjectItemCaseSensitive(root,"video");
    NSMutableDictionary *out=[NSMutableDictionary dictionary];
    NSString *name=jsonLabel(video,"file_name") ?: jsonLabel(video,"filename") ?: jsonLabel(video,"name") ?: jsonLabel(root,"file_name") ?: jsonLabel(root,"filename") ?: jsonLabel(root,"name");
    if([name length])[out setObject:name forKey:@"file_name"];
    if(cJSON_IsObject(video))[out setObject:@"1" forKey:@"nested"];
    if(jsonInteger(root,"emoji")>0 || cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(root,"emoji")) || [jsonLabel(root,"kind") isEqual:@"emoji"])
        [out setObject:@"1" forKey:@"emoji"];
    const char *keys[]={"media_id","thumb_media_id","duration_ms","size","width","height","w","h"};
    for(int i=0;i<8;i++){
        long long v=jsonInteger(video,keys[i]);
        if(v<=0)v=jsonInteger(root,keys[i]);
        if(v>0)[out setObject:[NSNumber numberWithLongLong:v] forKey:[NSString stringWithUTF8String:keys[i]]];
    }
    cJSON_Delete(root);
    if([body length]<=4096){
        if(!cache){cache=[NSMutableDictionary dictionary];[local setObject:cache forKey:@"OCRichInfo"];}
        if([cache count]>=64)[cache removeAllObjects];
        [cache setObject:out forKey:body];
    }
    return out;
}
static BOOL stickerFlag(id extra){
    return [extra isKindOfClass:[NSDictionary class]] && (number([extra objectForKey:@"emoji"])>0 || [field(extra,@"kind") isEqual:@"emoji"]);
}
static BOOL stickerImage(NSDictionary *row){
    id ext=[row objectForKey:@"ext"];
    if(stickerFlag(row) || stickerFlag([row objectForKey:@"extra"]) || ([ext isKindOfClass:[NSDictionary class]] && stickerFlag([ext objectForKey:@"extra"])))return YES;
    NSString *body=field(row,@"body");
    return [body hasPrefix:@"{"] && [body rangeOfString:@"emoji"].location!=NSNotFound && stickerFlag(richInfo(row));
}
#include "OCDisplayText.h"
#if OC_MODERN_SDK
typedef CFTypeRef (*OCEmojiFontForString)(CFTypeRef,CFStringRef,CFRange);
typedef CFStringRef (*OCEmojiFontName)(CFTypeRef);
typedef bool (*OCEmojiGlyphCheck)(CFTypeRef,const UniChar*,CGGlyph*,CFIndex);
static int emojiRuntimeState=0;
typedef CFTypeRef (*OCEmojiCreateBase)(CFStringRef,CGFloat,const CGAffineTransform *);
static CFTypeRef emojiBase;
static OCEmojiFontForString emojiFontForString;
static OCEmojiFontName emojiFontName;
static OCEmojiGlyphCheck emojiGlyphCheck;
static NSMutableString *emojiProbe;
static BOOL ocEmojiRuntimeAvailable(void){
    if(emojiRuntimeState==0){
        @synchronized([NSString class]){
            if(emojiRuntimeState==0){
                void *library=dlopen("/System/Library/Frameworks/CoreText.framework/CoreText",RTLD_LAZY);
                if(library) {
                    emojiFontForString=(OCEmojiFontForString)dlsym(library,"CTFontCreateForString");
                    emojiFontName=(OCEmojiFontName)dlsym(library,"CTFontCopyPostScriptName");
                    emojiGlyphCheck=(OCEmojiGlyphCheck)dlsym(library,"CTFontGetGlyphsForCharacters");
                }
                if(emojiFontForString && emojiFontName && emojiGlyphCheck){
                    OCEmojiCreateBase create=(OCEmojiCreateBase)dlsym(library,"CTFontCreateWithName");
                    if(create)emojiBase=create(CFSTR("Helvetica"),16,NULL);
                }
                emojiRuntimeState=emojiBase?1:-1;
            }
        }
    }
    return emojiRuntimeState==1;
}
static unsigned ocEmojiScalar(NSString *s,NSUInteger index,NSUInteger count,NSUInteger *length){
    unichar high=[s characterAtIndex:index];
    if(high>=0xd800 && high<=0xdbff && index+1<count){
        unichar low=[s characterAtIndex:index+1];
        if((low&0xfc00)==0xdc00){
            if(length)*length=2;
            return 0x10000+(((unsigned)high-0xd800)<<10)+((unsigned)low-0xdc00);
        }
    }
    if(length)*length=1;
    return high;
}
static BOOL ocNativeEmoji(NSString *cluster){
    static NSMutableDictionary *known;
    NSNumber *cached=nil;
    @synchronized([NSString class]){
        if(!known) known=[[NSMutableDictionary alloc] init];
        cached=[known objectForKey:cluster];
    }
    if(cached) return [cached boolValue];
    BOOL supported=NO;
    NSString *fontLabel=nil;
    CFTypeRef match=emojiFontForString(emojiBase,(CFStringRef)cluster,CFRangeMake(0,(CFIndex)[cluster length]));
    if(match){
        CFStringRef name=emojiFontName(match);
        if(name){
            supported=CFStringFind(name,CFSTR("LastResort"),kCFCompareCaseInsensitive).location==kCFNotFound;
            fontLabel=[(NSString *)name copy];
            CFRelease(name);
        }
        if(supported){
            // A fallback font for the whole cluster can still miss a scalar
            // inside it (skin tone, new emoji, regional pair). Verify every
            // scalar we intend to draw; ZWJ/VS16 are shaping controls.
            NSUInteger length=[cluster length],i=0;
            while(i<length && supported){
                NSUInteger units=1;
                unsigned scalar=ocEmojiScalar(cluster,i,length,&units);
                if(scalar!=0x200d && scalar!=0xfe0f){
                    UniChar chars[2];CGGlyph glyphs[2]={0,0};
                    if(scalar>=0x10000){
                        scalar-=0x10000;
                        chars[0]=(UniChar)(0xd800+(scalar>>10));
                        chars[1]=(UniChar)(0xdc00+(scalar&0x3ff));
                    }else chars[0]=(UniChar)scalar;
                    if(!emojiGlyphCheck(match,chars,glyphs,(CFIndex)units) || !glyphs[0])supported=NO;
                }
                i+=units;
            }
        }
        CFRelease(match);
    }
    @synchronized([NSString class]){
        if(!emojiProbe)emojiProbe=[[NSMutableString alloc] init];
        if([emojiProbe length]<3000)
            [emojiProbe appendFormat:@"U+%04x supported=%d font=%@\n",[cluster length]?[cluster characterAtIndex:0]:0,supported,fontLabel ?: @"-"];
    }
    [fontLabel release];
    @synchronized([NSString class]){
        if([known count]>=256)[known removeAllObjects];
        [known setObject:[NSNumber numberWithBool:supported] forKey:cluster];
    }
    return supported;
}
#endif
static NSString *readableEmoji(NSString *s){
#if OC_MODERN_SDK
    if([s length] && [NSThread isMainThread] && ocEmojiRuntimeAvailable())
        return ocDisplayText(s,ocNativeEmoji);
#endif
    return readableEmojiLegacy(s);
}
// Text-only measurement cache shared across conversations. Dimensions depend
// solely on the displayed text, the message font and the fixed bubble measure.
static NSMutableDictionary *textMeasureCache;
static BOOL textMeasureDirty;
static NSString *ocTextMeasurePath(void) {
    return [OCDataRoot() stringByAppendingPathComponent:@"tmp/text-measures-v2.plist"];
}
static NSString *ocTextMeasureKey(NSString *text,UIFont *font,CGFloat width) {
    NSData *data=[text dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    if(!data)return nil;
    CC_SHA256([data bytes],(CC_LONG)[data length],digest);
    static const char alphabet[]="0123456789abcdef";
    char hex[CC_SHA256_DIGEST_LENGTH*2+1];
    for(int i=0;i<CC_SHA256_DIGEST_LENGTH;i++){hex[2*i]=alphabet[digest[i]>>4];hex[2*i+1]=alphabet[digest[i]&15];}
    hex[sizeof(hex)-1]=0;
    return [NSString stringWithFormat:@"%d|%.0f|%s",(int)font.pointSize,width,hex];
}
static void ocDeleteLegacyMeasures(void){
    [[NSFileManager defaultManager] removeItemAtPath:[OCDataRoot() stringByAppendingPathComponent:@"tmp/text-measures.plist"] error:NULL];
}
static CGSize ocMeasuredTextSize(NSString *text,UIFont *font,CGFloat width) {
    NSUInteger limit=devicePolicy.tier==0?1200:(devicePolicy.tier<=1?2000:3000);
    if(!textMeasureCache){
        textMeasureCache=[[NSMutableDictionary alloc] initWithContentsOfFile:ocTextMeasurePath()];
        if(!textMeasureCache)textMeasureCache=[[NSMutableDictionary alloc] init];
        if([textMeasureCache count]>limit)[textMeasureCache removeAllObjects];
    }
    NSString *key=ocTextMeasureKey(text,font,width);
    if(!key)return [text sizeWithFont:font constrainedToSize:CGSizeMake(width,1000) lineBreakMode:UILineBreakModeWordWrap];
    NSArray *cached=[textMeasureCache objectForKey:key];
    if([cached isKindOfClass:[NSArray class]] && [cached count]==2 &&
       [[cached objectAtIndex:0] isKindOfClass:[NSNumber class]] && [[cached objectAtIndex:1] isKindOfClass:[NSNumber class]]){
        CGFloat w=[[cached objectAtIndex:0] floatValue],h=[[cached objectAtIndex:1] floatValue];
        if(w>=0 && w<=width+1 && h>=0 && h<=1000)return CGSizeMake(w,h);
    }
    CGSize size=[text sizeWithFont:font constrainedToSize:CGSizeMake(width,1000) lineBreakMode:UILineBreakModeWordWrap];
    if([textMeasureCache count]>=limit){
        NSMutableArray *batch=[NSMutableArray arrayWithCapacity:32];
        for(NSString *old in textMeasureCache){[batch addObject:old];if([batch count]>=32)break;}
        [textMeasureCache removeObjectsForKeys:batch];
    }
    // Property-list safe: NSString keys and a two-number array value.
    [textMeasureCache setObject:[NSArray arrayWithObjects:[NSNumber numberWithFloat:size.width],[NSNumber numberWithFloat:size.height],nil] forKey:key];
    textMeasureDirty=YES;
    return size;
}
static void ocFlushTextMeasures(void) {
    if(!textMeasureDirty || !textMeasureCache)return;
    NSString *path=ocTextMeasurePath();
    if([textMeasureCache writeToFile:path atomically:YES]){chmod([path fileSystemRepresentation],0600);textMeasureDirty=NO;}
}
static void ocClearTextMeasures(void) {
    [textMeasureCache release];textMeasureCache=nil;
    ocDeleteLegacyMeasures();
    textMeasureDirty=NO;
    [[NSFileManager defaultManager] removeItemAtPath:ocTextMeasurePath() error:NULL];
}
#if OC_MODERN_SDK
static void ocFlushEmojiProbe(void) {
    if(![emojiProbe length])return;
    [emojiProbe writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/emoji-probe.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
#else
static void ocFlushEmojiProbe(void) {}
#endif
// Lightweight scroll diagnostics. Written only at rest, never per frame.
static NSUInteger cellBindCount,cellBindOver16,cellBindOver33,layoutMissTimed;
static NSUInteger cellBindCreated,cellBindReused;
static double cellBindTotalMS,cellBindPeakMS,layoutMissTotalMS,layoutMissPeakMS;
static void ocRecordCellBind(NSTimeInterval start) {
    double ms=([NSDate timeIntervalSinceReferenceDate]-start)*1000.0;
    cellBindCount++;cellBindTotalMS+=ms;
    if(ms>cellBindPeakMS)cellBindPeakMS=ms;
    if(ms>16.7)cellBindOver16++;
    if(ms>33.4)cellBindOver33++;
}
static void ocFlushScrollTiming(void) {
    if(!cellBindCount && !layoutMissTimed)return;
    NSString *text=[NSString stringWithFormat:@"binds=%lu avg_ms=%.2f peak_ms=%.2f over16=%lu over33=%lu created=%lu reused=%lu layout_misses=%lu miss_avg_ms=%.2f miss_peak_ms=%.2f\n",
        (unsigned long)cellBindCount,cellBindCount?cellBindTotalMS/cellBindCount:0.0,cellBindPeakMS,
        (unsigned long)cellBindOver16,(unsigned long)cellBindOver33,(unsigned long)cellBindCreated,(unsigned long)cellBindReused,(unsigned long)layoutMissTimed,
        layoutMissTimed?layoutMissTotalMS/layoutMissTimed:0.0,layoutMissPeakMS];
    [text writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/scroll-timing.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
static long long movieValue(NSDictionary *row,NSString *key){
    long long v=number([row objectForKey:key]);
    return v>0?v:number([richInfo(row) objectForKey:key]);
}
static long long videoPosterID(NSDictionary *row) {
    long long type=number([row objectForKey:@"type"]);
    return (type==4 || type==9)?movieValue(row,@"thumb_media_id"):0;
}
static NSString *movieExtension(NSDictionary *row) {
    long long type=number([row objectForKey:@"type"]);
    if((type!=3 && type!=4 && type!=9) || isRecalled(row)) return nil;
    NSDictionary *info=richInfo(row);
    NSString *name=field(row,@"filename") ?: field(row,@"file_name") ?: field(info,@"file_name") ?: (info?nil:field(row,@"body"));
    NSString *ext=[[name pathExtension] lowercaseString];
    if(type==3){
        if([ext isEqual:@"wav"] || [ext isEqual:@"aac"] || [ext isEqual:@"mp3"])return ext;
        return @"m4a";
    }
    if([ext isEqual:@"mp4"] || [ext isEqual:@"mov"] || [ext isEqual:@"m4v"] || [ext isEqual:@"3gp"] || [ext isEqual:@"qt"])return ext;
    return type==9 || [info objectForKey:@"nested"] || movieValue(row,@"duration_ms")>0 || videoPosterID(row)>0?@"mp4":nil;
}
static BOOL videoMessage(NSDictionary *row){
    long long type=number([row objectForKey:@"type"]);
    return (type==9 || type==4) && movieExtension(row)!=nil;
}
static long long videoBytes(NSDictionary *row){
    long long bytes=movieValue(row,@"size");
    return bytes>0?bytes:number([row objectForKey:@"file_size"]);
}
static BOOL isFileMessage(NSDictionary *row) {
    return !isRecalled(row) && number([row objectForKey:@"type"])==4 && !movieExtension(row);
}
static NSString *attachmentName(NSDictionary *row) {
    NSString *name=field(row,@"filename") ?: field(row,@"file_name");
    NSString *body=field(row,@"body");
    if(!name && [body hasPrefix:@"{"]) {
        cJSON *json=cJSON_Parse([body UTF8String]);
        cJSON *file=cJSON_GetObjectItemCaseSensitive(json,"file");
        name=jsonLabel(file,"filename") ?: jsonLabel(file,"file_name") ?: jsonLabel(json,"filename") ?: jsonLabel(json,"file_name") ?: jsonLabel(json,"name");
        cJSON_Delete(json);
    } else if(!name && ![body hasPrefix:@"ocmedia://"]) name=body;
    name=[name lastPathComponent];
    if(![name length] || [name isEqual:@"."] || [name isEqual:@".."] || [name isEqual:@"/"]) return OCT(@"未命名文件",@"Untitled file");
    return name;
}
static NSString *cachedAttachmentName(long long account,long long media,NSString *name) {
    if([name length]>44) {
        NSString *extension=[name pathExtension];
        name=[name substringToIndex:[name rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,36)].length];
        if([extension length] && [extension length]<=8) name=[name stringByAppendingPathExtension:extension];
    }
    return [NSString stringWithFormat:@"media-%lld-%lld-file-%@",account,media,name];
}
// Original attachments keep their exported names, but identity is account/media.
static NSString *attachmentPrefix(long long account,long long mid) {
    return [NSString stringWithFormat:@"media-%lld-%lld-file-",account,mid];
}
static BOOL regularAttachment(NSString *path){
    struct stat info;
    return lstat([path fileSystemRepresentation],&info)==0 && S_ISREG(info.st_mode) && info.st_size>0;
}
static NSString *existingAttachment(NSString *folder,long long account,long long mid,NSString *preferred){
    if(regularAttachment([folder stringByAppendingPathComponent:preferred]))return preferred;
    NSString *prefix=attachmentPrefix(account,mid);
    for(NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:NULL])
        if([name hasPrefix:prefix] && regularAttachment([folder stringByAppendingPathComponent:name]))return name;
    return nil;
}
static NSString *fileSize(long long bytes) {
    if(bytes<=0) return OCT(@"大小未知",@"Size unknown");
    if(bytes<1024) return [NSString stringWithFormat:@"%lld B",bytes];
    if(bytes<1048576) return [NSString stringWithFormat:@"%.1f KB",(unsigned int)bytes/1024.0];
    return [NSString stringWithFormat:@"%.2f MB",(unsigned int)MIN(bytes,4294967295LL)/1048576.0];
}
static id plistValue(id value) {
    if([value isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *out=[NSMutableDictionary dictionary];
        for(id key in value) { id v=plistValue([value objectForKey:key]); if(v) [out setObject:v forKey:key]; }
        return out;
    }
    if([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *out=[NSMutableArray array];
        for(id item in value) { id v=plistValue(item); if(v) [out addObject:v]; }
        return out;
    }
    return value==[NSNull null]?nil:value;
}
static BOOL saveCache(id value, NSString *path) {
    if(![plistValue(value) writeToFile:path atomically:YES]) return NO;
    chmod([path fileSystemRepresentation],0600);
    return YES;
}
static NSString *jsonLabel(cJSON *root,const char *key) {
    cJSON *v=cJSON_GetObjectItemCaseSensitive(root,key);
    return cJSON_IsString(v)?[NSString stringWithUTF8String:v->valuestring]:nil;
}
static long long jsonInteger(cJSON *root,const char *key) {
    cJSON *value=cJSON_GetObjectItemCaseSensitive(root,key);
    if(cJSON_IsNumber(value)) return [[NSNumber numberWithDouble:value->valuedouble] longLongValue];
    if(cJSON_IsString(value)) return strtoll(value->valuestring,NULL,10);
    return 0;
}
static long long voiceMilliseconds(NSDictionary *row){
    NSDictionary *ext=record([row objectForKey:@"ext"]),*extra=record([row objectForKey:@"extra"]);
    long long ms=number([record([ext objectForKey:@"extra"]) objectForKey:@"duration_ms"]);
    if(ms<=0)ms=number([extra objectForKey:@"duration_ms"]);
    if(ms<=0)ms=number([record([extra objectForKey:@"extra"]) objectForKey:@"duration_ms"]);
    if(ms<=0)ms=number([row objectForKey:@"duration_ms"]);
    if(ms<=0)ms=number([ext objectForKey:@"duration_ms"]);
    if(ms<=0)ms=number([record([row objectForKey:@"body"]) objectForKey:@"duration_ms"]);
    if(ms<=0)ms=number([richInfo(row) objectForKey:@"duration_ms"]);
    return (ms>0 && ms<=86400000)?ms:0;
}
static NSString *bodyText(NSDictionary *row) {
    if(isRecalled(row)) return OCT(@"消息已撤回",@"Message recalled");
    if(isImage(row)) {
        if(stickerImage(row))return OCT(@"[表情]",@"[Sticker]");
        long long bytes=number([row objectForKey:@"size"] ?: [row objectForKey:@"file_size"]);
        return bytes>0 ? [NSString stringWithFormat:OCT(@"图片 · %@ · 点按下载",@"Image · %@ · Download"),fileSize(bytes)] : OCT(@"图片 · 点按查看大小",@"Image · Tap for size");
    }
    if(movieExtension(row)) {
        if(number([row objectForKey:@"type"])==3) {
            long long ms=voiceMilliseconds(row);
            return ms>0?[NSString stringWithFormat:OCT(@"语音  %lld″",@"Voice  %lld″"),(ms+999)/1000]:OCT(@"语音消息",@"Voice message");
        }
        long long bytes=videoBytes(row);
        return [NSString stringWithFormat:@"%@ · %@",OCT(@"视频",@"Video"),bytes>0?fileSize(bytes):OCT(@"点按查看大小",@"Tap for size")];
    }
    int kind=(int)number([row objectForKey:@"type"]);
    NSString *const types[]={OCT(@"消息",@"Chats"),OCT(@"文字",@"Text"),OCT(@"图片",@"Photo"),OCT(@"语音",@"Voice"),OCT(@"文件",@"Files"),OCT(@"红包",@"Red packet"),OCT(@"系统消息",@"System"),OCT(@"名片",@"Card"),OCT(@"小程序",@"Mini apps"),OCT(@"视频",@"Video")};
    NSString *prefix=(kind>2 && kind<10)?types[kind]:nil;
    NSString *s=field(row,@"body") ?: field(row,@"text") ?: field([row objectForKey:@"body"],@"text");
    if([s hasPrefix:@"[[OC_FWD_V1]]"]) return OCT(@"聊天记录 · 点按查看",@"Chat history · Tap to view");
    if([s hasPrefix:@"{"]) {
        cJSON *root=cJSON_Parse([s UTF8String]);
        NSString *summary=jsonLabel(root,"text") ?: jsonLabel(root,"filename") ?: jsonLabel(root,"name") ?: jsonLabel(root,"title") ?: jsonLabel(root,"content");
        cJSON *card=cJSON_GetObjectItemCaseSensitive(root,"card");
        if(card) {
            NSString *name=jsonLabel(card,"nickname") ?: jsonLabel(card,"title") ?: jsonLabel(card,"name") ?: jsonLabel(card,"username");
            NSString *kind=[jsonLabel(card,"kind") isEqual:@"group"]?OCT(@"群聊名片",@"Group card"):OCT(@"用户名片",@"Contact card");
            summary=[NSString stringWithFormat:OCT(@"%@\n%@\n查看名片 ›",@"%@\n%@\nView card ›"),kind,name ?: OCT(@"查看资料",@"View profile")];
            prefix=nil;
        }
        cJSON *mini=cJSON_GetObjectItemCaseSensitive(root,"miniapp");
        if(mini) summary=jsonLabel(mini,"title") ?: jsonLabel(mini,"name") ?: OCT(@"小程序",@"Mini apps");
        s=summary ?: (kind==6?OCT(@"群聊状态已更新",@"Group updated"):OCT(@"暂不展开详情",@"Details unavailable"));
        cJSON_Delete(root);
    }
    s=clipLabel(s,800);
    if(prefix) return [NSString stringWithFormat:@"%@%@",prefix,[s length]?[@" · " stringByAppendingString:s]:@""];
    if(!s) return OCT(@"暂不支持的消息",@"Unsupported message");
    return s;
}
// The composer and quote cap describe the original. Download actions belong only in the media cell.
static NSString *quoteExcerpt(NSDictionary *row){
    if(number([row objectForKey:@"local_removed"]))return OCT(@"原消息已删除",@"Original message deleted");
    if(isRecalled(row))return OCT(@"原消息已撤回",@"Original message recalled");
    if(isImage(row))return OCT(@"[图片]",@"[Photo]");
    long long kind=number([row objectForKey:@"type"]);
    if(kind==3)return OCT(@"[语音]",@"[Voice]");
    if(kind==9 || movieExtension(row))return OCT(@"[视频]",@"[Video]");
    if(kind==4)return OCT(@"[文件]",@"[File]");
    return bodyText(row);
}
static NSDictionary *messageQuote(NSDictionary *row,long long cid) {
    NSString *body=field(row,@"body");
    long long seq=number([row objectForKey:@"reply_seq"]);
    if(![body hasPrefix:@"{"] || [body rangeOfString:@"\"quote\""].location==NSNotFound)
        return seq>0?[NSDictionary dictionaryWithObject:[NSNumber numberWithLongLong:seq] forKey:@"seq"]:nil;
    cJSON *json=cJSON_Parse([body UTF8String]);
    cJSON *quote=cJSON_GetObjectItemCaseSensitive(json,"quote");
    NSString *identifier=jsonLabel(quote,"id");
    NSArray *parts=[identifier componentsSeparatedByString:@":"];
    if([parts count]==1 && number(identifier)>0) seq=number(identifier);
    else if([parts count]==2 && number([parts objectAtIndex:0])==cid) seq=number([parts objectAtIndex:1]);
    else if([parts count]>1) seq=0;
    NSString *type=jsonLabel(quote,"type");
    NSString *preview=[type isEqual:@"image"]?OCT(@"[图片]",@"[Photo]"):jsonLabel(quote,"text");
    NSMutableDictionary *result=nil;
    if(cJSON_IsObject(quote)) {
        result=[NSMutableDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithLongLong:seq],@"seq",
            jsonLabel(quote,"name") ?: @"",@"name",preview ?: @"",@"preview",nil];
        cJSON *userID=cJSON_GetObjectItemCaseSensitive(quote,"uid");
        if(cJSON_IsNumber(userID)) [result setObject:[NSNumber numberWithDouble:userID->valuedouble] forKey:@"uid"];
        if(cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(quote,"recalled"))) {
            [result setObject:OCT(@"原消息已撤回",@"Original message recalled") forKey:@"preview"];
            [result setObject:[NSNumber numberWithInt:0] forKey:@"seq"];
        }
    }
    cJSON_Delete(json);
    return result;
}

static BOOL imageWithinLimit(NSString *path,unsigned long maxEdge,unsigned long maxPixels) {
    if(![path length])return NO;
    FILE *f=fopen([path fileSystemRepresentation],"rb");
    if(!f) return NO;
    unsigned char h[24]={0}; unsigned long w=0,height=0;
    size_t headerBytes=fread(h,1,24,f);
    if(headerBytes>=10 && (!memcmp(h,"GIF87a",6) || !memcmp(h,"GIF89a",6))) {
        w=h[6]|((unsigned long)h[7]<<8);
        height=h[8]|((unsigned long)h[9]<<8);
    } else if(headerBytes==24 && !memcmp(h,"\211PNG\r\n\032\n",8)) {
        w=((unsigned long)h[16]<<24)|(h[17]<<16)|(h[18]<<8)|h[19];
        height=((unsigned long)h[20]<<24)|(h[21]<<16)|(h[22]<<8)|h[23];
    } else if(headerBytes>=2 && h[0]==0xff && h[1]==0xd8 && !ferror(f) && fseek(f,2,SEEK_SET)==0){
        for(int n=0;n<512;n++) {
            int c=fgetc(f); if(c!=0xff) break;
            do { c=fgetc(f); } while(c==0xff);
            if(c<0 || c==0xda || c==0xd9) break;
            if(c==0x01 || (c>=0xd0 && c<=0xd7)) continue;
            int a=fgetc(f); if(a==EOF)break;
            int b=fgetc(f); if(b==EOF)break;
            int length=(a<<8)|b; if(length<2) break;
            if((c>=0xc0 && c<=0xc3) || (c>=0xc5 && c<=0xc7) || (c>=0xc9 && c<=0xcb) || (c>=0xcd && c<=0xcf)) {
                unsigned char dims[5];
                if(length>=7 && fread(dims,1,5,f)==5) { height=(dims[1]<<8)|dims[2]; w=(dims[3]<<8)|dims[4]; }
                break;
            }
            if(fseek(f,length-2,SEEK_CUR)) break;
        }
    }
    fclose(f);
    return w>0 && height>0 && w<=maxEdge && height<=maxEdge && (unsigned long long)w*height<=maxPixels;
}
static BOOL safeImageFile(NSString *path) {
    return imageWithinLimit(path,2048,2000000);
}
static BOOL previewableFile(NSString *path) {
    return imageWithinLimit(path,devicePolicy.tier?4096:2048,OCPreviewPixels(devicePolicy.tier));
}
static UIImage *previewPicture(NSString *path){
    return previewableFile(path)?[UIImage imageWithContentsOfFile:path]:nil;
}
static UIImage *tabIcon(int index) {
    UIGraphicsBeginImageContext(CGSizeMake(30,30));
    CGContextRef c=UIGraphicsGetCurrentContext();
    CGContextSetGrayFillColor(c,1,1);
    if(index==0) {
        CGContextFillEllipseInRect(c,CGRectMake(2,3,26,20));
        CGContextMoveToPoint(c,6,17); CGContextAddLineToPoint(c,5,28); CGContextAddLineToPoint(c,17,20); CGContextFillPath(c);
    } else if(index==1 || index==3) {
        CGContextFillEllipseInRect(c,CGRectMake(10,2,10,10));
        CGContextFillEllipseInRect(c,CGRectMake(5,14,20,15));
        if(index==1) { CGContextFillEllipseInRect(c,CGRectMake(1,6,7,7)); CGContextFillRect(c,CGRectMake(1,16,5,10)); }
    } else {
        CGContextSetLineWidth(c,2); CGContextSetGrayStrokeColor(c,1,1); CGContextStrokeEllipseInRect(c,CGRectMake(2,2,26,26));
        CGContextMoveToPoint(c,22,7); CGContextAddLineToPoint(c,12,12); CGContextAddLineToPoint(c,7,23); CGContextAddLineToPoint(c,18,18); CGContextClosePath(c); CGContextFillPath(c);
    }
    UIImage *icon=UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext(); return icon;
}
static UILabel *label(CGRect rect, CGFloat size) {
    UILabel *v=[[[UILabel alloc] initWithFrame:rect] autorelease];
    v.font=[UIFont systemFontOfSize:size];
    v.backgroundColor=[UIColor clearColor];
    return v;
}
static UITextField *input(CGRect rect,NSString *hint) {
    UITextField *v=[[[UITextField alloc] initWithFrame:rect] autorelease];
    v.placeholder=hint;
    v.borderStyle=UITextBorderStyleRoundedRect;
    v.autocapitalizationType=UITextAutocapitalizationTypeNone;
    v.autocorrectionType=UITextAutocorrectionTypeNo;
    v.contentVerticalAlignment=UIControlContentVerticalAlignmentCenter;
    return v;
}
static UIBarButtonItem *ocCloseButton(id target,SEL action) {
    return [[[UIBarButtonItem alloc] initWithTitle:OCT(@"关闭",@"Close")
        style:UIBarButtonItemStyleBordered target:target action:action] autorelease];
}
static UIImage *chatGlyph(BOOL down) {
    static UIImage *glyphs[2];
    int index=down?1:0;
    if(glyphs[index]) return glyphs[index];
    UIGraphicsBeginImageContext(CGSizeMake(20,20));
    CGContextRef ctx=UIGraphicsGetCurrentContext();
    CGContextSetLineWidth(ctx,2.4);
    CGContextSetLineCap(ctx,kCGLineCapRound);
    CGContextSetLineJoin(ctx,kCGLineJoinRound);
    CGContextSetRGBStrokeColor(ctx,down?1:.24,down?1:.31,down?1:.38,1);
    CGContextMoveToPoint(ctx,10,3);
    CGContextAddLineToPoint(ctx,10,17);
    if(down) {
        CGContextMoveToPoint(ctx,4,11);
        CGContextAddLineToPoint(ctx,10,17);
        CGContextAddLineToPoint(ctx,16,11);
    } else {
        CGContextMoveToPoint(ctx,3,10);
        CGContextAddLineToPoint(ctx,17,10);
    }
    CGContextStrokePath(ctx);
    glyphs[index]=[UIGraphicsGetImageFromCurrentImageContext() retain];
    UIGraphicsEndImageContext();
    return glyphs[index];
}
// A fixed-size panel keeps its internal spacing while its table is resized.
// A wrapper is only needed for legacy headers with multiple absolute positions.
#if OC_MODERN_SDK
// UIKit assigns the final grouped insets and accessory widths in layoutSubviews.
// Always position from those bounds, never from the previous reuse width.
// Message geometry is bound before UIKit has set the final cell width.
// Move only trailing content, never scale bitmaps, text or their borders.
@interface OCPadWidthBody : UIView {
@public
    CGFloat boundWidth;
}
- (void)adjustWidthDelta:(CGFloat)delta width:(CGFloat)width;
@end
@implementation OCPadWidthBody
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w=self.bounds.size.width,delta=w-boundWidth;
    if(!boundWidth || w<200 || fabs(delta)<.5)return;
    boundWidth=w;
    [self adjustWidthDelta:delta width:w];
}
- (void)adjustWidthDelta:(CGFloat)delta width:(CGFloat)width {}
@end
@interface OCPadMessageBody : OCPadWidthBody
@end
@implementation OCPadMessageBody
- (void)adjustWidthDelta:(CGFloat)delta width:(CGFloat)w {
    BOOL sent=[(UILabel *)[self viewWithTag:201] textAlignment]==UITextAlignmentRight;
    for(UIView *part in self.subviews){
        CGRect r=part.frame;
        switch(part.tag){
            case 207:r.origin.x=floor((w-r.size.width)/2);break;
            case 201:if(sent)r.origin.x+=delta;break;
            case 214:r.origin.x=floor((w-r.size.width)/2);break;
            case 205:case 202:case 208:if(!sent)continue;r.origin.x+=delta;break;
            default:continue;
        }
        if(!CGRectEqualToRect(r,part.frame))part.frame=r;
    }
}
@end
// Table-driven master rows (dialogs, contacts, home entries) have their right
// edge anchored to the table width. Adjust widths/x only when UIKit resizes
// the cell, avoiding a full row rebind during rotation or split transitions.
@interface OCPadMasterBody : OCPadWidthBody
@end
@implementation OCPadMasterBody
- (void)adjustWidthDelta:(CGFloat)delta width:(CGFloat)width {
    UILabel *title=(UILabel *)[self viewWithTag:351], *preview=(UILabel *)[self viewWithTag:352];
    UILabel *indicator=(UILabel *)[self viewWithTag:376], *rank=(UILabel *)[self viewWithTag:973];
    UIView *badge=[self viewWithTag:353], *background=[self viewWithTag:354];
    if(!preview)return;
    CGRect pr=preview.frame;pr.size.width=MAX(1,pr.size.width+delta);preview.frame=pr;
    CGFloat maxX=CGRectGetMaxX(pr),inset=pr.origin.x;
    if(indicator && !indicator.hidden){
        CGRect ir=indicator.frame;ir.origin.x=maxX-ir.size.width;indicator.frame=ir;
    }
    if(badge){CGRect r=badge.frame;r.origin.x+=delta;badge.frame=r;}
    if(background){CGRect r=background.frame;r.origin.x+=delta;background.frame=r;}
    if(title){
        CGFloat status=indicator && !indicator.hidden?indicator.frame.size.width:0;
        CGFloat available=OCTitleSpan(maxX,inset,status,0,0);
        CGRect tr=title.frame;tr.origin.x=inset;
        if(rank && !rank.hidden){
            CGFloat textW=ceil([title.text sizeWithFont:title.font].width)+1;
            tr.size.width=OCTitleSpan(maxX,inset,status,rank.frame.size.width,textW);
            title.frame=tr;
            CGRect rr=rank.frame;rr.origin.x=CGRectGetMaxX(tr)+6;rank.frame=rr;
        }else{
            tr.size.width=available;title.frame=tr;
        }
    }
}
@end
@interface OCPadDetailCell : UITableViewCell
@end
@implementation OCPadDetailCell
- (void)layoutSubviews {
    [super layoutSubviews];
    UIView *body=self.contentView;
    CGFloat width=body.bounds.size.width;
    if(width<120)return;
    CGFloat right=OCAlignedRight(width,0);
    for(UIView *v in body.subviews){
        if(v.hidden || (v.tag!=305 && v.tag!=709))continue;
        CGRect r=v.frame;
        r.origin.x=MAX(0,width-12-r.size.width);
        if(!CGRectEqualToRect(r,v.frame))v.frame=r;
        right=OCAlignedRight(width,r.size.width);
    }
    for(UIView *v in body.subviews){
        if(v.hidden)continue;
        CGRect r=v.frame;
        switch(v.tag){
            case 1108: {
                UILabel *caption=(UILabel *)v;
                UIView *suffix=[body viewWithTag:1109];
                CGRect secondary=suffix.frame;
                r.size.width=MIN(MAX(0,width-r.origin.x-secondary.size.width-30),ceil([caption.text sizeWithFont:caption.font].width)+2);
                secondary.origin.x=CGRectGetMaxX(r)+6;
                if(!CGRectEqualToRect(suffix.frame,secondary))suffix.frame=secondary;
                break;
            }
            case 380: case 1101:
                r.origin.x=0;r.size.width=width;break;
            case 382: case 383: case 1103:
            case 301: case 302: case 303: case 601: case 602: case 603: case 604:
                if(v.tag==601 && [(UILabel *)[body viewWithTag:602] textAlignment]==UITextAlignmentRight)continue;
                if(v.tag==602 && [(UILabel *)v numberOfLines]==0 && [(UILabel *)v textAlignment]==UITextAlignmentLeft && [self.reuseIdentifier isEqual:@"service"]){
                    UITableView *list=(UITableView *)self.superview;
                    while(list && ![list isKindOfClass:[UITableView class]])list=(UITableView *)list.superview;
                    if(!list)continue;
                    r.size.width=MIN(MAX(0,right-r.origin.x),OCServiceLineWidth(list.bounds.size.width,list.style==UITableViewStyleGrouped,NO,r.origin.x>30));
                    break;
                }
                r.size.width=MAX(0,right-r.origin.x);break;
            default: continue;
        }
        if(!CGRectEqualToRect(r,v.frame))v.frame=r;
    }
    if([self.reuseIdentifier isEqual:@"friendButton"]){
        UIView *button=[self viewWithTag:707];
        CGRect frame=CGRectMake(OCPanelInset(self.bounds.size.width,294),6,294,42);
        if(button && !CGRectEqualToRect(button.frame,frame))button.frame=frame;
    }
}
@end
@interface OCPanelHost : UIView
@end
@implementation OCPanelHost
- (void)layoutSubviews {
    [super layoutSubviews];
    if(![self.subviews count])return;
    UIView *panel=[self.subviews objectAtIndex:0];
    CGRect r=panel.frame;
    r.origin.x=OCPanelInset(self.bounds.size.width,r.size.width);
    if(!CGRectEqualToRect(r,panel.frame))panel.frame=r;
}
@end
#endif
// A table header/footer host that stretches its content to the available
// width and lets a controller reposition the content after each resize.
@interface OCAdaptiveHost : UIView {
    UIView *content;
    id layoutTarget;
    SEL layoutAction;
}
- (id)initWithFrame:(CGRect)frame content:(UIView *)view target:(id)target action:(SEL)action;
@end
@implementation OCAdaptiveHost
- (id)initWithFrame:(CGRect)frame content:(UIView *)view target:(id)target action:(SEL)action {
    if((self=[super initWithFrame:frame])){
        content=[view retain];layoutTarget=target;layoutAction=action;
        self.autoresizingMask=UIViewAutoresizingFlexibleWidth;
        if(view){view.autoresizingMask=UIViewAutoresizingNone;[self addSubview:view];}
    }
    return self;
}
- (void)dealloc { [content release];[super dealloc]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    if(content && layoutTarget && [layoutTarget respondsToSelector:layoutAction])
        [layoutTarget performSelector:layoutAction withObject:self];
}
@end
// Wide empty-state text used to be a 320pt column centred on iPad, which made
// ordinary sentences wrap into narrow strips. Keep a readable measure while
// using the available pane width on both orientations.
@interface OCHintPanel : UIView
@end
@implementation OCHintPanel
- (void)layoutSubviews {
    [super layoutSubviews];
    UILabel *note=(UILabel *)[self viewWithTag:2912];
    if(!note)return;
    CGFloat width=MAX(120,OCContentMeasure(self.bounds.size.width,24,OCReadingWidth));
    CGSize size=[note.text sizeWithFont:note.font constrainedToSize:CGSizeMake(width,400) lineBreakMode:UILineBreakModeWordWrap];
    CGFloat height=MAX(52,size.height+24);
    note.frame=CGRectMake(floor((self.bounds.size.width-width)/2),floor(MAX(0,(self.bounds.size.height-height)/2)),width,height);
}
@end
static UITableViewCell *detailCell(NSString *identifier) {
    Class type=[UITableViewCell class];
#if OC_MODERN_SDK
    if(UI_USER_INTERFACE_IDIOM()==UIUserInterfaceIdiomPad && ![identifier isEqual:@"transcript"])
        type=[OCPadDetailCell class];
#endif
    return [[[type alloc] initWithFrame:CGRectZero reuseIdentifier:identifier] autorelease];
}
static UIView *centeredPanel(UIView *panel){
#if OC_MODERN_SDK
    if(UI_USER_INTERFACE_IDIOM()==UIUserInterfaceIdiomPad && panel && panel.bounds.size.width==320){
        OCPanelHost *host=[[[OCPanelHost alloc] initWithFrame:panel.frame] autorelease];
        host.autoresizingMask=UIViewAutoresizingFlexibleWidth;
        panel.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin|UIViewAutoresizingFlexibleRightMargin;
        [host addSubview:panel];
        return host;
    }
#endif
    return panel;
}
static UIView *backgroundHint(NSString *text) {
#if OC_MODERN_SDK
    if(UI_USER_INTERFACE_IDIOM()==UIUserInterfaceIdiomPad){
        CGFloat textWidth=OCReadingWidth;
        UILabel *note=label(CGRectMake(0,0,textWidth,60),14);
        note.numberOfLines=0;note.textAlignment=UITextAlignmentCenter;
        note.backgroundColor=[UIColor clearColor];note.textColor=[UIColor colorWithRed:.27 green:.34 blue:.43 alpha:1];
        note.shadowColor=[UIColor whiteColor]; note.shadowOffset=CGSizeMake(0,1);note.text=text;
        CGFloat h=[text sizeWithFont:note.font constrainedToSize:CGSizeMake(textWidth,400) lineBreakMode:UILineBreakModeWordWrap].height;
        note.tag=2912;
        OCHintPanel *panel=[[[OCHintPanel alloc] initWithFrame:CGRectMake(0,0,600,MAX(52,h+24))] autorelease];
        panel.tag=2911;panel.autoresizingMask=UIViewAutoresizingFlexibleWidth;
        [panel addSubview:note];
        [panel layoutIfNeeded];
        return panel;
    }
#endif
    UILabel *note=label(CGRectMake(0,0,320,60),14);
    note.numberOfLines=0;note.textAlignment=UITextAlignmentCenter;
    note.backgroundColor=[UIColor clearColor];note.textColor=[UIColor colorWithRed:.27 green:.34 blue:.43 alpha:1];
    note.shadowColor=[UIColor whiteColor]; note.shadowOffset=CGSizeMake(0,1);note.text=text;
    CGFloat h=[text sizeWithFont:note.font constrainedToSize:CGSizeMake(280,320) lineBreakMode:UILineBreakModeWordWrap].height;
    note.autoresizingMask=UIViewAutoresizingFlexibleWidth;
    note.frame=CGRectMake(0,0,320,MAX(52,h+24)); note.tag=2911;
    UIView *panel=centeredPanel(note);
    if(panel!=note){note.tag=2912;panel.tag=2911;}
    return panel;
}
// UIKit can resize a form sheet after presentation. Reflow existing tiles
// only when the viewport changes, without decoding them again on scroll.
enum { OCAlbumChooseTag=30001, OCStickerMoreTag=30002 };
@interface OCPhotoGrid : UIScrollView {
    NSUInteger tileCount;
    BOOL hasMore;
    CGSize laidOut;
}
- (void)configureCount:(NSUInteger)count more:(BOOL)more;
- (CGRect)tileFrame:(NSUInteger)index;
@end
@implementation OCPhotoGrid
- (CGRect)tileFrame:(NSUInteger)index {
    OCPhotoGridMetrics f=OCPhotoGridLayout(self.bounds.size.width,tileCount,hasMore);
    return CGRectMake(f.inset+(index%f.columns)*78,8+(index/f.columns)*78,70,70);
}
- (void)configureCount:(NSUInteger)count more:(BOOL)more {
    tileCount=count;hasMore=more;laidOut=CGSizeZero;
    [self setNeedsLayout];[self layoutIfNeeded];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size=self.bounds.size;
    if(size.width<=0 || size.height<=0 || CGSizeEqualToSize(laidOut,size))return;
    laidOut=size;
    OCPhotoGridMetrics f=OCPhotoGridLayout(size.width,tileCount,hasMore);
    CGFloat h=tileCount?f.height:0;
    for(UIView *v in self.subviews){
        if(v.tag==OCAlbumChooseTag || v.tag==OCStickerMoreTag){
            CGFloat y=v.tag==OCAlbumChooseTag?12:f.moreY;
            v.frame=CGRectMake(f.buttonLeft,y,f.buttonWidth,44);
            h=MAX(h,y+54);
        }else if(v.tag==2911 && !tileCount){
            v.frame=CGRectMake(0,8,size.width,v.bounds.size.height);
            [v setNeedsLayout];
            h=CGRectGetMaxY(v.frame)+8;
        }else if(v.tag>0 && (NSUInteger)v.tag<=tileCount && [v isKindOfClass:[UIButton class]]){
            v.frame=[self tileFrame:v.tag-1];
        }
    }
    self.contentSize=CGSizeMake(size.width,h);
    if(!self.dragging && !self.decelerating)
        self.contentOffset=CGPointMake(0,MIN(MAX(0,self.contentOffset.y),MAX(0,h-size.height)));
}
@end
static void alignActivity(UIActivityIndicatorView *wheel,UINavigationBar *host) {
    if(!wheel || !host)return;
    wheel.userInteractionEnabled=NO;
    wheel.hidesWhenStopped=YES;
    wheel.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;
    CGFloat x=OCActivityLeft(host.bounds.size.width,host.topItem.rightBarButtonItem!=nil);
    wheel.frame=CGRectMake(x,MAX(0,floor((host.bounds.size.height-20)/2)),20,20);
    if(wheel.superview!=host)[host addSubview:wheel];
    else if(wheel.isAnimating)[host bringSubviewToFront:wheel];
}
static void listHint(UITableView *list,NSString *message) {
    UIView *footer=list.tableFooterView;
    if([message length]){
        if(footer.tag==2911){
            UILabel *label=[footer isKindOfClass:[UILabel class]]?(UILabel *)footer:(UILabel *)[footer viewWithTag:2912];
            if([label.text isEqual:message])return;
        }
        list.tableFooterView=backgroundHint(message);
    }else if(footer.tag==2911 || footer.tag==2913)list.tableFooterView=nil;
}
static void listPending(UITableView *list){
    if(list.tableFooterView.tag==2913)return;
    UIView *footer=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,52)] autorelease];
    footer.tag=2913;
    UIActivityIndicatorView *wheel=[[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray] autorelease];
    wheel.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin|UIViewAutoresizingFlexibleRightMargin;
    wheel.center=CGPointMake(160,26);[footer addSubview:wheel];[wheel startAnimating];list.tableFooterView=footer;
}
static UIImage *chatSendGlyph(void) {
    static UIImage *glyph;
    if(glyph) return glyph;
    UIGraphicsBeginImageContext(CGSizeMake(20,20));
    CGContextRef ctx=UIGraphicsGetCurrentContext();
    CGContextSetLineWidth(ctx,2.4);
    CGContextSetLineCap(ctx,kCGLineCapRound);
    CGContextSetLineJoin(ctx,kCGLineJoinRound);
    CGContextSetRGBStrokeColor(ctx,.24,.31,.38,1);
    CGContextMoveToPoint(ctx,10,17);
    CGContextAddLineToPoint(ctx,10,3);
    CGContextMoveToPoint(ctx,4,9);
    CGContextAddLineToPoint(ctx,10,3);
    CGContextAddLineToPoint(ctx,16,9);
    CGContextStrokePath(ctx);
    glyph=[UIGraphicsGetImageFromCurrentImageContext() retain];
    UIGraphicsEndImageContext();
    return glyph;
}
static UIImage *entrySearchGlyph(void) {
    static UIImage *glyph;
    if(glyph) return glyph;
    UIGraphicsBeginImageContext(CGSizeMake(20,20));
    CGContextRef context=UIGraphicsGetCurrentContext();
    CGContextSetRGBStrokeColor(context,.24,.31,.38,1);
    CGContextSetLineWidth(context,2.2);
    CGContextSetLineCap(context,kCGLineCapRound);
    CGContextStrokeEllipseInRect(context,CGRectMake(3,3,10,10));
    CGContextMoveToPoint(context,12,12);
    CGContextAddLineToPoint(context,17,17);
    CGContextStrokePath(context);
    glyph=[UIGraphicsGetImageFromCurrentImageContext() retain];
    UIGraphicsEndImageContext();
    return glyph;
}
static UIButton *entryButton(CGRect frame, UIImage *image, id target, SEL action) {
    UIButton *control=[UIButton buttonWithType:UIButtonTypeCustom];
    control.frame=frame;
    [control setImage:image forState:UIControlStateNormal];
    [control addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return control;
}
static UIButton *button(CGRect rect,NSString *title,id owner,SEL action) {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeRoundedRect];
    b.frame=rect;
    [b setTitle:title forState:UIControlStateNormal];
    [b addTarget:owner action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}
// Scan the saved-photo files directly. The picker in this firmware can keep
// showing its old index even after a newly saved file is on disk.
static UIImage *quickGlyph(int kind){
    static UIImage *images[7];
    if(kind<1 || kind>6)return entrySearchGlyph();
    if(images[kind])return images[kind];
    UIGraphicsBeginImageContext(CGSizeMake(30,30));
    CGContextRef c=UIGraphicsGetCurrentContext();
    CGContextSetLineWidth(c,2);CGContextSetLineJoin(c,kCGLineJoinRound);CGContextSetLineCap(c,kCGLineCapRound);
    CGContextSetRGBFillColor(c,.24,.42,.61,1);CGContextSetRGBStrokeColor(c,.20,.35,.51,1);
    if(kind==1){
        for(int j=0;j<2;j++){
            int x=j?17:4;CGContextFillEllipseInRect(c,CGRectMake(x,5,9,9));
            CGContextFillEllipseInRect(c,CGRectMake(x-2,15,13,12));
        }
    }else if(kind==2){
        CGContextStrokeRect(c,CGRectMake(2,5,26,20));CGContextFillEllipseInRect(c,CGRectMake(18,8,5,5));
        CGContextMoveToPoint(c,4,23);CGContextAddLineToPoint(c,11,12);CGContextAddLineToPoint(c,17,20);
        CGContextAddLineToPoint(c,21,16);CGContextAddLineToPoint(c,26,23);CGContextFillPath(c);
    }else if(kind==3){
        CGContextFillRect(c,CGRectMake(2,6,11,6));CGContextFillRect(c,CGRectMake(2,9,26,16));
        CGContextSetGrayStrokeColor(c,1,.7);CGContextMoveToPoint(c,3,12);CGContextAddLineToPoint(c,27,12);CGContextStrokePath(c);
    }else if(kind==4){
        CGContextTranslateCTM(c,15,15);CGContextRotateCTM(c,-.77);
        CGContextSetLineWidth(c,3);CGContextStrokeEllipseInRect(c,CGRectMake(-15,-5,13,10));CGContextStrokeEllipseInRect(c,CGRectMake(2,-5,13,10));
        CGContextMoveToPoint(c,-6,0);CGContextAddLineToPoint(c,6,0);CGContextStrokePath(c);
    }else if(kind==5){
        CGContextStrokeRect(c,CGRectMake(2,5,26,20));CGContextFillEllipseInRect(c,CGRectMake(6,9,7,7));
        CGContextFillRect(c,CGRectMake(5,17,9,4));CGContextFillRect(c,CGRectMake(17,11,8,2));CGContextFillRect(c,CGRectMake(17,16,6,2));
    }else{
        CGContextStrokeRect(c,CGRectMake(3,6,24,21));CGContextFillRect(c,CGRectMake(3,6,24,6));
        for(int x=7;x<25;x+=7){CGContextFillRect(c,CGRectMake(x,15,3,3));CGContextFillRect(c,CGRectMake(x,21,3,3));}
        CGContextFillRect(c,CGRectMake(7,3,3,5));CGContextFillRect(c,CGRectMake(20,3,3,5));
    }
    images[kind]=[UIGraphicsGetImageFromCurrentImageContext() retain];UIGraphicsEndImageContext();return images[kind];
}
static UIImage *presenceLamp(int state){
    static UIImage *dots[3];
    if(!dots[state]){
#if OC_MODERN_SDK
        if(devicePolicy.highDensity && UIGraphicsBeginImageContextWithOptions!=NULL)
            UIGraphicsBeginImageContextWithOptions(CGSizeMake(13,13),NO,0);
        else
#endif
        UIGraphicsBeginImageContext(CGSizeMake(13,13));
        CGContextRef c=UIGraphicsGetCurrentContext();
        CGContextSetGrayFillColor(c,1,1);CGContextFillEllipseInRect(c,CGRectMake(0,0,13,13));
        CGContextSetRGBFillColor(c,state==1?.16:(state==2?.98:.57),state==1?.73:(state==2?.70:.59),state?.16:.62,1);
        CGContextFillEllipseInRect(c,CGRectMake(1.5,1.5,10,10));
        CGContextSetGrayFillColor(c,1,.6);CGContextFillEllipseInRect(c,CGRectMake(4,2.5,5,3));
        dots[state]=[UIGraphicsGetImageFromCurrentImageContext() retain];UIGraphicsEndImageContext();
    }
    return dots[state];
}
static UIView *searchStrip(UITextField **field, NSString *placeholder, id target, SEL searchAction) {
    UIView *strip=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,44)] autorelease];
    strip.autoresizingMask=UIViewAutoresizingFlexibleWidth;
    strip.backgroundColor=[UIColor colorWithWhite:.87 alpha:1];
    *field=input(CGRectMake(6,5,268,34),placeholder);
    (*field).autoresizingMask=UIViewAutoresizingFlexibleWidth;
    (*field).returnKeyType=UIReturnKeySearch;
    [strip addSubview:*field];
    UIButton *search=entryButton(CGRectMake(282,7,30,30),entrySearchGlyph(),target,searchAction);
    search.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;
    [strip addSubview:search];
    return strip;
}

@interface OCDetailTable : UITableView {
    BOOL suspendedRows;
}
@property(nonatomic) BOOL suspendedRows;
@end
@implementation OCDetailTable
@synthesize suspendedRows;
- (void)layoutSubviews {
    if(suspendedRows)return;
    [super layoutSubviews];
#if OC_MODERN_SDK
    if(self.bounds.size.width>320){
        for(int i=0;i<2;i++){
            UIView *v=i?self.tableFooterView:self.tableHeaderView;
            if(v.tag!=2911 && v.tag!=2913)continue;
            CGRect r=v.frame;r.origin.x=0;r.size.width=self.bounds.size.width;
            if(!CGRectEqualToRect(v.frame,r))v.frame=r;
        }
    }
#endif
}
@end

@interface OldChatDetailPage : UIViewController {
    UITableView *tableView;
    UIView *topStrip;
    NSInteger momentRoute;
    NSArray *postSections;
    SEL returnAction;
    NSUInteger feedRevision;
    long long replyUserID;
    CGPoint parkedOffset;
    UIBarButtonItem *pageAction;
#if OC_MODERN_SDK
    BOOL editsPadSplit;
#endif
}
#if OC_MODERN_SDK
@property(nonatomic) BOOL editsPadSplit;
#endif
@property(nonatomic,retain) UIBarButtonItem *pageAction;
@property(nonatomic) NSInteger momentRoute;
@property(nonatomic,copy) NSArray *postSections;
@property(nonatomic) NSUInteger feedRevision;
@property(nonatomic) long long replyUserID;
@property(nonatomic) SEL returnAction;
- (void)pauseRows;
- (void)resumeRows:(id)owner reload:(BOOL)reload;
@property(nonatomic,readonly) UITableView *tableView;
- (void)setTopStrip:(UIView *)strip;
- (void)directoryStyle:(BOOL)plain;
@end
// All child pages share the root's rotation contract. Do not rotate phones.
static BOOL OCPageRotation(UIInterfaceOrientation orientation) {
#if OC_MODERN_SDK
    if(UI_USER_INTERFACE_IDIOM()==UIUserInterfaceIdiomPad)return YES;
#endif
    return orientation==UIInterfaceOrientationPortrait;
}
@interface OCContentPage : UIViewController
@end
@implementation OCContentPage
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o {return OCPageRotation(o);}
@end

#if OC_MODERN_SDK
// Only resize the image. The navigation bar and its original parent controller
// remain unscaled even when a pinch or a rotation interrupts a transition.
@interface OCPhotoScroll : UIScrollView <UIScrollViewDelegate> {
    UIImageView *photo;
    CGSize fittedSize;
    BOOL fitting;
}
- (id)initWithPicture:(UIImage *)picture;
@end
@implementation OCPhotoScroll
- (id)initWithPicture:(UIImage *)picture {
    if((self=[super initWithFrame:CGRectZero])){
        self.backgroundColor=[UIColor blackColor];
        self.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        photo=[[UIImageView alloc] initWithImage:picture];
        photo.contentMode=UIViewContentModeScaleAspectFit;
        [self addSubview:photo];
        self.delegate=self;
    }
    return self;
}
- (void)dealloc { self.delegate=nil;[photo release];[super dealloc]; }
- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scroll { return photo; }
- (void)centerPhoto {
    CGSize area=self.bounds.size, image=photo.frame.size;
    CGPoint c=CGPointMake(floor(MAX(0,area.width-image.width)/2)+image.width/2,
                          floor(MAX(0,area.height-image.height)/2)+image.height/2);
    if(!CGPointEqualToPoint(c,photo.center))photo.center=c;
}
- (void)scrollViewDidZoom:(UIScrollView *)scroll { if(!fitting)[self centerPhoto]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize area=self.bounds.size;
    if(!photo || fitting || area.width<=0 || area.height<=0)return;
    if(!CGSizeEqualToSize(area,fittedSize)){
        fitting=YES;
        CGFloat zoom=MAX(1,self.zoomScale);
        CGSize old=photo.frame.size;
        CGPoint offset=self.contentOffset;
        double x=OCPhotoFocus(fittedSize.width,old.width,offset.x);
        double y=OCPhotoFocus(fittedSize.height,old.height,offset.y);
        fittedSize=area;
        self.maximumZoomScale=MAX(1,self.maximumZoomScale);
        self.minimumZoomScale=1;self.zoomScale=1;
        CGSize original=photo.image.size;
        CGFloat scale=MIN(area.width/MAX(1,original.width),area.height/MAX(1,original.height));
        CGSize fit=CGSizeMake(MAX(1,round(original.width*scale)),MAX(1,round(original.height*scale)));
        photo.frame=CGRectMake(0,0,fit.width,fit.height);
        self.contentSize=fit;
        self.maximumZoomScale=MIN(6,MAX(2,1/MAX(.01,scale)));
        self.zoomScale=MIN(zoom,self.maximumZoomScale);
        CGSize now=photo.frame.size;
        self.contentOffset=CGPointMake(round(OCPhotoOffset(area.width,now.width,x)),
                                       round(OCPhotoOffset(area.height,now.height,y)));
        fitting=NO;
    }
    [self centerPhoto];
}
@end
#endif

@interface OCPhotoPage : OCContentPage
@end
@implementation OCPhotoPage
#if OC_MODERN_SDK
- (void)recordViewerBounds {
    if(UI_USER_INTERFACE_IDIOM()!=UIUserInterfaceIdiomPad || !self.view.window)return;
    CGRect r=self.navigationController.view.bounds;
    NSString *line=[NSString stringWithFormat:@"%@ width=%.0f height=%.0f orient=%ld content=%.0f,%.0f",
        [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"],r.size.width,r.size.height,
        (long)[UIApplication sharedApplication].statusBarOrientation,self.view.bounds.size.width,self.view.bounds.size.height];
    [line writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/pad-viewer.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];[self recordViewerBounds];
}
- (void)didRotateFromInterfaceOrientation:(UIInterfaceOrientation)from {
    [super didRotateFromInterfaceOrientation:from];[self recordViewerBounds];
}
#endif
@end
static UIView *photoSurface(UIImage *picture){
#if OC_MODERN_SDK
    return [[[OCPhotoScroll alloc] initWithPicture:picture] autorelease];
#else
    UIImageView *photo=[[[UIImageView alloc] initWithImage:picture] autorelease];
    photo.contentMode=UIViewContentModeScaleAspectFit;
    photo.backgroundColor=[UIColor blackColor];
    return photo;
#endif
}
@interface OCNavigation : UINavigationController
@end
@implementation OCNavigation
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o {return OCPageRotation(o);}
@end
@implementation OldChatDetailPage
#if OC_MODERN_SDK
@synthesize editsPadSplit;
#endif
- (UIBarButtonItem *)pageAction {return pageAction;}
- (void)setPageAction:(UIBarButtonItem *)action {
    if(action && pageAction && action.action==pageAction.action && action.target==pageAction.target &&
       (action.action==@selector(refreshWallet) || action.action==@selector(refreshDetailPage) || action.action==@selector(fetch))){
        pageAction.enabled=action.enabled;return;
    }
    if(action!=pageAction){[action retain];[pageAction release];pageAction=action;}
    if(self.navigationItem.rightBarButtonItem!=action)[self.navigationItem setRightBarButtonItem:action animated:NO];
}
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o {return OCPageRotation(o);}
@synthesize momentRoute,returnAction,feedRevision,replyUserID,postSections;
- (void)pauseRows {
    if(!tableView || ((OCDetailTable *)tableView).suspendedRows)return;
    parkedOffset=tableView.contentOffset;
    ((OCDetailTable *)tableView).suspendedRows=YES;
    tableView.userInteractionEnabled=NO;
}
- (void)resumeRows:(id)owner reload:(BOOL)reload {
    if(!tableView)return;
    ((OCDetailTable *)tableView).suspendedRows=NO;
    tableView.userInteractionEnabled=YES;
    if(tableView.dataSource!=owner)tableView.dataSource=owner;
    if(tableView.delegate!=owner)tableView.delegate=owner;
    if(reload)[tableView reloadData];
    [tableView setNeedsLayout];
    if(!reload)return;
    [tableView layoutIfNeeded];
    CGFloat limit=MAX(0,tableView.contentSize.height-tableView.bounds.size.height+tableView.contentInset.bottom);
    tableView.contentOffset=CGPointMake(0,MIN(limit,MAX(0,parkedOffset.y)));
}
- (void)loadView {
    UIView *root=[[UIView alloc] initWithFrame:[[UIScreen mainScreen] applicationFrame]];
    root.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    self.view=root; [root release];
    tableView=[[OCDetailTable alloc] initWithFrame:self.view.bounds style:UITableViewStyleGrouped];
    tableView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:tableView];
}
- (UITableView *)tableView {
    if(!tableView) (void)self.view;
    return tableView;
}
// Plain tables keep native index tracking without grouped corners or gaps per letter.
- (void)directoryStyle:(BOOL)plain {
    UITableViewStyle style=plain?UITableViewStylePlain:UITableViewStyleGrouped;
    if(self.tableView.style==style)return;
    UITableView *old=tableView;
    tableView=[[OCDetailTable alloc] initWithFrame:old.frame style:style];
    tableView.autoresizingMask=old.autoresizingMask;
    [self.view insertSubview:tableView atIndex:0];
    tableView.delegate=old.delegate;tableView.dataSource=old.dataSource;
    old.delegate=nil;old.dataSource=nil;[old removeFromSuperview];[old release];
}
- (void)setTopStrip:(UIView *)strip {
    if(topStrip==strip) return;
    [topStrip removeFromSuperview];
    topStrip=strip;
    CGRect bounds=self.view.bounds;
    CGFloat inset=strip?MAX(44,strip.frame.size.height):0;
    if(strip) {
        strip.autoresizingMask=UIViewAutoresizingFlexibleWidth;
        strip.frame=CGRectMake(0,0,bounds.size.width,inset);
        [self.view addSubview:strip];
    }
    self.tableView.frame=CGRectMake(0,inset,bounds.size.width,MAX(0,bounds.size.height-inset));
}
- (void)dealloc {
    [pageAction release];[postSections release];
    tableView.delegate=nil;tableView.dataSource=nil;[tableView release];
    [super dealloc];
}
@end

static NSArray *savedPhotoFiles(void) {
    NSString *root=@"/var/mobile/Media/DCIM";
    NSFileManager *manager=[NSFileManager defaultManager];
    NSMutableArray *result=[NSMutableArray array];
    for(NSString *directory in [manager contentsOfDirectoryAtPath:root error:NULL]) {
        if(![directory hasSuffix:@"APPLE"] || [directory length]!=8) continue;
        NSString *folder=[root stringByAppendingPathComponent:directory];
        struct stat info;
        if(lstat([folder fileSystemRepresentation],&info)!=0 || !S_ISDIR(info.st_mode)) continue;
        for(NSString *file in [manager contentsOfDirectoryAtPath:folder error:NULL]) {
            NSString *extension=[[file pathExtension] lowercaseString];
            if(![extension isEqual:@"png"] && ![extension isEqual:@"jpg"] && ![extension isEqual:@"jpeg"]) continue;
            NSString *path=[folder stringByAppendingPathComponent:file];
            if(lstat([path fileSystemRepresentation],&info)!=0 || !S_ISREG(info.st_mode)) continue;
            [result addObject:[NSDictionary dictionaryWithObjectsAndKeys:path,@"path",[NSNumber numberWithLongLong:info.st_mtime],@"mtime",nil]];
        }
    }
    NSSortDescriptor *newest=[[[NSSortDescriptor alloc] initWithKey:@"mtime" ascending:NO] autorelease];
    NSSortDescriptor *name=[[[NSSortDescriptor alloc] initWithKey:@"path" ascending:NO] autorelease];
    [result sortUsingDescriptors:[NSArray arrayWithObjects:newest,name,nil]];
    return result;
}

@interface MediaView : UIImageView {
    NSString *mediaPath;
    long long resourceID,resourceScope;
}
@property(nonatomic) long long resourceID,resourceScope;
@property(nonatomic,copy) NSString *mediaPath;
@end
@implementation MediaView
@synthesize mediaPath,resourceID,resourceScope;
- (void)dealloc { [mediaPath release]; [super dealloc]; }
@end

static BOOL terminalMediaError(NSString *reason){
    return [reason isEqual:@"FILE_EXPIRED"] || [reason isEqual:@"MEDIA_NOT_FOUND"] || [reason isEqual:@"PERMISSION_DENIED"];
}
static NSData *readThumbnail(NSString *path) {
    struct stat info;
    if(stat([path fileSystemRepresentation],&info)!=0 || info.st_size<=0 || info.st_size>262144 || !imageWithinLimit(path,640,160000)) return nil;
    return [NSData dataWithContentsOfFile:path];
}

// Bounded worker-thread download. The final cache key never names a partial response.
@interface OCThumbTransfer : NSObject {
    FILE *out;
    long long expectedLength;
    NSUInteger written;
    BOOL done,complete;
}
+ (BOOL)download:(NSURL *)url to:(NSString *)path;
@end
@implementation OCThumbTransfer
- (void)connection:(NSURLConnection *)conn didReceiveResponse:(NSURLResponse *)response {
    expectedLength=[response expectedContentLength];
    if(![response isKindOfClass:[NSHTTPURLResponse class]] || [(NSHTTPURLResponse *)response statusCode]!=200 || expectedLength>262144 || written)done=YES;
}
- (void)connection:(NSURLConnection *)conn didReceiveData:(NSData *)data {
    if(done)return;
    NSUInteger length=[data length];
    if(length>262144-written || fwrite([data bytes],1,length,out)!=length){done=YES;return;}
    written+=length;
}
- (void)connection:(NSURLConnection *)conn didFailWithError:(NSError *)error {done=YES;}
- (void)connectionDidFinishLoading:(NSURLConnection *)conn {
    if(!done)complete=written>0 && (expectedLength<=0 || expectedLength==written);
    done=YES;
}
- (BOOL)fetch:(NSURL *)url path:(NSString *)path {
    NSString *partial=[path stringByAppendingString:@".part"];
    const char *tmp=[partial fileSystemRepresentation];
    out=fopen(tmp,"wb");if(!out)return NO;
    chmod(tmp,0600);
    NSURLConnection *conn=nil;BOOL promoted=NO;
    @try {
        NSURLRequest *req=[NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:8];
        conn=[[NSURLConnection alloc] initWithRequest:req delegate:self];
        if(conn)OCNetAdd(OCNetThumbGET,1);
        NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:10];
        while(conn && !done && [limit timeIntervalSinceNow]>0)
            if(![[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:limit])break;
        if(fclose(out)!=0)complete=NO;out=NULL;
        if(complete && imageWithinLimit(partial,640,160000))promoted=rename(tmp,[path fileSystemRepresentation])==0;
    } @finally {
        [conn cancel];[conn release];if(out)fclose(out);if(!promoted)unlink(tmp);
    }
    return promoted;
}
+ (BOOL)download:(NSURL *)url to:(NSString *)path {
    return [[[[self alloc] init] autorelease] fetch:url path:path];
}
@end
// UIKit objects stay on the main thread. Force JPEG/PNG decompression on the worker.
@interface OCDecodedThumb : NSObject { @public CGImageRef bitmap; }
@end
@implementation OCDecodedThumb
- (void)dealloc { if(bitmap) CGImageRelease(bitmap); [super dealloc]; }
@end
static id decodedThumb(NSData *data) {
    if([data length]<8) return nil;
    const unsigned char *b=[data bytes];
    if(b[0]!=0xff && b[0]!=0x89) return data;
    CGDataProviderRef provider=CGDataProviderCreateWithCFData((CFDataRef)data);
    if(!provider) return nil;
    CGImageRef source=b[0]==0xff?CGImageCreateWithJPEGDataProvider(provider,NULL,YES,kCGRenderingIntentDefault):CGImageCreateWithPNGDataProvider(provider,NULL,YES,kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    if(!source) return nil;
    size_t w=CGImageGetWidth(source),h=CGImageGetHeight(source);
    if(!w || !h || w>640 || h>640 || w*h>160000) { CGImageRelease(source); return nil; }
    if(MAX(w,h)>devicePolicy.thumbEdge) { CGFloat scale=(CGFloat)devicePolicy.thumbEdge/MAX(w,h); w=MAX(1,round(w*scale)); h=MAX(1,round(h*scale)); }
    CGColorSpaceRef rgb=CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx=CGBitmapContextCreate(NULL,w,h,8,w*4,rgb,kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Host);
    CGColorSpaceRelease(rgb);
    if(!ctx) { CGImageRelease(source); return data; }
    CGContextDrawImage(ctx,CGRectMake(0,0,w,h),source);
    CGImageRelease(source);
    OCDecodedThumb *result=[[[OCDecodedThumb alloc] init] autorelease];
    result->bitmap=CGBitmapContextCreateImage(ctx); CGContextRelease(ctx);
    return result->bitmap?(id)result:data;
}
@interface BubblePhoto : MediaView
@end
@implementation BubblePhoto
- (void)setImage:(UIImage *)image {
    if(self.image==image) return;
    [super setImage:image];
    [self.superview setNeedsDisplay];
}
@end

// Shared geometry, directional theme and image cache for every chat cell.
#include "Components.inc"
@interface Bubble : UIView { long long pendingIdentifier; UIImage *staticImage; BOOL outlined; BOOL sticker; BOOL outgoing; BOOL packet; BOOL quoteCap; BOOL forwardInset; BOOL underQuote; }
@property(nonatomic,assign) long long pendingIdentifier;
@property(nonatomic) BOOL outlined;
@property(nonatomic) BOOL sticker;
@property(nonatomic) BOOL underQuote;
@property(nonatomic) BOOL packet;
@property(nonatomic) BOOL quoteCap;
@property(nonatomic) BOOL forwardInset;
@property(nonatomic) BOOL outgoing;
- (void)paintBubble;
- (void)setStaticImage:(UIImage *)image;
- (void)dropStaticImage;
@end
@implementation Bubble
@synthesize pendingIdentifier,outgoing,packet,quoteCap,forwardInset,underQuote,sticker,outlined;
- (void)setOutlined:(BOOL)value {
    if(value==outlined)return;
    outlined=value;[self setNeedsDisplay];
    if(staticImage)[[self viewWithTag:203] setHidden:!value];
}
- (void)setStaticImage:(UIImage *)image {
    if(staticImage==image)return;
    [image retain];[staticImage release];staticImage=image;
    [self setNeedsDisplay];
}
- (void)dropStaticImage {
    if(!staticImage)return;
    [self setStaticImage:nil];
    [[self viewWithTag:203] setHidden:NO];
}
- (void)dealloc { [staticImage release];[super dealloc]; }
- (void)setSticker:(BOOL)value { if(sticker!=value){sticker=value;[self setNeedsDisplay];} }
- (void)setUnderQuote:(BOOL)value { if(underQuote!=value) { underQuote=value; [self setNeedsDisplay]; } }
- (void)setPacket:(BOOL)value { if(packet!=value){packet=value;[self setNeedsDisplay];} }
- (void)setOutgoing:(BOOL)value { if(outgoing!=value) { outgoing=value; [self setNeedsDisplay]; } }
- (void)paintBubble {
    CGContextRef ctx=UIGraphicsGetCurrentContext();
    BOOL isOutgoing=self.outgoing;
    if(styleUI->drawShell && !outlined){
        CGContextSaveGState(ctx);
        BOOL handled=styleUI->drawShell(ctx,self.bounds.size,outgoing,packet,quoteCap,forwardInset,underQuote,[(UIImageView *)[self viewWithTag:204] image]);
        CGContextRestoreGState(ctx);
        if(handled)return;
    }
    CGFloat width=self.bounds.size.width;
    CGFloat bottom=self.bounds.size.height-3;
    CGFloat edge=width-2;
    if(isOutgoing) {
        CGContextTranslateCTM(ctx,width,0);
        CGContextScaleCTM(ctx,-1,1);
    }
    CGFloat left=8;
    // The shared pointer is 19 pt below the top, at the same height as the
    // packet artwork (3 pt inset + 16 pt). Never anchor it to a long message's end.
    CGFloat radius=MIN(forwardInset?12:styleUI->corner,MIN((edge-left)*.5,(bottom-1)*.5));
    CGFloat tip=forwardInset?15:styleUI->tip;
    CGMutablePathRef outline=CGPathCreateMutable();
    CGPathMoveToPoint(outline,NULL,left+radius,1);
    CGPathAddArcToPoint(outline,NULL,edge,1,edge,bottom,radius);
    if(quoteCap) {
        CGPathAddLineToPoint(outline,NULL,edge,bottom);
        CGPathAddLineToPoint(outline,NULL,left,bottom);
    } else {
        CGPathAddArcToPoint(outline,NULL,edge,bottom,left,bottom,radius);
        CGPathAddArcToPoint(outline,NULL,left,bottom,left,1,radius);
    }
    if(!underQuote) {
        CGFloat base=MIN(bottom-radius,tip+6);
        CGPathAddLineToPoint(outline,NULL,left,base);
        CGPathAddCurveToPoint(outline,NULL,6,tip+4,3,tip+2,1,tip);
        CGPathAddCurveToPoint(outline,NULL,5,tip+.4,7,tip-.3,left,tip-2);
        CGPathAddCurveToPoint(outline,NULL,left,7,left+5,1,left+radius,1);
    } else {
        CGPathAddArcToPoint(outline,NULL,left,1,left+radius,1,radius);
    }
    CGPathCloseSubpath(outline);
    CGContextSaveGState(ctx);
    CGContextAddPath(ctx,outline);
    CGContextClip(ctx);
    UIImage *photo=[(UIImageView *)[self viewWithTag:204] image];
    if(photo) {
        CGContextSaveGState(ctx);
        if(isOutgoing) {
            CGContextTranslateCTM(ctx,width,0);
            CGContextScaleCTM(ctx,-1,1);
        }
        CGSize size=photo.size;
        CGFloat scale=MAX(width/size.width,bottom/size.height);
        CGFloat w=size.width*scale, h=size.height*scale;
        [photo drawInRect:CGRectMake((width-w)/2,(bottom-h)/2,w,h)];
        CGContextRestoreGState(ctx);
    }
    CGFloat gloss=MIN(styleUI->gloss,bottom*.45);
    CGFloat stops[]={0,gloss*.8/bottom,gloss/bottom,.84,1};
    CGFloat lime[]={.91,1,.78,1, .70,.94,.44,1, .57,.87,.27,1, .72,.96,.40,1, .84,1,.62,1};
    CGFloat silver[]={1,1,1,1, .96,.97,.98,1, .87,.89,.91,1, .92,.94,.96,1, 1,1,1,1};
    CGColorSpaceRef rgb=CGColorSpaceCreateDeviceRGB();
    CGFloat reflection[]={1,1,1,.75, 1,1,1,.27, 1,1,1,0, .14,.19,.25,0, .14,.19,.25,.32};
    CGFloat red[]={1,.79,.66,1, .98,.37,.22,1, .87,.23,.11,1, .67,.10,.035,1, .91,.30,.10,1};
    BOOL tinted=bubbleFill[isOutgoing]!=nil && !photo && !quoteCap && !forwardInset && !packet;
    const CGFloat *colors=photo?reflection:(packet?red:((quoteCap || forwardInset)?replyGlass:(tinted?bubbleGlass[isOutgoing]:(isOutgoing?lime:silver))));
    CGGradientRef gradient=CGGradientCreateWithColorComponents(rgb,colors,stops,5);
    CGContextDrawLinearGradient(ctx,gradient,CGPointZero,CGPointMake(0,bottom),0);
    CGGradientRelease(gradient);
    CGColorSpaceRelease(rgb);
    CGContextSetRGBStrokeColor(ctx,1,1,1,.72);
    CGContextSetLineWidth(ctx,3);
    CGContextAddPath(ctx,outline);
    CGContextStrokePath(ctx);
    CGContextRestoreGState(ctx);
    CGContextAddPath(ctx,outline);
    CGContextSetLineWidth(ctx,1);
    if(outlined){
        CGContextSetLineWidth(ctx,2);
        CGContextSetLineJoin(ctx,kCGLineJoinRound);
        CGContextSetRGBStrokeColor(ctx,.12,.21,.34,1);
    }
    else if(packet) CGContextSetRGBStrokeColor(ctx,.52,.09,.025,1);
    else if(tinted) {
        const CGFloat *base=CGColorGetComponents(bubbleFill[isOutgoing].CGColor);
        CGContextSetRGBStrokeColor(ctx,.64*base[0],.64*base[1],.64*base[2],1);
    }
    else if(photo) CGContextSetRGBStrokeColor(ctx,.26,.30,.32,1);
    else if(quoteCap || forwardInset) CGContextSetRGBStrokeColor(ctx,.39,.52,.65,1);
    else if(isOutgoing) CGContextSetRGBStrokeColor(ctx,.31,.53,.13,1);
    else CGContextSetRGBStrokeColor(ctx,.47,.53,.59,1);
    CGContextStrokePath(ctx);
    CGPathRelease(outline);

}

- (void)drawRect:(CGRect)rect {
    if(staticImage && !outlined){[staticImage drawAtPoint:CGPointZero];return;}
    CGSize size=self.bounds.size;
    UIImage *image=[(UIImageView *)[self viewWithTag:204] image];
    if(sticker && image && image.size.width>0 && image.size.height>0){
        CGFloat ratio=MIN((size.width-12)/image.size.width,(size.height-6)/image.size.height);
        CGFloat w=floor(image.size.width*ratio),h=floor(image.size.height*ratio);
        CGRect art=CGRectMake(floor((size.width-w)/2),floor((size.height-h)/2),w,h);
        [image drawInRect:art];
        if(outlined){
            CGContextRef ctx=UIGraphicsGetCurrentContext();
            CGContextSetRGBStrokeColor(ctx,.12,.21,.34,1);
            CGContextStrokeRectWithWidth(ctx,CGRectInset(art,-1,-1),2);
        }
        return;
    }
    if(!outlined && !image && size.width<=260 && size.height<=96 && size.width>=1 && size.height>=1 &&
       size.width==(int)size.width && size.height==(int)size.height) {
        NSMutableDictionary *tiles=bubbleTiles;
        if(!tiles) tiles=bubbleTiles=[[NSMutableDictionary alloc] init];
        unsigned keyValue=(packet?0x800000:0)|(underQuote?0x400000:0)|((unsigned)size.width<<11)|((unsigned)size.height<<3)|(forwardInset?4:0)|(quoteCap?2:0)|(self.outgoing?1:0);
        NSNumber *key=[NSNumber numberWithUnsignedInt:keyValue];
        UIImage *tile=[tiles objectForKey:key];
        if(!tile) {
#if OC_MODERN_SDK
            if(UIGraphicsBeginImageContextWithOptions!=NULL && devicePolicy.highDensity)
                UIGraphicsBeginImageContextWithOptions(size,NO,0);
            else
#endif
                UIGraphicsBeginImageContext(size);
            if(UIGraphicsGetCurrentContext()) {
                [self paintBubble];
                tile=UIGraphicsGetImageFromCurrentImageContext();
            }
            UIGraphicsEndImageContext();
            if(tile) rememberTile(key,tile,devicePolicy.tileLimit,devicePolicy.tileBudget);
        } else if(![[tileUseOrder lastObject] isEqual:key]){
            [tileUseOrder removeObject:key];[tileUseOrder addObject:key];
        }
        if(tile) [tile drawAtPoint:CGPointZero];
        else [self paintBubble];
    } else [self paintBubble];
}
@end

// Tier-0 bubble content snapshots. These cache only the static bubble shell
// plus its text; sender, avatar, time, quote caps, voice progress, selection
// marks and long-press outlines remain live UIKit views. The rendered pixels
// are identical to the normal Bubble + UILabel path.
static UIImage *ocRenderBubbleSnapshot(NSString *text,CGFloat width,CGFloat height,BOOL mine) {
    if(![text length] || width<1 || width>320 || height<1 || height>400)return nil;
    UIGraphicsBeginImageContext(CGSizeMake(width,height));
    CGContextRef ctx=UIGraphicsGetCurrentContext();
    if(!ctx){UIGraphicsEndImageContext();return nil;}
    Bubble *shell=[[Bubble alloc] initWithFrame:CGRectMake(0,0,width,height)];
    shell.backgroundColor=[UIColor clearColor];
    shell.outgoing=mine;shell.outlined=NO;shell.sticker=NO;shell.packet=NO;
    shell.quoteCap=NO;shell.forwardInset=NO;shell.underQuote=NO;
    [shell paintBubble];
    [shell release];
    UILabel *body=[[UILabel alloc] initWithFrame:CGRectMake(0,0,width-31,height-20)];
    body.font=[UIFont systemFontOfSize:16];
    body.textColor=bubbleInk[mine] ?: [UIColor blackColor];
    body.backgroundColor=[UIColor clearColor];
    body.numberOfLines=0;
    body.lineBreakMode=UILineBreakModeWordWrap;
    body.textAlignment=UITextAlignmentLeft;
    body.text=text;
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx,mine?12:20,8);
    [body drawTextInRect:body.bounds];
    CGContextRestoreGState(ctx);
    [body release];
    UIImage *image=UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return image;
}

#include "SyncPolicy.h"
static BOOL ocOffline(id value) {
    return [value isEqual:@"NETWORK_UNAVAILABLE"] || [value isEqual:OCT(@"网络不可用",@"Network unavailable")] || [value isEqual:OCT(@"无网络连接",@"No connection")];
}
static NSString *ocReason(NSString *code) {
    if(![code isKindOfClass:[NSString class]]) return nil;
    if(ocOffline(code)) return OCT(@"无网络",@"Offline");
    if([code hasPrefix:@"FLOOD_WAIT_"]) {
        long wait=[code length]>11?[[code substringFromIndex:11] integerValue]:0;
        return wait>0?[NSString stringWithFormat:OCT(@"请求频繁，请在 %ld 秒后重试",@"Try again in %ld seconds"),wait]:OCT(@"请求频繁，请稍后重试",@"Too many requests. Try later.");
    }
    if([code isEqual:@"UNAUTHORIZED"] || [code isEqual:OCT(@"服务器返回 401",@"Server returned 401")]) return OCT(@"登录已过期，请重新登录",@"Session expired. Sign in again.");
    if([code isEqual:@"PERMISSION_DENIED"] || [code isEqual:@"FORBIDDEN"] || [code isEqual:OCT(@"服务器返回 403",@"Server returned 403")]) return OCT(@"没有权限执行此操作",@"Permission denied");
    if([code isEqual:@"FILE_EXPIRED"] || [code isEqual:@"MEDIA_NOT_FOUND"]) return OCT(@"文件已过期或不存在",@"File expired or missing");
    if([code isEqual:@"INSUFFICIENT_COINS"]) return OCT(@"旧币不足",@"Not enough coins");
    if([code isEqual:@"INVALID_PASSWORD"]) return OCT(@"密码不正确",@"Wrong password");
    if([code isEqual:@"INVALID_CODE"]) return OCT(@"验证码无效",@"Invalid code");
    if([code hasPrefix:OCT(@"服务器返回 5",@"Server returned 5")]) return OCT(@"服务器暂时不可用，请稍后重试",@"Server unavailable. Try again later.");
    return code;
}
// Never let directional overrides from a display name reorder system status.
static NSString *navigationName(NSString *name){
    NSString *value=readableEmoji(name);
    NSMutableString *safe=nil;
    NSUInteger start=0;
    for(NSUInteger i=0;i<[value length];i++){
        unichar c=[value characterAtIndex:i];
        if(c>=0xd800 && c<=0xdbff && i+1<[value length] && ([value characterAtIndex:i+1]&0xfc00)==0xdc00){++i;continue;}
        if(c>=32 && !(c>=0xd800 && c<=0xdfff) && !(c>=0x2028 && c<=0x202e) && !(c>=0x2066 && c<=0x2069)
            && !(c>=0x200b && c<=0x200f) && c!=0x061c && c!=0xfeff)continue;
        if(!safe)safe=[NSMutableString string];
        if(i>start)[safe appendString:[value substringWithRange:NSMakeRange(start,i-start)]];
        start=i+1;
    }
    if(safe && start<[value length])[safe appendString:[value substringFromIndex:start]];
    return safe ?: value;
}
static NSString *offlineCaption(NSString *clean,CGFloat width){
    NSString *suffix=OCT(@"无网络",@"Offline");
    if(![clean length])return suffix;
    UIFont *font=[UIFont boldSystemFontOfSize:17];
    NSString *join=@"\u200e · ";
    CGFloat space=width-[[join stringByAppendingString:suffix] sizeWithFont:font].width-6;
    if(space<26)return suffix;
    if([clean sizeWithFont:font].width>space){
        CGFloat limit=space-[@"…" sizeWithFont:font].width;
        NSUInteger end=0;
        while(end<[clean length]){
            NSUInteger next=NSMaxRange([clean rangeOfComposedCharacterSequenceAtIndex:end]);
            if([[clean substringToIndex:next] sizeWithFont:font].width>limit)break;
            end=next;
        }
        if(!end)return suffix;
        clean=[[clean substringToIndex:end] stringByAppendingString:@"…"];
    }
    return [NSString stringWithFormat:@"\u200e%@%@%@",clean,join,suffix];
}
static void ocNetworkTitle(UINavigationItem *item, BOOL offline) {
    if(!item) return;
    if(item.titleView.tag==9770 && [item.titleView isKindOfClass:[UIButton class]]) {
        NSString *caption=offline?offlineCaption(navigationName(item.title),item.titleView.bounds.size.width):navigationName(item.title);
        UIButton *button=(UIButton *)item.titleView;
        if(![[button titleForState:UIControlStateNormal] isEqual:caption]) [button setTitle:caption forState:UIControlStateNormal];
        return;
    }
    if(!offline) { if(item.titleView.tag==9769) item.titleView=nil; return; }
    if(item.titleView) return;
    UILabel *notice=[[[UILabel alloc] initWithFrame:CGRectMake(0,0,152,36)] autorelease];
    notice.tag=9769; notice.backgroundColor=[UIColor clearColor]; notice.textColor=[UIColor whiteColor];
    notice.textAlignment=UITextAlignmentCenter; notice.font=[UIFont boldSystemFontOfSize:16];
    notice.text=offlineCaption(navigationName(item.title),notice.bounds.size.width);
    item.titleView=notice;
}
#include "OCMediaUpload.inc"
// Track an actual outside tap, not the release of the long press that
// presented the sheet. UIKit owns iPad popover cancellation.
static BOOL OCOutsideTap(UIActionSheet *sheet,UITouch *touch,UITouch **outside){
    if(!touch || touch.phase==UITouchPhaseCancelled){*outside=nil;return NO;}
    // Some iOS versions deliver the dimming backdrop as a private descendant
    // of the sheet itself. Treat only a real UIControl (button) as "inside".
    BOOL blank=YES;
    UIView *view=touch.view;
    if(view==sheet || [view isDescendantOfView:sheet]){
        blank=YES;
        for(UIView *v=view;v && v!=sheet;v=v.superview){
            if([v isKindOfClass:[UIControl class]]){blank=NO;break;}
        }
    }
    if(touch.phase==UITouchPhaseBegan)*outside=blank?touch:nil;
    if(touch.phase!=UITouchPhaseEnded)return NO;
    BOOL cancel=*outside==touch && blank;
    *outside=nil;return cancel;
}
static void OCCancelVisibleSheet(UIActionSheet *sheet){
    NSInteger i=sheet.cancelButtonIndex;
    if(i>=0 && i<sheet.numberOfButtons)[sheet dismissWithClickedButtonIndex:i animated:ocMotion];
}
#if defined(OC_LAYOUT_DIAGNOSTICS)
static NSMutableString *sheetTrace;
static void ocSheetTrace(NSString *line) {
    @synchronized([NSString class]){
        if([sheetTrace length]>6000)return;
        if(!sheetTrace)sheetTrace=[[NSMutableString alloc] init];
        [sheetTrace appendFormat:@"%@\n",line];
        [sheetTrace writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/sheet-touch.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
}
#else
#define ocSheetTrace(...) ((void)0)
#endif
#include "Services.inc"
#include "Presence.inc"
#include "Voice.inc"

// One immutable layout per source row. The height pass never creates images.
@interface OCMessageLayout : NSObject {
@public
    NSDictionary *source,*quote;
    NSString *text,*senderName;
    CGSize size;
    NSInteger kind;
    long long avatarMedia;
    BOOL mine;
    BOOL photo,sticker,video,file,card,forward;
    NSUInteger lastUse,presentationEpoch,snapshotSerial;
}
@end
@implementation OCMessageLayout
- (void)dealloc { [source release];[quote release];[text release];[senderName release];[super dealloc]; }
@end
#if OC_MODERN_SDK
#include "OCPadTransition.h"
@protocol OCPadConversationOwner
- (void)startPadRotation;
- (void)padSizeChanged;
- (void)finishPadRotation;
- (NSString *)displayDialog:(NSDictionary *)entry;
@end
@interface OCPadRoot : UIViewController {
@public
    id<OCPadConversationOwner> owner;
}
@end
@implementation OCPadRoot
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation {
    return UIInterfaceOrientationIsLandscape(orientation) || UIInterfaceOrientationIsPortrait(orientation);
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];[owner finishPadRotation];
}
- (void)willRotateToInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration {
    [super willRotateToInterfaceOrientation:orientation duration:duration];
    [owner startPadRotation];
}
- (void)willAnimateRotationToInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration {
    [super willAnimateRotationToInterfaceOrientation:orientation duration:duration];
    [owner padSizeChanged];
}
- (void)didRotateFromInterfaceOrientation:(UIInterfaceOrientation)from {
    [super didRotateFromInterfaceOrientation:from];
    [owner finishPadRotation];
}
@end
#endif

@interface OldChat : NSObject <
#if OC_MODERN_SDK
OCPadConversationOwner,UIPopoverControllerDelegate,
#endif
ServiceHost,UIApplicationDelegate,UITableViewDelegate,UITableViewDataSource,UITextFieldDelegate,UIAlertViewDelegate,UIActionSheetDelegate,UITextViewDelegate,UITabBarDelegate,UIImagePickerControllerDelegate,UINavigationControllerDelegate> {
    UIWindow *window;
    BOOL tabletLayout;
    NSTimeInterval masterPulledAt[4];
    UITableView *padList;
    NSArray *padItems;
    NSDictionary *padAlphabet;
    NSInteger padSection;
#if OC_MODERN_SDK
    UIView *padPanel,*padSearch,*padDivider;
    BOOL padRotating,padNeedsReflow;
    CGPoint padListOffset,padPanelOffset;
    NSInteger padFeedAnchor,padFeedSection;
    CGFloat padFeedOffset,padAnchorDelta;
    BOOL padFollowTail;
    UINavigationItem *padNav;
    UITextField *padQuery;
    UISegmentedControl *padKinds;
    UIBarButtonItem *padClose,*padBack;
    UILabel *padEmptyTip;
    UIView *padEmpty,*padShade,*padPane,*padStage,*padSheet;
    CGSize lastPadSize;
    UIPopoverController *albumPopover;
#endif
    UIViewController *photoPresenter;
    UINavigationController *mediaNavigation;
    UIButton *nativeSend;
    OCVoice recording;
    BOOL micInitialized,hasMic,voiceHeld;
    CGFloat voiceY;
    BOOL voiceCancelArmed,voiceSentPart;
    int voiceSeconds;
    long long outboxOwner;
    BOOL outboxIndexInvalid;
    NSMutableArray *outbox,*pendingFIFO,*retiredPending;
    NSDictionary *pendingChoice;
    NSMutableSet *removedIDs;
    UIImagePickerController *photoPicker;
    UIViewController *pickerHost;
    BOOL pickerForDraft,draftSubmitting;
    NSUInteger draftPickGeneration;
    UIView *albumPanel;
    UIScrollView *albumGrid;
    UIActivityIndicatorView *albumSpinner;
    UIViewController *mediaPresenter;
    NSUInteger albumScanGeneration;
    BOOL albumForDraft;
    NSArray *albumFiles;
    UIImage *albumSelection;
    NSArray *stickerChoices;
    UIView *stickerPanel;
    NSString *selectedSticker;
    int emojiMode,profileImageMode;
    BOOL exporting;
    NSNumber *exportTicket;
    UISegmentedControl *retentionControl,*statusSegments;
    NSArray *retentionSwitches;
    UISwitch *memberMute;
    NSMutableArray *emojiPaths;
    NSDictionary *emojiDraft;
    BOOL stickerHeld;
    NSUInteger stickerLimit;
    UIButton *heldTile;
    NSUInteger importCount,importSkipped;
    BOOL needsLatestCoverage;
    UIView *screen;
    UIView *startupCover;
    BOOL conversationTransition;
    BOOL detailOverlay,transitionOpen,mediaScheduled;
    CGFloat savedStorageOffset;
    NSMutableArray *bitmapOrder;
    NSUInteger bitmapBytes;
    NSInteger scratchLeft;
    BOOL scratchPending;
    BOOL newFoil;
    NSString *adminTask,*chosenName;
    NSNumber *chosenMember,*adminGroup;
    NSDictionary *adminParams;
    NSTimeInterval nextPresenceFetch;
    NSNumber *quickPeer;
    BOOL networkUnavailable;
    UIAlertView *informationAlert;
    NSTimeInterval lastAlertTime;
    UITextField *cardSearchField;
    UIView *cardSearchStrip;
    NSArray *cardUserChoices,*cardGroupChoices;
    BOOL showingCardPicker,cardGroupsMode;
    NSUInteger navSamples,layoutHits,layoutMisses,historyPaints;
    NSUInteger paintRows,paintHits,paintMisses,lastPaintHits,lastPaintMisses,lastPaintRows;
    long long layoutChat,layoutOwner;
    NSUInteger presentationEpoch;
    BOOL layoutEnglish;
    double historyPaintTotal,historyPaintPeak,lastPaintTime;
#if OC_TARGET == 200
    NSUInteger legacyTableExits, legacyVisibleChatRows, legacyMainTables;
#endif
    NSTimeInterval navCaptureStart,navCaptureEnd,navAnimationStart;
    NSTimeInterval firstTabMS,firstGroupsMS,lastTabMS,lastGroupsMS;
    NSTimeInterval navCaptureSum,navCapturePeak,navPrepSum,navPrepPeak,navAnimationSum,navAnimationPeak;
    BOOL uiReady,restoringStartup;
    BOOL showingSearch,searchLoading,remoteSearchStarted,remoteSearchMore;
    NSMutableArray *searchMatches;
    NSNumber *searchCursor;
    NSUInteger searchVisibleCount;
    NSMutableDictionary *dialogPreferences,*dialogSettings;
    long long dialogSettingsUID;
    long long dialogPreferencesUID;

    UIToolbar *selectionBar;
    BOOL attachmentMenuOpen;
    UIButton *attachButton;
    UILabel *selectionCountLabel;
    UIBarButtonItem *selectionReportItem,*selectionDeleteItem,*selectionForwardItem;
    BOOL transitioningPage;
    UINavigationBar *bar;
    UINavigationItem *nav;
    UILabel *status;
    NSString *pageTitle;
    UIActivityIndicatorView *spinner;
    BOOL pullingMaster;
#if OC_MODERN_SDK
    UINavigationBar *padListBar;
#endif
    BOOL addMode;
    UIView *login,*composer;
    UITableView *table;
    UITouch *chatTouchIdentity;
    UITableView *chatTouchList;
    Bubble *outlinedBubble;
    CGPoint chatTouchStart;
    NSDictionary *heldMessage,*heldDialog;
    NSInteger dialogActions[4];
    NSNumber *replySequence;
    UIView *replyBar;
    UILabel *replyPreview;
    NSArray *chatSourceRows;
    NSInteger chatSourceSection;
    CGPoint chatSourceOffset;
    NSString *chatSourceTitle;
    BOOL openingDetailConversation,showingForwardRecord;
    NSString *padDetailKey;
    NSNumber *detailImageScope;
    NSMutableDictionary *forwardPreviewCache;
    BOOL restoringChatSource;
    BOOL momentsFromProfile,momentAuthorDetail;
    NSNumber *momentParentUser;
    NSNumber *momentParentOriginGroup;
    NSMutableArray *momentStack;
    NSUInteger momentsRevision;
    long long pendingLikeID;
    NSArray *pendingComment;
    NSDictionary *momentSnapshot;
    NSString *momentSnapshotPath;
    NSArray *feedReadJob;
    NSMutableDictionary *feedModels;
    NSArray *memberList;
    UITextField *memberSearch;
    UIView *memberSearchStrip;
    NSDictionary *memberPage;
    NSNumber *memberPageGroup;
    long long memberRowsVersion;
    NSUInteger memberDisplayLimit,memberBudget;
    NSDictionary *contactAlphabetIndex,*detailAlphabetIndex;
    NSArray *destinationChoices;
    UITextField *destinationSearchField;
    UIView *destinationSearchStrip;
    BOOL showingDestinationsList;
    UIView *liveTransitionView;
    NSMutableDictionary *noticeCache;
    NSString *formOperation;
    NSDictionary *searchParams;
    NSInteger searchKind,searchDays;
    OldChatDetailPage *searchParent,*groupParent;
    NSMutableArray *groupParentRows,*detailParents;
    NSArray *reportPages[2];
    NSTimeInterval reportReadAt[2];
    long long reportOwner;
    unsigned reportPending;
    int reportIndex;
    BOOL viewingReports,nativeReturning;
    NSMutableArray *parentSearchRows;
    NSNumber *countGroup,*onlineCount;
    NSTimeInterval countChecked;
    NSArray *recentTerms;
    NSNumber *searchSender;

    NSString *senderCaption;
    NSDictionary *formParams;
    NSNumber *momentUser;
    BOOL showingMoments;
    NSNumber *displayedMoment;
    long long pendingAudienceID;

    BOOL chatTapConsumed;
    BOOL formFromOutside;
    NSUInteger detailGeneration,contactGeneration,contactAlertRequest;
    NSInteger contactAlertChoice;
    NSNumber *friendAlertTarget;
    NSDictionary *chatReturnMoments;
    CGPoint momentAuthorReturnOffset;
    UITextField *packetAmount,*packetCount,*packetTitle;
    NSString *claimPacketID;
    NSArray *accountChoices;
    BOOL suspendingAccount,expiringSession;
    long long previousAccountUID;
    NSString *previousAccountToken;
    BOOL previousAccountUnsaved;
    NSDictionary *pendingPacket;
    BOOL editingStickers;
    UITextField *contactAlertInput;
    UIAlertView *contactAlert;
    UIAlertView *customTitleAlert;
    UITextField *customTitleInput;
    UISegmentedControl *customTitleColors;
    NSString *pendingTitleName,*pendingTitleColor;
    CGPoint contactAlertCenter;
    NSMutableDictionary *readObserved,*readAcknowledged;
    NSTimeInterval nextReadAttempt;
    NSMutableDictionary *cardCache;
    BOOL viewingMomentImage;
    NSNumber *momentImageID;
    UINavigationItem *photoSource;
    NSString *photoFallback;
    NSUInteger photoGeneration;
    NSString *reportTargetType;
    UITextView *momentDraft;
    UISegmentedControl *momentVisibility;
    NSMutableArray *draftPhotos;
    UIView *draftPhotoGrid,*draftFooter;
    UIControl *draftBackground;
    BOOL reportingGroup;
    NSMutableArray *reportReasons;
    NSNumber *reportGroupID;
    UITextField *momentComment;
    UILabel *momentDraftPlaceholder,*momentDraftCount;
    UIView *momentCommentBar;
    UIView *messageSearchBar;
    UITextField *messageSearchInput;
    BOOL contactsShowGroups,contactsLoaded,contactsDirty;
    NSArray *sortedContactRows;
    NSMutableDictionary *contactByPeer,*contactByChat;
    UIActionSheet *dismissibleChatSheet;
    UITouch *outsideSheetTouch;
    BOOL sheetClosing,changingMaster,slidingOut;
    NSTimeInterval feedDue,noticeDue;
    BOOL inboxOpen,inboxReadPending,inboxReadInFlight;
    NSUInteger inboxGeneration,inboxCountRequest;
    NSInteger inboxReadFloor;
    unsigned feedFailures;
    BOOL feedDirty,feedInitial;
    NSInteger noticeUnread,chatUnread;
    BOOL badgeKnown,finishingBackgroundPoll;
    BOOL feedToTop;
    BOOL feedRequested;
    NSDictionary *noticeSnapshot;
    UIViewController *miniShareSource;
    UIViewController *noticeSource; // owned by the current navigation stack
    NSArray *contactGroupRows,*dialogSnapshot;
    NSDictionary *groupLetters,*contactLetters;
    long long dialogAccount;
    BOOL groupDirectoryDirty;
    NSTimeInterval lastDialogsRequest;
    NSMutableDictionary *alphabetKeys;
    UIView *fixedInputBar;
    CGFloat detailKeyboardHeight;
    CGPoint momentsFeedOffset;
    NSMutableSet *selectedMessages;
    NSArray *reportChoices;
    NSUInteger reportOffset,reportGeneration;
    NSArray *forwardBundleRows;
    NSString *localClipboard;
    NSDictionary *activeDialog;
    UINavigationController *detailNavigation;
    OldChatDetailPage *detailPage;
    NSMutableArray *detailRows;
    NSMutableArray *profileSectionStarts;
    NSMutableDictionary *detailPositions;
    NSString *positionedDetailKey;
    NSMutableDictionary *personVisibility;
    long long personVisibilityUID;
    NSNumber *detailClearChat;
    NSDictionary *profileShareCard;
    NSNumber *detailUser,*detailGroup,*detailOriginGroup;
    BOOL showingTitleCatalog,titleCatalogLoaded,titleLoadFailed;
    NSMutableArray *titleItems;
    long long titleCustomPrice;
    BOOL titlePriceValid;
    long long pendingTitlePrice,pendingTitleUID;
    NSString *pendingTitleToken;
    NSString *pendingTitleID;
    CGPoint walletReturnOffset;
    UISegmentedControl *formColorControl;
    BOOL leavingChat;
    UITextField *remarkField;
    UITextField *user,*password,*text;
    UISegmentedControl *enter;
    NSMutableArray *rows,*contactRows;
    NSUInteger historyGeneration,historyReadEpoch,stampReady;
    long long stampPrevious;
    NSMutableData *stampBuffer;
    BOOL readingHistory,historyLoaded,openingReadPending,openingFillAttempted,fillingOpening;
    NSDictionary *meProfile;
    BOOL avatarLoading,bitmapLoading,bitmapScanNeeded;
    NSMutableSet *unavailableThumbnails;
    long long pictureCacheUID;
    NSMutableDictionary *bitmapCache;
    NSMutableSet *bitmapFailures;
    NSMutableDictionary *measureCache,*measureBackup,*pictureCache,*timeLabels;
    NSMutableDictionary *bubbleSnapshots;
    NSMutableArray *bubbleSnapshotOrder;
    NSUInteger bubbleSnapshotBytes;
    long long snapshotWarmChat;
    NSInteger snapshotWarmFrom,snapshotWarmTo,snapshotWarmCursor;
    NSMutableDictionary *avatarAttempted;
    NSUInteger mediaEpoch;
    NSTimeInterval lastThumbScan;
    CGRect tailRect;
    CGFloat tailContentHeight;
    NSUInteger tailCount,tailGeneration;
    long long tailSequence;
    NSMutableDictionary *avatarPending;
    NSTimeInterval nextAvatarBatch;
    Wire *wire,*pollWire;
    OCPresence *livePresence;
    NSString *token;
    NSNumber *chat;
    long long uid;
    BOOL busy,active,editingMessage,exportingLogs,updateChecking;
    NSUInteger requestSerial,activeRequest;
    UIAlertView *blockingAlert; // non-owning, only this alert may release its own UI lock
    BOOL deletionQueued;
    NSTimer *timer;
    UITabBar *tabs;
    NSInteger section;
    NSMutableDictionary *profiles,*known,*memberNames;
    UIButton *older;
    BOOL expandedHistory,catchUp,quoteContext;
    long long liveTop, historyAnchor;
    NSMutableArray *liveBatch;
    unsigned latestRequests,deltaRequests;
    BOOL profilesPending;
    NSTimeInterval recentGroupActivity,historyRetryAt;
    BOOL openingTail;
    int historyFailures;
    NSUInteger pollEpoch;
    NSNumber *pendingAck;
    BOOL readViewportDirty,serviceRoleChecked;
    NSUInteger pollsCompleted,liveCount,emptyPolls;
    long long quoteHighlightSeq;
    NSUInteger quoteHighlightGeneration;
    BOOL latestControlVisible,followLatest;
    UIBarButtonItem *chatRefreshItem,*chatLatestItem,*chatBackItem;
    UIButton *chatTitleControl; UISegmentedControl *contactsTitleControl;

    BOOL loadingOlder,polling;
    NSTimeInterval nextPoll;
    int pollFailures;
    NSMutableDictionary *syncMeta;
    NSTimeInterval lastFetch,lastUserScroll,lastChatTap;
    NSUInteger automaticChecks,manualChecks,automaticHistory;
    BOOL startingAutomaticRequest,passiveRequest;
    NSNumber *pendingPeer;
    NSUInteger pendingPeerGeneration;
    NSString *cacheRoot;
    NSURL *fallbackURL;
    BOOL usedFallback;
    NSMutableDictionary *mediaLinks;
    NSString *mediaKey;
    BOOL sessionUnsaved,searching,sessionReadDeferred;
    OSStatus saveCode;
    UIView *searchHeader;
    UITextField *queryField;
    NSNumber *friendID;
    NSURL *imageURL;
    NSURLConnection *transfer;
    NSFileHandle *output;
    NSMutableData *transferBuffer;
    BOOL downloadingMovie,downloadingFile,downloadingVoice;
    id<OCVoicePlayer> voicePlayer;
    NSString *playingVoice;
    long long requestedVoiceChat,requestedVoiceSeq,playingVoiceChat,playingVoiceSeq;
    NSUInteger voiceSourceGeneration;
    NSTimer *playbackTimer;
    OCVoiceMeter *activeMeter;
    float playbackFraction;
    NSString *downloadName;
    MPMoviePlayerController *moviePlayer;
    NSString *destination;
    long long expected,receivedBytes,lastProgressBytes;
    BOOL checkingSize;
    UIView *previewPanel;
}
#if OC_MODERN_SDK
- (void)layoutPadLogin;
- (void)layoutPadOverlay;
- (void)recordPadGeometry;
- (void)layoutMomentDraft;
- (void)finishPadRotation;
- (void)layoutPadColumns;
- (BOOL)tracksPadMasterForPage:(UIViewController *)page;
- (void)stagePadMasterForPage:(UIViewController *)page;
- (void)showPadTab:(NSInteger)target;
- (void)selectPadRow:(NSDictionary *)entry index:(NSUInteger)index;
- (void)searchPadContacts;
- (void)rememberPadViewport;
- (void)reflowPadFeed;
- (CGFloat)momentBodyHeight:(NSString *)body;
- (void)reconcilePadPage:(UINavigationController *)stack;
- (void)updatePadList:(NSArray *)items;
- (void)syncPadButtons;
- (BOOL)splitPad;
#endif
- (NSArray *)homeItems:(NSInteger)tab;
- (NSArray *)directoryMatches:(NSString *)raw;
- (void)selectMasterRow:(NSDictionary *)row index:(NSUInteger)rowIndex;
- (BOOL)allowMasterSelection;
- (void)syncPadReturn;
- (void)fillMemberPage;
- (UIView *)conversationHost;
- (void)beginConversationTransition:(BOOL)entering;
- (void)commitConversationTransition;
- (void)finishConversationTransition;
- (void)toggleSelectedAtIndex:(NSIndexPath *)index;
- (void)updateSelectionControls;
- (void)refreshVisibleFeed;
- (void)handleMessageChoice:(UIActionSheet *)sheet index:(NSInteger)index;
- (CGFloat)detailWidth;
- (CGFloat)detailContentExtra;
- (void)rememberAccount;
- (void)showPage:(NSString *)name;
- (void)findFriend;
- (void)downloadImage;
- (BOOL)useChatThumb;
- (void)useMomentThumb:(NSString *)reason;
- (void)offerImage:(NSDictionary *)response;
- (void)askDownload;
- (void)presentImage;
- (void)endMessagePress;
- (void)dismissComposerKeyboard;
- (void)showDismissibleChatSheet:(UIActionSheet *)sheet;
- (void)renderPending;
- (void)drainPending;
- (BOOL)discardPendingFor:(NSNumber *)cid;
- (void)request:(NSString *)method params:(NSDictionary *)params;
- (void)discardRowGeometryForChat:(long long)cid;
- (void)discardRowGeometryForCurrentAccount;
- (void)scheduleBubbleSnapshotWarm;
- (void)warmBubbleSnapshots;
- (void)storeBubbleSnapshot:(UIImage *)image forKey:(NSNumber *)key;
- (void)clearBubbleSnapshots;
@end
// Local metadata only, never included in the RPC parameters.
static NSDictionary *recallMarker(NSDictionary *row,NSNumber *seq,long long actor) {
    NSNumber *who=[NSNumber numberWithLongLong:actor];
    NSMutableDictionary *marker=[NSMutableDictionary dictionaryWithObjectsAndKeys:seq,@"seq",
        [NSNumber numberWithBool:YES],@"deleted",who,@"recalled_by",messageSender(row) ?: who,@"sender_id",nil];
    for(NSString *key in [NSArray arrayWithObjects:@"chat_id",@"created_at",@"date",@"timestamp",@"sender_name",@"type",nil]){
        id value=[row objectForKey:key];
        if([value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]])[marker setObject:value forKey:key];
    }
    return marker;
}
@implementation OldChat
- (void)applicationDidFinishLaunching:(UIApplication *)app {
    BOOL highDensity=NO;
#if OC_MODERN_SDK
    UIScreen *display=[UIScreen mainScreen];
    tabletLayout=UI_USER_INTERFACE_IDIOM()==UIUserInterfaceIdiomPad && display.bounds.size.width>=700;
    if([display respondsToSelector:@selector(scale)]) highDensity=display.scale>1;
#endif
    char model[64]={0};size_t bytes=sizeof(model)-1;
    if(sysctlbyname("hw.machine",model,&bytes,NULL,0)!=0)model[0]=0;
    uint64_t memory=0;bytes=sizeof(memory);
    if(sysctlbyname("hw.memsize",&memory,&bytes,NULL,0)!=0)memory=0;
    devicePolicy=OCPolicyForMachine([NSString stringWithUTF8String:model],(unsigned)(memory>>20),OC_MODERN_SDK,highDensity);
    NSString *limits=[NSString stringWithFormat:@"%@ tier=%u ram=%u bitmapMB=%u thumb=%u rows=%u moving=%u idle=%u",
        [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"],devicePolicy.tier,(unsigned)(memory>>20),
        devicePolicy.bitmapBudget>>20,devicePolicy.thumbEdge,devicePolicy.residentRows,devicePolicy.movingDecode,devicePolicy.idleDecode];
    limits=[limits stringByAppendingFormat:@" history=%u members=%u guard=%u batch=%u",devicePolicy.read.historyPage,
        devicePolicy.read.memberPage,devicePolicy.read.historyGuard,devicePolicy.read.thumbnailBatch];
    [limits writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/device-policy.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSDictionary *prefs=[NSDictionary dictionaryWithContentsOfFile:ocSettingsPath()];
    OCEnglish=number([prefs objectForKey:@"english"])!=0;
    ocMotion=!number([prefs objectForKey:@"disableMotion"]);
    OCPadKeepPortraitSidebar=tabletLayout && number([prefs objectForKey:@"keepPadPortraitSidebar"])!=0;
    [UIView setAnimationsEnabled:ocMotion];

    window=[[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    // The grouped-table pattern can be transparent outside a table on iPad 3.2.
    window.backgroundColor=tabletLayout?[UIColor colorWithRed:.82 green:.85 blue:.89 alpha:1]:[UIColor groupTableViewBackgroundColor];
    screen=[[UIView alloc] initWithFrame:[[UIScreen mainScreen] applicationFrame]];
    screen.backgroundColor=window.backgroundColor;
#if OC_MODERN_SDK
    if(tabletLayout){
        OCPadRoot *root=[[OCPadRoot alloc] init];
        root->owner=self;photoPresenter=root;
        screen.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        // Keep UIKit's device transform off the layer used for horizontal
        // push transitions. In particular a landscape close must not fall down.
        UIView *canvas=[[[UIView alloc] initWithFrame:screen.frame] autorelease];
        canvas.autoresizingMask=screen.autoresizingMask;
        canvas.backgroundColor=screen.backgroundColor;
        screen.frame=canvas.bounds;[canvas addSubview:screen];
        root.view=canvas;
        if([window respondsToSelector:@selector(setRootViewController:)])window.rootViewController=root;
        else [window addSubview:canvas]; // iPad OS 3.2 uses the first controller view
    }else
#endif
    {
        photoPresenter=[[UIViewController alloc] init];
        photoPresenter.view=screen;
        [window addSubview:screen];
    }
    [self showStartupCover];
    [window makeKeyAndVisible];
    NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(detailKeyboardShown:) name:UIKeyboardWillShowNotification object:nil];
    [center addObserver:self selector:@selector(detailKeyboardHidden:) name:UIKeyboardWillHideNotification object:nil];
    
    [self performSelector:@selector(prepareUI) withObject:nil afterDelay:0];
}
- (void)showStartupCover {
    startupCover=[[UIView alloc] initWithFrame:tabletLayout?screen.bounds:screen.frame];
    startupCover.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    startupCover.backgroundColor=screen.backgroundColor;
    CGFloat centerX=CGRectGetMidX(startupCover.bounds), centerY=CGRectGetMidY(startupCover.bounds);
    UIImage *icon=[UIImage imageWithContentsOfFile:[[NSBundle mainBundle] pathForResource:@"Icon" ofType:@"png"]];
    UIImageView *badge=[[[UIImageView alloc] initWithImage:icon] autorelease];
    badge.contentMode=UIViewContentModeScaleAspectFit;
    badge.frame=CGRectMake(centerX-28,centerY-58,56,56);
    [startupCover addSubview:badge];
    UIActivityIndicatorView *activity=[[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray] autorelease];
    activity.center=CGPointMake(centerX,centerY+23);
    [startupCover addSubview:activity]; [activity startAnimating];
    if(tabletLayout){
        badge.autoresizingMask=activity.autoresizingMask=UIViewAutoresizingFlexibleTopMargin|UIViewAutoresizingFlexibleBottomMargin|UIViewAutoresizingFlexibleLeftMargin|UIViewAutoresizingFlexibleRightMargin;
        [screen addSubview:startupCover];
    }else [window addSubview:startupCover];
}
- (void)finishStartupCover {
    if(!startupCover) return;
    if(!ocMotion){[self startupFadeFinished:nil finished:nil context:NULL];return;}
    [UIView beginAnimations:nil context:NULL];
    [UIView setAnimationDuration:.22];
    [UIView setAnimationDelegate:self];
    [UIView setAnimationDidStopSelector:@selector(startupFadeFinished:finished:context:)];
    startupCover.alpha=0;
    [UIView commitAnimations];
}
- (void)startupFadeFinished:(NSString *)animation finished:(NSNumber *)finished context:(void *)context {
    [startupCover removeFromSuperview];
    [startupCover release]; startupCover=nil;
}
- (void)prepareUI {
    
    rows=[[NSMutableArray alloc] init];
    contactRows=[[NSMutableArray alloc] init];
    liveBatch=[[NSMutableArray alloc] init];
    unavailableThumbnails=[[NSMutableSet alloc] init];
    avatarAttempted=[[NSMutableDictionary alloc] init];
    avatarPending=[[NSMutableDictionary alloc] init];
    bitmapCache=[[NSMutableDictionary alloc] init];
    bitmapOrder=[[NSMutableArray alloc] init];
    bitmapFailures=[[NSMutableSet alloc] init];
    ocDeleteLegacyMeasures();
    presentationEpoch=1;
    measureCache=[[NSMutableDictionary alloc] init]; measureBackup=[[NSMutableDictionary alloc] init]; pictureCache=[[NSMutableDictionary alloc] init];
    snapshotWarmChat=0;
    cacheRoot=[[OCDataRoot() stringByAppendingPathComponent:@"Library"] copy];

    profiles=[[NSMutableDictionary alloc] init];
    memberNames=[[NSMutableDictionary alloc] init];
    known=[[NSMutableDictionary alloc] init];
    syncMeta=[[NSMutableDictionary alloc] init];
    wire=[[Wire alloc] init];
    pollWire=[[Wire alloc] init];
    mediaLinks=[[NSMutableDictionary alloc] init];
    bar=[[[UINavigationBar alloc] initWithFrame:CGRectMake(0,0,320,44)] autorelease];
    nav=[[UINavigationItem alloc] initWithTitle:OCT(@"旧聊",@"OldChat")];
    [bar pushNavigationItem:nav animated:NO];
    [screen addSubview:bar];
    login=[[[UIView alloc] initWithFrame:CGRectMake(0,44,320,392)] autorelease];
    [screen addSubview:login];
    if(tabletLayout)login.backgroundColor=screen.backgroundColor;
    status=[label(CGRectMake(0,0,170,38),16) retain];
    status.textAlignment=UITextAlignmentCenter;
    status.backgroundColor=[UIColor colorWithRed:.85 green:.89 blue:.93 alpha:1];
    [self setStatus:OCT(@"仅在前台接收消息",@"Receives messages while open")];
    status.backgroundColor=[UIColor clearColor]; status.textColor=[UIColor whiteColor];
    nav.titleView=status;
    spinner=[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite];
    alignActivity(spinner,bar);
    tabs=[[UITabBar alloc] initWithFrame:CGRectMake(0,411,320,49)];
    NSMutableArray *items=[NSMutableArray array];
    NSArray *titles=[NSArray arrayWithObjects:OCT(@"消息",@"Chats"),OCT(@"通讯录",@"Contacts"),OCT(@"发现",@"Discover"),OCT(@"我的",@"Me"),nil];
    for(int n=0;n<4;n++) [items addObject:[[[UITabBarItem alloc] initWithTitle:[titles objectAtIndex:n] image:tabIcon(n) tag:n] autorelease]];
    tabs.items=items;
    tabs.delegate=self;
    tabs.selectedItem=[items objectAtIndex:0];
    tabs.hidden=YES;
    tabs.frame=CGRectMake(0,screen.bounds.size.height-49,320,49);
    [screen addSubview:tabs];
    
#if OC_MODERN_SDK
    if(tabletLayout)[self finishPadRotation];
#endif
    [self performSelector:@selector(restoreStartupSession) withObject:nil afterDelay:0];
}
- (BOOL)resumeStoredSession {
    CFAbsoluteTime sessionStart=CFAbsoluteTimeGetCurrent();
    token=[restoreSessionSlot(&uid,nil,&sessionReadDeferred) copy];
    sessionMS=(CFAbsoluteTimeGetCurrent()-sessionStart)*1000;
    if(!token)return NO;
    restoringStartup=YES;
    [self showPage:OCT(@"消息",@"Chats")];
    NSArray *args=[NSArray arrayWithObjects:cacheRoot,[NSNumber numberWithLongLong:uid],token,nil];
    [NSThread detachNewThreadSelector:@selector(loadStartupCache:) toTarget:self withObject:args];
    return YES;
}
- (void)restoreStartupSession {
    if(![self resumeStoredSession])[self prepareLoginControls];
    uiReady=YES;
    if(!restoringStartup) { startupNote(@"initial page ready"); [self finishStartupCover]; }
    timer=[NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
}
- (void)retryProtectedSession {
    if(!uiReady || restoringStartup || previousAccountToken || suspendingAccount)return;
    if(token && sessionUnsaved && saveCode==errSecInteractionNotAllowed){
        saveCode=saveSession(token,uid);
        sessionUnsaved=saveCode!=errSecSuccess;
        if(!sessionUnsaved){
            [self rememberAccount];
            if(!chat && section==0)[self setStatus:pageTitle];
        }
    } else if(sessionReadDeferred && !token && !busy && !detailNavigation && !login.hidden &&
              ![user.text length] && ![password.text length] && !user.editing && !password.editing){
        [self resumeStoredSession];
    }
}
#if OC_MODERN_SDK
- (void)applicationProtectedDataDidBecomeAvailable:(UIApplication *)application {
    [self retryProtectedSession];
}
#endif
- (void)loadStartupCache:(NSArray *)args {
    CFAbsoluteTime loadStart=CFAbsoluteTimeGetCurrent();
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSString *root=[args objectAtIndex:0], *account=[[args objectAtIndex:1] description];
    NSMutableDictionary *payload=[NSMutableDictionary dictionary];
    NSArray *names=[NSArray arrayWithObjects:@"profiles",@"contacts",@"me",@"sync",@"dialogs",nil];
    NSArray *paths=[NSArray arrayWithObjects:
        [NSString stringWithFormat:@"profiles-%@.plist",account],
        [NSString stringWithFormat:@"page-%@-1.plist",account],
        [NSString stringWithFormat:@"me-%@.plist",account],
        [NSString stringWithFormat:@"sync-%@.plist",account],
        [NSString stringWithFormat:@"page-%@-0.plist",account],nil];
    for(NSUInteger i=0;i<[names count];i++) {
        NSAutoreleasePool *part=[[NSAutoreleasePool alloc] init];
        NSString *name=[names objectAtIndex:i];

        NSString *path=[root stringByAppendingPathComponent:[paths objectAtIndex:i]];
        id value=(i==1 || i==4)?[NSArray arrayWithContentsOfFile:path]:[NSDictionary dictionaryWithContentsOfFile:path];
        if(i==1 && value) {
            CFAbsoluteTime sortStart=CFAbsoluteTimeGetCurrent();
            value=preparedDirectory(value,nil);
            directoryMS=(CFAbsoluteTimeGetCurrent()-sortStart)*1000;
        }
        if(value) [payload setObject:value forKey:name];
        [part drain];
    }
    NSDictionary *palette=[NSDictionary dictionaryWithContentsOfFile:[root stringByAppendingPathComponent:[NSString stringWithFormat:@"palette-%@.plist",account]]];
    if(palette)[payload setObject:palette forKey:@"palette"];
    NSMutableDictionary *pref=[NSMutableDictionary dictionary],*settings=[NSMutableDictionary dictionary];
    NSDictionary *empty=[NSDictionary dictionary];
    NSUInteger visible=0;
    for(id dialog in [payload objectForKey:@"dialogs"]){
        if(![dialog isKindOfClass:[NSDictionary class]])continue;
        long long cid=number([dialog objectForKey:@"chat_id"]);
        if(cid<=0)continue;
        NSAutoreleasePool *part=[[NSAutoreleasePool alloc] init];
        NSString *key=[NSString stringWithFormat:@"%lld",cid];
        NSString *p=[root stringByAppendingPathComponent:[NSString stringWithFormat:@"detail-%@-dialog-%@.plist",account,key]];
        [pref setObject:[NSDictionary dictionaryWithContentsOfFile:p] ?: empty forKey:key];
        if(visible++<8 || number([dialog objectForKey:@"unread"])>0){
            NSString *s=[root stringByAppendingPathComponent:[NSString stringWithFormat:@"detail-%@-settings-%@.plist",account,key]];
            [settings setObject:[NSDictionary dictionaryWithContentsOfFile:s] ?: empty forKey:key];
        }
        [part drain];
    }
    [payload setObject:pref forKey:@"preferences"];[payload setObject:settings forKey:@"settings"];
    NSMutableDictionary *valid=[NSMutableDictionary dictionary], *versions=[NSMutableDictionary dictionary];
    NSDictionary *saved=[payload objectForKey:@"profiles"];
    for(NSString *key in saved) {
        id person=[saved objectForKey:key];
        if(![person isKindOfClass:[NSDictionary class]]) continue;
        [valid setObject:person forKey:key];
        id version=[person objectForKey:@"profile_ver"];
        if(number(version)>0) [versions setObject:version forKey:key];
    }
    [payload removeObjectForKey:@"profiles"];
    [payload setObject:valid forKey:@"validProfiles"];
    [payload setObject:versions forKey:@"versions"];
    NSString *path=[root stringByAppendingPathComponent:[NSString stringWithFormat:@"friend-notice-%@.plist",account]];
    [payload setObject:[NSNumber numberWithBool:[[NSFileManager defaultManager] fileExistsAtPath:path]] forKey:@"friendNotice"];
    NSDictionary *preferenceSnapshot=[[pref copy] autorelease];
    cacheMS=(CFAbsoluteTimeGetCurrent()-loadStart)*1000;
    [self performSelectorOnMainThread:@selector(startupCacheReady:) withObject:[NSArray arrayWithObjects:[args objectAtIndex:2],payload,nil] waitUntilDone:YES];
    NSArray *dialogs=[payload objectForKey:@"dialogs"];
    if([dialogs count]){
        NSMutableArray *groups=[NSMutableArray array];
        for(id item in dialogs){
            if(!record(item) || number([item objectForKey:@"type"])!=2)continue;
            NSNumber *cid=[item objectForKey:@"chat_id"];
            if(number(cid)<=0)continue;
            id hidden=[[preferenceSnapshot objectForKey:[cid description]] objectForKey:@"hiddenThrough"];
            if(hidden && number([item objectForKey:@"top_seq"])<=number(hidden))continue;
            NSMutableDictionary *entry=[NSMutableDictionary dictionaryWithDictionary:item];
            [entry setObject:groupName(item) ?: [cid description] forKey:@"title"];
            [groups addObject:entry];
        }
        NSArray *sorted=preparedDirectory(groups,nil);
        [self performSelectorOnMainThread:@selector(initialGroupsReady:) withObject:[NSArray arrayWithObjects:[args objectAtIndex:2],dialogs,sorted,nil] waitUntilDone:NO];
    }
    [pool drain];
}
- (void)startupCacheReady:(NSArray *)delivery {
    if(!restoringStartup || ![token isEqual:[delivery objectAtIndex:0]]) return;
    CFAbsoluteTime applyStart=CFAbsoluteTimeGetCurrent();
    NSDictionary *payload=[delivery objectAtIndex:1];
    
    [self applyPalette:[payload objectForKey:@"palette"]];
    [dialogPreferences release];dialogPreferences=[[payload objectForKey:@"preferences"] retain];dialogPreferencesUID=uid;
    [dialogSettings release];dialogSettings=[[payload objectForKey:@"settings"] retain];dialogSettingsUID=uid;
    [profiles addEntriesFromDictionary:[payload objectForKey:@"validProfiles"]];
    [known addEntriesFromDictionary:[payload objectForKey:@"versions"]];
    id contacts=[payload objectForKey:@"contacts"];
    if(contacts) {
        [self invalidateContactOrder]; [contactRows setArray:contacts];
        [sortedContactRows release]; sortedContactRows=[contacts retain];
        if(!alphabetKeys)alphabetKeys=[[NSMutableDictionary alloc] init];
        for(NSDictionary *entry in contacts){
            NSString *title=field(entry,@"title"),*key=field(entry,@"alphabet");
            if([alphabetKeys count]>=768)break;
            if(title && key)[alphabetKeys setObject:key forKey:title];
        }
        contactsLoaded=YES; contactsDirty=NO;
    }
    [meProfile release]; meProfile=[[payload objectForKey:@"me"] retain];[self updateStatusButton];
    id savedSync=[payload objectForKey:@"sync"];
    if(savedSync) [syncMeta addEntriesFromDictionary:savedSync];
    if([[payload objectForKey:@"friendNotice"] boolValue]) [[tabs.items objectAtIndex:1] setBadgeValue:@"1"];
    id dialogs=[payload objectForKey:@"dialogs"];
    [self useDialogSnapshot:dialogs ?: [NSArray array]];
    if(!chat && section==0 && dialogs) { [rows setArray:[self visibleDialogs:dialogs]]; [self reloadTable]; }
    restoringStartup=NO;
    [self scheduleCleanup];
    applyMS=(CFAbsoluteTimeGetCurrent()-applyStart)*1000;
    startupNote(@"initial page ready");
    [self finishStartupCover];
    if(active)[self performSelector:@selector(refreshInitialDialogs:) withObject:token afterDelay:ocMotion?.23:0];
}
- (void)refreshInitialDialogs:(NSString *)account {
    if(active && token==account && !chat && !section && !detailNavigation && !transitioningPage && !busy){
        startingAutomaticRequest=YES;[self refresh];startingAutomaticRequest=NO;
    }
}
- (void)prepareLoginControls {
    if(user) return;
    UILabel *title=label(CGRectMake(25,16,270,32),22);
    title.font=[UIFont boldSystemFontOfSize:22];
    title.text=OCT(@"登录旧聊",@"Sign in to OldChat");
    title.textColor=[UIColor colorWithRed:.25 green:.32 blue:.43 alpha:1];
    title.shadowColor=[UIColor whiteColor];
    title.shadowOffset=CGSizeMake(0,1);
    [login addSubview:title];
    user=input(CGRectMake(20,56,280,39),OCT(@"用户名或邮箱",@"Username or email"));
    user.keyboardType=UIKeyboardTypeEmailAddress;
    password=input(CGRectMake(20,99,280,39),OCT(@"密码",@"Password"));
    password.secureTextEntry=YES;
    user.delegate=password.delegate=self;
    user.returnKeyType=UIReturnKeyNext;
    password.returnKeyType=UIReturnKeyGo;
    [login addSubview:user];
    [login addSubview:password];
    enter=[self whiteProfileButton:OCT(@"登录",@"Sign in") action:@selector(signIn)];
    enter.frame=CGRectMake(20,151,280,42);
    [login addSubview:enter];
    UISegmentedControl *signup=[self whiteProfileButton:OCT(@"注册账号",@"Sign up") action:@selector(registerUser)];
    signup.frame=CGRectMake(20,205,280,42); [login addSubview:signup];
    UISegmentedControl *recover=[self whiteProfileButton:OCT(@"找回账号或重置密码",@"Find account or reset password") action:@selector(recoverUser)];
    recover.frame=CGRectMake(20,259,280,42); [login addSubview:recover];
}
- (void)installMainTable {
    UITableView *old=table;
    CGRect frame=old?old.frame:CGRectMake(0,44,320,390);
    if(old){
        // Disconnect while the old view still owns its cells. A delayed scroll
        // callback must never address the next page's rows.
        old.delegate=nil;
        old.dataSource=nil;
        old.hidden=YES;
        [old.layer removeAllAnimations];
    }
    table=[[[UITableView alloc] initWithFrame:frame style:UITableViewStylePlain] autorelease];
    table.alwaysBounceVertical=YES;
    table.hidden=YES;
    if(old){
        [screen insertSubview:table belowSubview:old];
        [old removeFromSuperview];
    }else [screen addSubview:table];
    table.delegate=self;
    table.dataSource=self;
}
- (void)prepareTable {
    if(table) return;
    [self installMainTable];
    searchHeader=[searchStrip(&queryField,OCT(@"搜索联系人",@"Find a contact"),self,@selector(searchContacts)) retain];
    queryField.delegate=self;

    [queryField addTarget:self action:@selector(filterContacts:) forControlEvents:UIControlEventEditingChanged];
    older=[button(CGRectMake(0,0,320,40),OCT(@"加载更早消息",@"Load earlier messages"),self,@selector(loadOlder)) retain];
    [screen addSubview:searchHeader]; searchHeader.hidden=YES;
    UIView *barView=[[[UIView alloc] initWithFrame:CGRectMake(0,416,320,44)] autorelease];
    composer=barView;
    composer.hidden=YES;
    [screen addSubview:composer];
    UINavigationBar *inputBar=[[[UINavigationBar alloc] initWithFrame:composer.bounds] autorelease];
    inputBar.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    inputBar.userInteractionEnabled=NO;
    [composer addSubview:inputBar];

    UIButton *attach=[UIButton buttonWithType:UIButtonTypeCustom];
    attachButton=attach;
    attach.frame=CGRectMake(8,7,30,30);
    [attach setImage:chatGlyph(NO) forState:UIControlStateNormal];
    [attach addTarget:self action:@selector(attachmentDown) forControlEvents:UIControlEventTouchDown];
    [attach addTarget:self action:@selector(attachmentUp) forControlEvents:UIControlEventTouchUpInside];
    [attach addTarget:self action:@selector(cancelAttachmentHold) forControlEvents:UIControlEventTouchCancel|UIControlEventTouchUpOutside|UIControlEventTouchDragExit];
    [composer addSubview:attach];

    text=input(CGRectMake(46,7,228,30),OCT(@"输入消息",@"Message"));
    text.delegate=self;
    text.returnKeyType=UIReturnKeySend;
    [composer addSubview:text];

    nativeSend=entryButton(CGRectMake(282,7,30,30),chatSendGlyph(),self,@selector(sendText));
    [nativeSend addTarget:self action:@selector(voiceDown:event:) forControlEvents:UIControlEventTouchDown];
    [nativeSend addTarget:self action:@selector(voiceDrag:event:) forControlEvents:UIControlEventTouchDragInside|UIControlEventTouchDragOutside];
    [nativeSend addTarget:self action:@selector(voiceUp:event:) forControlEvents:UIControlEventTouchUpInside|UIControlEventTouchUpOutside];
    [nativeSend addTarget:self action:@selector(abortVoice) forControlEvents:UIControlEventTouchCancel];
    [text addTarget:self action:@selector(updateSendGlyph) forControlEvents:UIControlEventEditingChanged];
    [composer addSubview:nativeSend];
    replyBar=[[UIView alloc] initWithFrame:CGRectMake(0,-34,320,34)];
    replyBar.backgroundColor=[UIColor colorWithRed:.89 green:.92 blue:.96 alpha:1];
    replyPreview=label(CGRectMake(10,0,267,34),13);
    replyPreview.textColor=[UIColor darkGrayColor];
    [replyBar addSubview:replyPreview];
    UIButton *cancelReply=[UIButton buttonWithType:UIButtonTypeCustom];
    cancelReply.frame=CGRectMake(276,0,44,34);
    cancelReply.font=[UIFont boldSystemFontOfSize:22];
    [cancelReply setTitle:@"×" forState:UIControlStateNormal];
    [cancelReply setTitleColor:[UIColor colorWithRed:.34 green:.41 blue:.50 alpha:1] forState:UIControlStateNormal];
    [cancelReply setTitleColor:[UIColor darkGrayColor] forState:UIControlStateHighlighted];
    [cancelReply addTarget:self action:@selector(clearComposerReply) forControlEvents:UIControlEventTouchUpInside];
    cancelReply.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;
    replyPreview.autoresizingMask=UIViewAutoresizingFlexibleWidth;
    [replyBar addSubview:cancelReply];
    replyBar.hidden=YES;
    [screen insertSubview:replyBar aboveSubview:table];
}
- (NSString *)composerText {
    return text.text;
}
- (void)setComposerText:(NSString *)value {
    text.text=value ?: @"";
    [self updateSendGlyph];
}
- (BOOL)composerEditing {
    return [text isFirstResponder];
}
- (void)composerResign {
    [text resignFirstResponder];
}
- (void)composerEndEditing {
    [text endEditing:YES];
}
- (void)composerBecomeFirstResponder {
    [text becomeFirstResponder];
}
- (void)setComposerInteractionEnabled:(BOOL)enabled {
    text.userInteractionEnabled=enabled;
}
- (void)layout:(BOOL)keyboard {
    editingMessage=keyboard;
    CGFloat replyHeight=chat && replySequence?34:0;
    CGFloat kb=keyboard?(detailKeyboardHeight>0?detailKeyboardHeight:(tabletLayout?264:216)):0;
    OCMainLayout f=OCMainFrames(screen.bounds.size.width,screen.bounds.size.height,tabletLayout,chat!=nil,section==1,kb,replyHeight);
    // The stage inside the fixed column uses local coordinates.
    if(tabletLayout)f.left=0;
#if OC_MODERN_SDK
    if(tabletLayout && !chat && [self tracksPadMasterForPage:detailNavigation.topViewController]){
        OCDetailFrame master=OCPadMasterFrame(screen.bounds.size.width,[self splitPad],YES);
        f.left=master.left;f.width=master.width;
    }
#endif
    bar.frame=CGRectMake(f.left,0,f.width,44);
    if(spinner.superview==bar)alignActivity(spinner,bar);
    composer.frame=CGRectMake(f.left,f.composerY,f.width,44);
    text.frame=CGRectMake(46,7,f.width-92,30);
    nativeSend.frame=CGRectMake(f.width-38,7,30,30);
    replyBar.hidden=replyHeight==0;
    replyBar.frame=CGRectMake(f.left,f.composerY-replyHeight,f.width,34);
    table.frame=CGRectMake(f.left,f.tableY,f.width,f.tableHeight);
    older.frame=CGRectMake(0,0,f.width,40);
#if OC_MODERN_SDK
    if(padRotating)return;
#endif
    if(followLatest && !readingHistory && !loadingOlder && !quoteContext) [self scrollToLatest];
}
- (void)scrollToLatest {
    if(!chat || (![rows count] && !table.tableFooterView)) return;
    [table layoutIfNeeded];
    CGFloat bottom=MAX(0,table.contentSize.height-table.bounds.size.height);
    [table setContentOffset:CGPointMake(0,bottom) animated:NO];
}
- (void)settleOpeningAtLatest {
    if(!followLatest || !chat || readingHistory || loadingOlder || quoteContext || leavingChat)return;
    if(table.dragging || table.decelerating)return;
    if(transitioningPage || table.tracking) {
        [self performSelector:@selector(settleOpeningAtLatest) withObject:nil afterDelay:.08]; return;
    }
    openingTail=NO;
    [table layoutIfNeeded];
    [self scrollToLatest];
    [self updateLatestControl];
}

- (void)setComposerPlaceholder:(NSString *)hint {
    text.placeholder=hint ?: @"";
}
- (void)textFieldDidBeginEditing:(UITextField *)f { if(f==text)[self layout:YES]; }
- (void)textFieldDidEndEditing:(UITextField *)f { if(f==text)[self layout:NO]; }
- (BOOL)textFieldShouldReturn:(UITextField *)f {
#if OC_MODERN_SDK
    if(f==padQuery){[self searchPadContacts];return NO;}
#endif
    if(f==contactAlertInput) {
        if(contactAlertChoice==10){[f resignFirstResponder];return NO;}
        [f resignFirstResponder];
        [contactAlert dismissWithClickedButtonIndex:1 animated:ocMotion];
    } else if(f==momentComment) [self sendInlineComment];
    else if(f==messageSearchInput) [self startMessageSearch];
    else if(f==remarkField) [self saveRemark];
    else if(f==queryField) [self searchContacts];
    else if(f==memberSearch) [self submitMemberSearch];
    else if(f==cardSearchField) [self submitCardSearch];
    else if(f==destinationSearchField) [self submitDestinationSearch];
    else if(f==user) [password becomeFirstResponder];
    else if(f==password) [self signIn];
    else [self sendText];
    return NO;
}
- (void)setStatus:(NSString *)message {
    NSString *base=pageTitle ?: OCT(@"旧聊",@"OldChat");
    BOOL offline=networkUnavailable && token && login.hidden;
    NSString *caption=offline?offlineCaption(navigationName(base),chat?MIN(164,chatTitleControl.bounds.size.width):status.bounds.size.width):base;
    if(!offline && ([message rangeOfString:OCT(@"失败",@"Failed")].location!=NSNotFound || [message rangeOfString:OCT(@"无法",@"Cannot")].location!=NSNotFound || [message rangeOfString:OCT(@"过期",@"Expired")].location!=NSNotFound || [message isEqual:OCT(@"同步暂停",@"Sync paused")]))
        caption=[NSString stringWithFormat:@"%@ · %@",base,message];
    if(!offline && token && sessionUnsaved && !chat && !section && [caption isEqual:base])
        caption=OCT(@"消息 · 登录未保存",@"Chats · Not saved");
    if(![status.text isEqual:caption]) status.text=caption;
    UIButton *button=chat?chatTitleControl:nil;
    if(button && ![[button titleForState:UIControlStateNormal] isEqual:caption])
        [button setTitle:caption forState:UIControlStateNormal];
}
- (void)networkChanged:(BOOL)offline {
    BOOL changed=networkUnavailable!=offline;
    networkUnavailable=offline;
    if(changed){
        [self setStatus:pageTitle];
        if(!chat && section==0 && !searching)[table reloadData];
        if(padList && padSection==0)[padList reloadData];
    }
    if(changed) ocNetworkTitle(detailNavigation.topViewController.navigationItem,offline);
}
- (void)setBusy:(BOOL)value {
    if(!value && (activeRequest || blockingAlert))return;
    busy=value;
    if(value && (!passiveRequest || pullingMaster)){
        UINavigationBar *host=bar;
#if OC_MODERN_SDK
        if(pullingMaster && padListBar)host=padListBar;
#endif
        alignActivity(spinner,host);
        [spinner startAnimating];
    }else{
        [spinner stopAnimating];
        if(!value)[(UIActivityIndicatorView *)[detailNavigation.navigationBar viewWithTag:9771] stopAnimating];
    }
    enter.enabled=!value;
    [self updateSendGlyph];
    nav.leftBarButtonItem.enabled=!value || passiveRequest;
#if OC_MODERN_SDK
    if(tabletLayout && !chat)[self syncPadButtons];
    else
#endif
    nav.rightBarButtonItem.enabled=!value;
    
}
- (void)request:(NSString *)method params:(NSDictionary *)params {
    if(busy || activeRequest) return;
    if(++requestSerial==0)++requestSerial;
    activeRequest=requestSerial;
    if([method isEqual:@"moments.feed"] || [method isEqual:@"moments.user"] || [method isEqual:@"moments.comment"]){
        UINavigationBar *header=detailNavigation.navigationBar;
        if(header && header.topItem.titleView.tag==9770){
            UIActivityIndicatorView *progress=(UIActivityIndicatorView *)[header viewWithTag:9771];
            if(!progress){
                progress=[[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite] autorelease];
                progress.tag=9771;
            }
            alignActivity(progress,header);
            [progress startAnimating];
        }
    }
    if([method isEqual:@"dialogs.get"])lastDialogsRequest=[NSDate timeIntervalSinceReferenceDate];
    if([method isEqual:@"local.momentPhoto"] || [method isEqual:@"local.groupReport"])draftSubmitting=YES;
    passiveRequest=startingAutomaticRequest;
    [self setBusy:YES];
    if(!passiveRequest && ![method isEqual:@"local.deleteMessages"]) [self setStatus:OCT(@"正在连接…",@"Connecting…")];
    NSDictionary *snapshot=params?[[params copy] autorelease]:[NSDictionary dictionary];
    // A dictionary copy alone leaves the live profile-version map shared with the encoder.
    if([[snapshot objectForKey:@"known"] isKindOfClass:[NSMutableDictionary class]]){
        NSMutableDictionary *job=[NSMutableDictionary dictionaryWithDictionary:snapshot];
        [job setObject:[[[snapshot objectForKey:@"known"] copy] autorelease] forKey:@"known"];
        snapshot=job;
    }
    id metadata=[NSNull null];
    if([method isEqual:@"messages.delete"]){
        NSNumber *seq=[snapshot objectForKey:@"seq"];
        NSDictionary *original=messageAtSequence(rows,number(seq));
        if(!original && number([heldMessage objectForKey:@"seq"])==number(seq))original=heldMessage;
        metadata=recallMarker(original,seq,uid);
    }
    NSArray *job=[NSArray arrayWithObjects:method,snapshot,[self historyDBPath],[NSNumber numberWithUnsignedInteger:historyGeneration],
        [NSNumber numberWithLongLong:uid],token ?: (id)[NSNull null],[NSNumber numberWithUnsignedInteger:activeRequest],metadata,nil];
    [NSThread detachNewThreadSelector:@selector(work:) toTarget:self withObject:job];
}
- (NSNumber *)uploadPhotoMedia:(NSDictionary *)params ticket:(NSString *)ticket reference:(NSString **)reference {
    NSString *source=[params objectForKey:@"source"];
    NSData *data=source?[NSData dataWithContentsOfMappedFile:source]:[params objectForKey:@"data"];
    NSUInteger length=[data length];
    if(!length || (source && length>8*1024*1024)) [NSException raise:@"OldChat" format:OCT(@"文件为空或超过 8 MB",@"File empty or over 8 MB")];
    NSNumber *mid=uploadWithRef(wire,ticket,data,params,!source,reference);
    if(source) {
        NSString *filename=[params objectForKey:@"filename"];
        NSString *ext=[[filename pathExtension] lowercaseString];
        NSString *name=nil;
        long long account=number([params objectForKey:@"uid"]);
        if(movieExtension(params))
            name=[NSString stringWithFormat:@"media-%lld-%lld-orig.%@",account,number(mid),ext];
        else name=cachedAttachmentName(account,number(mid),filename);
        NSString *folder=[params objectForKey:@"folder"] ?: [[source stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
        if(!movieExtension(params) && existingAttachment(folder,account,number(mid),name))return mid;
        NSString *path=[folder stringByAppendingPathComponent:name];
        if([data writeToFile:path atomically:YES])chmod([path fileSystemRepresentation],0600);
        return mid;
    }
    NSString *path=[[params objectForKey:@"folder"] stringByAppendingPathComponent:[NSString stringWithFormat:@"image-%lld-%lld-orig",number([params objectForKey:@"uid"]),number(mid)]];
    if([data writeToFile:path atomically:YES]) chmod([path fileSystemRepresentation],0600);
    NSString *thumb=[[params objectForKey:@"folder"] stringByAppendingPathComponent:[NSString stringWithFormat:@"image-%lld-%lld-thumb",number([params objectForKey:@"uid"]),number(mid)]];
    if([[params objectForKey:@"thumbnail"] writeToFile:thumb atomically:YES]) chmod([thumb fileSystemRepresentation],0600);
    return mid;
}
- (NSDictionary *)uploadChatPhoto:(NSDictionary *)params ticket:(NSString *)ticket {
    if([params objectForKey:@"voiceData"]) {
        NSNumber *media=uploadMediaBytes(wire,ticket,[params objectForKey:@"voiceData"],params,NO);
        NSString *folder=[OCDataRoot() stringByAppendingPathComponent:@"Documents"];
        NSString *file=[folder stringByAppendingPathComponent:[NSString stringWithFormat:@"media-%lld-%lld-orig.wav",number([params objectForKey:@"uid"]),number(media)]];
        if([[params objectForKey:@"voiceData"] writeToFile:file atomically:YES])chmod([file fileSystemRepresentation],0600);
        NSDictionary *extra=pair(@"duration_ms",[params objectForKey:@"duration_ms"]);
        return [wire call:@"messages.send" params:[NSDictionary dictionaryWithObjectsAndKeys:[params objectForKey:@"chat_id"],@"chat_id",[NSNumber numberWithInt:3],@"type",media,@"media_id",@"{\"voice_text\":\"\",\"filename\":\"voice.wav\"}",@"body",extra,@"extra",[params objectForKey:@"random_id"],@"random_id",nil] token:ticket];
    }
    NSNumber *mid=[self uploadPhotoMedia:params ticket:ticket reference:NULL];
    if([params objectForKey:@"emoji"]){
        NSString *body=[NSString stringWithFormat:@"{\"emoji\":1,\"w\":%@,\"h\":%@}",[params objectForKey:@"width"],[params objectForKey:@"height"]];
        return [wire call:@"messages.send" params:[NSDictionary dictionaryWithObjectsAndKeys:[params objectForKey:@"chat_id"],@"chat_id",[NSNumber numberWithInt:2],@"type",mid,@"media_id",body,@"body",pair(@"emoji",[params objectForKey:@"emoji"]),@"extra",[params objectForKey:@"random_id"],@"random_id",nil] token:ticket];
    }
    return [wire call:@"messages.send" params:[NSDictionary dictionaryWithObjectsAndKeys:[params objectForKey:@"chat_id"],@"chat_id",[params objectForKey:@"type"] ?: [NSNumber numberWithInt:2],@"type",mid,@"media_id",[params objectForKey:@"filename"] ?: @"",@"body",[params objectForKey:@"random_id"],@"random_id",nil] token:ticket];
}
#include "OCDraft.inc"
#include "OCOutbox.inc"
- (void)work:(NSArray *)args {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    id result;
    id session=[args objectAtIndex:5];
    NSString *ticket=session==[NSNull null]?nil:session;
    @try {
        NSString *method=[args objectAtIndex:0]; NSDictionary *params=[args objectAtIndex:1];
        result=nil;
        NSMutableDictionary *rpcParams=nil;
        if([params objectForKey:@"cache_scope"] || [params objectForKey:@"local_forward"] || [params objectForKey:@"local_draft"] || [params objectForKey:@"local_profile_share"]) {
            rpcParams=[NSMutableDictionary dictionaryWithDictionary:params];
            [rpcParams removeObjectForKey:@"cache_scope"];
            [rpcParams removeObjectForKey:@"local_forward"];
            [rpcParams removeObjectForKey:@"local_draft"];
            [rpcParams removeObjectForKey:@"local_profile_share"];
        }
        if([method isEqual:@"messages.getHistory"] && [[params objectForKey:@"dir"] isEqual:@"before"] && !number([params objectForKey:@"anchor_seq"])) {
            rpcParams=[NSMutableDictionary dictionaryWithDictionary:params];
            [rpcParams removeObjectForKey:@"anchor_seq"];
        }
        if([method isEqual:@"messages.getHistory"] && [[params objectForKey:@"dir"] isEqual:@"before"] &&
           number([params objectForKey:@"anchor_seq"])>1){
            int requested=(int)number([params objectForKey:@"limit"]);
            HistoryStore *lookup=[[HistoryStore alloc] initWithPath:[args objectAtIndex:2] error:NULL];
            int missing=[lookup missingBefore:number([params objectForKey:@"anchor_seq"])
                chat:number([params objectForKey:@"chat_id"]) limit:requested];
            [lookup release];
            if(missing>0 && missing<requested){
                rpcParams=[NSMutableDictionary dictionaryWithDictionary:params];
                [rpcParams setObject:[NSNumber numberWithInt:missing] forKey:@"limit"];
            }
        }
        BOOL uploading=[method isEqual:@"local.outbox"];
        if([method isEqual:@"local.deleteMessages"]){
            NSString *error=nil;
            HistoryStore *store=[[HistoryStore alloc] initWithPath:[args objectAtIndex:2] error:&error];
            NSArray *seqs=[params objectForKey:@"sequences"];
            BOOL ok=[store deleteLocalSequences:seqs chat:number([params objectForKey:@"chat_id"]) error:&error];
            [store release];
            result=ok?(id)pair(@"accepted",seqs):(error ?: OCT(@"删除本机消息失败",@"Could not delete local messages"));
        }else if([method isEqual:@"local.reportMessages"])result=[wire call:@"report.submit" params:params token:ticket];
        else if([method isEqual:@"local.avatar"] || [method isEqual:@"local.cover"]){
            NSString *ref=nil;
            NSNumber *mid=[self uploadPhotoMedia:params ticket:ticket reference:&ref];
            BOOL avatar=[method isEqual:@"local.avatar"];
            NSDictionary *update=pair(avatar?@"avatar_url":@"cover_url",ref);
            NSDictionary *reply=[wire call:@"users.updateProfile" params:update token:ticket];
            if([reply objectForKey:@"ok"] && !number([reply objectForKey:@"ok"]))[NSException raise:@"OldChat" format:@"%@",field(reply,@"error") ?: OCT(@"资料更新失败",@"Profile update failed")];
            result=pair(@"user",[NSDictionary dictionaryWithObjectsAndKeys:mid,avatar?@"avatar_media_id":@"cover_media_id",ref,avatar?@"avatar_url":@"cover_url",nil]);
        }
        else if([method isEqual:@"local.momentPhoto"] || [method isEqual:@"local.groupReport"]) result=[self uploadDraft:method params:params ticket:ticket];
        else if([method isEqual:@"local.clearDialog"] || [method isEqual:@"local.clearHistory"]) {
            NSString *error=nil;
            HistoryStore *store=[[HistoryStore alloc] initWithPath:[args objectAtIndex:2] error:&error];
            BOOL cleared=[store clearMessagesForChat:number([params objectForKey:@"chat_id"]) error:&error];
            [store release];
            if(!cleared) [NSException raise:@"OldChat" format:@"%@",error ?: OCT(@"清除本机历史失败",@"Could not clear history")];
            result=[NSDictionary dictionary];
        } else if(([method isEqual:@"moments.feed"] || [method isEqual:@"moments.user"]) &&
                  number([params objectForKey:@"limit"])==1 && number([params objectForKey:@"before_id"])>1){
            long long expectedPost=number([params objectForKey:@"before_id"])-1;
            @try {
                NSDictionary *reply=[wire call:@"moments.get" params:pair(@"moment_id",[NSNumber numberWithLongLong:expectedPost]) token:ticket];
                result=singleMomentPage(reply,expectedPost);
                if(!result)[NSException raise:@"OldChat" format:@"%@",OCT(@"动态编号不符，保留原缓存",@"Post mismatch. Cached post retained.")];
            } @catch(NSException *ex) {
                if(![[ex reason] isEqual:@"UNKNOWN_METHOD"] && ![[ex reason] isEqual:@"METHOD_NOT_ALLOWED"])@throw;
                result=[wire call:method params:rpcParams ?: params token:ticket];
            }
        } else if([method isEqual:@"dialogs.get"]){
            result=OCDialogSlice(wire,params,ticket,[NSDate timeIntervalSinceReferenceDate]);
            if(!result)[NSException raise:@"OldChat" format:@"%@",OCT(@"未收到完整会话列表",@"Incomplete chat list")];
        } else result=uploading?[self sendPending:params ticket:ticket]:[wire call:method params:rpcParams ?: params token:ticket];
        if([method isEqual:@"messages.delete"] && record(result) && number([result objectForKey:@"ok"])){
            NSString *err=nil;
            HistoryStore *store=[[HistoryStore alloc] initWithPath:[args objectAtIndex:2] error:&err];
            if(![store mergeMessages:[NSArray arrayWithObject:[args objectAtIndex:7]] chat:number([params objectForKey:@"chat_id"]) error:&err]){
                NSMutableDictionary *response=[NSMutableDictionary dictionaryWithDictionary:result];
                [response setObject:OCT(@"已撤回，本机记录更新失败",@"Recalled, but local save failed") forKey:@"local_error"];
                result=response;
            }
            [store release];
        }
        if((uploading || [method isEqual:@"messages.send"]) && !outboxAck(result,params))result=OCT(@"未确认送达",@"Delivery not confirmed");
        if(([method isEqual:@"messages.send"] || uploading || [method isEqual:@"redpacket.send"]) && [result isKindOfClass:[NSDictionary class]]) {
            id message=[result objectForKey:@"message"];
            if([message isKindOfClass:[NSDictionary class]]) {
                NSString *error=nil;
                HistoryStore *store=[[HistoryStore alloc] initWithPath:[args objectAtIndex:2] error:&error];
                BOOL saved=[store mergeMessages:[NSArray arrayWithObject:plistValue(message)] chat:number([params objectForKey:@"chat_id"]) error:&error];
                [store release];
                if(!saved) {
                    NSMutableDictionary *reply=[NSMutableDictionary dictionaryWithDictionary:result];
                    [reply setObject:error ?: OCT(@"已发送，但本地保存失败",@"Sent but not saved locally") forKey:@"local_error"];
                    result=reply;
                }
            }
        }
        if([method isEqual:@"messages.getHistory"] && [result isKindOfClass:[NSDictionary class]]) {
            NSString *err=nil; HistoryStore *store=[[HistoryStore alloc] initWithPath:[args objectAtIndex:2] error:&err];
            NSString *dir=[params objectForKey:@"dir"]; NSString *moreKey=[dir isEqual:@"before"]?@"has_more_before":@"has_more_after";
            id messages=[result objectForKey:@"messages"] ?: [result objectForKey:@"items"];
            OCPageMode mode=OCHistoryPageMode(result,dir,number([params objectForKey:@"anchor_seq"]));
            if(mode!=OCPageRows)OCNetAdd(mode==OCPageMalformed?OCNetInvalidPage:OCNetEmptyPage,1);
            if(mode==OCPageMalformed){
                [store release];
                [NSException raise:@"OldChat" format:@"%@",OCT(@"消息响应不完整",@"Incomplete history response")];
            }
            if([messages isKindOfClass:[NSArray class]]) {
                NSMutableDictionary *normalized=[NSMutableDictionary dictionaryWithDictionary:result];
                [normalized setObject:messages forKey:@"messages"];
                // An omitted flag is not an authoritative beginning of history.
                if(![normalized objectForKey:moreKey]) [normalized setObject:[NSNumber numberWithBool:([messages count]>0 && ([dir isEqual:@"before"] || [messages count]>=number([(rpcParams ?: params) objectForKey:@"limit"])))] forKey:moreKey];
                result=normalized;
            }
            BOOL ok=store && [messages isKindOfClass:[NSArray class]];
            long long beforeAnchor=number([params objectForKey:@"anchor_seq"]);
            BOOL splitPage=ok && [dir isEqual:@"before"] && number([result objectForKey:moreKey]) &&
                !OCBeforeTouchesAnchor(messages,beforeAnchor);
            BOOL repeatBoundary=NO;
            if(splitPage){
                // A server may permanently omit a sequence. An explicit
                // recheck with the same upper boundary may display the exact
                // page, but it must not certify the skipped interval.
                NSDictionary *prior=[store confirmedPageBefore:beforeAnchor chat:number([params objectForKey:@"chat_id"]) error:NULL];
                long long previous=prior?number([[orderedMessages([prior objectForKey:@"messages"]) lastObject] objectForKey:@"seq"]):0;
                repeatBoundary=previous>0 && previous==number([[orderedMessages(messages) lastObject] objectForKey:@"seq"]);
            }
            NSMutableDictionary *preserved=[NSMutableDictionary dictionary];
            // Only an explicit anchored end may create empty coverage.
            if(mode==OCPageEmptyLatest || mode==OCPageEmptyAfter || mode==OCPageMissingTarget)ok=YES;
            else if(ok && [dir isEqual:@"around"]) ok=[store mergeMessages:messages chat:number([params objectForKey:@"chat_id"]) preserving:preserved error:&err];
            else if(ok) ok=[store storePage:messages chat:number([params objectForKey:@"chat_id"]) direction:dir anchor:number([params objectForKey:@"anchor_seq"]) hasMore:[[result objectForKey:moreKey] boolValue] preserving:preserved error:&err];
            if(ok && [preserved count]){
                NSMutableArray *resolved=[NSMutableArray arrayWithCapacity:[messages count]];
                for(NSDictionary *item in messages){
                    NSNumber *seq=[NSNumber numberWithLongLong:number([item objectForKey:@"seq"])];
                    [resolved addObject:[preserved objectForKey:seq] ?: item];
                }
                [(NSMutableDictionary *)result setObject:resolved forKey:@"messages"];
            }
            // Complete a short newest page from the proven SQLite chain on
            // this worker. Do not add arbitrary rows across a missing interval.
            NSUInteger target=MIN((NSUInteger)RecentChatCount,(NSUInteger)number([params objectForKey:@"limit"]));
            if(ok && splitPage && !repeatBoundary){
                // Saved the lower island. Do not splice it to an unrelated
                // viewport or mark the chat complete. A retry asks only
                // for the newly narrowed gap, never an automatic loop.
                result=OCT(@"记录尚有缺口，请再加载一次",@"History gap. Load earlier messages again.");
            }
            if(ok && !splitPage && [dir isEqual:@"before"] && [messages count] &&
               [messages count]<target && number([result objectForKey:moreKey])){
                NSArray *sorted=orderedMessages([result objectForKey:@"messages"]);
                long long first=number([[sorted objectAtIndex:0] objectForKey:@"seq"]);
                NSDictionary *prefix=[store confirmedMessagesBefore:first chat:number([params objectForKey:@"chat_id"])
                    limit:(int)(target-[sorted count]) error:NULL];
                if([[prefix objectForKey:@"messages"] count]){
                    [(NSMutableDictionary *)result setObject:[[prefix objectForKey:@"messages"] arrayByAddingObjectsFromArray:sorted] forKey:@"messages"];
                    [(NSMutableDictionary *)result setObject:[prefix objectForKey:@"has_more"] forKey:moreKey];
                }
            }
            [store release]; if(!ok) result=err ?: OCT(@"历史保存失败",@"Could not save history");
        }
    }
    @catch(NSException *e) { result=[e reason] ?: OCT(@"连接失败",@"Connection failed"); }
    [self performSelectorOnMainThread:@selector(done:) withObject:[NSArray arrayWithObjects:[args objectAtIndex:0],result ?: OCT(@"服务器未返回结果",@"No response"),[args objectAtIndex:1],[args objectAtIndex:3],[args objectAtIndex:4],session,[args objectAtIndex:6],nil] waitUntilDone:YES];
    [pool drain];
}
- (NSString *)alphabetKey:(NSString *)name {
    if(!alphabetKeys)alphabetKeys=[[NSMutableDictionary alloc] init];
    return cachedIndexName(name,alphabetKeys);
}
- (NSArray *)alphabetizedChoices:(NSArray *)source {
    if(!alphabetKeys)alphabetKeys=[[NSMutableDictionary alloc] init];
    return preparedDirectory(source,alphabetKeys);
}
- (void)toggleContactsKind {
    if(section!=1 || chat) return;
    [pendingPeer release];pendingPeer=nil;
    if(searching || addMode){contactsTitleControl.selectedSegmentIndex=contactsShowGroups?1:0;return;}
    NSTimeInterval start=[NSDate timeIntervalSinceReferenceDate];
    contactsShowGroups=contactsTitleControl.selectedSegmentIndex==1;
    if(!contactsShowGroups)[self performSelector:@selector(refreshContactsIfStale) withObject:nil afterDelay:.15];

    [self stopListMotion:table];
    [self updateContactsTitle];
    [self filterContacts:queryField];
    table.contentOffset=CGPointZero;
    if(contactsShowGroups)[self timeListFrom:start groups:YES];
}
- (void)useDialogSnapshot:(NSArray *)snapshot {
    if(!snapshot || dialogAccount!=uid){
        [contactGroupRows release];contactGroupRows=nil;
        [groupLetters release];groupLetters=nil;
        lastDialogsRequest=0;
    }
    dialogAccount=uid;
    NSArray *copy=[snapshot copy];[dialogSnapshot release];dialogSnapshot=copy;
    groupDirectoryDirty=YES;
}
- (NSArray *)cachedDialogs {
    if(!dialogSnapshot || dialogAccount!=uid) [self useDialogSnapshot:[NSArray arrayWithContentsOfFile:[self dialogsPath]] ?: [NSArray array]];
    return dialogSnapshot;
}
- (void)initialGroupsReady:(NSArray *)result {
    if([result objectAtIndex:0]!=token || [result objectAtIndex:1]!=dialogSnapshot || contactGroupRows || dialogAccount!=uid)return;
    contactGroupRows=[[result objectAtIndex:2] retain];
    groupDirectoryDirty=NO;
}
- (void)prepareContactGroupsIfNeeded {
    NSArray *all=[self cachedDialogs];
    if(contactGroupRows && !groupDirectoryDirty)return;
    NSMutableDictionary *groups=[NSMutableDictionary dictionary];
    for(NSDictionary *entry in all){
        if(!record(entry) || number([entry objectForKey:@"type"])!=2)continue;
        id cid=[entry objectForKey:@"chat_id"];
        if(number(cid)<=0)continue;
        id hidden=[[self dialogPreference:cid] objectForKey:@"hiddenThrough"];
        if(!hidden || number([entry objectForKey:@"top_seq"])>number(hidden)) [groups setObject:entry forKey:cid];
    }
    NSMutableArray *ordered=[NSMutableArray arrayWithCapacity:[groups count]];
    BOOL reordered=NO;
    for(NSDictionary *old in contactGroupRows){
        id cid=[old objectForKey:@"chat_id"];
        NSDictionary *fresh=[groups objectForKey:cid];
        if(!fresh || ![field(old,@"title") isEqual:groupName(fresh) ?: [cid description]]){reordered=YES;continue;}
        NSMutableDictionary *current=[NSMutableDictionary dictionaryWithDictionary:fresh];
        [current setObject:field(old,@"title") forKey:@"title"];
        [current setObject:field(old,@"alphabet") ?: @"~" forKey:@"alphabet"];
        [ordered addObject:current];[groups removeObjectForKey:cid];
    }
    for(id cid in groups){
        NSDictionary *fresh=[groups objectForKey:cid];
        NSMutableDictionary *entry=[NSMutableDictionary dictionaryWithDictionary:fresh];
        [entry setObject:groupName(fresh) ?: [cid description] forKey:@"title"];
        [entry removeObjectForKey:@"alphabet"];[ordered addObject:entry];reordered=YES;
    }
    if(reordered){[groupLetters release];groupLetters=nil;}
    [contactGroupRows release];contactGroupRows=[(reordered?[self alphabetizedChoices:ordered]:ordered) copy];
    groupDirectoryDirty=NO;
}
- (void)invalidateContactOrder {
    [contactByPeer release];contactByPeer=nil;
    [contactByChat release];contactByChat=nil;
    [sortedContactRows release]; sortedContactRows=nil;
    [contactLetters release];contactLetters=nil;
}
- (void)updateContactsTitle {
    if(chat || section!=1) return;
    NSString *name=contactsShowGroups?OCT(@"群聊",@"Groups"):OCT(@"联系人",@"Friends");

    [pageTitle release]; pageTitle=[name copy]; nav.title=name;
    if(!contactsTitleControl) contactsTitleControl=[[self attachmentTabs:OCT(@"联系人",@"Friends") other:OCT(@"群聊",@"Groups") action:@selector(toggleContactsKind)] retain];
    contactsTitleControl.selectedSegmentIndex=contactsShowGroups?1:0;
    [self setStatus:name];
    if(nav.titleView!=contactsTitleControl) nav.titleView=contactsTitleControl;
    queryField.placeholder=contactsShowGroups?OCT(@"搜索群聊",@"Find a group"):OCT(@"搜索联系人",@"Find a contact");
}
- (void)filterContacts:(UITextField *)sender {
    if(chat || section!=1 || searching || addMode) return;
    [rows setArray:[self directoryMatches:sender.text]];
    [self reloadTable];
}
- (NSArray *)directoryMatches:(NSString *)raw {
    NSString *query=[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(contactsShowGroups) [self prepareContactGroupsIfNeeded];
    else if(!sortedContactRows) sortedContactRows=[[self alphabetizedChoices:contactRows] retain];
    NSArray *source=contactsShowGroups?contactGroupRows:sortedContactRows;
    if(![query length])return source ?: [NSArray array];
    NSMutableArray *filtered=[NSMutableArray array];
    for(NSDictionary *entry in source) {
        NSString *name=field(entry,@"title") ?: @"";
        NSString *key=field(entry,@"alphabet") ?: [self alphabetKey:name];
        id identifier=[entry objectForKey:contactsShowGroups?@"chat_id":@"peer_user_id"];
        if(![query length] || [name rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound ||
           [key rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound ||
           (identifier && [[identifier description] rangeOfString:query].location!=NSNotFound)) [filtered addObject:entry];
    }
    return filtered;
}
- (NSArray *)storageFiles:(BOOL)history {
    NSFileManager *fm=[NSFileManager defaultManager];
    NSMutableArray *paths=[NSMutableArray array];
    NSString *documents=[OCDataRoot() stringByAppendingPathComponent:@"Documents"];
    NSArray *favorites=[NSArray arrayWithContentsOfFile:[self stickerPath]];
    NSString *prefix=[NSString stringWithFormat:@"image-%lld-",uid];
    NSString *mediaPrefix=[NSString stringWithFormat:@"media-%lld-",uid];
    NSString *dir=history?cacheRoot:documents;
    for(NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
        if(history?[self isHistoryCacheFile:name]:(![favorites containsObject:name] && ([name hasPrefix:prefix] || [name hasPrefix:mediaPrefix])))
            [paths addObject:[dir stringByAppendingPathComponent:name]];
    }
    // Only the user's explicit media cleanup may collect old detached parts.
    // Recheck the durable index again at confirmation, never trust filenames from it.
    if(!history && uid>0 && !activeRequest && ![pendingFIFO count]){
        NSArray *disk=[NSArray arrayWithContentsOfFile:[self pendingIndex]];
        NSSet *ids=OCLivePartIDs(disk,uid);
        if(ids && (!outbox || outboxOwner!=uid || [ids isEqual:OCLivePartIDs(outbox,uid)])){
            NSString *partPrefix=[NSString stringWithFormat:@"out-%lld-",uid];
            time_t now=time(NULL);
            for(NSString *name in [fm contentsOfDirectoryAtPath:cacheRoot error:NULL]){
                if(!OCOrphanName(name,partPrefix,ids))continue;
                NSString *path=[cacheRoot stringByAppendingPathComponent:name];
                if(OCExpiredPart(path,now))[paths addObject:path];
            }
        }
    }
    return paths;
}
static NSDictionary *transcriptPart(NSString *raw,NSString *kind,cJSON *object);
#include "Settings.inc"
- (void)confirmStorageCategory:(BOOL)history {
    NSArray *files=[self storageFiles:history];
    unsigned long long bytes=0;
    for(NSString *path in files) bytes+=[[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileSize];
    if(history)[self loadPending];
    if(![files count] && !(history && [outbox count])) { [self notify:OCT(@"暂无可清理内容",@"Nothing to clear") message:nil]; return; }
    [self confirm:[NSString stringWithFormat:OCT(@"%@ · %@。只清理本机。",@"%@ · %@. This device only."),history?OCT(@"聊天记录及未发消息",@"History and unsent messages"):OCT(@"媒体缓存",@"Media cache"),fileSize(bytes)]
        action:OCT(@"清理",@"Clear") tag:history?44:45];
}
- (NSString *)reportReceiptPath {
    return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"reports-%lld.plist",uid]];
}
- (void)rememberReport:(NSDictionary *)params result:(NSDictionary *)result {
    if(!uid) return;
    NSString *path=[self reportReceiptPath];
    NSMutableArray *receipts=[NSMutableArray arrayWithArray:[NSArray arrayWithContentsOfFile:path] ?: [NSArray array]];
    NSMutableDictionary *receipt=[NSMutableDictionary dictionaryWithObject:[NSDate date] forKey:@"date"];
    for(NSString *key in [NSArray arrayWithObjects:@"target_type",@"target_id",@"category",nil]) {
        id value=plistValue([params objectForKey:key]);
        if(value) [receipt setObject:value forKey:key];
    }
    id reference=plistValue([result objectForKey:@"report_id"]);
    if(reference) [receipt setObject:reference forKey:@"report_id"];
    [receipts insertObject:receipt atIndex:0];
    if([receipts count]>100) [receipts removeLastObject];
    saveCache(receipts,path);
    [reportPages[0] release];reportPages[0]=nil;reportReadAt[0]=0;
}
// Store confirmed empty arrays as results, never infer an empty list from a missing response.
static NSArray *reportList(NSDictionary *reply,int index){
    NSArray *first=[record(reply) objectForKey:@"items"],*other=[record(reply) objectForKey:index?@"penalties":@"reports"];
    if([first isKindOfClass:[NSArray class]] && [first count])return first;
    return [other isKindOfClass:[NSArray class]]?other:([first isKindOfClass:[NSArray class]]?first:nil);
}
- (void)displayReportTab {
    if(!viewingReports)return;
    NSArray *items=reportPages[reportIndex];
    if(!items && !reportIndex){
        NSArray *local=[NSArray arrayWithContentsOfFile:[self reportReceiptPath]];
        if([local count])items=local;
    }
    if(!items){
        [detailRows removeAllObjects];listPending(detailPage.tableView);
        [detailPage.tableView reloadData];return;
    }
    if(!reportIndex){[self renderReportRows:items];return;}
    [detailRows removeAllObjects];
    for(NSDictionary *item in items)if(record(item))
        [self detailRow:field(item,@"type") ?: OCT(@"处理记录",@"Decisions") value:field(item,@"reason") ?: field(item,@"note") action:nil identifier:nil];
    listHint(detailPage.tableView,[detailRows count]?nil:OCT(@"暂无处理记录",@"No decisions"));
    [detailPage.tableView reloadData];
}
- (void)readReportTabs {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(readReportTabs) object:nil];
    if(!viewingReports || !reportPending || reportOwner!=uid || !token)return;
    if(busy){[self performSelector:@selector(readReportTabs) withObject:nil afterDelay:.25];return;}
    int index=(reportPending & (1<<reportIndex))?reportIndex:1-reportIndex;
    reportPending&=~(1<<index);
    startingAutomaticRequest=YES;
    [self request:index?@"report.penalties":@"report.mine" params:pair(@"limit",[NSNumber numberWithInt:50])];
    startingAutomaticRequest=NO;
}
- (void)finishReportTab:(int)index response:(id)response {
    if(reportOwner!=uid)return;
    NSArray *list=reportList(response,index);
    BOOL changed=list && ![list isEqual:reportPages[index]];
    if(list){
        if(changed){[reportPages[index] release];reportPages[index]=[list copy];}
        reportReadAt[index]=[NSDate timeIntervalSinceReferenceDate];
    }
    if(!viewingReports)return;
    if(index==reportIndex){
        if(changed || (list && detailPage.tableView.tableFooterView.tag==2911))[self displayReportTab];
        if(!list)listHint(detailPage.tableView,ocOffline(response)?OCT(@"无网络",@"Offline"):OCT(@"未能更新，请点右上角刷新",@"Could not update. Tap Refresh."));
    }
    if(index!=reportIndex && !reportPages[reportIndex] && detailPage.tableView.tableFooterView.tag==2913)reportPending|=1<<reportIndex;
    [self readReportTabs];
}
- (void)openMyReports {
    if(reportOwner!=uid){
        for(int i=0;i<2;i++){[reportPages[i] release];reportPages[i]=nil;reportReadAt[i]=0;}
        reportOwner=uid;
    }
    viewingReports=YES;reportIndex=0;reportPending=0;
    for(int i=0;i<2;i++)if(!reportPages[i] || [NSDate timeIntervalSinceReferenceDate]-reportReadAt[i]>60)reportPending|=1<<i;
    [self presentDetailAnimated:NO];
    detailPage.title=OCT(@"我的举报",@"My reports");
    detailPage.pageAction=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refreshDetailPage)] autorelease];
    detailPage.navigationItem.leftBarButtonItem=ocCloseButton(self,@selector(closeDetail));
    UISegmentedControl *reports=[self attachmentTabs:OCT(@"我提交的",@"Submitted") other:OCT(@"收到的处理",@"Decisions") action:@selector(reportTab:)];
    reports.frame=CGRectMake(0,0,187,30);
    detailPage.navigationItem.titleView=reports;
    [self displayReportTab];[self commitConversationTransition];[self readReportTabs];
}
- (void)reportTab:(UISegmentedControl *)control {
    if(!viewingReports || reportIndex==control.selectedSegmentIndex)return;
    reportIndex=control.selectedSegmentIndex==1;
    [self displayReportTab];detailPage.tableView.contentOffset=CGPointZero;
    if(!reportPages[reportIndex] && !busy){reportPending|=1<<reportIndex;[self readReportTabs];}
}
- (void)submitTicket {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(submitTicket) object:nil];
    if(!scratchPending)return;
    if(!token || ![detailPage.title isEqual:OCT(@"旧币",@"Coins")]){scratchPending=NO;return;}
    if(busy || transitioningPage){[self performSelector:@selector(submitTicket) withObject:nil afterDelay:.25];return;}
    scratchPending=NO;
    [self request:@"me.scratch.play" params:[NSDictionary dictionary]];
}
- (void)ticketRevealed {
    detailPage.tableView.canCancelContentTouches=YES;
    detailPage.tableView.delaysContentTouches=YES;
}
- (void)ticketStarted:(UIView *)surface {
    if(!newFoil || scratchLeft<=0 || ![detailPage.title isEqual:OCT(@"旧币",@"Coins")] ||
       surface!=[detailPage.tableView.tableHeaderView viewWithTag:9781])return;
    newFoil=NO;scratchPending=YES;scratchLeft=-1;
    UILabel *reward=(UILabel *)[surface.superview viewWithTag:9782];
    reward.text=@"•••";
    ((UILabel *)[surface.superview viewWithTag:9783]).text=OCT(@"正在揭晓…",@"Revealing…");
    detailPage.pageAction.enabled=NO;
    [self submitTicket];
}
- (BOOL)isLocalToday:(NSDate *)day {
    if(!day)return NO;
    NSCalendar *cal=[NSCalendar currentCalendar];
    NSUInteger units=NSYearCalendarUnit|NSMonthCalendarUnit|NSDayCalendarUnit;
    NSDateComponents *a=[cal components:units fromDate:day], *b=[cal components:units fromDate:[NSDate date]];
    return a.year==b.year && a.month==b.month && a.day==b.day;
}
- (NSString *)todayPrize {
    NSDictionary *ticket=record([meProfile objectForKey:@"lastScratch"]);
    NSTimeInterval time=[[ticket objectForKey:@"time"] doubleValue];
    return time>0 && [self isLocalToday:[NSDate dateWithTimeIntervalSince1970:time]]?plainValue([ticket objectForKey:@"total_reward"]):nil;
}
- (NSString *)scratchRewardFromStatus:(NSDictionary *)state {
    if(![state isKindOfClass:[NSDictionary class]]) return nil;
    NSString *value=firstText(state,@"today_reward total_reward reward coin_reward today_reward_coins");
    if(value) return value;
    NSDictionary *last=record([state objectForKey:@"lastScratch"]) ?:
        record([state objectForKey:@"last_scratch"]);
    if(last){
        value=firstText(last,@"total_reward reward coin_reward");
        if(value) return value;
    }
    id slots=[state objectForKey:@"slots"];
    if([slots isKindOfClass:[NSArray class]] && [slots count]){
        long long total=0; BOOL any=NO;
        for(id slot in slots){
            if([slot respondsToSelector:@selector(longLongValue)]){ total+=number(slot); any=YES; }
        }
        if(any) return [NSString stringWithFormat:@"%lld",total];
    }
    return nil;
}
- (void)openWallet {
    scratchLeft=-1; newFoil=NO;
    [self presentDetailAnimated:NO];
    detailPage.title=OCT(@"旧币",@"Coins");
    detailPage.pageAction=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refreshWallet)] autorelease];
    [self renderWallet];
    [self commitConversationTransition];
    [self fetchScratchState];
}
- (void)fetchScratchState {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fetchScratchState) object:nil];
    if(!token || scratchPending || ![detailPage.title isEqual:OCT(@"旧币",@"Coins")] || scratchLeft!=-1)return;
    if(busy){[self performSelector:@selector(fetchScratchState) withObject:nil afterDelay:.35];return;}
    [self request:@"me.scratch.status" params:[NSDictionary dictionary]];
}
- (void)refreshWallet {
    if(busy || scratchPending)return;
    [self request:@"users.me" params:[NSDictionary dictionary]];
}
- (NSString *)checkinPath {
    return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"checkin-%lld.plist",uid]];
}
- (BOOL)checkedInToday {
    NSDate *date=[[NSDictionary dictionaryWithContentsOfFile:[self checkinPath]] objectForKey:@"date"];
    return [self isLocalToday:date];
}
- (void)walletCheckin:(UISegmentedControl *)control {
    if(!scratchPending && ![self checkedInToday]) [self request:@"me.checkin" params:[NSDictionary dictionary]];
}
- (void)renderWallet {
    showingTitleCatalog=NO;
    showingCardPicker=NO; showingDestinationsList=NO;
    detailPage.title=OCT(@"旧币",@"Coins");
    detailPage.navigationItem.titleView=nil;
    [detailPage setTopStrip:nil];
    [self hideFixedInput];
    UIBarButtonItem *done=ocCloseButton(self,@selector(closeDetail));
    if(!detailPage.returnAction)detailPage.navigationItem.leftBarButtonItem=done;
    [self syncPadReturn];
    UIBarButtonItem *refresh=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refreshWallet)];
    detailPage.pageAction=refresh; [refresh release];
    detailPage.tableView.separatorStyle=UITableViewCellSeparatorStyleSingleLine;
    detailPage.tableView.tableFooterView=nil;
    [detailRows removeAllObjects];
    id balance=[meProfile objectForKey:@"coin_balance"];
    UIView *header=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,156)] autorelease];
    UILabel *caption=label(CGRectMake(13,14,294,22),13);
    caption.text=OCT(@"旧币余额",@"Balance"); caption.textAlignment=UITextAlignmentCenter;
    [header addSubview:caption];
    UILabel *amount=label(CGRectMake(13,35,294,47),34);
    amount.font=[UIFont boldSystemFontOfSize:34]; amount.textAlignment=UITextAlignmentCenter;
    amount.tag=9784; amount.text=balance?[balance description]:@"—"; [header addSubview:amount];
    BOOL checked=[self checkedInToday];
    UISegmentedControl *button=[self profileButton:checked?OCT(@"已签到",@"Checked in"):OCT(@"每日签到",@"Daily check-in")
        tint:[UIColor colorWithWhite:checked?.21:.93 alpha:1]
        text:checked?[UIColor whiteColor]:[UIColor colorWithRed:.22 green:.32 blue:.48 alpha:1] action:@selector(walletCheckin:)];
    header.frame=CGRectMake(0,0,320,355);
    button.tag=9785;button.frame=CGRectMake(13,82,294,42); [header addSubview:button];
    button.enabled=!checked && !scratchPending;
    OCTicket *card=[[[OCTicket alloc] initWithFrame:CGRectMake(8,137,304,204)] autorelease];
    card.tag=9786;card.backgroundColor=[UIColor clearColor]; [header addSubview:card];
    UILabel *title=label(CGRectMake(10,10,284,31),20);
    title.textAlignment=UITextAlignmentCenter; title.textColor=[UIColor colorWithRed:.52 green:.21 blue:.06 alpha:1];
    title.text=OCT(@"旧币刮刮乐",@"Scratch card"); [card addSubview:title];
    UILabel *reward=label(CGRectMake(12,74,280,51),28);
    reward.textAlignment=UITextAlignmentCenter; reward.textColor=title.textColor;
    newFoil=scratchLeft>0;
    NSString *prize=[self todayPrize];
    reward.text=scratchLeft==0?(prize?[NSString stringWithFormat:OCT(@"%@ 旧币",@"%@ coins"),prize]:OCT(@"今日已刮",@"Played today")):@"";
    reward.tag=9782; [card addSubview:reward];
    UILabel *foot=label(CGRectMake(10,168,284,24),14);
    foot.textAlignment=UITextAlignmentCenter; foot.textColor=title.textColor;
    foot.text=scratchLeft==-2?OCT(@"暂时无法获取，点右上角刷新",@"Unavailable. Tap Refresh."):(newFoil?OCT(@"用手指刮开涂层",@"Scratch to reveal"):(scratchLeft==0?OCT(@"今日已刮",@"Played today"):@""));
    foot.tag=9783; [card addSubview:foot];
    detailPage.tableView.scrollEnabled=YES;
    detailPage.tableView.delaysContentTouches=!newFoil;
    detailPage.tableView.canCancelContentTouches=!newFoil;
    if(scratchLeft==-1) {
        UIActivityIndicatorView *wait=[[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray] autorelease];
        wait.center=CGPointMake(152,99);[card addSubview:wait];[wait startAnimating];
    } else if(newFoil) {
        OCSilverFoil *foil=[[[OCSilverFoil alloc] initWithFrame:CGRectMake(12,49,280,100)] autorelease];
        foil.tag=9781; foil.opaque=NO; foil.backgroundColor=[UIColor clearColor]; [foil observeReveal:self]; [card addSubview:foil];
    }
    detailPage.tableView.tableHeaderView=centeredPanel(header);
    NSString *current=field([meProfile objectForKey:@"user"],@"title");

    [self detailRow:OCT(@"旧币明细",@"Coin history") value:OCT(@"收入与支出",@"Income and spending") action:@"svc.coinHistory" identifier:nil];
    [self detailRow:OCT(@"称号管理",@"Titles") value:current?[NSString stringWithFormat:OCT(@"当前佩戴 %@",@"Wearing %@"),current]:OCT(@"查看可用称号",@"View available titles") action:@"titleCatalog" identifier:nil];
    [detailPage.tableView reloadData];
}
- (NSString *)titlesPath {
    return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"titles-%lld.plist",uid]];
}
- (void)loadTitleCatalogCache {
    [titleItems release]; titleItems=[[NSMutableArray alloc] init];
    titleCustomPrice=0; titlePriceValid=NO; titleCatalogLoaded=NO;
    NSDictionary *cache=[NSDictionary dictionaryWithContentsOfFile:[self titlesPath]];
    if(![cache isKindOfClass:[NSDictionary class]]) return;
    NSArray *entries=[cache objectForKey:@"entries"];
    if([entries isKindOfClass:[NSArray class]]) for(id entry in entries) {
        if(![entry isKindOfClass:[NSDictionary class]]) continue;
        if(![titleIDString([entry objectForKey:@"title_id"]) length]) continue;
        [titleItems addObject:entry];
    }
    titleCustomPrice=number([cache objectForKey:@"custom_price"]);
    titleCatalogLoaded=YES;
}
- (NSArray *)titleEntriesFromCatalogResult:(NSDictionary *)result {
    NSMutableArray *owned=[NSMutableArray array], *catalog=[NSMutableArray array];
    NSMutableSet *seen=[NSMutableSet set];
    id ownedRaw=[result objectForKey:@"owned"], catalogRaw=[result objectForKey:@"catalog"];
    id legacyRaw=[result objectForKey:@"titles"] ?: [result objectForKey:@"items"];
    BOOL split=[ownedRaw isKindOfClass:[NSArray class]] || [catalogRaw isKindOfClass:[NSArray class]];
    if(split) {
        if([ownedRaw isKindOfClass:[NSArray class]]) for(id raw in ownedRaw) {
            NSDictionary *rec=normalizedTitleRecord(raw,YES);
            if(!rec) continue;
            NSString *tid=[rec objectForKey:@"title_id"];
            if([seen containsObject:tid]) continue;
            [seen addObject:tid]; [owned addObject:rec];
        }
        if([catalogRaw isKindOfClass:[NSArray class]]) for(id raw in catalogRaw) {
            NSDictionary *rec=normalizedTitleRecord(raw,NO);
            if(!rec) continue;
            NSString *tid=[rec objectForKey:@"title_id"];
            if([seen containsObject:tid]) continue;
            [seen addObject:tid];
            if([[rec objectForKey:@"owned"] boolValue]) [owned addObject:rec];
            else [catalog addObject:rec];
        }
    } else {
        NSArray *list=legacyRaw;
        if(![list isKindOfClass:[NSArray class]] && [ownedRaw isKindOfClass:[NSArray class]]) list=ownedRaw;
        if([list isKindOfClass:[NSArray class]]) for(id raw in list) {
            NSDictionary *rec=normalizedTitleRecord(raw,NO);
            if(!rec) continue;
            NSString *tid=[rec objectForKey:@"title_id"];
            if([seen containsObject:tid]) continue;
            [seen addObject:tid];
            if([[rec objectForKey:@"owned"] boolValue]) [owned addObject:rec];
            else [catalog addObject:rec];
        }
    }
    [owned addObjectsFromArray:catalog];
    return owned;
}
- (void)saveTitleCatalogCache {
    NSDictionary *cache=[NSDictionary dictionaryWithObjectsAndKeys:
        titleItems ?: [NSArray array],@"entries",[NSNumber numberWithLongLong:titleCustomPrice],@"custom_price",nil];
    saveCache(cache,[self titlesPath]);
}
- (void)refreshTitleCatalog {
    if(busy || !showingTitleCatalog) return;
    [self request:@"titles.catalog" params:[NSDictionary dictionary]];
}
- (void)renderTitleCatalog {
    if(!detailNavigation || !showingTitleCatalog) return;
    [self leavePositionedDetail];
    showingCardPicker=NO; showingDestinationsList=NO;
    detailPage.title=OCT(@"称号管理",@"Titles");
    detailPage.navigationItem.titleView=nil;
    [detailPage setTopStrip:nil];
    [self hideFixedInput];
    UIBarButtonItem *refresh=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refreshTitleCatalog)];
    detailPage.pageAction=refresh; [refresh release];
    detailPage.tableView.separatorStyle=UITableViewCellSeparatorStyleNone;
    detailPage.tableView.tableHeaderView=nil;
    detailPage.tableView.tableFooterView=nil;
    [detailRows removeAllObjects];
    if(!profileSectionStarts) profileSectionStarts=[[NSMutableArray alloc] init];
    [profileSectionStarts removeAllObjects];
    NSMutableArray *owned=[NSMutableArray array], *catalog=[NSMutableArray array];
    for(NSDictionary *entry in titleItems) {
        if(![entry isKindOfClass:[NSDictionary class]]) continue;
        if([[entry objectForKey:@"owned"] boolValue]) [owned addObject:entry];
        else [catalog addObject:entry];
    }
    [self profileBlock];
    if(![owned count]) [self detailRow:(titleCatalogLoaded?OCT(@"暂未拥有称号",@"No titles yet"):(titleLoadFailed?OCT(@"加载失败，点右上角刷新重试",@"Could not load. Tap Refresh."):OCT(@"正在加载称号…",@"Loading titles…"))) value:nil action:nil identifier:nil];
    for(NSDictionary *entry in owned) {
        long long price=number([entry objectForKey:@"price"]);
        BOOL equipped=[[entry objectForKey:@"equipped"] boolValue];
        BOOL custom=[[entry objectForKey:@"custom"] boolValue];
        NSString *statusText=equipped?OCT(@"当前佩戴",@"Active"):(custom?OCT(@"已拥有 · 自定义",@"Owned · Custom"):(price>0?[NSString stringWithFormat:OCT(@"已拥有 · %lld 旧币",@"Owned · %lld coins"),price]:OCT(@"已拥有",@"Owned")));
        [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            field(entry,@"title") ?: OCT(@"称号",@"Title"),@"title",statusText,@"preview",@"titleEntry",@"action",
            [entry objectForKey:@"title_id"],@"title_id",field(entry,@"color") ?: @"#4A90E2",@"color",
            [NSNumber numberWithBool:YES],@"owned",[NSNumber numberWithBool:equipped],@"equipped",
            [NSNumber numberWithBool:custom],@"custom",[NSNumber numberWithLongLong:price],@"price",nil]];
    }
    [self profileBlock];
    if(![catalog count]) [self detailRow:(titleCatalogLoaded?OCT(@"称号商城暂无称号",@"No titles for sale"):(titleLoadFailed?OCT(@"加载失败，点右上角刷新重试",@"Could not load. Tap Refresh."):OCT(@"正在加载称号商城…",@"Loading store…"))) value:nil action:nil identifier:nil];
    id balanceValue=[meProfile objectForKey:@"coin_balance"];
    BOOL hasBalance=balanceValue && [balanceValue respondsToSelector:@selector(longLongValue)];
    long long balance=number(balanceValue);
    for(NSDictionary *entry in catalog) {
        long long price=number([entry objectForKey:@"price"]);
        BOOL canUnlock=!hasBalance || price<=0 || balance>=price;
        NSString *statusText=canUnlock?(price>0?[NSString stringWithFormat:OCT(@"未拥有 · %lld 旧币",@"Locked · %lld coins"),price]:OCT(@"未拥有",@"Locked")):[NSString stringWithFormat:OCT(@"余额不足 · %lld 旧币",@"Need %lld coins"),price];
        [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            field(entry,@"title") ?: OCT(@"称号",@"Title"),@"title",statusText,@"preview",@"titleEntry",@"action",
            [entry objectForKey:@"title_id"],@"title_id",field(entry,@"color") ?: @"#4A90E2",@"color",
            [NSNumber numberWithBool:NO],@"owned",[NSNumber numberWithBool:NO],@"equipped",
            [NSNumber numberWithBool:NO],@"custom",[NSNumber numberWithLongLong:price],@"price",
            [NSNumber numberWithBool:canUnlock],@"canUnlock",nil]];
    }
    if(titleCustomPrice>0) {
        UIView *footer=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,68)] autorelease];
        UISegmentedControl *create=[self whiteProfileButton:[NSString stringWithFormat:OCT(@"创建自定义称号 · %lld 旧币",@"Custom title · %lld coins"),titleCustomPrice] action:@selector(openCustomTitleForm)];
        create.frame=CGRectMake(13,13,294,42);
        create.enabled=titlePriceValid;
        [footer addSubview:create];
        detailPage.tableView.tableFooterView=centeredPanel(footer);
    }
    [detailPage.tableView reloadData];
}
- (void)returnToWallet {
    if(transitioningPage || !showingTitleCatalog) return;
    showingTitleCatalog=NO;
    [self popDetailChild];
}
- (void)openTitleCatalog {
    if(!token || busy || !detailNavigation || transitioningPage || showingTitleCatalog) return;
    walletReturnOffset=detailPage.tableView.contentOffset;
    [self prepareDetailChild:OCT(@"称号管理",@"Titles")];detailPage.returnAction=@selector(returnToWallet);
    showingTitleCatalog=YES;
    [self loadTitleCatalogCache];
    [self renderTitleCatalog];
    [self pushDetailChild];
    [self refreshTitleCatalog];
}
- (void)openCustomTitleForm {
    if(busy || !showingTitleCatalog || customTitleAlert) return;
    if(!titlePriceValid || titleCustomPrice<=0){
        [self refreshTitleCatalog];
        [self notify:OCT(@"报价尚未确认",@"Price not confirmed")
               message:OCT(@"请等待称号目录刷新后再创建。",@"Wait for the title catalog to refresh, then try again.")];
        return;
    }
    UIAlertView *alert=[[UIAlertView alloc] initWithTitle:OCT(@"创建自定义称号",@"Create a title")
        message:@"\n\n\n\n\n" delegate:self
        cancelButtonTitle:OCT(@"取消",@"Cancel")
        otherButtonTitles:OCT(@"确定",@"Confirm"),nil];
    alert.tag=880;
    customTitleAlert=[alert retain];
    customTitleInput=[input(CGRectZero,OCT(@"输入称号名称",@"Enter title")) retain];
    customTitleInput.returnKeyType=UIReturnKeyDone;
    customTitleInput.delegate=self;
    [alert addSubview:customTitleInput];
    customTitleColors=[[UISegmentedControl alloc] initWithItems:titleColorNames()];
    customTitleColors.segmentedControlStyle=UISegmentedControlStyleBar;
    customTitleColors.selectedSegmentIndex=0;
    [alert addSubview:customTitleColors];
    [alert show];
    [alert release];
}
- (void)clearPendingCustomTitle {
    [pendingTitleName release];pendingTitleName=nil;
    [pendingTitleColor release];pendingTitleColor=nil;
    [pendingTitleToken release];pendingTitleToken=nil;
    pendingTitlePrice=0;pendingTitleUID=0;
}
- (void)presentCustomTitleConfirmation {
    if(![pendingTitleName length] || pendingTitlePrice<=0) return;
    NSString *message=OCEnglish
        ? [NSString stringWithFormat:@"Create \"%@\" for %lld coins?",pendingTitleName,pendingTitlePrice]
        : [NSString stringWithFormat:@"确认花费 %lld 旧币创建称号“%@”吗？",pendingTitlePrice,pendingTitleName];
    UIAlertView *confirm=[[UIAlertView alloc] initWithTitle:OCT(@"确认创建称号",@"Confirm custom title")
        message:message delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel")
        otherButtonTitles:OCT(@"确认创建",@"Create"),nil];
    confirm.tag=881;
    [confirm show]; [confirm release];
}
- (UITableViewCell *)titleCellForTable:(UITableView *)view entry:(NSDictionary *)entry {
    UITableViewCell *cell=[view dequeueReusableCellWithIdentifier:@"titleEntry"];
    UILabel *heading=nil, *value=nil; UISegmentedControl *control=nil;
    if(!cell) {
        cell=detailCell(@"titleEntry");
        cell.selectionStyle=UITableViewCellSelectionStyleNone;
        cell.accessoryType=UITableViewCellAccessoryNone;
        heading=label(CGRectZero,16); heading.tag=301; heading.font=[UIFont boldSystemFontOfSize:16];
        [cell.contentView addSubview:heading];
        value=label(CGRectZero,12); value.tag=302; value.textColor=[UIColor grayColor];
        [cell.contentView addSubview:value];
        control=[self profileButton:@"" tint:[UIColor colorWithWhite:.93 alpha:1] text:[UIColor colorWithRed:.22 green:.32 blue:.48 alpha:1] action:@selector(titleControlChanged:)];
        control.tag=709;
        UILabel *legend=(UILabel *)[control viewWithTag:708];
        legend.font=[UIFont boldSystemFontOfSize:14];
        [cell.contentView addSubview:control];
    } else {
        heading=(UILabel *)[cell.contentView viewWithTag:301];
        value=(UILabel *)[cell.contentView viewWithTag:302];
        control=(UISegmentedControl *)[cell.contentView viewWithTag:709];
    }
    CGFloat width=view.bounds.size.width-20;
    heading.frame=CGRectMake(14,9,MAX(104,width-14-96-8),21);
    heading.text=readableEmoji(field(entry,@"title") ?: OCT(@"称号",@"Title"));
    heading.textColor=titleColorFromHex(field(entry,@"color"),[UIColor blackColor]);
    value.frame=CGRectMake(14,31,MAX(104,width-14-96-8),17);
    value.text=readableEmoji(field(entry,@"preview"));
    BOOL owned=[[entry objectForKey:@"owned"] boolValue];
    BOOL equipped=[[entry objectForKey:@"equipped"] boolValue];
    control.frame=CGRectMake(width-96,13,84,32);
    control.autoresizingMask=UIViewAutoresizingNone;
    UILabel *legend=(UILabel *)[control viewWithTag:708];
    legend.frame=control.bounds;
    legend.text=equipped?OCT(@"卸下",@"Remove"):(owned?OCT(@"佩戴",@"Wear"):OCT(@"解锁",@"Unlock"));
    BOOL canUnlock=![entry objectForKey:@"canUnlock"] || [[entry objectForKey:@"canUnlock"] boolValue];
    if(tabletLayout)[cell setNeedsLayout];
    control.enabled=!busy && (owned || canUnlock);
    return cell;
}
- (void)titleControlChanged:(UISegmentedControl *)control {
    if(!showingTitleCatalog || busy) return;
    CGPoint at=[control convertPoint:CGPointMake(8,8) toView:detailPage.tableView];
    NSDictionary *entry=[self detailEntryAtPath:[detailPage.tableView indexPathForRowAtPoint:at]];
    if(![field(entry,@"action") isEqual:@"titleEntry"]) return;
    NSString *titleID=titleIDString([entry objectForKey:@"title_id"]);
    if(![titleID length]) return;
    BOOL owned=[[entry objectForKey:@"owned"] boolValue];
    if(!owned) {
        if([entry objectForKey:@"canUnlock"] && ![[entry objectForKey:@"canUnlock"] boolValue]) return;
        [pendingTitleID release]; pendingTitleID=[titleID copy];
        long long price=number([entry objectForKey:@"price"]);
        NSString *prompt=price>0?[NSString stringWithFormat:OCT(@"解锁「%@」需要 %lld 旧币？",@"Unlock \"%@\" for %lld coins?"),field(entry,@"title") ?: OCT(@"称号",@"Title"),price]:[NSString stringWithFormat:OCT(@"解锁「%@」？",@"Unlock \"%@\"?"),field(entry,@"title") ?: OCT(@"称号",@"Title")];
        [self confirm:prompt action:OCT(@"解锁",@"Unlock") tag:52];
        return;
    }
    NSString *send=[[entry objectForKey:@"equipped"] boolValue]?@"":titleID;
    [self request:@"titles.equip" params:[NSDictionary dictionaryWithObject:send forKey:@"title_id"]];
}
- (void)renderReportRows:(NSArray *)reports {
    [detailRows removeAllObjects];
    for(NSDictionary *receipt in reports) {
        if(![receipt isKindOfClass:[NSDictionary class]]) continue;
        NSString *type=field(receipt,@"target_type");
        NSString *title=[type isEqual:@"group"]?OCT(@"群聊举报",@"Report group"):([type isEqual:@"user"]?OCT(@"用户举报",@"Report user"):OCT(@"消息举报",@"Report message"));
        NSString *summary=[NSString stringWithFormat:@"%@ · %@%@",field(receipt,@"result") ?: field(receipt,@"status") ?: OCT(@"已提交",@"Submitted"),field(receipt,@"category") ?: OCT(@"举报",@"Report"),
            [receipt objectForKey:@"report_id"]?[NSString stringWithFormat:OCT(@" · 编号 %@",@" · No. %@"),[receipt objectForKey:@"report_id"]]:@""];
        id rid=[receipt objectForKey:@"report_id"] ?: [receipt objectForKey:@"id"];
        [self detailRow:title value:summary action:number(rid)>0?@"svc.receipt":nil identifier:sidNumber(rid)];
    }
    listHint(detailPage.tableView,[detailRows count]?nil:(OCT(@"暂无举报记录",@"No reports")));
    [detailPage.tableView reloadData];
}
- (NSString *)accountListPath { return [cacheRoot stringByAppendingPathComponent:@"accounts.plist"]; }
- (void)rememberAccount {
    NSNumber *account=[NSNumber numberWithLongLong:uid];
    if(saveSessionSlot(token,uid,account)!=errSecSuccess) return;
    NSMutableArray *list=[NSMutableArray arrayWithArray:[NSArray arrayWithContentsOfFile:[self accountListPath]] ?: [NSArray array]];
    if(![list containsObject:account]) { [list addObject:account]; saveCache(list,[self accountListPath]); }
}
- (void)showAccountChoices {
    if(busy || !token || restoringStartup || (detailNavigation && ![detailPage.title isEqual:OCT(@"设置",@"Settings")])) return;
    [self prepareSettingsChild:OCT(@"多账号管理",@"Multiple accounts")];
    [detailRows removeAllObjects];
    UIView *footer=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,64)] autorelease];
    UISegmentedControl *add=[self profileButton:OCT(@"添加账号",@"Add account") tint:[UIColor colorWithWhite:.93 alpha:1] text:[UIColor colorWithRed:.22 green:.32 blue:.48 alpha:1] action:@selector(addLocalAccount)];
    add.frame=CGRectMake(13,10,294,42); [footer addSubview:add]; detailPage.tableView.tableFooterView=centeredPanel(footer);
    NSMutableArray *others=[NSMutableArray array];
    for(NSNumber *account in [NSArray arrayWithContentsOfFile:[self accountListPath]]) {
        if(number(account)==uid || [others count]>=7) continue;
        NSDictionary *profile=[NSDictionary dictionaryWithContentsOfFile:[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"me-%@.plist",account]]];
        NSString *identity=[NSString stringWithFormat:@"UID %@",account];
        [others addObject:account];
        [self detailRow:field([profile objectForKey:@"user"],@"nickname") ?: identity value:identity
            action:@"switchAccount" identifier:[NSNumber numberWithUnsignedInteger:[others count]]];
    }
    [accountChoices release]; accountChoices=[others copy];
    [detailPage.tableView reloadData];
    [self pushDetailChild];
}
- (void)addLocalAccount { [self selectAccountChoice:0]; }
- (void)selectAccountChoice:(NSInteger)index {
    if(busy || restoringStartup || !token || chat || index<0 || index>(NSInteger)[accountChoices count]) return;
    long long accountUID=0;
    NSString *key=index?[restoreSessionSlot(&accountUID,[accountChoices objectAtIndex:index-1],NULL) retain]:nil;
    if(index && !key) { [self notify:OCT(@"该账号需要重新登录",@"Sign in to this account again") message:nil]; return; }
    if(!index) {
        [previousAccountToken release]; previousAccountToken=[token copy];
        previousAccountUID=uid;
        previousAccountUnsaved=sessionUnsaved;
    } else if(saveSession(key,accountUID)!=errSecSuccess) {
        [key release]; [self notify:OCT(@"无法切换账号",@"Cannot switch account") message:nil]; return;
    }
    // Only leave the account page after the selected session was validated and saved.
    if(detailNavigation) [self dismissDetailAnimated:NO];
    suspendingAccount=YES;
    [self back];
    suspendingAccount=NO;
    if(!index) {
        user.text=password.text=@"";
        nav.leftBarButtonItem=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancelAddAccount)] autorelease];
        [self setStatus:OCT(@"添加账号",@"Add account")];
        return;
    }
    saveCode=errSecSuccess;sessionUnsaved=NO;
    token=key; uid=accountUID; historyGeneration++;
    [self restoreSync];
    [self showPage:OCT(@"消息",@"Chats")];
}
- (void)cancelAddAccount {
    if(busy || !previousAccountToken) return;
    [user resignFirstResponder]; [password resignFirstResponder];
    user.text=password.text=@"";
    token=previousAccountToken; previousAccountToken=nil;
    uid=previousAccountUID; previousAccountUID=0;
    sessionUnsaved=previousAccountUnsaved;
    historyGeneration++;
    [self restoreSync];
    section=3;
    tabs.selectedItem=[tabs.items objectAtIndex:3];
    [self showPage:OCT(@"我的",@"Me")];
    [self showAccountChoices];
    if(detailNavigation && [detailPage.title isEqual:OCT(@"多账号管理",@"Multiple accounts")]) {
        UIBarButtonItem *back=[[UIBarButtonItem alloc] initWithTitle:OCT(@"设置",@"Settings") style:UIBarButtonItemStyleBordered target:self action:@selector(returnToSettings)];
        detailPage.navigationItem.leftBarButtonItem=back; [back release];
    }
}
- (void)openSettings {
    if(detailNavigation || !token) return;
    [self presentDetailAnimated:NO];
    [self renderSettings];
    [self commitConversationTransition];
    if(!busy && !serviceRoleChecked) [self request:@"users.me" params:[NSDictionary dictionary]];
}
- (void)renderSettings {
    detailPage.title=OCT(@"设置",@"Settings");
    [detailRows removeAllObjects];
    [self detailRow:OCT(@"账号与安全",@"Account & Security") value:sessionUnsaved?[NSString stringWithFormat:OCT(@"登录未保存 · 钥匙串 %ld",@"Sign-in not saved · Keychain %ld"),(long)saveCode]:nil action:@"svc.security" identifier:nil];
    [self detailRow:OCT(@"消息通知",@"Notifications") value:nil action:@"notificationPage" identifier:nil];
    [self detailRow:@"语言 / Language" value:nil action:@"language" identifier:nil];
    if(number([meProfile objectForKey:@"reviewer"]) || number([[meProfile objectForKey:@"user"] objectForKey:@"reviewer"]))
        [self detailRow:OCT(@"审核工作台",@"Review desk") value:nil action:@"svc.workbench" identifier:nil];
    [self detailRow:OCT(@"通用",@"General") value:nil action:@"general" identifier:nil];
    [self detailRow:OCT(@"多账号管理",@"Multiple accounts") value:nil action:@"settingsAccounts" identifier:nil];
    UIView *footer=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,76)] autorelease];
    UISegmentedControl *logout=[self profileButton:OCT(@"退出登录",@"Sign out") tint:[UIColor colorWithRed:.75 green:.14 blue:.18 alpha:1]
        text:[UIColor whiteColor] action:@selector(confirmSettingsLogout)];
    logout.frame=CGRectMake(13,18,294,42);
    [footer addSubview:logout];
    detailPage.tableView.tableFooterView=centeredPanel(footer);
    detailPage.navigationItem.leftBarButtonItem=ocCloseButton(self,@selector(closeDetail));
    [detailPage.tableView reloadData];
}
- (void)renderNotifications {
    [detailRows removeAllObjects];
    NSDictionary *policy=[self notificationOptions];
    for(NSString *key in [@"all group direct" componentsSeparatedByString:@" "]) {
        [self profileSetting:[key isEqual:@"all"]?OCT(@"新消息通知",@"Notifications"):([key isEqual:@"group"]?OCT(@"群聊消息",@"Group chats"):OCT(@"私聊消息",@"Direct chats")) key:key identifier:[NSNumber numberWithInt:1] enabled:![policy objectForKey:key] || number([policy objectForKey:key])];
    }
    [detailPage.tableView reloadData];
}
- (void)confirmSettingsLogout {
    [self confirm:OCT(@"确定退出当前账号？",@"Sign out of this account?") action:OCT(@"退出",@"Sign out") tag:3];
}
- (void)returnToSettings {
    if(transitioningPage || (!nativeReturning && detailNavigation.topViewController!=detailPage))return;
    if(![detailParents count]){[self renderSettings];return;}
    [self popDetailChild];
}
- (void)popDetailChild {
    if(![detailParents count] || (!nativeReturning && detailNavigation.topViewController!=detailPage))return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshDetail) object:nil];
    [self stopListMotion:detailPage.tableView];
    NSInteger child=detailPage.momentRoute;
    BOOL returningToMini=miniShareSource && detailPage.returnAction==@selector(backFromDestinations);
    NSArray *parent=[detailParents lastObject];
    [detailPage pauseRows];
    [detailPage release];[detailRows release];
    detailPage=[[parent objectAtIndex:0] retain];detailRows=[[parent objectAtIndex:1] retain];
    [detailAlphabetIndex release];
    detailAlphabetIndex=[parent count]>2?[[parent objectAtIndex:2] retain]:nil;
    [detailParents removeLastObject];
    // Settings/General parent tables must reload after their child page is
    // popped; otherwise a layout pass can leave the parent cells bound to the
    // child's rows or to no rows at all, showing only the logout footer.
    BOOL reloadSettingsParent=[detailPage.title isEqual:OCT(@"设置",@"Settings")] ||
        [detailPage.title isEqual:OCT(@"通用",@"General")];
    [detailPage resumeRows:self reload:reloadSettingsParent];
    // Restore content before popping. Keep the parent's navigation items intact during UIKit's transition.
    if(returningToMini){
        // The service immediately below this picker owns its own navigation
        // item. The restored data page may be several levels further down.
        miniShareSource=nil;
    }else if(child==2 || child==3){
        if(child==3 && displayedMoment)[self restoreCommentBar];
        if(detailPage.feedRevision!=momentsRevision) {
            [self renderMoments:[self currentMoments]];
            [self restoreDetailOffset:child==3?momentAuthorReturnOffset:momentsFeedOffset];
        }
    }else if(child==1){
        [self renderDetail];
    }else if([detailPage.title isEqual:OCT(@"旧币",@"Coins")]){
        [self renderWallet];[self restoreDetailOffset:walletReturnOffset];
    }else{
        if([self profileBlocksActive]){
            NSString *key=detailUser?[NSString stringWithFormat:@"user:%@",detailUser]:[NSString stringWithFormat:@"group:%@",detailGroup];
            [self restorePositionedDetail:key];
        }
    }
    if(!nativeReturning)[detailNavigation popViewControllerAnimated:ocMotion];
    bitmapScanNeeded=YES;[self scheduleMedia];
}
- (void)prepareSettingsChild:(NSString *)title {
    if(!detailNavigation){
        [self presentDetailAnimated:NO];
        detailPage.title=readableEmoji(title);return;
    }
    [self prepareDetailChild:title];
}
- (void)prepareDetailChild:(NSString *)title {
    if(!detailParents)detailParents=[[NSMutableArray alloc] init];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshDetail) object:nil];
    [self stopListMotion:detailPage.tableView];
    [detailParents addObject:[NSArray arrayWithObjects:detailPage,detailRows,detailAlphabetIndex,nil]];
    [detailPage pauseRows];
    [detailPage release];[detailRows release];
    detailPage=[[OldChatDetailPage alloc] init];detailRows=[[NSMutableArray alloc] init];
    detailPage.tableView.dataSource=self;detailPage.tableView.delegate=self;
    detailPage.title=readableEmoji(title);
    detailPage.returnAction=@selector(returnToSettings);
}
- (void)pushDetailChild {
    if([detailParents count] || (groupParent && detailPage!=groupParent)){
        detailPage.navigationItem.leftBarButtonItem=nil;
        [detailNavigation pushViewController:detailPage animated:ocMotion];
    }else [self commitConversationTransition];
}
- (void)navigationController:(UINavigationController *)navController willShowViewController:(UIViewController *)page animated:(BOOL)animated {
#if OC_MODERN_SDK
    // Stage before the page can receive a switch event, including native pops.
    if(tabletLayout && navController==detailNavigation)[self stagePadMasterForPage:page];
#endif
    if(navController!=detailNavigation || page==detailPage || nativeReturning || !detailPage.returnAction)return;
    // Never consume a service push, modal picker or editor dismissal as a data-page pop.
    id parent=(detailPage.returnAction==@selector(backToGroupDetail) && groupParent)?groupParent:([detailParents count]?[[detailParents lastObject] objectAtIndex:0]:nil);
    if(detailPage.momentRoute==4 && noticeSource)parent=noticeSource;
    if(miniShareSource && detailPage.returnAction==@selector(backFromDestinations))parent=miniShareSource;
    if(parent!=page)return;
    SEL action=detailPage.returnAction;
    nativeReturning=YES;
    @try { [self performSelector:action]; }
    @finally { nativeReturning=NO; }
}
- (void)navigationController:(UINavigationController *)navController didShowViewController:(UIViewController *)page animated:(BOOL)animated {
    if(navController==detailNavigation){
#if OC_MODERN_SDK
        if(tabletLayout && padShade){
            [self layoutPadOverlay];
            [self recordPadGeometry];
        }
#endif
        bitmapScanNeeded=YES;[self scheduleMedia];
    }
}
- (void)searchContacts { if(addMode) [self findFriend]; else { [self filterContacts:queryField]; [queryField resignFirstResponder]; } }
- (NSString *)friendNoticePath {
    return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"friend-notice-%lld.plist",uid]];
}
- (void)invalidateSenderPresentation {
    ++presentationEpoch;
    [noticeCache removeAllObjects];[cardCache removeAllObjects];
}
- (void)rememberPeople:(NSArray *)people {
    BOOL changed=NO;
    for(id person in people) {
        if(![person isKindOfClass:[NSDictionary class]]) continue;
        id who=[person objectForKey:@"user_id"] ?: [person objectForKey:@"uid"];
        if(number(who)<=0) continue;
        NSString *key=[who description];
        NSDictionary *previous=[profiles objectForKey:key];
        long long version=number([person objectForKey:@"profile_ver"]);
        if(previous && version<number([previous objectForKey:@"profile_ver"])) continue;
        if(previous && [previous isEqual:person])continue;
        NSMutableDictionary *merged=[NSMutableDictionary dictionaryWithDictionary:previous ?: [NSDictionary dictionary]];
        [merged addEntriesFromDictionary:plistValue(person)];
        if([person objectForKey:@"avatar_media_id"]){
            if(!number([person objectForKey:@"avatar_media_id"]))[merged removeObjectForKey:@"avatar_media_id"];
            if(!field(person,@"avatar_url"))[merged removeObjectForKey:@"avatar_url"];
        }
        if(previous && [merged isEqual:previous])continue;
        [profiles setObject:merged forKey:key];
        changed=YES;
        if(version>0) [known setObject:[NSNumber numberWithLongLong:version] forKey:key];
    }
    if(changed)[self invalidateSenderPresentation];
}
- (NSString *)detailPath:(NSString *)kind identifier:(NSNumber *)identifier {
    return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"detail-%lld-%@-%@.plist",uid,kind,identifier]];
}
- (void)indexContacts {
    if(contactByPeer)return;
    contactByPeer=[[NSMutableDictionary alloc] initWithCapacity:[contactRows count]];
    contactByChat=[[NSMutableDictionary alloc] initWithCapacity:[contactRows count]];
    for(NSDictionary *c in contactRows) {
        NSNumber *peer=sidNumber([c objectForKey:@"peer_user_id"]),*cid=sidNumber([c objectForKey:@"chat_id"]);
        if(number(peer)>0)[contactByPeer setObject:c forKey:peer];
        if(number(cid)>0)[contactByChat setObject:c forKey:cid];
    }
}
- (NSDictionary *)contactForUser:(NSNumber *)who {
    if(!contactsLoaded && ![contactRows count] && !contactByPeer) {
        NSArray *saved=[NSArray arrayWithContentsOfFile:[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"page-%lld-1.plist",uid]]];
        if(saved)[contactRows setArray:saved];
    }
    [self indexContacts];
    return who?[contactByPeer objectForKey:sidNumber(who)]:nil;
}
- (NSString *)displayDialog:(NSDictionary *)entry {
    NSString *name=field(entry,@"title") ?: field(entry,@"name");
    if(number([entry objectForKey:@"type"])==2)return groupName(entry);
    [self indexContacts];
    NSNumber *peer=sidNumber([entry objectForKey:@"peer_user_id"]);
    NSDictionary *c=number(peer)>0?[contactByPeer objectForKey:peer]:[contactByChat objectForKey:sidNumber([entry objectForKey:@"chat_id"])];
    return field(c,@"remark") ?: field(c,@"title") ?: name;
}
- (void)refreshDialogTitles {
    if(!chat && section==0 && !searching) [table reloadData];
#if OC_MODERN_SDK
    if(padList && padSection==0)[padList reloadData];
    if(padList && padSection==1 && !contactsShowGroups)[self filterPadContacts];
#endif
    if(chat && !quoteContext) {
        NSString *name=[self displayDialog:activeDialog];
        if(!name || [pageTitle isEqual:name])return;
        NSString *copy=[name copy];[pageTitle release];pageTitle=copy;
        nav.title=pageTitle;[chatTitleControl setTitle:pageTitle forState:UIControlStateNormal];
    }
}
- (void)detailRow:(NSString *)title value:(NSString *)value action:(NSString *)action identifier:(NSNumber *)identifier {
    [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:title,@"title",value ?: @"",@"preview",action ?: @"",@"action",identifier ?: [NSNumber numberWithInt:0],@"id",nil]];
}
- (void)closeDetail {
    if(!detailNavigation)return;
    if(detailOverlay && tabletLayout && !detailPage.returnAction && !showingMoments && !showingTitleCatalog){
        if(conversationTransition || transitioningPage)[self finishConversationTransition];
        if(transitioningPage)transitioningPage=NO;
        if(detailNavigation)[self slideDetailOut];
        return;
    }
    if(transitioningPage)return;
    if(detailOverlay && !detailPage.returnAction && !showingMoments && !showingTitleCatalog){ [self slideDetailOut];return; }
    if(showingTitleCatalog) { [self returnToWallet]; return; }
    if(showingMoments) { [self closeMoments]; return; }
    [self dismissDetailAnimated:ocMotion];
}
- (void)dismissDetailAnimated:(BOOL)animated {
    if(!detailNavigation) return;
    if(inboxOpen){inboxOpen=NO;noticeDue=[NSDate timeIntervalSinceReferenceDate]+15;}
    miniShareSource=nil;
    slidingOut=NO;feedDirty=feedInitial=feedRequested=feedToTop=NO;
    [noticeSnapshot release];noticeSnapshot=nil;noticeSource=nil;
    [exportTicket release];exportTicket=nil;
    packetAmount=packetCount=packetTitle=nil;
    [claimPacketID release]; claimPacketID=nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fetchScratchState) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(submitTicket) object:nil];
    newFoil=scratchPending=NO;
    detailNavigation.delegate=nil;
    [self stopListMotion:detailPage.tableView];
    [detailPage pauseRows];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshDetail) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fillMemberPage) object:nil];
    if(editingStickers)[self showPlazaFavorites:nil];
    viewingReports=NO;reportPending=0;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(readReportTabs) object:nil];
    showingForwardRecord=NO;
    showingCardPicker=cardGroupsMode=NO;
    [cardSearchField release]; cardSearchField=nil;
    [cardSearchStrip release]; cardSearchStrip=nil;
    [cardUserChoices release]; cardUserChoices=nil;
    [cardGroupChoices release]; cardGroupChoices=nil;
    [detailImageScope release]; detailImageScope=nil;
#if OC_MODERN_SDK
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcilePadPage:) object:detailNavigation];
    [padShade removeFromSuperview];[padShade release];padShade=nil;padSheet=nil;
#endif
    if(detailOverlay) [detailNavigation.view removeFromSuperview];
    else [photoPresenter dismissModalViewControllerAnimated:(animated && ocMotion)];
    detailOverlay=NO;
    [detailNavigation autorelease]; detailNavigation=nil;
    [padDetailKey release]; padDetailKey=nil;
#if OC_MODERN_SDK
    if(tabletLayout){
        if(!chat && ![self splitPad]){[self layoutPadColumns];[self layout:NO];}
        [self syncPadButtons];
    }
#endif
    [detailPage release]; detailPage=nil;
    [detailUser release]; detailUser=nil;
    [detailGroup release]; detailGroup=nil;
    [detailOriginGroup release]; detailOriginGroup=nil;
    [remarkField release]; remarkField=nil;
    [memberSearch release]; memberSearch=nil;
    [memberSearchStrip release]; memberSearchStrip=nil;
    [memberPage release]; memberPage=nil;
    [memberPageGroup release]; memberPageGroup=nil; memberRowsVersion=-1;
    [detailAlphabetIndex release]; detailAlphabetIndex=nil;
    [destinationChoices release]; destinationChoices=nil;
    [destinationSearchField release]; destinationSearchField=nil;
    [destinationSearchStrip release]; destinationSearchStrip=nil;
    showingDestinationsList=NO;
    [formOperation release]; formOperation=nil;
    [formParams release]; formParams=nil;
    formFromOutside=NO;
    [self releaseDraft];
    fixedInputBar=nil;
    [self resetSearchFilter];
    [self resetAdminPicker];
    [detailParents release];detailParents=nil;[groupParent release];groupParent=nil;[groupParentRows release];groupParentRows=nil;
    [searchParent release];searchParent=nil;[parentSearchRows release];parentSearchRows=nil;
    [recentTerms release];recentTerms=nil;
    [messageSearchInput release]; messageSearchInput=nil;
    [messageSearchBar release]; messageSearchBar=nil;
    [momentVisibility release]; momentVisibility=nil;
    showingTitleCatalog=NO; titleCatalogLoaded=NO; titleLoadFailed=NO;
    [titleItems release]; titleItems=nil;
    [pendingTitleID release]; pendingTitleID=nil; formColorControl=nil;

    [momentComment release]; momentComment=nil;
    [momentCommentBar release]; momentCommentBar=nil;
    [searchParams release]; searchParams=nil;
    [searchMatches release]; searchMatches=nil;
    [searchCursor release]; searchCursor=nil;
    showingSearch=searchLoading=NO;
    
    [forwardBundleRows release]; forwardBundleRows=nil;
    [memberList release]; memberList=nil;
    [momentUser release]; momentUser=nil;
    [displayedMoment release]; displayedMoment=nil;
    showingMoments=NO;
    momentsFromProfile=NO; momentAuthorDetail=NO;
    // Reuse the last decoded feed on re-entry. Invalidate on account change or memory pressure.
    [momentParentUser release]; momentParentUser=nil;
    [momentParentOriginGroup release]; momentParentOriginGroup=nil;
    [momentStack release]; momentStack=nil;
    [detailRows release]; detailRows=nil;
    [profileShareCard release]; profileShareCard=nil;
    [profileSectionStarts release]; profileSectionStarts=nil;
    [detailPositions release]; detailPositions=nil;
    [positionedDetailKey release]; positionedDetailKey=nil;
    [detailClearChat release]; detailClearChat=nil;
}
- (void)presentDetail {
    if(detailNavigation)return;
    // Independent phone pickers remain modal. A tablet always presents in place.
    BOOL inPane=tabletLayout && token;
    [self presentDetailAnimated:!inPane];
    // On iPad the caller commits after installing the picker contents.
}
- (void)presentProfileRoot {
    BOOL opening=detailNavigation==nil;
    if(opening)[self presentDetailAnimated:NO];
    [self renderDetail];
    if(opening)[self commitConversationTransition];
}
- (void)presentDetailAnimated:(BOOL)animated {
    [self presentDetailAnimated:animated root:nil];
}
- (void)presentDetailAnimated:(BOOL)animated root:(UIViewController *)root {
    if(detailNavigation) return;
    [self dismissComposerKeyboard];
    [queryField resignFirstResponder];
    ++detailGeneration;
    detailRows=[[NSMutableArray alloc] init];
    detailPage=[[OldChatDetailPage alloc] init];
    detailPage.tableView.delegate=self;
    detailPage.tableView.dataSource=self;
    UIBarButtonItem *done=ocCloseButton(self,@selector(closeDetail));
    if(!detailPage.returnAction)detailPage.navigationItem.leftBarButtonItem=done;
    detailNavigation=[[OCNavigation alloc] initWithRootViewController:root ?: detailPage];
    detailNavigation.delegate=self;
    detailNavigation.navigationBar.tintColor=bar.tintColor;
    detailOverlay=!animated;
#if OC_MODERN_SDK
    // A placeholder pane is kept at the right-column geometry even in compact
    // portrait. Re-layout before mounting a detail overlay so a single-column
    // overlay still covers the whole screen rather than only the old right
    // column.
    if(detailOverlay && tabletLayout)[self layoutPadColumns];
#endif
    if(detailOverlay) {
        // Choose the live viewport before attaching the destination. The
        // navigation controller itself has no window at this point.
        if(!transitioningPage)[self beginConversationTransition:YES];
        UIView *page=detailNavigation.view;
#if OC_MODERN_SDK
        if(tabletLayout){
            padShade=[[UIView alloc] initWithFrame:padStage.bounds];
            page.backgroundColor=screen.backgroundColor;
            padSheet=[[[UIView alloc] initWithFrame:padShade.bounds] autorelease];
            padSheet.autoresizingMask=UIViewAutoresizingNone;padSheet.clipsToBounds=YES;
            [padShade addSubview:padSheet];
            page.autoresizingMask=UIViewAutoresizingNone;
            page.frame=padSheet.bounds;
            [padSheet addSubview:page];
            [self layoutPadOverlay];
        }else
#endif
        {
            page.frame=screen.bounds;
            page.backgroundColor=[UIColor groupTableViewBackgroundColor];
            [screen addSubview:page];
        }
    } else {
#if OC_MODERN_SDK
        if(tabletLayout)detailNavigation.modalPresentationStyle=UIModalPresentationFormSheet;
#endif
        [photoPresenter presentModalViewController:detailNavigation animated:ocMotion];
    }
}
- (UISegmentedControl *)profileButton:(NSString *)title tint:(UIColor *)tint text:(UIColor *)ink action:(SEL)selector {
    UISegmentedControl *action=[[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObject:@" "]] autorelease];
    action.segmentedControlStyle=UISegmentedControlStyleBar;
    action.tintColor=tint;
    action.momentary=YES;
    action.frame=CGRectMake(13,0,294,42);
    action.autoresizingMask=UIViewAutoresizingFlexibleWidth;
    UILabel *legend=label(action.bounds,17);
    legend.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    legend.font=[UIFont boldSystemFontOfSize:17];
    legend.textAlignment=UITextAlignmentCenter;
    legend.tag=708; legend.textColor=ink; legend.text=title;
    legend.userInteractionEnabled=NO; [action addSubview:legend];
    [action addTarget:self action:selector forControlEvents:UIControlEventValueChanged];
    return action;
}
- (UISegmentedControl *)profileFooterButton:(NSString *)title tag:(NSInteger)tag red:(BOOL)red {
    UIColor *tint=red?[UIColor colorWithRed:.75 green:.14 blue:.18 alpha:1]:[UIColor colorWithWhite:.21 alpha:1];
    UISegmentedControl *control=[self profileButton:title tint:tint text:[UIColor whiteColor] action:@selector(confirmDestructiveFooter:)];
    control.tag=tag;
    return control;
}
- (void)addDestructiveFooter:(NSString *)title tag:(NSInteger)tag {
    [self setProfileFooterReport:NO destructive:title tag:tag];
}
- (void)setProfileFooterReport:(BOOL)report destructive:(NSString *)title tag:(NSInteger)tag {
    BOOL clearChat=detailClearChat && !showingMoments && [self profileBlocksActive];
    NSUInteger count=(report?1:0)+([title length]?1:0)+(clearChat?1:0);
    if(!count) { detailPage.tableView.tableFooterView=nil; return; }
    CGFloat y=7;
    UIView *footer=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,12+count*51)] autorelease];
    if(clearChat) {
        UISegmentedControl *clear=[self profileFooterButton:OCT(@"删除聊天记录",@"Clear history") tag:6 red:NO];
        CGRect frame=clear.frame; frame.origin.y=y; clear.frame=frame;
        [footer addSubview:clear]; y+=51;
    }
    if(report) {
        UISegmentedControl *button=[self profileFooterButton:OCT(@"举报",@"Report") tag:5 red:NO];
        CGRect frame=button.frame; frame.origin.y=y; button.frame=frame;
        [footer addSubview:button]; y+=51;
    }
    if([title length]) {
        UISegmentedControl *button=[self profileFooterButton:title tag:tag red:YES];
        CGRect frame=button.frame; frame.origin.y=y; button.frame=frame;
        [footer addSubview:button];
    }
    detailPage.tableView.tableFooterView=centeredPanel(footer);
}
- (void)confirmDestructiveFooter:(UISegmentedControl *)sender {
    if(busy) return;
    if(sender.tag==6 && detailClearChat) {
        [self confirmClearProfileChat];
        return;
    }
    if(sender.tag==5) {
        if(detailUser) [self openReport:detailUser type:@"user"];
        else if(detailGroup) [self openReport:detailGroup type:@"group"];
        return;
    }
    NSString *title=nil,*message=nil,*verb=OCT(@"删除",@"Delete");
    NSInteger confirmTag=0;
    if(sender.tag==1 && detailGroup) { confirmTag=26; title=OCT(@"解散群聊",@"Disband group"); verb=OCT(@"解散",@"Disband"); message=OCT(@"解散后所有成员都会退出该群。",@"All members will leave this group."); }
    else if(sender.tag==2 && detailUser) { confirmTag=22; title=OCT(@"删除好友",@"Remove friend"); message=OCT(@"确定解除好友关系？",@"Remove this friend?"); }
    else if(sender.tag==3 && displayedMoment) { confirmTag=23; title=OCT(@"删除动态",@"Delete post"); }
    else if(sender.tag==4 && detailGroup) { confirmTag=27; title=OCT(@"退出群聊",@"Leave group"); verb=OCT(@"退出",@"Leave"); message=OCT(@"确定退出这个群聊？",@"Leave this group?"); }
    if(!confirmTag) return;
    UIAlertView *alert=[[UIAlertView alloc] initWithTitle:title message:message delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:verb,nil];
    alert.tag=confirmTag; [alert show]; [alert release];
}
- (void)profileBlock {
    [profileSectionStarts addObject:[NSNumber numberWithUnsignedInteger:[detailRows count]]];
}
- (void)profilePortrait:(NSString *)name subtitle:(NSString *)subtitle avatar:(long long)avatar cover:(long long)cover {
    [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:name ?: OCT(@"用户",@"User"),@"title",subtitle ?: @"",@"preview",@"profilePortrait",@"action",
        [NSNumber numberWithLongLong:avatar],@"avatar",[NSNumber numberWithLongLong:cover],@"cover",nil]];
}
- (void)profileSetting:(NSString *)title key:(NSString *)key identifier:(NSNumber *)identifier enabled:(BOOL)enabled {
    [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:title,@"title",@"",@"preview",@"profileSwitch",@"action",key,@"setting",
        identifier,@"id",[NSNumber numberWithBool:enabled],@"enabled",nil]];
}
- (NSDictionary *)personOptions:(NSNumber *)identifier {
    if(personVisibilityUID!=uid || !personVisibility) {
        [personVisibility release];
        NSDictionary *saved=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"person-visibility" identifier:[NSNumber numberWithInt:0]]];
        personVisibility=[[NSMutableDictionary alloc] initWithDictionary:saved ?: [NSDictionary dictionary]];
        personVisibilityUID=uid;
    }
    return identifier?[personVisibility objectForKey:[identifier description]]:nil;
}
- (BOOL)profileBlocksActive {
    NSString *title=detailPage.title;
    return [profileSectionStarts count]>0 && ([title isEqual:OCT(@"群资料",@"Group info")] || [title isEqual:OCT(@"用户资料",@"Profile")] || [title isEqual:OCT(@"我的资料",@"My profile")] || showingTitleCatalog);
}
- (void)saveDetailPosition {
    if(!positionedDetailKey) return;
    if(!detailPositions) detailPositions=[[NSMutableDictionary alloc] init];
    [detailPositions setObject:[NSNumber numberWithFloat:detailPage.tableView.contentOffset.y] forKey:positionedDetailKey];
}
- (void)leavePositionedDetail {
    [self saveDetailPosition];
    [positionedDetailKey release]; positionedDetailKey=nil;
}
- (void)restorePositionedDetail:(NSString *)key {
    [positionedDetailKey release]; positionedDetailKey=[key copy];
    NSNumber *offset=key?[detailPositions objectForKey:key]:nil;
    if([offset floatValue]>0) [self restoreDetailOffset:CGPointMake(0,[offset floatValue])];
    else if(detailPage.tableView.contentOffset.y!=0) detailPage.tableView.contentOffset=CGPointZero;
}
- (void)renderDetail {
    if(!detailNavigation || showingSearch || showingMoments || showingDestinationsList || [detailPage.title isEqual:OCT(@"群成员",@"Members")]) return;
    showingTitleCatalog=NO;
    [self leavePositionedDetail];
    [detailPage directoryStyle:NO];
    NSString *positionKey=detailUser?[NSString stringWithFormat:@"user:%@",detailUser]:(detailGroup?[NSString stringWithFormat:@"group:%@",detailGroup]:nil);
    detailPage.navigationItem.titleView=nil;
    showingCardPicker=NO; showingDestinationsList=NO;
    [detailPage setTopStrip:nil];
    [self hideFixedInput];
    UITableView *list=detailPage.tableView;
    list.tableHeaderView=nil;
    list.tableFooterView=nil;
    list.separatorStyle=UITableViewCellSeparatorStyleNone;
    if(detailPage.pageAction.action!=@selector(refreshDetailPage)){
        UIBarButtonItem *refresh=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refreshDetailPage)];
        detailPage.pageAction=refresh;[refresh release];
    }
    [detailRows removeAllObjects];
    if(!profileSectionStarts) profileSectionStarts=[[NSMutableArray alloc] init];
    [profileSectionStarts removeAllObjects];
    [detailClearChat release]; detailClearChat=nil;
    UIBarButtonItem *done=ocCloseButton(self,@selector(closeDetail));
    if(!detailPage.returnAction)detailPage.navigationItem.leftBarButtonItem=done;
    [self syncPadReturn];
    if(detailUser) {
        if(momentAuthorDetail || detailOriginGroup) {
            UIBarButtonItem *backItem=[[UIBarButtonItem alloc] initWithTitle:momentAuthorDetail?OCT(@"朋友圈",@"Moments"):OCT(@"群成员",@"Members") style:UIBarButtonItemStyleBordered target:self action:momentAuthorDetail?@selector(returnToMomentFromAuthor):@selector(backToMembers)];
            if(!detailPage.returnAction)detailPage.navigationItem.leftBarButtonItem=backItem; [backItem release];
        }
        BOOL mine=number(detailUser)==uid;
        NSDictionary *extra=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"user" identifier:detailUser]];
        NSDictionary *person=[profiles objectForKey:[detailUser description]] ?: (mine?[meProfile objectForKey:@"user"]:nil);
        NSDictionary *contact=mine?nil:[self contactForUser:detailUser];
        BOOL pending=[[extra objectForKey:@"request_sent"] boolValue];
        id relationship=[extra objectForKey:@"is_friend"];
        BOOL isFriend=relationship?[relationship boolValue]:(!pending && contact!=nil);
        detailPage.title=mine?OCT(@"我的资料",@"My profile"):OCT(@"用户资料",@"Profile");
        [self profileBlock];
        [self profilePortrait:field(person,@"nickname") ?: field(person,@"username") ?: OCT(@"用户",@"User")
             subtitle:field(person,@"title") avatar:mediaID(person,@"avatar_media_id",@"avatar_url") cover:mediaID(person,@"cover_media_id",@"cover_url")];
        if(mine){
            NSMutableDictionary *portrait=[NSMutableDictionary dictionaryWithDictionary:[detailRows lastObject]];
            [portrait setObject:[NSNumber numberWithBool:YES] forKey:@"ownPortrait"];
            [detailRows replaceObjectAtIndex:[detailRows count]-1 withObject:portrait];
        }
        [self detailRow:OCT(@"用户名",@"Username") value:field(person,@"username") ?: @"—" action:nil identifier:nil];
        [self detailRow:@"UID" value:[detailUser description] action:@"copyProfileUID" identifier:detailUser];
        if(field(person,@"uid_code")) [self detailRow:OCT(@"旧号",@"OldChat ID") value:field(person,@"uid_code") action:nil identifier:nil];
        [self detailRow:OCT(@"个性签名",@"Bio") value:field(person,@"bio") ?: OCT(@"暂无签名",@"No bio yet") action:mine?@"editBio":nil identifier:nil];
        if(isFriend && [[self contactStatus:contact] length]) [self detailRow:OCT(@"在线状态",@"Status") value:[self contactStatus:contact] action:nil identifier:nil];
        if(isFriend) [self detailRow:OCT(@"修改备注",@"Edit note") value:field(contact,@"remark") ?: field(extra,@"remark") action:@"remark" identifier:detailUser];
        if(!mine) {
            [self profileBlock];
            [self detailRow:isFriend?OCT(@"发消息",@"Message"):(pending?OCT(@"好友申请已发送",@"Request sent"):OCT(@"添加好友",@"Add friend"))
                      value:nil action:isFriend?@"messageProfileFriend":(pending?@"pendingProfileFriend":@"addProfileFriend") identifier:detailUser];
        }
        [self profileBlock];
        [self detailRow:OCT(@"推荐给朋友",@"Recommend") value:nil action:@"profileShare" identifier:detailUser];
        [self detailRow:OCT(@"查看朋友圈",@"View moments") value:nil action:@"userMoments" identifier:detailUser];
        [self profileBlock];

        NSNumber *cid=[contact objectForKey:@"chat_id"];
        if(isFriend && ([chat isEqual:cid] || number([activeDialog objectForKey:@"peer_user_id"])==number(detailUser))) {
            if(chat) cid=chat;
            if(chat) [self detailRow:OCT(@"查找聊天消息",@"Search chat") value:nil action:@"searchMessages" identifier:chat];
        }
        if(isFriend && number(cid)>0) [self appendConversationSettings:cid];
        if(!mine && isFriend) {
            NSDictionary *options=[self personOptions:detailUser];
            [self profileSetting:OCT(@"屏蔽朋友圈",@"Hide moments") key:@"hideMoments" identifier:detailUser enabled:number([options objectForKey:@"hideMoments"])!=0];
            [self profileSetting:OCT(@"屏蔽他的群内消息",@"Hide in groups") key:@"hideGroupMessages" identifier:detailUser enabled:number([options objectForKey:@"hideGroupMessages"])!=0];
        }
        if(!mine) [self detailRow:OCT(@"加入黑名单",@"Block") value:nil action:@"svc.blocks.add" identifier:detailUser];

        [self setProfileFooterReport:!mine destructive:isFriend?OCT(@"删除好友",@"Remove friend"):nil tag:2];
    } else {
        NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"group" identifier:detailGroup]];
        NSDictionary *group=[info objectForKey:@"chat"];
        if(!group && [chat isEqual:detailGroup]) group=activeDialog;
        if(!group && [[heldDialog objectForKey:@"chat_id"] isEqual:detailGroup]) group=heldDialog;
        NSDictionary *extension=[group objectForKey:@"ext"];
        if(![extension isKindOfClass:[NSDictionary class]]) extension=nil;
        detailPage.title=OCT(@"群资料",@"Group info");
        NSNumber *role=[self currentGroupRole:info];
        BOOL mine=number(role)==2;
        [self profileBlock];
        long long avatar=mediaID(extension,@"avatar_media_id",@"avatar_url");
        if(avatar<=0) avatar=mediaID(group,@"avatar_media_id",@"avatar_url");
        [self profilePortrait:groupName(group) ?: OCT(@"群聊",@"Groups") subtitle:nil avatar:avatar cover:0];
        if(mine){
            NSMutableDictionary *portrait=[NSMutableDictionary dictionaryWithDictionary:[detailRows lastObject]];
            [portrait setObject:detailGroup forKey:@"editTitle"];[detailRows replaceObjectAtIndex:[detailRows count]-1 withObject:portrait];
        }
        [self detailRow:OCT(@"群号",@"Group ID") value:[detailGroup description] action:@"copyProfileUID" identifier:detailGroup];
        [self detailRow:OCT(@"群公告",@"Announcement") value:field(extension,@"announcement") ?: field(group,@"announcement") ?: OCT(@"暂无公告",@"No announcement") action:mine?@"editAnnouncement":nil identifier:detailGroup];
        NSNumber *count=[group objectForKey:@"member_count"] ?: [activeDialog objectForKey:@"member_count"];
        BOOL ended=number([[self dialogPreference:detailGroup] objectForKey:@"hiddenThrough"])==LLONG_MAX;
        BOOL joined=!ended && ([chat isEqual:detailGroup] || [[heldDialog objectForKey:@"chat_id"] isEqual:detailGroup] || [[info objectForKey:@"my_member"] isKindOfClass:[NSDictionary class]]);
        if(number([info objectForKey:@"dissolved"])) {
            [self detailRow:OCT(@"该群已解散",@"Group disbanded") value:nil action:nil identifier:nil];
            [list reloadData]; [self restorePositionedDetail:positionKey]; return;
        }
        NSString *members=count?[NSString stringWithFormat:OCT(@"%@ 人",@"%@ members"),count]:@"";
        if(joined){
            if([countGroup isEqual:detailGroup] && onlineCount)members=[NSString stringWithFormat:OCT(@"%@%@%@ 人在线",@"%@%@%@ online"),members,[members length]?@" · ":@"",onlineCount];
            if(![countGroup isEqual:detailGroup] || [NSDate timeIntervalSinceReferenceDate]-countChecked>60)
                [self performSelector:@selector(fetchGroupCount:) withObject:detailGroup afterDelay:.35];
        }
        if(joined && (mine || number(role)==1)) members=[OCT(@"点击可管理",@"Tap to manage") stringByAppendingString:[members length]?[NSString stringWithFormat:@" · %@",members]:@""];
        [self detailRow:OCT(@"群成员",@"Members") value:members action:joined?@"members":nil identifier:detailGroup];
        [self profileBlock];
        [self detailRow:OCT(@"分享群聊",@"Share group") value:nil action:@"profileShare" identifier:detailGroup];
        if(joined) [self detailRow:OCT(@"邀请好友入群",@"Invite friends") value:nil action:@"invite" identifier:detailGroup];
        [self profileBlock];
        if(!joined) {
            BOOL pending=[[info objectForKey:@"join_pending"] boolValue];
            [self detailRow:pending?OCT(@"等待入群审核",@"Pending approval"):OCT(@"申请加入群聊",@"Request to join") value:nil action:pending?@"pendingJoinGroup":@"joinGroup" identifier:detailGroup];
            [self setProfileFooterReport:YES destructive:nil tag:0];
            [list reloadData]; [self restorePositionedDetail:positionKey]; return;
        }
        if(![chat isEqual:detailGroup]) [self detailRow:OCT(@"进入群聊",@"Open group") value:nil action:@"enterGroup" identifier:detailGroup];
        [self detailRow:OCT(@"本群昵称",@"Group nickname") value:field([info objectForKey:@"my_member"],@"group_nick") ?: field(activeDialog,@"group_nick") action:@"groupNick" identifier:detailGroup];
        if([chat isEqual:detailGroup]) [self detailRow:OCT(@"查找聊天消息",@"Search chat") value:nil action:@"searchMessages" identifier:detailGroup];
        [self appendConversationSettings:detailGroup];
        if(mine || number(role)==1){
            [self profileBlock];
            for(NSString *key in [@"global_mute join_approval discoverable" componentsSeparatedByString:@" "]){
                id value=[extension objectForKey:key] ?: [group objectForKey:key] ?: [info objectForKey:key];
                [self profileSetting:[key isEqual:@"global_mute"]?OCT(@"全员禁言",@"Mute everyone"):([key isEqual:@"join_approval"]?OCT(@"加群需要审核",@"Require approval"):OCT(@"允许群被发现",@"Discoverable")) key:key identifier:detailGroup enabled:number(value)!=0];
            }
        }

        [self setProfileFooterReport:YES destructive:mine?OCT(@"解散群聊",@"Disband group"):OCT(@"退出群聊",@"Leave group") tag:mine?1:4];
    }
    if(!groupParent && ![detailParents count] && [[detailNavigation.viewControllers objectAtIndex:0] isKindOfClass:[OCServicePage class]]) detailPage.navigationItem.leftBarButtonItem=nil;
    [list reloadData];
    [self restorePositionedDetail:positionKey];
}
- (void)appendConversationSettings:(NSNumber *)cid {
    if([chat isEqual:cid]) [self detailRow:detailGroup?OCT(@"群文件",@"Group files"):OCT(@"会话文件",@"Chat files") value:nil action:@"svc.files" identifier:cid];
    NSDictionary *entry=[chat isEqual:cid]?activeDialog:nil;
    if(!entry) for(NSDictionary *item in [self cachedDialogs]) {
        if(number([item objectForKey:@"chat_id"])==number(cid)) { entry=item; break; }
    }
    if(!entry) entry=[NSDictionary dictionaryWithObject:cid forKey:@"chat_id"];
    BOOL pinned=number([[self dialogPreference:cid] objectForKey:@"pinned"] ?: [entry objectForKey:@"pinned"])!=0;
    [self profileSetting:OCT(@"置顶会话",@"Pin chat") key:@"pinned" identifier:cid enabled:pinned];
    [self profileSetting:OCT(@"消息免打扰",@"Mute alerts") key:@"muted" identifier:cid enabled:[self dialogIsMuted:entry]];
    [detailClearChat release]; detailClearChat=[cid retain];
}
- (void)openUserDetail:(NSNumber *)who {
    long long profileID=number(who);
    if(!token || profileID<=0 || leavingChat) return;
    BOOL memberProfile=detailOriginGroup && [detailPage.title isEqual:OCT(@"群成员",@"Members")] && !showingSearch;
    if(memberProfile){
        if(!detailPage.navigationItem.backBarButtonItem)
            detailPage.navigationItem.backBarButtonItem=[[[UIBarButtonItem alloc] initWithTitle:detailPage.title style:UIBarButtonItemStyleBordered target:nil action:NULL] autorelease];
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fillMemberPage) object:nil];
        [self leavePositionedDetail];[self prepareDetailChild:nil];detailPage.returnAction=@selector(backToMembers);
    }
    [detailGroup release]; detailGroup=nil;
    [detailUser release]; detailUser=[[NSNumber alloc] initWithLongLong:profileID];
    [self presentProfileRoot];
    if(memberProfile)[self pushDetailChild];
    if(![[NSFileManager defaultManager] fileExistsAtPath:[self detailPath:@"user" identifier:detailUser]]) [self refreshDetail];
}
- (void)fetchGroupCount:(NSNumber *)cid {
    if(![detailGroup isEqual:cid] || ![detailPage.title isEqual:OCT(@"群资料",@"Group info")] || detailNavigation.topViewController!=detailPage)return;
    if([countGroup isEqual:cid] && [NSDate timeIntervalSinceReferenceDate]-countChecked<60)return;
    if(busy){[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fetchGroupCount:) object:cid];[self performSelector:@selector(fetchGroupCount:) withObject:cid afterDelay:.45];return;}
    [countGroup release];countGroup=[cid copy];[onlineCount release];onlineCount=nil;
    countChecked=[NSDate timeIntervalSinceReferenceDate];
    startingAutomaticRequest=YES;[self request:@"chat.onlineCount" params:pair(@"chat_id",cid)];startingAutomaticRequest=NO;
}
- (void)refreshDetail {
    if(!detailNavigation) return;
    if(busy) {
        if(passiveRequest) [self performSelector:@selector(refreshDetail) withObject:nil afterDelay:.3];
        return;
    }
    if(detailUser) [self request:@"users.profile" params:[NSDictionary dictionaryWithObject:detailUser forKey:@"user_id"]];
    else if(detailGroup) [self request:@"chats.getInfo" params:[NSDictionary dictionaryWithObject:detailGroup forKey:@"chat_id"]];
}
- (void)openChatDetail {
    if(!chat || !activeDialog || detailNavigation || leavingChat) return;
    id peer=[activeDialog objectForKey:@"peer_user_id"];
    if(number(peer)>0) { [self openUserDetail:peer]; return; }
    if(number([activeDialog objectForKey:@"type"])!=2) return;
    detailGroup=[chat retain];
    [self presentProfileRoot];
    NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"group" identifier:detailGroup]];
    if(!info || ![info objectForKey:@"my_role"] || number([[info objectForKey:@"chat"] objectForKey:@"members_ver"])<number([activeDialog objectForKey:@"members_ver"])) [self refreshDetail];
}
- (void)backToMembers {
    [detailUser release]; detailUser=nil;
    detailGroup=detailOriginGroup; detailOriginGroup=nil;
    [self leavePositionedDetail];
    if([detailParents count]){
        [self popDetailChild];
        // The parent still owns its table, offset and controls. Avoid rebuilding
        // the directory while UIKit is animating the native back item.
        [positionedDetailKey release];
        positionedDetailKey=[[NSString stringWithFormat:@"members:%@",detailGroup] copy];
    }else{
        [self beginLayerTransition:detailNavigation.view entering:NO];[self openMembers];[self commitConversationTransition];
    }
}
- (void)resetSearchFilter {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fetchMoreSearchResults) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fillMemberPage) object:nil];
    [searchSender release];searchSender=nil;[senderCaption release];senderCaption=nil;
    searchDays=0;searchKind=0;
}
- (NSArray *)quickKinds { return [OCT(@"全部消息 群成员 图片与视频 文件 链接 小程序/名片 按日期",@"All Members Media Files Links Apps/Cards Dates") componentsSeparatedByString:@" "]; }
- (void)quickFilter:(NSInteger)kind {
    [memberSearch resignFirstResponder];[messageSearchInput resignFirstResponder];
    [self resetSearchFilter]; searchKind=kind;
    [searchParams release];searchParams=nil;
    [searchMatches release];searchMatches=nil;
    [searchCursor release];searchCursor=nil;
    if(!kind){messageSearchInput.text=@"";[self renderSearch:nil remote:NO];detailPage.tableView.contentOffset=CGPointZero;return;}
    if(kind==1){
        if(!detailGroup){[self quickFilter:0];return;}
        searchParent=detailPage;parentSearchRows=detailRows;
        [searchParent pauseRows];
        detailPage=[[OldChatDetailPage alloc] init];detailRows=[[NSMutableArray alloc] init];
        detailPage.tableView.dataSource=self;detailPage.tableView.delegate=self;
        UINavigationController *picker=[[[OCNavigation alloc] initWithRootViewController:detailPage] autorelease];
        picker.navigationBar.tintColor=bar.tintColor;
        memberSearch.text=@"";memberDisplayLimit=devicePolicy.read.memberPage;
        [self openMembers];[detailNavigation presentModalViewController:picker animated:ocMotion];return;
    }
    if(kind==3){
        searchKind=0;
        [self service:@"files" title:detailGroup?OCT(@"群文件",@"Group files"):OCT(@"会话文件",@"Chat files") data:pair(@"chat_id",chat)];return;
    }
    if(kind==6) {
        UIActionSheet *sheet=[[[UIActionSheet alloc] initWithTitle:OCT(@"按日期查找",@"Find by date") delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") destructiveButtonTitle:nil otherButtonTitles:OCT(@"今天",@"Today"),OCT(@"近 7 天",@"Last 7 days"),OCT(@"近 30 天",@"Last 30 days"),OCT(@"近 90 天",@"Last 90 days"),nil] autorelease];
        sheet.tag=62;[self showDismissibleChatSheet:sheet];return;
    }
    [self startMessageSearch];
}
- (void)finishMemberPicker {
    if(!searchParent)return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fillMemberPage) object:nil];
    [memberSearch resignFirstResponder];
    [detailPage pauseRows];
    [detailNavigation dismissModalViewControllerAnimated:ocMotion];
    [detailRows release];detailRows=parentSearchRows;parentSearchRows=nil;
    [detailPage release];detailPage=searchParent;searchParent=nil;
    [detailPage resumeRows:self reload:YES];
}
- (void)backToGroupDetail {
    if(showingSearch){[self finishMemberPicker];[self quickFilter:0];return;}
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fillMemberPage) object:nil];
    [memberSearch resignFirstResponder];
    if(groupParent){
        [self leavePositionedDetail];
        OldChatDetailPage *outgoing=detailPage;
        [outgoing pauseRows];
        detailPage=groupParent;groupParent=nil;
        [detailRows release];detailRows=groupParentRows;groupParentRows=nil;
        [detailPage resumeRows:self reload:NO];
        [self renderDetail];
        if(!nativeReturning)[detailNavigation popViewControllerAnimated:ocMotion];
        [outgoing release];return;
    }
    UIBarButtonItem *done=ocCloseButton(self,@selector(closeDetail));
    if(!detailPage.returnAction)detailPage.navigationItem.leftBarButtonItem=done;
    detailPage.title=OCT(@"群资料",@"Group info");
    [self renderDetail];
}
- (void)refreshDetailPage {
    if(viewingReports){if(!busy){reportPending|=1<<reportIndex;[self readReportTabs];}return;}
    if(showingMoments) [self refreshMomentsFromTitle];
    else if([detailPage.title isEqual:OCT(@"群成员",@"Members")]) [self openMembers];
    else [self refreshDetail];
}
- (NSNumber *)currentGroupRole:(NSDictionary *)info {
    id role=[info objectForKey:@"my_role"] ?: [record([info objectForKey:@"my_member"]) objectForKey:@"role"];
    NSDictionary *dialog=[chat isEqual:detailGroup]?activeDialog:([[heldDialog objectForKey:@"chat_id"] isEqual:detailGroup]?heldDialog:nil);
    NSDictionary *group=record([info objectForKey:@"chat"]) ?: dialog;
    long long owner=number([record([group objectForKey:@"ext"]) objectForKey:@"owner_id"] ?: [group objectForKey:@"owner_user_id"] ?: [group objectForKey:@"owner_id"]);
    if(role)return sidNumber(role);
    if(owner>0 && owner==uid)return [NSNumber numberWithInt:2];
    return sidNumber([dialog objectForKey:@"role"]);
}
static BOOL canManageMember(long long actor,long long target,int rank,NSDictionary *member){
    if(actor<=0 || target<=0 || actor==target || !member || number([member objectForKey:@"left"]))return NO;
    id r=[member objectForKey:@"role"];
    return [r isKindOfClass:[NSNumber class]] && number(r)>=0 && number(r)<rank && (rank==1 || rank==2);
}
- (void)resetAdminPicker {
    [chosenMember release];chosenMember=nil;[chosenName release];chosenName=nil;
    [adminGroup release];adminGroup=nil;[adminTask release];adminTask=nil;[adminParams release];adminParams=nil;
}
- (int)memberAccess:(NSNumber *)target {
    if(![memberPageGroup isEqual:detailGroup] || showingSearch || ![detailPage.title isEqual:OCT(@"群成员",@"Members")] || number(target)==uid)return 0;
    NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"group" identifier:detailGroup]];
    int rank=number([self currentGroupRole:info]);
    NSDictionary *member=[[memberPage objectForKey:@"members"] objectForKey:[target description]];
    if(!canManageMember(uid,number(target),rank,member))return 0;
    return rank==1?1:(number([member objectForKey:@"role"])?3:2);
}
- (BOOL)showMemberActions:(NSDictionary *)entry {
    NSNumber *target=[entry objectForKey:@"id"];
    int access=[self memberAccess:target];if(!access)return NO;
    [self resetAdminPicker];chosenMember=[target copy];chosenName=[field(entry,@"title") copy];adminGroup=[detailGroup copy];
    UIActionSheet *menu=[[UIActionSheet alloc] initWithTitle:chosenName delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
    menu.tag=64;
    [menu addButtonWithTitle:OCT(@"查看个人主页",@"View profile")];
    if(access>=2){
        [menu addButtonWithTitle:access==3?OCT(@"取消管理员",@"Remove admin"):OCT(@"设为管理员",@"Make admin")];
        [menu addButtonWithTitle:OCT(@"将群主转让给对方",@"Transfer ownership")];
    }
    [menu addButtonWithTitle:OCT(@"禁言或解除禁言",@"Mute or unmute")];
    menu.destructiveButtonIndex=[menu addButtonWithTitle:OCT(@"移除群聊",@"Remove from group")];
    menu.cancelButtonIndex=[menu addButtonWithTitle:OCT(@"取消",@"Cancel")];
    [self showDismissibleChatSheet:menu];[menu release];return YES;
}
- (BOOL)validMemberAction {
    if(!token || busy || ![adminGroup isEqual:detailGroup])return NO;
    int access=[self memberAccess:chosenMember];
    if([adminTask isEqual:OCT(@"设为管理员",@"Make admin")])return access==2;
    if([adminTask isEqual:OCT(@"取消管理员",@"Remove admin")])return access==3;
    if([adminTask isEqual:OCT(@"将群主转让给对方",@"Transfer ownership")])return access>=2;
    return access>0 && ([adminTask isEqual:OCT(@"移除群聊",@"Remove from group")] || [adminTask isEqual:OCT(@"禁言或解除禁言",@"Mute or unmute")]);
}
- (void)confirmAdminAction:(NSNumber *)minutes {
    if(![self validMemberAction]){[self resetAdminPicker];[self notify:OCT(@"请稍后重试",@"Try again later") message:nil];return;}
    BOOL isTransfer=[adminTask isEqual:OCT(@"将群主转让给对方",@"Transfer ownership")];
    NSMutableDictionary *p=[NSMutableDictionary dictionaryWithObjectsAndKeys:adminGroup,@"chat_id",chosenMember,isTransfer?@"new_owner_id":@"user_id",nil];
    NSString *label=adminTask;
    if(minutes){[p setObject:minutes forKey:@"minutes"];label=number(minutes)?[NSString stringWithFormat:OCT(@"禁言 %@ 分钟",@"Mute for %@ min"),minutes]:OCT(@"解除禁言",@"Unmute");}
    else if([adminTask isEqual:OCT(@"设为管理员",@"Make admin")] || [adminTask isEqual:OCT(@"取消管理员",@"Remove admin")])
        [p setObject:[NSNumber numberWithInt:[adminTask isEqual:OCT(@"设为管理员",@"Make admin")]?1:0] forKey:@"role"];
    adminParams=[p copy];
    NSString *note=[NSString stringWithFormat:@"%@（%@）%@",chosenName,chosenMember,isTransfer?OCT(@"\n转让后你将失去群主权限。",@"\nYou will lose owner privileges."):@""];
    UIAlertView *a=[[UIAlertView alloc] initWithTitle:label message:note delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:OCT(@"确认",@"Confirm"),nil];
    a.tag=65;[a show];[a release];
}
- (void)renderMemberList:(NSDictionary *)cache {
    [self leavePositionedDetail];
    UIBarButtonItem *backItem=[[UIBarButtonItem alloc] initWithTitle:showingSearch?OCT(@"聊天搜索",@"Search chat"):OCT(@"群资料",@"Group info") style:UIBarButtonItemStyleBordered target:self action:@selector(backToGroupDetail)];
    if(!detailPage.returnAction)detailPage.navigationItem.leftBarButtonItem=backItem; [backItem release];
    BOOL sameGroup=[memberPageGroup isEqual:detailGroup];
    long long version=number([cache objectForKey:@"version"]);
    if(!sameGroup || !memberList || memberRowsVersion!=version) {
        NSMutableArray *list=[NSMutableArray array];
        NSDictionary *members=[cache objectForKey:@"members"];
        for(NSString *key in members) {
            NSDictionary *member=[members objectForKey:key], *person=[profiles objectForKey:key];
            NSString *name=field(member,@"group_nick") ?: field(person,@"nickname") ?: field(person,@"username") ?: OCT(@"群成员",@"Member");
            NSString *role=field(member,@"group_title");
            if(!role) {
                long long value=number([member objectForKey:@"role"]);
                if(value==2) role=OCT(@"群主",@"Owner");
                else if(value==1) role=OCT(@"管理员",@"Admin");
            }
            [list addObject:[self directoryItem:sidNumber(key) action:@"memberUser" title:name person:person source:member group:NO note:role]];
        }
        [memberList release]; memberList=[[self alphabetizedChoices:list] retain];
        memberRowsVersion=version;
    }
    if(!memberSearchStrip) {
        memberSearchStrip=[searchStrip(&memberSearch,OCT(@"查找群成员",@"Find members"),self,@selector(submitMemberSearch)) retain];
        [memberSearch retain];
        memberSearch.delegate=self;
        [memberSearch addTarget:self action:@selector(memberFilterChanged) forControlEvents:UIControlEventEditingChanged];
    }
    if(!sameGroup) { memberSearch.text=@""; memberDisplayLimit=devicePolicy.read.memberPage; }
    if(cache!=memberPage) { [memberPage release]; memberPage=[cache retain]; }
    if(!sameGroup) { [memberPageGroup release]; memberPageGroup=[detailGroup retain]; }
    [detailPage directoryStyle:YES];
    detailPage.title=OCT(@"群成员",@"Members");
    detailPage.tableView.tableFooterView=nil;
    detailPage.tableView.separatorStyle=UITableViewCellSeparatorStyleSingleLine;
    if(showingSearch){
        detailPage.pageAction=nil;
        detailPage.navigationItem.leftBarButtonItem=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(backToGroupDetail)] autorelease];
    }
    [detailPage setTopStrip:memberSearchStrip];
    [self filterMembers];
    [self restorePositionedDetail:[NSString stringWithFormat:@"members:%@",detailGroup]];
}
- (void)memberFilterChanged {
    memberDisplayLimit=devicePolicy.read.memberPage;
    [self filterMembers];
    [detailPage.tableView setContentOffset:CGPointZero animated:NO];
}
- (void)submitMemberSearch {
    [self filterMembers];
    [memberSearch resignFirstResponder];
}
- (void)filterMembers {
    if(![detailPage.title isEqual:OCT(@"群成员",@"Members")]) return;
    [detailRows removeAllObjects];
    NSString *query=memberSearch.text;
    NSUInteger matches=0;
    for(NSDictionary *entry in memberList) {
        if(matchesDirectory(entry,query)){
            if(++matches>memberDisplayLimit)break;
            [detailRows addObject:entry];
        }
    }
    NSUInteger shown=[detailRows count];
    detailPage.tableView.tableHeaderView=nil;
    if(matches>shown || [[memberPage objectForKey:@"has_more"] boolValue]) {
        UIView *footer=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,58)] autorelease];
        UISegmentedControl *more=[self whiteProfileButton:OCT(@"加载更多成员",@"Load more members") action:@selector(loadMoreMembers)];
        [footer addSubview:more]; detailPage.tableView.tableFooterView=centeredPanel(footer);
    } else {
        if(detailPage.tableView.tableFooterView.tag!=2911 && detailPage.tableView.tableFooterView.tag!=2913)detailPage.tableView.tableFooterView=nil;
        if(!memberPage && !shown)listPending(detailPage.tableView);
        else listHint(detailPage.tableView,shown?nil:([query length]?OCT(@"没有匹配的群成员",@"No matching members"):OCT(@"暂无成员资料",@"No member info")));
    }
    [self reloadAlphabetDetail];
    NSString *stats=[NSString stringWithFormat:@"%@ page=%u cached=%lu visible=%lu more=%d filtered=%d",
        [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"],devicePolicy.read.memberPage,
        (unsigned long)[memberList count],(unsigned long)shown,[[memberPage objectForKey:@"has_more"] boolValue],(int)([query length]>0)];
    if(![query length])[stats writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/member-count.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
- (void)openMembers {
    if(!detailGroup) return;
    NSDictionary *cache=[memberPageGroup isEqual:detailGroup]?memberPage:[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"members" identifier:detailGroup]];
    [self renderMemberList:cache];
    memberBudget=3;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fillMemberPage) object:nil];
    // openMembers can run just before pushDetailChild installs the controller.
    [self performSelector:@selector(fillMemberPage) withObject:nil afterDelay:0];
}
- (void)fillMemberPage {
    if(!memberBudget || !detailGroup || ![memberPageGroup isEqual:detailGroup] ||
       ![detailPage.title isEqual:OCT(@"群成员",@"Members")] || detailPage.navigationController.topViewController!=detailPage)return;
    if(busy){
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fillMemberPage) object:nil];
        if(passiveRequest)[self performSelector:@selector(fillMemberPage) withObject:nil afterDelay:.3];
        return;
    }
    long long ver=number([memberPage objectForKey:@"version"]), advertised=0;
    BOOL more=[[memberPage objectForKey:@"has_more"] boolValue];
    if(memberPage && !more){
        NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"group" identifier:detailGroup]];
        advertised=number([[info objectForKey:@"chat"] objectForKey:@"members_ver"]);
        if([chat isEqual:detailGroup])advertised=MAX(advertised,number([activeDialog objectForKey:@"members_ver"]));
    }
    unsigned limit=OCMemberDeltaLimit(memberPage!=nil,more,ver,advertised,[detailRows count],memberDisplayLimit,devicePolicy.read.memberPage);
    if(!limit)return;
    memberBudget--;
    [self requestMembersAfter:ver limit:limit];
}
- (void)requestMembersAfter:(long long)ver limit:(unsigned)limit {
    [self request:@"chat.members.diff" params:[NSDictionary dictionaryWithObjectsAndKeys:detailGroup,@"chat_id",[NSNumber numberWithLongLong:ver],@"since_ver",[NSNumber numberWithUnsignedInt:limit],@"limit",nil]];
}
- (void)loadMoreMembers {
    if(![detailPage.title isEqual:OCT(@"群成员",@"Members")] || !detailGroup || (busy && !passiveRequest)) return;
    memberDisplayLimit=[detailRows count]+devicePolicy.read.memberPage;
    [self filterMembers];
    memberBudget=[memberSearch.text length]?1:3;
    if([[memberPage objectForKey:@"has_more"] boolValue])[self fillMemberPage];
}
- (BOOL)handleDetailResponse:(NSString *)method result:(NSDictionary *)result params:(NSDictionary *)params {
    if([method isEqual:@"users.profile"] || [method isEqual:@"friends.request"]) {
        BOOL isProfile=[method isEqual:@"users.profile"];
        NSNumber *identifier=[params objectForKey:isProfile?@"user_id":@"to_user_id"];
        if(number(identifier)<=0) return NO;
        NSString *path=[self detailPath:@"user" identifier:identifier];
        NSMutableDictionary *extra=[NSMutableDictionary dictionaryWithDictionary:[NSDictionary dictionaryWithContentsOfFile:path] ?: [NSDictionary dictionary]];
        if(isProfile) {
            id person=[result objectForKey:@"user"];
            if(![person isKindOfClass:[NSDictionary class]]) return YES;
            [self rememberPeople:[NSArray arrayWithObject:person]];
            saveCache(profiles,[self profilesPath]);
            id relationship=[result objectForKey:@"is_friend"];
            if(relationship && relationship!=(id)[NSNull null]) [extra setObject:relationship forKey:@"is_friend"];
            if([[extra objectForKey:@"is_friend"] boolValue]) [extra removeObjectForKey:@"request_sent"];
        } else {
            [extra setObject:[NSNumber numberWithBool:NO] forKey:@"is_friend"];
            [extra setObject:[NSNumber numberWithBool:YES] forKey:@"request_sent"];
        }
        saveCache(extra,path);
        if([detailUser isEqual:identifier] && detailNavigation.topViewController==detailPage) [self renderDetail];
        return YES;
    }
    if([method isEqual:@"dialogs.setSettings"]) {
        NSNumber *identifier=[params objectForKey:@"chat_id"];
        NSMutableDictionary *settings=[NSMutableDictionary dictionaryWithDictionary:params];
        [settings addEntriesFromDictionary:result];
        [self rememberDialogSettings:settings identifier:identifier];
        [self updateVisibleDialogs];
        if([detailGroup isEqual:identifier] && detailNavigation.topViewController==detailPage) [self renderDetail];
        return YES;
    }
    if([method isEqual:@"chat.onlineCount"]){
        id cid=[params objectForKey:@"chat_id"];
        if([cid isEqual:countGroup] && plainValue([result objectForKey:@"online"])){
            [onlineCount release];onlineCount=[sidNumber([result objectForKey:@"online"]) retain];
            if([detailGroup isEqual:cid] && [detailPage.title isEqual:OCT(@"群资料",@"Group info")] && detailNavigation.topViewController==detailPage){
                [self saveDetailPosition];[self renderDetail];
            }
        }
        return YES;
    }
    if([method isEqual:@"chats.getInfo"]) {
        NSNumber *identifier=[params objectForKey:@"chat_id"];
        if([[result objectForKey:@"chat"] isKindOfClass:[NSDictionary class]])
            saveCache(result,[self detailPath:@"group" identifier:identifier]);
        if([detailGroup isEqual:identifier] && detailNavigation.topViewController==detailPage && [detailPage.title isEqual:OCT(@"群资料",@"Group info")]) [self renderDetail];
        return YES;
    }
    if([method isEqual:@"chat.members.diff"]) {
        NSNumber *identifier=[params objectForKey:@"chat_id"];
        id changes=[result objectForKey:@"members"];
        if(![changes isKindOfClass:[NSArray class]]) return YES;
        NSString *path=[self detailPath:@"members" identifier:identifier];
        NSDictionary *cache=[memberPageGroup isEqual:identifier]?memberPage:[NSDictionary dictionaryWithContentsOfFile:path];
        long long previous=number([params objectForKey:@"since_ver"]), next=number([result objectForKey:@"next_ver"]);
        if(previous!=number([cache objectForKey:@"version"]) || next<previous) return YES;
        NSMutableDictionary *members=[NSMutableDictionary dictionaryWithDictionary:[cache objectForKey:@"members"] ?: [NSDictionary dictionary]];
        for(id member in changes) {
            if(![member isKindOfClass:[NSDictionary class]]) continue;
            id who=[member objectForKey:@"user_id"]; if(number(who)<=0) continue;
            NSString *key=[who description];
            if([[member objectForKey:@"left"] boolValue]) [members removeObjectForKey:key];
            else [members setObject:plistValue(member) forKey:key];
        }
        id users=[result objectForKey:@"users"];
        if([users isKindOfClass:[NSArray class]]) [self rememberPeople:users];
        if(!saveCache(profiles,[self profilesPath])) return YES;
        BOOL more=[[result objectForKey:@"has_more"] boolValue];
        NSDictionary *page=[NSDictionary dictionaryWithObjectsAndKeys:members,@"members",[NSNumber numberWithLongLong:next],@"version",[NSNumber numberWithBool:more],@"has_more",nil];
        if(!saveCache(page,path)) return YES;
        if([detailGroup isEqual:identifier] && [detailPage.title isEqual:OCT(@"群成员",@"Members")]) {
            [self renderMemberList:page];
            if(more && next>previous && memberBudget && ![memberSearch.text length] && [detailRows count]<memberDisplayLimit)
                [self performSelector:@selector(fillMemberPage) withObject:nil afterDelay:.04];
        }
        return YES;
    }
    if([method isEqual:@"friends.remark"]) {
        NSNumber *identifier=[params objectForKey:@"friend_user_id"];
        NSString *remark=[params objectForKey:@"remark"];
        NSDictionary *entry=[self contactForUser:identifier];
        NSString *path=[self detailPath:@"user" identifier:identifier];
        NSMutableDictionary *extra=[NSMutableDictionary dictionaryWithDictionary:[NSDictionary dictionaryWithContentsOfFile:path] ?: [NSDictionary dictionary]];
        [extra setObject:remark forKey:@"remark"];
        [extra setObject:[NSNumber numberWithBool:YES] forKey:@"is_friend"];
        saveCache(extra,path);
        if(entry) {
            NSMutableDictionary *changed=[NSMutableDictionary dictionaryWithDictionary:entry];
            NSDictionary *person=[profiles objectForKey:[identifier description]];
            [changed setObject:remark forKey:@"remark"];
            [changed setObject:[remark length]?remark:(field(person,@"nickname") ?: field(person,@"username") ?: [identifier description]) forKey:@"title"];
            [contactRows replaceObjectAtIndex:[contactRows indexOfObjectIdenticalTo:entry] withObject:changed];
            [changed removeObjectForKey:@"alphabet"];
            [self invalidateContactOrder];
            saveCache(contactRows,[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"page-%lld-1.plist",uid]]);
            if(section==1 && !chat && !searching) [self filterContacts:queryField];
        }
        [self refreshDialogTitles];
        if([detailUser isEqual:identifier] && detailNavigation.topViewController==detailPage) [self renderDetail];
        return YES;
    }
    return NO;
}
- (void)syncApplicationBadge {
    UIApplication *app=[UIApplication sharedApplication];
    id master=[[self notificationOptions] objectForKey:@"all"];
    BOOL enabled=token && (!master || number(master));
    NSInteger count=enabled?MIN(9999,chatUnread+noticeUnread+([[(UITabBarItem *)[tabs.items objectAtIndex:1] badgeValue] length]?1:0)):0;
    if(app.applicationIconBadgeNumber!=count)app.applicationIconBadgeNumber=count;
    [(UITabBarItem *)[tabs.items objectAtIndex:2] setBadgeValue:(enabled && noticeUnread)?(noticeUnread>99?@"99+":[NSString stringWithFormat:@"%ld",(long)noticeUnread]):nil];
}
- (void)updateDiscoverButton {
    BOOL sidebar=chat && padList && padSection==2;
    if(!token || (chat?!sidebar:section!=2))return;
    NSString *title=OCT(@"动态",@"Activity");
    if(noticeUnread>0)title=[NSString stringWithFormat:@"%@ (%ld)",title,(long)MIN(99,noticeUnread)];
#if OC_MODERN_SDK
    if(sidebar){padNav.leftBarButtonItem.title=title;return;}
#endif
    nav.leftBarButtonItem=[[[UIBarButtonItem alloc] initWithTitle:title style:UIBarButtonItemStyleBordered target:self action:@selector(openMomentInbox)] autorelease];
}
- (void)openMomentInbox {
    if(!token || transitioningPage || ![self allowMasterSelection])return;
    inboxOpen=YES;++inboxGeneration;
    inboxReadFloor+=noticeUnread;noticeUnread=0;
    [self updateDiscoverButton];[self syncApplicationBadge];
    [self service:@"momentInbox" title:OCT(@"动态通知",@"Activity") data:nil];
}
- (void)pullMaster:(NSInteger)tab {
    if(!active || !token || busy || transitioningPage || restoringStartup || tab<0 || tab>3)return;
    NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
    if(now-masterPulledAt[tab]<2)return;
    masterPulledAt[tab]=now;
    pullingMaster=YES;
    if(tab==2){noticeDue=0;[self checkDiscoverActivity];}
    else if(tab==1 && !contactsShowGroups)[self request:@"friends.list" params:[NSDictionary dictionary]];
    else if(tab==3)[self request:@"users.me" params:[NSDictionary dictionary]];
    else [self request:@"dialogs.get" params:[self dialogParams]];
    pullingMaster=NO;
}
- (void)acknowledgeInbox {
    if(!token || !active || busy || !inboxReadPending || inboxReadInFlight || transitioningPage)return;
    inboxReadPending=NO;inboxReadInFlight=YES;
    startingAutomaticRequest=YES;
    [self request:@"moments.notifications.read" params:[NSDictionary dictionary]];
    startingAutomaticRequest=NO;
}
- (void)checkDiscoverActivity {
    if(inboxOpen || inboxReadPending || inboxReadInFlight)return;
    NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
    if(!active || !token || (chat?(!padList || padSection!=2):section!=2) || busy || transitioningPage || restoringStartup || now<noticeDue)return;
    noticeDue=now+60;inboxCountRequest=inboxGeneration;
    startingAutomaticRequest=YES;
    [self request:@"moments.notifications.unread" params:[NSDictionary dictionary]];
    startingAutomaticRequest=NO;
}
- (void)openContactRequests {
    if(![self allowMasterSelection])return;
    if(!token || chat || (busy && !passiveRequest) || transitioningPage || detailNavigation) return;
    [queryField resignFirstResponder];
    [self service:@"friendRequests" title:OCT(@"申请",@"Requests") data:nil];
}
- (BOOL)requestInboxVisible {
    UIViewController *page=detailNavigation.topViewController;
    return !slidingOut && [page isKindOfClass:[OCServicePage class]] && [(OCServicePage *)page isRequestInbox];
}
- (void)pushRequestResult {
    if(![self requestInboxVisible] || [detailNavigation.viewControllers containsObject:detailPage])return;
    detailPage.navigationItem.leftBarButtonItem=nil;
    [detailNavigation pushViewController:detailPage animated:ocMotion];
}
- (void)addContact {
    if(!token || ![self requestInboxVisible] || transitioningPage || dismissibleChatSheet)return;
    [queryField resignFirstResponder];
    UIActionSheet *sheet=[[UIActionSheet alloc] initWithTitle:OCT(@"添加联系人",@"Add contact") delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") destructiveButtonTitle:nil otherButtonTitles:OCT(@"添加好友",@"Add friend"),OCT(@"查找群聊",@"Find group"),OCT(@"创建群聊",@"New group"),nil];
    sheet.tag=11; [self showDismissibleChatSheet:sheet]; [sheet release];
}
- (void)cancelAdd { addMode=NO; searching=NO; queryField.text=@""; queryField.placeholder=OCT(@"搜索联系人",@"Find a contact"); [self showPage:OCT(@"通讯录",@"Contacts")]; }
- (void)findFriend {
    if(busy || !token || chat) return;
    NSString *q=[queryField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(![q length]) { [queryField becomeFirstResponder]; return; }
    [queryField resignFirstResponder];
    [self request:@"users.find" params:[NSDictionary dictionaryWithObject:q forKey:@"q"]];
}
- (void)confirm:(NSString *)prompt action:(NSString *)action tag:(int)tag {
    BOOL block=(tag!=774 && !busy);
    if(block)[self setBusy:YES];
    UIAlertView *alert=[[UIAlertView alloc] initWithTitle:tag==774?OCT(@"删除消息",@"Delete message"):tag==47?OCT(@"红包",@"Red packet"):(tag==52?OCT(@"解锁称号",@"Unlock title"):(tag==1?OCT(@"添加联系人",@"Add contact"):(tag==3?OCT(@"退出登录",@"Sign out"):((tag==44 || tag==45)?OCT(@"本地存储",@"Storage"):OCT(@"图片",@"Photo"))))) message:prompt delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:action,nil];
    if(block)blockingAlert=alert;
    alert.tag=tag;
    [alert show];
    [alert release];
}
- (void)performConfirmedAction:(NSArray *)job {
    NSDictionary *params=[job objectAtIndex:1];
    if([[job objectAtIndex:0] isEqual:@"local.deleteMessages"])deletionQueued=NO;
    if(!chat || ![chat isEqual:[params objectForKey:@"chat_id"]] || historyGeneration!=number([job objectAtIndex:2]))return;
    if(busy){
        if([[job objectAtIndex:0] isEqual:@"local.deleteMessages"])deletionQueued=YES;
        [self performSelector:@selector(performConfirmedAction:) withObject:job afterDelay:.20];return;
    }
    if([[job objectAtIndex:0] isEqual:@"local.deleteMessages"] && selectedMessages)[self endMessageSelection];
    [self request:[job objectAtIndex:0] params:params];
}
- (void)alertView:(UIAlertView *)alert clickedButtonAtIndex:(NSInteger)index {
    if(alert==blockingAlert){blockingAlert=nil;[self setBusy:NO];}
    if(alert.tag==774){[self resolvePending:index==1?2:0];return;}
    if(alert.tag==67){[self finishRetention:index==1];return;}
    if(alert.tag==68){if(index==1)[self exportChats:[NSNumber numberWithInt:0]];return;}
    if(alert.tag==65){
        if(index==1 && adminParams){
            if([self validMemberAction]){
                NSString *method=[adminParams objectForKey:@"role"]?@"chats.updateMember":([adminParams objectForKey:@"minutes"]?@"chats.banMember":([adminParams objectForKey:@"new_owner_id"]?@"chats.transferOwner":@"chats.kick"));
                [self request:method params:adminParams];
            }else [self notify:OCT(@"操作未提交",@"Not submitted") message:OCT(@"请刷新群成员后重试",@"Refresh members and try again")];
        }
        [self resetAdminPicker];return;
    }
    if(alert.tag==880) { [customTitleInput resignFirstResponder]; return; }
    if(alert.tag==881) return;
    if(alert.tag==40) { [contactAlertInput resignFirstResponder]; return; }
    if(index==alert.cancelButtonIndex) {
        if(alert.tag==47) { [pendingPacket release]; pendingPacket=nil; }
        if(alert.tag==52) { [pendingTitleID release]; pendingTitleID=nil; }
        return;
    }
    if(alert.tag==52 && [pendingTitleID length]) {
        NSString *titleID=[[pendingTitleID retain] autorelease];
        [pendingTitleID release]; pendingTitleID=nil;
        [self request:@"titles.unlock" params:[NSDictionary dictionaryWithObject:titleID forKey:@"title_id"]];
        return;
    }
    if(alert.tag==47 && pendingPacket) {
        NSDictionary *params=[[pendingPacket retain] autorelease];
        [pendingPacket release]; pendingPacket=nil;
        if([chat isEqual:[params objectForKey:@"chat_id"]]) [self request:@"redpacket.send" params:params];
        return;
    }
    if(alert.tag==21 && chat && heldMessage) {
        if(number(messageSender(heldMessage))==uid && number([heldMessage objectForKey:@"type"])!=5 && ![self isSystemNotice:heldMessage])
            [self performConfirmedAction:[NSArray arrayWithObjects:@"messages.delete",
                [NSDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",[heldMessage objectForKey:@"seq"],@"seq",nil],
                [NSNumber numberWithUnsignedInteger:historyGeneration],nil]];
        return;
    }
    if(alert.tag==55 && quickPeer) { [self request:@"friends.delete" params:pair(@"friend_user_id",quickPeer)]; return; }
    if(alert.tag==22 && detailUser) {
        [self request:@"friends.delete" params:[NSDictionary dictionaryWithObject:detailUser forKey:@"friend_user_id"]];
        return;
    }
    if(alert.tag==28 && detailClearChat) {
        [self request:@"local.clearHistory" params:[NSDictionary dictionaryWithObject:detailClearChat forKey:@"chat_id"]];
        return;
    }
    if(alert.tag==25 && heldDialog) {
        id cid=[heldDialog objectForKey:@"chat_id"];
        if(number(cid)>0) [self request:@"local.clearDialog" params:[NSDictionary dictionaryWithObjectsAndKeys:cid,@"chat_id",[heldDialog objectForKey:@"top_seq"] ?: [NSNumber numberWithInt:0],@"top_seq",nil]];
        return;
    }
    if((alert.tag==26 || alert.tag==27) && detailGroup) {
        [self request:alert.tag==26?@"chats.dissolve":@"chats.leave" params:[NSDictionary dictionaryWithObject:detailGroup forKey:@"chat_id"]];
        return;
    }
    if(alert.tag==24 && chat) {
        id seq=[heldMessage objectForKey:@"seq"];
        NSArray *seqs=selectedMessages?[selectedMessages allObjects]:(seq?[NSArray arrayWithObject:seq]:nil);
        if([seqs count])[self performConfirmedAction:[NSArray arrayWithObjects:@"local.deleteMessages",
            [NSDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",seqs,@"sequences",nil],
            [NSNumber numberWithUnsignedInteger:historyGeneration],nil]];
        return;
    }
    if(alert.tag==23 && displayedMoment) {
        [self request:@"moments.delete" params:[self momentParams:displayedMoment]];
        return;
    }
    if(alert.tag==8) {
        if(index==1 && !editingStickers)[self sendSelectedSticker];return;
    }
    if(alert.tag==1) [self request:@"friends.request" params:[NSDictionary dictionaryWithObject:friendID forKey:@"to_user_id"]];
    else if(alert.tag==3) {
        if(!token || busy || suspendingAccount || chat)return;
        NSString *ticket=[[token copy] autorelease];
        if(detailNavigation) [self dismissDetailAnimated:NO];
        [self back];
        // Only an explicit successful local logout revokes this particular ticket.
        if(!token && !networkUnavailable){
            NSArray *job=[NSArray arrayWithObjects:ticket,[NSNumber numberWithUnsignedInteger:pollEpoch],nil];
            [NSThread detachNewThreadSelector:@selector(revokeTicket:) toTarget:self withObject:job];
        } else if(!token) [self setStatus:OCT(@"仅已在本机退出",@"Signed out locally only")];
    }
    else if(alert.tag==44 || alert.tag==45) {
        if(exporting || readingHistory || avatarLoading || bitmapLoading || transfer) {
            [self notify:OCT(@"正在读写缓存，请稍后重试",@"Cache busy. Try again later.") message:nil]; return;
        }
        BOOL history=alert.tag==44, failed=NO;
        if(history && ![self discardPendingFor:nil])failed=YES;
        NSFileManager *fm=[NSFileManager defaultManager];
        for(NSString *path in [self storageFiles:history])
            if(![fm removeItemAtPath:path error:NULL]) failed=YES;
        if(history) {
            ocClearTextMeasures();
            [measureCache removeAllObjects];[measureBackup removeAllObjects];
            [self discardRowGeometryForCurrentAccount];
        } else {
            [bitmapCache removeAllObjects]; [bitmapOrder removeAllObjects];bitmapBytes=0; [bitmapFailures removeAllObjects]; [avatarAttempted removeAllObjects];[unavailableThumbnails removeAllObjects];
            [self reloadTable];
        }
        [self notify:failed?OCT(@"部分文件未清理",@"Some files remain"):OCT(@"本地内容已清理",@"Local data cleared") message:nil];
    }
    else if(alert.tag==46 || alert.tag==2) [self downloadImage];
}
- (void)showMomentPhoto:(NSNumber *)identifier {
    if(busy || transfer || transitioningPage || detailNavigation.topViewController!=detailPage ||
       (!showingMoments && !showingForwardRecord) || number(identifier)<=0) return;
    [detailImageScope release]; detailImageScope=[(showingForwardRecord && chat?chat:[NSNumber numberWithInt:0]) retain];
    [momentComment resignFirstResponder];
    [momentImageID release]; momentImageID=[identifier retain];
    viewingMomentImage=YES;
    [self lookupImage:[NSDictionary dictionaryWithObject:identifier forKey:@"media_id"]];
}
- (void)lookupImage:(NSDictionary *)item {
    downloadingVoice=downloadingMovie=downloadingFile=NO;
    [self lookupAttachment:item extension:nil];
}
- (void)lookupAttachment:(NSDictionary *)item extension:(NSString *)extension {
    long long mid=number([item objectForKey:@"media_id"] ?: [item objectForKey:@"media"]);
    NSNumber *scope=viewingMomentImage?(detailImageScope ?: [NSNumber numberWithInt:0]):chat;
    downloadingVoice=number([item objectForKey:@"type"])==3;
    if(downloadingVoice){
        requestedVoiceChat=number(chat);requestedVoiceSeq=number([item objectForKey:@"seq"]);
        voiceSourceGeneration=historyGeneration;
    }
    NSString *kind=@"orig";
    NSString *ref=field(item,@"body") ?: field(item,@"url");
    if(!mid && [ref hasPrefix:@"ocmedia://"]) {
        NSArray *parts=[ref componentsSeparatedByString:@"/"];
        if([parts count]>3) { mid=number([parts objectAtIndex:3]); scope=[NSNumber numberWithLongLong:number([parts objectAtIndex:2])]; }
    }
    if(mid<=0 && extension && !downloadingVoice)mid=movieValue(item,@"media_id");
    if(mid<=0 && (extension || downloadingFile) && [ref hasPrefix:@"{"]) {
        cJSON *json=cJSON_Parse([ref UTF8String]);
        mid=jsonInteger(cJSON_GetObjectItemCaseSensitive(json,downloadingFile?"file":"video"),"media_id");
        if(mid<=0) mid=jsonInteger(json,"media_id");
        cJSON_Delete(json);
    }
    if(mid<=0) { [self notify:OCT(@"媒体缺少编号",@"Missing media ID") message:nil]; return; }
    [photoSource release];photoSource=nil;
    [photoFallback release];photoFallback=nil;
    if(!extension && !downloadingFile){
        photoGeneration=historyGeneration;
        photoSource=[detailNavigation.topViewController.navigationItem retain];
        photoFallback=[[self avatarPath:[NSNumber numberWithLongLong:mid]] copy];
    }
    expected=number([item objectForKey:@"size"] ?: [item objectForKey:@"file_size"]);
    if(extension && !downloadingVoice)expected=videoBytes(item);
    NSString *file=extension?[NSString stringWithFormat:@"media-%lld-%lld-orig.%@",uid,mid,extension]:[NSString stringWithFormat:@"image-%lld-%lld-%@",uid,mid,kind];
    if(downloadingFile) {
        [downloadName release]; downloadName=[attachmentName(item) copy];
        file=cachedAttachmentName(uid,mid,downloadName);
        file=existingAttachment([OCDataRoot() stringByAppendingPathComponent:@"Documents"],uid,mid,file) ?: file;
    }
    [destination release];
    destination=[[[OCDataRoot() stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:file] copy];
    if(downloadingFile?regularAttachment(destination):[[NSFileManager defaultManager] fileExistsAtPath:destination]) {
        [self presentDownloadedMedia];
        return;
    }
    if(!devicePolicy.tier && !viewingMomentImage && !extension && !downloadingFile){
        NSString *local=[self avatarPath:[NSNumber numberWithLongLong:mid]];
        if(safeImageFile(local)){
            [destination release];destination=[local copy];[self presentImage];return;
        }
    }
    [mediaKey release]; mediaKey=[[NSString stringWithFormat:@"%lld:%lld:%lld:%@",uid,number(scope),mid,kind] copy];
    NSDictionary *cached=[mediaLinks objectForKey:mediaKey];
    long long expires=number([cached objectForKey:@"expires_at"]);
    if(expires>0 && expires<100000000000LL)expires*=1000;
    if(cached && (field(cached,@"err") || expires>[[NSDate date] timeIntervalSince1970]*1000+10000)) {
        [self offerImage:[NSDictionary dictionaryWithObject:[NSArray arrayWithObject:cached] forKey:@"urls"]]; return;
    }
    NSDictionary *media=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithLongLong:mid],@"media_id",kind,@"kind",nil];
    [self request:@"media.getUrls" params:[NSDictionary dictionaryWithObjectsAndKeys:scope,@"chat_id",[NSArray arrayWithObject:media],@"items",nil]];
}
- (void)startTransfer:(BOOL)head {
    checkingSize=head;
    [self setBusy:YES];
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:imageURL cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:25];
    [request setHTTPShouldHandleCookies:NO];
    [request setHTTPMethod:head?@"HEAD":@"GET"];
    transfer=[[NSURLConnection alloc] initWithRequest:request delegate:self];
    if(transfer && !head)OCNetAdd(OCNetOrigGET,1);
    if(!transfer) {
        [self setBusy:NO];
        if(viewingMomentImage){[self useMomentThumb:OCT(@"无法连接到媒体服务器",@"Media server unavailable")];return;}
        if([self useChatThumb])return;
        [self setStatus:OCT(@"无法连接到媒体服务器",@"Cannot reach media server")];
    }
}
- (BOOL)photoSourceVisible {
    return token && login.hidden && historyGeneration==photoGeneration &&
        photoSource==detailNavigation.topViewController.navigationItem && !mediaNavigation && !photoPicker &&
        ![detailNavigation.topViewController isKindOfClass:[OCPhotoPage class]];
}
- (BOOL)useChatThumb {
    if(!photoFallback || viewingMomentImage || downloadingMovie || downloadingVoice || downloadingFile ||
       ![self photoSourceVisible] || !safeImageFile(photoFallback))return NO;
    [destination release];destination=[photoFallback copy];[self presentImage];return YES;
}
- (void)useMomentThumb:(NSString *)reason {
    NSString *path=[self avatarPath:momentImageID];
    if(safeImageFile(path)) {
        [destination release]; destination=[path copy];
        [self presentImage];
    } else {
        viewingMomentImage=NO;
        [momentImageID release]; momentImageID=nil;
        [self notify:OCT(@"图片无法加载",@"Cannot load image") message:reason];
    }
}
- (void)offerImage:(NSDictionary *)response {
    NSArray *links=[response objectForKey:@"urls"];
    if(![links isKindOfClass:[NSArray class]] || ![links count]) links=[response objectForKey:@"items"];
    if(![links isKindOfClass:[NSArray class]] || ![links count]) { if([self useChatThumb])return; if(viewingMomentImage) [self useMomentThumb:OCT(@"原图未返回",@"Original unavailable")]; else [self setStatus:OCT(@"媒体已失效",@"Media expired")]; return; }
    id link=[links objectAtIndex:0];
    if(![link isKindOfClass:[NSDictionary class]]){
        if([self useChatThumb])return;
        if(viewingMomentImage)[self useMomentThumb:OCT(@"媒体响应无效",@"Invalid media response")];
        else [self setStatus:OCT(@"媒体响应无效",@"Invalid media response")];
        return;
    }
    NSString *error=field(link,@"err");
    if(mediaKey && (terminalMediaError(error) || (!error && number([link objectForKey:@"expires_at"])>0))){
        if([mediaLinks count]>=64 && ![mediaLinks objectForKey:mediaKey])[mediaLinks removeAllObjects];
        [mediaLinks setObject:link forKey:mediaKey];
    }
    if(error && viewingMomentImage) { [self useMomentThumb:error]; return; }
    if(error && [self useChatThumb])return;
    if(error && downloadingVoice){[self setStatus:OCT(@"语音不可用或已过期",@"Voice message unavailable or expired")];return;}
    if(error) { [self setStatus:[error isEqual:@"PERMISSION_DENIED"]?OCT(@"没有下载权限",@"Download denied"):([error isEqual:@"FILE_EXPIRED"] || [error isEqual:@"MEDIA_NOT_FOUND"])?OCT(@"媒体已过期或不存在",@"Media expired or missing"):OCT(@"媒体服务暂不可用，请稍后重试",@"Media service unavailable. Try later.")]; return; }
    [fallbackURL release];
    NSString *backup=field(link,@"fallback_url");
    if([backup hasPrefix:@"/"]) backup=[@"http://39.106.204.155" stringByAppendingString:backup];
    fallbackURL=[[NSURL URLWithString:backup ?: @""] retain];
    usedFallback=NO;
    NSString *url=field(link,@"url") ?: field(link,@"signed_url") ?: field(link,@"fallback_url");
    if([url hasPrefix:@"/"] && ![url hasPrefix:@"//"]) url=[@"http://39.106.204.155" stringByAppendingString:url];
    if(![url hasPrefix:@"http://"] && ![url hasPrefix:@"https://"]) { if(viewingMomentImage) [self useMomentThumb:OCT(@"原图地址不可用",@"Original URL unavailable")]; else [self setStatus:OCT(@"图片地址不可用",@"Image URL unavailable")]; return; }
    [imageURL release];
    imageURL=[[NSURL URLWithString:url] retain];
    if(![imageURL host]) { if(viewingMomentImage) [self useMomentThumb:OCT(@"原图地址无效",@"Invalid original URL")]; else [self setStatus:OCT(@"图片地址无效",@"Invalid image URL")]; return; }
    if(number([link objectForKey:@"size"])>0) expected=number([link objectForKey:@"size"]);
    if(downloadingVoice && expected<=2097152) { [self downloadImage];return; }
    if(expected>0) [self askDownload];
    else [self startTransfer:YES];
}
- (void)movieFinished:(NSNotification *)notification {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:MPMoviePlayerPlaybackDidFinishNotification object:moviePlayer];
    [moviePlayer autorelease]; moviePlayer=nil;
    NSError *error=[[notification userInfo] objectForKey:@"error"];
    if(error) [self notify:OCT(@"系统无法播放此视频",@"Cannot play this video") message:[error localizedDescription]];
}
- (void)presentDownloadedMedia {
    if(downloadingFile) {
        NSDictionary *attrs=[[NSFileManager defaultManager] attributesOfItemAtPath:destination error:NULL];
        if([detailNavigation.topViewController isKindOfClass:[OCServicePage class]])[(OCServicePage *)detailNavigation.topViewController fileSaved:[destination lastPathComponent]];
        [self notify:OCT(@"文件已保存",@"File saved") message:[NSString stringWithFormat:@"%@ · %@\nDocuments/%@",downloadName,fileSize([attrs fileSize]),[destination lastPathComponent]]];
        return;
    }
    if(!downloadingMovie) { [self presentImage]; return; }
    if(downloadingVoice){
        if(!active || voiceSourceGeneration!=historyGeneration || requestedVoiceChat!=number(chat))return;
        if(requestedVoiceSeq && [removedIDs containsObject:[NSNumber numberWithLongLong:requestedVoiceSeq]])return;
        [self playVoice:destination sequence:requestedVoiceSeq];
    }else [self playLocalMovie:destination];
}
- (void)voiceProgressTick:(NSTimer *)pulse {
    if(pulse!=playbackTimer || !voicePlayer)return;
    NSTimeInterval total=[voicePlayer duration],elapsed=[voicePlayer currentTime];
    if(total>0 && elapsed>=0)playbackFraction=(float)MIN(1.0,elapsed/total);
    if(activeMeter && activeMeter->cid==playingVoiceChat && activeMeter->seq==playingVoiceSeq && activeMeter.window)
        [activeMeter showPlaying:YES progress:playbackFraction];
}
- (void)stopVoicePlayback {
    [playbackTimer invalidate];playbackTimer=nil;
    if(activeMeter && activeMeter->cid==playingVoiceChat && activeMeter->seq==playingVoiceSeq)
        [activeMeter showPlaying:NO progress:0];
    [activeMeter release];activeMeter=nil;
    playingVoiceChat=playingVoiceSeq=0;playbackFraction=0;
    [voicePlayer setDelegate:nil]; [voicePlayer stop]; [(id)voicePlayer release];voicePlayer=nil;
    [playingVoice release]; playingVoice=nil;
}
- (void)audioPlayerDidFinishPlaying:(id)player successfully:(BOOL)ok {
    if(player!=voicePlayer)return;
    [self stopVoicePlayback];[self setStatus:ok?pageTitle:OCT(@"系统无法解码此语音",@"Cannot decode voice message")];
}
- (void)audioPlayerDecodeErrorDidOccur:(id)player error:(NSError *)error {
    if(player==voicePlayer){ [self stopVoicePlayback];[self setStatus:OCT(@"系统无法解码此语音",@"Cannot decode voice message")]; }
}
- (void)playVoice:(NSString *)path sequence:(long long)seq {
    BOOL same=playingVoiceChat==number(chat) && playingVoiceSeq==seq && [playingVoice isEqual:path];
    [self stopVoicePlayback];
    if(same){[self setStatus:pageTitle];return;}
    static void *audioLibrary;
    if(!audioLibrary)audioLibrary=dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation",RTLD_LAZY);
    Class cls=NSClassFromString(@"AVAudioPlayer");
    if(!cls){[self setStatus:OCT(@"当前系统不支持此语音播放器",@"Voice player unavailable")];return;}
    voicePlayer=[(id<OCVoicePlayer>)[cls alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path] error:NULL];
    [voicePlayer setDelegate:self];
    if(![voicePlayer play]) { [self stopVoicePlayback]; [self setStatus:OCT(@"系统无法播放此语音",@"Cannot play voice message")];return; }
    playingVoice=[path copy];
    playingVoiceChat=number(chat);playingVoiceSeq=seq;
    if(seq>0 && playingVoiceChat){
        for(UITableViewCell *cell in [table visibleCells]){
            OCVoiceMeter *m=(OCVoiceMeter *)[cell viewWithTag:398];
            if([m isKindOfClass:[OCVoiceMeter class]] && !m.hidden && m->cid==playingVoiceChat && m->seq==seq){
                activeMeter=[m retain];[activeMeter showPlaying:YES progress:0];break;
            }
        }
        if([(id)voicePlayer respondsToSelector:@selector(currentTime)] && [(id)voicePlayer respondsToSelector:@selector(duration)]){
            // Default-mode timers pause while a table is dragging/decelerating.
            // Keep the progress bar updating in tracking mode as well.
            playbackTimer=[NSTimer timerWithTimeInterval:devicePolicy.tier?.12:.20 target:self selector:@selector(voiceProgressTick:) userInfo:nil repeats:YES];
            [[NSRunLoop mainRunLoop] addTimer:playbackTimer forMode:NSRunLoopCommonModes];
        }
    }
    [self setStatus:OCT(@"正在播放语音",@"Playing voice message")];
}
- (void)playLocalMovie:(NSString *)path {
    if([[@"wav m4a aac mp3" componentsSeparatedByString:@" "] containsObject:[[path pathExtension] lowercaseString]]) { [self playVoice:path sequence:0];return; }
    [self stopVoicePlayback];
    if(moviePlayer) return;
    moviePlayer=[[MPMoviePlayerController alloc] initWithContentURL:[NSURL fileURLWithPath:path]];
    if(!moviePlayer) { [self notify:OCT(@"系统无法播放此视频",@"Cannot play this video") message:nil]; return; }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(movieFinished:) name:MPMoviePlayerPlaybackDidFinishNotification object:moviePlayer];
    [moviePlayer play];
}
- (void)askDownload {
    if(downloadingFile) {
        if(expected>32LL*1024*1024) { [self notify:OCT(@"文件超过 32 MB",@"File exceeds 32 MB") message:fileSize(expected)]; return; }
        [self confirm:[NSString stringWithFormat:@"%@\n%@",downloadName,
            expected>0?fileSize(expected):OCT(@"服务器未提供大小，最多下载 32 MB。",@"Size unknown. Download limit 32 MB.")] action:OCT(@"下载文件",@"Download file") tag:46];
        return;
    }
    if(downloadingVoice) { [self setStatus:OCT(@"语音超过 2 MB",@"Voice exceeds 2 MB")];return; }
    if(downloadingMovie) {
        if(expected>32LL*1024*1024) { [self notify:OCT(@"视频超过 32 MB",@"Video exceeds 32 MB") message:fileSize(expected)]; return; }
        [self confirm:expected>0?[NSString stringWithFormat:OCT(@"视频大小 %@，下载后播放？",@"Video %@. Download and play?"),fileSize(expected)]:OCT(@"服务器未提供大小，最多下载 32 MB。",@"Size unknown. Download limit 32 MB.")
            action:OCT(@"下载",@"Download") tag:46];
        return;
    }
    if(expected>8*1024*1024) {
        if([self useChatThumb])return;
        if(viewingMomentImage) { [self useMomentThumb:OCT(@"原图超出预览上限",@"Original too large to preview")]; return; }
        [self setStatus:[NSString stringWithFormat:OCT(@"图片 %@ · 超过 8 MB 限制",@"Image %@ · Over 8 MB"),fileSize(expected)]];
        return;
    }
    [self setStatus:[NSString stringWithFormat:OCT(@"正在下载图片 · %@",@"Downloading · %@"),fileSize(expected)]];
    [self downloadImage];
}
- (void)downloadImage {
    receivedBytes=0; lastProgressBytes=0;
    [self startTransfer:NO];
}
- (NSString *)partFile { return [destination stringByAppendingString:@".part"]; }
- (void)finishTransfer:(NSString *)failure {
    [transfer cancel];
    [transfer release]; transfer=nil;
    if(!failure && transferBuffer && [transferBuffer length] && output) {
        @try { [output writeData:transferBuffer]; }
        @catch(NSException *e) { failure=OCT(@"写入失败，请检查空间",@"Write failed. Check free space."); }
    }
    [transferBuffer release]; transferBuffer=nil;
    if(failure && ([failure isEqual:OCT(@"媒体请求失败",@"Media request failed")] || [failure isEqual:OCT(@"下载失败，请重试",@"Download failed. Retry.")]) && !usedFallback && [fallbackURL host]) {
        usedFallback=YES;
        [imageURL release]; imageURL=[fallbackURL retain];
        [output closeFile]; [output release]; output=nil;
        if(!checkingSize)unlink([[self partFile] fileSystemRepresentation]);
        receivedBytes=lastProgressBytes=0;
        [self startTransfer:checkingSize];
        return;
    }
    [output closeFile];
    [output release]; output=nil;
    [self setBusy:NO];
    if(failure && mediaKey)[mediaLinks removeObjectForKey:mediaKey];
    if(checkingSize) { [self askDownload]; return; }
    if(failure || !receivedBytes || (expected>0 && receivedBytes!=expected) ||
       rename([[self partFile] fileSystemRepresentation],[destination fileSystemRepresentation])!=0) {
        unlink([[self partFile] fileSystemRepresentation]);
        if([self useChatThumb])return;
        if(viewingMomentImage) [self useMomentThumb:failure ?: OCT(@"媒体下载不完整",@"Incomplete download")];
        else [self setStatus:downloadingVoice?OCT(@"语音下载失败",@"Voice download failed"):(failure ?: OCT(@"媒体下载不完整",@"Incomplete download"))];
        return;
    }
    [bitmapFailures removeObject:destination];
    [self presentDownloadedMedia];
}
- (void)connection:(NSURLConnection *)conn didReceiveResponse:(NSURLResponse *)response {
    if(ocUpdateConnection && conn==ocUpdateConnection){ocUpdateConnectionResponse(conn,response);return;}
    if(conn!=transfer) return;
    if(![response isKindOfClass:[NSHTTPURLResponse class]] || [(NSHTTPURLResponse *)response statusCode]!=200) { [self finishTransfer:OCT(@"媒体请求失败",@"Media request failed")]; return; }
    long long length=[response expectedContentLength];
    if(checkingSize) { expected=length; return; }
    if(length>(downloadingVoice?2097152:((downloadingMovie || downloadingFile)?32LL*1024*1024:8388608)) || (expected>0 && length>expected)) { [self finishTransfer:OCT(@"大小发生变化，请重试",@"Size changed. Try again.")]; return; }
    if(length>0 && expected<=0) expected=length;
    NSString *part=[self partFile];
    if(![[NSFileManager defaultManager] createFileAtPath:part contents:nil attributes:nil]) {
        [self finishTransfer:OCT(@"无法创建文件",@"Cannot create file")]; return;
    }
    chmod([part fileSystemRepresentation],0600);
    output=[[NSFileHandle fileHandleForWritingAtPath:part] retain];
    if(!output) [self finishTransfer:OCT(@"无法保存图片",@"Cannot save image")];
    else { [transferBuffer release]; transferBuffer=[[NSMutableData alloc] init]; }
}
- (void)connection:(NSURLConnection *)conn didReceiveData:(NSData *)data {
    if(ocUpdateConnection && conn==ocUpdateConnection){ocUpdateConnectionData(data);return;}
    if(conn!=transfer || checkingSize) return;
    receivedBytes+=[data length];
    if(receivedBytes>(downloadingVoice?2097152:((downloadingMovie || downloadingFile)?32LL*1024*1024:8388608)) || (expected>0 && receivedBytes>expected)) { [self finishTransfer:OCT(@"媒体超过大小限制",@"Media size limit exceeded")]; return; }
    if(!output || !transferBuffer) { [self finishTransfer:OCT(@"无法保存图片",@"Cannot save image")]; return; }
    [transferBuffer appendData:data];
    if([transferBuffer length]>=65536) {
        @try { [output writeData:transferBuffer]; [transferBuffer setLength:0]; }
        @catch(NSException *e) { [self finishTransfer:OCT(@"写入失败，请检查空间",@"Write failed. Check free space.")]; return; }
    }
    if(receivedBytes-lastProgressBytes>=262144 || (expected>0 && receivedBytes>=expected)) {
        lastProgressBytes=receivedBytes;
        [self setStatus:[NSString stringWithFormat:OCT(@"已下载 %@ / %@",@"Downloaded %@ / %@"),fileSize(receivedBytes),fileSize(expected)]];
    }
}
- (void)connection:(NSURLConnection *)conn didFailWithError:(NSError *)error {
    if(ocUpdateConnection && conn==ocUpdateConnection){ocUpdateConnectionFailed();return;}
    if(conn==transfer) [self finishTransfer:OCT(@"下载失败，请重试",@"Download failed. Retry.")];
}
- (void)connectionDidFinishLoading:(NSURLConnection *)conn {
    if(ocUpdateConnection && conn==ocUpdateConnection){ocUpdateConnectionFinished();return;}
    if(conn==transfer) [self finishTransfer:nil];
}
- (NSCachedURLResponse *)connection:(NSURLConnection *)c willCacheResponse:(NSCachedURLResponse *)r { return nil; }
- (UIViewController *)mediaPage:(NSString *)title view:(UIView *)view {
    UIViewController *controller=[[[OCContentPage alloc] init] autorelease];
    controller.title=title;
    controller.view=view;
    return controller;
}
- (void)presentMediaPage:(UIViewController *)root { [self presentMediaPage:root from:photoPresenter]; }
- (void)presentMediaPage:(UIViewController *)root from:(UIViewController *)host {
    [self presentMediaPage:root from:host animated:ocMotion];
}
- (void)presentMediaPage:(UIViewController *)root from:(UIViewController *)host animated:(BOOL)animated {
    if(!host || mediaNavigation) return;
    if(tabletLayout && detailOverlay)host=photoPresenter;
    if(host.modalViewController)return;
    mediaPresenter=[host retain];
    mediaNavigation=[[OCNavigation alloc] initWithRootViewController:root];
#if OC_MODERN_SDK
    if(tabletLayout)mediaNavigation.modalPresentationStyle=previewPanel?UIModalPresentationFullScreen:UIModalPresentationFormSheet;
#endif
    [mediaPresenter presentModalViewController:mediaNavigation animated:(animated && ocMotion)];
}
- (void)dismissMediaPage { [self dismissMediaPageAnimated:ocMotion]; }
- (void)dismissMediaPageAnimated:(BOOL)animated {
    if(!mediaNavigation) return;
    [mediaPresenter dismissModalViewControllerAnimated:(animated && ocMotion)];
    [mediaNavigation autorelease]; mediaNavigation=nil;
    [mediaPresenter release]; mediaPresenter=nil;
    bitmapScanNeeded=YES;[self scheduleMedia];
}
- (void)showPhotoViewer:(OCPhotoPage *)viewer from:(UIViewController *)source {
    if(transitioningPage || mediaNavigation || photoPicker || previewPanel)return;
    // Only the tablet root owns full-screen rotation. The embedded detail
    // stack stays in place, including its Back item and scroll offset.
    UIViewController *host=tabletLayout?photoPresenter:source;
    if(!host || host.modalViewController)return;
    viewer.navigationItem.leftBarButtonItem=ocCloseButton(self,@selector(closeImage));
    previewPanel=viewer.view;
    [self presentMediaPage:viewer from:host];
    if(!mediaNavigation)previewPanel=nil;
}
- (void)closeImage {
    if(!previewPanel) return;
    previewPanel=nil;
    [self dismissMediaPage];
}
- (void)presentImage {
    BOOL detail=viewingMomentImage;
    viewingMomentImage=NO;
    [momentImageID release];momentImageID=nil;
    BOOL visible=[self photoSourceVisible];
    [photoSource release];photoSource=nil;
    NSString *fallback=[photoFallback autorelease];photoFallback=nil;
    if(!visible || transitioningPage)return;
    BOOL serviceImage=[detailNavigation.topViewController isKindOfClass:[OCServicePage class]];
    if(detail && (!detailNavigation || (!showingMoments && !showingForwardRecord && !serviceImage)))return;
    UIImage *picture=previewPicture(destination);
    BOOL reduced=[destination hasSuffix:@"-thumb"];
    if(!picture && !reduced && fallback){
        picture=previewPicture(fallback);
        if(picture){reduced=YES;[destination release];destination=[fallback copy];}
    }
    if(!picture){
        [self notify:OCT(@"图片暂不可查看",@"Preview unavailable") message:OCT(@"图片过大、损坏或格式不受支持",@"Image too large, damaged or unsupported")];
        return;
    }
    [bitmapFailures removeObject:destination];
    OCPhotoPage *viewer=[[[OCPhotoPage alloc] init] autorelease];
    viewer.title=reduced?OCT(@"缩略图",@"Thumbnail"):OCT(@"图片",@"Photo");
    viewer.view=photoSurface(picture);
    if(!detail || (serviceImage && [(OCServicePage *)detailNavigation.topViewController isEmojiPlaza])){
        viewer.navigationItem.rightBarButtonItem=[[[UIBarButtonItem alloc] initWithTitle:OCT(@"收藏表情",@"Favorite") style:UIBarButtonItemStyleBordered target:self action:@selector(favoritePreview)] autorelease];
    }
    [self showPhotoViewer:viewer from:(detail || showingSearch)?detailNavigation:photoPresenter];
    if(!detail)[self setStatus:reduced?OCT(@"缩略图",@"Thumbnail"):OCT(@"图片已下载",@"Image saved")];
}
- (NSString *)stickerPath {
    return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"stickers-%lld.plist",uid]];
}
- (void)favoritePreview {
    if(!uid || !destination || !previewableFile(destination)) return;
    NSMutableArray *files=[NSMutableArray arrayWithArray:[NSArray arrayWithContentsOfFile:[self stickerPath]] ?: [NSArray array]];
    NSString *file=[destination lastPathComponent];
    if(![files containsObject:file]) [files insertObject:file atIndex:0];

    if(saveCache(files,[self stickerPath])) [self showMediaNotice:OCT(@"已收藏表情",@"Added to favorites")];
}
- (void)showMediaNotice:(NSString *)message {
    [self notify:message message:nil];
}
- (void)chatAttachments {
    if(attachmentMenuOpen || !chat || mediaNavigation || photoPicker || selectedMessages) return;
    [self dismissComposerKeyboard];
    UIActionSheet *sheet=[[UIActionSheet alloc] initWithTitle:nil delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:OCT(@"图片与表情",@"Photos & stickers"),OCT(@"视频与文件",@"Videos & files"),OCT(@"分享名片",@"Share card"),OCT(@"发红包",@"Send red packet"),nil];
    if([[self pasteText] length]) [sheet addButtonWithTitle:OCT(@"粘贴消息",@"Paste")];
    sheet.cancelButtonIndex=[sheet addButtonWithTitle:OCT(@"取消",@"Cancel")];
    sheet.tag=15;
    attachmentMenuOpen=YES;
    [self showDismissibleChatSheet:sheet]; [sheet release];
}
- (void)attachmentDown {
    [self cancelAttachmentHold];
    [self performSelector:@selector(chatAttachments) withObject:nil afterDelay:.38];
}
- (void)attachmentUp {
    [self cancelAttachmentHold];
    [self chatAttachments];
}
- (void)cancelAttachmentHold {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(chatAttachments) object:nil];
}
- (void)hideAttachmentMenu { [self cancelAttachmentHold]; }
- (UISegmentedControl *)attachmentTabs:(NSString *)first other:(NSString *)second action:(SEL)selector {
    UISegmentedControl *tabsView=[[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:first,second,nil]] autorelease];
    tabsView.segmentedControlStyle=UISegmentedControlStyleBar;
    tabsView.frame=CGRectMake(0,0,132,30);tabsView.selectedSegmentIndex=0;
    [tabsView addTarget:self action:selector forControlEvents:UIControlEventValueChanged];
    return tabsView;
}
- (UIBarButtonItem *)otherAlbums {
    return [[[UIBarButtonItem alloc] initWithTitle:OCT(@"其他相簿",@"Albums") style:UIBarButtonItemStyleBordered target:self action:@selector(openSystemAlbums)] autorelease];
}
- (void)switchAlbum:(UISegmentedControl *)selector {
    if(!albumPanel || albumForDraft || !chat || !mediaNavigation)return;
    BOOL stickers=selector.selectedSegmentIndex==1;
#if !OC_MODERN_SDK
    mediaNavigation.topViewController.navigationItem.rightBarButtonItem=stickers?nil:[self otherAlbums];
#endif
    albumGrid.hidden=stickers;
    if(stickers) {
        [albumSpinner stopAnimating];
        if(!stickerPanel) {
            editingStickers=NO;stickerPanel=albumPanel;
            [stickerChoices release];stickerChoices=[[NSArray arrayWithContentsOfFile:[self stickerPath]] retain];
            [self renderStickerGrid];
        }
    } else if(!albumFiles)[albumSpinner startAnimating];
    [[albumPanel viewWithTag:806] setHidden:!stickers];
}
- (void)closeFreshAlbum {
    profileImageMode=0;emojiMode=0;[emojiPaths release];emojiPaths=nil;[emojiDraft release];emojiDraft=nil;
    if(stickerPanel==albumPanel) { stickerLimit=24;stickerPanel=nil; [stickerChoices release];stickerChoices=nil; }
    albumScanGeneration++;
    if(albumPanel) [self dismissMediaPage];
    albumPanel=nil; albumGrid=nil; albumSpinner=nil; albumForDraft=NO;
    [albumFiles release]; albumFiles=nil;
    [albumSelection release]; albumSelection=nil;
}
- (void)openSystemAlbums {
    if(emojiMode || chat || (albumForDraft && momentDraft)) [self choosePhotoSource:UIImagePickerControllerSourceTypePhotoLibrary];
}
- (void)openFreshAlbum { [self openFreshAlbumForDraft:NO]; }
- (void)openFreshAlbumForDraft:(BOOL)draft {
    if(mediaNavigation || photoPicker || (!emojiMode && (draft?!momentDraft:!chat))) return;
    if(draft) [momentDraft resignFirstResponder]; else [self composerResign];
#if OC_MODERN_SDK
    if(draft){
        // This editor is already on a navigation stack. Present just the native picker.
        if(!draftPhotoGrid.window || [draftPhotos count]>=9)return;
        pickerForDraft=YES;
        ++draftPickGeneration;
        [self choosePhotoSource:UIImagePickerControllerSourceTypePhotoLibrary];
        if(!photoPicker)pickerForDraft=NO;
        return;
    }
#endif
    albumScanGeneration++;
    albumForDraft=draft;
    albumPanel=[[[UIView alloc] initWithFrame:screen.bounds] autorelease];
    albumPanel.backgroundColor=[UIColor groupTableViewBackgroundColor];
    UIViewController *page=[self mediaPage:OCT(@"相册",@"Photos") view:albumPanel];
    UIBarButtonItem *cancel=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(closeFreshAlbum)];
    page.navigationItem.leftBarButtonItem=cancel;
#if !OC_MODERN_SDK
    page.navigationItem.rightBarButtonItem=[self otherAlbums];
#endif
    if(emojiMode==2){
        page.title=OCT(@"选择图片",@"Select photos");
        page.navigationItem.rightBarButtonItem=[[[UIBarButtonItem alloc] initWithTitle:OCT(@"添加",@"Add") style:UIBarButtonItemStyleDone target:self action:@selector(importSelectedEmoji)] autorelease];
        page.navigationItem.rightBarButtonItem.enabled=NO;
    }else if(profileImageMode)page.title=profileImageMode==1?OCT(@"更换头像",@"Change photo"):OCT(@"更换背景",@"Change cover");
    else if(emojiMode==1)page.title=OCT(@"选择投稿图片",@"Choose a sticker");
    else if(!draft)page.navigationItem.titleView=[self attachmentTabs:OCT(@"图片",@"Photo") other:OCT(@"表情",@"Stickers") action:@selector(switchAlbum:)];
    [cancel release];
#if OC_MODERN_SDK
    OCPhotoGrid *choices=[[[OCPhotoGrid alloc] initWithFrame:albumPanel.bounds] autorelease];
    albumGrid=choices;
    page.navigationItem.rightBarButtonItem=nil;
    UIButton *choose=button(CGRectZero,OCT(@"从相册选择照片",@"Choose from Photos"),self,@selector(openSystemAlbums));
    choose.tag=OCAlbumChooseTag;
    [choices addSubview:choose];
#else
    albumGrid=[[[UIScrollView alloc] initWithFrame:albumPanel.bounds] autorelease];
    albumSpinner=[[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray] autorelease];
    albumSpinner.center=CGPointMake(160,108);
#endif
    albumGrid.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    [albumPanel addSubview:albumGrid];
    if(albumSpinner){[albumPanel addSubview:albumSpinner];[albumSpinner startAnimating];}
    [self presentMediaPage:page from:(draft || emojiMode)?[detailNavigation topViewController]:photoPresenter];
    if(!mediaNavigation){[self closeFreshAlbum];return;}
#if OC_MODERN_SDK
    [choices configureCount:0 more:NO];
#else
    [NSThread detachNewThreadSelector:@selector(scanAlbum:) toTarget:self withObject:[NSNumber numberWithUnsignedInteger:albumScanGeneration]];
#endif
}
- (void)scanAlbum:(NSNumber *)generation {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSArray *files=savedPhotoFiles();
    NSMutableArray *result=[NSMutableArray arrayWithCapacity:MIN(24,[files count])];
    for(NSUInteger i=0;i<MIN(24,[files count]);i++) {
        NSString *path=[[files objectAtIndex:i] objectForKey:@"path"];
        NSString *sidecar=[[path stringByDeletingPathExtension] stringByAppendingPathExtension:@"THM"];
        NSString *preview=imageWithinLimit(sidecar,640,160000)?sidecar:nil;
        if(!preview && i<6 && imageWithinLimit(path,640,420000)) preview=path;
        if(preview) [result addObject:[NSDictionary dictionaryWithObjectsAndKeys:path,@"path",preview,@"preview",nil]];
        else [result addObject:[NSDictionary dictionaryWithObject:path forKey:@"path"]];
    }
    [self performSelectorOnMainThread:@selector(albumReady:) withObject:[NSArray arrayWithObjects:generation,result,nil] waitUntilDone:YES];
    [pool drain];
}
- (void)albumReady:(NSArray *)event {
    if(!albumPanel || albumScanGeneration!=number([event objectAtIndex:0])) return;
    [albumSpinner stopAnimating];
    [albumFiles release]; albumFiles=[[event objectAtIndex:1] retain];
    NSUInteger count=[albumFiles count];
    if(!count && emojiMode!=2) {
        UIView *notice=backgroundHint(OCT(@"暂无最近照片，请打开其他相簿",@"No recent photos. Try Albums."));
        [albumGrid addSubview:notice];
        return;
    }
    for(NSUInteger i=0;i<count;i++) {
        NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
        NSString *preview=[[albumFiles objectAtIndex:i] objectForKey:@"preview"];
        UIImage *picture=preview?[UIImage imageWithContentsOfFile:preview]:nil;
        UIButton *tile=button(CGRectMake(6+i%4*78,6+i/4*78,74,74),picture?nil:OCT(@"查看",@"View"),self,@selector(selectAlbumPhoto:));
        tile.tag=(NSInteger)i+1;
        if(picture) {
            UIImageView *view=[[[UIImageView alloc] initWithFrame:CGRectMake(3,3,68,68)] autorelease];
            view.userInteractionEnabled=NO; view.contentMode=UIViewContentModeScaleAspectFit;
            view.image=picture; [tile addSubview:view];
        }
        [albumGrid addSubview:tile];
        [pool drain];
    }
    CGFloat end=12+((count+3)/4)*78;
    if(emojiMode==2){
        UIButton *other=button(CGRectMake(8,end,304,40),OCT(@"从其他相簿添加",@"Add from another album"),self,@selector(openSystemAlbums));
        [albumGrid addSubview:other];end+=54;
    }
    albumGrid.contentSize=CGSizeMake(320,end);
    if(emojiMode)[self performSelector:@selector(fillAlbumTile:) withObject:[NSArray arrayWithObjects:albumGrid,[NSNumber numberWithInt:0],nil] afterDelay:.02];
}
- (void)fillAlbumTile:(NSArray *)step {
    if([step objectAtIndex:0]!=albumGrid || !emojiMode || !albumPanel.userInteractionEnabled)return;
    NSUInteger next=number([step objectAtIndex:1]);
    while(next<[albumFiles count]){
        NSDictionary *entry=[albumFiles objectAtIndex:next++];
        if([entry objectForKey:@"preview"])continue;
        UIButton *tile=(UIButton *)[albumGrid viewWithTag:next];
        NSString *file=field(entry,@"path");
        if(tile && imageWithinLimit(file,3000,4000000)){
            UIImage *image=[UIImage imageWithContentsOfFile:file];
            if(image){[tile setTitle:nil forState:UIControlStateNormal];[self addStickerThumb:image to:tile];}
        }
        [self performSelector:@selector(fillAlbumTile:) withObject:[NSArray arrayWithObjects:albumGrid,[NSNumber numberWithUnsignedInteger:next],nil] afterDelay:.025];break;
    }
}
- (void)selectAlbumPhoto:(UIButton *)tile {
    NSUInteger index=(NSUInteger)(tile.tag-1);
    if(index>=[albumFiles count]) return;
    NSString *path=[[albumFiles objectAtIndex:index] objectForKey:@"path"];
    if(emojiMode==2){
        BOOL selected=[emojiPaths containsObject:path];
        if(selected)[emojiPaths removeObject:path];else [emojiPaths addObject:path];
        tile.selected=!selected;
        tile.backgroundColor=selected?[UIColor clearColor]:[UIColor colorWithRed:.19 green:.43 blue:.77 alpha:1];
        UIViewController *page=mediaNavigation.topViewController;
        page.title=[emojiPaths count]?[NSString stringWithFormat:OCT(@"已选 %u 张",@"%u selected"),(unsigned)[emojiPaths count]]:OCT(@"选择图片",@"Select photos");
        page.navigationItem.rightBarButtonItem.enabled=[emojiPaths count]>0;
        return;
    }
    UIImage *image=imageWithinLimit(path,3000,4000000)?[UIImage imageWithContentsOfFile:path]:nil;
    if(!image) { [self showMediaNotice:OCT(@"无法打开这张照片",@"Cannot open photo")]; return; }
    if(emojiMode==1){[self finishAlbumPhoto:image];return;}
    [albumSelection release]; albumSelection=[image retain];
    UIView *preview=[[[UIView alloc] initWithFrame:albumPanel.bounds] autorelease];
    preview.backgroundColor=[UIColor blackColor];
    UIImageView *view=[[[UIImageView alloc] initWithFrame:preview.bounds] autorelease];
    view.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    view.image=albumSelection; view.contentMode=UIViewContentModeScaleAspectFit;
    [preview addSubview:view];
    UIViewController *page=[self mediaPage:OCT(@"预览",@"Preview") view:preview];
    UIBarButtonItem *sendPhoto=[[UIBarButtonItem alloc] initWithTitle:profileImageMode?OCT(@"使用",@"Use"):albumForDraft?OCT(@"添加",@"Add"):OCT(@"发送",@"Send") style:UIBarButtonItemStyleDone target:self action:@selector(sendAlbumSelection)];
    page.navigationItem.rightBarButtonItem=sendPhoto;
    [sendPhoto release];
    [mediaNavigation pushViewController:page animated:ocMotion];
}
- (void)sendAlbumSelection {
    if(!albumSelection || busy || (!profileImageMode && (albumForDraft?!momentDraft:!chat))) return;
    UIImage *image=[[albumSelection retain] autorelease];
    [self finishAlbumPhoto:image];
}
- (void)recordPickerStage:(NSString *)stage {
    NSString *line=[NSString stringWithFormat:@"%@ %@ count=%lu picker=%d media=%d visible=%d enabled=%d",
        [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"],stage,(unsigned long)[draftPhotos count],
        photoPicker!=nil,mediaNavigation!=nil,draftPhotoGrid.window!=nil,detailNavigation.view.userInteractionEnabled];
    [line writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/draft-picker.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
- (void)choosePhotoSource:(UIImagePickerControllerSourceType)source {
    if(photoPicker || ![UIImagePickerController isSourceTypeAvailable:source]) { [self showMediaNotice:OCT(@"相册不可用",@"Photos unavailable")]; return; }
    [self composerResign];
    photoPicker=[[UIImagePickerController alloc] init];
    photoPicker.delegate=self;
    photoPicker.sourceType=source;
    pickerHost=mediaNavigation ?: photoPresenter;
#if OC_MODERN_SDK
    if(pickerForDraft){
        pickerHost=detailNavigation;
        [self recordPickerStage:@"opening"];
    }
    if(tabletLayout && source!=UIImagePickerControllerSourceTypeCamera){
        Class popoverClass=NSClassFromString(@"UIPopoverController");
        albumPopover=[[popoverClass alloc] initWithContentViewController:photoPicker];
        if(!albumPopover){[self imagePickerControllerDidCancel:photoPicker];return;}
        albumPopover.delegate=self;
        UIView *host=pickerHost.view;
        UIView *tile=pickerForDraft?[draftPhotoGrid viewWithTag:700+[draftPhotos count]]:[albumGrid viewWithTag:OCAlbumChooseTag];
        if(!host.window || !tile.window || tile.window!=host.window){
            [self imagePickerControllerDidCancel:photoPicker];return;
        }
        CGRect anchor=CGRectIntersection([tile convertRect:tile.bounds toView:host],host.bounds);
        if(CGRectIsNull(anchor) || CGRectIsEmpty(anchor)){[self imagePickerControllerDidCancel:photoPicker];return;}
        [albumPopover presentPopoverFromRect:anchor inView:host permittedArrowDirections:UIPopoverArrowDirectionAny animated:ocMotion];
        return;
    }
#endif
    [pickerHost presentModalViewController:photoPicker animated:ocMotion];
}
#if OC_MODERN_SDK
- (void)popoverControllerDidDismissPopover:(UIPopoverController *)controller {
    if(controller==albumPopover)[self imagePickerControllerDidCancel:photoPicker];
}
- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary *)info {
    UIImage *photo=[info objectForKey:UIImagePickerControllerOriginalImage];
    if(!photo){[self imagePickerControllerDidCancel:picker];return;}
    [self imagePickerController:picker didFinishPickingImage:photo editingInfo:info];
}
#endif
- (void)endPhotoPicker:(UIImagePickerController *)picker {
    photoPicker.delegate=nil;
    UIViewController *host=pickerHost;
    pickerHost=nil;
    [photoPicker autorelease];photoPicker=nil;
    pickerForDraft=NO;
#if OC_MODERN_SDK
    if(albumPopover){
        albumPopover.delegate=nil;
        if(albumPopover.popoverVisible)[albumPopover dismissPopoverAnimated:NO];
        [albumPopover autorelease];albumPopover=nil;
        return;
    }
#endif
    // Do not start a second animated dismissal while UIKit still owns this transition.
    if(host.modalViewController==picker)[host dismissModalViewControllerAnimated:NO];
    else if(picker.parentViewController)[picker.parentViewController dismissModalViewControllerAnimated:NO];
    // The old overlay is hosted directly by the window and can be left
    // behind the root view when the system restores the presenting view.
    if(host==detailNavigation && detailOverlay && !tabletLayout && !host.modalViewController){
        if(host.view.superview!=window)[window addSubview:host.view];
        else [window bringSubviewToFront:host.view];
        host.view.frame=screen.frame;
        [host.view layoutIfNeeded];
    }
}
- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    if(!picker || picker!=photoPicker)return;
    BOOL draft=pickerForDraft;
    [self endPhotoPicker:picker];
    if(draft)[self recordPickerStage:@"cancelled"];
}
- (void)appendDraftPhoto:(UIImage *)image {
    if(!momentDraft || !draftPhotoGrid || [draftPhotos count]>=9 || draftSubmitting)return;
    [self recordPickerStage:@"converting"];
    NSDictionary *payload=[self payloadForPhoto:image draft:YES];
    if(!payload || ![payload objectForKey:@"tile"]){
        [self recordPickerStage:@"conversion-failed"];return;
    }
    [draftPhotos addObject:payload];
    [self renderDraftPhotoGrid];
    [self recordPickerStage:@"ready"];
}
- (void)finishDraftSelection:(NSArray *)selection {
    if(number([selection objectAtIndex:1])!=draftPickGeneration || !momentDraft || !draftPhotoGrid)return;
    [self appendDraftPhoto:[selection objectAtIndex:0]];
}
- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingImage:(UIImage *)image editingInfo:(NSDictionary *)info {
    if(!picker || picker!=photoPicker)return;
    if(!image){[self imagePickerControllerDidCancel:picker];return;}
    BOOL draft=pickerForDraft;
    NSArray *selection=[NSArray arrayWithObjects:image,[NSNumber numberWithUnsignedInteger:draft?draftPickGeneration:albumScanGeneration],nil];
    [self endPhotoPicker:picker];
    if(draft){
        [self recordPickerStage:@"selected"];
        [self performSelector:@selector(finishDraftSelection:) withObject:selection afterDelay:0];
    } else if(albumPanel)[self performSelector:@selector(finishPickedAlbumPhoto:) withObject:selection afterDelay:0];
    else [self sendPhotoImage:image];
}
- (void)finishPickedAlbumPhoto:(NSArray *)selection {
    if(albumPanel && albumScanGeneration==number([selection objectAtIndex:1]))[self finishAlbumPhoto:[selection objectAtIndex:0]];
}
- (void)finishAlbumPhoto:(UIImage *)image {
    if(!albumPanel) return;
    if(profileImageMode){
        if(!token || busy || uid!=number(detailUser))return;
        if(profileImageMode==1){
            CGFloat edge=MIN(image.size.width,image.size.height);if(edge<=0)return;
            CGFloat side=MIN(edge,320);UIGraphicsBeginImageContext(CGSizeMake(side,side));
            [image drawInRect:CGRectMake((edge-image.size.width)*side/(2*edge),(edge-image.size.height)*side/(2*edge),image.size.width*side/edge,image.size.height*side/edge)];
            image=UIGraphicsGetImageFromCurrentImageContext();UIGraphicsEndImageContext();
        }
        NSDictionary *photo=[self payloadForPhoto:image draft:NO];if(!photo)return;
        NSString *method=profileImageMode==1?@"local.avatar":@"local.cover";
        [self closeFreshAlbum];[self request:method params:photo];return;
    }
    if(emojiMode==1){
        NSDictionary *payload=[self payloadForPhoto:image draft:NO];if(!payload || busy)return;
        [emojiDraft release];emojiDraft=[payload copy];
        [self openContactForm:[NSNumber numberWithInt:10]];return;
    }
    if(emojiMode==2){
        [emojiPaths addObject:image];[self importSelectedEmoji];return;
    }
    if(albumForDraft) {
        NSUInteger previous=[draftPhotos count];
        [self appendDraftPhoto:image];
        if([draftPhotos count]>previous)[self closeFreshAlbum];
    } else {
        [self closeFreshAlbum];
        [self sendPhotoImage:image];
    }
}
- (void)sendPhotoImage:(UIImage *)image { [self sendPhotoImage:image sticker:NO]; }
- (void)sendPhotoImage:(UIImage *)image sticker:(BOOL)sticker {
    if(busy || !chat) return;
    NSDictionary *payload=[self payloadForPhoto:image draft:NO sticker:sticker];
    if(!payload) return;
    NSMutableDictionary *params=[NSMutableDictionary dictionaryWithDictionary:payload];
    [params setObject:chat forKey:@"chat_id"];
    [params setObject:pendingID() forKey:@"random_id"];
    [self queueChatItem:params];
}
- (NSDictionary *)payloadForPhoto:(UIImage *)image draft:(BOOL)draft {
    return [self payloadForPhoto:image draft:draft sticker:NO];
}
- (NSDictionary *)payloadForPhoto:(UIImage *)image draft:(BOOL)draft sticker:(BOOL)sticker {
    CGSize original=image.size;
    CGImageRef pixels=image.CGImage;
    CGFloat pw=pixels?CGImageGetWidth(pixels):original.width, ph=pixels?CGImageGetHeight(pixels):original.height;
    if(!image || original.width<=0 || original.height<=0 || !OCPhotoFits(pw,ph,devicePolicy.photoPixels)) { [self showMediaNotice:OCT(@"请选择较小的图片",@"Choose a smaller image")]; return nil; }
    CGFloat scale=MIN(1.0,640.0/MAX(original.width,original.height));
    CGSize size=CGSizeMake(MAX(1,(int)(original.width*scale)),MAX(1,(int)(original.height*scale)));
    UIGraphicsBeginImageContext(size);
    [image drawInRect:CGRectMake(0,0,size.width,size.height)];
    UIImage *reduced=UIGraphicsGetImageFromCurrentImageContext();
    NSData *data=reduced?(sticker?UIImagePNGRepresentation(reduced):UIImageJPEGRepresentation(reduced,.72)):nil;
    UIGraphicsEndImageContext();
    if(![data length]){[self showMediaNotice:OCT(@"图片转换失败",@"Conversion failed")];return nil;}
    image=reduced;original=size;
    CGFloat thumbScale=MIN(1.0,320.0/MAX(size.width,size.height));
    CGSize thumbSize=CGSizeMake(MAX(1,(int)(size.width*thumbScale)),MAX(1,(int)(size.height*thumbScale)));
    UIGraphicsBeginImageContext(thumbSize);
    [image drawInRect:CGRectMake(0,0,thumbSize.width,thumbSize.height)];
    NSData *thumbnail=sticker?UIImagePNGRepresentation(UIGraphicsGetImageFromCurrentImageContext()):UIImageJPEGRepresentation(UIGraphicsGetImageFromCurrentImageContext(),.68);
    UIGraphicsEndImageContext();
    if(![data length] || ![thumbnail length]) { [self showMediaNotice:OCT(@"图片转换失败",@"Conversion failed")]; return nil; }
    NSString *folder=[OCDataRoot() stringByAppendingPathComponent:@"Documents"];
    NSMutableDictionary *payload=[NSMutableDictionary dictionaryWithObjectsAndKeys:data,@"data",thumbnail,@"thumbnail",folder,@"folder",[NSNumber numberWithLongLong:uid],@"uid",[NSNumber numberWithInt:(int)size.width],@"width",[NSNumber numberWithInt:(int)size.height],@"height",nil];
    if(sticker){
        [payload setObject:@"image/png" forKey:@"mime"];
        [payload setObject:@"sticker.png" forKey:@"filename"];
        [payload setObject:[NSNumber numberWithInt:1] forKey:@"emoji"];
    }
    if(draft) {
        UIGraphicsBeginImageContext(CGSizeMake(86,86));
        CGFloat tileScale=86.0/MIN(original.width,original.height);
        CGSize tileSize=CGSizeMake(original.width*tileScale,original.height*tileScale);
        [image drawInRect:CGRectMake((86-tileSize.width)/2,(86-tileSize.height)/2,tileSize.width,tileSize.height)];
        UIImage *tile=UIGraphicsGetImageFromCurrentImageContext();
        if(tile) [payload setObject:tile forKey:@"tile"];
        UIGraphicsEndImageContext();
    }
    return payload;
}

- (void)retryEmojiName {
    if(emojiDraft && emojiMode==1 && albumPanel)[self openContactForm:[NSNumber numberWithInt:10]];
}
- (void)chooseEmojiPhotos:(BOOL)batch {
    if(busy || mediaNavigation || photoPicker || transitioningPage || !token)return;
    emojiMode=batch?2:1;
    if(batch)emojiPaths=[[NSMutableArray alloc] init];
    [self openFreshAlbum];
}
- (void)showPlazaFavorites:(UIView *)container {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(holdSticker:) object:heldTile];
    heldTile=nil;stickerHeld=NO;
    if(stickerPanel && editingStickers)[[stickerPanel viewWithTag:806] removeFromSuperview];
    stickerPanel=container;editingStickers=container!=nil;
    [stickerChoices release];stickerChoices=nil;stickerLimit=24;
    if(!container)return;
    stickerChoices=[[NSArray arrayWithContentsOfFile:[self stickerPath]] retain];[self renderStickerGrid];
}
static NSString *localEmojiName(NSData *data,long long account) {
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];CC_SHA256([data bytes],(CC_LONG)[data length],hash);
    char hex[33];for(int i=0;i<16;i++)snprintf(hex+2*i,3,"%02x",hash[i]);
    return [NSString stringWithFormat:@"emoji-%lld-%s.jpg",account,hex];
}
- (void)importSelectedEmoji {
    if(emojiMode!=2 || ![emojiPaths count] || !editingStickers || !albumPanel.userInteractionEnabled)return;
    albumPanel.userInteractionEnabled=NO;
    mediaNavigation.topViewController.navigationItem.leftBarButtonItem.enabled=NO;
    mediaNavigation.topViewController.navigationItem.rightBarButtonItem.enabled=NO;
    importCount=importSkipped=0;[albumSpinner startAnimating];
    [self performSelector:@selector(importNextEmoji) withObject:nil afterDelay:.04];
}
- (void)importNextEmoji {
    if(!albumPanel || emojiMode!=2 || !editingStickers || !token)return;
    if(![emojiPaths count]){
        [self closeFreshAlbum];[self showPlazaFavorites:stickerPanel];
        if(importSkipped)[self notify:[NSString stringWithFormat:OCT(@"已添加 %u 张",@"Added %u"),(unsigned)importCount] message:[NSString stringWithFormat:OCT(@"%u 张重复或无法读取",@"%u duplicates or unreadable"),(unsigned)importSkipped]];
        return;
    }
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    id source=[emojiPaths lastObject];
    UIImage *image=[source isKindOfClass:[UIImage class]]?source:(imageWithinLimit(source,3000,4000000)?[UIImage imageWithContentsOfFile:source]:nil);
    BOOL added=NO;
    if(image){
        NSData *data=[[self payloadForPhoto:image draft:NO] objectForKey:@"data"];
        if([data length]){
            NSString *name=localEmojiName(data,uid);
            if(![stickerChoices containsObject:name]){
                NSString *path=[[OCDataRoot() stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:name];
                if([data writeToFile:path atomically:YES]){
                    chmod([path fileSystemRepresentation],0600);
                    NSMutableArray *list=[NSMutableArray arrayWithArray:stickerChoices ?: [NSArray array]];
                    [list insertObject:name atIndex:0];
                    if(saveCache(list,[self stickerPath])){
                        [stickerChoices release];stickerChoices=[list copy];added=YES;
                    }else unlink([path fileSystemRepresentation]);
                }
            }
        }
    }
    if(added)importCount++;else importSkipped++;
    [emojiPaths removeLastObject];[pool drain];
    [self performSelector:@selector(importNextEmoji) withObject:nil afterDelay:.02];
}
- (void)stickerDown:(UIButton *)tile {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(holdSticker:) object:heldTile];
    heldTile=tile;stickerHeld=NO;
    [self performSelector:@selector(holdSticker:) withObject:tile afterDelay:.6];
}
- (void)stickerCancel:(UIButton *)tile {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(holdSticker:) object:tile];
    heldTile=nil;
}
- (void)holdSticker:(UIButton *)tile {
    NSUInteger i=tile.tag-1;
    if(tile!=heldTile || !editingStickers || !tile.tracking || i>=[stickerChoices count] || !tile.window)return;
    stickerHeld=YES;heldTile=nil;
    [selectedSticker release];selectedSticker=[[stickerChoices objectAtIndex:i] copy];
    UIActionSheet *sheet=[[[UIActionSheet alloc] initWithTitle:OCT(@"从我的收藏中删除？",@"Remove from favorites?") delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") destructiveButtonTitle:OCT(@"删除",@"Delete") otherButtonTitles:nil] autorelease];
    sheet.tag=66;[self showDismissibleChatSheet:sheet];
}
- (void)removeFavorite {
    if(!editingStickers || !selectedSticker || ![stickerChoices containsObject:selectedSticker])return;
    NSMutableArray *list=[NSMutableArray arrayWithArray:stickerChoices];
    [list removeObject:selectedSticker];
    if(!saveCache(list,[self stickerPath])){[self notify:OCT(@"删除失败",@"Delete failed") message:nil];return;}
    if([selectedSticker hasPrefix:[NSString stringWithFormat:@"emoji-%lld-",uid]] && [selectedSticker isEqual:[selectedSticker lastPathComponent]]){
        NSString *path=[[OCDataRoot() stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:selectedSticker];
        unlink([path fileSystemRepresentation]);
    }
    [stickerChoices release];stickerChoices=[list copy];[self renderStickerGrid];
}
- (void)addStickerThumb:(UIImage *)image to:(UIButton *)tile {
            CGFloat ratio=MIN(60.0/MAX(1,image.size.width),60.0/MAX(1,image.size.height));
            CGSize fitted=CGSizeMake(MAX(1,(int)(image.size.width*ratio)),MAX(1,(int)(image.size.height*ratio)));
            UIGraphicsBeginImageContext(fitted);[image drawInRect:CGRectMake(0,0,fitted.width,fitted.height)];
            UIImageView *thumbnail=[[[UIImageView alloc] initWithImage:UIGraphicsGetImageFromCurrentImageContext()] autorelease];
            UIGraphicsEndImageContext();
            thumbnail.frame=CGRectInset(tile.bounds,5,5);
            thumbnail.contentMode=UIViewContentModeScaleAspectFit;
            thumbnail.userInteractionEnabled=NO;
            [tile addSubview:thumbnail];
 }
- (void)moreStickers {
    stickerLimit+=24;[self renderStickerGrid];
}
- (void)renderStickerGrid {
    UIScrollView *old=(UIScrollView *)[stickerPanel viewWithTag:806];
    CGFloat savedOffset=old?old.contentOffset.y:0;
    [old removeFromSuperview];
    OCPhotoGrid *grid=[[[OCPhotoGrid alloc] initWithFrame:stickerPanel.bounds] autorelease];
    grid.tag=806;
    grid.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    if(!stickerLimit)stickerLimit=24;
    NSUInteger count=MIN(stickerLimit,[stickerChoices count]);
    BOOL hasMore=count<[stickerChoices count];
    if(hasMore){
        UIButton *more=button(CGRectZero,OCT(@"加载更多表情",@"Load more stickers"),self,@selector(moreStickers));
        more.tag=OCStickerMoreTag;[grid addSubview:more];
    }
    if(!count) {
        UIView *empty=backgroundHint(editingStickers?OCT(@"点右上角“批量添加”，从相册选择图片",@"Tap Add Photos to select images."):OCT(@"打开聊天图片后，点“收藏表情”即可添加",@"Open a chat photo and tap Favorite."));
        [grid addSubview:empty];
    }
    [stickerPanel addSubview:grid];
    [grid configureCount:count more:hasMore];
    grid.contentOffset=CGPointMake(0,MIN(MAX(0,savedOffset),MAX(0,grid.contentSize.height-grid.bounds.size.height)));
    if(count)[self performSelector:@selector(renderStickerBatch:) withObject:[NSArray arrayWithObjects:grid,[NSNumber numberWithInt:0],nil] afterDelay:.01];
}
- (void)renderStickerBatch:(NSArray *)step {
    OCPhotoGrid *grid=[step objectAtIndex:0];
    if(!stickerPanel || grid.superview!=stickerPanel)return;
    NSUInteger start=number([step objectAtIndex:1]);
    NSString *folder=[OCDataRoot() stringByAppendingPathComponent:@"Documents"];
    if(!stickerLimit)stickerLimit=24;
    NSUInteger count=MIN(stickerLimit,[stickerChoices count]);
    for(NSUInteger i=start;i<MIN(start+3,count);i++) {
        NSString *path=[folder stringByAppendingPathComponent:[stickerChoices objectAtIndex:i]];
        NSAutoreleasePool *tilePool=[[NSAutoreleasePool alloc] init];
        UIImage *image=safeImageFile(path)?[UIImage imageWithContentsOfFile:path]:nil;
        UIButton *tile=button([grid tileFrame:i],image?nil:OCT(@"已移除",@"Removed"),self,@selector(selectSticker:));
        tile.tag=(NSInteger)i+1;
        if(image) {
            [self addStickerThumb:image to:tile];
        }
        tile.enabled=editingStickers || image!=nil;
        if(editingStickers){
            [tile addTarget:self action:@selector(stickerDown:) forControlEvents:UIControlEventTouchDown];
            [tile addTarget:self action:@selector(stickerCancel:) forControlEvents:UIControlEventTouchCancel|UIControlEventTouchDragExit|UIControlEventTouchUpOutside];
        }
        [grid addSubview:tile];[tilePool drain];
    }
    if(start+3<count)[self performSelector:@selector(renderStickerBatch:) withObject:[NSArray arrayWithObjects:grid,[NSNumber numberWithUnsignedInteger:start+3],nil] afterDelay:.01];
}
- (void)selectSticker:(UIButton *)tile {
    [self stickerCancel:tile];if(editingStickers && stickerHeld)return;
    NSUInteger index=(NSUInteger)(tile.tag-1);
    if(index>=[stickerChoices count]) return;
    [selectedSticker release]; selectedSticker=[[stickerChoices objectAtIndex:index] copy];
    if(editingStickers) {
        NSString *path=[[OCDataRoot() stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:selectedSticker];
        UIImage *picture=safeImageFile(path)?[UIImage imageWithContentsOfFile:path]:nil;
        if(!picture){[self notify:OCT(@"图片已移除",@"Photo removed") message:OCT(@"长按可删除这条收藏",@"Hold to remove this favorite")];return;}
        UIImageView *preview=[[[UIImageView alloc] initWithImage:picture] autorelease];
        preview.contentMode=UIViewContentModeScaleAspectFit;preview.backgroundColor=[UIColor blackColor];
        [detailNavigation pushViewController:[self mediaPage:OCT(@"表情预览",@"Preview") view:preview] animated:ocMotion];return;
    }
    UIAlertView *menu=[[[UIAlertView alloc] initWithTitle:OCT(@"发送此表情？",@"Send this sticker?") message:nil delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:OCT(@"发送",@"Send"),nil] autorelease];
    menu.tag=8;[menu show];
}
- (void)sendSelectedSticker {
    if(!selectedSticker || busy || !chat) return;
    NSString *folder=[OCDataRoot() stringByAppendingPathComponent:@"Documents"];
    NSString *path=[folder stringByAppendingPathComponent:selectedSticker];
    UIImage *image=safeImageFile(path)?[UIImage imageWithContentsOfFile:path]:nil;
    if(!image) { [self showMediaNotice:OCT(@"收藏图片已移除",@"Favorite no longer available")]; return; }
    [self closeFreshAlbum];
    [self sendPhotoImage:image sticker:YES];
}
- (void)storeAccountResult:(NSDictionary *)r {
    NSMutableDictionary *profile=[NSMutableDictionary dictionaryWithDictionary:record([r objectForKey:@"user"]) ?: r];
    for(NSString *key in [@"token access_token refresh_token password email_code client_secret" componentsSeparatedByString:@" "]) [profile removeObjectForKey:key];
    NSMutableDictionary *info=[NSMutableDictionary dictionaryWithDictionary:pair(@"user",plistValue(profile))];
    for(NSString *key in [@"reviewer auto_accept_group_invite show_checkin_streak checked_in_today coin_balance reputation_score muted_until mute_reason" componentsSeparatedByString:@" "]) {
        id v=[r objectForKey:key] ?: [profile objectForKey:key];
        if([key isEqual:@"auto_accept_group_invite"] || [key isEqual:@"show_checkin_streak"]){
            if(!plainValue(v))v=[[meProfile objectForKey:@"user"] objectForKey:key] ?: [meProfile objectForKey:key];
            if(plainValue(v))[profile setObject:v forKey:key];
        }
        if(plainValue(v)) [info setObject:v forKey:key];
    }
    id coinValue=[r objectForKey:@"coins"] ?: [profile objectForKey:@"coins"] ?:
        [r objectForKey:@"balance"] ?: [profile objectForKey:@"balance"];
    if(![info objectForKey:@"coin_balance"] && coinValue && [coinValue respondsToSelector:@selector(longLongValue)])
        [info setObject:[NSNumber numberWithLongLong:number(coinValue)] forKey:@"coin_balance"];
    for(NSString *key in [NSArray arrayWithObjects:@"presence_mode",@"presence_text",nil]){
        id value=[r objectForKey:key] ?: [profile objectForKey:key] ?: [[meProfile objectForKey:@"user"] objectForKey:key];
        if([value isKindOfClass:[NSString class]])[profile setObject:value forKey:key];
    }
    [info setObject:plistValue(profile) forKey:@"user"];
    id oldScore=[meProfile objectForKey:@"reputation_score"] ?: [[meProfile objectForKey:@"user"] objectForKey:@"reputation_score"];
    id newScore=[info objectForKey:@"reputation_score"];
    if(plainValue(oldScore) && plainValue(newScore) && number(oldScore)!=number(newScore))
        [info setObject:[NSNumber numberWithLongLong:number(newScore)-number(oldScore)] forKey:@"score_delta"];
    else if([meProfile objectForKey:@"score_delta"])[info setObject:[meProfile objectForKey:@"score_delta"] forKey:@"score_delta"];
    if(number([info objectForKey:@"checked_in_today"]))saveCache(pair(@"date",[NSDate date]),[self checkinPath]);
    if([meProfile objectForKey:@"lastScratch"]) [info setObject:[meProfile objectForKey:@"lastScratch"] forKey:@"lastScratch"];
    [meProfile release]; meProfile=[info copy];[self updateStatusButton];
}
- (void)acceptLogin:(NSDictionary *)r {
        NSDictionary *profile=record([r objectForKey:@"user"]) ?: r;
        NSString *key=field(r,@"access_token") ?: field(r,@"token") ?: field(profile,@"access_token") ?: field(profile,@"token");
        if(!key) { [self setStatus:OCT(@"未收到登录凭据",@"Missing login credentials")]; return; }
        id uidValue=[profile objectForKey:@"uid"] ?: [profile objectForKey:@"user_id"] ?: [profile objectForKey:@"id"];
        long long newUID=[uidValue respondsToSelector:@selector(longLongValue)]?[uidValue longLongValue]:0;
        if(newUID<=0) { [self setStatus:OCT(@"登录响应缺少账号编号",@"Missing account ID")]; return; }
        inboxOpen=inboxReadPending=inboxReadInFlight=NO;inboxReadFloor=0;++inboxGeneration;noticeDue=0;chatUnread=noticeUnread=0;badgeKnown=NO;feedDue=0;feedFailures=0;[self discardFeed];[self stopPresence]; [token release]; token=[key copy];
        if(uid!=newUID){[meProfile release];meProfile=nil;}
        uid=newUID;
        [self restoreSync];
        // The worker checks SQLite delivery and initialized state first. A
        // valid zero is a real baseline. Never overwrite an older checkpoint.
        id initialPTS=[r objectForKey:@"pts"];
        if(OCValidCursor(initialPTS) && !OCValidCursor([syncMeta objectForKey:@"pts"])){
            [syncMeta setObject:initialPTS forKey:@"pts"];
            saveCache(syncMeta,[self syncPath]);
        }
        [self scheduleCleanup];
        [self storeAccountResult:r]; saveCache(meProfile,[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"me-%lld.plist",uid]]);
        sessionReadDeferred=NO;
        saveCode=saveSession(token,uid);
        sessionUnsaved=saveCode!=errSecSuccess;
        // Never leave a previous account's primary slot behind after a
        // session-only login; otherwise a later logout of this account
        // would silently restore the other account on next launch.
        if(sessionUnsaved){
            OSStatus cleanup=SecItemDelete((CFDictionaryRef)sessionQuery());
            if(cleanup!=errSecSuccess && cleanup!=errSecItemNotFound){
                sessionStatus(@"primary-cleanup",cleanup);
                [self notify:OCT(@"登录状态未保存",@"Session not saved") message:OCT(@"无法清除之前的登录信息，重启后请核对账号。",@"Previous credentials may remain. Check the account on restart.")];
            }
        }
        [previousAccountToken release]; previousAccountToken=nil; previousAccountUID=0;
        if(!sessionUnsaved) [self rememberAccount];
        [self showPage:OCT(@"旧聊",@"OldChat")];
}
- (NSNumber *)serviceAccountID { return [NSNumber numberWithLongLong:uid]; }
- (NSString *)serviceToken { return token; }
- (NSDictionary *)serviceAccount { return meProfile; }
- (void)registerUser { [self service:@"auth.register" title:OCT(@"注册账号",@"Sign up") data:nil]; }
- (void)recoverUser { [self service:@"recover" title:OCT(@"找回账号与密码",@"Recover account") data:nil]; }
- (void)slideDetailOut {
    if(!detailNavigation || transitioningPage)return;
    if(!detailOverlay || !ocMotion){[self dismissDetailAnimated:ocMotion];return;}
    [self stopListMotion:detailPage.tableView];
    [self beginConversationTransition:NO];
    if(!conversationTransition){[self dismissDetailAnimated:NO];return;}
    // Remove the outgoing layer in the same transaction as the pop. Keep its
    // controller and data alive until completion, even on interrupted rotation.
    slidingOut=YES;
#if OC_MODERN_SDK
    if(tabletLayout){
        [padShade removeFromSuperview];
        if(!chat && ![self splitPad])padPane.hidden=YES;
    }else
#endif
        [detailNavigation.view removeFromSuperview];
    [self commitConversationTransition];
}
- (void)closeServices {
    if(!detailNavigation) return;
    if(detailOverlay && tabletLayout){
        if(conversationTransition || transitioningPage)[self finishConversationTransition];
        if(transitioningPage)transitioningPage=NO;
        if(detailNavigation)[self slideDetailOut];
    }else{
        if(transitioningPage) return;
        [self slideDetailOut];
    }
    if(contactsDirty)[self performSelector:@selector(refreshContactsIfStale) withObject:nil afterDelay:.45];
}
- (void)service:(NSString *)route title:(NSString *)name data:(NSDictionary *)data {
    if(transitioningPage || (!token && busy)) return;
    [user resignFirstResponder]; [password resignFirstResponder];
    OCServicePage *page=[[OCServicePage alloc] initFor:self route:route data:data title:name];
    if(detailNavigation) [detailNavigation pushViewController:page animated:ocMotion];
    else {
        BOOL phoneSheet=!tabletLayout && ([route isEqual:@"invites"] || [route isEqual:@"friendRequests"] || [route isEqual:@"momentInbox"]);
        page.navigationItem.leftBarButtonItem=ocCloseButton(self,@selector(closeServices));
        if(phoneSheet){(void)page.view;[page.view setNeedsLayout];[page.view layoutIfNeeded];}
        [self presentDetailAnimated:phoneSheet root:page];
        if(phoneSheet) { [page release]; return; }
        [self commitConversationTransition];
    }
    [page release];
}
- (void)finishService:(NSString *)method result:(NSDictionary *)result params:(NSDictionary *)params {
    if([method isEqual:@"!inboxVisible"]){
        if(inboxOpen){inboxReadPending=YES;[self acknowledgeInbox];}
        return;
    }
    if([method isEqual:@"!notificationDetail"]){
        UIViewController *source=detailNavigation.topViewController;
        if(![source isKindOfClass:[OCServicePage class]] || ![(OCServicePage *)source canRefreshInbox] || transitioningPage)return;
        NSNumber *post=sidNumber([params objectForKey:@"moment_id"]);
        NSDictionary *one=momentPage(singleMomentPage(result,number(post)));
        if(!postWithID(one,number(post))){[self showMediaNotice:OCT(@"动态暂不可用",@"Post unavailable")];return;}
        // Keep a post outside the cached feed window separate from pagination.
        [self resetNoticeComment];
        noticeSource=source;
        [noticeSnapshot release];noticeSnapshot=[one retain];
        [displayedMoment release];displayedMoment=[post retain];
        [momentUser release];momentUser=nil;showingMoments=YES;
        feedInitial=feedRequested=feedToTop=NO;
        detailPage.momentRoute=4;detailPage.returnAction=@selector(closeMoments);
        detailPage.navigationItem.leftBarButtonItem=nil;
        [self renderMoments:one];
        [detailNavigation pushViewController:detailPage animated:ocMotion];
        return;
    }
    if([method isEqual:@"!palette"]){
        if(!saveCache(result,[self palettePath])){[self notify:OCT(@"配色保存失败",@"Cannot save colors") message:nil];return;}
        [self loadPalette];
        [self notify:[result count]?OCT(@"已应用支持的配色",@"Colors applied"):OCT(@"已恢复系统配色",@"Default colors restored") message:nil];return;
    }
    if([method isEqual:@"!shareMini"]) {
        NSString *key=field(result,@"app_id");
        UIViewController *source=detailNavigation.topViewController;
        if(![key length] || ![source isKindOfClass:[OCServicePage class]] || miniShareSource || transitioningPage){
            [self showMediaNotice:OCT(@"暂时无法分享小程序",@"Cannot share this mini app right now")];return;
        }
        cJSON *root=cJSON_CreateObject(),*mini=cJSON_AddObjectToObject(root,"miniapp");
        cJSON_AddStringToObject(mini,"app_id",[key UTF8String]);
        cJSON_AddStringToObject(mini,"title",[(field(result,@"name") ?: key) UTF8String]);
        char *raw=cJSON_PrintUnformatted(root);cJSON_Delete(root);if(!raw)return;
        NSString *body=[NSString stringWithUTF8String:raw];free(raw);
        [profileShareCard release];profileShareCard=[pair(@"body",body) retain];
        miniShareSource=source;
        [self showDestinations:@"miniDestination"];
        return;
    }
    if([method isEqual:@"friends.requests"]) {
        unlink([[self friendNoticePath] fileSystemRepresentation]);[[tabs.items objectAtIndex:1] setBadgeValue:nil];[self syncApplicationBadge];return;
    }
    if([method isEqual:@"friends.respond"]) {
        contactsDirty=YES;
        [self performSelector:@selector(refreshContactsIfStale) withObject:nil afterDelay:.4];return;
    }
    if([method isEqual:@"auth.register"]) {
        [self dismissDetailAnimated:NO]; if(!token) [self acceptLogin:result]; return;
    }
    if([method isEqual:@"users.deleteAccount"]) { [self dismissDetailAnimated:NO]; [self back]; return; }
    if([method isEqual:@"!status"]){[self openContactForm:[NSNumber numberWithInt:6]];return;}
    if([method isEqual:@"!notifications"]) {
        [syncMeta setObject:result forKey:@"notifications"];
        if(!saveCache(syncMeta,[self syncPath])) [self notify:OCT(@"通知偏好保存失败",@"Cannot save notifications") message:nil];
        [self visibleDialogs:[self cachedDialogs]];
        return;
    }
    if([method isEqual:@"!person"] || [method isEqual:@"!group"]) {
        if([detailNavigation.viewControllers containsObject:detailPage]) return;
        [detailUser release];detailUser=nil;[detailGroup release];detailGroup=nil;
        if([method isEqual:@"!person"]) detailUser=[sidNumber([result objectForKey:@"user_id"]) retain];
        else detailGroup=[sidNumber([result objectForKey:@"chat_id"]) retain];
        detailPage.navigationItem.leftBarButtonItem=nil;
        [detailNavigation pushViewController:detailPage animated:ocMotion];
        [self renderDetail];
        detailPage.navigationItem.leftBarButtonItem=nil;
        if(!busy && detailGroup) [self request:@"chats.preview" params:pair(@"chat_id",detailGroup)];
        else [self refreshDetail];
    } else if([method isEqual:@"!localMovie"]) {
        NSString *path=field(result,@"path");
        if(!moviePlayer && path) [self playLocalMovie:path];
    } else if([method isEqual:@"!fileUpload"]) {
        if(!chat || busy || transfer){[self notify:OCT(@"请稍后再试",@"Please try later") message:nil];return;}
        [self selectDetailRow:result];
    } else if([method isEqual:@"!file"]) {
        if(![chat isEqual:[result objectForKey:@"chat_id"]] || busy || transfer) { [self notify:OCT(@"请稍后再试",@"Please try later") message:nil]; return; }
        downloadingMovie=NO; downloadingFile=YES; viewingMomentImage=NO;
        [self lookupAttachment:result extension:nil];
    } else if([method isEqual:@"!image"]) {
        if(busy || transfer) { [self notify:OCT(@"请稍后再试",@"Please try later") message:nil]; return; }
        [detailImageScope release]; detailImageScope=[[NSNumber alloc] initWithInt:0];
        [momentImageID release]; momentImageID=[sidNumber([result objectForKey:@"media_id"]) retain];
        viewingMomentImage=YES; [self lookupImage:pair(@"media_id",momentImageID)];
    } else if([method isEqual:@"users.updateProfile"] || [method isEqual:@"user.update_profile"]) {
        NSMutableDictionary *person=[NSMutableDictionary dictionaryWithDictionary:params];
        if(record([result objectForKey:@"user"])) [person addEntriesFromDictionary:[result objectForKey:@"user"]];
        [self mergeMeProfileWithResult:pair(@"user",person)];
        [self updateStatusButton];
        if([detailNavigation.topViewController isKindOfClass:[OCServicePage class]])[(OCServicePage *)detailNavigation.topViewController reloadStatus];
        if(detailUser && number(detailUser)==uid) [self renderDetail];
        if(!chat && section==3) { [rows removeAllObjects]; [self refreshMyRows]; }
    } else if([method isEqual:@"me.scratch.play"]) {
        [self saveCoinBalance:[result objectForKey:@"coin_balance"] ?:
            [result objectForKey:@"coins"] ?: [result objectForKey:@"balance"]];
        if(plainValue([result objectForKey:@"total_reward"])) {
            NSMutableDictionary *profile=[NSMutableDictionary dictionaryWithDictionary:meProfile ?: [NSDictionary dictionary]];
            [profile setObject:[NSDictionary dictionaryWithObjectsAndKeys:[result objectForKey:@"total_reward"],@"total_reward",[NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970]],@"time",nil] forKey:@"lastScratch"];
            [meProfile release]; meProfile=[profile copy]; [self syncMyProfileCache];
        }
        if([detailPage.title isEqual:OCT(@"旧币",@"Coins")]) {
            UIView *header=detailPage.tableView.tableHeaderView;
            if([header viewWithTag:9781]){
                NSString *earned=plainValue([result objectForKey:@"total_reward"]);
                ((UILabel *)[header viewWithTag:9782]).text=earned?[NSString stringWithFormat:OCT(@"%@ 旧币",@"%@ coins"),earned]:OCT(@"今日已刮",@"Played today");
                ((UILabel *)[header viewWithTag:9783]).text=OCT(@"今日已刮",@"Played today");
                if([meProfile objectForKey:@"coin_balance"]) ((UILabel *)[header viewWithTag:9784]).text=plainValue([meProfile objectForKey:@"coin_balance"]);
                detailPage.pageAction.enabled=YES;
            }else [self renderWallet];
        }
    } else if([method hasPrefix:@"chats."]) {
        if(detailGroup) [self refreshDetail];
        if([method isEqual:@"chats.invites.respond"] && number([params objectForKey:@"accept"])) {
            NSNumber *cid=sidNumber([result objectForKey:@"chat_id"]);
            if(number(cid)>0) {
                NSMutableDictionary *prefs=[NSMutableDictionary dictionaryWithDictionary:[self dialogPreference:cid] ?: [NSDictionary dictionary]];
                [prefs removeObjectForKey:@"hiddenThrough"];groupDirectoryDirty=YES;
                if(saveCache(prefs,[self detailPath:@"dialog" identifier:cid])) [dialogPreferences setObject:prefs forKey:[cid description]];
            }
            [self request:@"dialogs.get" params:[self dialogParams]];
        }
    } else if([method hasPrefix:@"blocks."]) {
        contactsDirty=YES;
        if(detailUser) [self refreshDetail];
    }
}
- (void)signIn {
    if(busy) return;
    [user resignFirstResponder];
    [password resignFirstResponder];
    NSString *account=[user.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(![account length] || ![password.text length]) { [self setStatus:OCT(@"请输入用户名或邮箱及密码",@"Enter username or email and password")]; return; }
    NSMutableDictionary *credentials=[NSMutableDictionary dictionaryWithObjectsAndKeys:account,@"username",password.text,@"password",[[UIDevice currentDevice] model],@"model",[[UIDevice currentDevice] systemVersion],@"os_version",@"1.0.0-ocnext",@"client_version",nil];

    [self request:@"auth.login" params:credentials];
    password.text=@"";
}
- (void)flushDeferredProfiles {
    if(profilesPending && token && (transitioningPage || table.tracking || table.decelerating)){
        [self performSelector:@selector(flushDeferredProfiles) withObject:nil afterDelay:.35];return;
    }
    if(profilesPending && token && saveCache(profiles,[self profilesPath])) profilesPending=NO;
}
#if OC_MODERN_SDK
#include "OCPadLayout.inc"
#endif
- (void)syncPadReturn {
#if OC_MODERN_SDK
    if(tabletLayout)[self syncPadButtons];
#endif
}
- (BOOL)allowMasterSelection {
#if OC_MODERN_SDK
    if(padRotating || transitioningPage)return NO;
#endif
    if(!detailNavigation)return YES;
    if(!detailOverlay || !OCSplitPad(tabletLayout,screen.bounds.size.width,screen.bounds.size.height) ||
       transitioningPage || (busy && !passiveRequest) || mediaNavigation || photoPicker ||
       dismissibleChatSheet || detailNavigation.modalViewController || voiceHeld || previewPanel)return NO;
    if(momentDraft || [momentComment.text length] || draftSubmitting || detailNavigation.topViewController.navigationItem.hidesBackButton){
        [self showMediaNotice:OCT(@"请先完成或取消当前操作",@"Finish or cancel this action first")];return NO;
    }
    [detailNavigation.view endEditing:YES];
    [self dismissDetailAnimated:NO];
    return YES;
}
- (void)configureMainPage:(NSString *)name {
    searchHeader.hidden=chat || section!=1;
    searchHeader.frame=CGRectMake(0,44,320,44);
    name=[[navigationName(name) retain] autorelease];
    name=readableEmoji(name);
    nav.title=name; [pageTitle release]; pageTitle=[name copy]; [self setStatus:name];
    if(chat) {
        if(!chatTitleControl) {
            chatTitleControl=[[UIButton buttonWithType:UIButtonTypeCustom] retain];
            chatTitleControl.frame=CGRectMake(0,0,164,40);
            [chatTitleControl setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            [chatTitleControl setTitleColor:[UIColor lightGrayColor] forState:UIControlStateHighlighted];
            chatTitleControl.font=[UIFont boldSystemFontOfSize:17];
            [chatTitleControl addTarget:self action:@selector(openChatDetail) forControlEvents:UIControlEventTouchUpInside];
        }
        [chatTitleControl setTitle:name forState:UIControlStateNormal];
        if(nav.titleView!=chatTitleControl) nav.titleView=chatTitleControl;
    } else if(section==1) [self updateContactsTitle];
    else if(nav.titleView!=status) nav.titleView=status;
    login.hidden=YES;
    [self setStatus:name];
    tabs.hidden=chat!=nil;

    table.hidden=NO;
    composer.hidden=!chat;
    if(chat) { if(!micInitialized)[self setupMic];else [self updateSendGlyph]; }
    if(!chatBackItem) chatBackItem=[ocCloseButton(self,@selector(back)) retain];
    chatBackItem.enabled=!busy || passiveRequest;
    nav.leftBarButtonItem=(chat || searching)?chatBackItem:nil;
    if(!chat && section==1) {
        UIBarButtonItem *requests=[[UIBarButtonItem alloc] initWithTitle:(OCT(@"申请",@"Requests")) style:UIBarButtonItemStyleBordered target:self action:@selector(openContactRequests)];
        nav.leftBarButtonItem=requests;
        [requests release];
    }
    if(!chat && section==0 && !searching)[self updateStatusButton];
    if(!chat && section==2)[self updateDiscoverButton];
    nav.rightBarButtonItem=chat?[self chatControl:NO]:nil;
#if OC_MODERN_SDK
    if(tabletLayout)[self syncPadButtons];
#endif
    if(spinner.superview==bar)alignActivity(spinner,bar);
    table.backgroundColor=chat?chatPalette:[UIColor whiteColor];
    table.separatorStyle=chat?UITableViewCellSeparatorStyleNone:UITableViewCellSeparatorStyleSingleLine;
    [rows removeAllObjects];
#if OC_MODERN_SDK
    if(tabletLayout){[self layoutPadColumns];[self layout:NO];}
#endif
}
- (void)showPage:(NSString *)name {
    stampReady=0;
    [pendingPeer release];pendingPeer=nil;
    [replySequence release]; replySequence=nil;
    [self hideAttachmentMenu];
    if(selectedMessages) [self endMessageSelection];
    [heldMessage release]; heldMessage=nil;
    [pendingChoice release];pendingChoice=nil;
    [removedIDs release];removedIDs=nil;
    [self endMessagePress];chatTapConsumed=NO;chatTouchIdentity=nil;chatTouchList=nil;
    [self stopVoicePlayback];[self abortVoice];[self setComposerPlaceholder:OCT(@"输入消息",@"Message")];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(settleOpeningAtLatest) object:nil];
    openingReadPending=openingTail=chat!=nil;openingFillAttempted=fillingOpening=NO;
    liveTop=chat?number([activeDialog objectForKey:@"top_seq"]):-1;
    if(![activeDialog objectForKey:@"top_seq"]) liveTop=-1;
    historyAnchor=0;historyRetryAt=0;historyFailures=0; [liveBatch removeAllObjects];
    latestRequests=deltaRequests=0;
    if(profilesPending && token){
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flushDeferredProfiles) object:nil];
        [self performSelector:@selector(flushDeferredProfiles) withObject:nil afterDelay:.45];
    }
    recentGroupActivity=[NSDate timeIntervalSinceReferenceDate];
    readViewportDirty=YES;
    loadingOlder=NO; quoteContext=NO; quoteHighlightSeq=0; quoteHighlightGeneration++; expandedHistory=NO; needsLatestCoverage=NO; catchUp=NO; latestControlVisible=NO; followLatest=YES; table.tableFooterView=nil; historyGeneration++; readingHistory=NO; historyLoaded=NO;
    [self prepareTable];
    [self composerResign];
    editingMessage=NO;
    [queryField resignFirstResponder];
    table.tableHeaderView=nil;
#if OC_TARGET == 200
    // On iPhone OS 2 a reload can leave chat cells composited over subsequent
    // tabs. Discard only this reuse pool, inside the existing pop transaction.
    if(leavingChat && !chat) [self installMainTable];
#endif
    [self configureMainPage:name];
    if(chat)[self renderPending];
    // Keep a bounded set of recently visited conversations warm. Layouts are
    // keyed by seq inside each dictionary, so switching conversations must not
    // clear the other ones. Account and language changes invalidate every cache.
    if(layoutOwner!=uid || layoutEnglish!=OCEnglish){
        [measureCache removeAllObjects];[measureBackup removeAllObjects];
        layoutOwner=uid;layoutChat=0;layoutEnglish=OCEnglish;
    }
    if(chat && layoutChat!=number(chat)){
        long long nextChat=number(chat);
        if(layoutChat>0 && [measureCache count])
            [measureBackup setObject:measureCache forKey:[NSNumber numberWithLongLong:layoutChat]];
        NSNumber *wanted=[NSNumber numberWithLongLong:nextChat];
        NSMutableDictionary *restored=[measureBackup objectForKey:wanted];
        if(restored){
            [restored retain];[measureBackup removeObjectForKey:wanted];
            [measureCache release];measureCache=restored;
        }else{
            NSMutableDictionary *fresh=[[NSMutableDictionary alloc] init];
            [measureCache release];measureCache=fresh;
        }
        layoutChat=nextChat;
        NSUInteger cap=devicePolicy.tier==0?1:(devicePolicy.tier>=3?3:2);
        while([measureBackup count]>cap){
            id victim=[[measureBackup keyEnumerator] nextObject];
            if(!victim)break;
            [measureBackup removeObjectForKey:victim];
        }
    }
    if([memberNames count])[self invalidateSenderPresentation];
    [memberNames removeAllObjects];
    [forwardPreviewCache removeAllObjects];
    BOOL contactsPage=!chat && section==1;
    if(!restoringChatSource) {
        if(contactsPage) [self filterContacts:queryField];
        else if(!chat && section>=2) [self refreshMyRows];
        else{
            if(!chat && !section && !restoringStartup && token)[rows setArray:[self visibleDialogs:[self cachedDialogs]]];
            [self reloadTable];
        }
    }
    if(!tabletLayout)[self layout:NO];
    lastFetch=0;
    if(!restoringChatSource) {
        if(contactsPage) [self performSelector:@selector(refreshContactsIfStale) withObject:nil afterDelay:.13];
        else if(!chat && section==0){
            if(!restoringStartup && ![syncMeta objectForKey:@"since_ms"] && [NSDate timeIntervalSinceReferenceDate]-lastDialogsRequest>10){
                startingAutomaticRequest=YES;[self refresh];startingAutomaticRequest=NO;
            }
        }else if(chat)[self refresh];
        else if(section==3 && !meProfile){
            startingAutomaticRequest=YES;[self refresh];startingAutomaticRequest=NO;
        }
    }
}
- (void)tabBar:(UITabBar *)tabBar didSelectItem:(UITabBarItem *)item {
#if OC_MODERN_SDK
    if([self splitPad] && (padRotating || transitioningPage || leavingChat)){
        tabBar.selectedItem=[tabBar.items objectAtIndex:(chat && padList)?padSection:section];
        return;
    }
    if([self splitPad] && token && login.hidden && !restoringStartup){
        if(chat && padList){
            if(item.tag==padSection)[padList setContentOffset:CGPointZero animated:ocMotion];
            else [self showPadTab:item.tag];
            return;
        }
        if(!chat && detailOverlay && detailNavigation){
            // Switching the master must not reset historyGeneration, stop audio
            // or tear down the navigation controller currently on the right.
            if(section==item.tag){[table setContentOffset:CGPointZero animated:ocMotion];return;}
            [self stopListMotion:table];
            [queryField resignFirstResponder];queryField.text=@"";
            searching=addMode=NO;section=item.tag;
            [self configureMainPage:item.title];
            if(section==1)[self filterContacts:queryField];
            else if(section>=2)[self refreshMyRows];
            else{[rows setArray:[self visibleDialogs:[self cachedDialogs]]];[self reloadTable];}
            [table setContentOffset:CGPointZero animated:NO];
            return;
        }
    }
#endif
    if(chat || !table.userInteractionEnabled || transitioningPage || detailNavigation || restoringStartup || (busy && !passiveRequest) || previewPanel || leavingChat) { tabBar.selectedItem=[tabBar.items objectAtIndex:section]; return; }

    if(section==item.tag && !searching && !addMode){
        if(table.contentOffset.y>0)[table setContentOffset:CGPointZero animated:ocMotion];
        return;
    }
    NSTimeInterval start=[NSDate timeIntervalSinceReferenceDate];
    [self stopListMotion:table];
    section=item.tag;
    searching=NO; addMode=NO; queryField.text=@""; queryField.placeholder=OCT(@"搜索联系人",@"Find a contact");
    [self showPage:item.title];
    if(section==2 && !detailNavigation && token)[self startFeedRead:[self detailPath:@"moments" identifier:[NSNumber numberWithInt:0]]];
    [self timeListFrom:start groups:NO];
}
- (void)timeListFrom:(NSTimeInterval)start groups:(BOOL)groups {
    CGFloat ms=1000*([NSDate timeIntervalSinceReferenceDate]-start);
    if(groups){lastGroupsMS=ms;if(!firstGroupsMS)firstGroupsMS=ms;}
    else{lastTabMS=ms;if(!firstTabMS)firstTabMS=ms;}
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(writeListTimes) object:nil];
    [self performSelector:@selector(writeListTimes) withObject:nil afterDelay:.9];
}
- (void)writeListTimes {
    NSString *path=[OCDataRoot() stringByAppendingPathComponent:@"tmp/list-timing.txt"];
    NSString *report=[NSString stringWithFormat:@"%@ main_thread_ms tab_first=%.1f groups_first=%.1f tab_last=%.1f groups_last=%.1f",[[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleVersion"],firstTabMS,firstGroupsMS,lastTabMS,lastGroupsMS];
    [report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
- (void)restoreChatOriginMoments:(NSDictionary *)route {
    if(detailNavigation || !token) return;
    [self presentDetailAnimated:NO];
    NSDictionary *savedPositions=[route objectForKey:@"positions"];
    if([savedPositions isKindOfClass:[NSDictionary class]]) {
        [detailPositions release];
        detailPositions=[[NSMutableDictionary alloc] initWithDictionary:savedPositions];
    }
    [momentUser release]; momentUser=[[route objectForKey:@"user"] retain];
    [displayedMoment release]; displayedMoment=[[route objectForKey:@"post"] retain];
    [momentParentUser release]; momentParentUser=[[route objectForKey:@"parent"] retain];
    [momentParentOriginGroup release]; momentParentOriginGroup=[[route objectForKey:@"parentOrigin"] retain];
    [momentStack release];
    NSArray *savedStack=[route objectForKey:@"momentStack"];
    momentStack=[[NSMutableArray alloc] init];
    if([savedStack isKindOfClass:[NSArray class]]) [momentStack addObjectsFromArray:savedStack];
    momentsFromProfile=momentParentUser!=nil;
    momentsFeedOffset=[[route objectForKey:@"feedOffset"] CGPointValue];
    momentAuthorReturnOffset=[[route objectForKey:@"offset"] CGPointValue];
    NSNumber *author=[route objectForKey:@"author"];
    if(number(author)>0) {
        // The chat was opened from a user profile that was reached inside Moments.
        // Restore that profile as the previous layer; its back button returns to Moments.
        [detailOriginGroup release]; detailOriginGroup=nil;
        [detailUser release]; detailUser=[author retain];
        momentAuthorDetail=[route objectForKey:@"fromMoment"]!=nil;
        detailOriginGroup=[[route objectForKey:@"originGroup"] retain];
        showingMoments=NO;
        [self renderDetail];
        NSValue *authorOffset=[route objectForKey:@"authorOffset"];
        if(authorOffset) [self restoreDetailOffset:[authorOffset CGPointValue]];
        if(![[NSFileManager defaultManager] fileExistsAtPath:[self detailPath:@"user" identifier:detailUser]]) [self refreshDetail];
    } else {
        momentAuthorDetail=NO;
        showingMoments=YES;
        [self renderMoments:[self currentMoments]];
        [self restoreDetailOffset:[[route objectForKey:@"offset"] CGPointValue]];
    }
}
- (void)back {
    if(detailNavigation) { [self closeDetail]; return; }
    if(chat && (editingMessage || [self composerEditing])) { [self dismissComposerKeyboard]; return; }
    if(busy && (!passiveRequest || !chat)) return;
    [self composerResign];
    [self setComposerText:@""];
    [queryField resignFirstResponder];
    if(searching || addMode) {
        addMode=NO; queryField.placeholder=OCT(@"搜索联系人",@"Find a contact");
        searching=NO;
        queryField.text=@"";
        [self showPage:OCT(@"旧聊",@"OldChat")];
        return;
    }
    if(chat) {
        if(leavingChat || transitioningPage) return;
        [self abortVoice];
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(settleOpeningAtLatest) object:nil];
        [self stopListMotion:table];
        [table setContentOffset:table.contentOffset animated:NO];
        leavingChat=YES;
        [self observeVisibleRead];
        [self beginConversationTransition:NO];
        [chat release]; chat=nil;
        [activeDialog release]; activeDialog=nil;
        NSDictionary *parent=[chatReturnMoments objectForKey:@"parentDialog"];
        if(parent && number([parent objectForKey:@"chat_id"] ?: [parent objectForKey:@"id"])>0) {
            NSDictionary *route=[chatReturnMoments autorelease]; chatReturnMoments=nil;
            chat=[([parent objectForKey:@"chat_id"] ?: [parent objectForKey:@"id"]) retain];
            activeDialog=[parent copy]; leavingChat=NO;
            [self showPage:[self displayDialog:parent] ?: OCT(@"聊天",@"Chat")];
            [self restoreChatOriginMoments:route];
            [self commitConversationTransition]; return;
        }
        section=chatSourceRows?chatSourceSection:0;
        tabs.selectedItem=[tabs.items objectAtIndex:section];
        restoringChatSource=YES;
        [self showPage:chatSourceTitle ?: OCT(@"消息",@"Chats")];
        NSArray *saved=nil;
        if(section==0) saved=[self visibleDialogs:[self cachedDialogs]];
        if(section==1 && !searching && ![queryField.text length]){
            if(contactsShowGroups){[self prepareContactGroupsIfNeeded];saved=contactGroupRows;}
            else saved=sortedContactRows ?: [self alphabetizedChoices:contactRows];
        }
        if(saved || chatSourceRows) {
            [rows setArray:saved ?: chatSourceRows];
            [self reloadTable];
            [table layoutIfNeeded];
            CGFloat maxOffset=MAX(0,table.contentSize.height-table.bounds.size.height);
            table.contentOffset=CGPointMake(0,MIN(maxOffset,MAX(0,chatSourceOffset.y)));
        }
        if(![rows count] && section>=2) [self refreshMyRows];
        [chatSourceRows release]; chatSourceRows=nil;
        [chatSourceTitle release]; chatSourceTitle=nil;
        restoringChatSource=NO;
        leavingChat=NO;
        if(chatReturnMoments) {
            NSDictionary *route=[chatReturnMoments autorelease]; chatReturnMoments=nil;
            [self restoreChatOriginMoments:route];
            [detailNavigation.view layoutIfNeeded];
        }
        [self commitConversationTransition];
#if OC_TARGET == 200
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkLegacyReturn) object:nil];
        [self performSelector:@selector(checkLegacyReturn) withObject:nil afterDelay:.38];
#endif
        return;
    } else {
        BOOL cleanupFailed=NO;
        if(token && !suspendingAccount) {
            OSStatus rc=SecItemDelete((CFDictionaryRef)sessionQuery());
            if(rc!=errSecSuccess && rc!=errSecItemNotFound) {
                sessionStatus(@"primary-delete",rc);
                if(!expiringSession){
                    [self setStatus:OCT(@"无法清除钥匙串，请重试",@"Cannot clear keychain. Retry.")];
                    return;
                }
                cleanupFailed=YES;
            }
        }
        if(uid && !suspendingAccount) {
            NSNumber *account=[NSNumber numberWithLongLong:uid];
            OSStatus slot=SecItemDelete((CFDictionaryRef)accountSessionQuery(account));
            if(slot!=errSecSuccess && slot!=errSecItemNotFound){
                cleanupFailed=YES;sessionStatus(@"slot-delete",slot);
            }
            NSMutableArray *list=[NSMutableArray arrayWithArray:[NSArray arrayWithContentsOfFile:[self accountListPath]] ?: [NSArray array]];
            [list removeObject:account];
            if(!saveCache(list,[self accountListPath]))cleanupFailed=YES;
        }
        sessionReadDeferred=sessionUnsaved=NO;
        [self persistPendingProfiles];
        ++mediaEpoch; ++pollEpoch; polling=NO;
        [pendingAck release]; pendingAck=nil;
        [heldDialog release]; heldDialog=nil;
        [heldMessage release]; heldMessage=nil;
        [cardCache removeAllObjects]; [forwardPreviewCache removeAllObjects]; [noticeCache removeAllObjects];
        [bitmapCache removeAllObjects]; [bitmapOrder removeAllObjects]; bitmapBytes=0;
        [bitmapFailures removeAllObjects]; [pictureCache removeAllObjects]; [measureCache removeAllObjects]; [measureBackup removeAllObjects];
        ocClearTextMeasures();
        [self discardRowGeometryForCurrentAccount];
        inboxOpen=inboxReadPending=inboxReadInFlight=NO;inboxReadFloor=0;++inboxGeneration;noticeDue=0;chatUnread=noticeUnread=0;badgeKnown=NO;feedDue=0;feedFailures=0;[self discardFeed];[self stopPresence]; [token release]; token=nil;
        [profiles removeAllObjects]; [known removeAllObjects]; profilesPending=NO;
        [chatReturnMoments release]; chatReturnMoments=nil;
        [syncMeta removeAllObjects];
        [readObserved removeAllObjects]; [readAcknowledged removeAllObjects];
        [dialogSettings removeAllObjects];
        [avatarAttempted removeAllObjects];[unavailableThumbnails removeAllObjects]; [avatarPending removeAllObjects];
        [mediaLinks removeAllObjects];
        [meProfile release]; meProfile=nil;
        stampReady=0;[rows removeAllObjects]; [contactRows removeAllObjects];
        [self invalidateContactOrder];[self useDialogSnapshot:nil];contactsShowGroups=NO; contactsLoaded=NO; contactsDirty=NO;
        section=0;
        tabs.selectedItem=[tabs.items objectAtIndex:0];
        [[tabs.items objectAtIndex:1] setBadgeValue:nil];
        [[tabs.items objectAtIndex:0] setBadgeValue:nil];
        chatUnread=noticeUnread=0;badgeKnown=NO;[self syncApplicationBadge];
        [self reloadTable];
        [self flushRetiredPending];[retiredPending release];retiredPending=nil;
        uid=0;[pendingFIFO removeAllObjects];[outbox release];outbox=nil;[self loadPalette];
        nav.title=OCT(@"旧聊",@"OldChat");
        nav.leftBarButtonItem=nil;
        nav.rightBarButtonItem=nil;
        table.hidden=YES;
        [self prepareLoginControls];
        login.hidden=NO;
#if OC_MODERN_SDK
        if(tabletLayout)[self layoutPadColumns];
#endif
        tabs.hidden=YES;
        [self setStatus:expiringSession?OCT(@"登录已过期，请重新登录",@"Session expired. Sign in again."):OCT(@"已退出",@"Signed out")];
        if(cleanupFailed)[self notify:OCT(@"账号清理未完成",@"Account cleanup incomplete") message:OCT(@"请在设备解锁后核对多账号管理。",@"Check saved accounts after unlocking the device.")];
    }
}
- (NSString *)historyDBPath { return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"history-%lld.sqlite",uid]]; }
- (BOOL)isHistoryCacheFile:(NSString *)name {
    NSString *base=[NSString stringWithFormat:@"history-%lld",uid];
    return [name isEqual:[[self recentPath] lastPathComponent]] || [name hasPrefix:[base stringByAppendingString:@"-"]] || [name isEqual:[base stringByAppendingString:@".sqlite"]] || [name hasPrefix:[base stringByAppendingString:@".sqlite-"]];
}
- (NSString *)profilesPath { return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"profiles-%lld.plist",uid]]; }
- (NSString *)pageCache {
    NSString *name=chat?[NSString stringWithFormat:@"history-%lld-%lld.plist",uid,[chat longLongValue]]:[NSString stringWithFormat:@"page-%lld-%ld.plist",uid,(long)section];
    return [cacheRoot stringByAppendingPathComponent:name];
}
- (void)readHistoryWork:(NSArray *)args {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSString *err=nil;
    HistoryStore *store=[[HistoryStore alloc] initWithPath:[args objectAtIndex:2] error:&err];
    NSArray *legacy=nil;
    long long cid=number([args objectAtIndex:3]);
    NSArray *saved=nil;
    BOOL needsLatest=NO,atBeginning=NO;
    long long covered=0;
    if(store) {
        long long topSeq=[store highestSeqForChat:cid error:&err];
        if(!err && !topSeq) legacy=[NSArray arrayWithContentsOfFile:[args objectAtIndex:0]];
        if(!err && [legacy isKindOfClass:[NSArray class]] && [legacy count]) {
            [store importLegacy:legacy chat:cid error:&err];
            if(!err)topSeq=[store highestSeqForChat:cid error:&err];
        }
        covered=(!err && topSeq>0)?[store highestCoveredSeqForChat:cid error:&err]:0;
        // A contiguous suffix of local sends and durable private events can extend
        // the last confirmed interval. Never infer continuity merely from MAX(seq).
        if(!err && covered>0 && topSeq>covered && topSeq-covered<=RecentChatCount) {
            NSArray *suffix=[store readBefore:0 chat:cid limit:(int)(topSeq-covered) includeRemoved:YES error:&err];
            long long end=covered;
            for(NSDictionary *entry in suffix) {
                long long seq=number([entry objectForKey:@"seq"]);
                if(!ocDirectStep(end,seq,number([entry objectForKey:@"type"])>0 || number([entry objectForKey:@"local_removed"]))) break;
                end=seq;
            }
            if(!err && end==topSeq && [store storePage:suffix chat:cid direction:@"after" anchor:covered hasMore:NO error:&err]) covered=topSeq;
        }
        if(!err) {
            // Display cached messages even when coverage has not been confirmed.
            // Never advance the sync cursor to an isolated send or imported row.
            needsLatest=topSeq>covered;
            saved=needsLatest?[store messagesBefore:0 chat:cid limit:RecentChatCount error:&err]:
                (covered>0?[store coveredMessagesThrough:covered chat:cid limit:RecentChatCount error:&err]:[NSArray array]);
            if(!err && [saved count]) {
                long long first=number([[saved objectAtIndex:0] objectForKey:@"seq"]);
                NSString *beginError=nil;
                atBeginning=[store isHistoryStart:first chat:cid error:&beginError];
            }
        }
    }
    if(!store){
        saved=[HistoryStore recoverVersionTwo:[args objectAtIndex:2] chat:cid before:0 limit:RecentChatCount];
        if(saved){err=nil;needsLatest=YES;}
    }
    NSSet *removed=[store removedSequencesForChat:cid];
    // A plist is only an import source for a known-empty conversation. On
    // database failure it may contain messages deleted since the last import.
    if((err || !saved) && removed && [legacy isKindOfClass:[NSArray class]]) {
        NSMutableArray *fallback=[NSMutableArray array];
        for(id row in legacy){
            if(!record(row))continue;
            long long seq=number([row objectForKey:@"seq"]),owner=number([row objectForKey:@"chat_id"]);
            if(seq>0 && (!owner || owner==cid) && ![removed containsObject:[NSNumber numberWithLongLong:seq]])
                [fallback addObject:row];
        }
        NSArray *sorted=orderedMessages(fallback);
        if(sorted!=fallback)[fallback setArray:sorted];
        if([fallback count]>RecentChatCount) [fallback removeObjectsInRange:NSMakeRange(0,[fallback count]-RecentChatCount)];
        if([fallback count]) { saved=fallback; covered=0; needsLatest=YES; atBeginning=NO; }
    }
    if(!removed)removed=[NSSet set];
    [store release];store=nil;
    id result=saved ? (id)saved : (err ?: OCT(@"本地聊天读取失败",@"Cannot read chat"));
    [self performSelectorOnMainThread:@selector(historyRead:) withObject:[NSArray arrayWithObjects:[args objectAtIndex:1],result,[NSNumber numberWithBool:atBeginning],[NSNumber numberWithBool:needsLatest],[NSNumber numberWithLongLong:covered],removed,[args objectAtIndex:4],nil] waitUntilDone:YES];
    [pool drain];
}
- (void)historyRead:(NSArray *)event {
    if(!chat || [event count]<7 || !OCHistoryReadMatches(historyGeneration,historyReadEpoch,
        number([event objectAtIndex:0]),number([event objectAtIndex:6])))return;
    if(transitioningPage || (table.window && !detailNavigation && !mediaNavigation && (table.tracking || table.dragging || [self tableInteractionPending]))) { [self performSelector:@selector(historyRead:) withObject:event afterDelay:.045]; return; }
    readingHistory=NO; historyLoaded=YES;
    if(!removedIDs)removedIDs=[[NSMutableSet alloc] init];
    [removedIDs unionSet:[event objectAtIndex:5]];
    if([[event objectAtIndex:1] isKindOfClass:[NSString class]]) { [self setStatus:[event objectAtIndex:1]]; needsLatestCoverage=YES; catchUp=YES; return; }
    NSArray *saved=[self maskDeletedRows:[event objectAtIndex:1]];
    BOOL atBeginning=[[event objectAtIndex:2] boolValue];
    BOOL needsLatest=[[event objectAtIndex:3] boolValue];
    long long localTop=MAX(number([[saved lastObject] objectForKey:@"seq"]),number([event objectAtIndex:4]));
    BOOL stale=liveTop>localTop && liveTop-localTop>RecentChatCount;
    if(stale) needsLatest=YES;
    if(openingTail) followLatest=YES;
    historyAnchor=number([event objectAtIndex:4]);
    // No network sequence is advanced by the optimistic live merge.
    if([saved count]) {
        NSTimeInterval paintStart=[NSDate timeIntervalSinceReferenceDate];
        NSUInteger startHits=layoutHits,startMisses=layoutMisses;
        NSArray *opening=OCMergeOpeningRows(saved,[self maskDeletedRows:rows],&needsLatest);
        stampReady=0;
        [rows setArray:opening];
        table.tableHeaderView=atBeginning || number([[opening objectAtIndex:0] objectForKey:@"seq"])<=1?nil:older;
        [self reloadTable];
        if(followLatest)[self scrollToLatest];
        double elapsed=1000*([NSDate timeIntervalSinceReferenceDate]-paintStart);
        lastPaintTime=elapsed;historyPaints++;historyPaintTotal+=elapsed;historyPaintPeak=MAX(historyPaintPeak,elapsed);
        lastPaintRows=[rows count];lastPaintHits=layoutHits-startHits;lastPaintMisses=layoutMisses-startMisses;
        paintRows+=lastPaintRows;paintHits+=lastPaintHits;paintMisses+=lastPaintMisses;
        [self performSelector:@selector(settleOpeningAtLatest) withObject:nil afterDelay:.1];
        [self scheduleBubbleSnapshotWarm];
    }else if(![rows count])table.tableHeaderView=nil;
    else needsLatest=YES;
    needsLatestCoverage=needsLatest;
    // Poll and presence provide the watermark even when the dialog is not in the list.
    BOOL fetch=ocOpenNeedsHistory(liveTop,localTop,needsLatest);
    catchUp=fetch;
    BOOL buffered=fetch && [liveBatch count] && !needsLatest;
    if(fetch && !networkUnavailable && !buffered && !busy && !detailNavigation && !leavingChat && [NSDate timeIntervalSinceReferenceDate]>=historyRetryAt) {
        startingAutomaticRequest=YES;lastFetch=0;
        [self refreshChatTail];
        startingAutomaticRequest=NO;
    }
    if(buffered)[self continueCatchUp];
    if(!fetch)[self setStatus:OCT(@"已读取本地消息 · 前台同步中",@"Cached · Syncing")];
}
- (void)discardPresentationForSequences:(NSArray *)seqs {
    for(id raw in seqs){
        NSNumber *key=sidNumber(raw);
        if(playingVoiceChat==number(chat) && playingVoiceSeq==number(key))[self stopVoicePlayback];
        if(!key)continue;
        NSString *stringKey=[key stringValue];
        [measureCache removeObjectForKey:key];[measureCache removeObjectForKey:stringKey];
        [noticeCache removeObjectForKey:key];[noticeCache removeObjectForKey:stringKey];
        [forwardPreviewCache removeObjectForKey:key];[forwardPreviewCache removeObjectForKey:stringKey];
        [cardCache removeObjectForKey:key];[cardCache removeObjectForKey:stringKey];
    }
}
- (void)setHiddenPreview:(NSNumber *)seq forChat:(NSNumber *)cid {
    if(!cid)return;
    NSMutableDictionary *prefs=[NSMutableDictionary dictionaryWithDictionary:[self dialogPreference:cid] ?: [NSDictionary dictionary]];
    if(seq)[prefs setObject:seq forKey:@"localHiddenPreview"];
    else if([prefs objectForKey:@"localHiddenPreview"])[prefs removeObjectForKey:@"localHiddenPreview"];
    else return;
    if(saveCache(prefs,[self detailPath:@"dialog" identifier:cid]))[dialogPreferences setObject:prefs forKey:[cid description]];
}
- (NSArray *)maskDeletedRows:(NSArray *)items {
    if(![removedIDs count])return items;
    NSMutableArray *filtered=nil;
    NSUInteger index=0;
    for(NSDictionary *item in items){
        id seq=[item objectForKey:@"seq"];
        if(seq && [removedIDs containsObject:sidNumber(seq)]){
            if(!filtered)filtered=[NSMutableArray arrayWithArray:items];
            NSDictionary *stub=[NSDictionary dictionaryWithObjectsAndKeys:seq,@"seq",[NSNumber numberWithBool:YES],@"local_removed",nil];
            [filtered replaceObjectAtIndex:index withObject:stub];
        }
        index++;
    }
    return filtered ?: items;
}
- (void)mergeVisibleMessage:(NSDictionary *)message {
    if([removedIDs count] && [removedIDs containsObject:sidNumber([message objectForKey:@"seq"])])return;
    long long seq=number([message objectForKey:@"seq"]);
    if(seq<=0) { [rows addObject:message]; return; }
    NSUInteger low=0,high=[rows count];
    while(low<high) {
        NSUInteger middle=low+(high-low)/2;
        if(number([[rows objectAtIndex:middle] objectForKey:@"seq"])<seq) low=middle+1;
        else high=middle;
    }
    if(low<stampReady)stampReady=0;
    if(low<[rows count] && number([[rows objectAtIndex:low] objectForKey:@"seq"])==seq){
        if(!OCKeepStoredMessage([rows objectAtIndex:low],message))[rows replaceObjectAtIndex:low withObject:message];
    }
    else [rows insertObject:message atIndex:low];
}
- (CGRect)latestRowFrame {
    if(chat && table.tableFooterView){
        CGRect f=table.tableFooterView.frame;
        return CGRectMake(0,MAX(0,CGRectGetMaxY(f)-44),f.size.width,44);
    }
    if(![rows count]) return CGRectZero;
    return [table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:[rows count]-1 inSection:0]];
}
- (BOOL)isNearLatest {
    if(![rows count]) return YES;
    CGRect last=[self latestRowFrame];
    CGFloat visibleBottom=table.contentOffset.y+table.bounds.size.height;
    return CGRectGetMinY(last)<visibleBottom+12 && CGRectGetMaxY(last)>table.contentOffset.y;
}
- (UIBarButtonItem *)newNavControl:(NSString *)title image:(UIImage *)image action:(SEL)action {
    UIButton *button=[UIButton buttonWithType:UIButtonTypeCustom];
    button.frame=CGRectMake(0,0,34,32);
    button.font=[UIFont boldSystemFontOfSize:24];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [button setTitleColor:[UIColor lightGrayColor] forState:UIControlStateHighlighted];
    if(image) [button setImage:image forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return [[UIBarButtonItem alloc] initWithCustomView:button];
}
- (UIBarButtonItem *)chatControl:(BOOL)latest {
    if(latest) {
        if(!chatLatestItem) chatLatestItem=[self newNavControl:nil image:chatGlyph(YES) action:@selector(returnToLatest)];
        chatLatestItem.enabled=!busy;
        return chatLatestItem;
    }
    if(!chatRefreshItem) chatRefreshItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(manualRefresh)];
    chatRefreshItem.enabled=!busy;
    return chatRefreshItem;
}
- (void)collapseOlderInRecentRange {
    if(!chat || busy || selectedMessages || readingHistory || loadingOlder) return;
    NSUInteger count=[rows count];
    if(count<devicePolicy.residentRows+devicePolicy.read.historyPage) return;
    NSIndexPath *first=nil;
    for(NSIndexPath *path in [table indexPathsForVisibleRows]) {
        if(!first || path.row<first.row) first=path;
    }
    if(!first || first.row<devicePolicy.read.historyPage+devicePolicy.read.historyGuard) return;
    NSUInteger remove=devicePolicy.read.historyPage;
    CGRect oldFrame=[table rectForRowAtIndexPath:first];
    CGFloat offset=table.contentOffset.y-oldFrame.origin.y;
    NSUInteger newAnchor=(NSUInteger)first.row-remove;

    expandedHistory=NO;
   
    for(NSUInteger i=0;i<remove;i++) {
        id seq=[[rows objectAtIndex:i] objectForKey:@"seq"];
        if(seq) [measureCache removeObjectForKey:seq];
    }
    BOOL animated=[UIView areAnimationsEnabled];
    [UIView setAnimationsEnabled:NO];
    stampReady=0;[rows removeObjectsInRange:NSMakeRange(0,remove)];
    table.tableHeaderView=older;
    [self reloadTable];
    CGRect newFrame=[table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:newAnchor inSection:0]];
    CGFloat extent=MAX(0,table.contentSize.height-table.bounds.size.height);
    table.contentOffset=CGPointMake(0,MIN(extent,MAX(0,newFrame.origin.y+offset)));
    [UIView setAnimationsEnabled:animated];
}
- (void)returnToLatest {
    if(busy || !chat) return;
    if(quoteContext) { [self showPage:pageTitle ?: OCT(@"聊天",@"Chat")]; return; }
    followLatest=YES;
    [self scrollToLatest];
    [self collapseOlderInRecentRange];
    [self updateLatestControl];
    [self manualRefresh];
}
- (void)finishFollowingLatest:(NSNumber *)generation {
    if(number(generation)!=historyGeneration || !chat || !followLatest || readingHistory || loadingOlder || [self tableInteractionPending]) return;
    [self scrollToLatest];
    [self updateLatestControl];
}
- (void)manualRefresh {
    if(busy || readingHistory) return;
    lastFetch=0;
    if(chat) {
        manualChecks++;
        [self request:@"dialogs.get" params:[self dialogParams]];
    } else [self refresh];
}
- (void)updateLatestControl {
    if(!chat) return;
    if(![rows count]) return;
    [self updateLatestControlForFrame:[self latestRowFrame]];
}
- (void)updateLatestControlForFrame:(CGRect)latest {
    if(!chat || ![rows count]) return;
    BOOL scrolledUp=quoteContext || !CGRectIntersectsRect(latest,table.bounds);
    if(latestControlVisible==scrolledUp) return;
    latestControlVisible=scrolledUp;
    UIBarButtonItem *control=[self chatControl:scrolledUp];
    nav.rightBarButtonItem=control;
    if(spinner.superview==bar)alignActivity(spinner,bar);
    control.enabled=!busy;
}
- (BOOL)tableInteractionPending {
    NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
    // A cancelled touch can be swallowed by a system sheet. Do not block the UI forever.
    if(touchingScreen && now-lastTouchEvent>2 && !table.tracking) touchingScreen=NO;
    return touchingScreen || now-lastTouchEvent<.18 || now-lastUserScroll<.25;
}
- (void)scrollViewDidScroll:(UIScrollView *)scroll {
    if(scroll==table) readViewportDirty=YES;
    if(scroll==table && (table.dragging || table.decelerating)) {
        openingTail=NO;
        lastUserScroll=[NSDate timeIntervalSinceReferenceDate];
        if(!chat || ![rows count]) return;
        // During a drag the last row usually stays fixed. Re-query only when
        // the table geometry or the conversation tail has actually changed.
        CGFloat extent=table.contentSize.height;
        long long sequence=number([record([rows lastObject]) objectForKey:@"seq"]);
        if(tailGeneration!=historyGeneration || tailCount!=[rows count] || tailSequence!=sequence ||
           tailContentHeight!=extent || CGRectIsEmpty(tailRect)){
            tailRect=[self latestRowFrame];tailGeneration=historyGeneration;
            tailCount=[rows count];tailSequence=sequence;tailContentHeight=extent;
        }
        CGRect last=tailRect;
        CGRect viewport=table.bounds;
        followLatest=CGRectGetMinY(last)<CGRectGetMaxY(viewport)+12 && CGRectGetMaxY(last)>CGRectGetMinY(viewport);
        [self updateLatestControlForFrame:last];
    }
}
- (void)scrollViewWillBeginDragging:(UIScrollView *)scroll {
    if(scroll==table && chat){
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(warmBubbleSnapshots) object:nil];
        if([rows count]){tailRect=CGRectZero;openingTail=NO;[self endMessagePress];}
    }
    if(scroll==detailPage.tableView && showingSearch) [messageSearchInput resignFirstResponder];
    if(scroll==detailPage.tableView && [detailPage.title isEqual:OCT(@"群成员",@"Members")]) [memberSearch resignFirstResponder];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scroll willDecelerate:(BOOL)decelerate {
    BOOL pull=OCFeedPull(scroll.contentOffset.y,scroll.contentSize.height,scroll.bounds.size.height,scroll.contentInset.top,scroll.contentInset.bottom);
    if(pull && scroll==table && !chat && !searching && !addMode)[self pullMaster:section];
#if OC_MODERN_SDK
    else if(pull && scroll==padList && padList && chat)[self pullMaster:padSection];
#endif
    else if(pull && showingMoments && scroll==detailPage.tableView && detailNavigation.topViewController==detailPage){
        feedToTop=!displayedMoment;
        [self refreshMomentsFromTitle];
    }
    if(!decelerate){bitmapScanNeeded=YES;[self scheduleMedia];}
    if(scroll==table && !decelerate) {
        [self collapseOlderInRecentRange];
        [self updateLatestControl];
        ocFlushScrollTiming();
        if(chat)[self scheduleBubbleSnapshotWarm];
    }
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scroll {
    bitmapScanNeeded=YES;[self scheduleMedia];
    if(scroll==table) {
        [self collapseOlderInRecentRange];
        [self updateLatestControl];
        ocFlushScrollTiming();
        if(chat)[self scheduleBubbleSnapshotWarm];
    }
}
- (void)showOlderWindow {
    expandedHistory=YES;
}
- (void)olderPageWork:(NSArray *)args {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSString *error=nil;
    HistoryStore *store=[[HistoryStore alloc] initWithPath:[args objectAtIndex:0] error:&error];
    long long anchor=number([args objectAtIndex:2]), cid=number([args objectAtIndex:1]);
    NSDictionary *page=[store confirmedMessagesBefore:anchor chat:cid limit:devicePolicy.read.historyPage error:&error];
    if(!page && !error){
        page=[store confirmedPageBefore:anchor chat:cid error:&error];
        if(number([page objectForKey:@"has_more"]) && !OCBeforeTouchesAnchor([page objectForKey:@"messages"],anchor))page=nil;
    }
    if(page && [[page objectForKey:@"messages"] count]==0 && [[page objectForKey:@"has_more"] boolValue]) page=nil;
    if(!page && (!store || (!error && [[args objectAtIndex:4] boolValue]))){
        NSArray *cached=store?[store messagesBefore:anchor chat:cid limit:devicePolicy.read.historyPage error:&error]:
            [HistoryStore recoverVersionTwo:[args objectAtIndex:0] chat:cid before:anchor limit:devicePolicy.read.historyPage];
        if(cached && !store)error=nil;
        if(cached)page=[NSDictionary dictionaryWithObjectsAndKeys:cached,@"messages",
            [NSNumber numberWithBool:[cached count]>=devicePolicy.read.historyPage],@"has_more",
            [NSNumber numberWithBool:YES],@"localOnly",nil];
    }
    [store release];
    id result=error ?: (page ?: (id)[NSNull null]);
    NSArray *delivery=[NSArray arrayWithObjects:[args objectAtIndex:3],[args objectAtIndex:2],result,[args objectAtIndex:5],nil];
    [self performSelectorOnMainThread:@selector(olderPageReady:) withObject:delivery waitUntilDone:YES];
    [pool drain];
}
- (BOOL)fillOpeningIfNeeded {
    if(!chat || !historyLoaded || readingHistory || busy || activeRequest || loadingOlder || catchUp ||
       detailNavigation || mediaNavigation || quoteContext || leavingChat || !followLatest || selectedMessages ||
       networkUnavailable || expandedHistory || openingFillAttempted || table.tableHeaderView!=older || ![rows count] ||
       [NSDate timeIntervalSinceReferenceDate]<historyRetryAt || [self tableInteractionPending])return NO;
    long long first=number([[rows objectAtIndex:0] objectForKey:@"seq"]);
    NSUInteger count=OCOpeningFillLimit([rows count],first,RecentChatCount,YES,openingFillAttempted);
    if(!count)return NO;
    openingFillAttempted=fillingOpening=loadingOlder=YES;
    startingAutomaticRequest=YES;
    [self request:@"messages.getHistory" params:[NSDictionary dictionaryWithObjectsAndKeys:
        chat,@"chat_id",@"before",@"dir",[NSNumber numberWithLongLong:first],@"anchor_seq",
        [NSNumber numberWithUnsignedInteger:count],@"limit",known,@"known",nil]];
    startingAutomaticRequest=NO;
    return YES;
}
- (void)loadOlder {
    if((busy && !passiveRequest) || readingHistory || loadingOlder || !chat || ![rows count] || table.tableHeaderView!=older) return;
    openingFillAttempted=YES;
    openingTail=NO;followLatest=NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(settleOpeningAtLatest) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(scrollToLatest) object:nil];
    readingHistory=YES;
    NSArray *args=[NSArray arrayWithObjects:[self historyDBPath],chat,[[rows objectAtIndex:0] objectForKey:@"seq"],[NSNumber numberWithUnsignedInteger:historyGeneration],[NSNumber numberWithBool:networkUnavailable],[NSNumber numberWithUnsignedInteger:historyReadEpoch],nil];
    if([args count]!=6) { readingHistory=NO; return; }
    [NSThread detachNewThreadSelector:@selector(olderPageWork:) toTarget:self withObject:args];
}
- (void)olderPageReady:(NSArray *)delivery {
    if(!chat || [delivery count]!=4 || !OCHistoryReadMatches(historyGeneration,historyReadEpoch,number([delivery objectAtIndex:0]),number([delivery objectAtIndex:3])))return;
    if(busy || [self tableInteractionPending]) {
        [self performSelector:@selector(olderPageReady:) withObject:delivery afterDelay:.2];
        return;
    }
    readingHistory=NO;
    if(![rows count] || number([delivery objectAtIndex:1])!=number([[rows objectAtIndex:0] objectForKey:@"seq"])) return;
    id page=[delivery objectAtIndex:2];
    if([page isKindOfClass:[NSString class]]) { [self setStatus:page]; return; }
    if(page==[NSNull null]) page=nil;
    if(page) {
        NSArray *items=[page objectForKey:@"messages"];
        if(![items count]) { if(![[page objectForKey:@"has_more"] boolValue]) table.tableHeaderView=nil; return; }
        BOOL cropped=[items count]>devicePolicy.read.historyPage;
        if(cropped) items=[items subarrayWithRange:NSMakeRange([items count]-devicePolicy.read.historyPage,devicePolicy.read.historyPage)];
        NSDictionary *earlier=[[rows objectAtIndex:0] copy];
        NSDictionary *olderRow=[items lastObject];
        long long earlierTime=OCMilliseconds(number([earlier objectForKey:@"created_at"]));
        long long olderTime=OCMilliseconds(number([olderRow objectForKey:@"created_at"]));
        [earlier release];
        if([[page objectForKey:@"localOnly"] boolValue]){
            needsLatestCoverage=YES;catchUp=YES;
        }else if(earlierTime>0 && olderTime>0 && olderTime>earlierTime && !networkUnavailable) {
            // Local cached page does not line up in time with the current window.
            // Backfill the older range from the server instead of stitching a bad gap.
            if([NSDate timeIntervalSinceReferenceDate]<historyRetryAt){[self setStatus:OCT(@"请稍后重试",@"Try again shortly")];return;}
            loadingOlder=YES;
            [self request:@"messages.getHistory" params:[NSDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",@"before",@"dir",[[rows objectAtIndex:0] objectForKey:@"seq"] ?: [NSNumber numberWithInt:0],@"anchor_seq",[NSNumber numberWithInt:devicePolicy.read.historyPage],@"limit",known,@"known",nil]];
            return;
        }
        BOOL more=[[page objectForKey:@"has_more"] boolValue] || cropped;
        CGFloat offset=table.contentOffset.y-[table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]].origin.y;
        NSIndexSet *indices=[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,[items count])];
        [self showOlderWindow];
        stampReady=0;[rows insertObjects:items atIndexes:indices];
        BOOL animated=[UIView areAnimationsEnabled];
        [UIView setAnimationsEnabled:NO];
        if(!more) table.tableHeaderView=nil;
        [self reloadTable];
        table.contentOffset=CGPointMake(0,MAX(0,offset+[table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:[items count] inSection:0]].origin.y)); [UIView setAnimationsEnabled:animated]; [self updateLatestControl]; return;
    }
    if([NSDate timeIntervalSinceReferenceDate]<historyRetryAt){[self setStatus:OCT(@"请稍后重试",@"Try again shortly")];return;}
    loadingOlder=YES;
    [self request:@"messages.getHistory" params:[NSDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",@"before",@"dir",[[rows objectAtIndex:0] objectForKey:@"seq"] ?: [NSNumber numberWithInt:0],@"anchor_seq",[NSNumber numberWithInt:devicePolicy.read.historyPage],@"limit",known,@"known",nil]];
}
- (void)refreshContactsIfStale {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshContactsIfStale) object:nil];
    NSInteger directory=chat && padList?padSection:section;
    if(!token || (chat && (!padList || padList.dragging || padList.decelerating)) ||
       directory>1 || (directory==1 && contactsShowGroups) || detailNavigation || searching || addMode || networkUnavailable)return;
    NSDate *stamp=[contactRows count]?[[contactRows objectAtIndex:0] objectForKey:@"presence_date"]:nil;
    if(contactsLoaded && !contactsDirty && (![contactRows count] || ([stamp isKindOfClass:[NSDate class]] && -[stamp timeIntervalSinceNow]<120)))return;
    if(busy) {
        if(passiveRequest) [self performSelector:@selector(refreshContactsIfStale) withObject:nil afterDelay:.24];
        return;
    }
    nextPresenceFetch=[NSDate timeIntervalSinceReferenceDate]+120;
    startingAutomaticRequest=YES;
    [self request:@"friends.list" params:[NSDictionary dictionary]];
    startingAutomaticRequest=NO;
}
- (void)updateStatusButton {
    if(section || chat || searching || !token)return;
    NSString *caption=myMode(record([meProfile objectForKey:@"user"]));
    nav.leftBarButtonItem=[[[UIBarButtonItem alloc] initWithTitle:caption style:UIBarButtonItemStyleBordered target:self action:@selector(statusOptions)] autorelease];
}
- (void)statusOptions {
    if(chat || section || detailNavigation || dismissibleChatSheet)return;
    [self openContactForm:[NSNumber numberWithInt:6]];
}
- (NSString *)contactStatus:(NSDictionary *)item {
    NSString *state=networkUnavailable?nil:field(item,@"presence");
    NSString *custom=field(item,@"presence_text");
    if(custom && state)return [NSString stringWithFormat:@"%@ · %@",state,custom];
    return custom ?: state ?: @"";
}
- (void)refreshMyRows {
    if(!chat && section>=2) {
        [self setStatus:OCT(@"仅在前台接收消息",@"Receives messages while open")];
        [rows setArray:[self homeItems:section]];
        [self reloadTable];
    }
}
- (NSArray *)homeItems:(NSInteger)tab {
    NSMutableArray *items=[NSMutableArray array];
        NSString *title=tab==2?OCT(@"朋友圈",@"Moments"):OCT(@"我的资料",@"My profile");
        NSString *detail=tab==2?OCT(@"查看好友动态",@"Updates from friends"):[NSString stringWithFormat:@"UID %lld",uid];
        if(tab==2) {
            [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:title,@"title",detail,@"preview",@"moments",@"route",nil]];
            [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:OCT(@"公开法庭",@"Public court"),@"title",OCT(@"浏览案件与公开复审意见",@"Cases and public reviews"),@"preview",@"court",@"route",nil]];
            NSArray *titles=[OCT(@"群发现 表情包广场 主题装扮 小程序 开放平台",@"Groups Stickers Themes MiniApps Developers") componentsSeparatedByString:@" "];
            NSArray *links=[@"groups plaza themes apps open" componentsSeparatedByString:@" "];
            NSArray *notes=[NSArray arrayWithObjects:OCT(@"浏览推荐群聊，搜索并申请加入",@"Find and join public groups"),OCT(@"浏览、投稿和管理我的收藏",@"Browse, publish and save stickers"),OCT(@"我的主题与主题商店",@"My themes and theme store"),OCT(@"管理本机小程序，浏览商店",@"Installed apps and store"),OCT(@"管理我创建的应用",@"Manage developer apps"),nil];
            for(NSUInteger i=0;i<[titles count];i++) [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:[titles objectAtIndex:i],@"title",[notes objectAtIndex:i],@"preview",[links objectAtIndex:i],@"route",nil]];
        }
        if(tab==3) {
            NSDictionary *me=[meProfile objectForKey:@"user"] ?: meProfile;
            [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:field(me,@"nickname") ?: OCT(@"我的账号",@"My account"),@"title",[NSString stringWithFormat:@"%@ · %@\n%@",field(me,@"username") ?: @"",field(me,@"uid_code") ?: [NSString stringWithFormat:@"UID %lld",uid],field(me,@"bio") ?: OCT(@"暂无个人简介",@"No bio")],@"preview",nil]];
            [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:OCT(@"我的举报",@"My reports"),@"title",OCT(@"查看举报进度",@"Track reports"),@"preview",nil]];
            id balance=[meProfile objectForKey:@"coin_balance"];
            [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:OCT(@"旧币",@"Coins"),@"title",balance?[NSString stringWithFormat:OCT(@"余额 %@ 旧币",@"Balance %@ coins"),balance]:OCT(@"点按查询余额",@"Tap for balance"),@"preview",nil]];
            [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:OCT(@"设置",@"Settings"),@"title",OCT(@"账号安全、通知与本地存储",@"Security, alerts and storage"), @"preview",nil]];
        }
    return items;
}
- (void)refresh {
    if(restoringStartup || !login.hidden || previewPanel || detailNavigation || leavingChat) return;
    if(chat && !readingHistory && !historyLoaded && !quoteContext) {
        openingReadPending=NO;
        readingHistory=YES;
        [NSThread detachNewThreadSelector:@selector(readHistoryWork:) toTarget:self withObject:[NSArray arrayWithObjects:[self pageCache],[NSNumber numberWithUnsignedInteger:historyGeneration],[self historyDBPath],chat,[NSNumber numberWithUnsignedInteger:historyReadEpoch],nil]];
        return;
    }
    if(busy)return;
    if(chat && historyLoaded && [NSDate timeIntervalSinceReferenceDate]<historyRetryAt) { catchUp=YES; return; }
    if(searching) { [self findFriend]; return; }
    if(!chat && section==3 && !meProfile) {
        if(![rows count]) [self refreshMyRows];
        [self request:@"users.me" params:[NSDictionary dictionary]]; return;
    }
    if(!chat && section>=2) { [self refreshMyRows]; return; }
    if(!chat && section==1) {
        [self refreshContactsIfStale];
        return;
    }
    if(readingHistory) return;
    if(!chat && ![rows count] && [[self cachedDialogs] count]){[rows setArray:[self visibleDialogs:dialogSnapshot]];[self reloadTable];}
    if([NSDate timeIntervalSinceReferenceDate]-lastFetch<10 && [rows count]) { [self setStatus:OCT(@"已读取缓存，稍后可刷新",@"Cached · Refresh later")]; return; }
    lastFetch=[NSDate timeIntervalSinceReferenceDate];
    if(chat) {
        [self refreshChatTail];
    }
    else [self request:@"dialogs.get" params:[self dialogParams]];
}
- (void)refreshChatTail {
        long long top=liveTop;
        if(!startingAutomaticRequest && top<0) for(NSDictionary *dialog in [self cachedDialogs]) {
            if(number([dialog objectForKey:@"chat_id"])==number(chat) && [dialog objectForKey:@"top_seq"]) {
                top=MAX(top,number([dialog objectForKey:@"top_seq"]));
                break;
            }
        }
        liveTop=top;
        long long cached=historyAnchor;
        if(!ocNeedsAfter(top,cached,needsLatestCoverage) && top>=0 && ([rows count] || top==0)) {
            catchUp=NO; [self setStatus:OCT(@"已读取本地消息 · 前台同步中",@"Cached · Syncing")]; return;
        }
        // Keep the confirmed tail separate from optimistic sends. Never step over a hole.
        BOOL latest=ocFetchTail(top,cached,needsLatestCoverage,RecentChatCount);
        // Browsing an older page must not snap the reader to the bottom.
        if(latest && !followLatest && [rows count]) { catchUp=YES; return; }
        if(latest) latestRequests++; else deltaRequests++;
        catchUp=NO;
        NSNumber *anchor=[NSNumber numberWithLongLong:latest?0:cached];
        [self request:@"messages.getHistory" params:[NSDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",latest?@"before":@"after",@"dir",anchor,@"anchor_seq",[NSNumber numberWithInt:RecentChatCount],@"limit",known,@"known",nil]];

    }
- (void)updateSendGlyph {
    BOOL empty=![[self composerText] length];
    [nativeSend setImage:empty && hasMic?voiceGlyph():chatSendGlyph() forState:UIControlStateNormal];
    nativeSend.enabled=voiceHeld || (empty?(!busy && hasMic):(!busy || [pendingFIFO count] || passiveRequest));
}
- (void)refreshMic {
    if(!micInitialized)return;
    hasMic=voiceAvailable();
    if(!hasMic && voiceHeld)[self abortVoice];
    [self updateSendGlyph];
    [[NSString stringWithFormat:@"input=%d",hasMic] writeToFile:[cacheRoot stringByAppendingPathComponent:@"audio-health.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
- (void)setupMic {
    if(!micInitialized) {
        AudioSessionInitialize(NULL,NULL,voiceInterrupt,self);
        micInitialized=YES;
        if(AudioSessionAddPropertyListener(OCInputAvailable,voiceRoute,self))
            AudioSessionAddPropertyListener(kAudioSessionProperty_AudioRouteChange,voiceRoute,self);
    }
    [self refreshMic];
}
- (void)clearVoiceHint { if(!voiceHeld)[self setComposerPlaceholder:OCT(@"输入消息",@"Message")]; }
- (void)voiceHint:(NSString *)hint {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(clearVoiceHint) object:nil];
    [self setComposerPlaceholder:hint];
    [self performSelector:@selector(clearVoiceHint) withObject:nil afterDelay:1.4];
}
- (void)finishVoiceControls {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(beginVoice) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(voiceClock) object:nil];
    voiceHeld=voiceCancelArmed=NO;
    [self setComposerInteractionEnabled:YES];attachButton.enabled=YES;[self clearVoiceHint];[self updateSendGlyph];
}
- (void)abortVoice {
    if(!voiceHeld)return;
    voiceStop(&recording,NO);
    [self finishVoiceControls];
}
- (BOOL)queueVoice:(NSData *)data {
    if(!data)return NO;
    NSNumber *duration=[NSNumber numberWithUnsignedInt:([data length]-44)*1000/(VoiceRate*2)];
    return [self queueChatItem:[NSDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",data,@"voiceData",duration,@"duration_ms",@"voice.wav",@"filename",@"audio/wav",@"mime",[NSNumber numberWithInt:3],@"type",pendingID(),@"random_id",nil]];
}
- (void)voicePrompt {
    [self setComposerPlaceholder:voiceCancelArmed?(voiceSeconds>=60?OCT(@"已暂停 · 下滑继续",@"Paused · Slide back"):OCT(@"松开取消 · 下滑继续",@"Release to cancel · Slide back")):
        [NSString stringWithFormat:OCT(@"录音 %d″ · 上滑取消",@"%d″ · Slide up to cancel"),voiceSeconds]];
}
- (void)voiceClock {
    if(!voiceHeld || !recording.queue)return;
    int seconds=0;BOOL failed=NO;
    NSData *part=voiceDrain(&recording,voiceCancelArmed,&seconds,&failed);
    if(failed || (part && ![self queueVoice:part])){
        [self abortVoice];[self voiceHint:OCT(@"录音中断，检查待发消息",@"Stopped · Check unsent clips")];return;
    }
    if(part)voiceSentPart=YES;
    if(voiceSeconds!=seconds){voiceSeconds=seconds;[self voicePrompt];}
    [self performSelector:@selector(voiceClock) withObject:nil afterDelay:.20 inModes:[NSArray arrayWithObject:NSRunLoopCommonModes]];
}
- (void)voiceTrace {
    [[NSString stringWithFormat:@"input=%d stage=%d status=%d bytes=%u failed=%d",hasMic,recording.stage,(int)recording.status,(unsigned)recording.bytes,recording.failed] writeToFile:[cacheRoot stringByAppendingPathComponent:@"audio-health.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
- (void)beginVoice {
    if(!voiceHeld)return;
    [self stopVoicePlayback];
    if(!active || !chat || [[self composerText] length] || !voiceStart(&recording)) {
        [self abortVoice];[self voiceTrace];[self voiceHint:OCT(@"无法录音，请检查麦克风",@"Check microphone")];return;
    }
    [self voiceClock];
}
- (void)voiceDown:(UIButton *)button event:(UIEvent *)event {
    if(!chat || busy || !hasMic || [[self composerText] length] || voiceHeld)return;
    UITouch *touch=[[event touchesForView:button] anyObject];if(!touch)return;
    voiceY=[touch locationInView:screen].y;
    voiceHeld=YES;voiceSeconds=0;voiceCancelArmed=voiceSentPart=NO;
    [self setComposerInteractionEnabled:NO];attachButton.enabled=NO;
    [self setComposerPlaceholder:OCT(@"按住录音",@"Hold to record")];
    [self performSelector:@selector(beginVoice) withObject:nil afterDelay:.24 inModes:[NSArray arrayWithObject:NSRunLoopCommonModes]];
}
- (void)voiceDrag:(UIButton *)button event:(UIEvent *)event {
    UITouch *touch=[[event touchesForView:button] anyObject];
    if(!voiceHeld || !touch)return;
    BOOL cancel=voiceCancelZone(voiceY,[touch locationInView:screen].y);
    if(cancel!=voiceCancelArmed){voiceCancelArmed=cancel;[self voicePrompt];}
}
- (void)voiceUp:(UIButton *)button event:(UIEvent *)event {
    if(!voiceHeld)return;
    [self voiceDrag:button event:event];
    BOOL canSend=!voiceCancelArmed && active && chat && voiceAvailable();
    NSData *full=nil;
    NSData *tail=voiceEnd(&recording,canSend,&full);[self voiceTrace];
    [self finishVoiceControls];
    if(!canSend){[self voiceHint:OCT(@"已取消本段录音",@"Clip canceled")];return;}
    if(full && ![self queueVoice:full])return;
    if(tail)[self queueVoice:tail];
    else if(recording.failed)[self voiceHint:OCT(@"录音失败",@"Recording failed")];
    else if(!full && !voiceSentPart)[self voiceHint:OCT(@"录音太短，请按住至少一秒",@"Hold for at least one second")];
}
- (void)sendText {
    if((busy && ![pendingFIFO count] && !passiveRequest) || voiceHeld || !chat || ![[self composerText] length]) return;
    if([[self composerText] length]>500) { [self setStatus:OCT(@"最多输入 500 个字符",@"Limit 500 characters")]; [self composerResign]; return; }
    NSString *body=[self composerText];
    NSMutableDictionary *params=[NSMutableDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",[NSNumber numberWithInt:1],@"type",body,@"body",pendingID(),@"random_id",nil];
    if(replySequence) {
        [params setObject:body forKey:@"local_draft"];
        cJSON *json=cJSON_CreateObject();
        cJSON_AddStringToObject(json,"text",[body UTF8String]);
        cJSON *quote=cJSON_AddObjectToObject(json,"quote");
        NSString *identifier=[NSString stringWithFormat:@"%@:%@",chat,replySequence];
        cJSON_AddStringToObject(quote,"id",[identifier UTF8String]);
        char *encoded=cJSON_PrintUnformatted(json);
        if(encoded) {
            NSString *encodedBody=[NSString stringWithUTF8String:encoded];
            [params setObject:encodedBody forKey:@"body"];
            [params setObject:encodedBody forKey:@"text"];
            [params setObject:replySequence forKey:@"reply_seq"];
            free(encoded);
        }
        cJSON_Delete(json);
    } else [params setObject:body forKey:@"text"];
    if([self queueChatItem:params]){
        [self setComposerText:@""];if(replySequence)[self clearComposerReply];
    }
}
- (void)revocationFailed:(NSNumber *)generation {
    if(!token && !previousAccountToken && pollEpoch==[generation unsignedIntegerValue])
        [self setStatus:OCT(@"仅已在本机退出",@"Signed out locally only")];
}
- (void)revokeTicket:(NSArray *)job {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    BOOL confirmed=NO;
    @try{
        Wire *channel=[[[Wire alloc] init] autorelease];
        NSDictionary *reply=[channel call:@"auth.logout" params:[NSDictionary dictionary] token:[job objectAtIndex:0]];
        confirmed=number([reply objectForKey:@"ok"])!=0;
    }@catch(NSException *e){confirmed=[[e reason] isEqual:@"UNAUTHORIZED"];}
    if(!confirmed)[self performSelectorOnMainThread:@selector(revocationFailed:) withObject:[job objectAtIndex:1] waitUntilDone:NO];
    [pool drain];
}
- (void)expireCurrentSession {
    if(!token || expiringSession)return;
    expiringSession=YES;
    addMode=NO;loadingOlder=NO;
    [self composerResign];
    if(voiceHeld)[self abortVoice];
    [chatReturnMoments release]; chatReturnMoments=nil;
    if(chat) {
        if(selectedMessages)[self endMessageSelection];
        [removedIDs release];removedIDs=nil;
        [pendingChoice release];pendingChoice=nil;
        [chat release]; chat=nil; composer.hidden=YES;
#if OC_TARGET == 200
        [self endMessagePress];
        [self installMainTable];
#endif
    }
    searching=NO;
    if(detailNavigation) [self dismissDetailAnimated:NO];
    [self back];
    expiringSession=NO;
}
- (void)done:(NSArray *)event {
    if([event count]!=7 || !activeRequest || number([event objectAtIndex:6])!=activeRequest)return;
    // UIKit 2 can still be resolving the touched cell until touchesEnded returns.
    if(transitioningPage || (table && !detailNavigation && login.hidden && [self tableInteractionPending])) {
        [self performSelector:@selector(done:) withObject:event afterDelay:0.15];
        return;
    }
    if([event count] && ([[event objectAtIndex:0] isEqual:@"local.momentPhoto"] || [[event objectAtIndex:0] isEqual:@"local.groupReport"]))draftSubmitting=NO;
    activeRequest=0;
    BOOL wasPassive=passiveRequest;
    passiveRequest=NO;
    [self setBusy:NO];
    if(number([event objectAtIndex:4])!=uid)return;
    id requestedSession=[event objectAtIndex:5];
    if(requestedSession!=(token ?: (id)[NSNull null]))return;
    if(pendingPeer && wasPassive)[self performSelector:@selector(openPendingPeer) withObject:nil afterDelay:0];
    NSString *method=[event objectAtIndex:0];
    id r=[event objectAtIndex:1];
    if(token && ([r isEqual:@"UNAUTHORIZED"] || [r isEqual:OCT(@"服务器返回 401",@"Server returned 401")])){
        [self expireCurrentSession];return;
    }
    if(ocOffline(r)) [self networkChanged:YES];
    else if([r isKindOfClass:[NSDictionary class]] && ![method isEqual:@"local.deleteMessages"]) [self networkChanged:NO];
    if([pendingFIFO count])[self performSelector:@selector(drainPending) withObject:nil afterDelay:.02];
    if([method isEqual:@"local.outbox"]){
        NSDictionary *entry=[event objectAtIndex:2];
        BOOL ok=outboxAck(r,entry);
        if(outboxOwner==uid){
            if(ok)[self acknowledgePending:entry];else [pendingFIFO removeObject:entry];
            if(ocOffline(r))[pendingFIFO removeAllObjects];
        }
        BOOL current=[chat isEqual:[entry objectForKey:@"chat_id"]];
        if(current)[self renderPending];
        [self updateSendGlyph];
        if(!ok && ![r isEqual:@"UNAUTHORIZED"] && ![r isEqual:OCT(@"服务器返回 401",@"Server returned 401")]){
            if(current)[self setStatus:ocOffline(r)?OCT(@"无网络",@"Offline"):OCT(@"未发送",@"Not sent")];
            return;
        }
        if(ok && !current)return;
        if(ok && !record([r objectForKey:@"message"])){
            liveTop=MAX(liveTop,number([r objectForKey:@"seq"]));catchUp=YES;
            [self continueCatchUp];return;
        }
    }
    if(!chat && (section==0 || [r isKindOfClass:[NSDictionary class]])) [self setStatus:pageTitle];
    if([method isEqual:@"messages.read"]) { [self finishRead:r params:[event objectAtIndex:2]]; return; }
    if([method isEqual:@"moments.notifications.read"]){
        inboxReadInFlight=NO;
        if(record(r) && (![r objectForKey:@"ok"] || number([r objectForKey:@"ok"])))inboxReadFloor=0;
        noticeDue=[NSDate timeIntervalSinceReferenceDate]+15;return;
    }
    if([method isEqual:@"moments.notifications.unread"]){
        if(inboxCountRequest!=inboxGeneration || inboxOpen)return;
        if(record(r) && plainValue([r objectForKey:@"unread_count"])){
            NSInteger raw=(NSInteger)MAX(0,MIN(9999,number([r objectForKey:@"unread_count"])));
            inboxReadFloor=MIN(inboxReadFloor,raw);
            noticeUnread=raw-inboxReadFloor;
            [self updateDiscoverButton];[self syncApplicationBadge];
        }
        return;
    }
    if([method isEqual:@"moments.feed"] || [method isEqual:@"moments.user"]){
        if(ocOffline(r) || ([r isKindOfClass:[NSString class]] && ([r hasPrefix:@"RATE_LIMIT"] || [r hasPrefix:@"FLOOD_WAIT"]))){
            int minimum=[r hasPrefix:@"FLOOD_WAIT_"]?(int)MIN(86400,number([r substringFromIndex:11])):0;
            feedFailures++;
            NSTimeInterval retry=[NSDate timeIntervalSinceReferenceDate]+ocRetrySeconds(feedFailures,minimum);
            feedDue=MAX(feedDue,retry);
        }else if(record(r))feedFailures=0;
    }
    if(feedToTop && ([method isEqual:@"moments.feed"] || [method isEqual:@"moments.user"]) && number([[event objectAtIndex:2] objectForKey:@"before_id"])==0){
        feedToTop=NO;
        if(record(r) && showingMoments && !displayedMoment && detailNavigation.topViewController==detailPage && !detailPage.tableView.dragging)
            [detailPage.tableView setContentOffset:CGPointZero animated:NO];
    }
    if([method isEqual:@"moments.like"]){
        pendingLikeID=0;
        [self updateLikeButton:nil];
    }
    if(number([event objectAtIndex:3])!=historyGeneration) {
        // The account check above still applies. A successful mutation belongs
        // to the post, even if the originating detail page has already closed.
        if(token && record(r) && ([method hasPrefix:@"moments."] || [method isEqual:@"local.momentPhoto"]))
            [self handleMoments:[method isEqual:@"local.momentPhoto"]?@"moments.create":method result:r params:[event objectAtIndex:2]];
        if(wasPassive && [method isEqual:@"dialogs.get"] && record(r) && token)[self mergeDialogs:r];
        if(chat && !historyLoaded && !readingHistory)[self refresh];
        else if(chat && historyLoaded && catchUp)[self continueCatchUp];
        else if(!chat && section==1 && !contactsShowGroups)[self refreshContactsIfStale];
        return;
    }
    if([method isEqual:@"report.mine"] || [method isEqual:@"report.penalties"]){
        [self finishReportTab:[method isEqual:@"report.penalties"]?1:0 response:r];return;
    }
    if([r isKindOfClass:[NSString class]] && detailPage.tableView.tableFooterView.tag==2913 &&
        ((showingMoments && [method hasPrefix:@"moments."]) || ([method isEqual:@"chat.members.diff"] && [detailPage.title isEqual:OCT(@"群成员",@"Members")])))
        listHint(detailPage.tableView,ocOffline(r)?OCT(@"无网络",@"Offline"):OCT(@"加载失败",@"Could not load"));
    BOOL contactResult=contactAlertRequest && contactAlertRequest==number([event objectAtIndex:6]);
    if(contactResult){
        contactAlertRequest=0;
        if(contactGeneration!=detailGeneration || ![self requestInboxVisible])return;
    }
    if([r isKindOfClass:[NSString class]]) {
        if([method isEqual:@"chat.onlineCount"])return;
        if([method isEqual:@"redpacket.detail"] || [method isEqual:@"redpacket.claim"]){
            if([claimPacketID isEqual:[[event objectAtIndex:2] objectForKey:@"packet_id"]])
                listHint(detailPage.tableView,ocOffline(r)?OCT(@"无网络，联网后请刷新",@"Offline. Refresh when connected."):OCT(@"请刷新核对红包状态",@"Refresh to check packet status"));
            return;
        }
        if([method hasPrefix:@"me.scratch."] && [r rangeOfString:@"SCRATCH_EXHAUSTED"].location!=NSNotFound){
            scratchLeft=0;if([detailPage.title isEqual:OCT(@"旧币",@"Coins")])[self renderWallet];return;
        }
        if([method hasPrefix:@"me.scratch."]) { scratchLeft=-2; if([detailPage.title isEqual:OCT(@"旧币",@"Coins")]) [self renderWallet]; }
        if([method isEqual:@"messages.getHistory"] && ([r hasPrefix:@"FLOOD_WAIT_"] || ocOffline(r) || [r isEqual:@"RATE_LIMITED"] || [r isEqual:@"CACHE_REUSE_REQUIRED"] || (!loadingOlder && !quoteContext))) {
            int minimum=[r hasPrefix:@"FLOOD_WAIT_"]?(int)number([r substringFromIndex:11]):0;
            historyRetryAt=[NSDate timeIntervalSinceReferenceDate]+ocRetrySeconds(++historyFailures,minimum);
            if(!loadingOlder && !quoteContext)catchUp=YES;
        }
        if([r isEqual:@"NETWORK_UNAVAILABLE"]) r=OCT(@"无网络连接",@"No connection");
        if([method hasPrefix:@"titles."]) {
            if([r isEqual:@"INSUFFICIENT_COINS"]) r=OCT(@"旧币不足",@"Not enough coins");
            else if([r isEqual:@"TITLE_TAKEN"]) r=OCT(@"称号名称已被使用",@"Title already taken");
            else if([r isEqual:@"INVALID_TITLE"]) r=OCT(@"称号名称不符合要求",@"Invalid title");
        }
        if(viewingMomentImage && [method isEqual:@"media.getUrls"]) { [self useMomentThumb:r]; return; }
        if([method isEqual:@"media.getUrls"] && [self useChatThumb])return;
        if(contactResult) { [self notify:OCT(@"操作失败",@"Action failed") message:r]; return; }
        loadingOlder=fillingOpening=NO;
    if(!wasPassive) [self composerResign];
        if([method isEqual:@"titles.catalog"]) {
            titleLoadFailed=YES;
            if(showingTitleCatalog) [self renderTitleCatalog];
        }
        if(detailNavigation) {
            if([method isEqual:@"dialogs.setSettings"] || ([method isEqual:@"chats.updateGroup"] && [detailPage.title isEqual:OCT(@"群资料",@"Group info")])) [self renderDetail];
            if([method isEqual:@"messages.search"] && showingSearch && searchParams && searchLoading) { searchLoading=NO; [self renderSearch:searchMatches remote:remoteSearchStarted]; }
            if(!wasPassive || ocOffline(r)) [self notify:OCT(@"操作失败",@"Action failed") message:r];
        } else if(wasPassive || (ocOffline(r) && token)) [self setStatus:pageTitle];
        else if([method isEqual:@"dialogs.get"] || [method isEqual:@"users.me"] || [method isEqual:@"messages.getHistory"] || [method isEqual:@"friends.list"]) [self setStatus:OCT(@"同步暂停",@"Sync paused")];
        else [self notify:OCT(@"操作未完成",@"Action incomplete") message:r];
        return;
    }
    if(contactResult && [method isEqual:@"chats.preview"]){
        [detailGroup release]; detailGroup=[[[event objectAtIndex:2] objectForKey:@"chat_id"] retain];
        [self pushRequestResult];
    }
    if([method isEqual:@"local.reportMessages"] && (!record(r) || ([r objectForKey:@"ok"] && !number([r objectForKey:@"ok"])))){
        [self notify:OCT(@"举报未提交",@"Report not submitted") message:field(r,@"error")];return;
    }
    BOOL submittedForm=[formOperation isEqual:method] && remarkField!=nil;
    if(submittedForm){
        if(formFromOutside)[self slideDetailOut];
        else [self cancelRemark];
    }
    if([self handleExtraResponse:method result:r params:[event objectAtIndex:2]]) return;
    if([self handleDetailResponse:method result:r params:[event objectAtIndex:2]]) return;
    if([method isEqual:@"friends.list"]) {
        id friends=[r objectForKey:@"friends"];
        if(![friends isKindOfClass:[NSArray class]]) return;
        [contactRows removeAllObjects];
        [self invalidateContactOrder];
        contactsLoaded=YES; contactsDirty=NO;
        for(NSDictionary *entry in friends) {
            if(!record(entry))continue;
            NSDictionary *person=[entry objectForKey:@"user"];
            if(![person isKindOfClass:[NSDictionary class]]) continue;
            NSNumber *who=[person objectForKey:@"user_id"] ?: [person objectForKey:@"uid"];
            if(!who) continue;
            [self rememberPeople:[NSArray arrayWithObject:person]];
            NSString *state=field(entry,@"presence_status") ?: field(person,@"presence_status");
            NSString *presence=[state isEqual:@"busy"]?OCT(@"忙碌",@"Busy"):([state isEqual:@"online"]?OCT(@"在线",@"Online"):([state isEqual:@"offline"]?OCT(@"离线",@"Offline"):nil));
            id visible=[entry objectForKey:@"is_online"] ?: [person objectForKey:@"is_online"] ?: [entry objectForKey:@"online"] ?: [person objectForKey:@"online"];
            if(!presence && plainValue(visible)) presence=number(visible)?OCT(@"在线",@"Online"):OCT(@"离线",@"Offline");
            NSString *mode=field(entry,@"presence_mode") ?: field(person,@"presence_mode");
            if([mode isEqual:@"invisible"] || [state isEqual:@"invisible"])presence=OCT(@"离线",@"Offline");
            else if([mode isEqual:@"busy"] && [presence isEqual:OCT(@"在线",@"Online")])presence=OCT(@"忙碌",@"Busy");
            NSString *custom=field(entry,@"presence_text") ?: field(person,@"presence_text");
            [contactRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                field(entry,@"remark") ?: field(person,@"nickname") ?: field(person,@"username") ?: OCT(@"联系人",@"Friends"),@"title",
                who,@"peer_user_id",[entry objectForKey:@"chat_id"] ?: [NSNumber numberWithInt:0],@"chat_id",
                field(entry,@"remark") ?: @"",@"remark",presence ?: @"",@"preview",presence ?: @"",@"presence",custom ?: @"",@"presence_text",field(person,@"title") ?: @"",@"honor",[NSDate date],@"presence_date",[NSNumber numberWithLongLong:mediaID(person,@"avatar_media_id",@"avatar_url")],@"avatar_media_id",nil]];
        }
        NSArray *ordered=[self alphabetizedChoices:contactRows];
        [contactRows setArray:ordered]; sortedContactRows=[ordered retain];
        [self refreshDialogTitles];
        if(detailUser && [self contactForUser:detailUser]) {
            NSString *path=[self detailPath:@"user" identifier:detailUser];
            NSDictionary *old=[NSDictionary dictionaryWithContentsOfFile:path];
            if([[old objectForKey:@"request_sent"] boolValue]) {
                NSMutableDictionary *confirmed=[NSMutableDictionary dictionaryWithDictionary:old];
                [confirmed removeObjectForKey:@"request_sent"];
                [confirmed setObject:[NSNumber numberWithBool:YES] forKey:@"is_friend"];
                saveCache(confirmed,path);
                if([self profileBlocksActive]) [self renderDetail];
            }
        }
        if(!chat && section==1 && !contactsShowGroups) [self filterContacts:queryField];
        saveCache(contactRows,[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"page-%lld-1.plist",uid]]);
        if(!chat && section==1)[self setStatus:OCT(@"联系人 · 可筛选或搜索用户",@"Filter or find friends")];
        saveCache(profiles,[self profilesPath]);
    } else if([method isEqual:@"users.get"]) {
        [self invalidateContactOrder];
        NSArray *people=[r objectForKey:@"users"];
        if(![people isKindOfClass:[NSArray class]])return;
        [self rememberPeople:people];
        NSMutableSet *changedPeers=[NSMutableSet set];
        for(NSDictionary *person in people){
            long long peer=number([record(person) objectForKey:@"user_id"]);
            if(peer>0)[changedPeers addObject:[NSNumber numberWithLongLong:peer]];
        }
        for(NSUInteger i=0;i<[contactRows count];i++){
            NSDictionary *entry=[contactRows objectAtIndex:i];
            NSNumber *peer=sidNumber([entry objectForKey:@"peer_user_id"]);
            if(!peer || ![changedPeers containsObject:peer])continue;
            NSDictionary *person=[profiles objectForKey:[peer description]];
            long long mid=mediaID(person,@"avatar_media_id",@"avatar_url");
            if(!person || mid==number([entry objectForKey:@"avatar_media_id"]))continue;
            NSMutableDictionary *updated=[NSMutableDictionary dictionaryWithDictionary:entry];
            [updated setObject:[NSNumber numberWithLongLong:mid] forKey:@"avatar_media_id"];
            [contactRows replaceObjectAtIndex:i withObject:updated];
        }
        saveCache(profiles,[self profilesPath]);
        saveCache(contactRows,[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"page-%lld-1.plist",uid]]);
        if(section==1 && !chat && !searching && !contactsShowGroups)[self filterContacts:queryField];
    } else if([method isEqual:@"users.me"]) {
        [self storeAccountResult:r]; serviceRoleChecked=YES;
#if OC_MODERN_SDK
#endif
        NSDictionary *account=[r objectForKey:@"user"];
        [self saveCoinBalance:[r objectForKey:@"coin_balance"] ?: [account objectForKey:@"coin_balance"] ?:
            [r objectForKey:@"coins"] ?: [account objectForKey:@"coins"] ?:
            [r objectForKey:@"balance"] ?: [account objectForKey:@"balance"]];
        saveCache(meProfile,[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"me-%lld.plist",uid]]);
        if([detailPage.title isEqual:OCT(@"旧币",@"Coins")]) { if(!scratchPending){scratchLeft=-1;[self renderWallet];[self fetchScratchState];} }
        else if([detailPage.title isEqual:OCT(@"设置",@"Settings")]) [self renderSettings];
        else if(section==3 && !chat) [self refreshMyRows];
    } else if([method isEqual:@"chats.openDirect"]) {
        NSNumber *cid=[r objectForKey:@"chat_id"] ?: [[r objectForKey:@"chat"] objectForKey:@"chat_id"];
        if(number(cid)>0) {
            NSDictionary *person=[profiles objectForKey:[[[event objectAtIndex:2] objectForKey:@"peer_user_id"] description]];
            NSMutableDictionary *dialog=[NSMutableDictionary dictionaryWithDictionary:[[r objectForKey:@"chat"] isKindOfClass:[NSDictionary class]]?[r objectForKey:@"chat"]:[NSDictionary dictionary]];
            [dialog setObject:cid forKey:@"chat_id"];
            [dialog setObject:[[event objectAtIndex:2] objectForKey:@"peer_user_id"] forKey:@"peer_user_id"];
            if(!field(dialog,@"title")) [dialog setObject:field(person,@"nickname") ?: field(person,@"username") ?: OCT(@"聊天",@"Chat") forKey:@"title"];
            if(detailNavigation && detailUser) [self openDialogFromDetail:dialog];
            else [self openDialog:dialog];
        }
        else [self setStatus:OCT(@"未返回会话",@"Chat unavailable")];
    } else if([method isEqual:@"users.find"]) {
        searching=YES;
        nav.title=OCT(@"添加联系人",@"Add contact");
        nav.leftBarButtonItem=ocCloseButton(self,@selector(back));
        id list=[r objectForKey:@"users"] ?: [r objectForKey:@"items"];
        id one=[r objectForKey:@"user"] ?: [r objectForKey:@"profile"];
        if(![list isKindOfClass:[NSArray class]] || ![list count]) list=one?[NSArray arrayWithObject:one]:nil;
        [rows removeAllObjects];
        for(id person in list) {
            if(![person isKindOfClass:[NSDictionary class]]) continue;
            long long who=number([person objectForKey:@"uid"] ?: [person objectForKey:@"user_id"] ?: [person objectForKey:@"id"]);
            if(who<=0 || who==uid) continue;
            [self rememberPeople:[NSArray arrayWithObject:person]];
            NSString *name=field(person,@"nickname") ?: field(person,@"display_name") ?: field(person,@"username") ?: OCT(@"用户",@"User");
            [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:name,@"title",[NSNumber numberWithLongLong:who],@"uid",
                [NSString stringWithFormat:OCT(@"UID %lld · 点按申请添加",@"UID %lld · Tap to add"),who],@"preview",nil]];
            if([rows count]>=30) break;
        }
        [self reloadTable];
        table.contentOffset=CGPointZero;
        saveCache(profiles,[self profilesPath]);
        [self setStatus:[rows count]?OCT(@"请选择要添加的人",@"Select a person"):OCT(@"未找到其他用户",@"No other users found")];
    } else if([method isEqual:@"friends.request"]) {
        [self setStatus:OCT(@"好友申请已发送",@"Request sent")];
    } else if([method isEqual:@"media.getUrls"]) {
        [self offerImage:r];
    } else if([method isEqual:@"auth.login"]) {
        [self acceptLogin:r];
    } else if([method isEqual:@"messages.send"] || [method isEqual:@"local.outbox"] || [method isEqual:@"redpacket.send"]) {
        if([method isEqual:@"local.outbox"]) [bitmapFailures removeAllObjects];
        NSDictionary *sent=[event objectAtIndex:2];
    if(![method isEqual:@"local.outbox"] && [[self composerText] isEqual:[sent objectForKey:@"local_draft"] ?: [sent objectForKey:@"body"]]) { [self setComposerText:@""]; }
        NSDictionary *message=[r objectForKey:@"message"];
        if([message isKindOfClass:[NSDictionary class]]) {
            long long sentSeq=number([message objectForKey:@"seq"]);
            if(historyAnchor && sentSeq==historyAnchor+1) historyAnchor=sentSeq;
            else if(sentSeq>historyAnchor) catchUp=YES;
            liveTop=MAX(liveTop,sentSeq);
            recentGroupActivity=[NSDate timeIntervalSinceReferenceDate];
            [self mergeVisibleMessage:plistValue(message)];
            NSUInteger excess=OCTrimCount([rows count],devicePolicy.residentRows,devicePolicy.read.historyPage);
            if(!selectedMessages && !expandedHistory && excess){stampReady=0;[rows removeObjectsInRange:NSMakeRange(0,excess)];}
            [self reloadTable]; [self scrollToLatest];
        }
        readViewportDirty=YES;
        [self setStatus:[r objectForKey:@"local_error"] ?: OCT(@"已发送",@"Sent")];
    } else if([method isEqual:@"dialogs.get"]) {
        if([self mergeDialogs:r] && catchUp) [self continueCatchUp];
    } else {
        [self applyHistory:r params:[event objectAtIndex:2]];
    }
}
- (void)applyHistory:(NSDictionary *)r params:(NSDictionary *)params {
        id items=[r objectForKey:chat?@"messages":@"dialogs"] ?: [r objectForKey:@"items"];
        if(![items isKindOfClass:[NSArray class]]) { [self setStatus:OCT(@"没有可显示的数据",@"Nothing to display")]; return; }
        if(chat && ![items count]){
        OCPageMode mode=OCHistoryPageMode(r,[params objectForKey:@"dir"],number([params objectForKey:@"anchor_seq"]));
        loadingOlder=fillingOpening=NO;
        if(mode==OCPageEndOlder){
            table.tableHeaderView=nil;
            [self setStatus:pageTitle];
            return;
        }
        if(mode==OCPageMissingTarget){
            [self showMediaNotice:OCT(@"原消息不可用",@"Original unavailable")];
            return;
        }
        // No sequence proof: never infer a delete, move the cursor or
        // tear down the current viewport. A live send may already be here.
        catchUp=OCEmptyNeedsRetry(mode,liveTop,historyAnchor,needsLatestCoverage);
        if(catchUp){
            historyFailures++;
            historyRetryAt=[NSDate timeIntervalSinceReferenceDate]+ocRetrySeconds(historyFailures,0);
            [self setStatus:OCT(@"消息待同步",@"Sync pending")];
        }else if([rows count]){
            [self setStatus:OCT(@"本地记录",@"Cached history")];
        }else{
            table.tableHeaderView=nil;
            [self setStatus:pageTitle];
        }
        return;
    }
    id members=[r objectForKey:@"members"],users=[r objectForKey:@"users"];
        if(![members isKindOfClass:[NSArray class]])members=nil;
        if(![users isKindOfClass:[NSArray class]])users=nil;
        BOOL identityChanged=NO;
        for(NSDictionary *member in members){
            if(!record(member) || ![member objectForKey:@"group_nick"] || number([member objectForKey:@"user_id"])<=0)continue;
            NSString *key=[[member objectForKey:@"user_id"] description];
            NSString *nick=field(member,@"group_nick"),*old=[memberNames objectForKey:key];
            if(old==nick || [old isEqual:nick])continue;
            if(nick)[memberNames setObject:nick forKey:key];else [memberNames removeObjectForKey:key];
            identityChanged=YES;
        }
        NSUInteger beforeProfiles=presentationEpoch;
        [self rememberPeople:users];
        BOOL profilesChanged=beforeProfiles!=presentationEpoch;
        BOOL after=[[params objectForKey:@"dir"] isEqual:@"after"];
        if(profilesChanged){
            profilesPending=YES;
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flushDeferredProfiles) object:nil];
            [self performSelector:@selector(flushDeferredProfiles) withObject:nil afterDelay:.45];
        }
        if(identityChanged && !profilesChanged)[self invalidateSenderPresentation];
        if(chat && [[params objectForKey:@"dir"] isEqual:@"around"]) {
            NSNumber *target=[params objectForKey:@"anchor_seq"];
            NSArray *ordered=[self maskDeletedRows:orderedMessages(items)];
            if(!messageAtSequence(ordered,number(target))){[self showMediaNotice:OCT(@"原消息不可用",@"Original unavailable")];return;}
            stampReady=0;
            [rows setArray:ordered];
            [measureCache removeAllObjects];
            quoteContext=YES; followLatest=NO; expandedHistory=YES;
            table.tableHeaderView=[[r objectForKey:@"has_more_before"] boolValue]?older:nil;
            [self reloadTable];
            [self jumpToQuote:target];
            [self updateLatestControl];
            return;
        }
        BOOL latestPage=chat && [[params objectForKey:@"dir"] isEqual:@"before"] && number([params objectForKey:@"anchor_seq"])==0;
        NSArray *priorRows=latestPage?[NSArray arrayWithArray:rows]:nil;
        NSMutableArray *next=chat && !latestPage?[NSMutableArray arrayWithArray:rows]:[NSMutableArray array];
        if(latestPage) {
            needsLatestCoverage=NO;
            expandedHistory=NO;
            table.tableHeaderView=([items count] && (![r objectForKey:@"has_more_before"] || number([r objectForKey:@"has_more_before"])))?older:nil;
        }
        BOOL preservedNewer=NO,orderedAppend=NO;
        if(chat) {
            NSArray *incoming=[self maskDeletedRows:orderedMessages(items)];
            long long incomingMax=number([[incoming lastObject] objectForKey:@"seq"]);
            if(!loadingOlder && !quoteContext && (latestPage || after || [[params objectForKey:@"dir"] isEqual:@"live"])) {
                long long nextAnchor=incomingMax;
                // An 'after' catch-up page can only certify the contiguous
                // prefix after the current anchor. Advancing to its maximum
                // would mark a server-side or filtered gap as covered forever.
                if(after && !latestPage && historyAnchor>0 && [incoming count]){
                    long long cursor=historyAnchor;
                    for(NSDictionary *item in incoming){
                        long long seq=number([item objectForKey:@"seq"]);
                        if(seq<=cursor)continue;
                        if(seq==cursor+1)cursor=seq;
                        else break;
                    }
                    nextAnchor=cursor;
                }
                if(nextAnchor>historyAnchor || liveTop<=historyAnchor) {
                    historyAnchor=MAX(nextAnchor,historyAnchor);
                    historyFailures=0; historyRetryAt=0;
                } else {
                    historyRetryAt=[NSDate timeIntervalSinceReferenceDate]+ocRetrySeconds(++historyFailures,0);
                }
                readViewportDirty=YES;
            }
            if(latestPage) {
                next=OCLatestWindow(priorRows,incoming,RecentChatCount,
                    number([r objectForKey:@"has_more_before"])!=0,&preservedNewer);
                if([next count] && number([[next objectAtIndex:0] objectForKey:@"seq"])<=1)table.tableHeaderView=nil;
            } else if(![incoming count] || number([[incoming objectAtIndex:0] objectForKey:@"seq"])>number([[rows lastObject] objectForKey:@"seq"])){
                [next addObjectsFromArray:incoming];orderedAppend=YES;
            } else {
                NSMutableArray *merged=[NSMutableArray arrayWithCapacity:[rows count]+[incoming count]];
                NSUInteger i=0,j=0;
                while(i<[rows count] || j<[incoming count]) {
                    if(j>=[incoming count]) {
                        for(;i<[rows count];i++) [merged addObject:[rows objectAtIndex:i]];
                        break;
                    }
                    if(i>=[rows count]) {
                        for(;j<[incoming count];j++) [merged addObject:[incoming objectAtIndex:j]];
                        break;
                    }
                    NSDictionary *old=[rows objectAtIndex:i], *item=[incoming objectAtIndex:j];
                    long long a=number([old objectForKey:@"seq"]), b=number([item objectForKey:@"seq"]);
                    if(a<b) { [merged addObject:old]; i++; }
                    else if(b<a) { [merged addObject:item]; j++; }
                    else { [merged addObject:(OCKeepStoredMessage(old,item) || [old isEqual:item])?old:item]; i++; j++; }
                }
                next=merged;
            }
        } else {
            for(id item in items) if([next count]<60) [next addObject:item];
        }
        NSUInteger removed=0;
        if(chat && !selectedMessages && !loadingOlder && !latestPage && !expandedHistory && followLatest) {
            removed=OCTrimCount([next count],devicePolicy.residentRows,devicePolicy.read.historyPage);
            if(removed)[next removeObjectsInRange:NSMakeRange(0,removed)];
        }
        if(loadingOlder && !fillingOpening && [items count]) [self showOlderWindow];
        if((orderedAppend ? (removed || [next count]!=[rows count]) : ![next isEqualToArray:rows])) {
            BOOL atBottom=openingTail || followLatest || ![rows count];
            long long visibleSeq=number([[rows count]?[rows objectAtIndex:0]:nil objectForKey:@"seq"]);
            CGFloat anchorOffset=loadingOlder && [rows count]?table.contentOffset.y-[table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]].origin.y:0;
            NSArray *normalized=next;
            NSUInteger oldCount=[rows count], newCount=[normalized count];
            NSUInteger overlap=oldCount>removed?oldCount-removed:0;
            BOOL appendShape=chat && !latestPage && !loadingOlder && overlap>0 && newCount>overlap && newCount-overlap<=devicePolicy.read.historyPage;
            BOOL appendOnly=appendShape;
            for(NSUInteger i=0;!orderedAppend && appendOnly && i<overlap;i++)
                if([rows objectAtIndex:i+removed]!=[normalized objectAtIndex:i] && ![[rows objectAtIndex:i+removed] isEqual:[normalized objectAtIndex:i]]) appendOnly=NO;
            if(appendOnly) {
                NSMutableArray *paths=[NSMutableArray array];
                NSMutableArray *deleted=[NSMutableArray array];
                for(NSUInteger i=overlap;i<newCount;i++) [paths addObject:[NSIndexPath indexPathForRow:i inSection:0]];
                for(NSUInteger i=0;i<removed;i++) {
                    [deleted addObject:[NSIndexPath indexPathForRow:i inSection:0]];
                    id seq=[[rows objectAtIndex:i] objectForKey:@"seq"];
                    if(seq) [measureCache removeObjectForKey:seq];
                }
                if(removed)stampReady=0;
                [rows setArray:normalized];
                BOOL animated=[UIView areAnimationsEnabled];
                BOOL bulk=[paths count]>10;
                if(!ocMotion || !atBottom || bulk) [UIView setAnimationsEnabled:NO];
                if(removed) [table beginUpdates];
                if(removed) [table deleteRowsAtIndexPaths:deleted withRowAnimation:UITableViewRowAnimationTop];
                [table insertRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationBottom];
                if(removed) [table endUpdates];
                [UIView setAnimationsEnabled:animated];
                [table layoutIfNeeded];
                if(removed && [rows count]){
                    // Removing the old prefix can make the first surviving
                    // visible row gain a timestamp and 23pt of height. Rebind
                    // that one row; ordinary appends keep the fast path.
                    NSUInteger first=0;long long label=-1;
                    while(first<[rows count] && (label=[self minuteAtRow:first])<0)first++;
                    if(first<[rows count] && label>0){
#if OC_MODERN_SDK
                        [table reloadRowsAtIndexPaths:[NSArray arrayWithObject:[NSIndexPath indexPathForRow:first inSection:0]]
                                      withRowAnimation:UITableViewRowAnimationNone];
#else
                        // iPhone OS 2.0 SDK has no per-row reload API.
                        [table reloadData];[table layoutIfNeeded];
#endif
                    }
                }
            } else {
                NSMutableDictionary *retainedMeasures=[NSMutableDictionary dictionaryWithCapacity:MIN(newCount,240)];
                for(NSDictionary *item in normalized) {
                    id seq=[item objectForKey:@"seq"];
                    OCMessageLayout *measure=seq?[measureCache objectForKey:seq]:nil;
                    if(measure && (measure->source==item || [measure->source isEqual:item]))[retainedMeasures setObject:measure forKey:seq];
                }
                [measureCache setDictionary:retainedMeasures];
                stampReady=0;
                [rows setArray:normalized];
                [self reloadTable];
            }
            if(loadingOlder && visibleSeq && !(fillingOpening && followLatest)) {
                if([r objectForKey:@"has_more_before"] && ![[r objectForKey:@"has_more_before"] boolValue]) table.tableHeaderView=nil;
                [table layoutIfNeeded];
                for(NSUInteger i=0;i<[rows count];i++) if(number([[rows objectAtIndex:i] objectForKey:@"seq"])==visibleSeq) {
                    CGRect frame=[table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:i inSection:0]];
                    table.contentOffset=CGPointMake(0,MAX(0,frame.origin.y+anchorOffset));
                    break;
                }
            } else if(atBottom && appendOnly && !openingTail) {
                NSIndexPath *last=[NSIndexPath indexPathForRow:[rows count]-1 inSection:0];
                [table scrollToRowAtIndexPath:last atScrollPosition:UITableViewScrollPositionBottom animated:ocMotion];
                [self performSelector:@selector(finishFollowingLatest:) withObject:[NSNumber numberWithUnsignedInteger:historyGeneration] afterDelay:.35];
            } else if(atBottom) {
                [self scrollToLatest];
                if(latestPage || openingTail) [self performSelector:@selector(settleOpeningAtLatest) withObject:nil afterDelay:.1];
            }
        }
        if(historyAnchor>liveTop) liveTop=historyAnchor;
        NSDictionary *historyParams=params;
        if([[historyParams objectForKey:@"dir"] isEqual:@"after"]) {
            if([items count]>0 && number([r objectForKey:@"has_more_after"]) && historyAnchor>number([params objectForKey:@"anchor_seq"])) {
                needsLatestCoverage=YES;
                liveTop=MAX(liveTop,historyAnchor+1);
            }
        }
        if(preservedNewer) liveTop=MAX(liveTop,number([[rows lastObject] objectForKey:@"seq"]));
        catchUp=liveTop>historyAnchor || needsLatestCoverage;
        if(catchUp && !preservedNewer) [self performSelector:@selector(continueCatchUp) withObject:nil afterDelay:.05];
        [self updateLatestControl];
        if([[historyParams objectForKey:@"dir"] isEqual:@"before"] && [r objectForKey:@"has_more_before"] && ![[r objectForKey:@"has_more_before"] boolValue]) table.tableHeaderView=nil;
        if([rows count] && number([[rows objectAtIndex:0] objectForKey:@"seq"])==1)table.tableHeaderView=nil;
        loadingOlder=fillingOpening=NO;
        [self setStatus:sessionUnsaved?[NSString stringWithFormat:OCT(@"钥匙串 %ld · 登录仅本次有效",@"Keychain %ld · Session only"),(long)saveCode]:([rows count]?OCT(@"已更新 · 右上角刷新",@"Updated · Tap Refresh"):OCT(@"暂无消息",@"No messages"))];
}
- (NSString *)avatarPath:(NSNumber *)mid {
    if(pictureCacheUID!=uid) { [pictureCache removeAllObjects]; pictureCacheUID=uid; }
    NSString *path=mid?[pictureCache objectForKey:mid]:nil;
    if(path) return path;
    path=[[OCDataRoot() stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:[NSString stringWithFormat:@"image-%lld-%lld-thumb",uid,[mid longLongValue]]];
    if(mid) {
        if([pictureCache count]>=128) [pictureCache removeAllObjects];
        [pictureCache setObject:path forKey:mid];
    }
    return path;
}
- (void)avatarWork:(NSArray *)args {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    Wire *channel=[[Wire alloc] init];
    @try {
        NSDictionary *paths=[args objectAtIndex:1];
        NSMutableArray *items=[NSMutableArray array];
        for(NSNumber *mid in paths){
            NSString *path=[paths objectForKey:mid];
            if(imageWithinLimit(path,640,160000)){
                [self performSelectorOnMainThread:@selector(thumbArrived:) withObject:[NSArray arrayWithObjects:[args objectAtIndex:0],path,nil] waitUntilDone:NO];
            }else [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:mid,@"media_id",@"thumb",@"kind",nil]];
        }
        NSDictionary *result=![items count]?nil:[channel call:@"media.getUrls" params:[NSDictionary dictionaryWithObjectsAndKeys:[args objectAtIndex:2],@"chat_id",items,@"items",nil] token:[args objectAtIndex:0]];
        NSArray *links=[result objectForKey:@"urls"] ?: [result objectForKey:@"items"];
        NSMutableSet *completed=[NSMutableSet set];
        if([links isKindOfClass:[NSArray class]])for(NSDictionary *link in links){
            if(!record(link))continue;
            if(field(link,@"err")){
                NSNumber *failed=sidNumber([link objectForKey:@"media_id"]);
                if(failed && [paths objectForKey:failed] && terminalMediaError(field(link,@"err")))
                    [self performSelectorOnMainThread:@selector(thumbUnavailable:) withObject:[NSArray arrayWithObjects:[args objectAtIndex:0],[args objectAtIndex:2],failed,nil] waitUntilDone:NO];
                continue;
            }
            NSString *path=[paths objectForKey:sidNumber([link objectForKey:@"media_id"])];
            if(!path || [completed containsObject:path])continue;
            NSAutoreleasePool *one=[[NSAutoreleasePool alloc] init];
            @try {
                NSString *primary=field(link,@"url") ?: field(link,@"signed_url");
                for(int attempt=0;attempt<2;attempt++){
                    NSString *address=attempt?field(link,@"fallback_url"):primary;
                    if(attempt && [address isEqual:primary])break;
                    if([address hasPrefix:@"/"] && ![address hasPrefix:@"//"])address=[@"http://39.106.204.155" stringByAppendingString:address];
                    if(![address hasPrefix:@"http://"] && ![address hasPrefix:@"https://"])continue;
                    NSURL *url=[NSURL URLWithString:address];if(![url host])continue;
                    if(![OCThumbTransfer download:url to:path])continue;
                    [completed addObject:path];
                    [self performSelectorOnMainThread:@selector(thumbArrived:) withObject:[NSArray arrayWithObjects:[args objectAtIndex:0],path,nil] waitUntilDone:NO];
                    break;
                }
            } @catch(NSException *error){} @finally{[one drain];}
        }
    } @catch(NSException *e) { }
    [channel release];
    [self performSelectorOnMainThread:@selector(avatarDone:) withObject:[args objectAtIndex:0] waitUntilDone:NO];
    [pool drain];
}
- (void)avatarDone:(NSString *)accountToken {
    avatarLoading=NO;
    if(!token)return;
    bitmapScanNeeded=YES; [self scheduleMedia];
}
- (void)evictBitmap:(NSString *)path {
    if(!path)return;
    UIImage *image=[bitmapCache objectForKey:path];
    CGImageRef old=image.CGImage;
    NSUInteger size=old?CGImageGetBytesPerRow(old)*CGImageGetHeight(old):0;
    bitmapBytes-=MIN(size,bitmapBytes);
    [bitmapFailures removeObject:path];
    [bitmapCache removeObjectForKey:path];[bitmapOrder removeObject:path];
}
- (void)cacheBitmap:(UIImage *)image path:(NSString *)path {
    if(!path || !image) return;
    CGImageRef cg=image.CGImage;
    NSUInteger cost=cg?CGImageGetBytesPerRow(cg)*CGImageGetHeight(cg):0;
    const NSUInteger budget=devicePolicy.bitmapBudget;
    if([bitmapCache objectForKey:path])return;
    while([bitmapOrder count] && ([bitmapOrder count]>=devicePolicy.bitmapCount || bitmapBytes+cost>budget)) {
        [self evictBitmap:[bitmapOrder objectAtIndex:0]];
    }
    bitmapBytes+=cost;
    [bitmapOrder addObject:path]; [bitmapCache setObject:image forKey:path];
}
- (void)scheduleMedia {
    if(mediaScheduled || !active || (!bitmapScanNeeded && ![avatarPending count])) return;
    // On the single-core tier media work contends with the scrolling main
    // thread. Keep the request pending and start when the scroll settles.
    if(devicePolicy.movingDecode==0){
        BOOL scrolling=touchingScreen || table.tracking || table.dragging || table.decelerating;
#if OC_MODERN_SDK
        if(padList)scrolling=scrolling || padList.tracking || padList.dragging || padList.decelerating;
#endif
        if(scrolling)return;
    }
    mediaScheduled=YES;
    [self performSelector:@selector(pumpMedia) withObject:nil afterDelay:.018];
}
- (void)thumbUnavailable:(NSArray *)event {
    if(![token isEqual:[event objectAtIndex:0]])return;
    if([unavailableThumbnails count]>=256)[unavailableThumbnails removeAllObjects];
    [unavailableThumbnails addObject:[NSString stringWithFormat:@"%@:%@",[event objectAtIndex:1],[event objectAtIndex:2]]];
    [avatarAttempted removeObjectForKey:[event objectAtIndex:2]];
}
- (void)thumbArrived:(NSArray *)event {
    if(![token isEqual:[event objectAtIndex:0]]) return;
    [bitmapFailures removeObject:[event objectAtIndex:1]];
    bitmapScanNeeded=YES; [self scheduleMedia];
}
- (void)bindResource:(MediaView *)view identifier:(NSNumber *)mid scope:(NSNumber *)scope path:(NSString *)path {
    view.resourceID=number(mid);view.resourceScope=number(scope);
    if(!view.image || ![view.mediaPath isEqual:path])[self bindMedia:view path:path];
}
- (void)bindMedia:(MediaView *)view path:(NSString *)path {
    if(![view.mediaPath isEqual:path] && (view.mediaPath || path)) {
        view.mediaPath=path;
        view.image=path?[bitmapCache objectForKey:path]:nil;
    } else if(path && !view.image) view.image=[bitmapCache objectForKey:path];
    if(path && !view.image) { bitmapScanNeeded=YES; [self scheduleMedia]; }
    if([view isKindOfClass:[BubblePhoto class]])[view.superview viewWithTag:203].hidden=view.image!=nil;
}
- (void)bitmapWork:(NSArray *)job {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSMutableDictionary *results=[NSMutableDictionary dictionary];
    int left=number([job objectAtIndex:1]);
    // Check a screenful of cache keys but cap decompression work independently.
    for(NSString *path in [job objectAtIndex:0]){
        if(left<=0 && access([path fileSystemRepresentation],F_OK)==0)continue;
        NSAutoreleasePool *tile=[[NSAutoreleasePool alloc] init];
        id data=left>0?decodedThumb(readThumbnail(path)):nil;
        if(data)left--;
        [results setObject:data ?: (id)[NSNull null] forKey:path];
        [tile drain];
    }
    [self performSelectorOnMainThread:@selector(bitmapDone:) withObject:[NSArray arrayWithObjects:results,[job objectAtIndex:2],nil] waitUntilDone:NO];
    [pool drain];
}
- (void)updateMediaIn:(UIView *)view pending:(NSMutableArray *)pending {
    if(!view || view.hidden)return;
    if([view isKindOfClass:[MediaView class]]){
        MediaView *media=(MediaView *)view;
        NSString *path=media.mediaPath;
        if(!path || media.image)return;
        UIImage *cached=[bitmapCache objectForKey:path];
        if(cached){
            media.image=cached;
            if(media.tag==212)[media.superview viewWithTag:1115].hidden=YES;
            if([media isKindOfClass:[BubblePhoto class]])[media.superview viewWithTag:203].hidden=YES;
        }else if([bitmapFailures containsObject:path]){
            if(media.resourceID<=0 || [avatarPending count]>=devicePolicy.read.thumbnailBatch)return;
            NSNumber *mid=[NSNumber numberWithLongLong:media.resourceID];
            if([unavailableThumbnails count] && [unavailableThumbnails containsObject:[NSString stringWithFormat:@"%lld:%@",(long long)media.resourceScope,mid]])return;
            if([[avatarAttempted objectForKey:mid] doubleValue]>[NSDate timeIntervalSinceReferenceDate])return;
            if(![avatarPending objectForKey:mid])
                [avatarPending setObject:[NSArray arrayWithObjects:path,[NSNumber numberWithLongLong:media.resourceScope],nil] forKey:mid];
        }else if([pending count]<20 && ![pending containsObject:path])[pending addObject:path];
        return;
    }
    if([view isKindOfClass:[UILabel class]] || [view isKindOfClass:[UIImageView class]])return;
    if(view.tag==202 && [view isKindOfClass:[Bubble class]]){
        [self updateMediaIn:[view viewWithTag:204] pending:pending];return;
    }
    for(UIView *child in view.subviews)[self updateMediaIn:child pending:pending];
}
- (void)bitmapDone:(NSArray *)packet {
    bitmapLoading=NO;
    if(number([packet objectAtIndex:1])==mediaEpoch){
        NSDictionary *results=[packet objectAtIndex:0];
        for(NSString *path in results){
            id data=[results objectForKey:path];
            UIImage *image=[data isKindOfClass:[OCDecodedThumb class]]?[UIImage imageWithCGImage:((OCDecodedThumb *)data)->bitmap]:(data==[NSNull null]?nil:[UIImage imageWithData:data]);
            if(image){[bitmapFailures removeObject:path];[self cacheBitmap:image path:path];}
            else if(![bitmapCache objectForKey:path]){
                if([bitmapFailures count]>=256)[bitmapFailures removeAllObjects];
                [bitmapFailures addObject:path];
            }
        }
    }
    bitmapScanNeeded=YES;[self scheduleMedia];
}
- (void)bindAvatarIn:(UIView *)container name:(NSString *)name media:(NSNumber *)media {
    [self bindLetterAvatarIn:container name:name];
    if([name length] && number(media)>0) [self showAvatar:media in:container];
    else {
        MediaView *icon=(MediaView *)[container viewWithTag:212];
        if(icon.mediaPath) [self bindMedia:icon path:nil];
        icon.hidden=YES;
    }
}
- (void)bindLetterAvatarIn:(UIView *)container name:(NSString *)name {
    UILabel *initial=(UILabel *)[container viewWithTag:306];
    if([name length] && !initial) {
        initial=label(CGRectMake(8,8,42,42),20);
        initial.tag=306;
        initial.backgroundColor=[UIColor colorWithRed:.45 green:.55 blue:.66 alpha:1];
        initial.textColor=[UIColor whiteColor];
        initial.textAlignment=UITextAlignmentCenter;
        [container addSubview:initial];
    }
    initial.hidden=![name length];
    if([name length]){
        unichar first=[name characterAtIndex:0];
        // ASCII and common Han characters do not need a second substring on each reuse.
        if((first<128 || (first>=0x4e00 && first<=0x9fff)) && [initial.text length]==1 && [initial.text characterAtIndex:0]==first)return;
        initial.text=[name substringWithRange:[name rangeOfComposedCharacterSequenceAtIndex:0]];
    }
}
- (void)showAvatar:(NSNumber *)mid in:(UIView *)container {
    if(number(mid)<=0) return;
    NSString *path=[self avatarPath:mid];
    MediaView *view=(MediaView *)[container viewWithTag:212];
    if(!view) {
        view=[[[MediaView alloc] initWithFrame:CGRectMake(8,8,42,42)] autorelease];
        view.tag=212;
        view.contentMode=UIViewContentModeScaleAspectFill;
        view.clipsToBounds=YES;
        [container addSubview:view];
    }
    CGRect avatarFrame=CGRectMake(8,8,42,42);
    if(!CGRectEqualToRect(view.frame,avatarFrame))view.frame=avatarFrame;
    if(view.hidden)view.hidden=NO;
    if([container.subviews lastObject]!=view)[container bringSubviewToFront:view];
    [self bindResource:view identifier:mid scope:nil path:path];
}
- (NSDictionary *)makeAlphabetIndex:(NSArray *)items {
    NSMutableArray *starts=[NSMutableArray array], *letters=[NSMutableArray array];
    NSString *previous=nil;
    for(NSUInteger i=0;i<[items count];i++) {
        NSString *key=field([items objectAtIndex:i],@"alphabet");
        if(![key length]) continue;
        NSString *letter=[key hasPrefix:@"~"]?@"#":[key substringToIndex:1];
        if([letter isEqual:previous]) continue;
        [letters addObject:letter];
        [starts addObject:[NSNumber numberWithUnsignedInteger:[starts count]?i:0]];
        previous=letter;
    }
    return [letters count]?[NSDictionary dictionaryWithObjectsAndKeys:letters,@"letters",starts,@"starts",nil]:nil;
}
- (BOOL)contactsUseAlphabet {
    return !chat && section==1 && !searching && !addMode;
}
- (NSDictionary *)alphabetForTable:(UITableView *)t {
    if(t && t==padList)return padAlphabet;
    if(t==table) return [self contactsUseAlphabet]?contactAlphabetIndex:nil;
    if(t!=detailPage.tableView) return nil;
    return ([detailPage.title isEqual:OCT(@"群成员",@"Members")] || showingCardPicker || showingDestinationsList)?detailAlphabetIndex:nil;
}
- (void)reloadAlphabetDetail {
    [detailAlphabetIndex release]; detailAlphabetIndex=[[self makeAlphabetIndex:detailRows] retain];
    [detailPage.tableView reloadData];
}
- (NSArray *)sectionIndexTitlesForTableView:(UITableView *)t {
    return [[self alphabetForTable:t] objectForKey:@"letters"];
}
- (NSInteger)tableView:(UITableView *)t sectionForSectionIndexTitle:(NSString *)title atIndex:(NSInteger)index {
    NSArray *letters=[[self alphabetForTable:t] objectForKey:@"letters"];
    return index>=0 && index<[letters count]?index:0;
}
- (NSArray *)mySectionStarts:(UITableView *)t {
    if(t && t==padList){if(padSection!=3 || [padItems count]!=4)return nil;}
    else if(t!=table || chat || section!=3 || [rows count]!=4) return nil;
    static NSArray *starts;
    if(!starts) starts=[[NSArray alloc] initWithObjects:[NSNumber numberWithInt:0],[NSNumber numberWithInt:1],[NSNumber numberWithInt:3],nil];
    return starts;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t {
    return MAX(1,[[self sectionOffsets:t] count]);
}
- (NSArray *)sectionOffsets:(UITableView *)t {
    NSArray *starts=[self mySectionStarts:t] ?: [[self alphabetForTable:t] objectForKey:@"starts"];
    if([starts count] || t!=detailPage.tableView)return starts;
    if(showingMoments && displayedMoment)return detailPage.postSections;
    return [self profileBlocksActive]?profileSectionStarts:nil;
}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)part {
    if(t!=table && t!=padList && t!=detailPage.tableView)return 0;
    NSUInteger total=t==padList?[padItems count]:(t==table?[rows count]:[detailRows count]);
    NSArray *starts=[self sectionOffsets:t];
    if(![starts count])return part==0?total:0;
    if(part<0 || part>=[starts count]) return 0;
    NSUInteger start=[[starts objectAtIndex:part] unsignedIntegerValue];
    NSUInteger stop=part+1<[starts count]?[[starts objectAtIndex:part+1] unsignedIntegerValue]:total;
    return start<total && stop>start?MIN(total,stop)-start:0;
}
- (NSUInteger)flatIndex:(NSIndexPath *)path table:(UITableView *)t {
    if(!path || (t!=table && t!=padList && t!=detailPage.tableView)) return NSNotFound;
    NSArray *starts=[self sectionOffsets:t];
    if(![starts count])return path.section==0?path.row:NSNotFound;
    if(path.section>=[starts count])return NSNotFound;
    NSUInteger start=[[starts objectAtIndex:path.section] unsignedIntegerValue];
    NSUInteger end=path.section+1<[starts count]?[[starts objectAtIndex:path.section+1] unsignedIntegerValue]:(t==padList?[padItems count]:(t==table?[rows count]:[detailRows count]));
    return start<end && path.row<end-start?start+path.row:NSNotFound;
}
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)part {
    if(t==detailPage.tableView && showingTitleCatalog) return part==0?OCT(@"我的称号",@"My titles"):OCT(@"称号商城",@"Title store");
    return nil;
}
- (CGFloat)tableView:(UITableView *)t heightForHeaderInSection:(NSInteger)part {
    if([self mySectionStarts:t]) return part?12:5;
    if([self alphabetForTable:t])return 0;
    if(t==detailPage.tableView && showingTitleCatalog) return 28;
    if(t==detailPage.tableView && showingMoments && displayedMoment)return part?14:9;
    return t==detailPage.tableView && [self profileBlocksActive]?12:0;
}
- (CGFloat)tableView:(UITableView *)t heightForFooterInSection:(NSInteger)part {
    return t==detailPage.tableView && [self profileBlocksActive]?4:0;
}
- (NSDictionary *)detailEntryAtPath:(NSIndexPath *)path {
    NSUInteger index=[self flatIndex:path table:detailPage.tableView];
    return index<[detailRows count]?[detailRows objectAtIndex:index]:nil;
}
- (NSString *)cachedPicture:(NSDictionary *)row {
    long long mid=mediaID(row,@"media_id",@"body");
    return mid>0?[self avatarPath:[NSNumber numberWithLongLong:mid]]:nil;
}
- (void)fillSenderPresentation:(OCMessageLayout *)model row:(NSDictionary *)row {
    id layoutSender=messageSender(row);
    long long layoutSenderID=number(layoutSender);
    model->mine=uid && layoutSenderID==uid;
    NSString *layoutSenderKey=[layoutSender description];
    NSDictionary *layoutPerson=layoutSenderKey?[profiles objectForKey:layoutSenderKey]:nil;
    NSString *name=nil;
    if(model->mine){
        name=[OCT(@"我",@"Me") copy];
    }else{
        NSString *display=(layoutSenderKey?[memberNames objectForKey:layoutSenderKey]:nil) ?:
            field(layoutPerson,@"nickname") ?: field([row objectForKey:@"sender"],@"nickname") ?:
            field(row,@"sender_name") ?: field(layoutPerson,@"username") ?:
            [NSString stringWithFormat:OCT(@"用户 %lld",@"User %lld"),layoutSenderID];
        name=[readableEmoji(display) copy];
    }
    [model->senderName release];model->senderName=name;
    long long avatar=mediaID(layoutPerson,@"avatar_media_id",@"avatar_url");
    if(model->mine && avatar==0) avatar=mediaID([meProfile objectForKey:@"user"],@"avatar_media_id",@"avatar_url");
    model->avatarMedia=avatar;
    model->presentationEpoch=presentationEpoch;
}
// Cleanup only for layouts persisted by 0.5.x before 0.5.4.
static NSString *ocRowGeometryPath(NSString *root,long long owner,long long cid,BOOL english) {
    if(!root || owner<=0 || cid<=0)return nil;
    return [root stringByAppendingPathComponent:[NSString stringWithFormat:@"layout-v1-%lld-%lld-%@.plist",owner,cid,english?@"en":@"zh"]];
}
- (void)discardRowGeometryForChat:(long long)cid {
    if(cid<=0)return;
    if(uid>0 && cacheRoot){
        NSString *zh=ocRowGeometryPath(cacheRoot,uid,cid,NO),*en=ocRowGeometryPath(cacheRoot,uid,cid,YES);
        if(zh)unlink([zh fileSystemRepresentation]);
        if(en)unlink([en fileSystemRepresentation]);
    }
    [self clearBubbleSnapshots];
}
- (void)discardRowGeometryForCurrentAccount {
    if(uid>0 && cacheRoot){
        NSString *prefix=[NSString stringWithFormat:@"layout-v1-%lld-",uid];
        NSArray *files=[[NSFileManager defaultManager] contentsOfDirectoryAtPath:cacheRoot error:NULL];
        for(NSString *name in files){
            if(![name hasPrefix:prefix])continue;
            long long cid=[[name substringFromIndex:[prefix length]] longLongValue];
            NSString *oldPath=ocRowGeometryPath(cacheRoot,uid,cid,[name hasSuffix:@"-en.plist"]);
            if(oldPath && [[oldPath lastPathComponent] isEqualToString:name])unlink([oldPath fileSystemRepresentation]);
        }
    }
    [self clearBubbleSnapshots];
}
- (OCMessageLayout *)layoutForMessage:(NSDictionary *)row {
    id key=[row objectForKey:@"seq"];
    OCMessageLayout *saved=key?[measureCache objectForKey:key]:nil;
    if(saved && (saved->source==row || [saved->source isEqual:row])){
        if(saved->source!=row){[row retain];[saved->source release];saved->source=row;}
        if(saved->presentationEpoch!=presentationEpoch)[self fillSenderPresentation:saved row:row];
        ++layoutHits;saved->lastUse=layoutHits+layoutMisses;return saved;
    }
    NSTimeInterval missStart=[NSDate timeIntervalSinceReferenceDate];
    ++layoutMisses;
    OCMessageLayout *model=[[[OCMessageLayout alloc] init] autorelease];
    model->source=[row retain];model->lastUse=layoutHits+layoutMisses;
    model->quote=[messageQuote(row,number(chat)) retain];
    NSInteger kind=number([row objectForKey:@"type"]);
    model->kind=kind;
    model->video=videoMessage(row);
    model->photo=!model->video && isImage(row);
    model->sticker=model->photo && stickerImage(row);
    model->file=!model->video && isFileMessage(row);
    model->card=kind==8 || kind==7 || kind==5 || model->file;
    model->forward=!model->card && !model->photo && !model->video && kind!=3 && [field(row,@"body") hasPrefix:@"[[OC_FWD_V1]]"];
    if(kind==3){
        long long ms=voiceMilliseconds(row);
        model->size=CGSizeMake(100+floor(MIN(ms,60000)*.00165),24);
        model->text=[(ms?[NSString stringWithFormat:@"%lld″",(ms+999)/1000]:OCT(@"语音",@"Voice")) copy];
    }
    else if(model->video){
        long long w=movieValue(row,@"width"),h=movieValue(row,@"height");
        if(!w || !h){w=movieValue(row,@"w");h=movieValue(row,@"h");}
        model->size=CGSizeMake(164,w>0 && h>w?150:105);
    }else if(model->photo)model->size=model->sticker?styleUI->sticker:styleUI->photo;
    else if(model->card)model->size=CGSizeMake(styleUI->cardWidth-22,styleUI->cardHeight-9);
    else if(model->forward){
        CGFloat height=[[[self forwardRecord:row] objectForKey:@"preview_height"] floatValue];
        model->size=CGSizeMake(164,MAX(19,height)+45);
    }else{
        static UIFont *font;
        if(!font)font=[[UIFont systemFontOfSize:16] retain];
        model->text=[readableEmoji(bodyText(row)) copy];
        // The bounded text-measure cache already persists the same key.
        CGSize size=ocMeasuredTextSize(model->text,font,205);
        if(devicePolicy.tier==0 && !model->quote && size.height<=379 && [model->text length]){
            static NSUInteger nextSnapshotID;
            model->snapshotSerial=++nextSnapshotID;
        }
        model->size=CGSizeMake(MIN(205,ceil(size.width)),size.height);
    }
    // Cache the sender presentation with the row so scrolling only flips
    // precomputed strings instead of rescanning names and profiles per reuse.
    [self fillSenderPresentation:model row:row];
    if(key){
        // Retain the other measurements when browsing a long history.
        if([measureCache count]>=devicePolicy.measurements && !saved){
            // A bounded sample avoids sorting the cache or moving a list on every height hit.
            id victim=nil;NSUInteger coldest=~(NSUInteger)0;unsigned samples=0;
            for(id candidate in measureCache){
                OCMessageLayout *entry=[measureCache objectForKey:candidate];
                if(!victim || entry->lastUse<coldest){coldest=entry->lastUse;victim=candidate;}
                if(++samples==6)break;
            }
            if(victim)[measureCache removeObjectForKey:victim];
        }
        [measureCache setObject:model forKey:key];
    }
    double missMS=([NSDate timeIntervalSinceReferenceDate]-missStart)*1000.0;
    layoutMissTimed++;layoutMissTotalMS+=missMS;
    if(missMS>layoutMissPeakMS)layoutMissPeakMS=missMS;
    return model;
}
- (void)clearBubbleSnapshots {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(warmBubbleSnapshots) object:nil];
    // Visible cells must not keep a stale pixel copy after a palette change,
    // memory warning or history clear. They fall back to the live labels now.
    for(UITableViewCell *cell in [table visibleCells]){
        UIView *container=[cell.contentView viewWithTag:101];
        UIView *bubble=[container viewWithTag:202];
        if([bubble isKindOfClass:[Bubble class]])[(Bubble *)bubble dropStaticImage];
    }
    [bubbleSnapshots removeAllObjects];
    [bubbleSnapshotOrder removeAllObjects];
    bubbleSnapshotBytes=0;
    snapshotWarmChat=0;snapshotWarmFrom=snapshotWarmTo=snapshotWarmCursor=0;
}
- (void)storeBubbleSnapshot:(UIImage *)image forKey:(NSNumber *)key {
    if(!image || !key || [bubbleSnapshots objectForKey:key])return;
    if(!bubbleSnapshots)bubbleSnapshots=[[NSMutableDictionary alloc] init];
    if(!bubbleSnapshotOrder)bubbleSnapshotOrder=[[NSMutableArray alloc] init];
    NSUInteger bytes=(NSUInteger)MAX(1.0,image.size.width*image.size.height*4.0);
    while([bubbleSnapshotOrder count] && ([bubbleSnapshotOrder count]>=20 || bubbleSnapshotBytes+bytes>2*1024*1024)){
        NSNumber *victim=[bubbleSnapshotOrder objectAtIndex:0];
        UIImage *old=[bubbleSnapshots objectForKey:victim];
        if(old){
            NSUInteger oldBytes=(NSUInteger)MAX(1.0,old.size.width*old.size.height*4.0);
            bubbleSnapshotBytes=oldBytes>bubbleSnapshotBytes?0:bubbleSnapshotBytes-oldBytes;
        }
        [bubbleSnapshots removeObjectForKey:victim];
        [bubbleSnapshotOrder removeObjectAtIndex:0];
    }
    [bubbleSnapshots setObject:image forKey:key];
    [bubbleSnapshotOrder addObject:key];
    bubbleSnapshotBytes+=bytes;
}
- (void)scheduleBubbleSnapshotWarm {
    if(devicePolicy.tier!=0 || !chat)return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(warmBubbleSnapshots) object:nil];
    [self performSelector:@selector(warmBubbleSnapshots) withObject:nil afterDelay:.12];
}
- (void)warmBubbleSnapshots {
    if(devicePolicy.tier!=0 || !chat || !uiReady || transitioningPage || detailNavigation || leavingChat)return;
    if(!table || !active || selectedMessages || dismissibleChatSheet || table.dragging || table.decelerating || ![rows count])return;
    if([self tableInteractionPending]){if(!touchingScreen)[self scheduleBubbleSnapshotWarm];return;}
    NSArray *visible=[table indexPathsForVisibleRows];
    if(![visible count])return;
    NSInteger first=NSIntegerMax,last=-1;
    for(NSIndexPath *path in visible){
        if(path.row<first)first=path.row;
        if(path.row>last)last=path.row;
    }
    if(last<0)return;
    long long cid=number(chat);
    NSInteger from=MAX(0,first-5),to=MIN((NSInteger)[rows count]-1,last+5);
    if(snapshotWarmChat!=cid || snapshotWarmFrom!=from || snapshotWarmTo!=to){
        snapshotWarmChat=cid;snapshotWarmFrom=from;snapshotWarmTo=to;snapshotWarmCursor=from;
    }
    if(snapshotWarmCursor<from)snapshotWarmCursor=from;
    if(snapshotWarmCursor>to)return;
    NSInteger index=snapshotWarmCursor,examined=0,created=0;
    while(index<=to && examined<8 && created<1){
        examined++;
        NSDictionary *row=[rows objectAtIndex:index];
        if([self minuteAtRow:index]<0 || [self isSystemNotice:row]){index++;continue;}
        OCMessageLayout *layout=[self layoutForMessage:row];
        if(!layout || !layout->snapshotSerial){index++;continue;}
        NSNumber *key=[NSNumber numberWithUnsignedInteger:layout->snapshotSerial];
        if(![bubbleSnapshots objectForKey:key]){
            CGFloat width=MAX(49,ceil(layout->size.width)+34),height=layout->size.height+21;
            UIImage *image=ocRenderBubbleSnapshot(layout->text,width,height,layout->mine);
            if(image)[self storeBubbleSnapshot:image forKey:key];
            created++;
        }
        index++;
    }
    snapshotWarmCursor=index;
    if(index<=to && snapshotWarmChat==cid)
        [self performSelector:@selector(warmBubbleSnapshots) withObject:nil afterDelay:.03];
}
- (CGSize)sizeFor:(NSDictionary *)row { return [self layoutForMessage:row]->size; }
- (long long)minuteAtRow:(NSUInteger)index {
    NSUInteger count=[rows count];
    if(index>=count)return -1;
    if(!stampBuffer)stampBuffer=[[NSMutableData alloc] init];
    NSUInteger bytes=count*sizeof(long long);
    if([stampBuffer length]<bytes)[stampBuffer setLength:bytes];
    long long *labels=[stampBuffer mutableBytes];
    if(!stampReady)stampPrevious=0;
    while(stampReady<=index){
        NSDictionary *row=[rows objectAtIndex:stampReady];
        BOOL hidden=[self hiddenChatMessage:row];
        labels[stampReady++]=OCNextStamp(&stampPrevious,hidden?0:messageMinute(row),hidden);
    }
    return labels[index];
}
- (BOOL)isSystemNotice:(NSDictionary *)row {return OCSystemMessage(row);}
- (NSString *)nameForNoticeUser:(id)identifier {
    if(number(identifier)<=0) return nil;
    if(number(identifier)==uid) return OCT(@"我",@"Me");
    NSString *key=[identifier description];
    id person=[profiles objectForKey:key];
    return [memberNames objectForKey:key] ?: field(person,@"nickname") ?: field(person,@"username");
}
- (NSArray *)systemNoticeForRow:(NSDictionary *)row {
    if(![self isSystemNotice:row]) return nil;
    NSNumber *seq=[row objectForKey:@"seq"];
    if(!noticeCache) noticeCache=[[NSMutableDictionary alloc] init];
    NSArray *cached=seq?[noticeCache objectForKey:seq]:nil;
    if(cached && [cached objectAtIndex:0]==row) return [cached objectAtIndex:1];
    NSString *notice=nil;
    if(isRecalled(row)) {
        id extension=[row objectForKey:@"ext"];
        if(![extension isKindOfClass:[NSDictionary class]]) extension=nil;
        id actor=[extension objectForKey:@"recalled_by"] ?: [row objectForKey:@"recalled_by"];
        NSString *actorName=field(extension,@"recalled_by_name") ?: [self nameForNoticeUser:actor];
        if(actorName) notice=[NSString stringWithFormat:OCT(@"%@撤回了一条消息",@"%@ recalled a message"),actorName];
        else {
            id sender=messageSender(row);
            NSString *name=[self nameForNoticeUser:sender] ?: field([row objectForKey:@"sender"],@"nickname") ?: field(row,@"sender_name");
            notice=name?[NSString stringWithFormat:OCT(@"%@的一条消息已撤回",@"A message from %@ was recalled"),name]:OCT(@"一条消息已撤回",@"A message was recalled");
        }
    } else {
        NSString *body=field(row,@"body") ?: field(row,@"text") ?: field([row objectForKey:@"body"],@"text");
        if([body hasPrefix:@"{"]) {
            cJSON *root=cJSON_Parse([body UTF8String]);
            notice=jsonLabel(root,"text") ?: jsonLabel(root,"message") ?: jsonLabel(root,"content") ?: jsonLabel(root,"notice") ?: jsonLabel(root,"msg");
            if(!notice) {
                NSString *event=jsonLabel(root,"event") ?: jsonLabel(root,"type");
                NSString *actor=jsonLabel(root,"actor_name") ?: jsonLabel(root,"operator_name") ?: jsonLabel(root,"inviter_name");
                NSString *target=jsonLabel(root,"target_name") ?: jsonLabel(root,"member_name") ?: jsonLabel(root,"invitee_name");
                if(([event isEqual:@"group_invite"] || [event isEqual:@"member_invited"]) && actor && target)
                    notice=[NSString stringWithFormat:OCT(@"%@邀请%@加入群聊",@"%@ invited %@"),actor,target];
                else if(([event isEqual:@"group_join"] || [event isEqual:@"member_joined"] || [event isEqual:@"join_reviewed"]) && target)
                    notice=[NSString stringWithFormat:OCT(@"%@加入了群聊",@"%@ joined the group"),target];
                else if(([event isEqual:@"group_leave"] || [event isEqual:@"member_left"]) && target)
                    notice=[NSString stringWithFormat:OCT(@"%@退出了群聊",@"%@ left the group"),target];
            }
            cJSON_Delete(root);
        } else notice=body;
        if(![notice length]) notice=OCT(@"群聊状态已更新",@"Group updated");
    }
    notice=readableEmoji(notice);
    CGSize textSize=[notice sizeWithFont:[UIFont systemFontOfSize:12] constrainedToSize:CGSizeMake(tabletLayout?OCReadingWidth:292,FLT_MAX) lineBreakMode:UILineBreakModeWordWrap];
    NSArray *model=[NSArray arrayWithObjects:notice,[NSNumber numberWithFloat:MAX(28,ceil(textSize.height)+10)],nil];
    if(seq) {
        if([noticeCache count]>=128 && !cached) [noticeCache removeAllObjects];
        [noticeCache setObject:[NSArray arrayWithObjects:row,model,nil] forKey:seq];
    }
    return model;
}
- (CGFloat)tableView:(UITableView *)t heightForRowAtIndexPath:(NSIndexPath *)path {
    if(t==padList)return 60;
    if(t!=table) {
        if(t!=detailPage.tableView)return 44;
        NSDictionary *entry=[self detailEntryAtPath:path];
        if(!entry) return 44;
        NSString *detailAction=field(entry,@"action");
        if([detailAction isEqual:@"momentsDivider"]) return 12;
        if([detailAction isEqual:@"titleEntry"] || [detailAction isEqual:@"packetReceipt"]) return 58;
        if([detailAction isEqual:@"profilePortrait"]) return ([entry objectForKey:@"ownPortrait"] || number([entry objectForKey:@"cover"])>0)?([self detailWidth]>320?208:139):64;
        if([detailAction isEqual:@"addProfileFriend"] || [detailAction isEqual:@"messageProfileFriend"] || [detailAction isEqual:@"pendingProfileFriend"] || [detailAction isEqual:@"joinGroup"] || [detailAction isEqual:@"pendingJoinGroup"]) return 54;
        if([self profileBlocksActive] && [detailAction isEqual:@"profileSwitch"]) return 45;
        if([self profileBlocksActive] && ![field(entry,@"preview") length]) return 42;
        NSNumber *fullHeight=[entry objectForKey:@"full_body_height"];
        if(fullHeight){
            NSDictionary *part=[entry objectForKey:@"part"];
            return ([part objectForKey:@"quoted"]?35:0)+([part objectForKey:@"art"]?styleUI->cardHeight+29:51+[fullHeight floatValue]+([detailAction isEqual:@"forwardImage"]?94:0));
        }
        if([detailAction isEqual:@"mediaResults"])return 96;
        if([detailAction isEqual:@"momentGrid"]) return 12+OCPhotoStep(320+[self detailContentExtra])*(([[entry objectForKey:@"thumbnails"] count]+2)/3);
        NSNumber *fixed=[entry objectForKey:@"momentHeight"];
        if(fixed)return [fixed floatValue];
        if([field(entry,@"preview") length]>18) {
            CGSize size=[field(entry,@"preview") sizeWithFont:[UIFont systemFontOfSize:14] constrainedToSize:CGSizeMake(264+[self detailContentExtra],240) lineBreakMode:UILineBreakModeWordWrap];
            return MAX(58,30+size.height);
        }
        return 60;
    }
    if(chat) {
        long long minute=[self minuteAtRow:path.row];
        if(minute<0)return 1;
        NSDictionary *row=[rows objectAtIndex:path.row];
        NSArray *notice=[self systemNoticeForRow:row];
        CGFloat stamp=minute?23:0;
        if(notice)return [[notice objectAtIndex:1] floatValue]+stamp;
        OCMessageLayout *layout=[self layoutForMessage:row];
        return MAX(68,layout->size.height+45+(layout->quote?35:0))+stamp;
    }
    return 60;
}
- (UISegmentedControl *)whiteProfileButton:(NSString *)title action:(SEL)action {
    UISegmentedControl *control=[self profileButton:title tint:actionTint ?: [UIColor colorWithWhite:.93 alpha:1]
        text:actionInk ?: [UIColor colorWithRed:.22 green:.32 blue:.48 alpha:1] action:action];
    control.frame=CGRectMake(13,6,294,42);
    return control;
}
- (UITableViewCell *)friendButtonCell:(UITableView *)view entry:(NSDictionary *)entry {
    UITableViewCell *cell=[view dequeueReusableCellWithIdentifier:@"friendButton"];
    UISegmentedControl *control=nil;
    if(!cell) {
        cell=detailCell(@"friendButton");
        cell.selectionStyle=UITableViewCellSelectionStyleNone;
        cell.backgroundColor=[UIColor clearColor];
        UIView *backing=[[[UIView alloc] initWithFrame:CGRectZero] autorelease];
        backing.backgroundColor=[UIColor clearColor]; cell.backgroundView=backing;
        control=[self whiteProfileButton:field(entry,@"title") action:@selector(profilePrimaryAction:)];
        control.tag=707;
        [cell addSubview:control];
    } else control=(UISegmentedControl *)[cell viewWithTag:707];
    control.autoresizingMask=UIViewAutoresizingNone;
    control.frame=CGRectMake(OCPanelInset(view.bounds.size.width,294),6,294,42);
    [cell setNeedsLayout];
    [(UILabel *)[control viewWithTag:708] setText:field(entry,@"title")];
    NSString *buttonAction=field(entry,@"action");
    control.enabled=![buttonAction isEqual:@"pendingProfileFriend"] && ![buttonAction isEqual:@"pendingJoinGroup"];
    return cell;
}
- (void)profilePrimaryAction:(UISegmentedControl *)control {
    if((!detailUser && !detailGroup) || busy) return;
    CGPoint at=[control convertPoint:CGPointMake(8,8) toView:detailPage.tableView];
    NSDictionary *entry=[self detailEntryAtPath:[detailPage.tableView indexPathForRowAtPoint:at]];
    NSString *action=field(entry,@"action");
    if([action isEqual:@"addProfileFriend"]) [self addProfileFriend];
    else if([action isEqual:@"messageProfileFriend"]) {
        NSDictionary *selection=[NSDictionary dictionaryWithObjectsAndKeys:@"message",@"action",detailUser,@"id",nil];
        [self selectDetailRow:selection];
    } else if([action isEqual:@"joinGroup"]) [self requestJoinGroup];
}
- (void)requestJoinGroup {
    if(!detailGroup || busy) return;
    NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"group" identifier:detailGroup]];
    if(number(approvalFlag(record([info objectForKey:@"chat"])) ?: approvalFlag(info)))
        [self openForm:@"chats.join" title:OCT(@"申请加入群聊",@"Request to join") hint:OCT(@"输入申请理由",@"Enter request") parameters:[NSDictionary dictionaryWithObject:detailGroup forKey:@"chat_id"]];
    else [self request:@"chats.join" params:[NSDictionary dictionaryWithObject:detailGroup forKey:@"chat_id"]];
}
- (void)openFriendVerification:(NSNumber *)target {
    if(number(target)<=0 || busy || contactAlertInput) return;
    [friendAlertTarget release]; friendAlertTarget=[target retain];
    [self openContactForm:[NSNumber numberWithInt:5]];
}
- (void)addProfileFriend {
    if(!detailUser || busy) return;
    [self openFriendVerification:detailUser];
}
- (UITableViewCell *)portraitCell:(UITableView *)view entry:(NSDictionary *)entry {
    UITableViewCell *cell=[view dequeueReusableCellWithIdentifier:@"profilePortrait"];
    if(!cell) {
        cell=detailCell(@"profilePortrait");
        cell.selectionStyle=UITableViewCellSelectionStyleNone;
        MediaView *banner=[[[MediaView alloc] initWithFrame:CGRectMake(6,5,288,72)] autorelease];
        banner.tag=380; banner.contentMode=UIViewContentModeScaleAspectFill; banner.clipsToBounds=YES;
        [cell.contentView addSubview:banner];
        UIView *portrait=[[[UIView alloc] initWithFrame:CGRectMake(4,0,55,60)] autorelease]; portrait.tag=381;
        [cell.contentView addSubview:portrait];
        UILabel *heading=label(CGRectZero,18); heading.font=[UIFont boldSystemFontOfSize:18]; heading.tag=382;
        [cell.contentView addSubview:heading];
        UILabel *summary=label(CGRectZero,13); summary.tag=383; summary.textColor=[UIColor darkGrayColor];
        [cell.contentView addSubview:summary];
    }
    if(tabletLayout)[cell setNeedsLayout];
    NSNumber *cover=[entry objectForKey:@"cover"];
    MediaView *banner=(MediaView *)[cell.contentView viewWithTag:380];
    banner.hidden=number(cover)<=0;
    BOOL editable=number([entry objectForKey:@"ownPortrait"])!=0;
    CGFloat extra=[self detailContentExtra];
    banner.frame=extra?CGRectMake(0,0,320+extra,144):CGRectMake(6,5,288,72);
    CGFloat offset=banner.hidden && !editable?0:(extra?144:75);
    if(!banner.hidden) {
        NSString *path=[self avatarPath:cover];
        [self bindResource:banner identifier:cover scope:nil path:path];
    } else [self bindMedia:banner path:nil];
    UIView *portrait=[cell.contentView viewWithTag:381];
    portrait.frame=CGRectMake(4,offset+2,55,60);
    [self bindAvatarIn:portrait name:field(entry,@"title") media:[entry objectForKey:@"avatar"]];
    UILabel *heading=(UILabel *)[cell.contentView viewWithTag:382], *summary=(UILabel *)[cell.contentView viewWithTag:383];
    heading.frame=CGRectMake(62,offset+([field(entry,@"preview") length]?7:18),220+extra,24); heading.text=readableEmoji(field(entry,@"title"));
    summary.frame=CGRectMake(62,offset+32,216+extra,20); summary.text=readableEmoji(field(entry,@"preview"));
    for(int i=0;i<3;i++){
        UIButton *target=(UIButton *)[cell.contentView viewWithTag:1101+i];
        if(editable && !target){
            target=mediaTarget();target.tag=1101+i;
            [target addTarget:self action:@selector(profileTap:) forControlEvents:UIControlEventTouchUpInside];
            [cell.contentView addSubview:target];
        }
        target.hidden=!editable;
        if(editable){
            target.frame=i==0?banner.frame:(i==1?portrait.frame:CGRectMake(62,offset+2,230,57));
            if(!i){
                [target setTitle:banner.hidden?OCT(@"点按设置个人背景",@"Tap to set cover"):nil forState:UIControlStateNormal];
                [target setTitleColor:[UIColor darkGrayColor] forState:UIControlStateNormal];
            }
            [cell.contentView bringSubviewToFront:target];
        }
    }
    return cell;
}
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)path {
    if(t!=table && t!=padList) {
        NSDictionary *entry=t==detailPage.tableView?[self detailEntryAtPath:path]:nil;
        if(!entry) return [[[UITableViewCell alloc] initWithFrame:CGRectZero reuseIdentifier:nil] autorelease];
        NSString *rowAction=field(entry,@"action");
        if([entry objectForKey:@"directory"])return [self directoryCell:t item:entry];
        if([rowAction isEqual:@"mediaResults"])return [self resultTiles:t entry:entry];
        if([rowAction isEqual:@"momentsDivider"]) {
            UITableViewCell *space=[[[UITableViewCell alloc] initWithFrame:CGRectZero reuseIdentifier:nil] autorelease];
            space.selectionStyle=UITableViewCellSelectionStyleNone; space.backgroundColor=[UIColor groupTableViewBackgroundColor];
            return space;
        }
        if([rowAction isEqual:@"packetReceipt"])return [self packetReceipt:t model:entry];
        if([rowAction isEqual:@"titleEntry"]) return [self titleCellForTable:t entry:entry];
        if([rowAction isEqual:@"profilePortrait"]) return [self portraitCell:t entry:entry];
        if([rowAction isEqual:@"addProfileFriend"] || [rowAction isEqual:@"messageProfileFriend"] || [rowAction isEqual:@"pendingProfileFriend"] || [rowAction isEqual:@"joinGroup"] || [rowAction isEqual:@"pendingJoinGroup"]) return [self friendButtonCell:t entry:entry];
        UITableViewCell *cell=[t dequeueReusableCellWithIdentifier:showingForwardRecord?@"transcript":@"detail"];
        if(!cell) cell=detailCell(showingForwardRecord?@"transcript":@"detail");
        UIView *content=cell.contentView;
        UILabel *heading=(UILabel *)[content viewWithTag:301];
        UILabel *value=(UILabel *)[content viewWithTag:302];
        if(!heading) {
            heading=label(CGRectZero,16); heading.tag=301; heading.font=[UIFont boldSystemFontOfSize:16]; [content addSubview:heading];
            value=label(CGRectZero,14); value.tag=302; value.numberOfLines=0; value.textColor=[UIColor darkGrayColor]; [content addSubview:value];
        }
        NSString *action=field(entry,@"action");
        BOOL moment=[action isEqual:@"momentShow"];
        CGFloat extra=[self detailContentExtra];
        BOOL authorRow=[action isEqual:@"momentAuthor"];
        UIButton *like=(UIButton *)[content viewWithTag:305];
        if(authorRow && !like) {
            like=button(CGRectMake(215,12,69,30),OCT(@"点赞",@"Like"),self,@selector(toggleMomentLike));
            like.tag=305; [content addSubview:like];
        }
        like.hidden=!authorRow;
        if(authorRow && !tabletLayout)like.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;
        if(authorRow){like.frame=CGRectMake(215+extra,12,69,30);[self styleMomentLike:like entry:entry];}
        BOOL gridOnly=[action isEqual:@"momentGrid"];
        BOOL forwardImage=[action isEqual:@"forwardImage"];
        BOOL momentBody=[action isEqual:@"momentBody"];
        BOOL replyRow=showingMoments && displayedMoment && path.section==1;
        heading.textColor=replyRow?[UIColor colorWithRed:.21 green:.33 blue:.52 alpha:1]:[UIColor blackColor];
        value.textColor=momentBody?[UIColor blackColor]:[UIColor darkGrayColor];
        UILabel *meta=(UILabel *)[content viewWithTag:303];
        if(moment && !meta) {
            meta=label(CGRectZero,11); meta.tag=303; meta.textColor=[UIColor darkGrayColor]; [content addSubview:meta];
        }
        meta.hidden=!moment;
        NSNumber *avatarID=[entry objectForKey:@"avatar"] ?: ([action isEqual:@"avatar"]?[entry objectForKey:@"id"]:nil);
        BOOL avatar=number(avatarID)>0;
        BOOL usesAvatar=avatar || [entry objectForKey:@"avatar"]!=nil;
        [self bindAvatarIn:content name:usesAvatar?(field(entry,@"avatar_name") ?: field(entry,@"title") ?: OCT(@"用户",@"User")):nil media:avatarID];
        UISwitch *mute=[cell.accessoryView isKindOfClass:[UISwitch class]]?(UISwitch *)cell.accessoryView:nil;
        BOOL switchRow=[action isEqual:@"muteSwitch"] || [action isEqual:@"profileSwitch"];
        if(switchRow && !mute) {
            mute=[[[UISwitch alloc] initWithFrame:CGRectZero] autorelease];
            mute.tag=304;
            [mute addTarget:self action:@selector(changeProfileSetting:) forControlEvents:UIControlEventValueChanged];
        }
        // Let the table place the native switch after applying grouped insets.
        // Clear the accessory when this cell is reused for a navigation row.
        if(!switchRow)cell.accessoryView=nil;
        if(switchRow) {
            cell.accessoryType=UITableViewCellAccessoryNone;
            cell.accessoryView=mute;
            [mute setOn:number([entry objectForKey:@"enabled"] ?: [entry objectForKey:@"id"])!=0 animated:NO];
            if([detailPage.title isEqual:OCT(@"消息通知",@"Notifications")]){
                id master=[[self notificationOptions] objectForKey:@"all"];
                mute.enabled=[field(entry,@"setting") isEqual:@"all"] || !master || number(master);
            } else {mute.enabled=YES;}
        }
        BOOL actionable=[action length] && ![action isEqual:@"avatar"] && !switchRow && !momentBody && !gridOnly;
        if(!switchRow)cell.accessoryType=actionable && !authorRow && ![self profileBlocksActive] && ![action isEqual:@"memberUser"] && !(showingMoments && displayedMoment)?UITableViewCellAccessoryDisclosureIndicator:UITableViewCellAccessoryNone;
        cell.selectionStyle=tapStyle(actionable);
        CGFloat x=usesAvatar?60:14;
        if(tabletLayout)[cell setNeedsLayout];
        heading.frame=CGRectMake(x,[self profileBlocksActive] && ![field(entry,@"preview") length]?10:6,(switchRow?176:(authorRow?206:268))+extra-x,22); heading.text=readableEmoji(field(entry,@"title"));
        CGFloat height=[self tableView:t heightForRowAtIndexPath:path];
        NSArray *images=(moment || gridOnly || forwardImage)?[entry objectForKey:@"thumbnails"]:nil;
        CGFloat step=(moment || gridOnly)?OCPhotoStep(extra+320):92;
        CGFloat imageArea=step*(([images count]+2)/3);
        value.font=[UIFont systemFontOfSize:momentBody?16:14];
        NSNumber *fullHeight=[entry objectForKey:@"full_body_height"];
        value.lineBreakMode=(fullHeight || moment || momentBody || replyRow)?UILineBreakModeWordWrap:UILineBreakModeTailTruncation;
        value.frame=momentBody?CGRectMake(14,8,274+extra,height-16):CGRectMake(x,28,(authorRow?206:278)+extra-x,fullHeight?[fullHeight floatValue]:height-32-(moment?20+imageArea:0));
        value.text=readableEmoji(field(entry,@"preview"));
        if(showingForwardRecord) {
            cell.accessoryType=UITableViewCellAccessoryNone;
            cell.selectionStyle=UITableViewCellSelectionStyleNone;
            Bubble *shell=(Bubble *)[content viewWithTag:993];
            if(!shell) {
                shell=[[[Bubble alloc] initWithFrame:CGRectZero] autorelease];
                shell.tag=993; shell.backgroundColor=[UIColor clearColor]; shell.contentMode=UIViewContentModeRedraw;
                [content insertSubview:shell atIndex:0];
            }
            heading.frame=CGRectMake(60,3,238,18); heading.font=[UIFont boldSystemFontOfSize:12]; heading.textColor=[UIColor darkGrayColor];
            NSDictionary *part=[entry objectForKey:@"part"];
            NSString *art=field(part,@"art");
            CGFloat extra=[part objectForKey:@"quoted"]?35:0;
            CGFloat width=art?styleUI->cardWidth:MIN(236,MAX(extra?186:75,[[entry objectForKey:@"full_body_width"] floatValue]+42));
            width=MIN(width,MAX(75,t.bounds.size.width-84));
            shell.frame=CGRectMake(49,23+extra,width,height-29-extra);
            shell.packet=[art isEqual:@"Packet"];shell.underQuote=extra>0;
            value.hidden=art!=nil;[shell viewWithTag:355].hidden=!art;
            if(art){
                [self bindSpecialCard:shell art:art outgoing:NO title:field(part,@"name") caption:field(part,@"caption")];
                [shell viewWithTag:387].hidden=YES;
            }
            value.lineBreakMode=UILineBreakModeCharacterWrap;
            value.frame=CGRectMake(72,33+extra,width-38,[fullHeight floatValue]);value.textColor=bubbleInk[0] ?: [UIColor blackColor];
            Bubble *cap=(Bubble *)[content viewWithTag:994];
            if(extra && !cap){
                cap=[[[Bubble alloc] initWithFrame:CGRectZero] autorelease];cap.tag=994;cap.quoteCap=YES;
                cap.backgroundColor=[UIColor clearColor];cap.contentMode=UIViewContentModeRedraw;
                [content insertSubview:cap belowSubview:shell];
                UILabel *author=label(CGRectZero,11),*summary=label(CGRectZero,12);
                author.tag=209;summary.tag=210;author.font=[UIFont boldSystemFontOfSize:11];
                author.textColor=summary.textColor=[UIColor darkGrayColor];
                [cap addSubview:author];[cap addSubview:summary];
            }
            cap.hidden=!extra;
            if(extra){
                cap.frame=CGRectMake(49,23,width,53);
                UILabel *author=(UILabel *)[cap viewWithTag:209],*summary=(UILabel *)[cap viewWithTag:210];
                author.frame=CGRectMake(20,4,width-31,13);summary.frame=CGRectMake(20,17,width-31,15);
                author.text=field(part,@"author");summary.text=field(part,@"quoted");
            }
        }
        BOOL uidRow=[action isEqual:@"copyProfileUID"];
        UILabel *uidHint=(UILabel *)[content viewWithTag:384];
        if(uidRow && !uidHint) {
            uidHint=label(CGRectZero,12);
            uidHint.tag=384;
            uidHint.textColor=[UIColor colorWithWhite:.57 alpha:1];
            uidHint.text=OCT(@"（点击复制）",@"(Tap to copy)");
            [content addSubview:uidHint];
        }
        uidHint.hidden=!uidRow;
        if(uidRow) {
            CGFloat titleWidth=ceil([heading.text sizeWithFont:heading.font].width);
            uidHint.frame=CGRectMake(CGRectGetMinX(heading.frame)+titleWidth+4,
                CGRectGetMinY(heading.frame),110,CGRectGetHeight(heading.frame));
        }
        if(moment) { meta.frame=CGRectMake(x,height-20,278+extra-x,16); meta.text=field(entry,@"meta"); }
        for(NSUInteger i=0;i<9;i++) {
            MediaView *thumb=(MediaView *)[content viewWithTag:310+i];
            if(!thumb && i>=[images count])break;
            UIButton *tap=(UIButton *)[content viewWithTag:330+i];
            if(i>=[images count]) { thumb.hidden=YES; tap.hidden=YES; [self bindMedia:thumb path:nil]; continue; }
            NSNumber *mid=[images objectAtIndex:i];
            if(!thumb) {
                thumb=[[[MediaView alloc] initWithFrame:CGRectZero] autorelease];
                thumb.tag=310+i;
                thumb.clipsToBounds=YES;
                thumb.contentMode=UIViewContentModeScaleAspectFill;
                thumb.backgroundColor=[UIColor colorWithWhite:.92 alpha:1];
                [content addSubview:thumb];
            }
            CGFloat gridTop=gridOnly?5:(forwardImage?34+([[entry objectForKey:@"part"] objectForKey:@"quoted"]?35:0)+[fullHeight floatValue]:height-imageArea-20);
            thumb.contentMode=UIViewContentModeScaleAspectFill;
            CGFloat origin=forwardImage?72:(gridOnly?14:(extra>0?60:14));
            thumb.frame=CGRectMake(origin+(i%3)*step,gridTop+(i/3)*step,step-6,step-6);
            if(!tap) {
                tap=mediaTarget();
                tap.tag=330+i;
                [tap addTarget:self action:@selector(tapMomentPhoto:) forControlEvents:UIControlEventTouchUpInside];
                [content addSubview:tap];
            }
            tap.frame=thumb.frame; tap.hidden=NO;
            thumb.hidden=NO;
            NSString *path=[self avatarPath:mid];
            [self bindResource:thumb identifier:mid scope:showingForwardRecord?chat:nil path:path];
        }
        return cell;
    }
    NSTimeInterval bindStart=[NSDate timeIntervalSinceReferenceDate];
    BOOL conversation=chat && t==table;
    NSInteger tab=t==padList?padSection:section;
    NSArray *source=t==padList?padItems:rows;
    NSString *reuse=conversation?@"message":@"dialog";
    UITableViewCell *cell=[t dequeueReusableCellWithIdentifier:reuse];
    if(!cell) { cell=[[[UITableViewCell alloc] initWithFrame:CGRectZero reuseIdentifier:reuse] autorelease];cellBindCreated++; }
    else cellBindReused++;
    UIView *container=[cell.contentView viewWithTag:101];
    if(!container) {
        Class bodyClass=[UIView class];
#if OC_MODERN_SDK
        if(tabletLayout)bodyClass=conversation?[OCPadMessageBody class]:[OCPadMasterBody class];
#endif
        container=[[[bodyClass alloc] initWithFrame:cell.contentView.bounds] autorelease];
        container.tag=101;
        container.userInteractionEnabled=NO;
        container.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        [cell.contentView addSubview:container];
    }
    NSUInteger rowIndex=[self flatIndex:path table:t];
    if(rowIndex>=[source count]) return cell;
    NSDictionary *row=[source objectAtIndex:rowIndex];
    long long minute=conversation?[self minuteAtRow:path.row]:0;
    BOOL hidden=minute<0;
    container.hidden=hidden;
    if(hidden) { ocRecordCellBind(bindStart); return cell; }
    if(!conversation) {
#if OC_MODERN_SDK
        if(tabletLayout && [container isKindOfClass:[OCPadMasterBody class]])
            ((OCPadWidthBody *)container)->boundWidth=t.bounds.size.width;
#endif
        cell.selectionStyle=tapStyle(YES);
        cell.accessoryType=(tab==1 || (tab>=2 && !(tab==3 && rowIndex>0)))?UITableViewCellAccessoryNone:UITableViewCellAccessoryDisclosureIndicator;
        NSNumber *avatar=[row objectForKey:@"avatar_media_id"];
        id peer=[row objectForKey:@"peer_user_id"];
        if(number(avatar)==0 && number(peer)>0) {
            NSDictionary *person=[profiles objectForKey:[peer description]];
            avatar=[NSNumber numberWithLongLong:mediaID(person,@"avatar_media_id",@"avatar_url")];
            if(number(avatar)==0) avatar=[[self contactForUser:peer] objectForKey:@"avatar_media_id"];
        }
        if(tab==3 && rowIndex==0) avatar=[NSNumber numberWithLongLong:mediaID([meProfile objectForKey:@"user"],@"avatar_media_id",@"avatar_url")];
        BOOL showIcon=tab==0 || (tab==1) || (tab==3 && rowIndex==0);
        NSString *name=(tab==0?[self displayDialog:row]:field(row,@"title")) ?: field(row,@"name") ?: OCT(@"会话",@"Conversation");
        [self bindAvatarIn:container name:showIcon?name:nil media:avatar];
        NSString *symbol=tab==2?field(row,@"route"):nil;
        if([symbol isEqual:@"court"])symbol=@"reports";
        if(tab==3 && rowIndex>0 && rowIndex<=3) symbol=rowIndex==1?@"reports":(rowIndex==2?@"wallet":@"settings");
        UIImageView *menu=(UIImageView *)[container viewWithTag:948];
        if(symbol && !menu) { menu=[[[UIImageView alloc] initWithFrame:CGRectMake(8,9,42,42)] autorelease]; menu.tag=948; [container addSubview:menu]; }
        menu.hidden=!symbol;
        menu.image=symbol?componentArt([NSString stringWithFormat:@"Menu-%@.png",symbol]):nil;
        CGFloat inset=(showIcon || symbol)?56:15;
        UILabel *title=(UILabel *)[container viewWithTag:351];
        UILabel *preview=(UILabel *)[container viewWithTag:352];
        if(!title) {
            title=label(CGRectZero,17); title.tag=351; title.font=[UIFont boldSystemFontOfSize:17];
            preview=label(CGRectZero,14); preview.tag=352; preview.textColor=[UIColor grayColor];
            [container addSubview:title]; [container addSubview:preview];
        }
        title.text=readableEmoji(name);
        NSString *honor=nil;
        if(tab==1 && contactsShowGroups) {
            honor=directoryCount(row);preview.text=nil;
        } else if(tab==1) {
            NSString *key=[[row objectForKey:@"peer_user_id"] description];
            NSDictionary *person=key?[profiles objectForKey:key]:nil;
            honor=[person objectForKey:@"title"]?field(person,@"title"):field(row,@"honor");
            preview.text=readableEmoji([self contactStatus:row]);
        } else preview.text=readableEmoji(field(row,@"last_preview") ?: field(row,@"preview") ?: @"");
        NSDictionary *contact=tab==0 && number(peer)>0?[contactByPeer objectForKey:sidNumber(peer)]:nil;
        if(tab==0 && !contact)contact=[contactByChat objectForKey:sidNumber([row objectForKey:@"chat_id"])];
        int lamp=OCDialogLamp(tab==0,row,contact,networkUnavailable);
        UIImageView *dot=(UIImageView *)[container viewWithTag:972];
        if(lamp>=0){
            if(!dot){dot=[[[UIImageView alloc] initWithFrame:CGRectMake(39,38,13,13)] autorelease];dot.tag=972;[container addSubview:dot];}
            dot.image=presenceLamp(lamp);
            // showAvatar:in: raises the avatar each time a cell is rebound.
            [container bringSubviewToFront:dot];
        }
        dot.hidden=lamp<0;
        long long unread=tab==0 && [self allowsAlert:row]?number([row objectForKey:@"unread"]):0;
        UILabel *badge=(UILabel *)[container viewWithTag:353];
        UIView *background=[container viewWithTag:354];
        if(unread>0 && !badge) {
            CGRect badgeRect=CGRectMake(265,17,27,22);
            badge=label(badgeRect,12); badge.tag=353; badge.textAlignment=UITextAlignmentCenter;
            badge.textColor=[UIColor whiteColor];
            UIImageView *image=[[[UIImageView alloc] initWithImage:[self unreadBadgeBackground]] autorelease];
            image.tag=354; image.frame=badgeRect; background=image;
            [container addSubview:background]; [container addSubview:badge];
        }
        badge.hidden=background.hidden=unread<=0;
        if(unread>0) badge.text=unread>99?@"99+":[NSString stringWithFormat:@"%lld",unread];
        CGFloat maxX=t.bounds.size.width-(unread>0?60:(tab==1?35:23));
        if(unread>0)badge.frame=background.frame=CGRectMake(maxX+5,17,27,22);
        NSString *hint=nil;
        if(tab==0) {
            id cid=[row objectForKey:@"chat_id"];
            NSDictionary *prefs=[self dialogPreference:cid];
            if(number([row objectForKey:@"top_seq"])>0 && number([prefs objectForKey:@"localHiddenPreview"])==number([row objectForKey:@"top_seq"]))preview.text=@"";
            BOOL pinned=number([prefs objectForKey:@"pinned"] ?: [row objectForKey:@"pinned"])!=0;
            BOOL muted=[self dialogIsMuted:row];
            hint=pinned?(muted?OCT(@"置顶 · 免打扰",@"Pinned · Muted"):OCT(@"置顶",@"Pinned")):(muted?OCT(@"免打扰",@"Muted"):nil);
        }
        UILabel *indicator=(UILabel *)[container viewWithTag:376];
        if(hint && !indicator) {
            indicator=label(CGRectZero,11); indicator.tag=376;
            indicator.textColor=[UIColor darkGrayColor]; indicator.textAlignment=UITextAlignmentRight;
            [container addSubview:indicator];
        }
        indicator.hidden=hint==nil; indicator.text=hint;
        CGFloat width=hint?([hint length]>3?76:43):0;
        indicator.frame=CGRectMake(maxX-width,9,width,18);
        if(tab==1 && [preview.text isEqual:OCT(@"点按进入聊天",@"Tap to chat")]) preview.text=@"";
        title.frame=CGRectMake(inset,((symbol || tab==1) && ![preview.text length])?18:7,OCTitleSpan(maxX,inset,width,0,0),22);
        UILabel *rank=(UILabel *)[container viewWithTag:973];
        honor=readableEmoji(honor);
        if(honor){
            if(!rank){rank=label(CGRectZero,12);rank.tag=973;rank.textColor=[UIColor colorWithRed:.28 green:.40 blue:.59 alpha:1];[container addSubview:rank];}
            CGFloat w=MIN(100,ceil([honor sizeWithFont:rank.font].width)+2);
            CGRect f=title.frame;
            f.size.width=OCTitleSpan(maxX,inset,width,w,ceil([title.text sizeWithFont:title.font].width)+1);title.frame=f;
            rank.frame=CGRectMake(CGRectGetMaxX(f)+6,f.origin.y+3,w,18);rank.text=honor;
        }
        rank.hidden=!honor;
        preview.frame=CGRectMake(inset,31,maxX-inset,19);
    } else {
        cell.selectionStyle=UITableViewCellSelectionStyleNone;
        CGFloat insetY=minute?23:0;
        UILabel *stamp=(UILabel *)[container viewWithTag:207];
        if(!stamp && minute) {
            stamp=label(CGRectMake(0,0,320,21),12); stamp.tag=207;
            stamp.textAlignment=UITextAlignmentCenter; stamp.textColor=[UIColor darkGrayColor];
            [container addSubview:stamp];
        }
        // Most rows have no timestamp view. Never use it as a color source.
        UIColor *metadataInk=darkChat?[UIColor whiteColor]:[UIColor darkGrayColor];
        stamp.textColor=metadataInk;
        stamp.hidden=!minute;
        if(minute) {
            stamp.frame=CGRectMake(floor((t.bounds.size.width-320)/2),0,320,21);
            NSNumber *minuteKey=[NSNumber numberWithLongLong:minute];
            if(!timeLabels) timeLabels=[[NSMutableDictionary alloc] init];
            NSString *display=[timeLabels objectForKey:minuteKey];
            if(!display) {
                static NSDateFormatter *formatter;
                if(!formatter) { formatter=[[NSDateFormatter alloc] init]; [formatter setDateFormat:@"MM-dd HH:mm"]; }
                // Reuse the timestamp key. ARMv6 libgcc lacks the unsigned 64-bit
                // conversion helper clang can emit after proving minute >= 0.
                display=[formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:[minuteKey doubleValue]*60.0]];
                if([timeLabels count]>=128) [timeLabels removeAllObjects];
                [timeLabels setObject:display forKey:minuteKey];
            }
            stamp.text=display;
        }
        NSArray *system=[self systemNoticeForRow:row];
        OCMessageLayout *layout=system?nil:[self layoutForMessage:row];
        BOOL mine=layout?layout->mine:NO;
        CGSize size=layout?layout->size:CGSizeZero;
        NSDictionary *quote=layout?layout->quote:nil;
        CGFloat quoteHeight=quote?35:0;
        BOOL artwork=layout && layout->card;
        CGFloat width=artwork?styleUI->cardWidth:MAX(quote?186:49,ceil(size.width)+34);
        CGFloat edge=8+42;
        CGFloat chatWidth=t.bounds.size.width;
#if OC_MODERN_SDK
        if(tabletLayout){((OCPadWidthBody *)container)->boundWidth=chatWidth;[container setNeedsLayout];}
#endif
        CGFloat x=mine?chatWidth-edge-width:edge;
        UILabel *notice=(UILabel *)[container viewWithTag:214];
        BOOL recalled=system!=nil;
        if(recalled && !notice) {
            notice=label(CGRectZero,12); notice.tag=214;
            notice.textAlignment=UITextAlignmentCenter; notice.textColor=[UIColor darkGrayColor];
            notice.numberOfLines=0; notice.lineBreakMode=UILineBreakModeWordWrap;
            [container addSubview:notice];
        }
        notice.textColor=metadataInk;notice.hidden=!recalled;
        if(recalled) { CGFloat span=tabletLayout?OCReadingWidth:292;notice.frame=CGRectMake(floor((chatWidth-span)/2),insetY,span,[[system objectAtIndex:1] floatValue]); notice.text=readableEmoji([system objectAtIndex:0]); }
        UILabel *name=(UILabel *)[container viewWithTag:201];
        Bubble *bubble=(Bubble *)[container viewWithTag:202];
        UILabel *body=(UILabel *)[container viewWithTag:203];
        MediaView *thumb=(MediaView *)[container viewWithTag:204];
        UIView *holder=[container viewWithTag:205];
        if(!name) {
            name=label(CGRectMake(12,2,296,16),12); name.tag=201; name.textColor=[UIColor darkGrayColor]; [container addSubview:name];
            holder=[[[UIView alloc] initWithFrame:CGRectMake(0,17,50,50)] autorelease]; holder.tag=205; holder.userInteractionEnabled=NO; [container addSubview:holder];
            bubble=[[[Bubble alloc] initWithFrame:CGRectZero] autorelease]; bubble.tag=202; bubble.backgroundColor=[UIColor clearColor]; [container addSubview:bubble];
            body=label(CGRectZero,16); body.tag=203; body.numberOfLines=0; [bubble addSubview:body];
        }
        if(bubble.outlined && (bubble!=outlinedBubble || row!=heldMessage))bubble.outlined=NO;
        UIView *quoteLabel=[container viewWithTag:208];
        quoteLabel.hidden=recalled || !quote;
        name.hidden=bubble.hidden=holder.hidden=(layout==nil);
        if(!layout) { [bubble setStaticImage:nil]; [self bindSelectionMark:cell row:row]; ocRecordCellBind(bindStart); return cell; }
        name.textColor=metadataInk;
        CGRect nameFrame=CGRectMake(mine?chatWidth-308:12,2+insetY,296,16);
        if(!CGRectEqualToRect(name.frame,nameFrame))name.frame=nameFrame;
        if(name.text!=layout->senderName && ![name.text isEqual:layout->senderName]) name.text=layout->senderName;
        name.textAlignment=mine?UITextAlignmentRight:UITextAlignmentLeft;
        NSNumber *avatar=[NSNumber numberWithLongLong:layout->avatarMedia];
        CGRect holderFrame=CGRectMake(mine?chatWidth-edge-8:0,17+insetY,58,50);
        if(!CGRectEqualToRect(holder.frame,holderFrame))holder.frame=holderFrame;
        [self bindAvatarIn:holder name:name.text media:avatar];
        if(quote && !quoteLabel) {
            Bubble *cap=[[[Bubble alloc] initWithFrame:CGRectZero] autorelease];
            cap.quoteCap=YES;
            quoteLabel=cap;
            quoteLabel.tag=208;
            quoteLabel.backgroundColor=[UIColor clearColor];
            quoteLabel.contentMode=UIViewContentModeRedraw;
            UILabel *quotedAuthor=label(CGRectZero,11);
            quotedAuthor.tag=209;
            quotedAuthor.font=[UIFont boldSystemFontOfSize:11];
            quotedAuthor.lineBreakMode=UILineBreakModeTailTruncation;
            quotedAuthor.textColor=[UIColor colorWithWhite:.22 alpha:1];
            [quoteLabel addSubview:quotedAuthor];
            UILabel *quotedSummary=label(CGRectZero,12);
            quotedSummary.tag=210;
            quotedSummary.lineBreakMode=UILineBreakModeTailTruncation;
            quotedSummary.textColor=[UIColor colorWithWhite:.27 alpha:1];
            [quoteLabel addSubview:quotedSummary];
            [container insertSubview:quoteLabel belowSubview:bubble];
        }
        quoteLabel.hidden=quote==nil;
        if(quote) {
            NSString *key=[[quote objectForKey:@"uid"] description];
            NSDictionary *author=key?[profiles objectForKey:key]:nil;
            NSString *quotedName=field(quote,@"name") ?: field(author,@"nickname") ?: field(author,@"username");
            NSString *quotedText=field(quote,@"preview");
            NSNumber *quotedID=sidNumber([quote objectForKey:@"seq"]);
            NSDictionary *candidate=number(quotedID)>0?messageAtSequence(rows,number(quotedID)):nil;
            if([removedIDs containsObject:quotedID])quotedText=OCT(@"原消息已删除",@"Original message deleted");
            if(candidate){
                NSString *senderKey=[messageSender(candidate) description];
                NSDictionary *senderProfile=senderKey?[profiles objectForKey:senderKey]:nil;
                quotedName=quotedName ?: field(candidate,@"sender_name") ?: field(senderProfile,@"nickname") ?: field(senderProfile,@"username");
                if(!quotedText || isImage(candidate) || isRecalled(candidate))quotedText=quoteExcerpt(candidate);
            }
            quotedText=readableEmoji(clipLabel(quotedText,90));
            ((Bubble *)quoteLabel).outgoing=mine;
            // Let the cap extend behind the upper corners of the main shell.
            quoteLabel.frame=CGRectMake(x,19+insetY,width,quoteHeight+18);
            UILabel *quotedAuthor=(UILabel *)[quoteLabel viewWithTag:209];
            UILabel *quotedSummary=(UILabel *)[quoteLabel viewWithTag:210];
            quotedAuthor.frame=CGRectMake(mine?12:20,4,width-31,13);
            quotedSummary.frame=CGRectMake(mine?12:20,17,width-31,15);
            quotedAuthor.text=readableEmoji(quotedName ?: OCT(@"引用",@"Reply"));
            quotedSummary.text=quotedText ?: OCT(@"原消息",@"Original");
        }
        CGRect targetFrame=CGRectMake(x,19+insetY+quoteHeight,width,artwork?styleUI->cardHeight:size.height+21);
        if(!CGSizeEqualToSize(bubble.frame.size,targetFrame.size)) [bubble setNeedsDisplay];
        if(!CGRectEqualToRect(bubble.frame,targetFrame)) bubble.frame=targetFrame;
        // The bubble has a stable view tag; its direction is stored separately.
        bubble.outgoing=mine;
        bubble.underQuote=quote!=nil;
        CGRect bodyFrame=CGRectMake(mine?12:20,8,width-31,size.height+1);
        if(!CGRectEqualToRect(body.frame,bodyFrame)) body.frame=bodyFrame;
        BOOL photo=layout->photo;
        bubble.sticker=layout->sticker;
        BOOL voiceMessage=layout->kind==3;
        OCVoiceMeter *sound=(OCVoiceMeter *)[bubble viewWithTag:398];
        if(voiceMessage){
            if(!sound){sound=[[[OCVoiceMeter alloc] initWithFrame:CGRectZero] autorelease];sound.tag=398;[bubble addSubview:sound];}
            sound->seq=number([row objectForKey:@"seq"]);sound->cid=number(chat);
            sound.frame=CGRectMake(mine?10:19,0,width-29,bubble.bounds.size.height);
            CGFloat w=sound.bounds.size.width,cy=floor(sound.bounds.size.height/2);
            sound->mark.frame=CGRectMake(mine?w-20:0,cy-10,20,20);
            sound->track.frame=CGRectMake(mine?46:24,cy-4,w-70,9);
            sound->caption.frame=CGRectMake(mine?0:w-44,cy-10,44,20);
            sound->caption.textColor=bubbleInk[mine] ?: [UIColor blackColor];sound->caption.text=layout->text;
            BOOL playing=playingVoiceSeq>0 && playingVoiceChat==sound->cid && playingVoiceSeq==sound->seq;
            if(playing && activeMeter!=sound){[activeMeter release];activeMeter=[sound retain];}
            [sound showPlaying:playing progress:playbackFraction];
        }
        sound.hidden=!voiceMessage;
        BOOL movie=layout->video;
        long long poster=movie?videoPosterID(row):0;
        NSString *picture=photo?[self cachedPicture:row]:(poster>0?[self avatarPath:[NSNumber numberWithLongLong:poster]]:nil);
        NSNumber *pictureID=picture?[NSNumber numberWithLongLong:poster ?: mediaID(row,@"media_id",@"body")]:nil;
        // Text-only rows dominate; create the photo view only when a cell
        // actually has a picture to show. This trims work from cell creation.
        if(picture && !thumb){
            thumb=[[[BubblePhoto alloc] initWithFrame:bubble.bounds] autorelease];
            thumb.tag=204;thumb.alpha=0;[bubble addSubview:thumb];
        }
        if(thumb){
            if(!CGRectEqualToRect(thumb.frame,bubble.bounds)) thumb.frame=bubble.bounds;
            thumb.hidden=!picture;
            if(picture || thumb.mediaPath || thumb.image)[self bindResource:thumb identifier:pictureID scope:chat path:picture];
        }
        body.hidden=voiceMessage || (thumb && thumb.image!=nil);
        UIImageView *play=(UIImageView *)[bubble viewWithTag:397];
        UILabel *metadata=(UILabel *)[bubble viewWithTag:396];
        if(movie){
            if(!play){
                play=[[[UIImageView alloc] initWithImage:componentArt(@"VideoPlay.png")] autorelease];
                play.tag=397;[bubble addSubview:play];
                metadata=label(CGRectZero,11);metadata.tag=396;
                metadata.textAlignment=UITextAlignmentCenter;metadata.textColor=[UIColor whiteColor];
                metadata.backgroundColor=[UIColor colorWithWhite:.05 alpha:.68];[bubble addSubview:metadata];
            }
            CGFloat center=floor(width/2)+(mine?-3:3);
            play.frame=CGRectMake(center-22,floor(bubble.bounds.size.height/2)-32,44,44);
            metadata.frame=CGRectMake(center-81,bubble.bounds.size.height-32,162,19);
            long long seconds=movieValue(row,@"duration_ms")/1000,bytes=videoBytes(row);
            NSString *time=seconds>0?[NSString stringWithFormat:@"%lld:%02lld",seconds/60,seconds%60]:OCT(@"视频",@"Video");
            metadata.text=[NSString stringWithFormat:@"%@ · %@",time,bytes>0?fileSize(bytes):OCT(@"点按查看大小",@"Tap for size")];
            body.hidden=YES;
        }
        play.hidden=metadata.hidden=!movie;
        BOOL hasCard=layout->kind==7, hasForward=layout->forward;
        BOOL hasPacket=layout->kind==5, hasFile=layout->file, hasMini=layout->kind==8;
        bubble.packet=hasPacket;
        body.textColor=bubbleInk[mine] ?: [UIColor blackColor];
        [bubble viewWithTag:355].hidden=!(hasMini || hasCard || hasPacket || hasFile) || hasForward;
        [bubble viewWithTag:359].hidden=!hasForward;
        if(hasForward) {
            body.hidden=YES;
            [self showForwardBubble:bubble row:row outgoing:mine];
        } else if(hasMini) {
            body.hidden=YES;
            NSDictionary *model=[self presentationForCard:row];
            [self bindSpecialCard:bubble art:@"Applet" outgoing:mine title:field(model,@"name") caption:field(model,@"caption")];
        } else if(hasFile) {
            body.hidden=YES;
            [self bindFileCard:bubble row:row outgoing:mine];
        } else if(hasPacket) {
            body.hidden=YES;
            [self bindPacketCard:bubble row:row outgoing:mine];
        } else if(hasCard) {
            body.hidden=YES;
            [self showCardInBubble:bubble row:row outgoing:mine];
        } else if(!movie && !voiceMessage){
            if(!layout->text && !body.hidden)layout->text=[readableEmoji(bodyText(row)) copy];
            if(body.text!=layout->text && ![body.text isEqual:layout->text]) body.text=layout->text;
        }
        BOOL simpleText=!voiceMessage && !movie && !photo && !hasCard && !hasForward && !hasPacket &&
                        !hasFile && !hasMini && !quote && !layout->quote && layout->text && layout->kind!=3;
        UIImage *snapshot=simpleText && layout->snapshotSerial && !selectedMessages
            ? [bubbleSnapshots objectForKey:[NSNumber numberWithUnsignedInteger:layout->snapshotSerial]] : nil;
        [bubble setStaticImage:snapshot];
        if(simpleText)body.hidden=snapshot && !bubble.outlined;
        [self bindSelectionMark:cell row:row];
    }
    ocRecordCellBind(bindStart);
    return cell;
}
- (void)dismissComposerKeyboard {
    if(!editingMessage && ![self composerEditing]) return;
    [self composerResign];
    if([self composerEditing] || editingMessage) {
        [self composerEndEditing];
        [window endEditing:YES];
    }
}
static BOOL hitChatView(UIView *view,CGPoint point,UIView *source){
    if(!view || view.hidden)return NO;
    CGRect region=view.tag==205?CGRectMake(8,8,42,42):view.bounds;
    if(view.tag==208)region.size.height=MIN(region.size.height,35);
    return CGRectContainsPoint(region,[view convertPoint:point fromView:source]);
}
- (void)endMessagePress {
    outlinedBubble.outlined=NO;
    [outlinedBubble release];outlinedBubble=nil;
}
- (void)handleChatTapAtPoint:(CGPoint)point {
    if(!chat || leavingChat || detailNavigation || mediaNavigation || photoPicker) return;
    if(!CGRectContainsPoint(table.bounds,point)) return;
    NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
    if(now-lastChatTap<0.05) return;
    lastChatTap=now;
    if(selectedMessages || [self openPendingAt:point])return;
    NSIndexPath *path=[table indexPathForRowAtPoint:point];
    if(path && path.row<(NSInteger)[rows count]) {
        UITableViewCell *cell=[table cellForRowAtIndexPath:path];
        UIView *avatar=[cell viewWithTag:205];
        if(hitChatView(avatar,point,table)) {
            NSDictionary *row=[rows objectAtIndex:path.row];
            id sender=messageSender(row);
            if(number(sender)>0) [self openUserDetail:sender];
            return;
        }
        UIView *bubble=[cell viewWithTag:202];
        UIView *quoteView=[cell viewWithTag:208];
        NSDictionary *row=[rows objectAtIndex:path.row];
        if(hitChatView(quoteView,point,table)) {
            NSNumber *target=[[self layoutForMessage:row]->quote objectForKey:@"seq"];
            if(number(target)>0) [self performSelector:@selector(jumpToQuote:) withObject:target afterDelay:0];
            return;
        }
        if(hitChatView(bubble,point,table)) {
            if(number([row objectForKey:@"type"])==5) {
                cJSON *json=cJSON_Parse([field(row,@"body") UTF8String] ?: "");
                NSString *packet=jsonLabel(json,"packet_id");
                cJSON_Delete(json);
                [self showPacket:packet];
                return;
            }
            if([field(row,@"body") hasPrefix:@"[[OC_FWD_V1]]"]) { [self openForwardRecord:row]; return; }
            if(number([row objectForKey:@"type"])==8) {
                NSString *key=field([self presentationForCard:row],@"app_id");
                if([key length])[self service:@"app" title:OCT(@"小程序",@"Mini apps") data:pair(@"app_id",key)];
                else [self notify:OCT(@"小程序缺少应用标识",@"Missing app ID") message:nil];
                return;
            }
            if(number([row objectForKey:@"type"])==7) { [self openMessageCard:row]; return; }
            if((isImage(row) || movieExtension(row) || isFileMessage(row))) {
                NSArray *tap=[NSArray arrayWithObjects:row,[NSNumber numberWithUnsignedInteger:historyGeneration],[NSDate date],nil];
                [self performSelector:@selector(openTappedImage:) withObject:tap afterDelay:0];
                return;
            }
        }
    }
    [self dismissComposerKeyboard];
}
- (void)applyComposerReply:(NSDictionary *)row {
    [replySequence release]; replySequence=[[row objectForKey:@"seq"] retain];
    id senderID=messageSender(row);
    NSString *key=[senderID description];
    NSDictionary *person=key?[profiles objectForKey:key]:nil;
    NSString *sender=number(senderID)==uid?OCT(@"我",@"Me"):(field(row,@"sender_name") ?: field([row objectForKey:@"sender"],@"nickname") ?: field(person,@"nickname") ?: OCT(@"消息",@"Chats"));
    NSString *excerpt=readableEmoji(quoteExcerpt(row));
    if([excerpt length]>60) excerpt=[[excerpt substringToIndex:NSMaxRange([excerpt rangeOfComposedCharacterSequenceAtIndex:59])] stringByAppendingString:@"…"];
    replyPreview.text=readableEmoji([NSString stringWithFormat:@"%@：%@",sender,[excerpt stringByReplacingOccurrencesOfString:@"\n" withString:@" "]]);
        [self layout:[self composerEditing]];
        [self composerBecomeFirstResponder];
}
- (void)clearComposerReply {
    [replySequence release]; replySequence=nil;
    replyPreview.text=nil;
        if(chat) [self layout:[self composerEditing]];
}
- (NSString *)pasteText {
    Class pasteboard=NSClassFromString(@"UIPasteboard");
    id board=pasteboard?[pasteboard performSelector:@selector(generalPasteboard)]:nil;
    NSString *value=[board respondsToSelector:@selector(string)]?[board performSelector:@selector(string)]:nil;
    return [value length]?value:localClipboard;
}
- (void)pasteIntoComposer {
    NSString *value=[self pasteText];
        if([value length]) [self setComposerText:[([self composerText] ?: @"") stringByAppendingString:value]];
    [self updateSendGlyph];
}
- (void)showDismissibleChatSheet:(UIActionSheet *)sheet {
    chatTouchIdentity=nil;
    if(sheet.tag!=12 && sheet.tag!=775)[self endMessagePress];
    if(dismissibleChatSheet)return;
    sheetClosing=NO;outsideSheetTouch=nil;
    dismissibleChatSheet=[sheet retain];
    [sheet showInView:detailNavigation?detailNavigation.view:screen];
    ocSheetTrace([NSString stringWithFormat:@"show tag=%d buttons=%ld cancel=%ld",(int)sheet.tag,(long)sheet.numberOfButtons,(long)sheet.cancelButtonIndex]);
}
- (void)cancelChatSheetFromOutside:(UIActionSheet *)sheet {
    ocSheetTrace([NSString stringWithFormat:@"cancel called same=%d closing=%d visible=%d buttons=%ld",sheet==dismissibleChatSheet,(int)sheetClosing,(int)sheet.visible,(long)sheet.numberOfButtons]);
    if(sheet==dismissibleChatSheet && !sheetClosing)OCCancelVisibleSheet(sheet);
}
- (void)chatTouch:(UITouch *)touch {
    UIViewController *top=detailNavigation.topViewController;
    if([top isKindOfClass:[OCServicePage class]]) [(OCServicePage *)top miniTouch:touch];
    if(dismissibleChatSheet){
        BOOL cancel=!sheetClosing && OCOutsideTap(dismissibleChatSheet,touch,&outsideSheetTouch);
        ocSheetTrace([NSString stringWithFormat:@"touch phase=%d view=%@ visible=%d cancel=%ld cancelIdx=%ld result=%d",touch?(int)touch.phase:-1,touch.view?NSStringFromClass([touch.view class]):@"nil",(int)dismissibleChatSheet.visible,(long)dismissibleChatSheet.numberOfButtons,(long)dismissibleChatSheet.cancelButtonIndex,(int)cancel]);
        if(cancel)[self cancelChatSheetFromOutside:dismissibleChatSheet];
        return;
    }
    if(touch && touch.phase==UITouchPhaseBegan && [memberSearch isFirstResponder] && [detailPage.title isEqual:OCT(@"群成员",@"Members")] && touch.window==detailPage.view.window) {
        BOOL inSearch=CGRectContainsPoint(memberSearchStrip.bounds,[touch locationInView:memberSearchStrip]);
        if(!inSearch) [memberSearch resignFirstResponder];
    }
    if(contactAlert && touch && touch.phase==UITouchPhaseBegan) {
        BOOL inside=NO;
        for(UIView *view=touch.view;[view isKindOfClass:[UIView class]];view=view.superview) {
            if(view==contactAlert) { inside=YES; break; }
        }
        if(!inside && touch.window==contactAlert.window) [contactAlertInput resignFirstResponder];
        return;
    }
    if(selectedMessages || !uiReady || transitioningPage || (!chat && section!=0 && (section!=1 || searching || addMode)) || !touch || detailNavigation || mediaNavigation || photoPicker || previewPanel || stickerPanel || albumPanel) {
        chatTouchIdentity=nil;chatTouchList=nil;
        return;
    }
    UITouchPhase phase=touch.phase;
    if(phase==UITouchPhaseBegan) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(chatLongPress) object:nil];
        chatTapConsumed=NO;
        chatTouchIdentity=nil;chatTouchList=nil;
        for(UIView *view=touch.view;view;view=view.superview) {
            if([view isKindOfClass:[UIControl class]]) return;
            BOOL hit=view==table;
#if OC_MODERN_SDK
            if(chat && padList && view==padList) hit=YES;
#endif
            if(hit) {
                chatTouchIdentity=touch;
                chatTouchList=(UITableView *)view;
                chatTouchStart=[touch locationInView:window];
                [self performSelector:@selector(chatLongPress) withObject:nil afterDelay:.55];
                return;
            }
        }
    } else if(touch==chatTouchIdentity) {
        CGPoint point=[touch locationInView:window];
        CGFloat dx=point.x-chatTouchStart.x,dy=point.y-chatTouchStart.y;
        UITableView *list=chatTouchList ?: table;
        if(dx*dx+dy*dy>64 || phase==UITouchPhaseCancelled || list.dragging || list.decelerating) {
            [self endMessagePress];chatTouchIdentity=nil;chatTouchList=nil;
        } else if(phase==UITouchPhaseEnded) {
            chatTouchIdentity=nil;
            UITableView *touched=chatTouchList;chatTouchList=nil;
            if(touched && touched!=table) return;
            if(chatTapConsumed) return;
            [self performSelector:@selector(finishChatTouch:) withObject:[NSArray arrayWithObjects:
                [NSValue valueWithCGPoint:[touch locationInView:table]], [NSNumber numberWithUnsignedInteger:historyGeneration],nil] afterDelay:0];
        }
    }
}
- (void)clearMenuHighlight {
    NSIndexPath *selected=[table indexPathForSelectedRow];
    finishTap(table,selected,NO);
    [self endMessagePress];
    if(chat && selectedMessages) [self refreshSelectionMarks];
}
- (void)chatLongPress {
    if(!chatTouchIdentity || chatTapConsumed || selectedMessages || transitioningPage || leavingChat || detailNavigation || dismissibleChatSheet) return;
#if OC_MODERN_SDK
    if(chatTouchList==padList){
        if(!chat || !padList || padList.dragging || padList.decelerating || padSection>1)return;
        CGPoint padPoint=[padList convertPoint:chatTouchStart fromView:window];
        NSIndexPath *padIndex=[padList indexPathForRowAtPoint:padPoint];
        if(!padIndex)return;
        NSUInteger flat=[self flatIndex:padIndex table:padList];
        if(flat>=[padItems count])return;
        NSDictionary *entry=[padItems objectAtIndex:flat];
        NSInteger savedSection=section;
        section=padSection;
        finishTap(padList,padIndex,NO);
        [self showDialogActions:entry];
        section=savedSection;
        chatTapConsumed=dismissibleChatSheet!=nil;
        return;
    }
#endif
    if(table.dragging || table.decelerating) return;
    CGPoint point=[table convertPoint:chatTouchStart fromView:window];
    if(chat && [self openPendingAt:point]){chatTapConsumed=YES;return;}
    if(!chat && busy && !passiveRequest)return;
    NSIndexPath *index=[table indexPathForRowAtPoint:point];
    if(!index) return;
    if(!chat) {
        NSUInteger flat=[self flatIndex:index table:table];
        if(flat<[rows count] && (section==0 || (section==1 && !searching))) {
            finishTap(table,index,NO);
            [self showDialogActions:[rows objectAtIndex:flat]];
            chatTapConsumed=dismissibleChatSheet!=nil;
        }
        return;
    }
    if(index.row>=[rows count]) return;
    NSDictionary *row=[rows objectAtIndex:index.row];
    if(number([row objectForKey:@"seq"])<=0 || [self hiddenChatMessage:row])return;
    BOOL notice=[self isSystemNotice:row];
    UITableViewCell *cell=[table cellForRowAtIndexPath:index];
    UIView *bubble=[cell viewWithTag:notice?214:202];
    if(!hitChatView(bubble,point,table) && (notice || !hitChatView([cell viewWithTag:208],point,table)))return;
    [heldMessage release];heldMessage=[row retain];
    chatTapConsumed=YES;[self endMessagePress];
    if(!notice && [bubble isKindOfClass:[Bubble class]]){outlinedBubble=[(Bubble *)bubble retain];outlinedBubble.outlined=YES;}
    [self dismissComposerKeyboard];
    UIActionSheet *sheet=[[UIActionSheet alloc] initWithTitle:nil delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
    if(!notice){
        BOOL own=uid>0 && number(messageSender(row))==uid;
        BOOL packet=number([row objectForKey:@"type"])==5;
        [sheet addButtonWithTitle:OCT(@"多选",@"Select")];
        [sheet addButtonWithTitle:OCT(@"引用",@"Reply")];
        [sheet addButtonWithTitle:OCT(@"复制文字",@"Copy text")];
        if(own && !packet)[sheet addButtonWithTitle:OCT(@"撤回",@"Recall")];
    }
    sheet.destructiveButtonIndex=[sheet addButtonWithTitle:OCT(@"删除",@"Delete")];
    sheet.cancelButtonIndex=[sheet addButtonWithTitle:OCT(@"取消",@"Cancel")];
    sheet.tag=12;
    [self showDismissibleChatSheet:sheet]; [sheet release];
}
- (void)finishChatTouch:(NSArray *)event {
    if(number([event objectAtIndex:1])==historyGeneration) [self handleChatTapAtPoint:[[event objectAtIndex:0] CGPointValue]];
}
- (void)openTappedImage:(NSArray *)tap {
    if(!chat || number([tap objectAtIndex:1])!=historyGeneration || mediaNavigation || photoPicker) return;
    if(busy) {
        if(passiveRequest && [[tap objectAtIndex:2] timeIntervalSinceNow]>-3)
            [self performSelector:@selector(openTappedImage:) withObject:tap afterDelay:.2];
        return;
    }
    [self composerResign];
    NSDictionary *row=[tap objectAtIndex:0];
    NSString *extension=movieExtension(row);
    if(isFileMessage(row)) {
        downloadingMovie=NO; downloadingFile=YES;
        [self lookupAttachment:row extension:nil];
    } else if(extension) {
        downloadingFile=NO; downloadingMovie=YES;
        [self lookupAttachment:row extension:extension];
    } else [self lookupImage:row];
}
- (void)updateQuoteHighlightForCell:(UITableViewCell *)cell sequence:(long long)seq {
    UIView *content=[cell.contentView viewWithTag:101];
    if(!content) return;
    BOOL highlighted=seq>0 && seq==quoteHighlightSeq;
    if(highlighted){
        UIColor *wanted=[UIColor colorWithRed:.56 green:.73 blue:.93 alpha:.44];
        if(content.backgroundColor!=wanted && ![content.backgroundColor isEqual:wanted])content.backgroundColor=wanted;
    }else if(content.backgroundColor){
        // nil is the same clear appearance without re-dirtying the cell layer.
        content.backgroundColor=nil;
    }
}
- (void)clearQuoteHighlight:(NSNumber *)generation {
    if(number(generation)!=quoteHighlightGeneration) return;
    long long seq=quoteHighlightSeq;
    quoteHighlightSeq=0;
    for(NSUInteger i=0;i<[rows count];i++) if(number([[rows objectAtIndex:i] objectForKey:@"seq"])==seq) {
        UITableViewCell *cell=[table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:i inSection:0]];
        [self bindSelectionMark:cell row:[rows objectAtIndex:i]];
        break;
    }
}
- (void)jumpFromSearch:(NSArray *)jump {
    if(![chat isEqual:[jump objectAtIndex:0]] || historyGeneration!=number([jump objectAtIndex:2])) return;
    if(busy && passiveRequest) {
        [self performSelector:@selector(jumpFromSearch:) withObject:jump afterDelay:.25];
        return;
    }
    [self jumpToQuote:[jump objectAtIndex:1]];
}
- (void)jumpToQuote:(NSNumber *)target {
    if(!chat || busy || number(target)<=0) return;
    if([removedIDs containsObject:sidNumber(target)]){
        [self showMediaNotice:OCT(@"原消息已删除",@"Original message deleted")];return;
    }
    for(NSUInteger i=0;i<[rows count];i++) {
        if(number([[rows objectAtIndex:i] objectForKey:@"seq"])==number(target)) {
            if(quoteHighlightSeq) [self clearQuoteHighlight:[NSNumber numberWithUnsignedInteger:quoteHighlightGeneration]];
            quoteHighlightSeq=number(target);
            quoteHighlightGeneration++;
            followLatest=NO;
            [table layoutIfNeeded];
            NSIndexPath *path=[NSIndexPath indexPathForRow:i inSection:0];
            [table scrollToRowAtIndexPath:path atScrollPosition:UITableViewScrollPositionMiddle animated:ocMotion];
            [self updateQuoteHighlightForCell:[table cellForRowAtIndexPath:path] sequence:quoteHighlightSeq];
            [self performSelector:@selector(clearQuoteHighlight:) withObject:[NSNumber numberWithUnsignedInteger:quoteHighlightGeneration] afterDelay:1.7];
            [self performSelector:@selector(updateLatestControl) withObject:nil afterDelay:.4];
            return;
        }
    }
    if([NSDate timeIntervalSinceReferenceDate]<historyRetryAt){[self setStatus:OCT(@"请稍后重试",@"Try again shortly")];return;}
    [self request:@"messages.getHistory" params:[NSDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",@"around",@"dir",target,@"anchor_seq",[NSNumber numberWithInt:20],@"limit",known,@"known",nil]];
}
- (void)openPendingPeer {
    NSNumber *peer=[pendingPeer autorelease];pendingPeer=nil;
    if(!peer || !token || pendingPeerGeneration!=historyGeneration || chat || section!=1 || contactsShowGroups || detailNavigation || transitioningPage || !table.userInteractionEnabled)return;
    if(!busy)[self request:@"chats.openDirect" params:pair(@"peer_user_id",peer)];
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)path {
    // Multi-select uses UIKit's row callback only. Never look up a potentially
    // different row from a delayed screen coordinate after a live insertion.
    if(t==table && chat && selectedMessages){
        // UIKit owns path. Finish using it before clearing the native selection.
        if(!transitioningPage && !leavingChat && !dismissibleChatSheet && !detailNavigation && !deletionQueued)
            [self toggleSelectedAtIndex:path];
        finishTap(t,path,NO);
        return;
    }
    finishTap(t,path,!(chat && t==table) && !chatTapConsumed);
#if OC_MODERN_SDK
    if(t==padList){
        if(chatTapConsumed)return;
        NSUInteger i=[self flatIndex:path table:t];
        if(i<[padItems count]){
            NSArray *context=[NSArray arrayWithObjects:padList,[NSNumber numberWithInteger:padSection],
                [NSNumber numberWithUnsignedInteger:historyGeneration],[padItems objectAtIndex:i],nil];
            [self performSelector:@selector(finishPadSelection:) withObject:context afterDelay:0];
        }
        return;
    }
#endif
    if(t!=table) {
        NSDictionary *entry=t==detailPage.tableView?[self detailEntryAtPath:path]:nil;
        if(entry) [self performSelector:@selector(selectCurrentDetailRow:) withObject:entry afterDelay:0];
        return;
    }
    NSUInteger rowIndex=[self flatIndex:path table:table];
    if(rowIndex>=[rows count] || chat || chatTapConsumed || transitioningPage || (busy && !passiveRequest))return;
    NSDictionary *selection=[rows objectAtIndex:rowIndex];
#if OC_MODERN_SDK
    if([self splitPad]){
        NSArray *context=[NSArray arrayWithObjects:[NSNumber numberWithInteger:section],
            [NSNumber numberWithUnsignedInteger:historyGeneration],detailNavigation ?: (id)[NSNull null],selection,nil];
        [self performSelector:@selector(finishPadRootSelection:) withObject:context afterDelay:0];
        return;
    }
#endif
    if([self allowMasterSelection])[self selectMasterRow:selection index:rowIndex];
}
- (void)selectMasterRow:(NSDictionary *)row index:(NSUInteger)rowIndex {
    if(!chat && (section==2 || section==3)){
        // Compact, split, and conversation-side selections all arrive here.
        // Capture identity before opening a page can change the master data.
#if OC_MODERN_SDK
        NSString *rootKey=tabletLayout?OCPadRootKey(section,field(row,@"route"),rowIndex):nil;
#endif
        if(section==2) {
            NSString *route=field(row,@"route");
            if([route isEqual:@"apps"]) [self service:@"miniHub" title:OCT(@"小程序",@"Mini apps") data:pair(@"account",[NSNumber numberWithLongLong:uid])];
            else if(route && ![route isEqual:@"moments"]) [self service:route title:field(row,@"title") data:nil];
            else [self openMomentsFor:nil];
        }else {
            if(rowIndex==0) [self openUserDetail:[NSNumber numberWithLongLong:uid]];
            else if(rowIndex==1) [self openMyReports];
            else if(rowIndex==2) [self openWallet];
            else if(rowIndex==3) [self openSettings];
        }
#if OC_MODERN_SDK
        if(detailNavigation && rootKey){
            [padDetailKey release];padDetailKey=[rootKey copy];
        }
#endif
        return;
    }
    if(searching) {
        id who=[row objectForKey:@"uid"] ?: [row objectForKey:@"peer_user_id"];
        if(number(who)>0) { [self openUserDetail:who]; return; }
    }
    long long cid=[([row objectForKey:@"chat_id"] ?: [row objectForKey:@"id"]) longLongValue];
    if(cid<=0) {
        id peer=[row objectForKey:@"peer_user_id"];
        if(peer){
            if(busy){[pendingPeer release];pendingPeer=[peer copy];pendingPeerGeneration=historyGeneration;}
            else [self request:@"chats.openDirect" params:pair(@"peer_user_id",peer)];
        }
        return;
    }
    if(!passiveRequest)[self setBusy:YES];
    table.userInteractionEnabled=NO;
    if(OCSplitPad(tabletLayout,screen.bounds.size.width,screen.bounds.size.height))[self openDialog:row];
    else [self performSelector:@selector(openDialog:) withObject:row afterDelay:0];
}
- (void)editRemark {
    if(!formOperation || remarkField) return;
    UIViewController *editor=[[OCContentPage alloc] init];
    editor.title=readableEmoji(field(formParams,@"title") ?: OCT(@"修改备注",@"Edit note"));
    UIView *form=[[UIView alloc] initWithFrame:detailPage.view.bounds];
    form.backgroundColor=[UIColor groupTableViewBackgroundColor];
    editor.view=form; [form release];
    remarkField=[[UITextField alloc] initWithFrame:CGRectMake(12,16,MAX(100,form.bounds.size.width-24),36)];
    remarkField.autoresizingMask=UIViewAutoresizingFlexibleWidth;
    remarkField.borderStyle=UITextBorderStyleRoundedRect;
    remarkField.contentVerticalAlignment=UIControlContentVerticalAlignmentCenter;
    remarkField.placeholder=field(formParams,@"placeholder") ?: OCT(@"留空可清除备注",@"Leave blank to clear");
    remarkField.text=field(formParams,@"initial");
    [editor.view addSubview:remarkField];
    formColorControl=nil;
    if([formOperation isEqual:@"local.reportMessages"]){
        UILabel *caption=label(CGRectMake(12,58,MAX(100,form.bounds.size.width-24),44),13);
        caption.autoresizingMask=UIViewAutoresizingFlexibleWidth;caption.numberOfLines=2;
        caption.text=[NSString stringWithFormat:OCT(@"将附上所选的 %lu 条消息作为证据，不提交至公开法庭。",@"Includes %lu selected messages as evidence. No public court submission."),(unsigned long)[[formParams objectForKey:@"message_seqs"] count]];
        [editor.view addSubview:caption];
    }
    if([formOperation isEqual:@"titles.createCustom"]) {
        UILabel *caption=label(CGRectMake(12,62,296,18),13);
        caption.text=OCT(@"称号颜色",@"Title color"); [editor.view addSubview:caption];
        UISegmentedControl *colors=[[UISegmentedControl alloc] initWithItems:titleColorNames()];
        colors.segmentedControlStyle=UISegmentedControlStyleBar;
        colors.frame=CGRectMake(12,84,296,32);
        colors.selectedSegmentIndex=0;
        colors.autoresizingMask=UIViewAutoresizingFlexibleWidth;
        colors.tag=710;
        [editor.view addSubview:colors];
        formColorControl=colors;
        [colors release];
    }
    UIBarButtonItem *save=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:@selector(saveRemark)];
    editor.navigationItem.rightBarButtonItem=save; [save release];
    UIBarButtonItem *cancel=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancelRemarkByUser)];
    editor.navigationItem.leftBarButtonItem=cancel; [cancel release];
    [detailNavigation pushViewController:editor animated:(ocMotion && !formFromOutside)];
    [editor release];
}
- (void)cancelRemarkByUser {
    if(transitioningPage || busy) return;
    if(formFromOutside) {
        [remarkField resignFirstResponder];
        [self slideDetailOut];
    } else [self cancelRemark];
}
- (void)cancelRemark {
    [formOperation release]; formOperation=nil;
    [formParams release]; formParams=nil;
    formFromOutside=NO;
    [remarkField resignFirstResponder];
    [remarkField release]; remarkField=nil;
    formColorControl=nil;
    [detailNavigation popViewControllerAnimated:ocMotion];
}
- (void)saveRemark {
    if(!remarkField || busy || !formOperation)return;
    [self submitForm:[[remarkField.text copy] autorelease] ?: @""];
}
- (NSString *)momentsPath {
    return [self detailPath:@"moments" identifier:momentUser ?: [NSNumber numberWithInt:0]];
}
- (void)discardFeed {
    feedDirty=feedInitial=feedRequested=feedToTop=NO;
    [self cancelPendingComment];
    pendingLikeID=0;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(sendPendingLike) object:nil];
    [momentSnapshot release];momentSnapshot=nil;
    [momentSnapshotPath release];momentSnapshotPath=nil;
    [feedReadJob release];feedReadJob=nil;
    [feedModels removeAllObjects];momentsRevision++;
}
static NSDictionary *validFeed(NSDictionary *cache){
    if(!record(cache))return nil;
    NSArray *items=[cache objectForKey:@"moments"];
    if(![items isKindOfClass:[NSArray class]])return nil;
    for(id post in items)if(!record(post) || number([post objectForKey:@"id"])<=0)return nil;
    return cache;
}
- (void)setFeedSnapshot:(NSDictionary *)cache path:(NSString *)path {
    if(![momentSnapshotPath isEqual:path]){
        [feedModels removeAllObjects];
        [momentSnapshotPath release];momentSnapshotPath=[path copy];
    }
    [cache retain];[momentSnapshot release];momentSnapshot=cache;
    momentsRevision++;
}
- (void)queueEntryRefresh:(NSDictionary *)cache {
    if(!showingMoments || displayedMoment)return;
    feedInitial=OCRefreshOnOpen(cache!=nil);
    if(feedInitial || feedRequested)[self refreshVisibleFeed];
}
- (void)feedReadFinished:(NSArray *)delivery {
    NSArray *job=[delivery objectAtIndex:0];
    if(job!=feedReadJob || [job objectAtIndex:0]!=token)return;
    NSString *path=[job objectAtIndex:1];
    if(showingMoments && (transitioningPage || detailPage.tableView.dragging || detailPage.tableView.tracking)){
        [self performSelector:@selector(feedReadFinished:) withObject:delivery afterDelay:.06];return;
    }
    [feedReadJob release];feedReadJob=nil;
    NSDictionary *snapshot=record([delivery objectAtIndex:1]);
    BOOL visible=showingMoments && !displayedMoment && [path isEqual:[self momentsPath]];
    if(showingMoments && !visible)return;
    if(snapshot || visible)[self setFeedSnapshot:snapshot path:path];
    if(!visible)return;
    if(snapshot)[self renderMoments:snapshot];
    [self queueEntryRefresh:snapshot];
}
- (void)readFeedDisk:(NSArray *)job {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSDictionary *data=validFeed([NSDictionary dictionaryWithContentsOfFile:[job objectAtIndex:1]]);
    [self performSelectorOnMainThread:@selector(feedReadFinished:) withObject:[NSArray arrayWithObjects:job,data ?: (id)[NSNull null],nil] waitUntilDone:NO];
    [pool drain];
}
- (void)startFeedRead:(NSString *)path {
    if(!token || [momentSnapshotPath isEqual:path] || ([feedReadJob count] && [[feedReadJob objectAtIndex:1] isEqual:path]))return;
    [feedReadJob release];feedReadJob=[[NSArray alloc] initWithObjects:token,path,nil];
    [NSThread detachNewThreadSelector:@selector(readFeedDisk:) toTarget:self withObject:feedReadJob];
}
- (NSDictionary *)currentMoments {
    if(noticeSnapshot && detailPage.momentRoute==4)return noticeSnapshot;
    NSString *path=[self momentsPath];
    if(![momentSnapshotPath isEqual:path]){
        // Synchronous fallback only when restoring an older nested route.
        [feedReadJob release];feedReadJob=nil;
        [self setFeedSnapshot:validFeed([NSDictionary dictionaryWithContentsOfFile:path]) path:path];
    }
    return momentSnapshot;
}
- (NSDictionary *)momentParams:(NSNumber *)identifier {
    return [NSDictionary dictionaryWithObjectsAndKeys:identifier,@"moment_id",[momentUser ?: [NSNumber numberWithInt:0] stringValue],@"cache_scope",nil];
}
- (void)fetchMomentsBefore:(NSNumber *)cursor {
    // First-page requests already acquired the shared slot in refreshVisibleFeed.
    if(number(cursor)>0){
        NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
        if(now<feedDue){[self setStatus:OCT(@"请稍后再试",@"Try again shortly")];return;}
        feedDue=now+3;
    }
    NSMutableDictionary *params=[NSMutableDictionary dictionaryWithObjectsAndKeys:cursor,@"before_id",[NSNumber numberWithInt:20],@"limit",nil];
    if(momentUser) [params setObject:momentUser forKey:@"user_id"];
    else [params setObject:@"friends" forKey:@"scope"];
    [self request:momentUser?@"moments.user":@"moments.feed" params:params];
}
- (NSDictionary *)savedMomentContext {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        momentUser ?: [NSNull null],@"user",displayedMoment ?: [NSNull null],@"post",
        momentParentUser ?: [NSNull null],@"parent",momentParentOriginGroup ?: [NSNull null],@"parentOrigin",
        [NSNumber numberWithBool:momentsFromProfile],@"fromProfile",
        [NSValue valueWithCGPoint:momentAuthorReturnOffset],@"offset",
        [NSValue valueWithCGPoint:momentsFeedOffset],@"feedOffset",nil];
}
- (void)restoreMomentContext:(NSDictionary *)context {
    id userValue=[context objectForKey:@"user"], post=[context objectForKey:@"post"], parent=[context objectForKey:@"parent"], origin=[context objectForKey:@"parentOrigin"];
    [momentUser release]; momentUser=(userValue && userValue!=[NSNull null])?[userValue retain]:nil;
    [displayedMoment release]; displayedMoment=(post && post!=[NSNull null])?[post retain]:nil;
    [momentParentUser release]; momentParentUser=(parent && parent!=[NSNull null])?[parent retain]:nil;
    [momentParentOriginGroup release]; momentParentOriginGroup=(origin && origin!=[NSNull null])?[origin retain]:nil;
    momentsFromProfile=[[context objectForKey:@"fromProfile"] boolValue];
    momentAuthorReturnOffset=[[context objectForKey:@"offset"] CGPointValue];
    momentsFeedOffset=[[context objectForKey:@"feedOffset"] CGPointValue];
}
- (void)openMomentsFor:(NSNumber *)who {
    if(transitioningPage) return;
    if(detailNavigation && detailNavigation.topViewController!=detailPage)return;
    if([momentStack count]>=2){
        [self notify:OCT(@"请先返回上一层朋友圈",@"Go back to the previous feed first") message:nil];return;
    }
    if(momentAuthorDetail) {
        // The current profile was opened from a moments view. Entering the
        // profile's own moments overwrites the global view context; save the
        // outer moments context so the profile's 朋友圈 back can restore it.
        if(!momentStack) momentStack=[[NSMutableArray alloc] init];
        [momentStack addObject:[self savedMomentContext]];
    }
    [self leavePositionedDetail];
    momentsFromProfile=detailNavigation && detailUser!=nil;
    [momentParentUser release]; momentParentUser=momentsFromProfile?[detailUser retain]:nil;
    [momentParentOriginGroup release]; momentParentOriginGroup=(momentsFromProfile && detailOriginGroup)?[detailOriginGroup retain]:nil;
    BOOL nested=detailNavigation!=nil;
    showingMoments=YES;
    if(nested){[self prepareDetailChild:OCT(@"朋友圈",@"Moments")];detailPage.momentRoute=1;detailPage.returnAction=@selector(closeMoments);}
    else{[self presentDetailAnimated:NO];}
    momentAuthorDetail=NO;
    [momentUser release]; momentUser=[who retain];
    [displayedMoment release]; displayedMoment=nil;
    NSString *path=[self momentsPath];
    BOOL cached=[momentSnapshotPath isEqual:path];
    NSDictionary *cache=cached?momentSnapshot:nil;
    if(!cached)[self startFeedRead:path];
    momentsFeedOffset=CGPointZero;
    [self renderMoments:cache];
    detailPage.tableView.contentOffset=CGPointZero;
    if(nested)[self pushDetailChild];else [self commitConversationTransition];
    feedRequested=feedToTop=NO;
    feedInitial=feedDirty=NO;
    if(cached)[self queueEntryRefresh:cache];
}
- (void)returnToMomentFromAuthor {
    if(transitioningPage || !momentAuthorDetail || (!nativeReturning && detailNavigation.topViewController!=detailPage))return;
    [self leavePositionedDetail];
    momentAuthorDetail=NO; showingMoments=YES;
    [detailUser release];detailUser=[momentParentUser retain];
    if(detailPage.momentRoute==3){[self popDetailChild];return;}
    // A chat may have released the original controllers to save memory.
    [self beginLayerTransition:detailNavigation.view entering:NO];
    [self renderMoments:[self currentMoments]];
    [self restoreDetailOffset:momentAuthorReturnOffset];
    [self commitConversationTransition];
}
- (void)closeMoments {
    if(transitioningPage || !showingMoments || (!nativeReturning && detailNavigation.topViewController!=detailPage))return;
    if(detailPage.momentRoute==4 && noticeSource){
        [self resetNoticeComment];
        [displayedMoment release];displayedMoment=nil;
        [noticeSnapshot release];noticeSnapshot=nil;noticeSource=nil;
        detailPage.returnAction=NULL;detailPage.momentRoute=0;showingMoments=NO;
        if(!nativeReturning)[detailNavigation popViewControllerAnimated:ocMotion];
        noticeDue=0;return;
    }
    if(!displayedMoment && !(momentsFromProfile && momentParentUser)) { [self slideDetailOut]; return; }
    [momentComment resignFirstResponder];
    if(displayedMoment) {
        [displayedMoment release]; displayedMoment=nil;
        if(detailPage.momentRoute==2){
            [self leaveCommentBar];
            [self popDetailChild];return;
        }
        [self beginLayerTransition:detailNavigation.view entering:NO];
        [self renderMoments:[self currentMoments]];
        [self restoreDetailOffset:momentsFeedOffset];
        [self commitConversationTransition];return;
    }
    BOOL nested=detailPage.momentRoute==1;
    if(!nested)[self beginLayerTransition:detailNavigation.view entering:NO];
    showingMoments=NO;
    if(momentsFromProfile && momentParentUser) {
        [detailUser release]; detailUser=[momentParentUser retain];
        [momentParentUser release]; momentParentUser=nil;
        [detailOriginGroup release]; detailOriginGroup=[momentParentOriginGroup retain];
        [momentParentOriginGroup release]; momentParentOriginGroup=nil;
        momentsFromProfile=NO;
        if([momentStack count]) {
            NSDictionary *context=[[momentStack lastObject] retain];
            [momentStack removeLastObject];
            [self restoreMomentContext:context];
            [context release];
            momentAuthorDetail=YES;
        } else {
            [momentUser release]; momentUser=nil;
            [displayedMoment release]; displayedMoment=nil;
            momentAuthorDetail=NO;
        }
        if(nested)[self popDetailChild];
        else{[self renderDetail];[self commitConversationTransition];}
    } else {
        [momentParentOriginGroup release]; momentParentOriginGroup=nil;
        [self dismissDetailAnimated:NO];
        [self commitConversationTransition];
    }
}
- (UIScrollView *)prepareDraftEditor:(NSString *)title post:(BOOL)posting {
    [self hideFixedInput];
    UIViewController *editor=[[OCContentPage alloc] init];
    editor.title=title;
    UIScrollView *form=[[UIScrollView alloc] initWithFrame:CGRectMake(0,0,320,416)];
    form.backgroundColor=tabletLayout?screen.backgroundColor:[UIColor groupTableViewBackgroundColor];
    form.autoresizingMask=UIViewAutoresizingFlexibleHeight|UIViewAutoresizingFlexibleWidth;
    editor.view=form;
    draftBackground=[[[UIControl alloc] initWithFrame:CGRectMake(0,0,320,600)] autorelease];
    [draftBackground addTarget:self action:@selector(dismissDraftKeyboard) forControlEvents:UIControlEventTouchUpInside];
    [form addSubview:draftBackground];
    draftPhotos=[[NSMutableArray alloc] init];
    UIBarButtonItem *done=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(closeMomentComposer)];
    editor.navigationItem.leftBarButtonItem=done; [done release];
    if(posting)editor.navigationItem.rightBarButtonItem=[[[UIBarButtonItem alloc] initWithTitle:OCT(@"发布",@"Post") style:UIBarButtonItemStyleDone target:self action:@selector(publishMomentDraft)] autorelease];
    [detailNavigation pushViewController:editor animated:ocMotion];
    [editor release]; [form release];
    return form;
}
- (void)configureDraftText:(UIScrollView *)form y:(CGFloat)y placeholder:(NSString *)placeholder {
    momentDraft=[[UITextView alloc] initWithFrame:CGRectMake(12,y,296,91)];
    momentDraft.font=[UIFont systemFontOfSize:16]; momentDraft.delegate=self;
    [form addSubview:momentDraft];
    momentDraftPlaceholder=label(CGRectMake(18,y+3,278,24),16);
    momentDraftPlaceholder.text=placeholder;
    momentDraftPlaceholder.textColor=[UIColor grayColor];
    momentDraftPlaceholder.userInteractionEnabled=NO;
    [form addSubview:momentDraftPlaceholder];
    momentDraftCount=label(CGRectMake(228,y+91,80,18),12);
    momentDraftCount.textAlignment=UITextAlignmentRight;
    momentDraftCount.text=@"0/1000"; [form addSubview:momentDraftCount];
    UILabel *caption=label(CGRectMake(12,y+113,150,18),14); caption.text=OCT(@"配图",@"Photos");
    caption.tag=8040;[form addSubview:caption];
    draftPhotoGrid=[[UIView alloc] initWithFrame:CGRectMake(12,y+136,296,0)];
    [form addSubview:draftPhotoGrid];
    draftFooter=[[UIView alloc] initWithFrame:CGRectZero];
    [form addSubview:draftFooter];
}
- (NSArray *)momentAudiences {
    return [NSArray arrayWithObjects:OCT(@"公开",@"Public"),OCT(@"仅朋友",@"Friends"),OCT(@"仅自己",@"Only me"),nil];
}
- (void)openMomentComposer {
    if(busy || !showingMoments || momentDraft) return;
    UIScrollView *form=[self prepareDraftEditor:OCT(@"发布动态",@"New post") post:YES];
    [self configureDraftText:form y:10 placeholder:OCT(@"这一刻的想法…",@"What's on your mind…")];
    UILabel *privacy=label(CGRectMake(12,1,150,20),14); privacy.text=OCT(@"谁可以看",@"Visibility");
    privacy.tag=8041;[draftFooter addSubview:privacy];
    momentVisibility=[[UISegmentedControl alloc] initWithItems:[self momentAudiences]];
    momentVisibility.frame=CGRectMake(12,27,296,34);
    momentVisibility.selectedSegmentIndex=1;
    [draftFooter addSubview:momentVisibility];
    [self layoutMomentDraft];
}
- (NSArray *)reportLabels {
    return [OCT(@"骚扰 广告 诈骗 色情 违法违规 隐私 未成年 机器人 其他",@"Abuse Spam Fraud Explicit Illegal Privacy Minors Bots Other") componentsSeparatedByString:@" "];
}
- (NSString *)reportKey {
    NSUInteger i=[[self reportLabels] indexOfObject:[reportReasons objectAtIndex:0]];
    NSArray *keys=[@"abuse spam fraud porn illegal privacy minor bot_abuse other" componentsSeparatedByString:@" "];
    return i<[keys count]?[keys objectAtIndex:i]:@"other";
}
- (void)openReport:(NSNumber *)identifier type:(NSString *)type {
    if(busy || momentDraft) return;
    [reportTargetType release]; reportTargetType=[type copy];
    UIScrollView *form=[self prepareDraftEditor:([type isEqual:@"group"]?OCT(@"举报群聊",@"Report group"):OCT(@"举报用户",@"Report user")) post:NO];
    reportingGroup=YES;
    reportGroupID=[identifier retain];
    reportReasons=[[NSMutableArray alloc] init];
    UILabel *title=label(CGRectMake(12,8,296,24),16); title.text=OCT(@"举报原因（必选）",@"Reason (required)");
    title.tag=8042;[form addSubview:title];
    NSArray *reasons=[self reportLabels];
    for(NSUInteger i=0;i<[reasons count];i++) {
        CGFloat x=12+(i%2)*151, y=37+(i/2)*38;
        UILabel *reason=label(CGRectMake(x,y+3,53,28),13); reason.text=[reasons objectAtIndex:i];
        reason.tag=8050+i;[form addSubview:reason];
        UISwitch *check=[[[UISwitch alloc] initWithFrame:CGRectMake(x+52,y+2,94,28)] autorelease];
        check.tag=i+1;
        [check addTarget:self action:@selector(toggleReportReason:) forControlEvents:UIControlEventValueChanged];
        [form addSubview:check];
    }
    UILabel *extra=label(CGRectMake(12,229,296,22),14); extra.text=OCT(@"补充说明",@"Details");
    extra.tag=8043;[form addSubview:extra];
    [self configureDraftText:form y:255 placeholder:OCT(@"补充说明（选填）",@"Details (optional)")];
    UIToolbar *toolbar=[[[UIToolbar alloc] initWithFrame:CGRectMake(0,4,320,44)] autorelease];
    UIBarButtonItem *space=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL] autorelease];
    UIBarButtonItem *trailing=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL] autorelease];
    UIBarButtonItem *submit=[[[UIBarButtonItem alloc] initWithTitle:OCT(@"提交举报",@"Submit report") style:UIBarButtonItemStyleDone target:self action:@selector(publishMomentDraft)] autorelease];
    submit.width=142;
    toolbar.items=[NSArray arrayWithObjects:space,submit,trailing,nil];
    toolbar.tag=8044;[draftFooter addSubview:toolbar];
    [self layoutMomentDraft];
}
- (void)toggleReportReason:(UISwitch *)value {
    NSArray *reasons=[self reportLabels];
    NSUInteger index=value.tag-1;
    if(index>=[reasons count]) return;
    NSString *reason=[reasons objectAtIndex:index];
    if(value.on) { if(![reportReasons containsObject:reason]) [reportReasons addObject:reason]; }
    else [reportReasons removeObject:reason];
    [momentDraft resignFirstResponder];
}
- (void)layoutMomentDraft {
    if(!momentDraft || !draftPhotoGrid || !draftFooter)return;
    UIScrollView *form=(UIScrollView *)draftPhotoGrid.superview;
    CGFloat width=[self detailWidth],span=OCContentMeasure(width,12,OCReadingWidth);
    CGFloat left=OCPanelInset(width,span),y=momentDraft.frame.origin.y;
    momentDraft.frame=CGRectMake(left,y,span,91);
    momentDraftPlaceholder.frame=CGRectMake(left+6,y+3,span-18,24);
    momentDraftCount.frame=CGRectMake(left+span-80,y+91,80,18);
    [form viewWithTag:8040].frame=CGRectMake(left,y+113,span,18);
    if(reportingGroup){
        [form viewWithTag:8042].frame=CGRectMake(left,8,span,24);
        [form viewWithTag:8043].frame=CGRectMake(left,229,span,22);
        CGFloat gap=span>320?24:6,cell=floor((span-gap)/2);
        for(NSUInteger i=0;i<9;i++){
            CGFloat x=left+(i%2)*(cell+gap),top=37+(i/2)*38;
            UISwitch *toggle=(UISwitch *)[form viewWithTag:i+1];
            CGRect r=toggle.frame;r.origin=CGPointMake(x+cell-r.size.width,top+2);toggle.frame=r;
            [form viewWithTag:8050+i].frame=CGRectMake(x,top+3,MAX(40,cell-r.size.width-2),28);
        }
        [draftFooter viewWithTag:8044].frame=CGRectMake(0,4,width,44);
    }else{
        [draftFooter viewWithTag:8041].frame=CGRectMake(left,1,span,20);
        momentVisibility.frame=CGRectMake(left,27,span,34);
    }
    [self renderDraftPhotoGrid];
    CGFloat limit=MAX(0,form.contentSize.height-form.bounds.size.height+form.contentInset.bottom);
    if(form.contentOffset.y>limit)form.contentOffset=CGPointMake(0,limit);
}
- (void)renderDraftPhotoGrid {
    NSUInteger count=[draftPhotos count];
    NSUInteger tiles=MIN((NSUInteger)9,count+1);
    CGFloat width=[self detailWidth],span=OCContentMeasure(width,12,OCReadingWidth);
    CGFloat dx=floor((span-10)/3),dy=width>320?dx:93,side=dy-7;
    for(NSUInteger i=0;i<9;i++) {
        UIButton *tile=(UIButton *)[draftPhotoGrid viewWithTag:700+i];
        UIButton *remove=(UIButton *)[draftPhotoGrid viewWithTag:720+i];
        BOOL hasPhoto=i<count;
        if(i>=tiles) { tile.hidden=YES; remove.hidden=YES; continue; }
        CGFloat x=6+(i%3)*dx, y=5+(i/3)*dy;
        if(!tile) {
            tile=[UIButton buttonWithType:UIButtonTypeRoundedRect];
            tile.tag=700+i;
            tile.frame=CGRectMake(x,y,86,86);
            [tile addTarget:self action:@selector(selectDraftTile:) forControlEvents:UIControlEventTouchUpInside];
            [draftPhotoGrid addSubview:tile];
        }
        tile.hidden=NO;tile.frame=CGRectMake(x,y,side,side);
        UIImage *image=hasPhoto?[[draftPhotos objectAtIndex:i] objectForKey:@"tile"]:nil;
        [tile setBackgroundImage:image forState:UIControlStateNormal];
        [tile setImage:hasPhoto?nil:chatGlyph(NO) forState:UIControlStateNormal];
        if(hasPhoto && !remove) {
            remove=button(CGRectMake(x+65,y-4,24,24),@"×",self,@selector(removeDraftPhoto:));
            remove.tag=720+i;
            [draftPhotoGrid addSubview:remove];
        }
        remove.hidden=!hasPhoto;
        if(remove){remove.frame=CGRectMake(x+side-21,y-4,24,24);[draftPhotoGrid bringSubviewToFront:remove];}
    }
    CGRect frame=draftPhotoGrid.frame;
    frame.origin.x=OCPanelInset(width,span);
    frame.size=CGSizeMake(span,9+((tiles+2)/3)*dy);
    draftPhotoGrid.frame=frame;
    CGFloat footerY=CGRectGetMaxY(frame)+8;
    draftFooter.frame=CGRectMake(0,footerY,width,reportingGroup?53:68);
    UIScrollView *form=(UIScrollView *)draftPhotoGrid.superview;
    CGFloat bottom=CGRectGetMaxY(draftFooter.frame)+8;
    form.contentSize=CGSizeMake(width,bottom);
    draftBackground.frame=CGRectMake(0,0,width,MAX(form.bounds.size.height,bottom));
}
- (void)removeDraftPhoto:(UIButton *)sender {
    NSUInteger index=sender.tag-720;
    if(index>=[draftPhotos count]) return;
    [draftPhotos removeObjectAtIndex:index];
    [self renderDraftPhotoGrid];
}
- (void)selectDraftTile:(UIButton *)sender {
    NSUInteger index=sender.tag-700;
    if(index==[draftPhotos count] && index<9) {
        [self openFreshAlbumForDraft:YES];
        return;
    }
    if(index>=[draftPhotos count] || mediaNavigation) return;
    UIImage *picture=[UIImage imageWithData:[[draftPhotos objectAtIndex:index] objectForKey:@"data"]];
    if(!picture) return;
    [momentDraft resignFirstResponder];
    OCPhotoPage *viewer=[[[OCPhotoPage alloc] init] autorelease];
    viewer.title=OCT(@"预览照片",@"Photo preview");
    viewer.view=photoSurface(picture);
    [self showPhotoViewer:viewer from:detailNavigation.topViewController];
}
- (void)dismissDraftKeyboard { [momentDraft resignFirstResponder]; }
- (void)textViewDidChange:(UITextView *)field {
    if(field!=momentDraft) return;
    NSString *body=field.text;
    if([body length]>1000) {
        NSUInteger end=[body rangeOfComposedCharacterSequenceAtIndex:1000].location;
        field.text=[body substringToIndex:end];
    }
    NSUInteger count=[field.text length];
    momentDraftPlaceholder.hidden=count>0;
    momentDraftCount.text=[NSString stringWithFormat:@"%lu/1000",(unsigned long)count];
}
- (void)releaseDraft {
    ++draftPickGeneration;draftSubmitting=NO;
    if(pickerForDraft && photoPicker)[self imagePickerControllerDidCancel:photoPicker];
    [momentDraft resignFirstResponder]; momentDraft.delegate=nil;
    [momentDraft release]; momentDraft=nil;
    momentDraftPlaceholder=momentDraftCount=nil; draftBackground=nil;
    [momentVisibility release]; momentVisibility=nil;
    [draftPhotoGrid release]; draftPhotoGrid=nil;
    [draftFooter release]; draftFooter=nil;
    [draftPhotos release]; draftPhotos=nil;
    [reportReasons release]; reportReasons=nil;
    [reportGroupID release]; reportGroupID=nil;
    [reportTargetType release]; reportTargetType=nil;
    reportingGroup=NO;
}
- (void)closeMomentComposer {
    if(!momentDraft || draftSubmitting)return;
    [detailNavigation popViewControllerAnimated:ocMotion];
    [self releaseDraft];
}
- (void)publishMomentDraft {
    if(!momentDraft || photoPicker || draftSubmitting)return;
    if(busy){
        [self notify:OCT(@"尚未提交",@"Not submitted") message:OCT(@"正在处理上一项操作，请稍后再试。",@"Another request is running. Try again shortly.")];return;
    }
    NSString *body=[momentDraft.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if([body length]>1000) return;
    [self dismissDraftKeyboard];
    NSArray *photos=[[draftPhotos copy] autorelease];
    if(reportingGroup) {
        if(![reportReasons count]) { [self notify:OCT(@"请选择举报原因",@"Choose a reason") message:nil]; return; }
        NSString *reason=[NSString stringWithFormat:OCT(@"举报原因：%@%@",@"Reason: %@%@"),[reportReasons componentsJoinedByString:@"、"],[body length]?[NSString stringWithFormat:OCT(@"\n补充说明：%@",@"\nDetails: %@"),body]:@""];
        [self request:@"local.groupReport" params:[NSDictionary dictionaryWithObjectsAndKeys:reportGroupID,@"target_id",reportTargetType,@"target_type",[self reportKey],@"category",reason,@"reason",photos,@"photos",nil]];
    } else {
        if(![body length] && ![photos count]) { [self notify:OCT(@"请输入正文或添加照片",@"Enter text or add photos") message:nil]; return; }
        [self request:@"local.momentPhoto" params:[NSDictionary dictionaryWithObjectsAndKeys:body,@"body",[NSNumber numberWithInteger:momentVisibility.selectedSegmentIndex],@"visibility",photos,@"photos",nil]];
    }
}
- (UIView *)newDetailEntryBar:(UITextField **)field placeholder:(NSString *)placeholder glyph:(UIImage *)glyph action:(SEL)action {
    UIView *entry=[[UIView alloc] initWithFrame:CGRectMake(0,0,320,44)];
    UINavigationBar *backing=[[[UINavigationBar alloc] initWithFrame:entry.bounds] autorelease];
    backing.userInteractionEnabled=NO;
    backing.autoresizingMask=UIViewAutoresizingFlexibleWidth;
    [entry addSubview:backing];
    *field=[input(CGRectMake(8,7,266,30),placeholder) retain];
    (*field).delegate=self;
    [entry addSubview:*field];
    (*field).autoresizingMask=UIViewAutoresizingFlexibleWidth;
    UIButton *submit=entryButton(CGRectMake(282,7,30,30),glyph,self,action);
    submit.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;
    [entry addSubview:submit];
    return entry;
}
- (void)hideFixedInput {
    [fixedInputBar removeFromSuperview]; fixedInputBar=nil;
    UITableView *view=detailPage.tableView;
    if(view) {
        view.contentInset=UIEdgeInsetsMake(0,0,0,0);
        view.scrollIndicatorInsets=view.contentInset;
    }
}
- (void)showFixedInput:(UIView *)entry {
    if(!entry || !detailNavigation) return;
    if(fixedInputBar!=entry) {
        [self hideFixedInput];
        fixedInputBar=entry;
        entry.autoresizingMask=UIViewAutoresizingFlexibleTopMargin|UIViewAutoresizingFlexibleWidth;
        [detailPage.view addSubview:entry];
    }
    [self layoutFixedInput];
}
- (void)layoutFixedInput {
    if(!fixedInputBar || fixedInputBar.superview!=detailPage.view) return;
    CGFloat bottom=detailPage.view.bounds.size.height;
    CGFloat inset=44+detailKeyboardHeight;
    fixedInputBar.frame=CGRectMake(0,MAX(44,bottom-inset),[self detailWidth],44);
    UITableView *view=detailPage.tableView;
    view.contentInset=UIEdgeInsetsMake(0,0,inset,0);
    view.scrollIndicatorInsets=view.contentInset;
}
- (void)layoutContactAlert {
    UIAlertView *activeAlert=contactAlert ?: customTitleAlert;
    UIView *parent=activeAlert.superview;
    if(!parent) return;
    CGPoint center=contactAlertCenter;
    CGFloat keyboardTop=parent.bounds.size.height-detailKeyboardHeight;
    if(detailKeyboardHeight>0) center.y=MAX(activeAlert.bounds.size.height/2+12,MIN(center.y,keyboardTop-activeAlert.bounds.size.height/2-12));
    activeAlert.center=center;
}
- (void)detailKeyboardShown:(NSNotification *)note {
    id value=[[note userInfo] objectForKey:@"UIKeyboardBoundsUserInfoKey"];
    detailKeyboardHeight=value?[value CGRectValue].size.height:0;
#if OC_MODERN_SDK
    NSValue *finalFrame=(&UIKeyboardFrameEndUserInfoKey!=NULL && UIKeyboardFrameEndUserInfoKey)
        ? [[note userInfo] objectForKey:UIKeyboardFrameEndUserInfoKey] : nil;
    if(finalFrame){
        CGRect keyboard=[window convertRect:[finalFrame CGRectValue] fromWindow:nil];
        CGRect frame=[screen convertRect:keyboard fromView:window];
        CGRect overlap=CGRectIntersection(screen.bounds,frame);
        detailKeyboardHeight=CGRectIsNull(overlap)?0:overlap.size.height;
    }
#endif
    if(detailKeyboardHeight<=0)detailKeyboardHeight=tabletLayout?264:216;
#if OC_MODERN_SDK
    if(tabletLayout && !login.hidden)[self layoutPadLogin];
#endif
    if(chat && [self composerEditing])[self layout:YES];
    [self layoutContactAlert];
    [self layoutFixedInput];
    if(momentDraft && [momentDraft isFirstResponder]) {
        UIScrollView *form=(UIScrollView *)momentDraft.superview;
        form.contentInset=UIEdgeInsetsMake(0,0,detailKeyboardHeight,0);
        [form scrollRectToVisible:momentDraft.frame animated:ocMotion];
    }
}
- (void)detailKeyboardHidden:(NSNotification *)note {
    detailKeyboardHeight=0;
#if OC_MODERN_SDK
    if(tabletLayout && !login.hidden)[self layoutPadLogin];
#endif
    if(chat && editingMessage)[self layout:NO];
    [self layoutContactAlert];
    [self layoutFixedInput];
    UIScrollView *form=(UIScrollView *)momentDraft.superview;
    if(form) form.contentInset=UIEdgeInsetsMake(0,0,0,0);
}
- (UIImage *)selectedLikeBackground {
    static UIImage *image;
    if(!image) {
        UIGraphicsBeginImageContext(CGSizeMake(69,30));
        CGContextRef c=UIGraphicsGetCurrentContext();
        CGContextSetRGBFillColor(c,.16,.39,.72,1);
        CGContextMoveToPoint(c,8,0);
        CGContextAddArcToPoint(c,69,0,69,30,8);
        CGContextAddArcToPoint(c,69,30,0,30,8);
        CGContextAddArcToPoint(c,0,30,0,0,8);
        CGContextAddArcToPoint(c,0,0,69,0,8);
        CGContextClosePath(c); CGContextFillPath(c);
        image=[UIGraphicsGetImageFromCurrentImageContext() retain];
        UIGraphicsEndImageContext();
    }
    return image;
}
- (UITableViewCell *)resultTiles:(UITableView *)t entry:(NSDictionary *)entry {
    UITableViewCell *cell=[t dequeueReusableCellWithIdentifier:@"searchTiles"];
    if(!cell){cell=[[[UITableViewCell alloc] initWithFrame:CGRectZero reuseIdentifier:@"searchTiles"] autorelease];cell.selectionStyle=UITableViewCellSelectionStyleNone;}
    NSArray *batch=[entry objectForKey:@"batch"];
    for(int i=0;i<3;i++){
        UIButton *tile=(UIButton *)[cell.contentView viewWithTag:330+i];
        if(i>=[batch count]){tile.hidden=YES;continue;}
        if(!tile){
            tile=[UIButton buttonWithType:UIButtonTypeCustom];tile.tag=330+i;tile.frame=CGRectMake(7+96*i,3,90,90);
            MediaView *v=[[[MediaView alloc] initWithFrame:tile.bounds] autorelease];v.tag=310;v.contentMode=UIViewContentModeScaleAspectFill;
            v.clipsToBounds=YES;v.backgroundColor=[UIColor colorWithWhite:.88 alpha:1];[tile addSubview:v];
            UIImageView *video=[[[UIImageView alloc] initWithImage:componentArt(@"VideoPlay.png")] autorelease];
            video.frame=CGRectMake(28,28,30,30);video.tag=311;[tile addSubview:video];
            [tile addTarget:self action:@selector(tapMediaResult:) forControlEvents:UIControlEventTouchUpInside];[cell.contentView addSubview:tile];
        }
        tile.hidden=NO;
        NSDictionary *row=[batch objectAtIndex:i];BOOL movie=videoMessage(row);
        [tile viewWithTag:311].hidden=!movie;
        long long media=movie?videoPosterID(row):mediaID(row,@"media_id",@"body");
        MediaView *thumb=(MediaView *)[tile viewWithTag:310];
        NSNumber *mid=[NSNumber numberWithLongLong:media];
        NSString *path=media>0?[self avatarPath:mid]:nil;
        [self bindResource:thumb identifier:mid scope:chat path:path];
    }
    return cell;
}
- (void)tapMediaResult:(UIButton *)sender {
    if(!showingSearch || searchKind!=2 || busy || transfer)return;
    UITableView *list=detailPage.tableView;
    NSIndexPath *p=[list indexPathForRowAtPoint:[sender convertPoint:CGPointMake(8,8) toView:list]];
    if(!p || p.row>=[detailRows count])return;
    NSArray *batch=[[detailRows objectAtIndex:p.row] objectForKey:@"batch"];
    NSUInteger slot=sender.tag-330;
    if(slot>=[batch count])return;
    NSDictionary *row=[batch objectAtIndex:slot];
    viewingMomentImage=NO;downloadingFile=NO;
    NSString *ext=movieExtension(row);downloadingMovie=ext!=nil;
    if(ext)[self lookupAttachment:row extension:ext];else [self lookupImage:row];
}
- (void)tapMomentPhoto:(UIButton *)sender {
    UITableView *view=detailPage.tableView;
    CGPoint point=[sender convertPoint:CGPointMake(8,8) toView:view];
    NSIndexPath *index=[view indexPathForRowAtPoint:point];
    if(!index || index.row>=[detailRows count]) return;
    NSArray *ids=[[detailRows objectAtIndex:index.row] objectForKey:@"thumbnails"];
    NSUInteger position=sender.tag-330;
    if(position<[ids count]) [self showMomentPhoto:[ids objectAtIndex:position]];
}
// A notification reuses the data page across posts. A trip to the author
// profile retains the original post and must keep its draft.
- (void)resetNoticeComment {
    [self cancelMomentReply];
    UIView *barView=momentCommentBar ?: [detailPage.view viewWithTag:9821];
    UITextField *field=momentComment ?: (UITextField *)[barView viewWithTag:9822];
    [field resignFirstResponder];
    field.text=@"";
    field.leftView=nil;
    if(barView && fixedInputBar==barView)[self hideFixedInput];
    else [barView removeFromSuperview];
    [self leaveCommentBar];
}
- (void)leaveCommentBar {
    [self cancelPendingComment];
    fixedInputBar=nil;
    [momentComment release];momentComment=nil;
    [momentCommentBar release];momentCommentBar=nil;
}
- (void)restoreCommentBar {
    if(!momentCommentBar){
        UIView *barView=[detailPage.view viewWithTag:9821];
        if(barView){
            momentCommentBar=[barView retain];
            momentComment=[(UITextField *)[barView viewWithTag:9822] retain];
        }else{
            momentCommentBar=[self newDetailEntryBar:&momentComment placeholder:OCT(@"写评论",@"Write a comment") glyph:chatSendGlyph() action:@selector(sendInlineComment)];
            momentCommentBar.tag=9821;momentComment.tag=9822;
            momentComment.returnKeyType=UIReturnKeySend;
        }
    }
    if(!momentComment.leftView)detailPage.replyUserID=0;
    if(momentCommentBar.superview==detailPage.view)fixedInputBar=momentCommentBar;
    [self showFixedInput:momentCommentBar];
}
- (void)styleMomentLike:(UIButton *)like entry:(NSDictionary *)entry {
    BOOL liked=number([entry objectForKey:@"liked"])!=0;
    BOOL pending=pendingLikeID>0 && pendingLikeID==number(displayedMoment);
    NSString *caption=liked?OCT(@"已赞",@"Liked"):OCT(@"点赞",@"Like");
    NSString *title=pending?OCT(@"处理中…",@"Wait…"):[NSString stringWithFormat:@"%@ %@",caption,[entry objectForKey:@"likes"]];
    like.font=[UIFont boldSystemFontOfSize:[title length]>8?11:13];
    [like setTitle:title forState:UIControlStateNormal];
    [like setTitleColor:liked?[UIColor whiteColor]:[UIColor colorWithRed:.17 green:.33 blue:.61 alpha:1] forState:UIControlStateNormal];
    [like setBackgroundImage:liked?[self selectedLikeBackground]:nil forState:UIControlStateNormal];
    like.enabled=!pending;
}
- (void)updateLikeButton:(NSDictionary *)post {
    if(!showingMoments || !displayedMoment)return;
    for(NSUInteger i=0;i<[detailRows count];i++){
        NSDictionary *entry=[detailRows objectAtIndex:i];
        if(![[entry objectForKey:@"action"] isEqual:@"momentAuthor"])continue;
        if(post){
            NSMutableDictionary *row=[NSMutableDictionary dictionaryWithDictionary:entry];
            [row setObject:likeField(post,YES) ?: [NSNumber numberWithInt:0] forKey:@"liked"];
            [row setObject:likeField(post,NO) ?: [NSNumber numberWithInt:0] forKey:@"likes"];
            [detailRows replaceObjectAtIndex:i withObject:row];entry=row;
        }
        UITableViewCell *cell=[detailPage.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:i inSection:0]];
        UIButton *like=(UIButton *)[cell.contentView viewWithTag:305];
        if(like)[self styleMomentLike:like entry:entry];
        break;
    }
}
- (void)sendPendingLike {
    if(!pendingLikeID)return;
    if(!token || !showingMoments || number(displayedMoment)!=pendingLikeID){
        pendingLikeID=0;[self updateLikeButton:nil];return;
    }
    // Wait for the shared request slot only BEFORE dispatch. Never retry a toggle.
    if(busy){[self performSelector:@selector(sendPendingLike) withObject:nil afterDelay:.12];return;}
    [self request:@"moments.like" params:[self momentParams:displayedMoment]];
}
- (void)toggleMomentLike {
    if(pendingLikeID || !showingMoments || number(displayedMoment)<=0)return;
    pendingLikeID=number(displayedMoment);
    [self updateLikeButton:nil];[self sendPendingLike];
}
- (void)cancelPendingComment {
    if(!pendingComment)return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(retryComment:) object:pendingComment];
    [pendingComment release];pendingComment=nil;
}
- (void)retryComment:(NSArray *)job {
    if(job!=pendingComment)return;
    BOOL same=showingMoments && [job objectAtIndex:0]==momentComment && [job objectAtIndex:1]==detailPage &&
        detailPage==detailNavigation.topViewController && [[job objectAtIndex:2] isEqual:displayedMoment] &&
        [[job objectAtIndex:3] isEqual:momentComment.text] && number([job objectAtIndex:4])==uid;
    [self cancelPendingComment];
    if(same)[self sendInlineComment];
}
- (void)cancelMomentReply {
    [self cancelPendingComment];
    detailPage.replyUserID=0;
    momentComment.leftView=nil;
    momentComment.leftViewMode=UITextFieldViewModeNever;
}
- (void)selectMomentReply:(NSDictionary *)entry {
    long long author=number([entry objectForKey:@"id"]);
    if(!displayedMoment || !showingMoments || !momentComment || author<=0 || busy)return;
    [self cancelMomentReply];
    detailPage.replyUserID=author;
    UIButton *cancel=button(CGRectMake(0,0,100,26),[NSString stringWithFormat:@"%@ ×",field(entry,@"title") ?: OCT(@"回复",@"Reply")],self,@selector(cancelMomentReply));
    cancel.font=[UIFont boldSystemFontOfSize:12];
    momentComment.leftView=cancel;
    momentComment.leftViewMode=UITextFieldViewModeAlways;
    [momentComment becomeFirstResponder];
}
- (void)sendInlineComment {
    [self cancelPendingComment];
    if(!displayedMoment || !momentComment || !showingMoments || detailNavigation.topViewController!=detailPage ||
       momentCommentBar.superview!=detailPage.view || fixedInputBar!=momentCommentBar)return;
    NSString *value=[momentComment.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(![value length])return;
    if([value length]>500){[self notify:OCT(@"评论过长",@"Comment too long") message:OCT(@"最多 500 字",@"Maximum 500 characters")];return;}
    if(busy){
        if(passiveRequest){
            pendingComment=[[NSArray alloc] initWithObjects:momentComment,detailPage,displayedMoment,[[momentComment.text copy] autorelease],[NSNumber numberWithLongLong:uid],nil];
            [self performSelector:@selector(retryComment:) withObject:pendingComment afterDelay:.2];
        }else [self showMediaNotice:OCT(@"正在处理，请稍候",@"Request in progress")];
        return;
    }
    NSMutableDictionary *params=[NSMutableDictionary dictionaryWithDictionary:[self momentParams:displayedMoment]];
    [params setObject:[NSNumber numberWithLongLong:detailPage.replyUserID] forKey:@"reply_to_user_id"];
    [params setObject:value forKey:@"body"];
    [momentComment resignFirstResponder];
    [self request:@"moments.comment" params:params];
}
- (void)restoreDetailOffset:(CGPoint)offset {
    UITableView *view=detailPage.tableView;
    [view layoutIfNeeded];
    CGFloat last=MAX(0,view.contentSize.height-view.bounds.size.height+view.contentInset.bottom);
    view.contentOffset=CGPointMake(0,MIN(last,MAX(0,offset.y)));
}
- (void)refreshMomentsFromTitle {
    if(!showingMoments || !detailNavigation || !token || detailPage!=detailNavigation.topViewController)return;
    feedRequested=YES;[self refreshVisibleFeed];
}
// One outstanding read, using the same timer and RPC path as other foreground work.
- (void)refreshVisibleFeed {
#if OC_MODERN_SDK
    if(padRotating)return;
#endif
    if(!showingMoments || !active || !token || !detailNavigation || detailNavigation.topViewController!=detailPage ||
       busy || transitioningPage || feedReadJob || pendingLikeID || momentDraft || mediaNavigation ||
       dismissibleChatSheet || photoPicker || albumPanel || previewPanel || momentComment.editing || [momentComment.text length])return;
    NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
    if(!feedRequested && !feedInitial && !feedDirty)return;
    UITableView *list=detailPage.tableView;
    if(!list.window || list.dragging || list.tracking || list.decelerating)return;
    if(feedDirty){
        feedDirty=NO;
        CGPoint offset=list.contentOffset;
        [self renderMoments:[self currentMoments]];
        [self restoreDetailOffset:offset];
    }
    if(displayedMoment)feedInitial=NO;
    if((!feedRequested && !feedInitial) || now<feedDue || !showingMoments)return;
    startingAutomaticRequest=!feedRequested;
    feedRequested=feedInitial=NO;
    feedDue=now+3; // shared 20/minute ceiling; never schedules a periodic list read
    [self readVisibleMoments];
    startingAutomaticRequest=NO;
}
- (void)readVisibleMoments {
    if(!displayedMoment){[self fetchMomentsBefore:[NSNumber numberWithInt:0]];return;}
    // The worker requests the exact ID first. Keep the source and exclusive
    // cursor for old servers and for the existing scoped cache merge.
    long long post=number(displayedMoment);
    if(post<=0 || post==LLONG_MAX)return;
    NSMutableDictionary *p=[NSMutableDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithLongLong:post+1],@"before_id",[NSNumber numberWithInt:1],@"limit",nil];
    if(momentUser)[p setObject:momentUser forKey:@"user_id"];
    else [p setObject:@"friends" forKey:@"scope"];
    [self request:momentUser?@"moments.user":@"moments.feed" params:p];
}
- (CGFloat)detailContentExtra {
    return OCRowExtra([self detailWidth],detailPage.tableView.style==UITableViewStyleGrouped);
}
- (CGFloat)detailWidth {
    if(!tabletLayout || !detailOverlay)return 320;
    return OCDetailFrames(screen.bounds.size.width,screen.bounds.size.height,login.hidden).width;
}
- (NSDictionary *)modelForMoment:(NSDictionary *)item {
    NSNumber *identifier=[item objectForKey:@"id"];
    if(!feedModels)feedModels=[[NSMutableDictionary alloc] init];
    NSDictionary *cached=[feedModels objectForKey:identifier];
    CGFloat width=[self detailWidth];
    if(cached && number([cached objectForKey:@"layoutWidth"])==width && [[cached objectForKey:@"source"] isEqual:item])return cached;
    NSDictionary *author=record([item objectForKey:@"author"]);
    NSString *summary=readableEmoji(field(item,@"body"));
    id mini=record([item objectForKey:@"miniapp"]);
    if(mini){
        NSString *name=field(mini,@"title") ?: field(mini,@"name") ?: field(mini,@"app_id");
        summary=[NSString stringWithFormat:@"%@%@%@ %@",summary ?: @"",summary?@"\n":@"",OCT(@"[小程序]",@"[Mini app]"),name ?: @""];
    }
    if(!summary)summary=OCT(@"[媒体动态]",@"[Media]");
    NSString *meta=[NSString stringWithFormat:OCT(@"%@  ·  %@ 赞  ·  %@ 评论",@"%@ · %@ likes · %@ comments"),
        [self detailTimestamp:[item objectForKey:@"created_at"]],likeField(item,NO) ?: [NSNumber numberWithInt:0],plainValue([item objectForKey:@"comment_count"]) ?: @"0"];
    NSNumber *mid=[NSNumber numberWithLongLong:mediaID(author,@"avatar_media_id",@"avatar_url")];
    NSArray *thumbs=momentPictures(item);
    CGFloat h=MAX(60,54+[summary sizeWithFont:[UIFont systemFontOfSize:14] constrainedToSize:CGSizeMake(width-102,110) lineBreakMode:UILineBreakModeWordWrap].height)+OCPhotoStep(width)*(([thumbs count]+2)/3);
    NSDictionary *model=[NSDictionary dictionaryWithObjectsAndKeys:field(author,@"nickname") ?: field(author,@"username") ?: OCT(@"用户",@"User"),@"title",summary,@"preview",meta,@"meta",thumbs,@"thumbnails",@"momentShow",@"action",identifier,@"id",mid,@"avatar",[NSNumber numberWithFloat:h],@"momentHeight",item,@"source",[NSNumber numberWithInt:(int)width],@"layoutWidth",nil];
    if([feedModels count]>=devicePolicy.read.feedModels && !cached)
        [feedModels removeObjectForKey:[[feedModels keyEnumerator] nextObject]];
    [feedModels setObject:model forKey:identifier];return model;
}
#if OC_MODERN_SDK
- (void)reflowPadFeed {
    // Stable identifiers and identical grid steps permit a width-only update.
    // Leave the live header, avatars, photos and section separators attached.
    UITableView *feed=detailPage.tableView;
    if(feed.numberOfSections!=1 || [feed numberOfRowsInSection:0]!=(NSInteger)[detailRows count]){
        [self renderMoments:[self currentMoments]];return;
    }
    NSMutableArray *changed=nil;
    for(NSUInteger i=0;i<[detailRows count];++i){
        NSDictionary *old=[detailRows objectAtIndex:i];
        NSString *action=field(old,@"action");
        NSDictionary *row=nil;
        if([action isEqual:@"momentShow"] && record([old objectForKey:@"source"])){
            row=[self modelForMoment:[old objectForKey:@"source"]];
        }else if([action isEqual:@"momentBody"]){
            NSMutableDictionary *copy=[NSMutableDictionary dictionaryWithDictionary:old];
            [copy setObject:[NSNumber numberWithFloat:[self momentBodyHeight:field(old,@"preview")]] forKey:@"momentHeight"];
            row=copy;
        }
        if(!row || row==old)continue;
        if(![[old objectForKey:@"momentHeight"] isEqual:[row objectForKey:@"momentHeight"]]){
            if(!changed)changed=[NSMutableArray array];
            [changed addObject:[NSIndexPath indexPathForRow:i inSection:0]];
        }
        [detailRows replaceObjectAtIndex:i withObject:row];
    }
    if([changed count])[feed reloadRowsAtIndexPaths:changed withRowAnimation:UITableViewRowAnimationNone];
}
#endif
- (CGFloat)momentBodyHeight:(NSString *)body {
    return MAX(50,22+[body sizeWithFont:[UIFont systemFontOfSize:16] constrainedToSize:CGSizeMake(274+[self detailContentExtra],1600) lineBreakMode:UILineBreakModeWordWrap].height);
}
- (void)renderMoments:(NSDictionary *)cache {
    if(!showingMoments || !detailNavigation) return;
#if OC_MODERN_SDK
    if(tabletLayout){
        [self layoutPadOverlay];
        [detailPage setTopStrip:nil];
    }
#endif
    NSArray *list=[cache objectForKey:@"moments"];
    if(![list isKindOfClass:[NSArray class]])list=nil;
    NSDictionary *selected=nil;
    if(displayedMoment){
        for(NSDictionary *item in list)
            if(record(item) && number([item objectForKey:@"id"])==number(displayedMoment)){selected=item;break;}
        if(!selected){
            if((detailPage.momentRoute==2 || detailPage.momentRoute==4) && detailNavigation.topViewController==detailPage){[self closeMoments];return;}
            [displayedMoment release];displayedMoment=nil;
        }
    }
    [detailPage directoryStyle:tabletLayout && !displayedMoment];
    detailPage.postSections=nil;
    detailPage.feedRevision=momentsRevision;
    detailPage.tableView.alwaysBounceVertical=YES;
    detailPage.tableView.tableHeaderView=nil;
    detailPage.tableView.tableFooterView=nil;
    detailPage.tableView.separatorStyle=displayedMoment?UITableViewCellSeparatorStyleNone:UITableViewCellSeparatorStyleSingleLine;
    if(tabletLayout)detailPage.tableView.separatorColor=[UIColor colorWithRed:.65 green:.69 blue:.74 alpha:1];
    NSString *caption=displayedMoment?OCT(@"动态详情",@"Post details"):OCT(@"朋友圈",@"Moments");
    if(![detailPage.title isEqual:caption] || detailPage.navigationItem.titleView.tag!=9770){
    detailPage.title=caption;
    NSString *origin=displayedMoment?OCT(@"朋友圈",@"Moments"):(momentsFromProfile?OCT(@"用户资料",@"Profile"):OCT(@"发现",@"Discover"));
    UIBarButtonItem *backItem=[[UIBarButtonItem alloc] initWithTitle:origin style:UIBarButtonItemStyleBordered target:self action:@selector(closeMoments)];
    if(!detailPage.returnAction)detailPage.navigationItem.leftBarButtonItem=backItem; [backItem release];
    [self syncPadReturn];
    BOOL canPublish=!displayedMoment && (!momentUser || number(momentUser)==uid);
    UIBarButtonItem *control=canPublish?[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCompose target:self action:@selector(openMomentComposer)]:[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refreshDetailPage)];
    detailPage.pageAction=control; [control release];
    UIButton *title=[UIButton buttonWithType:UIButtonTypeCustom];
    title.frame=CGRectMake(0,0,146,38);
    title.font=[UIFont boldSystemFontOfSize:17];
    [title setTitle:detailPage.title forState:UIControlStateNormal];
    [title setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [title setTitleColor:[UIColor lightGrayColor] forState:UIControlStateHighlighted];
    [title addTarget:self action:@selector(refreshMomentsFromTitle) forControlEvents:UIControlEventTouchUpInside];
    title.tag=9770;
    detailPage.navigationItem.titleView=title;
    }
    [detailRows removeAllObjects];
    if(networkUnavailable) ocNetworkTitle(detailPage.navigationItem,YES);
    if(displayedMoment){
        NSDictionary *author=record([selected objectForKey:@"author"]);
        NSString *body=readableEmoji(field(selected,@"body"));
        if(body){
            CGFloat height=[self momentBodyHeight:body];
            [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"momentBody",@"action",body,@"preview",[NSNumber numberWithFloat:height],@"momentHeight",nil]];
        }
        NSDictionary *mini=record([selected objectForKey:@"miniapp"]);
        NSString *appID=field(mini,@"app_id");
        if([appID length]) [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"momentMini",@"action",appID,@"app_id",field(mini,@"title") ?: field(mini,@"name") ?: appID,@"title",OCT(@"旧聊小程序",@"OldChat mini app"),@"preview",nil]];
        NSArray *media=momentPictures(selected);
        if([media count]) [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"momentGrid",@"action",media,@"thumbnails",nil]];
        NSNumber *authorID=[author objectForKey:@"user_id"] ?: [NSNumber numberWithInt:0];
        NSNumber *avatar=[NSNumber numberWithLongLong:mediaID(author,@"avatar_media_id",@"avatar_url")];
        [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            field(author,@"nickname") ?: field(author,@"username") ?: OCT(@"用户",@"User"),@"title",
            [self detailTimestamp:[selected objectForKey:@"created_at"]],@"preview",
            @"momentAuthor",@"action",authorID,@"id",avatar,@"avatar",
            likeField(selected,YES) ?: [NSNumber numberWithBool:NO],@"liked",
            likeField(selected,NO) ?: [NSNumber numberWithInt:0],@"likes",nil]];
        if(ownMoment(selected,uid)){
            int visibility=momentAudience([selected objectForKey:@"visibility"]);
            [self detailRow:OCT(@"谁可以看",@"Who can see this") value:visibility<0?OCT(@"选择范围",@"Choose audience"):[[self momentAudiences] objectAtIndex:visibility] action:@"momentAudience" identifier:displayedMoment];
            [self addDestructiveFooter:OCT(@"删除动态",@"Delete post") tag:3];
        }
        NSUInteger commentStart=[detailRows count];
        NSArray *comments=[selected objectForKey:@"comments"];
        if([comments isKindOfClass:[NSArray class]]) for(NSDictionary *comment in comments) {
            if(!record(comment))continue;
            NSDictionary *commenter=record([comment objectForKey:@"author"]) ?: record([comment objectForKey:@"user"]);
            [self detailRow:field(commenter,@"nickname") ?: field(commenter,@"display_name") ?: field(commenter,@"username") ?: OCT(@"评论",@"Comment")
                value:readableEmoji(field(comment,@"body") ?: field(comment,@"text") ?: field(comment,@"content")) action:number([commenter objectForKey:@"user_id"])>0?@"momentReply":nil identifier:[commenter objectForKey:@"user_id"]];
        }
        long long actual=[comments isKindOfClass:[NSArray class]]?[comments count]:0;
        long long total=MAX(actual,number([selected objectForKey:@"comment_count"]));
        if(total>actual)[self detailRow:[NSString stringWithFormat:OCT(@"已显示 %lld / %lld 条评论",@"Showing %lld of %lld comments"),actual,total] value:OCT(@"点右上角刷新核对",@"Refresh to check") action:nil identifier:nil];

        if([detailRows count]>commentStart)
            detailPage.postSections=[NSArray arrayWithObjects:[NSNumber numberWithInt:0],[NSNumber numberWithUnsignedInteger:commentStart],nil];
        [self restoreCommentBar];
    } else {
        [self hideFixedInput];
        momentComment.text=@"";
        NSNumber *owner=momentUser ?: [NSNumber numberWithLongLong:uid];
        NSDictionary *profile=[profiles objectForKey:[owner description]];
        if(!profile && number(owner)==uid) profile=[meProfile objectForKey:@"user"] ?: meProfile;
        [self profilePortrait:field(profile,@"nickname") ?: field(profile,@"username") ?: OCT(@"用户",@"User")
            subtitle:field(profile,@"bio") avatar:mediaID(profile,@"avatar_media_id",@"avatar_url")
            cover:mediaID(profile,@"cover_media_id",@"cover_url")];
        [self detailRow:@"" value:nil action:@"momentsDivider" identifier:nil];
        for(NSDictionary *item in list) {
            if(!record(item))continue;
            NSDictionary *author=record([item objectForKey:@"author"]);
            if(!momentUser && number([[self personOptions:[author objectForKey:@"user_id"]] objectForKey:@"hideMoments"])) continue;
            NSNumber *identifier=[item objectForKey:@"id"];
            if(number(identifier)<=0) continue;
            [detailRows addObject:[self modelForMoment:item]];
        }
        if(!cache)listPending(detailPage.tableView);
        else listHint(detailPage.tableView,[detailRows count]>2?nil:OCT(@"暂无动态",@"No posts"));
        if([[cache objectForKey:@"has_more"] boolValue] && [record([list lastObject]) objectForKey:@"id"])
            [self detailRow:OCT(@"更早动态",@"Earlier posts") value:nil action:@"momentsOlder" identifier:[record([list lastObject]) objectForKey:@"id"]];
    }
    [detailPage.tableView reloadData];
}
- (BOOL)selectMomentAction:(NSString *)action identifier:(NSNumber *)identifier {
    if([action isEqual:@"userMoments"]) [self openMomentsFor:identifier];
    else if([action isEqual:@"momentAudience"]){
        if(!showingMoments || busy || !displayedMoment || ![displayedMoment isEqual:identifier])return YES;
        NSDictionary *post=postWithID([self currentMoments],number(identifier));
        if(!ownMoment(post,uid))return YES;
        [momentComment resignFirstResponder];
        pendingAudienceID=number(identifier);
        NSArray *names=[self momentAudiences];
        UIActionSheet *sheet=[[UIActionSheet alloc] initWithTitle:OCT(@"谁可以看",@"Who can see this") delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") destructiveButtonTitle:nil otherButtonTitles:[names objectAtIndex:0],[names objectAtIndex:1],[names objectAtIndex:2],nil];
        sheet.tag=68;[self showDismissibleChatSheet:sheet];[sheet release];
    }
    else if([action isEqual:@"momentsOlder"]) [self fetchMomentsBefore:identifier];
    else if([action isEqual:@"momentShow"]) {
        if(transitioningPage || displayedMoment || detailNavigation.topViewController!=detailPage)return YES;
        NSDictionary *cache=[self currentMoments];
        BOOL found=NO;
        for(NSDictionary *post in [cache objectForKey:@"moments"])if(record(post) && number([post objectForKey:@"id"])==number(identifier)){found=YES;break;}
        if(!found){[self renderMoments:cache];return YES;}
        momentsFeedOffset=detailPage.tableView.contentOffset;
        [self prepareDetailChild:OCT(@"动态详情",@"Post details")];detailPage.momentRoute=2;detailPage.returnAction=@selector(closeMoments);
        displayedMoment=[identifier retain];
        feedInitial=feedToTop=feedRequested=NO;
        [self renderMoments:cache];
        [self pushDetailChild];
    }
    else return NO;
    return YES;
}
- (void)momentReceipt:(NSString *)method post:(NSDictionary *)post scope:(NSNumber *)key pageCount:(NSUInteger)count {
    // Only aggregate diagnostics. Never log identities, text, tokens or URLs.
    NSArray *comments=[post objectForKey:@"comments"];
    NSUInteger refCount=0;
    id publicRefs=[post objectForKey:@"media_urls"];
    if([publicRefs isKindOfClass:[NSArray class]])for(id ref in publicRefs)
        if([ref isKindOfClass:[NSString class]] && [ref hasPrefix:@"ocmedia://pub/"])refCount++;
    NSString *summary=[NSString stringWithFormat:@"%@ %@ scope=%@ received=%lu matched=%d photos=%lu public_refs=%lu likes=%lld comments=%lld rows=%lu",
        [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleVersion"],method,number(key)==0?@"friends":(number(key)==uid?@"self":@"author"),(unsigned long)count,post!=nil,
        (unsigned long)[momentPictures(post) count],(unsigned long)refCount,number(likeField(post,NO)),number([post objectForKey:@"comment_count"]),
        (unsigned long)([comments isKindOfClass:[NSArray class]]?[comments count]:0)];
    NSString *path=[[OCDataRoot() stringByAppendingPathComponent:@"tmp"] stringByAppendingPathComponent:@"moments-health.txt"];
    if([summary writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil])chmod([path fileSystemRepresentation],0600);
}
- (BOOL)handleMoments:(NSString *)method result:(NSDictionary *)result params:(NSDictionary *)params {
    BOOL page=[method isEqual:@"moments.feed"] || [method isEqual:@"moments.user"];
    BOOL liking=[method isEqual:@"moments.like"],commenting=[method isEqual:@"moments.comment"],creating=[method isEqual:@"moments.create"];
    NSNumber *scope=[NSNumber numberWithLongLong:number([params objectForKey:page?@"user_id":@"cache_scope"])];
    long long cursor=number([params objectForKey:@"before_id"]);
    BOOL single=page && number([params objectForKey:@"limit"])==1 && cursor>1;
    long long target=single?cursor-1:number([params objectForKey:@"moment_id"]);
    BOOL changingAudience=[method isEqual:@"moments.setVisibility"];
    if(changingAudience && !confirmMomentAudience(result,target,momentAudience([params objectForKey:@"visibility"]))){
        if(showingMoments && number(displayedMoment)==target)[self showMediaNotice:OCT(@"未确认可见范围，请刷新核对",@"Refresh to verify visibility")];
        return YES;
    }
    NSDictionary *fresh=page?momentPage(result):nil;
    if(fresh && !cursor){
        if(showingMoments && number(momentUser)==number(scope))feedInitial=NO;
    }
    NSArray *incoming=[fresh objectForKey:@"moments"];
    NSDictionary *created=creating?momentEntity(record([result objectForKey:@"moment"]) ?: result,NO):nil;
    NSDictionary *comment=commenting?momentEntity(record([result objectForKey:@"comment"]) ?: result,YES):nil;
    if(creating)target=number([created objectForKey:@"id"]);
    BOOL wrongComment=commenting && (!comment || !field(comment,@"body") || (number([comment objectForKey:@"moment_id"])>0 && number([comment objectForKey:@"moment_id"])!=target));
    if((page && !fresh) || (creating && !created) || wrongComment || (!page && target<=0)){
        if(showingMoments && number(momentUser)==number(scope)){
            if(page)listHint(detailPage.tableView,OCT(@"动态数据不可用，请刷新",@"Could not read posts. Refresh to check."));
            else [self notify:OCT(@"服务器未确认内容",@"Unconfirmed result") message:OCT(@"请先刷新动态核对，避免重复提交。",@"Refresh before retrying.")];
        }
        return YES;
    }
    if(single && !postWithID(fresh,target)){
        if(showingMoments && number(displayedMoment)==target)
            [self notify:OCT(@"未找到这条动态",@"Post not found") message:OCT(@"服务器没有返回该动态。原缓存已保留。",@"The server did not return this post. Cached data was kept.")];
        if(token)[self momentReceipt:method post:nil scope:scope pageCount:[incoming count]];
        return YES;
    }
    if(commenting && number(displayedMoment)==target && detailPage.replyUserID==number([params objectForKey:@"reply_to_user_id"]) &&
       [[momentComment.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] isEqual:field(params,@"body")]){
        momentComment.text=@"";[self cancelMomentReply];
    }
    NSMutableArray *scopes=[NSMutableArray arrayWithObject:scope];
    if(noticeSnapshot && target>0 && postWithID(noticeSnapshot,target))[scopes addObject:[NSNull null]];
    if(number(scope)>0)[scopes addObject:[NSNumber numberWithInt:0]];
    for(NSUInteger n=0;n<[scopes count];n++){
        BOOL isolated=[scopes objectAtIndex:n]==[NSNull null];
        NSNumber *key=isolated?nil:[scopes objectAtIndex:n];
        NSString *path=isolated?nil:[self detailPath:@"moments" identifier:key];
        BOOL visible=showingMoments && (isolated?(detailPage.momentRoute==4):(detailPage.momentRoute!=4 && number(momentUser)==number(key)));
        if([feedReadJob count] && [[feedReadJob objectAtIndex:1] isEqual:path]){[feedReadJob release];feedReadJob=nil;}
        NSDictionary *cache=isolated?noticeSnapshot:([momentSnapshotPath isEqual:path]?momentSnapshot:validFeed([NSDictionary dictionaryWithContentsOfFile:path]));
        NSDictionary *old=target?postWithID(cache,target):nil;
        if(!n && !number(scope)){
            NSDictionary *post=single?postWithID(fresh,target):old;
            long long author=creating?uid:number([record([post objectForKey:@"author"]) objectForKey:@"user_id"]);
            if(page && !single){
                for(NSDictionary *p in incoming)if(number([[p objectForKey:@"author"] objectForKey:@"user_id"])==uid){author=uid;break;}
            }
            if(author>0)[scopes addObject:[NSNumber numberWithLongLong:author]];
        }
        BOOL more=number([cache objectForKey:@"has_more"])!=0;
        NSMutableArray *items=[NSMutableArray arrayWithArray:[cache objectForKey:@"moments"] ?: [NSArray array]];
        if(page){
            if(single || n){
                NSDictionary *merged=mergeKnownPosts(cache,incoming);
                if(merged)[items setArray:[merged objectForKey:@"moments"]];
            }else if(!cursor){
                NSMutableArray *merged=[NSMutableArray arrayWithArray:incoming];
                long long last=number([[incoming lastObject] objectForKey:@"id"]);
                more=number([fresh objectForKey:@"has_more"])!=0;
                if(more && last>0)for(NSDictionary *p in items)if(number([p objectForKey:@"id"])<last)[merged addObject:p];
                [items setArray:merged];
            }else{
                NSMutableSet *seen=[NSMutableSet set];
                for(NSDictionary *p in items)[seen addObject:momentNumber([p objectForKey:@"id"])];
                for(NSDictionary *p in incoming)if(![seen containsObject:[p objectForKey:@"id"]])[items addObject:p];
                more=number([fresh objectForKey:@"has_more"])!=0;
            }
        }else if(creating){
            if(old)[items removeObjectIdenticalTo:old];
            [items insertObject:created atIndex:0];
        }else if(old){
            NSUInteger index=[items indexOfObjectIdenticalTo:old];
            if([method isEqual:@"moments.delete"])[items removeObjectAtIndex:index];
            else{
                NSMutableDictionary *updated=[NSMutableDictionary dictionaryWithDictionary:old];
                if(changingAudience){
                    if(!ownMoment(old,uid))continue;
                    [updated setObject:[params objectForKey:@"visibility"] forKey:@"visibility"];
                }else if(liking){
                    if(!applyLike(updated,result)){
                        if(visible && number(displayedMoment)==target)[self notify:OCT(@"请刷新核对点赞状态",@"Refresh to check like status") message:nil];
                        continue;
                    }
                }else if(commenting){
                    id rawComments=[old objectForKey:@"comments"];
                    NSMutableArray *comments=[NSMutableArray arrayWithArray:[rawComments isKindOfClass:[NSArray class]]?rawComments:[NSArray array]];
                    long long identifier=number([comment objectForKey:@"id"]);
                    BOOL exists=NO;
                    for(NSUInteger i=0;i<[comments count];i++){
                        NSDictionary *prev=record([comments objectAtIndex:i]);
                        if(number([prev objectForKey:@"id"] ?: [prev objectForKey:@"comment_id"])==identifier){
                            [comments replaceObjectAtIndex:i withObject:comment];exists=YES;break;
                        }
                    }
                    if(!exists)[comments addObject:comment];
                    long long total=number([old objectForKey:@"comment_count"])+(exists?0:1);
                    if([result objectForKey:@"comment_count"])total=number([result objectForKey:@"comment_count"]);
                    [updated setObject:[NSNumber numberWithLongLong:MAX(total,(long long)[comments count])] forKey:@"comment_count"];
                    [updated setObject:comments forKey:@"comments"];
                }
                [items replaceObjectAtIndex:index withObject:updated];
            }
        }
        if(page && !single && !cursor && [items count]>100){
            // Keep a bounded hot feed. Preserve the cursor so older posts remain reachable.
            [items removeObjectsInRange:NSMakeRange(100,[items count]-100)];more=YES;
        }
        NSDictionary *updated=[NSDictionary dictionaryWithObjectsAndKeys:items,@"moments",[NSNumber numberWithBool:more],@"has_more",nil];
        if(!n && token){
            NSDictionary *sample=target?postWithID(page?fresh:updated,target):nil;
            if(!target)for(NSDictionary *p in incoming)if(number([[p objectForKey:@"author"] objectForKey:@"user_id"])==uid){sample=p;break;}
            [self momentReceipt:method post:sample scope:scope pageCount:[incoming count]];
        }
        if([updated isEqual:cache] || (!cache && ![items count] && (!page || n || single)))continue;
        if(isolated){[noticeSnapshot release];noticeSnapshot=[updated retain];momentsRevision++;}
        else if(visible || [momentSnapshotPath isEqual:path])[self setFeedSnapshot:updated path:path];
        if(!isolated && !saveCache(updated,path) && visible)[self notify:OCT(@"本地缓存写入失败",@"Could not save cache") message:OCT(@"请刷新核对，勿重复提交。",@"Refresh to check. Do not resubmit.")];
        if(!visible)continue;
        if(liking && displayedMoment){
            if(number(displayedMoment)==target){
                [self updateLikeButton:postWithID(updated,target)];detailPage.feedRevision=momentsRevision;
            }
            continue;
        }
        if(displayedMoment && !postWithID(updated,number(displayedMoment)) && ![method isEqual:@"moments.delete"])continue;
        BOOL wasDetail=displayedMoment!=nil;
        CGPoint offset=detailPage.tableView.contentOffset;
        [self renderMoments:updated];
        if(wasDetail==(displayedMoment!=nil))[self restoreDetailOffset:offset];
        if(commenting && target==number(displayedMoment) && [detailRows count]){
            NSInteger sectionIndex=[detailPage.tableView numberOfSections]-1;
            NSInteger n=sectionIndex>=0?[detailPage.tableView numberOfRowsInSection:sectionIndex]:0;
            if(n>0)[detailPage.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:n-1 inSection:sectionIndex] atScrollPosition:UITableViewScrollPositionBottom animated:ocMotion];
        }
    }
    return YES;
}
- (void)saveCoinBalance:(id)balance {
    if(!balance || balance==[NSNull null] || ![balance respondsToSelector:@selector(longLongValue)]) return;
    id previous=[meProfile objectForKey:@"coin_balance"];
    long long value=number(balance);
    BOOL changed=!previous || number(previous)!=value;
    NSMutableDictionary *updated=[NSMutableDictionary dictionaryWithDictionary:meProfile ?: [NSDictionary dictionary]];
    [updated setObject:[NSNumber numberWithLongLong:value] forKey:@"coin_balance"];
    [meProfile release]; meProfile=[updated copy];
    saveCache(meProfile,[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"me-%lld.plist",uid]]);
    if(changed){
        if(!chat && section==3 && uiReady){
            [rows setArray:[self homeItems:3]];
            [table reloadData];
        }
#if OC_MODERN_SDK
        if(padList && padSection==3)[self updatePadList:[self homeItems:3]];
#endif
    }
}
- (void)syncMyProfileCache {
    if(!token || uid<=0 || !meProfile) return;
    NSDictionary *person=[meProfile objectForKey:@"user"];
    if([person isKindOfClass:[NSDictionary class]]) {
        NSString *key=[NSString stringWithFormat:@"%lld",uid];
        if(![[profiles objectForKey:key] isEqual:person])[self invalidateSenderPresentation];
        [profiles setObject:person forKey:key];
        saveCache(profiles,[self profilesPath]);
    }
    saveCache(meProfile,[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"me-%lld.plist",uid]]);
}
- (void)mergeUserFields:(NSDictionary *)result intoPerson:(NSMutableDictionary *)person {
    id userValue=[result objectForKey:@"user"];
    if([userValue isKindOfClass:[NSDictionary class]]) {
        for(NSString *key in userValue) {
            id value=[userValue objectForKey:key];
            if(!value || value==[NSNull null]) {
                if([key isEqual:@"title"] || [key isEqual:@"title_id"] || [key isEqual:@"title_color"]) [person removeObjectForKey:key];
            } else if([value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]]) {
                if(([key isEqual:@"title"] || [key isEqual:@"title_id"] || [key isEqual:@"title_color"]) && [value isKindOfClass:[NSString class]] && ![value length]) [person removeObjectForKey:key];
                else [person setObject:value forKey:key];
            }
        }
        return;
    }
    for(NSString *key in result) {
        if([key isEqual:@"coin_balance"] || [key isEqual:@"coins"] || [key isEqual:@"ok"] || [key isEqual:@"balance"] || [key isEqual:@"custom_price"] || [key isEqual:@"user"]) continue;
        id value=[result objectForKey:key];
        if(!value || value==[NSNull null]) {
            if([key isEqual:@"title"] || [key isEqual:@"title_id"] || [key isEqual:@"title_color"]) [person removeObjectForKey:key];
            continue;
        }
        if(![value isKindOfClass:[NSString class]] && ![value isKindOfClass:[NSNumber class]]) continue;
        if(([key isEqual:@"title"] || [key isEqual:@"title_id"] || [key isEqual:@"title_color"]) && [value isKindOfClass:[NSString class]] && ![value length]) [person removeObjectForKey:key];
        else [person setObject:value forKey:key];
    }
    id userTitle=[result objectForKey:@"user_title"];
    if([userTitle isKindOfClass:[NSString class]]) {
        if([userTitle length]) [person setObject:userTitle forKey:@"title"];
        else [person removeObjectForKey:@"title"];
    }
}
- (void)mergeMeProfileWithResult:(NSDictionary *)result {
    if(![result isKindOfClass:[NSDictionary class]]) return;
    NSMutableDictionary *profile=[NSMutableDictionary dictionaryWithDictionary:meProfile ?: [NSDictionary dictionary]];
    NSMutableDictionary *person=[NSMutableDictionary dictionaryWithDictionary:[profile objectForKey:@"user"] ?: [NSDictionary dictionary]];
    [self mergeUserFields:result intoPerson:person];
    for(NSString *flag in [NSArray arrayWithObjects:@"auto_accept_group_invite",@"show_checkin_streak",nil]){
        id value=[record([result objectForKey:@"user"]) objectForKey:flag] ?: [result objectForKey:flag];
        if(plainValue(value)){[person setObject:value forKey:flag];[profile setObject:value forKey:flag];}
    }
    id balance=[result objectForKey:@"coin_balance"] ?: [result objectForKey:@"coins"] ?: [result objectForKey:@"balance"];
    if(balance && [balance respondsToSelector:@selector(longLongValue)]) [profile setObject:[NSNumber numberWithLongLong:number(balance)] forKey:@"coin_balance"];
    [profile setObject:person forKey:@"user"];
    [meProfile release]; meProfile=[profile copy];
    [self syncMyProfileCache];
}
- (BOOL)handleExtraResponse:(NSString *)method result:(NSDictionary *)result params:(NSDictionary *)params {
    if([method isEqual:@"local.avatar"] || [method isEqual:@"local.cover"]){
        [self finishService:@"users.updateProfile" result:result params:[NSDictionary dictionary]];return YES;
    }
    if([method isEqual:@"users.updateProfile"]){
        [self finishService:method result:result params:params];return YES;
    }
    if([method isEqual:@"me.scratch.status"]) {
        if(scratchPending)return YES;
        NSDictionary *st=record([result objectForKey:@"status"]) ?: result;
        scratchLeft=availableTickets(st);
        id balance=[st objectForKey:@"coin_balance"] ?: [st objectForKey:@"coins"] ?:
            [st objectForKey:@"balance"] ?: [result objectForKey:@"coin_balance"] ?:
            [result objectForKey:@"coins"] ?: [result objectForKey:@"balance"];
        if(balance && [balance respondsToSelector:@selector(longLongValue)]) [self saveCoinBalance:balance];
        NSString *today=[self scratchRewardFromStatus:st];
        if(!today) today=[self scratchRewardFromStatus:result];
        if(scratchLeft==0 && today){ [self finishService:@"me.scratch.play" result:pair(@"total_reward",today) params:nil];return YES;}
        if([detailPage.title isEqual:OCT(@"旧币",@"Coins")]) [self renderWallet];
        return YES;
    }
    if([method isEqual:@"me.scratch.play"]) {
        scratchLeft=0; newFoil=NO;
        NSMutableDictionary *ticket=[NSMutableDictionary dictionaryWithDictionary:result];
        NSString *prize=firstText(result,@"total_reward reward amount coin_reward");
        if(prize) [ticket setObject:prize forKey:@"total_reward"];
        if(![ticket objectForKey:@"coin_balance"] && [ticket objectForKey:@"balance"]) [ticket setObject:[ticket objectForKey:@"balance"] forKey:@"coin_balance"];
        if(![ticket objectForKey:@"coin_balance"] && [ticket objectForKey:@"coins"]) [ticket setObject:[ticket objectForKey:@"coins"] forKey:@"coin_balance"];
        [self finishService:method result:ticket params:nil]; return YES;
    }
    if([method isEqual:@"me.checkin"]) {
        saveCache([NSDictionary dictionaryWithObject:[NSDate date] forKey:@"date"],[self checkinPath]);
        [self saveCoinBalance:[result objectForKey:@"coin_balance"] ?:
            [result objectForKey:@"coins"] ?: [result objectForKey:@"balance"]];
        if([detailPage.title isEqual:OCT(@"旧币",@"Coins")]) [self renderWallet];
        [self notify:number([result objectForKey:@"already_checked"])?OCT(@"今天已签到",@"Already checked in"):OCT(@"签到成功",@"Checked in")
            message:[NSString stringWithFormat:OCT(@"旧币奖励 %lld",@"Reward: %lld coins"),number([result objectForKey:@"coin_reward"])]];
        return YES;
    }
    if([method isEqual:@"titles.catalog"]) {
        if(![result isKindOfClass:[NSDictionary class]]) {
            titlePriceValid=NO; titleCustomPrice=0;
            if(showingTitleCatalog) [self renderTitleCatalog];
            else if([detailPage.title isEqual:OCT(@"旧币",@"Coins")]) [self renderWallet];
            return YES;
        }
        BOOL recognized=[result objectForKey:@"owned"] || [result objectForKey:@"catalog"] || [result objectForKey:@"titles"] || [result objectForKey:@"items"];
        if(recognized) {
            [titleItems release]; titleItems=[[NSMutableArray alloc] initWithArray:[self titleEntriesFromCatalogResult:result]];
            id price=[result objectForKey:@"custom_price"] ?: [result objectForKey:@"customPrice"];
            BOOL priceValid=price && [price respondsToSelector:@selector(longLongValue)];
            long long parsed=priceValid?number(price):0;
            titleCustomPrice=parsed;
            titlePriceValid=(priceValid && parsed>0);
            titleCatalogLoaded=YES; titleLoadFailed=NO;
            [self saveTitleCatalogCache];
        }else{
            // A malformed catalog response cannot confirm any cached quote.
            titlePriceValid=NO; titleCustomPrice=0;
        }
        id balance=[result objectForKey:@"coin_balance"] ?: [result objectForKey:@"coins"];
        if(balance && [balance respondsToSelector:@selector(longLongValue)]) [self saveCoinBalance:balance];
        if(showingTitleCatalog) [self renderTitleCatalog];
        else if([detailPage.title isEqual:OCT(@"旧币",@"Coins")]) [self renderWallet];
        return YES;
    }
    if([method isEqual:@"titles.equip"]) {
        NSString *wanted=titleIDString([params objectForKey:@"title_id"]);
        BOOL clear=![wanted length];
        NSDictionary *chosen=nil;
        for(NSDictionary *entry in titleItems) if([titleIDString([entry objectForKey:@"title_id"]) isEqual:wanted]) { chosen=entry; break; }
        NSMutableDictionary *profile=[NSMutableDictionary dictionaryWithDictionary:meProfile ?: [NSDictionary dictionary]];
        NSMutableDictionary *person=[NSMutableDictionary dictionaryWithDictionary:[profile objectForKey:@"user"] ?: [NSDictionary dictionary]];
        [self mergeUserFields:result intoPerson:person];
        if(clear) {
            [person removeObjectForKey:@"title"]; [person removeObjectForKey:@"title_id"]; [person removeObjectForKey:@"title_color"];
        } else if(chosen) {
            if(!field(person,@"title")) [person setObject:field(chosen,@"title") ?: @"" forKey:@"title"];
            if(!field(person,@"title_id")) [person setObject:wanted forKey:@"title_id"];
            if(!field(person,@"title_color")) [person setObject:field(chosen,@"color") ?: @"" forKey:@"title_color"];
        }
        id balance=[result objectForKey:@"coin_balance"] ?: [result objectForKey:@"coins"];
        if(balance && [balance respondsToSelector:@selector(longLongValue)]) [profile setObject:[NSNumber numberWithLongLong:number(balance)] forKey:@"coin_balance"];
        [profile setObject:person forKey:@"user"];
        [meProfile release]; meProfile=[profile copy];
        if(titleItems) {
            for(NSUInteger i=0;i<[titleItems count];i++) {
                NSDictionary *old=[titleItems objectAtIndex:i];
                NSMutableDictionary *updated=[NSMutableDictionary dictionaryWithDictionary:old];
                BOOL equipped=!clear && [titleIDString([old objectForKey:@"title_id"]) isEqual:wanted];
                [updated setObject:[NSNumber numberWithBool:equipped] forKey:@"equipped"];
                [titleItems replaceObjectAtIndex:i withObject:updated];
            }
            [self saveTitleCatalogCache];
        }
        [self syncMyProfileCache];
        if(showingTitleCatalog) [self renderTitleCatalog];
        else if([detailPage.title isEqual:OCT(@"旧币",@"Coins")]) [self renderWallet];
        return YES;
    }
    if([method isEqual:@"titles.unlock"]) {
        id balance=[result objectForKey:@"coin_balance"] ?: [result objectForKey:@"coins"];
        if(balance && [balance respondsToSelector:@selector(longLongValue)]) [self saveCoinBalance:balance];
        NSString *unlocked=titleIDString([params objectForKey:@"title_id"]);
        if([unlocked length] && titleItems) {
            for(NSUInteger i=0;i<[titleItems count];i++) {
                NSDictionary *old=[titleItems objectAtIndex:i];
                if(![titleIDString([old objectForKey:@"title_id"]) isEqual:unlocked]) continue;
                NSMutableDictionary *updated=[NSMutableDictionary dictionaryWithDictionary:old];
                [updated setObject:[NSNumber numberWithBool:YES] forKey:@"owned"];
                [titleItems replaceObjectAtIndex:i withObject:updated];
            }
            [self saveTitleCatalogCache];
        }
        if(showingTitleCatalog) [self renderTitleCatalog];
        if(!busy) { startingAutomaticRequest=YES; [self request:@"titles.catalog" params:[NSDictionary dictionary]]; startingAutomaticRequest=NO; }
        return YES;
    }
    if([method isEqual:@"titles.createCustom"]) {
        [self mergeMeProfileWithResult:result];
        if(showingTitleCatalog) [self renderTitleCatalog];
        if(!busy) { startingAutomaticRequest=YES; [self request:@"titles.catalog" params:[NSDictionary dictionary]]; startingAutomaticRequest=NO; }
        return YES;
    }
    if([method isEqual:@"redpacket.detail"] || [method isEqual:@"redpacket.claim"]){
        BOOL opened=[method isEqual:@"redpacket.claim"];
        if(opened)[self saveCoinBalance:[result objectForKey:@"balance"] ?: [result objectForKey:@"coin_balance"]];
        if(![claimPacketID isEqual:[params objectForKey:@"packet_id"]] || !detailNavigation)return YES;
        if(opened){
            NSString *amount=plainValue([result objectForKey:@"amount"]);
            ((UILabel *)[detailPage.tableView.tableHeaderView viewWithTag:9810]).text=amount?[NSString stringWithFormat:OCT(@"我领到了 %@ 旧币",@"You received %@ coins"),amount]:OCT(@"已领取",@"Claimed");
            [self readPacket];
        }else [self renderPacket:record([result objectForKey:@"packet"]) ?: result];
        return YES;
    }
    if([method isEqual:@"redpacket.send"]) [self saveCoinBalance:[result objectForKey:@"coin_balance"] ?: [result objectForKey:@"balance"]];

    if([method isEqual:@"local.groupReport"]) {
        [self rememberReport:params result:result];
        [self closeMomentComposer]; [self notify:OCT(@"举报已提交",@"Report submitted") message:nil]; return YES;
    }
    if([method isEqual:@"local.momentPhoto"] || [method isEqual:@"moments.create"]) {
        if(!momentEntity(record([result objectForKey:@"moment"]) ?: result,NO))return YES;
        [self closeMomentComposer];
        return [self handleMoments:@"moments.create" result:result params:params];
    }
    if([method hasPrefix:@"moments."]) return [self handleMoments:method result:result params:params];
    if([method isEqual:@"users.profile"] && [params objectForKey:@"q"]) {
        NSDictionary *person=record([result objectForKey:@"user"]);
        NSNumber *who=[person objectForKey:@"user_id"] ?: [person objectForKey:@"uid"];
        if(!detailNavigation || number(who)<=0) { [self notify:OCT(@"未找到该用户",@"User not found") message:nil]; return YES; }
        [self pushRequestResult];
        [detailUser release]; detailUser=[who retain];
        [self handleDetailResponse:method result:result params:[NSDictionary dictionaryWithObject:who forKey:@"user_id"]];
        return YES;
    }
    if([method isEqual:@"messages.search"]) {
        id people=[result objectForKey:@"users"];
        if([people isKindOfClass:[NSArray class]]) { [self rememberPeople:people]; saveCache(profiles,[self profilesPath]); }
        if(!showingSearch || !searchParams) return YES;
        for(NSString *k in searchParams) if(![k isEqual:@"before_seq"] && ![[params objectForKey:k] isEqual:[searchParams objectForKey:k]])return YES;
        if(number(searchCursor)!=number([params objectForKey:@"before_seq"]))return YES;
        NSArray *page=[result objectForKey:@"messages"] ?: [result objectForKey:@"items"] ?: [result objectForKey:@"results"];
        if(![page isKindOfClass:[NSArray class]]) page=[NSArray array];
        NSUInteger previousCount=[searchMatches count];
        BOOL firstRemote=!remoteSearchStarted;
        NSMutableSet *seen=[NSMutableSet set];
        for(NSDictionary *row in searchMatches) if([row objectForKey:@"seq"]) [seen addObject:[row objectForKey:@"seq"]];
        long long earliest=LLONG_MAX;
        for(id row in page) {
            if(![row isKindOfClass:[NSDictionary class]]) continue;
            id seq=[row objectForKey:@"seq"]; long long n=number(seq);
            if(n<=0) continue;
            earliest=MIN(earliest,n);
            if(![removedIDs containsObject:sidNumber(seq)] && ![seen containsObject:seq] && [self matchesFilter:params row:row]) { [searchMatches addObject:row]; [seen addObject:seq]; }
        }
        [searchMatches sortUsingDescriptors:[NSArray arrayWithObject:[[[NSSortDescriptor alloc] initWithKey:@"seq" ascending:NO] autorelease]]];
        id more=[result objectForKey:@"has_more"] ?: [result objectForKey:@"has_more_before"];
        remoteSearchMore=earliest!=LLONG_MAX && (!searchCursor || earliest<number(searchCursor)) && (more?number(more)!=0:[page count]>=20);
        if(earliest!=LLONG_MAX) { [searchCursor release]; searchCursor=[[NSNumber alloc] initWithLongLong:earliest]; }
        remoteSearchStarted=YES; searchLoading=NO;
        if((!firstRemote || previousCount>=20) && [searchMatches count]>previousCount) searchVisibleCount+=20;
        [self renderSearch:searchMatches remote:YES];
        if(firstRemote && remoteSearchMore && previousCount>=20 && [searchMatches count]==previousCount)
            [self performSelector:@selector(fetchMoreSearchResults) withObject:nil afterDelay:.18];
        return YES;
    }
    if([method isEqual:@"local.deleteMessages"]){
        if(![chat isEqual:[params objectForKey:@"chat_id"]])return YES;
        NSArray *accepted=[result objectForKey:@"accepted"];
        if(!removedIDs)removedIDs=[[NSMutableSet alloc] init];
        for(id seq in accepted)[removedIDs addObject:sidNumber(seq)];
        if(selectedMessages)[self endMessageSelection];
        [heldMessage release];heldMessage=nil;
        if(replySequence && [removedIDs containsObject:sidNumber(replySequence)])[self clearComposerReply];
        long long last=MAX(liveTop,number([activeDialog objectForKey:@"top_seq"]));
        if(last>0 && [removedIDs containsObject:sidNumber([NSNumber numberWithLongLong:last])]){
            [self setHiddenPreview:[NSNumber numberWithLongLong:last] forChat:chat];
        }
        NSArray *masked=[self maskDeletedRows:rows];
        if(masked!=rows){[rows setArray:masked];stampReady=0;}
        [self discardPresentationForSequences:accepted];
        [self reloadTable];if(followLatest)[self scrollToLatest];
        if(padList)[padList reloadData];
        return YES;
    }
    if([method isEqual:@"local.reportMessages"]) {
        [self rememberReport:params result:result];
        [self endMessageSelection];
        [self notify:OCT(@"举报已提交",@"Report submitted") message:nil];return YES;
    }
    if([method isEqual:@"report.submit"]) {
        [self rememberReport:params result:result];
        [self notify:OCT(@"举报已提交",@"Report submitted") message:nil]; return YES;
    }
    if([method isEqual:@"local.clearHistory"]) {
        ocClearTextMeasures();
        [self discardRowGeometryForChat:number([params objectForKey:@"chat_id"])];
        [measureBackup removeObjectForKey:[NSNumber numberWithLongLong:number([params objectForKey:@"chat_id"])]];
        if(layoutChat==number([params objectForKey:@"chat_id"]))[measureCache removeAllObjects];
        [self setHiddenPreview:nil forChat:[params objectForKey:@"chat_id"]];
        if([chat isEqual:[params objectForKey:@"chat_id"]]){
            [removedIDs removeAllObjects];if(replySequence)[self clearComposerReply];
        }
        BOOL discarded=[self discardPendingFor:[params objectForKey:@"chat_id"]];
        NSNumber *cid=[params objectForKey:@"chat_id"];
        NSString *old=[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"history-%lld-%@.plist",uid,cid]];
        unlink([old fileSystemRepresentation]);
        if([chat isEqual:cid]) {
            ++historyReadEpoch;
            openingReadPending=fillingOpening=loadingOlder=NO;
            openingFillAttempted=YES;
            readingHistory=NO;
            historyLoaded=NO;
            stampReady=0;
            [rows removeAllObjects];
            [measureCache removeAllObjects]; [forwardPreviewCache removeAllObjects];
            table.tableHeaderView=nil;
            [self reloadTable];
        }
        [self notify:discarded?OCT(@"已清除本机聊天缓存",@"Local history cleared"):OCT(@"记录已清除，但未发消息仍保留",@"History cleared. Unsent messages remain.") message:nil];
        return YES;
    }
    BOOL membershipEnded=[method isEqual:@"chats.dissolve"] || [method isEqual:@"chats.leave"];
    if([method isEqual:@"local.clearDialog"] || membershipEnded) {
        ocClearTextMeasures();
        [self discardRowGeometryForChat:number([params objectForKey:@"chat_id"])];
        [measureBackup removeObjectForKey:[NSNumber numberWithLongLong:number([params objectForKey:@"chat_id"])]];
        if(layoutChat==number([params objectForKey:@"chat_id"]))[measureCache removeAllObjects];
        [self discardPendingFor:[params objectForKey:@"chat_id"]];
        NSNumber *cid=[params objectForKey:@"chat_id"];
        NSString *path=[self detailPath:@"dialog" identifier:cid];
        NSMutableDictionary *state=[NSMutableDictionary dictionaryWithDictionary:[NSDictionary dictionaryWithContentsOfFile:path] ?: [NSDictionary dictionary]];
        [state setObject:[params objectForKey:@"top_seq"] ?: [NSNumber numberWithLongLong:LLONG_MAX] forKey:@"hiddenThrough"];
        [state removeObjectForKey:@"pinned"];
        [state removeObjectForKey:@"localHiddenPreview"];
        if(!saveCache(state,path)) { [self notify:OCT(@"无法保存会话状态",@"Cannot save chat settings") message:nil]; return YES; }
        [dialogPreferences setObject:state forKey:[cid description]];groupDirectoryDirty=YES;
        if(membershipEnded) {
            NSString *groupPath=[self detailPath:@"group" identifier:cid];
            NSMutableDictionary *info=[NSMutableDictionary dictionaryWithDictionary:[NSDictionary dictionaryWithContentsOfFile:groupPath] ?: [NSDictionary dictionary]];
            [info removeObjectForKey:@"my_member"];
            [info removeObjectForKey:@"my_role"];
            if([method isEqual:@"chats.dissolve"]) [info setObject:[NSNumber numberWithBool:YES] forKey:@"dissolved"];
            saveCache(info,groupPath);
            if([detailGroup isEqual:cid]) [self dismissDetailAnimated:NO];
            if([chat isEqual:cid]) [self back];
        } else {
            NSString *old=[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"history-%lld-%@.plist",uid,cid]];
            unlink([old fileSystemRepresentation]);
        }
        [self updateVisibleDialogs];
        return YES;
    }
    if([method isEqual:@"chats.invite"]) {
        [self backFromDestinations]; [self notify:OCT(@"邀请已发送",@"Invitation sent") message:nil]; return YES;
    }
    if([method isEqual:@"chats.updateGroup"] || [method isEqual:@"chats.transferOwner"]){
        NSNumber *cid=[params objectForKey:@"chat_id"];
        NSString *path=[self detailPath:@"group" identifier:cid];
        NSMutableDictionary *info=[NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
        NSMutableDictionary *group=[NSMutableDictionary dictionaryWithDictionary:record([info objectForKey:@"chat"]) ?: [NSDictionary dictionary]];
        NSMutableDictionary *ext=[NSMutableDictionary dictionaryWithDictionary:record([group objectForKey:@"ext"]) ?: [NSDictionary dictionary]];
        BOOL isTransfer=[method isEqual:@"chats.transferOwner"];
        if(isTransfer){
            [info setObject:[NSNumber numberWithInt:0] forKey:@"my_role"];
            [info removeObjectForKey:@"my_member"];
            [ext setObject:[params objectForKey:@"new_owner_id"] forKey:@"owner_id"];
        }else{
            for(NSString *key in params) if(![key isEqual:@"chat_id"]){
                [ext setObject:[params objectForKey:key] forKey:key];[group setObject:[params objectForKey:key] forKey:key];
            }
            if([params objectForKey:@"title"]){
                NSMutableArray *savedDialogs=[NSMutableArray arrayWithArray:[self cachedDialogs]];
                for(int j=0;j<[savedDialogs count];j++){
                    NSDictionary *row=[savedDialogs objectAtIndex:j];if(![[row objectForKey:@"chat_id"] isEqual:cid])continue;
                    NSMutableDictionary *d=[NSMutableDictionary dictionaryWithDictionary:row];
                    [d setObject:[params objectForKey:@"title"] forKey:@"title"];NSMutableDictionary *ext=[NSMutableDictionary dictionaryWithDictionary:record([d objectForKey:@"ext"]) ?: [NSDictionary dictionary]];
                    [ext setObject:[params objectForKey:@"title"] forKey:@"title"];[d setObject:ext forKey:@"ext"];
                    [savedDialogs replaceObjectAtIndex:j withObject:d];if(saveCache(savedDialogs,[self dialogsPath]))[self useDialogSnapshot:savedDialogs];

                    break;
                }
                if([chat isEqual:cid]){
                    NSMutableDictionary *d=[NSMutableDictionary dictionaryWithDictionary:activeDialog ?: [NSDictionary dictionary]];
                    [d setObject:[params objectForKey:@"title"] forKey:@"title"];[d setObject:ext forKey:@"ext"];
                    [activeDialog release];activeDialog=[d copy];[self refreshDialogTitles];
                }
                groupDirectoryDirty=YES;
            }
        }
        [group setObject:ext forKey:@"ext"];[info setObject:group forKey:@"chat"];saveCache(info,path);
        if(!isTransfer){
            if([detailGroup isEqual:cid] && [detailPage.title isEqual:OCT(@"群资料",@"Group info")])[self renderDetail];
            return YES;
        }
    }
    if(([method isEqual:@"chats.updateMember"] && [params objectForKey:@"role"]) || [method isEqual:@"chats.kick"] || [method isEqual:@"chats.transferOwner"] || [method isEqual:@"chats.banMember"]){
        NSNumber *cid=[params objectForKey:@"chat_id"];
        BOOL isTransfer=[method isEqual:@"chats.transferOwner"];
        NSString *path=[self detailPath:@"members" identifier:cid];
        NSMutableDictionary *page=[NSMutableDictionary dictionaryWithContentsOfFile:path];
        if(page){
            NSMutableDictionary *members=[NSMutableDictionary dictionaryWithDictionary:[page objectForKey:@"members"] ?: [NSDictionary dictionary]];
            NSString *key=[[params objectForKey:isTransfer?@"new_owner_id":@"user_id"] description];
            if([method isEqual:@"chats.kick"])[members removeObjectForKey:key];
            else if((isTransfer || [params objectForKey:@"role"]) && [members objectForKey:key]){
                NSMutableDictionary *person=[NSMutableDictionary dictionaryWithDictionary:[members objectForKey:key]];
                [person setObject:isTransfer?[NSNumber numberWithInt:2]:[params objectForKey:@"role"] forKey:@"role"];[members setObject:person forKey:key];
            }
            [page setObject:members forKey:@"members"];saveCache(page,path);
        }
        if([memberPageGroup isEqual:cid]){[memberPage release];memberPage=nil;memberRowsVersion=-1;}
        if([detailGroup isEqual:cid]){
            if(isTransfer){[self backToGroupDetail];[self refreshDetail];}
            else if([detailPage.title isEqual:OCT(@"群成员",@"Members")]){[self renderMemberList:page];[self requestMembersAfter:number([page objectForKey:@"version"]) limit:devicePolicy.read.memberPage];}
        }
        return YES;
    }
    if([method isEqual:@"chats.updateMember"]) {
        NSString *path=[self detailPath:@"group" identifier:[params objectForKey:@"chat_id"]];
        NSMutableDictionary *info=[NSMutableDictionary dictionaryWithDictionary:[NSDictionary dictionaryWithContentsOfFile:path] ?: [NSDictionary dictionary]];
        NSMutableDictionary *me=[NSMutableDictionary dictionaryWithDictionary:[info objectForKey:@"my_member"] ?: [NSDictionary dictionary]];
        [me setObject:[params objectForKey:@"group_nick"] forKey:@"group_nick"];
        [info setObject:me forKey:@"my_member"];
        if(![info objectForKey:@"chat"] && activeDialog) [info setObject:activeDialog forKey:@"chat"];
        saveCache(info,path); [self renderDetail]; return YES;
    }
    if([method isEqual:@"chats.preview"]) {
        NSNumber *identifier=[params objectForKey:@"chat_id"];
        NSString *path=[self detailPath:@"group" identifier:identifier];
        NSMutableDictionary *info=[NSMutableDictionary dictionaryWithDictionary:[NSDictionary dictionaryWithContentsOfFile:path] ?: [NSDictionary dictionary]];
        NSMutableDictionary *group=[NSMutableDictionary dictionaryWithDictionary:result];
        if(!field(group,@"title")) [group setObject:groupName(group) ?: OCT(@"群聊",@"Groups") forKey:@"title"];
        [info setObject:group forKey:@"chat"];
        if(number([result objectForKey:@"is_member"])) {
            if(!record([info objectForKey:@"my_member"])) [info setObject:[NSDictionary dictionary] forKey:@"my_member"];
        } else { [info removeObjectForKey:@"my_member"]; [info removeObjectForKey:@"my_role"]; }
        [info setObject:[NSNumber numberWithBool:[[result objectForKey:@"join_pending"] boolValue]] forKey:@"join_pending"];
        saveCache(info,path);
        if([detailGroup isEqual:identifier] && detailNavigation.topViewController==detailPage) [self renderDetail];
        return YES;
    }
    if([method isEqual:@"chats.join"] || [method isEqual:@"chats.createGroup"]) {
        NSDictionary *group=[result objectForKey:@"chat"];
        NSNumber *identifier=[group objectForKey:@"chat_id"] ?: [result objectForKey:@"chat_id"] ?: [params objectForKey:@"chat_id"];
        BOOL pending=[field(result,@"status") isEqual:@"pending"];
        if(number(identifier)<=0) { [self notify:OCT(@"服务器未返回群号",@"Missing group ID") message:nil]; return YES; }
        NSString *path=[self detailPath:@"group" identifier:identifier];
        NSMutableDictionary *info=[NSMutableDictionary dictionaryWithDictionary:[NSDictionary dictionaryWithContentsOfFile:path] ?: [NSDictionary dictionary]];
        if([method isEqual:@"chats.createGroup"]){
            NSMutableDictionary *created=[NSMutableDictionary dictionaryWithDictionary:record(group) ?: [NSDictionary dictionary]];
            [created setObject:identifier forKey:@"chat_id"];[created setObject:[NSNumber numberWithInt:2] forKey:@"type"];
            NSString *name=groupName(created) ?: field(params,@"title");
            if(name)[created setObject:name forKey:@"title"];
            group=created;
        }
        if(group) [info setObject:group forKey:@"chat"];
        if(pending) [info setObject:[NSNumber numberWithBool:YES] forKey:@"join_pending"];
        else {
            [info removeObjectForKey:@"join_pending"];
            [info removeObjectForKey:@"dissolved"];
            [info setObject:[result objectForKey:@"member"] ?: [NSDictionary dictionary] forKey:@"my_member"];
            if([method isEqual:@"chats.createGroup"]) [info setObject:[NSNumber numberWithInt:2] forKey:@"my_role"];
            NSDictionary *previous=[self dialogPreference:identifier];
            if(number([previous objectForKey:@"hiddenThrough"])==LLONG_MAX) {
                NSMutableDictionary *settings=[NSMutableDictionary dictionaryWithDictionary:previous];
                [settings removeObjectForKey:@"hiddenThrough"];groupDirectoryDirty=YES;
                if(saveCache(settings,[self detailPath:@"dialog" identifier:identifier])) [dialogPreferences setObject:settings forKey:[identifier description]];
            }
        }
        saveCache(info,path);
        if(detailNavigation) {
            if([method isEqual:@"chats.createGroup"])[self pushRequestResult];
            [detailGroup release]; detailGroup=[identifier retain]; [self renderDetail];
        }
        return YES;
    }
    if([method isEqual:@"friends.delete"]) {
        NSNumber *identifier=[params objectForKey:@"friend_user_id"];
        NSDictionary *entry=[self contactForUser:identifier];
        if(entry) [contactRows removeObjectIdenticalTo:entry];
        [self invalidateContactOrder];[self refreshDialogTitles];
        NSString *path=[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"page-%lld-1.plist",uid]];
        saveCache(contactRows,path);
        saveCache([NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"is_friend"],[self detailPath:@"user" identifier:identifier]);
        if(section==1 && !chat) [self filterContacts:queryField];
        [self renderDetail]; return YES;
    }
    if([method isEqual:@"messages.delete"]) {
        if(!number([result objectForKey:@"ok"])){
            [self notify:OCT(@"未能撤回消息",@"Could not recall message") message:field(result,@"error")];return YES;
        }
        if([chat isEqual:[params objectForKey:@"chat_id"]])[self markRecalledSequences:[NSArray arrayWithObject:[params objectForKey:@"seq"]]];
        if(field(result,@"local_error"))[self setStatus:field(result,@"local_error")];
        return YES;
    }
    if([method isEqual:@"messages.send"] && [[params objectForKey:@"local_profile_share"] boolValue]) {
        if([[params objectForKey:@"chat_id"] isEqual:chat] && [[result objectForKey:@"message"] isKindOfClass:[NSDictionary class]]) {
            [self mergeVisibleMessage:plistValue([result objectForKey:@"message"])];
            [self reloadTable];
        }
        [profileShareCard release]; profileShareCard=nil;
        if(number([params objectForKey:@"type"])==8){
            if(miniShareSource)[self backFromDestinations];
            [self notify:OCT(@"小程序已分享",@"Mini app shared") message:nil];
        } else { [self backFromDestinations]; [self notify:OCT(@"名片已分享",@"Card shared") message:nil]; }
        return YES;
    }
    if([method isEqual:@"messages.send"] && [[params objectForKey:@"local_forward"] boolValue]) {
        if([[params objectForKey:@"chat_id"] isEqual:chat] && [[result objectForKey:@"message"] isKindOfClass:[NSDictionary class]]) {
            [self mergeVisibleMessage:plistValue([result objectForKey:@"message"])];
            [self reloadTable];
            if(followLatest)[self scrollToLatest];
        }
        [self endMessageSelection]; [self closeDetail]; [self notify:OCT(@"消息已转发",@"Forwarded") message:nil]; return YES;
    }
    if([method isEqual:@"messages.send"]) {
        [self clearComposerReply];
    }
    return NO;
}
- (void)notify:(NSString *)title message:(NSString *)message {
    if((ocOffline(message) || ocOffline(title)) && (token || detailNavigation)) {
        [self networkChanged:YES];
        ocNetworkTitle(detailNavigation.topViewController.navigationItem,YES);
        [self setStatus:pageTitle];
        return;
    }
    title=ocReason(title); message=ocReason(message);
    NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
    if(informationAlert.visible || (now-lastAlertTime<5 && [informationAlert.title isEqual:title] &&
        (informationAlert.message==message || [informationAlert.message isEqual:message]))) return;
    [informationAlert release];
    informationAlert=[[UIAlertView alloc] initWithTitle:title message:message delegate:nil cancelButtonTitle:OCT(@"好",@"OK") otherButtonTitles:nil];
    lastAlertTime=now;
    [informationAlert show];
}
- (void)openForm:(NSString *)method title:(NSString *)title hint:(NSString *)hint parameters:(NSDictionary *)parameters {
    if(remarkField) return;
    formFromOutside=detailNavigation==nil;
    if(formFromOutside){[self presentDetailAnimated:NO];}
    NSMutableDictionary *options=[NSMutableDictionary dictionaryWithDictionary:parameters ?: [NSDictionary dictionary]];
    [options setObject:title forKey:@"title"];
    [options setObject:hint ?: @"" forKey:@"placeholder"];
    formOperation=[method copy];
    formParams=[options copy];
    [self editRemark];
    if(formFromOutside)[self commitConversationTransition];
}
- (void)submitForm:(NSString *)textValue {
    NSString *value=[textValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *method=[[formOperation retain] autorelease];
    NSMutableDictionary *params=[NSMutableDictionary dictionaryWithDictionary:formParams];
    [params removeObjectForKey:@"title"]; [params removeObjectForKey:@"placeholder"]; [params removeObjectForKey:@"initial"];
    if(![value length]){ [self notify:OCT(@"请输入内容",@"Enter text") message:nil];return; }
    if([method isEqual:@"chats.join"]) [params setObject:value forKey:@"reason"];
    else if([method isEqual:@"titles.createCustom"]) {
        [params setObject:value forKey:@"name"];
        [params setObject:value forKey:@"text"];
        NSArray *colors=titleColorValues();
        NSInteger index=formColorControl?formColorControl.selectedSegmentIndex:0;
        if(index<0 || index>=(NSInteger)[colors count]) index=0;
        [params setObject:[colors objectAtIndex:index] forKey:@"color"];
    }
    else if([method isEqual:@"local.reportMessages"]){
        if(reportGeneration!=historyGeneration || ![OCReportCandidates(rows,selectedMessages,uid,number(chat)) containsObject:params]){
            [self notify:OCT(@"消息已变化",@"Selection changed") message:OCT(@"请返回重新选择消息",@"Go back and select the messages again.")];return;
        }
        [remarkField resignFirstResponder];
        [self request:method params:OCReportRequest(params,value)];return;
    }
    else if([method isEqual:@"report.submit"]) {
        [params setObject:@"other" forKey:@"category"];
        [params setObject:value forKey:@"reason"];
    } else return;
    [remarkField resignFirstResponder];
    [self request:method params:params];
}
- (NSString *)recentPath {return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"recent-search-%lld.plist",uid]];}
- (void)rememberTerm:(NSString *)query {
    if(![query length] || [query length]>100 || ([recentTerms count] && [query isEqual:[recentTerms objectAtIndex:0]]))return;
    NSMutableArray *terms=[NSMutableArray arrayWithArray:recentTerms ?: [NSArray array]];
    [terms removeObject:query];[terms insertObject:query atIndex:0];
    while([terms count]>8)[terms removeLastObject];
    [recentTerms release];recentTerms=[terms copy];saveCache(recentTerms,[self recentPath]);
}
- (void)clearRecent {
    [recentTerms release];recentTerms=nil;unlink([[self recentPath] fileSystemRepresentation]);
    [self renderSearch:nil remote:NO];
}
- (void)clearSearchCategory {searchLoading=NO;[self quickFilter:0];}
- (void)pickCategory:(UIButton *)control {
    if(!showingSearch || transitioningPage || searchLoading || searchParent || detailNavigation.topViewController!=detailPage)return;
    [self quickFilter:control.tag-9600];
}
- (void)layoutSearchHome:(UIView *)head width:(CGFloat)width {
    if(!head)return;
    if(width<320)width=320;
    BOOL wide=tabletLayout && width>480;
    head.frame=CGRectMake(0,0,width,head.frame.size.height);
    UILabel *recent=(UILabel *)[head viewWithTag:9630];
    recent.frame=CGRectMake(15,5,210,29);
    CGFloat top=39;
    UIScrollView *terms=(UIScrollView *)[head viewWithTag:9632];
    if(terms){
        UIButton *clear=(UIButton *)[head viewWithTag:9631];
        clear.frame=CGRectMake(width-15-60,4,60,30);
        terms.frame=CGRectMake(10,39,width-20,40);
        CGFloat x=2, maxWidth=wide?280:154;
        for(UIView *view in terms.subviews){
            if(![view isKindOfClass:[UIButton class]])continue;
            UIButton *b=(UIButton *)view;
            NSString *title=[b titleForState:UIControlStateNormal];
            CGFloat w=MIN(maxWidth,MAX(54,26+ceil([title sizeWithFont:[UIFont boldSystemFontOfSize:14]].width)));
            b.frame=CGRectMake(x,0,w,34);
            x+=w+7;
        }
        terms.contentSize=CGSizeMake(x,38);
        top+=45;
    }else{
        UILabel *empty=(UILabel *)[head viewWithTag:9633];
        empty.frame=CGRectMake(15,34,width-30,25);
        top+=28;
    }
    UILabel *hint=(UILabel *)[head viewWithTag:9634];
    hint.frame=CGRectMake(15,top,width-30,23);
    top+=29;
    for(int i=0;i<6;i++){
        UIButton *b=(UIButton *)[head viewWithTag:9601+i];
        CGRect r;
        if(wide){
            CGFloat gap=8;
            CGFloat cell=floor((width-22-5*gap)/6);
            r=CGRectMake(11+i*(cell+gap),top,cell,71);
        }else{
            r=CGRectMake(11+101*(i%3),top+78*(i/3),96,71);
        }
        b.frame=r;
        UIView *icon=[b viewWithTag:9635];
        icon.frame=CGRectMake(floor((r.size.width-30)/2),7,30,30);
        UILabel *caption=(UILabel *)[b viewWithTag:9636];
        caption.frame=CGRectMake(1,40,r.size.width-2,23);
    }
    head.frame=CGRectMake(0,0,width,wide?top+78+14:top+160);
}
- (void)layoutSearchHomeInHost:(UIView *)host {
    if(![host.subviews count])return;
    [self layoutSearchHome:[host.subviews objectAtIndex:0] width:host.bounds.size.width];
}
- (UIView *)searchHome {
    UIView *head=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,264)] autorelease];
    UILabel *recent=label(CGRectMake(15,5,210,29),14);recent.font=[UIFont boldSystemFontOfSize:14];
    recent.tag=9630;
    recent.text=OCT(@"最近搜索",@"Recent searches");recent.textColor=[UIColor darkGrayColor];[head addSubview:recent];
    if([recentTerms count]){
        UIButton *clear=button(CGRectMake(246,4,60,30),OCT(@"清空",@"Clear"),self,@selector(clearRecent));
        clear.tag=9631;[head addSubview:clear];
        UIScrollView *terms=[[[UIScrollView alloc] initWithFrame:CGRectMake(10,39,300,40)] autorelease];
        terms.tag=9632;terms.showsHorizontalScrollIndicator=NO;
        for(NSString *term in recentTerms){
            if(![term isKindOfClass:[NSString class]])continue;
            UIButton *b=button(CGRectMake(0,0,54,34),term,self,@selector(repeatTerm:));b.font=[UIFont boldSystemFontOfSize:14];
            [terms addSubview:b];
        }
        [head addSubview:terms];
    } else {
        UILabel *empty=label(CGRectMake(15,34,284,25),13);empty.tag=9633;empty.textColor=[UIColor grayColor];empty.text=OCT(@"暂无搜索记录",@"No recent searches");[head addSubview:empty];
    }
    UILabel *hint=label(CGRectMake(15,39,290,23),14);hint.tag=9634;hint.text=OCT(@"按指定内容快速查找",@"Quick search");hint.font=recent.font;hint.textColor=recent.textColor;[head addSubview:hint];
    NSArray *names=[self quickKinds];
    for(int i=0;i<6;i++){
        UIButton *b=button(CGRectMake(11+101*(i%3),0,96,71),nil,self,@selector(pickCategory:));
        b.tag=9601+i;
        UIImageView *icon=[[[UIImageView alloc] initWithImage:quickGlyph(i+1)] autorelease];icon.tag=9635;icon.frame=CGRectMake(33,7,30,30);[b addSubview:icon];
        UILabel *caption=label(CGRectMake(1,40,94,23),13);caption.tag=9636;caption.textColor=[UIColor colorWithRed:.17 green:.29 blue:.47 alpha:1];
        caption.textAlignment=UITextAlignmentCenter;caption.text=[names objectAtIndex:i+1];[b addSubview:caption];
        if(i==0 && !detailGroup){b.enabled=NO;b.alpha=.43;}
        [head addSubview:b];
    }
    CGFloat initial=tabletLayout?MAX(320,[self detailWidth]):320;
    [self layoutSearchHome:head width:initial];
#if OC_MODERN_SDK
    if(tabletLayout){
        OCAdaptiveHost *host=[[[OCAdaptiveHost alloc] initWithFrame:CGRectMake(0,0,initial,head.frame.size.height) content:head target:self action:@selector(layoutSearchHomeInHost:)] autorelease];
        return host;
    }
#endif
    return head;
}
- (void)repeatTerm:(UIButton *)sender {
    messageSearchInput.text=[sender titleForState:UIControlStateNormal];[self startMessageSearch];
}
- (void)openMessageSearch {
    if(!chat || !detailNavigation || showingSearch) return;
    [self leavePositionedDetail];
    [self prepareDetailChild:OCT(@"聊天搜索",@"Search chat")];detailPage.returnAction=@selector(closeSearchResults);
    showingSearch=YES;
    detailPage.title=OCT(@"聊天搜索",@"Search chat");
    UIBarButtonItem *refresh=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(startMessageSearch)];
    detailPage.pageAction=refresh; [refresh release];

    [recentTerms release]; recentTerms=[[NSArray arrayWithContentsOfFile:[self recentPath]] retain];
    detailPage.tableView.contentOffset=CGPointZero;
    if(!messageSearchBar) {
        messageSearchBar=[searchStrip(&messageSearchInput,OCT(@"查找聊天记录",@"Search history"),self,@selector(startMessageSearch)) retain];
        [messageSearchInput retain];messageSearchInput.delegate=self;
    }
    messageSearchInput.returnKeyType=UIReturnKeySearch;
    [self renderSearch:nil remote:NO];detailPage.tableView.contentOffset=CGPointZero;
    [self pushDetailChild];
}
- (void)startMessageSearch {
    if(!chat || !showingSearch || !detailNavigation || searchLoading || (searchKind==1 && !searchSender)) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fetchMoreSearchResults) object:nil];
    NSString *query=[messageSearchInput.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [messageSearchInput resignFirstResponder];
    [searchParams release];
    NSMutableDictionary *p=[NSMutableDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",query ?: @"",@"keyword",[NSNumber numberWithInt:0],@"before_seq",[NSNumber numberWithInt:20],@"limit",nil];
    if(searchSender) [p setObject:searchSender forKey:@"sender_id"];
    if(searchKind==2 || searchKind==5) [p setObject:[NSArray arrayWithObjects:[NSNumber numberWithInt:searchKind==2?2:7],[NSNumber numberWithInt:searchKind==2?9:8],nil] forKey:@"types"];
    if(searchKind==4)[p setObject:[NSNumber numberWithBool:YES] forKey:@"link_only"];
    if(searchDays){
        NSCalendar *cal=[NSCalendar currentCalendar];
        NSDate *today=[cal dateFromComponents:[cal components:NSYearCalendarUnit|NSMonthCalendarUnit|NSDayCalendarUnit fromDate:[NSDate date]]];
        NSDateComponents *offset=[[[NSDateComponents alloc] init] autorelease];[offset setDay:1-searchDays];
        NSDate *day=[cal dateByAddingComponents:offset toDate:today options:0];
        [offset setDay:1];NSDate *next=[cal dateByAddingComponents:offset toDate:today options:0];
        [p setObject:[NSNumber numberWithLongLong:(long long)[day timeIntervalSince1970]*1000] forKey:@"from_ms"];
        [p setObject:[NSNumber numberWithLongLong:(long long)[next timeIntervalSince1970]*1000-1] forKey:@"to_ms"];
    }
    if([query length])[self rememberTerm:query];
    searchParams=[p copy];
    [detailPage.tableView setContentOffset:CGPointZero animated:NO];
    [searchMatches release]; searchMatches=[[NSMutableArray alloc] init];
    [searchCursor release]; searchCursor=nil;
    searchLoading=YES; remoteSearchStarted=NO; remoteSearchMore=YES; searchVisibleCount=20;
    [self renderSearch:searchMatches remote:NO];
    NSArray *args=[NSArray arrayWithObjects:searchParams,[self historyDBPath],[NSNumber numberWithUnsignedInteger:historyGeneration],nil];
    [NSThread detachNewThreadSelector:@selector(searchCachedMessages:) toTarget:self withObject:args];
}
- (BOOL)matchesFilter:(NSDictionary *)params row:(NSDictionary *)row {
    if(number([row objectForKey:@"deleted"]) || number([row objectForKey:@"local_removed"]))return NO;
    id sender=[params objectForKey:@"sender_id"];
    if(sender && number(sender)!=number(messageSender(row)))return NO;
    NSArray *types=[params objectForKey:@"types"];
    if(types){
        if(isRecalled(row))return NO;
        long long type=number([row objectForKey:@"type"]);
        if(type==4 && videoMessage(row))type=9;
        if(![types containsObject:[NSNumber numberWithLongLong:type]])return NO;
    }
    if([params objectForKey:@"from_ms"]) {
        long long t=number([row objectForKey:@"created_at"] ?: [row objectForKey:@"timestamp"]);
        if(t<100000000000LL)t*=1000;
        if(t<number([params objectForKey:@"from_ms"]) || t>number([params objectForKey:@"to_ms"]))return NO;
    }
    if([params objectForKey:@"link_only"]) {
        NSString *linkBody=[field(row,@"body") lowercaseString];
        if(![linkBody length] || ([linkBody rangeOfString:@"https://"].location==NSNotFound && [linkBody rangeOfString:@"http://"].location==NSNotFound && [linkBody rangeOfString:@"www."].location==NSNotFound))return NO;
    }
    return YES;
}
- (void)searchCachedMessages:(NSArray *)args {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSDictionary *params=[args objectAtIndex:0];
    NSString *query=[params objectForKey:@"keyword"];
    long long cid=number([params objectForKey:@"chat_id"]), cursor=0;
    HistoryStore *store=[[HistoryStore alloc] initWithPath:[args objectAtIndex:1] error:NULL];
    NSMutableArray *matches=[NSMutableArray array];
    for(NSUInteger page=0;page<20 && [matches count]<20;page++) {
        NSAutoreleasePool *batch=[[NSAutoreleasePool alloc] init];
        NSArray *items=[store messagesBefore:cursor chat:cid limit:100 error:NULL];
        for(NSDictionary *row in [items reverseObjectEnumerator]) {
            if([self matchesFilter:params row:row] && (![query length] || [bodyText(row) rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound)) [matches addObject:row];
            if([matches count]>=20) break;
        }
        long long next=LLONG_MAX;
        for(NSDictionary *row in items) {
            long long seq=number([row objectForKey:@"seq"]);
            if(seq>0 && seq<next) next=seq;
        }
        BOOL stop=[items count]<100 || next==LLONG_MAX || next==cursor;
        cursor=next; [batch drain];
        if(stop) break;
    }
    [store release];
    [self performSelectorOnMainThread:@selector(cachedSearchReady:) withObject:[NSArray arrayWithObjects:params,matches,[args objectAtIndex:2],nil] waitUntilDone:YES];
    [pool drain];
}
- (void)cachedSearchReady:(NSArray *)packet {
    if(!detailNavigation || !showingSearch || historyGeneration!=number([packet objectAtIndex:2]) || searchParams!=[packet objectAtIndex:0]) return;
    [searchMatches setArray:[packet objectAtIndex:1]];
    searchLoading=NO;
    [self renderSearch:searchMatches remote:NO];
    if([searchMatches count]<20) [self fetchMoreSearchResults];
}
- (NSString *)detailTimestamp:(id)value {
    long long stamp=number(value);
    if(stamp<=0) return OCT(@"时间未知",@"Unknown date");
    if(stamp>100000000000LL) stamp/=1000;
    if(stamp>UINT32_MAX) return OCT(@"时间未知",@"Unknown date");
    NSTimeInterval seconds=(uint32_t)stamp;
    static NSDateFormatter *formatter;
    if(!formatter) { formatter=[[NSDateFormatter alloc] init]; [formatter setDateFormat:@"yyyy-MM-dd HH:mm"]; }
    return [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:seconds]];
}
- (void)closeSearchResults {
    if(transitioningPage || !showingSearch || (!nativeReturning && detailNavigation.topViewController!=detailPage))return;
    [messageSearchInput resignFirstResponder];
    [memberSearch resignFirstResponder];
    [searchParams release]; searchParams=nil;
    [self resetSearchFilter];
    showingSearch=NO; searchLoading=NO;
    [self popDetailChild];
}
- (void)fetchMoreSearchResults {
    if(!showingSearch || !searchParams || searchLoading) return;
    if([searchMatches count]>searchVisibleCount) {
        searchVisibleCount+=20;
        [self renderSearch:searchMatches remote:remoteSearchStarted];
        return;
    }
    if(!remoteSearchMore) return;
    if(busy) {
        [self performSelector:@selector(fetchMoreSearchResults) withObject:nil afterDelay:.25];
        return;
    }
    NSMutableDictionary *params=[NSMutableDictionary dictionaryWithDictionary:searchParams];
    if(searchCursor) [params setObject:searchCursor forKey:@"before_seq"];
    searchLoading=YES;
    [self renderSearch:searchMatches remote:remoteSearchStarted];
    [self request:@"messages.search" params:params];
}
- (void)renderSearch:(NSArray *)results remote:(BOOL)remote {
    if(!detailNavigation || !showingSearch)return;
    [detailRows removeAllObjects];
    detailPage.tableView.tableHeaderView=nil;
    detailPage.tableView.tableFooterView=nil;
    detailPage.tableView.separatorStyle=UITableViewCellSeparatorStyleSingleLine;
    if(!searchParams && !searchKind)[detailPage setTopStrip:messageSearchBar];
    if(searchParams || searchKind){
        NSString *caption=senderCaption ?: [[self quickKinds] objectAtIndex:searchKind];
        if(searchDays)caption=searchDays==1?OCT(@"今天",@"Today"):[NSString stringWithFormat:OCT(@"近 %ld 天",@"Last %ld days"),(long)searchDays];
        UIView *strip=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,82)] autorelease];
        strip.backgroundColor=[UIColor colorWithWhite:.87 alpha:1];
        [detailPage setTopStrip:nil];messageSearchBar.frame=CGRectMake(0,0,320,44);[strip addSubview:messageSearchBar];
        UIImageView *glyph=[[[UIImageView alloc] initWithImage:quickGlyph(searchKind)] autorelease];
        glyph.frame=CGRectMake(10,49,24,24);[strip addSubview:glyph];
        UILabel *hint=label(CGRectMake(43,45,218,31),15);hint.text=caption;hint.font=[UIFont boldSystemFontOfSize:15];[strip addSubview:hint];
        hint.autoresizingMask=UIViewAutoresizingFlexibleWidth;
        UIButton *clear=button(CGRectMake(269,45,43,31),@"×",self,@selector(clearSearchCategory));
        clear.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;[strip addSubview:clear];
        [detailPage setTopStrip:strip];
    } else detailPage.tableView.tableHeaderView=[self searchHome];
    NSUInteger shown=0;
    for(NSDictionary *row in results) {
        if(shown>=searchVisibleCount) break;
        NSNumber *seq=[row objectForKey:@"seq"];
        if(number(seq)<=0) continue;
        if(searchKind==2){
            if(shown%3==0){
                NSArray *batch=[results subarrayWithRange:NSMakeRange(shown,MIN((NSUInteger)3,MIN([results count],searchVisibleCount)-shown))];
                [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"mediaResults",@"action",batch,@"batch",nil]];
            }
            shown++;continue;
        }
        id senderID=messageSender(row);
        NSString *key=[senderID description];
        id embedded=[row objectForKey:@"sender"], cached=key?[profiles objectForKey:key]:nil;
        NSString *sender=field(row,@"sender_name") ?: field(embedded,@"nickname") ?: field(embedded,@"username") ?: (key?[memberNames objectForKey:key]:nil) ?: field(cached,@"nickname") ?: field(cached,@"username");
        if(!sender) sender=number(senderID)==uid?OCT(@"我",@"Me"):(number(senderID)>0?[NSString stringWithFormat:OCT(@"用户 %@",@"User %@"),senderID]:OCT(@"未知发件人",@"Unknown sender"));
        NSString *date=[self detailTimestamp:[row objectForKey:@"created_at"] ?: [row objectForKey:@"timestamp"]];
        long long media=mediaID(cached,@"avatar_media_id",@"avatar_url");
        if(media<=0) media=mediaID(embedded,@"avatar_media_id",@"avatar_url");
        [self appendChoice:[NSString stringWithFormat:@"%@ · %@",sender,date] detail:readableEmoji(bodyText(row)) action:@"jumpSearch" identifier:seq avatar:[NSNumber numberWithLongLong:media]];
        shown++;
    }
    BOOL hasMore=searchParams && (remoteSearchMore || [results count]>shown);
    NSString *note=shown && searchKind==2?[NSString stringWithFormat:OCT(@"已显示 %lu 个%@",@"Showing %lu%@"),(unsigned long)shown,hasMore?OCT(@"，底部可以加载更多",@" · More below"):@""]:nil;
    if(!searchLoading && !shown && searchParams)note=searchSender?OCT(@"该成员暂无符合条件的发言记录",@"No matching messages from this member"):OCT(@"未找到匹配消息",@"No matching messages");
    if(searchLoading && !shown)listPending(detailPage.tableView);else listHint(detailPage.tableView,note);
    if(!searchLoading && hasMore)[self detailRow:OCT(@"加载更多",@"Load more") value:nil action:@"remoteSearch" identifier:nil];
    [detailPage.tableView reloadData];
}
- (void)startMessageSelection {
    if(selectedMessages || !chat) return;
    NSDictionary *current=messageAtSequence(rows,number([heldMessage objectForKey:@"seq"]));
    if(!current || !OCSelectionID(current,number(chat)) || [self hiddenChatMessage:current])return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(chatLongPress) object:nil];
    chatTouchIdentity=nil;chatTouchList=nil;
    selectedMessages=[[NSMutableSet alloc] initWithCapacity:20];
    OCToggleMessage(selectedMessages,current,number(chat),NO);
    [self hideAttachmentMenu];
    [self dismissComposerKeyboard];
    if(!selectionBar) {
        selectionBar=[[UIToolbar alloc] initWithFrame:composer.bounds];
        selectionBar.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        UIBarButtonItem *cancel=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(selectionAction:)] autorelease];
        // A fixed, non-interactive standard label keeps the toolbar's item
        // array and button widths stable as the count changes on OS 2.
        selectionCountLabel=label(CGRectMake(0,0,69,28),12);
        selectionCountLabel.textAlignment=UITextAlignmentCenter;
        selectionCountLabel.adjustsFontSizeToFitWidth=YES;
        selectionCountLabel.textColor=[UIColor whiteColor];
        selectionCountLabel.userInteractionEnabled=NO;
        UIBarButtonItem *countItem=[[[UIBarButtonItem alloc] initWithCustomView:selectionCountLabel] autorelease];
        selectionReportItem=[[[UIBarButtonItem alloc] initWithTitle:OCT(@"举报",@"Report") style:UIBarButtonItemStyleBordered target:self action:@selector(selectionAction:)] autorelease];
        selectionDeleteItem=[[[UIBarButtonItem alloc] initWithTitle:OCT(@"删除",@"Delete") style:UIBarButtonItemStyleBordered target:self action:@selector(selectionAction:)] autorelease];
        selectionForwardItem=[[[UIBarButtonItem alloc] initWithTitle:OCT(@"转发",@"Forward") style:UIBarButtonItemStyleBordered target:self action:@selector(selectionAction:)] autorelease];
        cancel.tag=1; selectionReportItem.tag=2; selectionDeleteItem.tag=3; selectionForwardItem.tag=4;
        UIBarButtonItem *space=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL] autorelease];
        selectionBar.items=[NSArray arrayWithObjects:cancel,countItem,space,selectionReportItem,selectionDeleteItem,selectionForwardItem,nil];
        [composer addSubview:selectionBar];
    }
    selectionBar.hidden=NO;
    [self refreshSelectionMarks];
}
- (void)markRecalledSequences:(NSArray *)sequences {
    if(!chat || ![sequences count]) return;
    NSMutableSet *ids=[NSMutableSet set];
    for(id seq in sequences)[ids addObject:sidNumber(seq)];
    if(replySequence && [ids containsObject:sidNumber(replySequence)])[self clearComposerReply];
    for(NSUInteger i=0;i<[rows count];i++) {
        NSDictionary *row=[rows objectAtIndex:i];
        NSNumber *seq=sidNumber([row objectForKey:@"seq"]);
        if(![ids containsObject:seq] || [removedIDs containsObject:seq])continue;
        [rows replaceObjectAtIndex:i withObject:recallMarker(row,seq,uid)];
        if(i<stampReady)stampReady=0;
    }
    [self discardPresentationForSequences:sequences];
    [self reloadTable];
}
- (void)updateSelectionControls {
    NSUInteger count=[selectedMessages count];
    selectionCountLabel.text=[NSString stringWithFormat:OCT(@"已选 %lu 条",@"%lu selected"),(unsigned long)count];
    BOOL enabled=count>0;
    if(selectionReportItem.enabled!=enabled)selectionReportItem.enabled=enabled;
    if(selectionDeleteItem.enabled!=enabled)selectionDeleteItem.enabled=enabled;
    if(selectionForwardItem.enabled!=enabled)selectionForwardItem.enabled=enabled;
}
- (void)refreshSelectionMarks {
    if(selectedMessages)[self updateSelectionControls];
    for(NSIndexPath *index in [table indexPathsForVisibleRows]) {
        if(index.row>=[rows count]) continue;
        UITableViewCell *cell=[table cellForRowAtIndexPath:index];
        [self bindSelectionMark:cell row:[rows objectAtIndex:index.row]];
    }
}
- (void)bindSelectionMark:(UITableViewCell *)cell row:(NSDictionary *)row {
    UIView *container=[cell.contentView viewWithTag:101];
    id seq=[row objectForKey:@"seq"];
    if(selectedMessages && number(seq)>0 && [selectedMessages containsObject:sidNumber(seq)] && !isRecalled(row)){
        UIColor *wanted=[UIColor colorWithRed:.58 green:.73 blue:.90 alpha:.72];
        if(container.backgroundColor!=wanted && ![container.backgroundColor isEqual:wanted])container.backgroundColor=wanted;
    } else [self updateQuoteHighlightForCell:cell sequence:number(seq)];
}
- (void)toggleSelectedAtIndex:(NSIndexPath *)index {
    if(!index || index.section!=0 || (NSUInteger)index.row>=[rows count] || !selectedMessages)return;
    NSDictionary *row=[rows objectAtIndex:index.row];
    if(!OCToggleMessage(selectedMessages,row,number(chat),[self hiddenChatMessage:row]))return;
    [self updateSelectionControls];
    UITableViewCell *cell=[table cellForRowAtIndexPath:index];
    if(cell)[self bindSelectionMark:cell row:row];
}
- (void)resetReportPicker {
    [reportChoices release];reportChoices=nil;reportOffset=0;
}
- (NSString *)reportSenderName:(NSDictionary *)choice {
    NSNumber *sender=[choice objectForKey:@"sender"];
    NSDictionary *row=messageAtSequence(rows,number([choice objectForKey:@"target_id"]));
    return [self nameForNoticeUser:sender] ?: field(row,@"sender_name") ?: field([row objectForKey:@"sender"],@"nickname") ?: [NSString stringWithFormat:@"UID %@",sender];
}
- (void)reportChoice:(NSDictionary *)choice {
    if(!selectedMessages || reportGeneration!=historyGeneration || number(chat)!=number([choice objectForKey:@"chat_id"]))return;
    NSString *title=[NSString stringWithFormat:OCT(@"举报 %@",@"Report %@"),[self reportSenderName:choice]];
    [self openForm:@"local.reportMessages" title:title hint:OCT(@"说明举报原因",@"Reason for report") parameters:choice];
}
- (void)chooseReportSenderFrom:(NSUInteger)start {
    reportOffset=start;
    UIActionSheet *sheet=[[UIActionSheet alloc] initWithTitle:OCT(@"选择要举报的发言人",@"Choose the sender to report") delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
    NSUInteger end=MIN(start+4,[reportChoices count]);
    for(NSUInteger i=start;i<end;i++){
        NSString *name=clipLabel([self reportSenderName:[reportChoices objectAtIndex:i]],18);
        [sheet addButtonWithTitle:[NSString stringWithFormat:OCT(@"举报 %@",@"Report %@"),name]];
    }
    if(end<[reportChoices count])[sheet addButtonWithTitle:OCT(@"更多发言人…",@"More senders…")];
    sheet.cancelButtonIndex=[sheet addButtonWithTitle:OCT(@"取消",@"Cancel")];
    sheet.tag=776;[self showDismissibleChatSheet:sheet];[sheet release];
}
- (void)endMessageSelection {
    [self resetReportPicker];
    [selectedMessages release]; selectedMessages=nil;
    selectionBar.hidden=YES;
    if(chat){
        [self refreshSelectionMarks];
        if(!leavingChat && !transitioningPage)[self scheduleBubbleSnapshotWarm];
    }
}
- (void)confirmLocalRemoval {
    if(deletionQueued)return;
    UIAlertView *alert=[[UIAlertView alloc] initWithTitle:OCT(@"删除消息",@"Delete messages")
        message:OCT(@"仅从本机删除，其他人仍可看到。",@"Delete from this device only. Others can still see the messages.")
        delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:OCT(@"删除",@"Delete"),nil];
    alert.tag=24;[alert show];[alert release];
}
- (void)selectionAction:(UIBarButtonItem *)sender {
    if(sender.tag==1) { [self endMessageSelection]; return; }
    if((busy && sender.tag!=3) || ![selectedMessages count]) return;
    if(sender.tag==2) {
        [self resetReportPicker];
        reportChoices=[OCReportCandidates(rows,selectedMessages,uid,number(chat)) copy];
        reportGeneration=historyGeneration;
        if(![reportChoices count]){
            [self resetReportPicker];
            [self notify:OCT(@"举报消息",@"Report messages") message:OCT(@"请至少选择一条他人发送的消息作为举报的目标。",@"Select at least one message sent by someone else to report.")];
        }else if([reportChoices count]==1){
            [self reportChoice:[reportChoices objectAtIndex:0]];[self resetReportPicker];
        }else [self chooseReportSenderFrom:0];
    } else if(sender.tag==3) {
        [self confirmLocalRemoval];
    } else {
        NSMutableArray *selection=[NSMutableArray array];
        for(NSDictionary *row in rows) if([selectedMessages containsObject:sidNumber([row objectForKey:@"seq"])] && !isRecalled(row) && number([row objectForKey:@"type"])!=5 && number([row objectForKey:@"type"])!=6) [selection addObject:row];
        if(![selection count]) { [self notify:OCT(@"没有可转发的消息",@"Nothing to forward") message:nil]; return; }
        [self showDestinations:@"forwardText"];
        [forwardBundleRows release]; forwardBundleRows=[selection copy];
    }
}
// Only presentation fields cross the transcript boundary. Never replay a live action here.
static NSString *recordText(NSString *value){
    if(!value)return nil;
    if([value hasPrefix:@"[[OC_FWD_V1]]"])return OCT(@"[聊天记录]",@"[Chat history]");
    if(![value hasPrefix:@"{"])return value;
    cJSON *obj=cJSON_Parse([value UTF8String]);
    NSString *text=jsonLabel(obj,"text") ?: jsonLabel(obj,"body") ?: jsonLabel(obj,"title") ?: jsonLabel(obj,"filename") ?: jsonLabel(obj,"name") ?: jsonLabel(obj,"content");
    if(cJSON_IsObject(cJSON_GetObjectItemCaseSensitive(obj,"card")))text=OCT(@"[名片]",@"[Card]");
    if(cJSON_IsObject(cJSON_GetObjectItemCaseSensitive(obj,"miniapp")))text=OCT(@"[小程序]",@"[Mini app]");
    BOOL valid=cJSON_IsObject(obj);cJSON_Delete(obj);
    return valid?(text ?: OCT(@"[消息]",@"[Message]")):value;
}
static NSDictionary *transcriptPart(NSString *raw,NSString *kind,cJSON *object){
    NSString *message=[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    cJSON *parsed=(!object && [message hasPrefix:@"{"])?cJSON_Parse([message UTF8String]):NULL;
    cJSON *root=object ?: parsed,*card=cJSON_GetObjectItemCaseSensitive(root,"card"),*mini=cJSON_GetObjectItemCaseSensitive(root,"miniapp");
    cJSON *q=cJSON_GetObjectItemCaseSensitive(root,"quote");
    NSString *art=nil,*name=nil,*caption=nil;
    if(cJSON_IsObject(card) || [kind isEqual:@"7"] || [kind isEqual:@"card"]){
        if(!card)card=root;
        BOOL group=[jsonLabel(card,"kind") isEqual:@"group"] || [jsonLabel(card,"kind") isEqual:@"group_invite"] || jsonInteger(card,"chat_id")>0;
        art=group?@"Group":@"Person";caption=group?OCT(@"群聊名片",@"Group card"):OCT(@"用户名片",@"Contact card");
        name=jsonLabel(card,"name") ?: jsonLabel(card,"nickname") ?: jsonLabel(card,"title") ?: jsonLabel(card,"group_name") ?: jsonLabel(card,"username");
    }else if(cJSON_IsObject(mini) || [kind isEqual:@"8"] || [kind isEqual:@"miniapp"]){
        if(!mini)mini=root;
        art=@"Applet";caption=OCT(@"旧聊小程序",@"Mini app");name=jsonLabel(mini,"title") ?: jsonLabel(mini,"name");
    }else if([kind isEqual:@"5"] || [kind isEqual:@"redpacket"]){
        art=@"Packet";caption=OCT(@"旧聊红包",@"OldChat red packet");name=jsonLabel(root,"title") ?: jsonLabel(root,"text");
    }else if([kind isEqual:@"resource"] || [kind isEqual:@"file"] || [kind isEqual:@"4"]){
        art=@"Document";caption=OCT(@"文件",@"File");name=jsonLabel(root,"filename") ?: jsonLabel(cJSON_GetObjectItemCaseSensitive(root,"file"),"filename") ?: jsonLabel(root,"name");
    }
    if(root)message=jsonLabel(root,"text") ?: jsonLabel(root,"body") ?: jsonLabel(root,"content") ?: jsonLabel(root,"title");
    if([kind isEqual:@"image"] || [kind isEqual:@"photo"] || [kind isEqual:@"2"])message=OCT(@"[图片]",@"[Photo]");
    else if([kind isEqual:@"voice"] || [kind isEqual:@"audio"] || [kind isEqual:@"3"])message=OCT(@"[语音]",@"[Voice]");
    else if([kind isEqual:@"video"] || [kind isEqual:@"9"])message=OCT(@"[视频]",@"[Video]");
    else message=recordText(message);
    NSMutableDictionary *part=[NSMutableDictionary dictionary];
    if(art){
        name=name ?: message ?: caption;
        [part setObject:name forKey:@"name"];[part setObject:caption forKey:@"caption"];[part setObject:art forKey:@"art"];
        message=[NSString stringWithFormat:@"[%@] %@",caption,name];
    }
    if(cJSON_IsObject(q)){
        NSString *preview=[jsonLabel(q,"type") isEqual:@"image"]?OCT(@"[图片]",@"[Photo]"):recordText(jsonLabel(q,"text"));
        if(cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(q,"recalled")))preview=OCT(@"原消息已撤回",@"Original message recalled");
        [part setObject:jsonLabel(q,"name") ?: OCT(@"引用",@"Reply") forKey:@"author"];
        [part setObject:preview ?: OCT(@"原消息",@"Original") forKey:@"quoted"];
    }
    [part setObject:[message length]?message:OCT(@"[消息]",@"[Message]") forKey:@"body"];
    cJSON_Delete(parsed);return part;
}
- (NSString *)cappedForwardText:(NSString *)value limit:(NSUInteger)limit {
    if([value length]<=limit) return value ?: @"";
    NSUInteger cut=[value rangeOfComposedCharacterSequenceAtIndex:limit].location;
    return [[value substringToIndex:cut] stringByAppendingString:@"…"];
}
- (NSDictionary *)decodeTranscript:(NSString *)body {
    if(![body hasPrefix:@"[[OC_FWD_V1]]"] || [body length]>196608)return nil;
    NSString *source=[body substringFromIndex:[@"[[OC_FWD_V1]]" length]];
    cJSON *root=cJSON_Parse([source UTF8String]);
    cJSON *items=cJSON_GetObjectItemCaseSensitive(root,"items");
    if(!cJSON_IsArray(items)) items=cJSON_GetObjectItemCaseSensitive(root,"messages");
    NSMutableArray *entries=[NSMutableArray array];
    cJSON *item;
    if(cJSON_IsArray(items)) cJSON_ArrayForEach(item,items) {
        if(!cJSON_IsObject(item)) continue;
        NSString *sender=[self cappedForwardText:jsonLabel(item,"sender") ?: jsonLabel(item,"sender_name") ?: jsonLabel(item,"name") ?: OCT(@"成员",@"Member") limit:48];
        long long numericType=jsonInteger(item,"type");
        NSString *kind=jsonLabel(item,"type") ?: (numericType>0?[NSString stringWithFormat:@"%lld",numericType]:@"text");
        kind=[kind lowercaseString];
        if([kind isEqual:@"photo"] || [kind isEqual:@"2"])kind=@"image";
        cJSON *obj=cJSON_GetObjectItemCaseSensitive(item,"body");
        NSDictionary *part=transcriptPart(jsonLabel(item,"body") ?: jsonLabel(item,"text"),kind,cJSON_IsObject(obj)?obj:NULL);
        NSString *message=field(part,@"body");
        NSString *avatarRef=jsonLabel(item,"avatar") ?: jsonLabel(item,"avatar_url");
        long long avatarID=[avatarRef length]?mediaID([NSDictionary dictionaryWithObject:avatarRef forKey:@"url"],@"id",@"url"):0;
        NSNumber *mid=[NSNumber numberWithLongLong:jsonInteger(item,"media_id")];
        [entries addObject:[NSDictionary dictionaryWithObjectsAndKeys:sender,@"sender",kind,@"type",message,@"body",part,@"part",
            [NSNumber numberWithLongLong:jsonInteger(item,"time")],@"time",mid,@"media_id",
            [NSNumber numberWithLongLong:avatarID],@"avatar",nil]];
        if([entries count]>=50) break;
    }
    NSString *title=[self cappedForwardText:jsonLabel(root,"title") ?: OCT(@"聊天记录",@"Chat history") limit:52];
    NSDictionary *record=nil;
    if([entries count]) {
        NSDictionary *first=[entries objectAtIndex:0];
        NSString *preview=[NSString stringWithFormat:@"%@：%@",field(first,@"sender"),field(first,@"body")];
        record=[NSDictionary dictionaryWithObjectsAndKeys:title,@"title",entries,@"items",preview,@"preview",nil];
    }
    cJSON_Delete(root);return record;
}
- (NSDictionary *)forwardRecord:(NSDictionary *)row {
    NSString *body=field(row,@"body");
    static NSString *prefix=@"[[OC_FWD_V1]]";
    if(![body hasPrefix:prefix] || [body length]>196608) return nil;
    NSNumber *sequence=[row objectForKey:@"seq"];
    if(!forwardPreviewCache) forwardPreviewCache=[[NSMutableDictionary alloc] init];
    NSArray *cached=sequence?[forwardPreviewCache objectForKey:sequence]:nil;
    if(cached && [cached objectAtIndex:0]==row) {
        id value=[cached objectAtIndex:1];
        return value==[NSNull null]?nil:value;
    }
    NSDictionary *decoded=[self decodeTranscript:body];
    NSMutableDictionary *record=decoded?[NSMutableDictionary dictionaryWithDictionary:decoded]:nil;
    if(record){
        NSString *preview=field(record,@"preview");
        preview=[self cappedForwardText:preview limit:160];
        preview=readableEmoji(preview);
        [record setObject:preview forKey:@"preview"];
        CGSize size=[preview sizeWithFont:[UIFont systemFontOfSize:12] constrainedToSize:CGSizeMake(156,48) lineBreakMode:UILineBreakModeCharacterWrap];
        [record setObject:[NSNumber numberWithFloat:MAX(19,ceil(size.height))] forKey:@"preview_height"];
    }
    if(sequence) {
        if([forwardPreviewCache count]>=12 && !cached) [forwardPreviewCache removeAllObjects];
        [forwardPreviewCache setObject:[NSArray arrayWithObjects:row,record ?: (id)[NSNull null],nil] forKey:sequence];
    }
    return record;
}
- (void)showForwardBubble:(Bubble *)bubble row:(NSDictionary *)row outgoing:(BOOL)outgoing {
    Bubble *card=(Bubble *)[bubble viewWithTag:359];
    if(!card) {
        card=[[[Bubble alloc] initWithFrame:CGRectZero] autorelease];
        card.forwardInset=YES;
        card.tag=359; card.userInteractionEnabled=NO;
        card.backgroundColor=[UIColor clearColor];
        card.contentMode=UIViewContentModeRedraw;
        UILabel *title=label(CGRectZero,15);
        title.tag=360; title.font=[UIFont boldSystemFontOfSize:15]; [card addSubview:title];
        UILabel *preview=label(CGRectZero,12);
        preview.tag=361; preview.lineBreakMode=UILineBreakModeTailTruncation; preview.numberOfLines=3; [card addSubview:preview];
        UILabel *foot=label(CGRectZero,11);
        foot.tag=362; foot.textColor=[UIColor colorWithRed:.23 green:.38 blue:.60 alpha:1]; [card addSubview:foot];
        [bubble addSubview:card];
    }
    NSDictionary *record=[self forwardRecord:row];
    NSArray *items=[record objectForKey:@"items"];
    CGFloat height=MAX(19,[[record objectForKey:@"preview_height"] floatValue]);
    card.outgoing=outgoing;
    card.hidden=NO;
    card.frame=CGRectInset(bubble.bounds,4,4);
    CGFloat textX=outgoing?13:19, textWidth=MIN(156,card.bounds.size.width-32);
    UILabel *title=(UILabel *)[card viewWithTag:360];
    title.frame=CGRectMake(textX,5,textWidth,22);
    title.text=readableEmoji(field(record,@"title") ?: OCT(@"聊天记录",@"Chat history"));
    UILabel *preview=(UILabel *)[card viewWithTag:361];
    preview.frame=CGRectMake(textX,28,textWidth,height);
    preview.text=readableEmoji(field(record,@"preview")) ?: OCT(@"点按查看",@"Tap to view");
    UILabel *footer=(UILabel *)[card viewWithTag:362];
    footer.frame=CGRectMake(textX,height+34,textWidth,14);
    footer.text=[items count]?[NSString stringWithFormat:OCT(@"合并转发 · %lu 条",@"Forwarded · %lu messages"),(unsigned long)[items count]]:OCT(@"合并转发",@"Forward together");
}
- (void)openForwardRecord:(NSDictionary *)row {
    NSDictionary *record=[self forwardRecord:row];
    if(!record) { [self notify:OCT(@"无法展开聊天记录",@"Cannot open history") message:OCT(@"这条记录的内容不完整。",@"This record is incomplete.")]; return; }
    [self presentDetailAnimated:NO];
    showingForwardRecord=YES;
    detailPage.tableView.backgroundColor=chatPalette;
    detailPage.tableView.separatorStyle=UITableViewCellSeparatorStyleNone;
    detailPage.title=readableEmoji(field(record,@"title"));
    detailPage.pageAction=nil;
    [detailRows removeAllObjects];
    for(NSDictionary *item in [record objectForKey:@"items"]) {
        NSNumber *mid=[item objectForKey:@"media_id"];
        BOOL image=[field(item,@"type") isEqual:@"image"] && number(mid)>0;
        NSString *stamp=[self detailTimestamp:[item objectForKey:@"time"]];
        NSString *sender=field(item,@"sender") ?: OCT(@"成员",@"Member");
        NSString *caption=[NSString stringWithFormat:@"%@ · %@",sender,stamp];
        [self appendChoice:caption detail:field(item,@"body") action:image?@"forwardImage":@"" identifier:mid avatar:[item objectForKey:@"avatar"]];
        NSMutableDictionary *entry=[NSMutableDictionary dictionaryWithDictionary:[detailRows lastObject]];
        [entry setObject:sender forKey:@"avatar_name"];
        [entry setObject:[item objectForKey:@"part"] forKey:@"part"];
        CGSize measured=[field(item,@"body") sizeWithFont:[UIFont systemFontOfSize:14] constrainedToSize:CGSizeMake(194,FLT_MAX) lineBreakMode:UILineBreakModeCharacterWrap];
        [entry setObject:[NSNumber numberWithFloat:MAX(20,ceil(measured.height))] forKey:@"full_body_height"];
        [entry setObject:[NSNumber numberWithFloat:MAX(image?96:32,ceil(measured.width))] forKey:@"full_body_width"];
        if(image) [entry setObject:[NSArray arrayWithObject:mid] forKey:@"thumbnails"];
        [detailRows replaceObjectAtIndex:[detailRows count]-1 withObject:entry];
    }
    [detailPage.tableView reloadData];
    [self commitConversationTransition];
}
- (NSString *)encodedForward {
    cJSON *root=cJSON_CreateObject();
    cJSON_AddStringToObject(root,"title",[(pageTitle ?: OCT(@"聊天记录",@"Chat history")) UTF8String]);
    cJSON_AddBoolToObject(root,"verified",0);
    cJSON *items=cJSON_AddArrayToObject(root,"items");
    for(NSDictionary *row in forwardBundleRows) {
        cJSON *item=cJSON_CreateObject();
        cJSON_AddItemToArray(items,item);
        NSString *src=[NSString stringWithFormat:@"%@:%@",chat,[row objectForKey:@"seq"]];
        long long type=number([row objectForKey:@"type"]), mid=number([row objectForKey:@"media_id"]);
        NSString *kind=isImage(row)?@"image":(type==3?@"voice":((type==9 || movieExtension(row))?@"video":(type==4?@"resource":@"text")));
        cJSON_AddStringToObject(item,"src",[src UTF8String]);
        cJSON_AddStringToObject(item,"sender",[(field(row,@"sender_name") ?: field([row objectForKey:@"sender"],@"nickname") ?: OCT(@"成员",@"Member")) UTF8String]);
        id senderID=messageSender(row);
        NSDictionary *person=number(senderID)>0?[profiles objectForKey:[senderID description]]:nil;
        NSString *avatar=field([row objectForKey:@"sender"],@"avatar_url") ?: field(person,@"avatar_url") ?: @"";
        cJSON_AddStringToObject(item,"avatar",[avatar UTF8String]);
        NSString *time=[NSString stringWithFormat:@"%lld",number([row objectForKey:@"created_at"])];
        cJSON_AddRawToObject(item,"time",[time UTF8String]);
        cJSON_AddStringToObject(item,"type",[kind UTF8String]);
        NSString *raw=field(row,@"body");
        NSString *display=isImage(row)?@"":(raw ?: field(row,@"text") ?: @"");
        if([display hasPrefix:@"{"] || [display hasPrefix:@"[[OC_FWD_V1]]"] || type==7 || type==8 || number([row objectForKey:@"reply_seq"])>0){
            NSDictionary *part=transcriptPart(display,[NSString stringWithFormat:@"%lld",type],NULL);
            NSDictionary *reply=messageQuote(row,number(chat));
            NSNumber *quotedID=sidNumber([reply objectForKey:@"seq"]);
            if(number(quotedID)>0){
                NSDictionary *candidate=messageAtSequence(rows,number(quotedID));
                BOOL gone=[removedIDs containsObject:quotedID];
                if(gone || candidate){
                    NSMutableDictionary *replacement=[NSMutableDictionary dictionaryWithDictionary:part];
                    NSString *author=field(reply,@"name") ?: field(candidate,@"sender_name") ?: field([candidate objectForKey:@"sender"],@"nickname") ?: OCT(@"引用",@"Reply");
                    NSString *summary=gone?OCT(@"原消息已删除",@"Original message deleted"):quoteExcerpt(candidate);
                    [replacement setObject:author forKey:@"author"];
                    [replacement setObject:[self cappedForwardText:recordText(summary) ?: OCT(@"原消息",@"Original") limit:90] forKey:@"quoted"];
                    part=replacement;
                }
            }
            display=field(part,@"body");
            NSString *art=field(part,@"art");
            if([part objectForKey:@"quoted"] || [art isEqual:@"Group"] || [art isEqual:@"Person"] || [art isEqual:@"Applet"]){
                cJSON *safe=cJSON_CreateObject();
                cJSON_AddStringToObject(safe,"text",[display UTF8String]);
                if([part objectForKey:@"quoted"]){
                    cJSON *q=cJSON_AddObjectToObject(safe,"quote");
                    cJSON_AddStringToObject(q,"name",[field(part,@"author") UTF8String]);
                    cJSON_AddStringToObject(q,"text",[field(part,@"quoted") UTF8String]);
                }
                if([art isEqual:@"Group"] || [art isEqual:@"Person"] || [art isEqual:@"Applet"]){
                    cJSON *info=cJSON_AddObjectToObject(safe,[art isEqual:@"Applet"]?"miniapp":"card");
                    cJSON_AddStringToObject(info,"name",[field(part,@"name") UTF8String]);
                    if(![art isEqual:@"Applet"])cJSON_AddStringToObject(info,"kind",[art isEqual:@"Group"]?"group":"user");
                }
                char *serialized=cJSON_PrintUnformatted(safe);
                if(serialized)display=[NSString stringWithUTF8String:serialized];
                free(serialized);cJSON_Delete(safe);
            }
        }
        cJSON_AddStringToObject(item,"body",[display UTF8String]);
        if(mid>0) {
            NSString *media=[NSString stringWithFormat:@"%lld",mid];
            cJSON_AddRawToObject(item,"media_id",[media UTF8String]);
        }
    }
    char *encoded=cJSON_PrintUnformatted(root);
    NSString *value=encoded?[NSString stringWithFormat:@"[[OC_FWD_V1]]%s",encoded]:nil;
    free(encoded); cJSON_Delete(root); return value;
}
- (void)appendChoice:(NSString *)title detail:(NSString *)detail action:(NSString *)action identifier:(NSNumber *)identifier avatar:(NSNumber *)avatar {
    [detailRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:title ?: @"",@"title",detail ?: @"",@"preview",action,@"action",identifier,@"id",avatar ?: [NSNumber numberWithInt:0],@"avatar",nil]];
}
static NSString *directoryCount(NSDictionary *entry){
    long long n=number([entry objectForKey:@"member_count"]);
    if(n<=0)return @"";
    return [NSString stringWithFormat:OCT(@"%lld 人",@"%lld members"),n];
}
static BOOL matchesDirectory(NSDictionary *entry,NSString *query) {
    if(![query length])return YES;
    for(NSString *key in [NSArray arrayWithObjects:@"title",@"alphabet",@"lookup",nil]){
        NSString *value=field(entry,key);
        if(value && [value rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound)return YES;
    }
    return NO;
}
- (NSDictionary *)directoryItem:(NSNumber *)identifier action:(NSString *)action title:(NSString *)name person:(NSDictionary *)person source:(NSDictionary *)source group:(BOOL)group note:(NSString *)note {
    long long avatar=mediaID(person,@"avatar_media_id",@"avatar_url");
    if(avatar<=0)avatar=mediaID(source,@"avatar_media_id",@"avatar_url");
    NSString *title=name ?: field(person,@"nickname") ?: field(person,@"username") ?: (group?OCT(@"群聊",@"Group"):OCT(@"用户",@"User"));
    NSString *hint=group?directoryCount(source):note;
    NSString *lookup=[NSString stringWithFormat:@"%@ %@ %@ %@ %@",identifier,[source objectForKey:@"peer_user_id"] ?: @"",field(person,@"username") ?: field(source,@"username") ?: @"",field(person,@"uid_code") ?: field(source,@"uid_code") ?: @"",field(person,@"nickname") ?: @""];
    NSMutableDictionary *item=[NSMutableDictionary dictionaryWithObjectsAndKeys:title,@"title",hint ?: @"",@"directory",action,@"action",identifier,@"id",lookup,@"lookup",[NSNumber numberWithLongLong:avatar],@"avatar",[self alphabetKey:title] ?: @"~",@"alphabet",nil];
    NSString *ref=field(person,@"avatar_url") ?: field(source,@"avatar_url");
    if([ref length])[item setObject:ref forKey:@"avatar_url"];
    return item;
}
- (UITableViewCell *)directoryCell:(UITableView *)t item:(NSDictionary *)entry {
    UITableViewCell *cell=[t dequeueReusableCellWithIdentifier:@"directory"];
    if(!cell){
        cell=detailCell(@"directory");
        UILabel *name=label(CGRectZero,17),*note=label(CGRectZero,13);
        name.tag=1108;name.font=[UIFont boldSystemFontOfSize:17];name.lineBreakMode=UILineBreakModeTailTruncation;
        note.tag=1109;note.textColor=[UIColor colorWithRed:.34 green:.41 blue:.51 alpha:1];
        [cell.contentView addSubview:name];[cell.contentView addSubview:note];
    }
    cell.selectionStyle=tapStyle(YES);
    UILabel *name=(UILabel *)[cell.contentView viewWithTag:1108],*note=(UILabel *)[cell.contentView viewWithTag:1109];
    name.text=readableEmoji(field(entry,@"title"));note.text=field(entry,@"directory");
    CGFloat nw=[note.text length]?MIN(100,ceil([note.text sizeWithFont:note.font].width)+2):0;
    CGFloat w=MIN(232-nw,ceil([name.text sizeWithFont:name.font].width)+2);
    name.frame=CGRectMake(57,18,w,23);note.frame=CGRectMake(63+w,20,nw,20);
    [self bindAvatarIn:cell.contentView name:name.text media:[entry objectForKey:@"avatar"]];
    return cell;
}
- (NSDictionary *)cardChoiceWithID:(NSNumber *)identifier title:(NSString *)title profile:(NSDictionary *)profile fallback:(NSDictionary *)fallback group:(BOOL)group {
    return [self directoryItem:identifier action:group?@"sendGroupCard":@"sendUserCard" title:title person:profile source:fallback group:group note:nil];
}
- (void)openCardPicker {
    if(!chat || detailNavigation || busy) return;
    [self contactForUser:nil];
    NSMutableArray *people=[NSMutableArray array];
    NSNumber *myID=[NSNumber numberWithLongLong:uid];
    NSDictionary *me=[meProfile objectForKey:@"user"] ?: [profiles objectForKey:[myID description]];
    NSString *myName=field(me,@"nickname") ?: field(me,@"username") ?: OCT(@"我",@"Me");
    if(uid>0) [people addObject:[self directoryItem:myID action:@"sendUserCard" title:myName person:me source:nil group:NO
        note:[myName isEqual:OCT(@"我",@"Me")]?nil:OCT(@"（我）",@"(me)")]];
    for(NSDictionary *record in contactRows) {
        NSNumber *identifier=[record objectForKey:@"peer_user_id"];
        if(number(identifier)<=0 || number(identifier)==uid) continue;
        [people addObject:[self cardChoiceWithID:identifier title:field(record,@"title") profile:[profiles objectForKey:[identifier description]] fallback:record group:NO]];
    }
    NSMutableArray *groups=[NSMutableArray array];
    for(NSDictionary *record in [self cachedDialogs]) {
        NSNumber *identifier=[record objectForKey:@"chat_id"];
        if(number(identifier)<=0 || number([record objectForKey:@"type"])!=2) continue;
        [groups addObject:[self cardChoiceWithID:identifier title:groupName(record) profile:nil fallback:record group:YES]];
    }
    [self presentDetail];
    [detailPage directoryStyle:YES];showingCardPicker=YES; cardGroupsMode=NO;
    cardUserChoices=[[self alphabetizedChoices:people] retain];
    cardGroupChoices=[[self alphabetizedChoices:groups] retain];
    cardSearchStrip=[searchStrip(&cardSearchField,OCT(@"搜索用户",@"Find user"),self,@selector(submitCardSearch)) retain];
    [cardSearchField retain]; cardSearchField.delegate=self;
    [cardSearchField addTarget:self action:@selector(filterCardChoices) forControlEvents:UIControlEventEditingChanged];
    [detailPage setTopStrip:cardSearchStrip];
    [self updateCardPicker];
    if(tabletLayout)[self commitConversationTransition];
}
- (void)toggleCardGroups {
    if(!showingCardPicker) return;
    [cardSearchField resignFirstResponder];
    cardGroupsMode=!cardGroupsMode;
    [self updateCardPicker];
}
- (void)updateCardPicker {
    detailPage.title=cardGroupsMode?OCT(@"分享群名片",@"Share group card"):OCT(@"分享用户名片",@"Share contact");
    cardSearchField.placeholder=cardGroupsMode?OCT(@"搜索群聊",@"Find a group"):OCT(@"搜索用户",@"Find user");
    UISegmentedControl *tabsView=(UISegmentedControl *)detailPage.navigationItem.titleView;
    if(![tabsView isKindOfClass:[UISegmentedControl class]])tabsView=[self attachmentTabs:OCT(@"用户",@"User") other:OCT(@"群聊",@"Groups") action:@selector(toggleCardGroups)];
    tabsView.selectedSegmentIndex=cardGroupsMode?1:0;
    detailPage.pageAction=nil;
    detailPage.navigationItem.titleView=tabsView;
    [self filterCardChoices];
    detailPage.tableView.contentOffset=CGPointZero;
}
- (void)submitCardSearch {
    [self filterCardChoices]; [cardSearchField resignFirstResponder];
}
- (void)filterCardChoices {
    if(!showingCardPicker) return;
    NSString *query=[cardSearchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray *choices=cardGroupsMode?cardGroupChoices:cardUserChoices;
    [detailRows removeAllObjects];
    for(NSDictionary *entry in choices)if(matchesDirectory(entry,query))[detailRows addObject:entry];
    listHint(detailPage.tableView,[detailRows count]?nil:([query length]?OCT(@"没有匹配的名片",@"No matching cards"):OCT(@"暂无可分享的名片",@"No cards to share")));
    [self reloadAlphabetDetail];
}
- (void)showDestinations:(NSString *)action {
    BOOL mini=[action isEqual:@"miniDestination"];
    if(!mini)[self leavePositionedDetail];
    BOOL invite=[action isEqual:@"inviteToGroup"], share=mini || [action isEqual:@"profileShareDestination"];
    if(invite || share){[self prepareDetailChild:nil];detailPage.returnAction=@selector(backFromDestinations);}
    [self presentDetail];
    [detailPage directoryStyle:YES];showingDestinationsList=YES;
    [detailRows removeAllObjects]; detailPage.tableView.tableHeaderView=nil;
    detailPage.title=mini?OCT(@"分享小程序",@"Share mini app"):invite?OCT(@"邀请好友入群",@"Invite friends"):share?OCT(@"分享给",@"Share to"):OCT(@"转发给",@"Forward to");
    detailPage.pageAction=nil;
    detailPage.tableView.separatorStyle=UITableViewCellSeparatorStyleSingleLine;
    detailPage.tableView.tableFooterView=nil;
    if(!destinationSearchStrip) {
        destinationSearchStrip=[searchStrip(&destinationSearchField,OCT(@"搜索",@"Search"),self,@selector(submitDestinationSearch)) retain];
        [destinationSearchField retain]; destinationSearchField.delegate=self;
        [destinationSearchField addTarget:self action:@selector(filterDestinationChoices) forControlEvents:UIControlEventEditingChanged];
    }
    destinationSearchField.text=@"";
    destinationSearchField.placeholder=invite?OCT(@"搜索好友",@"Find friends"):OCT(@"搜索会话",@"Find chat");
    [detailPage setTopStrip:destinationSearchStrip];
    if(invite) [self contactForUser:nil];
    NSArray *source=invite?contactRows:[self cachedDialogs];
    if(!invite) {
        NSMutableArray *named=[NSMutableArray arrayWithCapacity:[source count]];
        for(NSDictionary *dialog in source) {
            NSString *title=[self displayDialog:dialog];
            if(!title || [title isEqual:field(dialog,@"title")]) { [named addObject:dialog];continue; }
            NSMutableDictionary *copy=[NSMutableDictionary dictionaryWithDictionary:dialog];
            [copy setObject:title forKey:@"title"];[copy removeObjectForKey:@"alphabet"];[named addObject:copy];
        }
        source=named;
    }
    for(NSDictionary *entry in [self alphabetizedChoices:source]) {
        NSNumber *identifier=[entry objectForKey:invite?@"peer_user_id":@"chat_id"];
        if(number(identifier)<=0) continue;
        id peer=invite?identifier:[entry objectForKey:@"peer_user_id"];
        NSDictionary *person=number(peer)>0?[profiles objectForKey:[peer description]]:nil;
        BOOL group=!invite && number([entry objectForKey:@"type"])==2;
        [detailRows addObject:[self directoryItem:identifier action:action title:field(entry,@"title") person:person source:entry group:group note:nil]];
    }
    [destinationChoices release]; destinationChoices=[detailRows copy];
    [self filterDestinationChoices];
    if(invite || share) [self pushDetailChild];
    else if(tabletLayout)[self commitConversationTransition];
}
- (void)filterDestinationChoices {
    if(!showingDestinationsList) return;
    NSString *query=[destinationSearchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [detailRows removeAllObjects];
    for(NSDictionary *entry in destinationChoices)if(matchesDirectory(entry,query))[detailRows addObject:entry];
    listHint(detailPage.tableView,[detailRows count]?nil:(OCT(@"暂无匹配的联系人或会话",@"No matching contacts or chats")));
    [self reloadAlphabetDetail];
}
- (void)submitDestinationSearch {
    [destinationSearchField resignFirstResponder]; [self filterDestinationChoices];
}
- (void)backFromDestinations {
    if(transitioningPage) return;
    [destinationSearchField resignFirstResponder];
    if(!showingDestinationsList || (!nativeReturning && detailNavigation.topViewController!=detailPage))return;
    showingDestinationsList=NO;
    if(miniShareSource){[profileShareCard release];profileShareCard=nil;}
    [destinationChoices release];destinationChoices=nil;
    [self popDetailChild];
}
- (void)openContactForm:(NSNumber *)choice {
    if(contactAlertInput)return;
    if(busy && !passiveRequest){[self notify:OCT(@"请稍后重试",@"Try again later") message:nil];return;}
    NSInteger index=[choice integerValue];
    if(index<0 || index>12) return;
    contactAlertChoice=index;
    NSString *title=[[NSArray arrayWithObjects:OCT(@"添加好友",@"Add friend"),OCT(@"查找群聊",@"Find group"),OCT(@"创建群聊",@"New group"),OCT(@"修改备注",@"Edit note"),OCT(@"修改本群昵称",@"Group nickname"),OCT(@"好友申请",@"Requests"),OCT(@"自定义状态",@"Custom status"),OCT(@"修改群名称",@"Group name"),OCT(@"修改群公告",@"Announcement"),OCT(@"禁言时长（分钟）",@"Mute (minutes)"),OCT(@"投稿到表情包广场",@"Publish sticker"),OCT(@"修改昵称",@"Edit nickname"),OCT(@"修改个性签名",@"Edit bio"),nil] objectAtIndex:index];
    NSString *hint=[[NSArray arrayWithObjects:OCT(@"用户名、旧号或 UID",@"Username, ID or UID"),OCT(@"输入群号",@"Group ID"),OCT(@"输入群名称",@"Group name"),OCT(@"留空可清除备注",@"Leave blank to clear"),OCT(@"留空使用默认昵称",@"Blank for default"),OCT(@"输入验证消息",@"Enter request"),OCT(@"自定义状态，最多 16 字",@"Custom status (16 characters)"),OCT(@"输入群名称",@"Group name"),OCT(@"留空可清除公告",@"Blank to clear"),OCT(@"禁言时长（分钟）",@"Mute (minutes)"),OCT(@"给表情起个名字",@"Sticker name"),OCT(@"输入昵称",@"Nickname"),OCT(@"留空可清除签名",@"Blank to clear bio"),nil] objectAtIndex:index];
    UIAlertView *alert=[[UIAlertView alloc] initWithTitle:title message:@"\n\n" delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:index==10?OCT(@"投稿",@"Publish"):index==5?OCT(@"发送",@"Send"):(index==2?OCT(@"创建",@"Create"):(index>=3?OCT(@"保存",@"Save"):OCT(@"查找",@"Find"))),nil];
    alert.tag=40;
    contactAlertInput=[input(CGRectZero,hint) retain];
    contactAlertInput.keyboardType=UIKeyboardTypeDefault;
    if(index==7 || index==8){
        NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"group" identifier:detailGroup]];
        NSDictionary *group=record([info objectForKey:@"chat"]) ?: activeDialog;
        NSString *key=index==7?@"title":@"announcement";
        contactAlertInput.text=field([group objectForKey:@"ext"],key) ?: field(group,key);
    }
    if(index==11 || index==12)contactAlertInput.text=field([meProfile objectForKey:@"user"],index==11?@"nickname":@"bio");
    if(index==9){
        alert.title=OCT(@"成员禁言",@"Mute member");alert.message=@"\n\n\n\n\n";
        memberMute=[[UISwitch alloc] initWithFrame:CGRectZero];memberMute.center=CGPointMake(215,59);
        NSDictionary *member=[[memberPage objectForKey:@"members"] objectForKey:[chosenMember description]];
        long long end=number([member objectForKey:@"ban_until"]);if(end>100000000000LL)end/=1000;
        long long now=(long long)[[NSDate date] timeIntervalSince1970];
        memberMute.on=YES;
        if(end>now)contactAlertInput.text=[NSString stringWithFormat:@"%lld",(end-now+59)/60];
        [memberMute addTarget:self action:@selector(memberMuteChanged:) forControlEvents:UIControlEventValueChanged];
        UILabel *labelView=label(CGRectMake(19,44,143,30),15);labelView.text=OCT(@"禁言",@"Mute");labelView.textColor=[UIColor whiteColor];
        [alert addSubview:labelView];[alert addSubview:memberMute];
        contactAlertInput.placeholder=OCT(@"禁言时长（分钟）",@"Mute (minutes)");contactAlertInput.keyboardType=UIKeyboardTypeNumberPad;
    }
    if(index==6){
        NSDictionary *person=record([meProfile objectForKey:@"user"]);
        contactAlertInput.text=field(person,@"presence_text");
        alert.title=OCT(@"在线状态",@"Status");alert.message=@"\n\n\n\n\n";
        statusSegments=[[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:OCT(@"在线",@"Online"),OCT(@"忙碌",@"Busy"),OCT(@"隐身",@"Invisible"),nil]];
        statusSegments.frame=CGRectMake(17,43,250,34);
        NSString *mode=field(person,@"presence_mode");
        statusSegments.selectedSegmentIndex=[mode isEqual:@"busy"]?1:([mode isEqual:@"invisible"]?2:0);
        [alert addSubview:statusSegments];
    }
    if(index==3) contactAlertInput.text=field([self contactForUser:(detailNavigation?detailUser:quickPeer)],@"remark");
    if(index==4) {
        NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"group" identifier:detailGroup]];
        id me=[info objectForKey:@"my_member"];
        id ext=[me isKindOfClass:[NSDictionary class]]?[me objectForKey:@"ext"]:nil;
        contactAlertInput.text=field(me,@"group_nick") ?: field(ext,@"group_nick") ?: ([chat isEqual:detailGroup]?field(activeDialog,@"group_nick"):nil);
    }
    contactAlertInput.returnKeyType=index==5?UIReturnKeySend:(index>=2?UIReturnKeyDone:UIReturnKeySearch);
    contactAlertInput.delegate=self;
    contactAlert=[alert retain];
    [alert addSubview:contactAlertInput];
    [alert show];
    contactAlertInput.frame=CGRectMake(17,(contactAlertChoice==6 || contactAlertChoice==9)?87:43,alert.bounds.size.width-34,30);
    [alert release];
}
- (void)memberMuteChanged:(UISwitch *)sender {
    if(!sender.on)[contactAlertInput resignFirstResponder];
    contactAlertInput.enabled=sender.on;contactAlertInput.alpha=sender.on?1:.5;
}
- (void)willPresentAlertView:(UIAlertView *)alert {
    if(alert.tag==40) contactAlertInput.frame=CGRectMake(17,(contactAlertChoice==6 || contactAlertChoice==9)?87:43,alert.bounds.size.width-34,30);
    if(alert.tag==880){
        customTitleInput.frame=CGRectMake(17,43,alert.bounds.size.width-34,30);
        customTitleColors.frame=CGRectMake(17,87,alert.bounds.size.width-34,32);
    }
}
- (void)didPresentAlertView:(UIAlertView *)alert {
    if(alert.tag==40) {
        contactAlertCenter=alert.center;
        [contactAlertInput becomeFirstResponder];
        [self layoutContactAlert];
    }
    if(alert.tag==880) {
        contactAlertCenter=alert.center;
        [customTitleInput becomeFirstResponder];
        [self layoutContactAlert];
    }
}
- (void)alertView:(UIAlertView *)alert didDismissWithButtonIndex:(NSInteger)index {
    if(alert.tag==880){
        NSString *name=[[[customTitleInput.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] copy] autorelease];
        NSInteger colorIndex=customTitleColors ? customTitleColors.selectedSegmentIndex : 0;
        customTitleInput.delegate=nil;
        [customTitleInput release]; customTitleInput=nil;
        [customTitleColors release]; customTitleColors=nil;
        [customTitleAlert release]; customTitleAlert=nil;
        [self clearPendingCustomTitle];
        if(index!=1 || !token || !showingTitleCatalog) return;
        if(![name length]){ [self notify:OCT(@"请输入称号名称",@"Enter a title") message:nil]; return; }
        if(!titlePriceValid || titleCustomPrice<=0){
            [self refreshTitleCatalog];
            [self notify:OCT(@"报价已失效",@"Price unavailable")
                   message:OCT(@"称号价格已变化或尚未刷新，请刷新后重试。",@"The title price is missing or stale. Refresh and try again.")];
            return;
        }
        NSArray *colors=titleColorValues();
        if(colorIndex<0 || colorIndex>=(NSInteger)[colors count]) colorIndex=0;
        [pendingTitleName release]; pendingTitleName=[name copy];
        [pendingTitleColor release]; pendingTitleColor=[[colors objectAtIndex:colorIndex] copy];
        [pendingTitleToken release]; pendingTitleToken=[token copy];
        pendingTitleUID=uid;
        pendingTitlePrice=titleCustomPrice;
        [self presentCustomTitleConfirmation];
        return;
    }
    if(alert.tag==881){
        NSString *name=[[pendingTitleName retain] autorelease];
        NSString *color=[[pendingTitleColor retain] autorelease];
        if(index!=1 || !token || !showingTitleCatalog || ![name length] || ![color length]){
            [self clearPendingCustomTitle];
            return;
        }
        if(uid!=pendingTitleUID || !pendingTitleToken || ![pendingTitleToken isEqual:token]){
            [self clearPendingCustomTitle];
            [self notify:OCT(@"账号已切换",@"Account changed")
                   message:OCT(@"请重新发起称号创建。",@"Start the title creation again.")];
            return;
        }
        if(!titlePriceValid || titleCustomPrice<=0){
            [self clearPendingCustomTitle];
            [self refreshTitleCatalog];
            [self notify:OCT(@"报价已失效",@"Price unavailable")
                   message:OCT(@"称号价格已变化或尚未刷新，请刷新后重试。",@"The title price is missing or stale. Refresh and try again.")];
            return;
        }
        if(titleCustomPrice!=pendingTitlePrice){
            pendingTitlePrice=titleCustomPrice;
            [self presentCustomTitleConfirmation];
            return;
        }
        [self clearPendingCustomTitle];
        [self request:@"titles.createCustom" params:[NSDictionary dictionaryWithObjectsAndKeys:
            name,@"name",name,@"text",color,@"color",nil]];
        return;
    }
    if(alert.tag!=40) return;
    NSString *query=[[[contactAlertInput.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] copy] autorelease];
    contactAlertInput.delegate=nil;
    [contactAlertInput release]; contactAlertInput=nil;
    [contactAlert release]; contactAlert=nil;
    if(contactAlertChoice==11 || contactAlertChoice==12){
        if(index!=1 || !token || uid!=number(detailUser))return;
        if(contactAlertChoice==11 && ![query length]){[self notify:OCT(@"昵称不能为空",@"Nickname required") message:nil];return;}
        [self request:@"users.updateProfile" params:pair(contactAlertChoice==11?@"nickname":@"bio",query ?: @"")];return;
    }
    if(contactAlertChoice==10){
        NSDictionary *payload=[emojiDraft autorelease];emojiDraft=nil;
        if(index==alert.cancelButtonIndex || emojiMode!=1 || !payload)return;
        if(![query length]){
            emojiDraft=[payload retain];
            [self performSelector:@selector(retryEmojiName) withObject:nil afterDelay:.15];return;
        }
        OCServicePage *page=(OCServicePage *)detailNavigation.topViewController;
        if(![page isKindOfClass:[OCServicePage class]] || ![page isEmojiPlaza] || number([payload objectForKey:@"uid"])!=uid)return;
        NSMutableDictionary *publish=[NSMutableDictionary dictionaryWithDictionary:payload];
        [publish setObject:query forKey:@"name"];
        [self closeFreshAlbum];[page perform:@"emoji.publish" params:publish];return;
    }
    if(contactAlertChoice==9){
        BOOL mute=memberMute.on;[memberMute release];memberMute=nil;
        if(index==alert.cancelButtonIndex){[self resetAdminPicker];return;}
        if(!mute){[self confirmAdminAction:[NSNumber numberWithInt:0]];return;}
        if(![query length] || number(query)<=0 || [query length]>8 || [query rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location!=NSNotFound){[self resetAdminPicker];[self notify:OCT(@"请输入有效分钟数",@"Enter valid minutes") message:nil];return;}
        [self confirmAdminAction:sidNumber(query)];return;
    }
    if(contactAlertChoice==6){
        NSInteger choice=statusSegments.selectedSegmentIndex;[statusSegments release];statusSegments=nil;
        if(index!=1 || !token)return;
        if([query length]>16){[self notify:OCT(@"状态不能超过 16 字",@"Limit 16 characters") message:nil];return;}
        NSString *mode=choice==1?@"busy":choice==2?@"invisible":@"default";
        [self request:@"users.updateProfile" params:[NSDictionary dictionaryWithObjectsAndKeys:mode,@"presence_mode",query ?: @"",@"presence_text",nil]];return;
    }
    if(contactAlertChoice==5) {
        NSNumber *target=[friendAlertTarget autorelease]; friendAlertTarget=nil;
        if(index!=alert.cancelButtonIndex && target) {
            NSMutableDictionary *params=[NSMutableDictionary dictionaryWithObject:target forKey:@"to_user_id"];
            if([query length]) [params setObject:query forKey:@"message"];
            [self request:@"friends.request" params:params];
        }
        return;
    }
    if(index==alert.cancelButtonIndex || (![query length] && contactAlertChoice<3)) return;
    [self performSelector:@selector(submitContactAlert:) withObject:[NSArray arrayWithObjects:[NSNumber numberWithInteger:contactAlertChoice],query,nil] afterDelay:0];
}
- (void)submitContactAlert:(NSArray *)event {
    if(!token)return;
    if(busy){[self notify:OCT(@"请稍后重试",@"Try again later") message:nil];return;}
    NSInteger index=[[event objectAtIndex:0] integerValue];
    NSString *query=[event objectAtIndex:1];
    if((index==7 || index==8) && detailGroup){
        if(index==7 && ![query length]){[self notify:OCT(@"群名称不能为空",@"Group name required") message:nil];return;}
        [self request:@"chats.updateGroup" params:[NSDictionary dictionaryWithObjectsAndKeys:detailGroup,@"chat_id",query ?: @"",index==7?@"title":@"announcement",nil]];return;
    }
    if(index==4) {
        if(detailGroup) [self request:@"chats.updateMember" params:[NSDictionary dictionaryWithObjectsAndKeys:detailGroup,@"chat_id",[NSNumber numberWithLongLong:uid],@"user_id",query ?: @"",@"group_nick",nil]];
        return;
    }
    if(index==3) {
        NSNumber *who=detailNavigation?detailUser:quickPeer;
        if(who) [self request:@"friends.remark" params:[NSDictionary dictionaryWithObjectsAndKeys:who,@"friend_user_id",query ?: @"",@"remark",nil]];
        return;
    }
    if(![self requestInboxVisible])return;
    contactGeneration=detailGeneration;
    [detailUser release]; detailUser=nil;
    [detailGroup release]; detailGroup=nil;
    if(index==0) {
        for(NSString *key in profiles) {
            NSDictionary *person=[profiles objectForKey:key];
            NSString *name=field(person,@"username"), *code=field(person,@"uid_code");
            if(![key isEqual:query] && (!name || [name caseInsensitiveCompare:query]!=NSOrderedSame) && (!code || [code caseInsensitiveCompare:query]!=NSOrderedSame)) continue;
            long long identifier=[key longLongValue];
            if(identifier>0) { [self pushRequestResult]; [self openUserDetail:[NSNumber numberWithLongLong:identifier]]; return; }
        }
        [self request:@"users.profile" params:[NSDictionary dictionaryWithObject:query forKey:@"q"]];
        contactAlertRequest=activeRequest;
    } else if(index==1) {
        NSScanner *scanner=[NSScanner scannerWithString:query]; long long cid=0;
        if(![scanner scanLongLong:&cid] || ![scanner isAtEnd] || cid<=0) {
            cid=0;
            for(NSDictionary *row in [self cachedDialogs]) {
                if(number([row objectForKey:@"type"])!=2 || ![field(row,@"title") isEqual:query]) continue;
                if(cid>0) { [self notify:OCT(@"有多个同名群聊",@"Multiple matches") message:OCT(@"请用群号查找。",@"Use the group ID.")]; return; }
                cid=number([row objectForKey:@"chat_id"]);
            }
            if(cid<=0) { [self notify:OCT(@"请用群号查找陌生群",@"Enter the group ID") message:nil]; return; }
        }
        NSNumber *identifier=[NSNumber numberWithLongLong:cid];
        if([[NSFileManager defaultManager] fileExistsAtPath:[self detailPath:@"group" identifier:identifier]]) {
            [detailGroup release]; detailGroup=[identifier retain];
            [self pushRequestResult]; [self renderDetail];
        } else {
            [self request:@"chats.preview" params:[NSDictionary dictionaryWithObject:identifier forKey:@"chat_id"]];
            contactAlertRequest=activeRequest;
        }
    } else {
        [self request:@"chats.createGroup" params:[NSDictionary dictionaryWithObjectsAndKeys:query,@"title",[NSArray array],@"member_ids",nil]];
        contactAlertRequest=activeRequest;
    }
}
- (NSString *)videoInbox {
    return [[OCDataRoot() stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:@"Videos"];
}
- (NSString *)fileInbox {
    return [[OCDataRoot() stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:@"Files"];
}
- (void)openVideoFiles {
    if(!chat || busy)return;
    [self presentDetail];
    detailPage.title=OCT(@"视频与文件",@"Videos & files");
    detailPage.navigationItem.titleView=[self attachmentTabs:OCT(@"视频",@"Video") other:OCT(@"文件",@"Files") action:@selector(switchFiles:)];
    [self showLocalAttachments:NO];
    if(tabletLayout)[self commitConversationTransition];
}
- (void)switchFiles:(UISegmentedControl *)control {
    if(chat && detailPage.navigationItem.titleView==control)[self showLocalAttachments:control.selectedSegmentIndex==1];
}
- (NSArray *)localAttachments:(BOOL)files {
    NSString *folder=files?[self fileInbox]:[self videoInbox];
    NSFileManager *fm=[NSFileManager defaultManager];
    [fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    NSMutableArray *local=[NSMutableArray array];
    for(NSString *name in [[fm contentsOfDirectoryAtPath:folder error:NULL] sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)]) {
        NSString *ext=movieExtension([NSDictionary dictionaryWithObjectsAndKeys:name,@"filename",[NSNumber numberWithInt:4],@"type",nil]);
        if(!files && !ext && ![[[name pathExtension] lowercaseString] isEqual:@"m4a"] && ![[[name pathExtension] lowercaseString] isEqual:@"aac"]) continue;
        NSString *path=[folder stringByAppendingPathComponent:name];
        NSDictionary *attrs=[fm attributesOfItemAtPath:path error:NULL];
        if(![[attrs fileType] isEqual:NSFileTypeRegular] || [attrs fileSize]>8*1024*1024 || ![attrs fileSize]) continue;
        [local addObject:[NSDictionary dictionaryWithObjectsAndKeys:name,@"title",fileSize([attrs fileSize]),@"preview",files?@"sendLocalFile":@"sendLocalMovie",@"action",name,@"id",nil]];
    }
    return local;
}
- (void)showLocalAttachments:(BOOL)files {
    [detailPage.tableView setContentOffset:CGPointZero animated:NO];
    [detailRows setArray:[self localAttachments:files]];
    detailPage.tableView.tableHeaderView=backgroundHint(files?OCT(@"请将文件放入 Documents/Files\n每个文件最大 8 MB",@"Put files in Documents/Files\nMax 8 MB each"):OCT(@"请将视频或 M4A、AAC 音频放入\nDocuments/Videos，每个文件最大 8 MB",@"Put video or M4A/AAC in\nDocuments/Videos · Max 8 MB each"));
    [detailPage.tableView reloadData];
}
#include "PacketDetails.inc"
- (void)openPacketComposer {
    if(!chat || busy || detailNavigation) return;
    [self presentDetail];
    detailPage.title=OCT(@"发红包",@"Send red packet");
    detailPage.pageAction=[[[UIBarButtonItem alloc] initWithTitle:OCT(@"下一步",@"Next") style:UIBarButtonItemStyleDone target:self action:@selector(reviewPacket)] autorelease];
    UIView *form=[[[UIView alloc] initWithFrame:CGRectMake(0,0,320,194)] autorelease];
    packetTitle=input(CGRectMake(15,14,290,34),OCT(@"祝福语（选填）",@"Greeting (optional)"));
    packetTitle.text=OCT(@"恭喜发财",@"Good luck");
    packetTitle.clearButtonMode=UITextFieldViewModeWhileEditing;
    packetAmount=input(CGRectMake(15,60,290,34),OCT(@"总金额（旧币）",@"Total coins"));
    packetAmount.keyboardType=UIKeyboardTypeNumberPad;
    [form addSubview:packetTitle]; [form addSubview:packetAmount];
    packetCount=nil;
    if(number([activeDialog objectForKey:@"type"])==2) {
        packetCount=input(CGRectMake(15,106,290,34),OCT(@"红包份数",@"Shares"));
        packetCount.keyboardType=UIKeyboardTypeNumberPad;
        [form addSubview:packetCount];
    }
    detailPage.tableView.tableHeaderView=centeredPanel(form);
    [detailPage.tableView reloadData];
    if(tabletLayout)[self commitConversationTransition];
}
- (void)reviewPacket {
    long long amount=[packetAmount.text longLongValue], count=packetCount?[packetCount.text longLongValue]:1;
    if(amount<=0 || count<=0 || count>amount) { [self notify:OCT(@"金额和份数必须是正整数，且金额不少于份数",@"Use positive integers and at least one coin per share.") message:nil]; return; }
    NSString *title=[packetTitle.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [pendingPacket release];
    pendingPacket=[[NSDictionary alloc] initWithObjectsAndKeys:chat,@"chat_id",
        [NSNumber numberWithLongLong:amount],@"total_amount",[NSNumber numberWithLongLong:count],@"total_count",
        [title length]?title:OCT(@"恭喜发财",@"Good luck"),@"title",nil];
    [detailPage.view endEditing:YES];
    [self closeDetail];
    [self confirm:[NSString stringWithFormat:OCT(@"确认发送 %lld 旧币，共 %lld 份？",@"Send %lld coins in %lld shares?"),amount,count] action:OCT(@"发送红包",@"Send red packet") tag:47];
}
- (void)chooseAttachment:(NSString *)action {
    if(!chat) return;
    if([action isEqual:OCT(@"图片与表情",@"Photos & stickers")]) [self openFreshAlbum];
    else if([action isEqual:OCT(@"视频与文件",@"Videos & files")]) [self openVideoFiles];
    else if([action isEqual:OCT(@"分享名片",@"Share card")]) [self openCardPicker];
    else if([action isEqual:OCT(@"发红包",@"Send red packet")]) [self openPacketComposer];
    else if([action isEqual:OCT(@"粘贴消息",@"Paste")]) { [self pasteIntoComposer]; [self composerBecomeFirstResponder]; }
}
- (void)actionSheet:(UIActionSheet *)sheet willDismissWithButtonIndex:(NSInteger)index {
    if(sheet==dismissibleChatSheet)sheetClosing=YES;
}
- (void)actionSheet:(UIActionSheet *)sheet didDismissWithButtonIndex:(NSInteger)index {
    if(sheet!=dismissibleChatSheet)return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(cancelChatSheetFromOutside:) object:sheet];
    [dismissibleChatSheet autorelease]; dismissibleChatSheet=nil;
    outsideSheetTouch=nil;sheetClosing=NO;
    BOOL chosen=OCSheetChoice(index,sheet.numberOfButtons,sheet.cancelButtonIndex);
    if(!chosen)index=-1;
    if(sheet.tag==776){
        if(index<0 || reportGeneration!=historyGeneration || !selectedMessages){[self resetReportPicker];return;}
        NSUInteger pos=reportOffset+(NSUInteger)index;
        if(index==4 && pos<[reportChoices count]){[self chooseReportSenderFrom:pos];return;}
        if(pos<[reportChoices count])[self reportChoice:[reportChoices objectAtIndex:pos]];
        [self resetReportPicker];return;
    }
    if(sheet.tag==775){
        [self clearMenuHighlight];chatTapConsumed=NO;
        if(index==1){
            [self confirm:OCT(@"删除这条未发出的本机消息？",@"Discard this unsent message?") action:OCT(@"删除",@"Delete") tag:774];
        }else [self resolvePending:index==0?1:0];
        return;
    }
    if(sheet.tag==12 || sheet.tag==14) {
        [self clearMenuHighlight];chatTapConsumed=NO;
        if(sheet.tag==12){
            // The native sheet has finished dismissing, so confirmations can safely appear.
            if(chosen)[self handleMessageChoice:sheet index:index];
            else{[heldMessage release];heldMessage=nil;}
            return;
        }
    }
    if(sheet.tag==68){
        long long target=pendingAudienceID;pendingAudienceID=0;
        if(index<0 || index>2 || index==sheet.cancelButtonIndex || !showingMoments || !target || number(displayedMoment)!=target || detailNavigation.topViewController!=detailPage)return;
        NSDictionary *post=postWithID([self currentMoments],target);
        if(!ownMoment(post,uid) || index==momentAudience([post objectForKey:@"visibility"]))return;
        if(busy){[self showMediaNotice:OCT(@"请稍后重试",@"Try again shortly")];return;}
        NSMutableDictionary *params=[NSMutableDictionary dictionaryWithDictionary:[self momentParams:displayedMoment]];
        [params setObject:[NSNumber numberWithInteger:index] forKey:@"visibility"];
        [self request:@"moments.setVisibility" params:params];return;
    }
    if(sheet.tag==15) attachmentMenuOpen=NO;
    if(sheet.tag==67){
        if(index==0 || index==1){
            if(!saveInterface(@"english",[NSNumber numberWithBool:index==1]))[self notify:OCT(@"设置保存失败",@"Cannot save settings") message:nil];
            else [self notify:@"语言 / Language" message:@"重新打开旧聊后生效。\nReopen OldChat to apply."];
        }
        return;
    }
    if(sheet.tag==66){if(index>=0 && index==sheet.destructiveButtonIndex)[self removeFavorite];return;}
    if(sheet.tag==64){
        if(index<0 || index==sheet.cancelButtonIndex || ![adminGroup isEqual:detailGroup]){[self resetAdminPicker];return;}
        adminTask=[[sheet buttonTitleAtIndex:index] copy];
        if([adminTask isEqual:OCT(@"查看个人主页",@"View profile")]){
            NSNumber *who=[[chosenMember retain] autorelease];[self resetAdminPicker];
            [detailOriginGroup release];detailOriginGroup=[detailGroup retain];[self openUserDetail:who];
        }else if(![self validMemberAction]){[self resetAdminPicker];[self notify:OCT(@"请稍后重试",@"Try again later") message:nil];}
        else if([adminTask isEqual:OCT(@"禁言或解除禁言",@"Mute or unmute")])[self openContactForm:[NSNumber numberWithInt:9]];
        else [self confirmAdminAction:nil];
        return;
    }
    if(sheet.tag==62){
        if(!showingSearch)return;
        if(index<0 || index>3 || index==sheet.cancelButtonIndex){[self quickFilter:0];return;}
        static int days[]={1,7,30,90};searchDays=days[index];[self startMessageSearch];return;
    }
    if(index<0 || index==sheet.cancelButtonIndex) return;
    if(sheet.tag==14) { if(index<4) [self chooseDialogAction:dialogActions[index]]; }
    else if(sheet.tag==15) [self chooseAttachment:[sheet buttonTitleAtIndex:index]];
    else if(sheet.tag==11) [self openContactForm:[NSNumber numberWithInteger:index]];
}
- (void)handleMessageChoice:(UIActionSheet *)sheet index:(NSInteger)index {
    if(index==sheet.cancelButtonIndex || index<0) return;
    if(sheet.tag==14) return;
    if(sheet.tag==12 && heldMessage && chat) {
        // The destructive index varies for notices and received messages.
        if(index==sheet.destructiveButtonIndex){[self confirmLocalRemoval];return;}
        if(index==1) {
            [self applyComposerReply:heldMessage];
        } else if(index==2) {
            NSString *value=bodyText(heldMessage);
            Class pasteboard=NSClassFromString(@"UIPasteboard");
            if(pasteboard) [[pasteboard performSelector:@selector(generalPasteboard)] performSelector:@selector(setString:) withObject:value];
            [localClipboard release]; localClipboard=[value copy];
            [self notify:pasteboard?OCT(@"已复制",@"Copied"):OCT(@"已复制到旧聊",@"Copied to OldChat") message:nil];
        } else if(index==0) {
            [self startMessageSelection];
        } else if(index==3 && number(messageSender(heldMessage))==uid) {
            UIAlertView *alert=[[UIAlertView alloc] initWithTitle:OCT(@"撤回消息",@"Recall message") message:OCT(@"其他成员将看到撤回提示。",@"Others will see a recall notice.") delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:OCT(@"撤回",@"Recall"),nil];
            alert.tag=21; [alert show]; [alert release];
        }
    }
}
- (BOOL)hiddenChatMessage:(NSDictionary *)row {
    if(number([row objectForKey:@"local_removed"]))return YES;
    if(!chat || number([activeDialog objectForKey:@"type"])!=2)return NO;
    if(!personVisibility || personVisibilityUID!=uid)[self personOptions:nil];
    if(![personVisibility count])return NO;
    id sender=messageSender(row);
    return number(sender)>0 && number([[self personOptions:sender] objectForKey:@"hideGroupMessages"])!=0;
}
- (void)changeProfileSetting:(UISwitch *)control {
    UITableView *list=detailPage.tableView;
    CGPoint point=[control convertPoint:CGPointMake(CGRectGetMidX(control.bounds),CGRectGetMidY(control.bounds)) toView:list];
    NSDictionary *entry=[self detailEntryAtPath:[list indexPathForRowAtPoint:point]];
    NSString *key=field(entry,@"setting");
    NSNumber *identifier=[entry objectForKey:@"id"];
    if(!key || number(identifier)<=0) return;
    NSNumber *value=[NSNumber numberWithBool:control.on];
    if([key isEqual:@"disableMotion"]){
        if(!saveInterface(key,value)){control.on=!control.on;[self notify:OCT(@"设置保存失败",@"Cannot save settings") message:nil];return;}
        ocMotion=!control.on;[UIView setAnimationsEnabled:ocMotion];
        [self renderGeneral];return;
    }
    if([key isEqual:@"keepPadPortraitSidebar"]){
        if(!saveInterface(key,value)){control.on=!control.on;[self notify:OCT(@"设置保存失败",@"Cannot save settings") message:nil];return;}
#if OC_MODERN_SDK
        BOOL wasSplitPad=[self splitPad] && login.hidden;
        OCPadKeepPortraitSidebar=tabletLayout && control.on;
        // Keep the live switch and its cell attached throughout the resize.
        NSUInteger index=[detailRows indexOfObjectIdenticalTo:entry];
        if(index!=NSNotFound){
            NSMutableDictionary *updated=[NSMutableDictionary dictionaryWithDictionary:entry];
            [updated setObject:value forKey:@"enabled"];
            [detailRows replaceObjectAtIndex:index withObject:updated];
        }
        [self animatePadPortraitLayoutChangeFromSplit:wasSplitPad];
#endif
        return;
    }
    if([detailPage.title isEqual:OCT(@"消息通知",@"Notifications")]){
        NSMutableDictionary *policy=[NSMutableDictionary dictionaryWithDictionary:[self notificationOptions] ?: [NSDictionary dictionary]];
        [policy setObject:value forKey:key];
        [self finishService:@"!notifications" result:policy params:nil];[self renderNotifications];return;
    }
    if(busy){[control setOn:!control.on animated:ocMotion];return;}
    if([key isEqual:@"global_mute"] || [key isEqual:@"join_approval"] || [key isEqual:@"discoverable"]){
        if(![identifier isEqual:detailGroup])return;
        control.enabled=NO;
        [self request:@"chats.updateGroup" params:[NSDictionary dictionaryWithObjectsAndKeys:identifier,@"chat_id",value,key,nil]];return;
    }
    if([key isEqual:@"muted"]) {
        [self request:@"dialogs.setSettings" params:[NSDictionary dictionaryWithObjectsAndKeys:identifier,@"chat_id",value,@"muted",[NSNumber numberWithInt:0],@"mute_until",nil]];
    } else if([key isEqual:@"pinned"]) {
        NSMutableDictionary *state=[NSMutableDictionary dictionaryWithDictionary:[self dialogPreference:identifier]];
        [state setObject:value forKey:key];
        if(saveCache(state,[self detailPath:@"dialog" identifier:identifier])) {
            [dialogPreferences setObject:state forKey:[identifier description]];
            [self updateVisibleDialogs];
        } else [control setOn:!control.on animated:ocMotion];
    } else {
        NSDictionary *previous=[self personOptions:identifier];
        NSMutableDictionary *before=[NSMutableDictionary dictionaryWithDictionary:personVisibility];
        NSMutableDictionary *options=[NSMutableDictionary dictionaryWithDictionary:previous ?: [NSDictionary dictionary]];
        [options setObject:value forKey:key];
        [personVisibility setObject:options forKey:[identifier description]];
        if(!saveCache(personVisibility,[self detailPath:@"person-visibility" identifier:[NSNumber numberWithInt:0]])) {
            [personVisibility setDictionary:before]; [control setOn:!control.on animated:ocMotion];
        } else if(chat && [key isEqual:@"hideGroupMessages"]){stampReady=0;[self reloadTable];}
    }
}
- (NSDictionary *)presentationForCard:(NSDictionary *)row {
    NSNumber *seq=[row objectForKey:@"seq"];
    if(!cardCache) cardCache=[[NSMutableDictionary alloc] init];
    NSArray *cached=seq?[cardCache objectForKey:seq]:nil;
    if(cached && [cached objectAtIndex:0]==row) return [cached objectAtIndex:1];
    NSString *body=field(row,@"body");
    cJSON *root=body?cJSON_Parse([body UTF8String]):NULL;
    if(number([row objectForKey:@"type"])==8) {
        cJSON *mini=cJSON_GetObjectItemCaseSensitive(root,"miniapp");
        if(!mini)mini=root;
        NSDictionary *info=record([row objectForKey:@"miniapp"]);
        NSString *key=jsonLabel(mini,"app_id") ?: field(info,@"app_id") ?: @"";
        NSString *title=jsonLabel(mini,"title") ?: jsonLabel(mini,"name") ?: field(info,@"title") ?: OCT(@"小程序",@"Mini apps");
        NSDictionary *model=[NSDictionary dictionaryWithObjectsAndKeys:key,@"app_id",title,@"name",OCT(@"旧聊小程序",@"OldChat mini app"),@"caption",nil];
        cJSON_Delete(root);
        if(seq){ if([cardCache count]>=128)[cardCache removeAllObjects];[cardCache setObject:[NSArray arrayWithObjects:row,model,nil] forKey:seq]; }
        return model;
    }
    cJSON *card=cJSON_GetObjectItemCaseSensitive(root,"card");
    NSString *kind=jsonLabel(card,"kind");
    BOOL invite=[kind isEqual:@"group_invite"];
    BOOL group=invite || [kind isEqual:@"group"] || jsonInteger(card,"chat_id")>0;
    NSString *name=jsonLabel(card,"name") ?: jsonLabel(card,"nickname") ?: jsonLabel(card,"title") ?: jsonLabel(card,"group_name");
    NSString *raw=jsonLabel(card,"id") ?: jsonLabel(card,group?"chat_id":"user_id");
    long long target=jsonInteger(card,group?"chat_id":"user_id");
    if(target<=0)target=jsonInteger(card,"id");
    NSNumber *identifier=[NSNumber numberWithLongLong:target>0?target:number(raw)];
    NSDictionary *person=group?nil:(number(identifier)>0?[profiles objectForKey:[identifier description]]:nil);
    NSString *url=jsonLabel(card,"avatar") ?: jsonLabel(card,"avatar_url");
    NSNumber *media=[NSNumber numberWithLongLong:mediaID(person,@"avatar_media_id",@"avatar_url")];
    if(number(media)<=0 && [url length]) media=[NSNumber numberWithLongLong:mediaID([NSDictionary dictionaryWithObject:url forKey:@"url"],@"id",@"url")];
    NSDictionary *model=[NSDictionary dictionaryWithObjectsAndKeys:invite?OCT(@"群邀请",@"Group invite"):(group?OCT(@"群聊名片",@"Group card"):OCT(@"用户名片",@"Contact card")),@"label",
        name ?: field(person,@"nickname") ?: field(person,@"username") ?: (group?OCT(@"群聊",@"Groups"):OCT(@"用户",@"User")),@"name",
        identifier,@"id",media,@"avatar",[NSNumber numberWithBool:group],@"group",nil];
    cJSON_Delete(root);
    if(seq) {
        if([cardCache count]>=128 && !cached) [cardCache removeAllObjects];
        [cardCache setObject:[NSArray arrayWithObjects:row,model,nil] forKey:seq];
    }
    return model;
}
// Use one foreground per reused cell. Only the emblem is sampled from the old artwork.
static UIImage *cardEmblem(NSString *art) {
    if([art isEqual:@"Applet"])return componentArt(@"MiniSeal.png");
    if(!emblemCache)emblemCache=[[NSMutableDictionary alloc] init];
    NSMutableDictionary *icons=emblemCache;
    UIImage *icon=[icons objectForKey:art];if(icon)return icon;
    UIImage *source=componentArt([art stringByAppendingString:@"In.png"]);
    if(!source)return nil;
    BOOL packet=[art isEqual:@"Packet"], document=[art isEqual:@"Document"];
    UIGraphicsBeginImageContext(CGSizeMake(54,54));
    CGContextRef ctx=UIGraphicsGetCurrentContext();
    if(ctx){
        if(document){
            CGContextMoveToPoint(ctx,8,3);CGContextAddLineToPoint(ctx,34,3);CGContextAddLineToPoint(ctx,46,15);
            CGContextAddLineToPoint(ctx,46,52);CGContextAddLineToPoint(ctx,8,52);
        }else{
            CGFloat l=packet?4:6,r=packet?50:51,t=packet?2:3,b=packet?53:52;
            CGContextMoveToPoint(ctx,l+6,t);CGContextAddArcToPoint(ctx,r,t,r,b,6);
            CGContextAddArcToPoint(ctx,r,b,l,b,6);CGContextAddArcToPoint(ctx,l,b,l,t,6);
            CGContextAddArcToPoint(ctx,l,t,r,t,6);CGContextClosePath(ctx);
            if(!packet)for(int y=14;y<=38;y+=12)CGContextAddRect(ctx,CGRectMake(0,y,7,5));
        }
        CGContextClosePath(ctx);CGContextClip(ctx);
        [source drawAtPoint:CGPointMake(packet?-16:(document?-17:-15),-10)];
        icon=UIGraphicsGetImageFromCurrentImageContext();
    }
    UIGraphicsEndImageContext();
    if(icon)[icons setObject:icon forKey:art];
    return icon;
}
- (void)bindSpecialCard:(Bubble *)bubble art:(NSString *)art outgoing:(BOOL)outgoing title:(NSString *)title caption:(NSString *)caption {
    UIView *card=[bubble viewWithTag:355];
    if(!card){
        card=[[[UIView alloc] initWithFrame:CGRectZero] autorelease];card.tag=355;
        card.backgroundColor=[UIColor clearColor];card.userInteractionEnabled=NO;
        UIImageView *icon=[[[UIImageView alloc] initWithFrame:CGRectZero] autorelease];icon.tag=380;
        icon.contentMode=UIViewContentModeCenter;[card addSubview:icon];
        UILabel *heading=label(CGRectZero,15), *line=label(CGRectZero,12);
        heading.tag=381;line.tag=382;
        heading.font=[UIFont boldSystemFontOfSize:15];heading.lineBreakMode=UILineBreakModeMiddleTruncation;
        heading.adjustsFontSizeToFitWidth=YES;heading.minimumFontSize=11;
        [card addSubview:heading];[card addSubview:line];
        UIView *rule=[[[UIView alloc] initWithFrame:CGRectZero] autorelease];rule.tag=383;[card addSubview:rule];
        UILabel *arrow=label(CGRectZero,25);arrow.tag=387;arrow.text=@"›";[card addSubview:arrow];
        [bubble addSubview:card];
    }
    card.frame=bubble.bounds;card.hidden=NO;
    BOOL dark=bubble.packet || darkFill[outgoing];
    CGFloat x=outgoing?68:74;
    UIImageView *icon=(UIImageView *)[card viewWithTag:380];
    icon.image=cardEmblem(art);icon.frame=CGRectMake(x-58,10,54,54);
    UILabel *heading=(UILabel *)[card viewWithTag:381],*line=(UILabel *)[card viewWithTag:382],*arrow=(UILabel *)[card viewWithTag:387];
    UIView *rule=[card viewWithTag:383];
    CGFloat textWidth=MAX(24,bubble.bounds.size.width-x-(outgoing?30:24));
    heading.frame=CGRectMake(x,12,textWidth,24);line.frame=CGRectMake(x,39,textWidth,20);
    rule.frame=CGRectMake(x,37,textWidth-2,1);arrow.frame=CGRectMake(x+textWidth+1,21,16,30);
    heading.textColor=bubble.packet?[UIColor colorWithRed:1 green:.97 blue:.80 alpha:1]:(bubbleInk[outgoing] ?: [UIColor blackColor]);
    line.textColor=arrow.textColor=[UIColor colorWithWhite:dark?1:0 alpha:.72];
    rule.backgroundColor=[UIColor colorWithWhite:dark?1:0 alpha:.18];
    heading.shadowColor=line.shadowColor=[UIColor colorWithWhite:dark?0:1 alpha:.52];
    heading.shadowOffset=line.shadowOffset=CGSizeMake(0,1);
    arrow.hidden=NO;
    line.lineBreakMode=UILineBreakModeTailTruncation;
    heading.text=readableEmoji(title);line.text=[art isEqual:@"Applet"]?OCT(@"旧聊小程序",@"OldChat mini app"):caption;
}
- (void)bindFileCard:(Bubble *)bubble row:(NSDictionary *)row outgoing:(BOOL)outgoing {
    long long size=number([row objectForKey:@"size"] ?: [row objectForKey:@"file_size"]);
    [self bindSpecialCard:bubble art:@"Document" outgoing:outgoing title:attachmentName(row)
        caption:size>0?[NSString stringWithFormat:OCT(@"文件 · %@",@"File · %@"),fileSize(size)]:OCT(@"文件 · 查看大小",@"File · Check size")];
}
- (void)bindPacketCard:(Bubble *)bubble row:(NSDictionary *)row outgoing:(BOOL)outgoing {
    NSString *body=field(row,@"body");
    cJSON *json=cJSON_Parse([body UTF8String] ?: "");
    NSString *title=jsonLabel(json,"title") ?: jsonLabel(json,"text") ?: field(row,@"title") ?: OCT(@"恭喜发财，大吉大利",@"Best wishes!");
    cJSON_Delete(json);
    [self bindSpecialCard:bubble art:@"Packet" outgoing:outgoing title:title caption:OCT(@"旧聊红包",@"OldChat red packet")];
}
- (void)showCardInBubble:(Bubble *)bubble row:(NSDictionary *)row outgoing:(BOOL)outgoing {
    NSDictionary *model=[self presentationForCard:row];
    [self bindSpecialCard:bubble art:[[model objectForKey:@"group"] boolValue]?@"Group":@"Person" outgoing:outgoing
        title:field(model,@"name") caption:field(model,@"label")];
}
- (void)openMessageCard:(NSDictionary *)row {
    NSDictionary *card=[self presentationForCard:row];
    NSNumber *identifier=[card objectForKey:@"id"];
    if(number(identifier)<=0) { [self notify:OCT(@"这张名片缺少编号",@"Card ID missing") message:nil]; return; }
    if([[card objectForKey:@"group"] boolValue]) {
        [detailGroup release]; detailGroup=[identifier retain];
        [self presentProfileRoot];
        if(![[NSFileManager defaultManager] fileExistsAtPath:[self detailPath:@"group" identifier:identifier]] && !busy)
            [self request:@"chats.preview" params:[NSDictionary dictionaryWithObject:identifier forKey:@"chat_id"]];
    } else [self openUserDetail:identifier];
}
- (NSString *)cardBody:(NSDictionary *)entry group:(BOOL)group {
    NSNumber *identifier=[entry objectForKey:@"id"];
    if(number(identifier)<=0) return nil;
    cJSON *json=cJSON_CreateObject();
    cJSON *card=cJSON_AddObjectToObject(json,"card");
    cJSON_AddStringToObject(card,"kind",group?"group":"user");
    cJSON_AddStringToObject(card,"id",[[identifier description] UTF8String]);
    cJSON_AddStringToObject(card,"name",[(field(entry,@"title") ?: @"") UTF8String]);
    NSString *avatar=field(entry,@"avatar_url");
    if(avatar) cJSON_AddStringToObject(card,"avatar",[avatar UTF8String]);
    char *encoded=cJSON_PrintUnformatted(json);
    NSString *body=encoded?[NSString stringWithUTF8String:encoded]:nil;
    free(encoded); cJSON_Delete(json);
    return body;
}
- (void)sendCard:(NSDictionary *)entry group:(BOOL)group {
    NSString *body=[self cardBody:entry group:group];
    if(!body || !chat) return;
    [self closeDetail];
    [self request:@"messages.send" params:[NSDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",[NSNumber numberWithInt:7],@"type",body,@"body",pendingID(),@"random_id",nil]];
}
- (void)startProfileShare {
    if(!detailNavigation || (!detailUser && !detailGroup)) return;
    NSDictionary *portrait=[detailRows count]?[detailRows objectAtIndex:0]:nil;
    NSNumber *identifier=detailUser ?: detailGroup;
    BOOL group=detailGroup!=nil;
    NSString *name=field(portrait,@"title") ?: (group?OCT(@"群聊",@"Groups"):OCT(@"用户",@"User"));
    NSString *avatar=nil;
    long long mid=number([portrait objectForKey:@"avatar"]);
    if(mid>0) avatar=[NSString stringWithFormat:@"ocmedia://pub/%lld/orig",mid];
    NSDictionary *entry=avatar?[NSDictionary dictionaryWithObjectsAndKeys:identifier,@"id",name,@"title",avatar,@"avatar_url",nil]:[NSDictionary dictionaryWithObjectsAndKeys:identifier,@"id",name,@"title",nil];
    NSString *body=[self cardBody:entry group:group];
    if(!body) return;
    [profileShareCard release]; profileShareCard=[[NSDictionary alloc] initWithObjectsAndKeys:body,@"body",nil];
    [self showDestinations:@"profileShareDestination"];
}
- (void)confirmClearProfileChat {
    if(!detailClearChat || busy) return;
    UIAlertView *alert=[[UIAlertView alloc] initWithTitle:OCT(@"删除聊天记录",@"Clear history") message:OCT(@"仅清除这个会话在本机的聊天缓存。再次同步时仍可从服务器读取。",@"Clear local history for this chat? Messages can sync again.") delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:OCT(@"清除",@"Clear"),nil];
    alert.tag=28; [alert show]; [alert release];
}
- (void)copyUID:(NSNumber *)identifier {
    if(number(identifier)<=0) return;
    NSString *value=[identifier description];
    Class pasteboard=NSClassFromString(@"UIPasteboard");
    id board=pasteboard?[pasteboard performSelector:@selector(generalPasteboard)]:nil;
    if([board respondsToSelector:@selector(setString:)]) [board performSelector:@selector(setString:) withObject:value];
    [localClipboard release]; localClipboard=[value copy];
    if(detailGroup && !detailUser){[self notify:board?OCT(@"群号已复制",@"Group ID copied"):OCT(@"群号已复制到旧聊",@"Group ID copied to OldChat") message:value];return;}
    [self notify:board?OCT(@"UID 已复制",@"UID copied"):OCT(@"UID 已复制到旧聊",@"UID copied to OldChat") message:value];
}
- (void)selectCurrentDetailRow:(NSDictionary *)entry {
    if(detailNavigation && !transitioningPage && (detailNavigation.topViewController==detailPage || searchParent) && [detailRows indexOfObjectIdenticalTo:entry]!=NSNotFound) [self selectDetailRow:entry];
}
- (void)selectDetailRow:(NSDictionary *)entry {
    [self saveDetailPosition];
    NSString *action=field(entry,@"action");
    NSNumber *identifier=[entry objectForKey:@"id"];
    if([action isEqual:@"momentReply"]){[self selectMomentReply:entry];return;}
    if([action isEqual:@"momentMini"]){[self service:@"app" title:field(entry,@"title") data:pair(@"app_id",[entry objectForKey:@"app_id"])];return;}
    if([action isEqual:@"copyProfileUID"]) { [self copyUID:identifier]; return; }
    if([self chooseSetting:action identifier:identifier])return;
    if([action isEqual:@"notificationPage"]){
        [self prepareSettingsChild:OCT(@"消息通知",@"Notifications")];[self renderNotifications];[self pushDetailChild];return;
    }
    if([entry objectForKey:@"editTitle"] && [[entry objectForKey:@"editTitle"] isEqual:detailGroup]){[self openContactForm:[NSNumber numberWithInt:7]];return;}
    if([action isEqual:@"editAnnouncement"]){[self openContactForm:[NSNumber numberWithInt:8]];return;}
    if([action hasPrefix:@"svc."]) {
        NSString *name=[action substringFromIndex:4];
        NSDictionary *data=nil;

        if([name isEqual:@"receipt"]) data=pair(@"report_id",identifier);
        if([name isEqual:@"blocks.add"]) data=pair(@"user_id",identifier);
        if([name isEqual:@"files"]) data=pair(@"chat_id",identifier);

        [self service:name title:field(entry,@"title") data:data]; return;
    }
    if([action isEqual:@"localDownloads"]) {
        [self service:@"downloads" title:OCT(@"已下载文件",@"Downloads") data:pair(@"account",[NSNumber numberWithLongLong:uid])]; return;
    }

    if([action isEqual:@"settingsAccounts"]) { [self showAccountChoices]; return; }
    if([action isEqual:@"clearTextStorage"] || [action isEqual:@"clearMediaStorage"]) {
        [self confirmStorageCategory:[action isEqual:@"clearTextStorage"]];
        return;
    }
    if([action isEqual:@"switchAccount"]) {
        [self selectAccountChoice:[identifier integerValue]];
        return;
    }
    if([action isEqual:@"titleCatalog"]) { [self openTitleCatalog]; return; }
    if([action isEqual:@"titleEntry"]) return;
    if([action isEqual:@"checkin"] || [action isEqual:@"balanceRefresh"]) {
        NSString *method=[action isEqual:@"checkin"]?@"me.checkin":@"users.me";
        [self request:method params:[NSDictionary dictionary]];
        return;
    }
    if([action isEqual:@"equipTitle"] && identifier) {
        [self request:@"titles.equip" params:[NSDictionary dictionaryWithObject:identifier forKey:@"title_id"]];
        return;
    }
    if(([action isEqual:@"sendLocalMovie"] || [action isEqual:@"sendLocalFile"]) && chat) {
        BOOL file=[action isEqual:@"sendLocalFile"];
        NSString *name=(NSString *)identifier;
        NSString *path=[(file?[self fileInbox]:[self videoInbox]) stringByAppendingPathComponent:name];
        NSString *ext=[[name pathExtension] lowercaseString];
        BOOL voice=!file && ([ext isEqual:@"m4a"] || [ext isEqual:@"aac"]);
        NSString *mime=file?@"application/octet-stream":voice?([ext isEqual:@"aac"]?@"audio/aac":@"audio/mp4"):
            ([ext isEqual:@"mov"]?@"video/quicktime":([ext isEqual:@"3gp"]?@"video/3gpp":@"video/mp4"));
        NSDictionary *params=[NSDictionary dictionaryWithObjectsAndKeys:chat,@"chat_id",path,@"source",name,@"filename",mime,@"mime",[NSNumber numberWithLongLong:uid],@"uid",
            [NSNumber numberWithInt:voice?3:4],@"type",pendingID(),@"random_id",nil];
        [self closeDetail];
        [self queueChatItem:params];
        return;
    }
    if(([action isEqual:@"user"] || [action isEqual:@"momentAuthor"]) && showingMoments) {
        if(number(identifier)<=0) return;
        if(transitioningPage || detailNavigation.topViewController!=detailPage || !token || leavingChat)return;
        [momentComment resignFirstResponder];
        momentAuthorReturnOffset=detailPage.tableView.contentOffset;
        [self leaveCommentBar];
        [self prepareDetailChild:OCT(@"用户资料",@"Profile")];detailPage.momentRoute=3;detailPage.returnAction=@selector(returnToMomentFromAuthor);
        [detailOriginGroup release]; detailOriginGroup=nil;
        showingMoments=NO; momentAuthorDetail=YES;
        [self openUserDetail:identifier];
        [self pushDetailChild];
        return;
    }
    if([action isEqual:@"quickSearch"]) { if(!number(identifier))searchLoading=NO; if(!searchLoading)[self quickFilter:number(identifier)]; return; }
    if(showingSearch && [action isEqual:@"memberUser"]) {
        [memberSearch resignFirstResponder];
        searchSender=[identifier retain];senderCaption=[[NSString stringWithFormat:OCT(@"成员：%@",@"Member: %@"),field(entry,@"title") ?: [identifier description]] copy];
        [self finishMemberPicker];
        [self startMessageSearch];return;
    }
    if([action isEqual:@"members"]) {
        if(groupParent || detailNavigation.topViewController!=detailPage || !detailGroup)return;
        [self leavePositionedDetail];
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshDetail) object:nil];
        [self stopListMotion:detailPage.tableView];
        groupParent=detailPage;groupParentRows=detailRows;
        [groupParent pauseRows];
        detailPage=[[OldChatDetailPage alloc] init];detailRows=[[NSMutableArray alloc] init];
        detailPage.tableView.dataSource=self;detailPage.tableView.delegate=self;
        detailPage.pageAction=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refreshDetailPage)] autorelease];
        detailPage.returnAction=@selector(backToGroupDetail);
        [self openMembers];[self pushDetailChild];return;
    }
    if([action isEqual:@"moreMembers"]) { [self loadMoreMembers]; return; }
    if([action isEqual:@"user"] || [action isEqual:@"memberUser"]) {
        [memberSearch resignFirstResponder];
        if([action isEqual:@"memberUser"] && [self showMemberActions:entry])return;
        [detailOriginGroup release]; detailOriginGroup=[detailGroup retain];
        [self openUserDetail:identifier];
        return;
    }
    if(busy || ![action length]) return;
    if([action isEqual:@"sendUserCard"] || [action isEqual:@"sendGroupCard"]) { [self sendCard:entry group:[action isEqual:@"sendGroupCard"]]; return; }

    if([action isEqual:@"profileShare"]) { [self startProfileShare]; return; }
    if([action isEqual:@"miniDestination"] || [action isEqual:@"profileShareDestination"]) {
        if(!identifier || number(identifier)<=0)return;
        NSString *body=[profileShareCard objectForKey:@"body"];
        if(body) [self request:@"messages.send" params:[NSDictionary dictionaryWithObjectsAndKeys:identifier,@"chat_id",[NSNumber numberWithInt:[action isEqual:@"miniDestination"]?8:7],@"type",body,@"body",pendingID(),@"random_id",[NSNumber numberWithBool:YES],@"local_profile_share",nil]];
        return;
    }

    if([action isEqual:@"reportGroup"] || [action isEqual:@"reportUser"]) {
        [self openReport:identifier type:[action isEqual:@"reportGroup"]?@"group":@"user"]; return;
    }
    if([action isEqual:@"groupNick"]) { [self openContactForm:[NSNumber numberWithInt:4]]; return; }
    if([action isEqual:@"invite"]) { [self showDestinations:@"inviteToGroup"]; return; }
    if([action isEqual:@"inviteToGroup"] && detailGroup) {
        if(!identifier || number(identifier)<=0)return;
        [self request:@"chats.invite" params:[NSDictionary dictionaryWithObjectsAndKeys:detailGroup,@"chat_id",[NSArray arrayWithObject:identifier],@"user_ids",nil]]; return;
    }
    if([action isEqual:@"enterGroup"]) {
        if(!identifier || number(identifier)<=0)return;
        NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"group" identifier:identifier]];
        NSMutableDictionary *dialog=[NSMutableDictionary dictionaryWithDictionary:[info objectForKey:@"chat"] ?: [NSDictionary dictionary]];
        [dialog setObject:identifier forKey:@"chat_id"];
        [dialog setObject:[NSNumber numberWithInt:2] forKey:@"type"];
        [self openDialogFromDetail:dialog]; return;
    }
    if([action isEqual:@"searchMessages"]) { [self openMessageSearch]; return; }
    if([action isEqual:@"remoteSearch"] && searchParams) { [self fetchMoreSearchResults]; return; }
    if([action isEqual:@"jumpSearch"]) {
        if(!identifier || number(identifier)<=0)return;
        if(!chat) return;
        NSArray *jump=[NSArray arrayWithObjects:chat,identifier,[NSNumber numberWithUnsignedInteger:historyGeneration],nil];
        [self closeDetail];
        [self performSelector:@selector(jumpFromSearch:) withObject:jump afterDelay:.38];
        return;
    }
    if([action isEqual:@"forwardImage"]) { [self showMomentPhoto:identifier]; return; }
    if([action isEqual:@"forwardText"] && (heldMessage || [forwardBundleRows count])) {
        if(!identifier || number(identifier)<=0)return;
        NSString *rawBody=field(heldMessage,@"body");
        NSString *value=[forwardBundleRows count]?[self encodedForward]:(rawBody ?: bodyText(heldMessage));
        if(!value) return;
        NSNumber *type=[NSNumber numberWithLongLong:[forwardBundleRows count]?1:MAX(1,number([heldMessage objectForKey:@"type"]))];
        NSMutableDictionary *out=[NSMutableDictionary dictionaryWithObjectsAndKeys:identifier,@"chat_id",value,@"text",value,@"body",type,@"type",pendingID(),@"random_id",[NSNumber numberWithBool:YES],@"local_forward",nil];
        id mid=[heldMessage objectForKey:@"media_id"];
        if(mid && ![forwardBundleRows count] && number(type)!=7 && number(type)!=8 && number(mid)>0) [out setObject:[NSArray arrayWithObject:mid] forKey:@"forward_media_ids"];
        [self request:@"messages.send" params:out]; return;
    }
    if([self selectMomentAction:action identifier:identifier]) return;
    if([action isEqual:@"remark"]) [self openContactForm:[NSNumber numberWithInt:3]];
    else if([action isEqual:@"add"]) {
        [self openFriendVerification:identifier];
    } else if([action isEqual:@"message"]) {
        if(!identifier || number(identifier)<=0)return;
        NSDictionary *contact=[[self contactForUser:identifier] retain];
        NSNumber *peer=[identifier retain];
        BOOL current=chat && number([activeDialog objectForKey:@"peer_user_id"])==number(peer);
        if(!current) {
            if(number([contact objectForKey:@"chat_id"])>0) {
                [self openDialogFromDetail:contact];
            } else [self request:@"chats.openDirect" params:[NSDictionary dictionaryWithObject:peer forKey:@"peer_user_id"]];
        } else [self closeDetail];
        [contact release]; [peer release];
    }
}
- (void)stopListMotion:(UITableView *)list {
    if(!list) return;
    CGFloat limit=MAX(0,list.contentSize.height-list.bounds.size.height+list.contentInset.bottom);
    CGFloat y=MAX(0,MIN(list.contentOffset.y,limit));
    if(list.decelerating || list.dragging || list.contentOffset.y!=y || list.contentOffset.x!=0)
        [list setContentOffset:CGPointMake(0,y) animated:NO];
}
- (UIView *)conversationHost {
#if OC_MODERN_SDK
    if(OCUsesDetailPane(tabletLayout,login.hidden,screen.bounds.size.width,screen.bounds.size.height))
        return padStage; // The stationary parent clips both halves of the push.
#endif
    return screen;
}
- (void)beginConversationTransition:(BOOL)entering {
    [self beginLayerTransition:[self conversationHost] entering:entering];
}
- (void)beginLayerTransition:(UIView *)view entering:(BOOL)entering {
    if(changingMaster || !ocMotion || transitioningPage || !view.window)return;
#if OC_MODERN_SDK
    if(tabletLayout && padRotating)return;
    if([self splitPad] && login.hidden && !OCPadCanAnimate(screen,padPane,padStage,view))return;
#endif
    if(view!=[self conversationHost])[self stopListMotion:detailPage.tableView];
    else if(chat || view==screen)[self stopListMotion:table];
    transitioningPage=conversationTransition=transitionOpen=YES;
    liveTransitionView=[view retain];
    liveTransitionView.userInteractionEnabled=NO;
    navCaptureStart=navCaptureEnd=[NSDate timeIntervalSinceReferenceDate];
    [CATransaction begin];
    [CATransaction setValue:(id)kCFBooleanTrue forKey:kCATransactionDisableActions];
    CATransition *slide=[CATransition animation];
    slide.type=kCATransitionPush;
    slide.subtype=entering?kCATransitionFromRight:kCATransitionFromLeft;
    slide.duration=OCRootSlideMS/1000.0;
    slide.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    slide.removedOnCompletion=YES;
    [view.layer addAnimation:slide forKey:@"oldChatNavigation"];
}
- (void)commitConversationTransition {
    if(tabletLayout && detailOverlay && !slidingOut)[self syncPadReturn];
    if(!transitionOpen)return;
    [liveTransitionView layoutIfNeeded];
    navAnimationStart=[NSDate timeIntervalSinceReferenceDate];
    transitionOpen=NO;
    [CATransaction commit];
    [self performSelector:@selector(finishConversationTransition) withObject:nil afterDelay:(OCRootSlideMS+20)/1000.0];
}
- (void)finishConversationTransition {
    if(!conversationTransition)return;
    if(transitionOpen)[self commitConversationTransition];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(finishConversationTransition) object:nil];
    conversationTransition=transitioningPage=NO;
    [liveTransitionView.layer removeAnimationForKey:@"oldChatNavigation"];
    liveTransitionView.userInteractionEnabled=YES;
    if(slidingOut)[self dismissDetailAnimated:NO];
    if(liveTransitionView==screen && !chat && !detailOverlay) {
        [table.layer removeAnimationForKey:@"bounds"];
        [table.layer removeAnimationForKey:@"position"];
        [self stopListMotion:table];
        [screen setNeedsLayout]; [screen layoutIfNeeded]; [table setNeedsDisplay];
    }
    [liveTransitionView release]; liveTransitionView=nil;
#if OC_MODERN_SDK
    if(tabletLayout && padSheet && detailOverlay){[self layoutPadOverlay];[self recordPadGeometry];}
#endif
    [self scheduleMedia];
    [self recordNavigationTiming];
}
- (void)recordNavigationTiming {
    NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
    if(navCaptureStart>0 && navCaptureEnd>=navCaptureStart && navAnimationStart>=navCaptureEnd) {
        NSTimeInterval capture=(navCaptureEnd-navCaptureStart)*1000;
        NSTimeInterval prep=(navAnimationStart-navCaptureEnd)*1000;
        NSTimeInterval animation=(now-navAnimationStart)*1000;
        navSamples++;
        navCaptureSum+=capture; navCapturePeak=MAX(navCapturePeak,capture);
        navPrepSum+=prep; navPrepPeak=MAX(navPrepPeak,prep);
        navAnimationSum+=animation; navAnimationPeak=MAX(navAnimationPeak,animation);
        if(navSamples==1 || navSamples%4==0) [self performSelector:@selector(writeNavigationTiming) withObject:nil afterDelay:.3];
    }
    navCaptureStart=navCaptureEnd=navAnimationStart=0;
}
#if OC_TARGET == 200
- (void)checkLegacyReturn {
    if(chat || table.hidden || !table.window) return;
    ++legacyTableExits;
    legacyMainTables=legacyVisibleChatRows=0;
    for(UIView *view in screen.subviews){
        if(![view isKindOfClass:[UITableView class]] || view.hidden) continue;
        ++legacyMainTables;
        for(UITableViewCell *cell in [(UITableView *)view visibleCells])
            if([cell.reuseIdentifier isEqual:@"message"]) ++legacyVisibleChatRows;
    }
    [self writeNavigationTiming];
}
#endif
- (void)writeNavigationTiming {
    if(!navSamples) return;
    NSString *path=[OCDataRoot() stringByAppendingPathComponent:@"tmp/navigation-timing.txt"];
    NSString *line=[NSString stringWithFormat:@"samples=%lu capture_avg_ms=%.1f capture_peak_ms=%.1f prepare_avg_ms=%.1f prepare_peak_ms=%.1f animation_avg_ms=%.1f animation_peak_ms=%.1f\n",
        (unsigned long)navSamples,navCaptureSum/navSamples,navCapturePeak,navPrepSum/navSamples,navPrepPeak,navAnimationSum/navSamples,navAnimationPeak];
    line=[line stringByAppendingFormat:@"paint_rows=%lu paint_hits=%lu paint_misses=%lu last_rows=%lu last_hits=%lu last_misses=%lu last_paint_ms=%.1f\n",
        (unsigned long)paintRows,(unsigned long)paintHits,(unsigned long)paintMisses,(unsigned long)lastPaintRows,
        (unsigned long)lastPaintHits,(unsigned long)lastPaintMisses,lastPaintTime];
    line=[line stringByAppendingFormat:@"history_paints=%lu paint_avg_ms=%.1f paint_peak_ms=%.1f layout_hits=%lu layout_misses=%lu\n",
        (unsigned long)historyPaints,historyPaintTotal/MAX(historyPaints,1),historyPaintPeak,(unsigned long)layoutHits,(unsigned long)layoutMisses];
#if OC_TARGET == 200
    line=[line stringByAppendingFormat:@"returns=%lu tables=%lu chat_cells=%lu\n",
        (unsigned long)legacyTableExits,(unsigned long)legacyMainTables,(unsigned long)legacyVisibleChatRows];
#endif
    [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
- (void)openDialogFromDetail:(NSDictionary *)dialog {
    if(!detailNavigation || openingDetailConversation) return;
    if(detailUser) {
        NSMutableDictionary *route=[NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSValue valueWithCGPoint:momentAuthorReturnOffset],@"offset",[NSValue valueWithCGPoint:momentsFeedOffset],@"feedOffset",nil];
        if(momentUser) [route setObject:momentUser forKey:@"user"];
        if(displayedMoment) [route setObject:displayedMoment forKey:@"post"];
        if(momentParentUser) [route setObject:momentParentUser forKey:@"parent"];
        if(momentParentOriginGroup) [route setObject:momentParentOriginGroup forKey:@"parentOrigin"];
        if([momentStack count]) [route setObject:[NSArray arrayWithArray:momentStack] forKey:@"momentStack"];
        if(detailPositions && [detailPositions count]) [route setObject:[NSDictionary dictionaryWithDictionary:detailPositions] forKey:@"positions"];
        if(momentAuthorDetail) [route setObject:@"1" forKey:@"fromMoment"];
        if(detailOriginGroup) [route setObject:detailOriginGroup forKey:@"originGroup"];
        if(chat && activeDialog) [route setObject:activeDialog forKey:@"parentDialog"];
        if(detailUser) [route setObject:detailUser forKey:@"author"];
        [route setObject:[NSValue valueWithCGPoint:detailPage.tableView.contentOffset] forKey:@"authorOffset"];
        [chatReturnMoments release]; chatReturnMoments=[route copy];
    } else {
        [chatReturnMoments release]; chatReturnMoments=nil;
    }
    openingDetailConversation=YES;
    [self setBusy:YES];
    [self performSelector:@selector(openDialog:) withObject:dialog afterDelay:0];
}
- (void)openDialog:(NSDictionary *)row {
    if(transitioningPage || touchingScreen || table.dragging) {
        if(!token || !login.hidden) return;
        if(![self tableInteractionPending] && !table.dragging && !transitioningPage) touchingScreen=NO;
        else { [self performSelector:@selector(openDialog:) withObject:row afterDelay:.04]; return; }
    }
    table.userInteractionEnabled=YES;
    if(!passiveRequest)[self setBusy:NO];
    BOOL fromDetail=openingDetailConversation;
    if(openingDetailConversation && detailNavigation) {
        [self beginConversationTransition:YES];
        [self dismissDetailAnimated:NO];
    } else [self beginConversationTransition:YES];
    if(!fromDetail) { [chatReturnMoments release]; chatReturnMoments=nil; }
    if(!chat) {
        [chatSourceRows release]; chatSourceRows=[rows copy];
        chatSourceSection=section;
        chatSourceOffset=table.contentOffset;
        [chatSourceTitle release]; chatSourceTitle=[pageTitle copy];
    }
    long long cid=[([row objectForKey:@"chat_id"] ?: [row objectForKey:@"id"]) longLongValue];
    [chat release]; chat=[[NSNumber alloc] initWithLongLong:cid];
    [activeDialog release]; activeDialog=[row copy];
    openingDetailConversation=NO;
    [self showPage:[self displayDialog:row] ?: OCT(@"聊天",@"Chat")];
    [self commitConversationTransition];
}
- (NSString *)syncPath { return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"sync-%lld.plist",uid]]; }
- (NSString *)dialogsPath { return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"page-%lld-0.plist",uid]]; }
- (NSString *)palettePath {return [cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"palette-%lld.plist",uid]];}
- (void)loadPalette {
    NSDictionary *palette=uid?[NSDictionary dictionaryWithContentsOfFile:[self palettePath]]:nil;
    [self applyPalette:palette];
}
- (void)applyPalette:(NSDictionary *)palette {
    configureComponents(&classicUI,palette);
    bar.tintColor=barPalette;
    if(chat)table.backgroundColor=chatPalette;
    [measureCache removeAllObjects];[measureBackup removeAllObjects];
    [self clearBubbleSnapshots];
    detailNavigation.navigationBar.tintColor=bar.tintColor;
}
- (void)restoreSync {
    [self loadPalette];
    [countGroup release];countGroup=nil;[onlineCount release];onlineCount=nil;
    [self useDialogSnapshot:nil];lastDialogsRequest=0;contactsShowGroups=NO;
    [syncMeta removeAllObjects];
    [chatReturnMoments release]; chatReturnMoments=nil;
    [momentStack release]; momentStack=nil;
    showingTitleCatalog=NO;
    [titleItems release]; titleItems=nil; titleCatalogLoaded=NO; titleLoadFailed=NO;
    [profiles removeAllObjects]; [known removeAllObjects];
    NSDictionary *savedProfiles=[NSDictionary dictionaryWithContentsOfFile:[self profilesPath]];
    if([savedProfiles isKindOfClass:[NSDictionary class]]) [profiles addEntriesFromDictionary:savedProfiles];
    for(NSString *key in profiles) {
        id version=[record([profiles objectForKey:key]) objectForKey:@"profile_ver"];
        if(version) [known setObject:version forKey:key];
    }
    [[tabs.items objectAtIndex:1] setBadgeValue:[[NSFileManager defaultManager] fileExistsAtPath:[self friendNoticePath]]?@"1":nil];
    mediaEpoch++;nextAvatarBatch=0;
    [bitmapCache removeAllObjects];[bitmapOrder removeAllObjects];bitmapBytes=0;[bitmapFailures removeAllObjects];
    [contactRows removeAllObjects]; [avatarAttempted removeAllObjects];[unavailableThumbnails removeAllObjects]; [avatarPending removeAllObjects];
    NSArray *contacts=[NSArray arrayWithContentsOfFile:[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"page-%lld-1.plist",uid]]];
    [self invalidateContactOrder];
    contactsLoaded=contacts!=nil; contactsDirty=NO;
    if(contacts) [contactRows addObjectsFromArray:contacts];
    [meProfile release]; meProfile=[[NSDictionary dictionaryWithContentsOfFile:[cacheRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"me-%lld.plist",uid]]] retain];
    NSDictionary *saved=[NSDictionary dictionaryWithContentsOfFile:[self syncPath]];
    if(saved) [syncMeta addEntriesFromDictionary:saved];
    [self stopPresence];
    nextPoll=0; pollFailures=0; pollEpoch++; polling=NO; serviceRoleChecked=NO;
    pollsCompleted=emptyPolls=liveCount=automaticHistory=0;
    [pendingAck release]; pendingAck=nil; historyRetryAt=0; historyFailures=0;
    [pollWire release]; pollWire=[[Wire alloc] init];
}
- (NSDictionary *)dialogParams {
    return OCDialogRequest(syncMeta);
}
- (NSDictionary *)settingsForDialog:(NSNumber *)identifier {
    if(!identifier) return nil;
    if(!dialogSettings || dialogSettingsUID!=uid) {
        [dialogSettings release]; dialogSettings=[[NSMutableDictionary alloc] init];
        dialogSettingsUID=uid;
    }
    NSString *key=[identifier description];
    NSDictionary *state=[dialogSettings objectForKey:key];
    if(!state) {
        state=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"settings" identifier:identifier]] ?: [NSDictionary dictionary];
        [dialogSettings setObject:state forKey:key];
    }
    return state;
}
- (void)rememberDialogSettings:(NSDictionary *)settings identifier:(NSNumber *)identifier {
    if(number(identifier)<=0) return;
    NSDictionary *previous=[self settingsForDialog:identifier];
    NSMutableDictionary *state=[NSMutableDictionary dictionaryWithDictionary:previous];
    for(NSString *key in [NSArray arrayWithObjects:@"muted",@"mute_until",@"muted_until",@"folded",@"server_ms",nil]) {
        id value=[settings objectForKey:key];
        if(value && value!=(id)[NSNull null]) [state setObject:value forKey:key];
    }
    if([settings objectForKey:@"mute_until"] && ![settings objectForKey:@"muted_until"]) [state removeObjectForKey:@"muted_until"];
    if([state isEqual:previous]) return;
    [dialogSettings setObject:state forKey:[identifier description]];
    saveCache(state,[self detailPath:@"settings" identifier:identifier]);
}
- (BOOL)dialogIsMuted:(NSDictionary *)dialog {
    NSDictionary *settings=[self settingsForDialog:[dialog objectForKey:@"chat_id"]];
    id cached=[settings objectForKey:@"muted"];
    BOOL muted=number(cached ?: [dialog objectForKey:@"muted"])!=0;
    long long until=number(cached?([settings objectForKey:@"mute_until"] ?: [settings objectForKey:@"muted_until"]):([dialog objectForKey:@"mute_until"] ?: [dialog objectForKey:@"muted_until"]));
    if(!muted) return NO;
    if(until<=0) return YES;
    NSTimeInterval seconds=(uint32_t)(until>100000000000LL?until/1000:until);
    return seconds>[[NSDate date] timeIntervalSince1970];
}
- (NSDictionary *)dialogPreference:(NSNumber *)identifier {
    if(number(identifier)<=0)return [NSDictionary dictionary];
    if(!dialogPreferences || dialogPreferencesUID!=uid) {
        [dialogPreferences release]; dialogPreferences=[[NSMutableDictionary alloc] init];
        dialogPreferencesUID=uid;
    }
    NSString *key=[identifier description];
    NSDictionary *state=[dialogPreferences objectForKey:key];
    if(!state) {
        state=[NSDictionary dictionaryWithContentsOfFile:[self detailPath:@"dialog" identifier:identifier]] ?: [NSDictionary dictionary];
        [dialogPreferences setObject:state forKey:key];
    }
    return state;
}
- (void)observeVisibleRead {
    if(!chat || !token || !active || detailNavigation || mediaNavigation || quoteContext || transitioningPage || !readViewportDirty) return;
    readViewportDirty=NO;
    long long last=0;
    for(NSIndexPath *index in [table indexPathsForVisibleRows]) {
        if(index.row>=[rows count]) continue;
        NSDictionary *visibleRow=[rows objectAtIndex:index.row];
        if([self hiddenChatMessage:visibleRow])continue;
        long long visibleSeq=number([visibleRow objectForKey:@"seq"]);
        if(visibleSeq<=0)continue;
        CGRect rect=[table rectForRowAtIndexPath:index];
        CGRect visible=CGRectIntersection(table.bounds,rect);
        if(!CGRectIsNull(visible) && visible.size.height>=MIN(24,rect.size.height/2))
            last=MAX(last,visibleSeq);
    }
    if(last<=0) return;
    if(!readObserved) readObserved=[[NSMutableDictionary alloc] init];
    if(last>number([readObserved objectForKey:chat]))
        [readObserved setObject:[NSNumber numberWithLongLong:last] forKey:chat];
}
- (BOOL)sendPendingRead {
    if(busy || [self tableInteractionPending] || [NSDate timeIntervalSinceReferenceDate]<nextReadAttempt) return NO;
    for(NSNumber *cid in readObserved) {
        NSNumber *seq=[readObserved objectForKey:cid];
        long long ack=MAX(number([readAcknowledged objectForKey:cid]),number([[self dialogPreference:cid] objectForKey:@"readThrough"]));
        if(number(seq)<=ack) continue;
        startingAutomaticRequest=YES;
        [self request:@"messages.read" params:[NSDictionary dictionaryWithObjectsAndKeys:cid,@"chat_id",seq,@"max_seq",nil]];
        startingAutomaticRequest=NO;
        return YES;
    }
    return NO;
}
- (void)finishRead:(NSDictionary *)result params:(NSDictionary *)params {
    NSNumber *cid=[params objectForKey:@"chat_id"];
    id acknowledged=[result isKindOfClass:[NSDictionary class]]?[result objectForKey:@"read_seq"]:nil;
    if(!acknowledged || number(acknowledged)<=0 || number(cid)<=0) {
        nextReadAttempt=[NSDate timeIntervalSinceReferenceDate]+7;
        return;
    }
    nextReadAttempt=0;
    if(!readAcknowledged) readAcknowledged=[[NSMutableDictionary alloc] init];
    if(number(acknowledged)>number([readAcknowledged objectForKey:cid])) {
        [readAcknowledged setObject:acknowledged forKey:cid];
        NSMutableDictionary *state=[NSMutableDictionary dictionaryWithDictionary:[self dialogPreference:cid]];
        [state setObject:acknowledged forKey:@"readThrough"];
        if(saveCache(state,[self detailPath:@"dialog" identifier:cid])) [dialogPreferences setObject:state forKey:[cid description]];
    }
    if(!chat && section==0) [self updateVisibleDialogs];
    else [self visibleDialogs:[self cachedDialogs]];
}
- (UIImage *)unreadBadgeBackground {
    static UIImage *image;
    if(!image) {
        UIGraphicsBeginImageContext(CGSizeMake(27,22));
        CGContextRef context=UIGraphicsGetCurrentContext();
        CGContextSetRGBFillColor(context,.79,.12,.16,1);
        CGContextFillEllipseInRect(context,CGRectMake(1,1,25,20));
        image=[UIGraphicsGetImageFromCurrentImageContext() retain];
        UIGraphicsEndImageContext();
    }
    return image;
}
- (NSDictionary *)notificationOptions { return record([syncMeta objectForKey:@"notifications"]); }
- (BOOL)allowsAlert:(NSDictionary *)dialog {
    NSDictionary *policy=[self notificationOptions];
    NSString *key=number([dialog objectForKey:@"type"])==2?@"group":@"direct";
    if(([policy objectForKey:@"all"] && !number([policy objectForKey:@"all"])) || ([policy objectForKey:key] && !number([policy objectForKey:key]))) return NO;
    return ![self dialogIsMuted:dialog];
}
- (void)updateUnreadBadge:(NSArray *)dialogs {
    long long unread=0;
    for(NSDictionary *entry in dialogs){
        if(![entry isKindOfClass:[NSDictionary class]])continue;
        long long count=number([entry objectForKey:@"unread"]);
        if(count>0 && [self allowsAlert:entry])unread+=MIN(9999,count);
        if(unread>=9999)break;
    }
    NSString *badge=unread>99?@"99+":(unread>0?[NSString stringWithFormat:@"%lld",unread]:nil);
    [[tabs.items objectAtIndex:0] setBadgeValue:badge];
    NSInteger previous=chatUnread;
    chatUnread=(NSInteger)MIN(9999,unread);[self syncApplicationBadge];
#if OC_MODERN_SDK
    // iOS 4 delivers local alerts without an APNs token. Only a real unread
    // increase from the last active poll qualifies. Never alert on replay.
    if(finishingBackgroundPoll && badgeKnown && chatUnread>previous && !active){
        UIApplication *app=[UIApplication sharedApplication];
        Class local=NSClassFromString(@"UILocalNotification");
        if(local && [app respondsToSelector:@selector(presentLocalNotificationNow:)] &&
           app.applicationState==UIApplicationStateBackground){
            UILocalNotification *alert=[[[local alloc] init] autorelease];
            alert.alertBody=OCT(@"你有新的聊天消息",@"New chat messages");
            alert.applicationIconBadgeNumber=app.applicationIconBadgeNumber;
            [app presentLocalNotificationNow:alert];
        }
    }
#else
    (void)previous;
#endif
    badgeKnown=YES;
}
- (NSArray *)visibleDialogs:(NSArray *)dialogs {
    NSMutableArray *pinned=[NSMutableArray array], *others=[NSMutableArray array];
    for(NSDictionary *entry in dialogs) {
        if(![entry isKindOfClass:[NSDictionary class]])continue;
        id cid=[entry objectForKey:@"chat_id"];
        if(number(cid)<=0) continue;
        NSDictionary *state=[self dialogPreference:cid];
        id hidden=[state objectForKey:@"hiddenThrough"];
        if(hidden && number([entry objectForKey:@"top_seq"])<=number(hidden)) continue;
        id pinnedValue=[state objectForKey:@"pinned"] ?: [entry objectForKey:@"pinned"];
        long long seen=MAX(number([state objectForKey:@"readThrough"]),number([readObserved objectForKey:cid]));
        NSDictionary *visibleEntry=entry;
        if(seen>0 && seen>=number([entry objectForKey:@"top_seq"]) && number([entry objectForKey:@"unread"])>0) {
            NSMutableDictionary *updated=[NSMutableDictionary dictionaryWithDictionary:entry];
            [updated setObject:[NSNumber numberWithInt:0] forKey:@"unread"];
            visibleEntry=updated;
        }
        long long serverRead=number([entry objectForKey:@"read_seq"]);
        if(serverRead>number([readAcknowledged objectForKey:cid])) {
            if(!readAcknowledged) readAcknowledged=[[NSMutableDictionary alloc] init];
            [readAcknowledged setObject:[NSNumber numberWithLongLong:serverRead] forKey:cid];
        }
        [(number(pinnedValue)!=0?pinned:others) addObject:visibleEntry];
    }
    [pinned addObjectsFromArray:others];
    [self updateUnreadBadge:pinned];
#if OC_MODERN_SDK
    if(padList && chat && !padSection)[self updatePadList:pinned];
#endif
    return pinned;
}
- (void)updateVisibleDialogs {
    if(chat || section!=0) return;
    NSArray *all=[self cachedDialogs];
    [rows setArray:[self visibleDialogs:all]];
    [self reloadTable];
}
- (void)showDialogActions:(NSDictionary *)dialog {
    NSNumber *cid=[dialog objectForKey:@"chat_id"];
    memset(dialogActions,0,sizeof(dialogActions));
    if(section==1) {
        BOOL group=contactsShowGroups;
        if(!group && number([dialog objectForKey:@"peer_user_id"])<=0) return;
        [heldDialog release]; heldDialog=[dialog retain];
    UIActionSheet *menu=[[UIActionSheet alloc] initWithTitle:readableEmoji(field(dialog,@"title")) delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
        dialogActions[0]=group?OCOpenChat:OCViewProfile;
        dialogActions[1]=group?OCGroupInfo:OCOpenChat;
        if(!group){dialogActions[2]=OCEditNote;dialogActions[3]=OCRemoveFriend;}
        [menu addButtonWithTitle:group?OCT(@"进入群聊",@"Open group"):OCT(@"查看主页",@"View profile")];
        [menu addButtonWithTitle:group?OCT(@"群聊信息",@"Group info"):OCT(@"发消息",@"Message")];
        if(!group) { [menu addButtonWithTitle:OCT(@"修改备注",@"Edit note")]; menu.destructiveButtonIndex=[menu addButtonWithTitle:OCT(@"删除好友",@"Remove friend")]; }
        menu.cancelButtonIndex=[menu addButtonWithTitle:OCT(@"取消",@"Cancel")]; menu.tag=14;
        [self showDismissibleChatSheet:menu]; [menu release]; return;
    }
    if(number(cid)<=0) return;
    [heldDialog release]; heldDialog=[dialog retain];
    NSDictionary *state=[self dialogPreference:cid];
    BOOL pinned=number([state objectForKey:@"pinned"] ?: [dialog objectForKey:@"pinned"])!=0;
    BOOL muted=[self dialogIsMuted:dialog];
    UIActionSheet *sheet=[[UIActionSheet alloc] initWithTitle:readableEmoji([self displayDialog:dialog]) delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
    dialogActions[0]=pinned?OCUnpin:OCPin;
    dialogActions[1]=muted?OCUnmute:OCMute;
    dialogActions[2]=number([dialog objectForKey:@"type"])==2?OCGroupInfo:OCViewProfile;
    [sheet addButtonWithTitle:pinned?OCT(@"取消置顶",@"Unpin"):OCT(@"置顶会话",@"Pin chat")];
    [sheet addButtonWithTitle:muted?OCT(@"关闭消息免打扰",@"Unmute chat"):OCT(@"开启消息免打扰",@"Mute chat")];
    if(number([dialog objectForKey:@"type"])==2) [sheet addButtonWithTitle:OCT(@"群聊信息",@"Group info")];
    else if(number([dialog objectForKey:@"peer_user_id"])>0) [sheet addButtonWithTitle:OCT(@"查看主页",@"View profile")];
    sheet.destructiveButtonIndex=[sheet addButtonWithTitle:OCT(@"删除会话并清空本机记录",@"Delete chat and local history")];
    if(sheet.destructiveButtonIndex>=0 && sheet.destructiveButtonIndex<4) dialogActions[sheet.destructiveButtonIndex]=OCDeleteChat;
    sheet.cancelButtonIndex=[sheet addButtonWithTitle:OCT(@"取消",@"Cancel")];
    sheet.tag=14; [self showDismissibleChatSheet:sheet]; [sheet release];
}
- (void)chooseDialogAction:(NSInteger)action {
    NSNumber *cid=[heldDialog objectForKey:@"chat_id"];
    if(busy || !token) return;
    NSNumber *peer=[heldDialog objectForKey:@"peer_user_id"];
    if(action==OCViewProfile) { [self openUserDetail:peer]; return; }
    if(action==OCOpenChat) {
        if(number(cid)>0) [self openDialog:heldDialog];
        else if(peer) [self request:@"chats.openDirect" params:pair(@"peer_user_id",peer)];
        return;
    }
    if(action==OCEditNote || action==OCRemoveFriend) {
        [quickPeer release]; quickPeer=[peer retain];
        if(action==OCEditNote) [self openContactForm:[NSNumber numberWithInt:3]];
        else [self confirm:OCT(@"确定解除好友关系？",@"Remove this friend?") action:OCT(@"删除好友",@"Remove friend") tag:55];
        return;
    }
    if(number(cid)<=0) return;
    if(action==OCGroupInfo) {
        [detailGroup release]; detailGroup=[cid retain];
        [self presentProfileRoot];
        [self request:@"chats.getInfo" params:[NSDictionary dictionaryWithObject:cid forKey:@"chat_id"]];
    } else if(action==OCMute || action==OCUnmute) {
        [self request:@"dialogs.setSettings" params:[NSDictionary dictionaryWithObjectsAndKeys:cid,@"chat_id",[NSNumber numberWithBool:action==OCMute],@"muted",[NSNumber numberWithInt:0],@"mute_until",nil]];
    } else if(action==OCDeleteChat) {
        UIAlertView *alert=[[UIAlertView alloc] initWithTitle:OCT(@"删除会话",@"Delete chat") message:OCT(@"清空这台设备上的聊天缓存。收到新消息时会话会重新出现。",@"Clear local history? New messages will restore this chat.") delegate:self cancelButtonTitle:OCT(@"取消",@"Cancel") otherButtonTitles:OCT(@"删除",@"Delete"),nil];
        alert.tag=25; [alert show]; [alert release];
    } else if(action==OCPin || action==OCUnpin) {
        NSString *path=[self detailPath:@"dialog" identifier:cid];
        NSMutableDictionary *state=[NSMutableDictionary dictionaryWithDictionary:[NSDictionary dictionaryWithContentsOfFile:path] ?: [NSDictionary dictionary]];
        [state setObject:[NSNumber numberWithBool:action==OCPin] forKey:@"pinned"];
        if(saveCache(state,path)) {
            [dialogPreferences setObject:state forKey:[cid description]];groupDirectoryDirty=YES;
            [self updateVisibleDialogs];
        }
        else [self notify:OCT(@"无法保存置顶设置",@"Cannot save pin") message:nil];
    }
}
- (BOOL)advanceDialogs:(NSDictionary *)result {
    NSDictionary *next=OCDialogCheckpoint(syncMeta,result);
    if(!next)return YES;
    if(!saveCache(next,[self syncPath]))return NO;
    [syncMeta setDictionary:next];
    return YES;
}
- (BOOL)mergeDialogs:(NSDictionary *)result {
    NSArray *items=[result objectForKey:@"dialogs"] ?: [result objectForKey:@"items"];
    long long snapshot=number([result objectForKey:@"server_ms"]);
    BOOL stale=!OCDialogMatches(syncMeta,result) || (snapshot>0 && snapshot<number([syncMeta objectForKey:@"since_ms"]));
    if(stale) items=[NSArray array];
    BOOL moreEvents=number([result objectForKey:@"more_events"])!=0;
    NSMutableSet *snapshotIDs=moreEvents?[NSMutableSet set]:nil;
    if(![items isKindOfClass:[NSArray class]]) return NO;
    NSArray *events=[result objectForKey:@"recovery_events"];
    if(![items count] && ![events count] && (number([syncMeta objectForKey:@"since_ms"])>0 || number([result objectForKey:@"_deferred"]))) {
        if(chat && liveTop>historyAnchor) catchUp=YES;
        return [self advanceDialogs:result];
    }
    NSArray *existing=[self cachedDialogs];
    NSDictionary *changedFeed=momentSnapshot;
    NSMutableDictionary *byChat=[NSMutableDictionary dictionaryWithCapacity:[existing count]+[items count]];
    for(NSDictionary *previous in existing) {
        id identifier=[record(previous) objectForKey:@"chat_id"];
        if(number(identifier)>0) [byChat setObject:previous forKey:[NSNumber numberWithLongLong:number(identifier)]];
    }
    for(NSDictionary *item in items) {
        if(![item isKindOfClass:[NSDictionary class]]) continue;
        long long cid=number([item objectForKey:@"chat_id"] ?: [item objectForKey:@"id"]);
        if(cid<=0) continue;
        NSNumber *key=[NSNumber numberWithLongLong:cid];
        if(number([item objectForKey:@"left"]) || number([item objectForKey:@"deleted"])) {
            [byChat removeObjectForKey:key];
            continue;
        }
        NSMutableDictionary *canonical=[NSMutableDictionary dictionaryWithDictionary:item];
        [canonical setObject:key forKey:@"chat_id"];
        id count=[[byChat objectForKey:key] objectForKey:@"member_count"];
        if(count && ![item objectForKey:@"member_count"])[canonical setObject:count forKey:@"member_count"];
        id top=[canonical objectForKey:@"top_seq"] ?: [canonical objectForKey:@"max_seq"];
        if(top) [canonical setObject:top forKey:@"top_seq"];
        [byChat setObject:canonical forKey:key];
        [snapshotIDs addObject:key];
    }
    NSMutableSet *left=nil;
    for(id rawEvent in events) {
        NSDictionary *event=record(rawEvent), *payload=record([event objectForKey:@"payload"]);
        if(!payload) continue;
        NSString *eventName=field(payload,@"event");
        if([eventName hasPrefix:@"moment"]){
            noticeDue=0;
            if(changedFeed && [momentSnapshotPath isEqual:[self momentsPath]])
                changedFeed=OCApplyPostEvent(changedFeed,payload,number(momentUser));
        }
        int kind=(int)number([event objectForKey:@"kind"]);
        long long cid=OCEventChat(event,payload);
        if(chat && cid==number(chat) && (kind==1 || kind==4)) {
            long long seq=number([payload objectForKey:@"seq"]);
            liveTop=MAX(liveTop,seq);
            if(kind==1 && seq>historyAnchor && [liveBatch count]<devicePolicy.read.historyPage && ![liveBatch containsObject:payload])
                [liveBatch addObject:payload];
        }
        if(kind==8) {
            NSString *type=field(payload,@"event");
            if([type isEqual:@"friend_request"]) {
                if(!saveCache([NSDictionary dictionaryWithObject:[event objectForKey:@"pts"] ?: [NSNumber numberWithInt:0] forKey:@"pts"],[self friendNoticePath])) return NO;
                [[tabs.items objectAtIndex:1] setBadgeValue:OCT(@"新",@"New")];
            }
            if([type isEqual:@"friend_accepted"]) {
                contactsDirty=YES;
                [self performSelector:@selector(refreshContactsIfStale) withObject:nil afterDelay:.2];
            }
            continue;
        }
        if(cid<=0) continue;
        if(!OCReplayDialogChange(kind,stale,moreEvents,snapshotIDs && [snapshotIDs containsObject:[NSNumber numberWithLongLong:cid]]))continue;
        if(kind==5 || kind==6) {
            // dialogs.get already supplied the new membership snapshot. A later
            // rejoin in this poll must cancel an earlier removal.
            if(kind==6 && !left) left=[NSMutableSet set];
            OCRecordMembership(left,kind,cid);
        } else if(kind==2 || kind==3 || kind==7) {
            NSNumber *key=[NSNumber numberWithLongLong:cid];
            OCApplyDialogChange(byChat,key,kind,payload);
            if(kind==7) [self rememberDialogSettings:payload identifier:key];
        }
    }
    if(changedFeed!=momentSnapshot && momentSnapshotPath){
        if(!saveCache(changedFeed,momentSnapshotPath))return NO;
        [self setFeedSnapshot:changedFeed path:momentSnapshotPath];
        if(showingMoments && detailPage.momentRoute!=4)feedDirty=YES;
    }
    for(NSNumber *key in left) [byChat removeObjectForKey:key];
    NSMutableArray *all=[NSMutableArray arrayWithArray:[byChat allValues]];
    [all sortUsingDescriptors:[NSArray arrayWithObjects:
        [[[NSSortDescriptor alloc] initWithKey:@"activity_ms" ascending:NO] autorelease],
        [[[NSSortDescriptor alloc] initWithKey:@"chat_id" ascending:YES] autorelease],nil]];
    if(!existing || ![all isEqualToArray:existing]) {
        if(!saveCache(all,[self dialogsPath])) return NO;
        [self useDialogSnapshot:all];
    }
    if(![self advanceDialogs:result]) return NO;
    if(contactsShowGroups){
        if(!chat && section==1 && !searching)[self filterContacts:queryField];
#if OC_MODERN_SDK
        if(padList && padSection==1)[self filterPadContacts];
#endif
    }
    if(!chat && section==0 && !searching) {
        NSArray *visible=[self visibleDialogs:all];
        if(![rows isEqualToArray:visible]) { [rows setArray:visible]; [self reloadTable]; }
        if(number([[syncMeta objectForKey:@"dialog_page"] objectForKey:@"stalled"]))
            [self setStatus:OCT(@"会话分页暂缓",@"List sync paused")];
        else if([syncMeta objectForKey:@"dialog_page"])[self setStatus:OCT(@"正在同步会话",@"Syncing chats")];
        else [self setStatus:OCT(@"已更新 · 仅在前台接收",@"Updated · Foreground only")];
    } else {
        [self visibleDialogs:all];
    }
    if(chat) {
        NSDictionary *changed=[byChat objectForKey:chat];
        long long top=number([changed objectForKey:@"top_seq"]);
        if(top>liveTop) { liveTop=top; recentGroupActivity=[NSDate timeIntervalSinceReferenceDate]; }
        if(liveTop>historyAnchor) catchUp=YES;
    }
    return YES;
}
- (void)pollWork:(NSArray *)args {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    Wire *channel=[args objectAtIndex:5];
    id result;
    NSString * volatile phase=@"SQLite";
    @try {
        NSDictionary *state=[args objectAtIndex:1];
        NSString *error=nil;
        HistoryStore *store=[[[HistoryStore alloc] initWithPath:[args objectAtIndex:3] error:&error] autorelease];
        if(store && [args count]>7 && ![store acknowledgeDelivery:number([args objectAtIndex:7]) error:&error])
            [NSException raise:@"OldChat" format:@"%@",error ?: OCT(@"同步确认失败",@"Sync acknowledgment failed")];
        BOOL initialized=NO;
        long long saved=store?[store committedPTS:&error initialized:&initialized]:-1;
        if(saved<0) [NSException raise:@"OldChat" format:@"%@",error ?: OCT(@"同步数据库不可用",@"Sync database unavailable")];
        result=[store pendingDelivery:&error];
        if(error) [NSException raise:@"OldChat" format:@"%@",error];
        if(!result) {
        if(!initialized) {
            // Zero is a real cursor. Keep the first baseline through a failed poll
            // or a failed dialogs.get so a retry cannot skip intervening events.
            phase=@"sync.getState";
            id baseline=[state objectForKey:@"pts"];
            if(!OCValidCursor(baseline))baseline=[[channel call:@"sync.getState" params:[NSDictionary dictionary] token:[args objectAtIndex:0]] objectForKey:@"pts"];
            if(!OCValidCursor(baseline)) [NSException raise:@"OldChat" format:@"%@",OCT(@"同步响应不完整",@"Incomplete sync")];
            saved=number(baseline);
            if(![store commitEvents:[NSArray array] pts:saved error:&error])
                [NSException raise:@"OldChat" format:@"%@",error ?: OCT(@"保存同步位置失败",@"Cannot store sync cursor")];
        }
        NSDictionary *p=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithLongLong:saved],@"pts",[args objectAtIndex:4],@"timeout",[NSNumber numberWithInt:200],@"limit",nil];
        phase=@"sync.poll";
        NSDictionary *events=nil;
        @try {
            events=[channel call:@"sync.poll" params:p token:[args objectAtIndex:0]];
        } @catch(NSException *error) {
            if(![[error reason] isEqual:@"METHOD_NOT_ALLOWED"] && ![[error reason] isEqual:@"UNKNOWN_METHOD"]) @throw;
        }
        phase=@"dialogs.get";
        NSDictionary *dialogs=OCDialogSlice(channel,[args objectAtIndex:2],[args objectAtIndex:0],[NSDate timeIntervalSinceReferenceDate]);
        if(!dialogs) [NSException raise:@"OldChat" format:OCT(@"未收到完整会话列表",@"Incomplete chat list")];
        if(!events) {
            result=plistValue([NSDictionary dictionaryWithObjectsAndKeys:dialogs,@"dialogs",
                [NSNumber numberWithBool:YES],@"dialogs_only",nil]);
        } else {
        phase=@"commit";
        id resetFlag=[events objectForKey:@"too_long"];
        BOOL reset=[resetFlag respondsToSelector:@selector(boolValue)] && [resetFlag boolValue];
        id next=[events objectForKey:reset?@"server_pts":@"pts"];
        NSArray *batch=[events objectForKey:@"events"] ?: [NSArray array];
        NSMutableDictionary *delta=[NSMutableDictionary dictionaryWithDictionary:dialogs];
        [delta setObject:batch forKey:@"recovery_events"];
                // Keep the same since_ms until all personal event pages are
                // reconciled. This flag is also in the durable replay envelope.
                if(!reset && number([events objectForKey:@"has_more"]))[delta setObject:[NSNumber numberWithBool:YES] forKey:@"more_events"];
        if(!OCValidCursor(next) || number(next)<saved || ![batch isKindOfClass:[NSArray class]]) [NSException raise:@"OldChat" format:OCT(@"同步响应不完整",@"Incomplete sync")];
        result=plistValue([NSDictionary dictionaryWithObjectsAndKeys:delta,@"dialogs",next,@"pts",nil]);
        NSArray *changes=[dialogs objectForKey:@"dialogs"] ?: [dialogs objectForKey:@"items"];
        if(![changes count] && ![batch count] && number(next)==saved && !reset) {
            result=pair(@"dialogs",delta);
        } else if(![store commitEvents:[[result objectForKey:@"dialogs"] objectForKey:@"recovery_events"] pts:number(next) delivery:result error:&error])
            [NSException raise:@"OldChat" format:@"%@",error ?: OCT(@"保存同步事件失败",@"Cannot store events")];
        }
        }
    } @catch(NSException *e) { result=[e reason] ?: OCT(@"同步失败",@"Sync failed"); }
    [self performSelectorOnMainThread:@selector(pollDone:) withObject:[NSArray arrayWithObjects:[args objectAtIndex:0],result,[args objectAtIndex:6],phase,nil] waitUntilDone:NO];
    [pool drain];
}
- (void)pollDone:(NSArray *)event {
    if(number([event objectAtIndex:2])!=pollEpoch) return;
    if(![token isEqual:[event objectAtIndex:0]]) { polling=NO; return; }
    id reply=[event objectAtIndex:1];
    if([reply isEqual:@"UNAUTHORIZED"] || [reply isEqual:OCT(@"服务器返回 401",@"Server returned 401")]){
        // Keep the poll slot occupied while a foreground send is committing.
        // Re-check both epoch and token on every deferred delivery.
        if(busy || transitioningPage || !active){
            [self performSelector:@selector(pollDone:) withObject:event afterDelay:.5];return;
        }
        polling=NO;[self expireCurrentSession];return;
    }
    // A hidden table can keep a stale decelerating flag. Only defer visible list mutations.
    if(active && !chat && !detailNavigation && section==0 && (transitioningPage || [self tableInteractionPending])) {
        [self performSelector:@selector(pollDone:) withObject:event afterDelay:.25]; return;
    }
    polling=NO;
    id result=[event objectAtIndex:1];
    if([result isKindOfClass:[NSString class]]) {
        if(ocOffline(result)) [self networkChanged:YES];
        pollFailures++;
        NSTimeInterval delay=ocRetrySeconds(pollFailures,0);
        if([result hasPrefix:@"FLOOD_WAIT_"]) delay=MAX(delay,MIN(86400,number([result substringFromIndex:11])));
        nextPoll=[NSDate timeIntervalSinceReferenceDate]+delay;
        if(pollFailures==1 || pollFailures==4) {
            NSString *stage=[NSString stringWithFormat:@"sync error phase=%@ failures=%d retry=%.0fs category=%@",[event objectAtIndex:3],pollFailures,delay,[result hasPrefix:@"FLOOD_WAIT_"]?@"rate":([result isEqual:@"NETWORK_UNAVAILABLE"]?@"network":([result isEqual:OCT(@"未收到完整会话列表",@"Incomplete chat list")]?@"shape":@"rpc"))];
            [stage writeToFile:[cacheRoot stringByAppendingPathComponent:@"sync-health.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }
        if(pollFailures==1 || networkUnavailable) [self setStatus:OCT(@"同步暂停",@"Sync paused")];
        return;
    }
    BOOL recovered=pollFailures>0;
    pollFailures=0; [self networkChanged:NO];
    if(recovered) [self setStatus:pageTitle];
    NSDictionary *delta=[result objectForKey:@"dialogs"];
    pollsCompleted++;
    if(![[delta objectForKey:@"recovery_events"] count] && ![[delta objectForKey:@"dialogs"] count] && ![[delta objectForKey:@"items"] count]) emptyPolls++;
    finishingBackgroundPoll=!active;
    BOOL merged=[self mergeDialogs:delta];
    finishingBackgroundPoll=NO;
    [pendingAck release]; pendingAck=merged?[[result objectForKey:@"pts"] retain]:nil;
    nextPoll=[NSDate timeIntervalSinceReferenceDate]+(!merged?5:(number([result objectForKey:@"dialogs_only"])?10:.75));
    if(catchUp && !busy) [self tick:nil];
    if(pollsCompleted==1 || pollsCompleted%5==0 || recovered) {
        NSString *summary=[NSString stringWithFormat:@"poll=%lu empty=%lu live=%lu after=%lu pending=%d retry=%d db=%d active=%d chat=%d official=%d gap=%lld latest=%u delta=%u",
            (unsigned long)pollsCompleted,(unsigned long)emptyPolls,(unsigned long)liveCount,(unsigned long)automaticHistory,catchUp,historyFailures,merged,active,chat!=nil,(int)number([activeDialog objectForKey:@"is_official"]),chat?MAX(0,liveTop-historyAnchor):0,latestRequests,deltaRequests];
        NSDictionary *page=record([syncMeta objectForKey:@"dialog_page"]);
        summary=[summary stringByAppendingFormat:@" paging=%d stalled=%d %@",page!=nil,(int)number([page objectForKey:@"stalled"]),OCNetSummary()];
        [summary writeToFile:[cacheRoot stringByAppendingPathComponent:@"sync-health.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
}
- (void)reloadTable {
    stampReady=0;
    tailRect=CGRectZero;
    [contactAlphabetIndex release];
    contactAlphabetIndex=nil;
    if([self contactsUseAlphabet]){
        NSDictionary **letters=contactsShowGroups?&groupLetters:&contactLetters;
        if([queryField.text length])contactAlphabetIndex=[[self makeAlphabetIndex:rows] retain];
        else{
            if(!*letters)*letters=[[self makeAlphabetIndex:rows] retain];
            contactAlphabetIndex=[*letters retain];
        }
    }
    if(chat && [selectedMessages count]){
        NSMutableSet *valid=[NSMutableSet setWithCapacity:[selectedMessages count]];
        for(NSNumber *seq in selectedMessages){
            NSDictionary *row=messageAtSequence(rows,number(seq));
            if(OCSelectionID(row,number(chat)) && ![self hiddenChatMessage:row])[valid addObject:seq];
        }
        [selectedMessages intersectSet:valid];
        [self updateSelectionControls];
    }
    [table reloadData];
    if(chat) [table layoutIfNeeded];
    if(chat && !devicePolicy.tier){snapshotWarmChat=0;[self scheduleBubbleSnapshotWarm];}
}
- (void)liveTip:(NSArray *)tip {
    if([tip objectAtIndex:0]!=livePresence || !active || !chat || ![chat isEqual:[tip objectAtIndex:1]])return;
    long long seq=number([tip objectAtIndex:2]);
    if(seq<=historyAnchor || seq<=liveTop)return;
    liveTop=seq;recentGroupActivity=[NSDate timeIntervalSinceReferenceDate];
    if(catchUp)return;
    catchUp=YES;
    [self performSelector:@selector(continueCatchUp) withObject:nil afterDelay:.12];
}
- (void)stopPresence {
    [livePresence stop]; [livePresence release]; livePresence=nil;
}
- (void)startForegroundPoll {
    if(!restoringStartup && active && [token length] && !livePresence && !networkUnavailable) {
        livePresence=[[OCPresence alloc] init];
        [NSThread detachNewThreadSelector:@selector(run:) toTarget:livePresence withObject:[NSArray arrayWithObjects:token,pendingAck ?: [syncMeta objectForKey:@"pts"] ?: [NSNumber numberWithInt:0],[cacheRoot stringByAppendingPathComponent:@"presence-health.txt"],self,nil]];
    }
    if(restoringStartup || !active || !token || polling || [NSDate timeIntervalSinceReferenceDate]<nextPoll) return;
    polling=YES;
    BOOL group=chat && !detailNavigation && !mediaNavigation && !quoteContext && number([activeDialog objectForKey:@"type"])==2;
    int timeout=ocPollSeconds(group,[NSDate timeIntervalSinceReferenceDate]-recentGroupActivity);
    NSDictionary *checkpoint=record([syncMeta objectForKey:@"dialog_page"]);
    if(checkpoint && !number([checkpoint objectForKey:@"stalled"]))
        timeout=number([checkpoint objectForKey:@"base"])?3:11;
    [NSThread detachNewThreadSelector:@selector(pollWork:) toTarget:self withObject:[NSArray arrayWithObjects:token,[[syncMeta copy] autorelease],[self dialogParams],[self historyDBPath],[NSNumber numberWithInt:timeout],pollWire,[NSNumber numberWithUnsignedInteger:pollEpoch],pendingAck,nil]];
}
- (void)continueCatchUp {
    if(!catchUp || !chat || busy || detailNavigation || quoteContext || transitioningPage || readingHistory) return;
    [self tick:nil];
}
- (void)tick:(NSTimer *)sender {
    [self startForegroundPoll];
    if(inboxReadPending)[self acknowledgeInbox];
    if(showingMoments && (feedInitial || feedRequested || feedDirty))[self refreshVisibleFeed];
    if((showingMoments || !detailNavigation) && (chat?padList && padSection==2:section==2))[self checkDiscoverActivity];
    if(voiceHeld || moviePlayer || restoringStartup || transitioningPage || !active || !token || busy || previewPanel || stickerPanel || albumPanel || photoPicker || readingHistory) return;
    // A child page can block showPage's first refresh. Retry only the
    // unstarted cache read when the conversation becomes visible again.
    if(openingReadPending && chat && !detailNavigation && !mediaNavigation && !quoteContext &&
       !leavingChat && !historyLoaded && login.hidden){
        [self refresh];
        if(readingHistory)return;
    }
    [self observeVisibleRead];
    if(catchUp && chat && !detailNavigation && !mediaNavigation && !loadingOlder && !quoteContext && !leavingChat && ![self tableInteractionPending]) {
        if(liveTop>historyAnchor+RecentChatCount || needsLatestCoverage) [liveBatch removeAllObjects];
        if([liveBatch count]) {
            NSMutableArray *ready=[NSMutableArray array];
            long long tail=historyAnchor;
            for(NSDictionary *item in liveBatch) {
                long long seq=number([item objectForKey:@"seq"]);
                if(seq<=tail) continue;
                if(!ocDirectStep(tail,seq,number([item objectForKey:@"type"])>0) || needsLatestCoverage) break;
                [ready addObject:item]; tail=seq;
            }
            [liveBatch removeAllObjects];
            if([ready count]) {
                liveCount+=[ready count];
                [self applyHistory:pair(@"messages",ready) params:pair(@"dir",@"live")];
                if(!catchUp) return;
            }
        }
        if(!followLatest && [rows count] && ocFetchTail(liveTop,historyAnchor,needsLatestCoverage,RecentChatCount)) return;
        if([NSDate timeIntervalSinceReferenceDate]<historyRetryAt) return;
        automaticHistory++;
        lastFetch=0;
        startingAutomaticRequest=YES;
        [self refresh];
        startingAutomaticRequest=NO;
        if(busy) return;
    }
    if([self fillOpeningIfNeeded])return;
    if([self sendPendingRead]) return;
    if((chat?(padList && padSection<=1):section<=1) && !detailNavigation &&
       [NSDate timeIntervalSinceReferenceDate]>=nextPresenceFetch && ![self tableInteractionPending]){
        nextPresenceFetch=[NSDate timeIntervalSinceReferenceDate]+15;[self refreshContactsIfStale];
    }
    [self scheduleMedia];
}
- (void)pumpMedia {
    mediaScheduled=NO;
    if(!active || transitioningPage || !token || bitmapLoading || mediaNavigation || moviePlayer)return;
    UIViewController *top=detailNavigation.topViewController;
    UITableView *visibleTable=[top isKindOfClass:[OCServicePage class]]?[(OCServicePage *)top tableView]:(detailNavigation?detailPage.tableView:table);
    if(!visibleTable.window || visibleTable.hidden)return;
    BOOL moving=visibleTable.dragging || visibleTable.tracking || visibleTable.decelerating;
    NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
    if(moving && devicePolicy.movingDecode==0){ bitmapScanNeeded=YES; return; }
    NSTimeInterval delay=moving?OCScanDelay(now-lastThumbScan,devicePolicy.scanMS):0;
    if(delay>0){
        mediaScheduled=YES;[self performSelector:@selector(pumpMedia) withObject:nil afterDelay:delay];return;
    }
    lastThumbScan=now;
    bitmapScanNeeded=NO;
    // Discard queued offscreen work. In-flight downloads continue into the permanent disk cache.
    [avatarPending removeAllObjects];
    NSMutableArray *paths=[NSMutableArray arrayWithCapacity:20];
    for(UITableViewCell *cell in [visibleTable visibleCells])[self updateMediaIn:cell.contentView pending:paths];
    [self updateMediaIn:visibleTable.tableHeaderView pending:paths];
#if OC_MODERN_SDK
    UITableView *master=padList ?: (!chat && detailOverlay && [self splitPad]?table:nil);
    if(master && master!=visibleTable && master.window){
        for(UITableViewCell *cell in [master visibleCells])[self updateMediaIn:cell.contentView pending:paths];
        moving=moving || master.dragging || master.decelerating;
    }
#endif
    if([paths count]){
        bitmapLoading=YES;
        NSArray *job=[NSArray arrayWithObjects:paths,[NSNumber numberWithInt:moving?devicePolicy.movingDecode:devicePolicy.idleDecode],[NSNumber numberWithUnsignedInteger:mediaEpoch],nil];
        [NSThread detachNewThreadSelector:@selector(bitmapWork:) toTarget:self withObject:job];
        // Previously confirmed disk misses can download while the next local batch decodes.
    }
    if(avatarLoading || ![avatarPending count] || moving)return;
    if(now<nextAvatarBatch){
        if(!mediaScheduled){
            mediaScheduled=YES;[self performSelector:@selector(pumpMedia) withObject:nil afterDelay:MAX(.03,nextAvatarBatch-now)];
        }
        return;
    }
    NSMutableDictionary *batch=[NSMutableDictionary dictionary];
    NSNumber *scope=nil;
    if([avatarAttempted count]>96){
        for(NSNumber *key in [avatarAttempted allKeys])if([[avatarAttempted objectForKey:key] doubleValue]<=now)[avatarAttempted removeObjectForKey:key];
    }
    for(NSNumber *mid in avatarPending){
        NSArray *entry=[avatarPending objectForKey:mid];
        if(!scope)scope=[entry objectAtIndex:1];
        if([scope isEqual:[entry objectAtIndex:1]])[batch setObject:[entry objectAtIndex:0] forKey:mid];
    }
    if(![Wire canLoadThumbnails:[batch count]]){nextAvatarBatch=now+2;[self scheduleMedia];return;}
    for(NSNumber *mid in batch)[avatarAttempted setObject:[NSNumber numberWithDouble:now+65] forKey:mid];
    [avatarPending removeObjectsForKeys:[batch allKeys]];
    avatarLoading=YES;nextAvatarBatch=now+.30;
    [NSThread detachNewThreadSelector:@selector(avatarWork:) toTarget:self withObject:[NSArray arrayWithObjects:token,batch,scope,nil]];
}
- (void)applicationWillResignActive:(UIApplication *)app { if(conversationTransition)[self finishConversationTransition]; [self cancelPendingComment];[self endMessagePress];chatTouchIdentity=nil;chatTouchList=nil;active=NO; [self stopVoicePlayback];[self abortVoice]; [self stopPresence]; touchingScreen=NO; }
- (void)applicationDidBecomeActive:(UIApplication *)app {
    BOOL resumed=!active; active=YES;
    if(resumed){
        [self retryProtectedSession];
    }
    if(uiReady && token && resumed && !restoringStartup) {
        if(conversationTransition)[self finishConversationTransition];
        if([pendingFIFO count])[self performSelector:@selector(drainPending) withObject:nil afterDelay:.1];
        if(chat)[self refreshMic];
        readViewportDirty=YES;
        // A temporary interruption must not re-run a search or rebuild an
        // unrelated tab. Restart visible media and foreground sync separately.
        bitmapScanNeeded=YES;
        [self scheduleMedia];
        if(chat && !quoteContext) recentGroupActivity=[NSDate timeIntervalSinceReferenceDate];
        if(chat && !quoteContext) { [self tick:nil]; return; }
        [self startForegroundPoll];
        if(!chat && section==0 && !searching && !detailNavigation && !mediaNavigation && !busy) {
            startingAutomaticRequest=YES; [self refresh]; startingAutomaticRequest=NO;
        }
    }
}
- (void)applicationDidReceiveMemoryWarning:(UIApplication *)app {
    [stampBuffer release];stampBuffer=nil;stampReady=0;
    clearComponentCaches();
    [[[NSThread currentThread] threadDictionary] removeObjectForKey:@"OCRichInfo"];
    [self closeImage];
    [timeLabels removeAllObjects];
    [alphabetKeys removeAllObjects];
    [feedModels removeAllObjects];
    if(!showingMoments && !momentAuthorDetail && !momentsFromProfile && ![momentStack count])[self discardFeed];
    // Preserve user preferences. They govern mute, pin and hidden state.
    [cardCache removeAllObjects];
    [forwardPreviewCache removeAllObjects];
    [noticeCache removeAllObjects];
    [bitmapCache removeAllObjects]; [bitmapOrder removeAllObjects];bitmapBytes=0; [bitmapFailures removeAllObjects];
    [mediaLinks removeAllObjects]; [pictureCache removeAllObjects]; [measureCache removeAllObjects]; [measureBackup removeAllObjects];
    ocClearTextMeasures();
    [self clearBubbleSnapshots];
}
- (void)persistPendingProfiles {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flushDeferredProfiles) object:nil];
    if(profilesPending && token && saveCache(profiles,[self profilesPath]))profilesPending=NO;
}
#if OC_MODERN_SDK
- (void)applicationDidEnterBackground:(UIApplication *)app {
    [self persistPendingProfiles];
    ocFlushTextMeasures();
    ocFlushEmojiProbe();
    ocFlushScrollTiming();
    [self stopPresence];
}
#endif
- (void)applicationWillTerminate:(UIApplication *)app { [self persistPendingProfiles]; ocFlushTextMeasures(); ocFlushEmojiProbe(); ocFlushScrollTiming(); [self abortVoice]; [self stopPresence]; [timer invalidate]; }
@end
int main(int argc,char **argv) {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSSetUncaughtExceptionHandler(&crashNote);
    startTime=CFAbsoluteTimeGetCurrent();
    startupNote(@"process entered");
    int result=UIApplicationMain(argc,argv,@"OldChatApplication",@"OldChat");
    [pool drain];
    return result;
}
