// atomic_shim.c — provide __atomic_is_lock_free for iOS 7
// iOS 7's libSystem doesn't include C11 atomics runtime support.
// Written in Thumb-2 assembly (required on armv7 iOS).

__asm__(".thumb\n"
        ".thumb_func\n"
        ".globl ___atomic_is_lock_free\n"
        "___atomic_is_lock_free:\n"
        "  cmp r0, #1\n"
        "  beq 1f\n"
        "  cmp r0, #2\n"
        "  beq 1f\n"
        "  cmp r0, #4\n"
        "  beq 1f\n"
        "  cmp r0, #8\n"
        "  beq 1f\n"
        "  movs r0, #0\n"
        "  bx lr\n"
        "1:\n"
        "  movs r0, #1\n"
        "  bx lr\n");
