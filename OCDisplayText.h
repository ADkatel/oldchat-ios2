#ifndef OC_DISPLAY_TEXT_H
#define OC_DISPLAY_TEXT_H
#import <Foundation/Foundation.h>
#include <stdlib.h>
static NSString *emojiName(unsigned code){
    switch(code){
        case 0x1f602:case 0x1f923:return OCT(@"[笑哭]",@"[LOL]");
        case 0x1f60a:case 0x1f642:case 0x1f600:case 0x1f604:return OCT(@"[微笑]",@"[Smile]");
        case 0x1f62d:case 0x1f622:return OCT(@"[哭]",@"[Cry]");
        case 0x1f44d:return OCT(@"[赞]",@"[Like]");
        case 0x1f44e:return OCT(@"[踩]",@"[Dislike]");
        case 0x1f44b:return OCT(@"[挥手]",@"[Wave]");
        case 0x1f64f:return OCT(@"[合十]",@"[Thanks]");
        case 0x1f60d:case 0x1f618:return OCT(@"[喜欢]",@"[Love]");
        case 0x2764:case 0x1f496:return OCT(@"[心]",@"[Heart]");
        case 0x1f621:return OCT(@"[生气]",@"[Angry]");
        case 0x1f389:return OCT(@"[庆祝]",@"[Party]");
        case 0x1f525:return OCT(@"[火]",@"[Fire]");
    }
    return OCT(@"[表情]",@"[Emoji]");
}

static unsigned ocScalar(const unichar *u,NSUInteger n,NSUInteger *at){
    unsigned x=u[(*at)++];
    if((x&0xfc00)==0xd800 && *at<n && (u[*at]&0xfc00)==0xdc00)
        x=0x10000+((x-0xd800)<<10)+(u[(*at)++]-0xdc00);
    return x;
}
static BOOL ocDirectional(unsigned x){
    return x==0x061c || x==0x200e || x==0x200f || (x>=0x202a && x<=0x202e) || (x>=0x2066 && x<=0x2069);
}
static BOOL ocRegional(unsigned x){return x>=0x1f1e6 && x<=0x1f1ff;}
static BOOL ocPicture(unsigned x){
    return (x>=0x1f000 && x<=0x1faff) || x==0x2764 || x==0x2640 || x==0x2642 ||
        x==0x2695 || x==0x2696 || x==0x2708 || x==0x26a7 || x==0x2744 || x==0x2620;
}
// Input and clipping share cluster boundaries, including joiners, flag tags,
// keycaps and presentation selectors. Never strip joiners from ordinary text.
static NSUInteger ocCluster(const unichar *u,NSUInteger n,NSUInteger end,unsigned base,BOOL *picture,BOOL *compound){
    *compound=NO;*picture=NO;
    BOOL vs=end<n && u[end]==0xfe0f;
    if((base>='0' && base<='9') || base=='#' || base=='*'){
        NSUInteger p=end+(vs?1:0);
        if(p<n && u[p]==0x20e3){*compound=*picture=YES;return p+1;}
    }
    if(ocRegional(base)){
        *picture=YES;
        if(end<n){NSUInteger p=end;if(ocRegional(ocScalar(u,n,&p))){*compound=YES;return p;}}
        return end;
    }
    *picture=(base>=0x1f000 && base<=0x1faff) || base==0x2764 ||
        (vs && ((base>=0x203c && base<=0x2bff) || base==0xa9 || base==0xae || base==0x3030 || base==0x303d || base==0x3297 || base==0x3299));
    if(!*picture){
        while(end<n && ((u[end]>=0x300 && u[end]<=0x36f) || u[end]==0xfe0e || u[end]==0xfe0f))end++;
        return end;
    }
    while(end<n){
        NSUInteger p=end;
        unsigned tail=ocScalar(u,n,&p);
        if(tail==0xfe0f || tail==0xfe0e){end=p;continue;}
        if(tail==0x200d){
            if(p==n){end=p;*compound=YES;break;}
            unsigned next=ocScalar(u,n,&p);
            if(!ocPicture(next) && !(next>=0x2300 && next<=0x2bff))break;
        }else if(!(tail>=0x1f3fb && tail<=0x1f3ff) && !(tail>=0xe0020 && tail<=0xe007f))break;
        end=p;*compound=YES;
    }
    return end;
}
static NSString *clipLabel(NSString *s,NSUInteger limit) {
    if([s length]<=limit)return s;
    if(!limit)return @"";
    NSUInteger n=MIN([s length],limit+4);
    unichar stack[256],*u=n<=256?stack:malloc(n*sizeof(*u));
    if(!u)return @"…";
    [s getCharacters:u range:NSMakeRange(0,n)];
    NSUInteger i=0;
    while(i<limit){
        BOOL picture,compound;
        NSUInteger p=i;
        unsigned x=ocScalar(u,n,&p);
        p=ocCluster(u,n,p,x,&picture,&compound);
        if(p>limit)break;
        i=p;
    }
    if(u!=stack)free(u);
    return [[s substringToIndex:i] stringByAppendingString:@"…"];
}
typedef BOOL (*OCGlyphProbe)(NSString *);
static NSString *ocDisplayText(NSString *s,OCGlyphProbe probe){
    NSUInteger n=[s length],i=0,start=0;
    if(!n)return s;
    unichar stack[256],*u=n<=256?stack:malloc(n*sizeof(*u));
    if(!u)return s;
    [s getCharacters:u range:NSMakeRange(0,n)];
    NSMutableString *out=nil;
    while(i<n){
        NSUInteger first=i;
        unsigned x=ocScalar(u,n,&i);
        if(!ocDirectional(x)){
            BOOL picture,compound;
            i=ocCluster(u,n,i,x,&picture,&compound);
            if(!picture)continue;
            // Scalar coverage alone cannot certify a multi-codepoint glyph.
            if(!compound && probe && probe([s substringWithRange:NSMakeRange(first,i-first)]))continue;
        }
        if(!out)out=[NSMutableString stringWithCapacity:n];
        if(first>start)[out appendString:[s substringWithRange:NSMakeRange(start,first-start)]];
        if(!ocDirectional(x)){
            if(x<128)[out appendFormat:@"[%c]",(int)x];
            else [out appendString:emojiName(x)];
        }
        start=i;
    }
    if(u!=stack)free(u);
    if(!out)return s;
    if(start<n)[out appendString:[s substringFromIndex:start]];
    return out;
}
static inline NSString *readableEmojiLegacy(NSString *s){return ocDisplayText(s,NULL);}
#endif
