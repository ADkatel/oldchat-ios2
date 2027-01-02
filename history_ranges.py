"""Host regression check. Run with python3 history_ranges.py from the source directory."""
from pathlib import Path
import os, tempfile, subprocess
src = Path("HistoryStore.m").read_text()
chain = src[src.index("static long long chainLower"):src.index("static long long numberFromRow")]
c = r"""
#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <assert.h>
#include <time.h>
#include "SyncPolicy.h"
#define NSString char
#define OCT(a,b) "range failure"
""" + chain + r"""
static sqlite3 *db;
static void run(const char *sql){assert(sqlite3_exec(db,sql,NULL,NULL,NULL)==SQLITE_OK);}
static void page(int chat,int after,int anchor,int first,int last){
    char buf[160];
    snprintf(buf,sizeof(buf),"INSERT INTO coverage(chat_id,direction,anchor,first_seq,last_seq) VALUES(%d,'%s',%d,%d,%d)",chat,after?"after":"before",anchor,first,last);
    run(buf);
}
static long long reference(int top){
    sqlite3_stmt *s=NULL;
    assert(sqlite3_prepare_v2(db,"SELECT min(CASE WHEN direction='after' THEN anchor ELSE first_seq END) FROM coverage WHERE chat_id=? AND first_seq>0 AND (CASE WHEN direction='after' THEN anchor ELSE first_seq END)<? AND ((direction='before' AND anchor>0 AND last_seq>=?) OR (direction='after' AND last_seq>=?) OR (direction='before' AND anchor=0 AND last_seq>=?))",-1,&s,NULL)==SQLITE_OK);
    for(;;){
        sqlite3_reset(s);
        sqlite3_bind_int(s,1,1);sqlite3_bind_int(s,2,top);sqlite3_bind_int(s,3,top-1);
        sqlite3_bind_int(s,4,top-1);sqlite3_bind_int(s,5,top-1);
        assert(sqlite3_step(s)==SQLITE_ROW);
        if(sqlite3_column_type(s,0)==SQLITE_NULL)break;
        top=sqlite3_column_int(s,0);
    }
    sqlite3_finalize(s);
    return top;
}
int main(void){
    assert(!ocOpenNeedsHistory(80,80,0) && !ocOpenNeedsHistory(-1,80,0));
    assert(ocOpenNeedsHistory(-1,0,0) && !ocOpenNeedsHistory(0,0,0));
    assert(ocOpenNeedsHistory(90,80,0) && !ocFetchTail(90,80,0,100));
    assert(ocOpenNeedsHistory(80,80,1) && !ocFetchTail(180,80,0,100));
    assert(ocFetchTail(181,80,0,100));
    assert(sqlite3_open(":memory:",&db)==SQLITE_OK);
    run("CREATE TABLE coverage(id INTEGER PRIMARY KEY,chat_id INTEGER,direction TEXT,anchor INTEGER,first_seq INTEGER,last_seq INTEGER,has_more INTEGER DEFAULT 1); CREATE INDEX coverage_page_range ON coverage(chat_id,direction,anchor,first_seq,last_seq)");
    page(1,0,0,1,20);page(1,0,0,41,60);page(2,0,41,21,40);
    assert(chainLower(db,1,60,NULL)==41);
    page(1,0,41,21,37);
    assert(chainLower(db,1,60,NULL)==41);
    page(1,0,41,21,40);
    assert(chainLower(db,1,60,NULL)==1);
    page(1,0,0,59,60);
    run("UPDATE coverage SET has_more=0 WHERE first_seq=59");
    assert(chainLower(db,1,60,NULL)==59);
    srand(2026);
    for(int i=0;i<500;i++){
        run("DELETE FROM coverage");
        for(int k=0;k<32;k++){
            int first=1+rand()%160,last=first+rand()%12,after=rand()%2;
            page(1,after,after?first-1:rand()%2?last+1+rand()%4:0,first,last);
        }
        int top=1+rand()%170;
        assert(chainLower(db,1,top,NULL)==reference(top));
    }
    run("DELETE FROM coverage");
    for(int i=1;i<=1000;i++)page(1,1,i,i+1,i+1);
    clock_t a=clock();assert(reference(1001)==1);
    clock_t b=clock();for(int i=0;i<100;i++)assert(chainLower(db,1,1001,NULL)==1);
    clock_t end=clock();
    printf("PASS policy, gap, 500 randomized cases. 1000 intervals CPU ms: old %.3f new %.3f\n",(b-a)*1000./CLOCKS_PER_SEC,(end-b)*10./CLOCKS_PER_SEC);
    sqlite3_close(db);
}
"""
with tempfile.TemporaryDirectory() as d:
    p=Path(d)
    (p/"check.c").write_text(c)
    args=[os.getenv("CC","cc"),"-O2","-I.",str(p/"check.c"),os.getenv("SQLITE_LIB","-lsqlite3"),"-o",str(p/"check")]
    subprocess.run(args,check=True)
    subprocess.run([str(p/"check")],check=True)
