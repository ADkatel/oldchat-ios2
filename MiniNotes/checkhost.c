#include <stdio.h>
#include <string.h>
#include <assert.h>
#include "runner.h"
static int add(void *ctx,const char *name,const unsigned char *src,size_t size){
    if(!strcmp(name,"manifest.json"))return 1;
    char buf[202]; strcpy(buf,name);buf[strlen(buf)-4]=0;
    return miniCall(ctx,"install",buf,(const char *)src,NULL,size,0);
}
static void start(Mini *m) {
    if(!miniCall(m,"start","main",NULL,NULL,0,0)){puts(lua_tostring(m->L,-1));assert(0);}
    lua_rawgeti(m->L,1,1);puts(lua_tostring(m->L,-1));
}
int main(int argc,char **argv) {
    Mini m;assert(miniOpen(&m)); unsigned char data[20000];
    FILE *f=fopen(argv[1],"rb");assert(f);size_t n=fread(data,1,sizeof(data),f);fclose(f);
    assert(readCIP(data,n,&m,add));assert(!readCIP(data,n-9,&m,add));
    start(&m);printf("heap=%lu\n",(unsigned long)m.used);
    miniClose(&m);
    assert(miniOpen(&m));
    const char *src="assert(not io and not load and not debug and not os.execute); return ui.page{title='simple',body=ui.column{children={ui.button{text='press',on_click=function() storage.set('n',1) end}}}}";
    assert(add(&m,"main.lua",(const unsigned char *)src,strlen(src)));start(&m);
    assert(miniCall(&m,"event","",NULL,NULL,0,1));lua_rawgeti(m.L,1,3);assert(lua_rawlen(m.L,-1)==1);
    miniClose(&m);assert(miniOpen(&m));assert(miniCall(&m,"install","main","while true do end",NULL,0,0));
    assert(!miniCall(&m,"start","main",NULL,NULL,0,0));miniClose(&m);
#ifdef OC_TARGET
    const char *cases[]={
        "return string.match(string.rep('a',2048),'a*a*a*a*b')",
        "return string.find(string.rep('a',8192),string.rep('a',256)..'b',1,true)",
        "return string.gsub(string.rep('a',8192),'a*b','')",
        "return string.gmatch(string.rep('a',8192),'a*b')()"
    };
    for(unsigned i=0;i<sizeof(cases)/sizeof(cases[0]);i++){
        assert(miniOpen(&m));
        assert(miniCall(&m,"install","main",cases[i],NULL,0,0));
        assert(!miniCall(&m,"start","main",NULL,NULL,0,0));
        assert(lua_tostring(m.L,-1) && strstr(lua_tostring(m.L,-1),"pattern work limit"));
        assert(miniCall(&m,"install","good","assert(string.match('abc123','%d+')=='123'); return ui.page{title='ok'}",NULL,0,0));
        assert(miniCall(&m,"start","good",NULL,NULL,0,0));
        miniClose(&m);
    }
    puts("PASS bounded Lua match, plain find, gsub, gmatch and per-call recovery");
#endif
    puts("CIP OK");return 0;
}
