/* Give RX its own page without a second mapping of the last R page.
   Equivalent to LLD -z separate-code for this Linux x64 diagnostic. */
SECTIONS { .text ALIGN(4096) : { *(.text .text.*) } } INSERT AFTER .eh_frame;
