// The exception may belong to the inner pool. Move its lifetime into the
// caller's pool before propagating through a chunk or a complete photo.
static NSException *uploadFailure(NSException *error,NSAutoreleasePool *inner){
    [error retain];
    [inner drain];
    return [error autorelease];
}
static NSString *photoBase64(const unsigned char *bytes,NSUInteger length) {
    static const char alphabet[]="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    NSMutableData *encoded=[NSMutableData dataWithLength:4*((length+2)/3)];
    char *out=[encoded mutableBytes];
    for(NSUInteger i=0;i<length;i+=3) {
        unsigned n=(unsigned)bytes[i]<<16;
        if(i+1<length) n|=(unsigned)bytes[i+1]<<8;
        if(i+2<length) n|=bytes[i+2];
        *out++=alphabet[(n>>18)&63]; *out++=alphabet[(n>>12)&63];
        *out++=i+1<length?alphabet[(n>>6)&63]:'=';
        *out++=i+2<length?alphabet[n&63]:'=';
    }
    return [[[NSString alloc] initWithData:encoded encoding:NSASCIIStringEncoding] autorelease];
}

static NSNumber *uploadWithRef(Wire *wire,NSString *token,NSData *data,NSDictionary *params,BOOL dimensions,NSString **ref) {
    if(dimensions && (number([params objectForKey:@"width"])<=0 || number([params objectForKey:@"height"])<=0))
        [NSException raise:@"OldChat" format:@"%@",OCT(@"缺少图片尺寸",@"Missing image dimensions")];
    NSUInteger length=[data length];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256([data bytes],(CC_LONG)length,hash);
    char hex[CC_SHA256_DIGEST_LENGTH*2+1];
    for(unsigned i=0;i<sizeof hash;i++) snprintf(hex+2*i,3,"%02x",hash[i]);
    NSString *digest=[NSString stringWithUTF8String:hex];
    NSNumber *size=[NSNumber numberWithUnsignedInteger:length];
    NSDictionary *check=[wire call:@"media.check" params:[NSDictionary dictionaryWithObjectsAndKeys:digest,@"sha256",size,@"size",nil] token:token];
    NSDictionary *source=check;
    id mid=number([check objectForKey:@"exists"])?momentNumber([check objectForKey:@"media_id"]):nil;
    if(!mid) {
        NSDictionary *init=[wire call:@"media.uploadInit" params:[NSDictionary dictionaryWithObjectsAndKeys:digest,@"sha256",size,@"size",[params objectForKey:@"mime"] ?: @"image/jpeg",@"mime",[params objectForKey:@"filename"] ?: @"photo.jpg",@"filename",@"proxy",@"transport",nil] token:token];
        source=init;
        mid=number([init objectForKey:@"exists"])?momentNumber([init objectForKey:@"media_id"]):nil;
        if(!mid) {
            id uploadID=[init objectForKey:@"upload_id"];
            if(!uploadID) [NSException raise:@"OldChat" format:OCT(@"服务器未返回上传编号",@"Missing upload ID")];
            for(NSUInteger offset=0;offset<length;) {
                NSAutoreleasePool *part=[[NSAutoreleasePool alloc] init];
                NSUInteger bytes=MIN((NSUInteger)96*1024,length-offset);
                NSUInteger next=0;
                @try {
                    NSString *encoded=photoBase64((const unsigned char *)[data bytes]+offset,bytes);
                    NSDictionary *reply=[wire call:@"media.uploadChunk" params:[NSDictionary dictionaryWithObjectsAndKeys:uploadID,@"upload_id",[NSNumber numberWithUnsignedInteger:offset],@"offset",encoded,@"data_b64",nil] token:token];
                    next=(NSUInteger)number([reply objectForKey:@"next_offset"]);
                } @catch(NSException *error) { @throw uploadFailure(error,part); }
                [part drain];
                if(next!=offset+bytes) [NSException raise:@"OldChat" format:OCT(@"上传位置不一致",@"Upload offset mismatch")];
                offset=next;
            }
            NSMutableDictionary *completeParams=[NSMutableDictionary dictionaryWithObject:uploadID forKey:@"upload_id"];
            if(dimensions) {
                [completeParams setObject:[params objectForKey:@"width"] forKey:@"width"];
                [completeParams setObject:[params objectForKey:@"height"] forKey:@"height"];
            }
            NSDictionary *complete=[wire call:@"media.uploadComplete" params:completeParams token:token];
            source=complete; mid=momentNumber([complete objectForKey:@"media_id"]);
        }
    }
    if(number(mid)<=0) [NSException raise:@"OldChat" format:OCT(@"服务器未返回媒体编号",@"Missing media ID")];
    if(ref)*ref=publicImageRef(mid,source);
    return mid;
}
static NSNumber *uploadMediaBytes(Wire *wire,NSString *token,NSData *data,NSDictionary *params,BOOL dimensions){
    return uploadWithRef(wire,token,data,params,dimensions,NULL);
}
