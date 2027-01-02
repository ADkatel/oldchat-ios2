// The sidebar has a second table only while the original table is rendering
// chat messages. Both lists use the same data builders and cell binding.
- (void)updatePadList:(NSArray *)items {
    if(!padList || [padItems isEqualToArray:items])return;
    NSArray *copy=[items copy];[padItems release];padItems=copy;
    [padAlphabet release];padAlphabet=nil;
    if(padSection==1)padAlphabet=[[self makeAlphabetIndex:padItems] retain];
    [padList reloadData];bitmapScanNeeded=YES;[self scheduleMedia];
}
- (void)filterPadContacts {
    if(!padList || padSection!=1)return;
    padQuery.placeholder=contactsShowGroups?OCT(@"搜索群聊",@"Find a group"):OCT(@"搜索联系人",@"Find a contact");
    [self updatePadList:[self directoryMatches:padQuery.text]];
}
- (void)searchPadContacts {
    [padQuery resignFirstResponder];[self filterPadContacts];
}
- (void)changePadDirectory {
    contactsShowGroups=padKinds.selectedSegmentIndex==1;
    [self filterPadContacts];[padList setContentOffset:CGPointZero animated:NO];
}
- (void)showPadTab:(NSInteger)target {
    if(!padList || target<0 || target>3)return;
    [self stopListMotion:padList];[padQuery resignFirstResponder];
    [padAlphabet release];padAlphabet=nil;[padItems release];padItems=nil;
    padSection=target;
    UITabBarItem *item=[tabs.items objectAtIndex:target];
    tabs.selectedItem=item;
    padNav.titleView=nil;padNav.title=item.title;
    padNav.leftBarButtonItem=nil;padNav.rightBarButtonItem=nil;
    padSearch.hidden=target!=1;
    CGFloat y=target==1?88:44;
    padList.frame=CGRectMake(0,y,320,padPanel.bounds.size.height-y);
    if(target==1){
        padKinds.selectedSegmentIndex=contactsShowGroups?1:0;padNav.titleView=padKinds;
        padNav.leftBarButtonItem=[[[UIBarButtonItem alloc] initWithTitle:OCT(@"申请",@"Requests") style:UIBarButtonItemStyleBordered target:self action:@selector(padRequests)] autorelease];
        [self filterPadContacts];
    }else if(!target){
        padNav.leftBarButtonItem=[[[UIBarButtonItem alloc] initWithTitle:myMode(record([meProfile objectForKey:@"user"])) style:UIBarButtonItemStyleBordered target:self action:@selector(padStatus)] autorelease];
        [self visibleDialogs:[self cachedDialogs]];
    }else{
        if(target==2)padNav.leftBarButtonItem=[[[UIBarButtonItem alloc] initWithTitle:OCT(@"动态",@"Activity") style:UIBarButtonItemStyleBordered target:self action:@selector(padInbox)] autorelease];
        if(target==2)[self updateDiscoverButton];
        [self updatePadList:[self homeItems:target]];
    }
    [padList setContentOffset:CGPointZero animated:NO];
    if(spinner.superview==padListBar)alignActivity(spinner,padListBar);
}
- (void)padStatus {if(!detailNavigation && !dismissibleChatSheet)[self openContactForm:[NSNumber numberWithInt:6]];}
- (void)createPadList {
    if(padPanel)return;
    padPanel=[[UIView alloc] initWithFrame:CGRectMake(0,0,320,screen.bounds.size.height-49)];
    padPanel.clipsToBounds=YES;
    [screen insertSubview:padPanel aboveSubview:padPane];
    UINavigationBar *header=[[[UINavigationBar alloc] initWithFrame:CGRectMake(0,0,320,44)] autorelease];
    header.tintColor=bar.tintColor;padListBar=header;
    padNav=[[[UINavigationItem alloc] initWithTitle:@""] autorelease];
    [header pushNavigationItem:padNav animated:NO];[padPanel addSubview:header];
    padSearch=searchStrip(&padQuery,@"",self,@selector(searchPadContacts));
    padQuery.delegate=self;
    padSearch.frame=CGRectMake(0,44,320,44);[padPanel addSubview:padSearch];
    [padQuery addTarget:self action:@selector(filterPadContacts) forControlEvents:UIControlEventEditingChanged];
    padKinds=[[self attachmentTabs:OCT(@"联系人",@"Friends") other:OCT(@"群聊",@"Groups") action:@selector(changePadDirectory)] retain];
    padList=[[[UITableView alloc] initWithFrame:CGRectMake(0,44,320,padPanel.bounds.size.height-44) style:UITableViewStylePlain] autorelease];
    padList.alwaysBounceVertical=YES;
    padList.autoresizingMask=UIViewAutoresizingFlexibleHeight;
    padList.delegate=self;padList.dataSource=self;[padPanel addSubview:padList];
    NSInteger origin=tabs.selectedItem?tabs.selectedItem.tag:0;
    if(origin==1)padQuery.text=queryField.text;
    [self showPadTab:origin];
    if(origin==chatSourceSection){
        [padList layoutIfNeeded];
        CGFloat last=MAX(0,padList.contentSize.height-padList.bounds.size.height);
        padList.contentOffset=CGPointMake(0,MAX(0,MIN(last,chatSourceOffset.y)));
    }
}
- (void)releasePadList {
    if(!padPanel)return;
    [padQuery resignFirstResponder];padQuery.delegate=nil;padList.delegate=nil;padList.dataSource=nil;
    [padPanel removeFromSuperview];[padPanel autorelease];padPanel=nil;
    [padKinds release];padKinds=nil;
    if(spinner.superview==padListBar)alignActivity(spinner,bar);
    padListBar=nil;padSearch=nil;padQuery=nil;padList=nil;padNav=nil;
    [padItems release];padItems=nil;[padAlphabet release];padAlphabet=nil;
}
- (BOOL)canReplacePadChat {
    if(!chat || !padList || transitioningPage || leavingChat || voiceHeld || selectedMessages ||
       mediaNavigation || photoPicker || previewPanel || (busy && !passiveRequest))return NO;
    if([[self composerText] length] || replySequence){
        [self showMediaNotice:OCT(@"请先处理当前草稿",@"Finish this draft first")];return NO;
    }
    return [self allowMasterSelection];
}
- (BOOL)leavePadChatReplacing:(BOOL)replacing {
    if(![self canReplacePadChat])return NO;
    // The user may have switched master tabs many times since opening chat.
    // Restore what is on screen now, including its filter and scroll position.
    [padQuery resignFirstResponder];[self dismissComposerKeyboard];
    if([self composerEditing] || editingMessage)return NO;
    [chatReturnMoments release];chatReturnMoments=nil;
    [chatSourceRows release];chatSourceRows=[padItems copy];
    chatSourceSection=padSection;chatSourceOffset=padList.contentOffset;
    [chatSourceTitle release];chatSourceTitle=[[(UITabBarItem *)[tabs.items objectAtIndex:padSection] title] copy];
    queryField.text=padSection==1?padQuery.text:@"";
    changingMaster=replacing;[self back];changingMaster=NO;
    return !chat;
}
- (BOOL)leavePadChatForSelection {
    return [self leavePadChatReplacing:YES];
}
- (void)closePadPane {
    if(![self splitPad] || padRotating || transitioningPage || leavingChat || !login.hidden || mediaNavigation ||
       photoPicker || dismissibleChatSheet || previewPanel || voiceHeld || (busy && !passiveRequest))return;
    if(detailOverlay)return;
    if(chat && padList){
        if(chatReturnMoments)[self back];
        else [self leavePadChatReplacing:NO];
    }
}
- (void)padRequests {if([self leavePadChatForSelection])[self openContactRequests];}
- (void)padInbox {if([self leavePadChatForSelection])[self openMomentInbox];}
// Preserve the live stack, including a service's selected segment, query
// and scroll offset. This test must run before allowMasterSelection.
- (BOOL)padAlreadyShowing:(NSDictionary *)item tab:(NSInteger)tab index:(NSUInteger)index {
    if(!detailNavigation || !detailOverlay)return NO;
    NSString *route=field(item,@"route");
    NSString *key=OCPadRootKey(tab,route,index);
    if(!key)return NO;
    if([padDetailKey isEqual:key])return YES;
    // A service can also be presented directly, outside the master table.
    NSArray *stack=detailNavigation.viewControllers;
    id root=[stack count]?[stack objectAtIndex:0]:nil;
    return tab==2 && [route isEqual:@"plaza"] && [root isKindOfClass:[OCServicePage class]] && [root isEmojiPlaza];
}
// Defer the entire selection, including dismissing the outgoing pane. A
// separate run-loop pass between removal and presentation exposes an empty pane.
- (void)finishPadRootSelection:(NSArray *)context {
    if(!token || !login.hidden || chat || transitioningPage || leavingChat || ![self splitPad] ||
       (busy && !passiveRequest) || section!=number([context objectAtIndex:0]) ||
       historyGeneration!=[[context objectAtIndex:1] unsignedIntegerValue] ||
       (detailNavigation ?: (id)[NSNull null])!=[context objectAtIndex:2])return;
    NSDictionary *row=[context objectAtIndex:3];
    NSUInteger index=[rows indexOfObjectIdenticalTo:row];
    if(index==NSNotFound)return;
    if([self padAlreadyShowing:row tab:section index:index])return;
    BOOL replacingDetail=detailOverlay && detailNavigation!=nil;
    if(![self allowMasterSelection])return;
    if(replacingDetail)changingMaster=YES;
    [self selectMasterRow:row index:index];
    if(replacingDetail)changingMaster=NO;
}
- (void)finishPadSelection:(NSArray *)context {
    if(!padList || padList!=[context objectAtIndex:0] || padSection!=number([context objectAtIndex:1]) ||
       historyGeneration!=[[context objectAtIndex:2] unsignedIntegerValue] || ![self splitPad])return;
    NSDictionary *entry=[context objectAtIndex:3];
    NSUInteger index=[padItems indexOfObjectIdenticalTo:entry];
    if(index==NSNotFound)return;
    [self selectPadRow:entry index:index];
}
- (void)selectPadRow:(NSDictionary *)entry index:(NSUInteger)index {
    if(!entry || !chat || !padList || padRotating || transitioningPage)return;
    if([self padAlreadyShowing:entry tab:padSection index:index])return;
    NSDictionary *selection=[[entry retain] autorelease];
    long long cid=number([entry objectForKey:@"chat_id"]);
    if(padSection<2 && cid>0){
        if(cid==number(chat)){[self allowMasterSelection];return;}
        if(![self canReplacePadChat])return;
        [padQuery resignFirstResponder];[self observeVisibleRead];
        [self openDialog:selection];return;
    }
    if([self leavePadChatForSelection])[self selectMasterRow:selection index:index];
}
- (void)syncPadButtons {
    BOOL landscape=[self splitPad] && login.hidden;
    if(landscape){
        if(!padBack)padBack=[[UIBarButtonItem alloc] initWithTitle:OCT(@"返回",@"Back")
            style:UIBarButtonItemStyleBordered target:self action:@selector(closePadPane)];
        if(!padClose)padClose=[[UIBarButtonItem alloc] initWithTitle:OCT(@"关闭",@"Close")
            style:UIBarButtonItemStyleBordered target:self action:@selector(closePadPane)];
    }
    if(chat && !selectedMessages && !latestControlVisible){
        UIBarButtonItem *action=[self chatControl:NO];
        if(nav.rightBarButtonItem!=action)nav.rightBarButtonItem=action;
    }
    // A navigation controller's root can itself be a child of chat.
    // Never install the split controls on a pushed navigation item.
    if(chat && !selectedMessages){
        UIBarButtonItem *current=nav.leftBarButtonItem;
        if(landscape && !detailOverlay)nav.leftBarButtonItem=chatReturnMoments?padBack:padClose;
        else if(!landscape && (!current || current==padClose || current==padBack))nav.leftBarButtonItem=chatBackItem;
        else if(detailOverlay && (current==padClose || current==padBack))nav.leftBarButtonItem=nil;
    }
    // Detail navigation items are owned by their own view controllers.
    // Rotating or changing split mode must never replace their Close button.
}
// UIKit rotates the root controller. The master and detail hosts use its
// local bounds so a rotated UIWindow never leaks screen coordinates here.
- (BOOL)splitPad {
    return OCSplitPad(tabletLayout,screen.bounds.size.width,screen.bounds.size.height);
}
// Keep the master toolbar, search, list, and tabs on one rigid 320pt track.
// In General it stays on this track between toggles, even when fully hidden.
- (void)placePadMaster:(OCDetailFrame)master split:(BOOL)split {
    CGFloat height=screen.bounds.size.height;
    if(!chat && login.hidden){
        bar.frame=CGRectMake(master.left,0,master.width,44);
        CGRect list=table.frame;
        list.origin.x=master.left;list.size.width=master.width;
        table.frame=list;
    }
    if(padPanel)padPanel.frame=CGRectMake(master.left,0,320,height-49);
    tabs.frame=CGRectMake(master.left,height-49,master.width,49);
    searchHeader.frame=CGRectMake(master.left,44,master.width,44);
    padDivider.hidden=NO;
    padDivider.frame=CGRectMake(master.left+320,0,1,height);
    padDivider.alpha=split?1.0f:0.0f;
}
- (BOOL)tracksPadMasterForPage:(UIViewController *)page {
    return login.hidden && !chat && detailOverlay && !slidingOut &&
        [page isKindOfClass:[OldChatDetailPage class]] && [(OldChatDetailPage *)page editsPadSplit];
}
- (void)stagePadMasterForPage:(UIViewController *)page {
    if(!detailOverlay || !login.hidden || chat || slidingOut || [self splitPad] || padRotating)return;
    BOOL track=[self tracksPadMasterForPage:page];
    if(!track && bar.frame.origin.x>=0)return;
    // Only the opaque detail is visible here. Give the parked primary list
    // its final 320pt layout during navigation, not during the switch event.
    BOOL enabled=[UIView areAnimationsEnabled];
    [UIView setAnimationsEnabled:NO];
    [self placePadMaster:OCPadMasterFrame(screen.bounds.size.width,NO,track) split:track];
    [bar layoutIfNeeded];[table layoutIfNeeded];[tabs layoutIfNeeded];
    [UIView setAnimationsEnabled:enabled];
}
- (void)animatePadPortraitLayoutChangeFromSplit:(BOOL)wasSplit {
    if(!tabletLayout || !bar)return;
    BOOL targetSplit=[self splitPad] && login.hidden;
    if(wasSplit==targetSplit)return;
    if(!uiReady || !ocMotion || ![UIView areAnimationsEnabled] || padRotating || !detailOverlay || chat){
        [self layoutPadColumns];
        [self layout:chat && [self composerEditing]];
        return;
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcilePadPage:) object:detailNavigation];
    // Both endpoints already exist in live views. No hidden resize, delayed
    // restoration or second transaction may compete with the opening motion.
    [UIView beginAnimations:@"PadColumns" context:NULL];
    [UIView setAnimationDuration:OCRootSlideMS/1000.0];
    [UIView setAnimationCurve:UIViewAnimationCurveEaseInOut];
    [UIView setAnimationBeginsFromCurrentState:YES];
    [self layoutPadColumns];
    [UIView commitAnimations];
}
- (void)layoutPadLogin {
    if(!tabletLayout || login.hidden)return;
    CGFloat width=screen.bounds.size.width,height=screen.bounds.size.height;
    CGFloat available=height-detailKeyboardHeight;
    bar.frame=CGRectMake(0,0,width,44);
    alignActivity(spinner,bar);
    CGFloat top=MAX(44,floor((available+44-314)/2));
    login.frame=CGRectMake(floor((width-320)/2),top,320,314);
}
- (void)layoutPadOverlay {
    if(!padSheet || !detailOverlay || !detailNavigation)return;
    if(slidingOut)return;
    // Only the stage carries content. Never reparent a right-hand page to
    // screen, even briefly while rotating or swapping the selected root.
    if(!padStage)return;
    padPane.hidden=NO;
    padShade.clipsToBounds=YES;
    if(padShade.superview!=padStage)[padStage addSubview:padShade];
    [padStage bringSubviewToFront:padShade];
    padShade.frame=padStage.bounds;
    CGSize viewport=padStage.bounds.size;
    CGFloat width=viewport.width;
    if(![self splitPad] || padRotating)[screen bringSubviewToFront:padPane];
    padSheet.frame=padShade.bounds;
    [self syncPadButtons];
    UIView *page=detailNavigation.view;
    if(detailNavigation.navigationBarHidden)[detailNavigation setNavigationBarHidden:NO animated:NO];
    if(detailNavigation.navigationBar.hidden)detailNavigation.navigationBar.hidden=NO;
    page.autoresizingMask=UIViewAutoresizingNone;
    BOOL widthChanged=page.bounds.size.width!=width;
    if(!CGRectEqualToRect(page.frame,padSheet.bounds))page.frame=padSheet.bounds;
    [page setNeedsLayout];[page layoutIfNeeded];
    // OS 3.2 can reserve the status area twice for an embedded navigation
    // bar. Correct only a measured overlap in the page's own coordinates.
    UINavigationBar *header=detailNavigation.navigationBar;
    UIView *body=detailNavigation.topViewController.view;
    // Commit the title, grouped row backgrounds, labels and accessories
    // inside the very same transaction as the viewport resize on OS 3.2.
    if(widthChanged){
        [header setNeedsLayout];[header layoutIfNeeded];
        [body setNeedsLayout];[body layoutIfNeeded];
        // OldChatDetailPage owns a root UIView with a grouped table inside.
        // Only the visible controller may be laid out; parent rows are parked.
        UIViewController *visible=detailNavigation.topViewController;
        if([visible isKindOfClass:[OldChatDetailPage class]]){
            UITableView *list=[(OldChatDetailPage *)visible tableView];
            [list setNeedsLayout];[list layoutIfNeeded];
            for(UITableViewCell *cell in [list visibleCells]){
                [cell setNeedsLayout];[cell layoutIfNeeded];
            }
        }
    }
    if(!padRotating && !transitioningPage && header.superview && body.window && header.window==body.window){
        CGRect h=[header convertRect:header.bounds toView:page];
        CGRect b=[body convertRect:body.bounds toView:page];
        if(fabs(h.origin.y-20)<.5 && fabs(b.origin.y-44)<.5 &&
           fabs(h.size.height-44)<.5 && fabs(h.origin.x)<.5 && fabs(b.origin.x)<.5){
            CGPoint center=header.center;center.y-=20;header.center=center;
        }
    }
    alignActivity((UIActivityIndicatorView *)[header viewWithTag:9771],header);
    if(momentDraft && draftPhotoGrid.superview==body)[self layoutMomentDraft];
    if(!padRotating && !transitioningPage && [detailNavigation.topViewController isKindOfClass:[OCServicePage class]])
        [(OCServicePage *)detailNavigation.topViewController reflowServiceRows];
    if(fixedInputBar)[self layoutFixedInput];
}
- (void)recordPadGeometry {
#if !defined(OC_LAYOUT_DIAGNOSTICS)
    return;
#endif
    if(!tabletLayout || !detailOverlay || !padSheet || !detailNavigation)return;
    UINavigationBar *navBar=detailNavigation.navigationBar;
    CGRect header=[navBar convertRect:navBar.bounds toView:screen];
    UIView *body=detailNavigation.topViewController.view;
    CGRect area=[body convertRect:body.bounds toView:screen];
    NSString *metrics=[NSString stringWithFormat:@"%@ width=%.0f height=%.0f moments=%d draft=%d nav=%.0f,%.0f,%.0f,%.0f body=%.0f,%.0f,%.0f,%.0f hidden=%d blocked=%d",
       [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"],screen.bounds.size.width,screen.bounds.size.height,showingMoments,momentDraft!=nil,
       header.origin.x,header.origin.y,header.size.width,header.size.height,area.origin.x,area.origin.y,area.size.width,area.size.height,
       navBar.hidden || !navBar.window || detailNavigation.navigationBarHidden,
       !screen.userInteractionEnabled || !detailNavigation.view.userInteractionEnabled || transitioningPage];
    BOOL picture=[detailNavigation.topViewController isKindOfClass:[OCPhotoPage class]];
    CGAffineTransform t=detailNavigation.view.transform;
    metrics=[metrics stringByAppendingFormat:@" orient=%ld photo=%d depth=%lu scale=%.2f,%.2f divider=%d",
        (long)[UIApplication sharedApplication].statusBarOrientation,picture,(unsigned long)[detailNavigation.viewControllers count],
        hypot(t.a,t.b),hypot(t.c,t.d),padDivider && padDivider.alpha>0.01];
    if(picture){
        [metrics writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/pad-photo.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
    UIView *balance=[body viewWithTag:9784];
    if(balance){
        UIView *check=[body viewWithTag:9785], *ticket=[body viewWithTag:9786];
        CGRect a=[balance convertRect:balance.bounds toView:screen];
        CGRect b=[check convertRect:check.bounds toView:screen];
        CGRect c=[ticket convertRect:ticket.bounds toView:screen];
        NSString *report=[metrics stringByAppendingFormat:@" center=%.1f amount=%.1f button=%.1f ticket=%.1f",
            CGRectGetMidX(area),CGRectGetMidX(a),CGRectGetMidX(b),CGRectGetMidX(c)];
        [report writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/pad-coins.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
    [metrics writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/pad-detail.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
- (void)rememberPadViewport {
    if(padNeedsReflow)return;
    padNeedsReflow=YES;
    padListOffset=table.contentOffset;
    padPanelOffset=padList?padList.contentOffset:CGPointZero;
    padFollowTail=chat && followLatest && !readingHistory && !loadingOlder && !quoteContext;
    padFeedAnchor=-1;
    if(showingMoments && !momentDraft && detailPage && detailNavigation.topViewController==detailPage){
        UITableView *feed=detailPage.tableView;
        [self stopListMotion:feed];
        CGPoint point=feed.contentOffset;
        padFeedOffset=point.y;
        for(NSIndexPath *path in feed.indexPathsForVisibleRows){
            if(padFeedAnchor<0 || path.section<padFeedSection || (path.section==padFeedSection && path.row<padFeedAnchor)){
                padFeedSection=path.section;
                padFeedAnchor=path.row;
                padAnchorDelta=point.y-[feed rectForRowAtIndexPath:path].origin.y;
            }
        }
    }
}
- (void)startPadRotation {
    if(!tabletLayout || !bar)return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcilePadPage:) object:detailNavigation];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(settlePadListAfterRotation) object:nil];
    padRotating=YES;
    tabs.userInteractionEnabled=NO;
    if(conversationTransition && !changingMaster)[self finishConversationTransition];
    [self rememberPadViewport];
}
- (void)finishPadRotation {
    if(!tabletLayout || !bar)return;
    tabs.userInteractionEnabled=YES;
    [self padSizeChanged];
    BOOL rotated=padRotating;
    padRotating=NO;
    BOOL resize=padNeedsReflow;padNeedsReflow=NO;
    if(!login.hidden){[self layoutPadLogin];return;}
    BOOL motion=[UIView areAnimationsEnabled];
    if(resize){
        [UIView setAnimationsEnabled:NO];
        if(rotated){
            // Keep the refresh guard active through the final geometry pass;
            // padList refresh is deferred until the rotation has settled.
            padRotating=YES;
            [self layoutPadColumns];
            padRotating=NO;
        }
        ++momentsRevision;
        tailRect=CGRectZero;
        [self layout:chat && [self composerEditing]];
        if(padFollowTail && chat)[self scrollToLatest];
        else if(!table.dragging && !table.decelerating){
            CGFloat limit=MAX(0,table.contentSize.height-table.bounds.size.height);
            table.contentOffset=CGPointMake(0,MAX(0,MIN(padListOffset.y,limit)));
        }
    }
    if(padSheet && detailOverlay && !transitioningPage){
        [self layoutPadOverlay];
        if(resize && showingMoments && !momentDraft && detailNavigation.topViewController==detailPage){
            UITableView *feed=detailPage.tableView;
            [self reflowPadFeed];
            detailPage.feedRevision=momentsRevision;
            [feed layoutIfNeeded];
            CGFloat y=padFeedOffset;
            if(padFeedAnchor>=0 && padFeedSection<feed.numberOfSections && padFeedAnchor<[feed numberOfRowsInSection:padFeedSection]){
                NSIndexPath *p=[NSIndexPath indexPathForRow:padFeedAnchor inSection:padFeedSection];
                y=[feed rectForRowAtIndexPath:p].origin.y+padAnchorDelta;
            }
            [self restoreDetailOffset:CGPointMake(0,y)];
        }
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcilePadPage:) object:detailNavigation];
        [self performSelector:@selector(reconcilePadPage:) withObject:detailNavigation afterDelay:.10];
    }
    if(resize)[UIView setAnimationsEnabled:motion];
    if(rotated && resize && chat && [self splitPad] && !padSection && padList)
        [self performSelector:@selector(settlePadListAfterRotation) withObject:nil afterDelay:.08];
    bitmapScanNeeded=YES;[self scheduleMedia];
}
- (void)settlePadListAfterRotation {
    if(!tabletLayout || padRotating || !login.hidden || !chat || ![self splitPad] || padSection || !padList)return;
    [self visibleDialogs:[self cachedDialogs]];
}
- (void)reconcilePadPage:(UINavigationController *)stack {
    if(stack!=detailNavigation || !detailOverlay || !padSheet || transitioningPage || padRotating)return;
    // The delayed 3.2 pass corrects the navigation bar only. It must never
    // rebuild the table a second time or disturb a gesture already in progress.
    [self layoutPadOverlay];[self recordPadGeometry];
}
- (void)layoutPadColumns {
    if(!tabletLayout)return;
    CGFloat width=screen.bounds.size.width;
    BOOL split=[self splitPad] && login.hidden;
    BOOL showing=chat && login.hidden;
    BOOL covered=showing || (detailOverlay && !slidingOut);
    // In compact portrait with no conversation and no detail page, keep the
    // placeholder pane laid out at the split right-column geometry behind the
    // full-width master list. Rotation then only changes the column widths:
    // the master narrows and reveals the already-positioned placeholder
    // beside it, instead of moving a full-screen pane and bringing it front.
    BOOL placeholderPane=login.hidden && !showing && !detailOverlay;
    BOOL paneSplit=split || placeholderPane;
    if(!padPane){
        padPane=[[[UIView alloc] initWithFrame:screen.bounds] autorelease];
        padStage=[[[UIView alloc] initWithFrame:padPane.bounds] autorelease];
        [screen insertSubview:padPane atIndex:0];
    }
    if(!padDivider){
        padDivider=[[[UIView alloc] initWithFrame:CGRectZero] autorelease];
        padDivider.userInteractionEnabled=NO;
        padDivider.backgroundColor=[UIColor colorWithRed:.37 green:.43 blue:.51 alpha:1];
        [screen insertSubview:padDivider belowSubview:padPane];
    }
    OCLayoutPadStage(screen,padPane,padStage,paneSplit);
    // The pane stays mounted behind the full-width master in portrait and is
    // already exposed by the master's width change during rotation. This is
    // what makes the empty pane feel attached to the sidebar instead of
    // appearing only after the rotation has finished.
    padPane.hidden=!login.hidden;
    padStage.backgroundColor=chatPalette ?: screen.backgroundColor;
    if(!padEmpty){
        padEmpty=[[[UIView alloc] initWithFrame:padStage.bounds] autorelease];
        padEmpty.autoresizingMask=UIViewAutoresizingNone;
        UINavigationBar *head=[[[UINavigationBar alloc] initWithFrame:CGRectMake(0,0,padStage.bounds.size.width,44)] autorelease];
        head.tag=9800;
        head.autoresizingMask=UIViewAutoresizingNone;
        [head pushNavigationItem:[[[UINavigationItem alloc] initWithTitle:OCT(@"旧聊",@"OldChat")] autorelease] animated:NO];
        [padEmpty addSubview:head];
        UILabel *tip=label(CGRectMake(0,0,320,28),17);
        tip.text=OCT(@"从左侧选择会话",@"Choose a conversation on the left");
        tip.autoresizingMask=UIViewAutoresizingNone;
        padEmptyTip=tip;
        tip.textAlignment=UITextAlignmentCenter;tip.textColor=[UIColor darkGrayColor];
        [padEmpty addSubview:tip];[padStage insertSubview:padEmpty atIndex:0];
    }
    // Keep the placeholder page itself live even while it is parked behind
    // the full-width master column in portrait. Rotation then reveals an
    // already laid-out page instead of mounting/unhiding one afterwards.
    padEmpty.hidden=showing;
    // Recompute the placeholder explicitly after every rotation/size change.
    // Flexible autoresizing produced drifting text on the 3.2 rotation pass.
    CGRect stageBounds=padStage.bounds;
    padEmpty.frame=stageBounds;
    UIView *padEmptyHeader=[padEmpty viewWithTag:9800];
    padEmptyHeader.frame=CGRectMake(0,0,stageBounds.size.width,44);
    [padEmptyHeader layoutIfNeeded];
    // Move a fixed text layer. A stretched centered label re-rasterizes
    // its contents at the final width on the first frame of rotation.
    padEmptyTip.center=CGPointMake(floor(stageBounds.size.width/2),floor(stageBounds.size.height/2));
    UIView *host=showing?padStage:screen;
    if(bar.superview!=host)[host addSubview:bar];
    if(table && table.superview!=host)[host addSubview:table];
    if(composer && composer.superview!=padStage)[padStage addSubview:composer];
    if(replyBar && replyBar.superview!=padStage)[padStage addSubview:replyBar];
    if(showing){
        [self createPadList];
        padPanel.hidden=NO;
        if(split && !padSection && !padRotating)[self visibleDialogs:[self cachedDialogs]];
    }else [self releasePadList];
    BOOL track=[self tracksPadMasterForPage:detailNavigation.topViewController];
    OCDetailFrame master=OCPadMasterFrame(width,split,track);
    [self placePadMaster:master split:(split || track)];
    tabs.hidden=!login.hidden;
    [self syncPadButtons];
    if(!login.hidden)[self layoutPadLogin];
    if(padShade)[self layoutPadOverlay];
    // The right pane is always the curtain above the parked master column;
    // rotation slides the same pane right and reveals master/tabs/divider.
    padPane.userInteractionEnabled=split || covered;
    if(!padPane.hidden){
        if(covered)[screen bringSubviewToFront:padPane];
        else [screen sendSubviewToBack:padPane];
    }
    if(startupCover)[screen bringSubviewToFront:startupCover];
}
- (void)padSizeChanged {
    if(!tabletLayout || !bar)return;
    CGSize size=screen.bounds.size;
    if(CGSizeEqualToSize(lastPadSize,size))return;
    lastPadSize=size;
    [self rememberPadViewport];
#if defined(OC_LAYOUT_DIAGNOSTICS)
    NSString *metrics=[NSString stringWithFormat:@"%@ width=%.0f height=%.0f split=%d",
        [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"],size.width,size.height,[self splitPad]];
    [metrics writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/tablet-layout.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
#endif
    [self layoutPadColumns];
        if(login.hidden && table)[self layout:chat && [self composerEditing]];
    if(padRotating && login.hidden && table){
        // Width-aware cell containers adapt every list without rebinding rows.
        // Only the scroll offset needs to be clamped/aligned for the new size.
        if(chat && padFollowTail && followLatest && !readingHistory && !loadingOlder && !quoteContext)
            [self scrollToLatest];
        else if(!table.dragging && !table.decelerating){
            CGFloat limit=MAX(0,table.contentSize.height-table.bounds.size.height);
            [table setContentOffset:CGPointMake(0,MAX(0,MIN(padListOffset.y,limit))) animated:NO];
        }
        if(padList && !padList.dragging && !padList.decelerating){
            [padList layoutIfNeeded];
            CGFloat limit=MAX(0,padList.contentSize.height-padList.bounds.size.height);
            [padList setContentOffset:CGPointMake(0,MAX(0,MIN(padPanelOffset.y,limit))) animated:NO];
        }
    }
}
