#include <limits.h>
#import "HistoryStore.h"
#import "OCMessagePolicy.h"
#include <string.h>
#import "OCPlatform.h"
#define OCT(c,e) (OCStoredEnglish()?(e):(c))
#include <sys/stat.h>
static BOOL execSQL(sqlite3 *db,const char *sql,NSString **error) {
    char *msg=NULL;
    int rc=sqlite3_exec(db,sql,NULL,NULL,&msg);
    if(rc!=SQLITE_OK && error) *error=[NSString stringWithUTF8String:msg ?: sqlite3_errmsg(db)];
    if(msg) sqlite3_free(msg);
    return rc==SQLITE_OK;
}
// Only a clean v2 schema can be migrated or read without tombstone filtering.
// Treat an inconclusive schema read like a partial migration.
static BOOL noRemovalTable(sqlite3 *db){
    sqlite3_stmt *query=NULL;
    if(sqlite3_prepare_v2(db,"SELECT 1 FROM sqlite_master WHERE name='local_removed' COLLATE NOCASE",-1,&query,NULL)!=SQLITE_OK)return NO;
    BOOL clean=sqlite3_step(query)==SQLITE_DONE;
    sqlite3_finalize(query);
    return clean;
}
static BOOL coverageHasIDColumn(sqlite3 *db) {
    sqlite3_stmt *stmt=NULL;
    if(sqlite3_prepare_v2(db,"PRAGMA table_info(coverage)",-1,&stmt,NULL)!=SQLITE_OK) return NO;
    BOOL found=NO;
    while(sqlite3_step(stmt)==SQLITE_ROW) {
        const unsigned char *name=sqlite3_column_text(stmt,1);
        if(name && !strcmp((const char *)name,"id")) { found=YES; break; }
    }
    sqlite3_finalize(stmt);
    return found;
}
// Walk older server-confirmed intervals. Before-pages stop at the last
// returned sequence. Latest pages and after-pages may also connect when their last_seq is exactly
// one below the current lower bound (adjacent chunks produced by sequential pages).
static long long chainLower(sqlite3 *db,long long chat,long long lower,NSString **error) {
    // Ordered inclusive ranges. A before page excludes its anchor. Once
    // an interval misses the chain, every remaining interval misses it too.
    const char *sql="SELECT CASE WHEN direction='after' THEN anchor ELSE first_seq END AS lo, last_seq AS hi FROM coverage WHERE chat_id=? AND first_seq>0 AND direction IN ('before','after') ORDER BY hi DESC,lo ASC";
    sqlite3_stmt *stmt=NULL;
    if(sqlite3_prepare_v2(db,sql,-1,&stmt,NULL)!=SQLITE_OK) goto fail;
    sqlite3_bind_int64(stmt,1,chat);
    int rc;
    while((rc=sqlite3_step(stmt))==SQLITE_ROW) {
        if(sqlite3_column_int64(stmt,1)<lower-1) break;
        long long lo=sqlite3_column_int64(stmt,0);
        if(lo<lower) lower=lo;
    }
    if(rc!=SQLITE_DONE && rc!=SQLITE_ROW) goto fail;
    sqlite3_finalize(stmt); stmt=NULL;
    // A newer, explicitly complete head snapshot supersedes older coverage.
    // Keep the payloads and tombstones: a visibility change is not a deletion.
    if(sqlite3_prepare_v2(db,"SELECT first_seq,has_more FROM coverage WHERE chat_id=? AND direction='before' AND anchor=0 AND first_seq>0 ORDER BY id DESC LIMIT 1",-1,&stmt,NULL)!=SQLITE_OK)goto fail;
    sqlite3_bind_int64(stmt,1,chat);
    rc=sqlite3_step(stmt);
    if(rc==SQLITE_ROW && sqlite3_column_type(stmt,1)!=SQLITE_NULL && !sqlite3_column_int(stmt,1)){
        long long floorSeq=sqlite3_column_int64(stmt,0);
        if(floorSeq>lower)lower=floorSeq;
    }
    if(rc!=SQLITE_ROW && rc!=SQLITE_DONE)goto fail;
    sqlite3_finalize(stmt);
    return lower;
fail:
    if(stmt) sqlite3_finalize(stmt);
    if(error) *error=OCT(@"读取确认消息范围失败",@"Cannot read confirmed range");
    return -1;
}
static long long numberFromRow(NSDictionary *row) {
    id value=[row objectForKey:@"seq"];
    return [value respondsToSelector:@selector(longLongValue)]?[value longLongValue]:0;
}
static NSInteger historyOrder(id left,id right,void *context){
    long long a=numberFromRow(left),b=numberFromRow(right);
    return a==b?NSOrderedSame:(a<b?NSOrderedAscending:NSOrderedDescending);
}
// Compare under the same BEGIN IMMEDIATE as the write. A byte-identical
// replay needs neither plist decoding nor another SQLite replacement.
static int checkReplay(sqlite3_stmt *lookup,long long chat,NSNumber *key,NSData *data,
                       NSDictionary *incoming,NSMutableDictionary *preserved) {
    sqlite3_reset(lookup);
    sqlite3_bind_int64(lookup,1,chat);
    sqlite3_bind_int64(lookup,2,[key longLongValue]);
    int rc=sqlite3_step(lookup);
    if(rc==SQLITE_DONE)return 0;
    if(rc!=SQLITE_ROW)return -1;
    const void *bytes=sqlite3_column_blob(lookup,0);
    int size=sqlite3_column_bytes(lookup,0);
    if(!bytes || size<=0)return 0;
    if((NSUInteger)size==[data length] && memcmp(bytes,[data bytes],size)==0)return 1;
    NSData *prior=[NSData dataWithBytes:bytes length:size];
    id old=[NSPropertyListSerialization propertyListFromData:prior mutabilityOption:NSPropertyListImmutable format:NULL errorDescription:NULL];
    if(![old isKindOfClass:[NSDictionary class]] || numberFromRow(old)!=[key longLongValue] ||
       !OCKeepStoredMessage(old,incoming))return 0;
    [preserved setObject:old forKey:key];
    return 1;
}
// Existing v3 databases can have after pages whose last_seq is just the
// maximum seen. Repair only their proofs once, without deleting any bodies.
static BOOL repairAfterProofs(sqlite3 *db,NSString **error){
    sqlite3_stmt *stmt=NULL;
    if(sqlite3_prepare_v2(db,"SELECT value FROM sync_meta WHERE name='after_prefix_v1'",-1,&stmt,NULL)!=SQLITE_OK)return NO;
    int rc=sqlite3_step(stmt);
    sqlite3_finalize(stmt);stmt=NULL;
    if(rc==SQLITE_ROW)return YES;
    if(rc!=SQLITE_DONE || !execSQL(db,"BEGIN IMMEDIATE",error))return NO;
    BOOL ok=sqlite3_prepare_v2(db,"SELECT id,anchor,last_seq,payload FROM coverage WHERE direction='after' AND first_seq>0",-1,&stmt,NULL)==SQLITE_OK;
    NSMutableDictionary *fixes=[NSMutableDictionary dictionary];
    while(ok && (rc=sqlite3_step(stmt))==SQLITE_ROW){
        NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
        long long anchor=sqlite3_column_int64(stmt,1);
        NSData *blob=[NSData dataWithBytes:sqlite3_column_blob(stmt,3) length:sqlite3_column_bytes(stmt,3)];
        id list=[blob length]?[NSPropertyListSerialization propertyListFromData:blob mutabilityOption:NSPropertyListImmutable format:NULL errorDescription:NULL]:nil;
        NSMutableSet *ids=[NSMutableSet set];
        if([list isKindOfClass:[NSArray class]])for(id value in list)
            [ids addObject:[NSNumber numberWithLongLong:OCMessageInteger(value)]];
        long long last=OCConfirmedPrefix(anchor,ids);
        if(last==anchor || last<sqlite3_column_int64(stmt,2))
            [fixes setObject:[NSNumber numberWithLongLong:last==anchor?0:last] forKey:[NSNumber numberWithLongLong:sqlite3_column_int64(stmt,0)]];
        [pool drain];
    }
    if(rc!=SQLITE_DONE)ok=NO;
    if(stmt)sqlite3_finalize(stmt);
    stmt=NULL;
    if(ok && [fixes count])ok=sqlite3_prepare_v2(db,"UPDATE coverage SET first_seq=CASE WHEN ?1=0 THEN 0 ELSE anchor+1 END,last_seq=?1,has_more=1 WHERE id=?2",-1,&stmt,NULL)==SQLITE_OK;
    for(NSNumber *key in fixes){
        if(!ok)break;
        sqlite3_reset(stmt);
        sqlite3_bind_int64(stmt,1,[[fixes objectForKey:key] longLongValue]);
        sqlite3_bind_int64(stmt,2,[key longLongValue]);
        ok=sqlite3_step(stmt)==SQLITE_DONE;
    }
    if(stmt)sqlite3_finalize(stmt);
    if(ok)ok=execSQL(db,"INSERT OR REPLACE INTO sync_meta(name,value) VALUES('after_prefix_v1',1);COMMIT",error);
    if(!ok)execSQL(db,"ROLLBACK",NULL);
    return ok;
}
@implementation HistoryStore
- (id)initWithPath:(NSString *)path error:(NSString **)error {
    if(!(self=[super init])) return nil;
    int rc=sqlite3_open([path fileSystemRepresentation],&db);
    if(rc!=SQLITE_OK) { if(error) *error=[NSString stringWithUTF8String:sqlite3_errmsg(db)]; [self release]; return nil; }
    chmod([path fileSystemRepresentation],0600);
    sqlite3_busy_timeout(db,3000);
    if(!execSQL(db,"PRAGMA cache_size=100",error)) { [self release]; return nil; }
    int schema=-1;
    sqlite3_stmt *versionStmt=NULL;
    if(sqlite3_prepare_v2(db,"PRAGMA user_version",-1,&versionStmt,NULL)==SQLITE_OK) {
        if(sqlite3_step(versionStmt)==SQLITE_ROW) schema=sqlite3_column_int(versionStmt,0);
        sqlite3_finalize(versionStmt);
    }
    if(schema<0){ if(error)*error=OCT(@"无法读取数据库版本",@"Cannot read database version");[self release];return nil; }
    if(schema>3){if(error)*error=OCT(@"聊天数据库版本过新",@"Unsupported history database version");[self release];return nil;}
    if(schema<2) {
        if(!execSQL(db,"CREATE TABLE IF NOT EXISTS messages (chat_id INTEGER NOT NULL, seq INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(chat_id,seq)); CREATE TABLE IF NOT EXISTS coverage (id INTEGER PRIMARY KEY AUTOINCREMENT, chat_id INTEGER NOT NULL, direction TEXT NOT NULL, anchor INTEGER NOT NULL, first_seq INTEGER NOT NULL DEFAULT 0, last_seq INTEGER NOT NULL DEFAULT 0, has_more INTEGER, payload BLOB); CREATE INDEX IF NOT EXISTS coverage_page_lookup ON coverage(chat_id,direction,anchor); CREATE INDEX IF NOT EXISTS coverage_page_range ON coverage(chat_id,direction,anchor,first_seq,last_seq); CREATE TABLE IF NOT EXISTS sync_events (pts INTEGER PRIMARY KEY, payload BLOB NOT NULL); CREATE TABLE IF NOT EXISTS sync_meta (name TEXT PRIMARY KEY, value INTEGER NOT NULL); CREATE TABLE IF NOT EXISTS sync_delivery (pts INTEGER PRIMARY KEY,payload BLOB NOT NULL);",error)) { [self release]; return nil; }
        if(!coverageHasIDColumn(db)) {
            // Old schema keyed pages by (chat,direction,anchor); every new latest page overwrote
            // the previous latest page and destroyed proof for older cached chunks. Preserve all
            // confirmed page ranges in the migration.
            if(!execSQL(db,"BEGIN IMMEDIATE; DROP TABLE IF EXISTS coverage_new; CREATE TABLE coverage_new (id INTEGER PRIMARY KEY AUTOINCREMENT, chat_id INTEGER NOT NULL, direction TEXT NOT NULL, anchor INTEGER NOT NULL, first_seq INTEGER NOT NULL DEFAULT 0, last_seq INTEGER NOT NULL DEFAULT 0, has_more INTEGER, payload BLOB); INSERT INTO coverage_new(chat_id,direction,anchor,first_seq,last_seq,has_more,payload) SELECT chat_id,direction,anchor,COALESCE(first_seq,0),COALESCE(last_seq,0),has_more,payload FROM coverage; DROP TABLE coverage; ALTER TABLE coverage_new RENAME TO coverage; CREATE INDEX IF NOT EXISTS coverage_page_lookup ON coverage(chat_id,direction,anchor); CREATE INDEX IF NOT EXISTS coverage_page_range ON coverage(chat_id,direction,anchor,first_seq,last_seq); COMMIT;",error)) { execSQL(db,"ROLLBACK",NULL); [self release]; return nil; }
        }
        if(!execSQL(db,"PRAGMA user_version=2",error)) { [self release]; return nil; }
    }
    if(schema<3 && !noRemovalTable(db)){
        if(error)*error=OCT(@"无法确认旧版删除记录",@"Cannot verify legacy deletions");
        [self release];return nil;
    }
    if(schema<3 && !execSQL(db,
        "BEGIN IMMEDIATE;"
        "CREATE TABLE IF NOT EXISTS local_removed(chat_id INTEGER NOT NULL,seq INTEGER NOT NULL,PRIMARY KEY(chat_id,seq));"
        "CREATE TRIGGER IF NOT EXISTS retain_removed BEFORE INSERT ON messages "
        "WHEN EXISTS(SELECT 1 FROM local_removed WHERE chat_id=NEW.chat_id AND seq=NEW.seq) "
        "BEGIN SELECT RAISE(IGNORE); END;"
        "PRAGMA user_version=3;COMMIT;",error)){
        execSQL(db,"ROLLBACK",NULL);[self release];return nil;
    }
    if(!repairAfterProofs(db,error)){
        if(error && !*error)*error=@"Cannot verify history coverage";
        [self release];return nil;
    }
    return self;
}
- (NSSet *)removedSequencesForChat:(long long)chat {
    sqlite3_stmt *stmt=NULL;
    if(sqlite3_prepare_v2(db,"SELECT seq FROM local_removed WHERE chat_id=?",-1,&stmt,NULL)!=SQLITE_OK)return nil;
    sqlite3_bind_int64(stmt,1,chat);
    NSMutableSet *ids=[NSMutableSet set];
    int rc;
    while((rc=sqlite3_step(stmt))==SQLITE_ROW)
        [ids addObject:[NSNumber numberWithLongLong:sqlite3_column_int64(stmt,0)]];
    sqlite3_finalize(stmt);
    return rc==SQLITE_DONE?ids:nil;
}
- (BOOL)deleteLocalSequences:(NSArray *)seqs chat:(long long)chat error:(NSString **)error {
    if(chat<=0 || ![seqs isKindOfClass:[NSArray class]] || ![seqs count] || [seqs count]>20){
        if(error)*error=OCT(@"删除项目无效",@"Invalid selection");return NO;
    }
    if(!execSQL(db,"BEGIN IMMEDIATE",error))return NO;
    sqlite3_stmt *replace=NULL,*mark=NULL;
    BOOL ok=sqlite3_prepare_v2(db,"INSERT OR REPLACE INTO messages(chat_id,seq,payload) VALUES(?,?,?)",-1,&replace,NULL)==SQLITE_OK &&
        sqlite3_prepare_v2(db,"INSERT OR IGNORE INTO local_removed(chat_id,seq) VALUES(?,?)",-1,&mark,NULL)==SQLITE_OK;
    for(id raw in seqs){
        long long seq=[raw respondsToSelector:@selector(longLongValue)]?[raw longLongValue]:0;
        if(!ok || seq<=0){ok=NO;break;}
        NSDictionary *stub=[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithLongLong:seq],@"seq",[NSNumber numberWithBool:YES],@"local_removed",nil];
        NSData *data=[NSPropertyListSerialization dataFromPropertyList:stub format:NSPropertyListBinaryFormat_v1_0 errorDescription:NULL];
        if(!data){ok=NO;break;}
        sqlite3_reset(replace);sqlite3_bind_int64(replace,1,chat);sqlite3_bind_int64(replace,2,seq);
        sqlite3_bind_blob(replace,3,[data bytes],(int)[data length],SQLITE_TRANSIENT);
        sqlite3_reset(mark);sqlite3_bind_int64(mark,1,chat);sqlite3_bind_int64(mark,2,seq);
        ok=sqlite3_step(replace)==SQLITE_DONE && sqlite3_step(mark)==SQLITE_DONE;
    }
    sqlite3_finalize(replace);sqlite3_finalize(mark);
    if(ok && execSQL(db,"COMMIT",error))return YES;
    execSQL(db,"ROLLBACK",NULL);
    if(error && !*error)*error=OCT(@"删除本机消息失败",@"Could not delete local messages");
    return NO;
}
- (BOOL)clearMessagesForChat:(long long)chat error:(NSString **)error {
    if(chat<=0 || !execSQL(db,"BEGIN IMMEDIATE",error)) return NO;
    char *sql=sqlite3_mprintf("DELETE FROM messages WHERE chat_id=%lld; DELETE FROM coverage WHERE chat_id=%lld; DELETE FROM local_removed WHERE chat_id=%lld;",chat,chat,chat);
    BOOL ok=sql && execSQL(db,sql,error) && execSQL(db,"COMMIT",error);
    sqlite3_free(sql);
    if(!ok) execSQL(db,"ROLLBACK",NULL);
    return ok;
}
- (BOOL)mergeMessages:(NSArray *)messages chat:(long long)chat error:(NSString **)error {
    return [self mergeMessages:messages chat:chat preserving:nil error:error];
}
- (BOOL)mergeMessages:(NSArray *)messages chat:(long long)chat preserving:(NSMutableDictionary *)preserved error:(NSString **)error {
    if(chat<=0 || ![messages isKindOfClass:[NSArray class]]) { if(error) *error=OCT(@"消息格式无效",@"Invalid message"); return NO; }
    NSMutableArray *prepared=[NSMutableArray array];
    // This path handles authoritative rows, including sent messages and
    // around-page results. An invalid row must not produce a partial success.
    NSMutableSet *seen=[NSMutableSet setWithCapacity:[messages count]];
    for(id row in messages){
        if(![row isKindOfClass:[NSDictionary class]]){
            if(error)*error=OCT(@"消息格式无效",@"Invalid message");return NO;
        }
        long long seq=numberFromRow(row);
        id cid=[row objectForKey:@"chat_id"];
        NSNumber *key=[NSNumber numberWithLongLong:seq];
        if(seq<=0 || [seen containsObject:key] || (cid && (![cid respondsToSelector:@selector(longLongValue)] || [cid longLongValue]!=chat))){
            if(error)*error=OCT(@"消息编号或会话不匹配",@"Message ID or chat mismatch");return NO;
        }
        NSData *payload=[NSPropertyListSerialization dataFromPropertyList:row format:NSPropertyListBinaryFormat_v1_0 errorDescription:NULL];
        if(!payload){if(error)*error=OCT(@"消息无法保存",@"Cannot encode message");return NO;}
        [seen addObject:key];
        [prepared addObject:[NSArray arrayWithObjects:key,payload,row,nil]];
    }
    if(![prepared count]) return YES;
    if(!execSQL(db,"BEGIN IMMEDIATE",error)) return NO;
    sqlite3_stmt *stmt=NULL; BOOL ok=YES;
    if(sqlite3_prepare_v2(db,"INSERT OR REPLACE INTO messages(chat_id,seq,payload) VALUES(?,?,?)",-1,&stmt,NULL)!=SQLITE_OK) ok=NO;
    sqlite3_stmt *lookup=NULL;
    if(ok)ok=sqlite3_prepare_v2(db,"SELECT payload FROM messages WHERE chat_id=? AND seq=?",-1,&lookup,NULL)==SQLITE_OK;
    for(NSArray *entry in prepared) {
        if(!ok) break;
        NSNumber *seq=[entry objectAtIndex:0]; NSData *payload=[entry objectAtIndex:1];
        int replay=checkReplay(lookup,chat,seq,payload,[entry objectAtIndex:2],preserved);
        if(replay<0){ok=NO;break;}
        if(replay>0)continue;
        sqlite3_reset(stmt); sqlite3_clear_bindings(stmt);
        sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_int64(stmt,2,[seq longLongValue]);
        sqlite3_bind_blob(stmt,3,[payload bytes],(int)[payload length],SQLITE_TRANSIENT);
        if(sqlite3_step(stmt)!=SQLITE_DONE) ok=NO;
    }
    if(lookup)sqlite3_finalize(lookup);
    if(stmt) sqlite3_finalize(stmt);
    if(ok) ok=execSQL(db,"COMMIT",error);
    if(!ok) { if(error && !*error) *error=[NSString stringWithUTF8String:sqlite3_errmsg(db)]; execSQL(db,"ROLLBACK",NULL); }
    return ok;
}
- (BOOL)importLegacy:(NSArray *)messages chat:(long long)chat error:(NSString **)error {
    if(chat<=0 || ![messages isKindOfClass:[NSArray class]]) { if(error) *error=OCT(@"旧缓存格式无效",@"Invalid legacy cache"); return NO; }
    if(!execSQL(db,"BEGIN IMMEDIATE",error)) return NO;
    sqlite3_stmt *stmt=NULL; BOOL ok=YES;
    if(sqlite3_prepare_v2(db,"INSERT OR IGNORE INTO messages(chat_id,seq,payload) VALUES(?,?,?)",-1,&stmt,NULL)!=SQLITE_OK) ok=NO;
    for(NSDictionary *row in messages) {
        if(!ok) break;
        if(![row isKindOfClass:[NSDictionary class]]) continue;
        id value=[row objectForKey:@"seq"]; long long seq=[value respondsToSelector:@selector(longLongValue)]?[value longLongValue]:0;
        if(seq<=0) continue;
        id embedded=[row objectForKey:@"chat_id"];
        if(embedded && [embedded respondsToSelector:@selector(longLongValue)] && [embedded longLongValue]>0 && [embedded longLongValue]!=chat) continue;
        NSData *data=[NSPropertyListSerialization dataFromPropertyList:row format:NSPropertyListBinaryFormat_v1_0 errorDescription:NULL];
        if(!data) continue;
        sqlite3_reset(stmt); sqlite3_clear_bindings(stmt); sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_int64(stmt,2,seq); sqlite3_bind_blob(stmt,3,[data bytes],(int)[data length],SQLITE_TRANSIENT);
        if(sqlite3_step(stmt)!=SQLITE_DONE) { ok=NO; break; }
    }
    if(stmt) sqlite3_finalize(stmt);
    if(ok) ok=execSQL(db,"COMMIT",error);
    if(!ok) { if(error && !*error) *error=OCT(@"旧缓存导入失败，原文件保留",@"Import failed. Original kept."); execSQL(db,"ROLLBACK",NULL); }
    return ok;
}
- (BOOL)storePage:(NSArray *)messages chat:(long long)chat direction:(NSString *)direction anchor:(long long)anchor hasMore:(BOOL)hasMore error:(NSString **)error {
    return [self storePage:messages chat:chat direction:direction anchor:anchor hasMore:hasMore preserving:nil error:error];
}
- (BOOL)storePage:(NSArray *)messages chat:(long long)chat direction:(NSString *)direction anchor:(long long)anchor hasMore:(BOOL)hasMore preserving:(NSMutableDictionary *)preserved error:(NSString **)error {
    if(![messages isKindOfClass:[NSArray class]] || chat<=0 || anchor<0 || !([direction isEqual:@"before"] || [direction isEqual:@"after"])) { if(error) *error=OCT(@"无效历史页",@"Invalid history page"); return NO; }
    if(!execSQL(db,"BEGIN IMMEDIATE",error)) return NO;
    sqlite3_stmt *stmt=NULL; BOOL ok=YES; long long first=0,last=0;
    if(sqlite3_prepare_v2(db,"INSERT OR REPLACE INTO messages(chat_id,seq,payload) VALUES(?,?,?)",-1,&stmt,NULL)!=SQLITE_OK) ok=NO;
    sqlite3_stmt *lookup=NULL;
    if(ok)ok=sqlite3_prepare_v2(db,"SELECT payload FROM messages WHERE chat_id=? AND seq=?",-1,&lookup,NULL)==SQLITE_OK;
    NSMutableArray *ids=[NSMutableArray array]; NSMutableSet *seen=[NSMutableSet set];
    for(NSDictionary *row in messages) {
        if(!ok || ![row isKindOfClass:[NSDictionary class]]) { ok=NO; break; }
        id value=[row objectForKey:@"seq"];
        long long seq=[value respondsToSelector:@selector(longLongValue)]?[value longLongValue]:0;
        id embedded=[row objectForKey:@"chat_id"];
        if(embedded && (![embedded respondsToSelector:@selector(longLongValue)] || [embedded longLongValue]!=chat)) { ok=NO; break; }
        if(seq<=0 || (anchor>0 && (([direction isEqual:@"before"] && seq>=anchor) || ([direction isEqual:@"after"] && seq<=anchor)))) { ok=NO; break; }
        NSNumber *idNum=[NSNumber numberWithLongLong:seq];
        if([seen containsObject:idNum]) { ok=NO; break; }
        [seen addObject:idNum]; [ids addObject:idNum];
        NSData *payload=[NSPropertyListSerialization dataFromPropertyList:row format:NSPropertyListBinaryFormat_v1_0 errorDescription:NULL];
        if(!payload) { ok=NO; break; }
        int replay=checkReplay(lookup,chat,idNum,payload,row,preserved);
        if(replay<0){ok=NO;break;}
        if(!replay){
            sqlite3_reset(stmt); sqlite3_clear_bindings(stmt); sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_int64(stmt,2,seq); sqlite3_bind_blob(stmt,3,[payload bytes],(int)[payload length],SQLITE_TRANSIENT);
            if(sqlite3_step(stmt)!=SQLITE_DONE) { ok=NO; break; }
        }
        if(!first || seq<first) first=seq; if(seq>last) last=seq;
    }
    if(lookup)sqlite3_finalize(lookup);
    if(stmt) sqlite3_finalize(stmt); stmt=NULL;
    // Retain every returned ID for exact page playback, but only certify
    // the contiguous suffix of a sparse before page for range stitching.
    if(ok && [direction isEqual:@"before"] && last>0 && last-first+1!=(long long)[seen count]){
        long long start=last;
        while(start>first && [seen containsObject:[NSNumber numberWithLongLong:start-1]])start--;
        first=start;hasMore=YES;
    }
    if(ok && [direction isEqual:@"after"] && last>0){
        long long certified=OCConfirmedPrefix(anchor,seen);
        if(certified<last)hasMore=YES;
        if(certified==anchor)first=last=0;
        else last=certified;
    }
    if(ok) {
        NSData *list=[NSPropertyListSerialization dataFromPropertyList:ids format:NSPropertyListBinaryFormat_v1_0 errorDescription:NULL];
        if(!list || sqlite3_prepare_v2(db,"DELETE FROM coverage WHERE chat_id=? AND direction=? AND anchor=? AND first_seq=? AND last_seq=?",-1,&stmt,NULL)!=SQLITE_OK) ok=NO;
        if(ok) {
            sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_text(stmt,2,[direction UTF8String],-1,SQLITE_TRANSIENT); sqlite3_bind_int64(stmt,3,anchor); sqlite3_bind_int64(stmt,4,first); sqlite3_bind_int64(stmt,5,last);
            if(sqlite3_step(stmt)!=SQLITE_DONE) ok=NO;
        }
        if(stmt) { sqlite3_finalize(stmt); stmt=NULL; }
        if(ok && sqlite3_prepare_v2(db,"INSERT INTO coverage(chat_id,direction,anchor,first_seq,last_seq,has_more,payload) VALUES(?,?,?,?,?,?,?)",-1,&stmt,NULL)!=SQLITE_OK) ok=NO;
        if(ok) {
            sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_text(stmt,2,[direction UTF8String],-1,SQLITE_TRANSIENT); sqlite3_bind_int64(stmt,3,anchor); sqlite3_bind_int64(stmt,4,first); sqlite3_bind_int64(stmt,5,last); sqlite3_bind_int(stmt,6,hasMore?1:0); sqlite3_bind_blob(stmt,7,[list bytes],(int)[list length],SQLITE_TRANSIENT);
            if(sqlite3_step(stmt)!=SQLITE_DONE) ok=NO;
        }
    }
    if(stmt) sqlite3_finalize(stmt);
    if(ok) ok=execSQL(db,"COMMIT",error);
    if(!ok) { if(error && !*error) *error=OCT(@"无法保存历史页，未更改缓存",@"Cannot save page. Cache unchanged."); execSQL(db,"ROLLBACK",NULL); }
    return ok;
}
- (NSDictionary *)confirmedPageBefore:(long long)anchor chat:(long long)chat error:(NSString **)error {
    sqlite3_stmt *stmt=NULL;
    if(sqlite3_prepare_v2(db,"SELECT payload,has_more FROM coverage WHERE chat_id=? AND direction='before' AND anchor=? ORDER BY id DESC LIMIT 1",-1,&stmt,NULL)!=SQLITE_OK) { if(error) *error=OCT(@"无法查询历史覆盖",@"Cannot check coverage"); return nil; }
    sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_int64(stmt,2,anchor);
    int rc=sqlite3_step(stmt); NSArray *ids=nil; BOOL more=NO;
    if(rc==SQLITE_ROW) {
        NSData *data=[NSData dataWithBytes:sqlite3_column_blob(stmt,0) length:sqlite3_column_bytes(stmt,0)];
        ids=[NSPropertyListSerialization propertyListFromData:data mutabilityOption:NSPropertyListImmutable format:NULL errorDescription:NULL]; more=sqlite3_column_int(stmt,1)!=0;
        if(![ids isKindOfClass:[NSArray class]]) { if(error) *error=OCT(@"历史覆盖数据损坏",@"Corrupt coverage"); ids=nil; }
    } else if(rc!=SQLITE_DONE && error) *error=OCT(@"无法查询历史覆盖",@"Cannot check coverage");
    [ids retain]; sqlite3_finalize(stmt);
    if(!ids) return nil;
    NSMutableArray *result=[NSMutableArray array];
    if(sqlite3_prepare_v2(db,"SELECT payload FROM messages WHERE chat_id=? AND seq=?",-1,&stmt,NULL)!=SQLITE_OK) { if(error) *error=OCT(@"无法读取历史记录",@"Cannot read history"); [ids release]; return nil; }
    for(id seq in ids) {
        if(![seq respondsToSelector:@selector(longLongValue)]) { if(error) *error=OCT(@"历史覆盖数据损坏",@"Corrupt coverage"); sqlite3_finalize(stmt); [ids release]; return nil; }
        sqlite3_reset(stmt); sqlite3_clear_bindings(stmt); sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_int64(stmt,2,[seq longLongValue]);
        if(sqlite3_step(stmt)!=SQLITE_ROW) { if(error) *error=OCT(@"历史页不完整",@"Incomplete history"); sqlite3_finalize(stmt); [ids release]; return nil; }
        NSData *data=[NSData dataWithBytes:sqlite3_column_blob(stmt,0) length:sqlite3_column_bytes(stmt,0)];
        id row=[NSPropertyListSerialization propertyListFromData:data mutabilityOption:NSPropertyListImmutable format:NULL errorDescription:NULL];
        if(![row isKindOfClass:[NSDictionary class]] || numberFromRow(row)!=[seq longLongValue]) { if(error) *error=OCT(@"历史记录损坏",@"Corrupt history"); sqlite3_finalize(stmt); [ids release]; return nil; }
        // Validate each slot in the coverage proof, even when it is not visible.
        if(![row objectForKey:@"local_removed"])[result addObject:row];
    }
    sqlite3_finalize(stmt); [ids release];
    [result sortUsingFunction:historyOrder context:NULL];
    return [NSDictionary dictionaryWithObjectsAndKeys:result,@"messages",[NSNumber numberWithBool:more],@"has_more",nil];
}
- (BOOL)commitEvents:(NSArray *)events pts:(long long)pts error:(NSString **)error {
    return [self commitEvents:events pts:pts delivery:nil error:error];
}
- (BOOL)commitEvents:(NSArray *)events pts:(long long)pts delivery:(NSDictionary *)delivery error:(NSString **)error {
    if(pts<0 || ![events isKindOfClass:[NSArray class]]) { if(error) *error=OCT(@"无效同步响应",@"Invalid sync reply"); return NO; }
    if(!execSQL(db,"BEGIN IMMEDIATE",error)) return NO;
    BOOL ok=YES; long long previous=0;
    sqlite3_stmt *old=NULL; long long oldPTS=0;
    if(sqlite3_prepare_v2(db,"SELECT value FROM sync_meta WHERE name='pts'",-1,&old,NULL)!=SQLITE_OK) ok=NO;
    if(ok) { int rc=sqlite3_step(old); if(rc==SQLITE_ROW) oldPTS=sqlite3_column_int64(old,0); else if(rc!=SQLITE_DONE) ok=NO; }
    if(old) sqlite3_finalize(old);
    if(pts<oldPTS) ok=NO;
    // The full batch is persisted in sync_delivery for crash recovery; the old
    // sync_events copy was never read and doubled the per-event plist work.
    for(NSDictionary *event in events) {
        if(!ok || ![event isKindOfClass:[NSDictionary class]]) { ok=NO; break; }
        id value=[event objectForKey:@"pts"]; long long eventPTS=[value respondsToSelector:@selector(longLongValue)]?[value longLongValue]:0;
        if(eventPTS<=oldPTS || eventPTS>pts || (previous && eventPTS<=previous)) { ok=NO; break; }
        previous=eventPTS;
    }
    sqlite3_stmt *message=NULL;
    if(ok && sqlite3_prepare_v2(db,"INSERT OR IGNORE INTO messages(chat_id,seq,payload) VALUES(?,?,?)",-1,&message,NULL)!=SQLITE_OK) ok=NO;
    for(NSDictionary *event in events) {
        if(!ok) break;
        id kind=[event objectForKey:@"kind"];
        if(![kind respondsToSelector:@selector(intValue)] || [kind intValue]<=0){ok=NO;break;}
        if([kind intValue]!=1)continue;
        id row=[event objectForKey:@"payload"], chatValue=[event objectForKey:@"chat_id"];
        long long cid=[chatValue respondsToSelector:@selector(longLongValue)]?[chatValue longLongValue]:0;
        if(![row isKindOfClass:[NSDictionary class]] || cid<=0 || numberFromRow(row)<=0) { ok=NO; break; }
        id embedded=[row objectForKey:@"chat_id"];
        if(embedded && (![embedded respondsToSelector:@selector(longLongValue)] || [embedded longLongValue]!=cid)) { ok=NO; break; }
        NSData *data=[NSPropertyListSerialization dataFromPropertyList:row format:NSPropertyListBinaryFormat_v1_0 errorDescription:NULL];
        if(!data) { ok=NO; break; }
        sqlite3_reset(message);
        sqlite3_bind_int64(message,1,cid);
        sqlite3_bind_int64(message,2,[[row objectForKey:@"seq"] longLongValue]);
        sqlite3_bind_blob(message,3,[data bytes],(int)[data length],SQLITE_TRANSIENT);
        ok=sqlite3_step(message)==SQLITE_DONE;
    }
    if(message) sqlite3_finalize(message);
    sqlite3_stmt *meta=NULL;
    if(ok && sqlite3_prepare_v2(db,"INSERT OR REPLACE INTO sync_meta(name,value) VALUES('pts',?)",-1,&meta,NULL)!=SQLITE_OK) ok=NO;
    if(ok) { sqlite3_bind_int64(meta,1,pts); if(sqlite3_step(meta)!=SQLITE_DONE) ok=NO; }
    if(meta) sqlite3_finalize(meta);
    if(ok && delivery) {
        NSData *data=[NSPropertyListSerialization dataFromPropertyList:delivery format:NSPropertyListBinaryFormat_v1_0 errorDescription:NULL];
        sqlite3_stmt *pending=NULL;
        ok=data && sqlite3_prepare_v2(db,"INSERT INTO sync_delivery VALUES(?,?)",-1,&pending,NULL)==SQLITE_OK;
        if(ok) {
            sqlite3_bind_int64(pending,1,pts);
            sqlite3_bind_blob(pending,2,[data bytes],(int)[data length],SQLITE_TRANSIENT);
            ok=sqlite3_step(pending)==SQLITE_DONE;
        }
        if(pending) sqlite3_finalize(pending);
    }
    if(ok) ok=execSQL(db,"COMMIT",error);
    if(!ok) { if(error && !*error) *error=OCT(@"同步记录写入失败，水位未更新",@"Sync write failed. Cursor unchanged."); execSQL(db,"ROLLBACK",NULL); }
    return ok;
}
- (NSDictionary *)pendingDelivery:(NSString **)error {
    sqlite3_stmt *stmt=NULL; NSDictionary *result=nil;
    if(sqlite3_prepare_v2(db,"SELECT payload FROM sync_delivery ORDER BY pts LIMIT 1",-1,&stmt,NULL)==SQLITE_OK) {
        int rc=sqlite3_step(stmt);
        if(rc==SQLITE_ROW) {
            NSData *data=[NSData dataWithBytes:sqlite3_column_blob(stmt,0) length:sqlite3_column_bytes(stmt,0)];
            result=[NSPropertyListSerialization propertyListFromData:data mutabilityOption:NSPropertyListImmutable format:NULL errorDescription:NULL];
            if(![result isKindOfClass:[NSDictionary class]]) { result=nil; if(error) *error=OCT(@"同步恢复记录损坏",@"Corrupt recovery data"); }
        } else if(rc!=SQLITE_DONE && error) *error=OCT(@"读取同步恢复记录失败",@"Cannot read recovery data");
    } else if(error) *error=OCT(@"打开同步恢复记录失败",@"Cannot open recovery data");
    if(stmt) sqlite3_finalize(stmt);
    return result;
}
- (BOOL)acknowledgeDelivery:(long long)pts error:(NSString **)error {
    sqlite3_stmt *stmt=NULL;
    BOOL ok=sqlite3_prepare_v2(db,"DELETE FROM sync_delivery WHERE pts=?",-1,&stmt,NULL)==SQLITE_OK;
    if(ok) { sqlite3_bind_int64(stmt,1,pts); ok=sqlite3_step(stmt)==SQLITE_DONE; }
    if(stmt) sqlite3_finalize(stmt);
    if(!ok && error) *error=OCT(@"确认同步恢复失败",@"Cannot confirm recovery");
    return ok;
}
- (long long)committedPTS:(NSString **)error {
    return [self committedPTS:error initialized:NULL];
}
- (long long)committedPTS:(NSString **)error initialized:(BOOL *)initialized {
    if(initialized)*initialized=NO;
    sqlite3_stmt *stmt=NULL; long long result=0;
    if(sqlite3_prepare_v2(db,"SELECT value FROM sync_meta WHERE name='pts'",-1,&stmt,NULL)!=SQLITE_OK) { if(error) *error=OCT(@"无法读取同步水位",@"Cannot read sync cursor"); return -1; }
    int rc=sqlite3_step(stmt); if(rc==SQLITE_ROW) { result=sqlite3_column_int64(stmt,0); if(initialized)*initialized=YES; } else if(rc!=SQLITE_DONE) { if(error) *error=OCT(@"无法读取同步水位",@"Cannot read sync cursor"); result=-1; }
    sqlite3_finalize(stmt); return result;
}
- (BOOL)isHistoryStart:(long long)seq chat:(long long)chat error:(NSString **)error {
    sqlite3_stmt *stmt=NULL;
    const char *sql="SELECT 1 FROM coverage WHERE chat_id=? AND direction='before' AND has_more=0 AND (first_seq=?2 OR (first_seq=0 AND anchor=?3) OR (first_seq>0 AND first_seq<?2 AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.chat_id=?1 AND m.seq>=coverage.first_seq AND m.seq<?2 AND NOT EXISTS (SELECT 1 FROM local_removed r WHERE r.chat_id=?1 AND r.seq=m.seq)) AND EXISTS(SELECT 1 FROM local_removed r WHERE r.chat_id=?1 AND r.seq=coverage.first_seq) AND last_seq>=?2)) LIMIT 1";
    int rc=sqlite3_prepare_v2(db,sql,-1,&stmt,NULL);
    if(rc==SQLITE_OK) {
        sqlite3_bind_int64(stmt,1,chat);
        sqlite3_bind_int64(stmt,2,seq);
        sqlite3_bind_int64(stmt,3,seq);
        rc=sqlite3_step(stmt);
    }
    if(stmt) sqlite3_finalize(stmt);
    if(rc!=SQLITE_ROW && rc!=SQLITE_DONE && error) *error=OCT(@"读取历史起点失败",@"Cannot read start of history");
    return rc==SQLITE_ROW;
}

// Traverse only overlapping server-proven intervals. An after page covers
// from its anchor through its last message; a before page covers up to its anchor.
static int readDescendingPage(sqlite3_stmt *stmt,NSMutableArray *rows) {
    int rc;
    NSAutoreleasePool *batch=[[NSAutoreleasePool alloc] init];
    while((rc=sqlite3_step(stmt))==SQLITE_ROW) {
        NSData *data=[NSData dataWithBytes:sqlite3_column_blob(stmt,0) length:sqlite3_column_bytes(stmt,0)];
        id row=[NSPropertyListSerialization propertyListFromData:data mutabilityOption:NSPropertyListImmutable format:NULL errorDescription:NULL];
        if(![row isKindOfClass:[NSDictionary class]]) { rc=SQLITE_CORRUPT; break; }
        [rows addObject:row];
        if(([rows count]%16)==0){ [batch drain]; batch=[[NSAutoreleasePool alloc] init]; }
    }
    [batch drain];
    NSUInteger n=[rows count];
    for(NSUInteger i=0;i<n/2;i++) [rows exchangeObjectAtIndex:i withObjectAtIndex:n-1-i];
    return rc;
}
// SDK 2 has no sqlite3_open_v2. Restrict recovery to this SELECT-only
// transaction on an existing, regular v2 database. Reject a partial v3
// tombstone table rather than showing records whose visibility is uncertain.
+ (NSArray *)recoverVersionTwo:(NSString *)path chat:(long long)chat before:(long long)anchor limit:(int)limit {
    struct stat info;
    if(chat<=0 || ![path length] || lstat([path fileSystemRepresentation],&info) || !S_ISREG(info.st_mode))return nil;
    sqlite3 *source=NULL;
    sqlite3_stmt *q=NULL;
    NSMutableArray *page=nil;
    if(sqlite3_open([path fileSystemRepresentation],&source)!=SQLITE_OK)goto done;
    if(sqlite3_exec(source,"BEGIN",NULL,NULL,NULL)!=SQLITE_OK)goto done;
    if(sqlite3_prepare_v2(source,"PRAGMA user_version",-1,&q,NULL)!=SQLITE_OK ||
       sqlite3_step(q)!=SQLITE_ROW || sqlite3_column_int(q,0)!=2)goto done;
    sqlite3_finalize(q);q=NULL;
    if(!noRemovalTable(source))goto done;
    if(sqlite3_prepare_v2(source,"SELECT payload FROM messages WHERE chat_id=? AND seq<=? ORDER BY seq DESC LIMIT ?",-1,&q,NULL)!=SQLITE_OK)goto done;
    sqlite3_bind_int64(q,1,chat);sqlite3_bind_int64(q,2,anchor>0?anchor-1:LLONG_MAX);
    sqlite3_bind_int(q,3,MAX(1,MIN(limit,512)));
    page=[NSMutableArray array];
    if(readDescendingPage(q,page)!=SQLITE_DONE)page=nil;
done:
    if(q)sqlite3_finalize(q);
    if(source){sqlite3_exec(source,"ROLLBACK",NULL,NULL,NULL);sqlite3_close(source);}
    return page;
}
- (NSArray *)coveredMessagesBefore:(long long)anchor chat:(long long)chat limit:(int)limit error:(NSString **)error {
    sqlite3_stmt *stmt=NULL;
    long long upper=anchor;
    if(!upper) {
        if(sqlite3_prepare_v2(db,"SELECT max(seq) FROM messages WHERE chat_id=?",-1,&stmt,NULL)!=SQLITE_OK) goto fail;
        sqlite3_bind_int64(stmt,1,chat);
        if(sqlite3_step(stmt)!=SQLITE_ROW) goto fail;
        upper=sqlite3_column_int64(stmt,0);
        sqlite3_finalize(stmt); stmt=NULL;
    }
    if(!upper) return [NSArray array];
    long long lower=upper;
    const char *sql="SELECT min(CASE WHEN direction='after' THEN anchor ELSE first_seq END) FROM coverage WHERE chat_id=? AND first_seq>0 AND (CASE WHEN direction='after' THEN anchor ELSE first_seq END)<? AND (CASE WHEN direction='before' AND anchor>0 THEN anchor ELSE last_seq END)>=?";
    if(sqlite3_prepare_v2(db,sql,-1,&stmt,NULL)!=SQLITE_OK) goto fail;
    for(int i=0;i<limit;i++) {
        sqlite3_reset(stmt);
        sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_int64(stmt,2,lower); sqlite3_bind_int64(stmt,3,lower);
        if(sqlite3_step(stmt)!=SQLITE_ROW) goto fail;
        if(sqlite3_column_type(stmt,0)==SQLITE_NULL) break;
        lower=sqlite3_column_int64(stmt,0);
    }
    sqlite3_finalize(stmt); stmt=NULL;
    if(anchor && lower==upper) return nil;
    if(sqlite3_prepare_v2(db,"SELECT payload FROM messages WHERE chat_id=? AND seq>=? AND seq<=? AND NOT EXISTS(SELECT 1 FROM local_removed r WHERE r.chat_id=messages.chat_id AND r.seq=messages.seq) ORDER BY seq DESC LIMIT ?",-1,&stmt,NULL)!=SQLITE_OK) goto fail;
    sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_int64(stmt,2,lower); sqlite3_bind_int64(stmt,3,anchor?upper-1:upper); sqlite3_bind_int(stmt,4,limit);
    NSMutableArray *rows=[NSMutableArray array];
    int rc;
    rc=readDescendingPage(stmt,rows);
    if(rc!=SQLITE_DONE) goto fail;
    sqlite3_finalize(stmt);
    return rows;
fail:
    if(stmt) sqlite3_finalize(stmt);
    if(error) *error=OCT(@"读取确认历史范围失败",@"Cannot read confirmed history range");
    return nil;
}

- (NSArray *)messagesBefore:(long long)anchor chat:(long long)chat limit:(int)limit error:(NSString **)error {
    return [self readBefore:anchor chat:chat limit:limit includeRemoved:NO error:error];
}
- (NSArray *)readBefore:(long long)anchor chat:(long long)chat limit:(int)limit includeRemoved:(BOOL)raw error:(NSString **)error {
    sqlite3_stmt *stmt=NULL;
    const char *sql=raw?"SELECT payload FROM messages WHERE chat_id=? AND seq<=? ORDER BY seq DESC LIMIT ?":"SELECT payload FROM messages WHERE chat_id=? AND seq<=? AND NOT EXISTS(SELECT 1 FROM local_removed r WHERE r.chat_id=messages.chat_id AND r.seq=messages.seq) ORDER BY seq DESC LIMIT ?";
    if(sqlite3_prepare_v2(db,sql,-1,&stmt,NULL)!=SQLITE_OK) { if(error) *error=[NSString stringWithUTF8String:sqlite3_errmsg(db)]; return nil; }
    sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_int64(stmt,2,anchor>0?anchor-1:LLONG_MAX); sqlite3_bind_int(stmt,3,MAX(1,MIN(limit,512)));
    NSMutableArray *rows=[NSMutableArray array]; int rc;
    rc=readDescendingPage(stmt,rows);
    sqlite3_finalize(stmt);
    if(rc!=SQLITE_DONE) { if(error) *error=OCT(@"读取本地聊天失败",@"Cannot read local chat"); return nil; }
    return rows;
}
// Highest message sequence that belongs to a server-confirmed coverage interval.
// Messages saved from sends or legacy imports without a coverage row are not trusted
// as a complete on-screen history window.
- (int)missingBefore:(long long)anchor chat:(long long)chat limit:(int)limit {
    if(anchor<=1 || chat<=0 || limit<=0)return limit;
    sqlite3_stmt *q=NULL;
    const char *sql="SELECT max(last_seq) FROM coverage WHERE chat_id=? AND first_seq>0 AND last_seq<?";
    if(sqlite3_prepare_v2(db,sql,-1,&q,NULL)!=SQLITE_OK)return limit;
    sqlite3_bind_int64(q,1,chat);
    sqlite3_bind_int64(q,2,anchor);
    if(sqlite3_step(q)==SQLITE_ROW){
        long long end=sqlite3_column_int64(q,0);
        // A zero-width gap can occur after a timestamp mismatch. The caller
        // already tried local reuse and explicitly needs a server recheck.
        if(end>0 && end<anchor-1)limit=(int)MIN((long long)limit,anchor-end-1);
    }
    sqlite3_finalize(q);
    return limit;
}
- (long long)highestSeqForChat:(long long)chat error:(NSString **)error {
    sqlite3_stmt *stmt=NULL;
    long long seq=-1;
    if(sqlite3_prepare_v2(db,"SELECT max(seq) FROM messages WHERE chat_id=?",-1,&stmt,NULL)==SQLITE_OK){
        sqlite3_bind_int64(stmt,1,chat);
        if(sqlite3_step(stmt)==SQLITE_ROW) seq=sqlite3_column_int64(stmt,0);
    }
    if(seq<0 && error)*error=OCT(@"读取本地聊天失败",@"Cannot read local chat");
    sqlite3_finalize(stmt);
    return seq;
}
- (long long)highestCoveredSeqForChat:(long long)chat error:(NSString **)error {
    sqlite3_stmt *stmt=NULL;
    const char *sql="SELECT max(last_seq) FROM coverage WHERE chat_id=? AND first_seq>0";
    if(sqlite3_prepare_v2(db,sql,-1,&stmt,NULL)!=SQLITE_OK) { if(error) *error=[NSString stringWithUTF8String:sqlite3_errmsg(db)]; return -1; }
    sqlite3_bind_int64(stmt,1,chat);
    int rc=sqlite3_step(stmt);
    long long result=0;
    if(rc==SQLITE_ROW) { if(sqlite3_column_type(stmt,0)!=SQLITE_NULL) result=sqlite3_column_int64(stmt,0); }
    else if(rc!=SQLITE_DONE && error) *error=OCT(@"读取确认消息范围失败",@"Cannot read confirmed range");
    sqlite3_finalize(stmt);
    return (rc==SQLITE_ROW || rc==SQLITE_DONE)?result:-1;
}
- (NSArray *)coveredMessagesThrough:(long long)upper chat:(long long)chat limit:(int)limit error:(NSString **)error {
    if(upper<=0) return [NSArray array];
    long long lower=chainLower(db,chat,upper,error);
    if(lower<0) return nil;
    sqlite3_stmt *stmt=NULL;
    if(sqlite3_prepare_v2(db,"SELECT payload FROM messages WHERE chat_id=? AND seq>=? AND seq<=? AND NOT EXISTS(SELECT 1 FROM local_removed r WHERE r.chat_id=messages.chat_id AND r.seq=messages.seq) ORDER BY seq DESC LIMIT ?",-1,&stmt,NULL)!=SQLITE_OK) { if(error) *error=OCT(@"读取确认历史范围失败",@"Cannot read confirmed history range"); return nil; }
    sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_int64(stmt,2,lower); sqlite3_bind_int64(stmt,3,upper); sqlite3_bind_int(stmt,4,MAX(1,MIN(limit,512)));
    NSMutableArray *rows=[NSMutableArray array];
    int rc;
    rc=readDescendingPage(stmt,rows);
    sqlite3_finalize(stmt);
    if(rc!=SQLITE_DONE) { if(error) *error=OCT(@"读取确认历史范围失败",@"Cannot read confirmed history range"); return nil; }
    return rows;
}
// Return an older local page from the top server-confirmed chain. This lets "load older"
// reuse cached chunks even when the newest latest-page row replaced the older before(0)
// coverage row, while still refusing to bridge a genuine gap.
- (NSDictionary *)confirmedMessagesBefore:(long long)anchor chat:(long long)chat limit:(int)limit error:(NSString **)error {
    if(anchor<=0) return nil;
    sqlite3_stmt *stmt=NULL;
    long long upper=0;
    if(sqlite3_prepare_v2(db,"SELECT max(last_seq) FROM coverage WHERE chat_id=? AND first_seq>0",-1,&stmt,NULL)!=SQLITE_OK) goto fail;
    sqlite3_bind_int64(stmt,1,chat);
    if(sqlite3_step(stmt)!=SQLITE_ROW) goto fail;
    if(sqlite3_column_type(stmt,0)!=SQLITE_NULL) upper=sqlite3_column_int64(stmt,0);
    sqlite3_finalize(stmt); stmt=NULL;
    if(upper<=0 || anchor>upper) return nil;
    long long lower=chainLower(db,chat,upper,error);
    if(lower<0) return nil;
    if(anchor<lower) return nil;
    if(sqlite3_prepare_v2(db,"SELECT payload FROM messages WHERE chat_id=? AND seq>=? AND seq<? AND NOT EXISTS(SELECT 1 FROM local_removed r WHERE r.chat_id=messages.chat_id AND r.seq=messages.seq) ORDER BY seq DESC LIMIT ?",-1,&stmt,NULL)!=SQLITE_OK) goto fail;
    sqlite3_bind_int64(stmt,1,chat); sqlite3_bind_int64(stmt,2,lower); sqlite3_bind_int64(stmt,3,anchor); sqlite3_bind_int(stmt,4,MAX(1,MIN(limit,512)));
    NSMutableArray *rows=[NSMutableArray array];
    int rc;
    rc=readDescendingPage(stmt,rows);
    if(rc!=SQLITE_DONE) goto fail;
    sqlite3_finalize(stmt); stmt=NULL;
    if(![rows count]) return nil;
    long long oldest=numberFromRow([rows objectAtIndex:0]);
    BOOL atStart=[self isHistoryStart:oldest chat:chat error:NULL];
    return [NSDictionary dictionaryWithObjectsAndKeys:rows,@"messages",[NSNumber numberWithBool:!atStart],@"has_more",nil];
fail:
    if(stmt) sqlite3_finalize(stmt);
    if(error) *error=OCT(@"读取本地更早消息失败",@"Cannot read earlier messages");
    return nil;
}

- (void)dealloc { if(db) sqlite3_close(db); [super dealloc]; }
@end
