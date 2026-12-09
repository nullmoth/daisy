/* Build with llvm-mingw:
   i686-w64-mingw32-clang -O2 -nostdlib -Wl,-e,_mainCRTStartup null_hwnd.c -luser32 -lkernel32 -o null_hwnd.exe
   Convert with DAISY_GUI32=1 and --arch arm64.
   The exit code is zero on success, or the number of the first failing check. */
#include <windows.h>

void mainCRTStartup(void) {
    SetLastError(ERROR_SUCCESS);
    if (GetWindowLongA(NULL, GWL_HINSTANCE) != 0 || GetLastError() != ERROR_INVALID_WINDOW_HANDLE)
        ExitProcess(1);

    SetLastError(ERROR_SUCCESS);
    if (GetWindowLongW(NULL, GWL_HINSTANCE) != 0 || GetLastError() != ERROR_INVALID_WINDOW_HANDLE)
        ExitProcess(2);

    SetLastError(ERROR_SUCCESS);
    if (SetWindowLongA(NULL, GWL_USERDATA, 1) != 0 || GetLastError() != ERROR_INVALID_WINDOW_HANDLE)
        ExitProcess(3);

    SetLastError(ERROR_SUCCESS);
    if (SetWindowLongW(NULL, GWL_USERDATA, 1) != 0 || GetLastError() != ERROR_INVALID_WINDOW_HANDLE)
        ExitProcess(4);

    ExitProcess(0);
}
