/* game_thread.dll: tells the mod if it is running in the game's main thread, and makes sure
 * that the game closes.
 *
 * UE4SS 3.0.1 runs ExecuteInGameThread() callbacks at the next ProcessEvent call, and
 * Unreal also makes those calls in its worker threads, e.g. for animations. Using game
 * objects there can crash the game.
 *
 * With UE4SS 3.0.1, the game sometimes didn't end after quitting, and the console window
 * stayed open. Windows tells the DLLs about the end of a process in reverse order, so this
 * one is told before UE4SS and the bHaptics library, and ends the process without their
 * cleanup. The game has saved everything by then. If the game doesn't even get that far,
 * a thread ends it 15 seconds after its window is gone.
 *
 * Build in a "x64 Native Tools Command Prompt for VS":
 *   cl /O2 /GS- /LD game_thread.c /link /NODEFAULTLIB /ENTRY:DllMain kernel32.lib user32.lib /OUT:..\lib\game_thread.dll
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <tlhelp32.h>

static DWORD gameThread = 0;

/* The first thread of the process: Unreal uses it as the game thread */
static DWORD OldestThread(void)
{
    DWORD oldest = 0, process = GetCurrentProcessId();
    ULONGLONG oldestTime = ~0ULL;
    THREADENTRY32 entry;
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return 0;
    entry.dwSize = sizeof(entry);
    if (Thread32First(snapshot, &entry)) {
        do {
            HANDLE thread;
            FILETIME created, exited, kernel, user;
            if (entry.th32OwnerProcessID != process) continue;
            thread = OpenThread(THREAD_QUERY_LIMITED_INFORMATION, FALSE, entry.th32ThreadID);
            if (thread == NULL) continue;
            if (GetThreadTimes(thread, &created, &exited, &kernel, &user)) {
                ULONGLONG time = ((ULONGLONG)created.dwHighDateTime << 32) | created.dwLowDateTime;
                if (time < oldestTime) {
                    oldestTime = time;
                    oldest = entry.th32ThreadID;
                }
            }
            CloseHandle(thread);
        } while (Thread32Next(snapshot, &entry));
    }
    CloseHandle(snapshot);
    return oldest;
}

static BOOL CALLBACK FindGameWindow(HWND window, LPARAM found)
{
    char name[32];
    DWORD process = 0;
    GetWindowThreadProcessId(window, &process);
    if (process == GetCurrentProcessId() && GetClassNameA(window, name, sizeof(name)) > 0
        && lstrcmpA(name, "UnrealWindow") == 0) {
        *(BOOL *)found = TRUE;
        return FALSE;
    }
    return TRUE;
}

static DWORD WINAPI WatchGameWindow(LPVOID unused)
{
    int missing = -1;       /* seconds since the window is gone, -1 until there is one */
    (void)unused;
    while (missing < 15) {
        BOOL found = FALSE;
        Sleep(1000);
        EnumWindows(FindGameWindow, (LPARAM)&found);
        if (found) missing = 0;
        else if (missing >= 0) missing++;
    }
    TerminateProcess(GetCurrentProcess(), 0);
    return 0;
}

/* A Lua function that doesn't need the Lua library: the return value is the number of
 * results, which are taken from the top of the stack. So is_game_thread(true) returns
 * true in the game thread, and nothing in any other one. */
__declspec(dllexport) int is_game_thread(void *L)
{
    (void)L;
    if (gameThread == 0) {
        HANDLE thread = CreateThread(NULL, 0, WatchGameWindow, NULL, 0, NULL);
        if (thread != NULL) CloseHandle(thread);
        gameThread = OldestThread();
    }
    return GetCurrentThreadId() == gameThread ? 1 : 0;
}

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved)
{
    (void)instance;
    /* reserved isn't NULL if the whole process ends */
    if (reason == DLL_PROCESS_DETACH && reserved != NULL) TerminateProcess(GetCurrentProcess(), 0);
    return TRUE;
}
