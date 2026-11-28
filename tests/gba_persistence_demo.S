/* Original battery-save / CPU throughput diagnostic; no third-party assets.
 * SRAM bytes: magic K9SV, reset count, A press count, reserved, ROM loop
 * iterations per video frame (not the PPU frame rate), frame counter.
 */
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
 ldr r10, =0x0e000000
 ldrb r0, [r10]
 cmp r0, #'K'
 bne initialize
 ldrb r0, [r10, #1]
 cmp r0, #'9'
 bne initialize
 ldrb r0, [r10, #2]
 cmp r0, #'S'
 bne initialize
 ldrb r0, [r10, #3]
 cmp r0, #'V'
 beq restored
initialize:
 mov r0, #'K'
 strb r0, [r10]
 mov r0, #'9'
 strb r0, [r10, #1]
 mov r0, #'S'
 strb r0, [r10, #2]
 mov r0, #'V'
 strb r0, [r10, #3]
 mov r0, #0
 strb r0, [r10, #4]
 strb r0, [r10, #5]
restored:
 ldrb r0, [r10, #4]
 add r0, r0, #1
 strb r0, [r10, #4]
 ldr r8, =0x04000000
 ldr r0, =0x0403
 strh r0, [r8]
 ldr r0, =0x06000000
 ldr r1, =38400
 ldr r2, =0x03e0
fill:
 strh r2, [r0], #2
 subs r1, r1, #1
 bne fill
 mov r4, #0
 mov r5, #0
 mov r6, #1
 mov r7, #0
frame:
 ldrh r0, [r8, #6]
 cmp r0, #160
 bge frame
 mov r4, #0
measure:
 add r4, r4, #1
 ldrh r0, [r8, #6]
 cmp r0, #160
 blt measure
 /* Each frame publishes a bytewise mailbox; an ESC snapshot freezes it. */
 strb r4, [r10, #8]
 mov r0, r4, lsr #8
 strb r0, [r10, #9]
 mov r0, r4, lsr #16
 strb r0, [r10, #10]
 add r5, r5, #1
 strb r5, [r10, #12]
 mov r0, r5, lsr #8
 strb r0, [r10, #13]
 ldr r1, =0x04000130
 ldrh r0, [r1]
 and r0, r0, #1
 cmp r0, #0
 bne released
 cmp r6, #0
 beq released
 ldrb r1, [r10, #5]
 add r1, r1, #1
 strb r1, [r10, #5]
released:
 mov r6, r0
 b frame
 .ltorg
 .ascii "SRAM_V113"
