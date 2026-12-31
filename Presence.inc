#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/select.h>

// WebSocket transports the same authenticated Noise frames as RPC.
static BOOL liveBytes(int fd,void *buf,size_t n,BOOL writeMode) {
    unsigned char *b=buf;
    while(n) {
        ssize_t k=writeMode?send(fd,b,n,0):recv(fd,b,n,0);
        if(k<0 && errno==EINTR)continue;
        if(k<=0)return NO;
        b+=k;n-=k;
    }
    return YES;
}
static BOOL liveRandom(unsigned char *buf,int n) {
    int f=open("/dev/urandom",O_RDONLY);if(f<0)return NO;
    BOOL ok=read(f,buf,n)==n;close(f);return ok;
}
static BOOL liveSend(int fd,int type,NSData *data) {
    NSUInteger n=[data length];if(n>65535)return NO;
    unsigned char h[8]={128|type,128|(n<126?n:126),n>>8,n};
    int off=n<126?2:4;
    if(!liveRandom(h+off,4))return NO;
    NSMutableData *packet=[NSMutableData dataWithBytes:h length:off+4];
    [packet appendData:data];
    unsigned char *p=[packet mutableBytes];
    for(NSUInteger i=0;i<n;i++)p[off+4+i]^=h[off+i%4];
    return liveBytes(fd,p,[packet length],YES);
}
static BOOL liveUpgrade(int fd) {
    struct sockaddr_in addr={0};addr.sin_len=sizeof addr;addr.sin_family=AF_INET;
    addr.sin_port=htons(80);addr.sin_addr.s_addr=inet_addr("39.106.204.155");
    int yes=1;struct timeval tv={8,0};
    if(setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof yes))return NO;
    setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&tv,sizeof tv);setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&tv,sizeof tv);
    int flags=fcntl(fd,F_GETFL,0);
    if(flags<0 || fcntl(fd,F_SETFL,flags|O_NONBLOCK)<0)return NO;
    if(connect(fd,(struct sockaddr *)&addr,sizeof addr)<0) {
        if(errno!=EINPROGRESS)return NO;
        fd_set wr;FD_ZERO(&wr);FD_SET(fd,&wr);
        int error=0;socklen_t len=sizeof error;
        if(select(fd+1,NULL,&wr,NULL,&tv)<=0 || getsockopt(fd,SOL_SOCKET,SO_ERROR,&error,&len) || error)return NO;
    }
    if(fcntl(fd,F_SETFL,flags)<0)return NO;
    unsigned char nonce[16],digest[20];if(!liveRandom(nonce,sizeof nonce))return NO;
    NSString *key=photoBase64(nonce,16);
    NSString *salt=[key stringByAppendingString:@"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"];
    CC_SHA1([salt UTF8String],(CC_LONG)[salt length],digest);
    NSString *req=[NSString stringWithFormat:@"GET /v3/ws HTTP/1.1\r\nHost: 39.106.204.155\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %@\r\nSec-WebSocket-Version: 13\r\n\r\n",key];
    if(!liveBytes(fd,(void *)[req UTF8String],[req length],YES))return NO;
    char hdr[4096];int n=0;
    while(n<4095) {
        if(!liveBytes(fd,hdr+n,1,NO))return NO;
        if(++n>=4 && !memcmp(hdr+n-4,"\r\n\r\n",4))break;
    }
    hdr[n]=0;NSString *r=[NSString stringWithUTF8String:hdr];
    if(![r hasPrefix:@"HTTP/1.1 101 "])return NO;
    BOOL up=NO,accept=NO;
    for(NSString *line in [r componentsSeparatedByString:@"\r\n"]) {
        if([[line lowercaseString] isEqual:@"upgrade: websocket"])up=YES;
        if([[line lowercaseString] hasPrefix:@"sec-websocket-accept:"] && [[[line substringFromIndex:21] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] isEqual:photoBase64(digest,20)])accept=YES;
    }
    return up && accept;
}
@interface OCPresence : NSObject {
    BOOL stopped;
    int channel;
}
- (void)stop;
- (void)run:(NSArray *)args;
@end
@implementation OCPresence
- (id)init { if((self=[super init]))channel=-1;return self; }
- (void)stop { @synchronized(self){stopped=YES;if(channel>=0)shutdown(channel,SHUT_RDWR);} }
- (BOOL)done { @synchronized(self){return stopped;} }
- (void)run:(NSArray *)args {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    NSString *path=[args objectAtIndex:2];int failures=0;
    while(![self done]) {
        NSAutoreleasePool *attempt=[[NSAutoreleasePool alloc] init];
        int fd=-1;NSString *phase=@"handshake"; BOOL ready=NO;
        @try {
            Wire *link=[[[Wire alloc] init] autorelease];
            NSDictionary *hello=[NSDictionary dictionaryWithObjectsAndKeys:@"hello",@"type",[args objectAtIndex:0],@"token",[args objectAtIndex:1],@"pts",[NSNumber numberWithBool:YES],@"foreground",nil];
            NSData *first=[link liveFrame:hello];
            phase=@"upgrade";fd=socket(AF_INET,SOCK_STREAM,0);
            @synchronized(self){channel=fd;}
            if(![self done] && fd>=0 && fd<FD_SETSIZE && liveUpgrade(fd) && liveSend(fd,2,first)) {
                phase=@"hello";NSTimeInterval last=[NSDate timeIntervalSinceReferenceDate],ping=last+25;
                unsigned beats=0;
                NSMutableData *parts=[NSMutableData data];
                int pendingOpcode=0;
                NSUInteger fragments=0;
                while(![self done]) {
                    NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
                    if(now-last>(ready?70:15))break;
                    if(ready && now>=ping) {
                        if(!liveSend(fd,2,[link liveFrame:pair(@"type",@"ping")]))break;
                        ping=now+25;beats++;
                    }
                    struct timeval tv={ready?MAX(1,(int)(ping-now)+1):15,0};
                    fd_set rd;FD_ZERO(&rd);FD_SET(fd,&rd);
                    int state=select(fd+1,&rd,NULL,NULL,&tv);
                    if(!state)continue;
                    if(state<0)break;
                    unsigned char h[2];if(!liveBytes(fd,h,2,NO) || (h[0]&112) || (h[1]&128))break;
                    int op=h[0]&15;unsigned len=h[1]&127;
                    if(len==126){unsigned char ext[2];if(!liveBytes(fd,ext,2,NO))break;len=ext[0]*256+ext[1];}
                    else if(len==127){unsigned char ext[8];if(!liveBytes(fd,ext,8,NO) || memcmp(ext,"\0\0\0\0\0",5))break;len=ext[5]*65536+ext[6]*256+ext[7];}
                    BOOL final=(h[0]&128)!=0;
                    if(len>262144 || (op>=8 && (!final || len>125)) || op==8)break;
                    if(op<8 && ((op==0)!=!!pendingOpcode || op>2 || len+[parts length]>262144 || ++fragments>256))break;
                    NSAutoreleasePool *packet=[[NSAutoreleasePool alloc] init];
                    BOOL ok=NO;
                    @try {
                        NSMutableData *body=[NSMutableData dataWithLength:len];
                        if(liveBytes(fd,[body mutableBytes],len,NO)) {
                            if(op<8){
                                if(!final || pendingOpcode){
                                    if(op)pendingOpcode=op;
                                    [parts appendData:body];
                                    if(final){
                                        op=pendingOpcode;pendingOpcode=0;
                                        body=[NSMutableData dataWithData:parts];[parts setLength:0];
                                    }else op=-1;
                                }
                                if(final)fragments=0;
                            }
                            // Only authenticated binary events can update application state.
                            if(op==-1 || op==1)ok=YES;
                            else if(op==9)ok=liveSend(fd,10,body);
                            else if(op==10){ok=YES;if(ready)last=[NSDate timeIntervalSinceReferenceDate];}
                            else if(op==2) {
                                NSDictionary *event=[link liveEvent:body];
                                NSString *kind=[event objectForKey:@"type"];
                                last=[NSDate timeIntervalSinceReferenceDate];
                                if([kind isEqual:@"hello_ok"] || (ready && [kind isEqual:@"pong"] && (beats==1 || beats%10==0))) {
                                    ready=YES; failures=0;phase=@"connected";
                                    [[NSString stringWithFormat:@"hello_ok beats=%u %@",beats,[NSDate date]] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                                }
                                if(ready && [kind isEqual:@"msg"]) {
                                    long long cid=number([event objectForKey:@"chat_id"]),seq=number([record([event objectForKey:@"message"]) objectForKey:@"seq"] ?: [event objectForKey:@"seq"]);
                                    if(cid>0 && seq>0) [[args objectAtIndex:3] performSelectorOnMainThread:@selector(liveTip:) withObject:[NSArray arrayWithObjects:self,[NSNumber numberWithLongLong:cid],[NSNumber numberWithLongLong:seq],nil] waitUntilDone:NO];
                                }
                                ok=![kind isEqual:@"error"] && ![kind isEqual:@"kick"];
                            }
                        }
                    } @catch(NSException *error) { ok=NO; }
                    [packet drain];
                    if(!ok)break;
                }
            }
        } @catch(NSException *e) {}
        @synchronized(self){channel=-1;if(fd>=0)close(fd);}
        if(![self done]){
            [[NSString stringWithFormat:@"retry phase=%@ %@",phase,[NSDate date]] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            if(failures<5)failures++;
            for(int i=0;i<(1<<failures) && ![self done];i++)sleep(1);
        }
        [attempt drain];
    }
    [pool drain];
}
@end

