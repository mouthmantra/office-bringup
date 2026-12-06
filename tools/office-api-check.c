/* office-api-check.c: check the Win32 APIs added to Wine for Microsoft 365.
 *
 * Office delay-loads these, so a missing export kills it with 0xC06D007F.
 * Looking them up with GetProcAddress proves they are exported the same way
 * the delay-load helper would find them, then each is exercised.
 *
 * Build: x86_64-w64-mingw32-gcc -O2 -o office-api-check.exe office-api-check.c
 * Run:   wine office-api-check.exe
 */
#include <stdio.h>
#include <windows.h>

#ifndef TPM_WORKAREA
#define TPM_WORKAREA 0x10000
#endif

typedef BOOL (WINAPI *calc_popup_fn)(const POINT *, const SIZE *, UINT, RECT *, RECT *);
typedef HRESULT (WINAPI *reg_filter_fn)(IUnknown *);
typedef BOOL (WINAPI *set_short_fn)(HANDLE, LPCWSTR);
typedef LONG (WINAPI *find_pkgs_fn)(const WCHAR *, UINT32, UINT32 *, WCHAR **, UINT32 *, WCHAR *, UINT32 *);

static int failures;

static void expect_error(const char *what, BOOL ret, BOOL want_ret, DWORD err, DWORD want_err)
{
    BOOL ok = ret == want_ret && err == want_err;
    if (!ok) failures++;
    printf("%s %-34s ret %d, error %lu (expected %d, %lu)\n", ok ? "ok  " : "FAIL", what, ret, err,
           want_ret, want_err);
}

static void expect_rect(const char *what, BOOL ret, const RECT *got, LONG l, LONG t, LONG r, LONG b)
{
    BOOL ok = ret && got->left == l && got->top == t && got->right == r && got->bottom == b;
    if (!ok) failures++;
    printf("%s %-34s got %s(%ld,%ld)-(%ld,%ld), expected (%ld,%ld)-(%ld,%ld)\n", ok ? "ok  " : "FAIL",
           what, ret ? "" : "FALSE ", got->left, got->top, got->right, got->bottom, l, t, r, b);
}

static void check_popup(calc_popup_fn calc)
{
    MONITORINFO mi = { sizeof(mi) };
    POINT a;
    SIZE sz = { 100, 50 };
    RECT out, ex, m;
    BOOL ret;

    GetMonitorInfoW(MonitorFromPoint((POINT){ 0, 0 }, MONITOR_DEFAULTTOPRIMARY), &mi);
    m = mi.rcMonitor;
    a.x = (m.left + m.right) / 2;
    a.y = (m.top + m.bottom) / 2;
    printf("monitor (%ld,%ld)-(%ld,%ld), anchor (%ld,%ld), popup 100x50\n",
           m.left, m.top, m.right, m.bottom, a.x, a.y);

    ret = calc(&a, &sz, 0, NULL, &out);
    expect_rect("left/top aligned", ret, &out, a.x, a.y, a.x + 100, a.y + 50);

    ret = calc(&a, &sz, TPM_RIGHTALIGN | TPM_BOTTOMALIGN, NULL, &out);
    expect_rect("right/bottom aligned", ret, &out, a.x - 100, a.y - 50, a.x, a.y);

    ret = calc(&a, &sz, TPM_CENTERALIGN | TPM_VCENTERALIGN, NULL, &out);
    expect_rect("centered", ret, &out, a.x - 50, a.y - 25, a.x + 50, a.y + 25);

    {
        POINT edge = { m.right - 10, a.y };
        ret = calc(&edge, &sz, 0, NULL, &out);
        expect_rect("flips at right edge", ret, &out, edge.x - 100, a.y, edge.x, a.y + 50);
    }
    {
        POINT corner = { m.left + 5, m.top + 5 };
        ret = calc(&corner, &sz, TPM_RIGHTALIGN | TPM_BOTTOMALIGN, NULL, &out);
        expect_rect("flips at top-left corner", ret, &out, corner.x, corner.y, corner.x + 100, corner.y + 50);
    }

    /* A button around the anchor: the popup must not cover it. */
    SetRect(&ex, a.x - 10, a.y - 10, a.x + 10, a.y + 10);
    ret = calc(&a, &sz, TPM_VERTICAL, &ex, &out);
    expect_rect("exclude, vertical: below", ret, &out, a.x, ex.bottom, a.x + 100, ex.bottom + 50);

    ret = calc(&a, &sz, 0, &ex, &out);
    expect_rect("exclude, horizontal: right", ret, &out, ex.right, a.y, ex.right + 100, a.y + 50);

    ret = calc(&a, &sz, TPM_VERTICAL | TPM_BOTTOMALIGN, &ex, &out);
    expect_rect("exclude, vertical, bottom: above", ret, &out, a.x, ex.top - 50, a.x + 100, ex.top);

    SetLastError(0xdeadbeef);
    ret = calc(NULL, &sz, 0, NULL, &out);
    if (ret || GetLastError() != ERROR_INVALID_PARAMETER) failures++;
    printf("%s %-34s ret %d, error %lu\n", !ret && GetLastError() == ERROR_INVALID_PARAMETER ? "ok  " : "FAIL",
           "NULL anchor rejected", ret, GetLastError());
}

/* Minimal IUnknown to hand to CoRegisterActivationFilter. */
static HRESULT WINAPI unk_qi(IUnknown *iface, REFIID riid, void **out) { *out = iface; return S_OK; }
static ULONG WINAPI unk_addref(IUnknown *iface) { return 2; }
static ULONG WINAPI unk_release(IUnknown *iface) { return 1; }
static IUnknownVtbl unk_vtbl = { unk_qi, unk_addref, unk_release };
static IUnknown unk = { &unk_vtbl };

static void check_filter(reg_filter_fn reg)
{
    HRESULT hr = reg(NULL);
    if (hr != E_INVALIDARG) failures++;
    printf("%s %-34s hr %#lx\n", hr == E_INVALIDARG ? "ok  " : "FAIL", "NULL filter rejected", hr);
    hr = reg(&unk);
    if (hr != S_OK) failures++;
    printf("%s %-34s hr %#lx\n", hr == S_OK ? "ok  " : "FAIL", "filter accepted", hr);
}

/* Wine can't store 8.3 names, so it must answer like a Windows volume with
 * short names disabled, which Office already copes with. */
static void check_short_name(set_short_fn set_short)
{
    WCHAR dir[MAX_PATH], path[MAX_PATH];
    HANDLE file;
    BOOL ret;

    GetTempPathW(MAX_PATH, dir);
    GetTempFileNameW(dir, L"sfn", 0, path);
    file = CreateFileW(path, GENERIC_WRITE | DELETE, 0, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);

    SetLastError(0xdeadbeef);
    ret = set_short(file, L"SHORT~1.TXT");
    expect_error("short name: volume has none", ret, FALSE, GetLastError(), ERROR_SHORT_NAMES_NOT_ENABLED_ON_VOLUME);

    SetLastError(0xdeadbeef);
    ret = set_short(file, NULL);
    expect_error("short name: NULL name", ret, FALSE, GetLastError(), ERROR_INVALID_PARAMETER);

    SetLastError(0xdeadbeef);
    ret = set_short((HANDLE)(ULONG_PTR)0xdeadbee0, L"X.TXT");
    expect_error("short name: bad handle", ret, FALSE, GetLastError(), ERROR_INVALID_HANDLE);

    CloseHandle(file);
    DeleteFileW(path);
}

static void check_packages(find_pkgs_fn find)
{
    UINT32 count = 0, len = 0;
    LONG ret;

    /* PACKAGE_FILTER_HEAD | PACKAGE_FILTER_DIRECT, as Office passes them. */
    ret = find(L"Nonexistent.Package_8wekyb3d8bbwe", 0x30, &count, NULL, &len, NULL, NULL);
    expect_error("packages: unknown family", ret, ERROR_SUCCESS, count + len, 0);

    count = len = 0;
    ret = find(L"NoPublisherId", 0x30, &count, NULL, &len, NULL, NULL);
    expect_error("packages: malformed family", ret, ERROR_INVALID_PARAMETER, 0, 0);
}

int main(void)
{
    struct { const char *dll, *name; void **fn; } apis[4];
    calc_popup_fn calc = NULL;
    reg_filter_fn reg = NULL;
    set_short_fn set_short = NULL;
    find_pkgs_fn find = NULL;
    int i;

    apis[0].dll = "user32.dll";   apis[0].name = "CalculatePopupWindowPosition"; apis[0].fn = (void **)&calc;
    apis[1].dll = "ole32.dll";    apis[1].name = "CoRegisterActivationFilter";   apis[1].fn = (void **)&reg;
    apis[2].dll = "kernel32.dll"; apis[2].name = "SetFileShortNameW";            apis[2].fn = (void **)&set_short;
    apis[3].dll = "kernel32.dll"; apis[3].name = "FindPackagesByPackageFamily";  apis[3].fn = (void **)&find;
    for (i = 0; i < 4; i++)
    {
        *apis[i].fn = (void *)GetProcAddress(LoadLibraryA(apis[i].dll), apis[i].name);
        printf("%s %s!%s exported\n", *apis[i].fn ? "ok  " : "FAIL", apis[i].dll, apis[i].name);
        if (!*apis[i].fn) failures++;
    }
    if (calc) check_popup(calc);
    if (reg) check_filter(reg);
    if (set_short) check_short_name(set_short);
    if (find) check_packages(find);

    printf(failures ? "%d check(s) failed\n" : "all checks passed\n", failures);
    return failures ? 1 : 0;
}
