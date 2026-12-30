static BOOL themeHex(NSString *hex,unsigned *value){
    if(![hex isKindOfClass:[NSString class]] || [hex length]!=7 || ![hex hasPrefix:@"#"])return NO;
    unsigned n=0;
    for(int i=1;i<=6;i++){
        int c=[hex characterAtIndex:i];
        if(c>='a' && c<='f')c-=32;
        if(c>='0' && c<='9')n=n*16+c-'0';
        else if(c>='A' && c<='F')n=n*16+c-'A'+10;
        else return NO;
    }
    if(value)*value=n;
    return YES;
}
static UIColor *themeRGB(NSString *hex){
    unsigned n;
    if(!themeHex(hex,&n))return nil;
    return [UIColor colorWithRed:(n>>16)/255.f green:((n>>8)&255)/255.f blue:(n&255)/255.f alpha:1];
}

// Component geometry is shared by measurement, rendering and hit testing.
// Only trusted compiled-in implementations can supply drawing code/resources.
typedef struct {
    CGFloat cardWidth,cardHeight,corner,tip,gloss;
    CGSize photo,sticker;
    UIImage *(*asset)(NSString *bundleKey);
    BOOL (*drawShell)(CGContextRef,CGSize,BOOL,BOOL,BOOL,BOOL,BOOL,UIImage *);
} OCComponents;
static UIImage *bundledArt(NSString *key){ return [UIImage imageNamed:key]; }
static const OCComponents classicUI={198,78,15,19,16,{150,150},{86,86},bundledArt,NULL};
static const OCComponents *styleUI=&classicUI;
static NSMutableDictionary *emblemCache;
static UIColor *actionInk,*actionTint,*chatPalette,*barPalette,*ticketInk,*ticketTint;
static BOOL darkChat;
static const CGFloat ocBlueGlass[]={.95,.98,1,1, .83,.91,.98,1, .70,.83,.94,1, .80,.90,.98,1, .92,.97,1,1};
static CGFloat replyGlass[20];
static void clearComponentCaches(void);
static CGFloat brightnessOf(UIColor *color){
    const CGFloat *c=CGColorGetComponents(color.CGColor);
    return CGColorGetNumberOfComponents(color.CGColor)==2?c[0]:.299*c[0]+.587*c[1]+.114*c[2];
}
static void replaceColor(UIColor **target,UIColor *c){
    [c retain];[*target release];*target=c;
}
static UIColor *boundedRGB(UIColor *color,CGFloat low,CGFloat high){
    if(!color)return nil;
    CGFloat v=brightnessOf(color);
    if(v>=low && v<=high)return color;
    const CGFloat *c=CGColorGetComponents(color.CGColor);
    CGFloat a=v<low?(low-v)/(1-v):0,b=v<low?1-a:high/v;
    return [UIColor colorWithRed:a+b*c[0] green:a+b*c[1] blue:a+b*c[2] alpha:1];
}
static void glassStops(CGFloat *out,UIColor *color){
    static const CGFloat lights[]={.54,.18,0,.07,.28};
    const CGFloat *base=CGColorGetComponents(color.CGColor);
    for(int j=0;j<5;j++){
        for(int k=0;k<3;k++)out[j*4+k]=base[k]+(1-base[k])*lights[j];
        out[j*4+3]=1;
    }
}
static CGFloat bubbleGlass[2][20];
static NSMutableDictionary *bubbleTiles;
static NSMutableArray *tileUseOrder;
static NSUInteger bubbleTileBytes;
static NSUInteger bubbleCost(UIImage *tile) {
    CGImageRef image=tile.CGImage;
    return image?CGImageGetBytesPerRow(image)*CGImageGetHeight(image):0;
}
static void rememberTile(NSNumber *key,UIImage *tile,NSUInteger maxCount,NSUInteger budget){
    NSUInteger size=bubbleCost(tile);
    if(size==0 || size>budget)return;
    if(!tileUseOrder)tileUseOrder=[[NSMutableArray alloc] init];
    while([tileUseOrder count] && ([tileUseOrder count]>=maxCount || bubbleTileBytes>budget-size)){
        NSNumber *oldest=[tileUseOrder objectAtIndex:0];
        NSUInteger bytes=bubbleCost([bubbleTiles objectForKey:oldest]);
        bubbleTileBytes-=MIN(bytes,bubbleTileBytes);
        [bubbleTiles removeObjectForKey:oldest];
        [tileUseOrder removeObjectAtIndex:0];
    }
    [bubbleTiles setObject:tile forKey:key];[tileUseOrder addObject:key];bubbleTileBytes+=size;
}
static UIColor *bubbleFill[2],*bubbleInk[2];
static BOOL darkFill[2];
static void bubblePalette(int direction,UIColor *fill,UIColor *ink) {

    [bubbleFill[direction] release];[bubbleInk[direction] release];
    bubbleFill[direction]=[fill retain];
    darkFill[direction]=NO;
    if(fill){
        glassStops(bubbleGlass[direction],fill);
        CGFloat light=brightnessOf(fill);
        darkFill[direction]=light<.52;
        if(ink){
            if(fabs(light-brightnessOf(ink))<.38)ink=nil;
        }
        if(!ink)ink=darkFill[direction]?[UIColor whiteColor]:[UIColor blackColor];
    }
    bubbleInk[direction]=[(fill?ink:[UIColor blackColor]) retain];
}

static void clearComponentCaches(void){
    [bubbleTiles removeAllObjects];[tileUseOrder removeAllObjects];bubbleTileBytes=0;
    [emblemCache removeAllObjects];
}
static NSArray *supportedColors(void){
    return [NSArray arrayWithObjects:@"chat_bg",@"topbar_bg",@"bubble_in_bg",@"bubble_out_bg",
        @"bubble_in_text",@"bubble_out_text",@"reply_bg",@"action_text",nil];
}
static void configureComponents(const OCComponents *provider,NSDictionary *palette){
    styleUI=provider && provider->asset?provider:&classicUI;
    clearComponentCaches();
    bubblePalette(0,themeRGB(field(palette,@"bubble_in_bg")),themeRGB(field(palette,@"bubble_in_text")));
    bubblePalette(1,themeRGB(field(palette,@"bubble_out_bg")),themeRGB(field(palette,@"bubble_out_text")));
    replaceColor(&chatPalette,themeRGB(field(palette,@"chat_bg")) ?: [UIColor colorWithRed:.773 green:.835 blue:.886 alpha:1]);
    darkChat=brightnessOf(chatPalette)<.52;
    replaceColor(&barPalette,boundedRGB(themeRGB(field(palette,@"topbar_bg")),0,.62));
    replaceColor(&actionTint,[UIColor colorWithWhite:.93 alpha:1]);
    replaceColor(&actionInk,boundedRGB(themeRGB(field(palette,@"action_text")),0,.48) ?: [UIColor colorWithRed:.22 green:.32 blue:.48 alpha:1]);
    replaceColor(&ticketTint,[UIColor colorWithRed:.71 green:.12 blue:.055 alpha:1]);
    replaceColor(&ticketInk,[UIColor colorWithRed:1 green:.94 blue:.72 alpha:1]);
    UIColor *reply=boundedRGB(themeRGB(field(palette,@"reply_bg")),.76,1);
    if(reply)glassStops(replyGlass,reply);
    else memcpy(replyGlass,ocBlueGlass,sizeof(replyGlass));
}
static UIImage *componentArt(NSString *name){
    UIImage *art=styleUI->asset(name);
    return art ?: (styleUI==&classicUI?nil:bundledArt(name));
}

static UITableViewCellSelectionStyle tapStyle(BOOL enabled){
    return enabled?UITableViewCellSelectionStyleGray:UITableViewCellSelectionStyleNone;
}
static void finishTap(UITableView *list,NSIndexPath *path,BOOL animate){
    if(path)[list deselectRowAtIndexPath:path animated:animate && ocMotion];
}
// Transparent UIKit hit targets (photos and editable profile regions) have no
// standard artwork. Only their highlighted state needs a shared shade.
static UIButton *mediaTarget(void){
    static UIImage *pressed;
    if(!pressed){
        UIGraphicsBeginImageContext(CGSizeMake(1,1));
        CGContextRef ctx=UIGraphicsGetCurrentContext();
        if(ctx){
            CGContextSetGrayFillColor(ctx,.22,.32);
            CGContextFillRect(ctx,CGRectMake(0,0,1,1));
            pressed=[UIGraphicsGetImageFromCurrentImageContext() retain];
        }
        UIGraphicsEndImageContext();
    }
    UIButton *control=[UIButton buttonWithType:UIButtonTypeCustom];
    [control setBackgroundImage:pressed forState:UIControlStateHighlighted];
    return control;
}
