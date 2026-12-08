# An indirect call or jump whose target (r9d) is outside the calling image's own code: a native entry stub or new code
# is taken as it is (this binary is linked above 0xa0000000); anything else is looked up in the other images.
.intel_syntax noprefix
.text
.globl _m32_indirect
_m32_indirect:
    cmp r9d, 0xa0000000
    jb 1f
    jmp r9
1:  push rax
    push rcx
    push rdx
    push rsi
    push rdi
    mov rsi, rsp
    and rsp, -16
    push rsi
    push rsi
    mov edi, r9d
    call _m32_code
    mov r9, rax
    pop rsi
    pop rsi
    mov rsp, rsi
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    jmp r9

# The same call into program code, for a callee that returns a float: its result is left in x87 st0, which a C
# caller declared as returning long double reads directly (nothing between the callee's ret and here touches x87).
.globl _m32_call_game_fp
_m32_call_game_fp:
    jmp _pe2_call_game

# objc_exception_throw called by rewritten code: [esp] is its return address, [esp+4] the exception (a handle). It
# never returns: m32_throw_c jumps into the program's innermost @try (m32_guest_longjmp) or out of this level.
.globl _m32_throw32
_m32_throw32:
    mov edi, dword ptr [esp + 4]
    and rsp, -16
    call _m32_throw_c
    ud2

# void m32_guest_longjmp(uint32_t buf, uint8_t *teb), from native code running on the program's stack: the program's
# _setjmp(buf) returns 1, as runtime/glue.s's _pe2_longjmp32 makes it, with r15 (the thread block) set again. The
# native frames below the program's are dropped.
.globl _m32_guest_longjmp
_m32_guest_longjmp:
    mov r15, rsi
    mov r11d, edi
    mov eax, 1
    mov ebp, dword ptr [r11d]
    mov ebx, dword ptr [r11d + 4]
    mov edi, dword ptr [r11d + 8]
    mov esi, dword ptr [r11d + 12]
    mov r10d, dword ptr [r11d + 16]
    mov r11d, dword ptr [r11d + 20]
    lea esp, [r10d + 4]
    cmp r11d, 0xa0000000
    jae 1f
    call _pe2_fix_r11
1:  jmp r11

# void m32_on_stack(void (*fn)(void *), void *arg, uint64_t sp): fn(arg) with rsp = sp (16-byte aligned), then back
.globl _m32_on_stack
_m32_on_stack:
    push rbp
    mov rbp, rsp
    mov rsp, rdx
    mov rax, rdi
    mov rdi, rsi
    call rax
    mov rsp, rbp
    pop rbp
    ret
