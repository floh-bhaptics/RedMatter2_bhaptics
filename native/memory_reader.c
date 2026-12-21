/* memory_reader.dll: lets the mod read values of the game that Unreal doesn't have a name
 * for, for example the player's health or which rumble effect a controller plays.
 *
 *     local read = require("memory_reader")
 *     local bytes = read(address, size)       -- string, or nil if it can't be read
 *
 * It only reads, never writes. ReadProcessMemory() fails instead of crashing if there is
 * nothing at the address, so an outdated address can't harm the game.
 *
 * Build in a "x64 Native Tools Command Prompt for VS", with Lua 5.4 as in the repo
 * bhaptics_LUA_wrapper (lib\lua54):
 *   cl /O2 /LD /MT /I<lua54>\include memory_reader.c <lua54>\lib\lua54.lib /OUT:..\lib\memory_reader.dll
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include "lua.h"
#include "lauxlib.h"

#define MAX_SIZE 65536

static int Read(lua_State *L)
{
    /* The mod only calls this in the game thread, so one buffer is enough */
    static char buffer[MAX_SIZE];
    int isAddress = 0, isSize = 0;
    lua_Integer address = lua_tointegerx(L, 1, &isAddress);
    lua_Integer size = lua_tointegerx(L, 2, &isSize);
    SIZE_T done = 0;

    if (!isAddress || !isSize || address < 0x10000 || size < 1 || size > MAX_SIZE
        || !ReadProcessMemory(GetCurrentProcess(), (LPCVOID)(ULONG_PTR)address, buffer, (SIZE_T)size, &done)
        || done != (SIZE_T)size) {
        lua_pushnil(L);
        return 1;
    }
    lua_pushlstring(L, buffer, (size_t)size);
    return 1;
}

__declspec(dllexport) int luaopen_memory_reader(lua_State *L)
{
    lua_pushcfunction(L, Read);
    return 1;
}
