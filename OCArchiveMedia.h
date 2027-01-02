#ifndef OC_ARCHIVE_MEDIA_H
#define OC_ARCHIVE_MEDIA_H
#import "OCSharedWork.h"
#include <sys/stat.h>
// Only public store packages use this cache. Private chat files remain scoped
// by their own account and access path. Never persist a transient server URL.
static NSString *OCArchivePath(NSString *folder,long long mid){
    return [folder stringByAppendingPathComponent:[NSString stringWithFormat:@"media-%lld-orig.cip",mid]];
}
static BOOL OCArchiveValid(NSData *data,NSString *digest,long long expected){
    return [data length]>0 && [data length]<=2097152 && (expected<=0 || expected==(long long)[data length]) &&
           [digest length]==64 && [miniHash(data) isEqual:digest];
}
static NSData *OCArchiveBytes(id channel,NSString *folder,long long mid,NSString *digest,
                              long long expected,NSString *session){
    if(mid<=0 || ![folder length] || [digest length]!=64 || expected>2097152)return nil;
    NSString *path=OCArchivePath(folder,mid);
    NSArray *key=[NSArray arrayWithObjects:path,session ?: @"",nil];
    BOOL owner;
    NSArray *job=OCJoinFlight(key,&owner);
    if(owner){
        NSData *data=nil;
        NSException *failure=nil;
        @try{
            struct stat st;
            if(lstat([path fileSystemRepresentation],&st)==0 && S_ISREG(st.st_mode) &&
               st.st_size>0 && st.st_size<=2097152)
                data=[NSData dataWithContentsOfFile:path];
            if(!OCArchiveValid(data,digest,expected)){
                data=nil;
                NSDictionary *spec=[NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithLongLong:mid],@"media_id",@"orig",@"kind",nil];
                NSDictionary *params=[NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithInt:0],@"chat_id",[NSArray arrayWithObject:spec],@"items",nil];
                NSDictionary *links=[channel call:@"media.getUrls" params:params token:session];
                NSDictionary *link=[[links objectForKey:@"urls"] lastObject];
                if(number([link objectForKey:@"media_id"])==mid && !field(link,@"err")){
                    NSString *address=field(link,@"url"), *fallback=field(link,@"fallback_url");
                    if(address)data=[[[[CIPTransfer alloc] init] autorelease] get:address];
                    if(!data && fallback && ![fallback isEqual:address])data=[[[[CIPTransfer alloc] init] autorelease] get:fallback];
                    if(!OCArchiveValid(data,digest,expected))data=nil;
                    if(data){
                        [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
                        if([data writeToFile:path atomically:YES])chmod([path fileSystemRepresentation],0600);
                    }
                }
            }
        }@catch(NSException *ex){failure=[[ex retain] autorelease];}
        @finally{OCFinishFlight(key,job,data,failure);}
    }
    NSData *result=OCWaitFlight(job);
    return owner?result:(OCArchiveValid(result,digest,expected)?result:nil);
}
#endif
