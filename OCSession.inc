// Only status codes are recorded. Do not persist credentials outside Keychain.
static void sessionStatus(NSString *stage,OSStatus code) {
    NSString *path=[OCDataRoot() stringByAppendingPathComponent:@"tmp/session-health.txt"];
    NSString *state=[NSString stringWithFormat:@"%@ %@ %ld\n",[[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleVersion"],stage,(long)code];
    [state writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    // A new process reading the keychain must not erase the previous write result.
    if([stage isEqual:@"verify"] || [stage isEqual:@"write"])
        [state writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/session-save.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
static NSMutableDictionary *sessionQuery(void) {
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:
        (id)kSecClassGenericPassword,(id)kSecClass,
        @"local.adkatel.oldchat2",(id)kSecAttrService,
        @"session",(id)kSecAttrAccount,nil];
}

static NSMutableDictionary *accountSessionQuery(NSNumber *account) {
    NSMutableDictionary *query=sessionQuery();
    if(account) [query setObject:[NSString stringWithFormat:@"session-%@",account] forKey:(id)kSecAttrAccount];
    return query;
}
static OSStatus saveSessionSlot(NSString *key,long long userID,NSNumber *account) {
    NSMutableDictionary *query=accountSessionQuery(account);
    if(![key length] || userID<=0 || (account && number(account)!=userID))return errSecParam;
    NSData *data=[[NSString stringWithFormat:@"%lld\n%@",userID,key]
                  dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableDictionary *entry=[[query mutableCopy] autorelease];
    [entry setObject:data forKey:(id)kSecValueData];
    OSStatus rc=SecItemAdd((CFDictionaryRef)entry,NULL);
    if(rc==errSecDuplicateItem) {
        NSDictionary *values=[NSDictionary dictionaryWithObject:data forKey:(id)kSecValueData];
        rc=SecItemUpdate((CFDictionaryRef)query,(CFDictionaryRef)values);
    }
    if(rc==errSecSuccess) {
        // Some old installations report success but cannot read the item back.
        [query setObject:(id)kCFBooleanTrue forKey:(id)kSecReturnData];
        CFTypeRef check=NULL;
        rc=SecItemCopyMatching((CFDictionaryRef)query,&check);
        if(rc==errSecSuccess && (!check || CFGetTypeID(check)!=CFDataGetTypeID() || ![data isEqual:(NSData *)check]))rc=errSecDecode;
        if(check)CFRelease(check);
        sessionStatus(account?@"slot-verify":@"verify",rc);
    } else sessionStatus(account?@"slot-write":@"write",rc);
    return rc;
}
static OSStatus saveSession(NSString *key,long long userID) {
    return saveSessionSlot(key,userID,nil);
}
static NSString *restoreSessionSlot(long long *userID,NSNumber *account,BOOL *retry) {
    if(retry)*retry=NO;
    NSMutableDictionary *query=accountSessionQuery(account);
    [query setObject:(id)kCFBooleanTrue forKey:(id)kSecReturnData];
    CFTypeRef data=NULL;
    OSStatus rc=SecItemCopyMatching((CFDictionaryRef)query,&data);
    if(rc!=errSecSuccess || !data || CFGetTypeID(data)!=CFDataGetTypeID()){
        if(retry)*retry=(rc==errSecInteractionNotAllowed);
        if(data)CFRelease(data);
        sessionStatus(account?@"slot-read":@"read",rc!=errSecSuccess?rc:errSecDecode);
        return nil;
    }
    NSString *record=[[[NSString alloc] initWithData:(NSData *)data encoding:NSUTF8StringEncoding] autorelease];
    CFRelease(data);
    if(!record){sessionStatus(@"format",errSecDecode);return nil;}
    NSRange split=[record rangeOfString:@"\n"];
    if(split.location==NSNotFound || NSMaxRange(split)>=[record length]){sessionStatus(@"format",errSecDecode);return nil;}
    NSString *accountText=[record substringToIndex:split.location];
    long long parsed=number(accountText);
    if(parsed<=0 || !OCValidCursor(accountText) || (account && number(account)!=parsed)){
        sessionStatus(@"format",errSecDecode);return nil;
    }
    sessionStatus(account?@"slot-read":@"read",errSecSuccess);
    *userID=parsed;
    return [record substringFromIndex:NSMaxRange(split)];
}


