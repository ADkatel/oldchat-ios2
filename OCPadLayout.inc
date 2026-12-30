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
        padNav.rightBarButtonItem=[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(padAdd)] autorelease];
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
    if([text.text length] || replySequence){
        [self showMediaNotice:OCT(@"请先处理当前草稿",@"Finish this draft first")];return NO;
    }
    return [self allowMasterSelection];
}
- (BOOL)leavePadChatReplacing:(BOOL)replacing {
    if(![self canReplacePadChat])return NO;
    // The user may have switched master tabs many times since opening chat.
    // Restore what is on screen now, including its filter and scroll position.
    [padQuery resignFirstResponder];[self dismissComposerKeyboard];
    if(text.editing || editingMessage)return NO;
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
    if(![self splitPad] || padSliding || padRotating || transitioningPage || leavingChat || !login.hidden || mediaNavigation ||
       photoPicker || dismissibleChatSheet || previewPanel || voiceHeld || (busy && !passiveRequest))return;
    if(detailOverlay){
        if([detailNavigation.viewControllers count]!=1 || !padReturnItem || !padReturnItem.enabled)return;
        SEL close=padReturnItem.action;
        if(close==@selector(closeMoments))[self closeMoments];
        else if(close==@selector(closeServices))[self closeServices];
        else if(close==@selector(closeDetail))[self closeDetail];
    }else if(chat && padList){
        if(chatReturnMoments)[self back];
        else [self leavePadChatReplacing:NO];
    }
}
- (void)padRequests {if([self leavePadChatForSelection])[self openContactRequests];}
- (void)padAdd {if([self leavePadChatForSelection])[self addContact];}
- (void)padInbox {if([self leavePadChatForSelection])[self openMomentInbox];}
// Defer the entire selection, including dismissing the outgoing pane. A
// separate run-loop pass between removal and presentation exposes an empty pane.
- (void)finishPadRootSelection:(NSArray *)context {
    if(!token || !login.hidden || chat || transitioningPage || leavingChat || ![self splitPad] || padCollapsed ||
       (busy && !passiveRequest) || section!=number([context objectAtIndex:0]) ||
       historyGeneration!=[[context objectAtIndex:1] unsignedIntegerValue] ||
       (detailNavigation ?: (id)[NSNull null])!=[context objectAtIndex:2])return;
    NSDictionary *row=[context objectAtIndex:3];
    NSUInteger index=[rows indexOfObjectIdenticalTo:row];
    if(index==NSNotFound || ![self allowMasterSelection])return;
    [self selectMasterRow:row index:index];
}
- (void)finishPadSelection:(NSArray *)context {
    if(!padList || padList!=[context objectAtIndex:0] || padSection!=number([context objectAtIndex:1]) ||
       historyGeneration!=[[context objectAtIndex:2] unsignedIntegerValue] || ![self splitPad] || padCollapsed)return;
    NSDictionary *entry=[context objectAtIndex:3];
    NSUInteger index=[padItems indexOfObjectIdenticalTo:entry];
    if(index==NSNotFound)return;
    [self selectPadRow:entry index:index];
}
- (void)selectPadRow:(NSDictionary *)entry index:(NSUInteger)index {
    if(!entry || !chat || !padList)return;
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
        // The split control belongs to the pane, not to any navigation item
        // in the detail stack. 3.2 offers only one native leading item.
        if(!padSideBar && padPane){
            padSideBar=[[[UINavigationBar alloc] initWithFrame:CGRectMake(0,0,OCPadSideWidth,44)] autorelease];
            padSideBar.tintColor=bar.tintColor;
            UIGraphicsBeginImageContext(CGSizeMake(22,16));
            CGContextRef c=UIGraphicsGetCurrentContext();
            CGContextSetRGBStrokeColor(c,1,1,1,1);CGContextSetLineWidth(c,2);
            CGContextStrokeRect(c,CGRectMake(1,1,20,14));
            CGContextSetRGBFillColor(c,1,1,1,1);CGContextFillRect(c,CGRectMake(4,4,4,8));
            UIImage *glyph=UIGraphicsGetImageFromCurrentImageContext();
            UIGraphicsEndImageContext();
            UINavigationItem *tools=[[[UINavigationItem alloc] initWithTitle:@""] autorelease];
            padSideItem=[[[UIBarButtonItem alloc] initWithImage:glyph style:UIBarButtonItemStyleBordered
                target:self action:@selector(togglePadSidebar)] autorelease];
            tools.rightBarButtonItem=padSideItem;
            padSideBar.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;
            [padSideBar pushNavigationItem:tools animated:NO];
            [padPane addSubview:padSideBar];
        }
        padSideItem.accessibilityLabel=padCollapsed?OCT(@"显示侧栏",@"Show List"):OCT(@"隐藏侧栏",@"Hide List");
        padSideBar.frame=CGRectMake(padPane.bounds.size.width-OCPadSideWidth,0,OCPadSideWidth,44);
        padSideItem.enabled=chat!=nil || detailOverlay;
        [padPane bringSubviewToFront:padSideBar];
        padEmptyTip.text=padCollapsed?OCT(@"点右上角显示侧栏",@"Show the list at top right"):OCT(@"从左侧选择会话",@"Choose a conversation on the left");
    }
    padSideBar.hidden=!landscape;
    OCNavigation *stack=(OCNavigation *)detailNavigation;
    BOOL hideRefresh=landscape && detailOverlay;
    if(stack.splitActions!=hideRefresh){
        stack.splitActions=hideRefresh;
        // Popped-to pages must already have the right items before a back slide.
        for(UIViewController *page in stack.viewControllers)
            if([page isKindOfClass:[OldChatDetailPage class]])[(OldChatDetailPage *)page syncPageAction:hideRefresh];
    }
    UIViewController *front=stack.topViewController;
    if([front isKindOfClass:[OldChatDetailPage class]])
        [(OldChatDetailPage *)front syncPageAction:hideRefresh];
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
    if(!detailOverlay || ![detailNavigation.viewControllers count])return;
    UINavigationItem *item=[[detailNavigation.viewControllers objectAtIndex:0] navigationItem];
    UIBarButtonItem *button=item.leftBarButtonItem;
    if(landscape){
        UIBarButtonItem *leading=chat?padBack:padClose;
        if(button.target==self && (button.action==@selector(closeDetail) || button.action==@selector(closeMoments) || button.action==@selector(closeServices))){
            if(padReturnItem!=button){
                [padReturnItem release];padReturnItem=[button retain];
            }
            item.leftBarButtonItem=leading;
        }else if(padReturnItem && (!button || button==padClose || button==padBack) && button!=leading)
            item.leftBarButtonItem=leading;
    }else if(padReturnItem){
        if(!button || button==padClose || button==padBack)item.leftBarButtonItem=padReturnItem;
        [padReturnItem release];padReturnItem=nil;
    }
}
- (void)settlePadSidebar {
    padSliding=NO;
    if(!padRotating)[self finishPadRotation];
}
- (void)togglePadSidebar {
    if((!chat && !detailOverlay) || ![self splitPad] || padSliding || padRotating || transitioningPage || mediaNavigation || photoPicker || !login.hidden)return;
    [padQuery resignFirstResponder];[queryField resignFirstResponder];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcilePadPage:) object:detailNavigation];
    // Only animate existing views. Keep the cover and thumbnails bound until
    // the final width is known, then measure the visible feed exactly once.
    [self rememberPadViewport];
    UITableView *list=detailOverlay?detailPage.tableView:table;
    [list layoutIfNeeded];
    CGFloat dividerStart=padDivider.frame.origin.x;
    if(ocMotion){
        padSliding=YES;
        [UIView beginAnimations:nil context:NULL];
        [UIView setAnimationDuration:.26];
        [UIView setAnimationCurve:UIViewAnimationCurveEaseInOut];
        [UIView setAnimationBeginsFromCurrentState:YES];
    }
    padCollapsed=!padCollapsed;
    [self layoutPadColumns];
    [self layout:chat && text.editing];
    if(padSliding){
        // Commit text origins inside the same transaction as the two panes.
        // A deferred UITableView layout otherwise snaps centered labels at rest.
        [list setNeedsLayout];[list layoutIfNeeded];
        [list.tableFooterView layoutIfNeeded];[list.tableHeaderView layoutIfNeeded];
        for(UITableViewCell *cell in [list visibleCells]){
            [cell layoutIfNeeded];[[cell.contentView viewWithTag:101] layoutIfNeeded];
        }
        [UIView commitAnimations];
        // A one-pixel vertical rule at a fractional origin is blended across
        // adjacent pixels. Move just its center in whole pixel steps on iPad 1.
        CGFloat end=padDivider.frame.origin.x;
        if(padDivider && fabs(end-dividerStart)>1 && !devicePolicy.highDensity){
            [padDivider.layer removeAnimationForKey:@"position"];
            NSUInteger steps=(NSUInteger)fabs(end-dividerStart);
            NSMutableArray *centers=[NSMutableArray arrayWithCapacity:steps+1];
            for(NSUInteger k=0;k<=steps;k++)
                [centers addObject:[NSNumber numberWithFloat:dividerStart+.5+(end>dividerStart?1:-1)*(CGFloat)k]];
            CAKeyframeAnimation *move=[CAKeyframeAnimation animationWithKeyPath:@"position.x"];
            move.values=centers;move.calculationMode=kCAAnimationDiscrete;move.duration=.26;
            move.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            [padDivider.layer addAnimation:move forKey:@"ocSidebarRule"];
        }
        [self performSelector:@selector(settlePadSidebar) withObject:nil afterDelay:.29];
    }else [self settlePadSidebar];
}
// UIKit rotates the root controller. The master and detail hosts use its
// local bounds so a rotated UIWindow never leaks screen coordinates here.
- (BOOL)splitPad {
    return OCSplitPad(tabletLayout,screen.bounds.size.width,screen.bounds.size.height);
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
    CGSize viewport=screen.bounds.size;
    BOOL split=[self splitPad] && login.hidden;
    OCDetailFrame bounds=OCDetailFrames(viewport.width,viewport.height,split && !padCollapsed);
    CGFloat width=bounds.width;
    // A clear view still participates in hit testing. Clip the moving stack
    // to its column and keep the real source page visible under it.
    padShade.clipsToBounds=YES;
    // Keep one compositing surface across chat and detail replacements.
    // Never detach a live navigation controller during a size change.
    // Only the pane moves. Keep its clipping surface and z-order stable.
    UIView *host=padPane ?: screen;
    if(host==padPane)host.hidden=NO;
    if(padShade.superview!=host)[host addSubview:padShade];
    [host bringSubviewToFront:padShade];
    padShade.frame=CGRectMake(host==screen?bounds.left:0,0,width,viewport.height);
    if(host==padPane && (!split || padCollapsed || padRotating))[screen bringSubviewToFront:host];
    if(!padDivider.hidden && padDivider)[screen bringSubviewToFront:padDivider];
    padSheet.frame=padShade.bounds;
    [self syncPadButtons];
    UIView *page=detailNavigation.view;
    if(detailNavigation.navigationBarHidden)[detailNavigation setNavigationBarHidden:NO animated:NO];
    if(detailNavigation.navigationBar.hidden)detailNavigation.navigationBar.hidden=NO;
    page.autoresizingMask=UIViewAutoresizingNone;
    page.bounds=padSheet.bounds;
    page.center=CGPointMake(width/2,viewport.height/2);
    [page setNeedsLayout];[page layoutIfNeeded];
    // OS 3.2 can reserve the status area twice for an embedded navigation
    // bar. Correct only a measured overlap in the page's own coordinates.
    UINavigationBar *header=detailNavigation.navigationBar;
    UIView *body=detailNavigation.topViewController.view;
    CGFloat inset=split?OCPadSideWidth:0;
    if(header.superview && header.superview.bounds.size.width>=width-1){
        CGRect slot=header.frame;slot.origin.x=0;slot.size.width=width-inset;
        if(!CGRectEqualToRect(slot,header.frame))header.frame=slot;
    }
    if(!padRotating && !padSliding && !transitioningPage && header.superview && body.window && header.window==body.window){
        CGRect h=[header convertRect:header.bounds toView:page];
        CGRect b=[body convertRect:body.bounds toView:page];
        if(fabs(h.origin.y-20)<.5 && fabs(b.origin.y-44)<.5 &&
           fabs(h.size.height-44)<.5 && fabs(h.origin.x)<.5 && fabs(b.origin.x)<.5){
            CGPoint center=header.center;center.y-=20;header.center=center;
        }
    }
    alignActivity((UIActivityIndicatorView *)[header viewWithTag:9771],header);
    if(momentDraft && showingMoments)[self layoutMomentDraft];
    if(fixedInputBar)[self layoutFixedInput];
}
- (void)recordPadGeometry {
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
        hypot(t.a,t.b),hypot(t.c,t.d),padDivider && !padDivider.hidden && !padCollapsed];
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
    padFollowTail=chat && followLatest && !readingHistory && !loadingOlder && !quoteContext;
    padFeedAnchor=-1;
    if(showingMoments && !momentDraft && detailPage && detailNavigation.topViewController==detailPage){
        UITableView *feed=detailPage.tableView;
        [self stopListMotion:feed];
        CGPoint point=feed.contentOffset;
        padFeedOffset=point.y;
        for(NSIndexPath *path in feed.indexPathsForVisibleRows){
            if(path.section==0 && (padFeedAnchor<0 || path.row<padFeedAnchor)){
                padFeedAnchor=path.row;
                padAnchorDelta=point.y-[feed rectForRowAtIndexPath:path].origin.y;
            }
        }
    }
}
- (void)startPadRotation {
    if(!tabletLayout || !bar)return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(settlePadSidebar) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcilePadPage:) object:detailNavigation];
    [padDivider.layer removeAnimationForKey:@"ocSidebarRule"];
    padSliding=NO;padRotating=YES;
    if(conversationTransition && !changingMaster)[self finishConversationTransition];
    if(slidingOut && detailNavigation)[self settleOverlay:detailNavigation.view];
    [self rememberPadViewport];
}
- (void)finishPadRotation {
    if(!tabletLayout || !bar || padSliding)return;
    [self padSizeChanged];
    BOOL rotated=padRotating;
    padRotating=NO;
    BOOL resize=padNeedsReflow;padNeedsReflow=NO;
    if(!login.hidden){[self layoutPadLogin];return;}
    BOOL motion=[UIView areAnimationsEnabled];
    if(resize){
        [UIView setAnimationsEnabled:NO];
        if(rotated)[self layoutPadColumns];
        ++momentsRevision;
        tailRect=CGRectZero;
        [self layout:chat && text.editing];
        // Master rows use the same 320pt width when only hiding the sidebar.
        if(!chat && padMasterWidth!=table.bounds.size.width){
            [table reloadData];[table layoutIfNeeded];
            padMasterWidth=table.bounds.size.width;
        }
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
            if(padFeedAnchor>=0 && feed.numberOfSections>0 && padFeedAnchor<[feed numberOfRowsInSection:0]){
                NSIndexPath *p=[NSIndexPath indexPathForRow:padFeedAnchor inSection:0];
                y=[feed rectForRowAtIndexPath:p].origin.y+padAnchorDelta;
            }
            [self restoreDetailOffset:CGPointMake(0,y)];
        }
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reconcilePadPage:) object:detailNavigation];
        [self performSelector:@selector(reconcilePadPage:) withObject:detailNavigation afterDelay:.10];
    }
    if(resize)[UIView setAnimationsEnabled:motion];
    bitmapScanNeeded=YES;[self scheduleMedia];
}
- (void)reconcilePadPage:(UINavigationController *)stack {
    if(stack!=detailNavigation || !detailOverlay || !padSheet || transitioningPage || padRotating || padSliding)return;
    // The delayed 3.2 pass corrects the navigation bar only. It must never
    // rebuild the table a second time or disturb a gesture already in progress.
    [self layoutPadOverlay];[self recordPadGeometry];
}
- (void)layoutPadColumns {
    if(!tabletLayout)return;
    CGFloat width=screen.bounds.size.width,height=screen.bounds.size.height;
    BOOL split=[self splitPad] && login.hidden;
    BOOL showing=chat && login.hidden;
    if(!split || (!showing && !detailOverlay))padCollapsed=NO;
    BOOL folding=[self foldingPadMaster];
    if(!padPane){
        padPane=[[[UIView alloc] initWithFrame:screen.bounds] autorelease];
        padPane.clipsToBounds=YES;
        [screen insertSubview:padPane atIndex:0];
    }
    CGFloat left=split && !padCollapsed?321:0;
    CGFloat masterX=(folding || (split && padCollapsed))?-321:0;
    if(!padDivider && split){
        padDivider=[[[UIView alloc] initWithFrame:CGRectZero] autorelease];
        padDivider.userInteractionEnabled=NO;
        padDivider.backgroundColor=[UIColor colorWithRed:.37 green:.43 blue:.51 alpha:1];
        [screen addSubview:padDivider];
    }
    padDivider.hidden=!(split || folding);
    padDivider.frame=CGRectMake(masterX+320,0,1,height);
    if((!split && detailOverlay) || (padRotating && (showing || detailOverlay)))[screen bringSubviewToFront:padPane];
    else if(!padCollapsed || padSliding)[screen sendSubviewToBack:padPane];
    padPane.frame=CGRectMake(left,0,width-left,height);
    padPane.hidden=!split && !showing && !detailOverlay;
    padPane.backgroundColor=chatPalette ?: screen.backgroundColor;
    if(split && !padEmpty){
        padEmpty=[[[UIView alloc] initWithFrame:padPane.bounds] autorelease];
        padEmpty.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        UINavigationBar *head=[[[UINavigationBar alloc] initWithFrame:CGRectMake(0,0,width-left-OCPadSideWidth,44)] autorelease];
        head.autoresizingMask=UIViewAutoresizingFlexibleWidth;
        [head pushNavigationItem:[[[UINavigationItem alloc] initWithTitle:OCT(@"旧聊",@"OldChat")] autorelease] animated:NO];
        [padEmpty addSubview:head];
        UILabel *tip=label(CGRectMake(0,floor(height/2)-14,width-left,28),17);
        tip.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleTopMargin|UIViewAutoresizingFlexibleBottomMargin;
        padEmptyTip=tip;
        tip.textAlignment=UITextAlignmentCenter;tip.textColor=[UIColor darkGrayColor];
        [padEmpty addSubview:tip];[padPane insertSubview:padEmpty atIndex:0];
    }
    padEmpty.hidden=showing || !split;
    UIView *host=showing?padPane:screen;
    if(bar.superview!=host)[host addSubview:bar];
    if(table && table.superview!=host)[host addSubview:table];
    if(composer && composer.superview!=padPane)[padPane addSubview:composer];
    if(replyBar && replyBar.superview!=padPane)[padPane addSubview:replyBar];
    if(split && showing){
        [self createPadList];
        padPanel.frame=CGRectMake(masterX,0,320,height-49);
        if(!padSection && !padRotating && !padSliding)[self visibleDialogs:[self cachedDialogs]];
    }else if(folding && padPanel){
        padPanel.frame=CGRectMake(masterX,0,320,height-49);
    }else [self releasePadList];
    CGFloat primary=(split || folding)?320:width;
    tabs.frame=CGRectMake(masterX,height-49,primary,49);
    tabs.hidden=!login.hidden || (showing && !split && !folding);
    if(padPanel && !padCollapsed)[screen bringSubviewToFront:tabs];
    [self syncPadButtons];
    searchHeader.frame=CGRectMake(masterX,44,primary,44);
    if(!login.hidden)[self layoutPadLogin];
    if(padShade)[self layoutPadOverlay];
    if((split || folding) && padDivider)[screen bringSubviewToFront:padDivider];
    if(startupCover)[screen bringSubviewToFront:startupCover];
}
- (void)padSizeChanged {
    if(!tabletLayout || !bar)return;
    CGSize size=screen.bounds.size;
    if(CGSizeEqualToSize(lastPadSize,size))return;
    lastPadSize=size;
    [self rememberPadViewport];
    NSString *metrics=[NSString stringWithFormat:@"%@ width=%.0f height=%.0f split=%d",
        [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"],size.width,size.height,[self splitPad]];
    [metrics writeToFile:[OCDataRoot() stringByAppendingPathComponent:@"tmp/tablet-layout.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [self layoutPadColumns];
    if(login.hidden && table)[self layout:chat && text.editing];
}
