// Pure foreground scheduling policy. Seconds, not milliseconds.
#ifndef OC_SYNC_POLICY
#define OC_SYNC_POLICY
static inline int OCHistoryReadMatches(unsigned long generation,unsigned long epoch,
        long long deliveredGeneration,long long deliveredEpoch){
    return deliveredGeneration==generation && deliveredEpoch==epoch;
}
static inline int ocPollSeconds(int visibleGroup, double idle) {
    if (!visibleGroup || idle < 0 || idle >= 90) return 25;
    return idle < 30 ? 6 : 12;
}
static inline int ocRetrySeconds(unsigned failures, int serverMinimum) {
    int backoff = failures < 2 ? 2 : failures == 2 ? 4 : failures == 3 ? 8 : 30;
    return serverMinimum > backoff ? serverMinimum : backoff;
}
static inline int ocDirectStep(long long displayed,long long seq, int fullMessage) {
    return fullMessage && displayed > 0 && seq > displayed && seq - displayed == 1;
}
static inline int ocNeedsAfter(long long target,long long local,int incomplete) {
    return incomplete || target > local;
}
static inline int ocOpenNeedsHistory(long long top,long long local,int incomplete) {
    return ocNeedsAfter(top,local,incomplete) || (top<0 && local<=0);
}
// A stale session needs one latest window. Older intervals remain demand-paged.
static inline int ocFetchTail(long long top,long long anchor,int incomplete,int batch) {
    return incomplete || anchor<=0 || top<0 || (top>anchor && top-anchor>batch);
}
#endif
