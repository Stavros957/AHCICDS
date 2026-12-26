ahcicds.sys
===========

ahcicds.sys (source: ahcicds.asm) is a 16-bit real-mode DOS driver for
SATA/AHCI optical drives (CD-ROM / DVD-ROM). It works with or without a
UMB/VDS memory manager such as JEMM386.

Origin
------
Derived from ahcicd.asm by Rudolph R. Loew (Copyright (c) 2018). The
original driver failed to read CDs when loaded into upper memory.

Key Changes Over ahcicd.asm
---------------------------
- Allocates aligned AHCI structures (CLB, FB, CTBA) below 1 MB instead
  of reusing BIOS addresses that may sit above 1 MB.
- Separates CPU linear and DMA physical addresses (PHYSDELTA) for
  reliable operation under DEVICEHIGH and JEMM386.
- Shares a single DMA block across all detected optical ports and caches
  the last active port (LASTPRT) to lower resident memory use and skip
  redundant register writes.
- Zeroes command structures before each command, waits for FRE/FR before
  setting ST, and issues COMRESET when BSY or DRQ stays stuck.
- Replaces unbounded polling loops with timeouts and checks PxIS fatal
  error bits to prevent hangs.
- Reads the unit index directly from the request header in SETUP and
  requests an 18-byte REQUEST SENSE response.
- Supports direct multi-sector ATAPI READ(10) transfers up to 16 sectors
  (32 KB) when VDS remapping is inactive and alignment allows, falling
  back to 1-sector buffered reads otherwise.
- Adds the optional /L switch and IOCTL Output support for Eject,
  Lock/Unlock, and Close Tray, updating DEVST bit 1 for MSCDEX/SHSUCDX.
