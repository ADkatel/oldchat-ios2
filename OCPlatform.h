#include <math.h>
#ifndef OLDCHAT_PLATFORM_H
#define OLDCHAT_PLATFORM_H
#import <Foundation/Foundation.h>
#include <pthread.h>

// OS profiles gate available UIKit facilities. Resource limits depend on
// the hardware tier. Protocol ceilings and account isolation never change.
#ifndef OC_TARGET
#define OC_TARGET 200
#endif
#if OC_TARGET != 200 && OC_TARGET != 300 && OC_TARGET != 321 && OC_TARGET != 430
#error Unrecognised OldChat platform
#endif
// This only selects the SDK. At runtime iPhone OS 3.0 lacks iPad APIs.
#define OC_MODERN_SDK (OC_TARGET >= 300)
// Read screen capabilities on the main thread once, before any worker starts.
// One immutable budget per process. Phone OS 2 never probes later UIKit APIs.
// Byte budgets are for decoded bitmaps, independent of durable media/history.
// Also consumed by device_matrix.py. Device identification is separate
// from the much narrower list of devices authorized for in-place upgrades.
typedef struct { NSString *model; unsigned tier; } OCModelClass;
static const OCModelClass OCModels[]={
    {@"iPhone1,1",0}, {@"iPhone1,2",0}, {@"iPod1,1",0}, {@"iPod2,1",0},
    {@"iPhone2,1",1}, {@"iPad1,1",1}, {@"iPod3,1",1}, {@"iPod4,1",1},
    {@"iPhone3,1",2}, {@"iPhone3,2",2}, {@"iPhone3,3",2},
    {@"iPhone4,1",3}, {@"iPod5,1",3},
    {@"iPad2,1",3}, {@"iPad2,2",3}, {@"iPad2,3",3}, {@"iPad2,4",3},
    {@"iPad2,5",3}, {@"iPad2,6",3}, {@"iPad2,7",3},
    {@"iPad3,1",4}, {@"iPad3,2",4}, {@"iPad3,3",4},
    {@"iPad3,4",5}, {@"iPad3,5",5}, {@"iPad3,6",5},
    {@"iPhone5,1",5}, {@"iPhone5,2",5}
};
typedef struct {
    unsigned historyPage,memberPage,historyGuard,thumbnailBatch,feedModels;
} OCReadPolicy;
typedef struct {
    unsigned tier,thumbEdge,bitmapBudget,bitmapCount,tileLimit,tileBudget;
    unsigned movingDecode,idleDecode,residentRows,measurements,scanMS,photoPixels;
    BOOL highDensity;
    OCReadPolicy read;
} OCDevicePolicy;
static inline OCDevicePolicy OCPolicyForMachine(NSString *machine, unsigned ramMB, BOOL v7, BOOL retina){
    enum { mb=1024*1024 };
    // History requests never exceed 100, regardless of resident row capacity.
    static const OCDevicePolicy profiles[]={
        {0,192,2*mb,18,24,1280*1024,0,2,100,400,115,4000000,NO, {50,40,20,10,60}},
        {1,256,3*mb,24,28,1536*1024,1,3,100,600,95,6500000,NO,  {50,80,20,12,80}},
        {2,320,5*mb,32,28,2*mb,1,4,150,800,85,8000000,NO,       {75,150,24,16,120}},
        {3,320,7*mb,40,32,3*mb,2,5,200,1000,75,12000000,NO,     {100,200,30,20,160}},
        {4,384,12*mb,64,40,4*mb,2,6,250,1400,75,12000000,NO,    {100,200,40,20,200}},
        {5,384,12*mb,64,48,4*mb,2,6,300,1800,65,12000000,NO,    {100,200,40,20,240}}
    };
    unsigned tier=1;
    for(unsigned i=0;i<sizeof(OCModels)/sizeof(*OCModels);i++)
        if([machine isEqual:OCModels[i].model]){tier=OCModels[i].tier;break;}
    // 3G/2G/touch1 are the weakest group. Touch 2 is one step stronger even
    // though it is still ARMv6; keep its own profile above that floor.
    BOOL touch2=[machine isEqual:@"iPod2,1"];
    if(touch2)tier=1;
    else if(!v7 || (ramMB && ramMB<190))tier=0;
    else if(ramMB && ramMB<380 && tier>1)tier=1;
    else if(ramMB && ramMB<760 && tier>3)tier=3;
    OCDevicePolicy result=profiles[tier];
    result.highDensity=tier && retina;
    if(!result.highDensity)result.thumbEdge=tier>=3?224:192;
    return result;
}
// A cursor counts changes, not people. Keep a bounded continuation for
// tombstones, duplicate changes and older caches saved with a smaller page.
static inline unsigned OCMemberDeltaLimit(BOOL cached, BOOL more, long long cursor,
        long long advertised, NSUInteger shown, NSUInteger goal, unsigned page){
    if(!cached)return page;
    if(!more)return advertised>cursor?page:0;
    return shown<goal?(unsigned)MIN(goal-shown,page):0;
}
// Sheet and split widths are UIKit content bounds, never screen coordinates.
typedef struct { unsigned columns; double inset,moreY,height,buttonLeft,buttonWidth; } OCPhotoGridMetrics;
static inline OCPhotoGridMetrics OCPhotoGridLayout(double width,NSUInteger count,BOOL more){
    unsigned columns=width>=78?(unsigned)(width/78):1;
    if(columns>10)columns=10;
    double inset=floor((width-(columns*78-8))/2);
    double end=12+((count+columns-1)/columns)*78;
    double buttonWidth=MIN(320,MAX(0,width-20));
    OCPhotoGridMetrics metrics={columns,MAX(0,inset),end,end+(more?50:0),
                                floor((width-buttonWidth)/2),buttonWidth};
    return metrics;
}
static inline NSUInteger OCTrimCount(NSUInteger count,NSUInteger keep,NSUInteger step){
    return step && count>keep?((count-keep)/step)*step:0;
}
static inline double OCScanDelay(double elapsed,unsigned ms) {
    double interval=ms/1000.;
    return elapsed>=0 && elapsed<interval ? interval-elapsed : 0;
}
typedef struct { double left,width,tableY,tableHeight,composerY; } OCMainLayout;
// A few iPad users prefer the old always-split layout in portrait as well.
// Main loads this preference once; geometry helpers remain the single source
// of truth for both split and non-split frames.
static BOOL OCPadKeepPortraitSidebar=NO;
static inline BOOL OCSplitPad(BOOL pad,double w,double h) {
    return pad && w>=700 && (w>h || OCPadKeepPortraitSidebar);
}
// The master never lies underneath a hit-testable overlay, even during pushes.
typedef struct { double left,width; } OCDetailFrame;
// Root navigation moves a single, already mounted viewport. Native children
// push inside their existing stack, and modal sheets use UIKit presentation.
enum { OCRootSlideMS = 260 };
static inline BOOL OCUsesDetailPane(BOOL tablet,BOOL signedIn,double width,double height){
    return signedIn && OCSplitPad(tablet,width,height);
}
static inline double OCMasterWidth(BOOL split,double width){return split?320:width;}
// The stage may already be parked behind the full-width master even when
// the portrait preference is off. Do not run the orientation test twice.
static inline OCDetailFrame OCResolvedColumn(double w,BOOL split) {
    double left=split?321:0;
    return (OCDetailFrame){left,w-left};
}
static inline OCDetailFrame OCDetailFrames(double w,double h,BOOL hasMaster) {
    return OCResolvedColumn(w,OCSplitPad(hasMaster,w,h));
}
// During a preference change the whole master translates as a rigid unit.
// Its trailing separator and the leading edge of the pane share one seam.
static inline OCDetailFrame OCSlidingMaster(OCDetailFrame pane) {
    return (OCDetailFrame){pane.left-321,320};
}
// General owns both endpoints, including the time BEFORE a switch event.
// Elsewhere compact portrait still has a normal full-width primary list.
static inline OCDetailFrame OCPadMasterFrame(double width,BOOL split,BOOL editingSplit) {
    if(editingSplit)return OCSlidingMaster(OCResolvedColumn(width,split));
    return (OCDetailFrame){0,OCMasterWidth(split,width)};
}
static inline NSString *OCPadRootKey(NSInteger tab,NSString *route,NSUInteger index) {
    if(tab==2)return [@"discover:" stringByAppendingString:[route length]?route:@"moments"];
    if(tab==3)return [NSString stringWithFormat:@"me:%lu",(unsigned long)index];
    return nil;
}
// Only explicit entry calls this. Idle timers cannot create a refresh.
// Actual UIKit content width excludes grouped margins and any disclosure.
static inline double OCPanelInset(double host,double panel){
    return host>panel?(int)((host-panel)/2):0;
}
// Shared readable-column rule for tablet detail content: use the available
// width instead of a 320pt phone strip, but cap prose at a comfortable measure.
static inline double OCContentMeasure(double host,double inset,double cap){
    double available=host-inset*2;
    return available>0?MIN(available,cap):host;
}
// One reading measure for hints, multi-line detail text and draft grids.
// Preserve system table margins and the full width of native control rows.
enum { OCReadingWidth=560 };
static inline double OCRowExtra(double width,BOOL grouped){
    return MAX(0,width-320-((width>480 && grouped)?80:0));
}
// Short setting values may sit beside their title. Theme statuses always
// occupy the same subtitle baseline, regardless of locale or selection.
static inline BOOL OCServiceInline(BOOL theme,BOOL link,BOOL avatar,NSUInteger name,NSUInteger detail){
    return !theme && !link && !avatar && detail>0 && detail<=11 && name<7;
}
static inline double OCServiceLineWidth(double width,BOOL grouped,BOOL link,BOOL avatar){
    double available=(link?269:273)+OCRowExtra(width,grouped)-(avatar?59:11);
    return link?available:OCContentMeasure(available,0,OCReadingWidth);
}
static inline double OCTitleSpan(double maxX,double inset,double indicator,double rank,double text){
    double space=MAX(1,maxX-inset-(indicator>0?indicator+4:0));
    return rank>0?MAX(1,MIN(space-rank-6,text)):space;
}
// Reserve space only for the native action in this navigation bar.
static inline double OCActivityLeft(double width,BOOL hasAction){
    return MAX(0,width-(hasAction?70:32));
}
static inline double OCAlignedRight(double width,double trailing){
    return MAX(0,width-12-(trailing>0?trailing+8:0));
}
// The caller selects an account- and author-specific snapshot first.
static inline BOOL OCRefreshOnOpen(BOOL cached){
    return !cached;
}
static inline BOOL OCFeedPull(double y,double content,double height,double top,double bottom){
    double end=content+bottom-height;
    if(end < -top)end=-top;
    return height>0 && (y>=end+48 || y<=-top-48);
}
static inline BOOL OCSheetChoice(long i,long count,long cancel){
    return i>=0 && i<count && i!=cancel;
}
static inline int OCPhotoStep(double width){
    if(width<=320)return 92;
    int step=(int)((width-36)/3);
    return step>190?190:(step<92?92:step);
}
// Decoding one explicitly opened photo has a separate budget from the
// thumbnail LRU. Bound the worst case RGBA buffer on 256 MB tablets.
static inline unsigned OCPreviewPixels(unsigned tier){
    return tier>=3?8500000:(tier==2?6500000:(tier==1?5100000:2000000));
}
// Preserve the center in normalized image coordinates across a resize.
static inline double OCPhotoFocus(double visible,double extent,double offset) {
    if(visible<=0 || extent<=visible)return .5;
    return MIN(1.,MAX(0.,(offset+visible*.5)/extent));
}
static inline double OCPhotoOffset(double visible,double extent,double focus) {
    return MAX(0.,MIN(extent-visible,focus*extent-visible*.5));
}
static inline BOOL OCPhotoFits(double w,double h,unsigned maxArea){
    return w>0 && h>0 && w<=8192 && h<=8192 && w*h<=maxArea;
}
static inline OCMainLayout OCMainFrames(double w,double h,BOOL pad,BOOL chat,BOOL contacts,double keyboard,double reply) {
    BOOL split=OCSplitPad(pad,w,h);
    double x=split && chat?321:0, width=split && !chat?320:w-x;
    double y=contacts && !chat?88:44;
    double composer=h-44-(keyboard>0?keyboard:0);
    if(composer<y+reply)composer=y+reply;
    double bottom=chat?composer-reply:h-49;
    return (OCMainLayout){x,width,y,bottom>y?bottom-y:0,composer};
}

// The system installer for the original iPod has three links under its .app.
// MobileInstallation keeps Library, Documents and tmp in the user's sandbox.
// Never put an account database in the shared mobile home.
static inline NSString *OCStorageBase(NSString *bundle, NSString *home) {
    if([[[bundle stringByDeletingLastPathComponent] lastPathComponent] isEqual:@"Applications"])
        return bundle;
    if([home length]>1 && ![[home lastPathComponent] isEqual:@"mobile"] &&
       ![[home lastPathComponent] isEqual:@"root"] &&
       [bundle hasPrefix:[home stringByAppendingString:@"/"]]) return home;
    // Early sandboxes can use different /private/var and /var spellings.
    NSString *parent=[bundle stringByDeletingLastPathComponent];
    if([[[parent stringByDeletingLastPathComponent] lastPathComponent] isEqual:@"Applications"])
        return parent;
    return bundle;
}

static NSString *ocStorageRoot;
static void OCInitStorageRoot(void){
    ocStorageRoot=[OCStorageBase([[NSBundle mainBundle] bundlePath],NSHomeDirectory()) copy];
}
static inline NSString *OCDataRoot(void) {
    static pthread_once_t once=PTHREAD_ONCE_INIT;
    pthread_once(&once,OCInitStorageRoot);
    return ocStorageRoot;
}

static inline NSString *ocSettingsPath(void){
    return [OCDataRoot() stringByAppendingPathComponent:@"Library/interface.plist"];
}
static inline BOOL OCStoredEnglish(void){
    static int value=-1;
    if(value<0)value=[[[NSDictionary dictionaryWithContentsOfFile:ocSettingsPath()] objectForKey:@"english"] boolValue]?1:0;
    return value;
}
#endif
