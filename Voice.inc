#import <AudioToolbox/AudioToolbox.h>
#define OCInputAvailable 'aiav'
enum { VoiceRate=8000, VoiceLimit=60*VoiceRate*2 };
typedef struct {
    AudioQueueRef queue;
    unsigned char *samples,*spare,*complete;
    pthread_mutex_t lock;
    BOOL lockReady;
    UInt32 bytes,category;
    BOOL failed,activated;
    volatile int stopping;
    OSStatus status;
    int stage;
} OCVoice;
static BOOL voiceCancelZone(CGFloat start,CGFloat current){ return current<start-40; }
// Exchange buffers at an exact PCM boundary. No allocation, UI, file access
// or session restart on the AudioQueue callback thread.
static void voiceAppend(OCVoice *v,const unsigned char *src,UInt32 length) {
    while(length){
        UInt32 n=MIN(length,VoiceLimit-v->bytes);
        memcpy(v->samples+44+v->bytes,src,n);
        v->bytes+=n;src+=n;length-=n;
        if(v->bytes==VoiceLimit){
            // Holding cancel can occupy both minutes. Freeze at the exact
            // boundary without overwriting either clip. When the finger
            // returns, voiceDrain releases the first and supplies a spare.
            if(!v->spare)return;
            v->complete=v->samples;v->samples=v->spare;v->spare=NULL;v->bytes=0;
        }
    }
}
static void voiceInput(void *context,AudioQueueRef queue,AudioQueueBufferRef b,const AudioTimeStamp *stamp,UInt32 packets,const AudioStreamPacketDescription *desc) {
    OCVoice *v=context;
    if(v->stopping)return;
    pthread_mutex_lock(&v->lock);
    if(!v->stopping && !v->failed)voiceAppend(v,b->mAudioData,b->mAudioDataByteSize);
    BOOL more=!v->failed && !v->stopping;
    pthread_mutex_unlock(&v->lock);
    if(more) {
        OSStatus rc=AudioQueueEnqueueBuffer(queue,b,0,NULL);
        if(rc && !v->stopping){
            pthread_mutex_lock(&v->lock);v->status=rc;v->stage=7;v->failed=YES;pthread_mutex_unlock(&v->lock);
        }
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
    if(pthread_mutex_init(&v->lock,NULL))return NO;
    v->lockReady=YES;
    v->samples=malloc(VoiceLimit+44);
    v->stage=4;if(!v->samples || (v->status=AudioQueueNewInput(&f,voiceInput,v,NULL,NULL,0,&v->queue)))return NO;
    for(int i=0;i<3;i++) {
        AudioQueueBufferRef b=NULL;
        v->stage=5;if((v->status=AudioQueueAllocateBuffer(v->queue,1600,&b)) || (v->status=AudioQueueEnqueueBuffer(v->queue,b,0,NULL)))return NO;
    }
    v->stage=6;return !(v->status=AudioQueueStart(v->queue,NULL));
}
static NSData *voiceWav(unsigned char *p,UInt32 bytes) {
    if(!p || bytes<VoiceRate*2 || bytes>VoiceLimit){free(p);return nil;}
    // Little-endian RIFF, PCM mono. Ownership passes to NSData.
    UInt32 size=bytes+36,rate=VoiceRate,bps=VoiceRate*2;
    memcpy(p,"RIFF",4);memcpy(p+4,&size,4);memcpy(p+8,"WAVEfmt ",8);
    UInt32 info=16,mono=0x00010001,align=0x00100002;
    memcpy(p+16,&info,4);memcpy(p+20,&mono,4);memcpy(p+24,&rate,4);memcpy(p+28,&bps,4);
    memcpy(p+32,&align,4);memcpy(p+36,"data",4);memcpy(p+40,&bytes,4);
    return [NSData dataWithBytesNoCopy:p length:bytes+44 freeWhenDone:YES];
}
// Only reserve a second minute near the boundary. Ordinary short clips
// retain the original memory budget. Read the callback's state under lock.
static NSData *voiceDrain(OCVoice *v,BOOL hold,int *seconds,BOOL *failed){
    pthread_mutex_lock(&v->lock);
    unsigned char *part=hold?NULL:v->complete;
    if(part)v->complete=NULL;
    *seconds=v->bytes/(2*VoiceRate);
    *failed=v->failed;
    BOOL reserve=*seconds>=50 && !v->spare && !v->complete;
    pthread_mutex_unlock(&v->lock);
    if(reserve){
        unsigned char *spare=malloc(VoiceLimit+44);
        pthread_mutex_lock(&v->lock);
        v->spare=spare;
        if(!spare)v->failed=YES;
        pthread_mutex_unlock(&v->lock);
    }
    return part?voiceWav(part,VoiceLimit):nil;
}
static NSData *voiceEnd(OCVoice *v,BOOL keep,NSData **lastFull) {
    v->stopping=1;
    if(v->queue) { AudioQueueStop(v->queue,true);AudioQueueDispose(v->queue,true);v->queue=NULL; }
    if(v->activated) {
        AudioSessionSetActive(false);
        AudioSessionSetProperty(kAudioSessionProperty_AudioCategory,sizeof v->category,&v->category);
        v->activated=NO;
    }
    if(v->lockReady){pthread_mutex_destroy(&v->lock);v->lockReady=NO;}
    free(v->spare);v->spare=NULL;
    if(keep && lastFull && v->complete)*lastFull=voiceWav(v->complete,VoiceLimit);
    else free(v->complete);
    v->complete=NULL;
    unsigned char *p=v->samples;v->samples=NULL;
    if(!keep || v->failed){free(p);return nil;}
    return voiceWav(p,v->bytes);
}
static NSData *voiceStop(OCVoice *v,BOOL keep){return voiceEnd(v,keep,NULL);}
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
@optional
- (NSTimeInterval)currentTime;
- (NSTimeInterval)duration;
@end
// Passive content inside the existing bubble. The cell remains the only tap target.
static UIImage *voiceStateMark(BOOL playing) {
    static UIImage *marks[2];
    int i=playing?1:0;
    if(marks[i])return marks[i];
    UIGraphicsBeginImageContext(CGSizeMake(20,20));
    CGContextRef c=UIGraphicsGetCurrentContext();
    for(int shadow=1;shadow>=0;shadow--){
        if(shadow)CGContextSetRGBFillColor(c,1,1,1,.9);
        else CGContextSetRGBFillColor(c,.15,.24,.32,.95);
        if(playing)CGContextFillRect(c,CGRectMake(4,4+shadow,12,12));
        else {
            CGContextMoveToPoint(c,5,3+shadow);CGContextAddLineToPoint(c,17,10+shadow);
            CGContextAddLineToPoint(c,5,17+shadow);CGContextClosePath(c);CGContextFillPath(c);
        }
    }
    marks[i]=[UIGraphicsGetImageFromCurrentImageContext() retain];
    UIGraphicsEndImageContext();return marks[i];
}
@interface OCVoiceMeter : UIView {
@public
    long long cid,seq;
    UIImageView *mark;
    UIProgressView *track;
    UILabel *caption;
}
- (void)showPlaying:(BOOL)playing progress:(float)fraction;
@end
@implementation OCVoiceMeter
- (id)initWithFrame:(CGRect)frame {
    if((self=[super initWithFrame:frame])){
        self.userInteractionEnabled=NO;self.backgroundColor=[UIColor clearColor];
        mark=[[[UIImageView alloc] initWithFrame:CGRectZero] autorelease];[self addSubview:mark];
        track=[[[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault] autorelease];[self addSubview:track];
        caption=label(CGRectZero,13);caption.textAlignment=UITextAlignmentCenter;[self addSubview:caption];
    }
    return self;
}
- (void)showPlaying:(BOOL)playing progress:(float)fraction {
    UIImage *image=voiceStateMark(playing);
    if(mark.image!=image)mark.image=image;
    track.progress=playing?fraction:0;
}
@end
