// GNUstep geometry exercise. Run the production view hierarchy functions on
// a small stand-in. This does not emulate Core Animation or render pixels.
#import "OCPlatform.h"
#include <assert.h>
#include <stdio.h>
#define CGRect NSRect
#define CGSize NSSize
#define CGRectMake NSMakeRect
#define CGRectEqualToRect NSEqualRects

@interface UIView : NSObject {
    NSRect frame;
    BOOL hidden,clipsToBounds;
    UIView *superview;
}
@property(nonatomic) NSRect frame;
@property(nonatomic) BOOL hidden,clipsToBounds;
@property(nonatomic,assign) UIView *superview;
@property(nonatomic,readonly) NSRect bounds;
@end
@implementation UIView
@synthesize frame,hidden,clipsToBounds,superview;
- (NSRect)bounds { return NSMakeRect(0,0,frame.size.width,frame.size.height); }
- (void)addSubview:(UIView *)child { child.superview=self; }
- (BOOL)isDescendantOfView:(UIView *)ancestor {
    for(UIView *v=self;v;v=v.superview) if(v==ancestor)return YES;
    return NO;
}
@end
#include "OCPadTransition.h"

static UIView *view(void) {return [[[UIView alloc] init] autorelease];}
// Clip against stationary ancestors only. Coordinates remain local to
// each parent until the corresponding outer frame offset is applied.
static NSRect visiblePart(UIView *moving,double offset){
    NSRect visible=NSOffsetRect(moving.frame,offset,0);
    for(UIView *p=moving.superview;p;p=p.superview){
        if(p.clipsToBounds)visible=NSIntersectionRect(visible,p.bounds);
        if(NSIsEmptyRect(visible))return NSZeroRect;
        visible=NSOffsetRect(visible,p.frame.origin.x,p.frame.origin.y);
    }
    return visible;
}
static void sweep(UIView *screen,UIView *pane,UIView *stage,UIView *page,int width,int height){
    int w=width-321;
    screen.frame=NSMakeRect(0,0,width,height);
    OCLayoutPadStage(screen,pane,stage,YES);
    page.frame=stage.bounds;
    assert(OCPadCanAnimate(screen,pane,stage,stage));
    assert(OCPadCanAnimate(screen,pane,stage,page));
    assert(!OCPadCanAnimate(screen,pane,stage,pane));
    assert(!OCPadCanAnimate(screen,pane,stage,screen));
    assert(NSEqualRects(NSMakeRect(321,0,w,height),pane.frame));
    assert(NSEqualRects(NSMakeRect(0,0,w,height),stage.frame));
    // The 0.5.4 counterexample moves the pane itself. Its own clipping
    // cannot protect the master against a translated composited surface.
    assert(NSMinX(visiblePart(pane,-w/2.0))<320);
    for(int direction=-1;direction<=1;direction+=2){
        for(int tick=0;tick<=100;tick++){
            double travel=w*tick/100.0;
            NSRect old=visiblePart(stage,-direction*travel);
            NSRect next=visiblePart(stage,direction*(w-travel));
            assert(NSIsEmptyRect(old) || (NSMinX(old)>=321 && NSMaxX(old)<=width+0.001));
            assert(NSIsEmptyRect(next) || (NSMinX(next)>=321 && NSMaxX(next)<=width+0.001));
            assert(fabs(NSWidth(old)+NSWidth(next)-w)<0.001);
        }
    }
    pane.clipsToBounds=NO;
    assert(!OCPadCanAnimate(screen,pane,stage,stage));
    assert(NSMinX(visiblePart(stage,-w/2.0))<320);
    OCLayoutPadStage(screen,pane,stage,YES);
    [screen addSubview:stage];
    assert(!OCPadCanAnimate(screen,pane,stage,stage));
    OCLayoutPadStage(screen,pane,stage,YES);
    pane.hidden=YES;
    assert(!OCPadCanAnimate(screen,pane,stage,stage));
    pane.hidden=NO;
}
static void checkColumns(UIView *screen,UIView *pane,UIView *stage){
    screen.frame=NSMakeRect(0,0,768,1004);
    OCPadKeepPortraitSidebar=NO;
    // Even without a visible split the parked placeholder stays at the seam.
    assert(!OCSplitPad(YES,768,1004));
    OCLayoutPadStage(screen,pane,stage,YES);
    assert(NSEqualRects(pane.frame,NSMakeRect(321,0,447,1004)));
    assert(NSEqualRects(stage.frame,pane.bounds));
    // Begin on an ordinary full-width page, then enter General. Retain the
    // actual resting endpoint for the next toggle. Never manufacture a fresh
    // off-screen start immediately before sampling the next animation.
    OCDetailFrame primary=OCPadMasterFrame(768,NO,NO);
    assert(primary.left==0 && primary.width==768);
    primary=OCPadMasterFrame(768,NO,YES);
    assert(primary.left==-321 && primary.width==320);
    OCLayoutPadStage(screen,pane,stage,NO);
    for(int cycle=0;cycle<8;cycle++){
        BOOL reverse=cycle%2;
        OCDetailFrame start={pane.frame.origin.x,pane.frame.size.width};
        OCDetailFrame end=OCResolvedColumn(768,!reverse);
        OCDetailFrame a=primary,b=OCPadMasterFrame(768,!reverse,YES);
        assert(a.width==320 && b.width==320);
        assert(b.left-a.left==(reverse?-321:321));
        assert(start.left==a.left+321 && start.width+start.left==768);
        for(int i=0;i<=100;i++){
            double t=i/100.0;
            double left=a.left+t*(b.left-a.left);
            double seam=start.left+t*(end.left-start.left);
            double width=start.width+t*(end.width-start.width);
            assert(fabs(left+320+1-seam)<.001 && fabs(seam+width-768)<.001);
        }
        OCPadKeepPortraitSidebar=!reverse;
        OCLayoutPadStage(screen,pane,stage,OCSplitPad(YES,768,1004));
        assert(pane.frame.origin.x==end.left && pane.frame.size.width==end.width);
        primary=b;
    }
    assert(primary.left==-321 && primary.width==320);
    assert(OCPadMasterFrame(1024,YES,YES).left==0);
    assert(OCPadMasterFrame(1024,YES,YES).width==320);
    assert(OCPadMasterFrame(768,NO,YES).left==-321);
    assert(OCPadMasterFrame(768,NO,NO).width==768);
    puts("PASS General entry, eight retained endpoints, rotation policy and exit");
    NSString *key=OCPadRootKey(2,@"plaza",2);
    assert([key isEqual:OCPadRootKey(2,@"plaza",4)]);
    assert(![key isEqual:OCPadRootKey(2,@"groups",2)]);
    assert(![key isEqual:OCPadRootKey(3,nil,2)]);
    assert(![OCPadRootKey(3,nil,3) isEqual:OCPadRootKey(3,nil,2)]);
    assert(!OCPadRootKey(1,@"plaza",2) && !OCPadRootKey(0,nil,0));
    puts("PASS portrait seam both ways, parked placeholder, split root identity");
}
int main(void){
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    UIView *screen=view(),*pane=view(),*stage=view(),*page=view();
    screen.clipsToBounds=YES;
    [screen addSubview:pane];[stage addSubview:page];
    checkColumns(screen,pane,stage);
    for(int round=0;round<4;round++){
        sweep(screen,pane,stage,page,1024,round%2?768:748);
        screen.frame=NSMakeRect(0,0,768,1004);
        OCLayoutPadStage(screen,pane,stage,NO);
        assert(NSEqualRects(pane.frame,screen.bounds));
        assert(NSEqualRects(stage.frame,pane.bounds));
        screen.frame=NSMakeRect(0,0,1024,748);
        assert(!OCPadCanAnimate(screen,pane,stage,stage));
    }
    puts("PASS fixed clipping ancestor, old overdraw control, 101 positions each way, portrait reuse");
    [pool drain];return 0;
}
