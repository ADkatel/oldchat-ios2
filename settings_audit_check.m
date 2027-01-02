#import <Foundation/Foundation.h>
#include <stdio.h>
#include <unistd.h>
#include "OCSettingsAudit.h"

static int failures=0;
#define CHECK(x) do{if(!(x)){fprintf(stderr,"FAIL %s:%d: %s\n",__FILE__,__LINE__,#x);failures++;}}while(0)

static int compare(NSString *a,NSString *b,BOOL *valid){return ocClientCompareVersion(a,b,valid);}

int main(void) {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    BOOL valid=NO;
    CHECK(ocStableReleaseTag(@"v1.0.0") && ocStableReleaseTag(@"1.0"));
    CHECK(!ocStableReleaseTag(@"v1.1.0-rc.1") && !ocStableReleaseTag(nil));
    CHECK(compare(@"v1.0.0",@"1.0",&valid)==0 && valid);
    CHECK(compare(@"v1.0.1",@"1.0",&valid)>0 && valid);
    CHECK(compare(@"v1.0.0",@"0.5.25",&valid)>0 && valid);
    CHECK(compare(@"0.5.20-beta.10",@"0.5.20-beta.2",&valid)>0 && valid);
    CHECK(compare(@"0.5.20-beta.2",@"0.5.20-beta.10",&valid)<0 && valid);
    CHECK(compare(@"0.5.20",@"0.5.20-beta.99",&valid)>0 && valid);
    CHECK(compare(@"0.5.20-beta.99",@"0.5.20",&valid)<0 && valid);
    CHECK(compare(@"v0.5.20",@"0.5.20",&valid)==0 && valid);
    CHECK(compare(@"0.5.20-rc.1",@"0.5.20-beta.9",&valid)>0 && valid);
    CHECK(compare(@"0.5.20-alpha",@"0.5.20-alpha.1",&valid)<0 && valid);
    const char *invalid[]={"","0.5.20-","0.5.20-beta..1","0.5.20+meta","0.5.x","0.5.20.0.1","v","0.5.20-beta_"};
    for(unsigned i=0;i<sizeof(invalid)/sizeof(*invalid);i++){
        NSString *tag=[NSString stringWithUTF8String:invalid[i]];
        valid=NO;
        (void)compare(tag,@"0.5.20",&valid);
        CHECK(!valid);
    }

    NSMutableData *payload=[NSMutableData data];
    [payload appendData:[@"A" dataUsingEncoding:NSUTF8StringEncoding]];
    for(int i=0;i<10;i++) [payload appendData:[@"中" dataUsingEncoding:NSUTF8StringEncoding]];
    NSString *path=[NSString stringWithFormat:@"/tmp/oc-settings-audit-%d.txt",(int)getpid()];
    CHECK([payload writeToFile:path atomically:YES]);
    BOOL truncated=NO;
    NSData *cut=ocDiagnosticReadCapped(path,2,&truncated);
    CHECK(truncated && cut && [[[NSString alloc] initWithData:cut encoding:NSUTF8StringEncoding] autorelease]);
    CHECK([[[[NSString alloc] initWithData:cut encoding:NSUTF8StringEncoding] autorelease] isEqual:@"A"]);
    NSData *whole=ocDiagnosticReadCapped(path,4,&truncated);
    CHECK(truncated && whole && [[[NSString alloc] initWithData:whole encoding:NSUTF8StringEncoding] autorelease]);
    CHECK([[[[NSString alloc] initWithData:whole encoding:NSUTF8StringEncoding] autorelease] isEqual:@"A中"]);
    NSData *small=ocDiagnosticReadCapped(path,1000,&truncated);
    CHECK(!truncated && small && [small length]==[payload length]);
    unlink([path fileSystemRepresentation]);

    NSData *raw=[@"0.5.20 pid=7 date\nOldChat\nexception reason secret account 12345\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *sanitized=ocSanitizedExceptionText(raw);
    CHECK([sanitized rangeOfString:@"category=OldChat"].location!=NSNotFound);
    CHECK([sanitized rangeOfString:@"secret"].location==NSNotFound);
    CHECK([sanitized rangeOfString:@"12345"].location==NSNotFound);
    NSData *bad=[@"0.5.20 pid=7 date\nBad<>Name!\nprivate payload\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *safe=ocSanitizedExceptionText(bad);
    CHECK([safe rangeOfString:@"category=unknown"].location!=NSNotFound);
    CHECK([safe rangeOfString:@"private"].location==NSNotFound);
    NSData *system=[@"0.5.20 pid=7 date\nNSInvalidArgumentException\nprivate payload\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *systemSafe=ocSanitizedExceptionText(system);
    CHECK([systemSafe rangeOfString:@"category=NSInvalidArgumentException"].location!=NSNotFound);
    CHECK([systemSafe rangeOfString:@"private"].location==NSNotFound);

    [pool drain];
    if(failures)return 1;
    printf("PASS settings audit fixtures\n");
    return 0;
}
