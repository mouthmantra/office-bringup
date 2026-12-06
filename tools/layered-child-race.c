/*
 * layered-child-race.exe: a layered child window owned by a second thread, whose top-level
 * window is destroyed while that thread is still busy with the child. Office does this with
 * its composition thread's Wine.UI.Composition.Layer windows whenever a dialog closes.
 *
 * winex11 puts a layered child's X window inside its top-level's X window, and the X server
 * destroys both together. The child's thread then destroys the child's X window again: without
 * the fix, the process exits with "X Error of failed request: BadWindow ... X_DestroyWindow".
 *
 *   x86_64-w64-mingw32-gcc -O2 -Wall -o layered-child-race.exe tools/layered-child-race.c -luser32 -lgdi32
 *   wine layered-child-race.exe [ROUNDS]
 *
 * Prints "survived N rounds" when the process lives through all rounds.
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static HWND top;
static HANDLE child_ready;

static LRESULT CALLBACK child_proc( HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam )
{
    /* keep the child's thread busy while the top-level window, and its X window, go away */
    if (msg == WM_NCDESTROY) Sleep( 500 );
    return DefWindowProcW( hwnd, msg, wparam, lparam );
}

static void pump( DWORD ms )
{
    DWORD end = GetTickCount() + ms;
    MSG msg;

    do
    {
        MsgWaitForMultipleObjects( 0, NULL, FALSE, 20, QS_ALLINPUT );
        while (PeekMessageW( &msg, 0, 0, 0, PM_REMOVE )) DispatchMessageW( &msg );
    } while ((LONG)(end - GetTickCount()) > 0);
}

static DWORD WINAPI child_thread( void *arg )
{
    BITMAPINFO info = {{sizeof(info.bmiHeader), 200, -100, 1, 32, BI_RGB}};
    BLENDFUNCTION blend = {AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
    POINT origin = {0, 0};
    SIZE size = {200, 100};
    HDC dc = CreateCompatibleDC( 0 );
    HBITMAP bitmap;
    void *bits;
    HWND child;
    BOOL ret;

    child = CreateWindowExW( WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE, L"race_child", L"",
                             WS_CHILD | WS_VISIBLE, 10, 10, 200, 100, top, 0, 0, NULL );
    bitmap = CreateDIBSection( dc, &info, DIB_RGB_COLORS, &bits, NULL, 0 );
    memset( bits, 0x80, 200 * 100 * 4 );
    SelectObject( dc, bitmap );
    ret = UpdateLayeredWindow( child, 0, NULL, &size, dc, &origin, 0, &blend, ULW_ALPHA );
    printf( "  child %p on thread %04lx, UpdateLayeredWindow %d\n", (void *)child, GetCurrentThreadId(), ret );
    fflush( stdout );
    SetEvent( child_ready );

    while (IsWindow( child )) pump( 50 );
    DeleteDC( dc );
    DeleteObject( bitmap );
    return 0;
}

int main( int argc, char **argv )
{
    WNDCLASSW cls = {0};
    int rounds = argc > 1 ? atoi( argv[1] ) : 3, i;

    cls.lpfnWndProc = DefWindowProcW;
    cls.lpszClassName = L"race_top";
    cls.hbrBackground = GetStockObject( WHITE_BRUSH );
    RegisterClassW( &cls );
    cls.lpfnWndProc = child_proc;
    cls.lpszClassName = L"race_child";
    cls.hbrBackground = 0;
    RegisterClassW( &cls );
    child_ready = CreateEventW( NULL, FALSE, FALSE, NULL );

    for (i = 1; i <= rounds; i++)
    {
        HANDLE thread;

        top = CreateWindowExW( 0, L"race_top", L"layered child race", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                               100, 100, 400, 300, 0, 0, 0, NULL );
        thread = CreateThread( NULL, 0, child_thread, NULL, 0, NULL );
        while (MsgWaitForMultipleObjects( 1, &child_ready, FALSE, INFINITE, QS_ALLINPUT ) != WAIT_OBJECT_0)
            pump( 0 );
        pump( 1000 );
        printf( "round %d: destroying top-level %p\n", i, (void *)top );
        fflush( stdout );
        DestroyWindow( top );
        while (MsgWaitForMultipleObjects( 1, &thread, FALSE, 5000, QS_ALLINPUT ) == WAIT_OBJECT_0 + 1)
            pump( 0 );
        CloseHandle( thread );
    }
    printf( "survived %d rounds\n", rounds );
    return 0;
}
