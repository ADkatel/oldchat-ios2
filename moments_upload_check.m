// Offline test of the same chunk uploader and post submission used by main.m.
#import <Foundation/Foundation.h>
#import "OCRecords.h"
#include <openssl/sha.h>
#include <assert.h>
#define CC_SHA256 SHA256
#define CC_SHA256_DIGEST_LENGTH SHA256_DIGEST_LENGTH
#define CC_LONG unsigned long
#define OCT(zh,en) (en)
@interface Wire : NSObject {
@public
    unsigned checks,inits,parts,completes,creates;
    BOOL badOffset,connectionLost,missingPhoto;
}
- (NSDictionary *)call:(NSString *)method params:(NSDictionary *)params token:(NSString *)ticket;
@end
#include "OCMediaUpload.inc"
@implementation Wire
- (NSDictionary *)existing:(int)mid {
    NSNumber *identifier=[NSNumber numberWithInt:mid];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"exists",identifier,@"media_id",
            publicImageRef(identifier,nil),@"media_ref",nil];
}
- (NSDictionary *)call:(NSString *)method params:(NSDictionary *)p token:(NSString *)ticket {
    assert([ticket isEqual:@"fixture"]);
    if([method isEqual:@"media.check"]) {
        checks++;
        if(checks==1)return [self existing:802];
        return pair(@"exists",[NSNumber numberWithBool:NO]);
    }
    if([method isEqual:@"media.uploadInit"]){
        inits++;
        if(inits==1)return !badOffset?[self existing:803]:pair(@"upload_id",@"local");
        return pair(@"upload_id",@"local");
    }
    if([method isEqual:@"media.uploadChunk"]){
        parts++;
        if(connectionLost && parts==2)[NSException raise:@"Fixture" format:@"Connection lost"];
        NSUInteger bytes=number([p objectForKey:@"offset"])?7:96*1024;
        assert([[p objectForKey:@"data_b64"] length]==4*((bytes+2)/3));
        return pair(@"next_offset",[NSNumber numberWithLongLong:badOffset?0:number([p objectForKey:@"offset"])+bytes]);
    }
    if([method isEqual:@"media.uploadComplete"]){
        completes++;
        return completes==1?[self existing:804]:pair(@"media_id",@"805");
    }
    assert([method isEqual:@"moments.create"]);
    creates++;
    NSArray *ids=[p objectForKey:@"media_ids"],*refs=[p objectForKey:@"media_urls"];
    assert(![p objectForKey:@"photos"] && [ids count]==4 && [refs count]==4);
    for(unsigned i=0;i<4;i++){
        assert(number([ids objectAtIndex:i])==802+i);
        assert(([[refs objectAtIndex:i] isEqual:[NSString stringWithFormat:@"ocmedia://pub/%u/orig",802+i]]));
    }
    if(missingPhoto)refs=[refs subarrayWithRange:NSMakeRange(0,3)];
    // The receiving Android app reads only the reference array.
    return pair(@"moment",[NSDictionary dictionaryWithObjectsAndKeys:@"517",@"id",refs,@"media_urls",nil]);
}
@end
@interface Fixture : NSObject { @public Wire *wire; }
@end
@implementation Fixture
- (NSNumber *)uploadPhotoMedia:(NSDictionary *)p ticket:(NSString *)t reference:(NSString **)ref {
    return uploadWithRef(wire,t,[p objectForKey:@"data"],p,YES,ref);
}
#include "OCDraft.inc"
@end
int main(void){
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    Fixture *fixture=[[Fixture alloc] init];
    NSMutableArray *photos=[NSMutableArray array];
    for(int i=0;i<4;i++){
        NSMutableData *bytes=[NSMutableData dataWithLength:96*1024+7];
        ((unsigned char *)[bytes mutableBytes])[0]=i;
        [photos addObject:[NSDictionary dictionaryWithObjectsAndKeys:bytes,@"data",@"120",@"width",@"100",@"height",nil]];
    }
    Wire *wire=fixture->wire=[[Wire alloc] init];
    NSDictionary *result=[fixture uploadDraft:@"local.momentPhoto" params:pair(@"photos",photos) ticket:@"fixture"];
    assert([momentPictures([result objectForKey:@"moment"]) count]==4);
    assert(wire->checks==4 && wire->inits==3 && wire->parts==4 && wire->completes==2 && wire->creates==1);
    [wire release];wire=fixture->wire=[[Wire alloc] init];wire->badOffset=YES;
    BOOL stopped=NO;
    @try { [fixture uploadDraft:@"local.momentPhoto" params:pair(@"photos",photos) ticket:@"fixture"]; }
    @catch(NSException *error){stopped=[[error reason] isEqual:@"Upload offset mismatch"];}
    assert(stopped && !wire->creates && !wire->completes);
    [wire release];wire=fixture->wire=[[Wire alloc] init];wire->connectionLost=YES;
    stopped=NO;
    @try { [fixture uploadDraft:@"local.momentPhoto" params:pair(@"photos",photos) ticket:@"fixture"]; }
    @catch(NSException *error){stopped=[[error reason] isEqual:@"Connection lost"];}
    assert(stopped && wire->parts==2 && !wire->completes && !wire->creates);
    [wire release];wire=fixture->wire=[[Wire alloc] init];wire->missingPhoto=YES;
    stopped=NO;
    @try { [fixture uploadDraft:@"local.momentPhoto" params:pair(@"photos",photos) ticket:@"fixture"]; }
    @catch(NSException *error){stopped=[[error reason] hasPrefix:@"Missing photo confirmation"];}
    assert(stopped && wire->creates==1);
    puts("PASS nested chunk exception, incomplete server confirmation, no repeated create");
    [wire release];[fixture release];[pool drain];
    puts("PASS four-photo mock RPC: check/init hits, chunked upload, missing ref, Android URLs, abort on offset mismatch");
    return 0;
}
