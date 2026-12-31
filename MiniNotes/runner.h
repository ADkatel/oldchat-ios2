#ifndef OC_RUNNER_H
#define OC_RUNNER_H
#include "lua.h"
typedef struct {
    lua_State *L;
    size_t used;
    int fuel;
    size_t patternFuel;
    const char *op,*a,*b,*c;
    size_t length;
    int index;
} Mini;
int miniOpen(Mini *m);
int miniCall(Mini *m,const char *op,const char *a,const char *b,const char *c,size_t length,int index);
void miniClose(Mini *m);
typedef int (*CIPRead)(void *,const char *,const unsigned char *,size_t);
int readThemeJSON(const unsigned char *zip,size_t size,void *ctx,CIPRead reader);
int readCIP(const unsigned char *zip,size_t size,void *ctx,CIPRead reader);
#endif
