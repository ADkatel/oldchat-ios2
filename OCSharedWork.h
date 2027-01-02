#ifndef OC_SHARED_WORK_H
#define OC_SHARED_WORK_H
#import <Foundation/Foundation.h>
// Workers only. The registry retains the session key only while work is in
// progress. No network/disk access or waiting under the registry lock.
static NSMutableDictionary *ocFlights;
static NSArray *OCJoinFlight(NSArray *key,BOOL *owner){
    @synchronized([NSLock class]){
        if(!ocFlights)ocFlights=[[NSMutableDictionary alloc] init];
        NSArray *task=[ocFlights objectForKey:key];
        *owner=!task;
        if(!task){
            NSLock *lock=[[[NSLock alloc] init] autorelease];
            [lock lock];
            task=[NSArray arrayWithObjects:lock,[NSMutableDictionary dictionary],nil];
            [ocFlights setObject:task forKey:key];
        }
        return [[task retain] autorelease];
    }
}
static void OCFinishFlight(NSArray *key,NSArray *task,id result,NSException *error){
    NSMutableDictionary *box=[task lastObject];
    if(result)[box setObject:result forKey:@"result"];
    if(error)[box setObject:error forKey:@"error"];
    @synchronized([NSLock class]){
        [ocFlights removeObjectForKey:key];
        [[task objectAtIndex:0] unlock];
    }
}
static id OCWaitFlight(NSArray *task){
    NSLock *lock=[task objectAtIndex:0];
    [lock lock];[lock unlock];
    NSException *error=[[task lastObject] objectForKey:@"error"];
    if(error)@throw error;
    return [[task lastObject] objectForKey:@"result"];
}
#endif
