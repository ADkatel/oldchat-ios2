#ifndef OC_SETTINGS_AUDIT_H
#define OC_SETTINGS_AUDIT_H

// Pure Foundation helpers shared by Settings.inc and the offline audit tests.
static BOOL ocClientParseUnsignedPart(NSString *token,long long *out) {
    if(![token isKindOfClass:[NSString class]])return NO;
    NSUInteger length=[token length];
    if(!length)return NO;
    long long value=0;
    for(NSUInteger i=0;i<length;i++){
        unichar c=[token characterAtIndex:i];
        if(c<'0' || c>'9')return NO;
        if(value>922337203685477580LL || (value==922337203685477580LL && c-'0'>7))return NO;
        value=value*10+(c-'0');
    }
    *out=value;
    return YES;
}
static BOOL ocClientParsePrereleaseNumber(NSString *token,long long *out) {
    if(![token isKindOfClass:[NSString class]] || ![token length])return NO;
    for(NSUInteger i=0;i<[token length];i++){
        unichar c=[token characterAtIndex:i];
        if(c<'0' || c>'9')return NO;
    }
    return ocClientParseUnsignedPart(token,out);
}
static BOOL ocClientVersionParse(NSString *tag,long long out[4],NSArray **prerelease) {
    for(int i=0;i<4;i++)out[i]=0;
    if(prerelease)*prerelease=nil;
    if(![tag isKindOfClass:[NSString class]])return NO;
    NSString *s=[tag stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if([s hasPrefix:@"v"] || [s hasPrefix:@"V"])s=[s substringFromIndex:1];
    if(![s length])return NO;
    NSRange dash=[s rangeOfString:@"-"];
    NSString *core=dash.location==NSNotFound?s:[s substringToIndex:dash.location];
    NSString *suffix=dash.location==NSNotFound?nil:[s substringFromIndex:dash.location+1];
    NSArray *parts=[core componentsSeparatedByString:@"."];
    if([parts count]<1 || [parts count]>4)return NO;
    for(NSUInteger i=0;i<[parts count];i++){
        if(!ocClientParseUnsignedPart([parts objectAtIndex:i],&out[i]))return NO;
    }
    if(suffix){
        if(![suffix length])return NO;
        NSArray *tokens=[suffix componentsSeparatedByString:@"."];
        if(![tokens count])return NO;
        for(NSString *token in tokens){
            if(![token length])return NO;
            for(NSUInteger i=0;i<[token length];i++){
                unichar c=[token characterAtIndex:i];
                BOOL allowed=(c>='0' && c<='9') || (c>='a' && c<='z') ||
                    (c>='A' && c<='Z') || c=='-';
                if(!allowed)return NO;
            }
        }
        if(prerelease)*prerelease=tokens;
    }
    return YES;
}
static BOOL ocStableReleaseTag(NSString *tag) {
    long long parts[4];
    NSArray *suffix=nil;
    return ocClientVersionParse(tag,parts,&suffix) && !suffix;
}
// Returns 1 when candidate is newer, -1 when older, 0 when equal or invalid.
// The valid out-parameter distinguishes an invalid tag from a valid equal tag.
static int ocClientCompareVersion(NSString *candidate,NSString *current,BOOL *valid) {
    if(valid)*valid=NO;
    long long a[4],b[4];NSArray *ap=nil,*bp=nil;
    if(!ocClientVersionParse(candidate,a,&ap) || !ocClientVersionParse(current,b,&bp))return 0;
    if(valid)*valid=YES;
    for(int i=0;i<4;i++){
        if(a[i]>b[i])return 1;
        if(a[i]<b[i])return -1;
    }
    if(!ap && !bp)return 0;
    if(!ap)return 1;   // release is newer than prerelease
    if(!bp)return -1;
    NSUInteger count=MAX([ap count],[bp count]);
    for(NSUInteger i=0;i<count;i++){
        if(i>=[ap count])return -1;
        if(i>=[bp count])return 1;
        NSString *x=[ap objectAtIndex:i],*y=[bp objectAtIndex:i];
        long long xn=0,yn=0;
        BOOL xnum=ocClientParsePrereleaseNumber(x,&xn);
        BOOL ynum=ocClientParsePrereleaseNumber(y,&yn);
        if(xnum && ynum){
            if(xn>yn)return 1;
            if(xn<yn)return -1;
        }else if(xnum!=ynum)return xnum?-1:1;
        else {
            NSComparisonResult order=[x caseInsensitiveCompare:y];
            if(order==NSOrderedDescending)return 1;
            if(order==NSOrderedAscending)return -1;
        }
    }
    return 0;
}
// Read at most limit bytes, and drop an incomplete trailing UTF-8 sequence
// when the file was longer than the cap. The file is never read in full first.
static NSData *ocDiagnosticReadCapped(NSString *path,NSUInteger limit,BOOL *truncated) {
    if(truncated)*truncated=NO;
    if(!limit)return nil;
    NSFileHandle *handle=[NSFileHandle fileHandleForReadingAtPath:path];
    if(!handle)return nil;
    unsigned long long fileSize=[handle seekToEndOfFile];
    [handle seekToFileOffset:0];
    NSData *data=[handle readDataOfLength:limit];
    [handle closeFile];
    if(!data)return nil;
    BOOL cut=fileSize>(unsigned long long)limit;
    if(truncated)*truncated=cut;
    if(!cut || ![data length])return data;
    NSMutableData *trimmed=[NSMutableData dataWithData:data];
    const unsigned char *bytes=[trimmed bytes];
    NSUInteger length=[trimmed length];
    NSUInteger start=length;
    while(start>0 && (bytes[start-1]&0xC0)==0x80)start--;
    if(start>0){
        unsigned char lead=bytes[start-1];
        NSUInteger need=0;
        if((lead&0x80)==0)need=1;
        else if((lead&0xE0)==0xC0)need=2;
        else if((lead&0xF0)==0xE0)need=3;
        else if((lead&0xF8)==0xF0)need=4;
        if(!need || start-1+need>length)[trimmed setLength:start-1];
    }
    return trimmed;
}
// Exception files contain raw NSException reasons and payload fragments.
// Keep only a bounded exception class/token and never export the reason text.
static NSString *ocSanitizedExceptionText(NSData *data) {
    NSString *raw=data?[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease]:nil;
    NSString *category=@"unknown";
    if(raw){
        NSArray *lines=[raw componentsSeparatedByString:@"\n"];
        if([lines count]>1){
            NSString *name=[[lines objectAtIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            BOOL safe=[name length]>0 && [name length]<=48 &&
                ([name hasPrefix:@"OldChat"] || [name hasPrefix:@"NS"]);
            for(NSUInteger i=0;safe && i<[name length];i++){
                unichar c=[name characterAtIndex:i];
                if(!((c>='0'&&c<='9')||(c>='a'&&c<='z')||(c>='A'&&c<='Z')||c=='.'||c=='_'||c=='-'))safe=NO;
            }
            if(safe)category=name;
        }
    }
    return [NSString stringWithFormat:@"category=%@\nraw exception reason omitted\n",category];
}

#endif
