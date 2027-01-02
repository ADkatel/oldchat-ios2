#ifndef OC_SCRATCH_STATUS_H
#define OC_SCRATCH_STATUS_H

// Offline-verified status precedence for the existing 0.5.20 behavior:
// explicit ticket counts win over can_play, which wins over the scratched flag.
// Conflicting count/can_play fixtures remain unchanged because public docs
// do not establish server precedence; see COIN_STATUS_FIXTURES_0.5.20.plist.
static NSString *ocCoinStatusPlainValue(id value) {
    if([value isKindOfClass:[NSNumber class]]) return [value description];
    return [value isKindOfClass:[NSString class]] && [value length]?value:nil;
}
static NSString *ocCoinStatusFirstText(NSDictionary *item,NSString *keys) {
    for(NSString *key in [keys componentsSeparatedByString:@" "]) {
        NSString *value=ocCoinStatusPlainValue([item objectForKey:key]);
        if(value) return value;
    }
    return nil;
}
static NSInteger ocCoinStatusAvailableTickets(NSDictionary *status) {
    NSString *left=ocCoinStatusFirstText(status,@"remaining remaining_count remaining_times scratch_remaining left");
    if(left) return [left integerValue]>0?[left integerValue]:0;
    NSString *flag=ocCoinStatusPlainValue([status objectForKey:@"can_play"]);
    if(flag) return [flag boolValue]?1:0;
    id scratched=[status objectForKey:@"already_scratched"] ?: [status objectForKey:@"scratched_today"];
    if(scratched && [scratched respondsToSelector:@selector(boolValue)]) return [scratched boolValue]?0:1;
    return -2;
}

#endif
