#ifndef OC_PAD_TRANSITION_H
#define OC_PAD_TRANSITION_H

// CATransition can move the source image past its own layer bounds. Its
// mask must be on a stationary ancestor. Keep that ancestor at the divider
// for the entire push. Only device rotation changes the column frame.
static inline CGRect OCPadColumnRect(UIView *screen,BOOL split) {
    CGSize size=screen.bounds.size;
    OCDetailFrame column=OCResolvedColumn(size.width,split);
    return CGRectMake(column.left,0,column.width,size.height);
}
static inline void OCLayoutPadStage(UIView *screen,UIView *pane,UIView *stage,BOOL split) {
    pane.clipsToBounds=YES;
    if(stage.superview!=pane)[pane addSubview:stage];
    CGRect column=OCPadColumnRect(screen,split);
    if(!CGRectEqualToRect(pane.frame,column))pane.frame=column;
    if(!CGRectEqualToRect(stage.frame,pane.bounds))stage.frame=pane.bounds;
}
// Fail closed on a stale hierarchy. The caller still completes navigation
// without animation, and never uses the entire screen as a split fallback.
static inline BOOL OCPadCanAnimate(UIView *screen,UIView *pane,UIView *stage,UIView *target) {
    return pane && stage && target && pane.superview==screen && stage.superview==pane &&
        pane.clipsToBounds && !pane.hidden && CGRectEqualToRect(pane.frame,OCPadColumnRect(screen,YES)) &&
        CGRectEqualToRect(stage.frame,pane.bounds) && (target==stage || [target isDescendantOfView:stage]);
}
#endif
