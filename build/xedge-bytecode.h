
/* Appended to XedgeZip.c only for stripped Lua bytecode. */
#include <lua.h>
#include <float.h>
#if LUA_VERSION_NUM != 505 || BA_BYTE_ORDER != BA_BYTE_ORDER_LITTLE_ENDIAN || \
    LUA_FLOAT_TYPE != LUA_FLOAT_DOUBLE || DBL_MANT_DIG != 53 || DBL_MAX_EXP != 1024
#error Incompatible Xedge bytecode target. Rebuild the resources using Lua source.
#endif
typedef char XedgeBytecodeSizes[(sizeof(int)==4 && sizeof(lua_Integer)==8 &&
                                sizeof(lua_Number)==8) ? 1 : -1];
