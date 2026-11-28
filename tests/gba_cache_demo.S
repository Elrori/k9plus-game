/* Original 32 MiB cache diagnostic. Executes the test from IWRAM so ROM
 * instruction fetches cannot mask data-line eviction or high address errors.
 * Every ROM sector except the first 4 KiB is visited in a permuted order. */
.syntax unified
.cpu arm7tdmi
.arm
.section .text,"ax"
.global _start
_start:
 b start
 .space 188
start:
 msr cpsr_c, #0x1f
 ldr sp, =0x03007f00
 adr r0, test_start
 ldr r1, =0x03000000
 adr r2, test_end
 sub r2, r2, r0
copy_test:
 ldr r3, [r0], #4
 str r3, [r1], #4
 subs r2, r2, #4
 bne copy_test
 ldr pc, =0x03000000
 .ltorg
 .align 2
test_start:
 ldr r0, =0x04000000
 ldr r1, =0x0403
 strh r1, [r0]
 ldr r12, =0x02000000
 ldr r0, =0x4750394b /* K9PG mailbox */
 str r0, [r12]
 mov r0, #0
 str r0, [r12, #4] /* successful word comparisons */
 str r0, [r12, #8] /* error flag */
 str r0, [r12, #12] /* completion flag */
 ldr r3, =0x2108
 bl fill
 mov r4, #0
 mov r5, #8
 ldr r6, =0x5aa5c33c
 mov r7, #0
 ldr r8, =0x08000000
 ldr r11, =0xffff
sector:
 cmp r5, #8
 blo next_sector
 mov r9, r5, lsl #9
 bl check_word
 add r9, r9, #256
 bl check_word
 add r9, r9, #252
 bl check_word
next_sector:
 add r5, r5, #8192
 sub r5, r5, #1
 and r5, r5, r11 /* odd stride 8191 visits all 65536 sectors */
 add r4, r4, #1
 cmp r4, #65536
 blo sector
 str r7, [r12, #4]
 mov r0, #1
 str r0, [r12, #12]
 ldr r3, =0x03e0
 bl fill
passed:
 b passed
check_word:
 ldr r0, [r8, r9]
 eor r1, r9, r6
 cmp r0, r1
 bne failed
 add r7, r7, #1
 bx lr
failed:
 str r7, [r12, #4]
 mov r2, #1
 str r2, [r12, #8]
 str r9, [r12, #16]
 str r1, [r12, #20]
 str r0, [r12, #24]
 ldr r3, =0x001f
 bl fill
failed_spin:
 b failed_spin
fill:
 ldr r0, =0x06000000
 ldr r1, =38400
fill_pixel:
 strh r3, [r0], #2
 subs r1, r1, #1
 bne fill_pixel
 bx lr
 .ltorg
 .align 2
test_end:
