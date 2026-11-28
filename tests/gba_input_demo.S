/* Original diagnostic ROM; no commercial BIOS/game assets. ARM7TDMI. */
.syntax unified
.cpu arm7tdmi
.arm
.section .text.start,"ax"
.global _start
_start:
 b start
 .space 188
start:
 msr cpsr_c, #0x1f
 ldr sp, =0x03007f00
 ldr r0, =0x04000000
 ldr r1, =0x0403
 strh r1, [r0]
 ldr r4, =0x06000000
 mov r5, #0
 ldr r6, =38400
clear:
 strh r5, [r4], #2
 subs r6, r6, #1
 bne clear
 mov r8, #100
 mov r9, #70
frame:
 ldr r0, =0x04000006
vblank_end:
 ldrh r1, [r0]
 cmp r1, #160
 bge vblank_end
vblank:
 ldrh r1, [r0]
 cmp r1, #160
 blt vblank
 mov r11, #0
 bl square
 ldr r0, =0x04000130
 ldrh r10, [r0]
 tst r10, #0x10
 addeq r8, r8, #2
 tst r10, #0x20
 subeq r8, r8, #2
 tst r10, #0x40
 subeq r9, r9, #2
 tst r10, #0x80
 addeq r9, r9, #2
 cmp r8, #0
 movlt r8, #0
 cmp r8, #220
 movgt r8, #220
 cmp r9, #12
 movlt r9, #12
 cmp r9, #140
 movgt r9, #140
 ldr r11, =0x03e0
 tst r10, #1
 ldreq r11, =0x001f
 tst r10, #2
 ldreq r11, =0x7c00
 bl square
 /* Ten independent key indicators, active white/inactive gray. */
 mov r5, #0
 ldr r4, =0x06000000
indicator:
 mov r0, #1
 tst r10, r0, lsl r5
 ldr r1, =0x2108
 ldreq r1, =0x7fff
 mov r2, #16
indicator_pixel:
 strh r1, [r4], #2
 subs r2, r2, #1
 bne indicator_pixel
 add r4, r4, #16
 add r5, r5, #1
 cmp r5, #10
 blt indicator
 b frame
square:
 /* 20x20 rectangle at (r8,r9), BGR555 r11. */
 mov r0, #240
 mla r1, r9, r0, r8
 ldr r4, =0x06000000
 add r4, r4, r1, lsl #1
 mov r5, #20
row:
 mov r6, #20
column:
 strh r11, [r4], #2
 subs r6, r6, #1
 bne column
 add r4, r4, #440
 subs r5, r5, #1
 bne row
 bx lr
.ltorg
