; ============================================================================
; ahcicds.asm - DOS AHCI Optical Drive Driver (output: ahcicds.sys)
;
; Author: Stavros957 (2026)
; Based on ahcicd.asm by Rudolph R. Loew (Copyright (c) 2018).
; Assemble with NASM:
;   nasm -f bin ahcicds.asm -o ahcicds.sys
;
; DIFFERENCES AND OPTIMIZATIONS OVER THE ORIGINAL ahcicd.asm by Rudolph R. Loew (Copyright (c) 2018):
;   1. Owned 1 KB-aligned CLB (1 KB), FB (256 B), and CTBA (256 B) buffers
;      inside the resident block instead of relying on BIOS addresses above 1 MB.
;   2. VDS/UMB support via PHYSDELTA (DMA physical address minus CPU linear
;      address): the original driver by Rudolph R. Loew (2018) failed to read
;      CDs when loaded into upper memory. Keeping CPU writes in real-mode memory
;      while passing true physical addresses to AHCI fixes DEVICEHIGH / JEMM386.
;   3. Shared DMA structures across detected optical ports with LASTPRT caching
;      to skip redundant PxCLB/PxFB writes when staying on the same port.
;   4. Full zeroing of slot 0 Command Header and Command Table before each
;      command, explicit FRE -> FR wait before ST, and COMRESET recovery when
;      TFD has BSY or DRQ stuck.
;   5. Bounded polling timeouts in STOP, WAITFR, WAITST, WAITEN, and COMRST,
;      plus fatal error checks (TFES | HBFS | HBDS | IFS) in PxIS.
;   6. Direct reading of the unit byte from [CS:HDROFF] inside SETUP and
;      18-byte REQUEST SENSE allocation length.
;   7. Multi-sector ATAPI READ(10) up to 16 sectors (32 KB) directly into the
;      caller buffer when PHYSDELTA = 0 (even-aligned, within a 64 KB boundary),
;      with automatic fallback to 1 sector via the internal 2 KB bounce buffer.
;   8. Optional /L switch for automatic tray locking and IOCTL Output handlers
;      for Eject (0), Lock/Unlock (1), and Close Tray (5), synchronized with
;      DEVST bit 1.
; ============================================================================

        [BITS 16]
        [ORG 0]

BASE:   DD      -1
        DW      0C800H,STRAT,ENTRY
        DB      '-       '
        DW      0
        DB      0
COUNT:  DB      0
        DB      'AHCICDS Optical Driver - Author: Stavros957 (2026)',0

STRAT:  MOV     [CS:HDROFF],BX
        MOV     [CS:HDRSEG],ES
        RETF

ENTRY:  CLD
        PUSHAD
        PUSH    DS
        PUSH    ES
        LDS     BX,[CS:HDROFF]
        MOV     AL,[DS:BX+2]
        AND     AL,AL
        JZ      NOUNIT
        MOV     AL,[CS:COUNT]
        CMP     [DS:BX+1],AL
        MOV     AL,1
        JNC     ERRORX
NOUNIT: SUB     AH,AH
        MOV     AL,[DS:BX+2]
        ADD     AL,AL
        JC      HIGHV
        CMP     AL,30
        JNC     ERROR3
        MOV     SI,VECTOR
LOWVEC: ADD     SI,AX
        JMP     WORD [CS:SI]
HIGHV:  CMP     AL,6
        JNC     ERROR3
        MOV     SI,VECT2
        JMP     LOWVEC

ERROR3: MOV     AL,3
ERRORX: MOV     AH,81H
        STC
        JMP     EXIT1
EXIT:   MOV     AX,100H
        CLC
EXIT1:  LDS     BX,[CS:HDROFF]
        MOV     [DS:BX+3],AX
        MOV     [CS:EXVAL],AX
        POP     ES
        POP     DS
        POPAD
        MOV     AX,[CS:EXVAL]
        RETF

IOCTLI: LES     SI,[DS:BX+14]
        MOV     AL,[ES:SI]
        CMP     AL,10
        JNC     ERROR3
        MOV     DI,IVEC
IOCTL:  ADD     AL,AL
        SUB     AH,AH
        ADD     DI,AX
        JMP     WORD [CS:DI]

; IOCTL Output (DOS command code 12):
;   subfunc 0 = Eject disc
;   subfunc 1 = Lock / Unlock door (byte [ES:SI+1]: 0 = unlock, 1 = lock)
;   subfunc 5 = Close tray (START STOP UNIT, LoEj=1, Start=1)
IOCTLO: LES     SI,[DS:BX+14]
        MOV     AL,[ES:SI]
        CMP     AL,0
        JZ      IO_EJECT
        CMP     AL,1
        JZ      IO_LOCK
        CMP     AL,5
        JZ      IO_CLOSE
        JMP     ERROR3

IO_EJECT:
        XOR     DL,DL                   ; Unlock first so the drive allows eject
        CALL    ATAPI_LOCK
        JC      ERRORX
        MOV     BYTE [CS:LOCKED],0
        MOV     DL,2                    ; START STOP UNIT (1BH): LoEj=1, Start=0
        CALL    ATAPI_START
        JC      ERRORX
        JMP     EXIT

IO_LOCK:
        MOV     DL,[ES:SI+1]
        AND     DL,1                    ; 0 = unlock, 1 = lock
        CALL    ATAPI_LOCK
        JC      ERRORX
        MOV     [CS:LOCKED],DL
        JMP     EXIT

IO_CLOSE:
        MOV     DL,3                    ; START STOP UNIT (1BH): LoEj=1, Start=1
        CALL    ATAPI_START
        JC      ERRORX
        JMP     EXIT

GETHDR: MOV     WORD [ES:SI+1],0
        MOV     [ES:SI+3],CS
        JMP     EXIT

; Device status dword:
;   bit 1 = 1 when door unlocked, 0 when door locked
DEVST:  MOV     EAX,2
        CMP     BYTE [CS:LOCKED],0
        JZ      DEVST1
        XOR     EAX,EAX
DEVST1: MOV     [ES:SI+1],EAX
        JMP     EXIT

SECSIZ: MOV     WORD [ES:SI+2],2048
        JMP     EXIT

MEDIA:
        PUSH    SI
        CALL    SETUP
        JNC     MED_S1
        POP     SI
        JMP     ERRORX
MED_S1: MOV     EAX,EDI
        ADD     EAX,40H
        MOV     ECX,14AH
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,44H
        MOV     ECX,10H
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,48H
        MOV     ECX,8
        CALL    PUTMEM
        CALL    REQ8
        POP     SI
        AND     AL,AL
        JNZ     MEDCHG
        PUSH    DS
        LDS     BX,[CS:BUFFPTR]
        MOV     AX,[DS:BX+4]
        POP     DS
        AND     AL,AL
        JNZ     MEDCHG
        TEST    AH,2
        JZ      MEDCHG
        MOV     BYTE [ES:SI+1],1
        JMP     MEDEND
MEDCHG: MOV     BYTE [ES:SI+1],0
MEDEND: PUSH    SI
        CALL    SETUP
        JNC     MED_S2
        POP     SI
        JMP     ERRORX
MED_S2: CALL    REQSEN
        POP     SI
        PUSH    DS
        LDS     BX,[CS:BUFFPTR]
        MOV     AL,[DS:BX+2]
        POP     DS
        AND     AL,15
        JZ      MED_LOCK
        MOV     BYTE [ES:SI+1],0
        CMP     AL,6
        JZ      MEDEND
        JMP     EXIT
MED_LOCK:
        CMP     BYTE [CS:LOCKOPT],0
        JZ      EXIT
        CMP     BYTE [ES:SI+1],1
        JNZ     EXIT
        CMP     BYTE [CS:LOCKED],0
        JNZ     EXIT
        PUSH    SI
        MOV     DL,1
        CALL    ATAPI_LOCK
        JC      MED_LK1
        MOV     BYTE [CS:LOCKED],1
MED_LK1:POP     SI
        JMP     EXIT

; ATAPI PREVENT ALLOW MEDIUM REMOVAL (opcode 1EH), DL = 0 (unlock) or 1 (lock)
ATAPI_LOCK:
        PUSH    DX
        CALL    SETUP
        POP     DX
        JC      AL_ERR
        MOV     EAX,EDI
        ADD     EAX,40H
        MOV     ECX,1EH
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,44H
        MOVZX   ECX,DL                  ; CDB byte 4 = Prevent bit
        CALL    PUTMEM
        JMP     ATAPI_NODATA
AL_ERR: MOV     AL,12
        STC
        RET

; ATAPI START STOP UNIT (opcode 1BH), DL = 2 (eject) or 3 (close tray)
ATAPI_START:
        PUSH    DX
        CALL    SETUP
        POP     DX
        JC      AL_ERR
        MOV     EAX,EDI
        ADD     EAX,40H
        MOV     ECX,1BH
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,44H
        MOVZX   ECX,DL                  ; CDB byte 4 = LoEj / Start flags
        CALL    PUTMEM
ATAPI_NODATA:
        ; Non-data command: PRDTL = 0, A = 1 (ATAPI), CFL = 5 (20-byte H2D FIS)
        MOV     EAX,ESI
        MOV     ECX,0025H
        CALL    PUTMEM
        ; H2D FIS features = 00H (non-DMA)
        MOV     EAX,EDI
        MOV     ECX,00A08027H
        CALL    PUTMEM
        CALL    DOIT
        AND     AL,AL
        JZ      AN_OK
        CALL    SETUP
        JC      AL_ERR
        CALL    REQSEN
        MOV     AL,12
        STC
        RET
AN_OK:  CLC
        RET

; READ LONG: +1=UNIT, +14=ADDRESS, +18=SEC COUNT, +20=START SEC
READL:  CMP     BYTE [DS:BX+13],0
        JNZ     ERROR3
        CMP     BYTE [DS:BX+24],0
        JNZ     ERROR3
        MOV     EAX,[DS:BX+14]
        MOV     [CS:XFERAD],EAX
        MOV     AX,[DS:BX+18]
        MOV     [CS:SECCNT],AX
        MOV     EAX,[DS:BX+20]
        MOV     [CS:SECTOR],EAX
READLP: MOV     AX,[CS:SECCNT]
        TEST    AX,AX
        JZ      RD_DONE
        ; Default to 1 sector via internal 2 KB bounce buffer (safe under VDS/UMB)
        MOV     WORD [CS:CURCNT],1
        MOV     EDX,[CS:PBUFF]
        MOV     [CS:CURDBA],EDX
        MOV     DWORD [CS:CURBC],800007FFH
        MOV     BYTE [CS:USEDIR],0

        ; Without VDS remapping (PHYSDELTA = 0), DMA up to 16 sectors (32 KB)
        ; directly into caller buffer when even-aligned within a 64 KB boundary
        CMP     DWORD [CS:PHYSDELTA],0
        JNZ     RD_GO
        CMP     AX,1
        JBE     RD_GO
        CMP     AX,16
        JBE     RD_CAP
        MOV     AX,16
RD_CAP: PUSH    AX
        MOVZX   EAX,WORD [CS:XFERAD+2]
        SHL     EAX,4
        MOVZX   EDX,WORD [CS:XFERAD]
        ADD     EAX,EDX
        TEST    AL,1                    ; PRDT.DBA bit 0 must be 0
        POP     CX
        JNZ     RD_GO
        MOV     EDX,EAX
        AND     EDX,0FFFFH
        MOV     EBX,10000H
        SUB     EBX,EDX
        SHR     EBX,11                  ; Divide remaining bytes by 2048
        TEST    BX,BX
        JZ      RD_GO
        CMP     CX,BX
        JBE     RD_FIT
        MOV     CX,BX
RD_FIT: CMP     CX,1
        JBE     RD_GO
        MOV     [CS:CURCNT],CX
        MOV     [CS:CURDBA],EAX
        MOVZX   ECX,CX
        SHL     ECX,11                  ; Byte count = sectors * 2048
        DEC     ECX                     ; DBC = byte count - 1
        OR      ECX,80000000H           ; Interrupt on completion bit
        MOV     [CS:CURBC],ECX
        MOV     BYTE [CS:USEDIR],1

RD_GO:  CALL    SETUP
        JC      ERRORX
        MOV     EAX,EDI
        ADD     EAX,40H
        MOV     ECX,[CS:SECTOR]
        SHR     ECX,16
        XCHG    CL,CH
        SHL     ECX,16
        MOV     CX,28H                  ; ATAPI READ(10)
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,44H
        MOVZX   ECX,WORD [CS:SECTOR]
        XCHG    CL,CH
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,48H
        MOVZX   ECX,WORD [CS:CURCNT]    ; CDB byte 8 = transfer length LSB
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,80H
        MOV     ECX,[CS:CURDBA]
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,8CH
        MOV     ECX,[CS:CURBC]
        CALL    PUTMEM
        CALL    DOIT
        AND     AL,AL
        JZ      GOOD
        ; On multi-sector error, retry single sector via internal bounce buffer
        CMP     BYTE [CS:USEDIR],0
        JZ      RD_ERR
        CMP     WORD [CS:CURCNT],1
        JBE     RD_ERR
        MOV     WORD [CS:CURCNT],1
        MOV     EDX,[CS:PBUFF]
        MOV     [CS:CURDBA],EDX
        MOV     DWORD [CS:CURBC],800007FFH
        MOV     BYTE [CS:USEDIR],0
        JMP     RD_GO
RD_ERR: CALL    SETUP
        JC      ERRORX
        CALL    REQSEN
        AND     AL,AL
        JNZ     ERRORX
        PUSH    DS
        LDS     SI,[CS:BUFFPTR]
        MOV     AL,[DS:SI+2]
        POP     DS
        AND     AL,15
        PUSH    CS
        POP     DS
        LEA     BX,[ERRTAB]
        XLATB
        JMP     ERRORX

GOOD:   CMP     BYTE [CS:USEDIR],0
        JNZ     GOOD_ADV
        PUSH    DS
        MOV     CX,200H
        LES     DI,[CS:XFERAD]
        LDS     SI,[CS:BUFFPTR]
        CLD
        REP     MOVSD
        POP     DS
GOOD_ADV:
        MOVZX   EAX,WORD [CS:CURCNT]
        ADD     DWORD [CS:SECTOR],EAX
        SUB     WORD [CS:SECCNT],AX
        SHL     AX,7                    ; Each 2048-byte sector = 80H paragraphs
        ADD     WORD [CS:XFERAD+2],AX
        JMP     READLP

RD_DONE:
        CMP     BYTE [CS:LOCKOPT],0
        JZ      EXIT
        CMP     BYTE [CS:LOCKED],0
        JNZ     EXIT
        MOV     DL,1
        CALL    ATAPI_LOCK
        JC      EXIT
        MOV     BYTE [CS:LOCKED],1
        JMP     EXIT

SETUP:  PUSH    DS
        PUSH    BX
        LDS     BX,[CS:HDROFF]
        XOR     AH,AH
        MOV     AL,[DS:BX+1]
        POP     BX
        POP     DS
        ADD     AL,AL
        MOV     BP,PORT
        ADD     BP,AX
        MOV     BP,[CS:BP]
        MOV     ESI,[CS:ACL]            ; Shared CPU linear address (< 1 MB)
        MOV     EDI,[CS:ACT]            ; Shared CPU linear address (< 1 MB)
        CALL    STOP

        ; Skip rewriting PxCLB / PxFB when staying on the same active port
        CMP     BP,[CS:LASTPRT]
        JZ      SAMEPRT
        MOV     AX,BP
        MOV     ECX,[CS:CLB_PHYS]
        CALL    PUTHBA
        MOV     AX,BP
        ADD     AX,4
        XOR     ECX,ECX
        CALL    PUTHBA
        MOV     AX,BP
        ADD     AX,8
        MOV     ECX,[CS:CLB_PHYS]
        ADD     ECX,400H
        CALL    PUTHBA
        MOV     AX,BP
        ADD     AX,0CH
        XOR     ECX,ECX
        CALL    PUTHBA
        MOV     [CS:LASTPRT],BP
SAMEPRT:
        ; Perform COMRESET if TFD has BSY (bit 7) or DRQ (bit 3) stuck
        MOV     AX,BP
        ADD     AX,20H
        CALL    GETHBA
        TEST    AL,88H
        JZ      TFD_OK
        CALL    COMRST
TFD_OK:
        ; Zero slot 0 Command Header (32 B) and Command Table (256 B)
        MOV     EAX,ESI
        MOV     ECX,8
        CALL    ZEROMEM
        MOV     EAX,EDI
        MOV     ECX,64
        CALL    ZEROMEM

        ; Command Header 0: CFL=5 (20 B H2D FIS), A=1 (ATAPI), PRDTL=1
        MOV     EAX,ESI
        MOV     ECX,10025H
        CALL    PUTMEM
        MOV     EAX,ESI
        ADD     EAX,4
        XOR     ECX,ECX
        CALL    PUTMEM
        MOV     EAX,ESI
        ADD     EAX,8
        MOV     ECX,EDI
        ADD     ECX,[CS:PHYSDELTA]      ; Convert CPU address to DMA physical address
        CALL    PUTMEM
        MOV     EAX,ESI
        ADD     EAX,12
        XOR     ECX,ECX                 ; CTBAU = 0
        CALL    PUTMEM

        ; H2D Register FIS (20 B at CTBA + 00H): type=27H, C=1, cmd=A0H, feat=01H (DMA)
        MOV     EAX,EDI
        MOV     ECX,1A08027H
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,4
        MOV     ECX,0FFFF00H
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,8
        XOR     ECX,ECX
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,12
        MOV     ECX,1
        CALL    PUTMEM

        ; PRDT[0] at CTBA + 80H: DBA (DMA physical address), DBAU = 0, reserved = 0
        MOV     ECX,[CS:PBUFF]
        MOV     EAX,EDI
        ADD     EAX,80H
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,84H
        XOR     ECX,ECX
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,88H
        CALL    PUTMEM

        ; Clear PxIE, PxIS, and PxSERR
        MOV     AX,BP
        ADD     AX,14H
        XOR     ECX,ECX
        CALL    PUTHBA
        MOV     AX,BP
        ADD     AX,10H
        MOV     ECX,-1
        CALL    PUTHBA
        MOV     AX,BP
        ADD     AX,30H
        CALL    PUTHBA

        ; Enable FRE (bit 4), wait for FR (bit 14), then enable ST (bit 0)
        MOV     AX,BP
        ADD     AX,18H
        CALL    GETHBA
        MOV     ECX,EAX
        OR      CL,10H
        MOV     AX,BP
        ADD     AX,18H
        CALL    PUTHBA
        CALL    WAITFR
        OR      CL,1
        MOV     AX,BP
        ADD     AX,18H
        CALL    PUTHBA
WAITST: PUSH    ECX
        MOV     ECX,00080000H
WAITST1:MOV     AX,BP
        ADD     AX,18H
        CALL    GETHBA
        TEST    AX,8000H
        JNZ     WAITST_OK
        DEC     ECX
        JNZ     WAITST1
        POP     ECX
        MOV     AL,12
        STC
        RET
WAITST_OK:
        POP     ECX
        CLC
        RET

WAITFR: PUSH    ECX
        MOV     ECX,00040000H
WAITFR1:MOV     AX,BP
        ADD     AX,18H
        CALL    GETHBA
        TEST    AX,4000H                ; bit 14 = FR (FIS Receive Running)
        JNZ     WAITFR_OK
        DEC     ECX
        JNZ     WAITFR1
WAITFR_OK:
        POP     ECX
        RET

COMRST: PUSH    ECX
        MOV     AX,BP
        ADD     AX,2CH
        MOV     ECX,1
        CALL    PUTHBA
        MOV     ECX,00004000H
COMR1:  DEC     ECX
        JNZ     COMR1
        MOV     AX,BP
        ADD     AX,2CH
        XOR     ECX,ECX
        CALL    PUTHBA
        MOV     ECX,00080000H
COMR2:  MOV     AX,BP
        ADD     AX,28H
        CALL    GETHBA
        AND     AL,0FH
        CMP     AL,3
        JZ      COMR3
        DEC     ECX
        JNZ     COMR2
COMR3:  MOV     AX,BP
        ADD     AX,30H
        MOV     ECX,-1
        CALL    PUTHBA
        MOV     WORD [CS:LASTPRT],0     ; Force PxCLB / PxFB reload after reset
        POP     ECX
        RET

REQSEN: MOV     EAX,EDI
        ADD     EAX,40H
        MOV     ECX,3
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,44H
        MOV     CL,12H
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,48H
        MOV     CL,0
        CALL    PUTMEM
        MOV     EAX,EDI
        ADD     EAX,8CH
        MOV     ECX,80000011H           ; 18 bytes (DBC = 18 - 1 = 17 = 11H)
        CALL    PUTMEM
        JMP     DOIT
REQ8:   MOV     EAX,EDI
        ADD     EAX,8CH
        MOV     ECX,80000007H
        CALL    PUTMEM
DOIT:   MOV     AX,BP
        ADD     AX,38H
        MOV     ECX,1
        CALL    PUTHBA
        PUSH    ECX
        MOV     ECX,00200000H
WAITEN: MOV     AX,BP
        ADD     AX,38H
        CALL    GETHBA
        TEST    AL,1
        JZ      FIN
        MOV     AX,BP
        ADD     AX,10H
        CALL    GETHBA
        TEST    EAX,78000000H           ; TFES | HBFS | HBDS | IFS
        JNZ     FINERR
        MOV     AX,BP
        ADD     AX,30H
        CALL    GETHBA
        AND     EAX,EAX
        JNZ     FINERR
        DEC     ECX
        JNZ     WAITEN
FINERR: POP     ECX
        CALL    STOP
        MOV     AL,12
        RET
FIN:    POP     ECX
        MOV     AX,BP
        ADD     AX,20H
        CALL    GETHBA
        TEST    AL,1
        JNZ     FINERR_NP
        CALL    STOP
        XOR     AX,AX
        RET
FINERR_NP:
        CALL    STOP
        MOV     AL,12
        RET

STOP:   PUSH    EBX
        MOV     AX,BP
        ADD     AX,18H
        CALL    GETHBA
        MOV     ECX,EAX
        AND     CL,0EEH
        MOV     AX,BP
        ADD     AX,18H
        CALL    PUTHBA
        MOV     EBX,00080000H
STOPW:  MOV     AX,BP
        ADD     AX,18H
        CALL    GETHBA
        TEST    AX,0C000H               ; CR (bit 15) and FR (bit 14) = 0
        JZ      STOPD
        DEC     EBX
        JNZ     STOPW
STOPD:  POP     EBX
        RET

GETPCI: PUSH    EDX                     ; EDX = ADDR + 80000000H
        PUSH    EBX
        PUSH    EDX
        MOV     DX,0CF8H
        IN      EAX,DX
        MOV     EBX,EAX
        POP     EAX
        OUT     DX,EAX
        MOV     DL,0FCH
        IN      EAX,DX
        MOV     DL,0F8H
        PUSH    EAX
        MOV     EAX,EBX
        OUT     DX,EAX
        POP     EAX
        POP     EBX
        POP     EDX
        RET

PUTPCI: PUSH    EDX                     ; EDX = ADDR + 80000000H, EAX = VALUE
        PUSH    EBX
        PUSH    EAX
        PUSH    EDX
        MOV     DX,0CF8H
        IN      EAX,DX
        MOV     EBX,EAX
        POP     EAX
        OUT     DX,EAX
        MOV     DL,0FCH
        POP     EAX
        OUT     DX,EAX
        MOV     DL,0F8H
        MOV     EAX,EBX
        OUT     DX,EAX
        POP     EBX
        POP     EDX
        RET

GETHBA: PUSH    EDX                     ; AX = ADDR
        MOV     EDX,[CS:HBA]
        AND     EDX,EDX
        JS      GHP
        OUT     DX,AX
        ADD     DX,4
        IN      EAX,DX
        JMP     GHE
GHP:    CALL    PUTPCI
        ADD     EDX,4
        CALL    GETPCI
GHE:    POP     EDX
        RET

PUTHBA: PUSH    EDX                     ; AX = ADDR, ECX = VALUE
        MOV     EDX,[CS:HBA]
        AND     EDX,EDX
        JS      PHP
        OUT     DX,AX
        ADD     DX,4
        MOV     EAX,ECX
        OUT     DX,EAX
        JMP     PHE
PHP:    CALL    PUTPCI
        ADD     EDX,4
        MOV     EAX,ECX
        CALL    PUTPCI
PHE:    POP     EDX
        RET

PUTMEM: PUSH    EDX                     ; EAX = CPU linear addr (< 1 MB), ECX = VALUE
        PUSH    ES
        MOV     EDX,EAX
        SHR     EDX,4
        MOV     ES,DX
        AND     EAX,0FH
        A32 MOV [ES:EAX],ECX
        POP     ES
        POP     EDX
        RET

; EAX = CPU linear addr (< 1 MB, 16 B aligned), ECX = dword count
ZEROMEM:
        PUSH    EAX
        PUSH    ECX
        PUSH    EDI
        PUSH    ES
        MOV     EDI,EAX
        SHR     EDI,4
        MOV     ES,DI
        AND     EAX,0FH
        MOV     EDI,EAX
        XOR     EAX,EAX
        CLD
        A32 REP STOSD
        POP     ES
        POP     EDI
        POP     ECX
        POP     EAX
        RET

VECTOR: DW      INIT,ERROR3,ERROR3,IOCTLI,ERROR3,ERROR3,ERROR3,ERROR3
        DW      ERROR3,ERROR3,ERROR3,ERROR3,IOCTLO,EXIT,EXIT

VECT2:  DW      READL,ERROR3,EXIT

IVEC:   DW      GETHDR,ERROR3,ERROR3,ERROR3,ERROR3,ERROR3,DEVST,SECSIZ
        DW      ERROR3,MEDIA

HDROFF: DW      0
HDRSEG: DW      0
EXVAL:  DW      0
ERRTAB: DB      12,12,2,4,12,0,15,8,8,12,12,12,12,12,12,12
XFERAD: DD      0
SECCNT: DW      0
SECTOR: DD      0
CURCNT: DW      0
CURDBA: DD      0
CURBC:  DD      0
USEDIR: DB      0
LOCKOPT: DB     0
LOCKED: DB      0
LASTPRT: DW     0

HBA:    DD      0
PORT:   DW      0,0,0,0,0,0
ACL:    DD      0
ACT:    DD      0
CLB_PHYS: DD    0
PBUFF:  DD      0
CPUBUFF: DD     0
PHYSDELTA: DD   0
BUFFPTR: DD     0

        ALIGN   16

INIT:   MOV     WORD [DS:BX+14],0
        MOV     AX,CS
        MOV     DX,INIT
        SHR     DX,4
        ADD     AX,DX
        ADD     AX,120H                 ; 2 KB bounce buffer + <= 1 KB align + 1.5 KB CLB/FB/CTBA
        MOV     [DS:BX+16],AX
        PUSH    DS
        PUSH    CS
        POP     DS
        MOV     DX,MESS
        MOV     AH,9
        INT     21H
        POP     DS
        LDS     SI,[DS:BX+12H]
ARG:    LODSB
        CMP     AL,32
        JC      BADARG
        CMP     AL,'/'
        JNZ     ARG
        LODSB
        CMP     AL,'d'
        JZ      LARG
        CMP     AL,'D'
        JNZ     ARG
LARG:   LODSB
        CMP     AL,':'
        JNZ     ARG
        PUSH    CS
        POP     ES
        MOV     DI,10
        MOV     CX,8
ARG1:   LODSB
        CMP     AL,33
        JC      DONE
        CMP     AL,61H
        JC      ARG2
        CMP     AL,7BH
        JNC     ARG2
        SUB     AL,20H
ARG2:   STOSB
        LOOP    ARG1
DONE:   LDS     BX,[CS:HDROFF]
        LDS     SI,[DS:BX+12H]
        MOV     BP,1
ARGC:   LODSB
        CMP     AL,32
        JC      NOARG
        CMP     AL,'/'
        JNZ     ARGC
        LODSB
        CMP     AL,'c'
        JZ      LARG2
        CMP     AL,'C'
        JNZ     ARGC
LARG2:  LODSB
        CMP     AL,':'
        JNZ     ARGC
        LODSB
        CMP     AL,30H
        JC      BADARG
        CMP     AL,3AH
        JNC     BADARG
        SUB     AL,2FH
        MOV     AH,0
        MOV     BP,AX
NOARG:  LDS     BX,[CS:HDROFF]
        LDS     SI,[DS:BX+12H]
ARGL:   LODSB
        CMP     AL,32
        JC      ARGL_END
        CMP     AL,'/'
        JNZ     ARGL
        LODSB
        CMP     AL,'l'
        JZ      SET_LK
        CMP     AL,'L'
        JNZ     ARGL
SET_LK: MOV     BYTE [CS:LOCKOPT],1
ARGL_END:
        PUSH    CS
        POP     DS
        MOV     EDX,80000008H
FNDHBA: CALL    GETPCI
        AND     EAX,0FFFFFF00H
        CMP     EAX,1060100H
        JZ      GOTHBA
NXTHBA: ADD     EDX,100H
        CMP     EDX,81000008H
        JC      FNDHBA
        JMP     NG
GOTHBA: DEC     BP
        JNZ     NXTHBA
        MOV     DL,34H
        CALL    GETPCI
GETCAP: AND     AL,AL
        JZ      NG
        MOV     DL,AL
        CALL    GETPCI
        CMP     AL,12H
        JZ      GOTCAP
        MOV     AL,AH
        JMP     GETCAP
GOTCAP: ADD     DL,4
        CALL    GETPCI
        CMP     AL,0FH
        JNZ     IOPORT
        ADD     DL,4
        MOV     [DS:HBA],EDX
        JMP     ENDHBA
IOPORT: MOV     CX,AX
        SHR     CL,2
        AND     CL,0FCH
        AND     AL,0FH
        SHL     AL,2
        MOV     DL,AL
        CALL    GETPCI
        TEST    AL,1
        JZ      NG
        AND     AL,0FEH
        ADD     AX,CX
        MOV     [DS:HBA],EAX
ENDHBA:
        MOV     AX,4
        CALL    GETHBA
        TEST    EAX,80000000H
        JZ      INACT
        MOV     AX,0CH
        CALL    GETHBA
        MOV     ECX,EAX
        MOV     DX,100H
        XOR     SI,SI
        MOV     DI,PORT
FNDPRT: AND     ECX,ECX
        JZ      ENDPRT
        TEST    CL,1
        JNZ     YESPRT
NOPORT: SHR     ECX,1
        ADD     DX,80H
        JMP     FNDPRT
YESPRT: MOV     AX,DX
        ADD     AX,24H
        CALL    GETHBA
        CMP     EAX,0EB140101H
        JNZ     NOPORT
        MOV     AX,DX
        ADD     AX,28H
        CALL    GETHBA
        AND     AL,0FH
        CMP     AL,3
        JNZ     NOPORT
        MOV     [DS:DI],DX
        ADD     DI,2
        INC     SI
        CMP     SI,6
        JC      NOPORT
ENDPRT: MOV     CX,SI
        MOV     [DS:COUNT],CL
        AND     CL,CL
        JZ      NG
        MOV     AL,[DS:COUNT]
        ADD     AL,30H
        MOV     [DS:MESS4],AL
        MOV     DX,MESS4
        MOV     AH,9
        INT     21H
        CALL    INITDMA

        ; Layout inside the locked 1200H-byte region (INIT + 0000H .. INIT + 11FFH):
        ;   INIT + 0000H .. INIT + 07FFH : 2 KB sector DMA buffer (PBUFF / BUFFPTR)
        ;   INIT + 0800H .. INIT + 0BFFH : 1 KB alignment padding (max 3FFH bytes)
        ;   CLB  (1 KB aligned) .. +3FFH : Command List Base (1 KB)
        ;   CLB  + 0400H .. +04FFH       : Received FIS Base (256 B)
        ;   CLB  + 0500H .. +05FFH       : Command Table Base (256 B)
        MOV     EBX,[DS:PBUFF]
        ADD     EBX,0BFFH
        AND     EBX,0FFFFFC00H          ; 1 KB aligned physical address for PxCLB
        MOV     [DS:CLB_PHYS],EBX
        MOV     EDX,EBX
        SUB     EDX,[DS:PHYSDELTA]      ; Corresponding CPU real-mode linear address (< 1 MB)
        MOV     [DS:ACL],EDX
        MOV     EAX,EDX
        ADD     EAX,500H
        MOV     [DS:ACT],EAX

        ; Zero shared 1.5 KB block (1 KB CLB + 256 B FB + 256 B CTBA = 384 dwords)
        MOV     EAX,EDX
        MOV     ECX,384
        CALL    ZEROMEM

        ; Program shared PxCLB / PxFB on every detected optical port
        XOR     CX,CX
        MOV     CL,[DS:COUNT]
        MOV     SI,PORT
SETPRT: PUSH    CX
        MOV     BP,[DS:SI]
        CALL    STOP
        MOV     AX,BP
        MOV     ECX,[DS:CLB_PHYS]
        CALL    PUTHBA
        MOV     AX,BP
        ADD     AX,4
        XOR     ECX,ECX
        CALL    PUTHBA
        MOV     AX,BP
        ADD     AX,8
        MOV     ECX,[DS:CLB_PHYS]
        ADD     ECX,400H
        CALL    PUTHBA
        MOV     AX,BP
        ADD     AX,0CH
        XOR     ECX,ECX
        CALL    PUTHBA
        MOV     [DS:LASTPRT],BP
        ADD     SI,2
        POP     CX
        LOOP    SETPRT
        JMP     EXIT

INITDMA:
        PUSH    ES
        MOV     WORD [DS:BUFFPTR],INIT
        MOV     WORD [DS:BUFFPTR+2],CS
        XOR     EAX,EAX
        XOR     EDX,EDX
        MOV     AX,CS
        SHL     EAX,4
        MOV     DX,INIT
        ADD     EAX,EDX
        MOV     [DS:CPUBUFF],EAX

        MOV     AX,40H
        MOV     ES,AX
        TEST    BYTE [ES:7BH],20H
        JZ      DMA_LIN
        PUSH    CS
        POP     ES
        MOV     DWORD [DS:VDSSIZ],1200H
        MOV     DWORD [DS:VDSOFF],INIT
        MOV     WORD [DS:VDSSEG],CS
        MOV     WORD [DS:VDSID],0
        MOV     DWORD [DS:VDSPHYS],0
        MOV     DI,VDSSIZ
        MOV     AX,8103H
        MOV     DX,000CH
        INT     4BH
        JC      DMA_REQ
        MOV     EAX,[DS:VDSPHYS]
        MOV     [DS:PBUFF],EAX
        SUB     EAX,[DS:CPUBUFF]
        MOV     [DS:PHYSDELTA],EAX
        POP     ES
        RET
DMA_REQ:
        MOV     DWORD [DS:VDSSIZ],1200H
        MOV     DWORD [DS:VDSOFF],0
        MOV     WORD [DS:VDSSEG],0
        MOV     WORD [DS:VDSID],0
        MOV     DWORD [DS:VDSPHYS],0
        MOV     DI,VDSSIZ
        MOV     AX,8107H
        XOR     DX,DX
        INT     4BH
        JC      DMA_LIN
        CMP     DWORD [DS:VDSOFF],10000H
        JNC     DMA_LIN
        MOV     AX,[DS:VDSOFF]
        MOV     [DS:BUFFPTR],AX
        MOV     AX,[DS:VDSSEG]
        MOV     [DS:BUFFPTR+2],AX
        XOR     EAX,EAX
        XOR     EDX,EDX
        MOV     AX,[DS:BUFFPTR+2]
        SHL     EAX,4
        MOV     DX,[DS:BUFFPTR]
        ADD     EAX,EDX
        MOV     [DS:CPUBUFF],EAX
        MOV     EAX,[DS:VDSPHYS]
        MOV     [DS:PBUFF],EAX
        SUB     EAX,[DS:CPUBUFF]
        MOV     [DS:PHYSDELTA],EAX
        PUSH    CS
        POP     DS
        POP     ES
        RET
DMA_LIN:
        MOV     EAX,[DS:CPUBUFF]
        MOV     [DS:PBUFF],EAX
        MOV     DWORD [DS:PHYSDELTA],0
        POP     ES
        RET

VDSSIZ: DD      0
VDSOFF: DD      0
VDSSEG: DW      0
VDSID:  DW      0
VDSPHYS: DD     0

INACT:  MOV     DX,MESS5
        JMP     NG1

BADARG: MOV     DX,MESS2
        JMP     NG1

NG:     MOV     DX,MESS3
NG1:    PUSH    CS
        POP     DS
        MOV     AH,9
        INT     21H
        MOV     WORD [CS:BASE+4],0
        JMP     ERROR3

MESS:   DB      13,10,'AHCICDS Optical Drive Driver',13,10
        DB      'Author: Stavros957 (2026)',13,10
        DB      'Based on ahcicd.asm (c) 2018 Rudolph R. Loew',13,10,13,10,24H
MESS2:  DB      'SYNTAX: DEVICE=AHCICDS.SYS /D:devname /C:# [/L]',13,10,13,10,24H
MESS3:  DB      'No AHCI Optical Disk Found',13,10,13,10,24H
MESS4:  DB      '  AHCI Optical Disk(s) Found',13,10,13,10,24H
MESS5:  DB      'AHCI Controller not in AHCI Mode',13,10,13,10,24H
