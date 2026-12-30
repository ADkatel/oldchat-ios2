// Off-device state tests. No Security.framework or real accounts are accessed.
#import <Foundation/Foundation.h>
#import "OCRecords.h"
#include <assert.h>
typedef int OSStatus;
typedef id CFTypeRef;
typedef NSDictionary *CFDictionaryRef;
enum { errSecSuccess=0,errSecParam=-50,errSecInteractionNotAllowed=-25308,
       errSecDecode=-26275,errSecDuplicateItem=-25299,errSecItemNotFound=-25300 };
#define kSecClass @"class"
#define kSecAttrAccount @"account"
#define kSecAttrService @"service"
#define kSecClassGenericPassword @"generic"
#define kSecValueData @"data"
#define kSecReturnData @"returnData"
#define kCFBooleanTrue [NSNumber numberWithBool:YES]
#define CFGetTypeID(v) [(v) isKindOfClass:[NSData class]]
#define CFDataGetTypeID() YES
#define CFRelease(v) [(v) release]
static NSString *OCDataRoot(void){return [[[NSProcessInfo processInfo] environment] objectForKey:@"OC_TEST_ROOT"];}
static BOOL denied,wrongValue;
static NSMutableDictionary *items;
static NSString *slot(NSDictionary *q){
    assert([[q objectForKey:kSecClass] isEqual:kSecClassGenericPassword]);
    assert([[q objectForKey:kSecAttrService] isEqual:@"local.adkatel.oldchat2"]);
    return [q objectForKey:kSecAttrAccount];
}
static OSStatus SecItemAdd(NSDictionary *q,void *unused){
    if(denied)return errSecInteractionNotAllowed;
    if([items objectForKey:slot(q)])return errSecDuplicateItem;
    [items setObject:[q objectForKey:kSecValueData] forKey:slot(q)];
    return errSecSuccess;
}
static OSStatus SecItemUpdate(NSDictionary *q,NSDictionary *value){
    if(denied)return errSecInteractionNotAllowed;
    [items setObject:[value objectForKey:kSecValueData] forKey:slot(q)];
    return errSecSuccess;
}
static OSStatus SecItemCopyMatching(NSDictionary *q,id *out){
    if(denied)return errSecInteractionNotAllowed;
    assert([[q objectForKey:kSecReturnData] boolValue]);
    NSData *data=[items objectForKey:slot(q)];
    *out=wrongValue?[[NSData alloc] init]:[data retain];
    return data?errSecSuccess:errSecItemNotFound;
}
#include "OCSession.inc"

int main(void){
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    assert([OCDataRoot() length]>0);
    items=[NSMutableDictionary dictionary];
    long long uid=0;
    BOOL defer=YES;
    NSNumber *account=[NSNumber numberWithInt:17];
    assert(!restoreSessionSlot(&uid,nil,&defer) && !defer);
    denied=YES;
    assert(saveSession(@"test-one",17)==errSecInteractionNotAllowed);
    assert(!restoreSessionSlot(&uid,nil,&defer) && defer && !uid);
    denied=NO;
    assert(saveSession(@"test-one",17)==errSecSuccess);
    assert([restoreSessionSlot(&uid,nil,&defer) isEqual:@"test-one"] && uid==17 && !defer);
    assert(saveSessionSlot(@"test-one",17,account)==errSecSuccess);
    assert(saveSessionSlot(@"test-two",19,account)==errSecParam);
    assert(saveSession(@"test-two",19)==errSecSuccess);
    assert([restoreSessionSlot(&uid,nil,&defer) isEqual:@"test-two"] && uid==19);
    assert([restoreSessionSlot(&uid,account,NULL) isEqual:@"test-one"] && uid==17);
    wrongValue=YES;
    assert(saveSession(@"test-three",19)==errSecDecode);
    wrongValue=NO;
    [items setObject:[@"xyz\ntest" dataUsingEncoding:NSUTF8StringEncoding] forKey:@"session"];
    assert(!restoreSessionSlot(&uid,nil,&defer) && !defer);
    NSString *log=[NSString stringWithContentsOfFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/session-save.txt"]
                                            encoding:NSUTF8StringEncoding error:NULL];
    assert([log rangeOfString:@"verify -26275"].location!=NSNotFound && [log rangeOfString:@"test-three"].location==NSNotFound);
    puts("PASS simulated keychain locked/unlocked, write/read-back, replacement, account isolation, corrupt data");
    [pool drain];return 0;
}
