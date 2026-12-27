#ifndef OLDCHAT_PLATFORM_H
#define OLDCHAT_PLATFORM_H
#import <Foundation/Foundation.h>

// Build profiles only select available platform facilities. Protocol, account
// isolation and message window sizes are identical on every target.
#ifndef OC_TARGET
#define OC_TARGET 200
#endif
#if OC_TARGET != 200 && OC_TARGET != 321 && OC_TARGET != 430
#error Unrecognised OldChat platform
#endif
// Read screen capabilities on the main thread once, before any worker starts.
typedef struct { unsigned thumbEdge, bitmapBudget, tileLimit; BOOL highDensity; } OCImagePolicy;
static inline OCImagePolicy OCImagePolicyForScreen(BOOL modernCPU, BOOL highDensity) {
    if(!modernCPU)return (OCImagePolicy){192,2*1024*1024,10,NO};
    if(highDensity)return (OCImagePolicy){320,5*1024*1024,8,YES};
    return (OCImagePolicy){192,3*1024*1024,10,NO};
}
static inline double OCScanDelay(double elapsed) {
    return elapsed>=0 && elapsed<.095 ? .095-elapsed : 0;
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

static inline NSString *OCDataRoot(void) {
    static NSString *base;
    if(!base){
        @synchronized([NSBundle class]){
            if(!base)base=[OCStorageBase([[NSBundle mainBundle] bundlePath],NSHomeDirectory()) copy];
        }
    }
    return base;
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
