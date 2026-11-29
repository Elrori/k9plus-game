/* Original regression cartridge; no commercial ROM or BIOS redistribution. */
.syntax unified
.cpu arm7tdmi
.arm
.global _start
_start:
 b start
 .space 188
start:
 msr cpsr_c, #0x1f
 ldr sp, =0x03007f00
 ldr r0, =0x03007ffc
 ldr r1, =handler
 str r1, [r0]
 mov r0, #0x02000000
 mov r1, #0
 str r1, [r0]
 str r1, [r0, #4]
 str r1, [r0, #8]
 mov r0, #0x04000000
 mov r1, #8
 strh r1, [r0, #4]
 add r0, r0, #0x200
 mov r1, #1
 strh r1, [r0]
 strh r1, [r0, #8]
 ldr r4, =0x12345678
 mov r5, #0
wait_loop:
 tst r5, #1
 beq wait_vblank
 mov r0, #1
 mov r1, #1
 swi 0x040000
 b returned
wait_vblank:
 swi 0x050000
returned:
 ldr r0, =0x12345678
 cmp r4, r0
 bne failed
 add r5, r5, #1
 mov r0, #0x02000000
 str r5, [r0, #4]
 cmp r5, #4
 bne wait_loop
 ldr r1, =0x600d600d
 str r1, [r0]
done:
 b done
failed:
 mov r0, #0x02000000
 ldr r1, =0xbad0bad0
 str r1, [r0]
 b done
handler:
 mov r0, #1
 ldr r1, =0x04000202
 strh r0, [r1]
 ldr r1, =0x03007ff8
 strh r0, [r1]
 mov r1, #0x02000000
 ldr r0, [r1, #8]
 add r0, r0, #1
 str r0, [r1, #8]
 bx lr
.ltorg
