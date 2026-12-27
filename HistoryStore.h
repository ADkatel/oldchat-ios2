#import <Foundation/Foundation.h>
#include <sqlite3.h>

// Single-owner connection: instantiate and use on the storage worker only.
@interface HistoryStore : NSObject {
    sqlite3 *db;
}
- (id)initWithPath:(NSString *)path error:(NSString **)error;
- (BOOL)clearMessagesForChat:(long long)chat error:(NSString **)error;
- (BOOL)mergeMessages:(NSArray *)messages chat:(long long)chat error:(NSString **)error;
// Import older plist data as unconfirmed records, without overwriting newer rows.
- (BOOL)importLegacy:(NSArray *)messages chat:(long long)chat error:(NSString **)error;
// Atomically store a server-confirmed history page and its exact request boundary.
- (BOOL)storePage:(NSArray *)messages chat:(long long)chat direction:(NSString *)direction anchor:(long long)anchor hasMore:(BOOL)hasMore error:(NSString **)error;
// Returns only a previously confirmed page for this exact cursor; nil means unknown.
- (NSDictionary *)confirmedPageBefore:(long long)anchor chat:(long long)chat error:(NSString **)error;
// Persist a complete poll response before advancing its pts, in one transaction.
- (BOOL)commitEvents:(NSArray *)events pts:(long long)pts error:(NSString **)error;
- (BOOL)commitEvents:(NSArray *)events pts:(long long)pts delivery:(NSDictionary *)delivery error:(NSString **)error;
- (NSDictionary *)pendingDelivery:(NSString **)error;
- (BOOL)acknowledgeDelivery:(long long)pts error:(NSString **)error;
- (long long)committedPTS:(NSString **)error;
- (long long)committedPTS:(NSString **)error initialized:(BOOL *)initialized;
- (BOOL)isHistoryStart:(long long)seq chat:(long long)chat error:(NSString **)error;
- (NSArray *)coveredMessagesBefore:(long long)anchor chat:(long long)chat limit:(int)limit error:(NSString **)error;
- (long long)highestSeqForChat:(long long)chat error:(NSString **)error;
- (long long)highestCoveredSeqForChat:(long long)chat error:(NSString **)error;
- (NSArray *)coveredMessagesThrough:(long long)upper chat:(long long)chat limit:(int)limit error:(NSString **)error;
- (NSDictionary *)confirmedMessagesBefore:(long long)anchor chat:(long long)chat limit:(int)limit error:(NSString **)error;
- (NSArray *)messagesBefore:(long long)anchor chat:(long long)chat limit:(int)limit error:(NSString **)error;
@end
