#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <zlib.h>
#include "runner.h"
#include "lauxlib.h"
#include "lualib.h"
#include <host.h>
static void *bounded(void *data,void *p,size_t old,size_t n) {
    Mini *m=data;
    if(!p) old=0;
    if(!n){free(p);m->used-=old;return NULL;}
    if(n>1024*1024 || m->used-old>1024*1024-n) return NULL;
    void *next=realloc(p,n);
    if(next)m->used=m->used-old+n;
    return next;
}
// VM instruction hooks do not run while the native pattern engine is busy.
// Charge all matchers (including iterators and nested gsub) to the same call.
void ocMiniPatternWork(lua_State *L,size_t work) {
    void *data=NULL;
    if(lua_getallocf(L,&data)!=bounded)return;
    Mini *m=data;
    if(work>m->patternFuel){m->patternFuel=0;luaL_error(L,"pattern work limit");}
    else m->patternFuel-=work;
}
static void resetBudget(Mini *m){m->fuel=350;m->patternFuel=350000;}
static void budget(lua_State *L,lua_Debug *ar) {
    Mini *m;lua_getallocf(L,(void **)&m);
    if(--m->fuel<=0)luaL_error(L,"instruction limit");
}
static int now(lua_State *L){lua_pushinteger(L,time(NULL));return 1;}
static int boot(lua_State *L) {
    luaL_requiref(L,"_G",luaopen_base,1); lua_pop(L,1);
    luaL_requiref(L,"string",luaopen_string,1); lua_pop(L,1);
    luaL_requiref(L,"math",luaopen_math,1); lua_pop(L,1);
    luaL_requiref(L,"table",luaopen_table,1); lua_pop(L,1);
    lua_getglobal(L,"string");
    const char *names[]={"dump","pack","unpack","packsize",NULL};
    for(int i=0;names[i];i++){lua_pushnil(L);lua_setfield(L,-2,names[i]);}
    lua_pop(L,1);
    lua_pushcfunction(L,now);lua_setglobal(L,"now");
    if(luaL_loadbufferx(L,(const char *)hostBundle,sizeof(hostBundle),"host","t"))return lua_error(L);
    lua_call(L,0,0);return 0;
}
static int invoke(lua_State *L) {
    Mini *m;lua_getallocf(L,(void **)&m);
    lua_getglobal(L,m->op);
    if(m->index)lua_pushinteger(L,m->index);
    if(m->a)lua_pushstring(L,m->a);
    if(m->b)lua_pushlstring(L,m->b,m->length?m->length:strlen(m->b));
    if(m->c)lua_pushstring(L,m->c);
    lua_call(L,lua_gettop(L)-1,1); return 1;
}
int miniOpen(Mini *m){
    memset(m,0,sizeof(*m));
    m->L=lua_newstate(bounded,m);
    if(!m->L)return 0;
    resetBudget(m);lua_sethook(m->L,budget,LUA_MASKCOUNT,1000);
    lua_pushcfunction(m->L,boot);return lua_pcall(m->L,0,0,0)==0;
}
int miniCall(Mini *m,const char *op,const char *a,const char *b,const char *c,size_t length,int index){
    if(!m->L)return 0;
    m->op=op;m->a=a;m->b=b;m->c=c;m->length=length;m->index=index;resetBudget(m);
    lua_settop(m->L,0);lua_pushcfunction(m->L,invoke);
    return lua_pcall(m->L,0,1,0)==0;
}
void miniClose(Mini *m){if(m->L) lua_close(m->L); m->L=NULL;}
static unsigned u16(const unsigned char *p){return p[0]|(p[1]<<8);}
static unsigned u32(const unsigned char *p){return u16(p)|(u16(p+2)<<16);}
static int readPackage(const unsigned char *z,size_t len,void *ctx,CIPRead reader,int theme){
    if(!z || len<22 || len>2097152)return 0;
    size_t end=len-22;
    while(u32(z+end)!=0x06054b50){if(!end || len-end>65557)return 0;end--;}
    unsigned count=u16(z+end+10),at=u32(z+end+16),total=0;
    if(count>(theme?64:160) || !count || u32(z+end+4) || u16(z+end+8)!=count || end+22+u16(z+end+20)!=len)return 0;
    for(unsigned i=0;i<count;i++){
        if(at>end || end-at<46 || u32(z+at)!=0x02014b50)return 0;
        const unsigned char *p=z+at;
        unsigned n=u16(p+28),off=u32(p+42),sz=u32(p+24),packed=u32(p+20),method=u16(p+10);
        at+=46+n+u16(p+30)+u16(p+32);
        if(at>end || !n || n>200 || (u16(p+8)&1))return 0;
        char name[201];memcpy(name,p+46,n);name[n]=0;
        if(strlen(name)!=n || name[0]=='/' || strstr(name,"..") || strchr(name,92))return 0;
        if(theme) {
            if(sz>2097152)return 0;
            if(strcmp(name,"theme.json"))continue;
        } else if(strcmp(name,"manifest.json") && !(n>4 && !strcmp(name+n-4,".lua")))continue;
        if(!sz || sz>131072 || (total+=sz)>524288 || off>end || end-off<30 || u32(z+off)!=0x04034b50)return 0;
        if(u16(z+off+26)!=n || off+30+n>end || memcmp(name,z+off+30,n))return 0;
        off+=30+n+u16(z+off+28);
        if(off>end || packed>end-off)return 0;
        unsigned char *out=malloc(sz+1);if(!out)return 0;
        int ok=0;
        if(!method && sz==packed){memcpy(out,z+off,sz);ok=1;}
        else if(method==8){
            z_stream st={0};st.next_in=(Bytef *)(z+off);st.avail_in=packed;st.next_out=out;st.avail_out=sz;
            if(inflateInit2(&st,-MAX_WBITS)==Z_OK){
                ok=inflate(&st,Z_FINISH)==Z_STREAM_END && st.total_out==sz;
                inflateEnd(&st);
            }
        }
        out[sz]=0;
        ok=ok && crc32(0,out,sz)==u32(p+16) && !memchr(out,0,sz) && reader(ctx,name,out,sz);
        free(out);if(!ok)return 0;
    }
    return 1;
}

int readCIP(const unsigned char *z,size_t len,void *ctx,CIPRead reader){return readPackage(z,len,ctx,reader,0);}
int readThemeJSON(const unsigned char *z,size_t len,void *ctx,CIPRead reader){return readPackage(z,len,ctx,reader,1);}
