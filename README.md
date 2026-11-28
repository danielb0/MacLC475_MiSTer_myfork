# Mac LC 475 for MiSTer

A MiSTer FPGA implementation of the Macintosh LC 475.

The Macintosh LC 475 ROM has an MD5 hash of 76FAB51D93F024D805FAFD8F5C8F46A3. MiSTer expects it at games/MacLC475/boot0.rom.

ROM images are not provided.

SWIM II accepts read-only MOOF bitstreams up to 4 MiB, including 400 KB and 800 KB GCR and 1.44 MB HD MFM. This path uses the floppy SDRAM cache and requires a Main build with MOOF support for the final partial block.

## Status

WIP
