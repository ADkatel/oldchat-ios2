#import <AudioToolbox/AudioToolbox.h>
#define OCInputAvailable 'aiav'
enum { VoiceRate=8000, VoiceLimit=60*VoiceRate*2 };
typedef struct {
    AudioQueueRef queue;
    unsigned char *samples;
    UInt32 bytes,category;
    BOOL failed,activated;
    volatile int stopping;
    OSStatus status;
    int stage;
} OCVoice;
static void voiceInput(void *context,AudioQueueRef queue,AudioQueueBufferRef b,const AudioTimeStamp *stamp,UInt32 packets,const AudioStreamPacketDescription *desc) {
    OCVoice *v=context;
    if(v->stopping)return;
    UInt32 n=MIN(b->mAudioDataByteSize,VoiceLimit-v->bytes);
    if(n) { memcpy(v->samples+44+v->bytes,b->mAudioData,n);v->bytes+=n; }
    if(v->bytes<VoiceLimit && !v->stopping) {
        OSStatus rc=AudioQueueEnqueueBuffer(queue,b,0,NULL);
        if(rc && !v->stopping){v->status=rc;v->stage=7;v->failed=YES;}
    }
}
static BOOL voiceAvailable(void) {
    UInt32 value=0,n=sizeof value;
    if(!AudioSessionGetProperty(OCInputAvailable,&n,&value))return value!=0;
    n=sizeof value;
    return !AudioSessionGetProperty(kAudioSessionProperty_CurrentHardwareInputNumberChannels,&n,&value) && value>0;
}
static void voiceRoute(void *ctx,AudioSessionPropertyID property,UInt32 size,const void *data) {
    [(id)ctx performSelectorOnMainThread:@selector(refreshMic) withObject:nil waitUntilDone:NO];
}
static void voiceInterrupt(void *ctx,UInt32 state) {
    [(id)ctx performSelectorOnMainThread:state==kAudioSessionBeginInterruption?@selector(abortVoice):@selector(refreshMic) withObject:nil waitUntilDone:NO];
}
static BOOL voiceStart(OCVoice *v) {
    memset(v,0,sizeof *v);
    if(!voiceAvailable())return NO;
    UInt32 n=sizeof v->category,category=kAudioSessionCategory_RecordAudio;
    v->stage=1;
    v->status=AudioSessionGetProperty(kAudioSessionProperty_AudioCategory,&n,&v->category);
    if(v->status)v->category=kAudioSessionCategory_AmbientSound;
    v->stage=2;
    if((v->status=AudioSessionSetProperty(kAudioSessionProperty_AudioCategory,sizeof category,&category)))return NO;
    v->activated=YES;
    v->stage=3;if((v->status=AudioSessionSetActive(true)))return NO;
    AudioStreamBasicDescription f={0};f.mSampleRate=VoiceRate;f.mFormatID=kAudioFormatLinearPCM;
    f.mFormatFlags=kLinearPCMFormatFlagIsSignedInteger|kLinearPCMFormatFlagIsPacked;
    f.mBytesPerFrame=f.mBytesPerPacket=2; f.mChannelsPerFrame=f.mFramesPerPacket=1; f.mBitsPerChannel=16;
    v->samples=malloc(VoiceLimit+44);
    v->stage=4;if(!v->samples || (v->status=AudioQueueNewInput(&f,voiceInput,v,NULL,NULL,0,&v->queue)))return NO;
    for(int i=0;i<3;i++) {
        AudioQueueBufferRef b=NULL;
        v->stage=5;if((v->status=AudioQueueAllocateBuffer(v->queue,1600,&b)) || (v->status=AudioQueueEnqueueBuffer(v->queue,b,0,NULL)))return NO;
    }
    v->stage=6;return !(v->status=AudioQueueStart(v->queue,NULL));
}
static NSData *voiceStop(OCVoice *v,BOOL keep) {
    v->stopping=1;
    if(v->queue) { AudioQueueStop(v->queue,true);AudioQueueDispose(v->queue,true);v->queue=NULL; }
    if(v->activated) {
        AudioSessionSetActive(false);
        AudioSessionSetProperty(kAudioSessionProperty_AudioCategory,sizeof v->category,&v->category);
        v->activated=NO;
    }
    unsigned char *p=v->samples;v->samples=NULL;
    if(!keep || !p || v->failed || v->bytes<VoiceRate*2){ free(p);return nil; }
    // Little-endian RIFF, PCM mono. No persistent recording is created.
    UInt32 size=v->bytes+36,rate=VoiceRate,bps=VoiceRate*2;
    memcpy(p,"RIFF",4);memcpy(p+4,&size,4);memcpy(p+8,"WAVEfmt ",8);
    UInt32 info=16,mono=0x00010001,align=0x00100002;
    memcpy(p+16,&info,4);memcpy(p+20,&mono,4);memcpy(p+24,&rate,4);memcpy(p+28,&bps,4);
    memcpy(p+32,&align,4);memcpy(p+36,"data",4);memcpy(p+40,&v->bytes,4);
    return [NSData dataWithBytesNoCopy:p length:v->bytes+44 freeWhenDone:YES];
}
static UIImage *voiceGlyph(void) {
    static UIImage *glyph;if(glyph)return glyph;
    UIGraphicsBeginImageContext(CGSizeMake(20,20));CGContextRef c=UIGraphicsGetCurrentContext();
    CGContextSetRGBStrokeColor(c,.24,.31,.38,1);CGContextSetLineCap(c,kCGLineCapRound);
    CGContextSetLineWidth(c,6);CGContextMoveToPoint(c,10,4);CGContextAddLineToPoint(c,10,9);CGContextStrokePath(c);
    CGContextSetLineWidth(c,1.8);CGContextMoveToPoint(c,4,8);CGContextAddCurveToPoint(c,4,17,16,17,16,8);
    CGContextMoveToPoint(c,10,15);CGContextAddLineToPoint(c,10,18);CGContextMoveToPoint(c,7,18);CGContextAddLineToPoint(c,13,18);
    CGContextStrokePath(c);glyph=[UIGraphicsGetImageFromCurrentImageContext() retain];UIGraphicsEndImageContext();return glyph;
}


#include <dlfcn.h>
@protocol OCVoicePlayer
- (id)initWithContentsOfURL:(NSURL *)url error:(NSError **)error;
- (void)setDelegate:(id)delegate;
- (BOOL)play;
- (void)stop;
@end
static UIImage *voiceWave(void) {
    static UIImage *mark;
    if(mark)return mark;
    UIGraphicsBeginImageContext(CGSizeMake(24,22));CGContextRef c=UIGraphicsGetCurrentContext();
    CGContextSetLineWidth(c,2.2);CGContextSetLineCap(c,kCGLineCapRound);
    for(int j=1;j>=0;j--) {
        if(j)CGContextSetRGBStrokeColor(c,1,1,1,.8);
        else CGContextSetRGBStrokeColor(c,.17,.24,.28,1);
        for(int i=0;i<3;i++) {
            CGFloat x=5+i*5,h=3+i*3;
            CGContextMoveToPoint(c,x,11-h+j);CGContextAddQuadCurveToPoint(c,x+1+h*.65,11+j,x,11+h+j);
        }
        CGContextStrokePath(c);
    }
    mark=[UIGraphicsGetImageFromCurrentImageContext() retain];UIGraphicsEndImageContext();return mark;
}
