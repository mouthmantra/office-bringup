/* window-check.c: list the visible top-level windows of a program and say
 * whether each one still answers messages.
 *
 *   wine window-check.exe WINWORD.EXE
 *
 * Each window gets a WM_NULL with a 5 second limit: a window whose thread is
 * stuck shows as HUNG. This runs as its own Wine process, so it still works
 * while the program it checks is frozen, and it never waits on that program:
 * titles are read with InternalGetWindowText, which sends no message.
 *
 * Output, one line per window: thread id, handle, ok/HUNG, geometry, style,
 * extended style, owner, class, title.
 *
 *   wine window-check.exe WINWORD.EXE --children
 *
 * also lists every child window, indented under its parent. */
#include <windows.h>
#include <tlhelp32.h>
#include <stdio.h>
#include <string.h>

static DWORD pids[64];
static int npids;
static int depth;
static BOOL children;

static void put(const WCHAR *text)
{
    char utf8[512];
    WideCharToMultiByte(CP_UTF8, 0, text, -1, utf8, sizeof(utf8), NULL, NULL);
    fputs(utf8, stdout);
}

static BOOL CALLBACK check(HWND hwnd, LPARAM unused)
{
    WCHAR title[256] = {0}, class[128] = {0};
    DWORD pid, tid = GetWindowThreadProcessId(hwnd, &pid);
    DWORD_PTR result;
    RECT rect;
    BOOL ok;
    int i;

    for (i = 0; i < npids && pids[i] != pid; i++) ;
    if (!depth && (i == npids || !IsWindowVisible(hwnd))) return TRUE;

    InternalGetWindowText(hwnd, title, ARRAYSIZE(title));
    GetClassNameW(hwnd, class, ARRAYSIZE(class));
    GetWindowRect(hwnd, &rect);
    ok = SendMessageTimeoutW(hwnd, WM_NULL, 0, 0, SMTO_ABORTIFHUNG | SMTO_BLOCK, 5000, &result) != 0;

    printf("%*s%04lx %p %-4s %ldx%ld%+ld%+ld style %08lx ex %08lx owner %p ", depth * 2, "", tid, (void *)hwnd,
           ok ? "ok" : "HUNG", rect.right - rect.left, rect.bottom - rect.top, rect.left, rect.top,
           GetWindowLongW(hwnd, GWL_STYLE), GetWindowLongW(hwnd, GWL_EXSTYLE),
           (void *)GetWindow(hwnd, GW_OWNER));
    put(class);
    fputs(" \"", stdout);
    put(title);
    fputs("\"\n", stdout);
    if (children)
    {
        HWND child;
        depth++;
        for (child = GetWindow(hwnd, GW_CHILD); child; child = GetWindow(child, GW_HWNDNEXT))
            check(child, 0);
        depth--;
    }
    return TRUE;
}

int main(int argc, char **argv)
{
    PROCESSENTRY32 entry = { sizeof(entry) };
    HANDLE snap;

    if (argc < 2 || argc > 3 || (argc == 3 && strcmp(argv[2], "--children")))
    {
        fprintf(stderr, "usage: window-check.exe PROGRAM.EXE [--children]\n");
        return 2;
    }
    children = argc == 3;
    snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap != INVALID_HANDLE_VALUE && Process32First(snap, &entry))
    {
        do
            if (!lstrcmpiA(entry.szExeFile, argv[1]) && npids < ARRAYSIZE(pids))
                pids[npids++] = entry.th32ProcessID;
        while (Process32Next(snap, &entry));
    }
    if (!npids)
    {
        printf("no %s process\n", argv[1]);
        return 1;
    }
    EnumWindows(check, 0);
    return 0;
}
