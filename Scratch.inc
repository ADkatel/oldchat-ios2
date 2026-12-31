typedef struct {
    unsigned char holes[28*10];
    int exposed;
    CGPoint previous;
    BOOL tracing,started;
} OCFoilGrid;
enum { OCPlay=1, OCRedraw=2, OCReveal=4 };
static int advanceFoil(OCFoilGrid *g,CGPoint p) {
    if(g->exposed>=112)return 0;
    int result=0,old=g->exposed;
    if(!g->tracing){g->previous=p;g->tracing=YES;return 0;}
    if(!g->started){
        if(!CGRectContainsPoint(CGRectMake(0,0,280,100),p) || MAX(fabs(p.x-g->previous.x),fabs(p.y-g->previous.y))<18)return 0;
        g->started=YES;
        result=OCPlay;
    }
    CGFloat dx=p.x-g->previous.x,dy=p.y-g->previous.y;
    int steps=MIN(64,1+(int)(MAX(fabs(dx),fabs(dy))/6));
    for(int k=1;k<=steps;k++) {
        int x=(int)floor((g->previous.x+dx*k/steps)/10),y=(int)floor((g->previous.y+dy*k/steps)/10);
        for(int j=MAX(0,y-1);j<=MIN(9,y+1);j++) for(int i=MAX(0,x-1);i<=MIN(27,x+1);i++) {
            if(!g->holes[j*28+i]) { g->holes[j*28+i]=1; g->exposed++; }
        }
    }
    g->previous=p;
    return result | (old!=g->exposed?OCRedraw:0) | (g->exposed>=112?OCReveal:0);
}
// This is the ticket surface only. Only a deliberate scratch can submit a play.
// The scratch surface has no network access. One server response backs the whole ticket.
@interface OCSilverFoil : UIControl {
    OCFoilGrid grid;
    UITouch *foilFinger;
    UIImage *foil;
    id observer;
}
- (void)observeReveal:(id)target;
- (void)reveal;
@end
@implementation OCSilverFoil
- (void)observeReveal:(id)target { observer=target; }
- (void)dealloc { [foil release]; [super dealloc]; }
- (void)drawRect:(CGRect)dirty {
    if(!foil) {
        UIGraphicsBeginImageContext(self.bounds.size);
        CGContextRef c=UIGraphicsGetCurrentContext();
        CGColorSpaceRef rgb=CGColorSpaceCreateDeviceRGB();
        CGFloat silver[]={.52,.56,.61,1, .94,.95,.96,1, .67,.70,.74,1, .84,.86,.89,1, .52,.56,.61,1};
        CGGradientRef g=CGGradientCreateWithColorComponents(rgb,silver,NULL,5);
        CGContextDrawLinearGradient(c,g,CGPointZero,CGPointMake(110,100),kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(g); CGColorSpaceRelease(rgb);
        unsigned seed=137;
        for(int i=0;i<1350;i++) {
            seed=seed*1664525+1013904223;
            CGContextSetGrayFillColor(c,(seed&1)?1:0,.11);
            CGContextFillRect(c,CGRectMake((seed>>10)%280,(seed>>21)%100,2,1));
        }
        UIFont *font=[UIFont boldSystemFontOfSize:20];
        CGFloat x=floor((280-[OCT(@"刮开涂层",@"Scratch to reveal") sizeWithFont:font].width)*.5);
        [[UIColor whiteColor] set]; [OCT(@"刮开涂层",@"Scratch to reveal") drawAtPoint:CGPointMake(x,39) withFont:font];
        [[UIColor colorWithWhite:.30 alpha:1] set]; [OCT(@"刮开涂层",@"Scratch to reveal") drawAtPoint:CGPointMake(x,38) withFont:font];
        foil=[UIGraphicsGetImageFromCurrentImageContext() retain];
        UIGraphicsEndImageContext();
    }
    [foil drawAtPoint:CGPointZero];
    CGContextRef c=UIGraphicsGetCurrentContext();
    CGContextSetBlendMode(c,kCGBlendModeClear);
    for(int i=0;i<280;i++) if(grid.holes[i]) {
        CGRect dot=CGRectMake((i%28)*10-3,(i/28)*10-3,16,16);
        if(CGRectIntersectsRect(dot,dirty)) CGContextFillEllipseInRect(c,dot);
    }
}
- (void)reveal {
    if(!self.userInteractionEnabled || !observer) return;
    id target=observer; observer=nil;
    self.userInteractionEnabled=NO;
    if(ocMotion){[UIView beginAnimations:nil context:NULL];[UIView setAnimationDuration:.18];}
    self.alpha=0;
    if(ocMotion)[UIView commitAnimations];
    [[self retain] autorelease]; [target performSelector:@selector(ticketRevealed)];
}
- (void)rub:(CGPoint)p {
    if(!observer || !self.userInteractionEnabled)return;
    CGPoint previous=grid.previous;
    int result=advanceFoil(&grid,p);
    if(result&OCPlay)[observer performSelector:@selector(ticketStarted:) withObject:self];
    if(!(result&OCRedraw))return;
    [self setNeedsDisplayInRect:CGRectInset(CGRectMake(MIN(p.x,previous.x),MIN(p.y,previous.y),fabs(p.x-previous.x),fabs(p.y-previous.y)),-25,-25)];
    if(result&OCReveal)[self reveal];
}
- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    if(!touches || (foilFinger && [touches containsObject:foilFinger])){foilFinger=nil;grid.tracing=NO;}
}
- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if(!foilFinger || ![touches containsObject:foilFinger])return;
    if(grid.tracing)[self rub:[foilFinger locationInView:self]];
    foilFinger=nil;grid.tracing=NO;
}
- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    if(foilFinger)return;
    foilFinger=[touches anyObject];grid.tracing=NO;[self rub:[foilFinger locationInView:self]];
}
- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    if(foilFinger && [touches containsObject:foilFinger])[self rub:[foilFinger locationInView:self]];
}
@end

// A cached letterpress-style reward ticket, drawn once per visit.
@interface OCTicket : UIView
@end
@implementation OCTicket
- (void)drawRect:(CGRect)rect {
    CGContextRef c=UIGraphicsGetCurrentContext();
    CGRect r=CGRectInset(self.bounds,2,2);
    CGColorSpaceRef rgb=CGColorSpaceCreateDeviceRGB();
    CGFloat stock[]={1,.98,.83,1, .99,.91,.67,1, .95,.79,.46,1};
    CGGradientRef g=CGGradientCreateWithColorComponents(rgb,stock,NULL,3);
    CGContextSaveGState(c);
    CGContextClipToRect(c,r);
    CGContextDrawLinearGradient(c,g,CGPointZero,CGPointMake(0,r.size.height),kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(g); CGColorSpaceRelease(rgb);
    CGContextSetRGBStrokeColor(c,.57,.32,.09,1);
    CGContextStrokeRectWithWidth(c,CGRectInset(r,1,1),2);
    CGContextStrokeRectWithWidth(c,CGRectInset(r,5,5),1);
    CGContextSetRGBFillColor(c,.55,.30,.09,1);
    CGRect area=CGRectMake(11,48,282,102);
    CGContextFillRect(c,area);
    CGContextSetRGBFillColor(c,1,.99,.90,1);
    CGContextFillRect(c,CGRectInset(area,1,1));
    CGFloat dash[]={3,3};
    CGContextSetLineDash(c,0,dash,2);
    CGContextMoveToPoint(c,10,163); CGContextAddLineToPoint(c,294,163); CGContextStrokePath(c);
    CGContextRestoreGState(c);
}
@end
